-- atv/companion.lua: the session (pair-verify, the connect sequence, power, liveness, HID, the clean
-- disconnect) against tests/helpers/fake_atv.lua, and pair-setup over the wire against the pyatv
-- vectors. The bytes both ways are checked against tests/fixtures/companion_vectors.lua and
-- pairing_vectors.lua (tools/proto/vectors_protocol.py, pyatv 0.18.0, invented keys).
package.path = "src/?.lua;src/appletv_companion/?.lua;tests/?.lua;" .. package.path

local fake = require("helpers.fake_c4")
local fake_atv = require("helpers.fake_atv")
local PV = require("fixtures.pairing_vectors")
local CV = require("fixtures.companion_vectors")

local unhex, hex = fake_atv.unhex, fake_atv.hex

describe("atv.companion", function()
	local companion, crypto, frame

	before_each(function()
		fake.install_c4({}, { crypto = true })
		crypto = require("atv.crypto")
		frame = require("atv.frame")
		companion = require("atv.companion")
	end)

	local function fixed_crypto()
		return setmetatable({
			x25519_keypair = function()
				return fake_atv.client_ephemeral()
			end,
		}, { __index = crypto })
	end

	-- A session on a fake box, with every callback recorded. opts.box: fake_atv.new's options;
	-- opts.session: extra companion.new options.
	local function connect(opts)
		opts = opts or {}
		local sched = fake_atv.scheduler()
		local box = fake_atv.new(opts.box)
		local t = box:transport()
		local wire = { out = {}, closes = {} }
		local transport = {
			send = function(_, bytes)
				wire.out[#wire.out + 1] = bytes
				return t:send(bytes)
			end,
			close = function(_, flush)
				wire.closes[#wire.closes + 1] = flush
				return t:close(flush)
			end,
		}
		local session_opts = {
			timers = sched.timers,
			clock = sched.clock,
			crypto = fixed_crypto(),
			xid = PV.verify.xid,
			sid = CV.local_sid,
			rp_id = CV.rp_id,
			pub_id = CV.pub_id,
		}
		for k, v in pairs(opts.session or {}) do
			session_opts[k] = v
		end
		local c = companion.new(transport, opts.credentials or fake_atv.credentials(), session_opts)
		local rec = { power = {}, events = {} }
		c:on_power(function(name, raw, how)
			rec.power[#rec.power + 1] = { name, raw, how }
		end)
		c:on_ready(function(info)
			rec.ready = info
		end)
		c:on_end(function(reason, detail, info)
			assert.is_nil(rec.ended, "on_end called twice")
			rec.ended = { reason = reason, detail = detail, info = info }
		end)
		c:on_event(function(name, content)
			rec.events[#rec.events + 1] = { name, content }
		end)
		box:attach(function(bytes)
			c:on_bytes(bytes)
		end, function(reason)
			c:on_closed(reason)
		end)
		if not opts.no_start then
			c:start()
			box:flush()
		end
		return c, box, sched, rec, wire
	end

	local function count(box, name)
		return #box:requests(name)
	end

	local function last_power(rec)
		return rec.power[#rec.power]
	end

	describe("wire", function()
		it("sends pyatv's bytes and reads the fake box's, which are pyatv's too, start to close", function()
			local c, box, sched, rec, wire = connect()
			assert.is_nil(rec.ended)
			assert.same({ fetch = "answered", probing = true, power = "awake", ms = 0 }, rec.ready)

			-- After connecting: a sleep push, a release-only Wake and its answer, an awake push, a liveness
			-- probe answered with an error, then the clean disconnect.
			box:push_power(1)
			box:flush()
			c:wake()
			box:flush()
			box:push_power(3)
			box:flush()
			box.fetch = "error"
			sched.advance(15000)
			box:flush()
			c:close()

			local client, server = { PV.verify.m1_frame, PV.verify.m3_frame }, {
				hex(frame.encode(0x06, unhex(PV.verify.m2_opack))),
				hex(frame.encode(0x06, unhex(PV.verify.m4_opack))),
			}
			for _, step in ipairs(CV.steps) do
				client[#client + 1] = step.send_frame
				server[#server + 1] = step.answer_frame or step.push_frame
			end
			local sent = {}
			for i, bytes in ipairs(wire.out) do
				sent[i] = hex(bytes)
			end
			local got = {}
			for i, bytes in ipairs(box.sent) do
				got[i] = hex(bytes)
			end
			assert.same(client, sent)
			assert.same(server, got)

			assert.is_true(box.session_stopped)
			assert.same({}, box.interests)
			assert.same({ true }, wire.closes)
			assert.equal("closed", rec.ended.reason)
		end)

		it("sends the _systemInfo of research 7.4 with our _i, _pubID, name and the client id as data", function()
			local _, box = connect()
			local info = box.system_info
			assert.equal(CV.rp_id, info._i)
			assert.equal(CV.pub_id, info._pubID)
			assert.equal(CV.name, info.name)
			assert.equal("iPhone10,6", info.model)
			assert.equal(PV.verify.client_identity, info._idsID.__data)
			assert.equal(512, info._cf)
		end)

		it("draws _i from the client id when none is stored, and writes _pubID from it", function()
			local _, box = connect({ session = { rp_id = false, pub_id = false } })
			local expected = crypto.hex(crypto.sha512(PV.verify.client_identity)):sub(1, 12)
			assert.equal(expected, box.system_info._i)
			assert.equal(expected:upper():gsub("(%x%x)", "%1:"):sub(1, 17), box.system_info._pubID)
		end)

		it("takes frames cut anywhere and several in one read", function()
			local sched = fake_atv.scheduler()
			local box = fake_atv.new()
			local c = companion.new(box:transport(), fake_atv.credentials(), { timers = sched.timers })
			local ready
			c:on_ready(function()
				ready = true
			end)
			local pending = ""
			box:attach(function(bytes)
				pending = pending .. bytes
			end)
			c:start()
			for _ = 1, 40 do
				box:flush()
				local chunk = pending
				pending = ""
				for i = 1, #chunk, 3 do
					c:on_bytes(chunk:sub(i, i + 2))
				end
				if ready then
					break
				end
			end
			assert.is_true(ready)
			assert.equal("awake", c.power)
		end)
	end)

	describe("connect", function()
		it("runs the connect sequence of research 7.3 in pyatv's order", function()
			local _, box = connect()
			local names = {}
			for _, r in ipairs(box.received) do
				if r.frame == 0x08 then
					local m = r.message
					names[#names + 1] = m._i == "_interest" and ("_interest " .. m._c._regEvents[1]) or m._i
				end
			end
			assert.same({
				"_systemInfo", "_touchStart", "_sessionStart", "TVRCSessionStart", "_tiStart",
				"_interest _iMC", "FetchAttentionState", "_interest SystemStatus", "_interest TVSystemStatus",
			}, names)
			assert.is_true(box.interests.SystemStatus and box.interests.TVSystemStatus and box.interests._iMC)
		end)

		it("reports the pushed state and the fetched one (hardware T4)", function()
			local _, _, _, rec = connect()
			assert.same({ { "awake", 3, "push" }, { "awake", 3, "fetch" } }, rec.power)
		end)

		it("connects to a sleeping box without waking it, and only probes it while it sleeps (T8, #76)", function()
			local c, box, sched, rec = connect({ box = { power = 1 } })
			assert.equal("asleep", c.power)
			assert.same({ "asleep", 1, "fetch" }, last_power(rec))
			for _ = 1, 40 do
				sched.advance(15000)
				box:flush()
			end
			assert.equal(41, count(box, "FetchAttentionState"))
			assert.equal(0, count(box, "_hidC"))
			assert.equal(1, sched.armed(), "the next probe")
			assert.equal("asleep", c.power)
			assert.is_nil(rec.ended)
		end)

		it("goes on when TVRCSessionStart is refused (older boxes)", function()
			local _, _, _, rec = connect({ box = { tvrc = "error" } })
			assert.is_not_nil(rec.ready)
			assert.is_nil(rec.ended)
		end)

		it("goes on when FetchAttentionState is answered with an error, and still probes", function()
			local c, box, sched, rec = connect({ box = { fetch = "error", push_on_connect = false } })
			assert.same({ fetch = "error", probing = true, power = "unknown", ms = 0 }, rec.ready)
			assert.same({}, rec.power)
			assert.equal("unknown", c.power)
			for i = 1, 5 do
				sched.advance(15000)
				box:flush()
				assert.equal(1 + i, count(box, "FetchAttentionState"))
			end
			assert.is_nil(rec.ended)
		end)

		it("does not probe a connection whose FetchAttentionState went unanswered (N1)", function()
			local c, box, sched, rec = connect({ box = { fetch = "silent" } })
			assert.is_nil(rec.ready)
			sched.advance(5000)
			box:flush()
			assert.same({ fetch = "silent", probing = false, power = "awake", ms = 5000 }, rec.ready)
			sched.advance(10 * 60 * 1000)
			box:flush()
			assert.equal(1, count(box, "FetchAttentionState"))
			assert.is_nil(rec.ended)
			assert.equal("ready", c.state)
		end)

		it("ends with refused when a required step is answered with an error", function()
			local _, box, _, rec, wire = connect({ box = { refuse = "_sessionStart" } })
			assert.equal("refused", rec.ended.reason)
			assert.equal("_sessionStart", rec.ended.detail)
			assert.equal("Refused by the fake", rec.ended.info.message)
			assert.is_nil(rec.ready)
			assert.same({ false }, wire.closes)
			assert.equal(0, count(box, "TVRCSessionStart"))
		end)

		it("ends with timeout when a required step goes unanswered for 5 s", function()
			local c, box, sched, rec = connect({ no_start = true })
			c:start()
			box:stall() -- pair-verify still passes; the session requests go unanswered
			box:flush()
			assert.equal("connecting", c.state)
			sched.advance(4999)
			assert.is_nil(rec.ended)
			sched.advance(1)
			assert.same({ reason = "timeout", detail = "_systemInfo" }, rec.ended)
		end)

		it("ends with refused when _sessionStart's answer has no _sid", function()
			local c, box, _, rec = connect({ no_start = true })
			box.remote_sid = "not a number"
			c:start()
			box:flush()
			assert.equal("refused", rec.ended.reason)
			assert.equal("_sessionStart", rec.ended.detail)
		end)
	end)

	describe("pair-verify", function()
		local cases = {
			{ "m2_error", "authentication" },
			{ "m4_error", "authentication" },
			{ "other_identity", "identity" },
			{ "bad_signature", "signature" },
			{ "corrupt", "decrypt" },
		}
		for _, case in ipairs(cases) do
			it("ends with verify_failed (" .. case[2] .. ") when the box answers " .. case[1], function()
				local _, box, _, rec, wire = connect({ box = { verify = case[1] } })
				assert.equal("verify_failed", rec.ended.reason)
				assert.equal(case[2], rec.ended.detail)
				assert.is_nil(rec.ready)
				assert.same({ false }, wire.closes)
				assert.equal(0, count(box, "_systemInfo"))
			end)
		end

		it("ends with timeout when the box never answers M1", function()
			local _, _, sched, rec = connect({ box = { verify = "silent" } })
			sched.advance(4999)
			assert.is_nil(rec.ended)
			sched.advance(1)
			assert.same({ reason = "timeout", detail = "pair-verify" }, rec.ended)
		end)

		it("fails at once on incomplete credentials", function()
			local creds = fake_atv.credentials()
			creds.ltsk = nil
			local _, box, _, rec = connect({ credentials = creds })
			assert.equal("verify_failed", rec.ended.reason)
			assert.equal("credentials", rec.ended.detail)
			assert.equal(0, #box.received)
		end)
	end)

	describe("power", function()
		it("names states 1 to 4 and reports every push", function()
			local c, box, _, rec = connect()
			for _, raw in ipairs({ 2, 3, 4, 1, 1 }) do
				box:push_power(raw)
			end
			box:flush()
			local got = {}
			for i = 3, #rec.power do
				got[#got + 1] = rec.power[i][1]
			end
			assert.same({ "screensaver", "awake", "idle", "asleep", "asleep" }, got)
			assert.equal("asleep", c.power)
		end)

		it("reads SystemStatus as well as TVSystemStatus", function()
			local c, box, _, rec = connect()
			box:push_power(1, "SystemStatus")
			box:flush()
			assert.same({ "asleep", 1, "push" }, last_power(rec))
			assert.equal("asleep", c.power)
		end)

		it("reports an unknown value as unknown and keeps the state (G3)", function()
			local c, box, sched, rec = connect()
			box:push_power(7)
			box:flush()
			assert.same({ "unknown", 7, "push" }, last_power(rec))
			assert.equal("awake", c.power)
			-- still probing, as the last known state is awake
			sched.advance(15000)
			box:flush()
			assert.equal(2, count(box, "FetchAttentionState"))
		end)

		it("hands other events to on_event (SupportedActions on a wake, T6)", function()
			local _, box, _, rec = connect()
			box:push_event("SupportedActions", { x = 1 })
			box:flush()
			assert.equal("SupportedActions", rec.events[1][1])
			assert.same({ x = 1 }, rec.events[1][2])
		end)
	end)

	describe("liveness", function()
		it("probes every 15 s while awake and stays up while answered", function()
			local _, box, sched, rec = connect()
			for i = 1, 4 do
				sched.advance(15000)
				box:flush()
				assert.equal(1 + i, count(box, "FetchAttentionState"))
			end
			assert.is_nil(rec.ended)
			-- a probe answer with the same state is not reported again
			assert.equal(2, #rec.power)
			assert.equal(3, count(box, "_interest"))
		end)

		it("closes as stalled after two unanswered probes", function()
			local _, box, sched, rec, wire = connect()
			box:stall()
			sched.advance(15000)
			sched.advance(5000)
			assert.is_nil(rec.ended)
			assert.equal(1, sched.armed()) -- the next tick
			sched.advance(10000)
			assert.equal(3, count(box, "FetchAttentionState"))
			sched.advance(4999)
			assert.is_nil(rec.ended)
			sched.advance(1)
			assert.same({ reason = "stalled" }, rec.ended)
			assert.same({ false }, wire.closes)
			assert.equal(0, sched.armed())
		end)

		it("forgives a miss once an answer comes", function()
			local _, box, sched, rec = connect()
			box:stall()
			sched.advance(20000) -- probe 1 missed
			box:resume()
			sched.advance(10000)
			box:flush() -- probe 2 answered
			box:stall()
			sched.advance(20000) -- probe 3 missed: one miss only
			assert.is_nil(rec.ended)
		end)

		it("probes while asleep too, every 15 s (#76)", function()
			local _, box, sched, rec = connect()
			box:push_power(1)
			box:flush()
			for _ = 1, 20 do
				sched.advance(15000)
				box:flush()
			end
			assert.equal(21, count(box, "FetchAttentionState"))
			box:push_power(3)
			box:flush()
			sched.advance(15000)
			assert.equal(22, count(box, "FetchAttentionState"), "the tick goes on through the wake")
			assert.is_nil(rec.ended)
		end)

		it("closes as stalled after two unanswered probes while asleep (#76: a half-dead session)", function()
			local _, box, sched, rec = connect({ box = { power = 1 } })
			box:stall()
			sched.advance(20000) -- miss 1
			assert.is_nil(rec.ended)
			sched.advance(15000) -- miss 2
			assert.same({ reason = "stalled" }, rec.ended)
		end)

		it("does not count a probe that was out when the box fell asleep", function()
			local _, box, sched, rec = connect()
			box:stall()
			sched.advance(20000) -- miss 1
			sched.advance(10000) -- probe 2 out
			box:resume()
			box:push_power(1)
			box:flush()
			box:stall()
			sched.advance(5000) -- probe 2's timeout: it fell asleep meanwhile, not a miss
			assert.is_nil(rec.ended)
			box:resume()
			sched.advance(10000) -- probe 3, at 45 s
			box:flush()
			for _ = 1, 4 do
				sched.advance(15000)
				box:flush()
			end
			assert.is_nil(rec.ended)
		end)

		it("reports a probe answer that shows another state (a missed push) and registers again (#42)", function()
			local _, box, sched, rec = connect()
			assert.equal(3, count(box, "_interest"))
			sched.advance(15000)
			box:flush()
			assert.equal(3, count(box, "_interest"), "an answer that agrees registers nothing")
			box.power = 2 -- changed without a push
			sched.advance(15000)
			box:flush()
			assert.same({ "screensaver", 2, "probe" }, last_power(rec))
			assert.equal(5, count(box, "_interest"))
		end)
	end)

	describe("state check (#42)", function()
		local function interests(box)
			local out = {}
			for _, m in ipairs(box:requests("_interest")) do
				out[#out + 1] = (m._c._regEvents and "+" or "-") .. (m._c._regEvents or m._c._deregEvents)[1]
			end
			return out
		end

		it("reports the answer as how = check even when it agrees, and registers for power again", function()
			local c, box, sched, rec = connect()
			local got = {}
			assert.is_true(c:check("a test", function(name, err)
				got[#got + 1] = { name, err }
			end))
			box:flush()
			assert.same({ "awake", 3, "check" }, last_power(rec), "delivered although nothing changed")
			assert.same({ { "awake" } }, got)
			assert.same({ "+_iMC", "+SystemStatus", "+TVSystemStatus", "+SystemStatus", "+TVSystemStatus" },
				interests(box))
			-- The box fell asleep without a push: the next check says so; liveness goes on (#76).
			box.power = 1
			sched.advance(10000)
			c:check("again")
			box:flush()
			assert.same({ "asleep", 1, "check" }, last_power(rec))
			assert.equal("asleep", c.power)
			assert.equal(2, sched.armed(), "the check's 10 s and the liveness tick, asleep too (#76)")
			-- Registered once each for the clean disconnect, however often sent.
			c:close()
			local out = interests(box)
			assert.same({ "-_iMC", "-SystemStatus", "-TVSystemStatus" }, { out[8], out[9], out[10] })
			assert.equal(10, #out)
			assert.is_nil(rec.ended.detail)
		end)

		it("ends the session as stalled when the box does not answer within 5 s", function()
			local c, box, sched, rec, wire = connect({ box = { power = 1 } })
			local got
			box:stall()
			c:check("wake unconfirmed", function(name, err)
				got = { name, err }
			end)
			sched.advance(4999)
			assert.is_nil(rec.ended)
			sched.advance(1)
			assert.same({ nil, "timeout" }, got)
			assert.same({ reason = "stalled", detail = "check", info = { reason = "wake unconfirmed" } }, rec.ended)
			assert.same({ false }, wire.closes)
			assert.equal(0, sched.armed())
			assert.equal(3, count(box, "_interest"), "nothing registered without an answer")
		end)

		it("stays up and registers again when the box answers with an error (newer tvOS)", function()
			local c, box, sched, rec = connect({ box = { fetch = "error", push_on_connect = false } })
			local got
			c:check("activity while asleep", function(name, err)
				got = { name, err }
			end)
			box:flush()
			assert.same({ nil, "No request handler" }, got)
			assert.same({}, rec.power)
			assert.equal(5, count(box, "_interest"))
			for _ = 1, 4 do
				sched.advance(15000)
				box:flush()
			end
			assert.is_nil(rec.ended)
		end)

		it("ends nothing on a connection whose FetchAttentionState never answered (N1); registers at once",
			function()
			local c, box, sched, rec = connect({ box = { fetch = "silent" } })
			sched.advance(5000)
			box:flush()
			assert.is_false(rec.ready.probing)
			local got
			c:check("activity while asleep", function(name, err)
				got = { name, err }
			end)
			assert.equal(5, count(box, "_interest"), "without waiting for an answer that never comes")
			sched.advance(5000)
			assert.same({ nil, "timeout" }, got)
			assert.is_nil(rec.ended)
			assert.equal("ready", c.state)
		end)

		it("runs one check at a time and one per 10 s; a push drops a waiting one", function()
			-- liveness off (#76: it probes asleep too), so the counts are the checks'
			local c, box, sched = connect({ box = { power = 1 }, session = { liveness_ms = 3600000 } })
			local got = {}
			local function cb(tag)
				return function(name, err)
					got[#got + 1] = { tag, name, err }
				end
			end
			c:check("a", cb("a"))
			c:check("b", cb("b")) -- joins the one out
			assert.equal(2, count(box, "FetchAttentionState"))
			box:flush()
			assert.same({ { "a", "asleep" }, { "b", "asleep" } }, got)
			assert.is_true(c:check("c", cb("c"))) -- within 10 s: waits
			c:check("d", cb("d"))
			box:flush()
			assert.equal(2, count(box, "FetchAttentionState"))
			sched.advance(9999)
			assert.equal(2, count(box, "FetchAttentionState"))
			sched.advance(1)
			assert.equal(3, count(box, "FetchAttentionState"), "the waiting ones go together at the end of the 10 s")
			box:flush()
			assert.same({ "c", "asleep" }, got[3])
			assert.same({ "d", "asleep" }, got[4])
			c:check("e", cb("e"))
			box:push_power(3)
			box:flush()
			assert.same({ "e", nil, "pushed" }, got[5])
			sched.advance(10000)
			box:flush()
			assert.equal(3, count(box, "FetchAttentionState"), "the pushes flow: not asked")
		end)

		it("is refused before the session is up, and a waiting check hears closed at the end", function()
			local c = connect({ no_start = true })
			assert.same({ nil, "not connected" }, { c:check("x") })
			local c2, box = connect()
			c2:check("first")
			box:flush()
			local got
			c2:check("waiting", function(name, err)
				got = { name, err }
			end)
			c2:close()
			assert.same({ nil, "closed" }, got)
			assert.same({ nil, "not connected" }, { c2:check("x") })
		end)
	end)

	describe("requests and HID", function()
		it("sends Wake, Sleep and volume as one release-only _hidC each", function()
			local c, box = connect()
			c:wake()
			c:sleep()
			c:hid(companion.HID.volume_up)
			c:hid(companion.HID.volume_down)
			local got = {}
			for _, m in ipairs(box:requests("_hidC")) do
				got[#got + 1] = { m._c._hBtS, m._c._hidC }
			end
			assert.same({ { 2, 13 }, { 2, 12 }, { 2, 8 }, { 2, 9 } }, got)
		end)

		it("sends volume as press then release, as the house box needed (hardware 2026-12-04)", function()
			local c, box = connect()
			c:volume_up()
			c:volume_down()
			local got = {}
			for _, m in ipairs(box:requests("_hidC")) do
				got[#got + 1] = { m._c._hBtS, m._c._hidC }
			end
			assert.same({ { 1, 8 }, { 2, 8 }, { 1, 9 }, { 2, 9 } }, got)
		end)

		it("refuses a HID code outside 1 to 19", function()
			local c = connect()
			assert.has_error(function()
				c:hid(20)
			end)
			assert.has_error(function()
				c:hid(1.5)
			end)
		end)

		it("matches answers by _x and gives errors and timeouts to the callback", function()
			local c, box, sched = connect({ box = { hid = "silent" } })
			local results = {}
			c:request("_launchApp", {}, function(content, err, msg)
				results.unknown = { content, err, msg and msg._ec }
			end)
			c:request("_touchStop", { _i = 1 }, function(content, err)
				results.touch = { content, err }
			end)
			c:hid(8, function(content, err)
				results.hid = { content, err }
			end)
			box:flush()
			assert.same({ nil, "No request handler", 58822 }, results.unknown)
			assert.same({ {}, nil }, results.touch)
			assert.is_nil(results.hid)
			sched.advance(5000)
			assert.same({ nil, "timeout" }, results.hid)
		end)

		it("ignores an answer for no request and a request from the box", function()
			local c, box, _, rec = connect()
			box:_send({ { "_i", "x" }, { "_x", 99 }, { "_t", 3 }, { "_c", {} } })
			box:_send({ { "_i", "_ping" }, { "_x", 98 }, { "_t", 2 }, { "_c", {} } })
			box:flush()
			assert.is_nil(rec.ended)
			assert.equal("ready", c.state)
		end)

		it("refuses requests before the session is up", function()
			local c = connect({ no_start = true })
			assert.same({ nil, "not connected" }, { c:wake() })
		end)

		it("wakes a sleeping box and reports the push it answers with", function()
			local c, box, _, rec = connect({ box = { power = 1, hid_echo = true } })
			local acked
			c:wake(function(content, err)
				acked = { content, err }
			end)
			box:flush()
			assert.same({ {}, nil }, acked)
			assert.same({ "awake", 3, "push" }, last_power(rec))
		end)
	end)

	describe("ending", function()
		it("reports disconnected when the box hangs up, and answers pending requests with closed", function()
			local c, box, _, rec, wire = connect({ box = { hid = "silent" } })
			local result
			c:wake(function(content, err)
				result = { content, err }
			end)
			box:drop("peer_closed")
			assert.same({ reason = "disconnected", detail = "peer_closed" }, rec.ended)
			assert.same({ nil, "closed" }, result)
			assert.same({}, wire.closes)
			assert.equal(0, ({ c:wake() })[1] or 0)
		end)

		it("ends with bad_frame on a frame that fails its tag", function()
			local c, _, _, rec, wire = connect()
			c:on_bytes(string.char(0x08, 0, 0, 20) .. ("\1"):rep(20))
			assert.same({ reason = "bad_frame" }, rec.ended)
			assert.same({ false }, wire.closes)
		end)

		it("ends with bad_frame on a frame announcing more than the reader takes", function()
			local c, _, _, rec = connect()
			c:on_bytes(string.char(0x08, 0xff, 0xff, 0xff))
			assert.equal("bad_frame", rec.ended.reason)
		end)

		it("closes during pair-verify without the stop messages", function()
			local c, box, sched, rec, wire = connect({ box = { verify = "silent" } })
			c:close()
			assert.same({ reason = "closed" }, rec.ended)
			assert.same({ true }, wire.closes)
			assert.equal(1, #box.received)
			assert.equal(0, sched.armed())
		end)

		it("reports once, and nothing after the end", function()
			local c, box, sched, rec = connect()
			c:close()
			c:close()
			c:on_closed("lost")
			box:push_power(1)
			c:on_bytes("\8\0\0\1x")
			sched.advance(60000)
			assert.equal("closed", rec.ended.reason)
			assert.equal(2, #rec.power)
		end)

		it("ends with send_failed when the transport refuses to send", function()
			local sched = fake_atv.scheduler()
			local transport = { send = function()
				return nil, "not connected"
			end, close = function() end }
			local c = companion.new(transport, fake_atv.credentials(), { timers = sched.timers })
			local ended
			c:on_end(function(reason, detail)
				ended = { reason, detail }
			end)
			c:start()
			assert.same({ "send_failed", "not connected" }, ended)
			assert.equal(0, sched.armed())
		end)
	end)

	describe("pair-setup over the wire", function()
		local S = PV.setup

		local function pair()
			local sched = fake_atv.scheduler()
			local wire = { out = {}, closes = {} }
			local transport = {
				send = function(_, bytes)
					wire.out[#wire.out + 1] = hex(bytes)
					return true
				end,
				close = function(_, flush)
					wire.closes[#wire.closes + 1] = flush
				end,
			}
			local rec = { pins = {} }
			local p = companion.pair(transport, function(cb)
				rec.pins[#rec.pins + 1] = cb
			end, {
				timers = sched.timers,
				xid = S.xid,
				ltsk = unhex(S.client_sign),
				client_id = S.client_identity,
				srp_opts = { random = function()
					return unhex(S.srp_a)
				end },
			})
			p:on_done(function(creds)
				rec.done = creds
			end)
			p:on_error(function(reason, info)
				rec.error = { reason = reason, info = info }
			end)
			p:start()
			local function box(hex_opack)
				p:on_bytes(frame.encode(0x04, unhex(hex_opack)))
			end
			return p, box, sched, rec, wire
		end

		it("sends pyatv's M1, M3 and M5 frames and returns the credentials", function()
			local _, box, sched, rec, wire = pair()
			assert.same({ S.m1_frame }, wire.out)
			box(S.m2_opack)
			assert.equal(1, #rec.pins)
			sched.advance(10 * 60 * 1000) -- no timeout while the PIN is typed
			assert.is_nil(rec.error)
			assert.is_true(rec.pins[1]("1234"))
			sched.advance(10) -- the SRP slices, one timer each
			assert.equal(S.m3_frame, wire.out[2])
			box(S.m4_opack)
			assert.equal(hex(frame.encode(0x04, unhex(S.m5_opack))), wire.out[3])
			box(S.m6_opack)
			assert.is_nil(rec.error)
			assert.equal(S.atv_identity, rec.done.atv_id)
			assert.equal(S.box_public, hex(rec.done.atv_ltpk))
			assert.equal(S.client_identity, rec.done.client_id)
			assert.same({ true }, wire.closes)
			assert.equal(0, sched.armed())
		end)

		it("gives up when M2 does not come within 5 s", function()
			local _, _, sched, rec, wire = pair()
			sched.advance(5000)
			assert.equal("timeout", rec.error.reason)
			assert.same({ false }, wire.closes)
		end)

		it("gives up when M4 does not come within 5 s of M3", function()
			local _, box, sched, rec = pair()
			box(S.m2_opack)
			rec.pins[1]("1234")
			sched.advance(10)
			assert.is_nil(rec.error)
			sched.advance(5000)
			assert.equal("timeout", rec.error.reason)
		end)

		it("reports a wrong PIN and closes", function()
			local _, box, sched, rec, wire = pair()
			box(S.m2_opack)
			rec.pins[1]("4321")
			sched.advance(10)
			box(S.m4_wrong_pin_opack)
			assert.equal("wrong_pin", rec.error.reason)
			assert.same({ false }, wire.closes)
		end)

		it("reports the box hanging up while the PIN is awaited", function()
			local p, box, _, rec, wire = pair()
			box(S.m2_opack)
			p:on_closed("peer_closed")
			assert.same({ reason = "disconnected", info = { detail = "peer_closed" } }, rec.error)
			assert.same({}, wire.closes)
			local ok, err = rec.pins[1]("1234")
			assert.is_false(ok)
			assert.equal("not_waiting", err)
		end)

		it("can be cancelled", function()
			local p, box, sched, rec = pair()
			box(S.m2_opack)
			rec.pins[1]("1234")
			p:cancel()
			sched.advance(100)
			assert.equal("cancelled", rec.error.reason)
			assert.is_nil(rec.done)
		end)
	end)
end)
