-- Olympus FX Lab: a sandbox for the shadow target effect.  Every value of the effect's target-frame
-- art and of its message box sits on a slider or in a field; changes show at once on the target
-- frame and in the lab's own preview.  Export opens a copyable box with the values; Import reads
-- such a box back.  Standalone: it needs no other addon and sends nothing to anyone.
local ADDON, lab = ...

local HEADER = "Olympus FX Lab 1"
local MASK = "Interface\\CharacterFrame\\TempPortraitAlphaMask"
local PLACEHOLDER_CLUE = "Elwynn Forest  |  41.2, 65.8"

-- The values the effect ships with.  Section rows only label the list.
local SPEC = {
	{ section = "Target frame art" },
	{ key = "atlas", kind = "text", label = "Atlas", default = "UI-HUD-UnitFrame-Target-PortraitOn-Boss-Gold-Winged" },
	{ key = "artX", kind = "num", label = "Offset X", min = -80, max = 80, step = 1, default = 11 },
	{ key = "artY", kind = "num", label = "Offset Y", min = -80, max = 80, step = 1, default = -4 },
	{ key = "artScale", kind = "num", label = "Scale", min = 0.5, max = 2, step = 0.01, default = 1 },
	{ key = "mainOn", kind = "bool", label = "Dark layer", default = true },
	{ key = "main", kind = "color", label = "Dark layer colour", default = { 0.12, 0.14, 0.17, 1 } },
	{ key = "lightOn", kind = "bool", label = "Light layer", default = true },
	{ key = "light", kind = "color", label = "Light layer colour", default = { 0.20, 0.32, 0.40, 0.75 } },
	{ key = "lightAdd", kind = "bool", label = "Light layer glows (additive blend)", default = true },
	{ section = "Portrait shade" },
	{ key = "portOn", kind = "bool", label = "Portrait shade", default = true },
	{ key = "portSize", kind = "num", label = "Size", min = 20, max = 120, step = 1, default = 58 },
	{ key = "portX", kind = "num", label = "Offset X", min = -160, max = 40, step = 1, default = -26 },
	{ key = "portY", kind = "num", label = "Offset Y", min = -80, max = 20, step = 1, default = -19 },
	{ key = "port", kind = "color", label = "Portrait colour", default = { 0.035, 0.04, 0.055, 1 } },
	{ key = "portDesat", kind = "bool", label = "Black and white", default = true },
	{ key = "portMask", kind = "bool", label = "Round mask", default = true },
	{ section = "Message box" },
	{ key = "msgW", kind = "num", label = "Width", min = 200, max = 1200, step = 1, default = 660 },
	{ key = "msgH", kind = "num", label = "Height", min = 30, max = 300, step = 1, default = 92 },
	{ key = "msgX", kind = "num", label = "Offset X", min = -900, max = 900, step = 1, default = 0 },
	{ key = "msgY", kind = "num", label = "Offset Y", min = -600, max = 600, step = 1, default = 145 },
	{ key = "msgBg", kind = "color", label = "Background", default = { 0.015, 0.02, 0.03, 0.90 } },
	{ key = "msgTop", kind = "color", label = "Top line", default = { 0.52, 0.38, 0.21, 0.85 } },
	{ key = "msgBottom", kind = "color", label = "Bottom line", default = { 0.20, 0.32, 0.40, 0.75 } },
	{ key = "textColor", kind = "color", label = "Caption colour", default = { 0.88, 0.82, 0.69, 1 } },
	{ key = "textSize", kind = "num", label = "Caption size", min = 8, max = 40, step = 1, default = 16, font = "GameFontNormalLarge" },
	{ key = "caption", kind = "text", label = "Caption", default = "A shadow falls over you." },
	{ key = "clueColor", kind = "color", label = "Location colour", default = { 0.44, 0.58, 0.66, 1 } },
	{ key = "clueSize", kind = "num", label = "Location size", min = 6, max = 30, step = 1, default = 10, font = "GameFontHighlightSmall" },
	{ key = "clue", kind = "text", label = "Location line", default = "", hint = "empty = your target's map and coordinates" },
	{ key = "displayFor", kind = "num", label = "Shown for (seconds)", min = 0.5, max = 10, step = 0.1, default = 2.5 },
}
local COLOR_STEP = { min = 0, max = 1, step = 0.005 }
local BYKEY = {}
for _, s in ipairs(SPEC) do if s.key then BYKEY[s.key] = s end end

local db, V -- OlympusFxLabDB and its values
local win, mock, live, msg, box
local controls, swatches = {}, {}
local updating, playing, generation, pendingLive = false, false, 0, false
local status

-- Helpers ---------------------------------------------------------------------------------------

local function Copy(v)
	if type(v) ~= "table" then return v end
	local t = {}
	for i, x in ipairs(v) do t[i] = x end
	return t
