-- SPDX-License-Identifier: GPL-3.0-or-later
--------------------------------------------------------------------------------
-- Init.lua — точка входа. Грузится ПОСЛЕДНИМ.
-- Инициализирует профили, биндит виджеты движка анимаций, включает контроллер,
-- регистрирует ЕДИНСТВЕННЫЙ кадровый обработчик (ограничение Allods) и слэш.
--------------------------------------------------------------------------------

--------------------------------------------------------------------------------
-- Кадровый цикл: флуш merge и окна throttle (Main.Update) плюс тик классического
-- движка (анимации по умолчанию ушли в нативные движковые эффекты). Merge нужен
-- с гранулярностью 300 мс, а EVENT_SECOND_TIMER (1 с) слишком груб. Оба вызова
-- почти бесплатны: ранний выход при пустом буфере и при выключенном движке.
--------------------------------------------------------------------------------

function OnFrame(elapsedMs, timeMs)
	-- NB: раннего выхода по IsModDisabled здесь БОЛЬШЕ НЕТ. Мастер-тумблер
	-- глушит показ в Animations.DisplayEvent (единственный сток отрисовки), а
	-- тик обязан продолжать крутиться: иначе (а) накопленный merge-буфер не
	-- сливается и выплёскивается пачкой при включении, (б) уже летящие
	-- легаси-строки замирают на экране навсегда. Оба цикла почти бесплатны —
	-- Update выходит сразу при пустом буфере, Tick — при не-легаси движке.
	MikSBT.Main.Update(elapsedMs, timeMs)
	-- легаси-движок анимации (опция legacyEngine): покадровый скролл. Модерн-движок
	-- на нативных эффектах тика не требует — Tick сам делает ранний выход.
	MikSBT.Animations.Tick(elapsedMs)
end

--------------------------------------------------------------------------------
-- Слэш-команды: /msbt ...
--------------------------------------------------------------------------------

function OnUnknownSlashCommand(params)
	if not params or not params.text then return end
	local text = userMods.FromWString(params.text)
	if type(text) ~= "string" then return end
	local cmd, arg = text:match("^/?(%S+)%s*(%S*)")
	if cmd ~= "msbt" then return end

	if arg == "test" then
		MikSBT.Config.Demo()
	elseif arg == "ver" then
		chatSay(MikSBT.translations.MSG_VERSION .. tostring(ADDON_VERSION))
	elseif arg == "disable" then
		MikSBT.Profiles.SetOptionUserDisabled(true); chatSay(MikSBT.translations.MSG_DISABLED)
	elseif arg == "enable" then
		MikSBT.Profiles.SetOptionUserDisabled(false); chatSay(MikSBT.translations.MSG_ENABLED)
	elseif arg == "classic" then
		MikSBT.Config.Toggle()  -- старая плоская форма (fallback)
	elseif arg == "move" then
		MikSBT.Mover.Toggle()   -- режим расстановки зон (drag)
	elseif arg == "close" then
		MikSBT.Options.Close()
	else
		MikSBT.Options.Open()   -- /msbt или /msbt config — полный редактор (AceConfig GUI)
	end
end

--------------------------------------------------------------------------------
-- Биндинг виджетов
--------------------------------------------------------------------------------

local function bindWidgets()
	if mainForm == nil then return false end
	local anchor = mainForm:GetChildChecked("ScrollAnchor", false)
	local proto = anchor and anchor:GetChildChecked("ScrollTextProto", false)
	if not (anchor and proto) then return false end
	MikSBT.Animations.BindWidgets(anchor, proto)
	return true
end

--------------------------------------------------------------------------------
-- Bootstrap
--------------------------------------------------------------------------------

-- Подписки по ролям (Subscriptions) переезжают на новый id аватара. Раньше здесь
-- на каждое EVENT_AVATAR_CREATED включались пары баффов без парного Disable.
function OnAvatarCreated()
	-- IsExist нефатален; GetId до готовности аватара бросает (и движок логирует)
	MikSBT.avatarId = avatar.IsExist() and avatar.GetId() or nil
	MikSBT.Subscriptions.Sync()
	log("[init] avatar id =", tostring(MikSBT.avatarId))
end

function Init()
	-- настройки/профили
	MikSBT.Profiles.InitSavedVariables()

	-- Выгрузить стоковую визуализацию урона (как ShowDDmod), иначе двойные цифры.
	common.StateUnloadManagedAddon("ContextDamageVisualization")

	-- виджеты движка анимаций
	if not bindWidgets() then
		common.LogInfo("ModernScrollingBattleText", "[init] scroll widgets nil, abort")
		return
	end
	MikSBT.Animations.UpdateScrollAreas()

	-- контроллер (подписка на parser + боевые события)
	MikSBT.Main.Enable()

	-- продюсеры Фазы 2
	MikSBT.Triggers.Enable()
	MikSBT.Cooldowns.Enable()
	MikSBT.Loot.Enable()

	-- конфиг-форма (Фаза 3): биндинг + реакции кнопок (без ESC-регистрации)
	MikSBT.Config.Bind()

	-- полный редактор (Фаза 4): AceConfig/AceGUI-Allods — host-backend + регистрация
	MikSBT.Options.Init()

	-- режим расстановки зон (/msbt move): кэшируем якорь под ручки-оверлеи
	MikSBT.Mover.Bind()

	-- аватар / слэш
	common.RegisterEventHandler(OnAvatarCreated,       "EVENT_AVATAR_CREATED")
	common.RegisterEventHandler(OnUnknownSlashCommand, "EVENT_UNKNOWN_SLASH_COMMAND")

	-- утилизация показов: завершение fade-эффекта + страховочный sweep раз в секунду
	common.RegisterEventHandler(MikSBT.Animations.OnEffectFinished, "EVENT_EFFECT_FINISHED")
	common.RegisterEventHandler(MikSBT.Animations.SecondSweep,      "EVENT_SECOND_TIMER")
	-- Зоны пересчитывают центр экрана до обновления ручек режима.
	common.RegisterEventHandler(MikSBT.Mover.OnPosConverterChanged, "EVENT_POS_CONVERTER_CHANGED")

	-- кадровый обработчик (merge/throttle и тик классического движка)
	common.RegisterFrameHandler(OnFrame, false)

	-- если аватар уже есть (reload аддона) — берём id и подписываемся сразу
	if avatar.IsExist() then
		MikSBT.avatarId = avatar.GetId()
		MikSBT.Subscriptions.Sync()
	end

	common.LogInfo("ModernScrollingBattleText", "[init] ready")
	chatSay(MikSBT.translations.MSG_LOADED)
end

Init()
