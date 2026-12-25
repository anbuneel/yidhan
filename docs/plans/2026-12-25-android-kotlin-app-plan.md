Status: PROPOSAL
Last verified: 2026-12-25

# Android app in Kotlin

Build Yidhan for Android as a native Kotlin app that reads and writes the same
encrypted notes as the web and iPhone apps. It is modelled on
`2026-12-11-ios-swiftui-app-plan.md` (the iOS plan) and would replace the Capacitor
wrapper in `android/`.

Nothing here is decided. The owner asked for this proposal on 2026-12-25, after a
review of the Capacitor app found it unfit to hand out (see **Why not the Capacitor
app**). Going ACTIVE needs a `DECISIONS.md` entry, a free ACTIVE slot (all three are
taken on 2026-12-25), and the answers under **Open questions**.

Milestones carry provisional ids, K1 to K11. They take ledger numbers from
`docs/roadmap.md` when the plan goes ACTIVE, so two sessions cannot claim the same
number meanwhile.

## The ask

1. Decide the three things that gate the start: when it starts, whether the Capacitor
   app is retired, and how a build reaches a real phone (open questions 1 to 3).
2. Lift the encryption contract out of the iOS plan into a document neither client
   owns (K0). The iOS plan will be archived when it ships, and the archive is not
   authoritative.
3. Build the crypto core and prove it against the web and Swift vectors (K2). Nothing
   else starts until it does.
4. Then the read-only app (K3), the editor (K4), the sync engine (K5), accounts (K6),
   the rest of v1 (K7 to K9), biometric unlock (K10), and the Play Store (K11).

Effort is **days** (under a week), **weeks** (one to three), or **a month or more**,
as in `docs/roadmap.md`.

| Item | iOS twin | Range |
|---|---|---|
| K0 Contract document and decisions | — | 1 to 2 days |
| K1 Toolchain and first install | 164 | 1 to 2 days |
| K2 Crypto core | 165 | 3 to 5 days |
| K3 Read-only app | 166 | 1 to 2 weeks |
| K4 Native editor, v1 subset | 167 | 2 to 3.5 weeks |
| K5 Offline store and sync | 168 | 1.5 to 3 weeks |
| K6 Accounts and sign-in | 169 | 1.5 to 2.5 weeks |
| K7 v1 features | 172 | 1 to 2 weeks |
| K8 The rest of the editor schema | 178, 171 | 2 to 3 weeks |
| K9 Backups and other export formats | 173 | 1 week |
| K10 Biometric unlock | 106 | 2 to 4 days |
| K11 Play Store | 105 | 2 to 4 days of work, then Google's 14-day closed test |

The whole plan is about **10 to 15 weeks** on the iOS plan's scale. Two things should
make it faster than iOS was estimated to be:

- The contract, the vectors, the HTML corpus and the sync rules are written down and
  have been ported once. Android ports from two references, the web code and the
  Swift code.
- `docs/progress.md` shows most iOS build sessions landing between 2026-12-13 and
  2026-12-20, well inside the iOS plan's estimate. Device checks and the App Store
  are still owed there, so that pace measures code landed, not an app in users' hands.

One thing makes it slower: the owner has no Android phone (open question 3). Treat K4
and K5 as provisional until the editor spike and the first two-device sync test.

## Why not the Capacitor app

The review of 2026-12-25 read `android/` and every native branch in `src/`. It did not
run the app: there was no Android SDK in the session and no phone.

- Letter links are built from the page origin, `https://localhost` in the WebView
  (`ShareModal.tsx`). So are the OAuth and password reset redirects
  (`AuthContext.tsx`). This is roadmap item 170.
- `android:allowBackup="true"`. Android's backup can copy the WebView's storage,
  which holds the key when "Remember this browser" is on.
- No Content-Security-Policy applies in the app. The policy lives in `vercel.json`.
- Export, backups and the recovery key kit save through a blob download, which a
  WebView ignores without a native handler. Unverified on a device.
