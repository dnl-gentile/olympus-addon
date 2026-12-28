-- 1.5.5, the provisional relays (RelayFallback.lua) and Forever's no-channel rule (Relay.Out, Comm.lua).
-- With every relay of the signed list left out, a guild's registrant elects provisional relays among
-- the candidates a signed relay published (RE~1~L); census reports go to two of them; they carry
-- member-weight numbers to their registrants (RO) and stand down for any signed relay; and nothing
-- goes on Forever's channel, which delivers nothing there. Real Comm + Relay + RelayFallback (+ Data
-- where the census is asked); only Blizzard's wire and timers are simulated, as tests/verify-mesh.lua
-- does. Every name here is made up.
local ns, test, eq, extra = ...
local RelayWorld, ADDON = extra.RelayWorld, extra.addon
local T0 = 1800000000
local SIG1, SIG2 = "Sig Alpha", "Sig Beta" -- the signed list's relays here (the council's names)
local HOLD = 600 -- Relay.HOLD_FOR

local function World(fn)
	local saved = { channel = GetChannelName, join = JoinChannelByName, member = ns.IsMember, guild = GetGuildInfo,
		inGuild = IsInGuild, chat = C_ChatInfo, time = GetTime, server = GetServerTime,
		groupCount = GetNumGroupMembers, raid = IsInRaid, unitFaction = UnitFactionGroup }
	local dialogs = {}; for k, v in pairs(StaticPopupDialogs) do dialogs[k] = v end
	local W = { nodes = {}, timers = {}, now = T0, channel = {} }
	function W.CheckSignatures()
		local Ed, frames = ns.Ed25519, {}
		W.edAfter = Ed.after
		Ed.Reset()
		Ed.after = function(fn) frames[#frames + 1] = fn end
		return function(n)
			while #frames > 0 do W.As(n, table.remove(frames, 1)) end
		end
	end
	GetChannelName = function() return 5 end -- (joined: Forever's channel takes our words and delivers none)
	JoinChannelByName = function() end
	ns.IsMember = function() return true end
	IsInGuild = function() return true end
	GetTime = function() return W.now end
	GetServerTime = function() return math.floor(W.now) end
	function W.As(n, f, ...)
		C_ChatInfo = n.chat
		GetGuildInfo = function(unit)
			if unit == "player" then return n.guild, "Member", 3 end
			local entry = n.units and n.units[unit]
			return entry and entry.guild
		end
		GetNumGroupMembers = function() return n.groupCount or 0 end
		IsInRaid = function() return n.raid == true end
		UnitFactionGroup = function(unit)
			local entry = n.units and n.units[unit]
			return unit == "player" and n.c.faction or entry and entry.faction
		end
		return f(...)
	end
	-- A node's census (Data.lua), as tests/census-relay.lua loads it.
	local function Census(n)
		local N = n.c
		N.group, N.faction, N.db = "Realm", "Alliance", { blocked = {} }
		N.rdb.guilds, N.rdb.seen = {}, {}
		N.Church = { IsLedgerRelay = function(name) return N.Relay.IsRelay(name) end }
		N.QuietPresence = function() return false end
		W.As(n, function() assert(loadfile(ADDON .. "Data.lua"))("Olympus", N) end)
		N.Comm.Handle("CG", N.Data.ReceiveGlobalCensus)
	end
	-- opts.registrant: its guild's registrant (an elector); opts.census: Data.lua loaded.
	function W.Node(name, guild, opts)
		opts = opts or {}
		-- (1.5.9's review) Its Comm loaded in its own guild: Comm keeps the guild it was loaded in, and the
		-- first call under this node's guild was a guild change, which now clears isRegistrant (set below).
		GetGuildInfo = function() return guild, "Member", 3 end
		local c, deliver, sent, heard, pump = RelayWorld(name .. "-Realm", guild)
		local n = { c = c, name = name, deliver = deliver, sent = sent, heard = heard, pump = pump, guild = guild,
			chat = C_ChatInfo, cursor = 0, logs = {} }
		c.rdb.council = { names = { [SIG1:lower()] = SIG1, [SIG2:lower()] = SIG2 }, realm = "Realm" }
		c.clock, c.realm = W.now, "Realm"
		-- (T0 is past the presentation deadline; the presentation has its own suite, tests/relay-admit.lua.)
		c.Relay.PRESENT_REQUIRED_AT = T0 + 30 * 86400
		c.Log = function(fmt, ...) local ok, msg = pcall(string.format, fmt, ...) n.logs[#n.logs + 1] = ok and msg or tostring(fmt) end
		c.After = function(delay, _, f) W.timers[#W.timers + 1] = { at = W.now + delay, n = n, f = f } end
		c.Every = function() end
		if opts.census then Census(n) end
		c.Who = { OnSaw = function(fn) n.saw = fn end }
		if opts.realm then
			c.realm, c.group, c.faction = opts.realm, c.ForeverFamily(opts.realm), "Alliance"
			c.me = name .. "-" .. c.realm
			c.UnitFullName = function(unit) local entry = n.units and n.units[unit]; return entry and entry.name end
			c.FullName = function(who, realm) return ns.FullName(who, realm or c.realm) end
			c.rdb.council = { names = {}, realm = c.group }
			c.AuthorCharactersOf, c.QuaestorPins = function() return {} end, function() return {} end
			c.Relay.LAUNCH_PINS = {}
		end
		W.As(n, function()
			-- (A base without RelayFallback.lua fails here.)
			local path = opts.oldFallback and (ADDON .. "../tests/fixtures/relay-fallback-1.6.5.lua") or (ADDON .. "RelayFallback.lua")
			assert(loadfile(path))("Olympus", c)
			c.Relay.Reset()
			c.Comm.JoinChannel()
		end)
		c.Comm.isRegistrant = opts.registrant or nil
		W.nodes[#W.nodes + 1] = n
		return n
	end
	-- Every node's queue pumped and its whispers and guild words delivered, until nothing moves. A
	-- channel word is noted (W.channel) and reaches nobody, as on Forever.
	function W.Flush()
		for _ = 1, 200 do
			local moved = false
			for _, n in ipairs(W.nodes) do
				W.As(n, n.pump, 40)
				while n.cursor < #n.sent do
					n.cursor = n.cursor + 1
					local p = n.sent[n.cursor]
					if p.dist == "CHANNEL" then W.channel[#W.channel + 1] = p end
					for _, to in ipairs(W.nodes) do
						if to ~= n and (not W.connected or W.connected(n, to)) and ((p.dist == "WHISPER" and ns.ShortName(to.c.me) == ns.ShortName(p.target or ""))
							or (p.dist == "GUILD" and to.guild == n.guild)) then
							W.As(to, to.deliver, p.dist, n.c.me, p.msg); moved = true
						end
					end
				end
			end
			if not moved then return end
		end
		error("the wire did not settle")
	end
	-- Time passes in steps: due timers, each node's RelayFallback.Tick (its ticker in game), the wire.
	function W.Advance(seconds, step)
		local target = W.now + seconds
		step = step or seconds
		repeat
			W.now = math.min(target, W.now + step)
			for _, n in ipairs(W.nodes) do n.c.clock = W.now end
			local due = W.timers
			W.timers = {}
			for _, t in ipairs(due) do
				if t.at <= W.now then W.As(t.n, t.f) else W.timers[#W.timers + 1] = t end
			end
			for _, n in ipairs(W.nodes) do
				local F = rawget(n.c, "RelayFallback")
				if type(F) == "table" and type(F.Tick) == "function" then W.As(n, F.Tick) end
			end
			W.Flush()
		until W.now >= target
	end
	-- Every signed relay left out on a node (no answer to its ping, or offline).
	function W.LeaveOut(n)
		W.As(n, function() n.c.Relay.LeaveOut(SIG1, "test"); n.c.Relay.LeaveOut(SIG2, "test") end)
	end
	-- A signed relay's candidates list, as a guildmate hands it on (RG): what a registrant holds.
	function W.GiveList(n, names, made)
		local word = "RE~1~L~" .. ns.Codec.Base36(math.floor(made or W.now)) .. "~" .. table.concat(names, ",")
		W.As(n, n.deliver, "GUILD", "Guild Mate-Realm", "RG~P~" .. SIG1 .. "-Realm~" .. word)
	end
	function W.Sent(n, prefix, target)
		local out = {}
		for _, p in ipairs(n.sent) do
			if p.msg:sub(1, #prefix) == prefix and (target == nil or ns.ShortName(p.target or "") == target) then out[#out + 1] = p end
		end
		return out
	end
	function W.Elected(n) return table.concat(W.As(n, n.c.RelayFallback.Elected) or {}, ",") end
	local ok, err = pcall(fn, W)
	if W.edAfter then ns.Ed25519.Reset(); ns.Ed25519.after = W.edAfter end
	GetChannelName, JoinChannelByName, ns.IsMember, GetGuildInfo, IsInGuild, C_ChatInfo, GetTime, GetServerTime =
		saved.channel, saved.join, saved.member, saved.guild, saved.inGuild, saved.chat, saved.time, saved.server
	for k in pairs(StaticPopupDialogs) do StaticPopupDialogs[k] = dialogs[k] end
	if not ok then error(err, 0) end
end

-- Handlers that note what a node took and how it came (Relay.ViaProvisional while it is handled).
local function Watch(n, kinds, take)
	local got = {}
	for _, kind in ipairs(kinds) do
		n.c.Comm.Handle(kind, function(dist, sender, text)
			got[#got + 1] = { kind = kind, dist = dist, sender = sender, text = text, via = n.c.Relay.ViaProvisional() }
			if take then return take(dist, sender, text) end
		end)
	end
	return function(kind, text)
		local k = 0
		for _, g in ipairs(got) do
			if g.kind == kind and (text == nil or g.text == text) then k = k + 1 end
		end
		return k, got
	end
end

test("1.5.5 fallback: with every relay left out and no provisional one, a channel word never goes on the channel: our guild has a single word at once (RG), it waits for a relay and its done hears 'norelay' once after HOLD_FOR; a chat line the same", function()
	World(function(W)
		local m = W.Node("Lone Member", "Olympus Lonely")
		local mate = W.Node("Lone Mate", "Olympus Lonely")
		local heard = Watch(mate, { "X1", "M1" })
		W.LeaveOut(m)
		local calls = {}
		W.As(m, m.c.Comm.Send, "CHANNEL", "X1~nobody to carry it", nil, false, false, function(sent, why) calls[#calls + 1] = { sent, why } end)
		local lines = {}
		W.As(m, m.c.Comm.SendChat, "M1~a line typed", function(sent, why) lines[#lines + 1] = { sent, why } end)
		W.Flush()
		eq(#W.channel, 0, "nothing on Forever's channel")
		eq((heard("X1", "X1~nobody to carry it")), 1, "the single word reached our guild at once")
		eq((heard("M1", "M1~a line typed")), 1, "the chat line reached our guild at once")
		eq(#calls, 0, "held: its done waits"); eq(#lines, 0)
		W.Advance(HOLD - 40, 10)
		eq(#calls, 0, "still held before HOLD_FOR"); eq(#lines, 0)
		W.Advance(80, 10)
		eq(m.c.Relay.HOLD_FOR, HOLD)
		eq(#calls, 1, "told once"); eq(calls[1][1], false); eq(calls[1][2], "norelay")
		eq(#lines, 1, "the line's done told once"); eq(lines[1][1], false); eq(lines[1][2], "norelay")
		W.Advance(120, 10)
		eq(#calls, 1, "never twice"); eq(#lines, 1)
		eq(#W.channel, 0, "and nothing on the channel since")
		eq(m.c.RelayFallback.Stats().norelay, 2, "both counted")
		eq((heard("X1")), 1, "the guild's copy went once")
	end)
end)

test("1.5.5 fallback: three registrants holding one candidates list elect the same three in its order; one that never answers is skipped after PING_WAIT; a full one answers N and the next is used", function()
	World(function(W)
		local c1 = W.Node("Cand One", "Olympus Uno")
		local c3 = W.Node("Cand Three", "Olympus Tres")
		local c4 = W.Node("Cand Four", "Olympus Quatro")
		local c5 = W.Node("Cand Five", "Olympus Cinco")
		local electors = {}
		for i, g in ipairs({ "Olympus Ashes", "Olympus Birch", "Olympus Cedar" }) do
			electors[i] = W.Node("Elector " .. ({ "Ann", "Bob", "Cid" })[i], g, { registrant = true })
		end
		-- Cand Three serves 40 guilds already (someone elected it before): full.
		W.As(c3, c3.deliver, "WHISPER", "Early Elector-Realm", "RE~1~P")
		for i = 1, 40 do W.As(c3, c3.deliver, "WHISPER", ("Rep%02d Far-Realm"):format(i), "RL~P~RR~Olympus Far " .. i) end
		eq(c3.c.RelayFallback.Stats().registrants, 40)
		local list = { "Cand One", "Cand Two", "Cand Three", "Cand Four", "Cand Five" } -- Cand Two is offline
		for _, e in ipairs(electors) do W.GiveList(e, list); W.LeaveOut(e) end
		W.Advance(1)
		for _, e in ipairs(electors) do
			eq(#W.Sent(e, "RE~1~P", "Cand Two"), 1, "the silent one asked once")
			eq(W.Elected(e), "Cand One,Cand Four", "the full one passed over, the next asked")
		end
		eq(#W.Sent(c3, "RE~1~N"), 3, "the full one answered N to each")
		W.Advance(c1.c.Relay.PING_WAIT + 1)
		for _, e in ipairs(electors) do
			eq(W.Elected(e), "Cand One,Cand Four,Cand Five", "the same three, in the list's order")
			eq(#W.Sent(e, "RE~1~P", "Cand Five"), 1)
			eq(e.c.RelayFallback.Stats().none, 1, "one no-answer")
		end
		eq(c1.c.RelayFallback.Serving(), true); eq(c4.c.RelayFallback.Serving(), true); eq(c5.c.RelayFallback.Serving(), true)
	end)
end)

test("fallback: an unreachable saved candidate list gives way to fresh census reporters without losing its reachable first choice", function()
	World(function(W)
		local first = W.Node("First Choice", "Olympus First")
		local a = W.Node("Recent Reporter", "Olympus Recent")
		local b = W.Node("Other Reporter", "Olympus Other")
		local e = W.Node("Elector Reach", "Olympus Reach", { registrant = true })
		e.c.rdb.guilds = {
			[first.guild] = { reporterFull = first.c.me, t = W.now },
			[a.guild] = { reporterFull = a.c.me, t = W.now },
			[b.guild] = { reporterFull = b.c.me, t = W.now },
			["Olympus Stale"] = { reporterFull = "Stale Reporter-Realm", t = W.now - 86401 },
		}
		W.GiveList(e, { first.name, "Offline One", "Offline Two" })
		W.LeaveOut(e)
		W.Advance(1)
		eq(W.Elected(e), first.name, "the saved candidates get the first try")
		eq(#W.Sent(e, "RE~1~P", a.name) + #W.Sent(e, "RE~1~P", b.name), 0, "wait for the first candidates to answer")
		W.Advance(e.c.Relay.PING_WAIT + 2)
		local elected = W.As(e, e.c.RelayFallback.Elected)
		eq(#elected, 3, "the two fresh reporters fill the seats the offline names could not")
		eq(elected[1], first.name, "the reachable signed-list candidate keeps its seat")
		eq(#W.Sent(e, "RE~1~P", first.name), 1, "the name in both sources is asked only once")
		eq(#W.Sent(e, "RE~1~P", "Offline One") + #W.Sent(e, "RE~1~P", "Offline Two"), 2, "simultaneously due timeouts close both asks before either can be retried")
		eq(#W.Sent(e, "RE~1~P", "Stale Reporter"), 0, "an old report cannot supply a candidate")
		eq(#W.channel, 0, "the election does not use Forever's channel")
	end)
end)

-- The world of the next tests: three provisional relays every registrant elects, all serving.
local PROV = { "Prov One", "Prov Two", "Prov Three" }
local function Provisional(W, opts)
	opts = opts or {}
	local ps = {}
	for i, name in ipairs(PROV) do ps[i] = W.Node(name, "Olympus Prov " .. i, { registrant = true, census = opts.census }) end
	return ps
end
local function Elect(W, all, list)
	list = list or PROV
	for _, n in ipairs(all) do W.GiveList(n, list); W.LeaveOut(n) end
	W.Advance(1)
	W.Advance(1)
	local first = { list[1], list[2], list[3] }
	for _, n in ipairs(all) do eq(W.Elected(n), table.concat(first, ","), n.name .. " elected the list's first three") end
end

-- Provisional relays carry census snapshots, not other players' chat. A successful
-- whisper to one cannot complete a chat send that this carrier will never forward.
test("fallback chat route: an elected census-only relay holds chat for an official relay, while our guild hears it once", function()
	World(function(W)
		GetChannelName = function() return 0 end
		local ps = Provisional(W)
		local writer = W.Node("Chat Writer", "Olympus Writer", { registrant = true })
		local mate = W.Node("Chat Mate", writer.guild)
		local reader = W.Node("Chat Reader", "Olympus Reader", { registrant = true })
		local own, other = Watch(mate, { "M1" }), Watch(reader, { "M1" })
		Elect(W, { ps[1], ps[2], ps[3], writer, reader })
		local word, calls = "M1~A~Olympus Writer~31~~a chat line", {}
		W.As(writer, writer.c.Comm.SendChat, word, function(sent, why) calls[#calls + 1] = { sent, why } end)
		W.Flush()
		eq(#W.Sent(writer, "RL~L~M1~"), 0, "no logged chat is sent into a census-only carrier")
		eq(#calls, 0, "the chat's send result waits for a capable route")
		eq((own("M1", word)), 1, "our guild's immediate copy remains")
		eq((other("M1", word)), 0)
		eq(writer.c.Relay.Stats().pending, 1)
		local official = W.Node(SIG1, "Olympus Official")
		W.As(reader, reader.deliver, "WHISPER", official.c.me, "RY~")
		W.As(reader, reader.c.Relay.Register, true)
		W.Flush()
		W.As(writer, writer.deliver, "WHISPER", official.c.me, "RY~")
		W.Flush()
		eq(#calls, 1); eq(calls[1][1], true, "the send completes when the official relay's whisper leaves")
		eq((other("M1", word)), 1, "the official relay actually forwards to another guild")
		eq((own("M1", word)), 1, "the waiting route does not repeat our guild copy")
		eq(#W.Sent(writer, "RL~L~M1~", official.name), 1)
		eq(writer.c.Relay.Stats().pending, 0)
		eq(#W.channel, 0)
	end)
end)

test("fallback chat route: a live census-only relay cannot keep chat pending past its original deadline", function()
	World(function(W)
		GetChannelName = function() return 0 end
		local ps = Provisional(W)
		local writer = W.Node("Waiting Writer", "Olympus Waiting", { registrant = true })
		Elect(W, ps)
		W.GiveList(writer, PROV)
		local calls = {}
		W.As(writer, writer.c.Comm.SendChat, "M1~A~Olympus Waiting~41~~waiting", function(sent, why)
			calls[#calls + 1] = { sent, why }
		end)
		W.Flush()
		eq(#W.Sent(writer, "RL~P~RP~"), 2, "official relays are tried before provisional service")
		W.Advance(writer.c.Relay.PING_WAIT + 2, 1)
		eq(W.Elected(writer), table.concat(PROV, ","))
		eq(#calls, 0, "official timeout cannot flush chat into an elected provisional relay")
		W.Advance(HOLD - 80, 10)
		eq(#calls, 0, "still held before its original deadline")
		W.Advance(80, 10)
		eq(#calls, 1); eq(calls[1][1], false); eq(calls[1][2], "norelay")
		W.Advance(90, 10)
		eq(#calls, 1, "expiry completes once")
		eq(#W.Sent(writer, "RL~L~M1~"), 0)
		eq(writer.c.Relay.Stats().pending, 0)
	end)
end)

test("fallback chat route: a serving provisional relay keeps its own chat waiting and rechecks its producer guard", function()
	World(function(W)
		GetChannelName = function() return 0 end
		local ps = Provisional(W)
		Elect(W, ps)
		local writer = ps[1]
		local calls, allowed = {}, true
		local parts = { "M1~A~Olympus Prov 1~51~~first", "M1~A~Olympus Prov 1~52~~second" }
		W.As(writer, writer.c.Relay.Out, parts, true, function(sent, why) calls[#calls + 1] = { sent, why } end,
			nil, true, { guard = function() return allowed, "permission" end })
		W.Flush()
		eq(#calls, 0, "provisional self is not a capable chat route")
		eq(writer.c.Relay.Stats().pending, 1)
		allowed = false
		local official = W.Node(SIG1, "Olympus Official")
		W.As(writer, writer.deliver, "WHISPER", official.c.me, "RY~")
		W.Flush()
		eq(#calls, 1); eq(calls[1][1], false); eq(calls[1][2], "permission")
		eq(#W.Sent(writer, "RL~L~M1~"), 0, "lost permission blocks both parts before an official send")
		eq(writer.c.Relay.Stats().pending, 0)
	end)
end)

test("fallback chat route: an official acknowledgement after the deadline cannot release expired chat", function()
	World(function(W)
		local ps = Provisional(W)
		local writer = W.Node("Late Chat Writer", "Olympus Late Chat", { registrant = true })
		Elect(W, { ps[1], ps[2], ps[3], writer })
		local calls = {}
		W.As(writer, writer.c.Comm.SendChat, "M1~A~Olympus Late Chat~71~~expired", function(sent, why)
			calls[#calls + 1] = { sent, why }
		end)
		W.Flush()
		-- Between the original deadline and the next 31-second hold timer.
		W.now = W.now + HOLD + 1
		for _, n in ipairs(W.nodes) do n.c.clock = W.now end
		local official = W.Node(SIG1, "Olympus Official")
		W.As(writer, writer.deliver, "WHISPER", official.c.me, "RY~")
		W.Flush()
		eq(#calls, 1); eq(calls[1][1], false); eq(calls[1][2], "norelay")
		eq(#W.Sent(writer, "RL~L~M1~"), 0, "an expired line never enters the recovered route")
		eq(writer.c.Relay.Stats().pending, 0)
	end)
end)

local function CensusReport(W, guild, total)
	return { guild = guild, total = total, online = 4, zones = {}, classes = {}, levels = { 0, 0, 0, 0, 0, 0, 0 },
		leader = "", from = "Realm", st = math.floor(W.now), faction = "Alliance" }
end

test("fallback chat route: waiting chat leaves provisional census reports and witnessed snapshots flowing", function()
	World(function(W)
		GetChannelName = function() return 0 end
		local ps = Provisional(W, { census = true })
		local writer = W.Node("Census Writer", "Olympus Census Writer", { registrant = true })
		local reader = W.Node("Census Reader", "Olympus Census Reader", { registrant = true, census = true })
		Elect(W, { ps[1], ps[2], ps[3], writer, reader })
		W.As(reader, reader.c.Relay.Register, true)
		W.Flush()
		local calls = 0
		W.As(writer, writer.c.Comm.SendChat, "M1~A~Olympus Census Writer~61~~still waiting", function() calls = calls + 1 end)
		W.Flush()
		eq(calls, 0)
		W.As(writer, writer.c.Comm.Broadcast, CensusReport(W, writer.guild, 60))
		W.Flush()
		local holders = {}
		for _, p in ipairs(ps) do
			if p.c.rdb.guilds[writer.guild] then holders[#holders + 1] = p end
		end
		eq(#holders, 2, "chat waiting does not keep the report from its two provisional observers")
		for _, p in ipairs(holders) do W.As(p, p.c.Data.SendGlobalCensus) end
		W.Flush()
		eq(reader.c.Data.GlobalWitnesses(writer.guild), 2, "both snapshots still reach another guild")
		eq(calls, 0, "census service does not complete the waiting chat")
		eq(writer.c.Relay.Stats().pending, 1)
		eq(#W.Sent(writer, "RL~L~M1~"), 0)
		eq(#W.channel, 0)
	end)
end)

test("1.5.5 fallback: a guild's census report reaches two provisional relays first-hand; a receiver counts its row once two provisional snapshots agree, never from one", function()
	World(function(W)
		local ps = Provisional(W, { census = true })
		local e = W.Node("Report Ann", "Olympus Tiller", { registrant = true })
		local rx = W.Node("Watcher Bo", "Olympus Rook", { registrant = true, census = true })
		local all = { ps[1], ps[2], ps[3], e, rx }
		Elect(W, all)
		W.As(rx, rx.c.Relay.Register, true)
		W.Flush()
		W.As(e, e.c.Comm.Broadcast, CensusReport(W, "Olympus Tiller", 60))
		W.Flush()
		eq(#W.channel, 0, "no report on the channel")
		local holders = {}
		for _, p in ipairs(ps) do
			local g = p.c.rdb.guilds["Olympus Tiller"]
			if g then holders[#holders + 1] = p; eq(g.total, 60) end
		end
		eq(#holders, 2, "dual-homed: two provisional relays hold the report first-hand")
		eq(rx.c.Data.GlobalWitnesses("Olympus Tiller"), nil, "nothing yet")
		W.As(holders[1], holders[1].c.Data.SendGlobalCensus)
		W.Flush()
		eq(rx.c.Data.GlobalWitnesses("Olympus Tiller"), nil, "one provisional snapshot is one witness: not counted")
		W.As(holders[2], holders[2].c.Data.SendGlobalCensus)
		W.Flush()
		eq(rx.c.Data.GlobalWitnesses("Olympus Tiller"), 2, "two provisional snapshots agree: counted")
		eq(#W.channel, 0)
	end)
end)

test("fallback witness provenance: one native guild sender cannot multiply observations by naming two elected origins", function()
	World(function(W)
		local ps = Provisional(W, { census = true })
		local rx = W.Node("Witness Reader", ps[1].guild, { registrant = true, census = true })
		Elect(W, { ps[1], ps[2], ps[3], rx })
		for _, p in ipairs(ps) do eq(W.As(rx, rx.c.RelayFallback.IsElected, p.c.me), true) end
		local word = ("CG~1~S~%d~Olympus Distant,50,4,300,%d"):format(W.now, W.now)
		for _, origin in ipairs({ ps[2].c.me, ps[3].c.me }) do
			W.As(rx, rx.deliver, "GUILD", ps[1].c.me, "RG~P~" .. origin .. "~" .. word)
		end
		eq(rx.c.Data.GlobalWitnesses("Olympus Distant"), nil)
		local count = 0 for _ in pairs(rx.c.rdb.censusWitness["olympus distant"]) do count = count + 1 end
		eq(count, 1, "election never turns an unsigned guild claim into another independent observer")
	end)
end)

test("fallback witness provenance: exact RO and RG observation copies count once in either order, a second observer still counts", function()
	for _, guildFirst in ipairs({ false, true }) do
		World(function(W)
			local ps = Provisional(W, { census = true })
			local rx = W.Node("Witness Reader", ps[1].guild, { registrant = true, census = true })
			Elect(W, { ps[1], ps[2], ps[3], rx })
			local word = ("CG~1~S~%d~Olympus Distant,50,4,300,%d"):format(W.now, W.now)
			local function GuildCopy() W.As(rx, rx.deliver, "GUILD", ps[1].c.me, "RG~P~" .. ps[2].c.me .. "~" .. word) end
			local function Observer() W.As(rx, rx.deliver, "WHISPER", ps[2].c.me, "RO~P~" .. ps[2].c.me .. "~" .. word) end
			if guildFirst then GuildCopy(); Observer() else Observer(); GuildCopy() end
			eq(rx.c.Data.GlobalWitnesses("Olympus Distant"), nil, "one observation remains uncounted")
			local count = 0 for _ in pairs(rx.c.rdb.censusWitness["olympus distant"]) do count = count + 1 end
			eq(count, 1, "no extra native vote for the copy")
			W.As(rx, rx.deliver, "WHISPER", ps[3].c.me, "RO~P~" .. ps[3].c.me .. "~" .. word)
			eq(rx.c.Data.GlobalWitnesses("Olympus Distant"), 2, "two admitted originating snapshots agree")
		end)
	end
end)

test("1.5.5 fallback: a provisional relay whose snapshot misreports the receiver's own guild is left out, and the next candidate is elected", function()
	World(function(W)
		local ps = Provisional(W)
		local spare = W.Node("Prov Four", "Olympus Prov 4", { registrant = true })
		local rx = W.Node("Watcher Cy", "Olympus Rook", { registrant = true })
		local list = { PROV[1], PROV[2], PROV[3], "Prov Four" }
		Elect(W, { ps[1], ps[2], ps[3], spare, rx }, list)
		-- Our own report: 50 members, now.
		rx.c.rdb.guilds = { ["Olympus Rook"] = { guild = "Olympus Rook", total = 50, online = 5, t = W.now, st = W.now, mine = true } }
		-- Prov Two's snapshot (carried by Prov One, our relay's peer) says 80.
		local word = ("CG~1~S~%d~Olympus Rook,80,5,300,%d;Olympus Other,20,2,300,%d"):format(W.now, W.now - 60, W.now - 60)
		W.As(rx, rx.deliver, "WHISPER", PROV[1] .. "-Realm", "RO~P~" .. PROV[2] .. "-Realm~" .. word)
		eq(W.As(rx, rx.c.Relay.IsLeftOut, PROV[2]), true, "the relay that made it is left out")
		eq(rx.c.RelayFallback.Stats().dissents, 1)
		W.Advance(1)
		eq(W.Elected(rx), "Prov One,Prov Three,Prov Four", "the next candidate elected")
		-- A row that agrees (within max(5, 5%)), or one observed long before our own report, is no dissent.
		local fine = ("CG~1~S~%d~Olympus Rook,53,5,300,%d"):format(W.now, W.now)
		W.As(rx, rx.deliver, "WHISPER", PROV[1] .. "-Realm", "RO~P~" .. PROV[3] .. "-Realm~" .. fine)
		local old = ("CG~1~S~%d~Olympus Rook,10,1,300,%d"):format(W.now + 1, W.now - 3600)
		W.As(rx, rx.deliver, "WHISPER", PROV[1] .. "-Realm", "RO~P~" .. "Prov Four-Realm~" .. old)
		eq(rx.c.RelayFallback.Stats().dissents, 1, "no second dissent")
		eq(W.Elected(rx), "Prov One,Prov Three,Prov Four")
	end)
end)

test("1.5.5 fallback: when a signed relay answers, the provisional relay says Z to its registrants and peers and stops serving; they sweep at once and pick the signed relay", function()
	World(function(W)
		local ps = Provisional(W)
		local e = W.Node("Elector Dee", "Olympus Dawn", { registrant = true })
		Elect(W, { ps[1], ps[2], ps[3], e })
		W.As(e, e.c.Relay.Register, true)
		W.Flush()
		local relay = W.As(e, e.c.Relay.Pick)
		local p
		for _, x in ipairs(ps) do if x.name == relay then p = x end end
		assert(p, "the registrant's pick is a provisional relay: " .. tostring(relay))
		eq(W.As(p, p.c.RelayFallback.Stats).registrants >= 1, true)
		-- The registrant's own marks, and the other provisional relays', run longer than its relay's (the
		-- server named them offline later): its relay alone sweeps when its marks lapse.
		W.Advance(300)
		W.LeaveOut(e)
		for _, x in ipairs(ps) do if x ~= p then W.LeaveOut(x) end end
		local sig = W.Node(SIG1, "Olympus Signed") -- online now
		W.Advance(e.c.Relay.DEAD_FOR - 300 + 10, 5)
		eq(p.c.RelayFallback.Serving(), false, "serving stopped")
		assert(#W.Sent(p, "RE~1~Z~" .. SIG1, e.name) >= 1, "Z to its registrant, naming the signed relay")
		for _, x in ipairs(ps) do
			if x ~= p then assert(#W.Sent(p, "RE~1~Z", x.name) >= 1, "Z to its peer " .. x.name) end
		end
		assert(#W.Sent(e, "RL~P~RP~", SIG1) >= 1, "the registrant pinged the signed relay at once")
		eq(W.As(e, e.c.Relay.Pick), SIG1, "and picks it")
		eq(select(2, W.As(e, e.c.Relay.Pick)), true)
		eq(p.c.RelayFallback.Stats().standDowns, 1)
		eq(W.As(e, e.c.Relay.IsLeftOut, SIG1), false)
		eq(#W.channel, 0)
		eq(sig.c.Relay.IsRelay(sig.c.me), true)
	end)
end)

test("1.5.5 fallback: a provisional relay forwards its own CG and CX, its peers' CG and QA; T1, GV, MN, O1 and another player's CX are delivered there only", function()
	World(function(W)
		local ps = Provisional(W)
		local r = W.Node("Member Eve", "Olympus Elm", { registrant = true })
		local mate = W.Node("Elm Mate", "Olympus Elm")
		Elect(W, { ps[1], ps[2], ps[3], r })
		-- The registrant registers with Prov One alone (its pick), whatever its guild's hash.
		r.c.Relay.Pick = function() return PROV[1], true end
		W.As(r, r.c.Relay.Register, true)
		W.Flush()
		eq(ps[1].c.RelayFallback.Stats().registrants, 1, "the member's guild")
		local atR = Watch(r, { "CG", "CX", "QA", "T1", "GV", "MN", "O1" })
		local atP = Watch(ps[1], { "T1", "GV", "MN", "O1", "CX", "QA" })
		local atPeer = Watch(ps[2], { "CG", "CX" })
		local atMate = Watch(mate, { "T1" })
		local made = math.floor(W.now)
		W.As(ps[1], ps[1].c.Comm.Send, "CHANNEL", ("CG~1~S~%d~Olympus Prov 1,12,3,300,%d"):format(made, made))
		W.As(ps[1], ps[1].c.Comm.Send, "CHANNEL", ("CX~1~S~%d~own totals"):format(made))
		W.As(ps[2], ps[2].c.Comm.Send, "CHANNEL", ("CG~1~S~%d~Olympus Prov 2,14,3,300,%d"):format(made, made))
		W.Flush()
		eq((atR("CG")), 2, "its own CG and its peer's, to its registrant")
		eq((atR("CX")), 1, "its own CX too")
		eq((atPeer("CG")), 1, "its own CG to its peers")
		eq((atPeer("CX")), 1, "its own CX to its peers")
		eq(#W.Sent(ps[1], "RO~P~" .. PROV[2] .. "-Realm~", PROV[2]), 0, "a peer's own word never goes back to it")
		eq(#W.Sent(ps[1], "RO~P~" .. PROV[2] .. "-Realm~CG~", PROV[3]), 0, "nor to the other peers: they have it")
		-- The member's words: QA goes on; the rest is heard at the provisional relay alone.
		local before = #W.Sent(ps[1], "RO~")
		for _, w in ipairs({ "T1~P~1~2~3", "GV~1~A~1~2~3", "MN~1~a~b", "O1~x~y", "CX~1~S~1~member totals" }) do
			W.As(r, r.c.Comm.Send, "CHANNEL", w)
		end
		W.Flush()
		eq((atP("T1")), 1); eq((atP("GV")), 1); eq((atP("MN")), 1); eq((atP("O1")), 1); eq((atP("CX")), 1, "heard there")
		eq(#W.Sent(ps[1], "RO~") - before, 0, "and handed on to nobody")
		eq((atMate("T1", "T1~P~1~2~3")), 1, "the member's own single word reached its guild at once (RG): no provisional relay hands it on")
		W.As(r, r.c.Comm.Send, "CHANNEL", "QA~1~signed look")
		W.Flush()
		eq((atP("QA")), 1, "QA heard there")
		eq(#W.Sent(ps[1], "RO~P~Member Eve-Realm~QA~", PROV[2]), 1, "QA from anyone goes on: to its peers")
		eq((atR("T1")) + (atR("GV")) + (atR("MN")) + (atR("O1")), 0, "nothing of the staff's kinds came back by RO")
		eq(#W.channel, 0)
	end)
end)

test("1.5.6 fallback: a serving relay carries its own single and saved chunked QA to registrants, peers and its guild", function()
	World(function(W)
		local ps = Provisional(W, { census = true })
		local r = W.Node("Attest Reader", "Olympus Reader", { registrant = true, census = true })
		local mate = W.Node("Prov Mate", "Olympus Prov 1")
		Elect(W, { ps[1], ps[2], ps[3], r })
		r.c.Relay.Pick = function() return PROV[1], true end
		W.As(r, r.c.Relay.Register, true); W.Flush()
		local frames = W.CheckSignatures()
		local atR, atPeer, atMate = Watch(r, { "QA" }, r.c.Data.ReceiveAttest), Watch(ps[2], { "QA" }), Watch(mate, { "QA" })
		local p = ps[1]
		eq(W.As(p, p.c.Relay.Pick), p.name, "the serving relay takes its actual self route")
		local single = "QA~1~single carried look"
		eq(W.As(p, p.c.Comm.Send, "CHANNEL", single), true)
		W.Flush()
		eq((atR("QA", single)), 1, "an own single QA reaches the registrant")
		eq((atPeer("QA", single)), 1, "and its elected peer")
		eq((atMate("QA", single)), 1, "and its own guild once")
		-- A previously checked author's look saved account-wide and carried from another family.
		local seed, Ed = string.rep("\23", 32), ns.Ed25519
		local pk = Ed.PublicKey(seed)
		local observed = math.floor(W.now) - 60
		p.c.AUTHOR_ATTEST_PK = Ed.ToB64(pk)
		r.c.AUTHOR_ATTEST_PK = Ed.ToB64(pk)
		local function SavedLook(details, at)
			local wire = ("CX~3~S~Carried Author-CAMWOWUS1Realm8PvP~ForeverPvP~Alliance~13614,12900,30,%d~%s"):format(at, details)
			local text = "QA~1~" .. Ed.ToB64(Ed.Sign(seed, "OLYQA1|" .. wire, pk)) .. "~" .. wire
			p.c.db.groupAttest = { ["Alliance|ForeverPvP"] = { text = text, group = "ForeverPvP", faction = "Alliance", observed = at } }
			return text
		end
		local shortQA = SavedLook("", observed)
		eq(#ns.Codec.Chunk(shortQA, "short"), 1, "a saved look without guild details fits one piece")
		eq(W.As(p, p.c.Data.SayGroupCensus), true)
		W.Flush()
		eq((atR("QA", shortQA)), 1); eq((atPeer("QA", shortQA)), 1); eq((atMate("QA", shortQA)), 1)
		frames(r)
		eq(r.c.Data.CensusStats().qa.verified, 1, "the receiver verifies the saved signature")
		local qa = SavedLook(("Olympus Remembered,900,100,450,%d;Olympus Recalled,700,50,400,%d"):format(observed + 1, observed + 1), observed + 1)
		eq(#ns.Codec.Chunk(qa, "test"), 2, "the actual author's look needs multiple pieces")
		eq(W.As(p, p.c.Data.SayGroupCensus), true, "the real census sender accepts the saved look")
		W.Flush()
		eq((atR("QA", qa)), 1, "all pieces reach the registrant as one unchanged QA")
		eq((atPeer("QA", qa)), 1, "and the elected peer")
		eq((atMate("QA", qa)), 1, "and its own guild once")
		frames(r)
		eq(r.c.Data.CensusStats().qa.verified, 2, r.c.Data.CensusStats().line)
		local function Foreign()
			for _, row in ipairs(W.As(r, r.c.Data.Groups).rows) do if row.group == "ForeverPvP" then return row end end
		end
		local row = assert(Foreign(), "the authenticated foreign census is accepted")
		eq(row.counted, true); eq(row.src, "author"); eq(row.characters, 13614); eq(row.observed, observed + 1)
		eq(W.As(p, p.c.Data.AttestPayload, W.now, true), nil, "the normal per-origin repeat window still applies")
		local forged = qa:gsub("13614,12900,30,", "13615,12900,30,", 1)
		eq(W.As(p, p.c.Comm.SendChunked, forged, false, "CHANNEL"), true)
		W.Flush(); frames(r)
		eq(r.c.Data.CensusStats().qa.verified, 2, "a provisional route grants no signature authority")
		eq(r.c.Data.CensusStats().last[1].why, "signature")
		eq(Foreign().characters, 13614, "the forged copy cannot replace the accepted count")
		eq(#W.Sent(ps[2], "RO~P~" .. p.c.me .. "~", p.name), 0, "no peer sends the look back to its origin")
		eq(#W.channel, 0, "nothing leaks onto Forever's channel")
	end)
end)

test("1.5.6 fallback: own QA keeps send guards and chunk bounds, and other private or unsupported words never spread", function()
	World(function(W)
		local ps = Provisional(W)
		local r = W.Node("Guard Reader", "Olympus Guard", { registrant = true })
		Elect(W, { ps[1], ps[2], ps[3], r })
		r.c.Relay.Pick = function() return PROV[1], true end
		W.As(r, r.c.Relay.Register, true); W.Flush()
		local kinds = { "QA", "T1", "GV", "MN", "O1", "X1" }
		local atR, atPeer = Watch(r, kinds), Watch(ps[2], kinds)
		local p, calls = ps[1], {}
		W.As(p, p.c.Comm.SendChunked, "QA~1~guarded " .. string.rep("x", 250), false, "CHANNEL",
			function(sent, why) calls[#calls + 1] = { sent, why } end,
			{ owner = p.c.RelayFallback, key = "guarded-qa", permit = function() return false, "held" end })
		W.Flush()
		eq(#calls, 1); eq(calls[1][1], false); eq(calls[1][2], "held")
		W.As(p, p.c.RelayFallback.HandleIn, "WHISPER", p.c.me, "RL~P~Cbad:1:" .. (ns.Codec.MAX_CHUNKS + 1) .. ":QA~1~too many")
		W.As(p, p.c.RelayFallback.HandleIn, "WHISPER", p.c.me, "RL~P~Ctail:2:2:QA~1~no first piece")
		for _, word in ipairs({ "T1~P~1~2~3", "GV~1~A~1~2~3", "MN~1~a~b", "O1~x~y", "X1~unsupported" }) do
			W.As(p, p.c.Comm.Send, "CHANNEL", word)
			W.As(p, p.c.Comm.SendChunked, word .. string.rep("x", 250), false, "CHANNEL")
		end
		W.Flush()
		for _, kind in ipairs(kinds) do
			eq((atR(kind)), 0, kind .. " was not forwarded to a registrant")
			eq((atPeer(kind)), 0, kind .. " was not forwarded to a peer")
		end
		eq(#W.channel, 0)
	end)
end)

test("1.5.5 fallback: a provisional relay keeps 40 registrations at most, and sends 2 parts a pump", function()
	World(function(W)
		local p = W.Node("Prov Busy", "Olympus Busy")
		W.As(p, p.deliver, "WHISPER", "Some Elector-Realm", "RE~1~P")
		eq(p.c.RelayFallback.Serving(), true, "serving once it said yes")
		for i = 1, 41 do W.As(p, p.deliver, "WHISPER", ("Rep%02d Near-Realm"):format(i), "RL~P~RR~Olympus Near " .. i) end
		eq(p.c.RelayFallback.Stats().registrants, 40, "the 41st guild is refused")
		W.As(p, p.deliver, "WHISPER", "Some Elector-Realm", "RE~1~P")
		eq(#W.Sent(p, "RE~1~N"), 0, "not yet pumped")
		local q = W.Node("Plain Member", "Olympus Busy")
		for _, n in ipairs({ p, q }) do
			W.As(n, function() for i = 1, 6 do n.c.Comm.Whisper("Some One", "X1~" .. i) end end)
		end
		local pn, qn = #p.sent, #q.sent
		W.As(p, p.c.Comm.Pump); W.As(q, q.c.Comm.Pump)
		eq(#p.sent - pn, p.c.Comm.PUMP_PARTS_PROVISIONAL, "a serving provisional relay: its parts a pump")
		eq(p.c.Comm.PUMP_PARTS_PROVISIONAL, 2)
		eq(#q.sent - qn, 1, "anyone else: one")
		W.Flush()
		eq(#W.Sent(p, "RE~1~N"), 1, "a full one answers N")
		-- A guild it serves already is never one too many: its registrant's ask still gets a yes.
		W.As(p, p.deliver, "WHISPER", "Rep01 Near-Realm", "RE~1~P")
		W.Flush()
		eq(#W.Sent(p, "RE~1~Y~40", "Rep01 Near"), 1, "yes to a guild it serves")
		eq(#W.Sent(p, "RE~1~N"), 1)
	end)
end)

-- 1.5.9's review (P5, and the 1.5.9 builder's open item): a provisional relay's own drip waited for free
-- room for each whole batch and sent it as an ordinary job, the way the signed relay's drip did before
-- 1.5.9: under a queue kept busy by ordinary whispers its census never started. It makes room now and
-- sends urgent. Fails before (no whisper to a registrant in 300 s at three ordinary whispers a pump, one
-- more than it sends, nor at six).
test("1.5.9's review fallback: a provisional relay whose queue ordinary whispers keep full still hands its own census snapshot to each of its 10 registrants whole", function()
	for _, pressure in ipairs({ 3, 6 }) do
		World(function(W)
			local p = W.Node("Prov Busy", "Olympus Busy")
			W.As(p, p.deliver, "WHISPER", "Some Elector-Realm", "RE~1~P")
			eq(p.c.RelayFallback.Serving(), true, "serving once it said yes")
			for i = 1, 10 do W.As(p, p.deliver, "WHISPER", ("Rep%02d Near-Realm"):format(i), "RL~P~RR~Olympus Near " .. i) end
			local STEP, busy = p.c.Comm.SEND_INTERVAL, 0
			-- One pump a step, the timers due first; `k` ordinary whispers to nobody here each step, half before
			-- the pump and half after (they come whenever the guild speaks). No wire: what it sends is counted.
			local function Step(k)
				W.now = W.now + STEP
				p.c.clock = W.now
				local due = W.timers
				W.timers = {}
				for _, t in ipairs(due) do if t.at <= W.now then W.As(t.n, t.f) else W.timers[#W.timers + 1] = t end end
				local function Press(m)
					W.As(p, function() for _ = 1, m do busy = busy + 1; p.c.Comm.Whisper("Busy Target-Realm", "X1~busy " .. busy, nil, false, false) end end)
				end
				Press(math.floor(k / 2)); W.As(p, p.c.Comm.Pump); Press(k - math.floor(k / 2))
			end
			for _ = 1, 50 do Step(pressure) end -- (a minute: the queue is full when the snapshot comes)
			local made = math.floor(W.now)
			local rows = {}
			for i = 1, 140 do rows[i] = ("OLYMPUS GUILD %03d,%d,%d,%d,%d"):format(i, 100 + i, 10, 300, made - i) end
			local word = ("CG~1~S~%d~"):format(made) .. table.concat(rows, ";")
			local pieces = p.c.Codec.Chunk(word, "77")
			local mark = #p.sent
			W.As(p, function() for _, piece in ipairs(pieces) do p.c.RelayFallback.HandleIn("WHISPER", p.c.me, "RL~P~" .. piece) end end)
			for _ = 1, 250 do Step(pressure) end -- (five minutes)
			local to = {}
			for k = mark + 1, #p.sent do
				local x = p.sent[k]
				if x.dist == "WHISPER" and tostring(x.target):match("^Rep%d+ Near") then to[x.target] = (to[x.target] or 0) + 1 end
			end
			local whole = 0
			for _, n in pairs(to) do if n >= #pieces then whole = whole + 1 end end
			eq(whole, 10, ("pressure %d: every registrant was sent the whole snapshot"):format(pressure))
		end)
	end
end)

-- 1.5.9's review (round 1's re-review): a serving provisional relay hands its own census snapshot (Spread)
-- and each one its elected peers send it (RO, HandleRO) to its own guild over GUILD, as a relay hands its
-- own words to its guild. Since its census batches to its registrants go urgent (the test above), back to
-- back while any registrant waits, that hand-on, an ordinary job of many pieces, never began, and a census
-- batch that needed room pushed it out: its guild took none of them. A census word handed to its own guild
-- goes by the census lane now (Relay.lua's ToGuild: urgent, two whispers in the queue at a time). Fails
-- before: the guildmate took none of the relay's own 10; with Spread's change alone, none of the peer's 10.
test("1.5.9's review fallback: a serving provisional relay with 10 registrants hands its own census snapshot and its peer's, each made every Relay.GLOBAL_EVERY for 20 minutes, to its own guild whole over GUILD, every one", function()
	World(function(W)
		local ps = Provisional(W)
		Elect(W, ps)
		local peer, p = ps[1], ps[2]
		eq(p.c.RelayFallback.Serving(), true, "serving: its peers elected it")
		local mate = W.Node("Prov Mate", p.guild)
		local function Register()
			for i = 1, 10 do W.As(p, p.deliver, "WHISPER", ("Rep%02d Near-Realm"):format(i), "RL~P~RR~Olympus Near " .. i) end
		end
		Register()
		local atMate = Watch(mate, { "CG" })
		local R, F = p.c.Relay, p.c.RelayFallback
		-- The game's timing: one pump a step for each client, the timers due first, each provisional relay's
		-- ticker every F.TICK, each registrant's registration every Relay.REGISTER_EVERY; what a client sends
		-- reaches, in that step, the client it whispers or its guildmates; the registrants are nobody here.
		local STEP, nextTick, nextRegister = p.c.Comm.SEND_INTERVAL, W.now, W.now
		for _, n in ipairs(W.nodes) do n.cursor = #n.sent end
		local function Step()
			W.now = W.now + STEP
			for _, n in ipairs(W.nodes) do n.c.clock = W.now end
			local due = W.timers
			W.timers = {}
			for _, t in ipairs(due) do if t.at <= W.now then W.As(t.n, t.f) else W.timers[#W.timers + 1] = t end end
			if W.now >= nextTick then
				nextTick = nextTick + F.TICK
				for _, n in ipairs(ps) do W.As(n, n.c.RelayFallback.Tick) end
			end
			if W.now >= nextRegister then nextRegister = nextRegister + R.REGISTER_EVERY; Register() end
			for _, n in ipairs(W.nodes) do W.As(n, n.c.Comm.Pump) end
			for _, n in ipairs(W.nodes) do
				while n.cursor < #n.sent do
					n.cursor = n.cursor + 1
					local x = n.sent[n.cursor]
					for _, to in ipairs(W.nodes) do
						if to ~= n and ((x.dist == "WHISPER" and ns.ShortName(to.c.me) == ns.ShortName(x.target or ""))
							or (x.dist == "GUILD" and to.guild == n.guild)) then
							W.As(to, to.deliver, x.dist, n.c.me, x.msg)
						end
					end
				end
			end
		end
		-- Each one's own snapshot every GLOBAL_EVERY, 140 guilds (26 pieces), new each time, said as
		-- Data.SendGlobalCensus says it: on the channel, which on Forever is its own client as relay.
		local made, toRegs = { [p] = {}, [peer] = {} }, {}
		local mark = #p.sent
		local stop, nextSnap = W.now + 20 * 60, W.now
		while W.now < stop do
			if W.now >= nextSnap then
				nextSnap = nextSnap + R.GLOBAL_EVERY
				for k, n in ipairs({ p, peer }) do
					local t = math.floor(W.now) - k
					local rows = {}
					for i = 1, 140 do rows[i] = ("OLYMPUS GUILD %03d,%d,%d,%d,%d"):format(i, 100 + i, 10, 300, t - i) end
					local word = ("CG~1~S~%d~"):format(t) .. table.concat(rows, ";")
					made[n][#made[n] + 1] = word
					eq(W.As(n, n.c.Comm.SendChunked, word, false, "CHANNEL"), true)
				end
			end
			Step()
		end
		for k = mark + 1, #p.sent do
			local x = p.sent[k]
			if x.dist == "WHISPER" and tostring(x.target):match("^Rep%d+ Near") then toRegs[x.target] = (toRegs[x.target] or 0) + 1 end
		end
		local _, got = atMate("CG")
		local took = {}
		for _, g in ipairs(got) do took[g.text] = (took[g.text] or 0) + 1 end
		for _, case in ipairs({ { p, "its own" }, { peer, "its peer's" } }) do
			local words = made[case[1]]
			eq(#words, 10, "ten snapshots in 20 minutes")
			local whole = 0
			for _, word in ipairs(words) do if took[word] then whole = whole + 1 end end
			eq(whole, #words, "the guildmate took every snapshot of " .. case[2] .. ", whole, the same bytes")
		end
		eq(#got, 20, "each once, and nothing else")
		local served = 0
		for _, n in pairs(toRegs) do if n >= #ns.Codec.Chunk(made[p][1], "1") then served = served + 1 end end
		eq(served, 10, "and every registrant was still sent a whole snapshot")
	end)
end)

-- 1.5.9's review (round 1's re-review): the census lane to a relay's own guild keeps
-- Relay.GUILD_CENSUS_INFLIGHT of its whispers in the send queue at a time, the next as one leaves, so a word
-- of 26 never fills the queue's urgent room at once, which the chat lane and the King's presence need; each
-- goes urgent, so a queue that ordinary whispers keep full pushes none of them out, and the guildmate puts
-- the word together. Fails before (the word one ordinary batch: 25 of it in the queue at once once begun),
-- and with the word handed over urgent in one go (26).
test("1.5.9's review fallback: a census word handed to the relay's own guild goes by its census lane, two whispers in the send queue at a time, each urgent: its guildmate takes it whole, with a queue ordinary whispers keep full or not", function()
	for _, pressure in ipairs({ 0, 3 }) do
		World(function(W)
			local p = W.Node("Lane Keeper", "Olympus Lane")
			local mate = W.Node("Lane Mate", "Olympus Lane")
			local atMate = Watch(mate, { "CG" })
			local t = math.floor(W.now)
			local rows = {}
			for i = 1, 140 do rows[i] = ("OLYMPUS GUILD %03d,%d,%d,%d,%d"):format(i, 100 + i, 10, 300, t - i) end
			local word = ("CG~1~S~%d~"):format(t) .. table.concat(rows, ";")
			local busy, cursor, most = 0, #p.sent, 0
			local function Press(k)
				W.As(p, function() for _ = 1, k do busy = busy + 1; p.c.Comm.Whisper("Busy Target-Realm", "X1~busy " .. busy, nil, false, false) end end)
			end
			Press(70) -- (the queue full of ordinary whispers when the word comes, or empty)
			if pressure == 0 then W.As(p, function() for _ = 1, 200 do p.c.Comm.Pump() end end) end
			eq(W.As(p, p.c.Relay.HandOn, "P", p.c.me, word, true), true)
			for _ = 1, 120 do
				W.now = W.now + p.c.Comm.SEND_INTERVAL
				p.c.clock, mate.c.clock = W.now, W.now
				local due = W.timers
				W.timers = {}
				for _, x in ipairs(due) do if x.at <= W.now then W.As(x.n, x.f) else W.timers[#W.timers + 1] = x end end
				-- (The urgent whispers in the queue, the lane's alone here: all of them less the ordinary ones.)
				most = math.max(most, p.c.Comm.QueueSize() - (p.c.Comm.QueueRoom(true) - p.c.Comm.QueueRoom()))
				Press(pressure)
				W.As(p, p.c.Comm.Pump)
				while cursor < #p.sent do
					cursor = cursor + 1
					local x = p.sent[cursor]
					if x.dist == "GUILD" then W.As(mate, mate.deliver, "GUILD", p.c.me, x.msg) end
				end
			end
			local label = pressure > 0 and "a full queue" or "an empty queue"
			eq(most, 2, label .. ": the lane's whispers in the queue at once, at most")
			eq((atMate("CG", word)), 1, label .. ": the guildmate took the word whole, once")
		end)
	end
end)

-- 1.5.9's review (round 2): the census lane waits while the send queue has no urgent room (Comm.QueueRoom(true)
-- below 1), a second at a time, and goes on once there is: handed to a queue full of urgent jobs, a whisper is
-- refused ("full"), which the lane takes as sent and lost. No case reached the wait, so nothing showed that it
-- holds: here urgent whispers keep the queue full for half a minute after a census word is handed over. Fails
-- without the wait: every whisper of the word was refused, and the guildmate took nothing.
test("1.5.9's review fallback: a census word handed to the relay's own guild while urgent jobs fill its send queue waits for room, a second at a time, then goes whole: its guildmate takes it", function()
	World(function(W)
		local p = W.Node("Lane Keeper", "Olympus Lane")
		local mate = W.Node("Lane Mate", "Olympus Lane")
		local atMate = Watch(mate, { "CG" })
		local t = math.floor(W.now)
		local rows = {}
		for i = 1, 140 do rows[i] = ("OLYMPUS GUILD %03d,%d,%d,%d,%d"):format(i, 100 + i, 10, 300, t - i) end
		local word = ("CG~1~S~%d~"):format(t) .. table.concat(rows, ";")
		local busy, cursor, during = 0, #p.sent, 0
		local function Press(k)
			W.As(p, function() for _ = 1, k do busy = busy + 1; p.c.Comm.Whisper("Busy Target-Realm", "X1~busy " .. busy, nil, true, false) end end)
		end
		Press(p.c.Comm.MAX_QUEUE)
		eq(p.c.Comm.QueueRoom(true), 0, "no urgent room when the word comes")
		eq(W.As(p, p.c.Relay.HandOn, "P", p.c.me, word, true), true)
		for step = 1, 200 do
			W.now = W.now + p.c.Comm.SEND_INTERVAL
			p.c.clock, mate.c.clock = W.now, W.now
			local due = W.timers
			W.timers = {}
			for _, x in ipairs(due) do if x.at <= W.now then W.As(x.n, x.f) else W.timers[#W.timers + 1] = x end end
			W.As(p, p.c.Comm.Pump)
			-- (Half a minute of urgent whispers: one more for the one the pump sent, so the queue stays full.)
			if step <= 25 then Press(1) end
			while cursor < #p.sent do
				cursor = cursor + 1
				local x = p.sent[cursor]
				if x.dist == "GUILD" then
					if step <= 25 then during = during + 1 end
					W.As(mate, mate.deliver, "GUILD", p.c.me, x.msg)
				end
			end
		end
		eq(during, 0, "nothing over GUILD while urgent jobs filled the queue")
		eq((atMate("CG", word)), 1, "the guildmate took the word whole, once, after them")
	end)
end)

-- 1.5.9's review (round 2): a send of the census lane that throws (Comm.Send raises where Moderation.Blocks
-- or SyncGuild does) took its place in flight for good: the lane's own callback gives it back, and that never
-- ran. After two such throws, Relay.GUILD_CENSUS_INFLIGHT places stayed taken and the lane sent nothing more
-- to the guild until a /reload. Now a send that throws is that whisper lost alone, its place given back, as
-- the chat lane's. Fails before: each throw wiped the lane (the first word's and the second's first
-- whisper), and with both places taken no whisper of the third word went over GUILD: the guildmate took
-- none of the three.
test("1.5.9's review fallback: two sends of the census lane to the relay's own guild that throw lose those two whispers alone: the lane goes on, and the census words after them reach the guildmate whole", function()
	local savedCapture = ns.CaptureError
	local errors = {}
	local ok, err = pcall(World, function(W)
		ns.CaptureError = function(where, e) errors[#errors + 1] = tostring(where) .. ": " .. tostring(e) end
		local p = W.Node("Lane Keeper", "Olympus Lane")
		local mate = W.Node("Lane Mate", "Olympus Lane")
		local atMate = Watch(mate, { "CG" })
		local send, throws = p.c.Comm.Send, 0
		p.c.Comm.Send = function(dist, ...)
			if dist == "GUILD" and throws < 2 then
				throws = throws + 1
				error("a send that throws")
			end
			return send(dist, ...)
		end
		local function Word(t)
			local rows = {}
			for i = 1, 140 do rows[i] = ("OLYMPUS GUILD %03d,%d,%d,%d,%d"):format(i, 100 + i, 10, 300, t - i) end
			return ("CG~1~S~%d~"):format(t) .. table.concat(rows, ";")
		end
		local cursor, guildSent = #p.sent, 0
		local function Run(steps)
			for _ = 1, steps do
				W.now = W.now + p.c.Comm.SEND_INTERVAL
				p.c.clock, mate.c.clock = W.now, W.now
				local due = W.timers
				W.timers = {}
				for _, x in ipairs(due) do if x.at <= W.now then W.As(x.n, x.f) else W.timers[#W.timers + 1] = x end end
				W.As(p, p.c.Comm.Pump)
				while cursor < #p.sent do
					cursor = cursor + 1
					local x = p.sent[cursor]
					if x.dist == "GUILD" then
						guildSent = guildSent + 1
						W.As(mate, mate.deliver, "GUILD", p.c.me, x.msg)
					end
				end
			end
		end
		local words = {}
		for k = 1, 3 do
			words[k] = Word(math.floor(W.now) + k)
			eq(W.As(p, p.c.Relay.HandOn, "P", p.c.me, words[k], true), true)
			Run(120)
		end
		local pieces = #ns.Codec.Chunk(words[1], "1")
		eq(throws, 2, "two sends threw")
		eq(#errors, 2, "each throw captured")
		eq((atMate("CG", words[2])), 1, "the guildmate took the second word whole, once")
		eq((atMate("CG", words[3])), 1, "and the third: the lane did not stop")
		eq((atMate("CG", words[1])), 0, "the first word lost the two whispers that threw")
		eq(guildSent, 3 * pieces - 2, "every other whisper of the three went")
	end)
	ns.CaptureError = savedCapture
	if not ok then error(err, 0) end
end)

test("1.5.5 fallback: Pick prefers the pinned relay, then an answered signed relay that named the preferred release, then any answered signed one, then an unsigned code pin", function()
	World(function(W)
		local m = W.Node("Picky Member", "Olympus Pick")
		local R = m.c.Relay
		m.c.TreasurerPins = function() return { "Pin Gamma" }, false end
		R.IsSignedRelay = function(name) return R.IsRelay(name) and ns.ShortName(name) ~= "Pin Gamma" end
		eq(R.IsRelay("Pin Gamma"), true, "the code's pin is one of the relays")
		W.As(m, m.deliver, "WHISPER", "Pin Gamma-Realm", "RY~")
		eq(W.As(m, R.Pick), "Pin Gamma", "the only answer: the pin, as transport")
		W.As(m, m.deliver, "WHISPER", SIG1 .. "-Realm", "RY~1.5.4")
		eq(W.As(m, R.Pick), SIG1, "an answered signed relay over the unsigned pin")
		W.As(m, m.deliver, "WHISPER", SIG2 .. "-Realm", "RY~" .. R.PREFER_VERSION)
		eq(W.As(m, R.Pick), SIG2, "one that named the preferred release over one that named 1.5.4")
		R.PinnedRelay = function() return SIG1 end
		eq(W.As(m, R.Pick), SIG1, "the pinned relay first, once it answered")
		R.PinnedRelay = function() return "Not Answered" end
		eq(W.As(m, R.Pick), SIG2, "a pinned relay that never answered is passed over")
		local picks = m.c.RelayFallback.Stats().picks
		assert(#picks >= 3, "the pick history keeps the changes")
		eq(picks[#picks].to, SIG2)
	end)
end)

test("1.5.5 fallback: RO from a sender that is not an elected provisional relay is dropped; words taken from RO run with Relay.ViaProvisional() true and go on to the guild; an elected one carries nothing but snapshots, carried totals and QA", function()
	World(function(W)
		local ps = Provisional(W)
		local rx = W.Node("Watcher Fay", "Olympus Fjord", { registrant = true })
		local mate = W.Node("Fjord Mate", "Olympus Fjord")
		Elect(W, { ps[1], ps[2], ps[3], rx })
		local atRx = Watch(rx, { "CX", "T1", "GV" })
		local atMate = Watch(mate, { "CX" })
		W.As(rx, rx.deliver, "WHISPER", "Stranger Somebody-Realm", "RO~P~Stranger Somebody-Realm~CX~1~S~1~forged")
		eq((atRx("CX")), 0, "not from an elected provisional relay: dropped")
		eq(rx.c.RelayFallback.Stats().roDropped, 1)
		W.As(rx, rx.deliver, "WHISPER", PROV[2] .. "-Realm", "RO~P~" .. PROV[2] .. "-Realm~CX~1~S~1~carried")
		W.Flush()
		local n, got = atRx("CX", "CX~1~S~1~carried")
		eq(n, 1, "taken from an elected one")
		eq(got[1].via, true, "while it is handled, Relay.ViaProvisional() is true")
		eq(rx.c.Relay.ViaProvisional(), false, "and false after")
		eq((atMate("CX", "CX~1~S~1~carried")), 1, "handed to the guild once")
		-- An elected relay speaking for another origin, or carrying a staff word of its own: dropped.
		W.As(rx, rx.deliver, "WHISPER", PROV[2] .. "-Realm", "RO~P~Crowned Someone-Realm~T1~P~1~2~3")
		W.As(rx, rx.deliver, "WHISPER", PROV[2] .. "-Realm", "RO~P~" .. PROV[2] .. "-Realm~GV~1~A~1~2~3")
		W.As(rx, rx.deliver, "WHISPER", PROV[2] .. "-Realm", "RO~P~Some Member-Realm~CX~1~S~1~not its own")
		eq((atRx("T1")) + (atRx("GV")), 0, "no staff word by a provisional relay")
		eq((atRx("CX", "CX~1~S~1~not its own")), 0, "nor another player's totals")
		eq(rx.c.RelayFallback.Stats().roDropped, 4)
		eq(#W.channel, 0)
	end)
end)

test("1.5.5 fallback: a provisional relay whose row of a guild is the odd one out of three twice within half an hour is left out; once is a strike alone", function()
	World(function(W)
		local ps = Provisional(W)
		local spare = W.Node("Prov Four", "Olympus Prov 4", { registrant = true })
		local rx = W.Node("Watcher Gil", "Olympus Rook", { registrant = true })
		Elect(W, { ps[1], ps[2], ps[3], spare, rx }, { PROV[1], PROV[2], PROV[3], "Prov Four" })
		local function Round(totals, origins)
			local made = math.floor(W.now)
			for i, total in ipairs(totals) do
				local word = ("CG~1~S~%d~Olympus Other,%d,3,300,%d"):format(made + i, total, made - 30)
				W.As(rx, rx.deliver, "WHISPER", PROV[1] .. "-Realm", "RO~P~" .. (origins or PROV)[i] .. "-Realm~" .. word)
			end
		end
		Round({ 30, 31, 60 })
		eq(rx.c.RelayFallback.Stats().strikes, 1, "Prov Three alone against two that agree: a strike")
		eq(W.As(rx, rx.c.Relay.IsLeftOut, PROV[3]), false, "one strike leaves nobody out")
		W.Advance(500, 50) -- (within half an hour, and before the signed relays' marks lapse)
		Round({ 30, 30, 59 })
		eq(rx.c.RelayFallback.Stats().strikes, 2)
		eq(W.As(rx, rx.c.Relay.IsLeftOut, PROV[3]), true, "the second within half an hour: left out")
		W.Advance(1)
		eq(W.Elected(rx), "Prov One,Prov Two,Prov Four", "the next candidate elected")
		-- Three elected that disagree all round: nobody is the odd one out.
		Round({ 10, 40, 80 }, { PROV[1], PROV[2], "Prov Four" })
		eq(rx.c.RelayFallback.Stats().strikes, 2, "no strike")
		eq(W.Elected(rx), "Prov One,Prov Two,Prov Four")
	end)
end)

test("1.5.5 fallback: the lead signed relay publishes its tree-capable registrants of 2 x REGISTER_EVERY as candidates (RE~1~L), which its registrants keep for a week; a relay with a live mesh peer before it by name publishes nothing", function()
	World(function(W)
		local sig = W.Node(SIG1, "Olympus Signed")
		local members = {}
		for i, name in ipairs({ "Tree Ann", "Tree Bob", "Old Cid" }) do
			members[i] = W.Node(name, "Olympus Tree " .. i)
		end
		-- The tree lane's capability (RelayTree.lua): the two "Tree" members carry it, the old one not.
		sig.c.RelayTree = { Capable = function(name) return ns.ShortName(name):find("^Tree ") ~= nil end }
		local function Register()
			for _, m in ipairs(members) do
				W.As(m, m.deliver, "WHISPER", SIG1 .. "-Realm", "RY~")
				W.As(sig, sig.deliver, "WHISPER", m.c.me, "RL~P~RR~" .. m.guild)
			end
		end
		Register()
		W.Advance(1)
		eq(#W.Sent(sig, "RM~P~" .. SIG1 .. "-Realm~RE~1~L~"), 0, "registered too lately: nothing yet")
		for _ = 1, 4 do W.Advance(sig.c.Relay.REGISTER_EVERY / 2); Register() end
		W.Advance(5)
		local word
		for _, p in ipairs(W.Sent(sig, "RM~P~" .. SIG1 .. "-Realm~RE~1~L~")) do word = p.msg end
		assert(word, "published to its reporters")
		local names = word:match("~RE~1~L~%w+~(.*)$")
		eq(#names <= sig.c.RelayFallback.CANDIDATES_BYTES, true)
		local listed = {}
		for n in (names .. ","):gmatch("([^,]*),") do listed[#listed + 1] = n end
		table.sort(listed)
		eq(table.concat(listed, ","), "Tree Ann,Tree Bob", "the tree-capable registrants alone")
		local held = members[1].c.rdb.relayCandidates
		eq(type(held) == "table" and #held.names, 2, "a registrant keeps the list")
		eq(held.from, SIG1)
		eq(table.concat((W.As(members[1], members[1].c.RelayFallback.Candidates)), ","), names, "its candidates, in the list's order")
		local again = #W.Sent(sig, "RM~P~" .. SIG1 .. "-Realm~RE~1~L~")
		W.Advance(60)
		eq(#W.Sent(sig, "RM~P~" .. SIG1 .. "-Realm~RE~1~L~"), again, "once each CANDIDATES_EVERY")
		-- A list a week old is passed over.
		W.As(members[1], function() members[1].c.clock = W.now + members[1].c.RelayFallback.CANDIDATES_KEEP + 1 end)
		eq(select(2, W.As(members[1], members[1].c.RelayFallback.Candidates, members[1].c.clock)), "rendezvous")
		members[1].c.clock = W.now
		-- Another signed relay (by name after the lead, a live mesh peer of it) publishes nothing.
		local beta = W.Node(SIG2, "Olympus Signed Two")
		beta.c.RelayTree = sig.c.RelayTree
		beta.c.Relay.MeshPeer = function(name) return ns.ShortName(name) == SIG1 end
		eq(W.As(beta, beta.c.RelayFallback.Publish, W.now, true), false, "not the lead")
		-- A list from anyone but a signed relay is refused.
		W.As(members[2], members[2].deliver, "GUILD", "Guild Mate-Realm", "RG~P~Some Member-Realm~RE~1~L~" .. ns.Codec.Base36(W.now + 1) .. "~Evil One")
		eq(members[2].c.rdb.relayCandidates.names[1] ~= "Evil One", true, "not a signed relay's word")
	end)
end)

test("1.5.5 fallback: with no candidates list, the candidates are the reporters heard within a day, the same first twelve by the day's hash for any client that heard them", function()
	World(function(W)
		local a = W.Node("Rendez Ann", "Olympus Rv One")
		local b = W.Node("Rendez Bob", "Olympus Rv Two")
		local rows = {}
		for i = 1, 20 do
			rows["Olympus Row " .. i] = { guild = "Olympus Row " .. i, reporterFull = ("Reporter%02d Row-Realm"):format(i), t = W.now - 60 * i }
		end
		rows["Olympus Stale"] = { guild = "Olympus Stale", reporterFull = "Stale Reporter-Realm", t = W.now - 2 * 86400 }
		rows["Olympus Sig"] = { guild = "Olympus Sig", reporterFull = SIG1 .. "-Realm", t = W.now }
		a.c.rdb.guilds, b.c.rdb.guilds = rows, rows
		local la, from = W.As(a, a.c.RelayFallback.Candidates)
		local lb = W.As(b, b.c.RelayFallback.Candidates)
		eq(from, "rendezvous")
		eq(#la, 12, "the first twelve")
		eq(table.concat(la, ","), table.concat(lb, ","), "the same for both")
		for _, n in ipairs(la) do
			assert(n ~= "Stale Reporter", "a reporter not heard within a day is no candidate")
			assert(n ~= SIG1, "a signed relay is no provisional candidate")
		end
	end)
end)

test("1.5.5 fallback: a provisional relay nobody uses stops serving after IDLE_FOR, and is then no relay of its own words until its own election makes it serve again", function()
	World(function(W)
		local solo = W.Node("Prov Solo", "Olympus Solo", { registrant = true })
		W.Node("Prov Alt", "Olympus Alt")
		W.Node("Prov Bis", "Olympus Bis")
		Elect(W, { solo }, { "Prov Solo", "Prov Alt", "Prov Bis" })
		eq(solo.c.RelayFallback.Serving(), true, "it elected itself first")
		W.Advance(solo.c.RelayFallback.IDLE_FOR, 5)
		eq(solo.c.RelayFallback.Serving(), false, "idle: no longer serving")
		eq(W.Elected(solo), "Prov Alt,Prov Bis", "and no longer its own provisional relay")
		W.Advance(solo.c.Relay.PING_WAIT + 10, 5)
		eq(solo.c.RelayFallback.Serving(), true, "its own election asked it again")
		eq(W.Elected(solo), "Prov Solo,Prov Alt,Prov Bis")
		W.As(solo, solo.c.Comm.Send, "CHANNEL", "X1~its own word")
		W.Flush()
		eq(solo.c.RelayFallback.Stats().unserved, 0, "no word of its own was swallowed")
	end)
end)


-- Region evidence is limited to native realm codes and the existing signed realm
-- metadata. These exercise the real Names/Pick/receive and provisional election,
-- without granting any new role or treating a remote census claim as authority.
do
local NA, EU, AU = "CAMWOWUS1Realm1PvE", "CAMWOWEU1Realm1PvE", "CAMWOWAU1Realm1PvE"
local function Regional(n, realm)
	local c = n.c
	c.realm, c.faction = realm, "Alliance"
	c.rdb.council = { names = {}, realm = "ForeverPvE" }
	c.AuthorCharacters = function() return {} end
	c.AuthorCharactersOf = function() return {} end
	c.KingCharacter = function() return nil end
	c.KingRealm = function() return nil end
	c.TreasurerPins = function() return {}, false end
	c.QuaestorPins = function() return {} end
	c.RealmInfo = function() return nil end
end
local function Names(n) return table.concat(n.c.Relay.Names(true), ",") end

test("relay regions: EU and NA keep native same-region signed candidates and exclude proven foreign candidates", function()
	World(function(W)
		local n = W.Node("Regional Member", "Olympus Regions")
		Regional(n, EU)
		n.c.Relay.LAUNCH_PINS = {}
		n.c.rdb.council.names = { east = "East Council-" .. EU, west = "West Council-" .. NA }
		n.c.AuthorCharacters = function() return { "East Author-" .. EU, "West Author-" .. NA } end
		n.c.TreasurerPins = function() return { "East Treasury-" .. EU, "West Treasury-" .. NA }, true end
		n.c.QuaestorPins = function() return { "East Quaestor-" .. EU, "West Quaestor-" .. NA } end
		eq(Names(n), "East Author,East Council,East Quaestor,East Treasury")
		n.c.realm = NA
		eq(Names(n), "West Author,West Council,West Quaestor,West Treasury")
	end)
end)

test("relay regions: signed realm metadata and explicit council or king scopes classify bare candidates", function()
	World(function(W)
		local n = W.Node("Metadata Member", "Olympus Metadata")
		Regional(n, EU)
		n.c.Relay.LAUNCH_PINS = {}
		local metadata = ns.ReadPins("^realms^EU^Eastern=pve;^realms^NA^Western=pve")
		n.c.RealmInfo = function(realm) return metadata.realms[(realm or ""):lower()] end
		n.c.AuthorCharacters = function() return { "Eastern Author-Eastern", "Western Author-Western" } end
		n.c.rdb.council = { names = { bare = "Scoped Council" }, realm = NA .. "+CAMWOWUS2Realm1PvE" }
		n.c.KingCharacter = function() return "Scoped King" end
		n.c.KingRealm = function() return "Western" end
		eq(Names(n), "Eastern Author", "the signed regions classify both qualified names and source scopes")
		n.c.rdb.council.realm, n.c.KingRealm = EU, function() return "Eastern" end
		eq(Names(n), "Eastern Author,Scoped Council,Scoped King", "same-region bare names remain normal relays")
		metadata.realms[NA:lower()] = { region = "EU" }
		n.c.AuthorCharacters = function() return { "Native West-" .. NA } end
		eq(Names(n), "Scoped Council,Scoped King", "explicit native region is not overwritten by metadata")
	end)
end)

test("relay regions: unknown candidates and mixed or unknown source scopes preserve existing bootstrap routes", function()
	World(function(W)
		local n = W.Node("Unknown Routes", "Olympus Unknown")
		Regional(n, EU)
		n.c.rdb.council = { names = { bare = "Unscoped Council" }, realm = "ForeverPvE" }
		n.c.AuthorCharacters = function() return { "Unknown Author-Unclassified" } end
		local baseline = "Asmongold Thereal,Developus Olympicus,Unknown Author,Unscoped Council"
		eq(Names(n), baseline, "a launch pin's bare name alone does not establish its region")
		n.c.rdb.council.realm = NA .. "+Unclassified"
		eq(Names(n), baseline, "a partially unknown scope is not classified by its known half")
		n.c.rdb.council.realm = NA .. "+" .. EU
		eq(Names(n), baseline, "a mixed scope is ambiguous")
		n.c.realm = NA
		eq(Names(n), baseline, "normal NA bootstrap pins are retained")
	end)
end)

test("relay regions: explicit foreign metadata cannot be bypassed by the same bare launch pin, in either source order", function()
	World(function(W)
		local n = W.Node("Scoped Bootstrap", "Olympus Bootstrap")
		Regional(n, EU)
		n.c.AuthorCharacters = function() return { "Developus Olympicus-" .. NA } end
		eq(Names(n), "Asmongold Thereal", "a bare launch duplicate cannot erase a signed foreign realm")
		n.c.TreasurerPins = function() return { "Asmongold Thereal-" .. NA }, true end
		eq(Names(n), "", "a later scoped source also excludes the earlier bare duplicate")
		n.c.QuaestorPins = function() return { "Asmongold Thereal-" .. EU } end
		eq(Names(n), "Asmongold Thereal", "an explicit local namesake remains available")
	end)
end)

test("relay regions: AU is unknown until explicit signed metadata classifies it; unresolved and other clients are unchanged", function()
	World(function(W)
		local n = W.Node("Oceanic Member", "Olympus Oceanic")
		Regional(n, AU)
		n.c.Relay.LAUNCH_PINS = {}
		n.c.AuthorCharacters = function() return { "East Author-" .. EU, "West Author-" .. NA } end
		eq(Names(n), "East Author,West Author", "AU is not guessed to be NA or EU")
		n.c.RealmInfo = function(realm) return realm == AU and { region = "NA" } or nil end
		eq(Names(n), "West Author", "an explicit signed AU region is usable")
		n.c.realm = "?"
		eq(Names(n), "East Author,West Author", "unresolved identity cannot remove an existing route")
		n.c.realm = "Stormrage"
		n.c.RealmInfo = function() return { region = "EU" } end
		eq(Names(n), "East Author,West Author", "other clients keep their existing behavior")
	end)
end)

test("relay regions: a foreign same-named sender is not promoted to a local signed relay", function()
	World(function(W)
		local n = W.Node("Receiver Member", "Olympus Receiver")
		Regional(n, EU)
		n.c.Relay.LAUNCH_PINS = {}
		n.c.AuthorCharacters = function() return { "Shared Name-" .. EU } end
		eq(n.c.Relay.IsRelay("Shared Name-" .. EU), true)
		eq(n.c.Relay.IsSignedRelay("Shared Name-" .. EU), true)
		eq(n.c.Relay.IsRelay("Shared Name-" .. NA), false)
		eq(n.c.Relay.IsSignedRelay("Shared Name-" .. NA), false)
		W.As(n, n.deliver, "WHISPER", "Shared Name-" .. NA, "RY~" .. n.c.Relay.PREFER_VERSION)
		eq(n.c.Relay.AnsweredAt("Shared Name"), nil, "the foreign answer did not create a verified route")
		W.As(n, n.deliver, "WHISPER", "Shared Name-" .. EU, "RY~" .. n.c.Relay.PREFER_VERSION)
		eq(n.c.Relay.AnsweredAt("Shared Name"), W.now, "the same-region relay answers normally")
	end)
end)

test("relay regions: a cached foreign pinned route cannot outrank an answered same-region relay", function()
	World(function(W)
		local n = W.Node("Moving Member", "Olympus Moving")
		Regional(n, NA)
		local R = n.c.Relay
		R.LAUNCH_PINS = {}
		n.c.AuthorCharacters = function() return { "West Relay-" .. NA, "East Relay-" .. EU } end
		W.As(n, n.deliver, "WHISPER", "West Relay-" .. NA, "RY~" .. R.PREFER_VERSION)
		eq(W.As(n, R.Pick), "West Relay")
		n.c.realm = EU
		W.As(n, n.deliver, "WHISPER", "East Relay-" .. EU, "RY~" .. R.PREFER_VERSION)
		R.PinnedRelay = function() return "West Relay-" .. NA end
		eq(W.As(n, R.Pick), "East Relay", "a previously answered foreign override cannot bypass the region filter")
		R.PinnedRelay = function() return "West Relay" end
		eq(W.As(n, R.Pick), "East Relay", "a plain override retains the proven region of its signed candidate")
		R.PinnedRelay = function() return "East Relay-" .. EU end
		eq(W.As(n, R.Pick), "East Relay", "a same-region answered override retains normal precedence")
		W.As(n, n.deliver, "WHISPER", "Unknown Route-Unclassified", "RY~")
		R.PinnedRelay = function() return "Unknown Route" end
		eq(W.As(n, R.Pick), "Unknown Route", "an override with no region evidence keeps its existing behavior")
	end)
end)

test("relay regions: filtering a foreign council leaves the bounded provisional rendezvous usable without granting signed authority", function()
	World(function(W)
		local nodes = {
			W.Node("Eastern One", "Olympus Eastern One"),
			W.Node("Eastern Two", "Olympus Eastern Two"),
			W.Node("Eastern Three", "Olympus Eastern Three"),
			W.Node("Eastern Four", "Olympus Eastern Four"),
		}
		local e = W.Node("Eastern Elector", "Olympus Elector", { registrant = true })
		for _, n in ipairs({ e, unpack(nodes) }) do
			Regional(n, EU)
			n.c.me = n.name .. "-" .. EU
			n.c.Relay.LAUNCH_PINS = {}
			n.c.rdb.council = { names = { foreign = "Foreign Council" }, realm = NA }
		end
		for _, n in ipairs(nodes) do
			e.c.rdb.guilds = e.c.rdb.guilds or {}
			e.c.rdb.guilds[n.guild] = { reporterFull = n.c.me, t = W.now }
		end
		eq(Names(e), "", "proven foreign authority is not a local route")
		W.As(e, e.c.RelayFallback.Want)
		W.Advance(1)
		local elected = W.As(e, e.c.RelayFallback.Elected)
		eq(#elected, 3, "the existing election remains bounded to three reachable reporters")
		eq(#W.Sent(e, "RE~1~P"), 3, "no unbounded peer search")
		local picked, sure = W.As(e, e.c.Relay.Pick)
		eq(sure, true)
		assert(picked and e.c.RelayFallback.IsElected(picked), "Pick uses the elected local route")
		for _, name in ipairs(elected) do eq(e.c.Relay.IsSignedRelay(name), false, "provisional transport grants no signed role") end
		eq(#W.Sent(e, "RL~P~RP~", "Foreign Council"), 0, "no pings to the proven foreign council")
		eq(#W.channel, 0)
	end)
end)
end

-- The only new inputs here are the game's guild distribution and completed Who results.
-- Every election, registration, report, snapshot and witness below uses the addon handlers.
do
local EU = "CAMWOWEU1Realm1PvP"
local function Cold(W, name, guild, registrant, realm)
	return W.Node(name, guild, { realm = realm or EU, registrant = registrant, census = true })
end
local function Saw(W, node, name, guild)
	if node.saw then W.As(node, node.saw, name, guild) end
end
test("cold provisional rendezvous recovery: silent recent reporters yield bounded seats to a fresh native route through their retry", function()
	World(function(W)
		local n = Cold(W, "Elector", "Olympus Oak", true)
		local peer = Cold(W, "Reachable", "Olympus Birch")
		local F, R = n.c.RelayFallback, n.c.Relay
		for i = 1, F.RENDEZVOUS_TOP do
			local guild = "Olympus Missing " .. i
			n.c.rdb.guilds[guild] = { guild = guild, reporterFull = "Missing" .. i .. "-" .. EU, t = W.now }
		end
		Saw(W, n, peer.c.me, peer.guild)
		Saw(W, n, "Foreign-CAMWOWUS1Realm1PvP", "Olympus Foreign")
		Saw(W, n, "Other-CAMWOWEU1Realm1RP", "Olympus Other")
		W.As(n, F.Want)
		W.Flush()
		eq(#W.Sent(n, "RE~2~P", peer.name), 0, "an unproven native sighting does not displace the historical candidates")
		for _ = 1, 40 do
			W.Advance(5, 1)
			assert(#W.As(n, F.Candidates) <= F.RENDEZVOUS_TOP, "recovery keeps the existing candidate bound")
		end
		eq(#W.Sent(n, "RE~2~P", peer.name), 1, "timed-out reporters leave room for the native probe")
		eq(#W.Sent(n, "RE~1~P", peer.name), 0, "native discovery never downgrades its question")
		eq(W.As(n, F.IsElected, peer.c.me), true)
		eq(#W.Sent(n, "RE~", "Foreign") + #W.Sent(n, "RE~", "Other"), 0, "fresh foreign sightings do not extend the route")
		for i = 1, F.RENDEZVOUS_TOP do
			eq(#W.Sent(n, "RE~1~P", "Missing" .. i), 1, "a silence keeps its normal negative cache")
		end
		-- Fresh native evidence and the elected route survive the historical reporters'
		-- next attempts. A retry is not positive evidence displacing a working route.
		local retryAt = R.DEAD_FOR + R.PING_WAIT + 75 -- the candidate cache refreshes within a minute
		for _ = 1, math.ceil((retryAt - 200) / 5) do
			Saw(W, n, peer.c.me, peer.guild)
			W.Advance(5, 1)
			eq(W.As(n, F.IsElected, peer.c.me), true, "historical retries retain the positively answered native seat")
			assert(#W.As(n, F.Candidates) <= F.RENDEZVOUS_TOP)
		end
		local retried = false
		for i = 1, F.RENDEZVOUS_TOP do
			if #W.Sent(n, "RE~1~P", "Missing" .. i) >= 2 then retried = true end
		end
		eq(retried, true, "historical candidates still receive bounded retries")
		eq(#W.channel, 0)
	end)
end)
test("cold provisional rendezvous recovery: an offline or quarantined historical representative cannot suppress the same guild's native alternate", function()
	World(function(W)
		local n = Cold(W, "Elector", "Olympus Oak", true)
		local peer = Cold(W, "Reachable", "Olympus Birch")
		local F, R = n.c.RelayFallback, n.c.Relay
		for i = 1, F.RENDEZVOUS_TOP do
			local guild = i == 1 and peer.guild or "Olympus Missing " .. i
			n.c.rdb.guilds[guild] = { guild = guild, reporterFull = "Missing" .. i .. "-" .. EU, t = W.now }
			W.As(n, R.LeaveOut, "Missing" .. i, "offline")
		end
		n.c.Builds = { Quarantined = function(name) return ns.ShortName(name) == "Quarantined" end }
		n.c.rdb.guilds["Olympus Quarantined"] = { guild = "Olympus Quarantined", reporterFull = "Quarantined-" .. EU, t = W.now }
		Saw(W, n, "Quarantined-" .. EU, "Olympus Quarantined")
		Saw(W, n, peer.c.me, peer.guild)
		W.Advance(5, 1)
		eq(W.As(n, F.IsElected, peer.c.me), true, "an offline reporter's guild can supply a reachable native alternate")
		eq(#W.Sent(n, "RE~1~P"), 0, "left-out and quarantined reporters are not probed")
		eq(#W.Sent(n, "RE~", "Quarantined"), 0)
		peer.c.QuietPresence = function() return true end
		W.As(n, R.Reset)
		Saw(W, n, peer.c.me, peer.guild)
		W.Advance(R.PING_WAIT + 10, 1)
		eq(W.As(n, F.IsElected, peer.c.me), false, "native recovery still requires a non-quiet peer's answer")
	end)
end)
test("cold provisional rendezvous recovery: historical rows retain their existing order and are not deduplicated by guild metadata", function()
	World(function(W)
		local n = Cold(W, "Elector", "Olympus Oak", true)
		local F = n.c.RelayFallback
		for _, name in ipairs({ "Recent First", "Recent Second" }) do
			n.c.rdb.guilds[name] = { guild = "Olympus Same", reporterFull = name .. "-" .. EU, t = W.now }
		end
		Saw(W, n, "Native-" .. EU, "Olympus Native")
		local candidates = W.As(n, F.Candidates)
		local first = { candidates[1], candidates[2] }; table.sort(first)
		eq(table.concat(first, ","), "Recent First,Recent Second", "historical candidates retain precedence without a positive native answer")
	end)
end)
test("cold provisional heartbeat recovery: a renewed native route survives discovery expiry and expires without another answer", function()
	World(function(W)
		local n = Cold(W, "Elector", "Olympus Oak", true)
		local peer = Cold(W, "Reachable", "Olympus Birch")
		local F, R = n.c.RelayFallback, n.c.Relay
		Saw(W, n, peer.c.me, peer.guild)
		W.Advance(1)
		eq(W.As(n, F.IsElected, peer.c.me), true)
		-- Keep the peer serving until the next normal ping, without another Who
		-- or party observation. The heartbeat traverses both real addon handlers.
		W.Advance(R.DEAD_FOR / 2, 10)
		W.As(n, n.c.Comm.Whisper, peer.name, "RL~P~RR~" .. n.guild, "heartbeat registration", true)
		W.Flush()
		W.Advance(R.DEAD_FOR / 2, 10)
		W.As(n, n.c.Comm.Whisper, peer.name, "RL~P~RP~", "heartbeat ping", true)
		W.Flush()
		local answered = W.now
		eq(R.AnsweredAt(peer.c.me), answered, "the native route's actual ping reply renewed its lease")
		W.Advance(F.NATIVE_FOR - R.DEAD_FOR + 65, 5)
		eq(W.As(n, F.IsElected, peer.c.me), true, "a fresh heartbeat survives the original native observation and yes")
		eq(#W.Sent(n, "RE~2~P", peer.name), 1, "a still-answered route needs no new discovery probe")
		W.connected = function(from, to) return from ~= peer and to ~= peer end
		W.Advance(R.VERIFIED_FOR - (W.now - answered) + 65, 5)
		eq(W.As(n, F.IsElected, peer.c.me), false, "no later answer cannot retain the route indefinitely")
		eq(#W.Sent(n, "RE~2~P", peer.name), 1, "an expired sighting cannot restart native discovery")
	end)
end)
test("cold provisional heartbeat recovery: namesakes, old or missing versions, quarantine and negative leases cannot renew native discovery", function()
	for _, case in ipairs({
		{ realm = "CAMWOWEU2Realm1PvP", version = "1.6.6" },
		{ realm = "CAMWOWEU1Realm1RP", version = "1.6.6" },
		{ realm = "CAMWOWUS1Realm1PvP", version = "1.6.6" },
		{ realm = EU, version = "1.6.5" }, { realm = EU, version = "" },
		{ realm = EU, version = "modified" }, { realm = EU, version = "1.6.6", quarantined = true },
		{ realm = EU, version = "1.6.6", refused = true },
	}) do
		World(function(W)
			local n = Cold(W, "Elector", "Olympus Oak", true)
			local peer = Cold(W, "Reachable", "Olympus Birch")
			local F, R = n.c.RelayFallback, n.c.Relay
			Saw(W, n, peer.c.me, peer.guild)
			W.Advance(1)
			eq(W.As(n, F.IsElected, peer.c.me), true)
			W.Advance(R.DEAD_FOR, 10)
			if case.refused then W.As(n, n.deliver, "WHISPER", peer.c.me, "RE~1~N") end
			if case.quarantined then
				n.c.Builds = { Quarantined = function(name) return ns.ShortName(name) == peer.name end,
					Heard = function() end, Passes = function() return false end }
			end
			W.As(n, n.deliver, "WHISPER", peer.name .. "-" .. case.realm, "RY~" .. case.version)
			W.Advance(F.NATIVE_FOR - R.DEAD_FOR + 65, 5)
			eq(W.As(n, F.IsElected, peer.c.me), false, "no qualified compatible positive lease was renewed")
			W.As(n, n.deliver, "WHISPER", peer.c.me, "RY~1.6.6")
			eq(W.As(n, F.IsElected, peer.c.me), false, "a late heartbeat cannot revive expired native discovery")
		end)
	end
end)
test("cold provisional heartbeat recovery: a serving candidate that goes quiet leaves its native lease unrenewed", function()
	World(function(W)
		local n = Cold(W, "Elector", "Olympus Oak", true)
		local peer = Cold(W, "Reachable", "Olympus Birch")
		local F, R = n.c.RelayFallback, n.c.Relay
		Saw(W, n, peer.c.me, peer.guild)
		W.Advance(1)
		W.Advance(R.DEAD_FOR / 2, 10)
		W.As(n, n.c.Comm.Whisper, peer.name, "RL~P~RR~" .. n.guild, "quiet heartbeat registration", true)
		W.Flush()
		W.Advance(R.DEAD_FOR / 2, 10)
		peer.c.QuietPresence = function() return true end
		W.As(n, n.c.Comm.Whisper, peer.name, "RL~P~RP~", "quiet heartbeat ping", true)
		W.Flush()
		eq(#W.Sent(peer, "RY~", n.name), 0, "a quiet serving candidate sends no ping acknowledgement")
		peer.c.QuietPresence = function() return false end
		W.As(peer, peer.c.RelayFallback.HandleIn, "WHISPER", n.c.me, "RL~P~RP~")
		peer.c.QuietPresence = function() return true end
		W.Flush()
		eq(#W.Sent(peer, "RY~", n.name), 0, "quiet mode also cancels an acknowledgement still in the send queue")
		W.Advance(F.NATIVE_FOR - R.DEAD_FOR + 65, 5)
		eq(W.As(n, F.IsElected, peer.c.me), false, "quiet presence does not retain the discovery lease")
	end)
end)
test("cold provisional: two guilds discover seats without saved routes and two independent snapshots count a report", function()
	World(function(W)
		local a = Cold(W, "Amber", "Olympus Amber", true)
		local b = Cold(W, "Birch", "Olympus Birch", true)
		local other = Cold(W, "Sprout", b.guild)
		local writer = Cold(W, "Writer", "Olympus Pine", true)
		local reader = Cold(W, "Reader", b.guild, true)
		for _, n in ipairs(W.nodes) do
			Saw(W, n, a.c.me, a.guild)
			Saw(W, n, b.c.me, b.guild)
			W.As(n, n.c.RelayFallback.Want)
		end
		W.As(b, b.deliver, "GUILD", other.c.me, "H1~1.6.6~" .. EU)
		W.Advance(2, 1)
		for _, n in ipairs({ writer, reader }) do
			eq(n.c.RelayFallback.IsElected(a.c.me), true, "first reachable guild")
			eq(n.c.RelayFallback.IsElected(b.c.me), true, "second reachable guild")
			eq(n.c.Relay.IsSignedRelay(a.c.me), false)
		end
		W.As(reader, reader.c.Relay.Register, true)
		W.Flush()
		local report = CensusReport(W, writer.guild, 60)
		report.from = EU
		W.As(writer, writer.c.Comm.Broadcast, report)
		W.Flush()
		for _, holder in ipairs({a, b}) do
			eq(holder.c.rdb.guilds[writer.guild] and holder.c.rdb.guilds[writer.guild].total, 60, "each route took the native report")
		end
		W.As(a, a.c.Data.SendGlobalCensus)
		W.Flush()
		local copies = W.Sent(b, "RO~P~" .. a.c.me .. "~CG~", reader.name)
		assert(#copies > 0, "the receiver actually received the first origin by another elected relay")
		W.As(reader, reader.deliver, "WHISPER", a.c.me, copies[1].msg)
		eq(reader.c.Data.GlobalWitnesses(writer.guild), nil, "the same origin through a second elected path remains one witness")
		W.As(b, b.c.Data.SendGlobalCensus)
		W.Flush()
		eq(reader.c.Data.GlobalWitnesses(writer.guild), 2, "two originating member snapshots agree")
		eq(#W.channel, 0)
	end)
end)
test("cold provisional: native guild hellos identify one seat per guild; foreign scope and unrelated guilds are excluded", function()
	World(function(W)
		local n = Cold(W, "Elector", "Olympus Oak", true)
		local peers = {Cold(W, "Amber", n.guild), Cold(W, "Birch", n.guild)}
		for _, peer in ipairs(peers) do
			W.As(n, n.deliver, "GUILD", peer.c.me, "H1~1.6.6~" .. EU)
		end
		for _, realm in ipairs({"CAMWOWUS1Realm1PvP", "CAMWOWEU1Realm1RP", "Unknown"}) do
			Saw(W, n, "Outside-" .. realm, "Olympus Away")
		end
		Saw(W, n, "Unknownplayer-" .. EU, "Unrelated")
		W.Advance(1)
		local elected = W.As(n, n.c.RelayFallback.Elected)
		eq(#elected, 1, "one guild, one native seat")
		eq(n.c.Relay.IsSignedRelay(elected[1]), false)
		eq(#W.Sent(n, "RE~", "Outside"), 0)
		eq(#W.Sent(n, "RE~", "Unknownplayer"), 0)
		n.c.realm, n.c.me = "?", n.name
		W.As(n, n.c.Comm.RealmChanged)
		eq(#W.As(n, n.c.RelayFallback.Candidates), 0, "unknown realm does not reuse native seats")
		Saw(W, n, peers[1].c.me, n.guild)
		eq(#W.As(n, n.c.RelayFallback.Candidates), 0)
	end)
end)

test("cold provisional: an unavailable guild representative rotates, partitions rejoin, observations expire", function()
	World(function(W)
		local n = Cold(W, "Elector", "Olympus Oak", true)
		local first = Cold(W, "Amber", "Olympus Birch")
		local alt = Cold(W, "Birch", first.guild)
		for _, peer in ipairs({first, alt}) do Saw(W, n, peer.c.me, peer.guild) end
		local candidates = W.As(n, n.c.RelayFallback.Candidates)
		local top = candidates[1] == n.name and candidates[2] or candidates[1]
		local other = top == first.name and alt or first
		W.connected = function(a, b) return a.name ~= top and b.name ~= top end
		W.Advance(1)
		eq(#W.Sent(n, "RE~2~P", top), 1)
		eq(n.c.RelayFallback.IsElected(top), false, "a native sighting alone cannot elect")
		W.Advance(n.c.Relay.PING_WAIT + 2, 1)
		eq(n.c.RelayFallback.IsElected(other.c.me), true, "the next member of that guild is reachable")
		eq(n.c.RelayFallback.IsElected(top), false)
		W.connected = nil
		W.Advance(n.c.Relay.DEAD_FOR, 10)
		Saw(W, n, first.c.me, first.guild)
		Saw(W, n, alt.c.me, alt.guild)
		W.Advance(65, 5)
		eq(n.c.RelayFallback.IsElected(top), true, "the returning candidate answers a fresh probe")
		eq(n.c.RelayFallback.IsElected(other.c.me), false, "the guild still occupies one seat")
		W.Advance(n.c.RelayFallback.NATIVE_FOR + 70, 30)
		eq(#W.As(n, n.c.RelayFallback.Candidates), 0, "expired sightings no longer supply candidates")
	end)
end)

test("cold provisional: busy queue and a throttled send cannot mark a reachable peer offline; scope change cancels queued asks", function()
	World(function(W)
		local n = Cold(W, "Elector", "Olympus Oak", true)
		local peer = Cold(W, "Amber", "Olympus Birch")
		local F, C = n.c.RelayFallback, n.c.Comm
		Saw(W, n, peer.c.me, peer.guild)
		for i = 1, C.MAX_QUEUE do W.As(n, C.Whisper, "Busy", "X1~busy" .. i, nil, true) end
		eq(C.QueueRoom(true), 0)
		W.As(n, F.Want)
		local asked = W.As(n, F.Stats).pinged
		for _ = 1, 8 do W.As(n, F.Want) end
		eq(W.As(n, F.Stats).pinged, asked, "backpressure does not spin")
		W.Flush()
		local send = n.chat.SendAddonMessage
		local endThrottle = W.now + n.c.Relay.PING_WAIT + 3
		n.chat.SendAddonMessage = function(prefix, msg, ...)
			if msg == "RE~2~P" and W.now < endThrottle then return 3 end
			return send(prefix, msg, ...)
		end
		W.Advance(n.c.Relay.PING_WAIT + 2, 1)
		eq(W.As(n, F.Stats).none, 0, "no reply timer runs while the wire is throttled")
		W.Advance(40, 1)
		eq(W.As(n, F.IsElected, peer.c.me), true)
		eq(#W.Sent(n, "RE~2~P", peer.name), 1)
		W.As(n, n.c.Relay.Reset)
		Saw(W, n, peer.c.me, peer.guild)
		W.As(n, F.Want)
		n.c.realm, n.c.me = "CAMWOWUS1Realm1PvP", "Elector-CAMWOWUS1Realm1PvP"
		W.As(n, C.RealmChanged)
		W.Flush()
		W.Advance(n.c.Relay.PING_WAIT + 10, 1)
		eq(#W.Sent(n, "RE~2~P", peer.name), 1, "an old scope's pending whisper was cancelled")
		eq(W.As(n, F.Stats).none, 0)
		eq(#W.As(n, F.Candidates), 0)
	end)
end)

test("cold provisional: a silent official relay is swept; native offline replies have a bounded probe budget", function()
	World(function(W)
		local n = Cold(W, "Elector", "Olympus Oak", true)
		local F, R = n.c.RelayFallback, n.c.Relay
		n.c.rdb.council = { names = { dormant = "Dormant-" .. EU }, realm = n.c.group }
		for i = 1, 36 do Saw(W, n, "Absent" .. i .. "-" .. EU, "Olympus Away " .. i) end
		local original, attempts = n.chat.SendAddonMessage, {}
		n.chat.SendAddonMessage = function(prefix, msg, dist, target)
			if msg == "RE~2~P" then attempts[#attempts + 1] = target; return 12 end
			return original(prefix, msg, dist, target)
		end
		W.Advance(1)
		eq(#attempts, 0, "official relay gets its normal chance first")
		eq(#W.Sent(n, "RL~P~RP~", "Dormant"), 1)
		W.Advance(R.PING_WAIT + 30, 1)
		eq(#attempts, F.NATIVE_ASKS, "a server-offline reply rotates candidates within the minute's budget")
		local seen = {}
		for _, target in ipairs(attempts) do assert(not seen[target]); seen[target] = true end
		W.Advance(65, 5)
		assert(#attempts > F.NATIVE_ASKS and #attempts <= F.NATIVE_ASKS * 2, "next minute makes bounded progress")
		eq(#W.channel, 0)
	end)
end)

test("cold provisional: two guilds in a native party elect each other with no Who search, saved list or report", function()
	World(function(W)
		local a = Cold(W, "Amber", "Olympus Amber", true)
		local b = Cold(W, "Birch", "Olympus Birch", true)
		for _, n in ipairs({ a, b }) do
			local peer = n == a and b or a
			n.groupCount = 2
			n.units = { party1 = { name = peer.c.me, guild = peer.guild, faction = "Alliance" } }
		end
		W.Advance(2, 1)
		for _, n in ipairs({ a, b }) do
			local peer = n == a and b or a
			eq(W.As(n, n.c.RelayFallback.IsElected, peer.c.me), true)
			eq(#W.As(n, n.c.RelayFallback.Elected), 2)
			eq(#W.Sent(n, "RE~2~P", peer.name), 1)
			eq(n.c.Relay.IsSignedRelay(peer.c.me), false)
		end
		eq(#W.channel, 0)
	end)
end)

test("cold provisional: a native raid excludes unqualified scope, opposing faction and unrelated guilds", function()
	World(function(W)
		local n = Cold(W, "Amber", "Olympus Amber", true)
		local b = Cold(W, "Birch", "Olympus Birch", false, "CAMWOWEU2Realm1PvP")
		n.groupCount, n.raid = 7, true
		n.units = {
			raid1 = { name = n.c.me, guild = n.guild, faction = "Alliance" },
			raid2 = { name = b.c.me, guild = b.guild, faction = "Alliance" },
			raid3 = { name = "West-CAMWOWUS1Realm1PvP", guild = "Olympus West", faction = "Alliance" },
			raid4 = { name = "Else-CAMWOWEU1Realm1PvE", guild = "Olympus Else", faction = "Alliance" },
			raid5 = { name = "Horde-" .. EU, guild = "Olympus Horde", faction = "Horde" },
			raid6 = { name = "Empty-" .. EU, guild = "", faction = "Alliance" },
			raid7 = { name = "Unknown-Unclassified", guild = "Olympus Unknown", faction = "Alliance" },
		}
		W.Advance(1)
		eq(#W.Sent(n, "RE~2~P"), 1, "only the compatible federation peer received a probe")
		eq(W.Sent(n, "RE~2~P", b.name)[1].target, b.c.me, "the other sub-realm receives its qualified whisper")
		eq(W.As(n, n.c.RelayFallback.IsElected, b.c.me), true)
		eq(W.As(n, n.c.RelayFallback.IsElected, b.name .. "-" .. EU), false, "namesake on our raw realm did not answer")
	end)
end)

test("cold provisional privacy: a quiet candidate, including an official relay, gives no answer to a native probe", function()
	for _, official in ipairs({ false, true }) do
		World(function(W)
			local e = Cold(W, "Elector", "Olympus Oak", true)
			local p = Cold(W, "Amber", "Olympus Birch")
			if official then p.c.rdb.council.names.amber = p.c.me end
			p.c.QuietPresence = function() return true end
			Saw(W, e, p.c.me, p.guild)
			W.As(e, e.c.RelayFallback.Want)
			W.Flush()
			eq(#W.Sent(e, "RE~2~P", p.name), 1)
			eq(#W.Sent(p, "RE~", e.name), 0, "an unanswered native probe reveals nothing")
			eq(p.c.RelayFallback.Serving(), false)
			eq(W.As(e, e.c.RelayFallback.IsElected, p.c.me), false)
		end)
	end
end)

test("cold provisional privacy: quiet mode begun after queuing a yes or no suppresses the reply at send time", function()
	for _, official in ipairs({ false, true }) do
		World(function(W)
			local e = Cold(W, "Elector", "Olympus Oak", true)
			local p = Cold(W, "Amber", "Olympus Birch")
			if official then p.c.rdb.council.names.amber = p.c.me end
			local quiet, deliver = false, p.deliver
			p.c.QuietPresence = function() return quiet end
			p.deliver = function(dist, sender, msg)
				deliver(dist, sender, msg)
				if msg == "RE~2~P" then quiet = true end
			end
			Saw(W, e, p.c.me, p.guild)
			W.As(e, e.c.RelayFallback.Want)
			W.Flush()
			local stats = W.As(p, p.c.RelayFallback.Stats)
			eq(official and stats.refusedAsks or stats.said, 1, "processed while visible")
			eq(#W.Sent(p, "RE~", e.name), 0, "the already-queued answer stayed local")
			eq(W.As(e, e.c.RelayFallback.IsElected, p.c.me), false)
		end)
	end
end)

test("cold provisional budget: a local send failure refunds the current window's last native probe", function()
	World(function(W)
		local e = Cold(W, "Elector", "Olympus Oak", true)
		local p = Cold(W, "Amber", "Olympus Birch")
		local F, calls, send = e.c.RelayFallback, 0, e.chat.SendAddonMessage
		F.NATIVE_ASKS = 1
		e.chat.SendAddonMessage = function(prefix, msg, ...)
			if msg == "RE~2~P" then
				calls = calls + 1
				if calls == 1 then return false end
			end
			return send(prefix, msg, ...)
		end
		Saw(W, e, p.c.me, p.guild)
		W.As(e, F.Want)
		W.Flush()
		eq(calls, 1, "the admitted job reached the local API")
		eq(#W.Sent(e, "RE~2~P"), 0)
		W.Advance(F.TICK - 1, 1)
		eq(calls, 1, "normal local retry delay")
		W.Advance(2, 1)
		eq(calls, 2, "retries before the next minute")
		eq(#W.Sent(e, "RE~2~P", p.name), 1)
		eq(W.As(e, F.IsElected, p.c.me), true)
	end)
end)

test("cold provisional budget: a gamepad offline candidate leaves its seat available until native presence", function()
	GamepadStyle(true)
	World(function(W)
		local e = Cold(W, "Elector", "Olympus Oak", true)
		local p = Cold(W, "Amber", "Olympus Birch")
		local F, send = e.c.RelayFallback, e.chat.SendAddonMessage
		F.NATIVE_ASKS = 1
		e.chat.SendAddonMessage = function(prefix, msg, ...)
			if msg == "QS~1" then return 12 end
			return send(prefix, msg, ...)
		end
		W.As(e, e.c.Comm.Whisper, p.name, "QS~1")
		W.Flush()
		Saw(W, e, p.c.me, p.guild)
		W.As(e, F.Want)
		W.Flush()
		eq(#W.Sent(e, "RE~2~P", p.name), 0, "no native probe during the recent offline refusal")
		for _, name in ipairs((W.As(e, F.Candidates))) do
			eq(name == p.name, false, "a known offline recipient cannot reserve the only probe")
		end
		eq(W.As(e, e.c.Comm.WhisperOffline, p.name), true)
		W.As(e, e.deliver, "WHISPER", p.name, "QS~1")
		eq(W.As(e, e.c.Comm.WhisperOffline, p.name), false, "the native sender is reachable again")
		W.Advance(F.TICK + 1, 1)
		eq(#W.Sent(e, "RE~2~P", p.name), 1, "native presence permits a real attempt before the minute ends")
		eq(W.As(e, F.IsElected, p.c.me), true)
	end)
end)

test("cold provisional budget: a gamepad offline candidate cannot starve a healthy peer", function()
	GamepadStyle(true)
	World(function(W)
		local e = Cold(W, "Elector", "Olympus Oak", true)
		local a = Cold(W, "Amber", "Olympus Birch")
		local b = Cold(W, "Birch", "Olympus Elm")
		local F, send = e.c.RelayFallback, e.chat.SendAddonMessage
		F.NATIVE_ASKS = 1
		Saw(W, e, a.c.me, a.guild)
		Saw(W, e, b.c.me, b.guild)
		local candidates = {}
		for _, name in ipairs((W.As(e, F.Candidates))) do
			if ns.ShortName(name) ~= ns.ShortName(e.c.me) then candidates[#candidates + 1] = name end
		end
		eq(#candidates, 2)
		local offline, healthy = candidates[1], candidates[2]
		e.chat.SendAddonMessage = function(prefix, msg, ...)
			if msg == "QS~1" then return 12 end
			return send(prefix, msg, ...)
		end
		W.As(e, e.c.Comm.Whisper, offline, "QS~1")
		W.Flush()
		W.As(e, F.Want)
		W.Flush()
		eq(#W.Sent(e, "RE~2~P", offline), 0)
		eq(#W.Sent(e, "RE~2~P", healthy), 1, "the healthy peer uses the first probe immediately")
		eq(W.As(e, F.IsElected, healthy), true)
	end)
end)

test("cold provisional budget: a delayed failure from last minute cannot refund a new minute's probe", function()
	World(function(W)
		local e = Cold(W, "Elector", "Olympus Oak", true)
		local old = Cold(W, "Amber", "Olympus Birch")
		local nextPeer = Cold(W, "Birch", "Olympus Elm")
		local F, send = e.c.RelayFallback, e.chat.SendAddonMessage
		F.NATIVE_ASKS = 1
		Saw(W, e, old.c.me, old.guild)
		W.As(e, F.Want)
		W.now = W.now + 61 -- The pump has not run yet. A new window starts with the first job still queued.
		for _, node in ipairs(W.nodes) do node.c.clock = W.now end
		Saw(W, e, nextPeer.c.me, nextPeer.guild)
		W.As(e, F.Want)
		local failures = 0
		e.chat.SendAddonMessage = function(prefix, msg, dist, target)
			if msg == "RE~2~P" and target == old.name and failures == 0 then failures = 1; return false end
			return send(prefix, msg, dist, target)
		end
		W.Flush()
		eq(failures, 1)
		eq(#W.Sent(e, "RE~2~P", nextPeer.name), 1)
		W.Advance(F.TICK + 1, 1)
		eq(#W.Sent(e, "RE~2~P", old.name), 0, "the new window is still spent")
	end)
end)

-- The other client's fallback module is the unmodified 1.6.5 release (765258a4).
test("cold provisional mixed versions: a Who or party sighting cannot reveal an old quiet client", function()
	for _, source in ipairs({ "Who", "party" }) do
		World(function(W)
			local e = Cold(W, "Elector", "Olympus Oak", true)
			local old = W.Node("Amber", "Olympus Birch", { realm = EU, oldFallback = true })
			old.c.QuietPresence = function() return true end
			if source == "Who" then Saw(W, e, old.c.me, old.guild)
			else
				e.groupCount = 2
				e.units = { party1 = { name = old.c.me, guild = old.guild, faction = "Alliance" } }
			end
			W.Advance(1)
			eq(#W.Sent(old, "", e.name), 0, source .. ": the old quiet client sent no reply")
			eq(#W.Sent(e, "RE~2~P", old.name), 1, "the native sighting really was probed")
			W.Advance(e.c.Relay.PING_WAIT + 5, 1)
			eq(#W.Sent(e, "RE~1~P", old.name), 0, "silence cannot downgrade discovery to the old question")
			eq(W.As(e, e.c.RelayFallback.IsElected, old.c.me), false)
		end)
	end
end)

test("cold provisional mixed versions: an old visible client on the saved list or in a recent report still answers", function()
	for _, source in ipairs({ "list", "report" }) do
		World(function(W)
			local e = Cold(W, "Elector", "Olympus Oak", true)
			local old = W.Node("Amber", "Olympus Birch", { realm = EU, oldFallback = true })
			old.c.QuietPresence = function() return false end
			Saw(W, e, old.c.me, old.guild)
			if source == "list" then e.c.rdb.relayCandidates = { made = W.now, names = { old.name } }
			else e.c.rdb.guilds[old.guild] = { t = W.now, reporterFull = old.c.me } end
			W.Advance(1)
			eq(#W.Sent(e, "RE~1~P", old.name), 1, source .. " uses the compatible question")
			eq(#W.Sent(old, "RE~1~Y", e.name), 1, "the real 1.6.5 client answered")
			eq(W.As(e, e.c.RelayFallback.IsElected, old.c.me), true)
		end)
	end
end)

test("cold provisional mixed versions: an old client that goes quiet after its native guild hello stays silent", function()
	World(function(W)
		local e = Cold(W, "Elector", "Olympus Oak", true)
		local old = W.Node("Amber", e.guild, { realm = EU, oldFallback = true })
		local quiet = false
		old.c.QuietPresence = function() return quiet end
		W.As(old, old.c.Comm.Hello, true)
		W.Flush()
		eq(#W.Sent(old, "H1~"), 1, "the visible client really announced itself")
		quiet = true
		W.Advance(1)
		eq(#W.Sent(old, "", e.name), 0, "a retained hello must not elicit a refusal from the old quiet client")
		eq(#W.Sent(e, "RE~2~P", old.name), 1)
		eq(#W.Sent(e, "RE~1~P", old.name), 0)
		eq(W.As(e, e.c.RelayFallback.IsElected, old.c.me), false)
	end)
end)


-- 1.6.8: offline filtering must happen before a bounded shortlist is filled, not
-- only after it. These refusals come from the real Comm transport, not a stubbed
-- availability answer; the peer's election uses the real fallback handlers.
test("1.6.8 offline shortlist: held historical candidates cannot hide a healthy native route beyond the cap", function()
	GamepadStyle(true)
	World(function(W)
		local e = Cold(W, "Elector", "Olympus Oak", true)
		local p = Cold(W, "Reachable", "Olympus Birch")
		local F = e.c.RelayFallback
		for i = 1, F.RENDEZVOUS_TOP do
			local guild = "Olympus Missing " .. i
			e.c.rdb.guilds[guild] = { guild = guild, reporterFull = "Missing" .. i .. "-" .. EU, t = W.now }
		end
		Saw(W, e, p.c.me, p.guild)
		eq(#W.As(e, F.Candidates), F.RENDEZVOUS_TOP)
		local send = e.chat.SendAddonMessage
		e.chat.SendAddonMessage = function(prefix, msg, ...)
			if msg == "QS~1" then return 12 end
			return send(prefix, msg, ...)
		end
		for i = 1, F.RENDEZVOUS_TOP do W.As(e, e.c.Comm.Whisper, "Missing" .. i, "QS~1") end
		W.Flush()
		for i = 1, F.RENDEZVOUS_TOP do eq(W.As(e, e.c.Comm.WhisperOffline, "Missing" .. i), true) end
		W.As(e, F.Want)
		W.Advance(65, 1)
		eq(#W.Sent(e, "RE~2~P", p.name), 1, "held historical names leave recovery capacity")
		eq(W.As(e, F.IsElected, p.c.me), true)
		assert(#W.As(e, F.Candidates) <= F.RENDEZVOUS_TOP)
	end)
end)

test("1.6.8 offline shortlist: a held native representative cannot suppress a healthy guildmate", function()
	GamepadStyle(true)
	World(function(W)
		local e = Cold(W, "Elector", "Olympus Oak", true)
		local a = Cold(W, "Amber", "Olympus Birch")
		local b = Cold(W, "Birch", a.guild)
		local F, chosen = e.c.RelayFallback
		Saw(W, e, a.c.me, a.guild); Saw(W, e, b.c.me, b.guild)
		for _, name in ipairs((W.As(e, F.Candidates))) do
			if ns.ShortName(name) ~= e.name then chosen = ns.ShortName(name) end
		end
		assert(chosen == a.name or chosen == b.name, "one actual representative of their guild")
		local healthy = chosen == a.name and b or a
		local send = e.chat.SendAddonMessage
		e.chat.SendAddonMessage = function(prefix, msg, ...)
			if msg == "QS~1" then return 12 end
			return send(prefix, msg, ...)
		end
		W.As(e, e.c.Comm.Whisper, chosen, "QS~1"); W.Flush()
		W.As(e, F.Want); W.Advance(65, 1)
		eq(#W.Sent(e, "RE~2~P", healthy.name), 1, "availability is checked before best-per-guild selection")
		eq(W.As(e, F.IsElected, healthy.c.me), true)
	end)
end)

test("1.6.8 offline shortlist: native presence immediately restores a candidate excluded from a nonempty cache", function()
	GamepadStyle(true)
	World(function(W)
		local e = Cold(W, "Elector", "Olympus Oak", true)
		local a = Cold(W, "Amber", "Olympus Birch")
		local b = Cold(W, "Birch", "Olympus Elm")
		local F, send = e.c.RelayFallback, e.chat.SendAddonMessage
		e.chat.SendAddonMessage = function(prefix, msg, ...)
			if msg == "QS~1" then return 12 end
			return send(prefix, msg, ...)
		end
		W.As(e, e.c.Comm.Whisper, a.name, "QS~1"); W.Flush()
		Saw(W, e, a.c.me, a.guild); Saw(W, e, b.c.me, b.guild)
		local before = W.As(e, F.Candidates)
		assert(#before > 0, "other candidates keep the cache nonempty")
		for _, name in ipairs(before) do eq(ns.ShortName(name) == a.name, false) end
		W.As(e, e.deliver, "WHISPER", a.name, "QS~1")
		eq(W.As(e, e.c.Comm.WhisperOffline, a.name), false)
		local found = false
		for _, name in ipairs((W.As(e, F.Candidates))) do if ns.ShortName(name) == a.name then found = true end end
		eq(found, true, "native recovery does not wait for the minute-long candidate cache")
	end)
end)

end
