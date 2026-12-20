Status: ACTIVE
Last verified: 2026-12-20

# iOS app in SwiftUI

Build Yidhan for iPhone as a native SwiftUI app that reads and writes the same
encrypted notes as the web app. This replaces
`2026-12-10-ios-native-app-plan.md`, which proposed a Capacitor wrapper and flipped to
SUPERSEDED in the same commit. It runs beside the public launch plan; the cap on ACTIVE
plans is two while both are open (`DECISIONS.md`, 2026-12-11).

A visual summary of this plan is published as a page in the app's design system. The
lists below are the same lists. Reviews checked this plan against the code on
2026-12-11: Gemini, then Fable and Codex in a second round, then Fable again on the
updated plan. Their verified findings are
folded in. The findings that were disputed or only partly taken are in
`docs/reviews/2026-12-11-ios-plan-review.md`.

## The ask

The web's title fix (#174), which the encryption contract assumes, merged on 2026-12-12 (#326).

1. Ship an empty app to your own phone through TestFlight first (164). It teaches
   signing and the release pipeline before any real code depends on them.
2. Build the crypto core and prove it matches the web app byte for byte (165). Nothing
   else starts until it does.
3. Ship a read-only app to yourself (166) and use it daily. Then the editor (167),
   the sync engine (168), accounts and sign-in (169), the rest of v1 (172), Face ID
   (106), and the App Store (105).

Effort is **days** (under a week), **weeks** (one to three), or **a month or more**,
as in `docs/roadmap.md`; each milestone also carries a range. The whole plan is about
**11 to 16 weeks** to a build ready for review, then Apple's review time. That assumes
the pace this repo ships at with Claude writing most of the code (74 commits in the
month to 2026-12-10), with the launch plan taking priority when the two compete. That
commit count does not measure native work; Swift and UIKit will run slower than React
did, and the ranges allow for it. Treat 167 and 168 as provisional until the editor
spike and the first two-device sync test.

| Item | Range |
|---|---|
| 164 First TestFlight | 1 to 2 days, after Apple approves the membership |
| 165 Crypto core | 4 to 7 days |
| 166 Read-only app | 1.5 to 2 weeks |
| 167 Native editor, v1 subset | 2.5 to 3.5 weeks |
| 168 Offline store and sync | 2 to 3 weeks |
| 169 Accounts and sign-in | 2 to 3 weeks |
| 172 v1 features | 1.5 to 2 weeks |
| 178 Nested lists and checklists | 1 to 2 weeks |
| 106 Face ID | 1 to 2 days |
| 105 App Store | 2 to 4 days of work, then Apple's review |

## What "native" means here

- **SwiftUI for every screen**, UIKit only where SwiftUI cannot do the job (the rich
  text view). No web view anywhere in the app.
- **The same data.** Notes, tags, vaults and letters written by iOS open on the web,
  and the reverse. One account, one database, one encryption format. An iOS export
  imports on the web. Creating and restoring encrypted backups on iOS is #173, below;
  the backup format is in the contract, so nothing blocks it.
- **The same design language.** Newsreader, the theme tokens, the leaf corner, sentence
  case (`DESIGN.md`). iOS navigation and gestures, but not iOS default styling.
- **Plaintext stays off disk.** The local database holds ciphertext for notes, the
  same as the web's IndexedDB. Tags, ids and timestamps are plaintext there, as on
  the web; the database is excluded from iCloud backup and uses file protection. The
  App Switcher snapshot is covered by a privacy screen.
- **Two clients from now on.** Every change to the encryption format, vault metadata,
  note HTML schema, database schema or sync rules has to land in both. This is the
  main cost of the choice; see `DECISIONS.md`.

## Web behaviours to match (settled 2026-12-12)

The web app settled these after the design review of 2026-12-12 (`DECISIONS.md`, same
date). The iPhone screens should behave the same way, so a note looks the same on both.

- **A note opens with the caret in the body.** A blank note too. The title is optional.
- **An untitled note shows its first line as its title** in the list, cut near 80
  characters at a word end. Display only: the stored title stays empty, so do not write
  the first line into the payload.
- **Delete is not a standing button in the editor.** On the web it is the last item in
  the "Note actions" menu. Use the iOS equivalent, not a toolbar trash icon.
- **A long preview ends with an ellipsis.** Note text is never faded.
- **An empty search says "No matching notes"** and offers a way to clear it.
- **Sharing says "Stop sharing", not "Revoke".**
- **Exports say they are not encrypted.**
- **Cards are the default, and List is the other choice**, as on the web. A card is the
  white sheet with the leaf corner, the title, up to five lines of preview, two tag names
  and the date. A row is the title, one line of preview, one tag and the date
  (`docs/ui-layout.md`, Note Card and List Row). The View menu sits in the library's top
  bar; the choice is remembered per account on the device under the web's key
  (`DECISIONS.md`, 2026-12-15). This replaces "a native list is the natural default on
  iPhone".
- **Search, New note and the tag filter sit at the bottom of the library.** From iOS 26
  search and New note share the bottom toolbar row, with the tag words above it. Before
  iOS 26 search stays at the top (`DECISIONS.md`, 2026-12-15).

## Architecture

| Part | Choice | Why |
|---|---|---|
| Minimum iOS | 17, provisional | Observation framework and TextKit 2. Known TextKit 2 caret bugs reproduce on 17 and 18, and no release note says 17.4 fixed them. The editor spike tests selection, multi-line lists, hard breaks and scrolling on early 17 and on 17.4 before the minimum is fixed |
| Repo layout | `ios/` in this repo: `YidhanCore` (Swift package) and the `Yidhan` app | Golden vectors, docs and CI stay next to the web code they must match |
| `YidhanCore` | Crypto, models, note HTML schema, sync engine | Runs under `swift test` on macOS, no simulator needed |
| Backend | `supabase-swift` (auth, PostgREST, Realtime) | Official client; same RLS and RPCs |
| Argon2id | libsodium `crypto_pwhash`, `ALG_ARGON2ID13` | Matches the web parameters: 16-byte salt, t = 3, m = 64 MiB, p = 1. libsodium takes memory in bytes (`67_108_864`); the web's `memorySize: 65536` is KiB |
| AES-GCM, HMAC | CryptoKit | Platform code, no dependency |
| Local store | SQLite through GRDB | Explicit schema and migrations for the sync queue. SwiftData rejected: migrations and queries are too opaque for a queue that must not lose work |
| HTML parsing | SwiftSoup | Parses stored HTML into the schema model |
| Errors | `sentry-cocoa` with a scrubber that drops encrypted fields | Same rule as the web |
| Colours | `Theme.generated.swift` written from `src/themes/` by `npm run theme:generate` | "Never hardcode colours" holds on iOS too |
| Fonts | Newsreader and Courier Prime bundled as OTF, licences in the bundle | Self-hosted, as on the web |

## The encryption contract

The Swift code must reproduce `src/lib/encryption.ts`, `vaultKey.ts`,
`vaultMetadata.ts`, `recoveryKey.ts`, `recoveryKeyFormat.ts` and
`src/utils/encryptedBackup.ts` exactly, and the service procedures in
`src/services/vaultUnlock.ts`, `accountSetup.ts` and `recoveryKit.ts` that call them.
Each line below is a place where a plausible Swift default produces data the web
cannot read, or loses access to data it could read.

**Wire format**

- Every AES-256-GCM ciphertext is stored as `ciphertext || 16-byte tag`, standard
  base64, with the 12-byte IV in its own field. CryptoKit's `SealedBox.combined` puts
  the nonce in front, and `.ciphertext` leaves the tag off: use
  `sealedBox.ciphertext + sealedBox.tag`, and split the last 16 bytes off on decrypt.
- UUIDs are lowercase in every AAD and every stored id. Swift's `uuidString` is
  uppercase, so lowercase it before use. Tests include mixed-case input.
- Binary values are standard base64, except share tokens and the share key, which are
  unpadded base64url.
- A passphrase is its UTF-8 bytes as typed: no trim, no Unicode normalisation
  (hash-wasm does none). Vectors include a non-ASCII passphrase in composed and
  decomposed forms, which must derive different keys.
