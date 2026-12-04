-- atv/x25519.lua: RFC 7748's X25519 in plain Lua, checked against the RFC's
-- vectors (section 5.2: two single computations and the iterated one;
-- section 6.1: the Diffie-Hellman example), against lua-openssl's own X25519
-- public keys for random scalars, and for the RFC's input rules (the top bit
-- of u masked, u from p up reduced, low-order points giving zero).
-- The 1000-iteration vector of section 5.2 takes several seconds and runs
-- only with CRYPTO_SLOW=1 in the environment.

local x25519 = require("atv.x25519")

local function hex(s)
	return (s:gsub(".", function(c)
		return string.format("%02x", c:byte())
	end))
end

local function unhex(h)
	return (h:gsub("%x%x", function(x)
		return string.char(tonumber(x, 16))
	end))
end

-- The X25519 public key lua-openssl computes for a scalar (the RFC 8410
-- PKCS#8 wrapping of docs/research/crypto-feasibility.md section 5).
local function openssl_public(scalar)
	local openssl = require("openssl")
	local k = openssl.pkey.read(unhex("302e020100300506032b656e04220420") .. scalar, true, "der")
	return k:get_public():export("der"):sub(-32)
end

local function pseudo_random(label, n)
	local openssl = require("openssl")
	return openssl.digest.digest("sha512", label, true):sub(1, n)
end

describe("atv.x25519", function()
	it("matches RFC 7748 section 5.2's two vectors", function()
		assert.equal("c3da55379de9c6908e94ea4df28d084f32eccf03491c71f754b4075577a28552", hex(x25519.scalarmult(
			unhex("a546e36bf0527c9d3b16154b82465edd62144c0ac1fc5a18506a2244ba449ac4"),
			unhex("e6db6867583030db3594c1a424b15f7c726624ec26b3353b10a903a6d0ab1c4c"))))
		assert.equal("95cbde9476e8907d7aade45cb4b873f88b595a68799fa152e6f8f7647aac7957", hex(x25519.scalarmult(
			unhex("4b66e9d4d1b4673c5ad22691957d6af5c11b6421e0ea01d42ca4169e7918ba0d"),
			unhex("e5210f12786811d3f4b7959d0538ae2c31dbe7106fc03c3efc4cd549c715a493"))))
	end)

	local function iterate(n)
		local k = unhex("09" .. string.rep("00", 31))
		local u = k
		for _ = 1, n do
			k, u = x25519.scalarmult(k, u), k
		end
		return hex(k)
	end

	it("matches RFC 7748 section 5.2's iterated vector after one iteration", function()
		assert.equal("422c8e7a6227d7bca1350b3e2bb7279f7897b87bb6854b783c60e80311ae3079", iterate(1))
	end)

	local slow = os.getenv("CRYPTO_SLOW") and it or pending
	slow("matches RFC 7748 section 5.2's iterated vector after 1000 iterations (CRYPTO_SLOW=1)", function()
		assert.equal("684cf59ba83309552800ef566f2f4d3c1c3887c49360e3875f2eb94d99532c51", iterate(1000))
	end)

	it("matches RFC 7748 section 6.1's Diffie-Hellman example", function()
		local alice = unhex("77076d0a7318a57d3c16c17251b26645df4c2f87ebc0992ab177fba51db92c2a")
		local bob = unhex("5dab087e624a8a4b79e17f8b83800ee66f3bb1292618b6fd1c2f8b27ff88e0eb")
		local alice_pub, bob_pub = x25519.public(alice), x25519.public(bob)
		assert.equal("8520f0098930a754748b7ddcb43ef75a0dbf3a0d26381af4eba4a98eaa9b4e6a", hex(alice_pub))
		assert.equal("de9edb7d7b7dc1b4d35b61c2ece435373f8343c85b78674dadfc7e146f882b4f", hex(bob_pub))
		local shared = "4a5d9d5ba4ce2de1728e3bf480350f25e07e21c947d19e3376f09b3c1e161742"
		assert.equal(shared, hex(x25519.scalarmult(alice, bob_pub)))
		assert.equal(shared, hex(x25519.scalarmult(bob, alice_pub)))
	end)

	it("matches the pair-verify vector of docs/research/companion-protocol.md section 6.4", function()
		local client, box = string.rep("\17", 32), string.rep("\34", 32)
		local client_pub, box_pub = x25519.public(client), x25519.public(box)
		assert.equal("7b4e909bbe7ffe44c465a220037d608ee35897d31ef972f07f74892cb0f73f13", hex(client_pub))
		assert.equal("0faa684ed28867b97f4a6a2dee5df8ce974e76b7018e3f22a1c4cf2678570f20", hex(box_pub))
		assert.equal("9e004098efc091d4ec2663b4e9f5cfd4d7064571690b4bea97ab146ab9f35056",
			hex(x25519.scalarmult(client, box_pub)))
	end)

	it("gives lua-openssl's public key for 40 random scalars, and agreeing shared secrets", function()
		local previous, previous_pub
		for i = 1, 40 do
			local k = pseudo_random("x25519 scalar " .. i, 32)
			local pub = x25519.public(k)
			assert.equal(hex(openssl_public(k)), hex(pub), "scalar " .. i)
			if previous then
				assert.equal(hex(x25519.scalarmult(previous, pub)), hex(x25519.scalarmult(k, previous_pub)))
			end
			previous, previous_pub = k, pub
		end
	end)

	it("clamps the scalar: the three low bits and the top bit do not matter, bit 254 is set", function()
		local k = pseudo_random("clamp", 32)
		local b = { k:byte(1, 32) }
		local flipped = { k:byte(1, 32) }
		flipped[1] = (b[1] - b[1] % 8) + (7 - b[1] % 8)
		flipped[32] = (b[32] + 128) % 256
		assert.equal(hex(x25519.public(k)), hex(x25519.public(string.char(unpack(flipped)))))
	end)

	it("masks the top bit of u and reduces u from p upwards, as RFC 7748 section 5 asks", function()
		local k = pseudo_random("mask", 32)
		local u = pseudo_random("u", 32)
		local top = { u:byte(1, 32) }
		top[32] = top[32] % 128 + 128
		local masked = { u:byte(1, 32) }
		masked[32] = masked[32] % 128
		assert.equal(hex(x25519.scalarmult(k, string.char(unpack(masked)))),
			hex(x25519.scalarmult(k, string.char(unpack(top)))))
		-- p + 9 = 2^255 - 10 is the base point 9 in non-canonical form.
		local p_plus_9 = "\246" .. string.rep("\255", 30) .. "\127"
		assert.equal(hex(x25519.public(k)), hex(x25519.scalarmult(k, p_plus_9)))
	end)

	it("gives all zeros for low-order points (the caller refuses them)", function()
		local k = pseudo_random("low order", 32)
		local zero = string.rep("\0", 32)
		assert.equal(zero, x25519.scalarmult(k, zero))
		assert.equal(zero, x25519.scalarmult(k, "\1" .. string.rep("\0", 31)))
		-- A point of order 8: a multiple of 8 times anything on it is the point at infinity.
		assert.equal(zero, x25519.scalarmult(k,
			unhex("e0eb7a7c3b41b8ae1656e3faf19fc46ada098deb9c32b1fd866205165f49b800")))
	end)

	it("raises on a scalar or u that is not 32 bytes", function()
		assert.has_error(function()
			x25519.scalarmult(string.rep("\1", 31), string.rep("\9", 32))
		end)
		assert.has_error(function()
			x25519.scalarmult(string.rep("\1", 32), nil)
		end)
		assert.has_error(function()
			x25519.public(42)
		end)
	end)

	it("takes well under 100 ms of CPU per scalar multiplication", function()
		local k = pseudo_random("timing", 32)
		local t = os.clock()
		for _ = 1, 10 do
			x25519.public(k)
		end
		assert.is_true((os.clock() - t) / 10 < 0.1)
	end)
end)
