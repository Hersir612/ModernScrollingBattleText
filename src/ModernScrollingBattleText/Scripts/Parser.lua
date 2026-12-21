-- SPDX-License-Identifier: GPL-3.0-or-later
--------------------------------------------------------------------------------
-- Parser.lua — входной слой. Полная замена WoW combat-log (D6): синтез
-- нормализованного parserEvent из дискретных событий Allods и push в handler'ы.
--
-- Сохраняется КОНТРАКТ schema parserEvent. Фаза 2: damage / heal /
-- aura(BUFF|DEBUFF, add+removed) / miss(resist|absorb) / cast.
-- Чей юнит (игрок или его питомец) и подписка на них — Subscriptions.lua;
-- участники группы не отслеживаются.
--------------------------------------------------------------------------------

local module = {}
MikSBT.Parser = module

local EraseTable = MikSBT.EraseTable
local Subscriptions = MikSBT.Subscriptions

local parserEvent = {}
local handlers = {}

-- Тип повреждения Allods -> ключ школы в профиле (цвет строки и токен %t).
--
-- Значения приходят в params.sysSubElement строками ENUM_SubElement_... в
-- ВЕРХНЕМ регистре — их ровно десять (см. api/enums/SubElement.md и живой
-- UniverseMeter). Прежняя карта ключевалась выдуманными именами в CamelCase
-- (..._Physical, ..._Water, ..._Divine), поэтому не совпадала никогда: школа
-- урона оставалась nil, и %t не резолвился ни разу.
local DAMAGE_SCHOOL = {
	ENUM_SubElement_PHYSICAL  = "physical",
	ENUM_SubElement_FIRE      = "fire",
	ENUM_SubElement_COLD      = "cold",
	ENUM_SubElement_LIGHTNING = "lightning",
	ENUM_SubElement_HOLY      = "holy",
	ENUM_SubElement_SHADOW    = "shadow",
	ENUM_SubElement_ASTRAL    = "astral",
	ENUM_SubElement_POISON    = "poison",
	ENUM_SubElement_DISEASE   = "disease",
	ENUM_SubElement_ACID      = "acid",
}

--------------------------------------------------------------------------------
-- Обработчики и рассылка
--------------------------------------------------------------------------------

local function RegisterHandler(handler)
	if type(handler) == "function" then handlers[handler] = true end
end

local function UnregisterHandler(handler)
	handlers[handler] = nil
end

local function SendParserEvent(readyAt)
	for handler in pairs(handlers) do
		handler(parserEvent, readyAt)
	end
end

--------------------------------------------------------------------------------
-- Аффилиация / имена: чей юнит — решает Subscriptions (он же на них подписан)
--------------------------------------------------------------------------------

local function unitFor(id, masterId)
	local own = Subscriptions.UnitOf(id)
	if own then return own end
	if masterId ~= nil and masterId == MikSBT.avatarId then return "pet" end
	return nil
end

local function nameFor(id, fallbackWS)
	if fallbackWS ~= nil then return FromWS(fallbackWS) end
	if not id then return nil end
	-- объект мог уже деспавниться (труп/ушёл) -> GetName залогирует "object not
	-- found" и крутит errorCounter. IsExist — нефатальная проверка.
	if object.IsExist and not object.IsExist(id) then return nil end
	local ws = object.GetName(id)
	if ws ~= nil then return FromWS(ws) end
	return nil
end

-- Разрешить имя из WString. Имена баффов/спеллов иногда приходят «ссылкой»
-- (<a href>/<html>/<rs>) — её видимый текст достаётся только через TextView,
-- поэтому делегируем в Animations.ResolveName (scratch-виджет, приём ModernUI).
-- До биндинга виджетов — фолбэк: срезать теги.
local function cleanName(ws)
	if ws == nil then return nil end
	if MikSBT.Animations and MikSBT.Animations.ResolveName then
		return MikSBT.Animations.ResolveName(ws)
	end
	local s = FromWS(ws)
	if type(s) ~= "string" then return nil end
	s = s:gsub("<[^>]+>", ""):gsub("^%s+", ""):gsub("%s+$", "")
	if s == "" then return nil end
	return s
end

