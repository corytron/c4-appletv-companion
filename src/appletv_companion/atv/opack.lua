-- atv/opack.lua: OPACK, the binary serialisation of Apple's CoreUtils that
-- every Companion frame carries (docs/research/companion-protocol.md §3; the
-- interface is docs/v1-design.md §3.2). Our own Lua, written from pyatv's
-- description and implementation of the format (MIT, read and cited, not
-- copied): pyatv/support/opack.py (_pack, _unpack), tests/support/test_opack.py
-- and docs/documentation/protocols.md, section "OPACK".
--
-- Values, OPACK to Lua and back:
--
--   true, false            true, false
--   null                   opack.null (a sentinel: nil cannot sit in a table)
--   integer                a number; see "Integers" below
--   float32, float64       a number (encode a whole number as a float with opack.float)
--   string (UTF-8)         a Lua string (bytes, not checked as UTF-8)
--   data (bytes)           { __data = bytes }: opack.data(bytes) builds it, opack.is_data tests it
--   UUID                   { __uuid = 16 bytes }: opack.uuid(bytes16 or "xxxxxxxx-xxxx-…")
--   list                   a sequence; decoded lists carry n and are marked as lists,
--                          and opack.array(t) marks one (an empty one, or one with holes up to t.n)
--   dict                   any other table, keys sorted (strings, then by type); opack.ordered({ {k, v}, … })
--                          keeps the order given, so a spec can match pyatv's bytes
--
-- Integers. Lua 5.1 numbers are doubles, exact up to 2^53, so:
--   * encode: a whole number n with |n| < 2^53 is an integer: -1 to 39 in one byte
--     (0x07 is -1, 0x08 + n the rest), 40 to 2^53-1 in the smallest of 1, 2, 4 or 8
--     little-endian bytes as pyatv chooses (0x30 to 0x33, read unsigned), and below -1 as
--     an 8-byte two's complement (0x33): pyatv cannot write negatives below -1, and the
--     8-byte form is the one width whose sign no reader can mistake. Transaction ids up
--     to 2^32 and beyond round-trip. A larger integer goes through opack.u64(hi, lo) or
--     opack.uint(le_bytes); a non-integral, infinite or NaN number is a float64.
--   * decode: 1-, 2- and 4-byte integers are unsigned, as pyatv reads them (an `_ec` of
--     0x31 c6e5 reads 58822, which Apple means as the int16 -6714); an 8-byte integer is
--     a number when it lies within ±(2^53-1), read signed (two's complement); any other
--     8-byte or 16-byte (0x34) value is { __uint = little-endian bytes as received },
--     which opack.is_uint tests, opack.u64_parts splits and encode writes back unchanged.
--   * opack.sized(n, width) forces a width of 1, 2, 4 or 8 bytes, as pyatv's sized ints.
--
-- Pointers. The decoder keeps pyatv's object table: every decoded value goes in,
-- except true, false, null, the one-byte integers, the empty string and empty data
-- (one byte too: pyatv's format notes and its encoder leave them out, only its
-- decoder adds them), lists and dicts, and a value equal to one already there
-- (numbers compare by value, strings, data and UUIDs by bytes, never with each
-- other); 0xA0+i, or 0xC1 to 0xC4 with a 1- to 4-byte index, stands for entry i.
-- The table is per decode call (per frame). The encoder
-- keeps the same table and writes a pointer for any value already in it, which
-- reproduces pyatv's bytes for every message we send (research §3.2 and §3.4).
-- Where pyatv's encoder goes wrong (it also puts lists and dicts in its table, so a
-- value repeated after a nested dict points one entry too far, and it writes 4 and
-- 8 index bytes after 0xC3 and 0xC4, which its decoder reads as 3 and 4), this
-- encoder follows the decoder.
--
-- Also decoded, beyond what pyatv's decoder reads: 0x07 (-1) and 0x6F (a
-- NUL-terminated string), both in pyatv's format table. 0x06 (absolute time) is
-- read as pyatv reads it, an 8-byte unsigned integer. Not read: 0x00, a
-- terminator 0x03 outside an endless list or dict, 0x37 to 0x3F and 0xF0 to 0xFF
-- (pyatv's masks would read the last two as huge integers and dicts; no sender
-- writes them), and the endless data object 0x9F (in pyatv's table, with no
-- definition of its contents). Not written: absolute times, float32, NUL-terminated
-- strings.
--
-- API: encode(value) → bytes | nil, err; decode(bytes[, pos]) → value, next_pos | nil, err
-- (pos is where to start, default 1; next_pos is the first byte after the value; trailing
-- bytes are left to the caller). Errors are returned, never raised, except for a
-- non-string handed to decode.

