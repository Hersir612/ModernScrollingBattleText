-- SPDX-License-Identifier: GPL-3.0-or-later
--------------------------------------------------------------------------------
-- Animations.lua — движок бегущего текста. Порт MSBTAnimations.lua на Allods.
--
-- Соответствия (WoW -> Allods):
--   CreateFontString (пул)      -> CreateChildByDesc из прототипа
--   fontString:SetPoint         -> SetPlacementPlain (в координатах якоря)
--   fontString:SetAlpha         -> SetFade
--   fontString:SetFont/Color    -> SetFormat(buildFormat(...))  (цвет произвольный RGB)
--   fontString:SetTextHeight    -> SetTextScale (стиль Pow)
--   animationFrame OnUpdate      -> module.Update(elapsedMs) из ЕДИНОГО frame-handler
--
-- Инлайновая многоцветность WoW (|cFFrrggbb) НЕ поддерживается WidgetTextView —
-- весь message красится одним цветом события (per-token цвет -> Фаза 2 TODO).
-- Экранная геометрия (центр/якорь) приблизительна — калибруется in-game.
--------------------------------------------------------------------------------

local module = {}
MikSBT.Animations = module

local MSBTProfiles = MikSBT.Profiles
local MSBTMedia    = MikSBT.Media
local EraseTable   = MikSBT.EraseTable
local table_remove = table.remove

-- Константы (RollList-модель, как ShowDDmod) ---------------------------------
local MAX_ANIMATIONS_PER_AREA = 8     -- глубина стопки по умолчанию (если у зоны нет scrollHeight)
local MAX_SLOTS_CAP            = 15   -- потолок стопки (как LEGACY_MAX): граница пула виджетов
local POW_POP_MS               = 170  -- длительность крит-«попа» масштабом
local POW_POP_SCALE            = 1.7  -- во сколько раз «поп» раздувает текст
local VIEW_TIME_SEC            = 5     -- сколько секунд строка живёт, если не вытеснена
local FADE_IN_MS               = 150  -- проявление новой строки
local FADE_OUT_MS              = 1000 -- затухание при истечении времени
local ROLL_SLIDE_MS            = 200  -- скольжение строк на слот при вставке новой
local DEFAULT_SCROLL_AREA      = "Notification"
local PROTO_BOX_WIDTH_FALLBACK = 300 -- если у прототипа не спросить размер
local PROTO_BOX_HEIGHT_FALLBACK = 28
local protoBoxWidth = PROTO_BOX_WIDTH_FALLBACK
local protoBoxHeight = PROTO_BOX_HEIGHT_FALLBACK

local STICKY_BONUS_SEC = 2   -- насколько дольше висит липкая (крит) строка

local ALIGN_NAME     = { "left", "center", "right" }

-- Скорость анимации: одна функция на оба движка. Границы шире, чем у ползунка
-- (50..300) намеренно — это защита от значения, вписанного в конфиг руками:
-- покадровый движок раньше не клампил вовсе, и 0 давал деление на ноль, а
-- 100000 — исчезновение строки в первом же кадре.
local MIN_ANIMATION_SPEED = 25
local MAX_ANIMATION_SPEED = 400
local function clampSpeed(value)
	local spd = tonumber(value) or 100
	if spd < MIN_ANIMATION_SPEED then return MIN_ANIMATION_SPEED end
	if spd > MAX_ANIMATION_SPEED then return MAX_ANIMATION_SPEED end
	return spd
end

-- Состояние ------------------------------------------------------------------
local anchor, proto, protoDesc
local iconProto, iconDesc           -- прото иконки (ребёнок ScrollTextProto) + его desc
local cloneCount = 0
-- Иконка рисуется ОТДЕЛЬНЫМ виджетом-сиблингом под anchor (как Texture в ShowDDmod):
-- ребёнок WidgetTextView текстуру не показывает. Размер = fontSize (как в MSBT),
-- приклеена к краю текста на стороне iconAlign.
local ICON_GAP  = 4
local MIN_VERTICAL_SPACING = 8       -- как в MSBT: мин. зазор между строками
-- границы кегля: те же, что у ползунков размера шрифта в редакторе
local MIN_FONT_SIZE = 8
local MAX_FONT_SIZE = 72
local displayEventCache = {}
-- Пулы живых строк: areaKey -> массив записей.
--
-- Ключ — ИМЯ зоны, а не таблица её настроек. По таблице ключевать нельзя:
-- SetOption создаёт новую таблицу при первом же переопределении поля зоны, и
-- прежний бакет оставался жить вечно — стопка «раздваивалась» (новые строки
-- переставали двигать старые), а OnEffectFinished обходил протухшие бакеты на
-- каждое затухание.
--
-- Пула sticky здесь нет: Display всегда пишет в один пул на зону (крит — просто
-- крупнее и живёт дольше). У покадрового движка sticky-пул настоящий, см. legacyData.
local animationData = {}
local animationStyles = {}
local stickyAnimationStyles = {}
local scrollAreas = {}
local externalScrollAreas = {}
local centerX, centerY

--------------------------------------------------------------------------------
-- Геометрия / виджеты
--------------------------------------------------------------------------------

-- Центр полноэкранной зоны. Берём из common.GetPosConverterParams (fullVirtualSize),
-- как ShowDDmod/UniverseMeter — иначе GetPlacementPlain у ALIGN_BOTH-якоря отдаёт
-- невалидный sizeX и мы падали на фолбэк 512,384 (весь UI уезжал в левый-верхний угол).
local function getCenter()
	if centerX then return centerX, centerY end
	local s = common.GetPosConverterParams()
	if type(s) == "table" and type(s.fullVirtualSizeX) == "number" and s.fullVirtualSizeX > 1 then
		centerX, centerY = s.fullVirtualSizeX / 2, s.fullVirtualSizeY / 2
	else
		local p = anchor and anchor:GetSmartPlacementPlain()
		if type(p) == "table" and type(p.sizeX) == "number" and p.sizeX > 1 then
			centerX, centerY = p.sizeX / 2, p.sizeY / 2
		else
			centerX, centerY = 960, 540 -- последний фолбэк (1920x1080)
		end
	end
	return centerX, centerY
end

