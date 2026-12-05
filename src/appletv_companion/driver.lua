-- Apple TV Power Companion driver (#2, docs/v1-design.md): follows the Apple TV's
-- real power state over Apple's Companion protocol and drives one room with
-- it. This file wires Director's entry points; everything the driver does is
-- atv/app.lua's (the glue of the contract's section 3.8), over the modules of
-- its section 3. The dev loop (docs/dev-loop.md) hooks in as the scaffold
-- (#1, docs/scaffold-design.md section 4) wired it.
--
-- Ported from corytron/c4-awolvision-driver@33f0eb4
-- src/awol_projector/driver.lua, that project's scaffold driver, with this
-- driver's names; that skeleton is kept as it was. It was wired the way the owner's
-- Modern Forms skeleton was (corytron/c4-modernforms-driver at 8c47453): the
-- DriverWorks entry points go through common/dispatch.lua, the log through
-- common/log.lua, and the dev loop hooks in through a guarded require of
-- common/devloop.lua, which only a dev build ships, a Dev Server property
-- handler, and the loop started last in late init. From the Hue project
-- (corytron/c4-hue-driver at 215821c, its security review of 2026-11-13,
-- I-4 to I-6) come the build kind: a dev build's Driver Version reads
-- "<build>-dev", a release build never loads the dev loop, even a copy an
-- earlier dev build left behind, and a release build locks Composer's Lua
-- command window.
--
-- The loop's reload runs OnDriverDestroyed, this file again, then
-- OnDriverInit and OnDriverLateInit("DIT_UPDATING"), so all of this may run
-- twice in one Lua state: handlers are registered at load into the fresh
-- dispatch module, and every timer armed here is cancelled in
-- OnDriverDestroyed.
--
-- UpdateProperty, SetTimer and GetDriverConfigInfo are not safe before
-- OnDriverLateInit; AllowExecute is [verified: API
-- 22_miscellaneous/_25.2-SafeUsageTable.md, _2-AllowExecute.md], and so is
-- AddVariable, which only OnDriverInit may call [API 36_variable/_1].

local log = require("common.log")
local dispatch = require("common.dispatch")
local transport = require("atv.transport")
local app_module = require("atv.app")

-- Prefix of every line this driver logs.
local LOG_PREFIX = "Apple TV Power Companion"
log.set_prefix(LOG_PREFIX)

-- What kind of build this is: tools/build.sh writes common/build_kind.lua
-- into every package, "dev" in a --dev build and "release" otherwise; the
-- specs have none, and then the kind is nil, neither. It is read afresh from
-- the package: an answer cached in package.loaded could be an earlier
-- install's, should Director keep a Lua state across an install (the Hue
-- project's I-6).
local build_kind = (function()
	package.loaded["common.build_kind"] = nil
	local ok, kind = pcall(require, "common.build_kind")
	return ok and (kind == "dev" or kind == "release") and kind or nil
end)()

-- Dev builds only (tools/build.sh --dev ships common/devloop.lua): the
-- driver fetches its code from a server on the LAN and reloads itself.
-- See docs/dev-loop.md. Release builds have no such module, so this is nil;
-- a release build does not even look for it.
local function optional(name)
	local ok, module = pcall(require, name)
	if ok then
		return module
	end
	-- Absent in release builds (expected); anything else is a real error that
	-- must be visible, since the loop is how the controller gets tested. A
	-- missing module reads "not found" under busted and "An unknown error
	-- occurred" on the controller [hardware 2026-10-24, the Hue project].
	local reason = tostring(module):lower()
	if not (reason:find("not found", 1, true) or reason:find("unknown error", 1, true)) then
		print("[ERROR] " .. LOG_PREFIX .. ": " .. name .. " failed to load: " .. tostring(module))
	end
	return nil
end
local devloop = nil
if build_kind ~= "release" then
	devloop = optional("common.devloop")
end

local late_init_done = false

-- Properties ---------------------------------------------------------------

local function prop(name, value)
	C4:UpdateProperty(name, tostring(value == nil and "" or value))
end

-- Director answers the version lookup with nothing at the first init of a
-- device created by AddDevice [hardware 2026-10-24, the Hue project], so the
-- build's own stamp (common/build_version.lua, written by tools/build.sh) is
-- the fallback. A dev build reads "<build>-dev", so it is never taken for
-- the release with the same build number; the number itself is what
-- Composer compares.
local build_version_ok, build_version = pcall(require, "common.build_version")
local function driver_version()
	local v = C4:GetDriverConfigInfo("version")
	if v == nil or tostring(v) == "" then
		v = build_version_ok and tostring(build_version) or ""
	end
	v = tostring(v)
	if v ~= "" and build_kind == "dev" and not v:find("%-dev$") then
		v = v .. "-dev"
	end
	return v
end

-- Director fills a new device's property table late: at the first init of
-- a device created by AddDevice the replay of the properties reaches no
-- handler [hardware 2026-10-24, the Hue project], so late init writes the
-- read-only row itself (it has no property handler) and looks again twice
-- while it is empty. A late init run again starts over instead of adding a
-- second chain.
local version_timer = nil

local function cancel_version_timer()
	if version_timer then
		version_timer:Cancel()
		version_timer = nil
	end
end

local function show_driver_version(attempt)
	cancel_version_timer()
	local v = driver_version()
	prop("Driver Version", v)
	if v == "" and attempt < 3 then
		version_timer = C4:SetTimer(5000 * attempt, function()
			version_timer = nil
			show_driver_version(attempt + 1)
		end)
	end
end

-- Debug Mode: On logs everything, Off (the default) warnings and errors.
dispatch.properties["Debug_Mode"] = function(value)
	log.set_debug(value == "On")
end

-- Dev loop -------------------------------------------------------------------

local function trimmed(value)
	return tostring(value or ""):match("^%s*(.-)%s*$")
end

-- Dev Server (a development-only row of driver.xml): host:port of tools/devserver.py;
-- empty stops the loop. A value set before late init (the replay of the
-- properties) waits for late init, which starts the loop last. A release
-- build registers no handler: it has neither the row nor the module.
if devloop then
	dispatch.properties["Dev_Server"] = function(value)
		local host = trimmed(value)
		if host == "" then
			devloop.stop()
		elseif late_init_done then
			log.always("dev loop: starting against %s", host)
			devloop.start(host)
		end
	end
	-- The driver's development commands (atv/devcmds.lua, dev builds only),
	-- reachable only through a signed devctl.py `run`; handed over at every
	-- load, a reload's included (docs/dev-loop.md, "Development commands").
	local devcmds = optional("atv.devcmds")
	devloop.set_signed_commands(devcmds and devcmds.handlers or nil)
end

-- The companion ----------------------------------------------------------------
-- One app per load (atv/app.lua): a reload of the dev loop runs this file
-- again and makes a new one, after OnDriverDestroyed stopped the old one.

local app = app_module.new()

-- Its rows and actions, by name, through the dispatcher.
for _, name in ipairs(app_module.PROPERTIES) do
	dispatch.properties[(name:gsub("%s+", "_"))] = function(value)
		app:property(name, value)
	end
end
for _, name in pairs(app_module.ACTIONS) do
	dispatch.actions[(name:gsub("%s+", "_"))] = function()
		app:action(name)
	end
end

-- The dev loop ships log lines off the controller: none may carry the
-- pairing's secret key or a session key (atv/store.lua's redactor,
-- devloop.set_redactor in common/devloop.lua).
if devloop and type(devloop.set_redactor) == "function" then
	devloop.set_redactor(app:redactor())
