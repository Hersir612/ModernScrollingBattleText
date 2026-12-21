--------------------------------------------------------------------------------
-- AceConfigRegistry-3.0 (Allods port)
--
-- Stores options tables by app name and validates their structure. Pure Lua —
-- ported with a compact validator covering the node types we render
-- (group/execute/input/toggle/range/select/multiselect/color/keybinding/header/
-- description). Fires "ConfigTableChange" via CallbackHandler so open dialogs can
-- refresh. AceConfigCmd / AceConfigDialog-Allods consume GetOptionsTable.
--------------------------------------------------------------------------------

local MAJOR, MINOR = "AceConfigRegistry-3.0", 1
local AceConfigRegistry = LibStub:NewLibrary(MAJOR, MINOR)
if not AceConfigRegistry then return end

local CallbackHandler = LibStub("CallbackHandler-1.0")

local type, pairs, tostring, error = type, pairs, tostring, error

AceConfigRegistry.tables = AceConfigRegistry.tables or {}
if not AceConfigRegistry.callbacks then
	AceConfigRegistry.callbacks = CallbackHandler:New(AceConfigRegistry)
end

------------------------------------------------------------------------- validation
local optionTypes = {
	group = true, execute = true, input = true, toggle = true, range = true,
	select = true, multiselect = true, color = true, keybinding = true,
	header = true, description = true,
}

-- required keys by node type (besides name/type which all share)
local function err(msg, errlvl)
	error("AceConfigRegistry: " .. msg, (errlvl or 0) + 2)
end

local validateKey  -- fwd

local function validateVal(v, kind)
	-- many fields accept value-or-function; accept both
	local t = type(v)
	return t == kind or t == "function"
end

local function validateGroup(options, path, errlvl)
	if type(options.args) ~= "table" then
		err(("%s: group is missing an 'args' table."):format(path), errlvl)
	end
	for k, v in pairs(options.args) do
		validateKey(k, v, path .. "." .. tostring(k), errlvl)
	end
end

function validateKey(k, opt, path, errlvl)
	if type(opt) ~= "table" then
		err(("%s: option must be a table."):format(path), errlvl)
	end
	local t = opt.type
	if type(t) ~= "string" or not optionTypes[t] then
		err(("%s: invalid or missing 'type' (%s)."):format(path, tostring(t)), errlvl)
	end
	if opt.name ~= nil and not validateVal(opt.name, "string") then
		err(("%s: 'name' must be a string or function."):format(path), errlvl)
	end
	if t == "group" then
		validateGroup(opt, path, errlvl)
	elseif t == "range" then
		if opt.min ~= nil and type(opt.min) ~= "number" then err(path .. ": 'min' must be a number.", errlvl) end
		if opt.max ~= nil and type(opt.max) ~= "number" then err(path .. ": 'max' must be a number.", errlvl) end
	elseif t == "select" or t == "multiselect" then
		if not validateVal(opt.values, "table") then
			err(("%s: '%s' requires a 'values' table or function."):format(path, t), errlvl)
		end
	end
end

function AceConfigRegistry:ValidateOptionsTable(options, name, errlvl)
	errlvl = errlvl or 0
	name = name or "Options table"
	if type(options) ~= "table" then
		err(name .. ": options must be a table.", errlvl)
	end
	if options.type ~= "group" then
		err(name .. ": root node 'type' must be 'group'.", errlvl)
	end
	validateGroup(options, name, errlvl)
	return true
end

------------------------------------------------------------------------- registration
function AceConfigRegistry:RegisterOptionsTable(appName, options, skipValidation)
	if type(options) == "table" then
		if not skipValidation then self:ValidateOptionsTable(options, appName, 1) end
		self.tables[appName] = function(_uiType, _uiName, _errlvl)
			return options
		end
	elseif type(options) == "function" then
		self.tables[appName] = function(uiType, uiName, errlvl)
			local tbl = options(uiType, uiName, appName)
			if not skipValidation then self:ValidateOptionsTable(tbl, appName, errlvl or 1) end
			return tbl
		end
	else
		error("RegisterOptionsTable(appName, options): 'options' must be a table or function.", 2)
	end
end

-- returns a getter: getter(uiType, uiName) -> options table
function AceConfigRegistry:GetOptionsTable(appName, _errlvl)
	return self.tables[appName]
end

function AceConfigRegistry:NotifyChange(appName)
	if not self.tables[appName] then return end
	self.callbacks:Fire("ConfigTableChange", appName)
end

return AceConfigRegistry
