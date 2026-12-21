-- SPDX-License-Identifier: GPL-3.0-or-later
-- Shared headless bootstrap: mock the Allods engine surface and load the addon.
--
-- Every test file starts by dofile'ing this and gets back a handle with the
-- observable state (emitted texts, reactions, clone counter) plus the two ways
-- the engine drives the addon: fire() for events and frame() for the frame
-- handler. Keeping this in one place means a new test set costs a few lines
-- instead of a second copy of the mock surface that then drifts.
--
-- SRC is derived from arg[0] so the tests run from the repo root (CI /
-- scripts/test.sh) or from any working directory.

local B = {}

local _arg0 = (arg and arg[0]) or "tests/harness.lua"
local SRC = _arg0:gsub("[^/]*$", "") .. "../src/ModernScrollingBattleText/Scripts/"
B.SRC = SRC

-- events[name] is a LIST of registrations, not one slot: the engine delivers an
-- event to everyone who registered for it, and two modules already share
-- EVENT_AVATAR_CREATED (Init.OnAvatarCreated and Cooldowns.ResetStarted). A
-- single slot silently kept the last registration, so the other handler was
-- never exercised here — the kind of gap that makes a test look green while the
-- code path it claims to cover never runs.
--
-- A registration is { fn, filter, personal }. The filter is matched field by
-- field against the event, as the engine does (CommonRegisterEventHandler.md):
-- a handler registered with { targetId = 1 } never sees a hit on unit 2.
local events = {}

-- Personal events (CommonEnablePersonalEvent.md). The client only GENERATES
-- these for an object some addon enabled the (event : object) pair on — by
-- hand, or by registering with a filter that names the object while
-- registerPersonal is true (the default). The table is global to the whole
-- interface, which is why an addon that registers without a filter still
-- receives them whenever ANOTHER addon enabled the pair: the trap MSBT sat in.
-- The values are the fields that carry the object's id in the event.
-- Client 18.0: damage and heal carry the common header (sourceId / targetId),
-- the heal event is split into unit and device heal, the UNIT_MANA pair is
-- gone and the mana events need an object filter.
local combatFields = { "sourceId", "targetId", "sourceMasterId", "targetMasterId" }
local PERSONAL = {
	EVENT_UNIT_DAMAGE_RECEIVED         = combatFields,
	EVENT_UNIT_HEAL_RECEIVED           = combatFields,
	EVENT_DEVICE_HEAL_RECEIVED         = combatFields,
	EVENT_OBJECT_HEALTH_CHANGED        = { "id" },
	EVENT_OBJECT_BUFF_ADDED            = { "objectId" },
	EVENT_OBJECT_BUFF_REMOVED          = { "objectId" },
	EVENT_OBJECT_BUFF_CHANGED          = { "objectId" },
	EVENT_OBJECT_BUFFS_CHANGED         = { "objectId" },
	EVENT_OBJECT_MANA_CHANGED          = { "id" },
	EVENT_MANA_RECEIVED                = { "unitId", "casterId" },
	EVENT_DEVICE_DAMAGE_RECEIVED       = combatFields,
}
B.PERSONAL = PERSONAL
-- personalCount[event][id]: client 18.0 allows 10 claims per addon and pair.
local personalCount = {}
local PERSONAL_MAX = 10
-- On: a personal event reaches nobody unless its pair was enabled — what the
-- live client does. Off only for a test that means to model "another addon
-- enabled everything".
B.gatePersonal = true
local frameHandler
local frameTimeMs = 100000
local cfg = {}
local clones = 0
local dndId = 0
ENUM_DamageSource_DOT = 2
DND_STATE_NOT_REGISTERED = 0
local textsSet = {}
local reactions = {}
local clonesByName = {}
local delayed = {}      -- очередь common.DelayedCall: { fn, ms, id }
local delayedSeq = 0

