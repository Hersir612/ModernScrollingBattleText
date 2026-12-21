-- SPDX-License-Identifier: GPL-3.0-or-later
-- Input set: how MSBT subscribes to the engine's combat events.
--
-- The damage, heal and health events are PERSONAL: the client generates them
-- only for objects some addon enabled them on. The first half of this file
-- checks that the mock in tests/bootstrap.lua models that faithfully — a mock
-- that delivers everything to everyone is exactly what let MSBT ship without
-- subscribing to its own input.

local HERE = ((arg and arg[0]) or "tests/input.lua"):gsub("[^/]*$", "")
local B = dofile(HERE .. "bootstrap.lua")

local function throws(fn, what)
	local ok = pcall(fn)
	assert(not ok, what)
end

--------------------------------------------------------------------------------
-- The mock itself
--------------------------------------------------------------------------------

B.gatePersonal = true
local DMG = "EVENT_UNIT_DAMAGE_RECEIVED"
local got = {}
local function onDmg(p) got[#got + 1] = p end

-- Unfiltered and nobody enabled the pair: the client never generates the event.
common.RegisterEventHandler(onDmg, DMG)
B.fire(DMG, { sourceId = 2, targetId = 1, amount = 5 })
assert(#got == 0, "mock: a personal event nobody enabled was delivered")

-- Another addon enables the pair: the unfiltered handler now sees it — the
-- global personal table is how MSBT used to get its numbers.
common.EnablePersonalEvent(DMG, 1)
B.fire(DMG, { sourceId = 2, targetId = 1, amount = 5 })
assert(#got == 1, "mock: an enabled pair did not reach an unfiltered handler")
common.DisablePersonalEvent(DMG, 1)
common.UnRegisterEventHandler(onDmg, DMG)
assert(B.personal(DMG, 1) == 0, "mock: the manual enable leaked")

-- A filter that names the object enables the pair by itself, and delivery
-- honours the filter.
got = {}
common.RegisterEventHandler(onDmg, DMG, { targetId = 1 })
assert(B.personal(DMG, 1) == 1, "mock: a filtered registration did not enable its pair")
B.fire(DMG, { sourceId = 2, targetId = 3, amount = 5 })
B.fire(DMG, { sourceId = 2, targetId = 1, amount = 6 })
assert(#got == 1 and got[1].amount == 6, "mock: the filter did not select the event")

-- The same (handler, event, params) twice is refused, as on the live client.
throws(function() common.RegisterEventHandler(onDmg, DMG, { targetId = 1 }) end,
	"mock: a duplicate registration was accepted")

-- Unregistering needs the registration's exact params.
throws(function() common.UnRegisterEventHandler(onDmg, DMG, { targetId = 2 }) end,
	"mock: an unregister with other params was accepted")
throws(function() common.UnRegisterEventHandler(onDmg, DMG, { targetId = 1 }, false) end,
	"mock: an unregister with another registerPersonal flag was accepted")
common.UnRegisterEventHandler(onDmg, DMG, { targetId = 1 })
assert(B.personal(DMG, 1) == 0, "mock: unregister did not release the pair")
assert(#B.registrations(DMG) == 0, "mock: unregister left the registration behind")

-- registerPersonal = false leaves the counter alone.
common.RegisterEventHandler(onDmg, DMG, { targetId = 1 }, false)
assert(B.personal(DMG, 1) == 0, "mock: registerPersonal=false still enabled the pair")
common.UnRegisterEventHandler(onDmg, DMG, { targetId = 1 }, false)

-- Only the documented events are personal, and the per-pair counter caps at 10.
-- (since client 18.0 the mana events are personal; the rage event is not)
throws(function() common.EnablePersonalEvent("EVENT_UNIT_RAGE_CHANGED", 1) end,
	"mock: a non-personal event was enabled")
for _ = 1, 10 do common.EnablePersonalEvent(DMG, 9) end
throws(function() common.EnablePersonalEvent(DMG, 9) end, "mock: the per-pair counter went past 10")
for _ = 1, 10 do common.DisablePersonalEvent(DMG, 9) end
throws(function() common.DisablePersonalEvent(DMG, 9) end, "mock: a pair was disabled below zero")

-- Ordinary events are not gated, only filtered.
local combat = 0
local function onCombat() combat = combat + 1 end
common.RegisterEventHandler(onCombat, "EVENT_OBJECT_COMBAT_STATUS_CHANGED", { objectId = 1 })
B.fire("EVENT_OBJECT_COMBAT_STATUS_CHANGED", { objectId = 1, inCombat = true })
B.fire("EVENT_OBJECT_COMBAT_STATUS_CHANGED", { objectId = 4, inCombat = true })
assert(combat == 1, "mock: an ordinary event was gated or unfiltered")
common.UnRegisterEventHandler(onCombat, "EVENT_OBJECT_COMBAT_STATUS_CHANGED", { objectId = 1 })
print("mock: filters, personal pairs, counters and exact unregister behave like the client OK")

--------------------------------------------------------------------------------
-- MSBT on its own
--------------------------------------------------------------------------------

-- No other addon in this process: whatever MSBT sees, it subscribed to itself.
B.loadAddon()
B.enableAllAreas()
local P = MikSBT.Profiles
local HEAL = "EVENT_UNIT_HEAL_RECEIVED"
local HEALTH = "EVENT_OBJECT_HEALTH_CHANGED"

local function count(s)
	local n = 0
	for _, t in ipairs(B.texts) do if t:find(s, 1, true) then n = n + 1 end end
	return n
end
local function settle(t0) B.frames(40, t0) end

-- Combat uses one registration and explicitly claims the personal pairs.
for _, ev in ipairs({ DMG, HEAL }) do
	local regs = B.registrations(ev)
	assert(#regs == 1 and not regs[1].filter, "MSBT did not subscribe to the whole combat header")
	assert(#B.registrations(ev .. "_UPDATE") == 1 and B.personal(ev, 1) == 1)
end
for _, ev in ipairs({ HEALTH, "EVENT_OBJECT_BUFF_ADDED", "EVENT_OBJECT_BUFF_REMOVED",
		"EVENT_OBJECT_MANA_CHANGED" }) do
	local regs = B.registrations(ev)
	assert(#regs > 0, "MSBT does not listen to " .. ev)
	for _, r in ipairs(regs) do
		assert(r.filter, "MSBT registered " .. ev .. " without a filter")
	end
end

-- Both directions of damage and healing arrive with nobody else around.
P.SetOption("events.OUTGOING_DAMAGE", "message", "OUTDMG %a")
P.SetOption("events.INCOMING_HEAL", "message", "INHEAL %a")
P.SetOption("events.OUTGOING_HEAL", "message", "OUTHEAL %a")
B.fire(DMG, { sourceId = 2, targetId = 1, amount = 101 })
B.fire(DMG, { sourceId = 1, targetId = 2, amount = 202 })
B.fire(HEAL, { targetId = 1, sourceId = 2, heal = 303 })
B.fire(HEAL, { targetId = 2, sourceId = 1, heal = 404 })
settle(100000)
assert(count("-101") == 1, "incoming damage did not reach MSBT on its own")
assert(count("OUTDMG 202") == 1, "outgoing damage did not reach MSBT on its own")
assert(count("INHEAL 303") == 1, "an incoming heal did not reach MSBT on its own")
assert(count("OUTHEAL 404") == 1, "an outgoing heal did not reach MSBT on its own")
print("own input: damage and heals arrive in both directions with no other addon OK")

-- The single handler delivers a self-hit and a self-heal exactly once.
P.SetOption("events.SELF_HEAL", "message", "SELFHEAL %a")
B.fire(DMG, { sourceId = 1, targetId = 1, amount = 33 })
B.fire(HEAL, { targetId = 1, sourceId = 1, heal = 77 })
settle(101000)
-- A second delivery lands in the same 300 ms merge batch, so the symptom is a
-- doubled amount rather than a second line.
assert(count("-66") == 0 and count("SELFHEAL 154") == 0,
	"a self-hit or self-heal was delivered twice and merged into a doubled amount")
assert(count("-33") == 1, "a hit on yourself showed " .. count("-33") .. " times")
assert(count("SELFHEAL 77") == 1, "a self-heal showed " .. count("SELFHEAL 77") .. " times")
print("own input: a self-hit and a self-heal show exactly once OK")

-- EVENT_AVATAR_CREATED fires on every relog and loading screen.
local function pairsOf(id)
	return B.personal(DMG, id), B.personal(HEAL, id), B.personal("EVENT_OBJECT_BUFF_ADDED", id),
		B.personal("EVENT_OBJECT_BUFF_REMOVED", id), B.personal(HEALTH, id)
end
for _ = 1, 6 do B.fire("EVENT_AVATAR_CREATED", {}) end
local d, h, ba, br, hp = pairsOf(1)
assert(d == 1 and h == 1 and ba == 1 and br == 1 and hp == 1,
	string.format("pair counters moved on repeated avatar creation: dmg=%d heal=%d buff+=%d buff-=%d health=%d",
		d, h, ba, br, hp))
print("own input: repeated avatar creation leaves the personal counters alone OK")

-- Another character: every subscription follows the new id, the old one is
-- released completely.
_G.__avatarId = 7
B.fire("EVENT_AVATAR_CREATED", {})
d, h, ba, br, hp = pairsOf(1)
assert(d + h + ba + br + hp == 0, "the previous avatar's pairs were not released")
d, h, ba, br, hp = pairsOf(7)
assert(d == 1 and h == 1 and ba == 1 and br == 1 and hp == 1, "the new avatar's pairs were not enabled")
B.fire(DMG, { sourceId = 2, targetId = 1, amount = 111 })
B.fire(DMG, { sourceId = 2, targetId = 7, amount = 777 })
settle(102000)
assert(count("-111") == 0, "a hit on the previous avatar still showed")
assert(count("-777") == 1, "a hit on the new avatar did not show")
_G.__avatarId = nil
B.fire("EVENT_AVATAR_CREATED", {})
assert(B.personal(DMG, 1) == 1 and B.personal(DMG, 7) == 0, "switching back did not move the pairs")
print("own input: an avatar change moves every subscription to the new id OK")

-- The low-health trigger reads a personal event too.
B.fire(HEALTH, { id = 1, healthPercentsDelta = -70 })
settle(103000)
assert(count("LOW HEALTH!") == 1, "the low-health trigger did not fire through its own subscription")
print("own input: the low-health trigger hears the avatar's health OK")

--------------------------------------------------------------------------------
-- Pets
--------------------------------------------------------------------------------

-- A pet has its own personal pair even when the combat event lacks its owner.
-- GetFollowers may list the player too.
_G.__followers = { [1] = { 1, 50 } }
B.fire("EVENT_UNIT_FOLLOWERS_LIST_CHANGED", { id = 1 })
assert(B.personal(DMG, 50) == 1 and B.personal(HEAL, 50) == 1, "a new pet did not get its combat subscriptions")
assert(B.personal(DMG, 1) == 1, "the player listed among the followers got a second subscription")
assert(MikSBT.Subscriptions.UnitOf(50) == "pet" and MikSBT.Subscriptions.UnitOf(1) == "player",
	"units were not told apart as player and pet")
-- The default profile routes the pet's combat: its hits, its crits by ability,
-- and what it takes.
B.fire(DMG, { sourceId = 50, targetId = 2, amount = 55 })
B.fire(DMG, { sourceId = 50, targetId = 2, amount = 56, spellId = 42, isCritical = true })
B.fire(DMG, { sourceId = 2, targetId = 50, amount = 57 })
settle(104000)
assert(count("Pet 55") == 1, "the pet's damage did not route to PET_OUTGOING_DAMAGE")
assert(count("Pet Spell42  56!") == 1, "the pet's critical ability did not route to PET_OUTGOING_SPELL_DAMAGE_CRIT")
assert(count("Pet -57") == 1, "damage to the pet did not route to PET_INCOMING_DAMAGE")

-- The pet's heals: a HoT tick (a heal carried by a buff) and a plain crit heal.
-- PET_OUTGOING_HOT had no key, so the pet's HoT was dropped at routing; a crit
-- without its _CRIT key fell back to a plain line.
B.fire(HEAL, { targetId = 2, sourceId = 50, heal = 58, buffId = 21 })
B.fire(HEAL, { targetId = 2, sourceId = 50, heal = 59, isCritical = true })
settle(104500)
assert(count("+58") == 1, "the pet's HoT tick was dropped: no PET_OUTGOING_HOT")
assert(count("Pet +59!") == 1, "the pet's critical heal did not route to PET_OUTGOING_HEAL_CRIT")

-- Every damage and heal key the handlers can build has a line in the default
-- profile, crit or not: a missing key drops the event without a word.
local events = MikSBT.Profiles.masterProfile.events
for _, prefix in ipairs({ "INCOMING", "OUTGOING", "PET_INCOMING", "PET_OUTGOING" }) do
	for _, base in ipairs({ "DAMAGE", "SPELL_DAMAGE", "SPELL_DOT", "HEAL", "SPELL_HEAL", "HOT" }) do
		for _, crit in ipairs({ "", "_CRIT" }) do
			local key = prefix .. "_" .. base .. crit
			assert(events[key], "the default profile has no " .. key)
		end
	end
end

-- The active pet counts even when the followers list misses it.
_G.__followers = { [1] = {} }
_G.__activePet = { [1] = 51 }
B.fire("EVENT_ACTIVE_PET_CHANGED", {})
assert(B.personal(DMG, 51) == 1, "the active pet was not subscribed")
assert(B.personal(DMG, 50) == 0, "a pet no longer in the list kept its subscriptions")

-- A pet healing itself is the pet's heal, not the player's self-heal.
B.fire(HEAL, { targetId = 51, sourceId = 51, heal = 88 })
settle(105000)
assert(count("SELFHEAL 88") == 0, "a pet's self-heal was shown as the player's")

-- Another player's followers changing is none of our business.
_G.__followers = { [1] = { 60 } }
B.fire("EVENT_UNIT_FOLLOWERS_LIST_CHANGED", { id = 99 })
assert(B.personal(DMG, 60) == 0, "another player's followers event re-read ours")

-- Dismissed: every pet subscription goes.
_G.__followers, _G.__activePet = nil, nil
B.fire("EVENT_ACTIVE_PET_CHANGED", {})
assert(B.personal(DMG, 51) == 0 and B.personal(HEAL, 51) == 0, "a dismissed pet kept its subscriptions")
print("pets: subscribed while summoned, told apart from the player, released on dismissal OK")

-- Incomplete combat headers arrive before the engine reveals the source.
local DMG_UPDATE, HEAL_UPDATE = DMG .. "_UPDATE", HEAL .. "_UPDATE"
P.SetOption("events.INCOMING_SPELL_DAMAGE", "message", "Incoming %e %a [%n]")
P.SetOption("events.OUTGOING_SPELL_DAMAGE", "message", "Outgoing %e %a")
P.SetOption("events.PET_OUTGOING_SPELL_HEAL", "message", "Pet heal %e %a")

B.fire(DMG, { targetId = 1, sequenceId = 21, amount = 691, ability = "Early" })
B.frame(150)
B.fire(DMG_UPDATE, { targetId = 1, sequenceId = 21, sourceId = 2, sourceName = "Revealed" })
B.frame(149)
assert(count("Incoming Early") == 0)
B.frame(1)
assert(count("Incoming Early 691 [Revealed]") == 1, "the wait for attribution restarted the merge window")
B.fire(DMG_UPDATE, { targetId = 1, sequenceId = 21, sourceId = 2, isFinalEvent = true })

B.fire(DMG, { targetId = 1, sequenceId = 22, amount = 692, ability = "Late" })
B.frame(300)
assert(count("Incoming Late 692") == 1, "the incoming fallback missed its deadline")
B.frame(200)
B.fire(DMG_UPDATE, { targetId = 1, sequenceId = 22, sourceId = 2, sourceName = "Revealed", isFinalEvent = true })
settle(107000)
assert(count("Incoming Late") == 1 and count("Incoming Late 692 [Revealed]") == 0,
	"a late update changed or duplicated an incoming row")

B.fire(DMG, { targetId = 1, sequenceId = 31, isMiss = true, ability = "Late miss one" })
B.fire(DMG, { targetId = 1, sequenceId = 32, isMiss = true, ability = "Late miss two" })
B.fire(DMG, { targetId = 1, sequenceId = 33, isMiss = true, ability = "Late miss three" })
P.SetOption("events.INCOMING_SPELL_MISS", "message", "Miss %e")
B.frame(300)
assert(count("Miss Late miss") == 2, "delayed misses exceeded the frame display budget")
B.frame(10)
assert(count("Miss Late miss") == 3, "the next frame did not display the remaining miss")

B.fire(HEAL, { targetId = 1, sequenceId = 23, heal = 693 })
B.frame(150)
B.fire(HEAL_UPDATE, { targetId = 1, sequenceId = 23, sourceId = 1, sourceName = "Unit1", isFinalEvent = true })
B.frame(150)
assert(count("SELFHEAL 693") == 1 and count("INHEAL 693") == 0, "an early update did not identify a self-heal")

-- A neighbour's personal pair makes the base visible while both IDs of the
-- source are withheld. AOUIEditor also covers the standalone delivery.
common.EnablePersonalEvent(DMG, 2)
common.EnablePersonalEvent(HEAL, 2)
B.fire(DMG, { targetId = 2, sourceId = 3, amount = 698, ability = "Foreign" })
B.fire(DMG, { targetId = 2, sequenceId = 27, amount = 699, ability = "Foreign delayed" })
B.fire(DMG, { targetId = 2, sequenceId = 24, amount = 694, ability = "Delayed" })
B.fire(HEAL, { targetId = 2, sequenceId = 24, heal = 695, ability = "Delayed" })
B.frame(500)
B.fire(DMG_UPDATE, { targetId = 2, sequenceId = 24, sourceId = 1, isFinalEvent = true })
B.fire(HEAL_UPDATE, { targetId = 2, sequenceId = 24, sourceId = 60,
	sourceHasMaster = true, sourceMasterId = 1, isFinalEvent = true })
B.fire(DMG_UPDATE, { targetId = 2, sequenceId = 27, sourceId = 3, isFinalEvent = true })
settle(109000)
assert(count("Outgoing Delayed 694") == 1 and count("Pet heal Delayed 695") == 1,
	"late outgoing damage or pet healing was lost")
assert(count("Foreign") == 0, "another addon's personal pair leaked foreign combat into MSBT")

B.fire(DMG, { targetId = 2, sequenceId = 25, amount = 696, ability = "Expired" })
B.frame(5001)
B.fire(DMG_UPDATE, { targetId = 2, sequenceId = 25, sourceId = 1, isFinalEvent = true })
B.fire(DMG, { targetId = 2, sequenceId = 26, amount = 697, ability = "Old avatar" })
_G.__avatarId = 7
B.fire("EVENT_AVATAR_CREATED", {})
B.fire(DMG_UPDATE, { targetId = 2, sequenceId = 26, sourceId = 7, isFinalEvent = true })
settle(116000)
assert(count("Expired") == 0 and count("Old avatar") == 0, "a stale chain survived timeout or avatar change")
common.DisablePersonalEvent(DMG, 2)
common.DisablePersonalEvent(HEAL, 2)
print("combat updates: prompt incoming rows, delayed outgoing rows and expiry OK")

print("\nINPUT SET OK — the subscription model holds and MSBT hears its own combat.")
