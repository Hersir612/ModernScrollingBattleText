--------------------------------------------------------------------------------
-- AceComm-3.0 (Allods stub) — addon-to-addon messaging API, NOT implemented
--
-- Upstream sends arbitrary-length messages over WoW's addon channel
-- (SendAddonMessage / CHAT_MSG_ADDON). Allods has NO native cross-client addon
-- transport to map this onto, so AceComm is intentionally NOT ported.
--
-- This stub exists only so addon code that embeds AceComm (BigWigs/DBM/Details
-- derivatives) loads and runs without erroring: every public method is present
-- and is a safe no-op. Nothing is ever sent, and no OnCommReceived callback ever
-- fires. Do not rely on comms working — write per-client logic instead.
--------------------------------------------------------------------------------

local MAJOR, MINOR = "AceComm-3.0", 1
local AceComm = LibStub:NewLibrary(MAJOR, MINOR)
if not AceComm then return end

AceComm.embeds = AceComm.embeds or {}

-- @param prefix max 16 chars; @param method ignored (no traffic ever arrives)
function AceComm:RegisterComm(prefix, method)
	if type(prefix) == "string" and #prefix > 16 then
		error("AceComm:RegisterComm(prefix,method): prefix length is limited to 16 characters")
	end
	-- no-op: there is no transport, so registration has nothing to receive
end

function AceComm:UnregisterComm(prefix) end
function AceComm:UnregisterAllComm() end

-- Validates args like upstream (so misuse still errors), then drops the message.
function AceComm:SendCommMessage(prefix, text, distribution, target, prio, callbackFn, callbackArg)
	prio = prio or "NORMAL"
	if not (type(prefix) == "string" and
			type(text) == "string" and
			type(distribution) == "string" and
			(target == nil or type(target) == "string" or type(target) == "number") and
			(prio == "BULK" or prio == "NORMAL" or prio == "ALERT")) then
		error('Usage: SendCommMessage(addon, "prefix", "text", "distribution"[, "target"[, "prio"[, callbackFn, callbackarg]]])', 2)
	end
	-- no transport: report the (non-)send as complete so callers relying on the
	-- per-chunk callback do not hang.
	if callbackFn then callbackFn(callbackArg, #text, #text, "SENT") end
end

----------------------------------------------------------------- embedding
local mixins = {
	"RegisterComm",
	"UnregisterComm",
	"UnregisterAllComm",
	"SendCommMessage",
}

function AceComm:Embed(target)
	for i = 1, #mixins do
		target[mixins[i]] = self[mixins[i]]
	end
	self.embeds[target] = true
	return target
end

function AceComm:OnEmbedDisable(target)
	target:UnregisterAllComm()
end

for target in pairs(AceComm.embeds) do AceComm:Embed(target) end

return AceComm