-- Привязать якорь и прототип (зовётся из Init после биндинга виджетов).
-- iconProto — ребёнок ScrollTextProto; используем как ШАБЛОН (desc) для
-- отдельных клонов-иконок под anchor (не как ребёнка строки).
local function BindWidgets(anchorWidget, protoWidget)
	anchor, proto = anchorWidget, protoWidget
	iconProto = proto and proto:GetChildUnchecked("ScrollIcon", false) or nil
	-- Ширину бокса берём у самого прототипа, а не из константы: она задана в XDB
	-- и от правки виджета менялась бы молча, уводя центрирование и иконки.
	if proto then
		local p = proto:GetPlacementPlain()
		if type(p) == "table" and type(p.sizeX) == "number" and p.sizeX > 1 then
			protoBoxWidth = p.sizeX
		end
		if type(p) == "table" and type(p.sizeY) == "number" and p.sizeY > 1 then
			protoBoxHeight = p.sizeY
		end
	end
end

-- Клон бегущей строки из прототипа.
local function makeClone()
	if not (anchor and proto) then return nil end
	if not protoDesc then
		protoDesc = proto:GetWidgetDesc()
		proto:Show(false) -- прячем прототип
	end
	if not protoDesc then return nil end
	local clone = anchor:CreateChildByDesc(protoDesc)
	if not (clone and clone.IsValid and clone:IsValid()) then return nil end
	cloneCount = cloneCount + 1
	clone:SetName("MSBTScroll" .. cloneCount)
	return clone
end

-- Отдельный клон-иконка под anchor (sibling строки), как Texture в ShowDDmod.
local function makeIconClone()
	if not (anchor and iconProto) then return nil end
	if not iconDesc then iconDesc = iconProto:GetWidgetDesc() end
	if not iconDesc then return nil end
	local clone = anchor:CreateChildByDesc(iconDesc)
	if not (clone and clone.IsValid and clone:IsValid()) then return nil end
	cloneCount = cloneCount + 1
	clone:SetName("MSBTIcon" .. cloneCount)
	return clone
end

-- Разрешить имя из WString. Часть имён баффов/спеллов приходит «ссылкой»
-- (<a href>/<html>/<rs> reference) — обычный FromWString отдаёт сырые теги.
-- Скрытый scratch-TextView рендерит ссылку в реальный текст (приём ModernUI
-- AuraBars._resolveName): SetVal -> GetWString отдаёт отображаемый текст.
local nameScratch
local function ResolveName(ws)
	if ws == nil then return nil end
	if not nameScratch then
		nameScratch = makeClone()
		if nameScratch then nameScratch:Show(false) end
	end
	local s
	if nameScratch then
		nameScratch:SetVal("text", ws)
		local rendered = nameScratch:GetWString()
		if rendered then s = FromWS(rendered) end
	end
	if type(s) ~= "string" or s == "" then s = FromWS(ws) end
	if type(s) ~= "string" then return nil end
	s = s:gsub("<[^>]+>", ""):gsub("^%s+", ""):gsub("%s+$", "")
	if s == "" then return nil end
	return s
end

-- Обводка: индекс MikSBT (1 нет, 2 тонкая, 3 толстая, 4-6 — те же монохромом,
-- которого у Allods нет) -> атрибут outline формата (0..2, TypeValuedText).
local OUTLINE_OF_INDEX = { 0, 1, 2, 0, 1, 2 }
local function outlineOf(outlineIndex)
	return OUTLINE_OF_INDEX[tonumber(outlineIndex) or 1] or 0
end

-- Построить format-строку: цвет (произвольный RGB) + размер + выравнивание +
-- тень, плюс семейство шрифта и обводка, если заданы. Без них строка байт в
-- байт та же, что до появления шрифтов: вид по умолчанию не меняется.
local function buildFormat(fontSize, align, r, g, b, shadow, fontValue, outline)
	local cr = math.floor((r or 1) * 255 + 0.5)
	local cg = math.floor((g or 1) * 255 + 0.5)
	local cb = math.floor((b or 1) * 255 + 0.5)
	local extra = ""
	if fontValue and fontValue ~= "" then extra = extra .. " fontname='" .. fontValue .. "'" end
	if outline and outline > 0 then extra = extra .. string.format(" outline='%d'", outline) end
	return string.format(
		"<body alignx='%s' shadow='%d' fontsize='%d' color='0xff%02x%02x%02x'%s><r name='text'/></body>",
		align or "center", shadow and 1 or 0, fontSize or 18, cr, cg, cb, extra)
end

--------------------------------------------------------------------------------
-- Scroll areas / стили (порт)
--------------------------------------------------------------------------------

local function IsScrollAreaActive(scrollArea)
	local sa = scrollAreas[scrollArea] or scrollAreas[DEFAULT_SCROLL_AREA]
	if not sa or sa.disabled then return false end
	return true
end

-- Имя зоны по её таблице настроек. Нужен для ключа пула: сама таблица ключом
-- быть не может — SetOption подменяет её при первом переопределении поля.
-- Зон четыре, обратный поиск дешевле, чем тянуть ключ через все сигнатуры.
local function areaKeyOf(saSettings)
	for k, sa in pairs(scrollAreas) do
		if sa == saSettings then return k end
	end
	return DEFAULT_SCROLL_AREA
end

local function UpdateScrollAreas()
	EraseTable(scrollAreas)
	EraseTable(externalScrollAreas)
	local cp = MSBTProfiles.currentProfile or MSBTProfiles.masterProfile
	for _, k in ipairs(MSBTProfiles.MergedKeys("scrollAreas")) do
		local sa = cp.scrollAreas[k]
		scrollAreas[k] = sa
		externalScrollAreas[k] = sa.name
	end
end

local function RegisterAnimationStyle(styleID, initHandler, availableDirections, availableBehaviors)
	if not animationStyles[styleID] and initHandler then
		animationStyles[styleID] = {
			initHandler = initHandler,
			availableDirections = availableDirections,
			availableBehaviors = availableBehaviors,
		}
	end
end

local function RegisterStickyAnimationStyle(styleID, initHandler, availableDirections, availableBehaviors)
	if not stickyAnimationStyles[styleID] and initHandler then
		stickyAnimationStyles[styleID] = {
			initHandler = initHandler,
			availableDirections = availableDirections,
			availableBehaviors = availableBehaviors,
		}
	end
end

local function IterateScrollAreas()
	return pairs(externalScrollAreas)
end

-- Экран-якорь области (опорная точка) в координатах ScrollAnchor. Та же getCenter,
-- что и рендер текста => ручка перемещения встаёт ровно где появляется текст зоны
-- (самосогласовано независимо от калибровки центра). Для режима расстановки (Mover).
local function GetAreaAnchorScreen(areaName)
	local sa = scrollAreas[areaName]
	if not sa then return nil end
	local cx, cy = getCenter()
	return cx + (sa.offsetX or 0), cy - (sa.offsetY or 0)
