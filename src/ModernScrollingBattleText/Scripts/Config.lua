-- SPDX-License-Identifier: GPL-3.0-or-later
--------------------------------------------------------------------------------
-- Config.lua — запасная плоская форма настроек по /msbt classic.
-- Паттерн ModernBossMod: clone-строки кнопок + RegisterReactionHandler (LMB/RMB).
-- БЕЗ регистрации ESC-последовательности => нет риска ZOMBIE-бана (R6).
-- Полный редактор — Options.lua (/msbt, AceConfig/AceGUI-Allods); здесь только
-- мастер-тумблеры и базовые параметры на случай, если Ace-GUI не поднимется.
--------------------------------------------------------------------------------

local module = {}
MikSBT.Config = module

local Profiles   = MikSBT.Profiles
local Animations = MikSBT.Animations
local L          = MikSBT.translations

local wtConfigForm, wtConfigTitle
local rowWidgets = {}
local rowByName = {}
local built = false

--------------------------------------------------------------------------------
-- Действия строк
--------------------------------------------------------------------------------

local function hide()
	if wtConfigForm then wtConfigForm:Show(false) end
end

local function demo()
	if MikSBT.Animations.FlushActive then MikSBT.Animations.FlushActive() end
	MikSBT.DisplayMessage("1234", "Outgoing", false, 1, 1, 0)
	MikSBT.DisplayMessage("-567", "Incoming", false, 1, 0, 0)
	MikSBT.DisplayMessage("+890", "Incoming", false, 0, 1, 0)
	MikSBT.DisplayMessage("CRIT 4321", "Outgoing", true, 1, 1, 0, 26)
end

local function areaEnabled(name)
	local sa = Profiles.currentProfile.scrollAreas[name]
	return sa and not sa.disabled or false
end

-- NB: писать `enabled and nil or true` нельзя — `true and nil` даёт nil, а
-- `nil or true` снова true, то есть тумблер всегда СТАВИЛ флаг и включить
-- обратно было нечем. Снятие override — это именно nil, ветвление явное.
local function disabledFlag(enabled)
	if enabled then return nil end
	return true
end

local function setAreaEnabled(name, enabled)
	Profiles.SetOption("scrollAreas." .. name, "disabled", disabledFlag(enabled))
	Animations.UpdateScrollAreas()
end

-- *Disabled-флаги: "включено" = НЕ установлен флаг (инверсия).
local function flagEnabled(field)
	return not Profiles.currentProfile[field]
end
local function setFlagEnabled(field, enabled)
	Profiles.SetOption(nil, field, disabledFlag(enabled))
end
-- bool-настройка (по умолчанию false): значение или nil (снять override).
local function boolGet(field)
	return Profiles.currentProfile[field] and true or false
end
local function boolSet(field, v)
	Profiles.SetOption(nil, field, v or nil)
end
-- числовая настройка.
local function numGet(field) return Profiles.currentProfile[field] end
local function numSet(field, v) Profiles.SetOption(nil, field, v) end

-- Строки: toggle (bool), step (число ±step с клампом), action (кнопка).
local ROWS = {
	{ label = L.OPT_ENABLED, kind = "toggle",
		get = function() return not Profiles.IsModDisabled() end,
		set = function(v) Profiles.SetOptionUserDisabled(not v) end },
	{ label = L.OPT_AREA .. ": " .. L.MSG_INCOMING, kind = "toggle",
		get = function() return areaEnabled("Incoming") end,
		set = function(v) setAreaEnabled("Incoming", v) end },
	{ label = L.OPT_AREA .. ": " .. L.MSG_OUTGOING, kind = "toggle",
		get = function() return areaEnabled("Outgoing") end,
		set = function(v) setAreaEnabled("Outgoing", v) end },
	{ label = L.OPT_AREA .. ": " .. L.MSG_NOTIFICATION, kind = "toggle",
		get = function() return areaEnabled("Notification") end,
		set = function(v) setAreaEnabled("Notification", v) end },
	{ label = L.OPT_AREA .. ": " .. L.MSG_STATIC, kind = "toggle",
		get = function() return areaEnabled("Static") end,
		set = function(v) setAreaEnabled("Static", v) end },
	{ label = L.OPT_ANIMATION_SPEED, kind = "step", step = 10, min = 50, max = 300,
		get = function() return Profiles.currentProfile.animationSpeed end,
		set = function(v) Profiles.SetOption(nil, "animationSpeed", v) end },
	{ label = L.OPT_FONT_SIZE, kind = "step", step = 1, min = 8, max = 36,
		get = function() return Profiles.currentProfile.normalFontSize end,
		set = function(v) Profiles.SetOption(nil, "normalFontSize", v) end },
	{ label = L.OPT_CRIT_SIZE, kind = "step", step = 1, min = 8, max = 42,
		get = function() return Profiles.currentProfile.critFontSize end,
		set = function(v) Profiles.SetOption(nil, "critFontSize", v) end },
	{ label = L.OPT_SHOW_POWER, kind = "toggle",
		get = function() return boolGet("showAllPowerGains") end,
		set = function(v) boolSet("showAllPowerGains", v) end },
	-- Фаза 4: плоская сетка настроек (пороги, формат чисел, отображение)
	{ label = L.OPT_DAMAGE_THRESHOLD, kind = "step", step = 50, min = 0, max = 5000,
		get = function() return numGet("damageThreshold") end, set = function(v) numSet("damageThreshold", v) end },
	{ label = L.OPT_HEAL_THRESHOLD, kind = "step", step = 50, min = 0, max = 5000,
		get = function() return numGet("healThreshold") end, set = function(v) numSet("healThreshold", v) end },
	{ label = L.OPT_COOLDOWN_THRESHOLD, kind = "step", step = 1, min = 0, max = 60,
		get = function() return numGet("cooldownThreshold") end, set = function(v) numSet("cooldownThreshold", v) end },
	{ label = L.OPT_ABBREVIATE, kind = "toggle",
		get = function() return boolGet("shortenNumbers") end, set = function(v) boolSet("shortenNumbers", v) end },
	{ label = L.OPT_GROUP_DIGITS, kind = "toggle",
		get = function() return boolGet("groupNumbers") end, set = function(v) boolSet("groupNumbers", v) end },
	{ label = L.OPT_TEXT_SHADOW, kind = "toggle",
		get = function() return flagEnabled("textShadowingDisabled") end, set = function(v) setFlagEnabled("textShadowingDisabled", v) end },
	{ label = L.OPT_STICKY_CRITS, kind = "toggle",
		get = function() return flagEnabled("stickyCritsDisabled") end, set = function(v) setFlagEnabled("stickyCritsDisabled", v) end },
	{ label = L.OPT_SKILL_ICONS, kind = "toggle",
		get = function() return flagEnabled("skillIconsDisabled") end, set = function(v) setFlagEnabled("skillIconsDisabled", v) end },
	{ label = L.OPT_SKILL_NAMES, kind = "toggle",
		get = function() return flagEnabled("skillNamesDisabled") end, set = function(v) setFlagEnabled("skillNamesDisabled", v) end },
	{ label = L.OPT_SOUNDS, kind = "toggle",
		get = function() return flagEnabled("soundsDisabled") end, set = function(v) setFlagEnabled("soundsDisabled", v) end },
	{ label = L.OPT_H_TEST, kind = "action", action = demo },
	{ label = L.OPT_CLOSE, kind = "action", action = hide },
}