- No biometric unlock, no privacy screen in the app switcher, no print, no back
  button handling, no release signing, no CI job.
- An installed APK bundles the web build and does not update on deploy. A migration
  such as #136 breaks it.

Fixing these is three to five weeks and still leaves a web UI in a WebView. The
alternatives are in **Open questions**, item 2.

## What "native" means here

- **Jetpack Compose for every screen**, the classic `View` system only where Compose
  cannot do the job (the rich text editor). No WebView anywhere in the app.
- **The same data.** Notes, tags, vaults, letters and backups written by Android open
  on the web and on iOS, and the reverse. One account, one database, one encryption
  format.
- **The same design language.** Piazzolla, Commissioner, Courier Prime, the theme
  tokens, the leaf corner, sentence case (`DESIGN.md`). Android navigation and
  gestures (system back, predictive back, edge-to-edge), but not Material's default
  look. `PRODUCT.md` already says the Android app does not follow Material
  conventions.
- **Plaintext stays off disk.** The local database holds ciphertext for notes. Tags,
  ids and timestamps are plaintext there, as on the web and iOS. The app is excluded
  from Android backup and device transfer, and every window sets `FLAG_SECURE`, which
  covers the app switcher and screenshots.
- **Three clients from then on.** Every change to the encryption format, vault
  metadata, note HTML schema, database schema or sync rules has to land in all three.
  This is the main cost; see **Cost accepted**.

## Web behaviours to match

The iOS plan's section of the same name lists the behaviours the web settled on
2026-12-12: the caret opens in the body, an untitled note shows its first line as its
title, delete is not a standing button, and the rest. Android follows that list. Where
iOS has since changed a behaviour, the iOS code and `docs/ui-layout.md` win over the
list. K0 moves the list into the contract document.

## Architecture

| Part | Choice | Why |
|---|---|---|
| Minimum Android | 9 (API 28), provisional | `BiometricPrompt`, StrongBox where the device has it, and file-based encryption on by default from Android 10. The Capacitor project's minimum is 7 (API 24). Check Google's current distribution numbers before fixing it |
| Language and UI | Kotlin, Jetpack Compose | The platform's current stack |
| Repo layout | `android/` in this repo: `core` (a plain Kotlin/JVM module), `store`, `supabase`, and the `app` | Mirrors `YidhanCore`, `YidhanStore`, `YidhanSupabase`. Vectors, docs and CI stay next to the web code they must match |
| `core` | Crypto, models, note HTML schema, sync engine. No Android imports | Runs under `./gradlew :core:test` on a Linux runner. No emulator, and no macOS minutes |
| Backend | `supabase-kt` (auth, PostgREST, Realtime), behind interfaces in `core` | It is community-maintained, not an official client. The interfaces let Ktor calls replace it if it falls behind; see **Risks** |
| Argon2id | Decided by a spike in K2: Bouncy Castle (pure JVM) or a native library (libsodium, or the reference C code through JNI) | Parameters as the web: 16-byte salt, t = 3, m = 64 MiB, p = 1, version 0x13. A pure-JVM Argon2 at 64 MiB may be too slow on an old phone; the spike measures it. The JVM tests need an implementation that runs without a device either way |
| AES-GCM, HMAC, SHA-256 | `javax.crypto` and `java.security` | Platform code, no dependency |
| Local store | SQLite through SQLDelight | Explicit SQL and migrations for a sync queue that must not lose work, and a JVM driver so the store tests run without a device. The iOS plan chose GRDB over SwiftData for the same reason. Room is the fallback |
| HTML parsing | jsoup | SwiftSoup, used on iOS, is a port of it |
| Editor | `EditText` with `Spannable`, hosted in Compose through `AndroidView`; decided by the spike in K4 | Compose text fields have no paragraph-level editing model for lists and quotes. This is the Android twin of the iOS choice of UIKit for the text view |
| Biometrics | `androidx.biometric` with a Keystore key | K10 |
| OAuth | Custom Tabs with PKCE, returning through a deep link | Google refuses sign-in inside a WebView. Same shape as iOS |
| Background flush | WorkManager | The twin of the iOS background task |
| Errors | `sentry-android` with a scrubber that drops encrypted fields and titles | Same rule as the web |
| Colours | `Theme.generated.kt`, written from `src/themes/` by a script beside `scripts/theme-swift.ts` | "Never hardcode colours" holds on Android too |
| Fonts | The iOS font files, in `res/font`, with their licences in the APK | Self-hosted, as everywhere |

