-- Automatic census collection must not read an unrelated guild's native roster.
-- Use the actual Roster module, the core's federation/membership rules and the
-- existing native API shapes. The counters are observations at those boundaries.
local ns, test, eq = ...
local ROOT = (arg and arg[0] or ""):match("^(.*)tests[/\\]run%.lua$") or "./"

local function WithRoster(fn)
	local keys = { "db", "rdb", "realm", "group", "faction", "me" }
	local names = { "GetGuildInfo", "IsInGuild", "GetNumGuildMembers", "GetGuildRosterInfo", "C_GuildInfo", "GuildRoster" }
	local saved, globals = {}, {}
	for _, k in ipairs(keys) do saved[k] = ns[k] end
	for _, k in ipairs(names) do globals[k] = _G[k] end
	local ok, err = pcall(function()
		ns.db = { log = {}, accord = { v = ns.ACCORD_VERSION, yes = true } }
		ns.rdb, ns.realm, ns.group, ns.faction, ns.me = {}, "Realm", "Realm", "Alliance", "Tester-Realm"
		local w = { now = 1000, guild = "Other Adventurers", requests = 0, reads = 0, memberCounts = 0,
			stored = {}, broadcasts = {}, timers = {}, tickers = {}, events = {}, internal = {} }
		GetGuildInfo = function() return w.guild, "Member", 3 end
		IsInGuild = function() return w.guild ~= nil end
		GetNumGuildMembers = function() w.memberCounts = w.memberCounts + 1; return 1, 1 end
		GetGuildRosterInfo = function(i)
			w.reads = w.reads + 1
			if i == 1 then return "Tester-Realm", "Member", 3, 40, "Mage", "Elwynn Forest", "", "", true, 0, "MAGE" end
		end
		local native = function() w.requests = w.requests + 1 end
		C_GuildInfo, GuildRoster = { GuildRoster = native }, native
		local cns = setmetatable({ Now = function() return w.now end,
			After = function(delay, _, run) w.timers[#w.timers + 1] = { at = w.now + delay, run = run } end,
			Every = function(_, key, run) w.tickers[key] = run end,
			On = function(event, run) w.internal[event] = run end,
			RegisterEvent = function(event, run) w.events[event] = run end,
			Fire = function() end,
			Data = { SetLocal = function(r) w.stored[#w.stored + 1] = r end },
			Members = { OnScan = function() end },
			Comm = { PeerCount = function() return 0 end, CheckMembership = function() end,
				MaybeBroadcast = function(r) w.broadcasts[#w.broadcasts + 1] = r end },
		}, { __index = ns })
		assert(loadfile(ROOT .. "Olympus/Roster.lua"))("Olympus", cns)
		w.R = cns.Roster
		function w.advance(seconds)
			w.now = w.now + seconds
			local again = true
			while again do
				again = false
				local later = w.timers
				w.timers = {}
				for _, t in ipairs(later) do
					if t.at <= w.now then t.run(); again = true else w.timers[#w.timers + 1] = t end
				end
			end
		end
		function w.login() w.internal.LOGIN(); w.advance(8); w.advance(4) end
		function w.tick() w.advance(60); w.tickers["scan ticker"](); w.advance(4) end
		fn(w)
	end)
	for _, k in ipairs(keys) do ns[k] = saved[k] end
	for _, k in ipairs(names) do _G[k] = globals[k] end
	if not ok then error(err, 0) end
end

test("roster census privacy: login and minute ticker do not request or read an unrelated guild", function()
	WithRoster(function(w)
		w.login(); w.tick(); w.tick()
		eq(w.requests, 0, "no native GuildRoster request for the non-Olympus character")
		eq(w.memberCounts, 0); eq(w.reads, 0, "no roster rows collected")
		eq(#w.stored, 0); eq(#w.broadcasts, 0)
		eq(#ns.db.log, 0, "no census diagnostics containing the unrelated guild")
	end)
end)

test("roster census privacy: a guildless login stays idle and native guild UI calls remain available", function()
	WithRoster(function(w)
		w.guild = nil
		w.login(); w.tick()
		eq(w.requests, 0); eq(w.reads, 0)
		-- The fix gates Olympus's work, not Blizzard's API or the player's guild UI.
		C_GuildInfo.GuildRoster(); GuildRoster()
		eq(w.requests, 2); eq(w.reads, 0)
	end)
end)

test("roster census privacy: accepted Olympus members retain the native census and broadcast", function()
	WithRoster(function(w)
		w.guild = "Olympus II"
		w.login()
		eq(w.requests, 1); eq(w.reads, 1)
		eq(#w.stored, 1); eq(w.stored[1].guild, "Olympus II")
		eq(#w.broadcasts, 1); eq(w.R.Fresh(), w.R)
		w.tick()
		eq(w.requests, 2); eq(w.reads, 2); eq(#w.stored, 2)
	end)
end)

test("roster census privacy: an Olympus roster may load before the Accord without broadcasting", function()
	WithRoster(function(w)
		w.guild, ns.db.accord = "Olympus II", nil
		w.login()
		eq(w.requests, 1); eq(w.reads, 1); eq(#w.stored, 1)
		eq(#w.broadcasts, 0, "the actual membership rule still requires the Accord")
	end)
end)

test("roster census privacy: entering an approved nonmatching guild starts the legitimate census", function()
	WithRoster(function(w)
		w.login()
		eq(w.requests, 0)
		-- The real core's approved list, not the fuzzy Olympus-name rule, admits this guild.
		w.guild = "OLYMPIAN"
		eq(ns.NamedOlympus(w.guild), false); eq(ns.IsApprovedGuild(w.guild), true)
		w.events.PLAYER_GUILD_UPDATE("player"); w.advance(2); w.advance(4)
		eq(w.requests, 1); eq(w.reads, 1)
		eq(#w.stored, 1); eq(w.stored[1].guild, "OLYMPIAN"); eq(#w.broadcasts, 1)
	end)
end)

test("roster census privacy: leaving after a request cancels its delayed roster read", function()
	WithRoster(function(w)
		w.guild = "Olympus II"
		w.R.RequestScan(true)
		eq(w.requests, 1)
		w.guild = "Other Adventurers"
		w.advance(4)
		eq(w.memberCounts, 0); eq(w.reads, 0); eq(#w.stored, 0)
		eq(#ns.db.log, 0, "the stale callback never scans the replacement guild")
		w.R.RequestScan(true); w.advance(4)
		eq(w.requests, 1, "no later unrelated-guild request")
		w.guild = "Olympus II"
		w.R.RequestScan(true); w.advance(4)
		eq(w.requests, 2); eq(w.reads, 1); eq(#w.stored, 1)
	end)
end)

test("roster census privacy: a blocked request cannot revive an older pending scan", function()
	WithRoster(function(w)
		w.guild = "Olympus II"
		w.R.RequestScan(true)
		w.guild = "Other Adventurers"
		w.R.RequestScan(true)
		w.guild = "Olympus II"
		w.advance(4)
		eq(w.requests, 1); eq(w.reads, 0, "retired work stays cancelled even after returning")
		w.R.RequestScan(true); w.advance(4)
		eq(w.requests, 2); eq(w.reads, 1, "a new deliberate request can proceed")
	end)
end)
