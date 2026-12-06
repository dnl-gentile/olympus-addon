-- A legacy guild reporter can preserve presentation without lending the King's
-- authority. Real Comm/Relay receivers keep that distinction through dispatch.
local ns, test, eq, H = ...
local KING, STEWARD = "Crown Bearer-Realm", "Wise Steward-Realm"
local REPORTER, SIGNED, TARGET = "Guild Reporter-Realm", "Max Ran-Realm", "New Helper-Realm"
local function World(fn)
	local saved = { GetChannelName, GetGuildInfo, ns.IsMember, IsInGuild, C_ChatInfo }
	local dialogs = StaticPopupDialogs
	local ok, err = pcall(function()
		StaticPopupDialogs = {}
		GetChannelName = function() return 0 end
		GetGuildInfo = function() return "Olympus II", "Member", 3 end
		ns.IsMember, IsInGuild = function() return true end, function() return true end
		fn()
	end)
	GetChannelName, GetGuildInfo, ns.IsMember, IsInGuild, C_ChatInfo = unpack(saved)
	StaticPopupDialogs = dialogs
	if not ok then error(err, 0) end
end
local function Client()
	local c, deliver, sent = H.RelayWorld("Late Listener-Realm", "Olympus II")
	c.db, c.rdb.guilds, c.Roster = { blocked = {} }, {}, { online = {} }
	c.KingCharacter = function() return ns.ShortName(KING) end
	c.IsKingCharacter = function(name) return ns.FullName(name) == KING end
	c.IsOwnKingCharacter = function() return false end
	c.IsKingGuild = function(guild) return guild == "OLYMPUS PRIME" end
	c.IsSteward = function(name) return ns.FullName(name) == STEWARD end
	c.LaunchListHeld = function() return true end
	c.SignedPins = function() return { king = { Alliance = { KING } } } end
	c.SharedToolsHere, c.SharedPeerAllowed = function() return true end, function() return true end
	c.Pins = function() return nil end -- no map library: the presentation getter is still exercised
	c.learned = 0
	c.LearnKingRealm = function() c.learned = c.learned + 1; c.rdb.kingRealmHorde = "learned" end
	local listeners, events = {}, {}
	c.On = function(event, fn) listeners[event] = listeners[event] or {}; table.insert(listeners[event], fn) end
	c.Fire = function(event, ...)
		events[#events + 1] = { event, ... }
		for _, fn in ipairs(listeners[event] or {}) do fn(...) end
	end
	assert(loadfile(H.addon .. "Hop.lua"))("Olympus", c)
	assert(loadfile(H.addon .. "King.lua"))("Olympus", c)
	assert(loadfile(H.addon .. "PartyGuard.lua"))("Olympus", c)
	assert(loadfile(H.addon .. "HopSightings.lua"))("Olympus", c)
	return c, deliver, events, sent
end
local function Guild(c, deliver, origin, word, native)
	for _, part in ipairs(c.Relay.Envelope("RG", "RG~P~" .. origin .. "~" .. word)) do
		deliver("GUILD", native or REPORTER, part)
	end
end
local function Passive(c, deliver, kind, id, extra, native)
	Guild(c, deliver, KING, ("T1~%s~%d~OLYMPUS PRIME%s"):format(kind, id, extra and ("~" .. extra) or ""), native)
end
local function Presented(c)
	return c.King.PresentationLocation and c.King.PresentationLocation()
end

test("passive King relay: ordinary RG preserves a reported crown and soft presence without enabling action readers", function()
	World(function()
		local c, deliver, events, sent = Client()
		Passive(c, deliver, "P", 9, "1453~420~510")
		local at = assert(Presented(c), "a reporter's passive map presentation is not discarded")
		eq(at.reported, true); eq(at.mapID, 1453); eq(at.x, 0.42); eq(at.via, REPORTER)
		eq(c.King.Location(), nil, "consent and action readers never receive the report")
		eq(c.PartyGuard.KingOnline(), false, "a map report cannot activate invite handling")
		eq(c.Hop.SignedKingPresence(false), true); eq(c.Hop.SignedKingPresence(true), nil)
		local k = assert(c.Hop.King())
		eq(k.reported, true); eq(k.realm, nil); eq(k.mapID, nil); eq(k.zoneUID, nil)
		eq(c.Hop.King(true), nil); eq(c.Hop.OnKingLayer(true), false); eq(c.Hop.OnKingLayer(false), false)
		local before = #sent
		c.Hop.AskKing()
		eq(#sent, before, "a reported crown starts no discovery or invite request")
		eq(c.HopSightings.Request({ character = KING, mapID = 1453 }, "King"), false)
		eq(c.HopSightings.Requesting(), false)
		eq(c.learned, 0); eq(c.rdb.kingRealmHorde, nil)
		for _, e in ipairs(events) do
			assert(e[1] ~= "KING_LOCATION_CHANGED", "reported presentation emits no authenticated lease event")
		end
	end)
end)

test("passive King relay: other unvouched hops and provisional self-origin cannot supply passive or strict presence", function()
	World(function()
		for _, hop in ipairs({ "O", "M", "X", "T", "W" }) do
			local c = Client()
			c.Relay.TakeVia(hop, REPORTER, KING, "T1~P~1~OLYMPUS PRIME~1453~420~510")
			c.Relay.TakeVia(hop, REPORTER, KING, "T1~o~2~OLYMPUS PRIME")
			eq(Presented(c), nil); eq(c.Hop.SignedKingPresence(false), nil)
			c.Comm.Handle("X1", function(_, sender) c.Hop.HeardKing(sender) end)
			c.Relay.TakeVia(hop, REPORTER, KING, "X1~presence")
			eq(c.Hop.SignedKingPresence(false), nil); eq(c.Hop.SignedKingPresence(true), nil)
		end
		local c = Client()
		c.Comm.Handle("X1", function(_, sender) c.Hop.HeardKing(sender) end)
		c.Relay.TakeVia("O", KING, KING, "X1~self")
		eq(c.Hop.SignedKingPresence(true), nil)
	end)
end)

test("passive King relay: pin, split-name and launch-list guards precede the presence reader", function()
	World(function()
		for _, missing in ipairs({ "pin", "split", "list" }) do
			local c = Client()
			if missing == "pin" then c.KingCharacter = function() return nil end
			elseif missing == "split" then c.splitNames = false
			else c.LaunchListHeld = function() return false end end
			c.Hop.SignedKingPresence = function() error("presence is unavailable before the " .. missing .. " guard") end
			eq(c.Hop.King(), nil)
		end
	end)
end)

test("passive King relay: a reported o alone shows soft presence and expires without pinning a realm", function()
	World(function()
		local c, deliver = Client()
		Passive(c, deliver, "o", 11)
		eq(c.Hop.SignedKingPresence(false), true); eq(c.Hop.SignedKingPresence(true), nil)
		eq(c.learned, 0); eq(c.rdb.kingRealmHorde, nil)
		c.clock = c.clock + c.Hop.KING_HEARD_FRESH + 1
		eq(c.Hop.SignedKingPresence(false), nil); eq(c.Hop.King(), nil)
	end)
end)

test("passive King relay: guild changes do not prevent soft presence or withdrawal of the same reported lease", function()
	World(function()
		local c, deliver = Client()
		Passive(c, deliver, "P", 41, "1453~420~510")
		assert(Presented(c))
		c.SharedPeerAllowed = function() return false end
		Guild(c, deliver, KING, "T1~Q~41~Other Guild")
		c.SharedPeerAllowed = function() return true end
		eq(Presented(c), nil)
		c.SharedPeerAllowed = function() return false end
		Guild(c, deliver, KING, "T1~o~42~Other Guild")
		eq(c.Hop.SignedKingPresence(false), true); eq(c.Hop.SignedKingPresence(true), nil)
		eq(c.learned, 0)
	end)
end)

test("passive King relay: reported state is not inherited when the signed King changes", function()
	World(function()
		local c, deliver = Client()
		Passive(c, deliver, "P", 4, "1453~420~510")
		assert(Presented(c)); eq(c.Hop.SignedKingPresence(false), true)
		c.KingCharacter = function() return "Next Monarch" end
		c.IsKingCharacter = function(name) return ns.FullName(name) == "Next Monarch-Realm" end
		eq(Presented(c), nil); eq(c.Hop.SignedKingPresence(false), nil); eq(c.Hop.King(), nil)
	end)
end)

test("passive King relay: other reported layer and census callers cannot promote the same presence to strict", function()
	World(function()
		local c, deliver = Client()
		c.group, c.faction = "Realm", "Alliance"
		c.Church = { IsLedgerRelay = c.IsKingCharacter }
		assert(loadfile(H.addon .. "Data.lua"))("Olympus", c)
		assert(loadfile(H.addon .. "Layers.lua"))("Olympus", c)
		c.Comm.Handle("CG", c.Data.ReceiveGlobalCensus)
		Guild(c, deliver, KING, "L1~1453~7~0~OLYMPUS PRIME")
		eq(c.Hop.SignedKingPresence(false), true); eq(c.Hop.SignedKingPresence(true), nil)
		local k = assert(c.Hop.King())
		eq(k.realm, nil); eq(k.zoneUID, nil, "a reported layer is not a strict destination")
		c.Hop.Reset()
		Guild(c, deliver, KING, "CG~1~S~100000~Olympus Distant,50,4,300,100000")
		eq(c.Hop.SignedKingPresence(false), true); eq(c.Hop.SignedKingPresence(true), nil)
		eq(c.learned, 0); eq(c.PartyGuard.KingOnline(), false)
	end)
end)

test("passive King relay: malformed, out-of-scope and namesake reports do not create presentation", function()
	World(function()
		for _, word in ipairs({ "T1~P~0~OLYMPUS PRIME~1453~420~510", "T1~P~100000~OLYMPUS PRIME~1453~420~510",
			"T1~P~1~OLYMPUS PRIME~0~420~510", "T1~P~1~OLYMPUS PRIME~1453~1001~510", "T1~o~1~OLYMPUS PRIME~extra" }) do
			local c, deliver = Client()
			Guild(c, deliver, KING, word)
			eq(Presented(c), nil); eq(c.Hop.SignedKingPresence(false), nil)
		end
		local c, deliver = Client()
		Guild(c, deliver, "Crown Bearer-OtherRealm", "T1~P~1~OLYMPUS PRIME~1453~420~510")
		eq(Presented(c), nil)
		c.SharedPeerAllowed = function() return false end
		Passive(c, deliver, "P", 2, "1453~420~510")
		eq(Presented(c), nil)
	end)
end)

test("passive King relay: H, N and other authoritative commands still need native or signed provenance", function()
	World(function()
		local c, deliver = Client()
		local changed = 0
		c.King.Register("Z", function() changed = changed + 1 end)
		Guild(c, deliver, KING, "T1~H~1~OLYMPUS PRIME~" .. TARGET)
		Guild(c, deliver, STEWARD, "T1~N~2~OLYMPUS PRIME~" .. TARGET)
		Guild(c, deliver, KING, "T1~Z~3~OLYMPUS PRIME")
		eq(c.King.IsHandName(TARGET), false); eq(c.rdb.handsHeard, nil); eq(changed, 0)
		eq(c.learned, 0)
		Guild(c, deliver, KING, "T1~H~1~OLYMPUS PRIME~" .. TARGET, SIGNED)
		eq(c.King.IsHandName(TARGET), true, "the authenticated copy still arrives")
		Guild(c, deliver, KING, "T1~Z~3~OLYMPUS PRIME", SIGNED)
		eq(changed, 1); assert(c.learned > 0)
	end)
end)

test("passive King relay: reported Q matches only its own current lease, never a newer or proven crown", function()
	World(function()
		local c, deliver = Client()
		Passive(c, deliver, "P", 9, "1453~420~510")
		Passive(c, deliver, "P", 10, "1453~430~520")
		Passive(c, deliver, "Q", 9)
		eq(assert(Presented(c)).id, 10, "an older report's Q cannot remove the next lease")
		Passive(c, deliver, "Q", 10)
		eq(Presented(c), nil)
		Passive(c, deliver, "P", 12, "1453~400~500", SIGNED)
		local proven = assert(c.King.Location())
		Passive(c, deliver, "P", 13, "1453~900~900")
		Passive(c, deliver, "Q", 12)
		eq(c.King.Location(), proven); eq(Presented(c), proven, "a report cannot replace or hide proof")
	end)
end)

test("passive King relay: authenticated Q prevents delayed reported P from resurrecting that lease", function()
	World(function()
		local c, deliver = Client()
		Passive(c, deliver, "P", 20, "1453~400~500")
		Passive(c, deliver, "Q", 20, nil, SIGNED)
		eq(Presented(c), nil)
		c.clock = c.clock + c.Relay.SEEN_FOR + 1
		Passive(c, deliver, "P", 20, "1453~410~510")
		eq(Presented(c), nil, "a changed payload and expired transport dedupe cannot bypass revocation")
		Passive(c, deliver, "P", 21, "1453~420~520")
		eq(assert(Presented(c)).id, 21, "another lease is not revoked by the old one")
		Passive(c, deliver, "Q", 20, nil, SIGNED)
		eq(assert(Presented(c)).id, 21)
	end)
end)

test("passive King relay: stale proven realm and layer cannot be reactivated by a fresh reported presence", function()
	World(function()
		local c, deliver = Client()
		Passive(c, deliver, "o", 1, nil, SIGNED)
		assert(c.Hop.King(true))
		c.clock = c.clock + c.Hop.KING_HEARD_FRESH + 1
		c.Layers = setmetatable({ Of = function() error("stale layer must not be consulted") end }, { __index = c.Layers })
		Passive(c, deliver, "o", 2)
		local k = assert(c.Hop.King())
		eq(k.reported, true); eq(k.realm, nil); eq(k.zoneUID, nil); eq(c.Hop.King(true), nil)
	end)
end)

test("passive King relay: direct and signed presence/location remain confirmed and expire as before", function()
	World(function()
		for _, native in ipairs({ KING, SIGNED }) do
			local c, deliver = Client()
			Passive(c, deliver, "P", 3, "1453~400~500", native)
			local at = assert(c.King.Location())
			eq(Presented(c), at); eq(at.reported, nil); eq(c.Hop.SignedKingPresence(true), true)
			Passive(c, deliver, "Q", 3, nil, native)
			eq(c.King.Location(), nil); eq(Presented(c), nil)
			Passive(c, deliver, "P", 4, "1453~420~510", native)
			c.clock = c.clock + c.King.LocationExpire() + 1
			eq(c.King.Location(), nil); eq(Presented(c), nil)
		end
	end)
end)
