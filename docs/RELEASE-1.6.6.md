# Olympus 1.6.6

- Recognize two additional observed Forever PvE shards so affected characters can recover their census and shared-chat context. Later conflicting native self-identification invalidates the old identity instead of retaining an incorrect realm. Existing guild verification and access requirements still apply.
- Restore provisional census relay discovery from eligible native guild, group and Who observations when no signed relay is reachable. Existing quotas, regional separation, independent corroboration and census-only permissions remain in place; discovery still needs a native contact or an existing route.
- Restore office marks when Prat rebuilds player links, using Prat's public message-item API and Olympus's existing privacy and gamepad gates.
- Stop repeating automatic channel joins after the game refuses Olympus's native join call. A channel subsequently joined through the game can still be discovered.
- Retry recruitment-ranking reports after local queue or send failures without losing the pending report or restoring a failed attempt's cooldown. Only the keeper's acknowledgement confirms remote receipt.

No release letter or additional feature proposal is included. Private Olympus Link code remains outside the public package.

## Validation

Run `bash scripts/check.sh` on the final integrated commit. Focused regressions exercise the actual addon functions and are checked against their pre-fix code. The release review records the final suite result, exact source commit and package hashes separately; preparation of this file does not establish a passing release.

## In-client checks

1. On an affected PvE shard, check that the realm is recognized, the census can rebuild and the shared-chat access state matches the guild's existing approval. On RP/RP-PvP, preserve existing family identification and signed roles; an unrecognized raw name must not create a guessed realm.
2. In two guilds without a reachable official relay, check provisional election and census delivery. Quiet presence must not answer discovery probes. An ordinary elected client must receive no staff or verification authority. Offline simulations do not prove delivery between real regional clients.
3. With Prat installed, check office marks in the rebuilt native chat, hidden identities and gamepad/mouse switches. A simulated Prat callback is not an observed real-Prat check.
4. Check native channel refusal does not cause repeated warnings, and locally refused ranking reports remain pending until a later accepted send and remote acknowledgement.

Existing reports with distinct or unreproduced symptoms remain open for investigation; this update does not establish that every census pocket or access report is resolved.
