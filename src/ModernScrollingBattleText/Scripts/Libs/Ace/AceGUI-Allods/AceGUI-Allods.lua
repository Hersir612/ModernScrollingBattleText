--------------------------------------------------------------------------------
-- AceGUI-Allods (rewritten core) — a programmatic UI toolkit for Allods addons
--
-- WoW's AceGUI leans on three engine features Allods lacks: sibling-relative
-- anchoring (SetPoint to another frame), pixel measurement of auto-sized widgets
-- (GetWidth of a label), and reactive relayout (OnSizeChanged). So this is a
-- ground-up port, not a translation:
--   * Positioning is ABSOLUTE within the container content (SetPosition x,y), the
--     layout engine computing coordinates by accumulating sizes.
--   * Sizes are DECLARED, not measured — GetWidth/GetHeight return the value set on
--     the widget. Flow wraps on declared widths (the documented degradation).
--   * Relayout is explicit (DoLayout); there is no size-change cascade.
--
-- The engine is backend-agnostic: all frame operations go through an injected
-- backend (AceGUI:SetBackend). The Allods XDB backend ships separately; tests use a
-- mock. This file (registry + pools + base/container mixins + List/Fill/Flow) is
-- pure Lua and fully headless-testable.
--------------------------------------------------------------------------------

local MAJOR, MINOR = "AceGUI-Allods", 2
local AceGUI = LibStub:NewLibrary(MAJOR, MINOR)
if not AceGUI then return end

local pairs, ipairs, tostring, error, setmetatable =
      pairs, ipairs, tostring, error, setmetatable
local tinsert = table.insert

AceGUI.WidgetRegistry = AceGUI.WidgetRegistry or {}
AceGUI.LayoutRegistry = AceGUI.LayoutRegistry or {}
AceGUI.WidgetVersions = AceGUI.WidgetVersions or {}
AceGUI.objPools = AceGUI.objPools or {}
-- TabGroup/TreeGroup CAN keep visited pages built (hidden) and restore them instead
-- of rebuilding (a per-switch FPS lever), but the restore path leans on a 3-slot
-- pool of absolutely-positioned static scroll containers, and in deeply-nested
-- option trees those leak: navigators get recreated by their parent on most
-- switches, so pages rarely stay cached (little benefit) yet orphaned leaf
-- ScrollFrames keep their pooled container — exhausting the pool (blank pages) and
-- leaving SHOWN, click-eating "ghost" containers over the window centre. Default
-- OFF: every switch ReleaseChildren()s (freeing every container via ReleaseScroll)
-- then rebuilds — reliable, still fast via the batched-layout / settle-once work.
-- The cache code stays for a future revisit (bigger pool or window-child containers).
if AceGUI.PageCacheEnabled == nil then AceGUI.PageCacheEnabled = false end

------------------------------------------------------------------- backend
-- Backend interface (see AceGUI-Allods-Backend.lua for the Allods XDB impl):
--   b:Acquire(widgetType)        -> frame handle (clones the right XDB template)
--   b:SetParent(frame, parent)
--   b:SetPosition(frame, x, y)   -- x right, y DOWN, relative to parent content
--   b:SetSize(frame, w, h)
--   b:Show(frame, bool)
--   b:SetText(frame, slot, text)
--   b:Destroy(frame)
function AceGUI:SetBackend(b) self.backend = b end
function AceGUI:GetBackend() return self.backend end

local function be() return AceGUI.backend end

-- Themes (optional backend capability; the mock/test backends have none). A theme
-- applies to widgets created after the call: close and reopen a window to restyle
-- it. GetThemes -> { { key = ..., name = ... }, ... } in listing order.
function AceGUI:GetThemes()
	local b = be()
	return (b and b.GetThemes) and b:GetThemes() or {}
end
function AceGUI:GetTheme()
	local b = be()
	return (b and b.GetTheme) and b:GetTheme() or nil
end
function AceGUI:SetTheme(key)
	local b = be()
	return (b and b.SetTheme) and b:SetTheme(key) or false
end

------------------------------------------------------------------- registration
function AceGUI:RegisterWidgetType(name, constructor, version)
	version = version or 1
	if self.WidgetVersions[name] and self.WidgetVersions[name] >= version then return end
	self.WidgetRegistry[name] = constructor
	self.WidgetVersions[name] = version
end

function AceGUI:RegisterLayout(name, func)
	self.LayoutRegistry[tostring(name):lower()] = func
end

------------------------------------------------------------------- base mixins
local WidgetBase = {}

function WidgetBase:SetWidth(w)
	self._w = w; self.width = nil
	if be() then be():SetSize(self.frame, w, self._h) end
	if self.OnWidthSet then self:OnWidthSet(w) end
