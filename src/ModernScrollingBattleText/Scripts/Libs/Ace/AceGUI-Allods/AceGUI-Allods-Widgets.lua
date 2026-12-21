--------------------------------------------------------------------------------
-- AceGUI-Allods :: widget set
--
-- The essential widgets, registered against the core engine. Each constructor
-- acquires a frame from the backend (nil-safe — works headless for tests) and
-- exposes the familiar AceGUI methods. Interactive widgets fire callbacks
-- (OnClick / OnValueChanged / OnEnterPressed / OnGroupSelected) which the backend
-- triggers from real reactions; tests trigger them directly.
--------------------------------------------------------------------------------

local AceGUI = LibStub("AceGUI-Allods")
if not AceGUI then return end

local tostring = tostring

local function be() return AceGUI:GetBackend() end
local function acquire(t) local b = be(); return b and b:Acquire(t) or nil end
local function setText(frame, slot, text) local b = be(); if b then b:SetText(frame, slot, text) end end

--==============================================================================
-- Page cache (TabGroup/TreeGroup): keep each visited page's built controls alive
-- (hidden) instead of releasing + rebuilding them on every navigation switch —
-- the rebuild's CreateChildByDesc/DestroyWidget per control is the main remaining
-- per-switch cost. A hidden page must not hold a pooled scroll container (only 3
-- exist), so ScrollFrames in a parked page free their container (Park) and re-grab
-- one on restore (Unpark) while their canvas + controls stay alive.
--==============================================================================
-- Recurse a parked/restored page subtree, parking/unparking ScrollFrames within.
local function parkScrolls(w)
	if not w then return end
	if w.Park then w:Park() end
	if w.children then for i = 1, #w.children do parkScrolls(w.children[i]) end end
end
local function unparkScrolls(w)
	if not w then return true end
	local ok = true
	if w.Unpark then ok = (w:Unpark() ~= false) end
	if w.children then for i = 1, #w.children do if not unparkScrolls(w.children[i]) then ok = false end end end
	return ok
end

-- Shared SelectTab body for TabGroup/TreeGroup. On a cache hit it restores the
-- page (unpark scrolls + show) and fires OnGroupRestored (the consumer refreshes
-- values from get()); on a miss it fires OnGroupSelected (consumer builds) and
-- stashes the result. Falls back to the old release+rebuild path when caching is
-- off or a restore can't re-acquire a scroll container.
local function pagedSelect(w, value)
	local b = be(); if b and b.SetTabSelected then b:SetTabSelected(w.frame, value) end
	local sd = b and b._scrollDiag
	local entryActive = w._activePage
	local function diag(tag)
		if sd then b:Log("[page] sel=" .. tostring(value) .. " from=" .. tostring(entryActive)
			.. " -> " .. tag) end
	end
	-- Re-clicking the ALREADY-active tab is the user's "this page is stuck / shows
	-- the wrong content" gesture. The old code early-returned (a no-op), so a cache
	-- desync — active page recorded but a different page's content on screen — could
	-- never be cleared by clicking. Instead drop the cached page and rebuild it
	-- fresh: a per-tab "reload" that self-heals any desync. Only paid on an explicit
	-- re-click; a correctly-shown page just rebuilds identically.
	local reselect = (value == w._activePage)
	w._selected = value
	if not AceGUI.PageCacheEnabled then
		w:ReleaseChildren(); w._selected = value; w:Fire("OnGroupSelected", value); diag("nocache"); return
	end
	w._pages = w._pages or {}
	if reselect and w._pages[value] then
		for i = #w.children, 1, -1 do AceGUI:Release(w.children[i]); w.children[i] = nil end
		w._pages[value] = nil
		w._activePage = nil
		diag("hard-refresh")
	end
	-- park the currently-shown page (keep its children alive in _pages). Hiding the
	-- top widget hides its in-window subtree; parkScrolls separately frees any
	-- host-level scroll containers within (and hides their canvas).
	local prev = w._activePage
	if prev ~= nil and prev ~= value and w._pages[prev] then
		w._pages[prev].children = w.children
		for i = 1, #w.children do local c = w.children[i]; parkScrolls(c); if c.Hide then c:Hide() end end
	else
		-- Not caching the current children under prev (prev == value/nil, or no cache
		-- entry for prev): RELEASE them so their pooled static scroll containers are
		-- freed. The w.children = {} below would otherwise orphan a leaf ScrollFrame
		-- that still holds a container — a leak that exhausts the 3-slot scroll pool,
		-- after which every rebuild gets no viewport and renders blank.
		for i = #w.children, 1, -1 do AceGUI:Release(w.children[i]); w.children[i] = nil end
	end
	w.children = {}
	-- cache hit?
	local pg = w._pages[value]
	if pg and pg.children and #pg.children > 0 then
		w.children = pg.children
		local ok = true
		for i = 1, #w.children do if not unparkScrolls(w.children[i]) then ok = false end end
		if ok then
			for i = 1, #w.children do local c = w.children[i]; if c.Show then c:Show() end end
			w._activePage = value
			w:Fire("OnGroupRestored", value)
			diag("restore-hit")
			return
		end
		-- restore failed (pool exhausted): drop this entry, rebuild fresh
		for i = #w.children, 1, -1 do AceGUI:Release(w.children[i]); w.children[i] = nil end
		w._pages[value] = nil
		diag("restore-FAIL")
	end
	-- cache miss: build fresh and stash
	w.children = {}
	w._activePage = value
	w._pages[value] = { children = w.children }
	w:Fire("OnGroupSelected", value)
	w._pages[value].children = w.children
	diag("build")