--------------------------------------------------------------------------------
-- Рендер
--------------------------------------------------------------------------------

local function rowText(row)
	if row.kind == "toggle" then
		return row.label .. ": " .. (row.get() and L.ON or L.OFF)
	elseif row.kind == "step" then
		return row.label .. ": " .. tostring(row.get())
	end
	return row.label
end

local function refreshLabels()
	for i = 1, #ROWS do
		local w = rowWidgets[i]
		if w then w:SetVal("button_label", ToWS(rowText(ROWS[i]))) end
	end
end

local function buildRows()
	if built then return end
	if not wtConfigForm then return end
	local template = wtConfigForm:GetChildChecked("ConfigBtn", false)
	if not template then return end
	local btnDesc = template:GetWidgetDesc()
	template:Show(false)
	if not btnDesc then return end

	local y0, h = 34, 28
	for i = 1, #ROWS do
		local clone = wtConfigForm:CreateChildByDesc(btnDesc)
		if clone and clone.IsValid and clone:IsValid() then
			local nm = "MSBTCfgRow" .. i
			clone:SetName(nm)
			rowByName[nm] = i
			local p = clone:GetPlacementPlain()
			if type(p) == "table" then
				p.posY, p.highPosY = y0 + (i - 1) * h, y0 + (i - 1) * h
				clone:SetPlacementPlain(p)
			end
			clone:Show(true)
			rowWidgets[i] = clone
		end
	end
	built = true
	refreshLabels()
end

--------------------------------------------------------------------------------
-- Реакции
--------------------------------------------------------------------------------

local function applyRow(i, dir)
	local row = ROWS[i]
	if not row then return end
	if row.kind == "toggle" then
		row.set(not row.get())
		if Profiles.Save then Profiles.Save() end
		refreshLabels()
	elseif row.kind == "step" then
		local v = (row.get() or row.min) + dir * row.step
		if v < row.min then v = row.min end
		if v > row.max then v = row.max end
		row.set(v)
		if Profiles.Save then Profiles.Save() end
		refreshLabels()
	elseif row.kind == "action" then
		row.action()
	end
end

local function onRow(params)
	if not params or not params.sender then return end
	local i = rowByName[params.sender]
	if i then applyRow(i, 1) end -- LMB: toggle / +
end

local function onRowRmb(params)
	if not params or not params.sender then return end
	local i = rowByName[params.sender]
	if i then applyRow(i, -1) end -- RMB: -
end

--------------------------------------------------------------------------------
-- Bind / Toggle (зовётся из Init)
--------------------------------------------------------------------------------

local function Bind()
	if not mainForm then return end
	wtConfigForm = mainForm:GetChildChecked("ConfigForm", false)
	if wtConfigForm then
		wtConfigTitle = wtConfigForm:GetChildChecked("ConfigTitle", false)
	end
	common.RegisterReactionHandler(onRow,    "msbt_cfg_row")
	common.RegisterReactionHandler(onRowRmb, "msbt_cfg_row_rmb")
end

local function Toggle()
	if not wtConfigForm then return end
	local vis = wtConfigForm:IsVisible()
	if vis then
		wtConfigForm:Show(false)
	else
		buildRows()
		if wtConfigTitle then
			wtConfigTitle:SetVal("text", ToWS("MSBT " .. tostring(ADDON_VERSION)))
		end
		refreshLabels()
		wtConfigForm:Show(true)
	end
end

module.Bind   = Bind
module.Toggle = Toggle
module.Demo   = demo
