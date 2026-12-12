Status: ACTIVE
Last verified: 2026-12-11

# iOS app in SwiftUI

Build Yidhan for iPhone as a native SwiftUI app that reads and writes the same
encrypted notes as the web app. This replaces
`2026-12-10-ios-native-app-plan.md`, which proposed a Capacitor wrapper and flipped to
SUPERSEDED in the same commit. It runs beside the public launch plan; the cap on ACTIVE
plans is two while both are open (`DECISIONS.md`, 2026-12-11).

A visual summary of this plan is published as a page in the app's design system. The
lists below are the same lists. Gemini reviewed this plan against the code on
2026-12-11; its verified findings are folded in, and the one disputed finding is in
`docs/reviews/2026-12-11-ios-plan-review.md`.

## The ask

1. Ship an empty app to your own phone through TestFlight first (164). It teaches
   signing and the release pipeline before any real code depends on them.
2. Build the crypto core and prove it matches the web app byte for byte (165). Nothing
   else starts until it does.
3. Ship a read-only app to yourself (166) and use it daily. Then the editor (167),
   the sync engine (168), accounts and sign-in (169), the rest of v1 (172), Face ID
   (106), and the App Store (105).

Effort is **days** (under a week), **weeks** (one to three), or **a month or more**,
as in `docs/roadmap.md`; each milestone also carries a range. The whole plan is about
**eight to twelve weeks** to a build ready for review, then Apple's review time. That
assumes the pace this repo ships at with Claude writing most of the code (74 commits in
the month to 2026-12-10), with the launch plan taking priority when the two compete.
Swift and UIKit work will run slower than React work did; the ranges allow for that.
The editor and the sync port are most of the uncertainty.

| Item | Range |
|---|---|
| 164 First TestFlight | 1 to 2 days, after Apple approves the membership |
| 165 Crypto core | 3 to 5 days |
| 166 Read-only app | about 1 week |
| 167 Native editor, v1 subset | 1.5 to 2.5 weeks |
| 168 Offline store and sync | 2 to 3 weeks |
| 169 Accounts and sign-in | about 1 week |
| 172 v1 features | 1 to 1.5 weeks |
| 106 Face ID | 1 to 2 days |
| 105 App Store | 2 to 4 days of work, then Apple's review |

## What "native" means here

- **SwiftUI for every screen**, UIKit only where SwiftUI cannot do the job (the rich
  text view). No web view anywhere in the app.
- **The same data.** Notes, tags, vaults, letters and backups written by iOS open on the
  web, and the reverse. One account, one database, one encryption format.
- **The same design language.** Newsreader, the theme tokens, the leaf corner, sentence
  case (`DESIGN.md`). iOS navigation and gestures, but not iOS default styling.
- **Plaintext stays off disk.** The local database holds ciphertext for notes, the
  same as the web's IndexedDB. Tags, ids and timestamps are plaintext there, as on
  the web; the database is excluded from iCloud backup and uses file protection. The
  App Switcher snapshot is covered by a privacy screen.
- **Two clients from now on.** Every change to the encryption format, vault metadata,
  note HTML schema or sync rules has to land in both. This is the main cost of the
  choice; see `DECISIONS.md`.

## Architecture

