-- atv/mdns.lua: the Companion question, the parser of the answers and the
-- search by identity (docs/v1-design.md §3.4; docs/research/
-- companion-protocol.md §1). The answers are the invented fixtures of
-- tests/fixtures/mdns_replies.lua, shaped as the house's network answered.

local mdns = require("atv.mdns")
local fx = require("fixtures.mdns_replies")

local function hex(s)
	return (s:gsub("%s+", ""):gsub("%x%x", function(x) return string.char(tonumber(x, 16)) end))
end

local function only(bytes)
	local list, msg = mdns.parse(bytes)
	assert.is_table(list, msg)
	assert.equal(1, #list)
	return list[1], msg
end

describe("atv.mdns", function()
	describe("query", function()
		it("is the 44-byte legacy PTR question of research §1.2 with the QU bit set", function()
			-- research §1.2's minimal query, its class 0x0001 made 0x8001 as pyatv sends it
			local want = hex("4331 0000 0001 0000 0000 0000"
				.. "0f5f636f6d70616e696f6e2d6c696e6b 045f746370 056c6f63616c 00 000c 8001")
			assert.equal(44, #want)
			assert.equal(want, mdns.query())
			assert.equal(want, mdns.query(mdns.SERVICE, 0x4331))
		end)

		it("carries the id it is given, in 16 bits", function()
			assert.equal(hex("beef"), mdns.query(nil, 0xBEEF):sub(1, 2))
			assert.equal(hex("0001"), mdns.query(nil, 0x10001):sub(1, 2))
		end)

		it("asks for another service when told", function()
			local q = mdns.query("_airplay._tcp.local", 7)
			assert.equal(hex("0007 0000 0001 0000 0000 0000 085f616972706c6179 045f746370 056c6f63616c 00 000c 8001"), q)
		end)

		it("is a question, which parse refuses as an answer", function()
			assert.same({ nil, "a query, not an answer" }, { mdns.parse(mdns.query()) })
		end)
	end)

	describe("parse", function()
		it("reads one box: name, host, port, address, TXT, identity, model and flags (the house's shape)", function()
			local e, msg = only(fx.box_a)
			assert.equal("Room A", e.name)
			assert.equal("Room A._companion-link._tcp.local", e.instance)
			assert.equal("Room-A.local", e.host)
			assert.equal(fx.PORT_A, e.port)
			assert.equal("10.0.2.180", e.address)
			assert.same({ "10.0.2.180" }, e.addresses)
			assert.equal(fx.ID_A, e.id)
			assert.equal("AppleTV14,1", e.model)
			assert.equal(0x36782, e.flags)
			assert.is_false(e.sleep_proxy)
			assert.equal("715.2", e.txt.rpvr)
			assert.equal("0x36782", e.txt.rpFl)
			assert.equal(0x4331, msg.id)
			assert.equal(0x8400, msg.flags)
			assert.same({ 1, 1, 0, 6 }, { msg.qd, msg.an, msg.ns, msg.ar })
			assert.equal(2, msg.aaaa)
			assert.equal(5, msg.records)
		end)

		it("looks TXT keys up in any case and stores them in lower case", function()
			local e = only(fx.box_b)   -- announced as RPMRTID and RPFL
			assert.equal(fx.ID_B, e.txt.rpMRtID)
			assert.equal(fx.ID_B, e.txt.rpmrtid)
			assert.equal(fx.ID_B, e.txt.RPMRTID)
			assert.equal("AppleTV11,1", e.txt.rpMd)
			local keys = {}
			for k in pairs(e.txt) do keys[#keys + 1] = k end
			table.sort(keys)
			assert.same({ "rpba", "rpfl", "rpmd", "rpmrtid", "rpvr" }, keys)
			assert.equal(fx.ID_B, e.id)
		end)

		it("skips a link-local address for `address` but lists it (pyatv's choice)", function()
			local e = only(fx.box_b)
			assert.same({ "169.254.10.20", "10.0.2.181" }, e.addresses)
			assert.equal("10.0.2.181", e.address)
		end)

		it("reads a sleep proxy's answer: port 0, the box's address, the cache-flush bit cleared", function()
			local e = only(fx.proxy_a)
			assert.equal(0, e.port)
			assert.is_true(e.sleep_proxy)
			assert.equal("10.0.2.180", e.address)
			assert.equal(fx.ID_A, e.id)
		end)

		it("reads a responder without rpMRtID (a Mac): no id, the model of its _device-info record", function()
			local e = only(fx.mac)
			assert.is_nil(e.id)
			assert.equal("Mac14,3", e.model)
			assert.equal("192.0.2.30", e.address)
		end)

		it("links two boxes whose records are split between answers and additional records", function()
			local list, msg = mdns.parse(fx.both)
			assert.is_table(list, msg)
			assert.equal(2, #list)
			assert.equal("Room A", list[1].name)
			assert.equal(fx.ID_A, list[1].id)
			assert.equal(fx.PORT_A, list[1].port)
			assert.equal("10.0.2.180", list[1].address)
			assert.equal("Room B", list[2].name)
			assert.equal(fx.ID_B, list[2].id)
			assert.equal(fx.PORT_B, list[2].port)
			assert.equal("10.0.2.181", list[2].address)
			assert.equal("AppleTV11,1", list[2].model)
		end)

		it("ignores a PTR of another service (the AirPlay one in the same message)", function()
			local list = mdns.parse(fx.both)
			for _, e in ipairs(list) do
				assert.equal("_companion-link._tcp.local", e.instance:sub(#e.name + 2))
			end
		end)

		it("#68: reads an AirPlay record when asked for that service: identity from psi, flags from flags", function()
			local list = mdns.parse(fx.airplay_a("0x38644"), mdns.AIRPLAY_SERVICE)
			assert.equal(1, #list)
			local e = list[1]
			assert.equal("Room A._airplay._tcp.local", e.instance)
			assert.equal(fx.ID_A, e.id)
			assert.equal(0x38644, e.flags)
			assert.equal(7000, e.port)
			assert.is_true(mdns.airplay_session(e))
			assert.equal(e, mdns.find(list, fx.ID_A:lower()))
			local idle = mdns.parse(fx.airplay_a("0x18644"), mdns.AIRPLAY_SERVICE)[1]
			assert.is_false(mdns.airplay_session(idle))
			assert.is_false(mdns.airplay_session(nil))
		end)

		it("#68: a sleep proxy's AirPlay answer (port 0) is not the box's", function()
			local list = mdns.parse(fx.airplay_a("0x38644", 0), mdns.AIRPLAY_SERVICE)
			assert.is_nil(mdns.find(list, fx.ID_A))
		end)

		it("#68: an AirPlay answer read as Companion, and the reverse, gives no entry", function()
			assert.same({}, (mdns.parse(fx.airplay_a("0x38644"))))
			assert.same({}, (mdns.parse(fx.box_a, mdns.AIRPLAY_SERVICE)))
		end)

		it("refuses a query, an opcode or rcode, and what is not a DNS message", function()
			assert.same({ nil, "a query, not an answer" }, { mdns.parse(fx.query) })
			local opcode = fx.box_a:sub(1, 2) .. string.char(0x84 + 0x08, 0x00) .. fx.box_a:sub(5)
			assert.is_nil((mdns.parse(opcode)))
			local rcode = fx.box_a:sub(1, 2) .. string.char(0x84, 0x03) .. fx.box_a:sub(5)
			assert.is_nil((mdns.parse(rcode)))
			assert.same({ nil, "not a string" }, { mdns.parse(nil) })
			assert.same({ nil, "shorter than a DNS header" }, { mdns.parse("\132\0") })
			assert.same({ nil, "longer than 9000 bytes" }, { mdns.parse(fx.box_a .. string.rep("\0", 9000)) })
		end)

		it("never raises on any truncation of an answer", function()
			for _, bytes in ipairs({ fx.box_a, fx.box_b, fx.both, fx.proxy_a }) do
				for n = 0, #bytes - 1 do
					local ok, list, err = pcall(mdns.parse, bytes:sub(1, n))
					assert.is_true(ok)
					if list == nil then
						assert.is_string(err)
					end
				end
			end
		end)

		it("never raises on corrupted bytes (a fixed seed, every byte of the message flipped in turn)", function()
			math.randomseed(20261204)
			for _, bytes in ipairs({ fx.box_a, fx.both }) do
				for i = 1, #bytes do
					local b = (bytes:byte(i) + math.random(1, 255)) % 256
					local bad = bytes:sub(1, i - 1) .. string.char(b) .. bytes:sub(i + 1)
					local ok, list, err = pcall(mdns.parse, bad)
					assert.is_true(ok)
					assert.is_true(type(list) == "table" or type(err) == "string")
				end
			end
		end)

		describe("names", function()
			-- A header, then the given bytes as the answer section.
			local function answer(an, body)
				return hex("4331 8400 0000") .. string.char(0, an) .. hex("0000 0000") .. body
			end

			it("follows a pointer only backwards: a pointer to itself or ahead is refused", function()
				-- an A record whose name is a pointer to its own offset (12)
				local self_ptr = answer(1, hex("c00c 0001 0001 0000000a 0004 0a0002b4"))
				assert.same({ nil, "a pointer that does not point back" }, { mdns.parse(self_ptr) })
				local ahead = answer(1, hex("c020 0001 0001 0000000a 0004 0a0002b4"))
				assert.same({ nil, "a pointer that does not point back" }, { mdns.parse(ahead) })
			end)

			it("counts the pointers of each name and refuses more than MAX_JUMPS", function()
				-- names that point at names that point back: name k resolves in k jumps
				local names = hex("0161 00 0010 0001 0000000a 0000")
				local at = 12
				local records = 1
				local function grow()
					local here = 12 + #names
					-- a pointer to the previous record's name, which is itself a pointer
					names = names .. string.char(0xC0, at) .. hex("0010 0001 0000000a 0000")
					records = records + 1
					at = here
				end
				for _ = 1, mdns.MAX_JUMPS do grow() end
				assert.is_table((mdns.parse(answer(records, names))))
				grow()
				assert.same({ nil, "too many pointers in one name" }, { mdns.parse(answer(records, names)) })
			end)

			it("refuses the reserved label types 0x40 and 0x80 and a name over 255 bytes", function()
				assert.same({ nil, "a label length of 64" },
					{ mdns.parse(answer(1, hex("40") .. string.rep("a", 64) .. hex("00 0001 0001 0000000a 0000"))) })
				assert.same({ nil, "a label length of 128" },
					{ mdns.parse(answer(1, hex("80 00 0001 0001 0000000a 0000"))) })
				local long = string.rep(string.char(63) .. string.rep("a", 63), 4) .. hex("00")
				assert.same({ nil, "a name longer than 255 bytes" },
					{ mdns.parse(answer(1, long .. hex("0001 0001 0000000a 0000"))) })
			end)

			it("keeps a dot inside an instance label: name raw, instance escaped (RFC 6763 §4.3)", function()
				local m = fx.message():header(0x4331, 0x8400, 0, 2, 0, 0)
				m:record(function(r)
					r:labels({ mark = "svc" }, "_companion-link", "_tcp", { mark = "local" }, "local"):root()
				end, fx.T_PTR, 1, 10, function(r) r:labels({ mark = "inst" }, "Room A.2"):ptr("svc") end)
				m:record(function(r) r:ptr("inst") end, fx.T_SRV, 1, 10, function(r)
					r:u16(0):u16(0):u16(49153):labels("Room-A"):ptr("local")
				end)
				local e = only(m:bytes())
				assert.equal("Room A.2", e.name)
				assert.equal("Room A\\.2._companion-link._tcp.local", e.instance)
				assert.equal(49153, e.port)
				assert.is_nil(e.address)
			end)
		end)

		describe("records", function()
			-- One message: the PTR, then the given records for the instance "Room A".
			local function build(add)
				local m = fx.message()
				local n = { an = 1 }
				m:header(0x4331, 0x8400, 0, 0, 0, 0)
				m:record(function(r)
					r:labels({ mark = "svc" }, "_companion-link", { mark = "tcp" }, "_tcp", { mark = "local" }, "local")
						:root()
				end, fx.T_PTR, 1, 10, function(r) r:labels({ mark = "inst" }, "Room A"):ptr("svc") end)
				add(m, n)
				local bytes = m:bytes()
				return bytes:sub(1, 6) .. string.char(0, n.an) .. bytes:sub(9)
			end
			local function srv(m, n, port, class)
				m:record(function(r) r:ptr("inst") end, fx.T_SRV, class or 1, 10, function(r)
					r:u16(0):u16(0):u16(port):labels({ mark = "host" }, "Room-A"):ptr("local")
				end)
				n.an = n.an + 1
			end
			local function txt(m, n, ...)
				local strings = { ... }
				m:record(function(r) r:ptr("inst") end, fx.T_TXT, 1, 10, function(r)
					for _, s in ipairs(strings) do r:raw(string.char(#s) .. s) end
				end)
				n.an = n.an + 1
			end
			local function a(m, n, ip, class)
				m:record(function(r) r:ptr("host") end, fx.T_A, class or 1, 10, function(r) r:raw(ip) end)
				n.an = n.an + 1
			end

			it("gives a PTR alone port 0 and no host (pyatv's placeholder)", function()
				local e = only(build(function() end))
				assert.equal(0, e.port)
				assert.is_nil(e.host)
				assert.is_true(e.sleep_proxy)
				assert.same({}, e.addresses)
			end)

			it("takes the first SRV and the first TXT of an instance", function()
				local e = only(build(function(m, n)
					srv(m, n, 49153)
					srv(m, n, 49999)
					txt(m, n, "rpMRtID=" .. fx.ID_A)
					txt(m, n, "rpMRtID=" .. fx.ID_B)
					a(m, n, "\10\0\2\180")
				end))
				assert.equal(49153, e.port)
				assert.equal(fx.ID_A, e.id)
			end)

			it("reads TXT by RFC 6763 §6.4: first of a key wins, a key alone is true, =x and bad keys skipped", function()
				local e = only(build(function(m, n)
					srv(m, n, 49153)
					txt(m, n, "rpFl=0x4", "RPFL=0x8", "flag", "=orphan", "", "k\1y=1", "empty=", "rpMd=x=y")
				end))
				assert.equal("0x4", e.txt.rpfl)
				assert.is_true(e.txt.flag)
				assert.equal("", e.txt.empty)
				assert.equal("x=y", e.txt.rpmd)
				assert.is_nil(e.txt[""])
				assert.is_nil(e.txt["k\1y"])
				assert.equal(4, e.flags)
				assert.is_true(mdns.pairing_disabled(e))
			end)

			it("drops a TXT string that runs past its record, keeping the ones before it", function()
				local e = only(build(function(m, n)
					srv(m, n, 49153)
					m:record(function(r) r:ptr("inst") end, fx.T_TXT, 1, 10, function(r)
						r:raw("\7rpVr=71"):raw("\30short")
					end)
					n.an = n.an + 1
				end))
				assert.equal("71", e.txt.rpvr)
				assert.is_nil(e.txt.short)
			end)

			it("reads an empty TXT record (one zero byte) as no keys", function()
				local e = only(build(function(m, n)
					srv(m, n, 49153)
					txt(m, n, "")
				end))
				assert.same({}, e.txt)
				assert.is_nil(e.id)
				assert.is_nil(e.flags)
			end)

			it("skips records of another class and A records of the wrong size", function()
				local e, msg = only(build(function(m, n)
					srv(m, n, 49153)
					a(m, n, "\10\0\2\181", 3)              -- class CH
					m:record(function(r) r:ptr("host") end, fx.T_A, 1, 10, function(r) r:raw("\10\0\2") end)
					n.an = n.an + 1
					a(m, n, "\10\0\2\180", 0x8001)         -- cache-flush: still IN
				end))
				assert.same({ "10.0.2.180" }, e.addresses)
				assert.equal(2, msg.ignored)
			end)

			it("lists an address once however often it is announced", function()
				local e = only(build(function(m, n)
					srv(m, n, 49153)
					a(m, n, "\10\0\2\180")
					a(m, n, "\10\0\2\180")
				end))
				assert.same({ "10.0.2.180" }, e.addresses)
			end)

			it("refuses an SRV record too short and a record that runs past the packet", function()
				local short = build(function(m, n)
					m:record(function(r) r:ptr("inst") end, fx.T_SRV, 1, 10, function(r) r:u16(0):u16(0) end)
					n.an = n.an + 1
				end)
				assert.same({ nil, "an SRV record too short" }, { mdns.parse(short) })
				local past = build(function(m, n) srv(m, n, 49153) end)
				assert.is_nil((mdns.parse(past:sub(1, #past - 1))))
			end)

			it("refuses implausible record counts", function()
				local bytes = fx.box_a:sub(1, 6) .. string.char(0, 65) .. fx.box_a:sub(9)
				assert.same({ nil, "implausible record counts" }, { mdns.parse(bytes) })
			end)

			it("reads rpFl in hex with or without 0x, and nothing else", function()
				for value, want in pairs({ ["0x36782"] = 0x36782, ["36782"] = 0x36782, ["0X4"] = 4, ["zz"] = false,
					["0x"] = false, ["0x1234567890123"] = false }) do
					local e = only(build(function(m, n)
						srv(m, n, 49153)
						txt(m, n, "rpFl=" .. value)
					end))
					assert.equal(want or nil, e.flags, value)
				end
			end)
		end)
	end)

	describe("find", function()
		local function all(...)
			local out = {}
			for _, bytes in ipairs({ ... }) do
				for _, e in ipairs((mdns.parse(bytes))) do out[#out + 1] = e end
			end
			return out
		end

		it("finds the paired box by rpMRtID, in any case", function()
			local list = all(fx.mac, fx.box_b, fx.box_a)
			assert.equal("10.0.2.180", mdns.find(list, fx.ID_A).address)
			assert.equal("10.0.2.180", mdns.find(list, fx.ID_A:lower()).address)
			assert.equal("10.0.2.181", mdns.find(list, fx.ID_B:lower()).address)
		end)

		it("skips a sleep proxy's port-0 answer and takes the real one after it", function()
			local list = all(fx.proxy_a, fx.box_a)
			assert.equal(0, list[1].port)
			assert.equal(list[2], mdns.find(list, fx.ID_A))
			assert.is_nil(mdns.find(all(fx.proxy_a), fx.ID_A))
		end)

		it("finds nothing for another identity, a responder without one, or no identity", function()
			local list = all(fx.mac, fx.box_b)
			assert.is_nil(mdns.find(list, fx.ID_A))
			assert.is_nil(mdns.find(list, nil))
			assert.is_nil(mdns.find(list, ""))
			assert.is_nil(mdns.find(nil, fx.ID_A))
		end)

		it("skips an answer without a LAN address (none, link-local only, or the internet)", function()
			local e = { id = fx.ID_A, port = 49153 }
			assert.is_nil(mdns.find({ e }, fx.ID_A))
			e.address = "169.254.10.20"
			assert.is_nil(mdns.find({ e }, fx.ID_A))
			e.address = "8.8.8.8"
			assert.is_nil(mdns.find({ e }, fx.ID_A))
			e.address = "10.0.2.180"
			assert.equal(e, mdns.find({ e }, fx.ID_A))
		end)
	end)

	describe("lan_address", function()
		it("takes the private and documentation networks and nothing else", function()
			for _, ip in ipairs({ "10.0.2.180", "172.16.0.1", "172.31.255.254", "192.168.0.1", "192.0.2.30",
				"198.51.100.7", "203.0.113.7" }) do
				assert.is_true(mdns.lan_address(ip), ip)
			end
			for _, ip in ipairs({ "172.15.0.1", "172.32.0.1", "192.169.0.1", "8.8.8.8", "169.254.10.20",
				"224.0.0.251", "10.0.2.256", "10.0.2", "x", "" }) do
				assert.is_false(mdns.lan_address(ip), ip)
			end
			assert.is_false(mdns.lan_address(nil))
		end)
	end)

	describe("rpFl", function()
		it("says pairing is disabled (0x04) or PIN pairing offered (0x4000)", function()
			local a, b = only(fx.box_a), only(fx.box_b)
			assert.is_false(mdns.pairing_disabled(a))
			assert.is_true(mdns.pin_supported(a))
			assert.is_true(mdns.pairing_disabled(b))
			assert.is_false(mdns.pairing_disabled({}))
			assert.is_false(mdns.pin_supported(nil))
		end)
	end)
end)
