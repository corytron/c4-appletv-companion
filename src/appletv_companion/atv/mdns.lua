-- atv/mdns.lua: the mDNS question that finds Apple TVs and the parser of the
-- answers (docs/v1-design.md §3.4; docs/research/companion-protocol.md §1).
-- Pure Lua 5.1, no C4 call: atv/transport.lua sends the question and hands
-- every datagram it receives to parse.
--
--   mdns.query(service, id)   the question, a string (NUL bytes included)
--   mdns.parse(bytes, service) list, msg | nil, err (never raises); service
--                             defaults to mdns.SERVICE (Companion)
--   mdns.airplay_session(entry)  an AirPlay entry's flags show a receiver
--                             session (#68, docs/cast-end-design.md §2)
--   mdns.find(list, identity) the entry of the paired box, or nil
--   mdns.lan_address(ip)      true for an address a box on the LAN may have
--   mdns.pairing_disabled(entry), mdns.pin_supported(entry)   from rpFl
--
-- An entry (one Companion service instance of one message):
--   name         the instance label as announced ("Room A"), raw bytes
--   instance     the full instance name, labels joined by "." with "." and
--                "\" inside a label escaped (RFC 6763 §4.3)
--   host         the SRV target ("Room-A.local"), nil without an SRV record
--   port         the SRV port; 0 without an SRV record (pyatv's placeholder
--                for a PTR alone, core/mdns.py:ServiceParser.parse)
--   address      the first A record of host that is not link-local
--                (169.254/16), as pyatv picks it (ServiceParser.parse); nil
--                when there is none
--   addresses    every A record of host, in message order
--   txt          the Companion TXT record: keys stored in lower case, looked
--                up in any case (txt.rpMRtID == txt.rpmrtid; RFC 6763 §6.4,
--                pyatv's CaseInsensitiveDict in core/mdns.py
--                _decode_properties); a key written without "=" is true
--   id           txt.rpMRtID, the box's identity (pyatv helpers.py
--                get_unique_id), else txt.psi (an AirPlay record: the same
--                value on the house's boxes, docs/cast-end-design.md §2), or nil
--   model        txt.rpMd, else the "model" of the instance's
--                _device-info._tcp TXT record, or nil
--   flags        txt.rpFl as a number ("0x36782" is hex, as pyatv reads it:
--                protocols/companion/__init__.py, int(rpfl, 16)), else an
--                AirPlay record's txt.flags read the same way, or nil
--   sleep_proxy  true when port is 0. pyatv calls a reply whose services all
--                have port 0 "deep sleep" (MulticastMdnsScanner
--                .datagram_received); the house's box answered asleep with
--                real ports (docs/research/hardware-2026-12-04.md, T2), so
--                false does not mean awake.
-- msg (second result on success): { id, flags, truncated, qd, an, ns, ar,
-- records (the count kept), ignored (records of another type or class),
-- aaaa }.
--
-- The format is DNS's (RFC 1035 §4.1; names compressed by pointers, §4.1.4)
-- as mDNS uses it (RFC 6762 §18); service instances are DNS-SD's (RFC 6763:
-- PTR service -> instance, SRV instance -> host and port, TXT instance ->
-- key=value strings). Answers and additional records are read together, as
-- pyatv does (ServiceParser.add_message). What the house's network sent to
-- this question on 2026-12-04, learned from the VM (shapes only, nothing
-- kept): each responder one datagram, flags 0x8400, the id and the question
-- repeated, TTL 10, no cache-flush bit; one PTR in the answers; in the
-- additional records SRV, the Companion TXT (rpMac, rpHN, rpFl, rpHA, rpMd,
-- rpVr, rpAD, rpHI, rpBA, rpMRtID), a _device-info._tcp TXT (model), two or
-- three AAAA and one A; every name after the question compressed, some
-- through two pointers. A Mac answered too, without rpMRtID or rpMd: find
-- skips it. One box sent its answer twice.
--
-- parse never raises: a malformed, truncated or hostile packet gives nil and
-- a reason. Bounds: MAX_PACKET bytes (RFC 6762 §17), MAX_RECORDS records,
-- MAX_QUESTIONS questions, names of at most MAX_NAME bytes, pointers only
-- backwards (RFC 1035 §4.1.4: "a prior occurance") and at most MAX_JUMPS of
-- them per name. A query (QR clear), or a message with a non-zero opcode or
-- rcode, is refused (RFC 6762 §18.3, §18.11: silently ignored). AAAA, NSEC
-- and other types are counted and skipped: the driver talks IPv4.
--
-- Ported in spirit from the owner's Hue project (corytron/c4-hue-driver,
-- src/common/mdns.lua: the bounds, the pointer rule and lan_address, which
-- its security review of 2026-11-13, N-3, #490 asked for); the code is this
-- module's own. pyatv (MIT, local/ref/pyatv) is cited, not copied.

