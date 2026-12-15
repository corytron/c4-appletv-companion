-- atv/app.lua end to end: the fake C4 runtime (helpers/fake_c4.lua, with its
-- native crypto), the network fakes (helpers/fake_net.lua: the TCP client and
-- the mDNS binding) and the fake Apple TV (helpers/fake_atv.lua) behind the
-- TCP client. Pair-setup replays pyatv's vectors (fixtures/pairing_vectors.lua,
-- invented keys); the mDNS answers are fixtures/mdns_replies.lua's
-- placeholders. Every case names its row: docs/edge-cases-appletv.md (N*,
-- B*, G*) and docs/edge-cases-control4.md (R*, S*, C*, L*), the owner's
-- decisions (docs/design.md §4, Q*), the measured facts (hardware T*).
-- Placeholders of docs/scaffold-design.md §2: the stock Apple TV's proxy 9002,
-- another source 9301; the fake project's default room 7 "Room A".
package.path = "src/?.lua;src/appletv_companion/?.lua;tests/?.lua;" .. package.path

local fake = require("helpers.fake_c4")
local fake_net = require("helpers.fake_net")
local fake_atv = require("helpers.fake_atv")
local fx = require("fixtures.mdns_replies")
local PV = require("fixtures.pairing_vectors")
local log = require("common.log")

local DRIVER = "appletv_companion"
local ROOM, PROXY, OTHER = 7, 9002, 9301
-- The model's comma becomes U+201A: a plain comma separates a list's items (API 24_properties/_6).
local BOX_A_LABEL = "Room A (AppleTV14\226\128\1541 at 10.0.2.180)"
local S = PV.setup
local unhex = fake_atv.unhex

local function read(path)
	local file = assert(io.open(path))
	local text = file:read("*a")
	file:close()
	return text
end

local function contains(list, value)
	for _, v in ipairs(list) do
		if v == value then return true end
	end
	return false
end

local function count(list, value)
	local n = 0
	for _, v in ipairs(list) do
		if v == value then n = n + 1 end
	end
	return n
end

