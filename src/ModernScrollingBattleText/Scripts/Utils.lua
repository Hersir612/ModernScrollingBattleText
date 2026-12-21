-- SPDX-License-Identifier: GPL-3.0-or-later
--------------------------------------------------------------------------------
-- Utils.lua — низкоуровневые хелперы (без зависимостей от других модулей).
-- Граница движка Allods работает с WString; ToWS/FromWS пересекают её.
--------------------------------------------------------------------------------

-- Lua string -> WString
function ToWS(s)
	if type(s) == "userdata" then return s end -- уже WString
	return userMods.ToWString(tostring(s or ""))
end

-- WString -> Lua string (или "")
function FromWS(ws)
	if type(ws) == "string" then return ws end
	local s = userMods.FromWString(ws)
	return s or ""
end

-- NB: здесь был safeCall — pcall-обёртка вокруг движковых вызовов. Удалена:
-- в игре pcall НЕ перехватывает ошибки движка (C-side), так что защита была
-- мнимой. Вместо неё — явные гейты по месту: avatar.IsExist()/object.IsExist(id)
-- перед вызовами, которые бросают на несуществующем объекте, и
-- GetChildUnchecked вместо GetChildChecked там, где нужен nil, а не бросок.

-- Лог в консоль (категория ModernScrollingBattleText; включается в DebugGame).
-- ВНИМАНИЕ: нельзя звать из обработчика кадра каждый тик (C-спам) — только
-- разово/по событию. В Spike логируем под one-shot флагами.
function log(...)
	local parts = {}
	for i = 1, select("#", ...) do
		parts[i] = tostring((select(i, ...)))
	end
	common.LogInfo("ModernScrollingBattleText", table.concat(parts, " "))
end

-- Сообщение в чат "Дополнения" с префиксом [MSBT] (видно пользователю).
function chatSay(text, kind)
	userMods.SendSelfChatMessage(ToWS("[MSBT] " .. tostring(text)), kind or "notice")
end
