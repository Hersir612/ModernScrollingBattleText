--------------------------------------------------------------------------------
-- AceBucket-3.0 (Allods port)
--
-- Batches a flood of events into one throttled callback. Verbatim in spirit over
-- AceEvent + AceTimer. The WoW "arg1" key becomes `params.objectId` (the Allods
-- analog), so the callback receives a count table like { [objectId]=2, ... }.
-- Ideal for collapsing the 15 EVENT_GROUP_*/EVENT_RAID_* registrations into one.
--------------------------------------------------------------------------------

local MAJOR, MINOR = "AceBucket-3.0", 2
local AceBucket = LibStub:NewLibrary(MAJOR, MINOR)
if not AceBucket then return end

local AceEvent = LibStub("AceEvent-3.0")
local AceTimer = LibStub("AceTimer-3.0")
local AceCore = LibStub("AceCore-3.0")
local twipe = AceCore.twipe
local type, pairs, ipairs, next, tonumber = type, pairs, ipairs, next, tonumber
local setmetatable = setmetatable

AceBucket.buckets = AceBucket.buckets or {}
AceBucket.embeds = AceBucket.embeds or {}

-- bucket methods (resolved via metatable on each bucket object) -----------------
local bucketProto = {}
bucketProto.__index = bucketProto

function bucketProto:BucketEventHandler(_event, params)
	local key
	if type(params) == "table" then key = params.objectId end
	if key == nil then key = true end
	self.received[key] = (self.received[key] or 0) + 1
	if not self.timer then
		self.timer = AceTimer.ScheduleTimer(self, "FireBucket", self.interval)
	end
end

function bucketProto:FireBucket()
	self.timer = nil
	local received = self.received
	if next(received) then
		-- Hand off the batch before calling out. Reentrant events belong
		-- to the next interval, even when this callback aborts.
		self.received, self.spare = self.spare or {}, nil
		self.callback(received)
		twipe(received)
		self.spare = received
	end
end

------------------------------------------------------------------- construction
local function newBucket(owner, kind, event, interval, callback)
	if type(callback) == "string" then
		local method = callback
		callback = function(units)
			local m = owner and owner[method]
			if type(m) == "function" then m(owner, units) end
		end
	elseif type(callback) ~= "function" then
		AceCore.errorf("RegisterBucket: 'callback' must be a function or method name.")
	end

	local bucket = setmetatable({}, bucketProto)
	bucket.owner = owner
	bucket.callback = callback
	bucket.interval = tonumber(interval) or 0.1
	bucket.received = {}

	local regName = (kind == "message") and "RegisterMessage" or "RegisterEvent"
	if type(event) == "table" then
		for _, e in ipairs(event) do AceEvent[regName](bucket, e, "BucketEventHandler") end
	else
		AceEvent[regName](bucket, event, "BucketEventHandler")
	end

	AceBucket.buckets[bucket] = true
	return bucket
end

function AceBucket.RegisterBucketEvent(self, event, interval, callback)
	return newBucket(self, "event", event, interval, callback)
end

function AceBucket.RegisterBucketMessage(self, message, interval, callback)
	return newBucket(self, "message", message, interval, callback)
end

function AceBucket.UnregisterBucket(self, handle)
	local bucket = handle
	if not bucket or not AceBucket.buckets[bucket] then return end
	AceEvent.UnregisterAllEvents(bucket)
	AceEvent.UnregisterAllMessages(bucket)
	if bucket.timer then
		AceTimer.CancelTimer(bucket, bucket.timer)
		bucket.timer = nil
	end
	AceBucket.buckets[bucket] = nil
	bucket.owner, bucket.callback = nil, nil
	twipe(bucket.received)
end

function AceBucket.UnregisterAllBuckets(self)
	for bucket in pairs(AceBucket.buckets) do
		if bucket.owner == self then
			AceBucket.UnregisterBucket(self, bucket)
		end
	end
end

------------------------------------------------------------------------- embedding
local mixins = { "RegisterBucketEvent", "RegisterBucketMessage", "UnregisterBucket", "UnregisterAllBuckets" }
function AceBucket:Embed(target)
	for i = 1, #mixins do target[mixins[i]] = self[mixins[i]] end
	self.embeds[target] = true
	return target
end

for target in pairs(AceBucket.embeds) do AceBucket:Embed(target) end

return AceBucket
