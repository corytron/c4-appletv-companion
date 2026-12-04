-- atv/poly1305.lua: RFC 8439's Poly1305 in plain Lua, checked against RFC
-- 8439 section 2.5.2, the edge cases of its appendix A.3 (which drive the
-- accumulator through the reduction modulo 2^130 - 5), the vectors of
-- tests/fixtures/crypto_aead.lua (tags from Python cryptography, every
-- length around the 16-byte blocks, all-ones keys and messages), and section
-- 2.8.2 through crypto.aead_seal, the AEAD that uses it.

local poly1305 = require("atv.poly1305")
local vectors = require("fixtures.crypto_aead")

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

-- A 16-byte little-endian number from its low bytes in hex.
local function n16(h)
	local b = unhex(h)
	return b .. string.rep("\0", 16 - #b)
end

describe("atv.poly1305", function()
	it("matches RFC 8439 section 2.5.2", function()
		local k = unhex("85d6be7857556d337f4452fe42d506a80103808afb0db2fd4abff6af4149f51b")
		assert.equal("a8061dc1305136c6c22b8baf0c0127a9", hex(poly1305.mac(k, "Cryptographic Forum Research Group")))
	end)

	it("matches RFC 8439 appendix A.3 vector 1 (all zero) and the edge vectors 6 to 12", function()
		local zero = string.rep("\0", 16)
		assert.equal(string.rep("00", 16), hex(poly1305.mac(zero .. zero, string.rep("\0", 64))))
		local cases = {
			{ "02", zero, string.rep("\255", 16), "03" },
			{ "02", string.rep("\255", 16), n16("02"), "03" },
			{ "01", zero, string.rep("\255", 16) .. "\240" .. string.rep("\255", 15) .. n16("11"), "05" },
			{ "01", zero, string.rep("\255", 16) .. "\251" .. string.rep("\254", 15) .. string.rep("\1", 16), "00" },
			{ "02", zero, "\253" .. string.rep("\255", 15), "fa" .. string.rep("ff", 15) },
			{ "01000000000000000400000000000000", zero,
				unhex("e33594d7505e43b900000000000000003394d7505e4379cd01000000000000000000000000000000"
					.. "000000000000000001000000000000000000000000000000"), "14000000000000005500000000000000" },
			{ "01000000000000000400000000000000", zero,
				unhex("e33594d7505e43b900000000000000003394d7505e4379cd01000000000000000000000000000000"
					.. "0000000000000000"), "13" },
		}
		for i, c in ipairs(cases) do
			local r = n16(c[1])
			assert.equal(hex(n16(c[4])), hex(poly1305.mac(r .. c[2], c[3])), "A.3 vector " .. (i + 5))
		end
	end)

	it("matches Python cryptography on " .. #vectors.poly1305 .. " generated vectors", function()
		for i, v in ipairs(vectors.poly1305) do
			assert.equal(v.tag, hex(poly1305.mac(unhex(v.k), unhex(v.m))), "vector " .. i .. " (" .. #v.m / 2 .. " bytes)")
		end
	end)

	it("raises on a key that is not 32 bytes or a message that is not a string", function()
		assert.has_error(function()
			poly1305.mac(string.rep("\0", 31), "")
		end)
		assert.has_error(function()
			poly1305.mac(string.rep("\0", 32), nil)
		end)
	end)

	it("authenticates RFC 8439 section 2.8.2 through crypto.aead_seal", function()
		local saved_c4 = rawget(_G, "C4")
		_G.C4 = require("helpers.c4_crypto").install({})
		local crypto = require("atv.crypto")
		local sealed = crypto.aead_seal(unhex("808182838485868788898a8b8c8d8e8f909192939495969798999a9b9c9d9e9f"),
			unhex("070000004041424344454647"),
			"Ladies and Gentlemen of the class of '99: If I could offer you only one tip for the future, "
				.. "sunscreen would be it.",
			unhex("50515253c0c1c2c3c4c5c6c7"))
		_G.C4 = saved_c4
		assert.equal("1ae10b594f09e26a7e902ecbd0600691", hex(sealed:sub(-16)))
	end)
end)
