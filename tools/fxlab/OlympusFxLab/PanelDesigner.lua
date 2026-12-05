local _, lab = ...
local M = lab.PanelLayout
local editor, canvas, info, transfer, entry, apply, grip
local fields, views = {}, {}
local items, selected, gesture, styleButton
local function label(parent, x, y, value, font)
	local f = parent:CreateFontString(nil, "OVERLAY", font or "GameFontNormalSmall")
	f:SetPoint("TOPLEFT", x, -y)
	f:SetText(value)
	return f
end
local function button(parent, x, y, w, text, click)
	local b = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
	b:SetSize(w, 24)
	b:SetPoint("TOPLEFT", x, -y)
	b:SetText(text)
	b:SetScript("OnClick", click)
	return b
end
local function fill(parent, r,g,b,a)
	local t = parent:CreateTexture(nil, "BACKGROUND")
	t:SetAllPoints()
	t:SetColorTexture(r,g,b,a)
	return t
end
local function edge(parent, point, relative, w, h)
	local t = parent:CreateTexture(nil, "OVERLAY")
	t:SetPoint(point)
	t:SetPoint(relative)
	if w then t:SetWidth(w) else t:SetHeight(h) end
	t:SetColorTexture(1, 0.78, 0.22, 1)
	return t
end
local function literal(s) return (s:gsub("|","||")) end
local refresh
local function cursor()
	local x,y = GetCursorPosition()
	local scale = canvas:GetEffectiveScale()
	return x/scale, y/scale
end
local function start(index, resize)
	if lab.GamepadUI() then editor:Hide(); return end
	selected = index
	local o = items[index]
	local x,y = cursor()
	gesture = { x=x, y=y, original=M.Copy(o), resize=resize }
	refresh()
end
local function place(view,o)
	view:ClearAllPoints()
	view:SetPoint("TOPLEFT", canvas, "TOPLEFT", o.x,-o.y)
	view:SetSize(o.w,o.h)
end
local function move()
	if not gesture then return end
	local x,y = cursor()
	local dx,dy = x-gesture.x,gesture.y-y
	local base, o = gesture.original, items[selected]
	if gesture.resize then
		M.Place(o,base.x,base.y,math.min(M.width-base.x,base.w+dx),math.min(M.height-base.y,base.h+dy))
	else M.Place(o,base.x+dx,base.y+dy,base.w,base.h) end
	place(views[selected],o)
end
local function stop()
	if gesture then move(); gesture=nil; refresh() end
end
local function newView(i)
	local v = CreateFrame("Button",nil,canvas,"BackdropTemplate")
	v:RegisterForDrag("LeftButton")
	v:SetScript("OnMouseDown",function() selected=i; refresh() end)
	v:SetScript("OnDragStart",function() start(i,false) end)
	v:SetScript("OnDragStop",stop)
	v.bg = v:CreateTexture(nil,"BACKGROUND")
	v.bg:SetAllPoints()
	v.art = v:CreateTexture(nil,"ARTWORK")
	v.art:SetAllPoints()
	v.text = v:CreateFontString(nil,"OVERLAY","GameFontNormal")
	v.text:SetPoint("TOPLEFT",5,-3)
	v.text:SetPoint("BOTTOMRIGHT",-5,3)
	v.edges = {edge(v,"TOPLEFT","TOPRIGHT",nil,1),edge(v,"BOTTOMLEFT","BOTTOMRIGHT",nil,1),
		edge(v,"TOPLEFT","BOTTOMLEFT",1),edge(v,"TOPRIGHT","BOTTOMRIGHT",1)}
	return v
