local ADDON, ns = ...
local Studio = {}
ns.LayoutStudio = Studio

local MAX_NODES, MAX_DEPTH, MAX_PATCHES = 1024, 12, 1024
local roots, aliases, excluded = {}, {}, setmetatable({}, { __mode = "k" })
setmetatable(aliases, { __mode = "k" })
local applied, depths = {}, {}
local painting = false
local draft, editor, draftKinds
local function Secret(value)
	return type(issecretvalue) == "function" and issecretvalue(value)
end
local function PlainTable(value)
	return not Secret(value) and type(value) == "table" and getmetatable(value) == nil
end
local function Number(n, lo, hi)
	return not Secret(n) and type(n) == "number" and n >= lo and n <= hi
end
local function Id(s)
	return not Secret(s) and type(s) == "string" and #s <= 240 and s:match("^[%w_.:/%-]+$") ~= nil
end
local function Copy(value)
	if type(value) ~= "table" then return value end
	local t = {}
	for k, v in pairs(value) do t[k] = Copy(v) end
	return t
end
local function Ready()
	if painting then return false, "busy" end
	if not ns.Gate.Allowed("layout-studio") then return false, "gamepad" end
	if InCombatLockdown and InCombatLockdown() then return false, "combat" end
	return true
end
local function Store()
	local s = ns.db and ns.db.layoutStudio
	if PlainTable(s) and type(s.owner) == "string" and PlainTable(s.patches) then return s end
end
local function Current()
	local s = Store()
	return draft or (s and s.patches)
end
-- All reads are optional across supported clients. Never transport a secret return,
-- even when a getter returns multiple values and only a later result is secret.
local function Read(o, name, ...)
	local method = o[name]
	if type(method) ~= "function" then return end
	local ok, a,b,c,d,e = pcall(method,o,...)
	if ok and not (Secret(a) or Secret(b) or Secret(c) or Secret(d) or Secret(e)) then return a,b,c,d,e end
end
local function Safe(o)
	if Secret(o) or not o or excluded[o] then return false end
	for _, n in ipairs({"IsForbidden","IsProtected","IsAnchoringRestricted","IsAnchoringSecret","HasSecretValues"}) do
		if type(o[n]) == "function" and Read(o,n) ~= false then return false end
	end
	return true
end
function Studio.Exclude(o)
	if o then excluded[o] = true end
end
function Studio.Bind(id, o, spec)
	if not Id(id) or not o then return end
	spec = spec or {}
	local old=aliases[o]
	if old and old.id==id and old.parentId==spec.parentId and old.label==(spec.label or id) then return end
	aliases[o] = { id=id, label=spec.label or id, parentId=spec.parentId }
end

local ranges = {dx={-4096,4096},dy={-4096,4096},width={1,8192},height={1,8192},alpha={0,1},fontSize={4,128}}
local enums = {
	fontFlags={[""]=true,OUTLINE=true,THICKOUTLINE=true,MONOCHROME=true},
	blendMode={BLEND=true,ADD=true,MOD=true,ALPHAKEY=true,DISABLE=true},
	drawLayer={BACKGROUND=true,BORDER=true,ARTWORK=true,OVERLAY=true,HIGHLIGHT=true},
}
local function Valid(k,v)
	if Secret(v) then return false end
	if ranges[k] then return Number(v,unpack(ranges[k])) end
	if enums[k] then return type(v) == "string" and enums[k][v] == true end
	if k == "color" then
		if not PlainTable(v) then return false end
		for key in pairs(v) do if key ~= "r" and key ~= "g" and key ~= "b" and key ~= "a" then return false end end
		return Number(v.r,0,1) and Number(v.g,0,1) and Number(v.b,0,1) and Number(v.a,0,1)
	end
	if k == "font" then
		if type(v) ~= "string" or #v > 128 or v:find("..",1,true) then return false end
		local path=v:lower():gsub("\\","/")
		return path:match("^fonts/[%w _%-]+%.ttf$") or path:match("^fonts/[%w _%-]+%.otf$")
	end
	if k == "texture" then
		if Number(v,1,2147483647) then return v == math.floor(v) end
		if type(v) ~= "string" or #v > 240 then return false end
		local path=v:lower():gsub("\\","/"):gsub("/+","/")
		return path:match("^interface/[%w _./%-]+$") and not path:find("..",1,true)
			and not path:match("^interface/addons/") and path:sub(-1)~="/"

	end
	if k == "atlas" then return type(v) == "string" and #v <= 128 and v:match("^[%w_%-]+$") end
	return false
