-- Fakes for the DriverWorks network calls atv/transport.lua makes, so a
-- spec can play the far end: the Apple TV behind a TCP connection, and the
-- mDNS responders behind the UDP binding (docs/v1-design.md §3.4).
--
--   local fake = require("helpers.fake_c4")
--   local fake_net = require("helpers.fake_net")
--   local c4 = fake.install_c4()
--   local net = fake_net.install(c4)       -- patches this fake C4 table
--   net:route(transport)                    -- where binding events go
--
-- It adds C4:CreateTCPClient() and wraps CreateNetworkConnection,
-- NetConnect, NetDisconnect and SendToNetwork (the fake C4's own methods
-- still run and record), keeping each binding's state. Every TCP client
-- method the driver calls is recorded in c4.calls as "TCPClient:<Method>",
-- in the shape the fake C4 records its own calls ({ name, args }), so
-- c4.calls_to("TCPClient:Connect") lists them.
--
-- The TCP client (API/14_lua_tcp_client/, the file of each method beside
-- it; API/ is ~/c4-tools/reference/docs-driverworks-api/source/includes/).
-- States: idle -> connecting -> open -> done (the far end ended it) or
-- closed (the driver's Close). The driver side:
--   OnConnect, OnRead, OnDisconnect, OnError, OnResolve (stored, never
--   called: the fake resolves nothing)        _6, _9, _7, _8, _10; each
--                                             returns the client
--   Option(name, value[, seconds])            _11: "keepalive", "nodelay",
--                                             "linger" (seconds needed when
--                                             on); the client, or nil
--   Connect(host, port)                       _3: the client, or nil while a
--                                             connect is in progress or for
--                                             a port that is not a number
--   ReadAtLeast(min), ReadUpTo(max),
--   ReadUntil(string)                         _12, _16, _13 (a string only):
--                                             one read request; it is spent
--                                             when OnRead runs
--   Write(data)                               the example of _1-Overview.md:
--                                             appended to c.written while
--                                             open, dropped otherwise
--   Close(flush)                              _2: closes; a pending connect
--                                             gets its OnError (125,
--                                             "Operation canceled") later,
--                                             at net:flush() [verified:
--                                             hardware, the Hue project's
--                                             bridge/sweep.lua, OS 3.4.2]
--   GetRemoteAddress(), GetLocalAddress()     _5, _4: { ip, port } once
--                                             connected, nil before
-- The spec's side (the far end), each one synchronous:
--   c:accept()                 the connection opens: OnConnect, then any
--                              bytes already pushed are read
--   c:refuse([code, msg])      OnError while connecting (111 "Connection
--                              refused" [verified: hardware, as above])
--   c:fail(code, msg)          OnError at any state
--   c:push(bytes)              bytes arrive; a pending read gets them
--                              (ReadAtLeast: everything there once there
--                              are min bytes)
--   c:peer_close()             OnDisconnect(0, "") (graceful)
--   c:reset([code, msg])       OnDisconnect(104, "Connection reset by peer")
--   c.written, c.writes        every byte written, and one entry per Write
--   c:take()                   c.written, which then starts empty again
-- A read the driver arms while bytes are waiting outside a delivery is
-- served at net:flush(), as Director would serve it later.
--
-- The binding (API/32_serial_network_device/): CreateNetworkConnection (_1)
-- makes net.bindings[id] = { address, kind, created (a count), connected,
-- port, ip_type, sent = { datagram, ... } }; NetConnect (_23) connects it,
-- and with net.auto_online queues "ONLINE" for net:flush() (the Hue
-- project's house saw it 4 ms later); NetDisconnect (_24) disconnects it
-- and queues the one "OFFLINE" the house saw after it (net.offline_after_
-- disconnect, default true); SendToNetwork (_20) appends the datagram to
-- sent (while connected; otherwise to net.dropped).
--   net:online(id[, port]), net:offline(id[, port])
--       OnConnectionStatusChanged(id, port, "ONLINE" | "OFFLINE") (_27)
--   net:deliver(id, data[, from[, port]])
--       ReceivedFromNetwork(id, port, data[, from]) (_15): `from` only when
--       given, as on OS 4.0.0 and later; OS 3.x passes three arguments
--   net:answer(id, bytes[, from])
--       an mDNS responder: `bytes` (a fixture) with the id of the last
--       question sent on the binding, delivered
--   net:sent(id), net:last_sent(id), net:flush(), net:last_client()
--   fake_net.id_of(bytes), fake_net.with_id(bytes, id)
-- Where binding events go: net:route(receiver), a table with
-- received_from_network and connection_status_changed (atv/transport.lua),
-- or with the DriverWorks names ReceivedFromNetwork and
-- OnConnectionStatusChanged; without a route, the globals of those names.

local fake_net = {}

local MDNS_PORT = 5353

function fake_net.id_of(bytes)
	local a, b = bytes:byte(1, 2)
	return a * 256 + b
end

function fake_net.with_id(bytes, id)
	return string.char(math.floor(id / 256) % 256, id % 256) .. bytes:sub(3)
end

local function recorder(c4)
	return function(name, ...)
		if type(c4.calls) == "table" then
			table.insert(c4.calls, { name = name, args = { ... } })
		end
	end
end

local function new_client(net, record)
	local client = { net = net, state = "idle", callbacks = {}, options = {}, buffer = "", written = "",
		writes = {} }

	local function fire(name, ...)
		local fn = client.callbacks[name]
		if type(fn) == "function" then
			fn(client, ...)
		end
	end

	-- Serve the pending read from the buffer, as often as it is re-armed.
	local delivering = false
	local function serve()
		if delivering then
			return
		end
		delivering = true
		while client.state == "open" and client.read and client.buffer ~= "" do
			local req, buf = client.read, client.buffer
			local data
			if req.kind == "atleast" then
				if #buf < req.arg then break end
				data, client.buffer = buf, ""
			elseif req.kind == "upto" then
				data, client.buffer = buf:sub(1, req.arg), buf:sub(req.arg + 1)
			else
				local _, last = buf:find(req.arg, 1, true)
				if not last then break end
				data, client.buffer = buf:sub(1, last), buf:sub(last + 1)
			end
			client.read = nil
			fire("read", data)
		end
		delivering = false
	end
	client.serve = serve

	local function setter(method, name)
		return function(self, fn)
			record("TCPClient:" .. method, fn)
			self.callbacks[name] = fn
			return self
		end
	end
	client.OnConnect = setter("OnConnect", "connect")
	client.OnRead = setter("OnRead", "read")
	client.OnDisconnect = setter("OnDisconnect", "disconnect")
	client.OnError = setter("OnError", "error")
	client.OnResolve = setter("OnResolve", "resolve")

	function client:Option(name, value, seconds)
		record("TCPClient:Option", name, value, seconds)
		if name ~= "keepalive" and name ~= "nodelay" and name ~= "linger" then
			return nil
		end
		if name == "linger" and value and type(seconds) ~= "number" then
			return nil
		end
		self.options[name] = value
		return self
	end

	function client:Connect(host, port)
		record("TCPClient:Connect", host, port)
		if self.state ~= "idle" or type(host) ~= "string" or not tonumber(port) then
			return nil
		end
		self.state, self.host, self.port = "connecting", host, tonumber(port)
		return self
	end

	local function read_request(self, method, kind, arg)
		record("TCPClient:" .. method, arg)
		if (kind ~= "until" and (type(arg) ~= "number" or arg <= 0)) or (kind == "until" and type(arg) ~= "string") then
			return nil
		end
		self.read = { kind = kind, arg = arg }
		if self.state == "open" and self.buffer ~= "" and not delivering then
			table.insert(net.pending, serve)
		end
		return self
	end
	function client:ReadAtLeast(min) return read_request(self, "ReadAtLeast", "atleast", min) end
	function client:ReadUpTo(max) return read_request(self, "ReadUpTo", "upto", max) end
	function client:ReadUntil(text) return read_request(self, "ReadUntil", "until", text) end

	function client:Write(data)
		record("TCPClient:Write", data)
		if self.state == "open" then
			data = tostring(data)
			self.written = self.written .. data
			table.insert(self.writes, data)
		end
		return self
	end

	function client:Close(flush)
		record("TCPClient:Close", flush)
		local was = self.state
		if was ~= "connecting" and was ~= "open" then
			return
		end
		self.state, self.read, self.flushed = "closed", nil, flush
		if was == "connecting" then
			table.insert(net.pending, function()
				local fn = self.callbacks.error
				if type(fn) == "function" then
					fn(self, 125, "Operation canceled")
				end
			end)
		end
	end

	function client:GetRemoteAddress()
		if self.state == "idle" or self.state == "connecting" then return nil end
		return { ip = self.host, port = self.port }
	end

	function client:GetLocalAddress()
		if self.state == "idle" or self.state == "connecting" then return nil end
		return { ip = "10.0.2.10", port = 50000 + #net.clients }
	end

	-- The far end ----------------------------------------------------------

	function client:accept()
		assert(self.state == "connecting", "accept: the client is " .. self.state)
		self.state = "open"
		fire("connect")
		serve()
	end

	function client:refuse(code, msg)
		assert(self.state == "connecting", "refuse: the client is " .. self.state)
		self.state = "done"
		fire("error", code or 111, msg or "Connection refused")
	end

	function client:fail(code, msg)
		self.state = "done"
		fire("error", code, msg)
	end

	function client:push(bytes)
		assert(self.state == "open", "push: the client is " .. self.state)
		self.buffer = self.buffer .. bytes
		serve()
	end

	function client:peer_close()
		assert(self.state == "open", "peer_close: the client is " .. self.state)
		self.state = "done"
		fire("disconnect", 0, "")
	end

	function client:reset(code, msg)
		assert(self.state == "open", "reset: the client is " .. self.state)
		self.state = "done"
		fire("disconnect", code or 104, msg or "Connection reset by peer")
	end

	function client:take()
		local out = self.written
		self.written = ""
		return out
	end

	return client
end

local Net = {}
Net.__index = Net

function Net:route(receiver)
	self.receiver = receiver
end

local function hook(net, lower, upper)
	local r = net.receiver
	if type(r) == "table" then
		if type(r[lower]) == "function" then return r[lower] end
		if type(r[upper]) == "function" then return r[upper] end
		return nil
	end
	local g = rawget(_G, upper)
	return type(g) == "function" and g or nil
end

function Net:status(binding, port, status)
	local fn = hook(self, "connection_status_changed", "OnConnectionStatusChanged")
	if fn then
		return fn(binding, port or MDNS_PORT, status)
	end
end

function Net:online(binding, port) return self:status(binding, port, "ONLINE") end
function Net:offline(binding, port) return self:status(binding, port, "OFFLINE") end

function Net:deliver(binding, data, from, port)
	local fn = hook(self, "received_from_network", "ReceivedFromNetwork")
	if not fn then
		return nil
	end
	if from == nil then
		return fn(binding, port or MDNS_PORT, data)
	end
	return fn(binding, port or MDNS_PORT, data, from)
end

function Net:sent(binding)
	local b = self.bindings[binding]
	return b and b.sent or {}
end

function Net:last_sent(binding)
	local sent = self:sent(binding)
	return sent[#sent]
end

function Net:answer(binding, bytes, from)
	local query = self:last_sent(binding)
	assert(query, "answer: nothing was sent on binding " .. tostring(binding))
	return self:deliver(binding, fake_net.with_id(bytes, fake_net.id_of(query)), from)
end

-- Run the queued events (late OnErrors, reads armed outside a delivery,
-- ONLINE and OFFLINE), those they queue included.
function Net:flush()
	local n = 0
	while #self.pending > 0 do
		local fn = table.remove(self.pending, 1)
		fn()
		n = n + 1
		assert(n < 10000, "net:flush: runaway")
	end
	return n
end

function Net:last_client()
	return self.clients[#self.clients]
end

function fake_net.install(c4, opts)
	assert(type(c4) == "table", "fake_net.install: the fake C4 table")
	opts = opts or {}
	local net = setmetatable({ c4 = c4, clients = {}, bindings = {}, pending = {}, dropped = {},
		auto_online = opts.auto_online == true, offline_after_disconnect = opts.offline_after_disconnect ~= false },
		Net)
	local record = recorder(c4)

	function c4:CreateTCPClient()
		record("CreateTCPClient")
		local client = new_client(net, record)
		table.insert(net.clients, client)
		return client
	end

	local orig_create, orig_connect = c4.CreateNetworkConnection, c4.NetConnect
	local orig_disconnect, orig_send = c4.NetDisconnect, c4.SendToNetwork

	function c4:CreateNetworkConnection(binding, address, kind)
		if orig_create then orig_create(self, binding, address, kind) end
		local b = net.bindings[binding] or { created = 0, sent = {} }
		b.address, b.kind, b.created, b.connected = address, kind, b.created + 1, false
		net.bindings[binding] = b
	end

	function c4:NetConnect(binding, port, ip_type, suppress)
		if orig_connect then orig_connect(self, binding, port, ip_type, suppress) end
		local b = net.bindings[binding]
		if not b then return end
		b.connected, b.port, b.ip_type = true, port, ip_type
		if net.auto_online then
			table.insert(net.pending, function() net:online(binding, port) end)
		end
	end

	function c4:NetDisconnect(binding, port)
		if orig_disconnect then orig_disconnect(self, binding, port) end
		local b = net.bindings[binding]
		if not b or not b.connected then return end
		b.connected = false
		if net.offline_after_disconnect then
			table.insert(net.pending, function() net:offline(binding, port) end)
		end
	end

	function c4:SendToNetwork(binding, port, data)
		if orig_send then orig_send(self, binding, port, data) end
		local b = net.bindings[binding]
		if b and b.connected then
			table.insert(b.sent, data)
		else
			table.insert(net.dropped, { binding = binding, port = port, data = data })
		end
	end

	return net
end

return fake_net
