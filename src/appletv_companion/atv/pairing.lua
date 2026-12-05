-- Pair-setup (M1-M6) and pair-verify (M1-M4) of the Companion protocol, as two pure state machines
-- (docs/v1-design.md section 3.3; the wire spec is docs/research/companion-protocol.md sections 4 to 6).
--
-- No I/O, no timers, no globals: a machine is handed a send(frame_type, message) function, where
-- message is a plain table the caller turns into OPACK (atv/companion.lua adds _x and frames it), and
-- is fed what the Apple TV answers with machine:on_frame(frame_type, message), message being the
-- decoded OPACK dict. It reports exactly once, through on_done(result) or on_error(reason, info).
--
--   local m = pairing.setup(pin_supplier, { send = fn, on_done = fn, on_error = fn, name = "..." })
--   m:start()                         -- sends M1 (PS_Start); the Apple TV shows a PIN
--   -- M2 arrives: pin_supplier(cb) is called; later the driver calls cb("1234"), which sends M3
--   -- (at once, or after the SRP slices when opts.defer is given). cb returns true, or false and
--   -- "bad_pin" for a PIN that is not four digits (nothing was sent: call cb again), or false and
--   -- "not_waiting".
--   -- on_done({ ltsk, ltpk, atv_id, atv_ltpk, client_id, atv_info })
--
--   local v = pairing.verify(credentials, { send = fn, on_done = fn, on_error = fn })
--   v:start()                         -- sends M1 (PV_Start)
--   -- on_done({ read_key, write_key }): the session keys of research section 2.3
--
-- Credentials (all byte strings): ltsk = our Ed25519 seed (32), ltpk = our Ed25519 public key (32),
-- atv_id = the Apple TV's pairing identifier exactly as it sent it in M6, atv_ltpk = its Ed25519
-- public key (32), client_id = our pairing identifier (36 ASCII bytes, a UUID). atv_info is the
-- decoded OPACK of M6's tag 17 (name, model, ...) when the box sends one, else nil.
--
-- Reasons given to on_error: the TLV error codes of research section 4 by name ("unknown",
-- "authentication", "backoff", "max_peers", "max_tries", "unavailable", "busy"; info.code, info.seq
-- and, with BackOff, info.backoff in seconds), "wrong_pin" (Authentication in pair-setup M4),
-- "proof" (the box's M4 proof is wrong), "decrypt" (M6 or verify M2 does not decrypt), "signature"
-- (an Ed25519 signature fails), "identity" (verify M2 names another Apple TV), "protocol" (a message
-- that is malformed or carries _em; info.detail), "srp" (the SRP client refused the box's values),
-- "credentials" (stored credentials incomplete) and "cancelled" (machine:cancel()).
--
-- Where this departs from pyatv 0.18.0 (local/ref/pyatv, MIT, read and cited, not copied):
--   * It checks the box's M4 proof against M2 = H(A | M1 | K), as aiohomekit does; pyatv only logs it
--     (pyatv/auth/hap_srp.py SRPAuthHandler.step2, protocols/companion/auth.py finish_pairing).
--   * It verifies M6's signature over AccessoryX | atv_id | atv_ltpk (the HAP pair-setup rule, and
--     what pyatv's own server model signs, protocols/companion/server_auth.py _m5_setup); pyatv leaves
--     it as a TODO (hap_srp.py step4).
--   * It reads M4 of pair-verify and fails on an Error item (pyatv: "TODO: check status code",
--     auth.py CompanionPairVerifyProcedure.verify_credentials), and checks every SeqNo.
-- Everything else follows pyatv: the TLV items and their order, _pwTy = 1 on every pair-setup frame,
-- _auTy = 4 on verify M1, the nonces "PS-Msg05/06" and "PV-Msg02/03" after four zero bytes, the HKDF
-- salts and infos, and the signed byte strings (hap_srp.py verify1, verify2, step3, step4).
--
-- Collaborators (docs/v1-design.md sections 3.1 and 3.2), each replaceable through opts for specs:
-- opts.crypto (atv.crypto), opts.srp (atv.srp), opts.opack (atv.opack), opts.tlv8 (atv.tlv8).

local pairing = {}

pairing.PS_START = 0x03
pairing.PS_NEXT = 0x04
pairing.PV_START = 0x05
pairing.PV_NEXT = 0x06

-- TLV8 item types (research section 4; pyatv auth/hap_tlv8.py TlvValue).
local T_METHOD, T_IDENTIFIER, T_SALT, T_PUBLIC_KEY, T_PROOF = 0x00, 0x01, 0x02, 0x03, 0x04
local T_ENCRYPTED, T_SEQ, T_ERROR, T_BACKOFF, T_SIGNATURE, T_NAME = 0x05, 0x06, 0x07, 0x08, 0x0A, 0x11
local T_DEVICE_INFO = 0x11

local ERROR_NAMES = {
	[1] = "unknown", [2] = "authentication", [3] = "backoff", [4] = "max_peers",
	[5] = "max_tries", [6] = "unavailable", [7] = "busy",
}

pairing.DEFAULT_NAME = "Control4 Companion"

local ZERO4 = "\0\0\0\0"

-- Name of a TLV error code, as on_error reports it.
function pairing.error_name(code)
	return ERROR_NAMES[code] or "unknown"
end

local function le_int(bytes)
	local n = 0
	for i = #bytes, 1, -1 do
		n = n * 256 + bytes:byte(i)
	end
	return n
end

-- The bytes of an OPACK value that should be data: atv.opack decodes data as { __data = bytes }.
local function as_bytes(value)
	if type(value) == "string" then
		return value
	end
	if type(value) == "table" and type(value.__data) == "string" then
		return value.__data
	end
	return nil
end

-- A version 4 UUID, lower case, from 16 random bytes (pyatv: str(uuid.uuid4()), hap_srp.py).
local function uuid4(random16)
	local b = { random16:byte(1, 16) }
	b[7] = (b[7] % 16) + 0x40
	b[9] = (b[9] % 64) + 0x80
	local hex = {}
	for i = 1, 16 do
		hex[i] = string.format("%02x", b[i])
	end
	local h = table.concat(hex)
	return h:sub(1, 8) .. "-" .. h:sub(9, 12) .. "-" .. h:sub(13, 16) .. "-" .. h:sub(17, 20) .. "-" .. h:sub(21, 32)
end

local Machine = {}
Machine.__index = Machine

local function new_machine(kind, opts)
	opts = opts or {}
	local m = setmetatable({
		kind = kind,
		state = "idle",
		finished = false,
		send = opts.send,
		on_done = opts.on_done,
		on_error = opts.on_error,
		crypto = opts.crypto or require("atv.crypto"),
		opack = opts.opack or require("atv.opack"),
		tlv8 = opts.tlv8 or require("atv.tlv8"),
		srp = opts.srp,
	}, Machine)
	return m
end

-- Drop every secret the machine still holds (the result handed to on_done is the caller's).
function Machine:_wipe()
	self.eph_private, self.shared, self.pv, self.srp_client = nil, nil, nil, nil
	self.enc, self.accessory_x, self.salt, self.server_pub = nil, nil, nil, nil
end

function Machine:_fail(reason, info)
	if self.finished then
		return
	end
	self.finished = true
	self.state = "failed"
	self:_wipe()
	if self.on_error then
		self.on_error(reason, info or {})
	end
end

function Machine:_done(result)
	if self.finished then
		return
	end
	self.finished = true
	self.state = "done"
	self:_wipe()
	if self.on_done then
		self.on_done(result)
	end
end

function Machine:_send(frame_type, message)
	self.send(frame_type, message)
end

-- Stop the machine; on_error("cancelled") unless it already finished.
function Machine:cancel()
	self:_fail("cancelled")
end

function Machine:_tlv(items)
	return self.opack.data(self.tlv8.encode(items))
end

-- The TLV map inside a pairing answer, checked for its SeqNo; on any problem, nil, reason, info.
function Machine:_pairing_data(message, seq)
	if type(message) ~= "table" then
		return nil, "protocol", { detail = "answer is not a dict" }
	end
	if message._em ~= nil then
		return nil, "protocol", { detail = "error answer", message = tostring(message._em) }
	end
	local pd = as_bytes(message._pd)
	if pd == nil or pd == "" then
		return nil, "protocol", { detail = "no pairing data" }
	end
	local tlv, err = self.tlv8.decode(pd)
	if type(tlv) ~= "table" then
		return nil, "protocol", { detail = "bad TLV: " .. tostring(err) }
	end
	local got_seq = tlv[T_SEQ] and tlv[T_SEQ]:byte(1) or nil
	if tlv[T_ERROR] then
		local code = tlv[T_ERROR]:byte(1) or 0
		local info = { code = code, seq = got_seq }
		if tlv[T_BACKOFF] then
			info.backoff = le_int(tlv[T_BACKOFF])
		end
		return nil, pairing.error_name(code), info
	end
	if got_seq ~= seq then
		return nil, "protocol", { detail = string.format("SeqNo %s, expected %d", tostring(got_seq), seq) }
	end
	return tlv
end

-------------------------------------------------------------------------------------------------------
-- Pair-setup (research section 5)
-------------------------------------------------------------------------------------------------------

local Setup = setmetatable({}, { __index = Machine })
Setup.__index = Setup

-- opts: send, on_done, on_error, name (shown in the Apple TV's list of remotes; default
-- pairing.DEFAULT_NAME), ltsk (reuse this Ed25519 seed instead of a fresh one), client_id (reuse
-- this pairing identifier, as pyatv does when credentials exist: protocol.py CompanionProtocol.start),
-- defer (a function(fn) that runs fn later, from a timer: with it the SRP work after the PIN runs one
-- modexp per call through atv/srp.lua's begin and slice; without it, in one call to client:step),
-- srp_opts (handed to srp.new; specs give a fixed random there).
function pairing.setup(pin_supplier, opts)
	assert(type(pin_supplier) == "function", "pairing.setup needs a pin_supplier function")
	opts = opts or {}
	local m = setmetatable(new_machine("setup", opts), Setup)
	m.srp = opts.srp or require("atv.srp")
	m.srp_opts = opts.srp_opts
	m.defer = opts.defer
	m.pin_supplier = pin_supplier
	m.name = opts.name or pairing.DEFAULT_NAME
	m.ltsk = opts.ltsk
	m.client_id = opts.client_id
	return m
end

function Setup:start()
	assert(self.state == "idle", "pairing machine already started")
	assert(type(self.send) == "function", "pairing machine needs send")
	self.state = "m2"
	self:_send(pairing.PS_START, {
		_pd = self:_tlv({ { T_METHOD, "\0" }, { T_SEQ, "\1" } }),
		_pwTy = 1,
	})
end

-- Feed one frame from the Apple TV. Returns false for a frame that is not part of pair-setup.
function Setup:on_frame(frame_type, message)
	if self.finished or frame_type ~= pairing.PS_NEXT then
		return false
	end
	if self.state == "m2" then
		self:_m2(message)
	elseif self.state == "m4" then
		self:_m4(message)
	elseif self.state == "m6" then
		self:_m6(message)
	elseif self.state == "pin" or self.state == "srp" then
		-- Nothing is expected while the PIN is typed or M3 computed; an error item from the box ends it.
		local tlv, reason, info = self:_pairing_data(message, 2)
		if not tlv and reason ~= "protocol" then
			self:_fail(reason, info)
		end
	end
	return true
end

function Setup:_m2(message)
	local tlv, reason, info = self:_pairing_data(message, 2)
	if not tlv then
		return self:_fail(reason, info)
	end
	local salt, server_pub = tlv[T_SALT], tlv[T_PUBLIC_KEY]
	if not salt or salt == "" or not server_pub or server_pub == "" or #server_pub > 384 then
		return self:_fail("protocol", { detail = "M2 without salt or public key" })
	end
	self.salt, self.server_pub = salt, server_pub
	self.state = "pin"
	self.pin_supplier(function(pin)
		return self:_pin(pin)
	end)
end

local function normalize_pin(pin)
	if type(pin) == "number" and pin >= 0 and pin <= 9999 and pin == math.floor(pin) then
		return string.format("%04d", pin)
	end
	if type(pin) == "string" then
		pin = pin:match("^%s*(%d%d%d%d)%s*$")
		return pin
	end
	return nil
end

function Setup:_pin(pin)
	if self.state ~= "pin" or self.finished then
		return false, "not_waiting"
	end
	local normalized = normalize_pin(pin)
	if not normalized then
		return false, "bad_pin"
	end
	local client, err = self.srp.new(normalized, self.srp_opts)
	if not client then
		self:_fail("srp", { detail = tostring(err) })
		return true
	end
	self.srp_client = client
	if self.defer and client.begin then
		-- One modexp per call, each from the driver's timer (atv/srp.lua begin and slice).
		self.state = "srp"
		local ok, begin_err = client:begin(self.salt, self.server_pub)
		if not ok then
			self:_fail("srp", { detail = tostring(begin_err) })
			return true
		end
		local function slice()
			if self.finished then
				return
			end
			local done, slice_err = client:slice()
			if done == nil then
				return self:_fail("srp", { detail = tostring(slice_err) })
			elseif done then
				return self:_m3(client.A, client.M1)
			end
			self.defer(slice)
		end
		self.defer(slice)
		return true
	end
	local client_pub, proof = client:step(self.salt, self.server_pub)
	if not client_pub then
		self:_fail("srp", { detail = tostring(proof) })
		return true
	end
	self:_m3(client_pub, proof)
	return true
end

function Setup:_m3(client_pub, proof)
	self.state = "m4"
	self:_send(pairing.PS_NEXT, {
		_pd = self:_tlv({ { T_SEQ, "\3" }, { T_PUBLIC_KEY, client_pub }, { T_PROOF, proof } }),
		_pwTy = 1,
	})
end

function Setup:_m4(message)
	local tlv, reason, info = self:_pairing_data(message, 4)
	-- A B with a zero top byte (about 1 pairing in 256, #24) is the one case
	-- where an Apple TV might hash it differently: say so, so the driver can
	-- ask for one more try rather than blaming the PIN.
	local short_b = self.srp_client and self.srp_client.short_b or nil
	if not tlv then
		if reason == "authentication" then
			reason = "wrong_pin"
		end
		info = info or {}
		info.short_b = short_b
		return self:_fail(reason, info)
	end
	local box_proof = tlv[T_PROOF]
	if not box_proof or not self.srp_client:verify(box_proof) then
		return self:_fail("proof", { short_b = short_b })
	end
	local crypto = self.crypto
	local k = self.srp_client.K
	self.enc = crypto.hkdf_sha512(k, "Pair-Setup-Encrypt-Salt", "Pair-Setup-Encrypt-Info", 32)
	local controller_x = crypto.hkdf_sha512(k, "Pair-Setup-Controller-Sign-Salt", "Pair-Setup-Controller-Sign-Info", 32)
	self.accessory_x = crypto.hkdf_sha512(k, "Pair-Setup-Accessory-Sign-Salt", "Pair-Setup-Accessory-Sign-Info", 32)
	self.srp_client = nil

	local ltsk = self.ltsk
	local ltpk
	if ltsk then
		ltpk = crypto.ed25519_public(ltsk)
	else
		ltsk, ltpk = crypto.ed25519_keypair()
	end
	local client_id = self.client_id or uuid4(crypto.random(16))
	self.ltsk, self.ltpk, self.client_id = ltsk, ltpk, client_id

	local signature = crypto.ed25519_sign(ltsk, controller_x .. client_id .. ltpk)
	local inner = self.tlv8.encode({
		{ T_IDENTIFIER, client_id },
		{ T_PUBLIC_KEY, ltpk },
		{ T_SIGNATURE, signature },
		{ T_NAME, self.opack.encode({ name = self.name }) },
	})
	local sealed = crypto.aead_seal(self.enc, ZERO4 .. "PS-Msg05", inner, nil)
	self.state = "m6"
	self:_send(pairing.PS_NEXT, {
		_pd = self:_tlv({ { T_SEQ, "\5" }, { T_ENCRYPTED, sealed } }),
		_pwTy = 1,
	})
end

function Setup:_m6(message)
	local tlv, reason, info = self:_pairing_data(message, 6)
	if not tlv then
		return self:_fail(reason, info)
	end
	local sealed = tlv[T_ENCRYPTED]
	local inner = sealed and self.crypto.aead_open(self.enc, ZERO4 .. "PS-Msg06", sealed, nil)
	if not inner then
		return self:_fail("decrypt")
	end
	local box = self.tlv8.decode(inner)
	if type(box) ~= "table" then
		return self:_fail("protocol", { detail = "M6 inner TLV" })
	end
	local atv_id, atv_ltpk, signature = box[T_IDENTIFIER], box[T_PUBLIC_KEY], box[T_SIGNATURE]
	if not atv_id or atv_id == "" or not atv_ltpk or #atv_ltpk ~= 32 or not signature or #signature ~= 64 then
		return self:_fail("protocol", { detail = "M6 without identifier, key or signature" })
	end
	if not self.crypto.ed25519_verify(atv_ltpk, self.accessory_x .. atv_id .. atv_ltpk, signature) then
		return self:_fail("signature")
	end
	local atv_info
	if box[T_DEVICE_INFO] then
		local decoded = self.opack.decode(box[T_DEVICE_INFO])
		if type(decoded) == "table" then
			atv_info = decoded
		end
	end
	self:_done({
		ltsk = self.ltsk,
		ltpk = self.ltpk,
		atv_id = atv_id,
		atv_ltpk = atv_ltpk,
		client_id = self.client_id,
		atv_info = atv_info,
	})
end

-------------------------------------------------------------------------------------------------------
-- Pair-verify (research section 6)
-------------------------------------------------------------------------------------------------------

local Verify = setmetatable({}, { __index = Machine })
Verify.__index = Verify

local function usable(credentials)
	return type(credentials) == "table"
		and type(credentials.ltsk) == "string" and #credentials.ltsk == 32
		and type(credentials.atv_ltpk) == "string" and #credentials.atv_ltpk == 32
		and type(credentials.atv_id) == "string" and credentials.atv_id ~= ""
		and type(credentials.client_id) == "string" and credentials.client_id ~= ""
end

-- opts: send, on_done, on_error.
function pairing.verify(credentials, opts)
	local m = setmetatable(new_machine("verify", opts), Verify)
	m.credentials = credentials
	return m
end

function Verify:start()
	assert(self.state == "idle", "pairing machine already started")
	assert(type(self.send) == "function", "pairing machine needs send")
	if not usable(self.credentials) then
		return self:_fail("credentials")
	end
	local private, public = self.crypto.x25519_keypair()
	self.eph_private, self.eph_public = private, public
	self.state = "m2"
	self:_send(pairing.PV_START, {
		_pd = self:_tlv({ { T_SEQ, "\1" }, { T_PUBLIC_KEY, public } }),
		_auTy = 4,
	})
end

-- Feed one frame from the Apple TV. Returns false for a frame that is not part of pair-verify.
function Verify:on_frame(frame_type, message)
	if self.finished or frame_type ~= pairing.PV_NEXT then
		return false
	end
	if self.state == "m2" then
		self:_m2(message)
	elseif self.state == "m4" then
		self:_m4(message)
	end
	return true
end

function Verify:_m2(message)
	local tlv, reason, info = self:_pairing_data(message, 2)
	if not tlv then
		return self:_fail(reason, info)
	end
	local crypto, creds = self.crypto, self.credentials
	local box_pub, sealed = tlv[T_PUBLIC_KEY], tlv[T_ENCRYPTED]
	if not box_pub or #box_pub ~= 32 or not sealed then
		return self:_fail("protocol", { detail = "M2 without public key or encrypted data" })
	end
	local shared, err = crypto.x25519(self.eph_private, box_pub)
	if not shared then
		return self:_fail("protocol", { detail = "X25519: " .. tostring(err) })
	end
	self.shared = shared
	self.pv = crypto.hkdf_sha512(shared, "Pair-Verify-Encrypt-Salt", "Pair-Verify-Encrypt-Info", 32)
	local inner = crypto.aead_open(self.pv, ZERO4 .. "PV-Msg02", sealed, nil)
	if not inner then
		return self:_fail("decrypt")
	end
	local box = self.tlv8.decode(inner)
	if type(box) ~= "table" or not box[T_IDENTIFIER] or not box[T_SIGNATURE] then
		return self:_fail("protocol", { detail = "M2 inner TLV" })
	end
	if box[T_IDENTIFIER] ~= creds.atv_id then
		return self:_fail("identity")
	end
	if not crypto.ed25519_verify(creds.atv_ltpk, box_pub .. creds.atv_id .. self.eph_public, box[T_SIGNATURE]) then
		return self:_fail("signature")
	end
	local signature = crypto.ed25519_sign(creds.ltsk, self.eph_public .. creds.client_id .. box_pub)
	local reply = self.tlv8.encode({ { T_IDENTIFIER, creds.client_id }, { T_SIGNATURE, signature } })
	local reply_sealed = crypto.aead_seal(self.pv, ZERO4 .. "PV-Msg03", reply, nil)
	self.state = "m4"
	self:_send(pairing.PV_NEXT, {
		_pd = self:_tlv({ { T_SEQ, "\3" }, { T_ENCRYPTED, reply_sealed } }),
	})
end

function Verify:_m4(message)
	local tlv, reason, info = self:_pairing_data(message, 4)
	if not tlv then
		return self:_fail(reason, info)
	end
	local crypto = self.crypto
	local keys = {
		write_key = crypto.hkdf_sha512(self.shared, "", "ClientEncrypt-main", 32),
		read_key = crypto.hkdf_sha512(self.shared, "", "ServerEncrypt-main", 32),
	}
	self:_done(keys)
end

return pairing