end

-- Экранная точка -> offsetX/offsetY области: пишем в профиль (дифференциал) и
-- перечитываем scrollAreas. Обратна GetAreaAnchorScreen. Возвращает новые offset'ы.
local function SetAreaOffsetFromScreen(areaName, screenX, screenY)
	if not scrollAreas[areaName] then return end
	local cx, cy = getCenter()
	local ox, oy = math.floor(screenX - cx + 0.5), math.floor(cy - screenY + 0.5)
	MSBTProfiles.SetOption("scrollAreas." .. areaName, "offsetX", ox)
	MSBTProfiles.SetOption("scrollAreas." .. areaName, "offsetY", oy)
	UpdateScrollAreas()
	return ox, oy
end

--------------------------------------------------------------------------------
-- Рендер одной анимации
--------------------------------------------------------------------------------

-- Число символов UTF-8 (байты продолжения не считаются).
local function utf8Len(s)
	local n = 0
	for _ in string.gmatch(s or "", "[%z\1-\127\194-\253][\128-\191]*") do n = n + 1 end
	return n
end

-- Ширина бокса под текст строки. У прототипа она 300 px, и всё, что шире,
-- движок молча обрезает: перенос и многоточие у ScrollTextProto выключены. Строки
-- v0.4 длинные — имя способности, процент цели, «[ударов: 3, критов: 1]», —
-- и в 300 px (около 30 знаков при 18 pt) не влезали. Замерить текст до кадра
-- нельзя (GetTextRect валиден только после отрисовки, R1), поэтому оценка с
-- запасом — 1 em на символ плюс поле. Завышение не видно: текст прижат к
-- закреплённому краю бокса, а бокс прозрачен для ввода. popScale — «поп» крита.
local LINE_EM_PER_CHAR   = 1.0
local MAX_LINE_BOX_WIDTH = 2048
local function lineBoxWidth(message, fontSize, popScale)
	local w = math.ceil((utf8Len(message) + 1) * (fontSize or 18) * LINE_EM_PER_CHAR * (popScale or 1))
	if w < protoBoxWidth then return protoBoxWidth end
	if w > MAX_LINE_BOX_WIDTH then return MAX_LINE_BOX_WIDTH end
	return w
end

-- Левый край бокса по экранному X якоря зоны. Закреплённый край от ширины строки
-- не зависит: у выравнивания влево это левый край бокса-прототипа, вправо —
-- правый, по центру — центр. Длинная строка растёт от него в свободную сторону,
-- а короткая (бокс = прототип) стоит ровно там же, где всегда.
local function boxLeft(anchorX, width, align)
	if align == "left" then return anchorX - protoBoxWidth / 2 end
	if align == "right" then return anchorX + protoBoxWidth / 2 - width end
	return anchorX - width / 2
end

-- MSBT-space (offset+position, +Y вверх, якорь снизу) -> экранные координаты:
-- левый край бокса строки, Y и X самого якоря (от него считает стопка).
local function toScreen(rec)
	local cx, cy = getCenter()
	local anchorX = cx + rec.offsetX + (rec.positionX or 0)
	local wowY = rec.offsetY + (rec.positionY or 0)
	return boxLeft(anchorX, rec.boxW or protoBoxWidth, rec.align), cy - wowY, anchorX
end

-- Поставить виджету полный плейсмент по экранной точке.
-- (Для ALIGN_LOW-прото highPos игнорируется сеттером — пишем оба для совместимости.)
-- lineHeight (необязателен) задаёт высоту бокса. Прототип в XDB — 300x28, и
-- клон наследует её как есть: без этого выставленный ползунком кегль 40+ просто
-- обрезался боксом, то есть «размер шрифта» работал лишь до 28 pt. width
-- (необязателен) — ширина бокса под текст строки (lineBoxWidth).
--
-- Размер ставится ТОЧНО, а не «только больше»: клоны живут в пуле, и бокс,
-- однажды выросший под крит в 60 pt, оставался высоким. Текст в нём выровнен
-- по вертикали по середине (ALIGNY_MIDDLE), так что следующая мелкая строка в
-- том же клоне съезжала вниз на полразницы высот.
local function setPlacement(w, screenX, screenY, lineHeight, width)
	local p = w:GetPlacementPlain()
	if type(p) ~= "table" then return end
	p.posX, p.highPosX = screenX, screenX
	p.posY, p.highPosY = screenY, screenY
	if lineHeight then p.sizeY = math.max(protoBoxHeight, lineHeight) end
	if width then p.sizeX = width end
	w:SetPlacementPlain(p)
end

-- Снять виджет с любых незавершённых эффектов БЕЗ посылки EVENT_EFFECT_FINISHED
-- (sendEvent=false) — чтобы поздний «хвостовой» ивент не утилизировал уже
-- переиспользованную запись.
local function killEffects(w)
	if not w then return end
	w:FinishMoveEffect(nil, false)
	w:FinishFadeEffect(nil, false)
	-- Крит-«поп» тоже надо гасить, иначе переиспользованная запись доигрывает
	-- чужое масштабирование. Feature-detect: killEffects зовётся и для иконок,
	-- а это панель — у неё этого метода нет.
	if w.FinishTextScaleEffect then w:FinishTextScaleEffect(nil, false) end
end