| Part | Choice | Why |
|---|---|---|
| Minimum iOS | 17 | Observation framework and TextKit 2. Raise to 17.4 or 18 if the editor spike hits TextKit 2 bugs in early iOS 17 |
| Repo layout | `ios/` in this repo: `YidhanCore` (Swift package) and the `Yidhan` app | Golden vectors, docs and CI stay next to the web code they must match |
| `YidhanCore` | Crypto, models, note HTML schema, sync engine | Runs under `swift test` on macOS, no simulator needed |
| Backend | `supabase-swift` (auth, PostgREST, Realtime) | Official client; same RLS and RPCs |
| Argon2id | libsodium `crypto_pwhash`, `ALG_ARGON2ID13` | Matches the web parameters: 16-byte salt, t = 3, m = 64 MiB, p = 1. libsodium takes memory in bytes (`67_108_864`); the web's `memorySize: 65536` is KiB |
| AES-GCM, HMAC | CryptoKit | Platform code, no dependency |
| Local store | SQLite through GRDB | Explicit schema and migrations for the sync queue. SwiftData rejected: migrations and queries are too opaque for a queue that must not lose work |
| HTML parsing | SwiftSoup | Parses Tiptap HTML into the schema model |
| Errors | `sentry-cocoa` with a scrubber that drops encrypted fields | Same rule as the web |
| Colours | `Theme.generated.swift` written from `src/themes/` by `npm run theme:generate` | "Never hardcode colours" holds on iOS too |
| Fonts | Newsreader and Courier Prime bundled as OTF, licences in the bundle | Self-hosted, as on the web |

## The encryption contract

The Swift code must reproduce `src/lib/encryption.ts`, `vaultKey.ts`,
`vaultMetadata.ts`, `recoveryKey.ts` and `recoveryKeyFormat.ts` exactly. Each line
below is a place where a plausible Swift default produces data the web cannot read.

**Wire format**

- Every AES-256-GCM ciphertext is stored as `ciphertext || 16-byte tag`, standard
  base64, with the 12-byte IV in its own field. CryptoKit's `SealedBox.combined` puts
  the nonce in front, and `.ciphertext` leaves the tag off: use
  `sealedBox.ciphertext + sealedBox.tag`, and split the last 16 bytes off on decrypt.
- UUIDs are lowercase in every AAD and every stored id. Swift's `uuidString` is
  uppercase, so lowercase it before use. Tests include mixed-case input.
- Binary values are standard base64, except share tokens and the share key, which are
  unpadded base64url.

**Keys**

- Legacy derivation: Argon2id over the passphrase and the 16-byte `encryption_salt`,
  64 bytes out. The first 32 bytes are the AES-256-GCM key, the last 32 the
  HMAC-SHA-256 key.
- Vault: a 32-byte KEK from Argon2id over a 16-byte `kekSalt`; the 64-byte `K` wrapped
  with AES-256-GCM, AAD `vault:<userId>:<wrapVersion>`.
- Recovery wrap: the 32-byte recovery key is the AES-256-GCM key itself, **with no
  Argon2id**. It wraps the same `K` with AAD `vault-recovery:<userId>:<recoveryVersion>`.
- A vault or recovery wrap that reads as `unsupported` or `malformed`
  (`vaultMetadata.ts`) is never overwritten. The app fails closed and says so.

**Key checks**

- The plaintext is the sentinel `yidhan-key-check-v1`, encrypted under the AES half
  of `K`, never under the KEK.
- Format v1 has no AAD. Format v2 uses AAD `yidhan-key-check:<userId>:v2`.
- **`vault.keyCheck` always uses format v2.** `vault.keyCheckVersion` is a generation
  counter that starts at 1 and rises with every key change; it is not the format.
  Reading 1 as format v1 fails every vault unlock.
- `encryption_key_check` on an unmigrated account carries its own format version,
  stored as a string, a number or not at all (`parseKeyCheckVersion`).
- Every restore path verifies the key check before unlocking, Face ID included.

**Account flows**

- New account (`buildNewVault`): a random 64-byte `K`, a fresh `encryption_salt` (this
  is what marks the account as set up on the web), a recovery wrap, and a throwaway
  `retiredLegacyKeyCheck` so the legacy path fails closed.
- Unmigrated account: unlock with the legacy derivation, then migrate exactly as the
  web does (`buildMigratedVault`). The read-only app (166) unlocks without migrating;
  migration ships with 169, the first milestone that writes account metadata.
- Recovery-key unlock holds the keys back until a new passphrase is saved through
  `rewrapVault`: new `kekSalt`, `wrapVersion` and `keyCheckVersion` each up by one,
  recovery wrap kept.

