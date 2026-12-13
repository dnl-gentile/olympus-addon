local _, ns = ...

-- Forever realm IDs recorded before build 71037 stopped returning realm names.
-- The original entries came from matching native name, realm ID and player GUID.
-- 6923/6929 come from the pre-launch Blizzard directory. In-game guild rosters
-- independently verify their PvE family (sources in docs/BETA-TESTING.md).
-- These identify realms only. Signed lists still establish every player's authority.
ns.FOREVER_REALMS_BY_ID = {
	[6794] = "CAMWOWUS1Realm1PvE",
	[6796] = "CAMWOWUS2Realm1PvE",
	-- Own native name/id/GUID agree in issue #120 (Forever build 70959, project 18).
	[6797] = "CAMWOWAU1Realm1PvE",
	[6921] = "CAMWOWUS1Realm3PvE",
	[6923] = "CAMWOWUS1Realm5PvE",
	[6924] = "CAMWOWUS1Realm6PvP",
	[6925] = "CAMWOWUS1Realm7PvE",
	[6929] = "CAMWOWUS2Realm3PvE",
	[6931] = "CAMWOWUS2Realm5PvE",
	[6933] = "CAMWOWUS2Realm7PvE",
}

-- The other player realms of the same pre-launch directory (the US/AU table of the page
-- docs/BETA-TESTING.md names), which no client reported with its own name and ID before build
-- 71037. Every pair above agrees with that directory, 6923 and 6929 included. These are weaker
-- than an observation and are never used alone: Core takes one only for a character whose own
-- native guild roster shows the same ruleset family (Core.lua's RosterFamily), and a raw realm
-- this client observes itself always replaces it. They also name a guildmate's shard where a
-- roster row's GUID is read for its family or region.
ns.FOREVER_DIRECTORY_REALMS_BY_ID = {
	[6798] = "CAMWOWUS1Realm2PvP",
	[6800] = "CAMWOWUS2Realm2PvP",
	[6801] = "CAMWOWAU1Realm2PvP",
	[6922] = "CAMWOWUS1Realm4PvP",
	[6926] = "CAMWOWUS1Realm8PvP",
	[6927] = "CAMWOWUS1Realm9RPPvP",
	[6928] = "CAMWOWUS1Realm10RP",
	[6930] = "CAMWOWUS2Realm4PvP",
	[6932] = "CAMWOWUS2Realm6PvP",
	[6934] = "CAMWOWUS2Realm8PvP",
	[6935] = "CAMWOWUS2Realm9RPPvP",
	[6936] = "CAMWOWUS2Realm10RPPvP",
	[7055] = "CAMWOWUS2Realm11RP",
	[7056] = "CAMWOWAU1Realm3RP",
	[7057] = "CAMWOWAU1Realm4RPPvP",
}

-- Independent native ruleset evidence. In #76, #79, #110 and #120, a client
-- with matching PvE realm name, native realm ID and own GUID found 6923 and
-- 6929 in its native guild roster. Forever guilds share one ruleset (Blizzard
-- article 24315821). In build 71139 the native ruleset chooser and own player
-- GUID directly established RP and RP-PvP. A ruleset alone never supplies a raw realm.
ns.FOREVER_OWN_FAMILY_BY_ID = {
	[6923] = "ForeverPvE",
	[6928] = "ForeverRP",
	[6929] = "ForeverPvE",
	[6936] = "ForeverRPPvP",
}
