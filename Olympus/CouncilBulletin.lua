local _, ns = ...
local L = ns.L
local Bulletin = {}
ns.CouncilBulletin = Bulletin

local function EventLink()
	if not ns.IsMember() or not (ns.Week and ns.Week.Section) then return end
	return { text = ns.Views.Gold("> " .. L.COUNCIL_EVENTS), onClick = function()
		ns.Views.ShowDecreePage("councilevents")
	end }
end

local function EventLines(query)
	if not ns.IsMember() then return {} end
	local lines = { { text = L.OFFICER_MUSTER_BACK, onClick = function() ns.Views.ShowDecreePage(nil) end },
		{ header = true, text = L.COUNCIL_EVENTS } }
	ns.Week.Section(lines, query)
	return lines
end

ns.DecreePages = ns.DecreePages or {}
table.insert(ns.DecreePages, { key = "councilevents", Link = EventLink, Lines = EventLines })

-- These prefixes travel as ordinary royal decree text, including on older clients.
local function CardFor(d)
	if d.kind == "ROYAL" then
		local tag = (d.text or ""):match("^%[(%a+)%]%s+")
		tag = tag and tag:lower()
		if tag == "news" or tag == "urgent" then return tag, true end
		return "edict"
	end
	if d.kind == "ARMS" or d.kind == "MUSTER" then return "urgent" end
	if d.kind == "HERALDRY" then return "edict" end
end

