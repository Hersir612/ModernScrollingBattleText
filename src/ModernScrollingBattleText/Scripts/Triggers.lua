-- SPDX-License-Identifier: GPL-3.0-or-later
--------------------------------------------------------------------------------
-- Triggers.lua — пользовательские триггеры. Порт MSBTTriggers.lua (подмножество).
--
-- Триггер = "когда событие E + все условия + нет исключений -> показать строку".
-- DSL: mainEvents = "EVENT{field;;op;;value;;...}"; exceptions = "field;;op;;value;;...".
-- Фаза 2: события SPELL_AURA_APPLIED/REMOVED (из parserEvent aura), SPELL_CAST_
-- SUCCESS (cast), UNIT_HEALTH (порог, EVENT_OBJECT_HEALTH_CHANGED, edge-triggered).
-- Исключения: buffActive/buffInactive (object.GetBuffBySysName), recentlyFired.
-- Условия на таланты/стойки/зоны WoW не поддержаны (игнор, не исключают).
--------------------------------------------------------------------------------

local module = {}
MikSBT.Triggers = module

local Profiles   = MikSBT.Profiles
local Animations = MikSBT.Animations
local SplitString = MikSBT.SplitString

module.triggerSuppressions = {} -- skillName -> true (читает Main)

local categorized = {}    -- eventName -> { { conds, ts }, ... }
local exceptionsByTs = {} -- ts -> { {field,op,value}, ... }
local firedTimes = {}     -- ts -> lastMs
local lastHealthPct = {}  -- objectId -> pct
local healthData = {}     -- переиспользуемая таблица условий для onHealth

local testFuncs = {
	eq   = function(a, v) return tostring(a) == tostring(v) end,
	ne   = function(a, v) return tostring(a) ~= tostring(v) end,
	like = function(a, v) return a ~= nil and string.find(tostring(a), tostring(v), 1, true) ~= nil end,
	lt   = function(a, v) return (tonumber(a) or 0) < (tonumber(v) or 0) end,
	gt   = function(a, v) return (tonumber(a) or 0) > (tonumber(v) or 0) end,
}

--------------------------------------------------------------------------------
-- Разбор DSL
--------------------------------------------------------------------------------

