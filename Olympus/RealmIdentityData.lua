local _, ns = ...

-- Forever realm IDs recorded before build 71037 stopped returning realm names.
-- The original entries came from matching native name, realm ID and player GUID.
-- 6923/6929 match the pre-launch Blizzard directory and an independent post-launch
-- observation of both shards (sources and in-game checks in docs/BETA-TESTING.md).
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
