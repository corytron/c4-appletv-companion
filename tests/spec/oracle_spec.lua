-- The driver's ChaCha20-Poly1305 against an outside oracle (docs/gpu-checks.md): every vector of
-- tests/fixtures/oracle/chacha20poly1305.jsonl, or of the file ORACLE_FILE names (tools/gpu/oracle.sh
-- runs this spec over 100 000 vectors it generates on the GPU, in shards). The committed file was made
-- by tools/gpu/make_oracle.py: keystreams from the maintainer's GPU toolkit (gpu_toolkit.cryptovec),
-- every ciphertext and tag checked there against Python cryptography (OpenSSL). Here, in CI too, it runs
-- on the CPU from the committed file.
--
-- What is the driver's own code, and so what is tested:
--   aead      atv/crypto.lua's AEAD with AAD (the RFC 8439 section 2.8 construction over C4:Encrypt's
--             ChaCha20 keystream and atv/poly1305.lua): seal and open, a flipped tag bit refused; with
--             an empty AAD also the lua-openssl path, which must give the same bytes
--   frame     atv/frame.lua's session at the frame counters of the vector (0, 1, 2, 2^32-1, 2^32,
--             2^32+1, 2^53-1): the nonce, the header as AAD, seal and open
--   poly1305  atv/poly1305.lua alone, on edge keys and messages
--   chacha20  C4:Encrypt("ChaCha20") of the fake runtime (tests/helpers/c4_crypto.lua over lua-openssl)
--             with the 16-byte IV the driver builds (a 4-byte little-endian block counter, then the
--             nonce): it checks that the fake models the IV layout the controller was measured to take
--             (docs/research/controller-probes-2026-12-04.md, P7), so the aead vectors above test the
--             driver's construction and not a quirk of the fake. The driver always starts at block 0;
--             vectors that cross the 32-bit block counter ("expect": "refuse") are counted, not run.
--
-- ORACLE_FILE (environment): another vector file of the same format.

local json = require("dkjson")
local c4_crypto = require("helpers.c4_crypto")

local crypto = require("atv.crypto")
local frame = require("atv.frame")
local poly1305 = require("atv.poly1305")

local hex, unhex = crypto.hex, crypto.unhex

local DEFAULT_FILE = "tests/fixtures/oracle/chacha20poly1305.jsonl"
local path = os.getenv("ORACLE_FILE")
if path == nil or path == "" then
	path = DEFAULT_FILE
end

