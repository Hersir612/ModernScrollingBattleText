-- SPDX-License-Identifier: GPL-3.0-or-later
--------------------------------------------------------------------------------
-- Profiles.lua — настройки на differential-каскаде (порт MSBTProfiles.lua, D5).
--
-- Механизм 1:1 из upstream: каждый сохранённый профиль — РАЗНОСТНАЯ (sparse)
-- таблица; недостающие поля наследуются из masterProfile через metatable __index.
-- pairs() видит только rawget-ключи => сохраняем лишь отличия от дефолтов.
--
-- Allods-адаптация: персист через userMods.{Get,Set}GlobalConfigSection
-- (вместо WoW SavedVariables). masterProfile — 4 scroll area и те семейства
-- событий, что порождает вход Allods; ключи механик WoW (комбо-очки, честь,
-- репутация и т. п.) не перенесены — их нечему порождать.
--------------------------------------------------------------------------------

local module = {}
MikSBT.Profiles = module

local L            = MikSBT.translations
local EraseTable   = MikSBT.EraseTable
local CopyTable    = MikSBT.CopyTable
local SplitString  = MikSBT.SplitString

local SV_PROFILES = "ModernSBT_Profiles"
local SV_MEDIA    = "ModernSBT_Media"
local DEFAULT_PROFILE_NAME = "Default"

--------------------------------------------------------------------------------
-- Differential-каскад (порт verbatim)
--------------------------------------------------------------------------------

-- Карта «разностная таблица -> её мастер». Ключи СЛАБЫЕ: смена профиля больше
-- не вычищает карту целиком (это оставляло таблицы прежнего профиля с рабочей
-- метатаблицей, но без записи — а такую таблицу роняет любое чтение
-- унаследованного поля, и живые ссылки на них держат Animations.scrollAreas и
-- Triggers). Запись уходит сама, когда таблицу забирает сборщик мусора.
local differentialMap = setmetatable({}, { __mode = "k" })
-- Читаем мастера через локальную переменную: у «осиротевшей» таблицы наследовать
-- нечего, и это должно давать nil, а не падение на индексации nil.
local differential_mt = { __index = function(t, k)
	local master = differentialMap[t]
	if not master then return nil end
	return master[k]
end }
local differentialCache = {}

local savedVariables   -- { profiles = { name -> sparse }, userDisabled, current }
local savedMedia       -- { fonts = {}, sounds = {} }
local currentProfile
local pathTable = {}

--------------------------------------------------------------------------------
-- masterProfile — дефолты (репрезентативный набор Фазы 1)
--------------------------------------------------------------------------------

