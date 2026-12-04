-- The crypto facade of the Companion client (docs/v1-design.md section 3.1):
-- hashes, HMAC, HKDF, random bytes, Ed25519, X25519 and ChaCha20-Poly1305,
-- each from the back end the controller was measured to have
-- (docs/research/controller-probes-2026-12-04.md; docs/v1-design.md
-- section 2 lists the only calls allowed):
--
--   SHA-512, HMAC          C4:Hash / C4:HMAC ("SHA512"), every binary value
--                          passed and returned HEX-encoded (P3, P4: measured
--                          that way; API 6_encryption/_9-Hash.md, _10-HMAC.md)
--   HKDF-SHA512            RFC 5869 in Lua over C4:HMAC; an empty salt is
--                          passed as HashLen zero bytes, because C4:HMAC
--                          refuses an empty key (P5) and HMAC pads a key with
--                          zeros to the block size (RFC 2104), so the two are
--                          the same key
--   random                 openssl.random (P14)
--   Ed25519                lua-openssl: pkey.read of the RFC 8410 DER wrapping
--                          of the raw key, digest.signInit / verifyInit (P10)
--   X25519 public key      lua-openssl: pkey.read + get_public (P11), with
--                          atv/x25519.lua as the fallback
--   X25519 shared secret   atv/x25519.lua (pkey.derive fails on 0.8.5, P11)
--   AEAD without AAD       lua-openssl chacha20-poly1305 with the tag ctrls
--                          (P12; a failed tag makes final() return nil)
--   AEAD with AAD          ChaCha20 keystream from C4:Encrypt (P7; API
--                          6_encryption/_2-Encrypt.md) and atv/poly1305.lua,
--                          the RFC 8439 section 2.8 construction (lua-openssl
--                          0.8.5 enciphers AAD as plaintext, P13)
--
-- The two AEAD paths give the same bytes when the AAD is empty (the spec
-- checks it): aead_seal(k, n, p) and aead_seal(k, n, p, "") are equal.
--
-- Interface (byte strings; hex only for logs and tests):
--   sha512(data) -> 64 bytes | nil, err
--   hmac_sha512(key, data) -> 64 bytes | nil, err
--   hkdf_sha512(ikm, salt, info, len) -> len bytes | nil, err
--   random(n) -> n bytes | nil, err
--   ed25519_public(seed32) -> pub32 | nil, err
--   ed25519_sign(seed32, msg) -> sig64 | nil, err
--   ed25519_verify(pub32, msg, sig64) -> true | false (never raises)
--   ed25519_keypair() -> seed32, pub32 | nil, err
--   x25519_keypair() -> priv32, pub32 | nil, err
--   x25519(priv32, peer_pub32) -> shared32 | nil, err
--   aead_seal(key32, nonce12, plaintext, aad_or_nil) -> ciphertext .. tag16 | nil, err
--   aead_open(key32, nonce12, ct_and_tag, aad_or_nil) -> plaintext | nil, err
-- and the helpers the other modules may use:
--   hmac(digest, key, data), hkdf(digest, ikm, salt, info, len) for digest
--     "SHA256" or "SHA512" (RFC 5869's vectors are SHA-256 ones)
--   ct_equal(a, b) -> bool, a comparison whose time does not depend on where
--     the strings differ (equal lengths assumed public)
--   hex(bytes) -> lower-case hex; unhex(hex) -> bytes | nil
--   self_test() -> true | nil, err: known answers for every back end, for the
--     driver to run once before it trusts them (crypto-feasibility.md
--     section 8); about 15 ms (two X25519 operations in Lua) on the VM and,
--     by the P15 calibration, on the controller
--
-- Failures of the platform or of the data (a refused native call, a bad tag,
-- a low-order X25519 key) return nil and a reason. A wrong argument type or
-- length that only a programming error can produce raises. The C4 global is
-- read with rawget at each call (so a spec may install it late); lua-openssl
-- is required once, on first use.

local x25519 = require("atv.x25519")
local poly1305 = require("atv.poly1305")

local crypto = {}

local byte, char, concat, format, rep = string.byte, string.char, table.concat, string.format, string.rep

local HASH_LEN = { SHA256 = 32, SHA512 = 64 }

-- Hex ------------------------------------------------------------------------

local TO_HEX, FROM_HEX = {}, {}
for i = 0, 255 do
	local lo, up = format("%02x", i), format("%02X", i)
	TO_HEX[char(i)] = lo
	FROM_HEX[lo] = char(i)
	FROM_HEX[up] = char(i)
	FROM_HEX[lo:sub(1, 1) .. up:sub(2, 2)] = char(i)
	FROM_HEX[up:sub(1, 1) .. lo:sub(2, 2)] = char(i)
end

function crypto.hex(s)
	return (s:gsub(".", TO_HEX))
end

function crypto.unhex(h)
	if type(h) ~= "string" or #h % 2 ~= 0 or h:find("[^%x]") then
		return nil
	end
	return (h:gsub("%x%x", FROM_HEX))
end

local hex, unhex = crypto.hex, crypto.unhex

-- Helpers ----------------------------------------------------------------------

function crypto.ct_equal(a, b)
	if type(a) ~= "string" or type(b) ~= "string" or #a ~= #b then
		return false
	end
	local acc = 0
	for i = 1, #a do
		local d = byte(a, i) - byte(b, i)
		acc = acc + d * d
	end
	return acc == 0
end

local function need_string(v, what, len, level)
	if type(v) ~= "string" or (len and #v ~= len) then
		error("crypto: " .. what .. (len and (" must be a " .. len .. "-byte string") or " must be a string"),
			(level or 2) + 1)
	end
end

local function native()
	local c4 = rawget(_G, "C4")
	if c4 == nil then
		error("crypto: the C4 runtime is not available", 3)
	end
	return c4
end

local openssl_module, openssl_error
local function ssl()
	if openssl_module == nil and openssl_error == nil then
		local ok, m = pcall(require, "openssl")
		if ok and type(m) == "table" then
			openssl_module = m
		else
			openssl_error = "lua-openssl is not available: " .. tostring(m)
		end
	end
	return openssl_module, openssl_error
end

-- A native call's HEX result as bytes of the expected length, or nil, err.
local function from_hex_result(out, err, len, what)
	if type(out) ~= "string" then
		return nil, what .. " failed: " .. tostring(err)
	end
	local b = unhex(out)
	if b == nil or (len and #b ~= len) then
		return nil, what .. " returned an unexpected result"
	end
	return b
end

-- Hashes, HMAC, HKDF -----------------------------------------------------------

local HASH_OPTIONS = { data_encoding = "HEX", return_encoding = "HEX" }
local HMAC_OPTIONS = { key_encoding = "HEX", data_encoding = "HEX", return_encoding = "HEX" }

function crypto.sha512(data)
	need_string(data, "the data")
	local out, err = native():Hash("SHA512", hex(data), HASH_OPTIONS)
	return from_hex_result(out, err, 64, "C4:Hash")
end

function crypto.hmac(digest, key, data)
	local len = HASH_LEN[digest]
	if not len then
		error("crypto.hmac: unsupported digest " .. tostring(digest), 2)
	end
	need_string(key, "the HMAC key")
	need_string(data, "the data")
	if key == "" then
		-- C4:HMAC refuses an empty key (P5); zero bytes are the same key.
		key = rep("\0", len)
	end
	local out, err = native():HMAC(digest, hex(key), hex(data), HMAC_OPTIONS)
	return from_hex_result(out, err, len, "C4:HMAC")
end

function crypto.hmac_sha512(key, data)
	return crypto.hmac("SHA512", key, data)
end

-- RFC 5869 extract-then-expand. salt nil or "" is HashLen zero bytes (RFC
-- 5869 section 2.2); info nil is "".
function crypto.hkdf(digest, ikm, salt, info, len)
	local hl = HASH_LEN[digest]
	if not hl then
		error("crypto.hkdf: unsupported digest " .. tostring(digest), 2)
	end
	need_string(ikm, "the input keying material")
	if salt ~= nil then
		need_string(salt, "the salt")
	end
	if info ~= nil then
		need_string(info, "the info")
	end
	if type(len) ~= "number" or len < 1 or len > 255 * hl or len % 1 ~= 0 then
		error("crypto.hkdf: the length must be a whole number from 1 to " .. 255 * hl, 2)
	end
	if salt == nil or salt == "" then
		salt = rep("\0", hl)
	end
	local prk, err = crypto.hmac(digest, salt, ikm)
	if not prk then
		return nil, err
	end
	local out, t = {}, ""
	for i = 1, math.ceil(len / hl) do
		t, err = crypto.hmac(digest, prk, t .. (info or "") .. char(i))
		if not t then
			return nil, err
		end
		out[i] = t
	end
	return concat(out):sub(1, len)
end

function crypto.hkdf_sha512(ikm, salt, info, len)
	return crypto.hkdf("SHA512", ikm, salt, info, len)
end

-- Random -------------------------------------------------------------------------

function crypto.random(n)
	if type(n) ~= "number" or n < 1 or n > 4096 or n % 1 ~= 0 then
		error("crypto.random: n must be a whole number from 1 to 4096", 2)
	end
	local o, err = ssl()
	if not o then
		return nil, err
	end
	local ok, r = pcall(o.random, n)
	if not ok or type(r) ~= "string" or #r ~= n then
		return nil, "openssl.random failed: " .. tostring(r)
	end
	return r
end

-- Ed25519 and X25519 key import (RFC 8410 DER around the raw 32 bytes; the
-- prefixes of docs/research/crypto-feasibility.md section 5) -----------------

local ED25519_PRIVATE_DER = unhex("302e020100300506032b657004220420")
local ED25519_PUBLIC_DER = unhex("302a300506032b6570032100")
local X25519_PRIVATE_DER = unhex("302e020100300506032b656e04220420")
local X25519_PUBLIC_DER = unhex("302a300506032b656e032100")

-- The raw public key of a private key given as DER, or nil, err.
local function public_of(der_prefix, raw, public_prefix, what)
	local o, err = ssl()
	if not o then
		return nil, err
	end
	local ok, spki = pcall(function()
		return o.pkey.read(der_prefix .. raw, true, "der"):get_public():export("der")
	end)
	if not ok or type(spki) ~= "string" or #spki ~= #public_prefix + 32
		or spki:sub(1, #public_prefix) ~= public_prefix then
		return nil, what .. " public key failed: " .. tostring(spki)
	end
	return spki:sub(-32)
end

function crypto.ed25519_public(seed)
	need_string(seed, "the Ed25519 seed", 32)
	return public_of(ED25519_PRIVATE_DER, seed, ED25519_PUBLIC_DER, "Ed25519")
end

function crypto.ed25519_sign(seed, msg)
	need_string(seed, "the Ed25519 seed", 32)
	need_string(msg, "the message")
	local o, err = ssl()
	if not o then
		return nil, err
	end
	local ok, sig = pcall(function()
		local k = o.pkey.read(ED25519_PRIVATE_DER .. seed, true, "der")
		return o.digest.signInit(nil, k):sign(msg)
	end)
	if not ok or type(sig) ~= "string" or #sig ~= 64 then
		return nil, "Ed25519 signing failed: " .. tostring(sig)
	end
	return sig
end

function crypto.ed25519_verify(pub, msg, sig)
	if type(pub) ~= "string" or #pub ~= 32 or type(msg) ~= "string" or type(sig) ~= "string" or #sig ~= 64 then
		return false
	end
	local o = ssl()
	if not o then
		return false
	end
	-- A bad signature makes verify raise on the controller (P10) and return
	-- nothing locally: anything but true is a failure.
	local ok, r = pcall(function()
		local k = o.pkey.read(ED25519_PUBLIC_DER .. pub, false, "der")
		return o.digest.verifyInit(nil, k):verify(sig, msg)
	end)
	return ok and r == true
end

function crypto.ed25519_keypair()
	local seed, err = crypto.random(32)
	if not seed then
		return nil, err
	end
	local pub
	pub, err = crypto.ed25519_public(seed)
	if not pub then
		return nil, err
	end
	return seed, pub
end

function crypto.x25519_keypair()
	local priv, err = crypto.random(32)
	if not priv then
		return nil, err
	end
	local pub = public_of(X25519_PRIVATE_DER, priv, X25519_PUBLIC_DER, "X25519")
	if not pub then
		pub = x25519.public(priv)
	end
	return priv, pub
end

local ZERO32 = rep("\0", 32)

function crypto.x25519(priv, peer)
	need_string(priv, "the X25519 private key", 32)
	if type(peer) ~= "string" or #peer ~= 32 then
		return nil, "the peer's X25519 public key is not 32 bytes"
	end
	local shared = x25519.scalarmult(priv, peer)
	-- RFC 7748 section 6.1: an all-zero result means a low-order point.
	if crypto.ct_equal(shared, ZERO32) then
		return nil, "the peer's X25519 public key is a low-order point"
	end
	return shared
end

-- ChaCha20-Poly1305 (RFC 8439 section 2.8) -------------------------------------

local TAG_GET, TAG_SET = 16, 17 -- EVP_CTRL_AEAD_GET_TAG / SET_TAG (P12)

local function seal_openssl(o, key, nonce, plaintext)
	local ok, ct, tag = pcall(function()
		local e = o.cipher.encrypt_new("chacha20-poly1305", key, nonce)
		local body = e:update(plaintext) .. e:final()
		return body, e:ctrl(TAG_GET, 16)
	end)
	if not ok or type(ct) ~= "string" or #ct ~= #plaintext or type(tag) ~= "string" or #tag ~= 16 then
		return nil, "ChaCha20-Poly1305 sealing failed: " .. tostring(ct)
	end
	return ct .. tag
end

local function open_openssl(o, key, nonce, ct, tag)
	local ok, body, fin = pcall(function()
		local d = o.cipher.decrypt_new("chacha20-poly1305", key, nonce)
		d:ctrl(TAG_SET, tag)
		local b = d:update(ct)
		return b, d:final()
	end)
	-- A failed tag makes final() return nil (P12) or raise: either is a refusal.
	if not ok or type(body) ~= "string" or type(fin) ~= "string" then
		return nil, "authentication failed"
	end
	return body .. fin
end

local ENCRYPT_OPTIONS = {
	key_encoding = "HEX",
	iv_encoding = "HEX",
	data_encoding = "HEX",
	return_encoding = "HEX",
	padding = false,
}
local ZERO64 = rep("\0", 64)

-- 64 bytes of keystream block 0 (its first 32 are the Poly1305 key), then
-- data XOR the keystream from block 1 on: one C4:Encrypt over 64 zero bytes
-- and the data, from block counter 0.
local function keystream_and_xor(key, nonce, data)
	local iv = "\0\0\0\0" .. nonce -- the 4-byte little-endian block counter 0, then the nonce (P7)
	local out, err = native():Encrypt("ChaCha20", hex(key), hex(iv), hex(ZERO64 .. data), ENCRYPT_OPTIONS)
	local b
	b, err = from_hex_result(out, err, 64 + #data, "C4:Encrypt")
	if not b then
		return nil, nil, err
	end
	return b:sub(1, 32), b:sub(65)
end

local function le64(n)
	local t = {}
	for i = 1, 8 do
		local lo = n % 256
		t[i] = char(lo)
		n = (n - lo) / 256
	end
	return concat(t)
end

local function pad16(s)
	local r = #s % 16
	return r == 0 and "" or rep("\0", 16 - r)
end

local function mac_input(aad, ct)
	return aad .. pad16(aad) .. ct .. pad16(ct) .. le64(#aad) .. le64(#ct)
end

local function seal_native(key, nonce, plaintext, aad)
	local otk, ct, err = keystream_and_xor(key, nonce, plaintext)
	if not otk then
		return nil, err
	end
	return ct .. poly1305.mac(otk, mac_input(aad, ct))
end

local function open_native(key, nonce, ct, tag, aad)
	local otk, plaintext, err = keystream_and_xor(key, nonce, ct)
	if not otk then
		return nil, err
	end
	if not crypto.ct_equal(poly1305.mac(otk, mac_input(aad, ct)), tag) then
		return nil, "authentication failed"
	end
	return plaintext
end

local function check_aead_args(key, nonce, data, aad, what)
	need_string(key, "the AEAD key", 32, 3)
	need_string(nonce, "the AEAD nonce", 12, 3)
	need_string(data, what, nil, 3)
	if aad ~= nil then
		need_string(aad, "the AAD", nil, 3)
	end
end

function crypto.aead_seal(key, nonce, plaintext, aad)
	check_aead_args(key, nonce, plaintext, aad, "the plaintext")
	if aad == nil then
		local o = ssl()
		if o then
			return seal_openssl(o, key, nonce, plaintext)
		end
		aad = "" -- no lua-openssl: the C4:Encrypt path gives the same bytes
	end
	return seal_native(key, nonce, plaintext, aad)
end

function crypto.aead_open(key, nonce, sealed, aad)
	check_aead_args(key, nonce, sealed, aad, "the ciphertext")
	if #sealed < 16 then
		return nil, "the ciphertext is shorter than its tag"
	end
	local ct, tag = sealed:sub(1, -17), sealed:sub(-16)
	if aad == nil then
		local o = ssl()
		if o then
			return open_openssl(o, key, nonce, ct, tag)
		end
		aad = ""
	end
	return open_native(key, nonce, ct, tag, aad)
end

-- Self-test ----------------------------------------------------------------------

-- Known answers (published test vectors; the sources name each).
local KAT = {
	-- FIPS 180-4 / RFC 6234: SHA-512("abc").
	sha512_abc = "ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a"
		.. "2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f",
	-- RFC 4231 test case 1, HMAC-SHA-512.
	hmac_tc1 = "87aa7cdea5ef619d4ff0b4241a1d6cb02379f4e2ce4ec2787ad0b30545e17cde"
		.. "daa833b7d6b8a702038b274eaea3f4e4be9d914eeb61f1702e696c203a126854",
	-- HKDF-SHA512, IKM 01..20, the pair-verify salt and info, 32 bytes
	-- (docs/research/crypto-feasibility.md P5, matched on the controller).
	hkdf_pv = "0e03934adc601caf1f61ffe0e59d8ece61d60baf6a034d62b64d3c0b06ce3ba2",
	-- RFC 8032 section 7.1, TEST 1 (empty message).
	ed_sk = "9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60",
	ed_pk = "d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a",
	ed_sig = "e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e065224901555fb8821590a33bacc61e39701cf9b46b"
		.. "d25bf5f0595bbe24655141438e7a100b",
	-- RFC 7748 section 6.1.
	x_a = "77076d0a7318a57d3c16c17251b26645df4c2f87ebc0992ab177fba51db92c2a",
	x_apub = "8520f0098930a754748b7ddcb43ef75a0dbf3a0d26381af4eba4a98eaa9b4e6a",
	x_bpub = "de9edb7d7b7dc1b4d35b61c2ece435373f8343c85b78674dadfc7e146f882b4f",
	x_shared = "4a5d9d5ba4ce2de1728e3bf480350f25e07e21c947d19e3376f09b3c1e161742",
	-- RFC 8439 section 2.8.2.
	aead_k = "808182838485868788898a8b8c8d8e8f909192939495969798999a9b9c9d9e9f",
	aead_n = "070000004041424344454647",
	aead_aad = "50515253c0c1c2c3c4c5c6c7",
	aead_pt = "Ladies and Gentlemen of the class of '99: If I could offer you only one tip for the future, "
		.. "sunscreen would be it.",
	aead_out = "d31a8d34648e60db7b86afbc53ef7ec2a4aded51296e08fea9e2b5a736ee62d63dbea45e8ca9671282fafb69da92728b"
		.. "1a71de0a9e060b2905d6a5b67ecd3b3692ddbd7f2d778b8c9803aee328091b58fab324e4fad675945585808b4831d7bc"
		.. "3ff4def08e4b7a9de576d26586cec64b6116" .. "1ae10b594f09e26a7e902ecbd0600691",
}

local function self_test_steps()
	local ikm = {}
	for i = 1, 32 do
		ikm[i] = char(i)
	end
	local k, n, aad = unhex(KAT.aead_k), unhex(KAT.aead_n), unhex(KAT.aead_aad)
	local seed, x_a = unhex(KAT.ed_sk), unhex(KAT.x_a)
	local sig = crypto.ed25519_sign(seed, "")
	local x_pub = public_of(X25519_PRIVATE_DER, x_a, X25519_PUBLIC_DER, "X25519")
	local sealed = crypto.aead_seal(k, n, KAT.aead_pt, aad)
	local plain_openssl = crypto.aead_seal(k, n, KAT.aead_pt)
	local plain_c4 = crypto.aead_seal(k, n, KAT.aead_pt, "")
	local tampered = sealed and (sealed:sub(1, -2) .. char((byte(sealed, -1) + 1) % 256))
	return {
		{ "SHA-512", hex(crypto.sha512("abc") or "") == KAT.sha512_abc },
		{ "HMAC-SHA512", hex(crypto.hmac_sha512(rep("\11", 20), "Hi There") or "") == KAT.hmac_tc1 },
		{ "HKDF-SHA512", hex(crypto.hkdf_sha512(concat(ikm), "Pair-Verify-Encrypt-Salt",
			"Pair-Verify-Encrypt-Info", 32) or "") == KAT.hkdf_pv },
		{ "random", #(crypto.random(32) or "") == 32 },
		{ "Ed25519 public key", hex(crypto.ed25519_public(seed) or "") == KAT.ed_pk },
		{ "Ed25519 sign", hex(sig or "") == KAT.ed_sig },
		{ "Ed25519 verify", crypto.ed25519_verify(unhex(KAT.ed_pk), "", unhex(KAT.ed_sig)) },
		{ "Ed25519 refusal", not crypto.ed25519_verify(unhex(KAT.ed_pk), "x", unhex(KAT.ed_sig)) },
		{ "X25519 public key (openssl)", hex(x_pub or "") == KAT.x_apub },
		{ "X25519 public key (Lua)", hex(x25519.public(x_a)) == KAT.x_apub },
		{ "X25519 shared secret", hex(crypto.x25519(x_a, unhex(KAT.x_bpub)) or "") == KAT.x_shared },
		{ "AEAD with AAD", hex(sealed or "") == KAT.aead_out },
		{ "AEAD open with AAD", crypto.aead_open(k, n, sealed or "", aad) == KAT.aead_pt },
		{ "AEAD tag refusal", crypto.aead_open(k, n, tampered or "", aad) == nil },
		{ "AEAD paths agree", plain_openssl ~= nil and plain_openssl == plain_c4 },
		{ "AEAD open without AAD", crypto.aead_open(k, n, plain_openssl or "") == KAT.aead_pt },
	}
end

function crypto.self_test()
	local ok, steps = pcall(self_test_steps)
	if not ok then
		return nil, "crypto self-test raised: " .. tostring(steps)
	end
	local failed = {}
	for _, step in ipairs(steps) do
		if step[2] ~= true then
			failed[#failed + 1] = step[1]
		end
	end
	if #failed > 0 then
		return nil, "crypto self-test failed: " .. concat(failed, ", ")
	end
	return true
end

return crypto
