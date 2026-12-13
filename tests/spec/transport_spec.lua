-- atv/transport.lua: the TCP connection to the Apple TV and the one-shot
-- mDNS question (docs/v1-design.md §3.4), against helpers/fake_net.lua,
-- which plays the far end on the fake C4 runtime.

local fake = require("helpers.fake_c4")
local fake_net = require("helpers.fake_net")
local fx = require("fixtures.mdns_replies")

local BINDING

describe("atv.transport", function()
	local c4, net, transport, mdns

	before_each(function()
		c4 = fake.install_c4()
		net = fake_net.install(c4)
		package.loaded["atv.transport"] = nil
		package.loaded["atv.mdns"] = nil
		transport = require("atv.transport")
		mdns = require("atv.mdns")
		net:route(transport)
		BINDING = transport.MDNS_BINDING
	end)

	local function names(prefix)
		local out = {}
		for _, call in ipairs(c4.calls) do
			if call.name:sub(1, #prefix) == prefix then out[#out + 1] = call.name end
		end
		return out
	end

	local function every_byte()
		local t = {}
		for i = 0, 255 do t[#t + 1] = string.char(i) end
		return table.concat(t)
	end

	describe("tcp", function()
		local events, handlers

		before_each(function()
			events = {}
			handlers = {
				on_connect = function(t) events[#events + 1] = { "connect", t } end,
				on_bytes = function(bytes) events[#events + 1] = { "bytes", bytes } end,
				on_closed = function(reason, code, msg) events[#events + 1] = { "closed", reason, code, msg } end,
			}
		end)

		it("creates a client, sets keep-alive and no-delay, then connects to the address and port", function()
			local t = assert(transport.tcp("10.0.2.180", fx.PORT_A, handlers))
			local client = net:last_client()
			assert.equal("connecting", client.state)
			assert.equal("10.0.2.180", client.host)
			assert.equal(fx.PORT_A, client.port)
			assert.is_true(client.options.keepalive)
			assert.is_true(client.options.nodelay)
			assert.same({ "TCPClient:OnConnect", "TCPClient:OnRead", "TCPClient:OnDisconnect", "TCPClient:OnError",
				"TCPClient:Option", "TCPClient:Option", "TCPClient:Connect" }, names("TCPClient:"))
			assert.equal("connecting", t.state)
			assert.is_false(t:is_open())
			assert.same({}, events)
		end)

		it("leaves keep-alive or no-delay off when told", function()
			transport.tcp("10.0.2.180", fx.PORT_A, handlers, { keepalive = false, nodelay = false })
			assert.is_nil(net:last_client().options.keepalive)
			assert.is_nil(net:last_client().options.nodelay)
		end)

		it("reports the connection, then arms a read of at least one byte", function()
			local t = transport.tcp("10.0.2.180", fx.PORT_A, handlers)
			net:last_client():accept()
			assert.same({ { "connect", t } }, events)
			assert.is_true(t:is_open())
			assert.same({ kind = "atleast", arg = 1 }, net:last_client().read)
		end)

		it("hands every read on in order, binary-safe, and keeps reading", function()
			transport.tcp("10.0.2.180", fx.PORT_A, handlers)
			local client = net:last_client()
			client:accept()
			local all = every_byte()
			client:push(all:sub(1, 100))
			client:push("")
			client:push(all:sub(101))
			client:push("\0\0\0")
			assert.same({ "bytes", all:sub(1, 100) }, events[2])
			assert.same({ "bytes", all:sub(101) }, events[3])
			assert.same({ "bytes", "\0\0\0" }, events[4])
			assert.equal(4, #events)
			assert.is_table(client.read)
		end)

		it("hands on bytes that arrived before the read was armed (a Director delivery later)", function()
			transport.tcp("10.0.2.180", fx.PORT_A, handlers)
			local client = net:last_client()
			client:accept()
			client.read = nil
			client:push("\8\0\0\1x")
			assert.equal(1, #events)
			client:ReadAtLeast(1)
			net:flush()
			assert.same({ "bytes", "\8\0\0\1x" }, events[2])
		end)

		it("writes bytes exactly as given, NUL bytes included", function()
			local t = transport.tcp("10.0.2.180", fx.PORT_A, handlers)
			local client = net:last_client()
			client:accept()
			local all = every_byte()
			assert.is_true(t:send(all))
			assert.is_true(t:send("\8\0\0\0"))
			assert.equal(all .. "\8\0\0\0", client.written)
			assert.same({ all, "\8\0\0\0" }, client.writes)
		end)

		it("refuses to send before the connection is up, after it ended, or what is not bytes", function()
			local t = transport.tcp("10.0.2.180", fx.PORT_A, handlers)
			assert.same({ nil, "not connected" }, { t:send("x") })
			net:last_client():accept()
			assert.same({ nil, "not bytes" }, { t:send(42) })
			t:close()
			assert.same({ nil, "not connected" }, { t:send("x") })
			assert.equal("", net:last_client().written)
		end)

		it("reports a refused connect as refused (111), so the caller can look for a new port (N9)", function()
			local t = transport.tcp("10.0.2.180", fx.PORT_A, handlers)
			net:last_client():refuse()
			assert.same({ { "closed", "refused", 111, "Connection refused" } }, events)
			assert.equal("closed", t.state)
		end)

		it("reports another connect error as connect_failed", function()
			transport.tcp("10.0.2.180", fx.PORT_A, handlers)
			net:last_client():refuse(113, "No route to host")
			assert.same({ { "closed", "connect_failed", 113, "No route to host" } }, events)
		end)

		it("gives up a connect that never answers after the timeout; #88: Close()s it when it answers", function()
			local t = transport.tcp("10.0.2.180", fx.PORT_A, handlers, { connect_timeout_ms = 4000 })
			local client = net:last_client()
			c4.advance(3999)
			assert.same({}, events)
			c4.advance(1)
			assert.same({ { "closed", "timeout" } }, events)
			assert.equal("closed", t.state)
			assert.is_nil(t.client)
			-- not Close()d while pending (OS 3.4.3 kept such a socket): parked until the connect answers
			assert.equal("connecting", client.state)
			assert.equal(0, #c4.calls_to("TCPClient:Close"))
			client:refuse(110, "Connection timed out")
			assert.equal(1, #c4.calls_to("TCPClient:Close"))
			assert.equal(1, #events)
			assert.same({}, c4.active_timers())
		end)

		it("#88: a connect given up that answers late with OnConnect is Close()d, and reports nothing", function()
			transport.tcp("10.0.2.180", fx.PORT_A, handlers, { connect_timeout_ms = 4000 })
			local client = net:last_client()
			c4.advance(4000)
			client:accept()
			assert.equal(1, #c4.calls_to("TCPClient:Close"))
			assert.same({ { "closed", "timeout" } }, events)
			assert.same({}, c4.active_timers())
		end)

		it("#88: a connect given up that never answers is Close()d after PARKED_MAX_MS", function()
			transport.tcp("10.0.2.180", fx.PORT_A, handlers, { connect_timeout_ms = 4000 })
			c4.advance(4000 + transport.PARKED_MAX_MS - 1)
			assert.equal(0, #c4.calls_to("TCPClient:Close"))
			c4.advance(1)
			assert.equal(1, #c4.calls_to("TCPClient:Close"))
			net:flush() -- the fake's OnError for the cancelled connect: ignored
			assert.equal(1, #c4.calls_to("TCPClient:Close"))
			assert.equal(1, #events)
			assert.same({}, c4.active_timers())
		end)

		it("uses CONNECT_TIMEOUT_MS by default and cancels it once connected", function()
			transport.tcp("10.0.2.180", fx.PORT_A, handlers)
			net:last_client():accept()
			c4.advance(transport.CONNECT_TIMEOUT_MS * 2)
			assert.equal(1, #events)
			assert.same({}, c4.active_timers())
		end)

		it("reports a graceful close by the box as peer_closed, once", function()
			transport.tcp("10.0.2.180", fx.PORT_A, handlers)
			local client = net:last_client()
			client:accept()
			client:peer_close()
			assert.same({ "closed", "peer_closed", 0, "" }, events[2])
			client.callbacks.disconnect(client, 0, "")
			client.callbacks.error(client, 104, "again")
			assert.equal(2, #events)
		end)

		it("reports a reset, or an error while up, as lost", function()
			transport.tcp("10.0.2.180", fx.PORT_A, handlers)
			net:last_client():accept()
			net:last_client():reset()
			assert.same({ "closed", "lost", 104, "Connection reset by peer" }, events[2])
			transport.tcp("10.0.2.180", fx.PORT_A, handlers)
			net:last_client():accept()
			net:last_client():fail(32, "Broken pipe")
			assert.same({ "closed", "lost", 32, "Broken pipe" }, events[4])
		end)

		it("closes without calling on_closed, and nothing of it fires afterwards", function()
			local t = transport.tcp("10.0.2.180", fx.PORT_A, handlers)
			local client = net:last_client()
			client:accept()
			t:close()
			assert.equal("closed", client.state)
			assert.is_false(client.flushed)
			client.callbacks.read(client, "late")
			client.callbacks.disconnect(client, 0, "")
			assert.same({ { "connect", t } }, events)
			t:close()
			assert.equal(1, #c4.calls_to("TCPClient:Close"))
		end)

		it("passes flush to Close when asked", function()
			local t = transport.tcp("10.0.2.180", fx.PORT_A, handlers)
			net:last_client():accept()
			t:close(true)
			assert.is_true(net:last_client().flushed)
		end)

		it("#88: a close while the connect is pending parks the client; its answer Close()s it once", function()
			local t = transport.tcp("10.0.2.180", fx.PORT_A, handlers)
			local client = net:last_client()
			t:close()
			assert.is_nil(t.client)
			assert.equal(0, #c4.calls_to("TCPClient:Close"))
			client:refuse()
			assert.equal(1, #c4.calls_to("TCPClient:Close"))
			assert.same({}, events)
			assert.same({}, c4.active_timers())
		end)

		-- #88: every way a connection ends Close()s the client exactly once, and nothing of the
		-- transport keeps it: not t, not a callback's upvalues.
		local function holds(fn, client)
			local i = 1
			while true do
				local name, value = debug.getupvalue(fn, i)
				if name == nil then return false end
				if value == client then return true end
				i = i + 1
			end
		end

		local function let_go(t, client)
			assert.equal(1, #c4.calls_to("TCPClient:Close"))
			assert.is_nil(t.client)
			for _, fn in pairs(client.callbacks) do
				if type(fn) == "function" then
					assert.is_false(holds(fn, client), "a callback holds the client")
				end
			end
		end

		for _, case in ipairs({
			{ "refused", function(c) c:refuse() end },
			{ "connect_failed", function(c) c:refuse(113, "No route to host") end },
			{ "lost (OnError while up)", function(c) c:accept(); c:fail(32, "Broken pipe") end },
			{ "lost (reset)", function(c) c:accept(); c:reset() end },
			{ "peer_closed", function(c) c:accept(); c:peer_close() end },
			{ "a local close while up", function(c, t) c:accept(); t:close() end },
		}) do
			it("#88: " .. case[1] .. " Close()s the client once and lets it go", function()
				local t = transport.tcp("10.0.2.180", fx.PORT_A, handlers)
				local client = net:last_client()
				case[2](client, t)
				net:flush()
				let_go(t, client)
				t:close()
				assert.equal(1, #c4.calls_to("TCPClient:Close"))
			end)
		end

		it("#88: transport.stop() Close()s open and parked clients at once", function()
			local a = transport.tcp("10.0.2.180", fx.PORT_A, handlers)
			net:last_client():accept()
			transport.tcp("10.0.2.181", fx.PORT_A, handlers, { connect_timeout_ms = 4000 })
			c4.advance(4000) -- the second is parked
			transport.stop()
			assert.equal(2, #c4.calls_to("TCPClient:Close"))
			assert.is_nil(a.client)
			assert.same({}, c4.active_timers())
		end)


		it("keeps reading when a handler raises, and a handler may close the connection", function()
			local log = require("common.log")
			local saved = log.sink
			log.sink = function() end
			local t
			handlers.on_bytes = function(bytes)
				events[#events + 1] = bytes
				if bytes == "boom" then error("handler failed") end
				if bytes == "bye" then t:close() end
			end
			t = transport.tcp("10.0.2.180", fx.PORT_A, handlers)
			local client = net:last_client()
			client:accept()
			client:push("boom")
			client:push("next")
			client:push("bye")
			log.sink = saved
			assert.same({ "boom", "next", "bye" }, { events[2], events[3], events[4] })
			assert.equal(4, #events)
			assert.equal("closed", client.state)
		end)

		it("refuses a bad address or port, and works without handlers", function()
			assert.same({ nil, "no address" }, { transport.tcp("", 1, handlers) })
			assert.same({ nil, "no address" }, { transport.tcp(nil, 1, handlers) })
			assert.same({ nil, "no port" }, { transport.tcp("10.0.2.180", 0, handlers) })
			assert.same({ nil, "no port" }, { transport.tcp("10.0.2.180", 65536, handlers) })
			assert.same({ nil, "no port" }, { transport.tcp("10.0.2.180", 1.5, handlers) })
			assert.same({}, net.clients)
			local t = transport.tcp("10.0.2.180", "49153")
			net:last_client():accept()
			net:last_client():push("x")
			net:last_client():peer_close()
			assert.equal("closed", t.state)
		end)

		it("says so when the controller has no TCP client, or Connect refuses the request", function()
			c4.CreateTCPClient = nil
			assert.same({ nil, "no TCP client API" }, { transport.tcp("10.0.2.180", 1, handlers) })
			net = fake_net.install(c4)
			local real = c4.CreateTCPClient
			c4.CreateTCPClient = function(self)
				local client = real(self)
				client.Connect = function() return nil end
				return client
			end
			local t, err = transport.tcp("10.0.2.180", 1, handlers)
			assert.is_nil(t)
			assert.equal("Connect refused the request", err)
			assert.same({}, c4.active_timers())
		end)

		it("keeps two connections apart", function()
			local seen = {}
			local a = transport.tcp("10.0.2.180", 1, { on_bytes = function(b) seen[#seen + 1] = "a:" .. b end })
			local b = transport.tcp("10.0.2.181", 2, { on_bytes = function(x) seen[#seen + 1] = "b:" .. x end })
			net.clients[1]:accept()
			net.clients[2]:accept()
			net.clients[2]:push("2")
			net.clients[1]:push("1")
			a:send("to a")
			b:send("to b")
			assert.same({ "b:2", "a:1" }, seen)
			assert.equal("to a", net.clients[1].written)
			assert.equal("to b", net.clients[2].written)
		end)
	end)

	describe("mdns_query", function()
		local answers, done, handlers

		before_each(function()
			answers, done = {}, {}
			handlers = {
				on_answer = function(entries) answers[#answers + 1] = entries end,
				on_done = function(entries, stats) done[#done + 1] = { entries = entries, stats = stats } end,
			}
		end)

		local function calls(name)
			return c4.calls_to(name)
		end

		it("creates the UDP binding to 224.0.0.251, connects port 5353 and sends nothing before ONLINE", function()
			local q = assert(transport.mdns_query(handlers))
			assert.same({ { BINDING, "224.0.0.251" } }, calls("CreateNetworkConnection"))
			assert.same({ { BINDING, 5353, "UDP" } }, calls("NetConnect"))
			assert.same({}, calls("NetPortOptions"))
			assert.same({}, net:sent(BINDING))
			assert.is_number(q.id)
		end)

		it("sends the Companion question with the QU bit when the binding is ONLINE", function()
			local q = transport.mdns_query(handlers)
			assert.is_true(net:online(BINDING))
			local sent = net:sent(BINDING)
			assert.equal(1, #sent)
			assert.equal(mdns.query(mdns.SERVICE, q.id), sent[1])
			assert.equal(q.id, fake_net.id_of(sent[1]))
			assert.equal("\0\12\128\1", sent[1]:sub(-4))   -- PTR, class IN with the QU bit
			net:online(BINDING)
			assert.equal(1, #net:sent(BINDING))
		end)

		it("sends after ONLINE_WAIT_MS when ONLINE never comes", function()
			transport.mdns_query(handlers)
			c4.advance(transport.ONLINE_WAIT_MS - 1)
			assert.equal(0, #net:sent(BINDING))
			c4.advance(1)
			assert.equal(1, #net:sent(BINDING))
		end)

		it("sends the question three times a second apart, then disconnects at the end of the window", function()
			transport.mdns_query(handlers, 3000)
			net:online(BINDING)
			c4.advance(999)
			assert.equal(1, #net:sent(BINDING))
			c4.advance(1)
			assert.equal(2, #net:sent(BINDING))
			c4.advance(1000)
			assert.equal(3, #net:sent(BINDING))
			c4.advance(999)
			assert.equal(3, #net:sent(BINDING))
			assert.same({}, calls("NetDisconnect"))
			assert.same({}, done)
			c4.advance(1)
			assert.same({ { BINDING, 5353 } }, calls("NetDisconnect"))
			assert.equal(1, #done)
			assert.same({ id = done[1].stats.id, sent = 3, datagrams = 0, parsed = 0, rejected = 0, dropped = 0 },
				done[1].stats)
			assert.same({}, done[1].entries)
			assert.same({}, c4.active_timers())
		end)

		it("hands on the answers of each box once and lists them all at the end", function()
			transport.mdns_query(handlers)
			net:online(BINDING)
			assert.is_true(net:answer(BINDING, fx.box_a))
			assert.is_true(net:answer(BINDING, fx.box_a))   -- a box that answers twice
			assert.is_true(net:answer(BINDING, fx.mac))
			c4.advance(1000)
			assert.is_true(net:answer(BINDING, fx.box_b))
			assert.is_true(net:answer(BINDING, fx.proxy_a))
			assert.equal(4, #answers)
			assert.equal(fx.ID_A, answers[1][1].id)
			assert.is_nil(answers[2][1].id)
			assert.equal(fx.ID_B, answers[3][1].id)
			assert.equal(0, answers[4][1].port)
			c4.advance(2000)
			assert.equal(1, #done)
			local all = done[1].entries
			assert.equal(4, #all)
			assert.equal("10.0.2.180", mdns.find(all, fx.ID_A).address)
			assert.equal(fx.PORT_A, mdns.find(all, fx.ID_A).port)
			assert.equal("10.0.2.181", mdns.find(all, fx.ID_B).address)
			assert.same({ id = done[1].stats.id, sent = 3, datagrams = 5, parsed = 5, rejected = 0, dropped = 0 },
				done[1].stats)
		end)

		it("hands both boxes of one datagram on together", function()
			transport.mdns_query(handlers)
			net:online(BINDING)
			net:answer(BINDING, fx.both)
			assert.equal(1, #answers)
			assert.equal(2, #answers[1])
		end)

		it("rejects an answer to another question, a query and garbage", function()
			local q = transport.mdns_query(handlers)
			net:online(BINDING)
			net:deliver(BINDING, fake_net.with_id(fx.box_a, (q.id % 65535) + 1))
			net:deliver(BINDING, fx.query)
			net:deliver(BINDING, "\0\1\2")
			net:deliver(BINDING, 42)
			assert.same({}, answers)
			c4.advance(transport.MDNS_WINDOW_MS)
			assert.equal(3, done[1].stats.rejected)
			assert.equal(3, done[1].stats.datagrams)
		end)

		it("records the sender when the controller names it (OS 4.0.0 and later)", function()
			transport.mdns_query(handlers)
			net:online(BINDING)
			net:answer(BINDING, fx.proxy_a, "10.0.2.181")
			net:answer(BINDING, fx.box_b)
			assert.equal("10.0.2.181", answers[1][1].from)
			assert.equal("10.0.2.180", answers[1][1].address)
			assert.is_nil(answers[2][1].from)
		end)

		it("parses at most MAX_DATAGRAMS datagrams of a window and counts the rest", function()
			transport.mdns_query(handlers)
			net:online(BINDING)
			for _ = 1, transport.MAX_DATAGRAMS do net:answer(BINDING, fx.mac) end
			net:answer(BINDING, fx.box_a)
			assert.equal(1, #answers)
			c4.advance(transport.MDNS_WINDOW_MS)
			assert.equal(transport.MAX_DATAGRAMS, done[1].stats.parsed)
			assert.equal(1, done[1].stats.dropped)
			assert.is_nil(mdns.find(done[1].entries, fx.ID_A))
		end)

		it("is busy while a window runs, and creates the binding only once per run of the Lua", function()
			local q = transport.mdns_query(handlers)
			assert.same({ nil, "busy" }, { transport.mdns_query(handlers) })
			c4.advance(transport.ONLINE_WAIT_MS + transport.MDNS_WINDOW_MS)
			assert.equal(1, #done)
			local q2 = assert(transport.mdns_query(handlers))
			assert.are_not.equal(q.id, q2.id)
			assert.equal(1, #calls("CreateNetworkConnection"))
			assert.equal(2, #calls("NetConnect"))
			-- a new run of the Lua (a reload) creates it again
			package.loaded["atv.transport"] = nil
			q2:cancel()
			local again = require("atv.transport")
			assert(again.mdns_query(handlers))
			assert.equal(2, #calls("CreateNetworkConnection"))
		end)

		it("clamps the window to MDNS_WINDOW_MIN_MS and MDNS_WINDOW_MAX_MS", function()
			transport.mdns_query(handlers, 1)
			net:online(BINDING)
			c4.advance(transport.MDNS_WINDOW_MIN_MS)
			assert.equal(1, #done)
			assert.equal(1, done[1].stats.sent)
			transport.mdns_query(handlers, 10 ^ 9)
			net:online(BINDING)
			c4.advance(transport.MDNS_WINDOW_MAX_MS - 1)
			assert.equal(1, #done)
			c4.advance(1)
			assert.equal(2, #done)
		end)

		it("drops answers that arrive after the window, and the OFFLINE that follows the disconnect", function()
			transport.mdns_query(handlers)
			net:online(BINDING)
			c4.advance(transport.MDNS_WINDOW_MS)
			assert.equal(1, net:flush())          -- the OFFLINE after NetDisconnect
			assert.is_true(net:answer(BINDING, fx.box_a))
			assert.is_true(net:online(BINDING))
			assert.same({}, answers)
			assert.equal(1, #done)
			assert.equal(transport.SENDS, #net:sent(BINDING))
		end)

		it("leaves other bindings to the driver", function()
			transport.mdns_query(handlers)
			assert.is_false(transport.received_from_network(6001, 80, "x"))
			assert.is_false(transport.connection_status_changed(6001, 80, "ONLINE"))
			assert.is_true(transport.owns(BINDING))
			assert.is_false(transport.owns(6001))
			assert.equal(0, #net:sent(BINDING))
		end)

		it("cancels without on_done and disconnects", function()
			local q = transport.mdns_query(handlers)
			net:online(BINDING)
			q:cancel()
			assert.same({ { BINDING, 5353 } }, calls("NetDisconnect"))
			c4.advance(10000)
			assert.same({}, done)
			assert.same({}, c4.active_timers())
			q:cancel()
			assert.equal(1, #calls("NetDisconnect"))
		end)

		it("survives a handler that raises", function()
			local log = require("common.log")
			local saved = log.sink
			log.sink = function() end
			transport.mdns_query({
				on_answer = function() error("boom") end,
				on_done = function() error("boom") end,
			})
			net:online(BINDING)
			net:answer(BINDING, fx.box_a)
			c4.advance(transport.MDNS_WINDOW_MS)
			log.sink = saved
			assert.equal(1, #calls("NetDisconnect"))
			assert(transport.mdns_query(handlers))
		end)

		it("says which network call the controller lacks", function()
			c4.SendToNetwork = nil
			assert.same({ nil, "no SendToNetwork" }, { transport.mdns_query(handlers) })
			assert.same({}, calls("CreateNetworkConnection"))
		end)

		it("works with the driver's entry points routed to it, three arguments as on OS 3.x", function()
			-- what driver.lua does
			rawset(_G, "ReceivedFromNetwork", function(b, p, d, f)
				if transport.received_from_network(b, p, d, f) then return end
			end)
			rawset(_G, "OnConnectionStatusChanged", function(b, p, s)
				if transport.connection_status_changed(b, p, s) then return end
			end)
			net:route(nil)
			net.auto_online = true
			transport.mdns_query(handlers)
			net:flush()
			net:answer(BINDING, fx.box_a)
			rawset(_G, "ReceivedFromNetwork", nil)
			rawset(_G, "OnConnectionStatusChanged", nil)
			assert.equal(1, #answers)
			assert.equal(fx.ID_A, answers[1][1].id)
		end)
	end)

	describe("stop", function()
		it("cancels the query and closes every open connection, with no handler called", function()
			local called = {}
			local function note(name) return function() called[#called + 1] = name end end
			transport.mdns_query({ on_answer = note("answer"), on_done = note("done") })
			net:online(BINDING)
			local h = { on_connect = note("connect"), on_bytes = note("bytes"), on_closed = note("closed") }
			local a = transport.tcp("10.0.2.180", 1, h)
			local b = transport.tcp("10.0.2.181", 2, h)
			net.clients[1]:accept()
			called = {}
			transport.stop()
			assert.equal("closed", a.state)
			assert.equal("closed", b.state)
			assert.equal("closed", net.clients[1].state)
			assert.equal("closed", net.clients[2].state)
			assert.equal(1, #c4.calls_to("NetDisconnect"))
			net:flush()
			c4.advance(60000)
			net:answer(BINDING, fx.box_a)
			assert.same({}, called)
			assert.same({}, c4.active_timers())
		end)
	end)
end)
