-- The server stamps the immediate sender. Legacy forwarded origins remain useful
-- for ordinary traffic, but an unsigned reporter cannot lend another name's roles.
local ns, test, eq, H = ...
local KING, AUTHOR = "Crown Bearer-Realm", "Quill Penwright-Realm"
local MEMBER, OTHER, RELAY = "Plain Member-Realm", "Other Member-Realm", "Max Ran-Realm"
local TARGET = "New Helper-Realm"

local function World(fn)
	local saved = { GetChannelName, ns.IsMember, GetGuildInfo, IsInGuild, C_ChatInfo }
	local dialogs = StaticPopupDialogs
	local ok, err = pcall(function()
		-- King, Workshop and Moderation register closures for this simulated client.
		StaticPopupDialogs = {}
		GetChannelName = function() return 0 end
		ns.IsMember = function() return true end
		IsInGuild = function() return true end
		GetGuildInfo = function() return "Olympus II", "Member", 3 end
		fn()
	end)
	StaticPopupDialogs = dialogs
	GetChannelName, ns.IsMember, GetGuildInfo, IsInGuild, C_ChatInfo = unpack(saved, 1, 5)
	if not ok then error(err, 0) end
end
local function Client()
	local c, deliver, sent, heard = H.RelayWorld("Late Listener-Realm", "Olympus II")
	c.db, c.rdb.guilds, c.rdb.seen = { blocked = {} }, {}, {}
	c.KingCharacter = function() return ns.ShortName(KING) end
	c.IsKingCharacter = function(name) return ns.FullName(name) == KING end
	c.IsAuthorName = function(name) return ns.FullName(name) == AUTHOR end
	c.Fire = function() end
	assert(loadfile(H.addon .. "King.lua"))("Olympus", c)
	return c, deliver, sent, heard
end
local function Guild(c, deliver, native, origin, body, flag)
	for _, part in ipairs(c.Relay.Envelope("RG", "RG~" .. (flag or "P") .. "~" .. origin .. "~" .. body)) do
		deliver("GUILD", native, part)
	end
