-- Run the real Core event handlers in a fresh namespace. Readiness and native chat
-- fields follow the client APIs/events listed in fixtures/forever-api.lua; no addon
-- message or invented native-id map participates in these recovery scenarios.
local host, test, eq, ROOT = ...
local API = assert(loadfile(ROOT .. "tests/fixtures/forever-api.lua"))()

local function Client(saved)
	local state = { first = "Lida", second = "Fenn", guid = "Player-8999-00000001", realm = "", profileRealm = "",
		events = {}, timers = {}, errors = {}, printed = {}, now = 1796300000 }
	local frames, env = {}, {}
	setmetatable(env, { __index = _G })
	env._G, env.WOW_PROJECT_ID, env.OlympusDB = env, 18, saved or {}
	env.GetRealmName, env.GetNormalizedRealmName = function() return state.realm end, function() return state.realm end
	env.GetBuildInfo = function() return "1.60.1", "71139", "", 16001 end
	env.GetRealmID, env.GetNativeRealmID = function() return 0 end, function() return 0 end
	env.UnitGUID = function(unit) if unit == "player" then return state.guid end end
	env.UnitFullName = function(unit) if unit == "player" then return state.first, state.second end end
	env.GetPlayerInfoByGUID = function(guid)
		assert(API.globals.GetPlayerInfoByGUID, "native GUID lookup exists in the extracted client")
		if guid == state.guid then return "Warrior", "WARRIOR", "Human", "Human", 2, state.profileName or "Lida Fenn", state.profileRealm end
	end
	env.UnitFactionGroup = function() return state.faction or "Alliance" end
	env.IsInGuild = function() return true end
	env.GetGuildInfo = function() return "Olympus Ember", "Member", 3 end
	env.SlashCmdList, env.StaticPopupDialogs = {}, {}
	env.CreateFrame = function()
		local f = { events = {}, scripts = {} }
		function f:RegisterEvent(event)
			assert(API.events[event], "native event exists in the extracted client: " .. event)
			self.events[event] = true
		end
		function f:SetScript(kind, fn) self.scripts[kind] = fn end
		frames[#frames + 1] = f
		return f
	end
	local ns = { L = host.L }
	local load = assert(loadfile(ROOT .. "Olympus/Core.lua"))
	setfenv(load, env)("Olympus", ns)
	assert(loadfile(ROOT .. "Olympus/RealmIdentityData.lua"))("Olympus", ns)
	ns.Now = function() return state.now end
	ns.CaptureError = function(where, err) state.errors[#state.errors + 1] = where .. ": " .. tostring(err) end
	ns.Print = function(text) state.printed[#state.printed + 1] = text end
	ns.Log = function() end
	ns.After = function(seconds, where, fn) state.timers[#state.timers + 1] = { seconds = seconds, where = where, fn = fn } end
	ns.Every = function() end
	local fire = ns.Fire
	ns.Fire = function(event, ...)
		state.events[#state.events + 1] = { event, ... }
		return fire(event, ...)
	end
	function state:Emit(event, ...)
		for _, f in ipairs(frames) do if f.events[event] then f.scripts.OnEvent(f, event, ...) end end
		eq(#self.errors, 0, self.errors[1])
	end
	function state:Count(event)
		local n = 0
		for _, e in ipairs(self.events) do if e[1] == event then n = n + 1 end end
		return n
	end
	function state:Chat(sender, guid, text, event)
		self:Emit(event or "CHAT_MSG_GUILD", text or "hello", sender, "", "", "", "", 0, 0, "", 0, 0, guid)
	end
	function state:Retry()
		for i, t in ipairs(self.timers) do
			if t.where == "native realm identity" then table.remove(self.timers, i); t.fn(); return true end
		end
		return false
	end
	state.ns, state.env = ns, env
	return state
end

local REALM = "CAMWOWEU1Realm9PvP" -- invented realm; no shipped mapping is added

test("realm recovery startup: fresh clients name missing files and warn once without repeating login", function()
	for _, scope in ipairs({ "known", "unknown" }) do
		local c, logged = Client(), {}
		if scope == "known" then c.profileRealm = REALM end
		c.ns.Log = function(fmt, ...) logged[#logged + 1] = fmt:format(...) end
		c:Emit("ADDON_LOADED", "Olympus")
		c:Emit("PLAYER_LOGIN")
		eq(c.ns.Letters.missing, true); eq(c.ns.ChatWindow.missing, true)
		local function MissingNotices()
			local n = 0
			for _, line in ipairs(logged) do
				if line:find("not loaded until the game restarts", 1, true) then
					assert(line:find("Letters.lua", 1, true), scope .. ": the login names Letters.lua")
					assert(line:find("ChatWindow.lua", 1, true), scope .. ": the login names ChatWindow.lua")
					n = n + 1
				end
			end
			return n
		end
		eq(MissingNotices(), 1, scope .. ": one fresh-login missing-file list")
		eq(c.printed[1], host.L.RESTART_NEEDED, scope .. ": restart warning at login")
		local printed = #c.printed
		c:Emit("PLAYER_LOGIN")
		eq(MissingNotices(), 1, scope .. ": a duplicate event does not repeat the warning")
		eq(#c.printed, printed)
		eq(c:Count("INIT"), 1); eq(c:Count("LOGIN"), 1, scope .. ": startup runs once")
	end
end)

test("realm recovery native: an unknown GUID uses only a nonempty native own-player realm", function()
	local c = Client()
	c.profileRealm = REALM
	c:Emit("ADDON_LOADED", "Olympus")
	eq(c.ns.CurrentRealm(), REALM)
	eq(c.ns.group, "ForeverPvP")
	eq(c.ns.db.nativeRealmNames[8999], REALM)
	c:Emit("PLAYER_LOGIN")
	eq(c.ns.me, "Lida Fenn-" .. REALM)
	eq(c:Count("INIT"), 1); eq(c:Count("LOGIN"), 1)
	eq(c.ns.RealmIdentityReady(), true)
end)

test("realm recovery native: UnitFullName can supply an actual realm without treating a surname as one", function()
	local c = Client()
	c.first, c.second = "Lida Fenn", REALM
	c:Emit("ADDON_LOADED", "Olympus")
	eq(c.ns.realm, REALM)
	c:Emit("PLAYER_LOGIN")
	eq(c.ns.me, "Lida Fenn-" .. REALM)
	local unknown = Client()
	unknown:Emit("ADDON_LOADED", "Olympus")
	eq(unknown.ns.realm, "?", "the native surname is not a realm")
	unknown.profileName, unknown.profileRealm = "Another Player", REALM
	eq(unknown.ns.CurrentRealm(), "?", "a mismatched native name supplies no own identity")
end)

test("realm recovery late: indefinite initial blank keeps UI lifecycle then recovers existing roles exactly once", function()
	local raw = "CAMWOWUS1Realm9PvP" -- a US member of the legacy family-wide council
	local council = { realm = "ForeverPvP", names = { ["lida fenn"] = "Lida Fenn" } }
	local pvp, pve = { guilds = {}, council = council }, { guilds = {}, keep = true }
	local unknown = { guilds = { old = { total = 50 } }, keep = true }
	local inspect = { players = {} }
	local c = Client({ configVersion = 3, blocked = { troll = true }, inspect = inspect,
		realms = { ForeverPvP = pvp, ForeverPvE = pve, ["?"] = unknown } })
	c:Emit("ADDON_LOADED", "Olympus")
	c:Emit("PLAYER_LOGIN")
	eq(c:Count("INIT"), 1, "read-only UI/Accord initialization is not withheld")
	eq(c:Count("LOGIN"), 1, "native collectors can start while unknown")
	eq(c.ns.RealmIdentityReady(), false)
	eq(c.ns.rdb, unknown)
	eq(c.ns.db.inspect, inspect, "no unknown-scope character migration")
	for _ = 1, 3 do assert(c:Retry()); eq(c.ns.realm, "?") end
	c.profileRealm = raw
	assert(c:Retry())
	eq(c.ns.realm, raw); eq(c.ns.group, "ForeverPvP")
	eq(c.ns.me, "Lida Fenn-" .. raw)
	eq(c.ns.rdb, pvp); eq(c.ns.rdb.council, council)
	eq(c.ns.IsHighCouncillor(c.ns.me), true, "the retained appointment is usable in the recovered family")
	eq(c.ns.rdb.inspect, inspect)
	eq(c.ns.db.blocked["troll-" .. raw:lower()], true)
	eq(c.ns.db.realms["?"], unknown); eq(unknown.keep, true)
	eq(unknown.guilds.old.total, 50, "unknown reports are not relabeled as the known family")
	eq(c.ns.db.realms.ForeverPvE, pve)
	eq(c:Count("INIT"), 1); eq(c:Count("LOGIN"), 1)
	eq(c:Count("REALM_IDENTITY_CHANGED"), 1); eq(c:Count("DATA_CHANGED"), 1)
	for _, e in ipairs(c.events) do if e[1] == "REALM_IDENTITY_CHANGED" then eq(e[2], "?"); eq(e[3], "?") end end
	c:Emit("GUILD_ROSTER_UPDATE"); c:Emit("PLAYER_ENTERING_WORLD"); c:Emit("PLAYER_LOGIN")
	eq(c:Count("INIT"), 1); eq(c:Count("LOGIN"), 1); eq(c:Count("REALM_IDENTITY_CHANGED"), 1)
	eq(c:Retry(), false, "no polling continues after recovery")
end)

test("realm recovery native chat: only our exact server-stamped GUID can identify an unknown realm", function()
	local c = Client()
	c:Emit("ADDON_LOADED", "Olympus"); c:Emit("PLAYER_LOGIN")
	c:Chat("Other Player-" .. REALM, "Player-8999-00000002")
	c:Chat("Lida Fenn-" .. REALM, "Player-8998-00000001")
	c:Chat("Lida Fenn", c.guid, "claiming " .. REALM)
	c:Emit("CHAT_MSG_ADDON", "OLYMPUS", "Lida Fenn-" .. REALM, "GUILD", "Other Player")
	eq(c.ns.realm, "?"); eq(c.ns.db.nativeRealmNames, nil)
	c:Chat("Lida Fenn-" .. REALM, c.guid)
	eq(c.ns.realm, REALM); eq(c.ns.me, "Lida Fenn-" .. REALM)
	eq(c:Count("INIT"), 1); eq(c:Count("LOGIN"), 1)
	eq(c:Count("REALM_IDENTITY_CHANGED"), 1)
end)

test("realm recovery late: a native realm arriving after PLAYER_LOGIN changes scope without repeating lifecycle", function()
	local c = Client()
	c:Emit("ADDON_LOADED", "Olympus"); c:Emit("PLAYER_LOGIN")
	local unknown = c.ns.rdb
	eq(c.ns.realm, "?"); eq(c:Count("INIT"), 1); eq(c:Count("LOGIN"), 1)
	c.realm = REALM -- the existing native realm API resolves after login
	c:Emit("PLAYER_ENTERING_WORLD")
	eq(c.ns.realm, REALM); eq(c.ns.group, "ForeverPvP")
	eq(c.ns.db.realms["?"], unknown)
	eq(c:Count("INIT"), 1); eq(c:Count("LOGIN"), 1); eq(c:Count("REALM_IDENTITY_CHANGED"), 1)
end)

test("realm recovery late: faction readiness selects the recovered faction's existing store", function()
	local alliance, horde = { guilds = {} }, { guilds = {}, keep = true }
	local c = Client({ realms = { ForeverPvP = alliance }, horde = { realms = { ForeverPvP = horde } } })
	c:Emit("ADDON_LOADED", "Olympus"); c:Emit("PLAYER_LOGIN")
	c.faction, c.realm = "Horde", REALM
	c:Emit("UNIT_NAME_UPDATE", "player")
	eq(c.ns.faction, "Horde"); eq(c.ns.rdb, horde)
	eq(c.ns.db.realms.ForeverPvP, alliance); eq(c.ns.db.horde.realms.ForeverPvP, horde)
	eq(c:Count("INIT"), 1); eq(c:Count("LOGIN"), 1)
end)

test("realm recovery native: secret/erroring lookup and conflicting native cache remain unknown", function()
	local c = Client()
	c.env.GetPlayerInfoByGUID = function() error("lookup unavailable") end
	c:Emit("ADDON_LOADED", "Olympus"); c:Emit("PLAYER_LOGIN")
	eq(c.ns.realm, "?")
	c.env.GetPlayerInfoByGUID = function() return "Warrior", "WARRIOR", "Human", "Human", 2, "Lida Fenn", REALM end
	c.env.issecretvalue = function(v) return v == REALM end
	eq(c.ns.CurrentRealm(), "?")
	c.env.issecretvalue = function() error("secret check unavailable") end
	eq(c.ns.CurrentRealm(), "?")
	c.env.issecretvalue = function() return false end
	c.ns.db.nativeRealmNames = { [8999] = false }
	eq(c.ns.CurrentRealm(), "?", "a conflicted native mapping cannot be repaired by a guess")
end)

test("realm recovery native: changed native realm and repeated character load keep family stores separate", function()
	local c = Client()
	c.profileRealm = REALM
	c:Emit("ADDON_LOADED", "Olympus"); c:Emit("PLAYER_LOGIN")
	local pvp, oldName = c.ns.rdb, c.ns.me
	pvp.council = { realm = "ForeverPvP", names = { ["lida fenn"] = "Lida Fenn" } }
	c.guid, c.profileRealm = "Player-8998-00000002", "CAMWOWEU1Realm8RP"
	c:Emit("PLAYER_ENTERING_WORLD")
	eq(c.ns.group, "ForeverRP"); assert(c.ns.rdb ~= pvp)
	eq(c.ns.db.realms.ForeverPvP, pvp); eq(c.ns.IsHighCouncillor(oldName), false)
	eq(c:Count("REALM_IDENTITY_CHANGED"), 1)
	c:Emit("ADDON_LOADED", "Olympus"); c:Emit("PLAYER_LOGIN")
	eq(c.ns.group, "ForeverRP"); eq(c:Count("INIT"), 2); eq(c:Count("LOGIN"), 2)
	eq(c.ns.db.realms.ForeverPvP, pvp)
end)


test("realm recovery native channel: an own server-stamped channel echo recovers an unknown identity without repeating login", function()
	local c = Client()
	c:Emit("ADDON_LOADED", "Olympus"); c:Emit("PLAYER_LOGIN")
	c:Chat("Lida Fenn-" .. REALM, c.guid, "ordinary channel text", "CHAT_MSG_CHANNEL")
	eq(c.ns.realm, REALM); eq(c.ns.me, "Lida Fenn-" .. REALM)
	eq(c.ns.db.nativeRealmNames[8999], REALM)
	eq(c:Count("INIT"), 1); eq(c:Count("LOGIN"), 1)
	eq(c:Count("REALM_IDENTITY_CHANGED"), 1)
	c:Chat("Lida Fenn-" .. REALM, c.guid, "a repeated native echo", "CHAT_MSG_CHANNEL")
	eq(c:Count("REALM_IDENTITY_CHANGED"), 1)
end)

test("realm recovery native channel: peer GUIDs, body claims and contradictory mappings supply no own realm", function()
	local c = Client()
	c:Emit("ADDON_LOADED", "Olympus"); c:Emit("PLAYER_LOGIN")
	c:Chat("Other Player-" .. REALM, "Player-8999-00000002", "same native server id", "CHAT_MSG_CHANNEL")
	c:Chat("Lida Fenn-" .. REALM, "Player-8998-00000001", "different native server id", "CHAT_MSG_CHANNEL")
	c:Chat("Lida Fenn", c.guid, "claiming " .. REALM, "CHAT_MSG_CHANNEL")
	eq(c.ns.realm, "?"); eq(c.ns.db.nativeRealmNames, nil)
	eq(c:Count("REALM_IDENTITY_CHANGED"), 0)
	c.ns.db.nativeRealmNames = { [8999] = false }
	c:Chat("Lida Fenn-" .. REALM, c.guid, "native echo after a conflict", "CHAT_MSG_CHANNEL")
	eq(c.ns.realm, "?"); eq(c.ns.db.nativeRealmNames[8999], false)
	eq(c:Count("REALM_IDENTITY_CHANGED"), 0)
end)

test("realm recovery own scope: observed RP families open only their store and authorize only native self", function()
	for _, row in ipairs({ { 6928, "RP", "RPPvP" }, { 6936, "RPPvP", "RP" } }) do
		local family, other = "Forever" .. row[2], "Forever" .. row[3]
		local pin = "Lida Fenn-CAMWOWUS1Realm10" .. row[2]
		local text = "HT1~17~" .. family .. "~0~^author^Alliance^" .. pin
		local current = { councilTitles = { at = 17, realm = family, depts = {}, blob = text .. "~ab" } }
		local unknown, opposite = { keep = true }, { keep = true }
		local c = Client({ realms = { [family] = current, [other] = opposite, ["?"] = unknown }, blocked = { troll = true } })
		c.ns.Sign = { Verify = function(t, sig) return t == text and sig == "ab" end }
		c.guid = "Player-" .. row[1] .. "-00000001"
		c:Emit("ADDON_LOADED", "Olympus"); c:Emit("PLAYER_LOGIN")
		eq(c.ns.group, family); eq(c.ns.rdb, current); eq(c.ns.realm, "?"); eq(c.ns.me, "Lida Fenn")
		eq(c.ns.OwnForeverFamily(), family); eq(c.ns.RealmScopeReady(), true); eq(c.ns.RealmIdentityReady(), false)
		eq(c.ns.InGroup("CAMWOWUS1Realm8" .. row[2]), true); eq(c.ns.InGroup("CAMWOWUS1Realm8" .. row[3]), false)
		eq(c.ns.IsOwnAuthor(), true); eq(c.ns.IsAuthorName("Lida Fenn"), false)
		eq(c.ns.IsAuthorName(pin), true); eq(c.ns.IsAuthorName("Lida Fenn-CAMWOWUS1Realm10" .. row[3]), false)
		eq(c.ns.db.nativeRealmNames, nil); eq(c.ns.db.blocked.troll, true); eq(c.ns.db.realms["?"], unknown)
		eq(c.ns.db.realms[other], opposite)
		c.faction = "Horde"; eq(c.ns.IsOwnAuthor(), false)
		c.env.UnitFactionGroup = function() return nil end; eq(c.ns.IsOwnAuthor(), false)
		c.env.UnitFactionGroup = function() return "Alliance" end
		c.first = "Another"; eq(c.ns.IsOwnAuthor(), false); c.first = "Lida"
		current.councilTitles.blob = text .. "~ac"; eq(c.ns.IsOwnAuthor(), false)
		current.councilTitles.blob = text .. "~ab"
		c.env.issecretvalue = function(v) return v == c.guid end; eq(c.ns.IsOwnAuthor(), false)
		c.env.issecretvalue = function() return false end
		c.guid = "Player-8999-00000001"; eq(c.ns.IsOwnAuthor(), false)
	end
end)

test("realm recovery own scope: late GUID then agreeing raw evidence rebound once per transition", function()
	local c = Client()
	c.guid = nil
	c:Emit("ADDON_LOADED", "Olympus"); c:Emit("PLAYER_LOGIN")
	local unknown = c.ns.rdb
	c.guid = "Player-6928-00000001"; c:Emit("UNIT_NAME_UPDATE", "player")
	eq(c.ns.group, "ForeverRP"); eq(c.ns.realm, "?"); eq(c:Count("REALM_IDENTITY_CHANGED"), 1)
	local rp = c.ns.rdb
	c:Emit("GUILD_ROSTER_UPDATE"); eq(c:Count("REALM_IDENTITY_CHANGED"), 1)
	c:Chat("Other Player-CAMWOWEU1Realm3RP", "Player-6928-00000002"); eq(c.ns.realm, "?")
	c:Chat("Lida Fenn-CAMWOWEU1Realm3RP", c.guid)
	eq(c.ns.realm, "CAMWOWEU1Realm3RP"); eq(c.ns.rdb, rp); eq(c.ns.RealmIdentityReady(), true)
	eq(c.ns.db.realms["?"], unknown); eq(c:Count("REALM_IDENTITY_CHANGED"), 2)
	c:Emit("PLAYER_LOGIN"); eq(c:Count("LOGIN"), 1); eq(c:Count("INIT"), 1)
end)

test("realm recovery own scope: contradictory native cache or raw realm never selects either RP family", function()
	for _, conflict in ipairs({ "raw", "cached", "disputed", "native-id", "native-lookup" }) do
		local c = Client({ links = { ["?"] = "ForeverRP" } })
		c.guid = "Player-6936-00000001"
		if conflict == "cached" then c.env.OlympusDB.nativeRealmNames = { [6936] = "CAMWOWEU1Realm3RP" }
		elseif conflict == "native-lookup" then
			c.env.OlympusDB.nativeRealmNames = { [6936] = "CAMWOWEU1Realm3RPPvP" }
			c.profileRealm = "CAMWOWEU1Realm3RP"
		elseif conflict == "disputed" then c.env.OlympusDB.nativeRealmNames = { [6936] = false }
		elseif conflict == "native-id" then c.env.GetNativeRealmID = function() return 6928 end
		else c.realm = "CAMWOWEU1Realm3RP" end
		c:Emit("ADDON_LOADED", "Olympus"); c:Emit("PLAYER_LOGIN")
		eq(c.ns.realm, "?", conflict); eq(c.ns.group, "?", conflict); eq(c.ns.IsOwnAuthor(), false)
	end
end)

test("realm recovery own scope: only a qualified own native roster row upgrades a known ruleset", function()
	local c = Client()
	c.guid = "Player-6936-00000001"
	c:Emit("ADDON_LOADED", "Olympus"); c:Emit("PLAYER_LOGIN")
	local raw, name, guid = "CAMWOWEU1Realm3RPPvP", "Lida Fenn", c.guid
	c.env.GetNumGuildMembers = function() return 1 end
	c.env.GetGuildRosterInfo = function() return name, nil,nil,nil,nil,nil,nil,nil,nil,nil,nil,nil,nil,nil,nil,nil, guid end
	c:Emit("GUILD_ROSTER_UPDATE"); eq(c.ns.realm, "?", "own bare roster row")
	name, guid = "Lida Fenn-" .. raw, "Player-6936-00000002"
	c:Emit("GUILD_ROSTER_UPDATE"); eq(c.ns.realm, "?", "another player on the same native server")
	name, guid = "Other Player-" .. raw, c.guid
	c:Emit("GUILD_ROSTER_UPDATE"); eq(c.ns.realm, "?", "inconsistent native character")
	name = "Lida-Fenn-" .. raw
	c.env.issecretvalue = function(v) return v == name end
	c:Emit("GUILD_ROSTER_UPDATE"); eq(c.ns.realm, "?", "secret roster name")
	c.env.issecretvalue = nil
	c:Emit("GUILD_ROSTER_UPDATE"); eq(c.ns.realm, raw); eq(c.ns.db.nativeRealmNames[6936], raw)
	eq(c:Count("REALM_IDENTITY_CHANGED"), 1); eq(c:Count("LOGIN"), 1)
end)

test("realm recovery own scope: Workshop and relay accept only the signed local author or qualified peer rules", function()
	local c = Client()
	c.guid = "Player-6928-00000001"
	c:Emit("ADDON_LOADED", "Olympus"); c:Emit("PLAYER_LOGIN")
	local ns = c.ns
	ns.Comm = { Handle = function() end, RelayPieces = function() end }
	ns.PlayerMenu = { Add = function() end }
	setfenv(assert(loadfile(ROOT .. "Olympus/Workshop.lua")), c.env)("Olympus", ns)
	setfenv(assert(loadfile(ROOT .. "Olympus/Relay.lua")), c.env)("Olympus", ns)
	local pin = "Lida Fenn-CAMWOWEU1Realm3RP"
	local text = "HT1~17~ForeverRP~0~^author^Alliance^" .. pin
	ns.Sign = { Plausible = function(sig) return sig == "ab" end, Verify = function(t, sig) return t == text and sig == "ab" end }
	eq(ns.Workshop.TakeTitles(text:gsub("ForeverRP", "ForeverRPPvP") .. "~ab"), false)
	eq(ns.Workshop.TakeTitles(text .. "~ab"), true)
	eq(ns.Workshop.IsAuthor(), true); eq(ns.Workshop.IsAuthorName(ns.me), false)
	eq(ns.Relay.IsOwnRelay(), true); eq(ns.Relay.IsOwnSignedRelay(), true)
	eq(ns.Relay.IsSignedRelay("Lida Fenn"), false); eq(ns.Relay.IsRelay("Lida Fenn"), false)
	eq(ns.Relay.IsSignedRelay("Lida Fenn-CAMWOWEU1Realm3RPPvP"), false)
	eq(ns.Relay.IsSignedRelay(pin), true)
	eq(ns.IsAuthorName("Lida Fenn-CAMWOWUS1Realm8RP"), false, "foreign-region author homonym")
	eq(ns.Relay.IsSignedRelay("Lida Fenn-CAMWOWUS1Realm8RP"), false)
	eq(ns.Relay.Slash("rules on now 1.6.5"), true)
	local rev = ns.rdb.relayRules.rev
	local incoming = ns.Relay.EncodeRules({ rev = rev + 1, at = c.now, on = true, versions = { "1.6.5" } })
	eq(ns.Relay.HandleRules("WHISPER", "Lida Fenn", incoming), false)
	eq(ns.Relay.HandleRules("WHISPER", "Lida Fenn-CAMWOWEU1Realm3RPPvP", incoming), false)
	eq(ns.rdb.relayRules.rev, rev)
	eq(ns.Relay.HandleRules("WHISPER", pin, incoming), true); eq(ns.rdb.relayRules.rev, rev + 1)
end)

test("realm recovery own scope: verified council, king, treasury and quaestor keep their distinct local roles", function()
	local c = Client()
	c.guid = "Player-6936-00000001"
	c:Emit("ADDON_LOADED", "Olympus"); c:Emit("PLAYER_LOGIN")
	local ns = c.ns
	ns.Comm = { Handle = function() end, RelayPieces = function() end }
	ns.PlayerMenu = { Add = function() end }
	setfenv(assert(loadfile(ROOT .. "Olympus/Workshop.lua")), c.env)("Olympus", ns)
	setfenv(assert(loadfile(ROOT .. "Olympus/Relay.lua")), c.env)("Olympus", ns)
	local realm = "-CAMWOWEU1Realm3RPPvP"
	local text = "HT1~17~ForeverRPPvP~0~^king^Alliance^Crown Fenn" .. realm .. ";^treasurer^Alliance^Ledger Fenn"
		.. realm .. ",Mail Fenn" .. realm .. ";^quaestor^Alliance^Tally Fenn" .. realm
	local hs = "HS1~18~ForeverRPPvP~Rated Fenn"
	ns.Sign = { Plausible = function(sig) return sig == "ab" end,
		Verify = function(bytes, sig) return (bytes == text or bytes == hs) and sig == "ab" end }
	eq(ns.Workshop.TakeTitles(text .. "~ab"), true)
	eq(ns.Workshop.TakeCouncil(hs .. "~ab"), true)
	for _, player in ipairs({ "Crown", "Ledger", "Mail", "Tally", "Rated", "Ordinary" }) do
		c.first = player; ns.me = ns.PlayerName()
		eq(ns.IsOwnAuthor(), false); eq(ns.IsOwnKingCharacter(), player == "Crown")
		eq(ns.IsOwnTreasurerCharacter(), player == "Ledger" or player == "Mail")
		eq(ns.IsOwnTreasurer(ns.KING_GUILD_FOREVER.Alliance), player == "Ledger")
		eq(ns.IsOwnTreasurer("Another Guild"), false)
		eq(ns.IsOwnTreasurerMail(), player == "Mail")
		eq(ns.IsOwnQuaestor(), player == "Tally"); eq(ns.IsOwnHighCouncillor(), false, "a family-only login does not establish the council region")
		local relay = player ~= "Ordinary" and player ~= "Rated"
		eq(ns.Relay.IsOwnRelay(), relay); eq(ns.Relay.IsOwnSignedRelay(), relay)
		eq(ns.IsKingCharacter(ns.me), false); eq(ns.IsHighCouncillor(ns.me), false)
	end
	c.first = "Rated"; ns.me = ns.PlayerName(); ns.rdb.council.blob = hs .. "~ac"
	eq(ns.ScopedCouncilNames(), nil, "a changed signature supplies no discovery list")
	eq(ns.IsOwnHighCouncillor(), false); eq(ns.Relay.IsOwnRelay(), false)
	ns.rdb.council.blob = hs .. "~ab"; c.faction = "Horde"
	eq(ns.IsOwnHighCouncillor(), false)
end)

for _, role in ipairs({
	{ "king", "IsKingCharacter", "IsOwnKingCharacter" },
	{ "treasurer", "IsTreasurerCharacter", "IsOwnTreasurerCharacter" },
	{ "quaestor", "IsQuaestorName", "IsOwnQuaestor" },
	{ "queen", "IsQueenCharacter" },
	{ "speedrunner", "IsSpeedrunnerName" },
}) do
	test("realm recovery own scope: qualified peer " .. role[1] .. " must match the signed region", function()
		local c = Client()
		c.guid = "Player-6936-00000001"
		c:Emit("ADDON_LOADED", "Olympus"); c:Emit("PLAYER_LOGIN")
		local ns, name, raw = c.ns, "Lida Fenn", "CAMWOWEU1Realm3RPPvP"
		ns.Comm = { Handle = function() end }
		ns.PlayerMenu = { Add = function() end }
		setfenv(assert(loadfile(ROOT .. "Olympus/Workshop.lua")), c.env)("Olympus", ns)
		local text = "HT1~17~ForeverRPPvP~0~^" .. role[1] .. "^Alliance^" .. name .. "-" .. raw
		ns.Sign = { Plausible = function(sig) return sig == "ab" end,
			Verify = function(bytes, sig) return bytes == text and sig == "ab" end }
		eq(ns.Workshop.TakeTitles(text .. "~ab"), true)
		local peer = ns[role[2]]
		eq(peer(name .. "-CAMWOWEU2Realm8RPPvP"), true)
		eq(peer(name .. "-CAMWOWUS1Realm3RPPvP"), false, "qualified peer from another region")
		eq(peer(name .. "-CAMWOWEU1Realm3RP"), false)
		eq(peer(name .. "-?"), false); eq(peer(name), false)
		if role[3] then eq(ns[role[3]](), true, "own role from native login") end

		c:Chat(name .. "-" .. raw, c.guid)
		eq(ns.realm, raw)
		eq(peer(name), true, "a known raw realm still qualifies a bare sender")
	end)
end

-- Identity pins live in a family-wide store, including on a different regional client.
local function RegionClient(region)
	local c = Client()
	c.profileRealm = "CAMWOW" .. region .. "1Realm1PvE"
	c:Emit("ADDON_LOADED", "Olympus"); c:Emit("PLAYER_LOGIN")
	local ns = c.ns
	ns.Comm = { Handle = function() end, RelayPieces = function() end }
	ns.PlayerMenu = { Add = function() end }
	setfenv(assert(loadfile(ROOT .. "Olympus/Workshop.lua")), c.env)("Olympus", ns)
	setfenv(assert(loadfile(ROOT .. "Olympus/Relay.lua")), c.env)("Olympus", ns)
	return ns
end

for _, role in ipairs({
	{ "author", "IsAuthorName" }, { "king", "IsKingCharacter" }, { "queen", "IsQueenCharacter" },
	{ "treasurer", "IsTreasurerCharacter" }, { "quaestor", "IsQuaestorName" },
	{ "speedrunner", "IsSpeedrunnerName" },
}) do
	test("regional identity: resolved client checks the signed " .. role[1] .. " home", function()
		for _, region in ipairs({ "US", "EU" }) do
			local ns = RegionClient(region)
			local pin = "Lida Fenn-CAMWOWUS2Realm1PvE"
			local text = "HT1~17~ForeverPvE~0~^" .. role[1] .. "^Alliance^" .. pin
			ns.Sign = { Plausible = function(sig) return sig == "ab" end,
				Verify = function(bytes, sig) return bytes == text and sig == "ab" end }
			eq(ns.Workshop.TakeTitles(text .. "~ab"), true)
			local peer = ns[role[2]]
			eq(peer(pin), true)
			eq(peer("Lida Fenn-CAMWOWUS1Realm5PvE"), true, "linked subrealm")
			eq(peer("Lida Fenn-CAMWOWEU1Realm5PvE"), false, "different region")
			eq(peer("Lida Fenn-CAMWOWUS1Realm5PvP"), false, "different ruleset")
			eq(peer("Lida Fenn-?"), false)
			eq(peer("Lida Fenn"), region == "US", "server-local name")
			eq(ns.GroupOf("CAMWOWEU1Realm5PvE"), ns.GroupOf("CAMWOWUS1Realm5PvE"), "shared census group")
			eq(ns.rdb.councilTitles.blob, text .. "~ab", "original signed record")
		end
	end)
end

test("regional identity: each qualified treasury mail appointment remains usable", function()
	local ns = RegionClient("US")
	local text = "HT1~17~ForeverPvE~0~^treasurer^Alliance^Treasury Lead-CAMWOWUS1Realm5PvE,"
		.. "Mail Clerk-CAMWOWEU1Realm2PvE,Mail Clerk-CAMWOWUS2Realm1PvE"
	ns.Sign = { Plausible = function(sig) return sig == "ab" end,
		Verify = function(bytes, sig) return bytes == text and sig == "ab" end }
	eq(ns.Workshop.TakeTitles(text .. "~ab"), true)
	for _, region in ipairs({ "US", "EU", "AU" }) do
		local peer = "Mail Clerk-CAMWOW" .. region .. "1Realm4PvE"
		eq(ns.IsTreasurerMail(peer), region ~= "AU")
		eq(ns.IsTreasurerCharacter(peer), region ~= "AU")
	end
end)

test("regional identity: launch authors and bootstrap relays have a regional home", function()
	for _, region in ipairs({ "US", "EU" }) do
		local ns = RegionClient(region)
		local relay = ns.Relay
		local name = relay.LAUNCH_AUTHOR.ForeverPvE[1]
		eq(relay.IsLaunchAuthor(name .. "-CAMWOWUS1Realm5PvE"), true)
		eq(relay.IsLaunchAuthor(name .. "-CAMWOWEU1Realm5PvE"), false)
		eq(relay.IsLaunchAuthor(name), region == "US")
		eq(relay.IsRelay(name), region == "US"); eq(relay.IsSignedRelay(name), region == "US")
		local destinations = table.concat(relay.Names(true), ",")
		assert(destinations:find(name, 1, true), "discovery remains available")
	end
end)

test("regional identity: a signed relay needs its native region even without routing metadata", function()
	local ns = RegionClient("AU")
	local text = "HT1~17~ForeverPvE~0~^author^Alliance^West Author-CAMWOWUS1Realm5PvE,Local Author-CAMWOWAU1Realm1PvE"
	ns.Sign = { Plausible = function(sig) return sig == "ab" end,
		Verify = function(bytes, sig) return bytes == text and sig == "ab" end }
	eq(ns.Workshop.TakeTitles(text .. "~ab"), true)
	eq(ns.Relay.IsRelay("West Author"), false); eq(ns.Relay.IsSignedRelay("West Author"), false)
	eq(ns.Relay.IsSignedRelay("Local Author"), true)
	eq(ns.Relay.IsSignedRelay("Local Author-CAMWOWEU1Realm5PvE"), false)
end)

test("regional identity: learned cross-region census members do not expand a local council identity", function()
	local ns = RegionClient("US")
	local text = "HS1~18~ForeverPvE~Rated Fenn"
	ns.Sign = { Plausible = function(sig) return sig == "ab" end,
		Verify = function(bytes, sig) return bytes == text and sig == "ab" end }
	eq(ns.Workshop.TakeCouncil(text .. "~ab"), true)
	ns.db.links = { CAMWOWEU1Realm2PvE = "ForeverPvE" }
	eq(ns.IsHighCouncillor("Rated Fenn-CAMWOWUS2Realm2PvE"), true)
	eq(ns.IsHighCouncillor("Rated Fenn-CAMWOWEU1Realm2PvE"), false)
	eq(ns.rdb.council.blob, text .. "~ab"); eq(ns.db.links.CAMWOWEU1Realm2PvE, "ForeverPvE")
end)

test("legacy council regions: family-only appointments stay with the original US cohort", function()
	for _, region in ipairs({ "US", "EU", "AU" }) do
		local ns = RegionClient(region)
		local text = "HS1~18~ForeverPvE~Rated Fenn"
		ns.Sign = { Plausible = function(sig) return sig == "ab" end,
			Verify = function(bytes, sig) return bytes == text and sig == "ab" end }
		eq(ns.Workshop.TakeCouncil(text .. "~ab"), true)
		eq(ns.IsHighCouncillor("Rated Fenn"), region == "US")
		eq(ns.Relay.IsSignedRelay("Rated Fenn"), region == "US")
		eq(ns.Relay.IsRelay("Rated Fenn"), region == "US")
		eq(ns.rdb.council.blob, text .. "~ab")
	end
end)

test("legacy council regions: a signed concrete EU scope remains effective on its own subrealms", function()
	local ns = RegionClient("EU")
	local text = "HS1~18~CAMWOWEU1Realm1PvE~Rated Fenn"
	ns.Sign = { Plausible = function(sig) return sig == "ab" end,
		Verify = function(bytes, sig) return bytes == text and sig == "ab" end }
	eq(ns.Workshop.TakeCouncil(text .. "~ab"), true)
	eq(ns.IsHighCouncillor("Rated Fenn-CAMWOWEU2Realm3PvE"), true)
	eq(ns.Relay.IsSignedRelay("Rated Fenn"), true)
	eq(ns.IsHighCouncillor("Rated Fenn-CAMWOWUS2Realm3PvE"), false)
end)

test("legacy council regions: a separately qualified relay retains its explicit region", function()
	local ns = RegionClient("EU")
	local text = "HS1~18~ForeverPvE~Rated Fenn-CAMWOWEU1Realm3PvE"
	ns.Sign = { Plausible = function(sig) return sig == "ab" end,
		Verify = function(bytes, sig) return bytes == text and sig == "ab" end }
	eq(ns.Workshop.TakeCouncil(text .. "~ab"), true)
	eq(ns.Relay.IsSignedRelay("Rated Fenn-CAMWOWEU2Realm5PvE"), true)
	eq(ns.Relay.IsSignedRelay("Rated Fenn-CAMWOWUS2Realm5PvE"), false)
end)

test("realm recovery own scope: one rules timer tracks shipped titles and late native scope in TOC order", function()
	for _, late in ipairs({ false, true }) do
		local r = { rev = 2, on = true, at = 1796300000, versions = { "1.6.5" } }
		local c = Client({ realms = { ForeverRP = { relayRules = r } } })
		local ns, tick, asks, copies = c.ns, {}, 0, 0
		if not late then c.guid = "Player-6928-00000001" end
		ns.VERSION, ns.Codec = "1.6.5", host.Codec
		ns.Comm = { Handle = function() end, RelayPieces = function() end, Whisper = function(_, text)
			if text:match("^RU~1~Q~") then asks = asks + 1 elseif text:match("^RU~1~2~") then copies = copies + 1 end
			return true
		end }
		ns.Every = function(_, label, fn) if label == "relay rules" then tick[#tick + 1] = fn end end
		ns.PlayerMenu = { Add = function() end }
		for _, module in ipairs({ "Relay", "Workshop" }) do
			setfenv(assert(loadfile(ROOT .. "Olympus/" .. module .. ".lua")), c.env)("Olympus", ns)
		end
		local text = "HT1~20~ForeverRP~0~^author^Alliance^Lida Fenn-CAMWOWUS1Realm2RP,Other Author-CAMWOWUS1Realm3RP"
		ns.Sign = { Plausible = function(sig) return sig == "ab" end, Verify = function(t, sig) return t == text and sig == "ab" end }
		ns.SHIPPED_LISTS = { { nil, text .. "~ab" } }
		c:Emit("ADDON_LOADED", "Olympus"); c:Emit("PLAYER_LOGIN")
		eq(#tick, 1, "one recurring timer even when Relay's LOGIN happens before signed titles")
		if late then
			eq(asks, 0); eq(copies, 0)
			c.guid = "Player-6928-00000001"; c:Emit("UNIT_NAME_UPDATE", "player")
		end
		eq(asks, 1); eq(copies, 1, "first scoped role immediately sends its held revision")
		c:Emit("PLAYER_LOGIN"); c:Emit("GUILD_ROSTER_UPDATE")
		eq(#tick, 1); eq(asks, 1); eq(copies, 1)
		c.now = c.now + ns.Relay.RULES_EVERY; tick[1]()
		eq(asks, 2); eq(copies, 2)
		c.first, c.second = "Other", "Person"; ns.me = ns.PlayerName()
		c.now = c.now + ns.Relay.RULES_EVERY; tick[1]()
		eq(asks, 2); eq(copies, 2, "no rules privileges after local role is gone")
	end
end)

test("realm recovery own census: native RP publication uses first-hand observations and preserves peer trust", function()
	local rp, pvp = "ForeverRP", "ForeverRPPvP"
	local text = "HT1~17~ForeverRP~0~^author^Alliance^Lida Fenn-CAMWOWUS1Realm10RP"
	local c = Client({ realms = { [rp] = { councilTitles = { at = 17, realm = rp, depts = {}, blob = text .. "~ab" } } } })
	local ns = c.ns
	c.guid = "Player-6928-00000001"
	ns.Sign = { Verify = function(bytes, sig) return bytes == text and sig == "ab" end }
	c:Emit("ADDON_LOADED", "Olympus"); c:Emit("PLAYER_LOGIN")
	ns.Codec, ns.Who = host.Codec, { Listen = function() end }
	local payload, permit
	ns.Comm = { loginAt = c.now - 5, Handle = function() end, SendChunked = function(word, _, _, _, opts)
		payload, permit = word, opts.permit
		return true
	end }
	ns.PlayerMenu = { Add = function() end }
	setfenv(assert(loadfile(ROOT .. "Olympus/Workshop.lua")), c.env)("Olympus", ns)
	c.env.GetServerTime = function() return c.now end
	ns.AccordAccepted = function() return true end
	setfenv(assert(loadfile(ROOT .. "Olympus/Data.lua")), c.env)("Olympus", ns)
	local D = ns.Data
	local mine = { guild = "Olympus Ember", total = 43, online = 7, zones = {} }
	D.SetLocal(mine)
	local foreign = { total = 82, online = 8, t = c.now, fh = true, from = "CAMWOWUS2Realm10RPPvP",
		reporterFull = "Other Reader-CAMWOWUS2Realm10RPPvP" }
	local forwarded = { total = 60, online = 4, t = c.now, from = "CAMWOWUS1Realm10RP" }
	ns.rdb.guilds["Olympus Foreign"], ns.rdb.guilds["Olympus Forwarded"] = foreign, forwarded
	eq(D.CaptureGlobalCensus(), 1, "only the native author's own roster is captured")
	eq(D.CensusTrusted(ns.me), false, "a bare peer cannot borrow local authority")
	eq(D.CensusTrusted("Lida Fenn-CAMWOWUS2Realm10RPPvP"), false)
	local received = ("CX~2~S~%d~ForeverRPPvP~Alliance~Olympus Unproven,82,8,0,%d"):format(c.now, c.now)
	D.ReceiveGroupDetails(ns.me, received)
	D.ReceiveGroupDetails("Lida Fenn-CAMWOWUS2Realm10RPPvP", received)
	eq(#D.GroupGuilds(pvp, "Alliance"), 0, "neither peer can publish a family capsule as this author")
	ns.rdb.censusGlobal.retained = { name = "Olympus Retained", scope = rp, observed = c.now, total = 12, online = 1, avg10 = 20 }
	eq(D.SendGlobalCensus(), true)
	assert(payload:find("~ForeverRP~Alliance~Olympus Ember,43,7,", 1, true), payload)
	for _, name in ipairs({ "Foreign", "Forwarded", "Retained" }) do eq(payload:find(name, 1, true), nil) end
	eq(permit(nil, "census-global", "CHANNEL"), true)
	local rows = { { name = mine.guild, g = mine, counted = true }, { name = "Olympus Foreign", g = foreign, counted = true },
		{ name = "Olympus Forwarded", g = forwarded, counted = true } }
	eq(D.CaptureGroupDetails({ guilds = rows }, c.now), true)
	local capsule = ns.db.groupDetails["Alliance|" .. rp]
	eq(capsule.rows["olympus ember"].total, 43); eq(capsule.rows["olympus foreign"], nil)
	eq(capsule.rows["olympus forwarded"], nil)
	local otherText = "HT1~18~ForeverRPPvP~0~^author^Alliance^Lida Fenn-CAMWOWUS2Realm10RPPvP"
		.. ";^king^Alliance^Crown Fenn-CAMWOWUS2Realm10RPPvP"
	local council = "HS1~18~ForeverRPPvP~Council Fenn"
	ns.db.realms[pvp] = { councilTitles = { at = 18, realm = pvp, depts = {}, blob = otherText .. "~ab" } }
	ns.db.realms[pvp].council = { at = 18, realm = pvp, names = { ["council fenn"] = "Council Fenn" }, blob = council .. "~ab" }
	ns.Sign.Verify = function(bytes, sig) return (bytes == otherText or bytes == council) and sig == "ab" end
	c.guid = "Player-6936-00000001"; c:Emit("UNIT_NAME_UPDATE", "player")
	eq(ns.group, pvp); eq(D.SayGroupDetails(), true)
	assert(payload:find("~ForeverRP~Alliance~Olympus Ember,43,7,", 1, true), payload)
	c.first = "Ordinary"; ns.me = ns.PlayerName()
	eq(permit(nil, "census-group-details", "CHANNEL"), false, "role lost before the capsule leaves")
	eq(D.SayGroupDetails(), false); eq(D.CaptureGlobalCensus(), 0)
	for i, first in ipairs({ "Crown", "Council" }) do
		c.first = first; ns.me = ns.PlayerName()
		if first == "Council" then
			eq(D.CaptureGlobalCensus(), 0, "a legacy councillor needs their own regional identity")
			c:Chat("Council Fenn-CAMWOWUS2Realm10RPPvP", c.guid)
			eq(ns.realm, "CAMWOWUS2Realm10RPPvP")
			setfenv(assert(loadfile(ROOT .. "Olympus/Church.lua")), c.env)("Olympus", ns)
		end
		D.SetLocal({ guild = "Olympus Ember", total = 50 + i, online = 8, zones = {} })
		eq(D.CaptureGlobalCensus(), 1, "signed " .. first .. " can publish the current roster")
		eq(D.SayGroupDetails(), false, "the author's capsule stays private to its publisher")
	end
end)

test("realm recovery PvE native shards: family evidence alone selects the census without inventing a player realm", function()
	for _, id in ipairs({ 6923, 6929 }) do
		local unknown, pve, pvp = {}, {}, {}
		local c = Client({ realms = { ["?"] = unknown, ForeverPvE = pve, ForeverPvP = pvp } })
		c.ns.FOREVER_REALMS_BY_ID[id] = nil -- Exercise the family-only fallback without the exact directory entry.
		c.guid = "Player-" .. id .. "-00000001"
		c:Emit("ADDON_LOADED", "Olympus"); c:Emit("PLAYER_LOGIN")
		eq(c.ns.group, "ForeverPvE"); eq(c.ns.rdb, pve)
		eq(c.ns.realm, "?"); eq(c.ns.me, "Lida Fenn"); eq(c.ns.db.nativeRealmNames, nil)
		eq(c.ns.RealmScopeReady(), true); eq(c.ns.RealmIdentityReady(), false)
		c:Chat("Other Player-CAMWOWUS1Realm3PvE", "Player-" .. id .. "-00000002")
		eq(c.ns.realm, "?"); eq(c.ns.db.nativeRealmNames, nil)
		c:Emit("PLAYER_ENTERING_WORLD"); c:Emit("PLAYER_LOGIN")
		eq(c:Count("INIT"), 1); eq(c:Count("LOGIN"), 1)
		c.env.GetNativeRealmID = function() return 6796 end
		c:Emit("UNIT_NAME_UPDATE", "player")
		eq(c.ns.group, "?"); eq(c.ns.rdb, unknown); eq(c.ns.OwnForeverFamily(), nil)
		eq(c.ns.IsOwnAuthor(), false); eq(c.ns.db.realms.ForeverPvP, pvp)
	end
end)

test("realm recovery PvE chat picker: native family alone selects only PvE across input modes", function()
	local client = assert(loadfile(ROOT .. "tests/gamepad.lua"))("--debug")
	for _, row in ipairs({ { 6923, false }, { 6929, true } }) do
		local c, ns = client.Session(row[2], { surname = "Forrest", realmFrom = function(n)
			n.FOREVER_REALMS_BY_ID[row[1]] = nil -- Keep the raw realm unavailable for this fallback test.
			return ""
		end,
			setup = function(state)
				state.units.player.guid = "Player-" .. row[1] .. "-00000001"
				state.env.GetRealmID = function() return 0 end
				state.env.GetNativeRealmID = function() return 0 end
				state.env.GetPlayerInfoByGUID = function() return nil end
			end })
		eq(ns.OwnForeverFamily(), "ForeverPvE"); eq(ns.realm, "?")
		eq(ns.Channels.MyKind(), "pve")
		eq(ns.Channels.SetGroupView("pve"), true); eq(ns.Channels.SendTo(), "pve")
		eq(ns.Channels.SetGroupView("pvp"), true); eq(ns.Channels.SendTo(), nil)
		c.Switch(not row[2]); c.Advance(1)
		eq(ns.Channels.MyKind(), "pve")
		c.env.GetNativeRealmID = function() return 6796 end
		c.Fire("UNIT_NAME_UPDATE", "player")
		eq(ns.OwnForeverFamily(), nil); eq(ns.Channels.MyKind(), nil, "invalidate the picker with the family")
	end
end)

test("realm recovery native roster can identify an unlisted shard only from this character's exact qualified row", function()
	local c = Client()
	c:Emit("ADDON_LOADED", "Olympus"); c:Emit("PLAYER_LOGIN")
	local rows = {}
	c.env.GetNumGuildMembers = function() return #rows end
	c.env.GetGuildRosterInfo = function(i)
		local row = rows[i]
		return row[1], nil,nil,nil,nil,nil,nil,nil,nil,nil,nil,nil,nil,nil,nil,nil, row[2]
	end
	rows = { { "Lida Fenn-" .. REALM, "Player-8999-00000002" }, { "Lida Fenn", c.guid } }
	c:Emit("GUILD_ROSTER_UPDATE"); eq(c.ns.realm, "?")
	rows[2][1] = "Lida-" .. REALM
	c:Emit("GUILD_ROSTER_UPDATE"); eq(c.ns.realm, "?", "first name alone cannot replace a native surname")
	rows[2][1] = "Lida-Fenn-" .. REALM
	c.env.GetNativeRealmID = function() return 6794 end
	c:Emit("GUILD_ROSTER_UPDATE"); eq(c.ns.realm, "?"); eq(c.ns.db.nativeRealmNames, nil)
	c.env.GetNativeRealmID = function() return 0 end
	c.env.issecretvalue = function(value) return value == rows[2][1] end
	c:Emit("GUILD_ROSTER_UPDATE"); eq(c.ns.realm, "?")
	c.env.issecretvalue = nil
	c:Emit("GUILD_ROSTER_UPDATE"); eq(c.ns.realm, REALM); eq(c.ns.group, "ForeverPvP")
	eq(c.ns.db.nativeRealmNames[8999], REALM); eq(c.ns.RealmIdentityReady(), true)
	eq(c:Count("REALM_IDENTITY_CHANGED"), 1); eq(c:Count("INIT"), 1); eq(c:Count("LOGIN"), 1)
end)

test("realm recovery native roster disputes conflicting qualified observations on an unlisted shard", function()
	for _, conflict in ipairs({ "duplicate", "GUID lookup" }) do
		local c = Client()
		c:Emit("ADDON_LOADED", "Olympus"); c:Emit("PLAYER_LOGIN")
		local other = "CAMWOWEU1Realm8RP"
		c.env.GetNumGuildMembers = function() return conflict == "duplicate" and 2 or 1 end
		c.env.GetGuildRosterInfo = function(i)
			local realm = i == 1 and REALM or other
			return "Lida Fenn-" .. realm, nil,nil,nil,nil,nil,nil,nil,nil,nil,nil,nil,nil,nil,nil,nil, c.guid
		end
		if conflict == "GUID lookup" then c.profileRealm = other end
		c:Emit("GUILD_ROSTER_UPDATE")
		eq(c.ns.group, "?", conflict); eq(c.ns.realm, "?"); eq(c.ns.db.nativeRealmNames[8999], false)
		eq(c:Count("REALM_IDENTITY_CHANGED"), 0)
	end
end)

test("realm recovery exact PvE shards: pending, verified and revoked members retain regional policy in both input styles", function()
	local model = assert(loadfile(ROOT .. "tests/gamepad.lua"))("--debug")
	for _, row in ipairs({ { 6923, "CAMWOWUS1Realm5PvE", false }, { 6929, "CAMWOWUS2Realm3PvE", true } }) do
		local id, realm, pad = unpack(row)
		local c, ns = model.Session(pad, { surname = "Forrest", realmFrom = function() return "" end,
			setup = function(state)
				state.now = 1795000000
				state.units.player.guid = "Player-" .. id .. "-00000001"
				state.units.player.rankIndex = 4
				state.env.GetRealmID = function() return 0 end
				state.env.GetNativeRealmID = function() return 0 end
				state.env.GetPlayerInfoByGUID = function() return nil end
				state.roster = {
					{ "Tester Forrest", "Member", 4, 60, "Warrior", "Elwynn Forest", "", "", true, 0, "WARRIOR" },
					{ "Zeusmaster Moss", "Leader", 0, 60, "Mage", "Stormwind City", "", "", true, 0, "MAGE" },
				}
			end })
		eq(ns.realm, realm); eq(ns.me, "Tester Forrest-" .. realm); eq(ns.group, "ForeverPvE")
		eq(ns.db.nativeRealmNames, nil, "a directory entry never poses as a local observation")
		eq(ns.RealmIdentityReady(), true); eq(ns.FederationProgram.Active(), true)
		eq(ns.UI.ChatAccess(), "pending"); eq(ns.Channels.CanUse("A"), false)
		local guild = c.units.player.guild
		local approval = { k = "A", at = c.now - 5, guild = guild, gm = "Zeusmaster Moss-" .. realm, by = "Council Witness-" .. realm }
		ns.rdb.verify = { list = { [ns.Fold(guild)] = approval } }
		eq(ns.Verify.Status(guild), "verified"); assert(ns.Roster.Fresh())
		eq(ns.FederationProgram.LocalEnrollment(), guild); eq(ns.UI.ChatAccess(), nil)
		eq(ns.Channels.CanUse("A"), true); eq(ns.Channels.CanUse("C"), false); eq(ns.Channels.CanUse("L"), false)
		assert(ns.ChatWindow.Open("A")); c.Switch(not pad); c.Advance(1)
		eq(ns.UI.ChatAccess(), nil)
		ns.Roster.complete = false
		eq(ns.UI.ChatAccess(), "roster"); eq(ns.Channels.CanUse("A"), false)
		ns.Roster.complete = true
		approval.k = "R"
		eq(ns.UI.ChatAccess(), "revoked"); eq(ns.Channels.CanUse("A"), false)
	end
end)

test("realm recovery exact PvE shards: reject contradictory raw names, native IDs, cached realms and protected GUIDs", function()
	for _, conflict in ipairs({ "realm", "lookup", "cache", "id", "protected" }) do
		local c = Client()
		c.guid = "Player-6923-00000001"
		local other = "CAMWOWEU1Realm5PvE"
		if conflict == "realm" then c.realm = other
		elseif conflict == "lookup" then c.profileRealm = other
		elseif conflict == "cache" then c.env.OlympusDB.nativeRealmNames = { [6923] = other }
		elseif conflict == "id" then c.env.GetRealmID = function() return 6929 end
		else c.env.issecretvalue = function(value) return value == c.guid end end
		c:Emit("ADDON_LOADED", "Olympus"); c:Emit("PLAYER_LOGIN")
		eq(c.ns.realm, "?", conflict); eq(c.ns.group, "?", conflict); eq(c.ns.IsOwnAuthor(), false)
	end
end)

test("realm recovery late contradiction: an exact native guild row disputes the active shipped shard", function()
	local c = Client()
	local rowRealm, reads = "CAMWOWUS1Realm5PvE", 0
	c.guid = "Player-6923-00000001"
	c:Emit("ADDON_LOADED", "Olympus"); c:Emit("PLAYER_LOGIN")
	eq(c.ns.realm, rowRealm)
	c.env.GetNumGuildMembers = function() return 40 end
	c.env.GetGuildRosterInfo = function(i)
		reads = reads + 1
		if i == 37 then
			return "Lida Fenn-" .. rowRealm, nil,nil,nil,nil,nil,nil,nil,nil,nil,nil,nil,nil,nil,nil,nil, c.guid
		end
	end
	c:Emit("GUILD_ROSTER_UPDATE")
	eq(c.ns.realm, rowRealm)
	rowRealm, reads = "CAMWOWEU1Realm5PvE", 0
	c:Emit("GUILD_ROSTER_UPDATE")
	eq(c.ns.realm, "?"); eq(c.ns.group, "?"); eq(c.ns.OwnForeverFamily(), nil); eq(c.ns.OnForever(), false)
	eq(c.ns.db.nativeRealmNames[6923], false); eq(c.ns.rdb, c.ns.db.realms["?"])
	eq(c.ns.IsOwnAuthor(), false); eq(c:Count("REALM_IDENTITY_CHANGED"), 1)
	eq(reads, 1, "a stable roster position needs only our own row on subsequent updates")
	eq(c:Count("INIT"), 1); eq(c:Count("LOGIN"), 1)
end)

test("realm recovery late contradiction: a native player lookup invalidates an already learned unlisted shard", function()
	local c = Client()
	c:Emit("ADDON_LOADED", "Olympus"); c:Emit("PLAYER_LOGIN")
	local unknown = c.ns.rdb
	c.env.GetNumGuildMembers = function() return 1 end
	c.env.GetGuildRosterInfo = function()
		return "Lida Fenn-" .. REALM, nil,nil,nil,nil,nil,nil,nil,nil,nil,nil,nil,nil,nil,nil,nil, c.guid
	end
	c:Emit("GUILD_ROSTER_UPDATE")
	eq(c.ns.realm, REALM); eq(c.ns.db.nativeRealmNames[8999], REALM)
	c.profileRealm = "CAMWOWUS1Realm5PvE"
	c:Emit("UNIT_NAME_UPDATE", "target"); eq(c.ns.realm, REALM)
	c:Emit("UNIT_NAME_UPDATE", "player")
	eq(c.ns.realm, "?"); eq(c.ns.group, "?"); eq(c.ns.rdb, unknown); eq(c.ns.OnForever(), false)
	eq(c.ns.OwnForeverFamily(), nil); eq(c.ns.RealmScopeReady(), false); eq(c.ns.IsOwnAuthor(), false)
	eq(c.ns.db.nativeRealmNames[8999], false)
	c:Emit("GUILD_ROSTER_UPDATE"); c:Emit("PLAYER_ENTERING_WORLD")
	eq(c:Count("REALM_IDENTITY_CHANGED"), 2); eq(c:Count("INIT"), 1); eq(c:Count("LOGIN"), 1)
end)

test("realm recovery late contradiction: independent native self identity remains checked after resolving", function()
	for _, source in ipairs({ "own chat", "simultaneous player lookups" }) do
		local c = Client()
		c.profileRealm = REALM
		c:Emit("ADDON_LOADED", "Olympus"); c:Emit("PLAYER_LOGIN")
		eq(c.ns.realm, REALM)
		local other = "CAMWOWUS1Realm5PvE"
		if source == "own chat" then
			c:Chat("Other Player-" .. other, "Player-8999-00000002")
			eq(c.ns.realm, REALM)
			c:Chat("Lida Fenn-" .. other, c.guid)
		else
			c.first, c.second = "Lida Fenn", REALM
			c.profileRealm = other
			c:Emit("UNIT_NAME_UPDATE", "player")
		end
		eq(c.ns.realm, "?", source); eq(c.ns.group, "?", source)
		eq(c.ns.db.nativeRealmNames[8999], false); eq(c.ns.OnForever(), false)
		eq(c:Count("INIT"), 1); eq(c:Count("LOGIN"), 1)
	end
end)

test("realm recovery late contradiction: a Forever guild master does not inherit the beta Crown or King", function()
	local function Master(c)
		c.env.GetGuildInfo = function() return "Olympus", "Guild Master", 0 end
		c:Emit("ADDON_LOADED", "Olympus"); c:Emit("PLAYER_LOGIN")
		c.ns.db.accord = { v = c.ns.ACCORD_VERSION, yes = true }
		c.ns.Comm = { Handle = function() end }
		setfenv(assert(loadfile(ROOT .. "Olympus/King.lua")), c.env)("Olympus", c.ns)
		assert(c.ns.IsMember())
	end
	local c = Client()
	c.guid = "Player-6923-00000001"
	Master(c)
	eq(c.ns.King.IsKing(), false); eq(c.ns.IsCrown(), false)
	c.profileRealm = "CAMWOWEU1Realm5PvE"
	c:Emit("UNIT_NAME_UPDATE", "player")
	eq(c.ns.realm, "?"); eq(c.ns.group, "?")
	eq(c.ns.King.IsKing(), false); eq(c.ns.KingIsMaster(), false); eq(c.ns.KingUnpinned(), false)
	eq(c.ns.IsCrown(), false); eq(c.ns.IsLord(), true, "the guild's real native rank still counts")
	c.guid, c.profileRealm = "Player-6929-00000001", ""
	c:Emit("PLAYER_ENTERING_WORLD")
	eq(c.ns.realm, "CAMWOWUS2Realm3PvE"); eq(c.ns.King.IsKing(), false); eq(c.ns.IsCrown(), false)
	eq(c:Count("INIT"), 1); eq(c:Count("LOGIN"), 1)
	local beta = Client()
	beta.realm, beta.first, beta.second = "ClassicBetaPvP", "Asmongold", "Asmongler"
	Master(beta)
	eq(beta.ns.realm, "ClassicBetaPvP"); eq(beta.ns.KingIsMaster(), true)
	eq(beta.ns.IsCrown(), true); eq(beta.ns.King.IsKing(), true)
end)

test("realm recovery late contradiction: an unresolved Forever shard cannot confer a beta treasury relay seat", function()
	local c = Client()
	c.first, c.second, c.guid = "Pyralis", "Ashandar", "Player-6923-00000001"
	c:Emit("ADDON_LOADED", "Olympus"); c:Emit("PLAYER_LOGIN")
	c.ns.Comm = { Handle = function() end, RelayPieces = function() end }
	setfenv(assert(loadfile(ROOT .. "Olympus/Relay.lua")), c.env)("Olympus", c.ns)
	local relay = c.ns.Relay
	eq(relay.IsOwnRelay(), false); eq(#c.ns.TreasurerPins(), 0)
	c.profileName, c.profileRealm = "Pyralis Ashandar", "CAMWOWEU1Realm5PvE"
	c:Emit("UNIT_NAME_UPDATE", "player"); eq(c.ns.group, "?")
	eq(relay.IsOwnRelay(), false); eq(relay.IsOwnSignedRelay(), false); eq(#c.ns.TreasurerPins(), 0)
	local beta = Client()
	beta.first, beta.second, beta.realm = "Pyralis", "Ashandar", "ClassicBetaPvP"
	beta:Emit("ADDON_LOADED", "Olympus"); beta:Emit("PLAYER_LOGIN")
	eq(beta.ns.TreasurerPins()[1], beta.ns.me)
end)

---------------------------------------------------------------------------
-- An unnamed shard: the family from this guild's native roster, the directory's name where that
-- family agrees with it, and the Chat tab while the program can be resolved (#127, #132, #134, #136:
-- a shard no shipped map named left its players without census and without chat).
---------------------------------------------------------------------------

-- The native guild roster as Core reads it: a name in field 1, a GUID in field 17.
local function Rows(c, list)
	c.env.GetNumGuildMembers = function() return #list end
	c.env.GetGuildRosterInfo = function(i)
		local row = list[i]
		if row then return row[1], nil,nil,nil,nil,nil,nil,nil,nil,nil,nil,nil,nil,nil,nil,nil, row[2] end
	end
end

-- Fails before: an unlisted shard stayed "?" whatever the roster showed.
test("realm recovery roster family: an unlisted shard takes its family from this guild's native roster, keeps it for the next login and invents no realm", function()
	local unknown, pve, pvp = {}, {}, {}
	local c = Client({ realms = { ["?"] = unknown, ForeverPvE = pve, ForeverPvP = pvp } })
	local ns = c.ns
	c:Emit("ADDON_LOADED", "Olympus"); c:Emit("PLAYER_LOGIN")
	eq(ns.realm, "?"); eq(ns.group, "?"); eq(ns.OwnScopeSource(), nil)
	local own = { "Lida Fenn", c.guid }
	-- One guildmate on a listed shard is not enough, nor are any number on shards no list names.
	Rows(c, { own, { "Mate One", "Player-6794-00000002" }, { "Mate Far", "Player-7999-00000003" }, { "Mate Off", "Player-7998-00000004" } })
	c:Emit("GUILD_ROSTER_UPDATE")
	eq(ns.group, "?"); eq(ns.db.rosterFamilies, nil)
	-- Without this character's own row the roster is not known to be this character's guild.
	Rows(c, { { "Mate One", "Player-6794-00000002" }, { "Mate Two", "Player-6929-00000005" } })
	c:Emit("GUILD_ROSTER_UPDATE")
	eq(ns.group, "?"); eq(ns.db.rosterFamilies, nil)
	-- Two guildmates on listed shards of one family (a shipped pair and a directory pair count alike).
	Rows(c, { own, { "Mate One", "Player-6794-00000002" }, { "Mate Two", "Player-6929-00000005" }, { "Mate Far", "Player-7999-00000003" } })
	c:Emit("GUILD_ROSTER_UPDATE")
	eq(ns.group, "ForeverPvE"); eq(ns.realm, "?"); eq(ns.rdb, pve); eq(ns.me, "Lida Fenn")
	eq(ns.OwnForeverFamily(), "ForeverPvE"); eq(ns.OwnScopeSource(), "roster")
	eq(ns.db.rosterFamilies[8999], "ForeverPvE"); eq(ns.db.nativeRealmNames, nil, "a family is no realm name")
	eq(ns.RealmScopeReady(), true); eq(ns.RealmIdentityReady(), false)
	eq(c:Count("INIT"), 1); eq(c:Count("LOGIN"), 1); eq(c:Count("REALM_IDENTITY_CHANGED"), 1)
	-- A roster that shows too little (still loading) leaves the scope where it is.
	Rows(c, { own })
	c:Emit("GUILD_ROSTER_UPDATE")
	Rows(c, {})
	c:Emit("GUILD_ROSTER_UPDATE")
	eq(ns.group, "ForeverPvE"); eq(ns.db.rosterFamilies[8999], "ForeverPvE"); eq(c:Count("REALM_IDENTITY_CHANGED"), 1)
	-- Another player's chat line, whatever its stamp, says nothing of our shard.
	c:Chat("Other Player-CAMWOWUS1Realm6PvP", "Player-8999-00000009")
	eq(ns.group, "ForeverPvE"); eq(ns.realm, "?")
	-- A native realm ID that disagrees with the GUID fails closed, and comes back when it no longer does.
	c.env.GetNativeRealmID = function() return 6796 end
	c:Emit("UNIT_NAME_UPDATE", "player")
	eq(ns.group, "?"); eq(ns.OwnForeverFamily(), nil); eq(ns.rdb, unknown)
	c.env.GetNativeRealmID = function() return 0 end
	c:Emit("UNIT_NAME_UPDATE", "player")
	eq(ns.group, "ForeverPvE"); eq(ns.rdb, pve)
	-- One roster with two families: the observation is dropped, not marked.
	Rows(c, { own, { "Mate One", "Player-6794-00000002" }, { "Mate Two", "Player-6929-00000005" }, { "Mate Odd", "Player-6924-00000006" } })
	c:Emit("GUILD_ROSTER_UPDATE")
	eq(ns.group, "?"); eq(ns.db.rosterFamilies[8999], nil); eq(ns.db.nativeRealmNames, nil)
	Rows(c, { own, { "Mate One", "Player-6794-00000002" }, { "Mate Two", "Player-6929-00000005" } })
	c:Emit("GUILD_ROSTER_UPDATE")
	eq(ns.group, "ForeverPvE")
	-- A raw realm this client observes itself always wins, of whatever family, and marks nothing.
	c.profileRealm = REALM
	c:Emit("UNIT_NAME_UPDATE", "player")
	eq(ns.realm, REALM); eq(ns.group, "ForeverPvP"); eq(ns.db.nativeRealmNames[8999], REALM); eq(ns.OwnScopeSource(), nil)

	-- The next login has its census before any roster arrives.
	local again = Client({ rosterFamilies = { [8999] = "ForeverPvE" }, realms = { ["?"] = {}, ForeverPvE = pve } })
	again:Emit("ADDON_LOADED", "Olympus")
	eq(again.ns.group, "ForeverPvE"); eq(again.ns.realm, "?"); eq(again.ns.rdb, pve)
	again:Emit("PLAYER_LOGIN")
	eq(again:Count("INIT"), 1); eq(again:Count("LOGIN"), 1)
	-- A kept value that is no family is not one.
	for _, bad in ipairs({ "ForeverPvE2", "PvE", 7, true }) do
		local odd = Client({ rosterFamilies = { [8999] = bad } })
		odd:Emit("ADDON_LOADED", "Olympus")
		eq(odd.ns.group, "?")
	end
	-- A secret GUID in a row is no evidence.
	local shy = Client()
	shy:Emit("ADDON_LOADED", "Olympus"); shy:Emit("PLAYER_LOGIN")
	Rows(shy, { { "Lida Fenn", shy.guid }, { "Mate One", "Player-6794-00000002" }, { "Mate Two", "Player-6929-00000005" } })
	shy.env.issecretvalue = function(value) return value == "Player-6929-00000005" end
	shy:Emit("GUILD_ROSTER_UPDATE")
	eq(shy.ns.group, "?"); eq(shy.ns.db.rosterFamilies, nil)
end)

-- Fails before: no directory names; a PvP shard but 6924 was "?" for good.
test("realm recovery directory: a pre-launch directory name is taken only where this guild's native roster shows its family, and never over an observation", function()
	local ns0 = Client().ns
	local D, shipped, families = ns0.FOREVER_DIRECTORY_REALMS_BY_ID, ns0.FOREVER_REALMS_BY_ID, ns0.FOREVER_OWN_FAMILY_BY_ID
	local seen, n = {}, 0
	for id, realm in pairs(shipped) do seen[realm] = id end
	for id, realm in pairs(D) do
		n = n + 1
		eq(shipped[id], nil, id .. ": a shard is in one list")
		assert(realm:match("^CAMWOW%u%u%d+Realm%d+%a+$"), realm)
		eq(seen[realm], nil, realm .. ": one ID for a realm"); seen[realm] = id
		if families[id] then eq(families[id], "Forever" .. realm:match("(%a+)$"), id .. ": the native family agrees with the directory") end
	end
	eq(n, 15, "the US/AU player realms no client reported")
	eq(ns0.ListedRealmOfGUID("Player-6930-0000000A"), "CAMWOWUS2Realm4PvP")
	eq(ns0.ListedRealmOfGUID("Player-6929-0000000A"), "CAMWOWUS2Realm3PvE")
	for _, bad in ipairs({ "Player-7999-0000000A", "Creature-0-6930-0-1-1-0000000001", "Player-0-0000000A", "", 6930 }) do
		eq(ns0.ListedRealmOfGUID(bad), nil)
	end

	local pvp, pve = {}, {}
	local c = Client({ realms = { ForeverPvP = pvp, ForeverPvE = pve } })
	local ns = c.ns
	c.guid = "Player-6930-00000001"
	local own = { "Lida Fenn", c.guid }
	c:Emit("ADDON_LOADED", "Olympus"); c:Emit("PLAYER_LOGIN")
	eq(ns.realm, "?"); eq(ns.group, "?", "the directory alone names nothing")
	Rows(c, { own, { "Mate One", "Player-6924-00000002" }, { "Mate Two", "Player-6798-00000003" } })
	c:Emit("GUILD_ROSTER_UPDATE")
	eq(ns.realm, "CAMWOWUS2Realm4PvP"); eq(ns.group, "ForeverPvP"); eq(ns.rdb, pvp)
	eq(ns.me, "Lida Fenn-CAMWOWUS2Realm4PvP"); eq(ns.RealmIdentityReady(), true)
	eq(ns.db.nativeRealmNames, nil, "a directory entry never poses as a local observation")
	eq(ns.db.rosterFamilies[6930], "ForeverPvP")
	-- An observed raw realm replaces the directory's.
	c.profileRealm = "CAMWOWUS2Realm12PvP"
	c:Emit("UNIT_NAME_UPDATE", "player")
	eq(ns.realm, "CAMWOWUS2Realm12PvP"); eq(ns.db.nativeRealmNames[6930], "CAMWOWUS2Realm12PvP")

	-- A roster of another family than the directory's name: the native family, and no realm.
	local d = Client({ realms = { ForeverPvP = {}, ForeverPvE = pve } })
	d.guid = "Player-6930-00000001"
	d:Emit("ADDON_LOADED", "Olympus"); d:Emit("PLAYER_LOGIN")
	Rows(d, { { "Lida Fenn", d.guid }, { "Mate One", "Player-6794-00000002" }, { "Mate Two", "Player-6929-00000003" } })
	d:Emit("GUILD_ROSTER_UPDATE")
	eq(d.ns.realm, "?"); eq(d.ns.group, "ForeverPvE"); eq(d.ns.rdb, pve)

	-- A shard of the family map keeps the family alone, as before, whatever the directory calls it.
	local rp = Client()
	rp.guid = "Player-6928-00000001"
	rp:Emit("ADDON_LOADED", "Olympus")
	eq(rp.ns.realm, "?"); eq(rp.ns.group, "ForeverRP"); eq(rp.ns.OwnScopeSource(), nil)
end)

-- Fails before: the Chat tab said "Waiting for your realm identity" on every shard without a raw realm.
test("realm recovery unnamed shard chat: the family from the roster and the guild master's listed shard resolve the program, and approval, roster and revocation still decide", function()
	local model = assert(loadfile(ROOT .. "tests/gamepad.lua"))("--debug")
	local MASTER = "Player-6929-00000002"
	for _, pad in ipairs({ false, true }) do
		local function Session(masterGUID)
			return model.Session(pad, { surname = "Forrest", realmFrom = function() return "" end,
				setup = function(state)
					state.now = 1795000000
					state.units.player.guid = "Player-7100-00000001"
					state.units.player.rankIndex = 4
					state.env.GetRealmID = function() return 0 end
					state.env.GetNativeRealmID = function() return 0 end
					state.env.GetPlayerInfoByGUID = function() return nil end
					state.roster = {
						{ "Tester Forrest", "Member", 4, 60, "Warrior", "Elwynn Forest", "", "", true, 0, "WARRIOR", [17] = "Player-7100-00000001" },
						{ "Zeusmaster Moss", "Leader", 0, 60, "Mage", "Stormwind City", "", "", true, 0, "MAGE", [17] = masterGUID },
						{ "Third Member", "Member", 4, 60, "Priest", "Stormwind City", "", "", true, 0, "PRIEST", [17] = "Player-6794-00000003" },
						{ "Fourth Member", "Member", 4, 60, "Rogue", "Stormwind City", "", "", true, 0, "ROGUE", [17] = "Player-6931-00000004" },
					}
					state.env.GetGuildRosterInfo = function(i)
						local m = state.roster[i]
						if m then return unpack(m, 1, 17) end
					end
				end })
		end
		local c, ns = Session(MASTER)
		eq(ns.realm, "?"); eq(ns.group, "ForeverPvE"); eq(ns.OwnForeverFamily(), "ForeverPvE")
		eq(ns.me, "Tester Forrest"); eq(ns.OwnScopeSource(), "roster")
		eq(ns.RealmIdentityReady(), false); assert(ns.Roster.Fresh())
		eq(ns.FederationProgram.Active(), true, "the program is resolved in the guild master's region")
		eq(ns.UI.ChatAccess(), "pending"); eq(ns.Channels.CanUse("A"), false)
		local guild = c.units.player.guild
		local gm = "Zeusmaster Moss-CAMWOWUS2Realm3PvE"
		local approval = { k = "A", at = c.now - 5, guild = guild, gm = gm, by = "Council Witness-CAMWOWUS2Realm3PvE" }
		ns.rdb.verify = { list = { [ns.Fold(guild)] = approval } }
		eq(ns.Verify.Status(guild), "verified")
		eq(ns.FederationProgram.LocalEnrollment(), guild); eq(ns.UI.ChatAccess(), nil)
		eq(ns.Channels.CanUse("A"), true); eq(ns.Channels.CanUse("C"), false); eq(ns.Channels.CanUse("L"), false)
		assert(ns.ChatWindow.Open("A")); c.Switch(not pad); c.Advance(1)
		eq(ns.UI.ChatAccess(), nil)
		-- The same checks as on a named shard.
		ns.Roster.complete = false
		eq(ns.UI.ChatAccess(), "roster", "a roster being read again says so, and opens nothing")
		eq(ns.Channels.CanUse("A"), false); eq(ns.FederationProgram.Active(), true)
		ns.Roster.complete = true
		eq(ns.UI.ChatAccess(), nil); eq(ns.Channels.CanUse("A"), true)
		approval.k = "R"
		eq(ns.UI.ChatAccess(), "revoked"); eq(ns.Channels.CanUse("A"), false)
		approval.k = "A"
		eq(ns.UI.ChatAccess(), nil)
		-- An approval of another region's guild master is not this guild's.
		approval.gm = "Zeusmaster Moss-CAMWOWAU1Realm1PvE"
		eq(ns.FederationProgram.LocalEnrollment(), nil); eq(ns.Channels.CanUse("A"), false)
		assert(ns.UI.ChatAccess() ~= nil)
		approval.gm = gm
		-- Contributions keep waiting for the realm itself.
		local active, grant = ns.FederationProgram.ContributionsPolicy()
		eq(active, false); eq(grant, false)

		-- A guild master on a shard no list names: no region, and the tab waits as before.
		local far, farNs = Session("Player-7101-00000002")
		eq(farNs.realm, "?"); eq(farNs.group, "ForeverPvE")
		eq(farNs.FederationProgram.Resolved(), false)
		eq(farNs.FederationProgram.Active(), true, "a scope from the roster starts strict")
		eq(farNs.UI.ChatAccess(), "identity")
		local _, text = farNs.UI.ChatAccess()
		eq(text, farNs.L.CHAT_ACCESS_IDENTITY)
		farNs.rdb.verify = { list = { [farNs.Fold(far.units.player.guild)] = { k = "A", at = far.now - 5, guild = far.units.player.guild,
			gm = "Zeusmaster Moss-CAMWOWUS2Realm3PvE", by = "Council Witness-CAMWOWUS2Realm3PvE" } } }
		eq(farNs.FederationProgram.LocalEnrollment(), nil); eq(farNs.Channels.CanUse("A"), false)
		local sent, why = farNs.Channels.Send("A", "must remain blocked")
		eq(sent, false); eq(why, "federation")
	end
end)
