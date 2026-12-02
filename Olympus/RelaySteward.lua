local _, ns = ...

-- (1.6.5, issue #116) The relay steward: a region's own relay list, signed in that region.
--
-- On Forever a relay is a name every client whispers (Relay.lua), and a whisper never crosses a
-- region. Every relay the code and the author's signed list named is a North American character, so
-- an EU client whispered names that were never there, left each out DEAD_FOR, and fell back to
-- provisional relays, which carry numbers alone (RelayFallback.lua). Only the author's key signs the
-- lists, so EU could not name relays of its own.
--
-- The author now signs a certificate of the role "relays" (FederationAuthority.lua,
-- scripts/federation-sign.py) to one character, for one region, ruleset and faction (its scope,
-- "EU:ForeverPvE:Alliance"). That character signs the relay list of its scope with its own key, in
-- the game (/oly federation relays sign), and every client of that scope checks it before it counts:
--   RS1~<scope>~<time>~<First Surname>,...~<certificate, base64>~<signature, base64>
-- The certificate inside is the author's word (Sign.lua's key), the list the steward's (Ed25519, the
-- certificate's key), so nobody else can make or change one. The newest list of our scope is kept;
-- it stops counting when its certificate expires or is revoked (Relay.Names then has none of it).
-- Another region's or side's list is never taken.
--
-- How it travels, as SW~<list> (older clients have no SW handler and ignore it):
--   - over GUILD about every SHARE_EVERY, by about SHARERS of a guild's addon users, and once soon
--     after a client takes a newer list from outside its guild (PassOn);
--   - on the channel about every SHARE_EVERY, by the steward or a relay the list names;
--   - by whisper, asked for: a relay or provisional relay holding a list tells each reporter that
--     registers with it the list's time, at most once per OFFER_GAP (SW~N~<time>, one whisper); a
--     reporter holding none, or an older one, asks (SW~Q) and gets it. Reporters are one per guild,
--     so every guild that registers anywhere gets it, and passes it on over GUILD.
-- A list can also be pasted into the certificate box (/oly federation certificate), for the first
-- copy in a guild: the steward copies it with /oly federation relays copy.

local S = {}
ns.RelaySteward = S

S.NAMES_MAX = 16          -- relays one list names at most (Relay.MAX_RELAYS holds every source)
S.NAME_MAX = 48
S.BLOB_MAX = 2800         -- a list's bytes at most: the certificate inside is most of it
S.SKEW = 300              -- a list dated this far ahead of our clock still counts
S.SHARE_EVERY = 1800
S.SHARERS = 3
S.OFFER_GAP = 86400
S.ASK_GAP = 600           -- a notice from the same holder, asked about at most this often
S.ANSWER_GAP = 3600       -- one copy a holder whispers to one asker in this long
S.CHECKS_PER_MIN = 6      -- lists heard and checked a minute at most (a signature check is heavy)
S.CHECK_GAP = 60          -- per sender
S.PASS_MIN, S.PASS_SPREAD = 2, 13
S.KEPT_MAX = 512          -- names kept in each of the small tables below
S.random = math.random

local NONE = {}
local checking = 0
local checks = {}                -- times of the checks of the last minute
local checkedFrom = {}           -- sender (lower) -> when its last list was checked
local falseLists, falseCount = {}, 0
local offered, answered, asked = {}, {}, {}   -- name (lower) -> when
local lastShared = { GUILD = -math.huge, CHANNEL = -math.huge }
local heard = {}                 -- lane -> { blob, at }: the list last heard there
local serial = 0

local function Now() return ns.Now() end
local function Clock() return math.floor(ns.Data and ns.Data.ServerTime and ns.Data.ServerTime() or ns.Now()) end
local function Lower(s) return type(s) == "string" and s:lower() or "" end
local function Authority()
	local A = ns.FederationAuthority
	return type(A) == "table" and type(A.Certificate) == "function" and type(A.Scope) == "function" and A or nil
end
local function Scope() local A = Authority(); return A and A.Scope() or nil end
local function Number(s)
	local n = type(s) == "string" and #s <= 10 and tonumber(s)
	return n and n == math.floor(n) and n >= 1577836800 and n <= 9999999999 and n or nil
end
-- Canonical base64url of at most `max` bytes, or nil.
local function Decode(s, max)
	local E = ns.Ed25519
	if not E or type(s) ~= "string" or #s == 0 or #s > math.ceil(max * 4 / 3) + 4 or s:find("[^%w_%-]") then return nil end
	local value = E.FromB64(s)
	return value and #value <= max and E.ToB64(value) == s and value or nil
