-- SPDX-License-Identifier: GPL-3.0-or-later
-- Media set: what the addon asks of the engine's sound and font surfaces.
--
-- Its own process on purpose: the sound group is looked up once per game run
-- (IsSoundEnabled does not change while the client runs), so "sound off" has
-- to be the first thing this process ever sees.

local HERE = ((arg and arg[0]) or "tests/media.lua"):gsub("[^/]*$", "")
local B = dofile(HERE .. "bootstrap.lua")

--------------------------------------------------------------------------------
-- Sound off in the client
--------------------------------------------------------------------------------

-- With the game's sound off the sound API is not touched at all: CreateSound
-- would only log "Can't create Sound2D" for every combat line.
_G.__soundOn = false
_G.__soundGroup = {
	HasSound = function(_, n) return n == "Ding" end,
	GetSound = function() return 4242 end,
}
B.loadAddon()
_G.__soundGroupCalls, _G.__soundsCreated = 0, 0
assert(MikSBT.Media.PlaySound("Ding") == false, "a sound reported as played with the game's sound off")
assert(MikSBT.Media.PlaySound("Ding") == false, "a sound reported as played with the game's sound off")
assert(_G.__soundGroupCalls == 0, "the sound group was requested with the game's sound off")
assert(_G.__soundsCreated == 0, "a sound was created with the game's sound off")
print("sound: nothing is asked of the engine while the game's sound is off OK")

--------------------------------------------------------------------------------
-- Fonts
--------------------------------------------------------------------------------

B.enableAllAreas()
local P = MikSBT.Profiles
local function lastFormat() return tostring(_G.__lastFormat) end
local function show(eventKey)
	MikSBT.Animations.FlushActive()
	MikSBT.Animations.DisplayEvent(P.currentProfile.events[eventKey], "FONT")
	return lastFormat()
end

-- Default font and no outline: the format is exactly what v0.3.0 produced.
assert(show("INCOMING_DAMAGE") ==
	"<body alignx='left' shadow='1' fontsize='18' color='0xffff0000'><r name='text'/></body>",
	"the default format changed: " .. lastFormat())

-- The chosen family reaches the format, separately for normal lines and crits.
P.SetOption(nil, "normalFontName", "AllodsSystem")
P.SetOption(nil, "critFontName", "AllodsConsole")
assert(show("INCOMING_DAMAGE"):find("fontname='AllodsSystem'", 1, true), "the normal font did not reach the format")
assert(show("INCOMING_DAMAGE_CRIT"):find("fontname='AllodsConsole'", 1, true), "the crit font did not reach the format")

-- Outline: MikSBT's index (1 none, 2 thin, 3 thick) to Allods' outline 0..2.
P.SetOption(nil, "normalOutlineIndex", 3)
assert(show("INCOMING_DAMAGE"):find("outline='2'", 1, true), "a thick outline did not reach the format")
P.SetOption(nil, "normalOutlineIndex", 2)
assert(show("INCOMING_DAMAGE"):find("outline='1'", 1, true), "a thin outline did not reach the format")

-- A family the client does not know is left out instead of written through.
P.SetOption(nil, "normalFontName", "AllodsArial")
assert(not show("INCOMING_DAMAGE"):find("fontname", 1, true), "an unknown font family was written into the format")

-- The classic engine builds its format from the same settings.
P.SetOption(nil, "normalFontName", "AllodsFantasy")
P.SetOption(nil, "legacyEngine", true)
local legacy = show("INCOMING_DAMAGE")
assert(legacy:find("fontname='AllodsFantasy'", 1, true) and legacy:find("outline='1'", 1, true),
	"the classic engine ignores the font settings: " .. legacy)
P.SetOption(nil, "legacyEngine", false)
print("fonts: family and outline reach the format of both engines, the default is unchanged OK")

print("\nMEDIA SET OK — sound and font requests match what the engine offers.")