end

-- Release the visible page AND every cached page (window close / parent rebuild).
local function releaseAllPages(w)
	if w._pages then
		for v, pg in pairs(w._pages) do
			if pg.children and v ~= w._activePage then
				for i = #pg.children, 1, -1 do AceGUI:Release(pg.children[i]); pg.children[i] = nil end
			end
		end
		w._pages = nil
	end
	w._activePage = nil
	for i = #w.children, 1, -1 do local c = w.children[i]; w.children[i] = nil; AceGUI:Release(c) end
end

--==============================================================================
-- Simple widgets
--==============================================================================

AceGUI:RegisterWidgetType("Label", function()
	local w = { frame = acquire("Label"), _w = 200, _h = 18 }
	function w:OnAcquire() self:SetText("") self:SetWidth(self._w or 200) end
	function w:SetText(text) setText(self.frame, "text", text); self._text = text end
	function w:SetColor(r, g, b) self._color = { r, g, b } end
	function w:SetFontObject() end
	return AceGUI:RegisterAsWidget(w)
end)

AceGUI:RegisterWidgetType("Heading", function()
	local w = { frame = acquire("Heading"), _w = 200, _h = 24 }
	function w:OnAcquire() self:SetText("") self:SetFullWidth(true) end
	function w:SetText(text) setText(self.frame, "text", text); self._text = text end
	return AceGUI:RegisterAsWidget(w)
end)

AceGUI:RegisterWidgetType("Button", function()
	local w = { frame = acquire("Button"), _w = 120, _h = 26 }
	function w:OnAcquire()
		self:SetText("")
		self:SetDisabled(false)
	end
	function w:SetText(text) setText(self.frame, "text", text); self._text = text end
	function w:SetDisabled(d) self._disabled = d and true or false end
	-- backend reaction -> w:Fire("OnClick")
	return AceGUI:RegisterAsWidget(w)
end)

AceGUI:RegisterWidgetType("CheckBox", function()
	local w = { frame = acquire("CheckBox"), _w = 200, _h = 24, _value = false }
	function w:OnAcquire() self._tri = false self:SetValue(false) self:SetLabel("") self:SetType("checkbox") self:SetDisabled(false) self:SetImage(nil) end
	function w:SetLabel(text) setText(self.frame, "label", text); self._label = text end
	function w:SetType(t) self._cbtype = t end  -- "checkbox" | "radio"
	-- Иконка способности (BigWigs check:SetImage): tex = TextureId или nil (спрятать).
	-- Бэкенд показывает Icon-ребёнка и сдвигает Label вправо.
	function w:SetImage(tex) self._image = tex; local b = be(); if b and b.SetImage then b:SetImage(self.frame, tex) end end
	function w:SetDisabled(d) self._disabled = d and true or false end
	function w:GetValue() return self._value end
	-- Tri-state (BigWigs master toggle): value may be true (all), false (none) or
	-- nil (partial). The mark TextView shows "X" / "-" / "" respectively.
	function w:SetTriState(b) self._tri = b and true or false end
	function w:SetValue(v)
		if self._tri then
			self._value = v  -- true | false | nil
			setText(self.frame, "mark", v == true and "X" or (v == nil and "-" or ""))
		else
			v = v and true or false
			self._value = v
			setText(self.frame, "mark", v and "X" or "")
		end
	end
	-- backend reaction -> toggles + w:Fire("OnValueChanged", newValue). Tri-state
	-- click cycles partial/all -> none, none -> all (partial counts as checked).
	function w:Toggle()
		if self._tri then
			local nv = (self._value == false) and true or false
			self:SetValue(nv)
			self:Fire("OnValueChanged", nv)
		else
			self:SetValue(not self._value)
			self:Fire("OnValueChanged", self._value)
		end
	end
	return AceGUI:RegisterAsWidget(w)
end)