**Rejected**

- **Kotlin Multiplatform, sharing `core` with iOS.** `YidhanCore` exists in Swift and
  passes its vectors. Replacing it is a rewrite of working crypto and sync code for
  no user gain.
- **Keeping Capacitor and adding native plugins.** See above.
- **A Trusted Web Activity as the long-term app.** It is the cheap route to a Play
  listing and stays an option (open question 2), but it has no Keystore-backed unlock
  and is the web UI.

## The encryption contract

The contract is the iOS plan's section of this name, plus its **Before any write**,
**Queue and batches**, **Writes** and **Pulls** rules under milestone 168. K0 moves
them to a document under `docs/reference/` that all three clients cite. This plan does
not restate them.

What follows is only what differs in Kotlin: places where a plausible Kotlin or JVM
default produces data the web cannot read, or loses access to data it could read.
Each gets a vector or a test in K2.

**Wire format**

- `Cipher.doFinal` in GCM mode returns `ciphertext || 16-byte tag`, which is the
  stored form. This is the opposite of the CryptoKit pitfall: do not split or
  reorder. Use `GCMParameterSpec(128, iv)` with a fresh 12-byte IV from
  `SecureRandom`, stored in its own field.
- `android.util.Base64` wraps lines at 76 characters by default. Use
  `java.util.Base64` in `core`, standard alphabet with padding, and the URL-safe
  encoder without padding for share tokens and the share key.
- `java.util.UUID.toString()` is lowercase, but ids also arrive as strings from the
  server, files and deep links. Lowercase every id before it enters an AAD. Tests
  include mixed-case input.
- A passphrase is its UTF-8 bytes as typed: no `trim`, no `Normalizer`. The JVM
  encodes an unpaired surrogate as `?`, where the browser's `TextEncoder` writes
  U+FFFD. Check what the web vectors say about that input and match it with an
  explicit encoder.
- `String.length` counts UTF-16 code units, which is what the passphrase policy
  counts. Do not switch to code points.

**Metadata and JSON**

- A metadata write merges into the raw JSON object it read. Decoding into a data
  class and encoding it back drops unknown fields, and `ignoreUnknownKeys` hides the
  loss. A test fails when an unknown `vault` field does not survive a write.
- The note payload and anything that feeds the content hash are byte-exact. Key
  order, escaping of `/` and of non-ASCII text, and number formatting in
  `kotlinx.serialization` are checked by vectors, not assumed.
- The vault's location follows roadmap item #136. If the vault table has landed when
  K2 starts, Android reads and writes the table only.

**Time**

- The server's `updated_at` is compared as the server wrote it. Postgres timestamps
  carry microseconds, and `java.time.Instant` reformats on output. Keep the raw
  string beside any parsed value, as the Swift `ServerStamp` type does, and port its
  comparison rules.

**Key memory**

- Keys and the passphrase live in `ByteArray` and `CharArray`, zeroed on lock,
  sign-out and auto-lock. A `String` cannot be zeroed, and a Compose text field holds
  one, so this is best effort at the field; the plan says so and does not claim more.
- `SecretKeySpec` copies the key bytes. Build it at the point of use and let it go.

**Three-way vectors**

- `scripts/crypto-vectors.mjs` gains a Kotlin output file beside the web and Swift
  ones. Kotlin decrypts every web and Swift vector; the web and Swift each decrypt
  every Kotlin vector.