end

local function Decimals(step)
	if step >= 1 then return 0 elseif step >= 0.1 then return 1 elseif step >= 0.01 then return 2 end
	return 3
end

local function Fmt(x, step) return ("%." .. Decimals(step) .. "f"):format(x) end

local function Round(x, step) return tonumber(Fmt(math.floor(x / step + 0.5) * step, step)) end

local function Clamp(x, lo, hi) if x < lo then return lo elseif x > hi then return hi end return x end

-- Typed numbers may leave the slider's range (the slider then rests at its end), within sane limits.
local function CleanNum(spec, n)
	n = Clamp(n, -5000, 5000)
	if spec.key == "portSize" or spec.key == "msgW" or spec.key == "msgH" or spec.key == "textSize"
		or spec.key == "clueSize" then n = math.max(1, n) end
	if spec.key == "artScale" then n = Clamp(n, 0.05, 10) end
	if spec.key == "displayFor" then n = Clamp(n, 0.1, 60) end
	return n
end

local function Defaults()
	local t = {}
	for _, s in ipairs(SPEC) do if s.key then t[s.key] = Copy(s.default) end end
	return t
end

local function ValidColor(c)
	if type(c) ~= "table" then return false end
	for i = 1, 4 do if type(c[i]) ~= "number" then return false end end
	return true
end

local function Load(saved)
	local values = Defaults()
	if type(saved) ~= "table" then return values end
	for key, spec in pairs(BYKEY) do
		local v = saved[key]
		if spec.kind == "num" and type(v) == "number" then values[key] = CleanNum(spec, v)
		elseif spec.kind == "color" and ValidColor(v) then values[key] = Copy(v)
		elseif spec.kind == "bool" and type(v) == "boolean" then values[key] = v
		elseif spec.kind == "text" and type(v) == "string" then values[key] = v end
	end
	return values
end

-- The same test as Olympus: the gamepad UI hides the effect.
local function GamepadUI()
	local current = C_InputInterfaceStyle and C_InputInterfaceStyle.GetCurrentStyle
	local gamepad = Enum and Enum.InputDeviceInterfaceType and Enum.InputDeviceInterfaceType.Gamepad
	if not current or gamepad == nil then return false end
	local ok, style = pcall(current)
	return ok and style == gamepad
end

lab.GamepadUI = GamepadUI

local function TargetContainer()
	local tf = rawget(_G, "TargetFrame")
	return type(tf) == "table" and type(tf.TargetFrameContainer) == "table" and tf.TargetFrameContainer or nil
end

local function SetAtlasSafe(texture, name)
	if type(texture.SetAtlas) ~= "function" or type(name) ~= "string" or name == "" then return false end
	local ok, loaded = pcall(texture.SetAtlas, texture, name, true)
	return ok and loaded ~= false
end

local function AtlasKnown(name)
	if C_Texture and type(C_Texture.GetAtlasInfo) == "function" then
		local ok, info = pcall(C_Texture.GetAtlasInfo, name)
		return ok and info ~= nil
	end
	return true
end

local function UnitThere(unit) return type(UnitExists) == "function" and UnitExists(unit) end

-- The target's map and coordinates, as the effect's location line shows them.
local function Coordinates()
	local C = C_Map
	if type(C) ~= "table" or type(C.GetBestMapForUnit) ~= "function" or type(C.GetPlayerMapPosition) ~= "function" then return nil end
	local okMap, mapID = pcall(C.GetBestMapForUnit, "target")
	if not okMap or type(mapID) ~= "number" then return nil end
	local okPos, pos = pcall(C.GetPlayerMapPosition, mapID, "target")
	if not okPos or type(pos) ~= "table" or type(pos.GetXY) ~= "function" then return nil end
	local okXY, x, y = pcall(pos.GetXY, pos)
	if not okXY or type(x) ~= "number" or type(y) ~= "number" or x <= 0 or y <= 0 or x > 1 or y > 1 then return nil end
	local name
	if type(C.GetMapInfo) == "function" then
		local okInfo, info = pcall(C.GetMapInfo, mapID)
		if okInfo and type(info) == "table" and type(info.name) == "string" then name = info.name end
	end
	local point = ("%.1f, %.1f"):format(x * 100, y * 100)
	return name and (name .. "  |  " .. point) or point
end

local function SetFontSize(fs, fontObject, size)
	local obj = rawget(_G, fontObject)
	if type(obj) ~= "table" or type(obj.GetFont) ~= "function" then return end
	local path, _, flags = obj:GetFont()
	if path then pcall(fs.SetFont, fs, path, size, flags or "") end
end

-- The effect's art ---------------------------------------------------------------------------------

