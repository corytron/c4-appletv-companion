-- atv/srp.lua: the SRP-6a client of pair-setup, checked against
-- tests/fixtures/crypto_srp.lua (pyatv 0.18.0's client path against srptools
-- 1.0.1's server, with fixed random values; tests/fixtures/
-- crypto_srp_vectors.py made it) and the constants of
-- docs/research/companion-protocol.md section 5.2: the same A, M1, K and M2,
-- the redraw of a when A or S would start with a zero byte, B hashed as
-- received, at most one modular exponentiation per slice, and the refusals.

local c4_crypto = require("helpers.c4_crypto")
local V = require("fixtures.crypto_srp")

local crypto = require("atv.crypto")
local srp = require("atv.srp")
local hex, unhex = crypto.hex, crypto.unhex

-- A random source that hands out the given values in turn, and counts them.
local function fixed(...)
	local values, i = { ... }, 0
	local source = {}
	source.calls = 0
	function source.random(n)
		i = i + 1
		source.calls = i
		local v = values[i]
		assert(v, "no more fixed values")
		assert.equal(n, #v)
		return v
	end
	return source
end

describe("atv.srp", function()
	local saved_c4

	before_each(function()
		saved_c4 = rawget(_G, "C4")
		_G.C4 = c4_crypto.install({})
	end)

	after_each(function()
		_G.C4 = saved_c4
	end)

	it("has the constants of research section 5.2", function()
		local g = srp._group()
		local bn = require("openssl").bn
		assert.equal("a9c2e2559bf0ebb53f0cbbf62282906bede7f2182f00678211fbd5bde5b285033a4993503b87397f9be5ec02080fedbc"
			.. "0835587ad039060879b8621e8c3659e0", hex(bn.totext(g.k)))
		assert.equal("b3d63ef6aafb2e9796dae006fe60f20e5326fe1e1c52a5021eb21747ca33dfea8ff203bd45a2544395d73d19899c174a"
			.. "683c9e783296dd1693ebc71cf5a53da3", hex(g.hn_xor_hg))
		assert.equal("cd3fa890ac891aa9a9d23346f1e4f698b01240ad810cf029d5d57fc79f1b1fc4e2c40862dfb3828ed2c58aa80f678a45"
			.. "a7f4d78b9c4ac33fdc5546f2a10430b3", hex(g.h_user))
		assert.equal(384, #bn.totext(g.N))
	end)

	it("computes pyatv's A and M1, K and the server's M2", function()
		local src = fixed(unhex(V.a))
		local client = srp.new(V.pin, { random = src.random })
		local a_pub, m1 = client:step(unhex(V.salt), unhex(V.B))
		assert.equal(V.A, hex(a_pub))
		assert.equal(384, #a_pub)
		assert.equal(V.M1, hex(m1))
		assert.equal(V.K, hex(client.K))
		assert.equal(V.A, hex(client.A))
		assert.equal(V.M1, hex(client.M1))
		assert.is_true(client:verify(unhex(V.M2)))
		assert.is_false(client:verify(unhex(V.M1)))
		assert.is_false(client:verify(nil))
		assert.equal(1, src.calls)
	end)

	it("runs in slices of at most one modular exponentiation", function()
		local bn = require("openssl").bn
		local real, count = bn.powmod, 0
		bn.powmod = function(...)
			count = count + 1
			return real(...)
		end
		local ok, err = pcall(function()
			local client = srp.new(V.pin, { random = fixed(unhex(V.a_low_S), unhex(V.a)).random })
			assert.is_true(client:begin(unhex(V.salt), unhex(V.B)))
			assert.equal(0, count)
			local slices, done = 0, false
			while not done do
				local before = count
				done = client:slice()
				slices = slices + 1
				assert.is_true(count - before <= 1, "slice " .. slices)
			end
			-- g^x, then A and S for the refused a, then A and S again.
			assert.equal(5, slices)
			assert.equal(5, count)
			assert.equal(V.M1, hex(client.M1))
			assert.is_true(client:slice())
		end)
		bn.powmod = real
		assert(ok, err)
	end)

	it("draws a again when A would start with a zero byte", function()
		local src = fixed(unhex(V.a_low_A), unhex(V.a))
		local client = srp.new(V.pin, { random = src.random })
		local a_pub, m1 = client:step(unhex(V.salt), unhex(V.B))
		assert.equal(V.A, hex(a_pub))
		assert.equal(V.M1, hex(m1))
		assert.equal(2, src.calls)
	end)

	it("draws a again when S would start with a zero byte", function()
		local src = fixed(unhex(V.a_low_S), unhex(V.a))
		local client = srp.new(V.pin, { random = src.random })
		local _, m1 = client:step(unhex(V.salt), unhex(V.B))
		assert.equal(V.M1, hex(m1))
		assert.is_true(client:verify(unhex(V.M2)))
		assert.equal(2, src.calls)
	end)

	it("hashes B into M1 at its minimal length, as Apple's HAP code and pyatv do (#24)", function()
		local L = V.low_B
		local client = srp.new(V.pin, { random = fixed(unhex(V.a)).random })
		local a_pub, m1 = client:step(unhex(V.salt), unhex(L.B))
		assert.equal(L.A, hex(a_pub))
		assert.equal(L.K, hex(client.K))
		assert.is_true(client.short_b)
		-- B sent with its leading zero byte: hashed without it, pyatv's M1.
		assert.equal(L.M1_minimal, hex(m1))
		assert.is_true(client:verify(unhex(L.M2_minimal)))
		assert.is_false(client:verify(unhex(L.M2_as_received)))

		-- The same B received at its minimal length gives the same M1.
		local minimal = unhex(L.B):sub(2)
		assert.equal(383, #minimal)
		client = srp.new(V.pin, { random = fixed(unhex(V.a)).random })
		local _, m1_min = client:step(unhex(V.salt), minimal)
		assert.equal(L.M1_minimal, hex(m1_min))
		assert.equal(L.K, hex(client.K))
		assert.is_true(client:verify(unhex(L.M2_minimal)))
	end)

	it("takes the PIN as a string or a number, zero-filled to four characters as pyatv does", function()
		local function m1_for(pin)
			local client = srp.new(pin, { random = fixed(unhex(V.a)).random })
			local _, m1 = client:step(unhex(V.salt), unhex(V.B))
			return hex(m1)
		end
		assert.equal(V.M1, m1_for(1234))
		assert.equal(m1_for("0123"), m1_for("123"))
		assert.equal(m1_for("0123"), m1_for(123))
		assert.are_not.equal(V.M1, m1_for("1235"))
	end)

	it("uses crypto.random by default", function()
		local client = srp.new(V.pin)
		local a_pub, m1 = client:step(unhex(V.salt), unhex(V.B))
		assert.equal(384, #a_pub)
		assert.equal(64, #m1)
		assert.are_not.equal(V.A, hex(a_pub))
	end)

	describe("refuses", function()
		local function step(salt, b, random)
			return srp.new(V.pin, { random = random or fixed(unhex(V.a)).random }):step(salt, b)
		end

		it("a missing PIN", function()
			local client, err = srp.new("")
			assert.is_nil(client)
			assert.equal("no PIN", err)
			assert.is_nil(srp.new(nil))
		end)

		it("an empty salt and a B that is empty, too long, or 0 mod N", function()
			local bn = require("openssl").bn
			local n_bytes = bn.totext(srp._group().N)
			for _, case in ipairs({
				{ "", unhex(V.B), "salt" },
				{ unhex(V.salt), "", "1 to 384" },
				{ unhex(V.salt), "\1" .. unhex(V.B), "1 to 384" },
				{ unhex(V.salt), string.rep("\0", 384), "0 mod N" },
				{ unhex(V.salt), n_bytes, "0 mod N" },
			}) do
				local a_pub, err = step(case[1], case[2])
				assert.is_nil(a_pub)
				assert.matches(case[3], err)
			end
		end)

		it("a B that makes the base of S zero", function()
			-- B = k * g^x mod N; x for the fixture's salt and PIN.
			local bn = require("openssl").bn
			local g = srp._group()
			local x = bn.text(crypto.sha512(unhex(V.salt) .. crypto.sha512("Pair-Setup:" .. V.pin)))
			local b = bn.totext(bn.mod(bn.mul(g.k, bn.powmod(g.g, x, g.N)), g.N))
			local a_pub, err = step(unhex(V.salt), b)
			assert.is_nil(a_pub)
			assert.matches("invalid", err)
		end)

		it("when the random source fails or never gives a usable a", function()
			local a_pub, err = step(unhex(V.salt), unhex(V.B), function()
				return nil, "no entropy"
			end)
			assert.is_nil(a_pub)
			assert.matches("no entropy", err)
			a_pub, err = step(unhex(V.salt), unhex(V.B), function()
				return unhex(V.a_low_A)
			end)
			assert.is_nil(a_pub)
			assert.matches("16 draws", err)
		end)

		it("to verify before it is done, and stays failed", function()
			local client = srp.new(V.pin, { random = fixed(unhex(V.a)).random })
			assert.is_false(client:verify(unhex(V.M2)))
			assert.is_nil(client:begin("", unhex(V.B)))
			local done, err = client:slice()
			assert.is_nil(done)
			assert.matches("salt", err)
			assert.is_false(client:verify(unhex(V.M2)))
		end)

		it("misuse: slice before begin, begin twice", function()
			local client = srp.new(V.pin, { random = fixed(unhex(V.a)).random })
			assert.has_error(function()
				client:slice()
			end)
			client:begin(unhex(V.salt), unhex(V.B))
			assert.has_error(function()
				client:begin(unhex(V.salt), unhex(V.B))
			end)
		end)
	end)
end)