end
function WidgetBase:SetHeight(h)
	self._h = h; if self.height ~= "fill" then self.height = nil end
	if be() then be():SetSize(self.frame, self._w, h) end
	if self.OnHeightSet then self:OnHeightSet(h) end
end
function WidgetBase:GetWidth() return self._w or 0 end
function WidgetBase:GetHeight() return self._h or 0 end
function WidgetBase:SetPosition(x, y)
	self._x, self._y = x, y
	if be() then be():SetPosition(self.frame, x, y) end
end
function WidgetBase:SetFullWidth(bool) self.width = bool and "fill" or nil end
function WidgetBase:IsFullWidth() return self.width == "fill" end
function WidgetBase:SetFullHeight(bool) self.height = bool and "fill" or nil end
function WidgetBase:IsFullHeight() return self.height == "fill" end
function WidgetBase:SetRelativeWidth(frac) self.relWidth = frac; self.width = "relative" end
-- Hover tooltip text: title (usually the option name — shown in full even when
-- the on-screen label is ellipsised) + optional body (the option desc).
function WidgetBase:SetTooltipText(title, body)
	self._tipTitle, self._tipBody = title, body
	if be() then be():SetTooltip(self.frame, title, body) end
end
function WidgetBase:SetCallback(name, fn) self.events[name] = fn end
function WidgetBase:Fire(name, ...) local fn = self.events[name]; if fn then return fn(self, name, ...) end end
function WidgetBase:SetUserData(k, v) self.userdata[k] = v end
function WidgetBase:GetUserData(k) return self.userdata[k] end
function WidgetBase:Show() if be() then be():Show(self.frame, true) end self._shown = true end
function WidgetBase:Hide() if be() then be():Show(self.frame, false) end self._shown = false end
function WidgetBase:SetText(text)  -- default; widgets with a text slot override
	if be() then be():SetText(self.frame, "text", text) end
	self._text = text
end

------------------------------------------------------------------- container mixin
local ContainerBase = {}