-- Иконка из инфо-таблицы: .texture либо .image (как в UniverseMeter).
local function infoIcon(info)
	if type(info) ~= "table" then return nil end
	return info.texture or info.image
end

-- Чистое имя баффа + тип (BUFF/DEBUFF) + иконка из object.GetBuffInfo.
-- Имя через cleanName: .name бывает ссылкой -> резолвим/чистим (иначе raw <a href>).
local function buffInfoFor(buffId, fallbackNameWS)
	-- NB: гейтить object.IsExist НЕЛЬЗЯ — он про интерактивные объекты (игрок,
	-- моб, устройство), а сюда приходит id экземпляра баффа либо ресурса.
	-- На мёртвом экземпляре движок сам вернёт nil (с записью в лог).
	local info = buffId and object.GetBuffInfo(buffId) or nil
	if type(info) == "table" then
		local name  = cleanName(info.name) or cleanName(fallbackNameWS)
		local atype = (info.isPositive ~= nil) and (info.isPositive and "BUFF" or "DEBUFF") or "BUFF"
		return name, atype, infoIcon(info)
	end
	return cleanName(fallbackNameWS), "BUFF", nil
end

-- Кэш резолва «id способности -> имя + иконка».
--
-- Это самая дорогая точка боевого пути: на КАЖДОМ событии шли запрос в движок
-- (GetBuffInfo / GetDescription / GetAbilityInfo) и следом cleanName, а тот
-- гоняет строку через скрытый виджет (SetVal + GetWString + FromWString) и три
-- gsub. Тик DoT'а повторяет это по несколько раз в секунду с одним и тем же id.
--
-- Промахи кэшируем тоже (name = false), иначе неразрешимое имя резолвится
-- бесконечно. Ключи буффов инстансные, поэтому кэш растёт — при переполнении
-- сбрасываем целиком: это дешевле любого учёта возраста и происходит редко.
local actionCache = {}
local actionCacheCount = 0
local ACTION_CACHE_MAX = 512

local function cachedAction(key, resolve)
	local hit = actionCache[key]
	if hit then
		if hit.name == false then return nil, hit.tex end
		return hit.name, hit.tex
	end
	local name, tex = resolve()
	if actionCacheCount >= ACTION_CACHE_MAX then
		actionCache = {}
		actionCacheCount = 0
	end
	actionCache[key] = { name = name or false, tex = tex }
	actionCacheCount = actionCacheCount + 1
	return name, tex
end

local function ResetActionCache()
	actionCache = {}
	actionCacheCount = 0
end

-- Чистое имя действия + id + иконка (по образцу UniverseMeter): имя по
-- spellId/abilityId-инфо, иначе params.ability; иконка .texture|.image, для
-- spellId фолбэк spellLib.GetIcon. Возвращает name(string|nil), id, texture.
local function actionNameAndIcon(params)
	-- buffId первым (как UM): урон от DoT/дебаффа несёт buffId с иконкой
	if params.buffId then
		local name, tex = cachedAction("b" .. tostring(params.buffId), function()
			local b = object.GetBuffInfo(params.buffId)  -- id баффа не интерактивный объект: без IsExist
			return (type(b) == "table" and cleanName(b.name)) or cleanName(params.ability), infoIcon(b)
		end)
		return name, params.buffId, tex
	elseif params.spellId then
		local name, tex = cachedAction("s" .. tostring(params.spellId), function()
			local d = spellLib.GetDescription(params.spellId)
			return (type(d) == "table" and cleanName(d.name)) or cleanName(params.ability),
				infoIcon(d) or spellLib.GetIcon(params.spellId)
		end)
		return name, params.spellId, tex
	elseif params.abilityId then
		local name, tex = cachedAction("a" .. tostring(params.abilityId), function()
			local a = avatar.GetAbilityInfo(params.abilityId)
			return (type(a) == "table" and cleanName(a.name)) or cleanName(params.ability), infoIcon(a)
		end)
		return name, params.abilityId, tex
	elseif params.ability then
		return cleanName(params.ability), nil, nil
	end
	return nil, nil, nil
end

--------------------------------------------------------------------------------
-- Синтез parserEvent
--------------------------------------------------------------------------------

