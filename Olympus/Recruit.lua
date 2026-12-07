local ADDON, ns = ...
local L = ns.L

-- "Join Olympus", for players who are NOT in an Olympus guild yet (the only thing the addon
-- does for them). It uses the game's own /who (Who.lua), which anyone can run: find Olympus
-- members online, group them by guild, and whisper one of them a ready-made request. No answer?
-- Try someone else. Rate limited so nobody gets spammed.
--
-- Routing (1.1, Fern's #20): recruits whispered whoever /who returned, so the guild the King
-- opened stayed empty while full ones got spammed. Now the Join screen asks one member's addon
-- (J1, an addon whisper, one per search) where recruits should go: that member's census answers
-- (J2) with the King's gates, the guilds with the most free slots and a couple of their Lords
-- and Captains online. The screen lists the gates' guild first, then the most room, and asks
-- those officers. A member may flag himself do-not-contact (/oly nocontact on): his addon says so
-- when asked (J2), and the screen never offers him. The request itself stays one whisper per
-- click, the player's own words (no dues line), and goes with a J3 to the same member, whose
-- addon shows it with Invite and Decline (an officer's yes or no, one click each) instead of a
-- raw whisper (1.5.9: at a member recruiting by whisper, as a JOIN is, OnJoinRequest). These three
-- are the only messages the addon exchanges outside an Olympus guild (Comm.WhisperOutside);
-- versions before 1.1 ignore all three.
--
-- Whom a recruit whispers stays the server's word, as before 1.1: a J2 only orders. A member's
-- census names a guild only when the census does not mark it (Data.Dispute: two senders or more
-- agree on it, or it is ours), and a Lord or Captain only when two senders name them
-- (Data.KnownRank). The screen asks an officer the answer names only once its own /who found him
-- in that guild, lists a guild only once /who found one of its members, and shows the gates only
-- when two members' answers agree on them. One forged report, or one modified member's J2,
-- names nobody to whisper.
--   J1~1                                  which guild should I ask?
--   J2~<y|n>~<gates guild>~<seconds>~<guild>=<free>=<name>/<name>;...   the answer (n: do not contact me)
--       (1.6.0: its list starts with *=<r|i|x>, the member's own word, Recruit.SelfWord)
--   J3~<guild asked>~<level>~<CLASS>      my request (sent with the player's whisper)
--
-- 1.6.0 (players' reports, 11-14 and 11-15: new characters asked a dozen members from this screen
-- and none invited; a PvP player "haven't seen anyone"): a member's answer also says what he can do
-- with a request ("r" it pops up for him now, "i" he can invite and it waits in his list, "x" he
-- can't: no invite right, or a full guild; clients before 1.6.0 read no guild in that entry) and
-- names his own guild's recruiters before its Lords and Captains. The screen asks, after the guild of
-- the King's gates (its own who recruit first: a member's word is his alone, the gates two answers
-- confirm), one who recruits, then the officers and recruiters the answers name, then anyone else;
-- passes over one who can't (a request open for him closes with the reason and the next member is
-- asked); waits for the asked member's answer before its own requests (JoinNext); ends a sent
-- request's wait when its member can't take it; says why when nobody is left; and asks a member
-- again REASK after the first time once a new search found nobody new.

local Recruit = {}
ns.Recruit = Recruit

local ASK_COOLDOWN = 20
local JOIN_WAIT, JOIN_REMINDER_DEFER = 45, 3
local join = {}

Recruit.ROUTE_GAP = 15      -- seconds between two J1 of the searches (an Ask click checks its own member)
Recruit.ROUTE_WAIT = 60     -- a J2 counts from a member asked this recently
Recruit.ROUTE_FRESH = 600   -- a route this recent: no new J1 at a search
Recruit.ROUTE_KEEP = 1800   -- a route is shown this long
Recruit.ROUTE_ASKS = 3      -- gates one answer named: more members asked, up to this many within ROUTE_FRESH
Recruit.ROUTE_GUILDS = 8    -- guilds in one answer, at most
Recruit.ROUTE_CONTACTS = 2  -- officers named per guild, at most
Recruit.ANSWER_EACH = 60    -- a member answers one asker at most this often...
Recruit.ANSWER_MAX = 10     -- ...and this many askers a minute in all (do not contact: a bare "no" past it)
Recruit.REQUEST_EACH = 600  -- a request from one player counts once this often
Recruit.REQUEST_TTL = 3600  -- a request is shown this long
Recruit.REQUESTS_MAX = 30   -- requests kept
Recruit.REQUESTS_SHOWN = 5  -- requests shown in the Census, the rest counted
Recruit.REQUEST_LINES = 6   -- chat lines about requests a minute, at most

Recruit.found = {}      -- list of { name, guild, level, class, zone }
Recruit.asked = {}      -- [name] = time we whispered them
Recruit.replied = {}    -- [name] = their answer
Recruit.lastAsk = 0

local routeAsked = {}   -- [Name-Realm] = when we sent them a J1
local routeGuild = {}   -- [Name-Realm] = the /who guild when asked (a later search may omit them)
local routeAnswered = {} -- [Name-Realm] = when their J2 came
local closedGuilds = {} -- [guild] = when a member of that guild reported no slots
local gatesSaid = {}    -- [Name-Realm] = { guild, at, t }: the gates their J2 named (guild nil: none)
local askedKey = {}     -- [Name-Realm] = when we whispered them (Recruit.asked by the whole name)
local dnc = {}          -- [Name-Realm] = true: their addon said do not contact
local selfSaid = {}     -- (1.6.0) [Name-Realm] = { word, t }: what their own answer said of them (Recruit.SelfWord)
local ownNamed = {}     -- (1.6.0) [guild] = { contacts, t }: whom a 1.6.0 member /who found in it named for it, recruiters first
local lastRoute = -math.huge
local JoinNext          -- (1.6.0) the Join screen's own next request (below)
local ScheduleJoinReminder -- the retry reminder when a request's wait ends (below)

Recruit.REASK = 600         -- (1.6.0) a member asked this long ago may be asked again once nobody new is left
Recruit.ROUTE_SETTLE = 3    -- (1.6.0) seconds the Join screen waits for a member's answer before his window opens
Recruit.PROBE_MAX = 4       -- (1.6.0) members the Join screen asks where to go for one click of the player's, together (ProbeAhead)

-- A name as the server stamps a sender: "Name-Realm".
local function Key(name) return name and ns.FullName(ns.Normal and ns.Normal(name) or name) or nil end
-- A value for the wire: none of the separators.
local function Field(s) return (tostring(s or ""):gsub("[~;=/|%c]", "")) end

-- Discovery and route answers outlive the local decisions that admitted a guild. Ask the
-- current, faction/realm-group scoped state again wherever a destination is used. A missing
-- approval (including pending/overdue verification) is not a revocation. J2 carries no proof
-- of one: only a verifier decision already retained by this client can exclude it here.
local function Destination(guild)
	if not ns.IsFederation(guild) then return false end
	if ns.Data and ns.Data.NetOff and ns.Data.NetOff(guild) then return false end
	local V = ns.Verify
	if V and not V.missing and type(V.Status) == "function" then
		local _, info = V.Status(guild)
		if info and info.revoked then return false end
	end
	return true
end
local function SourceAllowed(name)
	local key = Key(name)
	for _, p in ipairs(Recruit.found) do
		if Key(p.name) == key then return Destination(p.guild) end
	end
	local guild = routeGuild[key]
	return guild == nil or Destination(guild)
end

-- Must be called from a click (the game requires a hardware event for /who). Each click
-- searches further once the game's 50 per search are not enough (see Who.lua).
function Recruit.Search()
	return ns.Who.Search()
end

---------------------------------------------------------------------------
-- The Join screen's side (not in an Olympus guild)
---------------------------------------------------------------------------

-- The gates two members' answers agree on, while open, and the seconds left; nil while no two
-- agree (one member's word is no proof: a modified addon could name any guild).
local function ConfirmedGates(now)
	local count, left, best = {}, {}, nil
	for source, s in pairs(gatesSaid) do
		if s.guild and Destination(s.guild) and SourceAllowed(source) and s.at > now and now - s.t <= Recruit.ROUTE_KEEP then
			count[s.guild] = (count[s.guild] or 0) + 1
			left[s.guild] = math.max(left[s.guild] or 0, s.at - now)
		end
	end
	for guild, n in pairs(count) do
		if n >= 2 and (not best or n > count[best] or (n == count[best] and guild < best)) then best = guild end
	end
	if best then return best, math.floor(left[best]) end
	return nil, nil
end

-- A member named gates no other answer agrees on yet.
local function GatesUnconfirmed(now)
	if ConfirmedGates(now) then return false end
	for source, s in pairs(gatesSaid) do
		if s.guild and Destination(s.guild) and SourceAllowed(source) and s.at > now and now - s.t <= Recruit.ROUTE_KEEP then return true end
	end
	return false
end

local function FullDestination(guild)
	local closedAt = closedGuilds[guild]
	return closedAt ~= nil and ns.Now() - closedAt <= Recruit.ROUTE_KEEP
end

-- The route the members' census gave (J2), while it is recent: { gates, gatesLeft, list =
-- { { name, free, contacts } }, byName, from, t }, or nil. Its list is the last answer's, its
-- gates the ones two answers agree on.
function Recruit.Route()
	local r, now = Recruit.route, ns.Now()
	if not r or now - (r.t or 0) > Recruit.ROUTE_KEEP then return nil end
	if r.from and not SourceAllowed(r.from) then return nil end
	for i = #r.list, 1, -1 do
		local e = r.list[i]
		if not Destination(e.name) then
			r.byName[e.name] = nil
			table.remove(r.list, i)
		end
	end
	r.gates, r.gatesLeft = ConfirmedGates(now)
	local destination = r.gates and r.byName[r.gates]
	if not destination or destination.free <= 0 or FullDestination(r.gates) then
		r.gates, r.gatesLeft = nil, nil
	end
	return r
end
function Recruit.NoContact(name) return dnc[Key(name)] == true end

local function GuildFull()
	if type(GetNumGuildMembers) ~= "function" then return false end
	local ok, count = pcall(GetNumGuildMembers)
	return ok and not ns.IsSecret(count) and type(count) == "number" and count >= ns.Codec.GUILD_CAP
end

-- Automatic recruiting prompts wait until the player can review them without interrupting play.
-- (1.6.0) And while he paused recruiting (Recruit.Paused, below).
function Recruit.PopupsWait()
	return (InCombatLockdown and InCombatLockdown()) or (IsInInstance and IsInInstance())
		or ns.ChatLocked() or ns.QuietPresence() or ns.KeyboardFocus() ~= nil or GuildFull()
		or (Recruit.Paused ~= nil and Recruit.Paused())
end
-- (The review of 1.6.0) What holds those prompts longer than a recruit's Join screen waits for one
-- (JOIN_WAIT, 45 s): an instance, a chat lockdown, (1.6.0) a pause. A fight or typing passes within it.
local function AwayFromPopups()
	return (IsInInstance and IsInInstance()) or ns.ChatLocked() or (Recruit.Paused ~= nil and Recruit.Paused())
end

-- Members a J1 went to within ROUTE_FRESH.
local function AskedLately(now)
	local n = 0
	for _, t in pairs(routeAsked) do
		if now - t < Recruit.ROUTE_FRESH then n = n + 1 end
	end
	return n
end

-- Asks `name`'s addon where recruits should go (J1). A search asks one member at most every
-- ROUTE_GAP, and none twice within ROUTE_FRESH; `confirm`: a second member at once, for gates
-- only one answer named. An Ask click (`check`) asks the member it is about to whisper, and
-- again whenever he did not answer our last J1 (lost, or held back while his addon was busy),
-- so a do-not-contact flag closes the question before the player sends.
local function AskRoute(name, check, confirm)
	-- (1.2.5.1: in an Olympus guild, Olympus Accord accepted or not, nobody is asked where to go.)
	if ns.InOlympusGuild() or not name or not SourceAllowed(name) then return false end
	local key, now = Key(name), ns.Now()
	local asked = routeAsked[key]
	local answered = asked and (routeAnswered[key] or -math.huge) >= asked
	if asked and now - asked < Recruit.ROUTE_FRESH and (answered or not check) then return false end
	if not check and not confirm and now - lastRoute < Recruit.ROUTE_GAP then return false end
	if not ns.Comm.WhisperOutside(ns.TellName(name), "J1~1") then return false end
	routeAsked[key] = now
	for _, p in ipairs(Recruit.found) do
		if Key(p.name) == key then routeGuild[key] = p.guild; break end
	end
	if ns.GuildCharter then ns.GuildCharter.Ask(name) end
	if not check then lastRoute = now end
	return true
end

-- One member /who found and we never asked (nor told us do not contact), asked for a route.
local function AskAnother(confirm)
	for _, p in ipairs(Recruit.found) do
		local key = Key(p.name)
		if Destination(p.guild) and not routeAsked[key] and not dnc[key] then return AskRoute(p.name, false, confirm) end
	end
	return false
end

-- A round of /who answered (Who.lua): every Olympus member found. Without a fresh route, one of
-- them (never asked yet) is asked for one; so is one more while only one answer named the gates
-- (ROUTE_ASKS members within ROUTE_FRESH at most).
function Recruit.OnFound(list)
	Recruit.found = list
	ns.Log("recruit: /who lists %d Olympus members", #list)
	if not ns.InOlympusGuild() then
		local r, now = Recruit.Route(), ns.Now()
		if not r or now - (r.t or 0) > Recruit.ROUTE_FRESH or (GatesUnconfirmed(now) and AskedLately(now) < Recruit.ROUTE_ASKS) then
			AskAnother()
		end
	end
	Recruit.JoinFound()
	ns.Fire("RECRUIT_CHANGED")
end
ns.Who.Listen(function(list) Recruit.OnFound(list) end)

-- J2 read: nil when it is not one. Only Olympus guilds, sizes a guild can have, a few names.
function Recruit.ParseRoute(text)
	local flag, gates, secs, list = tostring(text):match("^J2~([yn])~([^~]*)~(%d*)~([^~]*)$")
	if not flag then return nil end
	local route = { dnc = flag == "n", list = {}, byName = {} }
	if gates ~= "" and Destination(gates) then
		route.gates, route.gatesLeft = gates, math.min(tonumber(secs) or 0, ns.Acts and ns.Acts.GATES_TIME or 7200)
	end
	for entry in list:gmatch("[^;]+") do
		local name, free, contacts = entry:match("^([^=]+)=(%d+)=?(.*)$")
		free = tonumber(free)
		-- (1.6.0) The member's own word (Recruit.SelfWord): "*=r", "*=i" or "*=x", the first one only.
		local word = not name and entry:match("^%*=([rix])$")
		if word then
			route.self = route.self or word
		elseif name and Destination(name) and free and free <= ns.Codec.GUILD_CAP and not route.byName[name] and #route.list < Recruit.ROUTE_GUILDS then
			local e = { name = name, free = free, contacts = {} }
			for c in contacts:gmatch("[^/]+") do
				if #e.contacts < Recruit.ROUTE_CONTACTS + 1 and #c <= 60 then e.contacts[#e.contacts + 1] = c end
			end
			route.list[#route.list + 1] = e
			route.byName[name] = e
		end
	end
	return route
end

-- A member's answer, heard outside an Olympus guild (Comm.HandleOutside): only from one we asked.
local function RemoveUnwitnessedClosedGuilds(route, sender)
	-- A full guild is only authoritative when the reply is from a member /who found there.
	-- An outside observer cannot use a zero-slot route to hide other guilds.
	local now, ownGuild = ns.Now(), nil
	for name, closedAt in pairs(closedGuilds) do
		if now - closedAt > Recruit.ROUTE_KEEP then closedGuilds[name] = nil end
	end
	for _, member in ipairs(Recruit.found) do
		if Key(member.name) == sender then ownGuild = member.guild; break end
	end
	for i = #route.list, 1, -1 do
		local entry = route.list[i]
		if entry.name == ownGuild then
			closedGuilds[entry.name] = entry.free == 0 and now or nil
		elseif entry.free == 0 then
			route.byName[entry.name] = nil
			table.remove(route.list, i)
		end
	end
end

-- (1.6.0) What a member's own answer said of him lately (Recruit.SelfWord: "r", "i" or "x"), nil
-- when he never said (a client before 1.6.0, no Olympus, or long ago).
local function SaidOf(key)
	local s = key and selfSaid[key]
	if s and ns.Now() - s.t <= Recruit.ROUTE_FRESH then return s.word end
	return nil
end
function Recruit.SaidOf(name) return SaidOf(Key(name)) end

-- (1.6.0) Why `contact` can't take a request now (his guild is full, or his own answer said he
-- can't invite), as the line the player reads; nil when nothing says so.
local function Unable(contact)
	if type(contact) ~= "table" or type(contact.name) ~= "string" then return nil end
	if not Destination(contact.guild) then return L.RECRUIT_NONE_FOUND end
	if FullDestination(contact.guild) then return L.RECRUIT_JOIN_FULL:format(contact.guild or "?") end
	local key = Key(contact.name)
	if SaidOf(key) == "x" then return L.RECRUIT_JOIN_CANT_INVITE:format(ns.DisplayName(key) or contact.name) end
	return nil
end

-- (1.6.0) The Join screen's line while the wait for a member who recruits runs: an invite should come.
-- (Review of this lane: it holds while the wait runs alone, JoinStatus.)
local function RecruitsLine(contact)
	return L.RECRUIT_JOIN_RECRUITS:format(ns.DisplayName(Key(contact.name)) or contact.name, contact.guild or "?")
end

-- (1.6.0, players' reports, 11-14 and 11-15: "I made an alt and have requested invites to a dozen people
-- and no one has responded") What the answers just said of the member about to be asked, and of the
-- one asked last. The request about to go to one who can't take it is closed before the player sends
-- it, with the reason (returned: the Join screen asks the next member itself). One already sent stops
-- its wait once the player may send again (ASK_COOLDOWN), the reason under it, so Request again asks
-- another member then instead of 45 seconds later; while the member asked recruits, the screen says so.
local function JoinRecheck()
	local closed
	local pending = Recruit.pending
	local open = pending and not ns.Dialog.missing and ns.Dialog.Find("OLYMPUS_RECRUIT", pending)
	local why = open and Unable(pending)
	if why then
		Recruit.pending, closed = nil, pending
		ns.HideDialog("OLYMPUS_RECRUIT", pending)
		ns.Print(why)
	end
	local request = join.request
	if request and request.untilAt > GetTime() then
		why = Unable(request.contact)
		if why then
			-- (Review of this lane) Its reminder with it: armed for the whole wait, it came 25 seconds after
			-- the page offered Request again. (The first one armed finds the request reminded.)
			local cut = math.min(request.untilAt, math.max(GetTime(), Recruit.lastAsk + ASK_COOLDOWN))
			if cut < request.untilAt then
				request.untilAt = cut
				if join.reminder then ScheduleJoinReminder(request, join.reminder) end
			end
			join.notice = why
		elseif SaidOf(Key(request.contact.name)) == "r" then
			join.notice = RecruitsLine(request.contact)
		end
	end
	return closed
end

function Recruit.OnRoute(sender, text)
	if not SourceAllowed(sender) then return false end
	if text:sub(1, 3) == "QD~" and ns.GuildCharter then return ns.GuildCharter.OnReported(sender, text) end
	local key, now = Key(sender), ns.Now()
	if not routeAsked[key] or now - routeAsked[key] > Recruit.ROUTE_WAIT then return false end
	local route = Recruit.ParseRoute(text)
	if not route then return false end
	RemoveUnwitnessedClosedGuilds(route, key)
	routeAnswered[key] = now
	-- (1.6.0) His own word; an answer without one (a client before 1.6.0) leaves him unknown. A 1.6.0
	-- member names his own guild's recruiters before its Lords and Captains (Contacts): kept for that
	-- guild, the one /who found him in, so a later answer from an older client (the route is the last
	-- answer's list) does not put its officers back in front of them.
	selfSaid[key] = route.self and { word = route.self, t = now } or nil
	if route.self then
		for _, p in ipairs(Recruit.found) do
			if Key(p.name) == key then
				local e = route.byName[p.guild]
				if e and #e.contacts > 0 then ownNamed[p.guild] = { contacts = e.contacts, t = now } end
				break
			end
		end
	end
	-- The gates as this member says them (none, too): shown once another answer agrees (Route).
	gatesSaid[key] = { guild = route.gates, at = now + (route.gatesLeft or 0), t = now }
	local claimed = route.gates
	route.gates, route.gatesLeft = nil, nil
	local closed
	if route.dnc then
		dnc[key] = true
		-- The request about to go to them: closed before the player sends it.
		local pending = Recruit.pending
		if pending and Key(pending.name) == key then
			-- (1.6.0: the next member is asked only for a window still open, not one the player closed.)
			if not ns.Dialog.missing and ns.Dialog.Find("OLYMPUS_RECRUIT", pending) then closed = pending end
			Recruit.pending = nil
			ns.HideDialog("OLYMPUS_RECRUIT", pending)
			ns.Print(L.RECRUIT_DNC:format(ns.DisplayName(key) or sender))
		end
	end
	-- An answer naming no guild (a do-not-contact member's bare "no") keeps what an earlier one
	-- said; its gates count all the same.
	if #route.list > 0 or not Recruit.Route() then
		route.from, route.t = key, now
		Recruit.route = route
	end
	-- Gates only one answer named: one more member asked at once, whose answer agrees or not.
	if GatesUnconfirmed(now) and AskedLately(now) < Recruit.ROUTE_ASKS then AskAnother(true) end
	ns.Log("recruit: route from %s (gates %s, %d guilds%s%s)", key, tostring(claimed), #route.list,
		route.dnc and ", do not contact" or "", route.self and (", " .. route.self) or "")
	closed = JoinRecheck() or closed
	-- (1.6.0) The Join screen's own request closed by this answer: the next member. An answer the screen
	-- waits for (JoinNext): its request opens once each such answer came, or at once when the member it
	-- would ask now recruits.
	local settle = join.settle
	if closed and join.auto == closed then
		join.auto = nil
		JoinNext()
	elseif settle and settle.wait[key] then
		settle.wait[key] = nil
		local top = next(settle.wait) and Recruit.NextContact()
		if not next(settle.wait) or (top and SaidOf(Key(top.name)) == "r") then JoinNext() end
	end
	ns.Fire("RECRUIT_CHANGED")
	return true
end
ns.Comm.HandleOutside(Recruit.OnRoute)

-- The first reported card needs an independent source. This is another bounded route ask,
-- not a chat whisper or a contact chosen by the card.
function Recruit.ConfirmCharters()
	if ns.InOlympusGuild() or AskedLately(ns.Now()) >= Recruit.ROUTE_ASKS then return false end
	return AskAnother(true)
end

-- Whom this round of /who found in `guild` by that name, or nil: the server's word that he is
-- there. A name without its realm (a member names those of his own realm so) matches by name.
local function FoundIn(name, guild)
	if type(name) ~= "string" or name == "" then return nil end
	local key, bare = Key(name), not ns.RealmOf(name)
	local short = ns.ShortName(key)
	for _, p in ipairs(Recruit.found) do
		local pk = Key(p.name)
		if p.guild == guild and (pk == key or (bare and ns.ShortName(pk) == short)) then return p end
	end
	return nil
end
local function Found(guild)
	for _, p in ipairs(Recruit.found) do
		if p.guild == guild then return true end
	end
	return false
end

-- Confirmed gates first, then corroborated charter affinity, room and /who presence.
-- A public card never supplies a new contact or invitation authority.
local function GuildLess(a, b)
	if a.gates ~= b.gates then return a.gates end
	local aa, ba = a.affinity or {}, b.affinity or {}
	for i = 1, 3 do if (aa[i] or 0) ~= (ba[i] or 0) then return (aa[i] or 0) > (ba[i] or 0) end end
	local fa, fb = a.free or -1, b.free or -1
	if fa ~= fb then return fa > fb end
	if #(a.members or {}) ~= #(b.members or {}) then return #(a.members or {}) > #(b.members or {}) end
	return a.name < b.name
end
local function RouteOrder(route)
	if route.from and not SourceAllowed(route.from) then return {} end
	local out, rows, by = {}, {}, {}
	for _, g in ipairs(Recruit.Guilds()) do by[g.name] = g end
	if route.gates and by[route.gates] then
		rows[#rows + 1] = by[route.gates]
	end
	for _, e in ipairs(route.list) do
		if e.name ~= route.gates and e.free > 0 and not FullDestination(e.name) and by[e.name] and Found(e.name) then
			rows[#rows + 1] = by[e.name]
		end
	end
	table.sort(rows, GuildLess)
	for _, g in ipairs(rows) do out[#out + 1] = g.name end
	return out
end
Recruit.RouteOrder = RouteOrder

-- Guilds seen online in the same order as the clickable route, with optional local affinity.
function Recruit.Guilds()
	local by, out = {}, {}
	for _, p in ipairs(Recruit.found) do
		if Destination(p.guild) then
			local g = by[p.guild]
			if not g then
				g = { name = p.guild, members = {} }
				by[p.guild] = g
				out[#out + 1] = g
			end
			g.members[#g.members + 1] = p
		end
	end
	local route = Recruit.Route()
	for _, g in ipairs(out) do
		local e = route and route.byName[g.name]
		g.free = FullDestination(g.name) and 0 or (e and e.free or nil)
		g.gates = route and route.gates == g.name or false
		if ns.GuildCharter then g.affinity, g.charter = ns.GuildCharter.Affinity(g.name, Recruit.found) end
	end
	table.sort(out, GuildLess)
	return out
end

local function Asked(name) return Recruit.asked[name] or askedKey[Key(name)] end

-- (1.6.0) Whom the Join screen may ask: never one who asked not to be contacted, nor one whose own
-- answer said he can't take a request; one we whispered only once REASK has passed (`again`: no one
-- new is left), so a realm with few members online is no dead end after everyone was asked once.
local skipping -- (1.6.0) [Name-Realm] = true: members ProbeAhead already looked at, while it ranks the next
local function Askable(name, again)
	local key = Key(name)
	if dnc[key] or SaidOf(key) == "x" or (skipping and skipping[key]) then return false end
	local t = Asked(name)
	return not t or (again == true and ns.Now() - t >= Recruit.REASK)
end
local function HasRoom(guild, route)
	local e = route and route.byName[guild]
	return Destination(guild) and not FullDestination(guild) and not (e and e.free == 0)
end

-- The officers (1.6.0: and recruiters) the route names for `guild`, once /who found them in it.
-- (1.6.0) Whom a 1.6.0 member of that guild named for it first (its recruiters before its officers).
local function NamedIn(guild, route, again)
	local e = route and route.byName[guild]
	if not HasRoom(guild, route) then return nil end
	local own = ownNamed[guild]
	local lists = { own and ns.Now() - own.t <= Recruit.ROUTE_FRESH and own.contacts or nil, e and e.contacts or nil }
	for i = 1, 2 do
		for _, c in ipairs(lists[i] or {}) do
			local p = FoundIn(c, guild)
			if p and Askable(c, again) and Askable(p.name, again) then
				return { name = p.name, guild = guild, officer = true }
			end
		end
	end
	return nil
end

-- (1.6.0) A member /who found whose own answer said he recruits, in a guild with room (in `guild` alone
-- when one is given): the request pops up for him as a JOIN does.
local function Recruiter(guild, route, again)
	for _, p in ipairs(Recruit.found) do
		if (not guild or p.guild == guild) and SaidOf(Key(p.name)) == "r" and HasRoom(p.guild, route)
			and Askable(p.name, again) then return p end
	end
	return nil
end

local function Next(guild, route, again)
	if guild then
		if not HasRoom(guild, route) then return nil end
		-- (1.6.0) One of its own who said he recruits, then the officers and recruiters the answers name.
		local c = Recruiter(guild, route, again) or NamedIn(guild, route, again)
		if c then return c end
	else
		local order = route and RouteOrder(route) or {}
		-- The King's gates first, whole, as before. (1.6.0, review of this lane: a member's own word is his
		-- alone and nothing confirms it, while the gates count once two answers agree, so a member who says
		-- he recruits elsewhere never comes before them; a decision left to the author.)
		if route and route.gates and order[1] == route.gates then
			local c = Next(route.gates, route, again)
			if c then return c end
		end
		-- (1.6.0) Then a member whose own answer said he recruits, in a guild with room; then the officers
		-- and recruiters the answers name in each guild, in the route's order, before anyone else /who found
		-- there: most members can't invite, and the roomiest guild's members came before another guild's
		-- officers.
		local c = Recruiter(nil, route, again)
		if c then return c end
		for _, name in ipairs(order) do
			c = NamedIn(name, route, again)
			if c then return c end
		end
		for _, name in ipairs(order) do
			c = Next(name, route, again)
			if c then return c end
		end
	end
	for _, p in ipairs(Recruit.found) do
		if HasRoom(p.guild, route) and (not guild or p.guild == guild) and Askable(p.name, again) then return p end
	end
	return nil
end

-- The next member of that guild we have not asked yet (any guild if nil): its officers the
-- route named first, once /who found them in it (whispered by the server's name), then anyone
-- /who found; never one who asked not to be contacted. No guild: the visible route's order,
-- then anyone found. (1.6.0) No guild: a member who said he recruits first; past the gates, every
-- guild's named officers and recruiters before its other members; never one who said he can't take
-- a request; and with nobody new left, one asked more than REASK ago (the Join button searches first,
-- RequestJoin).
function Recruit.NextContact(guild)
	local route = Recruit.Route()
	return Next(guild, route, false) or Next(guild, route, true)
end

-- (1.6.0) Why the Join screen found nobody to ask (NextContact gave none), as its line: every guild
-- /who found is full, or everyone it found was asked lately or can't take a request. nil while /who
-- found nobody (the screen says that already).
local function NobodyText()
	if #Recruit.found == 0 then return nil end
	local route = Recruit.Route()
	local eligible
	for _, p in ipairs(Recruit.found) do
		if Destination(p.guild) then eligible = true end
		if HasRoom(p.guild, route) then return L.RECRUIT_JOIN_NOBODY end
	end
	return eligible and L.RECRUIT_JOIN_ALL_FULL or L.RECRUIT_NONE_FOUND
end

-- The short Join flow uses the same discovered contacts and the same editable request as the guild list.
function Recruit.SimpleJoin()
	local guild = GetGuildInfo("player")
	return not ns.IsSecret(guild) and not ns.InOlympusGuild() and (guild == nil or guild == "")
end

local function JoinVisible()
	local U = ns.UI
	return U and U.IsShown and U.IsShown() and U.PageId and U.PageId() == "join"
end

-- The retry reminder is on unless the player turned it off; that choice is saved, so a
-- /reload or a new login keeps it.
local function JoinReminderOn()
	return not (type(ns.db) == "table" and ns.db.joinReminderOff == true)
end

-- (1.6.0) The sixth value: the screen's line about the last request (the member recruits, he can't
-- invite, the guild is full, nobody is left to ask), nil when there is none. A wait for a member's
-- answer before his window opens (JoinNext) counts as the search.
function Recruit.JoinStatus()
	local left = join.request and math.max(0, math.ceil(join.request.untilAt - GetTime())) or 0
	-- (Review of this lane) That the member asked recruits holds while his wait runs; once it is over with
	-- no invite, the screen says so (Views.JoinLines), as before 1.6.0.
	local notice = join.notice
	if notice and left == 0 and join.request and notice == RecruitsLine(join.request.contact) then notice = nil end
	return join.search ~= nil or join.settle ~= nil, left, join.request and join.request.contact, JoinReminderOn(),
		join.guilds == true, notice
end

function Recruit.ToggleJoinGuilds()
	if not Recruit.SimpleJoin() then return end
	join.guilds = not join.guilds
	ns.Fire("RECRUIT_CHANGED")
end

local function JoinBusy()
	return ns.ChatLocked() or ns.QuietPresence() or ns.Quiet() or (InCombatLockdown and InCombatLockdown())
end

ScheduleJoinReminder = function(request, reminder)
	local function Remind()
		if join.reminder ~= reminder or join.request ~= request or request.reminded
			or not Recruit.SimpleJoin() or ns.Dialog.missing then return end
		if JoinBusy() or join.search or ns.Dialog.Find("OLYMPUS_RECRUIT") then
			ns.After(JOIN_REMINDER_DEFER, "join reminder", Remind)
			return
		end
		local popup = ns.Dialog.Show("OLYMPUS_RECRUIT_RETRY", nil, nil, request)
		if popup then
			request.reminded = true
			ns.Dialog.CloseOnEscape(popup)
		end
	end
	ns.After(math.max(0, request.untilAt - GetTime()), "join reminder", Remind)
end

local function JoinWait(contact)
	if not Recruit.SimpleJoin() then return end
	if not ns.Dialog.missing then ns.Dialog.Hide("OLYMPUS_RECRUIT_RETRY") end
	local request = { contact = contact, untilAt = GetTime() + JOIN_WAIT }
	join.request, join.auto, join.notice = request, nil, nil
	-- (1.6.0) A member who said he recruits: the screen says an invite should come.
	if SaidOf(Key(contact.name)) == "r" then join.notice = RecruitsLine(contact) end
	if JoinReminderOn() then
		join.reminder = join.reminder or {}
		ScheduleJoinReminder(request, join.reminder)
	end
	local function Tick()
		if join.request ~= request or not Recruit.SimpleJoin() then return end
		if JoinVisible() then ns.Fire("RECRUIT_CHANGED") end
		if request.untilAt > GetTime() then ns.After(1, "join countdown", Tick) end
	end
	ns.After(1, "join countdown", Tick)
end

-- (1.6.0) Whether `key`'s answer came within ROUTE_FRESH: what it said of him still holds.
local function AnsweredLately(key)
	local at = routeAnswered[key]
	return at ~= nil and ns.Now() - at <= Recruit.ROUTE_FRESH
end

-- (1.6.0) Members just asked where to go (by the search, or by the screen), whose answer may still come:
-- put in `wait`, each once a click (join.waited).
local function Coming(wait)
	for _, p in ipairs(Recruit.found) do
		local key = Key(p.name)
		local asked = key and routeAsked[key]
		if asked and ns.Now() - asked < Recruit.ROUTE_SETTLE and (routeAnswered[key] or -math.huge) < asked
			and not join.waited[key] then
			join.waited[key], wait[key] = true, true
		end
	end
end

-- (1.6.0, review of this lane: the screen learned who recruits only from the one member it asked at a
-- time, so a recruiter of ordinary rank whom nobody names was reached no sooner than before.) The members
-- the screen would ask next (NextContact's order) and never asked where to go, asked together: PROBE_MAX
-- a click at most (join.probes), each put in `wait` when there is one. (Review of this lane: a member's
-- word lasts ROUTE_FRESH, so one asked longer ago than that is asked again, as one never asked: his "x"
-- no longer counted and his window opened again, for his fresh "x" to close it.)
local function ProbeAhead(wait)
	local route, seen, looked = Recruit.Route(), {}, 0
	skipping = seen
	while (join.probes or 0) < Recruit.PROBE_MAX and looked < 4 * Recruit.PROBE_MAX do
		local c = Next(nil, route, false) or Next(nil, route, true)
		if not c then break end
		local key = Key(c.name)
		seen[key], looked = true, looked + 1
		local asked = routeAsked[key]
		if (not asked or (ns.Now() - asked >= Recruit.ROUTE_FRESH and not AnsweredLately(key))) and AskRoute(c.name, true) then
			join.probes = (join.probes or 0) + 1
			if wait then join.waited[key], wait[key] = true, true end
		end
	end
	skipping = nil
end

-- (1.6.0) The Join screen's own next request, after a search or when the member it chose can't take
-- it (JoinRecheck, a do-not-contact answer): the best member left (NextContact). Until 1.6.0 the
-- search's window opened at once on the first member /who listed, before the answer of the member
-- it asked where to go (the route, who recruits, which guild is full) came a second later. Now it
-- waits for the answers of the members just asked (Coming), then asks together the members it would ask
-- next and never asked (ProbeAhead, PROBE_MAX a click at most) unless the one it chose recruits, and the
-- window opens once each answered, once the member it would ask says he recruits (OnRoute), or once
-- ROUTE_SETTLE passed since it began waiting: one whose answer says he can't invite is passed over before
-- the player writes to him, and one who recruits among them is asked first. Nobody left: the screen says
-- why.
JoinNext = function()
	join.settle = nil
	if not Recruit.SimpleJoin() or not JoinVisible() or ns.ChatLocked() or ns.Dialog.missing
		or ns.Dialog.Find("OLYMPUS_RECRUIT") then return false end
	local contact = Recruit.NextContact()
	if not contact then
		join.notice, join.waitUntil = NobodyText(), nil
		ns.Fire("RECRUIT_CHANGED")
		return false
	end
	-- (Each member waited for once a click, by the timer alone.) Answers still coming from members just
	-- asked first: what they say (the route, whom they name, who recruits, which guild is full) chooses
	-- whom to ask next. Then, unless the one it chose recruits, the members it would ask next, together.
	-- ROUTE_SETTLE in all before a window opens, however many waits that takes (join.waitUntil).
	local wait = {}
	join.waited = join.waited or {}
	Coming(wait)
	if not next(wait) and SaidOf(Key(contact.name)) ~= "r" then ProbeAhead(wait) end
	local now = GetTime()
	join.waitUntil = join.waitUntil or now + Recruit.ROUTE_SETTLE
	if next(wait) and join.waitUntil > now then
		local settle = { wait = wait }
		join.settle = settle
		ns.After(join.waitUntil - now, "join settle", function()
			if join.settle == settle then JoinNext() end
		end)
		ns.Fire("RECRUIT_CHANGED")
		return true
	end
	join.waitUntil = nil
	-- (Review of this lane) Opened on its own, from a timer or an answer, the window keeps the keyboard
	-- where it is (OLYMPUS_RECRUIT's OnShow): a player typing in chat meanwhile goes on typing there.
	join.preserve = true
	local f = Recruit.Prompt(contact)
	join.preserve = nil
	if f then join.auto, join.notice = contact, nil end
	ns.Fire("RECRUIT_CHANGED")
	return f ~= nil
end

function Recruit.JoinFound()
	if not join.search then return end
	join.search = nil
	if Recruit.SimpleJoin() and JoinVisible() and not ns.ChatLocked() then JoinNext() end
end

function Recruit.RequestJoin()
	if not Recruit.SimpleJoin() or join.search or join.settle or ns.ChatLocked() then return false end
	if join.request and join.request.untilAt > GetTime() then return false end
	join.probes, join.waited, join.notice, join.waitUntil = 0, {}, nil, nil
	-- (1.6.0) A member never asked yet; with none, a new search. One asked REASK ago is asked again only
	-- once that search found nobody new (JoinFound, JoinNext), so a member who logged in since comes first.
	local contact = Next(nil, Recruit.Route(), false)
	if contact then
		-- (1.6.0, review of this lane) One whose answer is older than ROUTE_FRESH is asked again, and his
		-- window opens once his answer came (JoinNext): an "x" of his no longer counted, and his window
		-- opened again only for his fresh "x" to close it.
		local key = Key(contact.name)
		if routeAnswered[key] and not AnsweredLately(key) and JoinVisible() and not ns.Dialog.missing
			and not ns.Dialog.Find("OLYMPUS_RECRUIT") then
			return JoinNext()
		end
		local f = Recruit.Prompt(contact)
		-- (1.6.0) The screen's own choice: an answer saying he can't take it asks the next member. The
		-- window opens at once, as a click's always did; meanwhile the others the screen never asked are
		-- asked (the window's own ask counted, PROBE_MAX a click), so its next choice, when this member
		-- can't take it or at the next click, knows who recruits.
		if f then
			join.auto, join.probes = contact, 1
			ProbeAhead(nil)
		end
		return f ~= nil
	end
	local search = {}
	join.search = search
	if not Recruit.Search() then join.search = nil; return false end
	ns.After(ns.Who.TIMEOUT + 0.25, "join search", function()
		if join.search ~= search then return end
		join.search = nil
		ns.Fire("RECRUIT_CHANGED")
	end)
	ns.Fire("RECRUIT_CHANGED")
	return true
end

function Recruit.ToggleJoinReminder()
	if not Recruit.SimpleJoin() then return end
	if JoinReminderOn() then
		if type(ns.db) == "table" then ns.db.joinReminderOff = true end
		join.reminder = nil
		if not ns.Dialog.missing then ns.Dialog.Hide("OLYMPUS_RECRUIT_RETRY") end
	else
		if type(ns.db) == "table" then ns.db.joinReminderOff = nil end
		join.reminder = {}
		if join.request then ScheduleJoinReminder(join.request, join.reminder) end
	end
	ns.Fire("RECRUIT_CHANGED")
end

function Recruit.Message(contact)
	local level = UnitLevel("player")
	local className = UnitClass("player") or ""
	return L.RECRUIT_MESSAGE:format(contact.guild, level, className)
end

-- Sends the (edited) request: one whisper, from the popup's Send button, i.e. by the player; its
-- J3 goes with it to the same member, so an officer's addon shows it with Invite and Decline.
function Recruit.Ask(contact, message)
	local now = GetTime()
	if now - Recruit.lastAsk < ASK_COOLDOWN then
		ns.Print(L.RECRUIT_WAIT:format(math.ceil(ASK_COOLDOWN - (now - Recruit.lastAsk))))
		return false
	end
	if not contact or not message or message == "" then return false end
	local route = Recruit.Route()
	local destination = route and route.byName[contact.guild]
	-- (1.6.0) Refused with its reason: until 1.6.0 a guild that filled up while its window was open
	-- swallowed the Send without a word. The screen's own choice asks the next member (after this
	-- click: its window closes when Send returns).
	local why = Unable(contact) or (destination and destination.free == 0 and L.RECRUIT_JOIN_FULL:format(contact.guild or "?"))
	if why then
		ns.Print(why)
		if Recruit.pending == contact then Recruit.pending = nil end
		if join.auto == contact then
			join.auto = nil
			ns.After(0, "join next", function() JoinNext() end)
		end
		return false
	end
	if dnc[Key(contact.name)] then
		ns.Print(L.RECRUIT_DNC:format(ns.DisplayName(Key(contact.name)) or contact.name))
		return false
	end
	Recruit.lastAsk = now
	Recruit.asked[contact.name] = ns.Now()
	askedKey[Key(contact.name)] = ns.Now()
	Recruit.lastContact = contact
	Recruit.pending = nil
	local to = ns.TellName(contact.name)
	SendChatMessage(message:sub(1, 250), "WHISPER", nil, to) -- gp:roster-actions
	local _, classFile = UnitClass("player")
	ns.Comm.WhisperOutside(to, ("J3~%s~%d~%s"):format(Field(contact.guild), tonumber(UnitLevel("player")) or 0, Field(classFile)))
	ns.Log("recruit: asked %s <%s>", contact.name, contact.guild)
	JoinWait(contact)
	ns.Fire("RECRUIT_CHANGED")
	return true
end

-- The request to `contact`, written in a box the player can edit (Send is the click), and that
-- member's addon asked first whether they take recruit whispers.
function Recruit.Prompt(contact)
	if not contact then return nil end
	local route = Recruit.Route()
	local destination = route and route.byName[contact.guild]
	-- (1.6.0) A member of the guild list who can't take it (his guild is full, or he said he can't
	-- invite): the reason, and no window. The screen's own choices never name one (NextContact).
	local why = Unable(contact)
	if why then ns.Print(why) return nil end
	if destination and destination.free == 0 then return nil end
	if ns.Dialog.missing then ns.Print(L.RESTART_NEEDED) return nil end
	Recruit.pending = contact
	AskRoute(contact.name, true)
	-- Forever's guild-rank update walks StaticPopup_Hide even with its guild window
	-- closed, then calls Blizzard-only Discord functions. A native recruit popup
	-- taints that shared state before the player's invitation arrives (70790).
	-- Keep the editable request in our own window in both input modes.
	local f = ns.Dialog.Show("OLYMPUS_RECRUIT", contact.name, contact.guild, contact)
	ns.Dialog.CloseOnEscape(f)
	return f
end

function Recruit.PromptNext(guild)
	local contact = Recruit.NextContact(guild)
	if not contact then
		ns.Print(#Recruit.found == 0 and L.RECRUIT_SEARCH_FIRST or L.RECRUIT_NOBODY_LEFT)
		return
	end
	return Recruit.Prompt(contact)
end

-- The tone of the Join screen, in the spirit of Olympus: other guilds should not exist.
function Recruit.Roast()
	local guild = GetGuildInfo("player")
	if guild and guild ~= "" then
		return L.ROAST_GUILD:format(guild), L.ROAST_GUILD_SUB
	end
	return L.ROAST_NOGUILD, L.ROAST_NOGUILD_SUB
end

-- Once a day, a reminder in chat for players outside Olympus (1.2.5.1: never for a member of an
-- Olympus guild who has not accepted the Olympus Accord yet: the Accord asks him, Accord.lua).
local function DailyNag()
	if ns.InOlympusGuild() then return end
	local today = date("%Y-%m-%d")
	if ns.db.lastNag == today then return end
	ns.db.lastNag = today
	local header, sub = Recruit.Roast()
	ns.Print("|cffff4040" .. header .. "|r " .. sub .. " |cffffd200/oly|r")
end

---------------------------------------------------------------------------
-- The members' side (in an Olympus guild)
---------------------------------------------------------------------------

-- Do not contact (Fern's #20): recruits' addons are told, and never offer us.
function Recruit.NoContactMe() return ns.db and ns.db.recruitsOff == true end
function Recruit.SetNoContact(on)
	ns.db.recruitsOff = on and true or nil
	ns.Print(on and L.NOCONTACT_ON or L.NOCONTACT_OFF)
	ns.Fire("DATA_CHANGED")
end

-- The guilds with room we name to recruits, the most free slots first: those the census does
-- not mark (Data.Dispute: two senders or more agree on them; ours, our roster, never is). A
-- guild one sender alone stands behind, or whose senders disagree, is nobody's advice.
function Recruit.OpenGuilds()
	local out = {}
	for _, o in ipairs(ns.Views.OpenGuilds(ns.Data.Summary())) do
		local total = o.e.g.total
		if Destination(o.name) and type(total) == "number" and total > 0 and ns.Data.Dispute(o.e.g) == nil then
			out[#out + 1] = o
		end
	end
	return out
end

-- (1.6.0) A guildmate whose hello says he takes recruitment handoffs (Comm.HandoffPeers, "J"): his
-- client confirmed his invite right and his recruiting is on (turning recruiting off turns handoffs off).
local function TakesRequests(peers, name)
	if type(peers) ~= "table" or type(name) ~= "string" or name == "" then return false end
	local full = ns.FullName(ns.Normal and ns.Normal(name) or name)
	local e = (peers.full or {})[full] or (peers.short or {})[ns.Fold(ns.ShortName(full))]
	return type(e) == "table" and e.takes == true
end

-- Up to ROUTE_CONTACTS Lords and Captains online of a guild with room, to name to a recruit:
-- our own guild's from our roster. Another keeps the old two-report census rule until signed
-- enforcement is explicitly activated, then comes only from that manifest. Never the King
-- (the most asked of all), and never ourselves while
-- we ask not to be contacted.
-- (1.6.0, players' reports, 11-14 and 11-15: new characters asked a dozen members from the Join screen
-- and none invited) Our own guild's members who recruit come first: ourselves while our recruiting is
-- on, then the guildmates online whose hello says they take handoffs, then its Lords and Captains as
-- before. A recruit's screen asks them only once its own /who found them in this guild.
local function Contacts(o, own)
	local g, out, seen = o.e.g, {}, {}
	local function Add(name, realm)
		if #out >= Recruit.ROUTE_CONTACTS or type(name) ~= "string" or name == "" then return end
		local full = ns.FullName(name, realm)
		if seen[full] then return end
		if ns.IsKingCharacter and ns.IsKingCharacter(name) then return end
		if full == ns.me and Recruit.NoContactMe() then return end
		seen[full] = true
		out[#out + 1] = Field(ns.DisplayName(full))
	end
	if own and o.name == own then
		-- (The review of 1.6.0) Not ourselves first while our popups wait for an instance's end.
		if Recruit.IsWhisperRecruiting and Recruit.IsWhisperRecruiting() and not AwayFromPopups() then Add(ns.me) end
		local peers = ns.Comm.HandoffPeers and ns.Comm.HandoffPeers()
		for _, m in ipairs(ns.Roster.online or {}) do
			if TakesRequests(peers, m.name) then Add(m.name) end
		end
		for _, m in ipairs(ns.Roster.online or {}) do
			if (m.rankIndex or 9) <= ns.CAPTAIN_RANK then Add(m.name) end
		end
	else
		local function Named(name, rank)
			if type(name) ~= "string" or name == "" then return false end
			local k, source, senders = ns.Data.AuthorizedRank(ns.FullName(name, g.realm), o.name)
			return k == rank and (source ~= "census" or (senders or 0) >= 2)
		end
		if g.leaderOnline and Named(g.leader, 0) then Add(g.leader, g.realm) end
		for _, of in ipairs(g.officers or {}) do
			if of.online and Named(of.name, 1) then Add(of.name, g.realm) end
		end
	end
	return out
end

-- Our answer to a J1: our flag, the gates, and the guilds with the most room (the gates' first),
-- as many as fit one addon message.
function Recruit.RouteAnswer()
	local gates = ns.Acts and ns.Acts.Gates and ns.Acts.Gates()
	local open, eligibleGates = Recruit.OpenGuilds(), nil
	local own, full = GetGuildInfo("player"), GuildFull()
	for i, o in ipairs(open) do
		if gates and o.name == gates.guild and not (o.name == own and full) then
			eligibleGates = gates
			table.insert(open, 1, table.remove(open, i))
			break
		end
	end
	local msg = ("J2~%s~%s~%d~"):format(Recruit.NoContactMe() and "n" or "y", eligibleGates and Field(eligibleGates.guild) or "",
		eligibleGates and math.max(0, math.floor(eligibleGates.at - ns.Now())) or 0)
	msg = msg .. "*=" .. Recruit.SelfWord()
	local n = 0
	if own and not ns.IsSecret(own) and Destination(own) and full then
		msg, n = msg .. ";" .. Field(own) .. "=0=", 1
	end
	for _, o in ipairs(open) do
		if not (o.name == own and full) then
			local entry = Field(o.name) .. "=" .. o.free .. "=" .. table.concat(Contacts(o, own), "/")
			local add = ";" .. entry
			if #msg + #add <= 250 then
				msg, n = msg .. add, n + 1
				if n >= Recruit.ROUTE_GUILDS then break end
			end
		end
	end
	return msg
end

-- Our answer to a J1, ANSWER_MAX a minute in all. Do not contact holds whatever the load: past
-- ANSWER_MAX we still answer each asker once a minute, a bare "no" (outside the count), or the
-- recruit's screen, left without an answer, would offer us.
Recruit.DNC_ANSWER = "J2~n~~0~"
local answeredAt, answers = {}, {} -- [asker] = when; times of our answers this last minute
function Recruit.OnRouteAsk(dist, sender, text)
	if dist ~= "WHISPER" or not ns.IsMember() then return false end
	local now = ns.Now()
	if answeredAt[sender] and now - answeredAt[sender] < Recruit.ANSWER_EACH then return false end
	for i = #answers, 1, -1 do
		if now - answers[i] >= 60 then table.remove(answers, i) end
	end
	local room = #answers < Recruit.ANSWER_MAX
	if not room and not Recruit.NoContactMe() then return false end
	for name, t in pairs(answeredAt) do
		if now - t >= Recruit.ANSWER_EACH then answeredAt[name] = nil end
	end
	answeredAt[sender] = now
	if room then answers[#answers + 1] = now end
	ns.Comm.Whisper(sender, room and Recruit.RouteAnswer() or Recruit.DNC_ANSWER, nil, true)
	ns.Log("recruit: told %s %s", sender, room and "where to go" or "do not contact")
	return true
end
ns.Comm.Handle("J1", Recruit.OnRouteAsk)

-- Join requests (J3) to us: newest last. { name, guild, level, class, t, text }
Recruit.requests = {}
local requestAt, lineTimes, whispers = {}, {}, {}
local recruitingGuild, lastOutreach, lastReplyPrompt
local PromptReply, replyTimer
local contacted = {}
-- (1.6.0) The pause's timer, and its scheduling (below ChurchSwitch).
local pauseTimer, SchedulePauseEnd

local function WhisperGuild()
	if ns.IsMember() then return GetGuildInfo("player") end
end

function Recruit.WhisperAvailable()
	return WhisperGuild() ~= nil
end

local function EligibleRecruitingGuild()
	local guild = WhisperGuild()
	if type(guild) == "string" and not ns.IsSecret(guild) and guild ~= ""
		and Recruit.CanInvite and Recruit.CanInvite() then return guild end
end

local function Recruiting()
	return recruitingGuild ~= nil and recruitingGuild == EligibleRecruitingGuild()
end

Recruit.IsWhisperRecruiting = Recruiting

-- Realm-group and faction storage already comes from rdb. Within it, retain one
-- exact guild choice for this character. Requests, drafts and handoffs stay in memory.
-- (1.5.9, the author's report, 11-12: "As configurações não devem mudar entre login") The character's
-- key: where names split (WoW: Forever) his name alone, as it stays his on whichever sub-realm of his
-- family he logs in (ns.me carries that sub-realm: a login on another one found no choice, or an older
-- one, so recruiting came back on or off on its own); elsewhere "Name-Realm", as before.
local function ChoiceKey()
	local me = ns.me
	if type(me) ~= "string" or me == "" or me == "?" then return nil end
	return ns.splitNames and ns.ShortName(me) or me
end

-- (1.5.9) A choice 1.5.8 kept under "Name-<sub-realm>": moved under the name alone, the one of the
-- sub-realm he is on first (what 1.5.8 read at this login), else the first by name; the others go.
local function MoveOldChoice(choices, key)
	local old = {}
	for name, value in pairs(choices) do
		if type(name) == "string" and name ~= key and type(value) == "table" and ns.ShortName(name) == key then
			old[#old + 1] = name
		end
	end
	if #old == 0 then return nil end
	table.sort(old)
	local saved = choices[ns.me]
	if type(saved) ~= "table" then saved = choices[old[1]] end
	for _, name in ipairs(old) do choices[name] = nil end
	choices[key] = saved
	return saved
end

local function RecruitmentPreference(guild, create)
	local key = type(ns.rdb) == "table" and ChoiceKey() or nil
	if not key then return end
	local choices = ns.rdb.recruitmentPreference
	if type(choices) ~= "table" then
		if not create then return end
		choices = {}
		ns.rdb.recruitmentPreference = choices
	end
	local saved = choices[key]
	if saved == nil and key ~= ns.me then saved = MoveOldChoice(choices, key) end
	if type(saved) == "table" and (not guild or saved.guild == guild) then return saved end
	if not create then return end
	saved = { guild = guild }
	choices[key] = saved
	return saved
end

-- A remembered opt-in can be suspended by the native invite right. It must still have an
-- off action: losing that right is not permission to ignore the player's saved opt-out.
local function SavedRecruitingChoice()
	local guild = WhisperGuild()
	if type(guild) ~= "string" or ns.IsSecret(guild) or guild == "" then return nil end
	return RecruitmentPreference(guild), guild
end

-- This character's saved choices for the guild it recruits for now (the scan and handoff
-- switches keep theirs here too), or nil while it does not recruit.
function Recruit.Preference(create)
	if not recruitingGuild then return nil end
	return RecruitmentPreference(recruitingGuild, create)
end

-- (1.5.9) The ads reminder's interval and channels, which Church > Invites shows and sets recruiting
-- on or off (they run only while it is on). (Review of 1.5.9) Kept in a record of their own, for
-- this character (ChoiceKey) and his guild, so a choice made before recruiting was ever on is kept
-- too, and setting them alone does not answer the Census offer (RecruitmentPreference).
local function AdChoices(create)
	local key = type(ns.rdb) == "table" and ChoiceKey() or nil
	local guild = WhisperGuild()
	if not key or type(guild) ~= "string" or guild == "" or ns.IsSecret(guild) then return nil end
	local all = ns.rdb.recruitAds
	if type(all) ~= "table" then
		if not create then return nil end
		all = {}
		ns.rdb.recruitAds = all
	end
	local saved = all[key]
	if type(saved) == "table" and saved.guild == guild then return saved end
	if not create then return nil end
	saved = { guild = guild }
	all[key] = saved
	return saved
end

-- One optional interval for automatic recruitment prompts. Manual actions keep their own rules.
local POPUP_GAPS = { 0, 60, 300, 900, 3600, 14400, 86400 }
local function PopupGap(saved)
	local gap = saved and saved.popupGap
	for _, seconds in ipairs(POPUP_GAPS) do
		if gap == seconds then return gap end
	end
	return 0
end

function Recruit.PopupWait()
	local saved = AdChoices()
	local gap = PopupGap(saved)
	local elapsed = saved and type(saved.popupAt) == "number" and ns.Now() - saved.popupAt
	return gap > 0 and elapsed and elapsed >= 0 and math.max(0, gap - elapsed) or 0
end

function Recruit.PopupShown()
	local saved = AdChoices(true)
	if saved then saved.popupAt = ns.Now() end
end

local function SetPopupGap(seconds)
	local saved = AdChoices(true)
	if not saved then return end
	saved.popupGap = seconds > 0 and seconds or nil
	replyTimer = nil
	if PromptReply then PromptReply() end
	ns.Fire("DATA_CHANGED")
end

local function PopupGapLabel(seconds)
	if seconds == 0 then return L.RECRUIT_POPUP_GAP_DEFAULT end
	if seconds < 3600 then return L.RECRUIT_ANNOUNCE_REMINDER_ON:format(seconds / 60) end
	if seconds < 86400 then return L.RECRUIT_POPUP_GAP_HOURS:format(seconds / 3600) end
	return L.RECRUIT_POPUP_GAP_DAILY
end

local function PopupGapFilter()
	local options, gap = {}, PopupGap(AdChoices())
	for i, seconds in ipairs(POPUP_GAPS) do
		options[i] = { text = PopupGapLabel(seconds), selected = seconds == gap,
			onClick = function() SetPopupGap(seconds) end }
	end
	return { id = "recruit-popup-gap", spaceBefore = 6,
		filters = { { label = L.RECRUIT_POPUP_GAP_TITLE, value = PopupGapLabel(gap), options = options, understated = true } } }
end

local function QueueOnly()
	local saved = recruitingGuild and RecruitmentPreference(recruitingGuild)
	return saved ~= nil and saved.queueOnly == true
end

-- (1.6.0) Our own word for the recruit who asked, first in our answer's list as "*=<word>"
-- (RouteAnswer): "r" a request pops up for us now as a JOIN (our recruiting is on, neither Queue only
-- nor the pop-up interval holds it), "i" we can invite and it waits in our list (the Census, or
-- Church > Invites), "x" we can't take it (no invite right, or our guild is full). His screen asks one
-- who recruits first, and tells him at once when the member he asked can't. Clients before 1.6.0 read
-- no guild in it. (The review of 1.6.0) In an instance or a chat lockdown "i": our popups wait for its end
-- (AwayFromPopups), and "r" made his screen send us the first request and wait out its whole wait. So
-- while we paused recruiting (1.6.0, Recruit.Pause).
function Recruit.SelfWord()
	if GuildFull() or not (Recruit.CanInvite and Recruit.CanInvite()) then return "x" end
	-- (Review of this lane) Never the King: the answers never name him (the most asked of all, Contacts),
	-- and "r" would put him first for every recruit his answer reached.
	if ns.IsOwnKingCharacter and ns.IsOwnKingCharacter() then return "i" end
	if Recruiting() and not QueueOnly() and Recruit.PopupWait() <= 0 and not AwayFromPopups() then return "r" end
	return "i"
end

local function ToggleQueueOnly()
	if not Recruiting() then return end
	local saved = RecruitmentPreference(recruitingGuild, true)
	if not saved then return end
	saved.queueOnly = not (saved.queueOnly == true)
	if saved.queueOnly then replyTimer = nil else PromptReply() end
	ns.Fire("RECRUIT_CHANGED")
end

local function CloseReminderDraft()
	local draft = ns.Dialog and ns.Dialog.Find and ns.Dialog.Find("OLYMPUS_RECRUIT_ANNOUNCEMENT")
	if draft and draft.data and draft.data.reminder then draft:Hide() end
end

local function StopRecruiting()
	recruitingGuild = nil
	replyTimer = nil
	pauseTimer = nil -- (its end is kept with the choice: recruiting restored, SchedulePauseEnd looks again)
	-- (Review of 1.5.9) Any ad's draft, not only a reminder's: the JOINs it asks for would go unanswered.
	local ad = ns.Dialog and ns.Dialog.Find and ns.Dialog.Find("OLYMPUS_RECRUIT_ANNOUNCEMENT")
	if ad then ad:Hide() end
	if Recruit.Handoff then Recruit.Handoff.Reset() end
	if Recruit.Candidates then Recruit.Candidates.Reset() end
	if ns.Dialog and ns.Dialog.Find then
		for _, id in ipairs({ "OLYMPUS_RECRUIT_OUTREACH", "OLYMPUS_RECRUIT_REPLY", "OLYMPUS_RECRUIT_INVITE_DRAFT" }) do
			local draft = ns.Dialog.Find(id)
			if draft then draft:Hide() end
		end
		local warning = ns.Dialog.Find("OLYMPUS_RECRUIT_NETOFF")
		if warning and warning.data and warning.data.req and warning.data.req.viaWhisper then warning:Hide() end
	end
	for i = #Recruit.requests, 1, -1 do
		local req = Recruit.requests[i]
		if req.viaWhisper then
			-- (1.5.9) A Join screen request was in this queue only while recruiting was on: it goes back
			-- to the Census as it came, unless a handoff may have given its name to another member.
			local state = Recruit.Handoff and Recruit.Handoff.State(req)
			if req.joinScreen and (state == nil or state == "offered") then
				req.viaWhisper, req.handoff, req.handoffIntent, req.popupShown = nil, nil, nil, nil
				req.passWanted, req.limitPassed = nil, nil
			else
				table.remove(Recruit.requests, i)
			end
		end
	end
end

-- The scan and handoff switches as this character left them for this guild.
local function RestoreSwitches(saved)
	if Recruit.Handoff and Recruit.Handoff.Restore then Recruit.Handoff.Restore(saved) end
	if Recruit.Candidates and Recruit.Candidates.Restore then Recruit.Candidates.Restore(saved) end
end

local function RestoreRecruiting()
	-- (1.5.9) The ads reminder's interval and channels come back recruiting on or off: Church > Invites
	-- shows them either way, and an off login showed them off until recruiting was on again.
	if Recruit.RestoreAdChoices then Recruit.RestoreAdChoices() end
	local saved = RecruitmentPreference()
	if not recruitingGuild and (not saved or saved.enabled ~= true) then return end
	local guild = EligibleRecruitingGuild()
	local restore = saved and saved.enabled == true and saved.guild == guild and guild or nil
	if restore ~= recruitingGuild then
		if recruitingGuild then StopRecruiting() end
		recruitingGuild = restore
		ns.Fire("DATA_CHANGED")
	end
	-- The scan and handoff switches come back with recruiting, after a /reload or a login.
	if recruitingGuild and saved then RestoreSwitches(saved) end
	-- (1.6.0) So does a pause, until its end (one that ended meanwhile is forgotten).
	if recruitingGuild and SchedulePauseEnd then SchedulePauseEnd() end
end

-- (1.5.8, the author's: "se ela tentar ativar e ela não puder convidar pessoas, vai avisar, tipo,
-- você não pode convidar mesmo para sua guilda, fale com o seu GM"): a member whose rank the game
-- does not let invite is told so when he turns recruiting on, and it stays off.
local function NoInviteRight()
	if not WhisperGuild() or (Recruit.CanInvite and Recruit.CanInvite()) then return false end
	ns.Print(L.RECRUIT_NO_INVITE_RIGHT)
	if ns.Dialog and not ns.Dialog.missing and not ns.Dialog.Find("OLYMPUS_RECRUIT_NO_INVITE") then
		ns.Dialog.Show("OLYMPUS_RECRUIT_NO_INVITE", L.RECRUIT_NO_INVITE_RIGHT)
	end
	return true
end

StaticPopupDialogs["OLYMPUS_RECRUIT_NO_INVITE"] = {
	text = "%s",
	button1 = OKAY or "OK",
	timeout = 0,
	whileDead = true,
	hideOnEscape = true,
	preferredIndex = 3,
}

local function DisableRecruiting(saved, guild)
	StopRecruiting()
	saved = saved or (guild and RecruitmentPreference(guild, true))
	if saved then saved.enabled, saved.pauseUntil = false, nil end
	ns.Fire("DATA_CHANGED")
	return saved
end

function Recruit.ToggleWhisperRecruiting()
	local chosen, chosenGuild = SavedRecruitingChoice()
	local guild = EligibleRecruitingGuild()
	if chosenGuild and (recruitingGuild == chosenGuild or (not guild and chosen and chosen.enabled == true)) then
		DisableRecruiting(chosen, chosenGuild)
		return false
	end
	if not guild then
		NoInviteRight()
		return false
	end
	local on = recruitingGuild ~= guild
	StopRecruiting()
	local earlier = RecruitmentPreference(guild)
	local saved = earlier or RecruitmentPreference(guild, true)
	-- (1.6.0) Turned off or on again, a pause is over: on, recruiting runs at once.
	if saved then saved.enabled, saved.pauseUntil = on, nil end
	if on then
		recruitingGuild = guild
		-- (1.5.9, the author's report, 11-12: "ele parece ativar sozinho") What this character left on
		-- for this guild comes back with recruiting at once, as after a login: before, the switches
		-- showed off here and came on by themselves at the next roster update, seconds later. (The ads
		-- reminder is as Church > Invites shows it: its own record, AdChoices.)
		if earlier then RestoreSwitches(saved) end
	end
	ns.Fire("DATA_CHANGED")
	return on
end

function Recruit.CanEnableWhisperRecruiting()
	local guild = EligibleRecruitingGuild()
	return guild ~= nil and recruitingGuild ~= guild
end

-- The Census offer asks a character who made no recruiting choice for his guild, and (1.5.9) one
-- who turned recruiting off in Church > Invites, until its Done or Don't ask again (ChurchSwitch).
function Recruit.ShouldOfferWhisperRecruiting()
	local guild = EligibleRecruitingGuild()
	if guild == nil or recruitingGuild == guild then return false end
	local saved = RecruitmentPreference(guild)
	return saved == nil or saved.offerAgain == true
end

function Recruit.EnableWhisperRecruiting()
	if NoInviteRight() then return false end
	if not Recruit.CanEnableWhisperRecruiting() or not Recruit.ToggleWhisperRecruiting() then return false end
	ns.Print(L.RECRUIT_CENSUS_ENABLED)
	return true
end

local function NameForCommand(name)
	local to = ns.TellName(name)
	if type(to) ~= "string" or #to > 120 or not to:find("[%a\128-\255]")
		or to:find("[^%a%d\128-\255 %-]") then return nil end
	return to
end

-- A native unit token the client currently sees. A nil guild is only "no guild shown".
-- No /who, position cache, addon transport or native frame is involved.
Recruit.CandidateCommandName = NameForCommand

local function NearbyPlayer(unit)
	local exists = UnitExists(unit)
	if issecretvalue and issecretvalue(exists) then return nil, nil, "unknown" end
	if not exists then return nil, nil, "absent" end
	local player, visible, friendly = UnitIsPlayer(unit), UnitIsVisible(unit), UnitIsFriend("player", unit)
	if issecretvalue and (issecretvalue(player) or issecretvalue(visible) or issecretvalue(friendly)) then
		return nil, nil, "unknown"
	end
	if not player then return nil, nil, "other" end
	if not visible or not friendly then return nil, nil, "unfriendly" end
	local guidOK, guid = pcall(UnitGUID, unit)
	local self = UnitGUID("player")
	local guildOK, guild = pcall(GetGuildInfo, unit)
	local faction, mine = UnitFactionGroup(unit), UnitFactionGroup("player")
	if not guidOK or not guildOK or (issecretvalue and (issecretvalue(guid) or issecretvalue(self)
		or issecretvalue(guild) or issecretvalue(faction) or issecretvalue(mine))) then
		return nil, nil, "unknown"
	end
	if guild and guild ~= "" then return nil, nil, "guild" end
	if type(guid) ~= "string" or guid:sub(1, 7) ~= "Player-" or not faction or not mine or guild == "" then
		return nil, nil, "unknown"
	end
	if guid == self then return nil, nil, "other" end
	if faction ~= mine then return nil, nil, "unfriendly" end
	local nameOK, fullName = pcall(ns.UnitFullName, unit)
	local name = nameOK and NameForCommand(fullName)
	if not name then return nil, nil, "unknown" end
	return name, guid, nil, fullName
end
Recruit.ReadCandidateUnit = NearbyPlayer

local function RecentlyContacted(name, now)
	local at = contacted[name:lower()]
	return at and now - at < Recruit.REQUEST_EACH
end

local function OutreachQueue()
	local queue, seen, now = { index = 1 }, {}, ns.Now()
	local counts = { target = 0, mouseover = 0, plates = 0, other = 0, guild = 0, unfriendly = 0,
		unknown = 0, contacted = 0, duplicate = 0 }
	for who, at in pairs(contacted) do
		if now - at >= Recruit.REQUEST_EACH then contacted[who] = nil end
	end
	local function Add(unit, source)
		local name, guid, why, full = NearbyPlayer(unit)
		if why == "absent" then return end
		counts[source] = counts[source] + 1
		if why then counts[why] = counts[why] + 1; return end
		if seen[guid] then counts.duplicate = counts.duplicate + 1; return end
		seen[guid] = true
		-- (1.5.9) One who declined this client's invite counts as contacted: not whispered again.
		if RecentlyContacted(name, now) or Recruit.ScanDeclined(full) then counts.contacted = counts.contacted + 1; return end
		queue[#queue + 1] = { name = name, guid = guid, unit = unit }
	end
	Add("target", "target")
	Add("mouseover", "mouseover")
	-- The game hands out numbered tokens, including indices over 40 in a busy area.
	for i = 1, ns.API and ns.API.NAMEPLATE_MAX or 200 do Add("nameplate" .. i, "plates") end
	return queue, counts
end

local function SameOutreachPlayer(recipient)
	local name, guid = NearbyPlayer(recipient.unit)
	return name == recipient.name and guid == recipient.guid
end

local function OutreachTitle(queue)
	return L.RECRUIT_WHISPER_CONFIRM:format(queue[queue.index].name)
end

function Recruit.PromptOutreach()
	if not Recruiting() then return false end
	if ns.ChatLocked() then ns.Print(L.WHISPER_LOCKDOWN) return false end
	local queue, seen = OutreachQueue()
	ns.Print(L.RECRUIT_WHISPER_SCAN:format(seen.target, seen.mouseover, seen.plates, #queue))
	if seen.other + seen.guild + seen.unfriendly + seen.unknown + seen.contacted + seen.duplicate > 0 then
		ns.Print(L.RECRUIT_WHISPER_FILTERS:format(seen.guild, seen.unfriendly, seen.other, seen.unknown, seen.contacted, seen.duplicate))
	end
	if #queue == 0 then ns.Print(L.RECRUIT_WHISPER_EMPTY) return false end
	if not ns.Dialog or ns.Dialog.missing then ns.Print(L.RESTART_NEEDED) return false end
	local f = ns.Dialog.Show("OLYMPUS_RECRUIT_OUTREACH", OutreachTitle(queue), nil, { queue = queue, guild = recruitingGuild })
	return f ~= nil
end

function Recruit.PromptCandidateWhisper(candidate)
	local unit = Recruit.Candidates.Check(candidate)
	if not unit or RecentlyContacted(candidate.name, ns.Now()) or not ns.Dialog or ns.Dialog.missing then return false end
	if ns.Dialog.Find("OLYMPUS_RECRUIT_OUTREACH") then return false end
	-- (Review of 1.5.8) A fresh /who or mouseover sighting is whispered by name, the same name his
	-- copied /ginvite carries; a player on screen is still checked against his unit.
	local entry = unit == true and { name = candidate.name, byName = true }
		or { name = candidate.name, guid = candidate.guid, unit = unit }
	local queue = { index = 1, entry }
	return ns.Dialog.Show("OLYMPUS_RECRUIT_OUTREACH", OutreachTitle(queue), nil,
		{ queue = queue, guild = recruitingGuild, candidate = candidate }) ~= nil
end

-- (1.5.8) A scanned player his whisper review can open for now (a live one, not just contacted).
function Recruit.CanWhisperCandidate(candidate)
	return Recruit.Candidates.Check(candidate) ~= nil and not RecentlyContacted(candidate.name, ns.Now())
end

local function SendOutreach(f, data)
	if not ns.Gate.Allowed("roster-actions") then return false end
	local queue = type(data) == "table" and data.queue
	local recipient = type(queue) == "table" and queue[queue.index]
	if not recipient or data.guild ~= recruitingGuild or not Recruiting() or ns.ChatLocked()
		or (data.candidate and not Recruit.Candidates.Check(data.candidate, not recipient.byName))
		or not (recipient.byName and data.candidate or SameOutreachPlayer(recipient)) then
		ns.Print(L.RECRUIT_WHISPER_TARGET_REQUIRED)
		return false
	end
	local now, text = ns.Now(), f.editBox:GetText():match("^%s*(.-)%s*$")
	if text == "" then return false end
	if (lastOutreach and now - lastOutreach < ASK_COOLDOWN) or RecentlyContacted(recipient.name, now) then
		ns.Print(L.RECRUIT_WHISPER_WAIT)
		return false
	end
	local ok, sent = pcall(ns.SayTo, recipient.name, text)
	if not ok or not sent then ns.Print(L.RECRUIT_WHISPER_SEND_FAILED) return false end
	contacted[recipient.name:lower()], lastOutreach = now, now
	return true
end

local function AnnouncementCount()
	local total, groups = 0, 0
	-- The same census rows the All Servers page uses. Only the fresh, accepted subset can
	-- support a public lower bound, and the unit is characters rather than estimated people.
	for _, row in ipairs(ns.Data.Groups().rows) do
		if row.counted and row.fresh and row.validation == "accepted" and row.src ~= "heard" and row.era ~= "beta" then
			local n = tonumber(row.characters)
			if n and n > 0 then total, groups = total + n, groups + 1 end
		end
	end
	local step = total > 1000 and 1000 or 100
	local lower = math.floor((total - 1) / step) * step
	if lower <= 0 then return nil end
	local number = tostring(lower):reverse():gsub("(%d%d%d)", "%1,"):reverse():gsub("^,", "")
	return (groups > 1 and L.RECRUIT_ANNOUNCE_COUNT_GROUPS or L.RECRUIT_ANNOUNCE_COUNT_LOCAL):format(number)
end

local function AdvanceOutreach(f, queue)
	if type(queue) ~= "table" or type(queue.index) ~= "number" or ns.ChatLocked() then return false end
	for i = queue.index + 1, #queue do
		local nextPlayer = queue[i]
		if not RecentlyContacted(nextPlayer.name, ns.Now()) and SameOutreachPlayer(nextPlayer) then
			queue.index = i
			f.text:SetText(OutreachTitle(queue))
			return true
		end
	end
	return false
end

local function ConfirmOutreach(f, data)
	if not SendOutreach(f, data) then return true end
	return AdvanceOutreach(f, data.queue)
end

-- (1.6.0) A scanned player's invite popup that "Whisper them first" asks back (the whisper review's
-- OnHide below). One invite popup shows at a time, and a claimed player's command opens over the
-- whisper review (PromptReply): while another player's popup is up, his waits for it to close, as
-- long as he is still current. (A review of the 1.6.0 handoff fixes found it never came back.) His
-- mark stays until then, so a full scan list keeps his row (RecruitCandidates' Add). (The review of
-- 1.6.0) And while the automatic popups wait for the player (Recruit.PopupsWait: while he types, for one):
-- another popup closes as soon as its command is pasted in the chat box, before Enter, and this one took
-- the keyboard from the chat box, so Enter never sent the pasted /ginvite. As long as he is on the scan's
-- list (Candidates.Listed): a fight, an instance or Busy makes him not current a moment (Candidates.Check),
-- and the first look then gave his popup up for good.
local AFTER_WHISPER_RETRY = 2
local function InviteAfterWhisper(candidate)
	if not candidate.inviteAfterWhisper then return end
	local D = ns.Dialog
	local open = D and not D.missing and D.Find and D.Find("OLYMPUS_RECRUIT_INVITE_DRAFT")
	local other = open and not (type(open.data) == "table" and open.data.candidate == candidate)
	local C = Recruit.Candidates
	if C and C.Listed(candidate) and (other or Recruit.PopupsWait() or not C.Check(candidate)) then
		ns.After(AFTER_WHISPER_RETRY, "invite after whisper", function() InviteAfterWhisper(candidate) end)
		return
	end
	candidate.inviteAfterWhisper = nil
	Recruit.CopyCandidateInvite(candidate)
end

StaticPopupDialogs["OLYMPUS_RECRUIT_OUTREACH"] = {
	text = "%s",
	button1 = SEND_LABEL or "Send",
	button2 = L.RECRUIT_WHISPER_NEXT,
	button3 = CANCEL or "Cancel",
	hasEditBox = true,
	editBoxWidth = 380,
	maxLetters = 250,
	maxBytes = 251,
	OnShow = function(f)
		local opening = L.RECRUIT_WHISPER_MESSAGE:format(ns.Codec.SanitizeChat(f.data.guild))
		local count = AnnouncementCount()
		f.editBox:SetText(opening .. " " .. (count and count .. " " or "") .. L.RECRUIT_ANNOUNCE_JOIN)
	end,
	OnAccept = ConfirmOutreach,
	EditBoxOnEnterPressed = function(editBox, data)
		local f = editBox:GetParent()
		if not ConfirmOutreach(f, data) then f:Hide() end
	end,
	OnCancel = function(f, data, reason)
		if reason == "clicked" and type(data) == "table" then return AdvanceOutreach(f, data.queue) end
	end,
	-- (1.5.8, the author's ask) A whisper asked from a scanned player's invite popup ("Whisper them
	-- first"): once it closes, sent or not, his invite popup comes back (1.6.0: once no other player's
	-- is up, InviteAfterWhisper).
	OnHide = function(_, data)
		local candidate = type(data) == "table" and data.candidate or nil
		if type(candidate) ~= "table" or not candidate.inviteAfterWhisper then return end
		ns.After(0, "invite after whisper", function() InviteAfterWhisper(candidate) end)
	end,
	timeout = 0,
	whileDead = true,
	hideOnEscape = true,
	preferredIndex = 3,
}

-- Check the joined channel when preparing the draft and again on an explicit Post click.
local reminderIndex, reminderTimer, announcementVariant = 1, nil, 0
-- 1.6.0 (players' reports on 1.5.9: the popup asking to post the ad in General came every few
-- minutes, nothing on it said how to slow it down or stop it, and some uninstalled): 60 and 120
-- minutes too, for the popup's Less often. The shorter ones stay for whoever chose them.
local REMINDER_MINUTES = { 0, 2, 5, 10, 15, 30, 60, 120 }
-- The interval the Census offer turns the ads on with (Views.RECRUIT_AD_MINUTES; 5 in 1.5.8 and
-- 1.5.9), and the least the popup's Less often gives.
Recruit.AD_MINUTES = 30
local ANNOUNCEMENT_GAP = 120
local publicRecruitmentAt = {}
local lastAnnouncement
local rotateReminder, lastReminderChannel = true, nil

local function PruneAnnouncements(now)
	for name, entry in pairs(publicRecruitmentAt) do
		if now - entry.at >= ANNOUNCEMENT_GAP then publicRecruitmentAt[name] = nil end
	end
end

local function AnnouncementReady(name, silent)
	local now = ns.Now()
	PruneAnnouncements(now)
	local entry = publicRecruitmentAt[name]
	if not entry then return true end
	if not silent then
		local tip = entry.observed and L.RECRUIT_ANNOUNCE_WAIT or L.RECRUIT_ANNOUNCE_POST_WAIT
		ns.Print(tip:format(math.ceil(ANNOUNCEMENT_GAP - (now - entry.at))))
	end
	return false
end

local function PublicChannels()
	local infoOf = C_ChatInfo and C_ChatInfo.GetChannelInfoFromIdentifier
	if type(GetChannelList) ~= "function" or type(infoOf) ~= "function" then return {} end
	local ok, list = pcall(function() return { GetChannelList() } end)
	if not ok or ns.IsSecret(list[3]) then return {} end
	local rows, stride = {}, type(list[3]) == "boolean" and 3 or 2
	for i = 1, #list, stride do
		local id, name, disabled = list[i], list[i + 1], stride == 3 and list[i + 2]
		if not ns.IsSecret(id, name, disabled) and type(id) == "number" and id > 0 and id == math.floor(id)
			and type(name) == "string" and name ~= "" and not name:lower():match("^olympus") and not disabled then
			local got, info = pcall(infoOf, name)
			local zoneID = got and not ns.IsSecret(info) and type(info) == "table" and info.zoneChannelID
			if not ns.IsSecret(zoneID) and type(zoneID) == "number" and zoneID > 0 then
				rows[#rows + 1] = { id = id, name = name, zoneID = zoneID }
			end
		end
	end
	table.sort(rows, function(a, b) return a.id < b.id end)
	return rows
end

local function CurrentPublicChannel(channel)
	for _, current in ipairs(PublicChannels()) do
		if current.id == channel.id and current.name == channel.name and current.zoneID == channel.zoneID then
			return current
		end
	end
end

-- 1.5.8 (the author's ask, 11-12: "tem que ter as variações... que tem uma vibe da Olympus", and
-- "Come play with" read with a double meaning): five openings, one a draft, in turn.
Recruit.ANNOUNCE_OPENINGS = 5
local function AnnouncementText(guild, variant)
	variant = variant or announcementVariant
	local name = NameForCommand(ns.me)
	local destination = ns.Codec.SanitizeChat(guild)
	local opening = L.RECRUIT_ANNOUNCE_OPENING:format(destination)
	local line = opening
	if name and variant == 1 then line = L.RECRUIT_ANNOUNCE_OPENING_NAMED:format(name, destination)
	elseif name and variant == 2 then line = L.RECRUIT_ANNOUNCE_OPENING_PLAY:format(destination, name)
	elseif variant == 3 then line = L.RECRUIT_ANNOUNCE_OPENING_KING:format(destination)
	elseif variant == 4 then line = L.RECRUIT_ANNOUNCE_OPENING_MARCH:format(destination) end
	local count = AnnouncementCount()
	local suffix = destination:lower():match("%f[%a]olympus%f[%A]") and "" or " Part of Olympus."
	suffix = suffix .. (count and " " .. count or "") .. " " .. L.RECRUIT_ANNOUNCE_JOIN
	if #line + #suffix > 255 then line = opening end
	return line .. suffix
end
Recruit.AnnouncementText = AnnouncementText

-- The native channel index and zone ID must both agree with a channel WoW exposes as joined.
-- Keep only a timestamp per local channel. Neither the text nor the speaker is retained.
local function ObserveAnnouncement(text, _, _, _, _, _, zoneID, index)
	if ns.IsSecret(text, zoneID, index) or type(text) ~= "string" or #text > 255
		or type(zoneID) ~= "number" or zoneID <= 0 or type(index) ~= "number" or index <= 0 then return end
	local lower = text:lower()
	if not lower:match("%f[%a]olympus%f[%A]") then return end
	local reply = lower:match("%f[%a]whisper%f[%A]") or lower:match("%f[%a]reply%f[%A]")
	local keyword = reply and lower:match("%f[%a]join%f[%A]")
	local recruiting = (reply or lower:match("%f[%a]pst%f[%A]")) and lower:match("%f[%a]recruiting%f[%A]")
	if not keyword and not recruiting then return end
	if not WhisperGuild() then return end
	local now = ns.Now()
	PruneAnnouncements(now)
	for _, current in ipairs(PublicChannels()) do
		if current.id == index and current.zoneID == zoneID then
			local channel = current.name:lower()
			publicRecruitmentAt[channel] = { at = now, observed = true }
			local draft = ns.Dialog and ns.Dialog.Find("OLYMPUS_RECRUIT_ANNOUNCEMENT")
			if draft and type(draft.data) == "table" and draft.data.channel == channel then
				draft:Hide()
				ns.Print(L.RECRUIT_ANNOUNCE_WAIT:format(ANNOUNCEMENT_GAP))
			end
			return
		end
	end
end

-- 1.6.0: the reminder's own draft says how often it opens and where that is set, under its Less often
-- and Turn off (the popup's text, after the Post line); "" for an ad the player opened himself.
local function ReminderNote(reminder)
	local minutes = REMINDER_MINUTES[reminderIndex] or 0
	if not reminder or minutes <= 0 then return "" end
	return "\n\n" .. L.RECRUIT_ANNOUNCE_REMINDER_NOTE:format(minutes)
end

-- The interval the popup's Less often sets: twice this one at least, and Recruit.AD_MINUTES at least,
-- as the reminder's menu lists them; nil at the longest (the button is not shown then).
local function LongerReminder()
	local minutes = REMINDER_MINUTES[reminderIndex] or 0
	if minutes <= 0 then return nil end
	local least = math.max(minutes * 2, Recruit.AD_MINUTES)
	for index, m in ipairs(REMINDER_MINUTES) do
		if m >= least then return index end
	end
end

local function CopyAnnouncement(channel, reminder)
	local guild = WhisperGuild()
	if not guild or not ns.Dialog or ns.Dialog.missing then return false end
	-- (Review of 1.5.9) The ad asks for JOIN whispers, which only Recruiting answers: a row kept
	-- from before it was turned off opens nothing, and the page is drawn again without it.
	if not Recruiting() then
		ns.Fire("DATA_CHANGED")
		return false
	end
	local current = CurrentPublicChannel(channel)
	if not current then
		if not reminder then
			ns.Print(L.RECRUIT_ANNOUNCE_CHANNEL_CHANGED)
			ns.Fire("DATA_CHANGED")
		end
		return false
	end
	local name = current.name:lower()
	if not AnnouncementReady(name, reminder) then return false end
	local message = AnnouncementText(guild)
	local draft = ns.Dialog.Show("OLYMPUS_RECRUIT_ANNOUNCEMENT", ns.Codec.SanitizeChat(current.name), ReminderNote(reminder),
		{ channel = name, public = current, guild = guild, message = message, command = ("/%d %s"):format(current.id, message), reminder = reminder })
	if not draft then return false end
	if not reminder then lastAnnouncement = { public = current, guild = guild } end
	announcementVariant = (announcementVariant + 1) % Recruit.ANNOUNCE_OPENINGS
	return true
end

local function ReminderAllowed()
	return Recruiting() and not ns.QuietPresence() and not ns.Quiet() and not ns.ChatLocked()
		and not (InCombatLockdown and InCombatLockdown()) and not (IsInInstance and IsInInstance())
end

local function PostAnnouncement(f, draft, reason) -- gp:recruit-public-post
	if reason ~= "clicked" and reason ~= "enter" then return end
	if not ns.Gate.Allowed("recruit-public-post") then return true end
	if type(draft) ~= "table" or not draft.public or draft.guild ~= WhisperGuild() or not CurrentPublicChannel(draft.public) then
		ns.Print(L.RECRUIT_ANNOUNCE_CHANNEL_CHANGED)
		return true
	end
	-- (Review of 1.5.9) Recruiting off since the draft opened (the game took the rank's invite away):
	-- nobody would answer the JOINs it asks for. The draft closes; the page says why.
	if not Recruiting() then
		f:Hide()
		ns.Fire("DATA_CHANGED")
		return true
	end
	if draft.reminder and not ReminderAllowed() then return end
	if not AnnouncementReady(draft.channel) then return true end
	local send = C_ChatInfo and C_ChatInfo.SendChatMessage
	if type(send) ~= "function" or ns.ChatLocked() then
		ns.Print(L.RECRUIT_ANNOUNCE_POST_FALLBACK)
		return true
	end
	if f.editBox:GetText() ~= draft.command then
		ns.Print(L.RECRUIT_ANNOUNCE_POST_EDITED)
		return true
	end
	-- The API returns no delivery result. Reserve this channel before the call in case
	-- the game supplies its chat echo immediately. A successful call keeps the draft copyable.
	local attempt = { at = ns.Now() }
	publicRecruitmentAt[draft.channel] = attempt
	local ok = pcall(send, draft.message, "CHANNEL", nil, tostring(draft.public.id)) -- gp:recruit-public-post
	if not ok and publicRecruitmentAt[draft.channel] == attempt then
		publicRecruitmentAt[draft.channel] = nil
		ns.Print(L.RECRUIT_ANNOUNCE_POST_FALLBACK)
	elseif publicRecruitmentAt[draft.channel] == attempt then
		ns.Print(L.RECRUIT_ANNOUNCE_POST_CHECK)
	end
	if ok and draft.reminder and f.data == draft then f:Hide() end
	return true
end

local function ReminderDraft(draft)
	return type(draft) == "table" and draft.reminder == true and (REMINDER_MINUTES[reminderIndex] or 0) > 0
end
local LessOften -- (below SetReminder)

-- 1.6.0: a reminder's draft (Olympus's own window, in both input modes) has Less often beside Close
-- and Post, with the line ReminderNote gives, and under them Pause recruiting and Turn off recruiting
-- (Recruit.StopRow: its Turn off asks whether the reminder alone, as its own Turn off did before); an
-- ad opened from Church > Invites has none of them. (Dialog.lua: button3 is OnAlt.)
StaticPopupDialogs["OLYMPUS_RECRUIT_ANNOUNCEMENT"] = {
	text = L.RECRUIT_ANNOUNCE_COPY .. "%s",
	button1 = L.RECRUIT_WHISPER_CLOSE,
	button2 = L.RECRUIT_ANNOUNCE_POST,
	button3 = L.RECRUIT_ANNOUNCE_LESS,
	OnButton2 = PostAnnouncement,
	OnAlt = function(f, draft) LessOften(f, draft) end,
	button3Shown = function(_, draft) return ReminderDraft(draft) and LongerReminder() ~= nil end,
	more = function(_, draft) if ReminderDraft(draft) then return Recruit.StopRow("ads") end end,
	EditBoxOnEnterPressed = function(box, draft)
		if box:HasFocus() then PostAnnouncement(box:GetParent(), draft, "enter") end
	end,
	hasEditBox = true,
	editBoxWidth = 470,
	OnShow = function(f, draft)
		f.editBox:SetText(draft.command)
		if not draft.reminder then
			ns.Focus(f.editBox)
			f.editBox:HighlightText()
		end
	end,
	timeout = 0,
	whileDead = true,
	hideOnEscape = true,
	preferredIndex = 3,
}

-- 1.6.0: the other recruiting popups a reminder waits for, as theirs wait for an ad's draft
-- (PromptReply, the scan's): one on screen at a time.
local REMINDER_WAITS_FOR = { "OLYMPUS_RECRUIT_ANNOUNCEMENT", "OLYMPUS_RECRUIT_OUTREACH", "OLYMPUS_RECRUIT_REPLY",
	"OLYMPUS_RECRUIT_INVITE_DRAFT", "OLYMPUS_RECRUIT_NETOFF", "OLYMPUS_RECRUIT_HANDOFF_CLAIM", "OLYMPUS_RECRUIT_ACTIVATED",
	"OLYMPUS_RECRUIT_PAUSE", "OLYMPUS_RECRUIT_TURN_OFF" }

-- A reminder's tick: one draft at most, and none in combat, an instance, while the player types
-- (Recruit.PopupsWait), is busy, or has a recruiting popup open; a tick missed waits for the next.
local function RemindAnnouncement()
	if not ReminderAllowed() or Recruit.PopupsWait() or Recruit.PopupWait() > 0 or not ns.Dialog or ns.Dialog.missing then return end
	for _, which in ipairs(REMINDER_WAITS_FOR) do
		if ns.Dialog.Find(which) then return end
	end
	if rotateReminder then
		local channels = PublicChannels()
		local last = 0
		for i, row in ipairs(channels) do
			if row.name == lastReminderChannel then last = i; break end
		end
		for offset = 1, #channels do
			local row = channels[(last + offset - 1) % #channels + 1]
			if CopyAnnouncement(row, true) then
				lastReminderChannel = row.name
				Recruit.PopupShown()
				return
			end
		end
		return
	end
	if lastAnnouncement and lastAnnouncement.guild == recruitingGuild then
		if CopyAnnouncement(lastAnnouncement.public, true) then Recruit.PopupShown() end
	else
		ns.Print(L.RECRUIT_ANNOUNCE_REMIND)
	end
end

-- (1.5.8) The interval is kept, as the scan and handoff switches are (RestoreRecruiting). (1.5.9, the
-- author's report, 11-12: "As configurações não devem mudar entre login") So are the reminder's
-- channels (rotate, or the last selected), and both come back recruiting on or off: Church > Invites
-- shows them either way. (Review of 1.5.9) In their own record (AdChoices), off kept as much as on.
local function KeepAdChoices()
	local saved = AdChoices(true)
	if not saved then return end
	saved.minutes = REMINDER_MINUTES[reminderIndex] or 0
	saved.selected = not rotateReminder or nil
end

-- `keep` false: the saved interval coming back, not the player's choice.
local function SetReminder(index, keep)
	if reminderIndex ~= index then
		if reminderTimer then reminderTimer.Cancel(); reminderTimer = nil end
		CloseReminderDraft()
		reminderIndex = index
		local minutes = REMINDER_MINUTES[index]
		if minutes > 0 then
			reminderTimer = ns.Every(minutes * 60, "recruiting reminder", RemindAnnouncement)
		end
		ns.Fire("DATA_CHANGED")
	end
	if keep ~= false then KeepAdChoices() end
end

-- 1.6.0: the reminder's draft's Less often (and Turn off recruiting's "only the ad reminder", TurnOff),
-- each the player's choice as the menu in Church > Invites makes it (kept, AdChoices: a /reload and a
-- login find it), closing the draft (SetReminder), and one chat line saying where it is set again.
-- Recruiting itself stays on.
LessOften = function(f, draft)
	local index = ReminderDraft(draft) and LongerReminder()
	if not index then return end
	SetReminder(index)
	ns.Print(L.RECRUIT_ANNOUNCE_REMINDER_SLOWER:format(REMINDER_MINUTES[index]))
end

-- What this character chose for his guild (AdChoices); with none, 1.5.8's interval, kept in his
-- recruiting choice (RecruitmentPreference) with the channels left to rotate.
function Recruit.RestoreAdChoices()
	local saved, minutes, rotate = AdChoices(), nil, true
	if saved then
		minutes, rotate = tonumber(saved.minutes) or 0, saved.selected ~= true
	else
		local guild = WhisperGuild()
		local old = type(guild) == "string" and guild ~= "" and not ns.IsSecret(guild) and RecruitmentPreference(guild) or nil
		if not old or type(old.announceReminder) ~= "number" then return end
		minutes = old.announceReminder
	end
	for index, m in ipairs(REMINDER_MINUTES) do
		if m == minutes then SetReminder(index, false); break end
	end
	if rotate ~= rotateReminder then
		rotateReminder, lastReminderChannel = rotate, nil
		CloseReminderDraft()
		ns.Fire("DATA_CHANGED")
	end
end

-- 1.5.9 (the author's ask, 11-12: "uma coisa que faz sentido depois da outra... Eu pedi uma
-- reestruturação de visual e de interface, de experiência do usuário, justamente para isso, para as
-- pessoas lerem e ser muito claro"): Church > Invites in sections, each under a heading of the same
-- weight (the Recruiting switch had none, so the ads' heading looked the more important), in the
-- order they are used, with one short line under a heading at most.
-- (Review of 1.5.9: every section laid out alike, "uma coisa que faz sentido depois da outra": its
-- heading, its switch, then the switch's one grey line, one step in, and what the section lists.)
local function Section(lines, id, text)
	if #lines > 0 then lines[#lines].gapAfter = true end
	lines[#lines + 1] = { id = id, header = true, text = text }
end
local function Note(lines, V, text)
	lines[#lines + 1] = { indent = 1, text = V.Grey(text) }
end

-- `on`: recruiting is on. (Review of 1.5.9: off, the ads are not offered. An ad asks players to
-- whisper JOIN, and only Recruiting answers a JOIN: one posted with it off had every reply dropped.)
local function AnnouncementLines(lines, V, on)
	Section(lines, "recruit-section-ads", L.RECRUIT_ANNOUNCE_OPEN)
	if not on then
		Note(lines, V, L.RECRUIT_SECTION_NEEDS_ON)
		return
	end
	Note(lines, V, L.RECRUIT_ADS_HINT)
	local rows = PublicChannels()
	if #rows == 0 then lines[#lines + 1] = { indent = 1, text = V.Grey(L.RECRUIT_ANNOUNCE_NO_CHANNELS) } end
	for _, row in ipairs(rows) do
		lines[#lines + 1] = { indent = 1, text = V.Gold(L.RECRUIT_ANNOUNCE_CHANNEL:format(row.id, ns.Codec.SanitizeChat(row.name))),
			onClick = function() CopyAnnouncement(row) end }
	end
	local intervals = {}
	for index, minutes in ipairs(REMINDER_MINUTES) do
		intervals[index] = {
			text = minutes == 0 and L.RECRUIT_ANNOUNCE_REMINDER_OFF or L.RECRUIT_ANNOUNCE_REMINDER_ON:format(minutes),
			selected = reminderIndex == index, onClick = function() SetReminder(index) end,
		}
	end
	lines[#lines + 1] = { id = "recruit-announcement-reminder", spaceBefore = 6,
		-- 1.5.8 (the author's ask): text with its dropdown, not a full-width button.
		filters = { { label = L.RECRUIT_ANNOUNCE_REMINDER_TITLE, value = intervals[reminderIndex].text, options = intervals, understated = true } } }
	local minutes = REMINDER_MINUTES[reminderIndex]
	if minutes > 0 then
		lines[#lines + 1] = { indent = 1, text = V.Grey(L.RECRUIT_ANNOUNCE_REMINDER_PREVIEW:format(minutes)) }
	end
	lines[#lines + 1] = { id = "recruit-announcement-rotate", indent = 1,
		text = V.Grey(rotateReminder and L.RECRUIT_ANNOUNCE_REMINDER_ROTATE or L.RECRUIT_ANNOUNCE_REMINDER_SELECTED),
		tooltip = function(tt) tt:AddLine(L.RECRUIT_ANNOUNCE_REMINDER_TIP, 1, 1, 1, true) end,
		onClick = function()
			rotateReminder, lastReminderChannel = not rotateReminder, nil
			CloseReminderDraft()
			KeepAdChoices()
			ns.Fire("DATA_CHANGED")
		end }
end

-- 1.5.9 (the author's report, 11-12: "quando eu desativo... ele parece ativar sozinho de novo na
-- próxima vez que eu faço o login... As configurações não devem mudar entre login"): recruiting
-- turned off in Church > Invites is kept off, as the player left it. (1.5.8 forgot the choice there
-- to bring the Census offer back, which lost the off.) (The author's call on the review of 1.5.9:
-- the Census offer still comes back, until the player clicks Done or Don't ask again; the switches
-- stay as he left them across logins.) So the choice is kept, every switch with it, and marked
-- (offerAgain): the offer asks while the mark is set (Recruit.ShouldOfferWhisperRecruiting), and its
-- Done or Don't ask again clears it (Recruit.OfferAnswered). Turned on here, the mark goes.
local function ChurchSwitch()
	local on = Recruit.ToggleWhisperRecruiting()
	local saved = SavedRecruitingChoice()
	if saved then saved.offerAgain = not on or nil end
	return on
end

---------------------------------------------------------------------------
-- 1.6.0 (the author's ask, 11-16: "nos pop-ups que avisam, podiam ter dois botões ... pausar
-- recrutamento ou desativar recrutamento ... o pausar recrutamento podia perguntar por quanto tempo
-- você queria pausar ... indefinido vai ser desativar ... o povo está reclamando muito que o negócio
-- não para de perturbar ... na hora de parar, ele pode perguntar se é parar só aquele de convite,
-- deixar os outros, ou parar tudo"). Every recruiting popup that opens by itself (a reminder's ad
-- draft, the invite command of a JOIN, of a claimed player or of a scanned one, a reply to review,
-- the moderation warning in an invite's place, a handoff's Claim) has Pause recruiting and Turn off
-- recruiting under its own buttons (Recruit.StopRow), no other key added to the invite's steps.
-- Pause asks for how long; until then no recruiting popup opens by itself (Recruit.PopupsWait), the
-- requests wait in Church > Invites as when a popup cannot show, our answers to Join Olympus screens
-- say a request waits in our list (SelfWord, Contacts) and our hello takes no handoffs (Comm.lua). Its
-- end is kept in this character's recruiting choice, so a /reload and a login keep it; Church > Invites
-- says until when and has Resume. Turn off asks whether the switch behind that popup alone (the ad
-- reminder, the JOIN pop-ups, accepting handoffs, the unguilded scan) or all of recruiting; Church >
-- Invites turns either back on. Both questions are Olympus's own windows in both input modes, with no
-- edit box (neither takes the keyboard from the chat's box), and like the automatic popups they wait
-- out a fight, an instance, a chat lockdown, quiet presence and typing (QuestionWaits).
---------------------------------------------------------------------------
Recruit.PAUSE_MINUTES = { 15, 30, 60, 120, 240 }
Recruit.ASK_RETRY = 2 -- seconds between looks while a question waits

local function Clock(t) return date and date("%H:%M", t) or tostring(t) end

-- The pause's end (epoch seconds) while recruiting is on and it runs, else nil.
local function PauseEnd()
	local saved = Recruiting() and RecruitmentPreference(recruitingGuild)
	local at = saved and tonumber(saved.pauseUntil)
	if at and at > ns.Now() then return at end
	return nil
end
function Recruit.Paused() return PauseEnd() ~= nil end
function Recruit.PausedUntil() return PauseEnd() end

-- The pause over (its end, or Resume): forgotten, a chat line, and the popups that waited come.
local function EndPause()
	local saved = recruitingGuild and RecruitmentPreference(recruitingGuild)
	local was = saved and saved.pauseUntil
	if saved then saved.pauseUntil = nil end
	pauseTimer = nil
	if not was then return false end
	ns.Print(L.RECRUIT_RESUMED)
	replyTimer = nil
	PromptReply()
	ns.Fire("DATA_CHANGED")
	return true
end

-- One timer for the running pause's end; one that ended while the game was closed is forgotten.
SchedulePauseEnd = function()
	local at = PauseEnd()
	if not at then
		local saved = recruitingGuild and RecruitmentPreference(recruitingGuild)
		-- A roster refresh can see expiry before this session's timer gets to announce it.
		if pauseTimer and saved and pauseTimer.at == tonumber(saved.pauseUntil) then return end
		if saved and saved.pauseUntil then saved.pauseUntil = nil end
		pauseTimer = nil
		return
	end
	if pauseTimer and pauseTimer.at == at then return end
	local timer = { at = at }
	pauseTimer = timer
	ns.After(math.max(1, at - ns.Now()), "recruiting pause", function()
		if pauseTimer ~= timer then return end
		pauseTimer = nil
		if PauseEnd() then return SchedulePauseEnd() end -- (not yet: the clock said otherwise)
		EndPause()
	end)
end

-- The recruiting popups that opened by themselves, closed at a pause: what they held waits in Church >
-- Invites (a JOIN in its list, a handoff's offer under Handoffs while it lasts).
local function CloseAutomatic()
	local D = ns.Dialog
	if not D or D.missing or not D.Find then return end
	CloseReminderDraft()
	for _, which in ipairs({ "OLYMPUS_RECRUIT_INVITE_DRAFT", "OLYMPUS_RECRUIT_NETOFF" }) do
		local f = D.Find(which)
		if f and type(f.data) == "table" and f.data.automatic then f:Hide() end
	end
	for _, which in ipairs({ "OLYMPUS_RECRUIT_REPLY", "OLYMPUS_RECRUIT_HANDOFF_CLAIM" }) do
		local f = D.Find(which)
		if f then f:Hide() end
	end
end

-- Pause recruiting for `minutes` (Recruit.PAUSE_MINUTES on the question; 24 hours at most).
function Recruit.Pause(minutes)
	minutes = tonumber(minutes)
	if not Recruiting() or not minutes or minutes <= 0 or minutes > 1440 then return false end
	local saved = RecruitmentPreference(recruitingGuild, true)
	if not saved then return false end
	saved.pauseUntil = ns.Now() + math.floor(minutes * 60)
	replyTimer = nil
	CloseAutomatic()
	SchedulePauseEnd()
	ns.Print(L.RECRUIT_PAUSED:format(Clock(saved.pauseUntil)))
	ns.Fire("DATA_CHANGED")
	return true
end

function Recruit.Resume() return EndPause() end

-- Turn off recruiting's answer: `kind` the switch behind the popup it was asked from, or "all" (the
-- Recruiting switch itself, as Church > Invites turns it off).
local function TurnOff(kind)
	local saved, guild = SavedRecruitingChoice()
	if not Recruiting() and not (kind == "all" and saved and saved.enabled == true) then return false end
	if kind == "all" then
		saved = DisableRecruiting(saved, guild)
		if saved then saved.offerAgain = true end
		ns.Print(L.RECRUIT_OFF_ALL)
	elseif kind == "ads" then
		SetReminder(1)
		ns.Print(L.RECRUIT_ANNOUNCE_REMINDER_STOPPED)
	elseif kind == "joins" then
		local saved = RecruitmentPreference(recruitingGuild, true)
		if saved then saved.queueOnly, replyTimer = true, nil end
		ns.Print(L.RECRUIT_OFF_JOINS)
	elseif kind == "handoffs" then
		if Recruit.Handoff then Recruit.Handoff.SetAccepting(false) end
		ns.Print(L.RECRUIT_OFF_HANDOFFS)
	elseif kind == "scan" then
		if Recruit.Candidates then Recruit.Candidates.SetEnabled(false) end
		ns.Print(L.RECRUIT_OFF_SCAN)
	else
		return false
	end
	ns.Fire("DATA_CHANGED")
	return true
end
Recruit.TurnOff = TurnOff

-- What holds a question: what holds the automatic popups (Recruit.PopupsWait) but a full guild, the
-- interval and the pause, and typing in a box of our own dialogs (the popup it was asked from).
local function QuestionWaits()
	local focus = ns.KeyboardFocus()
	return (InCombatLockdown and InCombatLockdown()) or (IsInInstance and IsInInstance()) or ns.ChatLocked()
		or ns.QuietPresence() or (focus ~= nil and not (type(focus) == "table" and focus.olympusBox))
end

local asking, askLook -- the question waiting to show; a look due in ASK_RETRY seconds
local function ShowQuestion()
	local q = asking
	if not q then return end
	if QuestionWaits() then
		if not askLook then
			askLook = true
			ns.After(Recruit.ASK_RETRY, "recruit question", function()
				askLook = nil
				ShowQuestion()
			end)
		end
		return
	end
	asking = nil
	local D = ns.Dialog
	if not Recruiting() or not D or D.missing then return end
	D.Show(q.which, nil, nil, q)
end

-- A question from a popup's button (`f` the popup, `data` its own); the last one asked waits, once.
local function Ask(which, kind, f, data)
	if not Recruiting() then return false end
	asking = { which = which, kind = kind, source = f, sourceData = data }
	if QuestionWaits() then ns.Print(L.RECRUIT_ASK_LATER) end
	ShowQuestion()
	return true
end
function Recruit.AskPause(f, data) return Ask("OLYMPUS_RECRUIT_PAUSE", nil, f, data) end
function Recruit.AskTurnOff(kind, f, data) return Ask("OLYMPUS_RECRUIT_TURN_OFF", kind, f, data) end

-- The popup a question was asked from, closed once it is answered (still showing what it showed).
local function CloseSource(q)
	local f = type(q) == "table" and q.source
	if type(f) == "table" and f.IsShown and f:IsShown() and f.data == q.sourceData then f:Hide() end
end

-- The row under a recruiting popup that opened by itself (Dialog.lua's `more`). `kind`: the switch
-- behind it, for Turn off's "only this kind" ("ads", "joins", "handoffs" or "scan").
function Recruit.StopRow(kind)
	return {
		{ label = L.RECRUIT_PAUSE_BUTTON, onClick = function(f, data) Recruit.AskPause(f, data) end },
		{ label = L.RECRUIT_TURN_OFF_BUTTON, onClick = function(f, data) Recruit.AskTurnOff(kind, f, data) end },
	}
end
-- The switch behind an invite command's popup: a scanned player's, a claimed player's, else a JOIN's.
local function InviteKind(data)
	if type(data) ~= "table" then return "joins" end
	if data.candidate then return "scan" end
	return data.req and data.req.handedIn and "handoffs" or "joins"
end
Recruit.InviteKind = InviteKind

local ONLY = { ads = "RECRUIT_OFF_ONLY_ADS", joins = "RECRUIT_OFF_ONLY_JOINS", handoffs = "RECRUIT_OFF_ONLY_HANDOFFS",
	scan = "RECRUIT_OFF_ONLY_SCAN" }

StaticPopupDialogs["OLYMPUS_RECRUIT_PAUSE"] = {
	text = L.RECRUIT_PAUSE_ASK,
	button1 = CANCEL or "Cancel",
	more = function()
		local row = {}
		for _, minutes in ipairs(Recruit.PAUSE_MINUTES) do
			row[#row + 1] = {
				label = minutes < 60 and L.RECRUIT_ANNOUNCE_REMINDER_ON:format(minutes) or L.RECRUIT_POPUP_GAP_HOURS:format(minutes / 60),
				onClick = function(f, q)
					if Recruit.Pause(minutes) then CloseSource(q) end
					if f:IsShown() and f.data == q then f:Hide() end
				end,
			}
		end
		return row
	end,
	moreAbove = true,
	moreWidth = 60,
	timeout = 0,
	whileDead = true,
	hideOnEscape = true,
	preferredIndex = 3,
}

StaticPopupDialogs["OLYMPUS_RECRUIT_TURN_OFF"] = {
	text = L.RECRUIT_TURN_OFF_ASK,
	button1 = CANCEL or "Cancel",
	more = function(_, q)
		local function Choose(kind)
			return function(f)
				TurnOff(kind)
				CloseSource(q)
				if f:IsShown() and f.data == q then f:Hide() end
			end
		end
		local row = {}
		local only = type(q) == "table" and ONLY[q.kind]
		if only then row[1] = { label = L[only], onClick = Choose(q.kind) } end
		row[#row + 1] = { label = L.RECRUIT_OFF_ONLY_ALL, onClick = Choose("all") }
		return row
	end,
	moreAbove = true,
	timeout = 0,
	whileDead = true,
	hideOnEscape = true,
	preferredIndex = 3,
}

-- Church > Invites (ChurchView.lua): Recruiting (its switch, how a JOIN comes in, the JOINs waiting),
-- Recruiting ads, Find unguilded players, Handoffs (Experimental). With recruiting off the other three
-- say it comes first. (1.5.9, the review of 1.5.8: a member whose rank the game does not let invite
-- read nothing on the page until he clicked the switch; the reason is under it now, and the sections
-- he can't use are left out: an ad asking for JOIN whispers he could not answer helps nobody.)
function Recruit.WhisperLines()
	if not WhisperGuild() then return {} end
	local V, on = ns.Views, Recruiting()
	local saved = SavedRecruitingChoice()
	local switchText = not on and not Recruit.CanInvite() and saved and saved.enabled == true and L.RECRUIT_TURN_OFF_BUTTON
		or (on and V.Green(L.RECRUIT_WHISPER_ON) or V.Grey(L.RECRUIT_WHISPER_OFF))
	local lines = {}
	Section(lines, "recruit-section-recruiting", L.RECRUIT_SECTION_RECRUITING)
	lines[#lines + 1] = { id = "recruit-whisper-toggle", text = switchText,
		onClick = ChurchSwitch, tooltip = function(tt) tt:AddLine(L.RECRUIT_WHISPER_SWITCH_TIP, 1, 1, 1, true) end }
	if not Recruit.CanInvite() then
		lines[#lines + 1] = { id = "recruit-no-invite", indent = 1, text = V.Red(L.RECRUIT_NO_INVITE_SHORT),
			tooltip = function(tt) tt:AddLine(L.RECRUIT_NO_INVITE_RIGHT, 1, 1, 1, true) end }
		return lines
	end
	-- (1.6.0) A pause: until when, and Resume.
	local paused = on and PauseEnd()
	if paused then
		lines[#lines + 1] = { id = "recruit-paused", indent = 1, text = L.RECRUIT_PAUSED_UNTIL:format(Clock(paused)) }
		lines[#lines + 1] = { id = "recruit-resume", primary = true, text = L.RECRUIT_RESUME, onClick = Recruit.Resume }
	end
	Note(lines, V, on and L.RECRUIT_WHISPER_HINT or L.RECRUIT_WHISPER_OFF_HINT)
	if on then
		lines[#lines + 1] = { id = "recruit-whisper-arrival", indent = 1,
			text = V.Gold(QueueOnly() and L.RECRUIT_WHISPER_QUEUE_ONLY or L.RECRUIT_WHISPER_POPUP_ON),
			onClick = ToggleQueueOnly }
		lines[#lines + 1] = PopupGapFilter()
		for _, line in ipairs(Recruit.RequestLines(true, true)) do lines[#lines + 1] = line end
	end
	AnnouncementLines(lines, V, on)
	-- (Off, the sections that need recruiting say so instead of what they do.)
	Section(lines, "recruit-section-scan", L.RECRUIT_CENSUS_SCAN)
	if not on then
		Note(lines, V, L.RECRUIT_SECTION_NEEDS_ON)
	elseif Recruit.Candidates then
		local before = #lines
		Recruit.Candidates.Lines(lines, V, L.RECRUIT_SCAN_HINT)
		-- (No switch yet while the roster has not confirmed this member: what the scan does, alone.)
		if #lines == before then Note(lines, V, L.RECRUIT_SCAN_HINT) end
	else
		Note(lines, V, L.RECRUIT_SCAN_HINT)
		lines[#lines + 1] = { indent = 1, text = V.Gold(L.RECRUIT_WHISPER_TARGET), onClick = Recruit.PromptOutreach }
	end
	if Recruit.Handoff then
		-- (Its switches need the roster to confirm this member: until it does, no section.)
		local handoffs = {}
		if on then Recruit.Handoff.Controls(handoffs, V, L.RECRUIT_HANDOFFS_HINT) end
		if #handoffs > 0 or not on then
			Section(lines, "recruit-section-handoffs", L.RECRUIT_SECTION_HANDOFFS .. " " .. L.RECRUIT_EXPERIMENTAL)
			if not on then Note(lines, V, L.RECRUIT_SECTION_NEEDS_ON) end
			for _, line in ipairs(handoffs) do lines[#lines + 1] = line end
		end
	end
	return lines
end

local function Prune(now)
	for i = #Recruit.requests, 1, -1 do
		if now - Recruit.requests[i].t > Recruit.REQUEST_TTL then table.remove(Recruit.requests, i) end
	end
	for name, t in pairs(requestAt) do
		if now - t > Recruit.REQUEST_EACH then requestAt[name] = nil end
	end
end
local function Drop(req)
	for i, r in ipairs(Recruit.requests) do
		if r == req then table.remove(Recruit.requests, i) break end
	end
	ns.Fire("DATA_CHANGED")
end

-- (1.5.9, the author's ask, 11-12: "Só recusou, já não vamos perturbar ela") A player who declines a
-- guild invite of this character is not bothered again. The game tells the inviter alone, in a
-- system line in its own format: ERR_GUILD_DECLINE_S ("%s declines your guild invitation."), and
-- ERR_GUILD_DECLINE_AUTO_S ("%s has automatically declined your guild invitation.": he blocks guild
-- invites), each read where the client has it (nothing happens where it does not;
-- tests/fixtures/forever-api.lua lists neither until it is made again from Forever's Interface
-- folder). (Review of 1.5.9) Every invite of his counts, however it went: the popup's Ctrl+C, typed
-- by hand, the game's menu, the gamepad UI (where no chat box opens), Olympus's own invite where the
-- game takes it, a /reload before his answer. He is kept DECLINE_DAYS days in this realm group's
-- storage, DECLINE_MAX at most (the oldest out), by a hash of his name, never the name (DeclineKey):
-- the scan leaves him out, his popups close, a reply of his pops up nothing, he is not offered to
-- other members, and a sighting of him another member passes is not taken here. His own JOIN
-- (whispered, sent by his Olympus, or passed on by another member) clears it (ClearDeclined).
Recruit.DECLINE_DAYS, Recruit.DECLINE_MAX = 7, 200
local declinedHere, declinePatterns = {}, nil
local DECLINE_WIRE_WINDOW, DECLINE_WIRE_LIMIT = 120, 20
local sentDeclines, declineSenders = {}, {}

local function SharedDeclinedList(create)
	if type(ns.rdb) ~= "table" or not ns.IsMember() then return end
	local guild = WhisperGuild()
	if ns.IsSecret(guild) or type(guild) ~= "string" or guild == "" then return end
	local groups = ns.rdb.recruitDeclinedGuilds
	if type(groups) ~= "table" then
		if not create then return end
		groups = {}
		ns.rdb.recruitDeclinedGuilds = groups
	end
	local list = groups[guild]
	if type(list) ~= "table" then
		if not create then return end
		list = {}
		groups[guild] = list
	end
	return list, guild
end

-- A player's key in that list: a 32-bit hash (8 hex digits) of his folded name as the census knows
-- him (on WoW: Forever his name alone, the same on every sub-realm of his family). A collision only
-- leaves one more player out for a few days.
local function DeclineKey(name)
	if type(name) ~= "string" or name == "" or ns.IsSecret(name) then return nil end
	local who = ns.FullName(ns.Normal(name))
	if type(who) ~= "string" or who == "" then return nil end
	local folded, h = ns.Fold(ns.splitNames and ns.ShortName(who) or who), 5381
	for i = 1, #folded do h = (h * 33 + folded:byte(i)) % 4294967296 end
	return ("%04x%04x"):format(math.floor(h / 65536), h % 65536)
end
Recruit.DeclineKey = DeclineKey

local function DeclinedList(create)
	if type(ns.rdb) ~= "table" then return nil end
	local list = ns.rdb.recruitDeclined
	if type(list) ~= "table" then
		if not create then return nil end
		list = {}
		ns.rdb.recruitDeclined = list
	end
	return list
end

local function KeepDeclined(list, now)
	local count = 0
	for key, t in pairs(list) do
		if type(key) ~= "string" or type(t) ~= "number" or now - t >= Recruit.DECLINE_DAYS * 86400 then list[key] = nil
		else count = count + 1 end
	end
	while count > Recruit.DECLINE_MAX do
		local oldest, at
		for key, t in pairs(list) do if not at or t < at then oldest, at = key, t end end
		list[oldest] = nil
		count = count - 1
	end
end

-- Whether `name` declined this client's invite less than DECLINE_DAYS days ago. (Asked of every
-- player the scan sees: with nobody declined, no name is looked at.)
function Recruit.Declined(name)
	local list = DeclinedList()
	if next(declinedHere) == nil and (not list or next(list) == nil) then return false end
	local key = DeclineKey(name)
	if not key then return false end
	local t = declinedHere[key] or (list and list[key])
	if type(t) ~= "number" then return false end
	if ns.Now() - t < Recruit.DECLINE_DAYS * 86400 then return true end
	declinedHere[key] = nil
	if list then list[key] = nil end
	return false
end

-- The guild's decline reports only suppress unsolicited recruitment.
function Recruit.ScanDeclined(name)
	if Recruit.Declined(name) then return true end
	local list = SharedDeclinedList()
	local key = list and DeclineKey(name)
	local at = key and list[key]
	if type(at) ~= "number" then return false end
	local age = ns.Now() - at
	if age >= 0 and age < Recruit.DECLINE_DAYS * 86400 then return true end
	list[key] = nil
	return false
end

-- His own JOIN (whispered, sent by his Olympus, or passed on by another member) after a decline is
-- his choice to come back: it goes through, and the decline is forgotten.
local function ClearDeclined(name)
	local key = DeclineKey(name)
	local list = DeclinedList()
	if not key or not (declinedHere[key] or (list and list[key])) then return end
	declinedHere[key] = nil
	if list then list[key] = nil end
	if Recruit.Handoff and Recruit.Handoff.Log then Recruit.Handoff.Log("UNDECLINED", Recruit.Handoff.Tag(Key(name))) end
end

-- His popups still on screen (an invite command whose paste was not seen, his whisper review, his
-- reply): closed, as nothing in them works for him any more and they hold the next ones back.
local DECLINE_DIALOGS = { "OLYMPUS_RECRUIT_INVITE_DRAFT", "OLYMPUS_RECRUIT_OUTREACH", "OLYMPUS_RECRUIT_REPLY", "OLYMPUS_RECRUIT_NETOFF" }
local function CloseDeclinedPopups(key, scansOnly)
	local D = ns.Dialog
	if not D or D.missing or not D.Find then return end
	for _, which in ipairs(DECLINE_DIALOGS) do
		local f = D.Find(which)
		local data = f and f.data
		local item = type(data) == "table" and (data.candidate or data.req or (data.name and data)) or nil
		local name = type(item) == "table" and (item.scanned and item.full or item.name) or nil
		if name and (not scansOnly or item.scanned or item.sighting) and DeclineKey(name) == key then
			f:Hide()
		end
	end
end

local function ShareDecline(key, now)
	local guild = WhisperGuild()
	if ns.IsSecret(guild) or type(guild) ~= "string" or guild == "" then return end
	local function CanSend()
		local current = WhisperGuild()
		return not ns.IsSecret(current) and current == guild and not ns.QuietPresence() and Recruit.CanInvite()
	end
	if not CanSend() then return end
	for i = #sentDeclines, 1, -1 do
		if now - sentDeclines[i] >= 60 then table.remove(sentDeclines, i) end
	end
	if #sentDeclines >= DECLINE_WIRE_LIMIT then return end
	local word = ("JD~1~%s~%d~%s"):format(Field(guild), now, key)
	if ns.Comm.Send("GUILD", word, nil, false, false, nil, { guard = CanSend }) then
		sentDeclines[#sentDeclines + 1] = now
	end
end

-- The game gives the actual refusal only to the inviter. Treat a guildmate's report as a hint to
-- stop showing cold invites. It cannot discard a recruit's own request, or affect another guild.
local function OnSharedDecline(dist, sender, word)
	if dist ~= "GUILD" or not ns.IsMember() or type(sender) ~= "string" or type(word) ~= "string"
		or ns.IsSecret(sender, word) then return false end
	local peer = ns.Fold(Key(sender))
	if peer == ns.Fold(ns.me) then return false end
	local roster = ns.Roster.Fresh()
	if not roster or ns.Roster.RankOf(sender) == nil then return false end
	local guild, at, key = word:match("^JD~1~([^~]+)~(%d+)~([0-9a-f]+)$")
	local own = WhisperGuild()
	if ns.IsSecret(own) or type(own) ~= "string" or guild ~= Field(own) or not key or #key ~= 8 then return false end
	local now = ns.Now()
	at = tonumber(at)
	if not at or at < now - DECLINE_WIRE_WINDOW or at > now then return false end
	for peer, window in pairs(declineSenders) do
		if now - window.at >= 60 then declineSenders[peer] = nil end
	end
	local window = declineSenders[peer]
	if not window then window = { at = now, n = 0 }; declineSenders[peer] = window end
	if window.n >= DECLINE_WIRE_LIMIT then return false end
	window.n = window.n + 1

	local list = SharedDeclinedList(true)
	local previous = list and list[key]
	if not list or (type(previous) == "number" and now - previous < Recruit.DECLINE_DAYS * 86400) then
		return false
	end
	list[key] = at
	KeepDeclined(list, now)
	for i = #Recruit.requests, 1, -1 do
		local req = Recruit.requests[i]
		if req.sighting and DeclineKey(req.name) == key then table.remove(Recruit.requests, i) end
	end
	if Recruit.Candidates and Recruit.Candidates.DropDeclined then Recruit.Candidates.DropDeclined() end
	CloseDeclinedPopups(key, true)
	ns.Fire("DATA_CHANGED")
	return true
end
ns.Comm.Handle("JD", OnSharedDecline)

-- The client's decline lines as patterns (each with its one %s, the player), built once.
local function DeclinePatterns()
	if declinePatterns then return declinePatterns end
	declinePatterns = {}
	for _, f in ipairs({ ERR_GUILD_DECLINE_S or false, ERR_GUILD_DECLINE_AUTO_S or false }) do
		if type(f) == "string" and not ns.IsSecret(f) then
			f = f:gsub("%%1%$s", "%%s")
			local _, n = f:gsub("%%s", "")
			if n == 1 then
				declinePatterns[#declinePatterns + 1] = "^" .. (f:gsub("[%^%$%(%)%%%.%[%]%*%+%-%?]", "%%%0"):gsub("%%%%s", "(.+)")) .. "$"
			end
		end
	end
	return declinePatterns
end

-- A system line (CHAT_MSG_SYSTEM). The game's word that a player declined this character's guild
-- invite: his JOIN and his scan row go, his popups close, and he is remembered as declined.
function Recruit.OnSystemLine(text)
	if type(text) ~= "string" or ns.IsSecret(text) then return false end
	local name
	for _, pattern in ipairs(DeclinePatterns()) do
		name = text:match(pattern)
		if name then break end
	end
	if not name then return false end
	name = name:match("|Hplayer:([^:|]+)") or name -- (a name the game links)
	local key = DeclineKey(name)
	if not key then return false end
	local now = ns.Now()
	declinedHere[key] = now
	local list = DeclinedList(true)
	if list then
		list[key] = now
		KeepDeclined(list, now)
	end
	local H = Recruit.Handoff
	for i = #Recruit.requests, 1, -1 do
		local req = Recruit.requests[i]
		if DeclineKey(req.name) == key and not (H and H.State(req)) then table.remove(Recruit.requests, i) end
	end
	-- (Review of 1.5.9) With his request gone, his own JOIN may come again at once (a misclicked
	-- decline): the 10-minute repeat block (REQUEST_EACH) goes with it.
	for who in pairs(requestAt) do
		if DeclineKey(who) == key then requestAt[who] = nil end
	end
	if Recruit.Candidates and Recruit.Candidates.DropDeclined then Recruit.Candidates.DropDeclined() end
	CloseDeclinedPopups(key)
	if H and H.Log then H.Log("DECLINED", H.Tag(name)) end
	-- (Said while recruiting: the line is about what Olympus offers him.)
	if Recruiting() then ns.Print(L.RECRUIT_DECLINED:format(ns.DisplayName(name) or name)) end
	ShareDecline(key, now)
	ns.Fire("DATA_CHANGED")
	return true
end

-- `viaWhisper`: in the recruiting queue (Church > Invites), not the Census. `joinScreen`: sent from
-- the Join Olympus screen (a J3), in either one. `handed` (1.6.0): passed on by another member, whose
-- line `text` is (Recruit.TakeHandoff).
local function AddRequest(sender, own, level, class, text, viaWhisper, joinScreen, sighting, handed)
	if ns.Roster.RankOf(sender) then return false end -- one of us already
	-- (1.5.9) A player who declined this client's invite: only his own JOIN, which clears that first,
	-- comes in; a reply to our whisper does not.
	if Recruit.Declined(sender) then return false end
	local now = ns.Now()
	Prune(now)
	if requestAt[sender] then return false end
	requestAt[sender] = now
	for i, r in ipairs(Recruit.requests) do
		if r.name == sender then table.remove(Recruit.requests, i) break end
	end
	if #Recruit.requests >= Recruit.REQUESTS_MAX then
		for i, older in ipairs(Recruit.requests) do
			local state = Recruit.Handoff and Recruit.Handoff.State(older)
			if state ~= "offered" and state ~= "assigning" and not Recruit.HandoffPromptOpen(older) then
				table.remove(Recruit.requests, i)
				break
			end
		end
		if #Recruit.requests >= Recruit.REQUESTS_MAX then return false end
	end
	level = tonumber(level)
	local req = { name = sender, guild = own, level = level and level >= 1 and level <= 100 and level or nil,
		class = class and class ~= "" and #class <= 12 and class or nil, t = now, text = text, viaWhisper = viaWhisper,
		joinScreen = joinScreen, sighting = sighting or nil }
	Recruit.requests[#Recruit.requests + 1] = req
	-- Officers using The Watch are notified, but the request is never rejected automatically.
	-- A related character counts only when Alts.lua already holds its two-sided confirmation.
	-- (1.5.9) A Join screen request is, as it always was, in the recruiting queue too.
	if (not viaWhisper or joinScreen) and ns.Watch and ns.Watch.EntryAttempt then
		ns.SafeCall("watch entry attempt", ns.Watch.EntryAttempt, sender)
	end
	-- One chat line, REQUEST_LINES a minute at most (the rest wait in the Census).
	for i = #lineTimes, 1, -1 do
		if now - lineTimes[i] >= 60 then table.remove(lineTimes, i) end
	end
	if #lineTimes < Recruit.REQUEST_LINES then
		lineTimes[#lineTimes + 1] = now
		local className = req.class and LOCALIZED_CLASS_NAMES_MALE and LOCALIZED_CLASS_NAMES_MALE[req.class] or ""
		local who = ns.DisplayName(sender) or sender
		local line
		if not viaWhisper then line = L.JOIN_ASKED:format(who, req.level or 0, className, own)
		elseif joinScreen then line = L.JOIN_ASKED_INVITES:format(who, req.level or 0, className, own)
		-- (1.6.0: a claimed JOIN said "sent a recruiting reply... Open Invites", while his command opens.
		-- With Incoming JOIN set to Queue only no command opens by itself, a claimed player's either: his
		-- line says where to invite him, as 1.5.9's did.)
		elseif sighting or handed then
			line = ("%s: %s"):format(who, text)
			if handed and QueueOnly() then line = line .. " " .. L.RECRUIT_HANDOFF_IN_QUEUE end
		else line = L.RECRUIT_WHISPER_ASKED:format(who, own) end
		ns.Print(line)
	end
	if not viaWhisper or joinScreen then ns.Log("recruit: %s asks to join %s", sender, own) end
	ns.Fire("DATA_CHANGED")
	return true, req
end
-- The game's ignore list holds back a player's whispers, not his addon messages (Board.lua and
-- Channels.lua drop an ignored sender's posts the same way).
local function Ignored(sender)
	local api = C_FriendList and C_FriendList.IsIgnored
	if not api then return false end
	local ok, res = pcall(api, ns.DisplayName(sender))
	return ok and res == true
end

-- (1.5.9, the author's ask, 11-12, about the Join screen's request: "podia aparecer o pop-up também
-- para dar Ctrl-C, Ctrl-V e Enter, que nem outro fluxo") At a member whose recruiting is on, a J3
-- is a JOIN to his guild: the same invite popup on its own, the minute's invites, the handoffs to
-- other members and the recruiting log. With recruiting off it is the Census row it always was.
-- A J3 from a player this member ignores is dropped in either case: his whisper never came in, so
-- no JOIN of his could open the popup, and his clicks on Send must not either.
function Recruit.OnJoinRequest(dist, sender, text)
	if dist ~= "WHISPER" or not ns.IsMember() then return false end
	local guild, level, class = tostring(text):match("^J3~([^~]+)~(%d+)~(%u*)$")
	local own = GetGuildInfo("player")
	if not guild or not own or guild:lower() ~= own:lower() then return false end
	local queue = Recruiting() and NameForCommand(sender) ~= nil
	if Ignored(sender) then
		if queue and Recruit.Handoff then Recruit.Handoff.Log("JOINDROP", Recruit.Handoff.Tag(sender) .. " ignored") end
		return false
	end
	-- (1.5.9) His own JOIN: he comes back by his own choice (an ignored player's, dropped above, changes nothing).
	ClearDeclined(sender)
	local w = whispers[sender]
	local said = w and ns.Now() - w.t <= 120 and w.text or nil
	if not queue then
		return (AddRequest(sender, own, level, class, said, nil, true))
	end
	said = type(said) == "string" and ns.Codec.SanitizeChat(ns.Cut(said, 180)) or ""
	local accepted, req = AddRequest(sender, own, level, class, said ~= "" and said or nil, true, true)
	if Recruit.Handoff then
		Recruit.Handoff.Log(accepted and "JOIN" or "JOINDROP", Recruit.Handoff.Tag(sender) .. " join screen")
	end
	if accepted then
		req.handoffIntent = "guild"
		PromptReply()
	end
	return accepted
end
ns.Comm.Handle("J3", Recruit.OnJoinRequest)

local function CanInvite()
	local allowed = type(CanGuildInvite) == "function" and CanGuildInvite()
	return not ns.IsSecret(allowed) and allowed and true or false
end
Recruit.CanInvite = CanInvite

-- A warning may wait while ranks, guild membership or the request change. Only a current
-- request for this guild can reach the native invitation, and only from the officer's click.
local function CurrentRequest(req, allowHandoff)
	if type(req) ~= "table" or type(req.name) ~= "string" or req.name == "" or not CanInvite() or not ns.IsMember() then return false end
	if req.guild ~= GetGuildInfo("player") or ns.Roster.RankOf(req.name) ~= nil then return false end
	if req.viaWhisper and (not Recruiting() or ns.ChatLocked()) then return false end
	if req.overflowFrom and (GuildFull() or not Recruit.Handoff or not Recruit.Handoff.OverflowAllowed(req.overflowFrom, req.guild, true)) then return false end
	if not allowHandoff and Recruit.Handoff and Recruit.Handoff.State(req) then return false end
	Prune(ns.Now())
	for _, pending in ipairs(Recruit.requests) do if pending == req then return true end end
	return false
end

-- A public recruit call-out carries only the exact validated command name. Decode it again at
-- the native click boundary and require its reconstructed label; no local request, claim or
-- reservation exists on a recipient. This only prepares text and never sends or invokes an invite.
function Recruit.InviteLinkClick(link, text, button, frame) -- gp:chat-links
	if not ns.Gate.Allowed("chat-links") then return false end
	if ns.Secret("recruit player link", link, text, button) then return false end
	if type(link) ~= "string" or type(text) ~= "string" then return false end
	local Codec = ns.Codec
	local name = type(Codec) == "table" and type(Codec.RecruitLinkName) == "function"
		and Codec.RecruitLinkName(link) or nil
	local canonical = name and type(Codec.RecruitLink) == "function"
		and Codec.RecruitLink(name) or nil
	if not canonical or text ~= canonical or button ~= "LeftButton"
		or (IsShiftKeyDown and IsShiftKeyDown()) then return false end
	if NameForCommand(name) ~= name or not CanInvite() or not ns.IsMember() then return false end
	if ns.ChatLocked() or (InCombatLockdown and InCombatLockdown()) then return false end
	local C = ns.Channels
	if type(C) ~= "table" or type(C.OpenLinkChat) ~= "function" then return false end
	return C.OpenLinkChat("/ginvite " .. name, frame) == true
end

-- `blocked`: the officer said the game refused the invite he pasted, so a prepared one counts.
function Recruit.HandoffSource(req, blocked)
	return type(req) == "table" and req.viaWhisper and req.handoffIntent ~= nil and (blocked or not req.invitePrepared)
		and CurrentRequest(req, true)
end

function Recruit.HandoffPromptOpen(req)
	local D = ns.Dialog
	if not D or D.missing or not D.Find then return false end
	if D.Find("OLYMPUS_RECRUIT_REPLY", req) then return true end
	local copy = D.Find("OLYMPUS_RECRUIT_INVITE_DRAFT")
	if copy and copy.data and copy.data.req == req then return true end
	local warning = D.Find("OLYMPUS_RECRUIT_NETOFF")
	return (warning and warning.data and warning.data.req == req) or false
end

-- `passedOnly` (1.5.9): the automatic offers are off, and only what the officer passed goes.
function Recruit.OverflowRequest(skip, passedOnly)
	Prune(ns.Now())
	local waiting, candidate = 0, nil
	for _, req in ipairs(Recruit.requests) do
		if not Recruit.Handoff.State(req) and Recruit.HandoffSource(req) and not (skip and skip(req)) then
			-- The officer asked to pass this one on: it goes first, once its own popup is closed.
			if req.passWanted and not Recruit.HandoffPromptOpen(req) then return req end
			waiting = waiting + 1
			if waiting > 1 and not candidate and not Recruit.HandoffPromptOpen(req) then candidate = req end
		end
	end
	if waiting >= 3 and not passedOnly then return candidate end
end

-- The applicant's JOIN reached another officer first. Here it opens the same copy command a
-- JOIN whispered to us opens (no Prepare step), and it is never offered onward (no intent).
-- (1.5.9) `sighting`: a scanned player the member saw, not a JOIN (the offer's id says so; a 1.5.8
-- member's offer reads as a JOIN).
function Recruit.TakeHandoff(name, officer, sighting, overflowFrom)
	if not Recruiting() or not CanInvite() or not NameForCommand(name) then return false end
	if overflowFrom and not (Recruit.Handoff and Recruit.Handoff.OverflowAllowed(overflowFrom, recruitingGuild)) then return false end
	if sighting and Recruit.ScanDeclined(name) then
		if Recruit.Handoff then Recruit.Handoff.Log("DECLINED", Recruit.Handoff.Tag(name) .. " handoff not taken") end
		return false
	end
	if not sighting and Recruit.Declined(name) then ClearDeclined(name) end
	local copy = sighting and L.RECRUIT_HANDOFF_RECEIVED_SCAN or L.RECRUIT_HANDOFF_RECEIVED
	local shown = copy:format(ns.DisplayName(officer) or officer)
	local accepted, req = AddRequest(name, recruitingGuild, nil, nil, shown, true, nil, sighting, true)
	if not accepted then return false end
	req.handedIn, req.handedBy, req.overflowFrom = true, officer, overflowFrom
	-- Only a player who asked to join can earn referral credit for the member who passed the request.
	local ranking = ns.RecruitRanking
	if not sighting and ranking and ranking.HandedIn then
		ns.SafeCall("recruit ranking source", ranking.HandedIn, name, officer)
	end
	PromptReply()
	return true
end

local function SameWarning(data, req, word)
	return type(data) == "table" and data.req == req and data.name == req.name and data.guild == req.guild
		and data.on == word.name and data.at == word.at and data.by == word.by and data.reason == word.reason
end

-- Whisper requests still waiting for this officer besides `req` (the count on its popup).
local function WaitingAfter(req)
	local n = 0
	for _, pending in ipairs(Recruit.requests) do
		if pending ~= req and pending.viaWhisper and not pending.invitePrepared and not pending.passWanted
			and not (Recruit.Handoff and Recruit.Handoff.State(pending)) and CurrentRequest(pending) then n = n + 1 end
	end
	return n
end

-- (1.5.8) Forever lets a player send INVITES_PER_MINUTE guild invites a minute. The invite
-- commands this player took to chat (OpenInviteChat) in the last minute count against it. At the
-- limit a new JOIN can go to other members when the automatic offers are on. Scans wait
-- in the local queue or can be passed by hand.
Recruit.INVITES_PER_MINUTE = 10
local invitesTaken = {}
-- (Review of 1.5.9) When this player last took an invite command to chat: the recruiting ranking for
-- everyone reads the guild's log a while after it, for his own report of the join (RecruitRanking.ReadWanted).
-- (Review of the 1.5.9 release) With the gamepad UI, where no chat box opens, when an invite popup showed.
local lastInviteAt
function Recruit.LastInviteAt() return lastInviteAt end
function Recruit.AtInviteLimit()
	local now = ns.Now()
	for i = #invitesTaken, 1, -1 do
		if now - invitesTaken[i] >= 60 then table.remove(invitesTaken, i) end
	end
	return #invitesTaken >= Recruit.INVITES_PER_MINUTE
end

-- Seconds until the oldest command still counted leaves the minute (call after AtInviteLimit).
local function InviteLimitWait()
	local first = invitesTaken[#invitesTaken - Recruit.INVITES_PER_MINUTE + 1]
	return first and math.max(1, math.ceil(60 - (ns.Now() - first))) or 1
end

-- (1.5.8, review) A JOIN or scanned player the limit sent to the other members (not one he passed
-- himself) comes back to his own popups once the limit clears, or at once when the automatic
-- offers are off, unless a member's claim is under way. Returns whether a JOIN came back and
-- whether one is still held.
local function ReleaseLimited()
	local H = Recruit.Handoff
	if not H then return false, false end
	local free = not (H.AutoOn() and Recruit.AtInviteLimit())
	local back, held = false, false
	local function Each(item)
		if not item.limitPassed then return false end
		local state = H.State(item)
		if state == nil and free then
			item.passWanted, item.limitPassed = nil, nil
			return true
		end
		if state == nil or state == "offered" then held = true else item.limitPassed = nil end
		return false
	end
	for _, req in ipairs(Recruit.requests) do if Each(req) then back = true end end
	if Recruit.Candidates and Recruit.Candidates.EachRow then Recruit.Candidates.EachRow(Each) end
	return back, held
end

function Recruit.ReleaseLimited()
	if ReleaseLimited() then PromptReply() end
end

local function InviteDraftText(name, req, item, automatic)
	local text = L.RECRUIT_WHISPER_INVITE_COPY:format(name)
	if automatic then text = L.RECRUIT_INVITE_SELECT_COMMAND .. " " .. text end
	if req and req.sighting then text = req.text .. "\n\n" .. text end
	local waiting = req and WaitingAfter(req) or 0
	if waiting > 0 then text = text .. "\n\n" .. L.RECRUIT_HANDOFF_MORE:format(waiting) end
	if Recruit.AtInviteLimit() then
		local pass = Recruit.Handoff and Recruit.Handoff.CanPass(item or req)
		text = text .. "\n\n" .. (pass and L.RECRUIT_INVITE_LIMIT_PASS or L.RECRUIT_INVITE_LIMIT):format(Recruit.INVITES_PER_MINUTE)
	end
	return text
end

function Recruit.FederationInviteAllowed(name, guild, tell)
	local fugitives = ns.FederationFugitives
	if not fugitives or not fugitives.IsListed(name, guild) then return true end
	if tell then ns.Print(L.FEDERATION_INVITE_REFUSED) end
	return false
end

local function AcceptRequest(req, confirmed, automatic)
	if not CurrentRequest(req) then return false end
	if confirmed and (confirmed.name ~= req.name or confirmed.guild ~= req.guild) then return false end
	if not Recruit.FederationInviteAllowed(req.name, req.guild, not automatic) then return false end
	local prepare = req.viaWhisper or ns.OnForever()
	local invite
	if not prepare then
		invite = (C_GuildInfo and C_GuildInfo.Invite) or GuildInvite -- gp:roster-actions
		if type(invite) ~= "function" then return false end
	end
	local M = ns.Moderation
	local word = M and M.Hidden and M.Hidden(req.name)
	if word and not SameWarning(confirmed, req, word) then
		if not ns.Dialog or ns.Dialog.missing then ns.Print(L.RESTART_NEEDED) return false end
		local data = { req = req, name = req.name, guild = req.guild,
			on = word.name, at = word.at, by = word.by, reason = word.reason }
		-- Keep this contextual choice in Olympus's own window in either input mode. The existing
		-- moderation formatter also preserves the King's stream privacy for free-text reasons.
		-- (1.6.0) `automatic`: it opened by itself in the invite command's place (its Pause and Turn off).
		data.automatic = automatic
		ns.Dialog.Show("OLYMPUS_RECRUIT_NETOFF", L.JOIN_NETOFF_PROMPT:format(ns.DisplayName(req.name) or req.name,
			M.When(word), M.ReasonShown(word)), nil, data)
		return "warning"
	end
	if prepare then
		local to = NameForCommand(req.name)
		if not to then return false end
		if not ns.Dialog or ns.Dialog.missing then ns.Print(L.RESTART_NEEDED) return false end
		-- The officer copies and pastes the command. Forever blocks addon-prefilled invites.
		local draft = ns.Dialog.Show("OLYMPUS_RECRUIT_INVITE_DRAFT", InviteDraftText(to, req, nil, automatic), nil,
			{ req = req, automatic = automatic })
		if draft and not automatic then req.invitePrepared = true end
		if draft and Recruit.Handoff then Recruit.Handoff.LogItem("POPUP", req, automatic and "auto" or "click") end
		return draft ~= nil
	end
	invite(ns.TellName(req.name))
	ns.Print(L.JOIN_INVITED:format(ns.DisplayName(req.name) or req.name, req.guild))
	Drop(req)
	return true
end

-- An officer's yes: a current individual net-off word first asks for an explicit choice. It
-- never declines a guild request, changes a block/ignore list or takes a native invite back.
function Recruit.Accept(req) return AcceptRequest(req) == true end

StaticPopupDialogs["OLYMPUS_RECRUIT_NETOFF"] = {
	text = "%s",
	button1 = L.JOIN_NETOFF_INVITE,
	button2 = L.JOIN_NETOFF_CANCEL,
	OnAccept = function(_, data)
		if type(data) ~= "table" then return end
		-- A changed word presents its new context and keeps the question open for another click.
		return AcceptRequest(data.req, data) == "warning"
	end,
	more = function(_, data)
		if type(data) == "table" and data.automatic then return Recruit.StopRow(InviteKind(data)) end
	end,
	timeout = 0,
	whileDead = true,
	hideOnEscape = true,
	preferredIndex = 3,
}

function Recruit.CopyCandidateInvite(candidate, automatic)
	if not Recruit.Candidates.Check(candidate) or not ns.Dialog or ns.Dialog.missing then return false end
	if not Recruit.FederationInviteAllowed(candidate.full, GetGuildInfo("player"), not automatic) then return false end
	if Recruit.Handoff and Recruit.Handoff.State(candidate) then return false end
	if ns.Dialog.Find("OLYMPUS_RECRUIT_INVITE_DRAFT") then return false end
	local shown = ns.Dialog.Show("OLYMPUS_RECRUIT_INVITE_DRAFT", InviteDraftText(candidate.name, nil, candidate, automatic), nil,
		{ candidate = candidate, automatic = automatic }) ~= nil
	if shown and Recruit.Handoff then Recruit.Handoff.LogItem("POPUP", candidate, automatic and "auto" or "click") end
	return shown
end

-- A scanned player's own popup (his invite draft or whisper review) is on screen.
function Recruit.CandidatePromptOpen(row)
	local D = ns.Dialog
	if not D or D.missing or not D.Find then return false end
	for _, which in ipairs({ "OLYMPUS_RECRUIT_INVITE_DRAFT", "OLYMPUS_RECRUIT_OUTREACH" }) do
		local f = D.Find(which)
		if f and type(f.data) == "table" and f.data.candidate == row then return true end
	end
	return false
end

-- (1.5.8, the author's ask: "deveria fechar só no Ctrl-V") After Ctrl+C the popup stays up until
-- the command is pasted into the game's chat box: a look at the open chat box's text each frame
-- (read only, ACTIVE_CHAT_EDIT_BOX, nil while chat is closed) closes it then. A chat box closed
-- without the command leaves the popup up for another Ctrl+C. (Review of 1.5.8: each frame, so a
-- paste and Enter on the next frames are still seen; 30 s, or up to 2 minutes while chat stays open.)
local PASTE_STEP, PASTE_WINDOW, PASTE_OPEN = 0.01, 30, 120
local function InviteCommand(data)
	if type(data) ~= "table" then return nil end
	local target = data.candidate and data.candidate.full or data.req and data.req.name
	if not Recruit.FederationInviteAllowed(target, GetGuildInfo("player"), false) then return nil end
	local name = data.candidate and data.candidate.name or data.req and NameForCommand(data.req.name)
	return name and ("/ginvite " .. name) or nil
end

-- Returns whether the open chat box holds the command, and whether a chat box is open at all.
local function PastedInvite(command) -- gp:chat-box
	if not ns.Gate.Allowed("chat-box") then return false, false end
	local box = ACTIVE_CHAT_EDIT_BOX -- gp:chat-box
	if type(box) ~= "table" or type(box.GetText) ~= "function" then return false, false end
	local ok, text = pcall(box.GetText, box)
	if not ok or type(text) ~= "string" then return false, true end
	return text:match("^%s*(.-)%s*$"):lower() == command:lower(), true
end

local function WatchPaste(draft, data)
	local command = InviteCommand(data)
	if not command then return end
	local token, start = {}, GetTime()
	draft.pasteWatch = token
	local function Look()
		if draft.pasteWatch ~= token or draft.data ~= data or not draft:IsShown() then return end
		local pasted, open = PastedInvite(command)
		if pasted then
			draft.pasteWatch = nil
			draft:Hide()
			return
		end
		local waited = GetTime() - start
		if waited < PASTE_WINDOW or (open and waited < PASTE_OPEN) then ns.After(PASTE_STEP, "invite paste", Look)
		else draft.pasteWatch = nil end
	end
	ns.After(PASTE_STEP, "invite paste", Look)
end
Recruit.PASTE_STEP = PASTE_STEP

local function OpenInviteChat(draft, data) -- gp:chat-box
	if not ns.Gate.Allowed("chat-box") then return end
	if ns.ChatLocked() or (InCombatLockdown and InCombatLockdown()) then return end
	if type(data) ~= "table" then return end
	local req = data.req
	if data.candidate then
		if not Recruit.Candidates.Check(data.candidate) then return end
	elseif not CurrentRequest(req) then return end
	if not InviteCommand(data) then return end
	local util = ChatFrameUtil
	local open = type(util) == "table" and type(util.OpenChat) == "function" and util.OpenChat or ChatFrame_OpenChat
	if type(open) ~= "function" then return end
	ns.Gate.Used("chat-box")
	if pcall(open, "", DEFAULT_CHAT_FRAME) then -- gp:chat-box
		if req then req.invitePrepared = true end
		if data.candidate then data.candidate.invitePrepared = true end
		-- (Counted once a popup: a second Ctrl+C after closing chat is the same command.)
		if not data.taken then
			data.taken = true
			invitesTaken[#invitesTaken + 1] = ns.Now()
			lastInviteAt = ns.Now()
			local H = Recruit.Handoff
			if H and H.LogItem then
				-- (The minute's own count: a popup can stay open past it.)
				local taken = Recruit.InvitesTaken()
				H.LogItem("TOCHAT", req or data.candidate, ("%d/%d"):format(taken, Recruit.INVITES_PER_MINUTE))
				if taken == Recruit.INVITES_PER_MINUTE then H.Log("LIMIT", ("%d invites in a minute"):format(taken)) end
			end
		end
		WatchPaste(draft, data)
		-- (1.5.8) A scanned player's: few left, this key or click sends the scan's next /who.
		if data.candidate and Recruit.Candidates.TopUp then Recruit.Candidates.TopUp() end
	end
end

-- The call-out button is distinct from handoff/pass. It publishes no state: its only source is
-- the same current JOIN or revalidated scan row already behind this invite draft.
local function RecruitCalloutName(data)
	if type(data) ~= "table" then return nil end
	if data.candidate then
		if not Recruit.Candidates.Check(data.candidate) then return nil end
		return NameForCommand(data.candidate.name)
	end
	if data.req and CurrentRequest(data.req, true) then return NameForCommand(data.req.name) end
end

local function PostRecruitCallout(_, data)
	local name = RecruitCalloutName(data)
	local Codec, C = ns.Codec, ns.Channels
	local link = name and type(Codec) == "table" and type(Codec.RecruitLink) == "function"
		and Codec.RecruitLink(name) or nil
	if not link or type(C) ~= "table" or type(C.Send) ~= "function" then return false end
	return C.Send("A", L.RECRUIT_CALLOUT_TEXT:format(link)) == true
end

local function InviteDraftMore(_, data)
	if type(data) ~= "table" then return nil end
	local rows = data.automatic and Recruit.StopRow(InviteKind(data)) or {}
	rows[#rows + 1] = { label = L.RECRUIT_CALLOUT_BUTTON, onClick = PostRecruitCallout }
	return rows
end

StaticPopupDialogs["OLYMPUS_RECRUIT_INVITE_DRAFT"] = {
	text = "%s",
	button1 = L.RECRUIT_WHISPER_CLOSE,
	-- Before the command reaches chat, a JOIN (and the ones waiting behind it) or a scanned player
	-- can go to the other members who accept handoffs. Not OnCancel: Escape and replacement pass nothing.
	button2 = L.RECRUIT_HANDOFF_PASS,
	button2Shown = function(_, data)
		local item = type(data) == "table" and (data.req or data.candidate) or nil
		return item ~= nil and Recruit.Handoff ~= nil and Recruit.Handoff.CanPass(item)
	end,
	OnButton2 = function(_, data)
		local item = type(data) == "table" and (data.req or data.candidate) or nil
		if item and Recruit.Handoff then Recruit.Handoff.Pass(item, data.req ~= nil) end
	end,
	-- (1.5.8, the author's ask) Only a scanned player's popup offers to whisper him first: his
	-- whisper review opens instead, and this popup comes back for him when it closes.
	button3 = L.RECRUIT_CANDIDATE_WHISPER_FIRST,
	button3Shown = function(_, data)
		local candidate = type(data) == "table" and data.candidate or nil
		return candidate ~= nil and Recruit.CanWhisperCandidate(candidate)
	end,
	OnAlt = function(_, data)
		local candidate = type(data) == "table" and data.candidate or nil
		if not candidate then return end
		candidate.inviteAfterWhisper = true
		if Recruit.PromptCandidateWhisper(candidate) then candidate.whisperPrompted = true
		else candidate.inviteAfterWhisper = nil end
	end,
	extra = { label = L.RECRUIT_WHISPER_INVITE_CHAT, onClick = OpenInviteChat },
	-- A deliberate public call-out; automatic drafts retain Pause and Turn off before it.
	more = InviteDraftMore,
	hasEditBox = true,
	editBoxWidth = 360,
	OnShow = function(f, data)
		local box = f.editBox
		-- Only a JOIN request or a scanned candidate carries a name; anything else shows no command.
		local candidate = type(data) == "table" and data.candidate or nil
		local req = type(data) == "table" and data.req or nil
		local name = candidate and candidate.name or req and NameForCommand(req.name)
		if not name then box:SetText("") return end
		-- (Review of the 1.5.9 release) Where no chat box opens (the gamepad UI: Open game chat and its
		-- Ctrl+C do nothing there), the popup itself starts the ranking's own read of the log for him
		-- (Recruit.LastInviteAt): he invites from the game's own menu, and his report of the join came only
		-- when his client won the guild's draw.
		if not ns.Gate.Allowed("chat-box") then lastInviteAt = ns.Now() end
		local command = "/ginvite " .. name
		box:SetText(command)
		box:SetScript("OnTextChanged", function(self, userInput)
			if userInput and self:GetText() ~= command then
				self:SetText(command)
				self:HighlightText()
			end
		end)
		box:SetScript("OnEditFocusGained", function(self) self:HighlightText() end)
		if not data.automatic and ns.Focus(box) then box:HighlightText() end
		-- Let the game's edit box copy first. Remember Ctrl at key-down because the
		-- player can release it before C. The only handoff is opening empty chat.
		local copying
		box:SetScript("OnKeyDown", function(self, key)
			if key == "C" then copying = self:HasFocus() and IsControlKeyDown() end
		end)
		box:SetScript("OnKeyUp", function(self, key)
			if key ~= "C" then return end
			local handoff = copying
			copying = nil
			if handoff and self:HasFocus() then OpenInviteChat(f, data) end
		end)
		box:SetScript("OnEditFocusLost", function() copying = nil end)
	end,
	OnHide = function(f)
		f.pasteWatch = nil
		f.editBox:SetScript("OnTextChanged", nil)
		f.editBox:SetScript("OnKeyDown", nil)
		f.editBox:SetScript("OnKeyUp", nil)
		f.editBox:SetScript("OnEditFocusGained", nil)
		f.editBox:SetScript("OnEditFocusLost", nil)
	end,
	timeout = 0,
	whileDead = true,
	hideOnEscape = true,
	preferredIndex = 3,
}

local function ReviewReply(req)
	if not req.viaWhisper or not CurrentRequest(req) or not ns.Dialog or ns.Dialog.missing then return false end
	local caption = L.RECRUIT_WHISPER_REPLY:format(ns.DisplayName(req.name) or req.name, req.guild, req.text)
	local shown = ns.Dialog.Show("OLYMPUS_RECRUIT_REPLY", caption, nil, req) ~= nil
	if shown and Recruit.Handoff then Recruit.Handoff.LogItem("POPUP", req, "reply") end
	return shown
end

local function RetryReply(delay)
	-- (1.5.8) A sooner retry replaces a later one (the invite limit's can wait up to a minute).
	local due = ns.Now() + delay
	if replyTimer and replyTimer.due <= due then return end
	local timer = { due = due }
	replyTimer = timer
	ns.After(delay, "next recruitment reply", function()
		if replyTimer ~= timer then return end
		replyTimer = nil
		PromptReply()
	end)
end

-- Offer each valid queued reply once, in order. When the player is busy, only one retry
-- waits, and only while there is a reply left to show.
PromptReply = function()
	if not Recruiting() or not CanInvite() or QueueOnly() or not ns.Dialog or ns.Dialog.missing then return end
	-- (1.6.0) Paused: they wait in Church > Invites; the pause's end looks again (EndPause).
	if Recruit.Paused() then return end
	local now, req = ns.Now(), nil
	Prune(now)
	-- (1.5.8) At the invite limit with the automatic offers on, a new JOIN goes to other members;
	-- what no member claimed comes back here once the limit clears (ReleaseLimited).
	local H = Recruit.Handoff
	if H and H.AutoOn() and Recruit.AtInviteLimit() then
		for _, pending in ipairs(Recruit.requests) do
			if pending.viaWhisper and pending.handoffIntent and not pending.popupShown and not pending.invitePrepared
				and not pending.passWanted then H.Overflow(pending) end
		end
	end
	local _, held = ReleaseLimited()
	local function Later()
		if held then RetryReply(Recruit.AtInviteLimit() and InviteLimitWait() or 10) end
	end
	-- A player who explicitly claimed a handoff can review it during the optional interval.
	-- (1.6.0) He comes first too: the member who passed him keeps him for this member alone, and his
	-- command waited behind older JOINs whose popups had not opened yet.
	local wait = Recruit.PopupWait()
	local function Unshown(pending)
		return pending.viaWhisper and not pending.popupShown and not pending.invitePrepared and not pending.passWanted
			and (not H or not (H.State(pending) or H.Taken(pending)))
	end
	for _, pending in ipairs(Recruit.requests) do
		if pending.handedIn and Unshown(pending) then req = pending; break end
	end
	if not req then
		for _, pending in ipairs(Recruit.requests) do
			if Unshown(pending) then
				req = pending
				if wait <= 0 then break end
			end
		end
	end
	if not req then return Later() end
	local gap = lastReplyPrompt and ASK_COOLDOWN - (now - lastReplyPrompt) or 0
	if not req.handedIn then gap = math.max(gap, wait) end
	if gap > 0 then return RetryReply(gap) end
	if Recruit.PopupsWait() then return RetryReply(2) end
	-- (1.6.0) A claimed player's command opens over an ad's draft or a scanned player's whisper review
	-- (RecruitHandoff's Claim question waits for both): with one of them up, 1.5.9 printed his name and
	-- opened no command, and the name was typed by hand (a Horde recruiter's report of 11-14).
	local over = false
	for _, id in ipairs({ "OLYMPUS_RECRUIT_OUTREACH", "OLYMPUS_RECRUIT_ANNOUNCEMENT", "OLYMPUS_RECRUIT_REPLY", "OLYMPUS_RECRUIT_INVITE_DRAFT",
		"OLYMPUS_RECRUIT_NETOFF", "OLYMPUS_RECRUIT_PAUSE", "OLYMPUS_RECRUIT_TURN_OFF" }) do
		if ns.Dialog.Find(id) then
			if not (req.handedIn and (id == "OLYMPUS_RECRUIT_OUTREACH" or id == "OLYMPUS_RECRUIT_ANNOUNCEMENT")) then return RetryReply(2) end
			over = true
		end
	end
	local order = {}
	for _, pending in ipairs(Recruit.requests) do if pending.handedIn then order[#order + 1] = pending end end
	if not over then
		for _, pending in ipairs(Recruit.requests) do if not pending.handedIn then order[#order + 1] = pending end end
	end
	for _, pending in ipairs(order) do
		if pending.viaWhisper and (wait <= 0 or pending.handedIn) and not pending.popupShown
			and not pending.invitePrepared and not pending.passWanted and not (H and H.Taken(pending))
			and CurrentRequest(pending) then
			local shown
			if pending.handoffIntent or pending.handedIn then shown = AcceptRequest(pending, nil, true)
			else shown = ReviewReply(pending) end
			if shown then
				pending.popupShown, lastReplyPrompt = true, now
				if not pending.handedIn then Recruit.PopupShown() end
				return RetryReply(ASK_COOLDOWN)
			end
		end
	end
	-- (The others still wait for that popup, as before: looked at again in a moment.)
	if over then return RetryReply(2) end
	Later()
end

StaticPopupDialogs["OLYMPUS_RECRUIT_REPLY"] = {
	text = "%s",
	button1 = L.RECRUIT_WHISPER_PREPARE_BUTTON,
	button2 = L.RECRUIT_WHISPER_QUEUE,
	OnAccept = function(_, req) Recruit.Accept(req) end,
	-- (1.6.0) It opens by itself alone (PromptReply): Pause and Turn off under it, its switch the JOIN pop-ups'.
	more = function() return Recruit.StopRow("joins") end,
	timeout = 0,
	whileDead = true,
	hideOnEscape = true,
	preferredIndex = 3,
}

-- Where to send one we can't take: the gates' guild while the King's gates are open, else only
-- ours (the Join screen shows who has room). Never a guild named for its free slots (Konig's
-- review of 1.1: the top "most room" guild is one two characters can fake, and this whisper goes
-- from the officer's own chat).
function Recruit.DeclineText(req)
	local own = GetGuildInfo("player")
	local gates = ns.Acts and ns.Acts.Gates and ns.Acts.Gates()
	local other = gates and gates.guild ~= own and gates.guild or nil
	if other then return L.JOIN_DECLINE_TEXT:format(own or "?", other) end
	return L.JOIN_DECLINE_TEXT_PLAIN:format(own or "?")
end

-- An officer's no: one whisper, from the click, pointing where there is room.
function Recruit.Decline(req)
	if not CanInvite() or type(req) ~= "table" then return false end
	if Recruit.Handoff and Recruit.Handoff.State(req) then return false end
	SendChatMessage(Recruit.DeclineText(req), "WHISPER", nil, ns.TellName(req.name)) -- gp:roster-actions
	Drop(req)
	return true
end

-- Someone who can't invite: an officer of ours online to point to (never ourselves).
function Recruit.Officer()
	for _, m in ipairs(ns.Roster.online or {}) do
		if (m.rankIndex or 9) <= ns.CAPTAIN_RANK and ns.FullName(m.name) ~= ns.me then return m.name end
	end
	return nil
end
function Recruit.Point(req)
	local officer = Recruit.Officer()
	if not officer or type(req) ~= "table" then return false end
	SendChatMessage(L.JOIN_POINT_TEXT:format(officer), "WHISPER", nil, ns.TellName(req.name)) -- gp:roster-actions
	Drop(req)
	return true
end
function Recruit.Dismiss(req)
	if Recruit.Handoff and Recruit.Handoff.State(req) then return end
	Drop(req)
end

-- An officer reviews or declines requests. Other members can point to an officer online.
-- viaWhisper separates manual recruitment replies from the usual Join Olympus requests.
-- `nested` (1.5.9, Church > Invites): inside the Recruiting section, the count a line of its own
-- instead of a heading, and every row one step further in.
function Recruit.RequestLines(viaWhisper, nested)
	if not ns.IsMember() then return {} end
	Prune(ns.Now())
	local reqs = Recruit.requests
	if viaWhisper ~= nil then
		reqs = {}
		for _, req in ipairs(Recruit.requests) do
			if (req.viaWhisper == true) == viaWhisper then reqs[#reqs + 1] = req end
		end
	end
	if #reqs == 0 then return {} end
	local V = ns.Views
	local lines = { {
		header = true, text = L.JOIN_REQUESTS:format(#reqs),
		tooltip = function(tt)
			tt:AddLine(L.JOIN_REQUESTS:format(#reqs), 1, 0.82, 0)
			tt:AddLine(viaWhisper and L.RECRUIT_WHISPER_HINT or L.JOIN_REQUESTS_TIP, 1, 1, 1, true)
		end,
	} }
	local canInvite, officer = CanInvite(), Recruit.Officer()
	for i = #reqs, math.max(1, #reqs - Recruit.REQUESTS_SHOWN + 1), -1 do
		local req = reqs[i]
		local who = ns.DisplayName(req.name) or req.name
		local className = req.class and LOCALIZED_CLASS_NAMES_MALE and LOCALIZED_CLASS_NAMES_MALE[req.class] or ""
		-- (1.5.9) A Join screen request in the recruiting queue shows its level and class, as in the Census.
		local whisperOnly = req.viaWhisper and not req.joinScreen
		lines[#lines + 1] = {
			text = V.ClassColored(who, req.class) .. (whisperOnly and "" or "  " .. V.Grey(L.LEVEL_N:format(req.level or 0) .. " " .. className)),
			right = V.Grey(ns.Ago(req.t)),
			tooltip = function(tt)
				if not req.sighting then
					tt:AddLine((whisperOnly and L.RECRUIT_WHISPER_ASKED_TIP or L.JOIN_ASKED_TIP):format(who, req.guild), 1, 0.82, 0, true)
				end
				if req.text then tt:AddLine('"' .. ns.Codec.SanitizeChat(req.text) .. '"', 1, 1, 1, true) end
			end,
		}
		local handoff = req.viaWhisper and Recruit.Handoff
		local joined = (req.viaWhisper or req.invitePrepared) and req.guild == GetGuildInfo("player") and ns.Roster.Fresh()
			and ns.Roster.RankOf(req.name) ~= nil
		if joined then
			lines[#lines + 1] = { indent = 1, text = V.Green(L.RECRUIT_WHISPER_JOINED) }
		elseif handoff and handoff.State(req) then
			handoff.RequestLines(lines, V, req)
		elseif canInvite then
			local reply = req.viaWhisper and not req.handoffIntent and not req.handedIn
			local label = reply and L.RECRUIT_WHISPER_REVIEW:format(req.guild)
				or ((req.viaWhisper or ns.OnForever()) and L.RECRUIT_WHISPER_PREPARE_BUTTON or L.JOIN_INVITE:format(req.guild))
			local action = reply and ReviewReply or Recruit.Accept
			lines[#lines + 1] = { indent = 1, text = V.Green(label), onClick = function() action(req) end }
			lines[#lines + 1] = {
				indent = 1, text = V.Gold(L.JOIN_DECLINE), onClick = function() Recruit.Decline(req) end,
				tooltip = function(tt)
					tt:AddLine(L.JOIN_DECLINE_TIP, 1, 0.82, 0, true)
					tt:AddLine('"' .. Recruit.DeclineText(req) .. '"', 1, 1, 1, true)
				end,
			}
			if handoff then
				handoff.RequestLines(lines, V, req)
				-- The command went to chat, but the game refused it (too many invites): the officer's
				-- click says so, and only then may another officer invite the same player.
				if req.invitePrepared and req.handoffIntent and handoff.CanPass(req, true) then
					lines[#lines + 1] = { indent = 1, text = V.Gold(L.RECRUIT_HANDOFF_BLOCKED),
						onClick = function() handoff.PassBlocked(req) end }
				end
			end
		elseif officer then
			lines[#lines + 1] = {
				indent = 1, text = V.Gold(L.JOIN_POINT:format(officer)), onClick = function() Recruit.Point(req) end,
				tooltip = function(tt) tt:AddLine('"' .. L.JOIN_POINT_TEXT:format(officer) .. '"', 1, 1, 1, true) end,
			}
		end
		if not handoff or not handoff.State(req) then
			lines[#lines + 1] = { indent = 1, text = V.Grey(L.JOIN_DISMISS), onClick = function() Recruit.Dismiss(req) end }
		end
	end
	if #reqs > Recruit.REQUESTS_SHOWN then lines[#lines + 1] = { indent = 1, text = V.Grey(L.JOIN_MORE:format(#reqs - Recruit.REQUESTS_SHOWN)) } end
	if nested then
		-- (Plain, not gold: on this page gold lines are the ones a click acts on.)
		lines[1].header, lines[1].id = nil, "recruit-requests"
		for _, line in ipairs(lines) do line.indent = (line.indent or 0) + 1 end
		return lines
	end
	lines[#lines].gapAfter = true
	return lines
end

function Recruit.ResetForTests()
	join = {}
	StopRecruiting()
	asking, askLook = nil, nil
	if reminderTimer then reminderTimer.Cancel(); reminderTimer = nil end
	reminderIndex, announcementVariant, lastAnnouncement = 1, 0, nil
	rotateReminder, lastReminderChannel = true, nil
	wipe(publicRecruitmentAt)
	wipe(contacted)
	lastOutreach, lastReplyPrompt = nil, nil
	wipe(routeAsked); wipe(routeGuild); wipe(routeAnswered); wipe(closedGuilds); wipe(gatesSaid); wipe(askedKey); wipe(dnc); wipe(answeredAt); wipe(answers); wipe(requestAt)
	wipe(selfSaid); wipe(ownNamed)
	wipe(lineTimes); wipe(whispers); wipe(invitesTaken); wipe(declinedHere); wipe(sentDeclines); wipe(declineSenders)
	declinePatterns = nil
	lastRoute, lastInviteAt = -math.huge, nil
	Recruit.route, Recruit.pending, Recruit.lastAsk, Recruit.lastContact = nil, nil, 0, nil
	Recruit.found, Recruit.asked, Recruit.replied, Recruit.requests = {}, {}, {}, {}
	if ns.GuildCharter then ns.GuildCharter.ResetForTests() end
end

-- A whisper came in. Outside Olympus: a member we asked answered. In it: kept a moment for the
-- join request (J3) that follows a recruit's whisper, shown with it.
function Recruit.OnWhisper(text, sender)
	-- 1.1.5: CHAT_MSG_WHISPER is SecretInChatMessagingLockdown on Forever: in a dungeon, a raid or
	-- an encounter its text and sender can be secret, and even a comparison raises in our code.
	-- Nothing can be read from such a whisper: left alone before any string or table operation.
	if type(issecretvalue) == "function" and (issecretvalue(text) or issecretvalue(sender)) then return end
	if type(sender) ~= "string" or sender == "" then return end
	if ns.IsMember() then
		local now = ns.Now()
		local key = Key(sender)
		if Recruiting() and type(text) == "string" then
			local reply = text:match("^%s*(.-)%s*$")
			local keyword = reply:upper()
			local to = NameForCommand(key)
			local recent = to and RecentlyContacted(to, now)
			if to and key ~= ns.me and (keyword == "JOIN" or keyword == "JOIN OLYMPUS" or (recent and reply ~= "")) then
				local shown = ns.Codec.SanitizeChat(ns.Cut(reply, 180))
				if shown ~= "" then
					-- (1.5.9) His JOIN after a decline: he comes back by his own choice.
					if keyword == "JOIN" or keyword == "JOIN OLYMPUS" then ClearDeclined(key) end
					local accepted, req = AddRequest(key, recruitingGuild, nil, nil, shown, true)
					if Recruit.Handoff then
						Recruit.Handoff.Log(accepted and "JOIN" or "JOINDROP", Recruit.Handoff.Tag(key)
							.. (keyword == "JOIN OLYMPUS" and " olympus" or keyword == "JOIN" and "" or " reply"))
					end
					if accepted then
						req.handoffIntent = keyword == "JOIN OLYMPUS" and "federation" or keyword == "JOIN" and "guild" or nil
						PromptReply()
					end
				end
			end
		end
		if key and not whispers[key] then
			local n = 0
			for name, w in pairs(whispers) do
				if now - w.t > 120 then whispers[name] = nil else n = n + 1 end
			end
			if n >= 30 then return end
		end
		if key then whispers[key] = { text = text, t = now } end
		return
	end
	-- (1.2.5.1) In an Olympus guild before the Olympus Accord: neither part (he asked nobody).
	if ns.InOlympusGuild() then return end
	local who = ns.ShortName(sender)
	for name in pairs(Recruit.asked) do
		if ns.ShortName(name) == who then
			Recruit.replied[name] = text
			ns.Print(L.RECRUIT_REPLIED:format(who))
			ns.Fire("RECRUIT_CHANGED")
			return
		end
	end
end

ns.On("LOGIN", function()
	RestoreRecruiting()
	ns.RegisterEvent("PLAYER_ENTERING_WORLD", RestoreRecruiting)
	ns.RegisterEvent("GUILD_ROSTER_UPDATE", RestoreRecruiting)
	ns.After(12, "daily nag", DailyNag)
	ns.RegisterEvent("CHAT_MSG_WHISPER", function(text, sender) Recruit.OnWhisper(text, sender) end)
	ns.RegisterEvent("CHAT_MSG_CHANNEL", ObserveAnnouncement)
	-- (1.5.9) The game's line when a player declines this client's guild invite.
	pcall(ns.RegisterEvent, "CHAT_MSG_SYSTEM", function(text) ns.SafeCall("recruit declined", Recruit.OnSystemLine, text) end)
	ns.RegisterEvent("PLAYER_GUILD_UPDATE", function(unit)
		if unit and unit ~= "player" then return end
		RestoreRecruiting()
		if not Recruit.SimpleJoin() then
			join = {}
			if not ns.Dialog.missing then ns.Dialog.Hide("OLYMPUS_RECRUIT_RETRY") end
		end
	end)
end)
ns.On("ACCORD_CHANGED", RestoreRecruiting)

StaticPopupDialogs["OLYMPUS_RECRUIT_RETRY"] = {
	text = L.RECRUIT_JOIN_REMINDER_PROMPT,
	button1 = L.RECRUIT_JOIN_AGAIN,
	button2 = CANCEL or "Cancel",
	OnAccept = function(_, request)
		if join.request ~= request or not JoinReminderOn() or not Recruit.SimpleJoin() then return end
		if JoinBusy() then return true end
		if not JoinVisible() and (not ns.UI or not ns.UI.SelectTab("census")) then return true end
		return not Recruit.RequestJoin()
	end,
	timeout = 0,
	whileDead = true,
	hideOnEscape = true,
	preferredIndex = 3,
}

StaticPopupDialogs["OLYMPUS_RECRUIT"] = {
	text = "%s  <%s>",
	button1 = SEND_LABEL or "Send",
	button2 = CANCEL or "Cancel",
	hasEditBox = true,
	editBoxWidth = 320,
	maxLetters = 250,
	OnShow = function(self, contact)
		local eb = self.editBox or self.EditBox
		if eb and contact then
			eb:SetText(Recruit.Message(contact))
			eb:HighlightText(0, 0)
			-- (1.6.0, review of the join reach) The Join screen's own window (JoinNext: a timer or an answer
			-- opens it, not a click) leaves the keyboard with another box that has it, the chat's, in both
			-- input modes: Enter there would send the chat line as this request. A click's takes it.
			if join.preserve then ns.Focus(eb, nil, true) else eb:SetFocus() end
		end
	end,
	OnAccept = function(self, contact)
		local eb = self.editBox or self.EditBox
		ns.SafeCall("recruit ask", Recruit.Ask, contact, eb and eb:GetText())
	end,
	EditBoxOnEnterPressed = function(self)
		local parent = self:GetParent()
		ns.SafeCall("recruit ask", Recruit.Ask, parent.data, self:GetText())
		parent:Hide()
	end,
	EditBoxOnEscapePressed = function(self) self:GetParent():Hide() end,
	timeout = 0,
	whileDead = true,
	hideOnEscape = true,
	preferredIndex = 3,
}

-- 1.5.8 (the author's ask): the Census offer's switches. The public-channel reminder's interval in
-- minutes (0: off), set by minutes, and brought back with the recruiting choice after a login
-- (Recruit.RestoreAdChoices).
function Recruit.AnnounceReminderMinutes()
	return REMINDER_MINUTES[reminderIndex] or 0
end

function Recruit.SetAnnounceReminder(minutes)
	for index, m in ipairs(REMINDER_MINUTES) do
		if m == minutes then
			SetReminder(index)
			return true
		end
	end
	return false
end

-- 1.5.8 (the author's ask, 11-12: "tem que ter um aviso... enquanto essas features estiverem ativadas,
-- os pop-ups irão aparecer para te ajudar... Desative em... para os pop-ups pararem de aparecer...
-- Tem que ser bem claro depois da pessoa ativar. A primeira vez"): after the Census offer's Done, the
-- first time on each character, a window says what the popups are for and where to stop them.
StaticPopupDialogs["OLYMPUS_RECRUIT_ACTIVATED"] = {
	text = "%s",
	button1 = OKAY or "OK",
	timeout = 0,
	whileDead = true,
	hideOnEscape = true,
	preferredIndex = 3,
}
function Recruit.ActivatedNotice()
	if not Recruiting() or not ns.Dialog or ns.Dialog.missing then return false end
	ns.db.recruitNoticeSeen = type(ns.db.recruitNoticeSeen) == "table" and ns.db.recruitNoticeSeen or {}
	-- (1.5.9) By the character's key (ChoiceKey), so another sub-realm of his family does not show it
	-- again; 1.5.8 kept it by ns.me.
	local seen, key = ns.db.recruitNoticeSeen, ChoiceKey() or ns.me
	if seen[key] or seen[ns.me] then return false end
	seen[key] = true
	return ns.Dialog.Show("OLYMPUS_RECRUIT_ACTIVATED", L.RECRUIT_ACTIVATED_NOTICE) ~= nil
end

-- "Leave it off for now" with every switch off: this character's choice for the guild is
-- forgotten, so the offer asks again (a switch turned on and off again made one). (1.5.9) One turned
-- off in Church > Invites is kept, its switches with it: its mark already brings the offer back.
function Recruit.ForgetUnusedChoice()
	local guild = EligibleRecruitingGuild()
	local saved = guild and RecruitmentPreference(guild)
	if not saved or saved.enabled == true or Recruiting() or saved.offerAgain then return false end
	ns.rdb.recruitmentPreference[ChoiceKey()] = nil
	return true
end

-- (1.5.9) The Census offer's Done or Don't ask again: the offer that recruiting turned off in Church >
-- Invites brought back (ChurchSwitch) asks no more; the choice stays as its switches left it.
function Recruit.OfferAnswered()
	local guild = EligibleRecruitingGuild()
	local saved = guild and RecruitmentPreference(guild)
	if saved then saved.offerAgain = nil end
end

-- 1.5.8: the invite commands taken to chat in the last minute (the recruiting log's summary).
function Recruit.InvitesTaken()
	Recruit.AtInviteLimit()
	return #invitesTaken
end
