-- SPDX-License-Identifier: GPL-3.0-or-later
--------------------------------------------------------------------------------
-- AnimationStyles.lua — позиционные обработчики стилей (порт MSBTAnimationStyles).
--
-- Кто их вызывает:
--   * ЛЕГАСИ-движок (Animations.Tick, включается профильным legacyEngine) —
--     покадрово: initHandler на старте (позиция + scrollTime + анти-оверлап
--     стэггер по elapsedTime), затем animationHandler(de, pct) каждый кадр.
--     Это оригинальный непрерывный скролл MSBT.
--   * Модерн-движок (RollList + нативные эффекты) их НЕ вызывает — там дискретные
--     слоты. Правки здесь его не затрагивают.
--
-- Контракт обработчика: пишет de.positionX/positionY в MSBT-пространстве
-- (0..scrollHeight, +Y вверх, якорь снизу) и опц. de.textScale (Pow «поп»).
-- Виджет напрямую НЕ трогаем — движок применяет position/textScale (развязка).
--
-- Полностью портированы Straight / Static / Pow (Normal+Jiggle). Кривые стили
-- Parabola/Horizontal/Angled (нужен точный замер ширины строки, R1) пока
-- алиасятся на Straight, чтобы старые профили резолвились.
--------------------------------------------------------------------------------

local math_floor  = math.floor
local math_ceil   = math.ceil
local math_random = math.random

-- Pow sticky константы (как в оригинале)
local POW_FADE_IN_TIME  = 0.17
local POW_DISPLAY_TIME   = 1.5
local POW_FADE_OUT_TIME  = 0.5
local POW_TEXT_DELTA     = 0.7    -- «поп» крита: масштаб 1 -> 1.7 -> 1
local JIGGLE_DELAY_TIME  = 0.05

local STATIC_DISPLAY_TIME = 3.15

-- 260 пикселей за 3 секунды
local MOVEMENT_SPEED = (3 / 260)
local MIN_VERTICAL_SPACING = 8

--------------------------------------------------------------------------------
-- Pow (sticky): без движения + «поп» масштабом (+ опц. дрожание)
--------------------------------------------------------------------------------

local function AnimatePowNormal(displayEvent, animationProgress)
	local fadeInPercent = POW_FADE_IN_TIME / displayEvent.scrollTime
	if animationProgress <= fadeInPercent then
		displayEvent.textScale = 1 + ((1 - animationProgress / fadeInPercent) * POW_TEXT_DELTA)
	else
		displayEvent.textScale = 1
	end
end

local function AnimatePowJiggle(displayEvent, animationProgress)
	local fadeInPercent = POW_FADE_IN_TIME / displayEvent.scrollTime
	if animationProgress <= fadeInPercent then
		displayEvent.textScale = 1 + ((1 - animationProgress / fadeInPercent) * POW_TEXT_DELTA)
		return
	elseif animationProgress <= displayEvent.fadePercent then
		displayEvent.textScale = 1
		local elapsedTime = displayEvent.elapsedTime
		if (elapsedTime - displayEvent.timeLastJiggled) > JIGGLE_DELAY_TIME then
			displayEvent.positionX = displayEvent.originalPositionX + math_random(-1, 1)
			displayEvent.positionY = displayEvent.originalPositionY + math_random(-1, 1)
			displayEvent.timeLastJiggled = elapsedTime
		end
	end
end

--------------------------------------------------------------------------------
-- Straight — вертикальный непрерывный скролл
--------------------------------------------------------------------------------

local function ScrollUp(displayEvent, animationProgress)
	displayEvent.positionY = displayEvent.scrollHeight * animationProgress
end

local function ScrollDown(displayEvent, animationProgress)
	displayEvent.positionY = displayEvent.scrollHeight - displayEvent.scrollHeight * animationProgress
end

local function anchorStartX(de)
	local a = de.anchorPoint
	if a == "BOTTOMLEFT" then return 0
	elseif a == "BOTTOMRIGHT" then return de.scrollWidth
	else return de.scrollWidth / 2 end
end

