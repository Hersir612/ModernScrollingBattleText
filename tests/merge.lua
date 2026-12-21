-- SPDX-License-Identifier: GPL-3.0-or-later
-- Merge set: how events of one ability within the merge window become one line.
--
-- The original MikSBT merges by event type and ability ACROSS targets and folds
-- crits into the batch. The port keyed its batches by target and by the _CRIT
-- key, so a group heal gave one line per member and a crit never joined the
-- hits around it — the user-visible "healing is never summed".

local HERE = ((arg and arg[0]) or "tests/merge.lua"):gsub("[^/]*$", "")
local B = dofile(HERE .. "bootstrap.lua")

B.loadAddon()
B.enableAllAreas()
local P = MikSBT.Profiles
local DMG, HEAL = "EVENT_UNIT_DAMAGE_RECEIVED", "EVENT_UNIT_HEAL_RECEIVED"

local t = 100000
local function settle() t = t + 1000; B.frames(40, t) end
local function newLines(from)
	local out = {}
	for i = from + 1, #B.texts do out[#out + 1] = B.texts[i] end
	return out
end
local function fontSize() return tonumber(tostring(_G.__lastFormat):match("fontsize='(%d+)'")) end

-- Warm the ability-name cache: the first sighting of an id resolves its name
-- through a hidden scratch widget, which also writes into B.texts. After this
-- every new entry in B.texts is a displayed line.
B.fire(HEAL, { targetId = 3, sourceId = 1, heal = 1, abilityId = 70 })
for _, id in ipairs({ 5, 6, 42, 101, 102, 103, 104, 105, 106, 900, 901 }) do
	B.fire(DMG, { sourceId = 1, targetId = 2, amount = 1, spellId = id })
end
settle()

-- Labels and textures are independent, even when merging and substituting names.
local event = "events.OUTGOING_SPELL_HEAL"
P.SetOption(event, "message", "(%e) [%s] <%sl> +%a")
for _, names in ipairs({true, false}) do
	for _, icons in ipairs({true, false}) do
		P.SetOption(nil, "skillNamesDisabled", not names or nil)
		P.SetOption(nil, "skillIconsDisabled", not icons or nil)
		local before, tex = #B.texts, _G.__texCalls or 0
		B.fire(HEAL, { targetId = 3, sourceId = 1, heal = 17, abilityId = 70 })
		settle()
		local line = newLines(before)[1]
		assert(line == (names and "(Ability70) [Ability70] <Ability70> +17" or "+17"), tostring(line))
		assert(((_G.__texCalls or 0) > tex) == icons, "incorrect icon state")
	end
end
P.SetOption(nil, "skillNamesDisabled", nil)
P.SetOption(nil, "skillIconsDisabled", nil)
P.SetOption(event, "message", P.masterProfile.events.OUTGOING_SPELL_HEAL.message)
P.SetOption("scrollAreas.Outgoing", "skillNamesDisabled", true)
local start = #B.texts
for _, id in ipairs({5, 6}) do
	B.fire(DMG, { sourceId = 1, targetId = 2, amount = 11, spellId = id })