- A new passphrase (setup, recovery reset, change) must pass the web's policy
  (`validatePassphrasePolicy`): at least 12 UTF-16 code units, at least two character
  classes, and a strength score of at least 2 from `evaluatePassphraseStrength`. Port
  both functions, with vectors from the web for passing and failing passphrases.

**Keys**

- Legacy derivation: Argon2id over the passphrase and the 16-byte `encryption_salt`,
  64 bytes out. The first 32 bytes are the AES-256-GCM key, the last 32 the
  HMAC-SHA-256 key.
- Vault: a 32-byte KEK from Argon2id over a 16-byte `kekSalt`; the 64-byte `K` wrapped
  with AES-256-GCM, AAD `vault:<userId>:<wrapVersion>`.
- Recovery wrap: the 32-byte recovery key is the AES-256-GCM key itself, **with no
  Argon2id**. It wraps the same `K` with AAD `vault-recovery:<userId>:<recoveryVersion>`.
- A vault or recovery wrap that reads as `unsupported` or `malformed`
  (`vaultMetadata.ts`) is never overwritten.
- **Legacy fallback** (`vaultUnlock.ts`, `DECISIONS.md` 2026-11-08): when the vault is
  `malformed` or `unsupported`, or does not open with the passphrase, try the legacy
  derivation. Unlock only if the legacy key check verifies, and never replace the
  vault. Permission to unlock and permission to migrate are separate decisions.

**Key checks**

- The plaintext is the sentinel `yidhan-key-check-v1`, encrypted under the AES half
  of `K`, never under the KEK.
- Format v1 has no AAD. Format v2 uses AAD `yidhan-key-check:<userId>:v2`.
- **`vault.keyCheck` always uses format v2.** `vault.keyCheckVersion` is a generation
  counter that starts at 1 and rises with every key change; it is not the format.
  Reading 1 as format v1 fails every vault unlock.
- `encryption_key_check` on an unmigrated account carries its own format version,
  stored as a string, a number or not at all (`parseKeyCheckVersion`). An unknown
  version refuses to unlock.
- Every restore path verifies the key check before unlocking, Face ID included.
- A re-wrap keeps `K`, so a key check made before a passphrase change still verifies
  after it. Only `keyCheckVersion` shows that the passphrase changed (see 106).

**Metadata writes**

Account metadata is written by the service procedures, not by the `vaultKey.ts`
functions alone. Port those procedures and their checks.

- Read fresh metadata with `getUser()` immediately before every write. Merge the
  change into the raw object (`{ ...fresh.raw, ...next }`) so fields this build does
  not know survive. Never decode `vault` into a Codable struct and encode it back, and
  never write cached metadata.
- Before writing a re-wrap, compare `vault.wrappedKey` with fresh metadata. If another
  device changed it, stop and say so (`recoveryKit.ts`).
- A re-wrap is one write: the new wrap, `wrapVersion` and `keyCheckVersion` each up by
  one, **the recovery wrap carried over** (`rewrapVault` returns a vault without it),
  and `retiredLegacyKeyCheck`. Without the retired check, the old passphrase still
  unlocks a migrated account through the legacy fallback. Read back afterwards and
  confirm the new wrap is stored.
- New account setup (`accountSetup.ts`): refuse if `encryption_salt` already exists,
  because another device finished first. Confirm the recovery wrap reopens to `K`.
  Write `encryption_salt`, `retiredLegacyKeyCheck`, `encryption_version: 1` and the
  vault with its recovery wrap in one write, then read back.
- Roadmap #136 moves the vault out of `user_metadata` into a table. iOS reads and
  writes the vault through one adapter, so the move changes one file. The order of
  #136 against the first App Store build is open question 4, decided before 169.

**Notes**

- Title and content as one JSON blob, AES-256-GCM, 12-byte random IV, AAD
  `<noteId>:<userId>`.
- Content hash: HMAC-SHA-256 over `JSON.stringify({ title, content })`, stored as
  standard base64. **Swift's `JSONEncoder` does not produce the same bytes**: it
  escapes `/` and does not promise key order. Write the two-key JSON by hand with
  ECMAScript's string escaping: `\"`, `\\`, `\b`, `\f`, `\n`, `\r`, `\t`, other
  characters below U+0020 as lowercase `\u00xx`, and nothing else escaped. Vectors
  cover slashes, quotes, control characters, emoji and non-Latin text.
- A decrypted blob containing a lone surrogate (`\udxxx`) fails Swift's JSON decoder.
  Treat that note as locked: show the locked card, never save over it.
- Title rule: trim, then refuse more than 200 UTF-16 code units. The title is plain
  text, stored as typed and shown as text. Content is capped at 500,000 UTF-16 code
  units. Count with `utf16.count`, not `count`. A title iOS stores over the limit makes
  every web save of that note fail. Vectors come from the web code.
- **#174 made this rule true on the web (merged 2026-12-12, #326).** Before it,
  `validateNoteTitle` ran the title through DOMPurify, which returns HTML: `a < b & c`
  was stored as `a &lt; b &amp; c` and shown that way, and `if a<b then` was stored as
  `if a`. Matching that in Swift would have needed a browser-grade HTML tokenizer. Titles
  already stored with entities are shown as stored, as the web shows them now.

**Letters**

- A fresh 32-byte key per share, AAD `share:<token>:v1`. The token is 16 random
  bytes as unpadded base64url. The link is `/s/<token>[/<slug>]#k=<43 characters>`.
- The payload is `{ version: 1, title, content, tags: [{ name, color }], sharedAt }`
  with `sharedAt` in ISO 8601; the stored record has `version: 1`.
- `note_shares` holds one row per note, revoked and expired rows included
  (`unique(note_id)`). Sharing a note that has a row updates it with a new token, new
  ciphertext and `revoked_at: null`, so the old link stops working (`createNoteShare`
  in `notes.ts`). Revoking sets `revoked_at`. The IV column is `iv`, not
  `encryption_iv`. The public reads a letter only through `fetch_shared_note`.
- Expiry is 1, 7 or 30 days, capped at 30 by the database. A device clock running
  ahead makes a 30-day letter fail the cap with `23514`; allow for that and test it.

**Encrypted backups**

- `.yidhan` files (`encryptedBackup.ts`): envelope format `yidhan-backup`, version 1,
  its own backup passphrase, a fresh salt, a 32-byte Argon2id output used directly as
  the AES-256-GCM key, and AAD `yidhan-backup:<formatVersion>:<salt string as written
  in the file>`.
- KDF parameters are read from the file, memory in KiB, and refused outside the web's
  bounds. The decrypted payload is the version 2 account export.
- The backup reader accepts up to 50 MiB, but the web's import screen refuses any file
  over 10 MiB before it checks for a backup (`useImport.ts`). A backup larger than
  10 MiB does not import on the web today. That is a web bug, #175.

**Recovery key text**

- 32 bytes as 52 unpadded RFC 4648 base32 characters, in groups of four.
- The parser ignores case, spaces and hyphens, reads `0`, `1`, `8` as `O`, `I`, `B`,
  and rejects a final character whose four spare bits are not zero.

**Golden vectors, both ways.** `scripts/crypto-vectors.mjs` runs the web code with
fixed salts and IVs and writes `ios/YidhanCore/Tests/Fixtures/web-vectors.json`.
Swift tests decrypt and re-derive every vector. Swift writes `swift-vectors.json`;
a Vitest test decrypts those with the web code. The vectors cover every item above,
including new-account, migration, re-wrap, backup envelope and title outputs.

**CI scope.** Both vector suites and the HTML corpus run on every PR, and every push to
`main`, that touches `ios/`, `src/lib/`, `src/utils/` (sanitize, validation, export,
backup), `src/services/` (sync, notes, vault), `supabase/migrations/` or
`scripts/crypto-vectors.mjs`. A change on either side can break the other.

## How the work runs

About 30 sessions, 23 PRs and 7 direct commits. These counts are estimates. A session
that runs long splits in two, and the table below is updated when it does.

