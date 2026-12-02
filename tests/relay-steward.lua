-- (1.6.5, issue #116) The relay steward: an EU character the author certifies signs EU's relay list.
-- Real RSA certificates from a disposable key (tests/fixtures/relay-steward.lua) and real Ed25519
-- signatures; the repeated-byte seeds below are fictitious test identities only.
local base, test, eq, H = ...
local fixture = assert(loadfile(H.ROOT .. "tests/fixtures/relay-steward.lua"))()
local T, DAY = 1795000000, 86400
local EU, US = "CAMWOWEU1Realm2PvE", "CAMWOWUS1Realm2PvE"
local SCOPE = "EU:ForeverPvE:Alliance"
local STEWARD, SECOND = "Iron Gate-" .. EU, "Pale Moon-" .. EU
local MEMBER, REPORTER, STRANGER = "Quiet Brook-" .. EU, "Red Fern-" .. EU, "Odd Duck-" .. EU
local SEEDS = { [STEWARD] = string.rep("E", 32), [SECOND] = string.rep("F", 32) }

local function World(run, opts)
	opts = opts or {}
	local oldPopup = StaticPopupDialogs.OLYMPUS_FEDERATION_CERTIFICATE
	local w = { now = T, sent = {}, jobs = {}, printed = {}, handlers = {}, after = {} }
	local realm = opts.realm or EU
	local n = setmetatable({ db = {}, rdb = {}, realm = realm, group = "ForeverPvE", faction = "Alliance", me = opts.me or STEWARD,
		On = function() end, Every = function() end, Fire = function() end, Log = function() end,
		After = function(delay, _, fn) w.after[#w.after + 1] = { at = w.now + delay, fn = fn } end,
		Print = function(text) w.printed[#w.printed + 1] = text end,
		Now = function() return w.now end, QuietPresence = function() return false end, ChatLocked = function() return false end,
		IsMember = function() return true end, IsHighCouncillor = function() return true end, IsAuthorName = function() return false end,
		TreasurerPins = function() return {}, false end,
		FullName = function(name) return name:find("-", 1, true) and name or (name .. "-" .. realm) end,
		Data = { ServerTime = function() return w.now end },
		CaptureError = function(_, err) error(err) end,
	}, { __index = base })
	n.L = {}
	w.ns = n
	n.FederationProgram = { BaseEnrolled = function() return false end, IsEnrolled = function() return false end,
		Role = function() return nil end, Caretakers = function() return {} end }
	n.Roster = { Fresh = function() return nil end, RankOf = function() return nil end }
	local function Save(dist, text, to) w.sent[#w.sent + 1] = { dist = dist, text = text, to = to } return true end
	n.Comm = { Handle = function(kind, fn) w.handlers[kind] = fn end, RelayPieces = function() end,
		Peers = function() return {} end, PeerCount = function() return opts.peers or 0 end,
		SendChunked = function(payload, _, dist) return Save(dist, payload) end,
		SendBatch = function(dist, chunks, _, to)
			local whole = {}
			for i, chunk in ipairs(chunks) do whole[i] = chunk:gsub("^C[^:]+:%d+:%d+:", "", 1) end
			return Save(dist, table.concat(whole), to)
		end,
		Whisper = function(to, text) return Save("WHISPER", text, to) end }
	assert(loadfile(H.ADDON_DIR .. "Locales/FederationAuthorityText.lua"))("Olympus", n)
	assert(loadfile(H.ADDON_DIR .. "Sign.lua"))("Olympus", n)
	assert(loadfile(H.ADDON_DIR .. "Ed25519.lua"))("Olympus", n)
	n.Ed25519.after = function(fn) w.jobs[#w.jobs + 1] = fn end
	w.keys = {}
	for name, seed in pairs(SEEDS) do w.keys[name] = n.Ed25519.PublicKey(seed) end
	n.Debts = { Hex = n.Ed25519.ToHex,
		MyKey = function() return "test-account", w.keys[n.me] end,
		Sign = function(body) return SEEDS[n.me] and n.Ed25519.Sign(SEEDS[n.me], body, w.keys[n.me]) or nil end }
	assert(loadfile(H.ADDON_DIR .. "FederationAuthority.lua"))("Olympus", n)
	assert(loadfile(H.ADDON_DIR .. "RelaySteward.lua"))("Olympus", n)
	w.a, w.s = n.FederationAuthority, n.RelaySteward
	w.s.random = function() return 0 end
	function w:Drain()
		local steps = 0
		while #self.jobs > 0 do
			steps = steps + 1; assert(steps < 20000, "bounded crypto job completion")
			table.remove(self.jobs, 1)()
		end
	end
	function w:Later()
		local due = self.after
		self.after = {}
		for _, a in ipairs(due) do a.fn() end
	end
	function w:Sent(dist, prefix)
		local out = {}
		for _, x in ipairs(self.sent) do
			if x.dist == dist and x.text:sub(1, #prefix) == prefix then out[#out + 1] = x end
		end
		return out
	end
	-- A list as a steward's client signs it: `certificate` the author's FK1, signed with `signer`'s seed.
	function w:List(certificate, signer, names, at, scope)
		local body = table.concat({ "RS1", scope or SCOPE, at or self.now, table.concat(names, ","), n.Ed25519.ToB64(certificate) }, "~")
		return body .. "~" .. n.Ed25519.ToB64(n.Ed25519.Sign(SEEDS[signer], body, self.keys[signer]))
	end
	local ok, err = pcall(function() n.Sign.WithKey(fixture.n, fixture.mu, fixture.k, function() run(w, n, w.s) end) end)
	StaticPopupDialogs.OLYMPUS_FEDERATION_CERTIFICATE = oldPopup
	if not ok then error(err, 0) end
end

local function Names(s) return table.concat(s.Names(), ",") end

test("relay steward (issue #116): the EU steward the author certifies signs EU's relay list in game; it is kept, shared over GUILD and the channel, and each relay it names is told", function()
	World(function(w, n, s)
		eq(s.Sign({ "Fern Hollow", "Ash Wind" }), false, "no certificate, no list")
		assert(w.a.ImportCertificate(fixture.steward), "the author's relays certificate is taken")
		local done
		assert(s.Sign({ "Fern Hollow", "Ash Wind" }, function(ok) done = ok end))
		w:Drain()
		eq(done, true)
		eq(Names(s), "Fern Hollow,Ash Wind")
		eq(s.Held().steward, STEWARD)
		eq(#w:Sent("GUILD", "SW~RS1~" .. SCOPE .. "~"), 1, "shared with the steward's guild")
		eq(#w:Sent("CHANNEL", "SW~RS1~"), 1, "and on the channel")
		local told = w:Sent("WHISPER", "SW~N~" .. T)
		eq(#told, 2, "each relay it names hears of it")
		eq(told[1].to, "Fern Hollow-" .. EU); eq(told[2].to, "Ash Wind-" .. EU)
		eq(s.Sign({ "Fern Hollow", "Fern hollow" }), false, "a name twice is no list")
		eq(s.Sign({ "Fern Hollow-" .. EU }), false, "names are First Surname")
		local seventeen = {}
		for i = 1, 17 do seventeen[i] = "Relay " .. string.char(64 + i) end
		eq(s.Sign(seventeen), false, "sixteen relays at most")
	end)
end)

test("relay steward: an EU member takes the list from its guild and passes a whispered one on; forged, another region's, a council certificate's and older lists are refused", function()
	World(function(w, n, s)
		local good = w:List(fixture.steward, STEWARD, { "Fern Hollow", "Ash Wind" })
		eq(s.Receive("GUILD", STEWARD, "SW~" .. good:gsub("Ash Wind", "Ash Wand", 1)), true, "queued for its check")
		w:Drain()
		eq(Names(s), "", "a changed name breaks the steward's signature")
		eq(s.Receive("GUILD", SECOND, "SW~" .. w:List(fixture.steward_us, STEWARD, { "Fern Hollow" }, nil, "US:ForeverPvE:Alliance")), false,
			"a North American steward's list is not EU's")
		eq(s.Receive("GUILD", REPORTER, "SW~" .. w:List(fixture.council, STEWARD, { "Fern Hollow" })), true)
		w:Drain()
		eq(Names(s), "", "a council certificate signs no relay list: the role is relays alone")
		eq(s.Receive("GUILD", SECOND, "SW~" .. w:List(fixture.steward, SECOND, { "Fern Hollow" })), true)
		w:Drain()
		eq(Names(s), "", "a list signed by a key the certificate does not name")
		w.now = w.now + 61
		eq(s.Receive("GUILD", STEWARD, "SW~" .. good), true)
		w:Drain()
		eq(Names(s), "Fern Hollow,Ash Wind", "the steward's own list counts")
		eq(#w:Sent("GUILD", "SW~"), 0, "taken from the guild: not sent back to it")
		w.now = w.now + 61
		eq(s.Receive("GUILD", REPORTER, "SW~" .. w:List(fixture.steward, STEWARD, { "Fern Hollow" }, T - 5)), false, "an older list never replaces it")
		eq(s.Receive("GUILD", REPORTER, "SW~" .. good), false, "nor is the held one checked again")
		-- A newer list whispered (from another guild's relay): kept, and passed on over our GUILD once.
		local newer = w:List(fixture.steward, STEWARD, { "Fern Hollow", "Ash Wind", "Gold Reed" }, w.now)
		eq(s.Receive("WHISPER", REPORTER, "SW~" .. newer), true)
		w:Drain()
		eq(Names(s), "Fern Hollow,Ash Wind,Gold Reed")
		w:Later()
		eq(#w:Sent("GUILD", "SW~" .. newer), 1, "passed on to the guild")
	end, { me = MEMBER })
end)

test("relay steward: heard lists cost one signature check per sender a minute; a list found false is never checked again", function()
	World(function(w, n, s)
		local forged = w:List(fixture.steward, SECOND, { "Fern Hollow" })
		eq(s.Receive("CHANNEL", STRANGER, "SW~" .. forged), true)
		w:Drain()
		eq(s.Receive("CHANNEL", STRANGER, "SW~" .. w:List(fixture.steward, STEWARD, { "Ash Wind" })), false, "the same sender within the minute")
		w.now = w.now + 61
		eq(s.Receive("CHANNEL", REPORTER, "SW~" .. forged), false, "known false: no second check from anyone")
		eq(#w.jobs, 0)
		for i = 1, 6 do
			eq(s.Receive("CHANNEL", "Sender " .. string.char(64 + i) .. "-" .. EU, "SW~" .. w:List(fixture.steward, SECOND, { "Name " .. string.char(64 + i) })), true)
			w:Drain()
		end
		eq(s.Receive("CHANNEL", "Sender Z-" .. EU, "SW~" .. w:List(fixture.steward, STEWARD, { "Ash Wind" })), false, "six checks a minute in all")
		w:Drain()
		eq(Names(s), "")
	end, { me = MEMBER })
end)

test("relay steward: the list stops counting when its certificate expires or is revoked; a newer steward's list then counts", function()
	World(function(w, n, s)
		eq(s.Receive("GUILD", STEWARD, "SW~" .. w:List(fixture.short, STEWARD, { "Fern Hollow" })), true)
		w:Drain()
		eq(Names(s), "Fern Hollow")
		w.now = T + 3600
		eq(Names(s), "", "its certificate expired: no relays from it")
		eq(s.Receive("GUILD", SECOND, "SW~" .. w:List(fixture.short, STEWARD, { "Ash Wind" }, T + 3600)), true)
		w:Drain()
		eq(Names(s), "", "nor a list signed under an expired certificate")
		w.now = T + 3700
		eq(s.Receive("GUILD", STEWARD, "SW~" .. w:List(fixture.steward, STEWARD, { "Ash Wind" })), true)
		w:Drain()
		eq(Names(s), "Ash Wind", "the renewed certificate's list")
		assert(w.a.ImportRevocation(fixture.revoke), "the author revokes that certificate")
		eq(Names(s), "", "revoked: no relays from it")
		w.now = T + 3800
		eq(s.Receive("GUILD", SECOND, "SW~" .. w:List(fixture.second, SECOND, { "Gold Reed" })), true)
		w:Drain()
		eq(Names(s), "Gold Reed", "another steward's list counts")
	end, { me = MEMBER })
end)

test("relay steward: a relay tells each registering reporter once a day; a reporter without the list asks and gets it, a stranger's ask gets nothing", function()
	World(function(w, n, s)
		local list = w:List(fixture.steward, STEWARD, { "Fern Hollow" })
		eq(s.Offer(REPORTER), false, "nothing to tell without a list")
		eq(s.Receive("GUILD", STEWARD, "SW~" .. list), true)
		w:Drain()
		eq(s.Offer(REPORTER), true)
		eq(s.Offer(REPORTER), false, "once a day")
		eq(w:Sent("WHISPER", "SW~N~")[1].text, "SW~N~" .. T)
		eq(s.Receive("WHISPER", STRANGER, "SW~Q"), false, "not told, not answered")
		eq(s.Receive("WHISPER", REPORTER, "SW~Q"), true)
		eq(w:Sent("WHISPER", "SW~RS1~")[1].to, REPORTER)
		eq(s.Receive("WHISPER", REPORTER, "SW~Q"), false, "one copy an hour")
	end, { me = "Fern Hollow-" .. EU })
	World(function(w, n, s)
		eq(s.Receive("WHISPER", "Fern Hollow-" .. EU, "SW~N~" .. T), true, "no list held: asks")
		eq(w:Sent("WHISPER", "SW~Q")[1].to, "Fern Hollow-" .. EU)
		eq(s.Receive("WHISPER", "Fern Hollow-" .. EU, "SW~N~" .. T), false, "asks again ten minutes later at the soonest")
		eq(s.Receive("GUILD", "Fern Hollow-" .. EU, "SW~N~" .. T), false, "a notice is a whisper")
	end, { me = REPORTER })
end)

test("relay steward: a pasted list says whether it was taken", function()
	World(function(w, n, s)
		eq(s.Looks("  RS1~x"), true); eq(s.Looks("FK1~x"), false)
		s.Take("RS1~not a list")
		eq(w.printed[#w.printed], n.L.RELAY_STEWARD_REFUSED)
		assert(s.Take("  " .. w:List(fixture.steward, STEWARD, { "Fern Hollow" }) .. "\n"))
		w:Drain()
		eq(w.printed[#w.printed], n.L.RELAY_STEWARD_TAKEN)
		eq(Names(s), "Fern Hollow")
		w:Later()
		eq(#w:Sent("GUILD", "SW~RS1~"), 1, "a pasted list goes on to the guild")
	end, { me = MEMBER })
end)

-- Relay.Names on each region (Relay.lua). Fails before: an EU client named the North American launch
-- pins and author characters, which no EU whisper reaches, and had no way to name EU relays.
test("relay steward (issue #116): an EU client's relays are its steward's, never North American names; a North American client's are as before", function()
	local savedChat = C_ChatInfo
	local ok, err = pcall(function()
		local O = select(1, H.RelayWorld("Quiet Brook-" .. EU, "Olympus EU"))
		O.realm = EU
		O.rdb.council = { names = { ["max ran"] = "Max Ran" }, realm = "ForeverPvE" }
		O.AuthorCharacters = function() return { "Developus Olympicus-" .. US } end
		local names = table.concat(O.Relay.Names(true), ",")
		assert(not names:find("Developus", 1, true) and not names:find("Asmongold", 1, true), "no North American pins on EU: " .. names)
		assert(not names:find("Max Ran", 1, true), "nor the council's, North American characters where its list names no realm: " .. names)
		O.RelaySteward = { Names = function() return { "Fern Hollow", "Ash Wind" } end }
		names = table.concat(O.Relay.Names(true), ",")
		eq(names, "Ash Wind,Fern Hollow", "the steward's relays alone")
		eq(table.concat(O.Relay.Names(true, true), ","), "Ash Wind,Fern Hollow", "signed: they count as signed relays")
		eq(O.Relay.IsRelay("Fern Hollow"), true); eq(O.Relay.IsRelay("Max Ran"), false); eq(O.Relay.IsRelay("Developus Olympicus"), false)
		O.rdb.council.realm = "CAMWOWEU1Realm2PvE+CAMWOWEU1Realm3PvE"
		assert(table.concat(O.Relay.Names(true), ","):find("Max Ran", 1, true), "a council list naming EU realms is EU's")
		O.rdb.council.realm = US
		O.RelaySteward = nil
		eq(table.concat(O.Relay.Names(true), ","), "", "a council list naming North American realms alone is not: provisional relays serve until a steward's list comes")
		-- North America: the launch pins, the author and the council as before; a steward's names only add.
		O.realm = US
		O.rdb.council = { names = { ["max ran"] = "Max Ran" }, realm = "ForeverPvE" }
		names = table.concat(O.Relay.Names(true), ",")
		assert(names:find("Developus Olympicus", 1, true) and names:find("Asmongold Thereal", 1, true) and names:find("Max Ran", 1, true), names)
		O.RelaySteward = { Names = function() return { "Fern Hollow" } end }
		names = table.concat(O.Relay.Names(true), ",")
		assert(names:find("Fern Hollow", 1, true) and names:find("Developus Olympicus", 1, true) and names:find("Max Ran", 1, true), names)
		eq(O.Relay.RegionOf("CAMWOWAU1Realm1PvE"), nil, "an unknown code is never left out")
		eq(O.Relay.RegionOf("ClassicBetaPvP"), nil)
	end)
	C_ChatInfo = savedChat
	if not ok then error(err, 0) end
end)
