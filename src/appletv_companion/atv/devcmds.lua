-- Development commands of the Apple TV Power Companion driver (dev builds only).
--
-- tools/build.sh leaves every devcmds* module out of a release package; the
-- driver hands this table to devloop.set_signed_commands, so only a signed
-- `execute` from tools/devctl.py reaches it (docs/dev-loop.md, "Development
-- commands").
--
-- Crypto_Probe runs the read-only probe list of
-- docs/research/crypto-feasibility.md section 9 (P1 to P15): no network, no
-- files, no persisted data; keys only in memory; each step in pcall; every
-- result printed as one "PROBE <id> ..." line, which the dev loop ships back.
-- The vectors are RFC test vectors or were computed on the VM (see that
-- section for each expectation).

local M = {}

local function hex(s)
	return (s:gsub(".", function(c) return string.format("%02x", c:byte()) end))
end

local function unhex(h)
	return (h:gsub("%x%x", function(x) return string.char(tonumber(x, 16)) end))
end

local function say(...)
	local parts = {}
	for i = 1, select("#", ...) do
		parts[#parts + 1] = tostring((select(i, ...)))
	end
	print("PROBE " .. table.concat(parts, " "))
end

local function try(tag, f, ...)
	local r = { pcall(f, ...) }
	say(tag, r[1], r[2], r[3])
	return r[1], r[2], r[3]
end

local function clock()
	if os and os.clock then return os.clock() end
	return C4:GetTime() / 1000
end

local NHEX = table.concat({
	"FFFFFFFFFFFFFFFFC90FDAA22168C234C4C6628B80DC1CD129024E088A67CC74020BBEA63B139B22514A08798E3404DD",
	"EF9519B3CD3A431B302B0A6DF25F14374FE1356D6D51C245E485B576625E7EC6F44C42E9A637ED6B0BFF5CB6F406B7ED",
	"EE386BFB5A899FA5AE9F24117C4B1FE649286651ECE45B3DC2007CB8A163BF0598DA48361C55D39A69163FA8FD24CF5F",
	"83655D23DCA3AD961C62F356208552BB9ED529077096966D670C354E4ABC9804F1746C08CA18217C32905E462E36CE3B",
	"E39E772C180E86039B2783A2EC07A28FB5C55DF06F4C52C9DE2BCBF6955817183995497CEA956AE515D2261898FA0510",
	"15728E5A8AAAC42DAD33170D04507A33A85521ABDF1CBA64ECFB850458DBEF0A8AEA71575D060C7DB3970F85A6E1E4C7",
	"ABF5AE8CDB0933D71E8C94E04A25619DCEE3D2261AD2EE6BF12FFA06D98A0864D87602733EC86A64521F2B18177B200C",
	"BBE117577A615D6C770988C0BAD946E208E24FA074E5AB3143DB5BFCE0FD108E4B82D120A93AD2CAFFFFFFFFFFFFFFFF",
})

-- RFC 8439 section 2.4.2 plaintext, used by P7 and P13.
local PT_HEX = table.concat({
	"4c616469657320616e642047656e746c656d656e206f662074686520636c617373206f66202739393a20496620492063",
	"6f756c64206f6666657220796f75206f6e6c79206f6e652074697020666f7220746865206675747572652c2073756e73",
	"637265656e20776f756c642062652069742e",
})

local HEXOPTS = { return_encoding = "HEX", key_encoding = "HEX", data_encoding = "HEX" }

-- HKDF-SHA512 (RFC 5869) over C4:HMAC with hex in and out.
local function hkdf_hex(ikm_hex, salt, info, length)
	local prk = C4:HMAC("SHA512", hex(salt), ikm_hex, HEXOPTS)
	local okm, t, i = "", "", 1
	while #okm < length * 2 do
		t = C4:HMAC("SHA512", prk, t .. hex(info) .. string.format("%02x", i), HEXOPTS)
		okm = okm .. t
		i = i + 1
	end
	return okm:sub(1, length * 2):lower()
end

-- P15 calibration: the same checksum everywhere, the time scales with Lua's speed.
local function calib(n)
	local floor = math.floor
	local a, b, t = {}, {}, {}
	for i = 0, 15 do
		a[i] = 40000 + i
		b[i] = 50000 + 3 * i
	end
	for _ = 1, n do
		for i = 0, 30 do t[i] = 0 end
		for i = 0, 15 do
			local ai = a[i]
			for j = 0, 15 do t[i + j] = t[i + j] + ai * b[j] end
		end
		for i = 0, 14 do t[i] = t[i] + 38 * t[i + 16] end
		for i = 0, 15 do
			local v = t[i]
			a[i] = v - floor(v / 65521) * 65521
		end
	end
	return a[0] + a[15]
end

local probes = {}

probes[#probes + 1] = function()
	local j = rawget(_G, "jit")
	say("P1", _VERSION, type(j), j and j.version, j and j.arch, j and select(1, j.status()))
	local b = rawget(_G, "bit")
	local k = {}
	for n in pairs(b or {}) do k[#k + 1] = n end
	table.sort(k)
	say("P1 bit", type(b), table.concat(k, ","), type(rawget(_G, "bit32")))
	if b then
		say("P1 sem", b.bxor(0xffffffff, 1), b.rol and b.rol(0x80000001, 1), b.tohex and b.tohex(-1))
	end
	try("P1 os", function() return C4:GetVersionInfo().version end)
end

probes[#probes + 1] = function()
	local d = C4:GetSupportedDigests()
	local k = {}
	for n, v in pairs(d) do k[#k + 1] = n .. "=" .. tostring(type(v) == "table" and v.Size or v) end
	table.sort(k)
	say("P2", table.concat(k, " "))
end

probes[#probes + 1] = function()
	try("P3a", C4.Hash, C4, "SHA512", "abc", { return_encoding = "HEX" })
	try("P3b", C4.Hash, C4, "SHA512", "\0\1\255abc", { return_encoding = "HEX", data_encoding = "NONE" })
	try("P3c", C4.Hash, C4, "SHA512", "0001ff616263", { return_encoding = "HEX", data_encoding = "HEX" })
	try("P3d", function() return #(C4:Hash("SHA512", "abc", { return_encoding = "NONE" }) or "") end)
end

probes[#probes + 1] = function()
	try("P4a", C4.HMAC, C4, "SHA512", string.rep("\11", 20), "Hi There", { return_encoding = "HEX" })
	try("P4b", C4.HMAC, C4, "SHA512", string.rep("aa", 131),
		unhex("54657374205573696e67204c6172676572205468616e20426c6f636b2d53697a65204b6579202d2048617368204b6579204669727374"),
		{ return_encoding = "HEX", key_encoding = "HEX" })
	try("P4c", C4.HMAC, C4, "SHA512", "00ff00ff", "000102", HEXOPTS)
end

probes[#probes + 1] = function()
	try("P5a", C4.HMAC, C4, "SHA512", "", "x", { return_encoding = "HEX" })
	try("P5b", C4.HMAC, C4, "SHA512", string.rep("00", 64), "78", HEXOPTS)
	local ikm = ""
	for i = 1, 32 do ikm = ikm .. string.format("%02x", i) end
	try("P5c", hkdf_hex, ikm, "Pair-Verify-Encrypt-Salt", "Pair-Verify-Encrypt-Info", 32)
end

local chacha_name
probes[#probes + 1] = function()
	local c = C4:GetSupportedCiphers()
	local k = {}
	for n, v in pairs(c) do
		if tostring(n):lower():find("chacha") then
			if type(v) == "table" then
				k[#k + 1] = n .. " bs=" .. tostring(v.BlockSize) .. " key=" .. tostring(v.KeyLength)
					.. " iv=" .. tostring(v.IVLength)
			else
				k[#k + 1] = tostring(n) .. "=" .. tostring(v)
			end
			if not tostring(n):lower():find("poly") then chacha_name = n end
		end
	end
	say("P6", #k, table.concat(k, "; "))
end

probes[#probes + 1] = function()
	if not chacha_name then
		say("P7", "skipped: no plain ChaCha20 in C4:GetSupportedCiphers")
		return
	end
	try("P7", C4.Encrypt, C4, chacha_name,
		"000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f",
		"01000000000000000000004a00000000", PT_HEX,
		{ key_encoding = "HEX", iv_encoding = "HEX", data_encoding = "HEX", return_encoding = "HEX", padding = false })
end

local o
probes[#probes + 1] = function()
	local ok, lib = pcall(require, "openssl")
	o = ok and lib or nil
	say("P8", ok, ok and select(2, pcall(lib.version)) or lib)
	if o then
		try("P8n", o.version, true)
		local modules = { "bn", "cipher", "digest", "hmac", "kdf", "pkey", "mac", "random", "srp", "ec", "rsa", "dh", "ssl" }
		for _, m in ipairs(modules) do
			say("P8m", m, type(o[m]))
		end
	end
end

probes[#probes + 1] = function()
	if not (o and o.bn) then return say("P9", "skipped: no openssl.bn") end
	local bn = o.bn
	local N = bn.number("X" .. NHEX)
	try("P9a", function() return bn.tohex(bn.powmod(5, 2, N)) end)
	try("P9b", function() return bn.isone(bn.powmod(5, bn.sub(N, 1), N)) end)
	try("P9c", function() return bn.tohex(bn.text("\1\0")) end)
	try("P9t", function()
		local t = clock()
		for _ = 1, 3 do bn.powmod(5, bn.text(o.random(128)), N) end
		return (clock() - t) * 1000
	end)
end

probes[#probes + 1] = function()
	if not (o and o.pkey and o.digest) then return say("P10", "skipped") end
	local okk, k = try("P10k", o.pkey.read,
		unhex("302e020100300506032b657004220420"
			.. "9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60"), true, "der")
	if not okk or not k then return end
	local okp, pub = try("P10p", function() return k:get_public() end)
	if okp and pub then try("P10a", function() return hex(pub:export("der")):sub(-64) end) end
	local oks, sig = pcall(function() return o.digest.signInit(nil, k):sign("") end)
	say("P10b", oks, oks and hex(sig) or tostring(sig))
	if oks and okp then
		try("P10c", function() return o.digest.verifyInit(nil, pub):verify(sig, "") end)
		local bad = sig:sub(1, 63) .. string.char((sig:byte(64) + 1) % 256)
		try("P10d", function() return tostring(o.digest.verifyInit(nil, pub):verify(bad, "")) end)
	end
	try("P10e", o.pkey.sign, k, "")
end

probes[#probes + 1] = function()
	if not (o and o.pkey) then return say("P11", "skipped") end
	local oka, a = try("P11k", o.pkey.read,
		unhex("302e020100300506032b656e04220420"
			.. "77076d0a7318a57d3c16c17251b26645df4c2f87ebc0992ab177fba51db92c2a"), true, "der")
	local okb, b = try("P11l", o.pkey.read,
		unhex("302a300506032b656e032100"
			.. "de9edb7d7b7dc1b4d35b61c2ece435373f8343c85b78674dadfc7e146f882b4f"), false, "der")
	if oka and a then try("P11a", function() return hex(a:get_public():export("der")):sub(-64) end) end
	if oka and okb and a and b then try("P11b", function() return hex(o.pkey.derive(a, b)) end) end
end

probes[#probes + 1] = function()
	if not (o and o.cipher) then return say("P12", "skipped") end
	local C = o.cipher
	say("P12x", "GET_TAG", tostring(C.EVP_CTRL_GCM_GET_TAG), "SET_TAG", tostring(C.EVP_CTRL_GCM_SET_TAG))
	local K = unhex("000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f")
	local nonce = unhex("0000000050532d4d73673035")
	local ok, ct, tag = pcall(function()
		local e = C.encrypt_new("chacha20-poly1305", K, nonce)
		local c = e:update("hello companion") .. e:final()
		return c, e:ctrl(C.EVP_CTRL_GCM_GET_TAG, 16)
	end)
	say("P12a", ok, ok and hex(ct .. tag) or tostring(ct))
	if not ok then return end
	try("P12b", function()
		local d = C.decrypt_new("chacha20-poly1305", K, nonce)
		d:ctrl(C.EVP_CTRL_GCM_SET_TAG, tag)
		return d:update(ct) .. tostring(d:final())
	end)
	try("P12c", function()
		local d = C.decrypt_new("chacha20-poly1305", K, nonce)
		d:ctrl(C.EVP_CTRL_GCM_SET_TAG, tag:sub(1, 15) .. string.char((tag:byte(16) + 1) % 256))
		return d:update(ct) .. tostring(d:final())
	end)
end

probes[#probes + 1] = function()
	if not (o and o.cipher) then return say("P13", "skipped") end
	local C = o.cipher
	local PT = unhex(PT_HEX)
	local ok, err = pcall(function()
		local e = C.encrypt_new("chacha20-poly1305",
			unhex("808182838485868788898a8b8c8d8e8f909192939495969798999a9b9c9d9e9f"), unhex("070000004041424344454647"))
		local ok13, r13 = pcall(e.update, e, unhex("50515253c0c1c2c3c4c5c6c7"), true)
		say("P13a", ok13, type(r13) == "string" and #r13 or tostring(r13))
		local ct = e:update(PT) .. e:final()
		say("P13b", hex(ct), hex(e:ctrl(C.EVP_CTRL_GCM_GET_TAG, 16)))
	end)
	if not ok then say("P13ab", "failed", err) end
	try("P13c", function()
		return hex(C.encrypt("chacha20", PT,
			unhex("000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f"),
			unhex("01000000000000000000004a00000000")))
	end)
end

probes[#probes + 1] = function()
	if o and o.random then
		try("P14a", function()
			local r1, r2 = o.random(32), o.random(32)
			return #r1 .. " " .. tostring(r1 ~= r2)
		end)
	end
	try("P14b", function() return C4:UUID("RANDOM") .. " " .. C4:UUID("RANDOM") end)
end

probes[#probes + 1] = function()
	local t0 = clock()
	local sum = calib(20000)
	say("P15", sum, (clock() - t0) * 1000)
	local j = rawget(_G, "jit")
	if j and j.off then
		j.off(calib, true)
		t0 = clock()
		sum = calib(20000)
		say("P15 nojit", sum, (clock() - t0) * 1000)
		j.on(calib, true)
	end
end

M.handlers = {}

function M.handlers.Crypto_Probe()
	say("BEGIN", #probes)
	for i, probe in ipairs(probes) do
		local ok, err = pcall(probe)
		if not ok then say("P" .. i .. "!", "raised", err) end
	end
	say("END")
end

-- Room probes (docs/edge-cases-control4.md section 7, K1 and K4), read-only:
-- they read a room's variables, watch them, and ask the room for its source
-- lists; they select nothing and turn nothing on or off. ROOM defaults to the
-- room that holds this driver (C4:RoomGetId, API 22_miscellaneous/_33).
local WATCHED = { 1000, 1001, 1002, 1008, 1010, 1026, 1027, 1030 }
local watching = nil

local function room_of(params)
	return tonumber(params and params.ROOM) or C4:RoomGetId()
end

local function dump(prefix, value, depth)
	depth = depth or 0
	if type(value) ~= "table" or depth > 3 then
		say(prefix, tostring(value))
		return
	end
	local keys = {}
	for k in pairs(value) do keys[#keys + 1] = k end
	table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
	for _, k in ipairs(keys) do dump(prefix .. "." .. tostring(k), value[k], depth + 1) end
end

-- K1: every variable of the room (API 22_miscellaneous/_12-GetDeviceVariables),
-- then a listener on the room variables the contract names (API
-- 36_variable, RegisterVariableListener; the callback fires once at once).
function M.handlers.Room_Probe(params)
	local room = room_of(params)
	say("ROOM", room)
	try("ROOMVARS", function()
		dump("ROOMVAR", C4:GetDeviceVariables(room))
		return "ok"
	end)
	-- Unregister first, always: a reload forgets `watching` while Director
	-- keeps the listeners, and the API asks for unregister before register.
	for _, v in ipairs(WATCHED) do
		if watching then pcall(C4.UnregisterVariableListener, C4, watching, v) end
		pcall(C4.UnregisterVariableListener, C4, room, v)
	end
	watching = room
	_G.OnWatchedVariableChanged = function(device, variable, value)
		say("WATCH", C4:GetTime(), device, variable, value)
	end
	for _, v in ipairs(WATCHED) do try("LISTEN " .. v, C4.RegisterVariableListener, C4, room, v) end
end

function M.handlers.Room_Unwatch()
	if not watching then return say("UNWATCH", "nothing watched") end
	for _, v in ipairs(WATCHED) do try("UNLISTEN " .. v, C4.UnregisterVariableListener, C4, watching, v) end
	watching = nil
end

-- K4: what the room answers to the two list requests Snap One's library sends
-- (LIB global/msp.lua); read-only on the room.
function M.handlers.Room_Lists(params)
	local room = room_of(params)
	for _, cmd in ipairs({ "GET_WATCH_DEVICES", "GET_LISTEN_DEVICES" }) do
		local ok, r = pcall(C4.SendToDevice, C4, room, cmd, {})
		say("LIST", cmd, ok, type(r))
		if ok then dump("LIST " .. cmd, r) end
	end
	try("PROJECTITEMS", function() return #(C4:GetProjectItems() or "") end)
end

-- K2 and K3 (docs/edge-cases-control4.md section 7): the two room commands
-- from Lua. They CHANGE the room: run only when the owner has said the room
-- is free, and put it back. SELECT_VIDEO_DEVICE {deviceid} and ROOM_OFF are
-- Snap One sample and library practice (edge-cases-control4.md section 2),
-- not the API reference. The watched room variables (Room Probe) log the result.
function M.handlers.Room_Select(params)
	local room, device = room_of(params), tonumber(params.DEVICE)
	if not device then return say("SELECT", "refused: DEVICE (a proxy id) is required") end
	say("SELECT", C4:GetTime(), room, device)
	try("SELECT sent", C4.SendToDevice, C4, room, "SELECT_VIDEO_DEVICE", { deviceid = device })
end

function M.handlers.Room_Off(params)
	local room = room_of(params)
	say("ROOMOFF", C4:GetTime(), room)
	try("ROOMOFF sent", C4.SendToDevice, C4, room, "ROOM_OFF", {})
end

-- Timing of the driver's own crypto on the controller (the JIT on): one
-- X25519 key pair and shared secret, one Ed25519 signature and the module's
-- self-test, as a pair-verify does them. Read-only; keys in memory only.
function M.handlers.Crypto_Timing()
	local ok, crypto = pcall(require, "atv.crypto")
	if not ok then return say("TIMING", "atv.crypto failed to load", crypto) end
	local function timed(tag, fn, n)
		n = n or 10
		local t0 = clock()
		local r1, r2
		for _ = 1, n do r1, r2 = fn() end
		say("TIMING", tag, string.format("%.2f ms each", (clock() - t0) * 1000 / n), r1 ~= nil, r2)
	end
	local a_priv, a_pub = crypto.x25519_keypair()
	local _, b_pub = crypto.x25519_keypair()
	timed("x25519_keypair", function() return (crypto.x25519_keypair()) end)
	timed("x25519 shared", function() return crypto.x25519(a_priv, b_pub) end)
	local seed = crypto.ed25519_keypair()
	timed("ed25519_sign", function() return crypto.ed25519_sign(seed, a_pub .. b_pub) end)
	timed("self_test", function() return crypto.self_test() end, 3)
end

return M
