local ADDON, ns = ...
local L = ns.L

-- Chat channels of the federation, carried as M1 messages on the hidden Olympus channel:
--   [Olympus]  /ol   every member of every Olympus guild
--   [Captains] /olc  rank 0-1 of any Olympus guild
--   [Lords]    /oll  the Crown: guild masters and the officers of <Olympus>
-- Higher ranks also use the channels below theirs. Every addon client receives every line
-- (nothing is encrypted): each client shows a line only when its own rank is high enough
-- and the sender's rank is verified, never taken from the message. No WoW channel number.

local Channels = {}
ns.Channels = Channels
local Codec = ns.Codec

local SEND_GAP = 1.5             -- we send at most one line every 1.5 s
local BUCKET_SIZE = 6            -- per sender: a burst of 6 parts, then one every 1.2 s
local BUCKET_REFILL = 1.2        -- (an unmodified client never goes faster than that)
local MAX_SHOWN_PER_MINUTE = 60  -- flood guard per channel
local FAIR_SHARE = 10            -- once a channel is half full, no sender gets more lines than this a minute
-- (1.6.0) A line's id and text are kept as long as another copy of it may come. Where names split
-- (Forever) its copy in the public channel comes at once (ChatHall.lua) and the relay's after waiting in
-- its sender's relay's chat lane and, for another relay's guilds, in that relay's lane too (each up to
-- Relay.CHAT_LANE_TTL), its sender's own queue (30 s) and the hand-on to the guild before that. Kept
-- 120 s, a relay copy that waited longer showed the line a second time (a member's /oly bug on 1.5.9:
-- lines repeated minutes apart, one copy counted as heard twice in 141 lines shown). (The review of
-- 1.6.0) And while no relay answers its sender, his Relay.Out holds the relay copy up to
-- Relay.HOLD_FOR before the lanes: kept 720 s, a held copy could still come after it (1,320 s now).
local function DedupeWindow()
	local R = ns.Relay
	local ttl = type(R) == "table" and tonumber(R.CHAT_LANE_TTL) or 300
	local hold = type(R) == "table" and tonumber(R.HOLD_FOR) or 600
	return math.max(120, 2 * ttl + hold + 120)
end
Channels.DedupeWindow = DedupeWindow
local SEEN_KEEP = 5000           -- line keys kept at most (the oldest go first)
local HISTORY = 100              -- lines kept per channel
local LOG_GAP = 60               -- at most one "dropped" log line per sender per minute
local NOTICE_GAP = 60            -- at most one flood guard notice a minute...
local NOTICE_WAIT = 10           -- ...a few seconds after the first line held, to count the burst

-- Gold, teal and royal purple: none of them is a colour Blizzard's chat already uses.
local TIERS = {
	A = { level = 1, label = "CHAN_ALL",      slash = "/ol",  word = "olympus",  deny = "MEMBERS_ONLY",       color = { 0.90, 0.77, 0.36 } },
	C = { level = 2, label = "CHAN_CAPTAINS", slash = "/olc", word = "captains", deny = "CHAN_ONLY_CAPTAINS", color = { 0.35, 0.85, 0.85 } },
	L = { level = 3, label = "CHAN_LORDS",    slash = "/oll", word = "lords",    deny = "CHAN_ONLY_LORDS",    color = { 0.75, 0.50, 1.00 } },
}
Channels.TIERS, Channels.ORDER = TIERS, { "A", "C", "L" }
Channels.HISTORY = HISTORY

local stats = { sent = 0, shown = 0, hidden = 0, bad = 0, dup = 0, rate = 0, flood = 0, forged = 0, unverified = 0, rank = 0, ignored = 0,
	moved = 0 }
local seen = {}      -- "sender#id#text" -> time: every part is shown once
local buckets = {}   -- sender -> { tokens, t }
local recent = {}    -- tier -> { { t, sender } } of the lines shown in the last minute
local lastLog = {}   -- sender -> time of the last drop we logged
local lastSend = -math.huge
local mine = {}      -- "id#text" -> time: our own lines, shown when sent (their echo is not shown again)
local nextId = math.random(0, 9999)
local held = {}      -- tier -> lines the flood guard kept off the chat since its last notice
local heldSince      -- when the first of them was held
local lastNotice = -math.huge
local noticeTimer = false
local gone = {}      -- chosen window name (lower case) -> true once we said it is gone
local found = {}     -- chosen window name (lower case) -> true once found this session (1.1.1)

-- The ruleset picker is a local view. Every admitted line stays in history for later views.
Channels.GROUP_ORDER = { "all", "pvp", "pve", "rp", "rppvp" }
local ROOMS = { pvp = true, pve = true, rp = true, rppvp = true } -- (the picker's rulesets, "all" aside)
local RULESETS = { pvp = true, pve = true, rp = true, rppvp = true, hardcore = true } -- (every family's, Data.RULES_KIND)

---------------------------------------------------------------------------
-- (1.5.9) The ruleset a line is filed under: its writer's. 1.5.5 read it from his name, and on Forever
-- the channel's text names him bare ("First Surname"): ns.FullName gave him OUR sub-realm, so every
-- other ruleset's line went under ours (the dev on RP-PvP, 2026-11-12: a PvE player's line showed
-- under RP-PvP, and nothing under PvP or PvE but in All). Each line is now filed as it comes, and kept
-- so (its history entry's kind, Channels.LineKind):
--   said     its own word: a 1.5.9 line's id names its writer's ruleset, or the one it is for, which
--            1.5.9 writes only for its writer's own (Codec.EncodeChat, Channels.SendTo);
--   guid     a line before 1.5.9 in the channel's text: its sender's GUID (ChatHall.Taking) carries
--            his sub-realm's server id, and the ids this client knows name their ruleset;
--   known    what Olympus knows of him: the relay's copy names his family (a relay client's stamp:
--            whispers and guild words reach their own family alone), a sub-realm the server named,
--            a guildmate (the roster), his hello's realm (Comm.PeerRealm), or his line's guild in one
--            family's census alone (Data.GuildFamily);
--   unknown  none of these: the line shows in All alone, never under a ruleset that may not be his
--            (1.6.0: marked [?] there, Channels.GroupTag, a line of our own ruleset's too; only a line
--            placed as ours shows bare).
-- A server id names a ruleset only from what no writer chooses, this character's GUID and its guild
-- roster's (a guild is one family's), or once two writers' own word named it and none another: the
-- guild a line names is its writer's word too, so the census files that line alone, never its server.
-- A known id is checked against every line's word and census: another ruleset is a conflict, and that
-- line goes by its word or census; once two writers did so the id names no ruleset again this session
-- (and lines filed by it alone are unknown again). That is also how ids shared by two rulesets'
-- sub-realms would show, which nothing has confirmed or ruled out (/oly bug's "conflict" and "mixed").
-- GetPlayerInfoByGUID tells no sub-realm on Forever (it gives the surname where the realm goes:
-- Debts.InfoName), so the server id is the GUID's one word of it. Counted for /oly bug
-- (Channels.RulesetStatus).
---------------------------------------------------------------------------
local function FamilyKind(family)
	local rules = type(family) == "string" and family:match("^Forever(%a+)$")
	return rules and ns.Data.RULES_KIND[rules:lower()] or nil
end
local function RealmKind(realm)
	return type(realm) == "string" and FamilyKind(ns.ForeverFamily(realm)) or nil
end
-- This character's ruleset, including a native family that has no raw realm name yet.
local myKindOf, myKind = false, nil -- (worked out once per realm: the Chat tab asks at every redraw)
function Channels.MyKind()
	local scope = ns.realm == "?" and ns.OwnForeverFamily() or ns.realm
	if myKindOf ~= scope then
		myKindOf, myKind = scope, ns.realm == "?" and FamilyKind(scope) or RealmKind(scope)
	end
	return myKind
end

Channels.SID_MAX = 256 -- server ids kept, and ids waiting for a second writer's word (Forever's sub-realms are a few dozen)
local sids, sidCount = {}, 0 -- [server id] = the ruleset its characters play, or false (none: named for two)
local sidVotes, voteCount = {}, 0 -- [server id] = { [ruleset] = { [writer] = true } }: lines' own word, not yet two
local sidConflicts = {}      -- [known server id] = { [writer] = true }: lines whose word or census named another ruleset
local sidsRead               -- the roster generation last read into sids
local filed = { said = 0, guid = 0, known = 0, unknown = 0, to = 0, conflict = 0 } -- the lines that came, by how each was filed

local function SidOf(guid)
	return type(guid) == "string" and guid:match("^Player%-(%d+)%-%x+$") or nil
end
local function Count(set)
	local n = 0
	for _ in pairs(set) do n = n + 1 end
	return n
end
-- `sid` plays `kind` (false: no one ruleset). Named for another before: none again.
local function Learn(sid, kind)
	if type(sid) ~= "string" or (kind ~= false and not RULESETS[kind]) then return end
	local was = sids[sid]
	if was == nil then
		if sidCount >= Channels.SID_MAX then return end
		sids[sid], sidCount = kind, sidCount + 1
	elseif was ~= false and was ~= kind then
		sids[sid] = false
	end
	if sidVotes[sid] then sidVotes[sid], voteCount = nil, voteCount - 1 end
	if sids[sid] == false then sidConflicts[sid] = nil end
end
-- Our own server ids: this character's GUID and its guild roster's (each roster read once).
local function OwnSids()
	local R = ns.Roster
	local generation = R and R.generation or 0
	if sidsRead == generation then return end
	local mine = Channels.MyKind()
	if not mine then return end
	sidsRead = generation
	if type(UnitGUID) == "function" then
		local ok, guid = pcall(UnitGUID, "player")
		if ok and not ns.IsSecret(guid) then Learn(SidOf(guid), mine) end
	end
	for sid in pairs(R and type(R.servers) == "table" and R.servers or {}) do
		if type(sid) == "string" and sid:find("^%d+$") then Learn(sid, mine) end
	end
end
-- A writer's own word (his line's id) that unknown `sid` plays `kind`: learned once two writers said
-- so and none said another ruleset; another ruleset said there, and the id names none.
local function Vote(sid, kind, writer)
	if sids[sid] ~= nil then return end
	local votes = sidVotes[sid]
	if not votes then
		if voteCount >= Channels.SID_MAX then return end
		votes, voteCount = {}, voteCount + 1
		sidVotes[sid] = votes
	end
	for k in pairs(votes) do
		if k ~= kind then return Learn(sid, false) end
	end
	local list = votes[kind] or {}
	votes[kind] = list
	list[writer] = true
	if Count(list) >= 2 then Learn(sid, kind) end
end
-- A line from known `sid` whose own word or census named another ruleset than the id's: counted, and
-- once two writers did so, the id names none.
local function Conflict(sid, writer)
	filed.conflict = filed.conflict + 1
	if not sids[sid] then return end
	local list = sidConflicts[sid] or {}
	sidConflicts[sid] = list
	list[writer] = true
	if Count(list) >= 2 then Learn(sid, false) end
end
local function Writer(sender)
	return type(sender) == "string" and ns.Fold(ns.FullName(sender)) or "?"
end

-- How a line from `sender` (as Channels.Receive names him) speaking for `guild`, whose id said ruleset
-- `said` (1.5.9: nil before), is filed: its writer's ruleset (false: unknown), how ("said", "guid",
-- "known", "unknown"), and the server id of his GUID when the channel's text gave one and the line's
-- ruleset hangs on it (unknown, or by that id alone: Channels.LineKind reads it again).
function Channels.SenderKind(sender, guild, said)
	local H = ns.ChatHall
	local hall, guid = false, nil
	if type(H) == "table" and type(H.Taking) == "function" then hall, guid = H.Taking() end
	local sid = hall and SidOf(guid) or nil
	if sid then OwnSids() end
	local known = sid and sids[sid] or nil -- (an id named for none, false, is never used: nil here)
	local D = ns.Data
	local census = type(D.GuildFamily) == "function" and FamilyKind(D.GuildFamily(guild)) or nil
	if RULESETS[said] then
		-- Its own word. (A writer whose word and guild disagree teaches no server.)
		if known and known ~= said then
			Conflict(sid, Writer(sender))
		elseif sid and known == nil and (census == nil or census == said) then
			Vote(sid, said, Writer(sender))
		end
		return said, "said", nil
	end
	if known then
		if census and census ~= known then
			Conflict(sid, Writer(sender))
			return census, "known", nil
		end
		return known, "guid", census == nil and sid or nil
	end
	local realm = ns.RealmOf(sender)
	-- By the relay (no channel's text): its stamp is a client of his family's. In the channel's text a
	-- name with our own sub-realm may be a bare one (ns.FullName's): only another sub-realm counts.
	local kind = (not hall or realm ~= ns.realm) and RealmKind(realm) or nil
	if not kind and ns.Roster.RankOf(sender) ~= nil then kind = Channels.MyKind() end
	local C = ns.Comm
	if not kind and type(C.PeerRealm) == "function" then kind = RealmKind((C.PeerRealm(sender))) end
	kind = kind or census
	if kind then return kind, "known", nil end
	return false, "unknown", sid
end

-- A line kept before 1.5.9 (no kind): ours, or another family's sub-realm in its stamp (no bare name
-- ever got one), or a guildmate; nil (unknown) for anyone else, whose stamp may be ns.FullName's.
local function KeptKind(e)
	if e.mine == true then return Channels.MyKind() end
	if type(e.sender) ~= "string" then return nil end
	local kind = RealmKind(ns.RealmOf(e.sender))
	if kind and kind ~= Channels.MyKind() then return kind end
	if ns.Roster.RankOf(e.sender) ~= nil then return Channels.MyKind() end
	return nil
end

-- The ruleset of a kept line's writer (a history entry, or CHAT_LINE's), nil when unknown: as it was
-- filed, or as its server id says now when it hung on one (an unknown line's id learned since; a line
-- filed by its id alone, that id since named for two rulesets: unknown).
function Channels.LineKind(e)
	if type(e) ~= "table" then return nil end
	local kind = e.kind
	if type(e.sid) == "string" and sids[e.sid] ~= nil then kind = sids[e.sid] end
	if kind == nil then kind = KeptKind(e) end
	return RULESETS[kind] and kind or nil -- (a saved file may hold anything: a ruleset of ours or none)
end

-- The ruleset whose [Olympus] a kept line is in, and the one its writer sent it to (nil: everyone).
-- Unknown: nil.
function Channels.LineRoom(e)
	if type(e) ~= "table" then return nil, nil end
	if ROOMS[e.to] then return e.to, e.to end
	return Channels.LineKind(e), nil
end

