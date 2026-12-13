local _, ns = ...

-- The existing High Council guild approval authorizes participation on Forever.
-- Native or exact signed ranks identify its operators. Explicit legacy signed rollout
-- policies retain their existing authority and expiry rules.
local Program, L = {}, ns.L
ns.FederationProgram = Program

local MAX_BLOB, MAX_GUILDS = 3000, 20
local MIN_TIME, MAX_LIFETIME = 1577836800, 31 * 86400
local enrollment = { field = "federationProgramPolicies", key = "program", current = {}, retained = {} }
local contributions = { field = "federationContributionPolicies", key = "contributions", current = {}, retained = {} }

local function Region(realm)
	return type(realm) == "string" and realm:match("^CAMWOW(%u%u)%d+Realm%d+%a+$") or "-"
end

local function Scope()
	local group, faction, region = ns.group, ns.faction, Region(ns.realm)
	if type(group) ~= "string" or group == "" or (faction ~= "Alliance" and faction ~= "Horde") then return end
	return group, faction, region, group .. "^" .. faction .. "^" .. region
end

local function Character(name, group, region)
	if type(name) ~= "string" or ns.Secret(nil, name) then return nil end
	local short, realm = name:match("^([%a\128-\255 ]+)%-([%w\128-\255']+)$")
	if not realm or #short > 48 or #realm > 40 or not short:match("^[^ ]+ ?[^ ]*$")
		or not ns.InGroup(realm) or Region(realm) ~= region then return nil end
	local family = ns.ForeverFamily(realm)
	if family and family ~= group then return nil end
	return ns.Fold(name)
end

local function Entries(body, group, region)
	local out, people, count = {}, {}, 0
	if body == "-" then return out end
	if body == "" or body:find("^!") or body:find("!$") or body:find("!!", 1, true) then return nil end
	for item in body:gmatch("[^!]+") do
		local guild, caretaker, official, primary = item:match("^([^=]+)=([^,]+),([^,]+),1(p?)$")
		if not guild or #guild > 72 or not guild:match("^[%a\128-\255][%a\128-\255 ]*$")
			or guild:find(" $") or select(2, guild:gsub("[^\128-\191]", "")) > 24 then return nil end
		local key = ns.Fold(guild)
		local owner, gm = Character(caretaker, group, region), Character(official, group, region)
		count = count + 1
		if count > MAX_GUILDS or out[key] or not owner or not gm or owner == gm or people[owner] or people[gm] then return nil end
		people[owner], people[gm] = true, true
		out[key] = { guild = guild, caretaker = caretaker, official = official, primary = primary == "p" }
	end
	return out
end

local function Read(blob, group, faction, region, kind)
	if type(blob) ~= "string" or #blob > MAX_BLOB or (kind == contributions and region == "-") then return nil end
	local text, revision, signedGroup, body, sig = blob:match("^(HT1~(%d+)~([^~]+)~[01]~([^~]*))~(%x+)$")
	revision = tonumber(revision)
	if signedGroup ~= group or not revision or revision < MIN_TIME or revision > 9999999999 then return nil end
	local policy
	for entry in body:gmatch("[^;]+") do
		local side, place, mode, start, finish, rows = entry:match("^%^" .. kind.key .. "%^([^%^]+)%^([^%^]+)%^([^%^]+)%^(%d+)%^(%d+)%^([^%^]*)$")
		if side == faction and place == region then
			start, finish = tonumber(start), tonumber(finish)
			if policy or (mode ~= "enforce" and mode ~= "off") or ((mode == "off" or kind == contributions) and rows ~= "-")
				or not start or not finish or start < MIN_TIME or finish <= start or finish - start > MAX_LIFETIME then return nil end
			policy = { revision = revision, mode = mode, start = start, finish = finish, guilds = Entries(rows, group, region) }
		end
	end
	if policy and ns.Sign and ns.Sign.Verify(text, sig) then return policy end
end

local function Cached(slot, blob, group, faction, region, scope, kind)
	if slot.blob ~= blob or slot.scope ~= scope then
		slot.blob, slot.scope = blob, scope
		slot.policy = Read(blob, group, faction, region, kind)
	end
	return slot.policy
end

local function Clock()
	local view = ns.Data and ns.Data.ServerTime and ns.Data.ServerTime()
	return view or ns.Now()