local function load(file)
	local f = assert(io.open(file, "rb"))
	local vectors, line_no = {}, 0
	for line in f:lines() do
		line_no = line_no + 1
		if line:find("%S") then
			local v, _, err = json.decode(line)
			assert(type(v) == "table", file .. ":" .. line_no .. ": " .. tostring(err))
			v.line = line_no
			vectors[#vectors + 1] = v
		end
	end
	f:close()
	return vectors
end

local vectors = load(path)
local by_kind = {}
for _, v in ipairs(vectors) do
	by_kind[v.kind] = by_kind[v.kind] or {}
	table.insert(by_kind[v.kind], v)
end

-- Run check(v) over every vector of a kind and fail once, naming the first few that differ.
local function each(kind, check)
	local list = by_kind[kind] or {}
	local failures = {}
	for _, v in ipairs(list) do
		local ok, why = pcall(check, v)
		if not ok or why then
			failures[#failures + 1] = path .. ":" .. v.line .. ": " .. tostring(why)
		end
	end
	if #failures > 0 then
		local shown = { unpack(failures, 1, math.min(#failures, 5)) }
		error(#failures .. " of " .. #list .. " " .. kind .. " vectors differ from the oracle:\n  "
			.. table.concat(shown, "\n  "), 0)
	end
	return #list
end

local function flip_last(s)
	return s:sub(1, -2) .. string.char((s:byte(-1) + 1) % 256)
end

-- The first problem of v, or nil.
local function aead_problem(v)
	local k, n, aad, pt, out = unhex(v.k), unhex(v.nonce), unhex(v.aad), unhex(v.plaintext), v.ciphertext
	local sealed, err = crypto.aead_seal(k, n, pt, aad)
	if sealed == nil then return "seal failed: " .. tostring(err) end
	if hex(sealed) ~= out then return "seal gave " .. hex(sealed) end
	if aad == "" then
		local plain_path = crypto.aead_seal(k, n, pt)
		if plain_path == nil or hex(plain_path) ~= out then return "the lua-openssl path differs" end
	end
	local opened = crypto.aead_open(k, n, unhex(out), aad)
	if opened ~= pt then return "open did not give the plaintext back" end
	if crypto.aead_open(k, n, flip_last(unhex(out)), aad) ~= nil then return "a bad tag was accepted" end
	return nil
end

local function frame_problem(v)
	local key, pt, out = unhex(v.k), unhex(v.plaintext), unhex(v.ciphertext)
	local c = v.frame_counter
	if hex(frame.nonce(c)) ~= v.nonce then return "frame.nonce(" .. c .. ") gave " .. hex(frame.nonce(c)) end
	local header = frame.header(frame.types.E_OPACK, #pt + frame.TAG_LENGTH)
	if hex(header) ~= v.aad then return "the header " .. hex(header) .. " is not the vector's AAD" end
	-- A session at counter c in each direction: the counters are the session's own fields
	-- (rc, wc), set here because no spec can send 2^53 frames first.
	local writer = frame.session(string.rep("\0", 32), key, crypto)
	writer.wc = c
	local sealed = writer:seal(frame.types.E_OPACK, pt)
	if sealed ~= header .. out then return "seal gave " .. hex(sealed or "nil") end
	local reader = frame.session(key, string.rep("\0", 32), crypto)
	reader.rc = c
	local f = frame.reader():push(sealed)[1]
	local opened, err = reader:open_frame(f)
	if opened ~= pt then return "open failed: " .. tostring(err) end
	local bad = frame.session(key, string.rep("\0", 32), crypto)
	bad.rc = c
	if bad:open(f.type, f.header, flip_last(f.payload)) ~= nil then return "a bad tag was accepted" end
	return nil
end

local function chacha20_problem(v)
	local iv = string.char(v.counter % 256, math.floor(v.counter / 256) % 256,
		math.floor(v.counter / 65536) % 256, math.floor(v.counter / 16777216) % 256) .. unhex(v.nonce)
	local out, err = C4:Encrypt("ChaCha20", v.k, hex(iv), v.plaintext,
		{ key_encoding = "HEX", iv_encoding = "HEX", data_encoding = "HEX", return_encoding = "HEX" })
	if type(out) ~= "string" then return "C4:Encrypt failed: " .. tostring(err) end
	if out:lower() ~= v.ciphertext then return "C4:Encrypt gave " .. out end
	return nil
end

describe("the ChaCha20-Poly1305 oracle (" .. path .. ")", function()
	local saved_c4

	before_each(function()
		saved_c4 = rawget(_G, "C4")
		_G.C4 = c4_crypto.install({})
	end)

	after_each(function()
		_G.C4 = saved_c4
	end)

	it("has vectors of every kind", function()
		-- A shard of a large run may hold few of a kind, but never none of the AEAD ones.
		assert.is_true(#vectors > 0)
		assert.is_truthy(by_kind.aead)
		if path == DEFAULT_FILE then
			for _, kind in ipairs({ "aead", "frame", "chacha20", "poly1305" }) do
				assert.is_truthy(by_kind[kind], kind)
			end
		end
	end)

	it("seals and opens every AEAD vector as the oracle does (atv/crypto.lua, atv/poly1305.lua)", function()
		each("aead", aead_problem)
	end)

	it("seals and opens every Companion frame at the vector's counter (atv/frame.lua)", function()
		each("frame", frame_problem)
	end)

	it("computes every Poly1305 tag as the oracle does (atv/poly1305.lua)", function()
		each("poly1305", function(v)
			local tag = poly1305.mac(unhex(v.k), unhex(v.message))
			if hex(tag) ~= v.tag then return "mac gave " .. hex(tag) end
			return nil
		end)
	end)

	it("has the fake C4:Encrypt take the driver's IV layout (counter, then nonce) as RFC 8439 does", function()
		local runnable = {}
		for _, v in ipairs(by_kind.chacha20 or {}) do
			if v.expect ~= "refuse" then runnable[#runnable + 1] = v end
		end
		local saved = by_kind.chacha20
		by_kind.chacha20 = runnable
		local ok, err = pcall(each, "chacha20", chacha20_problem)
		by_kind.chacha20 = saved
		assert(ok, err)
	end)
end)
