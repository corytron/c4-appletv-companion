-- A fake Apple TV for the specs: the box side of pair-verify and of the encrypted Companion session
-- (docs/v1-design.md section 3.3), built on the driver's own atv/crypto, atv/opack, atv/tlv8 and
-- atv/frame with the invented keys of tests/fixtures/pairing_vectors.lua (made with pyatv 0.18.0 by
-- tools/proto/vectors_protocol.py). It answers as pyatv's fake device answers
-- (local/ref/pyatv/tests/fake_device/companion.py: send_response writes _i, _x, _t, _c; send_error
-- _i, _x, _t, _ec, _ed, _em; FakeCompanionService.handle__sessionstart answers _sid 5555) and as the
-- house's Apple TV did on 2026-12-04 (docs/research/hardware-2026-12-04.md: TVSystemStatus pushed
-- unasked after connecting, FetchAttentionState answered, the box stays connected while asleep). With
-- the fixtures' client keys its bytes are those of tests/fixtures/companion_vectors.lua, which
-- tests/spec/companion_spec.lua checks.
--
--   local box = fake_atv.new(opts)
--   local t = box:transport()            -- give t to the client: t:send(bytes), t:close(flush)
--   box:attach(on_bytes, on_closed)      -- where the box's bytes go, and how it hangs up
--   box:flush()                          -- deliver what the box has queued (and what that causes)
--   box:push_power(raw[, event_name])    -- push a SystemStatus/TVSystemStatus event now
--   box.power_pushes = false             -- #42: the state still changes but no power push is sent
--   box:stall() / box:resume()           -- stop answering (the link stays up) / answer again
--   box:drop([reason])                   -- the box closes the connection: on_closed(reason)
--   box.received                         -- every message from the client: { frame = type, message = t }
--   box.sent                             -- every byte string the box queued, delivered or not
--   box:requests(name)                   -- the requests or events named name, in order
--   box.closed_by_client, box.close_flush, box.interests[name], box.power, box.system_info
--
-- opts (all optional):
--   power = 3              the state the box is in (1 asleep, 2 screensaver, 3 awake, 4 idle)
--   push_on_connect = true push the state right after answering _systemInfo (hardware T4)
--   event_name = "TVSystemStatus"   the name of pushes (the house's box sent only that one)
--   power_pushes = true    false: the box sends no SystemStatus/TVSystemStatus at all, not even on
--                          connect or after a Wake (hid_echo), while its state still changes and
--                          FetchAttentionState still tells it (#42, the Office box on 2026-12-07)
--   fetch = "answer"       FetchAttentionState: "answer" (state), "error" (No request handler,
--                          58822, as newer tvOS), or "silent"
--   tvrc = "answer"        TVRCSessionStart: "answer" (echo) or "error"
--   hid = "answer"         _hidC: "answer" ({}) or "silent" (as the house's box did for volume)
--   hid_echo = false       push asleep after a Sleep and awake after a Wake (the real box: 0.16 s and
--                          about 5 s later; a spec that needs the delay pushes by hand)
--   verify = "ok"          "ok", "m2_error", "m4_error", "other_identity", "bad_signature",
--                          "corrupt" (M2 that fails its tag) or "silent"
--   refuse = nil           the name of one request to answer with an error (a refused connect step)
--   remote_sid = 5555
--   sync = false           deliver each answer at once instead of queueing it for box:flush()
--   crypto, opack, tlv8, frame   the modules (default: require "atv.<name>")
--
-- fake_atv.credentials() gives the client credentials that pair with this box; fake_atv.scheduler()
-- gives specs a manual clock and timers in the shape atv/companion.lua takes ({ after, cancel }).

local fake_atv = {}

local vectors = require("fixtures.pairing_vectors")

function fake_atv.unhex(h)
	return (h:gsub("%x%x", function(pair)
		return string.char(tonumber(pair, 16))
	end))
end

function fake_atv.hex(s)
	return (s:gsub(".", function(c)
		return string.format("%02x", c:byte())
	end))
end

local unhex = fake_atv.unhex

local PV_START, PV_NEXT, E_OPACK = 0x05, 0x06, 0x08
local ZERO4 = "\0\0\0\0"

-- The client's credentials for this box (pair-setup's result, from the fixtures).
function fake_atv.credentials()
	local v = vectors.verify
	return {
		ltsk = unhex(v.client_sign),
		ltpk = unhex(v.client_public),
		atv_id = v.atv_identity,
		atv_ltpk = unhex(v.box_public),
		client_id = v.client_identity,
	}
end

-- The fixtures' X25519 key pair of the client, so the bytes match the vectors.
function fake_atv.client_ephemeral()
	return unhex(vectors.verify.client_eph_private), unhex(vectors.verify.client_eph_pub)
end

-- A manual clock with timers: s.timers = { after(ms, fn) -> handle, cancel(handle) }, s.clock() -> ms,
-- s.advance(ms) runs what falls due in order (a timer armed by a callback runs too if it falls due),
-- s.armed() -> how many timers wait.
function fake_atv.scheduler()
	local s = { now = 0, queue = {}, seq = 0 }
	s.timers = {
		after = function(ms, fn)
			assert(type(ms) == "number" and ms > 0, "timer delay must be > 0")
			s.seq = s.seq + 1
			local handle = { due = s.now + ms, fn = fn, seq = s.seq }
			s.queue[handle] = true
			return handle
		end,
		cancel = function(handle)
			s.queue[handle] = nil
		end,
	}
	function s.clock()
		return s.now
	end
	function s.advance(ms)
		local target = s.now + ms
		while true do
			local next_handle
			for handle in pairs(s.queue) do
				if handle.due <= target and (next_handle == nil or handle.due < next_handle.due
					or (handle.due == next_handle.due and handle.seq < next_handle.seq)) then
					next_handle = handle
				end
			end
			if next_handle == nil then
				break
			end
			s.queue[next_handle] = nil
			s.now = next_handle.due
			next_handle.fn()
		end
		s.now = target
	end
	function s.armed()
		local n = 0
		for _ in pairs(s.queue) do
			n = n + 1
		end
		return n
	end
	return s
end

local Box = {}
Box.__index = Box

function fake_atv.new(opts)
	opts = opts or {}
	local v = vectors.verify
	local box = setmetatable({
		crypto = opts.crypto or require("atv.crypto"),
		opack = opts.opack or require("atv.opack"),
		tlv8 = opts.tlv8 or require("atv.tlv8"),
		frame = opts.frame or require("atv.frame"),
		eph_private = unhex(v.box_eph_private),
		eph_public = unhex(v.box_eph_pub),
		sign_seed = unhex(v.box_sign),
		atv_id = v.atv_identity,
		client_ltpk = unhex(v.client_public),
		client_id = v.client_identity,
		power = opts.power or 3,
		push_on_connect = opts.push_on_connect ~= false,
		event_name = opts.event_name or "TVSystemStatus",
		power_pushes = opts.power_pushes ~= false,
		fetch = opts.fetch or "answer",
		tvrc = opts.tvrc or "answer",
		hid = opts.hid or "answer",
		hid_echo = opts.hid_echo or false,
		verify = opts.verify or "ok",
		refuse = opts.refuse,
		remote_sid = opts.remote_sid or 5555,
		sync = opts.sync or false,
		outbox = {},
		sent = {},
		received = {},
		interests = {},
		open = true,
		silent = false,
	}, Box)
	box.reader = box.frame.reader()
	return box
end

function Box:transport()
	local box = self
	local t = {}
	function t.send(_, bytes)
		if not box.open then
			return nil, "not connected"
		end
		box:feed(bytes)
		return true
	end
	function t.close(_, flush)
		box.open = false
		box.closed_by_client = true
		box.close_flush = flush
	end
	return t
end

function Box:attach(on_bytes, on_closed)
	self.sink, self.on_closed = on_bytes, on_closed
end

function Box:_queue(bytes)
	if not self.open then
		return
	end
	self.sent[#self.sent + 1] = bytes
	self.outbox[#self.outbox + 1] = bytes
	if self.sync then
		self:flush()
	end
end

function Box:flush()
	if self.flushing then
		return
	end
	self.flushing = true
	while #self.outbox > 0 do
		local bytes = table.remove(self.outbox, 1)
		if self.sink and self.open then
			self.sink(bytes)
		end
	end
	self.flushing = false
end

function Box:drop(reason)
	self.open = false
	self.outbox = {}
	if self.on_closed then
		self.on_closed(reason or "peer_closed")
	end
end

function Box:stall()
	self.silent = true
end

function Box:resume()
	self.silent = false
end

-- Bytes from the client.
function Box:feed(bytes)
	local frames = assert(self.reader:push(bytes))
	for _, f in ipairs(frames) do
		local payload = f.payload
		if self.session and #payload > 0 then
			payload = assert(self.session:open(f.type, f.header, payload), "fake Apple TV: a frame with a bad tag")
		end
		local message = assert(self.opack.decode(payload))
		self.received[#self.received + 1] = { frame = f.type, message = message }
		if f.type == PV_START or f.type == PV_NEXT then
			self:_verify(f.type, message)
		elseif f.type == E_OPACK then
			assert(self.session, "fake Apple TV: E_OPACK before pair-verify")
			self:_session_message(message)
		end
	end
end

function Box:requests(name)
	local out = {}
	for _, r in ipairs(self.received) do
		if r.message._i == name then
			out[#out + 1] = r.message
		end
	end
	return out
end

local function bytes_of(value)
	if type(value) == "table" then
		return value.__data
	end
	return value
end

function Box:_plain(frame_type, message)
	self:_queue(self.frame.encode(frame_type, self.opack.encode(message)))
end

function Box:_tlv(items)
	return self.opack.data(self.tlv8.encode(items))
end

function Box:_verify(frame_type, message)
	local tlv = self.tlv8.decode(bytes_of(message._pd))
	local crypto = self.crypto
	if self.verify == "silent" then
		return
	end
	if frame_type == PV_START then
		if self.verify == "m2_error" then
			return self:_plain(PV_NEXT, { _pd = self:_tlv({ { 6, 2 }, { 7, 2 } }) })
		end
		local client_pub = tlv[3]
		self.client_pub = client_pub
		self.shared = assert(crypto.x25519(self.eph_private, client_pub))
		self.pv = crypto.hkdf_sha512(self.shared, "Pair-Verify-Encrypt-Salt", "Pair-Verify-Encrypt-Info", 32)
		local identity = self.verify == "other_identity" and "00000000-0000-4000-8000-0000000000AB" or self.atv_id
		local seed = self.verify == "bad_signature" and unhex(string.rep("55", 32)) or self.sign_seed
		local signature = crypto.ed25519_sign(seed, self.eph_public .. identity .. client_pub)
		local inner = self.tlv8.encode({ { 1, identity }, { 10, signature } })
		local sealed = crypto.aead_seal(self.pv, ZERO4 .. "PV-Msg02", inner, nil)
		if self.verify == "corrupt" then
			local last = sealed:byte(#sealed)
			sealed = sealed:sub(1, -2) .. string.char((last + 1) % 256)
		end
		return self:_plain(PV_NEXT, { _pd = self:_tlv({ { 6, 2 }, { 3, self.eph_public }, { 5, sealed } }) })
	end
	-- M3: check the client as an accessory would, then M4.
	local inner = crypto.aead_open(self.pv, ZERO4 .. "PV-Msg03", tlv[5], nil)
	local ok = inner ~= nil
	if ok then
		local t = self.tlv8.decode(inner)
		ok = t[1] == self.client_id
			and crypto.ed25519_verify(self.client_ltpk, self.client_pub .. t[1] .. self.eph_public, t[10])
	end
	self.m3_ok = ok
	if not ok or self.verify == "m4_error" then
		return self:_plain(PV_NEXT, { _pd = self:_tlv({ { 6, 4 }, { 7, 2 } }) })
	end
	self:_plain(PV_NEXT, { _pd = self:_tlv({ { 6, 4 } }) })
	self.session = self.frame.session(
		crypto.hkdf_sha512(self.shared, "", "ClientEncrypt-main", 32),
		crypto.hkdf_sha512(self.shared, "", "ServerEncrypt-main", 32),
		crypto)
end

function Box:_send(message)
	self:_queue(assert(self.session:seal(E_OPACK, self.opack.encode(self.opack.ordered(message)))))
end

function Box:_answer(request, content)
	self:_send({ { "_i", request._i }, { "_x", request._x }, { "_t", 3 }, { "_c", content } })
end

function Box:_error(request, text, code)
	self:_send({
		{ "_i", request._i }, { "_x", request._x }, { "_t", 3 },
		{ "_ec", code or 1337 }, { "_ed", "RPErrorDomain" }, { "_em", text },
	})
end

-- Push the power state now (raw 1 to 4, or anything to test unknown values); with power_pushes
-- false only the state changes.
function Box:push_power(raw, event_name)
	if raw == 1 or raw == 2 or raw == 3 or raw == 4 then
		self.power = raw
	end
	if self.session and self.power_pushes then
		self:_send({ { "_i", event_name or self.event_name }, { "_x", 1234 }, { "_t", 1 }, { "_c", { state = raw } } })
	end
end

-- Push any other event (SupportedActions and TopShelfItems arrive on a wake: hardware T6).
function Box:push_event(name, content)
	self:_send({ { "_i", name }, { "_x", 1234 }, { "_t", 1 }, { "_c", content or {} } })
end

local HANDLERS = {}

function HANDLERS._systemInfo(box, request)
	box.system_info = request._c
	box:_answer(request, {})
	if box.push_on_connect then
		box:push_power(box.power)
	end
end

function HANDLERS._touchStart(box, request)
	box:_answer(request, {})
end

function HANDLERS._sessionStart(box, request)
	box.local_sid = request._c._sid
	box:_answer(request, { _sid = box.remote_sid })
end

function HANDLERS.TVRCSessionStart(box, request)
	if box.tvrc == "error" then
		return box:_error(request, "No request handler", 58822)
	end
	box:_answer(request, request._c)
end

function HANDLERS._tiStart(box, request)
	box:_answer(request, {})
end

function HANDLERS.FetchAttentionState(box, request)
	if box.fetch == "silent" then
		return
	elseif box.fetch == "error" then
		return box:_error(request, "No request handler", 58822)
	end
	box:_answer(request, { state = box.power })
end

function HANDLERS._hidC(box, request)
	if box.hid == "silent" then
		return
	end
	box:_answer(request, {})
	local code, button_state = request._c._hidC, request._c._hBtS
	if box.hid_echo and button_state == 2 and code == 12 then
		box:push_power(1)
	elseif box.hid_echo and button_state == 2 and code == 13 then
		box:push_power(3)
	end
end

function HANDLERS._sessionStop(box, request)
	local hi, lo = box.opack.u64_parts(request._c._sid)
	if hi == box.remote_sid and lo == box.local_sid then
		box.session_stopped = true
		return box:_answer(request, {})
	end
	box:_error(request, "Invalid SID")
end

function HANDLERS._touchStop(box, request)
	box:_answer(request, {})
end

function HANDLERS._tiStop(box, request)
	box:_answer(request, {})
end

function Box:_session_message(message)
	if message._i == "_interest" and message._t == 1 then
		local content = message._c or {}
		for _, name in ipairs(content._regEvents or {}) do
			self.interests[name] = true
		end
		for _, name in ipairs(content._deregEvents or {}) do
			self.interests[name] = nil
		end
		return
	end
	if message._t ~= 2 or self.silent then
		return
	end
	if self.refuse == message._i then
		return self:_error(message, "Refused by the fake")
	end
	local handler = HANDLERS[message._i]
	if handler then
		return handler(self, message)
	end
	self:_error(message, "No request handler", 58822)
end

return fake_atv
