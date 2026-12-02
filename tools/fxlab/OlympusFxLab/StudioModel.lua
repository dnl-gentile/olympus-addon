-- A profile is an ordered set of presentation overrides, independent of the live widgets.
local _, lab = ...
local M = { maxNodes = 1024, maxBytes = 262144 }
lab.StudioModel = M
local header = "OLYMPUS-STUDIO/1"
local ranges = { dx={-4096,4096}, dy={-4096,4096}, width={1,8192}, height={1,8192},
	alpha={0,1}, fontSize={4,128} }
local enums = {
	fontFlags={[""]=true, OUTLINE=true, THICKOUTLINE=true, MONOCHROME=true},
	blendMode={BLEND=true,ADD=true,MOD=true,DISABLE=true,ALPHAKEY=true},
	drawLayer={BACKGROUND=true,BORDER=true,ARTWORK=true,OVERLAY=true,HIGHLIGHT=true},
}
local function finite(v, min, max)
	return type(v)=="number" and v>=min and v<=max
end
local function copy(v)
	if type(v)~="table" then return v end
	local out={}
	for k, value in pairs(v) do out[k]=copy(value) end
	return out
end
function M.Valid(key, v)
	if key=="id" then return type(v)=="string" and #v>0 and #v<=240 and v:match("^[%w_.:/%-]+$")~=nil end
	local range=ranges[key]
	if range then return finite(v,range[1],range[2]) end
	if enums[key] then return enums[key][v]==true end
	if key=="color" then
		if type(v)~="table" then return false end
		for _, k in ipairs({"r","g","b","a"}) do if not finite(v[k],0,1) then return false end end
		for k in pairs(v) do if k~="r" and k~="g" and k~="b" and k~="a" then return false end end
		return true
	end
	if key=="font" then
		if type(v)~="string" or #v>128 then return false end
		local path=v:lower():gsub("\\","/")
		return (path:match("^fonts/[%w _%-]+%.ttf$") or path:match("^fonts/[%w _%-]+%.otf$"))~=nil
	end
	if key=="atlas" then return type(v)=="string" and #v<=128 and v:match("^[%w_%-]+$")~=nil end
	if key=="texture" then
		if type(v)=="number" then return finite(v,1,2147483647) and v==math.floor(v) end
		if type(v)~="string" or #v>240 then return false end
		local path=v:lower():gsub("/","\\")
		return path:match("^interface\\[%w _%.%%%-\\]+$")~=nil and not path:find("..",1,true)
			and not path:find("\\\\",1,true) and not path:match("^interface\\addons\\") and path:sub(-1)~="\\"
	end
	return false
end
local function escape(s)
	return (s:gsub("[^%w_%.%-/]",function(c) return ("%%%02X"):format(c:byte()) end))
end
local function valueText(k,v)
	if k=="color" then return table.concat({v.r,v.g,v.b,v.a},",") end
	return tostring(v)