-- One copy of the effect's target-frame layers on a frame covering `parent`.
local function BuildArt(parent)
	local v = {}
	v.frame = CreateFrame("Frame", nil, parent)
	v.frame:SetAllPoints(parent)
	v.frame:EnableMouse(false)
	v.main = v.frame:CreateTexture(nil, "OVERLAY", nil, 6)
	v.light = v.frame:CreateTexture(nil, "OVERLAY", nil, 7)
	v.portrait = v.frame:CreateTexture(nil, "OVERLAY", nil, 5)
	if type(v.frame.CreateMaskTexture) == "function" and type(v.portrait.AddMaskTexture) == "function" then
		local ok, mask = pcall(v.frame.CreateMaskTexture, v.frame)
		if ok and type(mask) == "table" and pcall(mask.SetTexture, mask, MASK, "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE") then
			v.mask = mask
		end
	end
	return v
end

local function ApplyArt(v, unit)
	local atlasOK = true
	for _, layer in ipairs({ { v.main, V.main, V.mainOn }, { v.light, V.light, V.lightOn } }) do
		local texture, color, on = layer[1], layer[2], layer[3]
		texture:ClearAllPoints()
		if on and SetAtlasSafe(texture, V.atlas) then
			local w, h = texture:GetSize()
			if w and w > 0 then texture:SetSize(w * V.artScale, h * V.artScale) end
			texture:SetPoint("TOPRIGHT", v.frame, "TOPRIGHT", V.artX, V.artY)
			texture:SetVertexColor(color[1], color[2], color[3], color[4])
			texture:Show()
		else
			texture:Hide()
			if on then atlasOK = false end
		end
	end
	if type(v.light.SetBlendMode) == "function" then v.light:SetBlendMode(V.lightAdd and "ADD" or "BLEND") end

	local p = v.portrait
	if V.portOn then
		p:ClearAllPoints()
		p:SetSize(V.portSize, V.portSize)
		p:SetPoint("TOPRIGHT", v.frame, "TOPRIGHT", V.portX, V.portY)
		if UnitThere(unit) and type(SetPortraitTexture) == "function" then pcall(SetPortraitTexture, p, unit, true) end
		if type(p.SetDesaturated) == "function" then p:SetDesaturated(V.portDesat) end
		p:SetVertexColor(V.port[1], V.port[2], V.port[3], V.port[4])
		if v.mask then
			v.mask:ClearAllPoints()
			v.mask:SetSize(V.portSize, V.portSize)
			v.mask:SetPoint("TOPRIGHT", v.frame, "TOPRIGHT", V.portX, V.portY)
			if V.portMask and not v.masked then
				v.masked = pcall(p.AddMaskTexture, p, v.mask)
			elseif not V.portMask and v.masked then
				pcall(p.RemoveMaskTexture, p, v.mask)
				v.masked = false
			end
		end
		p:Show()
	else
		p:Hide()
	end
	return atlasOK
end

local function BuildLive()
	local container = TargetContainer()
	if not container then return nil end
	if InCombatLockdown and InCombatLockdown() then pendingLive = true return nil end
	pendingLive = false
	live = BuildArt(container)
	live.frame:SetFrameStrata("HIGH")
	live.frame:Hide()
	return live
end

local function BuildMessage()
	msg = CreateFrame("Frame", nil, UIParent)
	msg:SetFrameStrata("DIALOG")
	msg:EnableMouse(false)
	msg.bg = msg:CreateTexture(nil, "BACKGROUND")
	msg.bg:SetAllPoints()
	msg.top = msg:CreateTexture(nil, "BORDER")
	msg.top:SetPoint("TOPLEFT", 8, -7); msg.top:SetPoint("TOPRIGHT", -8, -7); msg.top:SetHeight(1)
	msg.bottom = msg:CreateTexture(nil, "BORDER")
	msg.bottom:SetPoint("BOTTOMLEFT", 8, 7); msg.bottom:SetPoint("BOTTOMRIGHT", -8, 7); msg.bottom:SetHeight(1)
	msg.text = msg:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
	msg.text:SetPoint("TOPLEFT", msg, "TOPLEFT", 22, -19)
	msg.text:SetPoint("TOPRIGHT", msg, "TOPRIGHT", -22, -19)
	msg.text:SetJustifyH("CENTER")
	msg.text:SetJustifyV("MIDDLE")
	msg.clue = msg:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	msg.clue:SetPoint("BOTTOMLEFT", msg, "BOTTOMLEFT", 18, 15)
	msg.clue:SetPoint("BOTTOMRIGHT", msg, "BOTTOMRIGHT", -18, 15)
	msg.clue:SetJustifyH("CENTER")
	msg:Hide()
end