end

local function State(kind, at)
	local group, faction, region, scope = Scope()
	local db = ns.rdb
	if not scope or type(db) ~= "table" then return nil end
	local titles = db.councilTitles
	local blob = type(titles) == "table" and titles.blob or nil
	local current, retained, policies = kind.current, kind.retained, db[kind.field]
	local last = Cached(retained, type(policies) == "table" and policies[scope], group, faction, region, scope, kind)
	local policy = Cached(current, blob, group, faction, region, scope, kind)
	local now = Clock()
	-- Use the actual clock for saved activation. An optional time filters a grant, never promotes one.
	if policy and policy.start <= now and (not last or last.revision < policy.revision) then
		if type(policies) ~= "table" then policies = {}; db[kind.field] = policies end
		policies[scope] = blob
		retained.blob, retained.scope, retained.policy, last = blob, scope, policy, policy
	end
	if not last then return false, nil, nil, false end
	if last.mode ~= "enforce" then return false, nil, nil, true end
	at = type(at) == "number" and at or now
	if not policy or blob ~= retained.blob or policy.mode ~= "enforce"
		or not policy.guilds or now >= policy.finish or not (policy.start <= at and at < policy.finish) then return true, nil, nil, true end
	return true, policy.guilds, policy.revision, true
end

local function VerificationMode()
	local V = ns.Verify
	return ns.ForeverFamily(ns.realm) == ns.group and Region(ns.realm) ~= "-"
		and type(V) == "table" and not V.missing and type(V.Status) == "function"
end

-- A shard whose raw realm this client cannot name (Core: the ruleset family alone, ns.OwnForeverFamily).
-- Approvals are regional and the region is a realm name's, so the program could not be resolved there
-- and the Chat tab waited for a realm identity that no restart would bring. There the region is read
-- from this guild's master: the rank-0 row of the fresh native roster, where its GUID's shard has a
-- listed name of our family (ns.ListedRealmOfGUID). It is native evidence about our own guild alone,
-- and LocalEnrollment still wants that same character as the approval's guild master. The last fresh
-- roster's answer is kept for this guild while a roster is read again, so a refresh says "roster", as
-- on a named shard, and opens nothing. No such row, no region: unresolved, as before. Contributions
-- keep waiting for the realm itself (VerificationMode).
local function FamilyOnly()
	if ns.realm ~= "?" or type(ns.OwnForeverFamily) ~= "function" then return false end
	local family = ns.OwnForeverFamily()
	return family ~= nil and family == ns.group
end
local master = {} -- { guild, group, realm, full }: this guild's master, of the last fresh roster
local function MasterRealm()
	local guild = GetGuildInfo("player")
	if ns.Secret(nil, guild) or type(guild) ~= "string" or type(ns.ListedRealmOfGUID) ~= "function" then return nil end
	local roster = ns.Roster and ns.Roster.Fresh and ns.Roster.Fresh()
	if roster and type(roster.guild) == "string" and ns.Fold(roster.guild) == ns.Fold(guild) then
		master = { guild = guild, group = ns.group }
		for _, row in ipairs(roster.members or {}) do
			if row.rankIndex == 0 and type(row.full) == "string" then
				local realm = ns.ListedRealmOfGUID(ns.Roster.GuidOf(row.full))
				if realm and ns.ForeverFamily(realm) == ns.group then master.realm, master.full = realm, row.full end
				break
			end
		end
	end
	if master.guild ~= guild or master.group ~= ns.group then return nil end
	return master.realm, master.full
end
local function ScopeRegion()
	local region = Region(ns.realm)
	if region ~= "-" or not FamilyOnly() then return region end
	return Region(MasterRealm())
end
local function VerifyLoaded()
	local V = ns.Verify
	return type(V) == "table" and not V.missing and type(V.Status) == "function"
end
-- Whether approvals can be read here: on a named realm, or on an unnamed shard with a region (above).
local function Resolved()
	return VerificationMode() or (FamilyOnly() and VerifyLoaded() and ScopeRegion() ~= "-")
end
-- A scope found from the guild roster is new with that rule and starts strict: the program is in
-- force there even while no region resolves it, so nothing shared opens unapproved. A shard of the
-- shipped family map keeps what it had (in force only once resolved).
local function EnrollmentMode()
	if Resolved() then return true end
	return FamilyOnly() and VerifyLoaded() and type(ns.OwnScopeSource) == "function" and ns.OwnScopeSource() == "roster"