local function InitStraight(newDisplayEvent, activeDisplayEvents, direction, _behavior)
	newDisplayEvent.scrollTime = newDisplayEvent.scrollHeight * MOVEMENT_SPEED
	newDisplayEvent.positionX = anchorStartX(newDisplayEvent)

	local numActiveAnimations = #activeDisplayEvents

	if direction == "Down" then
		newDisplayEvent.animationHandler = ScrollDown
		if numActiveAnimations == 0 then return end

		-- Анти-оверлап: сдвигаем elapsedTime уже активных, чтобы новые строки не
		-- налезали на предыдущие (порт InitStraight, ветка Down).
		local perPixelTime = MOVEMENT_SPEED / newDisplayEvent.animationSpeed
		local currentDisplayEvent = newDisplayEvent
		local prevDisplayEvent, topTimeCurrent
		for x = numActiveAnimations, 1, -1 do
			prevDisplayEvent = activeDisplayEvents[x]
			topTimeCurrent = currentDisplayEvent.elapsedTime + (currentDisplayEvent.fontSize + MIN_VERTICAL_SPACING) * perPixelTime
			if prevDisplayEvent.elapsedTime < topTimeCurrent then
				prevDisplayEvent.elapsedTime = topTimeCurrent
			else
				break
			end
			currentDisplayEvent = prevDisplayEvent
		end
	else
		newDisplayEvent.animationHandler = ScrollUp
		if numActiveAnimations == 0 then return end

		local perPixelTime = MOVEMENT_SPEED / newDisplayEvent.animationSpeed
		local currentDisplayEvent = newDisplayEvent
		local prevDisplayEvent, topTimePrev
		for x = numActiveAnimations, 1, -1 do
			prevDisplayEvent = activeDisplayEvents[x]
			topTimePrev = prevDisplayEvent.elapsedTime - (prevDisplayEvent.fontSize + MIN_VERTICAL_SPACING) * perPixelTime
			if topTimePrev < currentDisplayEvent.elapsedTime then
				prevDisplayEvent.elapsedTime = currentDisplayEvent.elapsedTime + (prevDisplayEvent.fontSize + MIN_VERTICAL_SPACING) * perPixelTime
			else
				return
			end
			currentDisplayEvent = prevDisplayEvent
		end
	end
end

--------------------------------------------------------------------------------
-- Static — без движения, стэкается над/под уже активными
--------------------------------------------------------------------------------

local function Hold() end

local function InitStatic(newDisplayEvent, activeDisplayEvents, direction, _behavior)
	newDisplayEvent.scrollTime = STATIC_DISPLAY_TIME
	newDisplayEvent.animationHandler = Hold
	newDisplayEvent.positionX = anchorStartX(newDisplayEvent)

	local numActiveAnimations = #activeDisplayEvents
	local positionY
	if direction == "Down" then
		positionY = newDisplayEvent.scrollHeight
		if numActiveAnimations > 0 then
			positionY = activeDisplayEvents[numActiveAnimations].positionY - newDisplayEvent.fontSize - MIN_VERTICAL_SPACING
			if positionY < 0 then positionY = newDisplayEvent.scrollHeight end
		end
	else
		positionY = 0
		if numActiveAnimations > 0 then
			positionY = activeDisplayEvents[numActiveAnimations].positionY + newDisplayEvent.fontSize + MIN_VERTICAL_SPACING
			if positionY > newDisplayEvent.scrollHeight then positionY = 0 end
		end
	end

	-- Вытеснить старые, которые новый перекрывает (форс-завершение).
	if numActiveAnimations > 0 then
		local topNew = positionY + newDisplayEvent.fontSize
		local bottomNew = positionY
		for x = 1, numActiveAnimations - 1 do
			local oldDisplayEvent = activeDisplayEvents[x]
			local bottomOld = oldDisplayEvent.positionY
			local topOld = bottomOld + oldDisplayEvent.fontSize
			if (topNew >= bottomOld and topNew <= topOld) or (bottomNew >= bottomOld and bottomNew <= topOld) then
				oldDisplayEvent.elapsedTime = oldDisplayEvent.scrollTime
			end
		end
	end

	newDisplayEvent.positionY = positionY
end

--------------------------------------------------------------------------------
-- Pow (sticky) init — стэк вокруг центра + выбор Normal/Jiggle
--------------------------------------------------------------------------------

