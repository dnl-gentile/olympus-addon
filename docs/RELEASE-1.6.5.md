# Olympus 1.6.5 candidate

Automatic tithe reminders are paused in this build: daily prompts, mailbox/trade reminders and legacy overdue notices remain silent even when an older preference enabled them. Manual payments, positive receipts and retained accounting records stay available. Genuine appointment changes remain separate from payment reminders.

Olympus's own chat headers now reuse the existing verified office marks, including the High Council dragon and chosen icon. Cover names, hidden Council identities, net-off, chatmark preferences and gamepad transitions retain their existing privacy rules. Ordinary members get no additional star in this window. No new release letter is added.

## Validation

Run `bash scripts/check.sh` on the final source. Focused regressions exercise actual addon reminder handlers, queued native dispatch, legacy incoming notices and the rendered chat headers. The new reminder regressions fail against the previous source. Existing legacy reminder protocol tests explicitly opt in only to keep exercising its retained authorization and pacing checks; the new policy tests retain the production default.

In the client, keep an old reminder preference enabled and check login, mailbox/trade and overdue-notice reception: no automatic tithe prompt should appear. Confirm that the manual ledger/payment view remains available without sending gold. Inspect an already verified Council member's dragon/icon in Olympus chat; switch chatmarks off/on and gamepad/mouse, then check a covered or hidden identity. The tests do not establish acceptance in the live client or network-wide convergence.

## Scope for review

The Council/news interface reference and event-planning UI await the author's design review. This build does not claim to resolve cross-guild chat, unknown native realm identity, missing member proofs, census divergence or the separately reviewed guild-forwarding security finding. The transport prototype is preserved in a separate local review worktree because it caused compatibility failures. No private Link code, new authority, guessed realm ID, accounting reset or verification reset belongs in this candidate.
