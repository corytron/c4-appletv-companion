-- atv.opack against pyatv 0.18.0's own bytes (tests/fixtures/opack_vectors.lua, made by
-- tools/proto/vectors_codec.py from pyatv's opack.pack, opack.unpack and its Companion stack), then
-- what pyatv cannot make: negative integers, the signed reading of 8-byte integers, the empty string
-- and empty data outside the object table, NUL-terminated strings, sorted keys, lists, the limits
-- and the errors (docs/research/companion-protocol.md §3; docs/v1-design.md §3.2).
--
-- Value forms of the fixtures (`node` below turns one into a Lua value, `matches` compares a
-- decoded value with one):
--   { "null" }  { "bool", b }  { "int", n }  { "uint", "little-endian hex" }  { "sized", n, width }
--   { "float", x | "nan" | "inf" | "-inf" | "-0" }  { "str", s }  { "strrep", s, count }
--   { "data", "hex" }  { "datarep", "hex", count }  { "uuid", "hex" }
--   { "list", node, … }  { "dict", { key node, value node }, … } (keys in pyatv's order)

local opack = require("atv.opack")
local V = require("fixtures.opack_vectors")

local function unhex(h)
	return (h:gsub("%x%x", function(p) return string.char(tonumber(p, 16)) end))
end

local function hex(s)
	return (s:gsub(".", function(c) return string.format("%02x", c:byte()) end))
end

local NEG_ZERO = 0 * -1

local function number_of(x)
	if x == "nan" then return 0 / 0 end
	if x == "inf" then return math.huge end
	if x == "-inf" then return -math.huge end
	if x == "-0" then return NEG_ZERO end
	return x
end

-- The Lua value to encode for a fixture node.
local function node(n)
	local kind = n[1]
	if kind == "null" then return opack.null end
	if kind == "bool" or kind == "int" or kind == "str" then return n[2] end
	if kind == "uint" then return opack.uint(unhex(n[2])) end
	if kind == "sized" then return opack.sized(n[2], n[3]) end
	if kind == "float" then return opack.float(number_of(n[2])) end
	if kind == "strrep" then return string.rep(n[2], n[3]) end
	if kind == "data" then return opack.data(unhex(n[2])) end
	if kind == "datarep" then return opack.data(string.rep(unhex(n[2]), n[3])) end
	if kind == "uuid" then return opack.uuid(unhex(n[2])) end
	if kind == "list" then
		local t = { n = #n - 1 }
		for i = 2, #n do t[i - 1] = node(n[i]) end
		return opack.array(t)
	end
	if kind == "dict" then
		local entries = {}
		for i = 2, #n do entries[i - 1] = { node(n[i][1]), node(n[i][2]) } end
		return opack.ordered(entries)
	end
	error("unknown fixture form " .. tostring(kind))
end

local function strip(raw)
	return (raw:gsub("%z+$", ""))
end

-- nil when the decoded value v is what node n describes, else where and why not.
local matches

local function find_key(t, kn)
	local kind = kn[1]
	if kind == "str" or kind == "int" or kind == "bool" then return kn[2], t[kn[2]] ~= nil end
	if kind == "null" then return opack.null, t[opack.null] ~= nil end
	for k in pairs(t) do
		if matches(kn, k) == nil then return k, true end
	end
	return nil, false
end

matches = function(n, v, path)
	path = path or "value"
	local kind = n[1]
	local function no(why)
		local got = opack.repr(v)
		if #got > 80 then got = got:sub(1, 80) .. "…" end
		return path .. ": " .. why .. " (got " .. got .. ")"
	end
	if kind == "null" then
		if v ~= opack.null then return no("not null") end
	elseif kind == "bool" or kind == "str" then
		if v ~= n[2] then return no("not " .. tostring(n[2])) end
	elseif kind == "strrep" then
		if v ~= string.rep(n[2], n[3]) then return no("not the repeated string") end
	elseif kind == "int" or kind == "sized" then
		if v ~= n[2] then return no("not " .. string.format("%.0f", n[2])) end
	elseif kind == "float" then
		local x = number_of(n[2])
		if type(v) ~= "number" then return no("not a number") end
		if x ~= x then
			if v == v then return no("not NaN") end
		elseif v ~= x or (x == 0 and 1 / x ~= 1 / v) then
			return no("not " .. tostring(x))
		end
	elseif kind == "uint" then
		if type(v) == "number" then
			if opack.uint(unhex(n[2])) ~= v then return no("not the integer") end
		elseif not opack.is_uint(v) then
			return no("not a big integer")
		elseif strip(v.__uint) ~= strip(unhex(n[2])) then
			return no("other bytes")
		end
	elseif kind == "data" or kind == "datarep" then
		local want = kind == "data" and unhex(n[2]) or string.rep(unhex(n[2]), n[3])
		if not opack.is_data(v) then return no("not data") end
		if v.__data ~= want then return no("other bytes") end
	elseif kind == "uuid" then
		if not (opack.is_uuid(v) and v.__uuid == unhex(n[2])) then return no("not that UUID") end
	elseif kind == "list" then
		if type(v) ~= "table" or not opack.is_array(v) then return no("not a list") end
		if v.n ~= #n - 1 then return no("has " .. tostring(v.n) .. " items, not " .. (#n - 1)) end
		for i = 2, #n do
			local why = matches(n[i], v[i - 1], path .. "[" .. (i - 1) .. "]")
			if why then return why end
		end
	elseif kind == "dict" then
		if type(v) ~= "table" or opack.is_data(v) or (opack.is_array(v) and next(v) ~= nil) then
			return no("not a dict")
		end
		local count = 0
		for _ in pairs(v) do count = count + 1 end
		if count ~= #n - 1 then return no("has " .. count .. " keys, not " .. (#n - 1)) end
		for i = 2, #n do
			local k, present = find_key(v, n[i][1])
			if not present then return no("has no key " .. opack.repr(node(n[i][1]))) end
			local why = matches(n[i][2], v[k], path .. "." .. opack.repr(k))
			if why then return why end
		end
	else
		error("unknown fixture form " .. tostring(kind))
	end
	return nil
end

local function encode_hex(v)
	local bytes, err = opack.encode(v)
	assert(bytes, err)
	return hex(bytes)
end

describe("atv.opack", function()
	describe("against pyatv", function()
		it("encodes every value as pyatv's opack.pack does", function()
			for _, case in ipairs(V.encode) do
				assert.equal(case.hex, encode_hex(node(case.value)), case.name)
			end
		end)

		it("reads every one of those back", function()
			for _, case in ipairs(V.encode) do
				local v, pos = opack.decode(unhex(case.hex))
				assert.is_nil(matches(case.value, v), case.name)
				assert.equal(#case.hex / 2 + 1, pos, case.name)
			end
		end)

		it("encodes and reads long strings and data, with 2-, 3- and 4-byte lengths", function()
			for _, case in ipairs(V.long) do
				local value = node(case.value)
				local raw = opack.is_data(value) and value.__data or value
				local bytes = assert(opack.encode(value))
				assert.equal(case.head, hex(bytes:sub(1, #case.head / 2)), case.name)
				assert.equal(#case.head / 2 + #raw, #bytes, case.name)
				assert.is_true(bytes:sub(#case.head / 2 + 1) == raw, case.name)
				local back = opack.decode(bytes)
				assert.is_nil(matches(case.value, back), case.name)
			end
		end)

		it("decodes as pyatv's opack.unpack does", function()
			for _, case in ipairs(V.decode) do
				local bytes = unhex(case.hex)
				local v, pos = opack.decode(bytes)
				assert.is_nil(matches(case.value, v), case.name)
				assert.equal(#bytes + 1, pos, case.name)
			end
		end)

		it("writes the decoder's pointers where pyatv's encoder points one entry too far", function()
			for _, case in ipairs(V.encoder_fixes) do
				assert.equal(case.hex, encode_hex(node(case.value)), case.name)
			end
		end)

		it("encodes every message as pyatv's Companion stack sent it, given pyatv's key order", function()
			-- out: CompanionAPI's requests and events (research §3.4) and the pairing frames as
			-- auth.py builds them; in: the box's replies, events and pairing answers.
			assert.is_true(#V.messages >= 40)
			for _, m in ipairs(V.messages) do
				assert.equal(m.opack, encode_hex(node(m.value)), m.name)
			end
		end)

		it("decodes every message both ways, the box's replies, events and pairing frames included", function()
			for _, m in ipairs(V.messages) do
				local bytes = unhex(m.opack)
				local v, pos = opack.decode(bytes)
				assert.is_nil(matches(m.value, v), m.name)
				assert.equal(#bytes + 1, pos, m.name)
			end
		end)

		it("reads the fields a client needs from the box's messages", function()
			local by_name = {}
			for _, m in ipairs(V.messages) do by_name[m.name] = opack.decode(unhex(m.opack)) end
			local event = by_name["event SystemStatus 1, the docs' key order"]
			assert.equal("SystemStatus", event._i)
			assert.equal(1, event._t)
			assert.equal(1, event._c.state)
			assert.equal(798413326, event._x)
			local started = by_name["_sessionStart response"]
			assert.equal(3, started._t)
			assert.equal(5555, started._c._sid)
			local refused = by_name["error No request handler, pyatv's fake device"]
			assert.equal("No request handler", refused._em)
			assert.equal(58822, refused._ec)
			assert.is_nil(refused._c)
			local m2 = by_name["PS M2"]
			assert.is_true(opack.is_data(m2._pd))
		end)
	end)

	describe("integers", function()
		it("writes -1 as 0x07 and reads it back, which pyatv's own decoder cannot", function()
			assert.equal("07", encode_hex(-1))
			assert.equal(-1, (opack.decode(unhex("07"))))
		end)

		it("writes integers below -1 as 8-byte two's complement and reads them back", function()
			local cases = {
				{ -2, "33feffffffffffffff" },
				{ -40, "33d8ffffffffffffff" },
				{ -6714, "33c6e5ffffffffffff" },
				{ -2 ^ 31, "3300000080ffffffff" },
				{ -2 ^ 32, "3300000000ffffffff" },
				{ -(2 ^ 32 + 1), "33fffffffffeffffff" },
				{ -(2 ^ 53 - 1), "33010000000000e0ff" },
			}
			for _, c in ipairs(cases) do
				assert.equal(c[2], encode_hex(c[1]), tostring(c[1]))
				assert.equal(c[1], (opack.decode(unhex(c[2]))), c[2])
			end
		end)

		it("round-trips transaction ids up to 2^32 and beyond, and every integer below 2^53", function()
			local cases = { 0, 39, 40, 255, 256, 65535, 65536, 2 ^ 31 - 1, 2 ^ 31, 2 ^ 32 - 1, 2 ^ 32, 2 ^ 32 + 1,
				2 ^ 48 + 12345, 2 ^ 53 - 1 }
			for _, n in ipairs(cases) do
				local back = opack.decode(assert(opack.encode(n)))
				assert.equal(n, back, string.format("%.0f", n))
			end
		end)

		it("refuses a plain number at or beyond ±2^53 and points to the big-integer forms", function()
			for _, n in ipairs({ 2 ^ 53, -2 ^ 53, 2 ^ 60, 1e300 }) do
				local bytes, err = opack.encode(n)
				assert.is_nil(bytes)
				assert.is_truthy(err:find("2^53", 1, true), err)
			end
		end)

		it("reads 1-, 2- and 4-byte integers unsigned, as pyatv does", function()
			assert.equal(255, (opack.decode(unhex("30ff"))))
			assert.equal(58822, (opack.decode(unhex("31c6e5"))))
			assert.equal(4294967295, (opack.decode(unhex("32ffffffff"))))
		end)

		it("reads an 8-byte integer signed: all ones is -1, and outside ±2^53 it keeps the bytes", function()
			assert.equal(-1, (opack.decode(unhex("33ffffffffffffffff"))))
			local wide = opack.decode(unhex("330000000000000080"))
			assert.is_true(opack.is_uint(wide))
			assert.equal("0000000000000080", hex(wide.__uint))
			assert.equal("330000000000000080", encode_hex(wide))
			local big = opack.decode(unhex("330000000000002000"))
			assert.is_true(opack.is_uint(big))
			assert.equal("330000000000002000", encode_hex(big))
		end)

		it("keeps a 16-byte integer as bytes when it does not fit, and writes it back", function()
			local raw = "34" .. "01000000000000000000000000000001"
			local v = opack.decode(unhex(raw))
			assert.is_true(opack.is_uint(v))
			assert.equal(raw, encode_hex(v))
			assert.equal(7, (opack.decode(unhex("34" .. "07" .. string.rep("00", 15)))))
		end)

		it("builds the 64-bit combined sid from its halves without leaving the exact range", function()
			assert.equal(5555 * 2 ^ 32 + 123456, opack.u64(5555, 123456))
			assert.equal("3340e20100b3150000", encode_hex(opack.u64(5555, 123456)))
			local top = opack.u64(0xDEADBEEF, 0x0001E240)
			assert.is_true(opack.is_uint(top))
			assert.equal("3340e20100efbeadde", encode_hex(top))
			assert.equal("32ffffffff", encode_hex(opack.u64(0, 0xFFFFFFFF)))
			local hi, lo = opack.u64_parts(top)
			assert.equal(0xDEADBEEF, hi)
			assert.equal(0x0001E240, lo)
			hi, lo = opack.u64_parts(5555 * 2 ^ 32 + 123456)
			assert.equal(5555, hi)
			assert.equal(123456, lo)
			assert.is_nil((opack.u64_parts(-1)))
			assert.is_nil((opack.u64_parts(opack.decode(unhex("34" .. string.rep("ff", 16))))))
			assert.has_error(function() opack.u64(2 ^ 32, 0) end)
			assert.has_error(function() opack.u64(0, -1) end)
			assert.has_error(function() opack.u64(0.5, 0) end)
		end)

		it("forces a width with opack.sized, as pyatv's sized integers", function()
			assert.equal("3001", encode_hex(opack.sized(1, 1)))
			assert.equal("31e803", encode_hex(opack.sized(1000, 2)))
			assert.equal("3201000000", encode_hex(opack.sized(1, 4)))
			assert.equal("330100000000000000", encode_hex(opack.sized(1, 8)))
			assert.has_error(function() opack.sized(256, 1) end)
			assert.has_error(function() opack.sized(1, 3) end)
			assert.has_error(function() opack.sized(-1, 8) end)
		end)

		it("makes a big integer from little-endian bytes, a plain number when it fits", function()
			assert.equal(5, opack.uint("\5"))
			assert.equal(2 ^ 53 - 1, opack.uint(unhex("ffffffffffff1f")))
			assert.equal("33ffffffffffffffff", encode_hex(opack.uint(unhex("ffffffffffffffff"))))
			assert.has_error(function() opack.uint("") end)
			assert.has_error(function() opack.uint(string.rep("\1", 17)) end)
		end)
	end)

	describe("floats", function()
		it("writes non-integral numbers, infinities and NaN as float64 without opack.float", function()
			assert.equal("36000000000000f83f", encode_hex(1.5))
			assert.equal("36000000000000f07f", encode_hex(math.huge))
			assert.equal("36000000000000f0ff", encode_hex(-math.huge))
			assert.equal("36000000000000f87f", encode_hex(0 / 0))
		end)

		it("round-trips doubles bit for bit across normal, subnormal and extreme values", function()
			local values = { 1 / 3, -1 / 3, 2 ^ -1074, 2 ^ -1022, -2 ^ -1023, 2 ^ 1023 * (2 - 2 ^ -52), 123.456,
				-1e-300, 6.02214076e23, NEG_ZERO, 0.1 + 0.2 }
			for _, x in ipairs(values) do
				local back = opack.decode(assert(opack.encode(opack.float(x))))
				assert.equal(x, back, tostring(x))
				assert.equal(1 / x, 1 / back, tostring(x))
			end
		end)

		it("writes 1000.0 the way _touchStart carries it", function()
			assert.equal("360000000000408f40", encode_hex(opack.float(1000)))
		end)
	end)

	describe("object table and pointers", function()
		it("leaves the empty string and empty data out of the table, as pyatv's encoder and notes do", function()
			assert.equal("d340426162a0", encode_hex(opack.array({ "", "ab", "ab" })))
			assert.equal("d370726162a0", encode_hex(opack.array({ opack.data(""), opack.data("ab"), opack.data("ab") })))
			local v = opack.decode(unhex("d340426162a0"))
			assert.same({ "", "ab", "ab" }, { v[1], v[2], v[3] })
		end)

		it("points to an earlier key from a value and to a value from a key", function()
			-- table: "_i" 0, "_hidC" 1, "_c" 2, "x" 3; 13 is one byte and stays out
			local bytes = assert(opack.encode(opack.ordered({ { "_i", "_hidC" }, { "_c", opack.ordered({ { "_hidC", 13 },
				{ "x", "_i" } }) } })))
			assert.equal("e2425f69455f68696443425f63e2a1154178a0", hex(bytes))
			local v = opack.decode(bytes)
			assert.equal(13, v._c._hidC)
			assert.equal("_i", v._c.x)
		end)

		it("starts a new table for every decode, so pointers never reach across frames", function()
			assert.equal("ab", (opack.decode(unhex("426162"))))
			local v, err = opack.decode(unhex("a0"))
			assert.is_nil(v)
			assert.matches("pointer", err)
		end)

		it("reads a pointer to a NUL-terminated string, which pyatv cannot read", function()
			local v, pos = opack.decode(unhex("d26f666f6f00a0"))
			assert.same({ "foo", "foo" }, { v[1], v[2] })
			assert.equal(8, pos)
			assert.equal("", (opack.decode(unhex("6f00"))))
		end)

		it("writes pointers to the 0xc1 and 0xc2 forms and reads the 0xc3 and 0xc4 ones", function()
			local items = { n = 600 }
			for i = 1, 300 do items[i] = string.format("s%03d", i) end
			for i = 301, 600 do items[i] = items[i - 300] end
			local bytes = assert(opack.encode(opack.array(items)))
			assert.is_truthy(bytes:find(unhex("c121"), 1, true))
			assert.is_truthy(bytes:find(unhex("c22b01"), 1, true))
			local back = opack.decode(bytes)
			assert.equal(600, back.n)
			for i = 1, 600 do assert.equal(items[i], back[i]) end
		end)
	end)

	describe("lists and dicts", function()
		it("sorts the keys of a plain table: booleans, numbers, then strings", function()
			assert.equal("e3416109416210416304", encode_hex({ b = 8, a = 1, c = opack.null }))
			assert.equal("e40209010941610942616209", encode_hex({ ab = 1, a = 1, [true] = 1, [false] = 1 }))
			assert.equal("e30941610a41620c4164", encode_hex({ [4] = "d", [2] = "b", [1] = "a" }))
			local t1, t2 = {}, {}
			for i = 1, 20 do t1["k" .. i] = i end
			for i = 20, 1, -1 do t2["k" .. i] = i end
			assert.equal(encode_hex(t1), encode_hex(t2))
			assert.equal("ef", encode_hex(t1):sub(1, 2))
			assert.equal("03", encode_hex(t1):sub(-2))
		end)

		it("takes a non-empty sequence as a list, {} as an empty dict and opack.array for the rest", function()
			assert.equal("d2094161", encode_hex({ 1, "a" }))
			assert.equal("e0", encode_hex({}))
			assert.equal("d0", encode_hex(opack.array({})))
			assert.equal("d0", encode_hex(opack.array()))
			assert.equal("d34161044163", encode_hex(opack.array({ n = 3, "a", nil, "c" })))
			assert.equal("e1416e0b", encode_hex({ n = 3 }))
		end)

		it("marks decoded lists, with n, so empty and null-holding lists write back as lists", function()
			local v = opack.decode(unhex("d0"))
			assert.is_true(opack.is_array(v))
			assert.equal(0, v.n)
			assert.equal("d0", encode_hex(v))
			local w = opack.decode(unhex("d20404"))
			assert.equal(2, w.n)
			assert.equal(opack.null, w[1])
			assert.equal("d20404", encode_hex(w))
			assert.equal("e0", encode_hex(opack.decode(unhex("e0"))))
		end)

		it("writes 15 or more items as endless lists and dicts", function()
			local fifteen = {}
			for i = 1, 15 do fifteen[i] = i end
			assert.equal("df" .. "090a0b0c0d0e0f1011121314151617" .. "03", encode_hex(fifteen))
			local fourteen = {}
			for i = 1, 14 do fourteen[i] = i end
			assert.equal("de", encode_hex(fourteen):sub(1, 2))
		end)

		it("keeps null values and keys, booleans as keys, and data as values", function()
			local v = opack.decode(assert(opack.encode(opack.ordered({ { "a", opack.null }, { opack.null, true },
				{ false, opack.data("\0\1") } }))))
			assert.equal(opack.null, v.a)
			assert.is_true(v[opack.null])
			assert.equal("\0\1", v[false].__data)
		end)
	end)

	describe("errors are returned, never raised", function()
		local function refuses(h, text)
			local v, err = opack.decode(unhex(h))
			assert.is_nil(v, h)
			assert.is_string(err, h)
			assert.is_truthy(err:find(text, 1, true), h .. ": " .. err)
		end

		it("refuses every strict prefix of every message", function()
			for _, m in ipairs(V.messages) do
				local bytes = unhex(m.opack)
				for i = 0, #bytes - 1 do
					local v, err = opack.decode(bytes:sub(1, i))
					assert.is_nil(v, m.name .. " cut at " .. i)
					assert.is_string(err)
				end
			end
		end)

		it("refuses unknown tags, a stray terminator, bad pointers and NaN keys", function()
			refuses("00", "unknown tag 0x00")
			refuses("37", "unknown tag 0x37")
			refuses("6e", "unknown tag 0x6e")
			refuses("9f", "unknown tag 0x9f")
			refuses("f0", "unknown tag 0xf0")
			refuses("ff", "unknown tag 0xff")
			refuses("03", "terminator")
			refuses("d103", "terminator")
			refuses("d24161a1", "pointer to entry 1 of 1")
			refuses("c1ff", "pointer")
			refuses("e136000000000000f87f09", "NaN")
			refuses("6f6162", "unterminated")
			refuses("94ffffffffffffffff00", "data length")
			refuses("df4161", "truncated")
			refuses("ef41614162", "truncated")
		end)

		it("refuses nesting deeper than opack.MAX_DEPTH and reads anything up to it", function()
			local depth = opack.MAX_DEPTH
			local ok = string.rep("\209", depth - 1) .. "\208"
			local v = opack.decode(ok)
			assert.is_table(v)
			refuses(string.rep("d1", depth + 40) .. "d0", "nested deeper")
		end)

		it("returns nil and a reason for what cannot be encoded", function()
			local cycle = {}
			cycle[1] = cycle
			local bytes, err = opack.encode(cycle)
			assert.is_nil(bytes)
			assert.matches("deeper", err)
			bytes, err = opack.encode({ f = print })
			assert.is_nil(bytes)
			assert.matches("function", err)
			bytes, err = opack.encode({ [print] = 1 })
			assert.is_nil(bytes)
			assert.matches("key", err)
			bytes, err = opack.encode(opack.ordered({ "x" }))
			assert.is_nil(bytes)
			assert.matches("pair", err)
		end)

		it("raises only for a decode of a non-string, a programming error", function()
			assert.has_error(function() opack.decode(nil) end)
			assert.has_error(function() opack.decode("", 0) end)
			assert.has_error(function() opack.data(5) end)
			assert.has_error(function() opack.uuid("short") end)
			assert.has_error(function() opack.null.x = 1 end)
		end)
	end)

	describe("helpers", function()
		it("decodes from a position and returns where the value ends", function()
			local bytes = unhex("0943666f6f01")
			local v, pos = opack.decode(bytes)
			assert.equal(1, v)
			assert.equal(2, pos)
			v, pos = opack.decode(bytes, pos)
			assert.equal("foo", v)
			assert.equal(6, pos)
			v, pos = opack.decode(bytes, pos)
			assert.is_true(v)
			assert.equal(7, pos)
		end)

		it("takes a UUID as 16 bytes or in its 36-character form", function()
			local a = opack.uuid("12345678-1234-5678-1234-567812345678")
			assert.equal("0512345678123456781234567812345678", encode_hex(a))
			assert.equal(unhex("12345678123456781234567812345678"), opack.uuid(a.__uuid).__uuid)
		end)

		it("prints a value on one line for logs, with data cut short", function()
			local v = opack.decode(unhex(V.messages[1].opack))
			assert.equal('{"_c":{},"_i":"FetchAttentionState","_t":2,"_x":4660}', opack.repr(v))
			assert.equal('[<0001>,null,true,1.5,uuid(00000000000000000000000000000000)]',
				opack.repr(opack.array({ opack.data("\0\1"), opack.null, true, 1.5, opack.uuid(string.rep("\0", 16)) })))
			assert.equal("<00010203… 20 bytes>", opack.repr(opack.data(string.rep("\0\1\2\3", 5)), 4))
			assert.equal('{"b":2,"a":1}', opack.repr(opack.ordered({ { "b", 2 }, { "a", 1 } })))
		end)
	end)
end)