**Notes**

- Title and content as one JSON blob, AES-256-GCM, 12-byte random IV, AAD
  `<noteId>:<userId>`.
- Content hash: HMAC-SHA-256 over `JSON.stringify({ title, content })`, stored as
  standard base64. **Swift's `JSONEncoder` does not produce the same bytes**: it
  escapes `/` and does not promise key order. Write the two-key JSON by hand with
  ECMAScript's string escaping: `\"`, `\\`, `\b`, `\f`, `\n`, `\r`, `\t`, other
  characters below U+0020 as lowercase `\u00xx`, and nothing else escaped. Vectors
  cover slashes, quotes, control characters, emoji and non-Latin text.

**Letters**

- A fresh 32-byte key per share, AAD `share:<token>:v1`. The token is 16 random
  bytes as unpadded base64url. The link carries the key as `#k=<base64url>`.
- The payload is `{ version: 1, title, content, tags: [{ name, color }], sharedAt }`
  with `sharedAt` in ISO 8601; the stored record has `version: 1`. Expiry is 1, 7 or
  30 days, capped at 30 by the database.

**Recovery key text**

- 32 bytes as 52 unpadded RFC 4648 base32 characters, in groups of four.
- The parser ignores case, spaces and hyphens, reads `0`, `1`, `8` as `O`, `I`, `B`,
  and rejects a final character whose four spare bits are not zero.

**Golden vectors, both ways.** `scripts/crypto-vectors.mjs` runs the web code with
fixed salts and IVs and writes `ios/YidhanCore/Tests/Fixtures/web-vectors.json`.
Swift tests decrypt and re-derive every vector. Swift writes `swift-vectors.json`;
a Vitest test decrypts those with the web code. CI runs both. The vectors cover every
item above, including new-account, migration and re-wrap outputs.

## Milestones

Numbers 164 to 169 and 172 are new ledger items. 105 and 106 move here from
`docs/roadmap.md`; 105 now means the SwiftUI app on the App Store.

### 164 · Toolchain and first TestFlight · days (1 to 2)

- Apple Developer Program ($99 a year), bundle id `com.yidhan.app`.
- `ios/` with an Xcode project and an empty `YidhanCore` package.
- An app that shows the Yidhan logo on the theme background, uploaded to TestFlight
  and installed on your iPhone.
- CI: a macOS job that runs `swift test` and builds the app for the simulator, on PRs
  that touch `ios/`.
- `docs/setup/ios-build.md`: Xcode version, signing, TestFlight upload steps.

**Done when** the empty app installs from TestFlight on a real iPhone, and a PR that
breaks `ios/` fails CI.

### 165 · Crypto core · days (3 to 5)

- Everything in **The encryption contract**, in `YidhanCore`, with no UI.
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

### 166 · Read-only app · about 1 week

- Email and password sign-in.
- Unlock with passphrase or recovery key, against the real vault.
- Pull notes and tags, decrypt in memory, show the library and a read view.
- **A native renderer for the whole web schema**, not only the v1 editing subset: every
  node and mark in `RichTextEditor.tsx`, read-only. No web view, so this is native
  code. Links open only for `http`, `https` and `mailto`; anything else is dropped.
- Locked notes render as locked cards.
- A privacy screen covers the window when the app goes inactive, so the App Switcher
  snapshot never shows a note.
- TestFlight to yourself. You can read your real notes on your phone.

**Done when** a note written on the web appears, readable, on the phone, with every
node and mark rendered; and the app cannot write anything: no code path calls an
insert, update or delete.

**Test where it should not fire:** a manual lock and a sign-out clear keys from memory;
a backgrounded app past the auto-lock time shows the unlock screen; the App Switcher
shows the privacy screen, not a note; a `javascript:` link does nothing.

### 167 · Native editor, v1 subset · weeks (1.5 to 2.5)