end

local function Anchors(o)
	local n = Read(o,"GetNumPoints")
	if not Number(n,1,16) or not o.ClearAllPoints or not o.SetPoint then return end
	local points = {}
	for i=1,n do
		local p,r,rp,x,y = Read(o,"GetPoint",i)
		if type(p) ~= "string" or type(rp) ~= "string" or not Number(x,-1e7,1e7) or not Number(y,-1e7,1e7) then return end
		points[i] = {p,r,rp,x,y}
	end
	return points
end
local function Snapshot(o,kind)
	local b,cap = {},{}
	b.points = Anchors(o)
	if b.points then cap.dx,cap.dy=true,true end
	b.width,b.height=Read(o,"GetSize")
	if not b.width then b.width,b.height=Read(o,"GetWidth"),Read(o,"GetHeight") end
	cap.width = Number(b.width,0,1e6) and type(o.SetWidth)=="function" or nil
	cap.height = Number(b.height,0,1e6) and type(o.SetHeight)=="function" or nil
	b.alpha=Read(o,"GetAlpha")
	cap.alpha = Number(b.alpha,0,1) and type(o.SetAlpha)=="function" or nil
	if kind=="FontString" then
		b.font,b.fontSize,b.fontFlags=Read(o,"GetFont")
		if type(b.font)=="string" and Number(b.fontSize,1,1024) and type(o.SetFont)=="function" then cap.font,cap.fontSize,cap.fontFlags=true,true,true end
	end
	if kind=="FontString" or kind=="Texture" then
		local r,g,blue,a=Read(o,kind=="Texture" and "GetVertexColor" or "GetTextColor")
		if Number(r,0,1) and Number(g,0,1) and Number(blue,0,1) and Number(a,0,1) then
			b.color={r=r,g=g,b=blue,a=a}
			cap.color = type(o[kind=="Texture" and "SetVertexColor" or "SetTextColor"])=="function" or nil
		end
		b.drawLayer,b.subLayer=Read(o,"GetDrawLayer")
		cap.drawLayer = enums.drawLayer[b.drawLayer] and type(o.SetDrawLayer)=="function" or nil
	end
	if kind=="Texture" then
		b.texture=Read(o,"GetTexture")
		b.atlas=Read(o,"GetAtlas")
		b.blendMode=Read(o,"GetBlendMode")
		cap.blendMode=enums.blendMode[b.blendMode] and type(o.SetBlendMode)=="function" or nil
		-- Preserve texture cropping as atlas changes can rewrite it.
		if type(o.GetTexCoord)=="function" then
			local coords={pcall(o.GetTexCoord,o)}
			table.remove(coords,1)
			if #coords==8 then
				local good=true
				for _, v in ipairs(coords) do if not Number(v,-1e6,1e6) then good=false end end
				if good then b.coords=coords end
			end
		end
		if (b.texture or b.atlas) and (not b.atlas or type(o.SetAtlas)=="function") and type(o.SetTexture)=="function" and b.coords and type(o.SetTexCoord)=="function" then
			cap.texture=true
			cap.atlas=type(o.SetAtlas)=="function" or nil
		end
	end
	return b,cap
end
-- SetWidth/SetHeight alone do not resize a region pinned at opposite edges.
-- The lower-right resize handle keeps the original top and left edges fixed.
local function AnchorFractions(point)
	local x = point:find("LEFT",1,true) and 0 or point:find("RIGHT",1,true) and 1 or 0.5
	local y = point:find("BOTTOM",1,true) and 0 or point:find("TOP",1,true) and 1 or 0.5
	return x,y