local function InitPow(newDisplayEvent, activeDisplayEvents, direction, behavior)
	local animationSpeed = newDisplayEvent.animationSpeed
	local scrollTime = POW_FADE_IN_TIME + (POW_DISPLAY_TIME / animationSpeed) + POW_FADE_OUT_TIME
	newDisplayEvent.scrollTime = scrollTime * animationSpeed
	newDisplayEvent.fadePercent = (POW_FADE_IN_TIME + (POW_DISPLAY_TIME / animationSpeed)) / scrollTime

	newDisplayEvent.animationHandler = (behavior == "Jiggle") and AnimatePowJiggle or AnimatePowNormal
	newDisplayEvent.textScale = 1

	newDisplayEvent.positionX = anchorStartX(newDisplayEvent)
	newDisplayEvent.positionY = newDisplayEvent.scrollHeight / 2
	newDisplayEvent.originalPositionX = newDisplayEvent.positionX
	newDisplayEvent.originalPositionY = newDisplayEvent.positionY
	newDisplayEvent.timeLastJiggled = 0

	local numActiveAnimations = #activeDisplayEvents
	if numActiveAnimations == 0 then return end

	if direction == "Down" then
		local middleSticky = math_floor((numActiveAnimations + 2) / 2)
		activeDisplayEvents[middleSticky].originalPositionY = newDisplayEvent.scrollHeight / 2
		activeDisplayEvents[middleSticky].positionY = activeDisplayEvents[middleSticky].originalPositionY
		for x = middleSticky - 1, 1, -1 do
			activeDisplayEvents[x].originalPositionY = activeDisplayEvents[x + 1].originalPositionY - activeDisplayEvents[x].fontSize - MIN_VERTICAL_SPACING
			activeDisplayEvents[x].positionY = activeDisplayEvents[x].originalPositionY
		end
		for x = middleSticky + 1, numActiveAnimations do
			activeDisplayEvents[x].originalPositionY = activeDisplayEvents[x - 1].originalPositionY + activeDisplayEvents[x - 1].fontSize + MIN_VERTICAL_SPACING
			activeDisplayEvents[x].positionY = activeDisplayEvents[x].originalPositionY
		end
		newDisplayEvent.originalPositionY = activeDisplayEvents[numActiveAnimations].originalPositionY + activeDisplayEvents[numActiveAnimations].fontSize + MIN_VERTICAL_SPACING
		newDisplayEvent.positionY = newDisplayEvent.originalPositionY
	else
		local middleSticky = math_ceil(numActiveAnimations / 2)
		activeDisplayEvents[middleSticky].originalPositionY = newDisplayEvent.scrollHeight / 2
		activeDisplayEvents[middleSticky].positionY = activeDisplayEvents[middleSticky].originalPositionY
		for x = middleSticky - 1, 1, -1 do
			activeDisplayEvents[x].originalPositionY = activeDisplayEvents[x + 1].originalPositionY + activeDisplayEvents[x + 1].fontSize + MIN_VERTICAL_SPACING
			activeDisplayEvents[x].positionY = activeDisplayEvents[x].originalPositionY
		end
		for x = middleSticky + 1, numActiveAnimations do
			activeDisplayEvents[x].originalPositionY = activeDisplayEvents[x - 1].originalPositionY - activeDisplayEvents[x].fontSize - MIN_VERTICAL_SPACING
			activeDisplayEvents[x].positionY = activeDisplayEvents[x].originalPositionY
		end
		newDisplayEvent.originalPositionY = activeDisplayEvents[numActiveAnimations].originalPositionY - activeDisplayEvents[numActiveAnimations].fontSize - MIN_VERTICAL_SPACING
		newDisplayEvent.positionY = newDisplayEvent.originalPositionY
	end
end

--------------------------------------------------------------------------------
-- Регистрация. Кривые стили пока алиасятся на Straight (профили резолвятся).
--------------------------------------------------------------------------------

MikSBT.RegisterAnimationStyle("Straight",   InitStraight, "Up;Down", nil)
MikSBT.RegisterAnimationStyle("Static",     InitStatic,   "Up;Down", nil)
MikSBT.RegisterAnimationStyle("Parabola",   InitStraight, "Up;Down", nil) -- alias (кривой — R1)
MikSBT.RegisterAnimationStyle("Horizontal", InitStraight, "Up;Down", nil) -- alias (кривой — R1)
MikSBT.RegisterAnimationStyle("Angled",     InitStraight, "Up;Down", nil) -- alias (кривой — R1)

MikSBT.RegisterStickyAnimationStyle("Pow",    InitPow,    "Up;Down", "Normal;Jiggle")
MikSBT.RegisterStickyAnimationStyle("Static", InitStatic, "Up;Down", nil)
