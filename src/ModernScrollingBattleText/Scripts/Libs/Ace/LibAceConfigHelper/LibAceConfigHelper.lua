--------------------------------------------------------------------------------
-- LibAceConfigHelper (ACH) — Allods port
--
-- Ergonomic constructors that emit Ace options-table nodes (the format consumed
-- by AceConfigRegistry / AceConfigCmd / AceConfigDialog-Allods). Pure table
-- construction with no engine calls, so it ports near-verbatim from ElvUI's
-- LibAceConfigHelper. Each ACH:Toggle/Range/Select/... returns one option node;
-- the emitted `type` values map 1:1 onto AceConfigDialog-Allods' renderer.
--
-- Allods adaptations (see docs/PORTING_NOTES.md):
--   * `_G.LibStub` -> `LibStub` (Allods exposes LibStub as a Global; no `_G`).
--   * LSM is looked up silently + guarded, so a lean consumer that did not
--     vendor LibSharedMedia still loads ACH (SharedMedia* selects go empty).
--   * `FontValues` is trimmed to what the Allods text engine honours (shadow
--     only); WoW's OUTLINE/MONOCHROME flags and |c..|r colour escapes dropped.
--   * SharedMedia*/Font keep upstream's `dialogControl` hint; the Allods dialog
--     renderer has no LSM30_* widget and falls back to a plain dropdown.
--------------------------------------------------------------------------------

local MAJOR, MINOR = "LibAceConfigHelper", 1
local ACH = LibStub:NewLibrary(MAJOR, MINOR)
if not ACH then return end

local LSM = LibStub("LibSharedMedia-3.0", true)
local type, pairs = type, pairs

-- Allods text bodies expose only a `shadow` attribute (no outline / monochrome),
-- so the font-flag dropdown is trimmed to what actually renders on this engine.
ACH.FontValues = {
	NONE   = "None",
	SHADOW = "Shadow",
}

-- width > 5 is treated as an absolute pixel width (`customWidth`); otherwise it
-- is a relative keyword ("half"/"full"/"normal"/"double"). Mirrors upstream.
local function InsertWidth(opt, width)
	if type(width) == "number" and width > 5 then
		opt.customWidth = width
	else
		opt.width = width
	end
end

local function InsertConfirm(opt, confirm)
	local confirmType = type(confirm)
	opt.confirm = confirmType == "function" and confirm or true -- func|bool
	opt.confirmText = confirmType == "string" and confirm or nil
end

function ACH:Color(name, desc, order, alpha, width, get, set, disabled, hidden)
	local optionTable = { type = "color", name = name, desc = desc, order = order, hasAlpha = alpha, get = get, set = set, disabled = disabled, hidden = hidden }
	if width then InsertWidth(optionTable, width) end
	return optionTable
end

function ACH:Description(name, order, fontSize, image, imageCoords, imageWidth, imageHeight, width, hidden)
	local optionTable = { type = "description", name = name or "", order = order, fontSize = fontSize, image = image, imageCoords = imageCoords, imageWidth = imageWidth, imageHeight = imageHeight, hidden = hidden }
	if width then InsertWidth(optionTable, width) end
	return optionTable
end

function ACH:Execute(name, desc, order, func, image, confirm, width, get, set, disabled, hidden)
	local optionTable = { type = "execute", name = name, desc = desc, order = order, func = func, image = image, get = get, set = set, disabled = disabled, hidden = hidden }
	if width then InsertWidth(optionTable, width) end
	if confirm then InsertConfirm(optionTable, confirm) end
	return optionTable
end

function ACH:Group(name, desc, order, childGroups, get, set, disabled, hidden, func)
	return { type = "group", childGroups = childGroups, name = name, desc = desc, order = order, set = set, get = get, disabled = disabled, hidden = hidden, func = func, args = {} }
end

function ACH:Header(name, order, get, set, hidden)
	return { type = "header", name = name or "", order = order, get = get, set = set, hidden = hidden }
end

function ACH:Input(name, desc, order, multiline, width, get, set, disabled, hidden, validate)
	local optionTable = { type = "input", name = name, desc = desc, order = order, multiline = multiline, get = get, set = set, disabled = disabled, hidden = hidden, validate = validate }
	if width then InsertWidth(optionTable, width) end
	return optionTable
