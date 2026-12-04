-- What pairing with the Apple TV produced and where the box was last found
-- (#2, docs/v1-design.md §1 item 1 and §3.5): the pairing's credentials, the
-- box's mDNS identity (rpMRtID) and the last address and port, in the
-- driver's persisted data under one key, versioned; and the redactor that
-- keeps the pairing's secret key and the session keys out of every log line
-- the dev loop ships (devloop.set_redactor).
--
--   local s = store.new{ get = fn(name, encrypted), set = fn(name, value, encrypted),
--                        delete = fn(name), log = log }
--     or store.new{ c4 = C4 }, which uses C4:PersistGetValue,
--     C4:PersistSetValue and C4:PersistDeleteValue.
--   s:load()      → record, problem: reads the storage once (later calls
--                   answer from memory). record is a copy, { credentials,
--                   identity, address, port }, any of them nil; problem is
--                   nil, or a log-safe text saying what was dropped
--   s:record()    → a copy of the record in memory
--   s:paired()    → true when complete credentials are held
--   s:save(t)     merges the fields `t` holds (false removes one):
--                   credentials = { ltsk, ltpk, atv_id, atv_ltpk, client_id,
--                   ... } (byte strings, replaced whole: pairing.lua's setup
--                   result as it is, whose atv_info is not kept; a further
--                   string field such as companion.lua's rp_id is kept),
--                   identity, address,
--                   port. → true written, false unchanged (nothing written),
--                   or nil and the name of the field refused or "persist
--                   failed" (nothing changes then)
--   s:clear()     everything gone, the key deleted (Forget Pairing)
--   s:summary()   a log-safe line: what is held, never a value
--   s:add_secret(bytes)  a runtime secret (the session's read and write keys,
--                   the SRP session key) for the redactor; never persisted
--   s:clear_secrets()    forgets those (the session closed)
--   s:redactor()  → fn(line) → line: for devloop.set_redactor
--   store.redact(line, secrets) → line: the same, for a given list of byte
--                   strings
--
-- The persisted value [verified: API 26.5_persistence/_4-PersistSetValue.md
-- and _3-PersistGetValue.md: a string, a number, a boolean or a table, with
-- an optional `encrypted` flag; an empty value does not remove a value, so
-- clear() uses _2-PersistDeleteValue.md] is one string, written and read with
-- the encrypted flag, as the owner's Hue bridge driver keeps its application
-- key on the same controllers (corytron/c4-hue-driver
-- src/hue_bridge/bridge/credentials.lua). Its lines are `name=value`:
--   v=1                 the version (store.VERSION)
--   c.<field>=<hex>     each credential field, its bytes in hex: byte
--                       strings are never handed to the database raw, since
--                       a NUL byte may not survive it [assumed]
--   identity=<text>     the box's rpMRtID
--   address=<text>      the last address (IPv4, IPv6 or a host name)
--   port=<digits>       the last Companion port
-- A name this version does not know (a newer driver's) is kept and written
-- back unchanged, and a newer version number is kept.
--
-- Corruption-tolerant, never raising: a stored value that is not a string is
-- ignored (never deleted); a line or field that fails its check is dropped
-- and named in `problem`; credentials missing a required field load as nil
-- (pair again); a storage call that raises is logged. Writes are strict: a
-- field that fails its check refuses the whole save. Only changes are
-- written.
--
-- PersistSetValue hands the value to a database thread, so PersistGetValue
-- may not return a value written moments earlier [verified: the same SDK
-- page's usage note]: the record in memory is the truth after the first load.

local store = {}

local S = {}
S.__index = S

store.KEY = "atv.record"
store.VERSION = 1
store.REDACTED = "[redacted]"
store.MAX_SECRETS = 16
store.MAX_LINES = 64
store.MAX_LINE = 1024

-- The credential fields pair-verify needs (v1-design §3.3: pairing.lua's
-- setup result), with their byte lengths: Ed25519 keys are 32 bytes (a 64-byte
-- seed-and-public secret key is accepted too); the ids are short byte strings.
store.CREDENTIALS = { "ltsk", "ltpk", "atv_id", "atv_ltpk", "client_id" }
local LENGTHS = {
	ltsk = { 32, 64 },
	ltpk = { 32 },
	atv_ltpk = { 32 },
	atv_id = { 1, 128, range = true },
	client_id = { 1, 128, range = true },
}
local EXTRA_MAX = 256  -- bytes of a credential field this version does not know
-- Fields of pairing.lua's setup result that are not credentials and are not
-- kept: atv_info, the box's decoded M6 details (name, model), for display.
local NOT_KEPT = { atv_info = true }

-- The names whose values the redactor always removes, whatever their form.
store.SECRET_LABELS = { "ltsk", "read_key", "write_key", "session_key", "shared_secret", "private_key", "seed" }

local function nop() end
local NOLOG = { debug = nop, info = nop, warn = nop }

-- Encodings ---------------------------------------------------------------------

function store.hex(bytes)
	return (bytes:gsub(".", function(c) return string.format("%02x", c:byte()) end))
end

local function unhex(text)
	if type(text) ~= "string" or #text % 2 ~= 0 or text:find("%X") then return nil end
	return (text:gsub("%x%x", function(h) return string.char(tonumber(h, 16)) end))
end

local B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

function store.base64(bytes)
	local out = {}
	for i = 1, #bytes, 3 do
		local a, b, c = bytes:byte(i, i + 2)
		local n = a * 65536 + (b or 0) * 256 + (c or 0)
		local q = {}
		for k = 4, 1, -1 do
			local d = n % 64
			q[k] = B64:sub(d + 1, d + 1)
			n = (n - d) / 64
		end
		if not c then q[4] = "=" end
		if not b then q[3] = "=" end
		out[#out + 1] = table.concat(q)
	end
	return table.concat(out)
end

-- Checks: value → cleaned value | nil -----------------------------------------------

local function check_bytes(name, v)
	if type(v) ~= "string" then return nil end
	local len = LENGTHS[name]
	if not len then
		return #v <= EXTRA_MAX and v or nil
	end
	if len.range then
		return (#v >= len[1] and #v <= len[2]) and v or nil
	end
	for _, n in ipairs(len) do
		if #v == n then return v end
	end
	return nil
end

local function check_identity(v)
	if type(v) == "string" and #v >= 1 and #v <= 128 and v:match("^[%w%-%.:_]+$") then return v end
	return nil
end

local function check_address(v)
	if type(v) == "string" and #v >= 1 and #v <= 253 and v:match("^[%w%.%-:]+$") then return v end
	return nil
end

local function check_port(v)
	if type(v) == "string" and v:match("^%d+$") and #v <= 5 then v = tonumber(v) end
	if type(v) == "number" and v == math.floor(v) and v >= 1 and v <= 65535 then return v end
	return nil
end

local function credential_name(name)
	return type(name) == "string" and #name <= 32 and name:match("^[%a_][%w_]*$") ~= nil
end

-- Credentials as given to save: a copy | nil, the first field refused.
local function check_credentials(c)
	if type(c) ~= "table" then return nil, "credentials" end
	local out = {}
	for _, name in ipairs(store.CREDENTIALS) do
		local v = check_bytes(name, c[name])
		if v == nil then return nil, "credentials." .. name end
		out[name] = v
	end
	for name, value in pairs(c) do
		if not LENGTHS[name] and not NOT_KEPT[name] then
			local v = credential_name(name) and check_bytes(name, value) or nil
			if v == nil then return nil, "credentials." .. tostring(name) end
			out[name] = v
		end
	end
	return out
end

local function complete(c)
	if type(c) ~= "table" then return false end
	for _, name in ipairs(store.CREDENTIALS) do
		if c[name] == nil then return false end
	end
	return true
end

local function copy(t)
	if type(t) ~= "table" then return t end
	local out = {}
	for k, v in pairs(t) do out[k] = copy(v) end
	return out
end

-- The persisted text ------------------------------------------------------------------

local function sorted_keys(t)
	local keys = {}
	for k in pairs(t) do keys[#keys + 1] = k end
	table.sort(keys)
	return keys
end

-- record { credentials, identity, address, port }, extra (lines kept as they
-- were), version → the text.
function store.encode(record, extra, version)
	local lines = { "v=" .. tostring(version or store.VERSION) }
	local c = record.credentials
	if type(c) == "table" then
		for _, name in ipairs(sorted_keys(c)) do
			lines[#lines + 1] = "c." .. name .. "=" .. store.hex(c[name])
		end
	end
	if record.identity then lines[#lines + 1] = "identity=" .. record.identity end
	if record.address then lines[#lines + 1] = "address=" .. record.address end
	if record.port then lines[#lines + 1] = "port=" .. string.format("%d", record.port) end
	for _, line in ipairs(extra or {}) do lines[#lines + 1] = line end
	return table.concat(lines, "\n")
end

-- The text → record, problems (a list of log-safe texts), extra, version.
function store.decode(text)
	local record, problems, extra = {}, {}, {}
	if type(text) ~= "string" then
		problems[1] = "the stored value is a " .. type(text) .. ", not a record"
		return record, problems, extra, nil
	end
	local version
	local creds, bad_creds = {}, false
	local n = 0
	for line in text:gmatch("[^\n]+") do
		n = n + 1
		local name, value = line:match("^([%w%._%-]+)=(.*)$")
		if n > store.MAX_LINES then
			problems[#problems + 1] = "lines after " .. store.MAX_LINES .. " dropped"
			break
		elseif not name or #line > store.MAX_LINE then
			problems[#problems + 1] = "line " .. n .. " dropped (not name=value)"
		elseif name == "v" then
			version = value:match("^%d+$") and tonumber(value) or nil
			if not version or version < 1 then
				version = nil
				problems[#problems + 1] = "version dropped (not a number)"
			end
		elseif name:sub(1, 2) == "c." then
			local field = name:sub(3)
			local bytes = credential_name(field) and unhex(value) or nil
			bytes = bytes and check_bytes(field, bytes) or nil
			if bytes then
				creds[field] = bytes
			else
				bad_creds = true
				problems[#problems + 1] = "credentials." .. field .. " dropped"
			end
		elseif name == "identity" or name == "address" or name == "port" then
			local v = (name == "identity" and check_identity(value)) or (name == "address" and check_address(value))
				or (name == "port" and check_port(value)) or nil
			if v then
				record[name] = v
			else
				problems[#problems + 1] = name .. " dropped"
			end
		else
			extra[#extra + 1] = line
		end
	end
	if not version then
		problems[#problems + 1] = "no version: read as version " .. store.VERSION
	elseif version > store.VERSION then
		problems[#problems + 1] = "written by a newer driver (version " .. version .. "): kept"
	end
	if next(creds) ~= nil then
		if complete(creds) and not bad_creds then
			record.credentials = creds
		else
			problems[#problems + 1] = "credentials incomplete: pairing needed"
		end
	end
	return record, problems, extra, version
end

-- The store ------------------------------------------------------------------------------

function store.new(opts)
	opts = opts or {}
	local self = setmetatable({}, S)
	local c4 = opts.c4
	self.get = opts.get or (c4 and function(name, encrypted) return c4:PersistGetValue(name, encrypted) end)
	self.set = opts.set or (c4 and function(name, value, encrypted) return c4:PersistSetValue(name, value, encrypted) end)
	self.delete = opts.delete or (c4 and function(name) return c4:PersistDeleteValue(name) end)
	self.log = opts.log or NOLOG
	self.rec = {}
	self.extra = {}
	self.version = store.VERSION
	self.written = nil      -- the text last read or written
	self.loaded = false
	self.secrets = {}       -- runtime secrets (add_secret)
	self.needles = nil      -- the redactor's cache
	return self
end

function S:load()
	if self.loaded then return copy(self.rec), nil end
	self.loaded = true
	if type(self.get) ~= "function" then
		return copy(self.rec), "no storage"
	end
	local ok, value = pcall(self.get, store.KEY, true)
	if not ok then
		self.log.warn("store: reading the pairing failed: %s", tostring(value))
		return copy(self.rec), "the storage could not be read"
	end
	if value == nil then
		return copy(self.rec), nil
	end
	local record, problems, extra, version = store.decode(value)
	self.rec, self.extra = record, extra
	self.version = math.max(version or store.VERSION, store.VERSION)
	self.written = type(value) == "string" and value or nil
	self.needles = nil
	local problem = #problems > 0 and table.concat(problems, "; ") or nil
	if problem then
		self.log.warn("store: %s", problem)
	end
	return copy(self.rec), problem
end

function S:record()
	return copy(self.rec)
end

function S:paired()
	return complete(self.rec.credentials)
end

function S:save(t)
	if type(t) ~= "table" then return nil, "nothing to save" end
	if not self.loaded then self:load() end
	local new = copy(self.rec)
	if t.credentials ~= nil then
		if t.credentials == false then
			new.credentials = nil
		else
			local c, why = check_credentials(t.credentials)
			if not c then return nil, why end
			new.credentials = c
		end
	end
	local checks = { identity = check_identity, address = check_address, port = check_port }
	for _, name in ipairs({ "identity", "address", "port" }) do
		local v = t[name]
		if v == false then
			new[name] = nil
		elseif v ~= nil then
			local cleaned = checks[name](v)
			if cleaned == nil then return nil, name end
			new[name] = cleaned
		end
	end
	local text = store.encode(new, self.extra, self.version)
	if text == self.written then
		self.rec = new
		return false
	end
	if type(self.set) ~= "function" then return nil, "persist failed" end
	local ok, err = pcall(self.set, store.KEY, text, true)
	if not ok then
		self.log.warn("store: writing the pairing failed: %s", tostring(err))
		return nil, "persist failed"
	end
	self.rec, self.written, self.needles = new, text, nil
	return true
end

function S:clear()
	self.loaded = true
	self.rec, self.extra, self.version, self.written, self.needles = {}, {}, store.VERSION, nil, nil
	if type(self.delete) ~= "function" then return nil, "persist failed" end
	local ok, err = pcall(self.delete, store.KEY)
	if not ok then
		self.log.warn("store: deleting the pairing failed: %s", tostring(err))
		return nil, "persist failed"
	end
	return true
end

function S:summary()
	local r = self.rec
	return string.format("%s; %s; %s", self:paired() and "paired" or "not paired",
		r.identity and "identity known" or "no identity",
		r.address and (r.port and "address and port cached" or "address cached") or "no address cached")
end

-- The redactor --------------------------------------------------------------------------

function S:add_secret(bytes)
	if type(bytes) ~= "string" or #bytes < 8 then return end
	for _, s in ipairs(self.secrets) do
		if s == bytes then return end
	end
	self.secrets[#self.secrets + 1] = bytes
	if #self.secrets > store.MAX_SECRETS then table.remove(self.secrets, 1) end
	self.needles = nil
end

function S:clear_secrets()
	self.secrets = {}
	self.needles = nil
end

-- Every form of every secret held, longest first.
local function needles_of(secrets)
	local list, seen = {}, {}
	local function add(n)
		if #n >= 8 and not seen[n] then
			seen[n] = true
			list[#list + 1] = n
		end
	end
	for _, s in ipairs(secrets) do
		if type(s) == "string" and #s >= 8 then
			local h, b = store.hex(s), store.base64(s)
			add(s)
			add(h)
			add(h:upper())
			add(b)
			add((b:gsub("=+$", "")))
		end
	end
	table.sort(list, function(x, y) return #x > #y end)
	return list
end

function S:secrets_now()
	local list = {}
	local c = self.rec.credentials
	if type(c) == "table" and c.ltsk then list[1] = c.ltsk end
	for _, s in ipairs(self.secrets) do list[#list + 1] = s end
	return list
end

function S:redactor()
	return function(line)
		if not self.needles then self.needles = needles_of(self:secrets_now()) end
		return store.redact(line, nil, self.needles)
	end
end

local function replace_plain(line, needle, repl)
	local out, pos = nil, 1
	while true do
		local s, e = line:find(needle, pos, true)
		if not s then break end
		out = out or {}
		out[#out + 1] = line:sub(pos, s - 1)
		out[#out + 1] = repl
		pos = e + 1
	end
	if not out then return line end
	out[#out + 1] = line:sub(pos)
	return table.concat(out)
end

-- A case-blind Lua pattern for a label of letters and underscores.
local function blind(label)
	return (label:gsub("%a", function(ch) return "[" .. ch:lower() .. ch:upper() .. "]" end))
end

local LABELLED = {}
for i, label in ipairs(store.SECRET_LABELS) do
	LABELLED[i] = "(" .. blind(label) .. "[\"']?%s*[=:]%s*[\"']?)[^%s,;\"'}%]]+"
end

-- Hex dumps: at least 16 two-digit groups, each separated by one space or colon.
local function redact_dumps(line)
	local out, pos, i = nil, 1, 1
	while true do
		local s = line:find("%x%x[ :]%x%x", i)
		if not s then break end
		local j, groups = s, 0
		while true do
			groups = groups + 1
			if line:sub(j + 2, j + 2):match("^[ :]$") and line:sub(j + 3, j + 4):match("^%x%x$") then
				j = j + 3
			else
				j = j + 2
				break
			end
		end
		if groups >= 16 then
			out = out or {}
			out[#out + 1] = line:sub(pos, s - 1)
			out[#out + 1] = store.REDACTED
			pos = j
		end
		i = j
	end
	if not out then return line end
	out[#out + 1] = line:sub(pos)
	return table.concat(out)
end

local function base64ish(run)
	local body = run:gsub("=+$", "")
	if #body < 22 then return nil end
	local upper, lower = body:find("%u") ~= nil, body:find("%l") ~= nil
	if not (upper and lower) then return nil end
	if #body >= 40 or body:find("[%d%+/]") then return store.REDACTED end
	return nil
end

-- `line` with every secret in `secrets` (byte strings) and anything that
-- looks like key material removed: a line with control bytes entirely; then
-- each secret raw, in hex (either case) and in base64 (padded or not); then
-- the value after a secret's label (ltsk=…, "read_key": "…"); then hex
-- dumps of 16 bytes or more, hex runs of 32 digits or more (16 bytes), and
-- base64 runs of 22 characters or more (16 bytes) in mixed case with a digit,
-- + or / (any mixed-case run from 40). Identities (UUIDs), MAC and IP
-- addresses, ports and device ids stay readable. Never raises.
function store.redact(line, secrets, needles)
	if type(line) ~= "string" then return line end
	if line:find("[%z\1-\8\11\12\14-\31\127]") then
		return string.format("[redacted: a log line with binary data, %d bytes]", #line)
	end
	needles = needles or needles_of(secrets or {})
	for _, n in ipairs(needles) do
		line = replace_plain(line, n, store.REDACTED)
	end
	for _, pattern in ipairs(LABELLED) do
		line = line:gsub(pattern, "%1" .. store.REDACTED)
	end
	line = redact_dumps(line)
	line = line:gsub("%x+", function(run)
		if #run >= 32 then return store.REDACTED end
	end)
	line = line:gsub("[%w%+/]+=*", base64ish)
	return line
end

return store