end

local function Same(a, b)
	return type(a) == "string" and type(b) == "string" and ns.Fold(a) == ns.Fold(b)
end

local function VerifiedEnrollment(guild, at)
	if not EnrollmentMode() or ns.IsRemovedGuild(guild) or (ns.Data.NetOff and ns.Data.NetOff(guild)) then return nil end
	local now = Clock()
	at = at or now
	if type(at) ~= "number" or at ~= at or at > now then return nil end
	local status, info = ns.Verify.Status(guild, now)
	if status ~= "verified" and status ~= "exempt" then return nil end
	local entry = info and info.entry
	if status == "verified" and (type(entry) ~= "table" or type(entry.at) ~= "number" or entry.at ~= entry.at or entry.at > at) then return nil end
	local caretaker = entry and entry.gm or info and info.gm
	local roster = ns.Roster.Fresh()
	if not caretaker and status == "exempt" and roster and Same(roster.guild, guild) then
		for _, row in ipairs(roster.members or {}) do
			if row.rankIndex == 0 then caretaker = row.full; break end
		end
	end
	local region = ScopeRegion()
	-- (On an unnamed shard a roster name carries no realm: our own master's is its listed shard's.)
	if caretaker and Region(ns.realm) == "-" and not caretaker:find("-", 1, true) then
		local realm, master = MasterRealm()
		if realm and Same(master, caretaker) then caretaker = caretaker .. "-" .. realm end
	end
	if caretaker and not Character(caretaker, ns.group, region) then return nil end
	return { guild = guild, caretaker = caretaker, verified = true, primary = ns.IsKingGuild(guild) == true }
end

local function KnownRank(name, guild)
	if not Character(name, ns.group, ScopeRegion()) then return nil end
	local roster = ns.Roster.Fresh()
	if roster and Same(roster.guild, guild) then return ns.Roster.RankOf(name) end
	local D = ns.Data
	if not D.CanRank or not D.CanRank(guild) or not D.AuthorizedRank then return nil end
	local rank, source = D.AuthorizedRank(name, guild)
	-- Legacy census rows group all officers under rank 1. Only an exact signed
	-- rank can distinguish the designated operator on another guild's client.
	if source == "signed" or source == "pinned" then return rank end
end

local function GuildNames()
	local out = {}
	local function Add(name) if type(name) == "string" and name ~= "" then out[ns.Fold(name)] = name end end
	for name in pairs(ns.rdb and ns.rdb.guilds or {}) do Add(name) end
	local verify = ns.rdb and ns.rdb.verify
	for _, row in pairs(type(verify) == "table" and type(verify.list) == "table" and verify.list or {}) do
		if type(row) == "table" then Add(row.guild) end
	end
	Add(GetGuildInfo("player"))
	if ns.KingGuildName then Add(ns.KingGuildName()) end
	return out
end

-- Workshop calls this on each side of replacing a signed titles list, including on first receipt.
function Program.RememberPolicy()
	State(enrollment)
	State(contributions)
end

-- (The Chat tab: on a shard without a raw realm, whether its approvals can be read at all.)
function Program.Resolved() return Resolved() end

function Program.Active()
	local active, _, _, legacy = State(enrollment)
	return legacy and active == true or (not legacy and EnrollmentMode()) or false
end

-- Returns rollout-active, followed by whether the current signed policy enables new contributions.
-- Expiry or omission suspends the CTA but cannot silently restore mandatory dues outside Prime.
function Program.ContributionsPolicy()
	local active, grant, _, legacy = State(contributions)
	if not legacy and VerificationMode() then return true, true end
	return active == true, grant ~= nil
end

local function Enrollment(guild, at)
	if type(guild) ~= "string" or ns.Secret(nil, guild) or guild == "" then return nil end
	local _, guilds, _, legacy = State(enrollment, at)
	if ns.IsRemovedGuild(guild) then return nil end
	if legacy then return guilds and guilds[ns.Fold(guild)] end
	return VerifiedEnrollment(guild, at)
end

function Program.BaseEnrolled(guild, at)
	return Enrollment(guild, at) ~= nil
