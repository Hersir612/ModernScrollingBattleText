--------------------------------------------------------------------------------
-- AceConsole-3.0 (Allods port)
--
-- WoW exposes `SlashCmdList`/`SLASH_*`. Allods fires a single
-- `EVENT_UNKNOWN_SLASH_COMMAND` with `params.text` (a WString of the typed line,
-- with an optional leading slash). We register ONE shared handler that splits the
-- first token and dispatches to the matching RegisterChatCommand entry, passing
-- the remainder of the line (the handler then uses GetArgs to parse it).
-- Print routes to the "Дополнения" chat via SendSelfChatMessage.
--------------------------------------------------------------------------------

local MAJOR, MINOR = "AceConsole-3.0", 1
local AceConsole = LibStub:NewLibrary(MAJOR, MINOR)
if not AceConsole then return end

local AceCore = LibStub("AceCore-3.0")
local FromWS = AceCore.FromWS

local type, select, tostring = type, select, tostring
local tconcat = table.concat
local strfind, strsub, strmatch, strlower = string.find, string.sub, string.match, string.lower
local max = math.max

AceConsole.embeds = AceConsole.embeds or {}
AceConsole.commands = AceConsole.commands or {}  -- lowercased name -> { obj, func }

------------------------------------------------------------------------ printing
function AceConsole.Print(self, ...)
	-- `self` is the embedder (or the lib) and is never part of the output.
	local n = select("#", ...)
	local parts = {}
	for i = 1, n do parts[i] = tostring((select(i, ...))) end
	AceCore.Print("echo", tconcat(parts, " "))
end

function AceConsole.Printf(self, fmt, ...)
	AceCore.Print("echo", string.format(tostring(fmt), ...))
end

--------------------------------------------------------------------------- GetArgs
-- Faithful port of upstream AceConsole:GetArgs — quote-aware, returns each arg
-- plus the next start position (recursively). |H/|T escapes kept for parity even
-- though Allods slash text has none.
function AceConsole.GetArgs(self, str, numargs, startpos)
	numargs = numargs or 1
	startpos = max(startpos or 1, 1)

	local pos = startpos
	pos = strfind(str, "[^ ]", pos)
	if not pos then
		return nil, 1e9
	end

	if numargs < 1 then
		return pos
	end

	local delim_or_pipe
	local ch = strsub(str, pos, pos)
	if ch == '"' then
		pos = pos + 1
		delim_or_pipe = '([|"])'
	elseif ch == "'" then
		pos = pos + 1
		delim_or_pipe = "([|'])"
	else
		delim_or_pipe = "([| ])"
	end

	startpos = pos

	while true do
		local _, c
		pos, _, c = strfind(str, delim_or_pipe, pos)

		if not pos then break end

		if c == "|" then
			if strsub(str, pos, pos + 1) == "|H" then
				pos = strfind(str, "|h", pos + 2)
				if not pos then break end
				pos = strfind(str, "|h", pos + 2)
				if not pos then break end
			elseif strsub(str, pos, pos + 1) == "|T" then
				pos = strfind(str, "|t", pos + 2)
				if not pos then break end
			end
			pos = pos + 2
		else
			return strsub(str, startpos, pos - 1), AceConsole.GetArgs(self, str, numargs - 1, pos + 1)
		end
	end

	return strsub(str, startpos), 1e9
end

------------------------------------------------------------------- slash dispatch
local function onUnknownSlash(params)
	if not params or not params.text then return end
	local text = FromWS(params.text)
	if type(text) ~= "string" then return end
	local cmd, rest = strmatch(text, "^/?(%S+)%s*(.*)$")
	if not cmd then return end
	local entry = AceConsole.commands[strlower(cmd)]
	if not entry then return end
	local func, obj = entry.func, entry.obj
	rest = rest or ""
	if type(func) == "string" then
		local m = obj and obj[func]
		if type(m) == "function" then m(obj, rest) end
	elseif type(func) == "function" then
		func(rest)
	end
end

local function ensureSlashDriver()
	if AceConsole._slashDriver then return end
	AceConsole._slashDriver = true
	common.RegisterEventHandler(onUnknownSlash, "EVENT_UNKNOWN_SLASH_COMMAND")
end

function AceConsole.RegisterChatCommand(self, command, func)
	if type(command) ~= "string" then
		AceCore.errorf("RegisterChatCommand: 'command' must be a string.")
	end
	func = func or command
	AceConsole.commands[strlower(command)] = { obj = self, func = func }
	ensureSlashDriver()
	return true
end

function AceConsole.UnregisterChatCommand(self, command)
	if type(command) == "string" then
		AceConsole.commands[strlower(command)] = nil
	end
end

------------------------------------------------------------------------- embedding
local mixins = { "Print", "Printf", "GetArgs", "RegisterChatCommand", "UnregisterChatCommand" }
function AceConsole:Embed(target)
	for i = 1, #mixins do target[mixins[i]] = self[mixins[i]] end
	self.embeds[target] = true
	return target
end

for target in pairs(AceConsole.embeds) do AceConsole:Embed(target) end

return AceConsole