end
local function draw(i,o)
	local v = views[i] or newView(i)
	views[i]=v
	place(v,o)
	v:SetFrameLevel(canvas:GetFrameLevel()+i)
	v:Show()
	v.bg:Hide()
	v.art:Hide()
	v.text:SetText("")
	local kind=o.kind
	v:SetBackdrop(nil)
	v.text:SetFontObject(GameFontNormal)
	if kind=="panel" then
		local bg = o.style=="parchment" and "Interface\\QuestFrame\\QuestBG"
			or "Interface\\DialogFrame\\UI-DialogBox-Background"
		local border = o.style=="tooltip" and "Interface\\Tooltips\\UI-Tooltip-Border"
			or "Interface\\DialogFrame\\UI-DialogBox-Border"
		v:SetBackdrop({bgFile=bg, edgeFile=border, edgeSize=12, insets={left=4,right=4,top=4,bottom=4}})
	elseif kind=="button" then
		v.bg:SetTexture(o.style=="stone" and "Interface\\Buttons\\UI-Quickslot2" or "Interface\\Buttons\\UI-Panel-Button-Up")
		v.bg:Show()
	elseif kind=="text" then
		v.text:SetFontObject(o.style=="heading" and GameFontNormalLarge or o.style=="body" and GameFontHighlight or GameFontNormal)
	end
	if kind=="texture" or kind=="atlas" then
		v.art:SetTexture(nil)
		local ok
		if kind=="texture" then
			ok = v.art:SetTexture(tonumber(o.value) or o.value)
		elseif C_Texture and C_Texture.GetAtlasInfo and C_Texture.GetAtlasInfo(o.value) then
			v.art:SetAtlas(o.value,false)
			ok=true
		end
		v.art:SetDesaturated(o.style=="muted")
		if ok then v.art:Show() else v.text:SetText("Art unavailable") end
	else
		v.text:SetJustifyH(kind=="button" and "CENTER" or "LEFT")
		v.text:SetJustifyV(kind=="panel" and "TOP" or "MIDDLE")
		v.text:SetText(literal(o.value))
	end
	for _,t in ipairs(v.edges) do t:SetShown(i==selected) end
