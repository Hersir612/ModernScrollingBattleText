-- SPDX-License-Identifier: GPL-3.0-or-later
--------------------------------------------------------------------------------
-- Main.lua — контроллер. Порт MSBTMain.lua.
-- parserEvent -> eventTypeString -> currentProfile.events[key] -> FormatEvent ->
-- Animations.DisplayEvent. Плюс простой merge (флуш 0.3с) и ресурсы (rage/mana).
--
-- Allods-адаптация: FormatEvent выдаёт ПЛОСКИЙ текст (инлайновые |cFFrrggbb WoW
-- не рендерятся); цвет всего сообщения берётся из eventSettings (Animations).
--------------------------------------------------------------------------------

local module = {}
MikSBT.Main = module

local MSBTProfiles  = MikSBT.Profiles
local MSBTParser    = MikSBT.Parser
local MSBTAnimations = MikSBT.Animations
local ShortenNumber = MikSBT.ShortenNumber
local FormatLargeNumber = MikSBT.FormatLargeNumber

local MERGE_DELAY_MS = 300

--------------------------------------------------------------------------------
-- Форматирование (токены), плоский текст
--------------------------------------------------------------------------------

local function subToken(message, tokenPattern, value)
	value = tostring(value == nil and "" or value)
	value = value:gsub("%%", "%%%%")
	return (message:gsub(tokenPattern, value))
end

-- Число в том виде, в каком его показывают: сокращение или разряды.
local function formatAmount(cp, value)
	if cp.shortenNumbers then return ShortenNumber(value, cp.shortenNumberPrecision) end
	if cp.groupNumbers then return FormatLargeNumber(value) end
	return value
end

-- Хвост частичных эффектов: «(180 resisted)», «(вскользь)» и т.п. Порт
-- MSBTMain.FormatPartialEffects с поправкой на боевую модель Allods: величины
-- приходят числами в самом событии урона, а красить хвост отдельным цветом
-- нельзя — строку красит один цвет целиком (WidgetTextView).
--
-- Читаем настройки через `and`: записи можно удалить из мастер-профиля, и
-- прямая индексация cp.absorb.disabled уронила бы показ.
local function FormatPartialEffects(cp, absorbAmount, blockAmount, resistAmount, parryAmount, isGlancing)
	local text = ""

	local settings, amount
	if absorbAmount then settings, amount = cp.absorb, absorbAmount
	elseif blockAmount then settings, amount = cp.block, blockAmount
	elseif resistAmount then settings, amount = cp.resist, resistAmount
	elseif parryAmount then settings, amount = cp.parry, parryAmount
	end
	local trailer = settings and not settings.disabled and settings.trailer
	if trailer then
		text = text .. (trailer:gsub("%%a", tostring(formatAmount(cp, amount))))
	end

	if isGlancing then
		local gs = cp.glancing
		local gt = gs and not gs.disabled and gs.trailer
		if gt then text = text .. gt end
	end

	if text == "" then return nil end
	return text
end