-- EVENT_UNIT_DAMAGE_RECEIVED. Поля события (api/events/UnitDamageReceived.md):
--   the client 18.0 header (sourceId, sourceName, sourceMasterId, targetId,
--   targetName, sequenceId), amount, ability, sysSubElement, lethal,
--   spellId / abilityId / buffId, isDodge, isMiss, isCritical, isGlancing,
--   shieldBlock, parry, resist, barrier, absorb  — последние пять ЧИСЛА, а не
--   флаги: величина заблокированного/парированного/поглощённого урона.
--
-- ВНИМАНИЕ: значение урона — params.amount, крит — params.isCritical (как в
-- UniverseMeter/ShowDDmod). Раньше читали params.damage/params.isCrit => 0 и без критов.
local function OnDamageReceived(params, srcUnit, tgtUnit, readyAt)
	local dmg = params.amount or 0

	EraseTable(parserEvent)
	parserEvent.sourceGUID    = params.sourceId
	parserEvent.recipientGUID = params.targetId
	parserEvent.sourceUnit    = srcUnit
	parserEvent.recipientUnit = tgtUnit
	parserEvent.sourceName    = nameFor(params.sourceId, params.sourceName)
	parserEvent.recipientName = nameFor(params.targetId, params.targetName)

	-- Частичные эффекты — ЧИСЛА (величина урона, снятая соответствующим
	-- модификатором). Нули не храним: Main отличает «эффекта не было» по nil.
	local function amountOf(v)
		v = tonumber(v)
		if v and v > 0 then return v end
		return nil
	end
	local absorbed = amountOf(params.absorb)
	local barrier  = amountOf(params.barrier)
	local resisted = amountOf(params.resist)
	local blocked  = amountOf(params.shieldBlock)
	local parried  = amountOf(params.parry)

	-- Удар не прошёл. В боевой модели Allods есть и промах, и уклонение, и
	-- парирование — раньше здесь стоял комментарий, что их нет, и синтезировались
	-- только RESIST/ABSORB по несуществующим полям isResist/isAbsorb, поэтому
	-- ветка не срабатывала ни разу.
	local missType
	if params.isMiss then missType = "MISS"
	elseif params.isDodge then missType = "DODGE"
	elseif dmg == 0 and parried then missType = "PARRY"
	-- щит снял весь удар — это блок, а не поглощение
	elseif dmg == 0 and blocked then missType = "BLOCK"
	elseif dmg == 0 and resisted then missType = "RESIST"
	elseif dmg == 0 then
		-- Урона нет и ни один фактор не сработал — это полное поглощение
		-- (прямо оговорено в описании события). Пропускать такое событие нельзя:
		-- иначе нулевой удар уходит дальше как обычный урон и мержится в «0».
		missType = "ABSORB"
	end
	if missType then
		parserEvent.eventType = "miss"
		parserEvent.missType  = missType
		-- имя способности нужно и здесь: без него ключ *_MISS, с ним *_SPELL_MISS
		local missName, missID, missTex = actionNameAndIcon(params)
		parserEvent.skillName = missName
		parserEvent.skillID   = missID
		parserEvent.texture   = missTex
		SendParserEvent(readyAt)
		return
	end

	parserEvent.eventType      = "damage"
	-- Имя/иконка способности (если урон от спелла/абилки). Без них => melee
	-- (skillName nil) — ключ остаётся *_DAMAGE, иначе *_SPELL_DAMAGE (%e + иконка).
	local skillName, skillID, tex = actionNameAndIcon(params)
	parserEvent.skillName      = skillName
	parserEvent.skillID        = skillID
	parserEvent.texture        = tex
	parserEvent.amount         = dmg
	parserEvent.isCrit         = params.isCritical and true or false
	-- Частичные эффекты: суммы, как их отдаёт движок. Барьер — тоже поглощение,
	-- отдельной записи в профиле под него нет, поэтому кладём в absorb.
	parserEvent.absorbAmount   = (absorbed or barrier) and ((absorbed or 0) + (barrier or 0)) or nil
	parserEvent.resistAmount   = resisted
	parserEvent.blockAmount    = blocked
	parserEvent.parryAmount    = parried
	parserEvent.isGlancing     = params.isGlancing and true or false
	-- overkill в Allods не сообщается: есть только флаг lethal («удар был
	-- финальным»). Величину превышения посчитать не из чего.
	parserEvent.isLethal       = params.lethal and true or false
	parserEvent.damageType     = DAMAGE_SCHOOL[params.sysSubElement]
	parserEvent.isDoT          = params.damageSource == ENUM_DamageSource_DOT
	SendParserEvent(readyAt)
