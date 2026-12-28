local ns, test, eq, h = ...

-- A fresh real Comm/Relay/Treasury client; only the bank audience and transport are fixtures.
-- The ranking still traverses actual Bank.Index, and both queue admission and dispatch use
-- Treasury's actual private-kind rules. Captured transport guards model the delayed send.
local function RegistrySnapshot(register)
	local tables = {}
	for i = 1, 20 do
		local name, value = debug.getupvalue(register, i)
		if not name then break end
		if type(value) == "table" then
			local copy = {}
			for k, v in pairs(value) do copy[k] = v end
			tables[#tables + 1] = { original = value, copy = copy }
		end
	end
	return tables
end
local function WithRankWork(n, fn)
	local names = { "C_ChatInfo", "GetGuildInfo", "IsInGuild", "GetChannelName", "StaticPopupDialogs" }
	local saved = {}
	for _, name in ipairs(names) do saved[name] = rawget(_G, name) end
	local main = { treasury = ns.Treasury, role = ns.Treasury.Role, ranking = ns.Treasury.Ranking,
		king = ns.King.Register, consent = ns.Consent.Register, hooks = ns.Gate.Hooks, index = ns.Bank.indexBuilds }
	local registrations = { RegistrySnapshot(main.king), RegistrySnapshot(main.consent), RegistrySnapshot(main.hooks) }
	local ok, err = pcall(function()
		GetGuildInfo = function() return "OLYMPUS PRIME", "High Council", 1 end
		IsInGuild = function() return true end
		GetChannelName = function() return 0 end
		local c = h.RelayWorld("Max Ran-Realm", "OLYMPUS PRIME")
		local w = { banks = {}, timers = {}, transfers = {}, sent = {}, index = 0, ranking = 0,
			allowed = true, audience = true, prices = {}, levels = {} }
		-- Module-load registrations belong to this client, never the main harness client.
		-- Keep the real gamepad gate: this module installs no hooks and must not replace it.
		c.King = setmetatable({ Register = function(kind, handler) w.kingKinds = w.kingKinds or {}; w.kingKinds[kind] = handler end }, { __index = ns.King })
		c.Consent = setmetatable({ Register = function() return true end }, { __index = ns.Consent })
		c.RankingRules = { Register = function() end }
		c.After = function(_, _, callback) w.timers[#w.timers + 1] = callback end
		c.Every, c.Fire, c.Log = function() end, function() end, function() end
		c.IsMember = function() return true end
		for i = 1, n do
			local guild = "Olympus Load " .. string.char(65 + math.floor((i - 1) / 26)) .. string.char(65 + (i - 1) % 26)
			w.banks[i] = { guild = guild, by = "Keeper" .. i .. "-Realm", t = c.Now(), money = 100 + i, tabs = {} }
		end
		c.Data = setmetatable({ Guild = function(guild) return { avgLevel = w.levels[guild] or 0 } end }, { __index = ns.Data })
		c.Bank = setmetatable({
			SeesSisters = function() return w.allowed end,
			DirectoryViewer = function(name) return w.audience and name == "Hildryn Payne-Realm" end,
			Sisters = function() return w.banks end,
			Current = function() end, Own = function() end, Correspondent = function() end,
			Index = function(snap) w.index = w.index + 1; return ns.Bank.Index(snap) end,
			Value = function(snap) return { value = w.prices[snap.guild] or 0, pending = 0, unpriced = 0 } end,
			HeardAsk = function() end,
		}, { __index = ns.Bank })
		StaticPopupDialogs = {}
		assert(loadfile(h.ADDON_DIR .. "Treasury.lua"))("Olympus", c)
		local T = c.Treasury
		T.Role = function() return "councillor" end
		local ranking = T.Ranking
		T.Ranking = function(...) w.ranking = w.ranking + 1; return ranking(...) end
		c.Comm.QueueSize = function() return 0 end
		c.Comm.SendBatch = function(_, pieces, _, target, _, done, options)
			w.transfers[#w.transfers + 1] = { pieces = pieces, target = target, done = done, guard = options.guard, owner = options.owner }
			return true
		end
		function w:Queue() return T.SendRankRelays("Hildryn Payne-Realm") end
		function w:Drain()
			local count = 0
			while #self.transfers > 0 or #self.timers > 0 do
				count = count + 1
				assert(count <= 1000, "bounded private dispatch")
				if #self.transfers > 0 then
					local x = table.remove(self.transfers, 1)
					local valid = x.guard()
					if valid then self.sent[#self.sent + 1] = x.owner.msg end
					x.done(valid)
				else table.remove(self.timers, 1)() end
			end
		end
		fn(w, T, c)
	end)
	for _, name in ipairs(names) do _G[name] = saved[name] end
	ns.Bank.indexBuilds = main.index
	if not ok then error(err, 0) end
	eq(ns.Treasury, main.treasury, "fresh client does not replace the main Treasury")
	eq(ns.Treasury.Role, main.role); eq(ns.Treasury.Ranking, main.ranking)
	eq(ns.King.Register, main.king); eq(ns.Consent.Register, main.consent); eq(ns.Gate.Hooks, main.hooks)
	for _, group in ipairs(registrations) do
		for _, snapshot in ipairs(group) do
			for key, value in pairs(snapshot.original) do eq(value, snapshot.copy[key], "main module registration unchanged: " .. tostring(key)) end
			for key, value in pairs(snapshot.copy) do eq(snapshot.original[key], value, "main module registration retained: " .. tostring(key)) end
		end
	end
	eq(StaticPopupDialogs, saved.StaticPopupDialogs, "main native dialog registry restored")
end

for _, n in ipairs({ 1, 16, 64, 128 }) do
	test("treasury rank work: one catch-up prepares its ranking once for " .. n .. " guilds", function()
		WithRankWork(n, function(w, T)
			local expected = {}
			for _, row in ipairs(T.Ranking(nil, true).rows) do expected[assert(T.RankRelayWire(row))] = true end
			w.ranking, w.index = 0, 0
			local queued = w:Queue()
			eq(queued, math.min(n, T.PRIVATE_QUEUE - T.PRIVATE_RANK_ROOM + 1), "same queue capacity including the in-flight row")
			eq(w.ranking, 2, "one prepared ranking and one live first-dispatch check, not one complete ranking per row")
			eq(w.index, 2 * n, "actual Bank.Index work in this callback grows linearly")
			local state = T.PrivateState()
			eq(#state.outbox, queued - 1); assert(state.sending, "one in-flight row")
			for _, o in ipairs(state.outbox) do eq(o.prepared, nil, "no admission cache retained by a delayed transfer") end
			w:Drain()
			eq(#w.sent, queued, "every admitted numeric row still dispatches")
			for _, wire in ipairs(w.sent) do
				assert(expected[wire], "exact canonical numeric wire, once per guild")
				expected[wire] = nil
			end
		end)
	end)
end

test("treasury rank work: signed-relay TA reaches the real injection handler with bounded ranking work", function()
	WithRankWork(64, function(w, T, c)
		eq(c.Relay.HandleVerify("WHISPER", "Hildryn Payne-Realm", "RW~P~Hildryn Payne-Realm~TA~OLYMPUS PRIME~1"), true)
		eq(#T.PrivateState().outbox, 63, "the actual relayed request reached Treasury")
		eq(w.ranking, 2); eq(w.index, 128)
	end)
end)

for _, kind in ipairs({ "audience", "viewer", "source withdrawal", "newer same-value snapshot", "changed money", "changed source", "changed price", "changed census annotation", "changed sender", "changed guild" }) do
	test("treasury rank work: dispatch rejects " .. kind .. " after admission", function()
		WithRankWork(1, function(w, _, c)
			eq(w:Queue(), 1)
			if kind == "audience" then w.audience = false
			elseif kind == "viewer" then w.allowed = false
			elseif kind == "source withdrawal" then w.banks = {}
			elseif kind == "newer same-value snapshot" then w.banks[1].t = w.banks[1].t + 1
			elseif kind == "changed money" then w.banks[1].money = w.banks[1].money + 1
			elseif kind == "changed source" then w.banks[1].by = "Other Keeper-Realm"
			elseif kind == "changed price" then w.prices[w.banks[1].guild] = 50
			elseif kind == "changed census annotation" then w.levels[w.banks[1].guild] = 60
			elseif kind == "changed sender" then c.me = "Other Character-Realm"
			elseif kind == "changed guild" then GetGuildInfo = function() return "Olympus Other" end end
			w:Drain()
			eq(#w.sent, 0, "the prepared admission never authorizes stale or private data at send time")
		end)
	end)
end

test("treasury rank work: privacy denial queues nothing and a later call builds fresh numeric rows", function()
	WithRankWork(1, function(w, T, c)
		w.audience = false; eq(w:Queue(), 0); eq(w.ranking, 0)
		w.audience, w.allowed = true, false; eq(w:Queue(), 0); eq(w.ranking, 0)
		w.allowed = true; eq(w:Queue(), 1)
		local old = T.PrivateState().sending.msg
		w:Drain(); eq(w.sent[1], old)
		-- A newer observation with the same numeric score is still a different exact wire.
		c.clock = c.clock + T.PRIVATE_GAP + 1
		w.banks[1].t = c.clock
		local before = w.ranking
		eq(w:Queue(), 1)
		eq(w.ranking - before, 2, "a new call prepares fresh data")
		local fresh = T.PrivateState().sending.msg
		assert(fresh ~= old, "the new snapshot is not hidden by a previous admission map")
		w:Drain(); eq(#w.sent, 2); eq(w.sent[2], fresh)
	end)
end)


test("treasury rank work: a full catch-up keeps reserved capacity and the next ask delivers the remainder", function()
	WithRankWork(128, function(w, T)
		eq(w:Queue(), 81)
		eq(#T.PrivateState().outbox, T.PRIVATE_QUEUE - T.PRIVATE_RANK_ROOM)
		w:Drain(); eq(#w.sent, 81)
		eq(w:Queue(), 47, "already sent rows keep their repeat limit; previously refused rows still fit")
		w:Drain(); eq(#w.sent, 128)
		local seen = {}
		for _, wire in ipairs(w.sent) do assert(not seen[wire], "no duplicate numeric report"); seen[wire] = true end
	end)
end)

test("treasury rank work: an ordinary private call cannot reuse a previous catch-up admission", function()
	WithRankWork(1, function(w, T)
		eq(w:Queue(), 1)
		local o = T.PrivateState().sending
		local wire, key = o.msg, o.key
		T.CancelPrivate()
		w.banks = {}
		eq(T.Private("Hildryn Payne-Realm", "TY", wire, key), false, "current source is required again")
	end)
end)


test("treasury rank work: a fresh client preserves the main command handlers, dialogs and module functions", function()
	local dialogs = {}
	for key, value in pairs(StaticPopupDialogs) do dialogs[key] = value end
	local builds = ns.Bank.indexBuilds
	WithRankWork(1, function(w) eq(w:Queue(), 1); w:Drain() end)
	eq(ns.Bank.indexBuilds, builds, "synthetic bank-index counters do not enter later tests")
	for key, value in pairs(StaticPopupDialogs) do eq(value, dialogs[key], "existing popup unchanged: " .. tostring(key)) end
	for key, value in pairs(dialogs) do eq(StaticPopupDialogs[key], value, "existing popup retained: " .. tostring(key)) end
end)