local function FormatEvent(message, amount, damageType, overhealAmount, powerType, name, combatArea, effectName, partialEffects, mergeTrailer, targetGUID)
	local cp = MSBTProfiles.currentProfile
	local checkParens

	if amount and string.find(message, "%a", 1, true) then
		local partialAmount = ""
		local overhealSettings = cp.overheal
		if overhealAmount and overhealAmount > 0
			and overhealSettings and not overhealSettings.disabled then
			local pa = formatAmount(cp, overhealAmount)
			partialAmount = (overhealSettings.trailer or ""):gsub("%%a", tostring(pa))
		end
		local fa = amount
		if cp.shortenNumbers then fa = ShortenNumber(fa, cp.shortenNumberPrecision)
		elseif cp.groupNumbers then fa = FormatLargeNumber(fa) end
		-- target-HP %: только для исходящего урона (передан targetGUID). Цель могла
		-- умереть/деспавниться к моменту мерж-флаша (~300мс) -> GetHealthInfo
		-- залогирует "object not found" + errorCounter. Сначала IsExist (нефатально).
		local percentText = ""
		if targetGUID and amount > 0 and object.IsExist(targetGUID) then
			local info = object.GetHealthInfo(targetGUID)
			if type(info) == "table" and type(info.limit) == "number" and info.limit > 0 then
				local pct = amount / info.limit * 100
				if pct >= 0.1 then percentText = string.format(" (%.1f%%)", math.floor(pct * 10) / 10) end
			end
		end
		message = subToken(message, "%%a", tostring(fa) .. partialAmount .. percentText)
	end

	if powerType and string.find(message, "%p", 1, true) then
		message = subToken(message, "%%p", tostring(powerType))
	end

	-- Имя целиком. Оригинал срезал всё после первого дефиса — это имя игрового
	-- мира в WoW («Name-Realm»), а в Allods дефис бывает частью имени моба.
	if name and string.find(message, "%n", 1, true) then
		message = subToken(message, "%%n", name)
	else
		message = subToken(message, "%%n", "")
		checkParens = true
	end

	-- Подстановка имени способности действует на %e и %s. Сообщения по
	-- умолчанию у порта написаны на %e, и пока подстановка касалась одного %s,
	-- она не срабатывала ни в одном из них. Подавление и ключ мержа по-прежнему
	-- идут по исходному имени.
	local skill = effectName
	local area = combatArea and cp.scrollAreas[combatArea]
	-- Скрываем только подпись боевого события. Ключ мержа, иконка и имена аур сохраняются.
	if combatArea and (cp.skillNamesDisabled or (area and area.skillNamesDisabled)) then
		skill = nil
		checkParens = true
	elseif effectName and cp.abilitySubstitutions and cp.abilitySubstitutions[effectName] then
		skill = cp.abilitySubstitutions[effectName]
	end

	-- Имя не разрешилось — токен уходит пустым, а не остаётся в строке буквой.
	if string.find(message, "%e", 1, true) then
		message = subToken(message, "%%e", skill)
	end

	if string.find(message, "%s", 1, true) then
		message = subToken(message, "%%sl", skill)
		message = subToken(message, "%%s", skill)
	end

	if checkParens then
		message = message:gsub("%(%)", ""):gsub("%[%]", ""):gsub("%<%>", "")
	end

	if damageType and string.find(message, "%t", 1, true) then
		-- Локализованное имя школы, а не внутренний ключ: SCHOOL_FIRE -> «Огонь».
		-- Фолбэк на сам ключ, если строки нет (прокси отдаёт "?KEY?").
		local schoolName = L["SCHOOL_" .. string.upper(tostring(damageType))]
		if type(schoolName) ~= "string" or schoolName:sub(1, 1) == "?" then
			schoolName = tostring(damageType)
		end
		message = subToken(message, "%%t", schoolName)
	end

	-- пустой токен на краю оставлял бы висящий пробел («%e +%a» без имени)
	message = message:gsub("^%s+", ""):gsub("%s+$", "")

	if partialEffects then message = message .. partialEffects end
	if mergeTrailer then message = message .. mergeTrailer end
	return message
end

--------------------------------------------------------------------------------
-- Классификация
--------------------------------------------------------------------------------

local function GetInOutEventData(pe)
	if pe.recipientUnit == "player" then return "INCOMING", pe.sourceName
	elseif pe.sourceUnit == "player" then return "OUTGOING", pe.recipientName
	elseif pe.recipientUnit == "pet" then return "PET_INCOMING", pe.sourceName
	elseif pe.sourceUnit == "pet" then return "PET_OUTGOING", pe.recipientName end
	return nil
end

local function DamageHandler(pe)
	local prefix, affectedName = GetInOutEventData(pe)
	if not prefix then return end
	local s = prefix
	local hasSkill = pe.skillID or pe.skillName
	if hasSkill then s = s .. "_SPELL" end
	-- DoT-ключи есть только у способностей (*_SPELL_DOT), как в оригинале. Тик
	-- без имени остаётся обычным уроном, а не уходит в несуществующий *_DOT.
	if pe.isDoT and hasSkill then s = s .. "_DOT"
	elseif pe.isDamageShield then s = s .. "_DAMAGE_SHIELD"
	else s = s .. "_DAMAGE" end
	return s, pe.skillName, affectedName, nil, true