end

-- EVENT_UNIT_HEAL_RECEIVED (client 18.0 split EVENT_HEALING_RECEIVED into unit
-- and device heal; MSBT does not show devices): the header (sourceId,
-- sourceName, targetId, targetName, ...), heal, healthLevel
local function OnHealingReceived(params, srcUnit, tgtUnit, readyAt)
	local heal, overload = params.heal or 0, params.overload or 0
	if heal <= 0 and overload <= 0 then return end
	EraseTable(parserEvent)
	parserEvent.eventType     = "heal"
	parserEvent.sourceGUID    = params.sourceId
	parserEvent.recipientGUID = params.targetId
	parserEvent.sourceUnit    = srcUnit
	parserEvent.recipientUnit = tgtUnit
	parserEvent.sourceName    = nameFor(params.sourceId, params.sourceName)
	parserEvent.recipientName = nameFor(params.targetId, params.targetName)
	-- имя/иконка источника лечения (как UM): по spellId/abilityId/buffId.
	-- The event has a lifesteal flag (isLifeSteal), left unread on purpose: a
	-- lifesteal heal carries the id of the action that caused it and is named by it.
	local healName, healID, healTex = actionNameAndIcon(params)
	parserEvent.skillName      = healName
	parserEvent.skillID        = healID
	parserEvent.texture        = healTex
	parserEvent.amount         = heal               -- фактически восстановленное здоровье
	parserEvent.overhealAmount = overload           -- отдельный суффикс
	parserEvent.isCrit         = params.isCritical and true or false
	-- Флага периодичности у лечения нет, зато событие несёт ровно одно из
	-- spellId / abilityId / buffId: лечение баффом — это тик HoT (или хил от
	-- ауры, что для боевого текста одно и то же). Гипотеза, проверяется в игре
	-- (docs/INGAME_CHECKLIST.md).
	parserEvent.isHoT          = params.buffId ~= nil
	SendParserEvent(readyAt)
end

-- Кэш инфы баффа [buffId] -> {name, atype, texture}, заполняется на ADD (когда
-- экземпляр жив и GetBuffInfo работает) и читается на REMOVE. На снятии звать
-- GetBuffInfo НЕЛЬЗЯ: экземпляр уже мёртв -> движок логирует "Buff not found"
-- и крутит errorCounter (спам + риск троттлинга аддона).
local buffCache = {}
-- Скрытые баффы (isNeedVisualize == false): наложение мы молча пропускаем, а
-- событие снятия этого признака не несёт. Без отметки снятие уходило в показ
-- с сырым sysName вместо имени — про бафф, которого игрок не видел.
local hiddenBuffs = {}

-- EVENT_OBJECT_BUFF_ADDED: objectId, buffName, buffId, sysName, stackCount, isNeedVisualize
local function OnBuffAdded(params)
	if not params then return end
	local unit = unitFor(params.objectId)
	if unit ~= "player" then return end
	if params.isNeedVisualize == false then
		if params.buffId then hiddenBuffs[params.buffId] = true end
		return
	end
	EraseTable(parserEvent)
	parserEvent.eventType     = "aura"
	parserEvent.recipientGUID = params.objectId
	parserEvent.recipientUnit = unit
	parserEvent.recipientName = nameFor(params.objectId, nil)
	local buffName, auraType, buffTex = buffInfoFor(params.buffId, params.buffName)
	parserEvent.skillName     = buffName
	parserEvent.sysName       = params.sysName
	parserEvent.auraType      = auraType
	parserEvent.texture       = buffTex
	if params.buffId then buffCache[params.buffId] = { name = buffName, atype = auraType, texture = buffTex } end
	parserEvent.amount        = params.stackCount or 1
	parserEvent.isDose        = (params.stackCount or 1) > 1
	parserEvent.isFade        = false
	SendParserEvent()
