-- Portable, ordered records. Coordinates are in logical canvas units from its top left.
local _, ns = ...
local M = { width = 760, height = 480, limit = 48, maxBytes = 100000 }
ns.PanelLayout = M
local header = "OLYMPUS-PANEL/1 760x480"
local samples = {
	panel = { 270, 140, "Council" }, text = { 250, 48, "Council notice" },
	button = { 135, 28, "View events" }, texture = { 48, 48, "Interface\\Icons\\INV_Misc_Note_01" },
	atlas = { 140, 80, "UI-HUD-UnitFrame-Target-PortraitOn-Boss-Gold-Winged" },
}
M.styles = {
	panel = {"dialog", "tooltip", "parchment"}, text = {"normal", "heading", "body"},
	button = {"red", "stone"}, atlas = {"original", "muted"}, texture = {"original", "muted"},
}
function M.NewItem(kind)
	local s = samples[kind]
	if s then return { kind = kind, style = M.styles[kind][1], x = 32, y = 32, w = s[1], h = s[2], value = s[3] } end
end
function M.Default()
	local panel, title, icon = M.NewItem("panel"), M.NewItem("text"), M.NewItem("texture")
	panel.w, panel.h = 400, 184
	title.x, title.y, title.value = 120, 90, "The High Council"
	icon.x, icon.y = 56, 84
	return { panel, title, icon }
end
local function integer(v, lo, hi)
	return type(v) == "number" and v >= lo and v <= hi and v == math.floor(v)
end
function M.Valid(o)
	if type(o) ~= "table" or not samples[o.kind] or not integer(o.w, 16, M.width)
		or not integer(o.h, 16, M.height) or not integer(o.x, 0, M.width-o.w)
		or not integer(o.y, 0, M.height-o.h) then return false end
	local supported = false
	for _, style in ipairs(M.styles[o.kind]) do
		if o.style == style then supported = true end
	end
	if not supported then return false end
	local s = o.value
	if type(s) ~= "string" or #s > 512 or s:find("[%z\1-\9\11-\31\127]") then return false end
	if o.kind == "atlas" then return s:match("^[%w_%-]+$") ~= nil end
	if o.kind == "texture" then
		local path = s:lower():gsub("/", "\\")
		return (path:match("^interface\\[%w_%.%-\\]+$") ~= nil and not path:find("..", 1, true)
			and not path:find("\\\\", 1, true) and not path:find("\\.\\", 1, true)
			and not path:match("^interface\\addons\\")) or (s:match("^%d+$") ~= nil and tonumber(s) > 0 and tonumber(s) <= 2147483647)
	end
	return true
end
function M.Copy(o)
	return {kind=o.kind, style=o.style, x=o.x, y=o.y, w=o.w, h=o.h, value=o.value}
end
function M.Place(o, x, y, w, h)
	local function clamp(n, lo, hi) return math.min(hi, math.max(lo, math.floor(n + 0.5))) end
	o.w, o.h = clamp(w, 16, M.width), clamp(h, 16, M.height)
	o.x, o.y = clamp(x, 0, M.width-o.w), clamp(y, 0, M.height-o.h)
end
local function encode(s)
	return (s:gsub("[^%w %.%-%_/]", function(c) return ("%%%02X"):format(c:byte()) end))
end
function M.Export(items)
	if type(items) ~= "table" or #items > M.limit then return nil end
	for k in pairs(items) do if not integer(k, 1, #items) then return nil end end
	local lines = { header }
	for i = 1, #items do
		local o = items[i]
		if not M.Valid(o) then return nil end
		lines[#lines+1] = table.concat({o.kind, o.style, o.x, o.y, o.w, o.h, encode(o.value)}, "\t")
	end
	return table.concat(lines, "\n")
end
function M.Import(s)
	if type(s) ~= "string" or #s > M.maxBytes then return nil, "Layout exceeds the size limit." end
	s = s:gsub("\r\n", "\n"):gsub("\n$", "")
	local items, first = {}, true
	for line in (s.."\n"):gmatch("([^\n]*)\n") do
		if first then
			if line ~= header then return nil, "Expected an Olympus Panel version 1 layout." end
			first = false
		else
			local kind,style,x,y,w,h,v = line:match("^(%a+)\t(%a+)\t(%d+)\t(%d+)\t(%d+)\t(%d+)\t(.*)$")
			if not v or #items >= M.limit or v:gsub("%%[%x][%x]", ""):find("[^%w %.%-%_/]") then
				return nil, "Invalid layer at line "..(#items+2).."."
			end
			local o = {kind=kind, style=style, x=tonumber(x), y=tonumber(y), w=tonumber(w), h=tonumber(h),
				value=(v:gsub("%%(%x%x)", function(n) return string.char(tonumber(n,16)) end))}
			if not M.Valid(o) then return nil, "Invalid properties at line "..(#items+2).."." end
			items[#items+1] = o
		end
	end
	return items
end
