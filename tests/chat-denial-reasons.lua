-- Native /ol refusals must explain the same existing gate as the Chat page.
-- This exercises Channels.Send/CanWrite and the actual enrollment/Verify/roster
-- functions; it never changes those checks or provides an alternate send path.
local ns, test, eq = ...
local ROOT = debug.getinfo(1, "S").source:sub(2):match("^(.*)tests[/\\]chat%-denial%-reasons%.lua$") or "./"
local AT, REALM, GUILD = 1795000000, "CAMWOWUS1Realm2PvE", "Olympus Azure"
local GM = "Guild Master-" .. REALM

local function Client()
	local model = assert(loadfile(ROOT .. "tests/gamepad.lua"))("--debug")
	local c, live = model.Session(false, { surname = "Francis", realmFrom = function() return REALM end,
		setup = function(state)
			state.now = AT
			state.units.player.guild, state.units.player.rankIndex = GUILD, 4
			state.roster = {
				{ "Tester Francis", "Member", 4, 60, "Warrior", "Elwynn Forest", "", "", true, 0, "WARRIOR" },
				{ "Guild Master", "Leader", 0, 60, "Mage", "Stormwind City", "", "", true, 0, "MAGE" },
			}
		end })
	return c, live
end

local function Approve(live)
	local entry = { k = "A", at = AT - 5, guild = GUILD, gm = GM, by = "Council Witness-" .. REALM }
	live.rdb.verify = { list = { [live.Fold(GUILD)] = entry } }
	return entry
end

local function Refused(c, live, textKey)
	local expected = live.L[textKey]
	local before = #c.printed
	local ok, why = live.Channels.Send("A", "must never leave this client")
	eq(ok, false); eq(why, "federation")
	local printed = table.concat(c.printed, " ", before + 1)
	assert(printed:find(expected, 1, true), "Send explains the existing gate: expected " .. expected .. "; got " .. printed)
	eq(live.Channels.CanUse("A"), false, "a better explanation grants no channel")
	before = #c.printed
	eq(live.Channels.CanWrite("A", true), false)
	printed = table.concat(c.printed, " ", before + 1)
	assert(printed:find(expected, 1, true), "CanWrite explains the same gate: " .. printed)
	local received, reason = live.Channels.Receive("CHANNEL", GM, live.Codec.EncodeChat("A", GUILD, 1, "MA", "must not be admitted"))
	eq(received, false); eq(reason, "federation", "incoming authorization is unchanged")
end

test("chat denial reason: a pending guild explains missing approval without requiring the UI module", function()
	local c, live = Client()
	eq(live.SharedToolsHere(), false)
	live.UI = nil
	Refused(c, live, "CHAT_ACCESS_PENDING")
end)

test("chat denial reason: approved guild with incomplete or stale roster is not told to join again", function()
	local c, live = Client()
	local entry = Approve(live)
	assert(live.SharedToolsHere(), "baseline is an approved current guild")
	live.Roster.complete = false
	Refused(c, live, "CHAT_ACCESS_ROSTER")
	live.Roster.complete = true
	live.Roster.snapshotAt = AT - live.Roster.AUTHORITY_FRESH - 1
	Refused(c, live, "CHAT_ACCESS_ROSTER")
	eq(live.rdb.verify.list[live.Fold(GUILD)], entry, "the retained approval is not replaced")
	live.Roster.snapshotAt = AT
	eq(live.SharedToolsHere(), true, "fresh native evidence restores the existing authorization")
	eq(live.Channels.CanWrite("A"), true)
end)

test("chat denial reason: revoked approval and changed leadership keep distinct explanations and denials", function()
	local c, live = Client()
	local entry = Approve(live)
	entry.k = "R"
	Refused(c, live, "CHAT_ACCESS_REVOKED")
	entry.k = "A"
	live.rdb.guilds[GUILD].leader = "Another Master"
	Refused(c, live, "CHAT_ACCESS_LEADERSHIP")
	live.Roster.complete = false
	Refused(c, live, "CHAT_ACCESS_ROSTER")
end)

test("chat denial reason: suspended guild and obsolete locale fall back without changing membership", function()
	local c, live = Client()
	Approve(live)
	live.Data.NetOff = function() return true end
	Refused(c, live, "CHAT_ACCESS_SUSPENDED")
	eq(live.IsMember(), true, "shared participation does not erase guild membership")
	live.Data.NetOff = function() return false end
	live.Roster.complete = false
	live.L.CHAT_ACCESS_ROSTER = nil
	Refused(c, live, "RESTART_NEEDED")
end)
