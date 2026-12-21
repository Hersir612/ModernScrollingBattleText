--------------------------------------------------------------------------------
-- AceDB-3.0 (Allods port)
--
-- SavedVariables manager: profiles, smart `*`/`**` defaults, module namespaces.
-- One config section per root DB. Save writes immediately. MarkDirty and
-- profile operations coalesce writes on EVENT_SECOND_TIMER or addon state change.
--
-- Scope identity (char/realm/class/...) comes from avatar info, only valid after
-- EVENT_AVATAR_CREATED — create the DB in OnEnable, not OnInitialize. Identity
-- API beyond avatar name is best-effort (open question D2).
--------------------------------------------------------------------------------

local MAJOR, MINOR = "AceDB-3.0", 2
local AceDB = LibStub:NewLibrary(MAJOR, MINOR)
if not AceDB then return end

local CallbackHandler = LibStub("CallbackHandler-1.0")
local AceCore = LibStub("AceCore-3.0")

local type, pairs, next, rawget, rawset, setmetatable, error =
      type, pairs, next, rawget, rawset, setmetatable, error
local tostring = tostring

AceDB.db_registry = AceDB.db_registry or {}
AceDB.frame_hooked = AceDB.frame_hooked or false

----------------------------------------------------------------- defaults engine
-- Explicit defaults take precedence over ** at any depth. Use the same
-- effective defaults for filling and stripping, independent of pairs order.
local function overlay(base, explicit)
	local result = AceCore.tcopy(base)
	for key, value in pairs(explicit) do
		if type(value) == "table" and type(base[key]) == "table" then
			value = overlay(base[key], value)
		end
		result[key] = value
	end
	return result
end

local function defaultFor(src, key)
	local explicit = src[key]
	local all = src["**"]
	if explicit == nil then
		if src["*"] ~= nil then return src["*"] end
		return all
	end
	if type(explicit) == "table" and type(all) == "table" then
		return overlay(all, explicit)
	end
	return explicit
end

local function copyDefaults(dest, src)
	-- Fill named fields first, then include existing (saved) wildcard children.
	for key, value in pairs(src) do
		if key ~= "*" and key ~= "**" and rawget(dest, key) == nil then
			rawset(dest, key, type(value) == "table" and {} or value)
		end
	end
	for key, value in pairs(dest) do
		if type(value) == "table" and key ~= "*" and key ~= "**" then
			local defaults = defaultFor(src, key)
			if type(defaults) == "table" then copyDefaults(value, defaults) end
		end
	end
	local wildcard = src["*"]
	if wildcard == nil then wildcard = src["**"] end
	if wildcard ~= nil then
		setmetatable(dest, { __index = function(t, key)
			if key == nil then return end
			if type(wildcard) ~= "table" then return wildcard end
			local child = {}
			copyDefaults(child, wildcard)
			rawset(t, key, child)
			return child
		end })
	end
end

local function removeDefaults(db, defaults)
	setmetatable(db, nil)
	for key, value in pairs(db) do
		if key ~= "*" and key ~= "**" then
			local default = defaultFor(defaults, key)
			if type(value) == "table" and type(default) == "table" then
				if removeDefaults(value, default) then db[key] = nil end
			elseif value == default then
				db[key] = nil
			end
		end
	end
	return next(db) == nil
end

----------------------------------------------------------------- scope identity
local SECTIONS = {  -- keyed sections (value = true); global handled separately
	char = true, realm = true, class = true, race = true,
	faction = true, factionrealm = true, locale = true,
}

local function identity()
	-- best-effort; falls back to safe constants when API is unavailable (D2).
	-- IsExist (non-throwing) gates GetId: pre-avatar GetId throws AND C-logs
	-- "GMUIHelper::IMainPlayer not found" (consumers legitimately call New
	-- before OnEnable) — so gate explicitly, never pcall.
	local charKey = "Default"
	local id = avatar.IsExist() and avatar.GetId() or nil
	if id then
		local nm = AceCore.FromWS(object.GetName(id))
		if type(nm) == "string" and nm ~= "" then charKey = nm end
	end
	local localeKey = common.GetLocalization() or "eng"
	-- realm/class/race/faction: not reliably exposed yet -> shared fallbacks (D2)
	return {
		char = charKey,
		realm = "Realm",
		class = "Class",
		race = "Race",
		faction = "Faction",
		factionrealm = "Faction - Realm",
		locale = localeKey,
	}