end
local function Constraints(points)
	local horizontal,vertical=false,false
	if points and #points>1 then
		local firstX,firstY=AnchorFractions(points[1][1])
		for i=2,#points do
			local x,y=AnchorFractions(points[i][1])
			horizontal=horizontal or x~=firstX
			vertical=vertical or y~=firstY
		end
	end
	return horizontal,vertical
end
local function Paint(o,kind,b,p,undo)
	local function val(k) if undo then return b[k] end return p[k] end
	local pinnedX,pinnedY=Constraints(b.points)
	if b.points and (p.dx or p.dy or p.width or p.height) then
		local dx,dy=undo and 0 or p.dx or 0,undo and 0 or p.dy or 0
		local dw=not undo and p.width and (p.width-b.width) or 0
		local dh=not undo and p.height and (p.height-b.height) or 0
		o:ClearAllPoints()
		for _,a in ipairs(b.points) do
			local x,y=AnchorFractions(a[1])
			o:SetPoint(a[1],a[2],a[3],a[4]+dx+x*dw,a[5]+dy+(y-1)*dh)
		end
	end
	if p.width and not pinnedX then o:SetWidth(val("width")) end
	if p.height and not pinnedY then o:SetHeight(val("height")) end
	if p.alpha then o:SetAlpha(val("alpha")) end
	if p.font or p.fontSize or p.fontFlags then
		local face=not undo and p.font and p.font:gsub("/","\\") or b.font
		if o:SetFont(face,val("fontSize") or b.fontSize,val("fontFlags") or b.fontFlags or "") == false then error("font") end
	end
	if p.color then
		local c=val("color")
		o[kind=="Texture" and "SetVertexColor" or "SetTextColor"](o,c.r,c.g,c.b,c.a)
	end
	if p.texture or p.atlas then
		local atlas=undo and b.atlas or (not undo and p.atlas)
		if atlas then o:SetAtlas(atlas,false)
		elseif o:SetTexture(undo and b.texture or p.texture)==false then error("texture") end
		if undo and b.coords then o:SetTexCoord(unpack(b.coords)) end
	end
	if p.blendMode then o:SetBlendMode(val("blendMode")) end
	if p.drawLayer then o:SetDrawLayer(val("drawLayer"),b.subLayer or 0) end
end

local watching = false
local byRootObject = setmetatable({}, {__mode="k"})
function Studio.IdOf(object)
	if not object then return end
	local alias=aliases[object]
	return byRootObject[object] or (alias and alias.id)
end
local function Children(o,method)
	if type(o[method]) ~= "function" then return {} end
	local list={pcall(o[method],o)}
	if not list[1] then return {} end
	table.remove(list,1)
	return list
end
-- Capture widget identity at a native layout boundary. A later inspector refresh
-- only reads the captured objects; mount points belonging to API clients are opaque.
local FIELD_NAMES = {"title","close","header","footer","label","text","icon","texture","art","bg","border","scroll","content","body","button","clock","seal","portrait","left","right","back","next","previous","primary","frame","panel","tab","background","bar","overlay","banner","nameText","value","input","check","list","cash","sign","lines","subtitle","total","sub","nav","filters","host","holder","hint","help","count","description","edit","status","caption","prompt","ok","cancel","accept","decline"}
local function FieldName(parent, object)
	if type(parent)~="table" then return end
	for _,key in ipairs(FIELD_NAMES) do
		local value=rawget(parent,key)
		if not Secret(value) and value==object then return key end
	end
