-- SPDX-License-Identifier: GPL-3.0-or-later
--------------------------------------------------------------------------------
-- Media.lua — реестр шрифтов и звуков. Порт MSBTMedia.lua.
-- Allods-адаптация: "шрифт" = имя семейства для format-строки (fontname='X'),
-- а не путь к .ttf. Звук = Sound2DId из RelatedSounds-группы XDB.
-- LibSharedMedia-3.0 не подключаем: её список шрифтов Allods устарел (три из
-- шести семейств клиент не знает), реестр ниже — то, что клиент рисует.
--------------------------------------------------------------------------------

local module = {}
MikSBT.Media = module

-- Доступные шрифты: имя -> значение атрибута fontname формата. "" = атрибут не
-- пишется, виджет берёт свой шрифт. Стоковый AllDefinedStyles.(WidgetCss).xdb
-- объявляет ровно три семейства (ModernUI ConfigForm); AllodsArial/Times/Bold,
-- которые перечисляет LibSharedMedia, молча откатываются к шрифту по умолчанию.
local fonts = {
	["Default"]       = "",
	["AllodsFantasy"] = "AllodsFantasy",
	["AllodsSystem"]  = "AllodsSystem",
	["AllodsConsole"] = "AllodsConsole",
}

-- Доступные звуки: логическое имя -> sysName в звуковой группе (для CreateSound).
local sounds = {}

-- Звуковая группа аддона (RelatedSoundsLua). Она объявляется в AddonDesc
-- (<soundsGroups>) и достаётся common.GetAddonRelatedSoundGroup — ребёнком
-- MainForm она не бывает, так что прежний поиск по дереву виджетов не находил
-- её в принципе. Берём лениво и один раз: при выключенном звуке звуковые API
-- не трогаем вовсе (CreateSound там пишет в лог «Can't create Sound2D»).
local SOUND_GROUP = "MSBTSounds"
local soundGroup
local soundGroupTried
-- sysName -> Sound2DLua | false. Экземпляр один на звук (Per.8): создавать
-- новый на каждое событие боя — это ресурс на каждую строку.
local soundCache = {}

--------------------------------------------------------------------------------
-- Шрифты
--------------------------------------------------------------------------------

local function RegisterFont(fontName, fontValue)
	if type(fontName) ~= "string" or fontName == "" then return end
	fonts[fontName] = fontValue or ""
end

local function IterateFonts()
	return pairs(fonts)
end

-- Значение шрифта для format-строки ('' если неизвестен).
local function GetFontValue(fontName)
	return fonts[fontName] or ""
end

--------------------------------------------------------------------------------
-- Звуки
--------------------------------------------------------------------------------

local function RegisterSound(soundName, sysName)
	if type(soundName) ~= "string" or soundName == "" then return end
	sounds[soundName] = sysName or soundName
end

local function IterateSounds()
	return pairs(sounds)
end

local function ensureGroup()
	if soundGroup == nil and not soundGroupTried then
		soundGroupTried = true
		-- IsSoundEnabled постоянен в рамках запуска игры
		if common.IsSoundEnabled() then
			-- optional=true: nil без ошибки, пока группа не подключена
			soundGroup = common.GetAddonRelatedSoundGroup(SOUND_GROUP, true)
		end
	end
	return soundGroup
end

local function getSound(sysName)
	local snd = soundCache[sysName]
	if snd == nil then
		snd = false
		local group = ensureGroup()
		if group and group:HasSound(sysName) then
			local soundId = group:GetSound(sysName)
			if soundId then snd = common.CreateSound(soundId) or false end
		end
		soundCache[sysName] = snd
	end
	return snd
end

-- Проиграть звук по логическому имени (или прямо по sysName). Звук, который
-- ещё играет, не перезапускаем: в бою одно и то же событие идёт очередью, и
-- обрывать звук на каждом повторе хуже, чем дать ему доиграть. Возвращает,
-- нашёлся ли звук.
local function PlaySound(soundName)
	if not soundName then return false end
	local snd = getSound(sounds[soundName] or soundName)
	if not snd then return false end
	if not snd:IsPlaying() then snd:Play() end
	return true
end

--------------------------------------------------------------------------------
-- Интерфейс
--------------------------------------------------------------------------------

module.fonts          = fonts
module.sounds         = sounds
module.RegisterFont   = RegisterFont
module.IterateFonts   = IterateFonts
module.GetFontValue   = GetFontValue
module.RegisterSound  = RegisterSound
module.IterateSounds  = IterateSounds
module.PlaySound      = PlaySound

-- Удобный фасад как в upstream (MikSBT.IterateSounds).
MikSBT.IterateSounds = IterateSounds
MikSBT.IterateFonts  = IterateFonts