-- Вернуть запись в пул: гасим эффекты, прячем виджет (и иконку), убираем из массива.
local function recycle(rec, events, idx)
	if not rec or rec.recycled then return end
	rec.recycled = true
	killEffects(rec.w)
	if rec.w then rec.w:Show(false) end
	if rec.iconW then killEffects(rec.iconW); rec.iconW:Show(false) end
	if events and idx then table_remove(events, idx) end
	displayEventCache[#displayEventCache + 1] = rec
end

-- RollList (как ShowDDmod): новая строка встаёт у опорной точки зоны, прежние
-- уезжают «дальше». offset — расстояние от опорной точки до ВЕРХНЕГО края
-- строки (плейсмент прототипа WIDGET_ALIGN_LOW: posY — верх бокса).
--
-- Смещение НАКОПИТЕЛЬНОЕ и в пикселях, а не номер дискретного слота. Слоты
-- считали шаг по lineHeight КАЖДОЙ строки, и в зоне, где рядом живут обычный
-- текст (18 pt) и крит (26 pt), интервалы получались разные: строки налезали
-- друг на друга или между ними зияла дыра.
--
-- Шаг зависит от стороны роста, потому что бокс растёт от верхнего края вниз:
--  * Down — стопка уходит вниз, под новой строкой: старые сдвигаются на высоту
--    ВСТАВЛЯЕМОЙ строки, она встаёт над ними;
--  * Up — стопка уходит вверх, над новой строкой: чтобы нижний край строки не
--    лёг на верхнюю соседку, каждая сдвигается на высоту той, что БЫЛА новейшей
--    (она и встаёт между якорем и остальными). Шаг по вставляемой строке здесь
--    клал крит поверх следующей мелкой строки, а мелкую отрывал от крита дырой.
--
-- Экранный Y всегда считается от baseY ВСТАВЛЯЕМОЙ строки, поэтому смена
-- offsetX/offsetY зоны подхватывается уже висящими строками, а не только теми,
-- что появятся после неё.
local function lineScreenY(rec, baseY)
	return baseY + (rec.offset or 0) * rec.dirSign
end

-- Сдвинуть стопку под новую строку высотой newHeight и утилизировать вышедшие
-- за бюджет зоны. budgetPx — высота зоны в пикселях от якоря до дальнего края
-- строки вместе с новой (честный бюджет вместо «число слотов по кеглю новой
-- строки»), maxLines — потолок пула виджетов. upward — стопка растёт вверх
-- (direction = Up), шаг тогда — см. выше. anchorX — X якоря
-- зоны: левый край бокса каждая строка считает от него сама, ширины у строк
-- разные, и при выравнивании вправо или по центру края у них не совпадают.
--
-- Потолок считается по ВОЗРАСТУ: arr[1] — самая старая строка, arr[#arr] —
-- самая новая. По индексу массива полная стопка выкидывала соседку новой
-- строки, а самая старая оставалась висеть. #arr берём до цикла: recycle
-- вынимает запись из массива, и длина по ходу обхода уменьшается.
local function rollList(arr, newHeight, upward, budgetPx, maxLines, slideMs, baseY, anchorX)
	local count = #arr
	if count == 0 then return end
	local step = upward and arr[count].lineHeight or newHeight
	for i = count, 1, -1 do
		local rec = arr[i]
		if rec and not rec.recycled then
			local oldY = lineScreenY(rec, rec.baseY or baseY)
			rec.offset = (rec.offset or 0) + step
			rec.baseY  = baseY
			rec.textX  = boxLeft(anchorX, rec.boxW or protoBoxWidth, rec.align)
			-- иконка держит свой зазор от бокса: зону сдвинули — едет с текстом
			if rec.iconDx then rec.iconX = rec.textX + rec.iconDx end
			-- дальний край от якоря: вниз — низ этой строки, вверх — её верх,
			-- плюс новая строка, что встаёт по другую сторону якоря
			local reach = rec.offset + (upward and newHeight or rec.lineHeight)
			local newerLines = count - i + 1   -- столько строк новее её, включая вставляемую
			local pushedOut = reach > budgetPx or newerLines >= maxLines
			if pushedOut then
				recycle(rec, arr, i)
			else
				local newY = lineScreenY(rec, baseY)
				local w = rec.w
				w:PlayMoveEffect(
					{ posX = rec.textX, posY = oldY, highPosX = rec.textX, highPosY = oldY },
					{ posX = rec.textX, posY = newY, highPosX = rec.textX, highPosY = newY },
					slideMs, EA_MONOTONOUS_INCREASE, false)
				if rec.iconW then
					local ioY, inY = oldY + rec.iconYrel, newY + rec.iconYrel
					rec.iconW:PlayMoveEffect(
						{ posX = rec.iconX, posY = ioY, highPosX = rec.iconX, highPosY = ioY },
						{ posX = rec.iconX, posY = inY, highPosX = rec.iconX, highPosY = inY },
						slideMs, EA_MONOTONOUS_INCREASE, false)
				end
			end
		end
	end
end

--------------------------------------------------------------------------------
-- ЛЕГАСИ-движок (опция legacyEngine): покадровый непрерывный скролл — порт
-- оригинального MSBTAnimations. Тикается из module.Tick (единый frame-handler).
-- Обработчики стиля (AnimationStyles.lua) пишут de.positionX/Y (+ de.textScale
-- у Pow); здесь мапим в экран (toScreen) и применяем SetPlacementPlain/SetFade
-- каждый кадр. Модерн-движок (RollList) остаётся дефолтом; пулы раздельны.
--------------------------------------------------------------------------------

local LEGACY_MAX  = 15
local DEFAULT_SCROLL_TIME = 3   -- сек: страховка, если стиль не выставил scrollTime
local ANCHOR_MAP  = { "BOTTOMLEFT", "BOTTOM", "BOTTOMRIGHT" }
local legacyData  = { normal = {}, sticky = {} }
local legacyCache = {}

local function legacyRecycle(de, arr, idx)
	if not de or de.recycled then return end
	de.recycled = true
	if de.w then
		de.w:Show(false)
		if de.w.SetTextScale then de.w:SetTextScale(1) end
	end
	if de.iconW then de.iconW:Show(false) end
	if arr and idx then table_remove(arr, idx) end
	legacyCache[#legacyCache + 1] = de
end

-- X иконки у фикс. края бокса строки (как в модерн-Display); Y — относит. строки.
local function legacyIconGeom(de, sx, align, message)
	local iconSize = de.fontSize
	local onRight  = (de.iconAlign == "Right")
	local ix
	local boxW = de.boxW or protoBoxWidth
	if align == "center" then
		local estW = utf8Len(message) * iconSize * 0.55
		local anchorX = sx + boxW / 2
		ix = onRight and (anchorX + estW / 2 + ICON_GAP) or (anchorX - estW / 2 - iconSize - ICON_GAP)
	elseif onRight then
		ix = sx + boxW + ICON_GAP
	else
		ix = sx - iconSize - ICON_GAP
	end
	de.iconSize = iconSize
	de.iconX    = ix
	de.iconYrel = (de.fontSize + MIN_VERTICAL_SPACING - iconSize) / 2
end

local function LegacyDisplay(message, saSettings, isSticky, r, g, b, fontSize, fontName, outlineIndex, fontAlpha, texturePath)
	local styleTbl, direction, behavior, textAlignIndex
	if isSticky then
		styleTbl = stickyAnimationStyles[saSettings.stickyAnimationStyle] or stickyAnimationStyles["Pow"]
		direction, behavior, textAlignIndex = saSettings.stickyDirection, saSettings.stickyBehavior, saSettings.stickyTextAlignIndex
	else
		styleTbl = animationStyles[saSettings.animationStyle] or animationStyles["Straight"]
		direction, behavior, textAlignIndex = saSettings.direction, saSettings.behavior, saSettings.textAlignIndex
	end
	if not (styleTbl and styleTbl.initHandler) then return end

	-- Ключ — имя зоны, как у пулов RollList (animationData): таблицу настроек
	-- SetOption подменяет при первом переопределении поля зоны, и строки,
	-- показанные до правки, оставались в протухшем бакете — анти-оверлап новых
	-- строк их больше не видел, и стопка налезала сама на себя.
	local pool = isSticky and legacyData.sticky or legacyData.normal
	local areaKey = areaKeyOf(saSettings)
	if not pool[areaKey] then pool[areaKey] = {} end
	local arr = pool[areaKey]

	-- Переиспользовать самый старый при потолке; иначе — из кэша/новый клон.
	local de
	if #arr >= LEGACY_MAX then
		de = table_remove(arr, 1)
	else
		de = table_remove(legacyCache) or {}
		if not de.w then de.w = makeClone() end
	end
	if not de.w then return end

	local cp = MSBTProfiles.currentProfile
	de.offsetX      = saSettings.offsetX or 0
	de.offsetY      = saSettings.offsetY or 0
	de.anchorPoint  = ANCHOR_MAP[textAlignIndex] or "BOTTOM"
	de.scrollHeight = saSettings.scrollHeight or 260
	de.scrollWidth  = saSettings.scrollWidth or 40
	-- через общий кламп: раньше этот путь не проверял значение вовсе
	de.animationSpeed = clampSpeed(saSettings.animationSpeed or cp.animationSpeed) / 100
	de.masterAlpha  = (fontAlpha or 100) / 100
	de.alpha        = 1
	de.positionX, de.positionY = 0, 0
	de.fontSize     = fontSize or 18
	de.elapsedTime  = 0
	de.fadePercent  = 0.8
	de.textScale    = 1
	de.recycled     = false
	de.iconAlign    = saSettings.iconAlign

	-- текст
	local w = de.w
	---@cast w -nil -- `if not de.w then return end` выше
	local align = ALIGN_NAME[textAlignIndex] or "center"
	local shadow = not cp.textShadowingDisabled
	w:SetFormat(ToWS(buildFormat(de.fontSize, align, r, g, b, shadow,
		MSBTMedia.GetFontValue(fontName), outlineOf(outlineIndex))))
	w:SetVal("text", ToWS(message))
	if w.SetTextScale then w:SetTextScale(1) end
	-- бокс под текст (lineBoxWidth); липкий Pow раздувает текст SetTextScale
	-- при любом выравнивании
	de.align = align
	de.boxW  = lineBoxWidth(message, de.fontSize, isSticky and POW_POP_SCALE or 1)

	-- инициализация стиля: позиция + scrollTime + анти-оверлап стэггер по arr.
	-- Дефолт ставим ДО обработчика (как в upstream MSBTAnimations): штатные стили
	-- scrollTime выставляют сами, а сторонний, зарегистрированный через
	-- RegisterAnimationStyle, мог оставить nil — и деление ниже роняло показ.
	de.scrollTime = DEFAULT_SCROLL_TIME
	styleTbl.initHandler(de, arr, direction, behavior)
	if de.animationSpeed and de.animationSpeed > 0 then de.scrollTime = de.scrollTime / de.animationSpeed end
	if not de.scrollTime or de.scrollTime <= 0 then de.scrollTime = DEFAULT_SCROLL_TIME end

	-- стартовая позиция + показ (дальше двигает Tick)
	-- высота под кегль, как у RollList: без неё крупный крит обрезался боксом 28 px
	local sx, sy = toScreen(de)
	setPlacement(w, sx, sy, de.fontSize + MIN_VERTICAL_SPACING, de.boxW)
	w:SetFade(de.masterAlpha * de.alpha)
	w:Show(true)

	-- иконка (отдельный сиблинг; едет со строкой; fade отдельный)
	if texturePath and not saSettings.skillIconsDisabled and not cp.skillIconsDisabled then
		if not de.iconW then de.iconW = makeIconClone() end
		local iw = de.iconW
		if iw then
			legacyIconGeom(de, sx, align, message)
			iw:SetBackgroundTexture(texturePath)
			local ip = iw:GetPlacementPlain()
			if type(ip) == "table" then
				ip.posX, ip.highPosX = de.iconX, de.iconX
				ip.posY, ip.highPosY = sy + de.iconYrel, sy + de.iconYrel
				ip.sizeX, ip.sizeY = de.iconSize, de.iconSize
				iw:SetPlacementPlain(ip)
			end
			iw:SetFade(de.masterAlpha * de.alpha)
			iw:Show(true)
			de.hasIcon = true
		end
	elseif de.iconW then
		de.iconW:Show(false)
		de.hasIcon = false
	else
		de.hasIcon = false
	end

	arr[#arr + 1] = de
end

-- Покадровый тик легаси-движка (из OnFrame). No-op, если движок не легаси.
local function Tick(elapsedMs)
	if not MSBTProfiles.currentProfile.legacyEngine then return end
	local dt = (elapsedMs or 16) / 1000
	for _, pool in pairs(legacyData) do
		for _, arr in pairs(pool) do
			for i = #arr, 1, -1 do
				local de = arr[i]
				if de and not de.recycled then
					de.elapsedTime = de.elapsedTime + dt
					local pct = de.elapsedTime / de.scrollTime
					if pct <= 1 then
						de.animationHandler(de, pct)
						if pct >= de.fadePercent then
							de.alpha = (1 - pct) / (1 - de.fadePercent)
							if de.alpha < 0 then de.alpha = 0 end
						else
							de.alpha = 1
						end
						local sx, sy = toScreen(de)
						setPlacement(de.w, sx, sy)
						local a = de.masterAlpha * de.alpha
						de.w:SetFade(a)
						if de.textScale and de.w.SetTextScale then de.w:SetTextScale(de.textScale) end
						if de.hasIcon and de.iconW then
							local ip = de.iconW:GetPlacementPlain()
							if type(ip) == "table" then
								ip.posX, ip.highPosX = de.iconX, de.iconX
								ip.posY, ip.highPosY = sy + de.iconYrel, sy + de.iconYrel
								de.iconW:SetPlacementPlain(ip)
							end
							de.iconW:SetFade(a)
						end
					else
						legacyRecycle(de, arr, i)
					end
				end
			end
		end
	end
end

--------------------------------------------------------------------------------
-- Display
--------------------------------------------------------------------------------

-- Низкоуровневый показ: новая строка в слот 1, остальные RollList сдвигает вниз
-- по стопке. Один пул на область (криты роллятся там же, просто крупнее).
local function Display(message, saSettings, isSticky, r, g, b, fontSize, fontName, outlineIndex, fontAlpha, texturePath)
	-- Легаси-движок (опция): непрерывный скролл вместо дискретных слотов.
	if MSBTProfiles.currentProfile.legacyEngine then
		return LegacyDisplay(message, saSettings, isSticky, r, g, b, fontSize, fontName, outlineIndex, fontAlpha, texturePath)
	end
	local areaKey = areaKeyOf(saSettings)
	if not animationData[areaKey] then animationData[areaKey] = {} end
	local arr = animationData[areaKey]
	-- единый пул -> единые направление/выравнивание области для всех (крит = просто
	-- крупнее + «поп»); иначе крит в Notification роллился бы вниз, а обычные вверх.
	local textAlignIndex = saSettings.textAlignIndex
	local direction = saSettings.direction

	local rec = table_remove(displayEventCache) or {}
	if not rec.w then rec.w = makeClone() end
	if not rec.w then return end

	local cp = MSBTProfiles.currentProfile

	-- Скорость анимации (General -> Animation speed, 100 = базовая). Раньше её
	-- читал только покадровый движок; здесь она масштабирует ВСЕ длительности:
	-- время показа, скольжение по слотам и оба фейда. Больше -> быстрее.
	local spd = clampSpeed(saSettings.animationSpeed or cp.animationSpeed) / 100

	rec.offsetX     = saSettings.offsetX or 0
	rec.offsetY     = saSettings.offsetY or 0
	rec.positionX, rec.positionY = 0, 0
	rec.fontSize    = fontSize or 18
	rec.masterAlpha = (fontAlpha or 100) / 100
	rec.recycled    = false
	rec.age         = 0
	-- посекундное старение (SecondSweep): гранулярность 1 с, поэтому округляем.
	-- Липкая строка (крит) держится дольше — это и есть «липкость» в дискретной
	-- модели. Масштабный «поп» движок играет только по центрированному тексту
	-- (ограничение PlayTextScaleEffect), то есть в зонах Incoming/Outgoing
	-- тумблер «липкие криты» не давал ровно ничего.
	rec.viewTime    = math.floor(VIEW_TIME_SEC / spd + 0.5)
	if isSticky then rec.viewTime = rec.viewTime + math.floor(STICKY_BONUS_SEC / spd + 0.5) end
	if rec.viewTime < 2 then rec.viewTime = 2 end   -- 1 с не даёт кадра на фейд
	-- Затухание обязано уложиться в отведённое строке время: старение идёт
	-- посекундно, поэтому и старт фейда считаем в тех же тиках.
	rec.fadeOutMs = math.floor(FADE_OUT_MS / spd)
	local maxFadeMs = (rec.viewTime - 1) * 1000
	if rec.fadeOutMs > maxFadeMs then rec.fadeOutMs = maxFadeMs end
	rec.fadeStartAge = rec.viewTime - math.ceil(rec.fadeOutMs / 1000)
	if rec.fadeStartAge < 1 then rec.fadeStartAge = 1 end

	-- текст
	local w = rec.w
	---@cast w -nil -- `if not rec.w then return end` выше
	local align = ALIGN_NAME[textAlignIndex] or "center"
	local shadow = not cp.textShadowingDisabled
	w:SetFormat(ToWS(buildFormat(rec.fontSize, align, r, g, b, shadow,
		MSBTMedia.GetFontValue(fontName), outlineOf(outlineIndex))))
	w:SetVal("text", ToWS(message))
	if w.SetTextScale then w:SetTextScale(1) end

	-- геометрия стопки: бокс под текст, опорная точка (новейшая строка), высота
	-- строки, сторона роста. Ширина — до toScreen: левый край от неё зависит.
	-- Липкая строка по центру «попает» масштабом — бокс под раздутый текст.
	rec.align      = align
	rec.boxW       = lineBoxWidth(message, rec.fontSize,
		(isSticky and align == "center") and POW_POP_SCALE or 1)
	local sx, sy, anchorX = toScreen(rec)
	rec.baseY      = sy
	rec.anchorY    = sy
	rec.textX      = sx
	rec.offset     = 0
	rec.lineHeight = rec.fontSize + MIN_VERTICAL_SPACING
	rec.dirSign    = (direction == "Up") and -1 or 1

	-- Бюджет стопки — ВЫСОТА зоны в пикселях (Scroll Areas -> Height). Считать
	-- «сколько строк текущего кегля влезет» нельзя: в одной зоне соседствуют
	-- строки разной высоты. Потолок по числу — граница пула виджетов.
	local budgetPx = MAX_ANIMATIONS_PER_AREA * rec.lineHeight
	local areaH = tonumber(saSettings.scrollHeight)
	if areaH and areaH > 0 then budgetPx = areaH end

	-- X иконки: у ФИКС. края бокса (лево/право — постоянный зазор), для center — по
	-- оценке ширины текста от якоря. Край бокса — край ЭТОЙ строки: у короткой он
	-- совпадает с краем прототипа, у длинной иконка не наезжает на текст.
	local iconSize = rec.fontSize
	local onRight  = (saSettings.iconAlign == "Right")
	local ix
	if align == "center" then
		local estW = utf8Len(message) * iconSize * 0.55
		ix = onRight and (anchorX + estW / 2 + ICON_GAP) or (anchorX - estW / 2 - iconSize - ICON_GAP)
	elseif onRight then
		ix = sx + rec.boxW + ICON_GAP                   -- правый край бокса
	else
		ix = sx - iconSize - ICON_GAP                   -- левый край бокса
	end
	rec.iconX    = ix
	rec.iconDx   = ix - sx
	rec.iconYrel = (rec.lineHeight - iconSize) / 2

	-- сдвигаем стопку на высоту новой строки и ставим новую у якоря
	local fadeInMs = math.floor(FADE_IN_MS / spd)
	rollList(arr, rec.lineHeight, direction == "Up", budgetPx, MAX_SLOTS_CAP,
		math.floor(ROLL_SLIDE_MS / spd), sy, anchorX)
	setPlacement(w, sx, sy, rec.lineHeight, rec.boxW)
	w:SetFade(0)
	w:Show(true)
	w:PlayFadeEffect(0, rec.masterAlpha, fadeInMs, EA_MONOTONOUS_INCREASE, false)

	-- крит-«поп» масштабом (только центрированный текст — ограничение PlayTextScaleEffect;
	-- feature-detect: на клиентах без этого эффекта просто нет «попа», а не ошибка)
	if isSticky and align == "center" and w.PlayTextScaleEffect then
		w:PlayTextScaleEffect(1.0, POW_POP_SCALE, POW_POP_MS, EA_SYMMETRIC_FLASH)
	end

	-- иконка (отдельный сиблинг; едет со строкой при RollList — см. rollList).
	-- Условие то же, что в легаси-пути: зона И профиль (глобальный тумблер
	-- иконок раньше работал только в легаси-движке).
	if texturePath and not saSettings.skillIconsDisabled and not cp.skillIconsDisabled then
		if not rec.iconW then rec.iconW = makeIconClone() end
		local iw = rec.iconW
		if iw then
			local iy = sy + rec.iconYrel
			iw:SetBackgroundTexture(texturePath)
			local ip = iw:GetPlacementPlain()
			if type(ip) == "table" then
				ip.posX, ip.highPosX = ix, ix
				ip.posY, ip.highPosY = iy, iy
				ip.sizeX, ip.sizeY = iconSize, iconSize
				iw:SetPlacementPlain(ip)
			end
			iw:SetFade(0)
			iw:Show(true)
			iw:PlayFadeEffect(0, rec.masterAlpha, fadeInMs, EA_MONOTONOUS_INCREASE, false)
		end
	elseif rec.iconW then
		killEffects(rec.iconW)
		rec.iconW:Show(false)
	end

	arr[#arr + 1] = rec
end

-- Показ по настройкам события (как MSBTAnimations.DisplayEvent).
-- damageType — ключ школы урона (physical/fire/...), если событие его несёт.
-- Параметр дописан В КОНЕЦ: DisplayEvent — публичный фасад upstream, и его
-- зовут Triggers/Cooldowns/Loot старой сигнатурой.
local function DisplayEvent(eventSettings, message, texturePath, damageType)
	-- Мастер-тумблер. Гейт нужен ИМЕННО здесь: в модерн-движке показ происходит
	-- синхронно в Display, а не в кадровом тике, поэтому проверка в OnFrame
	-- боевой путь (Parser -> Main -> сюда) не закрывала. Продюсеры (Triggers/
	-- Cooldowns/Loot/power) ходят через ту же дверь и глушатся заодно.
	if MSBTProfiles.IsModDisabled() then return end
	local cp = MSBTProfiles.currentProfile
	local sa = scrollAreas[eventSettings.scrollArea] or scrollAreas[DEFAULT_SCROLL_AREA]
	if not sa or sa.disabled then return end

	-- Размер шрифта: событие -> абсолют зоны -> общий размер профиля плюс
	-- ОТНОСИТЕЛЬНАЯ поправка зоны. Поправка через tonumber: SetOption при
	-- непустом мастере кладёт false вместо nil, а false + 26 уронило бы показ.
	local function sizeFor(eventSize, areaAbs, areaAdjust, profileSize, fallback)
		if eventSize then return eventSize end
		if areaAbs then return areaAbs end
		local size = (tonumber(profileSize) or fallback) + (tonumber(areaAdjust) or 0)
		if size < MIN_FONT_SIZE then size = MIN_FONT_SIZE
		elseif size > MAX_FONT_SIZE then size = MAX_FONT_SIZE end
		return size
	end

	local fontSize, fontName, outlineIndex, fontAlpha, isSticky
	if eventSettings.isCrit then
		fontSize = sizeFor(eventSettings.fontSize, sa.critFontSize, sa.critFontSizeAdjust,
			cp.critFontSize, 26)
		fontName = eventSettings.fontName or sa.critFontName or cp.critFontName
		outlineIndex = eventSettings.outlineIndex or sa.critOutlineIndex or cp.critOutlineIndex
		fontAlpha = eventSettings.fontAlpha or sa.critFontAlpha or cp.critFontAlpha
		if not cp.stickyCritsDisabled then isSticky = true end
	else
		fontSize = sizeFor(eventSettings.fontSize, sa.normalFontSize, sa.normalFontSizeAdjust,
			cp.normalFontSize, 18)
		fontName = eventSettings.fontName or sa.normalFontName or cp.normalFontName
		outlineIndex = eventSettings.outlineIndex or sa.normalOutlineIndex or cp.normalOutlineIndex
		fontAlpha = eventSettings.fontAlpha or sa.normalFontAlpha or cp.normalFontAlpha
	end
	isSticky = isSticky or eventSettings.alwaysSticky

	-- звук
	local soundFile = eventSettings.soundFile
	if soundFile and not cp.soundsDisabled then
		MSBTMedia.PlaySound(soundFile)
	end

	-- Цвет: по умолчанию из настроек события. Тумблер «красить по школе урона»
	-- перекрывает его цветом школы — весь текст строки целиком, потому что
	-- WidgetTextView красит строку одним цветом (инлайновых |cff… здесь нет).
	local r, g, b = eventSettings.colorR or 1, eventSettings.colorG or 1, eventSettings.colorB or 1
	if damageType and cp.colorByDamageSchool then
		local school = cp[damageType]
		if type(school) == "table" and not school.disabled then
			r = school.colorR or 1; g = school.colorG or 1; b = school.colorB or 1
		end
	end

	Display(message, sa, isSticky, r, g, b,
		fontSize, fontName, outlineIndex, fontAlpha, texturePath)
end

-- Внешний показ произвольного сообщения (как MSBTAnimations.DisplayMessage).
local function DisplayMessage(message, scrollArea, isSticky, colorR, colorG, colorB, fontSize, fontName, outlineIndex, texturePath)
	if not message or MSBTProfiles.IsModDisabled() then return end
	local sa = scrollAreas[scrollArea]
	if not sa then
		for _, settings in pairs(scrollAreas) do
			if scrollArea == settings.name then sa = settings end
		end
	end
	sa = sa or scrollAreas[DEFAULT_SCROLL_AREA]
	if not sa or sa.disabled then return end

	local cp = MSBTProfiles.currentProfile
	if colorR == nil or colorR < 0 or colorR > 1 then colorR = 1 end
	if colorG == nil or colorG < 0 or colorG > 1 then colorG = 1 end
	if colorB == nil or colorB < 0 or colorB > 1 then colorB = 1 end
	fontSize = fontSize or sa.normalFontSize or cp.normalFontSize
	fontName = fontName or sa.normalFontName or cp.normalFontName
	outlineIndex = outlineIndex or sa.normalOutlineIndex or cp.normalOutlineIndex
	local fontAlpha = sa.normalFontAlpha or cp.normalFontAlpha
	Display(message, sa, isSticky, colorR, colorG, colorB, fontSize, fontName, outlineIndex, fontAlpha, texturePath)
end

--------------------------------------------------------------------------------
-- Утилизация (нет покадрового тика — записи живут до завершения fade-эффекта)
--------------------------------------------------------------------------------

-- Завершился эффект на каком-то нашем виджете. needEvent = true выставлен РОВНО
-- в одном месте — fade-out строки в SecondSweep, — так что это всегда конец
-- показа. (Раньше его не было нигде, и хэндлер был мёртвым: утилизация целиком
-- висела на посекундном обходе, из-за чего строка держалась на экране лишнюю
-- секунду после затухания.) Идентичность виджета НЕ берём по ссылке (обёртки
-- могут отличаться) — матчим через :IsEqual, как в ModernUI.
local function OnEffectFinished(params)
	if not params or not params.wtOwner then return end
	-- Утилизируем по концу ЗАТУХАНИЯ. Движение и «поп» сюда тоже приходят, если
	-- их когда-нибудь выдадут с needEvent — обходить из-за них все пулы незачем.
	if params.effectType and params.effectType ~= ET_FADE then return end
	local owner = params.wtOwner
	for _, events in pairs(animationData) do      -- по зонам
		for i = #events, 1, -1 do
			local rec = events[i]
			if rec and not rec.recycled and rec.w and rec.w:IsEqual(owner) then
				recycle(rec, events, i)
				return
			end
		end
	end
end

-- Старение (раз в секунду, EVENT_SECOND_TIMER): строки, не вытесненные новыми из
-- стопки, живут rec.viewTime секунд (VIEW_TIME_SEC / animationSpeed), затем
-- гаснут и утилизируются (как Age в ShowDDmod).
--
-- Утилизацию делает OnEffectFinished по концу затухания — поэтому fade-out
-- выдаётся с needEvent = true. Этот же обход остаётся страховкой: если событие
-- не доставлено, следующий тик уберёт строку по возрасту.
--
-- Затухание стартует за столько тиков до конца, сколько оно длится
-- (rec.fadeStartAge). Пока это было жёстко «за одну секунду», медленная
-- анимация обрывала фейд на середине: при скорости 50 он длится 2 с.
local function SecondSweep()
	for _, events in pairs(animationData) do
		for i = #events, 1, -1 do
			local rec = events[i]
			if rec and not rec.recycled then
				local viewTime  = rec.viewTime or VIEW_TIME_SEC
				local fadeOutMs = rec.fadeOutMs or FADE_OUT_MS
				local fadeStart = rec.fadeStartAge or (viewTime - 1)
				rec.age = (rec.age or 0) + 1
				if rec.age >= viewTime then
					recycle(rec, events, i)
				elseif rec.age == fadeStart then
					rec.w:PlayFadeEffect(rec.masterAlpha, 0, fadeOutMs, EA_MONOTONOUS_INCREASE, true)
					-- у иконки needEvent = false: OnEffectFinished матчит только
					-- rec.w, лишнее событие всё равно никуда не приведёт
					if rec.iconW then
						rec.iconW:PlayFadeEffect(rec.masterAlpha, 0, fadeOutMs, EA_MONOTONOUS_INCREASE, false)
					end
				end
			end
		end
	end
end

-- Немедленно убрать все активные показы (демо/смена профиля).
local function FlushActive()
	for _, events in pairs(animationData) do
		for i = #events, 1, -1 do
			recycle(events[i], events, i)
		end
	end
	-- легаси-пул (при смене движка/профиля не оставлять висящих строк)
	for _, pool in pairs(legacyData) do
		for _, arr in pairs(pool) do
			for i = #arr, 1, -1 do
				legacyRecycle(arr[i], arr, i)
			end
		end
	end
end

-- Разрешение или масштаб интерфейса сменились (EVENT_POS_CONVERTER_CHANGED):
-- центр экрана, от которого считаются все зоны, другой. Кэш центра жил до
-- перезагрузки аддонов, и зоны съезжали. Висящие строки стоят по старому
-- центру — их убираем, новые встанут по новому.
local function OnPosConverterChanged()
	centerX, centerY = nil, nil
	FlushActive()
end

--------------------------------------------------------------------------------
-- Интерфейс
--------------------------------------------------------------------------------

module.scrollAreas                = scrollAreas
module.animationStyles            = animationStyles
module.stickyAnimationStyles      = stickyAnimationStyles
module.IsScrollAreaActive         = IsScrollAreaActive
module.UpdateScrollAreas          = UpdateScrollAreas
module.RegisterAnimationStyle     = RegisterAnimationStyle
module.RegisterStickyAnimationStyle = RegisterStickyAnimationStyle
module.IterateScrollAreas         = IterateScrollAreas
module.BindWidgets                = BindWidgets
module.ResolveName                = ResolveName
module.DisplayEvent               = DisplayEvent
module.DisplayMessage             = DisplayMessage
module.OnEffectFinished           = OnEffectFinished
module.SecondSweep                = SecondSweep
module.FlushActive                = FlushActive
module.OnPosConverterChanged      = OnPosConverterChanged
module.Tick                       = Tick  -- легаси-движок: покадровый тик из OnFrame
module.GetAreaAnchorScreen        = GetAreaAnchorScreen  -- режим расстановки (Mover)
module.SetAreaOffsetFromScreen    = SetAreaOffsetFromScreen

-- Фасады как в upstream
MikSBT.DisplayMessage          = DisplayMessage
MikSBT.IterateScrollAreas      = IterateScrollAreas
MikSBT.RegisterAnimationStyle  = RegisterAnimationStyle
MikSBT.RegisterStickyAnimationStyle = RegisterStickyAnimationStyle
