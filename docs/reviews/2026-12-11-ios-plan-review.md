# iOS SwiftUI plan review

Review of `docs/plans/2026-12-11-ios-swiftui-app-plan.md` at `4bdd8c2`, 2026-12-11.

## Reviewers

| Reviewer | Independence | Rounds run | Result |
|---|---|---|---|
| Gemini, through the Antigravity CLI (`agy`) | independent, cross-family | 1 | about 30 findings across encryption, sync, editor, platform and estimate |
| primary (Claude Code) | primary-native | 1 | checked every finding that named code against the code |

The first Gemini run produced nothing: its CLI could not get permission to read files
in headless mode. The second run had the plan, `CLAUDE.md`, the five crypto files,
`syncEngine.ts` and the editor's extension list pasted into the prompt, with no tools.

## Disposition

Every finding that named a file and line was checked and held. These were folded into
the plan in the commit that adds this file:

- Encryption: recovery wrap AAD and no KDF; key-check sentinel, AAD and the
  `vault.keyCheckVersion` generation-counter trap; new-vault, migration and re-wrap
  flows; `unsupported` and `malformed` vaults never overwritten; GCM tag layout against
  CryptoKit; lowercase UUIDs; libsodium memory in bytes; content-hash encoding and JSON
  escaping; share payload and token format; recovery-key parser rules; key check on
  the Face ID restore path.
- Sync: raw-string `updated_at` compare-and-swap and the four zero-row cases; rebuild
  re-queues tag links; per-entity batch barriers and the concurrency limit of 6;
  `MAX_SYNC_RETRIES = 5` and structured retry codes; empty `title` and `content` and
  no `user_id` on writes; membership scans that delete nothing if a page fails; pull
  lock, pause and resume, cursors, the 2-second echo window, `clearSyncState`.
- Editor: a full native read-only renderer in 166; hard breaks, list-item paragraphs,
  nested lists and `start`; serializer matching Tiptap's escaping and mark order;
  paste coercion; smart punctuation; title field; empty-note guard.
- Platform: App Switcher privacy screen; database excluded from iCloud backup with file
  protection; Keychain cleared after reinstall; `NSFaceIDUsageDescription`;
  background task and Realtime reconnect; Sign in with Apple setup, relay email and
  token revocation; required-reason APIs; build-configurable letter base URL; URL
  scheme registration.

## Disputed

| Finding | Gemini | Disposition |
|---|---|---|
| Estimate | 10 to 15 weeks; 6 to 10 is unrealistic | **Partly agree.** 169 at 1 to 2 weeks was too low, and the full read-only renderer grows 166. Revised to 8 to 12 weeks, with 169 split into accounts and sign-in (169) and features (172). Not 15: most of the added work is now named and scoped, not unknown, and the repo's pace with Claude writing code is well above a solo developer's |

## Not verified

Recorded in the plan as open, not as fact:

- A separate French encryption declaration for App Store distribution.
- TextKit 2 layout and selection bugs in iOS 17.0 to 17.3. The plan raises the
  minimum to 17.4 or 18 only if the editor spike hits them.
- Supabase not keeping Apple's refresh token. The plan checks this before building the
  Edge Function.