- The same holds for the note HTML corpus, the backup files, the letter rows, the
  stored rows and the Markdown export fixtures in `ios/YidhanCore/Tests/Fixtures/`.
  K0 moves the shared fixtures to a path that is not under `ios/`.

**CI scope.** A new `android.yml`, path-filtered like `ios.yml`, on `android/**` and
the same web paths the contract depends on. `ios.yml` gains the Kotlin vector file and
`android.yml` the Swift one, so a change in any client runs the other two.

## How the work runs

The iOS plan's rules hold: sessions that stay in one area, an orchestrator session
that builds nothing, the three routes, bot review on every PR, and one push per
finished piece of work. Only the differences are listed here.

**Where a session can build.** A cloud session can build and test `core` and `store`:
they need only Gradle and Maven. The `app` module needs the Android SDK, which the
cloud environment does not have and cannot download under its current network
rules. Either the environment gains the SDK, or `app` sessions rely on CI and on the
owner's machine. K1 settles this and records it in `docs/setup/android-build.md`.

**Routes.**

- **Branch and PR:** `core` crypto and vault procedures, the store and sync engine,
  auth, letters, biometric unlock, CI, anything that changes a vector or the HTML
  corpus, and any change under `src/` or `supabase/`.
- **Direct to `main` after one diff review:** screens, the renderer, editor
  interaction, search, export, settings.
- **Direct to `main`:** docs, the setup guide, copy, test-only changes, the device
  checklist.

**Evidence.** Each session says what its evidence will be before it edits: vectors
for crypto, the named web test and its Swift port for a sync rule, an emulator
screenshot for a screen. A debug gallery and launch-flag self-checks, as on iOS
(`-EditorSelfCheck`, `-SyncSelfCheck`), let an agent check a screen without an
account.

| Item | Sessions | What each session lands |
|---|---|---|
| K0 | 1 | The contract document, the shared fixture path, the `DECISIONS.md` entry |
| K1 | 1 | The Gradle project, the empty app, `android.yml`, the build guide |
| K2 | 3 | (1) Wire format, keys, key checks, note encryption and hash, the Argon2id spike. (2) Vault procedures over a metadata store: unlock with the legacy fallback, setup, re-wrap, recovery key text, passphrase policy. (3) Letters, the backup envelope, key memory, CI scope |
| K3 | 4 | (1) Sign-in, unlock, lock. (2) Pull, library, locked cards, `FLAG_SECURE`. (3) Renderer: blocks. (4) Renderer: marks, lists, task lists, links |
| K4 | 5 | (1) The editor spike. (2) Schema model, serializer, corpus gate, headless Tiptap gate. (3) The text view: paragraphs, headings, bold, italic. (4) Flat lists, paste, title, failed saves. (5) Notes and queue tables, encrypted autosave, the test-account switch |
| K5 | 5 | (1) Schema guard, queue, batches, retries. (2) Note and tag writes. (3) Pulls, cursors, membership scans. (4) Realtime, conflicts, hydration. (5) Background flush, sign-out, the two-device test |
| K6 | 4 | (1) Recovery-key unlock, migration, key-check upgrade. (2) Google and GitHub. (3) Sign in with Apple through the web flow. (4) Account setup on the phone; deletion request and cancel |
| K7 | 4 | (1) Tags, pin, delete, trash. (2) Search. (3) Letters. (4) Export, share as PDF, print, settings |
| K8 | 5 | (1) Nested lists. (2) Checklists. (3) Marks and links. (4) Quotes, code blocks, rules. (5) Alignment and long list items |
| K9 | 2 | (1) Encrypted `.yidhan` backups. (2) Markdown and account JSON export |
| K10 | 1 | Biometric unlock |
| K11 | 1 | Data safety answers, the device checklist, the listing |

About 36 sessions. The count is an estimate.

**Order.**

- **K0, then K1.** Everything needs the contract document and `android/` to exist.
- **After K1, three at once:** K2-1, the editor spike (K4-1), and the renderer
  (K3-3), which works from stored HTML fixtures and needs no keys.
