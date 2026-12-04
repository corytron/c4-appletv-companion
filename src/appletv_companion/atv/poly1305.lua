-- Poly1305 (RFC 8439, section 2.5) in plain Lua 5.1: the one-time
-- authenticator of the Companion session's ChaCha20-Poly1305 frames, which
-- carry the frame header as AAD. lua-openssl 0.8.5 on the controller cannot
-- take AAD (docs/research/controller-probes-2026-12-04.md, P13), so
-- crypto.lua builds the AEAD from C4:Encrypt's ChaCha20 keystream and this
-- module (docs/v1-design.md sections 2 and 3.1).
--
-- Our own code, written from RFC 8439 section 2.5. The accumulator and r are
-- held as 10 limbs of 13 bits (130 bits exactly, so 2^130 = 5 mod p folds a
-- column back with a factor of 5). With limbs below 2^14.1 and 5 * r below
-- 2^15.4, a column of ten products stays below 2^33: every value is an exact
-- integer in a Lua number, with neither `bit` nor 64-bit integers, under PUC
-- Lua 5.1 and LuaJIT alike. No branch or table index depends on the key or
-- the message bytes, and the final reduction selects arithmetically; Lua
-- promises no constant time (docs/research/crypto-feasibility.md section 6).
--
-- Interface:
--   poly1305.mac(key32, msg) -> 16-byte tag
-- A key that is not a 32-byte string, or a msg that is not a string, is a
-- programming error and raises.

local poly1305 = {}

local byte, char, concat, rep = string.byte, string.char, table.concat, string.rep
local unpack = unpack

-- The ten 13-bit limbs of the little-endian number b1..b16 + hibit * 2^128,
-- least significant first. It goes through the eight 16-bit words w0..w7
-- (limb j holds bits 13j .. 13j + 12; the comments give the word bits).
local function limbs(hibit, b1, b2, b3, b4, b5, b6, b7, b8, b9, b10, b11, b12, b13, b14, b15, b16)
	local w0, w1, w2, w3 = b1 + 256 * b2, b3 + 256 * b4, b5 + 256 * b6, b7 + 256 * b8
	local w4, w5, w6, w7 = b9 + 256 * b10, b11 + 256 * b12, b13 + 256 * b14, b15 + 256 * b16
	local l0 = w0 % 8192                          -- w0 0..12
	local t1 = w1 % 1024
	local l1 = (w0 - l0) / 8192 + t1 * 8          -- w0 13..15, w1 0..9
	local t2 = w2 % 128
	local l2 = (w1 - t1) / 1024 + t2 * 64         -- w1 10..15, w2 0..6
	local t3 = w3 % 16
	local l3 = (w2 - t2) / 128 + t3 * 512         -- w2 7..15, w3 0..3
	local t4 = w4 % 2
	local l4 = (w3 - t3) / 16 + t4 * 4096         -- w3 4..15, w4 0
	local u4 = w4 % 16384
	local l5 = (u4 - t4) / 2                      -- w4 1..13
	local t6 = w5 % 2048
	local l6 = (w4 - u4) / 16384 + t6 * 4         -- w4 14..15, w5 0..10
	local t7 = w6 % 256
	local l7 = (w5 - t6) / 2048 + t7 * 32         -- w5 11..15, w6 0..7
	local t8 = w7 % 32
	local l8 = (w6 - t7) / 256 + t8 * 256         -- w6 8..15, w7 0..4
	local l9 = (w7 - t8) / 32 + hibit * 2048      -- w7 5..15, bit 128
	return l0, l1, l2, l3, l4, l5, l6, l7, l8, l9
end

