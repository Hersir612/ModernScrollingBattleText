--------------------------------------------------------------------------------
-- AceSerializer-3.0 (Allods port)
--
-- Serialises Lua values (strings/numbers/booleans/nested tables) to a flat string
-- and back. Pure Lua, ported faithfully from upstream (no WoW dependency). Used for
-- profile export/import strings (there is no AceComm transport on Allods). The
-- control-code format and the n==30 escape collision handling are preserved exactly.
--------------------------------------------------------------------------------

local MAJOR, MINOR = "AceSerializer-3.0", 2
local AceSerializer = LibStub:NewLibrary(MAJOR, MINOR)
if not AceSerializer then return end

local strbyte, strchar, gsub, gmatch, format =
      string.byte, string.char, string.gsub, string.gmatch, string.format
local error, pcall = error, pcall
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
local function DeserializeStringHelper(escape)
	if escape < "~\122" then
		return strchar(strbyte(escape, 2, 2) - 64)
	elseif escape == "~\122" then
		return "\030"
	elseif escape == "~\123" then
		return "\127"
	elseif escape == "~\124" then
		return "\126"
	elseif escape == "~\125" then
		return "\94"
	end
	error("AceSerializer: invalid escape '" .. escape .. "'")
end

local function DeserializeValue(iter, single, ctl, data)
	if not single then
		ctl, data = iter()
	end
	if not ctl then
		error("AceSerializer: missing terminator ('^^').")
	end
	if ctl == "^^" then
		return
	end

	local res
	if ctl == "^S" then
		res = gsub(data, "~.", DeserializeStringHelper)
	elseif ctl == "^N" then
		res = tonumber(data)
		if not res then error("AceSerializer: invalid number '" .. tostring(data) .. "'.") end
	elseif ctl == "^F" then
		local ctl2, e = iter()
		if ctl2 ~= "^f" then error("AceSerializer: invalid float (expected '^f').") end
		local m = tonumber(data)
		e = tonumber(e)
		if not (m and e) then error("AceSerializer: invalid float mantissa/exponent.") end
		res = m * (2 ^ e)
	elseif ctl == "^B" then
		res = true
	elseif ctl == "^b" then
		res = false
	elseif ctl == "^Z" then
		res = nil
	elseif ctl == "^T" then
		res = {}
		while true do
			local c, d = iter()
			if c == "^t" then break end
			local k = DeserializeValue(iter, true, c, d)
			if k == nil then error("AceSerializer: table key is nil.") end
			c, d = iter()
			local v = DeserializeValue(iter, true, c, d)
			res[k] = v
		end
	else
		error("AceSerializer: invalid control code '" .. tostring(ctl) .. "'.")
	end

	if not single then
		return res, DeserializeValue(iter)
	else
		return res
	end
end

function AceSerializer:Deserialize(str)
	str = gsub(str, "[%c ]", "")  -- strip whitespace / control chars

	local iter = gmatch(str, "(^.)([^^]*)")
	local ctl = iter()
	if not ctl or ctl ~= "^1" then
		return false, "AceSerializer: supplied data is not AceSerializer-1 data."
	end

	-- pcall is the API contract, not error masking: Deserialize returns
	-- (false, err) for malformed input (upstream Ace3 semantics) and callers
	-- branch on the boolean.
	return pcall(DeserializeValue, iter)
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
