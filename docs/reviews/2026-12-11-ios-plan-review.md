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

## Round two

Review of the plan at `eb4ac9a`, 2026-12-11, from one handoff prompt run twice.

| Reviewer | Independence | Rounds run | Result |
|---|---|---|---|
| Fable | independent session, same family | 1 | 5 high, 7 medium, 4 low findings; "should not fire" tests per milestone; sources for the three unverified items |
| Codex | independent, cross-family | 1 | 6 high, 11 medium, 4 low findings; overlaps Fable on most |
| primary (Claude Code) | primary-native | 1 | checked every code claim by grep or line read; all held |

### Round one errors

Two round-one items were folded in wrong. Both reviewers caught them.

- **Batch concurrency.** Round one wrote "up to 6 batches run at once". Batches run
  one after another (`syncEngine.ts:1404`); the limit of 6 applies to entries inside
  one batch (`processBatchWithLimit`). Six batches at once would defeat both barriers.
- **Echo window.** Round one wrote that `pendingMutations` suppresses echoes for 2
  seconds. The set is filled but no production code reads it (`isPendingMutation` has
  no caller). Realtime rows are applied without queueing a write, which is why echoes
  do not loop. `CLAUDE.md` stated the same wrong invariant; it is corrected in the
  commit that adds this section.

### Disposition

Folded into the plan:

- Encryption: metadata write rules ported from `recoveryKit.ts` and `accountSetup.ts`
  (fresh read, raw merge, recovery wrap carried over, retired legacy key check,
  read-back, setup refused when another device finished); the legacy fallback for a
  broken vault and the split between unlocking and migrating; passphrase bytes; the
  title rule in UTF-16 units; lone surrogates treated as locked; the `.yidhan` backup
  envelope; letter table rules (`unique(note_id)`, replace on re-share, `iv`, URL form,
  `23514` from a fast clock).
- Milestone order: 166 is passphrase-only and writes nothing, including the legacy
  key-check upgrade and expired-note cleanup; recovery-key unlock moves to 169. 167
  saves locally and proves web compatibility with fixtures; the live phone-to-web edit
  moves to 168. The fidelity survey moves to the start of 167, where the serializer
  exists.
- Editor: the corpus is decrypted stored HTML after `sanitizeHtml`; byte comparison,
  not `String` equality; TrailingNode and whitespace collapse; a Vitest gate that loads
  Swift output in headless Tiptap and expects no change.
- Sync: batches in order; insert mapping that never sends `updated_at`; the real
  realtime rules from `offlineNotes.ts`; the schema guard before any write; tag
  uniqueness; the `display_updated_at` trigger.
- Server: Apple code exchange, token table and revocation in the deletion worker; the
  existing deletion RPCs and 14-day worker; production email as a dependency of 169.
- Face ID compares the stored `keyCheckVersion` with fresh metadata, because a re-wrap
  keeps `K` and the old key check still verifies.
- CI runs both suites on every path that holds a shared contract.
- Roadmap #136's order against the App Store build is open question 4.
- Docs: `docs/reference/outbound-data.md` named the share IV column `encryption_iv`; it
  is `iv`.

### Disputed

| Finding | Reviewer | Disposition |
|---|---|---|
| Backups | Codex: add creation and restoration to 172. Fable: specify the format, or drop backups from v1 | **Partly agree.** The envelope and vectors go into 165, so the format is fixed and tested. Creating and restoring backups on iOS moves to new item #173, after the App Store release. Notes live on the server, and v1 exports Library JSON, so a phone without backups loses nothing the web cannot recover |
| Export formats | Codex: specify all four formats with web-import fixtures | **Partly agree.** v1 exports only Library JSON v1, the one format the web imports whole, within the importer's limits. Markdown, account JSON and single-note JSON move to #173 |
| Estimate | Fable: 11 to 16 weeks (167 to 3 to 4, plus a week each on 166 and 169). Codex: 10 to 15 (169 and 172 to 2 to 3 each) | **Agree on the 11 to 16 total, not on 167.** 166 1.5 to 2, 167 2.5 to 3.5 (Fable gave 3 to 4; the TrailingNode and whitespace work is named now, so less is unknown), 169 2 to 3, 172 1.5 to 2 (lower than Codex's because backups and extra export formats moved out), 165 4 to 7 days for the added vectors |
| Minimum iOS | Fable: drop the 17.4 fallback. Codex: keep 17 provisional and test early 17 and 17.4 | **Codex's version.** Neither source shows a fix in 17.4, so the plan no longer says raising the minimum helps. The spike tests both before the minimum is fixed |

### Round one's unverified items

- **French declaration:** real and conditional. Apple's export compliance table asks for
  it when an app uses standard algorithms from outside the OS and ships in France.
  libsodium is outside the OS; whether a KDF counts is not stated. Open question 1.
- **TextKit 2 fixed in 17.4:** no evidence. A caret bug on Apple's forums reproduces on
  17, 18 and 18.1. The plan keeps 17 provisional.
- **Supabase keeps no Apple refresh token:** confirmed by a Supabase maintainer in
  `supabase/auth#1308` and by Supabase's social sign-in docs. 169 adds the exchange.

Neither reviewer checked Supabase dashboard settings, applied migrations, live email
templates or device behaviour.

## Round three

Fable re-read the plan at `3850dd4`, 2026-12-11. It found every round-two finding
folded in correctly and no new high-severity problem. All its findings were checked
and held; all were folded in:

- **The title rule copied a web bug.** `validateNoteTitle` runs DOMPurify, which
  returns HTML. A probe confirmed `a < b & c` is stored as `a &lt; b &amp; c` and
  `if a<b then` as `if a`; NoteCard escapes again, so the entities show. The
  `sanitize.ts` comment says entities are decoded; they are not. The contract now says
  plain text, trim and length only, and the web fix is #174, before 165.
- 167 saved to a store 168 built: 167 now builds the notes and queue tables, and edits
  only on a test account until 168.
- Trash scope in 172, with the client-side purge and the disabled cron job.
- The passphrase policy in the contract, with vectors.
- Low: Apple token client id; auth email links open the web; the 172 letter test
  contradicted the letter rules; a rule for the `23505` tag case; Face ID with no
  stored `keyCheckVersion`; the 10 MiB backup limit is a web bug, #175.
- Doc nits: the estimate row above, the `DECISIONS.md` title (erratum added), the
  CLAUDE.md realtime rule's third case, the visual's search description.
