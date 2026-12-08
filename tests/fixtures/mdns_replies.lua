-- mDNS answers to the Companion question (atv/mdns.lua, atv/transport.lua),
-- for tests/spec/mdns_spec.lua and tests/spec/transport_spec.lua.
--
-- How they were made: assembled byte by byte below, with the small
-- assembler of this file (it shares no code with atv/mdns.lua). Their shape
-- is that of the answers the house's network sent to the same question on
-- 2026-12-04, learned on the VM without keeping any of it (atv/mdns.lua's
-- header lists it): flags 0x8400, the question repeated, TTL 10, one PTR in
-- the answers, then SRV, the Companion TXT, a _device-info._tcp TXT, AAAA
-- and A records in the additional section, names compressed through one or
-- two pointers. Every name, value, id and address is invented: the
-- placeholders of docs/scaffold-design.md §2 (boxes 10.0.2.180 and
-- 10.0.2.181, identity 00000000-0000-4000-8000-0000000000A1 and its sibling
-- ...A2, device ids in 00:00:5E:00:53:xx, rooms "Room A" and "Room B"), and
-- 192.0.2.30 for a Mac. The AAAA records use fe80::/10 and 2001:db8::/32.
-- Each message was also read with pyatv 0.18.0's own parser on the VM
-- (local/ref/pyatv: support/dns.py DnsMessage.unpack and core/mdns.py
-- ServiceParser.parse): the same instances, ports, addresses and TXT keys
-- as the spec expects.
--
-- Every message carries the query id 0x4331 (atv/mdns.lua QUERY_ID);
-- helpers/fake_net.lua's net:answer puts the id of the question a spec's
-- transport sent instead.

local M = {}

M.ID_A = "00000000-0000-4000-8000-0000000000A1"
M.ID_B = "00000000-0000-4000-8000-0000000000A2"
M.PORT_A = 49153
M.PORT_B = 50123
M.PORT_MAC = 49200

-- The assembler: parts appended in order; mark(key) names the offset of
-- the next byte, ptr(key) writes a compression pointer to it (RFC 1035
-- §4.1.4), record() writes one resource record with its RDLENGTH filled in.
local Msg = {}
Msg.__index = Msg

function M.message()
	return setmetatable({ parts = {}, len = 0, marks = {} }, Msg)
end

