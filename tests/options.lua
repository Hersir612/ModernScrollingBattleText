-- SPDX-License-Identifier: GPL-3.0-or-later
-- Editor set: the /msbt options table, exercised on mocks.
--
-- Options.lua is the largest single file in the addon and until now no test
-- touched it: the Ace stack was stubbed out entirely, so a typo in a profile
-- path ("scrollAreas.Incomming") reached the player, not CI. This set walks the
-- whole table and round-trips every control -- get, set to a different value,
-- get again and compare, then restore. A misrouted write cannot survive that.

local HERE = ((arg and arg[0]) or "tests/options.lua"):gsub("[^/]*$", "")
local B = dofile(HERE .. "bootstrap.lua")

B.loadAceStack()
B.loadAddon({ withOptions = true })

local Options = MikSBT.Options
local Profiles = MikSBT.Profiles
assert(type(Options) == "table" and type(Options.Open) == "function", "Options module did not load")

--------------------------------------------------------------------------------
-- Регистрация в Ace
--------------------------------------------------------------------------------

Options.Init()
local registry = LibStub("AceConfigRegistry-3.0")
-- Таблица отдаётся ФУНКЦИЕЙ: списки зон/событий/триггеров обязаны пересобираться
-- на каждом открытии, иначе они замерзают на состоянии при старте.
local getter = registry:GetOptionsTable("ModernSBT")
assert(type(getter) == "function", "options table is not registered as a function")

-- GetOptionsTable("dialog") у AceConfigRegistry валидирует дерево тем же кодом,
-- что в игре: неверный тип узла, отсутствующее имя, кривой values — всё падает
-- здесь, а не при открытии окна у игрока.
local root = getter("dialog", "ModernSBT")
assert(type(root) == "table" and root.type == "group", "root node is not a group")
print("options table registered and validated OK")

--------------------------------------------------------------------------------
-- Обход дерева
--------------------------------------------------------------------------------

-- Значение, ОТЛИЧНОЕ от текущего, по типу контрола. Для select берём другой ключ
-- из values, для range — шаг внутри границ, для toggle — инверсию.
local function otherValue(node, cur)
	local t = node.type
	if t == "toggle" then
		return not cur
	elseif t == "range" then
		local mn, mx, step = node.min or 0, node.max or 100, node.step or 1
		local v = (tonumber(cur) or mn) + step
		if v > mx then v = mn end
		return v
	elseif t == "select" then
		local values = node.values
		if type(values) == "function" then values = values() end
		if type(values) ~= "table" then return nil end
		for k in pairs(values) do if k ~= cur then return k end end
		return nil
	elseif t == "input" then
		return tostring(cur or "") .. "x"
	end
	return nil
end

local counts = { group = 0, control = 0, roundtrip = 0, fn = 0 }
local failures = {}

local function callIfFunction(v, node, ...)
	if type(v) == "function" then
		counts.fn = counts.fn + 1
		return v(...)
	end
	return v
end

