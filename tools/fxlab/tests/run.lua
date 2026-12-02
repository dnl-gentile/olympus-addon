-- Run from the Olympus repository root. Widget contracts come from the extracted Forever API.
local fixture = dofile("tests/fixtures/forever-api.lua")
local root = "tools/fxlab/OlympusFxLab/"
local all, methods, ns = {}, {}, {}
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
	if self.shown then self.shown=false; if self.scripts.OnHide then self.scripts.OnHide(self) end end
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