local function parseTriplets(str)
	local out = {}
	if not str or str == "" then return out end
	local parts = {}
	SplitString(str, ";;", parts)
	for i = 1, #parts - 2, 3 do
		out[#out + 1] = { field = parts[i], op = parts[i + 1], value = parts[i + 2] }
	end
	return out
end

local function parseMainEvents(str)
	local ev, body = str:match("^%s*([%w_]+)%s*{(.*)}%s*$")
	if not ev then ev = str:match("^%s*([%w_]+)%s*$"); body = "" end
	return ev, parseTriplets(body)
end

--------------------------------------------------------------------------------
-- Категоризация (на смену профиля)
--------------------------------------------------------------------------------

local function UpdateTriggers()
	categorized = {}
	exceptionsByTs = {}
	module.triggerSuppressions = {}
	-- firedTimes ключуется таблицей настроек триггера, а SetOption пересоздаёт её
	-- (differential-каскад) — без прополки записи от исчезнувших таблиц оседали
	-- навсегда. Живые отметки сохраняем: иначе правка одного триггера сбрасывала
	-- recentlyFired у всех остальных.
	local live = {}
	local cp = Profiles.currentProfile
	if not cp or not cp.triggers then
		for ts in pairs(firedTimes) do firedTimes[ts] = nil end
		return
	end
	-- ключи мастера и профиля вместе: pairs по разностной таблице видит только
	-- триггеры, которые профиль переопределил, и терял все остальные встроенные
	for _, key in ipairs(Profiles.MergedKeys("triggers")) do
		local ts = cp.triggers[key]
		live[ts] = true
		if not ts.disabled and ts.mainEvents then
			local ev, conds = parseMainEvents(ts.mainEvents)
			if ev then
				categorized[ev] = categorized[ev] or {}
				categorized[ev][#categorized[ev] + 1] = { conds = conds, ts = ts }
				exceptionsByTs[ts] = parseTriplets(ts.exceptions or "")
				for _, c in ipairs(conds) do
					if c.field == "skillName" and c.op == "eq" then
						module.triggerSuppressions[c.value] = true
					end
				end
			end
		end
	end
	for ts in pairs(firedTimes) do
		if not live[ts] then firedTimes[ts] = nil end
	end
end

--------------------------------------------------------------------------------
-- Вычисление условий / исключений
--------------------------------------------------------------------------------

local function evalConds(conds, data)
	for _, c in ipairs(conds) do
		local f = testFuncs[c.op]
		if not f then return false end
		if c.field == "threshold" then
			local cur, prev = data.currentPercentage, data.lastPercentage
			if not (f(cur, c.value) and not f(prev, c.value)) then return false end
		else
			if not f(data[c.field], c.value) then return false end
		end
	end
	return true
end

local function evalExceptions(ts)
	local ex = exceptionsByTs[ts]
	if not ex then return false end
	for _, c in ipairs(ex) do
		if c.field == "buffActive" then
			if MikSBT.avatarId and object.GetBuffBySysName(MikSBT.avatarId, c.value) then return true end
		elseif c.field == "buffInactive" then
			if MikSBT.avatarId and not object.GetBuffBySysName(MikSBT.avatarId, c.value) then return true end
		elseif c.field == "recentlyFired" then
			local t = firedTimes[ts]
			if t then
				local secs = (common.GetAbsTimeMs() - t) / 1000
				if (testFuncs[c.op] or testFuncs.lt)(secs, c.value) then return true end
			end
		end
		-- прочие условия (talents/stance/zone) не поддержаны — не исключаем
	end
	return false
end

--------------------------------------------------------------------------------
-- Показ
--------------------------------------------------------------------------------

local function subTok(message, pat, value)
	value = tostring(value == nil and "" or value):gsub("%%", "%%%%")
	return (message:gsub(pat, value))
end

local function fire(ts, data)
	if evalExceptions(ts) then return end
	if not Animations.IsScrollAreaActive(ts.scrollArea) then return end
	firedTimes[ts] = common.GetAbsTimeMs()
	local msg = ts.message or ""
	msg = subTok(msg, "%%n", data.sourceName)
	msg = subTok(msg, "%%r", data.recipientName)
	msg = subTok(msg, "%%e", data.skillName)
	msg = subTok(msg, "%%sl", data.skillName)
	msg = subTok(msg, "%%s", data.skillName)
	msg = subTok(msg, "%%a", data.amount)
	Animations.DisplayEvent(ts, msg)
end

--------------------------------------------------------------------------------
-- Источники событий
--------------------------------------------------------------------------------

-- Боевые триггеры через parserEvent (Triggers подписан как handler парсера).
local function onParserEvent(pe)
	local evName
	if pe.eventType == "aura" then
		evName = pe.isFade and "SPELL_AURA_REMOVED" or "SPELL_AURA_APPLIED"
	elseif pe.eventType == "cast" then
		evName = "SPELL_CAST_SUCCESS"
	else
		return
	end
	local list = categorized[evName]
	if not list then return end
	for _, entry in ipairs(list) do
		if evalConds(entry.conds, pe) then fire(entry.ts, pe) end
	end
end

local function healthPct(id)
	-- объект мог деспавниться между событием и чтением -> GetHealthInfo бросит
	if not id or not object.IsExist(id) then return nil end
	local info = object.GetHealthInfo(id)
	if type(info) ~= "table" then return nil end
	if type(info.valuePercents) == "number" then return info.valuePercents end
	if type(info.value) == "number" and type(info.limit) == "number" and info.limit > 0 then
		return info.value / info.limit * 100
	end
	return nil
end

-- EVENT_OBJECT_HEALTH_CHANGED: id, healthDelta, healthLimitDelta, healthPercentsDelta
local function onHealth(params)
	if not params then return end
	local id = params.id
	if id ~= MikSBT.avatarId then return end -- Фаза 2: пороги на игроке
	local list = categorized["UNIT_HEALTH"]
	if not list then return end
	local pct = healthPct(id)
	if not pct then return end
	local prev = lastHealthPct[id] or 100
	lastHealthPct[id] = pct
	-- Таблица условий переиспользуется: она живёт только на время проверки, её
	-- никто не удерживает после fire, а изменение здоровья — событие частое.
	healthData.unitID = "player"
	healthData.currentPercentage = pct
	healthData.lastPercentage = prev
	for _, entry in ipairs(list) do
		if evalConds(entry.conds, healthData) then fire(entry.ts, healthData) end
	end
end

--------------------------------------------------------------------------------
-- Enable
--------------------------------------------------------------------------------

local enabled = false
-- Проценты здоровья ключуются id объекта и живут ровно до смены мира вокруг
-- аватара: после релога или переноса тот же id — уже другой юнит, и первый
-- порог считался бы от чужого процента.
local function ResetUnitState()
	for id in pairs(lastHealthPct) do lastHealthPct[id] = nil end
	for ts in pairs(firedTimes) do firedTimes[ts] = nil end
end

local function Enable()
	UpdateTriggers()
	if not enabled then
		enabled = true
		MikSBT.Parser.RegisterHandler(onParserEvent)
		-- здоровье — персональное событие: без фильтра по id клиент шлёт его
		-- только для объектов, которые включил кто-то другой
		MikSBT.Subscriptions.AddRole({ event = "EVENT_OBJECT_HEALTH_CHANGED", field = "id",
			personal = true, handler = onHealth })
		common.RegisterEventHandler(ResetUnitState, "EVENT_AVATAR_CREATED")
	end
end

module.Enable = Enable
module.UpdateTriggers = UpdateTriggers