end

------------------------------------------------------------------- section metatable
local function getSection(db, section)
	local keys = rawget(db, "keys")
	local sv = rawget(db, "sv")
	local defaults = rawget(db, "defaults")
	local rv

	if section == "profile" then
		local profiles = rawget(sv, "profiles")
		if not profiles then profiles = {}; rawset(sv, "profiles", profiles) end
		local pn = keys.profile
		rv = profiles[pn]
		if not rv then rv = {}; profiles[pn] = rv end
		if defaults and defaults.profile then copyDefaults(rv, defaults.profile) end
	elseif section == "profiles" then
		rv = rawget(sv, "profiles")
		if not rv then rv = {}; rawset(sv, "profiles", rv) end
	elseif section == "global" then
		rv = rawget(sv, "global")
		if not rv then rv = {}; rawset(sv, "global", rv) end
		if defaults and defaults.global then copyDefaults(rv, defaults.global) end
	elseif SECTIONS[section] then
		local svsec = rawget(sv, section)
		if not svsec then svsec = {}; rawset(sv, section, svsec) end
		local key = keys[section]
		rv = svsec[key]
		if not rv then rv = {}; svsec[key] = rv end
		if defaults and defaults[section] then copyDefaults(rv, defaults[section]) end
	else
		return nil
	end

	rawset(db, section, rv)
	return rv
end

local dbmt = { __index = function(t, section) return getSection(t, section) end }

------------------------------------------------------------------- DBObject methods
local DBObjectLib = {}

function DBObjectLib:RegisterDefaults(defaults)
	if defaults and type(defaults) ~= "table" then
		error("Usage: RegisterDefaults(defaults): 'defaults' must be a table.", 2)
	end

	-- strip old defaults from already-materialised sections
	if self.defaults then
		for section in pairs(SECTIONS) do
			if self.defaults[section] and rawget(self, section) then
				removeDefaults(self[section], self.defaults[section])
			end
		end
		if self.defaults.profile and rawget(self, "profile") then
			removeDefaults(self.profile, self.defaults.profile)
		end
		if self.defaults.global and rawget(self, "global") then
			removeDefaults(self.global, self.defaults.global)
		end
	end

	self.defaults = defaults

	-- apply new defaults to already-materialised sections
	if defaults then
		for section in pairs(SECTIONS) do
			if defaults[section] and rawget(self, section) then
				copyDefaults(self[section], defaults[section])
			end
		end
		if defaults.profile and rawget(self, "profile") then
			copyDefaults(self.profile, defaults.profile)
		end
		if defaults.global and rawget(self, "global") then
			copyDefaults(self.global, defaults.global)
		end
	end
end

function DBObjectLib:GetCurrentProfile()
	return self.keys.profile
end

function DBObjectLib:GetProfiles(tbl)
	tbl = tbl or {}
	local i = 0
	for name in pairs(self.profiles) do
		i = i + 1
		tbl[i] = name
	end
	for j = #tbl, i + 1, -1 do tbl[j] = nil end
	return tbl, i
end

local function cascadeProfile(self, name)
	-- materialise-or-invalidate the profile section and cascade to namespaces
	local defaults = self.defaults and self.defaults.profile
	local old = rawget(self, "profile")
	if old and defaults then removeDefaults(old, defaults) end
	rawset(self, "profile", nil)
	self.keys.profile = name
	if self.children then
		for _, ns in pairs(self.children) do
			cascadeProfile(ns, name)
		end
	end
end

function DBObjectLib:SetProfile(name)
	if type(name) ~= "string" then
		error("Usage: SetProfile(name): 'name' must be a string.", 2)
	end
	if name == self.keys.profile then return end

	if self.callbacks then self.callbacks:Fire("OnProfileShutdown", self) end

	cascadeProfile(self, name)

	if not self.parent then
		local sv = rawget(self, "sv")
		sv.profileKeys = sv.profileKeys or {}
		sv.profileKeys[self.keys.char] = name
	end

	if self.callbacks then self.callbacks:Fire("OnProfileChanged", self, name) end
	AceDB._scheduleFlush(self)