end
local function Hands() return "T1~H~1~Olympus~" .. TARGET end
local function Count(t) local n = 0 for _ in pairs(t or {}) do n = n + 1 end return n end
local function Data(c)
	c.group, c.faction = "ForeverPvE", "Alliance"
	c.Church = { IsLedgerRelay = c.Relay.IsSignedRelay }
	local init, on = {}, c.On
	c.On = function(event, f) if event == "INIT" then init[#init + 1] = f else on(event, f) end end
	assert(loadfile(H.addon .. "Data.lua"))("Olympus", c)
	c.On = on
	for _, f in ipairs(init) do f() end
end

test("origin provenance: a simulated login leaves the player's dialog callbacks in place, even when interrupted", function()
	local dialogs = StaticPopupDialogs
	local hand, summon, help = dialogs.OLYMPUS_KING_HAND, dialogs.OLYMPUS_KING_SUMMON, dialogs.OLYMPUS_COUNCIL_ASK
	for _, interrupted in ipairs({ false, true }) do
		local ok, err = pcall(World, function()
			local c = Client()
			assert(loadfile(H.addon .. "Workshop.lua"))("Olympus", c)
			assert(StaticPopupDialogs.OLYMPUS_KING_HAND ~= hand)
			assert(StaticPopupDialogs.OLYMPUS_COUNCIL_ASK ~= help)
			if interrupted then error("interrupted login", 0) end
		end)
		eq(ok, not interrupted)
		if interrupted then eq(err, "interrupted login") end
		eq(StaticPopupDialogs, dialogs)
		eq(dialogs.OLYMPUS_KING_HAND, hand)
		eq(dialogs.OLYMPUS_KING_SUMMON, summon)
		eq(dialogs.OLYMPUS_COUNCIL_ASK, help)
	end
end)

test("origin provenance: unsigned guild forwarding cannot create persistent King's Hands, whole or chunked", function()
	World(function()
		for _, chunked in ipairs({ false, true }) do
			local c, deliver = Client()
			local word = Hands() .. (",Extra Helper-Realm"):rep(20)
			local pieces = chunked and c.Codec.Chunk(word, "grant") or { word }
			if chunked then assert(#pieces > 1) end
			for _, piece in ipairs(pieces) do Guild(c, deliver, MEMBER, KING, piece, "L") end
			eq(c.King.IsHandName(TARGET), false)
			eq(c.rdb.handsHeard, nil, "no new authority survives a reload")
		end
	end)
end)

test("origin provenance: native King and signed guild/whisper relay can still grant Hands", function()
	World(function()
		for _, via in ipairs({ KING, RELAY }) do
			local c, deliver = Client()
			Guild(c, deliver, via, KING, Hands())
			eq(c.King.IsHandName(TARGET), true)
		end
		local c, deliver = Client()
		deliver("WHISPER", RELAY, "RM~P~" .. KING .. "~" .. Hands())
		eq(c.King.IsHandName(TARGET), true)
	end)
end)

test("origin provenance: ordinary logged chat retains its delegated origin and existing hop semantics", function()
	World(function()
		local c, deliver, _, heard = Client()
		local proof, witness
		c.Comm.Handle("M1", function(dist, sender, text)
			heard[#heard + 1] = { sender = sender, text = text, logged = c.Comm.DeliveredLogged() }
			proof = c.Relay.OriginVouched and c.Relay.OriginVouched(sender)
			witness = c.Relay.WitnessOrigin and c.Relay.WitnessOrigin(sender)
			eq(c.Relay.HopTrusted(), true, "legacy G routing still functions")
		end)
		local word = "M1~A~Olympus II~1~~hello"
		Guild(c, deliver, MEMBER, OTHER, word, "L")
		eq(#heard, 1); eq(heard[1].sender, OTHER); eq(heard[1].text, word)
		eq(heard[1].logged, true); eq(proof, false); eq(witness, MEMBER)
	end)
end)

test("origin provenance: a common chat word arriving by ordinary and signed reporters remains one delivery", function()
	World(function()
		local c, deliver, _, heard = Client()
		local word = "M1~A~Olympus II~1~~hello"
		Guild(c, deliver, MEMBER, OTHER, word, "L")
		Guild(c, deliver, RELAY, OTHER, word, "L")
		eq(#heard, 1)
	end)
end)

test("origin provenance: linked native subrealms require the same character, family and explicit region", function()
	World(function()
		local c = Client()
		local cases = {
			{ "Same Player-CAMWOWUS1Realm2PvE", "Same Player-CAMWOWUS2Realm5PvE", true },
			{ "Same Player-CAMWOWEU1Realm2PvE", "Same Player-CAMWOWUS2Realm5PvE", false },
			{ "Same Player-CAMWOWUS1Realm2PvP", "Same Player-CAMWOWUS2Realm5PvE", false },
			{ "Same Player-Realm", "Same Player-CAMWOWUS2Realm5PvE", false },
			{ "Other Same Player-CAMWOWUS1Realm2PvE", "Same Player-CAMWOWUS2Realm5PvE", false },
		}
		local got
		c.Comm.Handle("X1", function(_, sender) got = c.Relay.OriginVouched and c.Relay.OriginVouched(sender) end)
		for i, row in ipairs(cases) do
			c.Relay.TakeVia("G", row[1], row[2], "X1~region" .. i)
			eq(got, row[3], row[1] .. " -> " .. row[2])
		end
	end)
end)

test("origin provenance: unvouched inner fragments cannot borrow the final trusted fragment's identity", function()
	World(function()
		local c, deliver = Client()
		local pieces = c.Codec.Chunk(Hands() .. (",Extra Helper-Realm"):rep(20), "mixed")
		assert(#pieces > 1)
		for i = 1, #pieces - 1 do Guild(c, deliver, MEMBER, KING, pieces[i]) end
		Guild(c, deliver, RELAY, KING, pieces[#pieces])
		eq(c.King.IsHandName(TARGET), false, "the trusted tail proves none of the unsigned prefix")
		for i = 1, #pieces - 1 do Guild(c, deliver, RELAY, KING, pieces[i]) end
		eq(c.King.IsHandName(TARGET), true, "unvouched dedupe cannot suppress the later genuine report")
	end)
end)

test("origin provenance: two unsigned native witnesses do not splice their inner fragment streams", function()
	World(function()
		local c, deliver, _, heard = Client()
		local pieces = c.Codec.Chunk("M1~" .. ("ordinary text "):rep(50), "twowitnesses")
		assert(#pieces > 1)
		for i, piece in ipairs(pieces) do Guild(c, deliver, i == #pieces and OTHER or MEMBER, AUTHOR, piece) end
		eq(#heard, 0)
		Guild(c, deliver, MEMBER, AUTHOR, pieces[#pieces])
		eq(#heard, 1, "the native witness's own complete ordinary report remains visible")
	end)
end)

test("origin provenance: a refusal or handler error leaves no authority context on the next dispatch", function()
	World(function()
		local c, deliver = Client()
		c.Comm.Handle("X1", function() error("deliberate dispatch error") end)
		Guild(c, deliver, MEMBER, KING, "X1~error")
		eq(c.Relay.Hop(), nil)
		Guild(c, deliver, MEMBER, KING, Hands())
		eq(c.King.IsHandName(TARGET), false)
		deliver("CHANNEL", KING, Hands())
		eq(c.King.IsHandName(TARGET), true)
	end)
end)

test("origin provenance: author presence and roll calls require a native origin or signed relay", function()
	World(function()
		local c, deliver = Client()
		local jobs = {}
		c.After = function(_, where, f) jobs[#jobs + 1] = { where = where, f = f } end
		assert(loadfile(H.addon .. "Workshop.lua"))("Olympus", c)
		c.Workshop.random = function() return 1 end
		c.Workshop.Answers = function() return true end
		Guild(c, deliver, MEMBER, AUTHOR, "V4~1.6.6~9.9.9", "L")
		Guild(c, deliver, MEMBER, AUTHOR, "V1~111~100", "L")
		eq(c.db.authorRelease, nil); eq(c.Workshop.AuthorOnline(), false); eq(#jobs, 0)
		Guild(c, deliver, RELAY, AUTHOR, "V4~1.6.6~9.9.9", "L")
		eq(c.db.authorRelease.v, "9.9.9"); eq(c.Workshop.AuthorOnline(), true)
		Guild(c, deliver, RELAY, AUTHOR, "V1~111~100", "L")
		local answers = 0 for _, job in ipairs(jobs) do if job.where == "roll call answer" then answers = answers + 1 end end
		eq(answers, 1)
	end)
end)

test("origin provenance: unsigned guild origins cannot issue moderation or timed exile", function()
	World(function()
		for _, timed in ipairs({ false, true }) do
			local c, deliver = Client()
			assert(loadfile(H.addon .. "Moderation.lua"))("Olympus", c)
			local word = timed and ("O2~1~100000~103600~Olympus Distant~" .. KING .. "~test")
				or ("O1~g~1~100000~Olympus Distant~" .. KING .. "~test")
			Guild(c, deliver, MEMBER, KING, word, "L")
			eq(c.Moderation.Guild("Olympus Distant"), nil)
			eq(c.Moderation.Stats().timed or 0, 0)
			Guild(c, deliver, RELAY, KING, word, "L")
			if timed then eq(c.Moderation.Stats().timed, 1) else assert(c.Moderation.Guild("Olympus Distant")) end
		end
	end)
end)

test("origin provenance: claimed trusted census origins remain ordinary native witnesses", function()
	World(function()
		local c, deliver = Client(); Data(c)
		local word = "CG~2~S~100000~ForeverPvE~Alliance~Olympus Distant,50,4,300,100000"
		Guild(c, deliver, MEMBER, AUTHOR, word)
		eq(Count(c.rdb.censusGlobal), 0, "a claimed author is not a trusted snapshot")
		eq(Count(c.rdb.censusWitness["olympus distant"]), 1)
		Guild(c, deliver, MEMBER, RELAY, word)
		eq(Count(c.rdb.censusWitness["olympus distant"]), 1, "changing the claimed origin creates no second witness")
		eq(Count(c.rdb.censusGlobal), 0)
		Guild(c, deliver, OTHER, AUTHOR, word)
		eq(Count(c.rdb.censusWitness["olympus distant"]), 2)
		eq(c.rdb.censusGlobal["olympus distant"].total, 50, "two actual native witnesses still corroborate")
	end)
end)

test("origin provenance: signed relay census authority is retained", function()
	World(function()
		local c, deliver = Client(); Data(c)
		Guild(c, deliver, RELAY, AUTHOR, "CG~2~S~100000~ForeverPvE~Alliance~Olympus Distant,50,4,300,100000")
		eq(c.rdb.censusGlobal["olympus distant"].total, 50)
		eq(Count(c.rdb.censusWitness), 0)
	end)
end)

test("origin provenance: provisional snapshots keep one originating observer across elected peer routes without gaining authority", function()
	World(function()
		local c = Client(); Data(c)
		local first, second = "Prov One-Realm", "Prov Two-Realm"
		local word = "CG~2~S~100000~ForeverPvE~Alliance~Olympus Distant,50,4,300,100000"
		local receive = c.Data.ReceiveGlobalCensus
		c.Comm.Handle("CG", function(dist, sender, text)
			eq(c.Relay.HopTrusted(), false, "a provisional path still grants no trusted authority")
			if sender ~= select(2, c.Relay.Hop()) then eq(c.Relay.OriginVouched(sender), false) end
			return receive(dist, sender, text)
		end)
		-- RelayFallback.HandleRO separately admits only elected/scoped snapshot origins.
		-- Here exercise the resulting real O context and census receiver directly.
		c.Relay.TakeVia("O", second, first, word)
		eq(Count(c.rdb.censusWitness["olympus distant"]), 1)
		eq(Count(c.rdb.censusGlobal), 0)
		c.Relay.TakeVia("O", first, first, word)
		eq(Count(c.rdb.censusWitness["olympus distant"]), 1, "another path is not another observer")
		eq(Count(c.rdb.censusGlobal), 0)
		c.Relay.TakeVia("O", second, second, word)
		eq(Count(c.rdb.censusWitness["olympus distant"]), 2)
		eq(c.rdb.censusGlobal["olympus distant"].total, 50, "two independent provisional observations still count")
	end)
end)

test("origin provenance: approximate census agreement is not an exact observation fingerprint", function()
	World(function()
		for field = 1, 4 do
			local c, deliver = Client(); Data(c)
			local values = { 50, 4, 300, 100000 }
			local base = "CG~2~S~100000~ForeverPvE~Alliance~Olympus Distant,50,4,300,100000"
			c.Relay.TakeVia("O", OTHER, OTHER, base)
			values[field] = values[field] + 1
			local changed = ("CG~2~S~100000~ForeverPvE~Alliance~Olympus Distant,%d,%d,%d,%d"):format(unpack(values))
			Guild(c, deliver, MEMBER, AUTHOR, changed)
			eq(Count(c.rdb.censusWitness["olympus distant"]), 2, "different field " .. field .. " is a separate ordinary assertion")
		end
	end)
end)

test("origin provenance: ordinary raw census rows display without multiplying leadership votes", function()
	World(function()
		local c, deliver = Client(); Data(c)
		local report = c.Codec.EncodeReport({ guild = "Olympus Distant", total = 50, online = 4, leader = "Local Leader", users = 1 })
		for i, origin in ipairs({ AUTHOR, RELAY }) do
			for _, piece in ipairs(c.Codec.Chunk(report, "raw" .. i)) do Guild(c, deliver, MEMBER, origin, piece) end
		end
		local row = assert(c.rdb.guilds["Olympus Distant"], "ordinary raw rows remain readable")
		eq(row.total, 50); eq(Count(row.vouch), 1)
		assert(row.vouch[MEMBER], "the native reporter is the independent witness")
		eq(c.Data.Summary().characters, 50, "ordinary forwarded roster numbers count without a signed relay")
		c.clock = c.clock + 10
		local newer = c.Codec.EncodeReport({ guild = "Olympus Distant", total = 53, online = 6, leader = "Local Leader", users = 1 })
		for _, piece in ipairs(c.Codec.Chunk(newer, "newraw")) do Guild(c, deliver, MEMBER, AUTHOR, piece) end
		eq(c.Data.Summary().characters, 53, "ordinary forwarded roster changes continue updating")
		eq(c.rdb.guilds["Olympus Distant"].online, 6)
		eq(Count(c.rdb.guilds["Olympus Distant"].vouch), 1, "repeated copies and later values remain one native witness")
	end)
end)

test("origin provenance: unsigned carried looks stay reported but an independent author signature still verifies", function()
	World(function()
		local Ed, jobs = ns.Ed25519, {}
		local previous = Ed.after
		Ed.Reset()
		local ok, err = pcall(function()
			Ed.after = function(f) jobs[#jobs + 1] = f end
			local c, deliver = Client()
			local observer = "Quill Duelist-CAMWOWUS1Realm8PvP"
			c.IsAuthorName = function(name) return ns.FullName(name) == AUTHOR or ns.FullName(name) == observer end
			local seed = string.rep("\31", 32)
			local pk = Ed.PublicKey(seed)
			c.AUTHOR_ATTEST_PK = Ed.ToB64(pk)
			Data(c)
			local wire = "CX~3~S~" .. observer .. "~ForeverPvP~Alliance~700,690,3,99900~"
			Guild(c, deliver, MEMBER, observer, wire)
			local row
			for _, r in ipairs(c.Data.Groups().rows) do if r.group == "ForeverPvP" then row = r end end
			assert(row, "the ordinary carried look remains visible")
			eq(row.counted, false); eq(row.src, "heard")
			local sig = Ed.ToB64(Ed.Sign(seed, "OLYQA1|" .. wire, pk))
			for _, piece in ipairs(c.Codec.Chunk("QA~1~" .. sig .. "~" .. wire, "signedlook")) do
				Guild(c, deliver, MEMBER, observer, piece)
			end
			local n = 0
			while #jobs > 0 do table.remove(jobs, 1)(); n = n + 1; assert(n < 100000) end
			for _, r in ipairs(c.Data.Groups().rows) do if r.group == "ForeverPvP" then row = r end end
			eq(row.counted, true); eq(row.src, "author"); eq(row.characters, 700)
			eq(c.Data.CensusStats().qa.verified, 1)
		end)
		Ed.after = previous
		Ed.Reset()
		if not ok then error(err, 0) end
	end)
end)
