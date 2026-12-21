--------------------------------------------------------------------------------
-- CallbackHandler-1.0 (Allods port)
--
-- Direct calls preserve errors. By default new subscriptions wait for the outermost
-- dispatch to finish. OnUsed and OnUnused drive AceEvent's engine registrations.
--------------------------------------------------------------------------------

-- luacheck: ignore 432  (embedded Register/Unregister methods intentionally take their own `self`)
local MAJOR, MINOR = "CallbackHandler-1.0", 3
local CallbackHandler = LibStub:NewLibrary(MAJOR, MINOR)
if not CallbackHandler then return end

local error, type, pairs, next, select, rawget =
      error, type, pairs, next, select, rawget
local setmetatable = setmetatable

local meta = { __index = function(tbl, key) tbl[key] = {} return tbl[key] end }

-- Called with a colon: CallbackHandler:New(target, RegisterName, UnregisterName[, UnregisterAllName])
-- target  : the object the Register/Unregister methods are embedded onto
-- returns : a registry with :Fire(event, ...) and optional OnUsed/OnUnused fields
function CallbackHandler:New(target, RegisterName, UnregisterName, UnregisterAllName)
	RegisterName = RegisterName or "RegisterCallback"
	UnregisterName = UnregisterName or "UnregisterCallback"
	if UnregisterAllName == nil then
		UnregisterAllName = "UnregisterAllCallbacks"
	end

	local events = setmetatable({}, meta)
	local registry = { recurse = 0, events = events }

	local function flushQueue()
		local queue = registry.insertQueue
		if not queue then return end
		registry.insertQueue = nil
		for ev, callbacks in pairs(queue) do
			local handlers = events[ev]
			local first = not next(handlers)
			for obj, func in pairs(callbacks) do handlers[obj] = func end
			if first and next(handlers) and registry.OnUsed then
				registry.OnUsed(registry, target, ev)
			end
		end
	end

	-- Native errors can bypass Lua cleanup even if no registrations have
	-- been queued yet. Share one recovery call across a burst of dispatches.
	-- The next engine turn cannot be inside the interrupted dispatch.
	local function recoverQueue()
		registry.recoveryPending = nil
		registry.recurse = 0
		flushQueue()
	end

	function registry:Fire(eventname, ...)
		local handlers = rawget(events, eventname)
		if not handlers then return end
		local owner, method = next(handlers)
		if not method then return end
		local oldrecurse = registry.recurse
		-- AceEvent opts in for engine events only. No iterator survives a
		-- direct call, so there is no state to recover if it throws.
		if registry.directSingle and oldrecurse == 0 and not registry.insertQueue
			and next(handlers, owner) == nil then
			method(eventname, ...)
			return
		end
		if not registry.recoveryPending then
			common.DelayedCall(1, recoverQueue)
			registry.recoveryPending = true
		end
		registry.recurse = oldrecurse + 1
		repeat
			method(eventname, ...)
			owner, method = next(handlers, owner)
		until not method
		registry.recurse = oldrecurse
		if oldrecurse == 0 and registry.insertQueue then flushQueue() end
	end

	-- target:RegisterCallback("eventname", method[, arg]) ------------------------
	target[RegisterName] = function(self, eventname, method, ...)
		if type(eventname) ~= "string" then
			error("Usage: " .. RegisterName .. "(eventname, method[, arg]): 'eventname' - string expected.", 2)
		end

		method = method or eventname

		local first = not rawget(events, eventname) or not next(events[eventname])

		if type(method) ~= "string" and type(method) ~= "function" then
			error("Usage: " .. RegisterName .. "(eventname, method[, arg]): 'method' - string or function expected.", 2)
		end

		local regfunc

		if type(method) == "string" then
			if type(self) ~= "table" then
				error("Usage: " .. RegisterName .. "(eventname, methodname): self was not a table?", 2)
			elseif self == target then
				error("Usage: " .. RegisterName .. "(eventname, methodname): do not use Lib:" .. RegisterName .. "(), use your own 'self'.", 2)
			end
			if select("#", ...) >= 1 then
				local arg = select(1, ...)
				regfunc = function(...) self[method](self, arg, ...) end
			else
				regfunc = function(...) self[method](self, ...) end
			end
		else -- method is a function; `self` acts as the owner key
			if select("#", ...) >= 1 then
				local arg = select(1, ...)
				regfunc = function(...) method(arg, ...) end
			else
				regfunc = method
			end
		end

		if events[eventname][self] or registry.recurse < 1 then
			events[eventname][self] = regfunc
			if registry.OnUsed and first then
				registry.OnUsed(registry, target, eventname)
			end
		else
			registry.insertQueue = registry.insertQueue or setmetatable({}, meta)
			registry.insertQueue[eventname][self] = regfunc
		end
	end

	-- target:UnregisterCallback("eventname") -------------------------------------
	target[UnregisterName] = function(self, eventname)
		if not self or self == target then
			error("Usage: " .. UnregisterName .. "(eventname): bad 'self'.", 2)
		end
		if type(eventname) ~= "string" then
			error("Usage: " .. UnregisterName .. "(eventname): 'eventname' - string expected.", 2)
		end
		if rawget(events, eventname) and events[eventname][self] then
			events[eventname][self] = nil
			if registry.OnUnused and not next(events[eventname]) then
				registry.OnUnused(registry, target, eventname)
			end
		end
		if registry.insertQueue and rawget(registry.insertQueue, eventname)
		   and registry.insertQueue[eventname][self] then
			registry.insertQueue[eventname][self] = nil
		end
	end

	-- target:UnregisterAllCallbacks(obj1, obj2, ...) -----------------------------
	if UnregisterAllName then
		target[UnregisterAllName] = function(...)
			local n = select("#", ...)
			if n == 0 then
				error("Usage: " .. UnregisterAllName .. "([obj]...): missing 'self' or callback objects.", 2)
			end
			for i = 1, n do
				local self = select(i, ...)
				if registry.insertQueue then
					for _, callbacks in pairs(registry.insertQueue) do
						if callbacks[self] then callbacks[self] = nil end
					end
				end
				for eventname, callbacks in pairs(events) do
					if callbacks[self] then
						callbacks[self] = nil
						if registry.OnUnused and not next(callbacks) then
							registry.OnUnused(registry, target, eventname)
						end
					end
				end
			end
		end
	end

	return registry
end

return CallbackHandler