- **K2 is serial.** K3-1 needs K2-2. K3-2 needs K3-1.
- **K4:** K4-2 needs the spike and the renderer's parser. Sessions 3 and 4 share the
  text view. K4-5 needs K2-3.
- **K5 is serial** and needs K4-5.
- **Beside K5:** K6-1, K6-2, and search and export from K7, which need only K3-2.
- **K8** is serial and can start once K4 is done. **K9** runs beside it.
- **K10** needs K3-1. **K11** is last.

**Steps that need the owner.**

- Getting an Android phone, and every check on it.
- The Play Console account, the signing key, and every upload.
- The two-device test.
- Supabase dashboard settings: the redirect URL for the Android deep link.
- Applying a migration by hand, if one turns out to be needed. None is planned.
- Merging a PR. An agent merges only when asked.

## Milestones

Each milestone's detail is its iOS twin's, read from the iOS plan and the Swift code.
Only the Android differences and the "done when" are given here.

### K0 · Contract document and decisions · days (1 to 2)

- Move the encryption contract, the sync rules and the "web behaviours to match" out
  of the iOS plan into `docs/reference/`, and point the iOS plan at it.
- Move the fixtures all clients share out of `ios/YidhanCore/Tests/Fixtures/`.
- `DECISIONS.md`: the Android app is native Kotlin; the Capacitor wrapper is retired
  or kept (open question 2).
- `CLAUDE.md`: "the contract the web and iOS share" becomes three clients.

**Done when** the iOS tests and `ios.yml` pass against the moved files, and no doc
names the iOS plan as the contract's owner.

### K1 · Toolchain and first install · days (1 to 2)

- `android/` becomes a Gradle project with `core`, `store`, `supabase` and `app`. The
  Capacitor project in it is removed if open question 2 says so.
- An app that shows the Yidhan logo on the theme background. Application id
  `com.yidhan.app`.
- `allowBackup="false"` and data extraction rules that exclude everything.
- `android.yml`: `:core:test`, lint and a debug build on a Linux runner.
- `docs/setup/android-build.md`: the emulator, the owner's phone, and what a cloud
  session can and cannot build.

**Done when** CI is green on a PR that touches `android/`, and the empty app runs on
an emulator and on the owner's phone.

### K2 · Crypto core · days (3 to 5)

- Everything in the contract, in `core`, with no UI.
- The Argon2id spike: unlock time on the oldest supported phone or its emulator
  image, for each candidate library, recorded in the PR.
- The Kotlin vector file and the three-way checks.

**Done when** every web and Swift vector decrypts and re-derives in Kotlin, every
Kotlin vector decrypts on the web and in Swift, and all three run in CI.

**Test where it should not fire:** the iOS plan's list under 165, unchanged, plus:

- Base64 output of more than 76 characters has no line break.
- A metadata write through a data class that drops an unknown field fails a test.
- A passphrase with an unpaired surrogate derives what the web derives.

### K3 · Read-only app · weeks (1 to 2)

- Email and password sign-in, unlock, lock, auto-lock.
- Pull, the library, locked cards, the renderer.
- `FLAG_SECURE` on every window.

**Done when** a note written on the web appears, readable, on the phone, with every
schema element rendered, and the owner has used the app daily for a week.

### K4 · Native editor, v1 subset · weeks (2 to 3.5)

- **The spike first.** `EditText` and spans under real keyboards: Gboard and Samsung
  Keyboard at least. The cases: composing text (the underlined word an IME is still
  editing) across a span boundary, autocorrect replacing a styled word, select all
  then type, a hard break in a list item, undo, and scrolling a long note with the
  keyboard open. The result decides the editor and is recorded in the PR.
- The schema model, serializer and fidelity gate are ports of the Swift ones. A note
  whose HTML does not round-trip byte for byte opens read-only and is never saved.
- The headless Tiptap gate in CI loads Kotlin output, as it loads Swift output.

