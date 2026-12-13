-- atv/transport.lua: the driver's two ways onto the network
-- (docs/v1-design.md §3.4): the TCP connection to the Apple TV's Companion
-- port, and the one-shot mDNS question that finds the box by identity
-- (docs/research/companion-protocol.md §1.4 and §2.1). It knows no
-- Companion message: bytes in, bytes out.
--
--   local t, err = transport.tcp(address, port, handlers, opts)
--       handlers.on_connect(t)              once, when the connection is up
--       handlers.on_bytes(bytes)            every read, in order; binary-safe
--       handlers.on_closed(reason, code, msg)   once, when it ends by itself:
--           "refused"        connect refused (OnError 111 while connecting)
--           "connect_failed" any other OnError while connecting
--           "timeout"        no OnConnect within opts.connect_timeout_ms
--           "peer_closed"    OnDisconnect with code 0 (graceful)
--           "lost"           OnDisconnect with an error, or OnError while up
--       opts.connect_timeout_ms (default CONNECT_TIMEOUT_MS), opts.keepalive
--       (default true: edge-cases-appletv G8), opts.nodelay (default true:
--       small frames leave at once)
--     t:send(bytes)  -> true | nil, "not connected"
--     t:close(flush) -> closes; on_closed is NOT called for a close the
--                       caller made, and nothing of t fires afterwards
--     t:is_open(), t.address, t.port, t.state ("connecting", "open",
--     "closed")
--
--   local q, err = transport.mdns_query(handlers, timeout_ms, service)
--       service: the DNS-SD service asked for (default mdns.SERVICE;
--       mdns.AIRPLAY_SERVICE for the AirPlay check of #68)
--       handlers.on_answer(entries)   the new entries (atv/mdns.lua parse) of
--                                     one datagram that answered this query
--       handlers.on_done(entries, stats)   once, at the end of the window:
--                                     every entry, de-duplicated; stats =
--                                     { id, sent, datagrams, parsed,
--                                     rejected, dropped }
--       timeout_ms: the answer window after the first send (default
--       MDNS_WINDOW_MS, clamped to MDNS_WINDOW_MIN_MS to MDNS_WINDOW_MAX_MS)
--     q:cancel()  ends the window at once, without on_done
--     nil, "busy" while another query runs; nil, reason without the API
--
-- Entry points the driver routes here (driver.lua; each returns true when
-- the call was for this module's binding, false for any other, so the
-- driver passes those on):
--   ReceivedFromNetwork(binding, port, data, from)
--       -> transport.received_from_network(binding, port, data, from)
--   OnConnectionStatusChanged(binding, port, status)
--       -> transport.connection_status_changed(binding, port, status)
--   OnDriverDestroyed -> transport.stop(): the query cancelled (its binding
--       disconnected), every TCP client closed (parked ones too), every timer cancelled,
--       no handler called afterwards
--   transport.owns(binding)   true for MDNS_BINDING
-- The TCP client needs no entry point: its callbacks are its own.
--
-- DriverWorks calls, with the SDK file of each (API/ is
-- ~/c4-tools/reference/docs-driverworks-api/source/includes/, 14/ its
-- 14_lua_tcp_client/, 32/ its 32_serial_network_device/). None may run in
-- OnDriverInit (every page says so); the driver starts from late init.
--   C4:CreateTCPClient()                    14/_1-Overview.md
--   client:OnConnect(fn(client))            14/_6-OnConnect.md
--   client:OnRead(fn(client, data))         14/_9-OnRead.md: read again
--                                           before returning to keep reading
--   client:OnDisconnect(fn(client, code, msg)) 14/_7-OnDisconnect.md (0 graceful)
--   client:OnError(fn(client, code, msg))   14/_8-OnError.md
--   client:Option("keepalive"|"nodelay", true) 14/_11-Option.md, set before
--                                           Connect as the owner's AWOL
--                                           driver does [assumed: Director
--                                           applies it to the new socket]
--   client:Connect(host, port)              14/_3-Connect.md (nil on an error)
--   client:ReadAtLeast(1)                   14/_12-ReadAtLeast.md (all that is
--                                           there, once there is a byte)
--   client:Write(data)                      no page of its own: the example
--                                           of 14/_1-Overview.md [assumed:
--                                           NUL bytes pass, as Lua strings
--                                           carry them and OnRead's data is a
--                                           Lua string]
--   client:Close(flush)                     14/_2-Close.md: closes, or cancels
--                                           a pending connect, whose OnError
--                                           then fires (ignored here) [verified:
--                                           hardware, the Hue project's
--                                           bridge/sweep.lua, OS 3.4.2, which
--                                           also saw 111 for a refusal]
--   C4:CreateNetworkConnection(b, "224.0.0.251")   32/_1 (no type: NetConnect's)
--   C4:NetConnect(b, 5353, "UDP")           32/_23
--   C4:SendToNetwork(b, 5353, query)        32/_20 (NUL bytes allowed)
--   C4:NetDisconnect(b, 5353)               32/_24
--   ReceivedFromNetwork(b, port, data, from)     32/_15 (from only since OS 4.0.0)
--   OnConnectionStatusChanged(b, port, status)   32/_27 ("ONLINE"/"OFFLINE")
--   C4:SetTimer(ms, fn), timer:Cancel()     API/34_timer/_1-SetTimer.md
-- C4:NetPortOptions (32/_25) is not called: its MIRROR_UDP_PORT defaults to
-- false, so the query leaves from a port other than 5353 and is a legacy
-- query (RFC 6762 §6.7), answered by unicast to that port; and 5353 itself
-- is Director's (C4:PortInUse(5353) true on the Hue project's house).
--
-- The mDNS pattern is the one the owner's Hue project ran on the house's
-- controller (corytron/c4-hue-driver, src/hue_bridge/bridge/discovery.lua;
-- dev build 447, OS 3.4.2 with Director 3.4.3, 2026-11-05) [verified:
-- hardware there]: a UDP network connection to 224.0.0.251:5353 created
-- without NetPortOptions was "ONLINE" 4 ms after NetConnect, the legacy
-- query got its answer 1 ms later, ReceivedFromNetwork had three arguments
-- (no sender; the address is the A record's), and after NetDisconnect
-- Director reported "OFFLINE" once and did not reconnect. Its binding rule
-- is followed too: one fixed id, created once per run of the Lua (the first
-- query after a load, a Director restart or a driver update), connected for
-- one window, disconnected at its end, never cleared with SetBindingAddress
-- (ids cleared and created again misbehaved there, its netcheck.lua). Snap
-- One's SSDP module uses the same shape for 239.255.255.250
-- (~/c4-tools/drivers-common-public/module/ssdp.lua, read, not copied).
-- That the house's Apple TVs answer the controller as they answered the VM
-- is [assumed] until the first dev build.
--
-- The question goes out when the binding reports "ONLINE", or after
-- ONLINE_WAIT_MS without it, and again every RESEND_MS, SENDS times in all
-- (research §1.4: three sends a second apart, as pyatv resends). Only an
-- answer that repeats this window's id counts (RFC 6762 §6.7), and at most
-- MAX_DATAGRAMS datagrams of a window are parsed: a flood cannot keep the
-- window busy (the Hue project's #490). No port is knocked and nothing is
-- sent to the box itself (docs/edge-cases-appletv.md N4).

local mdns = require("atv.mdns")
local log = require("common.log")

local transport = {}

transport.MDNS_BINDING = 6353         -- a dynamic network binding (32/_1: 6000 to 6999)
transport.ONLINE_WAIT_MS = 1500       -- the first send goes out by then even without "ONLINE"
transport.RESEND_MS = 1000
transport.SENDS = 3
transport.MDNS_WINDOW_MS = 3000
transport.MDNS_WINDOW_MIN_MS = 500
transport.MDNS_WINDOW_MAX_MS = 30000
transport.MAX_DATAGRAMS = 32
transport.CONNECT_TIMEOUT_MS = 10000
transport.ERR_REFUSED = 111           -- ECONNREFUSED [verified: hardware, the Hue project's sweep]
transport.PARKED_MAX_MS = 150000      -- #88: a connect given up while pending is Close()d by then at the latest
                                      -- (Linux gives up a SYN after ~127 s and reports it with OnError)

local created = {}     -- binding -> true once CreateNetworkConnection ran in this run of the Lua
local window = nil     -- the running mDNS query
local clients = {}     -- every TCP transport not closed yet -> true
local parked = {}      -- #88: client -> its backstop timer (or true): a connect given up while still
                       -- pending, kept until its OnError or OnConnect, then Close()d
local next_id = nil

local function c4()
	return rawget(_G, "C4")
end

local function call(name, fn, ...)
	local ok, err = pcall(fn, ...)
	if not ok then
		log.warn("transport: %s failed: %s", name, tostring(err))
	end
	return ok, err
end

local function cancel(timer)
	if timer then
		pcall(timer.Cancel, timer)
	end
end

local function set_timer(ms, fn)
	local C4 = c4()
	if C4 == nil or type(C4.SetTimer) ~= "function" then
		log.warn("transport: no C4:SetTimer")
		return nil
	end
	local ok, timer = pcall(C4.SetTimer, C4, ms, fn)
	if not ok then
		log.warn("transport: SetTimer failed: %s", tostring(timer))
		return nil
	end
	return timer
end

-- TCP ---------------------------------------------------------------------

local Tcp = {}
Tcp.__index = Tcp

-- #88: every client is Close()d exactly once, and nothing of the driver references it afterwards
-- (14/_1-Overview.md: the object is cleaned up once it is no longer referenced). The callbacks
-- use the client they are called with, never an upvalue; t.client is dropped at the end. Close()
-- on a connect still pending did not free the socket on OS 3.4.3 (corytron/c4-awolvision-driver#110),
-- so such a client is parked until the connect answers (OnError or OnConnect), with a backstop.
local function close_client(client, flush)
	call("Close", client.Close, client, flush == true)
end

local function unpark(client)
	local timer = parked[client]
	if timer == nil then
		return false
	end
	parked[client] = nil
	if timer ~= true then
		cancel(timer)
	end
	close_client(client, false)
	return true
end

local function park(client)
	local timer
	timer = set_timer(transport.PARKED_MAX_MS, function()
		if parked[client] == timer then
			log.info("transport: a connect given up %d s ago never answered: closed", transport.PARKED_MAX_MS / 1000)
			unpark(client)
		end
	end)
	parked[client] = timer or true
end

-- t ends: its timer cancelled, its client Close()d (or parked: still_pending, a connect given up
-- before it answered) and forgotten.
local function end_tcp(t, flush, still_pending)
	local was = t.state
	t.state = "closed"
	clients[t] = nil
	cancel(t.timer)
	t.timer = nil
	local client = t.client
	t.client = nil
	if client == nil then
		return
	end
	if still_pending and was == "connecting" then
		park(client)
	else
		close_client(client, flush)
	end
end

-- The connection ended by itself: on_closed once.
local function closed_by(t, reason, code, msg)
	if t.state == "closed" then
		return
	end
	end_tcp(t, false, reason == "timeout")
	if type(t.handlers.on_closed) == "function" then
		call("on_closed", t.handlers.on_closed, reason, code, msg)
	end
end

function Tcp:is_open()
	return self.state == "open"
end

function Tcp:send(bytes)
	if type(bytes) ~= "string" then
		return nil, "not bytes"
	end
	if self.state ~= "open" then
		return nil, "not connected"
	end
	local ok, err = call("Write", self.client.Write, self.client, bytes)
	if not ok then
		return nil, "write failed: " .. tostring(err)
	end
	return true
end

function Tcp:close(flush)
	if self.state == "closed" then
		return
	end
	end_tcp(self, flush, true)
end

local function whole(value, default, low, high)
	value = tonumber(value)
	if not value or value ~= value then
		return default
	end
	return math.floor(math.max(low, math.min(high, value)))
end

function transport.tcp(address, port, handlers, opts)
	opts = type(opts) == "table" and opts or {}
	handlers = type(handlers) == "table" and handlers or {}
	if type(address) ~= "string" or address == "" then
		return nil, "no address"
	end
	port = tonumber(port)
	if not port or port < 1 or port > 65535 or port % 1 ~= 0 then
		return nil, "no port"
	end
	local C4 = c4()
	if C4 == nil or type(C4.CreateTCPClient) ~= "function" then
		return nil, "no TCP client API"
	end
	-- A C4LuaTCPClient is userdata on the controller and a table in the fakes.
	local ok, client = pcall(C4.CreateTCPClient, C4)
	if not ok or client == nil then
		return nil, "CreateTCPClient failed: " .. tostring(client)
	end
	local t = setmetatable({ address = address, port = port, handlers = handlers, client = client,
		state = "connecting" }, Tcp)
	-- Each callback checks that it is this client's and that t is not over:
	-- a late OnError after Close, or a callback of a closed connection, does
	-- nothing. The client is the callback's own argument (#88: no closure
	-- holds it); a parked one (given up while pending) is Close()d on its answer.
	local function live(c)
		return c ~= nil and t.client == c and t.state ~= "closed"
	end
	local set_ok, set_err = pcall(function()
		client:OnConnect(function(c)
			if unpark(c) or not live(c) or t.state ~= "connecting" then
				return
			end
			t.state = "open"
			cancel(t.timer)
			t.timer = nil
			call("ReadAtLeast", c.ReadAtLeast, c, 1)
			if type(handlers.on_connect) == "function" then
				call("on_connect", handlers.on_connect, t)
			end
		end)
		client:OnRead(function(c, data)
			if not live(c) then
				return
			end
			-- Read on first (14/_9): a handler that fails or closes t cannot stop it.
			call("ReadAtLeast", c.ReadAtLeast, c, 1)
			if type(data) == "string" and data ~= "" and type(handlers.on_bytes) == "function" then
				call("on_bytes", handlers.on_bytes, data)
			end
		end)
		client:OnDisconnect(function(c, code, msg)
			if unpark(c) or not live(c) then
				return
			end
			code = tonumber(code) or 0
			closed_by(t, code == 0 and "peer_closed" or "lost", code, msg)
		end)
		client:OnError(function(c, code, msg)
			if unpark(c) or not live(c) then
				return
			end
			code = tonumber(code)
			if t.state == "connecting" then
				closed_by(t, code == transport.ERR_REFUSED and "refused" or "connect_failed", code, msg)
			else
				closed_by(t, "lost", code, msg)
			end
		end)
		if opts.keepalive ~= false and client:Option("keepalive", true) == nil then
			log.warn("transport: %s:%d: the keepalive option was refused", address, port)
		end
		if opts.nodelay ~= false and client:Option("nodelay", true) == nil then
			log.warn("transport: %s:%d: the nodelay option was refused", address, port)
		end
	end)
	if not set_ok then
		t.state = "closed"
		pcall(client.Close, client, false)
		return nil, "TCP client setup failed: " .. tostring(set_err)
	end
	clients[t] = true
	local timeout = whole(opts.connect_timeout_ms, transport.CONNECT_TIMEOUT_MS, 100, 120000)
	t.timer = set_timer(timeout, function()
		t.timer = nil
		if t.state == "connecting" then
			closed_by(t, "timeout")
		end
	end)
	local c_ok, ret = pcall(client.Connect, client, address, port)
	if not c_ok or ret == nil then
		local why = c_ok and "Connect refused the request" or ("Connect failed: " .. tostring(ret))
		end_tcp(t, false, false) -- no connect is pending: Close() at once
		return nil, why
	end
	return t
end

-- mDNS --------------------------------------------------------------------

local function new_id()
	if next_id == nil then
		next_id = math.random(1, 65535)
	end
	next_id = next_id % 65535 + 1
	return next_id
end

local function finish(w, report)
	if window ~= w then
		return
	end
	window = nil
	cancel(w.wait_timer)
	cancel(w.resend_timer)
	cancel(w.end_timer)
	local C4 = c4()
	if C4 ~= nil and type(C4.NetDisconnect) == "function" then
		call("NetDisconnect", C4.NetDisconnect, C4, w.binding, mdns.PORT)
	end
	if report and type(w.handlers.on_done) == "function" then
		call("on_done", w.handlers.on_done, w.all, w.stats)
	end
end

local send

local function arm_end(w)
	w.end_timer = set_timer(w.window_ms, function()
		w.end_timer = nil
		finish(w, true)
	end)
end

send = function(w)
	if window ~= w then
		return
	end
	local C4 = c4()
	call("SendToNetwork", C4.SendToNetwork, C4, w.binding, mdns.PORT, w.query)
	w.stats.sent = w.stats.sent + 1
	if w.stats.sent == 1 then
		cancel(w.wait_timer)
		w.wait_timer = nil
		arm_end(w)
	end
	if w.stats.sent < transport.SENDS then
		w.resend_timer = set_timer(transport.RESEND_MS, function()
			w.resend_timer = nil
			send(w)
		end)
	end
end

local Query = {}
Query.__index = Query

function Query:cancel()
	finish(self.w, false)
end

function transport.mdns_query(handlers, timeout_ms, service)
	handlers = type(handlers) == "table" and handlers or {}
	if window then
		return nil, "busy"
	end
	local C4 = c4()
	if C4 == nil then
		return nil, "no C4"
	end
	for _, name in ipairs({ "CreateNetworkConnection", "NetConnect", "SendToNetwork", "NetDisconnect", "SetTimer" }) do
		if type(C4[name]) ~= "function" then
			return nil, "no " .. name
		end
	end
	local binding = transport.MDNS_BINDING
	local id = new_id()
	local w = {
		binding = binding, id = id, handlers = handlers,
		service = type(service) == "string" and service ~= "" and service or mdns.SERVICE,
		window_ms = whole(timeout_ms, transport.MDNS_WINDOW_MS, transport.MDNS_WINDOW_MIN_MS,
			transport.MDNS_WINDOW_MAX_MS),
		all = {}, keys = {},
		stats = { id = id, sent = 0, datagrams = 0, parsed = 0, rejected = 0, dropped = 0 },
	}
	w.query = mdns.query(w.service, id)
	if not created[binding] then
		local ok, err = call("CreateNetworkConnection", C4.CreateNetworkConnection, C4, binding, mdns.GROUP)
		if not ok then
			return nil, "CreateNetworkConnection failed: " .. tostring(err)
		end
		created[binding] = true
	end
	window = w
	w.wait_timer = set_timer(transport.ONLINE_WAIT_MS, function()
		w.wait_timer = nil
		if window == w and w.stats.sent == 0 then
			send(w)
		end
	end)
	local ok, err = call("NetConnect", C4.NetConnect, C4, binding, mdns.PORT, "UDP")
	if not ok then
		finish(w, false)
		return nil, "NetConnect failed: " .. tostring(err)
	end
	return setmetatable({ w = w, id = id }, Query)
end

function transport.owns(binding)
	return tonumber(binding) == transport.MDNS_BINDING
end

-- OnConnectionStatusChanged: "ONLINE" on the binding sends the first
-- question of a window that has sent none; "OFFLINE" (one follows every
-- NetDisconnect) changes nothing.
function transport.connection_status_changed(binding, _, status)
	if not transport.owns(binding) then
		return false
	end
	local w = window
	if w and status == "ONLINE" and w.stats.sent == 0 then
		send(w)
	end
	return true
end

local function key_of(entry)
	return string.format("%s@%s:%d", (entry.id or ("?" .. entry.instance)):lower(), tostring(entry.address),
		entry.port or 0)
end

-- ReceivedFromNetwork: one datagram on the binding. Answers of an earlier
-- window, or outside any window, are dropped.
function transport.received_from_network(binding, _, data, from)
	if not transport.owns(binding) then
		return false
	end
	local w = window
	if not w or type(data) ~= "string" then
		return true
	end
	w.stats.datagrams = w.stats.datagrams + 1
	if w.stats.parsed >= transport.MAX_DATAGRAMS then
		w.stats.dropped = w.stats.dropped + 1
		return true
	end
	w.stats.parsed = w.stats.parsed + 1
	local entries, msg = mdns.parse(data, w.service)
	if not entries or msg.id ~= w.id then
		w.stats.rejected = w.stats.rejected + 1
		return true
	end
	local fresh = {}
	for _, entry in ipairs(entries) do
		entry.from = type(from) == "string" and from ~= "" and from or nil
		local key = key_of(entry)
		if not w.keys[key] then
			w.keys[key] = true
			w.all[#w.all + 1] = entry
			fresh[#fresh + 1] = entry
		end
	end
	if #fresh > 0 and type(w.handlers.on_answer) == "function" then
		call("on_answer", w.handlers.on_answer, fresh)
	end
	return true
end

-- OnDriverDestroyed: everything stops, and no handler is called afterwards.
function transport.stop()
	if window then
		finish(window, false)
	end
	local open = {}
	for t in pairs(clients) do
		open[#open + 1] = t
	end
	for _, t in ipairs(open) do
		end_tcp(t, false, false) -- nothing fires after this: no client may wait for an answer
	end
	local waiting = {}
	for client in pairs(parked) do
		waiting[#waiting + 1] = client
	end
	for _, client in ipairs(waiting) do
		unpark(client)
	end
end

return transport
