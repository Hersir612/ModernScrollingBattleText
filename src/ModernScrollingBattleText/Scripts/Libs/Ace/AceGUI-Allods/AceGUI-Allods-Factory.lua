--------------------------------------------------------------------------------
-- AceGUI-Allods :: WidgetFactory + DynamicList
--
-- Ports the two reusable patterns from the official SampleCommon dev package
-- (`advWidgetFactory` in WidgetFactory.lua, `advWidgetDynamicList` in
-- WidgetDynamicList.lua) onto OUR primitives. The originals are tied to the
-- SampleCommon framework (its `Class()` OOP system, the `TWidget` wrapper layer,
-- `mainForm:GetFactoryCache()` and a frame-driven cache-cleanup tick) — vendoring
-- them verbatim would drag that whole parallel stack into the lib. Instead we keep
-- the mechanism and make it backend-agnostic via injected ops, so it is unit-
-- testable headless AND drives real Allods widgets in the backend.
--
--   WidgetFactory  — a template-keyed pool of widgets. Get() reuses a cached one or
--                    creates via the injected `create`; Store() hides + returns it
--                    to a hot cache (up to cacheLimit; beyond that it is destroyed).
--                    Boost() pre-warms; a hard `limit` is leak protection. Mirrors
--                    advWidgetFactory:RegisterTemplate/Get/Store/Boost/DropCache.
--                    (Simplification vs upstream: no lifetime-based temp cache /
--                    frame tick — hot cache then destroy. No external dependency.)
--
--   DynamicList    — an objectId->widget map over a WidgetFactory. Add/Remove/Get,
--                    plus SetList(ids) which diffs against the current set (adds new,
--                    removes absent — upstream's AddList+Intersect). onAdd/onRemove
--                    hooks let the backend position/route each widget. Mirrors
--                    advWidgetDynamicList:Add/Remove/SetList/Intersect/pairs/RemoveAll.
--
-- Injected ops (passed to WidgetFactory.new): {
--   create(desc) -> widget   REQUIRED  -- e.g. popup:CreateChildByDesc(desc)
--   destroy(widget)          OPTIONAL  -- e.g. widget:DestroyWidget()
--   show(widget, bool)       OPTIONAL  -- e.g. widget:Show(bool) [+ park off-screen]
-- }
--------------------------------------------------------------------------------

local AceGUI = LibStub("AceGUI-Allods")
if not AceGUI then return end

local assert, type, next, ipairs, pairs = assert, type, next, ipairs, pairs

----------------------------------------------------------------- WidgetFactory
local WidgetFactory = {}
WidgetFactory.__index = WidgetFactory

local DEFAULT_HARD_LIMIT = 100
local DEFAULT_CACHE_LIMIT = 5

function WidgetFactory.new(ops)
	assert(type(ops) == "table" and type(ops.create) == "function",
		"WidgetFactory.new: ops.create function is required")
	return setmetatable({
		ops = ops,
		pools = {},                                  -- name -> pool
		poolOf = setmetatable({}, { __mode = "k" }), -- widget -> pool (for Store(widget))
	}, WidgetFactory)
end

-- t: { name=string, desc=widgetDesc, limit=number?, cacheLimit=number? }
function WidgetFactory:RegisterTemplate(t)
	assert(type(t) == "table" and type(t.name) == "string",
		"WidgetFactory:RegisterTemplate: 'name' string expected")
	assert(self.pools[t.name] == nil,
		"WidgetFactory:RegisterTemplate: template '" .. t.name .. "' already registered")
	self.pools[t.name] = {
		name = t.name,
		desc = t.desc,
		cache = {},                       -- stack of stored widgets
		c = 0,                            -- cached count
		t = 0,                            -- total live count (leak guard)
		limit = t.limit or DEFAULT_HARD_LIMIT,
		cacheLimit = t.cacheLimit or DEFAULT_CACHE_LIMIT,
	}
	return self
end

function WidgetFactory:IsRegistered(name)
	return self.pools[name] ~= nil
end

function WidgetFactory:Get(name)
	local pool = name and self.pools[name]
	assert(pool ~= nil, "WidgetFactory:Get: unknown template '" .. tostring(name) .. "'")
	local w
	if pool.c > 0 then
		w = pool.cache[pool.c]
		pool.cache[pool.c] = nil
		pool.c = pool.c - 1
		self.poolOf[w] = pool
	else
		assert(pool.t < pool.limit,
			"WidgetFactory:Get: leak guard — limit reached for template '" .. name .. "'")
		w = self.ops.create(pool.desc)
		if not w then return nil end
		pool.t = pool.t + 1
		self.poolOf[w] = pool
	end
	if w and self.ops.show then self.ops.show(w, true) end
	return w
end

function WidgetFactory:Store(widget)
	if not widget then return end
	local pool = self.poolOf[widget]
	if not pool then return end          -- not ours / already returned
	self.poolOf[widget] = nil
	if self.ops.show then self.ops.show(widget, false) end
	if pool.c < pool.cacheLimit then
		pool.c = pool.c + 1
		pool.cache[pool.c] = widget
	else
		pool.t = pool.t - 1
		if self.ops.destroy then self.ops.destroy(widget) end
	end
end

-- Pre-create `count` widgets into the hot cache (matches advWidgetFactory:Boost).
function WidgetFactory:Boost(name, count)
	local pool = name and self.pools[name]
	if not pool or not count or count < 1 then return end
	local made = {}
	for i = 1, count do made[i] = self:Get(name) end
	for i = 1, count do self:Store(made[i]) end
end

-- Destroy every cached widget for a template (or all templates if name is nil).
function WidgetFactory:DropCache(name)
	local function drop(pool)
		for i = 1, pool.c do
			local w = pool.cache[i]
			pool.cache[i] = nil
			if w then
				self.poolOf[w] = nil
				pool.t = pool.t - 1
				if self.ops.destroy then self.ops.destroy(w) end
			end
		end
		pool.c = 0
	end
	if name then
		if self.pools[name] then drop(self.pools[name]) end
	else
		for _, pool in pairs(self.pools) do drop(pool) end
	end
end

------------------------------------------------------------------ DynamicList
local DynamicList = {}
DynamicList.__index = DynamicList

-- hooks (optional): { onAdd = function(widget, id), onRemove = function(widget, id) }
function DynamicList.new(factory, hooks)
	assert(getmetatable(factory) == WidgetFactory, "DynamicList.new: a WidgetFactory is required")
	return setmetatable({
		factory = factory,
		hooks = hooks or {},
		byId = {},     -- id -> widget
		count = 0,
	}, DynamicList)
end

function DynamicList:Get(id)
	if id ~= nil then return self.byId[id] end
end

-- Returns widget, isNew. Re-adding an existing id is a no-op returning the old one.
function DynamicList:Add(id, name)
	assert(id ~= nil, "DynamicList:Add: id must not be nil")
	local w = self.byId[id]
	if w then return w, false end
	w = self.factory:Get(name)
	if not w then return nil, false end
	self.byId[id] = w
	self.count = self.count + 1
	if self.hooks.onAdd then self.hooks.onAdd(w, id) end
	return w, true
end

function DynamicList:Remove(id)
	local w = self.byId[id]
	if not w then return end
	if self.hooks.onRemove then self.hooks.onRemove(w, id) end
	self.byId[id] = nil
	self.count = self.count - 1
	self.factory:Store(w)
	return w
end

function DynamicList:IsEmpty()
	return next(self.byId) == nil
end

function DynamicList:pairs()
	return next, self.byId
end

-- Diff the current set against `ids`: add missing, remove extras (AddList+Intersect).
function DynamicList:SetList(ids, name)
	local present = {}
	for _, id in ipairs(ids) do
		present[id] = true
		self:Add(id, name)
	end
	-- collect-then-remove (don't mutate byId mid-iteration)
	local stale = {}
	for id in pairs(self.byId) do
		if not present[id] then stale[#stale + 1] = id end
	end
	for _, id in ipairs(stale) do self:Remove(id) end
	return present
end

function DynamicList:RemoveAll()
	local ids = {}
	for id in pairs(self.byId) do ids[#ids + 1] = id end
	for _, id in ipairs(ids) do self:Remove(id) end
end

----------------------------------------------------------------------- export
AceGUI.WidgetFactory = WidgetFactory
AceGUI.DynamicList = DynamicList

return AceGUI
