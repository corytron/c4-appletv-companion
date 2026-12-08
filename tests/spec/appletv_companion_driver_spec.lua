-- The Apple TV Power Companion driver (#2, docs/v1-design.md section 4): its
-- driver.xml, how driver.lua routes Director's entry points to atv/app.lua
-- (whose own behaviour is tests/spec/app_spec.lua's), the build kind (the Hue
-- project's I-4 to I-6) and the dev loop's hook, which has the Modern Forms
-- fan driver's shape (the scaffold's, #1, docs/scaffold-design.md section 4).
-- The checks every driver passes are in drivers_spec.lua. Ported from corytron/c4-awolvision-driver@33f0eb4
-- tests/spec/awol_projector_driver_spec.lua (that project's scaffold spec,
-- itself from corytron/c4-modernforms-driver, tests/spec/fan_driver_spec.lua
-- at 8c47453), with this driver's names and the dev server's port.

local fake = require("helpers.fake_c4")
local fake_net = require("helpers.fake_net")
local fake_atv = require("helpers.fake_atv")
local fx = require("fixtures.mdns_replies")
local log = require("common.log")

local DRIVER = "appletv_companion"
local NAME = "Apple TV Power Companion"
local PREFIX = "Apple TV Power Companion"
-- tools/devserver.py on the development VM (placeholder address, the
-- project's dev-server port), and a second one.
local DEV_SERVER = "192.0.2.7:8083"
local OTHER_SERVER = "192.0.2.9:8083"

local function quiet()
	log.sink = function() end
end

local function capture_log()
	local lines = {}
	log.sink = function(line) lines[#lines + 1] = line end
	return lines
end

local function read(path)
	local file = assert(io.open(path))
	local text = file:read("*a")
	file:close()
	return text
end

local function field(body, tag)
	return body and body:match("<" .. tag .. ">(.-)</" .. tag .. ">")
end

-- A controller where the driver cannot open its mDNS binding (no dynamic
-- network calls): the specs that count the version look's timers see none
-- of the discovery's (atv/transport.lua answers "no CreateNetworkConnection").
local function offline(c4)
	c4.CreateNetworkConnection = nil
	return c4
end

local function delays(c4)
	local out = {}
	for _, timer in ipairs(c4.active_timers()) do out[#out + 1] = timer.delay end
	table.sort(out)
	return out
end

-- `fn()` with the package module `name` answered by `loader` (a function
-- returning the module, or raising as a missing or broken one does; nil:
-- whatever the search path finds); the real module comes back afterwards.
-- Returns what `fn` returns.
local function with_module(name, loader, fn)
	package.loaded[name] = nil
	package.preload[name] = loader
	local ok, result = pcall(fn)
	package.preload[name] = nil
	package.loaded[name] = nil
	assert(ok, result)
	return result
end

local function with_devloop(loader, fn)
	return with_module("common.devloop", loader, fn)
end

-- `fn()` in a package of the given kind: tools/build.sh writes
-- common/build_kind.lua, "dev" or "release", into every package.
local function with_build_kind(kind, fn)
	return with_module("common.build_kind", function() return kind end, fn)
end

-- A stand-in dev loop recording the calls the driver makes, in order.
local function stub_devloop()
	local stub = { calls = {} }
	function stub.start(host)
		stub.calls[#stub.calls + 1] = { "start", host }
		return true
	end
	function stub.stop()
		stub.calls[#stub.calls + 1] = { "stop" }
	end
	function stub.set_signed_commands(handlers)
		stub.signed = handlers
	end
	return stub
end

-- `fn()` with print replaced by a recorder; returns the lines printed.
local function with_print(fn)
	local printed = {}
	local real_print = _G.print
	_G.print = function(...) printed[#printed + 1] = table.concat({ ... }, " ") end
	local ok, err = pcall(fn)
	_G.print = real_print
	assert(ok, err)
	return printed
end

describe("Apple TV Power Companion driver", function()
	before_each(quiet)
	after_each(function()
		log.set_debug(false)
		log.set_prefix(nil)
	end)

	describe("driver.xml", function()
		local xml = read("src/" .. DRIVER .. "/driver.xml")
		local bare = xml:gsub("<!%-%-.-%-%->", "")

		it("is a combo driver with minimum OS 3.4.1, the first with lua-openssl", function()
			assert.equal(NAME, field(bare, "name"))
			assert.equal("corytron (community)", field(bare, "manufacturer"))
			assert.equal("Apple TV Power Companion", field(bare, "model"))
			assert.equal("c4-appletv-companion", field(bare, "creator"))
			assert.equal("ip", field(bare, "controlmethod"))
			assert.equal("true", field(bare, "combo"))
			-- The proxy entry keeps the name it was first installed with: the 1.0 rename (#34)
			-- changed the driver's name, never its proxy, since a proxy changed in an update
			-- corrupts the projects that hold the driver (Fundamentals 14/_2).
			assert.truthy(bare:find('<proxy name="Apple TV Companion">appletv_companion</proxy>', 1, true))
			assert.equal("3.4.1", field(bare, "minimum_os_version"))
			assert.truthy(xml:find("lua-openssl", 1, true), "the comment says why")
		end)

		it("leaves the Control4 proxy to the design, and says why", function()
			for _, proxy in ipairs({ ">media_player<", ">avswitch<", ">tv<", "proxybindingid" }) do
				assert.is_nil(bare:find(proxy, 1, true), proxy)
			end
			assert.truthy(xml:find("can never change its proxy", 1, true), "the comment gives the reason")
		end)

		it("has no connections, capabilities or commands (it has no proxy)", function()
			for _, tag in ipairs({ "connections", "capabilities", "commands" }) do
				assert.is_nil(bare:find("<" .. tag, 1, true), tag)
			end
		end)

		it("names its Composer icons, and the package ships them (#34)", function()
			assert.equal("images/devices_sm/appletv_companion_16.png", bare:match('<small image_source="c4z">(.-)</small>'))
			assert.equal("images/devices_lg/appletv_companion_32.png", bare:match('<large image_source="c4z">(.-)</large>'))
			for _, path in ipairs({ "src/appletv_companion/www/images/devices_sm/appletv_companion_16.png",
				"src/appletv_companion/www/images/devices_lg/appletv_companion_32.png" }) do
				local f = io.open(path, "rb")
				assert.truthy(f, path)
				assert.equal("\137PNG", f:read(4))
				f:close()
			end
		end)

		it("declares the v1 actions, events and conditionals (docs/v1-design.md section 4)", function()
			local actions, events, conditionals = {}, {}, {}
			for body in bare:gmatch("<action>(.-)</action>") do actions[#actions + 1] = field(body, "name") end
			for body in bare:gmatch("<event>(.-)</event>") do events[#events + 1] = field(body, "name") end
			for body in bare:gmatch("<conditional>(.-)</conditional>") do
				conditionals[#conditionals + 1] = field(body, "name")
			end
			assert.same({ "Pair With Apple TV", "Forget Pairing", "Reconnect Now" }, actions)
			assert.same({ "Apple TV Woke", "Apple TV Slept", "Turned Room On", "Turned Room Off", "Put Apple TV To Sleep",
				"Woke Apple TV", "Connection Lost", "Pairing Needed" }, events)
			assert.same({ "BOOL_AWAKE", "BOOL_CONNECTED" }, conditionals)
		end)

		it("declares the v1 properties, and Dev Server in development builds only", function()
			local names = {}
			for body in bare:gmatch("<property>(.-)</property>") do names[#names + 1] = field(body, "name") end
			assert.same({ "Driver Version", "Status", "Power", "Last Action", "Apple TV Found", "Apple TV Box",
				"Pairing PIN", "Address", "Room", "Apple TV Source", "Room Automation", "Switch From Another Source",
				"Room Off Delay (s)", "Sleep At Room Off",
				"Wake On Room Select", "Sleep After AirPlay (s)", "Debug Mode", "Dev Server" }, names)
			local block = xml:match("<!%-%- DEV%-ONLY BEGIN.-<!%-%- DEV%-ONLY END %-%->")
			assert.truthy(block and block:find("<name>Dev Server</name>", 1, true))
		end)

		it("defaults Room Off Delay (s) to the room's own default, 2 s (Q9; owner 2026-12-04, #19)", function()
			local delay
			for body in bare:gmatch("<property>(.-)</property>") do
				if field(body, "name") == "Room Off Delay (s)" then delay = body end
			end
			assert.truthy(delay)
			assert.equal("2", field(delay, "default"))
			local room = require("atv.room") -- .busted puts src/appletv_companion on the path
			assert.equal(room.ROOM_OFF_DELAY_DEFAULT_S, tonumber(field(delay, "default")))
			assert.equal("0", field(delay, "minimum"))
			assert.equal(tostring(room.ROOM_OFF_DELAY_MAX_S), field(delay, "maximum"))
		end)
	end)

	describe("startup", function()
		it("only adds its variables before late init, then shows its version with Debug Mode off", function()
			local env, c4 = fake.load_driver(DRIVER, {})
			env.OnDriverInit("DIT_ADDING")
			-- UpdateProperty, SetTimer and GetDriverConfigInfo are not safe
			-- before late init [API 22_miscellaneous/_25.2-SafeUsageTable.md];
			-- AddVariable belongs there, always in the same order [API 36_variable/_1].
			local names = {}
			for _, call in ipairs(c4.calls) do names[#names + 1] = call.name .. " " .. tostring(call.args[1]) end
			assert.same({ "AddVariable POWER_STATE", "AddVariable AWAKE", "AddVariable CONNECTED" }, names)
			env.OnDriverLateInit("DIT_ADDING")
			assert.equal("1", env.Properties["Driver Version"])
			assert.same({ "Driver Version", "1" }, c4.calls_to("UpdateProperty")[1])
			assert.equal("Not paired: run the action Pair With Apple TV", env.Properties.Status)
			assert.is_false(log.enabled("debug"))
			assert.same({ 1500 }, delays(c4), "only the mDNS window, waiting for its binding")
		end)

		it("applies a Debug Mode already On at late init, and follows its changes", function()
			local env = fake.load_driver(DRIVER, { ["Debug Mode"] = "On" })
			env.OnDriverLateInit("DIT_STARTUP")
			assert.is_true(log.enabled("debug"))
			env.Properties["Debug Mode"] = "Off"
			env.OnPropertyChanged("Debug Mode")
			assert.is_false(log.enabled("debug"))
		end)

		it("logs with its own prefix", function()
			local env = fake.load_driver(DRIVER, { ["Debug Mode"] = "On" })
			env.OnDriverLateInit("DIT_STARTUP")
			local lines = capture_log()
			env.ExecuteCommand("LUA_ACTION", { ACTION = "Some Action" })
			assert.same({ "[DEBUG] " .. PREFIX .. ": ExecuteCommand LUA_ACTION Some_Action",
				"[DEBUG] " .. PREFIX .. ": no command handler for Some_Action" }, lines)
		end)

		it("looks at its version again at 5 s and 10 s while Director answers nothing", function()
			local env, c4 = fake.load_driver(DRIVER, {})
			offline(c4)
			c4.config_info.version = ""
			env.OnDriverLateInit("DIT_ADDING")
			assert.equal("", env.Properties["Driver Version"])
			assert.same({ 5000 }, delays(c4))
			c4.fire_timers()
			assert.same({ 10000 }, delays(c4))
			c4.config_info.version = "7"
			c4.fire_timers()
			assert.equal("7", env.Properties["Driver Version"])
			assert.same({}, delays(c4), "found: no third look")
		end)

		it("gives up after the third look", function()
			local env, c4 = fake.load_driver(DRIVER, {})
			offline(c4)
			c4.config_info.version = ""
			env.OnDriverLateInit("DIT_ADDING")
			c4.fire_timers()
			c4.fire_timers()
			assert.same({}, delays(c4))
			assert.equal("", env.Properties["Driver Version"])
			assert.equal(3, #c4.calls_to("GetDriverConfigInfo"))
		end)

		it("shows the build's own stamp when Director answers the lookup with nothing", function()
			with_module("common.build_version", function() return "196" end, function()
				local env, c4 = fake.load_driver(DRIVER, {})
				offline(c4)
				c4.config_info.version = ""
				env.OnDriverLateInit("DIT_ADDING")
				assert.equal("196", env.Properties["Driver Version"])
				assert.same({}, delays(c4))
			end)
		end)

		it("keeps one look pending when late init runs again, and stops it on destroy", function()
			local env, c4 = fake.load_driver(DRIVER, {})
			offline(c4)
			c4.config_info.version = ""
			env.OnDriverLateInit("DIT_STARTUP")
			c4.fire_timers()
			assert.same({ 10000 }, delays(c4))
			env.OnDriverLateInit("DIT_UPDATING")
			assert.same({ 5000 }, delays(c4), "the pending look was replaced")
			env.OnDriverDestroyed("DIT_UPDATING")
			assert.same({}, delays(c4))
			c4.config_info.version = "7"
			assert.equal(0, c4.fire_timers())
			assert.equal("", env.Properties["Driver Version"], "no stray write after the destroy")
			assert.has_no.errors(function() env.OnDriverDestroyed("DIT_UPDATING") end, "nothing pending is fine")
		end)

		it("ignores commands, proxy messages and properties it has no handler for", function()
			local env, c4 = fake.load_driver(DRIVER, {})
			env.OnDriverLateInit("DIT_STARTUP")
			c4.calls = {}
			local lines = capture_log()
			assert.has_no.errors(function()
				env.ExecuteCommand("LUA_ACTION", { ACTION = "Some Action" })
				env.ExecuteCommand("DEV_RELOAD", {})
				env.ReceivedFromProxy(5001, "ON", {})
				env.OnPropertyChanged("Driver Version")
			end)
			assert.same({}, c4.calls)
			assert.same({}, lines)
		end)

		it("unpaired, it only asks the network for Apple TVs: one mDNS window, no TCP, no room command", function()
			local env, c4 = fake.load_driver(DRIVER, {})
			env.OnDriverInit("DIT_ADDING")
			env.OnDriverLateInit("DIT_ADDING")
			assert.same({}, c4.transfers)
			assert.same({ { 6353, "224.0.0.251" } }, c4.calls_to("CreateNetworkConnection"))
			assert.same({ { 6353, 5353, "UDP" } }, c4.calls_to("NetConnect"))
			assert.same({}, c4.calls_to("SendToProxy"))
			local commands = {}
			for _, m in ipairs(c4.sent) do commands[#commands + 1] = m.command end
			assert.same({ "GET_WATCH_DEVICES" }, commands, "the room's source list, read-only (K4)")
			c4.fire_timers()
			assert.equal(1, #c4.calls_to("SendToNetwork"), "the question goes out once the window opens")
		end)
	end)

	describe("the companion (atv/app.lua) behind driver.lua", function()
		local ROOM, PROXY, BINDING = 7, 9002, 6353

		-- The fixtures' pairing with box A, stored as a pairing would store it.
		local function seed(c4)
			local creds = fake_atv.credentials()
			creds.rp_id = "aaaaaaaaaa01"
			assert(require("atv.store").new({ c4 = c4 }):save({ credentials = creds, identity = fx.ID_A,
				address = "10.0.2.180", port = fx.PORT_A }))
			return creds
		end

		it("routes the actions and the conditionals; a bare command of an action's name is no action", function()
			local env, c4 = fake.load_driver(DRIVER, {}, { crypto = true })
			env.OnDriverInit("DIT_ADDING")
			env.OnDriverLateInit("DIT_ADDING")
			env.ExecuteCommand("LUA_ACTION", { ACTION = "Pair With Apple TV" })
			assert.equal("Looking for Apple TVs on the network", env.Properties.Status)
			assert.equal(1, #c4.calls_to("NetConnect"), "it joins the window late init opened")
			env.ExecuteCommand("LUA_ACTION", { ACTION = "Reconnect Now" })
			assert.truthy(env.Properties["Last Action"]:find("a pairing is running", 1, true))
			env.ExecuteCommand("Forget Pairing", {})
			assert.equal("Looking for Apple TVs on the network", env.Properties.Status, "common/dispatch.lua's rule")
			assert.is_false(env.TestCondition("BOOL_CONNECTED", { VALUE = "True" }))
			assert.is_true(env.TestCondition("BOOL_CONNECTED", { VALUE = "False" }))
			assert.is_false(env.TestCondition("BOOL_AWAKE", { VALUE = "True" }))
			assert.is_false(env.TestCondition("NO_SUCH_CONDITIONAL", {}))
			assert.has_no.errors(function()
				env.ReceivedFromNetwork(6001, 1234, "not the transport's")
				env.OnConnectionStatusChanged(6001, 1234, "ONLINE")
				env.OnWatchedVariableChanged(12345, 1000, "1")
			end)
		end)

		it("connects to the paired box and turns the room on at a wake, through Director's entry points", function()
			local env, c4 = fake.load_driver(DRIVER, { ["Room Automation"] = "On" }, { crypto = true })
			seed(c4)
			local net = fake_net.install(c4)
			net:route(env) -- the driver's ReceivedFromNetwork and OnConnectionStatusChanged
			fake.project.devices[PROXY] = { name = "Apple TV", room_id = ROOM, c4i = "media_player.c4i",
				driver_name = "Apple TV" }
			fake.project.rooms[ROOM].watch = { { id = PROXY, type = "HDMI" } }
			env.OnDriverInit("DIT_STARTUP")
			env.OnDriverLateInit("DIT_STARTUP")
			env.Properties["Apple TV Source"] = "Apple TV"
			env.OnPropertyChanged("Apple TV Source")

			net:online(BINDING)
			net:answer(BINDING, fx.box_a)
			c4.advance(3000)
			local client = net:last_client()
			assert.equal("10.0.2.180", client.host)
			client:accept()
			local box = fake_atv.new({ power = 1 })
			box:attach(function(bytes)
				if client.state == "open" then client:push(bytes) end
			end, function() end)
			local function pump()
				for _ = 1, 200 do
					net:flush()
					local moved = false
					local out = client:take()
					if out ~= "" then
						box:feed(out)
						moved = true
					end
					if #box.outbox > 0 then
						box:flush()
						moved = true
					end
					if fake.pump() > 0 then moved = true end
					if not moved and #net.pending == 0 then return end
				end
				error("pump: runaway")
			end
			local function wait(ms)
				while ms > 0 do
					local step = math.min(500, ms)
					c4.advance(step)
					ms = ms - step
					pump()
				end
			end
			pump()
			assert.is_true(env.TestCondition("BOOL_CONNECTED", { VALUE = "True" }))
			assert.is_false(env.TestCondition("BOOL_AWAKE", { VALUE = "True" }))
			assert.equal("Asleep", env.Properties.Power)
			assert.equal("1", c4.variables.CONNECTED.value)

			wait(21000)
			box:push_power(3)
			pump()
			wait(1000)
			assert.same({ "Apple TV Woke", "Turned Room On" }, c4.events_fired)
			assert.equal(tostring(PROXY), fake.variable_value(ROOM, 1000))
			assert.is_true(env.TestCondition("BOOL_AWAKE", { VALUE = "True" }))
			assert.equal("AWAKE", c4.variables.POWER_STATE.value)

			env.OnDriverDestroyed("DIT_UPDATING")
			assert.equal("closed", client.state)
			assert.same({}, c4.active_timers())
		end)

		it("hands the dev loop the store's redactor, which knows the pairing's secret key", function()
			local stub = stub_devloop()
			function stub.set_redactor(fn)
				stub.redactor = fn
			end
			with_devloop(function() return stub end, function()
				local env, c4 = fake.load_driver(DRIVER, {}, { crypto = true })
				local creds = seed(offline(c4))
				assert.equal("function", type(stub.redactor))
				env.OnDriverInit("DIT_STARTUP")
				env.OnDriverLateInit("DIT_STARTUP")
				local secret = fake_atv.hex(creds.ltsk)
				local line = stub.redactor("ltsk " .. secret)
				assert.is_nil(line:find(secret, 1, true), line)
				env.OnDriverDestroyed("DIT_UPDATING")
				assert.same({}, c4.active_timers())
			end)
		end)
	end)

	describe("build kind", function()
		it("a dev build's Driver Version reads <build>-dev, Director's number or the stamp alike", function()
			with_build_kind("dev", function()
				local env = fake.load_driver(DRIVER, {})
				env.OnDriverLateInit("DIT_ADDING")
				assert.equal("1-dev", env.Properties["Driver Version"])
				with_module("common.build_version", function() return "196" end, function()
					local again = fake.load_driver(DRIVER, {})
					again.C4.config_info.version = ""
					again.OnDriverLateInit("DIT_ADDING")
					assert.equal("196-dev", again.Properties["Driver Version"])
				end)
			end)
		end)

		it("a dev build keeps a version that says -dev already as it is", function()
			with_build_kind("dev", function()
				local env, c4 = fake.load_driver(DRIVER, {})
				c4.config_info.version = "196-dev"
				env.OnDriverLateInit("DIT_ADDING")
				assert.equal("196-dev", env.Properties["Driver Version"])
			end)
		end)

		it("a dev build leaves the Lua command window as dp3 opened it", function()
			with_build_kind("dev", function()
				local env, c4 = fake.load_driver(DRIVER, {})
				env.OnDriverInit("DIT_ADDING")
				assert.same({}, c4.calls_to("AllowExecute"))
			end)
		end)

		it("a release build locks the Lua command window in OnDriverInit and shows the bare number", function()
			with_build_kind("release", function()
				local env, c4 = fake.load_driver(DRIVER, {})
				env.OnDriverInit("DIT_ADDING")
				assert.same({ { "AllowExecute", false }, { "AddVariable", "POWER_STATE" }, { "AddVariable", "AWAKE" },
					{ "AddVariable", "CONNECTED" } }, (function()
					local out = {}
					for _, call in ipairs(c4.calls) do out[#out + 1] = { call.name, call.args[1] } end
					return out
				end)(), "AllowExecute first, then the variables: both belong in OnDriverInit")
				env.OnDriverLateInit("DIT_ADDING")
				assert.equal("1", env.Properties["Driver Version"])
			end)
		end)

		it("a release build carries on when AllowExecute fails, with a warning", function()
			with_build_kind("release", function()
				local env, c4 = fake.load_driver(DRIVER, {})
				function c4:AllowExecute() error("not here") end
				local lines = capture_log()
				assert.has_no.errors(function() env.OnDriverInit("DIT_ADDING") end)
				assert.equal(1, #lines)
				assert.truthy(lines[1]:find("^%[WARN%] " .. PREFIX .. ": C4:AllowExecute%(false%) failed: .*not here"),
					lines[1])
			end)
		end)

		it("a release build never loads the dev loop, even a copy an earlier dev build left behind", function()
			local stub = stub_devloop()
			with_devloop(function() return stub end, function()
				with_build_kind("release", function()
					local env = fake.load_driver(DRIVER, { ["Dev Server"] = DEV_SERVER })
					assert.is_nil(package.loaded["common.devloop"], "not even required")
					assert.is_nil(require("common.dispatch").properties["Dev_Server"])
					env.OnDriverInit("DIT_STARTUP")
					env.OnDriverLateInit("DIT_STARTUP")
					env.Properties["Dev Server"] = OTHER_SERVER
					env.OnPropertyChanged("Dev Server")
					assert.same({}, stub.calls)
				end)
			end)
		end)

		it("takes a build kind it does not know for a run from source: no lock, no suffix", function()
			with_build_kind("beta", function()
				local env, c4 = fake.load_driver(DRIVER, {})
				env.OnDriverInit("DIT_ADDING")
				env.OnDriverLateInit("DIT_ADDING")
				assert.same({}, c4.calls_to("AllowExecute"))
				assert.equal("1", env.Properties["Driver Version"])
			end)
		end)

		it("reads the kind afresh at every load, never an answer an earlier install left in package.loaded", function()
			local env = fake.load_driver(DRIVER, {})
			-- What a Lua state Director kept across an install might still hold.
			package.loaded["common.build_kind"] = "dev"
			local ok, err = pcall(function()
				local chunk = assert(loadfile("src/" .. DRIVER .. "/driver.lua"))
				setfenv(chunk, env)
				chunk()
				env.OnDriverLateInit("DIT_UPDATING")
				assert.equal("1", env.Properties["Driver Version"], "this package has no build_kind module")
			end)
			package.loaded["common.build_kind"] = nil
			assert(ok, err)
		end)
	end)

	describe("dev loop hook", function()
		it("starts the loop last in late init when Dev Server holds a host:port, trimmed", function()
			local stub = stub_devloop()
			with_devloop(function() return stub end, function()
				local env = fake.load_driver(DRIVER, { ["Dev Server"] = " " .. DEV_SERVER .. " " })
				local version_at_start
				stub.start = function(host)
					version_at_start = env.Properties["Driver Version"]
					stub.calls[#stub.calls + 1] = { "start", host }
				end
				env.OnDriverInit("DIT_STARTUP")
				assert.same({}, stub.calls)
				env.OnDriverLateInit("DIT_STARTUP")
				assert.same({ { "start", DEV_SERVER } }, stub.calls, "the replay of the row waits for late init")
				assert.equal("1", version_at_start, "the rest of late init ran first")
			end)
		end)

		it("follows Dev Server changes after late init: a new host starts it there, empty stops it", function()
			local stub = stub_devloop()
			with_devloop(function() return stub end, function()
				local env = fake.load_driver(DRIVER, { ["Dev Server"] = DEV_SERVER })
				env.OnDriverLateInit("DIT_STARTUP")
				local lines = capture_log()
				env.Properties["Dev Server"] = OTHER_SERVER
				env.OnPropertyChanged("Dev Server")
				env.Properties["Dev Server"] = "  "
				env.OnPropertyChanged("Dev Server")
				assert.same({ { "start", DEV_SERVER }, { "start", OTHER_SERVER }, { "stop" } }, stub.calls)
				assert.same({ PREFIX .. ": dev loop: starting against " .. OTHER_SERVER }, lines)
			end)
		end)

		it("with an empty Dev Server only passes the replay's stop on, and starts nothing", function()
			local stub = stub_devloop()
			with_devloop(function() return stub end, function()
				local env = fake.load_driver(DRIVER, {})
				env.OnDriverLateInit("DIT_STARTUP")
				assert.same({ { "stop" } }, stub.calls)
			end)
		end)

		it("a package without common.devloop has no Dev Server handler and prints nothing", function()
			local printed = with_print(function()
				with_devloop(function() error("module 'common.devloop' not found: release build") end, function()
					local env, c4 = fake.load_driver(DRIVER, { ["Dev Server"] = DEV_SERVER })
					offline(c4)
					assert.is_nil(require("common.dispatch").properties["Dev_Server"])
					env.OnDriverLateInit("DIT_STARTUP")
					env.Properties["Dev Server"] = ""
					env.OnPropertyChanged("Dev Server")
					assert.equal("1", env.Properties["Driver Version"])
					assert.same({}, c4.transfers, "no loop, no request")
					assert.same({}, c4.active_timers())
				end)
			end)
			assert.same({}, printed)
		end)

		it("takes the controller's wording for a missing module as a release build too", function()
			local printed = with_print(function()
				with_devloop(function() error("An unknown error occurred") end, function()
					fake.load_driver(DRIVER, {})
					assert.is_nil(require("common.dispatch").properties["Dev_Server"])
				end)
			end)
			assert.same({}, printed)
		end)

		it("says so through print when the dev loop fails to load for another reason", function()
			local printed = with_print(function()
				with_devloop(function() error("boom") end, function()
					fake.load_driver(DRIVER, {})
					assert.is_nil(require("common.dispatch").properties["Dev_Server"])
				end)
			end)
			assert.equal(1, #printed)
			assert.truthy(printed[1]:find("^%[ERROR%] " .. PREFIX .. ": common%.devloop failed to load: .*boom"),
				printed[1])
		end)

		it("comes through the dev loop's reload: the loop is asked for the same host again, nothing doubles", function()
			local stub = stub_devloop()
			with_devloop(function() return stub end, function()
				local env, c4 = fake.load_driver(DRIVER, { ["Dev Server"] = DEV_SERVER })
				offline(c4)
				c4.config_info.version = ""
				env.OnDriverLateInit("DIT_STARTUP")
				assert.same({ 5000 }, delays(c4), "a version look pending when the reload comes")
				-- The reload (common/devloop.lua): OnDriverDestroyed, the driver's
				-- modules cleared but the loop's own, driver.lua again, both inits.
				env.OnDriverDestroyed("DIT_UPDATING")
				for name in pairs(package.loaded) do
					if name:match("^common%.") and name ~= "common.log" and name ~= "common.devloop" then
						package.loaded[name] = nil
					end
				end
				local chunk = assert(loadfile("src/" .. DRIVER .. "/driver.lua"))
				setfenv(chunk, env)
				chunk()
				env.OnDriverInit("DIT_UPDATING")
				env.OnDriverLateInit("DIT_UPDATING")
				assert.same({ { "start", DEV_SERVER }, { "start", DEV_SERVER } }, stub.calls,
					"once per late init; start is the loop's to make idempotent for one host")
				assert.same({ 5000 }, delays(c4), "one version look, the new code's")
				env.Properties["Dev Server"] = ""
				env.OnPropertyChanged("Dev Server")
				assert.same({ "stop" }, stub.calls[3], "the new code's handler answers")
			end)
		end)

		it("drives the real common/devloop.lua: Dev Server starts it, clearing the row stops it", function()
			local env, c4 = fake.load_driver(DRIVER, { ["Dev Server"] = DEV_SERVER })
			local devloop = require("common.devloop") -- the instance the driver loaded
			local real_print = _G.print
			_G.print = function() end -- the loop's own messages bypass log.sink
			local ok, err = pcall(function()
				env.OnDriverLateInit("DIT_STARTUP")
				assert.is_true(devloop.running())
				local repeating = {}
				for _, args in ipairs(c4.calls_to("SetTimer")) do
					if args[2] == true then repeating[#repeating + 1] = args[1] end
				end
				assert.same({ devloop.INTERVAL_MS }, repeating, "one repeating poll timer")
				local to_server = 0
				for _, t in ipairs(c4.transfers) do
					if t.url:find("http://" .. DEV_SERVER .. "/", 1, true) == 1 then to_server = to_server + 1 end
				end
				assert.truthy(to_server >= 1, "the loop talks to the dev server")
				assert.equal(DRIVER, devloop.own_tree(), "it polls for this driver's tree")

				env.Properties["Dev Server"] = ""
				env.OnPropertyChanged("Dev Server")
				assert.is_false(devloop.running())
			end)
			devloop.stop()
			_G.print = real_print
			assert(ok, err)
		end)
	end)
end)