local M = {}

local byte, char, sub, find, format = string.byte, string.char, string.sub, string.find, string.format
local floor, frexp, ldexp, huge = math.floor, math.frexp, math.ldexp, math.huge
local concat, sort = table.concat, table.sort

local TWO32 = 4294967296
local TWO53 = 9007199254740992
local MAX_DEPTH = 64

M.MAX_DEPTH = MAX_DEPTH
-- The largest magnitude a plain Lua number carries exactly as an OPACK integer
-- (exclusive): 2^53.
M.INT_LIMIT = TWO53

M.null = setmetatable({}, {
	__tostring = function() return "opack.null" end,
	__newindex = function() error("opack.null is read-only", 2) end,
})
local NULL = M.null

-- Tables marked as lists: by opack.array and by the decoder.
local ARRAYS = setmetatable({}, { __mode = "k" })

-- Raised inside encode and decode, caught at their top level, returned as nil, err.
local FAIL = {}
local function fail(msg)
	error({ [FAIL] = msg }, 0)
end

local function guarded(fn, ...)
	local ok, a, b = pcall(fn, ...)
	if ok then return a, b end
	if type(a) == "table" and a[FAIL] then return nil, a[FAIL] end
	error(a, 0)
end

local function is_int(n)
	return type(n) == "number" and n == floor(n) and n > -huge and n < huge
end

-- n: an integer 0 ≤ n < 256^width (and < 2^53): its width little-endian bytes.
local function le(n, width)
	local t = {}
	for i = 1, width do
		local b = n % 256
		t[i] = b
		n = (n - b) / 256
	end
	return char(unpack(t))
end

-- The unsigned little-endian integer in s[i .. i+width-1] (width ≤ 6, so exact).
local function read_le(s, i, width)
	local v = 0
	for k = i + width - 1, i, -1 do
		v = v * 256 + byte(s, k)
	end
	return v
end

---------------------------------------------------------------------------
-- Wrappers
---------------------------------------------------------------------------

function M.data(bytes)
	if type(bytes) ~= "string" then error("opack.data: bytes must be a string", 2) end
	return { __data = bytes }
end

function M.is_data(v)
	return type(v) == "table" and type(rawget(v, "__data")) == "string"
end

function M.is_null(v)
	return v == NULL
end

function M.float(x)
	if type(x) ~= "number" then error("opack.float: a number is needed", 2) end
	return { __float = x }
end

local function hex_to_bytes(h)
	return (h:gsub("%x%x", function(p) return char(tonumber(p, 16)) end))
end

function M.uuid(v)
	if type(v) == "string" and #v == 36 and v:match("^%x+%-%x+%-%x+%-%x+%-%x+$") then
		v = hex_to_bytes(v:gsub("%-", ""))
	end
	if type(v) ~= "string" or #v ~= 16 then
		error("opack.uuid: 16 bytes or the 36-character form are needed", 2)
	end
	return { __uuid = v }
end

function M.is_uuid(v)
	return type(v) == "table" and type(rawget(v, "__uuid")) == "string"
end

function M.sized(n, width)
	if not is_int(n) or n < 0 or n >= TWO53 then error("opack.sized: an integer 0 ≤ n < 2^53 is needed", 2) end
	if width ~= 1 and width ~= 2 and width ~= 4 and width ~= 8 then
		error("opack.sized: width must be 1, 2, 4 or 8", 2)
	end
	if width < 8 and n >= 256 ^ width then error("opack.sized: n does not fit the width", 2) end
	return { __int = n, __width = width }
end

-- A non-negative integer of up to 16 little-endian bytes: a plain number when it is
-- below 2^53, a { __uint = bytes } otherwise.
local function uint_value(raw)
	local n = #raw
	local top = n
	while top > 0 and byte(raw, top) == 0 do top = top - 1 end
	if top < 7 or (top == 7 and byte(raw, 7) < 0x20) then
		return read_le(raw, 1, top)
	end
	return { __uint = raw }
end