function ContainerBase:AddChild(child, beforeWidget)
	if beforeWidget then
		local idx
		for i, c in ipairs(self.children) do if c == beforeWidget then idx = i break end end
		tinsert(self.children, idx or (#self.children + 1), child)
	else
		self.children[#self.children + 1] = child
	end
	child.parent = self
	if be() then be():SetParent(child.frame, self.content.frame) end
	child:Show()
	self:DoLayout()
end

function ContainerBase:ReleaseChildren()
	self._releasingChildren = true
	for i = #self.children, 1, -1 do
		local c = self.children[i]
		self.children[i] = nil
		AceGUI:Release(c)
	end
	self._releasingChildren = nil
end

function ContainerBase:SetLayout(name)
	self.LayoutFunc = AceGUI.LayoutRegistry[tostring(name):lower()]
	self._layoutName = name
end

function ContainerBase:DoLayout()
	if self.LayoutPaused or not self.LayoutFunc then return end
	local _, h = self.LayoutFunc(self.content, self.children)
	-- Perf: the settle pass re-lays-out the whole tree every switch, but most
	-- containers keep the same auto-height — skip the SetSize engine round-trip
	-- unless the height actually changed (width is set via SetWidth, not here).
	if h and self.LayoutAutoHeight ~= false and h ~= self._h then
		self._h = h
		if be() then be():SetSize(self.frame, self._w, h) end
	end
end

function ContainerBase:PauseLayout() self.LayoutPaused = true end
function ContainerBase:ResumeLayout() self.LayoutPaused = nil end

------------------------------------------------------------------- content object
local contentMethods = {
	GetWidth = function(self)
		local ins = self.widget.contentInset
		return (self.widget._w or 0) - (ins and (ins.l + ins.r) or 0)
	end,
	GetHeight = function(self)
		local ins = self.widget.contentInset
		return (self.widget._h or 0) - (ins and (ins.t + ins.b) or 0)
	end,
	-- content origin offset (for titled/bordered containers); 0 when no inset
	OffsetLeft = function(self) local ins = self.widget.contentInset; return ins and ins.l or 0 end,
	OffsetTop = function(self) local ins = self.widget.contentInset; return ins and ins.t or 0 end,
	OffsetBottom = function(self) local ins = self.widget.contentInset; return ins and ins.b or 0 end,
}
local contentMT = { __index = contentMethods }

local function makeContent(widget)
	return setmetatable({ frame = widget.contentFrame or widget.frame, widget = widget }, contentMT)
end

------------------------------------------------------------------- register helpers
function AceGUI:RegisterAsWidget(widget)
	widget.userdata = widget.userdata or {}
	widget.events = widget.events or {}
	for k, v in pairs(WidgetBase) do
		if widget[k] == nil then widget[k] = v end
	end
	return widget
end

function AceGUI:RegisterAsContainer(widget)
	self:RegisterAsWidget(widget)
	for k, v in pairs(ContainerBase) do
		if widget[k] == nil then widget[k] = v end
	end
	widget.children = widget.children or {}
	widget.content = widget.content or makeContent(widget)
	return widget
end

------------------------------------------------------------------- pools
local function newWidget(wtype)
	local pool = AceGUI.objPools[wtype]
	local w
	if pool and #pool > 0 then
		w = pool[#pool]; pool[#pool] = nil
	end
	if not w then
		local cons = AceGUI.WidgetRegistry[wtype]
		if not cons then error("AceGUI:Create(): no widget type '" .. tostring(wtype) .. "'.", 3) end
		w = cons()
		w.type = wtype
		w._defaultWidth, w._defaultHeight = w._w, w._h
	end
	return w
end

local function delWidget(w)
	local pool = AceGUI.objPools[w.type]
	if not pool then pool = {}; AceGUI.objPools[w.type] = pool end
	pool[#pool + 1] = w
end

------------------------------------------------------------------- public API
function AceGUI:Create(wtype)
	local w = newWidget(wtype)
	if not w then return nil end
	w._released = false
	w._w, w._h = w._defaultWidth, w._defaultHeight
	w.userdata = w.userdata or {}
	w.events = w.events or {}
	-- let the backend associate the engine frame with this AceGUI widget (for
	-- routing real reactions back to w:Fire). Optional; the mock backend has no Bind.
	if AceGUI.backend and AceGUI.backend.Bind and w.frame then
		AceGUI.backend:Bind(w.frame, w)
	end
	if AceGUI.backend and w.frame and w._w and w._h then AceGUI.backend:SetSize(w.frame, w._w, w._h) end
	if w.children then for i = #w.children, 1, -1 do w.children[i] = nil end end
	if w.SetLayout then w:SetLayout("List") end
	if w.OnAcquire then w:OnAcquire() end
	w:Show()
	return w
end

function AceGUI:Release(w)
	if not w or w._released then return end
	w._released = true
	-- An individually released child (e.g. scroll fallback) must leave its
	-- old parent before another window can acquire the same pooled object.
	local parent = w.parent
	if parent and not parent._released and not parent._releasingChildren then
		for i = #parent.children, 1, -1 do
			if parent.children[i] == w then table.remove(parent.children, i); break end
		end
	end
	if w.ReleaseChildren then w:ReleaseChildren() end
	if w.OnRelease then w:OnRelease() end
	for k in pairs(w.userdata) do w.userdata[k] = nil end
	for k in pairs(w.events) do w.events[k] = nil end
	w.width, w.height, w.relWidth = nil, nil, nil
	w._acdReload, w._tipTitle, w._tipBody = nil, nil, nil
	w._x, w._y = nil, nil
	if w.children then
		w._scrollHost, w._scroll, w._tabs, w._selected = nil, nil, nil, nil
		w._title, w._status, w.LayoutPaused, w._releasingChildren = nil, nil, nil, nil
	else
		w._text, w._label, w._image, w._color = nil, nil, nil, nil
	end
	w.parent = nil  -- a recycled widget must not chain absPos through its old tree
	w:Hide()
	-- Destroy the real XDB widget so the pooled Lua object re-materialises a FRESH
	-- one under its next parent. Without this, a recycled widget keeps its stale
	-- stub.real, materialize() early-returns, and the engine widget is never
	-- reparented/re-armed — a reused slider drags a few times then goes dead, a
	-- reused dropdown leaks its host popup, etc. (ScrollFrame/Dropdown already did
	-- their own cleanup in OnRelease above; Destroy is a safe no-op for those.)
	if AceGUI.backend and AceGUI.backend.Destroy and w.frame then
		AceGUI.backend:Destroy(w.frame)
	end
	delWidget(w)
end

------------------------------------------------------------------- built-in layouts
-- A layout sizes a "fill" / "relative" child through here: SetWidth alone takes
-- the mark off (a width set by hand is a fixed one), and the child would then
-- keep its first width through every later layout — a resized window could
-- not re-flow.
local function markedWidth(child, w)
	local mark = child.width
	child:SetWidth(w)
	child.width = mark
end

AceGUI:RegisterLayout("List", function(content, children)
	local cw = content:GetWidth()
	local ox, oy = content:OffsetLeft(), content:OffsetTop()
	local height = 0
	for i = 1, #children do
		local child = children[i]
		if child.width == "fill" then markedWidth(child, cw)
		elseif child.width == "relative" then markedWidth(child, cw * (child.relWidth or 1)) end
		child:SetPosition(ox, oy + height)
		child:Show()
		height = height + (child:GetHeight() or 0)
	end
	return cw, oy + height + content:OffsetBottom()
end)

AceGUI:RegisterLayout("Fill", function(content, children)
	local c = children[1]
	if c then
		c:SetWidth(content:GetWidth())
		c:SetHeight(content:GetHeight())
		c:SetPosition(content:OffsetLeft(), content:OffsetTop())
		c:Show()
	end
	-- Return NO height: Fill sizes its child to the parent's content, it does NOT
	-- define the parent's height. Returning content:GetHeight() (= parent - inset)
	-- would make an auto-height container shrink by its inset on each layout, while
	-- a List window must still auto-grow to its content. So: width only.
	return content:GetWidth()
end)

-- Flow packs widgets left-to-right and wraps on the content width, like upstream
-- AceGUI's Flow (the AceConfigDialog look: several 170px controls per row, a
-- full-width child breaking its own row). Row members are buffered and placed
-- when the row closes so each can be centered on the row's tallest widget —
-- upstream gets that via alignoffset anchoring, which absolute positioning
-- can't express single-pass. ROW_GAP mirrors upstream's hardcoded 3px.
local ROW_GAP = 3
local mfloor = math.floor
AceGUI:RegisterLayout("Flow", function(content, children)
	local cw = content:GetWidth()
	local ox, oy = content:OffsetLeft(), content:OffsetTop()
	local x, y, rowH = 0, 0, 0
	local row = {}
	local function closeRow()
		for i = 1, #row do
			local c = row[i].c
			local dy = (rowH - (c:GetHeight() or 0)) / 2
			c:SetPosition(ox + row[i].x, oy + y + (dy > 0 and mfloor(dy) or 0))
			c:Show()
		end
		if #row > 0 then y = y + rowH + ROW_GAP end
		x, rowH = 0, 0
		for i = #row, 1, -1 do row[i] = nil end
	end
	for i = 1, #children do
		local child = children[i]
		if child.width == "fill" then
			closeRow()
			markedWidth(child, cw)
			child:SetPosition(ox, oy + y)
			child:Show()
			y = y + (child:GetHeight() or 0) + ROW_GAP
		else
			if child.width == "relative" then markedWidth(child, cw * (child.relWidth or 1)) end
			local ww = child:GetWidth() or 0
			if x > 0 and (x + ww) > cw then closeRow() end
			row[#row + 1] = { c = child, x = x }
			x = x + ww
			local hh = child:GetHeight() or 0
			if hh > rowH then rowH = hh end
		end
	end
	closeRow()
	return cw, oy + y + content:OffsetBottom()
end)

-- HeaderBody: exactly two children in a FIXED-size container — children[1] (the
-- header) keeps its own auto-computed height at the top, children[2] (the body)
-- gets all remaining height. The options dialog uses it for the ElvUI page
-- anatomy: a group's loose controls sit in a fixed strip above its tab/tree
-- navigator, and only the navigator's leaf pages scroll.
AceGUI:RegisterLayout("HeaderBody", function(content, children)
	local cw, ch = content:GetWidth(), content:GetHeight()
	local ox, oy = content:OffsetLeft(), content:OffsetTop()
	local head, body = children[1], children[2]
	local hh = 0
	if head then
		if head.width == "fill" then markedWidth(head, cw) end
		head:SetPosition(ox, oy)
		head:Show()
		hh = head:GetHeight() or 0
	end
	if body then
		body:SetWidth(cw)
		local bh = ch - hh
		body:SetHeight(bh > 0 and bh or 0)
		body:SetPosition(ox, oy + hh)
		body:Show()
	end
	return cw  -- fixed-size container: no auto-height
end)

-- Scroll: children live inside a native WidgetScrollableContainer that clips and
-- arranges them top-to-bottom itself. We only stretch each child to the viewport
-- width (minus the scrollbar) and never call SetPosition -- the container owns Y.
AceGUI:RegisterLayout("Scroll", function(content, children)
	local cw = (content:GetWidth() or 300) - 22  -- leave room for the scrollbar
	local height = 0
	for i = 1, #children do
		local child = children[i]
		if child.width == "fill" then markedWidth(child, cw)
		elseif child.width == "relative" then markedWidth(child, cw * (child.relWidth or 1)) end
		child:Show()
		height = height + (child:GetHeight() or 0)
	end
	-- After (re)stacking children, the native container must recompute its scroll
	-- extent or the scrollbar renders but does nothing (ModernUI calls this too).
	local b = be()
	if b and b.ScrollReposition then b:ScrollReposition(content.frame, height, #children) end
	return cw, height
end)

return AceGUI