local masterProfile = {
	-- Scroll areas -----------------------------------------------------------
	scrollAreas = {
		Incoming = {
			-- текст ВЛЕВО (фикс. левый край) + иконка слева -> постоянный зазор
			-- иконки до текста (правый край right-align плавал бы по ширине).
			name = L.MSG_INCOMING, offsetX = -320, offsetY = 120,
			animationStyle = "Straight", direction = "Down",
			textAlignIndex = 1, stickyTextAlignIndex = 1,
			stickyAnimationStyle = "Pow", stickyDirection = "Down", stickyBehavior = "Normal",
			scrollHeight = 260, scrollWidth = 40,
			-- Входящее мельче исходящего: своя боль — фон, чужой урон — акцент.
			-- Поправка ОТНОСИТЕЛЬНАЯ (к critFontSize/normalFontSize профиля),
			-- поэтому общий ползунок размера продолжает работать и сохраняет
			-- разницу зон. Раньше разница была зашита абсолютом прямо в события
			-- (fontSize = 22/26), и ползунок не влиял ни на один крит.
			critFontSizeAdjust = -4,
		},
		Outgoing = {
			-- зеркально: текст ВПРАВО (фикс. правый край) + иконка справа.
			name = L.MSG_OUTGOING, offsetX = 320, offsetY = 120,
			animationStyle = "Straight", direction = "Down",
			textAlignIndex = 3, stickyTextAlignIndex = 3,
			stickyAnimationStyle = "Pow", stickyDirection = "Down", stickyBehavior = "Normal",
			iconAlign = "Right",
			scrollHeight = 260, scrollWidth = 40,
		},
		Notification = {
			-- центральный вывод состояний (баффы/дебаффы/бой/кулдауны/лут/триггеры)
			-- отключён по запросу: оставляем только левый Incoming и правый Outgoing.
			-- DisplayEvent/DisplayMessage сами выходят при disabled — глушит всё разом.
			name = L.MSG_NOTIFICATION, offsetX = 0, offsetY = 160, disabled = true,
			animationStyle = "Straight", direction = "Up",
			textAlignIndex = 2, stickyTextAlignIndex = 2,
			stickyAnimationStyle = "Pow", stickyDirection = "Down", stickyBehavior = "Normal",
			scrollHeight = 200, scrollWidth = 350,
		},
		Static = {
			name = L.MSG_STATIC, offsetX = 0, offsetY = 0, disabled = true,
			animationStyle = "Static", direction = "Up",
			textAlignIndex = 2, stickyTextAlignIndex = 2,
			stickyAnimationStyle = "Static", stickyDirection = "Up",
			scrollHeight = 125, scrollWidth = 100,
		},
	},

	-- Events (репрезентативные семейства; цвет: храним только != 1.0) ---------
	events = {
		-- входящий урон (красный)
		INCOMING_DAMAGE            = { scrollArea = "Incoming", message = "-%a", colorG = 0, colorB = 0 },
		INCOMING_DAMAGE_CRIT       = { scrollArea = "Incoming", message = "-%a!", colorG = 0, colorB = 0, isCrit = true },
		INCOMING_SPELL_DAMAGE      = { scrollArea = "Incoming", message = "%e  -%a", colorG = 0, colorB = 0 },
		INCOMING_SPELL_DAMAGE_CRIT = { scrollArea = "Incoming", message = "%e  -%a!", colorG = 0, colorB = 0, isCrit = true },
		INCOMING_SPELL_DOT         = { scrollArea = "Incoming", message = "%e  -%a", colorG = 0.5, colorB = 0.5 },
		INCOMING_SPELL_DOT_CRIT    = { scrollArea = "Incoming", message = "%e  -%a!", colorG = 0.5, colorB = 0.5, isCrit = true },

		-- исходящий урон (жёлтый/белый)
		OUTGOING_DAMAGE            = { scrollArea = "Outgoing", message = "%a", colorB = 0 },
		OUTGOING_DAMAGE_CRIT       = { scrollArea = "Outgoing", message = "%a!", colorB = 0, isCrit = true },
		OUTGOING_SPELL_DAMAGE      = { scrollArea = "Outgoing", message = "%e  %a", colorB = 0 },
		OUTGOING_SPELL_DAMAGE_CRIT = { scrollArea = "Outgoing", message = "%e  %a!", colorB = 0, isCrit = true },
		OUTGOING_SPELL_DOT         = { scrollArea = "Outgoing", message = "%e  %a", colorR = 0.9, colorB = 0.3 },
		OUTGOING_SPELL_DOT_CRIT    = { scrollArea = "Outgoing", message = "%e  %a!", colorR = 0.9, colorB = 0.3, isCrit = true },

		-- лечение (зелёный)
		INCOMING_HEAL              = { scrollArea = "Incoming", message = "+%a", colorR = 0, colorB = 0 },
		INCOMING_HEAL_CRIT         = { scrollArea = "Incoming", message = "+%a!", colorR = 0, colorB = 0, isCrit = true },
		OUTGOING_HEAL              = { scrollArea = "Outgoing", message = "+%a", colorR = 0, colorB = 0 },
		OUTGOING_HEAL_CRIT         = { scrollArea = "Outgoing", message = "+%a!", colorR = 0, colorB = 0, isCrit = true },
		SELF_HEAL                  = { scrollArea = "Incoming", message = "+%a", colorR = 0, colorB = 0 },
		SELF_HEAL_CRIT             = { scrollArea = "Incoming", message = "+%a!", colorR = 0, colorB = 0, isCrit = true },
		-- лечение способностью — с именем (%e). Почти любой хил несёт id действия,
		-- поэтому без *_CRIT-пар ниже крит лечения показывался как обычный.
		INCOMING_SPELL_HEAL        = { scrollArea = "Incoming", message = "%e +%a", colorR = 0, colorB = 0 },
		INCOMING_SPELL_HEAL_CRIT   = { scrollArea = "Incoming", message = "%e +%a!", colorR = 0, colorB = 0, isCrit = true },
		OUTGOING_SPELL_HEAL        = { scrollArea = "Outgoing", message = "%e +%a", colorR = 0, colorB = 0 },
		OUTGOING_SPELL_HEAL_CRIT   = { scrollArea = "Outgoing", message = "%e +%a!", colorR = 0, colorB = 0, isCrit = true },
		SELF_SPELL_HEAL            = { scrollArea = "Incoming", message = "%e +%a", colorR = 0, colorB = 0 },
		SELF_SPELL_HEAL_CRIT       = { scrollArea = "Incoming", message = "%e +%a!", colorR = 0, colorB = 0, isCrit = true },
		-- тики HoT (лечение баффом): с именем баффа, как DoT
		INCOMING_HOT               = { scrollArea = "Incoming", message = "%e +%a", colorR = 0.3, colorB = 0.3 },
		INCOMING_HOT_CRIT          = { scrollArea = "Incoming", message = "%e +%a!", colorR = 0.3, colorB = 0.3, isCrit = true },
		OUTGOING_HOT               = { scrollArea = "Outgoing", message = "%e +%a", colorR = 0.3, colorB = 0.3 },
		OUTGOING_HOT_CRIT          = { scrollArea = "Outgoing", message = "%e +%a!", colorR = 0.3, colorB = 0.3, isCrit = true },
		SELF_HOT                   = { scrollArea = "Incoming", message = "%e +%a", colorR = 0.3, colorB = 0.3 },
		SELF_HOT_CRIT              = { scrollArea = "Incoming", message = "%e +%a!", colorR = 0.3, colorB = 0.3, isCrit = true },

		-- промахи/уклонения. Парные *_SPELL_* обязательны: MissHandler вставляет
		-- _SPELL, когда у удара есть имя способности, и без этих ключей промах по
		-- спеллу (самый частый случай в бою) молча терялся на маршрутизации.
		INCOMING_MISS              = { scrollArea = "Incoming", message = L.EVT_MISS },
		OUTGOING_MISS              = { scrollArea = "Outgoing", message = L.EVT_MISS },
		OUTGOING_DODGE             = { scrollArea = "Outgoing", message = L.EVT_DODGE },
		OUTGOING_PARRY             = { scrollArea = "Outgoing", message = L.EVT_PARRY },
		INCOMING_DODGE             = { scrollArea = "Incoming", message = L.EVT_DODGE },
		INCOMING_PARRY             = { scrollArea = "Incoming", message = L.EVT_PARRY },
		INCOMING_SPELL_MISS        = { scrollArea = "Incoming", message = "%e  " .. L.EVT_MISS },
		OUTGOING_SPELL_MISS        = { scrollArea = "Outgoing", message = "%e  " .. L.EVT_MISS },
		INCOMING_SPELL_DODGE       = { scrollArea = "Incoming", message = "%e  " .. L.EVT_DODGE },
		OUTGOING_SPELL_DODGE       = { scrollArea = "Outgoing", message = "%e  " .. L.EVT_DODGE },
		INCOMING_SPELL_PARRY       = { scrollArea = "Incoming", message = "%e  " .. L.EVT_PARRY },
		OUTGOING_SPELL_PARRY       = { scrollArea = "Outgoing", message = "%e  " .. L.EVT_PARRY },

		-- уведомления: баффы/дебаффы
		NOTIFICATION_BUFF          = { scrollArea = "Notification", message = "+%e", colorB = 0 },
		NOTIFICATION_DEBUFF        = { scrollArea = "Notification", message = "-%e", colorG = 0, colorB = 0 },
		NOTIFICATION_BUFF_FADE     = { scrollArea = "Notification", message = "-%e", colorR = 0.6, colorG = 0.6, colorB = 0.6 },
		NOTIFICATION_DEBUFF_FADE   = { scrollArea = "Notification", message = "+%e", colorR = 0.6, colorG = 0.6, colorB = 0.6 },
		NOTIFICATION_BUFF_STACK    = { scrollArea = "Notification", message = "+%e (%a)", colorB = 0 },
		NOTIFICATION_DEBUFF_STACK  = { scrollArea = "Notification", message = "-%e (%a)", colorG = 0, colorB = 0 },

		-- бой
		NOTIFICATION_COMBAT_ENTER  = { scrollArea = "Notification", message = L.EVT_COMBAT_ENTER, colorB = 0 },
		NOTIFICATION_COMBAT_LEAVE  = { scrollArea = "Notification", message = L.EVT_COMBAT_LEAVE, colorB = 0 },

		-- промахи: resist/absorb (синтез из урона 0)
		INCOMING_RESIST            = { scrollArea = "Incoming", message = L.EVT_RESIST, colorR = 0.6, colorG = 0.6 },
		OUTGOING_RESIST            = { scrollArea = "Outgoing", message = L.EVT_RESIST, colorR = 0.6, colorG = 0.6 },
		INCOMING_ABSORB            = { scrollArea = "Incoming", message = L.EVT_ABSORB, colorR = 0.6, colorG = 0.6 },
		OUTGOING_ABSORB            = { scrollArea = "Outgoing", message = L.EVT_ABSORB, colorR = 0.6, colorG = 0.6 },
		INCOMING_SPELL_RESIST      = { scrollArea = "Incoming", message = "%e  " .. L.EVT_RESIST, colorR = 0.6, colorG = 0.6 },
		OUTGOING_SPELL_RESIST      = { scrollArea = "Outgoing", message = "%e  " .. L.EVT_RESIST, colorR = 0.6, colorG = 0.6 },
		INCOMING_SPELL_ABSORB      = { scrollArea = "Incoming", message = "%e  " .. L.EVT_ABSORB, colorR = 0.6, colorG = 0.6 },
		OUTGOING_SPELL_ABSORB      = { scrollArea = "Outgoing", message = "%e  " .. L.EVT_ABSORB, colorR = 0.6, colorG = 0.6 },
		-- полный блок щитом: урон 0, весь удар снят shieldBlock
		INCOMING_BLOCK             = { scrollArea = "Incoming", message = L.EVT_BLOCK, colorR = 0.6, colorG = 0.6 },
		OUTGOING_BLOCK             = { scrollArea = "Outgoing", message = L.EVT_BLOCK, colorR = 0.6, colorG = 0.6 },
		INCOMING_SPELL_BLOCK       = { scrollArea = "Incoming", message = "%e  " .. L.EVT_BLOCK, colorR = 0.6, colorG = 0.6 },
		OUTGOING_SPELL_BLOCK       = { scrollArea = "Outgoing", message = "%e  " .. L.EVT_BLOCK, colorR = 0.6, colorG = 0.6 },

		-- питомец: исходящее оранжевым, входящее красноватым (цвета оригинала).
		-- Промахи по питомцу не показываем: это шум, который оригинал выводит
		-- в ту же зону, что и промахи по самому игроку.
		PET_OUTGOING_DAMAGE             = { scrollArea = "Outgoing", message = L.EVT_PET .. " %a", colorG = 0.5, colorB = 0 },
		PET_OUTGOING_DAMAGE_CRIT        = { scrollArea = "Outgoing", message = L.EVT_PET .. " %a!", colorG = 0.5, colorB = 0, isCrit = true },
		PET_OUTGOING_SPELL_DAMAGE       = { scrollArea = "Outgoing", message = L.EVT_PET .. " %e  %a", colorG = 0.5, colorB = 0 },
		PET_OUTGOING_SPELL_DAMAGE_CRIT  = { scrollArea = "Outgoing", message = L.EVT_PET .. " %e  %a!", colorG = 0.5, colorB = 0, isCrit = true },
		PET_OUTGOING_SPELL_DOT          = { scrollArea = "Outgoing", message = L.EVT_PET .. " %e  %a", colorG = 0.5, colorB = 0 },
		PET_OUTGOING_SPELL_DOT_CRIT     = { scrollArea = "Outgoing", message = L.EVT_PET .. " %e  %a!", colorG = 0.5, colorB = 0, isCrit = true },
		PET_OUTGOING_MISS               = { scrollArea = "Outgoing", message = L.EVT_PET .. " " .. L.EVT_MISS, colorG = 0.5, colorB = 0 },
		PET_OUTGOING_DODGE              = { scrollArea = "Outgoing", message = L.EVT_PET .. " " .. L.EVT_DODGE, colorG = 0.5, colorB = 0 },
		PET_OUTGOING_PARRY              = { scrollArea = "Outgoing", message = L.EVT_PET .. " " .. L.EVT_PARRY, colorG = 0.5, colorB = 0 },
		PET_OUTGOING_RESIST             = { scrollArea = "Outgoing", message = L.EVT_PET .. " " .. L.EVT_RESIST, colorR = 0.6, colorG = 0.5, colorB = 0 },
		PET_OUTGOING_ABSORB             = { scrollArea = "Outgoing", message = L.EVT_PET .. " " .. L.EVT_ABSORB, colorR = 0.6, colorG = 0.5, colorB = 0 },
		PET_OUTGOING_BLOCK              = { scrollArea = "Outgoing", message = L.EVT_PET .. " " .. L.EVT_BLOCK, colorR = 0.6, colorG = 0.5, colorB = 0 },
		PET_OUTGOING_SPELL_MISS         = { scrollArea = "Outgoing", message = L.EVT_PET .. " %e  " .. L.EVT_MISS, colorG = 0.5, colorB = 0 },
		PET_OUTGOING_SPELL_DODGE        = { scrollArea = "Outgoing", message = L.EVT_PET .. " %e  " .. L.EVT_DODGE, colorG = 0.5, colorB = 0 },
		PET_OUTGOING_SPELL_PARRY        = { scrollArea = "Outgoing", message = L.EVT_PET .. " %e  " .. L.EVT_PARRY, colorG = 0.5, colorB = 0 },
		PET_OUTGOING_SPELL_RESIST       = { scrollArea = "Outgoing", message = L.EVT_PET .. " %e  " .. L.EVT_RESIST, colorR = 0.6, colorG = 0.5, colorB = 0 },
		PET_OUTGOING_SPELL_ABSORB       = { scrollArea = "Outgoing", message = L.EVT_PET .. " %e  " .. L.EVT_ABSORB, colorR = 0.6, colorG = 0.5, colorB = 0 },
		PET_OUTGOING_SPELL_BLOCK        = { scrollArea = "Outgoing", message = L.EVT_PET .. " %e  " .. L.EVT_BLOCK, colorR = 0.6, colorG = 0.5, colorB = 0 },
		-- Лечение питомца — весь набор, что строит HealHandler: без ключа событие
		-- отбрасывается на маршрутизации (хот питомца терялся целиком), а без
		-- парного _CRIT крит показывается обычной строкой.
		PET_OUTGOING_HEAL               = { scrollArea = "Outgoing", message = L.EVT_PET .. " +%a", colorR = 0.57, colorB = 0.57 },
		PET_OUTGOING_HEAL_CRIT          = { scrollArea = "Outgoing", message = L.EVT_PET .. " +%a!", colorR = 0.57, colorB = 0.57, isCrit = true },
		PET_OUTGOING_SPELL_HEAL         = { scrollArea = "Outgoing", message = L.EVT_PET .. " %e +%a", colorR = 0.57, colorB = 0.57 },
		PET_OUTGOING_SPELL_HEAL_CRIT    = { scrollArea = "Outgoing", message = L.EVT_PET .. " %e +%a!", colorR = 0.57, colorB = 0.57, isCrit = true },
		PET_OUTGOING_HOT                = { scrollArea = "Outgoing", message = L.EVT_PET .. " %e +%a", colorR = 0.57, colorB = 0.57 },
		PET_OUTGOING_HOT_CRIT           = { scrollArea = "Outgoing", message = L.EVT_PET .. " %e +%a!", colorR = 0.57, colorB = 0.57, isCrit = true },
		PET_INCOMING_DAMAGE             = { scrollArea = "Incoming", message = L.EVT_PET .. " -%a", colorG = 0.41, colorB = 0.41 },
		PET_INCOMING_DAMAGE_CRIT        = { scrollArea = "Incoming", message = L.EVT_PET .. " -%a!", colorG = 0.41, colorB = 0.41, isCrit = true },
		PET_INCOMING_SPELL_DAMAGE       = { scrollArea = "Incoming", message = L.EVT_PET .. " %e  -%a", colorG = 0.41, colorB = 0.41 },
		PET_INCOMING_SPELL_DAMAGE_CRIT  = { scrollArea = "Incoming", message = L.EVT_PET .. " %e  -%a!", colorG = 0.41, colorB = 0.41, isCrit = true },
		PET_INCOMING_SPELL_DOT          = { scrollArea = "Incoming", message = L.EVT_PET .. " %e  -%a", colorG = 0.41, colorB = 0.41 },
		PET_INCOMING_SPELL_DOT_CRIT     = { scrollArea = "Incoming", message = L.EVT_PET .. " %e  -%a!", colorG = 0.41, colorB = 0.41, isCrit = true },
		PET_INCOMING_HEAL               = { scrollArea = "Incoming", message = L.EVT_PET .. " +%a", colorR = 0.57, colorB = 0.57 },
		PET_INCOMING_HEAL_CRIT          = { scrollArea = "Incoming", message = L.EVT_PET .. " +%a!", colorR = 0.57, colorB = 0.57, isCrit = true },
		PET_INCOMING_SPELL_HEAL         = { scrollArea = "Incoming", message = L.EVT_PET .. " %e +%a", colorR = 0.57, colorB = 0.57 },
		PET_INCOMING_SPELL_HEAL_CRIT    = { scrollArea = "Incoming", message = L.EVT_PET .. " %e +%a!", colorR = 0.57, colorB = 0.57, isCrit = true },
		PET_INCOMING_HOT                = { scrollArea = "Incoming", message = L.EVT_PET .. " %e +%a", colorR = 0.57, colorB = 0.57 },
		PET_INCOMING_HOT_CRIT           = { scrollArea = "Incoming", message = L.EVT_PET .. " %e +%a!", colorR = 0.57, colorB = 0.57, isCrit = true },

		-- ресурсы (показ gated showAllPowerGains в Main)
		NOTIFICATION_POWER_GAIN    = { scrollArea = "Notification", message = "+%a %p", colorR = 0.4, colorG = 0.7, colorB = 1 },
		NOTIFICATION_POWER_LOSS    = { scrollArea = "Notification", message = "-%a %p", colorR = 0.4, colorG = 0.7, colorB = 1 },

		-- кулдауны / лут
		NOTIFICATION_COOLDOWN      = { scrollArea = "Notification", message = L.EVT_READY, colorB = 0 },
		NOTIFICATION_LOOT          = { scrollArea = "Notification", message = "+%e", colorR = 0.6, colorG = 0.8, colorB = 0.6 },
	},

	-- Триггеры: дефолтный low-health демонстрирует движок ---------------------
	triggers = {
		MSBT_TRIGGER_LOW_HEALTH = {
			scrollArea = "Notification", message = L.EVT_LOW_HEALTH,
			colorR = 1, colorG = 0.1, colorB = 0.1, fontSize = 28, alwaysSticky = true,
			mainEvents = "UNIT_HEALTH{unitID;;eq;;player;;threshold;;lt;;35}",
			exceptions = "recentlyFired;;lt;;5",
		},
	},

	-- Master font/animation --------------------------------------------------
	normalFontName = L.DEFAULT_FONT_NAME, normalOutlineIndex = 1, normalFontSize = 18, normalFontAlpha = 100,
	critFontName   = L.DEFAULT_FONT_NAME, critOutlineIndex   = 1, critFontSize   = 26, critFontAlpha   = 100,
	animationSpeed = 100,
	-- Движок анимации: false = дискретные слоты (RollList, нативные эффекты);
	-- true = классический покадровый MSBT (Animations.Tick). Тумблер в General.
	legacyEngine = false,

	-- Частичные эффекты { trailer[,disabled] } ---------------------------------
	-- Хвост дописывается к строке события: «-820 (180 resist)». Величины даёт
	-- само событие урона: absorb/barrier/shieldBlock/parry/resist — ЧИСЛА.
	-- Все, кроме overheal, по умолчанию выключены: включёнными они меняли бы
	-- вид боевого текста без спроса.
	--
	-- Цвета здесь больше не хранятся: строку красит один цвет целиком
	-- (ограничение WidgetTextView), отдельно покрасить хвост нельзя ни в одном
	-- движке. crushing убран — такой механики в Allods нет; overkill убран —
	-- событие сообщает только флаг lethal, величину превышения взять неоткуда.
	glancing = { trailer = L.PARTIAL_TRAILER_GLANCING, disabled = true },
	absorb   = { trailer = L.PARTIAL_TRAILER_ABSORB,   disabled = true },
	block    = { trailer = L.PARTIAL_TRAILER_BLOCK,    disabled = true },
	resist   = { trailer = L.PARTIAL_TRAILER_RESIST,   disabled = true },
	parry    = { trailer = L.PARTIAL_TRAILER_PARRY,    disabled = true },
	overheal = { trailer = L.PARTIAL_TRAILER_OVERHEAL },

	-- Цвета школ урона { colorR,colorG,colorB } ------------------------------
	-- Ключи — ДЕСЯТЬ типов повреждения Allods (ENUM_SubElement_...), а не школы
	-- WoW: frost/nature/arcane в этой игре не существуют, и раньше сюда не
	-- попадало ничего. Применяются только при colorByDamageSchool.
	physical  = { colorR = 0.9, colorG = 0.9, colorB = 0.9 },
	fire      = { colorR = 1,   colorG = 0.5, colorB = 0   },
	cold      = { colorR = 0.5, colorG = 1,   colorB = 1   },
	lightning = { colorR = 0.6, colorG = 0.6, colorB = 1   },
	holy      = { colorR = 1,   colorG = 0.9, colorB = 0.5 },
	shadow    = { colorR = 0.5, colorG = 0.3, colorB = 0.8 },
	astral    = { colorR = 1,   colorG = 0.5, colorB = 1   },
	poison    = { colorR = 0.3, colorG = 1,   colorB = 0.3 },
	disease   = { colorR = 0.7, colorG = 0.9, colorB = 0.4 },
	acid      = { colorR = 0.8, colorG = 1,   colorB = 0   },

	-- Throttle ---------------------------------------------------------------
	dotThrottleDuration = 3, hotThrottleDuration = 3, powerThrottleDuration = 3,
	throttleList = {},

	-- Spam control -----------------------------------------------------------
	mergeExclusions = {}, abilitySubstitutions = {}, abilitySuppressions = {},
	hideMergeTrailer = false,     -- хвост слитой строки «[N ударов, M критов]»
	damageThreshold = 0, healThreshold = 0, powerThreshold = 0,
	hideFullHoTOverheals = true,
	shortenNumbers = false, shortenNumberPrecision = 0, groupNumbers = false,

	-- Cooldowns / ресурсы ----------------------------------------------------
	cooldownThreshold = 5,        -- сек: КД короче — не уведомляем
	showAllPowerGains = false,    -- ресурсы (rage/mana) по умолчанию выключены
}

