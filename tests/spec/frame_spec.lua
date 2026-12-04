-- atv.frame against pyatv 0.18.0's CompanionConnection (tests/fixtures/frame_vectors.lua and the
-- frames of tests/fixtures/opack_vectors.lua, made by tools/proto/vectors_codec.py): framing, the
-- reader over every way a stream can be cut, and the session seal and open with the 12-byte
-- little-endian counter nonces, the header as AAD and one counter per direction
-- (docs/research/companion-protocol.md §2.2 and §2.3).
--
-- The session runs three ways: on an oracle AEAD that knows only the (key, nonce, AAD, plaintext,
-- ciphertext) tuples pyatv used, so a wrong nonce, AAD or key finds nothing; on a spy that records
-- the exact arguments; and on the real atv/crypto over the fake C4's native crypto, when this run
-- has it (tests/helpers/c4_crypto.lua over lua-openssl).

local frame = require("atv.frame")
local V = require("fixtures.frame_vectors")
local O = require("fixtures.opack_vectors")

local function unhex(h)
	return (h:gsub("%x%x", function(p) return string.char(tonumber(p, 16)) end))
end

local function hex(s)
	return (s:gsub(".", function(c) return string.format("%02x", c:byte()) end))
end

local S = V.session
local CLIENT_TO_BOX, BOX_TO_CLIENT = unhex(S.client_to_box), unhex(S.box_to_client)

-- An AEAD that answers only what pyatv computed: key, nonce, AAD and plaintext must all be the ones
-- pyatv used for a frame, or it has no answer.
local function oracle()
	local sealed, opened = {}, {}
	local function add(key, records)
		for _, r in ipairs(records) do
			if r.plain ~= "" then
				local wire = unhex(r.wire)
				local aad, body, nonce, plain = wire:sub(1, 4), wire:sub(5), unhex(r.nonce), unhex(r.plain)
				sealed[key .. nonce .. aad .. plain] = body
				opened[key .. nonce .. aad .. body] = plain
			end
		end
	end
	add(CLIENT_TO_BOX, S.outgoing)
	add(BOX_TO_CLIENT, S.incoming)
	return {
		aead_seal = function(key, nonce, plain, aad) return sealed[key .. nonce .. (aad or "") .. plain] end,
		aead_open = function(key, nonce, body, aad) return opened[key .. nonce .. (aad or "") .. body] end,
	}
end

-- Every frame of a stream, as { type, header, payload } in hex.
local function shape(frames)
	local out = {}
	for i, f in ipairs(frames) do
		assert.equal(f.type, f[1])
		assert.equal(f.payload, f[2])
		out[i] = { f.type, hex(f.header), hex(f.payload) }
	end
	return out
end

