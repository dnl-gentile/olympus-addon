local ns, test, eq = ...
local root = debug.getinfo(1, "S").source:sub(2):match("^(.*)tests[/\\]federation%-membership%.lua$") or "./"
local load = assert(loadfile(root .. "Olympus/FederationMembership.lua"))
local ALPHA, BETA = "Olympus Alpha", "Olympus Beta"
local REALM = "CAMWOWUS1Realm1PvE"
local function Name(short) return short .. "-" .. REALM end
local VIEWER, SUBJECT, STRANGER = Name("Black Cypress"), Name("Blue Pine"), Name("Grey Oak")
local FIRST, OTHER = Name("Red Pearl"), Name("Green Moss")
local OFFICIAL, OTHER_OFFICIAL = Name("Gold Birch"), Name("White Willow")

local function World()
	local w = { now = 1800000000, rev = 70, queue = {}, people = {}, holds = {}, timers = {} }
	local members = { [ALPHA] = { [VIEWER] = 4, [FIRST] = 0 }, [BETA] = { [SUBJECT] = 5, [OTHER] = 0 } }
	local keepers = { [ALPHA] = FIRST, [BETA] = OTHER }
	w.officials = {}
	w.members = members
	local function Client(name, guild)
		local c = { me = name, group = "ForeverPvE", faction = "Alliance", realm = REALM, events = {} }
		c.IsMember = function() return not c.consentWithdrawn end
		c.QuietPresence = function() return c.quiet end
		c.ChatLocked = function() return c.locked end
		c.Fold, c.IsSecret = ns.Fold, function() return false end
		c.InGroup = function(realm) return ns.ForeverFamily(realm) == c.group end
		c.Data = { ServerTime = function() return w.now end, NetOff = function(g) return w.holds[g] end }
		c.Roster = {
			Fresh = function()
				return not c.stale and { guild = guild, serverAt = c.rosterAt or w.now } or nil
			end,
			RankOf = function(who) return members[guild][who] end,
		}
		c.FederationProgram = {
			EnrollmentRevision = function() return w.rev end,
			Role = function(who, g)
				if keepers[g] == who then return "caretaker" end
				if w.officials[g] == who and members[g][who] == 1 then return "official" end
			end,
			LocalEnrollment = function() return members[guild][name] and guild or nil end,
			IsEnrolled = function(g) return keepers[g] ~= nil end,
			Roleholders = function(g) return keepers[g], w.officials[g] end,
			Caretakers = function() return keepers end,
		}
		c.SafeCall = function(_, fn, ...) return fn(...) end
		c.After = function(delay, _, callback) w.timers[#w.timers + 1] = { at = w.now + delay, callback = callback } end
		c.On = function(event, callback) c.events[event] = callback end
		c.RegisterEvent = c.On
		c.Comm = {
			Handle = function() end,
			Whisper = function(peer, word, _, urgent, logged, _, options)
				eq(logged, false, "witnesses are private addon whispers")
				if c.refuse then return false end
				w.queue[#w.queue + 1] = { sender = name, peer = peer, word = word, guard = options.guard, urgent = urgent }
				return true
			end,
		}
		load("Olympus", c)
		w.people[name] = c
		return c.FederationMembership, c
	end
	w.viewer, w.viewerClient = Client(VIEWER, ALPHA)
	w.first, w.firstClient = Client(FIRST, ALPHA)
	w.other, w.otherClient = Client(OTHER, BETA)
	function w.WithOfficials()
		w.officials[ALPHA], w.officials[BETA] = OFFICIAL, OTHER_OFFICIAL
		members[ALPHA][OFFICIAL], members[BETA][OTHER_OFFICIAL] = 1, 1
		_, w.officialClient = Client(OFFICIAL, ALPHA)
		_, w.otherOfficialClient = Client(OTHER_OFFICIAL, BETA)
		w.people[FIRST], w.people[OTHER] = nil, nil -- offline, still present in their native guild rosters
	end
	function w.Deliver()
		local packet = table.remove(w.queue, 1)
		if not packet or not packet.guard() then return false end
		local recipient = w.people[packet.peer]
		return recipient and recipient.FederationMembership.Receive("WHISPER", packet.sender, packet.word) or false
	end
	function w.Advance(seconds)
		w.now = w.now + seconds
		local timers = w.timers; w.timers = {}
		for _, timer in ipairs(timers) do
			if timer.at <= w.now then timer.callback() else w.timers[#w.timers + 1] = timer end
		end
	end
	return w
end

test("federation membership witness: regular member uses a bound direct query and only then replays the deferred action", function()
	local w, replayed = World(), 0
	eq(w.viewer.Allowed(SUBJECT, BETA), false)
	eq(w.viewer.Request(SUBJECT, BETA, function() replayed = replayed + 1 end), true)
	eq(w.queue[1].peer, FIRST)
	eq(w.Deliver(), true)
	eq(w.queue[1].peer, OTHER)
	eq(w.Deliver(), true)
	local reply = w.queue[1]
	eq(reply.peer, VIEWER)
	eq(w.viewer.Receive("CHANNEL", reply.sender, reply.word), false, "a channel replay cannot attest")
	eq(w.viewer.Receive("WHISPER", STRANGER, reply.word), false, "only the expected exact caretaker can attest")
	eq(w.viewer.Receive("WHISPER", OTHER, reply.word:gsub("Blue Pine", "Grey Oak")), false, "the other character is not the requested subject")
	eq(replayed, 0)
	eq(w.Deliver(), true)
	eq(w.viewer.Allowed(SUBJECT, BETA), true)
	eq(w.viewer.Allowed(SUBJECT), true, "a later private craft response may reuse the witnessed guild")
	eq(w.viewer.Allowed(SUBJECT, ALPHA), false)
	eq(replayed, 1)
	eq(w.viewer.Receive("WHISPER", OTHER, reply.word), false, "nonce is one use")
	w.now = w.now + 90
	eq(w.viewer.Allowed(SUBJECT, BETA), false, "proof expires on the roster's server clock")
end)

test("federation membership recovery: exact authenticated officials attest native membership when both guild masters are offline", function()
	local w, replayed = World(), 0; w.WithOfficials()
	eq(w.viewer.Request(SUBJECT, BETA, function() replayed = replayed + 1 end), true)
	eq(w.queue[1].peer, FIRST, "caretaker remains the preferred first route")
	eq(w.Deliver(), false, "the caretaker is offline")
	w.Advance(45)
	assert(w.queue[1], "a bounded second round exists while the first caretaker stays offline")
	eq(w.queue[1].peer, OFFICIAL, "the second round uses only the exact authenticated official")
	eq(w.Deliver(), true); eq(w.queue[1].peer, OTHER_OFFICIAL)
	eq(w.Deliver(), true); eq(w.queue[1].peer, VIEWER)
	eq(w.Deliver(), true); eq(replayed, 1); eq(w.viewer.Allowed(SUBJECT, BETA), true)
	w.members[BETA][OTHER_OFFICIAL] = 2
	eq(w.viewer.Allowed(SUBJECT, BETA), false, "demotion invalidates an already held official witness immediately")
	w.members[BETA][OTHER_OFFICIAL] = 1
	eq(w.viewer.Allowed(SUBJECT, BETA), false, "restoring a role cannot revive an invalidated old proof")
end)

test("federation membership recovery: stale, revoked, rank-two and ambiguous official witnesses never release a packet", function()
	for _, reason in ipairs({ "stale", "revoked", "rank-two", "ambiguous", "offline" }) do
		local w, replayed = World(), 0; w.WithOfficials()
		assert(w.viewer.Request(SUBJECT, BETA, function() replayed = replayed + 1 end))
		w.Deliver(); w.Advance(45)
		eq(w.Deliver(), true)
		if reason == "stale" then w.otherOfficialClient.stale = true
		elseif reason == "rank-two" then w.members[BETA][OTHER_OFFICIAL] = 2
		elseif reason == "ambiguous" then w.officials[BETA] = STRANGER
		elseif reason == "offline" then w.people[OTHER_OFFICIAL] = nil end
		if reason == "revoked" then
			eq(w.Deliver(), true, "a native witness was queued before revocation")
			w.members[BETA][OTHER_OFFICIAL] = nil
		end
		eq(w.Deliver(), false, reason .. ": no stale or unauthorized witness leaves the queue")
		eq(w.viewer.Allowed(SUBJECT, BETA), false, reason); eq(replayed, 0, reason)
	end
end)

test("federation membership recovery: duplicate copies share a bounded deferred action and new realm identity cancels the lookup", function()
	local w, replayed = World(), 0
	for _ = 1, 20 do
		eq(w.viewer.Request(SUBJECT, BETA, function() replayed = replayed + 1 end, "same packet"), true)
	end
	for i = 1, 8 do
		eq(w.viewer.Request(SUBJECT, BETA, function() replayed = replayed + 1 end, "other packet " .. i), true)
	end
	eq(w.Deliver(), true); eq(w.Deliver(), true); eq(w.Deliver(), true)
	eq(replayed, 9, "duplicate relay copies cannot consume the callback allowance")
	assert(w.viewer.Request(STRANGER, BETA))
	w.viewerClient.events.REALM_IDENTITY_CHANGED()
	w.Advance(300)
	eq(w.viewer.Allowed(SUBJECT, BETA), false); eq(replayed, 9)
	eq(w.Deliver(), false, "an old-scope request cannot leave later")
end)

test("federation membership recovery: delayed native authorization delivers spaced chat lines once without an artificial burst", function()
	local w = World()
	local undo, recorded = {}, {}
	local function Set(t, key, value)
		local old = t[key]; undo[#undo + 1] = function() t[key] = old end; t[key] = value
	end
	local ok, err = pcall(function()
		Set(ns, "db", { accord = { v = ns.ACCORD_VERSION, yes = true }, addonChat = true, blocked = {}, log = {}, chatWarned = { A = true } })
		Set(ns, "rdb", {})
		Set(ns, "FederationMembership", w.viewer)
		Set(ns, "SharedToolsHere", function() return true end)
		Set(ns, "SharedToolsActive", function() return true end)
		Set(ns, "SharedGuildAllowed", function(guild) return guild == ALPHA or guild == BETA end)
		Set(ns, "SharedPeerAllowed", function(name, guild) return w.viewer.Allowed(name, guild) end)
		Set(ns.Roster, "MyRank", function() return 4 end)
		Set(ns.Roster, "RankOf", function(name) if name == VIEWER then return 4 end end)
		Set(ns.Data, "ClaimGuild", function() return true end)
		Set(ns.Data, "AuthorizedRank", function() end)
		Set(ns.Channels, "Frame", function() end)
		Set(_G, "GetGuildInfo", function() return ALPHA end)
		Set(_G, "GetTime", function() return w.now end)
		Set(ns, "RecordChat", function(tier, author, text)
			if tier == "A" and author == SUBJECT then recorded[#recorded + 1] = text end
		end)
		for i = 1, 32 do
			local word = ns.Codec.EncodeChat("A", BETA, 8510 + i, "", "deferred native line " .. i)
			eq(select(2, ns.Channels.Receive("CHANNEL", SUBJECT, word, w.now)), "federation")
			w.Advance(1.5)
		end
		eq(#recorded, 0, "no unproven line appears")
		for _ = 1, 20 do if #w.queue == 0 then break end; w.Deliver() end
		eq(#recorded, 32, "legitimate sender cadence survives the complete fallback round")
		for i = 1, 32 do eq(recorded[i], "deferred native line " .. i) end
		local restricted = ns.Codec.EncodeChat("C", BETA, 8600, "", "membership grants no officer rank")
		eq(ns.Channels.Receive("CHANNEL", SUBJECT, restricted, w.now), false)
		eq(#recorded, 32)
	end)
	for i = #undo, 1, -1 do undo[i]() end
	if not ok then error(err, 0) end
end)

test("federation membership recovery: deferred actions have a hard per-identity bound", function()
	local w, replayed = World(), 0
	for i = 1, 64 do
		eq(w.viewer.Request(SUBJECT, BETA, function() replayed = replayed + 1 end, "packet " .. i), true)
	end
	eq(w.viewer.Request(SUBJECT, BETA, function() replayed = replayed + 1 end, "overflow"), false)
	eq(w.viewer.Stats().held, 64); eq(w.viewer.Stats().full, 1)
	eq(w.Deliver(), true); eq(w.Deliver(), true); eq(w.Deliver(), true)
	eq(replayed, 64); eq(w.viewer.Stats().waiting, 0)
end)

test("federation membership recovery: a busy queue keeps the first packet beyond fifteen seconds and every bounded deferred line", function()
	local w, replayed = World(), {}
	for i = 1, 6 do
		local line = i
		eq(w.viewer.Request(SUBJECT, BETA, function() replayed[#replayed + 1] = line end), true)
	end
	w.Advance(20)
	eq(w.Deliver(), true, "the original query is still valid after a normal queued-send delay")
	eq(w.Deliver(), true); eq(w.Deliver(), true)
	eq(#replayed, 6, "every held legitimate line survives the one lookup")
	for i = 1, 6 do eq(replayed[i], i, "arrival order is retained") end
	eq(w.viewer.Allowed(SUBJECT, BETA), true)
	w.Advance(90)
	eq(w.viewer.Allowed(SUBJECT, BETA), false, "recovery never extends a native witness's ninety-second lifetime")
end)

test("federation membership recovery: a rejected local enqueue retains the packet and retries within a bounded lookup", function()
	local w, replayed = World(), 0
	w.viewerClient.refuse = true
	eq(w.viewer.Request(SUBJECT, BETA, function() replayed = replayed + 1 end), true, "true means retained, not delivered")
	eq(#w.queue, 0)
	w.viewerClient.refuse = false; w.Advance(8)
	eq(#w.queue, 1, "capacity becoming available retries the retained query")
	eq(w.queue[1].urgent, true, "small control words do not wait behind ordinary census transfers")
	eq(w.Deliver(), true); eq(w.Deliver(), true); eq(w.Deliver(), true)
	eq(replayed, 1)
	w.Advance(300); eq(#w.queue, 0, "a fulfilled lookup never starts another query")
end)

test("federation membership recovery: absent replies expire without trusting a claim or retaining callbacks forever", function()
	local w, replayed = World(), 0
	eq(w.viewer.Request(SUBJECT, BETA, function() replayed = replayed + 1 end), true)
	local first = w.queue[1]
	for _ = 1, 8 do w.Advance(45) end
	assert(#w.queue <= 3, "at most three network rounds for a lookup")
	eq(first.guard(), false, "the original query expires absolutely")
	eq(w.viewer.Allowed(SUBJECT, BETA), false); eq(replayed, 0)
	w.queue = {}; eq(w.viewer.Request(SUBJECT, BETA, function() replayed = replayed + 1 end), true)
	eq(w.Deliver(), true); eq(w.Deliver(), true); eq(w.Deliver(), true)
	eq(replayed, 1, "expired callbacks do not replay with a later nonce")
end)

test("federation membership witness: roster, consent, quiet and policy changes block queued witnesses", function()
	local w = World()
	eq(w.viewer.Request(SUBJECT, BETA), true)
	w.members[ALPHA][VIEWER] = nil
	eq(w.Deliver(), false, "the viewing client lost native enrollment before send")
	w = World()
	eq(w.viewer.Request(SUBJECT, BETA), true)
	eq(w.Deliver(), true)
	w.otherClient.stale = true
	eq(w.Deliver(), false, "the answering caretaker has no fresh roster")
	w = World()
	eq(w.viewer.Request(SUBJECT, BETA), true)
	eq(w.Deliver(), true)
	eq(w.Deliver(), true)
	w.members[BETA][SUBJECT] = nil
	eq(w.Deliver(), false, "the subject left the roster while the reply was queued")
	eq(w.viewer.Allowed(SUBJECT, BETA), false)
	w = World()
	eq(w.viewer.Request(SUBJECT, BETA), true)
	eq(w.Deliver(), true)
	eq(w.Deliver(), true)
	w.rev = w.rev + 1
	eq(w.Deliver(), false, "any new signed program revision invalidates pending witnesses")
	eq(w.viewer.Allowed(SUBJECT, BETA), false)
	w = World()
	w.viewerClient.quiet = true
	eq(w.viewer.Request(SUBJECT, BETA), false)
	w.viewerClient.quiet, w.viewerClient.consentWithdrawn = false, true
	eq(w.viewer.Request(SUBJECT, BETA), false)
	eq(#w.queue, 0)
	w = World()
	eq(w.viewer.Request(SUBJECT, BETA), true)
	eq(w.Deliver(), true)
	eq(w.Deliver(), true)
	w.viewerClient.events.QUIET_PRESENCE_CHANGED(true)
	eq(w.Deliver(), false, "privacy mode cancels deferred traffic even if the player already resumed")
	eq(w.viewer.Allowed(SUBJECT, BETA), false)
end)

test("federation membership witness: a local stranger cannot use the caretaker as a proxy", function()
	local w = World()
	local query = ("FM~Q~%d~ab-01~%s~%s"):format(w.rev, BETA, SUBJECT)
	eq(w.first.Receive("WHISPER", STRANGER, query), false)
	local forged = ("FM~V~%d~ab-01~%s~%s"):format(w.rev, VIEWER, SUBJECT)
	eq(w.other.Receive("WHISPER", STRANGER, forged), false)
	eq(#w.queue, 0)
end)

test("federation membership witness: guild verification changes invalidate admitted and pending witnesses", function()
	local w = World()
	assert(w.viewer.Request(SUBJECT, BETA))
	assert(w.Deliver()); assert(w.Deliver()); assert(w.Deliver())
	eq(w.viewer.Allowed(SUBJECT, BETA), true)
	w.viewerClient.events.VERIFY_CHANGED()
	eq(w.viewer.Allowed(SUBJECT, BETA), false, "an unchanged wire epoch cannot preserve an old approval's proof")
	assert(w.viewer.Request(SUBJECT, BETA))
	assert(w.Deliver()); assert(w.Deliver())
	w.viewerClient.events.VERIFY_CHANGED()
	eq(w.Deliver(), false, "a delayed response cannot revive a cancelled request")
	eq(w.viewer.Allowed(SUBJECT, BETA), false)
end)