function Bulletin.Content()
	local cards = {}
	if not ns.IsMember() then return cards end
	local guild = GetGuildInfo("player")
	for _, d in ipairs(ns.Decree.Active()) do
		if not d.preview and (d.scope ~= "guild" or guild == d.guild)
			and not ns.Moderation.Hides(d.issuer, d.guild, true) then
			local key, prefixed = CardFor(d)
			if key and not cards[key] then
				local words = ns.Decree.Words(d)
				if prefixed then words = words:gsub("^%[%a+%]%s+", "", 1) end
				local label = ns.Decree.Label(d)
				cards[key] = words == "" and label or label .. " · " .. words
			end
		end
	end
	local news = {}
	if cards.news then news[1] = cards.news end
	local now = ns.Now()
	for _, e in ipairs(ns.Week.Entries(now)) do
		if #news >= 2 then break end
		if e.at >= now and not e.preview and not (e.agenda and e.mine and ns.King.Preview())
			and (not e.guildOnly or e.setterGuild == guild) then
			news[#news + 1] = ns.Week.DayLabel(e.at) .. " " .. ns.Week.TimeLabel(e.at) .. " · " .. e.title
		end
	end
	cards.news = #news > 0 and table.concat(news, "\n") or nil
	return cards
end

local designs = {
	{ "urgent", "COUNCIL_URGENT", "COUNCIL_NO_URGENT", "Ability_Warrior_WarCry", 0.28, 0.045, 0.025 },
	{ "edict", "COUNCIL_EDICT", "COUNCIL_NO_EDICT", "INV_Letter_15", 0.12, 0.085, 0.055 },
	{ "news", "COUNCIL_NEWS", "COUNCIL_NO_NEWS", "INV_Scroll_04", 0.15, 0.105, 0.055 },
}

local function BulletinId(main)
	return "window.councilBulletin." .. (main.style or "default")
end

local function MakeCard(frame, design, rootId) -- gp:council-bulletin
	if not ns.Gate.Allowed("council-bulletin") then return end
	local card = CreateFrame("Frame", nil, frame)
	local rim = card:CreateTexture(nil, "BACKGROUND")
	rim:SetAllPoints()
	rim:SetColorTexture(0.60, 0.42, 0.17, 1)
	local ground = card:CreateTexture(nil, "BORDER")
	ground:SetPoint("TOPLEFT", 1, -1)
	ground:SetPoint("BOTTOMRIGHT", -1, 1)
	ground:SetColorTexture(design[5], design[6], design[7], 1)
	local paper = card:CreateTexture(nil, "BORDER", nil, 1)
	paper:SetAllPoints(ground)
	paper:SetTexture("Interface\\QuestFrame\\QuestBG")
	paper:SetTexCoord(0, 296 / 512, 0, 331 / 512)
	paper:SetVertexColor(design[5], design[6], design[7], 0.65)
	local icon = card:CreateTexture(nil, "ARTWORK")
	icon:SetTexture("Interface\\Icons\\" .. design[4])
	local edict = design[1] == "edict"
	if edict then
		icon:SetPoint("BOTTOMRIGHT", -7, 7)
		icon:SetSize(33, 33)
	else
		icon:SetPoint("TOPLEFT", 9, -7)
		icon:SetSize(19, 19)
	end
	local title = card:CreateFontString(nil, "OVERLAY", "GameFontNormal")
	if design[1] == "urgent" then
		title:SetPoint("TOPLEFT", 34, -10)
		title:SetPoint("TOPRIGHT", -6, -10)
	elseif edict then
		title:SetPoint("TOPLEFT", 10, -10)
	else
		title:SetPoint("LEFT", icon, "RIGHT", 6, 0)
	end
	title:SetText(L[design[2]])
	local body = card:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	body:SetPoint("TOPLEFT", 10, -31)
	body:SetJustifyH(design[1] == "urgent" and "CENTER" or "LEFT")
	body:SetJustifyV("TOP")
	if ns.LayoutStudio then
		local id = rootId .. "." .. design[1]
		ns.LayoutStudio.Bind(id, card, { parentId = rootId, label = design[1] })
		for role, widget in pairs({ border = rim, ground = ground, paper = paper, icon = icon, title = title, body = body }) do
			ns.LayoutStudio.Bind(id .. "." .. role, widget, { parentId = id, label = role })
		end
	end
	return body
end

local function CreateBulletin(main) -- gp:council-bulletin
	if not ns.Gate.Allowed("council-bulletin") then return end
	local frame = ns.Window(nil, main, { title = L.COUNCIL_BULLETIN, escape = false })
	frame:EnableMouse(true)
	ns.SetWindowLevel(frame, main:GetFrameLevel() + 20)
	local rootId = BulletinId(main)
	frame.bodies = {}
	for i, design in ipairs(designs) do frame.bodies[i] = MakeCard(frame, design, rootId) end
	local events = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
	events:SetPoint("BOTTOMLEFT", 13, 10)
	events:SetPoint("BOTTOMRIGHT", -13, 10)
	events:SetHeight(23)
	events:SetText(L.COUNCIL_EVENTS)
	events:SetScript("OnClick", function() -- gp:council-bulletin
		if not ns.Gate.Allowed("council-bulletin") then return end
		if ns.IsMember() and ns.UI.SelectTab("decrees") then ns.Views.ShowDecreePage("councilevents") end
	end)
	frame.events = events
	frame.onCloseCallback = function() -- gp:council-bulletin
		if not ns.Gate.Allowed("council-bulletin") then return end
		ns.db.councilBulletinClosed = true
		main.councilOverlay = nil
		frame:Hide()
		ns.UI.Refresh()
		return false
	end
	-- BasicFrameTemplateWithInset clients can have a different close-button script.
	if frame.CloseButton then frame.CloseButton:SetScript("OnClick", frame.onCloseCallback) end
	if ns.LayoutStudio then
		ns.LayoutStudio.Bind(rootId .. ".events", events, { parentId = rootId, label = "Events" })
		ns.LayoutStudio.Root(rootId, frame, "Council bulletin (" .. (main.style or "default") .. ")")
	end
	return frame
end

local function DrawBulletin(frame, main, room, side) -- gp:council-bulletin
	if not ns.Gate.Allowed("council-bulletin") then return end
	local width = math.min(342, side and room or math.max(250, main:GetWidth() - 16))
	frame:SetWidth(width)
	frame:ClearAllPoints()
	if side then frame:SetPoint("TOPRIGHT", main, "TOPLEFT", -48, 0)
	else frame:SetPoint("TOP", main, "TOP", 0, -12) end
	local content = Bulletin.Content()
	local top = 31
	for i, design in ipairs(designs) do
		local body = frame.bodies[i]
		local card = body:GetParent()
		card:ClearAllPoints()
		card:SetPoint("TOPLEFT", 12, -top)
		card:SetWidth(width - 24)
		body:SetWidth(width - (design[1] == "edict" and 80 or 44))
		body:SetText(content[design[1]] or L[design[3]])
		local height = math.max(70, math.ceil(body:GetStringHeight() or 0) + 39)
		card:SetHeight(height)
		top = top + height + 5
	end
	local height = top + 35
	frame:SetHeight(height)
	frame:SetScale(math.min(1, (main:GetHeight() - 16) / height, (main:GetWidth() - 8) / width))
	frame:Show()
end

-- Leave a clear strip for the main window's left tab rail. At a screen edge or
-- while docked, offer the same window on demand over the census instead.
function Bulletin.Refresh(main, eligible) -- gp:council-bulletin
	if not ns.Gate.Allowed("council-bulletin") then return end
	local frame = main.councilBulletin
	if not eligible or not (ns.Decree and ns.Decree.Active and ns.Week and ns.Week.Entries
		and ns.Moderation and ns.Moderation.Hides) then
		if frame then frame:Hide() end
		main.councilOverlay = nil
		return
	end
	local room = (main:GetLeft() or 0) - 54
	local side = not main.docked and room >= 250
	if not main.councilOverlay and (not side or ns.db.councilBulletinClosed) then
		if frame then frame:Hide() end
		return { text = ns.Views.Gold("> " .. L.COUNCIL_BULLETIN), onClick = function()
			ns.db.councilBulletinClosed = nil
			main.councilOverlay = true
			ns.UI.Refresh()
		end }
	end
	if not frame then frame = CreateBulletin(main); main.councilBulletin = frame end
	local studio = ns.LayoutStudio
	if not studio then return DrawBulletin(frame, main, room, side) end
	local rootId = BulletinId(main)
	studio.BeforeLayout(rootId)
	local ok, err = pcall(DrawBulletin, frame, main, room, side)
	studio.AfterLayout(rootId)
	if not ok then error(err, 0) end
end
