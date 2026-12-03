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
	env.SlashCmdList = {}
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
	ns.FOREVER_REALMS_BY_ID = {}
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
	c.profileRealm = REALM
	assert(c:Retry())
	eq(c.ns.realm, REALM); eq(c.ns.group, "ForeverPvP")
	eq(c.ns.me, "Lida Fenn-" .. REALM)
	eq(c.ns.rdb, pvp); eq(c.ns.rdb.council, council)
	eq(c.ns.IsHighCouncillor(c.ns.me), true, "the retained appointment is usable in the recovered family")
	eq(c.ns.rdb.inspect, inspect)
	eq(c.ns.db.blocked["troll-" .. REALM:lower()], true)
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