local function ApplyMessage()
	msg:SetSize(V.msgW, V.msgH)
	msg:ClearAllPoints()
	msg:SetPoint("CENTER", UIParent, "CENTER", V.msgX, V.msgY)
	local c = V.msgBg; msg.bg:SetColorTexture(c[1], c[2], c[3], c[4])
	c = V.msgTop; msg.top:SetColorTexture(c[1], c[2], c[3], c[4])
	c = V.msgBottom; msg.bottom:SetColorTexture(c[1], c[2], c[3], c[4])
	SetFontSize(msg.text, "GameFontNormalLarge", V.textSize)
	c = V.textColor; msg.text:SetTextColor(c[1], c[2], c[3], c[4])
	msg.text:SetText(V.caption)
	SetFontSize(msg.clue, "GameFontHighlightSmall", V.clueSize)
	c = V.clueColor; msg.clue:SetTextColor(c[1], c[2], c[3], c[4])
	msg.clue:SetText(V.clue ~= "" and V.clue or Coordinates() or PLACEHOLDER_CLUE)
end

local function UpdateStatus()
	if not status then return end
	local text
	if GamepadUI() then
		text = "|cffff8040Gamepad UI is on: the target overlay is paused, as in Olympus.|r"
	elseif not TargetContainer() then
		text = "|cffff8040This target frame has no container (another unit frame addon?): the effect cannot show on it.|r"
	elseif not AtlasKnown(V.atlas) then
		text = "|cffff8040Atlas not found on this client: " .. tostring(V.atlas) .. "|r"
	elseif pendingLive then
		text = "In combat: the overlay appears when combat ends."
	elseif not UnitThere("target") then
		text = "No target: target anyone (or yourself) to see it on the target frame."
	elseif (db and db.keepArt) or playing then
		text = "|cff80ff80Live on your target frame.|r"
	else
		text = "Press Play, or tick Keep art on target."
	end
	status:SetText(text)
end

local function UpdateLive()
	local wantArt = (db.keepArt or playing) and not GamepadUI()
	if wantArt and not live then BuildLive() end
	if live then
		if wantArt then ApplyArt(live, "target"); live.frame:Show() else live.frame:Hide() end
	end
	if db.keepMsg or playing then
		if not msg then BuildMessage() end
		ApplyMessage()
		msg:Show()
	elseif msg then
		msg:Hide()
	end
	UpdateStatus()
end

local function UpdateSwatches()
	for key, texture in pairs(swatches) do
		local c = V[key]
		texture:SetColorTexture(c[1], c[2], c[3], c[4])
	end
end

local function ApplyAll()
	if mock then ApplyArt(mock.art, "player") end
	UpdateSwatches()
	UpdateLive()
end

local function RefreshControls()
	updating = true
	for _, refresh in pairs(controls) do refresh() end
	updating = false
end

local function Set(key, value)
	V[key] = value
	ApplyAll()
end

-- Shows the art and the message for the effect's own time, then hides what is not kept.
local function Play()
	playing = true
	generation = generation + 1
	local current = generation
	UpdateLive()
	C_Timer.After(V.displayFor, function()
		if current ~= generation then return end
		playing = false
		UpdateLive()
	end)
end

-- Export and import ------------------------------------------------------------------------------