AceGUI:RegisterWidgetType("EditBox", function()
	local w = { frame = acquire("EditBox"), _w = 200, _h = 42, _text = "" }
	function w:OnAcquire() self:DisableButton(false) self:SetText("") self:SetLabel("") self:SetDisabled(false) end
	function w:SetLabel(text) setText(self.frame, "label", text); self._label = text end
	function w:SetText(text) self._text = tostring(text or ""); setText(self.frame, "text", self._text) end
	function w:GetText()
		local b = be()
		if b and b.GetText then return b:GetText(self.frame) end
		return self._text or ""
	end
	function w:SetDisabled(d) self._disabled = d and true or false end
	function w:DisableButton(d) self._disableButton = d and true or false end
	function w:SetMaxLetters(n) local b = be(); if b and b.SetMaxLetters then b:SetMaxLetters(self.frame, n) end end
	function w:SetFocus() local b = be(); if b and b.SetFocus then b:SetFocus(self.frame) end end
	function w:ClearFocus() local b = be(); if b and b.ClearFocus then b:ClearFocus(self.frame) end end
	function w:HighlightText() end
	-- backend reactions: Enter/OkBtn -> Fire("OnEnterPressed", text); change -> "OnTextChanged"
	return AceGUI:RegisterAsWidget(w)
end)

-- Multiline variant of EditBox: Enter inserts a newline, the value is committed by the
-- Ok button. Shares the EditBox backend helpers (they operate on the inner stub.edit).
AceGUI:RegisterWidgetType("MultiLineEditBox", function()
	local w = { frame = acquire("MultiLineEditBox"), _w = 200, _h = 120, _text = "", _numLines = 4 }
	function w:OnAcquire() self:DisableButton(false) self:SetText("") self:SetLabel("") self:SetDisabled(false) self:SetNumLines(4) end
	function w:SetLabel(text) setText(self.frame, "label", text); self._label = text end
	function w:SetText(text) self._text = tostring(text or ""); setText(self.frame, "text", self._text) end
	function w:GetText()
		local b = be()
		if b and b.GetText then return b:GetText(self.frame) end
		return self._text or ""
	end
	function w:SetDisabled(d) self._disabled = d and true or false end
	function w:DisableButton(d)
		self._disableButton = d and true or false
		local b = be()
		if b and b.ShowOk then b:ShowOk(self.frame, not self._disableButton) end
	end
	-- holder height = label row (18) + n text lines (~16 each) + ok-button row (28)
	function w:SetNumLines(n) self._numLines = (n and n > 0) and n or 4; self:SetHeight(18 + self._numLines * 16 + 28) end
	function w:SetMaxLetters(n) local b = be(); if b and b.SetMaxLetters then b:SetMaxLetters(self.frame, n) end end
	function w:SetFocus() local b = be(); if b and b.SetFocus then b:SetFocus(self.frame) end end
	function w:ClearFocus() local b = be(); if b and b.ClearFocus then b:ClearFocus(self.frame) end end
	function w:HighlightText() end
	-- backend reactions: OkBtn -> Fire("OnEnterPressed", text); change -> "OnTextChanged"
	return AceGUI:RegisterAsWidget(w)
end)

