-- SPDX-License-Identifier: GPL-3.0-or-later
-- UI set: the entry points a player actually touches outside the Ace editor —
-- slash commands, the classic flat form (both mouse buttons), the area mover,
-- and the locale tables.
--
-- None of this was executed before: the slash dispatcher had zero calls, the
-- right-mouse reaction of the classic form had zero calls, Mover.Reset had zero
-- calls, and the rus locale was never loaded as the active one.

local HERE = ((arg and arg[0]) or "tests/ui.lua"):gsub("[^/]*$", "")
local B = dofile(HERE .. "bootstrap.lua")

-- Редактор в этом наборе заглушен: проверяем, что слэши ДОХОДЯТ до него, а не
-- как он рисует — это дело tests/options.lua.
local editor = { opens = 0, closes = 0, inits = 0 }
B.loadAddon({ optionsStub = {
	Init  = function() editor.inits = editor.inits + 1 end,
	Open  = function() editor.opens = editor.opens + 1 end,
	Close = function() editor.closes = editor.closes + 1 end,
} })
B.enableAllAreas()

local Profiles = MikSBT.Profiles

--------------------------------------------------------------------------------
-- Слэш-команды
--------------------------------------------------------------------------------

local function slash(text) B.fire("EVENT_UNKNOWN_SLASH_COMMAND", { text = text }) end

-- чужая команда не должна ничего трогать
local opensBefore = editor.opens
slash("/somethingelse")
assert(editor.opens == opensBefore, "an unrelated slash command opened our editor")

slash("/msbt")
assert(editor.opens == opensBefore + 1, "/msbt did not open the editor")
slash("/msbt config")
assert(editor.opens == opensBefore + 2, "/msbt config did not open the editor")
-- неизвестный аргумент тоже ведёт в редактор (задокументированное поведение)
slash("/msbt wat")
assert(editor.opens == opensBefore + 3, "/msbt <unknown> did not fall through to the editor")

slash("/msbt close")
assert(editor.closes >= 1, "/msbt close did not reach the editor")

slash("/msbt disable")
assert(Profiles.IsModDisabled(), "/msbt disable did not disable the addon")
slash("/msbt enable")
assert(not Profiles.IsModDisabled(), "/msbt enable did not enable the addon")

