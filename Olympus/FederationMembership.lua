local _, ns = ...
local M = {}
ns.FederationMembership = M

-- Membership witnesses travel only by direct addon whisper. A viewer asks its own
-- caretaker first; its authenticated day-to-day official is a bounded fallback.
-- Each acting witness must see the relevant person in a fresh native roster.
-- This attests membership alone, never rank, a guild approval or officer powers.
local FRESH, WAIT, RETRY, ROUND_WAIT, ROUNDS = 90, 180, 8, 45, 3
local PENDING_MAX, PROOF_MAX, CALLBACKS_MAX = 24, 128, 64
local scope, serial, pending, proofs, budget = nil, 0, {}, {}, {}
local stats = { rounds = 0, queued = 0, expired = 0, full = 0, replayed = 0 }

local function Same(a, b)
	return type(a) == "string" and type(b) == "string" and ns.Fold(a) == ns.Fold(b)
end

local function Context()
	local p = ns.FederationProgram
	local revision = p and p.EnrollmentRevision and p.EnrollmentRevision()
	local now = revision and ns.Data.ServerTime()
	if type(now) ~= "number" or ns.IsSecret(now) or now <= 0 or not ns.IsMember()
		or ns.QuietPresence() or ns.ChatLocked() then return end
	local own = p.LocalEnrollment(now)
	if not own then return end
	local current = ("%s~%s~%s~%s~%s"):format(ns.realm, ns.faction, ns.group, own, revision)
	if scope ~= current then
		scope, pending, proofs, budget = current, {}, {}, {}
	end
	return p, now, revision, own, current
end

local function Exact(name)
	if type(name) ~= "string" or ns.IsSecret(name) or #name > 96 or name:find("[~|%c]") then return false end
	local player, realm = name:match("^([^%-]+)%-([^%-]+)$")
	if not player or not ns.InGroup(realm) then return false end
	local region = (ns.realm or ""):match("^CAMWOW(%u%u)")
	return not region or realm:match("^CAMWOW(%u%u)") == region
end

local function Moderated(name, guild)
	return ns.Data.NetOff(guild) or (ns.Moderation and ns.Moderation.Hides and ns.Moderation.Hides(name, guild))
end

local function NativeStamp(name, guild, now)
	local roster = ns.Roster.Fresh()
	local at = roster and roster.serverAt
	if roster and Same(roster.guild, guild) and type(at) == "number" and not ns.IsSecret(at)
		and at > 0 and at <= now and now - at < FRESH and ns.Roster.RankOf(name) ~= nil then return at end
end

local function Prune(rows, now)
	local n = 0
	for k, row in pairs(rows) do
		if row.untilAt <= now then rows[k] = nil else n = n + 1 end
	end
	return n
end

local function RequestKey(name, guild)
	return ns.Fold(name) .. "~" .. ns.Fold(guild)
end

local function Witness(p, name, guild, now)
	local role = p.Role(name, guild, now)
	return role == "caretaker" or role == "official"
end

local function Holders(p, guild, now)
	local caretaker, official = p.Roleholders(guild)
	if not Exact(caretaker) or p.Role(caretaker, guild, now) ~= "caretaker" then caretaker = nil end
	if not Exact(official) or p.Role(official, guild, now) ~= "official" then official = nil end
	return caretaker, official
end

-- A guild-less caller can reuse a live attestation from a prior exact-guild action.
function M.Guild(name)
	local p, now = Context()
	if not p or not Exact(name) then return nil end
	local key = ns.Fold(name)
	local row = proofs[key]
	if row then
		if now < row.untilAt and p.IsEnrolled(row.guild, now) and Witness(p, row.peer, row.guild, now)
			and not Moderated(name, row.guild) then return row.guild end
		proofs[key] = nil
	end
end

function M.Allowed(name, guild)
	local witnessed = M.Guild(name)
	return witnessed ~= nil and (guild == nil or Same(guild, witnessed))
end

local function Budget(now, name)
	local n = Prune(budget, now)
	local key = ns.Fold(name)
	local row = budget[key]
	if not row then
		if n >= 32 then return false end
		row = { untilAt = now + 10, count = 0 }
		budget[key] = row
	end
	if row.count >= 6 then return false end
	row.count = row.count + 1
	return true
