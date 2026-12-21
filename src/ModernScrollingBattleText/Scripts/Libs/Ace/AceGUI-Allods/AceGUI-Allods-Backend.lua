--------------------------------------------------------------------------------
-- AceGUI-Allods :: Allods XDB backend  [IN-GAME INTEGRATION LAYER]
--
-- Binds the backend-agnostic AceGUI-Allods engine to real Allods widgets. The
-- engine + widgets + layouts are headless-tested with a mock backend; THIS file is
-- the in-game piece and needs the XDB templates authored + on-hardware validation
-- (it cannot be exercised headless — it calls the live widget API).
--
-- Strategy: DEFERRED MATERIALISATION. Allods can't reparent a widget after
-- creation, and AceGUI acquires a widget before it knows the parent (AddChild comes
-- later). So Acquire returns a lightweight *stub* that buffers position/size/text/
-- shown; the real XDB widget is created (parent:CreateChildByDesc(templateDesc))
-- the first time the stub is parented (SetParent), at which point the buffered ops
-- are flushed and reactions wired. Top-level widgets (no AddChild) materialise under
-- the host form set via :SetHost.
--
-- REQUIRED (consumer, in-game): a host WidgetForm carrying one hidden template per
-- widget type as a child, named per TEMPLATES below, each exposing the text slots in
-- SLOTS. The ModernUI Widgets/UI/* templates are a working reference to copy.
--------------------------------------------------------------------------------

local AceGUI = LibStub("AceGUI-Allods")
if not AceGUI then return end
local AceCore = LibStub("AceCore-3.0")
local ToWS = AceCore.ToWS

local Backend = { _host = nil, _descCache = {}, _realToStub = setmetatable({}, { __mode = "k" }),
	_scrollStubs = setmetatable({}, { __mode = "k" }),
	_dndHandles = setmetatable({}, { __mode = "k" }) }  -- drag handle real -> frame stub
local dndDrag = nil  -- active window drag state (see the DnD handlers below)

-- Diagnostics go to the game log (mods.txt) via common.LogInfo — chat truncates,
-- scrolls away and can't be attached to a report. The category is the consumer's
-- to pick (SetLogCategory: ModernUI logs as "ModernUI", the probe as "AceProbe")
-- so lib entries land next to the addon's own log lines.
Backend._logCat = Backend._logCat or "AceGUI"
function Backend:SetLogCategory(cat) self._logCat = tostring(cat or "AceGUI") end
function Backend:Log(msg)  -- unconditional; callers gate
	common.LogInfo(self._logCat, "[AceGUI] " .. tostring(msg))
end

-- Verbose materialise/route tracing, gated on Backend._debug.
local function dbg(msg)
	if Backend._debug then common.LogInfo(Backend._logCat, "[AceGUI-dbg] " .. msg) end
end

-- Scroll diagnostics (container bind / PushBack / reposition trace), opt-in so a
-- consumer can see why a ScrollFrame is/ isn't scrolling. In the log, not chat.
local function sdiag(msg)
	if Backend._scrollDiag then common.LogInfo(Backend._logCat, "[scroll] " .. msg) end
end
function Backend:SetScrollDiag(on) self._scrollDiag = on and true or false end

----------------------------------------------------------------------- Esc handling
-- The ONE EscSequenceManager owner for the whole addon. Engine rules (each
-- violation can zombie-ban the addon's Esc until a FULL client restart):
-- RegisterEscSequence(true) takes EXACTLY 1 arg, once per session on READY;
-- every CLOSE for our addon must be answered with NotifyEscSequence(false,
-- rank); <= 5 armed escapes at any time. Two consumer shapes:
--   EscPush(fn[, rank])/EscPop(handle) — LIFO close-callback stack (windows,
--     popups; default rank 6 = POPUP_MENU). One Notify(true) per push, one
--     Notify(false) per pop/CLOSE — balanced, the months-proven Esc.lua
--     discipline (the engine counts locks; 0<->1 coarsening is NOT needed).
--   EscLock(rank, fn)/EscUnlock(rank) — idempotent boolean locks for
--     "Esc means an action" states (interrupt cast, clear target); CLOSE at
--     that rank clears the lock and runs fn.
-- Both arm lazily: anything pushed/locked before READY is armed on READY.
local ESC_RANK = 6  -- ESCAPE_SEQUENCE_RANK_POPUP_MENU

local escReady, escRegistered = false, false
local escStack = {}   -- { fn = closeCb, rank = n, armed = bool } (LIFO)
local escLocks = {}   -- rank -> { fn = onCloseCb, armed = bool }

local function escSay(txt)
	dbg(txt)
	userMods.SendSelfChatMessage(userMods.ToWString("[AceGUI] " .. txt), "notice")
end

local function escArmPending()
	if not (escReady and escRegistered) then return end
	for i = 1, #escStack do
		local e = escStack[i]
		if not e.armed then e.armed = true; userMods.NotifyEscSequence(true, e.rank) end
	end
	for rank, l in pairs(escLocks) do
		if not l.armed then l.armed = true; userMods.NotifyEscSequence(true, rank) end
	end
end

local function escOnReady()
	escReady = true
	if escRegistered then return end -- repeated READY: re-register = DOUBLE_REG
	escRegistered = true
	userMods.RegisterEscSequence(true)
	escArmPending()
	dbg("esc manager ready + registered (" .. #escStack .. " pending)")
end

local function escOnClose(params)
	if not params then return end
	local ours = common.GetAddonSysName()
	if params.addonName and ours and params.addonName ~= ours then return end
	local rank = params.rank or ESC_RANK
	-- rule 2: acknowledge EVERY close for our addon (this releases the popped lock)
	userMods.NotifyEscSequence(false, rank)
	-- The callback runs LAST, after the esc math is already consistent (the
	-- Notify(false) above, the entry removed below): a throwing callback —
	-- not catchable, no pcall — can then never read as a consumed-but-unclosed
	-- escape. Keep that ordering when touching this function.
	-- boolean lock at this rank? clear + run its action (cast interrupt, etc)
	local l = escLocks[rank]
	if l then
		escLocks[rank] = nil
		if l.fn then l.fn() end
		return
	end
	-- else: pop the topmost stack entry of this rank and run its close callback
	for i = #escStack, 1, -1 do
		if escStack[i].rank == rank then
			local e = table.remove(escStack, i)
			if e.fn then e.fn() end
			return
		end
	end
end

local ESC_ERROR_NAMES = {
	[0] = "REG", [1] = "UNREG", [2] = "DOUBLE_REG",
	[3] = "NOTIFY_NOREG", [4] = "NOTIFY_RANK", [5] = "NOTIFY_LIMIT",
	[6] = "NOTIFY_RELEASE", [7] = "ZOMBIE",
}
local function escOnError(params)
	if not params then return end
	local name = ESC_ERROR_NAMES[params.reason] or ("?/" .. tostring(params.reason))
	escSay("EscSequenceError: addon=" .. tostring(params.addonName) .. " reason=" .. name)
end

-- Push a close callback; Esc pops LIFO within the rank. Returns an opaque
-- handle for EscPop (non-Esc close paths). Pre-READY pushes arm on READY.
function Backend:EscPush(fn, rank)
	if type(fn) ~= "function" then return nil end
	local e = { fn = fn, rank = rank or ESC_RANK, armed = false }
	escStack[#escStack + 1] = e
	if escReady and escRegistered then
		e.armed = true
		userMods.NotifyEscSequence(true, e.rank)
	end
	return e
end

function Backend:EscPop(handle)
	if not handle then return end
	for i = #escStack, 1, -1 do
		if escStack[i] == handle then
			table.remove(escStack, i)
			if handle.armed then userMods.NotifyEscSequence(false, handle.rank) end
			return
		end
	end
end

-- Idempotent boolean lock: while held, Esc at `rank` runs fn once and clears.
function Backend:EscLock(rank, fn)
	if type(rank) ~= "number" then return end
	local l = escLocks[rank]
	if l then l.fn = fn; return end -- already held: refresh the action
	l = { fn = fn, armed = false }
	escLocks[rank] = l
	if escReady and escRegistered then
		l.armed = true
		userMods.NotifyEscSequence(true, rank)
	end
end

function Backend:EscUnlock(rank)
	local l = escLocks[rank]
	if not l then return end
	escLocks[rank] = nil
	if l.armed then userMods.NotifyEscSequence(false, rank) end
end

-- widgetType -> template widget name (hidden child of the host form)
local TEMPLATES = {
	Label = "AceGUILabel", Heading = "AceGUIHeading", Button = "AceGUIButton",
	CheckBox = "AceGUICheckBox", EditBox = "AceGUIEditBox", Slider = "AceGUISlider",
	MultiLineEditBox = "AceGUIMultiEditBox",
	Dropdown = "AceGUIDropdown", SimpleGroup = "AceGUISimpleGroup",
	InlineGroup = "AceGUIInlineGroup",
	-- no ScrollFrame entry: materialize() short-circuits it to the static
	-- scroll-container pool before any template lookup
	Frame = "AceGUIFrame", TabGroup = "AceGUITabGroup", TreeGroup = "AceGUITreeGroup",
	ColorPicker = "AceGUIColorPicker",
}

-- widgetType -> { slotName -> childWidgetName }  (where SetText(slot) writes)
-- slot value "" means the widget itself carries the "text" value.
local SLOTS = {
	Label = { text = "" }, Heading = { text = "Text" },
	Button = { text = "Caption" },
	CheckBox = { label = "Label", mark = "Mark" },
	EditBox = { label = "Label", text = "" },
	MultiLineEditBox = { label = "Label", text = "" },
	Slider = { label = "Label", value = "Value" },
	Dropdown = { label = "Label", text = "Value" },
	InlineGroup = { title = "Title" },
	Frame = { title = "Title", status = "Status" },
	ColorPicker = { label = "Label" },
}

----------------------------------------------------------------------- themes
-- A theme is a complete look for the same widget set. The base theme's templates
-- are the host children named in TEMPLATES; every other theme ships a copy of
-- them whose host-level names carry a "_<key>" suffix ("AceGUIFrame_ElvUI"), with
-- its own textures and text formats (all generated by scripts/gen-skin.py). The
-- few colours the backend paints itself live here, per theme:
--   window  tint of the textured Frame (white keeps the drawn colours; alpha is
--           the opacity). Dropdown lists and the tooltip are always opaque.
--   group   flat fill of the plain containers
--   tabOn / tabOff  fill of the selected / other tab and tree entries
local BASE_THEME = "Tetra"
local THEMES = {
	{ key = "Tetra", name = "Tetra",
		window = { r = 1, g = 1, b = 1, a = 0.96 },
		group  = { r = 0.05, g = 0.05, b = 0.07, a = 0.85 },
		tabOn  = { r = 0.60, g = 0.42, b = 0.14, a = 1.0 },
		tabOff = { r = 0.14, g = 0.11, b = 0.08, a = 0.90 } },
	{ key = "ElvUI", name = "ElvUI",
		window = { r = 1, g = 1, b = 1, a = 0.92 },
		group  = { r = 0.06, g = 0.06, b = 0.06, a = 0.80 },
		tabOn  = { r = 0.09, g = 0.52, b = 0.82, a = 0.90 },
		tabOff = { r = 0.10, g = 0.10, b = 0.10, a = 0.90 } },
	{ key = "Classic", name = "Classic (Ace3)",
		window = { r = 1, g = 1, b = 1, a = 0.95 },
		group  = { r = 0.04, g = 0.04, b = 0.06, a = 0.80 },
		tabOn  = { r = 0.48, g = 0.10, b = 0.07, a = 1.0 },
		tabOff = { r = 0.12, g = 0.12, b = 0.14, a = 0.90 } },
}
local THEME_BY_KEY = {}
for _, t in ipairs(THEMES) do THEME_BY_KEY[t.key] = t end
Backend._theme = Backend._theme or BASE_THEME
local function style(self) return THEME_BY_KEY[self._theme] end

-- Themes in listing order: { { key = "Tetra", name = "Tetra" }, ... }
function Backend:GetThemes()
	local list = {}
	for i, t in ipairs(THEMES) do list[i] = { key = t.key, name = t.name } end
	return list
end
function Backend:GetTheme() return self._theme end

-- Select the theme for widgets materialised FROM NOW ON; returns false for an
-- unknown key. Widgets already on screen keep the look they were built with (an
-- engine widget cannot swap its template) — the consumer closes and reopens its
-- windows to restyle them. The shared tooltip is rebuilt on its next use.
function Backend:SetTheme(key)
	if not THEME_BY_KEY[key] then return false end
	if key == self._theme then return true end
	self._theme = key
	self._descCache = {}
	if self._tip and self._tip.panel then
		self._tip.panel:DestroyWidget()
		self._tip = nil
	end
	return true
end

----------------------------------------------------------------------- host + desc
function Backend:SetHost(form) self._host = form end

-- A host-level template by its base name, in the current theme. A theme that
-- lacks a template (or a consumer whose host predates themes) falls back to the
-- base one, so a partial theme degrades instead of failing.
local function hostTemplate(self, name)
	local host = self._host
	if not host then return nil end
	if self._theme ~= BASE_THEME then
		local themed = host:GetChildUnchecked(name .. "_" .. self._theme, false)
		if themed then return themed end
	end
	return host:GetChildUnchecked(name, false)
end

-- No-op kept for API compatibility: a widget group was once needed to clone the
-- scrollable container with a working scrollbar, but ScrollFrame now binds a STATIC
-- pooled container (the only thing whose native scrollbar drags), so it's obsolete.
function Backend:SetWidgetGroup() end

-- Materialise a widget by cloning a snapshot of its hidden host-child template.
local function templateDesc(self, wtype)
	if self._descCache[wtype] then return self._descCache[wtype] end
	local name = TEMPLATES[wtype]
	if not name or not self._host then return nil end
	local tpl = hostTemplate(self, name)
	if not tpl then return nil end
	local desc = tpl:GetWidgetDesc()
	if desc then tpl:Show(false); self._descCache[wtype] = desc end
	return desc
end

----------------------------------------------------------------------- statusbar media
-- The host ships two statusbar overlays (a pronounced and a soft vertical
-- gradient). They are offered through LibSharedMedia, when the consumer vendors
-- it, so an addon's "bar texture" select can list them; the registered value is
-- the overlay's host template name. Allods has no texture-by-path API, so a
-- consumer applies one by cloning that template over its own coloured bar:
--   local desc = Backend:GetStatusbarDesc(LSM:Fetch("statusbar", key))
--   if desc then overlay = bar:CreateChildByDesc(desc); overlay:Show(true) end
local STATUSBARS = { ["Gradient"] = "AceGUIBarGradient", ["Gradient Soft"] = "AceGUIBarGradientSoft" }
local STATUSBAR_TEMPLATE = {}  -- set of the template names above
for _, template in pairs(STATUSBARS) do STATUSBAR_TEMPLATE[template] = true end
local LSM = LibStub("LibSharedMedia-3.0", true)
if LSM then
	for key, template in pairs(STATUSBARS) do LSM:Register("statusbar", key, template) end
end

-- Widget desc of a statusbar overlay by its LibSharedMedia value (the template
-- name); nil for "None"/unknown values or before SetHost. Cached apart from the
-- widget-type descs: those are keyed by AceGUI type, not by template name.
function Backend:GetStatusbarDesc(template)
	if not (self._host and STATUSBAR_TEMPLATE[template]) then return nil end
	self._barDescCache = self._barDescCache or {}
	local desc = self._barDescCache[template]
	if not desc then
		local tpl = self._host:GetChildUnchecked(template, false)
		desc = tpl and tpl:GetWidgetDesc()
		self._barDescCache[template] = desc
	end
	return desc
end

----------------------------------------------------------------------- materialise
-- Absolute (host-logical) position of a widget = sum of its own + every ancestor's
-- relative position up the AceGUI parent chain. The root window's frame.x/y is its
-- SetPosition value (host is at screen 0,0), so the sum is screen-absolute.
local function absPos(stub)
	local x, y, w = 0, 0, stub and stub.guiWidget
	while w do
		local f = w.frame
		if f then x = x + (f.x or 0); y = y + (f.y or 0) end
		w = w.parent
	end
	return x, y
end

-- UTF-8 code-point count (RU labels are 2 bytes/char; #s would double the length).
local function utf8len(s)
	local n = 0
	for i = 1, #s do
		local b = string.byte(s, i)
		if b < 128 or b >= 192 then n = n + 1 end
	end
	return n
end

-- Heading rules: two short lines hugging the centred text (TetraMeter's section
-- title), or one full-width separator when the heading has no text (upstream AceGUI).
-- The text width is the same ~8px/glyph estimate the tooltip and tab strip use: the
-- engine only reports a drawn text's rect a frame later, and a rule a few pixels
-- off is harmless.
local HEAD_GLYPH_W, HEAD_GAP = 8, 10
local HEAD_LINE_MAX, HEAD_LINE_MIN = 46, 14
local function placeRule(line, x, w)
	if w < HEAD_LINE_MIN then line:Show(false) return end
	local p = line:GetPlacementPlain()
	if type(p) ~= "table" then return end
	p.posX, p.highPosX, p.sizeX = x, x, w
	line:SetPlacementPlain(p)
	line:Show(true)
end
local function layoutHeading(stub)
	local real = stub.real
	local left = real:GetChildUnchecked("LineL", false)
	local right = real:GetChildUnchecked("LineR", false)
	if not (left and right) then return end
	local w = stub.w or 0
	local text = tostring(stub.slots and stub.slots.text or "")
	if text == "" then
		placeRule(left, 0, w)
		right:Show(false)
		return
	end
	local half = math.floor(utf8len(text) * HEAD_GLYPH_W / 2)
	local center = math.floor(w / 2)
	local leftEnd = center - half - HEAD_GAP
	local rightStart = center + half + HEAD_GAP
	local leftLen = math.min(HEAD_LINE_MAX, leftEnd)
	placeRule(left, leftEnd - leftLen, leftLen)
	placeRule(right, rightStart, math.min(HEAD_LINE_MAX, w - rightStart))
end

local function applyPlacement(real, stub)
	if stub._staticScroll then
		-- A pooled STATIC scroll container lives under the host (not the window), so
		-- position it ABSOLUTELY over the ScrollFrame's slot. Fresh table, pos+size,
		-- NO align (keep the container's ALIGN_LOW) -- like Universe's updatePlacementPlain.
		local ax, ay = absPos(stub)
		local p = {}
		p.posX, p.highPosX = ax, ax
		p.posY, p.highPosY = ay, ay
		if stub.w then p.sizeX = stub.w end
		if stub.h then p.sizeY = stub.h end
		sdiag("static-place pool=" .. tostring(stub._poolName) .. " x=" .. tostring(ax)
			.. " y=" .. tostring(ay) .. " w=" .. tostring(stub.w) .. " h=" .. tostring(stub.h))
		real:SetPlacementPlain(p)
		-- The container's own scrollbar is anchored to its right edge, but a
		-- container resized in place (a window that re-flows without being
		-- re-created) left the bar where the old edge was. Placing the bar
		-- again makes the engine anchor it to the edge as it is now.
		local bar = stub._scrollBar
		if bar and (stub._sbW ~= stub.w or stub._sbH ~= stub.h) then
			stub._sbW, stub._sbH = stub.w, stub.h
			local bp = bar:GetPlacementPlain()
			if type(bp) == "table" then bar:SetPlacementPlain(bp) end
		end
		return
	end
	if stub._scrollable then
		-- (legacy cloned-container path; ScrollFrame now uses _staticScroll)
		local cur = real:GetPlacementPlain()
		local p = {}
		if type(cur) == "table" then p.alignX, p.alignY = cur.alignX, cur.alignY end
		p.posX, p.highPosX = stub.x or 0, stub.x or 0
		p.posY, p.highPosY = stub.y or 0, stub.y or 0
		if stub.w then p.sizeX = stub.w end
		if stub.h then p.sizeY = stub.h end
		real:SetPlacementPlain(p)
		return
	end
	-- No-op skip: relayouts (esp. the post-selection settle pass) re-apply
	-- placement to EVERY widget, but most don't move. SetPlacementPlain +
	-- GetPlacementPlain are engine round-trips; skipping the unchanged ones is the
	-- bulk of the per-switch cost. Cache the last-applied geometry on the stub;
	-- materialize() clears it so a freshly (re)created real widget always applies.
	local x, y, w, h = stub.x or 0, stub.y or 0, stub.w, stub.h
	if stub._apX == x and stub._apY == y and stub._apW == w and stub._apH == h then return end
	local p = real:GetPlacementPlain()
	if type(p) ~= "table" then return end
	p.posX, p.highPosX = x, x
	p.posY, p.highPosY = y, y
	if w then p.sizeX = w end
	if h then p.sizeY = h end
	real:SetPlacementPlain(p)
	stub._apX, stub._apY, stub._apW, stub._apH = x, y, w, h
	if stub.type == "Heading" then layoutHeading(stub) end
end

local function writeSlot(self, stub, slot, text)
	local real, wtype = stub.real, stub.type
	if not real then return end
	-- composite: EditBox "text" goes to the inner WidgetEditLine, not SetVal
	if (wtype == "EditBox" or wtype == "MultiLineEditBox") and slot == "text" then
		if stub.edit then stub.edit:SetText(ToWS(text)) end
		return
	end
	-- CheckBox value: show or hide the tick (MarkOn) over the textured MarkBox
	-- square rather than write an "X". The widget still buffers on/off through the
	-- "mark" slot (non-empty = on), so this flushes correctly on materialize and on
	-- live toggles.
	if wtype == "CheckBox" and slot == "mark" then
		local tick = real:GetChildUnchecked("MarkOn", false)
		if tick then tick:Show(text ~= nil and text ~= "") end
		return
	end
	local map = SLOTS[wtype]
	local target = map and map[slot]
	local ws = ToWS(text)
	if target == "" or target == nil then
		real:SetVal("text", ws)
	else
		local child = real:GetChildUnchecked(target, false)
		if child then child:SetVal("text", ws) end
	end
	if wtype == "Heading" then layoutHeading(stub) end
end

-- SetBackgroundColor must be called for a widget's EmptyScalingLayer BackLayer to
-- become mouse-PICKABLE (it is not pickable otherwise — Allods gotcha). So the
-- interactive widgets (Button/CheckBox) MUST get a colour even if transparent, or
-- they render but never receive clicks. Plain containers get the theme's flat
-- fill. A TEXTURED BackLayer (Frame, InlineGroup) is tinted by the same call:
-- white keeps the drawn colours, alpha sets the opacity.
local PICK_ONLY = { r = 0, g = 0, b = 0, a = 0 }  -- transparent but pickable
local WHITE = { r = 1, g = 1, b = 1, a = 1 }
local GROUP_FILL = { SimpleGroup = true, ScrollFrame = true, TabGroup = true, TreeGroup = true }
-- the state / field textures draw these; the holder only has to be pickable
local PICKABLE = { Button = true, CheckBox = true, ColorPicker = true, EditBox = true,
	MultiLineEditBox = true, Slider = true, Dropdown = true }
local function backgroundFor(self, wtype)
	if wtype == "Frame" then return style(self).window end
	if wtype == "InlineGroup" then return WHITE end
	if GROUP_FILL[wtype] then return style(self).group end
	if PICKABLE[wtype] then return PICK_ONLY end
	return nil
end

----------------------------------------------------------------------- dropdown popup
local tconcat = table.concat
local openDropdown = nil  -- only one popup open at a time (module-level)

-- A popup carries a SetBackgroundColor'd BackLayer (so it is click-pickable) and a
-- very high Priority (9700). Show(false) hides its rendering but does NOT reliably
-- drop it from input picking — a hidden-but-pickable popup keeps eating clicks at
-- its last-opened screen rect, host-level, on top of whatever window is behind it.
-- So whenever we hide a popup we also park it far off-screen.
local function parkPopup(popup)
	if not popup then return end
	popup:Show(false)
	local p = popup:GetPlacementPlain()
	if type(p) == "table" then
		p.posX, p.highPosX = -8000, 0
		p.posY, p.highPosY = -8000, 0
		popup:SetPlacementPlain(p)
	end
end

local function closeDropdown(stub)
	if stub and stub.dd and stub.dd.popup then parkPopup(stub.dd.popup) end
	if openDropdown == stub then openDropdown = nil end
end

local function ddRenderValue(stub)
	local dd = stub.dd
	if not dd or not dd.valueLbl then return end
	local txt = ""
	if dd.multi then
		local parts = {}
		for _, o in ipairs(dd.options) do if dd.selected[o.value] then parts[#parts + 1] = o.label end end
		txt = tconcat(parts, ", ")
	else
		for _, o in ipairs(dd.options) do if o.value == dd.value then txt = o.label; break end end
	end
	dd.valueLbl:SetVal("text", ToWS(txt))
end

local function ddUpdateMarks(stub)
	local dd = stub.dd
	if not dd then return end
	for _, r in ipairs(dd.rows) do
		-- multiselect: a check box on every row, ticked when picked; single-select:
		-- no boxes, the tick alone marks the current value
		local on
		if dd.multi then on = dd.selected[r.value] and true or false else on = (r.value == dd.value) end
		if r.box then r.box:Show(dd.multi and true or false) end
		if r.tick then r.tick:Show(on) end
	end
end

local function ddBuildRows(self, stub)
	local dd = stub.dd
	if not dd or not dd.popup then return end
	local optTpl = hostTemplate(self, "AceGUIDropOption")
	local optDesc = optTpl and optTpl:GetWidgetDesc()
	if not optDesc then return end

	-- Pool the option rows through a per-dropdown WidgetFactory + DynamicList
	-- (ported advWidgetFactory/advWidgetDynamicList) instead of destroy+recreate on
	-- every rebuild: rows are reused across opens, only the delta is created, and
	-- surplus rows are hidden+pooled rather than destroyed.
	if not dd.rowList then
		local popup = dd.popup
		dd.factory = AceGUI.WidgetFactory.new({
			create = function(desc) return popup:CreateChildByDesc(desc) end,
			destroy = function(w) self._realToStub[w] = nil; w:DestroyWidget() end,
			show = function(w, b)
				w:Show(b)
				if not b then
					-- park a pooled (hidden) row off-screen so it can't eat clicks
					local p = w:GetPlacementPlain()
					if type(p) == "table" then
						p.posX, p.highPosX, p.posY, p.highPosY = -8000, 0, -8000, 0
						w:SetPlacementPlain(p)
					end
				end
			end,
		})
		dd.factory:RegisterTemplate({ name = "row", desc = optDesc, limit = 512, cacheLimit = 64 })
		dd.rowList = AceGUI.DynamicList.new(dd.factory, {
			onAdd = function(row) self._realToStub[row] = stub end,
			onRemove = function(row) self._realToStub[row] = nil end,
		})
	end

	local rowH, width = dd.rowH or 22, dd.width or 200
	local ids = {}
	for i = 1, #dd.options do ids[i] = i end
	dd.rowList:SetList(ids, "row")          -- reuse/create rows 1..N, pool the surplus

	dd.rows = {}
	for i, o in ipairs(dd.options) do
		local row = dd.rowList:Get(i)
		if row then
			local lbl = row:GetChildUnchecked("OptLabel", false)
			if lbl then lbl:SetVal("text", ToWS(o.label)) end
			local box = row:GetChildUnchecked("MarkBox", false)
			local tick = row:GetChildUnchecked("MarkOn", false)
			local p = row:GetPlacementPlain()
			if type(p) == "table" then
				p.posX, p.highPosX = 4, 4
				p.posY, p.highPosY = 4 + (i - 1) * rowH, 4 + (i - 1) * rowH
				p.sizeX, p.sizeY = width - 8, rowH
				row:SetPlacementPlain(p)
			end
			row:SetBackgroundColor({ r = 0, g = 0, b = 0, a = 0 })  -- pickable
			row:Show(true)
			self._realToStub[row] = stub
			dd.rows[i] = { widget = row, box = box, tick = tick, value = o.value }
		end
	end
	ddUpdateMarks(stub)
end

local function ddOpen(stub)
	local dd = stub.dd
	if not dd or not dd.popup or not dd.trigger then return end
	if openDropdown and openDropdown ~= stub then closeDropdown(openDropdown) end
	local rect = dd.trigger:GetRealRect()
	local px = (type(rect) == "table" and rect.x1) or 0
	local py = (type(rect) == "table" and rect.y2) or 0
	local pw, rowH = dd.width or 200, dd.rowH or 22
	local ph = math.max(1, #dd.options) * rowH + 8
	local pp = dd.popup:GetPlacementPlain()
	if type(pp) == "table" then
		pp.posX, pp.highPosX = px, px
		pp.posY, pp.highPosY = py, py
		pp.sizeX, pp.sizeY = pw, ph
		dd.popup:SetPlacementPlain(pp)
	end
	dd.popup:Show(true)
	openDropdown = stub
end

-- A Frame's size grip follows stub._noResize (Backend:SetFrameResizable): shown and
-- registered for the size drag, or hidden and unregistered for a window whose
-- content has one size. Safe to call again whenever the flag changes.
local function armSizeGrip(self, stub)
	local real = stub.real
	local grip = real and real:GetChildUnchecked("SizeGrip", false)
	if not grip then return end
	if stub._noResize then
		if stub._sizeGrip then
			self._dndHandles[stub._sizeGrip] = nil
			if dndDrag and dndDrag.source == stub._sizeGrip then dndDrag = nil end
			stub._sizeGrip:DNDUnregister()
			stub._sizeGrip = nil
		end
		grip:Show(false)
		return
	end
	grip:Show(true)
	if stub._sizeGrip then return end
	grip:SetBackgroundColor(WHITE)  -- the corner icon is a texture
	if grip:DNDRegisterGeneric(true) ~= nil then
		stub._sizeGrip = grip
		self._dndHandles[grip] = stub
	end
end

-- Composite widgets: after the real widget is cloned, find + cache the inner
-- engine widgets and register them in _realToStub so their reactions route back.
local function composeWidget(self, stub, real)
	if stub.type == "EditBox" or stub.type == "MultiLineEditBox" then
		-- A WidgetEditLine does not survive being a static child of a cloned panel, so
		-- clone it dynamically from the host's inner-edit template ("Edit" single-line,
		-- "MultiEdit" multiline) into this holder. Both holders carry an OkBtn (multiline
		-- Enter inserts a newline, so the value is committed by the button).
		local tplName = (stub.type == "MultiLineEditBox") and "MultiEdit" or "Edit"
		local editTpl = hostTemplate(self, tplName)
		if editTpl then
			local desc = editTpl:GetWidgetDesc()
			if desc then stub.edit = real:CreateChildByDesc(desc) end
			if stub.edit then stub.edit:Show(true) end
		end
		stub.okbtn = real:GetChildUnchecked("OkBtn", false)
		dbg(stub.type .. " compose: edit=" .. tostring(stub.edit ~= nil) .. " okbtn=" .. tostring(stub.okbtn ~= nil))
		if stub.edit then self._realToStub[stub.edit] = stub end
		if stub.okbtn then
			self._realToStub[stub.okbtn] = stub
			local multi = stub.type == "MultiLineEditBox"
			local cap = stub.okbtn:GetChildUnchecked("Caption", false)
			if cap then cap:SetVal("text", ToWS(multi and "Accept" or "ok")) end
			stub.okbtn:SetBackgroundColor(PICK_ONLY)
			-- single-line: appears on change; multiline: always visible (Enter = newline,
			-- so the only way to commit is the button).
			stub.okbtn:Show(multi and not (stub.guiWidget and stub.guiWidget._disableButton) or false)
		end

	elseif stub.type == "Slider" then
		-- Bar (DiscreteSlider) and Value (EditLine) are cloned directly, like EditBox.
		local function cloneInto(name)
			local tpl = hostTemplate(self, name)
			if not tpl then return nil end
			local d = tpl:GetWidgetDesc()
			local clone = d and real:CreateChildByDesc(d) or nil
			if clone then clone:Show(true) end
			return clone
		end
		stub.bar = cloneInto("Bar")
		stub.sval = cloneInto("Value")
		dbg("Slider compose: bar=" .. tostring(stub.bar ~= nil) .. " val=" .. tostring(stub.sval ~= nil))
		if stub.bar then self._realToStub[stub.bar] = stub end
		if stub.sval then
			self._realToStub[stub.sval] = stub
			-- boxed value field: the editline's BackLayer is the field plate texture
			stub.sval:SetBackgroundColor(WHITE)
		end
		-- static bottom-row min/max captions (survive the panel clone)
		stub.minlbl = real:GetChildUnchecked("MinLabel", false)
		stub.maxlbl = real:GetChildUnchecked("MaxLabel", false)
		-- re-apply buffered range + value now that the bar + captions exist
		if stub._smin ~= nil then Backend.SetSliderRange(Backend, stub, stub._smin, stub._smax, stub._sstep) end
		if stub._svalue ~= nil then Backend.SetSliderValue(Backend, stub, stub._svalue) end
		stub._barW = stub.w  -- width this bar was cloned at; RefreshSlider re-clones if it changes

	elseif stub.type == "Dropdown" then
		stub.dd = stub.dd or { options = {}, rows = {}, selected = {}, multi = false, width = 200, rowH = 22 }
		stub.dd.trigger = real:GetChildUnchecked("Trigger", false)
		if stub.dd.trigger then
			self._realToStub[stub.dd.trigger] = stub
			stub.dd.valueLbl = stub.dd.trigger:GetChildUnchecked("Value", false)
			stub.dd.trigger:SetBackgroundColor(PICK_ONLY)  -- field plate + arrow are textures
		end
		-- clone the popup into the host so it floats above the window
		local popupTpl = hostTemplate(self, "AceGUIDropPopup")
		local d = popupTpl and popupTpl:GetWidgetDesc()
		if d then stub.dd.popup = self._host:CreateChildByDesc(d) end
		if stub.dd.popup then
			stub.dd.popup:SetBackgroundColor(WHITE)  -- opaque: a list must not show what is under it
			parkPopup(stub.dd.popup)  -- hidden + off-screen until ddOpen positions it
		end
		dbg("Dropdown compose: trigger=" .. tostring(stub.dd.trigger ~= nil) .. " popup=" .. tostring(stub.dd.popup ~= nil))
		if #stub.dd.options > 0 then ddBuildRows(self, stub) end
		ddRenderValue(stub)

	elseif stub.type == "TabGroup" or stub.type == "TreeGroup" then
		-- tab/tree buttons may have been requested before the panel materialised
		if stub._tabsPending then local t = stub._tabsPending; stub._tabsPending = nil; Backend.SetTabs(Backend, stub, t) end

	elseif stub.type == "ColorPicker" then
		stub.swatch = real:GetChildUnchecked("Swatch", false)
		if stub._color then Backend.SetSwatchColor(Backend, stub, stub._color.r, stub._color.g, stub._color.b, stub._color.a) end

	elseif stub.type == "Frame" then
		-- A top-level popup (confirm / export) must float above the main dialog
		-- AND its scroll container (Priority 200) — the frame template is only
		-- Priority 4, so a plain popup renders UNDER the open dialog's scroll.
		if stub._topLevel then real:SetPriority(stub._topLevel) end
		local closeBtn = real:GetChildUnchecked("CloseBtn", false)
		if closeBtn then
			stub.closeBtn = closeBtn
			self._realToStub[closeBtn] = stub
			closeBtn:SetBackgroundColor(PICK_ONLY)  -- the red plate + cross are textures
		end
		-- Make the window draggable by its title bar: register the DragBar handle for
		-- drag-only DnD and map it back to this frame stub (moved in the DND_DRAG_TO event).
		local dragBar = real:GetChildUnchecked("DragBar", false)
		if dragBar then
			dragBar:SetBackgroundColor({ r = 0, g = 0, b = 0, a = 0 })  -- pickable, invisible
			if dragBar:DNDRegisterGeneric(true) ~= nil then
				stub._dragBar = dragBar
				self._dndHandles[dragBar] = stub
			end
		end
		-- Resize grip (bottom-right): drag-only DnD like the title bar; the DnD
		-- handlers branch move-vs-size on which handle was picked. Faintly tinted
		-- (SetBackgroundColor also makes the EmptyScalingLayer mouse-pickable).
		armSizeGrip(self, stub)
	end
end

-- free=true -> create a parentless widget via CreateWidgetByDesc (the stock
-- widgetfactory mechanism), to be PushBack'd into a scrollable container. Stock
-- never CreateChildByDesc's into a scrollable; it builds free widgets and pushes.
-- A WidgetScrollableContainer's native scrollbar only DRAGS when the container is a
-- STATIC form child (got via GetChildChecked), never a CreateChildByDesc clone. So
-- ScrollFrame draws from a small pool of static containers declared in the host and
-- positioned absolutely over the window (see absPos). Pool names declared here; the
-- host XDB must carry one WidgetScrollableContainer child per name.
local SCROLL_POOL = { "AceGUIScrollStatic", "AceGUIScrollStatic2", "AceGUIScrollStatic3" }
-- A static container is a sibling of the windows under the host, not a child of
-- its window, so it has to be layered by hand: just above its own window. In a
-- plain window that is the container's XDB priority; under a top-level Frame
-- (SetFrameTopLevel) that priority would leave the list BEHIND the window.
-- Set on every bind: the container is shared and keeps what its last user set.
local SCROLL_PRIORITY = 200
local function layerScroll(stub)
	if not (stub.real and stub._staticScroll) then return end
	local w = stub.guiWidget
	while w and w.parent do w = w.parent end
	local top = w and w.frame and w.frame._topLevel
	stub.real:SetPriority(top and (top + 1) or SCROLL_PRIORITY)
end
local function grabStaticScroll(self, stub)
	if not self._host then return nil end
	self._scrollUsed = self._scrollUsed or {}
	-- each theme has its own pool (the scrollbar is part of the static container);
	-- a theme without one shares the base pool
	local suffix = (self._theme ~= BASE_THEME) and ("_" .. self._theme) or ""
	for _, pool in ipairs(suffix ~= "" and { suffix, "" } or { "" }) do
		for _, base in ipairs(SCROLL_POOL) do
			local name = base .. pool
			if not self._scrollUsed[name] then
				local c = self._host:GetChildUnchecked(name, false)
				if c then self._scrollUsed[name] = stub; stub._poolName = name; return c end
			end
		end
	end
	-- Unconditional (not diag-gated): an exhausted pool degrades the page (no
	-- scroll), and that must be visible in mods.txt without scroll-diag enabled.
	self:Log("ScrollFrame: POOL EMPTY — no free static scroll container (of "
		.. #SCROLL_POOL .. ")")
	return nil
end

local function materialize(self, stub, parentWidget, free)
	if stub.real then return stub.real end
	if stub.type == "ScrollFrame" then
		local c = grabStaticScroll(self, stub)
		sdiag("bind " .. tostring(stub._poolName) .. " host=" .. tostring(self._host ~= nil)
			.. " got=" .. tostring(c ~= nil))
		if not c then sdiag("POOL EMPTY — no free container"); return nil end
		stub.real = c
		stub._staticScroll = true
		stub._scrollable = true  -- routes child PushBacks (SetParent) into this container
		self._realToStub[c] = stub
		-- Grab the scrollbar so CommitScroll can hide it when the content fits. The
		-- engine names a container's scrollbar by the HARDCODED internal name
		-- "__ScrollBar" (not the slot XDB's <Name> "VisBar" — that lookup returned
		-- nil). Show() on an internal widget is allowed; rename/reparent/destroy are not.
		stub._scrollBar = c:GetChildUnchecked("__ScrollBar", false)
		c:RemoveItems()            -- clear any rows left from a prior user
		applyPlacement(c, stub)            -- absolute position over the window slot
		layerScroll(stub)
		c:Show(stub.shown ~= false)
		dbg("ScrollFrame: bound static '" .. tostring(stub._poolName) .. "' apitype=" .. tostring(apitype(c)))
		return c
	end
	local parent = parentWidget or self._host
	if not parent then dbg("materialize " .. tostring(stub.type) .. ": NO PARENT"); return nil end
	local desc = templateDesc(self, stub.type)
	if not desc then dbg("materialize " .. tostring(stub.type) .. ": NO TEMPLATE (host child missing?)"); return nil end
	local real
	if free then
		real = (self._host or parent):CreateWidgetByDesc(desc)
	else
		real = parent:CreateChildByDesc(desc)
	end
	if not (real and real.IsValid and real:IsValid()) then
		dbg("materialize " .. tostring(stub.type) .. ": create FAILED (free=" .. tostring(free) .. ")")
		return nil
	end
	dbg("materialize " .. tostring(stub.type) .. ": OK")
	stub.real = real
	self._realToStub[real] = stub
	stub._apX, stub._apY, stub._apW, stub._apH = nil, nil, nil, nil  -- fresh real -> force first placement
	applyPlacement(real, stub)
	local bg = backgroundFor(self, stub.type)
	if bg then real:SetBackgroundColor(bg) end
	composeWidget(self, stub, real)
	-- flush buffered text (after compose, so EditBox's inner Edit exists)
	if stub.slots then
		for slot, text in pairs(stub.slots) do writeSlot(self, stub, slot, text) end
	end
	if stub.image ~= nil then self:SetImage(stub, stub.image) end  -- иконка CheckBox после flush
	real:Show(stub.shown ~= false)
	return real
end

----------------------------------------------------------------------- AceGUI backend API
local function resetStub(stub, wtype)
	AceCore.twipe(stub)
	stub.type, stub.x, stub.y, stub.shown, stub.slots = wtype, 0, 0, false, {}
	return stub
end

function Backend:Acquire(wtype)
	return resetStub({}, wtype)
end

function Backend:Bind(stub, guiWidget)
	if stub then stub.guiWidget = guiWidget end
end

function Backend:SetParent(stub, parentContent)
	-- parentContent is the parent's content frame == parent stub's real widget
	if parentContent and parentContent._scrollable and parentContent.real then
		-- WidgetScrollableContainer: materialize the child as a FREE widget, but do
		-- NOT PushBack it yet. The container reads an element's height AT PushBack
		-- and does not re-measure when the child later grows — so pushing an empty
		-- canvas (default 100px) then filling it to 760px left the scroll extent
		-- stuck at 100 (content clipped, nothing to scroll). Mirror the proven
		-- legacy form: build + size the child first, PushBack at final height. The
		-- push is deferred to CommitScroll (called once the content is laid out).
		materialize(self, stub, nil, true)  -- free widget (stock widgetfactory pattern)
		if stub.real then
			stub.real:Show(false)  -- hidden until committed (no flash at host 0,0)
			parentContent._pendingScroll = parentContent._pendingScroll or {}
			parentContent._pendingScroll[#parentContent._pendingScroll + 1] = stub
			stub._scrollParent = parentContent
			dbg("scroll child " .. tostring(stub.type) .. ": materialized free, pending commit")
		else
			dbg("scroll child " .. tostring(stub.type) .. ": materialize returned NIL")
		end
		return
	end
	-- A parent stub that failed to materialize (scroll pool empty, missing
	-- template) has .real == nil; falling through would hand the raw Lua table to
	-- materialize as "parentWidget" and hard-crash on parent:CreateChildByDesc.
	if type(parentContent) == "table" and parentContent.type and not parentContent.real then
		self:Log("SetParent: parent stub '" .. tostring(parentContent.type)
			.. "' has no real widget — child '" .. tostring(stub.type)
			.. "' left unmaterialized")
		return
	end
	local parentReal = parentContent and parentContent.real or parentContent
	materialize(self, stub, parentReal)
end

-- Commit deferred scroll children: PushBack each pending child at its FINAL size
-- (set by the layout pass before this runs), then recompute the scroll extent.
-- Idempotent per child (_pushed guard) so a re-layout doesn't double-push.
function Backend:CommitScroll(stub)
	if not (stub and stub.real) then return end
	local pend = stub._pendingScroll
	local totalH = 0
	if pend then
		for i = 1, #pend do
			local c = pend[i]
			if c.real and not c._pushed then
				-- A PushBack'd element's POSITION is owned by the container (T2B);
				-- only its size matters (like the legacy form's row panels). Zero
				-- the stub x/y first — a canvas recycled from the pool can carry a
				-- stale offset (e.g. 128 from a prior Fill placement), which would
				-- otherwise be applied ON TOP of the container's absolute position
				-- and shove the whole page to the right.
				c.x, c.y = 0, 0
				applyPlacement(c.real, c)        -- final w/h (layout set c.w, c.h)
				c.real:Show(true)
				-- Engine PushBack returns nothing and raises on an ineligible child
				-- (internal widget / form / already contained) — not catchable from
				-- Lua, so eligibility is guaranteed structurally instead: canvases
				-- are free widgets and the _pushed guard prevents a double push.
				-- _pushed is set AFTER the call, so an abort leaves the canvas
				-- un-marked and the next CommitScroll re-pushes it.
				stub.real:PushBack(c.real)
				c._pushed = stub
				sdiag("commit push " .. tostring(c.type) .. " w=" .. tostring(c.w)
					.. " h=" .. tostring(c.h))
			end
			totalH = totalH + (c.h or 0)
		end
	end
	local cnt = stub.real:GetElementCount()
	stub.real:ForceReposition()
	-- Hide the scrollbar when the content fits the viewport (no scroll possible) —
	-- a dead scrollbar over a short page reads as broken. Compare the pushed
	-- content height to the container's own height; deterministic, no dependence
	-- on the deferred reposition having run yet.
	local viewportH = stub.h or 0
	local needScroll = totalH > viewportH + 1
	if stub._scrollBar then stub._scrollBar:Show(needScroll) end
	sdiag("commit reposition elementCount=" .. tostring(cnt)
		.. " contentH=" .. tostring(totalH) .. " viewportH=" .. tostring(viewportH)
		.. " scrollbar=" .. tostring(needScroll) .. " bar=" .. tostring(stub._scrollBar ~= nil))
end

-- Recompute the native container's scroll extent after its children change (the
-- glide scrollbar reads it). Universe calls ForceReposition the same way. The
-- actual PushBack of deferred children is in CommitScroll; this only re-flows
-- already-pushed elements (harmless during the fill passes).
function Backend:ScrollReposition(stub, contentH, n)
	if not (stub and stub.real) then return end
	stub.real:ForceReposition()
end

-- Re-apply placement to every active static ScrollFrame container. Each recomputes
-- its ABSOLUTE host position from its ancestor chain (absPos), so this realigns them
-- after an ancestor (e.g. a window being dragged) moves — they live under the host,
-- not inside the window, so they don't follow it automatically.
function Backend:repositionScrolls()
	if not self._scrollUsed then return end
	local n = 0
	for _, s in pairs(self._scrollUsed) do
		if s and s.real and s._staticScroll then n = n + 1; applyPlacement(s.real, s) end
	end
	sdiag("repositionScrolls active=" .. tostring(n))
end

function Backend:SetPosition(stub, x, y)
	stub.x, stub.y = x, y
	if stub.real then applyPlacement(stub.real, stub) end
	if stub.type == "Frame" then self:repositionScrolls() end  -- move scroll containers with the window
end

-- Float a Frame above the plain windows and their scroll containers. `priority`
-- (default 9000) orders top-level windows among themselves: a window opened from
-- a top-level one asks for a higher number. Scroll containers already bound
-- inside the window move up with it.
local TOP_LEVEL = 9000
function Backend:SetFrameTopLevel(stub, priority)
	if not stub then return end
	stub._topLevel = priority or TOP_LEVEL
	if stub.real then stub.real:SetPriority(stub._topLevel) end
	if self._scrollUsed then
		for _, s in pairs(self._scrollUsed) do layerScroll(s) end
	end
end
function Backend:GetFrameTopLevel(stub) return stub and stub._topLevel or nil end

-- A Frame is resizable by its corner grip unless told otherwise: `on` = false
-- hides the grip (a window whose content has one size), true brings it back.
function Backend:SetFrameResizable(stub, on)
	if not stub then return end
	stub._noResize = (on == false) or nil
	if stub.real then armSizeGrip(self, stub) end
end

function Backend:SetSize(stub, w, h)
	if w then stub.w = w end
	if h then stub.h = h end
	if stub.real then applyPlacement(stub.real, stub) end
	-- Re-lay tab/tree entries only when the WIDTH actually changed: a horizontal
	-- strip's per-tab width is avail/n, the tree column is fixed — neither depends
	-- on height. layoutTabs re-applies placement to every entry via direct
	-- SetPlacementPlain (no no-op cache), so skipping height-only SetSize (the
	-- common case during a settle pass) avoids a big chunk of engine calls.
	if (stub.type == "TabGroup" or stub.type == "TreeGroup") and stub.tabs
		and stub.w ~= stub._lastTabW then self:layoutTabs(stub) end
end

function Backend:Show(stub, bool)
	stub.shown = bool and true or false
	-- A deferred scroll child stays engine-hidden until CommitScroll PushBacks it:
	-- AddChild/layout call Show(true) right after SetParent, which would otherwise
	-- cancel the materialize guard — an aborted page build then leaves the free
	-- canvas as a visible host-level panel at stale coordinates ("detached window").
	if stub._scrollParent and not stub._pushed then return end
	if stub.real then stub.real:Show(stub.shown) end
end

function Backend:SetText(stub, slot, text)
	stub.slots[slot] = text
	if stub.real then writeSlot(self, stub, slot, text) end
end

-- Иконка способности на чекбоксе (BigWigs check:SetImage). Показывает Icon-ребёнка
-- с текстурой и сдвигает Label вправо (posX 26->40); tex=nil -> прячет иконку и
-- возвращает Label на дефолт. Текстура — TextureId (spellLib.GetIcon).
function Backend:SetImage(stub, tex)
	if not stub then return end
	stub.image = tex
	local real = stub.real
	if not real then return end
	local icon  = real:GetChildUnchecked("Icon", false)
	local label = real:GetChildUnchecked("Label", false)
	if tex and icon then
		icon:SetBackgroundTexture(tex)
		icon:Show(true)
	elseif icon then
		icon:Show(false)
	end
	if label then
		local p = label:GetPlacementPlain()
		if type(p) == "table" then p.posX = (tex and 40 or 26); label:SetPlacementPlain(p) end
	end
end

----------------------------------------------------------------------- EditBox helpers
function Backend:GetText(stub)
	if stub and stub.edit then
		-- WidgetEditLine returns a plain string from GetString; WidgetEditBox (multiline)
		-- has no GetString, so read its WString via GetText and convert it down.
		local s = stub.type ~= "MultiLineEditBox" and stub.edit:GetString()
		if type(s) == "string" then return s end
		local ws = stub.edit:GetText()
		if ws then
			local plain = userMods.FromWString(ws)
			if type(plain) == "string" then return plain end
		end
	end
	return (stub and stub.slots and stub.slots.text) or ""
end
function Backend:SetFocus(stub) if stub and stub.edit then stub.edit:SetFocus(true) end end
function Backend:ClearFocus(stub) if stub and stub.edit then stub.edit:SetFocus(false) end end
function Backend:SetMaxLetters(stub, n) if stub and stub.edit and n and n > 0 then stub.edit:SetMaxSize(n) end end
function Backend:ShowOk(stub, show) if stub and stub.okbtn then stub.okbtn:Show(show and true or false) end end

----------------------------------------------------------------------- Slider helpers
local floor = math.floor
local function fmtNum(v) return string.format("%g", v) end
-- ElvUI sliders suffix every number ("%") when the range is a percentage.
local function fmtSliderNum(stub, v) return fmtNum(v) .. (stub._spct and "%" or "") end
-- Bottom-row min/max captions reflect the range (and percent suffix). Static
-- TextView children, so they may not exist until composeWidget grabs them.
local function renderSliderEnds(stub)
	if stub.minlbl then stub.minlbl:SetVal("text", ToWS(fmtSliderNum(stub, stub._smin or 0))) end
	if stub.maxlbl then stub.maxlbl:SetVal("text", ToWS(fmtSliderNum(stub, stub._smax or 100))) end
end

-- value<->pos mapping: stepsCount = round((max-min)/step); pos = round((v-min)/step)
function Backend:SetSliderRange(stub, min, max, step)
	if max <= min then max = min + 1 end
	if not step or step <= 0 then step = 1 end
	stub._smin, stub._smax, stub._sstep = min, max, step
	local steps = floor((max - min) / step + 0.5)
	if steps < 1 then steps = 1 end
	stub._ssteps = steps
	if stub.bar then stub.bar:SetStepsCount(steps) end
	renderSliderEnds(stub)
end
function Backend:SetSliderPercent(stub, on)
	stub._spct = on and true or nil
	renderSliderEnds(stub)
	if stub._svalue ~= nil then self:SetSliderValue(stub, stub._svalue) end
end
function Backend:SetSliderValue(stub, v)
	local min, max, step = stub._smin or 0, stub._smax or 100, stub._sstep or 1
	if v < min then v = min elseif v > max then v = max end
	stub._svalue = v
	if stub.bar then stub.bar:SetPos(floor((v - min) / step + 0.5)) end
	if stub.sval then stub.sval:SetText(ToWS(fmtSliderNum(stub, v))) end
end
function Backend:GetSliderValue(stub)
	local min, step = stub._smin or 0, stub._sstep or 1
	if stub and stub.bar then
		local p = stub.bar:GetPos()
		if type(p) == "number" then return min + p * step end
	end
	return (stub and stub._svalue) or min
end
-- A WidgetDiscreteSlider bakes its step + thumb hit-map from the bar width at CLONE
-- time. The bar is first cloned at compose, while the holder is still at its template
-- width; once the holder is stretched to full width the bar's right half is dead (you
-- can drag through it but can't re-grab the thumb parked there). Re-arming via
-- SetStepsCount alone doesn't recompute the grab hit-map — only a fresh clone does.
-- So when the holder's width changes, destroy the bar/value and re-clone them at the
-- new width. Called from the widget's OnWidthSet (post-layout, never mid-drag).
function Backend:RefreshSlider(stub)
	if not (stub and stub.real and stub.type == "Slider") then return end
	local w = stub.w or 200
	if stub._barW == w and stub.bar then return end  -- already cloned at this width
	local real = stub.real
	if stub.bar then self._realToStub[stub.bar] = nil; stub.bar:DestroyWidget(); stub.bar = nil end
	if stub.sval then self._realToStub[stub.sval] = nil; stub.sval:DestroyWidget(); stub.sval = nil end
	local function cloneInto(name)
		local tpl = hostTemplate(self, name)
		if not tpl then return nil end
		local d = tpl:GetWidgetDesc()
		local clone = d and real:CreateChildByDesc(d) or nil
		if clone then clone:Show(true) end
		return clone
	end
	stub.bar = cloneInto("Bar")
	stub.sval = cloneInto("Value")
	if stub.bar then self._realToStub[stub.bar] = stub end
	if stub.sval then
		self._realToStub[stub.sval] = stub
		stub.sval:SetBackgroundColor(WHITE)
	end
	if stub._ssteps and stub.bar then stub.bar:SetStepsCount(stub._ssteps) end
	if stub._svalue ~= nil then self:SetSliderValue(stub, stub._svalue) end
	stub._barW = w
end

----------------------------------------------------------------------- Dropdown helpers
function Backend:SetDropdownList(stub, list, order)
	local dd = stub.dd; if not dd then dd = { options = {}, rows = {}, selected = {}, multi = false, width = 200, rowH = 22 }; stub.dd = dd end
	dd.options = {}
	if type(list) == "table" then
		if type(order) == "table" then
			for _, k in ipairs(order) do dd.options[#dd.options + 1] = { value = k, label = tostring(list[k]) } end
		else
			for k, v in pairs(list) do dd.options[#dd.options + 1] = { value = k, label = tostring(v) } end
		end
	end
	if stub.real then ddBuildRows(self, stub); ddRenderValue(stub) end
end
function Backend:SetDropdownValue(stub, key)
	if stub.dd then stub.dd.value = key; ddRenderValue(stub) end
end
function Backend:GetDropdownValue(stub) return stub.dd and stub.dd.value end
function Backend:SetDropdownMulti(stub, multi)
	if stub.dd then stub.dd.multi = multi and true or false; ddUpdateMarks(stub); ddRenderValue(stub) end
end
function Backend:SetDropdownItem(stub, key, on)
	if stub.dd then stub.dd.selected[key] = on and true or nil; ddUpdateMarks(stub); ddRenderValue(stub) end
end
function Backend:CloseDropdown(stub) closeDropdown(stub) end
function Backend:SetDropdownText(stub, text)
	if stub.dd and stub.dd.valueLbl then stub.dd.valueLbl:SetVal("text", ToWS(text)) end
end

----------------------------------------------------------------------- ColorPicker
-- Tint the swatch to the current colour (buffered until the swatch materialises).
function Backend:SetSwatchColor(stub, r, g, b, a)
	stub._color = { r = r or 0, g = g or 0, b = b or 0, a = a == nil and 1 or a }
	if stub.swatch then stub.swatch:SetBackgroundColor(stub._color) end
end

function Backend:Destroy(stub)
	if self._tipOwner == stub then self:HideTip() end
	-- A live scroll pane can lose a single canvas. Detach it before
	-- destroying the free widget or recycling its stub in a different pane.
	local scroll = stub._scrollParent
	if scroll then
		if stub._pushed and scroll.real then scroll.real:Remove(stub.real) end
		local pending = scroll._pendingScroll
		for i = #pending, 1, -1 do
			if pending[i] == stub then table.remove(pending, i); break end
		end
	end
	if stub._escHandle then self:EscPop(stub._escHandle); stub._escHandle = nil end
	if stub._dragBar then  -- a draggable Frame: drop its DnD registration
		self._dndHandles[stub._dragBar] = nil
		stub._dragBar:DNDUnregister()
		if dndDrag and dndDrag.stub == stub then dndDrag = nil end
		stub._dragBar = nil
	end
	if stub._sizeGrip then  -- and its resize grip
		self._dndHandles[stub._sizeGrip] = nil
		stub._sizeGrip:DNDUnregister()
		if dndDrag and dndDrag.stub == stub then dndDrag = nil end
		stub._sizeGrip = nil
	end
	if stub._staticScroll then self:ReleaseScroll(stub) end
	-- A Dropdown's popup + option rows float under the host (not under the widget),
	-- and trigger/valueLbl are children of the about-to-be-destroyed real widget.
	-- Destroying the popup frees its rows engine-side, so just DROP the stale Lua refs:
	-- a reused stub must not have ddBuildRows DestroyWidget the already-freed rows
	-- ("Can't get Widget from lua stack"). Clear the open-dropdown latch too.
	if stub.dd then
		local dd = stub.dd
		if openDropdown == stub then openDropdown = nil end
		if dd.rows then
			for _, r in ipairs(dd.rows) do if r.widget then self._realToStub[r.widget] = nil end end
			dd.rows = {}
		end
		dd.rowList, dd.factory = nil, nil  -- pooled rows die with the popup below
		if dd.popup then self._realToStub[dd.popup] = nil; dd.popup:DestroyWidget(); dd.popup = nil end
		if dd.trigger then self._realToStub[dd.trigger] = nil end
		dd.trigger, dd.valueLbl = nil, nil
	end
	if stub.tabs then  -- tab buttons are children of the real widget; drop their routing
		for _, t in ipairs(stub.tabs) do if t.widget then self._realToStub[t.widget] = nil end end
		stub.tabs = nil
	end
	if stub.edit then self._realToStub[stub.edit] = nil end
	if stub.okbtn then self._realToStub[stub.okbtn] = nil end
	if stub.bar then self._realToStub[stub.bar] = nil end
	if stub.sval then self._realToStub[stub.sval] = nil end
	if stub.closeBtn then self._realToStub[stub.closeBtn] = nil end
	if stub.real then
		self._realToStub[stub.real] = nil
		stub.real:DestroyWidget()
	end
	-- Drop buffered values, selection maps and references to native children
	-- together. A pooled stub starts with exactly the same state as Acquire.
	resetStub(stub, stub.type)
end

-- True while a dropdown popup is open (one at a time). Handy for callers that must
-- avoid tearing down UI mid-interaction.
function Backend:IsPopupOpen() return openDropdown ~= nil end

-- Return a shared container without destroying a static host child.
function Backend:ReleaseScroll(stub)
	if not (stub and stub._staticScroll) then return end
	self:ParkScroll(stub)
	for _, child in ipairs(stub._pendingScroll or {}) do
		child._scrollParent = nil
	end
	stub._pendingScroll, stub._parked = nil, nil
	stub._staticScroll, stub._scrollable = nil, nil
end

-- Page cache: a hidden cached page must NOT hold a static scroll container (the
-- pool is only 3). Park returns the container to the pool but KEEPS the pushed
-- canvas alive (RemoveItems returns it to its owner, it is not destroyed) so its
-- controls survive; _pendingScroll/_staticScroll/_scrollable persist so Unpark can
-- re-push. Unpark grabs a fresh container and re-pushes the same canvas.
function Backend:ParkScroll(stub)
	if not (stub and stub._staticScroll) then return false end
	if stub._parked then return true end
	if stub.real then
		stub.real:RemoveItems()   -- canvas -> back to owner (alive)
		stub.real:Show(false)
		self._realToStub[stub.real] = nil
		sdiag("park free pool=" .. tostring(stub._poolName))
		if stub._poolName and self._scrollUsed then self._scrollUsed[stub._poolName] = nil end
	end
	stub.real = nil
	stub._poolName = nil
	stub._scrollBar, stub._sbW, stub._sbH = nil, nil, nil
	-- hide each parked canvas + mark un-pushed so Unpark's CommitScroll re-pushes it
	if stub._pendingScroll then
		for i = 1, #stub._pendingScroll do
			local c = stub._pendingScroll[i]
			c._pushed = nil
			if c.real then c.real:Show(false) end
		end
	end
	stub._parked = true
	return true
end

function Backend:UnparkScroll(stub)
	if not (stub and stub._staticScroll) then return false end
	if not stub._parked then return true end       -- not parked -> nothing to do
	local c = grabStaticScroll(self, stub)         -- pool empty -> false, caller rebuilds
	if not c then return false end
	stub.real = c
	stub._staticScroll = true
	stub._scrollable = true
	self._realToStub[c] = stub
	stub._scrollBar = c:GetChildUnchecked("__ScrollBar", false)
	c:RemoveItems()
	applyPlacement(c, stub)
	layerScroll(stub)
	c:Show(true)
	stub._parked = nil
	self:CommitScroll(stub)                        -- re-push the canvas (re-armed above)
	return true
end

----------------------------------------------------------------------- reaction routing
function Backend:OnReaction(kind, params)
	if not params or not params.widget then dbg("OnReaction: no params.widget"); return end
	local stub = self._realToStub[params.widget]
	dbg("OnReaction " .. tostring(kind) .. " stub=" .. tostring(stub ~= nil)
		.. " gui=" .. tostring(stub and stub.guiWidget ~= nil))
	local w = stub and stub.guiWidget
	if not w then return end
	if kind == "click" then
		w:Fire("OnClick")
	elseif kind == "checkbox" then
		w:Toggle()
	elseif kind == "slider" then
		local pos = params.widget:GetPos()
		if type(pos) == "number" then w:SetValue(pos); w:Fire("OnValueChanged", w:GetValue()) end
	elseif kind == "editbox_enter" then
		w:Fire("OnEnterPressed", w:GetText())
	elseif kind == "close" then
		w:Fire("OnClose")
	end
end

-- Root a top-level widget (one that is never AddChild'd) under the host form and
-- show it. Call after building a window: backend:Open(myRootContainer).
function Backend:Open(guiWidget)
	if not guiWidget or not guiWidget.frame then return end
	materialize(self, guiWidget.frame, self._host)
	if guiWidget.frame.real then guiWidget.frame.real:Show(true) end
	-- a Frame is Esc-closable: push a close callback (LIFO — Esc closes the topmost).
	-- Re-opening an already-open frame must not stack a second armed escape (the
	-- engine limit is 5 armed total), so drop the previous handle first.
	if guiWidget.type == "Frame" then
		if guiWidget.frame._escHandle then self:EscPop(guiWidget.frame._escHandle) end
		guiWidget.frame._escHandle = self:EscPush(function() guiWidget:Fire("OnClose") end)
	end
	if guiWidget.DoLayout then guiWidget:DoLayout() end
end

-- Register the reaction handlers that route engine clicks back into AceGUI fires.
-- Global named reaction handlers. ModernUI always registers reactions as global
-- named functions; closures may not be honoured for reactions on every build, so we
-- match the proven pattern. They close over the file-local Backend/dbg upvalues.
function AceGUIBackend_OnClick(p)
	dbg("raw click active=" .. tostring(p and p.active) .. " w=" .. tostring(p and p.widget ~= nil))
	if p and p.active then Backend:OnReaction("click", p) end
end
function AceGUIBackend_OnCheckbox(p)
	dbg("raw checkbox active=" .. tostring(p and p.active) .. " w=" .. tostring(p and p.widget ~= nil))
	if p and p.active then Backend:OnReaction("checkbox", p) end
end

-- EditBox: Enter / text-changed / Esc / confirm-button. The reactions fire on the
-- inner Edit (or OkBtn) widget, both registered in _realToStub -> stub.
local function editWidget(p)
	local stub = p and p.widget and Backend._realToStub[p.widget]
	return stub, stub and stub.guiWidget
end
function AceGUIBackend_OnEditEnter(p)
	local stub, w = editWidget(p)
	if not w then return end
	Backend:ShowOk(stub, false)
	w:Fire("OnEnterPressed", Backend:GetText(stub))
	Backend:ClearFocus(stub)  -- release the keyboard so WASD goes back to the game
end
function AceGUIBackend_OnEditChanged(p)
	local stub, w = editWidget(p)
	if not w then return end
	if not w._disableButton then Backend:ShowOk(stub, true) end
	w:Fire("OnTextChanged", Backend:GetText(stub))
end
function AceGUIBackend_OnEditOk(p)
	if not (p and p.active) then return end
	local stub, w = editWidget(p)
	if not w then return end
	Backend:ShowOk(stub, false)
	w:Fire("OnEnterPressed", Backend:GetText(stub))
	Backend:ClearFocus(stub)  -- release the keyboard so WASD goes back to the game
end
function AceGUIBackend_OnEditEsc(p)
	local stub = select(1, editWidget(p))
	if stub then Backend:ShowOk(stub, false); Backend:ClearFocus(stub) end
end

-- Slider: thumb drag (reactionChanged on the Bar) and typed value (Enter on Value).
function AceGUIBackend_OnSliderChanged(p)
	local stub, w = editWidget(p)
	if not w then return end
	local v = Backend:GetSliderValue(stub)
	stub._svalue = v
	if stub.sval then stub.sval:SetText(ToWS(fmtSliderNum(stub, v))) end
	w._value = v
	w:Fire("OnValueChanged", v)
end
function AceGUIBackend_OnSliderValEnter(p)
	local stub, w = editWidget(p)
	if not w then return end
	local s = p and p.widget and p.widget:GetString()
	-- accept a typed "%": pull the numeric part out before converting.
	local num = tonumber(s) or tonumber(tostring(s or ""):match("[-+]?%d*%.?%d+"))
	if not num then num = Backend:GetSliderValue(stub) end
	Backend:SetSliderValue(stub, num)
	w._value = Backend:GetSliderValue(stub)
	w:Fire("OnValueChanged", w._value)
end

-- Dropdown: trigger click toggles the popup; option click selects (single) or
-- toggles (multiselect, stays open).
function AceGUIBackend_OnDropdownLmb(p)
	if not (p and p.active) then return end
	local stub, w = editWidget(p)
	if not (w and stub.dd) then return end
	if openDropdown == stub then closeDropdown(stub) else ddOpen(stub) end
end
function AceGUIBackend_OnDropPick(p)
	if not (p and p.active) then return end
	local stub, w = editWidget(p)
	if not (w and stub.dd) then return end
	for _, r in ipairs(stub.dd.rows) do
		if r.widget == p.widget then
			if stub.dd.multi then
				local on = not stub.dd.selected[r.value]
				stub.dd.selected[r.value] = on or nil
				ddUpdateMarks(stub); ddRenderValue(stub)
				w:Fire("OnValueChanged", r.value, on)
			else
				stub.dd.value = r.value
				ddRenderValue(stub)
				closeDropdown(stub)
				w:Fire("OnValueChanged", r.value)
			end
			return
		end
	end
end

-- ColorPicker row clicked -> open its slider picker window.
function AceGUIBackend_OnColorClick(p)
	if not (p and p.active) then return end
	local _, w = editWidget(p)
	if w and w.OpenPicker then w:OpenPicker() end
end

-- Frame close button (X). Esc closes the topmost frame via the Esc stack.
function AceGUIBackend_OnFrameClose(p)
	if not (p and p.active) then return end
	local stub, w = editWidget(p)
	-- X-close doesn't go through escOnClose, so pop the window's Esc handle here or it
	-- leaks on the stack and a later Esc tries to close an already-closed window.
	if stub and stub._escHandle then Backend:EscPop(stub._escHandle); stub._escHandle = nil end
	if w then w:Fire("OnClose") end
end

-- Call once from the consumer's init (needs the engine; safe to call in-game only).
----------------------------------------------------------------------- TabGroup
-- Tab strip = one button per tab cloned into the TabGroup panel's top inset, laid out
-- equal-width and re-laid-out on resize; the selected one is tinted. Click routes to
-- the AceGUI widget's SelectTab (which releases content + fires OnGroupSelected).
local TREE_COL = 120  -- left column width for TreeGroup entries (content insets past it)
-- Lines a label wraps to at a given pixel width (~8px per glyph, 13px caption).
local function labelLines(text, widthPx)
	local cpl = math.floor((widthPx - 6) / 8)
	if cpl < 4 then cpl = 4 end
	local len = utf8len(tostring(text or ""))
	return (len <= cpl) and 1 or math.ceil(len / cpl)
end

----------------------------------------------------------------------- Hover tooltips
-- ElvUI-style hover tooltip: a floating box with the option's full name (gold —
-- useful when the on-screen label was ellipsised) and its desc (wrapping body).
-- The widget's SetTooltipText stores the text per stub; the controls carry a
-- reactionOnPointing="acegui_tip" that fires AceGUIBackend_OnTip on enter/leave.
function Backend:SetTooltip(stub, title, body)
	if not stub then return end
	stub._tipTitle = (title ~= nil and title ~= "") and tostring(title) or nil
	stub._tipBody  = (body  ~= nil and body  ~= "") and tostring(body)  or nil
end

-- Box size for a gold title row + wrapping body. Width = longest line clamped;
-- height = title (18) + wrapped body rows (15 each) + padding. ~8px/glyph.
local TIP_MAXW, TIP_MINW = 360, 140
local function tipMetrics(title, body)
	local function lineW(s) return utf8len(tostring(s or "")) * 8 + 16 end
	local w = lineW(title)
	if body then
		for chunk in string.gmatch(body .. "\n", "([^\n]*)\n") do
			local lw = lineW(chunk); if lw > w then w = lw end
		end
	end
	if w > TIP_MAXW then w = TIP_MAXW elseif w < TIP_MINW then w = TIP_MINW end
	local innerW = w - 16
	local titleH = (title and title ~= "") and 18 or 0
	local bodyRows = 0
	if body and body ~= "" then
		for chunk in string.gmatch(body .. "\n", "([^\n]*)\n") do
			bodyRows = bodyRows + ((chunk == "") and 1 or labelLines(chunk, innerW))
		end
	end
	local gap = (titleH > 0 and bodyRows > 0) and 2 or 0
	local bodyTop = 6 + titleH + gap            -- body row sits below the title (or at top)
	local h = bodyTop + bodyRows * 15 + 6
	if h < 28 then h = 28 end
	return w, h, bodyTop
end

-- Anchor near the cursor, flipped/clamped to stay on screen (cf. ModernUI's
-- clampTooltipOnScreen; realSize from common.GetPosConverterParams).
local function clampTip(x, y, w, h)
	local s = common.GetPosConverterParams()
	local vw = (type(s) == "table" and s.fullVirtualSizeX) or 1920
	local vh = (type(s) == "table" and s.fullVirtualSizeY) or 1080
	local rw = (type(s) == "table" and s.realSizeX) or vw
	local rh = (type(s) == "table" and s.realSizeY) or vh
	-- The pointing reaction reports the cursor in REAL pixels, but widget
	-- placement (WIDGET_ALIGN_LOW) is in VIRTUAL units — convert, else the box
	-- lands proportionally off-cursor on any window wider/taller than reference.
	local cx = (x or 0) * vw / (rw > 0 and rw or vw)
	local cy = (y or 0) * vh / (rh > 0 and rh or vh)
	local nx, ny = cx + 16, cy + 16
	if nx + w > vw - 4 then nx = cx - w - 16 end
	if ny + h > vh - 4 then ny = cy - h - 16 end
	if nx + w > vw - 4 then nx = vw - 4 - w end
	if ny + h > vh - 4 then ny = vh - 4 - h end
	if nx < 4 then nx = 4 end
	if ny < 4 then ny = 4 end
	return math.floor(nx), math.floor(ny)
end

function Backend:_ensureTip()
	if self._tip then return self._tip end
	if not self._host then return nil end
	local tpl = hostTemplate(self, "AceGUITooltip")
	local d = tpl and tpl:GetWidgetDesc()
	local panel = d and self._host:CreateChildByDesc(d) or nil
	if not panel then return nil end
	panel:SetBackgroundColor(WHITE)  -- opaque, like the dropdown list
	self._tip = {
		panel = panel,
		title = panel:GetChildUnchecked("Title", false),
		body  = panel:GetChildUnchecked("Body", false),
	}
	-- wrapText needs the body in multiline mode (engine quirk). The XDB template
	-- sets both; this is insurance in case its TextStyle flags didn't take, so
	-- long descs wrap instead of clipping. It runs once per tooltip creation (the
	-- card warns SetTextStyle rebuilds the text render). Client 18.0 removed
	-- SetMultiline/SetWrapText; SetTextStyle takes a partial table and keeps
	-- every field it is not given (like a placement).
	local body = self._tip.body
	if body then
		body:SetTextStyle({ multiline = true, wrapText = true })
	end
	return self._tip
end

function Backend:ShowTip(stub, x, y)
	local title = stub and stub._tipTitle
	local body  = stub and stub._tipBody
	if not (title or body) then return end
	local hasTitle = title ~= nil and title ~= ""
	local tip = self:_ensureTip()
	if not tip then return end
	if tip.title then
		tip.title:SetVal("text", ToWS(title or ""))
		tip.title:Show(hasTitle)   -- no empty gold line for desc-only (button) tips
	end
	if tip.body then tip.body:SetVal("text", ToWS(body or "")) end
	local w, h, bodyTop = tipMetrics(title, body)
	-- Anchor the body row at bodyTop (below the title, or at the top when there's
	-- no title) so a desc-only tip fills the box instead of being clipped to a
	-- squashed bottom strip.
	if tip.body then
		local bp = tip.body:GetPlacementPlain()
		if type(bp) == "table" then
			bp.posY, bp.highPosY = bodyTop, 6
			tip.body:SetPlacementPlain(bp)
		end
	end
	local nx, ny = clampTip(x, y, w, h)
	local p = tip.panel:GetPlacementPlain()
	if type(p) == "table" then
		p.posX, p.highPosX = nx, nx
		p.posY, p.highPosY = ny, ny
		p.sizeX, p.sizeY = w, h
		tip.panel:SetPlacementPlain(p)
	end
	self._tipOwner = stub
	tip.panel:Show(true)
end

function Backend:HideTip()
	self._tipOwner = nil
	if self._tip and self._tip.panel then self._tip.panel:Show(false) end
end

function AceGUIBackend_OnTip(p)
	local stub = p and p.widget and Backend._realToStub[p.widget]
	if p and p.active and stub then
		Backend:ShowTip(stub, p.x, p.y)
	else
		Backend:HideTip()
	end
end

function Backend:layoutTabs(stub)
	if not (stub and stub.tabs) then return end
	local n = #stub.tabs
	if n == 0 then return end
	stub._lastTabW = stub.w  -- the width this layout was computed for (SetSize skips no-width-change)
	if stub.type == "TreeGroup" then
		-- Vertical entry list down the left column. Long labels ("Восстановление и
		-- длительность") wrap to two lines; a fixed 22px row clipped the second, so
		-- size each row to its wrapped line count and stack with a running offset.
		local treeY = 4
		for _, t in ipairs(stub.tabs) do
			if t.widget then
				local p = t.widget:GetPlacementPlain()
				if type(p) == "table" then
					local lines = labelLines(t.text, TREE_COL)
					local h = (lines > 1) and (lines * 18 + 4) or 22
					p.posX, p.highPosX = 4, 4
					p.posY, p.highPosY = treeY, treeY
					p.sizeX, p.sizeY = TREE_COL, h
					treeY = treeY + h + 2
					t.widget:SetPlacementPlain(p)
				end
			end
		end
		self:highlightTabs(stub)
		return
	end
	-- Equal-width horizontal strip. Long tab labels ("Одиночные юниты") don't fit
	-- one line at the per-tab width, so grow the WHOLE strip to the tallest tab
	-- (uniform height, wrapped text centered) and push the content pane's top inset
	-- below it — the answer to "size the button height to its content".
	local avail = (stub.w or 400) - 8
	local tabW = math.floor(avail / n)
	local maxLines = 1
	for _, t in ipairs(stub.tabs) do
		local l = labelLines(t.text, tabW - 2)
		if l > maxLines then maxLines = l end
	end
	local stripH = (maxLines > 1) and (maxLines * 16 + 6) or 22
	-- The page starts below the strip: keep the AceGUI widget's top inset in sync
	-- so the content (a Fill child) repositions when the strip grows/shrinks.
	local gw = stub.guiWidget
	if gw and gw.contentInset then gw.contentInset.t = stripH + 6 end
	for i, t in ipairs(stub.tabs) do
		if t.widget then
			local p = t.widget:GetPlacementPlain()
			if type(p) == "table" then
				p.posX, p.highPosX = 4 + (i - 1) * tabW, 4 + (i - 1) * tabW
				p.posY, p.highPosY = 2, 2
				p.sizeX, p.sizeY = math.max(8, tabW - 2), stripH
				t.widget:SetPlacementPlain(p)
			end
		end
	end
	if gw and gw.DoLayout then gw:DoLayout() end  -- reflow content under the resized strip
	self:highlightTabs(stub)
end
function Backend:highlightTabs(stub)
	if not (stub and stub.tabs) then return end
	for _, t in ipairs(stub.tabs) do
		if t.widget then
			local sel = (t.value == stub._selectedTab)
			t.widget:SetBackgroundColor(sel and style(self).tabOn or style(self).tabOff)
		end
	end
end
function Backend:SetTabSelected(stub, value) stub._selectedTab = value; self:highlightTabs(stub) end
function Backend:SetTabs(stub, tabs)
	if not (stub and stub.real) then stub._tabsPending = tabs; return end
	local tpl = hostTemplate(self, "AceGUITab")
	local desc = tpl and tpl:GetWidgetDesc()
	if not desc then return end

	-- Pool the tab buttons through a WidgetFactory + DynamicList (like the dropdown
	-- option rows): reuse buttons across SetTabs calls, parking surplus off-screen
	-- instead of DestroyWidget+CreateChildByDesc every rebuild.
	if not stub.tabList then
		local panel = stub.real
		stub.tabFactory = AceGUI.WidgetFactory.new({
			create = function(d) return panel:CreateChildByDesc(d) end,
			destroy = function(w) self._realToStub[w] = nil; w:DestroyWidget() end,
			show = function(w, b)
				w:Show(b)
				if not b then
					-- park a pooled (hidden) tab button off-screen so it can't eat clicks
					local p = w:GetPlacementPlain()
					if type(p) == "table" then
						p.posX, p.highPosX, p.posY, p.highPosY = -8000, 0, -8000, 0
						w:SetPlacementPlain(p)
					end
				end
			end,
		})
		stub.tabFactory:RegisterTemplate({ name = "tab", desc = desc, limit = 128, cacheLimit = 32 })
		stub.tabList = AceGUI.DynamicList.new(stub.tabFactory, {
			onAdd = function(btn) self._realToStub[btn] = stub end,
			onRemove = function(btn) self._realToStub[btn] = nil end,
		})
	end

	local ids = {}
	for i = 1, #(tabs or {}) do ids[i] = i end
	stub.tabList:SetList(ids, "tab")          -- reuse/create buttons 1..N, pool the surplus

	stub.tabs = {}
	for i, t in ipairs(tabs or {}) do
		local btn = stub.tabList:Get(i)
		if btn then
			local cap = btn:GetChildUnchecked("Caption", false)
			if cap then cap:SetVal("text", ToWS(t.text or tostring(t.value))) end
			btn:Show(true)
			self._realToStub[btn] = stub
			stub.tabs[i] = { widget = btn, value = t.value, text = t.text }
		end
	end
	self:layoutTabs(stub)
end

function AceGUIBackend_OnTabClick(p)
	if not (p and p.active and p.widget) then return end
	local stub = Backend._realToStub[p.widget]
	if Backend._scrollDiag then
		Backend:Log("[tabclick] received stub=" .. tostring(stub ~= nil)
			.. " gui=" .. tostring(stub and stub.guiWidget ~= nil)
			.. " tabs=" .. tostring(stub and stub.tabs ~= nil))
	end
	if not (stub and stub.guiWidget and stub.tabs) then return end
	for _, t in ipairs(stub.tabs) do
		if t.widget == p.widget then stub.guiWidget:SelectTab(t.value); return end
	end
end

-- Window drag&drop: drag a Frame's title bar (DragBar handle) to move the window.
-- Cursor coords in the events are REAL (screen) px; the frame is positioned in
-- host-logical px, so convert by the frame's render scale (realWidth / logicalWidth).
-- dndDrag (active drag state) is declared up top so Backend:Destroy can clear it.
function AceGUIBackend_OnDndPick(p)
	if not (p and p.srcWidget) then return end
	local stub = Backend._dndHandles[p.srcWidget]
	if not (stub and stub.real) then return end  -- not one of our window handles
	local r = stub.real:GetRealRect()
	local scale = (type(r) == "table" and stub.w and stub.w > 0) and ((r.x2 - r.x1) / stub.w) or 2
	if not scale or scale == 0 then scale = 2 end
	dndDrag = { source = p.srcWidget, stub = stub, cx = p.posX or 0, cy = p.posY or 0, fx = stub.x or 0, fy = stub.y or 0, scale = scale,
		mode = (p.srcWidget == stub._sizeGrip) and "size" or "move",
		fw = stub.w or 0, fh = stub.h or 0, lw = stub.w or 0, lh = stub.h or 0 }
	p.srcWidget:DNDConfirmPickAttempt()
end
local SIZE_MIN_W, SIZE_MIN_H = 240, 180
local RESIZE_STEP = 16
local function ownsDrag(p)
	return dndDrag and p and p.srcWidget == dndDrag.source
		and Backend._dndHandles[p.srcWidget] == dndDrag.stub and dndDrag.stub.real
end
function AceGUIBackend_OnDndDragTo(p)
	if not ownsDrag(p) then return end
	local s = dndDrag.scale
	local dx = ((p.posX or 0) - dndDrag.cx) / s
	local dy = ((p.posY or 0) - dndDrag.cy) / s
	if dndDrag.mode == "size" then
		-- rubber-band the window panel only; content re-flows on drop (OnResizeStop)
		local nw = math.max(SIZE_MIN_W, math.floor(dndDrag.fw + dx + 0.5))
		local nh = math.max(SIZE_MIN_H, math.floor(dndDrag.fh + dy + 0.5))
		Backend:SetSize(dndDrag.stub, nw, nh)
		-- A consumer that can re-flow in place hears the drag as it goes
		-- (OnResize), one step of RESIZE_STEP px at a time: a re-flow walks the
		-- whole window, and drag events come once per mouse move.
		local gw = dndDrag.stub.guiWidget
		if gw and gw.events and gw.events.OnResize
			and (math.abs(nw - dndDrag.lw) >= RESIZE_STEP or math.abs(nh - dndDrag.lh) >= RESIZE_STEP) then
			dndDrag.lw, dndDrag.lh = nw, nh
			gw:SetWidth(nw); gw:SetHeight(nh)
			gw:Fire("OnResize", nw, nh)
		end
	else
		Backend:SetPosition(dndDrag.stub, dndDrag.fx + dx, dndDrag.fy + dy)
	end
end
function AceGUIBackend_OnDndDrop(p)
	if not ownsDrag(p) then return end
	local d = dndDrag
	dndDrag = nil
	d.source:DNDConfirmDropAttempt()
	-- a finished size-drag commits: let the consumer re-flow at the final size
	if d.mode == "size" and d.stub and d.stub.guiWidget and d.stub.guiWidget.Fire then
		-- The drag sized the panel behind the widget's back: tell the widget, or
		-- a DoLayout in the consumer's handler lays the children out at the size
		-- the window had before the drag.
		-- (Both read first: SetWidth re-applies the widget's OLD height.)
		local gw, w, h = d.stub.guiWidget, d.stub.w, d.stub.h
		if gw.SetWidth and gw.SetHeight then gw:SetWidth(w); gw:SetHeight(h) end
		gw:Fire("OnResizeStop", w, h)
	end
end
function AceGUIBackend_OnDndCancel() dndDrag = nil end

function Backend:RegisterReactions()
	if self._reactionsRegistered then return end
	self._reactionsRegistered = true
	common.RegisterReactionHandler(AceGUIBackend_OnClick, "acegui_button_click")
	common.RegisterReactionHandler(AceGUIBackend_OnCheckbox, "acegui_checkbox")
	common.RegisterReactionHandler(AceGUIBackend_OnEditEnter, "acegui_edit_enter")
	common.RegisterReactionHandler(AceGUIBackend_OnEditChanged, "acegui_edit_changed")
	common.RegisterReactionHandler(AceGUIBackend_OnEditEsc, "acegui_edit_esc")
	common.RegisterReactionHandler(AceGUIBackend_OnEditOk, "acegui_editok")
	common.RegisterReactionHandler(AceGUIBackend_OnSliderChanged, "acegui_slider_changed")
	common.RegisterReactionHandler(AceGUIBackend_OnSliderValEnter, "acegui_sliderval_enter")
	common.RegisterReactionHandler(AceGUIBackend_OnDropdownLmb, "acegui_dropdown_lmb")
	common.RegisterReactionHandler(AceGUIBackend_OnDropPick, "acegui_drop_pick")
	common.RegisterReactionHandler(AceGUIBackend_OnColorClick, "acegui_color_click")
	common.RegisterReactionHandler(AceGUIBackend_OnTip, "acegui_tip")
	common.RegisterReactionHandler(AceGUIBackend_OnTabClick, "acegui_tab_click")
	common.RegisterReactionHandler(AceGUIBackend_OnFrameClose, "acegui_frame_close")
	-- window drag&drop events (move a Frame by its title bar)
	common.RegisterEventHandler(AceGUIBackend_OnDndPick, "EVENT_DND_PICK_ATTEMPT")
	common.RegisterEventHandler(AceGUIBackend_OnDndDragTo, "EVENT_DND_DRAG_TO")
	common.RegisterEventHandler(AceGUIBackend_OnDndDrop, "EVENT_DND_DROP_ATTEMPT")
	common.RegisterEventHandler(AceGUIBackend_OnDndCancel, "EVENT_DND_DRAG_CANCELLED")
	dbg("reactions registered")
end

-- auto-install as the active backend (this file is only loaded in-game)
AceGUI:SetBackend(Backend)
AceGUI.AllodsBackend = Backend

-- Register the Esc-manager events at MODULE LOAD (not in RegisterReactions):
-- SCRIPT_ESCSEQUENCE_READY fires early, before the consumer calls RegisterReactions,
-- so a late registration misses it and Esc-close never arms.
common.RegisterEventHandler(escOnReady, "SCRIPT_ESCSEQUENCE_READY")
common.RegisterEventHandler(escOnClose, "SCRIPT_ESCSEQUENCE_CLOSE")
common.RegisterEventHandler(escOnError, "SCRIPT_ESCSEQUENCE_ERROR")

return Backend