end

function DBObjectLib:CopyProfile(name, silent)
	if type(name) ~= "string" then
		error("Usage: CopyProfile(name): 'name' must be a string.", 2)
	end
	if name == self.keys.profile then
		if not silent then error("CopyProfile: cannot copy a profile into itself.", 2) end
		return
	end
	local profiles = self.profiles
	if not profiles[name] then
		if not silent then error("CopyProfile: source profile does not exist.", 2) end
		return
	end

	local dest = self.profile
	AceCore.twipe(dest)
	for k, v in pairs(profiles[name]) do
		dest[k] = (type(v) == "table") and AceCore.deepcopy(v) or v
	end

	local defaults = self.defaults and self.defaults.profile
	if defaults then copyDefaults(dest, defaults) end
	if self.callbacks then self.callbacks:Fire("OnProfileCopied", self, name) end
	AceDB._scheduleFlush(self)
end

function DBObjectLib:DeleteProfile(name, silent)
	if type(name) ~= "string" then
		error("Usage: DeleteProfile(name): 'name' must be a string.", 2)
	end
	if self.keys.profile == name then
		if not silent then error("DeleteProfile: cannot delete the active profile.", 2) end
		return
	end
	if not self.profiles[name] then
		if not silent then error("DeleteProfile: profile does not exist.", 2) end
		return
	end
	self.profiles[name] = nil
	-- repoint any char keys that referenced it
	local sv = rawget(self, "sv")
	if sv.profileKeys then
		for k, v in pairs(sv.profileKeys) do
			if v == name then sv.profileKeys[k] = nil end
		end
	end
	if self.callbacks then self.callbacks:Fire("OnProfileDeleted", self, name) end
	AceDB._scheduleFlush(self)
end

function DBObjectLib:ResetProfile(noChildren, noCallbacks)
	local profile = self.profile
	AceCore.twipe(profile)
	local defaults = self.defaults and self.defaults.profile
	if defaults then copyDefaults(profile, defaults) end

	if self.children and not noChildren then
		for _, ns in pairs(self.children) do
			ns:ResetProfile(nil, noCallbacks)
		end
	end
	if self.callbacks and not noCallbacks then
		self.callbacks:Fire("OnProfileReset", self)
	end
	AceDB._scheduleFlush(self)
end

function DBObjectLib:ResetDB(defaultProfile)
	local sv = rawget(self, "sv")
	for k in pairs(sv) do sv[k] = nil end
	if defaultProfile == true then defaultProfile = "Default" end
	-- re-init in place
	local newdb = AceDB._initdb(sv, self.defaults, defaultProfile or self.keys.profile, self, rawget(self, "parent"))
	if self.callbacks then self.callbacks:Fire("OnDatabaseReset", self) end
	if self.callbacks then self.callbacks:Fire("OnProfileChanged", self, self.keys.profile) end
	AceDB._scheduleFlush(self)
	return newdb
end

------------------------------------------------------------------- namespaces
function DBObjectLib:RegisterNamespace(name, defaults)
	if type(name) ~= "string" then
		error("Usage: RegisterNamespace(name, defaults): 'name' must be a string.", 2)
	end
	local sv = rawget(self, "sv")
	self.children = self.children or {}
	if self.children[name] then
		error("RegisterNamespace: namespace '" .. name .. "' already exists.", 2)
	end
	sv.namespaces = sv.namespaces or {}
	sv.namespaces[name] = sv.namespaces[name] or {}

	local ns = AceDB._initdb(sv.namespaces[name], defaults, self.keys.profile, nil, self)
	self.children[name] = ns
	return ns
end

function DBObjectLib:GetNamespace(name, silent)
	if type(name) ~= "string" then
		error("Usage: GetNamespace(name): 'name' must be a string.", 2)
	end
	if not self.children or not self.children[name] then
		if not silent then error("GetNamespace: namespace '" .. tostring(name) .. "' does not exist.", 2) end
		return nil
	end
	return self.children[name]
end

