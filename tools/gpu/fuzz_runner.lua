-- Feed fuzz inputs to the driver's OPACK or TLV8 decoder (tools/gpu/fuzz.sh, docs/gpu-checks.md).
--
--   lua5.1 tools/gpu/fuzz_runner.lua <src root> <atv.opack|atv.tlv8> <inputs file> <worker> <workers>
--
-- The inputs file is gpu_toolkit.fuzzgen's: [4-byte big-endian length][bytes], repeated. This worker
-- (0-based) decodes the inputs whose index modulo <workers> is its number. Both decoders promise to
-- return nil and a reason for bad bytes, never to raise: a raise is a finding. Prints one line,
-- "<inputs> <decoded> <errors returned> <raised>", and for the first three raises "RAISED <hex input>
-- <message>" on stderr. Exit 0 whatever was found; fuzz.sh decides.

local root, module, file, worker, workers = arg[1], arg[2], arg[3], tonumber(arg[4]), tonumber(arg[5])
package.path = root .. "/?.lua;" .. package.path
local codec = require(module)

local f = assert(io.open(file, "rb"))
local data = f:read("*a")
f:close()

local function hex(s)
	return (s:gsub(".", function(c) return string.format("%02x", c:byte()) end))
end

local pos, index, n, decoded, errors, raised = 1, 0, 0, 0, 0, 0
while pos + 3 <= #data do
	local a, b, c, d = data:byte(pos, pos + 3)
	local len = ((a * 256 + b) * 256 + c) * 256 + d
	if index % workers == worker then
		local input = data:sub(pos + 4, pos + 3 + len)
		local ok, value, err = pcall(codec.decode, input)
		n = n + 1
		if not ok then
			raised = raised + 1
			if raised <= 3 then
				io.stderr:write("RAISED " .. hex(input) .. " " .. tostring(value) .. "\n")
			end
		elseif value == nil then
			errors = errors + 1
			if type(err) ~= "string" then
				raised = raised + 1
				io.stderr:write("RAISED " .. hex(input) .. " no reason with the nil\n")
			end
		else
			decoded = decoded + 1
		end
	end
	index = index + 1
	pos = pos + 4 + len
end
io.write(string.format("%d %d %d %d\n", n, decoded, errors, raised))
