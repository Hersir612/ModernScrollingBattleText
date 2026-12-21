--------------------------------------------------------------------------------
-- Options.lua — ПОЛНЫЙ редактор настроек на AceConfig/AceGUI-Allods.
--
-- Декларативная options-таблица в стиле Ace3 (как в оригинальном MSBT/ElvUI),
-- отрендеренная нативными виджетами через AceConfigDialog-Allods -> AceGUI-Allods.
-- get/set колбэки привязаны к существующему MikSBT.Profiles (differential-каскад):
-- читаем currentProfile (с наследованием из master), пишем через SetOption + Save.
--
-- Вкладки: General / Scroll Areas / Fonts / Colors / Events / Triggers / Profiles.
-- Открывается по /msbt; старая плоская форма остаётся на /msbt classic.
--------------------------------------------------------------------------------

local module = {}
MikSBT.Options = module

local APPNAME = "ModernSBT"

local Profiles = MikSBT.Profiles
local L        = MikSBT.translations

--------------------------------------------------------------------------------
-- Привязка к профилю
--------------------------------------------------------------------------------

local function cur()  return Profiles.currentProfile end

-- Отложенное сохранение. Save() сериализует ВЕСЬ конфиг (CopyTable +
-- SetGlobalConfigSection), а слайдер шлёт set на каждый дискретный шаг —
-- протяжка damageThreshold (0..5000, шаг 50) давала до сотни полных
-- сериализаций подряд. Копим правки и пишем один раз. pcall в игровом коде не
-- применяем: инвариант структурный — флаг снимается ДО вызова Save.
local SAVE_DELAY_MS = 400
local savePending = false
local saveRef
local function save()
	if not Profiles.Save then return end
	if not (common and common.DelayedCall) then Profiles.Save(); return end
	if savePending then return end
	savePending = true
	saveRef = common.DelayedCall(SAVE_DELAY_MS, function()
		savePending = false
		saveRef = nil
		Profiles.Save()
	end)
end

-- Дописать отложенное немедленно. Зовём на закрытии окна: между последней
-- правкой и таймером пользователь успевает нажать «Перезагрузить» в меню
-- дополнений, а после выгрузки отложенный вызов уже не придёт.
local function flushSave()
	if not savePending then return end
	savePending = false
	if saveRef and common and common.CancelDelayedCall then
		common.CancelDelayedCall(saveRef)
	end
	saveRef = nil
	if Profiles.Save then Profiles.Save() end
end

-- Пересобрать открытое окно настроек. AceConfigDialog-Allods намеренно не
-- перестраивает страницу на NotifyChange, поэтому смена профиля или движка не
-- доезжает до уже нарисованных контролов. Переоткрываем окно — но отложенно:
-- вызов приходит ИЗ колбэка виджета, а закрывать окно из-под живого обработчика
-- нельзя (виджет уничтожается, пока его хэндлер на стеке).
local function reopen()
	if not (common and common.DelayedCall) then return end
	common.DelayedCall(1, function()
		if module.Close then module.Close() end
		if module.Open  then module.Open()  end
	end)
end

local function refreshAreas()
	if MikSBT.Animations and MikSBT.Animations.UpdateScrollAreas then
		MikSBT.Animations.UpdateScrollAreas()
	end
end
local function refreshTriggers()
	if MikSBT.Triggers and MikSBT.Triggers.UpdateTriggers then
		MikSBT.Triggers.UpdateTriggers()
	end
end
-- Смена движка анимации: убрать висящие показы старого движка (пулы раздельны)
-- и пересобрать окно — часть контролов доступна только классическому движку.
local function refreshEngine()
	if MikSBT.Animations and MikSBT.Animations.FlushActive then
		MikSBT.Animations.FlushActive()
	end
	reopen()
end
-- Профиль сменился (выбран, создан копией, сброшен): у нового профиля может быть
-- другой движок, и строки старого застыли бы на экране — классический движок
-- двигает их только сам, а Tick при выключенном движке сразу выходит. Висящие
-- строки убираем, как при смене движка, зоны перечитываем, окно пересобираем.
local function refreshProfile()
	if MikSBT.Animations and MikSBT.Animations.FlushActive then
		MikSBT.Animations.FlushActive()
	end
	refreshAreas()
	reopen()
end

-- Контролы, которые читает ТОЛЬКО классический (покадровый) движок: в
-- дефолтном RollList они ничего не меняют, поэтому гасим их, а не делаем вид,
-- что настройка работает.
local function legacyOnly()
	return not cur().legacyEngine
end
local function legacyDesc(desc)
	local hint = L.OPT_LEGACY_ONLY
	if not desc then return hint end
	return desc .. " " .. hint
end