local function mkWidget(name)
	local w = { __name = name }
	-- Плейсмент ХРАНИМЫЙ: движок отдаёт текущую геометрию, а не константу.
	-- С литералом на каждый вызов перемещение и размер виджета ненаблюдаемы,
	-- то есть стопку и рост бокса под кегль проверить было нечем.
	w._pl = { posX=0, posY=0, highPosX=0, highPosY=0, sizeX=1024, sizeY=768 }
	function w.GetWidgetDesc(s) return { desc = s.__name } end
	-- Клон наследует размер шаблона. Строка ScrollTextProto в XDB — 300x28, и
	-- это существенно: движок обрезает текст по боксу, поэтому размер должен
	-- быть реальным, а не «во весь экран», иначе крупный кегль в тесте влезает
	-- туда, где в игре обрезался бы.
	function w.CreateChildByDesc(s, d)
		clones = clones + 1
		local c = mkWidget("clone"..clones)
		c._parent = s
		c._pl.sizeX, c._pl.sizeY = 300, 28
		return c
	end
	function w.IsValid(s) return true end
	function w.SetName(s, n) s.__name = n; clonesByName[n] = s end
	-- Прототип строки — 300x28, как в XDB: Animations берёт с него ширину бокса
	-- (protoBoxWidth), и с дефолтными 1024 мок врал бы о геометрии строки.
	function w.GetChildChecked(s, n)
		if not s["_c"..n] then
			s["_c"..n] = mkWidget(n)
			if n == "ScrollTextProto" then s["_c"..n]._pl.sizeX, s["_c"..n]._pl.sizeY = 300, 28 end
		end
		return s["_c"..n]
	end
	-- Optional child: nil when absent (no log spam). ScrollIcon is the one
	-- optional child that really exists in the XDB tree -- it is the template
	-- Animations clones icons from, and stubbing it out would make the whole
	-- icon path untestable here.
	-- ScrollIcon и AceGUIHost — единственные необязательные дети, которые в дереве
	-- XDB реально есть (шаблон иконки и хост бэкенда AceGUI). Остальные имена
	-- отдают nil.
	function w.GetChildUnchecked(s, n)
		-- ScrollMoveHandle — прототип ручки мувера: без него ручки не создаются
		-- вовсе, и тесты мувера проходили по пустому списку
		if n == "ScrollIcon" or n == "AceGUIHost" or n == "ScrollMoveHandle" then
			s["_c"..n] = s["_c"..n] or mkWidget(n)
			return s["_c"..n]
		end
		return nil
	end
	function w.GetPlacementPlain(s)
		local p = {}
		for k, v in pairs(s._pl) do p[k] = v end
		return p
	end
	function w.SetPlacementPlain(s, p)
		for k, v in pairs(p) do s._pl[k] = v end
	end
	function w.SetFade(s, a) end
	function w.SetVal(s, k, v) s._text = v; textsSet[#textsSet+1] = tostring(v) end
	function w.SetClassVal(s, k, v) end
	function w.SetFormat(s, f) s._format = f; _G.__lastFormat = f end
	function w.SetTextScale(s, x) end
	function w.GetTextRect(s) return 0, 0, 40, 20 end
	function w.IsVisible(s) return s._shown end
	-- счётчик скрытий строк: по нему регрессии видят утилизацию слотов
	-- (вытеснение из стопки, старение SecondSweep). Считаем только клоны
	-- строк MSBTScroll*, чтобы иконки и служебные виджеты не шумели.
	function w.Show(s, b)
		s._shown = b
		if b == false and tostring(s.__name):find("^MSBTScroll") then
			_G.__hides = (_G.__hides or 0) + 1
		end
	end
	-- Methods the addon calls directly now that safeCall is gone. Listed
	-- explicitly rather than via a catch-all __index so a typo in a widget
	-- method still fails loudly here instead of being silently absorbed.
	function w.SetBackgroundColor(s, c) s._bg = c end
	function w.SetBackgroundTexture(s, t) s._tex = t; _G.__texCalls = (_G.__texCalls or 0) + 1 end
	function w.GetWString(s) return s._text end
	function w.GetText(s) return s._text end
	function w.GetImage(s) return s._tex end
	function w.GetId(s) return s.__name end
	function w.GetName(s) return s.__name end
	function w.GetParent(s) return s._parent end
	function w.IsEqual(s, other) return s == other end
	function w.GetRealRect(s) return { x1 = 0, y1 = 0, x2 = 1920, y2 = 1080 } end
	function w.GetSmartPlacementPlain(s) return s:GetPlacementPlain() end
	-- запоминаем последнее ЗАТУХАНИЕ строки (не иконки): регрессия проверяет,
	-- что оно просит событие о завершении, по которому строка утилизируется,
	-- и что длительность укладывается в оставшееся строке время
	function w.PlayFadeEffect(s, a, b, ms, alg, needEvent)
		if b == 0 and tostring(s.__name):find("^MSBTScroll") then
			_G.__lastFadeOut = { w = s, needEvent = needEvent, ms = ms }
		end
	end
	-- Движение записываем целиком: по нему тесты видят шаг стопки (сдвиг строки
	-- на слот) — иначе о геометрии судить нечем, виджет только «куда-то поехал».
	-- Эффект сразу доводит виджет до конечной точки, как движок по его концу:
	-- так тест видит, где строки стопки стоят относительно друг друга, а не
	-- только последний сдвиг.
	function w.PlayMoveEffect(s, from, to, ms)
		if tostring(s.__name):find("^MSBTScroll") then
			_G.__lastMove = { w = s, from = from, to = to, ms = ms,
				dy = (to and to.posY or 0) - (from and from.posY or 0) }
			_G.__moves = (_G.__moves or 0) + 1
		end
		if to then s._pl.posX, s._pl.posY = to.posX, to.posY end
	end
	function w.PlayTextScaleEffect(s, a, b, ms) _G.__scalePlays = (_G.__scalePlays or 0) + 1 end
	function w.FinishTextScaleEffect(s, pos, sendEvent) _G.__scaleFinishes = (_G.__scaleFinishes or 0) + 1 end
	function w.FinishAllEffects(s, pos, sendEvent) end
	function w.FinishFadeEffect(s) end
	function w.FinishMoveEffect(s) end
	function w.DNDRegister(s) end
	function w.DNDRegisterGeneric(s)
		dndId = dndId + 1
		s._dnd = dndId
		return dndId
	end
	function w.DNDUnregister(s) s._dnd = nil end
	function w.DestroyWidget(s) clonesByName[s.__name] = nil end
	function w.DNDEnable(s, on) end
	function w.DNDGetState(s) return s._dnd or DND_STATE_NOT_REGISTERED end
	function w.DNDConfirmPickAttempt(s) end
	function w.DNDConfirmDropAttempt(s) end
	function w.DNDCancelDrag(s) end
	return w
end
B.mkWidget = mkWidget

mainForm = mkWidget("ModernScrollingBattleText")
Global = function(name, value) _G[name] = value end

-- enum-глобалы кулдауна
EFFECT_TYPE_COOLDOWN_STARTED = 1
EFFECT_TYPE_COOLDOWN_FINISHED = 2

-- тип завершившегося эффекта в EVENT_EFFECT_FINISHED (движковый enum)
ET_FADE = "ET_FADE"
ET_MOVE = "ET_MOVE"
ET_TEXT_SCALE = "ET_TEXT_SCALE"

-- NB: the addon calls these directly now (safeCall is gone — in-game pcall does
-- not catch engine errors, so the guard was fiction). A missing mock therefore
-- surfaces as a hard failure here instead of being silently swallowed — which is
-- the point: this harness must mirror the engine surface the addon actually uses.
local function sameFilter(a, b)
	if a == nil or b == nil then return a == b end
	for k, v in pairs(a) do if b[k] ~= v then return false end end
	for k, v in pairs(b) do if a[k] ~= v then return false end end
	return true
end

local function enablePersonal(ev, id)
	local fields = PERSONAL[ev]
	-- the live client throws "Method not supported" for anything off the list
	if not fields then error("EnablePersonalEvent: " .. tostring(ev) .. " is not a personal event", 2) end
	personalCount[ev] = personalCount[ev] or {}
	local n = (personalCount[ev][id] or 0) + 1
	if n > PERSONAL_MAX then
		error("EnablePersonalEvent: counter for " .. ev .. ":" .. tostring(id) .. " exceeds " .. PERSONAL_MAX, 2)
	end
	personalCount[ev][id] = n
end

local function disablePersonal(ev, id)
	local n = personalCount[ev] and personalCount[ev][id] or 0
	if n <= 0 then error("DisablePersonalEvent: " .. tostring(ev) .. ":" .. tostring(id) .. " was not enabled", 2) end
	personalCount[ev][id] = (n > 1) and (n - 1) or nil
end

-- The object ids a filter names for a personal event: those are the pairs a
-- registration with registerPersonal enables.
local function personalIds(ev, filter)
	local ids = {}
	if not (PERSONAL[ev] and filter) then return ids end
	for _, value in pairs(filter) do
		if type(value) == "number" then ids[#ids + 1] = value end
	end
	return ids
end

common = {
	SetCursor = function() end,
	UnRegisterReactionHandler = function(fn, name) if reactions[name] == fn then reactions[name] = nil end end,
	RegisterEventHandler = function(fn, ev, filter, registerPersonal)
		events[ev] = events[ev] or {}
		for _, r in ipairs(events[ev]) do
			-- the live client refuses the same (handler, event, params) twice
			-- (ModernDamageMeter parser.lua: "same params already registered")
			if r.fn == fn and sameFilter(r.filter, filter) then
				error("RegisterEventHandler: " .. ev .. " already registered with these params", 2)
			end
		end
		local personal = registerPersonal ~= false
		local reg = { fn = fn, filter = filter, personal = personal }
		if personal then
			for _, id in ipairs(personalIds(ev, filter)) do enablePersonal(ev, id) end
		end
		events[ev][#events[ev] + 1] = reg
	end,
	-- Params must be identical to the registration's (CommonUnRegisterEventHandler.md).
	-- A mismatch is an error here: in the client it silently unsubscribes nothing,
	-- and the handler keeps firing.
	UnRegisterEventHandler = function(fn, ev, filter, unregisterPersonal)
		local list = events[ev] or {}
		for i, r in ipairs(list) do
			if r.fn == fn and sameFilter(r.filter, filter) then
				local personal = unregisterPersonal ~= false
				if personal ~= r.personal then
					error("UnRegisterEventHandler: " .. ev .. " registerPersonal mismatch", 2)
				end
				if personal then
					for _, id in ipairs(personalIds(ev, filter)) do disablePersonal(ev, id) end
				end
				table.remove(list, i)
				return
			end
		end
		error("UnRegisterEventHandler: no " .. ev .. " registration with these params", 2)
	end,
	RegisterFrameHandler = function(fn) frameHandler = fn end,
	UnRegisterFrameHandler = function() end,
	EnablePersonalEvent = function(ev, id) enablePersonal(ev, id) end,
	DisablePersonalEvent = function(ev, id) disablePersonal(ev, id) end,
	RegisterReactionHandler = function(fn, name) reactions[name] = fn end,
	-- Отложенный вызов: в игре это таймер движка, здесь — очередь, которую
	-- тест прогоняет вручную (B.runDelayed). На нём висит дебаунс сохранения
	-- настроек и переоткрытие окна редактора, так что без него весь Options.lua
	-- уходит по синхронной ветке-фолбэку и дебаунс остаётся непроверенным.
	-- сигнатура движка: DelayedCall(delayMs, fn, ...) — задержка первым аргументом
	DelayedCall = function(ms, fn, ...)
		delayedSeq = delayedSeq + 1
		delayed[delayedSeq] = { fn = fn, ms = ms, args = { ... }, n = select("#", ...) }
		return delayedSeq
	end,
	CancelDelayedCall = function(id) if id then delayed[id] = nil end end,
	GetAbsTimeMs = function() return frameTimeMs end,
	GetLocalization = function() return "eng" end,
	LogInfo = function() end,
	StateUnloadManagedAddon = function() end,
	-- Звук. Группа аддона берётся по имени из AddonDesc (<soundsGroups>); пока
	-- тест не подложил __soundGroup, её нет — как в клиенте без банка. Экземпляр
	-- звука помнит, играет ли он, и считает запуски: по ним видно, что звук
	-- создаётся один раз и не перезапускается поверх самого себя.
	IsSoundEnabled = function() return _G.__soundOn ~= false end,
	GetAddonRelatedSoundGroup = function(name, optional)
		_G.__soundGroupCalls = (_G.__soundGroupCalls or 0) + 1
		local g = (name == "MSBTSounds") and _G.__soundGroup or nil
		if not g and not optional then error("no related sound group " .. tostring(name), 2) end
		return g
	end,
	CreateSound = function(id)
		_G.__soundsCreated = (_G.__soundsCreated or 0) + 1
		local s = { id = id, playing = false }
		function s.Play(self) self.playing = true; _G.__soundPlays = (_G.__soundPlays or 0) + 1 end
		function s.IsPlaying(self) return self.playing end
		function s.Stop(self) self.playing = false end
		_G.__lastSound = s
		return s
	end,
	GetPosConverterParams = function() return { fullVirtualSizeX = 1920, fullVirtualSizeY = 1080 } end,
}
userMods = {
	ToWString = function(s) return s end,
	FromWString = function(ws) return ws end,
	SendSelfChatMessage = function() end,
	GetGlobalConfigSection = function(n) return cfg[n] end,
	SetGlobalConfigSection = function(n, t) cfg[n] = t end,
}
object = {
	-- interactive-object existence gate (the addon checks it before GetName /
	-- GetHealthInfo / GetManaInfo, which throw on a despawned object)
	IsExist = function(id) return id ~= nil end,
	GetName = function(id) return "Unit"..tostring(id) end,
	GetManaInfo = function(id) return { value = 500, limit = 1000 } end,
	GetBuffInfo = function(buffId)
		_G.__buffInfoCalls = (_G.__buffInfoCalls or 0) + 1
		return { isPositive = (buffId % 2 == 1) }
	end,
	-- id=1 (аватар) 30% — для low-health триггера; id=2 (цель) 50% — для target-HP%
	GetHealthInfo = function(id) if id == 2 then return { value = 1000, limit = 2000 } end return { value = 30, limit = 100 } end,
	GetBuffBySysName = function(id, sys) return nil end,
}
unit = {
	-- Подчинённые юниты: __followers[ownerId] = { id, ... }, __activePet[ownerId] = id.
	-- По умолчанию у аватара никого нет.
	GetFollowers = function(id) return (_G.__followers and _G.__followers[id]) or {} end,
	GetActivePet = function(id) return _G.__activePet and _G.__activePet[id] or nil end,
	GetRage = function(id) return _G.__rage or 0 end,
}
itemLib = {
	GetItemInfo = function(id) return { name = "Potion" } end,
	IsItem = function(id) return true end,
}
-- Резолв имени и иконки способности. Раньше этих моков не было вовсе, поэтому
-- ветки Parser.actionNameAndIcon по spellId/abilityId не исполнялись ни разу —
-- а это всё семейство *_SPELL_* (самые частые события в бою). Счётчики нужны
-- регрессии на кэш: повтор того же id не должен спрашивать движок снова.
spellLib = {
	GetDescription = function(id)
		_G.__spellDescCalls = (_G.__spellDescCalls or 0) + 1
		return { name = "Spell"..tostring(id), texture = "spell"..tostring(id)..".png" }
	end,
	GetIcon = function(id) return "spell"..tostring(id)..".png" end,
}
avatar = {
	-- __avatarId lets a test switch characters (relog / another avatar)
	GetId = function() return _G.__avatarId or 1 end,
	IsExist = function() return true end,
	GetAbilityInfo = function(id)
		_G.__abilityInfoCalls = (_G.__abilityInfoCalls or 0) + 1
		return { name = "Ability"..tostring(id), texture = "ab"..tostring(id)..".png" }
	end,
}

--------------------------------------------------------------------------------
-- Загрузка аддона
--------------------------------------------------------------------------------

-- Порядок — как в AddonDesc. LibMovers загружается перед адаптером.
local MODULES = { "Utils","Globals","Core","Locales","Locales/eng","Locales/rus","Profiles","Media",
	"Animations","AnimationStyles","Subscriptions","Parser","Main","Triggers","Cooldowns","Loot","LibDnD",
	"Config","Mover","Init" }
B.MODULES = MODULES

-- Загрузить аддон в том же порядке, что AddonDesc.
--
-- opts.withOptions = true грузит настоящий Options.lua (между Config и Mover, как
-- в AddonDesc). Стек Ace вызывающий поднимает сам ДО этого вызова — см.
-- B.loadAceStack. Без опции Options заглушается тремя no-op: пайплайн-набор
-- проверяет боевой путь, а не редактор, и тащить туда Ace незачем.
function B.loadAddon(opts)
	opts = opts or {}
	for _, m in ipairs(MODULES) do
		if m == "Mover" then
			if not LibStub then assert(loadfile(SRC .. "Libs/Ace/LibStub/LibStub.lua"))() end
			assert(loadfile(SRC .. "Libs/LibMovers/LibMovers-Allods.lua"))()
			assert(loadfile(SRC .. "Libs/LibMovers/AceView.lua"))()
			if opts.withOptions then
				local chunk, err = loadfile(SRC .. "Options.lua")
				if not chunk then error("load Options: "..tostring(err)) end
				local ok, e = pcall(chunk); if not ok then error("run Options: "..tostring(e)) end
			else
				MikSBT.Options = MikSBT.Options or opts.optionsStub
					or { Init=function() end, Open=function() end, Close=function() end }
			end
		end
		local chunk, err = loadfile(SRC .. m .. ".lua"); if not chunk then error("load "..m..": "..tostring(err)) end
		local ok, e = pcall(chunk); if not ok then error("run "..m..": "..tostring(e)) end
	end
	assert(frameHandler and events["EVENT_UNIT_DAMAGE_RECEIVED"] and MikSBT.avatarId == 1)
	return MikSBT
end

-- Поднять стек Ace так, как его видит редактор.
--
-- Чистые библиотеки грузятся НАСТОЯЩИМИ: они не трогают виджеты (только common
-- и userMods, уже замоканные), а AceConfigRegistry валидирует таблицу опций при
-- каждом получении — то есть структурные ошибки узлов ловит тот же код, что в
-- игре, бесплатно. Заглушаем только виджетный слой: AceGUI-Allods и
-- AceConfigDialog-Allods рисуют, а рисовать здесь нечем.
local ACE_PURE = {
	"LibStub/LibStub",
	"AceCore-3.0/AceCore-3.0",
	"CallbackHandler-1.0/CallbackHandler-1.0",
	"AceConsole-3.0/AceConsole-3.0",
	"AceConfigRegistry-3.0/AceConfigRegistry-3.0",
	"AceConfigCmd-3.0/AceConfigCmd-3.0",
	"AceConfig-3.0/AceConfig-3.0",
}

function B.loadAceStack()
	for _, m in ipairs(ACE_PURE) do
		local path = SRC .. "Libs/Ace/" .. m .. ".lua"
		local chunk, err = loadfile(path); if not chunk then error("load "..m..": "..tostring(err)) end
		local ok, e = pcall(chunk); if not ok then error("run "..m..": "..tostring(e)) end
	end

	local gui = LibStub:NewLibrary("AceGUI-Allods", 1)
	gui.AllodsBackend = {
		SetHost = function(self, host) self._host = host end,
		RegisterReactions = function(self) self._reactions = true end,
	}

	local dialog = LibStub:NewLibrary("AceConfigDialog-Allods", 1)
	B.dialog = dialog
	dialog.SetDefaultSize = function(self, app, w, h) self._size = { app = app, w = w, h = h } end
	dialog.Open = function(self, app) self._open = app; B.dialogOpens = (B.dialogOpens or 0) + 1 end
	dialog.Close = function(self, app) self._open = nil; B.dialogCloses = (B.dialogCloses or 0) + 1 end
	dialog.IsOpen = function(self) return self._open ~= nil end
	return LibStub
end

--------------------------------------------------------------------------------
-- Наблюдаемое состояние и приводы движка
--------------------------------------------------------------------------------

B.texts = textsSet
B.reactions = reactions
B.events = events
B.clonesByName = clonesByName

-- Сгенерировал бы клиент это событие вообще: персональное — только если хоть
-- одна пара (событие : объект) из его полей включена.
local function generated(ev, p)
	local fields = PERSONAL[ev]
	if not (B.gatePersonal and fields) then return true end
	local counts = personalCount[ev]
	if not (counts and p) then return false end
	for _, f in ipairs(fields) do
		local id = p[f]
		if id ~= nil and (counts[id] or 0) > 0 then return true end
	end
	return false
end

local function matches(filter, p)
	if not filter then return true end
	if not p then return false end
	for k, v in pairs(filter) do if p[k] ~= v then return false end end
	return true
end

local deliveredCombat = {}
for event, fields in pairs(PERSONAL) do
	if fields == combatFields then deliveredCombat[event] = {} end
end

-- Событие уходит всем подписчикам, чей фильтр совпал, как в движке. Список
-- копируем: обработчик вправе подписаться по ходу доставки, и таблица не должна
-- меняться под циклом.
function B.fire(ev, p)
	local list = events[ev]
	if not list or not generated(ev, p) then return end
	local seq = p and p.sequenceId
	local base = ev:match("^(.*)_UPDATE$")
	local update = base and deliveredCombat[base]
	if update then
		if not seq or update[seq] ~= p.targetId then return end
		if p.isFinalEvent then update[seq] = nil end
	end
	local snapshot = {}
	for i = 1, #list do snapshot[i] = list[i] end
	for i = 1, #snapshot do
		if matches(snapshot[i].filter, p) then
			if seq and deliveredCombat[ev] then deliveredCombat[ev][seq] = p.targetId end
			snapshot[i].fn(p)
		end
	end
end

-- Счётчик пары (событие : объект) и регистрации события — для тестов подписки.
function B.personal(ev, id)
	return personalCount[ev] and personalCount[ev][id] or 0
end
function B.registrations(ev)
	return events[ev] or {}
end
function B.frame(dt, t)
	frameTimeMs = t or frameTimeMs + dt
	if frameHandler then frameHandler(dt, frameTimeMs) end
end
function B.frames(n, t0) for i = 1, n do B.frame(16, (t0 or 100000) + i * 16) end end
function B.clones() return clones end
function B.joined() return table.concat(textsSet, "\n") end

-- Прогнать очередь common.DelayedCall (в игре её двигает движок). Возвращает
-- число исполненных вызовов, чтобы тест мог утверждать «отложено ровно одно
-- сохранение», а не «что-то когда-то сохранилось».
function B.runDelayed()
	local n = 0
	local pending = delayed
	delayed = {}
	for _, d in pairs(pending) do d.fn(unpack(d.args, 1, d.n)); n = n + 1 end
	return n
end
function B.pendingDelayed()
	local n = 0
	for _ in pairs(delayed) do n = n + 1 end
	return n
end

-- Все scroll area включены: наборы проверяют пайплайн продюсеров (событие->текст),
-- а не то, какие зоны включены в поставляемом профиле. Центральные зоны
-- (Notification/Static) выключены по запросу — тест не должен от этого зависеть.
function B.enableAllAreas()
	for areaKey in pairs(MikSBT.Profiles.masterProfile.scrollAreas) do
		MikSBT.Profiles.SetOption("scrollAreas." .. areaKey, "disabled", false)
	end
	MikSBT.Animations.UpdateScrollAreas()
end

return B