**Done when** the stored corpus round-trips with no byte diff, notes outside the
subset open read-only, and a note typed on the phone opens unchanged on the web.

**Test where it should not fire:** an IME composition in progress is never serialized
half-finished; a note that fails the gate is not autosaved; a locked note does not
open in the editor.

### K5 · Offline store and sync engine · weeks (1.5 to 3)

- A port of the web engine and its Swift twin, rule for rule, with each web sync test
  and each Swift self-check ported.
- The store schema follows `YidhanStore`, so the stored-row vectors apply.
- Process death is the Android case the others lack: the system can kill the app in
  the background at any time. The queue is durable before a write is acknowledged to
  the editor, and a WorkManager job flushes it.

**Done when** a note edited offline on the phone syncs on reconnect and opens
unchanged on the web and on iOS; the two-device test passes; a conflict stays stored
until the reader settles it.

**Test where it should not fire:** every invariant under "Sync engine" and the three
conflict rules in `CLAUDE.md`, each as a named test. A realtime echo queues nothing.
A process killed mid-push sends nothing twice.

### K6 · Accounts and sign-in · weeks (1.5 to 2.5)

- Recovery-key unlock, which holds the keys back until a new passphrase is saved.
- Google and GitHub through Custom Tabs with PKCE and a deep link. The deep link
  handler ignores every URL it did not ask for.
- Sign in with Apple through the same web flow, so an account made on an iPhone can
  sign in. It waits on the Apple Services ID, as iOS 169-3 does.
- Account setup on the phone, and the deletion request with re-auth.

**Done when** each sign-in method works on a device against production, and an
account made on any client signs in on the other two.

### K7 · v1 features · weeks (1 to 2)

Tags, pin, trash and delete; search with the web's grammar and an in-memory index
that is never persisted; letters; JSON export; share as PDF, print and copy as text
through Android's print framework and share sheet; settings.

**Done when** each works on a device against production, and the web imports an
Android export.

### K8 · The rest of the editor schema · weeks (2 to 3)

Nested lists, checklists, the remaining marks, links, quotes, code blocks, rules,
alignment and multi-paragraph list items, in the order iOS took them (178, then 171).

**Done when** every note in the web corpus opens editable on Android and round-trips
with no byte diff.

### K9 · Backups and other export formats · about a week

Encrypted `.yidhan` backups made and restored on the phone through the Storage Access
Framework; Markdown export and the full account backup.

**Done when** a backup made on the phone restores on the web and on iOS, and the
reverse.

### K10 · Biometric unlock · days (2 to 4)

- Off by default, as on iOS. Turning it on verifies the held key against the key
  check, then wraps `K` under an AES-GCM key in the Android Keystore that needs a
  Class 3 (strong) biometric for each use. The wrap is stored in app-private storage.
  `K` itself never enters the Keystore.
- `setInvalidatedByBiometricEnrollment(true)`: a new fingerprint or face destroys
  the key and forces the passphrase, as adding a face does on iOS.
- Every unlock still verifies the key check, so a passphrase changed on another
  device is caught.
- Lock keeps the wrap; sign-out deletes it (`DECISIONS.md`, 2026-12-15).
- No device credential (PIN) fallback: the fallback is the passphrase.

**Done when** a cold start unlocks with a fingerprint; a new enrollment forces the
passphrase; sign-out leaves nothing in the Keystore.

### K11 · Play Store · days of work (2 to 4), then Google's closed test

- A Play Console account ($25, once). A personal account created since late 2023
  must run a closed test with 12 testers for 14 days before production. Check the
  current rule when the account is made.
- The internal testing track is the TestFlight twin and needs no review.
- The data safety form, and a web URL where an account can be deleted.
- A release checklist beside the iOS one, and the device checklist.
- `README.md` and `PRODUCT.md`: Android is native.

**Done when** the app is live on Google Play and the checklist is recorded.

## Out of scope for v1

