-- SPDX-License-Identifier: GPL-3.0-or-later
-- Behavioural harness: the combat/animation pipeline end-to-end on luajit.
-- The engine mocks and the module loader live in tests/bootstrap.lua; this file
-- is the pipeline set proper (Parser -> Triggers/Cooldowns/Loot -> Animations ->
-- AnimationStyles -> display) plus the regressions for fixed defects.

local HERE = ((arg and arg[0]) or "tests/harness.lua"):gsub("[^/]*$", "")
local B = dofile(HERE .. "bootstrap.lua")

B.loadAddon()
print("all modules loaded; events="..(function() local n=0 for _ in pairs(B.events) do n=n+1 end return n end)())

-- включим показ ресурсов для теста
MikSBT.Profiles.SetOption(nil, "showAllPowerGains", true)
B.enableAllAreas()
-- Этот набор проверяет, КУДА идёт событие, а не темп показа: окна throttle
-- (DoT/HoT/ресурс по 3 с) придержали бы повторы и спутали бы «последнюю
-- строку». Сами окна проверяет tests/merge.lua.
MikSBT.Profiles.SetOption(nil, "dotThrottleDuration", 0)
MikSBT.Profiles.SetOption(nil, "hotThrottleDuration", 0)
MikSBT.Profiles.SetOption(nil, "powerThrottleDuration", 0)


-- Phase 1: урон входящий x2 (merge), исходящий крит, лечение.
-- Значение урона/крит имеют два написания полей в идущей миграции кодовой базы:
-- master читает damage/isCrit, более новые ветки — amount/isCritical (правильные
-- по UniverseMeter). Шлём оба, чтобы тест проверял то поле, что читает загруженный Parser.
B.fire("EVENT_UNIT_DAMAGE_RECEIVED", { sourceId=2, targetId=1, damage=137, amount=137, isCrit=false, isCritical=false })
B.fire("EVENT_UNIT_DAMAGE_RECEIVED", { sourceId=2, targetId=1, damage=58,  amount=58,  isCrit=false, isCritical=false })
B.fire("EVENT_UNIT_DAMAGE_RECEIVED", { sourceId=1, targetId=2, damage=999, amount=999, isCrit=true,  isCritical=true })
B.fire("EVENT_UNIT_HEAL_RECEIVED",     { targetId=1, sourceId=1, heal=240 })
-- Phase 2: debuff (isPositive=false), buff
B.fire("EVENT_OBJECT_BUFF_ADDED",    { objectId=1, buffName="Curse", buffId=8, sysName="curse", stackCount=1, isNeedVisualize=true })
B.fire("EVENT_OBJECT_BUFF_ADDED",    { objectId=1, buffName="Bless", buffId=7, sysName="bless", stackCount=1, isNeedVisualize=true })
-- Phase 2: удар не прошёл. Поля события — ЧИСЛА (величина, снятая модификатором),
-- а не флаги: resist=120 значит «зарезистило 120 урона».
B.fire("EVENT_UNIT_DAMAGE_RECEIVED", { sourceId=2, targetId=1, amount=0, resist=120 })
-- Phase 2: cooldown started + finished (10s >= 5s порог)
B.fire("EVENT_SPELLBOOK_ELEMENT_EFFECT", { id=5, effect=EFFECT_TYPE_COOLDOWN_STARTED, duration=10000, remaining=10000 })
B.fire("EVENT_SPELLBOOK_ELEMENT_EFFECT", { id=5, effect=EFFECT_TYPE_COOLDOWN_FINISHED })
-- Phase 2: loot (isNewItem)
B.fire("EVENT_CONTAINER_ITEM_ADDED", { ownerId=1, itemId=9, sysName="potion", isNewItem=true })
B.fire("EVENT_CONTAINER_ITEM_ADDED", { ownerId=1, itemId=9, sysName="potion", isNewItem=false }) -- перемещение: игнор
-- более новые ветки читают лут из EVENT_AVATAR_ITEM_TAKEN (ValuedObject), а не из
-- контейнерного события; шлём оба — сработает тот handler, что зарегистрировал загруженный Loot.
B.fire("EVENT_AVATAR_ITEM_TAKEN", { actionType = "loot", itemObject = {
	GetId = function() return 9 end,
	GetImage = function() return "icon" end,
	GetText = function() return "Potion" end,
} })
-- Phase 2: low-health trigger (30% < 35%, prev 100%)
B.fire("EVENT_OBJECT_HEALTH_CHANGED", { id=1, healthPercentsDelta=-70 })
-- Phase 2: ресурс rage. Первое событие = базовая линия (delta 0), второе = +15.
_G.__rage = 0
B.fire("EVENT_UNIT_RAGE_CHANGED", { unitId=1 })
_G.__rage = 15
B.fire("EVENT_UNIT_RAGE_CHANGED", { unitId=1 })

-- Phase 3: стили Horizontal / Angled (краш-тест математики init+анимации)
MikSBT.Profiles.SetOption("scrollAreas.Notification", "animationStyle", "Horizontal")
MikSBT.Animations.UpdateScrollAreas()
MikSBT.DisplayMessage("HORIZ", "Notification", false, 1, 1, 1)
MikSBT.DisplayMessage("HORIZ2", "Notification", false, 1, 1, 1)
MikSBT.Profiles.SetOption("scrollAreas.Notification", "animationStyle", "Angled")
MikSBT.Animations.UpdateScrollAreas()
MikSBT.DisplayMessage("ANGLE", "Notification", false, 1, 1, 1)
MikSBT.DisplayMessage("ANGLE2", "Notification", false, 1, 1, 1)

for i = 1, 60 do B.frame(16, 100000 + i*16) end

-- Phase 3: конфиг-форма — тумблер "Enabled" через реакцию кнопки
MikSBT.Config.Toggle()
assert(B.reactions["msbt_cfg_row"], "config reaction not registered")
local enBefore = MikSBT.Profiles.IsModDisabled()
B.reactions["msbt_cfg_row"]({ sender = "MSBTCfgRow1" })
assert(MikSBT.Profiles.IsModDisabled() ~= enBefore, "config toggle did not flip enabled")
B.reactions["msbt_cfg_row"]({ sender = "MSBTCfgRow1" })  -- вернуть
print("config toggle: enabled flip OK; rows="..(function() local n=0 for _ in pairs(MikSBT.Config) do n=n+1 end return n end)())

-- Phase 4: расширенная сетка настроек + проводка тени
B.reactions["msbt_cfg_row"]({ sender = "MSBTCfgRow13" }) -- Shorten nums -> on
assert(MikSBT.Profiles.currentProfile.shortenNumbers == true, "shortenNumbers toggle failed")
B.reactions["msbt_cfg_row"]({ sender = "MSBTCfgRow10" }) -- Damage thresh +50
assert(MikSBT.Profiles.currentProfile.damageThreshold == 50, "damageThreshold step failed")
B.reactions["msbt_cfg_row"]({ sender = "MSBTCfgRow15" }) -- Text shadow -> off
MikSBT.DisplayMessage("SHADOWTEST", "Static", false, 1, 1, 1)
assert(_G.__lastFormat and _G.__lastFormat:find("shadow='0'", 1, true), "text-shadow not wired into engine")
print("phase4 grid: shorten/threshold/shadow-wiring OK")

