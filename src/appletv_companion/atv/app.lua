-- atv/app.lua: the glue of the companion driver (docs/v1-design.md §3.8):
-- discovery by identity, the Companion connection and its reconnects, the
-- pairing flow with its PIN, the room the driver follows, and everything
-- Composer shows (rows, lists, variables, events, conditionals). The
-- protocol, the room rules and the storage are the modules' (atv/companion,
-- atv/room, atv/store); this file only wires them to Director.
--
--   local a = app.new(opts)
--   a:init()                       OnDriverInit: the three variables
--   a:late_init()                  OnDriverLateInit: rows, lists, the room, connect
--   a:destroy()                    OnDriverDestroyed: everything stops, no handler runs later
--   a:property(name, value)        OnPropertyChanged for the names in app.PROPERTIES
--   a:action(name)                 "Pair With Apple TV", "Forget Pairing", "Reconnect Now"
--   a:watched(device, var, value)  OnWatchedVariableChanged
--   a:test_condition(name, params) TestCondition -> boolean
--   a:redactor()                   fn(line) -> line, for devloop.set_redactor
--   a:snapshot()                   a copy of the state, for specs and the dev loop
--
-- opts (all optional; the defaults are the driver's): c4 (the C4 table, else
-- the global at each call), properties (the Properties table, else the
-- global), log (common/log.lua), random (math.random, for the back-off),
-- transport, mdns, companion, room, store, crypto (the modules), pair_opts and
-- session_opts (merged into companion.pair's and companion.new's opts: specs
-- only, to replay pyatv's vectors).
--
-- Connection (edge-cases-appletv N4, N6, N8, N10; docs/research/hardware-
-- 2026-12-04.md T8: connecting to an asleep box and asking its state does not
-- wake it, so timer reconnects are allowed):
--   1. A one-shot mDNS question (atv/transport.lua) finds the paired box by its
--      rpMRtID (atv/mdns.lua find: real port, LAN address). Found: the address
--      and port are stored as the cache. Only a sleep proxy answers for it
--      (port 0): no connect at all, since a packet to a proxied box wakes it
--      (N5); wait and ask again. Not found: the Address property (host or
--      host:port; the port from the cache when not given), else the cached
--      address and port; pair-verify proves which box answers (N8).
--   2. TCP, then companion.new(..., rp_id stored with the keys) and start:
--      pair-verify and the connect sequence.
--   3. Readings wait until the connect sequence is done (on_ready), so a
--      command the room sends about one finds a session. The first power
--      reading of a connection goes to the room as "first"
--      (the first connection of this run, or after a pairing) or
--      "reconnect" (N10); later pushes as "push"; a liveness answer that shows
--      another class than the last one (a missed push) as "reconnect", so the
--      room believes a sleep and not a wake (N10); the end as "lost".
--      An event of app.EARLY_WAKE_EVENTS (SupportedActions, TopShelfItems)
--      while the connection's last reading shows the box asleep goes to the
--      room as on_power("awake", "early"): at a remote wake the box pushes
--      them about 4 s before its Awake (#19; the house, tvOS 27.2.1). The
--      room decides what it means (atv/room.lua: not within 2 s of the
--      sleep, whose own burst follows its Asleep within ~15 ms); the
--      session's power state is not changed by it.
--   3b. Self-healing (#42: a box kept its session and its other events but
--      stopped pushing its power for hours; event-driven, nothing asks on a
--      timer while the box sleeps): the driver asks the box its state
--      (companion's check, which also registers for the power events again)
--      when (a) WAKE_CONFIRM_MS (10 s) after this driver's Wake no awake
--      reading came, or (b) the box sends any other event while the driver
--      believes it asleep (or does not know), after a grace with no power
--      push: ACTIVITY_GRACE_MS (1.5 s), or EARLY_WAKE_GRACE_MS (6 s) for
--      app.EARLY_WAKE_EVENTS, whose Awake follows them by ~4 s (#19), so a
--      box that pushes is not asked at every wake. An event within
--      ACTIVITY_GRACE_MS of a power push asks nothing (a sleep's own burst
--      follows its Asleep within ~15 ms). A check's state that differs from
--      the belief goes to the room exactly as a push of it would ("push",
--      or the connection's first reading when none was known) and the log
--      says the push was missing; an equal one does nothing. A check left
--      unanswered ends the session as "stalled", and the next attempt goes
--      at once, without back-off, once until a connection holds FLAP_MS.
--   4. Any end or failure schedules the next attempt after
--      min(300, max(15, random(0, 2^n - 1))) seconds, n the failed attempts in
--      a row: Home Assistant's back-off (HA-CODE _connect_loop), never faster
--      than 15 s. A connection that held at least FLAP_MS (30 s) starts n
--      again; one that ends sooner counts as a failure (G7).
--   5. Pair-verify rejected (TLV authentication: the pairing was removed on
--      the box, B4) or another box answering (identity or signature, B6):
--      REJECTS_MAX (3) in a row stop reconnecting, keep the keys, fire Pairing
--      Needed and say so in Status; incomplete stored keys stop at once.
--      Reconnect Now or a new pairing starts again.
--   6. A room selecting the Apple TV while the driver waits to reconnect
--      makes it try at once (a passive signal, N4), so Wake On Room Select
--      can reach the box.
--
-- Pairing (B4, B5, B9, B11; one click, one attempt): the action asks mDNS,
-- fills Apple TV Box, and pairs with the box chosen there, else the paired one
-- (re-pairing), else the only one found; never "the only one" when another
-- was paired (B9). rpFl's pairing-disabled bit refuses with Status (Allow
-- Access). Pair-setup runs on its own connection (research 2.1); the PIN
-- comes through the Pairing PIN row, within PIN_WAIT_MS; on success the
-- credentials, the identity, the address and port are stored (atv/store.lua,
-- encrypted), the row is cleared, and the driver connects.
--
-- Choices (Room, Apple TV Source, Apple TV Box) are kept by id with the name
-- they had, in C4:PersistSetValue(app.CHOICES_KEY): DYNAMIC_LIST items are not
-- persisted, and a name alone would follow the wrong room after a rename.
--
-- DriverWorks calls, with the SDK file of each (API/ is
-- ~/c4-tools/reference/docs-driverworks-api/source/includes/, FUND/ the
-- fundamentals'):
--   C4:AddVariable(name, value, type, readonly, hidden)   API/36_variable/_1 (OnDriverInit only)
--   C4:SetVariable(name, value)          API/36_variable/_7 (not in OnDriverInit)
--   C4:FireEvent(name)                   API/7_event/_3 (from 2.8.0; driver.xml declares the names)
--   C4:UpdateProperty(name, value)       API/24_properties/_5
--   C4:UpdatePropertyList(name, list, value)   API/24_properties/_6; FUND/15_.../_2-DYNAMICLISTPROPERTIES.md
--   C4:GetDevicesByC4iName("roomdevice.c4i")   API/25_proxy/_4 documents a table of device ids; that
--                                        rooms answer as { [id] = name } is [verified: hardware, the Hue
--                                        project on OS 3.4.2; Snap One's lib.lua lists rooms that way]
--   C4:RoomGetId()                       API/22_miscellaneous/_33 (not in OnDriverInit)
--   C4:GetDeviceDisplayName(id)          API/32_serial_network_device/_6
--   C4:RegisterVariableListener(id, var), C4:UnregisterVariableListener(id, var)
--                                        API/36_variable/_10, _11; the first callback comes at once
--   OnWatchedVariableChanged(id, var, value)   API/36_variable/_9
--   C4:SendToDevice(room, cmd, params)   API/32_serial_network_device/_19. Its return value is not
--                                        documented: GET_WATCH_DEVICES answering the Watch list as
--                                        "<sources><source><id>..</id>..</sources>" was [verified:
--                                        hardware, OS 3.4.3, controller-probes K4]; SELECT_VIDEO_DEVICE
--                                        {deviceid} and ROOM_OFF are Snap One sample and library
--                                        practice [verified: hardware, K2, K3] (v1-design §5 departure)
--   C4:PersistGetValue(key), C4:PersistSetValue(key, table)   API/26.5_persistence/_3, _4 (a table is
--                                        a documented value kind)
--   C4:SetTimer(ms, fn), timer:Cancel()  API/34_timer/_1
--   C4:GetTime()                         API/34_timer/_2 (milliseconds since the epoch, OS 3.2.3)
--   TestCondition(name, params)          FUND/10_conditionals/_4 (a BOOL's VALUE is its true_text
--                                        or false_text)
-- os.date (Lua 5.1's standard library) dates Last Action [assumed: present in the sandbox, as the
-- owner's Hue drivers use it on the same controllers]; without it the line goes undated.

local default_log = require("common.log")

local app = {}

app.BACKOFF_MIN_S = 15          -- never faster (the owner's brief; HA's lower limit)
app.BACKOFF_MAX_S = 300         -- HA's upper limit
app.BACKOFF_EXP_MAX = 10        -- 2^10 - 1 > 300 already
app.FLAP_MS = 30000             -- G7: a connection shorter than this counts as a failure
-- Events the box pushes ahead of its Awake (#19; hardware T6: SupportedActions
-- and TopShelfItems at a remote wake).
app.EARLY_WAKE_EVENTS = { SupportedActions = true, TopShelfItems = true }
-- #42 (3b above): when the driver asks the box its state.
app.WAKE_CONFIRM_MS = 10000     -- our Wake's Awake is pushed ~5.2 s after it (room.lua C4_WAKE_WINDOW_MS)
app.ACTIVITY_GRACE_MS = 1500    -- an event with no power push this close asks the box
app.EARLY_WAKE_GRACE_MS = 6000  -- an early sign's Awake comes 3.8 to 4.0 s after it (#19)
app.REJECTS_MAX = 3             -- B4, B6
app.PIN_WAIT_MS = 300000        -- a pairing waits this long for the PIN
app.DISCOVERY_MS = 3000         -- the mDNS answer window (research 1.4)
app.CHOICES_KEY = "app.choices"
app.LIST_NONE = "None"
app.OWN_ROOM = "This device's room"
app.MAX_LABEL = 64
app.MAX_SOURCES = 64
app.MAX_LIST_TEXT = 65536
app.ID_MAX = 2147483647

-- The room variables followed [verified: API 36_variable/_12 for 1000; the
-- house room, K1, for every id]: 1030 too, so room.lua's media-scene guard
-- (EC4 R7) has its input.
app.ROOM_VARIABLES = { 1000, 1010, 1026, 1027, 1030 }

-- The variables, in the order they are added (FUND 14/_2: never reordered).
app.VARIABLES = {
	{ "POWER_STATE", "UNKNOWN", "STRING" },
	{ "AWAKE", "0", "BOOL" },
	{ "CONNECTED", "0", "BOOL" },
}

app.EVENTS = { LOST = "Connection Lost", PAIRING = "Pairing Needed" }

app.ACTIONS = { PAIR = "Pair With Apple TV", FORGET = "Forget Pairing", RECONNECT = "Reconnect Now" }

-- The properties this module handles (driver.lua registers each).
app.PROPERTIES = {
	"Apple TV Box", "Pairing PIN", "Address", "Room", "Apple TV Source", "Room Automation",
	"Switch From Another Source", "Room Off Delay (s)", "Sleep At Room Off", "Wake On Room Select",
	"Sleep After AirPlay (s)",
}

-- Composer property -> room.lua setting.
local SETTINGS = {
	["Room Automation"] = "automation",
	["Switch From Another Source"] = "switch_from_other",
	["Room Off Delay (s)"] = "room_off_delay_s",
	["Sleep At Room Off"] = "sleep_at_room_off",
	["Wake On Room Select"] = "wake_on_room_select",
	["Sleep After AirPlay (s)"] = "sleep_after_airplay_s",
}

local CLASS = { asleep = "off", awake = "on", screensaver = "on", idle = "on" }
local REJECTED = { authentication = true, identity = true, signature = true }

local PAIR_ERRORS = {
	wrong_pin = "wrong PIN",
	timeout = "the Apple TV stopped answering",
	disconnected = "the Apple TV closed the connection",
	authentication = "the Apple TV refused the pairing",
	max_peers = "the Apple TV has too many pairings: remove one in Settings, Remotes and Devices",
	max_tries = "the Apple TV refuses more tries for now",
	unavailable = "the Apple TV is pairing with something else",
	busy = "the Apple TV is pairing with something else",
	send_failed = "the connection failed",
}

local END_REASONS = {
	stalled = "the Apple TV stopped answering",
	bad_frame = "a damaged message from the Apple TV",
	send_failed = "a message could not be sent",
}

local CLOSE_REASONS = {
	peer_closed = "the Apple TV closed the connection",
	lost = "the connection dropped",
	refused = "the connection was refused",
	timeout = "no answer to the connection",
	connect_failed = "the connection failed",
}

local function nop() end

local function trim(value)
	return (tostring(value == nil and "" or value):match("^%s*(.-)%s*$"))
end

-- A name from another device or the network, fit for a row or a list item:
-- no control bytes, no comma (the list separator, API 24/_6), bounded.
local function label_text(value)
	local s = tostring(value == nil and "" or value):gsub("%c", ""):gsub(",", "\226\128\154")
	if #s > app.MAX_LABEL then
		s = s:sub(1, app.MAX_LABEL)
	end
	return s
end

local function whole(value)
	local n = tonumber(value)
	if n == nil or n ~= n or n < 1 or n > app.ID_MAX or n ~= math.floor(n) then
		return nil
	end
	return n
end

local function copy(t)
	local out = {}
	for k, v in pairs(t or {}) do
		out[k] = v
	end
	return out
end

local function hex(bytes)
	return (bytes:gsub(".", function(c) return string.format("%02x", c:byte()) end))
end

local function capitalized(word)
	word = tostring(word or ""):lower()
	return word:sub(1, 1):upper() .. word:sub(2)
end

local A = {}
A.__index = A

function app.new(opts)
	opts = opts or {}
	local self = setmetatable({}, A)
	self.c4_given = opts.c4
	self.props_given = opts.properties
	self.log = opts.log or default_log
	self.random = opts.random or math.random
	self.mod = {
		transport = opts.transport or require("atv.transport"),
		mdns = opts.mdns or require("atv.mdns"),
		companion = opts.companion or require("atv.companion"),
		room = opts.room or require("atv.room"),
		store = opts.store or require("atv.store"),
	}
	self.crypto = opts.crypto
	self.pair_opts = opts.pair_opts
	self.session_opts = opts.session_opts
	self.live = {}             -- armed timer handles
	self.vars = {}             -- variable name -> value last set
	self.boxes = {}            -- the Apple TVs the last answer window found
	self.box_by_label, self.room_by_label, self.source_by_label = {}, {}, {}
	self.choices = {}
	self.failures, self.rejects = 0, 0
	self.first_origin = "first"
	self.timers = {
		after = function(ms, fn) return self:after(ms, fn) end,
		cancel = function(handle) self:cancel(handle) end,
	}
	self.clock = function() return self:now() end
	return self
end

-- Plumbing -------------------------------------------------------------------------

function A:c4()
	return self.c4_given or rawget(_G, "C4")
end

function A:prop(name)
	local props = self.props_given or rawget(_G, "Properties") or {}
	return props[name]
end

function A:call(name, ...)
	local c4 = self:c4()
	local fn = c4 and c4[name]
	if type(fn) ~= "function" then
		return false, "no C4:" .. name
	end
	local ok, result = pcall(fn, c4, ...)
	if not ok then
		self.log.warn("C4:%s failed: %s", name, tostring(result))
	end
	return ok, result
end

function A:now()
	local ok, t = self:call("GetTime")
	return ok and tonumber(t) or 0
end

function A:row(name, value)
	self:call("UpdateProperty", name, tostring(value == nil and "" or value))
end

function A:list(name, items, value)
	self:call("UpdatePropertyList", name, table.concat(items, ","), value)
	self:row(name, value)
end

function A:after(ms, fn)
	ms = math.max(1, math.floor(tonumber(ms) or 1))
	local handle
	local ok, timer = self:call("SetTimer", ms, function()
		if handle then
			self.live[handle] = nil
		end
		if self.stopped then
			return
		end
		local fine, err = pcall(fn)
		if not fine then
			self.log.error("timer callback failed: %s", tostring(err))
		end
	end)
	if not ok or timer == nil then
		return { Cancel = nop }
	end
	handle = timer
	self.live[handle] = true
	return handle
end

function A:cancel(handle)
	if handle == nil then
		return
	end
	self.live[handle] = nil
	if type(handle) == "table" or type(handle) == "userdata" then
		pcall(function() handle:Cancel() end)
	end
end

function A:set_var(name, value)
	value = tostring(value)
	if self.vars[name] == value then
		return
	end
	self.vars[name] = value
	self:call("SetVariable", name, value)
	if name == "POWER_STATE" then
		self:row("Power", capitalized(value))
	end
end

function A:fire(name)
	self:call("FireEvent", name)
end

function A:last_action(text)
	local ok, stamp = pcall(function() return os.date("%Y-%m-%d %H:%M:%S") end)
	local line = (ok and type(stamp) == "string") and (stamp .. " " .. text) or text
	self.log.info("%s", text)
	self:row("Last Action", line)
end

-- Status: the connection's state, and what the dealer still has to choose.
function A:status(text)
	self.status_text = text
	self:show_status()
end

function A:show_status()
	local text = self.status_text or ""
	local hints = {}
	if self.room and self.room:snapshot().automation and not self.source_id then
		hints[#hints + 1] = "choose the Apple TV Source"
	end
	if self.room_gone then
		hints[#hints + 1] = "the chosen Room no longer exists"
	end
	if #hints > 0 then
		text = text .. " (" .. table.concat(hints, "; ") .. ")"
	end
	self:row("Status", text)
end

function A:box_name()
	return self.choices.found or "the Apple TV"
end

-- Choices --------------------------------------------------------------------------

function A:load_choices()
	local ok, value = self:call("PersistGetValue", app.CHOICES_KEY)
	local c = {}
	if ok and type(value) == "table" then
		if value.room == "own" or whole(value.room) then
			c.room = value.room == "own" and "own" or whole(value.room)
		end
		c.source = whole(value.source)
		for _, key in ipairs({ "room_name", "source_name", "box", "found" }) do
			if type(value[key]) == "string" and #value[key] <= 256 then
				c[key] = value[key]
			end
		end
	end
	c.room = c.room or "own"
	self.choices = c
end

function A:save_choices()
	self:call("PersistSetValue", app.CHOICES_KEY, copy(self.choices))
end

-- Lifecycle ------------------------------------------------------------------------

function A:init()
	for _, v in ipairs(app.VARIABLES) do
		self:call("AddVariable", v[1], v[2], v[3], true, false)
	end
end

function A:late_init()
	if self.stopped then
		return
	end
	if self.started then
		-- Late init again (DIT_UPDATING after DIT_STARTUP): refresh what Composer shows.
		self:settings()
		self:apply_room()
		self:box_list()
		return
	end
	self.started = true
	local store = self.mod.store.new({ c4 = self:c4(), log = self.log })
	self.store = store
	local _, problem = store:load()
	if problem then
		self:last_action("Some of the stored pairing was unreadable: " .. problem)
	end
	self:load_choices()
	self.room = self.mod.room.new({ actions = self:room_actions(), timers = self.timers, clock = self.clock,
		log = self.log })
	self:settings()
	self:row("Power", "Unknown")
	self:row("Apple TV Found", self.choices.found or "")
	if trim(self:prop("Pairing PIN")) ~= "" then
		self:row("Pairing PIN", "")
	end
	self:set_var("CONNECTED", "0")
	self:apply_room()
	if store:paired() then
		self:connect()
	else
		self:status("Not paired: run the action Pair With Apple TV")
		self:discover(nop)
	end
end

function A:destroy()
	if self.stopped then
		return
	end
	self.stopped = true
	self:stop_pairing()
	self:drop_link()
	if self.query and self.query.handle then
		pcall(function() self.query.handle:cancel() end)
	end
	self.query = nil
	self.airplay_query = nil
	pcall(self.mod.transport.stop)
	if self.room then
		self.room:stop()
	end
	self:unwatch()
	for handle in pairs(self.live) do
		self:cancel(handle)
	end
	self.live = {}
end

function A:redactor()
	return function(line)
		if self.store then
			if not self.redact_fn then
				self.redact_fn = self.store:redactor()
			end
			return self.redact_fn(line)
		end
		return self.mod.store.redact(line, {})
	end
end

function A:snapshot()
	local link = self.link
	return {
		started = self.started == true,
		stopped = self.stopped == true,
		connected = self.connected == true,
		phase = link and (link.ready and "ready" or link.phase) or (self.pairing and "pairing")
			or (self.halted and "halted") or (self.retry_timer and "waiting") or "idle",
		failures = self.failures,
		rejects = self.rejects,
		halted = self.halted,
		retry_s = self.retry_s,
		room_id = self.watched_room,
		source_id = self.source_id,
		boxes = #self.boxes,
		status = self.status_text,
	}
end

-- The room -------------------------------------------------------------------------

function A:room_actions()
	return {
		select_room = function() self:room_command("SELECT_VIDEO_DEVICE") end,
		room_off = function() self:room_command("ROOM_OFF") end,
		sleep_box = function() self:box_command("sleep") end,
		wake_box = function() self:box_command("wake") end,
		check_airplay = function() self:check_airplay() end,
		check_alive = function() self:check_alive() end,
		fire_event = function(name) self:fire(name) end,
		set_variable = function(name, value) self:set_var(name, value) end,
		last_action = function(text) self:last_action(text) end,
	}
end

-- Raises when it cannot send, so room.lua says "Could not ...".
function A:room_command(command)
	local room_id = self.watched_room
	if not room_id then
		error("no room")
	end
	local params = {}
	if command == "SELECT_VIDEO_DEVICE" then
		if not self.source_id then
			error("no Apple TV source")
		end
		params.deviceid = self.source_id
	end
	local c4 = self:c4()
	c4:SendToDevice(room_id, command, params)
end

function A:box_command(kind)
	local link = self.link
	if not (link and link.ready and link.session) then
		error("not connected to the Apple TV")
	end
	local _, err = link.session[kind](link.session, function(_, failure)
		if failure then
			self.log.warn("the Apple TV did not take %s: %s", kind, tostring(failure))
		end
	end)
	if err then
		error(err)
	end
	if kind == "wake" then
		self:expect_wake(link)
	end
end

-- #42 (a): no awake reading WAKE_CONFIRM_MS after our Wake: ask the box.
function A:expect_wake(link)
	self:cancel(link.wake_timer)
	link.wake_timer = self:after(app.WAKE_CONFIRM_MS, function()
		link.wake_timer = nil
		if self.link ~= link or link.class == "on" then
			return
		end
		self.log.info("the Apple TV reported no wake %d s after this driver woke it: asking its state",
			math.floor(app.WAKE_CONFIRM_MS / 1000))
		link.wake_check = true -- #52: an asleep answer means the Wake did not take
		self:check(link, "wake unconfirmed")
	end)
end

-- Ask the box its state (companion's check); what it answers comes through
-- on_power as how = "check" (deliver).
function A:check(link, reason)
	local s = link.session
	if not (s and type(s.check) == "function") then
		return
	end
	local ok, why = s:check(reason, function(_, err)
		if err ~= nil and err ~= "closed" and err ~= "pushed" then
			self.log.info("the Apple TV's state check (%s) got no state: %s", reason, tostring(err))
		end
	end)
	if not ok then
		self.log.debug("no state check (%s): %s", reason, tostring(why))
	end
end

function A:clear_link_timers(link)
	self:cancel(link.wake_timer)
	link.wake_timer = nil
	if link.activity then
		self:cancel(link.activity.timer)
		link.activity = nil
	end
end

function A:settings()
	local t = {}
	for property, key in pairs(SETTINGS) do
		local value = self:prop(property)
		if value ~= nil then
			t[key] = value
		end
	end
	self.room:on_settings(t)
end

-- { [id] = name } of the project's rooms, or {} when Director does not answer.
function A:rooms()
	local ok, t = self:call("GetDevicesByC4iName", "roomdevice.c4i")
	local out = {}
	if ok and type(t) == "table" then
		for id, name in pairs(t) do
			id = whole(id)
			if id then
				out[id] = type(name) == "string" and name or ""
			end
		end
	end
	return out
end

function A:own_room()
	local ok, id = self:call("RoomGetId")
	return ok and whole(id) or nil
end

-- Labels for ids, by name then id; a name twice (or one that collides with a
-- fixed item) gets its id. fmt names the id ("room %d").
local function labels(names, fmt, taken)
	local ids, count = {}, {}
	for id, name in pairs(names) do
		ids[#ids + 1] = id
		count[name] = (count[name] or 0) + 1
	end
	table.sort(ids, function(a, b)
		local na, nb = names[a]:lower(), names[b]:lower()
		if na ~= nb then
			return na < nb
		end
		return a < b
	end)
	local list, by_label, of_id = {}, {}, {}
	for _, id in ipairs(ids) do
		local label = label_text(names[id] ~= "" and names[id] or string.format(fmt, id))
		if count[names[id]] > 1 or taken[label] or by_label[label] then
			label = label .. " (" .. string.format(fmt, id) .. ")"
		end
		list[#list + 1] = label
		by_label[label] = id
		of_id[id] = label
	end
	return list, by_label, of_id
end

-- The Room list: this device's room first, then every room; the choice is
-- resolved to an id here, and the room watched when it changed.
function A:apply_room()
	local rooms = self:rooms()
	local own = self:own_room()
	local own_label = app.OWN_ROOM .. (own and rooms[own] and rooms[own] ~= ""
		and (" (" .. label_text(rooms[own]) .. ")") or "")
	local list, by_label, of_id = labels(rooms, "room %d", { [own_label] = true })
	table.insert(list, 1, own_label)
	by_label[own_label] = "own"
	local c = self.choices
	local value, room_id
	self.room_gone = nil
	if c.room == "own" then
		value, room_id = own_label, own
	elseif of_id[c.room] then
		value, room_id = of_id[c.room], c.room
	else
		value = label_text(string.format("%s (deleted room %d)", c.room_name or "a room", c.room))
		list[#list + 1] = value
		by_label[value] = c.room
		self.room_gone = true
	end
	self.room_by_label = by_label
	self:list("Room", list, value)
	if room_id ~= self.watched_room then
		self:watch(room_id)
	end
	self:source_list()
	self:show_status()
end

function A:unwatch()
	local old = self.watched_room
	if old then
		for _, var in ipairs(app.ROOM_VARIABLES) do
			self:call("UnregisterVariableListener", old, var)
		end
	end
	self.watched_room = nil
end

-- Unregister before register (API 36/_10's own example); the first callback
-- of each variable comes at once and is a baseline (room.lua).
function A:watch(room_id)
	self:unwatch()
	self.room:on_settings({ room_id = room_id or false })
	self.watched_room = room_id
	if not room_id then
		return
	end
	for _, var in ipairs(app.ROOM_VARIABLES) do
		self:call("UnregisterVariableListener", room_id, var)
		self:call("RegisterVariableListener", room_id, var)
	end
end

-- The room's Watch sources (GET_WATCH_DEVICES), as proxy ids.
function A:watch_sources(room_id)
	if not room_id then
		return {}
	end
	local ok, xml = self:call("SendToDevice", room_id, "GET_WATCH_DEVICES", {})
	local ids, seen = {}, {}
	if not ok or type(xml) ~= "string" then
		return ids
	end
	for id in xml:sub(1, app.MAX_LIST_TEXT):gmatch("<id>%s*(%d+)%s*</id>") do
		id = whole(id)
		if id and not seen[id] and #ids < app.MAX_SOURCES then
			seen[id] = true
			ids[#ids + 1] = id
		end
	end
	return ids
end

function A:source_list()
	local names = {}
	for _, id in ipairs(self:watch_sources(self.watched_room)) do
		local ok, name = self:call("GetDeviceDisplayName", id)
		names[id] = (ok and type(name) == "string") and name or ""
	end
	local list, by_label, of_id = labels(names, "device %d", { [app.LIST_NONE] = true })
	table.insert(list, 1, app.LIST_NONE)
	by_label[app.LIST_NONE] = false
	local c = self.choices
	local value = app.LIST_NONE
	if c.source then
		value = of_id[c.source]
		if not value then
			value = label_text(string.format("%s (not a Watch source of this room)", c.source_name or
				("device " .. c.source)))
			list[#list + 1] = value
			by_label[value] = c.source
		end
	end
	self.source_by_label = by_label
	self:list("Apple TV Source", list, value)
	if self.source_id ~= c.source then
		self.source_id = c.source
		self.room:on_settings({ proxy_id = c.source or false })
	end
end

function A:watched(device, var, value)
	if not self.started or self.stopped then
		return
	end
	device = tonumber(device)
	if device == nil or device ~= self.watched_room then
		return
	end
	self.room:on_room_variable(tonumber(var) or var, value)
	-- N4: Control4 selecting the Apple TV is a passive signal to try now.
	if tonumber(var) == 1000 and self.source_id and whole(value) == self.source_id and self.retry_timer
		and not self.link then
		self.log.info("the room selected the Apple TV: connecting now")
		self:cancel_retry()
		self:connect()
	end
end

-- Discovery ------------------------------------------------------------------------

-- One mDNS window at a time; a second caller waits for the same answers.
function A:discover(cb)
	if self.airplay_query then
		-- Discovery wins the one mDNS window; the AirPlay rule asks again at the next event.
		local q = self.airplay_query
		self.airplay_query = nil
		pcall(function() q.handle:cancel() end)
	end
	if self.query then
		table.insert(self.query.waiting, cb)
		return
	end
	local q = { waiting = { cb } }
	self.query = q
	local function finish(entries, err)
		if self.query ~= q then
			return
		end
		self.query = nil
		if entries then
			self:found(entries)
		end
		for _, fn in ipairs(q.waiting) do
			fn(entries, err)
		end
	end
	local handle, err = self.mod.transport.mdns_query({
		on_done = function(entries) finish(entries) end,
	}, app.DISCOVERY_MS)
	if not handle then
		self.log.warn("could not ask the network for Apple TVs: %s", tostring(err))
		finish(nil, err)
		return
	end
	q.handle = handle
end

-- #68: one question for the paired box's AirPlay record; its answer goes to the
-- room as "session" (bit 0x20000 set), "none", or nil (no answer, or the
-- question could not go out). One at a time; never while discovery runs.
-- #76 (roomsim): before a timed sleep (after AirPlay, the stage reset) the room asks the box for its
-- state: on a half-dead session it cannot see an app opened or a cast started, so the sleep goes out
-- only on an answer; no answer ends the session (a check's rule) and the reconnect drops the rule.
function A:check_alive()
	local link = self.link
	if not (link and link.ready and link.session) then
		self.room:on_alive_check(false)
		return
	end
	local ok = link.session:check("before a timed sleep", function(name)
		if self.link == link then
			self.room:on_alive_check(name ~= nil)
		end
	end)
	if not ok then
		self.room:on_alive_check(false)
	end
end

function A:check_airplay()
	if self.airplay_query or self.query or self.stopped then return end
	local identity = self.store:record().identity
	if type(identity) ~= "string" or identity == "" then return end
	local mdns = self.mod.mdns
	local q = {}
	local function finish(entry, early)
		if self.airplay_query ~= q then return end
		self.airplay_query = nil
		if early and q.handle then
			-- The box answered: the window ends now, so discovery or the next check is not "busy".
			pcall(function() q.handle:cancel() end)
		end
		local state = entry and (mdns.airplay_session(entry) and "session" or "none") or nil
		self.log.debug("AirPlay check: %s", tostring(state or "no answer"))
		self.room:on_airplay(state)
	end
	local handle, err = self.mod.transport.mdns_query({
		on_answer = function(entries)
			local entry = mdns.find(entries, identity)
			if entry then finish(entry, true) end
		end,
		on_done = function(entries) finish(entries and mdns.find(entries, identity)) end,
	}, app.DISCOVERY_MS, mdns.AIRPLAY_SERVICE)
	if not handle then
		self.log.debug("AirPlay check not sent: %s", tostring(err))
		return
	end
	q.handle = handle
	self.airplay_query = q
end

-- The Apple TVs of an answer window: an identity, a real port, a LAN address.
function A:found(entries)
	local boxes, seen = {}, {}
	for _, e in ipairs(entries) do
		if type(e) == "table" and type(e.id) == "string" and (tonumber(e.port) or 0) > 0
			and self.mod.mdns.lan_address(e.address) and not seen[e.id:lower()] then
			seen[e.id:lower()] = true
			boxes[#boxes + 1] = e
		end
	end
	self.boxes = boxes
	self:box_list()
end

-- "Room A (AppleTV14‚1 at 10.0.2.180)": no plain comma, which separates list items.
local function box_label(e)
	local name = label_text(e.name ~= nil and e.name ~= "" and e.name or "Apple TV")
	local where = (e.model and (label_text(e.model) .. " at ") or "") .. label_text(e.address)
	return name .. " (" .. where .. ")"
end

local function find_box(boxes, id)
	if type(id) ~= "string" then
		return nil
	end
	for _, e in ipairs(boxes) do
		if e.id:lower() == id:lower() then
			return e
		end
	end
	return nil
end

function A:box_list()
	if not self.started then
		return
	end
	local list, by_label = { app.LIST_NONE }, { [app.LIST_NONE] = false }
	local value = app.LIST_NONE
	local rec = self.store and self.store:record() or {}
	local want = self.choices.box or (rec.credentials and rec.identity) or nil
	for _, e in ipairs(self.boxes) do
		local label = box_label(e)
		if not by_label[label] then
			list[#list + 1] = label
			by_label[label] = e.id
			if want and e.id:lower() == want:lower() then
				value = label
			end
		end
	end
	self.box_by_label = by_label
	self:list("Apple TV Box", list, value)
end

-- The connection -------------------------------------------------------------------

function A:crypto_ok()
	if self.crypto_state == nil then
		local crypto = self.crypto or require("atv.crypto")
		local ok, result, err = pcall(crypto.self_test)
		if ok and result then
			self.crypto_state = true
		else
			self.crypto_state = false
			self.crypto_error = tostring(ok and err or result)
		end
	end
	if not self.crypto_state then
		self.halted = "crypto"
		self:status("This controller failed the driver's crypto self-test (" .. self.crypto_error
			.. "): it cannot talk to the Apple TV")
	end
	return self.crypto_state
end

function A:cancel_retry()
	if self.retry_timer then
		self:cancel(self.retry_timer)
		self.retry_timer = nil
	end
	self.retry_s = nil
end

-- The next attempt, after Home Assistant's back-off.
function A:retry(why)
	if self.stopped or self.halted or self.pairing then
		return
	end
	self:cancel_retry()
	self.failures = self.failures + 1
	local top = math.floor(2 ^ math.min(self.failures, app.BACKOFF_EXP_MAX)) - 1
	local s = tonumber(self.random(0, top)) or app.BACKOFF_MIN_S
	s = math.floor(math.min(app.BACKOFF_MAX_S, math.max(app.BACKOFF_MIN_S, s)))
	self.retry_s = s
	self:status(string.format("Not connected (%s): trying again in %d s", why, s))
	self.retry_timer = self:after(s * 1000, function()
		self.retry_timer, self.retry_s = nil, nil
		self:connect()
	end)
end

-- Stop the current connection (ours to stop: no Connection Lost event).
function A:drop_link()
	self:cancel_retry()
	local link = self.link
	self.link = nil
	if link then
		self:clear_link_timers(link)
		if link.session then
			pcall(link.session.close, link.session)
		elseif link.t then
			pcall(link.t.close, link.t, false)
		end
		if self.room and not self.stopped then
			self.room:on_power(nil, "lost")
		end
	end
	if self.connected then
		self.connected = false
		if not self.stopped then
			self:set_var("CONNECTED", "0")
		end
	end
end

-- The address when mDNS did not find the box: the Address row, else the cache.
function A:fallback(rec)
	local text = trim(self:prop("Address"))
	if text ~= "" then
		local host, port = text:match("^([%w%.%-]+):(%d+)$")
		host = host or (text:match("^[%w%.%-]+$") and text)
		port = whole(port) or rec.port
		if host and port then
			return host, port, "the Address property"
		end
	end
	if rec.address and rec.port then
		return rec.address, rec.port, "its last known address"
	end
	return nil
end

function A:connect(known)
	if self.stopped or not self.started or self.pairing or self.halted or self.link then
		return
	end
	self:cancel_retry()
	local rec = self.store:record()
	if not self.store:paired() then
		self:status("Not paired: run the action Pair With Apple TV")
		return
	end
	if not self:crypto_ok() then
		return
	end
	local link = { phase = "discover" }
	self.link = link
	if known then
		return self:dial(link, known.address, known.port)
	end
	self:status("Looking for " .. self:box_name() .. " on the network")
	self:discover(function(entries)
		if self.link ~= link then
			return
		end
		local mdns = self.mod.mdns
		local entry = entries and rec.identity and mdns.find(entries, rec.identity)
		if entry then
			link.entry = entry
			if entry.address ~= rec.address or entry.port ~= rec.port then
				local ok, why = self.store:save({ address = entry.address, port = entry.port })
				if ok == nil then
					self.log.warn("could not store the Apple TV's address: %s", tostring(why))
				end
			end
			return self:dial(link, entry.address, entry.port)
		end
		if entries and rec.identity then
			for _, e in ipairs(entries) do
				if e.sleep_proxy and type(e.id) == "string" and e.id:lower() == rec.identity:lower() then
					-- N5: a packet to a proxied box wakes it; ask again later instead.
					self.link = nil
					return self:retry("a sleep proxy answers for the Apple TV, which is in deep sleep")
				end
			end
		end
		local address, port, how = self:fallback(rec)
		if address then
			self.log.info("the Apple TV did not answer mDNS: trying %s", how)
			return self:dial(link, address, port)
		end
		self.link = nil
		self:retry(self:box_name() .. " was not found on the network")
	end)
end

function A:dial(link, address, port)
	link.phase, link.address, link.port = "tcp", address, port
	self:status(string.format("Connecting to %s at %s", self:box_name(), tostring(address)))
	local t, err = self.mod.transport.tcp(address, port, {
		on_connect = function(tt)
			if self.link == link then
				self:start_session(link, tt)
			end
		end,
		on_bytes = function(bytes)
			if self.link == link and link.session then
				link.session:on_bytes(bytes)
			end
		end,
		on_closed = function(reason)
			if self.link ~= link then
				return
			end
			if link.session then
				link.session:on_closed(reason)
			else
				self.link = nil
				self:retry(CLOSE_REASONS[reason] or tostring(reason))
			end
		end,
	})
	if not t then
		if self.link == link then
			self.link = nil
			self:retry("could not connect: " .. tostring(err))
		end
		return
	end
	link.t = t
end

function A:start_session(link, t)
	local rec = self.store:record()
	local opts = { timers = self.timers, clock = self.clock, log = self.log, rp_id = rec.credentials.rp_id }
	for k, v in pairs(self.session_opts or {}) do
		opts[k] = v
	end
	local s = self.mod.companion.new(t, rec.credentials, opts)
	link.session, link.phase, link.origin = s, "verify", self.first_origin
	link.mcf = nil -- the last _iMC flags this session pushed
	s:on_power(function(name, _, how) self:power(link, name, how) end)
	s:on_ready(function(info) self:ready(link, info) end)
	s:on_end(function(reason, detail) self:ended(link, reason, detail) end)
	s:on_event(function(name, content) self:box_event(link, name, content) end)
	s:start()
end

-- Any other event the box pushes: logged; an early sign of a wake goes to the
-- room only while this connection's last reading shows the box asleep (#19);
-- any event while the box is not known awake may ask its state (#42 (b)).
-- An _iMC whose flags did not change is a re-push, not a use: the box re-sends it, unchanged, to every
-- connected client whenever any client subscribes to it, as the stock driver does when it reconnects
-- after a controller reboot (capture 2026-12-14).
function A:box_event(link, name, content)
	self.log.debug("Apple TV event %s", tostring(name))
	local again = false
	if name == "_iMC" then
		local flags = type(content) == "table" and content._mcF or nil
		again = link.mcf == nil or flags == link.mcf
		link.mcf = flags
	end
	if self.link ~= link or not link.ready then
		return
	end
	if link.reading and link.class == "off" and app.EARLY_WAKE_EVENTS[name] then
		self.room:on_power("awake", "early")
	end
	self.room:on_box_event(name, again)
	if self.link == link and link.class ~= "on" then
		self:activity(link, name)
	end
end

-- #42 (b): an event while the box shows asleep or unknown asks its state
-- after a grace, unless a power push comes meanwhile (deliver drops the
-- timer) or came just before it (the pushes flow: a sleep's own burst).
function A:activity(link, name)
	local now = self:now()
	if link.push_at and now - link.push_at < app.ACTIVITY_GRACE_MS then
		return
	end
	local grace = app.EARLY_WAKE_EVENTS[name] and app.EARLY_WAKE_GRACE_MS or app.ACTIVITY_GRACE_MS
	local pending = link.activity
	if pending then
		if pending.due <= now + grace then
			return
		end
		self:cancel(pending.timer)
	end
	local entry = { due = now + grace }
	entry.timer = self:after(grace, function()
		if link.activity ~= entry then
			return
		end
		link.activity = nil
		if self.link ~= link or link.class == "on" then
			return
		end
		self.log.info("the Apple TV sent %s while it shows %s and pushed no power state: asking its state",
			tostring(name), link.class == "off" and "asleep" or "no known state")
		self:check(link, "activity while asleep")
	end)
	link.activity = entry
end

-- Readings that come before the connect sequence is done (the box pushes its
-- state right after _systemInfo, hardware T4) wait for on_ready, so whatever
-- the room does about them (a wake it asked for, C2) finds a session that
-- takes commands.
function A:power(link, name, how)
	if self.link ~= link then
		return
	end
	if not link.ready then
		link.held = link.held or {}
		link.held[#link.held + 1] = { name, how }
		return
	end
	self:deliver(link, name, how)
end

local BELIEF = { on = "awake", off = "asleep" }

function A:deliver(link, name, how)
	local class = CLASS[name]
	-- #42: any reading ends the wait for one; an awake one confirms a Wake.
	if link.activity then
		self:cancel(link.activity.timer)
		link.activity = nil
	end
	if how == "push" then
		link.push_at = self:now()
	end
	if class == "on" and link.wake_timer then
		self:cancel(link.wake_timer)
		link.wake_timer = nil
	end
	if how == "check" then
		if not class then
			self.log.debug("the Apple TV's state check gave no known state (%s)", tostring(name))
			return
		end
		local after_wake = link.wake_check
		link.wake_check = nil
		if link.reading and class == link.class then
			self.log.debug("the Apple TV's state check agrees: %s", name)
			if after_wake and class == "off" and self.room then
				self.room:wake_not_done()
			end
			return
		end
		self.log.warn("the Apple TV did not push its power state: a check found it %s (believed %s); taken as"
			.. " its push", name, BELIEF[link.class] or "unknown")
		how = "push"
	end
	local origin
	if not link.reading then
		origin = link.origin
		if class then
			link.reading = true
			self.first_origin = "reconnect"
		end
	elseif how == "probe" and class and class ~= link.class then
		-- #76: a missed push, found within one 15 s probe (asleep too): taken as the box's push, as a
		-- state check's is, so a wake the box did not push still turns the room on.
		self.log.warn("the Apple TV did not push its power state: a liveness check found it %s (believed %s);"
			.. " taken as its push", name, BELIEF[link.class] or "unknown")
		origin = "push"
	else
		origin = "push"
	end
	if class then
		link.class = class
	end
	self.room:on_power(name, origin)
end

function A:ready(link, info)
	if self.link ~= link then
		return
	end
	link.ready, link.phase, link.ready_at = true, "ready", self:now()
	self.rejects = 0
	self.connected = true
	self:set_var("CONNECTED", "1")
	local e = link.entry
	if e then
		local found = box_label(e)
		if found ~= self.choices.found then
			self.choices.found = found
			self:save_choices()
			self:row("Apple TV Found", found)
		end
	end
	if info and info.probing == false then
		self.log.info("the Apple TV does not answer FetchAttentionState: no liveness checks on this connection")
	end
	self:status("Connected to " .. self:box_name())
	local held = link.held or {}
	link.held = nil
	for _, r in ipairs(held) do
		if self.link ~= link then
			return
		end
		self:deliver(link, r[1], r[2])
	end
end

function A:ended(link, reason, detail)
	if self.link ~= link then
		return
	end
	self.link = nil
	self:clear_link_timers(link)
	local was_ready = link.ready
	self.room:on_power(nil, "lost")
	if self.connected then
		self.connected = false
		self:set_var("CONNECTED", "0")
	end
	local why
	local by_check = reason == "stalled" and detail == "check"
	if reason == "disconnected" then
		why = CLOSE_REASONS[detail] or "the connection ended"
	elseif reason == "timeout" or reason == "refused" then
		why = string.format("the Apple TV %s %s", reason == "timeout" and "did not answer" or "refused",
			tostring(detail))
	elseif by_check then
		why = "the Apple TV did not answer a check of its state"
	else
		why = END_REASONS[reason] or tostring(reason)
	end
	if was_ready then
		self:fire(app.EVENTS.LOST)
		self:last_action("Connection to the Apple TV lost: " .. why)
		if self:now() - (link.ready_at or 0) >= app.FLAP_MS then
			self.failures = 0
			self.quick_used = nil
		end
	end
	if reason == "verify_failed" then
		return self:rejected(link, detail)
	end
	if by_check and not self.quick_used and not (self.stopped or self.halted or self.pairing) then
		-- #42: a session that answers nothing is replaced at once, once.
		self.quick_used = true
		self.log.info("reconnecting to the Apple TV at once: it did not answer a check of its state")
		return self:connect()
	end
	self:retry(why)
end

function A:halt(text)
	self.halted = text
	self:cancel_retry()
	self:status(text)
	self:last_action(text)
	self:fire(app.EVENTS.PAIRING)
end

function A:rejected(link, detail)
	if detail == "credentials" then
		return self:halt("The stored pairing is incomplete: run Pair With Apple TV")
	end
	if not REJECTED[detail] then
		return self:retry("pair-verify failed (" .. tostring(detail) .. ")")
	end
	self.rejects = self.rejects + 1
	local text
	if detail == "authentication" then
		text = "The Apple TV refused this driver's pairing (removed on the Apple TV?)"
	else
		text = "A different Apple TV answers at " .. tostring(link.address)
	end
	if self.rejects >= app.REJECTS_MAX then
		return self:halt(text .. ": run Pair With Apple TV again, or Reconnect Now")
	end
	self:retry(string.format("%s, %d of %d", text, self.rejects, app.REJECTS_MAX))
end

-- Pairing --------------------------------------------------------------------------

function A:stop_pairing()
	local p = self.pairing
	self.pairing = nil
	if not p then
		return
	end
	self:cancel(p.pin_timer)
	if p.pairer then
		pcall(p.pairer.cancel, p.pairer)
	elseif p.t then
		pcall(p.t.close, p.t, false)
	end
end

function A:pair_target()
	local chosen = self.choices.box
	if chosen then
		local e = find_box(self.boxes, chosen)
		if e then
			return e
		end
		return nil, "The Apple TV chosen in Apple TV Box was not found on the network: choose another, or None"
	end
	local rec = self.store:record()
	if rec.credentials and rec.identity then
		local e = find_box(self.boxes, rec.identity)
		if e then
			return e
		end
		return nil, "The paired Apple TV was not found on the network; to pair with another, choose it in Apple TV Box"
	end
	if #self.boxes == 1 then
		return self.boxes[1]
	end
	if #self.boxes == 0 then
		return nil, "No Apple TV found on the network"
	end
	return nil, string.format("%d Apple TVs found: choose one in Apple TV Box", #self.boxes)
end

function A:pair()
	self:stop_pairing()
	self:drop_link()
	self.halted = self.halted == "crypto" and "crypto" or nil
	if not self:crypto_ok() then
		return
	end
	local p = {}
	self.pairing = p
	self:status("Looking for Apple TVs on the network")
	self:row("Pairing PIN", "")
	self:discover(function(entries, err)
		if self.pairing ~= p then
			return
		end
		if not entries then
			return self:pair_failed(p, "could not ask the network for Apple TVs (" .. tostring(err) .. ")")
		end
		local target, why = self:pair_target()
		if not target then
			return self:pair_failed(p, why)
		end
		local name = box_label(target)
		if self.mod.mdns.pairing_disabled(target) then
			return self:pair_failed(p, name .. " does not allow pairing: on the Apple TV, set Settings, AirPlay and"
				.. " HomeKit, Allow Access to Everyone on the Same Network")
		end
		p.target, p.name = target, name
		self:status("Connecting to " .. name .. " to pair")
		local t, terr = self.mod.transport.tcp(target.address, target.port, {
			on_connect = function(tt)
				if self.pairing == p then
					self:pair_connected(p, tt)
				else
					tt:close(false)
				end
			end,
			on_bytes = function(bytes)
				if self.pairing == p and p.pairer then
					p.pairer:on_bytes(bytes)
				end
			end,
			on_closed = function(reason)
				if self.pairing ~= p then
					return
				end
				if p.pairer then
					p.pairer:on_closed(reason)
				else
					self:pair_failed(p, "could not connect to " .. name .. " (" .. (CLOSE_REASONS[reason] or
						tostring(reason)) .. ")")
				end
			end,
		})
		if not t then
			return self:pair_failed(p, "could not connect to " .. name .. " (" .. tostring(terr) .. ")")
		end
		p.t = t
	end)
end

function A:pair_connected(p, t)
	local opts = { timers = self.timers, clock = self.clock, log = self.log }
	for k, v in pairs(self.pair_opts or {}) do
		opts[k] = v
	end
	local pairer = self.mod.companion.pair(t, function(cb) self:pin_wanted(p, cb) end, opts)
	p.pairer = pairer
	pairer:on_done(function(credentials) self:paired(p, credentials) end)
	pairer:on_error(function(reason, info) self:pair_error(p, reason, info) end)
	self:status("Pairing with " .. p.name .. ": the Apple TV should show a PIN")
	pairer:start()
end

function A:pin_wanted(p, cb)
	if self.pairing ~= p then
		return
	end
	p.pin_cb = cb
	self:cancel(p.pin_timer)
	p.pin_timer = self:after(app.PIN_WAIT_MS, function()
		if self.pairing == p then
			p.why = "no PIN was entered within " .. math.floor(app.PIN_WAIT_MS / 60000) .. " min"
			p.pairer:cancel()
		end
	end)
	self:status("Type the PIN that " .. p.name .. " shows into Pairing PIN, and click Set")
end

function A:pin(value)
	local pin = trim(value)
	if pin == "" then
		return
	end
	local p = self.pairing
	if not (p and p.pin_cb) then
		self:row("Pairing PIN", "")
		self:last_action("Pairing PIN ignored: no pairing is waiting for one (run Pair With Apple TV first)")
		return
	end
	local ok, err = p.pin_cb(pin)
	if ok then
		p.pin_cb = nil
		self:cancel(p.pin_timer)
		p.pin_timer = nil
		self:status("Checking the PIN with " .. p.name)
	elseif err == "bad_pin" then
		self:row("Pairing PIN", "")
		self:status("The PIN is the four digits the Apple TV shows: type them into Pairing PIN again")
	end
end

function A:pair_error(p, reason, info)
	if self.pairing ~= p then
		return
	end
	local text = PAIR_ERRORS[reason]
	if reason == "backoff" then
		local s = info and tonumber(info.backoff)
		text = "the Apple TV asks to wait" .. (s and (" " .. math.floor(s) .. " s") or "") .. " before pairing again"
	elseif reason == "cancelled" then
		text = p.why or "cancelled"
	elseif (reason == "wrong_pin" or reason == "proof") and info and info.short_b then
		-- #24: this pairing drew the rare value the two SRP conventions hash
		-- differently; the next pairing almost surely draws another.
		text = "the pairing did not complete (a rare mismatch, not necessarily the PIN): run Pair With"
			.. " Apple TV once more"
	end
	self:pair_failed(p, text or ("pairing failed (" .. tostring(reason) .. ")"))
end

-- The pairing ended without a result; connecting resumes with the old pairing.
function A:pair_failed(p, text)
	if self.pairing ~= p or self.stopped then
		return
	end
	self.pairing = nil
	self:cancel(p.pin_timer)
	if p.pairer then
		pcall(p.pairer.cancel, p.pairer)
	elseif p.t then
		pcall(p.t.close, p.t, false)
	end
	self:row("Pairing PIN", "")
	local line = "Pairing failed: " .. text
	self:last_action(line)
	if self.store:paired() then
		self:connect()
	else
		self:status(line .. "; run Pair With Apple TV again")
	end
end

function A:new_rp_id(old)
	if type(old) == "string" and old:match("^%x+$") and #old == 12 then
		return old
	end
	local crypto = self.crypto or require("atv.crypto")
	local bytes = crypto.random(6)
	if type(bytes) ~= "string" or #bytes ~= 6 then
		return nil
	end
	return hex(bytes)
end

function A:paired(p, credentials)
	if self.pairing ~= p then
		return
	end
	self.pairing = nil
	self:cancel(p.pin_timer)
	local target = p.target
	local old = self.store:record().credentials
	local c = copy(credentials)
	c.atv_info = nil
	-- N12: _i is drawn once per installation and kept with the keys.
	c.rp_id = self:new_rp_id(old and old.rp_id)
	local ok, why = self.store:save({ credentials = c, identity = target.id, address = target.address,
		port = target.port })
	self:row("Pairing PIN", "")
	if ok == nil then
		local text = "Paired with " .. p.name .. ", but the pairing could not be stored (" .. tostring(why) .. ")"
		self:last_action(text)
		self:status(text .. ": run Pair With Apple TV again")
		return
	end
	self.choices.found = p.name
	self:save_choices()
	self:row("Apple TV Found", p.name)
	self:last_action("Paired with " .. p.name)
	self.first_origin = "first"
	self.failures, self.rejects, self.halted = 0, 0, nil
	self:box_list()
	self:connect({ address = target.address, port = target.port })
	if self.link then
		self.link.entry = target
	end
end

function A:forget()
	self:stop_pairing()
	self:drop_link()
	self.store:clear()
	self.choices.found = nil
	self:save_choices()
	self.halted = self.halted == "crypto" and "crypto" or nil
	self.failures, self.rejects, self.first_origin = 0, 0, "first"
	self:row("Apple TV Found", "")
	self:row("Pairing PIN", "")
	self:box_list()
	self:last_action("Forgot the pairing; on the Apple TV, also remove Control4 Companion in Settings, Remotes"
		.. " and Devices")
	self:status("Not paired: run the action Pair With Apple TV")
end

function A:reconnect_now()
	if self.pairing then
		self:last_action("Reconnect Now ignored: a pairing is running")
		return
	end
	if not self.store:paired() then
		self:status("Not paired: run the action Pair With Apple TV")
		return
	end
	self:drop_link()
	self.halted = self.halted == "crypto" and "crypto" or nil
	self.failures, self.rejects, self.quick_used = 0, 0, nil
	self:last_action("Reconnecting to the Apple TV (Reconnect Now)")
	self:connect()
end

-- Entry points ---------------------------------------------------------------------

function A:action(name)
	if not self.started or self.stopped then
		return
	end
	if name == app.ACTIONS.PAIR then
		self:pair()
	elseif name == app.ACTIONS.FORGET then
		self:forget()
	elseif name == app.ACTIONS.RECONNECT then
		self:reconnect_now()
	end
end

function A:property(name, value)
	if not self.started or self.stopped then
		return
	end
	value = value == nil and "" or tostring(value)
	if SETTINGS[name] then
		self.room:on_settings({ [SETTINGS[name]] = value })
		self:show_status()
	elseif name == "Pairing PIN" then
		self:pin(value)
	elseif name == "Room" then
		local choice = self.room_by_label[value]
		if choice ~= nil then
			local rooms = self:rooms()
			self.choices.room = choice
			self.choices.room_name = choice ~= "own" and rooms[choice] or nil
			self:save_choices()
		end
		self:apply_room()
	elseif name == "Apple TV Source" then
		local choice = self.source_by_label[value]
		if choice ~= nil then
			self.choices.source = choice or nil
			local ok, display = false, nil
			if choice then
				ok, display = self:call("GetDeviceDisplayName", choice)
			end
			self.choices.source_name = ok and type(display) == "string" and display or nil
			self:save_choices()
		end
		self:source_list()
		self:show_status()
	elseif name == "Apple TV Box" then
		local choice = self.box_by_label[value]
		if choice ~= nil then
			self.choices.box = choice or nil
			self:save_choices()
		end
	elseif name == "Address" then
		if self.retry_timer and not self.link and not self.pairing then
			self:cancel_retry()
			self:connect()
		end
	end
end

-- BOOL conditionals: VALUE is the true_text ("True") or the false_text.
function A:test_condition(name, params)
	local state
	if name == "BOOL_AWAKE" then
		state = self.room ~= nil and self.connected == true and CLASS[self.room:snapshot().power] == "on"
	elseif name == "BOOL_CONNECTED" then
		state = self.connected == true
	else
		return false
	end
	local value = type(params) == "table" and params.VALUE
	if type(value) == "string" and value:lower() == "false" then
		return not state
	end
	return state
end

return app