local function ExportText()
	local lines = { HEADER }
	for _, s in ipairs(SPEC) do
		if s.key then
			local v = V[s.key]
			if s.kind == "num" then lines[#lines + 1] = s.key .. "=" .. Fmt(v, s.step)
			elseif s.kind == "color" then lines[#lines + 1] = ("%s=%.3f, %.3f, %.3f, %.3f"):format(s.key, v[1], v[2], v[3], v[4])
			elseif s.kind == "bool" then lines[#lines + 1] = s.key .. "=" .. (v and "1" or "0")
			else lines[#lines + 1] = s.key .. "=" .. tostring(v) end
		end
	end
	return table.concat(lines, "\n")
end

-- Reads `key=value` lines; unknown keys and bad values are skipped and counted.
local function ImportText(text)
	local read, skipped = 0, 0
	for line in (tostring(text or "") .. "\n"):gmatch("([^\r\n]*)\r?\n") do
		local key, value = line:match("^%s*([%w_]+)%s*=%s*(.-)%s*$")
		local spec = key and BYKEY[key]
		if spec then
			local ok = false
			if spec.kind == "num" then
				local n = tonumber(value)
				if n then V[key] = CleanNum(spec, n); ok = true end
			elseif spec.kind == "color" then
				local c = {}
				for n in value:gmatch("[%d%.%-]+") do c[#c + 1] = tonumber(n) end
				if #c >= 3 and c[1] and c[2] and c[3] then
					V[key] = { Clamp(c[1], 0, 1), Clamp(c[2], 0, 1), Clamp(c[3], 0, 1), Clamp(c[4] or 1, 0, 1) }
					ok = true
				end
			elseif spec.kind == "bool" then
				local word = value:lower()
				V[key] = word == "1" or word == "true" or word == "yes" or word == "on"
				ok = true
			else
				V[key] = value
				ok = true
			end
			if ok then read = read + 1 else skipped = skipped + 1 end
		elseif key then
			skipped = skipped + 1
		end
	end
	return read, skipped
end

local function OpenBox(mode)
	if not box then
		box = CreateFrame("Frame", "OlympusFxLabCopy", UIParent, "BasicFrameTemplateWithInset")
		box:SetSize(520, 400)
		box:SetPoint("CENTER")
		box:SetFrameStrata("DIALOG")
		box:SetMovable(true); box:EnableMouse(true); box:SetClampedToScreen(true)
		box:RegisterForDrag("LeftButton")
		box:SetScript("OnDragStart", box.StartMoving)
		box:SetScript("OnDragStop", box.StopMovingOrSizing)
		tinsert(UISpecialFrames, "OlympusFxLabCopy")
		box.title = box:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
		box.title:SetPoint("TOP", 0, -6)
		box.hint = box:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
		box.hint:SetPoint("TOPLEFT", 16, -34); box.hint:SetPoint("TOPRIGHT", -16, -34)
		box.hint:SetJustifyH("LEFT")
		local back = box:CreateTexture(nil, "ARTWORK")
		back:SetColorTexture(0, 0, 0, 0.55)
		back:SetPoint("TOPLEFT", 12, -54); back:SetPoint("BOTTOMRIGHT", -30, 44)
		local sf = CreateFrame("ScrollFrame", "OlympusFxLabCopyScroll", box, "UIPanelScrollFrameTemplate")
		sf:SetPoint("TOPLEFT", 16, -58); sf:SetPoint("BOTTOMRIGHT", -34, 48)
		local eb = CreateFrame("EditBox", nil, sf)
		eb:SetMultiLine(true)
		eb:SetAutoFocus(false)
		eb:SetFontObject(ChatFontNormal)
		eb:SetSize(450, 290)
		eb:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
		if ScrollingEdit_OnCursorChanged then eb:SetScript("OnCursorChanged", ScrollingEdit_OnCursorChanged) end
		if ScrollingEdit_OnUpdate then eb:SetScript("OnUpdate", ScrollingEdit_OnUpdate) end
		sf:SetScrollChild(eb)
		sf:EnableMouse(true)
		sf:SetScript("OnMouseDown", function() eb:SetFocus() end)
		box.eb = eb
		local select = CreateFrame("Button", nil, box, "UIPanelButtonTemplate")
		select:SetSize(110, 22); select:SetPoint("BOTTOMLEFT", 14, 14); select:SetText("Select all")
		select:SetScript("OnClick", function() eb:SetFocus(); eb:HighlightText() end)
		box.apply = CreateFrame("Button", nil, box, "UIPanelButtonTemplate")
		box.apply:SetSize(110, 22); box.apply:SetPoint("BOTTOMRIGHT", -14, 14); box.apply:SetText("Apply")
		box.apply:SetScript("OnClick", function()
			local read, skipped = ImportText(eb:GetText())
			RefreshControls()
			ApplyAll()
			box.hint:SetText(("Applied %d value(s)%s."):format(read, skipped > 0 and (", skipped " .. skipped) or ""))
		end)
	end
	if mode == "export" then
		box.title:SetText("Export")
		box.hint:SetText("Ctrl+A, then Ctrl+C, and paste it to Daniel on Discord.")
		box.eb:SetText(ExportText())
		box.apply:Hide()
	else
		box.title:SetText("Import")
		box.hint:SetText("Paste an export here (Ctrl+V), then press Apply.")
		box.eb:SetText("")
		box.apply:Show()
	end
	box:Show()
	box.eb:SetFocus()
	if mode == "export" then box.eb:HighlightText() end
end

-- The lab window -----------------------------------------------------------------------------------

local function Label(parent, text, x, y, font)
	local fs = parent:CreateFontString(nil, "OVERLAY", font or "GameFontHighlightSmall")
	fs:SetPoint("TOPLEFT", x, y)
	fs:SetJustifyH("LEFT")
	fs:SetText(text)
	return fs
end

local function MakeSlider(parent, width, range)
	local s = CreateFrame("Slider", nil, parent)
	s:SetOrientation("HORIZONTAL")
	s:SetSize(width, 17)
	s:SetHitRectInsets(0, 0, -4, -4)
	s:SetMinMaxValues(range.min, range.max)
	s:SetValueStep(range.step)
	if s.SetObeyStepOnDrag then s:SetObeyStepOnDrag(true) end
	s:EnableMouse(true)
	local track = s:CreateTexture(nil, "BACKGROUND")
	track:SetColorTexture(0.02, 0.02, 0.03, 0.9)
	track:SetPoint("LEFT"); track:SetPoint("RIGHT"); track:SetHeight(6)
	local edge = s:CreateTexture(nil, "BORDER")
	edge:SetColorTexture(0.52, 0.38, 0.21, 0.6)
	edge:SetPoint("TOPLEFT", track, "BOTTOMLEFT"); edge:SetPoint("TOPRIGHT", track, "BOTTOMRIGHT"); edge:SetHeight(1)
	s:SetThumbTexture("Interface\\Buttons\\UI-SliderBar-Button-Horizontal")
	local thumb = s:GetThumbTexture()
	if thumb then thumb:SetSize(32, 32) end
	return s
end

local function MakeEdit(parent, width)
	local ok, e = pcall(CreateFrame, "EditBox", nil, parent, "InputBoxTemplate")
	if not ok or type(e) ~= "table" then
		e = CreateFrame("EditBox", nil, parent)
		local bg = e:CreateTexture(nil, "BACKGROUND")
		bg:SetAllPoints(); bg:SetColorTexture(0, 0, 0, 0.6)
	end
	e:SetSize(width, 20)
	e:SetAutoFocus(false)
	e:SetFontObject(GameFontHighlightSmall)
	e:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
	-- What was typed counts on Enter; leaving the field without Enter puts the value back.
	e:SetScript("OnEditFocusLost", function(self) if self.refresh then self.refresh() end end)
	return e
end

local function MakeCheck(parent, text, x, y)
	local c = CreateFrame("CheckButton", nil, parent, "UICheckButtonTemplate")
	c:SetSize(24, 24)
	c:SetPoint("TOPLEFT", x, y)
	local fs = parent:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	fs:SetPoint("LEFT", c, "RIGHT", 2, 1)
	fs:SetText(text)
	return c
end

local function MakeButton(parent, text, width, x, y, onClick)
	local b = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
	b:SetSize(width, 22)
	b:SetPoint("TOPLEFT", x, y)
	b:SetText(text)
	b:SetScript("OnClick", onClick)
	return b
end

-- A slider with a number field; `get`/`put` read and write the value it edits.
local function SliderPair(parent, range, x, y, sliderWidth, editWidth, get, put)
	local s = MakeSlider(parent, sliderWidth, range)
	s:SetPoint("TOPLEFT", x, y - 2)
	local e = MakeEdit(parent, editWidth)
	e:SetPoint("TOPLEFT", x + sliderWidth + 12, y)
	local function refresh()
		local was = updating
		updating = true
		s:SetValue(Clamp(get(), range.min, range.max))
		e:SetText(Fmt(get(), range.step))
		updating = was
	end
	e.refresh = refresh
	s:SetScript("OnValueChanged", function(_, value)
		if updating then return end
		put(Round(value, range.step))
		updating = true
		e:SetText(Fmt(get(), range.step))
		updating = false
	end)
	e:SetScript("OnEnterPressed", function(self)
		local n = tonumber(self:GetText())
		if n then put(n) end
		self:ClearFocus()
		refresh()
	end)
	return refresh
end

local function BuildRows(content)
	local y = -4
	for _, spec in ipairs(SPEC) do
		if spec.section then
			y = y - 6
			Label(content, spec.section, 4, y, "GameFontNormal")
			y = y - 22
		elseif spec.kind == "num" then
			Label(content, spec.label, 14, y - 3)
			controls[spec.key] = SliderPair(content, spec, 150, y, 270, 56,
				function() return V[spec.key] end,
				function(n) Set(spec.key, CleanNum(spec, n)) end)
			y = y - 26
		elseif spec.kind == "bool" then
			local c = MakeCheck(content, spec.label, 10, y + 2)
			c:SetScript("OnClick", function(self) Set(spec.key, self:GetChecked() and true or false) end)
			controls[spec.key] = function() c:SetChecked(V[spec.key]) end
			y = y - 24
		elseif spec.kind == "text" then
			Label(content, spec.label, 14, y - 3)
			local e = MakeEdit(content, 370)
			e:SetPoint("TOPLEFT", 156, y)
			local function refresh() e:SetText(V[spec.key] or "") end
			e.refresh = refresh
			e:SetScript("OnEnterPressed", function(self)
				Set(spec.key, self:GetText())
				self:ClearFocus()
			end)
			controls[spec.key] = refresh
			y = y - 24
			if spec.hint then
				Label(content, "|cff909090" .. spec.hint .. "|r", 156, y + 2)
				y = y - 16
			end
		elseif spec.kind == "color" then
			Label(content, spec.label, 14, y - 2)
			local swatch = content:CreateTexture(nil, "ARTWORK")
			swatch:SetSize(40, 14)
			swatch:SetPoint("TOPLEFT", 150, y - 2)
			local frameLine = content:CreateTexture(nil, "BORDER")
			frameLine:SetColorTexture(0.52, 0.38, 0.21, 0.8)
			frameLine:SetPoint("TOPLEFT", swatch, "TOPLEFT", -1, 1); frameLine:SetPoint("BOTTOMRIGHT", swatch, "BOTTOMRIGHT", 1, -1)
			swatches[spec.key] = swatch
			y = y - 22
			local channels = { "R", "G", "B", "A" }
			local refreshers = {}
			for i = 1, 4 do
				local col = (i - 1) % 2
				local x = 24 + col * 262
				if col == 0 and i > 1 then y = y - 24 end
				Label(content, channels[i], x, y - 3)
				refreshers[i] = SliderPair(content, COLOR_STEP, x + 14, y, 170, 50,
					function() return V[spec.key][i] end,
					function(n)
						local c = Copy(V[spec.key])
						c[i] = Clamp(n, 0, 1)
						Set(spec.key, c)
					end)
			end
			controls[spec.key] = function() for i = 1, 4 do refreshers[i]() end end
			y = y - 30
		end
	end
	return -y + 10
end

-- The lab's own preview: a copy of the target frame's border and portrait, with your portrait.
local function BuildMock(parent)
	local container = TargetContainer()
	local w, h = 232, 100
	if container then
		local cw, ch = container:GetSize()
		if cw and cw > 0 and ch and ch > 0 then w, h = cw, ch end
	end
	local m = { frame = CreateFrame("Frame", nil, parent) }
	m.frame:SetSize(w, h)
	local back = m.frame:CreateTexture(nil, "BACKGROUND", nil, -8)
	back:SetPoint("TOPLEFT", -6, 6); back:SetPoint("BOTTOMRIGHT", 22, -6)
	back:SetColorTexture(0.10, 0.12, 0.14, 0.9)
	local function CopyRegion(source, layer)
		if type(source) ~= "table" or type(source.GetPoint) ~= "function" then return nil end
		local copy = m.frame:CreateTexture(nil, layer)
		local atlas = type(source.GetAtlas) == "function" and source:GetAtlas() or nil
		if atlas then SetAtlasSafe(copy, atlas) end
		local sw, sh = source:GetSize()
		if sw and sw > 0 then copy:SetSize(sw, sh) end
		for i = 1, source:GetNumPoints() do
			local point, relative, relativePoint, x, y = source:GetPoint(i)
			if relative == container or relative == nil then copy:SetPoint(point, m.frame, relativePoint, x, y) end
		end
		if copy:GetNumPoints() == 0 then copy:Hide() return nil end
		return copy, atlas
	end
	if container then
		local portrait = CopyRegion(container.Portrait, "BACKGROUND")
		if portrait and type(SetPortraitTexture) == "function" then
			pcall(SetPortraitTexture, portrait, "player")
			if type(m.frame.CreateMaskTexture) == "function" and type(portrait.AddMaskTexture) == "function" then
				local ok, mask = pcall(m.frame.CreateMaskTexture, m.frame)
				if ok and type(mask) == "table" and pcall(mask.SetTexture, mask, MASK, "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE") then
					mask:SetAllPoints(portrait)
					pcall(portrait.AddMaskTexture, portrait, mask)
				end
			end
		end
		CopyRegion(container.FrameTexture, "BORDER")
	end
	m.art = BuildArt(m.frame)
	return m
end

local function BuildWindow()
	win = CreateFrame("Frame", "OlympusFxLabFrame", UIParent, "BasicFrameTemplateWithInset")
	win:SetSize(600, 660)
	local pos = db.pos
	if type(pos) == "table" and pos[1] then win:SetPoint(pos[1], UIParent, pos[2], pos[3], pos[4]) else win:SetPoint("CENTER", 0, 40) end
	win:SetFrameStrata("HIGH")
	win:SetMovable(true); win:EnableMouse(true); win:SetClampedToScreen(true)
	win:RegisterForDrag("LeftButton")
	win:SetScript("OnDragStart", win.StartMoving)
	win:SetScript("OnDragStop", function(self)
		self:StopMovingOrSizing()
		local point, _, relativePoint, x, y = self:GetPoint(1)
		db.pos = { point, relativePoint, x, y }
	end)
	tinsert(UISpecialFrames, "OlympusFxLabFrame")
	local title = win:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
	title:SetPoint("TOP", 0, -6)
	title:SetText("|cffe6c35cOlympus|r FX Lab")

	mock = BuildMock(win)
	mock.frame:SetPoint("TOPLEFT", 20, -40)
	Label(win, "|cff909090Preview with your own portrait|r", 20, -146)

	local x = 300
	MakeButton(win, "Play effect", 130, x, -36, Play)
	MakeButton(win, "Export", 130, x + 140, -36, function() OpenBox("export") end)
	local reset
	reset = MakeButton(win, "Reset all", 130, x + 140, -62, function()
		if not reset.armed then
			reset.armed = true
			reset:SetText("Sure? Click again")
			C_Timer.After(3, function() reset.armed = false; reset:SetText("Reset all") end)
			return
		end
		reset.armed = false
		reset:SetText("Reset all")
		V = Defaults()
		db.values = V
		RefreshControls()
		ApplyAll()
	end)
	MakeButton(win, "Import", 130, x, -62, function() OpenBox("import") end)
	local keepArt = MakeCheck(win, "Keep art on target", x - 2, -90)
	keepArt:SetChecked(db.keepArt)
	keepArt:SetScript("OnClick", function(self) db.keepArt = self:GetChecked() and true or false; UpdateLive() end)
	local keepMsg = MakeCheck(win, "Keep message on screen", x + 138, -90)
	keepMsg:SetChecked(db.keepMsg)
	keepMsg:SetScript("OnClick", function(self) db.keepMsg = self:GetChecked() and true or false; UpdateLive() end)
	status = win:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	status:SetPoint("TOPLEFT", x, -120); status:SetWidth(280)
	status:SetJustifyH("LEFT")

	MakeButton(win, "Panel designer", 126, 165, -139, function()
		if lab.OpenPanels(db) then win:Hide() end
	end)

	MakeButton(win, "Interface studio", 125, 300, -139, function()
		if lab.OpenStudio(db) then win:Hide() end
	end)

	local divider = win:CreateTexture(nil, "ARTWORK")
	divider:SetColorTexture(0.52, 0.38, 0.21, 0.6)
	divider:SetPoint("TOPLEFT", 12, -164); divider:SetPoint("TOPRIGHT", -12, -164); divider:SetHeight(1)

	local sf = CreateFrame("ScrollFrame", "OlympusFxLabScroll", win, "UIPanelScrollFrameTemplate")
	sf:SetPoint("TOPLEFT", 12, -170)
	sf:SetPoint("BOTTOMRIGHT", -32, 10)
	local content = CreateFrame("Frame", nil, sf)
	content:SetSize(550, 10)
	sf:SetScrollChild(content)
	content:SetHeight(BuildRows(content))

	win:SetScript("OnShow", function() RefreshControls(); ApplyAll() end)
	win:Hide()
end

local function Toggle()
	if not db then return end
	if not win then BuildWindow() end
	if win:IsShown() then win:Hide() else win:Show() end
end

-- Events -----------------------------------------------------------------------------------------

local events = CreateFrame("Frame")
events:RegisterEvent("ADDON_LOADED")
events:RegisterEvent("PLAYER_TARGET_CHANGED")
events:RegisterEvent("UNIT_PORTRAIT_UPDATE")
events:RegisterEvent("PLAYER_REGEN_ENABLED")
events:SetScript("OnEvent", function(_, event, arg1)
	if event == "ADDON_LOADED" then
		if arg1 ~= ADDON then return end
		OlympusFxLabDB = type(OlympusFxLabDB) == "table" and OlympusFxLabDB or {}
		db = OlympusFxLabDB
		-- The caption sizes start at the client's own font sizes, so the defaults match the effect.
		for _, s in ipairs(SPEC) do
			local obj = s.font and rawget(_G, s.font)
			if type(obj) == "table" and type(obj.GetFont) == "function" then
				local _, size = obj:GetFont()
				if type(size) == "number" and size > 0 then s.default = math.floor(size + 0.5) end
			end
		end
		V = Load(db.values)
		db.values = V
		if DEFAULT_CHAT_FRAME then DEFAULT_CHAT_FRAME:AddMessage("|cffe6c35cOlympus|r FX Lab loaded: type /fxlab to open it.") end
		return
	end
	if not db then return end
	if event == "PLAYER_REGEN_ENABLED" then
		if pendingLive then UpdateLive() end
	elseif event == "PLAYER_TARGET_CHANGED" or (event == "UNIT_PORTRAIT_UPDATE" and arg1 == "target") then
		if live and live.frame:IsShown() then ApplyArt(live, "target") end
		if msg and msg:IsShown() then ApplyMessage() end
		UpdateStatus()
	end
end)

SLASH_OLYMPUSFXLAB1 = "/fxlab"
SLASH_OLYMPUSFXLAB2 = "/olyfx"
SlashCmdList.OLYMPUSFXLAB = function(input)
	if (input or ""):lower():match("^%s*panels%s*$") then
		if db and lab.OpenPanels(db) and win then win:Hide() end
	elseif (input or ""):lower():match("^%s*interface%s*$") then
		if db and lab.OpenStudio(db) and win then win:Hide() end
	else lab.CloseStudio(); Toggle() end
end
