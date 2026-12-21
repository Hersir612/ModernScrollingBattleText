--------------------------------------------------------------------------------
-- AceCore-3.0 (Allods port — NOT an upstream Ace library)
--
-- The vendored "utility floor" that lets every other LibAce-Allods library be
-- self-sufficient without depending on a consumer's own Utils.lua (design D1).
-- Wraps the Allods engine boundary: WString conversion, the millisecond
-- clock, table helpers, chat printing, formatted errors. No pcall wrappers:
-- errors surface (project policy) — gate on existence, never swallow.
--------------------------------------------------------------------------------

local MAJOR, MINOR = "AceCore-3.0", 1
local AceCore = LibStub:NewLibrary(MAJOR, MINOR)
if not AceCore then return end

local type, select, error = type, select, error
local sformat, tostring = string.format, tostring
local setmetatable, next = setmetatable, next

-- formatted error (raises at the caller's level)
function AceCore.errorf(fmt, ...)
	error(sformat(tostring(fmt), ...), 2)
end

----------------------------------------------------------------- WString boundary
function AceCore.IsWS(v)
	return apitype ~= nil and apitype(v) == "WString"
end

function AceCore.ToWS(s)
	if AceCore.IsWS(s) then return s end
	return userMods.ToWString(tostring(s == nil and "" or s))
end

function AceCore.FromWS(ws)
	if ws == nil then return nil end
	if AceCore.IsWS(ws) then return userMods.FromWString(ws) end
	return tostring(ws)
end

----------------------------------------------------------------------------- clock
-- absolute millisecond clock (Allods `common.GetAbsTimeMs`)
function AceCore.now()
	return common.GetAbsTimeMs()
end

-- seconds (Ace public timer contract is in seconds)
function AceCore.GetTime()
	return AceCore.now() / 1000
end

------------------------------------------------------------------------------ chat
-- level: Allods chat channel tag, e.g. "system" / "notice" / "echo"
function AceCore.Print(level, msg)
	userMods.SendSelfChatMessage(AceCore.ToWS(msg), level or "system")
end

---------------------------------------------------------------------- table helpers
function AceCore.twipe(t)
	if type(t) == "table" then
		for k in next, t do t[k] = nil end
	end
	return t
end

function AceCore.tcopy(t)            -- shallow
	local r = {}
	if type(t) == "table" then
		for k, v in next, t do r[k] = v end
	end
	return r
end

function AceCore.deepcopy(t)
	if type(t) ~= "table" then return t end
	local r = {}
	for k, v in next, t do
		r[k] = (type(v) == "table") and AceCore.deepcopy(v) or v
	end
	return r
end

function AceCore.tcount(t)
	local n = 0
	if type(t) == "table" then
		for _ in next, t do n = n + 1 end
	end
	return n
end

-- first non-nil argument (Ace `pickfirstset`)
function AceCore.pickfirstset(...)
	for i = 1, select("#", ...) do
		local v = select(i, ...)
		if v ~= nil then return v end
	end
	return nil
end

-- weak-keyed table recycle pool (used by hot-path libs)
local pool = setmetatable({}, { __mode = "k" })
function AceCore.new()
	local t = next(pool)
	if t then pool[t] = nil; return t end
	return {}
end
function AceCore.del(t)
	if type(t) == "table" then AceCore.twipe(t); pool[t] = true end
end

return AceCore