-- Живая (с наследованием) подтаблица профиля по dot-пути, напр. "events.INCOMING_DAMAGE".
local function tableAt(path)
	local t = cur()
	for key in string.gmatch(path, "[^.]+") do
		if type(t) ~= "table" then return nil end
		t = t[key]
	end
	return t
end

-- Заглавная буква (одно значение — gsub возвращает два).
local function cap(s) return (string.gsub(s, "^%l", string.upper)) end

-- Глобальный скаляр -----------------------------------------------------------
local function gScalar(field, default)
	return function()
		local v = cur()[field]
		if v == nil then return default end
		return v
	end
end
local function sScalar(field, apply)
	return function(_, v)
		Profiles.SetOption(nil, field, v)
		save()
		if apply then apply() end
	end
end

-- Глобальный bool (дефолт false): значение или nil (снять override) -----------
local function gBool(field)
	return function() return cur()[field] and true or false end
end
local function sBool(field, apply)
	return function(_, v)
		Profiles.SetOption(nil, field, v or nil)
		save()
		if apply then apply() end
	end
end

-- Инвертированный флаг *Disabled: UI "включено" = НЕ установлен флаг -----------
local function gFlagEnabled(field)
	return function() return not cur()[field] end
end
-- NB: писать `v and nil or true` нельзя — `true and nil` даёт nil, а `nil or true`
-- снова true, то есть тумблер всегда СТАВИЛ флаг и включить обратно было нечем.
-- Снятие override — это именно nil, поэтому ветвление явное.
local function disabledFlag(enabled)
	if enabled then return nil end
	return true
end
local function sFlagEnabled(field, apply)
	return function(_, v)
		Profiles.SetOption(nil, field, disabledFlag(v))
		save()
		if apply then apply() end
	end
end

-- Поле вложенной таблицы по пути ----------------------------------------------
local function gField(path, field, default)
	return function()
		local t = tableAt(path)
		local v = t and t[field]
		if v == nil then return default end
		return v
	end
end
local function sField(path, field, apply)
	return function(_, v)
		Profiles.SetOption(path, field, v)
		save()
		if apply then apply() end
	end
end

-- Тумблер на инвертированном поле .disabled вложенной таблицы ------------------
local function gSubEnabled(path)
	return function()
		local t = tableAt(path)
		return not (t and t.disabled)
	end
end
local function sSubEnabled(path, apply)
	return function(_, v)
		Profiles.SetOption(path, "disabled", disabledFlag(v))
		save()
		if apply then apply() end
	end
end

-- Инвертированный флаг *Disabled ВЛОЖЕННОЙ таблицы (gSubEnabled прибит к полю
-- "disabled", а здесь поле произвольное: skillIconsDisabled у зоны).
local function gFlagEnabledAt(path, field)
	return function()
		local t = tableAt(path)
		return not (t and t[field])
	end
end
local function sFlagEnabledAt(path, field, apply)
	return function(_, v)
		Profiles.SetOption(path, field, disabledFlag(v))
		save()
		if apply then apply() end
	end
end

-- Цвет RGB вложенной таблицы (хранятся только != 1.0; наследуются из мастера) --
local function gColor(path)
	return function()
		local t = tableAt(path) or {}
		return t.colorR or 1, t.colorG or 1, t.colorB or 1
	end
end
local function sColor(path, apply)
	return function(_, r, g, b)
		Profiles.SetOption(path, "colorR", r)
		Profiles.SetOption(path, "colorG", g)
		Profiles.SetOption(path, "colorB", b)
		save()
		if apply then apply() end
	end
end

--------------------------------------------------------------------------------
-- Справочники для select
--------------------------------------------------------------------------------

local SCROLL_AREA_ORDER = { "Incoming", "Outgoing", "Notification", "Static" }
local function areaValues()
	return {
		Incoming     = L.MSG_INCOMING,
		Outgoing     = L.MSG_OUTGOING,
		Notification = L.MSG_NOTIFICATION,
		Static       = L.MSG_STATIC,
	}
end

-- Значения-дропдауны: КЛЮЧ = хранимое значение (не трогать), знач. = локализ. подпись.
local NORMAL_STYLES = { Straight = L.STYLE_STRAIGHT, Static = L.STYLE_STATIC }
local STICKY_STYLES = { Pow = L.STYLE_POW, Static = L.STYLE_STATIC }
local DIRECTIONS    = { Up = L.DIR_UP, Down = L.DIR_DOWN }

