-- SPDX-License-Identifier: GPL-3.0-or-later
--------------------------------------------------------------------------------
-- Loot.lua — уведомления о добыче. Порт MSBTLoot.lua.
--
-- Используем EVENT_AVATAR_ITEM_TAKEN — это настоящее событие получения предмета
-- игроком (категория Loot). РАНЬШЕ висели на EVENT_CONTAINER_ITEM_ADDED, но оно
-- срабатывает на ЛЮБОЕ изменение контейнеров игрока (банк/экипировка/синк на
-- входе), пачками по сотне — и itemLib.GetItemInfo на тех id падал
-- "game item not found" (спам + errorCounter), да ещё и флудил всплывашками.
--
-- itemObject — ValuedObject: имя берём из живого предмета (GetItemInfo, под
-- guard'ом itemLib.IsItem, без падений), иконку — прямо из VO (GetImage).
-- Денег/валюты тут нет (отдельная механика) — не портируем.
--------------------------------------------------------------------------------

local module = {}
MikSBT.Loot = module

-- Имя + иконка предмета из ValuedObject события. IsItem — нефатальная проверка
-- валидности (как в ModernUI), чтобы не звать GetItemInfo на «не-предмете».
local function itemNameAndIcon(vo)
	if not vo then return "item", nil end
	local tex = vo.GetImage and vo:GetImage() or nil
	local id  = vo.GetId and vo:GetId() or nil
	if id and itemLib.IsItem(id) then
		local info = itemLib.GetItemInfo(id)
		if type(info) == "table" and info.name then return FromWS(info.name), tex end
	end
	-- фолбэк: текстовое представление самого VO
	if vo.GetText then
		local t = vo:GetText()
		if t then return FromWS(t), tex end
	end
	return "item", tex
end

-- EVENT_AVATAR_ITEM_TAKEN: itemObject (ValuedObject), actionType (string)
local function OnItemTaken(params)
	if not params or not params.itemObject then return end
	local cp = MikSBT.Profiles.currentProfile
	if not cp then return end
	local es = cp.events.NOTIFICATION_LOOT
	if not es or es.disabled then return end
	if not MikSBT.Animations.IsScrollAreaActive(es.scrollArea) then return end

	local name, tex = itemNameAndIcon(params.itemObject)
	-- позиции FormatEvent: message, amount, damageType, overhealAmount,
	-- powerType, name, class, effectName
	local message = MikSBT.Main.FormatEvent(es.message, nil, nil, nil, nil, nil, nil, name)
	MikSBT.Animations.DisplayEvent(es, message, tex)
end

local enabled = false
local function Enable()
	if enabled then return end
	enabled = true
	common.RegisterEventHandler(OnItemTaken, "EVENT_AVATAR_ITEM_TAKEN")
end

module.Enable = Enable