end

local function HealHandler(pe)
	local prefix, affectedName = GetInOutEventData(pe)
	if not prefix then return end
	if (pe.amount or 0) <= 0 then
		local cp = MSBTProfiles.currentProfile
		if not cp.overheal or cp.overheal.disabled or (pe.isHoT and cp.hideFullHoTOverheals) then
			return
		end
	end
	-- self-heal: сравниваем GUID'ы, а не имена — два одноимённых объекта (двое
	-- одинаковых мобов, тёзки в группе) давали ложный SELF_*. Имена остаются
	-- фолбэком на случай, если движок не отдал id. SELF — только лечение самого
	-- игрока: питомец, лечащий себя, остаётся PET_INCOMING_*.
	if prefix == "INCOMING" then
		if pe.sourceGUID and pe.recipientGUID then
			if pe.sourceGUID == pe.recipientGUID then prefix = "SELF" end
		elseif pe.sourceName and pe.sourceName == pe.recipientName then
			prefix = "SELF"
		end
	end
	local s = prefix
	-- имя источника лечения (спелл/вампиризм) -> *_SPELL_HEAL (токен %e). Для HoT
	-- не добавляем _SPELL (нет таких ключей). Без имени остаётся *_HEAL.
	if not pe.isHoT and (pe.skillID or pe.skillName) then s = s .. "_SPELL" end
	s = s .. (pe.isHoT and "_HOT" or "_HEAL")
	return s, pe.skillName, affectedName, nil, true
end

local function MissHandler(pe)
	local prefix, affectedName = GetInOutEventData(pe)
	if not prefix then return end
	local s = prefix
	if pe.skillID or pe.skillName then s = s .. "_SPELL" end
	s = s .. "_" .. tostring(pe.missType or "MISS")
	return s, pe.skillName, affectedName, nil, false
end

local function AuraHandler(pe)
	local s = "NOTIFICATION_" .. tostring(pe.auraType or "BUFF")
	if pe.isDose then s = s .. "_STACK"
	elseif pe.isFade then s = s .. "_FADE" end
	return s, pe.skillName, pe.recipientName, nil, false
end

local eventHandlers = {
	damage = DamageHandler,
	heal   = HealHandler,
	miss   = MissHandler,
	aura   = AuraHandler,
}

--------------------------------------------------------------------------------
-- Merge (порт MSBTMain.MergeEvents)
--------------------------------------------------------------------------------

-- События одной способности за окно MERGE_DELAY_MS сливаются в одну строку —
-- через РАЗНЫЕ цели, как в оригинале: массовый хил по группе или AoE по пачке
-- мобов дают одну сумму, а имя цели становится «Несколько». Без способности
-- (удар оружием) сливается только то, что пришло от одного и того же юнита.
-- Криты сливаются с обычными ударами той же способности: ключ пачки — тип
-- события БЕЗ _CRIT, число критов уходит в трейлер. Раньше ключ включал и
-- _CRIT, и имя цели — лечение по группе и тики не складывались вовсе.
local mergeBuffer = {}
local mergeTimerMs = 0
local mergePending = false
local nextEarlyMergeAt
local mergeSeq = 0
-- Кадровый обработчик в Allods ограничен 3 мс. Один показ RollList-строки тянет
-- сдвиг всей стопки (re-issue PlayMoveEffect), поэтому слить пачку мержей за один
-- кадр = таймаут. Льём не более N за кадр; остаток — в следующие кадры.
local MAX_FLUSH_PER_FRAME = 2
-- Часы контроллера: сумма кадровых elapsedMs. На них считаются окна throttle,
-- как и окно мержа, — без отдельного таймера движка.
local clockMs = 0

-- Настройки события для пачки на момент показа. Только криты — крит-ключ
-- (крупный шрифт, липкость); смешанная пачка — обычный, как в оригинале, где
-- isCrit пачки гаснет от первого же не-крита.
local function mergedSettings(cp, r)
	local events = cp.events
	if r.crits == r.count then return events[r.base .. "_CRIT"] or events[r.base] end
	return events[r.base] or events[r.base .. "_CRIT"]
