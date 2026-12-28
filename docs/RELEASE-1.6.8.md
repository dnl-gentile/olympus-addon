# Olympus 1.6.8

A quiet maintenance update for existing communication, census, privacy and help behavior.

- With controller input, back off an unavailable queued-addon-whisper recipient for up to ten minutes after a matching native offline response. Exclude known-offline candidates before the fallback shortlist limit, then refresh the shortlist when reachability changes. Direct native addon traffic from that recipient can establish reachability again. Ordinary player whispers remain independent; the first native offline notice can still appear.
- Prepare Treasury ranking rows once per synchronous catch-up instead of rebuilding the complete bank ranking for every admitted row. Delayed sends still check the current audience and exact current row; queue capacity, reserved bank-transfer space, repeat limits and wire contents remain unchanged.
- Avoid automatic roster census requests and reads in an unrelated guild. Recheck the guild before a delayed scan so leaving or switching guilds cannot revive older census work. Native guild UI remains available.
- Require the separate current Companion disclosure before the public chat recorder hands a line to a registered recorder, in addition to the primary Olympus Accord and existing membership checks. No, withdrawal, a missing reader or an old disclosure version withholds callbacks.
- Correct stale border/chat-mark/nameplate help and the generated answer bank: appointed offices use their verified office shields, rather than receiving the retired plain bronze portrait frame. Existing frame and honour availability is unchanged.
- Reconcile Foozie Ran's existing PvE High Council appointment in the bundled signed list. Preserve the other members, role flags, realm families and revocations. This does not infer High Council authority automatically from a native guild rank.

This release adds no new version letter, runtime interface or public API. Existing letters remain in history. Public packages exclude private Olympus Link, Companion and FX Lab source.

## Remaining limits

A Horde network without a reachable approved relay still needs an appropriate approved relay; this update does not invent authority or make that environment work without one. The exact cause of Zoe's reported native gray/silver portrait remains unresolved and is not claimed as fixed here. Treasury catch-up scaling is one demonstrated workload fix; it does not establish that every historical relay watchdog report has the same cause or that independent clients now receive every message.

## Validation

Run `bash scripts/check.sh` on the final integrated source, then record its actual result, remote CI result, source commit and package checksums in the release review. These notes do not establish a passing full suite, native acceptance or publication. Focused regressions and their pre-fix evidence are retained in the private release review; the integration owner records the final results.

## In-client checks

1. With controller input, observe a queued addon whisper to an offline candidate. Confirm retries and fallback selection stop using that recipient during the backoff, then verify recovery after direct native presence or normal expiry. No native error filter is added for controller mode.
2. As an authorized Treasury viewer, request a busy ranking catch-up. Check UI responsiveness, exact numeric rows, preserved bank-transfer capacity, and cancellation when access or the source row changes before dispatch. Local queue admission does not prove another player's receipt.
3. Outside Olympus, confirm login and the automatic ticker do not request or scan that guild's roster; enter an approved Olympus guild and confirm normal census behavior. Leaving while a request is pending must stop its delayed read.
4. With the primary Accord accepted, decline the Companion disclosure and confirm recorder callbacks remain closed; accept it, then withdraw and confirm callbacks stop. An old disclosure version must ask again.
5. Check `/oly borders`, chat-mark and nameplate help for office-shield wording. On the applicable PvE family, confirm the signed list recognizes Foozie Ran's established appointment without changing another family's roles.
