-- Run from the Olympus repository root. Widget contracts come from the extracted Forever API.
local fixture = dofile("tests/fixtures/forever-api.lua")
local root = "tools/fxlab/OlympusFxLab/"
local all, methods, ns = {}, {}, {}
local dragCapture, cancelledDrags
cancelledDrags = 0
local function noop() end
local function widget(kind,name,parent,template)
	assert(fixture.widgets[kind],kind)
	if template then assert(fixture.templates[template],template) end
	local o = {kind=kind, parent=parent, template=template, scripts={}, shown=true}
	setmetatable(o,{__index=function(self,key)
		if key=="SetBackdrop" and self.template=="BackdropTemplate" then return methods.SetBackdrop end
		local allowed=fixture.widgets[self.kind]:match("%f[%w]"..key.."%f[%W]")
		if allowed then return methods[key] or noop end
	end})
	all[#all+1]=o
	if name then _G[name]=o end
	return o
end
function methods:SetBackdrop(data) self.backdrop=data end
function methods:SetText(text) self.value=text end
function methods:GetText() return self.value end
function methods:SetTexture(texture) self.texture=texture; return true end
function methods:SetAtlas(atlas) self.atlas=atlas end
function methods:SetFrameLevel(level) self.level=level end
function methods:GetFrameLevel() return self.level or 1 end
function methods:SetScript(event,fn) self.scripts[event]=fn end
function methods:CreateFontString() return widget("FontString",nil,self) end
function methods:CreateTexture() return widget("Texture",nil,self) end
function methods:SetSize(w,h) self.w,self.h=w,h end
function methods:SetScale(s) self.scale=s end
function methods:GetEffectiveScale() return (self.scale or 1)*(self.parent and self.parent:GetEffectiveScale() or 1) end
function methods:GetHeight() return self.h end
function methods:GetWidth() return self.w end
function methods:Hide()
	if self.shown then
		self.shown=false
		-- Native mouse capture ends when its dragged widget is hidden. The live Panel designer
		-- exposed this lifecycle: its grip hid itself from OnDragStart, unlike the movable layer.
		-- Model that cancellation here; a direct pair of script calls cannot exercise capture.
		if dragCapture==self then
			dragCapture=nil
			cancelledDrags=cancelledDrags+1
			if self.scripts.OnDragStop then self.scripts.OnDragStop(self) end
		end
		if self.scripts.OnHide then self.scripts.OnHide(self) end
	end
end
function methods:Show() self.shown=true; if self.scripts.OnShow then self.scripts.OnShow(self) end end
function methods:IsShown() return self.shown end
CreateFrame=widget
SlashCmdList,UISpecialFrames,tinsert={},{},table.insert
UIParent=widget("Frame")
UIParent:SetSize(1000/0.97,564/0.95)
UIParent:SetScale(0.5)
local style,cursorX,cursorY=1,0,0
Enum={InputDeviceInterfaceType={Gamepad=1}}
C_InputInterfaceStyle={GetCurrentStyle=function() return style end}
C_Texture={GetAtlasInfo=function(name) if name~="missing" then return {} end end}
GetCursorPosition=function() return cursorX,cursorY end
local pos={"CENTER","CENTER",2,4}
OlympusFxLabDB={pos=pos,values={artX=17}}
for line in io.lines(root.."OlympusFxLab.toc") do
	if line:match("%.lua$") then assert(loadfile(root..line))("OlympusFxLab",ns) end
end
all[#all].scripts.OnEvent(nil,"ADDON_LOADED","OlympusFxLab")
local M, db=ns.PanelLayout,OlympusFxLabDB
local function press(frame,event)
	assert(frame.scripts[event],event)(frame)
end
local function beginDrag(frame)
	assert(frame:IsShown() and not dragCapture,"one visible widget owns mouse drag capture")
	if frame.scripts.OnMouseDown then press(frame,"OnMouseDown") end
	dragCapture=frame
	press(frame,"OnDragStart")
end
local function endDrag(frame)
	if dragCapture==frame then dragCapture=nil; press(frame,"OnDragStop") end
end
local function find(kind,value,parent)
	for _,o in ipairs(all) do
		if o.kind==kind and o.value==value and (not parent or o.parent==parent) then return o end
	end
	error("Missing "..kind.." "..tostring(value))
end
local function click(text,parent) press(find("Button",text,parent),"OnClick") end
local sample=M.Default()
sample[2].value="Édit | %\n你好 🙂"
local blob=assert(M.Export(sample))
assert(M.Export(assert(M.Import(blob:gsub("\n","\r\n"))))==blob)
assert(M.Import(blob)[2].value==sample[2].value)
assert(not M.Import(blob.."\n"..("x"):rep(M.maxBytes)))
for _,bad in ipairs({"%QQ","%00","%","unescaped!"}) do
	assert(not M.Import("OLYMPUS-PANEL/1 760x480\ntext\tnormal\t0\t0\t30\t30\t"..bad))
end
for _,bad in ipairs({"Interface/AddOns/Other/x","Interface//AddOns/x","Interface/./AddOns/x","Interface/../foo","x:bad"}) do
	local texture=M.NewItem("texture")
	texture.value=bad
	assert(not M.Valid(texture),bad)
end
local full={}
for i=1,M.limit do full[i]=M.NewItem("text") end
local capacity=assert(M.Export(full))
assert(#assert(M.Import(capacity))==M.limit)
assert(not M.Import(capacity.."\n"..capacity:match("[^\n]+$")))
local effects=db.values
SlashCmdList.OLYMPUSFXLAB("panels")
assert(not db.panelLayout and not OlympusFxLabPanels)
style=0
SlashCmdList.OLYMPUSFXLAB(" panels ")
local ed=assert(OlympusFxLabPanels)
assert(ed.shown and #db.panelLayout==3 and ed.scale)
local original=db.panelLayout
-- The live regression used a new button, leaving the three original layers untouched.
click("+ button",ed)
local panelButton=db.panelLayout[4]
local buttonView
for _,o in ipairs(all) do
	if o.scripts.OnMouseDown and o.text and o.text.value==panelButton.value then buttonView=o; break end
end
assert(buttonView)
cursorX,cursorY=40,60
beginDrag(buttonView)
cursorX,cursorY=72,44
press(ed,"OnUpdate")
endDrag(buttonView)
assert(panelButton.x==96 and panelButton.y==64,"the actual layer handlers still move the button")
local corner=find("Button","+")
local cancelledBefore=cancelledDrags
cursorX,cursorY=100,100
beginDrag(corner)
cursorX,cursorY=135,80
press(ed,"OnUpdate")
assert(panelButton.w==205 and panelButton.h==68,"the captured resize grip changes width and height on update")
assert(dragCapture==corner,"the active grip keeps native drag capture after refresh and update")
cursorX,cursorY=170,55
press(ed,"OnUpdate")
assert(panelButton.w==275 and panelButton.h==118,"a second update continues the same resize gesture")
endDrag(corner)
assert(not dragCapture and cancelledDrags==cancelledBefore,"release ends the resize without hiding its active grip")
assert(panelButton.x==96 and panelButton.y==64,"resize preserves the layer's position")
click("Remove",ed)
assert(db.panelLayout==original and #original==3,"the regression leaves the original design intact")
cursorX,cursorY=0,0
click("+ atlas",ed)
local art=db.panelLayout[4]
assert(art.kind=="atlas")
click("Style: original",ed)
assert(art.style=="muted")
click("Duplicate",ed)
assert(#db.panelLayout==5 and db.panelLayout[5]~=art)
click("Backward",ed)
assert(db.panelLayout[5]==art)
click("Remove",ed)
assert(#db.panelLayout==4 and db.panelLayout[4]==art)
local value=find("EditBox",art.value,ed)
value:SetText("missing")
press(value,"OnEnterPressed")
assert(art.value=="missing" and find("FontString","Art unavailable"))
local layer
for _,o in ipairs(all) do
	if o.scripts.OnMouseDown and o.scripts.OnDragStart and o.art.atlas then layer=o; break end
end
assert(layer)
press(layer,"OnMouseDown")
press(layer,"OnDragStart")
cursorX,cursorY=10,-5
press(layer,"OnDragStop")
assert(art.x==52 and art.y==42)
press(find("Button","+"),"OnDragStart")
cursorX,cursorY=15,-9
press(find("Button","+"),"OnDragStop")
assert(art.w==150 and art.h==88)
local width=find("EditBox","150",ed)
width:SetText("187")
press(width,"OnEnterPressed")
assert(art.w==187)
width:SetText("9999")
press(width,"OnEnterPressed")
assert(art.w==187)
click("Export",ed)
local export=find("EditBox",M.Export(original))
assert(export)
click("Import",ed)
export:SetText(blob.."\ninvalid")
click("Apply layout")
assert(db.panelLayout==original and #original==4)
export:SetText(blob)
click("Apply layout")
assert(db.panelLayout~=original and M.Export(db.panelLayout)==blob)
style=1
ed.scripts.OnEvent(ed,"INPUT_DEVICE_INTERFACE_TRANSITION",style)
assert(not ed.shown and UISpecialFrames[1]==nil)
SlashCmdList.OLYMPUSFXLAB("panels")
assert(not ed.shown)
style=0
ed.scripts.OnEvent(ed,"INPUT_DEVICE_INTERFACE_TRANSITION",style)
assert(not ed.shown)
SlashCmdList.OLYMPUSFXLAB("panels")
assert(ed.shown and M.Export(db.panelLayout)==blob)
assert(db.pos==pos and db.values==effects and db.values.artX==17)
ed:Hide()
SlashCmdList.OLYMPUSFXLAB("")
assert(OlympusFxLabFrame.shown)
click("Panel designer",OlympusFxLabFrame)
assert(ed.shown and not OlympusFxLabFrame.shown and M.Export(db.panelLayout)==blob)
print("FX Lab panel model and UI checks passed")

local studio=ns.StudioModel
local function eqRows(actual,expected) assert(studio.Export(actual)==studio.Export(expected)) end
local profile={{id="main/elements/title",dx=12,color={r=.25,g=.5,b=.75,a=1},texture=42}}
profile[#profile+1]={id="main/title",font="Fonts\\FRIZQT__.TTF",fontSize=14}
local packed=assert(studio.Export(profile))
assert(not studio.Valid("font","Fonts\\..\\external.ttf"))
assert(not studio.Valid("font","Interface\\AddOns\\bad.ttf"))
assert(not studio.Valid("font","Fonts\\bad.lua"))
eqRows(assert(studio.Import(packed:gsub("\n","\r\n"))),profile)
assert(not studio.Import("OLYMPUS-STUDIO/1\nmain/你好\tdx=12"))
assert(not studio.Import(packed.."\na\tdx=0\tdx=1"))
assert(not studio.Import(packed.."\na\ttexture=Interface%5CAddOns%5Cbad"))
assert(not studio.Import(string.rep("x",studio.maxBytes+1)))
assert(not studio.Import("return RunScript('x')"))
assert(not studio.Export({{id="a",dx=0/0}}))
local committed,preview={},nil
local rejected=false
local bridge={}
function bridge:GetLayoutNodes()
	local patches={}
	for _,patch in ipairs(preview or committed) do patches[patch.id]=patch end
	local p=patches.main or {}
	local art=patches.art or {}
	local w,h=p.width or 100,p.height or 50
	return {{id="main",label="Window",kind="Frame",visible=true,live=true,rect={x=16+(p.dx or 0)*2,y=16+(p.dy or 0)*2,width=w*2,height=h*2,scale=2},
		properties={width=w,height=h,dx=p.dx or 0,dy=p.dy or 0},capabilities={dx=true,dy=true,width=true,height=true}},
		{id="art",label="Emblem",kind="Texture",visible=true,live=true,rect={x=24,y=24,width=32,height=32,scale=1},
			properties={texture=art.texture or 42},capabilities={texture=true,atlas=true}}}
end
function bridge:GetLayoutState() return {committed=committed,draft=preview,active=preview~=nil} end
function bridge:PreviewLayout(rows)
	if rejected then return false,"denied" end
	preview=rows
	return true
end
function bridge:CommitLayout() if preview then committed=preview end; preview=nil; return true end
local combat=false
InCombatLockdown=function() return combat end
function bridge:CancelLayout()
	if combat then return false,"combat" end
	preview=nil; return true
end
local s=assert(studio.Open(bridge,{}))
assert(s:Edit("main",{dx=8}) and preview[1].dx==8)
rejected=true
assert(not s:Edit("main",{dx=10}) and s.rows[1].dx==8 and #s.undo==1)
rejected=false
assert(s:History("undo") and #preview==0 and s:History("redo") and preview[1].dx==8)
assert(s:Commit() and committed[1].dx==8)
assert(s:Edit("main",{dy=5}) and s:Cancel() and not preview and not s.rows[1].dy)
assert(s:Edit("main",nil) and #preview==0)
s:Cancel()
local registered=0
OlympusAPI={Has=function(feature) return feature=="ui.layout-studio" end,Register=function(name)
	assert(name=="OlympusFxLab"); registered=registered+1; return bridge
end}
function methods:HasFocus() return self.focus==true end
function methods:SetFocus() self.focus=true end
function methods:ClearFocus() self.focus=false end
function methods:ClearAllPoints() self.points={} end
function methods:SetPoint(...) self.points=self.points or {}; self.points[#self.points+1]={...} end
function methods:IsVisible() return self:IsShown() and (not self.parent or self.parent:IsVisible()) end
SlashCmdList.OLYMPUSFXLAB("interface")
local studioRoot=assert(OlympusFxLabStudio)
assert(studioRoot:IsShown() and registered==1)
click("Window")
local selectOverlay
for _,o in ipairs(all) do if o.parent==studioRoot and o.scripts.OnDragStart then selectOverlay=o end end
assert(selectOverlay and selectOverlay:IsShown())
cursorX,cursorY=100,50
press(selectOverlay,"OnDragStart")
cursorX,cursorY=110,55
press(selectOverlay,"OnDragStop")
assert(preview[1].dx==18 and preview[1].dy==5)
click("Save layout")
assert(committed[1].dx==18 and studio.Import(db.studio.profile)[1].dy==5)
click("Reset element")
assert(preview and #preview==0)
combat=true
studioRoot.scripts.OnEvent(studioRoot,"PLAYER_REGEN_DISABLED")
assert(not studioRoot:IsShown() and preview and committed[1].dx==18)
combat=false
studioRoot.scripts.OnEvent(studioRoot,"PLAYER_REGEN_ENABLED")
assert(not preview and committed[1].dx==18)
SlashCmdList.OLYMPUSFXLAB("interface")
assert(registered==1 and studioRoot:IsShown())
click("Emblem")
click("Native artwork")
click("      Question mark")
eqRows(preview, {committed[1],{id="art",texture="Interface\\Icons\\INV_Misc_QuestionMark"}})
click("Undo")
eqRows(preview,committed)
click("Paste profile")
local profileEntry
for _,o in ipairs(all) do if o.kind=="EditBox" and o.focus then profileEntry=o end end
assert(profileEntry)
profileEntry:SetText("not a profile")
click("Preview profile")
eqRows(preview,committed)
profileEntry:SetText(studio.Export({{id="main",width=120,height=60}}))
click("Preview profile")
assert(preview[1].width==120 and preview[1].height==60)
click("Window")
local corner=find("Button","+",selectOverlay)
cursorX,cursorY=120,60
press(corner,"OnDragStart")
cursorX,cursorY=130,55
press(corner,"OnDragStop")
assert(preview[1].width==130 and preview[1].height==65)
style=1
studioRoot.scripts.OnEvent(studioRoot,"INPUT_DEVICE_INTERFACE_TRANSITION",style)
assert(not studioRoot:IsShown() and not preview)
print("Interface Studio model, actual controls, bridge lifecycle, scaled drag and resize checks passed")