local function walk(node, path)
	assert(type(node) == "table", "node is not a table at " .. path)
	assert(node.type, "node without type at " .. path)

	-- name/desc/values/disabled/hidden могут быть функциями: в игре их зовёт ACD
	-- при построении страницы, значит и здесь они обязаны исполняться.
	callIfFunction(node.name, node, node)
	callIfFunction(node.desc, node, node)
	callIfFunction(node.disabled, node, node)
	callIfFunction(node.hidden, node, node)
	if node.type == "select" or node.type == "multiselect" then
		local values = callIfFunction(node.values, node, node)
		assert(type(values) == "table", "select without values at " .. path)
	end

	if node.type == "group" then
		counts.group = counts.group + 1
		local args = callIfFunction(node.args, node, node)
		assert(type(args) == "table", "group without args at " .. path)
		for key, child in pairs(args) do walk(child, path .. "." .. key) end
		return
	end

	if node.type == "header" or node.type == "description" or node.type == "execute" then
		return
	end

	counts.control = counts.control + 1
	assert(type(node.get) == "function", "control without get at " .. path)
	assert(type(node.set) == "function", "control without set at " .. path)

	local info = { path }   -- ACD передаёт info-таблицу; наши колбэки её не читают
	local before = node.get(info)

	if node.type == "color" then
		-- цвет: четыре компонента туда-обратно
		local r, g, bl = node.get(info)
		node.set(info, 0.25, 0.5, 0.75, 1)
		local r2, g2, b2 = node.get(info)
		if math.abs((r2 or 0) - 0.25) > 0.001 or math.abs((g2 or 0) - 0.5) > 0.001
			or math.abs((b2 or 0) - 0.75) > 0.001 then
			failures[#failures + 1] = path .. ": colour did not round-trip"
		else
			counts.roundtrip = counts.roundtrip + 1
		end
		node.set(info, r or 1, g or 1, bl or 1, 1)
		return
	end

	local want = otherValue(node, before)
	if want == nil then return end

	node.set(info, want)
	local after = node.get(info)
	if node.type == "range" then
		if math.abs((tonumber(after) or 0) - want) > 0.001 then
			failures[#failures + 1] = string.format("%s: wrote %s, read back %s",
				path, tostring(want), tostring(after))
		else
			counts.roundtrip = counts.roundtrip + 1
		end
	elseif after ~= want then
		failures[#failures + 1] = string.format("%s: wrote %s, read back %s",
			path, tostring(want), tostring(after))
	else
		counts.roundtrip = counts.roundtrip + 1
	end

	node.set(info, before)   -- вернуть как было, чтобы следующий узел видел чистый профиль
end

walk(root, "root")
B.runDelayed()   -- дожать отложенные сохранения, накопленные обходом

if #failures > 0 then
	print("\nROUND-TRIP FAILURES (" .. #failures .. "):")
	for _, f in ipairs(failures) do print("  " .. f) end
	error("options controls do not round-trip: a set writes somewhere its get does not read")
end

print(string.format("walked %d groups, %d controls, %d round-trips, %d dynamic callbacks OK",
	counts.group, counts.control, counts.roundtrip, counts.fn))
assert(counts.control > 100, "suspiciously few controls walked: " .. counts.control)

--------------------------------------------------------------------------------
-- Таблица пересобирается на каждом открытии
--------------------------------------------------------------------------------

-- Списки зон и триггеров строятся из профиля. Если бы таблица регистрировалась
-- ЗНАЧЕНИЕМ, добавленный триггер не появился бы в редакторе до перезахода в игру.
Profiles.SetOption("triggers.MSBT_TRIGGER_TEST", "message", "TEST TRIGGER")
local rebuilt = getter("dialog", "ModernSBT")
local triggers = rebuilt.args.triggers.args
local found = false
for k in pairs(triggers) do if tostring(k):find("TEST") then found = true end end
assert(found, "a trigger added to the profile did not show up in a rebuilt table")
-- The same trigger may not push the built-in ones out: the profile's own
-- triggers table is differential, and pairs over it yields only its own keys.
assert(triggers.MSBT_TRIGGER_LOW_HEALTH, "a profile trigger hid the built-in low-health trigger")
-- An event only the profile has (a hand-edited config, an older profile) is
-- editable too: the Events tab used to list the master's keys alone.
Profiles.SetOption("events.PROFILE_ONLY_EVENT", "message", "X")
rebuilt = getter("dialog", "ModernSBT")
local evFound = false
for _, cat in pairs(rebuilt.args.events.args) do
	if cat.args["e_PROFILE_ONLY_EVENT"] then evFound = true end
end
assert(evFound, "an event present only in the profile is missing from the Events tab")
-- the pet's events have their own branch instead of landing in "Other"
local petCat = rebuilt.args.events.args.pet
assert(petCat and petCat.args["e_PET_OUTGOING_DAMAGE"], "the pet's events have no branch of their own in the Events tab")
Profiles.SetOption("events", "PROFILE_ONLY_EVENT", nil)
print("options table rebuilds per open (new trigger and profile-only event visible) OK")

-- Контролы спама пишут ровно те поля, которые читает Main (мерж и окна
-- throttle). Round-trip обхода этого не доказывает: get и set могли бы
-- согласованно промахиваться мимо поля движка.
local spam = rebuilt.args.general.args
spam.mergeTrailer.set({}, false)
assert(Profiles.currentProfile.hideMergeTrailer == true, "the merged-count toggle does not reach hideMergeTrailer")
spam.mergeTrailer.set({}, true)
assert(not Profiles.currentProfile.hideMergeTrailer, "the merged-count toggle cannot be switched back on")
for field in pairs({ dotThrottleDuration = true, hotThrottleDuration = true, powerThrottleDuration = true }) do
	spam[field].set({}, 5)
	assert(Profiles.currentProfile[field] == 5, "the " .. field .. " slider does not reach the profile")
	spam[field].set({}, 3)
end
print("spam controls: the editor writes the fields the merge and throttle read OK")

-- Шрифт и обводка из вкладки Fonts доходят до формата строки: выбор пишет те
-- поля, которые резолвит Animations, в тех единицах, которые он ждёт.
local fonts = rebuilt.args.fonts.args
assert(fonts.normalFontName.values.AllodsSystem and fonts.critFontName.values.AllodsConsole,
	"the font lists do not offer the client's families")
fonts.normalFontName.set({}, "AllodsSystem")
fonts.normalOutline.set({}, "THICK")
assert(Profiles.currentProfile.normalOutlineIndex == 3, "the outline list does not store MikSBT's index")
MikSBT.DisplayMessage("FONTPICK", "Incoming", false, 1, 1, 1)
assert(tostring(_G.__lastFormat):find("fontname='AllodsSystem'", 1, true)
	and tostring(_G.__lastFormat):find("outline='2'", 1, true),
	"the font picked in the editor did not reach the line: " .. tostring(_G.__lastFormat))
fonts.normalFontName.set({}, "Default")
fonts.normalOutline.set({}, "NONE")
print("font controls: the family and outline picked in the editor reach the line OK")

-- Поправка кегля зоны действует с ПЕРВОЙ правки. На сброшенном профиле у зоны
-- ещё нет своей таблицы: первая запись её создаёт, а Animations.scrollAreas
-- держит прежнюю (мастерскую), пока его не обновят. Ползунок не обновлял —
-- и правка не видна до следующей правки любого другого поля зоны.
Profiles.ResetProfile()
MikSBT.Animations.UpdateScrollAreas()
assert(rawget(Profiles.currentProfile, "scrollAreas") == nil, "the reset profile still has area overrides")
local function incomingSize()
	MikSBT.Animations.DisplayEvent(Profiles.currentProfile.events.INCOMING_DAMAGE, "ADJUST")
	return tonumber(tostring(_G.__lastFormat):match("fontsize='(%d+)'"))
end
local baseSize = incomingSize()
local incomingArgs = getter("dialog", "ModernSBT").args.areas.args.Incoming.args
local adjust = incomingArgs.normalFontSizeAdjust
adjust.set({}, adjust.get({}) + 5)
assert(incomingSize() == baseSize + 5,
	"the area's size adjust did not apply on the first change (" .. tostring(baseSize) .. " -> "
	.. tostring(incomingSize()) .. ")")
Profiles.ResetProfile()
MikSBT.Animations.UpdateScrollAreas()
MikSBT.Animations.FlushActive()
print("area size adjust: applies on the first change OK")

-- Смена профиля убирает висящие строки. У профиля свой движок: строки
-- классического движка двигает только его Tick, а он при выключенном движке
-- сразу выходит, — после перехода на профиль без него строки застывали на
-- экране навсегда.
local function visibleLines()
	local n = 0
	for name, w in pairs(B.clonesByName) do
		if name:find("^MSBTScroll") and w._shown then n = n + 1 end
	end
	return n
end
local plainProfile = Profiles.savedVariables.current
Profiles.CopyProfile(plainProfile, "LegacyProbe")
Profiles.SelectProfile("LegacyProbe")
Profiles.SetOption(nil, "legacyEngine", true)
MikSBT.Animations.UpdateScrollAreas()
MikSBT.Animations.FlushActive()
MikSBT.DisplayMessage("FROZEN?", "Incoming", false, 1, 1, 1)
assert(visibleLines() == 1, "the classic engine did not show the probe line")
getter("dialog", "ModernSBT").args.profiles.args.current.set({}, plainProfile)
assert(not Profiles.currentProfile.legacyEngine, "the switched-to profile runs the classic engine")
assert(visibleLines() == 0, "a line of the previous profile's engine stayed on screen after the switch")
Profiles.DeleteProfile("LegacyProbe")
B.runDelayed()
print("profile switch: the previous profile's lines are cleared OK")

--------------------------------------------------------------------------------
-- Дебаунс сохранения
--------------------------------------------------------------------------------

-- Save() сериализует весь конфиг; протяжка ползунка не должна делать это на
-- каждый шаг. Настройка применяется сразу, запись — одна и отложенная.
local general = rebuilt.args.general.args
local slider = general.damageThreshold
assert(slider, "damageThreshold control disappeared from General")

-- Считаем записи ТОЛЬКО секции профилей: одно Profiles.Save() пишет ещё и
-- секцию медиа, и подсчёт «всех вызовов» ловил бы два на каждое сохранение.
local writes = 0
local realSet = userMods.SetGlobalConfigSection
userMods.SetGlobalConfigSection = function(n, t)
	if n == "ModernSBT_Profiles" then writes = writes + 1 end
	return realSet(n, t)
end

B.runDelayed()
writes = 0
for i = 1, 10 do slider.set({ "damageThreshold" }, i * 50) end
assert(Profiles.currentProfile.damageThreshold == 500, "slider did not apply the value immediately")
assert(writes == 0, "config was serialised while dragging the slider (writes=" .. writes .. ")")
assert(B.pendingDelayed() > 0, "no save was scheduled at all")
B.runDelayed()
assert(writes == 1, "debounced save did not collapse into one write (writes=" .. writes .. ")")

-- Закрытие окна обязано дожать отложенное сохранение, иначе последний шаг теряется.
writes = 0
slider.set({ "damageThreshold" }, 250)
Options.Close()
assert(writes >= 1, "closing the editor did not flush the pending save")
userMods.SetGlobalConfigSection = realSet
slider.set({ "damageThreshold" }, 0)
B.runDelayed()
print("save debounce: one write per burst, flushed on close OK")

--------------------------------------------------------------------------------
-- Управление профилями
--------------------------------------------------------------------------------

local profiles = rebuilt.args.profiles.args
local before = Profiles.savedVariables.current

profiles.newName.set({ "newName" }, "TestProfile")
profiles.create.func()
assert(Profiles.savedVariables.profiles.TestProfile, "profile was not created")

Profiles.SelectProfile("TestProfile")
assert(Profiles.savedVariables.current == "TestProfile", "profile switch did not take")
-- currentProfile — живая ссылка: модули читают её напрямую, а не через геттер
assert(Profiles.currentProfile == Profiles.savedVariables.profiles.TestProfile,
	"currentProfile does not point at the selected profile")

Profiles.SetOption(nil, "damageThreshold", 150)
assert(Profiles.currentProfile.damageThreshold == 150, "override did not land in the new profile")
Profiles.ResetProfile()
assert(rawget(Profiles.currentProfile, "damageThreshold") == nil, "reset left the override behind")

Profiles.SelectProfile(before)
Profiles.DeleteProfile("TestProfile")
assert(not Profiles.savedVariables.profiles.TestProfile, "profile was not deleted")
print("profiles: create / select / override / reset / delete OK")

--------------------------------------------------------------------------------
-- Разностный каскад: две ловушки, каждая роняла клиент
--------------------------------------------------------------------------------

-- 1. Таблица, вернувшаяся в кэш пустой, не должна тащить с собой метатаблицу:
-- следующим её займёт что-то, у чего мастера нет вовсе (свой триггер), и тогда
-- чтение любого унаследованного поля пошло бы в несуществующего мастера.
Profiles.SetOption("triggers.MSBT_TRIGGER_LOW_HEALTH", "message", "TMP")
Profiles.SetOption("triggers.MSBT_TRIGGER_LOW_HEALTH", "message", nil)
Profiles.SetOption("triggers.MSBT_TRIGGER_RECYCLED", "message", "R")
local recycled = Profiles.currentProfile.triggers.MSBT_TRIGGER_RECYCLED
local ok, err = pcall(function() return recycled.disabled end)
assert(ok, "reading an unset field on a recycled differential table blew up: " .. tostring(err))
Profiles.SetOption("triggers.MSBT_TRIGGER_RECYCLED", "message", nil)

-- 2. Смена профиля не должна ломать уже выданные ссылки. Animations.scrollAreas
-- и Triggers держат таблицы настроек напрямую, и раньше очистка карты оставляла
-- их с рабочей метатаблицей, но без мастера.
Profiles.SetOption("scrollAreas.Incoming", "offsetX", -300)
local heldArea = Profiles.currentProfile.scrollAreas.Incoming
Profiles.CopyProfile(Profiles.savedVariables.current, "SwitchProbe")
Profiles.SelectProfile("SwitchProbe")
local ok2, err2 = pcall(function() return heldArea.direction end)
assert(ok2, "a reference held across a profile switch blew up: " .. tostring(err2))
assert(heldArea.direction == "Down", "held reference lost its inherited value")
Profiles.SelectProfile(before)
Profiles.DeleteProfile("SwitchProbe")
Profiles.SetOption("scrollAreas.Incoming", "offsetX", nil)
print("differential cascade: recycled tables and held references survive OK")

-- 3. nil снимает переопределение. Раньше при любом непустом мастере в профиль
-- ложилось false: строка сообщения читалась как false (и роняла формат), а
-- число молча менялось на запасное значение читателя вместо мастерского.
local lowHealth = "triggers.MSBT_TRIGGER_LOW_HEALTH"
Profiles.SetOption(lowHealth, "message", "TMP")
Profiles.SetOption(lowHealth, "message", nil)
assert(Profiles.currentProfile.triggers.MSBT_TRIGGER_LOW_HEALTH.message
	== Profiles.masterProfile.triggers.MSBT_TRIGGER_LOW_HEALTH.message,
	"nil over a string default did not give the default back: "
	.. tostring(Profiles.currentProfile.triggers.MSBT_TRIGGER_LOW_HEALTH.message))
Profiles.SetOption(nil, "dotThrottleDuration", 7)
Profiles.SetOption(nil, "dotThrottleDuration", nil)
assert(Profiles.currentProfile.dotThrottleDuration == Profiles.masterProfile.dotThrottleDuration,
	"nil over a number default did not give the default back")
assert(rawget(Profiles.currentProfile, "dotThrottleDuration") == nil, "nil left an override behind")
-- а включённое по умолчанию nil по-прежнему выключает
assert(Profiles.masterProfile.hideFullHoTOverheals == true, "the probe needs a default that is true")
Profiles.SetOption(nil, "hideFullHoTOverheals", nil)
assert(Profiles.currentProfile.hideFullHoTOverheals == false, "nil over a true default did not switch it off")
Profiles.SetOption(nil, "hideFullHoTOverheals", true)
assert(rawget(Profiles.currentProfile, "hideFullHoTOverheals") == nil, "the default value left an override behind")
print("SetOption(nil): clears an override, still switches off a true default OK")

--------------------------------------------------------------------------------
-- Открытие и закрытие окна
--------------------------------------------------------------------------------

Options.Open()
assert(B.dialogOpens and B.dialogOpens > 0, "Open() did not reach the dialog backend")
Options.Close()
assert(B.dialogCloses and B.dialogCloses > 0, "Close() did not reach the dialog backend")
print("editor window: open and close reach the backend OK")

print("\nOPTIONS SET OK — the editor table is walked, validated and round-tripped.")
