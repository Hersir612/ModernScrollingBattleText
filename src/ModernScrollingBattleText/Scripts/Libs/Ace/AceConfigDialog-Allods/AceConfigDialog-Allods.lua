--------------------------------------------------------------------------------
-- AceConfigDialog-Allods (rewritten — replaces upstream AceConfigDialog/AceGUI)
--
-- Renders an AceConfig options table into Allods XDB widgets. Because the actual
-- widget toolkit differs per consumer (ModernUI ships a rich UI.lua), the renderer
-- is provider-based: the consumer registers a widget provider implementing a small
-- interface, and this library walks the options tree, resolves get/set/func with
-- handler + inheritance (the Ace `info` table), and calls the provider to build and
-- wire each control. The traversal is fully testable headless with a mock provider;
-- only the provider binding is left for in-game work.
--
-- Provider interface (all methods optional; missing ones are skipped):
--   p:CreateWindow(appName, title, width, height)  -> root  (size = the per-app
--                                                    default from SetDefaultSize, nil if unset)
--   p:CreateGroup(parent, { name, inline, path })  -> container (inline box)
--   p:CreateTabGroup / p:CreateTreeGroup(parent, groups, onSelect, status) -> navigator
--                                                    (the selected entry's pane builds INTO
--                                                     it: onSelect(value, navWidget))
--   p:CreateDropdownGroup(parent, groups, onSelect, status) -> container
--                                                    (childGroups="select", and the "tab"/
--                                                     "tree" fallback when the dedicated
--                                                     navigators are missing. status.selected
--                                                     persists the pick across rebuilds.)
--   Optional page anatomy (all-or-nothing trio; without it navigators keep the
--   legacy flat flow):
--   p:CreateNavPane(parent) -> { pane, header, body } -- fixed loose-controls strip
--                                                     + navigator zone below
--   p:FinishNavPane(np)                               -- header measured -> body sized
--   p:CreateScrollPane(parent) -> canvas              -- LEAF page scroll viewport
--   p:FinishScrollPane(canvas)                        -- re-arm scroll extent
--   p:DumpPane(value, widget)                         -- diagnostics tree dump
--   Every Add* opts table also carries the option's `width` ("half"/"normal"/
--   "double"/"full"/multiplier number) and `customWidth` (absolute px, the ACH
--   width>5 convention); providers that lay out a flow honor them, the rest ignore.
--   p:AddToggle (parent, { name, desc, disabled, get, set })
--   p:AddRange  (parent, { name, desc, min, max, step, get, set })
--   p:AddSelect (parent, { name, desc, values, get, set })
--   p:AddInput  (parent, { name, desc, multiline, get, set })
--   p:AddColor  (parent, { name, hasAlpha, get, set })
--   p:AddExecute(parent, { name, desc, func })
--   p:AddLabel  (parent, text, kind)               -- kind = "header" | "description"
--   p:Finish(root)                                 -- layout + show
--   p:Close(appName, root)
--------------------------------------------------------------------------------

local MAJOR, MINOR = "AceConfigDialog-Allods", 2
local AceConfigDialog = LibStub:NewLibrary(MAJOR, MINOR)
if not AceConfigDialog then return end

local AceConfigRegistry = LibStub("AceConfigRegistry-3.0")
local AceCore = LibStub("AceCore-3.0")

local type, pairs, ipairs, tsort, tostring, tconcat = type, pairs, ipairs, table.sort, tostring, table.concat

-- Diagnostic log to the game log, gated on the backend's scroll-diag flag (turned
-- on by /mui ace). Used to trace nav deep-linking (SelectGroup) vs what each
-- navigator actually resolves, since that path can't be observed from chat.
local function acdDiag(msg)
	local AceGUI = LibStub("AceGUI-Allods", true)
	local be = AceGUI and AceGUI.AllodsBackend
	if be and be._scrollDiag and be.Log then be:Log("[acd] " .. tostring(msg)) end
end

AceConfigDialog.OpenFrames = AceConfigDialog.OpenFrames or {}
local frameOwners = {}
AceConfigDialog.DefaultSizes = AceConfigDialog.DefaultSizes or {}
-- Per-app navigation state (which sub-group a tab/tree/select selector last showed),
-- persisted ACROSS Close+Open. A value-set rebuild (debounced Close+Open) would
-- otherwise reset every selector to its first entry — yanking the control the user
-- just touched out from under them. Keyed by appName then options-path.
AceConfigDialog.NavState = AceConfigDialog.NavState or {}

-- Persistent status sub-table for one selector (identified by appName + path).
function AceConfigDialog:NavStatus(appName, key)
	local a = self.NavState[appName]
	if not a then a = {}; self.NavState[appName] = a end
	local s = a[key]
	if not s then s = {}; a[key] = s end
	return s
end

