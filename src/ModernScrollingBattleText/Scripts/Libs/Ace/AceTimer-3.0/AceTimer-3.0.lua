--------------------------------------------------------------------------------
-- AceTimer-3.0 (Allods port)
--
-- Upstream rides WoW's C_Timer. Allods (17.0-HF+) gives us two engine
-- primitives and we use both:
--   * `common.DelayedCall` / `common.CancelDelayedCall` — engine-scheduled
--     one-shots (±2 frames accuracy). Every non-repeating ScheduleTimer rides
--     this; it needs no frame driver at all.
--   * `common.RegisterFrameHandler` — ONE frame handler per addon. Our lazy
--     driver is it: it first runs direct frame callbacks (RegisterFrameCallback,
--     engine (elapsedMs, timeMs) passed through), then the repeating-timer
--     wheel. The wheel is skipped with a single compare until the earliest
--     deadline is due, and the driver unregisters itself entirely when no
--     callbacks and no wheel timers remain (the dev-sample dispatcher pattern).
--
-- The public API stays in *seconds* (Ace contract); milliseconds are internal.
-- Frame-handler restrictions (no config/chat/log, 3 ms budget) apply to frame
-- callbacks and repeating-timer callbacks; the engine does not document the
-- DelayedCall callback context, so one-shots should assume the same limits.
--------------------------------------------------------------------------------

local MAJOR, MINOR = "AceTimer-3.0", 3
local AceTimer = LibStub:NewLibrary(MAJOR, MINOR)
if not AceTimer then return end

local AceCore = LibStub("AceCore-3.0")
local now = AceCore.now

local type, pairs, next, select, unpack, tonumber = type, pairs, next, select, unpack, tonumber
local mfloor, mhuge = math.floor, math.huge

AceTimer.activeTimers = AceTimer.activeTimers or {}      -- wheel: repeating timers
AceTimer.oneShots = AceTimer.oneShots or {}              -- engine DelayedCall one-shots
AceTimer.frameCallbacks = AceTimer.frameCallbacks or {}  -- fn -> true, run every frame
AceTimer.embeds = AceTimer.embeds or {}
AceTimer.nextId = AceTimer.nextId or 0
local activeTimers = AceTimer.activeTimers
local oneShots = AceTimer.oneShots
local frameCallbacks = AceTimer.frameCallbacks

local MIN_DELAY = 0.01  -- seconds; matches upstream lower clamp

-- Earliest `ends` across the wheel; math.huge when the wheel is empty. A stale
-- (too-early) value only costs one extra scan while other timers remain.
-- Start at 0 if a pre-upgrade library instance left timers behind: the first
-- frame then does a full scan and recomputes honestly.
local nextWheelEnds = next(activeTimers) and 0 or mhuge