-- textAlignIndex: 1=left 2=center 3=right; в UI — буквенные ключи.
local ALIGN_VALUES = { L = L.ALIGN_LEFT, C = L.ALIGN_CENTER, R = L.ALIGN_RIGHT }
-- Сторона, с которой к строке приклеена иконка способности. Значение хранится
-- в профиле ("Left"/"Right") и читается обоими движками; контрола у него до сих
-- пор не было, хотя дефолтный профиль его выставляет.
local ICON_ALIGN_VALUES = { Left = L.ALIGN_LEFT, Right = L.ALIGN_RIGHT }
local ALIGN_LETTER = { [1] = "L", [2] = "C", [3] = "R" }
local ALIGN_INDEX  = { L = 1, C = 2, R = 3 }
local function gAlign(path, field)
	return function()
		local t = tableAt(path)
		return ALIGN_LETTER[t and t[field]] or "C"
	end
end
local function sAlign(path, field)
	return function(_, letter)
		Profiles.SetOption(path, field, ALIGN_INDEX[letter] or 2)
		save(); refreshAreas()
	end
end

--------------------------------------------------------------------------------
-- Вкладка General
--------------------------------------------------------------------------------

local function generalGroup()
	return { type = "group", name = L.OPT_TAB_GENERAL, order = 1, args = {
		enabled = { type = "toggle", name = L.OPT_ENABLE_ADDON, order = 1,
			get = function() return not Profiles.IsModDisabled() end,
			set = function(_, v) Profiles.SetOptionUserDisabled(not v) end },
		animationSpeed = { type = "range", name = L.OPT_ANIMATION_SPEED, order = 2,
			min = 50, max = 300, step = 5,
			get = gScalar("animationSpeed", 100), set = sScalar("animationSpeed", refreshAreas) },
		legacyEngine = { type = "toggle", name = L.OPT_LEGACY_ENGINE, desc = L.OPT_LEGACY_ENGINE_DESC, order = 3,
			get = gBool("legacyEngine"), set = sBool("legacyEngine", refreshEngine) },
		moveAreas = { type = "execute", name = L.OPT_MOVE_AREAS, desc = L.OPT_MOVE_AREAS_DESC, order = 4,
			func = function()
				-- закрываем окно настроек, чтобы ручки-оверлеи были доступны для драга
				if MikSBT.Options then MikSBT.Options.Close() end
				if MikSBT.Mover then MikSBT.Mover.Enter() end
			end },

		hNum = { type = "header", name = L.OPT_H_NUMBER_FORMAT, order = 10 },
		shortenNumbers = { type = "toggle", name = L.OPT_ABBREVIATE, order = 11,
			get = gBool("shortenNumbers"), set = sBool("shortenNumbers") },
		shortenNumberPrecision = { type = "range", name = L.OPT_ABBREV_PRECISION, order = 12,
			min = 0, max = 2, step = 1,
			get = gScalar("shortenNumberPrecision", 0), set = sScalar("shortenNumberPrecision") },
		groupNumbers = { type = "toggle", name = L.OPT_GROUP_DIGITS, order = 13,
			get = gBool("groupNumbers"), set = sBool("groupNumbers") },

		hThresh = { type = "header", name = L.OPT_H_THRESHOLDS, order = 20 },
		damageThreshold = { type = "range", name = L.OPT_DAMAGE_THRESHOLD, order = 21,
			min = 0, max = 5000, step = 50,
			get = gScalar("damageThreshold", 0), set = sScalar("damageThreshold") },
		healThreshold = { type = "range", name = L.OPT_HEAL_THRESHOLD, order = 22,
			min = 0, max = 5000, step = 50,
			get = gScalar("healThreshold", 0), set = sScalar("healThreshold") },
		powerThreshold = { type = "range", name = L.OPT_POWER_THRESHOLD, order = 23,
			min = 0, max = 5000, step = 50,
			get = gScalar("powerThreshold", 0), set = sScalar("powerThreshold") },
		cooldownThreshold = { type = "range", name = L.OPT_COOLDOWN_THRESHOLD, order = 24,
			min = 0, max = 60, step = 1,
			get = gScalar("cooldownThreshold", 5), set = sScalar("cooldownThreshold") },

		-- Мерж и окна throttle (Main): настройки были в профиле с самого начала,
		-- но кода под окна не было, а трейлер нельзя было убрать.
		hSpam = { type = "header", name = L.OPT_H_SPAM, order = 25 },
		mergeTrailer = { type = "toggle", name = L.OPT_MERGE_TRAILER, desc = L.OPT_MERGE_TRAILER_DESC,
			order = 25.1,
			get = gFlagEnabled("hideMergeTrailer"), set = sFlagEnabled("hideMergeTrailer") },
		dotThrottleDuration = { type = "range", name = L.OPT_DOT_THROTTLE, desc = L.OPT_THROTTLE_DESC,
			order = 25.2, min = 0, max = 10, step = 0.5,
			get = gScalar("dotThrottleDuration", 3), set = sScalar("dotThrottleDuration") },
		hotThrottleDuration = { type = "range", name = L.OPT_HOT_THROTTLE, desc = L.OPT_THROTTLE_DESC,
			order = 25.3, min = 0, max = 10, step = 0.5,
			get = gScalar("hotThrottleDuration", 3), set = sScalar("hotThrottleDuration") },
		powerThrottleDuration = { type = "range", name = L.OPT_POWER_THROTTLE, desc = L.OPT_THROTTLE_DESC,
			order = 25.4, min = 0, max = 10, step = 0.5,
			get = gScalar("powerThrottleDuration", 3), set = sScalar("powerThrottleDuration") },

		hDisp = { type = "header", name = L.OPT_H_DISPLAY, order = 30 },
		textShadow = { type = "toggle", name = L.OPT_TEXT_SHADOW, order = 31,
			get = gFlagEnabled("textShadowingDisabled"), set = sFlagEnabled("textShadowingDisabled", refreshAreas) },
		stickyCrits = { type = "toggle", name = L.OPT_STICKY_CRITS, order = 32,
			get = gFlagEnabled("stickyCritsDisabled"), set = sFlagEnabled("stickyCritsDisabled") },
		sounds = { type = "toggle", name = L.OPT_SOUNDS, order = 33,
			get = gFlagEnabled("soundsDisabled"), set = sFlagEnabled("soundsDisabled") },
		-- Оба движка читают этот флаг с самого начала, но записать его было
		-- нечем: контрола не существовало ни здесь, ни в плоской форме.
		skillIcons = { type = "toggle", name = L.OPT_SKILL_ICONS, order = 33.5,
			get = gFlagEnabled("skillIconsDisabled"), set = sFlagEnabled("skillIconsDisabled") },
		skillNames = { type = "toggle", name = L.OPT_SKILL_NAMES, order = 33.6,
			get = gFlagEnabled("skillNamesDisabled"), set = sFlagEnabled("skillNamesDisabled") },
		showAllPowerGains = { type = "toggle", name = L.OPT_SHOW_POWER, order = 34,
			get = gBool("showAllPowerGains"), set = sBool("showAllPowerGains") },

		hTest = { type = "header", name = L.OPT_H_TEST, order = 40 },
		test = { type = "execute", name = L.OPT_SHOW_TEST, order = 41,
			func = function() if MikSBT.Config and MikSBT.Config.Demo then MikSBT.Config.Demo() end end },
	} }
