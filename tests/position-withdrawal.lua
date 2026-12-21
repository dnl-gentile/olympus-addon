-- A location choice is checked at the actual send, including a queued old dot.
-- Real Positions + Comm; only the native wire, map point and eligibility change.
local ns, test, eq, extra = ...
local FreshComm, ADDON_DIR = extra.FreshComm, extra.ADDON_DIR

local function WithPosition(fn)
	local keys = { "C_ChatInfo", "C_Map", "GetTime", "GetServerTime", "GetGuildInfo", "GetChannelName", "JoinChannelByName", "IsInGuild", "IsInInstance", "UnitClass" }
	local saved = {}; for _, key in ipairs(keys) do saved[key] = _G[key] end
	local w = { clock = 100000, x = 0.25, y = 0.5, sent = {}, member = true, shared = true }
	local ok, err = pcall(function()
		GetTime, GetServerTime = function() return w.clock end, function() return w.clock end
		GetGuildInfo = function() return "Olympus", "Member", 3 end
		GetChannelName, JoinChannelByName = function() return 0 end, function() end
		IsInGuild = function() return true end
		IsInInstance = function() return w.instance == true end
		UnitClass = function() return "Warrior", "WARRIOR" end
		C_Map = {
			GetBestMapForUnit = function() return 1429 end,
			GetPlayerMapPosition = function() return { GetXY = function() return w.x, w.y end } end,
		}
		local cns = FreshComm()
		cns.db, cns.rdb = { sharePosition = false, showMates = false }, {}
		cns.IsMember = function() return w.member end
		cns.SharedToolsHere = function() return w.shared end
		cns.QuietPresence = function() return w.quiet == true end
		cns.Relay = { On = function() return false end }
		cns.WatchChat = { Barred = function() return w.sanction and "test" or nil end }
		cns.WorldMapIcons = function() return false end
		cns.Pins = function() return {} end
		cns.Print, cns.Log = function() end, function() end
		local login
		cns.On = function(event, callback) if event == "LOGIN" then login = callback end end
		C_ChatInfo.SendAddonMessage = function(_, msg, dist, target)
			w.sent[#w.sent + 1] = { msg = msg, dist = dist, target = target }
			return 0
		end
		assert(loadfile(ADDON_DIR .. "Positions.lua"))("Olympus", cns)
		assert(login)()
		function w.tick()
			cns.clock = w.clock
			assert(cns.timers.positions)()
		end
		function w.pump() cns.Comm.Pump() end
		function w.dots()
			local dots = {}
			for _, sent in ipairs(w.sent) do if sent.msg:sub(1, 3) == "P1~" then dots[#dots + 1] = sent end end
			return dots
		end
		fn(w, cns.Positions, cns.Comm, cns)
	end)
	for _, key in ipairs(keys) do _G[key] = saved[key] end
	if not ok then error(err, 0) end
end

test("position withdrawal: sharing on sends one native guild dot", function()
	WithPosition(function(w, P)
		P.SetSharing(true); w.tick(); w.pump()
		local dots = w.dots()
		eq(#dots, 1); eq(dots[1].dist, "GUILD")
		local dot = assert(ns.Codec.DecodePosition(dots[1].msg))
		eq(dot.mapID, 1429); eq(dot.x, 0.25); eq(dot.y, 0.5)
	end)
end)

test("position withdrawal: No drops a guild dot queued before the answer", function()
	WithPosition(function(w, P, C)
		P.SetSharing(true); w.tick()
		assert(C.QueueSize() > 0, "the real queue holds the position")
		P.SetSharing(false); w.pump()
		eq(#w.dots(), 0, "nothing reaches the native send after withdrawal")
		eq(C.QueueSize(), 0)
	end)
end)

test("position withdrawal: Off then On never revives an old dot and permits a new one", function()
	WithPosition(function(w, P)
		P.SetSharing(true); w.tick()
		P.SetSharing(false); P.SetSharing(true); w.pump()
		eq(#w.dots(), 0, "the old position remains cancelled after a fresh Yes")
		w.clock, w.x = w.clock + 30, 0.4
		w.tick(); w.pump()
		local dots = w.dots(); eq(#dots, 1)
		eq(assert(ns.Codec.DecodePosition(dots[1].msg)).x, 0.4, "only the new position leaves")
	end)
end)

test("position withdrawal: the actual send rechecks instance, sanction and participation", function()
	for _, condition in ipairs({ "instance", "sanction", "shared", "quiet" }) do
		WithPosition(function(w, P)
			P.SetSharing(true); w.tick()
			w[condition] = condition ~= "shared"
			w.pump()
			eq(#w.dots(), 0, condition .. " holds the queued dot")
		end)
	end
end)
