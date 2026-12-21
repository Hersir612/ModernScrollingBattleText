-- SPDX-License-Identifier: GPL-3.0-or-later
-- Run the shipping scripts in manifest order, including the native AceGUI
-- backend. Only engine objects are simulated here.
local here = arg[0]:gsub("[^/]*$", "")
local B = dofile(here .. "bootstrap.lua")
local root = B.SRC .. "../"
local function read(path)
	local file = assert(io.open(root .. path, "rb"))
	local text = file:read("*a")
	file:close()
	return (text:gsub("<!%-%-.-%-%->", ""))
end

-- Resolve actual host and child names from the shipped templates, so a
-- missing template cannot be hidden by fabricating every requested child.
local function template(path)
	local xml = read(path)
	local desc = { name = assert(xml:match("<Name>(.-)</Name>"), path), children = {} }
	local dir = path:match("^.*/")
	local children = xml:match("<Children>(.-)</Children>") or ""
	for href in children:gmatch('href="([^"#]+)') do
		local child = template(dir .. href)
		assert(not desc.children[child.name], "duplicate child " .. child.name)
		desc.children[child.name] = child
	end
	return desc
end

function apitype(v) return type(v) end
local function widget(desc)
	local w, children = B.mkWidget(desc.name), {}
	function w:GetWidgetDesc() return desc end
	function w:GetChildUnchecked(name)
		local d = desc.children[name]
		if not d then return nil end
		if not children[name] then children[name] = self:CreateChildByDesc(d) end
		return children[name]
	end
	function w:CreateChildByDesc(d)
		local child = widget(d)
		child._parent = self
		return child
	end
	function w:CreateWidgetByDesc(d) return widget(d) end
	function w:SetPriority(p) self.priority = p end
	function w:SetText(text) self._text = text end
	function w:SetStepsCount(n) self.steps = n end
	function w:SetPos(pos) self.pos = pos end
	function w:GetPos() return self.pos or 0 end
	function w:SetMaxSize(n) self.limit = n end
	function w:RemoveItems() self.rows = {} end
	function w:PushBack(row) self.rows[row] = true end
	function w:Remove(row) self.rows[row] = nil end
	function w:GetElementCount()
		local n = 0
		for _ in pairs(self.rows) do n = n + 1 end
		return n
	end
	function w:ForceReposition() end
	function w:GetRealRect() return { x1 = 0, y1 = 0, x2 = self._pl.sizeX * 2, y2 = self._pl.sizeY * 2 } end
	return w
end

local form = read("Widgets/MainForm.(WidgetForm).xdb")
local host = template("Widgets/" .. assert(form:match('href="(AceGUI/AceGUIHost.-%.xdb)')))
mainForm._cAceGUIHost = widget(host)
local manifest = read("AddonDesc.(UIAddon).xdb")
local count = 0
for path in manifest:match("<ScriptFileRefs>(.-)</ScriptFileRefs>"):gmatch('href="(.-%.lua)"') do
	if path:find("^Scripts/Libs/Ace/") then count = count + 1 end
	assert(loadfile(root .. path))()
end
assert(count == 25)
local dialog = LibStub("AceConfigDialog-Allods")
local app, options = "ModernSBT", MikSBT.Options
options.Open()
local frame = assert(dialog.OpenFrames[app])
assert(frame.frame.real and frame.frame.real:IsVisible())
local function find(w, kind)
	if w.type == kind then return w end
	for _, child in ipairs(w.children or {}) do
		local match = find(child, kind)
		if match then return match end
	end
end

local tabs = assert(find(frame, "TabGroup"))
assert(#tabs.frame.tabs == 7)
for _, tab in ipairs(tabs.frame.tabs) do
	B.reactions.acegui_tab_click({ active = true, widget = tab.widget })
	assert(tabs:GetSelected() == tab.value and #tabs.children > 0, tab.value)
	local scroll = find(tabs, "ScrollFrame")
	if scroll then assert(scroll.frame.real and scroll.frame.real:GetElementCount() > 0, tab.value) end
	assert(tabs.children[1].frame.real and #tabs.children[1].children > 0, tab.value)
	B.runDelayed()
end

-- A 2x render scale halves the pointer delta. A cancelled drag ignores
-- queued motion, and the editor keeps its position when it rebuilds.
local stub = frame.frame
local handle = assert(stub._dragBar)
local x, y = stub.x, stub.y
B.fire("EVENT_DND_PICK_ATTEMPT", { srcWidget = handle, posX = 100, posY = 100 })
B.fire("EVENT_DND_DRAG_TO", { srcWidget = handle, posX = 140, posY = 120 })
assert(stub.x == x + 20 and stub.y == y + 10)
B.fire("EVENT_DND_DRAG_CANCELLED", {})
B.fire("EVENT_DND_DRAG_TO", { srcWidget = handle, posX = 180, posY = 160 })
assert(stub.x == x + 20 and stub.y == y + 10)
options.Open()
local reopened = dialog.OpenFrames[app].frame
assert(reopened.real and reopened.x == x + 20 and reopened.y == y + 10)
options.Close()
B.runDelayed()
assert(not dialog.OpenFrames[app])
assert(not next(LibStub("AceGUI-Allods").AllodsBackend._scrollUsed))
print("AceGUI and AceConfigDialog OK: 25 LibAce scripts, seven tabs, scaled drag, cancellation and reopen")