end

local function mergeTrailer(cp, r)
	-- у ресурса хвоста нет: «+45 RAGE» — уже сумма, а не череда ударов
	if r.count < 2 or cp.hideMergeTrailer or r.powerType then return nil end
	if r.crits > 0 then return string.format(L.MERGE_TRAILER_CRITS, r.count, r.crits) end
	return string.format(L.MERGE_TRAILER, r.count)
end

local function flushMerges(maxN, dueBy)
	local cp = MSBTProfiles.currentProfile
	local done = 0
	for k, r in pairs(mergeBuffer) do
		if not dueBy or (r.readyAt and r.readyAt <= dueBy) then
			mergeBuffer[k] = nil
			local es
			if r.eventKey then es = cp.events[r.eventKey] else es = mergedSettings(cp, r) end
			if es and not es.disabled then
				local message = r.message
				if not message then
					local partials = FormatPartialEffects(cp,
						r.absorbAmount, r.blockAmount, r.resistAmount, r.parryAmount, r.isGlancing)
					message = FormatEvent(es.message, r.amount, r.damageType, r.overhealAmount,
						r.powerType, r.name, es.scrollArea, r.effectName, partials, mergeTrailer(cp, r), r.targetGUID)
				end
				MSBTAnimations.DisplayEvent(es, message, r.texture, r.damageType)
			end
			done = done + 1
			if done >= maxN then break end
		end
	end
	mergePending = next(mergeBuffer) ~= nil
	return done
end

local function noteEarlyMerge(readyAt)
	if readyAt and (not nextEarlyMergeAt or readyAt < nextEarlyMergeAt) then
		nextEarlyMergeAt = readyAt
	end
end

local function mergeKey(base, area, effectName, affectedName)
	if effectName then return base .. "|" .. area .. "|" .. effectName end
	if affectedName then return base .. "|" .. area .. "||" .. affectedName end
	-- ни способности, ни имени: сливать не с чем (как в оригинале)
	mergeSeq = mergeSeq + 1
	return "#" .. mergeSeq
end

-- Добавить событие в запись пачки bucket[mk], создав её при первом событии.
-- Одна и та же запись служит окну мержа и окну throttle.
local function accumulate(bucket, mk, base, pe, effectName, affectedName)
	local tgt = (pe.sourceUnit == "player" and pe.eventType == "damage") and pe.recipientGUID or nil
	local r = bucket[mk]
	if not r then
		r = { base = base, amount = 0, overhealAmount = 0, texture = pe.texture,
			damageType = pe.damageType, name = affectedName, effectName = effectName,
			count = 0, crits = 0, targetGUID = tgt, powerType = pe.powerType }
		bucket[mk] = r
	else
		-- разные цели: одно имя на всю пачку и без процента от здоровья цели
		if r.name ~= affectedName then r.name = L.MSG_MULTIPLE_TARGETS end
		if r.targetGUID ~= tgt then r.targetGUID = nil end
		if r.damageType ~= pe.damageType then r.damageType = nil end
	end
	if pe.isCrit then r.crits = r.crits + 1 end
	r.amount = r.amount + (pe.amount or 0)
	if pe.overhealAmount then r.overhealAmount = r.overhealAmount + pe.overhealAmount end
	-- Частичные эффекты суммируются по пачке; nil остаётся nil, чтобы «эффекта
	-- не было» и «эффект на ноль» не слиплись.
	if pe.absorbAmount then r.absorbAmount = (r.absorbAmount or 0) + pe.absorbAmount end
	if pe.blockAmount  then r.blockAmount  = (r.blockAmount  or 0) + pe.blockAmount  end
	if pe.resistAmount then r.resistAmount = (r.resistAmount or 0) + pe.resistAmount end
	if pe.parryAmount  then r.parryAmount  = (r.parryAmount  or 0) + pe.parryAmount  end
	if pe.isGlancing then r.isGlancing = true end
	r.count = r.count + 1
	return r
end

