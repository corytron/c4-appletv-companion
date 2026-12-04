-- atv/store.lua: the pairing's credentials, the box's identity and its last
-- address and port under one persisted key, versioned and
-- corruption-tolerant (docs/v1-design.md §3.5, docs/c4-av-guidelines.md G37,
-- G56), and the redactor for the dev loop's log lines. Invented keys only:
-- RFC 8032 §7.1 TEST 1 (our Ed25519 key pair) and TEST 2's public key (the
-- box's), RFC 7748 §6.1's X25519 private keys as session keys, and the
-- placeholders of docs/scaffold-design.md §2.
package.path = "src/?.lua;src/appletv_companion/?.lua;" .. package.path
local store = require("atv.store")

local function unhex(h)
	return (h:gsub("%x%x", function(x) return string.char(tonumber(x, 16)) end))
end

local LTSK = unhex("9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60")
local LTPK = unhex("d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a")
local ATV_LTPK = unhex("3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c")
local SESSION_READ = unhex("77076d0a7318a57d3c16c17251b26645df4c2f87ebc0992ab177fba51db92c2a")
local SESSION_WRITE = unhex("5dab087e624a8a4b79e17f8b83800ee66f3bb1292618b6fd1c2f8b27ff88e0eb")
local IDENTITY = "00000000-0000-4000-8000-0000000000A1"
local ADDRESS = "10.0.2.180"

local function credentials()
	return { ltsk = LTSK, ltpk = LTPK, atv_id = IDENTITY, atv_ltpk = ATV_LTPK, client_id = "TEST-KEY-NOT-REAL" }
end

