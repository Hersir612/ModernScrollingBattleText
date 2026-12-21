-- SPDX-License-Identifier: GPL-3.0-or-later
--------------------------------------------------------------------------------
-- Cooldowns.lua — уведомления о готовности способностей. Порт MSBTCooldowns.lua.
--
-- Allods-модель: EVENT_SPELLBOOK_ELEMENT_EFFECT с effect == EFFECT_TYPE_COOLDOWN_
-- STARTED (есть duration) / EFFECT_TYPE_COOLDOWN_FINISHED. Готовность приходит
-- СОБЫТИЕМ (свой таймер не нужен). Порог cooldownThreshold отсекает короткие КД.
-- TODO: точный резолв имени способности по SpellId (пока "Ability").
-- item-cooldowns WoW не портируются (нет аналога) — вырезаны.
--------------------------------------------------------------------------------

local module = {}
MikSBT.Cooldowns = module

-- Числовые enum-константы движка (читаются как глобалы).
local EFFECT_STARTED  = EFFECT_TYPE_COOLDOWN_STARTED
local EFFECT_FINISHED = EFFECT_TYPE_COOLDOWN_FINISHED

local started = {} -- spellId -> duration(ms)

local function spellNameFor(_id)
	-- TODO: резолв имени по SpellId (нет прямого API в наличии). Пока пусто.
	return ""
end

local function OnSpellEffect(params)
	if not params or not params.id then return end
	local eff = params.effect

	if eff == EFFECT_STARTED then
		if params.duration then started[params.id] = params.duration end
		return
	end

	if eff ~= EFFECT_FINISHED then return end

	local dur = started[params.id]
	started[params.id] = nil

	local cp = MikSBT.Profiles.currentProfile
	if not cp then return end
	local threshMs = (cp.cooldownThreshold or 5) * 1000
	if not dur or dur < threshMs then return end -- слишком короткий КД

	local es = cp.events.NOTIFICATION_COOLDOWN
	if not es or es.disabled then return end
	if not MikSBT.Animations.IsScrollAreaActive(es.scrollArea) then return end

	local name = spellNameFor(params.id)
	if name == "" then name = "Ability" end
	-- позиции FormatEvent: message, amount, damageType, overhealAmount,
	-- powerType, name, class, effectName
	local message = MikSBT.Main.FormatEvent(es.message, nil, nil, nil, nil, nil, nil, name)
	MikSBT.Animations.DisplayEvent(es, message)
end

-- Сброс на новом аватаре: КД, у которых _STARTED пришёл, а _FINISHED уже нет
-- (смена локации, релог, снятая способность), иначе таблица растёт всю сессию.
local function ResetStarted()
	for id in pairs(started) do started[id] = nil end
end

local enabled = false
local function Enable()
	if enabled then return end
	enabled = true
	-- id-based эффекты способностей (книга умений + спеллы вне книги).
	-- EVENT_ACTION_PANEL_ELEMENT_EFFECT (index-based) — не используем.
	common.RegisterEventHandler(OnSpellEffect, "EVENT_SPELLBOOK_ELEMENT_EFFECT")
	common.RegisterEventHandler(OnSpellEffect, "EVENT_DEFAULT_SPELL_EFFECT")
	common.RegisterEventHandler(ResetStarted,  "EVENT_AVATAR_CREATED")
end

module.Enable = Enable
