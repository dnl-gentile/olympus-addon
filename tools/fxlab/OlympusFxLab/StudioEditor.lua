-- This addon receives descriptions and submits data. All real widget ownership stays in Olympus.
local ADDON, lab = ...
local M=lab.StudioModel
local root,browser,inspector,status,heading,outline,grip,picker,query,transfer,entry,transferHelp
local tree,fields,visibleRows={}, {}, {}
local nodes,index,handle,session,db,selected,drag,pendingCancel
local offset,grid=0,1
local refresh, draw, openTransfer
local propertyOrder={"dx","dy","width","height","alpha","fontSize","fontFlags","font","color","atlas","texture","blendMode","drawLayer"}
local captions={dx="Offset X",dy="Offset Y",width="Width",height="Height",alpha="Opacity",fontSize="Font size",
	fontFlags="Font flags",font="Native font",color="RGBA (0–1)",atlas="Atlas",texture="Texture / ID",blendMode="Blend",drawLayer="Layer"}
local palette={
	{"texture","Question mark","Interface\\Icons\\INV_Misc_QuestionMark"},
	{"texture","Parchment","Interface\\DialogFrame\\UI-DialogBox-Background"},
	{"texture","Tooltip","Interface\\Tooltips\\UI-Tooltip-Background"},
	{"texture","Stone","Interface\\Buttons\\UI-Panel-Button-Up"},
	{"texture","Highlight","Interface\\Buttons\\UI-Listbox-Highlight2"},
	{"texture","Solid white","Interface\\Buttons\\WHITE8X8"},
	{"atlas","Gold wings","UI-HUD-UnitFrame-Target-PortraitOn-Boss-Gold-Winged"},
}
local function blocked()
	return lab.GamepadUI() or (type(InCombatLockdown)=="function" and InCombatLockdown())
end
local notices={
	["unknown-node"]="Open the referenced Olympus pages, refresh the tree, and try again.",
	["unstable-node"]="A preview-only element is edited. Reset its override before saving.",
	permission="Allow Olympus FX Lab in /oly privacy to continue.",
	property="This property or value is unavailable for the selected element.",
}
local function report(msg) if status then status:SetText(notices[msg] or tostring(msg or "")) end end
local function text(parent,x,y,value,font)
	local f=parent:CreateFontString(nil,"OVERLAY",font or "GameFontHighlightSmall")
	f:SetPoint("TOPLEFT",x,-y); f:SetText(value); return f
end
local function box(parent,x,y,w,h)
	local f=CreateFrame("EditBox",nil,parent,"InputBoxTemplate")
	f:SetPoint("TOPLEFT",x,-y); f:SetSize(w,h); f:SetAutoFocus(false)
	f:SetScript("OnEscapePressed",function(self) self:ClearFocus() end)
	return f
end
local function button(parent,x,y,w,value,fn)
	local f=CreateFrame("Button",nil,parent,"UIPanelButtonTemplate")
	f:SetPoint("TOPLEFT",x,-y); f:SetSize(w,22); f:SetText(value); f:SetScript("OnClick",fn)
	return f
end
local function backdrop(frame)
	local t=frame:CreateTexture(nil,"BACKGROUND")
	t:SetAllPoints(); t:SetColorTexture(.045,.052,.065,.96)
	frame:EnableMouse(true)
end
local function border(frame,a,b,vertical)
	local t=frame:CreateTexture(nil,"OVERLAY"); t:SetPoint(a); t:SetPoint(b)
	if vertical then t:SetWidth(2) else t:SetHeight(2) end
	t:SetColorTexture(1,.75,.16,1)
end
local function cursor()
	local x,y=GetCursorPosition()
	local scale=UIParent:GetEffectiveScale()
	return x/scale,y/scale
end
local function place(x,y,w,h)
	outline:ClearAllPoints(); outline:SetPoint("BOTTOMLEFT",UIParent,"BOTTOMLEFT",x,y)
	outline:SetSize(math.max(1,w),math.max(1,h)); outline:Show()
end
local function outcome(ok,why)
	if not ok then report(why or "Edit rejected"); return end
	refresh(); report("Preview updated")
end
local function edit(values)
	if not session or not selected or blocked() then return end
	outcome(session:Edit(selected,values))