end
settle()
local lines = newLines(start)
assert(#lines == 2 and not table.concat(lines):find("Spell"), "hidden names changed merge keys or leaked")
P.SetOption("scrollAreas.Outgoing", "skillNamesDisabled", nil)

-- One heal on two party members: one line, not two.
local n0 = #B.texts
B.fire(HEAL, { targetId = 3, sourceId = 1, heal = 100, abilityId = 70 })
B.fire(HEAL, { targetId = 4, sourceId = 1, heal = 200, abilityId = 70 })
settle()
local got = newLines(n0)
assert(#got == 1, "a heal on two targets gave " .. #got .. " lines: " .. table.concat(got, " | "))
assert(got[1] == "Ability70 +300 [2 hits]", "a heal on two targets did not sum: " .. got[1])

-- %n of a batch over several targets names them all, not the first one.
P.SetOption("events.OUTGOING_SPELL_HEAL", "message", "%e +%a on %n")
n0 = #B.texts
B.fire(HEAL, { targetId = 3, sourceId = 1, heal = 10, abilityId = 70 })
B.fire(HEAL, { targetId = 4, sourceId = 1, heal = 20, abilityId = 70 })
settle()
got = newLines(n0)
assert(got[1] == "Ability70 +30 on Multiple [2 hits]", "a batch over two targets named one of them: " .. tostring(got[1]))
P.SetOption("events.OUTGOING_SPELL_HEAL", "message", P.masterProfile.events.OUTGOING_SPELL_HEAL.message)

-- A crit joins the hits of its ability; the batch is shown as normal and the
-- trailer counts the crits.
n0 = #B.texts
B.fire(DMG, { sourceId = 1, targetId = 2, amount = 100, spellId = 5 })
B.fire(DMG, { sourceId = 1, targetId = 2, amount = 300, spellId = 5, isCritical = true })
settle()
got = newLines(n0)
assert(#got == 1, "a crit did not join the hits of its ability: " .. table.concat(got, " | "))
assert(got[1]:find("^Spell5  400"), "a mixed batch did not sum: " .. got[1])
assert(got[1]:find("[2 hits, 1 crits]", 1, true), "the trailer did not count the crit: " .. got[1])
assert(not got[1]:find("!", 1, true), "a mixed batch used the crit message: " .. got[1])
local normalSize = fontSize()

-- Only crits: the crit key, its message and its size.
n0 = #B.texts
B.fire(DMG, { sourceId = 1, targetId = 2, amount = 150, spellId = 5, isCritical = true })
B.fire(DMG, { sourceId = 1, targetId = 2, amount = 250, spellId = 5, isCritical = true })
settle()
got = newLines(n0)
assert(#got == 1 and got[1]:find("400", 1, true) and got[1]:find("!", 1, true),
	"an all-crit batch did not use the crit key: " .. tostring(got[1]))
assert(got[1]:find("[2 hits, 2 crits]", 1, true), "an all-crit batch lost its trailer: " .. got[1])
assert(fontSize() > normalSize, "an all-crit batch is not in the crit size")

-- Target health % belongs to one target; a batch over two drops it.
n0 = #B.texts
B.fire(DMG, { sourceId = 1, targetId = 2, amount = 100, spellId = 6 })
B.fire(DMG, { sourceId = 1, targetId = 5, amount = 100, spellId = 6 })
settle()
got = newLines(n0)
assert(#got == 1 and not got[1]:find("%", 1, true),
	"a batch over two targets still showed one target's health %: " .. tostring(got[1]))

-- Melee has no ability: only hits from the same unit merge.
n0 = #B.texts
B.fire(DMG, { sourceId = 2, targetId = 1, amount = 10 })
B.fire(DMG, { sourceId = 2, targetId = 1, amount = 11 })
B.fire(DMG, { sourceId = 3, targetId = 1, amount = 12 })
settle()
got = newLines(n0)
table.sort(got)
assert(#got == 2 and got[1] == "-12" and got[2] == "-21 [2 hits]",
	"melee from two units merged wrongly: " .. table.concat(got, " | "))

-- The trailer can be switched off.
P.SetOption(nil, "hideMergeTrailer", true)
n0 = #B.texts
B.fire(HEAL, { targetId = 3, sourceId = 1, heal = 100, abilityId = 70 })
B.fire(HEAL, { targetId = 4, sourceId = 1, heal = 200, abilityId = 70 })
settle()
got = newLines(n0)
assert(got[1] == "Ability70 +300", "hideMergeTrailer left the trailer: " .. tostring(got[1]))
P.SetOption(nil, "hideMergeTrailer", false)

-- The frame budget stays: six batches due at once go out two per frame.
n0 = #B.texts
for i = 1, 6 do B.fire(DMG, { sourceId = 1, targetId = 2, amount = i, spellId = 100 + i }) end
t = t + 1000
B.frames(19, t)            -- 19 x 16 ms = 304 ms: the window closes on the last frame
assert(#B.texts - n0 == 2, "the first flush frame showed " .. (#B.texts - n0) .. " lines, not 2")
B.frame(16, t + 400)
assert(#B.texts - n0 == 4, "the next frame did not continue the flush two at a time")
B.frame(16, t + 416)
assert(#B.texts - n0 == 6, "the flush did not finish")
print("merge: one line per ability across targets, crits folded in, frame budget kept OK")

--------------------------------------------------------------------------------
-- Throttle: periodic ticks and listed abilities, one line per window
--------------------------------------------------------------------------------

local function advance(ms) for _ = 1, ms / 100 do t = t + 100; B.frame(100, t) end end
local function dot(amount, id) B.fire(DMG, { sourceId = 2, targetId = 1, amount = amount, spellId = id or 900,
	damageSource = ENUM_DamageSource_DOT }) end
P.SetOption("events.INCOMING_SPELL_DOT", "message", "DOT %e %a")

-- The first tick shows at once and opens a 3 s window (the profile default);
-- the ticks inside it come out together when it closes.
advance(4000)
n0 = #B.texts
dot(10)
advance(500)
assert(#newLines(n0) == 1 and newLines(n0)[1] == "DOT Spell900 10", "the first DoT tick did not show at once")
dot(11); advance(1000)
dot(12); advance(1000)
assert(#newLines(n0) == 1, "a DoT tick inside the throttle window showed on its own")
advance(1500)
got = newLines(n0)
assert(#got == 2 and got[2] == "DOT Spell900 23 [2 hits]",
	"the throttle window did not release its ticks as one line: " .. table.concat(got, " | "))

-- A DoT still ticking stays throttled: the next tick came within one window
-- of the last, so it waits for the next window too.
n0 = #B.texts
dot(13)
advance(500)
assert(#newLines(n0) == 0, "a tick of a running DoT jumped the window")
advance(3500)
got = newLines(n0)
assert(#got == 1 and got[1] == "DOT Spell900 13", "a held tick never came out: " .. table.concat(got, " | "))

-- throttleList throttles any ability by name, not only periodic ones.
P.SetOption("throttleList", "Spell42", 2)
advance(4000)
n0 = #B.texts
B.fire(DMG, { sourceId = 2, targetId = 1, amount = 40, spellId = 42 })
advance(500)
B.fire(DMG, { sourceId = 2, targetId = 1, amount = 41, spellId = 42 })
advance(500)
assert(#newLines(n0) == 1, "a listed ability was not throttled")
advance(2000)
assert(#newLines(n0) == 2, "a listed ability's held hit never came out")
P.SetOption("throttleList", "Spell42", nil)

-- A merge exclusion skips the throttle as well: every tick, right away.
P.SetOption("mergeExclusions", "Spell900", true)
advance(4000)
n0 = #B.texts
dot(1); dot(2); dot(3)
assert(#newLines(n0) == 3, "an excluded ability was held or merged: " .. table.concat(newLines(n0), " | "))
P.SetOption("mergeExclusions", "Spell900", nil)

-- A duration of 0 turns the window off.
P.SetOption(nil, "dotThrottleDuration", 0)
n0 = #B.texts
dot(20, 901); advance(1000)
dot(21, 901); advance(1000)
assert(#newLines(n0) == 2, "a zero DoT throttle still held ticks")
P.SetOption(nil, "dotThrottleDuration", P.masterProfile.dotThrottleDuration)
-- A window belongs to one stream of an ability. The same ability ticking the
-- other way (my DoT on a target, the same DoT on me) used to share the window
-- by its name: the first incoming tick waited for the outgoing window.
advance(8000)
P.SetOption("events.OUTGOING_SPELL_DOT", "message", "OUT %e %a")
n0 = #B.texts
B.fire(DMG, { sourceId = 1, targetId = 2, amount = 20, spellId = 900, damageSource = ENUM_DamageSource_DOT })
advance(500)
assert(#newLines(n0) == 1 and newLines(n0)[1]:find("^OUT Spell900 20"), "the outgoing DoT tick did not show at once")
dot(21)
advance(500)
got = newLines(n0)
assert(#got == 2 and got[2] == "DOT Spell900 21",
	"an incoming tick waited for the outgoing window of the same ability: " .. table.concat(got, " | "))
advance(4000)
P.SetOption("events.OUTGOING_SPELL_DOT", "message", P.masterProfile.events.OUTGOING_SPELL_DOT.message)

-- Resource gains: rage moves on every hit, so it is windowed too.
P.SetOption(nil, "showAllPowerGains", true)
_G.__rage = 0
B.fire("EVENT_UNIT_RAGE_CHANGED", { unitId = 1 })    -- baseline
n0 = #B.texts
for i = 1, 3 do _G.__rage = 5 * i; B.fire("EVENT_UNIT_RAGE_CHANGED", { unitId = 1 }) end
got = newLines(n0)
assert(#got == 1 and got[1] == "+5 RAGE", "the first rage gain did not show at once: " .. table.concat(got, " | "))
advance(4000)
got = newLines(n0)
assert(#got == 2 and got[2] == "+10 RAGE", "held rage gains did not come out as one sum: " .. table.concat(got, " | "))

-- Exact mana deltas are available starting with the first event.
local MANA = "EVENT_OBJECT_MANA_CHANGED"
advance(4000)
n0 = #B.texts
B.fire(MANA, { id = 1, manaDelta = 101 })
B.fire(MANA, { id = 1, manaDelta = 12 })
B.fire(MANA, { id = 1, manaDelta = -31 })
B.fire(MANA, { id = 1, manaDelta = 0 })
B.fire(MANA, { id = 1, manaPercentsDelta = 23 })
B.fire(MANA, { id = 2, manaDelta = 999 })
got = newLines(n0)
assert(#got == 2 and got[1] == "+101 MANA" and got[2] == "-31 MANA", table.concat(got, " | "))
assert(B.personal(MANA, 1) == 1, "the mana role did not enable its personal pair")
advance(4000)
assert(B.texts[#B.texts] == "+12 MANA", "throttled mana was not flushed")
_G.__avatarId = 7
B.fire("EVENT_AVATAR_CREATED", {})
B.fire(MANA, { id = 7, manaDelta = 41 })
assert(B.texts[#B.texts] == "+41 MANA", "first mana delta after changing avatar was lost")
_G.__avatarId = nil
B.fire("EVENT_AVATAR_CREATED", {})
advance(4000)

-- The baseline keeps up while the display is off. It used to freeze there, and
-- the first gain after switching back on covered the whole time in between.
advance(8000)
P.SetOption(nil, "showAllPowerGains", false)
_G.__rage = 515; B.fire("EVENT_UNIT_RAGE_CHANGED", { unitId = 1 })
P.SetOption(nil, "showAllPowerGains", true)
n0 = #B.texts
_G.__rage = 520; B.fire("EVENT_UNIT_RAGE_CHANGED", { unitId = 1 })
got = newLines(n0)
assert(#got == 1 and got[1] == "+5 RAGE",
	"a gain after switching the display back on counted the time it was off: " .. table.concat(got, " | "))
print("throttle: DoT ticks, listed abilities and rage come out once per window OK")

print("\nMERGE SET OK — events of one ability become one line.")