The riskiest item. Notes are stored as Tiptap HTML. The editor must load that HTML,
edit it, and save HTML the web editor reads back unchanged.

- **v1 edits a subset of the web schema:** paragraphs, empty paragraphs, hard breaks
  (`<br>`), headings 1 to 3, bullet and ordered lists with one paragraph per item,
  bold and italic. Tiptap wraps every list item's text in `<p>`; the model does too.
- **Read-only in v1, editable in #171:** nested lists, list items with more than one
  paragraph, ordered lists with a `start` attribute, and everything else the web
  editor writes (`RichTextEditor.tsx`: underline, strike, inline code, code blocks,
  blockquotes, links, horizontal rules, text alignment, highlight, task lists).
- A schema model in `YidhanCore`: HTML → model → HTML. The serializer reproduces
  Tiptap's `getHTML()` exactly: its entity escaping, its tag forms (`<br>`, not
  `<br />`), and ProseMirror's fixed order for nested marks. SwiftSoup normalises
  entities and whitespace when it parses, so the gate compares serializer output to
  the stored string, never a SwiftSoup re-print.
- A `UITextView` on TextKit 2, wrapped for SwiftUI, rendering the model with the
  design tokens. List editing (Return, Tab, Backspace, renumbering) is written by
  hand; TextKit has none built in.
- **Paste and drop** are coerced to the v1 subset, or to plain text. Fonts, colours,
  images and tables from other apps never reach the model.
- iOS smart quotes and dashes are configured to match the web's `SmartTypography`
  setting, or turned off.
- The title is a separate plain-text field, sanitized as on the web.
- **Fidelity gate.** On open, parse and re-serialize. If the result differs from the
  stored HTML, or the note uses anything outside the v1 subset, it opens read-only with
  "Edit this note on the web". It is never saved from iOS. This is the same rule as a
  locked note: never save over content you could not read whole.
- First days are a spike: lists, headings and hard breaks in TextKit 2, with the round
  trip against a real `getHTML()` corpus. Record the result in the PR. If it fails,
  stop and record a decision before going further.

**Done when** a corpus of notes exported from the web round-trips with no diff (notes
inside the subset open editable, the rest open read-only), including nested marks,
entities, empty paragraphs and empty notes; and an edit made on the phone opens
unchanged in the web editor.

**Test where it should not fire:** a note with a task list, code block, link, highlight
or nested list opens read-only and is never written back; unknown tags, attributes or
`javascript:` links do the same; pasted rich text never adds a mark outside the subset;
a failed save keeps the text on screen with Retry and Copy; an empty editor never
overwrites a note that had content (a new, empty note may save as empty).

### 168 · Offline store and sync engine · weeks (2 to 3)

A port of `src/services/syncEngine.ts` to GRDB. Each rule below gets a test named
after its web counterpart.

**Queue and batches**

- Writes go to the local store and a queue first; the queue survives app kill.
- A batch ends when an entry crosses between entities and noteTag links, **and** when
  the same `entityType:entityId` appears again. Up to 6 batches run at once
  (`SYNC_BATCH_CONCURRENCY_LIMIT`).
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
- Updates filter on `updated_at` equal to the server's **raw** timestamp string.
  Parsing it to a `Date` drops Postgres microseconds and breaks the comparison.
- A zero-row update re-reads the server row and handles four cases: RLS hid the
  returned row (retry, never reinsert); the content changed (conflict); only metadata
  changed (`pinned`, `deleted_at`, `display_updated_at`; merge once and retry); the
  row is gone (rebuild from the local encrypted record).
- A rebuild re-queues the note's tag links, which the server's cascade deleted, and
  clears queued creates for that note (`settleRebuiltNote`).
- No conflict is raised when the content hashes match.

**Pulls**

- `fullSync` runs pull then push under one lock. `pauseSync` and `resumeSync` stop it
  during key changes.