end

--------------------------------------------------------------------------------
-- Вкладка Scroll Areas (навигация select по областям)
--------------------------------------------------------------------------------

local function areaArgs(area)
	local base = "scrollAreas." .. area
	return {
		enabled = { type = "toggle", name = L.OPT_ENABLED, order = 1,
			get = gSubEnabled(base), set = sSubEnabled(base, refreshAreas) },
		offsetX = { type = "range", name = L.OPT_OFFSET_X, order = 2, min = -800, max = 800, step = 5,
			get = gField(base, "offsetX", 0), set = sField(base, "offsetX", refreshAreas) },
		offsetY = { type = "range", name = L.OPT_OFFSET_Y, order = 3, min = -500, max = 500, step = 5,
			get = gField(base, "offsetY", 0), set = sField(base, "offsetY", refreshAreas) },
		scrollWidth = { type = "range", name = L.OPT_WIDTH, order = 4, min = 20, max = 600, step = 10,
			desc = legacyDesc(nil), disabled = legacyOnly,
			get = gField(base, "scrollWidth", 40), set = sField(base, "scrollWidth", refreshAreas) },
		scrollHeight = { type = "range", name = L.OPT_HEIGHT, order = 5, min = 50, max = 600, step = 10,
			get = gField(base, "scrollHeight", 260), set = sField(base, "scrollHeight", refreshAreas) },
		-- Поправки размера ОТНОСИТЕЛЬНЫЕ: общий размер задаётся на вкладке Fonts,
		-- здесь — насколько эта зона крупнее или мельче общего. refreshAreas
		-- обязателен, как у любого поля зоны: первая правка создаёт зоне свою
		-- таблицу в профиле, а Animations держит прежнюю, пока его не обновят.
		normalFontSizeAdjust = { type = "range", name = L.OPT_SIZE_ADJUST, order = 5.4,
			min = -20, max = 20, step = 1, desc = L.OPT_SIZE_ADJUST_DESC,
			get = gField(base, "normalFontSizeAdjust", 0),
			set = sField(base, "normalFontSizeAdjust", refreshAreas) },
		critFontSizeAdjust = { type = "range", name = L.OPT_CRIT_SIZE_ADJUST, order = 5.5,
			min = -20, max = 20, step = 1, desc = L.OPT_SIZE_ADJUST_DESC,
			get = gField(base, "critFontSizeAdjust", 0),
			set = sField(base, "critFontSizeAdjust", refreshAreas) },
		iconAlign = { type = "select", name = L.OPT_ICON_ALIGN, order = 5.6, values = ICON_ALIGN_VALUES,
			get = gField(base, "iconAlign", "Left"), set = sField(base, "iconAlign", refreshAreas) },
		skillIcons = { type = "toggle", name = L.OPT_SKILL_ICONS, order = 5.7,
			get = gFlagEnabledAt(base, "skillIconsDisabled"),
			set = sFlagEnabledAt(base, "skillIconsDisabled", refreshAreas) },
		skillNames = { type = "toggle", name = L.OPT_SKILL_NAMES, order = 5.8,
			get = gFlagEnabledAt(base, "skillNamesDisabled"),
			set = sFlagEnabledAt(base, "skillNamesDisabled", refreshAreas) },
		animationStyle = { type = "select", name = L.OPT_ANIM_STYLE, order = 6, values = NORMAL_STYLES,
			desc = legacyDesc(nil), disabled = legacyOnly,
			get = gField(base, "animationStyle", "Straight"), set = sField(base, "animationStyle", refreshAreas) },
		direction = { type = "select", name = L.OPT_DIRECTION, order = 7, values = DIRECTIONS,
			get = gField(base, "direction", "Down"), set = sField(base, "direction", refreshAreas) },
		textAlign = { type = "select", name = L.OPT_TEXT_ALIGN, order = 8, values = ALIGN_VALUES,
			get = gAlign(base, "textAlignIndex"), set = sAlign(base, "textAlignIndex") },

		hSticky = { type = "header", name = L.OPT_H_STICKY, order = 20 },
		stickyAnimationStyle = { type = "select", name = L.OPT_STICKY_STYLE, order = 21, values = STICKY_STYLES,
			desc = legacyDesc(nil), disabled = legacyOnly,
			get = gField(base, "stickyAnimationStyle", "Pow"), set = sField(base, "stickyAnimationStyle", refreshAreas) },
		stickyDirection = { type = "select", name = L.OPT_STICKY_DIRECTION, order = 22, values = DIRECTIONS,
			desc = legacyDesc(nil), disabled = legacyOnly,
			get = gField(base, "stickyDirection", "Down"), set = sField(base, "stickyDirection", refreshAreas) },
	}