end
local function selectNode(id)
	selected=id; draw()
	local node=index and index[id]
	if node then report((node.persistable==false and "Preview only • " or "")..node.kind.." • "..node.id) end
end
local function pick()
	refresh()
	local x,y=cursor()
	local best,area
	for _,node in ipairs(nodes or {}) do
		local r=node.rect
		if node.visible and node.live and r and r.width>0 and r.height>0 and x>=r.x and x<=r.x+r.width and y>=r.y and y<=r.y+r.height then
			local size=r.width*r.height
			if not area or size<area then best,area=node.id,size end
		end
	end
	picker:Hide()
	if best then selectNode(best) else report("No visible Olympus element here") end
end
local function start(resize)
	local node=index and index[selected]
	if blocked() or not node or not node.rect then return end
	local cap=node.capabilities or {}
	if resize and not (cap.width and cap.height) or not resize and not (cap.dx and cap.dy) then return end
	local x,y=cursor()
	drag={node=node,x=x,y=y,resize=resize}
end
local function gesture()
	local d=drag
	local x,y=cursor()
	local scale=d.node.rect.scale or 1
	local dx,dy=(x-d.x)/scale,(y-d.y)/scale
	return M.Gesture(d.node,d.resize,dx,dy,grid)
end
local function stop()
	if not drag then return end
	local values=gesture()
	drag=nil; edit(values)
end
local function update()
	if blocked() then root:Hide(); return end
	if drag then
		local n=drag.node
		local r,p,s=n.rect,n.properties,n.rect.scale or 1
		local values=gesture()
		if drag.resize then
			local w,h=values.width*s,values.height*s
			place(r.x,r.y+r.height-h,w,h)
		else place(r.x+(values.dx-(p.dx or 0))*s,r.y+(values.dy-(p.dy or 0))*s,r.width,r.height) end
	end
