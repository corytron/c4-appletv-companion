-- The Companion session with one Apple TV over an injected byte transport (docs/v1-design.md section
-- 3.3; the wire spec is docs/research/companion-protocol.md sections 2, 3 and 7).
--
--   local c = companion.new(transport, credentials, opts)
--   c:on_power(function(state_name, raw, how) end)   -- "asleep", "screensaver", "awake", "idle", "unknown"
--   c:on_ready(function(info) end)                    -- the connect sequence is done
--   c:on_end(function(reason, detail, info) end)      -- once; the transport is closed by then
--   c:on_event(function(name, content) end)           -- any other event the box pushes (logs)
--   c:start()                                         -- pair-verify, then the connect sequence
--   -- the driver routes the transport's handlers here:
--   c:on_bytes(bytes)          -- handlers.on_bytes
--   c:on_closed(reason, ...)   -- handlers.on_closed (the connection ended by itself)
--   c:request(name, content, cb)   -- cb(content, nil, message) | cb(nil, err, message); err is the
--                                  -- box's _em text, "timeout" (5 s) or "closed"; returns the _x
--   c:hid(code, cb)            -- one release-only _hidC (research 7.9); companion.HID has the codes
--   c:sleep(cb), c:wake(cb)    -- _hidC 12 and 13
--   c:check(reason, cb)        -- ask the box its state now (#42, "State check" below); true, or nil
--                              -- and "not connected" (cb is not called then)
--   c:close()                  -- the clean disconnect of research 7.11, then the transport is closed
--
-- transport: an object with transport:send(bytes) and transport:close(flush), the shape of
-- atv/transport.lua's TCP client (t:send, t:close(flush); it calls no handler for a close we made).
--
-- credentials: the result of pair-setup (atv/pairing.lua): ltsk, atv_id, atv_ltpk, client_id.
--
-- opts:
--   timers   required: { after = function(ms, fn) -> handle, cancel = function(handle) }; the driver
--            builds it on C4:SetTimer (API 22_miscellaneous) and handle:Cancel()
--   clock    function() -> milliseconds, for the timings in the log (optional)
--   log      a table with debug/info/warn(fmt, ...) like common/log.lua (optional; default silent)
--   rp_id    the _i of _systemInfo: 12 lower-case hex digits drawn once per installation and stored
--            with the keys (research 7.4; edge-cases-appletv N12). Without it, the first 12 hex
--            digits of SHA-512(client_id), which stay the same until the next pair-setup.
--   pub_id   the _pubID; default rp_id written as XX:XX:XX:XX:XX:XX, our own rather than pyatv's
--            shared default (N12)
--   name     the name in _systemInfo (default "Control4 Companion"); model (default "iPhone10,6",
--            pyatv's, kept to stay on the verified path)
--   crypto, opack, tlv8, frame   the modules of sections 3.1 and 3.2 (defaults: require "atv.<name>")
--   xid, sid    the first transaction id and the local session id (specs only; default random)
--   timeout_ms (5000), liveness_ms (15000), check_interval_ms (10000)
--
-- Reasons given to on_end:
--   "closed"         c:close()
--   "stalled"        two liveness requests in a row went unanswered (owner Q16, contract 3.3), or a
--                    state check did (#42): detail = "check", info = { reason = the check's reason }
--   "disconnected"   the transport ended by itself; detail = the transport's reason
--   "verify_failed"  pair-verify failed; detail = atv/pairing.lua's reason ("authentication",
--                    "identity", "signature", ...), info = its info
--   "timeout"        no answer within 5 s to a pair-verify step or a required request; detail = what
--   "refused"        a required request of the connect sequence was answered with an error; detail =
--                    the request, info = { message = the _em }
--   "bad_frame"      a frame failed its authentication tag (research 2.3: close and reconnect)
--   "send_failed"    the transport refused to send
--
-- Power (research 7.8): SystemStatus and TVSystemStatus pushes carry _c.state 1 asleep, 2
-- screensaver, 3 awake, 4 idle; anything else is "unknown" and changes nothing (G3). on_power gets
-- every push, the connect-time FetchAttentionState answer (how = "fetch"), a liveness answer
-- (how = "probe") only when its state differs from the last one reported, and every state check's
-- answer (how = "check"), equal or not, so the caller can compare it with what it believed.
-- Collapsing repeats and screensaver/awake (G2) is the room's job.
--
-- State check (#42: a box, tvOS 26.6.1, kept the session and its other events but stopped pushing
-- SystemStatus/TVSystemStatus for hours): c:check(reason, cb) sends FetchAttentionState (5 s). An
-- answer re-sends the _interest registrations of SystemStatus and TVSystemStatus and goes to
-- on_power as how = "check"; an _em answer re-registers too (the box is there) and reports nothing;
-- no answer within 5 s ends the session as "stalled" (detail "check"), except on a connection that
-- does not probe (its FetchAttentionState never answered, N1), where the registrations go out with
-- the request and a silence ends nothing. One check at a time, and one per CHECK_INTERVAL_MS (10 s)
-- from the start of the last: a check asked while one is out joins it; one asked within the 10 s
-- waits for their end (several join), and a power push meanwhile drops it (the pushes flow). cb(name)
-- on an answer with a state; cb(nil, err): the _em text, "timeout", "closed" or "pushed". The
-- caller decides when to check: nothing here asks on a timer. A liveness answer that differs from
-- the last state (a push was missed) re-registers as well.
--
-- Liveness (contract 3.3, owner Q16; #76: asleep too, owner 2026-12-11): in every state a
-- FetchAttentionState goes out every 15 s; a request unanswered within 5 s is a miss, any answer (even
-- an _em error) clears the misses, and the second miss in a row ends the session as "stalled". A
-- probe sent while awake that is still out when the box falls asleep does not count (#76: a bedroom
-- session went half-dead while asleep, nothing probed it, and a wake was missed).
-- Probing runs only on a connection whose connect-time FetchAttentionState was answered (with a
-- state or an _em): a box that never answers it would otherwise be closed and reopened every
-- half-minute (edge-cases-appletv N1); such a connection relies on TCP keep-alive and the pushes,
-- and on_ready says so (info.probing = false).
--
-- Connect sequence (research 7.3, pyatv's CompanionAPI.connect then CompanionPower.initialize,
-- local/ref/pyatv/pyatv/protocols/companion/api.py and __init__.py): pair-verify; _systemInfo;
-- _touchStart; _sessionStart; TVRCSessionStart (its failure ignored); _tiStart; _interest _iMC;
-- FetchAttentionState (its failure ignored); _interest SystemStatus; _interest TVSystemStatus.
-- Requests go one at a time, each waiting up to 5 s (protocol.py DEFAULT_TIMEOUT); events are not
-- awaited. Auth frames take their _x from the same counter as the session (protocol.py send_opack).
--
-- Also here: companion.pair(transport, pin_supplier, opts), the wire around atv/pairing.lua's
-- pair-setup (framing, _x, the 5 s answer timeouts), on its own connection as pyatv pairs
-- (research 2.1).

local pairing = require("atv.pairing")

local companion = {}

companion.U_OPACK = 0x07
companion.E_OPACK = 0x08
companion.P_OPACK = 0x09
companion.TIMEOUT_MS = 5000
companion.LIVENESS_MS = 15000
companion.LIVENESS_MISSES = 2
companion.CHECK_INTERVAL_MS = 10000 -- #42: one state check per 10 s at most
-- The events that carry the power state (research 7.8), registered for in this order.
companion.POWER_EVENTS = { "SystemStatus", "TVSystemStatus" }
companion.DEFAULT_NAME = pairing.DEFAULT_NAME
companion.DEFAULT_MODEL = "iPhone10,6"

-- _hidC codes (research 7.9; pyatv api.py HidCommand).
companion.HID = {
	up = 1, down = 2, left = 3, right = 4, menu = 5, select = 6, home = 7,
	volume_up = 8, volume_down = 9, siri = 10, screensaver = 11, sleep = 12, wake = 13,
	play_pause = 14, channel_up = 15, channel_down = 16, guide = 17, page_up = 18, page_down = 19,
}

local POWER_NAMES = { [1] = "asleep", [2] = "screensaver", [3] = "awake", [4] = "idle" }

-- The name of a SystemStatus state value; anything but 1 to 4 is "unknown".
function companion.power_name(raw)
	return POWER_NAMES[tonumber(raw)] or "unknown"
end

local TV_REMOTE_SERVICE = "com.apple.tvremoteservices"
local XID_LIMIT = 2147483648 -- keep the transaction id below 2^31 (research 7.2)

local NO_LOG = {}
function NO_LOG.debug() end
function NO_LOG.info() end
function NO_LOG.warn() end
function NO_LOG.error() end

local function u32(bytes)
	local b1, b2, b3, b4 = bytes:byte(1, 4)
	return ((b1 * 256 + b2) * 256 + b3) * 256 + b4
end

local function be24(n)
	return string.char(math.floor(n / 65536) % 256, math.floor(n / 256) % 256, n % 256)
end

local function to_hex(bytes)
	return (bytes:gsub(".", function(c)
		return string.format("%02x", c:byte())
	end))
end

-- The keys pyatv writes first, in its order (auth: auth.py; session: api.py _send_command), then the
-- rest sorted, then _x last (protocol.py send_opack appends it).
local KEY_ORDER = { "_i", "_t", "_c", "_pd", "_pwTy", "_auTy" }

local function ordered_message(opack, message, xid)
	local pairs_list, seen = {}, { _x = true }
	for _, key in ipairs(KEY_ORDER) do
		if message[key] ~= nil then
			pairs_list[#pairs_list + 1] = { key, message[key] }
			seen[key] = true
		end
	end
	local rest = {}
	for key in pairs(message) do
		if not seen[key] then
			rest[#rest + 1] = key
		end
	end
	table.sort(rest)
	for _, key in ipairs(rest) do
		pairs_list[#pairs_list + 1] = { key, message[key] }
	end
	pairs_list[#pairs_list + 1] = { "_x", xid }
	return opack.ordered(pairs_list)
end

local function modules(opts)
	return opts.crypto or require("atv.crypto"), opts.opack or require("atv.opack"),
		opts.tlv8 or require("atv.tlv8"), opts.frame or require("atv.frame")
end

-------------------------------------------------------------------------------------------------------
-- The wire both objects share: framing, the xid counter, plain auth frames, timers.
-------------------------------------------------------------------------------------------------------

local Wire = {}
Wire.__index = Wire

local function init_wire(self, transport, opts)
	assert(transport ~= nil, "companion needs a transport")
	assert(type(opts.timers) == "table" and type(opts.timers.after) == "function"
		and type(opts.timers.cancel) == "function", "companion needs opts.timers { after, cancel }")
	self.transport = transport
	self.timers = opts.timers
	self.clock = opts.clock
	self.log = opts.log or NO_LOG
	self.crypto, self.opack, self.tlv8, self.frame = modules(opts)
	self.timeout_ms = opts.timeout_ms or companion.TIMEOUT_MS
	self.reader = self.frame.reader()
	self.xid = opts.xid or (u32("\0\0" .. self.crypto.random(2)))
	self.state = "idle"
	self.live = {} -- timer handles still armed, so _end can cancel them
end

function Wire:_next_xid()
	local xid = self.xid
	self.xid = (xid + 1) % XID_LIMIT
	return xid
end

function Wire:_after(ms, fn)
	local handle
	handle = self.timers.after(ms, function()
		self.live[handle] = nil
		if self.state ~= "ended" then
			fn()
		end
	end)
	self.live[handle] = true
	return handle
end

function Wire:_cancel(handle)
	if handle ~= nil and self.live[handle] then
		self.live[handle] = nil
		self.timers.cancel(handle)
	end
end

function Wire:_cancel_all()
	for handle in pairs(self.live) do
		self.timers.cancel(handle)
	end
	self.live = {}
end

function Wire:_write(bytes)
	local ok, err = self.transport:send(bytes)
	if ok == nil and err ~= nil then
		self:_end("send_failed", tostring(err))
		return false
	end
	return true
end

-- A plain pairing frame from a pairing machine's message (no encryption yet: research 2.3).
function Wire:_send_auth(frame_type, message)
	local payload = self.opack.encode(ordered_message(self.opack, message, self:_next_xid()))
	self:_cancel(self.auth_timer)
	self.auth_timer = self:_after(self.timeout_ms, function()
		self.auth_timer = nil
		self:_auth_timeout()
	end)
	self:_write(self.frame.encode(frame_type, payload))
end

-- Split the bytes into frames and hand each to _frame, in order, until the object ends.
function Wire:on_bytes(bytes)
	if self.state == "ended" or self.state == "idle" then
		return
	end
	local frames, err = self.reader:push(bytes)
	if frames == nil then
		return self:_end("bad_frame", tostring(err))
	end
	for _, f in ipairs(frames) do
		if self.state == "ended" then
			return
		end
		self:_frame(f.type or f[1], f.payload or f[2], f.header)
	end
end

function Wire:_decode(payload)
	local ok, value = pcall(self.opack.decode, payload)
	if not ok or type(value) ~= "table" then
		self.log.debug("companion: an OPACK payload that is not a dict (%d bytes) ignored", #payload)
		return nil
	end
	return value
end

local function is_auth_frame(frame_type)
	return frame_type >= pairing.PS_START and frame_type <= pairing.PV_NEXT
end

-------------------------------------------------------------------------------------------------------
-- The session
-------------------------------------------------------------------------------------------------------

local Session = setmetatable({}, { __index = Wire })
Session.__index = Session

function companion.new(transport, credentials, opts)
	opts = opts or {}
	local c = setmetatable({}, Session)
	init_wire(c, transport, opts)
	c.credentials = credentials
	c.liveness_ms = opts.liveness_ms or companion.LIVENESS_MS
	c.check_interval_ms = opts.check_interval_ms or companion.CHECK_INTERVAL_MS
	c.local_sid = opts.sid
	c.opts = opts
	c.pending = {}
	c.subscribed = {}
	c.power = "unknown"
	c.power_raw = nil
	c.asleep = false
	c.misses = 0
	c.probing = false
	c.handlers = {}
	return c
end

function Session:on_power(fn)
	self.handlers.power = fn
end

function Session:on_ready(fn)
	self.handlers.ready = fn
end

function Session:on_end(fn)
	self.handlers["end"] = fn
end

function Session:on_event(fn)
	self.handlers.event = fn
end

function Session:_identity()
	local opts, creds = self.opts, self.credentials or {}
	local rp_id = opts.rp_id
	if type(rp_id) ~= "string" or not rp_id:match("^%x+$") then
		rp_id = to_hex(self.crypto.sha512(creds.client_id or "")):sub(1, 12)
	end
	local pub_id = opts.pub_id
	if type(pub_id) ~= "string" then
		local padded = (rp_id .. "000000000000"):sub(1, 12):upper()
		pub_id = padded:gsub("(%x%x)", "%1:"):sub(1, 17)
	end
	return rp_id, pub_id
end

-- Begin: pair-verify, then the connect sequence. The transport must already be connected.
function Session:start()
	assert(self.state == "idle", "companion session already started")
	self.state = "verifying"
	self.started_ms = self.clock and self.clock() or nil
	self.machine = pairing.verify(self.credentials, {
		crypto = self.crypto,
		opack = self.opack,
		tlv8 = self.tlv8,
		send = function(frame_type, message)
			self:_send_auth(frame_type, message)
		end,
		on_done = function(keys)
			self:_verified(keys)
		end,
		on_error = function(reason, info)
			self:_end("verify_failed", reason, info)
		end,
	})
	self.machine:start()
end

function Session:_auth_timeout()
	self:_end("timeout", "pair-verify")
end

function Session:_verified(keys)
	self:_cancel(self.auth_timer)
	self.auth_timer = nil
	self.machine = nil
	self.session = self.frame.session(keys.read_key, keys.write_key, self.crypto)
	self.state = "connecting"
	self.log.debug("companion: pair-verify done, encryption on")
	self:_connect_sequence()
end

function Session:_frame(frame_type, payload, header)
	if self.session and #payload > 0 then
		-- Every non-empty frame is decrypted, whatever its type (research 2.3).
		local plain = self.session:open(frame_type, header or (string.char(frame_type) .. be24(#payload)), payload)
		if plain == nil then
			return self:_end("bad_frame")
		end
		payload = plain
	end
	if is_auth_frame(frame_type) then
		local machine = self.machine
		if machine then
			self:_cancel(self.auth_timer)
			self.auth_timer = nil
			local message = self:_decode(payload)
			if message then
				machine:on_frame(frame_type, message)
			end
		end
		return
	end
	if self.session == nil then
		return -- nothing but pairing frames is read before encryption is on
	end
	if frame_type == companion.E_OPACK or frame_type == companion.U_OPACK or frame_type == companion.P_OPACK then
		local message = self:_decode(payload)
		if message then
			self:_message(message)
		end
	end
end

function Session:_message(message)
	local kind = tonumber(message._t)
	if kind == 3 then
		local xid = tonumber(message._x)
		local entry = xid and self.pending[xid]
		if not entry then
			self.log.debug("companion: an answer for no request (_x %s) ignored", tostring(message._x))
			return
		end
		self.pending[xid] = nil
		self:_cancel(entry.timer)
		if message._em ~= nil then
			entry.cb(nil, tostring(message._em), message)
		else
			local content = message._c
			entry.cb(type(content) == "table" and content or {}, nil, message)
		end
	elseif kind == 1 then
		local name, content = message._i, message._c
		if name == "SystemStatus" or name == "TVSystemStatus" then
			local raw = type(content) == "table" and content.state or nil
			self:_power(raw, "push", name)
		elseif self.handlers.event then
			self.handlers.event(name, content)
		end
	else
		-- A request from the box (_t 2) or anything else: logged, never answered (pyatv protocol.py
		-- _handle_opack).
		self.log.debug("companion: a message of type %s (%s) ignored", tostring(message._t), tostring(message._i))
	end
end

function Session:_send_message(name, kind, content, xid)
	if self.state == "ended" then
		return false
	end
	local message = ordered_message(self.opack, { _i = name, _t = kind, _c = content }, xid)
	return self:_write(self.session:seal(companion.E_OPACK, self.opack.encode(message)))
end

-- A request; cb(content, nil, message) on an answer, cb(nil, err, message) on an _em answer, cb(nil,
-- "timeout") after 5 s, cb(nil, "closed") if the session ends first. Returns the _x, or nil, "not
-- connected" (cb is not called then).
function Session:request(name, content, cb)
	if self.state ~= "connecting" and self.state ~= "ready" then
		return nil, "not connected"
	end
	cb = cb or function() end
	local xid = self:_next_xid()
	local entry = { name = name, cb = cb }
	entry.timer = self:_after(self.timeout_ms, function()
		if self.pending[xid] == entry then
			self.pending[xid] = nil
			cb(nil, "timeout")
		end
	end)
	self.pending[xid] = entry
	self:_send_message(name, 2, content or {}, xid)
	return xid
end

-- An event (_t 1): no answer is expected.
function Session:_event(name, content)
	return self:_send_message(name, 1, content, self:_next_xid())
end

-- A request whose answer nobody waits for (the clean disconnect).
function Session:_fire(name, content)
	return self:_send_message(name, 2, content, self:_next_xid())
end

-- Register for an event; listed once for the clean disconnect's _deregEvents however often sent.
function Session:_subscribe(event)
	local listed = false
	for _, name in ipairs(self.subscribed) do
		listed = listed or name == event
	end
	if not listed then
		self.subscribed[#self.subscribed + 1] = event
	end
	self:_event("_interest", { _regEvents = self.opack.array({ event }) })
end

-- The power events' registrations again (#42), as the connect sequence sent them.
function Session:_resubscribe()
	for _, event in ipairs(companion.POWER_EVENTS) do
		if self.state ~= "ready" then
			return
		end
		self:_subscribe(event)
	end
end

function Session:hid(code, cb)
	assert(type(code) == "number" and code >= 1 and code <= 19 and code == math.floor(code), "bad HID code")
	-- Release only (_hBtS 2), as pyatv's turn_on and turn_off send Wake and Sleep (research 7.9).
	return self:request("_hidC", self.opack.ordered({ { "_hBtS", 2 }, { "_hidC", code } }), cb)
end

-- A button press as the Siri Remote makes it: press (_hBtS 1) then release
-- (_hBtS 2), each a request nobody waits for. Volume needs this: on the house
-- box (tvOS 27.2.1, 2026-12-04) HID 8 and 9 sent as press then release moved
-- the receiver's volume one step each, and the box never answered either
-- message (docs/research/hardware-2026-12-04.md).
function Session:press(code)
	assert(type(code) == "number" and code >= 1 and code <= 19 and code == math.floor(code), "bad HID code")
	self:_fire("_hidC", self.opack.ordered({ { "_hBtS", 1 }, { "_hidC", code } }))
	return self:_fire("_hidC", self.opack.ordered({ { "_hBtS", 2 }, { "_hidC", code } }))
end

function Session:volume_up()
	return self:press(companion.HID.volume_up)
end

function Session:volume_down()
	return self:press(companion.HID.volume_down)
end

function Session:sleep(cb)
	return self:hid(companion.HID.sleep, cb)
end

function Session:wake(cb)
	return self:hid(companion.HID.wake, cb)
end

function Session:_system_info()
	local rp_id, pub_id = self:_identity()
	local opts = self.opts
	return {
		_bf = 0,
		_cf = 512,
		_clFl = 128,
		_i = rp_id,
		_idsID = self.opack.data(self.credentials.client_id),
		_pubID = pub_id,
		_sf = 256,
		_sv = "170.18",
		model = opts.model or companion.DEFAULT_MODEL,
		name = opts.name or companion.DEFAULT_NAME,
	}
end

-- The steps of research 7.3, run one after the other.
function Session:_steps()
	local opack = self.opack
	local thousand = opack.float(1000.0)
	return {
		{ "_systemInfo", self:_system_info(), required = true },
		{ "_touchStart", opack.ordered({ { "_height", thousand }, { "_tFl", 0 }, { "_width", thousand } }),
			required = true },
		{ "_sessionStart", opack.ordered({ { "_srvT", TV_REMOTE_SERVICE }, { "_sid", self.local_sid } }),
			required = true, answer = function(content)
				local remote = tonumber(content._sid)
				if remote == nil or remote < 0 or remote >= 4294967296 or remote ~= math.floor(remote) then
					return false
				end
				self.remote_sid = remote
				return true
			end },
		{ "TVRCSessionStart", { ProtocolVersionKey = "1.2" }, required = false },
		{ "_tiStart", {}, required = true },
		{ "_iMC", event = true },
		{ "FetchAttentionState", {}, required = false, answer = function(content, err)
			if err == nil then
				self.fetch = "answered"
				self:_power(content.state, "fetch")
			elseif err == "timeout" then
				self.fetch = "silent"
			else
				self.fetch = "error"
			end
			return true
		end },
		{ "SystemStatus", event = true },
		{ "TVSystemStatus", event = true },
	}
end

function Session:_connect_sequence()
	if self.local_sid == nil then
		self.local_sid = u32(self.crypto.random(4))
	end
	self.steps = self:_steps()
	self:_run_step(1)
end

function Session:_run_step(index)
	if self.state ~= "connecting" then
		return
	end
	local step = self.steps[index]
	if step == nil then
		return self:_ready()
	end
	if step.event then
		self:_subscribe(step[1])
		return self:_run_step(index + 1)
	end
	self:request(step[1], step[2], function(content, err, message)
		if err == "closed" then
			return
		end
		if err ~= nil and step.required then
			if err == "timeout" then
				return self:_end("timeout", step[1])
			end
			return self:_end("refused", step[1], { message = err, code = message and message._ec })
		end
		if step.answer and not step.answer(content, err) then
			return self:_end("refused", step[1], { message = "answer without what it needs" })
		end
		self:_run_step(index + 1)
	end)
end

function Session:_ready()
	self.steps = nil
	self.state = "ready"
	self.probing = self.fetch == "answered" or self.fetch == "error"
	if not self.probing then
		self.log.warn("companion: FetchAttentionState went unanswered; no liveness probes on this connection")
	end
	local info = { fetch = self.fetch, probing = self.probing, power = self.power }
	if self.started_ms and self.clock then
		info.ms = self.clock() - self.started_ms
	end
	self:_liveness()
	if self.handlers.ready then
		self.handlers.ready(info)
	end
end

function Session:_power(raw, how, source)
	raw = tonumber(raw)
	local name = companion.power_name(raw)
	if how == "push" and self.check_queued then
		self.log.debug("companion: a power push came; the waiting state check is dropped")
		self:_drop_queued_check("pushed")
	end
	if name ~= "unknown" then
		self.power = name
		local asleep = name == "asleep"
		if asleep ~= self.asleep then
			self.asleep = asleep
			self:_liveness()
		end
	end
	if how == "probe" and raw == self.power_raw then
		return
	end
	self.power_raw = raw
	self.log.debug("companion: power %s (%s) by %s", name, tostring(raw), source or how)
	if self.handlers.power then
		self.handlers.power(name, raw, how)
	end
end

-- Arm or disarm the 15 s liveness tick for the current state.
function Session:_liveness()
	if self.state ~= "ready" or not self.probing then
		return
	end
	if self.probe_timer == nil then
		self.probe_timer = self:_after(self.liveness_ms, function()
			self.probe_timer = nil
			self:_probe()
		end)
	end
end

function Session:_probe()
	if self.state ~= "ready" then
		return
	end
	self:_liveness() -- the next tick
	local sent_awake = not self.asleep
	self:request("FetchAttentionState", {}, function(content, err)
		if err == "closed" then
			return
		end
		if err == "timeout" then
			if sent_awake and self.asleep then
				return -- it fell asleep meanwhile: not a miss
			end
			self.misses = self.misses + 1
			self.log.debug("companion: liveness miss %d", self.misses)
			if self.misses >= companion.LIVENESS_MISSES then
				self:_end("stalled")
			end
			return
		end
		self.misses = 0
		if err == nil and content.state ~= nil then
			local raw = tonumber(content.state)
			if raw ~= self.power_raw and companion.power_name(raw) ~= "unknown" then
				-- A push was missed (#42): ask for the power events again.
				self.log.info("companion: a liveness answer shows %s, which no push reported: power events"
					.. " registered again", companion.power_name(raw))
				self:_resubscribe()
			end
			self:_power(content.state, "probe")
		end
	end)
end

-- State checks (#42; "State check" in the header) ------------------------------------------------

local function finish_check(entry, name, err)
	local cbs = entry.cbs
	entry.cbs = {}
	for _, cb in ipairs(cbs) do
		cb(name, err)
	end
end

function Session:check(reason, cb)
	if self.state ~= "ready" then
		return nil, "not connected"
	end
	cb = cb or function() end
	reason = tostring(reason or "check")
	local current = self.check_out or self.check_queued
	if current then
		current.cbs[#current.cbs + 1] = cb
		return true
	end
	local entry = { reason = reason, cbs = { cb } }
	if self.check_cooldown then
		self.check_queued = entry
		self.log.debug("companion: state check (%s) waits for the end of the last one's %d s", reason,
			math.floor(self.check_interval_ms / 1000))
		return true
	end
	self:_send_check(entry)
	return true
end

function Session:_send_check(entry)
	self.check_out = entry
	self.check_cooldown = self:_after(self.check_interval_ms, function()
		self.check_cooldown = nil
		local queued = self.check_queued
		if queued and self.state == "ready" then
			self.check_queued = nil
			self:_send_check(queued)
		end
	end)
	self.log.debug("companion: state check (%s)", entry.reason)
	if not self.probing then
		-- N1: this box never answered FetchAttentionState; register again without waiting for one.
		self:_resubscribe()
	end
	local xid = self:request("FetchAttentionState", {}, function(content, err)
		if self.check_out == entry then
			self.check_out = nil
		end
		self:_check_answer(entry, content, err)
	end)
	if xid == nil and self.check_out == entry then
		self.check_out = nil
		finish_check(entry, nil, "closed")
	end
end

function Session:_check_answer(entry, content, err)
	if err == "closed" then
		return finish_check(entry, nil, "closed")
	end
	if err == "timeout" then
		finish_check(entry, nil, "timeout")
		if self.probing and self.state == "ready" then
			self.log.warn("companion: no answer to a state check (%s) within %d s: the session is stalled",
				entry.reason, math.floor(self.timeout_ms / 1000))
			self:_end("stalled", "check", { reason = entry.reason })
		end
		return
	end
	self.misses = 0
	if self.probing then
		self:_resubscribe()
	end
	if err ~= nil then
		self.log.debug("companion: the state check (%s) was answered with an error: %s", entry.reason, err)
		return finish_check(entry, nil, err)
	end
	local name = companion.power_name(content.state)
	self:_power(content.state, "check", "check (" .. entry.reason .. ")")
	finish_check(entry, name)
end

function Session:_drop_queued_check(err)
	local queued = self.check_queued
	self.check_queued = nil
	if queued then
		finish_check(queued, nil, err)
	end
end

-- The transport ended by itself.
function Session:on_closed(reason)
	self:_end("disconnected", reason, nil, true)
end

-- The clean disconnect of research 7.11 (pyatv api.py CompanionAPI.disconnect), sent without waiting
-- for answers, then the transport is closed with a flush.
function Session:close()
	if self.state == "ended" then
		return
	end
	if self.session and (self.state == "ready" or self.state == "connecting") then
		local opack = self.opack
		for _, event in ipairs(self.subscribed) do
			self:_event("_interest", { _deregEvents = opack.array({ event }) })
		end
		if self.remote_sid then
			self:_fire("_sessionStop", opack.ordered({
				{ "_srvT", TV_REMOTE_SERVICE },
				{ "_sid", opack.u64(self.remote_sid, self.local_sid) }, -- remote << 32 | local (research 7.5)
			}))
		end
		self:_fire("_touchStop", { _i = 1 })
		self:_fire("_tiStop", {})
	end
	self:_end("closed")
end

function Session:_end(reason, detail, info, transport_gone)
	if self.state == "ended" then
		return
	end
	self.state = "ended"
	self:_cancel_all()
	if self.machine then
		self.machine.on_error, self.machine.on_done = nil, nil
		self.machine:cancel()
		self.machine = nil
	end
	if not transport_gone then
		self.transport:close(reason == "closed")
	end
	self.session = nil
	local pending = self.pending
	self.pending = {}
	for _, entry in pairs(pending) do
		entry.cb(nil, "closed")
	end
	local out = self.check_out
	self.check_out = nil
	if out then
		finish_check(out, nil, "closed")
	end
	self:_drop_queued_check("closed")
	self.log.debug("companion: session ended (%s%s)", reason, detail and (", " .. tostring(detail)) or "")
	local handler = self.handlers["end"]
	if handler then
		handler(reason, detail, info)
	end
end

-------------------------------------------------------------------------------------------------------
-- Pair-setup over its own connection
-------------------------------------------------------------------------------------------------------

local Pairer = setmetatable({}, { __index = Wire })
Pairer.__index = Pairer

-- p:start() sends M1; p:on_bytes and p:on_closed take the transport's handlers; p:on_done(fn(creds))
-- and p:on_error(fn(reason, info)) report once, after the transport is closed; p:cancel(). opts: as
-- companion.new (timers required) plus pairing.setup's name, ltsk, client_id, srp and srp_opts; the
-- SRP work after the PIN runs one modexp per 1 ms timer (opts.defer replaces that). There is no
-- timeout while the PIN is awaited (pyatv has none either: research 5); each other answer gets 5 s.
-- on_error's reasons are pairing.setup's, plus "timeout", "disconnected" (info.detail = the
-- transport's reason), "cancelled" and "send_failed".
function companion.pair(transport, pin_supplier, opts)
	opts = opts or {}
	local p = setmetatable({ handlers = {} }, Pairer)
	init_wire(p, transport, opts)
	p.machine = pairing.setup(function(cb)
		p:_cancel(p.auth_timer)
		p.auth_timer = nil
		p.waiting_pin = true
		pin_supplier(function(pin)
			local ok, err = cb(pin)
			if ok then
				p.waiting_pin = false
			end
			return ok, err
		end)
	end, {
		crypto = p.crypto,
		opack = p.opack,
		tlv8 = p.tlv8,
		srp = opts.srp,
		srp_opts = opts.srp_opts,
		-- The SRP work after the PIN, one modexp per timer tick (atv/srp.lua begin and slice).
		defer = opts.defer or function(fn)
			p:_after(1, fn)
		end,
		name = opts.name,
		ltsk = opts.ltsk,
		client_id = opts.client_id,
		send = function(frame_type, message)
			p:_send_auth(frame_type, message)
		end,
		on_done = function(credentials)
			p:_finish(true, credentials)
		end,
		on_error = function(reason, info)
			p:_finish(false, reason, info)
		end,
	})
	return p
end

function Pairer:on_done(fn)
	self.handlers.done = fn
end

function Pairer:on_error(fn)
	self.handlers.error = fn
end

function Pairer:start()
	assert(self.state == "idle", "pairing already started")
	self.state = "pairing"
	self.machine:start()
end

function Pairer:_auth_timeout()
	self:_end("timeout")
end

function Pairer:_frame(frame_type, payload)
	if is_auth_frame(frame_type) and self.machine then
		self:_cancel(self.auth_timer)
		self.auth_timer = nil
		local message = self:_decode(payload)
		if message then
			self.machine:on_frame(frame_type, message)
		end
	end
end

function Pairer:on_closed(reason)
	self:_end("disconnected", { detail = reason }, true)
end

function Pairer:cancel()
	self:_end("cancelled")
end

function Pairer:_finish(ok, a, b)
	if self.state == "ended" then
		return
	end
	if ok then
		self.state = "ended"
		self:_cancel_all()
		self.machine = nil
		self.transport:close(true)
		if self.handlers.done then
			self.handlers.done(a)
		end
	else
		self:_end(a, b)
	end
end

function Pairer:_end(reason, info, transport_gone)
	if self.state == "ended" then
		return
	end
	if type(info) ~= "table" then
		info = { detail = info }
	end
	self.state = "ended"
	self:_cancel_all()
	if self.machine then
		self.machine.on_error, self.machine.on_done = nil, nil
		self.machine:cancel()
		self.machine = nil
	end
	if not transport_gone then
		self.transport:close(false)
	end
	if self.handlers.error then
		self.handlers.error(reason, info)
	end
end

return companion
