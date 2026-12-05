-- The SRP-6a client of HAP pair-setup (docs/research/companion-protocol.md
-- section 5.2; docs/v1-design.md section 3.1): RFC 5054's 3072-bit group,
-- generator 5, SHA-512, user "Pair-Setup", the PIN as the password. The
-- formulas are srptools 1.0.1's, which pyatv uses (pyatv auth/hap_srp.py
-- SRPAuthHandler.step1/step2; srptools context.py, common.py, client.py):
--
--   k  = H(N | PAD(g))
--   x  = H(s | H(I | ":" | P))
--   A  = g^a mod N
--   u  = H(PAD(A) | PAD(B))
--   S  = (B - k * g^x)^(a + u * x) mod N
--   K  = H(S)
--   M1 = H((H(N) xor H(g)) | H(I) | s | A | B | K)
--   M2 = H(A | M1 | K)
--
-- with integers turned into bytes big-endian at minimal length, PAD() to the
-- 384 bytes of N. Three choices of research section 5.2 keep the bytes equal
-- to what both srptools and a padding implementation compute:
--   * `a` is 32 fresh random bytes (not pyatv's reuse of the Ed25519 seed),
--     drawn again until A and S both have a non-zero top byte, so that their
--     minimal and padded forms are the same 384 bytes;
--   * A is sent as those 384 bytes;
--   * B is hashed into u padded to 384 bytes and into M1 at its minimal
--     length (leading zero bytes dropped), whether the box sent it with them
--     or not: Apple's own HAP code pads in u and strips in M1, and pyatv
--     computes exactly that (docs/research/srp-padding.md, #24). A B with a
--     zero top byte (about 1 pairing in 256) is marked client.short_b, so a
--     failed pairing can say "try once more" rather than "wrong PIN".
-- B = 0 mod N is refused, as srptools refuses it.
--
-- The modular exponentiations run in lua-openssl's bn (openssl.bn: number,
-- text, totext, powmod, mul, add, sub, mod; docs/v1-design.md section 2),
-- about 18, 37 and 75 ms on the controller for A, g^x and S (P9: 220 ms for
-- a 3072-bit exponent). The hashes are crypto.sha512 (C4:Hash).
--
-- Interface:
--   srp.new(pin, opts) -> client | nil, err
--       pin: the PIN as shown on the TV (a string; a number is turned into
--       one; shorter than four characters is zero-filled, as pyatv's
--       str(pin).zfill(4)). opts.random(n) -> n bytes replaces crypto.random
--       (specs give fixed values).
--   client:step(salt, B) -> A_bytes, M1_bytes | nil, err
--       the whole computation in one call (three modexps, about 130 ms on
--       the controller).
--   client:begin(salt, B) -> true | nil, err, then client:slice() until it
--       returns true: the same computation with at most one modexp per
--       call, for a driver that runs it from a timer. slice() returns false
--       while work remains, true when client.A and client.M1 are ready, and
--       nil, err on failure.
--   client:verify(M2) -> bool, the server's proof checked in constant time.
--   client.A, client.M1, client.K (the 64-byte session key) once done;
--   client.short_b after begin(): B has a zero top byte (#24).

local crypto = require("atv.crypto")

local srp = {}

local rep, char, byte, concat = string.rep, string.char, string.byte, table.concat

local LEN = 384 -- bytes of N
local USER = "Pair-Setup"
local MAX_DRAWS = 16 -- a's drawn before giving up (each is refused with probability about 1/128)

-- RFC 5054 appendix A, the 3072-bit group's prime.
local N_HEX = concat({
	"FFFFFFFFFFFFFFFFC90FDAA22168C234C4C6628B80DC1CD129024E088A67CC74020BBEA63B139B22514A08798E3404DD",
	"EF9519B3CD3A431B302B0A6DF25F14374FE1356D6D51C245E485B576625E7EC6F44C42E9A637ED6B0BFF5CB6F406B7ED",
	"EE386BFB5A899FA5AE9F24117C4B1FE649286651ECE45B3DC2007CB8A163BF0598DA48361C55D39A69163FA8FD24CF5F",
	"83655D23DCA3AD961C62F356208552BB9ED529077096966D670C354E4ABC9804F1746C08CA18217C32905E462E36CE3B",
	"E39E772C180E86039B2783A2EC07A28FB5C55DF06F4C52C9DE2BCBF6955817183995497CEA956AE515D2261898FA0510",
	"15728E5A8AAAC42DAD33170D04507A33A85521ABDF1CBA64ECFB850458DBEF0A8AEA71575D060C7DB3970F85A6E1E4C7",
	"ABF5AE8CDB0933D71E8C94E04A25619DCEE3D2261AD2EE6BF12FFA06D98A0864D87602733EC86A64521F2B18177B200C",
	"BBE117577A615D6C770988C0BAD946E208E24FA074E5AB3143DB5BFCE0FD108E4B82D120A93AD2CAFFFFFFFFFFFFFFFF",
})

local function pad(s)
	return rep("\0", LEN - #s) .. s
end

-- An integer's bytes at minimal length (srptools' int_to_bytes).
local function minimal(s)
	return (s:gsub("^%z+", ""))
end

-- Bytewise xor, in arithmetic (no `bit` needed; only used on constants).
local function xor(a, b)
	local out = {}
	for i = 1, #a do
		local x, y, r, p = byte(a, i), byte(b, i), 0, 1
		for _ = 1, 8 do
			local xb, yb = x % 2, y % 2
			r = r + p * ((xb + yb) % 2)
			x, y, p = (x - xb) / 2, (y - yb) / 2, p * 2
		end
		out[i] = char(r)
	end
	return concat(out)
end

-- The group, computed once: N, g, k, H(N) xor H(g) and H(I).
local group
local function get_group()
	if group then
		return group
	end
	local ok, openssl = pcall(require, "openssl")
	if not ok or type(openssl) ~= "table" or type(openssl.bn) ~= "table" then
		return nil, "lua-openssl's bn is not available: " .. tostring(openssl)
	end
	local bn = openssl.bn
	local n_bytes = crypto.unhex(N_HEX)
	local k, err = crypto.sha512(n_bytes .. pad("\5"))
	local h_n, h_g, h_user
	if k then
		h_n, err = crypto.sha512(n_bytes)
	end
	if h_n then
		h_g, err = crypto.sha512("\5")
	end
	if h_g then
		h_user, err = crypto.sha512(USER)
	end
	if not h_user then
		return nil, err
	end
	group = {
		bn = bn,
		N = bn.text(n_bytes),
		g = bn.number(5),
		k = bn.text(k),
		hn_xor_hg = minimal(xor(h_n, h_g)),
		h_user = minimal(h_user),
	}
	return group
end

-- For the spec: the constants of research section 5.2.
function srp._group()
	return get_group()
end

local Client = {}
Client.__index = Client

function srp.new(pin, opts)
	if type(pin) == "number" then
		pin = string.format("%d", pin)
	end
	if type(pin) ~= "string" or pin == "" then
		return nil, "no PIN"
	end
	if #pin < 4 then
		pin = rep("0", 4 - #pin) .. pin
	end
	local g, err = get_group()
	if not g then
		return nil, err
	end
	opts = opts or {}
	return setmetatable({
		_pin = pin,
		_random = opts.random or crypto.random,
		_stage = "new",
	}, Client)
end

function Client:_fail(reason)
	self._stage, self._error = "failed", reason
	self._a, self._x, self._v = nil, nil, nil
	return nil, reason
end

function Client:begin(salt, server_public)
	if self._stage ~= "new" then
		error("srp: begin() was already called on this client", 2)
	end
	if type(salt) ~= "string" or salt == "" then
		return self:_fail("the salt is empty")
	end
	if type(server_public) ~= "string" or server_public == "" or #server_public > LEN then
		return self:_fail("the server's public key is not 1 to " .. LEN .. " bytes")
	end
	local g = group
	local bn = g.bn
	local b_mod = bn.mod(bn.text(server_public), g.N)
	if bn.totext(b_mod) == nil then
		return self:_fail("the server's public key is 0 mod N")
	end
	local inner, err = crypto.sha512(USER .. ":" .. self._pin)
	local x
	if inner then
		x, err = crypto.sha512(salt .. inner)
	end
	if not x then
		return self:_fail(err)
	end
	self._salt, self._b, self._b_mod, self._x = salt, server_public, b_mod, bn.text(x)
	self.short_b = #minimal(server_public) < LEN
	self._pin = nil
	self._draws = 0
	self._stage = "v"
	return true
end

-- One step of the computation: at most one modular exponentiation.
function Client:slice()
	local stage = self._stage
	if stage == "done" then
		return true
	elseif stage == "failed" then
		return nil, self._error
	elseif stage == "new" then
		error("srp: call begin(salt, B) before slice()", 2)
	end
	local g = group
	local bn = g.bn
	if stage == "v" then
		self._v = bn.powmod(g.g, self._x, g.N)
		self._stage = "A"
		return false
	elseif stage == "A" then
		self._draws = self._draws + 1
		if self._draws > MAX_DRAWS then
			return self:_fail("no usable private value after " .. MAX_DRAWS .. " draws")
		end
		local a_bytes, err = self._random(32)
		if type(a_bytes) ~= "string" or #a_bytes ~= 32 then
			return self:_fail("no random bytes: " .. tostring(err))
		end
		local a = bn.text(a_bytes)
		local a_pub = bn.totext(bn.powmod(g.g, a, g.N))
		if a_pub == nil or #a_pub < LEN then
			return false -- A's top byte is zero: draw again
		end
		self._a, self._a_pub = a, a_pub
		self._stage = "S"
		return false
	end
	-- stage "S"
	local u, err = crypto.sha512(self._a_pub .. pad(self._b))
	if not u then
		return self:_fail(err)
	end
	local kv = bn.mod(bn.mul(g.k, self._v), g.N)
	local base = bn.mod(bn.add(bn.sub(self._b_mod, kv), g.N), g.N) -- (B - k*v) mod N, never negative
	if bn.totext(base) == nil then
		return self:_fail("the server's public key is invalid")
	end
	local exponent = bn.add(self._a, bn.mul(bn.text(u), self._x))
	local s = bn.totext(bn.powmod(base, exponent, g.N))
	if s == nil or #s < LEN then
		self._stage = "A" -- S's top byte is zero: draw a again
		return false
	end
	local key, m1, m2
	key, err = crypto.sha512(s)
	if key then
		m1, err = crypto.sha512(g.hn_xor_hg .. g.h_user .. self._salt .. self._a_pub .. minimal(self._b) .. key)
	end
	if m1 then
		m2, err = crypto.sha512(self._a_pub .. m1 .. key)
	end
	if not m2 then
		return self:_fail(err)
	end
	self.A, self.M1, self.K, self._m2 = self._a_pub, m1, key, m2
	self._a, self._x, self._v = nil, nil, nil
	self._stage = "done"
	return true
end

function Client:step(salt, server_public)
	local ok, err = self:begin(salt, server_public)
	if not ok then
		return nil, err
	end
	while true do
		local done
		done, err = self:slice()
		if done == nil then
			return nil, err
		elseif done then
			return self.A, self.M1
		end
	end
end

function Client:verify(m2)
	return self._stage == "done" and crypto.ct_equal(m2, self._m2)
end

return srp