end

local function areasGroup()
	local labels = areaValues()
	local args = {}
	for i, area in ipairs(SCROLL_AREA_ORDER) do
		args[area] = { type = "group", name = labels[area] or area, order = i, args = areaArgs(area) }
	end
	return { type = "group", name = L.OPT_TAB_SCROLL_AREAS, order = 2, childGroups = "select", args = args }
end

--------------------------------------------------------------------------------
-- Вкладка Fonts (размер, прозрачность, семейство и обводка — всё доходит до формата строки)
--------------------------------------------------------------------------------

-- Семейства шрифта из реестра Media; "Default" — шрифт самого виджета.
local function fontValues()
	local values = {}
	for name in MikSBT.Media.IterateFonts() do
		values[name] = (name == L.DEFAULT_FONT_NAME) and L.OPT_FONT_DEFAULT or name
	end
	return values
end

-- Обводка хранится индексом MikSBT (1 нет, 2 тонкая, 3 толстая; 4-6 — они же
-- монохромом), в списке — строковые ключи, как у выравнивания.
local OUTLINE_VALUES = { NONE = L.OPT_OUTLINE_NONE, THIN = L.OPT_OUTLINE_THIN, THICK = L.OPT_OUTLINE_THICK }
local OUTLINE_KEY    = { "NONE", "THIN", "THICK", "NONE", "THIN", "THICK" }
local OUTLINE_INDEX  = { NONE = 1, THIN = 2, THICK = 3 }
local function gOutline(field)
	return function() return OUTLINE_KEY[tonumber(cur()[field]) or 1] or "NONE" end
end
local function sOutline(field)
	return function(_, key)
		Profiles.SetOption(nil, field, OUTLINE_INDEX[key] or 1)
		save(); refreshAreas()
	end
end