------------------------------------------------------------------- persistence
function DBObjectLib:Save()
	local root = self
	while root.parent do root = root.parent end
	local name = rawget(root, "name")
	if not name then return end
	-- Write the existing section unchanged, including materialised defaults.
	userMods.SetGlobalConfigSection(name, rawget(root, "sv"))
	root._dirty = false
end

-- Mark dirty; the actual flush runs on EVENT_SECOND_TIMER. It MUST NOT use a
-- frame-driven timer: SetGlobalConfigSection is prohibited inside frame handlers.
-- EVENT_SECOND_TIMER is an event handler (config ops permitted) and coalesces a
-- burst of writes into one flush per second.
function DBObjectLib:MarkDirty()
	AceDB._scheduleFlush(self)
end

function AceDB._scheduleFlush(db)
	local root = db
	while root.parent do root = root.parent end
	root._dirty = true
	AceDB._ensureFlusher()
end

function AceDB._ensureFlusher()
	if AceDB._flusher then return end
	AceDB._flusher = true
	common.RegisterEventHandler(function()
		for d in pairs(AceDB.db_registry) do
			if not rawget(d, "parent") and rawget(d, "_dirty") then
				d:Save()
			end
		end
	end, "EVENT_SECOND_TIMER")
end

------------------------------------------------------------------- constructor core
function AceDB._initdb(sv, defaults, defaultProfile, olddb, parent)
	local keys
	if parent then
		keys = AceCore.tcopy(parent.keys)
		keys.profile = parent.keys.profile
	else
		keys = identity()
		sv.profileKeys = sv.profileKeys or {}
		local profileKey = sv.profileKeys[keys.char] or defaultProfile or keys.char
		sv.profileKeys[keys.char] = profileKey
		keys.profile = profileKey
	end

	local db = olddb or setmetatable({}, dbmt)
	if not getmetatable(db) then setmetatable(db, dbmt) end

	-- clear any stale materialised sections (ResetDB path)
	for section in pairs(SECTIONS) do rawset(db, section, nil) end
	rawset(db, "profile", nil)
	rawset(db, "global", nil)
	rawset(db, "profiles", nil)

	rawset(db, "sv", sv)
	rawset(db, "keys", keys)
	rawset(db, "defaults", nil)
	rawset(db, "parent", parent)

	-- embed methods
	for name, fn in pairs(DBObjectLib) do
		rawset(db, name, fn)
	end

	-- callbacks (root only; namespaces inherit via cascade)
	if not parent and not rawget(db, "callbacks") then
		rawset(db, "callbacks", CallbackHandler:New(db))
	end

	if defaults then db:RegisterDefaults(defaults) end
	-- ResetDB replaces the storage tree. Preserve consumers' namespace
	-- handles, but detach all cached sections before firing root callbacks.
	if olddb and db.children then
		sv.namespaces = {}
		for name, child in pairs(db.children) do
			local storage = {}
			sv.namespaces[name] = storage
			AceDB._initdb(storage, child.defaults, keys.profile, child, db)
		end
	end
	return db
end

-- AceDB:New(name, defaults, defaultProfile)
function AceDB:New(name, defaults, defaultProfile)
	if type(name) ~= "string" then
		error("Usage: AceDB:New(name[, defaults[, defaultProfile]]): 'name' must be a string.", 2)
	end
	if type(defaultProfile) == "boolean" then
		defaultProfile = defaultProfile and "Default" or nil
	end

	local sv = userMods.GetGlobalConfigSection(name)
	if type(sv) ~= "table" then sv = {} end

	local db = AceDB._initdb(sv, defaults, defaultProfile)
	rawset(db, "name", name)

	AceDB.db_registry[db] = true
	AceDB._ensureFinalizer()
	return db
end

-- flush all DBs on addon unload (EVENT_ADDON_LOAD_STATE_CHANGED finalize)
local function onAddonState(_params)
	for db in pairs(AceDB.db_registry) do
		if not rawget(db, "parent") and rawget(db, "_dirty") then
			db:Save()
		end
	end
end

function AceDB._ensureFinalizer()
	if AceDB._finalizer then return end
	AceDB._finalizer = true
	common.RegisterEventHandler(onAddonState, "EVENT_ADDON_LOAD_STATE_CHANGED")
end

return AceDB