-- Legacy (классический покадровый) движок: включить, показать, оттикать кадры.
-- Проверяем, что путь LegacyDisplay+Tick прогоняется без ошибок и рисует текст.
MikSBT.Profiles.SetOption(nil, "damageThreshold", 0)  -- снять порог для теста
MikSBT.Profiles.SetOption(nil, "legacyEngine", true)
MikSBT.Animations.FlushActive()
local beforeLegacy = #B.texts
MikSBT.DisplayMessage("LEGACY", "Static", false, 1, 1, 1)   -- прямой показ (без merge)
B.fire("EVENT_UNIT_DAMAGE_RECEIVED", { sourceId=2, targetId=1, damage=321, amount=321 })  -- через пайплайн+merge
for i = 1, 40 do B.frame(16, 300000 + i*16) end        -- Main.Update flush + Animations.Tick
assert(#B.texts > beforeLegacy, "legacy engine produced no text")
MikSBT.Profiles.SetOption(nil, "legacyEngine", false)
MikSBT.Animations.FlushActive()
print("legacy engine: LegacyDisplay + Tick run end-to-end OK")

-- Mover (режим расстановки зон): Bind + Enter + Exit прогоняются без ошибок.
-- DnD в харнессе отсутствует (гардится), но клонирование ручек, позиционирование
-- (GetAreaAnchorScreen) и сохранение offset (SetAreaOffsetFromScreen) исполняются.
MikSBT.Mover.Bind()
MikSBT.Mover.Enter()
assert(MikSBT.Mover.IsActive(), "mover did not enter arrangement mode")
MikSBT.Profiles.SetOption("scrollAreas.Incoming", "offsetX", 0) -- зафиксируем before/after
MikSBT.Mover.Exit()
assert(not MikSBT.Mover.IsActive(), "mover did not exit arrangement mode")
print("mover: Bind/Enter/Exit run end-to-end OK")

--------------------------------------------------------------------------------
-- Регрессии на исправленные дефекты
--------------------------------------------------------------------------------
MikSBT.Animations.FlushActive()
MikSBT.Profiles.SetOption(nil, "damageThreshold", 0)

-- Мастер-тумблер обязан гасить боевой текст. В дефолтном движке показ идёт
-- синхронно из Display, а не из кадрового тика, поэтому проверка в OnFrame
-- боевой путь не закрывала. Плюс: накопленный merge не должен вылетать залпом
-- при обратном включении.
local beforeOff = #B.texts
MikSBT.Profiles.SetOptionUserDisabled(true)
B.fire("EVENT_UNIT_DAMAGE_RECEIVED", { sourceId=2, targetId=1, amount=444, damage=444 })
for i = 1, 40 do B.frame(16, 400000 + i*16) end
assert(#B.texts == beforeOff, "disabled addon still drew combat text")
MikSBT.Profiles.SetOptionUserDisabled(false)
for i = 1, 40 do B.frame(16, 401000 + i*16) end
assert(#B.texts == beforeOff, "merge buffer burst out after re-enable")
B.fire("EVENT_UNIT_DAMAGE_RECEIVED", { sourceId=2, targetId=1, amount=444, damage=444 })
for i = 1, 40 do B.frame(16, 402000 + i*16) end
assert(#B.texts > beforeOff, "addon stayed silent after re-enable")
print("master toggle: silences combat text, no burst on re-enable OK")

-- powerThreshold отсекает мелкие приросты ресурса (настройка была в редакторе,
-- но её никто не читал).
MikSBT.Profiles.SetOption(nil, "showAllPowerGains", true)
MikSBT.Profiles.SetOption(nil, "powerThreshold", 20)
_G.__rage = 100
B.fire("EVENT_UNIT_RAGE_CHANGED", { unitId=1 })   -- базовая линия
local beforePow = #B.texts
_G.__rage = 110                                  -- +10: ниже порога
B.fire("EVENT_UNIT_RAGE_CHANGED", { unitId=1 })
assert(#B.texts == beforePow, "powerThreshold ignored: small gain shown")
_G.__rage = 160                                  -- +50: выше порога
B.fire("EVENT_UNIT_RAGE_CHANGED", { unitId=1 })
assert(#B.texts > beforePow, "powerThreshold too strict: big gain hidden")
MikSBT.Profiles.SetOption(nil, "powerThreshold", 0)
print("powerThreshold: small gains filtered, big ones shown OK")

-- Глобальный тумблер иконок (профильный skillIconsDisabled) — раньше его
-- проверял только покадровый движок.
local beforeTex = _G.__texCalls or 0
MikSBT.Profiles.SetOption(nil, "skillIconsDisabled", true)
MikSBT.DisplayMessage("ICONOFF", "Static", false, 1, 1, 1, nil, nil, nil, "icon.png")
assert((_G.__texCalls or 0) == beforeTex, "global skill-icon toggle ignored")
MikSBT.Profiles.SetOption(nil, "skillIconsDisabled", nil)
MikSBT.DisplayMessage("ICONON", "Static", false, 1, 1, 1, nil, nil, nil, "icon.png")
assert((_G.__texCalls or 0) > beforeTex, "icon not drawn with the toggle on")

-- И тумблер ЗОНЫ: у него тоже не было контрола, хотя движок читал поле.
local beforeAreaTex = _G.__texCalls or 0
MikSBT.Profiles.SetOption("scrollAreas.Static", "skillIconsDisabled", true)
MikSBT.Animations.UpdateScrollAreas()
MikSBT.DisplayMessage("AREAICONOFF", "Static", false, 1, 1, 1, nil, nil, nil, "icon.png")
assert((_G.__texCalls or 0) == beforeAreaTex, "per-area skill-icon toggle ignored")
MikSBT.Profiles.SetOption("scrollAreas.Static", "skillIconsDisabled", nil)
MikSBT.Animations.UpdateScrollAreas()
print("skill icons: profile-wide and per-area toggles honoured OK")

-- Глубина стопки берётся из ВЫСОТЫ зоны (раньше была захардкожена).
-- scrollHeight 30 при строке 26 px = 1 слот: каждая новая строка вытесняет старую.
MikSBT.Animations.FlushActive()
MikSBT.Profiles.SetOption("scrollAreas.Static", "scrollHeight", 30)
MikSBT.Animations.UpdateScrollAreas()
_G.__hides = 0
for i = 1, 4 do MikSBT.DisplayMessage("DEPTH"..i, "Static", false, 1, 1, 1) end
assert(_G.__hides == 3, "stack depth did not follow scrollHeight (hides="..tostring(_G.__hides)..")")
MikSBT.Animations.FlushActive()
MikSBT.Profiles.SetOption("scrollAreas.Static", "scrollHeight", 260)
MikSBT.Animations.UpdateScrollAreas()
_G.__hides = 0
for i = 1, 4 do MikSBT.DisplayMessage("DEPTH"..i, "Static", false, 1, 1, 1) end
assert(_G.__hides == 0, "lines evicted although the area is tall enough")
print("scroll area height: stack depth follows it OK")

-- Потолок стопки (15 строк) выкидывает САМУЮ СТАРУЮ строку. Условие стояло на
-- индексе массива, где 1 — старейшая, и полная стопка утилизировала соседку
-- новой строки: у якоря зияла дыра, а старейшая висела до конца показа.
-- Зона высокая и кегль мелкий, чтобы упереться в потолок, а не в высоту.
MikSBT.Animations.FlushActive()
MikSBT.Profiles.SetOption("scrollAreas.Static", "scrollHeight", 600)
MikSBT.Animations.UpdateScrollAreas()
for i = 1, 16 do MikSBT.DisplayMessage("CAP" .. i, "Static", false, 1, 1, 1, 10) end
local function capShown(text)
	for name, w in pairs(B.clonesByName) do
		if name:find("^MSBTScroll") and w._shown and w._text == text then return true end
	end
	return false
end
assert(not capShown("CAP1"), "the line cap kept the oldest line on screen")
for i = 2, 16 do
	assert(capShown("CAP" .. i), "the line cap retired CAP" .. i .. " instead of the oldest line")
end
MikSBT.Animations.FlushActive()
MikSBT.Profiles.SetOption("scrollAreas.Static", "scrollHeight", 260)
MikSBT.Animations.UpdateScrollAreas()
print("stack: the line cap retires the oldest line OK")

-- animationSpeed масштабирует время показа (SecondSweep считает возраст в секундах).
MikSBT.Animations.FlushActive()
MikSBT.Profiles.SetOption(nil, "animationSpeed", 400)
_G.__hides = 0
MikSBT.DisplayMessage("FAST", "Static", false, 1, 1, 1)
MikSBT.Animations.SecondSweep()   -- возраст 1: затухание
MikSBT.Animations.SecondSweep()   -- возраст 2 >= viewTime: утилизация
assert(_G.__hides == 1, "animationSpeed did not shorten the on-screen time")
MikSBT.Animations.FlushActive()
MikSBT.Profiles.SetOption(nil, "animationSpeed", 100)
_G.__hides = 0
MikSBT.DisplayMessage("SLOW", "Static", false, 1, 1, 1)
MikSBT.Animations.SecondSweep()
MikSBT.Animations.SecondSweep()
assert(_G.__hides == 0, "line recycled too early at normal speed")
print("animation speed: scales time on screen OK")

-- Затухание по возрасту просит EVENT_EFFECT_FINISHED, и по нему строка
-- утилизируется сразу, а не ждёт следующего посекундного обхода (раньше
-- needEvent нигде не выставлялся, и OnEffectFinished был мёртвым кодом).
MikSBT.Animations.FlushActive()
_G.__lastFadeOut = nil
MikSBT.DisplayMessage("FADEOUT", "Static", false, 1, 1, 1)
for _ = 1, 4 do MikSBT.Animations.SecondSweep() end   -- возраст 4 = viewTime-1
assert(_G.__lastFadeOut, "no fade-out played for an aged line")
assert(_G.__lastFadeOut.needEvent == true, "fade-out does not ask for a completion event")
_G.__hides = 0
B.fire("EVENT_EFFECT_FINISHED", { wtOwner = _G.__lastFadeOut.w })
assert(_G.__hides == 1, "EVENT_EFFECT_FINISHED did not recycle the line")
print("recycle: fade-out completion event returns the slot OK")

-- Входной слой читает поля, которые событие ДЕЙСТВИТЕЛЬНО несёт: школа урона
-- приходит в sysSubElement (ENUM_SubElement_... в верхнем регистре), а промах,
-- уклонение, парирование и резист — отдельными полями, причём последние тремя
-- числами. Раньше парсер спрашивал damageType/isResist/isAbsorb, которых у
-- события нет вовсе, поэтому %t не резолвился, а ветка промахов не срабатывала.
MikSBT.Animations.FlushActive()
MikSBT.Profiles.SetOption("events.INCOMING_DAMAGE", "message", "%t -%a")
local beforeSchool = #B.texts
B.fire("EVENT_UNIT_DAMAGE_RECEIVED", { sourceId=2, targetId=1, amount=40, sysSubElement="ENUM_SubElement_FIRE" })
B.frames(40, 600000)
assert(#B.texts > beforeSchool, "damage with a school produced nothing")
-- %t обязан дать ЛОКАЛИЗОВАННОЕ имя школы, а не внутренний ключ "fire".
assert(B.texts[#B.texts]:find("Fire", 1, true), "damage school did not resolve: " .. tostring(B.texts[#B.texts]))
MikSBT.Profiles.SetOption("events.INCOMING_DAMAGE", "message", "-%a")

-- Окраска по школе: выключена по умолчанию (цвет события), включённая красит
-- строку цветом школы. Цвет виден в format-строке последнего показа.
MikSBT.Animations.FlushActive()
B.fire("EVENT_UNIT_DAMAGE_RECEIVED", { sourceId=2, targetId=1, amount=41, sysSubElement="ENUM_SubElement_FIRE" })
B.frames(40, 601000)
local eventColour = _G.__lastFormat
MikSBT.Profiles.SetOption(nil, "colorByDamageSchool", true)
B.fire("EVENT_UNIT_DAMAGE_RECEIVED", { sourceId=2, targetId=1, amount=42, sysSubElement="ENUM_SubElement_FIRE" })
B.frames(40, 602000)
assert(_G.__lastFormat ~= eventColour, "colorByDamageSchool did not change the line colour")
assert(_G.__lastFormat:find("ff8000", 1, true), "fire damage was not painted in the fire colour")
MikSBT.Profiles.SetOption(nil, "colorByDamageSchool", nil)

MikSBT.Profiles.SetOption("events.INCOMING_MISS",  "message", "MISSED")
MikSBT.Profiles.SetOption("events.INCOMING_DODGE", "message", "DODGED")
MikSBT.Profiles.SetOption("events.INCOMING_PARRY", "message", "PARRIED")
B.fire("EVENT_UNIT_DAMAGE_RECEIVED", { sourceId=2, targetId=1, amount=0, isMiss=true })
B.fire("EVENT_UNIT_DAMAGE_RECEIVED", { sourceId=2, targetId=1, amount=0, isDodge=true })
B.fire("EVENT_UNIT_DAMAGE_RECEIVED", { sourceId=2, targetId=1, amount=0, parry=80 })
B.frames(40, 610000)
local seen = table.concat(B.texts, "\n")
assert(seen:find("MISSED", 1, true), "a miss did not reach the display")
assert(seen:find("DODGED", 1, true), "a dodge did not reach the display")
assert(seen:find("PARRIED", 1, true), "a parry did not reach the display")

-- Имя и иконка способности резолвятся ОДИН раз на id. Это самая дорогая точка
-- боевого пути: запрос в движок плюс round-trip строки через скрытый виджет,
-- и тик DoT'а повторял её по нескольку раз в секунду с тем же id.
_G.__spellDescCalls = 0
B.fire("EVENT_UNIT_DAMAGE_RECEIVED", { sourceId=2, targetId=1, amount=10, spellId=777 })
B.fire("EVENT_UNIT_DAMAGE_RECEIVED", { sourceId=2, targetId=1, amount=11, spellId=777 })
B.fire("EVENT_UNIT_DAMAGE_RECEIVED", { sourceId=2, targetId=1, amount=12, spellId=777 })
assert(_G.__spellDescCalls == 1,
	"the same ability id was resolved more than once (" .. tostring(_G.__spellDescCalls) .. " calls)")
B.fire("EVENT_UNIT_DAMAGE_RECEIVED", { sourceId=2, targetId=1, amount=13, spellId=778 })
assert(_G.__spellDescCalls == 2, "a different ability id did not go to the engine")

-- Смена аватара сбрасывает то, что к нему привязано: кэш имён и базовые
-- значения ресурсов. Иначе первая дельта считается от прошлого персонажа.
B.fire("EVENT_AVATAR_CREATED", {})
B.fire("EVENT_UNIT_DAMAGE_RECEIVED", { sourceId=2, targetId=1, amount=14, spellId=777 })
assert(_G.__spellDescCalls == 3, "the ability cache survived an avatar change")

MikSBT.Profiles.SetOption(nil, "showAllPowerGains", true)
MikSBT.Profiles.SetOption(nil, "powerThreshold", 0)
_G.__rage = 500
B.fire("EVENT_UNIT_RAGE_CHANGED", { unitId = 1 })   -- базовая линия старого аватара
B.fire("EVENT_AVATAR_CREATED", {})
_G.__rage = 700                                      -- у нового аватара своя ярость
local beforeAvatarRage = #B.texts
B.fire("EVENT_UNIT_RAGE_CHANGED", { unitId = 1 })
assert(#B.texts == beforeAvatarRage,
	"the first resource reading after an avatar change was reported as a gain")
print("hot path: ability names cached per id, per-avatar state reset on change OK")

-- Крит-«поп» обязан гаситься вместе с остальными эффектами: переиспользованная
-- запись иначе доигрывает чужое масштабирование.
MikSBT.Animations.FlushActive()
_G.__scaleFinishes = 0
MikSBT.DisplayMessage("POPTEST", "Notification", true, 1, 1, 1)
MikSBT.Animations.FlushActive()
assert((_G.__scaleFinishes or 0) > 0, "the crit pop was not cancelled when the line was recycled")

-- EVENT_EFFECT_FINISHED утилизирует только по концу ЗАТУХАНИЯ: движение и «поп»
-- не должны гонять обход пулов и уж тем более убирать живую строку.
MikSBT.Animations.FlushActive()
MikSBT.DisplayMessage("KEEPME", "Static", false, 1, 1, 1)
local live
for name, w in pairs(B.clonesByName) do
	if name:find("^MSBTScroll") and w._shown then live = w end
end
assert(live, "no visible line to test the effect filter with")
_G.__hides = 0
B.fire("EVENT_EFFECT_FINISHED", { wtOwner = live, effectType = ET_MOVE })
assert(_G.__hides == 0, "a finished MOVE effect recycled a line that was still on screen")
print("effects: the pop is cancelled on recycle, and only a finished fade recycles OK")

-- Строки разной высоты в одной зоне ложатся встык. Пока шаг брался из
-- lineHeight каждой записи, обычный текст (18 pt) и крит (26 pt) в одной зоне
-- разъезжались на разные интервалы: строки налезали или зияли дырой.
-- posY — ВЕРХ бокса, и бокс растёт вниз, поэтому шаг зависит от стороны роста:
-- вниз (Incoming) стопка уходит под новую строку — шаг по вставляемой строке;
-- вверх (Static) — над ней, и шаг по той, что была новейшей. Пока и вверх шли
-- по вставляемой, крит в Up-зоне лежал поверх следующей мелкой строки.
local function stackLine(text)
	for name, w in pairs(B.clonesByName) do
		if name:find("^MSBTScroll") and w._shown and w._text == text then return w._pl end
	end
	error("no visible line " .. text)
end
MikSBT.Profiles.SetOption(nil, "normalFontSize", 18)
for _, area in ipairs({ "Incoming", "Static" }) do
	MikSBT.Animations.FlushActive()
	MikSBT.Profiles.SetOption("scrollAreas." .. area, "scrollHeight", 400)
	MikSBT.Animations.UpdateScrollAreas()
	MikSBT.DisplayMessage("SMALL", area, false, 1, 1, 1, 18)
	MikSBT.DisplayMessage("BIG", area, false, 1, 1, 1, 40)
	MikSBT.DisplayMessage("SMALL2", area, false, 1, 1, 1, 18)
	-- высота строки = кегль + MIN_VERTICAL_SPACING(8): 26 и 48 px
	local s1, big, s2 = stackLine("SMALL"), stackLine("BIG"), stackLine("SMALL2")
	local upper, lower
	if area == "Incoming" then
		upper, lower = { s2, big }, { big, s1 }     -- новейшая сверху, стопка вниз
		assert(big.posY - s2.posY == 26 and s1.posY - big.posY == 48,
			area .. ": lines of mixed height do not sit edge to edge (gaps "
			.. (big.posY - s2.posY) .. ", " .. (s1.posY - big.posY) .. ")")
	else
		upper, lower = { big, s1 }, { s2, big }     -- новейшая снизу, стопка вверх
		assert(s2.posY - big.posY == 48 and big.posY - s1.posY == 26,
			area .. ": lines of mixed height do not sit edge to edge (gaps "
			.. (s2.posY - big.posY) .. ", " .. (big.posY - s1.posY) .. ")")
	end
	assert(upper[1].posY < lower[1].posY and upper[2].posY < lower[2].posY,
		area .. ": the stack grew the wrong way")
	MikSBT.Profiles.SetOption("scrollAreas." .. area, "scrollHeight", 260)
end
MikSBT.Animations.FlushActive()
MikSBT.Animations.UpdateScrollAreas()
print("stack: lines of mixed height sit edge to edge, up and down OK")

-- Затухание укладывается в оставшееся строке время. На медленной анимации
-- (скорость 50) фейд длится 2 с, а стартовал он всегда за 1 с до конца, то
-- есть обрывался на середине.
MikSBT.Animations.FlushActive()
MikSBT.Profiles.SetOption(nil, "animationSpeed", 50)
_G.__lastFadeOut = nil
MikSBT.DisplayMessage("SLOWFADE", "Static", false, 1, 1, 1)
local sweeps = 0
while not _G.__lastFadeOut and sweeps < 30 do
	MikSBT.Animations.SecondSweep()
	sweeps = sweeps + 1
end
assert(_G.__lastFadeOut, "no fade-out at slow animation speed")
local remainingMs = (10 - sweeps) * 1000   -- viewTime при скорости 50 = 10 тиков
assert(_G.__lastFadeOut.ms <= remainingMs,
	"the fade is longer than the time the line has left (" .. tostring(_G.__lastFadeOut.ms)
	.. "ms vs " .. tostring(remainingMs) .. "ms)")
MikSBT.Profiles.SetOption(nil, "animationSpeed", 100)
print("stack: buckets survive area edits, fade fits the time left OK")

-- Скорость анимации клампится ОБОИМИ движками: значение из руками правленого
-- конфига не должно ни ронять показ делением на ноль, ни выкидывать строку в
-- первом же кадре. Ползунок в редакторе даёт 50..300, движок терпит шире.
MikSBT.Profiles.SetOption(nil, "legacyEngine", true)
MikSBT.Profiles.SetOption(nil, "animationSpeed", 0)
MikSBT.Animations.FlushActive()
_G.__hides = 0
MikSBT.DisplayMessage("ZEROSPEED", "Static", false, 1, 1, 1)
B.frames(4, 700000)
assert(_G.__hides == 0, "a zero animation speed threw the line away immediately")
MikSBT.Profiles.SetOption(nil, "animationSpeed", 100000)
MikSBT.Animations.FlushActive()
_G.__hides = 0
MikSBT.DisplayMessage("HUGESPEED", "Static", false, 1, 1, 1)
B.frames(2, 710000)
assert(_G.__hides == 0, "an absurd animation speed threw the line away in the first frames")
MikSBT.Profiles.SetOption(nil, "animationSpeed", 100)
MikSBT.Profiles.SetOption(nil, "legacyEngine", false)
MikSBT.Animations.FlushActive()
print("animation speed: both engines clamp what the config hands them OK")

-- Липкие криты в дефолтном движке: «поп» масштабом движок играет только по
-- центрированному тексту, поэтому в Incoming/Outgoing тумблер не давал ничего.
-- Теперь липкая строка просто висит дольше обычной.
MikSBT.Animations.FlushActive()
MikSBT.Profiles.SetOption(nil, "animationSpeed", 100)
local function livesFor(eventKey)
	MikSBT.Animations.FlushActive()
	_G.__hides = 0
	MikSBT.Animations.DisplayEvent(MikSBT.Profiles.currentProfile.events[eventKey], "STICKYTEST")
	local ticks = 0
	while (_G.__hides or 0) == 0 and ticks < 30 do
		MikSBT.Animations.SecondSweep()
		ticks = ticks + 1
	end
	return ticks
end
local plainLife = livesFor("INCOMING_DAMAGE")
local critLife  = livesFor("INCOMING_DAMAGE_CRIT")
assert(critLife > plainLife,
	"a sticky crit did not outlive a normal line (" .. critLife .. " vs " .. plainLife .. ")")
MikSBT.Profiles.SetOption(nil, "stickyCritsDisabled", true)
assert(livesFor("INCOMING_DAMAGE_CRIT") == plainLife,
	"turning sticky crits off did not bring the crit back to the normal lifetime")
MikSBT.Profiles.SetOption(nil, "stickyCritsDisabled", nil)
print("sticky crits: the crit stays on screen longer, and the toggle turns that off OK")

-- Размер шрифта критов: ползунок «Crit size» обязан управлять КАЖДЫМ критом.
-- Раньше семь крит-событий несли захардкоженный fontSize (22 у Incoming, 26 у
-- Outgoing), а он читается первым — то есть ползунок не влиял ни на что.
assert(MikSBT.Profiles.masterProfile.events.INCOMING_DAMAGE_CRIT.fontSize == nil,
	"a crit event carries a hardcoded fontSize again")
assert(MikSBT.Profiles.masterProfile.events.OUTGOING_DAMAGE_CRIT.fontSize == nil,
	"a crit event carries a hardcoded fontSize again")

local function critSizeOf(area)
	MikSBT.Animations.FlushActive()
	local key = (area == "Incoming") and "INCOMING_DAMAGE_CRIT" or "OUTGOING_DAMAGE_CRIT"
	MikSBT.Animations.DisplayEvent(MikSBT.Profiles.currentProfile.events[key], "CRIT")
	return tonumber(tostring(_G.__lastFormat):match("fontsize='(%d+)'"))
end

-- по умолчанию вид не меняется: входящие криты мельче исходящих на 4 pt
assert(critSizeOf("Incoming") == 22, "default incoming crit size changed: " .. tostring(critSizeOf("Incoming")))
assert(critSizeOf("Outgoing") == 26, "default outgoing crit size changed: " .. tostring(critSizeOf("Outgoing")))

-- ползунок двигает оба, разница зон сохраняется
MikSBT.Profiles.SetOption(nil, "critFontSize", 40)
assert(critSizeOf("Incoming") == 36, "crit size slider did not reach incoming crits: " .. tostring(critSizeOf("Incoming")))
assert(critSizeOf("Outgoing") == 40, "crit size slider did not reach outgoing crits: " .. tostring(critSizeOf("Outgoing")))

-- бокс строки растёт вместе с кеглем, иначе крупный текст обрезается
MikSBT.Profiles.SetOption(nil, "critFontSize", 60)
MikSBT.Animations.FlushActive()
MikSBT.Animations.DisplayEvent(MikSBT.Profiles.currentProfile.events.OUTGOING_DAMAGE_CRIT, "BIGCRIT")
local bigLine
for name, w in pairs(B.clonesByName) do
	if name:find("^MSBTScroll") and w._shown then bigLine = w end
end
assert(bigLine, "no visible line widget after a big crit")
assert(bigLine._pl.sizeY >= 60, "the line box did not grow with the font (sizeY=" .. tostring(bigLine._pl.sizeY) .. ")")
MikSBT.Profiles.SetOption(nil, "critFontSize", nil)
print("crit font size: slider drives every crit, areas keep their offset, box grows OK")

-- Частичные эффекты: движок сообщает величины числами, и хвост появляется
-- только у включённого эффекта. По умолчанию все выключены — вид не меняется.
MikSBT.Animations.FlushActive()
local beforePartial = #B.texts
B.fire("EVENT_UNIT_DAMAGE_RECEIVED", { sourceId=2, targetId=1, amount=300, resist=120 })
B.frames(40, 603000)
assert(#B.texts > beforePartial, "partially resisted damage produced nothing")
assert(not B.texts[#B.texts]:find("120", 1, true),
	"a disabled partial effect still appended its trailer: " .. tostring(B.texts[#B.texts]))

MikSBT.Profiles.SetOption("resist", "disabled", nil)
B.fire("EVENT_UNIT_DAMAGE_RECEIVED", { sourceId=2, targetId=1, amount=301, resist=120 })
B.frames(40, 604000)
assert(B.texts[#B.texts]:find("120", 1, true),
	"the resist trailer did not appear once enabled: " .. tostring(B.texts[#B.texts]))
MikSBT.Profiles.SetOption("resist", "disabled", true)

-- Кулдаун и лут зовут Main.FormatEvent напрямую: их аргументы обязаны совпадать
-- с сигнатурой, иначе имя уезжает не в тот параметр и %e остаётся в тексте.
assert(not B.joined():find("%%e", 1, true), "a %e token survived formatting somewhere")

-- Промах по СПОСОБНОСТИ маршрутизируется в *_SPELL_*: MissHandler вставляет
-- _SPELL, когда у удара есть имя, и без этих ключей событие терялось молча.
-- Ключ берём из МАСТЕРА (задать его через SetOption значило бы создать запись
-- самим и проверить собственную подстановку): сообщение мастера начинается с
-- %e, поэтому в выводе обязано появиться имя способности.
assert(MikSBT.Profiles.masterProfile.events.INCOMING_SPELL_RESIST,
	"the master profile has no INCOMING_SPELL_RESIST key")
local beforeSpellMiss = #B.texts
B.fire("EVENT_UNIT_DAMAGE_RECEIVED", { sourceId=2, targetId=1, amount=0, resist=90, spellId=42 })
B.frames(40, 615000)
assert(#B.texts > beforeSpellMiss, "a resisted spell produced nothing")
assert(B.texts[#B.texts]:find("Spell42", 1, true),
	"a resisted spell did not route to *_SPELL_RESIST: " .. tostring(B.texts[#B.texts]))

-- Урон 0 без единого сработавшего фактора — полное поглощение, а не «0 урона».
MikSBT.Profiles.SetOption("events.INCOMING_ABSORB", "message", "FULLABSORB")
local beforeAbs = #B.texts
B.fire("EVENT_UNIT_DAMAGE_RECEIVED", { sourceId=2, targetId=1, amount=0 })
B.frames(40, 620000)
assert(table.concat(B.texts, "\n"):find("FULLABSORB", 1, true),
	"a fully absorbed hit was not reported as an absorb")
assert(#B.texts > beforeAbs, "a fully absorbed hit produced nothing")
print("damage event: school, miss/dodge/parry and full absorb read the real fields OK")

-- Self-heal определяется по GUID, а не по имени: у двух тёзок лечение одного
-- другим больше не превращается в SELF_*.
MikSBT.Profiles.SetOption("events.SELF_HEAL", "message", "SELF+%a")
MikSBT.Profiles.SetOption("events.OUTGOING_HEAL", "message", "OUT+%a")
local realGetName = object.GetName
object.GetName = function(id) return "Twin" end
B.fire("EVENT_UNIT_HEAL_RECEIVED", { targetId=3, sourceId=1, heal=555 })
for i = 1, 40 do B.frame(16, 500000 + i*16) end
object.GetName = realGetName
assert(table.concat(B.texts, "\n"):find("OUT+555", 1, true),
	"heal between namesakes still classified as self-heal")
print("self-heal: decided by GUID, not by name OK")

-- Свой триггер в профиле не выключает встроенные. Таблица триггеров профиля
-- разностная, и pairs по ней отдаёт только собственные ключи: стоило добавить
-- (или переопределить) один триггер, и движок переставал видеть все остальные.
MikSBT.Profiles.SetOption("triggers.MY_TRIGGER", "message", "MINE")
MikSBT.Triggers.UpdateTriggers()
B.fire("EVENT_AVATAR_CREATED", {})   -- сбросить край порога здоровья
local lowBefore = select(2, B.joined():gsub("LOW HEALTH!", ""))
B.fire("EVENT_OBJECT_HEALTH_CHANGED", { id=1, healthPercentsDelta=-70 })
B.frames(40, 505000)
assert(select(2, B.joined():gsub("LOW HEALTH!", "")) == lowBefore + 1,
	"a trigger of the profile's own switched the built-in low-health trigger off")
MikSBT.Profiles.SetOption("triggers", "MY_TRIGGER", nil)
MikSBT.Triggers.UpdateTriggers()
print("triggers: a profile's own trigger leaves the built-in ones working OK")

-- Имя с дефисом показывается целиком: обрезка по дефису — логика игровых миров
-- WoW («Name-Realm»), в Allods дефис бывает частью имени моба.
MikSBT.Profiles.SetOption("events.INCOMING_DAMAGE", "message", "%n hits -%a")
local realName = object.GetName
object.GetName = function(id) if id == 4 then return "Goblin-Scout" end return realName(id) end
B.fire("EVENT_UNIT_DAMAGE_RECEIVED", { sourceId=4, targetId=1, amount=61 })
B.frames(40, 506000)
object.GetName = realName
assert(B.joined():find("Goblin-Scout hits -61", 1, true),
	"a hyphenated name was cut short: " .. tostring(B.texts[#B.texts]))

-- Client 18.0: the header names both sides (sourceName/targetName); the event's
-- name wins over the engine lookup, which here would answer something else.
MikSBT.Profiles.SetOption("events.OUTGOING_DAMAGE", "message", "%n takes %a")
object.GetName = function() return "Engine" end
B.fire("EVENT_UNIT_DAMAGE_RECEIVED", { sourceId=4, targetId=1, amount=62, sourceName="Header-Foe" })
B.fire("EVENT_UNIT_DAMAGE_RECEIVED", { sourceId=1, targetId=4, amount=63, targetName="Header-Mob" })
B.frames(40, 507000)
object.GetName = realName
assert(B.joined():find("Header-Foe hits -62", 1, true), "the event's sourceName lost to GetName")
assert(B.joined():find("Header-Mob takes 63", 1, true), "the event's targetName lost to GetName")
MikSBT.Profiles.SetOption("events.INCOMING_HEAL", "message", "%n +%a")
MikSBT.Profiles.SetOption("events.OUTGOING_HEAL", "message", "%n %a")
object.GetName = function() return "Engine" end
B.fire("EVENT_UNIT_HEAL_RECEIVED", { sourceId=4, targetId=1, heal=64, sourceName="Header-Healer" })
B.fire("EVENT_UNIT_HEAL_RECEIVED", { sourceId=1, targetId=4, heal=65, targetName="Header-Ally" })
B.frames(40, 508000)
object.GetName = realName
assert(B.joined():find("Header-Healer +64", 1, true), "the heal event's sourceName lost to GetName")
assert(B.joined():find("Header-Ally 65", 1, true), "the heal event's targetName lost to GetName")
print("names: the 18.0 header's sourceName/targetName win over GetName OK")
MikSBT.Profiles.SetOption("events.INCOMING_DAMAGE", "message", "-%a")

-- Подстановка имени способности доходит до %e — токена, на котором написаны
-- сообщения по умолчанию. Раньше она действовала только на %s.
MikSBT.Profiles.SetOption("abilitySubstitutions", "Spell777", "Zap")
B.fire("EVENT_UNIT_DAMAGE_RECEIVED", { sourceId=2, targetId=1, amount=62, spellId=777 })
B.frames(40, 507000)
assert(B.joined():find("Zap  -62", 1, true),
	"an ability substitution did not reach %e: " .. tostring(B.texts[#B.texts]))
MikSBT.Profiles.SetOption("abilitySubstitutions", "Spell777", nil)
print("format: hyphenated names stay whole, substitutions reach %e OK")

-- Звук события: группа аддона берётся common.GetAddonRelatedSoundGroup (ребёнком
-- MainForm она не бывает, прежний поиск по дереву не находил её никогда),
-- экземпляр звука создаётся один раз, играющий звук не перезапускается.
_G.__soundGroup = {
	HasSound = function(_, n) return n == "Ding" end,
	GetSound = function(_, n) return (n == "Ding") and 4242 or nil end,
}
MikSBT.Profiles.SetOption("events.INCOMING_DAMAGE", "soundFile", "Ding")
_G.__soundsCreated, _G.__soundPlays = 0, 0
B.fire("EVENT_UNIT_DAMAGE_RECEIVED", { sourceId=2, targetId=1, amount=71 })
B.frames(40, 508000)
assert(_G.__soundPlays == 1, "an event with a sound did not play it")
B.fire("EVENT_UNIT_DAMAGE_RECEIVED", { sourceId=2, targetId=1, amount=72 })
B.frames(40, 509000)
assert(_G.__soundPlays == 1, "a sound still playing was started over")
_G.__lastSound.playing = false   -- доиграл
B.fire("EVENT_UNIT_DAMAGE_RECEIVED", { sourceId=2, targetId=1, amount=73 })
B.frames(40, 510000)
assert(_G.__soundPlays == 2, "a finished sound did not play again")
assert(_G.__soundsCreated == 1, "a sound instance was created per event (" .. _G.__soundsCreated .. ")")
MikSBT.Profiles.SetOption(nil, "soundsDisabled", true)
B.fire("EVENT_UNIT_DAMAGE_RECEIVED", { sourceId=2, targetId=1, amount=74 })
_G.__lastSound.playing = false
B.frames(40, 511000)
assert(_G.__soundPlays == 2, "the Sounds toggle did not silence the event")
MikSBT.Profiles.SetOption(nil, "soundsDisabled", nil)
MikSBT.Profiles.SetOption("events.INCOMING_DAMAGE", "soundFile", nil)
print("sound: the addon's group, one instance per sound, no restart over itself OK")

-- Тик периодического урона помечается числовым ENUM_DamageSource_DOT
-- и он идёт в *_SPELL_DOT*. Тик без имени способности остаётся обычным уроном.
MikSBT.Profiles.SetOption("events.INCOMING_SPELL_DOT", "message", "DOT %e %a")
B.fire("EVENT_UNIT_DAMAGE_RECEIVED", { sourceId=2, targetId=1, amount=50, spellId=900,
	damageSource=ENUM_DamageSource_DOT })
B.frames(40, 512000)
assert(B.joined():find("DOT Spell900 50", 1, true),
	"a DoT tick did not route to *_SPELL_DOT: " .. tostring(B.texts[#B.texts]))
B.fire("EVENT_UNIT_DAMAGE_RECEIVED", { sourceId=2, targetId=1, amount=52, spellId=900, isCritical=true,
	damageSource=ENUM_DamageSource_DOT })
B.frames(40, 513000)
assert(B.joined():find("Spell900  -52!", 1, true),
	"a critical DoT tick did not route to INCOMING_SPELL_DOT_CRIT: " .. tostring(B.texts[#B.texts]))
B.fire("EVENT_UNIT_DAMAGE_RECEIVED", { sourceId=2, targetId=1, amount=51, damageSource=ENUM_DamageSource_DOT })
B.frames(40, 514000)
assert(B.texts[#B.texts] == "-51", "a nameless DoT tick was lost: " .. tostring(B.texts[#B.texts]))
MikSBT.Profiles.SetOption("events.INCOMING_SPELL_DOT", "message", nil)   -- назад к мастеру
print("damage: DoT ticks are told apart by damageSource OK")

-- Щит снял весь удар — это блок. Раньше такой удар (урон 0, только shieldBlock)
-- проваливался в ветку «ни один фактор не сработал» и показывался поглощением.
B.fire("EVENT_UNIT_DAMAGE_RECEIVED", { sourceId=2, targetId=1, amount=0, shieldBlock=50 })
B.frames(40, 515000)
assert(B.texts[#B.texts] == "Block", "a fully blocked hit did not show as a block: " .. tostring(B.texts[#B.texts]))
B.fire("EVENT_UNIT_DAMAGE_RECEIVED", { sourceId=1, targetId=2, amount=0, shieldBlock=50, spellId=42 })
B.frames(40, 516000)
assert(B.texts[#B.texts] == "Spell42  Block",
	"a fully blocked ability did not route to *_SPELL_BLOCK: " .. tostring(B.texts[#B.texts]))
print("damage: a hit the shield took whole shows as a block OK")

-- Крит лечения способностью остаётся критом. Почти любой хил несёт id действия
-- и идёт в *_SPELL_HEAL, а крит-пары у этих ключей не было: фолбэк на обычный
-- ключ показывал крит мелким шрифтом и без «!».
local function lastFontSize() return tonumber(tostring(_G.__lastFormat):match("fontsize='(%d+)'")) end
B.fire("EVENT_UNIT_HEAL_RECEIVED", { targetId=1, sourceId=2, heal=90, isCritical=true, spellId=55 })
B.frames(40, 517000)
assert(B.texts[#B.texts] == "Spell55 +90!", "a critical spell heal lost its crit key: " .. tostring(B.texts[#B.texts]))
assert(lastFontSize() == 22, "a critical spell heal is not in the crit size: " .. tostring(lastFontSize()))
B.fire("EVENT_UNIT_HEAL_RECEIVED", { targetId=1, sourceId=1, heal=91, isCritical=true })
B.frames(40, 518000)
assert(B.texts[#B.texts] == "+91!", "a critical self-heal lost its crit key: " .. tostring(B.texts[#B.texts]))
B.fire("EVENT_UNIT_HEAL_RECEIVED", { targetId=2, sourceId=1, heal=92, isCritical=true, abilityId=56 })
B.frames(40, 519000)
assert(B.texts[#B.texts] == "Ability56 +92!", "a critical outgoing heal lost its crit key: " .. tostring(B.texts[#B.texts]))
print("heal: a critical heal by an ability keeps its crit styling OK")

-- Лечение баффом — тик HoT: ключи *_HOT* (раньше isHoT стоял в false, и они не
-- срабатывали). Тик, целиком ушедший в избыток, скрыт (hideFullHoTOverheals —
-- настройка была в профиле, но её никто не читал).
local realBuffInfo = object.GetBuffInfo
object.GetBuffInfo = function(id) if id == 21 then return { name = "Renew", isPositive = true } end return {} end
-- крит-пара должна быть в МАСТЕРЕ: ниже тест переопределяет её сообщение и
-- этим сам создал бы ключ в профиле
for _, k in ipairs({ "INCOMING_HOT_CRIT", "OUTGOING_HOT_CRIT", "SELF_HOT_CRIT" }) do
	assert(MikSBT.Profiles.masterProfile.events[k], "the master profile has no " .. k)
end
-- свои сообщения: у *_HOT и *_SPELL_HEAL по умолчанию они совпадают
MikSBT.Profiles.SetOption("events.INCOMING_HOT", "message", "HOT %e +%a")
MikSBT.Profiles.SetOption("events.INCOMING_HOT_CRIT", "message", "HOTCRIT %e +%a")
B.fire("EVENT_UNIT_HEAL_RECEIVED", { targetId=1, sourceId=2, heal=60, buffId=21 })
B.frames(40, 520000)
assert(B.texts[#B.texts] == "HOT Renew +60", "a heal by a buff did not route to *_HOT: " .. tostring(B.texts[#B.texts]))
B.fire("EVENT_UNIT_HEAL_RECEIVED", { targetId=1, sourceId=2, heal=61, buffId=21, isCritical=true })
B.frames(40, 521000)
assert(B.texts[#B.texts] == "HOTCRIT Renew +61", "a critical HoT tick lost its crit key: " .. tostring(B.texts[#B.texts]))
MikSBT.Profiles.SetOption("events.INCOMING_HOT", "message", MikSBT.Profiles.masterProfile.events.INCOMING_HOT.message)
MikSBT.Profiles.SetOption("events.INCOMING_HOT_CRIT", "message",
	MikSBT.Profiles.masterProfile.events.INCOMING_HOT_CRIT.message)
local beforeOverheal = #B.texts
B.fire("EVENT_UNIT_HEAL_RECEIVED", { targetId=1, sourceId=2, heal=0, overload=62, buffId=21 })
B.frames(40, 522000)
assert(#B.texts == beforeOverheal, "a HoT tick that was all overheal still showed: " .. tostring(B.texts[#B.texts]))
MikSBT.Profiles.SetOption(nil, "hotThrottleDuration", 0)
B.fire("EVENT_UNIT_HEAL_RECEIVED", { targetId=1, sourceId=2, heal=25, overload=35, buffId=21 })
B.fire("EVENT_UNIT_HEAL_RECEIVED", { targetId=1, sourceId=2, heal=7, overload=8, buffId=21 })
B.frames(40, 522650)
assert(B.texts[#B.texts]:find("+32 (43)", 1, true), "effective heals and overheal should merge separately")
B.fire("EVENT_UNIT_HEAL_RECEIVED", { targetId=1, sourceId=2, heal=0, overload=45 })
B.frames(40, 523300)
assert(B.texts[#B.texts]:find("+0 (45)", 1, true), "full overheal on a direct heal should show its trailer")
MikSBT.Profiles.SetOption(nil, "hideFullHoTOverheals", false)
B.fire("EVENT_UNIT_HEAL_RECEIVED", { targetId=1, sourceId=2, heal=0, overload=46, buffId=21 })
B.frames(40, 523950)
assert(B.texts[#B.texts]:find("+0 (46)", 1, true), "full HoT overheal should show with hiding turned off")
MikSBT.Profiles.SetOption("overheal", "disabled", true)
beforeOverheal = #B.texts
B.fire("EVENT_UNIT_HEAL_RECEIVED", { targetId=1, sourceId=2, heal=0, overload=47, buffId=21 })
B.fire("EVENT_UNIT_HEAL_RECEIVED", { targetId=1, sourceId=2, heal=0, overload=48 })
B.frames(40, 524600)
assert(#B.texts == beforeOverheal, "full overheal without a trailer should stay hidden")
MikSBT.Profiles.SetOption("overheal", "disabled", nil)
-- имя баффа не разрешилось: токен уходит пустым, а не остаётся в строке
B.fire("EVENT_UNIT_HEAL_RECEIVED", { targetId=1, sourceId=2, heal=63, buffId=22 })
B.frames(40, 525250)
assert(B.texts[#B.texts] == "+63", "an unnamed HoT tick left its token behind: " .. tostring(B.texts[#B.texts]))
object.GetBuffInfo = realBuffInfo
print("heal: buff heals are HoT ticks, full overheal ticks hidden OK")

-- Пул строк ключуется ИМЕНЕМ зоны. Первая правка настройки зоны СОЗДАЁТ для неё
-- таблицу в профиле, и пока ключом пула была эта таблица, уже висящие строки
-- оставались в протухшем бакете: новая строка их больше не двигала.
-- Работаем на сброшенном профиле — только там у зоны ещё нет своей таблицы.
MikSBT.Animations.FlushActive()
MikSBT.Profiles.ResetProfile()
MikSBT.Animations.UpdateScrollAreas()
assert(rawget(MikSBT.Profiles.currentProfile, "scrollAreas") == nil,
	"the profile still has area overrides after a reset")
MikSBT.DisplayMessage("BEFORE-EDIT", "Incoming", false, 1, 1, 1)
MikSBT.Profiles.SetOption("scrollAreas.Incoming", "offsetY", 42)
MikSBT.Animations.UpdateScrollAreas()
_G.__moves = 0
MikSBT.DisplayMessage("AFTER-EDIT", "Incoming", false, 1, 1, 1)
assert((_G.__moves or 0) > 0,
	"the line shown before the area was edited no longer moves: the pool bucket went stale")
print("stack: a bucket survives the area getting its own settings table OK")

-- То же для покадрового движка: его пулы тоже ключевались таблицей настроек
-- зоны. Строка, показанная до правки зоны, оставалась в протухшем бакете, и
-- анти-оверлап новой строки её не видел — две строки ехали друг по другу.
MikSBT.Profiles.ResetProfile()
MikSBT.Profiles.SetOption(nil, "legacyEngine", true)
MikSBT.Animations.UpdateScrollAreas()
MikSBT.Animations.FlushActive()
MikSBT.DisplayMessage("LEG-A", "Incoming", false, 1, 1, 1, 18)
-- поле, которое на геометрию не влияет, но создаёт зоне свою таблицу
MikSBT.Profiles.SetOption("scrollAreas.Incoming", "skillIconsDisabled", true)
MikSBT.Animations.UpdateScrollAreas()
MikSBT.DisplayMessage("LEG-B", "Incoming", false, 1, 1, 1, 18)
B.frames(1, 800000)
local legA, legB
for name, w in pairs(B.clonesByName) do
	if name:find("^MSBTScroll") and w._shown then
		if w._text == "LEG-A" then legA = w elseif w._text == "LEG-B" then legB = w end
	end
end
assert(legA and legB, "the classic engine did not show both lines")
local legGap = math.abs(legA._pl.posY - legB._pl.posY)
assert(legGap >= 18 + 8 - 0.001,
	"the classic engine stacked a line on one shown before the area edit (gap " .. legGap .. " px)")
MikSBT.Profiles.SetOption(nil, "legacyEngine", false)
MikSBT.Animations.FlushActive()
print("stack: the classic engine keeps one bucket per area across area edits OK")

-- Бокс строки по размеру текста. Прототип — 300 px без переноса и многоточия, и
-- длинная строка («Способность  1234 (12.3%) [ударов: 3, критов: 1]») молча
-- обрезалась. Закреплённый край зоны при этом не двигается: у Incoming левый, у
-- Outgoing правый, у Notification центр, — и короткая строка стоит, как стояла.
B.enableAllAreas()
local LONG = "Ability Name  1234 (12.3%) [hits: 3, crits: 1] and then some"
local function lineOf(text)
	for name, w in pairs(B.clonesByName) do
		if name:find("^MSBTScroll") and w._shown and w._text == text then return w end
	end
end
local function boxOf(text)
	local w = lineOf(text)
	assert(w, "no visible line " .. text)
	return w._pl
end
local function iconAt(tex)
	for name, w in pairs(B.clonesByName) do
		if name:find("^MSBTIcon") and w._shown and w._tex == tex then return w._pl end
	end
end

-- Incoming (влево): короткая строка — бокс прототипа там же, где в v0.4.0;
-- длинная — шире, левый край тот же.
MikSBT.Animations.FlushActive()
local inX = MikSBT.Animations.GetAreaAnchorScreen("Incoming")
MikSBT.DisplayMessage("SHORT-IN", "Incoming", false, 1, 1, 1, 18)
MikSBT.DisplayMessage(LONG, "Incoming", false, 1, 1, 1, 18)
local sIn, lIn = boxOf("SHORT-IN"), boxOf(LONG)
assert(sIn.sizeX == 300 and sIn.posX == inX - 150,
	"a short line changed its box: x=" .. tostring(sIn.posX) .. " w=" .. tostring(sIn.sizeX))
assert(lIn.sizeX >= #LONG * 18 * 0.55, "a long line is still clipped to " .. tostring(lIn.sizeX) .. " px")
assert(lIn.posX == sIn.posX, "a long line left the zone's left edge")

-- Outgoing (вправо): общий правый край. Строка, уже стоящая в стопке, при
-- вставке новой едет по Y и не соскакивает на X соседа другой ширины.
MikSBT.Animations.FlushActive()
MikSBT.DisplayMessage(LONG, "Outgoing", false, 1, 1, 1, 18, nil, nil, "ib.png")
MikSBT.DisplayMessage("SHORT-OUT", "Outgoing", false, 1, 1, 1, 18, nil, nil, "ia.png")
local sOut, lOut = boxOf("SHORT-OUT"), boxOf(LONG)
assert(lOut.sizeX > 300, "a long outgoing line is still clipped")
assert(lOut.posX + lOut.sizeX == sOut.posX + sOut.sizeX, "a long outgoing line left the zone's right edge")
assert(_G.__lastMove and _G.__lastMove.w == lineOf(LONG), "the older line did not roll")
assert(_G.__lastMove.to.posX == lOut.posX,
	"a rolled line jumped to its neighbour's X (" .. tostring(_G.__lastMove.to.posX) .. " vs " .. lOut.posX .. ")")
-- иконка у правого края бокса — у короткой и длинной строк на одном X
assert(iconAt("ia.png").posX == iconAt("ib.png").posX, "the icon of a long line moved off the zone's edge")
-- зону сдвинули по X при строках на экране: следующая вставка перевозит текст
-- на новое место, и иконка едет с ним. Раньше её X считался один раз, при
-- показе, и иконки старых строк оставались висеть на прежнем месте.
local longX = boxOf(LONG).posX            -- boxOf отдаёт живой плейсмент: число берём сейчас
local gapBefore = iconAt("ib.png").posX - longX
local outX = MikSBT.Profiles.currentProfile.scrollAreas.Outgoing.offsetX
MikSBT.Profiles.SetOption("scrollAreas.Outgoing", "offsetX", outX + 120)
MikSBT.Animations.UpdateScrollAreas()
MikSBT.DisplayMessage("SHIFT-OUT", "Outgoing", false, 1, 1, 1, 18)
assert(boxOf(LONG).posX == longX + 120, "the shifted area did not move its lines: " .. tostring(boxOf(LONG).posX))
assert(iconAt("ib.png").posX - boxOf(LONG).posX == gapBefore,
	"the icon stayed behind when its area shifted: gap " .. tostring(iconAt("ib.png").posX - boxOf(LONG).posX)
	.. " vs " .. tostring(gapBefore))
MikSBT.Profiles.SetOption("scrollAreas.Outgoing", "offsetX", outX)
MikSBT.Animations.UpdateScrollAreas()

-- Notification (по центру): общий центр; липкая строка «попает» ×1,7 — бокс
-- под раздутый текст.
MikSBT.Animations.FlushActive()
MikSBT.DisplayMessage("SHORT-NOTE", "Notification", false, 1, 1, 1, 18)
MikSBT.DisplayMessage(LONG, "Notification", false, 1, 1, 1, 18)
MikSBT.DisplayMessage(LONG .. "!", "Notification", true, 1, 1, 1, 18)
local sN, lN, pN = boxOf("SHORT-NOTE"), boxOf(LONG), boxOf(LONG .. "!")
assert(math.abs((sN.posX + sN.sizeX / 2) - (lN.posX + lN.sizeX / 2)) < 0.001, "a long centred line is off centre")
assert(pN.sizeX >= lN.sizeX * 1.6, "the box of a popping crit does not allow for the pop")

-- Покадровый движок строит бокс так же.
MikSBT.Profiles.SetOption(nil, "legacyEngine", true)
MikSBT.Animations.FlushActive()
MikSBT.DisplayMessage("SHORT-LEG", "Outgoing", false, 1, 1, 1, 18)
MikSBT.DisplayMessage(LONG, "Outgoing", false, 1, 1, 1, 18)
local sL, lL = boxOf("SHORT-LEG"), boxOf(LONG)
assert(lL.sizeX > 300, "the classic engine still clips a long line")
assert(lL.posX + lL.sizeX == sL.posX + sL.sizeX, "the classic engine moved a long line off the right edge")
MikSBT.Profiles.SetOption(nil, "legacyEngine", false)
MikSBT.Animations.FlushActive()
print("line box: fits its text, keeps the zone's edge, both engines OK")

-- Клон из пула получает СВОЙ размер. Бокс только рос: после крита в 60 pt
-- клон оставался высоким, и следующая мелкая строка в нём (текст выровнен по
-- вертикали по середине) съезжала вниз на полразницы высот.
MikSBT.Animations.FlushActive()
MikSBT.DisplayMessage("BIG-FIRST", "Static", false, 1, 1, 1, 60)
local bigBox = boxOf("BIG-FIRST")
assert(bigBox.sizeY >= 68, "a 60 pt line did not get a tall box")
MikSBT.Animations.FlushActive()       -- клон уходит в пул и возвращается следующей строке
MikSBT.DisplayMessage("SMALL-NEXT", "Static", false, 1, 1, 1, 18)
local smallBox = boxOf("SMALL-NEXT")
assert(smallBox.sizeY == 28 and smallBox.sizeX == 300,
	"a reused line box kept the previous line's size: " .. smallBox.sizeX .. "x" .. smallBox.sizeY)

-- Покадровый движок ставит высоту под кегль тоже: раньше крупный крит в нём
-- обрезался боксом прототипа (28 px).
MikSBT.Profiles.SetOption(nil, "legacyEngine", true)
MikSBT.Animations.FlushActive()
MikSBT.DisplayMessage("BIG-LEGACY", "Static", false, 1, 1, 1, 60)
assert(boxOf("BIG-LEGACY").sizeY >= 68, "the classic engine clips a large font vertically")
MikSBT.Profiles.SetOption(nil, "legacyEngine", false)
MikSBT.Animations.FlushActive()
print("line box: a pooled box takes its own height, the classic engine too OK")

-- Смена разрешения: зоны считаются от центра экрана, а он кэшировался до
-- перезагрузки аддонов — после смены разрешения или масштаба UI текст и
-- ручки мувера стояли по старому центру.
MikSBT.Animations.FlushActive()
local x1080, y1080 = MikSBT.Animations.GetAreaAnchorScreen("Incoming")
MikSBT.DisplayMessage("OLD-CENTRE", "Incoming", false, 1, 1, 1)
local realPosConverter = common.GetPosConverterParams
common.GetPosConverterParams = function() return { fullVirtualSizeX = 2560, fullVirtualSizeY = 1440 } end
B.fire("EVENT_POS_CONVERTER_CHANGED", {})
local x1440, y1440 = MikSBT.Animations.GetAreaAnchorScreen("Incoming")
assert(x1440 - x1080 == 320 and y1440 - y1080 == 180,
	"the zones did not follow the new screen centre (moved " .. (x1440 - x1080) .. ", " .. (y1440 - y1080) .. ")")
for name, w in pairs(B.clonesByName) do
	assert(not (name:find("^MSBTScroll") and w._shown and w._text == "OLD-CENTRE"),
		"a line placed by the old centre stayed on screen")
end
common.GetPosConverterParams = realPosConverter
B.fire("EVENT_POS_CONVERTER_CHANGED", {})
print("resolution change: the zones follow the new screen centre OK")


print("clones="..B.clones().."  texts:")
for i = 1, #B.texts do print("  ["..i.."] "..B.texts[i]) end

local joined = table.concat(B.texts, "\n")
local function has(s) assert(joined:find(s, 1, true), "MISSING: "..s); print("  ok: "..s) end
print("\nassertions:")
has("-195 [2 hits]")    -- merge входящего урона
has("999 (49.9%)!")     -- крит исходящий + target-HP %
has("+240")          -- лечение
has("-Curse")        -- DEBUFF
has("+Bless")        -- BUFF
has("Resist")        -- удар не прошёл: resist
has("ready")         -- cooldown
has("+Potion")       -- loot
has("LOW HEALTH!")   -- триггер low-health
has("RAGE")          -- ресурс
has("(49.9%)")       -- target-HP % (исходящий крит 999 по цели 2000 hp)

-- Скрытый бафф (isNeedVisualize == false) не показывается ни при наложении,
-- ни при снятии. Раньше наложение отсекалось, а снятие шло в показ с сырым
-- sysName: событие снятия признака скрытости не несёт.
MikSBT.Animations.FlushActive()
B.fire("EVENT_OBJECT_BUFF_ADDED", { objectId=1, buffName="Seen", buffId=31, sysName="seen_sys", stackCount=1, isNeedVisualize=true })
B.frames(40, 900000)
local nSeen = #B.texts
B.fire("EVENT_OBJECT_BUFF_REMOVED", { objectId=1, buffId=31, sysName="seen_sys" })
B.frames(40, 901000)
assert(#B.texts > nSeen, "the probe is blind: a visible buff fading shows nothing")
B.fire("EVENT_OBJECT_BUFF_ADDED", { objectId=1, buffName="Hidden", buffId=32, sysName="hidden_sys", stackCount=1, isNeedVisualize=false })
B.frames(40, 902000)
local nHidden = #B.texts
B.fire("EVENT_OBJECT_BUFF_REMOVED", { objectId=1, buffId=32, sysName="hidden_sys" })
B.frames(40, 903000)
assert(#B.texts == nHidden, "a hidden buff showed on fading: " .. tostring(B.texts[#B.texts]))
-- бафф, наложенный до загрузки аддона, по-прежнему называется по sysName
B.fire("EVENT_OBJECT_BUFF_REMOVED", { objectId=1, buffId=33, sysName="old_sys" })
B.frames(40, 904000)
assert(tostring(B.texts[#B.texts]):find("old_sys", 1, true), "a buff from before the addon loaded lost its fade line")
print("buffs: a hidden buff fades silently, an unknown one keeps its sysName OK")

print("\nHARNESS v3 OK — Phase 1+2+3 pipeline runs end-to-end.")