end
local function Capture(id)
	local root=roots[id]
	if not root then return end
	local list,seen={},{}
	local function Visit(o,parent,index,depth,region)
		if depth>MAX_DEPTH or #list>=MAX_NODES or not Safe(o) or seen[o] then return end
		if parent and (byRootObject[o] or Read(o,"GetParent")~=parent.object) then return end
		seen[o]=true
		local kind=Read(o,"GetObjectType")
		if not Id(kind) then return end
		local alias=aliases[o]
		local key=Read(o,"GetParentKey") or (parent and FieldName(parent.object,o))
		local name=Read(o,"GetName")
		local stable=not parent or alias~=nil or Id(key) or Id(name)
		local segment=Id(key) and key or Id(name) and name or ((region and "region" or "child")..index.."."..kind)
		local nodeId=not parent and id or alias and alias.id or parent.id.."/"..segment
		if not Id(nodeId) then return end
		local node={id=nodeId,object=o,kind=kind,root=id,parent=parent,depth=depth,
			parentId=parent and (alias and alias.parentId or parent.id),
			label=not parent and root.label or alias and alias.label or Id(key) and key or Id(name) and name or (kind.." "..index),
			stable=stable and (not parent or parent.stable or alias~=nil) or false}
		list[#list+1]=node
		for i,child in ipairs(Children(o,"GetRegions")) do Visit(child,node,i,depth+1,true) end
		for i,child in ipairs(Children(o,"GetChildren")) do Visit(child,node,i,depth+1,false) end
	end
	Visit(root.object,nil,1,0)
	root.nodes=list
end
local function Live(n)
	if not Safe(n.object) then return false end
	if n.parent then return Read(n.object,"GetParent")==n.parent.object and Live(n.parent) end
	return roots[n.root] and roots[n.root].object==n.object
end
local function Nodes(rootId)
	local nodes={}
	for id,root in pairs(roots) do
		if not rootId or id==rootId then
			if not root.nodes then Capture(id) end
			for _,n in ipairs(root.nodes or {}) do
				if Live(n) then nodes[n.id]=n end
			end
		end
	end
	return nodes
end
local function Describe(n,screenScale)
	local o=n.object
	local b,cap=Snapshot(o,n.kind)
	local props={}
	for key in pairs(cap) do
		if b[key]~=nil and Valid(key,b[key]) then props[key]=Copy(b[key]) end
	end
	local a=applied[n.id]
	props.dx=(a and a.patch.dx) or 0
	props.dy=(a and a.patch.dy) or 0
	local x,y,w,h=Read(o,"GetRect")
	local scale=Read(o,"GetEffectiveScale")
	local rect
	if Number(scale,0.0001,10000) and Number(x,-1e7,1e7) and Number(y,-1e7,1e7) and Number(w,0,1e7) and Number(h,0,1e7) then
		scale=scale/screenScale
		rect={x=x*scale,y=y*scale,width=w*scale,height=h*scale,scale=scale}
	end
	return {id=n.id,parentId=n.parentId,label=n.label,kind=n.kind,visible=Read(o,"IsVisible")==true,
		live=true,rect=rect,persistable=n.stable,properties=props,capabilities=cap}
end
function Studio.GetLayoutNodes(owner) -- gp:layout-studio
	if not ns.Gate.Allowed("layout-studio") then return nil,"gamepad" end
	local ok,why=Ready()
	if not ok then return nil,why end
	watching=true
	local result={}
	local screenScale=UIParent and Read(UIParent,"GetEffectiveScale") or 1
	if not Number(screenScale,0.0001,10000) then screenScale=1 end
	for _,n in pairs(Nodes()) do result[#result+1]=Describe(n,screenScale) end
	table.sort(result,function(a,b) return a.id<b.id end)
	return result
end
function Studio.GetLayoutState(owner)
	local ok,why=Ready()
	if not ok then return nil,why end
	local s=Store()
	local committed=s and s.owner==owner and s.patches or {}
	return {committed=Copy(committed),draft=Copy(editor==owner and draft or committed),active=editor==owner}
end
-- Size and anchor setters may synchronously call the host's native layout. Let
-- that layout run, but keep its Begin/End notifications out of this transaction.
local function PaintEntry(entry, undo)
	painting=true
	local node=entry.node
	local ok=pcall(Paint,node.object,node.kind,entry.base,entry.patch,undo)
	painting=false
	return ok
end
-- A parent's native resize can lay out all of its children. Apply the parent
-- first so each child's baseline includes that layout. Undo in reverse order.
local function OrderedNodes(profile, nodes, reversing)
	local order={}
	for id in pairs(profile) do
		local node=nodes and nodes[id] or (not nodes and applied[id].node)
		if node then order[#order+1]=node end
	end
	table.sort(order,function(a,b)
		if a.depth==b.depth then return a.id<b.id end
		if reversing then return a.depth>b.depth end
		return a.depth<b.depth
	end)
	return order
end
local function Restore(id)
	local entry=applied[id]
	if not entry then return true end
	-- A widget moved outside the registered subtree is no longer ours to touch.
	if not Safe(entry.node.object) then return false end
	if not Live(entry.node) then applied[id]=nil; return true end
	local ok=PaintEntry(entry,true)
	if ok then applied[id]=nil end
	return ok
end
local function Apply(id,node,patch)
	-- The previous setter's host callback may have recycled a row or rebuilt
	-- this subtree. Resolve its current widget before reading the new baseline.
	local root=roots[node.root]
	if root and not root.nodes then node=Nodes(node.root)[id] end
	if not node or not Live(node) then return false end
	local base,cap=Snapshot(node.object,node.kind)
	for k,v in pairs(patch) do
		if k~="id" and (not cap[k] or not Valid(k,v)) then return false end
	end
	applied[id]={node=node,base=base,patch=patch}
	return PaintEntry(applied[id],false)
end
local function Clear(root)
	local ok=true
	for _,node in ipairs(OrderedNodes(applied,nil,true)) do
		if not root or root==node.root then
			if not Restore(node.id) then ok=false end
		end
	end
	return ok
end
local function Refresh(root)
	local profile=Current()
	if not profile or not next(profile) then return end
	local nodes=Nodes(root)
	local store=Store()
	local kinds=draft and draftKinds or (store and store.kinds)
	for _,node in ipairs(OrderedNodes(profile,nodes)) do
		local id=node.id
		local patch=profile[id]
		if (not kinds or kinds[id]==node.kind or (draft and kinds[id]==false)) and not applied[id] and (not root or node.root==root) then
			if not Apply(id,node,patch) then Restore(id) end
		end
	end
end
function Studio.BeforeLayout(id)
	if not Ready() or not roots[id] then return end
	depths[id]=(depths[id] or 0)+1
	if depths[id]==1 and next(applied) then Clear(id) end
end
function Studio.AfterLayout(id)
	if not roots[id] then return end
	if painting then
		roots[id].nodes=nil
		return
	end
	depths[id]=math.max(0,(depths[id] or 0)-1)
	if depths[id]~=0 or not Ready() then return end
	local profile=Current()
	if watching or (profile and next(profile)) then
		Capture(id)
		Refresh(id)
	else
		roots[id].nodes=nil
	end
end
function Studio.Root(id,o,label)
	if not Id(id) or not o then return end
	local old=roots[id]
	if old and old.object==o then return end
	if old then
		if Ready() then Clear(id) end
		byRootObject[old.object]=nil
	end
	local otherId=byRootObject[o]
	if otherId and otherId~=id then
		if Ready() then Clear(otherId) end
		roots[otherId]=nil
	end
	roots[id]={object=o,label=label or id}
	byRootObject[o]=id
	local profile=Current()
	if profile and next(profile) and Ready() then
		Studio.AfterLayout(id)
		-- ns.Window registers the shell before its caller builds the contents. The
		-- next frame sees late labels and controls even if the editor stays closed.
		ns.After(0,"layout studio window built",function()
			if roots[id] and roots[id].object==o and Ready() then Studio.AfterLayout(id) end
		end)
	end
end
local function EqualValue(k,a,b)
	if k~="color" then return a==b end
	return PlainTable(a) and PlainTable(b) and a.r==b.r and a.g==b.g and a.b==b.b and a.a==b.a
end
local function Prepare(patches,nodes,owner)
	if not PlainTable(patches) then return nil,"patches" end
	local count=0
	for i in pairs(patches) do
		if not Number(i,1,MAX_PATCHES) or i~=math.floor(i) then return nil,"patches" end
		count=count+1
	end
	local nextProfile={}
	local saved=Store()
	for i=1,count do
		local patch=patches[i]
		if not PlainTable(patch) or not Id(patch.id) or nextProfile[patch.id] then return nil,"patch" end
		local node=nodes[patch.id]
		local previous=saved and saved.owner==owner and saved.patches[patch.id]
		if not node and not previous then return nil,"unknown-node" end
		local cap
		if node then local _; _,cap=Snapshot(node.object,node.kind) end
		if patch.texture and patch.atlas then return nil,"art" end
		local copy={}
		for k,v in pairs(patch) do
			if k~="id" then
				if not Valid(k,v) or (cap and not cap[k]) then return nil,"property" end
				if not node and (not previous or not EqualValue(k,previous[k],v)) then return nil,"unavailable" end
			end
			copy[k]=Copy(v)
		end
		nextProfile[patch.id]=copy
	end
	return nextProfile
end
function Studio.PreviewLayout(owner,patches)
	local ok,why=Ready()
	if not ok then return false,why end
	if editor and editor~=owner then return false,"busy" end
	local saved=Store()
	if saved and saved.owner~=owner and next(saved.patches) then return false,"owner" end
	local nodes=Nodes()
	local profile,reason=Prepare(patches,nodes,owner)
	if not profile then return false,reason end
	if not Clear() then Refresh(); return false,"restore" end
	for _,node in ipairs(OrderedNodes(profile,nodes)) do
		local id=node.id
		if not Apply(id,node,profile[id]) then
			Clear()
			Refresh()
			return false,"apply"
		end
	end
	local kinds={}
	for id in pairs(profile) do
		local n=nodes[id]
		if n then kinds[id]=n.stable and n.kind or false
		elseif saved and saved.kinds then kinds[id]=saved.kinds[id] end
	end
	draft,editor,draftKinds=profile,owner,kinds
	return true
end
function Studio.CommitLayout(owner)
	local ok,why=Ready()
	if not ok then return false,why end
	if editor~=owner or not draft then return false,"session" end
	if not ns.db then return false,"unavailable" end
	local nodes=Nodes()
	for id in pairs(draft) do
		if draftKinds[id]==false or (nodes[id] and not nodes[id].stable) then return false,"unstable-node" end
	end
	ns.db.layoutStudio={version=1,owner=owner,patches=Copy(draft),kinds=Copy(draftKinds)}
	editor,draft,draftKinds,watching=nil,nil,nil,false
	return true
end
function Studio.CancelLayout(owner)
	if editor and editor~=owner then return false,"busy" end
	if editor==owner and InCombatLockdown and InCombatLockdown() then
		local pending=draft
		ns.OutOfCombat("layout studio cancel",function()
			if editor==owner and draft==pending then Studio.CancelLayout(owner) end
		end)
		return false,"combat"
	end
	local ok,why=Ready()
	if not ok then return false,why end
	if not Clear() then Refresh(); return false,"restore" end
	editor,draft,draftKinds,watching=nil,nil,nil,false
	Refresh()
	return true
end
function Studio.ResetLayout(owner,id)
	local ok,why=Ready()
	if not ok then return false,why end
	if editor and editor~=owner then return false,"busy" end
	local s=Store()
	if s and s.owner~=owner then return false,"owner" end
	if id~=nil and not Id(id) then return false,"id" end
	if not Clear() then Refresh(); return false,"restore" end
	editor,draft,draftKinds,watching=nil,nil,nil,false
	if s then
		if id then s.patches[id]=nil; if s.kinds then s.kinds[id]=nil end else ns.db.layoutStudio=nil end
	end
	Refresh()
	return true
end
function Studio.OpenLayoutSurface(owner,key)
	local ok,why=Ready()
	if not ok then return false,why end
	if not Id(key) or not ns.UI or not ns.UI.OpenLayoutSurface then return false,"unavailable" end
	return ns.UI.OpenLayoutSurface(key)
end
local function Park() -- gp:layout-studio!undo
	editor,draft,draftKinds,watching=nil,nil,nil,false
	if InCombatLockdown and InCombatLockdown() then
		ns.OutOfCombat("layout studio restore",function()
			Clear()
			if Ready() then Refresh() end
		end)
	else Clear() end
end
function Studio.Revoke(owner)
	local s=Store()
	if s and s.owner==owner then ns.db.layoutStudio=nil end
	if editor==owner or (s and s.owner==owner) then Park() end
end
ns.Gate.Hooks("layout-studio",{
	park=Park,
	install=function() if Ready() then Refresh() end end,
	leftover=function() return next(applied)~=nil end,
})
