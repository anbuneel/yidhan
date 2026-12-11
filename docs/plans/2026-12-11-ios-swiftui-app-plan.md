Status: ACTIVE
Last verified: 2026-12-11

# iOS app in SwiftUI

Build Yidhan for iPhone as a native SwiftUI app that reads and writes the same
encrypted notes as the web app. This replaces
`2026-12-10-ios-native-app-plan.md`, which proposed a Capacitor wrapper and flipped to
SUPERSEDED in the same commit. It runs beside the public launch plan; the cap on ACTIVE
plans is two while both are open (`DECISIONS.md`, 2026-12-11).

A visual summary of this plan is published as a page in the app's design system. The
lists below are the same lists.

## The ask

1. Ship an empty app to your own phone through TestFlight first (164). It teaches
   signing and the release pipeline before any real code depends on them.
2. Build the crypto core and prove it matches the web app byte for byte (165). Nothing
   else starts until it does.
3. Ship a read-only app to yourself in the second week (166) and use it daily. Then
   the editor (167), the sync engine (168), the rest of v1 (169), Face ID (106), and
   the App Store (105).

Effort is **days** (under a week), **weeks** (one to three), or **a month or more**,
as in `docs/roadmap.md`; each milestone also carries a range. The whole plan is about
**six to ten weeks**, at the pace this repo ships with Claude writing most of the code
(74 commits in the month to 2026-12-10). The editor is most of the uncertainty: its
first-week spike sets which end of the range holds. Apple's review time is on top.

| Item | Range |
|---|---|
| 164 First TestFlight | 1 to 2 days |
| 165 Crypto core | 2 to 4 days |
| 166 Read-only app | 3 to 5 days |
| 167 Native editor, v1 subset | 1 to 2 weeks |
| 168 Offline store and sync | 1 to 2 weeks |
| 169 v1 parity | 1 to 2 weeks |
| 106 Face ID | 1 to 2 days |
| 105 App Store | 1 to 2 weeks, mostly Apple's review |

## What "native" means here

- **SwiftUI for every screen**, UIKit only where SwiftUI cannot do the job (the rich
  text view). No web view anywhere in the app.
- **The same data.** Notes, tags, vaults, letters and backups written by iOS open on the
  web, and the reverse. One account, one database, one encryption format.
- **The same design language.** Newsreader, the theme tokens, the leaf corner, sentence
  case (`DESIGN.md`). iOS navigation and gestures, but not iOS default styling.
- **Two clients from now on.** Every change to the encryption format, vault metadata,
  note HTML schema or sync rules has to land in both. This is the main cost of the
  choice; see `DECISIONS.md`.

## Architecture

| Part | Choice | Why |
|---|---|---|
| Minimum iOS | 17 | Observation framework and a mature TextKit 2 |
| Repo layout | `ios/` in this repo: `YidhanCore` (Swift package) and the `Yidhan` app | Golden vectors, docs and CI stay next to the web code they must match |
| `YidhanCore` | Crypto, models, note HTML schema, sync engine | Runs under `swift test` on macOS, no simulator needed |
| Backend | `supabase-swift` (auth, PostgREST, Realtime) | Official client; same RLS and RPCs |
| Argon2id | libsodium `crypto_pwhash`, `ALG_ARGON2ID13` | Matches the web parameters: 16-byte salt, t = 3, m = 64 MiB, p = 1 |
| AES-GCM, HMAC | CryptoKit | Platform code, no dependency |
| Local store | SQLite through GRDB | Explicit schema and migrations for the sync queue. SwiftData rejected: migrations and queries are too opaque for a queue that must not lose work |
| HTML parsing | SwiftSoup | Parses Tiptap HTML into the schema model |
| Errors | `sentry-cocoa` with a scrubber that drops encrypted fields | Same rule as the web |
| Colours | `Theme.generated.swift` written from `src/themes/` by `npm run theme:generate` | "Never hardcode colours" holds on iOS too |
| Fonts | Newsreader and Courier Prime bundled as OTF, licences in the bundle | Self-hosted, as on the web |

## The encryption contract