-- The ruleset the Chat tab's box writes to (Channels.Send's `to`): the one its picker shows, when that
-- is this character's own (the dev's "só lá"); nil, everyone, under All or another ruleset, and off
-- Forever (no picker). A line for another family's ruleset would reach none of its players where the
-- line is not typed into the channel (ChatHall.On: the gamepad UI, a guild holding a realm key on
-- Forever, the channel not joined): only the channel's text crosses families, the relay keeps to its
-- own. "Everyone" is then the writer's own ruleset, even under All, and the box says so under another
-- ruleset (ChatWindow's hint).
function Channels.SendTo()
	if not ns.splitNames then return nil end
	local view = Channels.GroupView()
	return ROOMS[view] and view == Channels.MyKind() and view or nil
end

function Channels.OtherFamily(sender)
	if ns.IsSecret(sender) then return nil end
	if not ns.splitNames or type(sender) ~= "string" then return false end
	local here = (ns.ForeverFamily(ns.realm) or ns.OwnForeverFamily())
	local other = ns.ForeverFamily(ns.RealmOf(ns.FullName(sender)))
	return here ~= nil and other ~= nil and here ~= other
end
function Channels.GroupView()
	local groups = ns.db and ns.db.chatGroups
	local choice = type(groups) == "table" and groups[ns.me]
	for _, kind in ipairs(Channels.GROUP_ORDER) do if choice == kind then return kind end end
	return "all"
end
function Channels.SetGroupView(kind)
	local valid = false
	for _, allowed in ipairs(Channels.GROUP_ORDER) do if kind == allowed then valid = true break end end
	if not valid or type(ns.db) ~= "table" then return false end
	if type(ns.db.chatGroups) ~= "table" then ns.db.chatGroups = {} end
	ns.db.chatGroups[ns.me] = kind
	ns.Fire("CHAT_CHANGED")
	return true
end
-- Whether line `line` (a history entry or CHAT_LINE's: Channels.LineRoom) shows in [Olympus] under the
-- picker's choice. All: every line but one sent to another ruleset (1.5.9: a line for one ruleset is
-- that ruleset's alone, the dev's "só lá"); one ruleset: its lines alone, and a line whose ruleset is
-- unknown in none. Our own always; the rank rooms (C, L), and anywhere names do not split, every line.
function Channels.GroupVisible(tier, line, mine)
	if tier ~= "A" or not ns.splitNames or mine == true then return true end
	local view = Channels.GroupView()
	if view == "all" then
		local to = type(line) == "table" and ROOMS[line.to] and line.to or nil
		return to == nil or to == Channels.MyKind()
	end
	local room = Channels.LineRoom(line)
	return room ~= nil and room == view
end
-- The lines of `list` (history entries) that show under the picker's choice (GroupVisible), own(e)
-- telling ours: the list itself when all of them do (the Chat tab redraws often: nothing made then).
-- Under All only a line sent to one ruleset is asked about.
function Channels.GroupFilter(tier, list, own)
	if tier ~= "A" or not ns.splitNames then return list end
	local all = Channels.GroupView() == "all"
	local out
	for i, e in ipairs(list) do
		local show = (all and not ROOMS[e.to]) or Channels.GroupVisible(tier, e, own ~= nil and own(e) or false)
		if not show and not out then
			out = {}
			for j = 1, i - 1 do out[j] = list[j] end
		elseif show and out then
			out[#out + 1] = e
		end
	end
	return out or list
end
-- Under All, another ruleset's line has its writer's ruleset before his name ("[PvE] "), whomever it
-- was sent to (the picker's tooltip: All labels other rulesets' lines); ours none.
-- (1.6.0) A line whose writer's ruleset nobody can place has "[?] " there. 1.5.9 left it bare, as
-- ours are, so a recruiter of another ruleset writing from a version before 1.5.9 read as one of
-- ours: players left their guilds for a guild on other servers (a report of 14 Nov). Only where
-- this character's own ruleset is known (Channels.MyKind: Forever's live realms); a call without
-- the line's history entry tags nothing. A line of our own ruleset that nobody can place is marked
-- too (1.6.0's review: a writer before 1.5.9, no guildmate, on a server the roster does not span, his
-- guild in no census): bare once his server is learned, his kept lines too (Channels.LineKind), and
-- his next lines once our census lists his guild.
function Channels.GroupTag(tier, line)
	if tier ~= "A" or not ns.splitNames or Channels.GroupView() ~= "all" or type(line) ~= "table" then return "" end
	local kind, mine = Channels.LineKind(line), Channels.MyKind()
	if not kind then
		if not mine then return "" end
		kind = "unknown"
	elseif kind == mine then
		return ""
	end
	local label = L["CHATWIN_GROUP_" .. kind:upper()]
	return type(label) == "string" and ("[" .. label .. "] ") or ""
end
-- (1.6.0) What the Chat tab's name tooltip says of a line's writer whose ruleset is not this
-- character's, under any view: his ruleset's servers, or that nobody can place him; and that
-- whispers and guild invites stay within one ruleset (a whisper reaches its own Forever family
-- alone, and a family shares its guilds: Core.lua's ForeverFamily). nil for ours, for a rank room's
-- line, off Forever's live realms, and with no entry.
function Channels.RulesetNote(tier, line)
	if tier ~= "A" or not ns.splitNames or type(line) ~= "table" then return nil end
	local mine = Channels.MyKind()
	if not mine then return nil end
	local kind = Channels.LineKind(line)
	if kind == mine then return nil end
	if not kind then return L.CHATWIN_RULESET_UNKNOWN end
	local label = L["CHATWIN_GROUP_" .. kind:upper()]
	return type(label) == "string" and L.CHATWIN_RULESET_OTHER:format(label) or nil
end

local function Label(tier)
	return L[TIERS[tier].label]
end

-- 1.1 (Fern's #11): the Olympus chats are the player's choice, on the first-open page
-- (Consent.lua) or /oly chat on|off. Off until they answer (ns.db.addonChat is nil until then,
-- account-wide), and off after a No: this client neither sends nor shows [Olympus], [Captains]
-- or [Lords]. A line that arrives is dropped before anything keeps it (no history, nothing to
-- the Chat tab or a companion through the bridge); the client still sits in the channel, for
-- the census.
function Channels.ChatOn() return ns.db ~= nil and ns.db.addonChat == true end
function Channels.ChatState()
	local v = ns.db and ns.db.addonChat
	return v == true and "on" or (v == false and "off" or "not chosen (off)")
end
function Channels.SetChatOn(on)
	ns.db.addonChat = on and true or false
	ns.Print(on and L.CHAT_ON_MSG or L.CHAT_OFF_MSG)
	ns.Fire("CHAT_CHANGED")
end
local offHinted = false -- a line dropped while unanswered: said once a session
function Channels.ResetOffHint() offHinted = false end -- tests

local function Muted()
	ns.db.chatMute = ns.db.chatMute or {}
	return ns.db.chatMute
end

-- The channels whose warning the player accepted before their first line there. Account-wide.
local function Warned()
	ns.db.chatWarned = ns.db.chatWarned or {}
	return ns.db.chatWarned
end

-- History is per realm, like the census.
local function Store(tier)
	ns.rdb.chat = ns.rdb.chat or {}
	local list = ns.rdb.chat[tier]
	if not list then
		list = {}
		ns.rdb.chat[tier] = list
	end
	return list
end

-- (The review of 1.6.0) A character's ids go on from the last one he sent, across a /reload or a relog
-- (ns.db.chatNextId, by character; LOGIN below): a reader keeps a line's key, its writer, id and text,
-- DedupeWindow (1,320 s), and an [Olympus] line's id keeps two digits on Forever (Codec.ChatWireId). Drawn
-- again at random at each load, one same short line in a hundred ("gz", "lol") after a /reload drew an id
-- that line had already used, and every reader dropped it as seen.
local function NextId()
	nextId = (nextId + 1) % 10000
	if type(ns.db) == "table" and type(ns.me) == "string" then
		if type(ns.db.chatNextId) ~= "table" then ns.db.chatNextId = {} end
		ns.db.chatNextId[ns.me] = nextId
	end
	return nextId
end

---------------------------------------------------------------------------
-- Who may read and write what. Levels: 0 outside Olympus, 1 member, 2 Captain, 3 Lord.
---------------------------------------------------------------------------

function Channels.LevelOf(guild, rankIndex)
	if not ns.IsFederation(guild) then return 0 end
	-- To keep [Lords] for guild masters only, use rankIndex == 0 here instead of the Lords.
	if rankIndex and ns.IsLordRank(guild, rankIndex) then return 3 end
	if rankIndex and rankIndex <= ns.CAPTAIN_RANK then return 2 end
	return 1
end

-- Our own rank always comes from the server.
function Channels.MyLevel()
	if not ns.IsMember() then return 0 end
	if not ns.SharedToolsHere() then return 0 end
	return Channels.LevelOf(GetGuildInfo("player"), ns.Roster.MyRank())
end

function Channels.CanUse(tier)
	local t = TIERS[tier]
	return t ~= nil and Channels.MyLevel() >= t.level
end

-- The level a sender really has, and whether it was verified. Our own guild: from our
-- roster. Other guilds keep the documented census rule until the author's signed enforcement
-- boundary is activated; then only the expiring leadership manifest grants a tier. Returns 0
-- when the legacy guild claim is false.
-- Verified, the rank index it was read from too (0: the guild master; the King's Crown: 0).
function Channels.VerifiedLevel(sender, guild, readOnly)
	if Channels.OtherFamily(sender) then return 1, false end
	local who = ns.FullName(sender)
	local rank = ns.Roster.RankOf(who)
	local mine = GetGuildInfo("player")
	if mine and guild:lower() == mine:lower() then
		if guild ~= mine then return 0, false end -- our name spelled another way (names ignore case)
		if rank then return Channels.LevelOf(guild, rank), true, rank end
		if ns.Roster.byName == nil then return 1, false end -- roster not read yet
		return 0, false -- not in our roster: not one of us
	end
	if rank then return 0, false end -- a guildmate of ours speaking for another guild
	-- The King by his pinned name (the server stamps it), never by a census vote, his Steward (the
	-- signed titles list, King.IsStewardName) and the Hands the King's list or a Steward's own
	-- names (King.IsHandName): of his Crown for his guild here, outside it (1.0.0).
	if ns.IsKingGuild(guild) and (ns.IsKingCharacter(who)
		or (ns.King ~= nil and (ns.King.IsStewardName(who) or ns.King.IsHandName(who)))) then
		return Channels.LevelOf(guild, 0), true, 0
	end
	local enforcing = ns.Authority and ns.Authority.Enforced and ns.Authority.Enforced()
	if not enforcing and not ns.Data.ClaimGuild(who, guild, readOnly) then return 0, false end
	local known = ns.Data.AuthorizedRank(who, guild)
	if known == nil then return 1, false end
	return Channels.LevelOf(guild, known), true, known
end

---------------------------------------------------------------------------
-- Display and history
---------------------------------------------------------------------------

-- 1.2: the marks shown before a sender's name on an Olympus line: each fn(name) of this list may
-- return one (ChatMarks.lua, the chat marks part: the honour's chat mark; the councillor's own icon first). A
-- mark is a texture or an atlas and nothing else ("|T...|t" or "|A...|a", one trailing space at
-- most, 200 bytes at most): anything else, a link, colour, text or a "%" in it, is dropped, and a
-- decorator that fails adds nothing. Worked out on this client from its own facts, never from the
-- message.
Channels.nameDecorators = {}
local function Mark(s)
	if type(s) ~= "string" or s == "" or #s > 200 or s:find("%", 1, true) then return nil end
	local body = s:gsub(" $", "")
	if body:match("^|T[^|]+|t$") or body:match("^|A[^|]+|a$") then return body .. " " end
	return nil
end
function Channels.Decorations(sender)
	local out = ""
	for _, fn in ipairs(Channels.nameDecorators) do
		local ok, mark = pcall(fn, sender)
		mark = ok and Mark(mark) or nil
		if mark then out = out .. mark end
	end
	return out
end

function Channels.RoleBadge(sender)
	if issecretvalue then
		local ok, secret = pcall(issecretvalue, sender)
		if not ok or secret then return "" end
	end
	if type(sender) ~= "string" or sender == "" or type(ns.IsMember) ~= "function" then return "" end
	local memberOK, member = pcall(ns.IsMember)
	if not memberOK or not member then return "" end
	local M = ns.Moderation
	if M and type(M.Hides) == "function" then
		local ok, hidden = pcall(M.Hides, sender, nil, true)
		if not ok or hidden then return "" end
	end
	local T = ns.Treasury
	if not (T and type(T.TreasurerPin) == "function") then return "" end
	local ok, pin = pcall(T.TreasurerPin, sender)
	if not ok or pin ~= 1 then return "" end
	return (ns.COIN:gsub(" $", ""))
end

-- "[Captains] [Name] <Guild>: text". The name is a player link, like in any chat line, so a
-- click opens the usual whisper and menu (to the name the server finds, ns.TellName). The
-- text is sanitized again here: history comes from the SavedVariables too. bare (1.1.1, the
-- Olympus tab): without "[Captains] ", the rest byte for byte the same. 1.2.1: "[Captains]" is
-- Channels.Tag's, a link where this client may write there (the end of this file).
function Channels.ShowGuildNames()
	return not (ns.db and ns.db.chatHideGuildNames == true)
end

function Channels.SetGuildNamesShown(shown)
	if not ns.db then return false end
	ns.db.chatHideGuildNames = shown == false or nil
	ns.Fire("CHAT_SETTINGS_CHANGED")
	return true
end

-- 1.6.0: one presentation boundary for item links in Olympus's own Chat tab, the game's native
-- chat frames and Chattynator. Forever's named quality colours (|cnIQ3:) are not rendered by every
-- FontString/chat addon. Use this client's item name and normalized quality RGB as a traditional
-- hex colour; with no usable RGB, remove only an unsupported named colour so the original payload
-- and name remain a clickable uncoloured link. The history and transport retain the received link.
-- `owner` gives the Chat tab and native chat separate caches while sharing this exact behaviour.
local function ItemFinite(v)
	return type(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge
end

local function ItemColour(quality) -- gp:lookups
	if not ns.Gate.Allowed("lookups") then return end
	if not ItemFinite(quality) or quality < 0 or quality % 1 ~= 0 then return end
	local colours = ITEM_QUALITY_COLORS
	local c = type(colours) == "table" and colours[quality]
	if type(c) ~= "table" or not ItemFinite(c.r) or not ItemFinite(c.g) or not ItemFinite(c.b) then return end
	local function Byte(v) return math.floor(math.max(0, math.min(1, v)) * 255 + 0.5) end
	return ("|cff%02x%02x%02x"):format(Byte(c.r), Byte(c.g), Byte(c.b))
end

Channels.itemLooks = {} -- item id -> { name, colour } as the client has it, false with no API
Channels.itemsAsked = {} -- item id -> asked the client for its data
local function ItemState(owner)
	owner = type(owner) == "table" and owner or Channels
	if type(owner.itemLooks) ~= "table" then owner.itemLooks = {} end
	if type(owner.itemsAsked) ~= "table" then owner.itemsAsked = {} end
	return owner.itemLooks, owner.itemsAsked
end

function Channels.ItemLook(id, owner) -- gp:lookups
	if not ns.Gate.Allowed("lookups") then return end
	local itemLooks, itemsAsked = ItemState(owner)
	local look = itemLooks[id]
	if look ~= nil then return look or nil end
	local I = C_Item
	local get = type(I) == "table" and type(I.GetItemInfo) == "function" and I.GetItemInfo
		or (type(GetItemInfo) == "function" and GetItemInfo) or nil
	if not get then
		itemLooks[id] = false
		return nil
	end
	local ok, name, link, quality = pcall(get, id)
	if ok and type(name) == "string" and name ~= "" and #name <= 100 and not name:find("[%[%]|%c]") then
		local colour = (type(link) == "string" and link:match("^|c%x%x%x%x%x%x%x%x")) or ItemColour(quality)
		look = { name = name, colour = colour }
		itemLooks[id] = look
		return look
	end
	if not itemsAsked[id] and type(I) == "table" and type(I.RequestLoadItemDataByID) == "function" then
		itemsAsked[id] = true
		pcall(I.RequestLoadItemDataByID, id)
	end
	return nil
end

function Channels.Relink(text, owner)
	if type(text) ~= "string" or not text:find("|Hitem:", 1, true) then return text end
	local out, i, n = {}, 1, #text
	while i <= n do
		local j = text:find("|", i, true)
		if not j then
			out[#out + 1] = text:sub(i)
			break
		end
		if j > i then out[#out + 1] = text:sub(i, j - 1) end
		local len = text:byte(j + 1) ~= 124 and Codec.LinkAt(text, j) or nil
		if not len then
			out[#out + 1] = text:sub(j, j + 1)
			i = j + 2
		else
			local link = text:sub(j, j + len - 1)
			local colour, data = link:match("^(|c[^|]*)|Hitem:([^|]*)|h%["), nil
			if colour then data = link:match("^|c[^|]*|Hitem:([^|]*)|h%[") else data = link:match("^|Hitem:([^|]*)|h%[") end
			if data and colour and colour:sub(1, 3) == "|cn" then
				link, colour = link:sub(#colour + 1, -3), nil
			end
			local look = data and Channels.ItemLook(tonumber(data:match("^(%d+)")), owner)
			if look then
				colour = look.colour or colour
				link = "|Hitem:" .. data .. "|h[" .. look.name .. "]|h"
				if colour then link = colour .. link .. "|r" end
			end
			out[#out + 1] = link
			i = j + len
		end
	end
	return table.concat(out)
end

function Channels.ItemInfoReceived(id, owner)
	id = tonumber(id)
	local itemLooks, itemsAsked = ItemState(owner)
	return id ~= nil and itemsAsked[id] == true and not itemLooks[id] and true or false
end

-- line (1.5.9): the history entry the line is (its ruleset's tag under All, Channels.GroupTag), if any.
function Channels.FormatLine(tier, sender, guild, class, text, bare, line)
	-- A moderator's cover name (Cover.lua): that name, plain, without the marks below.
	local covered = ns.IsCovered(sender)
	local name = ns.CoverSwap(ns.DisplayName(sender)) or "?"
	-- The High Council (the moderators, Core.lua): their colour. For everyone, as in 0.9.8, but the
	-- King while the councillors' names are hidden on his screen (his stream, ns.CouncilMasked): a
	-- plain line.
	local council = not covered and ns.IsHighCouncillor(sender) and not ns.CouncilMasked()
	if council then
		name = "|c" .. ns.HIGH_COUNCIL_COLOR .. name .. "|r"
	else
		local file = class and ns.CLASS_FILES[class]
		local color = file and RAID_CLASS_COLORS and RAID_CLASS_COLORS[file]
		if color and color.colorStr then name = "|c" .. color.colorStr .. name .. "|r" end
	end
	-- No mark before the name since 1.1.5 (the author's call): Olympus's marks (the King's, the High
	-- Council's and its icon, the guild masters', the star) are where players outside Olympus are,
	-- the game's own chat (Borders.ChatName). It was the Chat tab's mark (1.1.2), and the High
	-- Council's mark and icon from 0.9.9. The Treasurer keeps the gold coin he carries in tooltips
	-- and the census (0.9.9).
	if not covered then name = Channels.RoleBadge(sender) .. name end
	-- 1.2: the marks other files put before the name (Channels.nameDecorators: the honour's chat
	-- mark, ChatMarks.lua), inside the link's brackets like the Treasurer's coin.
	if not covered then name = Channels.Decorations(sender) .. name end
	local guildLabel = Channels.ShowGuildNames() and (" <" .. tostring(guild or "?"):gsub("|", "||") .. ">") or ""
	return (bare and "" or Channels.Tag(tier) .. " ") .. Channels.GroupTag(tier, line) .. "|Hplayer:" .. (ns.TellName(sender) or "?") .. "|h[" .. name .. "]|h"
		.. guildLabel .. ": " .. Codec.SanitizeChat(text)
end

---------------------------------------------------------------------------
-- The chat window each channel shows in (/oly chatwindow). Output only: Olympus adds its lines
-- to the window the player chose as it adds them to the main one, and never touches a window's
-- edit box, tabs or dock. (Replacing the chat box's scripts, or opening a window from addon
-- code, runs Blizzard's chat code tainted: /cast, /use or /target typed there get blocked.)
-- The player makes the tab in the game and picks it here. The choice is the window's name, per
-- character like the game's own chat windows, looked up each time a line is shown: a window
-- closed or renamed sends its lines back to the main window, with one notice. (Checking the
-- window at print time and falling back to the main one comes from RoyLeviGit's pull request
-- #20, "native chat tabs".)
---------------------------------------------------------------------------

local function MaxWindows()
	local c = Constants and Constants.ChatFrameConstants and Constants.ChatFrameConstants.MaxChatWindows
	return tonumber(NUM_CHAT_WINDOWS) or tonumber(c) or 10
end

-- Chat window i: its frame, its name, whether it is open (shown, or docked behind another tab:
-- the game counts a docked tab not selected as not shown) and whether it is the combat log,
-- which clears and refills itself (a line of ours there would vanish).
local function WindowAt(i) -- gp:chat-output
	local f = _G["ChatFrame" .. i]
	if type(f) ~= "table" or type(f.AddMessage) ~= "function" then return nil end
	local info = GetChatWindowInfo or FCF_GetChatWindowInfo
	local name, shown
	if type(info) == "function" then
		local ok, n, _, _, _, _, _, s = pcall(info, i)
		if ok then name, shown = n, s end
	end
	if type(name) ~= "string" or name == "" then name = type(f.name) == "string" and f.name ~= "" and f.name or nil end
	local combat = false
	if type(IsCombatLog) == "function" then
		local ok, res = pcall(IsCombatLog, f)
		combat = ok and res and true or false
	end
	return f, name, (shown or f.isDocked) and true or false, combat
end

local function Trim(text) return (tostring(text):match("^%s*(.-)%s*$")) end

---------------------------------------------------------------------------
-- Chattynator's tabs (1.1.2; from hypertectonic's pull request #47, GitHub #46). Chattynator, a
-- chat addon, moves the game's chat windows into a hidden frame of its own and shows its own
-- windows and tabs in their place (Core/Overrides.lua): a line added to one of the game's windows
-- there is never seen, but for the main one's, whose AddMessage it hooks. Its public API
-- (Chattynator.API, API/Main.lua, the same from its release 151 to 224) is all Olympus uses:
-- GetWindowsAndTabs() (its tabs' names, window by window, a new list at each call) and
-- AddMessageToWindowAndTab(window, tab, text, r, g, b) (a line in that tab). Olympus never makes,
-- names or sets up a tab of Chattynator's, nor its filters; nothing of the game's is called on
-- that path (Chattynator draws the line later, from its own code). While Chattynator answers, its
-- tabs are the chat windows Olympus picks from, by name, looked up at each line as the game's
-- windows are (a tab moved gets the next lines where it is now; removed or renamed, they go back
-- to the main window, with one notice); the game's own windows, hidden, are left out. A tab shows
-- an addon's lines only when its filter lets that addon in (its Tab Settings, Addons, Olympus
-- ticked): Olympus cannot read that filter, so the main window says how each time such a tab is
-- chosen.
---------------------------------------------------------------------------

-- Chattynator's own name for its combat log tab (Core/Initialize.lua): no place for our lines, as
-- the game's combat log is none.
local CHATTY_COMBAT = "COMBAT_LOG"

-- A tab's name as Chattynator shows it: a name that is one of the game's strings shows as that
-- string (its GetTabNameFromName: its first tab, "GENERAL", shows "General", or "Geral" in pt-BR).
local function ChattyLabel(raw) -- gp:lookups
	local shown = _G[raw]
	if type(shown) == "string" and Trim(shown) ~= "" then return shown end
	return raw
end

-- Chattynator's tabs now, in its order: { window, tab, raw (its name as kept), name (as it shows),
-- combat }, each; nil when Chattynator does not answer (not loaded, an API without these two
-- functions, or failing), and then the game's windows are the ones. All of it through pcall: a
-- broken Chattynator, or anything else called Chattynator, is only "not there". A name with a
-- "|" in it is left out: Chattynator's search tab, a passing one, is named with a texture code
-- (Display/Buttons.lua), shown escaped in a list and only showing the lines its search finds.
local function ChattyTabs()
	local ok, list = pcall(function()
		local api = type(Chattynator) == "table" and Chattynator.API or nil
		if type(api) ~= "table" or type(api.GetWindowsAndTabs) ~= "function" or type(api.AddMessageToWindowAndTab) ~= "function" then
			return nil
		end
		local windows = api.GetWindowsAndTabs()
		if type(windows) ~= "table" then return nil end
		local out = {}
		for wi, tabs in ipairs(windows) do
			if type(tabs) == "table" then
				for ti, raw in ipairs(tabs) do
					if type(raw) == "string" and Trim(raw) ~= "" and not raw:find("|", 1, true) then
						out[#out + 1] = { window = wi, tab = ti, raw = raw, name = ChattyLabel(raw), combat = raw == CHATTY_COMBAT }
					end
				end
			end
		end
		return out
	end)
	if ok and type(list) == "table" then return list end
	return nil
end

-- Whether Chattynator's tabs are the chat windows now (the Chat tab's settings, ChatWindow.lua).
function Channels.Chattynator()
	return ChattyTabs() ~= nil
end

-- The tab of `tabs` called `want` (lower case, spaces around it aside), by the name it shows or the
-- one it keeps: the tab, and that name.
local function FindChatty(want, tabs)
	for _, t in ipairs(tabs) do
		if Trim(t.name):lower() == want then return t, t.name end
		if Trim(t.raw):lower() == want then return t, t.raw end
	end
	return nil
end

-- One line to Chattynator's tab (window wi, tab ti). Chattynator names the line's addon after the
-- caller of AddMessageToWindowAndTab (debugstack(2)), and a tab's filter lets it in by that name:
-- this function, of Olympus/Channels.lua, is that caller, so the line is Olympus's. It calls the
-- API itself, and not as its last word: pcall(api.AddMessageToWindowAndTab, ...) would make pcall
-- the caller, `return api.AddMessageToWindowAndTab(...)` a tail call that leaves this frame out,
-- and either one names no addon ("/loadstring"), which a tab letting Olympus in does not show.
local function Deliver(wi, ti, text, r, g, b)
	local api = Chattynator.API
	api.AddMessageToWindowAndTab(wi, ti, text, r, g, b)
	return true
end

local chattyTargets = setmetatable({}, { __mode = "k" })
local function IsChatty(f) return f ~= nil and chattyTargets[f] == true end

-- A Chattynator tab as the lines' target (Show, Say, Intro use it as a chat window): its own
-- AddMessage. A line it fails to take (Chattynator broken, or not ready: its API may print the line
-- first, then fail) goes to the main window, whole: nothing lost, no error.
-- 1.1.6 (WatchChat.ReplacePrinted): a Chattynator tab's target is never asked to change a line.
function Channels.IsChattyTarget(f) return IsChatty(f) end

local function ChattyTarget(t)
	local wi, ti = t.window, t.tab
	local f = { AddMessage = function(_, text, r, g, b)
		if pcall(Deliver, wi, ti, text, r, g, b) then return end
		if DEFAULT_CHAT_FRAME then DEFAULT_CHAT_FRAME:AddMessage(text, r, g, b) end
	end }
	chattyTargets[f] = true
	return f
end

-- The open chat window called `name` (in any case, spaces around it aside): its frame, number and
-- name as the game has it. While Chattynator answers, its tab of that name: a target
-- (ChattyTarget), no number, and its name; the game's windows, hidden, are left out (1.1.2).
function Channels.FindWindow(name)
	if type(name) ~= "string" then return nil end
	local want = Trim(name):lower()
	if want == "" then return nil end
	local tabs = ChattyTabs()
	if tabs then
		local t, as = FindChatty(want, tabs)
		if t and not t.combat then return ChattyTarget(t), nil, as end
		return nil
	end
	for i = 1, MaxWindows() do
		local f, wname, open, combat = WindowAt(i)
		if f and open and not combat and wname and Trim(wname):lower() == want then return f, i, wname end
	end
	return nil
end

local function Quoted(name)
	return '"' .. tostring(name):gsub("|", "||") .. '"'
end

-- This character's choices: tier -> window name.
local function Chosen()
	local all = ns.db and ns.db.chatWindows
	local list = type(all) == "table" and ns.me and all[ns.me]
	return type(list) == "table" and list or nil
end

-- A line of ours ("Olympus: ...") in target f, what ns.Print writes in the main window.
local function Say(f, msg)
	if not f or f == DEFAULT_CHAT_FRAME then return ns.Print(msg) end
	f:AddMessage("|c" .. ns.COLOR .. "Olympus:|r " .. tostring(msg))
end

---------------------------------------------------------------------------
-- The Olympus tab (1.1.1): an open chat window of the game's, not the main one nor the combat
-- log, whose name is "Olympus" (any case, spaces around it aside). Its lines come without the
-- channel's name, each in its channel's colour (Show); anywhere else they keep it. The player
-- makes the tab with the game's own menu (right-click the main tab, Create New Window), and
-- Olympus routes the channels there by name, as /oly chatwindow does: it never makes, names,
-- docks or sets up a chat window. FCF_OpenNewWindow (FloatingChatFrame.lua) writes the window's
-- name, its message groups, the dock's tables and, last, LAST_ACTIVE_CHAT_EDIT_BOX
-- (ChatFrameUtil.SetLastActiveWindow); called from an addon, all of it is written by insecure
-- code, the game's secure chat code reads it next (ChatFrameUtil.ChooseBoxForSend) and /cast,
-- /target, /use or /click typed in the chat box get blocked (with the gamepad UI, the 0.8.5
-- freeze). FCF_NewChatWindow is the game's NAME_CHAT popup that runs it, and a frame's
-- RemoveAllMessageGroups writes its message list. The one call Olympus makes on a game chat
-- window is AddMessage, a secure elevation barrier (ScrollingMessageFrame.lua: it runs as if
-- untainted, what print does on the main window); the rest is read (GetChatWindowInfo,
-- GetChatWindowMessages, GetChatWindowChannels, the frame's own fields).
---------------------------------------------------------------------------

Channels.TAB_NAME = "Olympus"
local TAB_KEY = Channels.TAB_NAME:lower()

function Channels.IsTabName(name)
	return type(name) == "string" and Trim(name):lower() == TAB_KEY
end

-- The Olympus tab open now: its frame, number and name as the game has it, else nil. While
-- Chattynator answers, its tab named Olympus (1.1.2): the game's window of that name is hidden
-- behind Chattynator's, and a line there was never seen (GitHub #46 again, through 1.1.1's tab).
local function FindTab()
	local tabs = ChattyTabs()
	if tabs then
		-- (Its combat log tab, "COMBAT_LOG", is never the one named Olympus.)
		local t, as = FindChatty(TAB_KEY, tabs)
		if t then return ChattyTarget(t), nil, as end
		return nil
	end
	for i = 1, MaxWindows() do
		local f, wname, open, combat = WindowAt(i)
		if f and open and not combat and f ~= DEFAULT_CHAT_FRAME and Channels.IsTabName(wname) then return f, i, wname end
	end
	return nil
end
-- (Read only, for the Chat tab's guided way to the Olympus tab, ChatWindow.lua.)
Channels.FindTab = FindTab

local function IndexOf(f) -- gp:chat-output
	for i = 1, MaxWindows() do
		if _G["ChatFrame" .. i] == f then return i end
	end
	return nil
end

-- The game's own words for its menus (its global strings, in the player's language), else ours.
local function GameWord(value, fallback)
	return type(value) == "string" and value ~= "" and value or fallback
end

-- The main window's tab as the game names it ("General"), where its menu makes a new window.
local function MainTabName()
	for i = 1, MaxWindows() do
		local f, name = WindowAt(i)
		if f and f == DEFAULT_CHAT_FRAME then
			if type(name) == "string" and Trim(name) ~= "" then return (name:gsub("|", "||")) end
			break
		end
	end
	return L.CHATTAB_MAIN_TAB
end
Channels.MainTabName = MainTabName

-- Whether chat window i also shows other chat (Say, Guild, whispers, channels): what the game
-- registers it for, read as Blizzard's ChatFrameOverrides.lua reads it. Neither function is in
-- the API documentation: through pcall, and unknown says nothing.
local function Registers(api, i)
	if type(api) ~= "function" then return false end
	local ok, first = pcall(api, i)
	return ok and first ~= nil
end
local function Mixed(i)
	return i ~= nil and (Registers(GetChatWindowMessages, i) or Registers(GetChatWindowChannels, i))
end

-- "[Olympus], [Captains], [Lords]", each in its channel's colour: the tab's legend.
local function Legend()
	local parts = {}
	for _, tier in ipairs(Channels.ORDER) do
		local c = TIERS[tier].color
		parts[#parts + 1] = ("|cff%02x%02x%02x[%s]|r"):format(math.floor(c[1] * 255 + 0.5), math.floor(c[2] * 255 + 0.5),
			math.floor(c[3] * 255 + 0.5), Label(tier))
	end
	return table.concat(parts, ", ")
end

-- Whether this character was told, in its Olympus tab, what the tab holds (per character, as the
-- choice of windows is). Which Olympus tab (1.1.2): true for the game's, "chatty" for Chattynator's,
-- so a player told in the game's tab before Chattynator is told again in its tab, with the hint
-- of its filter (a new tab of Chattynator's lets no addon in: without it he would see nothing, and
-- not know why). f: the tab's target (nil: the game's).
local function IntroKind(f) return IsChatty(f) and "chatty" or true end
local function IntroSaid(f)
	local all = ns.db and ns.db.chatTabIntro
	return type(all) == "table" and ns.me ~= nil and all[ns.me] == IntroKind(f)
end
local function SetIntroSaid(said, f)
	if not ns.db or not ns.me then return end
	local all = type(ns.db.chatTabIntro) == "table" and ns.db.chatTabIntro or {}
	all[ns.me] = said and IntroKind(f) or nil
	ns.db.chatTabIntro = next(all) ~= nil and all or nil
end

-- A tab of Chattynator's chosen, f its target (1.1.2): what the tab shows is its filter's call,
-- which Olympus cannot read; so the main window, which shows, says how to let Olympus in.
local function FilterHint(f, name)
	if IsChatty(f) then ns.Print(L.CHATTY_FILTER:format(Quoted(name))) end
end

-- Said in the Olympus tab f (chat window i): the Olympus chats show there, the legend of their
-- colours, and, when the tab shows other chat too, how to have them alone there. In Chattynator's
-- tab (1.1.2) the tab may not show it (its filter): the main window says how to let Olympus in.
local function Intro(f, i, name)
	SetIntroSaid(true, f)
	Say(f, L.CHATTAB_HERE:format(Legend()))
	if IsChatty(f) then
		FilterHint(f, name or Channels.TAB_NAME)
	elseif Mixed(i or IndexOf(f)) then
		Say(f, L.CHATTAB_MIXED:format(GameWord(CHAT_CONFIGURATION, L.CHATTAB_SETTINGS)))
	end
end

-- The frame a channel's lines go to (a chat window, or a Chattynator tab's target, 1.1.2), and the
-- chosen window's name as the game has it (nil for the main window): its chosen window while it is
-- open, else the main one. A window closed or renamed is said once. The Olympus tab (1.1.1): chosen
-- and never seen this session (the one click made the choice before the player made the tab), the
-- main window says once that the chats wait for it, not that it is gone; the first time it takes
-- the lines for this character, it says so first.
function Channels.Frame(tier) -- gp:chat-output
	local chosen = Chosen()
	local name = chosen and chosen[tier]
	if type(name) == "string" then
		local key = Trim(name):lower()
		local f, i, wname
		if Channels.IsTabName(name) then f, i, wname = FindTab() end
		if not f then f, i, wname = Channels.FindWindow(name) end
		if f then
			gone[key] = nil
			found[key] = true
			if f == DEFAULT_CHAT_FRAME then return f end
			if Channels.IsTabName(wname) and not IntroSaid(f) then Intro(f, i, wname) end
			return f, wname
		end
		if not gone[key] then
			gone[key] = true
			if Channels.IsTabName(name) and not found[key] then
				ns.Print(L.CHATTAB_WAITING)
			else
				ns.Print(L.CHATWIN_GONE:format(Quoted(name)))
			end
		end
	end
	return DEFAULT_CHAT_FRAME
end

-- This character's choices, made writable.
local function Choices()
	ns.db.chatWindows = type(ns.db.chatWindows) == "table" and ns.db.chatWindows or {}
	local list = type(ns.db.chatWindows[ns.me]) == "table" and ns.db.chatWindows[ns.me] or {}
	ns.db.chatWindows[ns.me] = list
	return list
end

-- One click (the Chat tab's settings, or /oly chatwindow tab): the three channels to the
-- Olympus tab, for this character, even a channel its rank does not read yet (a promotion keeps
-- it there). The tab open: said in the main window, and in the tab (Intro). Not made yet: how to
-- make it, with the game's own words for its menus (with Chattynator, how in Chattynator, 1.1.2);
-- the lines stay in the main window meanwhile, and land in the tab the moment it exists.
-- /oly chatwindow main undoes it. Returns true, "open" | "waiting".
function Channels.SetupTab()
	if not ns.db or not ns.me then return false, "none" end
	local list, labels = Choices(), {}
	for _, tier in ipairs(Channels.ORDER) do
		list[tier] = Channels.TAB_NAME
		labels[#labels + 1] = "[" .. Label(tier) .. "]"
	end
	wipe(gone)
	local f, i, wname = FindTab()
	if f then
		found[TAB_KEY] = true
		ns.Print(L.CHATTAB_SET:format(table.concat(labels, ", ")))
		Intro(f, i, wname)
		ns.Fire("CHAT_SETTINGS_CHANGED")
		return true, "open"
	end
	found[TAB_KEY] = nil
	SetIntroSaid(false) -- (the tab the player makes now says what it holds)
	if ChattyTabs() then
		ns.Print(L.CHATTY_STEPS)
	else
		ns.Print(L.CHATTAB_STEPS:format(MainTabName(), GameWord(NEW_CHAT_WINDOW, L.CHATWIN_NEW),
			GameWord(CHAT_CONFIGURATION, L.CHATTAB_SETTINGS)))
	end
	ns.Fire("CHAT_SETTINGS_CHANGED")
	return true, "waiting"
end

-- The Olympus tab there at last, after a click that already sent the channels to it (with
-- Chattynator, 1.1.2: SetupTab ran at the click, "waiting"; the Chat tab reads Chattynator's tabs,
-- ChatWindow.lua). Said as SetupTab says it, once, and nothing chosen again: the channels still
-- going there (one the player moved since stays where he put it), and not at all when a line got
-- there first (its intro said it then) or none goes there now. Returns true when said.
function Channels.TabArrived()
	if not ns.db or not ns.me then return false end
	local chosen = Chosen()
	if not chosen then return false end
	local labels = {}
	for _, tier in ipairs(Channels.ORDER) do
		if Channels.IsTabName(chosen[tier]) then labels[#labels + 1] = "[" .. Label(tier) .. "]" end
	end
	if #labels == 0 then return false end
	local f, i, wname = FindTab()
	if not f or IntroSaid(f) then return false end
	gone[TAB_KEY], found[TAB_KEY] = nil, true
	ns.Print(L.CHATTAB_SET:format(table.concat(labels, ", ")))
	Intro(f, i, wname)
	ns.Fire("CHAT_SETTINGS_CHANGED")
	return true
end

-- "open": a channel of this character's goes to the Olympus tab, and it is open; "waiting":
-- chosen, not open (not made yet, closed or renamed); "none".
function Channels.TabState()
	local chosen = Chosen()
	if not chosen then return "none" end
	for _, tier in ipairs(Channels.ORDER) do
		if Channels.IsTabName(chosen[tier]) then return FindTab() and "open" or "waiting" end
	end
	return "none"
end

-- The window this character chose for a channel's lines (its name as chosen), nil for the main
-- one. (Read only: the Chat tab leaves its Olympus tab line out for a player who picked a window
-- of his own, ChatWindow.lua.)
function Channels.ChosenWindow(tier)
	local chosen = Chosen()
	local name = chosen and chosen[tier]
	return type(name) == "string" and name or nil
end

-- The chat windows open now but the main one and the combat log, { index, name } each in their
-- order: the ones the Chat tab's settings offer a channel, picked by number as /oly chatwindow
-- <number> picks them (read only, as WindowAt reads them). While Chattynator answers (1.1.2), its
-- tabs but its combat log instead, { name, raw } each (no number: Channels.ChooseTab picks them by
-- name); the game's windows are hidden behind them.
function Channels.OpenWindows()
	local out = {}
	local tabs = ChattyTabs()
	if tabs then
		for _, t in ipairs(tabs) do
			if not t.combat then out[#out + 1] = { name = t.name, raw = t.raw } end
		end
		return out
	end
	for i = 1, MaxWindows() do
		local f, name, open, combat = WindowAt(i)
		if f and open and not combat and name and f ~= DEFAULT_CHAT_FRAME then out[#out + 1] = { index = i, name = name } end
	end
	return out
end

-- "[Olympus] main window, [Captains] "Olympus"" for /oly chatwindow and /oly status.
function Channels.WindowStatus()
	local chosen = Chosen() or {}
	local parts = {}
	for _, tier in ipairs(Channels.ORDER) do
		local name = chosen[tier]
		local where = L.CHATWIN_MAIN_NAME
		if type(name) == "string" then
			where = Quoted(name) .. (Channels.FindWindow(name) and "" or " " .. L.CHATWIN_GONE_TAG)
		end
		parts[#parts + 1] = "[" .. Label(tier) .. "] " .. where
	end
	return table.concat(parts, ", ")
end

-- A window by number or by name: frame, name, or nil and why ("combat"). While Chattynator
-- answers (1.1.2), its tab by name alone (a tab called "2" is that tab; the game's window 2 is
-- hidden), its combat log refused as the game's is.
local function PickWindow(word)
	local tabs = ChattyTabs()
	if tabs then
		local t, as = FindChatty(Trim(word):lower(), tabs)
		if not t then return nil end
		if t.combat then return nil, nil, "combat" end
		return ChattyTarget(t), as
	end
	local n = tonumber(word)
	if n and n == math.floor(n) and n >= 1 and n <= MaxWindows() then
		local f, name, open, combat = WindowAt(n)
		if f and open and name then
			if combat then return nil, nil, "combat" end
			return f, name
		end
		return nil
	end
	local f, _, name = Channels.FindWindow(word)
	if f then return f, name end
	-- (The combat log is left out of FindWindow: say why rather than "not found".)
	for k = 1, MaxWindows() do
		local cf, cname, open, combat = WindowAt(k)
		if cf and open and combat and cname and cname:lower() == tostring(word):lower() then return nil, nil, "combat" end
	end
	return nil
end

-- Chattynator's tabs, "General", "Olympus", ..., for a line in chat (its combat log left out).
local function ChattyNames(tabs)
	local names = {}
	for _, t in ipairs(tabs) do
		if not t.combat then names[#names + 1] = Quoted(t.name) end
	end
	return #names > 0 and table.concat(names, ", ") or "-"
end

-- The channels `tiers` to the window f called `name` (nil: the main one), for this character, said
-- in the main window and in that window (the Olympus tab says what it holds instead; a tab of
-- Chattynator's, how to let Olympus in). /oly chatwindow's and ChooseTab's own end.
local function Choose(f, name, tiers)
	local list = Choices()
	local labels = {}
	for _, tier in ipairs(tiers) do
		list[tier] = name
		labels[#labels + 1] = "[" .. Label(tier) .. "]"
	end
	if next(list) == nil then ns.db.chatWindows[ns.me] = nil end
	if next(ns.db.chatWindows) == nil then ns.db.chatWindows = nil end
	wipe(gone)
	ns.Fire("CHAT_SETTINGS_CHANGED")
	if not name then
		ns.Print(L.CHATWIN_MAIN:format(table.concat(labels, ", ")))
		return true
	end
	found[Trim(name):lower()] = true
	local msg = L.CHATWIN_SET:format(table.concat(labels, ", "), Quoted(name))
	ns.Print(msg)
	-- And in that window, to show where they land; the Olympus tab says what it holds instead.
	if Channels.IsTabName(name) then
		Intro(f, nil, name)
	else
		Say(f, msg)
		FilterHint(f, name)
	end
	return true
end

-- One channel to Chattynator's tab called `name` (1.1.2), for the Chat tab's settings, which pick
-- its tabs by name: in /oly chatwindow's words a tab called "main" would be the main window. Said
-- as /oly chatwindow says it. Returns true, or false (Chattynator not there, no such tab, its
-- combat log).
function Channels.ChooseTab(name, tier)
	if not ns.me or not TIERS[tier] or type(name) ~= "string" then return false end
	local tabs = ChattyTabs()
	if not tabs then return false end
	local t, as = FindChatty(Trim(name):lower(), tabs)
	if not t or t.combat then return false end
	return Choose(ChattyTarget(t), as, { tier })
end

local MAIN_WORDS = { main = true, default = true, principal = true }
local ALL_WORDS = { all = true, todos = true }
local TAB_WORDS = { tab = true, aba = true }

-- /oly chatwindow <number | name | main | tab> [olympus | captains | lords]
function Channels.ChooseWindow(input)
	input = tostring(input or ""):match("^%s*(.-)%s*$")
	if input == "" then
		ns.Print(L.CHATWIN_NOW:format(Channels.WindowStatus()))
		ns.Print(L.CHATWIN_USAGE)
		return false
	end
	if not ns.me then return false end
	-- tab (or aba): the Olympus tab, made already or not (1.1.1). Before any window's name, as main.
	if TAB_WORDS[input:lower()] then return Channels.SetupTab() end
	-- The whole text first (a window may be called "Olympus Lords"), then a channel at its end.
	local target, tiers = input, Channels.ORDER
	if not MAIN_WORDS[input:lower()] and not PickWindow(input) then
		local head, last = input:match("^(.-)%s+(%S+)$")
		if head and head ~= "" then
			if ALL_WORDS[last:lower()] then
				target = head
			elseif Channels.TierForWord(last) then
				target, tiers = head, { Channels.TierForWord(last) }
			end
		end
	end
	local f, name, why
	if not MAIN_WORDS[target:lower()] then
		f, name, why = PickWindow(target)
		if not f then
			if why == "combat" then
				ns.Print(L.CHATWIN_COMBATLOG)
			else
				-- (With Chattynator, its tabs by name, and how to make one there, 1.1.2.)
				local tabs = ChattyTabs()
				if tabs then
					ns.Print(L.CHATTY_NOT_FOUND:format(Quoted(target), ChattyNames(tabs)))
					return false
				end
				local open = {}
				for i = 1, MaxWindows() do
					local wf, wname, isOpen, combat = WindowAt(i)
					if wf and isOpen and not combat and wname then open[#open + 1] = i .. " " .. Quoted(wname) end
				end
				local menu = type(NEW_CHAT_WINDOW) == "string" and NEW_CHAT_WINDOW ~= "" and NEW_CHAT_WINDOW or L.CHATWIN_NEW
				ns.Print(L.CHATWIN_NOT_FOUND:format(Quoted(target), #open > 0 and table.concat(open, ", ") or "-", menu))
			end
			return false
		end
		if f == DEFAULT_CHAT_FRAME then name = nil end -- the main window: nothing to remember
	end
	return Choose(f, name, tiers)
end

-- AddMessage on the channel's output target (what print does on the main one), using
-- Chattynator's public API for its tabs: nothing of Blizzard's is replaced or hooked. In the
-- Olympus tab without the channel's name (1.1.1): the line's colour tells the channels apart, and
-- the tab's first line gave the legend.
-- 1.1.6: a deleted line as the game's chat window shows it in its place (WatchChat.ReplacePrinted):
-- the name greyed (still a player link), "[deleted by a moderator]", no mark and no words.
function Channels.FormatDeleted(tier, sender, guild, bare, line)
	local name = "|cff9d9d9d" .. (ns.DisplayName(sender) or "?") .. "|r"
	return (bare and "" or Channels.Tag(tier) .. " ") .. Channels.GroupTag(tier, line) .. "|Hplayer:" .. (ns.TellName(sender) or "?") .. "|h[" .. name .. "]|h <"
		.. tostring(guild or "?"):gsub("|", "||") .. ">: |cff9d9d9d" .. L.WATCHCHAT_DELETED .. "|r"
end

-- (1.5.9: tagged, the gamepad pass's ledger saw this print untagged: a line in a chat window, chat-output.)
local function Show(tier, sender, guild, class, text, id, e) -- gp:chat-output
	local f, wname = Channels.Frame(tier)
	if not f then return end
	local c = TIERS[tier].color
	local bare = f ~= DEFAULT_CHAT_FRAME and Channels.IsTabName(wname)
	local line = Channels.FormatLine(tier, sender, guild, class, Channels.Relink(text), bare, e)
	f:AddMessage(line, c[1], c[2], c[3])
	-- 1.1.6: what was printed where, so a moderator's deletion can replace it (WatchChat.lua).
	local WC = ns.WatchChat
	if WC and WC.NotePrinted then WC.NotePrinted(tier, sender, guild, id, text, f, line, Channels.FormatDeleted(tier, sender, guild, bare, e)) end
end

-- 1.1.6: each line keeps its id (M1's, or ours for our echo), so a moderator's deletion names it
-- (WatchChat.lua); lines kept before 1.1.6 have none and are found by their words alone.
-- 1.5.9: an [Olympus] line where names split keeps its ruleset as it came (Channels.LineRoom): kind,
-- its writer's (false: unknown), to, the one it was sent to, and sid, an unknown writer's server id.
local function AddHistory(tier, e)
	local list = Store(tier)
	local entry = { t = ns.Now(), sender = e.sender, guild = e.guild, class = e.class, text = e.text, mine = e.mine, id = e.id,
		kind = e.kind, to = e.to, sid = e.sid }
	list[#list + 1] = entry
	while #list > HISTORY do table.remove(list, 1) end
	return entry
end

-- 1.1.6: the kept lines themselves, for WatchChat's deletions (none of the checks History makes).
function Channels.RawHistory(tier)
	if not TIERS[tier] or type(ns.rdb) ~= "table" then return {} end
	return Store(tier)
end

-- Every line kept goes through here, whether it is then shown, muted or held back by the flood
-- guard: into the history the Chat tab shows (CHAT_CHANGED) and, from someone else, already
-- checked and sanitized, to a companion reading along (CHAT_LINE, for
-- OlympusBridge.RegisterChatObserver); and every one, ours too, to the Companion's chat record
-- (ns.RecordChat, OlympusBridge.RegisterChatRecorder). The mute and the flood guard only decide
-- what this chat frame shows.
-- 1.2.5.1: the senders this session heard on the Olympus channels and the guild their line
-- spoke for (PlayerMenu.KnownOlympus: an Olympus player, whatever the signed boundary lets
-- Data.ClaimGuild record). Bounded: past SPOKE_MAX it starts again.
Channels.SPOKE_MAX = 2000
local spoke, spokeCount = {}, 0
function Channels.SpokeFor(name)
	if type(name) ~= "string" or name == "" then return nil end
	return spoke[ns.Fold(ns.FullName(name))]
end

-- room (1.5.9): the line's ruleset as filed (Channels.Receive's File, or our own as sent), or nil. The
-- entry kept rides in CHAT_LINE, so a view counts it under its ruleset (ChatWindow's unread counts).
local function Keep(tier, sender, guild, class, text, mine, id, room)
	if not mine and type(sender) == "string" and type(guild) == "string" then
		local key = ns.Fold(ns.FullName(sender))
		if spoke[key] == nil then
			spokeCount = spokeCount + 1
			if spokeCount > Channels.SPOKE_MAX then wipe(spoke); spokeCount = 1 end
		end
		spoke[key] = guild
	end
	local e = AddHistory(tier, { sender = sender, guild = guild, class = class, text = text, mine = mine or nil, id = tonumber(id),
		kind = room and room.kind, to = room and room.to, sid = room and room.sid })
	ns.Fire("CHAT_CHANGED", tier)
	if not mine then ns.Fire("CHAT_LINE", tier, sender, text, e) end
	-- Every line kept, ours too (our echo, a part that left): the Companion's chat record (Bridge.lua).
	if ns.RecordChat then ns.RecordChat(tier, sender, text, mine == true) end
	return e
end

local function Accept(tier, sender, guild, class, text, mine, id, room)
	local e = Keep(tier, sender, guild, class, text, mine, id, room)
	if not Channels.GroupVisible(tier, e, mine) then return false, "group" end
	if Muted()[tier] then return false, "muted" end
	Show(tier, sender, guild, class, text, id, e)
	stats.shown = stats.shown + 1
	return true, "ok"
end

-- The lines of a channel we may read (for a future Channels view, with CHAT_CHANGED). None
-- while the chats are off on this client (1.1): lines kept before that don't show either.
-- 1.2.3: memo (optional, the Chat tab's: ChatWindow.offMemo), line -> left out, as this caller asked
-- last; the caller empties it whenever what a moderator's word rests on may have changed (its era).
-- A line already asked about is not asked again: each redraw of a busy channel asked about them all.
function Channels.History(tier, memo)
	if not Channels.CanUse(tier) or not Channels.ChatOn() then return {} end
	local list = Store(tier)
	if ns.SharedToolsActive() then
		local enrolled = {}
		for _, e in ipairs(list) do
			if ns.SharedGuildAllowed(e.guild) then enrolled[#enrolled + 1] = e end
		end
		list = enrolled
	end
	-- 1.1: lines kept before the moderators took their writer off leave the view too (net-off).
	local M = ns.Moderation
	if not (M.Any and M.Any()) then return list end
	local out = {}
	for _, e in ipairs(list) do
		local off = memo and memo[e]
		if off == nil then
			off = M.Hides(e.sender, e.guild) and true or false
			if memo then memo[e] = off end
		end
		if not off then out[#out + 1] = e end
	end
	return out
end

---------------------------------------------------------------------------
-- Sending
---------------------------------------------------------------------------

local function Locked()
	return C_ChatInfo and C_ChatInfo.InChatMessagingLockdown and C_ChatInfo.InChatMessagingLockdown() and true or false
end

-- Returns ok, reason. Every refusal tells the player why. A line sent unmutes its channel in the
-- chat frame (/ol typed in chat), unless keepMute: the chat window (1.1.1) shows a channel muted
-- in chat and writes in it without bringing it back there.
-- to (1.5.9): the ruleset an [Olympus] line is for, the Chat tab's box's alone (Channels.SendTo):
-- /ol typed in the game's chat goes to everyone whatever the picker shows.
function Channels.Send(tier, text, now, keepMute, to)
	local t = TIERS[tier]
	if not t then return false, "tier" end
	if not ns.IsMember() then
		ns.Print(ns.MembersOnlyText())
		return false, "member"
	end
	if not ns.SharedToolsHere() then
		local _, reason = ns.SharedToolsDenial()
		ns.Print(reason or L.FEDERATION_TOOLS_LOCKED)
		return false, "federation"
	end
	if not Channels.CanUse(tier) then
		ns.Print(L[t.deny]:format(Label(tier)))
		return false, "rank"
	end
	-- The chats off on this client (1.1): nothing leaves. Never answered: the page asks.
	if not Channels.ChatOn() then
		if ns.db.addonChat == nil then
			ns.Print(L.CHAT_OFF_UNANSWERED)
			if ns.Consent and ns.Consent.Ask then ns.Consent.Ask("chat") end
		else
			ns.Print(L.CHAT_OFF)
		end
		return false, "off"
	end
	-- 1.1: the moderators took this character off the chats (net-off, Moderation.lua).
	local off = ns.Moderation.SelfOff and ns.Moderation.SelfOff()
	if off then
		ns.Print(ns.Moderation.YouText(off))
		return false, "netoff"
	end
	-- 1.1.6: a moderator's timeout (WatchChat.lua): refused, and told who (the role), until when, why;
	-- and a chat warning's pause or hold ("paused", ChatStrikes.lua), before any word is read.
	local WC = ns.WatchChat
	if WC and WC.RefuseSend then
		local b, why = WC.RefuseSend()
		if b then return false, why or "timeout" end
	end
	-- The chat warnings (the author, 2026-10-19): a word of their list in what he typed is never
	-- sent (refused here, before the privacy warning and in a lockdown too). Read on the raw line:
	-- SanitizeChat drops the separator of a reply's quote. A quote alone holding one goes without it.
	if WC and WC.RefuseSevere then
		local severe, body = WC.RefuseSevere(text, tier)
		if severe then return false, severe end
		text = body or text
	end
	-- (1.5.4) A link's token typed by hand ([Name](item:.../colour), Codec.UnpackLinks) is the link it
	-- names on every other client: here too, so our own line is what the others see.
	text = Codec.UnpackLinks(Codec.SanitizeChat(text))
	if text == "" then
		ns.Print(L.CHAN_USAGE:format(t.slash, Label(tier)))
		return false, "empty"
	end
	if Locked() then
		ns.Print(L.CHAN_LOCKDOWN)
		return false, "lockdown"
	end
	now = now or GetTime()
	if now - lastSend < SEND_GAP then
		ns.Print(L.CHAN_TOO_FAST)
		return false, "fast"
	end
	if not ns.Comm.ChannelReady() then
		ns.Print(L.CHAN_NOT_READY)
		return false, "ready"
	end
	-- The first line in each channel waits for the player's OK: nothing is private there, and
	-- they are told so before anything leaves (Channels.Confirm sends it). The warning holds the
	-- channel it named too (GitHub #34).
	if not Warned()[tier] then
		-- (1.5.9's review) And the audience it named: on Forever a realm key changes who reads a line, not
		-- the channel's name (Comm.ChannelSpec).
		local audience = ns.Comm.Audience()
		ns.ShowDialog("OLYMPUS_CHAT_PRIVACY", Label(tier), audience, { tier = tier, text = text, channel = ns.Comm.ChannelName(),
			audience = audience, keepMute = keepMute or nil, to = to })
		return false, "confirm"
	end
	local guild = GetGuildInfo("player")
	local class = ns.Roster.ClassCode(UnitClass and select(2, UnitClass("player")))
	-- Classes without a 2 letter code travel without a class (the decoder only takes 2 letters).
	if not class:match("^%u%u$") then class = "" end
	local parts, cut = Codec.SplitChat(text, Codec.ChatBudget(guild, class), Codec.CHAT_PARTS)
	if ns.Comm.ChatRoom() < #parts then
		ns.Print(L.CHAN_BUSY)
		return false, "busy"
	end
	if cut then ns.Print(L.CHAN_TRUNCATED) end
	if Muted()[tier] and not keepMute then
		Muted()[tier] = nil
		ns.Print(L.CHAN_UNMUTED:format(Label(tier)))
		ns.Fire("CHAT_SETTINGS_CHANGED")
	end
	lastSend = now
	local failed, sentParts = false, 0
	local line = {} -- (its parts in the lane, for Comm.DropLine)
	-- (1.5.9) Where names split, an [Olympus] line says its ruleset in its id (Codec.EncodeChat): for
	-- this character's own alone when the Chat tab's box asked so (`to`: its picker shows it, the box
	-- says so), else for everyone, by a writer of ours (`from`). Our echo is kept as ours.
	local own = tier == "A" and ns.splitNames and Channels.MyKind() or nil
	to = own and ROOMS[to] and to == own and to or nil
	local from = not to and own or nil
	local room = tier == "A" and ns.splitNames and { kind = own or false, to = to } or nil
	-- Its id keeps two digits then: a long line's parts within one hundred, so they read as consecutive
	-- ids everywhere (WatchChat.RefsFor takes a line's parts so: 299 then 200 would be two lines).
	local function Fit() if (to or from) and nextId % 100 + #parts > 99 then nextId = nextId + 99 - nextId % 100 end end
	Fit()
	-- (1.6.0.1, the review of PR #114) A reader keeps a part's key (its writer, id and text) DedupeWindow,
	-- 1,320 s, and that id keeps two digits there: a hundred parts in 22 minutes and the next went out on
	-- the id of the first, so the same short text again ("gz") was dropped by every reader as seen (120 s
	-- before 1.6.0). A line takes the next ids none of whose parts went out with the same id and text (mine)
	-- within twice the window (a reader's key counts from its first copy, which may come a window late),
	-- one turn of the ids at most: past it, the same text that often is a flood and keeps the ids it had.
	local reuse, turn, first = 2 * DedupeWindow(), (to or from) and 100 or 10000, nextId
	local function Reused()
		for i, part in ipairs(parts) do
			local at = mine[Codec.ChatWireId((nextId + i) % 10000, tier, to, from) .. "#" .. Codec.SanitizeChat(part)]
			if at and now - at < reuse then return true end
		end
		return false
	end
	for _ = 1, turn do
		if not Reused() then first = nil break end
		nextId = (nextId + 1) % 10000
		Fit()
	end
	if first then nextId = first end
	-- A queued line can wait several seconds. Recheck the actual server roster, consent and
	-- moderation immediately before every part leaves; a demoted/offline writer sends no tail.
	local function SendGuard()
		return guild == GetGuildInfo("player") and Channels.CanUse(tier) and Channels.ChatOn()
			and not (ns.Moderation.SelfOff and ns.Moderation.SelfOff())
			and not (WC and WC.SelfTimeout and WC.SelfTimeout()) -- (1.1.6: a part still queued when a timeout came)
	end
	for _, part in ipairs(parts) do
		-- why (Comm.SendChat): "moved" the channel changed before it left (GitHub #34: it goes to
		-- neither channel), "late", "failed" or "left". Told once per line, at its first part not
		-- sent, and CHAT_SEND_FAILED(tier, why, text, sentParts) with the whole line, so a window
		-- can offer it back (sentParts: its parts that had already left). The parts are sent in
		-- order, and those after the first not sent are dropped from the lane then (1.1.1: the
		-- others would read the line without its start, and sentParts would not be the count of
		-- what left).
		local id = Codec.ChatWireId(NextId(), tier, to, from) -- (the id the others read back, ours too)
		local function done(sent, why)
			if not sent then
				if failed then return end
				failed = true
				why = why or "failed"
				ns.Comm.DropLine(line, why)
				if why == "moved" then
					stats.moved = stats.moved + 1
					-- (A long line whose start had left: that part went out on the old channel.)
					if sentParts > 0 then
						ns.Print(L.CHAN_MOVED_PART:format(Label(tier), sentParts, #parts))
					else
						ns.Print(L.CHAN_MOVED:format(Label(tier)))
					end
				else
					ns.Print(L.CHAN_SEND_FAILED:format(Label(tier)))
				end
				ns.Fire("CHAT_SEND_FAILED", tier, why, text, sentParts)
				return
			end
			sentParts = sentParts + 1
			stats.sent = stats.sent + 1
			Accept(tier, ns.me, guild, class ~= "" and class or nil, part, true, id, room) -- our echo: exactly what the others see
		end
		-- Kept a while: when this line comes back from the channel it is ours, whatever form
		-- the server gave our name in (a line shown twice to its author otherwise).
		mine[id .. "#" .. Codec.SanitizeChat(part)] = now
		local msg = Codec.EncodeChat(tier, guild, id, class, part, to, from)
		if not msg or ns.Comm.SendChat(msg, done, line, SendGuard) == false then
			done(false)
			break -- (the parts before it left the lane with it)
		end
	end
	return true, "ok"
end

-- The warning's answer, with the line it held (with the gamepad UI too: it rides in the
-- window's data). Send: that channel counts as warned and the line goes through Channels.Send
-- again, every check with it. Cancel, Escape or another window taking its place: not sent.
-- The channel or its audience changed while the warning waited (a new realm key, GitHub #34; on
-- Forever a key changes the audience alone, 1.5.9's review): the line was written for the audience
-- the warning named, so it is not sent, and the channel is not counted as warned (the new audience
-- was never shown); the player is told, as for a line dropped from the lane. Out of an Olympus guild
-- by then, or on no channel (1.1.1): no channel change, Channels.Send's own refusal says why, and
-- nothing counts as warned.
function Channels.Confirm(data, send)
	if type(data) ~= "table" or not TIERS[data.tier] or data.answered then return end
	data.answered = true
	if not send then
		ns.Print(L.CHAN_WARN_NOT_SENT)
		return
	end
	local channel = ns.Comm.ChannelName()
	if not ns.IsMember() or channel == nil then return Channels.Send(data.tier, data.text, nil, data.keepMute, data.to) end
	-- (1.5.9's review) The audience it named, too: on Forever a key cleared while the warning was open (K7)
	-- keeps the channel's name and turns the chat hall on, and a line confirmed for a key holder's audience
	-- went out as plain text in the public channel.
	if data.channel ~= channel or (data.audience ~= nil and data.audience ~= ns.Comm.Audience()) then
		stats.moved = stats.moved + 1
		ns.Print(L.CHAN_MOVED:format(Label(data.tier)))
		ns.Fire("CHAT_SEND_FAILED", data.tier, "moved", data.text, 0)
		return false, "moved"
	end
	Warned()[data.tier] = true
	return Channels.Send(data.tier, data.text, nil, data.keepMute, data.to)
end

StaticPopupDialogs["OLYMPUS_CHAT_PRIVACY"] = {
	text = L.CHAN_WARN_ASK,
	button1 = SEND_LABEL or "Send",
	button2 = CANCEL or "Cancel",
	OnAccept = function(self, data) ns.SafeCall("chat warning", Channels.Confirm, data or (self and self.data), true) end,
	OnCancel = function(self, data) ns.SafeCall("chat warning", Channels.Confirm, data or (self and self.data), false) end,
	timeout = 0,
	whileDead = true,
	hideOnEscape = true,
	preferredIndex = 3,
}

---------------------------------------------------------------------------
-- Receiving
---------------------------------------------------------------------------

local function LogDrop(sender, m, reason, now)
	if lastLog[sender] and now - lastLog[sender] < LOG_GAP then return end
	lastLog[sender] = now
	ns.Log("chat [%s] from %s <%s> dropped: %s", m.tier, sender, m.guild, reason)
end

local function Ignored(sender)
	local api = C_FriendList and C_FriendList.IsIgnored
	if not api then return false end
	local ok, res = pcall(api, ns.DisplayName(sender))
	return ok and res == true
end

-- Flood guard per channel, so [Olympus] traffic never silences [Captains] or [Lords]. Once a
-- channel is half full, a sender who already had FAIR_SHARE lines in it waits: one or two
-- spammers can't take the whole minute from everyone else.
local function Flooded(tier, sender, now)
	local list = recent[tier] or {}
	recent[tier] = list
	local mine = 0
	for i = #list, 1, -1 do
		if now - list[i].t > 60 then
			table.remove(list, i)
		elseif list[i].sender == sender then
			mine = mine + 1
		end
	end
	if #list >= MAX_SHOWN_PER_MINUTE or (#list >= MAX_SHOWN_PER_MINUTE / 2 and mine >= FAIR_SHARE) then return true end
	list[#list + 1] = { t = now, sender = sender }
	return false
end

-- What the flood guard kept off the chat is said, never silent: at most one line a minute,
-- "[Olympus] 12, [Captains] 3", where most of those lines would have shown, telling where they
-- are and how many lines the history keeps. Called on each line held, by a timer once the
-- notice is due, and by the housekeeping. Returns true when it printed.
function Channels.FloodNotice(now)
	now = now or GetTime()
	if not heldSince then return false end
	local due = math.max(heldSince + NOTICE_WAIT, lastNotice + NOTICE_GAP)
	if now < due then
		if not noticeTimer then
			noticeTimer = true
			ns.After(due - now + 0.1, "flood notice", function()
				Channels.FloodNotice()
				noticeTimer = false
			end)
		end
		return false
	end
	local parts, most, where = {}, 0, nil
	for _, tier in ipairs(Channels.ORDER) do
		local n = held[tier]
		if n then
			parts[#parts + 1] = "[" .. Label(tier) .. "] " .. n
			if n > most then most, where = n, tier end
		end
	end
	wipe(held)
	heldSince, lastNotice = nil, now
	if not where then return false end
	Say(Channels.Frame(where), L.CHAN_FLOOD_NOTICE:format(table.concat(parts, ", "), HISTORY))
	return true
end

local function Held(tier, now)
	held[tier] = (held[tier] or 0) + 1
	heldSince = heldSince or now
	Channels.FloodNotice(now)
end

local function Bump(t, key) t[key] = (t[key] or 0) + 1 end

-- (TagFollow.lua) A line only a BattleTag's follow keeps out (Admit, below).
local function Evidence(sender, kind, source)
	local TF = ns.TagFollow
	if type(TF) == "table" and not TF.missing and type(TF.Evidence) == "function" then ns.SafeCall("tag follow evidence", TF.Evidence, sender, kind, source) end
end

-- (1.5.5) One player, one key, however the server stamped him. Where names split (Forever) a name
-- is one across its realm family, and one line comes stamped two ways: the channel's text with one
-- sub-realm, the relay's copy with the sub-realm of the client that heard it (a player's /oly bug of
-- 2026-11-10: one guildmate's lines under two stamps a minute apart). Keyed as stamped, the second copy
-- was a new line (shown twice, our own coming back shown again) and took a rate token of a second
-- bucket. A name of another family, or anywhere names do not split, stays as it is.
local function Person(sender)
	if not ns.splitNames or type(sender) ~= "string" then return sender end
	local base, realm = sender:match("^(.+)%-([^%-]+)$")
	if not realm then return sender end
	if realm == ns.realm then return base end
	local family = ns.ForeverFamily and ns.ForeverFamily(realm)
	if family then
		return family == (ns.ForeverFamily(ns.realm) or ns.OwnForeverFamily()) and base or (base .. "-" .. family)
	end
	return sender
end
Channels.Person = Person

-- 1.2: the checks a line from another player passes before it may show, in Receive's order, one
-- code shared with the Blood Arena's fight rooms (ArenaChat.lua, EC) rather than a copy:
--   Channels.Admit(sender, guild, text, now, o) -> ok, reason
-- sender: as the server stamps it ("Name-Realm"); guild: the Olympus guild the line speaks for
-- (the caller checked it is one); text: the line, sanitized; now: GetTime() by default.
-- o, each optional (an Olympus channel's line passes none of them but tier and id):
--   tier     an Olympus channel ("A", "C", "L"): our own rank must reach it (reason "tier");
--   id       the line's id: our own echo ("own") and a line heard twice ("dup");
--   level    the verified level the sender needs (the tier's by default, else 1; 0: none);
--   buckets, seen, mine, stats: a room's own rate buckets, lines heard, own lines and counters
--            (the channels' by default);
--   where    the log's label for a dropped line (the tier by default).
--   chat, line (1.1.6) the chat's key and the line's id, for a deleted line's tombstone (WatchChat).
--   evidence a chat line the sender's own Olympus addon sent (M1, M2, EC): one hidden only by his
--            BattleTag's follow tells TagFollow.Evidence he still chats.
-- A refusal's reason: "netoff", "timeout" (1.1.6, a moderator's), "tier", "ignored", "own", "dup",
-- "deleted" (1.1.6, a late copy of a deleted line), "rate", "forged", "rank", "unverified", or
-- "filtered" (a line the player's block terms hide: the caller keeps it or not).
function Channels.Admit(sender, guild, text, now, o)
	o = o or {}
	now = now or GetTime()
	sender = ns.FullName(sender)
	local who = Person(sender)
	local st = o.stats or stats
	local m = { tier = o.where or o.tier or "?", guild = guild }
	-- 1.1: a name the moderators took off (net-off, Moderation.lua): not shown, not kept.
	local off, offOn, offVia
	if ns.Moderation.Hides then off, offOn, offVia = ns.Moderation.Hides(sender, guild) end
	if off then
		Bump(st, "netoff")
		-- (TagFollow.lua) Hidden here only through his BattleTag's follow, and still chatting: his
		-- addon may not apply it (a team client may give him the same sanction by name). Only a line
		-- his own Olympus addon sent (o.evidence: M1, M2, EC), never the game's own guild chat (an
		-- honest addon cannot keep him from typing there) nor another lane that admits no chat line.
		if offVia == "tag" and o.evidence then Evidence(sender, "N", offOn) end
		return false, "netoff"
	end
	-- 1.1.6: a moderator's timeout on this sender (WatchChat.lua): not shown, not kept, nothing to a
	-- companion. Every chat that calls Admit takes it: the three channels, the rooms, the fight rooms.
	local WC = ns.WatchChat
	local silenced, silencedVia
	if WC and WC.Silenced then silenced, silencedVia = WC.Silenced(sender, guild) end
	if silenced then
		Bump(st, "timeout")
		if WC.CountBlocked then WC.CountBlocked(sender, "timeout") end
		if silencedVia and o.evidence then Evidence(sender, "T", silencedVia) end
		return false, "timeout"
	end
	local level = o.level
	if o.tier then
		local t = TIERS[o.tier]
		if not t then return false, "tier" end
		level = level or t.level
		-- Above our rank: not shown, not kept, not logged.
		if Channels.MyLevel() < t.level then
			Bump(st, "hidden")
			return false, "tier"
		end
	end
	level = level or 1
	if Ignored(sender) then
		Bump(st, "ignored")
		return false, "ignored"
	end
	if o.id ~= nil then
		-- The server stamps the sender, so this key can't be forged. The text is part of it: ids
		-- start again at random after a /reload, and a reused id must not hide a new line.
		local heard, own = o.seen or seen, o.mine or mine
		local key = who .. "#" .. o.id .. "#" .. text
		-- Our own line coming back (already shown when sent): the same id and text, from a name
		-- that is ours however it is written ("First-Surname", "First Surname", with a realm or not).
		local was, window = own[o.id .. "#" .. text], DedupeWindow()
		if was and now - was < window and Channels.IsMe(sender) then
			Bump(st, "dup")
			return false, "own"
		end
		if heard[key] and now - heard[key] < window then
			Bump(st, "dup")
			return false, "dup"
		end
		heard[key] = now
	end
	-- 1.1.6: a late copy of a line a moderator deleted (its tombstone), or a purged sender's line
	-- still in flight: dropped (o.chat, o.line: the chat and the line's id, where the caller knows them).
	if WC and WC.Tombstoned and WC.Tombstoned(o.chat or o.tier, sender, o.line, text) then
		Bump(st, "deleted")
		if WC.CountBlocked then WC.CountBlocked(sender, "deleted") end
		return false, "deleted"
	end
	local list = o.buckets or buckets
	local b = list[who]
	if not b then
		b = { tokens = BUCKET_SIZE, t = now }
		list[who] = b
	end
	b.tokens = math.min(BUCKET_SIZE, b.tokens + (now - b.t) / BUCKET_REFILL)
	b.t = now
	if b.tokens + 1e-6 < 1 then -- (tolerance: a sender exactly on time must not lose to rounding)
		Bump(st, "rate")
		LogDrop(sender, m, "rate", now)
		return false, "rate"
	end
	b.tokens = b.tokens - 1
	if level > 1 and Channels.OtherFamily(sender) then
		Bump(st, "otherRank")
		return false, "unverified"
	end
	if level > 0 then
		local have, verified = Channels.VerifiedLevel(sender, guild)
		if have < level then
			local reason = have == 0 and "forged" or (verified and "rank" or "unverified")
			Bump(st, reason)
			LogDrop(sender, m, reason, now)
			return false, reason
		end
	end
	-- 1.1 (#31): a line the player's block terms hide (Filter.lua) stays off the chat frame. It is
	-- kept, for the Chat tab's grey bubble and its "N lines hidden" (a click shows them), and a
	-- companion reading the chats still gets it: the filter only decides what this player sees.
	-- Nothing else happens to its sender (no ignore, no block): their next line shows.
	local F = ns.Filter
	if F and not F.missing and F.Hides(text) then
		Bump(st, "filtered")
		if WC and WC.CountBlocked then WC.CountBlocked(sender, "filtered") end
		return false, "filtered"
	end
	return true, "ok"
end

-- (1.5.9) An [Olympus] line's ruleset where names split, as it comes (Channels.SenderKind), counted for
-- /oly bug by how its writer's was found, and "to" for a line sent to one ruleset. (1.5.9 writes a line
-- for one ruleset only for its writer's own: that id says his ruleset too.)
local function File(sender, m)
	if m.tier ~= "A" or not ns.splitNames then return nil end
	local kind, how, sid = Channels.SenderKind(sender, m.guild, m.from or m.to)
	filed[how] = filed[how] + 1
	if m.to then filed.to = filed.to + 1 end
	return { kind = kind, to = m.to, sid = sid }
end

-- Returns shown, reason.
function Channels.Receive(dist, sender, text, now, checked)
	if dist ~= "CHANNEL" then return false, "dist" end
	if not ns.SharedToolsHere() then return false, "federation" end
	-- The chats off on this client (1.1): dropped before anything reads or keeps the line.
	if not Channels.ChatOn() then
		stats.off = (stats.off or 0) + 1
		if ns.db and ns.db.addonChat == nil and not offHinted and ns.IsMember() then
			offHinted = true
			ns.Print(L.CHAT_OFF_UNANSWERED)
		end
		return false, "off"
	end
	now = now or GetTime()
	sender = ns.FullName(sender)
	local m = Codec.DecodeChat(text)
	if not m or not ns.IsFederation(m.guild) then
		stats.bad = stats.bad + 1
		return false, "bad"
	end
	if not ns.SharedPeerAllowed(sender, m.guild) then
		local membership, relay = ns.FederationMembership, ns.Relay
		if not checked and membership and m.tier == "A" and not Ignored(sender)
			and (not relay or not relay.HopTrusted or relay.HopTrusted()) then
			-- Preserve arrival time: a delayed proof must not turn spaced legitimate
			-- lines into a new same-tick flood. Duplicate relay copies share one hold.
			membership.Request(sender, m.guild, function() Channels.Receive(dist, sender, text, now, true) end, text)
		end
		return false, "federation"
	end
	local ok, reason = Channels.Admit(sender, m.guild, m.text, now, { tier = m.tier, id = m.id, chat = m.tier, line = m.id, evidence = true })
	if not ok then
		-- (A line the block terms hide is kept, see Admit.)
		if reason == "filtered" then Keep(m.tier, sender, m.guild, m.class, m.text, false, m.id, File(sender, m)) end
		return false, reason
	end
	local room = File(sender, m)
	-- A muted channel only goes to history, so it takes nothing from the flood guard. A line
	-- the guard keeps off the chat frame still goes to the history (the Chat tab's lines stay
	-- whole for everyone, and a companion hears it), and the player is told (Channels.FloodNotice).
	if not Muted()[m.tier] and Flooded(m.tier, sender, now) then
		stats.flood = stats.flood + 1
		Keep(m.tier, sender, m.guild, m.class, m.text, false, m.id, room)
		Held(m.tier, now)
		return false, "flood"
	end
	return Accept(m.tier, sender, m.guild, m.class, m.text, false, m.id, room)
end

-- Our name however the server writes it: lower case, our realm left out (a namesake on a
-- connected realm is another player), a hyphen between first name and surname read as the
-- space it stands for ("Faladori Elskylance" stays another).
local function Letters(name)
	name = tostring(name or "")
	local base, realm = name:match("^(.+)%-([^%-]+)$")
	if realm and (realm == ns.realm or realm == ns.CurrentRealm()) then name = base
	-- (1.5.5) Where names split, our own line comes back stamped with another sub-realm of our family
	-- too (the relay's copy): still ours (Person, above).
	elseif realm and Person(name) == base then name = base end
	name = name:lower():gsub("'", ""):gsub("[%s%-]+", " ")
	return (name:match("^%s*(.-)%s*$"))
end
function Channels.IsMe(sender)
	if not ns.me or not sender then return false end
	return sender == ns.me or Letters(ns.Normal(sender)) == Letters(ns.me)
end

-- Players' text must come through the logged API (the server keeps it, so abuse can be
-- reported): a line sent with the plain one is dropped, where the client has both.
ns.Comm.Handle("M1", function(dist, sender, text)
	if C_ChatInfo and C_ChatInfo.SendAddonMessageLogged and ns.Comm.DeliveredLogged and not ns.Comm.DeliveredLogged() then
		stats.unlogged = (stats.unlogged or 0) + 1
		return
	end
	Channels.Receive(dist, sender, text)
end)

---------------------------------------------------------------------------
-- The pinned line (1.1): one short line on top of the Olympus chats and the Realm, lighter than a
-- writ (no parchment, nothing to acknowledge, no popup, no sound): a raid move or a gates change
-- that has to stay on screen. Not a second decree system: one line, the setter's own words,
-- typed by a person.
-- Who pins, and for whom (Konig's review of 1.1): the army's line comes from the King (his pinned
-- name), his Stewards (the signed titles list) and his Hands (the King's list or a Steward's)
-- alone, on the Olympus channel: every client knows them alike, and no census report makes
-- anyone one of them. A guild master pins for his own guild only, over GUILD: his guildmates'
-- clients read his rank in their own roster (the server's word), never in the census, which
-- anyone on the channel writes to (two characters reporting a made-up guild that names one of
-- them its leader would otherwise pin for the whole army). The officers of <Olympus>, Lords on
-- its own members' clients alone (ns.IsCrownRank), pin for the army only as his Hands.
-- One line on each client. A newer pin takes the place of one of its own rank or lower: the
-- King's newer pin always wins, a Steward's or a Hand's never replaces the King's, a guild
-- master's never replaces theirs. It ends PIN_TIME after it was set, or when its setter or a
-- higher rank takes it down (the King anyone's, his Stewards and Hands a guild master's). A
-- higher rank's takedown names the pin it takes down (its id), once a minute at most from each
-- sender, and every takedown says in chat who took the line down. A takedown sticks: each client
-- remembers the pins taken down (their setter and id, for PIN_TIME, ns.rdb.pinsDown), so a repeat
-- that comes late, or a setter's client that missed the takedown, never brings one back. That
-- memory is bounded (PIN_DOWN_KEEP) and nobody's takedowns push a higher rank's out of it: a
-- takedown naming a pin this client does not hold is remembered once a minute at most from each
-- sender, a sender's takedowns of his own pins PIN_DOWN_EACH at most, and past PIN_DOWN_KEEP the
-- lowest rank's go first (the rank of the takedown that put them there). The client that took
-- it down says so again when it hears it repeated (as rarely as its takedowns, never while the
-- moderators have it off), and the setter's client lets it go. The setter's client repeats its
-- pin every PIN_RESEND for late logins (a pin replaced there is no longer its to repeat), with
-- how long it has left and how long ago it was set: a repeat never makes a pin newer. It keeps
-- its pin through a /reload (ns.rdb.pinMine), to repeat it and take it down; where a /reload
-- kept nothing (the Forever beta never loads the saved variables back), /oly pin off still
-- sends its setter's takedown (id 0), and each client drops whichever of his it shows. Its
-- words go out with the logged API (the server keeps them, so abuse can be reported), plain
-- text, PIN_MAX bytes at most; a sender's new pin is taken once a minute at most.
-- What a client shows (Channels.Pin): no pin while its Olympus chats are off (the player's
-- choice, Consent.lua: none sent either), none from a name or guild the moderators took off
-- (net-off, Moderation.lua: their own client sends none and takes no one else's down, their
-- takedown of their own pin aside), and the player's block terms hide its words (Filter.lua)
-- until a click shows them.
--   N1~<id>~<guild>~<seconds left>~<seconds since set>~<text>     a pin
--   N1~<id>~<guild>~0~0~        taken down (<id>: the pin's; <guild>: the sender's own)
--                               (<id> 0: its setter's, from a client that holds none of his)
-- On the Olympus channel from the King, his Stewards and Hands (<guild>: the King's); over GUILD
-- from a guild master (<guild>: his own). Clients before 1.1 know no N1 and drop it unread.
-- A higher rank's takedown of a guild master's pin, and its repeat, go where that pin went: over
-- GUILD (<guild>: still the King's), which reaches his guildmates on every realm and on either
-- channel (Konig's review); their clients take it by the channel's rule (PinRank).
---------------------------------------------------------------------------

Channels.PIN_MAX = 100         -- bytes of a pinned line
Channels.PIN_TIME = 2 * 3600   -- a pin ends this long after it was set
Channels.PIN_RESEND = 300      -- the setter's client repeats it this often
Channels.PIN_GAP = 60          -- a sender's new pin at most this often (taken a little sooner: queues)
Channels.PIN_DOWN_KEEP = 200   -- pins taken down a client remembers at most (the lowest rank's go first, then the oldest)
Channels.PIN_DOWN_EACH = 10    -- of them, a sender's takedowns of his own pins at most (his oldest go first)
Channels.PIN_KING, Channels.PIN_CROWN, Channels.PIN_LORD = 3, 2, 1

local pin            -- the pinned line: { id, sender, guild, text, rank, dist, setAt, expires, mine, sentAt }
local lastPinSet = -math.huge
local lastPinDown = -math.huge -- when we last took down someone else's pin
local pinFrom = {}   -- [sender] = when a new pin of theirs was last taken
local downFrom = {}  -- [sender] = when their takedown of someone else's pin was last taken
local blindFrom = {} -- [sender] = when their takedown of a pin we did not hold was last remembered

-- Plain text: no escape code, separator or control byte; spaces tidied; PIN_MAX bytes at most.
function Channels.CleanPin(text)
	text = tostring(text or ""):gsub("[|~%c]", " "):gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", "")
	return (ns.Cut(text, Channels.PIN_MAX):gsub("%s+$", ""))
end

-- The rank `sender` pins with for `guild`, heard over `dist` (the channel when not given): on the
-- channel PIN_KING (the King by his pinned name) or PIN_CROWN (a Steward or a Hand), for the
-- King's guild; over GUILD PIN_LORD, our own guild's master as our roster has him; nil for anyone
-- else. Never the rank a message claims, and never the census's word (Data.KnownRank): anyone on
-- the channel reports to it. An officer of <Olympus> is no Lord here even on its own members'
-- clients: he pins for the army as a Hand.
function Channels.PinRank(sender, guild, dist)
	if type(sender) ~= "string" or type(guild) ~= "string" or not ns.IsFederation(guild) then return nil end
	-- 1.1.6: a sanctioned player has none of the powers Olympus gives (WatchChat.Barred).
	local WC = ns.WatchChat
	if WC and WC.Barred and WC.Barred("powers", sender) then return nil end
	if dist == "GUILD" then
		if guild ~= GetGuildInfo("player") then return nil end
		return ns.Roster.RankOf(sender) == 0 and Channels.PIN_LORD or nil
	end
	if (dist or "CHANNEL") ~= "CHANNEL" or not ns.IsKingGuild(guild) then return nil end
	if ns.IsKingCharacter(sender) then return Channels.PIN_KING end
	local K = ns.King
	if K and ((K.IsStewardName and K.IsStewardName(sender)) or (K.IsHandName and K.IsHandName(sender))) then return Channels.PIN_CROWN end
	return nil
end

-- Our own rank, as the others' clients will see it (Channels.PinRank), the guild our pin names and
-- where it goes: the King, a Steward or a Hand for the army (the King's guild, on the channel); a
-- guild master, by our own rank (the server's), for his own guild alone (GUILD). Never the
-- officers of <Olympus> (Lords on its own members' clients alone).
local function MyPin()
	local K = ns.King
	local WC = ns.WatchChat
	if WC and WC.Barred and WC.Barred("powers") then return nil end -- (1.1.6: sanctioned)
	if K and K.IsKing and K.IsKing() and ns.IsOwnKingCharacter() then return Channels.PIN_KING, GetGuildInfo("player"), "CHANNEL" end
	if K and ((K.IsSteward and K.IsSteward()) or (K.IsHand and K.IsHand())) then return Channels.PIN_CROWN, ns.KingGuildName(), "CHANNEL" end
	if ns.IsMember() and ns.Roster.MyRank() == 0 and Channels.MyLevel() >= TIERS.L.level then return Channels.PIN_LORD, GetGuildInfo("player"), "GUILD" end
	return nil
end
function Channels.CanPin() return MyPin() ~= nil end
-- "army" (the King, his Stewards and Hands: the channel) or "guild" (a guild master: his guild
-- alone); nil for anyone else.
function Channels.PinScope()
	local rank, _, dist = MyPin()
	if not rank then return nil end
	return dist == "GUILD" and "guild" or "army"
end

local function PinChanged()
	ns.Fire("PIN_CHANGED")
	if ns.UI and ns.UI.RefreshSoon then ns.UI.RefreshSoon() end
end

-- The line this client holds. Our own is saved with it (per character: the characters of one
-- account on a realm group share ns.rdb), so a /reload keeps it ours to repeat and take down.
local function Hold(p)
	pin = p
	local rdb = ns.rdb
	if not rdb or not ns.me then return end
	local saved = type(rdb.pinMine) == "table" and rdb.pinMine or {}
	saved[ns.me] = (p and p.mine) and p or nil
	rdb.pinMine = next(saved) ~= nil and saved or nil
end

-- The pins taken down here: [setter (lower case) .. "#" .. id] = { t = until when, r = the rank
-- of the takedown that put it here (ours, when this client took it down), us = true when this
-- client took it down }. Such a pin is not taken again before then.
local function DownKey(sender, id) return tostring(sender):lower() .. "#" .. tostring(id) end
local function DownRank(e)
	local r = type(e) == "table" and e.r
	return (type(r) == "number" and r >= Channels.PIN_LORD and r <= Channels.PIN_KING) and r or 0
end
-- The oldest first (the key breaks a tie).
local function Oldest(a, b)
	if a.t ~= b.t then return a.t < b.t end
	return a.k < b.k
end
-- The lapsed go (and anything else a saved file holds), then past PIN_DOWN_KEEP the lowest
-- rank's, the oldest first (the review of Konig's fixes: a sender's takedowns never push out a
-- higher rank's).
local function PruneDown(list, now)
	local kept = {}
	for k, e in pairs(list) do
		if type(k) ~= "string" or type(e) ~= "table" or type(e.t) ~= "number" or e.t <= now or e.t > now + Channels.PIN_TIME then
			list[k] = nil
		else
			kept[#kept + 1] = { k = k, t = e.t, r = DownRank(e) }
		end
	end
	if #kept <= Channels.PIN_DOWN_KEEP then return end
	table.sort(kept, function(a, b)
		if a.r ~= b.r then return a.r < b.r end
		return Oldest(a, b)
	end)
	for i = 1, #kept - Channels.PIN_DOWN_KEEP do list[kept[i].k] = nil end
end
-- `setter`'s pin `id`, taken down by a takedown of rank `rank` (us: ours). A sender's takedowns of
-- his own pins (own) are PIN_DOWN_EACH at most here, his oldest going first: his never push out
-- anyone else's, nor a higher rank's takedown of one of his.
local function Remember(setter, id, now, rank, us, own)
	local rdb = ns.rdb
	if not rdb then return end
	local list = type(rdb.pinsDown) == "table" and rdb.pinsDown or {}
	rdb.pinsDown = list
	local key = DownKey(setter, id)
	local was = type(list[key]) == "table" and list[key] or nil
	list[key] = { t = now + Channels.PIN_TIME, r = math.max(rank or 0, DownRank(was)), us = (us or (was and was.us)) and true or nil }
	if own then
		local prefix, his = DownKey(setter, ""), {}
		for k, e in pairs(list) do
			if type(k) == "string" and k:sub(1, #prefix) == prefix and type(e) == "table" and type(e.t) == "number"
				and not e.us and DownRank(e) <= (rank or 0) then
				his[#his + 1] = { k = k, t = e.t }
			end
		end
		if #his > Channels.PIN_DOWN_EACH then
			table.sort(his, Oldest)
			for i = 1, #his - Channels.PIN_DOWN_EACH do list[his[i].k] = nil end
		end
	end
	PruneDown(list, now)
end
local function WasDown(sender, id, now)
	local list = ns.rdb and ns.rdb.pinsDown
	local e = type(list) == "table" and list[DownKey(sender, id)]
	if type(e) ~= "table" or type(e.t) ~= "number" or e.t <= now then return nil end
	return e
end

-- The line this client holds while it lasts, shown here or not, else nil.
local function Current(now)
	now = now or ns.Now()
	if pin and now >= pin.expires then
		Hold(nil)
		PinChanged()
	end
	return pin
end

-- The pinned line as this client shows it, else nil (Konig's review): none while the Olympus chats
-- are off here (the player's choice, Consent.lua), none from a name or guild the moderators took
-- off (net-off, Moderation.lua). It is kept meanwhile: the chats back on, or its setter back, it
-- shows again while it lasts.
function Channels.Pin(now)
	local p = Current(now)
	if not p or not Channels.ChatOn() then return nil end
	local M = ns.Moderation
	if M and M.Hides and M.Hides(p.sender, p.guild) then return nil end
	return p
end

-- A pin's words as this client shows them, and whether they are veiled: the player's block terms
-- (Filter.lua) hide someone else's, as any other addon text, until a click on the line shows them.
function Channels.PinWords(p)
	if not p then return "", false end
	local F = ns.Filter
	if not p.mine and not p.revealed and F and not F.missing and F.Hides(p.text) then return L.FILTER_WORDS_HIDDEN_SHORT, true end
	return p.text, false
end

-- Where a pin goes: the channel, or its guild (a guild master's). One of each waiting at most: a
-- newer one takes its place in the queue (key). Logged: its words.
local function SendPin(p, now, down, key)
	local msg
	if down then
		msg = ("N1~%d~%s~0~0~"):format(p.id, p.guild)
	else
		msg = ("N1~%d~%s~%d~%d~%s"):format(p.id, p.guild, math.max(1, math.floor(p.expires - now)),
			math.max(0, math.floor(now - p.setAt)), p.text)
	end
	p.sentAt = now
	local dist = p.dist == "GUILD" and "GUILD" or "CHANNEL"
	ns.Comm.Send(dist, msg, key or ("pin:" .. dist), nil, true)
end

-- /oly pin <text>, or the chat page's "Pin a line": up for PIN_TIME, for the army (the King, his
-- Stewards and Hands) or for his guild (a guild master).
function Channels.SetPin(text, now)
	now = now or ns.Now()
	local rank, guild, dist = MyPin()
	if not rank then
		ns.Print(L.PIN_ONLY)
		return false, "rank"
	end
	-- The chats off on this client (the player's choice): no pin leaves, as no line does. Never
	-- answered: the page asks.
	if not Channels.ChatOn() then
		if ns.db.addonChat == nil then
			ns.Print(L.CHAT_OFF_UNANSWERED)
			if ns.Consent and ns.Consent.Ask then ns.Consent.Ask("chat") end
		else
			ns.Print(L.CHAT_OFF)
		end
		return false, "off"
	end
	-- The moderators took this character (or its guild) off: nobody would show it.
	local off = ns.Moderation.SelfOff and ns.Moderation.SelfOff()
	if off then
		ns.Print(ns.Moderation.YouText(off))
		return false, "netoff"
	end
	-- A chat warning's pause or hold, and the warnings' words, as for a line (Channels.Send): a
	-- warning leaves his powers alone (MyPin's sanction), not his words.
	local WC = ns.WatchChat
	if WC and WC.RefuseSend then
		local b, why = WC.RefuseSend()
		if b then return false, why or "timeout" end
	end
	if WC and WC.RefuseSevere then
		local severe, body = WC.RefuseSevere(text, "P")
		if severe then return false, severe end
		text = body or text
	end
	text = Channels.CleanPin(text)
	if #text < 3 then
		ns.Print(L.PIN_USAGE)
		return false, "empty"
	end
	if Locked() then
		ns.Print(L.CHAN_LOCKDOWN)
		return false, "lockdown"
	end
	if dist == "CHANNEL" and not ns.Comm.ChannelReady() then
		ns.Print(L.CHAN_NOT_READY)
		return false, "ready"
	end
	if now - lastPinSet < Channels.PIN_GAP then
		ns.Print(L.PIN_WAIT:format(math.ceil(Channels.PIN_GAP - (now - lastPinSet))))
		return false, "fast"
	end
	local current = Channels.Pin(now)
	if current and not current.mine and current.rank > rank then
		ns.Print(L.PIN_OUTRANKED:format(ns.DisplayName(current.sender) or "?"))
		return false, "outranked"
	end
	lastPinSet = now
	Hold({ id = math.random(1, 99999), sender = ns.me, guild = guild, text = text, rank = rank, dist = dist, setAt = now,
		expires = now + Channels.PIN_TIME, mine = true })
	SendPin(pin, now)
	ns.Print((dist == "GUILD" and L.PIN_DONE_GUILD or L.PIN_DONE):format(text))
	PinChanged()
	return true, "ok"
end

-- Ours: set here, or one of ours this client heard (our name, as the server stamped it).
local function Ours(p) return p.mine or Channels.IsMe(p.sender) end

-- The moderators took us (or our guild) off (net-off): the word, or nil. Then we take no one
-- else's line down (the review of Konig's fixes): every other client drops such a takedown
-- (HandlePin), so none leaves, and the line stays here too. Our own still comes down.
local function SelfOff()
	local M = ns.Moderation
	return M and M.SelfOff and M.SelfOff() or nil
end

-- Can we take the pinned line down: ours (shown here or not: our chats off, or the moderators
-- hiding us), or one shown here of a lower rank than ours, while the moderators have us on.
function Channels.CanTakeDown(now)
	local p = Current(now)
	if not p then return false end
	if Ours(p) then return true end
	if Channels.Pin(now) ~= p or SelfOff() then return false end
	local rank = MyPin()
	return rank ~= nil and rank > p.rank
end

-- /oly pin off, or the pinned line's click: taken down for everyone it reached (ours: where it
-- went). Someone else's: named by its id, once a minute at most (as the others' clients take
-- it, HandlePin), where our own pin would go, or where it went (a guild master's: GUILD).
function Channels.TakeDownPin(now)
	now = now or ns.Now()
	local p = Current(now)
	if p and not Ours(p) and Channels.Pin(now) ~= p then p = nil end
	if not p then
		-- Nothing held here, though we may pin (Konig's review): the Forever beta never loads the
		-- saved variables back, so after a /reload our own pin is gone here while the others still
		-- show it. Our takedown goes all the same, where our pin would go, once a minute at most:
		-- theirs drop whichever of ours they show (id 0 names no pin; any other's stays).
		local rank, guild, dist = MyPin()
		if not rank then
			ns.Print(L.PIN_NONE)
			return false, "none"
		end
		if now - lastPinDown < Channels.PIN_GAP then
			ns.Print(L.PIN_DOWN_WAIT:format(math.ceil(Channels.PIN_GAP - (now - lastPinDown))))
			return false, "fast"
		end
		lastPinDown = now
		SendPin({ id = 0, guild = guild, dist = dist }, now, true)
		ns.Print(L.PIN_DOWN_ANY)
		return true, "any"
	end
	local own = Ours(p)
	local off = not own and SelfOff()
	if off then
		ns.Print(ns.Moderation.YouText(off))
		return false, "netoff"
	end
	if not Channels.CanTakeDown(now) then
		ns.Print(L.PIN_NOT_YOURS)
		return false, "rank"
	end
	local mine, guild, dist = MyPin()
	if not own then
		if now - lastPinDown < Channels.PIN_GAP then
			ns.Print(L.PIN_DOWN_WAIT:format(math.ceil(Channels.PIN_GAP - (now - lastPinDown))))
			return false, "fast"
		end
		lastPinDown = now
		-- Remembered as ours to take down: its setter's repeat, heard again, is answered (HandlePin).
		Remember(p.sender, p.id, now, mine, true)
	end
	if own then
		SendPin({ id = p.id, guild = p.guild, dist = p.dist }, now, true)
	else
		-- A guild master's pin (it came over GUILD): taken down over GUILD too (Konig's review),
		-- which reaches every client that holds it (his guildmates, on every realm and either
		-- channel); we are in that guild, since we heard it. The channel would miss those on
		-- another realm or the other channel, and reach thousands that hold nothing.
		SendPin({ id = p.id, guild = guild, dist = p.dist == "GUILD" and "GUILD" or dist }, now, true, "pindown")
	end
	Hold(nil)
	ns.Print(L.PIN_TAKEN_DOWN)
	PinChanged()
	return true, "ok"
end

-- Every minute: our own pin again for late logins, every PIN_RESEND while it lasts, while we may
-- still pin as we did (a /reload keeps it: RestorePin). Not while our chats are off, nor while
-- the moderators have us off (net-off): its takedown still goes.
function Channels.RepeatPin(now)
	now = now or ns.Now()
	local p = Current(now)
	if not (p and p.mine) or now - (p.sentAt or -math.huge) < Channels.PIN_RESEND then return false end
	local rank, _, dist = MyPin()
	if rank ~= p.rank or dist ~= p.dist or not Channels.ChatOn() then return false end
	if ns.Moderation.SelfOff and ns.Moderation.SelfOff() then return false end
	SendPin(p, now)
	return true
end

-- A pin this client took down, heard again: its setter's client missed the takedown. Said again,
-- named by its id, as rarely as our own takedowns, while we still outrank it, over the dist the
-- repeat came in on (a guild master's: GUILD, Konig's review). Never while the moderators have
-- us off: nobody would take it (SelfOff).
local function ResendDown(sender, id, rank, now, heard)
	local mine, guild = MyPin()
	if not mine or mine <= rank or now - lastPinDown < Channels.PIN_GAP or SelfOff() then return false end
	lastPinDown = now
	SendPin({ id = id, guild = guild, dist = heard }, now, true, "pindown")
	ns.Log("pin %d of %s taken down again: its setter's client still repeats it", id, sender)
	return true
end

-- Returns taken, reason. The army's from the channel, a guild master's from our guild (GUILD).
function Channels.HandlePin(dist, sender, text, now)
	if dist ~= "CHANNEL" and dist ~= "GUILD" then return false, "dist" end
	now = now or ns.Now()
	sender = ns.FullName(sender)
	local id, guild, left, age, body = tostring(text):match("^N1~(%d+)~([^~]*)~(%d+)~(%d+)~(.*)$")
	id, left, age = tonumber(id), tonumber(left), tonumber(age)
	-- (A guild's name: 24 letters at most, not bytes, as every other message reads it: Codec.LongGuild.)
	if not id or not guild or guild == "" or Codec.LongGuild(guild) or guild:find("%c") then return false, "bad" end
	if Ignored(sender) then return false, "ignored" end
	-- Its words come through the logged API, as a chat line's (dropped otherwise, where this
	-- client has both).
	if C_ChatInfo and C_ChatInfo.SendAddonMessageLogged and ns.Comm.DeliveredLogged and not ns.Comm.DeliveredLogged() then
		return false, "unlogged"
	end
	body = Channels.CleanPin(body)
	local takedown = body == "" or left == 0
	local rank = Channels.PinRank(sender, guild, dist)
	-- A takedown over GUILD from the King, a Steward or a Hand (Konig's review): of our guild
	-- master's pin, sent where it went. Their rank by the channel's rule: it only removes a pin,
	-- and the server vouches for the guildmate who sent it.
	if takedown and dist == "GUILD" then
		local crown = Channels.PinRank(sender, guild, "CHANNEL")
		if crown and (not rank or crown > rank) then rank = crown end
	end
	if not rank then
		ns.Log("pin from %s <%s> (%s) ignored: not the King, his Stewards or Hands, nor our own guild master", sender, guild, dist)
		return false, "rank"
	end
	local current = Current(now)
	-- A name or guild the moderators took off (net-off, Konig's review): no pin of theirs.
	local M = ns.Moderation
	local hidden = M and M.Hides and M.Hides(sender, guild)
	if takedown then
		-- Its setter's takes his line down (whichever of his we show); a higher rank's, the pin it
		-- names, once a minute at most from each. A guild master takes down no one else's. Taken
		-- whether or not our chats are on: a takedown only ever removes.
		local own = current ~= nil and current.sender == sender
		if not own and not (current and current.id == id and rank > current.rank) then
			-- Nothing we hold: its sender's own pin of that id is remembered all the same (we may
			-- have missed it, or it may come late), so it never shows here. Once a minute at most
			-- from each (the review of Konig's fixes: a flood of made-up ids would push out what
			-- the King took down), and never id 0 (it names no pin).
			if id ~= 0 and now - (blindFrom[sender] or -math.huge) >= Channels.PIN_GAP * 0.75 then
				blindFrom[sender] = now
				Remember(sender, id, now, rank, nil, true)
			end
			return false, "nothing"
		end
		if not own then
			if hidden then return false, "netoff" end -- (taken off, he takes no one else's down)
			if now - (downFrom[sender] or -math.huge) < Channels.PIN_GAP * 0.75 then return false, "fast" end
			downFrom[sender] = now
		elseif current.id ~= id and id ~= 0 then
			Remember(sender, id, now, rank, nil, true)
		end
		-- Taken down for good here: its setter's repeat, late or from a client that missed this, is
		-- not taken again (a new pin of his is).
		Remember(current.sender, current.id, now, rank, nil, own)
		local shown = Channels.Pin(now) == current
		Hold(nil)
		-- Said in chat where it showed.
		if shown then
			local who = ns.DisplayName(sender) or "?"
			Say(DEFAULT_CHAT_FRAME, "|cffffd200" .. (own and L.PIN_DOWN_OWN:format(who, Codec.Plain(guild))
				or L.PIN_DOWN_BY:format(who, Codec.Plain(guild), ns.DisplayName(current.sender) or "?")) .. "|r")
		end
		ns.Log("pin of %s <%s> taken down by %s <%s> (rank %d)", current.sender, current.guild, sender, guild, rank)
		PinChanged()
		return true, "down"
	end
	if hidden then
		ns.Log("pin from %s <%s> ignored: net-off", sender, guild)
		return false, "netoff"
	end
	-- The chats off on this client (the player's choice, Consent.lua): no pin taken, none shown.
	if not Channels.ChatOn() then return false, "off" end
	left, age = math.min(left, Channels.PIN_TIME), math.min(age, Channels.PIN_TIME)
	-- Taken down here before: never again. Ours to take down: said again (ResendDown), so its
	-- setter's client lets it go.
	local down = WasDown(sender, id, now)
	if down then
		if down.us then ResendDown(sender, id, rank, now, dist) end
		return false, "downed"
	end
	-- The pin we hold, said again: only its end, never later than it was.
	if current and current.sender == sender and current.id == id then
		current.expires = math.min(current.expires, now + left)
		return true, "repeat"
	end
	local setAt = now - age
	-- A higher rank's stays (one this client shows: not its setter's while the moderators hide
	-- him); of the same rank, the one set last.
	local shown = Channels.Pin(now)
	if shown and (shown.rank > rank or (shown.rank == rank and shown.setAt > setAt)) then return false, "older" end
	if now - (pinFrom[sender] or -math.huge) < Channels.PIN_GAP * 0.75 then return false, "fast" end
	pinFrom[sender] = now
	Hold({ id = id, sender = sender, guild = guild, text = body, rank = rank, dist = dist, setAt = setAt, expires = now + left })
	-- Its words veiled where the player's block terms hide them (Filter.lua).
	local words = Channels.PinWords(pin)
	Say(DEFAULT_CHAT_FRAME, "|cffffd200" .. L.PIN_NEW:format(ns.DisplayName(sender) or "?", Codec.Plain(guild), words) .. "|r")
	ns.Log("pin from %s <%s> (rank %d)", sender, guild, rank)
	PinChanged()
	return true, "ok"
end
ns.Comm.Handle("N1", function(dist, sender, text) Channels.HandlePin(dist, sender, text) end)

-- For /oly status.
function Channels.PinStatus(now)
	local p = Current(now)
	if not p then return "none" end
	local ranks = { [3] = "the King", [2] = "Steward or Hand", [1] = "Lord" }
	return ("by %s <%s> (%s)%s%s, ends in %dm"):format(ns.DisplayName(p.sender) or "?", Codec.Plain(p.guild), ranks[p.rank] or "?",
		p.mine and ", ours" or "", Channels.Pin(now) ~= p and ", not shown here (chats off or net-off)" or "",
		math.ceil((p.expires - (now or ns.Now())) / 60))
end

-- After a /reload, or a login within its time: our own pin as we left it, ours to repeat and take
-- down. What was saved is checked again (the SavedVariables can be edited); the pins taken down
-- here stay remembered, the lapsed ones go.
function Channels.RestorePin(now)
	now = now or ns.Now()
	local rdb = ns.rdb
	if not rdb then return false end
	if type(rdb.pinsDown) == "table" then PruneDown(rdb.pinsDown, now) else rdb.pinsDown = nil end
	local saved = rdb.pinMine
	if type(saved) ~= "table" then rdb.pinMine = nil return false end
	local s = ns.me and saved[ns.me]
	if pin or type(s) ~= "table" then return false end
	saved[ns.me] = nil
	if next(saved) == nil then rdb.pinMine = nil end
	local id, rank, setAt, expires = tonumber(s.id), tonumber(s.rank), tonumber(s.setAt), tonumber(s.expires)
	local text = Channels.CleanPin(s.text)
	if not (id and rank and setAt and expires) or (s.dist ~= "CHANNEL" and s.dist ~= "GUILD") or type(s.guild) ~= "string"
		or s.guild == "" or Codec.LongGuild(s.guild) or #text < 3 or expires <= now or expires - setAt > Channels.PIN_TIME
		or not (rank == Channels.PIN_KING or rank == Channels.PIN_CROWN or rank == Channels.PIN_LORD) then
		return false
	end
	Hold({ id = math.floor(id), sender = ns.me, guild = s.guild, text = text, rank = rank, dist = s.dist, setAt = setAt,
		expires = expires, mine = true, sentAt = tonumber(s.sentAt) })
	PinChanged()
	return true
end

-- Tests. keepSaved: what a /reload leaves (our own pin and the pins taken down, ns.rdb).
function Channels.ResetPin(keepSaved)
	pin, lastPinSet, lastPinDown = nil, -math.huge, -math.huge
	wipe(pinFrom); wipe(downFrom); wipe(blindFrom)
	if not keepSaved and ns.rdb then ns.rdb.pinMine, ns.rdb.pinsDown = nil, nil end
end

StaticPopupDialogs["OLYMPUS_PIN"] = {
	text = L.PIN_ASK,
	button1 = L.PIN_BUTTON,
	button2 = CANCEL or "Cancel",
	hasEditBox = true,
	editBoxWidth = 260,
	maxLetters = Channels.PIN_MAX,
	OnShow = function(self)
		local eb = self.editBox or self.EditBox
		if eb then
			eb:SetText("")
			eb:SetFocus()
		end
	end,
	OnAccept = function(self)
		local eb = self.editBox or self.EditBox
		ns.SafeCall("pin", Channels.SetPin, eb and eb:GetText())
	end,
	EditBoxOnEnterPressed = function(self)
		ns.SafeCall("pin", Channels.SetPin, self:GetText())
		self:GetParent():Hide()
	end,
	EditBoxOnEscapePressed = function(self) self:GetParent():Hide() end,
	timeout = 0,
	whileDead = true,
	hideOnEscape = true,
	preferredIndex = 3,
}

StaticPopupDialogs["OLYMPUS_PIN_DOWN"] = {
	text = L.PIN_DOWN_ASK,
	button1 = YES or "Yes",
	button2 = NO or "No",
	OnAccept = function() ns.SafeCall("pin down", Channels.TakeDownPin) end,
	timeout = 0,
	whileDead = true,
	hideOnEscape = true,
	preferredIndex = 3,
}

-- /oly pin <text> | off | (nothing: what is pinned, and how).
function Channels.PinCommand(rest)
	rest = tostring(rest or ""):match("^%s*(.-)%s*$")
	local word = rest:lower()
	if word == "off" or word == "down" then return Channels.TakeDownPin() end
	if rest == "" then
		local p = Channels.Pin()
		if p then
			ns.Print(L.PIN_NOW:format(ns.DisplayName(p.sender) or "?", Codec.Plain(p.guild), math.ceil((p.expires - ns.Now()) / 60), (Channels.PinWords(p))))
		else
			ns.Print(L.PIN_NONE)
		end
		ns.Print(L.PIN_USAGE)
		return false
	end
	return Channels.SetPin(rest)
end

---------------------------------------------------------------------------
-- Mute, housekeeping, commands
---------------------------------------------------------------------------

local WORDS = {
	all = "A", a = "A", olympus = "A", todos = "A",
	captains = "C", captain = "C", c = "C", capitaes = "C", ["capitães"] = "C",
	lords = "L", lord = "L", l = "L", lordes = "L",
}
function Channels.TierForWord(w)
	return WORDS[(tostring(w or ""):lower():gsub("^%s+", ""):gsub("%s+$", ""))]
end

-- A muted channel stays out of chat but keeps its history. Account-wide. Every change to a
-- channel's place in the game's chat (muted or not here and in Send, its window in ChooseWindow and
-- SetupTab) fires CHAT_SETTINGS_CHANGED: the Chat tab's settings show it at once (ChatWindow.lua).
function Channels.ToggleMute(word)
	local tier = Channels.TierForWord(word)
	if not tier then
		ns.Print(L.CHAN_MUTE_USAGE)
		return
	end
	local muted = Muted()
	if muted[tier] then
		muted[tier] = nil
		ns.Print(L.CHAN_UNMUTED:format(Label(tier)))
	else
		muted[tier] = true
		ns.Print(L.CHAN_MUTED:format(Label(tier), TIERS[tier].word))
	end
	ns.Fire("CHAT_SETTINGS_CHANGED")
end

function Channels.Prune(now)
	now = now or GetTime()
	local n, window = 0, DedupeWindow()
	for k, t in pairs(seen) do
		if now - t > window then seen[k] = nil else n = n + 1 end
	end
	-- (1.6.0) Past SEEN_KEEP, the oldest keys go (all of them went at 1,000, and every copy still on its
	-- way showed its line again).
	if n > SEEN_KEEP then
		local keys = {}
		for k, t in pairs(seen) do keys[#keys + 1] = { k = k, t = t } end
		table.sort(keys, function(a, b) return a.t < b.t end)
		for i = 1, n - SEEN_KEEP do seen[keys[i].k] = nil end
	end
	-- (1.6.0.1) Our own parts twice as long: Channels.Send takes no id one went out with, with the same
	-- text, within that time (Admit's check of our own echo still counts the window).
	for k, t in pairs(mine) do
		if now - t > 2 * window then mine[k] = nil end
	end
	for k, b in pairs(buckets) do
		if now - b.t > 60 then buckets[k] = nil end
	end
	for k, t in pairs(lastLog) do
		if now - t > LOG_GAP then lastLog[k] = nil end
	end
	Channels.FloodNotice(now) -- (in case its timer never came)
end

function Channels.Stats()
	local out = {}
	for k, v in pairs(stats) do out[k] = v end
	local muted, warned = {}, {}
	for _, tier in ipairs(Channels.ORDER) do
		if Muted()[tier] then muted[#muted + 1] = tier end
		if Warned()[tier] then warned[#warned + 1] = tier end
	end
	out.muted, out.warned = muted, warned
	return out
end

-- (1.5.9) /oly bug's line on the picker's rulesets: this character's ruleset and its GUID's server id
-- (the same id on characters of two rulesets: their sub-realms share ids, which the GUID filing cannot
-- tell apart), the picker's choice and where the Chat tab's box writes ("box to"); how the lines that
-- came were filed (Channels.SenderKind:
-- by their own word, their GUID's server, what Olympus knows, or unknown), how many were for one
-- ruleset, and how many contradicted their server's known ruleset (conflict); the channel's text
-- heard, and how much of it came with its sender's GUID (ChatHall); the server ids known, by ruleset,
-- and those named for none (mixed: two rulesets, or two writers' conflicts).
function Channels.RulesetStatus()
	local per, mixed = {}, 0
	for _, kind in pairs(sids) do
		if kind then per[kind] = (per[kind] or 0) + 1 else mixed = mixed + 1 end
	end
	local ids = {}
	for _, kind in ipairs({ "pvp", "pve", "rp", "rppvp", "hardcore" }) do
		if per[kind] then ids[#ids + 1] = kind .. "=" .. per[kind] end
	end
	local H = ns.ChatHall
	local hall = type(H) == "table" and type(H.Stats) == "function" and H.Stats() or {}
	local server
	if type(UnitGUID) == "function" then
		local ok, guid = pcall(UnitGUID, "player")
		server = ok and not ns.IsSecret(guid) and SidOf(guid) or nil
	end
	return ("here=%s server %s view=%s box to %s | filed said=%d guid=%d known=%d unknown=%d to=%d conflict=%d | channel text %d, with GUID %d | ids %s, mixed %d"):format(
		tostring(Channels.MyKind() or "-"), server or "-", Channels.GroupView(), Channels.SendTo() or "all", filed.said, filed.guid, filed.known,
		filed.unknown, filed.to, filed.conflict, tonumber(hall.heard) or 0, tonumber(hall.guid) or 0,
		#ids > 0 and table.concat(ids, " ") or "none", mixed)
end
function Channels.ResetRulesets() -- (tests)
	wipe(sids); wipe(sidVotes); wipe(sidConflicts)
	sidCount, voteCount, sidsRead = 0, 0, nil
	for k in pairs(filed) do filed[k] = 0 end
end

ns.On("INIT", function()
	-- (0.9.1: the warning comes before the first line in each channel, Channels.Confirm.)
	ns.db.chatNoticeShown = nil
	-- 1.1.1: the characters told what their Olympus tab holds, [name] = true alone (the game's
	-- tab), or "chatty" (Chattynator's, 1.1.2).
	local intro = ns.db.chatTabIntro
	if type(intro) == "table" then
		for k, v in pairs(intro) do
			if type(k) ~= "string" or (v ~= true and v ~= "chatty") then intro[k] = nil end
		end
		if next(intro) == nil then ns.db.chatTabIntro = nil end
	else
		ns.db.chatTabIntro = nil
	end
	local chat = ns.rdb.chat
	if chat == nil then return end
	if type(chat) ~= "table" then
		ns.rdb.chat = nil
		return
	end
	for tier, list in pairs(chat) do
		if not TIERS[tier] or type(list) ~= "table" then
			chat[tier] = nil
		else
			while #list > HISTORY do table.remove(list, 1) end
		end
	end
end)

ns.On("LOGIN", function()
	-- (The review of 1.6.0: NextId) The ids this character sent go on.
	local last = type(ns.db.chatNextId) == "table" and tonumber(ns.db.chatNextId[ns.me]) or nil
	if last and last == math.floor(last) and last >= 0 and last < 10000 then nextId = last end
	ns.Every(60, "chat housekeeping", Channels.Prune)
	-- Our pinned line again for late logins (1.1), every PIN_RESEND while it lasts; after a
	-- /reload too (Konig's review: its setter can still take it down).
	Channels.RestorePin()
	ns.Every(60, "pin repeat", function() Channels.RepeatPin() end)
end)

-- /ol, /olc, /oll <text>: a line in that channel. Alone (nothing but spaces, 1.1.1): the Olympus
-- window on its Chat tab, on that channel (ChatWindow.lua, or Core.lua's stand-in on a client
-- updated without a restart), else, where this client has no such tab, what to type (Channels.Send
-- says it).
-- (1.1.5: registered with /oly at login, with mouse and keyboard only: Core.lua's "slash".)
local function Slash(tier, where)
	return function(msg)
		if not ns.Gate.Allowed("slash") then return end
		local W = ns.ChatWindow
		if tostring(msg or ""):match("^%s*$") and W and type(W.Toggle) == "function" then
			ns.SafeCall(where, W.Toggle, tier)
			return
		end
		ns.SafeCall(where, Channels.Send, tier, msg)
	end
end
local slashDone = false
ns.Gate.Hooks("slash", { key = "channels", leftover = function() return slashDone end, install = function() -- gp:slash
	if slashDone then return end
	slashDone = true
	SLASH_OLYMPUSALL1, SLASH_OLYMPUSCAPTAINS1, SLASH_OLYMPUSLORDS1 = "/ol", "/olc", "/oll"
	SlashCmdList.OLYMPUSALL = Slash("A", "slash /ol")
	SlashCmdList.OLYMPUSCAPTAINS = Slash("C", "slash /olc")
	SlashCmdList.OLYMPUSLORDS = Slash("L", "slash /oll")
end })

---------------------------------------------------------------------------
-- 1.2.1 (the author's ask): the channel's name before a line in the game's chat, [Olympus],
-- [Captains] or [Lords], is a link, as the game's own [Party], [Guild] or [1. General] are: a
-- left click opens the game's chat box with /ol, /olc or /oll in it, the cursor after it, ready
-- for the line. Only where this client may write in that channel now (Channels.CanWrite: a
-- member of its rank, the chats on, not taken off them nor timed out): elsewhere the plain name,
-- as before. At the click it is asked again, and a channel closed since says why instead.
-- How, on Forever's own UI (Blizzard_UIPanels_Game): its links of type "addon"
-- (LinkTypes.AddOn) go from SetItemRef to its AddOn handler, which only fires EventRegistry's
-- "SetItemRef" and calls the link handled (ItemRefHandlersShared.lua): no tooltip, no error, and
-- a Shift-click or a right-click does nothing there, as on the plain name before. The click is
-- ours after that, from a post-hook (hooksecurefunc keeps SetItemRef the game's own): a left
-- click on "addon:Olympus:chan:<A|C|L>" and nothing else, every other link left as the game
-- handled it. The game's own [Party] link (type "channel") can't be borrowed: its right-click
-- builds a menu from ChatTypeInfo, which has no entry of ours. A tab of Chattynator's gets the
-- link too, and its click comes here only if Chattynator hands its links to SetItemRef as the
-- game's own windows do: its code is not in this repository and that is not yet checked in game.
-- The chat box: ChatFrameUtil.OpenChat (ChatFrameUtil.lua:433), the one the game's own [Party]
-- handler calls (ItemRefHandlersShared.lua:37/42); the global ChatFrame_OpenChat is only its
-- alias, set while the loadDeprecationFallbacks setting is on (Deprecated_ChatFrame.lua:4/74),
-- and is used only where ChatFrameUtil has no OpenChat. The gamepad gate
-- (GamepadRegistry.lua's "chat-links"): the hook is registered at a login with mouse and
-- keyboard, or at the first switch to it, once a session; with the gamepad UI it does nothing
-- from its first line and no line gets the link. Opening the chat box from Olympus is the gate's
-- "chat-box", as a whisper is.
---------------------------------------------------------------------------

local TAG_LINK = "addon:Olympus:chan:"
Channels.TAG_LINK = TAG_LINK
local tagHooked = false

-- Whether this client may write in tier now, in the order Channels.Send checks it before a line
-- leaves. tell: why not, said in Send's words.
function Channels.CanWrite(tier, tell)
	local t = TIERS[tier]
	if not t then return false end
	local why
	if not ns.IsMember() then
		why = ns.MembersOnlyText()
	elseif not ns.SharedToolsHere() then
		local _, reason = ns.SharedToolsDenial()
		why = reason or L.FEDERATION_TOOLS_LOCKED
	elseif not Channels.CanUse(tier) then
		why = L[t.deny]:format(Label(tier))
	elseif not Channels.ChatOn() then
		why = ns.db and ns.db.addonChat == nil and L.CHAT_OFF_UNANSWERED or L.CHAT_OFF
	else
		local M = ns.Moderation
		local off = M and M.SelfOff and M.SelfOff()
		if off then
			why = M.YouText(off)
		else
			local WC = ns.WatchChat
			local timeout = WC and WC.SelfTimeout and WC.SelfTimeout()
			if timeout then
				if tell and WC.TellTimeout then WC.TellTimeout(timeout) end
				return false
			end
			-- (A chat warning's pause or hold, ChatStrikes.lua: told as Channels.Send tells it.)
			local block = WC and WC.ChatBlock and WC.ChatBlock()
			if not block then return true end
			if tell and WC.RefuseSend then WC.RefuseSend() end
			return false
		end
	end
	if tell then ns.Print(why) end
	return false
end

-- The game's opener of its chat box: ChatFrameUtil.OpenChat, else the deprecated global
-- ChatFrame_OpenChat (the same function, there only while loadDeprecationFallbacks is on); nil
-- when the gate refuses the chat box or the client has neither.
local function ChatOpener() -- gp:chat-box
	if not ns.Gate.Allowed("chat-box") then return nil end
	local U = ChatFrameUtil
	if type(U) == "table" and type(U.OpenChat) == "function" then return U.OpenChat end
	if type(ChatFrame_OpenChat) == "function" then return ChatFrame_OpenChat end
	return nil
end

-- Whether tier's name is a link on a line printed now: the hook in place, the gate allowing it and
-- the chat box, /ol, /olc and /oll registered, the game's chat box there to open, and the channel
-- this client's to write in.
function Channels.TagLinked(tier)
	return tagHooked and slashDone and ns.Gate.Allowed("chat-links") and ChatOpener() ~= nil
		and Channels.CanWrite(tier) or false
end

-- "[Olympus]", "[Captains]" or "[Lords]" before a line: the link where Channels.TagLinked says so.
-- No colour of its own: the line's, as [Party] is.
function Channels.Tag(tier)
	local name = "[" .. Label(tier) .. "]"
	if not Channels.TagLinked(tier) then return name end
	return "|H" .. TAG_LINK .. tier .. "|h" .. name .. "|h"
end

-- The chat window clicked, when it is one of the game's with its own box (the game's handler
-- opens the box of the window clicked, ChatFrameUtil.ChooseBoxForSend); else none, and the game
-- picks its box (a window of Chattynator's).
local function BoxFrame(frame)
	if type(frame) == "table" and type(frame.editBox) == "table" then return frame end
	return nil
end

-- A trusted Olympus link's prepared text into the clicked game chat window. The caller validates
-- the whole command; this helper does no sending and never presses Enter.
function Channels.OpenLinkChat(text, frame) -- gp:chat-box
	if not ns.Gate.Allowed("chat-links") or not ns.Gate.Allowed("chat-box") then return false end
	if type(text) ~= "string" or text == "" then return false end
	local open = ChatOpener()
	if not open then return false end
	ns.Gate.Used("chat-box")
	return pcall(open, text, BoxFrame(frame)) == true -- gp:chat-box
end

-- A link clicked in the game's chat (after SetItemRef, the game's work done): ours alone, a left
-- click without Shift. Returns true when it opened the chat box.
function Channels.TagClick(link, text, button, frame) -- gp:chat-box
	if not ns.Gate.Allowed("chat-links") or not ns.Gate.Allowed("chat-box") then return false end
	if type(issecretvalue) == "function" and (issecretvalue(link) == true or issecretvalue(button) == true) then return false end
	if type(link) ~= "string" or link:sub(1, #TAG_LINK) ~= TAG_LINK then return false end
	local tier = link:sub(#TAG_LINK + 1)
	if not TIERS[tier] or button ~= "LeftButton" or (IsShiftKeyDown and IsShiftKeyDown()) then return false end
	if not Channels.CanWrite(tier, true) then return false end
	return Channels.OpenLinkChat(TIERS[tier].slash .. " ", frame)
end

ns.Gate.Hooks("chat-links", { install = function() -- gp:chat-links!hook
	if tagHooked or type(hooksecurefunc) ~= "function" then return end
	tagHooked = pcall(hooksecurefunc, "SetItemRef", function(link, text, button, frame)
		if not ns.Gate.Allowed("chat-links") then return end
		if ns.Secret("chat link click", link, text, button) then return end
		ns.SafeCall("chat tag link", Channels.TagClick, link, text, button, frame)
		ns.SafeCall("recruit player link", function()
			local R = ns.Recruit
			local recruit = type(Codec.RecruitLinkName) == "function" and Codec.RecruitLinkName(link) or nil
			if recruit
				and type(R) == "table" and type(R.InviteLinkClick) == "function" then
				R.InviteLinkClick(link, text, button, frame)
			end
		end)
	end) == true
end })
ns.On("LOGIN", function() ns.Gate.Install("chat-links") end)