--------------------------------------------------------------------------------
-- Throttle (порт MSBTMain: throttledAbilities + OnUpdateThrottleFrame)
--------------------------------------------------------------------------------

-- Тики DoT/HoT, прирост ресурса и способности из throttleList копятся окном.
-- Первое событие проходит сразу и открывает окно; всё, что пришло, пока окно
-- открыто, ждёт и выходит одной строкой, когда окно закроется. Если прошлое
-- событие было ближе длительности окна, ждёт и первое — идущий DoT так и
-- остаётся одной строкой раз в окно. Длительности в профиле — секунды.
local THROTTLE_UPDATE_MS = 500   -- шаг проверки окон, как в оригинале
local THROTTLE_MAX = 256
local throttled = {}             -- ключ -> { window = мс, last = мс, held = { mk -> запись } }
local throttledCount = 0
local throttleTickMs = 0
local throttlePending = false

local function throttleDurationMs(cp, pe, effectName)
	local d = cp.throttleList and cp.throttleList[effectName]
	if not d then
		if pe.isDoT then d = cp.dotThrottleDuration
		elseif pe.isHoT then d = cp.hotThrottleDuration end
	end
	d = tonumber(d)
	if d and d > 0 then return d * 1000 end
	return nil
end

-- Удержать событие в окне ключа tkey. true — событие задержано, показывать
-- сейчас не нужно; false — открыло окно и идёт дальше в мерж.
local function throttleHold(tkey, durMs, mk, base, pe, effectName, affectedName)
	local ta = throttled[tkey]
	if not ta then
		-- в ключе имя способности, и их набирается сколько угодно за сессию:
		-- у потолка выкидываем записи с закрытым окном (им нечего показывать)
		if throttledCount >= THROTTLE_MAX then
			for k, t in pairs(throttled) do
				if t.window <= 0 then throttled[k] = nil; throttledCount = throttledCount - 1 end
			end
		end
		ta = { window = 0, last = -math.huge, held = {} }
		throttled[tkey] = ta
		throttledCount = throttledCount + 1
	end
	if ta.window <= 0 then
		ta.window = durMs
		throttlePending = true
		if clockMs - ta.last >= durMs then return false end
	end
	ta.last = clockMs
	accumulate(ta.held, mk, base, pe, effectName, affectedName)
	return true
end

-- Закрывшиеся окна отдают накопленное в мерж: там оно покажется с тем же
-- бюджетом кадра, что и всё остальное.
local function advanceThrottle(dt)
	throttleTickMs = throttleTickMs + dt
	if throttleTickMs < THROTTLE_UPDATE_MS then return end
	local step = throttleTickMs
	throttleTickMs = 0
	local open = false
	for _, ta in pairs(throttled) do
		if ta.window > 0 then
			ta.window = ta.window - step
			if ta.window <= 0 then
				for mk, r in pairs(ta.held) do
					ta.held[mk] = nil
					mergeSeq = mergeSeq + 1
					mergeBuffer["T" .. mergeSeq .. "|" .. mk] = r
					mergePending = true
				end
			else
				open = true
			end
		end
	end
	throttlePending = open
end

local function queueMerge(cp, base, eventSettings, pe, effectName, affectedName, readyAt)
	local mk = mergeKey(base, tostring(eventSettings.scrollArea), effectName, affectedName)
	local durMs = effectName and throttleDurationMs(cp, pe, effectName)
	-- Окно — на ключ мержа (тип события, зона, способность), а не на голое имя,
	-- как в оригинале: иначе свой исходящий DoT держал первый тик такого же
	-- входящего, а тик питомца — тик хозяина.
	if durMs and throttleHold(mk, durMs, mk, base, pe, effectName, affectedName) then return end
	local r = accumulate(mergeBuffer, mk, base, pe, effectName, affectedName)
	-- Время ожидания источника входит в окно мержа этой пачки.
	if readyAt and (not r.readyAt or readyAt < r.readyAt) then
		r.readyAt = readyAt
		noteEarlyMerge(readyAt)
	end
	mergePending = true
end

--------------------------------------------------------------------------------
-- Главный обработчик parserEvent
--------------------------------------------------------------------------------

