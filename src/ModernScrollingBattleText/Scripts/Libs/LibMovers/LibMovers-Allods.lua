-- SPDX-License-Identifier: GPL-3.0-or-later
local lib = LibStub:NewLibrary("LibMovers-Allods-1.0", 5)
if not lib then return end

local Mode = {}
Mode.__index = Mode
local HANDLE_COLOR = { r = 0.20, g = 0.45, b = 0.85, a = 0.35 }
local GUIDE_COLOR = { r = 0.35, g = 0.85, b = 1, a = 0.90 }
local GUIDE_AXES = { "x", "y" }

function lib.Screen()
	local s = common.GetPosConverterParams() or {}
	local width, height = s.realSizeX or s.fullVirtualSizeX or 1920, s.realSizeY or s.fullVirtualSizeY or 1080
	return width, height, (s.fullVirtualSizeX or width) / math.max(1, width),
		(s.fullVirtualSizeY or height) / math.max(1, height)
end

local function valid(widget)
	return widget and widget:IsValid()
end

-- Drag coordinates, snap points and grid spacing stay in physical pixels.
-- Convert both origin and size once at the full-screen widget boundary.
local function place(widget, rect, sx, sy)
	widget:SetPlacementPlain({
		alignX = WIDGET_ALIGN_LOW, alignY = WIDGET_ALIGN_LOW,
		posX = rect.x * sx, posY = rect.y * sy,
		sizeX = rect.w * sx, sizeY = rect.h * sy,
	})
end

local function clone(parent, template, name)
	if not valid(template) then return nil end
	local desc = template:GetWidgetDesc()
	if not desc then return nil end
	local widget = parent:CreateChildByDesc(desc)
	if not valid(widget) then return nil end
	widget:SetName(name)
	return widget
end

function Mode:IsActive()
	return self.active == true
end

function Mode:GetDragId()
	return self.drag and self.drag.entry.target.id
end

function Mode:GetOption(key)
	local value = self.host.getOption and self.host.getOption(key)
	if value ~= nil then return value end
	return self.defaults[key]
end

function Mode:SetOption(key, value)
	if self.host.setOption then self.host.setOption(key, value)
	else self.defaults[key] = value end
	self:ClearGuides()
	if key ~= "sticky" then self:LayoutGrid() end
end

function Mode:GridDimensions()
	local width, height, sx, sy = lib.Screen()
	local spacing = math.max(16, math.min(256, self:GetOption("grid")))
	local thickness = math.max(1, math.min(5, self:GetOption("line")))
	return width, height, spacing, thickness, sx, sy
end

local function gridAxis(extent, spacing, thickness)
	local stroke = math.min(thickness, math.max(1, math.floor(extent / 2)))
	-- Keep at least one clear pixel between the last regular line and the border.
	local last = math.max(0, math.floor((extent - 2 * stroke - 1) / spacing))
	return stroke, last
end

function Mode:LayoutGrid()
	if not self.grid or not self.active then return end
	local width, height, spacing, thickness, sx, sy = self:GridDimensions()
	local old = self.gridLayout
	if old and old.width == width and old.height == height and old.sx == sx and old.sy == sy
		and old.spacing == spacing and old.thickness == thickness then return end
	self.gridLayout = { width = width, height = height, sx = sx, sy = sy, spacing = spacing, thickness = thickness }
	local template = self.grid:GetChildChecked("MoverGridLine", false)
	local index = 0
	local function line(x, y, w, h)
		index = index + 1
		local widget = self.lines[index]
		if not widget then
			widget = clone(self.grid, template, "MoverGridLine" .. index)
			self.lines[index] = widget
			if widget then widget:SetBackgroundColor({ r = 0.55, g = 0.65, b = 0.85, a = 0.30 }) end
		end
		if widget then
			place(widget, { x = x, y = y, w = w, h = h }, sx, sy)
			widget:Show(true)
		end
	end
	local verticalStroke, lastColumn = gridAxis(width, spacing, thickness)
	local horizontalStroke, lastRow = gridAxis(height, spacing, thickness)
	for i = 0, lastColumn do line(i * spacing, 0, verticalStroke, height) end
	if width > verticalStroke then line(width - verticalStroke, 0, verticalStroke, height) end
	for i = 0, lastRow do line(0, i * spacing, width, horizontalStroke) end
	if height > horizontalStroke then line(0, height - horizontalStroke, width, horizontalStroke) end
	for i, widget in pairs(self.lines) do
		if i > index then widget:Show(false) end
	end
