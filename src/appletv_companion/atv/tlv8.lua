-- atv/tlv8.lua: TLV8, the type-length-value encoding of HomeKit pairing that
-- the Companion protocol carries inside the `_pd` data of its pairing frames
-- (docs/research/companion-protocol.md §4; the interface is docs/v1-design.md
-- §3.2). Our own Lua, written from pyatv's implementation (MIT, read and cited,
-- not copied): pyatv/auth/hap_tlv8.py (read_tlv, write_tlv, stringify, and its
-- TlvValue and ErrorCode tables) and tests/auth/test_hap_tlv8.py.
--
-- An item is one type byte, one length byte and that many value bytes. A value
-- longer than 255 bytes goes out as consecutive items of the same type, 255
-- bytes each and then the rest, and the reader joins them again.
--
--   encode(items) → bytes | nil, err
--     items: a list of { type, value }, written in that order. type: 0 to 255;
--     value: a byte string, or a number 0 to 255 for a one-byte value (SeqNo,
--     Method, Error). An empty value is written as one item of length 0, as HAP
--     defines it (pyatv's writer leaves it out; no message of ours has one).
--     Two consecutive items of the same type would read back as one value.
--   decode(bytes) → { [type] = value } | nil, err
--     Every repeat of a type is appended to its value, whether or not it follows
--     the previous one (pyatv's read_tlv). An item that runs past the end is an
--     error (pyatv's reader would take the short value).
--   uint(value) → number: a little-endian integer value (SeqNo, Error, BackOff), up
--     to 6 bytes; nil for an empty or longer value.
--   describe(map) → string: one line for logs, types in order, with the values of
--     Method, SeqNo, Error and BackOff and only the lengths of the others (as
--     pyatv's stringify, so no key material reaches a log).

local M = {}

local byte, char, sub, format = string.byte, string.char, string.sub, string.format
local concat, sort = table.concat, table.sort

M.types = {
	Method = 0x00,
	Identifier = 0x01,
	Salt = 0x02,
	PublicKey = 0x03,
	Proof = 0x04,
	EncryptedData = 0x05,
	SeqNo = 0x06,
	Error = 0x07,
	BackOff = 0x08,
	Certificate = 0x09,
	Signature = 0x0A,
	Permissions = 0x0B,
	FragmentData = 0x0C,
	FragmentLast = 0x0D,
	Name = 0x11,
	Flags = 0x13,
}

M.errors = {
	Unknown = 0x01,
	Authentication = 0x02,
	BackOff = 0x03,
	MaxPeers = 0x04,
	MaxTries = 0x05,
	Unavailable = 0x06,
	Busy = 0x07,
}

M.methods = {
	PairSetup = 0x00,
	PairSetupWithAuth = 0x01,
	PairVerify = 0x02,
	AddPairing = 0x03,
	RemovePairing = 0x04,
	ListPairing = 0x05,
}

local function invert(t)
	local out = {}
	for name, value in pairs(t) do out[value] = name end
	return out
end

local TYPE_NAMES, ERROR_NAMES, METHOD_NAMES = invert(M.types), invert(M.errors), invert(M.methods)

local function is_byte(n)
	return type(n) == "number" and n == math.floor(n) and n >= 0 and n <= 255
end

function M.encode(items)
	if type(items) ~= "table" then return nil, "tlv8: items must be a list of { type, value }" end
	local out, n = {}, 0
	for i = 1, #items do
		local item = items[i]
		if type(item) ~= "table" then return nil, format("tlv8: item %d is not a { type, value } pair", i) end
		local t, v = item[1], item[2]
		if not is_byte(t) then return nil, format("tlv8: item %d has no type 0 to 255", i) end
		if is_byte(v) then
			v = char(v)
		elseif type(v) ~= "string" then
			return nil, format("tlv8: item %d (type 0x%02x) has no string value", i, t)
		end
		local len = #v
		if len == 0 then
			n = n + 1
			out[n] = char(t, 0)
		end
		local p = 1
		while p <= len do
			local chunk = sub(v, p, p + 254)
			n = n + 1
			out[n] = char(t, #chunk) .. chunk
			p = p + 255
		end
	end
	return concat(out)
end

function M.decode(bytes)
	if type(bytes) ~= "string" then return nil, "tlv8: bytes must be a string" end
	local parts, pos, len = {}, 1, #bytes
	while pos <= len do
		if pos + 1 > len then return nil, format("tlv8: item at byte %d has no length", pos) end
		local t, l = byte(bytes, pos, pos + 1)
		if pos + 1 + l > len then
			return nil, format("tlv8: item 0x%02x at byte %d runs past the end (%d of %d bytes)", t, pos, len - pos - 1, l)
		end
		local list = parts[t]
		if not list then
			list = {}
			parts[t] = list
		end
		list[#list + 1] = sub(bytes, pos + 2, pos + 1 + l)
		pos = pos + 2 + l
	end
	local map = {}
	for t, list in pairs(parts) do map[t] = concat(list) end
	return map
end

function M.uint(value)
	if type(value) ~= "string" or #value == 0 or #value > 6 then return nil end
	local v = 0
	for i = #value, 1, -1 do v = v * 256 + byte(value, i) end
	return v
end

function M.describe(map)
	if type(map) ~= "table" then return tostring(map) end
	local types = {}
	for t in pairs(map) do types[#types + 1] = t end
	sort(types, function(a, b)
		if type(a) == type(b) and (type(a) == "number" or type(a) == "string") then return a < b end
		return type(a) < type(b)
	end)
	local parts = {}
	for i = 1, #types do
		local t, v = types[i], map[types[i]]
		local name = TYPE_NAMES[t] or (type(t) == "number" and format("0x%02x", t) or tostring(t))
		local n = M.uint(v)
		local text
		if t == M.types.Method and n then
			text = METHOD_NAMES[n] or tostring(n)
		elseif t == M.types.SeqNo and n then
			text = "M" .. n
		elseif t == M.types.Error and n then
			text = ERROR_NAMES[n] or tostring(n)
		elseif t == M.types.BackOff and n then
			text = n .. " s"
		else
			text = (type(v) == "string" and #v or 0) .. " bytes"
		end
		parts[i] = name .. "=" .. text
	end
	return concat(parts, ", ")
end

return M