end

local function Forward(p, now, rev, own, current, requester, guild, name, nonce)
	if not Witness(p, ns.me, own, now) or not p.IsEnrolled(guild, now) or Same(own, guild)
		or not NativeStamp(requester, own, now) or Moderated(requester, own) or Moderated(name, guild)
		or not Budget(now, requester) then return false end
	local caretaker, official = Holders(p, guild, now)
	-- The fourth nonce component is a retry hint, not authority. Old clients keep
	-- treating it as opaque and use their existing caretaker route.
	local round = tonumber(nonce:match("^%x+%-%x+%-%x+%-(%x+)$") or "1", 16)
	local other = round >= 2 and official or caretaker
	other = other or caretaker or official
	if not other then return false end
	local word = table.concat({ "FM", "V", rev, nonce, requester, name }, "~")
	return ns.Comm.Whisper(other, word, nil, true, false, nil, { guard = function()
		local policy, time, _, _, key = Context()
		return key == current and time - now < WAIT and Witness(policy, ns.me, own, time)
			and policy.IsEnrolled(guild, time) and Witness(policy, other, guild, time) and NativeStamp(requester, own, time) ~= nil
			and not Moderated(requester, own) and not Moderated(name, guild)
	end })
end

-- Retain a bounded set of packets while up to three queries find a live witness.
-- A failed local admission retries without losing those packets. The absolute
-- lookup deadline is separate from the unchanged native proof lifetime.
local function Attempt(key, request)
	local p, now, revision, own, current = Context()
	if not p or current ~= request.scope or pending[key] ~= request or now >= request.untilAt then return end
	if request.rounds >= ROUNDS or Moderated(request.name, request.guild) then return end
	local caretaker, official = Holders(p, own, now)
	local peer, other = Holders(p, request.guild, now)
	local round = request.rounds + 1
	local first = round >= 2 and official or caretaker
	first = first or caretaker or official
	local sent = false
	if first and (peer or other) then
		local nonce = request.baseNonce .. "-" .. ("%x"):format(round)
		request.nonces[nonce] = true
		request.peers = { [ns.Fold(peer or other)] = true }
		if other then request.peers[ns.Fold(other)] = true end
		if Same(ns.me, first) then
			sent = Forward(p, now, revision, own, current, ns.me, request.guild, request.name, nonce)
		else
			local word = table.concat({ "FM", "Q", revision, nonce, request.guild, request.name }, "~")
			sent = ns.Comm.Whisper(first, word, nil, true, false, nil, { guard = function()
				local policy, time, _, _, s = Context()
				return s == current and pending[key] == request and time < request.untilAt
					and policy.IsEnrolled(request.guild, time) and not Moderated(request.name, request.guild) and Witness(policy, first, own, time)
				end })
		end
		if sent then request.rounds = round; stats.rounds = stats.rounds + 1 end
	end
	ns.After(sent and ROUND_WAIT or RETRY, "membership witness retry", function() Attempt(key, request) end)
end