end

local function closest(rect, axis, dimension, spacing, extent, thickness, distance, others)
	local start, size = rect[axis], rect[dimension]
	local best, delta = start, distance + 1
	local line, source
	local _, last = gridAxis(extent, spacing, thickness)
	local function consider(edge, offset, candidate, owner)
		local d = math.abs(edge - candidate)
		if d <= distance and d < delta then
			best, delta = candidate - offset, d
			line, source = candidate, owner
		end
	end
	local function edge(offset, boundary)
		local value = start + offset
		consider(value, offset, boundary)
		if last > 0 then
			local index = math.max(1, math.min(last, math.floor(value / spacing + 0.5)))
			consider(value, offset, index * spacing)
		end
		for _, other in ipairs(others) do
			local p = other.rect
			consider(value, offset, p[axis], other)
			consider(value, offset, p[axis] + p[dimension], other)
		end
	end
	edge(0, 0)
	edge(size, extent)
	return best, line, source
end

function Mode:Snap(entry, rect)
	if not self:GetOption("sticky") then return end
	local others = {}
	local canSnapTo = entry and entry.target.canSnapTo
	for _, other in ipairs(self.entries) do
		if other ~= entry and other.source and other.rect and (not canSnapTo or canSnapTo(other.target.id)) then
			others[#others + 1] = other
		end
	end
	local width, height, spacing, thickness = self:GridDimensions()
	local distance = self:GetOption("distance")
	local x, y, xSource, ySource
	rect.x, x, xSource = closest(rect, "x", "w", spacing, width, thickness, distance, others)
	rect.y, y, ySource = closest(rect, "y", "h", spacing, height, thickness, distance, others)
	return x, y, xSource, ySource
end

function Mode:ShowGuide(axis, coordinate, width, height, sx, sy)
	local guide = self.guides[axis]
	if coordinate == nil then
		if valid(guide) then guide:Show(false) end
		return
	end
	if not valid(guide) then
		guide = clone(self.grid, self.grid:GetChildChecked("MoverGridLine", false), "MoverGuide" .. axis)
		if not guide then return end
		guide:SetBackgroundColor(GUIDE_COLOR)
		guide:SetPriority(6)
		self.guides[axis] = guide
	end
	if axis == "x" then
		place(guide, { x = math.max(0, math.min(coordinate, width - 1)), y = 0, w = 1, h = height }, sx, sy)
	else
		place(guide, { x = 0, y = math.max(0, math.min(coordinate, height - 1)), w = width, h = 1 }, sx, sy)
	end
	guide:Show(true)
end

function Mode:ShowGuides(x, y, xSource, ySource)
	if not valid(self.grid) then return end
	if x == nil and y == nil and not self.guidesShown then return end
	self.guidesShown = x ~= nil or y ~= nil
	local width, height, sx, sy = lib.Screen()
	self:ShowGuide("x", x, width, height, sx, sy)
	self:ShowGuide("y", y, width, height, sx, sy)
	for _, axis in ipairs(GUIDE_AXES) do
		local old = self.guideSources[axis]
		if old and old ~= xSource and old ~= ySource and valid(old.handle) then
			old.handle:SetBackgroundColor(HANDLE_COLOR)
		end
	end
	if xSource and valid(xSource.handle) then xSource.handle:SetBackgroundColor(GUIDE_COLOR) end
	if ySource and ySource ~= xSource and valid(ySource.handle) then ySource.handle:SetBackgroundColor(GUIDE_COLOR) end
	self.guideSources.x, self.guideSources.y = xSource, ySource
end

function Mode:ClearGuides()
	self:ShowGuides()
end

function Mode:ShowRect(entry, rect)
	if not rect and self.drag and self.drag.entry == entry then self:CancelDrag(true) end
	entry.rect = rect
	if not rect then
		if entry.source then
			self.sources[entry.source] = nil
			entry.source = nil
			if valid(entry.handle) then
				if entry.handle:DNDGetState() ~= DND_STATE_NOT_REGISTERED then entry.handle:DNDUnregister() end
				entry.handle:Show(false)
			end
		end
		if self.selected == entry then
			self.selected = nil
			if self.view then self.view:ClosePopup() end
		end
		return
	end
	if not valid(entry.handle) then
		if entry.source then self.sources[entry.source], entry.source = nil, nil end
		self.serial = self.serial + 1
		entry.handle = clone(self.host.root, self.template, "LibMoverHandle" .. self.serial)
		if not entry.handle then return end
		entry.handle:SetBackgroundColor(HANDLE_COLOR)
	end
	local _, _, sx, sy = lib.Screen()
	place(entry.handle, rect, sx, sy)
	if not entry.source then
		local label = entry.handle:GetChildChecked("MoverLabel", false)
		if label then label:SetVal("text", userMods.ToWString(entry.target.label)) end
		entry.handle:Show(true)
		entry.source = entry.handle:DNDRegisterGeneric(true)
		self.sources[entry.source] = entry
	end
	if self.view and self.selected == entry then self.view:UpdateSelection(entry) end
end

function Mode:UpdateRect(id, rect)
	local entry = self.active and self.byId[id]
	if not entry then return end
	local old = entry.rect
	if old and rect and old.x == rect.x and old.y == rect.y and old.w == rect.w and old.h == rect.h then return end
	self:ShowRect(entry, rect)
end

function Mode:CancelDrag(cancelEngine)
	local drag = self.drag
	self:ClearGuides()
	if not drag then return end
	self.drag = nil
	if cancelEngine and valid(drag.entry.handle) then drag.entry.handle:DNDCancelDrag() end
	if drag.entry.target.preview then drag.entry.target.preview(drag.original) end
	self:ShowRect(drag.entry, drag.original)
	common.SetCursor("default")
end

function Mode:Pick(params)
	local entry = params and self.sources[params.srcId]
	if self.drag or not entry then return end
	local rect = entry.target.read()
	if not rect then return end
	self.selected = entry
	self:ShowRect(entry, rect)
	self.drag = { entry = entry, original = rect, x = params.posX, y = params.posY }
	entry.handle:DNDConfirmPickAttempt()
	common.SetCursor("drag")
	if self.view then self.view:Select(entry) end
end

function Mode:DragTo(params)
	local drag = self.drag
	if not drag or not params or self.sources[params.srcId] ~= drag.entry then return end
	local entry, from = drag.entry, drag.original
	local rect = { x = from.x + params.posX - drag.x, y = from.y + params.posY - drag.y,
		w = from.w, h = from.h }
	local x, y, xSource, ySource = self:Snap(entry, rect)
	self:ShowGuides(x, y, xSource, ySource)
	if entry.target.preview then entry.target.preview(rect) end
	self:ShowRect(entry, rect)
end

function Mode:Drop(params)
	local drag = self.drag
	if not drag or not params or self.sources[params.srcId] ~= drag.entry then return end
	local entry = drag.entry
	self.drag = nil
	self:ClearGuides()
	entry.handle:DNDConfirmDropAttempt()
	common.SetCursor("default")
	if entry.rect.x ~= drag.original.x or entry.rect.y ~= drag.original.y then
		entry.target.commit(entry.rect)
	end
	self:ShowRect(entry, entry.target.read())
end

function Mode:Nudge(dx, dy)
	local entry = self.selected
	if not entry or self.drag then return end
	local rect = entry.target.read()
	if not rect then return end
	local stepX, stepY = 1, 1
	if entry.target.nudgeScale then stepX, stepY = entry.target.nudgeScale() end
	entry.target.commit({ x = rect.x + dx * stepX, y = rect.y + dy * stepY, w = rect.w, h = rect.h })
	self:ShowRect(entry, entry.target.read())
end

function Mode:Reset(all)
	self:CancelDrag(true)
	if all then
		if self.host.resetAll then self.host.resetAll(self.entries)
		else
			for _, entry in ipairs(self.entries) do
				if entry.target.reset then entry.target.reset() end
			end
		end
		if self.view then self.view:ResetHud() end
	elseif self.selected and self.selected.target.reset then
		self.selected.target.reset()
	end
	self:RefreshTargets()
	if self.view and self.selected then self.view:RefreshAnchors(self.selected) end
end

function Mode:RefreshTargets()
	if not self.active then return end
	for _, entry in ipairs(self.entries) do self:ShowRect(entry, entry.target.read()) end
end

function Mode:Resize()
	if not self.active then return end
	self:CancelDrag(true)
	self:LayoutGrid()
	self:RefreshTargets()
	if self.view then self.view:ClampHud() end
end

function Mode:Enter()
	if self.active then return false end
	if self.host.beginSession then self.host.beginSession() end
	self.active = true
	local targets = self.host.targets()
	local live = {}
	for index, target in ipairs(targets) do
		local entry = self.byId[target.id] or {}
		entry.target = target
		self:ShowRect(entry, target.read())
		self.entries[index], live[target.id] = entry, entry
	end
	for id, entry in pairs(self.byId) do
		if not live[id] and valid(entry.handle) then entry.handle:DestroyWidget() end
	end
	self.byId = live
	for event, handler in pairs(self.events) do common.RegisterEventHandler(handler, event) end
	if self.host.onMode then self.host.onMode(true) end
	if self.grid then
		self.grid:SetBackgroundColor({ r = 0, g = 0, b = 0, a = 0.30 })
		self:LayoutGrid()
		self.grid:Show(true)
	end
	if self.view then self.view:Open() end
	common.RegisterReactionHandler(self.optionsReaction, "lib_mover_options")
	return true
end

function Mode:Exit(apply)
	if not self.active then return false end
	self:CancelDrag(true)
	self.active, self.selected = false, nil
	common.UnRegisterReactionHandler(self.optionsReaction, "lib_mover_options")
	for event, handler in pairs(self.events) do common.UnRegisterEventHandler(handler, event) end
	for _, entry in ipairs(self.entries) do self:ShowRect(entry, nil) end
	self.entries, self.sources = {}, {}
	if self.grid then self.grid:Show(false) end
	if self.view then self.view:Close(not self.host.finishSession or apply == true) end
	if self.host.finishSession then self.host.finishSession(apply == true) end
	if self.host.onMode then self.host.onMode(false) end
	return true
end

function lib:New(host)
	local mode = setmetatable({
		host = host, byId = {}, entries = {}, sources = {}, lines = {}, serial = 0,
		guides = {}, guideSources = {},
		defaults = { grid = 64, line = 1, sticky = host.sticky ~= false, distance = 8 },
		grid = host.root:GetChildChecked("MoverGrid", false),
		template = host.root:GetChildChecked("MoverHandle", false),
	}, Mode)
	mode.events = {
		EVENT_DND_PICK_ATTEMPT = function(p) mode:Pick(p) end,
		EVENT_DND_DRAG_TO = function(p) mode:DragTo(p) end,
		EVENT_DND_DROP_ATTEMPT = function(p) mode:Drop(p) end,
		EVENT_DND_DRAG_CANCELLED = function(p)
			if mode.drag and (not p or not p.srcId or mode.sources[p.srcId] == mode.drag.entry) then
				mode:CancelDrag(false)
			end
		end,
	}
	mode.optionsReaction = function(params)
		if not host.onOptions or not params or not params.active then return end
		for _, entry in ipairs(mode.entries) do
			if entry.target.options and entry.source and entry.handle:GetName() == params.sender then
				if host.finishSession then mode:CancelDrag(true) else mode:Exit() end
				host.onOptions(entry.target.options)
				return
			end
		end
	end
	if self.CreateView then mode.view = self.CreateView(mode) end
	return mode
end