local function all_wires()
	local wires = {}
	for _, m in ipairs(O.messages) do wires[#wires + 1] = unhex(m.frame) end
	for _, c in ipairs(V.plain) do wires[#wires + 1] = unhex(c.wire) end
	for _, r in ipairs(S.incoming) do wires[#wires + 1] = unhex(r.wire) end
	return wires
end

local function expected_shape(wires)
	local out = {}
	for i, w in ipairs(wires) do out[i] = { w:byte(1), hex(w:sub(1, 4)), hex(w:sub(5)) } end
	return out
end

describe("atv.frame", function()
	describe("encode", function()
		it("frames every payload as pyatv's CompanionConnection.send does without encryption", function()
			for _, c in ipairs(V.plain) do
				assert.equal(c.wire, hex(assert(frame.encode(c.type, unhex(c.payload)))), c.name)
			end
		end)

		it("frames every message of the research note and every pairing frame as pyatv did", function()
			for _, m in ipairs(O.messages) do
				assert.equal(m.frame, hex(assert(frame.encode(m.type, unhex(m.opack)))), m.name)
			end
		end)

		it("writes a 3-byte big-endian length", function()
			assert.equal(V.long.header, hex(frame.header(V.long.type, V.long.length)))
			local bytes = assert(frame.encode(V.long.type, string.rep(string.char(V.long.byte), V.long.length)))
			assert.equal(V.long.header, hex(bytes:sub(1, 4)))
			assert.equal(V.long.length + 4, #bytes)
			assert.equal("08ffffff", hex(frame.header(8, 0xFFFFFF)))
		end)

		it("returns nil and a reason for a bad type or a payload over 0xFFFFFF", function()
			assert.is_nil((frame.encode(256, "")))
			assert.is_nil((frame.encode(-1, "")))
			assert.is_nil((frame.encode(8, nil)))
			local saved = frame.MAX_PAYLOAD
			frame.MAX_PAYLOAD = 3
			local bytes, err = frame.encode(8, "abcd")
			frame.MAX_PAYLOAD = saved
			assert.is_nil(bytes)
			assert.is_string(err)
			assert.has_error(function() frame.header(8, 0x1000000) end)
		end)

		it("names pyatv's frame types", function()
			assert.equal(3, frame.types.PS_Start)
			assert.equal(6, frame.types.PV_Next)
			assert.equal(8, frame.types.E_OPACK)
		end)
	end)

	describe("reader", function()
		it("cuts a stream pushed at once into its frames, in order", function()
			local wires = all_wires()
			local r = frame.reader()
			local frames = r:push(table.concat(wires))
			assert.same(expected_shape(wires), shape(frames))
			assert.equal(0, r:buffered())
		end)

		it("cuts the same stream pushed one byte at a time", function()
			local wires = all_wires()
			local stream = table.concat(wires)
			local r, frames = frame.reader(), {}
			for i = 1, #stream do
				local got = assert(r:push(stream:sub(i, i)))
				for _, f in ipairs(got) do frames[#frames + 1] = f end
			end
			assert.same(expected_shape(wires), shape(frames))
			assert.equal(0, r:buffered())
		end)

		it("cuts two frames the same way wherever the stream is split", function()
			local wires = { unhex(O.messages[1].frame), unhex(S.incoming[2].wire), unhex(S.incoming[1].wire) }
			local stream = table.concat(wires)
			for i = 0, #stream do
				for j = i, #stream do
					local r, frames = frame.reader(), {}
					for _, part in ipairs({ stream:sub(1, i), stream:sub(i + 1, j), stream:sub(j + 1) }) do
						for _, f in ipairs(assert(r:push(part))) do frames[#frames + 1] = f end
					end
					assert.same(expected_shape(wires), shape(frames), i .. "/" .. j)
				end
			end
		end)

		it("cuts the stream in chunks of every size from 1 to 64 and of irregular sizes", function()
			local wires = all_wires()
			local stream = table.concat(wires)
			local seed = 12345
			for size = 1, 70 do
				local r, frames, pos = frame.reader(), {}, 1
				while pos <= #stream do
					local n = size
					if size > 64 then
						seed = (seed * 1103515245 + 12345) % 2147483648
						n = 1 + seed % 300
					end
					for _, f in ipairs(assert(r:push(stream:sub(pos, pos + n - 1)))) do frames[#frames + 1] = f end
					pos = pos + n
				end
				assert.same(expected_shape(wires), shape(frames), size)
			end
		end)

		it("holds a part of a frame until the rest comes, and counts what it holds", function()
			local wire = unhex(O.messages[1].frame)
			local r = frame.reader()
			assert.same({}, r:push(""))
			assert.same({}, r:push(wire:sub(1, 3)))
			assert.equal(3, r:buffered())
			assert.same({}, r:push(wire:sub(4, 10)))
			assert.equal(10, r:buffered())
			local frames = r:push(wire:sub(11) .. wire:sub(1, 2))
			assert.equal(1, #frames)
			assert.equal(wire:sub(5), frames[1].payload)
			assert.equal(2, r:buffered())
		end)

		it("joins a long frame that comes in small chunks once", function()
			local payload = string.rep(string.char(V.long.byte), V.long.length)
			local stream = unhex(V.long.header) .. payload .. unhex("01000000")
			local r, frames = frame.reader({ max_payload = frame.MAX_PAYLOAD }), {}
			for pos = 1, #stream, 1000 do
				for _, f in ipairs(assert(r:push(stream:sub(pos, pos + 999)))) do frames[#frames + 1] = f end
			end
			assert.equal(2, #frames)
			assert.equal(V.long.length, #frames[1].payload)
			assert.is_true(frames[1].payload == payload)
			assert.equal(1, frames[2].type)
			assert.equal("", frames[2].payload)
		end)

		it("stops at a frame over max_payload and stays stopped", function()
			local r = frame.reader({ max_payload = 16 })
			local frames, err = r:push(unhex("08000010") .. string.rep("x", 16) .. unhex("08000011"))
			assert.is_nil(frames)
			assert.is_truthy(err:find("over the limit of 16", 1, true), err)
			assert.is_nil((r:push(unhex("01000000"))))
			assert.equal(1048576, frame.MAX_PAYLOAD_DEFAULT)
			assert.is_nil((frame.reader():push(unhex("08100001"))))
			assert.has_error(function() frame.reader({ max_payload = 0x1000000 }) end)
			assert.has_error(function() frame.reader():push(nil) end)
		end)
	end)

	describe("nonce", function()
		it("is the counter in 8 little-endian bytes and then 4 zero bytes", function()
			assert.equal("000000000000000000000000", hex(frame.nonce(0)))
			assert.equal("010000000000000000000000", hex(frame.nonce(1)))
			assert.equal("000100000000000000000000", hex(frame.nonce(256)))
			assert.equal("000000000100000000000000", hex(frame.nonce(2 ^ 32)))
			assert.equal("ffffffffffff1f0000000000", hex(frame.nonce(2 ^ 53 - 1)))
			for _, r in ipairs(S.outgoing) do
				if r.nonce ~= "" then
					assert.equal(r.nonce, hex(frame.nonce(tonumber(r.nonce:sub(1, 2), 16))), r.name)
				end
			end
			assert.has_error(function() frame.nonce(-1) end)
			assert.has_error(function() frame.nonce(0.5) end)
			assert.has_error(function() frame.nonce(2 ^ 53) end)
		end)
	end)

	describe("session", function()
		local function client(aead) return frame.session(BOX_TO_CLIENT, CLIENT_TO_BOX, aead or oracle()) end
		local function box(aead) return frame.session(CLIENT_TO_BOX, BOX_TO_CLIENT, aead or oracle()) end

		it("seals the client's frames as pyatv did, an empty one without a counter", function()
			local s = client()
			for _, r in ipairs(S.outgoing) do
				local wire, err = s:seal(r.type, unhex(r.plain))
				assert.is_nil(err, r.name)
				assert.equal(r.wire, hex(wire), r.name)
			end
			local reads, writes = s:counters()
			assert.equal(0, reads)
			assert.equal(4, writes)
		end)

		it("opens the box's frames as pyatv did, whatever their type, through the reader", function()
			local s = client()
			local stream = {}
			for _, r in ipairs(S.incoming) do stream[#stream + 1] = unhex(r.wire) end
			local frames = frame.reader():push(table.concat(stream))
			assert.equal(#S.incoming, #frames)
			for i, f in ipairs(frames) do
				local plain, err = s:open_frame(f)
				assert.is_nil(err, S.incoming[i].name)
				assert.equal(S.incoming[i].plain, hex(plain), S.incoming[i].name)
			end
			local reads, writes = s:counters()
			assert.equal(5, reads)
			assert.equal(0, writes)
		end)

		it("plays the box too: its frames seal to pyatv's bytes and the client's open", function()
			local s = box()
			for _, r in ipairs(S.incoming) do
				assert.equal(r.wire, hex(assert(s:seal(r.type, unhex(r.plain)))), r.name)
			end
			for _, r in ipairs(S.outgoing) do
				local wire = unhex(r.wire)
				assert.equal(r.plain, hex(assert(s:open(r.type, wire:sub(1, 4), wire:sub(5)))), r.name)
			end
		end)

		it("hands the AEAD the write key, the counter nonce and the header with the tag's length", function()
			local calls = {}
			local spy = {
				aead_seal = function(key, nonce, plain, aad)
					calls[#calls + 1] = { "seal", key, nonce, plain, aad }
					return plain .. string.rep("T", 16)
				end,
				aead_open = function(key, nonce, body, aad)
					calls[#calls + 1] = { "open", key, nonce, body, aad }
					return body:sub(1, -17)
				end,
			}
			local s = client(spy)
			assert.equal(hex(unhex("08000013") .. "abc" .. string.rep("T", 16)), hex(assert(s:seal(8, "abc"))))
			assert.equal("08000000", hex(assert(s:seal(8, ""))))
			assert.equal("0100001101", hex(assert(s:seal(1, "\1")):sub(1, 5)))
			assert.equal("xy", s:open(8, unhex("08000012"), "xy" .. string.rep("T", 16)))
			assert.equal("", s:open(1, unhex("01000000"), ""))
			assert.same({
				{ "seal", CLIENT_TO_BOX, frame.nonce(0), "abc", unhex("08000013") },
				{ "seal", CLIENT_TO_BOX, frame.nonce(1), "\1", unhex("01000011") },
				{ "open", BOX_TO_CLIENT, frame.nonce(0), "xy" .. string.rep("T", 16), unhex("08000012") },
			}, calls)
		end)

		it("refuses a frame with a bad tag, and that frame still uses its counter value up", function()
			local s = client()
			local first = unhex(S.incoming[1].wire)
			local tampered = first:sub(1, -2) .. string.char((first:byte(-1) + 1) % 256)
			local plain, err = s:open(8, tampered:sub(1, 4), tampered:sub(5))
			assert.is_nil(plain)
			assert.equal("bad tag", err)
			local third = unhex(S.incoming[3].wire)
			assert.equal(S.incoming[3].plain, hex(assert(s:open(8, third:sub(1, 4), third:sub(5)))))
			local reads = s:counters()
			assert.equal(2, reads)
		end)

		it("refuses a body shorter than a tag without asking the AEAD", function()
			local asked = false
			local s = client({
				aead_seal = function() asked = true end,
				aead_open = function() asked = true end,
			})
			local plain, err = s:open(8, unhex("08000005"), "12345")
			assert.is_nil(plain)
			assert.equal("bad tag", err)
			assert.is_false(asked)
			assert.equal(1, (s:counters()))
		end)

		it("returns nil and a reason when the AEAD gives no ciphertext, and never reuses that nonce", function()
			local nonces = {}
			local s = client({
				aead_seal = function(_, nonce, plain)
					nonces[#nonces + 1] = nonce
					if #nonces == 1 then return nil, "refused" end
					return plain .. string.rep("T", 16)
				end,
				aead_open = function() end,
			})
			local wire, err = s:seal(8, "abc")
			assert.is_nil(wire)
			assert.is_string(err)
			assert.is_string((s:seal(8, "abc")))
			assert.same({ frame.nonce(0), frame.nonce(1) }, nonces)
		end)

		it("raises for programming errors: key lengths, a missing AEAD, a header that does not match", function()
			local aead = oracle()
			assert.has_error(function() frame.session("short", CLIENT_TO_BOX, aead) end)
			assert.has_error(function() frame.session(BOX_TO_CLIENT, nil, aead) end)
			assert.has_error(function() frame.session(BOX_TO_CLIENT, CLIENT_TO_BOX, {}) end)
			local s = client()
			assert.has_error(function() s:open(8, "abc", "") end)
			assert.has_error(function() s:open(7, unhex("08000000"), "") end)
			assert.has_error(function() s:open(8, unhex("08000003"), "ab") end)
			assert.has_error(function() s:seal(300, "x") end)
			assert.has_error(function() s:seal(8, nil) end)
		end)
	end)

	describe("session on the real atv/crypto", function()
		local fake = require("helpers.fake_c4")
		local available, why = fake.crypto_available()
		local crypto

		before_each(function()
			if available then
				fake.install_c4({}, { crypto = true })
				crypto = require("atv.crypto")
			end
		end)

		local function real(name, fn)
			if available then
				it(name, fn)
			else
				pending(name .. " (no native crypto in this run: " .. tostring(why) .. ")")
			end
		end

		real("seals and opens pyatv's frames byte for byte, and refuses a tampered one", function()
			local c = frame.session(BOX_TO_CLIENT, CLIENT_TO_BOX, crypto)
			for _, r in ipairs(S.outgoing) do
				assert.equal(r.wire, hex(assert(c:seal(r.type, unhex(r.plain)))), r.name)
			end
			for _, f in ipairs(frame.reader():push(unhex(S.incoming[1].wire) .. unhex(S.incoming[2].wire))) do
				assert.is_string((c:open_frame(f)))
			end
			local b = frame.session(CLIENT_TO_BOX, BOX_TO_CLIENT, crypto)
			for _, r in ipairs(S.outgoing) do
				local wire = unhex(r.wire)
				assert.equal(r.plain, hex(assert(b:open(r.type, wire:sub(1, 4), wire:sub(5)))), r.name)
			end
			local wire = unhex(S.incoming[3].wire)
			local plain, err = c:open(8, wire:sub(1, 4), wire:sub(5, -2) .. string.char((wire:byte(-1) + 1) % 256))
			assert.is_nil(plain)
			assert.equal("bad tag", err)
		end)
	end)
end)