local function fontsGroup()
	return { type = "group", name = L.OPT_TAB_FONTS, order = 3, args = {
		hNormal = { type = "header", name = L.OPT_H_NORMAL, order = 1 },
		normalFontSize = { type = "range", name = L.OPT_SIZE, order = 2, min = 8, max = 72, step = 1,
			get = gScalar("normalFontSize", 18), set = sScalar("normalFontSize", refreshAreas) },
		normalFontAlpha = { type = "range", name = L.OPT_OPACITY, order = 3, min = 10, max = 100, step = 5,
			get = gScalar("normalFontAlpha", 100), set = sScalar("normalFontAlpha", refreshAreas) },
		normalFontName = { type = "select", name = L.OPT_FONT, order = 4, values = fontValues(),
			get = gScalar("normalFontName", L.DEFAULT_FONT_NAME), set = sScalar("normalFontName", refreshAreas) },
		normalOutline = { type = "select", name = L.OPT_OUTLINE, order = 5, values = OUTLINE_VALUES,
			get = gOutline("normalOutlineIndex"), set = sOutline("normalOutlineIndex") },

		hCrit = { type = "header", name = L.OPT_H_CRITICAL, order = 10 },
		critFontSize = { type = "range", name = L.OPT_CRIT_SIZE, order = 11, min = 8, max = 72, step = 1,
			get = gScalar("critFontSize", 26), set = sScalar("critFontSize", refreshAreas) },
		critFontAlpha = { type = "range", name = L.OPT_CRIT_OPACITY, order = 12, min = 10, max = 100, step = 5,
			get = gScalar("critFontAlpha", 100), set = sScalar("critFontAlpha", refreshAreas) },
		critFontName = { type = "select", name = L.OPT_FONT, order = 13, values = fontValues(),
			get = gScalar("critFontName", L.DEFAULT_FONT_NAME), set = sScalar("critFontName", refreshAreas) },
		critOutline = { type = "select", name = L.OPT_OUTLINE, order = 14, values = OUTLINE_VALUES,
			get = gOutline("critOutlineIndex"), set = sOutline("critOutlineIndex") },
	} }
end

--------------------------------------------------------------------------------
-- Вкладка Colors
--------------------------------------------------------------------------------

-- Десять типов повреждения Allods (ENUM_SubElement_...). Порядок — как в enum.
local SCHOOLS  = { "physical", "fire", "cold", "lightning", "holy", "shadow",
	"astral", "poison", "disease", "acid" }
-- Частичные эффекты, которые движок Allods действительно сообщает.
-- crushing здесь нет (нет механики), overkill нет (есть только флаг lethal).
local PARTIALS = { "absorb", "block", "resist", "parry", "glancing", "overheal" }

-- Локализованное имя школы/эффекта по ключу (SCHOOL_PHYSICAL / PARTIAL_ABSORB …);
-- фолбэк на cap(key), если строки нет.
local function schoolName(s)  local v = L["SCHOOL_"  .. string.upper(s)]; return (v and v:sub(1, 1) ~= "?") and v or cap(s) end
local function partialName(p) local v = L["PARTIAL_" .. string.upper(p)]; return (v and v:sub(1, 1) ~= "?") and v or cap(p) end

local function colorsGroup()
	local args = {
		hSchools = { type = "header", name = L.OPT_H_SCHOOLS, order = 1 },
		-- Выключен по умолчанию: включённым он перекрасил бы входящий урон из
		-- красного в серый «физический», то есть поменял бы вид без спроса.
		colorByDamageSchool = { type = "toggle", name = L.OPT_COLOR_BY_SCHOOL, order = 1.5,
			desc = L.OPT_COLOR_BY_SCHOOL_DESC,
			get = gBool("colorByDamageSchool"), set = sBool("colorByDamageSchool") },
	}
	for i, s in ipairs(SCHOOLS) do
		args["school_" .. s] = { type = "color", name = schoolName(s), order = 1 + i,
			get = gColor(s), set = sColor(s) }
	end
	-- Частичные эффекты: тумблер + ТЕКСТ хвоста. Цветового свотча здесь больше
	-- нет — строку красит один цвет целиком (WidgetTextView), покрасить один
	-- хвост отдельно нельзя ни в одном из двух движков.
	args.hPartials = { type = "header", name = L.OPT_H_PARTIALS, order = 20 }
	for i, p in ipairs(PARTIALS) do
		local pname = partialName(p)
		args["partialOn_" .. p] = { type = "toggle", name = string.format(L.OPT_PARTIAL_ENABLED, pname),
			order = 20 + i * 2,
			get = gSubEnabled(p), set = sSubEnabled(p) }
		args["partialText_" .. p] = { type = "input", name = pname, order = 20 + i * 2 + 1,
			desc = L.OPT_PARTIAL_TRAILER_DESC,
			get = gField(p, "trailer", ""), set = sField(p, "trailer") }
	end
	return { type = "group", name = L.OPT_TAB_COLORS, order = 4, args = args }
end

--------------------------------------------------------------------------------
-- Вкладка Events (навигация tree по категориям)
--------------------------------------------------------------------------------

local function eventGroup(key, ord)
	local base = "events." .. key
	-- name = key: техн. идентификатор события (INCOMING_DAMAGE и т.п.), не переводим.
	return { type = "group", name = key, order = ord, inline = true, args = {
		enabled = { type = "toggle", name = L.OPT_ENABLED, order = 1,
			get = gSubEnabled(base), set = sSubEnabled(base) },
		scrollArea = { type = "select", name = L.OPT_AREA, order = 2, values = areaValues(),
			get = gField(base, "scrollArea", "Notification"), set = sField(base, "scrollArea") },
		message = { type = "input", name = L.OPT_MESSAGE, order = 3,
			get = gField(base, "message", ""), set = sField(base, "message") },
		color = { type = "color", name = L.OPT_COLOR, order = 4, get = gColor(base), set = sColor(base) },
	} }