--------------------------------------------------------------------------------
-- Differential helpers (порт verbatim)
--------------------------------------------------------------------------------

local function RemoveEmptyDifferentials(currentTable)
	for fieldName, fieldValue in pairs(currentTable) do
		if type(fieldValue) == "table" then
			RemoveEmptyDifferentials(fieldValue)
			if not next(fieldValue) then
				differentialMap[fieldValue] = nil
				-- Метатаблицу снимаем ВМЕСТЕ с записью в карте: иначе таблица
				-- уходит в кэш «наполовину разностной», и переиспользование её
				-- там, где у мастера соответствующего поддерева нет (свой
				-- триггер, своя зона), даёт объект с __index, но без мастера.
				setmetatable(fieldValue, nil)
				differentialCache[#differentialCache + 1] = fieldValue
				currentTable[fieldName] = nil
			end
		end
	end
end

local function AssociateDifferentialTables(savedTable, masterTable)
	differentialMap[savedTable] = masterTable
	setmetatable(savedTable, differential_mt)
	for fieldName, fieldValue in pairs(savedTable) do
		if type(fieldValue) == "table" and type(masterTable[fieldName]) == "table" then
			AssociateDifferentialTables(fieldValue, masterTable[fieldName])
		end
	end
end

-- Установить опцию в текущий профиль с учётом разностной механики (порт).
local function SetOption(optionPath, optionName, optionValue, optionDefault)
	EraseTable(pathTable)
	if optionPath then SplitString(optionPath, "%.", pathTable) end

	local masterOption = masterProfile
	for _, fieldName in ipairs(pathTable) do
		masterOption = masterOption[fieldName]
		if not masterOption then break end
	end
	masterOption = masterOption and masterOption[optionName]

	local needsOverride = false
	if optionValue ~= masterOption then needsOverride = true end
	if (optionValue == false or optionValue == optionDefault) and not masterOption then
		needsOverride = false
	end
	-- nil поверх мастера true — это «выключить»: иначе тумблер, отдающий nil,
	-- не перебил бы включённое по умолчанию. Оригинал делает так при ЛЮБОМ
	-- непустом мастере и пишет false поверх строки или числа; здесь nil для
	-- них снимает переопределение, и поле снова читается из мастера.
	if optionValue == nil and masterOption == true then optionValue = false end

	local currentTable = currentProfile
	-- Walks down the defaults by path: a table, or nil past their end.
	---@type table?
	local masterTable = masterProfile

	if needsOverride and optionValue ~= nil then
		for _, fieldName in ipairs(pathTable) do
			if not rawget(currentTable, fieldName) then
				currentTable[fieldName] = table.remove(differentialCache) or {}
				if masterTable and masterTable[fieldName] then
					differentialMap[currentTable[fieldName]] = masterTable[fieldName]
					setmetatable(currentTable[fieldName], differential_mt)
				end
			end
			currentTable = currentTable[fieldName]
			masterTable = masterTable and masterTable[fieldName]
		end
		currentTable[optionName] = optionValue
	else
		for _, fieldName in ipairs(pathTable) do
			currentTable = rawget(currentTable, fieldName)
			if not currentTable then return end
		end
		if currentTable then
			currentTable[optionName] = nil
			RemoveEmptyDifferentials(currentProfile)
		end
	end
end

-- Ключи поддерева field из мастера И из текущего профиля, по алфавиту.
--
-- pairs по разностной таблице отдаёт только её собственные (rawget) ключи.
-- Стоит профилю переопределить один триггер, и перебор cp.triggers видит
-- только его — унаследованные от мастера молча выпадают. Значения читать через
-- currentProfile[field][key]: __index сам вернёт мастерскую запись.
local function MergedKeys(field)
	local seen, keys = {}, {}
	local function collect(t)
		if type(t) ~= "table" then return end
		for k in pairs(t) do
			if not seen[k] then seen[k] = true; keys[#keys + 1] = k end
		end
	end
	collect(masterProfile[field])
	collect(currentProfile and rawget(currentProfile, field))
	table.sort(keys)
	return keys
end

--------------------------------------------------------------------------------
-- Персист (Allods userMods)
--------------------------------------------------------------------------------

-- Сохранить. CopyTable обходит pairs (только rawget-ключи) и НЕ копирует
-- metatable => в конфиг уходит чистая разностная таблица без наследования.
local function Save()
	if not savedVariables then return end
	userMods.SetGlobalConfigSection(SV_PROFILES, CopyTable(savedVariables))
	if savedMedia then
		userMods.SetGlobalConfigSection(SV_MEDIA, CopyTable(savedMedia))
	end
end

--------------------------------------------------------------------------------
-- Профили
--------------------------------------------------------------------------------

local function SelectProfile(profileName)
	if not savedVariables.profiles[profileName] then return end
	if MikSBT.Mover and MikSBT.Mover.IsActive() then MikSBT.Mover.Exit() end
	savedVariables.current = profileName
	currentProfile = savedVariables.profiles[profileName]
	module.currentProfile = currentProfile

	-- Перепривязать разностные таблицы нового профиля. Карту НЕ чистим: записи
	-- прежнего профиля никому не мешают (ключ — сама таблица, ключи слабые), а
	-- их удаление ломало живые ссылки на таблицы старого профиля.
	AssociateDifferentialTables(currentProfile, masterProfile)

	if MikSBT.Animations and MikSBT.Animations.UpdateScrollAreas then
		MikSBT.Animations.UpdateScrollAreas()
	end
	if MikSBT.Triggers and MikSBT.Triggers.UpdateTriggers then
		MikSBT.Triggers.UpdateTriggers()
	end
	Save()
end

local function CopyProfile(srcName, destName)
	if not destName or destName == "" then return end
	if savedVariables.profiles[destName] then return end
	local src = savedVariables.profiles[srcName]
	if not src then return end
	-- копируем raw-данные (без наследованных дефолтов)
	setmetatable(src, nil)
	savedVariables.profiles[destName] = CopyTable(src)
	AssociateDifferentialTables(src, masterProfile)
	AssociateDifferentialTables(savedVariables.profiles[destName], masterProfile)
	Save()
end

local function DeleteProfile(profileName)
	if profileName == DEFAULT_PROFILE_NAME then return end
	if savedVariables.current == profileName then SelectProfile(DEFAULT_PROFILE_NAME) end
	savedVariables.profiles[profileName] = nil
	Save()
end

local function ResetProfile(profileName)
	profileName = profileName or savedVariables.current
	local p = savedVariables.profiles[profileName]
	if not p then return end
	setmetatable(p, nil)
	EraseTable(p)
	p.creationVersion = ADDON_VERSION
	if savedVariables.current == profileName then SelectProfile(profileName) end
	Save()
end

local function IsModDisabled()
	return savedVariables and savedVariables.userDisabled or false
end

local function SetOptionUserDisabled(isDisabled)
	if not savedVariables then return end
	savedVariables.userDisabled = isDisabled and true or false
	Save()
end

--------------------------------------------------------------------------------
-- Инициализация SavedVariables
--------------------------------------------------------------------------------

local function InitSavedVariables()
	local rawProfiles = userMods.GetGlobalConfigSection(SV_PROFILES)
	savedVariables = (type(rawProfiles) == "table") and rawProfiles or {}
	if type(savedVariables.profiles) ~= "table" then savedVariables.profiles = {} end
	if not savedVariables.profiles[DEFAULT_PROFILE_NAME] then
		savedVariables.profiles[DEFAULT_PROFILE_NAME] = { creationVersion = ADDON_VERSION }
	end
	if not savedVariables.current or not savedVariables.profiles[savedVariables.current] then
		savedVariables.current = DEFAULT_PROFILE_NAME
	end

	local rawMedia = userMods.GetGlobalConfigSection(SV_MEDIA)
	savedMedia = (type(rawMedia) == "table") and rawMedia or {}
	if type(savedMedia.fonts)  ~= "table" then savedMedia.fonts = {} end
	if type(savedMedia.sounds) ~= "table" then savedMedia.sounds = {} end

	module.savedVariables = savedVariables
	module.savedMedia = savedMedia

	SelectProfile(savedVariables.current)
end

--------------------------------------------------------------------------------
-- Интерфейс
--------------------------------------------------------------------------------

module.masterProfile        = masterProfile
module.currentProfile       = currentProfile -- обновляется в SelectProfile
module.SetOption            = SetOption
module.MergedKeys           = MergedKeys
module.SelectProfile        = SelectProfile
module.CopyProfile          = CopyProfile
module.DeleteProfile        = DeleteProfile
module.ResetProfile         = ResetProfile
module.IsModDisabled        = IsModDisabled
module.SetOptionUserDisabled = SetOptionUserDisabled
module.InitSavedVariables   = InitSavedVariables
module.Save                 = Save