**Sessions.** A session is one Claude Code conversation. It starts from a short state
summary and ends with something landed: a PR opened, or a commit on `main`. It stays in
one area (`CLAUDE.md`, Session economy). It reads its milestone below and the contract
sections that milestone names, not the whole plan.

**Models.** Opus drives every build session from 167-2 on, as the owner decided on
2026-12-13. The first split gave Fable the 18 sessions that carry the contract, keys or
sync, and it built 165-1 and 165-2. That used 63% of the week's Fable allowance in one
day, with about seven of thirty sessions done. The Claude and Codex bots review every
PR whichever model wrote it. Fable comes back for one session only when an Opus PR in
that area draws findings a user could hit. Gemini Neon (`gemini-4-neon-high`), run
through the `agy` CLI as on Inbax, can drive any build session in place of Opus.
Sub-agents run on the session's model.

**Orchestrator.** One session runs the plan and builds nothing. It starts each build
session with a brief: the milestone, the numbered session, the route, the evidence, and
the points where it must stop for the owner. It reads each report, checks the result
against the diff, and updates the table below. A session that ends in a PR works in its
own worktree. Sessions that commit direct to `main` share the checkout and run one at a
time. Sessions run in parallel wherever the **Order** list allows.

**Three routes** (`CLAUDE.md`, Git workflow; `DECISIONS.md`, 2026-12-13). Nothing under
`ios/` reaches a user until the owner uploads a TestFlight build, so a screen does not
need a PR. The contract, keys, sync and auth do: a defect there is silent and reaches
stored data.

- **Branch and PR:** `YidhanCore` crypto and vault procedures, the store and sync
  engine, auth, letters, Face ID, migrations and Edge Functions, CI, anything that
  changes a vector or the HTML corpus, and any change under `src/` or `supabase/`.
- **Direct to `main` after one diff review** by a model that did not write it: screens,
  the read-only renderer, editor interaction, search, export, settings.
- **Direct to `main`:** docs, the setup guide, copy, test-only changes, the device
  checklist.

**Review.** The Claude and Codex GitHub bots review every PR. That is the review: no
session adds a multi-agent round on top unless the owner asks for one. The Claude bot
reviews once, when the PR opens, so open a PR when the work is finished, not as an early
draft. A direct commit on the middle route gets one diff review from a model that did
not write it. Check each finding against the code before acting on it. Another round is
owed only when the last one found something a user could hit in normal use; an edge case
is fixed or filed as an issue, with no new round. Each session says what its evidence
will be before it edits: vectors for crypto, the named web test for a sync rule, a
device screenshot for a screen.

**Pushes.** Commit locally as often as needed. Push once per finished piece of work;
every push to `main` runs CI and redeploys the web app. Check the open PRs before
starting a session, so two sessions do not build the same thing.