function M.Request(name, guild, callback, callbackKey)
	local p, now, revision, own, current = Context()
	if not p or not Exact(name) or type(guild) ~= "string" or ns.IsSecret(guild)
		or Same(own, guild) or not p.IsEnrolled(guild, now) or Moderated(name, guild) then return false end
	local key = RequestKey(name, guild)
	local found = pending[key]
	if found and found.untilAt > now then
		if type(callback) == "function" and not (callbackKey and found.callbackKeys[callbackKey]) then
			if #found.callbacks >= CALLBACKS_MAX then stats.full = stats.full + 1; return false end
			found.callbacks[#found.callbacks + 1] = callback
			if callbackKey then found.callbackKeys[callbackKey] = true end
		end
		return true
	end
	if Prune(pending, now) >= PENDING_MAX then stats.full = stats.full + 1; return false end
	serial = serial % 65535 + 1
	local nonce = ("%x-%x-%x"):format(now, math.random(1, 1073741823), serial)
	local request = { untilAt = now + WAIT, name = name, guild = guild, baseNonce = nonce,
		scope = current, rounds = 0, nonces = {}, peers = {}, callbackKeys = {},
		callbacks = type(callback) == "function" and { callback } or {} }
	if callbackKey then request.callbackKeys[callbackKey] = true end
	pending[key] = request
	stats.queued = stats.queued + 1
	ns.After(WAIT, "membership witness expiry", function()
		if pending[key] == request then
			pending[key] = nil
			stats.expired = stats.expired + 1
			if ns.Log then ns.Log("membership witness expired: %d deferred actions", #request.callbacks) end
		end
	end)
	Attempt(key, request)
	return true
end

local function SendWitness(p, now, rev, own, current, sender, nonce, viewer, name)
	if not Exact(viewer) or not Witness(p, ns.me, own, now) or Moderated(name, own) then return false end
	local origin
	for guild in pairs(p.Caretakers()) do
		local caretaker, official = Holders(p, guild, now)
		if (Same(caretaker, sender) or Same(official, sender)) and not Same(guild, own) then origin = guild; break end
	end
	local at = origin and not Moderated(viewer, origin) and NativeStamp(name, own, now)
	if not at or not Budget(now, sender) then return false end
	local word = table.concat({ "FM", "P", rev, nonce, at, name }, "~")
	return ns.Comm.Whisper(viewer, word, nil, true, false, nil, { guard = function()
		local policy, time, _, _, key = Context()
		return key == current and time - now < WAIT and time - at <= FRESH
			and Witness(policy, ns.me, own, time) and Witness(policy, sender, origin, time)
			and NativeStamp(name, own, time) ~= nil and not Moderated(name, own) and not Moderated(viewer, origin)
	end })
end

local function ReceiveWitness(p, now, sender, nonce, at, name)
	at = tonumber(at)
	if not at or at > now or now - at >= FRESH then return false end
	for key, request in pairs(pending) do
		if request.untilAt > now and request.nonces[nonce] and request.peers[ns.Fold(sender)] and Same(name, request.name)
			and p.IsEnrolled(request.guild, now) and Witness(p, sender, request.guild, now) and not Moderated(name, request.guild) then
			pending[key] = nil
			local heldKey = ns.Fold(name)
			if not proofs[heldKey] and Prune(proofs, now) >= PROOF_MAX then return false end
			proofs[heldKey] = { guild = request.guild, peer = sender, untilAt = at + FRESH }
			for _, callback in ipairs(request.callbacks) do
				stats.replayed = stats.replayed + 1
				ns.SafeCall("federation membership replay", callback, request.guild)
			end
			return true
		end
	end
	return false
end

function M.Receive(dist, sender, text)
	if dist ~= "WHISPER" or not Exact(sender) or type(text) ~= "string" or ns.IsSecret(text) or #text > 255
		or (ns.Relay and ns.Relay.Hop and ns.Relay.Hop()) then return false end
	local op, rev, nonce, field, name = text:match("^FM~([QVP])~(%d+)~([%x%-]+)~([^~]+)~([^~]+)$")
	if not op or #nonce > 32 or not Exact(name) then return false end
	local p, now, revision, own, current = Context()
	if not p or tonumber(rev) ~= revision then return false end
	if op == "Q" then return Forward(p, now, revision, own, current, sender, field, name, nonce) end
	if op == "V" then return SendWitness(p, now, revision, own, current, sender, nonce, field, name) end
	return ReceiveWitness(p, now, sender, nonce, field, name)
end

ns.Comm.Handle("FM", M.Receive)

function M.Stats()
	local out = { waiting = 0, held = 0 }
	for key, value in pairs(stats) do out[key] = value end
	for _, request in pairs(pending) do out.waiting, out.held = out.waiting + 1, out.held + #request.callbacks end
	return out
end


local function Forget()
	scope, pending, proofs, budget = nil, {}, {}, {}
end

ns.On("VERIFY_CHANGED", Forget)
ns.On("REALM_IDENTITY_CHANGED", Forget)
ns.On("QUIET_PRESENCE_CHANGED", function(on) if on then Forget() end end)
ns.On("ACCORD_CHANGED", function(accepted) if not accepted then Forget() end end)
ns.RegisterEvent("PLAYER_GUILD_UPDATE", function(unit) if not unit or unit == "player" then Forget() end end)