----------------------------------------------------------------------- firing
-- Callbacks run unwrapped: errors surface to the engine (and abort the rest of
-- this frame's flush) instead of being silently swallowed per-tick.
local function fireTimer(timer)
	local fn = timer.func
	if type(fn) == "string" then
		local obj = timer.object
		local m = obj and obj[fn]
		if type(m) == "function" then
			m(obj, unpack(timer.args, 1, timer.argn))
		end
	else
		fn(unpack(timer.args, 1, timer.argn))
	end
end

------------------------------------------------------------------ frame driver
local function releaseDriverIfIdle()
	if next(activeTimers) then return end
	nextWheelEnds = mhuge
	if AceTimer._driver and not next(frameCallbacks) then
		AceTimer._driver = false
		common.UnRegisterFrameHandler()
	end
end

-- Snapshot handles first so a callback that schedules new timers can't corrupt
-- the `pairs` traversal (new timers run next frame).
local scanList = {}
local function onUpdate(elapsedMs, timeMs)
	-- Direct frame callbacks, engine args passed through. Deliberately not
	-- pcall-wrapped: the engine used to call these directly and errors must
	-- surface. Registering a callback from inside a callback is not supported
	-- (mid-traversal insert); unregistering is fine.
	for cb in pairs(frameCallbacks) do
		cb(elapsedMs, timeMs)
	end

	-- The engine passes the same game clock as GetAbsTimeMs. With no timers,
	-- nextWheelEnds is infinity, so a frame callback alone skips the wheel.
	local t = timeMs
	if t < nextWheelEnds then return end

	local n = 0
	for handle in pairs(activeTimers) do n = n + 1; scanList[n] = handle end
	for i = 1, n do
		local handle = scanList[i]; scanList[i] = nil
		local timer = activeTimers[handle]
		if timer then
			if timer.cancelled then
				activeTimers[handle] = nil
			elseif t >= timer.ends then
				-- Commit before calling out. A throw must not retry every frame,
				-- and cancellation from inside the callback must stay final.
				if timer.looping then
					local ends = timer.ends + timer.delay
					if ends <= t then ends = t + timer.delay end  -- catch up if behind
					timer.ends = ends
				else
					activeTimers[handle] = nil  -- pre-upgrade one-shot left on the wheel
				end
				fireTimer(timer)
			end
		end
	end

	local nextEnds = mhuge
	for _, timer in pairs(activeTimers) do
		if timer.ends < nextEnds then nextEnds = timer.ends end
	end
	nextWheelEnds = nextEnds
	if nextEnds == mhuge then
		-- Unregistering from inside the frame handler is legal (the dev-sample
		-- dispatcher does exactly this when it goes idle).
		releaseDriverIfIdle()
	end
end

local function ensureDriver()
	if AceTimer._driver then return end
	AceTimer._driver = true
	common.RegisterFrameHandler(onUpdate, false)
end

---------------------------------------------------------------------- scheduling
local function newTimer(self, looping, func, delay, ...)
	if type(func) ~= "function" and type(func) ~= "string" then
		AceCore.errorf("ScheduleTimer: 'callback' must be a function or method name.")
	end
	delay = tonumber(delay) or 0
	if delay < MIN_DELAY then delay = MIN_DELAY end

	AceTimer.nextId = AceTimer.nextId + 1
	local handle = AceTimer.nextId
	local ms = delay * 1000

	if not looping then
		-- Engine-scheduled one-shot: no frame driver involved. The record is
		-- removed BEFORE the callback runs — the engine recycles call refs, so
		-- a late CancelTimer must never reach CancelDelayedCall with a consumed
		-- ref (it could cancel a stranger's pending call).
		local timer = {
			object = self, func = func,
			ends = now() + ms,
			args = { ... }, argn = select("#", ...),
			handle = handle,
		}
		local function fire()
			oneShots[handle] = nil
			fireTimer(timer)
		end
		oneShots[handle] = timer
		timer.ref = common.DelayedCall(mfloor(ms + 0.5), fire)
		return handle
	end

	local ends = now() + ms
	activeTimers[handle] = {
		object = self, func = func, looping = true,
		delay = ms, ends = ends,
		args = { ... }, argn = select("#", ...),
		handle = handle,
	}
	if ends < nextWheelEnds then nextWheelEnds = ends end
	ensureDriver()
	return handle
end

function AceTimer.ScheduleTimer(self, func, delay, ...)
	return newTimer(self, false, func, delay, ...)
end

function AceTimer.ScheduleRepeatingTimer(self, func, delay, ...)
	return newTimer(self, true, func, delay, ...)
end

function AceTimer.CancelTimer(self, handle)
	local timer = handle and activeTimers[handle]
	if timer then
		timer.cancelled = true
		activeTimers[handle] = nil
		releaseDriverIfIdle()
		return true
	end
	local shot = handle and oneShots[handle]
	if shot then
		oneShots[handle] = nil
		common.CancelDelayedCall(shot.ref)
		return true
	end
	return false
end

function AceTimer.CancelAllTimers(self)
	for handle, timer in pairs(activeTimers) do
		if timer.object == self then
			timer.cancelled = true
			activeTimers[handle] = nil
		end
	end
	for handle, shot in pairs(oneShots) do
		if shot.object == self then
			oneShots[handle] = nil
			common.CancelDelayedCall(shot.ref)
		end
	end
	releaseDriverIfIdle()
end

function AceTimer.TimeLeft(self, handle)
	local timer = handle and (activeTimers[handle] or oneShots[handle])
	if not timer then return 0 end
	local left = (timer.ends - now()) / 1000
	return left > 0 and left or 0
end

------------------------------------------------------------------ frame callbacks
-- Direct per-frame subscription: fn(elapsedMs, timeMs) with the engine's own
-- arguments, no timer-wheel bookkeeping in between. This is how a consumer's
-- OnFrame should ride the shared driver (the engine allows one frame handler
-- per addon and this library's driver is it).
function AceTimer.RegisterFrameCallback(self, fn)
	if type(fn) ~= "function" then
		AceCore.errorf("RegisterFrameCallback: 'fn' must be a function.")
	end
	frameCallbacks[fn] = true
	ensureDriver()
end

function AceTimer.UnregisterFrameCallback(self, fn)
	frameCallbacks[fn] = nil
	releaseDriverIfIdle()
end

------------------------------------------------------------------------- embedding
local mixins = {
	"ScheduleTimer", "ScheduleRepeatingTimer", "CancelTimer", "CancelAllTimers",
	"TimeLeft", "RegisterFrameCallback", "UnregisterFrameCallback",
}
function AceTimer:Embed(target)
	AceTimer.embeds[target] = true
	for i = 1, #mixins do
		target[mixins[i]] = AceTimer[mixins[i]]
	end
	return target
end

-- re-embed existing consumers on library upgrade
for target in pairs(AceTimer.embeds) do AceTimer:Embed(target) end

return AceTimer
