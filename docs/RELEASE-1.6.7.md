# Olympus 1.6.7

This update focuses on recovering cross-guild communication and census delivery, and making existing choices and access messages clearer.

- Try eligible native census routes when historical reporters are unavailable, offline, quarantined or in their refusal window. Historical retries preserve the existing twelve-candidate bound and do not displace a still-fresh positive native route.
- Keep logged chat away from provisional relays that carry census alone. The sender's own guild copy remains once, and chat can wait for a suitable authorized relay while provisional census delivery continues.
- Apply held-message expiry before every relay flush, including one triggered by a late acknowledgement. An expired line cannot be revived, and the producer's permission is checked again before eventual delivery.
- Retain an active native v2 route beyond the original fifteen-minute discovery cleanup only through a qualified heartbeat from its exact origin. Old, missing or malformed versions, mismatched scope, quarantine and expired or negative leases cannot renew it. Quiet presence suppresses the response before queueing and at send time.
- Keep an explicit profession-relisting action after Not now, withdrawal or partial opt-in, preserving the player's consent.
- Explain shared-chat denials using the existing approval, roster or participation state instead of sending an approved member back to Join Olympus.
- Cancel queued guild-position updates when position sharing is turned off. The actual send checks the current sharing choice, participation, guild, instance, moderation and quiet-presence conditions again; turning sharing back on cannot revive a position queued before withdrawal.
- Include a short English and Portuguese version letter from the developer about the slower update pace and ongoing recovery work. Retained upgrades show it once through the existing letter flow. Earlier quiet maintenance releases remain quiet, and archived letters remain available.

Cross-guild chat continues to require an authorized reachable relay. Qualified native v2 renewal requires updated endpoints; historical/v1 routes retain their previous behavior. Existing representative rotation, scope separation, quotas and independent census witnesses remain in place. This update introduces no new authority, verification bypass or automatic web upload.

## Validation

Run `bash scripts/check.sh` on the final integrated commit. The review records its actual result, source commit and package checksums separately. Preparing these notes does not establish a passing suite, remote CI, native acceptance or publication.

The recovery regressions exercise the real addon functions and their pre-fix failures. The new letter coverage exercises actual localized text, an upgrade from quiet 1.6.6, one automatic show, preserved unread history and a fresh module with retained read state. Existing quiet-maintenance and archived-letter checks remain.

Position-sharing regressions use the real Positions and Comm modules. They cover a valid send, withdrawal before dispatch, Off then On without reviving an old position, and changed eligibility before dispatch. The defect was reproduced against the pre-fix source.

## In-client checks

1. On compatible clients of two guilds, confirm cross-guild chat reaches its intended recipients once through an authorized relay, and the sender's own guild sees one copy. A local election or send attempt does not establish remote receipt.
2. With unavailable historical reporters and an eligible native group/Who contact, confirm census recovery can discover that route without filling every seat with failed reporters. Quiet clients and another region/ruleset remain excluded.
3. Keep a qualified native v2 route active past fifteen minutes, then stop its acknowledgements and observe normal expiry. A late reply must not revive a stale lease.
4. With only a census-capable provisional route, confirm census can continue while chat waits; restore a suitable route before and after the hold deadline to distinguish delivery from expiry.
5. Upgrade an existing account from 1.6.6 with the privacy page closed. Confirm the 1.6.7 letter appears once, uses the selected language and remains available in history after closing or reloading.
6. Decline or partially withdraw profession listing, then reopen Crafters and use the explicit relisting action. Confirm chat access messages match the character's actual approval and roster state.

Existing guild approvals, signed roles and saved census data are preserved. Private Olympus Link and FX Lab code remain outside the public package.