- Notes and tags pull independently. The pull cursor comes from synced rows only, and
  falls back to a full pull when a confirmed content hash is missing.
- Every pull scans all note ids and all tag ids, paginated, and deletes local synced
  rows the server no longer has. **If any page fails, nothing is deleted.**
- `reconcileNoteTags` runs a full paginated scan on every pull.
- Plaintext server or local rows fail the read closed.
- `display_updated_at` is tracked apart from the server's `updated_at`. Server
  timestamps win on UPDATE; INSERT keeps the client's.
- "Synced" only after a server-confirmed content hash.

**Echoes, conflicts and lifecycle**

- `pendingMutations` suppresses realtime echoes of the app's own writes for 2 seconds
  after each write.
- Conflict previews decrypt both versions; the unchosen one is saved as a copy before
  resolving.
- Startup hydration merges and never clears queued work.
- Sign-out clears sync state (`clearSyncState`).
- iOS suspends a backgrounded app within seconds. A flush in progress runs inside
  `beginBackgroundTask`. On return to the foreground, Realtime resubscribes and a
  `fullSync` runs.
- The database directory is excluded from iCloud backup and uses
  `completeUntilFirstUserAuthentication` file protection.

**Done when** a note edited offline on the phone syncs on reconnect and appears on the
web; the same note edited on both sides offline produces a conflict with both versions
kept; the four web sync test files have Swift counterparts that pass.

**Test where it should not fire:** a realtime event for the app's own write does not
re-apply; a pull while the queue holds a write does not overwrite it; a locked note is
never queued for upload; a failed membership page deletes nothing; two writes to the
same note in one queue never run in the same batch.

### 169 · Accounts and sign-in · about 1 week

- Google and GitHub through `ASWebAuthenticationSession` with PKCE. Register
  `com.yidhan.app` in `CFBundleURLTypes`, and add `com.yidhan.app://auth-callback` to
  Supabase's Redirect URLs by hand before the build that needs it.
- **Sign in with Apple**, native, through Supabase `signInWithIdToken`. Setup: an Apple
  Services ID and `.p8` key, the client secret JWT in Supabase (it expires every six
  months; put the renewal in the release checklist), and Apple's private email relay
  configured for the auth sender, so codes reach `@privaterelay.appleid.com` addresses.
- The web gets a Sign in with Apple button too, or Apple-only accounts cannot use the
  web.
- New account setup on the phone: passphrase, recovery kit, vault (`buildNewVault`).
- Account deletion with the same re-auth rules. Apple accounts re-auth by email code
  through the relay. The server revokes the Apple token on deletion, as Apple
  requires. Revocation needs Apple's refresh token. If Supabase does not keep it (check
  this first; the review said it does not), the app sends it to an Edge Function at
  sign-in, which stores it server-side.

**Done when** each sign-in method works on a device against production, an account
created on the phone unlocks on the web, and deleting an Apple account revokes its
token.

**Test where it should not fire:** a callback URL that is not the auth callback, or
carries an error, changes nothing; a callback while the vault is locked unlocks
nothing.

### 172 · v1 features · weeks (1 to 1.5)

