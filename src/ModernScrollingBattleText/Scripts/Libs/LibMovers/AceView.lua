-- SPDX-License-Identifier: GPL-3.0-or-later
local lib = LibStub("LibMovers-Allods-1.0")
local View = {}
View.__index = View

local defaults = {
	title = "Layout", instructions = "Drag a labelled handle to move it. Use the arrows for fine adjustments.",
	grid = "Grid: %d", line = "Line width: %d", sticky = "Snap to grid and nearby edges",
	reset = "Reset", done = "Done", apply = "Apply", cancel = "Cancel",
	anchor = "Anchor to", side = "Side", none = "No anchor",
	top = "Above", bottom = "Below", left = "Left", right = "Right",
}
local russian = {
	title = "Расстановка", instructions = "Потяните за ручку. Для точной подстройки используйте стрелки.",
	grid = "Сетка: %d", line = "Толщина: %d", sticky = "Прилипание к сетке и краям рамок",
	reset = "Сброс", done = "Готово", apply = "Применить", cancel = "Отменить",
	anchor = "Опорная рамка", side = "Сторона", none = "Без привязки",
	top = "Сверху", bottom = "Снизу", left = "Слева", right = "Справа",
}
local HUD_WIDTH = 480
local POPUP_WIDTH = 220
local POPUP_GAP = 12
local ANCHOR_SIDES = { "top", "bottom", "left", "right" }

function lib.CreateView(mode)
	local gui = LibStub("AceGUI-Allods", true)
	if not gui or not gui.Create or not gui.AllodsBackend or not gui.AllodsBackend.Open then return nil end
	return setmetatable({ mode = mode, gui = gui, backend = gui.AllodsBackend }, View)
end

function View:Text(key)
	local strings = self.mode.host.strings
	local fallback = common.GetLocalization() == "rus" and russian or defaults
	return (strings and strings[key]) or fallback[key]
end

function View:Label(parent, text, width)
	local label = self.gui:Create("Label")
	if width then label:SetWidth(width) else label:SetFullWidth(true) end
	parent:AddChild(label)
	label:SetText(text)
	return label
end

function View:Button(parent, text, width, callback)
	local button = self.gui:Create("Button")
	if width <= 1 then button:SetRelativeWidth(width) else button:SetWidth(width) end
	parent:AddChild(button)
	button:SetText(text)
	button:SetCallback("OnClick", callback)
end

function View:Window(width, level, onClose)
	local frame = self.gui:Create("Frame")
	frame:SetWidth(width)
	frame:SetLayout("Flow")
	if frame.EnableResize then frame:EnableResize(false) end
	frame:SetCallback("OnClose", onClose)
	self.backend:Open(frame)
	frame:SetTopLevel(level)
	if frame.frame and frame.frame.real then frame.frame.real:SetPriority(level) end
	frame:PauseLayout()
	return frame
end

function View:RefreshLabels()
	self.gridText:SetText(string.format(self:Text("grid"), self.mode:GetOption("grid")))
	self.lineText:SetText(string.format(self:Text("line"), self.mode:GetOption("line")))
end

function View:PlaceHud(saved)
	local sw, sh, sx, sy = lib.Screen()
	local x, y = math.floor((sw * sx - HUD_WIDTH) / 2), math.floor(sh * sy * 0.37)
	if saved then x, y = math.floor(saved.x * sx), math.floor(saved.y * sy) end
	self.hud:SetPosition(x, y)
	self.hudX, self.hudY = x, y
	self:ClampHud()
end

function View:ClampHud()
	local frame = self.hud
	if not frame then return end
	local sw, sh, sx, sy = lib.Screen()
	local stub = frame.frame
	local x, y = (stub and stub.x) or self.hudX, (stub and stub.y) or self.hudY
	local clampedX = math.max(0, math.min(x, sw * sx - frame:GetWidth()))
	local clampedY = math.max(0, math.min(y, sh * sy - frame:GetHeight()))
	if clampedX ~= x or clampedY ~= y then frame:SetPosition(clampedX, clampedY) end
	if x == self.hudX and y == self.hudY then self.hudX, self.hudY = clampedX, clampedY end
end

function View:Open()
	local host, mode = self.mode.host, self.mode
	local f = self:Window(HUD_WIDTH, 9000, function() mode:Exit() end)
	self.hud = f
	f:SetTitle(self:Text("title"))
	f:SetStatusText("")
	for paragraph in (self:Text("instructions") .. "\n"):gmatch("(.-)\n") do
		local line = ""
		for word in paragraph:gmatch("%S+") do
			local candidate = line == "" and word or (line .. " " .. word)
			local _, length = candidate:gsub("[^\128-\191]", "")
			if line ~= "" and length > 57 then self:Label(f, line); line = word
			else line = candidate end
		end
		self:Label(f, line)
	end
	local function stepper(key, labelWidth, step, low, high)
		local label = self:Label(f, "", labelWidth)
		local function adjust(delta)
			local value = math.max(low, math.min(high, mode:GetOption(key) + delta))
			if value ~= mode:GetOption(key) then mode:SetOption(key, value) end
			self:RefreshLabels()
		end
		self:Button(f, "-", 28, function() adjust(-step) end)
		self:Button(f, "+", 28, function() adjust(step) end)
		return label
	end
	self.gridText = stepper("grid", 150, 8, 16, 256)
	self:Label(f, "", 20)
	self.lineText = stepper("line", 130, 1, 1, 5)
	local sticky = self.gui:Create("CheckBox")
	sticky:SetFullWidth(true)
	f:AddChild(sticky)
	sticky:SetLabel(self:Text("sticky"))
	sticky:SetValue(mode:GetOption("sticky"))
	sticky:SetCallback("OnValueChanged", function(_, _, value) mode:SetOption("sticky", value == true) end)
	if host.finishSession then
		self:Button(f, self:Text("reset"), 1 / 3, function() mode:Reset(true) end)
		self:Button(f, self:Text("cancel"), 1 / 3, function() mode:Exit() end)
		self:Button(f, self:Text("apply"), 1 / 3, function() mode:Exit(true) end)
	else
		self:Button(f, self:Text("reset"), 0.5, function() mode:Reset(true) end)
		self:Button(f, self:Text("done"), 0.5, function() mode:Exit() end)
	end
	self:RefreshLabels()
	f:ResumeLayout()
	f:DoLayout()
	self:PlaceHud(host.readHud and host.readHud())