AceGUI:RegisterWidgetType("Slider", function()
	local w = { frame = acquire("Slider"), _w = 200, _h = 50, _min = 0, _max = 100, _step = 1, _value = 0 }
	function w:OnAcquire() self:SetIsPercent(false) self:SetSliderValues(0, 100, 1) self:SetValue(0) self:SetLabel("") self:SetDisabled(false) end
	function w:SetLabel(text) setText(self.frame, "label", text); self._label = text end
	function w:SetDisabled(d) self._disabled = d and true or false end
	function w:SetIsPercent(b)
		self._isPercent = b and true or false
		local be_ = be(); if be_ and be_.SetSliderPercent then be_:SetSliderPercent(self.frame, self._isPercent) end
	end
	function w:SetSliderValues(min, max, step)
		self._min, self._max = min or 0, max or 100
		self._step = (step and step > 0) and step or 1
		if self._max <= self._min then self._max = self._min + 1 end
		local b = be(); if b and b.SetSliderRange then b:SetSliderRange(self.frame, self._min, self._max, self._step) end
	end
	function w:GetValue()
		local b = be(); if b and b.GetSliderValue then return b:GetSliderValue(self.frame) end
		return self._value
	end
	function w:SetValue(v)
		if v == nil then v = self._min end
		if v < self._min then v = self._min elseif v > self._max then v = self._max end
		self._value = v
		local b = be(); if b and b.SetSliderValue then b:SetSliderValue(self.frame, v) end
	end
	-- After layout stretches the holder (e.g. SetFullWidth), re-arm the bar so the
	-- DiscreteSlider's step hit-map spans the new width — otherwise the right part of
	-- the bar is dead (drag works to the middle, then hangs).
	function w:OnWidthSet() local b = be(); if b and b.RefreshSlider then b:RefreshSlider(self.frame) end end
	-- backend reactions: drag/typed value -> SetValue + Fire("OnValueChanged", v)
	return AceGUI:RegisterAsWidget(w)
end)

AceGUI:RegisterWidgetType("Dropdown", function()
	local w = { frame = acquire("Dropdown"), _w = 200, _h = 42, _multi = false }
	function w:OnAcquire() self._multi = false self:SetList({}) self:SetLabel("") self:SetDisabled(false) self:SetValue(nil) end
	function w:SetLabel(text) setText(self.frame, "label", text); self._label = text end
	function w:SetDisabled(d) self._disabled = d and true or false end
	function w:SetList(list, order) local b = be(); if b and b.SetDropdownList then b:SetDropdownList(self.frame, list, order) end end
	function w:SetValue(key) local b = be(); if b and b.SetDropdownValue then b:SetDropdownValue(self.frame, key) end end
	function w:GetValue() local b = be(); if b and b.GetDropdownValue then return b:GetDropdownValue(self.frame) end end
	function w:SetMultiselect(m) self._multi = m and true or false; local b = be(); if b and b.SetDropdownMulti then b:SetDropdownMulti(self.frame, self._multi) end end
	function w:GetMultiselect() return self._multi end
	function w:SetItemValue(key, on) local b = be(); if b and b.SetDropdownItem then b:SetDropdownItem(self.frame, key, on) end end
	function w:SetItemDisabled() end
	function w:SetText(text) local b = be(); if b and b.SetDropdownText then b:SetDropdownText(self.frame, text) end end
	function w:SetPulloutWidth() end
	function w:AddItem() end  -- list rebuilt via SetList; AddItem is a stub for API compat
	function w:ClearFocus() local b = be(); if b and b.CloseDropdown then b:CloseDropdown(self.frame) end end
	-- The popup is a separate host-level widget, not a child in the AceGUI tree, so
	-- releasing the window won't hide it. Close it explicitly on release, or it
	-- orphans on screen (open dropdown + close parent window).
	function w:OnRelease() local b = be(); if b and b.CloseDropdown then b:CloseDropdown(self.frame) end end
	-- backend pick -> Fire("OnValueChanged", key[, checked])
	return AceGUI:RegisterAsWidget(w)
end)