-- Pre-select a nav path (upstream's AceConfigDialog:SelectGroup): seed each
-- navigator's persisted selection so the next Open lands on key1 → key2 → …
-- (e.g. SelectGroup("ModernUI", "unitframes", "tab_single", "unit_player")).
-- A navigator at depth d is keyed by the join of the keys ABOVE it (the same
-- "\001"-joined options-path as pathKey), and its selected value is the next
-- key — so seed NavStatus(prefix).selected = key for each step. Keys must match
-- the options table's arg keys; an unknown key just falls back to the first entry.
function AceConfigDialog:SelectGroup(appName, ...)
	local prefix = ""
	for i = 1, select("#", ...) do
		local key = select(i, ...)
		if key == nil then break end
		key = tostring(key)
		self:NavStatus(appName, prefix).selected = key
		acdDiag("SelectGroup seed [" .. prefix .. "] = " .. key)
		prefix = (prefix == "") and key or (prefix .. "\001" .. key)
	end
end

----------------------------------------------------------------- widget provider
-- A no-op default so the library is usable before a real provider is bound.
local nullProvider = setmetatable({}, { __index = function() return function() end end })
AceConfigDialog.provider = AceConfigDialog.provider or nullProvider

function AceConfigDialog:SetWidgetProvider(provider)
	self.provider = provider or nullProvider
end

-- Per-app dialog size, mirroring upstream AceConfigDialog:SetDefaultSize. Session-
-- persistent: the AceGUI provider's resize grip writes the dragged size back here,
-- so every later Open re-renders at the user's size.
function AceConfigDialog:SetDefaultSize(appName, width, height)
	local s = self.DefaultSizes[appName] or {}
	s.width, s.height = tonumber(width), tonumber(height)
	self.DefaultSizes[appName] = s
end

function AceConfigDialog:GetDefaultSize(appName)
	local s = self.DefaultSizes[appName]
	if s then return s.width, s.height end
end

-- Refresh cached controls on page restore, or just dynamic button captions
-- while the user is interacting with a slider or a scrolled page.
local function refreshTree(w, kind)
	if not w then return end
	if w._acdReload and (not kind or w.type == kind) then w._acdReload() end
	if w.children then for i = 1, #w.children do refreshTree(w.children[i], kind) end end
end

function AceConfigDialog:RefreshButtons(appName)
	refreshTree(self.OpenFrames[appName], "Button")
end

-- Default provider: render the options tree through AceGUI-Allods widgets. Built
-- lazily because AceGUI-Allods loads after this file. The consumer must have set
-- the AceGUI host (backend:SetHost + RegisterReactions) for the form to appear.
local function makeAceGUIProvider(AceGUI)
	local be = AceGUI.AllodsBackend
	local P = {}
	local function add(parent, w) if parent and parent.AddChild then parent:AddChild(w) end end

	-- Upstream AceConfigDialog sizes a control from its `width` attribute against a
	-- 170px base unit; unsized controls get one unit, so several pack per Flow row
	-- (the ElvUI options look) instead of each filling its own line. `customWidth`
	-- is ACH's absolute-pixel form (width > 5). `defaultFull` opts a type out of
	-- the unit default (multiline inputs are useless at 170px).
	local WIDTH_UNIT = 170
	local function applyWidth(w, o, defaultFull)
		local px = tonumber(o.customWidth)
		if px and px > 0 then w:SetWidth(px) return end
		local width = o.width
		if width == "full" then w:SetFullWidth(true)
		elseif width == "double" then w:SetWidth(WIDTH_UNIT * 2)
		elseif width == "half" then w:SetWidth(WIDTH_UNIT / 2)
		-- fractional (0<n<=1) -> relative width (BigWigs packs flag checkboxes by
		-- fraction, e.g. 0.33 for a 3-per-row grid); >1 stays a unit multiplier.
		elseif type(width) == "number" and width > 0 and width <= 1 then w:SetRelativeWidth(width)
		elseif type(width) == "number" and width > 1 then w:SetWidth(WIDTH_UNIT * width)
		elseif width == "normal" or not defaultFull then w:SetWidth(WIDTH_UNIT)
		else w:SetFullWidth(true) end
	end

	-- Re-lay a window resized in place (the size grip, as it drags):
	-- children before the commit, so a scroll pane commits the height its canvas
	-- has AFTER the canvas re-wrapped at the new width.
	local function reflow(w)
		if w.DoLayout then w:DoLayout() end
		if w.children then for i = 1, #w.children do reflow(w.children[i]) end end
		if w.CommitScroll then w:CommitScroll() end
	end

	function P:CreateWindow(appName, title, width, height, at)
		local f = AceGUI:Create("Frame")
		f:SetTitle(tostring(title or appName)); f:SetStatusText("LibAce-Allods")
		f:SetWidth(width or 360); f:SetHeight(height or 420)
		-- Fixed window: the tree renders into a SCROLL viewport (below), so the
		-- frame height is owned by SetDefaultSize / the grip and must NOT regrow
		-- under content — that made the window creep on every AddChild and
		-- clobbered the vertical grip (only width seemed to stick).
		f.LayoutAutoHeight = false
		f:SetLayout("Fill")  -- the single scroll child fills the frame's content zone
		f:SetCallback("OnClose", function() AceConfigDialog:Close(appName) end)  -- X / Esc
		-- SizeGrip drag committed: remember the size and re-render at it. The toolkit
		-- has no size-change relayout cascade (declared sizes only), so a full
		-- re-open is the honest way to re-flow the rendered tree.
		-- While the grip drags, the tree re-flows in place at each step.
		f:SetCallback("OnResize", function(widget) reflow(widget) end)
		f:SetCallback("OnResizeStop", function(_, _, w, h)
			AceConfigDialog:SetDefaultSize(appName, w, h)
			AceConfigDialog:Open(appName)
		end)
		if be then be:Open(f) end
		-- Open hands a replacement window the position of the one it replaces.
		f:SetPosition(at and at[1] or 360, at and at[2] or 110)
		f.userdata._acdNav = { depth = 0, opening = true }
		return f
	end
	function P:CreateGroup(parent, o)
		local g = AceGUI:Create("InlineGroup")
		g:SetTitle(tostring(o.name or "")); g:SetFullWidth(true); g:SetHeight(60)
		g:SetLayout("Flow")  -- members pack per row like the page itself
		add(parent, g)
		return g
	end
	-- childGroups="select": a dropdown picks which sub-group is shown; its content is
	-- rebuilt below on each pick. Reuses the working Dropdown widget — no new XDB.
	-- groups = { { value=key, text=name }, ... };  onSelect(value, contentContainer).
	-- status (optional) persists the picked section across rebuilds (status.selected).
	function P:CreateDropdownGroup(parent, groups, onSelect, status)
		local outer = AceGUI:Create("SimpleGroup")
		outer:SetFullWidth(true); outer:SetLayout("List")
		add(parent, outer)

		local dd = AceGUI:Create("Dropdown")
		dd:SetFullWidth(true)
		local list, order = {}, {}
		for _, g in ipairs(groups) do list[g.value] = g.text; order[#order + 1] = g.value end
		dd:SetList(list, order)
		add(outer, dd)

		local content = AceGUI:Create("SimpleGroup")
		content:SetFullWidth(true); content:SetLayout("Flow")
		add(outer, content)

		local function show(value)
			if content.ReleaseChildren then content:ReleaseChildren() end
			if content.PauseLayout then content:PauseLayout() end  -- perf: one re-flow, not per-add
			if onSelect then onSelect(value, content) end
			if content.ResumeLayout then content:ResumeLayout() end
			if content.DoLayout then content:DoLayout() end
			if outer.DoLayout then outer:DoLayout() end
			if parent and parent.DoLayout then parent:DoLayout() end
		end
		dd:SetCallback("OnValueChanged", function(_, _, value)
			if status then status.selected = value end
			dd:SetValue(value); show(value)
		end)
		-- Restore the remembered section if it still exists, else fall back to the first.
		local initial = groups[1] and groups[1].value
		if status and status.selected then
			for _, g in ipairs(groups) do if g.value == status.selected then initial = status.selected break end end
		end
		if initial then dd:SetValue(initial); show(initial) end
		return outer
	end
	-- The ElvUI page anatomy, built by the renderer (renderGroupContents) from
	-- three provider pieces:
	--   * CreateScrollPane — a LEAF page: ScrollFrame + Flow CANVAS inside. The
	--     native WidgetScrollableContainer only stacks its PushBack'd children
	--     top-to-bottom, so multi-per-row packing happens one level down — the
	--     container scrolls a single SimpleGroup panel and the canvas Flow-lays
	--     the controls within it. Returns the canvas; FinishScrollPane re-arms
	--     the canvas + scroll extent after the content filled.
	--   * CreateNavPane — a NON-leaf page: fixed strip of the group's loose
	--     controls on top (header), the sub-navigator filling the rest (body).
	--     Loose controls never scroll away; only leaf pages scroll, so the one
	--     visible page needs one static scroll container.
	--   * CreateTabGroup / CreateTreeGroup — the navigators; the selected
	--     entry's pane builds INTO the navigator (onSelect(value, navWidget)).
	--
	-- Each window coalesces its own nested selections. During Open the
	-- final reflow belongs to Finish. A delayed recovery is scoped to this
	-- incarnation of the root, since native errors can bypass Lua cleanup.
	local function navStep(tg, fn)
		local root = tg
		while root.parent do root = root.parent end
		local nav = root.userdata._acdNav
		if not nav then nav = { depth = 0 }; root.userdata._acdNav = nav end
		if nav.depth == 0 and not nav.pending then
			nav.pending = true
			common.DelayedCall(1, function()
				nav.pending = nil
				if root.userdata._acdNav == nav and nav.depth ~= 0 then
					nav.depth, nav.opening = 0, nil
					reflow(root)
					if be and be.Log then
						be:Log("[ACD] page build ABORTED mid-cascade (engine error above) — nav recovered")
					end
					AceCore.Print("echo", "[ACD] page build failed (see mods.txt) — nav recovered")
				end
			end)
		end
		nav.depth = nav.depth + 1
		fn()
		nav.depth = nav.depth - 1
		if nav.depth == 0 and not nav.opening then reflow(root) end
	end
	function P:CreateScrollPane(parent)
		local sf = AceGUI:Create("ScrollFrame")
		sf:SetFullWidth(true)
		add(parent, sf)
		-- Static scroll pool exhausted: the ScrollFrame has no engine container
		-- (backend logged POOL EMPTY). Degrade to a flat page — content below the
		-- viewport clips, but the window, Esc and every control stay alive. Gated
		-- on `be`: only the Allods backend has engine-materialization semantics.
		if be and sf.frame and not sf.frame.real then
			AceGUI:Release(sf)
			if be.Log then be:Log("[ACD] scroll pool EMPTY — page rendered WITHOUT scroll") end
			local flat = AceGUI:Create("SimpleGroup")
			flat:SetFullWidth(true)
			flat:SetLayout("Flow")
			add(parent, flat)
			if flat.PauseLayout then flat:PauseLayout() end
			return flat  -- no _scrollHost -> FinishScrollPane skips the commit
		end
		local canvas = AceGUI:Create("SimpleGroup")
		canvas:SetFullWidth(true)
		canvas:SetLayout("Flow")
		sf:AddChild(canvas)
		canvas._scrollHost = sf
		-- Perf: every add() runs the canvas's Flow layout + a SetSize round-trip, so
		-- a page of N controls re-flows N times (O(N^2)). Pause until the page is
		-- built; FinishScrollPane resumes for the single real layout. (Big lever for
		-- the per-switch FPS drop on content-heavy pages.)
		if canvas.PauseLayout then canvas:PauseLayout() end
		return canvas
	end
	-- Size + commit the scroll canvas once its content is built. The native
	-- container reads an element's height at PushBack, so the canvas must reach
	-- its final size BEFORE it is pushed: set its width to the viewport, lay it
	-- out (Flow computes the real height; inline boxes also re-measure here),
	-- then CommitScroll PushBacks it at that height and re-flows the extent.
	function P:FinishScrollPane(canvas, deferLayout)
		canvas:ResumeLayout()
		-- Initial selection already ends in a top-down reflow. Only the
		-- standalone refresh callback needs to size and commit here.
		if deferLayout then return end
		local sf = canvas._scrollHost
		if sf ~= canvas.parent then sf = nil end  -- recycled canvas in a different group
		if sf then
			local cw = (sf:GetWidth() or 300) - 22  -- viewport minus the scrollbar
			if cw > 0 then canvas:SetWidth(cw) end
			-- SetWidth drops the "fill" mark; put it back, so that the Scroll
			-- layout stretches the canvas again when the window is resized.
			canvas:SetFullWidth(true)
		end
		if canvas.DoLayout then canvas:DoLayout() end   -- final height at viewport width
		if sf and sf.CommitScroll then sf:CommitScroll() end
	end
	function P:CreateNavPane(parent)
		local pane = AceGUI:Create("SimpleGroup")
		pane.LayoutAutoHeight = false   -- fills the parent's content zone
		pane:SetLayout("HeaderBody")
		add(parent, pane)
		local header = AceGUI:Create("SimpleGroup")
		header:SetFullWidth(true)
		header:SetLayout("Flow")
		pane:AddChild(header)
		header:PauseLayout()
		local body = AceGUI:Create("SimpleGroup")
		body.LayoutAutoHeight = false
		body:SetLayout("Fill")
		pane:AddChild(body)
		return { pane = pane, header = header, body = body }
	end
	-- After the loose controls filled the header: re-measure it and hand the
	-- remaining height to the body BEFORE the navigator builds there.
	function P:FinishNavPane(np)
		np.header:ResumeLayout()
		np.header:DoLayout()
		if np.pane.DoLayout then np.pane:DoLayout() end
	end
	-- With scroll diagnostics on, dump the laid-out widget tree of a pane to the
	-- game log: one line per widget with its declared geometry and width mode.
	-- This is the ground truth for "the page doesn't look right" reports — chat
	-- can't hold it and screenshots don't show declared sizes.
	function P:DumpPane(value, w)
		if not (be and be._scrollDiag and be.Log) then return end
		be:Log("layout dump: pane '" .. tostring(value) .. "'")
		local function dump(x, d)
			local label = x._title or x._label or x._text
			be:Log(string.format("%s%s%s x=%s y=%s w=%s h=%s%s",
				string.rep("  ", d), tostring(x.type),
				(label and label ~= "") and (" '" .. tostring(label) .. "'") or "",
				tostring(x._x), tostring(x._y), tostring(x._w), tostring(x._h),
				x.width and (" width=" .. tostring(x.width)) or ""))
			if x.children then
				for i = 1, #x.children do dump(x.children[i], d + 1) end
			end
		end
		dump(w, 0)
	end
	-- childGroups="tab": a real horizontal tab strip; the selected tab's pane
	-- builds into the TabGroup's content zone. status persists the tab across rebuilds.
	function P:CreateTabGroup(parent, groups, onSelect, status)
		local tg = AceGUI:Create("TabGroup")
		tg:SetFullWidth(true)
		add(parent, tg)
		local tabs = {}
		for _, g in ipairs(groups) do tabs[#tabs + 1] = { value = g.value, text = g.text } end
		tg:SetTabs(tabs)
		tg.LayoutAutoHeight = false
		tg:SetLayout("Fill")
		tg:SetCallback("OnGroupSelected", function(_, _, value)
			if status then status.selected = value end
			-- Coalesce the nested selection cascade into ONE settle: a deep build
			-- fires OnGroupSelected at each level, but only the OUTERMOST needs to
			-- relayout (top-down, once the whole path exists). Settling per level
			-- re-walked the tree + re-ForceReposition'd N times per click (FPS hit).
			navStep(tg, function() if onSelect then onSelect(value, tg) end end)
		end)
		-- Page cache restored this tab's prebuilt content: re-pull values + settle
		-- (no rebuild). Same settle-coalescing as OnGroupSelected.
		tg:SetCallback("OnGroupRestored", function(_, _, value)
			if status then status.selected = value end
			navStep(tg, function() refreshTree(tg) end)
		end)
		local initial = groups[1] and groups[1].value
		if status and status.selected then
			for _, g in ipairs(groups) do if g.value == status.selected then initial = status.selected break end end
		end
		if initial then tg:SelectTab(initial) end
		return tg
	end
	-- childGroups="tree": a vertical entry list on the left, the selected group's
	-- pane to its right (the category sidebar).
	function P:CreateTreeGroup(parent, groups, onSelect, status)
		local tg = AceGUI:Create("TreeGroup")
		tg:SetFullWidth(true)
		tg.LayoutAutoHeight = false  -- fills the window; content scrolls inside
		tg:SetLayout("Fill")         -- the single pane child fills the content zone
		add(parent, tg)
		local entries = {}
		for _, g in ipairs(groups) do entries[#entries + 1] = { value = g.value, text = g.text } end
		tg:SetTabs(entries)
		tg:SetCallback("OnGroupSelected", function(_, _, value)
			if status then status.selected = value end
			navStep(tg, function() if onSelect then onSelect(value, tg) end end)
		end)
		-- Page cache restored this tab's prebuilt content: re-pull values + settle
		-- (no rebuild). Same settle-coalescing as OnGroupSelected.
		tg:SetCallback("OnGroupRestored", function(_, _, value)
			if status then status.selected = value end
			navStep(tg, function() refreshTree(tg) end)
		end)
		local initial = groups[1] and groups[1].value
		if status and status.selected then
			for _, g in ipairs(groups) do if g.value == status.selected then initial = status.selected break end end
		end
		if initial then tg:SelectTab(initial) end
		return tg
	end
	function P:AddLabel(parent, text, kind)
		local l = AceGUI:Create(kind == "header" and "Heading" or "Label")
		l:SetText(tostring(text or "")); l:SetFullWidth(true); add(parent, l)
	end
	-- NOTE on desc: an earlier version rendered each option's desc as a dim text
	-- row under its control (no hover plumbing on XDB widgets). Unit-width flow
	-- packing retired that — a full-width text row under a 170px control breaks
	-- its row and doubles the page height. The desc still reaches the provider in
	-- every Add* opts table for a future tooltip-style surface.
	-- modal confirmation for opts with confirm=true/func/string (ACD calls this
	-- through wrapConfirm before committing set/func)
	function P:Confirm(text, onAccept)
		local f = AceGUI:Create("Frame")
		f:SetTitle("?"); f:SetStatusText("")
		f:SetWidth(320); f:SetHeight(150); f:SetLayout("List")
		f.LayoutAutoHeight = false
		local function close() AceGUI:Release(f) end
		f:SetCallback("OnClose", close)
		-- Open (materialize) the frame BEFORE adding children — a child added to
		-- an unmaterialized parent can't materialize and renders blank.
		if be then be:Open(f) end
		f:SetTopLevel()  -- float above the dialog's scroll container (Priority 200)
		f:SetPosition(430, 240)
		local l = AceGUI:Create("Label"); l:SetText(tostring(text or "")); l:SetFullWidth(true)
		f:AddChild(l)
		local yes = AceGUI:Create("Button"); yes:SetText("OK"); yes:SetFullWidth(true)
		local no = AceGUI:Create("Button"); no:SetText("Cancel"); no:SetFullWidth(true)
		yes:SetCallback("OnClick", function() close(); if onAccept then onAccept() end end)
		no:SetCallback("OnClick", close)
		f:AddChild(yes); f:AddChild(no)
		f:DoLayout()
	end
	-- A widget label can wrap to several lines (long RU strings). The text engine
	-- has no measure API, so estimate lines from the CHARACTER count at the
	-- control's declared width (~7px per glyph at fontsize 11) and grow the row to
	-- fit — else the second line is clipped by the fixed control height.
	-- Crucially count UTF-8 code points, not bytes: Cyrillic is 2 bytes/char, so
	-- #s doubled every RU label's length and wrapped it far too eagerly (a 130px
	-- toolbar button like "Что нового" — 10 chars / 19 bytes — wrongly became two
	-- lines and grew taller than its neighbours). Full/relative widths resolve at
	-- layout time; use the 360px page estimate for those.
	local LINE_H, BASE_H = 15, 9
	local function utf8len(s)
		local n = 0
		for i = 1, #s do
			local b = string.byte(s, i)
			if b < 128 or b >= 192 then n = n + 1 end  -- skip 0x80-0xBF continuation bytes
		end
		return n
	end
	local function fitHeight(w, text, base)
		local px = (w.width == nil) and (w:GetWidth() or 360) or 360
		local cpl = px / 7
		if cpl < 12 then cpl = 12 end
		local n = utf8len(tostring(text or ""))
		local lines = (n <= cpl) and 1 or math.ceil(n / cpl)
		if lines > 1 and w.SetHeight then w:SetHeight((base or 0) + lines * LINE_H + BASE_H) end
	end
	function P:AddToggle(parent, o)
		local cb = AceGUI:Create("CheckBox")
		cb:SetLabel(tostring(o.name or "")); applyWidth(cb, o); cb:SetTooltipText(o.name, o.desc)
		-- tri-state (BigWigs master): get() may return nil (partial); pass it through.
		if o.tristate and cb.SetTriState then cb:SetTriState(true) end
		if o.image and cb.SetImage then cb:SetImage(o.image) end   -- иконка способности (BigWigs)
		local function rd() if o.tristate then return o.get and o.get() else return o.get and o.get() and true or false end end
		cb:SetValue(rd()); cb:SetDisabled(o.disabled)
		cb:SetCallback("OnValueChanged", function(_, _, v) if o.set then o.set(v) end end)
		cb._acdReload = function() cb:SetValue(rd()) end
		fitHeight(cb, o.name, 0)
		add(parent, cb)
	end
	function P:AddRange(parent, o)
		local sl = AceGUI:Create("Slider")
		-- Any width works. (The long-running "slider dead on the right" saga was NOT
		-- the slider at all — a second window's host-level static ScrollFrame container was
		-- positioned over this window's right half and silently ate the clicks. Keep
		-- windows from overlapping a ScrollFrame's container.)
		sl:SetLabel(tostring(o.name or "")); applyWidth(sl, o); sl:SetTooltipText(o.name, o.desc)
		if o.isPercent and sl.SetIsPercent then sl:SetIsPercent(true) end
		sl:SetSliderValues(o.min or 0, o.max or 100, o.step or 1)
		sl:SetValue(o.get and o.get() or (o.min or 0)); sl:SetDisabled(o.disabled)
		sl:SetCallback("OnValueChanged", function(_, _, v) if o.set then o.set(v) end end)
		sl._acdReload = function() sl:SetValue(o.get and o.get() or (o.min or 0)) end
		add(parent, sl)
	end
	function P:AddSelect(parent, o)
		local dd = AceGUI:Create("Dropdown")
		dd:SetLabel(tostring(o.name or "")); applyWidth(dd, o); dd:SetDisabled(o.disabled); dd:SetTooltipText(o.name, o.desc)
		dd:SetList(o.values or {})
		if o.multi then
			dd:SetMultiselect(true)
			if o.get and type(o.values) == "table" then
				for k in pairs(o.values) do dd:SetItemValue(k, o.get(k) and true or false) end
			end
			dd:SetCallback("OnValueChanged", function(_, _, key, on) if o.set then o.set(key, on) end end)
		else
			if o.get then dd:SetValue(o.get()) end
			dd:SetCallback("OnValueChanged", function(_, _, key) if o.set then o.set(key) end end)
		end
		dd._acdReload = function()
			if o.multi then
				if o.get and type(o.values) == "table" then
					for k in pairs(o.values) do dd:SetItemValue(k, o.get(k) and true or false) end
				end
			elseif o.get then dd:SetValue(o.get()) end
		end
		add(parent, dd)
	end
	function P:AddInput(parent, o)
		local eb = AceGUI:Create(o.multiline and "MultiLineEditBox" or "EditBox")
		eb:SetLabel(tostring(o.name or "")); applyWidth(eb, o, o.multiline and true or false); eb:SetTooltipText(o.name, o.desc)
		-- Ace3: input.multiline may be true or a line count.
		if o.multiline and eb.SetNumLines then eb:SetNumLines(type(o.multiline) == "number" and o.multiline or 4) end
		eb:SetText(o.get and tostring(o.get() or "") or ""); eb:SetDisabled(o.disabled)
		eb:SetCallback("OnEnterPressed", function(_, _, text) if o.set then o.set(text) end end)
		eb._acdReload = function() eb:SetText(o.get and tostring(o.get() or "") or "") end
		add(parent, eb)
	end
	function P:AddColor(parent, o)
		local cp = AceGUI:Create("ColorPicker")
		cp:SetLabel(tostring(o.name or "")); applyWidth(cp, o); cp:SetDisabled(o.disabled); cp:SetTooltipText(o.name, o.desc)
		cp:SetHasAlpha(o.hasAlpha and true or false)
		if o.get then local r, g, b, a = o.get(); cp:SetColor(r, g, b, a) end
		cp:SetCallback("OnValueConfirmed", function(_, _, r, g, b, a) if o.set then o.set(r, g, b, a) end end)
		cp._acdReload = function() if o.get then local r, g, b, a = o.get(); cp:SetColor(r, g, b, a) end end
		add(parent, cp)
	end
	function P:AddExecute(parent, o)
		local btn = AceGUI:Create("Button")
		-- Buttons can't shrink their caption to fit (no text-measure API), and a
		-- 170px button clips most action labels. So an unsized execute spans the
		-- row (defaultFull); a button with an explicit width (e.g. a toolbar of
		-- narrow buttons) keeps it.
		-- Button tooltip (ElvUI style): the caption already shows the name, so the
		-- tooltip is the DESC only (no redundant gold title); fall back to the full
		-- name when there's no desc (still useful if the caption was clipped).
		btn:SetText(tostring(o.name or "")); applyWidth(btn, o, true); btn:SetDisabled(o.disabled); btn:SetTooltipText(nil, o.desc or o.name)
		btn:SetCallback("OnClick", function() if o.func then o.func() end end)
		if o.getName then
			btn._acdReload = function()
				local caption = tostring(o.getName() or "")
				if caption ~= btn._text then btn:SetText(caption) end
			end
		end
		fitHeight(btn, o.name, 6)
		add(parent, btn)
	end
	function P:Finish(root)
		local nav = root.userdata and root.userdata._acdNav
		if nav then nav.opening = nil end
		reflow(root)
	end
	function P:Close(appName, w, owner)
		if owner and owner.external then
			-- Preserve siblings added by the caller before or after Open.
			for i = #w.children, 1, -1 do
				local child = w.children[i]
				if child.userdata._acdOwner == owner or (owner.firstChild and i >= owner.firstChild) then
					AceGUI:Release(child)
				end
			end
			if w.DoLayout then w:DoLayout() end
			return
		end
		-- Pop the window's armed Esc entry BEFORE the risky release: engine
		-- errors in the release are not catchable from Lua, and a stranded
		-- armed slot accumulates toward the engine's 5-armed ZOMBIE ban.
		-- Backend:Destroy's own pop then no-ops (EscPop is idempotent).
		if be and be.EscPop and w.frame and w.frame._escHandle then
			be:EscPop(w.frame._escHandle); w.frame._escHandle = nil
		end
		AceGUI:Release(w)
	end
	return P
end

-- Resolve the active provider: an explicitly set one, else the AceGUI default.
function AceConfigDialog:GetProvider()
	if self.provider and self.provider ~= nullProvider then return self.provider end
	local AceGUI = LibStub("AceGUI-Allods", true)
	if AceGUI and AceGUI.AllodsBackend then
		self.provider = makeAceGUIProvider(AceGUI)
		return self.provider
	end
	return nullProvider
end

----------------------------------------------------------------- info resolution
local function resolveScalar(info, opt, field)
	local v = opt[field]
	if v == nil then v = info[field] end
	if type(v) == "function" then return v(info) end
	if type(v) == "string" then
		if field == "name" or field == "desc" then return v end
		local h = opt.handler or info.handler
		local m = h and h[v]
		if type(m) == "function" then return m(h, info) end
	end
	return v
end

local function makeGet(info, opt)
	return function(...)
		local g = opt.get or info.get
		local h = opt.handler or info.handler
		if type(g) == "function" then return g(info, ...) end
		if type(g) == "string" and h and type(h[g]) == "function" then return h[g](h, info, ...) end
		return nil
	end
end

local function makeSet(info, opt, appName)
	return function(...)
		local s = opt.set or info.set
		local h = opt.handler or info.handler
		if type(s) == "function" then s(info, ...)
		elseif type(s) == "string" and h and type(h[s]) == "function" then h[s](h, info, ...) end
		AceConfigRegistry:NotifyChange(appName)
		if info.refreshPage then info.refreshPage() end
	end
end

local function makeFunc(info, opt, appName)
	return function(...)
		local f = opt.func or info.func
		local h = opt.handler or info.handler
		if type(f) == "function" then f(info, ...)
		elseif type(f) == "string" and h and type(h[f]) == "function" then h[f](h, info, ...) end
		AceConfigRegistry:NotifyChange(appName)
	end
end

local function isHidden(info, opt)
	return resolveScalar(info, opt, "hidden") and true or false
end
local function isDisabled(info, opt)
	return resolveScalar(info, opt, "disabled") and true or false
end

local function childInfo(info, child, key)
	local n = info.depth or 0
	local ci = {
		depth = n + 1, options = info.options, appName = info.appName,
		uiType = "dialog", uiName = MAJOR, option = child, type = child.type,
		handler = child.handler or info.handler, get = child.get or info.get,
		set = child.set or info.set, func = child.func or info.func, arg = child.arg or info.arg,
	}
	for i = 1, n do ci[i] = info[i] end
	ci[n + 1] = key
	return ci
end

----------------------------------------------------------------- rendering
-- Stable identity for a group node within the options tree (its key path), so a
-- selector's remembered section survives a rebuild. Root => "".
local function pathKey(info)
	local n = info.depth or 0
	if n == 0 then return "" end
	local t = {}
	for i = 1, n do t[i] = tostring(info[i]) end
	return tconcat(t, "\001")
end

local function sortedKeys(args)
	local keys = {}
	for k in pairs(args) do keys[#keys + 1] = k end
	tsort(keys, function(a, b)
		local oa = args[a].order or 100
		local ob = args[b].order or 100
		if oa == ob then return tostring(a) < tostring(b) end
		return oa < ob
	end)
	return keys
end

local renderGroup          -- fwd
local renderGroupContents  -- fwd

-- Ace3 confirm: true -> confirmText or "name?", function(info) -> string | true
-- (-> confirmText/name) | false (no prompt), string -> that text.
local function confirmTextFor(info, child, name)
	local c = child.confirm
	if c == nil then return nil end
	if type(c) == "function" then
		local r = c(info)
		if r == false or r == nil then return nil end
		if type(r) == "string" then return r end
	elseif type(c) == "string" then
		return c
	elseif c ~= true then
		return nil
	end
	return child.confirmText or ((name or "?") .. "?")
end

-- Wrap a set/func closure with the provider's confirmation dialog. Providers
-- without :Confirm() (the minimal/select-nav ones) proceed unprompted.
local function wrapConfirm(p, info, child, name, fn)
	if child.confirm == nil or type(p.Confirm) ~= "function" then return fn end
	return function(...)
		local text = confirmTextFor(info, child, name)
		if not text then return fn(...) end
		local args = { ... }
		local n = select("#", ...)
		p:Confirm(text, function() fn(unpack(args, 1, n)) end)
	end
end

local function renderNode(p, parent, child, info, key, appName)
	local t = child.type
	local name = resolveScalar(info, child, "name")
	local desc = resolveScalar(info, child, "desc")
	local disabled = isDisabled(info, child)
	-- sizing hints for flow-capable providers ("half"/"normal"/"double"/"full"/
	-- multiplier in `width`, absolute px in `customWidth` — the ACH convention)
	local width = resolveScalar(info, child, "width")
	local customWidth = child.customWidth

	if t == "group" then
		local container = p:CreateGroup(parent, { name = name, inline = child.inline, path = info })
		-- Perf: pause the box's per-add Flow re-layout while filling it (same O(N^2)
		-- as the leaf canvas); the final pass below does the single real layout.
		if container and container.PauseLayout then container:PauseLayout() end
		renderGroupContents(p, container or parent, child, info, appName)
		-- final pass AFTER the group filled: a nested box grows after its parent
		-- placed it, and containers only re-read child heights on their own
		-- DoLayout — without this, box heights go stale bottom-up
		if container and container.ResumeLayout then container:ResumeLayout() end
		if container and container.DoLayout then container:DoLayout() end
	elseif t == "header" then
		p:AddLabel(parent, name or "", "header")
	elseif t == "description" then
		p:AddLabel(parent, name or "", "description")
	elseif t == "toggle" then
		p:AddToggle(parent, { name = name, desc = desc, disabled = disabled, width = width, customWidth = customWidth,
			tristate = child.tristate, image = child.image,
			get = makeGet(info, child),
			set = wrapConfirm(p, info, child, name, makeSet(info, child, appName)) })
	elseif t == "range" then
		p:AddRange(parent, { name = name, desc = desc, disabled = disabled, width = width, customWidth = customWidth,
			min = child.min, max = child.max, step = child.step,
			get = makeGet(info, child), set = wrapConfirm(p, info, child, name, makeSet(info, child, appName)) })
	elseif t == "select" then
		local values = child.values
		if type(values) == "function" then values = values(info) end
		p:AddSelect(parent, { name = name, desc = desc, disabled = disabled, values = values, width = width, customWidth = customWidth,
			get = makeGet(info, child), set = wrapConfirm(p, info, child, name, makeSet(info, child, appName)) })
	elseif t == "multiselect" then
		local values = child.values
		if type(values) == "function" then values = values(info) end
		p:AddSelect(parent, { name = name, desc = desc, disabled = disabled, values = values, multi = true, width = width, customWidth = customWidth,
			get = makeGet(info, child), set = wrapConfirm(p, info, child, name, makeSet(info, child, appName)) })
	elseif t == "input" then
		p:AddInput(parent, { name = name, desc = desc, disabled = disabled, multiline = child.multiline, width = width, customWidth = customWidth,
			get = makeGet(info, child), set = wrapConfirm(p, info, child, name, makeSet(info, child, appName)) })
	elseif t == "color" then
		p:AddColor(parent, { name = name, hasAlpha = child.hasAlpha, disabled = disabled, width = width, customWidth = customWidth,
			get = makeGet(info, child), set = wrapConfirm(p, info, child, name, makeSet(info, child, appName)) })
	elseif t == "keybinding" then
		p:AddInput(parent, { name = name, desc = desc, disabled = disabled, width = width, customWidth = customWidth,
			get = makeGet(info, child), set = wrapConfirm(p, info, child, name, makeSet(info, child, appName)) })
	elseif t == "execute" then
		p:AddExecute(parent, { name = name, desc = desc, disabled = disabled, width = width, customWidth = customWidth,
			getName = type(child.name) == "function" and function() return child.name(info) end,
			func = wrapConfirm(p, info, child, name, makeFunc(info, child, appName)) })
	end
end

function renderGroup(p, parent, options, info, appName, skipGroups, keys)
	for _, key in ipairs(keys or sortedKeys(options.args)) do
		local child = options.args[key]
		local ci = not (skipGroups and child.type == "group") and childInfo(info, child, key)
		if ci and not isHidden(ci, child) then
			-- Opt in for controls that reveal other fields on a scroll page.
			-- Wait until the control has finished dispatching its own callback.
			if child.refreshPage and parent and parent.userdata and parent.ReleaseChildren
				and p.FinishScrollPane and common and common.DelayedCall then
				ci.refreshPage = function()
					if parent.userdata.pendingRefresh then return end
					-- Release clears userdata even when a pooled canvas is reused.
					local token = {}
					parent.userdata.pendingRefresh = token
					common.DelayedCall(1, function()
						if parent.userdata.pendingRefresh ~= token then return end
						parent.userdata.pendingRefresh = nil
						if parent.PauseLayout then parent:PauseLayout() end
						parent:ReleaseChildren()
						renderGroup(p, parent, options, info, appName, skipGroups)
						p:FinishScrollPane(parent)
					end)
				end
			end
			renderNode(p, parent, child, ci, key, appName)
		end
	end
end

-- Sort once per build. Only resolve navigable children here. A selection
-- builds its own page afresh so dynamic visibility and order stay live.
function renderGroupContents(p, host, group, info, appName, scrollLeaf)
	local keys = sortedKeys(group.args)
	local cg = group.childGroups
	local navigable = cg == "select" or cg == "tab" or cg == "tree"
	local nav, byKey
	if navigable then
		for _, key in ipairs(keys) do
			local child = group.args[key]
			if child.type == "group" then
				local ci = childInfo(info, child, key)
				if not isHidden(ci, child) then
					if not nav then nav, byKey = {}, {} end
					nav[#nav + 1] = { value = key, text = resolveScalar(ci, child, "name") or tostring(key) }
					byKey[key] = ci
				end
			end
		end
	end
	if not nav then
		local canvas = scrollLeaf and p:CreateScrollPane(host)
		renderGroup(p, canvas or host, group, info, appName, navigable, keys)
		if canvas and p.FinishScrollPane then p:FinishScrollPane(canvas, true) end
		return
	end
	-- Dedicated tab/tree visuals when the provider has them; "select" (and the
	-- fallback when it doesn't) is the inline dropdown selector.
	local make = (cg == "tab" and p.CreateTabGroup)
		or (cg == "tree" and p.CreateTreeGroup)
		or p.CreateDropdownGroup
	local paged = (make == p.CreateTabGroup or make == p.CreateTreeGroup)
		and p.CreateNavPane and p.CreateScrollPane and true or false
	local looseHost, navHost = host, host
	local np
	if paged then
		np = p:CreateNavPane(host)
		if np then looseHost, navHost = np.header, np.body end
	end
	renderGroup(p, looseHost, group, info, appName, true, keys)
	if np and p.FinishNavPane then p:FinishNavPane(np) end
	local path = pathKey(info)
	if np and p.DumpPane then p:DumpPane("(loose strip @ " .. path .. ")", np.header) end
	local function onSelect(value, container)
		local ci = byKey[value]
		if not ci then return end
		renderGroupContents(p, container, ci.option, ci, appName, paged)
		if paged and p.DumpPane then p:DumpPane(value, container) end
	end
	local status = AceConfigDialog:NavStatus(appName, path)
	local gui = LibStub("AceGUI-Allods", true)
	if gui and gui.AllodsBackend and gui.AllodsBackend._scrollDiag then
		local labels = {}
		for _, e in ipairs(nav) do labels[#labels + 1] = tostring(e.value) end
		acdDiag("nav [" .. path .. "] selected=" .. tostring(status.selected)
			.. " of {" .. tconcat(labels, ",") .. "}")
	end
	make(p, navHost, nav, onSelect, status)
end

----------------------------------------------------------------- public
function AceConfigDialog:Open(appName, container)
	local getter = AceConfigRegistry:GetOptionsTable(appName)
	if not getter then
		AceCore.Print("echo", ("AceConfigDialog: no options registered for %q."):format(tostring(appName)))
		return
	end
	local options = getter("dialog", MAJOR)
	if type(options) ~= "table" then return end

	local p = self:GetProvider()
	local title = resolveScalar({ options = options }, options, "name") or appName
	-- Re-opening an already-open dialog must REPLACE it, not stack a second window over
	-- the first — the old one stays full-rect pickable and silently eats clicks.
	-- The replacement stands where the replaced window stood: a re-open (a resize,
	-- a consumer re-rendering after a setting changed) must not throw a window
	-- the user had dragged back to the default spot.
	local old, at = self.OpenFrames[appName]
	if old then
		local stub = old.frame
		if not container and stub and stub.x then at = { stub.x, stub.y } end
		self:Close(appName)
	end
	local width, height = self:GetDefaultSize(appName)
	local root = container or p:CreateWindow(appName, title, width, height, at)
	-- Register the frame BEFORE the risky render: an engine error mid-build is
	-- not catchable, and an unregistered half-built window could be neither
	-- Esc-closed nor replaced by the next Open (Close no-ops on OpenFrames).
	self.OpenFrames[appName] = root
	if root then
		frameOwners[appName] = { provider = p, external = container ~= nil,
			firstChild = container and container.children and (#container.children + 1) }
	end

	local info = {
		depth = 0, options = options, appName = appName, uiType = "dialog", uiName = MAJOR,
		handler = options.handler, get = options.get, set = options.set, func = options.func, arg = options.arg,
	}
	renderGroupContents(p, root, options, info, appName)
	local owner = frameOwners[appName]
	if owner and owner.firstChild then
		for i = owner.firstChild, #root.children do
			local data = root.children[i].userdata
			if data then data._acdOwner = owner end
		end
		owner.firstChild = nil
	end
	p:Finish(root)
	return root
end

function AceConfigDialog:Close(appName)
	local root = self.OpenFrames[appName]
	if root then
		-- Clear the entry BEFORE the provider runs: if the release throws, a stale
		-- entry would make every later Open() re-dial the dead window first (and a
		-- re-entrant Close from the OnClose cascade is a no-op this way).
		self.OpenFrames[appName] = nil
		local owner = frameOwners[appName]
		frameOwners[appName] = nil
		local provider = owner and owner.provider or self:GetProvider()
		provider:Close(appName, root, owner)
	end
end

-- NOTE on live refresh: an earlier version rebuilt the whole open window (Close+Open)
-- on every ConfigTableChange so that dynamic disabled/hidden/values would update live.
-- On Allods that tear-down-and-recreate, even debounced, kept destroying widgets the
-- user was actively touching — a dragged slider went dead, an open dropdown or color
-- picker closed itself. The collateral outweighs the benefit, so the window no longer
-- auto-rebuilds: each control already reflects its own value, and dependent states
-- refresh the next time the window is opened. If an addon ever needs live dependent
-- refresh, do it surgically (re-apply get()/disabled per existing widget) rather than
-- a full Close+Open — never tear down widgets out from under an interaction.

return AceConfigDialog