function M.uint(le_bytes)
	if type(le_bytes) ~= "string" or #le_bytes == 0 or #le_bytes > 16 then
		error("opack.uint: 1 to 16 little-endian bytes are needed", 2)
	end
	return uint_value(le_bytes)
end

function M.is_uint(v)
	return type(v) == "table" and type(rawget(v, "__uint")) == "string"
end

local function check_u32(x, what)
	if not is_int(x) or x < 0 or x >= TWO32 then error("opack.u64: " .. what .. " must be an integer 0 ≤ x < 2^32", 3) end
end

-- The unsigned 64-bit integer hi * 2^32 + lo, computed without leaving the exact
-- range: a number when it is below 2^53, a { __uint = 8 bytes } otherwise. The
-- Companion `_sid` of `_sessionStop` (remote << 32 | local, research §7.5) is
-- opack.u64(remote, local).
function M.u64(hi, lo)
	check_u32(hi, "hi")
	check_u32(lo, "lo")
	return uint_value(le(lo, 4) .. le(hi, 4))
end

-- hi, lo of a non-negative integer number below 2^53 or of a { __uint } of up to 8
-- significant bytes; nil, err otherwise.
function M.u64_parts(v)
	if is_int(v) and v >= 0 and v < TWO53 then
		local lo = v % TWO32
		return (v - lo) / TWO32, lo
	end
	if M.is_uint(v) then
		local raw = v.__uint
		for i = 9, #raw do
			if byte(raw, i) ~= 0 then return nil, "opack.u64_parts: wider than 64 bits" end
		end
		raw = raw .. ("\0"):rep(8 - #raw)
		return read_le(raw, 5, 4), read_le(raw, 1, 4)
	end
	return nil, "opack.u64_parts: not a non-negative integer"
end

function M.array(t)
	t = t or {}
	if type(t) ~= "table" then error("opack.array: a table is needed", 2) end
	ARRAYS[t] = true
	return t
end

function M.ordered(entries)
	if type(entries) ~= "table" then error("opack.ordered: a list of { key, value } is needed", 2) end
	return { __ordered = entries }
end

-- The number of items if v is encoded as a list, nil if as a dict.
local function list_length(v)
	if ARRAYS[v] then
		local n = rawget(v, "n")
		if is_int(n) and n >= 0 then return n end
		return #v
	end
	local n = #v
	if n == 0 then return nil end
	local count = 0
	for _ in pairs(v) do count = count + 1 end
	if count ~= n then return nil end
	return n
end

function M.is_array(v)
	return type(v) == "table" and getmetatable(v) == nil and not rawget(v, "__ordered")
		and list_length(v) ~= nil
end

---------------------------------------------------------------------------
-- Numbers
---------------------------------------------------------------------------

-- The IEEE 754 binary64 of x, little-endian.
local function pack_double(x)
	local sign, e_bits, mant = 0, 0, 0
	if x ~= x then
		e_bits, mant = 2047, 2 ^ 51 -- the quiet NaN Python writes, sign clear
	else
		if x < 0 or (x == 0 and 1 / x < 0) then
			sign, x = 1, -x
		end
		if x == huge then
			e_bits = 2047
		elseif x ~= 0 then
			local m, e = frexp(x) -- x = m * 2^e, 0.5 ≤ m < 1
			e_bits = e + 1022
			if e_bits <= 0 then
				e_bits, mant = 0, ldexp(x, 1074) -- subnormal: a whole number below 2^52
			else
				mant = (m * 2 - 1) * 2 ^ 52
			end
		end
	end
	local lo = mant % TWO32
	local hi = (mant - lo) / TWO32 + e_bits * 2 ^ 20 + sign * 2 ^ 31
	return le(lo, 4) .. le(hi, 4)
end

local function unpack_double(s, i)
	local b1, b2, b3, b4, b5, b6, b7, b8 = byte(s, i, i + 7)
	local sign = b8 >= 128 and -1 or 1
	local e_bits = (b8 % 128) * 16 + floor(b7 / 16)
	local mant = (b7 % 16) * 2 ^ 48 + b6 * 2 ^ 40 + b5 * 2 ^ 32 + b4 * 2 ^ 24 + b3 * 2 ^ 16 + b2 * 256 + b1
	if e_bits == 2047 then
		if mant == 0 then return sign * huge end
		return 0 / 0
	elseif e_bits == 0 then
		return sign * ldexp(mant, -1074)
	end
	return sign * ldexp(mant + 2 ^ 52, e_bits - 1075)
end

local function unpack_float(s, i)
	local b1, b2, b3, b4 = byte(s, i, i + 3)
	local sign = b4 >= 128 and -1 or 1
	local e_bits = (b4 % 128) * 2 + floor(b3 / 128)
	local mant = (b3 % 128) * 65536 + b2 * 256 + b1
	if e_bits == 255 then
		if mant == 0 then return sign * huge end
		return 0 / 0
	elseif e_bits == 0 then
		return sign * ldexp(mant, -149)
	end
	return sign * ldexp(mant + 2 ^ 23, e_bits - 150)
end

M._pack_double, M._unpack_double, M._unpack_float = pack_double, unpack_double, unpack_float

local function int_literal(n)
	if n >= -1 and n <= 39 then return char(8 + n) end
	if n < 0 then
		local m = -n
		local lo = m % TWO32
		local hi = (m - lo) / TWO32
		if lo == 0 then
			hi = (TWO32 - hi) % TWO32
		else
			lo, hi = TWO32 - lo, TWO32 - 1 - hi
		end
		return char(0x33) .. le(lo, 4) .. le(hi, 4)
	end
	if n <= 0xFF then return char(0x30, n) end
	if n <= 0xFFFF then return char(0x31) .. le(n, 2) end
	if n <= 0xFFFFFFFF then return char(0x32) .. le(n, 4) end
	return char(0x33) .. le(n, 8)
end

-- The key under which a value sits in the object table: equal keys for values
-- pyatv's decoder finds equal (Python ==), nil for a value equal to nothing (NaN).
local function num_key(x)
	if x ~= x then return nil end
	if x == 0 then return "n0" end
	return "n" .. format("%.17g", x)
end

local function uint_key(raw)
	local top = #raw
	while top > 0 and byte(raw, top) == 0 do top = top - 1 end
	return "b" .. sub(raw, 1, top)
end

---------------------------------------------------------------------------
-- Encoder
---------------------------------------------------------------------------

local function pointer(i)
	if i <= 0x20 then return char(0xA0 + i) end
	if i <= 0xFF then return char(0xC1, i) end
	if i <= 0xFFFF then return char(0xC2) .. le(i, 2) end
	if i <= 0xFFFFFF then return char(0xC3) .. le(i, 3) end
	return char(0xC4) .. le(i, 4)
end

local function length_prefixed(short_base, long_tags, widths, bytes)
	local n = #bytes
	if n <= 32 then return char(short_base + n) .. bytes end
	for k = 1, #widths do
		if n < 256 ^ widths[k] then return char(long_tags[k]) .. le(n, widths[k]) .. bytes end
	end
	fail("opack: value too long to encode")
end

local STRING_TAGS, STRING_WIDTHS = { 0x61, 0x62, 0x63, 0x64 }, { 1, 2, 3, 4 }
local DATA_TAGS, DATA_WIDTHS = { 0x91, 0x92, 0x93, 0x94 }, { 1, 2, 4, 8 }

local function emit(st, s)
	local n = st.n + 1
	st.n = n
	st.out[n] = s
end

-- A value that may go in the object table: a pointer if an equal one is there, else
-- the literal, which then goes in unless it is one byte long.
local function scalar(st, literal, key)
	if #literal == 1 then
		emit(st, literal)
		return
	end
	local index = key and st.index[key]
	if index then
		emit(st, pointer(index))
		return
	end
	if key then st.index[key] = st.count end
	st.count = st.count + 1
	emit(st, literal)
end

local KEY_RANK = { boolean = 1, number = 2, string = 3, table = 4 }

local function table_sort_key(t)
	if M.is_data(t) then return "d" .. t.__data end
	if M.is_uuid(t) then return "u" .. t.__uuid end
	if M.is_uint(t) then return "b" .. t.__uint end
	if t == NULL then return "0" end
	return "t" .. tostring(t)
end

local function key_less(a, b)
	local ta, tb = type(a), type(b)
	if ta ~= tb then return KEY_RANK[ta] < KEY_RANK[tb] end
	if ta == "boolean" then return b and not a end
	if ta == "table" then return table_sort_key(a) < table_sort_key(b) end
	return a < b
end

local encode_value

local function encode_entries(st, entries, depth)
	local n = #entries
	emit(st, char(0xE0 + (n < 15 and n or 15)))
	for i = 1, n do
		local e = entries[i]
		if type(e) ~= "table" then fail("opack: an ordered entry is not a { key, value } pair") end
		if e[1] == nil then fail("opack: an ordered entry has no key") end
		encode_value(st, e[1], depth)
		encode_value(st, e[2], depth)
	end
	if n >= 15 then emit(st, char(0x03)) end
end

local function encode_table(st, v, depth)
	if depth > MAX_DEPTH then fail("opack: nested deeper than " .. MAX_DEPTH .. " (a cycle?)") end
	local raw = rawget(v, "__data")
	if raw ~= nil then
		if type(raw) ~= "string" then fail("opack: __data must be a string") end
		return scalar(st, length_prefixed(0x70, DATA_TAGS, DATA_WIDTHS, raw), "d" .. raw)
	end
	raw = rawget(v, "__float")
	if raw ~= nil then
		return scalar(st, char(0x36) .. pack_double(raw), num_key(raw))
	end
	raw = rawget(v, "__uuid")
	if raw ~= nil then
		if type(raw) ~= "string" or #raw ~= 16 then fail("opack: __uuid must be 16 bytes") end
		return scalar(st, char(0x05) .. raw, "u" .. raw)
	end
	raw = rawget(v, "__uint")
	if raw ~= nil then
		local value = type(raw) == "string" and #raw >= 1 and #raw <= 16 and uint_value(raw)
		if not value then fail("opack: __uint must be 1 to 16 bytes") end
		if type(value) == "number" then
			return scalar(st, int_literal(value), num_key(value))
		end
		local width = #raw <= 8 and 8 or 16
		local padded = raw .. ("\0"):rep(width - #raw)
		return scalar(st, char(width == 8 and 0x33 or 0x34) .. padded, uint_key(raw))
	end
	raw = rawget(v, "__int")
	if raw ~= nil then
		local width = rawget(v, "__width")
		local tag = ({ [1] = 0x30, [2] = 0x31, [4] = 0x32, [8] = 0x33 })[width]
		if not tag or not is_int(raw) or raw < 0 or raw >= TWO53 then fail("opack: bad sized integer") end
		return scalar(st, char(tag) .. le(raw, width), num_key(raw))
	end
	raw = rawget(v, "__ordered")
	if raw ~= nil then
		if type(raw) ~= "table" then fail("opack: __ordered must be a list") end
		return encode_entries(st, raw, depth + 1)
	end
	local n = list_length(v)
	if n then
		emit(st, char(0xD0 + (n < 15 and n or 15)))
		for i = 1, n do
			encode_value(st, v[i], depth + 1)
		end
		if n >= 15 then emit(st, char(0x03)) end
		return
	end
	local keys = {}
	for k in pairs(v) do
		local tk = type(k)
		if not KEY_RANK[tk] then fail("opack: a dict key of type " .. tk .. " cannot be encoded") end
		keys[#keys + 1] = k
	end
	sort(keys, key_less)
	local entries = {}
	for i = 1, #keys do
		entries[i] = { keys[i], v[keys[i]] }
	end
	return encode_entries(st, entries, depth + 1)
end

encode_value = function(st, v, depth)
	local tv = type(v)
	if v == nil or v == NULL then
		emit(st, char(0x04))
	elseif tv == "boolean" then
		emit(st, char(v and 0x01 or 0x02))
	elseif tv == "number" then
		if is_int(v) then
			if v >= TWO53 or v <= -TWO53 then
				fail("opack: integer " .. format("%.17g", v) .. " is beyond ±2^53; use opack.u64, opack.uint or opack.float")
			end
			scalar(st, int_literal(v), num_key(v))
		else
			scalar(st, char(0x36) .. pack_double(v), num_key(v))
		end
	elseif tv == "string" then
		scalar(st, length_prefixed(0x40, STRING_TAGS, STRING_WIDTHS, v), "s" .. v)
	elseif tv == "table" then
		encode_table(st, v, depth)
	else
		fail("opack: a " .. tv .. " cannot be encoded")
	end
end

local function encode(value)
	local st = { out = {}, n = 0, index = {}, count = 0 }
	encode_value(st, value, 0)
	return concat(st.out)
end

function M.encode(value)
	return guarded(encode, value)
end

---------------------------------------------------------------------------
-- Decoder
---------------------------------------------------------------------------

local function need(st, pos, n)
	if pos + n - 1 > st.len then fail(format("opack: truncated at byte %d", pos)) end
end

local function remember(st, v, key)
	if key ~= nil then
		if st.seen[key] then return end
		st.seen[key] = true
	end
	local n = st.count + 1
	st.count = n
	st.objects[n] = v
end

local function value_key(v)
	local tv = type(v)
	if tv == "number" then return num_key(v) end
	if tv == "string" then return "s" .. v end
	if M.is_data(v) then return "d" .. v.__data end
	if M.is_uuid(v) then return "u" .. v.__uuid end
	return uint_key(v.__uint)
end

-- An 8-byte integer: unsigned below 2^53, signed (two's complement) down to -(2^53-1),
-- { __uint } otherwise.
local function int64_value(raw)
	local hi = read_le(raw, 5, 4)
	if hi >= 0x80000000 then
		local lo = read_le(raw, 1, 4)
		local m
		if lo == 0 then
			m = (TWO32 - hi) * TWO32
		else
			m = (TWO32 - 1 - hi) * TWO32 + (TWO32 - lo)
		end
		if m < TWO53 then return -m end
		return { __uint = raw }
	end
	return uint_value(raw)
end

local decode_value

local function decode_container(st, pos, depth, is_dict, count)
	if depth >= MAX_DEPTH then fail(format("opack: nested deeper than %d at byte %d", MAX_DEPTH, pos - 1)) end
	local out, n = {}, 0
	local endless = count == 15
	while true do
		if endless then
			need(st, pos, 1)
			if byte(st.s, pos) == 0x03 then
				pos = pos + 1
				break
			end
		elseif n == count then
			break
		end
		n = n + 1
		if is_dict then
			local k, v
			k, pos = decode_value(st, pos, depth + 1)
			v, pos = decode_value(st, pos, depth + 1)
			if k ~= k then fail(format("opack: a dict key is NaN before byte %d", pos)) end
			out[k] = v
		else
			out[n], pos = decode_value(st, pos, depth + 1)
		end
	end
	if not is_dict then
		out.n = n
		ARRAYS[out] = true
	end
	return out, pos
end

decode_value = function(st, pos, depth)
	need(st, pos, 1)
	local s = st.s
	local tag = byte(s, pos)
	pos = pos + 1
	local v
	if tag == 0x01 then
		return true, pos
	elseif tag == 0x02 then
		return false, pos
	elseif tag == 0x04 then
		return NULL, pos
	elseif tag >= 0x07 and tag <= 0x2F then
		return tag - 8, pos
	elseif tag == 0x05 then
		need(st, pos, 16)
		v = { __uuid = sub(s, pos, pos + 15) }
		pos = pos + 16
	elseif tag == 0x06 then
		need(st, pos, 8)
		v = uint_value(sub(s, pos, pos + 7))
		pos = pos + 8
	elseif tag >= 0x30 and tag <= 0x34 then
		local width = 2 ^ (tag - 0x30)
		need(st, pos, width)
		local raw = sub(s, pos, pos + width - 1)
		if width == 8 then
			v = int64_value(raw)
		else
			v = uint_value(raw)
		end
		pos = pos + width
	elseif tag == 0x35 then
		need(st, pos, 4)
		v = unpack_float(s, pos)
		pos = pos + 4
	elseif tag == 0x36 then
		need(st, pos, 8)
		v = unpack_double(s, pos)
		pos = pos + 8
	elseif tag >= 0x40 and tag <= 0x64 then
		local len
		if tag <= 0x60 then
			len = tag - 0x40
		else
			local width = tag - 0x60
			need(st, pos, width)
			len = read_le(s, pos, width)
			pos = pos + width
		end
		need(st, pos, len)
		v = sub(s, pos, pos + len - 1)
		pos = pos + len
	elseif tag == 0x6F then
		local nul = find(s, "\0", pos, true)
		if not nul or nul > st.len then fail(format("opack: unterminated string at byte %d", pos - 1)) end
		v = sub(s, pos, nul - 1)
		pos = nul + 1
	elseif tag >= 0x70 and tag <= 0x94 then
		local len
		if tag <= 0x90 then
			len = tag - 0x70
		else
			local width = 2 ^ (tag - 0x91)
			need(st, pos, width)
			local raw = sub(s, pos, pos + width - 1)
			len = uint_value(raw)
			if type(len) ~= "number" then fail(format("opack: data length too large at byte %d", pos - 1)) end
			pos = pos + width
		end
		need(st, pos, len)
		v = { __data = sub(s, pos, pos + len - 1) }
		pos = pos + len
	elseif tag >= 0xA0 and tag <= 0xC4 then
		local index
		if tag <= 0xC0 then
			index = tag - 0xA0
		else
			local width = tag - 0xC0
			need(st, pos, width)
			index = read_le(s, pos, width)
			pos = pos + width
		end
		v = st.objects[index + 1]
		if v == nil then
			fail(format("opack: pointer to entry %d of %d at byte %d", index, st.count, pos - 1))
		end
		return v, pos
	elseif tag >= 0xD0 and tag <= 0xDF then
		return decode_container(st, pos, depth, false, tag - 0xD0)
	elseif tag >= 0xE0 and tag <= 0xEF then
		return decode_container(st, pos, depth, true, tag - 0xE0)
	elseif tag == 0x03 then
		fail(format("opack: unexpected terminator at byte %d", pos - 1))
	else
		fail(format("opack: unknown tag 0x%02x at byte %d", tag, pos - 1))
	end
	-- An empty string or empty data is one byte long, like the values returned above,
	-- and stays out of the table (pyatv's format notes and its encoder; its decoder alone
	-- adds them).
	if tag ~= 0x40 and tag ~= 0x70 then remember(st, v, value_key(v)) end
	return v, pos
end

local function decode(bytes, pos)
	local st = { s = bytes, len = #bytes, objects = {}, count = 0, seen = {} }
	return decode_value(st, pos, 0)
end

function M.decode(bytes, pos)
	if type(bytes) ~= "string" then error("opack.decode: bytes must be a string", 2) end
	pos = pos or 1
	if not is_int(pos) or pos < 1 then error("opack.decode: pos must be a positive integer", 2) end
	return guarded(decode, bytes, pos)
end

---------------------------------------------------------------------------
-- A compact text form for logs and test failures
---------------------------------------------------------------------------

local function hex(s)
	return (s:gsub(".", function(c) return format("%02x", byte(c)) end))
end

local function repr(v, max_bytes, depth)
	local tv = type(v)
	if v == NULL then return "null" end
	if tv == "string" then return (format("%q", v):gsub("\\\n", "\\n")) end
	if tv == "number" then
		if is_int(v) then return format("%.0f", v) end
		return format("%.17g", v)
	end
	if tv ~= "table" then return tostring(v) end
	if depth > MAX_DEPTH then return "…" end
	local raw = rawget(v, "__data")
	if type(raw) == "string" then
		if #raw > max_bytes then return format("<%s… %d bytes>", hex(sub(raw, 1, max_bytes)), #raw) end
		return "<" .. hex(raw) .. ">"
	end
	if rawget(v, "__float") ~= nil then return "float(" .. repr(v.__float, max_bytes, depth) .. ")" end
	if rawget(v, "__uuid") ~= nil then return "uuid(" .. hex(v.__uuid) .. ")" end
	if rawget(v, "__uint") ~= nil then return "uint(" .. hex(v.__uint:reverse()) .. ")" end
	if rawget(v, "__int") ~= nil then return repr(v.__int, max_bytes, depth) end
	local parts = {}
	local entries = rawget(v, "__ordered")
	local n = not entries and list_length(v)
	if n then
		for i = 1, n do
			parts[i] = repr(v[i] == nil and NULL or v[i], max_bytes, depth + 1)
		end
		return "[" .. concat(parts, ",") .. "]"
	end
	if not entries then
		local keys = {}
		for k in pairs(v) do keys[#keys + 1] = k end
		sort(keys, key_less)
		entries = {}
		for i = 1, #keys do entries[i] = { keys[i], v[keys[i]] } end
	end
	for i = 1, #entries do
		parts[i] = repr(entries[i][1], max_bytes, depth + 1) .. ":" .. repr(entries[i][2], max_bytes, depth + 1)
	end
	return "{" .. concat(parts, ",") .. "}"
end

-- repr(value[, max_bytes]): one line, keys sorted (or in the order of
-- opack.ordered), data as <hex> cut after max_bytes (default 16).
function M.repr(value, max_bytes)
	return (repr(value, max_bytes or 16, 0))
end

return M
