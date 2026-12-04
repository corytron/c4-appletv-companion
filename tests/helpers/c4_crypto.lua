-- The controller's native crypto calls for the specs: C4:Hash, C4:HMAC,
-- C4:Encrypt (ChaCha20 only), C4:GetSupportedDigests and
-- C4:GetSupportedCiphers, computed with the local lua-openssl 0.8.5 (the
-- version the controller ships, docs/research/controller-probes-2026-12-04.md
-- P8; tools/setup-checks.sh installs it, and
-- `eval "$(luarocks --local --lua-version=5.1 path)"` puts it on the path).
--
-- Signatures and return shapes follow the SDK: API 6_encryption/_9-Hash.md,
-- _10-HMAC.md, _2-Encrypt.md, _7-GetSupportedCiphers.md and
-- _8-GetSupportedDigests.md (under ~/c4-tools/reference/docs-driverworks-api/
-- source/includes/): a result, or nil and an error text. Behaviour measured on
-- the house controller (OS 3.4.3, the probes of 2026-12-04) is modelled as
-- measured [verified: hardware]:
--   * HMAC refuses an empty key with "The value of the key parameter is
--     invalid" (P5).
--   * Inputs and outputs in the NONE and HEX encodings, binary-safe (P3, P4,
--     P7). BASE64 is documented but was never measured, so it is not modelled:
--     asking for it raises, so that no driver code comes to depend on it
--     untested.
--   * SHA512 is the digest name, size 64 (P2); ChaCha20 takes a 16-byte IV,
--     the 4-byte little-endian block counter then the 12-byte nonce, and gives
--     RFC 8439's keystream (P6, P7).
-- Assumed [I], not measured: an encoding left out of the options means NONE;
-- HEX output is lower case (the SDK's examples show lower case); a short key
-- or IV is padded with zero bytes and a long one refused (the SDK says padded
-- and rejected, not with what); empty data is accepted. The other digests
-- listed are those OpenSSL computes; the controller listed 22 (P2).
--
-- Use: require("helpers.c4_crypto").install(C4) adds the five methods to a C4
-- table (the fake runtime of tests/helpers/fake_c4.lua, or a plain table) and
-- returns it. Without lua-openssl the methods are still installed and raise a
-- clear error when called; c4_crypto.available says which. c4_crypto.counts
-- counts the calls per method (c4_crypto.reset_counts() clears them), so a
-- spec can tell which back end did the work.

local c4_crypto = {}

local loaded, openssl = pcall(require, "openssl")
c4_crypto.available = loaded and type(openssl) == "table"
if not c4_crypto.available then
	c4_crypto.load_error = tostring(openssl)
	openssl = nil
end

local NOT_AVAILABLE = "c4_crypto: lua-openssl is not installed (run tools/setup-checks.sh, then "
	.. "eval \"$(luarocks --local --lua-version=5.1 path)\" before busted): "

-- Digest name -> { OpenSSL name, size in bytes }.
local DIGESTS = {
	MD5 = { "md5", 16 },
	SHA1 = { "sha1", 20 },
	SHA224 = { "sha224", 28 },
	SHA256 = { "sha256", 32 },
	SHA384 = { "sha384", 48 },
	SHA512 = { "sha512", 64 },
}

-- What GetSupportedCiphers lists: the two ChaCha20 entries the controller
-- reported (P6) with OpenSSL's sizes. Only ChaCha20 is modelled by Encrypt.
local CIPHERS = {
	ChaCha20 = { BlockSize = 1, KeyLength = 32, IVLength = 16 },
	["ChaCha20-Poly1305"] = { BlockSize = 1, KeyLength = 32, IVLength = 12 },
}

c4_crypto.counts = {}

function c4_crypto.reset_counts()
	for name in pairs(c4_crypto.counts) do
		c4_crypto.counts[name] = 0
	end
end

local function count(name)
	c4_crypto.counts[name] = (c4_crypto.counts[name] or 0) + 1
end

local function need_openssl()
	if not openssl then
		error(NOT_AVAILABLE .. tostring(c4_crypto.load_error), 3)
	end
end

local function encoding_of(options, field)
	local e = type(options) == "table" and options[field] or nil
	if e == nil or e == "NONE" or e == "HEX" then
		return e or "NONE"
	end
	error("c4_crypto: " .. field .. " = " .. tostring(e) .. " is not modelled (NONE and HEX were measured on "
		.. "the controller)", 3)
end

-- A value in the given encoding as bytes, or nil and the error text.
local function decode(value, encoding, what)
	if type(value) ~= "string" then
		return nil, "The value of the " .. what .. " parameter is invalid"
	end
	if encoding == "HEX" then
		if #value % 2 ~= 0 or value:find("[^%x]") then
			return nil, "The value of the " .. what .. " parameter is invalid"
		end
		return (value:gsub("%x%x", function(h)
			return string.char(tonumber(h, 16))
		end))
	end
	return value
end

local function encode(bytes, encoding)
	if encoding == "HEX" then
		return (bytes:gsub(".", function(c)
			return string.format("%02x", c:byte())
		end))
	end
	return bytes
end

local function digest_of(name)
	local d = type(name) == "string" and DIGESTS[name] or nil
	if not d then
		return nil, "Invalid digest: " .. tostring(name)
	end
	return d
end

local function hash(_, digest, data, options)
	count("Hash")
	need_openssl()
	local d, err = digest_of(digest)
	if not d then
		return nil, err
	end
	local data_enc, ret_enc = encoding_of(options, "data_encoding"), encoding_of(options, "return_encoding")
	local bytes
	bytes, err = decode(data, data_enc, "data")
	if not bytes then
		return nil, err
	end
	return encode(openssl.digest.digest(d[1], bytes, true), ret_enc)
end

local function hmac(_, digest, key, data, options)
	count("HMAC")
	need_openssl()
	local d, err = digest_of(digest)
	if not d then
		return nil, err
	end
	local key_enc = encoding_of(options, "key_encoding")
	local data_enc, ret_enc = encoding_of(options, "data_encoding"), encoding_of(options, "return_encoding")
	local k, bytes
	k, err = decode(key, key_enc, "key")
	if not k then
		return nil, err
	end
	if k == "" then
		-- [verified: hardware] P5: an empty key is refused.
		return nil, "The value of the key parameter is invalid"
	end
	bytes, err = decode(data, data_enc, "data")
	if not bytes then
		return nil, err
	end
	return encode(openssl.hmac.hmac(d[1], bytes, k, true), ret_enc)
end

local function encrypt(_, cipher, key, iv, data, options)
	count("Encrypt")
	need_openssl()
	if cipher == "ChaCha20-Poly1305" then
		error("c4_crypto: C4:Encrypt with ChaCha20-Poly1305 is not modelled (never measured; it takes no AAD "
			.. "and returns no tag)", 2)
	end
	if cipher ~= "ChaCha20" then
		return nil, "Invalid cipher: " .. tostring(cipher)
	end
	local key_enc, iv_enc = encoding_of(options, "key_encoding"), encoding_of(options, "iv_encoding")
	local data_enc, ret_enc = encoding_of(options, "data_encoding"), encoding_of(options, "return_encoding")
	local k, err = decode(key, key_enc, "key")
	if not k then
		return nil, err
	end
	local v
	v, err = decode(iv or "", iv_enc, "iv")
	if not v then
		return nil, err
	end
	local bytes
	bytes, err = decode(data, data_enc, "data")
	if not bytes then
		return nil, err
	end
	if #k > 32 then
		return nil, "The value of the key parameter is invalid"
	end
	if #v > 16 then
		return nil, "The value of the iv parameter is invalid"
	end
	k = k .. string.rep("\0", 32 - #k)
	v = v .. string.rep("\0", 16 - #v)
	if bytes == "" then
		return encode("", ret_enc)
	end
	return encode(openssl.cipher.encrypt("chacha20", bytes, k, v), ret_enc)
end

local function supported_digests()
	count("GetSupportedDigests")
	local t = {}
	for name, d in pairs(DIGESTS) do
		t[name] = { Size = d[2] }
	end
	return t
end

local function supported_ciphers()
	count("GetSupportedCiphers")
	local t = {}
	for name, c in pairs(CIPHERS) do
		t[name] = { BlockSize = c.BlockSize, KeyLength = c.KeyLength, IVLength = c.IVLength }
	end
	return t
end

-- Adds the five methods to `c4` (colon-call signatures, as the controller's)
-- and returns it.
function c4_crypto.install(c4)
	assert(type(c4) == "table", "c4_crypto.install: give it the C4 table")
	c4.Hash = hash
	c4.HMAC = hmac
	c4.Encrypt = encrypt
	c4.GetSupportedDigests = supported_digests
	c4.GetSupportedCiphers = supported_ciphers
	return c4
end

return c4_crypto