function poly1305.mac(key, msg)
	if type(key) ~= "string" or #key ~= 32 then
		error("poly1305: the key must be a 32-byte string", 2)
	end
	if type(msg) ~= "string" then
		error("poly1305: the message must be a string", 2)
	end

	-- r, clamped (RFC 8439 section 2.5: the top four bits of bytes 3, 7, 11
	-- and 15 and the bottom two bits of bytes 4, 8 and 12 cleared, 0-based).
	local k = { byte(key, 1, 16) }
	k[4], k[8], k[12], k[16] = k[4] % 16, k[8] % 16, k[12] % 16, k[16] % 16
	k[5], k[9], k[13] = k[5] - k[5] % 4, k[9] - k[9] % 4, k[13] - k[13] % 4
	local r0, r1, r2, r3, r4, r5, r6, r7, r8, r9 = limbs(0, unpack(k, 1, 16))
	local s1, s2, s3, s4, s5 = 5 * r1, 5 * r2, 5 * r3, 5 * r4, 5 * r5
	local s6, s7, s8, s9 = 5 * r6, 5 * r7, 5 * r8, 5 * r9

	local h0, h1, h2, h3, h4, h5, h6, h7, h8, h9 = 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
	local n = #msg
	local pos = 1
	while pos <= n do
		local m0, m1, m2, m3, m4, m5, m6, m7, m8, m9
		if pos + 15 <= n then
			m0, m1, m2, m3, m4, m5, m6, m7, m8, m9 = limbs(1, byte(msg, pos, pos + 15))
		else
			-- The last, short block: its bytes, then 0x01, then zeros (the
			-- 0x01 replaces the 2^128 bit of a full block).
			local tail = msg:sub(pos) .. "\1"
			tail = tail .. rep("\0", 16 - #tail)
			m0, m1, m2, m3, m4, m5, m6, m7, m8, m9 = limbs(0, byte(tail, 1, 16))
		end
		pos = pos + 16

		h0, h1, h2, h3, h4 = h0 + m0, h1 + m1, h2 + m2, h3 + m3, h4 + m4
		h5, h6, h7, h8, h9 = h5 + m5, h6 + m6, h7 + m7, h8 + m8, h9 + m9

		-- h * r, the columns of weight 2^130 and up folded back times 5.
		local d0 = h0 * r0 + h1 * s9 + h2 * s8 + h3 * s7 + h4 * s6
			+ h5 * s5 + h6 * s4 + h7 * s3 + h8 * s2 + h9 * s1
		local d1 = h0 * r1 + h1 * r0 + h2 * s9 + h3 * s8 + h4 * s7
			+ h5 * s6 + h6 * s5 + h7 * s4 + h8 * s3 + h9 * s2
		local d2 = h0 * r2 + h1 * r1 + h2 * r0 + h3 * s9 + h4 * s8
			+ h5 * s7 + h6 * s6 + h7 * s5 + h8 * s4 + h9 * s3
		local d3 = h0 * r3 + h1 * r2 + h2 * r1 + h3 * r0 + h4 * s9
			+ h5 * s8 + h6 * s7 + h7 * s6 + h8 * s5 + h9 * s4
		local d4 = h0 * r4 + h1 * r3 + h2 * r2 + h3 * r1 + h4 * r0
			+ h5 * s9 + h6 * s8 + h7 * s7 + h8 * s6 + h9 * s5
		local d5 = h0 * r5 + h1 * r4 + h2 * r3 + h3 * r2 + h4 * r1
			+ h5 * r0 + h6 * s9 + h7 * s8 + h8 * s7 + h9 * s6
		local d6 = h0 * r6 + h1 * r5 + h2 * r4 + h3 * r3 + h4 * r2
			+ h5 * r1 + h6 * r0 + h7 * s9 + h8 * s8 + h9 * s7
		local d7 = h0 * r7 + h1 * r6 + h2 * r5 + h3 * r4 + h4 * r3
			+ h5 * r2 + h6 * r1 + h7 * r0 + h8 * s9 + h9 * s8
		local d8 = h0 * r8 + h1 * r7 + h2 * r6 + h3 * r5 + h4 * r4
			+ h5 * r3 + h6 * r2 + h7 * r1 + h8 * r0 + h9 * s9
		local d9 = h0 * r9 + h1 * r8 + h2 * r7 + h3 * r6 + h4 * r5
			+ h5 * r4 + h6 * r3 + h7 * r2 + h8 * r1 + h9 * r0

		-- Carry: every limb back to 13 bits, the carry out of the top folded
		-- into the bottom times 5, and that one carried once more.
		local c
		h0 = d0 % 8192; c = (d0 - h0) / 8192; d1 = d1 + c
		h1 = d1 % 8192; c = (d1 - h1) / 8192; d2 = d2 + c
		h2 = d2 % 8192; c = (d2 - h2) / 8192; d3 = d3 + c
		h3 = d3 % 8192; c = (d3 - h3) / 8192; d4 = d4 + c
		h4 = d4 % 8192; c = (d4 - h4) / 8192; d5 = d5 + c
		h5 = d5 % 8192; c = (d5 - h5) / 8192; d6 = d6 + c
		h6 = d6 % 8192; c = (d6 - h6) / 8192; d7 = d7 + c
		h7 = d7 % 8192; c = (d7 - h7) / 8192; d8 = d8 + c
		h8 = d8 % 8192; c = (d8 - h8) / 8192; d9 = d9 + c
		h9 = d9 % 8192; c = (d9 - h9) / 8192
		d0 = h0 + 5 * c
		h0 = d0 % 8192; h1 = h1 + (d0 - h0) / 8192
	end

	-- Fully reduce: two carry passes leave h below 2^130 with 13-bit limbs,
	-- then h - p is taken when h >= p (h + 5 reaches 2^130).
	local h = { h0, h1, h2, h3, h4, h5, h6, h7, h8, h9 }
	for _ = 1, 2 do
		for i = 1, 9 do
			local lo = h[i] % 8192
			h[i + 1] = h[i + 1] + (h[i] - lo) / 8192
			h[i] = lo
		end
		local lo = h[10] % 8192
		h[1] = h[1] + 5 * ((h[10] - lo) / 8192)
		h[10] = lo
	end
	local g, c = {}, 5
	for i = 1, 10 do
		local v = h[i] + c
		local lo = v % 8192
		g[i] = lo
		c = (v - lo) / 8192
	end
	-- c is 1 when h + 5 >= 2^130, i.e. h >= p: then g = h + 5 - 2^130 = h - p.
	for i = 1, 10 do
		h[i] = h[i] + c * (g[i] - h[i])
	end

	-- tag = (h + s) mod 2^128, s being key bytes 17..32: h's low 128 bits as
	-- eight 16-bit words (the inverse of limbs), plus s, carried, the carry out
	-- of the top dropped.
	h0, h1, h2, h3, h4, h5, h6, h7, h8, h9 = unpack(h, 1, 10)
	local lo1, lo2, lo3, lo4 = h1 % 8, h2 % 64, h3 % 512, h4 % 4096
	local lo6, lo7, lo8, lo9 = h6 % 4, h7 % 32, h8 % 256, h9 % 2048
	local w = {
		h0 + lo1 * 8192,
		(h1 - lo1) / 8 + lo2 * 1024,
		(h2 - lo2) / 64 + lo3 * 128,
		(h3 - lo3) / 512 + lo4 * 16,
		(h4 - lo4) / 4096 + h5 * 2 + lo6 * 16384,
		(h6 - lo6) / 4 + lo7 * 2048,
		(h7 - lo7) / 32 + lo8 * 256,
		(h8 - lo8) / 256 + lo9 * 32,
	}
	local sb = { byte(key, 17, 32) }
	local out = {}
	c = 0
	for i = 1, 8 do
		local v = w[i] + sb[2 * i - 1] + 256 * sb[2 * i] + c
		local word = v % 65536
		c = (v - word) / 65536
		local b0 = word % 256
		out[2 * i - 1] = char(b0)
		out[2 * i] = char((word - b0) / 256)
	end
	return concat(out)
end

return poly1305
