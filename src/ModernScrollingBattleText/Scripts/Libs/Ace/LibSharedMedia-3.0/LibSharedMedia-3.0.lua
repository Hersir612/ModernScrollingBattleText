--------------------------------------------------------------------------------
-- LibSharedMedia-3.0 (Allods port)
--
-- The shared media registry that ElvUI and BigWigs both assume: addons register
-- named fonts / sounds / borders / backgrounds / statusbars, and any other addon
-- can Fetch them by name. Pure Lua — ported faithfully; only the bundled default
-- media is Allods-native (engine font family names instead of WoW .ttf paths).
-- AceConfigDialog-Allods can drive selection via the standard `values = LSM:List(...)`
-- idiom. Values are whatever the Allods engine consumes (font family strings, XDB
-- texture refs, sound-group names) — the registry is value-agnostic.
--------------------------------------------------------------------------------

local MAJOR, MINOR = "LibSharedMedia-3.0", 1
local lib = LibStub:NewLibrary(MAJOR, MINOR)
if not lib then return end

local CallbackHandler = LibStub("CallbackHandler-1.0")
if not lib.callbacks then
	lib.callbacks = CallbackHandler:New(lib)
end

local type, tsort, tlower = type, table.sort, string.lower

lib.MediaType = lib.MediaType or {
	BACKGROUND = "background",
	BORDER     = "border",
	FONT       = "font",
	STATUSBAR  = "statusbar",
	SOUND      = "sound",
}

lib.DefaultMedia  = lib.DefaultMedia  or {}   -- mediatype -> default key
lib.MediaTable    = lib.MediaTable    or {}   -- mediatype -> { key -> value }
lib.MediaList     = lib.MediaList     or {}   -- mediatype -> sorted { key, ... }
lib.OverrideMedia = lib.OverrideMedia or {}   -- mediatype -> forced key (or false)

----------------------------------------------------------------------- registration
function lib:Register(mediatype, key, data)
	if type(mediatype) ~= "string" or type(key) ~= "string" then return false end
	mediatype = tlower(mediatype)

	local mtt = self.MediaTable[mediatype]
	if not mtt then mtt = {}; self.MediaTable[mediatype] = mtt end
	if mtt[key] ~= nil then
		return false  -- already registered (upstream behaviour)
	end
	mtt[key] = data

	local list = self.MediaList[mediatype]
	if not list then list = {}; self.MediaList[mediatype] = list end
	list[#list + 1] = key
	tsort(list)

	self.callbacks:Fire("LibSharedMedia_Registered", mediatype, key)
	return true
end

----------------------------------------------------------------------- queries
function lib:Fetch(mediatype, key, noDefault)
	mediatype = tlower(mediatype)
	local mtt = self.MediaTable[mediatype]
	if not mtt then return nil end
	local override = self.OverrideMedia[mediatype]
	local result = (override and mtt[override]) or mtt[key]
	if result == nil and not noDefault then
		local def = self.DefaultMedia[mediatype]
		result = def and mtt[def] or nil
	end
	return result
end

function lib:IsValid(mediatype, key)
	mediatype = tlower(mediatype)
	local mtt = self.MediaTable[mediatype]
	if not mtt then return false end
	if key == nil then return true end
	return mtt[key] ~= nil
end

function lib:HashTable(mediatype)
	return self.MediaTable[tlower(mediatype)]
end

function lib:List(mediatype)
	mediatype = tlower(mediatype)
	local list = self.MediaList[mediatype]
	if not list then list = {}; self.MediaList[mediatype] = list end
	return list
end

function lib:GetDefault(mediatype)
	return self.DefaultMedia[tlower(mediatype)]
end

function lib:SetDefault(mediatype, key)
	mediatype = tlower(mediatype)
	local mtt = self.MediaTable[mediatype]
	if mtt and mtt[key] ~= nil and not self.DefaultMedia[mediatype] then
		self.DefaultMedia[mediatype] = key
		return true
	end
	return false
end

function lib:GetGlobal(mediatype)
	return self.OverrideMedia[tlower(mediatype)]
end

function lib:SetGlobal(mediatype, key)
	mediatype = tlower(mediatype)
	local mtt = self.MediaTable[mediatype]
	self.OverrideMedia[mediatype] = (key and mtt and mtt[key] ~= nil) and key or false
	self.callbacks:Fire("LibSharedMedia_SetGlobal", mediatype, self.OverrideMedia[mediatype])
end

----------------------------------------------------------------------- Allods defaults
if not lib._bootstrapped then
	lib._bootstrapped = true
	-- Fonts: engine family names (consumers apply via widget:SetFormat fontname=...)
	lib:Register("font", "Allods Fantasy", "AllodsFantasy")
	lib:Register("font", "Allods Arial", "AllodsArial")
	lib:Register("font", "Allods Times", "AllodsTimes")
	lib:Register("font", "Allods Bold", "AllodsBold")
	lib.DefaultMedia.font = "Allods Fantasy"
	-- Placeholders for the other types; consumers register real XDB refs / sound groups
	lib:Register("statusbar", "None", "")
	lib.DefaultMedia.statusbar = "None"
	lib:Register("background", "None", "")
	lib.DefaultMedia.background = "None"
	lib:Register("border", "None", "")
	lib.DefaultMedia.border = "None"
	lib:Register("sound", "None", "")
	lib.DefaultMedia.sound = "None"
end

return lib
