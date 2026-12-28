-- The recorder uses both Accords, including the actual Companion privacy setter.
-- Load the real bridge and core membership rule; no duplicate gate in the test.
local ns, test, eq = ...
local ROOT = (arg and arg[0] or ''):match('^(.*)tests[/\\]run%.lua$') or './'
local function WithBridge(fn)
    local savedBridge, savedGuild, savedInGuild = OlympusBridge, GetGuildInfo, IsInGuild
    local saved = {}
    local keys = { 'db', 'rdb', 'realm', 'group', 'faction', 'me' }
    for _, key in ipairs(keys) do saved[key] = ns[key] end
    local ok, err = pcall(function()
        OlympusBridge = {}
        ns.db = { log = {}, accord = { v = ns.ACCORD_VERSION, yes = true }, chatRooms = true, addonChat = true }
        ns.rdb, ns.realm, ns.group, ns.faction, ns.me = {}, 'Realm', 'Realm', 'Alliance', 'Tester-Realm'
        local w = { guild = 'Olympus II' }
        GetGuildInfo = function() return w.guild, 'Member', 3 end
        IsInGuild = function() return w.guild ~= nil end
        local events, items, calls = {}, {}, {}
        local cns = setmetatable({ db = ns.db,
            On = function(event, run)
                events[event] = events[event] or {}
                table.insert(events[event], run)
            end,
            Fire = function(event, ...)
                for _, run in ipairs(events[event] or {}) do run(...) end
            end,
            Consent = { Register = function(item) items[item.key] = item end },
            RegisterEvent = function() end,
            Comm = setmetatable({ Handle = function() end }, { __index = ns.Comm }),
            Now = function() return 1800000000 end,
        }, { __index = ns })
        assert(loadfile(ROOT .. 'Olympus/Bridge.lua'))('Olympus', cns)
        assert(loadfile(ROOT .. 'Olympus/BridgeSections.lua'))('Olympus', cns)
        eq(type(items.companionAccord), 'table', 'real consent item registered')
        eq(ns.IsMember(), true, 'the actual core membership rule accepts the current Olympus member')
        eq(OlympusBridge.RegisterChatRecorder(function(tier, sender, text, own)
            calls[#calls + 1] = {tier, sender, text, own}
        end), true)
        fn(cns, items.companionAccord, calls, w)
    end)
    OlympusBridge, GetGuildInfo, IsInGuild = savedBridge, savedGuild, savedInGuild
    for _, key in ipairs(keys) do ns[key] = saved[key] end
    if not ok then error(err, 0) end
end

test('bridge consent: missing separate consent withholds callback', function()
    WithBridge(function(cns, item, calls)
        eq(item.get(), nil)
        eq(OlympusBridge.CompanionAccepted(), false)
        cns.RecordChat('A', 'Synthetic-Realm', 'synthetic accepted chat', false)
        eq(#calls, 0, 'no separate acceptance: callback must remain closed')
    end)
end)

test('bridge consent: explicit No withholds callback', function()
    WithBridge(function(cns, item, calls)
        item.set(false)
        eq(item.get(), false)
        eq(OlympusBridge.CompanionAccepted(), false)
        cns.RecordChat('A', 'Synthetic-Realm', 'synthetic accepted chat', false)
        eq(#calls, 0, 'explicit No: callback must remain closed')
    end)
end)

test('bridge consent: accepted separate consent permits actual recorder', function()
    WithBridge(function(cns, item, calls)
        item.set(true)
        eq(OlympusBridge.CompanionAccepted(), true)
        cns.RecordChat('A', 'Synthetic-Realm', '|cffff0000synthetic|r accepted chat', false)
        eq(#calls, 1)
        eq(calls[1][3], ns.Codec.SanitizeChat('|cffff0000synthetic|r accepted chat'), 'actual sanitizer still runs')
        eq(calls[1][1], 'A'); eq(calls[1][2], 'Synthetic-Realm'); eq(calls[1][4], false)
        cns.Fire('CHAT_LINE', 'A', 'Synthetic-Realm', 'another accepted line')
        eq(#calls, 1, 'no newly enabled historical CHAT_LINE recorder or duplicate stream')
    end)
end)

test('bridge consent: actual withdrawal closes callback immediately', function()
    WithBridge(function(cns, item, calls)
        local changes = {}
        eq(OlympusBridge.RegisterCompanionConsentObserver(function(on)
            changes[#changes + 1] = on
        end), true)
        item.set(true)
        cns.RecordChat('A', 'Synthetic-Realm', 'before withdrawal', false)
        eq(#calls, 1)
        item.set(false)
        eq(changes[1], true); eq(changes[2], false)
        eq(OlympusBridge.CompanionAccepted(), false)
        cns.RecordChat('A', 'Synthetic-Realm', 'after withdrawal', false)
        eq(#calls, 1, 'actual consent No must stop further callback content')
    end)
end)


test('bridge consent: previous disclosure version is not acceptance', function()
    WithBridge(function(cns, item, calls)
        item.set(true)
        cns.db.companionAccord.version = 0
        eq(OlympusBridge.CompanionAccepted(), false)
        cns.RecordChat('A', 'Synthetic-Realm', 'changed disclosure', false)
        eq(#calls, 0)
    end)
end)

test('bridge consent: broken companion reader fails closed', function()
    WithBridge(function(cns, item, calls)
        item.set(true)
        cns.CompanionAccordAccepted = function() error('synthetic reader failure') end
        cns.RecordChat('A', 'Synthetic-Realm', 'must not reach recorder', false)
        eq(#calls, 0)
    end)
end)

test('bridge consent: companion acceptance cannot replace the primary Accord', function()
    WithBridge(function(cns, item, calls)
        item.set(true)
        ns.db.accord = nil
        eq(ns.IsMember(), false)
        cns.RecordChat('A', 'Synthetic-Realm', 'primary not accepted', false)
        eq(#calls, 0)
    end)
end)

test('bridge consent: actual guild chat producer remains closed outside Olympus', function()
    WithBridge(function(cns, item, calls, w)
        item.set(true)
        assert(loadfile(ROOT .. 'Olympus/ChatRooms.lua'))('Olympus', cns)
        w.guild = 'Other Adventurers'
        eq(ns.IsMember(), false)
        eq(cns.ChatRooms.ReceiveGuild('native unrelated guild chat', 'Synthetic-Realm'), false)
        eq(#calls, 0, 'existing native membership boundary remains closed')
    end)
end)