The Swift code must reproduce `src/lib/encryption.ts`, `vaultKey.ts`,
`vaultMetadata.ts`, `recoveryKey.ts` and `recoveryKeyFormat.ts` exactly:

- Legacy derivation: Argon2id over the passphrase and a 16-byte salt, 64 bytes out.
  The first 32 bytes are the AES-256-GCM key, the last 32 the HMAC-SHA-256 key.
- Vault: a 32-byte KEK from Argon2id over a 16-byte `kekSalt`; `K` wrapped with
  AES-256-GCM, AAD `vault:<userId>:<wrapVersion>`. The recovery wrap is a second wrap
  of the same `K`.
- Notes: title and content as one JSON blob, AES-256-GCM, 12-byte random IV, AAD
  `<noteId>:<userId>`.
- Content hash: HMAC-SHA-256 over `JSON.stringify({ title, content })`. **Swift's
  `JSONEncoder` does not produce the same bytes**: it escapes `/` by default and does
  not promise key order. Write the two-key JSON by hand and test it against the web
  output with slashes, quotes, emoji, line breaks and non-Latin text.
- Key checks: both versions (`encryption_key_check` and `vault.keyCheck`).
- Letters: per-share 32-byte key, AAD `share:<token>:v1`, key in the URL fragment.
- Recovery key: 32 bytes, RFC 4648 base32, groups of four.

**Golden vectors, both ways.** `scripts/crypto-vectors.mjs` runs the web code with
fixed salts and IVs and writes `ios/YidhanCore/Tests/Fixtures/web-vectors.json`.
Swift tests decrypt and re-derive every vector. Swift writes `swift-vectors.json`;
a Vitest test decrypts those with the web code. CI runs both.

## Milestones

Numbers 164 to 169 are new ledger items. 105 and 106 move here from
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

### 165 · Crypto core · days (2 to 4)

- Everything in **The encryption contract**, in `YidhanCore`, with no UI.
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

### 166 · Read-only app · days (3 to 5)

- Email and password sign-in.
- Unlock with passphrase or recovery key, against the real vault.
- Pull notes and tags, decrypt in memory, show the library and a read view.
- Locked notes render as locked cards.
- TestFlight to yourself, in the second week. You can read your real notes on your phone.

**Done when** a note written on the web appears, readable, on the phone, and the
app cannot write anything: no code path calls an insert, update or delete.

**Test where it should not fire:** a manual lock and a sign-out clear keys from memory;
a backgrounded app past the auto-lock time shows the unlock screen.

### 167 · Native editor, v1 subset · weeks (1 to 2)

The riskiest item. Notes are stored as Tiptap HTML. The editor must load that HTML,
edit it, and save HTML the web editor reads back unchanged.

- **v1 edits a subset of the web schema:** paragraphs, headings 1 to 3, bullet and
  ordered lists, bold and italic. These cover most notes and map cleanly onto
  attributed text.
- Everything else the web editor writes (`RichTextEditor.tsx`: underline, strike,
  inline code, code blocks, blockquotes, links, horizontal rules, text alignment,
  highlight, nested task lists) is roadmap item 171. Until then, a note that uses any
  of it opens read-only.
- A schema model in `YidhanCore`: HTML → model → HTML, matching Tiptap's `getHTML()`
  output for the same document.
- A `UITextView` on TextKit 2, wrapped for SwiftUI, rendering the model with the
  design tokens.
- **Fidelity gate.** On open, parse and re-serialize. If the result differs from the
  stored HTML, or the note uses a node or mark outside the v1 subset, it opens
  read-only with "Edit this note on the web". It is never saved from iOS. This is the
  same rule as a locked note: never save over content you could not read whole.
- First days are a spike: lists and headings in TextKit 2, with the round trip. Record
  the result in the PR. If it fails, stop and record a decision before going further.

**Done when** a corpus of notes exported from the web round-trips with no diff (notes
inside the subset open editable, the rest open read-only), and an edit made on the
phone opens unchanged in the web editor.

