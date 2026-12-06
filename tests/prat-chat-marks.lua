local test, eq, Session, GP = ...

-- Prat 3.9.117 services/chatsections.lua registers sections relative to LL (the opening
-- player link). addon/addon.lua fires Prat_PreAddMessage before rebuilding the displayed line.
test("Prat reconstructed chat keeps Olympus's marks through input changes and registration retries", function()
	local part, callback, partAttempts, callbackAttempts = nil, nil, 0, 0
	local failPart, failCallback = true, true
	local prat = {
		RegisterMessageItem = function(key, anchor, position)
			eq(anchor, "LL"); eq(position, "after")
			partAttempts = partAttempts + 1
			if failPart then error("failed to add the section") end
			part = key
		end,
		RegisterChatEvent = function(owner, event, fn)
			eq(type(owner), "table"); eq(event, "Prat_PreAddMessage")
			callbackAttempts = callbackAttempts + 1
			if failCallback then error("failed to add the callback") end
			callback = fn
		end,
	}
	local C, ns = Session(true, { setup = function(client) rawset(client.env, "Prat", prat) end })
	GP.Covers("chat-marks")
	eq(partAttempts, 0, "gamepad login")
	eq(callbackAttempts, 0)
	C.Switch(false); C.Advance(1)
	assert(partAttempts > 0, "mouse mode registers the Prat section")
	eq(callbackAttempts, 0, "no callback until the section exists")
	failPart = false
	ns.Borders.ChatRefresh()
	assert(part, "registered section")
	eq(callbackAttempts, 1)
	eq(callback, nil)
	local registrations = partAttempts
	failCallback = false
	ns.Borders.ChatRefresh(); ns.Borders.ChatRefresh()
	eq(partAttempts, registrations, "the successful section is retained")
	eq(callbackAttempts, 2, "one retry, then no duplicate callback")
	assert(ns.Borders.ChatStatusLine():find("Prat", 1, true))
	local sender, player, text = "Queen Test-Realm", "|cffff0000Queen Test|r", "hello"
	local member = true
	ns.IsMember = function() return member end
	ns.IsQueenCharacter = function(who) return who == sender end
	ns.Channels.RoleBadge = function(who) return who == sender and "|Tcoin:14|t" or "" end
	local B = ns.Borders
	local native = assert(C.nameFilters[1])
	local marked = assert(native("CHAT_MSG_SAY", player, text, sender))
	assert(marked:find("|Tcoin:14|t", 1, true) and marked:find("queen-dragon", 1, true), marked)
	local function Line(event, name, body, from)
		local message = { PLAYER = name, ARGS = { body, from } }
		callback("Prat_PreAddMessage", message, C.env.ChatFrame1, event)
		eq(message.PLAYER, name, "the original player link text")
		return message[part]
	end
	eq(Line("CHAT_MSG_SAY", player, text, sender) .. player, marked)
	eq(Line("CHAT_MSG_GUILD", player, text, sender) .. player, native("CHAT_MSG_GUILD", player, text, sender))
	eq(Line("CHAT_MSG_SAY", marked, text, sender), nil, "already decorated")
	local queenOnly = marked:gsub("^|Tcoin:14|t", "")
	eq(Line("CHAT_MSG_SAY", queenOnly, text, sender), "|Tcoin:14|t", "only the absent badge")
	eq(Line("CHAT_MSG_SAY", player, text, "Stranger-Realm"), nil, "use the sender from the original event")
	eq(Line("CHAT_MSG_SYSTEM", player, text, sender), nil)
	member = false
	eq(Line("CHAT_MSG_SAY", player, text, sender), nil, "membership revoked with a cached mark")
	member = true
	local secret = {}
	C.env.issecretvalue = function(value) return value == secret end
	for _, line in ipairs({ { secret, player, text, sender }, { "CHAT_MSG_SAY", secret, text, sender },
		{ "CHAT_MSG_SAY", player, secret, sender }, { "CHAT_MSG_SAY", player, text, secret } }) do
		eq(Line(unpack(line)), nil, "secret input")
	end
	local inaccessible = setmetatable({}, { __index = function() error("unreadable") end })
	callback("Prat_PreAddMessage", inaccessible, C.env.ChatFrame1, "CHAT_MSG_SAY")
	local hiddenArgs = { PLAYER = player, ARGS = secret }
	callback("Prat_PreAddMessage", hiddenArgs, C.env.ChatFrame1, "CHAT_MSG_SAY")
	eq(hiddenArgs[part], nil)
	B.ChatSlash("off")
	eq(Line("CHAT_MSG_SAY", player, text, sender), nil, "marks disabled")
	B.ChatSlash("on")
	C.Switch(true)
	eq(Line("CHAT_MSG_SAY", player, text, sender), nil, "inert immediately on transition")
	C.Advance(1)
	eq(Line("CHAT_MSG_SAY", player, text, sender), nil)
	C.Switch(false); C.Advance(1)
	eq(Line("CHAT_MSG_SAY", player, text, sender) .. player, marked)
	eq(partAttempts, registrations); eq(callbackAttempts, 2)
end)

test("Prat loaded after chat login adds its section without replacing the native filter", function()
	local C, ns = Session(false)
	local native = assert(C.nameFilters[1])
	local section, registrations = nil, 0
	local prat = {
		RegisterMessageItem = function(key) section = key end,
		RegisterChatEvent = function() registrations = registrations + 1 end,
	}
	rawset(C.env, "Prat", prat)
	C.Fire("ADDON_LOADED", "OtherAddon")
	eq(section, nil)
	C.Fire("ADDON_LOADED", "Prat-3.0")
	assert(section, "the late Prat addon")
	C.Fire("ADDON_LOADED", "Prat-3.0")
	eq(registrations, 1)
	eq(C.nameFilters[1], native); eq(#C.nameFilters, 1)
	eq(rawget(C.env, "Prat"), prat)
	assert(ns.Borders.ChatStatusLine():find("Prat", 1, true))
end)
