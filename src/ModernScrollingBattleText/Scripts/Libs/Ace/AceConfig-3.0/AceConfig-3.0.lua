--------------------------------------------------------------------------------
-- AceConfig-3.0 (Allods port) — facade
--
-- Thin wrapper combining AceConfigRegistry (storage/validation), AceConfigCmd
-- (slash driver) and, when present, AceConfigDialog-Allods (XDB renderer).
--------------------------------------------------------------------------------

local MAJOR, MINOR = "AceConfig-3.0", 1
local AceConfig = LibStub:NewLibrary(MAJOR, MINOR)
if not AceConfig then return end

local AceConfigRegistry = LibStub("AceConfigRegistry-3.0")
local AceConfigCmd = LibStub("AceConfigCmd-3.0")

local type, ipairs = type, ipairs

-- RegisterOptionsTable(appName, options[, slashcmd])
-- slashcmd: string or array of strings; registers chat commands that drive the table.
function AceConfig:RegisterOptionsTable(appName, options, slashcmd)
	AceConfigRegistry:RegisterOptionsTable(appName, options)
	if slashcmd then
		if type(slashcmd) == "table" then
			for _, cmd in ipairs(slashcmd) do
				AceConfigCmd:CreateChatCommand(cmd, appName)
			end
		else
			AceConfigCmd:CreateChatCommand(slashcmd, appName)
		end
	end
end

function AceConfig:Open(appName, ...)
	local dialog = LibStub("AceConfigDialog-Allods", true)
	if dialog then return dialog:Open(appName, ...) end
end

function AceConfig:Close(appName)
	local dialog = LibStub("AceConfigDialog-Allods", true)
	if dialog then return dialog:Close(appName) end
end

return AceConfig
