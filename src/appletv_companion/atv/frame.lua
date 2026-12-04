-- atv/frame.lua: the Companion protocol's frames and their session encryption
-- (docs/research/companion-protocol.md §2.2 and §2.3; the interface is
-- docs/v1-design.md §3.2). Our own Lua, written from pyatv's implementation (MIT,
-- read and cited, not copied): pyatv/protocols/companion/connection.py
-- (FrameType, CompanionConnection.send and data_received, enable_encryption) and
-- pyatv/support/chacha20.py (Chacha20Cipher with nonce_length 12).
--
-- A frame is one type byte, a 3-byte big-endian payload length and the payload.
-- After pair-verify every non-empty payload is ChaCha20-Poly1305 ciphertext with
-- its 16-byte tag, and the length counts the tag.
--
--   frame.encode(type, payload) → bytes | nil, err
--   frame.header(type, length) → the 4 header bytes
--   frame.reader([opts]) → r
--     r:push(bytes) → list of frames | nil, err. A frame is
--       { type, payload, type = …, header = 4 bytes as received, payload = … }
--       (positional and named both). Partial chunks wait in the reader and several
--       frames in one chunk come out in order. A frame announcing more than
--       opts.max_payload bytes (default frame.MAX_PAYLOAD_DEFAULT, 1 MiB; at most
--       frame.MAX_PAYLOAD, 0xFFFFFF) stops the reader: that push and every later one
--       return nil, err, and the caller closes the connection.
--     r:buffered() → the number of bytes waiting for the rest of their frame.
--   frame.session(read_key, write_key, aead) → s
--     aead is the interface of atv/crypto.lua (docs/v1-design.md §3.1), called as
--     aead.aead_seal(key32, nonce12, plaintext, aad) → ciphertext .. tag16 and
--     aead.aead_open(key32, nonce12, ciphertext .. tag16, aad) → plaintext | nil.
--     s:seal(type, payload) → frame bytes | nil, err
--     s:open(type, header4, body) → payload | nil, err ("bad tag")
--     s:open_frame(frame) → the same, for a frame of r:push
--     s:counters() → read count, write count
--   Each direction has its own counter from 0; the nonce for counter c is c as a
--   12-byte little-endian integer (frame.nonce). The AAD is the 4-byte header as
--   sent, its length counting the tag. An empty payload is neither sealed nor
--   opened and takes no counter value. Every non-empty frame opened takes one,
--   whatever its type, before its tag is checked, so a frame with a bad tag uses
--   its value up (pyatv's data_received and Chacha20Cipher.decrypt); a failed seal
--   uses one up too, so no nonce is ever offered twice. Counters stay exact to 2^53
--   frames, far beyond any connection.
--   frame.types: the frame type numbers of connection.py's FrameType.
-- A type or header that does not match its arguments, or a key that is not 32
-- bytes, is a programming error and raises.

local M = {}

local byte, char, sub, format = string.byte, string.char, string.sub, string.format
local floor, concat = math.floor, table.concat

M.HEADER_LENGTH = 4
M.TAG_LENGTH = 16
M.MAX_PAYLOAD = 0xFFFFFF
M.MAX_PAYLOAD_DEFAULT = 1048576

M.types = {
	NoOp = 0x01,
	PS_Start = 0x03,
	PS_Next = 0x04,
	PV_Start = 0x05,
	PV_Next = 0x06,
	U_OPACK = 0x07,
	E_OPACK = 0x08,
	P_OPACK = 0x09,
	PA_Req = 0x0A,
	PA_Rsp = 0x0B,
	SessionStartRequest = 0x10,
	SessionStartResponse = 0x11,
	SessionData = 0x12,
	FamilyIdentityRequest = 0x20,
	FamilyIdentityResponse = 0x21,
	FamilyIdentityUpdate = 0x22,
}

local function is_type(t)
	return type(t) == "number" and t == floor(t) and t >= 0 and t <= 255
end

function M.header(ftype, length)
	if not is_type(ftype) then error("frame.header: type must be 0 to 255", 2) end
	if type(length) ~= "number" or length ~= floor(length) or length < 0 or length > M.MAX_PAYLOAD then
		error("frame.header: length must be 0 to 0xFFFFFF", 2)
	end
	return char(ftype, floor(length / 65536), floor(length / 256) % 256, length % 256)
end

function M.encode(ftype, payload)
	if not is_type(ftype) then return nil, "frame: type must be 0 to 255" end
	if type(payload) ~= "string" then return nil, "frame: payload must be a string" end
	if #payload > M.MAX_PAYLOAD then return nil, format("frame: payload of %d bytes is over 0xFFFFFF", #payload) end
	return M.header(ftype, #payload) .. payload
end

-- The 12-byte nonce of counter c: c little-endian in bytes 1 to 8, then 4 zero bytes.
function M.nonce(c)
	if type(c) ~= "number" or c ~= floor(c) or c < 0 or c >= 2 ^ 53 then
		error("frame.nonce: counter must be an integer 0 ≤ c < 2^53", 2)
	end
	local t = {}
	for i = 1, 8 do
		local b = c % 256
		t[i] = b
		c = (c - b) / 256
	end
	return char(unpack(t)) .. "\0\0\0\0"
end

---------------------------------------------------------------------------
-- Reader
---------------------------------------------------------------------------

local Reader = {}
Reader.__index = Reader

function M.reader(opts)
	local max = opts and opts.max_payload or M.MAX_PAYLOAD_DEFAULT
	if type(max) ~= "number" or max < 0 or max > M.MAX_PAYLOAD then
		error("frame.reader: max_payload must be 0 to 0xFFFFFF", 2)
	end
	-- buf[pos..] is read; chunks, have bytes in all with buf's rest, wait to be joined
	-- only when a whole frame is there, so a large frame in small chunks is joined once.
	return setmetatable({ max = max, buf = "", pos = 1, chunks = {}, have = 0, need = nil, err = nil }, Reader)
end

local function flatten(r)
	if #r.chunks > 0 then
		r.buf = sub(r.buf, r.pos) .. concat(r.chunks)
		r.pos = 1
		r.chunks = {}
	end
end

function Reader:push(bytes)
	if self.err then return nil, self.err end
	if type(bytes) ~= "string" then error("frame reader: push needs a string", 2) end
	if #bytes > 0 then
		self.chunks[#self.chunks + 1] = bytes
		self.have = self.have + #bytes
	end
	local out = {}
	while true do
		if not self.need then
			if self.have < 4 then break end
			flatten(self)
			local p = self.pos
			local b1, b2, b3 = byte(self.buf, p + 1, p + 3)
			local len = b1 * 65536 + b2 * 256 + b3
			if len > self.max then
				self.err = format("frame: type 0x%02x announces %d bytes, over the limit of %d", byte(self.buf, p), len,
					self.max)
				return nil, self.err
			end
			self.need = 4 + len
		end
		if self.have < self.need then break end
		flatten(self)
		local p = self.pos
		local header = sub(self.buf, p, p + 3)
		local payload = sub(self.buf, p + 4, p + self.need - 1)
		local t = byte(header, 1)
		out[#out + 1] = { t, payload, type = t, header = header, payload = payload }
		self.pos = p + self.need
		self.have = self.have - self.need
		self.need = nil
	end
	if self.have == 0 then
		self.buf, self.pos = "", 1
	end
	return out
end

function Reader:buffered()
	return self.have
end

---------------------------------------------------------------------------
-- Session
---------------------------------------------------------------------------

local Session = {}
Session.__index = Session

function M.session(read_key, write_key, aead)
	if type(read_key) ~= "string" or #read_key ~= 32 then error("frame.session: read_key must be 32 bytes", 2) end
	if type(write_key) ~= "string" or #write_key ~= 32 then error("frame.session: write_key must be 32 bytes", 2) end
	if type(aead) ~= "table" or type(aead.aead_seal) ~= "function" or type(aead.aead_open) ~= "function" then
		error("frame.session: aead must provide aead_seal and aead_open", 2)
	end
	return setmetatable({ rk = read_key, wk = write_key, aead = aead, rc = 0, wc = 0 }, Session)
end

function Session:seal(ftype, payload)
	if not is_type(ftype) then error("frame session: type must be 0 to 255", 2) end
	if type(payload) ~= "string" then error("frame session: payload must be a string", 2) end
	if #payload == 0 then return M.header(ftype, 0) end
	local length = #payload + M.TAG_LENGTH
	if length > M.MAX_PAYLOAD then return nil, format("frame: payload of %d bytes is over the limit", #payload) end
	local header = M.header(ftype, length)
	local nonce = M.nonce(self.wc)
	self.wc = self.wc + 1
	local sealed = self.aead.aead_seal(self.wk, nonce, payload, header)
	if type(sealed) ~= "string" or #sealed ~= length then
		return nil, "frame: the AEAD returned no ciphertext of the expected length"
	end
	return header .. sealed
end

function Session:open(ftype, header, body)
	if type(header) ~= "string" or #header ~= 4 then error("frame session: header must be 4 bytes", 2) end
	if type(body) ~= "string" then error("frame session: body must be a string", 2) end
	local b1, b2, b3, b4 = byte(header, 1, 4)
	if ftype ~= nil and ftype ~= b1 then error("frame session: type does not match the header", 2) end
	if b2 * 65536 + b3 * 256 + b4 ~= #body then error("frame session: body length does not match the header", 2) end
	if #body == 0 then return "" end
	local nonce = M.nonce(self.rc)
	self.rc = self.rc + 1
	if #body < M.TAG_LENGTH then return nil, "bad tag" end
	local plain = self.aead.aead_open(self.rk, nonce, body, header)
	if type(plain) ~= "string" then return nil, "bad tag" end
	return plain
end

function Session:open_frame(f)
	return self:open(f.type, f.header, f.payload)
end

function Session:counters()
	return self.rc, self.wc
end

return M