end

function View:ResetHud()
	if self.mode.host.resetHud then self.mode.host.resetHud() end
	if self.hud then self:PlaceHud() end
end

function View:ClosePopup()
	if not self.popup then return end
	local f = self.popup
	self.popup = nil
	self.anchorTarget, self.anchorSide = nil, nil
	self.gui:Release(f)
end

function View:Close(savePosition)
	self:ClosePopup()
	if not self.hud then return end
	local f = self.hud
	self.hud = nil
	local write, stub = self.mode.host.saveHud, f.frame
	if savePosition and write and stub and stub.x and stub.y and (stub.x ~= self.hudX or stub.y ~= self.hudY) then
		local _, _, sx, sy = lib.Screen()
		write({ x = math.floor(stub.x / sx), y = math.floor(stub.y / sy) })
	end
	self.gui:Release(f)
end

function View:AddAnchorControls(parent)
	local mode, anchors = self.mode, self.mode.host.anchors
	local target = self.gui:Create("Dropdown")
	target:SetFullWidth(true)
	target:SetLabel(self:Text("anchor"))
	parent:AddChild(target)
	local side = self.gui:Create("Dropdown")
	side:SetFullWidth(true)
	side:SetLabel(self:Text("side"))
	parent:AddChild(side)
	local names = {}
	for _, key in ipairs(ANCHOR_SIDES) do names[key] = self:Text(key) end
	side:SetList(names, ANCHOR_SIDES)
	target:SetCallback("OnValueChanged", function(_, _, value)
		local entry = mode.selected
		if not entry then return end
		local id = entry.target.id
		local _, currentSide = anchors.get(id)
		mode:CancelDrag(true)
		anchors.set(id, value ~= "" and value or nil, currentSide or "bottom")
		self:RefreshAnchors(entry)
	end)
	side:SetCallback("OnValueChanged", function(_, _, value)
		local entry = mode.selected
		if not entry then return end
		local id = entry.target.id
		local parentId = anchors.get(id)
		mode:CancelDrag(true)
		anchors.set(id, parentId, value)
		self:RefreshAnchors(entry)
	end)
	self.anchorTarget, self.anchorSide = target, side
end

function View:RefreshAnchors(entry)
	if not self.anchorTarget then return end
	local anchors = self.mode.host.anchors
	local id = entry.target.id
	local parent, side = anchors.get(id)
	local names, order = anchors.choices(id)
	names[""] = self:Text("none")
	table.insert(order, 1, "")
	if parent and not names[parent] then
		names[parent] = parent
		order[#order + 1] = parent
	end
	self.anchorTarget:SetList(names, order)
	self.anchorTarget:SetValue(parent or "")
	self.anchorSide:SetValue(side or "bottom")
	self.anchorSide:SetDisabled(parent == nil)
end

function View:Select(entry)
	local mode = self.mode
	if not self.popup then
		local f = self:Window(POPUP_WIDTH, 9100, function() self:ClosePopup() end)
		self.popup = f
		self:Button(f, self:Text("reset"), 1, function() mode:Reset(false) end)
		self:Button(f, "<", 0.25, function() mode:Nudge(-1, 0) end)
		self:Button(f, "^", 0.25, function() mode:Nudge(0, -1) end)
		self:Button(f, "v", 0.25, function() mode:Nudge(0, 1) end)
		self:Button(f, ">", 0.25, function() mode:Nudge(1, 0) end)
		if mode.host.anchors then self:AddAnchorControls(f) end
		f:ResumeLayout()
		f:DoLayout()
	end
	self:RefreshAnchors(entry)
	self:UpdateSelection(entry)
end

function View:UpdateSelection(entry)
	local f, rect = self.popup, entry.rect
	if not f or not rect then return end
	f:SetTitle(entry.target.label)
	f:SetStatusText(string.format("X: %d   Y: %d", math.floor(rect.x + 0.5), math.floor(rect.y + 0.5)))
	local sw, sh, sx, sy = lib.Screen()
	local pw, ph = f:GetWidth() / sx, f:GetHeight() / sy
	local cx, cy = rect.x + rect.w / 2, rect.y + rect.h / 2
	local x = cx - pw / 2
	if cx <= sw / 3 then x = rect.x elseif cx >= sw * 2 / 3 then x = rect.x + rect.w - pw end
	local below, above = rect.y + rect.h + POPUP_GAP, rect.y - ph - POPUP_GAP
	local y = below
	if (cy >= sh / 2 and above >= 0) or below + ph > sh then y = above end
	x = math.max(0, math.min(x, sw - pw))
	y = math.max(0, math.min(y, sh - ph))
	f:SetPosition(math.floor(x * sx), math.floor(y * sy))
end
