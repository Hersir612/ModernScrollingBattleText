--------------------------------------------------------------------------------
-- AceDBOptions-3.0 (Allods port)
--
-- Generates a ready-made "Profiles" options group for an AceDB-3.0 database:
-- choose / new / copy from / delete / reset. Pure Lua over AceDB + the options
-- format; drop it into your options tree (or open it on its own). Replaces the
-- hand-rolled profile UI in ModernUI's Profiles.lua.
--------------------------------------------------------------------------------

local MAJOR, MINOR = "AceDBOptions-3.0", 1
local AceDBOptions = LibStub:NewLibrary(MAJOR, MINOR)
if not AceDBOptions then return end

local pairs = pairs

AceDBOptions.optionTables = AceDBOptions.optionTables or {}

local function profileList(db, exclude)
	local list = db:GetProfiles()
	local out = {}
	for _, name in pairs(list) do
		if name ~= exclude then out[name] = name end
	end
	return out
end

-- English strings, used unless the consumer passes a `loc` override table to
-- GetOptionsTable (keeps this lib language-agnostic — the consumer owns its
-- locale system). `current` is a prefix; the profile name is appended.
local DEFAULT_L = {
	title          = "Profiles",
	desc           = "Profiles let you save independent sets of settings and switch between them.",
	current        = "Current Profile: ",
	choose         = "Existing Profiles",
	new            = "New",
	new_desc       = "Create and switch to a new empty profile.",
	copy           = "Copy From",
	delete         = "Delete a Profile",
	delete_confirm = "Delete the selected profile?",
	reset          = "Reset Profile",
	reset_confirm  = "Reset the current profile to defaults?",
}

function AceDBOptions:GetOptionsTable(db, loc)
	if self.optionTables[db] then return self.optionTables[db] end
	local function T(k) return (loc and loc[k]) or DEFAULT_L[k] end

	local tbl = {
		type = "group",
		name = T("title"),
		args = {
			descr = {
				order = 1, type = "description",
				name = T("desc"),
			},
			current = {
				order = 10, type = "description",
				name = function() return T("current") .. db:GetCurrentProfile() end,
			},
			choose = {
				order = 20, type = "select", name = T("choose"),
				get = function() return db:GetCurrentProfile() end,
				set = function(_, val) db:SetProfile(val) end,
				values = function() return profileList(db) end,
			},
			new = {
				order = 30, type = "input", name = T("new"),
				desc = T("new_desc"),
				get = function() return "" end,
				set = function(_, val) if val and val ~= "" then db:SetProfile(val) end end,
			},
			copy = {
				order = 40, type = "select", name = T("copy"),
				set = function(_, val) db:CopyProfile(val) end,
				values = function() return profileList(db, db:GetCurrentProfile()) end,
			},
			delete = {
				order = 50, type = "select", name = T("delete"),
				confirm = true,
				confirmText = T("delete_confirm"),
				set = function(_, val) db:DeleteProfile(val) end,
				values = function() return profileList(db, db:GetCurrentProfile()) end,
			},
			reset = {
				order = 60, type = "execute", name = T("reset"),
				confirm = true,
				confirmText = T("reset_confirm"),
				func = function() db:ResetProfile() end,
			},
		},
	}

	self.optionTables[db] = tbl
	return tbl
end

return AceDBOptions
