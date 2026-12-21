--------------------------------------------------------------------------------
-- AceSerializer-3.0 (Allods port)
--
-- Serialises Lua values (strings/numbers/booleans/nested tables) to a flat string
-- and back. Pure Lua, ported faithfully from upstream (no WoW dependency). Used for
-- profile export/import strings (there is no AceComm transport on Allods). The
-- control-code format and the n==30 escape collision handling are preserved exactly.
--------------------------------------------------------------------------------

local MAJOR, MINOR = "AceSerializer-3.0", 3
local AceSerializer = LibStub:NewLibrary(MAJOR, MINOR)
if not AceSerializer then return end

local strbyte, strchar, gsub, gmatch, format =
      string.byte, string.char, string.gsub, string.gmatch, string.format
local error, unpack = error, unpack
local type, tostring, tonumber = type, tostring, tonumber
local pairs, select, frexp = pairs, select, math.frexp
local tconcat = table.concat

----------------------------------------------------------------- serialize
local function SerializeStringHelper(ch)
	local n = strbyte(ch)
	if n == 30 then            -- 30+64 == 94 ('^') would collide; special-case
		return "\126\122"
	elseif n <= 32 then        -- control chars + space
		return "\126" .. strchar(n + 64)
	elseif n == 94 then        -- ^
		return "\126\125"
	elseif n == 126 then       -- ~
		return "\126\124"
	elseif n == 127 then       -- DEL
		return "\126\123"
	else
		error("AceSerializer: cannot escape char " .. n)
	end
end

local function SerializeValue(v, res, nres)
	local t = type(v)
	if t == "string" then
		res[nres + 1] = "^S"
		res[nres + 2] = gsub(v, "[%c \94\126\127]", SerializeStringHelper)
		nres = nres + 2
	elseif t == "number" then
		local str = tostring(v)
		if tonumber(str) == v then
			res[nres + 1] = "^N"
			res[nres + 2] = str
			nres = nres + 2
		else
			local m, e = frexp(v)
			res[nres + 1] = "^F"
			res[nres + 2] = format("%.0f", m * 2 ^ 53)
			res[nres + 3] = "^f"
			res[nres + 4] = tostring(e - 53)
			nres = nres + 4
		end
	elseif t == "table" then
		nres = nres + 1
		res[nres] = "^T"
		for k, val in pairs(v) do
			nres = SerializeValue(k, res, nres)
			nres = SerializeValue(val, res, nres)
		end
		nres = nres + 1
		res[nres] = "^t"
	elseif t == "boolean" then
		nres = nres + 1
		res[nres] = v and "^B" or "^b"
	elseif t == "nil" then
		nres = nres + 1
		res[nres] = "^Z"
	else
		error("AceSerializer: cannot serialize a value of type '" .. t .. "'")
	end
	return nres
end

function AceSerializer:Serialize(...)
	local serializeTbl = { "^1" }
	local nres = 1
	for i = 1, select("#", ...) do
		local v = select(i, ...)
		nres = SerializeValue(v, serializeTbl, nres)
	end
	serializeTbl[nres + 1] = "^^"
	return tconcat(serializeTbl, "", 1, nres + 1)
end

----------------------------------------------------------------- deserialize
-- Decode failures travel separately from the result: nil and false are valid values.
local function unescape(escape)
	local n = strbyte(escape, 2)
	if n == 122 then return "\030" end
	if n == 123 then return "\127" end
	if n == 124 then return "~" end
	if n == 125 then return "^" end
	return strchar(n - 64)
end

local function readValue(iter, ctl, data, depth)
	if not ctl then return nil, "missing terminator ('^^')." end
	if ctl == "^S" then
		if data:find("~[^@-}]") or data:find("~$") then return nil, "invalid escape." end
		return (gsub(data, "~.", unescape))
	elseif ctl == "^N" then
		local value = tonumber(data)
		if not value then return nil, "invalid number." end
		return value
	elseif ctl == "^F" then
		local marker, exponent = iter()
		if marker ~= "^f" then return nil, "invalid float (expected '^f')." end
		local m, e = tonumber(data), tonumber(exponent)
		if not (m and e) then return nil, "invalid float mantissa/exponent." end
		return m * (2 ^ e)
	elseif ctl == "^B" then
		return true
	elseif ctl == "^b" then
		return false
	elseif ctl == "^Z" then
		return nil
	elseif ctl == "^T" then
		if depth >= 128 then return nil, "table nesting limit exceeded." end
		local result = {}
		while true do
			local c, d = iter()
			if c == "^t" then return result end
			local key, err = readValue(iter, c, d, depth + 1)
			if err then return nil, err end
			if key == nil or key ~= key then return nil, "invalid table key." end
			c, d = iter()
			local value, why = readValue(iter, c, d, depth + 1)
			if why then return nil, why end
			result[key] = value
		end
	end
	return nil, "invalid control code '" .. ctl .. "'."
end

function AceSerializer:Deserialize(str)
	if type(str) ~= "string" then return false, "AceSerializer: expected a string." end
	str = gsub(str, "[%c ]", "")
	local iter = gmatch(str, "(^.)([^^]*)")
	if str:sub(1, 3) ~= "^1^" or iter() ~= "^1" then
		return false, "AceSerializer: supplied data is not AceSerializer-1 data."
	end
	local values, n = {}, 0
	while true do
		local ctl, data = iter()
		if ctl == "^^" then
			if data ~= "" or iter() then return false, "AceSerializer: trailing data." end
			return true, unpack(values, 1, n)
		end
		local value, err = readValue(iter, ctl, data, 0)
		if err then return false, "AceSerializer: " .. err end
		-- Bound the number of return slots before calling unpack on imported data.
		if n >= 4096 then return false, "AceSerializer: too many values." end
		n = n + 1
		values[n] = value
	end
end

----------------------------------------------------------------- embedding
local mixins = { "Serialize", "Deserialize" }
AceSerializer.embeds = AceSerializer.embeds or {}
function AceSerializer:Embed(target)
	for i = 1, #mixins do target[mixins[i]] = self[mixins[i]] end
	self.embeds[target] = true
	return target
end

return AceSerializer