end

local function eventsGroup()
	-- мастер и профиль вместе: событие, которое есть только в профиле, тоже правится
	local keys = Profiles.MergedKeys("events")

	local cats = {
		incoming      = { type = "group", name = L.MSG_INCOMING,     order = 1, args = {} },
		outgoing      = { type = "group", name = L.MSG_OUTGOING,     order = 2, args = {} },
		pet           = { type = "group", name = L.OPT_PET,          order = 3, args = {} },
		notifications = { type = "group", name = L.MSG_NOTIFICATION, order = 4, args = {} },
		other         = { type = "group", name = L.OPT_OTHER,        order = 5, args = {} },
	}
	local counts = {}
	for _, key in ipairs(keys) do
		local bucket =
			(string.match(key, "^INCOMING_") or string.match(key, "^SELF_")) and "incoming"
			or string.match(key, "^OUTGOING_") and "outgoing"
			or string.match(key, "^PET_") and "pet"
			or string.match(key, "^NOTIFICATION_") and "notifications"
			or "other"
		counts[bucket] = (counts[bucket] or 0) + 1
		cats[bucket].args["e_" .. key] = eventGroup(key, counts[bucket])
	end

	local args = {}
	for k, g in pairs(cats) do
		if next(g.args) then args[k] = g end
	end
	return { type = "group", name = L.OPT_TAB_EVENTS, order = 5, childGroups = "tree", args = args }
end

--------------------------------------------------------------------------------
-- Вкладка Triggers (навигация select)
--------------------------------------------------------------------------------

local function triggerGroup(key, ord)
	local base = "triggers." .. key
	-- name = key: имя триггера (задаётся пользователем), не переводим.
	return { type = "group", name = key, order = ord, args = {
		enabled = { type = "toggle", name = L.OPT_ENABLED, order = 1,
			get = gSubEnabled(base), set = sSubEnabled(base, refreshTriggers) },
		message = { type = "input", name = L.OPT_MESSAGE, order = 2,
			get = gField(base, "message", ""), set = sField(base, "message", refreshTriggers) },
		scrollArea = { type = "select", name = L.OPT_AREA, order = 3, values = areaValues(),
			get = gField(base, "scrollArea", "Notification"), set = sField(base, "scrollArea", refreshTriggers) },
		color = { type = "color", name = L.OPT_COLOR, order = 4, get = gColor(base), set = sColor(base, refreshTriggers) },
		fontSize = { type = "range", name = L.OPT_FONT_SIZE, order = 5, min = 8, max = 72, step = 1,
			get = gField(base, "fontSize", 28), set = sField(base, "fontSize", refreshTriggers) },

		hAdv = { type = "header", name = L.OPT_H_ADVANCED, order = 10 },
		mainEvents = { type = "input", name = L.OPT_MAIN_EVENTS, order = 11, multiline = 2,
			get = gField(base, "mainEvents", ""), set = sField(base, "mainEvents", refreshTriggers) },
		exceptions = { type = "input", name = L.OPT_EXCEPTIONS, order = 12, multiline = 2,
			get = gField(base, "exceptions", ""), set = sField(base, "exceptions", refreshTriggers) },
	} }
end

local function triggersGroup()
	-- Ключи мастера и профиля вместе — тот же набор, что видит движок
	-- (Triggers.UpdateTriggers): триггер, добавленный в профиль копией профиля
	-- или правкой конфига, обязан быть виден и здесь.
	local keys = Profiles.MergedKeys("triggers")

	local args = {}
	if #keys == 0 then
		args.none = { type = "description", name = L.OPT_NO_TRIGGERS, order = 1 }
	else
		for i, key in ipairs(keys) do args[key] = triggerGroup(key, i) end
	end
	return { type = "group", name = L.OPT_TAB_TRIGGERS, order = 6, childGroups = "select", args = args }
end

--------------------------------------------------------------------------------
-- Вкладка Profiles
--------------------------------------------------------------------------------

local newProfileName = ""

