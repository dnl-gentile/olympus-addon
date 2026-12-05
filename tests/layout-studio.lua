-- Exercise the public layout handle against actual addon modules and Forever's strict widget model.
local test, eq, root = ...
local client

local function session(pending)
	client = client or assert(loadfile(root .. "tests/gamepad.lua"))("--debug")
	local C, ns = client.Session(false)
	C.loadedAddOns.OlympusFxLab, C.addOnTitles.OlympusFxLab = true, "Olympus FX Lab"
	local api = assert(C.env.OlympusAPI.Register("OlympusFxLab"))
	if not pending then ns.Consent.Choose("api:olympusfxlab", true) end
	return C, ns.LayoutStudio, api, ns
end

local function frame(C, parent, width)
	local f = C.NewWidget("Frame", nil, parent or C.env.UIParent)
	f:SetSize(width or 100, 40)
	f:SetPoint("CENTER", parent or C.env.UIParent, "CENTER", 11, -7)
	return f
end

local function assertData(value, seen)
	local kind = type(value)
	if kind == "table" then
		assert(getmetatable(value) == nil and not seen[value], "snapshot contains a widget, metatable or cycle")
		seen[value] = true
		for k, v in pairs(value) do
			assert(type(k) == "string" or type(k) == "number", "non-data key")
			assertData(v, seen)
		end
		seen[value] = nil
	else
		assert(kind == "string" or kind == "number" or kind == "boolean", "snapshot contains " .. kind)
		assert(value ~= "PRIVATE PLAYER WHISPER", "live text escaped into layout data")
	end
end

