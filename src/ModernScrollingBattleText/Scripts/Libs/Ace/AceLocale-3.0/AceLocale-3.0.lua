--------------------------------------------------------------------------------
-- AceLocale-3.0 (Allods port)
--
-- One table per language; the addon picks the active one from
-- `common.GetLocalization()` ("rus"/"eng"). NewLocale returns a write-proxy only
-- when the locale is the active game locale or the default — so non-active locale
-- files cost nothing. A `true` value means "key == value" (English-style). Missing
-- keys fall back to the key string itself (readable, never nil), instead of WoW's
-- hard error.
--------------------------------------------------------------------------------

local MAJOR, MINOR = "AceLocale-3.0", 1
local AceLocale = LibStub:NewLibrary(MAJOR, MINOR)
if not AceLocale then return end

local AceCore = LibStub("AceCore-3.0")
local setmetatable, rawset, tostring = setmetatable, rawset, tostring

AceLocale.apps = AceLocale.apps or {}     -- application -> storage table

local gameLocale = common.GetLocalization() or "eng"

-- read metatable: existing keys hit rawget; missing keys return the key itself
local readMeta = {
	__index = function(_, k) return k end,
}

-- application : unique app name (e.g. "ModernUI", "ModernBossMod")
-- locale      : locale code matching common.GetLocalization()
-- isDefault   : provides the fallback table (load this one first)
-- returns     : a write-proxy to populate, or nil if this locale is inactive
function AceLocale:NewLocale(application, locale, isDefault, silent)
	if locale ~= gameLocale and not isDefault then
		return nil
	end

	local store = self.apps[application]
	if not store then
		store = setmetatable({}, readMeta)
		self.apps[application] = store
	end

	-- transient write-proxy: every assignment routes through __newindex so the
	-- `true` -> key conversion applies even when overriding the default locale.
	return setmetatable({}, {
		__index = function(_, k) return store[k] end,
		__newindex = function(_, k, v)
			if v == true then v = k end
			rawset(store, k, v)
		end,
	})
end

function AceLocale:GetLocale(application, silent)
	local store = self.apps[application]
	if not store and not silent then
		AceCore.errorf("AceLocale:GetLocale(%q): no locale registered for this application.",
			tostring(application))
	end
	return store
end

return AceLocale