AceGUI:RegisterWidgetType("ColorPicker", function()
	local w = { frame = acquire("ColorPicker"), _w = 200, _h = 24,
		_r = 1, _g = 1, _b = 1, _a = 1, _hasAlpha = false }
	function w:OnAcquire() self._hasAlpha = false self:SetColor(1, 1, 1, 1) self:SetLabel("") self:SetDisabled(false) end
	function w:SetLabel(text) setText(self.frame, "label", text); self._label = text end
	function w:SetDisabled(d) self._disabled = d and true or false end
	function w:SetHasAlpha(h) self._hasAlpha = h and true or false end
	function w:GetColor() return self._r, self._g, self._b, self._a end
	function w:SetColor(r, g, b, a)
		self._r, self._g, self._b, self._a = r or 0, g or 0, b or 0, a == nil and 1 or a
		local b2 = be(); if b2 and b2.SetSwatchColor then b2:SetSwatchColor(self.frame, self._r, self._g, self._b, self._a) end
	end
	-- The backend's acegui_color_click reaction calls this. Builds a picker window
	-- (a Frame of R/G/B[/A] sliders, 0..255) that drives the colour live and fires
	-- OnValueConfirmed(r,g,b,a) — dogfooding the toolkit's own Frame + Slider.
	function w:OpenPicker()
		local backend = AceGUI.AllodsBackend
		if not backend then return end
		if self._picker then AceGUI:Release(self._picker) end
		local pk = AceGUI:Create("Frame")
		pk:SetTitle(self._label ~= "" and self._label or "Color")
		pk:SetStatusText("R / G / B" .. (self._hasAlpha and " / A" or ""))
		pk:SetWidth(260); pk:SetHeight(self._hasAlpha and 232 or 188)
		pk:SetLayout("List")
		pk:SetCallback("OnClose", function() AceGUI:Release(pk); if self._picker == pk then self._picker = nil end end)
		backend:Open(pk)
		-- opened from a top-level window, the picker has to float above it
		local root = self
		while root.parent do root = root.parent end
		local level = backend.GetFrameTopLevel and backend:GetFrameTopLevel(root.frame)
		if level then pk:SetTopLevel(level + 100) end
		pk:SetPosition(360, 240)
		local function chan(name, v)
			local s = AceGUI:Create("Slider")
			s:SetLabel(name); s:SetSliderValues(0, 255, 1)
			s:SetValue(math.floor((v or 0) * 255 + 0.5))
			s:SetFullWidth(true); s:SetHeight(42)
			return s
		end
		local rs, gs, bs = chan("R", self._r), chan("G", self._g), chan("B", self._b)
		local as = self._hasAlpha and chan("A", self._a) or nil
		local function apply()
			local r = (rs:GetValue() or 0) / 255
			local g = (gs:GetValue() or 0) / 255
			local bl = (bs:GetValue() or 0) / 255
			local al = as and ((as:GetValue() or 0) / 255) or 1
			self:SetColor(r, g, bl, al)            -- live swatch update
			self:Fire("OnValueConfirmed", r, g, bl, al)
		end
		rs:SetCallback("OnValueChanged", apply); gs:SetCallback("OnValueChanged", apply)
		bs:SetCallback("OnValueChanged", apply); if as then as:SetCallback("OnValueChanged", apply) end
		pk:AddChild(rs); pk:AddChild(gs); pk:AddChild(bs); if as then pk:AddChild(as) end
		self._picker = pk
	end
	function w:OnRelease() if self._picker then AceGUI:Release(self._picker); self._picker = nil end end
	return AceGUI:RegisterAsWidget(w)
end)

--==============================================================================
-- Containers
--==============================================================================

AceGUI:RegisterWidgetType("SimpleGroup", function()
	local w = { _w = 300, _h = 100 }
	w.frame = acquire("SimpleGroup")
	w.contentFrame = w.frame
	-- Reset LayoutAutoHeight: the pool recycles this object across roles (a
	-- NavPane pane/body sets it false; a scroll canvas needs auto-height to size
	-- to its content). Without the reset a recycled canvas stays at the default
	-- 100px and the scroll extent is wrong.
	function w:OnAcquire() self.LayoutAutoHeight = nil self:SetWidth(300) self:SetHeight(100) self:SetLayout("List") end
	return AceGUI:RegisterAsContainer(w)
end)

AceGUI:RegisterWidgetType("InlineGroup", function()
	local w = { _w = 300, _h = 100, contentInset = { l = 8, r = 8, t = 20, b = 8 } }
	w.frame = acquire("InlineGroup")
	w.contentFrame = w.frame
	function w:OnAcquire() self.LayoutAutoHeight = nil self:SetWidth(300) self:SetHeight(100) self:SetTitle("") self:SetLayout("List") end
	function w:SetTitle(text) setText(self.frame, "title", text); self._title = text end
	return AceGUI:RegisterAsContainer(w)
end)

