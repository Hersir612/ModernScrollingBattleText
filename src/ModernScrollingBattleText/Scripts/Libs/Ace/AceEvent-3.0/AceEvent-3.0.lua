--------------------------------------------------------------------------------
-- AceEvent-3.0 (Allods port) — the event bridge
--
-- One engine dispatcher per subscribed event. The last unsubscribe uses
-- the exact function and event name passed to RegisterEventHandler.
-- Handlers receive (event, params), including the original params table.
--
-- Allods extension: personal events (per-unit engine filters) with refcounted
-- claims — see the PE section below.
--------------------------------------------------------------------------------

local MAJOR, MINOR = "AceEvent-3.0", 5
local AceEvent = LibStub:NewLibrary(MAJOR, MINOR)
if not AceEvent then return end

local CallbackHandler = LibStub("CallbackHandler-1.0")
local pairs, next, select, type = pairs, next, select, type

AceEvent.embeds = AceEvent.embeds or {}
AceEvent.registered = AceEvent.registered or {}   -- engine event name -> true
AceEvent.dispatchers = AceEvent.dispatchers or {} -- engine event name -> closure

----------------------------------------------------------------- engine events CH
if not AceEvent.events then
	AceEvent.events = CallbackHandler:New(AceEvent,
		"RegisterEvent", "UnregisterEvent", "UnregisterAllEvents")
end

-- Without a traversal, registrations take effect immediately for nested
-- engine events. Messages and other registries retain deferred insertion.
AceEvent.events.directSingle = true

function AceEvent.events:OnUsed(_target, eventname)
	if AceEvent.registered[eventname] then return end
	local function dispatch(params) AceEvent.events:Fire(eventname, params) end
	common.RegisterEventHandler(dispatch, eventname)
	AceEvent.dispatchers[eventname] = dispatch
	AceEvent.registered[eventname] = true
end

function AceEvent.events:OnUnused(_target, eventname)
	local dispatch = AceEvent.dispatchers[eventname]
	if not dispatch then return end
	common.UnRegisterEventHandler(dispatch, eventname)
	AceEvent.dispatchers[eventname] = nil
	AceEvent.registered[eventname] = nil
end

------------------------------------------------------------------- messages CH
if not AceEvent.messages then
	AceEvent.messages = CallbackHandler:New(AceEvent,
		"RegisterMessage", "UnregisterMessage", "UnregisterAllMessages")
	-- Fire ignores its self slot (uses upvalues), so obj:SendMessage(msg, ...)
	-- routes correctly through the messages registry.
	AceEvent.SendMessage = AceEvent.messages.Fire
end