end

local function guarded(what, fn, ...)
	local ok, result = pcall(fn, ...)
	if not ok then
		log.error("%s failed: %s", what, tostring(result))
		return nil
	end
	return result
end

-- The mDNS answers arrive on the transport's network binding [API
-- 32_serial_network_device/_15-ReceivedFromNetwork.md, _27-OnConnectionStatusChanged.md];
-- the TCP client has callbacks of its own. The transport says whether a
-- message was its binding's; there is no other binding.
function ReceivedFromNetwork(binding, port, data, from)
	if not guarded("ReceivedFromNetwork", transport.received_from_network, binding, port, data, from) then
		log.debug("ReceivedFromNetwork on binding %s ignored", tostring(binding))
	end
end

function OnConnectionStatusChanged(binding, port, status)
	guarded("OnConnectionStatusChanged", transport.connection_status_changed, binding, port, status)
end

-- The room's variables [API 36_variable/_9-OnWatchedVariableChanged.md].
function OnWatchedVariableChanged(device, variable, value)
	guarded("OnWatchedVariableChanged", app.watched, app, device, variable, value)
end

-- The conditionals of driver.xml [FUND 10_conditionals/_4-USINGTHETESTCONDITIONFUNCTION.md].
function TestCondition(name, params)
	return guarded("TestCondition", app.test_condition, app, name, params) == true
end

-- Lifecycle ----------------------------------------------------------------

dispatch.install(_G)

-- A release build locks Composer's Lua command window, belt and braces, since
-- the SDK says it is locked by default [verified: API
-- 22_miscellaneous/_2-AllowExecute.md, callable in OnDriverInit]; a dev build
-- keeps the window dp3 --allowexecute opens for it, and a driver that does
-- not say which it is (the specs) is left as it is. Then the variables, which
-- must be added here, always in the same order [API 36_variable/_1].
function OnDriverInit()
	if build_kind == "release" and type(C4.AllowExecute) == "function" then
		local ok, err = pcall(C4.AllowExecute, C4, false)
		if not ok then
			log.warn("C4:AllowExecute(false) failed: %s", tostring(err))
		end
	end
	guarded("OnDriverInit", app.init, app)
end

function OnDriverLateInit()
	dispatch.replay_properties(Properties)
	show_driver_version(1)
	late_init_done = true
	guarded("OnDriverLateInit", app.late_init, app)
	-- Dev builds: the dev loop starts last, so a reload pushed through it
	-- sees a fully initialised driver.
	if devloop then
		local host = trimmed(Properties["Dev Server"])
		if host ~= "" then
			devloop.start(host)
		end
	end
end

-- The dev loop keeps running: its reload calls this before it loads the new
-- code, and its state outlives the reload; Director kills every timer of a
-- driver that is really destroyed [verified: API
-- 22_miscellaneous/_24-OnDriverDestroyed.md].
function OnDriverDestroyed()
	cancel_version_timer()
	guarded("OnDriverDestroyed", app.destroy, app)
end
