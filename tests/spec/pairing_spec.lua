-- atv/pairing.lua: pair-setup M1-M6 and pair-verify M1-M4 against the vectors pyatv 0.18.0 produced
-- (tests/fixtures/pairing_vectors.lua, made by tools/proto/vectors_protocol.py with invented keys).
-- The machines run on the real atv/crypto (over the fake C4's native crypto, tests/helpers/c4_crypto.lua),
-- atv/opack and atv/tlv8. The wire around them (framing, _x) is tests/spec/companion_spec.lua's.
package.path = "src/?.lua;src/appletv_companion/?.lua;tests/?.lua;" .. package.path

local fake = require("helpers.fake_c4")
local fake_atv = require("helpers.fake_atv")
local V = require("fixtures.pairing_vectors")

local unhex, hex = fake_atv.unhex, fake_atv.hex

describe("atv.pairing", function()
	local pairing, crypto, opack, tlv8

	before_each(function()
		fake.install_c4({}, { crypto = true })
		crypto = require("atv.crypto")
		opack = require("atv.opack")
		tlv8 = require("atv.tlv8")
		pairing = require("atv.pairing")
	end)

	-- The decoded form of a vector's OPACK payload, as atv/companion.lua hands it to on_frame.
	local function message(hex_payload)
		return assert(opack.decode(unhex(hex_payload)))
	end

	local function pd_of(msg)
		return assert(opack.is_data(msg._pd) and msg._pd.__data, "no _pd data")
	end

	-- A crypto whose ephemeral X25519 key is the fixtures' (11 x 32), so the bytes match pyatv's.
	local function fixed_crypto()
		return setmetatable({
			x25519_keypair = function()
				return fake_atv.client_ephemeral()
			end,
		}, { __index = crypto })
	end

	local function recorder()
		local r = { sent = {} }
		r.send = function(frame_type, msg)
			r.sent[#r.sent + 1] = { frame_type = frame_type, message = msg }
		end
		r.on_done = function(result)
			assert(r.result == nil and r.reason == nil, "reported twice")
			r.result = result
		end
		r.on_error = function(reason, info)
			assert(r.result == nil and r.reason == nil, "reported twice")
			r.reason, r.info = reason, info
		end
		return r
	end

	describe("verify", function()
		local function start(credentials, opts)
			local r = recorder()
			opts = opts or {}
			local m = pairing.verify(credentials or fake_atv.credentials(), {
				send = r.send, on_done = r.on_done, on_error = r.on_error, crypto = opts.crypto or fixed_crypto(),
			})
			m:start()
			return m, r
		end

		it("sends M1, M3 and derives pyatv's session keys (research 6.4)", function()
			local m, r = start()
			assert.equal(1, #r.sent)
			assert.equal(pairing.PV_START, r.sent[1].frame_type)
			assert.equal(V.verify.m1_tlv, hex(pd_of(r.sent[1].message)))
			assert.equal(4, r.sent[1].message._auTy)
			assert.is_nil(r.sent[1].message._x) -- the wire adds it

			assert.is_true(m:on_frame(pairing.PV_NEXT, message(V.verify.m2_opack)))
			assert.equal(2, #r.sent)
			assert.equal(pairing.PV_NEXT, r.sent[2].frame_type)
			assert.equal(V.verify.m3_tlv, hex(pd_of(r.sent[2].message)))
			assert.is_nil(r.sent[2].message._auTy)
			assert.is_nil(r.result)

			m:on_frame(pairing.PV_NEXT, message(V.verify.m4_opack))
			assert.is_nil(r.reason)
			assert.equal(V.verify.client_encrypt, hex(r.result.write_key))
			assert.equal(V.verify.server_encrypt, hex(r.result.read_key))
			assert.equal("done", m.state)
			-- nothing secret stays in the machine
			assert.is_nil(m.shared)
			assert.is_nil(m.eph_private)
			assert.is_nil(m.pv)
		end)

		it("refuses an Error item in M2 as the box's rejection (research 8.2)", function()
			local m, r = start()
			m:on_frame(pairing.PV_NEXT, message(V.verify.m2_error_opack))
			assert.equal("authentication", r.reason)
			assert.same({ code = 2, seq = 2 }, r.info)
			assert.equal(1, #r.sent)
		end)

		it("reads M4 and refuses an Error item there (pyatv does not check it)", function()
			local m, r = start()
			m:on_frame(pairing.PV_NEXT, message(V.verify.m2_opack))
			m:on_frame(pairing.PV_NEXT, message(V.verify.m4_error_opack))
			assert.equal("authentication", r.reason)
			assert.same({ code = 2, seq = 4 }, r.info)
			assert.is_nil(r.result)
		end)

		it("refuses a box that names another identity (a replaced box, research 8.2)", function()
			local m, r = start()
			m:on_frame(pairing.PV_NEXT, message(V.verify.m2_other_identity_opack))
			assert.equal("identity", r.reason)
			assert.equal(1, #r.sent)
		end)

		it("refuses a signature made by another key", function()
			local m, r = start()
			m:on_frame(pairing.PV_NEXT, message(V.verify.m2_bad_signature_opack))
			assert.equal("signature", r.reason)
		end)

		it("refuses an M2 that does not decrypt", function()
			local m, r = start()
			m:on_frame(pairing.PV_NEXT, message(V.verify.m2_corrupt_opack))
			assert.equal("decrypt", r.reason)
		end)

		it("refuses M2 with a wrong SeqNo, without _pd or with an _em", function()
			local cases = {
				{ _pd = opack.data(tlv8.encode({ { 6, 3 } })) },
				{ _pwTy = 1 },
				{ _em = "No request handler", _ec = 58822 },
			}
			for _, msg in ipairs(cases) do
				local m, r = start()
				m:on_frame(pairing.PV_NEXT, msg)
				assert.equal("protocol", r.reason)
				assert.is_string(r.info.detail)
			end
		end)

		it("refuses an M2 whose public key is not 32 bytes", function()
			local m, r = start()
			m:on_frame(pairing.PV_NEXT, { _pd = opack.data(tlv8.encode({ { 6, 2 }, { 3, "short" }, { 5, ("x"):rep(40) } })) })
			assert.equal("protocol", r.reason)
		end)

		it("ignores frames that are not PV_Next", function()
			local m, r = start()
			assert.is_false(m:on_frame(pairing.PS_NEXT, message(V.verify.m2_opack)))
			assert.is_false(m:on_frame(0x08, {}))
			assert.equal(1, #r.sent)
			assert.equal("m2", m.state)
		end)

		it("fails at once on incomplete credentials, sending nothing", function()
			local creds = fake_atv.credentials()
			creds.atv_ltpk = nil
			local _, r = start(creds)
			assert.equal("credentials", r.reason)
			assert.equal(0, #r.sent)
		end)

		it("reports cancelled once and nothing after it", function()
			local m, r = start()
			m:cancel()
			assert.equal("cancelled", r.reason)
			m:on_frame(pairing.PV_NEXT, message(V.verify.m2_opack))
			m:cancel()
			assert.equal(1, #r.sent)
		end)

		it("works with a fresh ephemeral key (the real x25519_keypair)", function()
			local box = fake_atv.new({ sync = true })
			local r = recorder()
			local m = pairing.verify(fake_atv.credentials(), {
				on_done = r.on_done, on_error = r.on_error,
				send = function(frame_type, msg)
					msg._x = 1
					box:feed(require("atv.frame").encode(frame_type, opack.encode(msg)))
				end,
			})
			local frame = require("atv.frame")
			local reader = frame.reader()
			box:attach(function(bytes)
				for _, f in ipairs(reader:push(bytes)) do
					m:on_frame(f.type, opack.decode(f.payload))
				end
			end)
			m:start()
			assert.is_nil(r.reason)
			assert.is_true(box.m3_ok)
			assert.equal(32, #r.result.read_key)
			assert.equal(32, #r.result.write_key)
			assert.not_equal(V.verify.client_encrypt, hex(r.result.write_key))
		end)
	end)

	describe("setup", function()
		local S = V.setup

		-- An SRP client that returns pyatv's values for the fixture's PIN, salt and B (srptools inside
		-- pyatv computed them); the real atv/srp.lua has its own spec, and the last test here runs it.
		local function vector_srp()
			local srp = { made = {} }
			function srp.new(pin)
				local client = { pin = pin, K = unhex(S.srp_k) }
				function client.step(_, salt, server_pub)
					assert.equal(S.salt, hex(salt))
					assert.equal(S.server_pub, hex(server_pub))
					return unhex(S.client_pub), unhex(S.proof_m1)
				end
				function client.verify(_, proof)
					return proof == unhex(S.proof_m2)
				end
				srp.made[#srp.made + 1] = client
				return client
			end
			return srp
		end

		local function start(opts)
			opts = opts or {}
			local r = recorder()
			local pin_cbs = {}
			local ltsk, client_id
			if not opts.fresh then
				ltsk, client_id = unhex(S.client_sign), S.client_identity
			end
			local m = pairing.setup(function(cb)
				pin_cbs[#pin_cbs + 1] = cb
			end, {
				send = r.send, on_done = r.on_done, on_error = r.on_error,
				srp = opts.srp or vector_srp(),
				ltsk = ltsk,
				client_id = client_id,
				name = opts.name,
			})
			m:start()
			return m, r, pin_cbs
		end

		it("runs M1 to M6 as pyatv does and returns the credentials", function()
			local m, r, pin_cbs = start()
			assert.equal(pairing.PS_START, r.sent[1].frame_type)
			assert.equal(hex(pd_of(message(S.m1_opack))), hex(pd_of(r.sent[1].message)))
			assert.equal(1, r.sent[1].message._pwTy)

			m:on_frame(pairing.PS_NEXT, message(S.m2_opack))
			assert.equal(1, #pin_cbs)
			assert.equal("pin", m.state)
			assert.equal(1, #r.sent)

			assert.is_true(pin_cbs[1]("1234"))
			assert.equal(2, #r.sent)
			assert.equal(pairing.PS_NEXT, r.sent[2].frame_type)
			assert.equal(hex(pd_of(message(S.m3_opack))), hex(pd_of(r.sent[2].message)))
			assert.equal(1, r.sent[2].message._pwTy)

			m:on_frame(pairing.PS_NEXT, message(S.m4_opack))
			assert.equal(3, #r.sent)
			-- M5 is byte for byte pyatv's (Ed25519 and the AEAD are deterministic for these inputs).
			assert.equal(hex(pd_of(message(S.m5_opack))), hex(pd_of(r.sent[3].message)))

			m:on_frame(pairing.PS_NEXT, message(S.m6_opack))
			assert.is_nil(r.reason)
			assert.equal(S.client_sign, hex(r.result.ltsk))
			assert.equal(S.client_public, hex(r.result.ltpk))
			assert.equal(S.atv_identity, r.result.atv_id)
			assert.equal(S.box_public, hex(r.result.atv_ltpk))
			assert.equal(S.client_identity, r.result.client_id)
			assert.equal("Fake ATV", r.result.atv_info.name)
			assert.equal("AppleTV14,1", r.result.atv_info.model)
			assert.is_nil(m.enc)
			assert.is_nil(m.accessory_x)
		end)

		it("writes our name into M5 (tag 0x11, OPACK {name})", function()
			local m, r, pin_cbs = start({ name = "Den" })
			m:on_frame(pairing.PS_NEXT, message(S.m2_opack))
			pin_cbs[1]("1234")
			m:on_frame(pairing.PS_NEXT, message(S.m4_opack))
			local outer = tlv8.decode(pd_of(r.sent[3].message))
			local inner = crypto.aead_open(unhex(S.setup_derived), "\0\0\0\0PS-Msg05", outer[5], nil)
			local items = tlv8.decode(inner)
			assert.same({ name = "Den" }, opack.decode(items[0x11]))
			assert.equal(S.client_identity, items[1])
		end)

		it("keeps waiting for a PIN that is not four digits, and takes a number", function()
			local m, r, pin_cbs = start()
			m:on_frame(pairing.PS_NEXT, message(S.m2_opack))
			for _, bad in ipairs({ "12a4", "123", "12345", "", {}, -1, 12.5 }) do
				local ok, err = pin_cbs[1](bad)
				assert.is_false(ok)
				assert.equal("bad_pin", err)
			end
			assert.equal(1, #r.sent)
			assert.equal("pin", m.state)
			assert.is_true(pin_cbs[1](1234))
			assert.equal(2, #r.sent)
			local ok, err = pin_cbs[1]("1234")
			assert.is_false(ok)
			assert.equal("not_waiting", err)
		end)

		it("pads a short numeric PIN as pyatv does (zfill)", function()
			local srp = vector_srp()
			local m, _, pin_cbs = start({ srp = srp })
			m:on_frame(pairing.PS_NEXT, message(S.m2_opack))
			pin_cbs[1](42)
			assert.equal("0042", srp.made[1].pin)
		end)

		it("reports a wrong PIN (Error=Authentication in M4)", function()
			local m, r, pin_cbs = start()
			m:on_frame(pairing.PS_NEXT, message(S.m2_opack))
			pin_cbs[1]("1234")
			m:on_frame(pairing.PS_NEXT, message(S.m4_wrong_pin_opack))
			assert.equal("wrong_pin", r.reason)
			assert.same({ code = 2, seq = 4 }, r.info)
		end)

		it("marks a wrong-PIN answer to a short B, so the driver asks for one more try (#24)", function()
			local srp = vector_srp()
			local new = srp.new
			srp.new = function(pin)
				local client = new(pin)
				client.short_b = true
				return client
			end
			local m, r, pin_cbs = start({ srp = srp })
			m:on_frame(pairing.PS_NEXT, message(S.m2_opack))
			pin_cbs[1]("1234")
			m:on_frame(pairing.PS_NEXT, message(S.m4_wrong_pin_opack))
			assert.equal("wrong_pin", r.reason)
			assert.same({ code = 2, seq = 4, short_b = true }, r.info)
		end)

		it("reports BackOff with its seconds (research 8.1)", function()
			local m, r = start()
			m:on_frame(pairing.PS_NEXT, message(S.m2_backoff_opack))
			assert.equal("backoff", r.reason)
			assert.same({ code = 3, seq = 2, backoff = 30 }, r.info)
		end)

		it("checks the box's M4 proof (pyatv only logs it)", function()
			local m, r, pin_cbs = start()
			m:on_frame(pairing.PS_NEXT, message(S.m2_opack))
			pin_cbs[1]("1234")
			local wrong = unhex(S.proof_m2)
			wrong = wrong:sub(1, 63) .. string.char((wrong:byte(64) + 1) % 256)
			m:on_frame(pairing.PS_NEXT, { _pd = opack.data(tlv8.encode({ { 4, wrong }, { 6, 4 } })) })
			assert.equal("proof", r.reason)
			assert.equal(2, #r.sent)
		end)

		it("verifies M6's signature (pyatv leaves it as a TODO)", function()
			local m, r, pin_cbs = start()
			m:on_frame(pairing.PS_NEXT, message(S.m2_opack))
			pin_cbs[1]("1234")
			m:on_frame(pairing.PS_NEXT, message(S.m4_opack))
			m:on_frame(pairing.PS_NEXT, message(S.m6_bad_signature_opack))
			assert.equal("signature", r.reason)
			assert.is_nil(r.result)
		end)

		it("refuses an M6 that does not decrypt", function()
			local m, r, pin_cbs = start()
			m:on_frame(pairing.PS_NEXT, message(S.m2_opack))
			pin_cbs[1]("1234")
			m:on_frame(pairing.PS_NEXT, message(S.m4_opack))
			m:on_frame(pairing.PS_NEXT, { _pd = opack.data(tlv8.encode({ { 6, 6 }, { 5, ("\0"):rep(80) } })) })
			assert.equal("decrypt", r.reason)
		end)

		it("ends on an error item that arrives while the PIN is awaited", function()
			local m, r, pin_cbs = start()
			m:on_frame(pairing.PS_NEXT, message(S.m2_opack))
			m:on_frame(pairing.PS_NEXT, { _pd = opack.data(tlv8.encode({ { 6, 2 }, { 7, 7 } })) })
			assert.equal("busy", r.reason)
			local ok, err = pin_cbs[1]("1234")
			assert.is_false(ok)
			assert.equal("not_waiting", err)
		end)

		it("draws a fresh Ed25519 key and a version 4 UUID when none is given", function()
			local m, r, pin_cbs = start({ fresh = true })
			m:on_frame(pairing.PS_NEXT, message(S.m2_opack))
			pin_cbs[1]("1234")
			m:on_frame(pairing.PS_NEXT, message(S.m4_opack))
			local outer = tlv8.decode(pd_of(r.sent[3].message))
			local items = tlv8.decode(crypto.aead_open(unhex(S.setup_derived), "\0\0\0\0PS-Msg05", outer[5], nil))
			assert.matches("^%x%x%x%x%x%x%x%x%-%x%x%x%x%-4%x%x%x%-[89ab]%x%x%x%-%x%x%x%x%x%x%x%x%x%x%x%x$", items[1])
			assert.equal(32, #items[3])
			assert.equal(m.ltpk, items[3])
			assert.equal(crypto.ed25519_public(m.ltsk), m.ltpk)
			assert.not_equal(S.client_sign, hex(m.ltsk))
		end)

		-- The real atv/srp.lua with pyatv's private value a (the hex of the Ed25519 seed, hap_srp.py
		-- step1), which gives A and S a non-zero top byte (the generator asserts it), so srptools'
		-- minimal-length hashing and ours agree: M3 and M5 come out as pyatv's bytes.
		local function real_srp_opts()
			return { random = function(n)
				assert.equal(32, n)
				return unhex(S.srp_a)
			end }
		end

		local function run_real(defer)
			local r = recorder()
			local pin_cb
			local m = pairing.setup(function(cb)
				pin_cb = cb
			end, {
				send = r.send, on_done = r.on_done, on_error = r.on_error,
				srp_opts = real_srp_opts(), defer = defer,
				ltsk = unhex(S.client_sign), client_id = S.client_identity,
			})
			m:start()
			m:on_frame(pairing.PS_NEXT, message(S.m2_opack))
			assert.is_true(pin_cb("1234"))
			return m, r
		end

		local function finish_real(m, r)
			assert.equal(2, #r.sent)
			assert.equal(hex(pd_of(message(S.m3_opack))), hex(pd_of(r.sent[2].message)))
			m:on_frame(pairing.PS_NEXT, message(S.m4_opack))
			assert.is_nil(r.reason)
			assert.equal(hex(pd_of(message(S.m5_opack))), hex(pd_of(r.sent[3].message)))
			m:on_frame(pairing.PS_NEXT, message(S.m6_opack))
			assert.equal(S.atv_identity, r.result.atv_id)
		end

		it("matches pyatv's M3 and M5 with the real SRP client in one call", function()
			local m, r = run_real(nil)
			finish_real(m, r)
		end)

		it("runs the real SRP client in slices through defer, one modexp a call", function()
			local queue = {}
			local m, r = run_real(function(fn)
				queue[#queue + 1] = fn
			end)
			assert.equal("srp", m.state)
			assert.equal(1, #r.sent)
			local calls = 0
			while #queue > 0 do
				calls = calls + 1
				table.remove(queue, 1)()
			end
			assert.is_true(calls >= 3)
			finish_real(m, r)
		end)

		it("stops slicing once cancelled", function()
			local queue = {}
			local m, r = run_real(function(fn)
				queue[#queue + 1] = fn
			end)
			m:cancel()
			while #queue > 0 do
				table.remove(queue, 1)()
			end
			assert.equal("cancelled", r.reason)
			assert.equal(1, #r.sent)
		end)

		it("reports an SRP refusal", function()
			local srp = { new = function()
				return { step = function()
					return nil, "B mod N is zero"
				end }
			end }
			local m, r, pin_cbs = start({ srp = srp })
			m:on_frame(pairing.PS_NEXT, message(S.m2_opack))
			assert.is_true(pin_cbs[1]("1234"))
			assert.equal("srp", r.reason)
			assert.equal("B mod N is zero", r.info.detail)
		end)
	end)
end)