| Item | Sessions | PRs | Direct | What each session lands |
|---|---|---|---|---|
| 164 | 1 | 1 | 0 | The scaffold, the empty app and the macOS CI job, as one PR |
| 165 | 3 | 3 | 0 | (1) The vector script, wire format, keys, key checks, note encryption and hash. (2) Vault procedures over a metadata store: unlock with the legacy fallback, setup, re-wrap, recovery key text, passphrase policy. (3) Letters, the backup envelope, key memory, device timing, CI scope |
| 166 | 4 | 2 | 2 | (1) Sign-in, unlock, lock and the recording-client test, as a PR. (2) Pull, library, locked cards, privacy screen, as a PR: it reads through the authenticated client and extends the recording-client test. (3) Renderer: blocks. (4) Renderer: marks, lists, task lists, links |
| 167 | 6 | 5 | 1 | (1) The TextKit 2 spike, as a draft PR that carries the result. (2) Schema model, serializer, corpus gate, the headless Tiptap gate and the survey, as a PR. (3) The text view: paragraphs, headings, bold, italic, as a PR (#337): it changed the fidelity gate and the corpus. (4) List editing, as a PR: it adds to the corpus. (5) Paste, smart punctuation, title, the fidelity gate on screen, failed saves. (6) The notes and queue tables, encrypted autosave and the test-account switch, as a PR |
| 168 | 5 | 5 | 0 | (1) Schema guard, queue, batches, retries. (2) Note and tag writes: insert mapping, the `updated_at` filter, zero-row cases, rebuild. (3) Pulls, cursors, membership scans. (4) Realtime, conflicts, hydration. (5) Background task, sign-out, file protection, the two-device test; editing turns on for real accounts. The switch PR (#367) turns editing on for real accounts, by the owner's decision on 2026-12-14. The owner reports the offline-edit case passed; the other two-device cases are still on the owner's list |
| 169 | 5 | 5 | 0 | (1) Recovery-key unlock, migration, key-check upgrade. (2) Google and GitHub. (3) Sign in with Apple, on iOS and the web. (4) The Apple code exchange function, token table and worker revocation. (5) Account setup on the phone; deletion request and cancel |
| 172 | 4 | 1 | 3 | (1) Tags, pin, delete, trash. (2) Search. (3) Letters, as a PR. (4) Export and settings |
| 178 | 2 | 2 | 0 | (1) Nested bullet and numbered lists: model, gate, serializer, keys, indent and outdent, as a PR. (2) Checklists: task items, tap to tick, the checklist button, nested and mixed task nesting, as a PR. 178-1 merged as #375 on 2026-12-18; 178-2 merged as #376 on 2026-12-19. Owed before 105: the device checks, and the reader's task item spacing |
| 171 | 4 | 4 | 0 | (1) Marks: underline, strike, inline code, highlight. (2) Links. (3) Blocks: blockquotes, code blocks, horizontal rules. (4) Text alignment, and list items with more than one paragraph. Each is a PR: each changes the fidelity gate and the corpus. Started 2026-12-19; 171-1 merged as #384 and 171-2 as #386 the same day; 171-3 merged as #389 on 2026-12-20 and 171-4 as #393 the same day |
| 173 | 2 | 2 | 0 | (1) Encrypted `.yidhan` backups: create and restore, as a PR. (2) Markdown and account JSON export, as a PR. Started 2026-12-19; 173-1 merged as #383 and 173-2 as #385 the same day. Item done but for the owner's device test |
| 106 | 1 | 1 | 0 | Face ID, as one PR |
| 105 | 1 | 0 | 1 | Privacy manifest, labels, the device checklist |

**Order.** `165-2` means the second session of 165 in the table. A session starts when
what it needs has landed; sessions with nothing between them run at the same time.

- **164 first.** Everything needs `ios/` to exist. The scaffold and CI job landed on
  2026-12-13 (#329). The TestFlight half waits on the Apple membership, which is not
  applied for as of 2026-12-13. Until then, a build reaches the owner's phone through
  an install from Xcode with a free Apple ID (a Personal Team), as the owner decided
  on 2026-12-13. `docs/setup/ios-build.md` owns the steps and the limits. It does not
  replace the membership for TestFlight, 169-3 or 105.
- **After 164, three at once:** 165-1, the editor spike (167-1, which needs only
  Xcode), and 166-3 (the renderer works from stored HTML fixtures and needs no keys).
- **165 is serial:** 165-1, then 165-2, then 165-3.
- **166:** 166-1 needs 165-2. 166-2 needs 166-1. 166-4 follows 166-3.
- **167:** 167-2 needs the spike's result and the renderer's parser (166-4). Sessions
  3, 4 and 5 share the text view and run in order. 167-6 needs 165-3 and runs beside
  them. The spike ran on 2026-12-13 on the iOS 27.2 simulator only (draft PR #332):
  go, with five workarounds, listed in its `RESULTS.md`. On 2026-12-14 the spike, the
  package tests and the app's three self-checks ran on the iOS 17.5 simulator
  (`docs/setup/ios-17-simulator-run.md`). The shipped app passed as on 27.2; two spike
  tests crashed on a pattern the shipped editor does not use. 17.0 to 17.4 and a device
  are still unverified, so the minimum iOS stays provisional.
- **168 is serial** and needs 167-6. Its five sessions change the same engine.
- **Beside 168:** 169-1 (needs 166-1), 169-2, and 169-4, which is server work. 169-3
  needs the Apple membership. 169-5 needs 169-1.
- **Early from 172:** search (172-2) and export and settings (172-4) need only 166-2.
  Tags and trash (172-1) and letters (172-3) need 168.
- **106** needs 166-1 and can run any time after it. **105** is last.
- **178** (nested lists and checklists in the editor) lands before 105. It moved here
  from `docs/roadmap.md` when work started on 2026-12-18 (`DECISIONS.md`, 2026-12-16).
- **171 and 173** moved here from `docs/roadmap.md` on 2026-12-19, when the owner
  lifted their "after the App Store" gate (`DECISIONS.md`, 2026-12-19). 171 is serial:
  its four sessions share the text view. 173 runs beside it; 173-2 follows 173-1.
  Neither holds 105 back: when the Apple membership arrives, 105 ships with whatever
  has merged, since each PR leaves `main` releasable.

**Steps that need the owner.** An agent does not do these, and a session that reaches
one stops and says so.

- Applying to the Apple Developer Program. Not done as of 2026-12-13.
- Signing, every install on the phone from Xcode, and every TestFlight upload and
  install.
- Every check on a real iPhone.
- The rest of the two-device test (`docs/setup/ios-build.md`). Editing is on for real
  accounts (#367) by the owner's decision on 2026-12-14. The owner reports the
  offline-edit case passed. Still to run: both sides offline, realtime, first real
  server, and the device-only file protection check.
- Applying a migration by hand, then running `verify_migration_state.sql`.
- Deploying an Edge Function to production.
- Supabase dashboard settings: redirect URLs, the Apple provider, client IDs.
- The Apple Services ID and `.p8` key.
- Open questions 1 and 4.
- Merging a PR. An agent merges only when asked.

**2026-12-14:** the owner put off the Apple Developer Program until they have
test-driven the app (`DECISIONS.md`, 2026-12-14). 169-3, 169-4 and the submission part
of 105 wait on it. The parts of 105 that need no account have landed: the privacy
manifest and the label answers (`docs/setup/ios-app-store.md`) and the device
checklist (`docs/setup/ios-device-checklist.md`).

## Milestones

Numbers 164 to 169 and 172 are new ledger items. 105 and 106 move here from
`docs/roadmap.md`; 105 now means the SwiftUI app on the App Store. 171 (the rest of
the editor schema) and 173 (iOS backups and other export formats) moved here from
`docs/roadmap.md` on 2026-12-19. 174 (the web title fix)
shipped on 2026-12-12. 175 (the web backup size limit) is a web bug with no iOS dependency.

### 164 · Toolchain and first TestFlight · days (1 to 2)

- Apple Developer Program ($99 a year), bundle id `com.yidhan.app`.
- `ios/` with an Xcode project and an empty `YidhanCore` package.
- An app that shows the Yidhan logo on the theme background, uploaded to TestFlight
  and installed on your iPhone.
- CI: a macOS job that runs `swift test` and builds the app for the simulator, on the
  paths in **CI scope**.
- `docs/setup/ios-build.md`: Xcode version, signing, TestFlight upload steps.
- Export compliance and the French declaration settled (open question 1).

**Done when** the empty app installs from TestFlight on a real iPhone, and a PR that
breaks `ios/` fails CI.

### 165 · Crypto core · days (4 to 7)

- Everything in **The encryption contract**, in `YidhanCore`, with no UI. The service
  procedures for unlock, setup and re-wrap are ported here as functions over a
  metadata store, tested against a fake; 166 and 169 wire them to Supabase.
- Keys held in a reference type over raw memory, zeroed on lock, sign-out and
  `deinit`. Swift `String` and `Data` copies cannot be zeroed reliably, so the
  passphrase is converted to bytes once and the string dropped.
- `scripts/crypto-vectors.mjs` and both vector files.
- Unlock timing on the oldest supported iPhone, recorded in the PR.

**Done when** every web vector decrypts and re-derives in Swift, every Swift vector
decrypts on the web, and both run in CI.

**Test where it should not fire:**

- A note encrypted for one note id or user id does not decrypt under another (AAD).
- A plaintext payload is rejected, never shown (encrypted reads fail closed).
- Ciphertext that will not open returns the locked-note state, not an error that
  blanks the library.
- A wrong passphrase fails the key check and unlocks nothing.
- A vault with `keyCheckVersion` 1 still verifies with format v2.
- An uppercase UUID in an AAD fails the vectors.
- An `unsupported` or `malformed` vault is never written over.
- A recovery wrap does not open as a passphrase wrap, and the reverse.
- An unknown `encryption_key_check_version` refuses to unlock.
- A broken vault with a valid legacy key check unlocks and is not replaced; with a
  retired legacy key check it unlocks nothing.
- A re-wrap that leaves out the recovery wrap or the retired key check fails a test.
- A metadata write that round-trips through a struct loses an unknown `vault` field
  and fails a test.

### 166 · Read-only app · weeks (1.5 to 2)

- Email and password sign-in.
- **Passphrase unlock only**, against the real vault, including the legacy fallback.
  Recovery-key unlock needs a re-wrap write and moves to 169.
- **No writes of any kind.** An unmigrated account unlocks with the legacy derivation
  and is not migrated. A legacy key check is not upgraded (the web does this in
  `vaultUnlock.ts`). Expired notes in the trash are not cleaned up (the web does this
  in `useNotesSync.ts`). An account with no `encryption_salt` sees "Finish setup on the
  web" and nothing is written.
- Pull notes and tags, decrypt in memory, show the library and a read view.
- **A native renderer for the whole web schema**, not only the v1 editing subset: every
  node and mark in `RichTextEditor.tsx`, read-only. No web view, so this is native
  code. Links open only for `http`, `https` and `mailto`; anything else is dropped.
- Locked notes render as locked cards.
- A privacy screen covers the window when the app goes inactive, so the App Switcher
  snapshot never shows a note.
- TestFlight to yourself. You can read your real notes on your phone.

**Done when** a note written on the web appears, readable, on the phone, with every
node and mark rendered; and a test with a recording Supabase client shows no insert,
update, delete, RPC that writes, or `updateUser` call across sign-in, unlock, pull and
lock.

**Test where it should not fire:** a manual lock and a sign-out clear keys from memory;
a backgrounded app past the auto-lock time shows the unlock screen; the App Switcher
shows the privacy screen, not a note; a `javascript:` link does nothing; an unmigrated
account and an account with an old key-check format unlock with zero writes; signing
out during unlock, then in as another user, shows none of the first user's notes.

### 167 · Native editor, v1 subset · weeks (2.5 to 3.5)

The riskiest item. Notes are stored as sanitized Tiptap HTML. The editor must load that
HTML, edit it, and save HTML the web editor loads without changing it.

- **First, the survey.** Build the serializer and run the fidelity gate over your own
  notes on the phone. Count how many fall outside the subset. Nothing is sent
  anywhere. That count sets when #171 starts.
- **v1 edits a subset of the web schema:** paragraphs, empty paragraphs, hard breaks
  (`<br>`), headings 1 to 3, bullet and ordered lists with one paragraph per item,
  bold and italic. Tiptap wraps every list item's text in `<p>`; the model does too.
- **Read-only until #178, which lands before 105:** nested lists (editable since
  178-1) and task lists (editable since 178-2).
- **Read-only in v1, editable in #171:** list items with more than one paragraph, and
  everything else the web editor writes (`RichTextEditor.tsx`: underline, strike,
  inline code, code blocks, blockquotes, links, horizontal rules, text alignment,
  highlight).
- **The corpus is decrypted stored HTML**, not `getHTML()` output. The web runs
  `getHTML()` through `validateNoteContentLength` and `sanitizeHtml` before it
  encrypts (`encryptedNotes.ts`), and the sanitizer drops attributes such as an
  ordered list's `start`.
- A schema model in `YidhanCore`: HTML → model → HTML. The serializer reproduces the
  stored form exactly: its entity escaping, its tag forms (`<br>`, not `<br />`), and
  ProseMirror's fixed order for nested marks. SwiftSoup normalises entities and
  whitespace when it parses, so the gate compares serializer output to the stored
  string, never a SwiftSoup re-print.
- **Compare UTF-8 bytes, never `String` equality.** Swift treats canonically
  equivalent strings as equal even when their bytes differ.
- **What the web editor changes on load**, which the serializer must already match:
  - StarterKit's TrailingNode is on. A document that ends in a list or heading gets an
    empty paragraph on the first transaction, and the web autosaves a note nobody
    edited. Every document iOS saves ends in a paragraph.
  - ProseMirror collapses runs of spaces, and leading and trailing spaces, tabs and
    newlines. iOS writes spaces the way the web editor stores them (non-breaking
    spaces where a browser would put them).
- A `UITextView` on TextKit 2, wrapped for SwiftUI, rendering the model with the
  design tokens. List editing (Return, Tab, Backspace, renumbering) is written by
  hand; TextKit has none built in.
- **Paste and drop** are coerced to the v1 subset, or to plain text. Fonts, colours,
  images and tables from other apps never reach the model.
- iOS smart quotes and dashes are configured to match the web's `SmartTypography`
  setting, or turned off.
- The title is a separate plain-text field under the title rule in the contract.
- **Fidelity gate.** On open, parse and re-serialize. If the bytes differ from the
  stored HTML, or the note uses anything outside the v1 subset, it opens read-only with
  "Edit this note on the web". It is never saved from iOS. This is the same rule as a
  locked note: never save over content you could not read whole.
- The early days are a spike: lists, headings and hard breaks in TextKit 2, on early
  iOS 17 and on 17.4, with the round trip against the stored corpus. Record the result
  in the PR. If it fails, stop and record a decision before going further.
- **The local store starts here.** 167 builds the GRDB notes table (ciphertext, as on
  the web) and the queue table. An edit is encrypted, stored and queued. Nothing drains
  the queue until 168 adds the uploader. 168 adds the rest of the store, pulls and
  realtime.
- **Editing is on only for a test account** until 168 passes. On a real account the
  editor stays read-only, so no early build leaves queued edits on real notes for a
  later uploader to send.

**Done when** the stored corpus round-trips with no byte diff (notes inside the subset
open editable, the rest open read-only), including nested marks, entities, empty
paragraphs, empty notes, and composed and decomposed Unicode; and a Vitest gate loads
every Swift-written fixture in headless Tiptap with the app's extensions and sees no
change and no update event.

**Test where it should not fire:** a note with a code block, link or highlight
(nested lists and task lists are editable since 178) opens read-only and is never written back; unknown tags, attributes or
`javascript:` links do the same; pasted rich text never adds a mark outside the subset;
a failed save keeps the text on screen with Retry and Copy; an empty editor never
overwrites a note that had content (a new, empty note may save as empty); switching
notes during an autosave saves the text to the note it was typed in; Undo after a
remote replacement does not bring back the replaced text.

### 168 · Offline store and sync engine · weeks (2 to 3)

A port of `src/services/syncEngine.ts` to GRDB. Each rule below gets a test named
after its web counterpart.

**Before any write**

- Port the schema guard (`schemaVersion.ts`) with iOS's own required version. A
  database known to be behind blocks writes; an unreachable one allows offline work.
  A migration iOS depends on bumps both versions, and `verify_migration_state.sql`
  reads `applied` before that build ships.

**Queue and batches**

- Writes go to the local store and a queue first; the queue survives app kill.
- A batch ends when an entry crosses between entities and noteTag links, **and** when
  the same `entityType:entityId` appears again. **Batches run one after another**;
  within one batch, up to 6 entries run at once (`SYNC_BATCH_CONCURRENCY_LIMIT`).
- Retries stop at 5 (`MAX_SYNC_RETRIES`). Retryable errors are classified by
  structured code (HTTP, Postgres, PostgREST, `URLError`), never by message text:
  `23503` (a noteTag racing its parent) retries; `23505` on a `note_tags` insert is
  ignored.
- Stale entries (over 24 h, 3 or more retries, non-create) auto-block.
- Creates check first whether the row already exists, so a retried create does not
  duplicate.

**Writes**

- Note inserts and updates send `title: ''` and `content: ''`, and leave out
  `user_id`; the database fills it from `auth.uid()`.
- **Insert mapping:** send `created_at` and `display_updated_at` from the client;
  never send `updated_at`. The database sets it to now, which puts an imported note
  ahead of every other device's pull cursor. An old `updated_at` would put it behind,
  and that device would never pull it; the membership scan only reconciles deletions.
- Updates filter on `updated_at` equal to the server's **raw** timestamp string.
  Parsing it to a `Date` drops Postgres microseconds and breaks the comparison.
- A zero-row update re-reads the server row and handles four cases: RLS hid the
  returned row (retry, never reinsert); the content changed (conflict); only metadata
  changed (`pinned`, `deleted_at`, `display_updated_at`; merge once and retry); the
  row is gone (rebuild from the local encrypted record).
- A rebuild re-queues the note's tag links, which the server's cascade deleted, and
  clears queued creates for that note (`settleRebuiltNote`).
- No conflict is raised when the content hashes match.
- Tags are `UNIQUE(user_id, name)`. The web checks for an existing tag by id only, so
  the same name created offline on two devices fails with `23505` and blocks. iOS does
  better: on `23505` for a tag create, fetch the server tag with that name, re-point
  local note links to its id, and drop the local duplicate. A tag colour must be a
  `TAG_COLORS` key.

**Pulls**

- `fullSync` runs pull then push under one lock. `pauseSync` and `resumeSync` stop it
  during key changes.
- Notes and tags pull independently. The pull cursor comes from synced rows only, and
  falls back to a full pull when a confirmed content hash is missing.
- Every pull scans all note ids and all tag ids, paginated, and deletes local synced
  rows the server no longer has. **If any page fails, nothing is deleted.**
- `reconcileNoteTags` runs a full paginated scan on every pull.
- Plaintext server or local rows fail the read closed.
- `display_updated_at` is tracked apart from the server's `updated_at`. A trigger sets
  it to now on any update that leaves it unchanged, so pin and trash move it.
- "Synced" only after a server-confirmed content hash.

**Realtime, conflicts and lifecycle**

- Realtime events are applied to the local store without queueing a write, so an echo
  of the app's own write cannot loop. The web has no echo filter in use:
  `pendingMutations` in `syncEngine.ts` is filled but never read.
- A realtime upsert applies when the local note is synced, has no local edit time, or
  the server's `updated_at` is newer than the local edit; a pending note stays pending
  (`upsertNoteFromServer`).
- A realtime delete of a note with unsynced local work becomes a conflict, not a
  delete (`deleteNoteFromServer`).
- Conflict previews decrypt both versions; the unchosen one is saved as a copy before
  resolving.
- Startup hydration merges and never clears queued work.
- Sign-out clears the local database and sync state, as two separate steps on the web
  (`AuthContext.tsx`); both run.
- iOS suspends a backgrounded app within seconds. A flush in progress runs inside
  `beginBackgroundTask`. On return to the foreground, Realtime resubscribes and a
  `fullSync` runs.
- The database directory is excluded from iCloud backup and uses
  `completeUntilFirstUserAuthentication` file protection.

**Done when** a note edited offline on the phone syncs on reconnect and opens unchanged
in the web editor; the same note edited on both sides offline produces a conflict with
both versions kept; the four web sync test files have Swift counterparts that pass.

**Test where it should not fire:** a realtime event for the app's own write changes
nothing; another device's edit that arrives within two seconds of a local write is
still applied; a pull while the queue holds a write does not overwrite it; a realtime
delete over unsynced work keeps the work as a conflict; a locked note is never queued
for upload; a failed membership page deletes nothing; two writes to the same note
never run in the same batch; batch N+1 does not start until batch N finishes, and a
delayed parent insert finishes before its tag link starts; an old imported note still
reaches a device whose cursor is recent; sign-out during a flush leaves nothing of the
first account on disk; a background task that expires mid-batch leaves the queue
retryable; a database behind the required schema version gets no writes.

### 169 · Accounts and sign-in · weeks (2 to 3)

**Depends on** production email (launch item 86: custom SMTP on the custom domain).
Supabase's built-in sender only reaches the project's team members, at a few emails an
hour. Account confirmation, password reset, resend and the deletion re-auth code all
need it.

- **Auth email links open the web.** The web builds confirmation and reset links from
  its own origin (`AuthContext.tsx`). In v1 they stay that way: a user who resets a
  password from iOS finishes on the web, then signs in on the phone. A universal link
  into the app is later work.
- **Recovery-key unlock**, moved from 166: keys held back until a new passphrase is
  saved, through the re-wrap procedure in **Metadata writes**.
- Migration of unmigrated accounts (`buildMigratedVault`) and the legacy key-check
  upgrade, through the same write rules.
- Google and GitHub through `ASWebAuthenticationSession` with PKCE. Register
  `com.yidhan.app` in `CFBundleURLTypes`, and add `com.yidhan.app://auth-callback` to
  Supabase's Redirect URLs by hand before the build that needs it.
- **Sign in with Apple**, native, through Supabase `signInWithIdToken`. Setup: an Apple
  Services ID and `.p8` key, the client secret JWT in Supabase (it expires every six
  months; put the renewal in the release checklist), and Apple's private email relay
  configured for the auth sender, so codes reach `@privaterelay.appleid.com` addresses.
  Register both client IDs in Supabase, the Services ID first, for web OAuth.
- The web gets a Sign in with Apple button too, or Apple-only accounts cannot use the
  web.
- **Apple token revocation.** Supabase keeps no Apple refresh token. At sign-in the app
  sends Apple's authorization code (valid five minutes) to a new Edge Function. The
  function exchanges it for tokens using the bundle id and a `.p8`-signed client
  secret, and stores the refresh token in a new table, with the client id it was issued
  to: the bundle id for native sign-in, the Services ID for web. Revocation must use
  that same client id. The table is a migration, RLS with no client access, service
  role only. Web sign-in needs the same capture; check what Supabase's
  OAuth callback exposes before building it. All of this deploys before Apple sign-in
  is enabled.
- New account setup on the phone: passphrase, recovery kit, vault, through the setup
  procedure in **Metadata writes**.
- **Account deletion** uses the existing server flow. Re-auth (password, or an email
  code for OAuth and Apple accounts) goes to `confirm-sensitive-action`, which returns
  a ten-minute, single-use token. `request_account_deletion` consumes it and schedules
  deletion 14 days out; `cancel_account_deletion` cancels. The `process-account-deletions`
  worker does the final deletion. iOS shows the status and offers request and cancel.
  Apple revocation is a new step in that worker, before it deletes the auth user.

**Done when** each sign-in method works on a device against production; an account
created on the phone unlocks on the web; a recovery-key unlock on the phone sets a new
passphrase that works on the web; and running the deletion worker against a test Apple
account (with its wait shortened, or the row's date moved) deletes it and revokes its
token.

**Test where it should not fire:** a callback URL that is not the auth callback, or
carries an error, changes nothing; a callback while the vault is locked unlocks
nothing; recovery unlock decrypts nothing before the new passphrase is saved; setup
stops when another device finished setup first; a re-wrap stops when another device
changed the passphrase; a lost response followed by a retry does not wrap twice;
switching accounts mid-unlock or mid-sync carries nothing across; a reused or expired
confirmation token is refused; a cancelled deletion leaves the account working; a
worker retry after a failed revocation does not delete the user twice; Hide My Email
for someone who already has an account under their real address does not merge or
expose the accounts; confirmation, reset and resend work, including a delayed email
and the resend limit, and an email reaches a relay address.

### 172 · v1 features · weeks (1.5 to 2)

- Tags, pin, delete, search. The search index is in memory only, never persisted.
  Locking during indexing leaves no index behind.
- **Trash:** restore and permanent delete are in v1. Notes deleted more than 30 days
  ago are hidden. iOS does not run the purge: the web deletes expired trash from the
  client on load (`cleanupExpiredFadedNotes`), and the server cron job in
  `add_faded_notes_cleanup_cron.sql` is not enabled. An iOS-only user's expired trash
  stays on the server, hidden, until the web runs or the cron job is enabled.
- Letters: create, copy the link, revoke, re-share, under the table rules in the
  contract. The base URL is a build setting, so the custom domain (#157) needs no code
  change. Letters open on the web.
- **Export through the share sheet, Library JSON v1 only** (`exportNotesToJSON`),
  bodies as raw stored HTML. That is the format the web imports whole. Within the web
  importer's limits: 1,000 notes and 10 MiB per file, titles and content within the
  title rule. A larger library splits into several files. Locked notes are left out
  and the count is shown. Single-note JSON is not offered: the web importer cannot
  read it. Markdown, the account export and backups are #173. One note can
  be shared as a PDF, printed or copied as text from its share menu (2026-12-16).
- Settings: theme, text size, auto-lock.

**Done when** each bullet works on a device against production, and the web imports
every file of an export made on the phone.

**Test where it should not fire:** sharing a note whose row is live, revoked or expired
replaces the row, and the old link stops opening; deleted, unsynced and another user's
notes cannot be shared; a note in the trash past 30 days does not show; an export omits locked notes and says how many; an
export at 1,000 notes and at 10 MiB imports, and one past either limit is split;
locking during an export stops it and writes nothing.

### 178 · Nested lists and checklists in the editor · weeks (1 to 2)

Moved from `docs/roadmap.md`. Split from #171 to land before the App Store release.
The editor edits nested bullet and numbered lists, and checklists with tappable
checkboxes, nested ones included. Two PRs.

- **178-1, nested lists.** A list item is still one paragraph, followed by any number
  of bullet or numbered lists, to any depth. The text view keeps one paragraph per
  item; each item's kind carries its path, the lists it is in from the outside.
  `repairNesting()` keeps the flat paragraphs a valid tree after every structural
  edit. Tab nests an item (ProseMirror's `sinkListItem`); Shift-Tab, Backspace at an
  item's start, Return in an empty item and the list button on its own kind lift it
  one level (`liftListItem`). The toolbar gets Indent and Outdent, since a phone
  usually has no Tab key. Every key and command is recorded on the web's headless
  Tiptap in `scripts/note-html-corpus.mjs` and replayed on iOS. Where the web's result
  falls outside the subset, iOS keeps its own result and the case says why.
- **178-2, checklists.** The stored task item form
  (`<li data-checked="…" data-type="taskItem"><label>…</label><div><p>…</p></div></li>`),
  a tap on the box to tick it, a checklist button, and task lists nested in and around
  bullet and numbered lists. A task item's kind is its path with a tick: `tl N` levels
  in the text form, `/x` when ticked. A tap on the box changes only that kind, so it is
  one undo step that moves no character, caret or selection. The checklist button is
  Tiptap's `toggleTaskList`: crossing between task and bullet or numbered lists
  converts the nested lists too and clears every tick. A list button acts on the list the selection starts in, as Tiptap's `toggleList` does, so an outer checklist the selection only ends in keeps its ticks. Tiptap's keymap order is kept:
  Tab and Shift-Tab act on the nearest task item first, and Backspace and Delete may
  run both the list item and the task item rule. 184 key, tick and command cases are
  recorded on headless Tiptap; 14 keep their own iOS result because the web's falls
  outside the subset, each with a reason. Tick and checklist-button cases use the
  corpus source `checklistEdit`: the corpus script records them on headless Tiptap, and
  the contract test replays them in the real `RichTextEditor`, where a tick is a click
  on the box's own `<input>`. An empty last task item inside a ticked item draws its
  box faded, like the rest of that item.
- **Still owed for 178:** the device test in **Done when** (a task ticked on the phone
  shows ticked on the web), and other checks on a real iPhone, run by the owner. The
  reader's task items sat about 4 pt further apart than the web's CSS gives, because the
  box symbol set the row's height. The box now takes no height (#378): on the simulator,
  reader task items are 33.3 to 33.7 pt apart against the editor's 33.3, and plain lists
  stay at 32.0 in both. On the simulator (`-EditorGallery -EditorBesideReader
  checklist`), #377 brought the editor's boxes in line with the reader's in colour,
  weight, height and fade; nested task lists still sit 1 to 2 pt further right in the
  editor, left as negligible. `-EditorSelfCheck` passes 49 of 49 and compares the empty
  last box with a drawn box on screen.

**Done when** a note whose only formatting outside the v1 subset is nested lists or
checklists opens editable on iOS and round-trips with no byte diff, and a task ticked
on the phone shows ticked on the web. Evidence: Swift round-trip tests, the corpus gate
and the headless Tiptap gate in CI, and a device test.

**Test where it should not fire:** a note that also has a link, quote, code or
anything else outside the subset opens read-only; a list item with more than one
paragraph stays read-only (#171); a tap on a checkbox in a read-only or locked note
changes nothing and queues no save; the first item cannot indent; Shift-Tab at the
top level leaves the list as the flat-list code does; mixed bullet, numbered and task
nesting round-trips; flat lists and the existing corpus pass unchanged.

### 171 · The rest of the editor schema · weeks

Moved from `docs/roadmap.md` on 2026-12-19 (`DECISIONS.md`, 2026-12-19). The editor
edits everything the web editor writes (`RichTextEditor.tsx`), so a note opens
read-only only when its bytes do not round-trip or it holds something the web editor
does not write. Four PRs, in order. The fidelity rule does not change, and each PR
widens the subset only as far as it can keep the stored HTML byte for byte.

- **171-1, marks.** Underline, strike, inline code and highlight: the model, the
  fidelity gate, the serializer with ProseMirror's fixed order for nested marks, the
  toolbar, and paste coerced to the wider subset. Every key and command is recorded on
  the web's headless Tiptap in `scripts/note-html-corpus.mjs` and replayed on iOS, as
  in 178. **Merged as #384 on 2026-12-19.** The stored forms are `<u>`, `<s>`, `<code>`
  and a bare `<mark>`; mark order, outermost first, is bold, code, italic, strike,
  underline, highlight; code takes no other mark. The toolbar stays one scrolling row,
  and every button's hit area is 44 pt. Bold, Italic and the four new marks sit past
  the first screen of that row; the order is an open design question for the owner.
  On the simulator the self-check passes 54 of 54 and the marks match the reader in
  light and dark. Not checked: a hardware keyboard, and a real iPhone.
- **171-2, links.** The stored `<a>` form exactly as the sanitizer leaves it. Add,
  change and remove a link. A tap in the editor places the caret; opening the link is
  a separate, explicit action. A link with a scheme the web refuses is never made
  editable.
  **Merged as #386 on 2026-12-19.** A link is editable only as
  `<a target="_blank" rel="noopener noreferrer" href="…">`, outermost of all marks; any
  other form keeps the note read-only. A Link button after Highlight, and Command-K,
  open a sheet with Save, Change, Remove and Open. Editing, autolink and paste follow
  Tiptap's Link extension, recorded on headless Tiptap. Autolink uses a hand
  translation of linkifyjs 4.4.0, a derivative work: its MIT licence is in the file
  header and bundled in the app. `LinkPolicy` now opens `tel:` as well as `http`,
  `https` and `mailto`, in the reader, the PDF and the sheet. Known differences from the
  web: relinking part of a link writes one `<a>` where the web writes two; the sheet
  refuses non-ASCII and IPv6 hosts; a phone link stored with spaces shows as plain text
  in the reader; undo does not re-run autolink. On the simulator the self-check passes
  57 of 57 and links match the reader in light and dark. Not checked: a URL pasted over
  a selection by hand (its two corpus cases pass), VoiceOver by ear, and a real iPhone.
- **171-3, blocks.** Blockquotes, code blocks and horizontal rules, with the web's
  Return, Backspace and input rules recorded on headless Tiptap.
  **Merged as #389 on 2026-12-20.** The stored forms are `<blockquote>` holding any
  block, `<pre><code>` with no attribute and its text escaped, and a bare `<hr>`. An
  attribute on any of them, an empty quote, a `<pre>` without `<code>`, or code text
  with a carriage return, U+2028 or U+2029 keeps the note read-only, and so does a
  list item holding one of these blocks (that is 171-4). The toolbar gains Quote, Code
  block and Rule after Link; a hardware keyboard has Command-Shift-B and
  Command-Option-C. Leaving code with the arrow keys is not built: it could not be
  recorded in jsdom. Known differences from the reader: the editor wraps long code
  lines where the reader scrolls them, and paragraphs inside a quote sit a line
  spacing further apart. The simulator found four drawing faults, all fixed before the
  merge; the last was a block at the end of a note drawn from a width kept from before
  the view had its size. On the simulator the self-check passes 60 of 60 and the blocks
  match the reader in light and dark, each as a note's last block too. Codex reviewed
  only the first commit; its two paste findings are fixed. Issue #390 records a web
  bug found on the way: a raw-HTML note whose code block has a blank line does not
  survive the web's own Markdown export and import. Not checked: VoiceOver by ear, the
  hardware-keyboard shortcuts, and a real iPhone.
- **171-4, alignment and long list items.** Text alignment on paragraphs and headings,
  and list items with more than one paragraph or with a block inside.
  **Merged as #393 on 2026-12-20.** The stored forms are
  `style="text-align: left|center|right|justify;"` on a paragraph or a heading, and a
  list or task item whose first block is a paragraph followed by paragraphs, headings,
  quotes, code blocks, rules or nested lists. Alignment spelled any other way, an item
  that starts with a heading, a rule or a list, an empty item, and a list inside a
  quote inside an item keep the note read-only. The toolbar gains Align center; a
  hardware keyboard has Command-Shift-L, E, R and J. Known differences from the
  reader: the editor justifies a justified paragraph where the reader shows it left
  aligned, and the spacing between blocks inside an item is read from the reader, not
  measured. Two independent reviews of the editing code found edits across long items
  that saved a different list structure from the web, and one Backspace that could
  never delete a paragraph after a quote in an item. Each case was recorded on
  headless Tiptap (`longReview/*`) and fixed before the merge, with a paste crash that
  was on `main` too. On the simulator the self-check passes 67 of 67 and the `align`
  and `longItems` pages match the reader, each block as a note's last block too.
  Codex did not review the later commits. Not checked: VoiceOver by ear, the
  hardware-keyboard shortcuts, and a real iPhone.

  **"Done when" is not fully met.** Seven notes the web's editor can write still open
  read-only: a bullet list and a checklist inside a quote inside an item
  (`longForm/listInQuoteInItem`, `longForm/taskListInQuoteInItem`), which the
  editor's flat model cannot hold; U+2028 or U+2029 in text
  (`unicode/lineSeparatorByEditor`, `unicode/paragraphSeparatorByEditor`,
  `code/lineSeparator`); and two link forms (`link/targetSelfKept`,
  `link/hrefAngleBrackets`). They stay read-only and are never written back. Whether
  to build them is the owner's call; the device test is still owed.

**Done when** every note in the web corpus opens editable on iOS and round-trips with
no byte diff. Evidence: Swift round-trip tests, the corpus gate and the headless Tiptap
gate in CI, `-EditorSelfCheck` on the simulator, and a device test by the owner.

**Test where it should not fire:** after each PR, a note that uses a format from a
later PR still opens read-only and is never written back; unknown tags, attributes,
classes and `javascript:` links stay read-only; pasted rich text never adds a mark or
block the web editor does not write; a mark toggled with no selection applies to the
next typed text only; inline code takes no other mark if the web forbids it; Undo
after a remote replacement does not bring back the replaced text; the existing corpus
and the 178 cases pass unchanged.

### 173 · Backups and other export formats on iOS · weeks

Moved from `docs/roadmap.md` on 2026-12-19 (`DECISIONS.md`, 2026-12-19). The backup
envelope and its vectors are already in the encryption contract (165-3). Two PRs.

- **173-1, encrypted backups.** Create a `.yidhan` backup from Settings with its own
  backup passphrase and hand it to the share sheet. Restore one from the Files picker.
  A restore follows the web importer's rules (`useImport.ts`): the same limits, the
  same schema checks, and the same handling of a note that already exists. Restored
  notes are encrypted with the account key and queued like any other write.
  **Merged as #383 on 2026-12-19.** The file is the web's v2 account export in the
  web's envelope. A backup over 1,000 notes or 10 MiB is split into parts, each sealed
  on its own under the same passphrase, because the web's import screen refuses a
  larger file. Every restored note is new, as on the web, so restoring twice gives two
  copies; tags match by name, ignoring case. Unlike the web, the restore is one
  transaction: all of it or none. Codex did not review this PR (usage limit); the
  Claude bot and one independent review did. Not checked: the real share sheet and
  Files picker, and a real iPhone.
- **173-2, Markdown and account JSON.** Export the library as Markdown and as the
  account JSON, in the web's formats, through the share sheet.
  **Merged as #385 on 2026-12-19.** Markdown matches the web's `downloadMarkdownZip`
  byte for byte: one `.md` file, not a zip. The converter is a port of the web's regex
  chain, with its fallback to sanitized HTML, because only that gives the web's bytes.
  The full backup is the web's version 2 file; the profile, every account tag and the
  open share links are read from the server. Offline or on a failed read the phone
  writes no file and says so; the web writes one with an empty share list. An export
  now survives a sync refresh and is dropped only by a lock, a sign-out or a new
  sign-in; that also fixed the JSON export. Left open: an account with no exportable
  notes gets no full backup, where the web still writes one. On the simulator all ten
  Settings states draw correctly and a lock closes the share sheet. Not checked: the
  real share sheet with a `.md` file, larger text sizes, and a real iPhone.

**Done when** a backup made on the phone restores on the web and the reverse, and a
Markdown export from the phone imports on the web. Evidence: Swift vector tests,
Vitest import fixtures and a device test by the owner.

**Test where it should not fire:** a wrong backup passphrase, a truncated file or a
changed byte writes nothing; a lock during a backup or a restore stops it, leaves no
file and no half-restored library; locked notes are left out and counted; a restore
never overwrites unsynced local work; a backup the web's import screen would refuse
for size is split or the writer is told before it is made; no plaintext file is left
on disk after the share sheet closes; a weak backup passphrase is refused under the
passphrase policy.

### 106 · Face ID unlock · days (1 to 2)

Moved from `docs/roadmap.md`.

- `K` stored in the Keychain behind `.biometryCurrentSet`, with
  `kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly`, keyed by user id, together with
  the `vault.keyCheckVersion` it was stored under.
- `NSFaceIDUsageDescription` in `Info.plist`.
- After Face ID returns `K`, the key check runs before anything unlocks. When the app
  is online it also compares the stored `keyCheckVersion` with fresh metadata. A
  higher server value means the passphrase changed elsewhere: delete the item and ask
  for the passphrase. An item with no stored `keyCheckVersion` (for example, enrolled
  before the account was migrated) counts as stale the same way. This follows the
  design doc
  (`2026-09-07-key-migration-and-rotation-design.md` §2.2); the web does not do this
  yet.
- Keychain items survive an uninstall. On the first launch after an install (a flag in
  `UserDefaults`, which an uninstall clears), delete them.
- A failed or changed biometric falls back to the passphrase. Sign-out deletes the
  item. Lock now keeps it, as auto-lock does (`DECISIONS.md`, 2026-12-15).
- Face ID starts by itself once per arrival at the unlock screen (launch, auto-lock),
  with the app in front; a cancelled or failed prompt leaves the reader to tap. A
  passphrase unlock with the setting off asks once per account, "Use Face ID next
  time?" (`DECISIONS.md`, 2026-12-15).

**Done when** a cold start unlocks with Face ID; adding a new face forces the
passphrase; a reinstall asks for the passphrase.

**Test where it should not fire:** after a passphrase change on the web (same `K`, a
higher `keyCheckVersion`), Face ID unlocks nothing and asks for the passphrase; a key
that fails the key check unlocks nothing; Face ID stored for user A unlocks nothing
after signing in as user B.

### 105 · App Store · days of work (2 to 4), then Apple's review

- `PrivacyInfo.xcprivacy` with the required-reason APIs declared (`UserDefaults`, file
  timestamps), and third-party SDKs pinned to versions that ship their own manifests.
- App Store privacy labels, checked against `docs/reference/outbound-data.md`.
- Export compliance as settled in 164.
- A review account with a passphrase in the review notes.
- A device checklist for iOS, like #81's: two iPhone sizes, light and dark, offline,
  Face ID, backgrounding mid-sync, every failure scenario above.

**Done when** the app is live on the App Store and the checklist is recorded.

## Out of scope for v1

- Not a release blocker, but in this plan since 2026-12-19: the full editor schema
  (#171) and backups, Markdown and account export on iOS (#173). The first App Store
  build ships with whatever of them has merged.
- iPad and landscape layouts (#138). v1 runs on iPad as an iPhone app.
- Widget, share extension, Siri Shortcuts (#137).
- Passkey unlock.
- Opening letter links in the app.
- Mac Catalyst.

## Risks

| Risk | What we'd see | Mitigation |
|---|---|---|
| Crypto mismatch | Notes from one client will not open on the other, or content hashes never match and every edit looks like a conflict | Golden vectors both ways in CI before any write path exists |
| Metadata write loses access | A recovery key or passphrase stops working after a write from iOS | Port the service procedures, merge into raw metadata, read back; tests in 165 |
| Editor loses formatting | A note edited on iOS changes on the web, or the web autosaves it on open | Byte-level fidelity gate, and Swift output loaded in headless Tiptap in CI |
| Too many notes open read-only | The phone feels like a viewer for heavy formatters | The survey at the start of 167 counts them and sets when #171 starts |
| Sync divergence | Lost or duplicated writes | Port each web sync test; no server writes until 168 passes |
| Two clients drift | A web change breaks iOS silently | Vectors and the HTML corpus run on the paths in **CI scope** |
| Server not ready | Writes fail silently, or Apple accounts cannot be deleted properly | Schema guard in 168; revocation and email are dependencies of 169 |
| Launch slips | Public launch waits on iOS work | The launch plan keeps priority; iOS takes the time around it |
| Learning curve | Slow early milestones | 164 and 166 are small and end on your phone |
| App Review | Rejection | Sign in with Apple, token revocation and the Face ID usage text are in the plan; account deletion already exists |
| Plaintext on disk | Note text in the App Switcher snapshot or an iCloud backup | Privacy screen (166); database excluded from backup with file protection (168) |
| Estimate slips | Swift and UIKit run slower than the React work did | 167 and 168 stay provisional until the spike and the first two-device test; 169 and 172 are split so either can move |

## Open questions

1. **Export compliance.** The app ships libsodium's Argon2id, which is crypto from
   outside the OS. Apple asks for the French declaration when an app uses standard
   algorithms from outside the OS and ships in France; it does not say whether a KDF
   counts. Decide during 164: file the declaration, or leave France out of the first
   release.
2. **Sentry on iOS.** Include it in v1, or ship without crash reporting at first? If
   included, its privacy manifest and the scrubber land with it.
3. **Android.** The Capacitor app stays. Its origin issue (share links and OAuth
   redirects built from `https://localhost`) is roadmap item 170.
4. **Roadmap #136 order.** #136 moves the vault into a table. A shipped iOS build that
   reads `user_metadata.vault` breaks the day it lands. Decide before 169: land #136
   before the first App Store build, or have #136 keep `user_metadata` readable until
   every shipped iOS build reads the table.

## When this ships

- `PRODUCT.md` Platform: done in the commit that made this plan ACTIVE.
- `CLAUDE.md`: when 165 lands, add the rule that crypto, vault, note schema, database
  schema and sync changes land in both clients, with the vectors.
- `docs/progress.md` and `src/data/changelog.ts`: one entry per milestone that ships.
- `README.md`: the iOS (Native) row gets the App Store link.
- This plan flips to COMPLETE and moves to `docs/archive/`.
