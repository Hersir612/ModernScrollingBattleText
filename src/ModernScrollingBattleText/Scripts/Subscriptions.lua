-- SPDX-License-Identifier: GPL-3.0-or-later
--------------------------------------------------------------------------------
-- Subscriptions.lua — подписка на события движка по ролям.
--
-- Урон, лечение, здоровье и баффы — ПЕРСОНАЛЬНЫЕ события
-- (api/functions/CommonEnablePersonalEvent.md): клиент формирует их только для
-- тех объектов, на которые хоть один аддон включил пару (событие : объект), —
-- вручную или регистрацией с фильтром по id объекта. Таблица пар общая на весь
-- интерфейс, поэтому регистрация БЕЗ фильтра тоже получает события — но только
-- те, что включил кто-то другой. Так MSBT и жил до v0.4: цифры приходили, пока
-- рядом стояли ModernUI или ModernDamageMeter, а родную визуализацию урона
-- (ContextDamageVisualization) MSBT выгружает сам.
--
-- Роль задаёт событие и охват. Для роли с обработчиком регистрируется
-- { [поле] = id }. Роль без обработчика включает только персональную пару:
-- так боевые события получают один раз общим обработчиком, даже когда
-- совпадают обе стороны или движок пришлёт источник только в *_UPDATE.
-- Sync снимает ушедшие id и регистрирует новые. При отписке передаём ту же
-- таблицу фильтра и тот же registerPersonal, что при регистрации.
--
-- personal:
--   true     — фильтр сам включает пару (registerPersonal по умолчанию);
--   false    — событие не персональное, фильтр только сужает доставку;
--   "manual" — пару включает EnablePersonalEvent, регистрация с false (приём
--              ModernDamageMeter для баффов: без этого счётчик пары удваивается).
--------------------------------------------------------------------------------

local module = {}
MikSBT.Subscriptions = module

local roles = {}
-- Свои юниты: id -> "player" | "pet". Охват "own" подписывается на каждого.
local own = {}

local function register(role, id)
	if not role.handler then
		common.EnablePersonalEvent(role.event, id)
		role.active[id] = true
		return
	end
	local filter = { [role.field] = id }
	if role.personal == "manual" then
		common.EnablePersonalEvent(role.event, id)
		common.RegisterEventHandler(role.handler, role.event, filter, false)
	else
		common.RegisterEventHandler(role.handler, role.event, filter, role.personal)
	end
	role.active[id] = filter
end

local function unregister(role, id)
	local filter = role.active[id]
	if not role.handler then
		common.DisablePersonalEvent(role.event, id)
	elseif role.personal == "manual" then
		common.UnRegisterEventHandler(role.handler, role.event, filter, false)
		common.DisablePersonalEvent(role.event, id)
	else
		common.UnRegisterEventHandler(role.handler, role.event, filter, role.personal)
	end
	role.active[id] = nil
end

local function syncRole(role)
	local avatarId = MikSBT.avatarId
	for id in pairs(role.active) do
		local wanted
		if role.scope == "own" then wanted = own[id] ~= nil else wanted = (id == avatarId) end
		if not wanted then unregister(role, id) end
	end
	if role.scope == "own" then
		for id in pairs(own) do
			if not role.active[id] then register(role, id) end
		end
	elseif avatarId and not role.active[avatarId] then
		register(role, avatarId)
	end
end

-- GetFollowers охватывает питомцев, ассистентов и турели. GetActivePet
-- дополняет список. Отдельная пара питомца нужна и тогда, когда в событии
-- доступен его id, а id владельца движок ещё не прислал.
local function refreshOwn()
	for id in pairs(own) do own[id] = nil end
	local avatarId = MikSBT.avatarId
	if not avatarId then return end
	own[avatarId] = "player"
	local followers = unit.GetFollowers(avatarId)
	if type(followers) == "table" then
		for _, fid in ipairs(followers) do
			-- GetFollowers может вернуть и самого игрока (ModernDamageMeter): он
			-- себе не пет, а вторая регистрация того же фильтра движком отвергается
			if fid ~= nil and fid ~= avatarId then own[fid] = "pet" end
		end
	end
	local pet = unit.GetActivePet(avatarId)
	if pet ~= nil and pet ~= avatarId then own[pet] = "pet" end
end

-- Пересчитать своих и привести подписки всех ролей к ним. Зовётся, когда
-- известен (или сменился) id аватара и когда меняются его питомцы.
local function Sync()
	refreshOwn()
	for _, role in ipairs(roles) do syncRole(role) end
end

-- spec = { event, handler?, field?, scope = "avatar"|"own", personal = true|false|"manual" }
-- Без handler требуется только event и scope, персональная пара включается вручную.
local function AddRole(spec)
	local role = {
		event = spec.event, handler = spec.handler, field = spec.field,
		scope = spec.scope or "avatar", personal = spec.personal, active = {},
	}
	roles[#roles + 1] = role
	-- аватар уже известен (модуль включили позже Init): подписать сразу
	if MikSBT.avatarId then Sync() end
	return role
end

-- "player" для аватара, "pet" для его подчинённых, иначе nil.
local function UnitOf(id)
	if id == nil then return nil end
	return own[id]
end

module.AddRole = AddRole
module.Sync    = Sync
module.UnitOf  = UnitOf
