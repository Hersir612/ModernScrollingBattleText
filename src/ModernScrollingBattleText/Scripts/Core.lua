-- SPDX-License-Identifier: GPL-3.0-or-later
--------------------------------------------------------------------------------
-- Core.lua — namespace MikSBT + базовые утилиты + таблица локализации (L).
-- Порт MikSBT.lua. Грузится первым из логики (после Globals).
--------------------------------------------------------------------------------

MikSBT = {}
local mod = MikSBT

mod.VERSION_STRING = ADDON_VERSION
mod.COMMAND = "msbt" -- слэш без слэша; разбор в Init (/msbt ...)

-- Локализация (L / mod.translations) вынесена в Scripts/Locales.lua +
-- Scripts/Locales/<lang>.lua (грузятся сразу после Core, до Profiles).

--------------------------------------------------------------------------------
-- Табличные утилиты (порт)
--------------------------------------------------------------------------------

-- Глубокая копия таблицы и всех подтаблиц.
local function CopyTable(srcTable)
	local newTable = {}
	for key, value in pairs(srcTable) do
		if type(value) == "table" then value = CopyTable(value) end
		newTable[key] = value
	end
	return newTable
end

-- Очистить таблицу (подтаблицы НЕ очищаются).
local function EraseTable(t)
	for key in next, t do t[key] = nil end
end

-- Разбить строку по разделителю в splitTable.
local function SplitString(text, delimeter, splitTable)
	local start = 1
	local splitStart, splitEnd = string.find(text, delimeter, start)
	while splitStart do
		splitTable[#splitTable + 1] = string.sub(text, start, splitStart - 1)
		start = splitEnd + 1
		splitStart, splitEnd = string.find(text, delimeter, start)
	end
	splitTable[#splitTable + 1] = string.sub(text, start)
end

-- Печать пользователю (в чат "Дополнения").
local function Print(msg)
	chatSay(tostring(msg))
end

--------------------------------------------------------------------------------
-- Числовые утилиты (порт)
--------------------------------------------------------------------------------

-- SI-сокращение числа (1.2k / 3.4M / ...).
local function ShortenNumber(number, precision)
	local formatter = ("%%.%df"):format(precision or 0)
	if type(number) ~= "number" then number = tonumber(number) end
	if not number then
		return 0
	elseif number >= 1e12 then
		return formatter:format(number / 1e12) .. "T"
	elseif number >= 1e9 then
		return formatter:format(number / 1e9) .. "G"
	elseif number >= 1e6 then
		return formatter:format(number / 1e6) .. "M"
	elseif number >= 1e3 then
		return formatter:format(number / 1e3) .. "k"
	end
	return number
end

-- Группировка числа по три разряда (1234567 -> 1 234 567).
local function FormatLargeNumber(number)
	if type(number) ~= "number" then number = tonumber(number) end
	if not number then return 0 end
	local formatted = tostring(number)
	while true do
		local k
		formatted, k = string.gsub(formatted, "^(-?%d+)(%d%d%d)", "%1 %2")
		if k == 0 then break end
	end
	return formatted
end

-- Имя скилла. В Allods нет числовой spell-DB как в WoW; работаем со строками —
-- если передали строку, возвращаем её, иначе "Unknown".
local function GetSkillName(spell)
	if type(spell) == "string" then return spell end
	return "Unknown"
end

--------------------------------------------------------------------------------
-- Интерфейс модуля
--------------------------------------------------------------------------------

mod.CopyTable         = CopyTable
mod.EraseTable        = EraseTable
mod.SplitString       = SplitString
mod.Print             = Print
mod.ShortenNumber     = ShortenNumber
mod.FormatLargeNumber = FormatLargeNumber
mod.GetSkillName      = GetSkillName