------------------------------------------------- Allods extension: personal events
-- `common.EnablePersonalEvent(E, unitId)` filters engine event E down to enrolled
-- unit ids. Filters are shared across addons. Within one addon, any
-- number of modules/roles may watch the same unit — so the raw Enable/Disable
-- pair must not be flipped blindly (v1 disabled on the first Unregister, yanking
-- the filter out from under every other watcher). Claims are now REFCOUNTED with
-- set semantics (ported from ModernUI's unitWatchers):
--
--   claim (owner, token) holds (event, unitId)
--
-- The engine filter is enabled when (event, unitId) gains its first claim and
-- disabled when the last one is released; re-registering an existing claim is a
-- no-op (a set, not a counter — nothing to unbalance). `token` is optional and
-- scoped to its owner: pass distinct tokens to hold independent claims from one
-- owner object (e.g. unit-frame roles "target"/"tot" watching the same unit).
--
-- The CallbackHandler subscription stays one per (owner, event) as usual; with
-- the filter active the callback receives events for EVERY claimed unit, so
-- dispatch on the params id inside the handler. Mixing filtered and unfiltered
-- subscribers on one engine event remains the caller's responsibility.
-- Only personal events listed by common.EnablePersonalEvent in client 18.0
-- may request a filter. Other events retain the ordinary subscription.
--
-- UnregisterEvent also releases the owner's claims on that event, and
-- UnregisterAllEvents releases all of the owner's claims (wrapped below), so
-- dropping a subscription cannot leak engine filters.

AceEvent.peClaims = AceEvent.peClaims or {}             -- event -> unitId -> owner -> { token=true }
AceEvent.peOwned = AceEvent.peOwned or {}               -- owner -> event -> unitId -> { token=true }
AceEvent.peDefaultToken = AceEvent.peDefaultToken or {} -- sentinel for token-less claims

local peClaims, peOwned, peDefaultToken =
      AceEvent.peClaims, AceEvent.peOwned, AceEvent.peDefaultToken

local personalEvents = {
	EVENT_UNIT_DAMAGE_RECEIVED = true,
	EVENT_UNIT_HEAL_RECEIVED = true,
	EVENT_DEVICE_DAMAGE_RECEIVED = true,
	EVENT_DEVICE_HEAL_RECEIVED = true,
	EVENT_OBJECT_BUFFS_CHANGED = true,
	EVENT_OBJECT_BUFF_ADDED = true,
	EVENT_OBJECT_BUFF_REMOVED = true,
	EVENT_OBJECT_BUFF_CHANGED = true,
	EVENT_OBJECT_HEALTH_CHANGED = true,
	EVENT_OBJECT_MANA_CHANGED = true,
	EVENT_MANA_RECEIVED = true,
}

local function peAcquire(owner, eventname, unitId, token)
	local byUnit = peClaims[eventname]
	if not byUnit then byUnit = {}; peClaims[eventname] = byUnit end
	local owners = byUnit[unitId]
	local first = owners == nil
	if not owners then owners = {}; byUnit[unitId] = owners end
	local tokens = owners[owner]
	if not tokens then tokens = {}; owners[owner] = tokens end
	tokens[token] = true

	local oEvents = peOwned[owner]
	if not oEvents then oEvents = {}; peOwned[owner] = oEvents end
	local oUnits = oEvents[eventname]
	if not oUnits then oUnits = {}; oEvents[eventname] = oUnits end
	local oTokens = oUnits[unitId]
	if not oTokens then oTokens = {}; oUnits[unitId] = oTokens end
	oTokens[token] = true

	if first then common.EnablePersonalEvent(eventname, unitId) end
end

local function peRelease(owner, eventname, unitId, token)
	local byUnit = peClaims[eventname]
	local owners = byUnit and byUnit[unitId]
	local tokens = owners and owners[owner]
	if not tokens or not tokens[token] then return end

	tokens[token] = nil
	if next(tokens) == nil then owners[owner] = nil end
	if next(owners) == nil then
		byUnit[unitId] = nil
		if next(byUnit) == nil then peClaims[eventname] = nil end
		if personalEvents[eventname] then common.DisablePersonalEvent(eventname, unitId) end
	end

	local oEvents = peOwned[owner]
	local oUnits = oEvents and oEvents[eventname]
	local oTokens = oUnits and oUnits[unitId]
	if oTokens then
		oTokens[token] = nil
		if next(oTokens) == nil then
			oUnits[unitId] = nil
			if next(oUnits) == nil then
				oEvents[eventname] = nil
				if next(oEvents) == nil then peOwned[owner] = nil end
			end
		end
	end
end

-- Release every claim `owner` holds on `eventname` (nil = on all events).
local function peReleaseOwner(owner, eventname)
	local oEvents = peOwned[owner]
	if not oEvents then return end
	-- snapshot first: peRelease prunes the maps being walked
	local evs, ids, toks, n = {}, {}, {}, 0
	for ev, oUnits in pairs(oEvents) do
		if eventname == nil or ev == eventname then
			for unitId, oTokens in pairs(oUnits) do
				for token in pairs(oTokens) do
					n = n + 1
					evs[n] = ev; ids[n] = unitId; toks[n] = token
				end
			end
		end
	end
	for i = 1, n do
		peRelease(owner, evs[i], ids[i], toks[i])
	end
end

function AceEvent.RegisterPersonalEvent(self, eventname, unitId, method, token)
	if unitId == nil then return end
	self:RegisterEvent(eventname, method)
	if not personalEvents[eventname] then return end
	peAcquire(self, eventname, unitId, token == nil and peDefaultToken or token)
end

function AceEvent.UnregisterPersonalEvent(self, eventname, unitId, token)
	if unitId == nil then return end
	peRelease(self, eventname, unitId, token == nil and peDefaultToken or token)
	-- intentionally does NOT UnregisterEvent: other units/claims may still ride
	-- the same CallbackHandler subscription.
end

-- Batch over an event list (the typical PE_EVENTS shape): one claim per event,
-- all under the same (owner, token).
function AceEvent.RegisterPersonalEvents(self, events, unitId, method, token)
	if type(events) ~= "table" then return end
	for i = 1, #events do
		AceEvent.RegisterPersonalEvent(self, events[i], unitId, method, token)
	end
end

function AceEvent.UnregisterPersonalEvents(self, events, unitId, token)
	if type(events) ~= "table" then return end
	for i = 1, #events do
		AceEvent.UnregisterPersonalEvent(self, events[i], unitId, token)
	end
end

-- Release every PE claim this owner holds, across all events and units.
function AceEvent.UnregisterAllPersonalEvents(self)
	peReleaseOwner(self, nil)
end

-- Wrap the CallbackHandler-generated unregisters so dropping a subscription also
-- releases the owner's engine-filter claims. The raw originals persist across
-- library upgrades (captured once, wrappers redefined each load).
AceEvent._rawUnregisterEvent = AceEvent._rawUnregisterEvent or AceEvent.UnregisterEvent
function AceEvent.UnregisterEvent(self, eventname)
	peReleaseOwner(self, eventname)
	return AceEvent._rawUnregisterEvent(self, eventname)
end

AceEvent._rawUnregisterAllEvents = AceEvent._rawUnregisterAllEvents or AceEvent.UnregisterAllEvents
function AceEvent.UnregisterAllEvents(...)
	for i = 1, select("#", ...) do
		peReleaseOwner((select(i, ...)), nil)
	end
	return AceEvent._rawUnregisterAllEvents(...)
end

------------------------------------------------------------------------- embedding
local mixins = {
	"RegisterEvent", "UnregisterEvent", "UnregisterAllEvents",
	"RegisterMessage", "SendMessage", "UnregisterMessage", "UnregisterAllMessages",
	"RegisterPersonalEvent", "UnregisterPersonalEvent",
	"RegisterPersonalEvents", "UnregisterPersonalEvents", "UnregisterAllPersonalEvents",
}

function AceEvent:Embed(target)
	for i = 1, #mixins do
		target[mixins[i]] = self[mixins[i]]
	end
	self.embeds[target] = true
	return target
end

-- re-embed on upgrade
for target in pairs(AceEvent.embeds) do AceEvent:Embed(target) end

return AceEvent
