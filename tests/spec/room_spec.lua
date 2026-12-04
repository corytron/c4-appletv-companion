-- atv/room.lua: the room logic of docs/v1-design.md §1 item 4 and §3.5, under
-- the owner's decisions of docs/design.md §4. Every case names its row:
-- docs/edge-cases-control4.md (R*, S*, C*, L*, D*, F*, §n) and
-- docs/edge-cases-appletv.md (G*, P*, N*). Placeholders of
-- docs/scaffold-design.md §2: the stock Apple TV's proxy 9002, the room 9100;
-- 9301 another source (EC4's invented Xbox).
package.path = "src/?.lua;src/appletv_companion/?.lua;" .. package.path
local room = require("atv.room")

local PROXY, OTHER, ROOM = 9002, 9301, 9100
local E = room.EVENTS

-- A fake clock and timers, and actions that record what they are asked.
-- With h.director true (the default) the room follows select_room and
-- room_off inside the call, as Director's variables follow within ~40 ms on
-- the house (K2, K3); false leaves the room as it is (a command that does not
-- land).
local function harness(settings)
	local h = { now = 0, queue = {}, seq = 0, calls = {}, events = {}, vars = {}, var_sets = 0, said = {},
		director = true, logged = {} }
	local function call(name)
		return function() h.calls[#h.calls + 1] = name end
	end
	local actions = {
		select_room = function()
			h.calls[#h.calls + 1] = "select_room"
			if h.director then h.r:on_room_variable(1000, tostring(PROXY)) end
		end,
		room_off = function()
			h.calls[#h.calls + 1] = "room_off"
			if h.director then h.r:on_room_variable(1000, "0") end
		end,
		sleep_box = call("sleep_box"),
		wake_box = call("wake_box"),
		fire_event = function(name) h.events[#h.events + 1] = name end,
		set_variable = function(name, value)
			h.vars[name] = value
			h.var_sets = h.var_sets + 1
		end,
		last_action = function(text) h.said[#h.said + 1] = text end,
	}
	local timers = {
		after = function(ms, fn)
			h.seq = h.seq + 1
			local t = { due = h.now + ms, fn = fn, seq = h.seq }
			h.queue[#h.queue + 1] = t
			return t
		end,
		cancel = function(t) t.cancelled = true end,
	}
	local log = {
		debug = function() end,
		info = function() end,
		warn = function(fmt, ...) h.logged[#h.logged + 1] = string.format(fmt, ...) end,
	}
	h.r = room.new({ actions = actions, timers = timers, clock = function() return h.now end, log = log })
	function h.advance(ms)
		local target = h.now + ms
		while true do
			local best, at
			for i, t in ipairs(h.queue) do
				if not t.cancelled and t.due <= target and (best == nil or t.due < best.due
					or (t.due == best.due and t.seq < best.seq)) then
					best, at = t, i
				end
			end
			if not best then break end
			table.remove(h.queue, at)
			h.now = best.due
			best.fn()
		end
		h.now = target
	end
	function h.power(state, origin)
		return h.r:on_power(state, origin or "push")
	end
	function h.room(value)
		return h.r:on_room_variable(1000, tostring(value))
	end
	function h.last()
		return h.said[#h.said] or ""
	end
	function h.clear()
		h.calls, h.events, h.said = {}, {}, {}
	end
	function h.pending()
		return h.r:snapshot().pending
	end
	h.r:on_settings(settings or {})
	return h
end

local function merged(a, b)
	local t = {}
	for k, v in pairs(a) do t[k] = v end
	for k, v in pairs(b or {}) do t[k] = v end
	return t
end

-- Configured and running: Room Automation On, the proxy and the room set, the
-- room's baseline and the box's first reading taken, past CONNECT_QUIET_MS.
local function ready(opts)
	opts = opts or {}
	local h = harness(merged({ automation = true, proxy_id = PROXY, room_id = ROOM }, opts.settings))
	h.room(opts.room or 0)
	h.power(opts.box or "asleep", "first")
	h.advance(room.CONNECT_QUIET_MS)
	h.clear()
	return h
end

local function count(list, value)
	local n = 0
	for _, v in ipairs(list) do
		if v == value then n = n + 1 end
	end
	return n
end

local function says(h, text)
	local last = h.last()
	assert(last:find(text, 1, true), "Last Action '" .. last .. "' does not say '" .. text .. "'")
end

describe("atv.room", function()
	describe("baselines", function()
		it("G1, L2: the first reading after a connect sets POWER_STATE and AWAKE and acts on nothing", function()
			local h = harness({ automation = true, proxy_id = PROXY })
			h.room(0)
			h.power("awake", "first")
			h.advance(120000)
			assert.same({}, h.calls)
			assert.same({}, h.events)
			assert.equal("AWAKE", h.vars.POWER_STATE)
			assert.equal("1", h.vars.AWAKE)
		end)

		it("G1, L2: a first reading of asleep with the room on the Apple TV turns nothing off", function()
			local h = harness({ automation = true, proxy_id = PROXY })
			h.room(PROXY)
			h.power("asleep", "first")
			h.advance(120000)
			assert.same({}, h.calls)
			assert.same({}, h.events)
			assert.equal("ASLEEP", h.vars.POWER_STATE)
			assert.equal("0", h.vars.AWAKE)
		end)

		it("EC4 §1.3, L2: the room's first value is a baseline: an asleep box is not woken", function()
			local h = harness({ automation = true, proxy_id = PROXY })
			h.power("asleep", "first")
			h.room(PROXY)
			h.advance(60000)
			assert.same({}, h.calls)
		end)

		it("G1: a push before any reading counts as the connection's first reading", function()
			local h = harness({ automation = true, proxy_id = PROXY })
			h.room(0)
			h.power("awake")
			h.advance(60000)
			assert.same({}, h.calls)
			assert.same({}, h.events)
			assert.equal("AWAKE", h.vars.POWER_STATE)
			h.power("asleep")
			assert.same({ E.SLEPT }, h.events)
		end)

		it("G1, ECA N1: an unknown first reading leaves the baseline to the first known state", function()
			local h = harness({ automation = true, proxy_id = PROXY })
			h.room(0)
			h.power("unknown", "first")
			h.power("awake")
			h.advance(60000)
			assert.same({}, h.calls)
			assert.same({}, h.events)
			assert.equal("AWAKE", h.vars.POWER_STATE)
		end)
	end)

	describe("a wake", function()
		it("R1: a pushed wake turns an off room on after WAKE_HOLD_MS; the event fires when the room follows", function()
			local h = ready({ box = "asleep", room = 0 })
			h.power("awake")
			assert.same({ E.WOKE }, h.events)
			assert.equal("1", h.vars.AWAKE)
			h.advance(room.WAKE_HOLD_MS - 1)
			assert.same({}, h.calls)
			h.advance(1)
			assert.same({ "select_room" }, h.calls)
			assert.same({ E.WOKE, E.ROOM_ON }, h.events)
			says(h, "Turned the room on: the Apple TV woke")
			assert.is_true(h.r:snapshot().on_atv)
			assert.equal("other", h.r:snapshot().wake_cause)
			h.advance(120000)
			assert.same({ "select_room" }, h.calls)
		end)

		it("R2, Q8: a wake leaves a room on another source alone by default", function()
			local h = ready({ box = "asleep", room = OTHER })
			h.power("awake")
			h.advance(60000)
			assert.same({}, h.calls)
			assert.same({ E.WOKE }, h.events)
			says(h, "the room is on another source")
		end)

		it("R2: with Switch From Another Source = Yes a wake takes the room from another source", function()
			local h = ready({ box = "asleep", room = OTHER, settings = { switch_from_other = true } })
			h.power("awake")
			h.advance(room.WAKE_HOLD_MS)
			assert.same({ "select_room" }, h.calls)
			assert.same({ E.WOKE, E.ROOM_ON }, h.events)
		end)

		it("R7: never through an active media scene, even with Switch From Another Source = Yes", function()
			local h = ready({ box = "asleep", room = OTHER, settings = { switch_from_other = true } })
			assert.is_true(h.r:on_room_variable(1030, "1"))
			h.power("awake")
			h.advance(60000)
			assert.same({}, h.calls)
			says(h, "a media scene is active")
		end)

		it("R3: a wake with the room already on the Apple TV selects nothing", function()
			local h = ready({ box = "asleep", room = PROXY })
			h.power("awake")
			h.advance(60000)
			assert.same({}, h.calls)
			assert.same({ E.WOKE }, h.events)
			says(h, "already on the Apple TV")
		end)

		it("R6, Q15: a room with linked selections and a linked Room Off is acted on anyway", function()
			local h = ready({ box = "asleep", room = 0 })
			assert.is_true(h.r:on_room_variable(1026, "1"))
			assert.is_true(h.r:on_room_variable("SELECTIONS_LINKED", "1"))
			h.power("awake")
			h.advance(room.WAKE_HOLD_MS)
			assert.same({ "select_room" }, h.calls)
			local s = h.r:snapshot()
			assert.is_true(s.roomoff_linked)
			assert.is_true(s.selections_linked)
		end)

		it("S5, F1: a sleep inside WAKE_HOLD_MS cancels the pending select", function()
			local h = ready({ box = "asleep", room = 0 })
			h.power("awake")
			h.advance(room.WAKE_HOLD_MS / 2)
			h.power("asleep")
			h.advance(60000)
			assert.same({}, h.calls)
			assert.same({ E.WOKE, E.SLEPT }, h.events)
		end)

		it("C7, EC4 §2.3: a room change inside WAKE_HOLD_MS cancels the select: the person wins", function()
			local h = ready({ box = "asleep", room = 0, settings = { switch_from_other = true } })
			h.power("awake")
			h.advance(room.WAKE_HOLD_MS / 2)
			h.room(OTHER)
			h.advance(60000)
			assert.same({}, h.calls)
			says(h, "the room changed before it was turned on")
		end)

		it("P6, P7, Q11, G2: screensaver and idle count as on; a change between them only moves POWER_STATE", function()
			local h = ready({ box = "asleep", room = 0 })
			h.power("screensaver")
			h.advance(room.WAKE_HOLD_MS)
			assert.same({ "select_room" }, h.calls)
			assert.equal("SCREENSAVER", h.vars.POWER_STATE)
			assert.equal("1", h.vars.AWAKE)
			h.clear()
			h.power("awake")
			h.power("idle")
			h.advance(60000)
			assert.same({}, h.calls)
			assert.same({}, h.events)
			assert.equal("IDLE", h.vars.POWER_STATE)
			assert.equal("1", h.vars.AWAKE)
		end)

		it("P7: idle after asleep is a wake", function()
			local h = ready({ box = "asleep", room = 0 })
			h.power("idle")
			h.advance(room.WAKE_HOLD_MS)
			assert.same({ "select_room" }, h.calls)
		end)

		it("P9, G2: a repeated state does nothing and sets no variable again", function()
			local h = ready({ box = "awake", room = PROXY })
			local sets = h.var_sets
			h.power("awake")
			h.power("AWAKE")
			h.advance(60000)
			assert.same({}, h.calls)
			assert.same({}, h.events)
			assert.equal(sets, h.var_sets)
		end)

		it("G3, P8: an unknown pushed value is ignored and the last state kept", function()
			local h = ready({ box = "awake", room = PROXY })
			h.power("unknown")
			h.power("banana")
			h.power(nil)
			h.advance(60000)
			assert.same({}, h.calls)
			assert.same({}, h.events)
			assert.equal("AWAKE", h.vars.POWER_STATE)
			assert.equal(3, h.r:snapshot().unknown_pushes)
			h.power("asleep")
			assert.same({ E.SLEPT }, h.events)
		end)

		it("G4: a wake within CONNECT_QUIET_MS of the connect is not acted on", function()
			local h = harness({ automation = true, proxy_id = PROXY })
			h.room(0)
			h.power("asleep", "first")
			h.advance(5000)
			h.power("awake")
			h.advance(60000)
			assert.same({}, h.calls)
			assert.same({ E.WOKE }, h.events)
			says(h, "of connecting to it")
		end)

		it("C3, P11: a wake soon after the room selected the Apple TV is Control4's and switches nothing", function()
			-- The stock driver's Menu tap wakes the box ~6 s after a select (K6a);
			-- here the room moved on to another source before the wake arrived.
			local h = ready({ box = "asleep", room = 0,
				settings = { wake_on_room_select = false, switch_from_other = true } })
			h.room(PROXY)
			h.advance(2000)
			h.room(OTHER)
			h.advance(4000)
			h.power("awake")
			h.advance(60000)
			assert.same({}, h.calls)
			says(h, "woke for Control4 (the room had just selected it)")
		end)

		it("C4: a wake within ROOM_OFF_QUIET_MS of a person's Room Off turns nothing on; a later one does", function()
			local h = ready({ box = "awake", room = PROXY, settings = { sleep_at_room_off = false } })
			h.room(0)
			h.advance(2000)
			h.power("asleep")
			h.advance(6000)
			h.power("awake")
			h.advance(60000)
			assert.same({}, h.calls)
			says(h, "of a Room Off")
			h.power("asleep")
			h.advance(2000)
			h.power("awake")
			h.advance(room.WAKE_HOLD_MS)
			assert.same({ "select_room" }, h.calls)
		end)

		it("C4: a Room Off of another source starts the quiet window too", function()
			local h = ready({ box = "awake", room = OTHER })
			h.power("asleep")
			h.room(0)
			h.advance(3000)
			h.power("awake")
			h.advance(60000)
			assert.same({}, h.calls)
			says(h, "within 20 s of a Room Off")
		end)

		it("C4: the room leaving the Apple TV for another source starts the quiet window", function()
			local h = ready({ box = "awake", room = PROXY, settings = { switch_from_other = true } })
			h.room(OTHER)
			h.advance(1000)
			h.power("asleep")
			h.advance(3000)
			h.power("awake")
			h.advance(60000)
			assert.same({}, h.calls)
			says(h, "of the room leaving it")
		end)

		it("G5, P15: a wake soon after this driver's own sleep is Control4's and switches nothing", function()
			local h = ready({ box = "awake", room = PROXY })
			h.room(0)
			h.advance(room.SLEEP_GUARD_MS)
			assert.same({ "sleep_box" }, h.calls)
			h.advance(200)
			h.power("asleep")
			-- past the Room Off's quiet window, inside the sleep's window
			h.advance(room.ROOM_OFF_QUIET_MS - room.SLEEP_GUARD_MS + 1000)
			h.power("awake")
			h.advance(60000)
			assert.same({ "sleep_box" }, h.calls)
			says(h, "just after this driver put it to sleep")
		end)

		it("G9: the box's own wakes and sleeps never send it a command", function()
			local h = ready({ box = "asleep", room = 0 })
			for _ = 1, 3 do
				h.power("awake")
				h.advance(30000)
				h.power("asleep")
				h.advance(60000)
			end
			assert.equal(0, count(h.calls, "sleep_box"))
			assert.equal(0, count(h.calls, "wake_box"))
		end)
	end)

	describe("a sleep", function()
		it("S1, S4, Q9: a pushed sleep turns the room off after Room Off Delay; the event fires when it follows", function()
			local h = ready({ box = "awake", room = PROXY })
			h.power("asleep")
			assert.same({ E.SLEPT }, h.events)
			assert.equal("0", h.vars.AWAKE)
			says(h, "the room turns off in 5 s unless it wakes")
			h.advance(5000 - 1)
			assert.same({}, h.calls)
			h.advance(1)
			assert.same({ "room_off" }, h.calls)
			assert.same({ E.SLEPT, E.ROOM_OFF }, h.events)
			says(h, "Turned the room off: the Apple TV went to sleep")
			h.advance(120000)
			assert.same({ "room_off" }, h.calls)
		end)

		it("S2: a sleep leaves a room on another source alone", function()
			local h = ready({ box = "awake", room = OTHER })
			h.power("asleep")
			h.advance(60000)
			assert.same({}, h.calls)
			says(h, "not on the Apple TV")
		end)

		it("S3: a wake inside the delay cancels the room off and selects nothing", function()
			local h = ready({ box = "awake", room = PROXY })
			h.power("asleep")
			h.advance(3000)
			h.power("awake")
			h.advance(60000)
			assert.same({}, h.calls)
			assert.same({ E.SLEPT, E.WOKE }, h.events)
			says(h, "woke again before the room was turned off")
		end)

		it("S1, S2: a room that left the Apple TV inside the delay is not sent Room Off", function()
			local h = ready({ box = "awake", room = PROXY })
			h.power("asleep")
			h.advance(2000)
			h.room(OTHER)
			h.advance(60000)
			assert.same({}, h.calls)
			assert.is_nil(h.pending().room_off)
		end)

		it("Q9: Room Off Delay 0 turns the room off at once; values outside 0 to 300 s are refused", function()
			local h = ready({ box = "awake", room = PROXY, settings = { room_off_delay_s = 0 } })
			h.r:on_settings({ room_off_delay_s = 301 })
			h.r:on_settings({ room_off_delay_s = -1 })
			h.r:on_settings({ room_off_delay_s = "x" })
			assert.equal(0, h.r:snapshot().room_off_delay_s)
			h.power("asleep")
			assert.same({ "room_off" }, h.calls)
			h.r:on_settings({ ["Room Off Delay (s)"] = "300" })
			assert.equal(300, h.r:snapshot().room_off_delay_s)
		end)

		it("C4: this driver's own Room Off starts no quiet window: a wake right after it turns the room back on"
			.. " (hardware 2026-12-04)", function()
			local h = ready({ box = "awake", room = PROXY })
			h.power("asleep")
			h.advance(5000)
			assert.same({ "room_off" }, h.calls)
			assert.is_nil(h.pending().box_sleep) -- this driver's own Room Off sleeps nothing (C1)
			h.advance(5000)
			h.power("awake")
			h.advance(60000)
			assert.same({ "room_off", "select_room" }, h.calls)
		end)

		it("C4: a Room Off made by someone else still starts the quiet window", function()
			local h = ready({ box = "awake", room = PROXY, settings = { sleep_at_room_off = false } })
			h.room(0)
			h.advance(3000)
			h.power("asleep")
			h.advance(2000)
			h.power("awake")
			h.advance(60000)
			assert.is_nil(table.concat(h.calls, ","):find("select_room", 1, true))
			says(h, "of a Room Off")
		end)
	end)

	describe("a Room Off from Control4", function()
		it("C1, Q10: puts an awake box to sleep after SLEEP_GUARD_MS, once; its own echo turns nothing off", function()
			local h = ready({ box = "awake", room = PROXY })
			h.room(0)
			h.advance(room.SLEEP_GUARD_MS - 1)
			assert.same({}, h.calls)
			h.advance(1)
			assert.same({ "sleep_box" }, h.calls)
			assert.same({ E.PUT_TO_SLEEP }, h.events)
			says(h, "Put the Apple TV to sleep: the room was turned off")
			h.advance(200)
			h.power("asleep")
			h.advance(120000)
			assert.same({ "sleep_box" }, h.calls)
			assert.same({ E.PUT_TO_SLEEP, E.SLEPT }, h.events)
			says(h, "Put the Apple TV to sleep")
		end)

		it("C1: the room selecting the Apple TV again inside the guard keeps the box awake", function()
			local h = ready({ box = "awake", room = PROXY })
			h.room(0)
			h.advance(room.SLEEP_GUARD_MS / 2)
			h.room(PROXY)
			h.advance(60000)
			assert.same({}, h.calls)
			says(h, "Apple TV left awake: the room selected it again")
		end)

		it("Q10b: switching the room to another source does not sleep the box", function()
			local h = ready({ box = "awake", room = PROXY })
			h.room(OTHER)
			h.advance(60000)
			h.room(0)
			h.advance(60000)
			assert.same({}, h.calls)
		end)

		it("C1: Sleep At Room Off = Off leaves the box awake", function()
			local h = ready({ box = "awake", room = PROXY, settings = { sleep_at_room_off = "Off" } })
			h.room(0)
			h.advance(60000)
			assert.same({}, h.calls)
		end)

		it("C1: an asleep box is left alone", function()
			local h = ready({ box = "asleep", room = PROXY })
			h.room(0)
			h.advance(60000)
			assert.same({}, h.calls)
			assert.same({}, h.events)
		end)

		it("C1, F3: an unreachable box is reported, not queued", function()
			local h = ready({ box = "awake", room = PROXY })
			h.power(nil, "lost")
			h.room(0)
			h.advance(room.SLEEP_GUARD_MS)
			assert.same({}, h.calls)
			says(h, "Could not put the Apple TV to sleep: not connected")
			h.power("awake", "reconnect")
			h.advance(60000)
			assert.same({}, h.calls)
		end)
	end)

	describe("the room selects the Apple TV", function()
		it("C2, Q13, G5: while the box sleeps it is woken once, and the wake that follows switches nothing", function()
			local h = ready({ box = "asleep", room = 0 })
			h.room(PROXY)
			assert.same({ "wake_box" }, h.calls)
			assert.same({ E.WOKE_BOX }, h.events)
			says(h, "Woke the Apple TV: the room selected it")
			h.advance(5200) -- the wake is pushed ~5.2 s after the command (hardware T7)
			h.power("awake")
			h.advance(60000)
			assert.same({ "wake_box" }, h.calls)
			assert.same({ E.WOKE_BOX, E.WOKE }, h.events)
			says(h, "already on the Apple TV")
			assert.equal("control4", h.r:snapshot().wake_cause)
		end)

		it("C2: Wake On Room Select = Off sends nothing", function()
			local h = ready({ box = "asleep", room = 0, settings = { wake_on_room_select = "Off" } })
			h.room(PROXY)
			h.advance(60000)
			assert.same({}, h.calls)
		end)

		it("C2: an awake box is not woken", function()
			local h = ready({ box = "awake", room = 0 })
			h.room(PROXY)
			h.advance(60000)
			assert.same({}, h.calls)
		end)

		it("C5, EC4 §2.3: a wake is not repeated while the last one has not shown", function()
			local h = ready({ box = "asleep", room = 0 })
			h.room(PROXY)
			h.advance(1000)
			h.room(0)
			h.advance(1000)
			h.room(PROXY)
			assert.same({ "wake_box" }, h.calls)
			h.advance(4000)
			h.power("awake")
			h.advance(1000)
			h.power("asleep")
			h.room(0)
			h.advance(1000)
			h.room(PROXY)
			assert.same({ "wake_box", "wake_box" }, h.calls)
		end)

		it("C2, N4: a selection while the connection is down wakes the box at the next reading", function()
			local h = ready({ box = "asleep", room = 0 })
			h.power(nil, "lost")
			h.room(PROXY)
			assert.same({}, h.calls)
			says(h, "Will wake the Apple TV when it answers")
			h.advance(3000)
			h.power("asleep", "reconnect")
			assert.same({ "wake_box" }, h.calls)
			h.advance(60000)
			assert.same({ "wake_box" }, h.calls) -- the reconnect's sleep starts no room off
		end)

		it("C2, N4: a wanted wake expires after C4_WAKE_WINDOW_MS", function()
			local h = ready({ box = "asleep", room = 0 })
			h.power(nil, "lost")
			h.room(PROXY)
			h.advance(room.C4_WAKE_WINDOW_MS)
			assert.is_false(h.r:snapshot().wake_wanted)
			h.power("asleep", "reconnect")
			h.advance(60000)
			assert.same({}, h.calls)
		end)

		it("C2, C1: a selection while this driver's sleep lands wakes the box again instead of a room off", function()
			local h = ready({ box = "awake", room = PROXY })
			h.room(0)
			h.advance(room.SLEEP_GUARD_MS)
			assert.same({ "sleep_box" }, h.calls)
			h.room(PROXY)
			assert.same({ "sleep_box" }, h.calls)
			h.advance(200)
			h.power("asleep")
			assert.same({ "sleep_box", "wake_box" }, h.calls)
			h.advance(60000)
			assert.equal(0, count(h.calls, "room_off"))
			assert.same({ E.PUT_TO_SLEEP, E.SLEPT, E.WOKE_BOX }, h.events)
		end)
	end)

	describe("across a reconnect", function()
		it("N10, L4: asleep after awake is believed: Slept fires and the room off runs with its full delay", function()
			local h = ready({ box = "awake", room = PROXY })
			h.power(nil, "lost")
			assert.equal("UNKNOWN", h.vars.POWER_STATE)
			assert.equal("0", h.vars.AWAKE)
			h.advance(30000)
			h.power("asleep", "reconnect")
			assert.same({ E.SLEPT }, h.events)
			h.advance(5000 - 1)
			assert.same({}, h.calls)
			h.advance(1)
			assert.same({ "room_off" }, h.calls)
		end)

		it("N10: awake after asleep turns nothing on and fires nothing", function()
			local h = ready({ box = "asleep", room = 0 })
			h.power(nil, "lost")
			h.advance(30000)
			h.power("awake", "reconnect")
			h.advance(60000)
			assert.same({}, h.calls)
			assert.same({}, h.events)
			assert.equal("AWAKE", h.vars.POWER_STATE)
			says(h, "not taken for a wake")
		end)

		it("N10, S3: awake at a reconnect cancels a room off decided before the gap", function()
			local h = ready({ box = "awake", room = PROXY })
			h.power("asleep")
			h.advance(1000)
			h.power(nil, "lost")
			h.advance(2000)
			h.power("awake", "reconnect")
			h.advance(60000)
			assert.same({}, h.calls)
			says(h, "Room left on")
		end)

		it("F3: a room off decided on a pushed sleep survives a lost connection", function()
			local h = ready({ box = "awake", room = PROXY })
			h.power("asleep")
			h.advance(1000)
			h.power(nil, "lost")
			h.advance(4000)
			assert.same({ "room_off" }, h.calls)
		end)

		it("F3: a lost connection shows Unknown and drops a pending select", function()
			local h = ready({ box = "asleep", room = 0 })
			h.power("awake")
			h.power(nil, "lost")
			h.advance(60000)
			assert.same({}, h.calls)
			assert.equal("UNKNOWN", h.vars.POWER_STATE)
			assert.is_false(h.r:snapshot().connected)
			says(h, "the connection to the Apple TV dropped")
		end)

		it("L4, N10: the same class at a reconnect does nothing; a push after a loss is a reconnect", function()
			local h = ready({ box = "awake", room = 0 })
			h.power(nil, "lost")
			h.power("awake", "reconnect")
			h.power(nil, "lost")
			h.power("awake") -- no "reconnect" said: taken as one
			h.advance(60000)
			assert.same({}, h.calls)
			assert.same({}, h.events)
		end)

		it("L4: \"first\" after a loss is a baseline even when the class changed", function()
			local h = ready({ box = "awake", room = PROXY })
			h.power(nil, "lost")
			h.power("asleep", "first")
			h.advance(60000)
			assert.same({}, h.calls)
			assert.same({}, h.events)
		end)
	end)

	describe("verification and the cap", function()
		it("L10, EC4 §2.3: a select the room does not follow within VERIFY_MS is reported; no event fires", function()
			local h = ready({ box = "asleep", room = 0 })
			h.director = false
			h.power("awake")
			h.advance(room.WAKE_HOLD_MS + room.VERIFY_MS)
			assert.same({ "select_room" }, h.calls)
			assert.same({ E.WOKE }, h.events)
			says(h, "the room did not follow")
		end)

		it("EC4 §2.3: a Room Off the room does not follow is reported", function()
			local h = ready({ box = "awake", room = PROXY })
			h.director = false
			h.power("asleep")
			h.advance(5000 + room.VERIFY_MS)
			assert.same({ "room_off" }, h.calls)
			assert.same({ E.SLEPT }, h.events)
			says(h, "the room did not turn off")
		end)

		it("EC4 §2.3: a confirmation that arrives after the call returns fires the event too", function()
			local h = ready({ box = "asleep", room = 0 })
			h.director = false
			h.power("awake")
			h.advance(room.WAKE_HOLD_MS + 40)
			h.room(PROXY)
			h.advance(room.VERIFY_MS)
			assert.same({ E.WOKE, E.ROOM_ON }, h.events)
			says(h, "Turned the room on")
		end)

		it("F2: at most CAP_ACTIONS automatic room commands in CAP_WINDOW_MS, then a pause of CAP_PAUSE_MS", function()
			local h = ready({ box = "asleep", room = 0 })
			local function cycle()
				h.power("awake")
				h.advance(room.WAKE_HOLD_MS + 1000)
				h.power("asleep")
				h.advance(5000 + room.ROOM_OFF_QUIET_MS + 1000)
			end
			cycle()
			cycle()
			assert.same({ "select_room", "room_off", "select_room", "room_off" }, h.calls)
			h.power("awake")
			h.advance(room.WAKE_HOLD_MS)
			assert.equal(4, #h.calls)
			says(h, "Room automation paused for 30 min")
			assert.is_true(h.r:snapshot().paused_ms > 0)
			h.power("asleep")
			h.advance(room.CAP_PAUSE_MS)
			h.power("awake")
			h.advance(room.WAKE_HOLD_MS)
			assert.same("select_room", h.calls[5])
		end)
	end)

	describe("settings and lifecycle", function()
		it("L1, D1: Room Automation is Off by default: events and variables fire, nothing is sent", function()
			local h = harness({ proxy_id = PROXY })
			h.room(0)
			h.power("asleep", "first")
			h.advance(room.CONNECT_QUIET_MS)
			h.power("awake")
			h.advance(60000)
			says(h, "Room Automation is Off")
			h.room(PROXY)
			h.power("asleep")
			h.room(0)
			h.advance(120000)
			assert.same({}, h.calls)
			assert.same({ E.WOKE, E.SLEPT }, h.events)
			assert.equal("ASLEEP", h.vars.POWER_STATE)
			assert.is_false(h.r:snapshot().automation)
		end)

		it("D1: turning Room Automation Off drops what is pending and says so", function()
			local h = ready({ box = "awake", room = PROXY })
			h.power("asleep")
			h.r:on_settings({ ["Room Automation"] = "Off" })
			h.advance(60000)
			assert.same({}, h.calls)
			says(h, "Dropped the room off: Room Automation is Off")
		end)

		it("L5, L6: without an Apple TV device nothing acts", function()
			local h = ready({ box = "asleep", room = 0 })
			h.r:on_settings({ proxy_id = false })
			h.power("awake")
			h.advance(60000)
			h.room(PROXY)
			h.power("asleep")
			h.advance(60000)
			assert.same({}, h.calls)
			assert.is_nil(h.r:snapshot().proxy_id)
		end)

		it("L9: a new room starts from a baseline", function()
			local h = ready({ box = "asleep", room = 0 })
			h.r:on_settings({ Room = "9101" })
			assert.equal(9101, h.r:snapshot().room_id)
			assert.is_nil(h.r:snapshot().selected)
			h.room(PROXY) -- the new room's first value: a baseline, no wake
			h.advance(60000)
			assert.same({}, h.calls)
			h.r:on_settings({ room_id = "" })
			assert.is_nil(h.r:snapshot().room_id)
		end)

		it("takes Composer's property names and words; unreadable values keep the previous ones", function()
			local h = harness({})
			h.r:on_settings({ ["Room Automation"] = "On", ["Switch From Another Source"] = "Yes",
				["Sleep At Room Off"] = "Off", ["Wake On Room Select"] = "Off", proxy_id = "9002", Room = "9100" })
			local s = h.r:snapshot()
			assert.is_true(s.automation)
			assert.is_true(s.switch_from_other)
			assert.is_false(s.sleep_at_room_off)
			assert.is_false(s.wake_on_room_select)
			assert.equal(PROXY, s.proxy_id)
			assert.equal(ROOM, s.room_id)
			h.r:on_settings({ automation = "maybe", proxy_id = "9002x", room_id = 1.5, switch_from_other = 0 })
			s = h.r:snapshot()
			assert.is_true(s.automation)
			assert.equal(PROXY, s.proxy_id)
			assert.equal(ROOM, s.room_id)
			assert.is_false(s.switch_from_other)
		end)

		it("has the owner's defaults: Room Automation Off, no switch, 5 s, sleep and wake on", function()
			local s = harness().r:snapshot()
			assert.is_false(s.automation)
			assert.is_false(s.switch_from_other)
			assert.equal(5, s.room_off_delay_s)
			assert.is_true(s.sleep_at_room_off)
			assert.is_true(s.wake_on_room_select)
		end)

		it("L3: stop() drops what is pending, says so, and ignores later input", function()
			local h = ready({ box = "awake", room = PROXY })
			h.power("asleep")
			h.r:stop()
			says(h, "Dropped the room off: the driver stopped")
			h.power("awake")
			h.room(0)
			h.advance(120000)
			assert.same({}, h.calls)
			assert.same({ E.SLEPT }, h.events)
			assert.is_true(h.r:snapshot().stopped)
		end)

		it("refuses an unknown origin", function()
			local h = harness()
			local ok, err = h.r:on_power("awake", "guess")
			assert.is_nil(ok)
			assert.matches("unknown origin", err)
			assert.same({}, h.events)
		end)

		it("EC4 §1.3: the room's values are untrusted text: whole device ids only, the rest ignored", function()
			local h = ready({ box = "asleep", room = 0 })
			for _, bad in ipairs({ "x", "", "9002.5", "-1", "99999999999999999", string.rep("9", 40), "0x2342" }) do
				assert.is_true(h.room(bad))
			end
			assert.equal(0, h.r:snapshot().selected)
			assert.same({}, h.calls)
			assert.is_true(#h.logged >= 1)
			assert.is_true(h.r:on_room_variable("CURRENT_SELECTED_DEVICE", " 9002 "))
			assert.same({ "wake_box" }, h.calls)
			assert.is_false(h.r:on_room_variable(1019, "1"))
			assert.is_false(h.r:on_room_variable("CURRENT_VOLUME", "20"))
		end)

		it("an action that raises is logged and the machine keeps going", function()
			local h = ready({ box = "asleep", room = 0 })
			h.r.a.fire_event = function() error("boom") end
			h.power("awake")
			h.advance(room.WAKE_HOLD_MS)
			assert.same({ "select_room" }, h.calls)
			assert.is_true(#h.logged >= 1)
		end)

		it("a late timer callback after a cancel does nothing", function()
			local h = ready({ box = "awake", room = PROXY })
			local fired
			h.r.t.cancel = function() end -- a timer API that cannot cancel
			h.power("asleep")
			h.power("awake") -- disarms the room off; its timer still runs
			for _, t in ipairs(h.queue) do
				if not t.cancelled then fired = true end
			end
			assert.is_true(fired)
			h.advance(60000)
			assert.same({}, h.calls)
		end)
	end)
end)