-- A persistence fake: one table, every call recorded; `lag` makes reads
-- answer nothing (the database thread not caught up), `raise` makes a call fail.
local function storage()
	local db = { values = {}, calls = {}, raise = {} }
	db.opts = {
		get = function(name, encrypted)
			db.calls[#db.calls + 1] = { "get", name, encrypted }
			if db.raise.get then error("get failed") end
			if db.lag then return nil end
			return db.values[name]
		end,
		set = function(name, value, encrypted)
			db.calls[#db.calls + 1] = { "set", name, encrypted }
			if db.raise.set then error("set failed") end
			db.values[name] = value
		end,
		delete = function(name)
			db.calls[#db.calls + 1] = { "delete", name }
			if db.raise.delete then error("delete failed") end
			db.values[name] = nil
		end,
		log = { debug = function() end, info = function() end,
			warn = function(fmt, ...) db.warned = (db.warned or 0) + 1; db.last_warn = string.format(fmt, ...) end },
	}
	function db.sets()
		local n = 0
		for _, c in ipairs(db.calls) do
			if c[1] == "set" then n = n + 1 end
		end
		return n
	end
	return db
end

local function saved_store()
	local db = storage()
	local s = store.new(db.opts)
	assert.is_true(s:save({ credentials = credentials(), identity = IDENTITY, address = ADDRESS, port = 49153 }))
	return s, db
end

describe("atv.store", function()
	describe("the record", function()
		it("is one versioned string under one key, written and read with the encrypted flag", function()
			local s, db = saved_store()
			local keys = {}
			for k, v in pairs(db.values) do
				keys[#keys + 1] = k
				assert.equal("string", type(v))
			end
			assert.same({ store.KEY }, keys)
			assert.same({ "set", store.KEY, true }, db.calls[#db.calls])
			local text = db.values[store.KEY]
			assert.equal("v=1", text:match("^[^\n]+"))
			assert.is_nil(text:find(LTSK, 1, true)) -- bytes are stored as hex, never raw
			assert.is_nil(text:find("[%z\1-\9\11-\31\127-\255]")) -- printable lines only
			assert.is_true(s:paired())

			local fresh = store.new(db.opts)
			local rec, problem = fresh:load()
			assert.is_nil(problem)
			assert.same(credentials(), rec.credentials)
			assert.equal(IDENTITY, rec.identity)
			assert.equal(ADDRESS, rec.address)
			assert.equal(49153, rec.port)
			assert.same({ "get", store.KEY, true }, db.calls[#db.calls])
			assert.is_true(fresh:paired())
		end)

		it("writes only changes; a save merges, and false removes a field", function()
			local s, db = saved_store()
			local writes = db.sets()
			assert.is_false(s:save({ identity = IDENTITY, port = "49153" }))
			assert.equal(writes, db.sets())
			assert.is_true(s:save({ address = "10.0.2.181", port = 49154 }))
			assert.is_true(s:save({ port = false }))
			local rec = store.new(db.opts):load()
			assert.equal("10.0.2.181", rec.address)
			assert.is_nil(rec.port)
			assert.same(credentials(), rec.credentials)
			assert.is_true(s:save({ credentials = false }))
			assert.is_false(s:paired())
			assert.equal(IDENTITY, s:record().identity)
		end)

		it("refuses a malformed field and writes nothing", function()
			local s, db = saved_store()
			local writes = db.sets()
			local bad = credentials()
			bad.ltsk = LTSK:sub(1, 31)
			local cases = {
				{ { credentials = bad }, "credentials.ltsk" },
				{ { credentials = { ltsk = LTSK, ltpk = LTPK, atv_id = IDENTITY, client_id = "x" } }, "credentials.atv_ltpk" },
				{ { credentials = "TEST-KEY-NOT-REAL" }, "credentials" },
				{ { identity = "a b" }, "identity" },
				{ { address = "10.0.2.180; rm" }, "address" },
				{ { port = 70000 }, "port" },
				{ { port = 49153.5 }, "port" },
				{ { identity = IDENTITY, address = string.rep("a", 254) }, "address" },
			}
			local extra = credentials()
			extra.paired_at = 12
			cases[#cases + 1] = { { credentials = extra }, "credentials.paired_at" }
			for _, case in ipairs(cases) do
				local ok, why = s:save(case[1])
				assert.is_nil(ok)
				assert.equal(case[2], why)
			end
			assert.equal(writes, db.sets())
			assert.same(credentials(), s:record().credentials)
			local ok, why = s:save("nothing")
			assert.is_nil(ok)
			assert.equal("nothing to save", why)
		end)

		it("keeps further credential fields (companion's rp_id, for example) and their bytes exactly", function()
			local db = storage()
			local s = store.new(db.opts)
			local c = credentials()
			c.rp_id = "0a1b2c3d4e5f"
			c.system_id = "\0\1\2\255TEST"
			assert.is_true(s:save({ credentials = c }))
			assert.same(c, store.new(db.opts):load().credentials)
		end)

		it("takes pairing.lua's setup result as it is, without its atv_info", function()
			local db = storage()
			local s = store.new(db.opts)
			local result = credentials()
			result.atv_info = { name = "Room A", model = "AppleTV14,1" }
			assert.is_true(s:save({ credentials = result }))
			assert.same(credentials(), store.new(db.opts):load().credentials)
		end)

		it("keeps the record in memory: a read the database thread has not caught up with changes nothing", function()
			local s, db = saved_store()
			db.lag = true
			local rec = s:load()
			assert.same(credentials(), rec.credentials)
			assert.equal(IDENTITY, s:record().identity)
			local reads = 0
			for _, c in ipairs(db.calls) do
				if c[1] == "get" then reads = reads + 1 end
			end
			assert.equal(1, reads) -- the save loaded once; later loads answer from memory
		end)

		it("returns copies: changing what it returned changes nothing held", function()
			local s = saved_store()
			local rec = s:record()
			rec.credentials.ltsk = "x"
			rec.identity = "y"
			assert.equal(LTSK, s:record().credentials.ltsk)
			assert.equal(IDENTITY, s:record().identity)
		end)

		it("clear() deletes the key and empties memory (Forget Pairing)", function()
			local s, db = saved_store()
			assert.is_true(s:clear())
			assert.is_nil(db.values[store.KEY])
			assert.same({}, s:record())
			assert.is_false(s:paired())
			assert.same({}, store.new(db.opts):load())
		end)

		it("says what it holds, never a value", function()
			local s = saved_store()
			local line = s:summary()
			assert.equal("paired; identity known; address and port cached", line)
			assert.equal("not paired; no identity; no address cached", store.new(storage().opts):summary())
		end)

		it("works with the C4 persistence calls, with the encrypted flag", function()
			local calls, values = {}, {}
			local c4 = {}
			function c4:PersistGetValue(name, encrypted)
				calls[#calls + 1] = "get " .. name .. " " .. tostring(encrypted)
				return values[name]
			end
			function c4:PersistSetValue(name, value, encrypted)
				calls[#calls + 1] = "set " .. name .. " " .. tostring(encrypted)
				values[name] = value
			end
			function c4:PersistDeleteValue(name)
				calls[#calls + 1] = "delete " .. name
				values[name] = nil
			end
			local s = store.new({ c4 = c4 })
			assert.is_true(s:save({ identity = IDENTITY }))
			assert.equal(IDENTITY, store.new({ c4 = c4 }):load().identity)
			assert.is_true(s:clear())
			assert.same({ "get atv.record true", "set atv.record true", "get atv.record true", "delete atv.record" }, calls)
		end)
	end)

	describe("corruption", function()
		it("ignores a stored value that is not a string, never deletes it, and says so", function()
			for _, value in ipairs({ { credentials = "x" }, 42, true }) do
				local db = storage()
				db.values[store.KEY] = value
				local s = store.new(db.opts)
				local rec, problem = s:load()
				assert.same({}, rec)
				assert.matches("not a record", problem)
				assert.equal(value, db.values[store.KEY])
				assert.equal(1, db.warned)
			end
		end)

		it("drops bad lines and fields, keeps the rest, and names what it dropped without its value", function()
			local db = storage()
			local good = store.encode({ credentials = credentials(), identity = IDENTITY, address = ADDRESS, port = 49153 })
			db.values[store.KEY] = good .. "\n" .. table.concat({ "garbage line", "port=99999", "address=a b",
				"identity=", "=x" }, "\n")
			local rec, problem = store.new(db.opts):load()
			assert.same(credentials(), rec.credentials)
			assert.equal(IDENTITY, rec.identity)
			assert.equal(ADDRESS, rec.address)
			assert.equal(49153, rec.port)
			assert.matches("port dropped", problem)
			assert.matches("address dropped", problem)
			assert.matches("identity dropped", problem)
			assert.matches("not name=value", problem)
			assert.is_nil(problem:find("99999", 1, true))
		end)

		it("loads credentials that miss a field or hold a bad one as nil: pairing needed", function()
			for _, broken in ipairs({ "c.ltpk=zz", "c.ltsk=" .. store.hex(LTSK):sub(3), "c.atv_ltpk=" }) do
				local db = storage()
				local text = store.encode({ credentials = credentials(), identity = IDENTITY })
				local field = broken:match("^(c%.[%w_]+)=")
				text = text:gsub(field:gsub("%.", "%%.") .. "=%x+", broken)
				db.values[store.KEY] = text
				local s = store.new(db.opts)
				local rec, problem = s:load()
				assert.is_nil(rec.credentials)
				assert.equal(IDENTITY, rec.identity)
				assert.matches("pairing needed", problem)
				assert.is_false(s:paired())
			end
			local db = storage()
			db.values[store.KEY] = "v=1\nc.ltsk=" .. store.hex(LTSK) .. "\nidentity=" .. IDENTITY
			local rec, problem = store.new(db.opts):load()
			assert.is_nil(rec.credentials)
			assert.matches("credentials incomplete", problem)
		end)

		it("reads a record without a version as version 1, and survives arbitrary bytes", function()
			local db = storage()
			db.values[store.KEY] = "identity=" .. IDENTITY
			local rec, problem = store.new(db.opts):load()
			assert.equal(IDENTITY, rec.identity)
			assert.matches("no version", problem)
			local junk = {}
			for i = 0, 255 do junk[#junk + 1] = string.char((i * 37) % 256) end
			db.values[store.KEY] = table.concat(junk):rep(20)
			assert.has_no.errors(function() store.new(db.opts):load() end)
			db.values[store.KEY] = string.rep("a=b\n", 1000)
			local _, many = store.new(db.opts):load()
			assert.matches("lines after 64 dropped", many)
		end)

		it("keeps a newer driver's version and unknown names when it saves", function()
			local db = storage()
			db.values[store.KEY] = "v=3\nidentity=" .. IDENTITY .. "\nhome_hub=yes\nc.future_key="
				.. store.hex("TEST-KEY-NOT-REAL")
			local s = store.new(db.opts)
			local rec, problem = s:load()
			assert.matches("newer driver %(version 3%)", problem)
			assert.is_nil(s:record().credentials) -- a lone unknown credential field is no pairing
			assert.equal(IDENTITY, rec.identity)
			assert.is_true(s:save({ address = ADDRESS }))
			local text = db.values[store.KEY]
			assert.equal("v=3", text:match("^[^\n]+"))
			assert.is_truthy(text:find("\nhome_hub=yes", 1, true))
			assert.is_truthy(text:find("\naddress=" .. ADDRESS, 1, true))
		end)

		it("logs a storage call that raises and never raises itself", function()
			local db = storage()
			db.raise.get = true
			local s = store.new(db.opts)
			local rec, problem = s:load()
			assert.same({}, rec)
			assert.equal("the storage could not be read", problem)
			db.raise.set = true
			local ok, why = s:save({ identity = IDENTITY })
			assert.is_nil(ok)
			assert.equal("persist failed", why)
			assert.is_nil(s:record().identity)
			db.raise.delete = true
			ok, why = s:clear()
			assert.is_nil(ok)
			assert.equal("persist failed", why)
			assert.is_true(db.warned >= 3)
			assert.is_nil(db.last_warn:find(LTSK, 1, true))
		end)

		it("works without any storage at all", function()
			local s = store.new()
			local _, problem = s:load()
			assert.equal("no storage", problem)
			local ok, why = s:save({ identity = IDENTITY })
			assert.is_nil(ok)
			assert.equal("persist failed", why)
		end)
	end)

	describe("the redactor", function()
		it("removes the ltsk raw, in hex of either case and in base64", function()
			local s = saved_store()
			local redact = s:redactor()
			local hex = store.hex(LTSK)
			for _, form in ipairs({ hex, hex:upper(), store.base64(LTSK), (store.base64(LTSK):gsub("=", "")) }) do
				local out = redact("pair-verify: key " .. form .. " used")
				assert.equal("pair-verify: key " .. store.REDACTED .. " used", out)
			end
			local raw = redact("raw " .. LTSK)
			assert.is_nil(raw:find(LTSK, 1, true))
		end)

		it("removes session keys added at run time, and stops at clear_secrets", function()
			local s = saved_store()
			local redact = s:redactor()
			local short = "TEST-KEY-NOT" -- 12 bytes: too short for the generic rules
			s:add_secret(short)
			s:add_secret(SESSION_READ)
			s:add_secret(SESSION_WRITE)
			s:add_secret("tiny") -- under 8 bytes: ignored
			assert.equal("k=" .. store.REDACTED, redact("k=" .. store.base64(short)))
			assert.equal("read " .. store.REDACTED, redact("read " .. store.hex(SESSION_READ)))
			assert.equal("tiny stays", redact("tiny stays"))
			s:clear_secrets()
			assert.equal("k=" .. store.base64(short), redact("k=" .. store.base64(short)))
			assert.equal("read " .. store.REDACTED, redact("read " .. store.hex(SESSION_READ))) -- generic rule
		end)

		it("keeps at most MAX_SECRETS run-time secrets, the newest", function()
			local s = store.new(storage().opts)
			for i = 1, store.MAX_SECRETS + 2 do
				s:add_secret(string.format("TEST-KEY-%03d", i))
			end
			local redact = s:redactor()
			assert.equal("TEST-KEY-001", redact("TEST-KEY-001"))
			assert.equal(store.REDACTED, redact(string.format("TEST-KEY-%03d", store.MAX_SECRETS + 2)))
		end)

		it("removes the value after a secret's label, in any case and format", function()
			local r = function(line) return store.redact(line, {}) end
			assert.equal("ltsk=" .. store.REDACTED .. " ok", r("ltsk=abc ok"))
			assert.equal("LTSK: \"" .. store.REDACTED .. "\"", r("LTSK: \"abc\""))
			assert.equal("{\"read_key\":\"" .. store.REDACTED .. "\"}", r("{\"read_key\":\"xyz\"}"))
			assert.equal("write_key = " .. store.REDACTED .. ", n=2", r("write_key = 0x1234, n=2"))
			assert.equal("Session_Key='" .. store.REDACTED .. "'", r("Session_Key='q'"))
			assert.equal("ltsk_len=32", r("ltsk_len=32"))
		end)

		it("removes key material it was not told about: long hex, hex dumps and base64", function()
			local r = function(line) return store.redact(line, {}) end
			local dump = store.hex(ATV_LTPK):gsub("(%x%x)", "%1 "):gsub(" $", "")
			assert.equal("M2 " .. store.REDACTED .. " end", r("M2 " .. dump .. " end"))
			assert.equal("pk " .. store.REDACTED, r("pk " .. store.hex(ATV_LTPK):sub(1, 32)))
			assert.equal("b64 " .. store.REDACTED, r("b64 " .. store.base64(SESSION_WRITE:sub(1, 16))))
			assert.equal("b64 " .. store.REDACTED, r("b64 " .. store.base64(SESSION_READ)))
			local colons = store.hex(LTPK):sub(1, 32):gsub("(%x%x)", "%1:"):gsub(":$", "")
			assert.equal(store.REDACTED, r(colons))
		end)

		it("keeps identities, addresses, ports, device ids and ordinary text readable", function()
			local r = function(line) return store.redact(line, { LTSK }) end
			for _, line in ipairs({
				"connected to 10.0.2.180:49153 as " .. IDENTITY,
				"box 00:00:5E:00:53:A1 (rpfl 0x36782), room 9100, proxy 9002",
				"TVSystemStatus {state: 3} after FetchAttentionState in 0.9 s",
				"SupportedActionsTopShelfItems",
				"path /control4/drivers/lua/sandbox/15/appletv_companion",
				"Room left as it is: the Apple TV woke within 20 s of a Room Off",
				"hash 0123456789abcdef0123456789abcde", -- 31 hex digits
			}) do
				assert.equal(line, r(line))
			end
		end)

		it("withholds a line with control bytes entirely", function()
			local out = store.redact("frame \1\2\3 " .. LTSK, {})
			assert.equal("[redacted: a log line with binary data, " .. #("frame \1\2\3 " .. LTSK) .. " bytes]", out)
			assert.equal("tabs\tstay", store.redact("tabs\tstay", {}))
		end)

		it("never raises, and answers a string for any string (devloop.set_redactor's contract)", function()
			local s = saved_store()
			local redact = s:redactor()
			assert.is_nil(redact(nil))
			assert.equal(5, redact(5))
			for _, line in ipairs({ "", "%", "%1", "[", "ltsk=", "=", string.rep("ab ", 500), string.rep("A1b", 400) }) do
				local ok, out = pcall(redact, line)
				assert.is_true(ok)
				assert.equal("string", type(out))
			end
		end)

		it("follows the record: a new pairing's key is covered, a forgotten one only by the generic rules", function()
			local s, db = saved_store()
			local redact = s:redactor()
			local c = credentials()
			c.ltsk = unhex("4ccd089b28ff96da9db6c346ec114e0f5b8a319f35aba624da8cf6ed4fb8a6fb") -- RFC 8032 TEST 2
			assert.is_true(s:save({ credentials = c }))
			assert.equal("k " .. store.REDACTED, redact("k " .. store.base64(c.ltsk)))
			local fresh = store.new(db.opts)
			fresh:load()
			assert.equal("k " .. store.REDACTED, fresh:redactor()("k " .. store.base64(c.ltsk)))
		end)
	end)
end)