local mdns = {}

mdns.GROUP = "224.0.0.251"
mdns.PORT = 5353
mdns.SERVICE = "_companion-link._tcp.local"
mdns.AIRPLAY_SERVICE = "_airplay._tcp.local"
mdns.QUERY_ID = 0x4331     -- any non-zero id; a legacy answer repeats it (RFC 6762 §6.7)
mdns.MAX_PACKET = 9000
mdns.MAX_QUESTIONS = 16
mdns.MAX_RECORDS = 64
mdns.MAX_JUMPS = 16
mdns.MAX_NAME = 255

-- rpFl bits (pyatv protocols/companion/__init__.py): pairing disabled ("only
-- people in this home", docs/research/hardware-2026-12-04.md) and PIN
-- pairing supported.
mdns.FLAG_PAIRING_DISABLED = 0x04
mdns.FLAG_PIN_SUPPORTED = 0x4000
-- AirPlay TXT flags: set while an AirPlay session (a cast, an extended or
-- mirrored desktop) runs on the box; inferred from captures (#68).
mdns.FLAG_AIRPLAY_SESSION = 0x20000

local TYPE_A, TYPE_PTR, TYPE_TXT, TYPE_AAAA, TYPE_SRV = 1, 12, 16, 28, 33
local CLASS_IN = 1
local QU = 0x8000          -- the unicast-response bit of a question's class (RFC 6762 §5.4)
local DEVICE_INFO = "_device-info._tcp.local"

local function fail(text)
	error({ mdns = text }, 0)
end

local function u16(s, i)
	local a, b = s:byte(i, i + 1)
	if not b then
		fail("the packet ends early")
	end
	return a * 256 + b
end

local function u32(s, i)
	return u16(s, i) * 65536 + u16(s, i + 2)
end

local function escape(label)
	return (label:gsub("[%.\\]", "\\%0"))
end

local function join(labels)
	local out = {}
	for i, label in ipairs(labels) do
		out[i] = escape(label)
	end
	return table.concat(out, ".")
end

-- The name at byte i (1-based): its labels (raw) and the index just after
-- where it is written (after its first pointer, if any).
local function read_name(s, i)
	local labels, jumps, resume, length = {}, 0, nil, 0
	local pos = i
	while true do
		local len = s:byte(pos)
		if not len then
			fail("a name runs past the packet")
		end
		if len == 0 then
			pos = pos + 1
			break
		elseif len >= 192 then
			local low = s:byte(pos + 1)
			if not low then
				fail("a pointer runs past the packet")
			end
			local target = (len - 192) * 256 + low + 1
			if target >= pos then
				fail("a pointer that does not point back")
			end
			jumps = jumps + 1
			if jumps > mdns.MAX_JUMPS then
				fail("too many pointers in one name")
			end
			resume = resume or pos + 2
			pos = target
		elseif len >= 64 then
			fail("a label length of " .. len)
		else
			if pos + len > #s then
				fail("a label runs past the packet")
			end
			length = length + len + 1
			if length > mdns.MAX_NAME then
				fail("a name longer than " .. mdns.MAX_NAME .. " bytes")
			end
			labels[#labels + 1] = s:sub(pos + 1, pos + len)
			pos = pos + 1 + len
		end
	end
	return labels, resume or pos
end

-- TXT strings (RFC 6763 §6): <length><bytes> to the end of the record. Keys
-- lower case; the first of a repeated key counts (§6.4); a key alone is true;
-- a string that starts with "=", or whose key is not printable US-ASCII, is
-- skipped (§6.4); a string that runs past the record ends the record.
local function read_txt(s, at, stop)
	local kv, j = {}, at
	while j < stop do
		local len = s:byte(j)
		if j + len >= stop then
			break
		end
		local item = s:sub(j + 1, j + len)
		local eq = item:find("=", 1, true)
		local key = (eq and item:sub(1, eq - 1) or item):lower()
		if key ~= "" and not key:find("[^\32-\126]") and kv[key] == nil then
			if eq then
				kv[key] = item:sub(eq + 1)
			else
				kv[key] = true
			end
		end
		j = j + 1 + len
	end
	return kv
end

-- One record's data into rec (PTR, SRV, TXT, A) and the kept list, or
-- counted in msg. `at` is its first byte, `stop` the first after it.
local function read_record(s, msg, rec, at, stop)
	local rtype = rec.rtype
	if rec.class ~= CLASS_IN then
		msg.ignored = msg.ignored + 1
		return
	end
	if rtype == TYPE_PTR then
		local target, after = read_name(s, at)
		if after > stop then
			fail("a PTR name runs past its record")
		end
		rec.target = target
	elseif rtype == TYPE_SRV then
		if stop - at < 7 then
			fail("an SRV record too short")
		end
		rec.priority, rec.weight, rec.port = u16(s, at), u16(s, at + 2), u16(s, at + 4)
		local target, after = read_name(s, at + 6)
		if after > stop then
			fail("an SRV target runs past its record")
		end
		rec.target = target
	elseif rtype == TYPE_TXT then
		rec.txt = read_txt(s, at, stop)
	elseif rtype == TYPE_A and stop - at == 4 then
		rec.ip = string.format("%d.%d.%d.%d", s:byte(at, at + 3))
	elseif rtype == TYPE_AAAA then
		msg.aaaa = msg.aaaa + 1
		return
	else
		msg.ignored = msg.ignored + 1
		return
	end
	msg.kept[#msg.kept + 1] = rec
end

local function read_message(s)
	if type(s) ~= "string" then
		fail("not a string")
	end
	if #s < 12 then
		fail("shorter than a DNS header")
	end
	if #s > mdns.MAX_PACKET then
		fail("longer than " .. mdns.MAX_PACKET .. " bytes")
	end
	local flags = u16(s, 3)
	local msg = {
		id = u16(s, 1), flags = flags,
		truncated = math.floor(flags / 512) % 2 == 1,
		qd = u16(s, 5), an = u16(s, 7), ns = u16(s, 9), ar = u16(s, 11),
		kept = {}, aaaa = 0, ignored = 0,
	}
	if flags < 32768 then
		fail("a query, not an answer")
	end
	local opcode, rcode = math.floor(flags / 2048) % 16, flags % 16
	if opcode ~= 0 or rcode ~= 0 then
		fail(string.format("opcode %d, rcode %d", opcode, rcode))
	end
	if msg.qd > mdns.MAX_QUESTIONS or msg.an + msg.ns + msg.ar > mdns.MAX_RECORDS then
		fail("implausible record counts")
	end
	local i = 13
	for _ = 1, msg.qd do
		local _, after = read_name(s, i)
		u16(s, after + 2)   -- its type and class must be there
		i = after + 4
	end
	for _ = 1, msg.an + msg.ns + msg.ar do
		local name, after = read_name(s, i)
		local rtype, class = u16(s, after), u16(s, after + 2)
		local ttl, rlen = u32(s, after + 4), u16(s, after + 8)
		local at = after + 10
		local stop = at + rlen
		if stop - 1 > #s then
			fail("a record runs past the packet")
		end
		-- The top bit of an answer's class is mDNS's cache-flush bit (RFC 6762 §10.2).
		local rec = { name = name, lname = join(name):lower(), rtype = rtype, class = class % 32768, ttl = ttl }
		read_record(s, msg, rec, at, stop)
		i = stop
	end
	return msg
end

local function lower_labels(labels, from)
	local out = {}
	for k = from or 1, #labels do
		out[#out + 1] = escape(labels[k]):lower()
	end
	return table.concat(out, ".")
end

-- TXT tables answer a key in any case: the keys are stored in lower case.
local txt_meta = {
	__index = function(t, key)
		if type(key) == "string" then
			return rawget(t, key:lower())
		end
		return nil
	end,
}

-- "0x36782" (or "36782") as hex, as pyatv reads it; nil when it is not one.
local function hex_number(value)
	if type(value) ~= "string" then
		return nil
	end
	local digits = value:match("^%s*0[xX](%x+)%s*$") or value:match("^%s*(%x+)%s*$")
	if not digits or #digits > 12 then
		return nil
	end
	return tonumber(digits, 16)
end

local function link_local(ip)
	return type(ip) == "string" and ip:match("^169%.254%.") ~= nil
end

-- The Companion instances of one message, linked PTR -> SRV/TXT -> A.
local function instances(msg, service)
	local by_name, order, hosts, device_models = {}, {}, {}, {}
	local function instance(labels)
		local key = lower_labels(labels)
		local inst = by_name[key]
		if not inst then
			inst = { name = labels[1], instance = join(labels), port = 0, addresses = {} }
			by_name[key] = inst
			order[#order + 1] = key
		end
		return inst
	end
	-- An instance of `svc`: one label, then exactly the service's labels.
	local function of(labels, svc)
		return #labels >= 2 and lower_labels(labels, 2) == svc
	end
	for _, rec in ipairs(msg.kept) do
		if rec.rtype == TYPE_PTR then
			if rec.lname == service and of(rec.target, service) then
				instance(rec.target)
			end
		elseif rec.rtype == TYPE_SRV then
			if of(rec.name, service) then
				local inst = instance(rec.name)
				if inst.host == nil then
					inst.host, inst.port = join(rec.target), rec.port
				end
			end
		elseif rec.rtype == TYPE_TXT then
			if of(rec.name, service) then
				local inst = instance(rec.name)
				inst.txt = inst.txt or rec.txt
			elseif of(rec.name, DEVICE_INFO) then
				local key = escape(rec.name[1]):lower()
				if device_models[key] == nil and type(rec.txt.model) == "string" then
					device_models[key] = rec.txt.model
				end
			end
		elseif rec.rtype == TYPE_A then
			local list = hosts[rec.lname]
			if not list then
				list = {}
				hosts[rec.lname] = list
			end
			local seen = false
			for _, ip in ipairs(list) do
				seen = seen or ip == rec.ip
			end
			if not seen then
				list[#list + 1] = rec.ip
			end
		end
	end
	local out = {}
	for _, key in ipairs(order) do
		local inst = by_name[key]
		local txt = setmetatable(inst.txt or {}, txt_meta)
		inst.txt = txt
		for _, ip in ipairs(inst.host and hosts[inst.host:lower()] or {}) do
			inst.addresses[#inst.addresses + 1] = ip
			if inst.address == nil and not link_local(ip) then
				inst.address = ip
			end
		end
		local id = type(txt.rpmrtid) == "string" and txt.rpmrtid ~= "" and txt.rpmrtid
			or type(txt.psi) == "string" and txt.psi ~= "" and txt.psi or nil
		inst.id = id
		local model = type(txt.rpmd) == "string" and txt.rpmd ~= "" and txt.rpmd or nil
		inst.model = model or device_models[escape(inst.name):lower()]
		inst.flags = hex_number(txt.rpfl) or hex_number(txt.flags)
		inst.sleep_proxy = inst.port == 0
		out[#out + 1] = inst
	end
	return out
end

-- The question for `service` (default mdns.SERVICE): one PTR question, class
-- IN with the QU bit set as pyatv sends it (research §1.2,
-- core/mdns.py:create_service_queries), flags 0, `id` (default QUERY_ID;
-- taken modulo 65536) repeated by every legacy answer. Sent from a port
-- other than 5353 it is a legacy query: every responder answers by unicast
-- to that port (RFC 6762 §6.7), QU bit or not (seen on the house's network
-- from the VM, 2026-12-04, with and without it).
function mdns.query(service, id)
	service = type(service) == "string" and service ~= "" and service or mdns.SERVICE
	local n = math.floor(tonumber(id) or mdns.QUERY_ID) % 65536
	local parts = { string.char(math.floor(n / 256), n % 256, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0) }
	for label in service:gmatch("[^%.]+") do
		parts[#parts + 1] = string.char(#label) .. label
	end
	parts[#parts + 1] = string.char(0, 0, TYPE_PTR, math.floor((QU + CLASS_IN) / 256), CLASS_IN)
	return table.concat(parts)
end

-- The Companion instances of one datagram and the message; nil and why for
-- anything that is not a parseable mDNS answer. Never raises.
function mdns.parse(bytes, service)
	service = type(service) == "string" and service ~= "" and service:lower() or mdns.SERVICE
	local ok, msg = pcall(read_message, bytes)
	if not ok then
		if type(msg) == "table" and msg.mdns then
			return nil, msg.mdns
		end
		return nil, "not parsed: " .. tostring(msg)
	end
	local linked, list = pcall(instances, msg, service)
	if not linked then
		return nil, "not linked: " .. tostring(list)
	end
	local info = { id = msg.id, flags = msg.flags, truncated = msg.truncated, qd = msg.qd, an = msg.an,
		ns = msg.ns, ar = msg.ar, records = #msg.kept, ignored = msg.ignored, aaaa = msg.aaaa }
	return list, info
end

-- An IPv4 address a box on the controller's LAN may have: a private network
-- (RFC 1918: 10/8, 172.16/12, 192.168/16) or a documentation network (RFC
-- 5737: 192.0.2/24, 198.51.100/24, 203.0.113/24, the placeholders), never
-- link-local (pyatv skips it) and never the internet: an answer must not
-- send the controller's connection outside the LAN (the Hue project's
-- security review, N-3, #490).
function mdns.lan_address(ip)
	if type(ip) ~= "string" then
		return false
	end
	local a, b, c, d = ip:match("^(%d+)%.(%d+)%.(%d+)%.(%d+)$")
	a, b, c, d = tonumber(a), tonumber(b), tonumber(c), tonumber(d)
	if not a or a > 255 or b > 255 or c > 255 or d > 255 then
		return false
	end
	return a == 10
		or (a == 172 and b >= 16 and b <= 31)
		or (a == 192 and b == 168)
		or (a == 192 and b == 0 and c == 2)
		or (a == 198 and b == 51 and c == 100)
		or (a == 203 and b == 0 and c == 113)
end

-- The entry of the box whose rpMRtID is `identity` (compared in any case),
-- the first in list order with a real port (a port-0 answer is a sleep
-- proxy's) and a LAN address; nil when there is none. An answer is never
-- proof: pair-verify proves the box (docs/edge-cases-appletv.md N8).
function mdns.find(list, identity)
	if type(list) ~= "table" or type(identity) ~= "string" or identity == "" then
		return nil
	end
	local want = identity:lower()
	for _, entry in ipairs(list) do
		if type(entry) == "table" and type(entry.id) == "string" and entry.id:lower() == want
			and (tonumber(entry.port) or 0) > 0 and mdns.lan_address(entry.address) then
			return entry
		end
	end
	return nil
end

local function bit_set(value, mask)
	return type(value) == "number" and math.floor(value / mask) % 2 == 1
end

-- rpFl & 0x04: the box allows only people in its home (Allow Access), so it
-- cannot be paired (docs/research/hardware-2026-12-04.md).
function mdns.pairing_disabled(entry)
	return type(entry) == "table" and bit_set(entry.flags, mdns.FLAG_PAIRING_DISABLED)
end

-- rpFl & 0x4000: PIN pairing is offered.
function mdns.pin_supported(entry)
	return type(entry) == "table" and bit_set(entry.flags, mdns.FLAG_PIN_SUPPORTED)
end

-- An AirPlay entry whose flags show a receiver session (#68).
function mdns.airplay_session(entry)
	return type(entry) == "table" and bit_set(entry.flags, mdns.FLAG_AIRPLAY_SESSION)
end

return mdns