end

function ACH:Select(name, desc, order, values, confirm, width, get, set, disabled, hidden, sortByValue)
	local optionTable = { type = "select", name = name, desc = desc, order = order, values = values or {}, get = get, set = set, disabled = disabled, hidden = hidden, sortByValue = sortByValue }
	if width then InsertWidth(optionTable, width) end
	if confirm then InsertConfirm(optionTable, confirm) end
	return optionTable
end

function ACH:MultiSelect(name, desc, order, values, confirm, width, get, set, disabled, hidden, sortByValue)
	local optionTable = { type = "multiselect", name = name, desc = desc, order = order, values = values or {}, get = get, set = set, disabled = disabled, hidden = hidden, sortByValue = sortByValue }
	if width then InsertWidth(optionTable, width) end
	if confirm then InsertConfirm(optionTable, confirm) end
	return optionTable
end

function ACH:Toggle(name, desc, order, tristate, confirm, width, get, set, disabled, hidden)
	local optionTable = { type = "toggle", name = name, desc = desc, order = order, tristate = tristate, get = get, set = set, disabled = disabled, hidden = hidden }
	if width then InsertWidth(optionTable, width) end
	if confirm then InsertConfirm(optionTable, confirm) end
	return optionTable
end

-- `values` keys: min, max, softMin, softMax, step, bigStep, isPercent.
function ACH:Range(name, desc, order, values, width, get, set, disabled, hidden)
	local optionTable = { type = "range", name = name, desc = desc, order = order, get = get, set = set, disabled = disabled, hidden = hidden }
	if width then InsertWidth(optionTable, width) end
	if values and type(values) == "table" then
		for key, value in pairs(values) do
			optionTable[key] = value
		end
	end
	return optionTable
end

function ACH:Spacer(order, width, hidden)
	local optionTable = { name = " ", type = "description", order = order, hidden = hidden }
	if width then InsertWidth(optionTable, width) end
	return optionTable
end

-- LSM may be absent in a lean consumer -> empty values (a harmless empty select).
local function mediaValues(mediatype)
	if not LSM then return {} end
	return function() return LSM:HashTable(mediatype) end
end

local function SharedMediaSelect(controlType, name, desc, order, values, width, get, set, disabled, hidden)
	local optionTable = { type = "select", dialogControl = controlType, name = name, desc = desc, order = order, values = values, get = get, set = set, disabled = disabled, hidden = hidden }
	if width then InsertWidth(optionTable, width) end
	return optionTable
end

function ACH:SharedMediaFont(name, desc, order, width, get, set, disabled, hidden)
	return SharedMediaSelect("LSM30_Font", name, desc, order, mediaValues("font"), width, get, set, disabled, hidden)
end

function ACH:SharedMediaSound(name, desc, order, width, get, set, disabled, hidden)
	return SharedMediaSelect("LSM30_Sound", name, desc, order, mediaValues("sound"), width, get, set, disabled, hidden)
end

function ACH:SharedMediaStatusbar(name, desc, order, width, get, set, disabled, hidden)
	return SharedMediaSelect("LSM30_Statusbar", name, desc, order, mediaValues("statusbar"), width, get, set, disabled, hidden)
end

function ACH:SharedMediaBackground(name, desc, order, width, get, set, disabled, hidden)
	return SharedMediaSelect("LSM30_Background", name, desc, order, mediaValues("background"), width, get, set, disabled, hidden)
end

function ACH:SharedMediaBorder(name, desc, order, width, get, set, disabled, hidden)
	return SharedMediaSelect("LSM30_Border", name, desc, order, mediaValues("border"), width, get, set, disabled, hidden)
end

function ACH:FontFlags(name, desc, order, width, get, set, disabled, hidden)
	local optionTable = { type = "select", name = name, desc = desc, order = order, get = get, set = set, disabled = disabled, hidden = hidden, values = ACH.FontValues, sortByValue = true }
	if width then InsertWidth(optionTable, width) end
	return optionTable
end
