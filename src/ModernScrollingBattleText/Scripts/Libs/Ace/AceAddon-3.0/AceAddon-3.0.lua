--------------------------------------------------------------------------------
-- AceAddon-3.0 (Allods port)
--
-- Addon objects with an OnInitialize -> OnEnable -> OnDisable lifecycle, embedded
-- libraries, and nested modules (each a mini-addon with its own lifecycle).
--
-- WoW drives this off ADDON_LOADED / PLAYER_LOGIN. Allods has neither, so:
--   * Both queues drain from EVENT_AVATAR_CREATED or EVENT_SECOND_TIMER
--     once the avatar exists. Modules initialize with their parent and only
--     enable while the parent is running.
--------------------------------------------------------------------------------

local MAJOR, MINOR = "AceAddon-3.0", 3
local AceAddon = LibStub:NewLibrary(MAJOR, MINOR)
if not AceAddon then return end

local type, pairs, select, error, tostring, setmetatable, getmetatable =
      type, pairs, select, error, tostring, setmetatable, getmetatable
local tinsert, tremove = table.insert, table.remove

AceAddon.addons = AceAddon.addons or {}
AceAddon.statuses = AceAddon.statuses or {}          -- name -> running bool
AceAddon.initializequeue = AceAddon.initializequeue or {}
AceAddon.enablequeue = AceAddon.enablequeue or {}
AceAddon.embeds = AceAddon.embeds or setmetatable({}, {
	__index = function(t, k) local v = {}; rawset(t, k, v); return v end,
})

local Addon = {}  -- prototype methods, embedded onto every addon/module

------------------------------------------------------------------- library embedding
local function EmbedLibrary(target, major, silent, offset)
	local lib = LibStub(major, true)
	if not lib then
		if not silent then
			error(("EmbedLibrary: %q cannot be found."):format(tostring(major)), offset or 2)
		end
		return
	end
	if type(lib.Embed) == "function" then
		lib:Embed(target)
		tinsert(AceAddon.embeds[target], major)
	elseif not silent then
		error(("EmbedLibrary: %q is not Embed-capable."):format(tostring(major)), offset or 2)
	end
end

function AceAddon:EmbedLibraries(target, ...)
	for i = 1, select("#", ...) do
		local major = select(i, ...)
		EmbedLibrary(target, major, false, 3)
	end
end

local function Embed(target)
	for k, v in pairs(Addon) do
		target[k] = v
	end
end

------------------------------------------------------------------- lifecycle drivers
-- avatar.IsExist is NON-throwing; avatar.GetId THROWS (and the engine logs the
-- error) before the avatar exists, so always probe readiness via IsExist.
local function avatarReady()
	return avatar.IsExist() == true
end

function AceAddon:InitializeAddon(addon)
	if addon.__initialized then return end
	addon.__initialized = true
	if addon.OnInitialize then addon:OnInitialize() end
	for _, module in pairs(addon.modules) do
		self:InitializeAddon(module)
	end
end

function AceAddon:EnableAddon(addon)
	if type(addon) == "string" then addon = self.addons[addon] end
	if not addon or self.statuses[addon.name] or addon.enabledState == false then
		return false
	end
	local parent = rawget(addon, "__parent")
	if parent and not self.statuses[parent.name] then return false end
	self.statuses[addon.name] = true
	if addon.OnEnable then addon:OnEnable() end
	for _, module in pairs(addon.modules) do
		if module.enabledState ~= false then
			self:EnableAddon(module)
		end
	end
	return true
end

function AceAddon:DisableAddon(addon)
	if type(addon) == "string" then addon = self.addons[addon] end
	if not addon or not self.statuses[addon.name] then return false end
	self.statuses[addon.name] = false
	for _, module in pairs(addon.modules) do
		self:DisableAddon(module)
	end
	if addon.OnDisable then addon:OnDisable() end
	return true
end

function AceAddon:_drainEnable()
	local q = self.enablequeue
	if #q == 0 or not avatarReady() then return end
	for i = 1, #q do
		if q[i] then self:EnableAddon(q[i]) end
	end
	for i = #q, 1, -1 do q[i] = nil end
end

function AceAddon:_drainInit()
	-- Gate on the avatar existing: OnInitialize commonly loads saved vars (config
	-- ops) and AceDB scope identity needs the avatar. We are always called from an
	-- EVENT handler (never a frame handler), so config ops / chat are permitted.
	local q = self.initializequeue
	if #q == 0 then return self:_drainEnable() end
	if not avatarReady() then return end
	while #q > 0 do
		local addon = tremove(q, 1)
		self:InitializeAddon(addon)
		tinsert(self.enablequeue, addon)
	end
	self:_drainEnable()