- Tags, pin, delete, search. The search index is in memory only, never persisted.
- Letters: create, copy the link, revoke. The base URL is a build setting, so the
  custom domain (#157) needs no code change. Letters open on the web.
- Export through the share sheet, in the formats in `docs/reference/`. The web must
  import an iOS export.
- Settings: theme, text size, auto-lock.

**Done when** each bullet works on a device against production, and the web imports an
export made on the phone.

### 106 · Face ID unlock · days (1 to 2)

Moved from `docs/roadmap.md`.

- `K` stored in the Keychain behind `.biometryCurrentSet`, with
  `kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly`, keyed by user id.
- `NSFaceIDUsageDescription` in `Info.plist`.
- After Face ID returns `K`, the key check runs before anything unlocks.
- Keychain items survive an uninstall. On the first launch after an install (a flag in
  `UserDefaults`, which an uninstall clears), delete them.
- A failed or changed biometric falls back to the passphrase. Manual lock and sign-out
  delete the item.

**Done when** a cold start unlocks with Face ID; adding a new face forces the
passphrase; a reinstall asks for the passphrase.

**Test where it should not fire:** a stale key after a passphrase change on the web
fails the key check and unlocks nothing.

### 105 · App Store · days of work (2 to 4), then Apple's review

- `PrivacyInfo.xcprivacy` with the required-reason APIs declared (`UserDefaults`, file
  timestamps), and third-party SDKs pinned to versions that ship their own manifests.
- App Store privacy labels, checked against `docs/reference/outbound-data.md`.
- Export compliance: the app uses its own encryption, so
  `ITSAppUsesNonExemptEncryption` is `YES` unless an exemption applies. Settle the
  classification during 164, so the first external TestFlight is not blocked
  (open question 1).
- A review account with a passphrase in the review notes.
- A device checklist for iOS, like #81's: two iPhone sizes, light and dark, offline,
  Face ID, backgrounding mid-sync, every failure scenario above.

**Done when** the app is live on the App Store and the checklist is recorded.

## Out of scope for v1

- The full editor schema: task lists, code, quotes, links, alignment, highlight (#171).
- iPad and landscape layouts (#138). v1 runs on iPad as an iPhone app.
- Widget, share extension, Siri Shortcuts (#137).
- Passkey unlock.
- Opening letter links in the app.
- Mac Catalyst.

## Risks

| Risk | What we'd see | Mitigation |
|---|---|---|
| Crypto mismatch | Notes from one client will not open on the other, or content hashes never match and every edit looks like a conflict | Golden vectors both ways in CI before any write path exists |
| Editor loses formatting | A note edited on iOS changes on the web | Fidelity gate: anything outside the v1 subset, or that does not round-trip, opens read-only |
| Too many notes open read-only | The phone feels like a viewer for heavy formatters | During 166, run the fidelity gate over your own notes on the phone and count how many fall outside the subset. Nothing is sent anywhere. That count sets when #171 starts |
| Sync divergence | Lost or duplicated writes | Port each web sync test; read-only TestFlight until 168 passes |
| Two clients drift | A web change breaks iOS silently | Vectors and the HTML corpus run in CI on every PR that touches `src/lib` or the editor |
| Launch slips | Public launch waits on iOS work | The launch plan keeps priority; iOS takes the time around it |
| Learning curve | Slow early milestones | 164 and 166 are small and end on your phone |
| App Review | Rejection | Sign in with Apple, token revocation and the Face ID usage text are in the plan; account deletion already exists |
| Plaintext on disk | Note text in the App Switcher snapshot or an iCloud backup | Privacy screen (166); database excluded from backup with file protection (168) |
| Estimate slips | Swift and UIKit run slower than the React work did | The ranges assume that; 169 and 172 are split so either can move |

## Open questions

1. **Export compliance.** Which classification applies, and what does Apple ask for?
   The review also raised a separate French encryption declaration; that claim is
   unverified. Answer both during 164.
2. **Sentry on iOS.** Include it in v1, or ship without crash reporting at first? If
   included, its privacy manifest and the scrubber land with it.
3. **Android.** The Capacitor app stays. Its origin issue (share links and OAuth
   redirects built from `https://localhost`) is roadmap item 170.

## When this ships

- `PRODUCT.md` Platform: done in the commit that made this plan ACTIVE.
- `CLAUDE.md`: when 165 lands, add the rule that crypto, vault, note schema and sync
  changes land in both clients, with the vectors.
- `docs/progress.md` and `src/data/changelog.ts`: one entry per milestone that ships.
- `README.md`: the iOS (Native) row gets the App Store link.
- This plan flips to COMPLETE and moves to `docs/archive/`.