end
function M.Export(rows)
	if type(rows)~="table" or #rows>M.maxNodes then return nil,"Invalid number of overrides" end
	local lines, ids={header},{}
	for k in pairs(rows) do
		if not finite(k,1,#rows) or k~=math.floor(k) then return nil,"Invalid profile list" end
	end
	for i=1,#rows do
		local row=rows[i]
		if type(row)~="table" or not M.Valid("id",row.id) or ids[row.id] then return nil,"Invalid or duplicate element" end
		ids[row.id]=true
		local fields={}
		for k,v in pairs(row) do
			if not M.Valid(k,v) then return nil,"Invalid property "..tostring(k) end
			if k~="id" then fields[#fields+1]=k.."="..escape(valueText(k,v)) end
		end
		table.sort(fields)
		if #fields==0 or row.texture and row.atlas then return nil,"Invalid artwork or empty override" end
		lines[#lines+1]=escape(row.id).."\t"..table.concat(fields,"\t")
	end
	table.sort(lines, function(a,b) if a==b then return false end return a==header or (b~=header and a<b) end)
	local str=table.concat(lines,"\n")
	if #str>M.maxBytes then return nil,"Profile is too large" end
	return str
end
local function unescape(s)
	if s:gsub("%%[%da-fA-F][%da-fA-F]",""):find("%%") then return nil end
	return (s:gsub("%%(%x%x)",function(c) return string.char(tonumber(c,16)) end))
end
function M.ParseValue(k,s)
	if type(s)~="string" then return nil end
	if ranges[k] then return tonumber(s) end
	if k=="texture" and s:match("^%d+$") then return tonumber(s) end
	if k=="color" then
		local r,g,b,a=s:match("^%s*([^,]+),%s*([^,]+),%s*([^,]+),%s*([^,]+)%s*$")
		if r then return {r=tonumber(r),g=tonumber(g),b=tonumber(b),a=tonumber(a)} end
		return nil
	end
	return s
end
M.ValueText=valueText
function M.Import(str)
	if type(str)~="string" or #str>M.maxBytes then return nil,"Profile is too large" end
	str=str:gsub("\r\n","\n"):gsub("\n$","")
	local rows,first={},true
	for line in (str.."\n"):gmatch("(.-)\n") do
		if first then
			if line~=header then return nil,"Expected an Olympus Studio profile" end
			first=false
		else
			if #rows>=M.maxNodes then return nil,"Too many elements" end
			local id,fields=line:match("^([^\t]+)\t(.+)$")
			if not id then return nil,"Invalid element" end
			local row={id=unescape(id)}
			for field in (fields.."\t"):gmatch("(.-)\t") do
				local k,v=field:match("^([%a]+)=(.*)$")
				if not k or k=="id" or row[k]~=nil then return nil,"Invalid property" end
				v=M.ParseValue(k,unescape(v))
				if not M.Valid(k,v) then return nil,"Invalid property "..k end
				row[k]=v
			end
			rows[#rows+1]=row
		end
	end
	local valid,why=M.Export(rows)
	if not valid then return nil,why end
	return rows
end
local Session={}
Session.__index=Session
function M.Open(handle, saved)
	local baseline,err=M.Export(saved or {})
	if not baseline then return nil,err end
	return setmetatable({ handle=handle, rows=M.Import(baseline), saved=baseline, undo={}, redo={} },Session)
end
local function push(stack,value)
	stack[#stack+1]=value
	if #stack>32 then table.remove(stack,1) end
end
function Session:Replace(rows, action)
	local encoded,why=M.Export(rows)
	if not encoded then return false,why end
	local current=M.Export(self.rows)
	if current==encoded then return true end
	local ok,err=self.handle:PreviewLayout(copy(rows))
	if not ok then return false,err end
	if action=="undo" then table.remove(self.undo); push(self.redo,current)
	elseif action=="redo" then table.remove(self.redo); push(self.undo,current)
	else push(self.undo,current); self.redo={} end
	self.rows=M.Import(encoded)
	self.active=true
	return true
end
function Session:Edit(id,fields)
	local nextRows,patch=copy(self.rows)
	for i,row in ipairs(nextRows) do
		if row.id==id then
			if fields then patch=row else table.remove(nextRows,i) end
			break
		end
	end
	if fields then
		if not patch then patch={id=id}; nextRows[#nextRows+1]=patch end
		for k,v in pairs(fields) do
			if k=="id" then return false,"Invalid property" end
			if k=="texture" then patch.atlas=nil elseif k=="atlas" then patch.texture=nil end
			patch[k]=v
		end
	end
	return self:Replace(nextRows)
end
function Session:History(action)
	local stack=action=="undo" and self.undo or self.redo
	if not stack[#stack] then return false,"No edits to "..action end
	return self:Replace(M.Import(stack[#stack]),action)
end
function Session:Commit()
	if not self.active then return true end
	local ok,why=self.handle:CommitLayout()
	if ok then self.saved=M.Export(self.rows); self.undo={}; self.redo={}; self.active=false end
	return ok,why
end
function Session:Cancel()
	local ok,why=self.handle:CancelLayout()
	if ok then self.rows=M.Import(self.saved); self.undo={}; self.redo={}; self.active=false end
	return ok,why
end
function M.Gesture(node, resize, x, y, grid)
	local p=node.properties
	local function snap(v) return math.floor(v/grid+0.5)*grid end
	if resize then return {width=math.max(1,snap((p.width or node.rect.width)+x)),height=math.max(1,snap((p.height or node.rect.height)-y))} end
	return {dx=snap((p.dx or 0)+x),dy=snap((p.dy or 0)+y)}
end