end

-- The lifecycle is driven from EVENT handlers, NOT a frame handler: Allods
-- prohibits config-section ops and SendSelfChatMessage/SendEvent inside frame
-- handlers (and caps them at ~5 ms). EVENT_AVATAR_CREATED covers a fresh login;
-- EVENT_SECOND_TIMER (fires within 1 s, event context) covers an addon reloaded
-- mid-session, when the avatar already exists and AVATAR_CREATED will not re-fire.
function AceAddon:_schedule()
	if self._hooked then return end
	self._hooked = true
	local function go() self:_drainInit() end
	common.RegisterEventHandler(go, "EVENT_AVATAR_CREATED")
	common.RegisterEventHandler(go, "EVENT_SECOND_TIMER")
end

------------------------------------------------------------------- public: addons
function AceAddon:NewAddon(objectorname, ...)
	local object, name
	local i = 1
	if type(objectorname) == "table" then
		object = objectorname
		name = ...
		i = 2
	else
		name = objectorname
	end
	if type(name) ~= "string" then
		error("Usage: NewAddon([object,] name, [lib, lib, ...]): 'name' must be a string.", 2)
	end
	if self.addons[name] then
		error(("NewAddon: an addon named %q already exists."):format(name), 2)
	end

	object = object or {}
	object.name = name

	local addonmeta = {}
	local oldmeta = getmetatable(object)
	if oldmeta then for k, v in pairs(oldmeta) do addonmeta[k] = v end end
	addonmeta.__tostring = function(o) return ("AceAddon: %s"):format(o.name) end
	setmetatable(object, addonmeta)

	self.addons[name] = object
	object.modules = {}
	object.orderedModules = {}
	object.defaultModuleLibraries = {}
	object.enabledState = true

	Embed(object)
	self:EmbedLibraries(object, select(i, ...))

	tinsert(self.initializequeue, object)
	self:_schedule()
	return object
end

function AceAddon:GetAddon(name, silent)
	if not silent and not self.addons[name] then
		error(("GetAddon: cannot find an addon named %q."):format(tostring(name)), 2)
	end
	return self.addons[name]
end

------------------------------------------------------------------- prototype methods
function Addon:NewModule(name, prototype, ...)
	if type(name) ~= "string" then
		error("Usage: NewModule(name, [prototype, [lib, ...]]): 'name' must be a string.", 2)
	end
	if self.modules[name] then
		error(("NewModule: module %q already exists on %q."):format(name, self.name), 2)
	end
	if type(prototype) ~= "table" and prototype ~= nil then
		-- prototype omitted; treat as a library name
		return self:NewModule(name, nil, prototype, ...)
	end

	local module = AceAddon:NewAddon(("%s_%s"):format(self.name, name))
	module.__parent = self
	module.moduleName = name
	module.enabledState = self.defaultModuleState ~= false

	-- default module libraries + prototype
	if self.defaultModuleLibraries then
		AceAddon:EmbedLibraries(module, unpack(self.defaultModuleLibraries))
	end
	if select("#", ...) > 0 then
		AceAddon:EmbedLibraries(module, ...)
	end

	local mt = getmetatable(module)
	mt.__index = prototype or self.defaultModulePrototype or nil
	setmetatable(module, mt)

	self.modules[name] = module
	tinsert(self.orderedModules, module)
	return module
end

function Addon:GetModule(name, silent)
	if not self.modules[name] and not silent then
		error(("GetModule: module %q does not exist on %q."):format(tostring(name), self.name), 2)
	end
	return self.modules[name]
end

function Addon:GetName()
	return self.moduleName or self.name
end

function Addon:Enable()
	self:SetEnabledState(true)
	return AceAddon:EnableAddon(self)
end

function Addon:Disable()
	self:SetEnabledState(false)
	return AceAddon:DisableAddon(self)
end

function Addon:IsEnabled()
	return AceAddon.statuses[self.name] or false
end

function Addon:SetEnabledState(state)
	self.enabledState = state and true or false
end

function Addon:EnableModule(name)
	return self:GetModule(name):Enable()
end

function Addon:DisableModule(name)
	return self:GetModule(name):Disable()
end

function Addon:IterateModules()
	return pairs(self.modules)
end

function Addon:SetDefaultModuleLibraries(...)
	self.defaultModuleLibraries = { ... }
end

function Addon:SetDefaultModulePrototype(prototype)
	if type(prototype) ~= "table" then
		error("Usage: SetDefaultModulePrototype(prototype): 'prototype' must be a table.", 2)
	end
	self.defaultModulePrototype = prototype
end

function Addon:SetDefaultModuleState(state)
	self.defaultModuleState = state and true or false
end

return AceAddon
