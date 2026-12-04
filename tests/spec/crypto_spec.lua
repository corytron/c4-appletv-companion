-- atv/crypto.lua: the crypto facade over the controller's native calls (here
-- tests/helpers/c4_crypto.lua over the local lua-openssl 0.8.5), lua-openssl
-- and our own X25519 and Poly1305. Vectors: FIPS 180-4 (SHA-512), RFC 4231
-- (HMAC-SHA-512), RFC 5869 (HKDF, SHA-256 test cases 1 to 3), RFC 8032
-- section 7.1 (Ed25519 tests 1 to 3), RFC 7748 section 6.1 (X25519), RFC 8439
-- section 2.8.2 (AEAD), the generated AEAD vectors of
-- tests/fixtures/crypto_aead.lua, and the invented-key vectors of
-- docs/research/companion-protocol.md sections 2.3 and 6.4 and
-- docs/research/crypto-feasibility.md section 9 (P3, P5, P12).

local c4_crypto = require("helpers.c4_crypto")
local vectors = require("fixtures.crypto_aead")

local crypto = require("atv.crypto")
local hex, unhex = crypto.hex, crypto.unhex

local function bytes(from, to)
	local t = {}
	for i = from, to do
		t[#t + 1] = string.char(i)
	end
	return table.concat(t)
end

-- RFC 8439 section 2.8.2.
local RFC8439 = {
	k = bytes(0x80, 0x9f),
	n = unhex("070000004041424344454647"),
	aad = unhex("50515253c0c1c2c3c4c5c6c7"),
	pt = "Ladies and Gentlemen of the class of '99: If I could offer you only one tip for the future, "
		.. "sunscreen would be it.",
	ct = "d31a8d34648e60db7b86afbc53ef7ec2a4aded51296e08fea9e2b5a736ee62d63dbea45e8ca9671282fafb69da92728b"
		.. "1a71de0a9e060b2905d6a5b67ecd3b3692ddbd7f2d778b8c9803aee328091b58fab324e4fad675945585808b4831d7bc"
		.. "3ff4def08e4b7a9de576d26586cec64b6116",
	tag = "1ae10b594f09e26a7e902ecbd0600691",
}

-- docs/research/companion-protocol.md section 6.4 (invented keys).
local PV = {
	shared = "9e004098efc091d4ec2663b4e9f5cfd4d7064571690b4bea97ab146ab9f35056",
	pv = "1629fe1ca955c6333ffcf020cfdfd64e51dd42dfdc22c5801a0e700eabb0566c",
	out = "c9cb850031c1b0a4b20c44cf724478c78b34011fd99b77c5dc674dc8dca0b8b9",
	inn = "5c018d30cbfb30859a8c94e7decce9efc96948c82db2bcc64dfe7982dbcc3b42",
	m2_enc = "5529a213720ed3897ec65c37fe3b1d1fdbb74d34b361847195a3f560f0106f36ff2abfd2b4b00cd9af8174478c123568"
		.. "a4495d584d7a54161bc50ad79ee501bbf80f5bc027fe4b4069e1bce045ccb7c3074566b7d22027da244ac96e271fdadc"
		.. "2e2e6ca2ee8d4021ec09b966611286dadbc31dec9351d965",
	m3_tlv = "012430303030303030302d303030302d343030302d383030302d3030303030303030303030310a4039cf026a254de7"
		.. "4390e977b29d47eb00fc973ae315323962ce12b9f6eca84f6c986d7b848999323d986a3b9a73020bfbce1efc26df27"
		.. "d5ae4d2fe320b2f07f0b",
	m3_enc = "70b4b0077b83dcbaa7873120f1c43807aefcde1a81627e92abc5330b335faadd66c6a28d9bc168389414ebbd1707a7"
		.. "87ed85a4ba42075dc0486d9216ed37c35412cd827ebacee352eaf7f23f4ee3d6d420ebe5223c05a246b456ebeeef15"
		.. "e5b8bc2f072fa57fbe8e474b830c73998f516d2c952fd754f9fb",
	-- Section 2.3: two outgoing FetchAttentionState frames (counters 0 and 1)
	-- and one incoming SystemStatus frame (counter 0), header then body.
	frame0 = "08000036a2708b10ea0698507b0f5f7ea510e923e450b1325931b0c375a2184282e2b454cd70c21bc79346b867eb0190"
		.. "0ca7d2a95ddf3757f611",
	frame1 = "08000036f9a9b42e78b20532f781f99676b5f6b5e6d13c28528bb03aaa4a9e86589520570f7b9f898c51823aa4006f"
		.. "c371d61eca1ac0ba2fd79c",
	frame_in = "0800003806731e764166641144fe02c634c23fcd68e5c38c918299ccb35292c7ce4c11f65556302879f44cef88e6"
		.. "75cd0ae0a3514ff576a2001a84c5",
}

-- The 12-byte nonce of a session frame: the counter little-endian, zeros after.
local function counter_nonce(c)
	return string.char(c) .. string.rep("\0", 11)
end

-- A pairing message's nonce: 4 zero bytes and the 8-byte label.
local function label_nonce(label)
	return "\0\0\0\0" .. label
end

describe("atv.crypto", function()
	local saved_c4

	before_each(function()
		saved_c4 = rawget(_G, "C4")
		_G.C4 = c4_crypto.install({})
		c4_crypto.reset_counts()
	end)

	after_each(function()
		_G.C4 = saved_c4
	end)

	describe("hex", function()
		it("round-trips every byte and reads upper and mixed case", function()
			local all = bytes(0, 255)
			assert.equal(all, unhex(hex(all)))
			assert.equal("\171\205\239", unhex("AbCdEF"))
			assert.equal("", unhex(""))
		end)

		it("refuses what is not hex", function()
			assert.is_nil(unhex("abc"))
			assert.is_nil(unhex("zz"))
			assert.is_nil(unhex(nil))
		end)
	end)

	describe("ct_equal", function()
		it("compares strings of equal length, and refuses anything else", function()
			assert.is_true(crypto.ct_equal("abc", "abc"))
			assert.is_true(crypto.ct_equal("", ""))
			assert.is_false(crypto.ct_equal("abc", "abd"))
			assert.is_false(crypto.ct_equal("\0bc", "abc"))
			assert.is_false(crypto.ct_equal("abc", "abcd"))
			assert.is_false(crypto.ct_equal("abc", nil))
		end)
	end)

	describe("sha512", function()
		it("matches FIPS 180-4 for 'abc' and the empty string", function()
			assert.equal("ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a2192992a274fc1a836ba3c23a3feebbd"
				.. "454d4423643ce80e2a9ac94fa54ca49f", hex(crypto.sha512("abc")))
			assert.equal("cf83e1357eefb8bdf1542850d66d8007d620e4050b5715dc83f4a921d36ce9ce47d0d13c5d85f2b0ff8318d2877eec2f"
				.. "63b931bd47417a81a538327af927da3e", hex(crypto.sha512("")))
		end)

		it("hashes binary data intact (P3b)", function()
			assert.equal("b870dd4ed07a6b96604f195a1bd2f6d90bf8bc10fe1c175ee3e9c14f98319103649a4b4b242a142170d9f9dea49306c2"
				.. "f30fe5aed798e2c5cda0d32d9e046485", hex(crypto.sha512("\0\1\255abc")))
		end)

		it("goes through C4:Hash", function()
			crypto.sha512("x")
			assert.equal(1, c4_crypto.counts.Hash)
		end)

		it("returns nil and the reason when C4:Hash fails", function()
			C4.Hash = function()
				return nil, "boom"
			end
			local out, err = crypto.sha512("x")
			assert.is_nil(out)
			assert.matches("boom", err)
		end)

		it("raises without the C4 runtime, and on a non-string", function()
			_G.C4 = nil
			assert.has_error(function()
				crypto.sha512("x")
			end)
			_G.C4 = c4_crypto.install({})
			assert.has_error(function()
				crypto.sha512(42)
			end)
		end)
	end)

	describe("hmac_sha512", function()
		it("matches RFC 4231 test cases 1, 2, 3, 4, 6 and 7", function()
			local cases = {
				{ string.rep("\11", 20), "Hi There",
					"87aa7cdea5ef619d4ff0b4241a1d6cb02379f4e2ce4ec2787ad0b30545e17cdedaa833b7d6b8a702038b274eaea3f4e4"
					.. "be9d914eeb61f1702e696c203a126854" },
				{ "Jefe", "what do ya want for nothing?",
					"164b7a7bfcf819e2e395fbe73b56e0a387bd64222e831fd610270cd7ea2505549758bf75c05a994a6d034f65f8f0e6fd"
					.. "caeab1a34d4a6b4b636e070a38bce737" },
				{ string.rep("\170", 20), string.rep("\221", 50),
					"fa73b0089d56a284efb0f0756c890be9b1b5dbdd8ee81a3655f83e33b2279d39bf3e848279a722c806b485a47e67c807"
					.. "b946a337bee8942674278859e13292fb" },
				{ bytes(1, 25), string.rep("\205", 50),
					"b0ba465637458c6990e5a8c5f61d4af7e576d97ff94b872de76f8050361ee3dba91ca5c11aa25eb4d679275cc5788063"
					.. "a5f19741120c4f2de2adebeb10a298dd" },
				{ string.rep("\170", 131), "Test Using Larger Than Block-Size Key - Hash Key First",
					"80b24263c7c1a3ebb71493c1dd7be8b49b46d1f41b4aeec1121b013783f8f3526b56d037e05f2598bd0fd2215d6a1e52"
					.. "95e64f73f63f0aec8b915a985d786598" },
				{ string.rep("\170", 131), "This is a test using a larger than block-size key and a larger than "
					.. "block-size data. The key needs to be hashed before being used by the HMAC algorithm.",
					"e37b6a775dc87dbaa4dfa9f96e5e3ffddebd71f8867289865df5a32d20cdc944b6022cac3c4982b10d5eeb55c3e4de15"
					.. "134676fb6de0446065c97440fa8c6a58" },
			}
			for i, c in ipairs(cases) do
				assert.equal(c[3], hex(crypto.hmac_sha512(c[1], c[2])), "case " .. i)
			end
		end)

		it("passes a key with NUL bytes intact (P4c)", function()
			assert.equal("94ba75d9f5391abaaa605f188d636143cd791fa4eee57d8fc245a753032ff838aeea465a9e650a18840d112b92d9aa72"
				.. "ea21144eff61bfeed4cad9cb790dd8cf", hex(crypto.hmac_sha512("\0\255\0\255", "\0\1\2")))
		end)

		it("takes an empty key as zero bytes, which C4:HMAC itself refuses (P5)", function()
			local direct, err = C4:HMAC("SHA512", "", "x", {})
			assert.is_nil(direct)
			assert.equal("The value of the key parameter is invalid", err)
			assert.equal(hex(crypto.hmac_sha512(string.rep("\0", 64), "x")), hex(crypto.hmac_sha512("", "x")))
			assert.equal(hex(crypto.hmac_sha512(string.rep("\0", 128), "x")), hex(crypto.hmac_sha512("", "x")))
		end)
	end)

	describe("hkdf", function()
		it("matches RFC 5869 test cases 1 to 3 (SHA-256)", function()
			assert.equal("3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf34007208d5b887185865",
				hex(crypto.hkdf("SHA256", string.rep("\11", 22), bytes(0, 12), bytes(0xf0, 0xf9), 42)))
			assert.equal("b11e398dc80327a1c8e7f78c596a49344f012eda2d4efad8a050cc4c19afa97c59045a99cac7827271cb41c65e590e"
				.. "09da3275600c2f09b8367793a9aca3db71cc30c58179ec3e87c14c01d5c1f3434f1d87",
				hex(crypto.hkdf("SHA256", bytes(0, 0x4f), bytes(0x60, 0xaf), bytes(0xb0, 0xff), 82)))
			assert.equal("8da4e775a563c18f715f802a063c5a31b8a11f5c5ee1879ec3454e5f3c738d2d9d201395faa4b61a96c8",
				hex(crypto.hkdf("SHA256", string.rep("\11", 22), "", "", 42)))
		end)

		it("matches the SHA-512 vector the controller matched (P5)", function()
			assert.equal("0e03934adc601caf1f61ffe0e59d8ece61d60baf6a034d62b64d3c0b06ce3ba2",
				hex(crypto.hkdf_sha512(bytes(1, 32), "Pair-Verify-Encrypt-Salt", "Pair-Verify-Encrypt-Info", 32)))
		end)

		it("derives the pair-verify and session keys of research section 6.4, the empty salt included", function()
			local shared = unhex(PV.shared)
			assert.equal(PV.pv, hex(crypto.hkdf_sha512(shared, "Pair-Verify-Encrypt-Salt", "Pair-Verify-Encrypt-Info", 32)))
			assert.equal(PV.out, hex(crypto.hkdf_sha512(shared, "", "ClientEncrypt-main", 32)))
			assert.equal(PV.inn, hex(crypto.hkdf_sha512(shared, nil, "ServerEncrypt-main", 32)))
		end)

		it("raises on a bad length or digest", function()
			assert.has_error(function()
				crypto.hkdf_sha512("x", "", "", 0)
			end)
			assert.has_error(function()
				crypto.hkdf_sha512("x", "", "", 255 * 64 + 1)
			end)
			assert.has_error(function()
				crypto.hkdf("MD5", "x", "", "", 16)
			end)
		end)
	end)

	describe("random", function()
		it("gives n fresh bytes", function()
			local a, b = crypto.random(32), crypto.random(32)
			assert.equal(32, #a)
			assert.are_not.equal(a, b)
			assert.equal(1, #crypto.random(1))
		end)

		it("raises on a bad count", function()
			for _, n in ipairs({ 0, -1, 1.5, "8", 5000 }) do
				assert.has_error(function()
					crypto.random(n)
				end)
			end
		end)
	end)

	describe("Ed25519", function()
		-- RFC 8032 section 7.1, tests 1 to 3.
		local tests = {
			{ "9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60",
				"d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a", "",
				"e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e065224901555fb8821590a33bacc61e39701cf9b46b"
				.. "d25bf5f0595bbe24655141438e7a100b" },
			{ "4ccd089b28ff96da9db6c346ec114e0f5b8a319f35aba624da8cf6ed4fb8a6fb",
				"3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c", "72",
				"92a009a9f0d4cab8720e820b5f642540a2b27b5416503f8fb3762223ebdb69da085ac1e43e15996e458f3613d0f11d8c"
				.. "387b2eaeb4302aeeb00d291612bb0c00" },
			{ "c5aa8df43f9f837bedb7442f31dcb7b166d38535076f094b85ce3a2e0b4458f7",
				"fc51cd8e6218a1a38da47ed00230f0580816ed13ba3303ac5deb911548908025", "af82",
				"6291d657deec24024827e69c3abe01a30ce548a284743a445e3680d7db5ac3ac18ff9b538d16f290ae67f760984dc659"
				.. "4a7c15e9716ed28dc027beceea1ec40a" },
		}

		it("derives the public key, signs and verifies as RFC 8032 tests 1 to 3", function()
			for i, t in ipairs(tests) do
				local sk, msg = unhex(t[1]), unhex(t[3])
				assert.equal(t[2], hex(crypto.ed25519_public(sk)), "test " .. i)
				assert.equal(t[4], hex(crypto.ed25519_sign(sk, msg)), "test " .. i)
				assert.is_true(crypto.ed25519_verify(unhex(t[2]), msg, unhex(t[4])), "test " .. i)
			end
		end)

		it("refuses a changed signature, message or key, and never raises", function()
			local pub, sig = unhex(tests[2][2]), unhex(tests[2][4])
			local bad_sig = sig:sub(1, 63) .. string.char((sig:byte(64) + 1) % 256)
			assert.is_false(crypto.ed25519_verify(pub, "\114", bad_sig))
			assert.is_false(crypto.ed25519_verify(pub, "\115", sig))
			assert.is_false(crypto.ed25519_verify(unhex(tests[1][2]), "\114", sig))
			assert.is_false(crypto.ed25519_verify(string.rep("\255", 32), "\114", sig))
			assert.is_false(crypto.ed25519_verify(pub:sub(2), "\114", sig))
			assert.is_false(crypto.ed25519_verify(pub, "\114", sig .. "x"))
			assert.is_false(crypto.ed25519_verify(nil, nil, nil))
		end)

		it("signs the M3 signature of research section 6.4", function()
			-- The inner TLV holds the identifier (36 bytes) and then the signature
			-- (tag 0x0a, length 0x40) of our X25519 key, our id and the box's key.
			local tlv = unhex(PV.m3_tlv)
			local ours = unhex("7b4e909bbe7ffe44c465a220037d608ee35897d31ef972f07f74892cb0f73f13")
			local theirs = unhex("0faa684ed28867b97f4a6a2dee5df8ce974e76b7018e3f22a1c4cf2678570f20")
			local msg = ours .. "00000000-0000-4000-8000-000000000001" .. theirs
			local sig = crypto.ed25519_sign(string.rep("\51", 32), msg)
			assert.equal(hex(tlv:sub(41, 104)), hex(sig))
			assert.is_true(crypto.ed25519_verify(
				unhex("17cb79fb2b4120f2b1ec65e4198d6e08b28e813feb01e4a400839b85e18080ce"), msg, sig))
		end)

		it("makes key pairs that sign and verify", function()
			local seed, pub = crypto.ed25519_keypair()
			assert.equal(32, #seed)
			assert.equal(pub, crypto.ed25519_public(seed))
			assert.is_true(crypto.ed25519_verify(pub, "hello", crypto.ed25519_sign(seed, "hello")))
		end)

		it("raises on a seed that is not 32 bytes", function()
			assert.has_error(function()
				crypto.ed25519_sign(string.rep("\1", 31), "")
			end)
			assert.has_error(function()
				crypto.ed25519_public(nil)
			end)
		end)
	end)

	describe("X25519", function()
		it("computes RFC 7748 section 6.1's shared secret", function()
			local alice = unhex("77076d0a7318a57d3c16c17251b26645df4c2f87ebc0992ab177fba51db92c2a")
			local bob_pub = unhex("de9edb7d7b7dc1b4d35b61c2ece435373f8343c85b78674dadfc7e146f882b4f")
			assert.equal("4a5d9d5ba4ce2de1728e3bf480350f25e07e21c947d19e3376f09b3c1e161742",
				hex(crypto.x25519(alice, bob_pub)))
		end)

		it("makes key pairs whose public key is the Lua one and whose secrets agree", function()
			local x25519 = require("atv.x25519")
			local a, a_pub = crypto.x25519_keypair()
			local b, b_pub = crypto.x25519_keypair()
			assert.equal(hex(x25519.public(a)), hex(a_pub))
			assert.equal(hex(crypto.x25519(a, b_pub)), hex(crypto.x25519(b, a_pub)))
		end)

		it("refuses a low-order or malformed peer key with a reason", function()
			local k = string.rep("\7", 32)
			local out, err = crypto.x25519(k, string.rep("\0", 32))
			assert.is_nil(out)
			assert.matches("low%-order", err)
			out, err = crypto.x25519(k, string.rep("\0", 31))
			assert.is_nil(out)
			assert.matches("32 bytes", err)
			assert.has_error(function()
				crypto.x25519("short", string.rep("\9", 32))
			end)
		end)
	end)

	describe("AEAD", function()
		it("seals and opens RFC 8439 section 2.8.2 with AAD through C4:Encrypt and Poly1305", function()
			local sealed = crypto.aead_seal(RFC8439.k, RFC8439.n, RFC8439.pt, RFC8439.aad)
			assert.equal(RFC8439.ct .. RFC8439.tag, hex(sealed))
			assert.equal(RFC8439.pt, crypto.aead_open(RFC8439.k, RFC8439.n, sealed, RFC8439.aad))
			assert.equal(2, c4_crypto.counts.Encrypt)
		end)

		it("refuses a changed tag, ciphertext, AAD, nonce or key", function()
			local sealed = crypto.aead_seal(RFC8439.k, RFC8439.n, RFC8439.pt, RFC8439.aad)
			local function flip(s, i)
				return s:sub(1, i - 1) .. string.char((s:byte(i) + 1) % 256) .. s:sub(i + 1)
			end
			assert.is_nil(crypto.aead_open(RFC8439.k, RFC8439.n, flip(sealed, #sealed), RFC8439.aad))
			assert.is_nil(crypto.aead_open(RFC8439.k, RFC8439.n, flip(sealed, 1), RFC8439.aad))
			assert.is_nil(crypto.aead_open(RFC8439.k, RFC8439.n, sealed, flip(RFC8439.aad, 1)))
			assert.is_nil(crypto.aead_open(RFC8439.k, flip(RFC8439.n, 12), sealed, RFC8439.aad))
			assert.is_nil(crypto.aead_open(flip(RFC8439.k, 1), RFC8439.n, sealed, RFC8439.aad))
			assert.is_nil(crypto.aead_open(RFC8439.k, RFC8439.n, sealed, nil))
			assert.is_nil(crypto.aead_open(RFC8439.k, RFC8439.n, sealed:sub(1, 15), RFC8439.aad))
		end)

		it("matches Python cryptography on " .. #vectors.aead .. " generated vectors with AAD", function()
			for i, v in ipairs(vectors.aead) do
				local k, n, aad, pt = unhex(v.k), unhex(v.n), unhex(v.aad), unhex(v.pt)
				assert.equal(v.out, hex(crypto.aead_seal(k, n, pt, aad)), "vector " .. i)
				assert.equal(v.pt, hex(crypto.aead_open(k, n, unhex(v.out), aad)), "vector " .. i)
			end
		end)

		it("gives the same bytes with no AAD (lua-openssl) as with an empty AAD (C4:Encrypt and Poly1305)", function()
			for i, v in ipairs(vectors.poly1305) do
				local k, n, pt = unhex(v.k), unhex(v.tag):sub(1, 12), unhex(v.m)
				c4_crypto.reset_counts()
				local native = crypto.aead_seal(k, n, pt)
				assert.equal(0, c4_crypto.counts.Encrypt or 0, "no C4:Encrypt without AAD")
				local hybrid = crypto.aead_seal(k, n, pt, "")
				assert.equal(hex(native), hex(hybrid), "length " .. #pt .. " (vector " .. i .. ")")
				assert.equal(pt, crypto.aead_open(k, n, hybrid))
				assert.equal(pt, crypto.aead_open(k, n, native, ""))
			end
		end)

		it("seals the pairing message of P12 (no AAD)", function()
			local sealed = crypto.aead_seal(bytes(0, 31), label_nonce("PS-Msg05"), "hello companion")
			assert.equal("5c9fee01068c4e49d95fbd421b269e785c8235a80f0307695fb8445e3d5cd6", hex(sealed))
			assert.equal("hello companion", crypto.aead_open(bytes(0, 31), label_nonce("PS-Msg05"), sealed))
			local bad = sealed:sub(1, -2) .. string.char((sealed:byte(-1) + 1) % 256)
			assert.is_nil(crypto.aead_open(bytes(0, 31), label_nonce("PS-Msg05"), bad))
		end)

		it("opens M2 and seals M3 of the pair-verify vector (research section 6.4)", function()
			local pv = unhex(PV.pv)
			local m2 = crypto.aead_open(pv, label_nonce("PV-Msg02"), unhex(PV.m2_enc))
			assert.is_string(m2)
			assert.equal("00000000-0000-4000-8000-0000000000AA", m2:sub(3, 38))
			assert.equal(PV.m3_enc, hex(crypto.aead_seal(pv, label_nonce("PV-Msg03"), unhex(PV.m3_tlv))))
		end)

		it("opens and re-seals the session frames of research section 2.3, the header as AAD", function()
			local out_key, in_key = unhex(PV.out), unhex(PV.inn)
			for c, frame in ipairs({ PV.frame0, PV.frame1 }) do
				local wire = unhex(frame)
				local header, body = wire:sub(1, 4), wire:sub(5)
				local plain = crypto.aead_open(out_key, counter_nonce(c - 1), body, header)
				assert.equal(38, #plain)
				assert.equal(hex(body), hex(crypto.aead_seal(out_key, counter_nonce(c - 1), plain, header)))
				assert.is_nil(crypto.aead_open(out_key, counter_nonce(c), body, header))
			end
			local wire = unhex(PV.frame_in)
			local plain = crypto.aead_open(in_key, counter_nonce(0), wire:sub(5), wire:sub(1, 4))
			assert.equal(40, #plain)
		end)

		it("falls back to C4:Encrypt and Poly1305 without lua-openssl, with the same bytes", function()
			local expected = hex(crypto.aead_seal(RFC8439.k, RFC8439.n, RFC8439.pt))
			local saved_openssl, saved_crypto = package.loaded.openssl, package.loaded["atv.crypto"]
			package.loaded.openssl, package.loaded["atv.crypto"] = nil, nil
			package.preload.openssl = function()
				error("no lua-openssl here")
			end
			local ok, err = pcall(function()
				local fresh = require("atv.crypto")
				assert.equal(expected, hex(fresh.aead_seal(RFC8439.k, RFC8439.n, RFC8439.pt)))
				assert.equal(RFC8439.pt, fresh.aead_open(RFC8439.k, RFC8439.n, unhex(expected)))
				local r, why = fresh.random(8)
				assert.is_nil(r)
				assert.matches("lua%-openssl", why)
				assert.is_false(fresh.ed25519_verify(string.rep("\1", 32), "", string.rep("\1", 64)))
			end)
			package.preload.openssl = nil
			package.loaded.openssl, package.loaded["atv.crypto"] = saved_openssl, saved_crypto
			assert(ok, err)
		end)

		it("returns nil and the reason when C4:Encrypt fails", function()
			C4.Encrypt = function()
				return nil, "no cipher"
			end
			local out, err = crypto.aead_seal(RFC8439.k, RFC8439.n, "x", "")
			assert.is_nil(out)
			assert.matches("no cipher", err)
		end)

		it("raises on a key or nonce of the wrong length", function()
			assert.has_error(function()
				crypto.aead_seal(RFC8439.k:sub(2), RFC8439.n, "x")
			end)
			assert.has_error(function()
				crypto.aead_open(RFC8439.k, RFC8439.n:sub(2), "x", "")
			end)
			assert.has_error(function()
				crypto.aead_seal(RFC8439.k, RFC8439.n, "x", 42)
			end)
		end)
	end)

	describe("self_test", function()
		it("passes on the controller's back ends", function()
			assert.is_true(crypto.self_test())
		end)

		it("names what fails when a native call misbehaves", function()
			local real = C4.Encrypt
			C4.Encrypt = function(self, cipher, key, iv, data, options)
				local out = real(self, cipher, key, iv, data, options)
				return out and (out:sub(1, -3) .. (out:sub(-2) == "00" and "01" or "00"))
			end
			local ok, err = crypto.self_test()
			assert.is_nil(ok)
			assert.matches("AEAD with AAD", err)
		end)

		it("reports a raise as a failure", function()
			C4.Hash = function()
				error("broken")
			end
			local ok, err = crypto.self_test()
			assert.is_nil(ok)
			assert.matches("broken", err)
		end)
	end)
end)