end
refresh = function()
	for i,o in ipairs(items) do draw(i,o) end
	for i=#items+1,#views do views[i]:Hide() end
	local o = items[selected]
	for key,field in pairs(fields) do field:SetText(o and tostring(o[key]) or "") end
	styleButton:SetText(o and ("Style: "..o.style) or "Style")
	if o then
		-- The grip owns mouse capture while resizing. Hiding it here ends that drag;
		-- its existing anchor already follows the layer as move() changes its size.
		if not (gesture and gesture.resize) then
			grip:ClearAllPoints()
			grip:SetPoint("BOTTOMRIGHT",views[selected],"BOTTOMRIGHT")
			grip:SetFrameLevel(canvas:GetFrameLevel()+M.limit+2)
		end
		grip:Show()
	else grip:Hide() end
	info:SetText(o and ("Layer %d of %d  ·  %s"):format(selected,#items,o.kind) or "Empty canvas")
end
local function add(kind)
	if #items>=M.limit then info:SetText("Maximum 48 layers."); return end
	local o = kind and M.NewItem(kind) or (items[selected] and M.Copy(items[selected]))
	if not o then return end
	if not kind then M.Place(o,o.x+12,o.y+12,o.w,o.h) end
	table.insert(items,o)
	selected=#items
	refresh()
end
local function selectLayer(delta, reorder)
	local index=selected+delta
	if not items[index] then return end
	if reorder then items[index],items[selected]=items[selected],items[index] end
	selected=index
	refresh()
end
local function property(key, x,y,w,caption)
	label(editor,x,y,caption)
	local f=CreateFrame("EditBox",nil,editor,"InputBoxTemplate")
	f:SetSize(w,24)
	f:SetPoint("TOPLEFT",x,-y-14)
	f:SetAutoFocus(false)
	f:SetMaxLetters(key=="value" and 512 or 5)
	f:SetScript("OnEscapePressed",function(self) self:ClearFocus(); refresh() end)
	f:SetScript("OnEnterPressed",function(self)
		local o=items[selected]
		if not o then self:ClearFocus(); return end
		local copy=M.Copy(o)
		copy[key]=self:GetText()
		if key~="value" then copy[key]=tonumber(copy[key]) end
		if not M.Valid(copy) then info:SetText("Invalid property. Esc restores it."); return end
		o[key]=copy[key]
		self:ClearFocus()
		refresh()
	end)
	fields[key]=f
end
local function openTransfer(importing)
	entry:SetText(importing and "" or M.Export(items))
	apply:SetShown(importing)
	transfer.hint:SetText(importing and "Paste a layout, then apply it to replace this canvas." or "Copy this layout to send it to Daniel.")
	transfer:Show()
	entry:SetFocus()
	entry:HighlightText()
end
local function build(db)
	editor=CreateFrame("Frame","OlympusFxLabPanels",UIParent,"BasicFrameTemplateWithInset")
	editor:SetSize(1000,564)
	editor:SetPoint("CENTER")
	editor:SetFrameStrata("DIALOG")
	editor:EnableMouse(true)
	label(editor,18,5,"Olympus FX Lab   /   Panel designer","GameFontNormal")
	local left=15
	for _,kind in ipairs({"panel","text","button","texture","atlas"}) do
		local k=kind
		button(editor,left,31,90,"+ "..kind,function() add(k) end)
		left=left+94
	end
	button(editor,505,31,132,"Interface studio",function() if lab.OpenStudio(db) then editor:Hide() end end)
	button(editor,790,31,93,"Import",function() openTransfer(true) end)
	button(editor,885,31,93,"Export",function() openTransfer(false) end)
	canvas=CreateFrame("Frame",nil,editor)
	canvas:SetPoint("TOPLEFT",15,-64)
	canvas:SetSize(M.width,M.height)
	fill(canvas,0.045,0.055,0.075,1)
	grip=CreateFrame("Button",nil,canvas,"UIPanelButtonTemplate")
	grip:SetSize(20,20)
	grip:SetText("+")
	grip:RegisterForDrag("LeftButton")
	grip:SetScript("OnDragStart",function() start(selected,true) end)
	grip:SetScript("OnDragStop",stop)
	info=label(editor,790,70,"")
	info:SetWidth(195)
	info:SetJustifyH("LEFT")
	button(editor,790,108,90,"Previous",function() selectLayer(-1,false) end)
	button(editor,886,108,90,"Next",function() selectLayer(1,false) end)
	button(editor,790,140,90,"Backward",function() selectLayer(-1,true) end)
	button(editor,886,140,90,"Forward",function() selectLayer(1,true) end)
	button(editor,790,172,90,"Duplicate",function() add(nil) end)
	button(editor,886,172,90,"Remove",function()
		if items[selected] then table.remove(items,selected); selected=math.min(#items,selected); refresh() end
	end)
	property("x",794,220,74,"Left")
	property("y",890,220,74,"Top")
	property("w",794,270,74,"Width")
	property("h",890,270,74,"Height")
	property("value",794,325,176,"Text / native art")
	styleButton=button(editor,790,380,187,"Style",function()
		local o=items[selected]
		if not o then return end
		local styles=M.styles[o.kind]
		for i,style in ipairs(styles) do
			if style==o.style then o.style=styles[i % #styles+1]; break end
		end
		refresh()
	end)
	local help=label(editor,790,420,"Drag a layer to move it. Drag its + corner to resize. Press Enter to apply each field.\n\nFor art, use a WoW atlas name, Interface texture path or file ID.")
	help:SetWidth(187)
	help:SetJustifyH("LEFT")
	transfer=CreateFrame("Frame",nil,editor,"BasicFrameTemplateWithInset")
	transfer:SetSize(670,390)
	transfer:SetPoint("CENTER")
	transfer:SetFrameLevel(editor:GetFrameLevel()+M.limit+12)
	transfer:EnableMouse(true)
	transfer.hint=label(transfer,18,32,"")
	local scroll=CreateFrame("ScrollFrame","OlympusFxLabPanelTransferScroll",transfer,"UIPanelScrollFrameTemplate")
	scroll:SetPoint("TOPLEFT",18,-68)
	scroll:SetPoint("BOTTOMRIGHT",-44,56)
	entry=CreateFrame("EditBox",nil,scroll)
	entry:SetMultiLine(true)
	entry:SetAutoFocus(false)
	entry:SetFontObject(ChatFontNormal)
	entry:SetSize(598,264)
	scroll:SetScrollChild(entry)
	entry:SetScript("OnEscapePressed",function() transfer:Hide() end)
	apply=button(transfer,16,344,110,"Apply layout",function()
		local imported,err=M.Import(entry:GetText())
		if not imported then transfer.hint:SetText(err); return end
		items=imported
		db.panelLayout=items
		selected=#items
		transfer:Hide()
		refresh()
	end)
	button(transfer,136,344,100,"Close",function() transfer:Hide() end)
	transfer:Hide()
	editor:SetScript("OnHide",function() gesture=nil; transfer:Hide() end)
	editor:SetScript("OnUpdate",move)
	editor:RegisterEvent("INPUT_DEVICE_INTERFACE_TRANSITION")
	editor:SetScript("OnEvent",function(_,_,style)
		if style==Enum.InputDeviceInterfaceType.Gamepad then editor:Hide() end
	end)
end
function lab.ClosePanels()
	if editor then editor:Hide() end
end
function lab.OpenPanels(db)
	if lab.GamepadUI() then return false end
	lab.CloseStudio()
	if not editor then
		items=M.Export(db.panelLayout) and db.panelLayout or M.Default()
		db.panelLayout=items
		selected=#items
		build(db)
	end
	editor:SetScale(math.min(UIParent:GetWidth()*0.97/1000,UIParent:GetHeight()*0.95/564))
	refresh()
	editor:Show()
	return true
end