AceGUI:RegisterWidgetType("ScrollFrame", function()
	local w = { _w = 300, _h = 200 }
	w.frame = acquire("ScrollFrame")
	w.contentFrame = w.frame
	w.LayoutAutoHeight = false  -- visible height fixed; content scrolls in-game
	function w:OnAcquire() self.LayoutAutoHeight = false self:SetWidth(300) self:SetHeight(200) self:SetLayout("Scroll") end
	function w:SetScroll(v) self._scroll = v end  -- backend pans content
	-- PushBack deferred scroll children at their final size (the container reads an
	-- element's height AT PushBack, so the canvas must be built + sized first).
	function w:CommitScroll() local b = be(); if b and b.CommitScroll then b:CommitScroll(self.frame) end end
	-- Page cache: a cached-but-hidden page frees its scroll container back to the
	-- pool (the canvas + controls stay alive) and re-grabs one when shown again.
	function w:Park() local b = be(); return b and b.ParkScroll and b:ParkScroll(self.frame) end
	function w:Unpark() local b = be(); if b and b.UnparkScroll then return b:UnparkScroll(self.frame) end return true end
	-- ScrollFrame binds a SHARED pooled static container; on release the backend must
	-- empty it and return it to the pool.
	function w:OnRelease() local b = be(); if b and b.ReleaseScroll then b:ReleaseScroll(self.frame) end end
	return AceGUI:RegisterAsContainer(w)
end)

AceGUI:RegisterWidgetType("Frame", function()
	local w = { _w = 400, _h = 300, contentInset = { l = 10, r = 10, t = 28, b = 28 } }
	w.frame = acquire("Frame")
	w.contentFrame = w.frame
	-- Reset LayoutAutoHeight, like SimpleGroup: the pool hands a Frame that was a
	-- fixed-height window (LayoutAutoHeight = false) to a window that sizes itself
	-- to its content, and that one would stay at the default 300.
	function w:OnAcquire() self.LayoutAutoHeight = nil self:SetWidth(400) self:SetHeight(300) self:SetTitle("") self:SetStatusText("") self:SetLayout("List") end
	function w:SetTitle(text) setText(self.frame, "title", text); self._title = text end
	function w:SetStatusText(text) setText(self.frame, "status", text); self._status = text end
	-- Float this frame above the plain windows (popups over the main dialog + its
	-- scroll). `priority` is optional: a window opened from a top-level one passes
	-- a number above the default 9000 to stand over it.
	function w:SetTopLevel(priority) local b = be(); if b and b.SetFrameTopLevel then b:SetFrameTopLevel(self.frame, priority) end end
	-- EnableResize(false) takes the size grip off: a window whose content has one size.
	function w:EnableResize(state) local b = be(); if b and b.SetFrameResizable then b:SetFrameResizable(self.frame, state) end end
	-- backend close button -> w:Fire("OnClose")
	return AceGUI:RegisterAsContainer(w)
end)

AceGUI:RegisterWidgetType("TabGroup", function()
	local w = { _w = 400, _h = 60, contentInset = { l = 4, r = 4, t = 28, b = 4 } }
	w.frame = acquire("TabGroup")
	w.contentFrame = w.frame
	function w:OnAcquire()
		self.LayoutAutoHeight = nil
		self.contentInset.t = 28
		self._tabs, self._selected = {}, nil
		self._pages, self._activePage = nil, nil
	end
	-- tabs = { {value=, text=}, ... }; backend builds a button strip in the top inset
	function w:SetTabs(tabs) self._tabs = tabs or {}; local b = be(); if b and b.SetTabs then b:SetTabs(self.frame, self._tabs) end end
	function w:GetSelected() return self._selected end
	function w:SetTitle() end  -- API compat
	-- page-cached: restore (OnGroupRestored) on revisit, build (OnGroupSelected) once
	function w:SelectTab(value) pagedSelect(self, value) end
	function w:ReleaseChildren() releaseAllPages(self) end  -- release current + cached pages
	return AceGUI:RegisterAsContainer(w)
end)

-- TreeGroup: a vertical entry list down the left column, content to its right. Shares
-- the TabGroup backend (SetTabs/SetTabSelected/layoutTabs branch on the widget type).
AceGUI:RegisterWidgetType("TreeGroup", function()
	local w = { _w = 400, _h = 80, contentInset = { l = 128, r = 4, t = 4, b = 4 } }
	w.frame = acquire("TreeGroup")
	w.contentFrame = w.frame
	function w:OnAcquire()
		self.LayoutAutoHeight = nil
		self._tabs, self._selected = {}, nil
		self._pages, self._activePage = nil, nil
	end
	function w:SetTabs(tabs) self._tabs = tabs or {}; local b = be(); if b and b.SetTabs then b:SetTabs(self.frame, self._tabs) end end
	function w:GetSelected() return self._selected end
	function w:SetTitle() end  -- API compat
	function w:SelectTab(value) pagedSelect(self, value) end
	function w:ReleaseChildren() releaseAllPages(self) end
	return AceGUI:RegisterAsContainer(w)
end)

return true