end
-- A small table of names and times, emptied when full.
local function Mark(t, key, now)
	if t[key] == nil then
		local n = 0
		for _ in pairs(t) do n = n + 1 end
		if n >= S.KEPT_MAX then for k in pairs(t) do t[k] = nil end end
	end
	t[key] = now
end

-- The list's parts, read only (nothing checked but its shape): nil unless well formed, its names
-- "First Surname" (one or two words, as Forever's names are), each once, NAMES_MAX at most.
function S.Parse(blob)
	if type(blob) ~= "string" or #blob > S.BLOB_MAX or blob:find("[|%c]") then return nil end
	local body, sig = blob:match("^(RS1~.+)~([^~]+)$")
	if not body then return nil end
	local scope, at, list, certificate = body:match("^RS1~([^~]+)~(%d+)~([^~]+)~([^~]+)$")
	at = Number(at)
	if not scope or not at then return nil end
	local names, seen = {}, {}
	for name in (list .. ","):gmatch("([^,]*),") do
		if #name == 0 or #name > S.NAME_MAX or name:sub(-1) == " " or not name:match("^[%a\128-\255]+ ?[%a\128-\255]*$") then return nil end
		local key = Lower(name)
		if seen[key] or #names >= S.NAMES_MAX then return nil end
		seen[key], names[#names + 1] = true, name
	end
	return { scope = scope, at = at, names = names, certificate = certificate, sig = sig, body = body, blob = blob }
end

-- The list checked whole (heavy: run it off the frame, in ns.Ed25519.Run): the parts, then our
-- scope, the author's certificate of the role "relays" for that scope, live now and when the list
-- was signed, then the steward's signature. The record, or nil.
function S.Check(blob, now)
	local A, E = Authority(), ns.Ed25519
	local r = S.Parse(blob)
	now = now or Clock()
	if not r or not A or not E or r.scope ~= A.Scope() or r.at > now + S.SKEW then return nil end
	local wire, sig = Decode(r.certificate, 3000), Decode(r.sig, 64)
	if not wire or not sig or #sig ~= 64 then return nil end
	local cert = A.Certificate(wire, now)
	if not cert or cert.role ~= "relays" or cert.scope ~= r.scope or r.at < cert.issued or r.at >= cert.expires then return nil end
	if not E.Verify(cert.key, r.body, sig) then return nil end
	r.steward, r.expires, r.id = cert.issuer, cert.expires, cert.id
	return r
end

-- The list we hold for our scope while it counts (its certificate live and not revoked), or nil.
function S.Held()
	local A, scope = Authority(), Scope()
	local s = ns.rdb and ns.rdb.relaySteward
	local h = A and scope and type(s) == "table" and s[scope]
	if type(h) ~= "table" or type(h.names) ~= "table" or type(h.blob) ~= "string" or type(h.expires) ~= "number"
		or h.expires <= Clock() or A.Revoked(h.id) then return nil end
	return h
end
-- Its relays ("First Surname"), none without one (Relay.Names takes them first).
function S.Names()
	local h = S.Held()
	return h and h.names or NONE
end
function S.Named(name)
	local key = Lower(ns.ShortName(name or ""))
	if key == "" then return false end
	for _, n in ipairs(S.Names()) do if Lower(n) == key then return true end end
	return false
end

local function Keep(r)
	if not ns.rdb then return false end
	local live = S.Held()
	-- The newer wins; at the same time, the same choice on every client.
	if live and (r.at < live.at or (r.at == live.at and r.blob <= live.blob)) then return false end
	if type(ns.rdb.relaySteward) ~= "table" then ns.rdb.relaySteward = {} end
	ns.rdb.relaySteward[r.scope] = { at = r.at, names = r.names, blob = r.blob, steward = r.steward, expires = r.expires, id = r.id }
	ns.Log("relay steward: a signed list of %d relays from %s (%d)", #r.names, tostring(r.steward), r.at)
	ns.Fire("DATA_CHANGED")
	return true
end

local function GuildUsers()
	return (ns.Comm.PeerCount and ns.Comm.PeerCount() or 0) + 1
end
local function Quiet() return ns.QuietPresence ~= nil and ns.QuietPresence() == true end

-- The list we hold, on a lane ("GUILD", "CHANNEL"), or whispered to `to`.
function S.Share(dist, to)
	local h = S.Held()
	if not h or Quiet() then return false end
	local word = "SW~" .. h.blob
	if dist == "WHISPER" then
		if type(to) ~= "string" or to == "" then return false end
		serial = (serial + 1) % 1000
		return ns.Comm.SendBatch("WHISPER", ns.Codec.Chunk(word, "S" .. serial), "relay steward " .. Lower(to), to, false) ~= false
	end
	if dist ~= "GUILD" and dist ~= "CHANNEL" then return false end
	lastShared[dist] = Now()
	return ns.Comm.SendChunked(word, false, dist, nil, nil, "relay steward " .. dist) ~= false
end

-- A list taken from outside our guild (whispered, pasted, the channel): once over GUILD, soon,
-- unless the same list is heard there first. From the channel every guildmate took it at once, so
-- about SHARERS of them.
local function PassOn(blob, dist)
	if dist == "CHANNEL" and S.random() > math.min(1, S.SHARERS / GuildUsers()) then return end
	local since = Now()
	ns.After(S.PASS_MIN + S.random() * S.PASS_SPREAD, "relay steward pass on", function()
		local h, g = S.Held(), heard.GUILD
		if not h or h.blob ~= blob or (g and g.blob == blob and g.at >= since) then return end
		S.Share("GUILD")
	end)
end

function S.Looks(text) return type(text) == "string" and text:match("^%s*RS1~") ~= nil end

-- A list heard (sender: the server's name for who sent it) or pasted (sender nil: says what came of
-- it). Cheap refusals first; the checks off the frame, within a budget for lists heard.
function S.Take(blob, sender, dist)
	local pasted = sender == nil
	local function Say(key) if pasted then ns.Print(ns.L[key]) end end
	if pasted and type(blob) == "string" then blob = blob:match("^%s*(.-)%s*$") end
	local r = S.Parse(blob)
	if not r or r.scope ~= Scope() or not ns.Ed25519 then Say("RELAY_STEWARD_REFUSED") return false, "invalid" end
	local live = S.Held()
	if live and (live.blob == blob or r.at < live.at) then Say("RELAY_STEWARD_HELD") return false, "held" end
	if falseLists[blob] then Say("RELAY_STEWARD_REFUSED") return false, "false" end
	if not pasted then
		local now, key = Now(), Lower(sender)
		for i = #checks, 1, -1 do if now - checks[i] >= 60 then table.remove(checks, i) end end
		if now - (checkedFrom[key] or -math.huge) < S.CHECK_GAP or #checks >= S.CHECKS_PER_MIN or checking >= 2 then return false, "busy" end
		Mark(checkedFrom, key, now)
		checks[#checks + 1] = now
	end
	checking = checking + 1
	local queued = ns.Ed25519.Run(function() return S.Check(blob, Clock()) end, function(ok, got)
		checking = math.max(0, checking - 1)
		if not ok then Say("RELAY_STEWARD_BUSY") return end
		if not got then
			if falseCount >= 100 then falseLists, falseCount = {}, 0 end
			falseLists[blob], falseCount = true, falseCount + 1
			if sender then ns.Log("relay steward: a list from %s failed its checks", tostring(sender)) end
			Say("RELAY_STEWARD_REFUSED")
			return
		end
		if not Keep(got) then Say("RELAY_STEWARD_HELD") return end
		Say("RELAY_STEWARD_TAKEN")
		if dist ~= "GUILD" then PassOn(got.blob, dist) end
	end)
	if not queued then
		checking = math.max(0, checking - 1)
		Say("RELAY_STEWARD_BUSY")
		return false, "busy"
	end
	return true
end

-- A reporter registered with us (a relay, Relay.HandleIn; a provisional relay, RelayFallback): told
-- the time of the list we hold, once per OFFER_GAP. One whisper; it asks for the list if it lacks it.
function S.Offer(name)
	local h = S.Held()
	if not h or type(name) ~= "string" or name == "" or Quiet() then return false end
	name = ns.FullName(name)
	local key, now = Lower(name), Now()
	if key == Lower(ns.me) or now - (offered[key] or -math.huge) < S.OFFER_GAP then return false end
	Mark(offered, key, now)
	return ns.Comm.Whisper(name, "SW~N~" .. h.at, "relay steward notice " .. key, false) ~= false
end

function S.Receive(dist, sender, text)
	if type(text) ~= "string" or type(sender) ~= "string" or sender == "" then return false end
	sender = ns.FullName(sender)
	local key, now = Lower(sender), Now()
	if dist == "WHISPER" and text == "SW~Q" then
		-- Only someone we told, once an hour: nobody makes us whisper lists to strangers.
		if now - (offered[key] or -math.huge) >= S.OFFER_GAP or now - (answered[key] or -math.huge) < S.ANSWER_GAP then return false end
		Mark(answered, key, now)
		return S.Share("WHISPER", sender)
	end
	local at = text:match("^SW~N~(%d+)$")
	if at then
		local h = S.Held()
		at = Number(at)
		if dist ~= "WHISPER" or not at or (h and h.at >= at) or at > Clock() + S.SKEW or Quiet()
			or now - (asked[key] or -math.huge) < S.ASK_GAP then return false end
		Mark(asked, key, now)
		return ns.Comm.Whisper(sender, "SW~Q", "relay steward ask " .. key, false) ~= false
	end
	local blob = text:match("^SW~(RS1~.+)$")
	if not blob or (dist ~= "GUILD" and dist ~= "CHANNEL" and dist ~= "WHISPER") then return false end
	if dist ~= "WHISPER" then heard[dist] = { blob = blob, at = now } end
	if key == Lower(ns.me) then return false end
	return S.Take(blob, sender, dist) == true
end

-- The steward signs its scope's list (names: "First Surname" each). done(ok, record) once checked.
function S.Sign(names, done)
	local A = Authority()
	local wire, cert
	if A and A.OwnCertificate then wire, cert = A.OwnCertificate("relays") end
	if not wire then return false, "certificate" end
	if type(names) ~= "table" or #names == 0 then return false, "names" end
	local body = table.concat({ "RS1", cert.scope, Clock(), table.concat(names, ","), ns.Ed25519.ToB64(wire) }, "~")
	if not S.Parse(body .. "~-") then return false, "names" end
	local queued = ns.Ed25519.Run(function()
		local sig = ns.Debts.Sign(body)
		if not sig then return nil end
		return S.Check(body .. "~" .. ns.Ed25519.ToB64(sig), Clock())
	end, function(ok, r)
		local kept = ok and r and Keep(r)
		if kept then
			S.Share("GUILD"); S.Share("CHANNEL")
			-- The relays it names hear of it first: each is in a guild of its own.
			for _, n in ipairs(r.names) do S.Offer(n) end
		end
		if done then done(kept and true or false, r) end
	end)
	if not queued then return false, "busy" end
	return true
end

-- Every minute: our share of the list over GUILD (and on the channel, the steward and its relays).
function S.Tick()
	local h = S.Held()
	if not h or Quiet() then return end
	local now = Now()
	for _, dist in ipairs({ "GUILD", "CHANNEL" }) do
		local last = heard[dist]
		local recent = last and last.blob == h.blob and now - last.at < S.SHARE_EVERY / 2
		if now - lastShared[dist] >= S.SHARE_EVERY and not recent then
			lastShared[dist] = now -- (one draw per period, whatever it gives)
			local mine = S.Named(ns.me) or Lower(ns.FullName(h.steward or "")) == Lower(ns.me)
			local odds = dist == "GUILD" and S.SHARERS / GuildUsers() or (mine and S.SHARERS / math.max(1, #h.names) or 0)
			if S.random() <= math.min(1, odds) then S.Share(dist) end
		end
	end
end

-- /oly federation relays [sign <First Surname>, ... | copy | share]
function S.Slash(rest)
	local L = ns.L
	rest = type(rest) == "string" and rest or ""
	local list = rest:match("^sign%s+(.+)$")
	if list then
		local names = {}
		for name in (list .. ","):gmatch("([^,]*),") do
			name = name:match("^%s*(.-)%s*$")
			if name ~= "" then names[#names + 1] = name end
		end
		local ok, why = S.Sign(names, function(kept) ns.Print(kept and L.RELAY_STEWARD_SIGNED or L.RELAY_STEWARD_SIGN_FAILED) end)
		if not ok then ns.Print(why == "certificate" and L.RELAY_STEWARD_NO_CERTIFICATE or why == "names" and L.RELAY_STEWARD_BAD_NAMES or L.RELAY_STEWARD_BUSY) end
		return
	end
	local h = S.Held()
	if rest == "copy" then
		if h then ns.UI.ShowCopy(L.RELAY_STEWARD_COPY_TITLE, h.blob) else ns.Print(L.RELAY_STEWARD_NONE) end
	elseif rest == "share" then
		ns.Print((h and S.Share("GUILD")) and L.RELAY_STEWARD_SHARED or L.RELAY_STEWARD_NONE)
	elseif h then
		ns.Print(L.RELAY_STEWARD_STATUS:format(tostring(h.steward), date and date("%Y-%m-%d", h.expires) or tostring(h.expires), table.concat(h.names, ", ")))
	else
		ns.Print(L.RELAY_STEWARD_NONE)
	end
end

function S.Reset() -- tests
	checking, checks, checkedFrom, falseLists, falseCount = 0, {}, {}, {}, 0
	offered, answered, asked, heard = {}, {}, {}, {}
	lastShared = { GUILD = -math.huge, CHANNEL = -math.huge }
end

ns.Comm.RelayPieces({ SW = true })
ns.Comm.Handle("SW", function(...) return S.Receive(...) end)
ns.On("LOGIN", function()
	ns.Every(60, "relay steward", S.Tick)
end)
