-- SPDX-License-Identifier: GPL-3.0-or-later
-- MSBT adapter for LibMovers-Allods. The shared mode moves handles in real
-- screen pixels; the text engine keeps its original virtual offsets.
local module = {}
MikSBT.Mover = module

local Animations = MikSBT.Animations
local Profiles = MikSBT.Profiles
local L = MikSBT.translations
local HANDLE_W, HANDLE_H = 140, 26
local mode, dirty

local function resetOffsets(key)
	local defaults = Profiles.masterProfile.scrollAreas[key]
	if not defaults then return end
	local path = "scrollAreas." .. key
	Profiles.SetOption(path, "offsetX", defaults.offsetX)
	Profiles.SetOption(path, "offsetY", defaults.offsetY)
	dirty = true
end

local function targets(lib)
	local out = {}
	for _, key in ipairs(Profiles.MergedKeys("scrollAreas")) do
		local settings = Animations.scrollAreas[key]
		if settings and not settings.disabled then
			out[#out + 1] = {
				id = key, label = settings.name or key,
				read = function()
					local x, y = Animations.GetAreaAnchorScreen(key)
					if not x then return nil end
					local _, _, sx, sy = lib.Screen()
					return { x = (x - HANDLE_W / 2) / sx, y = (y - HANDLE_H / 2) / sy,
						w = HANDLE_W / sx, h = HANDLE_H / sy }
				end,
				nudgeScale = function()
					local _, _, sx, sy = lib.Screen()
					return 1 / sx, 1 / sy
				end,
				commit = function(rect)
					local _, _, sx, sy = lib.Screen()
					Animations.SetAreaOffsetFromScreen(key, rect.x * sx + HANDLE_W / 2, rect.y * sy + HANDLE_H / 2)
					dirty = true
				end,
				reset = function()
					resetOffsets(key)
					Animations.UpdateScrollAreas()
				end,
			}
		end
	end
	return out
end

local function options()
	return Profiles.currentProfile and Profiles.currentProfile.mover
end

local function saveOption(key, value)
	Profiles.SetOption("mover", key, value)
	dirty = true
end

function module.Bind()
	if mode or not mainForm then return end
	local lib = LibStub("LibMovers-Allods-1.0")
	mode = lib:New({
		root = mainForm,
		sticky = false,
		targets = function() return targets(lib) end,
		getOption = function(key) local opts = options(); return opts and opts[key] end,
		setOption = saveOption,
		strings = { title = L.OPT_MOVE_AREAS, done = L.MOVE_DONE, reset = L.MOVE_RESET },
		onMode = function(active)
			if not active and dirty then
				Profiles.Save()
				dirty = false
			end
			chatSay(active and L.MSG_MOVE_ON or L.MSG_MOVE_OFF)
		end,
		resetAll = function()
			for _, key in ipairs(Profiles.MergedKeys("scrollAreas")) do resetOffsets(key) end
			Animations.UpdateScrollAreas()
			chatSay(L.MSG_MOVE_RESET)
		end,
		readHud = function()
			local opts = options()
			if opts and opts.hudX and opts.hudY then return { x = opts.hudX, y = opts.hudY } end
		end,
		saveHud = function(p)
			saveOption("hudX", p.x)
			saveOption("hudY", p.y)
		end,
		resetHud = function()
			saveOption("hudX", nil)
			saveOption("hudY", nil)
		end,
	})
end

function module.Enter()
	if mode and not mode:IsActive() then
		Animations.FlushActive()
		mode:Enter()
	end
end

function module.Exit()
	if mode then mode:Exit() end
end

function module.IsActive()
	return mode and mode:IsActive() or false
end

function module.Toggle()
	if module.IsActive() then module.Exit() else module.Enter() end
end

function module.Reset()
	if mode then
		mode:Reset(true)
		if not mode:IsActive() and dirty then
			Profiles.Save()
			dirty = false
		end
	end
end

function module.OnPosConverterChanged()
	Animations.OnPosConverterChanged()
	if mode then mode:Resize() end
end