**Test where it should not fire:** a note with a task list, code block, link or
highlight opens read-only and is never written back; unknown tags, attributes or
`javascript:` links do the same; a failed save keeps the text on screen with Retry and
Copy; an empty editor state is never saved over a note.

### 168 · Offline store and sync engine · weeks (1 to 2)

A port of `src/services/syncEngine.ts` to GRDB. These rules come across unchanged,
each with a test named after its web counterpart:

- Writes go to the local store and a queue first; the queue survives app kill.
- noteTag entries force batch barriers.
- A zero-row note update rebuilds the row from the local encrypted record.
- Stale entries (over 24 h, 3 or more retries, non-create) auto-block.
- Conflict previews decrypt both versions; the unchosen one is saved as a copy before
  resolving.
- Startup hydration merges and never clears queued work.
- A `pendingMutations` set suppresses realtime echoes of the app's own writes.
- `reconcileNoteTags` runs a full paginated scan on every pull.
- Server timestamps win on UPDATE; INSERT keeps the client's.
- "Synced" only after a server-confirmed content hash.

**Done when** a note edited offline on the phone syncs on reconnect and appears on the
web; the same note edited on both sides offline produces a conflict with both versions
kept; the four web sync test files have Swift counterparts that pass.

**Test where it should not fire:** a realtime event for the app's own write does not
re-apply; a pull while the queue holds a write does not overwrite it; a locked note is
never queued for upload.

### 169 · v1 parity · weeks (1 to 2)

- Sign-in: Google and GitHub through `ASWebAuthenticationSession` with PKCE, callback
  `com.yidhan.app://auth-callback`; **Sign in with Apple**, native, through Supabase.
  The web app gets a Sign in with Apple button too, or Apple-only accounts cannot use
  the web.
- New account setup on the phone: passphrase, recovery kit, vault creation.
- Tags, pin, delete, search (in-memory index only, never persisted).
- Letters: create, copy the link (`https://yidhan.vercel.app/s/…`, or the custom domain
  once #157 lands), revoke. Letters open on the web.
- Export through the share sheet, in the formats in `docs/reference/`. The web must
  import an iOS export.
- Settings: theme, text size, auto-lock.
- Account deletion with the same re-auth rules. For Sign in with Apple accounts, the
  server also revokes the Apple token (Apple requires it).

**Done when** each bullet works on a device against production, and the web imports an
export made on the phone.

### 106 · Face ID unlock · days (1 to 2)

Moved from `docs/roadmap.md`. `K` stored in the Keychain behind
`.biometryCurrentSet`, this device only. A failed or changed biometric falls back to
the passphrase. Manual lock and sign-out delete it.

**Done when** a cold start unlocks with Face ID, and adding a new face in Settings
forces the passphrase.

### 105 · App Store · weeks (1 to 2, mostly waiting)

- `PrivacyInfo.xcprivacy` and App Store privacy labels, checked against
  `docs/reference/outbound-data.md`.
- Export compliance: the app uses encryption beyond HTTPS. Answer Apple's questions
  and file whatever they require before the first external TestFlight.
- A review account with a passphrase in the review notes.
- A device checklist for iOS, like #81's: two iPhone sizes, light and dark, offline,
  Face ID, every failure scenario above.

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
| App Review | Rejection | Sign in with Apple and token revocation are in 169; account deletion already exists |

## Open questions

1. **Export compliance.** Which filing does Apple want for this encryption? Answer
   before the first external TestFlight.
2. **Sentry on iOS.** Include it in v1, or ship without crash reporting at first?
3. **Android.** The Capacitor app stays. Its origin issue (share links and OAuth
   redirects built from `https://localhost`) is roadmap item 170.

## When this ships

- `PRODUCT.md` Platform: done in the commit that made this plan ACTIVE.
- `CLAUDE.md`: when 165 lands, add the rule that crypto, vault, note schema and sync
  changes land in both clients, with the vectors.
- `docs/progress.md` and `src/data/changelog.ts`: one entry per milestone that ships.
- `README.md`: the iOS (Native) row gets the App Store link.
- This plan flips to COMPLETE and moves to `docs/archive/`.