- Tablets, foldables and landscape layouts. v1 is a phone layout that scales.
- A home screen widget, a share target ("share text to Yidhan"), app shortcuts.
- Passkey unlock.
- Opening letter links in the app (App Links).
- Wear OS and ChromeOS.
- Distribution outside Google Play.

## Cost accepted

- **Three clients.** A change to the contract lands three times, with three sets of
  vectors. The sketch block (#180), attachments, and any new editor element cost a
  third more than today.
- **One maintainer's time.** This competes with the public launch plan and the iOS
  plan.
- **A platform the owner does not use daily.** The iOS plan leans on the owner using
  the app every day to find bugs. That check is weaker here.

## Risks

| Risk | What we'd see | Mitigation |
|---|---|---|
| Crypto mismatch | Notes from one client will not open on another, or every edit looks like a conflict | Three-way vectors in CI before any write path exists |
| Metadata write loses access | A recovery key or passphrase stops working after a write from Android | Merge into raw JSON, read back; tests in K2 |
| Editor loses formatting | A note edited on Android changes on the web | Byte-level fidelity gate; Kotlin output loaded in headless Tiptap in CI |
| Keyboards differ | Text lost or doubled under one maker's keyboard and not another's | The K4 spike on Gboard and Samsung Keyboard; composing text never serialized |
| Process death | Words typed just before the system killed the app are gone | Durable queue before acknowledging the editor; the iOS issue 353 fix ported |
| Device spread | Works on the owner's phone, fails on another maker's (Keystore and biometric behaviour vary) | Play's pre-launch report and the closed test's 12 real phones; no PIN fallback to reason about |
| `supabase-kt` falls behind | An auth or Realtime change on the server has no client release | Interfaces in `core`; Ktor calls can replace it |
| Argon2id too slow | Unlock takes many seconds on an old phone | The K2 spike picks the library; a native one is the fallback |
| No real phone | Bugs only users find | Open question 3; no public release without the device checklist |
| Three clients drift | A web change breaks Android or iOS silently | Path-filtered CI runs all vectors on the contract's paths |
| Launch slips | Public launch waits on Android work | The launch plan keeps priority |
| Estimate slips | The editor or sync take longer than on iOS | K4 and K5 stay provisional until the spike and the two-device test |

## Open questions

1. **When does it start?** Recommendation: after the public launch and the iOS App
   Store release, and only if Android users ask for more than the installed web app
   gives. Starting now puts three plans in competition for one maintainer.
2. **What happens to the Capacitor app?** Recommendation: retire it in K1. It is
   unshipped and unsafe to hand out, and its `@capacitor/*` packages and
   `Capacitor.isNativePlatform()` branches come out of the web in a follow-up PR.
   Until the native app ships, Android users install the web app from Chrome. If a
   Play listing is wanted sooner, a Trusted Web Activity is days of work and can be
   replaced by this app under the same application id.
3. **How does a build reach a real phone?** The owner has none. The emulator covers
   screens, sync and a simulated fingerprint. It does not cover real keyboards, real
   biometric hardware or performance. Recommendation: buy one used phone before K3
   ends, a Samsung if only one, since its keyboard and biometrics differ most from
   the emulator's.
4. **Minimum Android version.** 9 is proposed. Decide in K1 from current numbers.
5. **Sentry on Android.** In v1 or later, as for iOS.
6. **Where does the Android SDK run for agents?** In the cloud environment, or only
   in CI and on the owner's machine. Decide in K1.

## When this ships

- `PRODUCT.md` Platform: in the commit that makes this plan ACTIVE.
- `CLAUDE.md`: the three-client rule, in K0.
- `docs/roadmap.md`: the milestones take ledger numbers when the plan goes ACTIVE;
  item 170 closes as overtaken if the Capacitor app is retired.
- `docs/progress.md` and `src/data/changelog.ts`: one entry per milestone that ships.
- `README.md`: the Android rows, in K11.
- This plan flips to COMPLETE and moves to `docs/archive/`.
