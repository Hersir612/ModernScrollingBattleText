--------------------------------------------------------------------------------
-- LibStub (Allods port)
--
-- Minimal versioned library registry, API-identical to the WoW original.
--
-- Allods divergence: WoW's LibStub probes `_G[name]` to reuse an existing copy.
-- In Allods, reading an undeclared global *throws*, and addon environments are
-- isolated (no cross-addon `_G` sharing), so there is nothing to reuse from. We
-- create unconditionally and publish via `Global("LibStub", ...)`. On addon
-- reload the engine re-runs every ScriptFileRefs entry top-to-bottom, so LibStub
-- resets first and all `:NewLibrary` calls re-register against the fresh table —
-- consistent. `Global()` is idempotent across reloads (proven by ModernUI).
--
-- The version guard in :NewLibrary still protects against the same file being
-- listed twice in one load pass.
--------------------------------------------------------------------------------

local LibStub = { libs = {}, minors = {} }

function LibStub:NewLibrary(major, minor)
	assert(type(major) == "string", "Bad argument #1 to `NewLibrary` (string expected)")
	minor = tonumber(minor)
	assert(minor, "Minor version must be a number")

	local oldminor = self.minors[major]
	if oldminor and oldminor >= minor then
		return nil
	end
	self.minors[major] = minor
	self.libs[major] = self.libs[major] or {}
	return self.libs[major], oldminor
end

function LibStub:GetLibrary(major, silent)
	if not self.libs[major] and not silent then
		error(("Cannot find a library instance of %q."):format(tostring(major)), 2)
	end
	return self.libs[major], self.minors[major]
end

function LibStub:IterateLibraries()
	return pairs(self.libs)
end

setmetatable(LibStub, {
	__call = function(self, major, silent)
		return self:GetLibrary(major, silent)
	end,
})

Global("LibStub", LibStub)