local function profilesGroup()
	return { type = "group", name = L.OPT_TAB_PROFILES, order = 7, args = {
		current = { type = "select", name = L.OPT_CURRENT_PROFILE, order = 1,
			values = function()
				local t, sv = {}, Profiles.savedVariables
				if sv and sv.profiles then for name in pairs(sv.profiles) do t[name] = name end end
				return t
			end,
			get = function() local sv = Profiles.savedVariables; return sv and sv.current end,
			-- reopen: страница уже нарисована значениями прежнего профиля, а
			-- AceConfigDialog-Allods намеренно её не пересобирает.
			set = function(_, k) Profiles.SelectProfile(k); refreshProfile() end },

		hNew = { type = "header", name = L.OPT_H_CREATE, order = 10 },
		newName = { type = "input", name = L.OPT_NEW_PROFILE_NAME, order = 11,
			get = function() return newProfileName end,
			set = function(_, v) newProfileName = v or "" end },
		create = { type = "execute", name = L.OPT_CREATE_COPY, order = 12,
			func = function()
				local sv = Profiles.savedVariables
				if sv and newProfileName ~= "" and not (sv.profiles and sv.profiles[newProfileName]) then
					Profiles.CopyProfile(sv.current, newProfileName)
					Profiles.SelectProfile(newProfileName)
					newProfileName = ""
					refreshProfile()
				end
			end },

		hManage = { type = "header", name = L.OPT_H_MANAGE, order = 20 },
		reset = { type = "execute", name = L.OPT_RESET_PROFILE, order = 21,
			confirm = true, confirmText = L.OPT_RESET_CONFIRM,
			func = function() Profiles.ResetProfile(); refreshProfile() end },
		deleteName = { type = "select", name = L.OPT_DELETE_PROFILE, order = 22, confirm = true,
			values = function()
				local t, sv = {}, Profiles.savedVariables
				if sv and sv.profiles then
					for name in pairs(sv.profiles) do
						if name ~= "Default" and name ~= sv.current then t[name] = name end
					end
				end
				return t
			end,
			get = function() return nil end,
			-- reopen: иначе удалённый профиль остаётся в выпадающем списке
			set = function(_, k) Profiles.DeleteProfile(k); reopen() end },
	} }
end

--------------------------------------------------------------------------------
-- Сборка корневой таблицы
--------------------------------------------------------------------------------

local function buildOptions()
	return {
		type = "group",
		name = "ModernSBT " .. tostring(ADDON_VERSION),
		childGroups = "tab",
		args = {
			general  = generalGroup(),
			areas    = areasGroup(),
			fonts    = fontsGroup(),
			colors   = colorsGroup(),
			events   = eventsGroup(),
			triggers = triggersGroup(),
			profiles = profilesGroup(),
		},
	}
end

--------------------------------------------------------------------------------
-- Регистрация / backend / открытие
--------------------------------------------------------------------------------

local registered = false

local function lib(name) return LibStub and LibStub(name, true) end

-- Привязать AceGUI к host-форме аддона (один раз). mainForm должен существовать.
function module.SetupBackend()
	if module._backendReady then return true end
	local AceGUI = lib("AceGUI-Allods")
	local be = AceGUI and AceGUI.AllodsBackend
	if not be then log("[options] AceGUI-Allods backend unavailable"); return false end
	if not mainForm then return false end
	local host = mainForm:GetChildUnchecked("AceGUIHost", false)
	if not host then log("[options] AceGUIHost not found in MainForm"); return false end
	be:SetHost(host)
	be:RegisterReactions()
	module._backendReady = true
	return true
end

function module.Register()
	if registered then return true end
	local AceConfig = lib("AceConfig-3.0")
	if not AceConfig then log("[options] AceConfig-3.0 unavailable"); return false end
	-- Таблицу отдаём ФУНКЦИЕЙ, а не готовым значением: AceConfigRegistry зовёт её
	-- на каждом открытии окна (AceConfigDialog берёт getter один раз в Open), и
	-- списки — зоны, события, триггеры — пересобираются по текущему профилю.
	-- Со статической таблицей триггер, появившийся в профиле после загрузки
	-- аддона, во вкладке не показывался бы до перезагрузки UI.
	AceConfig:RegisterOptionsTable(APPNAME, buildOptions)
	-- Окно шире дефолтных 360px: 7 вкладок делят ширину поровну ((W-8)/7), а на
	-- узких табах одиночные слова ("General"/"Trigger"/"Profiles") не переносятся
	-- и обрезались. ~680px даёт ~95px на таб — подписи влезают.
	local dialog = lib("AceConfigDialog-Allods")
	if dialog and dialog.SetDefaultSize then dialog:SetDefaultSize(APPNAME, 680, 460) end
	registered = true
	return true
end

function module.Init()
	module.SetupBackend()
	module.Register()
end

function module.Open()
	if not module.SetupBackend() then chatSay(L.MSG_CONFIG_UNAVAILABLE); return end
	if not module.Register() then return end
	local dialog = lib("AceConfigDialog-Allods")
	if dialog then dialog:Open(APPNAME) end
end

function module.Close()
	flushSave()
	local dialog = lib("AceConfigDialog-Allods")
	if dialog then dialog:Close(APPNAME) end
end
