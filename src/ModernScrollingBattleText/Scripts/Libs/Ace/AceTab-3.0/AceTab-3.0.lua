--------------------------------------------------------------------------------
-- AceTab-3.0 (Allods stub) — chat tab-completion API, NOT implemented
--
-- Upstream hooks WoW's chat edit boxes so pressing Tab cycles through registered
-- completions (player names, slash-command args, etc.). It depends on hooking the
-- chat frame's OnTabPressed / edit-box internals.
--
-- Allods' stock ChatInput cannot be safely hooked (SetCursorPos on it crashes the
-- client — see [[project_whisper_crash_status]]), and there is no per-keystroke Tab
-- hook on a custom field that mirrors WoW's behaviour. So AceTab is intentionally
-- NOT ported.
--
-- This stub keeps the full public API so addon code that embeds AceTab loads and
-- runs without erroring: RegisterTabCompletion records the name (so
-- IsTabCompletionRegistered stays truthful), but Tab completion never fires.
--------------------------------------------------------------------------------

local MAJOR, MINOR = "AceTab-3.0", 1
local AceTab = LibStub:NewLibrary(MAJOR, MINOR)
if not AceTab then return end

AceTab.embeds = AceTab.embeds or {}
AceTab.registry = AceTab.registry or {}   -- name -> true (registered completions)

-- @param name unique completion-set name
-- (remaining upstream args: descRegexPairs, wordlist, usagefunc, listenframes,
--  postfunc, pmIncIncFunc — accepted and ignored; nothing is hooked)
function AceTab:RegisterTabCompletion(name, ...)
	if type(name) ~= "string" then
		error("Usage: RegisterTabCompletion(name, ...): 'name' - string expected.", 2)
	end
	AceTab.registry[name] = true
	-- no-op: no chat edit box is hooked, so Tab will never trigger completion
end

function AceTab:UnregisterTabCompletion(name)
	AceTab.registry[name] = nil
end

function AceTab:IsTabCompletionRegistered(name)
	return AceTab.registry[name] ~= nil
end

----------------------------------------------------------------- embedding
local mixins = {
	"RegisterTabCompletion",
	"UnregisterTabCompletion",
	"IsTabCompletionRegistered",
}

function AceTab:Embed(target)
	for i = 1, #mixins do
		target[mixins[i]] = self[mixins[i]]
	end
	self.embeds[target] = true
	return target
end

for target in pairs(AceTab.embeds) do AceTab:Embed(target) end

return AceTab