local textsBefore = #B.texts
slash("/msbt test")
assert(#B.texts > textsBefore, "/msbt test produced no demo lines")

slash("/msbt classic")
assert(B.reactions["msbt_cfg_row"], "/msbt classic did not build the flat form")
slash("/msbt classic")   -- второй раз — свернуть

slash("/msbt move")
assert(MikSBT.Mover.IsActive(), "/msbt move did not enter arrangement mode")
slash("/msbt move")
assert(not MikSBT.Mover.IsActive(), "/msbt move did not toggle back out")

slash("/msbt ver")
print("slash commands: all eight branches dispatch OK")

--------------------------------------------------------------------------------
-- Классическая форма: ЛКМ и ПКМ
--------------------------------------------------------------------------------

MikSBT.Config.Toggle()
local row = B.reactions["msbt_cfg_row"]
local rowRmb = B.reactions["msbt_cfg_row_rmb"]
assert(row and rowRmb, "classic form reactions are not registered")

-- Строка 6 — Animation speed (шаговая). ЛКМ прибавляет шаг, ПКМ убавляет.
local function speed() return Profiles.currentProfile.animationSpeed end
local base = speed()
row({ sender = "MSBTCfgRow6" })
local up = speed()
assert(up > base, "LMB did not step the value up (" .. tostring(base) .. " -> " .. tostring(up) .. ")")
rowRmb({ sender = "MSBTCfgRow6" })
assert(speed() == base, "RMB did not step the value back down")

-- Кламп: ПКМ на нижней границе не должен уводить значение ниже минимума.
Profiles.SetOption(nil, "animationSpeed", 50)
for _ = 1, 5 do rowRmb({ sender = "MSBTCfgRow6" }) end
assert(speed() >= 50, "RMB stepped below the minimum: " .. tostring(speed()))
Profiles.SetOption(nil, "animationSpeed", base)

-- Тумблер зоны в классической форме: строка 2 — первая scroll area.
local function areaOff(name) return Profiles.currentProfile.scrollAreas[name].disabled end
local was = areaOff("Incoming")
row({ sender = "MSBTCfgRow2" })
assert(areaOff("Incoming") ~= was, "LMB did not flip the area toggle")
row({ sender = "MSBTCfgRow2" })
assert((areaOff("Incoming") and true or false) == (was and true or false),
	"the area toggle is one-way: it did not come back")
print("classic form: LMB steps up, RMB steps down and clamps, toggles flip both ways OK")

--------------------------------------------------------------------------------
-- Мувер: сдвиг сохраняется, сброс возвращает мастер-значение
--------------------------------------------------------------------------------

local master = Profiles.masterProfile.scrollAreas.Incoming
MikSBT.Mover.Enter()
assert(MikSBT.Mover.IsActive(), "mover did not enter")
local handle = assert(B.clonesByName.LibMoverHandle1)
local area = Profiles.currentProfile.scrollAreas.Incoming
local beforeMove = area.offsetX
local id = assert(handle._dnd)
B.fire("EVENT_DND_PICK_ATTEMPT", { srcId = id, posX = 0, posY = 0 })
B.fire("EVENT_DND_DRAG_TO", { srcId = id, posX = 75, posY = 0 })
B.fire("EVENT_DND_DROP_ATTEMPT", { srcId = id })
MikSBT.Mover.Exit()
assert(Profiles.currentProfile.scrollAreas.Incoming.offsetX == beforeMove + 75,
	"the accepted drag did not land in the profile")

MikSBT.Mover.Reset()
assert(Profiles.currentProfile.scrollAreas.Incoming.offsetX == master.offsetX,
	"Reset did not restore the master offset")
print("mover: enter/exit, a stored offset and Reset back to master OK")

-- Разрешение сменили при открытом мувере: ручки переезжают за центром экрана.
-- Раньше они оставались по старому центру и зон уже не показывали.
local function handlePositions()
	local out = {}
	for name, w in pairs(B.clonesByName) do
		if name:find("^LibMoverHandle%d") and w._shown then out[name] = { x = w._pl.posX, y = w._pl.posY } end
	end
	return out
end
local offsetBefore = Profiles.currentProfile.scrollAreas.Incoming.offsetX
MikSBT.Mover.Enter()
local at1080 = handlePositions()
assert(next(at1080), "the probe is blind: no mover handle is shown")
local realPosConverter = common.GetPosConverterParams
common.GetPosConverterParams = function() return { fullVirtualSizeX = 2560, fullVirtualSizeY = 1440 } end
B.fire("EVENT_POS_CONVERTER_CHANGED", {})
for name, was in pairs(at1080) do
	local w = B.clonesByName[name]
	assert(w._pl.posX - was.x == 320 and w._pl.posY - was.y == 180,
		"handle " .. name .. " did not follow the new screen centre (moved "
		.. (w._pl.posX - was.x) .. ", " .. (w._pl.posY - was.y) .. ")")
end
MikSBT.Mover.Exit()
assert(Profiles.currentProfile.scrollAreas.Incoming.offsetX == offsetBefore,
	"leaving the mover after a resolution change rewrote an offset nobody dragged")
common.GetPosConverterParams = realPosConverter
B.fire("EVENT_POS_CONVERTER_CHANGED", {})
print("mover: an open arrangement mode follows a resolution change OK")

--------------------------------------------------------------------------------
-- Локали
--------------------------------------------------------------------------------

local eng, rus = Locales.eng, Locales.rus
assert(type(eng) == "table" and type(rus) == "table", "locale tables are missing")

local missing, extra = {}, {}
for k in pairs(eng) do if rus[k] == nil then missing[#missing + 1] = k end end
for k in pairs(rus) do if eng[k] == nil then extra[#extra + 1] = k end end
table.sort(missing)

-- rus обязан быть подмножеством eng: ключ, которого нет в eng, не имеет фолбэка.
assert(#extra == 0, "rus has keys eng does not: " .. table.concat(extra, ", "))
-- Единственный непереводимый ключ — имя шрифта по умолчанию.
assert(#missing <= 1 and (missing[1] == nil or missing[1] == "DEFAULT_FONT_NAME"),
	"rus is missing translations: " .. table.concat(missing, ", "))

-- Плейсхолдеры обязаны совпадать: строка формата без своего %s падает в игре.
for k, v in pairs(rus) do
	if type(v) == "string" and type(eng[k]) == "string" then
		for token in string.gmatch(eng[k], "%%[a-zA-Z]") do
			assert(string.find(v, token, 1, true),
				"rus." .. k .. " lost the " .. token .. " placeholder")
		end
	end
end

-- Русский как активный язык. Активный язык резолвится лениво и кэшируется в
-- замыкании, поэтому перечитываем модуль — но он начинается с Global("Locales",
-- {}), так что таблицы языков надо пронести через перезагрузку руками.
local realLoc = common.GetLocalization
common.GetLocalization = function() return "rus" end
local savedLocales = { eng = eng, rus = rus }
local chunk = loadfile(B.SRC .. "Locales.lua")
assert(chunk, "cannot reload Locales.lua")
chunk()
Locales.eng, Locales.rus = savedLocales.eng, savedLocales.rus
assert(L.MSG_INCOMING == rus.MSG_INCOMING,
	"the rus locale is not served when the client language is rus")
assert(not tostring(L.MSG_INCOMING):find("^%?"), "rus lookup fell through to ?KEY?")
-- отсутствующий ключ всё равно должен дать заметный маркер, а не пустоту
assert(tostring(L.NO_SUCH_KEY_AT_ALL):find("^%?"), "a missing key did not fall back to ?KEY?")
common.GetLocalization = realLoc
print("locales: rus is a subset of eng, placeholders match, rus resolves live OK")

--------------------------------------------------------------------------------
-- Порядок загрузки: бутстрап обязан грузить то же и в том же порядке, что клиент
--------------------------------------------------------------------------------

-- Модуль, добавленный в AddonDesc, но забытый в B.MODULES, в тестах просто не
-- существует — и всё, что от него зависит, тихо идёт по ветке «модуля нет».
-- Options бутстрап грузит отдельно (заглушкой или по withOptions), поэтому он
-- в сравнении не участвует.
local descPath = B.SRC .. "../AddonDesc.(UIAddon).xdb"
local fh = assert(io.open(descPath, "r"), "cannot read " .. descPath)
local desc = fh:read("*a")
fh:close()
local fromDesc = {}
for m in desc:gmatch('href="Scripts/([^"]+)%.lua"') do
	if not m:find("^Libs/") and m ~= "Options" then fromDesc[#fromDesc + 1] = m end
end
assert(table.concat(fromDesc, ",") == table.concat(B.MODULES, ","),
	"tests/bootstrap.lua MODULES drifted from AddonDesc:\n  desc: " .. table.concat(fromDesc, ",")
	.. "\n  mock: " .. table.concat(B.MODULES, ","))
print("load order: the bootstrap loads what AddonDesc loads, in its order OK")

print("\nUI SET OK — slashes, classic form, mover and locales are exercised.")