local function ParserEventsHandler(pe, readyAt)
	local handler = eventHandlers[pe.eventType]
	if not handler then return end
	local eventTypeString, effectName, affectedName, _, mergeEligible = handler(pe)
	if not eventTypeString then return end

	local cp = MSBTProfiles.currentProfile

	-- подавление триггерами (ауру, покрытую триггером, не дублируем)
	if effectName and MikSBT.Triggers and MikSBT.Triggers.triggerSuppressions[effectName] then return end
	-- подавление по имени способности
	if effectName and cp.abilitySuppressions and cp.abilitySuppressions[effectName] then return end

	local key = eventTypeString
	if pe.isCrit then key = eventTypeString .. "_CRIT" end
	local eventSettings = cp.events[key]
	if not eventSettings and pe.isCrit then
		key = eventTypeString
		eventSettings = cp.events[key]
	end
	if not eventSettings or eventSettings.disabled then return end
	if not MSBTAnimations.IsScrollAreaActive(eventSettings.scrollArea) then return end

	if pe.eventType == "damage" and (pe.amount or 0) < (cp.damageThreshold or 0) then return end
	if pe.eventType == "heal"   and (pe.amount or 0) < (cp.healThreshold or 0) then return end

	if mergeEligible and not (effectName and cp.mergeExclusions and cp.mergeExclusions[effectName]) then
		queueMerge(cp, eventTypeString, eventSettings, pe, effectName, affectedName, readyAt)
	else
		local tgt = (pe.sourceUnit == "player" and pe.eventType == "damage") and pe.recipientGUID or nil
		local partials = FormatPartialEffects(cp, pe.absorbAmount, pe.blockAmount,
			pe.resistAmount, pe.parryAmount, pe.isGlancing)
		local message = FormatEvent(eventSettings.message, pe.amount, pe.damageType,
			pe.overhealAmount, pe.powerType, affectedName, pe.eventType ~= "aura" and eventSettings.scrollArea,
			effectName, partials, nil, tgt)
		if readyAt then
			-- Поздние промахи и исключения из мержа делят общий бюджет кадра.
			local now = common.GetAbsTimeMs()
			mergeSeq = mergeSeq + 1
			mergeBuffer["#" .. mergeSeq] = {
				eventKey = key, message = message, texture = pe.texture, damageType = pe.damageType, readyAt = now,
			}
			noteEarlyMerge(now)
			mergePending = true
		else
			MSBTAnimations.DisplayEvent(eventSettings, message, pe.texture, pe.damageType)
		end
	end
end

--------------------------------------------------------------------------------
-- Бой: вход/выход
--------------------------------------------------------------------------------

local function OnCombatStatus(params)
	if not params or params.objectId ~= MikSBT.avatarId then return end
	local cp = MSBTProfiles.currentProfile
	local key = params.inCombat and "NOTIFICATION_COMBAT_ENTER" or "NOTIFICATION_COMBAT_LEAVE"
	local es = cp.events[key]
	if es and not es.disabled and MSBTAnimations.IsScrollAreaActive(es.scrollArea) then
		MSBTAnimations.DisplayEvent(es, es.message)
	end
end

--------------------------------------------------------------------------------
-- Ресурсы: rage/mana -> NOTIFICATION_POWER_* (gated showAllPowerGains)
--------------------------------------------------------------------------------

local lastRage
-- Событие ресурса для окна throttle (accumulate читает поля parserEvent).
local powerEvent = {}

local function emitPower(delta, powerType)
	if delta == 0 then return end
	local cp = MSBTProfiles.currentProfile
	-- порог мощности (слайдер General -> Power threshold): раньше настройка
	-- существовала и сохранялась, но её никто не читал.
	if math.abs(delta) < (cp.powerThreshold or 0) then return end
	local key = (delta > 0) and "NOTIFICATION_POWER_GAIN" or "NOTIFICATION_POWER_LOSS"
	local es = cp.events[key]
	if not es or es.disabled then return end
	if not MSBTAnimations.IsScrollAreaActive(es.scrollArea) then return end
	-- Ярость и мана меняются на каждом ударе: без окна это строка на удар.
	local durMs = (tonumber(cp.powerThrottleDuration) or 0) * 1000
	if durMs > 0 then
		powerEvent.amount, powerEvent.powerType = math.abs(delta), powerType
		local mk = key .. "|" .. powerType
		if throttleHold("power|" .. mk, durMs, mk, key, powerEvent, nil, nil) then return end
	end
	local msg = FormatEvent(es.message, math.abs(delta), nil, nil, powerType, nil, nil, nil, nil, nil, nil)
	MSBTAnimations.DisplayEvent(es, msg)