end

-- EVENT_OBJECT_BUFF_REMOVED: objectId, buffName, buffId, sysName
local function OnBuffRemoved(params)
	if not params then return end
	local unit = unitFor(params.objectId)
	if unit ~= "player" then return end
	if params.buffId and hiddenBuffs[params.buffId] then
		hiddenBuffs[params.buffId] = nil
		return
	end
	EraseTable(parserEvent)
	parserEvent.eventType     = "aura"
	parserEvent.recipientGUID = params.objectId
	parserEvent.recipientUnit = unit
	parserEvent.recipientName = nameFor(params.objectId, nil)
	-- НЕ зовём GetBuffInfo на снятии (мёртвый экземпляр) — берём из кэша с ADD.
	-- Фолбэк имени — sysName (чистая строка), чтобы %e не остался литералом.
	local cached = params.buffId and buffCache[params.buffId] or nil
	if params.buffId then buffCache[params.buffId] = nil end
	parserEvent.skillName     = (cached and cached.name) or params.sysName or nil
	parserEvent.sysName       = params.sysName
	parserEvent.auraType      = (cached and cached.atype) or "BUFF"
	parserEvent.texture       = cached and cached.texture or nil
	parserEvent.amount        = 1
	parserEvent.isFade        = true
	SendParserEvent()
end

-- EVENT_ACTION_PROGRESS_START: duration, progress, name, launchWhenReady
-- (действие аватара) -> cast (в основном для триггеров)
local function OnActionProgressStart(params)
	if not params then return end
	EraseTable(parserEvent)
	parserEvent.eventType  = "cast"
	parserEvent.sourceUnit = "player"
	parserEvent.skillName  = FromWS(params.name)
	parserEvent.duration   = params.duration
	SendParserEvent()
end

--------------------------------------------------------------------------------
-- Enable
--------------------------------------------------------------------------------

local enabled = false
local INCOMING_SOURCE_WAIT_MS = 300
local COMBAT_UPDATE_TIMEOUT_MS = 5000
local combatStreams = {
	{ event = "EVENT_UNIT_DAMAGE_RECEIVED", emit = OnDamageReceived, pending = {} },
	{ event = "EVENT_UNIT_HEAL_RECEIVED", emit = OnHealingReceived, pending = {} },
}
local nextCombatDeadline

local function noteDeadline(deadline)
	if not nextCombatDeadline or deadline < nextCombatDeadline then
		nextCombatDeadline = deadline
	end
end

local function sourceReady(params, srcUnit)
	return params.sourceId ~= nil
		and (srcUnit ~= nil or not params.sourceHasMaster or params.sourceMasterId ~= nil)
		and (params.sourceName ~= nil or nameFor(params.sourceId) ~= nil)
end

local function combatDeadline(entry)
	return entry.targetUnit and entry.incomingUntil or entry.expiresAt
end

local function finishCombat(stream, seq, entry)
	stream.pending[seq] = nil
	if entry.sourceUnit or entry.targetUnit then
		stream.emit(entry.params, entry.sourceUnit, entry.targetUnit, entry.targetUnit and entry.incomingUntil)
	end
end

local function OnCombatEvent(stream, params)
	if not params or not params.targetId or not MikSBT.avatarId then return end
	local srcUnit = unitFor(params.sourceId, params.sourceMasterId)
	local tgtUnit = unitFor(params.targetId, params.targetMasterId)
	if not params.sequenceId or (tgtUnit and sourceReady(params, srcUnit)) or (srcUnit and not tgtUnit) then
		if srcUnit or tgtUnit then stream.emit(params, srcUnit, tgtUnit) end
		return
	end
	if MikSBT.Profiles.IsModDisabled() then return end

	-- Только базовое событие несёт сумму и способность. Сохраняем свои
	-- данные, чтобы последующие уточнения меняли лишь заголовок.
	local snapshot = {}
	for field, value in pairs(params) do snapshot[field] = value end
	local now = common.GetAbsTimeMs()
	local entry = {
		params = snapshot, sourceUnit = srcUnit, targetUnit = tgtUnit,
		incomingUntil = now + INCOMING_SOURCE_WAIT_MS, expiresAt = now + COMBAT_UPDATE_TIMEOUT_MS,
	}
	stream.pending[params.sequenceId] = entry
	noteDeadline(combatDeadline(entry))