-- A fresh app on a fresh runtime. opts.props: property values over driver.xml's
-- defaults; opts.random: the back-off's random (default: the low end);
-- opts.paired: the store holds the fixtures' pairing with box A's identity.
local function harness(opts)
	opts = opts or {}
	for name in pairs(package.loaded) do
		if name:match("^atv%.") then package.loaded[name] = nil end
	end
	log.sink = function() end
	local h = {}
	local props = fake.declared_properties(DRIVER)
	for k, v in pairs(opts.props or {}) do props[k] = v end
	local c4, env = fake.install_c4(props, { crypto = true })
	c4.declared_events = fake.declared_events(read("src/" .. DRIVER .. "/driver.xml"))
	local net = fake_net.install(c4)
	local transport = require("atv.transport")
	net:route(transport)
	fake.project.devices[PROXY] = { name = "Apple TV", room_id = ROOM, c4i = "media_player.c4i",
		driver_name = "Apple TV" }
	fake.project.devices[OTHER] = { name = "Xbox", room_id = ROOM, c4i = "game.c4i", driver_name = "Xbox" }
	fake.project.rooms[ROOM].watch = { { id = PROXY, type = "HDMI" }, { id = OTHER, type = "HDMI" } }
	h.c4, h.env, h.net, h.props, h.transport = c4, env, net, props, transport
	h.binding = transport.MDNS_BINDING

	-- opts.paired = true, or { address =, port = } (address = false: none stored).
	if opts.paired then
		local p = type(opts.paired) == "table" and opts.paired or {}
		local creds = fake_atv.credentials()
		creds.rp_id = "aaaaaaaaaa01"
		local rec = { credentials = creds, identity = fx.ID_A }
		if p.address ~= false then
			rec.address, rec.port = p.address or "10.0.2.180", p.port or fx.PORT_A
		end
		assert(require("atv.store").new({ c4 = c4 }):save(rec))
	end
	if opts.choices then
		c4:PersistSetValue("app.choices", opts.choices)
	end

	local app = require("atv.app")
	h.app = app
	h.a = app.new({
		random = opts.random or function(lo) return lo end,
		crypto = opts.crypto,
		pair_opts = {
			ltsk = unhex(S.client_sign),
			client_id = S.client_identity,
			srp_opts = { random = function() return unhex(S.srp_a) end },
		},
	})
	env.OnWatchedVariableChanged = function(device, var, value) h.a:watched(device, var, value) end

	function h.start()
		h.a:init()
		h.a:late_init()
	end

	-- The running mDNS window: the binding comes online, the fixtures answer,
	-- the window ends.
	function h.answer(...)
		net:online(h.binding)
		for _, bytes in ipairs({ ... }) do
			net:answer(h.binding, bytes)
		end
		c4.advance(transport.MDNS_WINDOW_MS)
		h.pump()
	end

	-- The newest TCP client becomes `box`'s connection.
	function h.link(box)
		local client = net:last_client()
		client:accept()
		box:attach(function(bytes)
			if client.state == "open" then client:push(bytes) end
		end, function() end)
		h.client, h.box = client, box
		h.pump()
		return client
	end

	-- Bytes both ways, Director's queued messages and the room's part, until
	-- nothing moves.
	function h.pump()
		for _ = 1, 200 do
			net:flush()
			local moved = false
			if h.client and h.box then
				local out = h.client:take()
				if out ~= "" then
					h.box:feed(out)
					moved = true
				end
				if #h.box.outbox > 0 then
					h.box:flush()
					moved = true
				end
			end
			if fake.pump() > 0 then moved = true end
			if not moved and #net.pending == 0 then return end
		end
		error("h.pump: runaway")
	end

	-- Time passes in half-second steps, everything delivered in between (the
	-- liveness probes are answered as they go out).
	function h.wait(ms)
		while ms > 0 do
			local step = math.min(500, ms)
			c4.advance(step)
			ms = ms - step
			h.pump()
		end
	end

	-- Paired, found, connected to a fake box with these options.
	function h.connected(box_opts)
		h.start()
		h.answer(fx.box_a)
		return h.link(fake_atv.new(box_opts))
	end

	function h.events()
		return c4.events_fired
	end

	function h.var(name)
		return c4.variables[name] and c4.variables[name].value
	end

	function h.sent(command)
		local out = {}
		for _, m in ipairs(c4.sent) do
			if m.command == command then out[#out + 1] = m end
		end
		return out
	end

	function h.clients()
		return #net.clients
	end

	function h.set(name, value)
		props[name] = value
		h.a:property(name, value)
	end

	function h.list(name)
		local out = {}
		for item in (c4.property_lists[name] or ""):gmatch("[^,]+") do out[#out + 1] = item end
		return out
	end

	function h.record()
		return require("atv.store").new({ c4 = c4 }):load()
	end

	return h
end

describe("atv.app", function()
	after_each(function()
		log.sink = print
	end)

	describe("pairing", function()
		it("finds the box, asks for the PIN, stores the keys and connects (B9, T3)", function()
			local h = harness()
			h.start()
			assert.equal("Not paired: run the action Pair With Apple TV", h.props.Status)
			h.answer(fx.box_a, fx.mac)
			assert.same({ "None", BOX_A_LABEL }, h.list("Apple TV Box"), "a Mac has no rpMRtID: not listed")

			h.a:action("Pair With Apple TV")
			assert.equal("Looking for Apple TVs on the network", h.props.Status)
			h.answer(fx.box_a)
			local client = h.net:last_client()
			assert.equal("10.0.2.180", client.host)
			assert.equal(fx.PORT_A, client.port)
			client:accept()
			assert.equal(0x03, client:take():byte(1), "M1, a PS_Start frame")
			local frame = require("atv.frame")
			client:push(frame.encode(0x04, unhex(S.m2_opack)))
			assert.truthy(h.props.Status:find("into Pairing PIN", 1, true), h.props.Status)

			h.set("Pairing PIN", "1234")
			assert.truthy(h.props.Status:find("Checking the PIN", 1, true), h.props.Status)
			h.c4.advance(10) -- the SRP slices
			assert.equal(0x04, client:take():byte(1), "M3")
			client:push(frame.encode(0x04, unhex(S.m4_opack)))
			assert.equal(0x04, client:take():byte(1), "M5")
			client:push(frame.encode(0x04, unhex(S.m6_opack)))
			assert.equal("closed", client.state, "pair-setup's own connection is closed")
			assert.is_true(client.flushed)

			local rec = h.record()
			assert.equal(fx.ID_A, rec.identity)
			assert.equal("10.0.2.180", rec.address)
			assert.equal(fx.PORT_A, rec.port)
			assert.equal(S.atv_identity, rec.credentials.atv_id)
			assert.equal(S.client_identity, rec.credentials.client_id)
			assert.truthy(rec.credentials.rp_id:match("^%x+$") and #rec.credentials.rp_id == 12, "N12: our own _i")
			assert.is_true(h.c4.persist_encrypted["atv.record"])
			assert.equal("", h.props["Pairing PIN"])
			assert.equal(BOX_A_LABEL, h.props["Apple TV Found"])
			assert.truthy(h.props["Last Action"]:find("Paired with " .. BOX_A_LABEL, 1, true))

			-- The session goes straight to the address pairing used.
			assert.equal(2, h.clients())
			h.link(fake_atv.new({ power = 3 }))
			assert.equal("1", h.var("CONNECTED"))
			assert.equal("Connected to " .. BOX_A_LABEL, h.props.Status)
			assert.equal("AWAKE", h.var("POWER_STATE"))
			assert.equal("Awake", h.props.Power)
			assert.equal(rec.credentials.rp_id, h.box.system_info._i, "the stored _i is sent")
			assert.is_false(contains(h.events(), "Apple TV Woke"), "the first reading is a baseline (G1)")
		end)

		-- From the pairing's start to the box's M2, which asks for the PIN.
		local function to_pin(h, ...)
			h.start()
			h.answer(fx.box_a)
			h.a:action("Pair With Apple TV")
			h.answer(...)
			local client = h.net:last_client()
			client:accept()
			client:take()
			client:push(require("atv.frame").encode(0x04, unhex(S.m2_opack)))
			return client
		end

		it("asks for one more try, not a new PIN, when the failed pairing drew a short B (#24)", function()
			local h = harness()
			to_pin(h, fx.box_a)
			local p = h.a.pairing
			assert.truthy(p, "a pairing in progress")
			h.a:pair_error(p, "wrong_pin", { code = 2, seq = 4, short_b = true })
			local last = h.props["Last Action"]
			assert.truthy(last:find("a rare mismatch, not necessarily the PIN", 1, true), last)
			assert.is_nil(last:find("wrong PIN", 1, true), last)
			assert.is_nil(h.record().credentials)
		end)

		it("reports a wrong PIN, keeps nothing and closes (B11: one click, one attempt)", function()
			local h = harness()
			local client = to_pin(h, fx.box_a)
			h.set("Pairing PIN", "4321")
			h.c4.advance(10)
			client:push(require("atv.frame").encode(0x04, unhex(S.m4_wrong_pin_opack)))
			assert.truthy(h.props["Last Action"]:find("Pairing failed: wrong PIN", 1, true), h.props["Last Action"])
			assert.truthy(h.props.Status:find("run Pair With Apple TV again", 1, true), h.props.Status)
			assert.is_nil(h.record().credentials)
			assert.equal("closed", client.state)
			assert.equal("", h.props["Pairing PIN"])
			assert.equal(1, h.clients(), "pair-setup's connection only")
			h.c4.advance(600000)
			assert.equal(1, h.clients(), "no second attempt by itself")
		end)

		it("asks again for a PIN that is not four digits", function()
			local h = harness()
			to_pin(h, fx.box_a)
			h.set("Pairing PIN", "12")
			assert.truthy(h.props.Status:find("four digits", 1, true), h.props.Status)
			assert.equal("", h.props["Pairing PIN"])
			h.set("Pairing PIN", " 1234 ")
			assert.truthy(h.props.Status:find("Checking the PIN", 1, true), h.props.Status)
		end)

		it("gives up when no PIN comes within 5 min", function()
			local h = harness()
			local client = to_pin(h, fx.box_a)
			h.c4.advance(299000)
			assert.equal("open", client.state)
			h.c4.advance(1000)
			assert.truthy(h.props["Last Action"]:find("no PIN was entered within 5 min", 1, true), h.props["Last Action"])
			assert.equal("closed", client.state)
		end)

		it("clears a PIN typed while no pairing waits for one", function()
			local h = harness()
			h.start()
			h.set("Pairing PIN", "1234")
			assert.equal("", h.props["Pairing PIN"])
			assert.truthy(h.props["Last Action"]:find("Pairing PIN ignored", 1, true))
		end)

		it("refuses a box whose Allow Access blocks pairing, and says what to set (B5)", function()
			local h = harness()
			h.start()
			h.answer(fx.box_a, fx.box_b)
			local label_b = "Room B (AppleTV11\226\128\1541 at 10.0.2.181)"
			assert.same({ "None", BOX_A_LABEL, label_b }, h.list("Apple TV Box"))
			h.set("Apple TV Box", label_b)
			h.a:action("Pair With Apple TV")
			h.answer(fx.box_a, fx.box_b)
			assert.truthy(h.props.Status:find("Allow Access to Everyone on the Same Network", 1, true), h.props.Status)
			assert.equal(0, h.clients(), "nothing is sent to the box")
			assert.equal(fx.ID_B, h.c4.persist["app.choices"].box, "the choice is kept by identity, not by name")
		end)

		it("asks the dealer to choose when several boxes answer (B9)", function()
			local h = harness()
			h.start()
			h.answer(fx.both)
			h.a:action("Pair With Apple TV")
			h.answer(fx.both)
			assert.truthy(h.props.Status:find("2 Apple TVs found: choose one in Apple TV Box", 1, true), h.props.Status)
			assert.equal(0, h.clients())
		end)

		it("never pairs with the only box found when another one is paired (B9)", function()
			local h = harness({ paired = true })
			h.start()
			h.answer(fx.box_a)
			h.link(fake_atv.new({ power = 3 }))
			h.a:action("Pair With Apple TV")
			assert.equal("closed", h.client.state, "the session stops while pairing")
			h.answer(fx.box_b)
			assert.truthy(h.props["Last Action"]:find("The paired Apple TV was not found", 1, true), h.props["Last Action"])
			assert.equal("discover", h.a:snapshot().phase, "and connecting resumes with the pairing it has")
		end)

		it("forgets the pairing: keys gone, connection closed, nothing on a timer", function()
			local h = harness({ paired = true })
			h.connected({ power = 3 })
			h.a:action("Forget Pairing")
			assert.is_nil(h.record().credentials)
			assert.equal("closed", h.client.state)
			assert.equal("Not paired: run the action Pair With Apple TV", h.props.Status)
			assert.equal("", h.props["Apple TV Found"])
			assert.equal("0", h.var("CONNECTED"))
			assert.equal("UNKNOWN", h.var("POWER_STATE"))
			assert.is_false(contains(h.events(), "Connection Lost"), "ours to close: no Connection Lost")
			h.c4.advance(600000)
			assert.equal(1, h.clients())
		end)
	end)

	describe("connection", function()
		it("finds the box by identity and follows its new address (N8)", function()
			local h = harness({ paired = { address = "10.0.2.199", port = 50000 } })
			h.start()
			assert.equal("Looking for the Apple TV on the network", h.props.Status)
			h.answer(fx.box_b, fx.box_a)
			local client = h.net:last_client()
			assert.equal("10.0.2.180", client.host)
			assert.equal(fx.PORT_A, client.port)
			local rec = h.record()
			assert.equal("10.0.2.180", rec.address)
			assert.equal(fx.PORT_A, rec.port)
			h.link(fake_atv.new({ power = 3 }))
			assert.equal(BOX_A_LABEL, h.props["Apple TV Found"])
		end)

		it("tries the last address when nobody answers mDNS; pair-verify proves the box (N8)", function()
			local h = harness({ paired = true })
			h.start()
			h.answer()
			local client = h.net:last_client()
			assert.equal("10.0.2.180", client.host)
			assert.equal(fx.PORT_A, client.port)
		end)

		it("uses the Address property, host:port, on networks without multicast", function()
			local h = harness({ paired = true, props = { Address = "10.0.2.190:50001" } })
			h.start()
			h.answer()
			local client = h.net:last_client()
			assert.equal("10.0.2.190", client.host)
			assert.equal(50001, client.port)
		end)

		it("never connects while only a sleep proxy answers for the box (N5)", function()
			local h = harness({ paired = true })
			h.start()
			h.answer(fx.proxy_a)
			assert.equal(0, h.clients())
			assert.truthy(h.props.Status:find("deep sleep", 1, true), h.props.Status)
			assert.equal("waiting", h.a:snapshot().phase)
		end)

		it("backs off as Home Assistant does: 15 to 300 s, never faster than 15 s (N6)", function()
			local h = harness({ paired = { address = false }, random = function(_, hi) return hi end })
			h.start()
			local seen = {}
			for _ = 1, 10 do
				h.answer()
				assert.truthy(h.props.Status:find("was not found on the network", 1, true), h.props.Status)
				local s = h.a:snapshot().retry_s
				seen[#seen + 1] = s
				h.c4.advance(s * 1000 - 1)
				assert.equal("waiting", h.a:snapshot().phase)
				h.c4.advance(1)
			end
			assert.same({ 15, 15, 15, 15, 31, 63, 127, 255, 300, 300 }, seen)
			assert.equal(0, h.clients(), "not found, no address: nothing to connect to")
		end)

		it("reconnects 15 s after a drop and believes a sleep across the gap (N6, N10)", function()
			local h = harness({ paired = true, props = { ["Room Automation"] = "On" },
				choices = { room = "own", source = PROXY } })
			h.connected({ power = 3 })
			fake.set_variable(ROOM, 1000, tostring(PROXY)) -- someone watches the Apple TV
			h.wait(31000)
			h.client:peer_close()
			h.pump()
			assert.equal(1, count(h.events(), "Connection Lost"))
			assert.equal("0", h.var("CONNECTED"))
			assert.equal("UNKNOWN", h.var("POWER_STATE"))
			assert.truthy(h.props.Status:find("trying again in 15 s", 1, true), h.props.Status)
			h.wait(14500)
			assert.equal(1, h.clients())
			assert.equal("waiting", h.a:snapshot().phase)
			h.wait(500)
			assert.equal("discover", h.a:snapshot().phase)
			h.answer(fx.box_a)
			h.link(fake_atv.new({ power = 1 })) -- it fell asleep meanwhile
			assert.equal("1", h.var("CONNECTED"))
			assert.is_true(contains(h.events(), "Apple TV Slept"), "asleep after awake is believed (N10)")
			h.wait(2000)
			assert.equal(1, #h.sent("ROOM_OFF"), "with the full Room Off Delay")
		end)

		it("takes an awake box after a gap for no wake (N10: a restart comes back awake)", function()
			local h = harness({ paired = true, props = { ["Room Automation"] = "On" },
				choices = { room = "own", source = PROXY } })
			h.connected({ power = 1 })
			h.wait(31000)
			h.client:peer_close()
			h.wait(15000)
			h.answer(fx.box_a)
			h.link(fake_atv.new({ power = 3 }))
			h.wait(30000)
			assert.is_false(contains(h.events(), "Apple TV Woke"))
			assert.same({}, h.sent("SELECT_VIDEO_DEVICE"))
			assert.equal("AWAKE", h.var("POWER_STATE"))
		end)

		it("counts a connection that ends within 30 s as a failure (G7)", function()
			local h = harness({ paired = true })
			h.connected({ power = 3 })
			for i = 1, 2 do
				h.wait(10000)
				h.client:peer_close()
				h.pump()
				assert.equal(i, h.a:snapshot().failures)
				h.wait(15000)
				h.answer(fx.box_a)
				h.link(fake_atv.new({ power = 3 }))
			end
			h.wait(31000)
			h.client:peer_close()
			h.pump()
			assert.equal(1, h.a:snapshot().failures, "one that held starts the count again")
		end)

		it("closes a stalled session and reconnects (N13, Q16: a probe every 15 s while awake)", function()
			local h = harness({ paired = true })
			h.connected({ power = 3 })
			h.box:stall()
			h.wait(34000)
			assert.equal("1", h.var("CONNECTED"))
			h.wait(1000)
			assert.equal("0", h.var("CONNECTED"))
			assert.equal(1, count(h.events(), "Connection Lost"))
			assert.truthy(h.props.Status:find("stopped answering", 1, true), h.props.Status)
		end)

		it("stops after three rejected pair-verifies, keeps the keys and asks for pairing (B4)", function()
			local h = harness({ paired = true })
			h.start()
			for i = 1, 3 do
				h.answer(fx.box_a)
				h.link(fake_atv.new({ verify = "m2_error" }))
				if i < 3 then
					assert.truthy(h.props.Status:find("refused this driver's pairing", 1, true), h.props.Status)
					assert.truthy(h.props.Status:find(i .. " of 3", 1, true), h.props.Status)
					h.wait(15000)
				end
			end
			assert.truthy(h.props.Status:find("run Pair With Apple TV again, or Reconnect Now", 1, true), h.props.Status)
			assert.equal(1, count(h.events(), "Pairing Needed"))
			assert.is_false(contains(h.events(), "Connection Lost"), "it never was connected")
			assert.equal("halted", h.a:snapshot().phase)
			assert.truthy(h.record().credentials, "the keys are kept")
			h.c4.advance(600000)
			assert.equal(3, h.clients(), "nothing on a timer once stopped")
			h.a:action("Reconnect Now")
			h.answer(fx.box_a)
			h.link(fake_atv.new({ power = 3 }))
			assert.equal("1", h.var("CONNECTED"))
		end)

		it("says when a different Apple TV answers (B6)", function()
			local h = harness({ paired = true })
			h.start()
			h.answer()
			h.link(fake_atv.new({ verify = "other_identity" }))
			assert.truthy(h.props.Status:find("A different Apple TV answers at 10.0.2.180, 1 of 3", 1, true),
				h.props.Status)
		end)

		it("tries at once when the room selects the Apple TV while it waits (N4), then wakes it (C2)", function()
			local h = harness({ paired = true, props = { ["Room Automation"] = "On" },
				choices = { room = "own", source = PROXY } })
			h.connected({ power = 1 })
			h.client:peer_close()
			h.pump()
			assert.equal("waiting", h.a:snapshot().phase)
			fake.set_variable(ROOM, 1000, tostring(PROXY))
			assert.equal("discover", h.a:snapshot().phase)
			h.answer(fx.box_a)
			h.link(fake_atv.new({ power = 1, hid_echo = true }))
			local hid = h.box:requests("_hidC")
			assert.equal(1, #hid)
			assert.equal(13, hid[1]._c._hidC)
			assert.equal("AWAKE", h.var("POWER_STATE"))
		end)

		it("talks to no Apple TV when the controller's crypto fails its self-test", function()
			local h = harness({ paired = true, crypto = { self_test = function() return nil, "SHA-512 mismatch" end } })
			h.start()
			assert.equal(0, #h.c4.calls_to("NetConnect"))
			assert.truthy(h.props.Status:find("crypto self-test (SHA-512 mismatch)", 1, true), h.props.Status)
			h.a:action("Pair With Apple TV")
			h.a:action("Reconnect Now")
			h.c4.advance(600000)
			assert.equal(0, #h.c4.calls_to("NetConnect"))
			assert.equal(0, h.clients())
		end)

		it("Reconnect Now starts again at once", function()
			local h = harness({ paired = true })
			h.connected({ power = 3 })
			h.a:action("Reconnect Now")
			assert.equal("closed", h.client.state)
			assert.equal("discover", h.a:snapshot().phase)
			h.answer(fx.box_a)
			h.link(fake_atv.new({ power = 3 }))
			assert.equal("1", h.var("CONNECTED"))
			assert.is_false(contains(h.events(), "Connection Lost"))
		end)
	end)

	describe("room", function()
		local function automated(box_opts, liveness_ms)
			local h = harness({ paired = true, props = { ["Room Automation"] = "On" },
				choices = { room = "own", source = PROXY, source_name = "Apple TV" } })
			if liveness_ms then require("atv.companion").LIVENESS_MS = liveness_ms end
			h.connected(box_opts)
			return h
		end

		it("turns the room on when the Apple TV wakes (R1, #19: at once), and off 2 s after it sleeps (S1, Q9)",
			function()
			local h = automated({ power = 1 })
			assert.equal("ASLEEP", h.var("POWER_STATE"))
			h.wait(21000) -- G4: no wake acts within 20 s of connecting
			h.box:push_power(3)
			h.pump()
			assert.is_true(contains(h.events(), "Apple TV Woke"))
			local select = h.sent("SELECT_VIDEO_DEVICE")
			assert.equal(1, #select)
			assert.equal(ROOM, select[1].id)
			assert.equal(PROXY, select[1].params.deviceid)
			assert.equal(tostring(PROXY), fake.variable_value(ROOM, 1000))
			assert.is_true(contains(h.events(), "Turned Room On"))
			assert.truthy(h.props["Last Action"]:find("^%d%d%d%d%-%d%d%-%d%d %d%d:%d%d:%d%d Turned the room on"),
				h.props["Last Action"])

			h.box:push_power(1)
			h.pump()
			assert.is_true(contains(h.events(), "Apple TV Slept"))
			h.wait(1500)
			assert.same({}, h.sent("ROOM_OFF"))
			h.wait(500)
			assert.equal(1, #h.sent("ROOM_OFF"))
			assert.equal("0", fake.variable_value(ROOM, 1000))
			assert.is_true(contains(h.events(), "Turned Room Off"))
			h.wait(11000)
			assert.same({}, h.box:requests("_hidC"), "our own Room Off sends the asleep box nothing")
		end)

		it("turns the room on at the Apple TV's early sign of a wake; Apple TV Woke waits for the push (#19)",
			function()
			local h = automated({ power = 1 })
			h.wait(21000)
			h.box:push_event("SupportedActions", { actions = {} })
			h.pump()
			assert.equal(1, #h.sent("SELECT_VIDEO_DEVICE"), "at once, about 4 s before the Awake")
			assert.equal(tostring(PROXY), fake.variable_value(ROOM, 1000))
			assert.is_true(contains(h.events(), "Turned Room On"))
			assert.is_false(contains(h.events(), "Apple TV Woke"))
			assert.equal("ASLEEP", h.var("POWER_STATE"))
			h.box:push_event("TopShelfItems")
			h.wait(4000)
			h.box:push_power(3)
			h.pump()
			assert.is_true(contains(h.events(), "Apple TV Woke"))
			assert.equal("AWAKE", h.var("POWER_STATE"))
			h.wait(20000)
			assert.equal(1, #h.sent("SELECT_VIDEO_DEVICE"), "the wake selects nothing again")
			assert.same({}, h.sent("ROOM_OFF"))
		end)

		it("marks an unchanged _iMC as a re-push, not a use (capture 2026-12-14)", function()
			local h = automated({ power = 3 })
			local seen = {}
			local on_box_event = h.a.room.on_box_event
			h.a.room.on_box_event = function(r, name, again)
				if name == "_iMC" then seen[#seen + 1] = again end
				return on_box_event(r, name, again)
			end
			h.box:push_event("_iMC", { _mcF = 511 }) -- as another client subscribing makes the box send
			h.box:push_event("_iMC", { _mcF = 511 })
			h.box:push_event("_iMC", { _mcF = 1 }) -- the flags changed: something happened on the box
			h.box:push_event("_iMC", { _mcF = 1 })
			h.pump()
			assert.same({ true, true, false, true }, seen)
		end)

		it("routes SupportedActions and TopShelfItems to the room only while the Apple TV is asleep (#19)",
			function()
			local h = automated({ power = 3 })
			local origins = {}
			local room_on_power = h.a.room.on_power
			h.a.room.on_power = function(r, state, origin)
				origins[#origins + 1] = origin
				return room_on_power(r, state, origin)
			end
			h.wait(21000)
			h.box:push_event("SupportedActions")
			h.box:push_event("TopShelfItems")
			h.box:push_event("NowPlayingInfo")
			h.pump()
			assert.same({}, origins, "awake: nothing routed")
			h.box:push_power(1)
			h.box:push_event("SupportedActions") -- the sleep's own burst, ~15 ms after its Asleep
			h.box:push_event("NowPlayingInfo")
			h.pump()
			assert.same({ "push", "early" }, origins)
			assert.same({}, h.sent("SELECT_VIDEO_DEVICE"), "within 2 s of the sleep the room ignores it")
			h.wait(3000)
			h.box:push_event("TopShelfItems")
			h.pump()
			assert.same({ "push", "early", "early" }, origins)
			assert.equal(1, #h.sent("SELECT_VIDEO_DEVICE"))
			assert.equal("ASLEEP", h.var("POWER_STATE"), "the session's power is not changed")
			h.wait(10000)
			assert.equal(1, #h.sent("ROOM_OFF"), "no Awake within 10 s: the room is turned off again")
			assert.truthy(h.props["Last Action"]:find("did not wake within 10 s of its early sign", 1, true),
				h.props["Last Action"])
		end)

		it("puts the Apple TV to sleep 5 s after a person's Room Off (C1, Q10; owner 2026-12-04)", function()
			local h = automated({ power = 3, hid_echo = true })
			fake.set_variable(ROOM, 1000, tostring(PROXY))
			h.wait(2000)
			fake.set_variable(ROOM, 1000, "0")
			h.wait(4500)
			assert.same({}, h.box:requests("_hidC"))
			h.wait(500)
			local hid = h.box:requests("_hidC")
			assert.equal(1, #hid)
			assert.equal(12, hid[1]._c._hidC)
			assert.is_true(contains(h.events(), "Put Apple TV To Sleep"))
			assert.equal("ASLEEP", h.var("POWER_STATE"))
			assert.same({}, h.sent("ROOM_OFF"), "the room is off already")
		end)

		it("#68: puts the Apple TV to sleep 20 s after the AirPlay session that woke it ends; the room follows",
			function()
			local h = automated({ power = 1, hid_echo = true })
			h.wait(21000) -- G4
			h.box:push_power(3) -- the phone's AirPlay connect woke it
			h.pump()
			assert.equal(1, #h.sent("SELECT_VIDEO_DEVICE"))
			h.wait(2000)
			h.net:online(h.binding)
			h.pump()
			assert.truthy(h.net:last_sent(h.binding):find("_airplay", 1, true), "the AirPlay record is asked for")
			h.answer(fx.airplay_a("0x38644"))
			assert.truthy(h.props["Last Action"]:find("AirPlay on the Apple TV it woke", 1, true),
				h.props["Last Action"])
			h.box:push_event("NowPlayingInfo") -- the session ends
			h.box:push_event("SupportedActions")
			h.pump()
			h.wait(2000)
			h.answer(fx.airplay_a("0x18644"))
			assert.truthy(h.props["Last Action"]:find("AirPlay ended", 1, true), h.props["Last Action"])
			-- h.answer ran the window on (MDNS_WINDOW_MS) after the answer started the 20 s.
			h.wait(20000 - h.transport.MDNS_WINDOW_MS - 500)
			assert.same({}, h.box:requests("_hidC"))
			h.wait(1000)
			local hid = h.box:requests("_hidC")
			assert.equal(1, #hid)
			assert.equal(12, hid[1]._c._hidC)
			assert.equal("ASLEEP", h.var("POWER_STATE"))
			h.wait(2500)
			assert.equal(1, #h.sent("ROOM_OFF"))
		end)

		it("#68: no AirPlay answer changes nothing; the box stays on", function()
			local h = automated({ power = 1, hid_echo = true })
			h.wait(21000)
			h.box:push_power(3)
			h.pump()
			h.wait(2000)
			h.answer() -- the window ends with no answer
			h.wait(60000)
			assert.same({}, h.box:requests("_hidC"))
			assert.equal("AWAKE", h.var("POWER_STATE"))
		end)

		it("wakes the Apple TV when the room selects it, and never selects it again (C2, R3, C5)", function()
			local h = automated({ power = 1, hid_echo = true })
			fake.set_variable(ROOM, 1000, tostring(PROXY))
			h.pump()
			local hid = h.box:requests("_hidC")
			assert.equal(1, #hid)
			assert.equal(13, hid[1]._c._hidC)
			assert.is_true(contains(h.events(), "Woke Apple TV"))
			assert.equal("AWAKE", h.var("POWER_STATE"))
			h.wait(2000)
			assert.same({}, h.sent("SELECT_VIDEO_DEVICE"))
		end)

		it("only reports while Room Automation is Off (D1, §5 rule 11)", function()
			local h = harness({ paired = true, choices = { room = "own", source = PROXY } })
			h.connected({ power = 1 })
			h.wait(21000)
			h.box:push_power(3)
			h.wait(2000)
			h.box:push_power(1)
			h.wait(6000)
			assert.is_true(contains(h.events(), "Apple TV Woke"))
			assert.is_true(contains(h.events(), "Apple TV Slept"))
			assert.same({}, h.sent("SELECT_VIDEO_DEVICE"))
			assert.same({}, h.sent("ROOM_OFF"))
			assert.truthy(h.props["Last Action"]:find("Room Automation is Off", 1, true), h.props["Last Action"])
		end)

		it("watches this device's room by default, unregistering each variable first (L2)", function()
			local h = harness()
			h.start()
			local order = {}
			for _, call in ipairs(h.c4.calls) do
				if call.name == "RegisterVariableListener" or call.name == "UnregisterVariableListener" then
					order[#order + 1] = call.name:sub(1, 1) .. call.args[1] .. ":" .. call.args[2]
				end
			end
			assert.same({ "U7:1000", "R7:1000", "U7:1010", "R7:1010", "U7:1026", "R7:1026", "U7:1027", "R7:1027",
				"U7:1030", "R7:1030" }, order)
			assert.equal(ROOM, h.a:snapshot().room_id)
		end)

		it("lists the rooms and the room's Watch sources by name, and keeps each choice by id (L8)", function()
			local h = harness()
			fake.add_room(8, "Room B")
			fake.project.rooms[8].watch = { { id = PROXY, type = "HDMI" } }
			h.start()
			assert.same({ "This device's room (Room A)", "Room A", "Room B" }, h.list("Room"))
			assert.equal("This device's room (Room A)", h.props.Room)
			assert.same({ "None", "Apple TV", "Xbox" }, h.list("Apple TV Source"))
			assert.equal("None", h.props["Apple TV Source"])

			h.set("Room", "Room B")
			assert.equal(8, h.a:snapshot().room_id)
			assert.is_nil(h.c4.listeners["7:1000"])
			assert.is_true(h.c4.listeners["8:1000"])
			assert.same({ "None", "Apple TV" }, h.list("Apple TV Source"))
			h.set("Apple TV Source", "Apple TV")
			assert.equal(PROXY, h.a:snapshot().source_id)
			local saved = h.c4.persist["app.choices"]
			assert.equal(8, saved.room)
			assert.equal("Room B", saved.room_name)
			assert.equal(PROXY, saved.source)

			-- Renamed, then a restart: still followed, by id.
			fake.rename_room(8, "Den")
			h.a:destroy()
			local again = h.app.new()
			h.env.OnWatchedVariableChanged = function(d, v, val) again:watched(d, v, val) end
			again:init()
			again:late_init()
			assert.equal("Den", h.props.Room)
			assert.equal(8, again:snapshot().room_id)
			assert.equal("Apple TV", h.props["Apple TV Source"])
		end)

		it("says so when the chosen room was deleted, and follows no room (L9)", function()
			local h = harness({ choices = { room = 99, room_name = "Gone" } })
			h.start()
			assert.equal("Gone (deleted room 99)", h.props.Room)
			assert.is_nil(h.a:snapshot().room_id)
			assert.truthy(h.props.Status:find("the chosen Room no longer exists", 1, true), h.props.Status)
		end)

		it("asks for the Apple TV Source while Room Automation is On without one", function()
			local h = harness({ props = { ["Room Automation"] = "On" } })
			h.start()
			assert.truthy(h.props.Status:find("(choose the Apple TV Source)", 1, true), h.props.Status)
			h.set("Apple TV Source", "Apple TV")
			assert.is_nil(h.props.Status:find("choose the Apple TV Source", 1, true), h.props.Status)
		end)
	end)

	-- #42: the Office box (tvOS 26.6.1) kept its session and its other events
	-- but pushed no SystemStatus/TVSystemStatus for hours.
	describe("self-healing (#42)", function()
		local function automated(box_opts, liveness_ms)
			local h = harness({ paired = true, props = { ["Room Automation"] = "On" },
				choices = { room = "own", source = PROXY, source_name = "Apple TV" } })
			if liveness_ms then require("atv.companion").LIVENESS_MS = liveness_ms end
			h.connected(box_opts)
			return h
		end

		local function fetches(h)
			return #h.box:requests("FetchAttentionState")
		end

		it("asks the box 10 s after its Wake when no awake push came, and the room goes on from its answer",
			function()
			local h = automated({ power = 1, hid_echo = true, power_pushes = false })
			assert.equal("ASLEEP", h.var("POWER_STATE"))
			local interests = #h.box:requests("_interest")
			fake.set_variable(ROOM, 1000, tostring(PROXY)) -- the room selects the Apple TV (C2)
			h.pump()
			local hid = h.box:requests("_hidC")
			assert.equal(1, #hid)
			assert.equal(13, hid[1]._c._hidC)
			assert.equal(3, h.box.power, "the box woke, but pushed nothing")
			assert.equal("ASLEEP", h.var("POWER_STATE"))
			local before = fetches(h)
			h.wait(9500)
			assert.equal(before, fetches(h))
			h.wait(500)
			assert.equal(before + 1, fetches(h))
			assert.equal(interests + 2, #h.box:requests("_interest"), "registered again for the power events")
			assert.equal("AWAKE", h.var("POWER_STATE"))
			assert.is_true(contains(h.events(), "Apple TV Woke"))
			assert.same({}, h.sent("SELECT_VIDEO_DEVICE"), "the room is on the Apple TV already")
			-- The room goes on from the awake state: a person's Room Off puts the box to sleep (C1).
			fake.set_variable(ROOM, 1000, "0")
			h.wait(5000)
			hid = h.box:requests("_hidC")
			assert.equal(2, #hid)
			assert.equal(12, hid[2]._c._hidC)
		end)

		it("#52: a Wake that did not take (the check finds the box asleep) turns the room off after Room Off Delay",
			function()
			local h = automated({ power = 1, hid_echo = false, power_pushes = false })
			fake.set_variable(ROOM, 1000, tostring(PROXY)) -- the room selects the Apple TV (C2)
			h.pump()
			assert.equal(1, #h.box:requests("_hidC"), "the driver sent its Wake")
			assert.equal(1, h.box.power, "the box stayed asleep")
			local before = fetches(h)
			h.wait(10000)
			assert.equal(before + 1, fetches(h), "the #42 check asked the box")
			assert.equal("ASLEEP", h.var("POWER_STATE"))
			assert.same({}, h.sent("ROOM_OFF"))
			h.wait(2000) -- Room Off Delay
			assert.equal(1, #h.sent("ROOM_OFF"))
		end)

		it("asks nothing after a Wake whose awake push comes", function()
			local h = automated({ power = 1, hid_echo = true })
			fake.set_variable(ROOM, 1000, tostring(PROXY))
			h.pump()
			assert.equal("AWAKE", h.var("POWER_STATE"))
			local before = fetches(h)
			h.wait(14000) -- the first liveness probe is due 15 s after the wake
			assert.equal(before, fetches(h))
		end)

		it("asks the box when it sends another event while believed asleep, and turns the room on at its wake",
			function()
			local h = automated({ power = 1, power_pushes = false })
			h.wait(21000) -- G4: no wake acts within 20 s of connecting
			h.box:push_power(3) -- woken with the Siri Remote: no push
			h.box:push_event("_iMC")
			h.pump()
			local before = fetches(h)
			h.wait(1000)
			assert.equal(before, fetches(h), "a 1.5 s grace for a push first")
			h.wait(500)
			assert.equal(before + 1, fetches(h))
			assert.equal("AWAKE", h.var("POWER_STATE"))
			assert.is_true(contains(h.events(), "Apple TV Woke"))
			assert.equal(1, #h.sent("SELECT_VIDEO_DEVICE"))
			assert.equal(tostring(PROXY), fake.variable_value(ROOM, 1000))
			-- A sleep it does not push either: the liveness probe sees it (Q16), believed (N10).
			h.box:push_power(1)
			h.wait(15000)
			assert.equal("ASLEEP", h.var("POWER_STATE"))
			assert.is_true(contains(h.events(), "Apple TV Slept"))
			h.wait(2000)
			assert.equal(1, #h.sent("ROOM_OFF"))
		end)

		it("keeps the room its early sign turned on when the wake comes only through a check (#19)", function()
			local h = automated({ power = 1, power_pushes = false })
			h.wait(21000)
			h.box:push_power(3)
			h.box:push_event("SupportedActions")
			h.box:push_event("TopShelfItems")
			h.pump()
			assert.equal(1, #h.sent("SELECT_VIDEO_DEVICE"), "the early sign acts at once, as before")
			local before = fetches(h)
			h.wait(5500)
			assert.equal(before, fetches(h), "an early sign's Awake comes ~4 s later: 6 s of grace")
			h.wait(500)
			assert.equal(before + 1, fetches(h))
			assert.equal("AWAKE", h.var("POWER_STATE"))
			assert.is_true(contains(h.events(), "Apple TV Woke"))
			h.wait(10000)
			assert.same({}, h.sent("ROOM_OFF"), "the check confirmed the wake: the room stays on")
			assert.equal(1, #h.sent("SELECT_VIDEO_DEVICE"))
		end)

		it("#76: a wake the box did not push, found by the next liveness probe, turns the room on", function()
			local h = automated({ power = 1, power_pushes = false })
			fake.set_variable(ROOM, 1000, "0")
			h.pump()
			assert.equal("ASLEEP", h.var("POWER_STATE"))
			h.wait(25000) -- past the connect's quiet window (G5)
			h.box.power = 3 -- woke without a push and without any other event
			h.wait(15500)
			assert.equal("AWAKE", h.var("POWER_STATE"))
			assert.is_true(contains(h.events(), "Apple TV Woke"))
			assert.equal(1, #h.sent("SELECT_VIDEO_DEVICE"), h.props["Last Action"]) -- taken as its push
		end)

		it("#76: a half-dead session while asleep is found within two probes and reconnected", function()
			local h = automated({ power = 1 })
			h.box:stall()
			h.wait(36000)
			assert.equal("UNKNOWN", h.var("POWER_STATE"))
			assert.equal("0", h.var("CONNECTED"))
		end)

		it("asks nothing new while the box is awake, or while its pushes flow", function()
			-- #76: liveness runs asleep too: off here, so the counts are the connect's fetch and checks
			local h = automated({ power = 3 }, 3600000)
			h.wait(16000)
			assert.equal(1, fetches(h), "the connect's")
			for _, name in ipairs({ "NowPlayingInfo", "_iMC", "SupportedActions", "SiriStatus" }) do
				h.box:push_event(name)
			end
			h.wait(7000)
			assert.equal(1, fetches(h), "awake: liveness covers it (Q16)")
			h.box:push_power(1)
			h.box:push_event("SupportedActions") -- the sleep's own burst, ~15 ms after its Asleep
			h.box:push_event("NowPlayingInfo")
			h.wait(60000)
			assert.equal(1, fetches(h), "events right after a push: the pushes flow")
			assert.equal(3, #h.box:requests("_interest"))
			-- A remote wake that pushes: its early sign's Awake comes within the grace.
			h.box:push_event("SupportedActions")
			h.wait(4000)
			h.box:push_power(3)
			h.wait(5000)
			assert.equal(1, fetches(h))
			assert.equal("1", h.var("CONNECTED"))
		end)

		it("reconnects at once when the box does not answer a check, and backs off if it happens again", function()
			local h = automated({ power = 1, power_pushes = false })
			h.wait(21000)
			h.box:stall()
			h.box:push_event("_iMC")
			h.pump()
			h.wait(1500) -- the check goes out
			assert.equal("1", h.var("CONNECTED"))
			h.wait(5000) -- unanswered
			assert.equal("0", h.var("CONNECTED"))
			assert.equal(1, count(h.events(), "Connection Lost"))
			assert.truthy(h.props["Last Action"]:find("did not answer a check of its state", 1, true),
				h.props["Last Action"])
			assert.equal("discover", h.a:snapshot().phase, "at once, no back-off")
			h.answer(fx.box_a)
			h.link(fake_atv.new({ power = 1, power_pushes = false }))
			assert.equal("1", h.var("CONNECTED"))
			assert.equal(2, h.clients())
			-- Again within 30 s: the back-off as for any other end (N6).
			h.box:stall()
			h.box:push_event("_iMC")
			h.pump()
			h.wait(6500)
			assert.equal("0", h.var("CONNECTED"))
			assert.equal("waiting", h.a:snapshot().phase)
			assert.truthy(h.props.Status:find("trying again in 15 s", 1, true), h.props.Status)
		end)
	end)

	describe("Composer surface", function()
		it("adds its three variables, in order, in OnDriverInit", function()
			local h = harness()
			h.a:init()
			assert.same({ "POWER_STATE", "AWAKE", "CONNECTED" }, h.c4.variable_names)
			assert.equal("STRING", h.c4.variables.POWER_STATE.type)
			assert.equal("BOOL", h.c4.variables.AWAKE.type)
			assert.equal("BOOL", h.c4.variables.CONNECTED.type)
			assert.is_true(h.c4.variables.CONNECTED.read_only)
		end)

		it("answers its conditionals from the state; unknown is not awake (F3, Q11)", function()
			local h = harness({ paired = true })
			h.start()
			assert.is_false(h.a:test_condition("BOOL_AWAKE", { VALUE = "True" }))
			assert.is_true(h.a:test_condition("BOOL_AWAKE", { VALUE = "False" }))
			assert.is_false(h.a:test_condition("BOOL_CONNECTED", { VALUE = "True" }))
			h.answer(fx.box_a)
			h.link(fake_atv.new({ power = 2 })) -- the screensaver counts as on
			assert.is_true(h.a:test_condition("BOOL_AWAKE", { VALUE = "True" }))
			assert.is_true(h.a:test_condition("BOOL_CONNECTED", {}))
			assert.is_false(h.a:test_condition("BOOL_CONNECTED", { VALUE = "False" }))
			assert.is_false(h.a:test_condition("SOMETHING_ELSE", {}))
		end)

		it("keeps the pairing's secret key out of every line the dev loop ships", function()
			local h = harness({ paired = true })
			local redact = h.a:redactor()
			assert.equal("no secret here", redact("no secret here"))
			h.start()
			local line = redact("ltsk " .. PV.verify.client_sign)
			assert.is_nil(line:find(PV.verify.client_sign, 1, true), line)
		end)

		it("runs late init again without starting anything twice", function()
			local h = harness()
			h.start()
			h.a:late_init()
			assert.equal(1, #h.c4.calls_to("NetConnect"), "one mDNS window")
			assert.equal(3, #h.c4.calls_to("AddVariable"))
			assert.equal(5, #h.c4.calls_to("RegisterVariableListener"), "the room is watched once")
		end)

		it("stops cleanly: the session closed, the room unwatched, no timer left, deaf afterwards (L3, L12)", function()
			local h = harness({ paired = true })
			h.connected({ power = 3 })
			h.a:destroy()
			h.pump()
			assert.equal("closed", h.client.state)
			assert.is_true(h.box.session_stopped, "the clean disconnect of research 7.11")
			assert.same({}, h.c4.active_timers())
			assert.is_nil(h.c4.listeners["7:1000"])
			h.a:action("Reconnect Now")
			h.a:property("Room Automation", "On")
			h.a:watched(ROOM, 1000, tostring(PROXY))
			assert.equal(1, h.clients())
			assert.same({}, h.c4.active_timers())
		end)
	end)
end)
