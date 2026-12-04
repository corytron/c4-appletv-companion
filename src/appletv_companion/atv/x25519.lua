-- X25519 (RFC 7748, section 5) in plain Lua 5.1: the Diffie-Hellman function
-- of pair-verify, whose shared secret lua-openssl 0.8.5 cannot compute on the
-- controller (pkey.derive refuses X25519 keys: docs/research/
-- controller-probes-2026-12-04.md, P11; docs/v1-design.md section 2).
--
-- Our own code, written from RFC 7748: the Montgomery ladder of section 5,
-- the field GF(2^255 - 19) held as 16 limbs of 16 bits in Lua numbers (the
-- layout TweetNaCl, public domain, uses; no code taken from it). Every
-- intermediate value stays an exact integer below 2^53, so the arithmetic
-- needs neither `bit` nor 64-bit integers and runs the same under PUC Lua 5.1
-- and LuaJIT. The multiply and the square are written out term by term
-- (generated once, then kept as source): in plain Lua, locals are much faster
-- than table slots, and this is the inner loop of the whole module.
--
-- Bounds that keep every value exact (checked against openssl in the spec):
--   * mul and sqr take limbs of magnitude below 2^18 (sums and differences of
--     their own outputs); a column then stays below 2^9.2 * 2^36 < 2^46, and
--     after the carry chain every output limb is in [0, 2^16) except the
--     second, which may be a little outside it (below 2^16 + 2^13).
--   * mul_a24 takes a mul output and carries the same way.
-- No branch and no table index depends on a secret bit: the conditional swap
-- is arithmetic (RFC 7748's cswap), and the final reduction selects
-- arithmetically too. Lua itself promises no constant time; the accepted risk
-- is in docs/research/crypto-feasibility.md section 6.
--
-- Interface (byte strings throughout):
--   x25519.scalarmult(k32, u32) -> 32 bytes   RFC 7748's X25519(k, u), with
--       the scalar clamped and the u-coordinate's top bit masked as section 5
--       says. It returns the all-zero string for a low-order u; the caller
--       (crypto.x25519) refuses that.
--   x25519.public(k32) -> 32 bytes            X25519(k, 9), the public key.
-- A k or u that is not a 32-byte string is a programming error and raises.

local x25519 = {}

local byte, char, concat = string.byte, string.char, table.concat
local unpack = unpack

-- A field element: 16 limbs, least significant first, each nominally 16 bits.
local function fe()
	return { 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 }
end

-- o = a * b mod p, carried. 2^256 = 38 (mod p), so the columns of weight
-- 2^256 and up fold into the low ones times 38. o may be a or b.
local function mul(o, a, b)
	local a1, a2, a3, a4, a5, a6, a7, a8, a9, a10, a11, a12, a13, a14, a15, a16 = unpack(a, 1, 16)
	local b1, b2, b3, b4, b5, b6, b7, b8, b9, b10, b11, b12, b13, b14, b15, b16 = unpack(b, 1, 16)
	local c1 = a1*b1 + 38 * (a2*b16 + a3*b15 + a4*b14 + a5*b13 + a6*b12 + a7*b11 + a8*b10 + a9*b9
		+ a10*b8 + a11*b7 + a12*b6 + a13*b5 + a14*b4 + a15*b3 + a16*b2)
	local c2 = a1*b2 + a2*b1 + 38 * (a3*b16 + a4*b15 + a5*b14 + a6*b13 + a7*b12 + a8*b11 + a9*b10
		+ a10*b9 + a11*b8 + a12*b7 + a13*b6 + a14*b5 + a15*b4 + a16*b3)
	local c3 = a1*b3 + a2*b2 + a3*b1 + 38 * (a4*b16 + a5*b15 + a6*b14 + a7*b13 + a8*b12 + a9*b11
		+ a10*b10 + a11*b9 + a12*b8 + a13*b7 + a14*b6 + a15*b5 + a16*b4)
	local c4 = a1*b4 + a2*b3 + a3*b2 + a4*b1 + 38 * (a5*b16 + a6*b15 + a7*b14 + a8*b13 + a9*b12
		+ a10*b11 + a11*b10 + a12*b9 + a13*b8 + a14*b7 + a15*b6 + a16*b5)
	local c5 = a1*b5 + a2*b4 + a3*b3 + a4*b2 + a5*b1 + 38 * (a6*b16 + a7*b15 + a8*b14 + a9*b13
		+ a10*b12 + a11*b11 + a12*b10 + a13*b9 + a14*b8 + a15*b7 + a16*b6)
	local c6 = a1*b6 + a2*b5 + a3*b4 + a4*b3 + a5*b2 + a6*b1 + 38 * (a7*b16 + a8*b15 + a9*b14
		+ a10*b13 + a11*b12 + a12*b11 + a13*b10 + a14*b9 + a15*b8 + a16*b7)
	local c7 = a1*b7 + a2*b6 + a3*b5 + a4*b4 + a5*b3 + a6*b2 + a7*b1 + 38 * (a8*b16 + a9*b15
		+ a10*b14 + a11*b13 + a12*b12 + a13*b11 + a14*b10 + a15*b9 + a16*b8)
	local c8 = a1*b8 + a2*b7 + a3*b6 + a4*b5 + a5*b4 + a6*b3 + a7*b2 + a8*b1 + 38 * (a9*b16
		+ a10*b15 + a11*b14 + a12*b13 + a13*b12 + a14*b11 + a15*b10 + a16*b9)
	local c9 = a1*b9 + a2*b8 + a3*b7 + a4*b6 + a5*b5 + a6*b4 + a7*b3 + a8*b2 + a9*b1 + 38 * (a10*b16
		+ a11*b15 + a12*b14 + a13*b13 + a14*b12 + a15*b11 + a16*b10)
	local c10 = a1*b10 + a2*b9 + a3*b8 + a4*b7 + a5*b6 + a6*b5 + a7*b4 + a8*b3 + a9*b2 + a10*b1
		+ 38 * (a11*b16 + a12*b15 + a13*b14 + a14*b13 + a15*b12 + a16*b11)
	local c11 = a1*b11 + a2*b10 + a3*b9 + a4*b8 + a5*b7 + a6*b6 + a7*b5 + a8*b4 + a9*b3 + a10*b2
		+ a11*b1 + 38 * (a12*b16 + a13*b15 + a14*b14 + a15*b13 + a16*b12)
	local c12 = a1*b12 + a2*b11 + a3*b10 + a4*b9 + a5*b8 + a6*b7 + a7*b6 + a8*b5 + a9*b4 + a10*b3
		+ a11*b2 + a12*b1 + 38 * (a13*b16 + a14*b15 + a15*b14 + a16*b13)
	local c13 = a1*b13 + a2*b12 + a3*b11 + a4*b10 + a5*b9 + a6*b8 + a7*b7 + a8*b6 + a9*b5 + a10*b4
		+ a11*b3 + a12*b2 + a13*b1 + 38 * (a14*b16 + a15*b15 + a16*b14)
	local c14 = a1*b14 + a2*b13 + a3*b12 + a4*b11 + a5*b10 + a6*b9 + a7*b8 + a8*b7 + a9*b6 + a10*b5
		+ a11*b4 + a12*b3 + a13*b2 + a14*b1 + 38 * (a15*b16 + a16*b15)
	local c15 = a1*b15 + a2*b14 + a3*b13 + a4*b12 + a5*b11 + a6*b10 + a7*b9 + a8*b8 + a9*b7 + a10*b6
		+ a11*b5 + a12*b4 + a13*b3 + a14*b2 + a15*b1 + 38 * (a16*b16)
	local c16 = a1*b16 + a2*b15 + a3*b14 + a4*b13 + a5*b12 + a6*b11 + a7*b10 + a8*b9 + a9*b8
		+ a10*b7 + a11*b6 + a12*b5 + a13*b4 + a14*b3 + a15*b2 + a16*b1
	local r
	r = c1 % 65536; c2 = c2 + (c1 - r) / 65536; c1 = r
	r = c2 % 65536; c3 = c3 + (c2 - r) / 65536; c2 = r
	r = c3 % 65536; c4 = c4 + (c3 - r) / 65536; c3 = r
	r = c4 % 65536; c5 = c5 + (c4 - r) / 65536; c4 = r
	r = c5 % 65536; c6 = c6 + (c5 - r) / 65536; c5 = r
	r = c6 % 65536; c7 = c7 + (c6 - r) / 65536; c6 = r
	r = c7 % 65536; c8 = c8 + (c7 - r) / 65536; c7 = r
	r = c8 % 65536; c9 = c9 + (c8 - r) / 65536; c8 = r
	r = c9 % 65536; c10 = c10 + (c9 - r) / 65536; c9 = r
	r = c10 % 65536; c11 = c11 + (c10 - r) / 65536; c10 = r
	r = c11 % 65536; c12 = c12 + (c11 - r) / 65536; c11 = r
	r = c12 % 65536; c13 = c13 + (c12 - r) / 65536; c12 = r
	r = c13 % 65536; c14 = c14 + (c13 - r) / 65536; c13 = r
	r = c14 % 65536; c15 = c15 + (c14 - r) / 65536; c14 = r
	r = c15 % 65536; c16 = c16 + (c15 - r) / 65536; c15 = r
	r = c16 % 65536; c1 = c1 + 38 * ((c16 - r) / 65536); c16 = r
	r = c1 % 65536; c2 = c2 + (c1 - r) / 65536; c1 = r
	o[1], o[2], o[3], o[4], o[5], o[6], o[7], o[8] = c1, c2, c3, c4, c5, c6, c7, c8
	o[9], o[10], o[11], o[12], o[13], o[14], o[15], o[16] = c9, c10, c11, c12, c13, c14, c15, c16
end

-- o = a^2 mod p, carried: the products a_i * a_j (i < j) once, doubled.
local function sqr(o, a)
	local a1, a2, a3, a4, a5, a6, a7, a8, a9, a10, a11, a12, a13, a14, a15, a16 = unpack(a, 1, 16)
	local d1, d2, d3, d4, d5, d6, d7, d8 = 2 * a1, 2 * a2, 2 * a3, 2 * a4, 2 * a5, 2 * a6, 2 * a7, 2 * a8
	local d9, d10, d11, d12, d13, d14, d15 = 2 * a9, 2 * a10, 2 * a11, 2 * a12, 2 * a13, 2 * a14, 2 * a15
	local c1 = a1*a1 + 38 * (d2*a16 + d3*a15 + d4*a14 + d5*a13 + d6*a12 + d7*a11 + d8*a10 + a9*a9)
	local c2 = d1*a2 + 38 * (d3*a16 + d4*a15 + d5*a14 + d6*a13 + d7*a12 + d8*a11 + d9*a10)
	local c3 = d1*a3 + a2*a2 + 38 * (d4*a16 + d5*a15 + d6*a14 + d7*a13 + d8*a12 + d9*a11 + a10*a10)
	local c4 = d1*a4 + d2*a3 + 38 * (d5*a16 + d6*a15 + d7*a14 + d8*a13 + d9*a12 + d10*a11)
	local c5 = d1*a5 + d2*a4 + a3*a3 + 38 * (d6*a16 + d7*a15 + d8*a14 + d9*a13 + d10*a12 + a11*a11)
	local c6 = d1*a6 + d2*a5 + d3*a4 + 38 * (d7*a16 + d8*a15 + d9*a14 + d10*a13 + d11*a12)
	local c7 = d1*a7 + d2*a6 + d3*a5 + a4*a4 + 38 * (d8*a16 + d9*a15 + d10*a14 + d11*a13 + a12*a12)
	local c8 = d1*a8 + d2*a7 + d3*a6 + d4*a5 + 38 * (d9*a16 + d10*a15 + d11*a14 + d12*a13)
	local c9 = d1*a9 + d2*a8 + d3*a7 + d4*a6 + a5*a5 + 38 * (d10*a16 + d11*a15 + d12*a14 + a13*a13)
	local c10 = d1*a10 + d2*a9 + d3*a8 + d4*a7 + d5*a6 + 38 * (d11*a16 + d12*a15 + d13*a14)
	local c11 = d1*a11 + d2*a10 + d3*a9 + d4*a8 + d5*a7 + a6*a6 + 38 * (d12*a16 + d13*a15 + a14*a14)
	local c12 = d1*a12 + d2*a11 + d3*a10 + d4*a9 + d5*a8 + d6*a7 + 38 * (d13*a16 + d14*a15)
	local c13 = d1*a13 + d2*a12 + d3*a11 + d4*a10 + d5*a9 + d6*a8 + a7*a7 + 38 * (d14*a16 + a15*a15)
	local c14 = d1*a14 + d2*a13 + d3*a12 + d4*a11 + d5*a10 + d6*a9 + d7*a8 + 38 * (d15*a16)
	local c15 = d1*a15 + d2*a14 + d3*a13 + d4*a12 + d5*a11 + d6*a10 + d7*a9 + a8*a8 + 38 * (a16*a16)
	local c16 = d1*a16 + d2*a15 + d3*a14 + d4*a13 + d5*a12 + d6*a11 + d7*a10 + d8*a9
	local r
	r = c1 % 65536; c2 = c2 + (c1 - r) / 65536; c1 = r
	r = c2 % 65536; c3 = c3 + (c2 - r) / 65536; c2 = r
	r = c3 % 65536; c4 = c4 + (c3 - r) / 65536; c3 = r
	r = c4 % 65536; c5 = c5 + (c4 - r) / 65536; c4 = r
	r = c5 % 65536; c6 = c6 + (c5 - r) / 65536; c5 = r
	r = c6 % 65536; c7 = c7 + (c6 - r) / 65536; c6 = r
	r = c7 % 65536; c8 = c8 + (c7 - r) / 65536; c7 = r
	r = c8 % 65536; c9 = c9 + (c8 - r) / 65536; c8 = r
	r = c9 % 65536; c10 = c10 + (c9 - r) / 65536; c9 = r
	r = c10 % 65536; c11 = c11 + (c10 - r) / 65536; c10 = r
	r = c11 % 65536; c12 = c12 + (c11 - r) / 65536; c11 = r
	r = c12 % 65536; c13 = c13 + (c12 - r) / 65536; c12 = r
	r = c13 % 65536; c14 = c14 + (c13 - r) / 65536; c13 = r
	r = c14 % 65536; c15 = c15 + (c14 - r) / 65536; c14 = r
	r = c15 % 65536; c16 = c16 + (c15 - r) / 65536; c15 = r
	r = c16 % 65536; c1 = c1 + 38 * ((c16 - r) / 65536); c16 = r
	r = c1 % 65536; c2 = c2 + (c1 - r) / 65536; c1 = r
	o[1], o[2], o[3], o[4], o[5], o[6], o[7], o[8] = c1, c2, c3, c4, c5, c6, c7, c8
	o[9], o[10], o[11], o[12], o[13], o[14], o[15], o[16] = c9, c10, c11, c12, c13, c14, c15, c16
end

local function add(o, a, b)
	for i = 1, 16 do
		o[i] = a[i] + b[i]
	end
end

local function sub(o, a, b)
	for i = 1, 16 do
		o[i] = a[i] - b[i]
	end
end

-- o = a * 121665, carried (121665 = (486662 - 2) / 4, RFC 7748's a24).
local function mul_a24(o, a)
	local c = 0
	for i = 1, 16 do
		local v = a[i] * 121665 + c
		local r = v % 65536
		o[i] = r
		c = (v - r) / 65536
	end
	local v = o[1] + 38 * c
	local r = v % 65536
	o[1] = r
	o[2] = o[2] + (v - r) / 65536
end

-- RFC 7748's cswap: swaps a and b when s is 1, leaves them when s is 0,
-- without a branch.
local function cswap(s, a, b)
	for i = 1, 16 do
		local d = s * (a[i] - b[i])
		a[i] = a[i] - d
		b[i] = b[i] + d
	end
end

local function sqr_n(o, a, n)
	sqr(o, a)
	for _ = 2, n do
		sqr(o, o)
	end
end

-- o = a^(p - 2) = 1 / a (mod p), by the usual chain of 254 squarings and 11
-- multiplications (p - 2 = 2^255 - 21).
local function invert(o, a)
	local z2, z9, z11, z5, z10, z20, z50, z100, t = fe(), fe(), fe(), fe(), fe(), fe(), fe(), fe(), fe()
	sqr(z2, a)                 -- a^2
	sqr_n(t, z2, 2)            -- a^8
	mul(z9, t, a)              -- a^9
	mul(z11, z9, z2)           -- a^11
	sqr(t, z11)                -- a^22
	mul(z5, t, z9)             -- a^(2^5 - 1)
	sqr_n(t, z5, 5)
	mul(z10, t, z5)            -- a^(2^10 - 1)
	sqr_n(t, z10, 10)
	mul(z20, t, z10)           -- a^(2^20 - 1)
	sqr_n(t, z20, 20)
	mul(t, t, z20)             -- a^(2^40 - 1)
	sqr_n(t, t, 10)
	mul(z50, t, z10)           -- a^(2^50 - 1)
	sqr_n(t, z50, 50)
	mul(z100, t, z50)          -- a^(2^100 - 1)
	sqr_n(t, z100, 100)
	mul(t, t, z100)            -- a^(2^200 - 1)
	sqr_n(t, t, 50)
	mul(t, t, z50)             -- a^(2^250 - 1)
	sqr_n(t, t, 5)             -- a^(2^255 - 32)
	mul(o, t, z11)             -- a^(2^255 - 21)
end

-- Carries every limb into [0, 2^16), folding the top carry back (times 38).
local function carry_all(t)
	for i = 1, 15 do
		local r = t[i] % 65536
		t[i + 1] = t[i + 1] + (t[i] - r) / 65536
		t[i] = r
	end
	local r = t[16] % 65536
	t[1] = t[1] + 38 * ((t[16] - r) / 65536)
	t[16] = r
end

-- Subtracts p from t when t >= p, selecting arithmetically. t has limbs in
-- [0, 2^16) and is below 2^256 < 3p, so two rounds leave it in [0, p).
local P_LIMBS = { 0xffed, 0xffff, 0xffff, 0xffff, 0xffff, 0xffff, 0xffff, 0xffff,
	0xffff, 0xffff, 0xffff, 0xffff, 0xffff, 0xffff, 0xffff, 0x7fff }
local function sub_p_if_above(t)
	local m, c = {}, 0
	for i = 1, 16 do
		local v = t[i] - P_LIMBS[i] + c
		local r = v % 65536
		m[i] = r
		c = (v - r) / 65536 -- 0, or -1 for a borrow
	end
	-- c is -1 when t < p (keep t), 0 when t >= p (take m).
	local take = c + 1
	for i = 1, 16 do
		t[i] = t[i] + take * (m[i] - t[i])
	end
end

-- The 32 little-endian bytes of a reduced into [0, p).
local function pack(a)
	local t = {}
	for i = 1, 16 do
		t[i] = a[i]
	end
	carry_all(t)
	carry_all(t)
	carry_all(t)
	sub_p_if_above(t)
	sub_p_if_above(t)
	local out = {}
	for i = 1, 16 do
		local lo = t[i] % 256
		out[2 * i - 1] = char(lo)
		out[2 * i] = char((t[i] - lo) / 256)
	end
	return concat(out)
end

-- The u-coordinate as a field element, its top bit masked (RFC 7748
-- section 5: implementations must mask it). Values from p to 2^255 - 1 are
-- accepted and reduce on the way, as the RFC asks.
local function unpack_u(u)
	local b = { byte(u, 1, 32) }
	local o = fe()
	for i = 1, 16 do
		o[i] = b[2 * i - 1] + 256 * b[2 * i]
	end
	o[16] = o[16] % 32768
	return o
end

-- The scalar's 255 bits after RFC 7748's clamping (bits[0] .. bits[254]):
-- the three low bits cleared, bit 255 cleared, bit 254 set.
local function scalar_bits(k)
	local b = { byte(k, 1, 32) }
	b[1] = b[1] - b[1] % 8
	b[32] = b[32] % 64 + 64
	local bits = {}
	for i = 1, 32 do
		local v = b[i]
		for j = 0, 7 do
			local bit = v % 2
			bits[8 * (i - 1) + j] = bit
			v = (v - bit) / 2
		end
	end
	return bits
end

local function check32(s, what)
	if type(s) ~= "string" or #s ~= 32 then
		error("x25519: " .. what .. " must be a 32-byte string", 3)
	end
end

function x25519.scalarmult(k, u)
	check32(k, "the scalar")
	check32(u, "the u-coordinate")
	local bits = scalar_bits(k)
	local x1 = unpack_u(u)
	local x2, z2, x3, z3 = fe(), fe(), fe(), fe()
	x2[1] = 1
	z3[1] = 1
	for i = 1, 16 do
		x3[i] = x1[i]
	end
	local a, aa, b, bb, e, c, d, da, cb, t = fe(), fe(), fe(), fe(), fe(), fe(), fe(), fe(), fe(), fe()
	local swap = 0
	for i = 254, 0, -1 do
		local k_t = bits[i]
		swap = (swap + k_t) % 2
		cswap(swap, x2, x3)
		cswap(swap, z2, z3)
		swap = k_t
		add(a, x2, z2)
		sqr(aa, a)
		sub(b, x2, z2)
		sqr(bb, b)
		sub(e, aa, bb)
		add(c, x3, z3)
		sub(d, x3, z3)
		mul(da, d, a)
		mul(cb, c, b)
		add(t, da, cb)
		sqr(x3, t)
		sub(t, da, cb)
		sqr(t, t)
		mul(z3, x1, t)
		mul(x2, aa, bb)
		mul_a24(t, e)
		add(t, aa, t)
		mul(z2, e, t)
	end
	cswap(swap, x2, x3)
	cswap(swap, z2, z3)
	invert(z2, z2)
	mul(x2, x2, z2)
	return pack(x2)
end

local BASE = "\9" .. string.rep("\0", 31)

function x25519.public(k)
	check32(k, "the scalar")
	return x25519.scalarmult(k, BASE)
end

return x25519
