-- atv.tlv8 against pyatv 0.18.0's write_tlv and read_tlv (tests/fixtures/tlv8_vectors.lua, made by
-- tools/proto/vectors_codec.py), the `_pd` of every pairing frame pyatv's Companion stack framed
-- (tests/fixtures/opack_vectors.lua), and what pyatv's writer and reader leave out: the empty value,
-- a value that runs past the end, the errors (docs/research/companion-protocol.md §4).

local tlv8 = require("atv.tlv8")
local opack = require("atv.opack")
local V = require("fixtures.tlv8_vectors")
local O = require("fixtures.opack_vectors")

local function unhex(h)
	return (h:gsub("%x%x", function(p) return string.char(tonumber(p, 16)) end))
end

local function hex(s)
	return (s:gsub(".", function(c) return string.format("%02x", c:byte()) end))
end

local function items_of(list)
	local out = {}
	for i, item in ipairs(list) do out[i] = { item[1], unhex(item[2]) } end
	return out
end

local function hex_map(map)
	local out = {}
	for t, v in pairs(map) do out[t] = hex(v) end
	return out
end

describe("atv.tlv8", function()
	describe("against pyatv", function()
		it("encodes every list of items as pyatv's write_tlv does, fragments included", function()
			for _, case in ipairs(V.encode) do
				local bytes, err = tlv8.encode(items_of(case.items))
				assert.is_nil(err, case.name)
				assert.equal(case.hex, hex(bytes), case.name)
			end
		end)

		it("reads every one of those back to its items", function()
			for _, case in ipairs(V.encode) do
				local want = {}
				for _, item in ipairs(case.items) do want[item[1]] = item[2] end
				assert.same(want, hex_map(assert(tlv8.decode(unhex(case.hex)))), case.name)
			end
		end)

		it("decodes as pyatv's read_tlv does, joining every repeat of a type", function()
			for _, case in ipairs(V.decode) do
				assert.same(case.map, hex_map(assert(tlv8.decode(unhex(case.hex)))), case.name)
			end
		end)

		it("writes and reads the _pd of every pairing frame pyatv framed", function()
			local seen = 0
			for _, m in ipairs(O.messages) do
				if m.tlv then
					seen = seen + 1
					local message = assert(opack.decode(unhex(m.opack)))
					assert.is_true(opack.is_data(message._pd), m.name)
					assert.equal(hex(message._pd.__data), hex(assert(tlv8.encode(items_of(m.tlv)))), m.name)
					local map = assert(tlv8.decode(message._pd.__data))
					for _, item in ipairs(m.tlv) do
						assert.equal(item[2], hex(map[item[1]]), m.name)
					end
				end
			end
			assert.equal(13, seen)
		end)
	end)

	describe("fragments", function()
		it("splits at 255 bytes and joins again, at every size around the boundaries", function()
			for _, n in ipairs({ 1, 254, 255, 256, 509, 510, 511, 766, 1000 }) do
				local value = string.rep("\171", n)
				local bytes = assert(tlv8.encode({ { 0x05, value } }))
				assert.equal(n + 2 * math.ceil(n / 255), #bytes, n)
				assert.equal(value, assert(tlv8.decode(bytes))[0x05], n)
			end
		end)

		it("keeps the item order of the list", function()
			assert.equal("0601030301aa0401bb", hex(assert(tlv8.encode({ { 6, 3 }, { 3, "\170" }, { 4, "\187" } }))))
		end)
	end)

	describe("beyond pyatv", function()
		it("writes an empty value as an item of length 0, which pyatv's writer leaves out", function()
			assert.equal("0100060101", hex(assert(tlv8.encode({ { 0x01, "" }, { 0x06, 1 } }))))
			local map = assert(tlv8.decode(unhex("0100060101")))
			assert.equal("", map[0x01])
		end)

		it("takes a number 0 to 255 as a one-byte value", function()
			assert.equal("000100060101", hex(assert(tlv8.encode({ { 0, 0 }, { 6, 1 } }))))
			assert.equal("0701ff", hex(assert(tlv8.encode({ { 7, 255 } }))))
		end)

		it("returns nil and a reason for what it cannot write", function()
			local cases = {
				{ { 256, "x" } }, { { -1, "x" } }, { { 1.5, "x" } }, { { "6", "x" } }, { { 6, 256 } }, { { 6, {} } },
				{ "not a pair" }, { { 6 } },
			}
			for i, items in ipairs(cases) do
				local bytes, err = tlv8.encode(items)
				assert.is_nil(bytes, i)
				assert.is_string(err, i)
			end
			assert.is_nil((tlv8.encode("x")))
		end)

		it("returns nil and a reason for bytes it cannot read, where pyatv would take a short value", function()
			for _, h in ipairs({ "06", "0602aa", "060101" .. "05", "0105aabbccdd" }) do
				local map, err = tlv8.decode(unhex(h))
				assert.is_nil(map, h)
				assert.is_string(err, h)
			end
			assert.is_nil((tlv8.decode(nil)))
			assert.same({}, tlv8.decode(""))
		end)
	end)

	describe("helpers", function()
		it("reads little-endian integers of up to 6 bytes", function()
			assert.equal(2, tlv8.uint("\2"))
			assert.equal(60, tlv8.uint("\60\0"))
			assert.equal(0x010203, tlv8.uint("\3\2\1"))
			assert.equal(2 ^ 48 - 1, tlv8.uint(string.rep("\255", 6)))
			assert.is_nil(tlv8.uint(""))
			assert.is_nil(tlv8.uint(string.rep("\1", 7)))
			assert.is_nil(tlv8.uint(nil))
		end)

		it("describes a map for logs without its values, except the small fields", function()
			local m2
			for _, case in ipairs(V.decode) do
				if case.name:find("M2", 1, true) then m2 = assert(tlv8.decode(unhex(case.hex))) end
			end
			assert.equal("Salt=16 bytes, PublicKey=384 bytes, SeqNo=M2, 0x1b=1 bytes", tlv8.describe(m2))
			assert.equal("SeqNo=M4, Error=Authentication", tlv8.describe(assert(tlv8.decode(unhex("060104070102")))))
			assert.equal("SeqNo=M4, Error=BackOff, BackOff=60 s",
				tlv8.describe(assert(tlv8.decode(unhex("06010407010308023c00")))))
			assert.equal("Method=PairSetup, SeqNo=M1", tlv8.describe(assert(tlv8.decode(unhex("000100060101")))))
			assert.equal("", tlv8.describe({}))
		end)

		it("names the HAP types, error codes and methods", function()
			assert.equal(0x06, tlv8.types.SeqNo)
			assert.equal(0x11, tlv8.types.Name)
			assert.equal(2, tlv8.errors.Authentication)
			assert.equal(2, tlv8.methods.PairVerify)
		end)
	end)
end)