end
function Program.IsEnrolled(guild, at)
	if not Program.BaseEnrolled(guild, at) then return false end
	local fugitives = ns.FederationFugitives
	return not (fugitives and fugitives.Suspended and fugitives.Suspended(guild))
end

function Program.Caretakers()
	local out = {}
	local _, guilds, _, legacy = State(enrollment)
	if not legacy then
		for _, guild in pairs(GuildNames()) do
			local row = Enrollment(guild)
			if row and row.caretaker then out[guild] = row.caretaker end
		end
		return out
	end
	for _, record in pairs(guilds or {}) do
		if not ns.IsRemovedGuild(record.guild) then out[record.guild] = record.caretaker end
	end
	return out
end

function Program.Roleholders(guild)
	local record = Enrollment(guild)
	if not record then return end
	if not record.verified then return record.caretaker, record.official end
	local candidates = {}
	local roster = ns.Roster.Fresh()
	if roster and Same(roster.guild, guild) then
		for _, row in ipairs(roster.members or {}) do
			if row.rankIndex == 1 and type(row.full) == "string" then candidates[#candidates + 1] = row.full end
		end
	else
		local row = ns.Data.Guild and ns.Data.Guild(guild)
		for _, officer in ipairs(type(row) == "table" and row.officers or {}) do
			local name = ns.FullName(officer.name, row.realm or ns.realm)
			if type(name) == "string" and KnownRank(name, guild) == 1 then candidates[#candidates + 1] = name end
		end
	end
	table.sort(candidates)
	return record.caretaker, candidates[1]
end

function Program.PrimaryGuilds()
	local out = {}
	local _, guilds, _, legacy = State(enrollment)
	if not legacy then
		for _, guild in pairs(GuildNames()) do
			local row = Enrollment(guild)
			if row and row.primary then out[guild] = true end
		end
		return out
	end
	for _, record in pairs(guilds or {}) do
		if record.primary then out[record.guild] = true end
	end
	return out
end

function Program.EnrollmentRevision()
	local _, _, revision, legacy = State(enrollment)
	-- Shared wire epoch, independent of how many approval records each peer has.
	-- VERIFY_CHANGED invalidates queued proofs and capacity observations.
	if not legacy and EnrollmentMode() then return 2 end
	return revision
end

-- Exact signed game identities; these roles confer no native permissions.
function Program.Role(name, guild, at)
	if type(name) ~= "string" or ns.Secret(nil, name) then return nil end
	local enrolled = Enrollment(guild, at)
	if not enrolled then return nil end
	local key = ns.Fold(name)
	if enrolled.verified then
		if enrolled.caretaker and key == ns.Fold(enrolled.caretaker) then
			local roster = ns.Roster.Fresh()
			if not roster or not Same(roster.guild, guild) or ns.Roster.RankOf(name) == 0 then return "caretaker" end
		elseif KnownRank(name, guild) == 1 then return "official" end
		return nil
	end
	if key == ns.Fold(enrolled.caretaker) then return "caretaker" end
	if key == ns.Fold(enrolled.official) then return "official" end
end

-- Our roster is stronger evidence for our own guild. Incomplete, stale or contradictory native
-- ranks deny local access even when another guild still holds its signed program record.
local function LocalEnrollment(at)
	local r = ns.Roster and ns.Roster.Fresh and ns.Roster.Fresh()
	local enrolled = r and Enrollment(r.guild, at)
	local fugitives = ns.FederationFugitives
	if enrolled and fugitives and fugitives.Suspended and fugitives.Suspended(r.guild) then return nil end
	if enrolled and enrolled.verified then
		if enrolled.caretaker and ns.Roster.RankOf(enrolled.caretaker) == 0 then return r.guild, enrolled end
		return nil
	end
	if enrolled and ns.Roster.RankOf(enrolled.caretaker) == 0 and ns.Roster.RankOf(enrolled.official) == 1 then
		return r.guild, enrolled
	end
end


function Program.LocalEnrollment(at)
	local guild = LocalEnrollment(at)
	return guild
end

function Program.ShowCaretaker()
	local _, enrolled = LocalEnrollment()
	ns.Print(enrolled and L.FEDERATION_CARETAKER:format(enrolled.caretaker) or L.FEDERATION_CARETAKER_UNAVAILABLE)
end