function Msg:raw(s)
	self.parts[#self.parts + 1] = s
	self.len = self.len + #s
	return self
end

function Msg:hex(h)
	return self:raw((h:gsub("%s+", ""):gsub("%x%x", function(x) return string.char(tonumber(x, 16)) end)))
end

function Msg:u16(n)
	return self:raw(string.char(math.floor(n / 256) % 256, n % 256))
end

function Msg:u32(n)
	return self:u16(math.floor(n / 65536)):u16(n % 65536)
end

function Msg:mark(key)
	self.marks[key] = self.len
	return self
end

-- Labels, each as <length><bytes>; a string key in place of a label marks
-- the offset where the next label starts (written { mark = "key" }).
function Msg:labels(...)
	for _, item in ipairs({ ... }) do
		if type(item) == "table" then
			self:mark(item.mark)
		else
			self:raw(string.char(#item) .. item)
		end
	end
	return self
end

function Msg:root()
	return self:raw("\0")
end

function Msg:ptr(key)
	local offset = assert(self.marks[key], "no mark " .. tostring(key))
	return self:u16(0xC000 + offset)
end

function Msg:header(id, flags, qd, an, ns, ar)
	return self:u16(id):u16(flags):u16(qd):u16(an):u16(ns):u16(ar)
end

-- name(self) writes the owner name; rdata(self) the data.
function Msg:record(name, rtype, class, ttl, rdata)
	name(self)
	self:u16(rtype):u16(class):u32(ttl)
	local at = #self.parts + 1
	self:raw("\0\0")
	local start = self.len
	rdata(self)
	self.parts[at] = string.char(math.floor((self.len - start) / 256), (self.len - start) % 256)
	return self
end

function Msg:bytes()
	return table.concat(self.parts)
end

-- TXT data: each string as <length><bytes> (RFC 6763 §6.1).
local function txt(...)
	local strings = { ... }
	return function(m)
		for _, s in ipairs(strings) do
			m:raw(string.char(#s) .. s)
		end
	end
end

local function ip4(a, b, c, d)
	return function(m) m:raw(string.char(a, b, c, d)) end
end

local function ip6(h)
	return function(m) m:hex(h) end
end

local function at(key)
	return function(m) m:ptr(key) end
end

M.T_A, M.T_PTR, M.T_TXT, M.T_AAAA, M.T_SRV = 1, 12, 16, 28, 33
local IN, FLUSH, TTL = 1, 0x8001, 10

-- The question as a legacy answer repeats it: _companion-link._tcp.local,
-- PTR, class IN with the QU bit, marked "svc", "tcp" and "local".
local function question(m)
	m:labels({ mark = "svc" }, "_companion-link", { mark = "tcp" }, "_tcp", { mark = "local" }, "local"):root()
	m:u16(M.T_PTR):u16(0x8001)
end

-- One box's records after its PTR: SRV, Companion TXT, _device-info TXT,
-- AAAA records, A records. `b` = { key, label, host, port, txt = { ... },
-- model, a = { ip4(...) ... }, aaaa = { ... }, class }.
local function box_records(m, b)
	local class = b.class or IN
	m:record(at(b.key), M.T_SRV, class, TTL, function(r)
		r:u16(0):u16(0):u16(b.port)
		r:labels({ mark = b.key .. "_host" }, b.host):ptr("local")
	end)
	m:record(at(b.key), M.T_TXT, class, TTL, txt(unpack(b.txt)))
	if b.model then
		m:record(function(r) r:labels(b.label, "_device-info"):ptr("tcp") end, M.T_TXT, class, TTL,
			txt("model=" .. b.model))
	end
	for _, data in ipairs(b.aaaa or {}) do
		m:record(at(b.key .. "_host"), M.T_AAAA, class, TTL, data)
	end
	for _, data in ipairs(b.a or {}) do
		m:record(at(b.key .. "_host"), M.T_A, class, TTL, data)
	end
end

local function count(b)
	return 2 + (b.model and 1 or 0) + #(b.aaaa or {}) + #(b.a or {})
end

-- The PTR answer: _companion-link._tcp.local -> <label>._companion-link...,
-- the instance marked b.key.
local function ptr_record(m, b)
	m:record(at("svc"), M.T_PTR, IN, TTL, function(r)
		r:labels({ mark = b.key }, b.label):ptr("svc")
	end)
end

local function one_box(b)
	local m = M.message():header(0x4331, 0x8400, 1, 1, 0, count(b))
	question(m)
	ptr_record(m, b)
	box_records(m, b)
	return m:bytes()
end

M.BOX_A = {
	key = "a", label = "Room A", host = "Room-A", port = M.PORT_A, model = "AppleTV14,1",
	txt = {
		"rpMac=0",
		"rpHN=0a1b2c3d",
		"rpFl=0x36782",
		"rpHA=4e5f6a7b",
		"rpMd=AppleTV14,1",
		"rpVr=715.2",
		"rpAD=8c9daebf",
		"rpHI=c0d1e2f3",
		"rpBA=00:00:5E:00:53:B1",
		"rpMRtID=" .. M.ID_A,
	},
	aaaa = { ip6("fe80 0000 0000 0000 0000 0000 0000 00a1"), ip6("2001 0db8 0000 0000 0000 0000 0000 00a1") },
	a = { ip4(10, 0, 2, 180) },
}

-- The second box: pairing disabled (rpFl 0x627B6, pyatv's "only devices in
-- same home"), a link-local A before its real one, TXT keys in upper case.
M.BOX_B = {
	key = "b", label = "Room B", host = "Room-B", port = M.PORT_B, model = "AppleTV11,1",
	txt = {
		"RPFL=0x627B6",
		"rpMd=AppleTV11,1",
		"rpVr=715.2",
		"rpBA=00:00:5E:00:53:B2",
		"RPMRTID=" .. M.ID_B,
	},
	aaaa = { ip6("fe80 0000 0000 0000 0000 0000 0000 00a2") },
	a = { ip4(169, 254, 10, 20), ip4(10, 0, 2, 181) },
}

-- The box behind a sleep proxy: port 0, the box's own A record, the
-- cache-flush bit on every record after the PTR (RFC 6762 §10.2).
M.PROXY_A = {
	key = "p", label = "Room A", host = "Room-A", port = 0, class = FLUSH,
	txt = { "rpFl=0x36782", "rpMd=AppleTV14,1", "rpMRtID=" .. M.ID_A },
	a = { ip4(10, 0, 2, 180) },
}

-- A Mac answers too, without rpMRtID or rpMd; its model is in _device-info.
M.MAC = {
	key = "m", label = "Office", host = "Office", port = M.PORT_MAC, model = "Mac14,3",
	txt = { "rpMac=0", "rpFl=0x20000", "rpVr=715.2" },
	a = { ip4(192, 0, 2, 30) },
}

M.box_a = one_box(M.BOX_A)
M.box_b = one_box(M.BOX_B)
M.proxy_a = one_box(M.PROXY_A)
M.mac = one_box(M.MAC)

-- Both boxes in one message: two PTRs and an AirPlay PTR (another service,
-- ignored) in the answers, box B's records in the answers too, box A's in
-- the additional section.
M.both = (function()
	local an = 3 + count(M.BOX_B)
	local m = M.message():header(0x4331, 0x8400, 1, an, 0, count(M.BOX_A))
	question(m)
	ptr_record(m, M.BOX_A)
	ptr_record(m, M.BOX_B)
	m:record(function(r) r:labels({ mark = "air" }, "_airplay"):ptr("tcp") end, M.T_PTR, IN, TTL, function(r)
		r:labels("Room A"):ptr("air")
	end)
	box_records(m, M.BOX_B)
	box_records(m, M.BOX_A)
	return m:bytes()
end)()

-- #68: box A's AirPlay record as a legacy answer to _airplay._tcp.local: its
-- psi is box A's rpMRtID (the house's boxes, docs/cast-end-design.md §2),
-- `flags` as given (0x18644 idle, 0x38644 during a session), `port` 7000 or
-- 0 (a sleep proxy).
function M.airplay_a(flags, port)
	local b = {
		key = "ap", label = "Room A", host = "Room-A", port = port or 7000,
		txt = { "acl=0", "deviceid=00:00:5E:00:53:B1", "features=0x4A7FDFD5,0x3C177FDE", "flags=" .. flags,
			"model=AppleTV14,1", "psi=" .. M.ID_A, "vv=1" },
		a = { ip4(10, 0, 2, 180) },
	}
	local m = M.message():header(0x4331, 0x8400, 1, 1, 0, count(b))
	m:labels({ mark = "svc" }, "_airplay", { mark = "tcp" }, "_tcp", { mark = "local" }, "local"):root()
	m:u16(M.T_PTR):u16(0x8001)
	ptr_record(m, b)
	box_records(m, b)
	return m:bytes()
end

-- Someone else's question (QR clear), as the binding could hear it.
M.query = (function()
	local m = M.message():header(0, 0, 1, 0, 0, 0)
	question(m)
	return m:bytes()
end)()

return M
