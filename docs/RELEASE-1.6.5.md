# Olympus 1.6.5

## Player-facing changes

- Recover a native realm identity discovered after login, without repeating addon initialization. This restores the corresponding saved realm context and restarts network discovery rather than remaining permanently in the unknown context. Observed native RP and RP-PvP character IDs can select their ruleset family while the raw realm name is unavailable; they do not invent a raw realm name.
- Restore the current character's signed roles and direct census publication in those native RP/RP-PvP contexts. Incoming players still need their own qualified identity and existing signature checks; the local character's fallback never authenticates a peer.
- Recover cross-guild chat while a fresh native membership witness is being obtained: bounded retries, retained distinct lines, duplicate suppression and original arrival times. An already authenticated day-to-day guild official can serve as the narrow membership fallback when caretakers are offline. This grants neither rank nor guild approval.
- Cancel old-scope census queries, packets, membership proofs and relay sessions when the native realm changes. Request a fresh native roster and reapply checked bundled or local leadership lists to the recovered context. Preserve newer saved approvals and valid dated observations; queries and collectors are not installed twice.
- Exclude relay candidates whose existing native or signed metadata proves they belong to another region. Unknown bootstrap routes remain available, and ordinary provisional relays keep their bounded census-only role.
- Explain shared-chat unavailability accurately for recognized Olympus members, instead of misidentifying them as outsiders. The underlying access checks remain in place.
- Keep automatic tithe reminders silent, including legacy overdue notices. Mandatory tithe collection stays paused on Forever, including Prime; historical records, receipts and voluntary accounting remain available.
- Use verified office marks in Olympus chat, including the High Council dragon and chosen icon. Cover names, hidden identities, net-off, preferences and gamepad transitions retain their privacy rules. Ordinary members receive no additional star.
- Add a Council/news bulletin and event-planning view. Public visibility and existing High Council editing permissions remain separate.
- Add the matching interface-layout bridge for the separate Olympus FX Lab addon. The full-size studio supports native artwork, selecting and moving supported Olympus widgets, resizing, undo/redo, local profiles and portable data-only export. Editing requires explicit local consent; combat, gamepad mode and revocation park the editor and restore the normal UI.

No new release letter is added. The public addon ZIP does not include private Olympus Link modules or the separate FX Lab editor.

## Validation

Run `bash scripts/check.sh` on the final integrated commit, then package that exact clean source. The integration review records complete command results and package hashes separately. Focused tests alone are not evidence that the final full suite passed.

The new realm regressions execute Core itself, preserve one INIT/LOGIN, and check late native self-identity sources. Data regressions exercise the actual selected saved store, scheduled callbacks, queued permits and cross-context witness isolation. Chat regressions exercise actual receiving handlers, membership retries and held relay guards. Each bug regression was checked against its original source in a scratch or temporarily restored copy. Simulated known-realm clients bind their own-role checks to their own actor, and the player-menu fixture distinguishes an outsider's native guild from the current player's guild; existing assertions are retained.

Legacy tithe protocol tests may explicitly opt in only to exercise retained authorization and pacing; policy tests use production defaults. The gamepad pass covers registered native UI integrations. Public layout-bridge checks remain in the addon suite. Standalone editor checks run in its separate private workspace.

The API fixture was regenerated from the Windows client's native 1.60.1.71309 UI export, and all ten registry source pins matched. CI installs Pillow for both texture checks and uses the existing 512-MiB collection watermark; every test still runs with the interpreter and without a filter.

## In-client acceptance

1. On an affected Forever character, allow a late native realm name or send a normal message whose native metadata includes the exact player GUID and realm. Confirm the unknown context recovers, saved approvals remain, the census requests new data, and chat/preferences use the recovered context. On the observed native RP and RP-PvP IDs, check the proper family and own signed roles even while the raw realm name remains unknown. Other unrecognized native IDs stay unknown until supported by native evidence; peer assertions do not fill them.
2. In two enrolled guilds, test chat with both caretakers offline and authenticated officials online. Distinct lines should arrive once after a valid fresh witness. Stale, revoked or ordinary rank-2 members must remain unable to attest. A local successful send is not proof of remote receipt.
3. Keep old reminder preferences enabled and check login, mailbox, trade and incoming legacy overdue notices. No automatic tithe prompt or mandatory collection should appear; retained receipts and manual contribution history should remain.
4. Inspect Council chat marks, the Council/news view and event permissions at normal and alternate UI scales. Test covered identities and chatmarks off/on.
5. For authorized editor testers, install the matching privately distributed FX Lab package, grant consent, and exercise `/fxlab interface` and `/fxlab panels`. Check mouse drag/resize, local save/reload, profile export/import and cancel. Enter combat, switch gamepad/mouse and revoke consent: normal UI must return without granting access elsewhere. The public addon package contains only the bridge.

## Deliberately separate review

PR 133's proposed EU steward protocol adds delegated relay authority and signed relay lists. It is not a drop-in delivery fix: delegation limits, rollback prevention, refused-send recovery and realm-change integration need review before importing that protocol. Existing provisional relays remain census-only; this candidate does not grant arbitrary chat authority to an elected ordinary client.

Actual live realm availability, peer-to-peer delivery and visual acceptance remain client checks. These changes do not establish that every census pocket or every report from every addon version has been resolved.