end

local function OnRageChanged(params)
	if not params or params.unitId ~= MikSBT.avatarId then return end
	-- unit.GetRage бросает на несуществующем объекте; avatar.IsExist — нефатальна
	if not avatar.IsExist() then return end
	local cur = unit.GetRage(MikSBT.avatarId)
	if type(cur) ~= "number" then return end
	local prev = lastRage or cur
	-- базу ведём и при выключенном показе: иначе первая дельта после
	-- включения покрывала бы всё время, пока он был выключен
	lastRage = cur
	if not MSBTProfiles.currentProfile.showAllPowerGains then return end
	emitPower(cur - prev, "RAGE")
end

local function OnManaChanged(params)
	if not params or params.id ~= MikSBT.avatarId then return end
	if not MSBTProfiles.currentProfile.showAllPowerGains then return end
	if type(params.manaDelta) == "number" then emitPower(params.manaDelta, "MANA") end
end

--------------------------------------------------------------------------------
-- Тик / Enable
--------------------------------------------------------------------------------

local function Update(elapsedMs, timeMs)
	local dt = elapsedMs or 16
	clockMs = clockMs + dt
	local now = timeMs or common.GetAbsTimeMs()
	MSBTParser.UpdateCombat(now)
	if throttlePending then advanceThrottle(dt) end
	if not mergePending then return end
	mergeTimerMs = mergeTimerMs + dt
	local budget = MAX_FLUSH_PER_FRAME
	if nextEarlyMergeAt and now >= nextEarlyMergeAt then
		budget = budget - flushMerges(budget, now)
		if budget > 0 then
			nextEarlyMergeAt = nil
			for _, r in pairs(mergeBuffer) do noteEarlyMerge(r.readyAt) end
		end
	end
	if mergeTimerMs >= MERGE_DELAY_MS and budget > 0 and mergePending then
		flushMerges(budget)
	end
	if not mergePending then mergeTimerMs, nextEarlyMergeAt = 0, nil end
end

-- Задержанные строки и база ярости относятся к предыдущему аватару.
local function ResetAvatarState()
	lastRage = nil
	mergeBuffer = {}
	mergeTimerMs, mergePending, nextEarlyMergeAt = 0, false, nil
	throttled = {}
	throttledCount = 0
	throttleTickMs = 0
	throttlePending = false
end

local function Enable()
	MSBTParser.RegisterHandler(ParserEventsHandler)
	MSBTParser.Enable()
	common.RegisterEventHandler(ResetAvatarState, "EVENT_AVATAR_CREATED")
	local Subscriptions = MikSBT.Subscriptions
	-- Бой и ярость — обычные события, но без фильтра это поток по всем объектам
	-- вокруг (каждый моб, входящий в бой): фильтр переносит отсев на сторону C.
	Subscriptions.AddRole({ event = "EVENT_OBJECT_COMBAT_STATUS_CHANGED", field = "objectId",
		personal = false, handler = OnCombatStatus })
	Subscriptions.AddRole({ event = "EVENT_UNIT_RAGE_CHANGED", field = "unitId",
		personal = false, handler = OnRageChanged })
	-- Since client 18.0 mana is a personal event: the client forms it only for
	-- objects with an enabled pair, and the registration filtered by id enables
	-- that pair (registerPersonal=true).
	Subscriptions.AddRole({ event = "EVENT_OBJECT_MANA_CHANGED", field = "id",
		personal = true, handler = OnManaChanged })
end

module.Enable = Enable
module.Update = Update
module.FormatEvent = FormatEvent
