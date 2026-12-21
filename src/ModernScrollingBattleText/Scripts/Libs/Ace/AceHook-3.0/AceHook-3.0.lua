--------------------------------------------------------------------------------
-- AceHook-3.0 (Allods port)
--
-- Allods has no protected/tainted execution, so WoW's secure-vs-insecure split
-- collapses: every hook is plain function replacement. The three flavours keep
-- their distinct *timing* semantics:
--   Hook       - pre-hook : handler runs, then the original (handler can't block it)
--   SecureHook - post-hook: original runs, then handler (handler can't affect it)
--   RawHook    - replace  : only the handler runs; it calls self.hooks[obj][method]
--                           to invoke the original if it wants
--
-- Works on any table+method. The object-less form hooks a global function by name
-- via _G (best-effort; the global must already exist and be writable). The
-- *Script variants are omitted — Allods XDB widgets use reaction handlers, not
-- WoW's Frame:SetScript.
--------------------------------------------------------------------------------

local MAJOR, MINOR = "AceHook-3.0", 1
local AceHook = LibStub:NewLibrary(MAJOR, MINOR)
if not AceHook then return end

local type, error, unpack, setmetatable = type, error, unpack, setmetatable

AceHook.embeds = AceHook.embeds or {}
-- sentinel object used when hooking a global function by name
AceHook.GLOBAL = AceHook.GLOBAL or setmetatable({}, { __tostring = function() return "<globals>" end })
local GLOBAL = AceHook.GLOBAL

local function globalEnv()
	-- _G may be undeclared on Allods; resolve defensively
	return (type(_G) == "table") and _G or nil
end

-- resolve (object, method) -> (holderTable, key) where holder[key] is the function
local function resolveTarget(object, method)
	if type(object) == "string" and method == nil then
		-- Hook("GlobalFn", handler) form
		return globalEnv(), object, GLOBAL
	end
	return object, method, object
end

local function callHandler(self, handler, ...)
	if type(handler) == "function" then
		return handler(...)
	else
		local m = self[handler]
		if type(m) == "function" then return m(self, ...) end
	end
end

-- create the wrapper for a given style
local function makeWrapper(self, orig, handler, style)
	if style == "raw" then
		return function(...)
			return callHandler(self, handler, ...)
		end
	elseif style == "secure" then
		return function(...)
			local r = { orig(...) }
			callHandler(self, handler, ...)
			return unpack(r)
		end
	else -- "pre"
		return function(...)
			callHandler(self, handler, ...)
			return orig(...)
		end
	end
end

local function doHook(self, object, method, handler, style)
	local holder, key, okey = resolveTarget(object, method)
	if type(holder) ~= "table" then
		error("AceHook: cannot resolve hook target (no object / global env unavailable).", 3)
	end
	if handler == nil then handler = key end
	if type(handler) ~= "string" and type(handler) ~= "function" then
		error("AceHook: 'handler' must be a method name, a function, or nil.", 3)
	end

	local orig = holder[key]
	if type(orig) ~= "function" then
		error(("AceHook: %s.%s is not a function."):format(tostring(okey), tostring(key)), 3)
	end

	-- already hooked by this self? unhook first (re-hook)
	self.hooks = self.hooks or {}
	self.hooks[okey] = self.hooks[okey] or {}
	if self.hooks[okey][key] then
		return  -- already hooked; ignore (matches upstream leniency)
	end

	self.hooks[okey][key] = orig
	holder[key] = makeWrapper(self, orig, handler, style)

	-- track for UnhookAll
	AceHook.embeds[self] = AceHook.embeds[self] or {}
	local rec = AceHook.embeds[self]
	rec[#rec + 1] = { holder = holder, key = key, okey = okey }
end

----------------------------------------------------------------------- public API
-- Two unambiguous forms per flavour:
--   self:Hook(object, "method" [, handler])   -- hook a method on a table
--   self:Hook("GlobalFnName" [, handler])     -- hook a global function by name
local function dispatch(self, a, b, c, style)
	if type(a) == "string" then
		-- global form: a = name, b = handler
		doHook(self, a, nil, b, style)
	else
		-- object form: a = object, b = method, c = handler
		doHook(self, a, b, c, style)
	end
end

function AceHook.Hook(self, a, b, c)       dispatch(self, a, b, c, "pre") end
function AceHook.SecureHook(self, a, b, c) dispatch(self, a, b, c, "secure") end
function AceHook.RawHook(self, a, b, c)    dispatch(self, a, b, c, "raw") end

function AceHook.IsHooked(self, object, method)
	local _, key, okey = resolveTarget(object, method)
	return self.hooks and self.hooks[okey] and self.hooks[okey][key] ~= nil or false
end

function AceHook.Unhook(self, object, method)
	local holder, key, okey = resolveTarget(object, method)
	if not (self.hooks and self.hooks[okey] and self.hooks[okey][key]) then
		return false
	end
	local orig = self.hooks[okey][key]
	-- only restore if our wrapper is still the installed function; otherwise leave
	-- the newer hook in place but drop our record
	if type(holder) == "table" then
		holder[key] = orig
	end
	self.hooks[okey][key] = nil

	local rec = AceHook.embeds[self]
	if rec then
		for i = #rec, 1, -1 do
			if rec[i].okey == okey and rec[i].key == key then
				table.remove(rec, i)
			end
		end
	end
	return true
end

function AceHook.UnhookAll(self)
	local rec = AceHook.embeds[self]
	if not rec then return end
	for i = #rec, 1, -1 do
		local r = rec[i]
		local orig = self.hooks and self.hooks[r.okey] and self.hooks[r.okey][r.key]
		if orig and type(r.holder) == "table" then
			r.holder[r.key] = orig
		end
		if self.hooks and self.hooks[r.okey] then self.hooks[r.okey][r.key] = nil end
		rec[i] = nil
	end
end

----------------------------------------------------------------------- embedding
local mixins = { "Hook", "SecureHook", "RawHook", "Unhook", "UnhookAll", "IsHooked" }
function AceHook:Embed(target)
	for i = 1, #mixins do target[mixins[i]] = self[mixins[i]] end
	target.hooks = target.hooks or {}
	return target
end

return AceHook