end
local folded={}
local function filterNodes()
	local needle=(query:GetText() or ""):lower()
	visibleRows={}
	local function append(node,depth)
		local s=(node.label or node.id).." "..node.id
		if needle=="" or s:lower():find(needle,1,true) then visibleRows[#visibleRows+1]={node=node,depth=depth} end
	end
	local children,seen={},{}
	for _,node in ipairs(nodes or {}) do
		local parent=index[node.parentId] and node.parentId or false
		children[parent]=children[parent] or {}
		table.insert(children[parent],node)
	end
	local function visit(node,depth)
		if seen[node.id] then return end
		seen[node.id]=true
		append(node,depth)
		if children[node.id] and (needle~="" or not folded[node.id]) then
			for _,child in ipairs(children[node.id]) do visit(child,depth+1) end
		end
	end
	for _,node in ipairs(children[false] or {}) do visit(node,0) end
	offset=math.max(0,math.min(offset,#visibleRows-#tree))
	for i,row in ipairs(tree) do
		local item=visibleRows[offset+i]
		if item then
			row.id=item.node.id; row:SetText(string.rep(" ",math.min(item.depth,6)*2)..(item.node.id==selected and "> " or "")..(children[item.node.id] and (folded[item.node.id] and "+ " or "− ") or "")..(item.node.label or item.node.id))
			row:Show()
		else row:Hide() end
	end
end
draw=function()
	filterNodes()
	local node=index and index[selected]
	heading:SetText(node and (node.label or node.id) or "Select an element")
	for _,k in ipairs(propertyOrder) do
		local f=fields[k]
		if node and node.capabilities and node.capabilities[k] then
			f.label:Show(); f.box:Show()
			if not f.box:HasFocus() then
				local v=node.properties and node.properties[k]
				f.box:SetText(v~=nil and M.ValueText(k,v) or "")
			end
		else f.label:Hide(); f.box:Hide() end
	end
	if not picker:IsShown() and node and node.rect and node.visible and node.live then
		local r=node.rect; place(r.x,r.y,r.width,r.height)
		if node.capabilities.width and node.capabilities.height then grip:Show() else grip:Hide() end
	else outline:Hide() end
end
refresh=function()
	if not session or blocked() then return end
	local list,why=handle:GetLayoutNodes()
	if type(list)~="table" then report(why or "Interface unavailable"); return end
	nodes,index=list,{}
	for _,node in ipairs(nodes) do index[node.id]=node end
	draw()
end
local function finishCancel()
	if not pendingCancel or blocked() then return end
	local ok,why=handle:CancelLayout()
	if ok or why=="permission" or why=="busy" then pendingCancel=nil end
end
function lab.CloseStudio()
	if root and root:IsShown() then root:Hide() end
end
local function build()
	root=CreateFrame("Frame","OlympusFxLabStudio",UIParent)
	root:SetAllPoints(UIParent); root:SetFrameStrata("DIALOG")
	root:Hide(); tinsert(UISpecialFrames,"OlympusFxLabStudio")
	picker=CreateFrame("Button",nil,root); picker:SetAllPoints(); picker:SetScript("OnClick",pick); picker:Hide()
	outline=CreateFrame("Button",nil,root); outline:Hide()
	border(outline,"TOPLEFT","TOPRIGHT"); border(outline,"BOTTOMLEFT","BOTTOMRIGHT")
	border(outline,"TOPLEFT","BOTTOMLEFT",true); border(outline,"TOPRIGHT","BOTTOMRIGHT",true)
	outline:RegisterForDrag("LeftButton")
	outline:SetScript("OnDragStart",function() start(false) end); outline:SetScript("OnDragStop",stop)
	grip=CreateFrame("Button",nil,outline,"UIPanelButtonTemplate")
	grip:SetPoint("BOTTOMRIGHT"); grip:SetSize(22,22); grip:SetText("+")
	grip:RegisterForDrag("LeftButton"); grip:SetScript("OnDragStart",function() start(true) end); grip:SetScript("OnDragStop",stop)
	browser=CreateFrame("Frame",nil,root); browser:SetPoint("TOPLEFT"); browser:SetSize(224,522); backdrop(browser)
	inspector=CreateFrame("Frame",nil,root); inspector:SetPoint("TOPRIGHT"); inspector:SetSize(244,537); backdrop(inspector)
	browser:SetFrameLevel(outline:GetFrameLevel()+5); inspector:SetFrameLevel(browser:GetFrameLevel())
	text(browser,10,9,"Olympus interface","GameFontNormalLarge")
	query=box(browser,12,34,198,23)
	query:SetScript("OnTextChanged",function() if nodes then offset=0; filterNodes() end end)
	text(browser,10,61,"Search by name or element ID")
	for i=1,13 do
		tree[i]=button(browser,7,77+(i-1)*22,210,"",function(self) if selected==self.id then folded[self.id]=not folded[self.id] end; selectNode(self.id) end)
	end
	local function page(n) offset=offset+n; filterNodes() end
	button(browser,7,365,44,"<",function() page(-#tree) end)
	button(browser,54,365,44,">",function() page(#tree) end)
	button(browser,102,365,114,"Pick on screen",function() outline:Hide(); picker:Show(); report("Click an Olympus element") end)
	browser:EnableMouseWheel(true)
	browser:SetScript("OnMouseWheel",function(_,delta) page(-delta*3) end)
	button(browser,7,392,70,"Undo",function() outcome(session:History("undo")) end)
	button(browser,80,392,70,"Redo",function() outcome(session:History("redo")) end)
	button(browser,153,392,64,"Close",function() root:Hide() end)
	button(browser,7,418,100,"Copy profile",function() openTransfer(false) end)
	button(browser,111,418,106,"Paste profile",function() openTransfer(true) end)
	button(browser,7,445,105,"Open Olympus",function()
		local ok,why=handle:OpenLayoutSurface("census"); if ok then refresh() else report(why) end
	end)
	button(browser,117,445,100,"Refresh tree",refresh)
	status=text(browser,10,476,""); status:SetWidth(204); status:SetJustifyH("LEFT")
	heading=text(inspector,10,10,"Select an element","GameFontNormal"); heading:SetWidth(225); heading:SetJustifyH("LEFT")
	for i,k in ipairs(propertyOrder) do
		local key=k
		local y=35+(i-1)*23
		local label=text(inspector,9,y+4,captions[k]); local field=box(inspector,98,y,134,21)
		fields[k]={label=label,box=field}
		field:SetScript("OnEnterPressed",function(self)
			local v=M.ParseValue(key,self:GetText())
			if not M.Valid(key,v) then report("Invalid "..captions[key]); return end
			self:ClearFocus(); edit({[key]=v})
		end)
	end
	local controlsY=35+#propertyOrder*23+5
	button(inspector,7,controlsY,94,"Grid: 1",function(self)
		grid=grid==1 and 4 or (grid==4 and 8 or 1); self:SetText("Grid: "..grid)
	end)
	button(inspector,104,controlsY,131,"Native artwork",function() lab.OpenStudioPalette() end)
	button(inspector,7,controlsY+27,110,"Reset element",function() if selected then edit(nil) end end)
	button(inspector,120,controlsY+27,115,"Reset all",function() outcome(session:Replace({})) end)
	button(inspector,7,controlsY+56,110,"Save layout",function()
		local ok,why=session:Commit()
		if ok then db.studio={profile=session.saved}; report("Layout saved on this client") else report(why) end
	end)
	button(inspector,120,controlsY+56,115,"Cancel edits",function()
		local ok,why=session:Cancel()
		if ok then refresh(); report("Saved layout restored") else report(why) end
	end)
	text(inspector,10,controlsY+92,"Enter applies a field to the live preview.")
	local hint=text(inspector,10,controlsY+115,"Open Olympus pages to inspect their elements. Drag the outline to move, or its corner to resize.")
	hint:SetWidth(224); hint:SetJustifyH("LEFT")
	button(inspector,7,controlsY+163,105,"Align left",function()
		local n=index[selected]; local p=n and index[n.parentId]
		if n and n.rect and n.capabilities.dx then
			edit({dx=(n.properties.dx or 0)+((p and p.rect and p.rect.x or 0)-n.rect.x)/n.rect.scale})
		end
	end)
	button(inspector,116,controlsY+163,119,"Deselect",function() selectNode(nil) end)
	local art=CreateFrame("Frame",nil,inspector); art:SetAllPoints(); art:SetFrameLevel(inspector:GetFrameLevel()+10); backdrop(art); art:Hide()
	text(art,10,12,"Native artwork","GameFontNormal")
	local search=box(art,13,35,214,22)
	local results,slots,first={}, {},1
	local count=text(art,10,65,"")
	local function showResults()
		local n=index[selected]
		results={}
		local used={}
		local needle=(search:GetText() or ""):lower()
		local function add(k,name,v)
			if not n or not n.capabilities[k] or not M.Valid(k,v) then return end
			local token=k.."/"..tostring(v):lower()
			if used[token] or not (name:lower():find(needle,1,true) or token:find(needle,1,true)) then return end
			if k=="atlas" and C_Texture and C_Texture.GetAtlasInfo and not C_Texture.GetAtlasInfo(v) then return end
			used[token]=true; results[#results+1]={key=k,name=name,value=v}
		end
		for _,item in ipairs(palette) do add(unpack(item)) end
		for _,k in ipairs({"texture","atlas"}) do
			for _,v in ipairs(lab.StudioArtwork[k]) do add(k,v:match("([^\\]+)$") or v,v) end
			for _,node in ipairs(nodes) do
				local v=node.properties and node.properties[k]
				if v then add(k,tostring(v):match("([^\\]+)$") or tostring(v),v) end
			end
		end
		first=math.max(1,math.min(first,#results-#slots+1))
		count:SetText(#results==0 and "No matching art for this element" or tostring(first).."–"..math.min(#results,first+#slots-1).." of "..#results)
		for i,slot in ipairs(slots) do
			local item=results[first+i-1]
			if item then
				slot.item=item; slot:SetText("      "..item.name)
				if item.key=="texture" then slot.icon:SetTexture(item.value)
				else slot.icon:SetAtlas(item.value) end
				slot:Show()
			else slot:Hide() end
		end
	end
	for i=1,12 do
		local slot=button(art,9,81+(i-1)*28,225,"",function(self)
			edit({[self.item.key]=self.item.value}); art:Hide()
		end)
		slot.icon=slot:CreateTexture(nil,"OVERLAY"); slot.icon:SetSize(20,20); slot.icon:SetPoint("LEFT",3,0)
		slots[i]=slot
	end
	search:SetScript("OnTextChanged",function() first=1; showResults() end)
	button(art,9,427,60,"<",function() first=first-#slots; showResults() end)
	button(art,74,427,60,">",function() first=first+#slots; showResults() end)
	button(art,139,427,94,"Back",function() art:Hide() end)
	lab.OpenStudioPalette=function() first=1; art:Show(); showResults() end
	transfer=CreateFrame("Frame",nil,root); transfer:SetPoint("CENTER"); transfer:SetSize(480,310)
	transfer:SetFrameLevel(inspector:GetFrameLevel()+20); backdrop(transfer); transfer:Hide()
	transferHelp=text(transfer,12,10,"")
	local scroll=CreateFrame("ScrollFrame",nil,transfer,"UIPanelScrollFrameTemplate")
	scroll:SetPoint("TOPLEFT",12,-40); scroll:SetSize(428,216)
	entry=CreateFrame("EditBox",nil,scroll); entry:SetMultiLine(true); entry:SetAutoFocus(false)
	entry:SetFontObject(ChatFontNormal); entry:SetSize(418,216); scroll:SetScrollChild(entry)
	local apply=button(transfer,10,272,128,"Preview profile",function()
		local profile,why=M.Import(entry:GetText())
		if not profile then transferHelp:SetText(why); return end
		local ok,err=session:Replace(profile)
		if not ok then transferHelp:SetText(err or "Preview rejected"); return end
		transfer:Hide(); refresh(); report("Imported profile in preview")
	end)
	button(transfer,153,272,95,"Close",function() transfer:Hide() end)
	openTransfer=function(importing)
		entry:SetMaxLetters(M.maxBytes+1)
		entry:SetText(importing and "" or M.Export(session.rows))
		if importing then apply:Show() else apply:Hide() end
		transferHelp:SetText(importing and "Paste an Olympus Studio profile" or "Copy this profile"); transfer:Show(); entry:SetFocus(); entry:HighlightText()
	end
	root:SetScript("OnUpdate",update)
	root:RegisterEvent("PLAYER_REGEN_ENABLED"); root:RegisterEvent("PLAYER_REGEN_DISABLED"); root:RegisterEvent("INPUT_DEVICE_INTERFACE_TRANSITION")
	root:SetScript("OnEvent",function(_,event,style)
		if event=="PLAYER_REGEN_DISABLED" or blocked() or Enum and Enum.InputDeviceInterfaceType and style==Enum.InputDeviceInterfaceType.Gamepad then root:Hide() else finishCancel() end
	end)
	root:SetScript("OnHide",function()
		drag=nil; art:Hide(); picker:Hide(); transfer:Hide(); outline:Hide()
		if session then
			local ok,why=session:Cancel()
			pendingCancel=not ok and (why=="gamepad" or why=="combat") or nil
			session=nil
		end
	end)
end
local function notify(s)
	if s=="permission" then s="Open /oly privacy, choose Yes for Olympus FX Lab, then reopen /fxlab interface." end
	if DEFAULT_CHAT_FRAME then DEFAULT_CHAT_FRAME:AddMessage("Olympus Studio: "..s) end
end
function lab.OpenStudio(saved)
	if blocked() then notify("Available outside combat with the mouse and keyboard interface."); return false end
	if not OlympusAPI or not OlympusAPI.Has or not OlympusAPI.Has("ui.layout-studio") then
		notify("Enable the matching Olympus addon to edit its interface. /fxlab panels opens the standalone designer."); return false
	end
	if not handle then
		local why; handle,why=OlympusAPI.Register(ADDON)
		if not handle then notify(tostring(why or "Could not connect to Olympus")); return false end
	end
	finishCancel()
	if not root then build() end
	if session then root:Show(); refresh(); return true end
	db=saved
	local rows,why=handle:GetLayoutNodes()
	if type(rows)~="table" then notify(tostring(why or "No access to the Olympus interface")); return false end
	local state,err=handle:GetLayoutState()
	if type(state)~="table" or type(state.committed)~="table" then notify(tostring(err or "Layout state unavailable")); return false end
	local profile={}
	for _,patch in pairs(state.committed) do profile[#profile+1]=patch end
	session,why=M.Open(handle,profile)
	if not session then notify(tostring(why)); return false end
	if lab.ClosePanels then lab.ClosePanels() end
	root:Show(); refresh(); report("Select an element, or pick one on screen.")
	return true
end
