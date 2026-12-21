-- SPDX-License-Identifier: GPL-3.0-or-later
--------------------------------------------------------------------------------
-- Locales.lua — инфраструктура локализации (по образцу ModernUI/Scripts/Locales).
--
-- Данные по языкам лежат в Scripts/Locales/<lang>.lua, каждый заполняет
-- Locales.<lang> = { KEY = "..." }. Этот файл грузится ПОСЛЕ Core и ДО Profiles
-- (Profiles на загрузке читает L.MSG_*), и разворачивает плюмбинг:
--   - Locales             — таблица per-language таблиц
--   - L / MikSBT.translations — прокси: L.KEY -> строка активного языка, с
--                           фолбэком на eng, затем на "?KEY?".
--
-- Активный язык резолвится ЛЕНИВО на первом обращении к L.KEY (языковые файлы
-- к тому моменту уже заполнили Locales.<lang>), затем кэшируется. Прокси не
-- зависит от AceLocale: язык берётся прямым вызовом common.GetLocalization, а
-- неизвестный язык (или отсутствие таблицы под него) уходит в фолбэк eng.
--------------------------------------------------------------------------------

Global("Locales", {})

local active, eng

local function resolve()
	eng = Locales.eng or {}
	local lang = common.GetLocalization()  -- "rus"/"eng"
	active = (lang and lang ~= "eng" and Locales[lang]) or eng
end

Global("L", setmetatable({}, {
	__index = function(_, k)
		if active == nil then resolve() end
		---@cast active -nil -- resolve() always sets it, at worst to eng
		local v = active[k]
		if v ~= nil then return v end
		v = eng[k]
		if v ~= nil then return v end
		return "?" .. tostring(k) .. "?"
	end,
}))

-- Существующий код читает строки через MikSBT.translations (напр.
-- `local L = MikSBT.translations` в Profiles/Options) — указываем на прокси.
MikSBT.translations = L