end

local combatHeaderFields = {
	"sourceId", "sourceName", "sourceHasMaster", "sourceMasterId", "targetName", "targetMasterId",
}

local function OnCombatUpdate(stream, params)
	local seq = params and params.sequenceId
	local entry = seq and stream.pending[seq]
	if not entry or params.targetId ~= entry.params.targetId then return end

	local now = common.GetAbsTimeMs()
	if now > combatDeadline(entry) then
		finishCombat(stream, seq, entry)
		return
	end

	local base = entry.params
	for _, field in ipairs(combatHeaderFields) do
		if params[field] ~= nil then base[field] = params[field] end
	end
	entry.sourceUnit = entry.sourceUnit or unitFor(base.sourceId, base.sourceMasterId)
	entry.targetUnit = entry.targetUnit or unitFor(base.targetId, base.targetMasterId)
	if params.isFinalEvent or (entry.targetUnit and (sourceReady(base, entry.sourceUnit) or now >= entry.incomingUntil))
		or (entry.sourceUnit and not entry.targetUnit) then
		finishCombat(stream, seq, entry)
		return
	end
	noteDeadline(combatDeadline(entry))
end

local function UpdateCombat(now)
	if not nextCombatDeadline or now < nextCombatDeadline then return end
	nextCombatDeadline = nil
	for _, stream in ipairs(combatStreams) do
		for seq, entry in pairs(stream.pending) do
			local deadline = combatDeadline(entry)
			if now >= deadline then
				finishCombat(stream, seq, entry)
			else
				noteDeadline(deadline)
			end
		end
	end
end

-- Смена аватара: кэши привязаны к персонажу и миру вокруг него. buffCache
-- держит записи до BUFF_REMOVED, которое после релога или смены локации уже не
-- придёт, а имена способностей у нового аватара свои.
local function ResetCaches()
	for k in pairs(buffCache) do buffCache[k] = nil end
	for k in pairs(hiddenBuffs) do hiddenBuffs[k] = nil end
	ResetActionCache()
	for _, stream in ipairs(combatStreams) do EraseTable(stream.pending) end
	nextCombatDeadline = nil
end

local function Enable()
	if enabled then return end
	enabled = true
	-- Персональные пары включают доставку. Обычный фильтр по sourceId
	-- потерял бы базовое событие с неизвестным источником.
	for _, stream in ipairs(combatStreams) do
		common.RegisterEventHandler(function(params) OnCombatEvent(stream, params) end, stream.event)
		common.RegisterEventHandler(function(params) OnCombatUpdate(stream, params) end, stream.event .. "_UPDATE")
		Subscriptions.AddRole({ event = stream.event, scope = "own" })
	end
	Subscriptions.AddRole({ event = "EVENT_OBJECT_BUFF_ADDED", field = "objectId",
		personal = "manual", handler = OnBuffAdded })
	Subscriptions.AddRole({ event = "EVENT_OBJECT_BUFF_REMOVED", field = "objectId",
		personal = "manual", handler = OnBuffRemoved })
	-- Свои юниты меняются вместе с питомцами (призыв, отзыв, смерть): подписки
	-- переезжают следом. Список подчинённых меняется у любого игрока вокруг —
	-- слушаем только свой.
	Subscriptions.AddRole({ event = "EVENT_UNIT_FOLLOWERS_LIST_CHANGED", field = "id",
		personal = false, handler = Subscriptions.Sync })
	common.RegisterEventHandler(Subscriptions.Sync, "EVENT_ACTIVE_PET_CHANGED")
	common.RegisterEventHandler(ResetCaches,           "EVENT_AVATAR_CREATED")
	common.RegisterEventHandler(OnActionProgressStart, "EVENT_ACTION_PROGRESS_START")
end

module.RegisterHandler   = RegisterHandler
module.UnregisterHandler = UnregisterHandler
module.ResetCaches = ResetCaches
module.UpdateCombat = UpdateCombat
module.Enable            = Enable