test("layout studio: enumeration stays within registered trees and exports detached plain data", function()
	local C, studio, api = session()
	local owner = frame(C)
	local excluded = frame(C, owner)
	local foreign = frame(C, excluded)
	local private = foreign:CreateFontString()
	private:SetText("PRIVATE PLAYER WHISPER")
	local ownedText = owner:CreateFontString()
	ownedText:SetText("PRIVATE PLAYER WHISPER")
	local unrelated = frame(C)
	local reads = 0
	local function trap() reads = reads + 1; error("enumeration crossed ownership boundary") end
	for _, widget in ipairs({ C.env.UIParent, excluded, foreign, unrelated }) do
		widget.GetChildren, widget.GetRegions = trap, trap
	end
	studio.Exclude(excluded)
	studio.Root("qa.window", owner, "QA window")
	local before = assert(api:GetLayoutNodes())
	assertData(before, {})
	eq(reads, 0, "private and game trees untouched")
	local added = frame(C, owner)
	eq(#assert(api:GetLayoutNodes()), #before, "inspector refresh does not adopt unknown children")
	studio.AfterLayout("qa.window")
	local after = assert(api:GetLayoutNodes())
	eq(#after, #before + 1, "one owned child is discoverable")
	local originalIds, addedId = {}, nil
	for _, entry in ipairs(before) do originalIds[entry.id] = true end
	for _, entry in ipairs(after) do if not originalIds[entry.id] then addedId = entry.id end end
	assert(addedId, "owned child has an editable identity")
	after[1].id = "corrupt copy"
	local fresh = assert(api:GetLayoutNodes())
	assert(fresh[1].id ~= "corrupt copy", "editing a snapshot does not alter registry state")
	added:SetParent(unrelated)
	eq(api:PreviewLayout({ { id = addedId, width = 195 } }), false, "a stale selection cannot edit a foreign object")
	eq(added:GetWidth(), 100)
	eq(#assert(api:GetLayoutNodes()), #before, "moved child no longer belongs to the window")
	eq(reads, 0, "no global or foreign traversal on refresh")
end)

test("layout studio: idle redraws avoid tree walks and replacement drafts roll back atomically", function()
	local C, studio, api = session()
	local a, b = frame(C), frame(C)
	local scans, getChildren = 0, a.GetChildren
	function a:GetChildren()
		scans = scans + 1
		return getChildren(self)
	end
	studio.Root("qa.first", a, "First")
	studio.Root("qa.second", b, "Second")
	for _ = 1, 10 do
		studio.BeforeLayout("qa.first")
		studio.AfterLayout("qa.first")
	end
	eq(scans, 0, "idle registration and redraws do not enumerate")
	local function patch(id, width) return { id = id, width = width } end
	assert(api:GetLayoutNodes())
	assert(api:PreviewLayout({ patch("qa.first", 150) }))
	eq(a:GetWidth(), 150)
	local writes, setWidth = 0, a.SetWidth
	function a:SetWidth(v) writes = writes + 1; return setWidth(self, v) end
	local setSize = a.SetSize
	function a:SetSize(w, h) writes = writes + 1; return setSize(self, w, h) end
	eq(api:PreviewLayout({ patch("qa.first", 33), patch("qa.second", -9) }), false)
	eq(writes, 0, "malformed replacement rejected before first write")
	eq(a:GetWidth(), 150, "previous preview survives rejection")
	local faults = 0
	local function reject(fn)
		return function(self, w, ...)
			if w == 241 then faults = faults + 1; error("injected failure") end
			return fn(self, w, ...)
		end
	end
	b.SetWidth, b.SetSize = reject(b.SetWidth), reject(b.SetSize)
	eq(api:PreviewLayout({ patch("qa.first", 191), patch("qa.second", 241) }), false)
	assert(faults > 0, "live client setter failed")
	eq(a:GetWidth(), 150, "previous preview restored across setter failure")
	eq(b:GetWidth(), 100, "second object restored")
	assert(api:CancelLayout())
	eq(a:GetWidth(), 100)
end)

test("layout studio: saved overrides follow a replacement window and restore its own baseline", function()
	local C, studio, api = session()
	local old = frame(C)
	studio.Root("qa.replace", old, "Replacement")
	assert(api:GetLayoutNodes())
	assert(api:PreviewLayout({ { id = "qa.replace", width = 225 } }))
	assert(api:CommitLayout())
	local new = frame(C, nil, 130)
	studio.Root("qa.replace", new, "Replacement")
	studio.AfterLayout("qa.replace")
	eq(new:GetWidth(), 225, "replacement receives committed width")
	studio.BeforeLayout("qa.replace")
	new:SetWidth(160)
	studio.AfterLayout("qa.replace")
	eq(new:GetWidth(), 225, "ordinary rendering preserves override")
	assert(api:ResetLayout("qa.replace"))
	eq(new:GetWidth(), 160, "reset restores the replacement's newest baseline")
end)

test("layout studio: safety is rechecked after selection and in combat", function()
	local C, studio, api = session()
	local owner = frame(C)
	studio.Root("qa.guard", owner, "Guarded")
	assert(api:GetLayoutNodes())
	local patch = { { id = "qa.guard", alpha = 0.25 } }
	for _, method in ipairs({ "IsForbidden", "IsProtected", "IsAnchoringRestricted" }) do
		local original = owner[method]
		owner[method] = function() return true end
		eq(api:PreviewLayout(patch), false, method .. " checked again before touching the object")
		eq(owner:GetAlpha(), 1)
		owner[method] = original
	end
	C.combat = true
	eq(api:PreviewLayout(patch), false, "combat entry after selection")
	eq(owner:GetAlpha(), 1)
	C.combat = false
	assert(api:PreviewLayout(patch))
	eq(owner:GetAlpha(), 0.25)
	assert(api:CancelLayout())
	eq(owner:GetAlpha(), 1)
end)

test("layout studio: Olympus window is represented while an installed addon's active page stays private", function()
	local C, _, api, ns = session()
	C.loadedAddOns.ExamplePage, C.addOnTitles.ExamplePage = true, "Example page"
	local foreign = assert(C.env.OlympusAPI.Register("ExamplePage"))
	local page, reads = nil, 0
	assert(foreign:RegisterSurface({
		label = "Example", icon = 134400, availableWhenLocked = true,
		build = function(host)
			page = host
			local child = frame(C, host)
			child:CreateFontString():SetText("PRIVATE PLAYER WHISPER")
			local function trap() reads = reads + 1; error("scanned a third-party page") end
			host.GetChildren, host.GetRegions = trap, trap
		end,
	}))
	assert(foreign:OpenSurface())
	assert(page, "actual foreign surface built by Olympus")
	local nodes = assert(api:GetLayoutNodes())
	local shell = assert(client.Main(C), "actual Olympus main window")
	local shellId, found = "main." .. shell.style, {}
	for _, node in ipairs(nodes) do found[node.id] = node end
	assert(found[shellId], "opening the actual shell registers its own root")
	assert(found[shellId .. ".total"], "header total has a persistent semantic identity")
	assert(found[shellId .. ".view.realm"], "the native Realm page is present in the same tree")
	for _, family in ipairs({ { "buttons", shell.buttons }, { "detailButtons", shell.detailButtons },
		{ "colHeader.column", shell.colHeader.buttons } }) do
		assert(#family[2] > 0, "native slots exist in " .. family[1])
		for i = 1, #family[2] do
			local slot = assert(found[shellId .. "." .. family[1] .. "." .. i], "missing " .. family[1] .. " slot " .. i)
			eq(slot.persistable, true, "fixed physical slot supports saved edits")
		end
	end
	assertData(nodes, {})
	eq(reads, 0, "page supplied to the external writer is an ownership boundary")
	ns.Consent.Choose("api:examplepage", true)
	ns.Groups.Reset()
	local groupPage
	assert(foreign:RegisterGroupPanel({
		label = "Example group", build = function(host)
			groupPage = host
			local child = frame(C, host)
			child:CreateFontString():SetText("PRIVATE PLAYER WHISPER")
			host.GetChildren = function() reads = reads + 1; error("scanned a third-party group panel") end
		end,
	}))
	ns.Groups.Show("D", true)
	ns.Board.Open()
	C.Advance(0.2)
	assert(groupPage, "actual group panel built by Olympus")
	assertData(assert(api:GetLayoutNodes()), {})
	eq(reads, 0, "groups panel is also opaque")
	assert(api:CancelLayout())
	ns.UI.Refresh()
	local bindings, bind = 0, ns.LayoutStudio.Bind
	ns.LayoutStudio.Bind = function(...)
		bindings = bindings + 1
		return bind(...)
	end
	for _ = 1, 3 do ns.UI.Refresh() end
	eq(bindings, 0, "redrawing the same native shell and rows reuses their registered identities")
end)

test("layout studio: offsets preserve multiple relative anchors and cancellation restores their targets", function()
	local C, studio, api = session()
	local owner, relative = frame(C), frame(C)
	owner:ClearAllPoints()
	owner:SetPoint("TOPLEFT", relative, "TOPLEFT", 4, -8)
	owner:SetPoint("BOTTOMRIGHT", relative, "BOTTOMRIGHT", -12, 16)
	studio.Root("qa.anchors", owner, "Anchors")
	assert(api:GetLayoutNodes())
	assert(api:PreviewLayout({ { id = "qa.anchors", dx = 10, dy = -2 } }))
	local function check(dX, dY)
		eq(owner:GetNumPoints(), 2)
		for i, expected in ipairs({ { "TOPLEFT", 4, -8 }, { "BOTTOMRIGHT", -12, 16 } }) do
			local point, target, relativePoint, x, y = owner:GetPoint(i)
			eq(point, expected[1]); eq(target, relative); eq(relativePoint, expected[1])
			eq(x, expected[2] + dX); eq(y, expected[3] + dY)
		end
	end
	check(10, -2)
	assert(api:CancelLayout())
	check(0, 0)
	local baselineWidth, baselineHeight = owner:GetSize()
	assert(api:PreviewLayout({ { id = "qa.anchors", width = baselineWidth + 20, height = baselineHeight + 30 } }))
	-- Opposing anchors govern a constrained region's effective dimensions. Resizing must
	-- move its right/bottom edges and preserve the top-left corner shown by the editor.
	local p1, target1, rel1, left, top = owner:GetPoint(1)
	local p2, target2, rel2, right, bottom = owner:GetPoint(2)
	eq(p1, "TOPLEFT"); eq(rel1, "TOPLEFT"); eq(target1, relative)
	eq(p2, "BOTTOMRIGHT"); eq(rel2, "BOTTOMRIGHT"); eq(target2, relative)
	eq(left, 4); eq(top, -8); eq(right, 8); eq(bottom, -14)
	assert(api:CancelLayout())
	check(0, 0)

	-- For a single CENTER anchor the client keeps an explicit size. Reconstruct its
	-- edges relative to the same reference center to check the actual move and resize.
	local centered = frame(C)
	studio.Root("qa.center", centered, "Centered")
	assert(api:GetLayoutNodes())
	local function edges()
		local p, target, relPoint, x, y = centered:GetPoint(1)
		eq(p, "CENTER"); eq(target, C.env.UIParent); eq(relPoint, "CENTER")
		local w, h = centered:GetSize()
		return x - w / 2, y + h / 2, x + w / 2, y - h / 2
	end
	local x0, top0, right0, bottom0 = edges()
	assert(api:PreviewLayout({ { id = "qa.center", width = 120, height = 70 } }))
	local x1, top1, right1, bottom1 = edges()
	eq(x1, x0); eq(top1, top0); eq(right1, right0 + 20); eq(bottom1, bottom0 - 30)
	eq(select(4, centered:GetPoint(1)), 21)
	eq(select(5, centered:GetPoint(1)), -22)
	assert(api:CancelLayout())
	eq(centered:GetWidth(), 100); eq(centered:GetHeight(), 40)
	eq(select(4, centered:GetPoint(1)), 11)
	eq(select(5, centered:GetPoint(1)), -7)
end)

test("layout studio: named regions retain fonts, atlas cropping, color and layer after cancellation", function()
	local C, studio, api = session()
	local owner = frame(C)
	local font, texture = owner:CreateFontString(), owner:CreateTexture()
	font:SetFont("Fonts\\FRIZQT__.TTF", 16, "")
	font:SetTextColor(0.1, 0.2, 0.3, 0.4)
	texture:SetAtlas("QuestNormal")
	texture:SetTexCoord(0.2, 0.7, 0.3, 0.6)
	texture:SetDrawLayer("OVERLAY", 2)
	studio.Root("qa.region", owner, "Regions")
	studio.Bind("qa.font", font, { parentId = "qa.region", label = "Label" })
	studio.Bind("qa.texture", texture, { parentId = "qa.region", label = "Art" })
	assert(api:GetLayoutNodes())
	for _, face in ipairs({ "Interface/Art/font.ttf", "Fonts/file.lua", "Fonts/../bad.ttf" }) do
		eq(api:PreviewLayout({ { id = "qa.font", font = face } }), false)
		eq(font:GetFont(), "Fonts\\FRIZQT__.TTF")
	end
	assert(api:PreviewLayout({
		{ id = "qa.font", font = "Fonts\\MORPHEUS.TTF", fontSize = 21, fontFlags = "OUTLINE", color = { r = 1, g = 0, b = 0.5, a = 1 } },
		{ id = "qa.texture", atlas = "QuestRepeatable", drawLayer = "BACKGROUND", blendMode = "ADD" },
	}))
	eq(font:GetFont(), "Fonts\\MORPHEUS.TTF")
	eq(select(2, font:GetFont()), 21)
	eq(select(3, font:GetFont()), "OUTLINE")
	eq(font:GetTextColor(), 1)
	eq(texture:GetDrawLayer(), "BACKGROUND")
	eq(texture:GetBlendMode(), "ADD")
	eq(texture:GetAtlas(), "QuestRepeatable")
	assert(api:CancelLayout())
	eq(font:GetFont(), "Fonts\\FRIZQT__.TTF")
	eq(select(2, font:GetFont()), 16)
	eq(select(3, font:GetFont()), "")
	eq(font:GetTextColor(), 0.1)
	eq(texture:GetAtlas(), "QuestNormal")
	eq(texture:GetDrawLayer(), "OVERLAY")
	eq(select(2, texture:GetDrawLayer()), 2)
	eq(texture:GetBlendMode(), "BLEND")
	eq(table.concat({ texture:GetTexCoord() }, ","), "0.2,0.3,0.2,0.6,0.7,0.3,0.7,0.6")
end)

test("layout studio: discovery stops within its depth budget without inspecting deeper regions", function()
	local C, studio, api = session()
	local tree = frame(C)
	studio.Root("qa.deep", tree, "Deep tree")
	local deepest = tree
	for _ = 1, 64 do deepest = frame(C, deepest) end
	local reads = 0
	deepest.GetChildren = function() reads = reads + 1; error("unbounded descent") end
	local nodes = assert(api:GetLayoutNodes())
	eq(reads, 0)
	local total = 0
	for _, entry in ipairs(nodes) do
		if entry.id:sub(1, 7) == "qa.deep" then total = total + 1 end
	end
	assert(total > 1 and total < 65, "bounded traversal includes the shallow branch")
end)

test("layout studio: the installed FxLab handle requires consent and other handles cannot edit", function()
	local C, studio, api, ns = session(true)
	local owner = frame(C)
	studio.Root("qa.consent", owner, "Consent")
	local patch = { { id = "qa.consent", width = 170 } }
	local nodes, reason = api:GetLayoutNodes()
	assert(not nodes); eq(reason, "permission", "FxLab awaits player consent")
	local applied, why = api:PreviewLayout(patch)
	assert(not applied); eq(why, "permission")
	eq(owner:GetWidth(), 100)
	C.loadedAddOns.SecondEditor, C.addOnTitles.SecondEditor = true, "Second editor"
	local other = assert(C.env.OlympusAPI.Register("SecondEditor"))
	ns.Consent.Choose("api:secondeditor", true)
	for _, method in ipairs({ "GetLayoutNodes", "GetLayoutState", "PreviewLayout", "CommitLayout", "CancelLayout", "ResetLayout", "OpenLayoutSurface" }) do
		local result, refusal = other[method](other, method == "OpenLayoutSurface" and "main" or patch)
		if method == "GetLayoutNodes" or method == "GetLayoutState" then
			eq(result, nil, method .. " withheld")
		else
			eq(result, false, method .. " denied")
		end
		eq(refusal, "unauthorized", method .. " restricted to FxLab")
	end
	eq(owner:GetWidth(), 100)
	ns.Consent.Choose("api:olympusfxlab", true)
	assert(api:GetLayoutNodes())
	assert(api:PreviewLayout(patch))
	local otherDraft, busy = studio.PreviewLayout("another", { { id = "qa.consent", width = 50 } })
	assert(not otherDraft); eq(busy, "busy", "backend prevents competing preview owners")
	eq(owner:GetWidth(), 170)
	assert(api:CommitLayout())
	local otherSaved, denied = studio.PreviewLayout("another", patch)
	assert(not otherSaved); eq(denied, "owner", "backend preserves the committed owner's profile")
	eq(owner:GetWidth(), 170)
	assert(api:ResetLayout())
	eq(owner:GetWidth(), 100)
end)

test("layout studio: a recycled row takes the edit only while it represents the saved row identity", function()
	local C, studio, api = session()
	local owner = frame(C)
	local row = frame(C, owner, 120)
	studio.Root("qa.rows", owner, "Rows")
	local function bind(id)
		studio.Bind(id, row, { parentId = "qa.rows", label = "Row" })
	end
	bind("qa.rows.first")
	assert(api:GetLayoutNodes())
	assert(api:PreviewLayout({ { id = "qa.rows.first", width = 190 } }))
	assert(api:CommitLayout())
	local function render(id, width)
		studio.BeforeLayout("qa.rows")
		row:SetWidth(width)
		bind(id)
		studio.AfterLayout("qa.rows")
	end
	render("qa.rows.other", 140)
	eq(row:GetWidth(), 140, "the recycled physical widget does not inherit another row's edit")
	render("qa.rows.first", 145)
	eq(row:GetWidth(), 190, "the saved identity returns")
	assert(api:ResetLayout("qa.rows.first"))
	eq(row:GetWidth(), 145, "reset restores the latest native layout")
end)

-- A native error used to skip AfterLayout. The next healthy redraw still appeared nested
-- and never reapplied the saved visual override. Preserve the error for its existing caller.
for _, boundary in ipairs({ "Views.Render", "UI.Layout" }) do
	test("layout studio: native errors release " .. boundary .. " before the next healthy redraw", function()
		local C, _, api, ns = session()
		assert(ns.UI.SelectTab("realm"))
		local shell = assert(client.Main(C))
		assert(api:GetLayoutNodes())
		local baseline = shell.total:GetAlpha()
		assert(api:PreviewLayout({ { id = "main." .. shell.style .. ".total", alpha = 0.375 } }))
		assert(api:CommitLayout())
		local run, target, key
		if boundary == "Views.Render" then
			target, key = ns.Views, "DrawMeter"
			run = function() ns.Views.Render(shell.views.realm, { { text = "A row" } }) end
		else
			target, key = shell.scroll, "SetPoint"
			run = ns.UI.Layout
		end
		local original, failures = target[key], 0
		target[key] = function(...)
			target[key] = original
			failures = failures + 1
			error("injected native render failure")
		end
		local ok, reason = pcall(run)
		assert(not ok and tostring(reason):find("injected native render failure", 1, true), "caller receives the native error")
		eq(failures, 1)
		run()
		eq(shell.total:GetAlpha(), 0.375, "a healthy later redraw reapplies the stored override")
		assert(api:ResetLayout())
		eq(shell.total:GetAlpha(), baseline, "reset remains reversible after native failure")
	end)
end

test("layout studio: separate FxLab controls edit the actual Olympus header through its public handle", function()
	client = client or assert(loadfile(root .. "tests/gamepad.lua"))("--debug")
	local C, ns = client.Session(false)
	C.loadedAddOns.OlympusFxLab, C.addOnTitles.OlympusFxLab = true, "Olympus FX Lab"
	local lab, saved = {}, {}
	for _, file in ipairs({ "OlympusFxLab", "StudioModel", "StudioArtwork", "StudioEditor" }) do
		local chunk = assert(loadfile(root .. "tools/fxlab/OlympusFxLab/" .. file .. ".lua"))
		setfenv(chunk, C.env)("OlympusFxLab", lab)
	end
	assert(ns.UI.SelectTab("realm"))
	-- The actual tool registers itself on the first open and respects the public consent flow.
	eq(lab.OpenStudio(saved), false)
	ns.Consent.Choose("api:olympusfxlab", true)
	assert(lab.OpenStudio(saved))
	local shell, tool = assert(client.Main(C)), assert(C.env.OlympusFxLabStudio)
	local id = "main." .. shell.style .. ".total"
	local function widget(predicate)
		for _, w in ipairs(C.created) do
			local p = w
			while p and p ~= tool do p = p:GetParent() end
			if p and predicate(w) then return w end
		end
		error("missing visible editor control")
	end
	local query = widget(function(w) return w.kind == "EditBox" and w:IsVisible() and w:GetScript("OnTextChanged") end)
	query:SetText(id)
	C.Fire1(query, "OnTextChanged")
	local tree = widget(function(w) return w.kind == "Button" and w:IsVisible() and rawget(w, "id") == id end)
	C.Click(tree)
	local function enter(label, value)
		local title = widget(function(w) return w.kind == "FontString" and w:IsVisible() and w:GetText() == label end)
		local parent, y = title:GetParent(), select(5, title:GetPoint())
		local field = widget(function(w)
			return w.kind == "EditBox" and w:IsVisible() and w:GetParent() == parent and select(5, w:GetPoint()) == y + 4
		end)
		field:SetText(tostring(value))
		C.Fire1(field, "OnEnterPressed")
	end
	local function click(label)
		C.Click(widget(function(w) return w.kind == "Button" and w:IsVisible() and w:GetText() == label end))
	end
	local originalX = select(4, shell.total:GetPoint())
	enter("Width", 173)
	eq(shell.total:GetWidth(), 173)
	enter("Offset X", 12)
	eq(select(4, shell.total:GetPoint()), originalX + 12)
	click("Save layout")
	assert(saved.studio and saved.studio.profile, "tool saved the portable profile")
	eq(ns.db.layoutStudio.patches[id].width, 173)
	enter("Width", 141)
	eq(shell.total:GetWidth(), 141)
	click("Cancel edits")
	eq(shell.total:GetWidth(), 173)
	eq(select(4, shell.total:GetPoint()), originalX + 12)
	lab.CloseStudio()
	eq(tool:IsShown(), false)
end)

test("layout studio: classic and HD council bulletins retain separate visual profiles", function()
	local C, _, api, ns = session()
	local function open(style)
		local host = frame(C, nil, 520)
		host:SetHeight(420)
		host.style, host.councilOverlay = style, true
		ns.CouncilBulletin.Refresh(host, true)
		return host, assert(host.councilBulletin)
	end
	local old, first = open("old")
	assert(api:GetLayoutNodes())
	assert(api:PreviewLayout({ { id = "window.councilBulletin.old", alpha = 0.625 } }))
	assert(api:CommitLayout())
	local hd, second = open("hd")
	eq(second:GetAlpha(), 1)
	local ids = {}
	for _, node in ipairs(assert(api:GetLayoutNodes())) do ids[node.id] = true end
	assert(ids["window.councilBulletin.old"] and ids["window.councilBulletin.hd"])
	ns.CouncilBulletin.Refresh(hd, true)
	ns.CouncilBulletin.Refresh(old, true)
	eq(first:GetAlpha(), 0.625)
	eq(second:GetAlpha(), 1, "HD does not inherit the classic skin's edit")
	assert(api:ResetLayout())
	eq(first:GetAlpha(), 1)
end)

test("layout studio: resizing the real shell survives synchronous native OnSizeChanged and keeps child layout", function()
	local C, _, api, ns = session()
	assert(ns.UI.SelectTab("realm"))
	local shell = assert(client.Main(C))
	local prefix = "main." .. shell.style
	local native = assert(shell:GetScript("OnSizeChanged"))
	local setWidth = shell.SetWidth
	local original, childWidth = shell:GetWidth(), shell.views.realm:GetWidth()
	local otherWidth = shell.views.crafters:GetWidth()
	local calls, depth, maximum = 0, 0, 0
	-- The fixture's generic setter stores dimensions. This instance also delivers the real
	-- OnSizeChanged script installed by UI.lua, synchronously, for each actual size change.
	function shell:SetWidth(value)
		local old = self:GetWidth()
		setWidth(self, value)
		if value == old then return end
		calls, depth = calls + 1, depth + 1
		maximum = math.max(maximum, depth)
		assert(depth < 5 and calls < 25, "recursive native resize")
		native(self, value, self:GetHeight())
		depth = depth - 1
	end
	assert(api:GetLayoutNodes())
	assert(api:PreviewLayout({ { id = prefix, width = original + 64 } }))
	eq(shell:GetWidth(), original + 64)
	eq(shell.views.crafters:GetWidth(), otherWidth + 64, "native layout resized an unedited child")
	assert(api:CancelLayout())
	eq(shell:GetWidth(), original)
	eq(shell.views.realm:GetWidth(), childWidth)
	local patches = { { id = prefix, width = original + 40 }, { id = prefix .. ".view.realm", width = childWidth + 110 } }
	assert(api:PreviewLayout(patches))
	assert(api:CommitLayout())
	eq(shell:GetWidth(), original + 40)
	eq(shell.views.realm:GetWidth(), childWidth + 110, "a native parent callback preserves the child's explicit edit")
	eq(shell.views.crafters:GetWidth(), otherWidth + 40)
	assert(api:ResetLayout(prefix .. ".view.realm"))
	eq(shell.views.realm:GetWidth(), childWidth + 40, "removing the child edit uses the parent's current width")
	assert(api:ResetLayout())
	eq(shell:GetWidth(), original)
	eq(shell.views.realm:GetWidth(), childWidth)
	eq(shell.views.crafters:GetWidth(), otherWidth)
	assert(calls >= 4 and maximum == 1, "native callbacks ran without recursive editor mutation")
end)

test("layout studio: saved Realm action button slot keeps its native click after redraw and reset", function()
	local C, _, api, ns = session()
	assert(ns.UI.SelectTab("realm"))
	local shell = assert(client.Main(C))
	local slot, id = shell.buttons[1], "main." .. shell.style .. ".buttons.1"
	local oldWidth, originalClick = slot:GetWidth(), assert(slot:GetScript("OnClick"))
	assert(api:GetLayoutNodes())
	assert(api:PreviewLayout({ { id = id, width = oldWidth + 17 } }))
	eq(slot:GetScript("OnClick"), originalClick)
	assert(api:CommitLayout())
	ns.UI.Refresh()
	eq(slot:GetWidth(), oldWidth + 17, "native redraw retains the saved slot width")
	local rebound = assert(slot:GetScript("OnClick"))
	assert(api:PreviewLayout({ { id = id, width = oldWidth + 25 } }))
	assert(api:CancelLayout())
	eq(slot:GetWidth(), oldWidth + 17)
	eq(slot:GetScript("OnClick"), rebound, "preview and cancellation preserve the native handler")
	local expanded, expand = nil, ns.Views.ExpandAll
	ns.Views.ExpandAll = function(on) expanded = on; return expand(on) end
	C.Click(slot)
	eq(expanded, true, "edited slot still performs the Realm Expand All action")
	eq(slot:GetWidth(), oldWidth + 17, "click-triggered redraw preserves the slot edit")
	local clicked = assert(slot:GetScript("OnClick"))
	assert(api:ResetLayout(id))
	eq(slot:GetWidth(), oldWidth, "reset restores the native action width")
	eq(slot:GetScript("OnClick"), clicked)
end)
