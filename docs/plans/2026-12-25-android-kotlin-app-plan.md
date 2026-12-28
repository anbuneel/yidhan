Status: ACTIVE
Last verified: 2026-12-27

# Android app in Kotlin

Build Yidhan for Android as a native Kotlin app that reads and writes the same
encrypted notes as the web and iPhone apps. It is modelled on
`2026-12-11-ios-swiftui-app-plan.md` (the iOS plan) and would replace the Capacitor
wrapper in `android/`.

A tracker page mirrors this plan's session table:
https://claude.ai/artifact/CEuEAvPNJsGyLzG1ZDVdxN (private to the owner).

The owner made this plan ACTIVE on 2026-12-25 (`DECISIONS.md`, same date), after a
review of the Capacitor app found it unfit to hand out (see **Why not the Capacitor
app**). Decided that day: the work starts now (D1), the Capacitor app is retired in
K1 (D2), and cloud sessions may download the Android SDK (D6). The cap on ACTIVE
plans is four while this runs.

Milestones keep the ids K0 to K11. They are not `docs/roadmap.md` ledger numbers.

## Where it stands (2026-12-27)

Version 1 is built and on `main`, except Sign in with Apple (K6-3). It is not released, and
only the test account may edit.

What is left, in order:

1. Finish the two-device test (`docs/setup/android-build.md`): part 2 step 4 was retried
   and passed on 2026-12-27. **Left:** part 1 step 6, part 9, part 10 steps 2, 4 and 5,
   and the API 28 run. **Skipped by the owner:** part 3 (accepted gap — no test Supabase
   project, never run against production, covered against a fake server in
   `RetryBlockedShouldNotFireTest`) and part 4 step 4. **Open finding:** a note once said
   "Synced" with words the web did not have — PR #485 does not close it by itself (cause
   not proven, not run on a device); close the finding only after retrying the offline case
   on a build containing #485 during the remaining test parts.
2. The owner decides on editing for real accounts (`EditingPermission.realAccountsMayEdit`).
3. X7, the shared contract, after that test and the open "Synced" finding are settled.
4. The owner runs migration B before other people use Yidhan
   (`supabase/vault_copies_preflight.sql` first). Put off on 2026-12-27: they are the only user,
   and their browser and iPhone already read the vault table.
5. Pre-store cross-platform gates (`2026-11-07-public-launch-plan.md`, "Cross-platform
   launch gates"): land the Android minimum client version gate PR (comparing `versionCode`
   against `min_android_version`, separate send-check keeping local saves and pulls open,
   applying the shared block/allow/skip-silently rules — start only after the owner
   approves and the migration is applied); update `LetterLink.kt`, `AppSettings.kt` and
   `SessionCopy.kt` for the custom domain (#157); run the pre-v1 mixed-version pass against
   the latest and previous released web builds (recording exact versions tested and
   verifying open, edit, save and reopen without formatting loss or silent overwrite; add
   previous released Android rows from release 2).
6. Checks on a real phone (`docs/setup/android-device-checklist.md`; S3 already covers
   unlock timing on the slowest phone — Settings has no passphrase change in v1). Draft #414
   waits for them.
7. Google Play (`docs/setup/android-play-store.md`). Ship the first two releases by hand
   (keep signing keys out of CI while PR agent workflows run).

K6-3 waits for the Apple Services ID.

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
  (`AuthContext.tsx`). This was roadmap item 170.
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

`docs/reference/client-contract.md` lists, under the same heading, the behaviours the
web settled on 2026-12-12: the caret opens in the body, an untitled note shows its first line as its
title, delete is not a standing button, and the rest. Android follows that list. Where
iOS has since changed a behaviour, the iOS code and `docs/ui-layout.md` win over the
list.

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
| Errors | Store-native crash reports only for v1 (Google Play Vitals); no Sentry SDK in v1 (settled 2026-12-27) | Zero SDK overhead and no Data Safety changes for v1 |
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

The contract is `docs/reference/client-contract.md`, which all three clients cite: the
section of this name there, plus its sync rules (**Before any write**, **Queue and
batches**, **Writes** and **Pulls**). This plan does not restate them.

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
  stored rows and the Markdown export fixtures, all in `tests/contract-fixtures/`.

**CI scope.** A new `android.yml`, path-filtered like `ios.yml`, on `android/**` and
the same web paths the contract depends on. `ios.yml` gains the Kotlin vector file and
`android.yml` the Swift one, so a change in any client runs the other two.

## How the work runs

The iOS plan's rules hold: sessions that stay in one area, an orchestrator session
that builds nothing, the three routes, bot review on every PR, and one push per
finished piece of work. Only the differences are listed here. The models, the
orchestrator's steps, the context rules and a brief for every session follow
**Milestones**.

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

The session table is the record of progress. The orchestrator updates the **Status**
column and the tracker page together (see **Orchestration**). Status is one of `todo`,
`running`, `review`, `done`, `blocked`; a merged PR number follows `done`.

| Session | Lands | Model, effort | Route | Builds | Needs | Status |
|---|---|---|---|---|---|---|
| K0-1 | Contract document, shared fixture path | Opus, medium | PR | cloud | — | done, #413 |
| K1-1 | Gradle project, empty app, `android.yml`, build guide | Opus, medium | PR | SDK | — | done, #412 |
| K2-1 | Wire format, keys, key checks, note cipher and hash, Argon2id spike | Opus, high | PR | cloud | K0-1, K1-1 | done, #416 |
| K2-2 | Vault procedures, recovery key text, passphrase policy | Opus, high | PR | cloud | K2-1 | done, #420 |
| K2-3 | Letters, backup envelope, key memory, three-way CI | Opus, high | PR | cloud | K2-2 | done, #423 |
| K2-4 | Fixes from review gate R1 | Opus, high | PR | SDK | K2-3 | done, #437 |
| K3-1 | Sign-in, unlock, lock, auto-lock | Opus, medium | PR | SDK | K2-2 | done, #422 |
| K3-2 | Pull, library, locked cards, `FLAG_SECURE` | Opus, medium | PR | SDK | K3-1 | done, #426 |
| K3-3 | Renderer: parser and blocks | Opus, medium | Direct after review | SDK | K1-1 | done, #415 |
| K3-4 | Renderer: marks, lists, task lists, links | Opus, medium | Direct after review | SDK | K3-3 | done, #418 |
| K4-1 | The editor spike | Opus, high | Draft PR | device | K1-1 | review, draft #414, phone run deferred |
| K4-2 | Schema model, serializer, fidelity gate, headless Tiptap gate | Opus, high | PR | cloud | K3-4 | done, #421 |
| K4-3 | Text view: paragraphs, headings, bold, italic | Opus, medium | PR | SDK | K4-2 | done, #437 |
| K4-4 | Flat lists, paste, title, failed saves | Opus, medium | PR | SDK | K4-3 | done, #443 |
| K4-5 | Notes and queue tables, encrypted autosave, test-account switch | Opus, high | PR | cloud | K2-3, K3-2 | done, #434 |
| K4-6 | The editor in the note screen, over the local store; kept drafts | Opus, high | PR | SDK | K5-3, K4-4 | done, #448 |
| K5-1 | Schema guard, queue, batches, retries | Opus, high | PR | cloud | K4-5 | done, #436 |
| K5-2 | Note and tag writes | Opus, high | PR | cloud | K5-1 | done, #443 |
| K5-3 | Pulls, cursors, membership scans | Opus, high | PR | cloud | K5-2 | done, #445 |
| K5-4 | Realtime, conflicts, startup hydration | Opus, high | PR | cloud | K5-3 | done, #447 |
| K5-5 | Background flush, sign-out, the two-device test | Opus, high | PR | SDK | K5-4, K4-6 | done, #450 |
| K5-6 | Fixes from review gate R2 | Opus, high | PR | SDK | K5-5 | done, #456 |
| K6-1 | Recovery-key unlock, migration, key-check upgrade | Opus, high | PR | SDK | K3-1 | done, #425 |
| K6-2 | Google and GitHub sign-in | Opus, medium | PR | SDK | K3-1 | done, #437 |
| K6-3 | Sign in with Apple through the web flow | Opus, medium | PR | SDK | K6-2 | todo |
| K6-4 | Account setup on the phone; deletion request and cancel | Opus, high | PR | SDK | K6-1 | done, #437 |
| K7-1 | Tags, pin, delete, trash | Opus, medium | Direct after review | SDK | K5-5 | done, #452 |
| K7-2 | Search | Opus, medium | Direct after review | SDK | K3-2 | done, #437 |
| K7-3 | Letters | Opus, high | PR | SDK | K5-5 | done, #453 |
| K7-4 | JSON export, share as PDF, print, settings, the List view | Opus, medium | Direct after review | SDK | K3-2 | done, #437 |
| K8-1 | Nested bullet and numbered lists | Opus, medium | PR | SDK | K4-4 | done, #446 |
| K8-2 | Checklists | Opus, medium | PR | SDK | K8-1 | done, #449 |
| K8-3 | Underline, strikethrough, inline code, highlight, links | Opus, medium | PR | SDK | K8-2 | done, #451 |
| K8-4 | Quotes, code blocks, rules | Opus, medium | PR | SDK | K8-3 | done, #455 |
| K8-5 | Alignment and long list items | Opus, medium | PR | SDK | K8-4 | done, #457 |
| K9-1 | Encrypted `.yidhan` backups | Opus, high | PR | SDK | K5-5, K2-3 | done, #454 |
| K9-2 | Markdown export and the full account backup | Opus, medium | PR | SDK | K7-4 | done, #443 |
| K10-1 | Biometric unlock | Opus, high | PR | device | K3-1 | done, #437 |
| K11-1 | Data safety answers, device checklist, listing | Sonnet, medium | Direct | cloud | K5-6, K6-4, K7-1, K7-3, K10-1 | done, #458 |
| X1 | Web: the pull mark, unencrypted rows, broken characters, deleting a conflict | Opus, high | PR | cloud | — | done, #462 |
| X2 | Web: the vault table (#400) brought up to date, and a damaged recovery wrap | Opus, high | PR | cloud | — | done, #400 |
| X3 | iPhone: six differences | Opus, high | PR | cloud, iOS CI | — | done, #463 |
| X4 | Android: encrypted sign-in tokens, and a question before account deletion | Opus, high | PR | SDK | — | done, #461 |
| X5 | Android: unlock without a connection | Opus, high | PR | SDK | X4 | done, #464 |
| X6 | iPhone: unlock without a connection | Opus, high | PR | cloud, iOS CI | X3, X5, R3 | done, #468 |
| X7 | The shared contract: conflicts, retries, live updates | Opus, medium | PR | cloud | X1, X3, two-device test | todo |
| X8 | Privacy link in the app; the privacy and support pages cover Android | Opus, medium | PR | SDK | X4 | done, #465 |
| X9 | Web: refuse the backup files no app has written | Opus, medium | PR | cloud | X2 | done, #473 |
| X10 | iPhone: the vault table | Opus, high | PR | cloud, iOS CI | X2, X6 | done, #472 |
| X11 | Android: the vault table | Opus, high | PR | SDK | X2, X5 | done, #469, #476 |
| X12 | Database: migration B and its undo script | Opus, high | PR | cloud | X2, X10, X11 | done, #474 |

39 K sessions build the app. The X sessions came later: they bring the three apps in line
(**Briefs X1 to X12**). A session that runs long splits in two (K4-3 becomes K4-3a and K4-3b), and
the table and the tracker gain a row.

**Builds** says where the session can compile and test its work: `cloud` needs only
Gradle and Maven; `SDK` needs the Android SDK (CI, the owner's machine, or the cloud
environment once D6 adds it); `device` needs a real phone for its evidence.

**Order.**

- **K0 and K1 run at the same time.** They touch different files. Everything after
  needs both.
- **After K1, three at once:** K2-1, the editor spike (K4-1), and the renderer
  (K3-3), which works from stored HTML fixtures and needs no keys.
- **K2 is serial.** K3-1 needs K2-2. K3-2 needs K3-1.
- **K4:** K4-2 needs the renderer's parser. It goes ahead on the spike's provisional go
  (#414): the owner deferred the phone run on 2026-12-25. Sessions 3 and 4 share the
  text view. K4-5 needs K2-3.
- **K5 is serial** and needs K4-5.
- **Beside K5:** K6-1, K6-2, and search and export from K7, which need only K3-2.
- **K8** is serial and can start once K4 is done. **K9** runs beside it.
- **K10** needs K3-1. **K11** is last.

**Steps that need the owner.**

- Getting an Android phone, and every check on it. Deferred on 2026-12-25 to before the
  public release, K4-1's 18 keyboard cases included. Sessions do not wait for it.
- The Play Console account, the signing key, and every upload.
- The two-device test.
- Supabase dashboard settings: the redirect URL for the Android deep link.
- Applying a migration by hand, if one turns out to be needed. None is planned.
- Merging: the owner's rule from 2026-12-25 is that a PR in this plan merges once both
  bot reviews are complete, every finding is resolved, and CI is green. The
  orchestrator checks all three and merges (squash). Two exceptions, from 2026-12-26:
  a Vercel check that is red only from its daily limit does not block a PR with no web
  code, and a Fable review stands in for Codex while Codex is at its usage limit. A build session never merges.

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

## Models and effort

This follows what the iOS plan learned, not a benchmark. Opus drove every iOS build
session from 167-2 on, with the Claude and Codex bots reviewing each PR. Fable built
the first crypto sessions and used 63% of a week's allowance in one day. Android has
one more safety net than iOS had: two reference clients and three-way vectors.

| Work | Model | Effort | Why |
|---|---|---|---|
| Crypto, vault, store, sync, the editor's model and gate, biometric unlock, backups, letters | Opus | high | A defect is silent and reaches stored data |
| Screens, renderer, editor interaction, search, export, settings | Opus | medium | Nothing reaches a user until a build is uploaded; a screenshot is the evidence |
| Docs, checklists, the store listing (K11-1) | Sonnet | medium | No code path a user runs |
| The orchestrator | Opus | medium | It reads short reports and diffs; it builds nothing |
| Review gates R1 and R2 | Fable | high | One read by a model that wrote none of it, at the two points where a mistake costs most |

- **R1** ran after K2-3 (2026-12-26: pass with fixes, built as K2-4): a review of the
  whole `core` crypto against the contract and
  the vectors, before any screen holds a key.
- **R2** ran after K5-5 (2026-12-26: pass with fixes, built as K5-6). The two-device test
  waits for K5-6. It was: a review of the store and sync engine against the sync
  invariants in `CLAUDE.md`, before editing turns on for real accounts.
- **R3** ran after X5 (2026-12-26: pass with fixes; the contract points went to X6, the
  two Android fixes to X11): a review of the unlock without a connection and
  of the encrypted sign-in tokens (#461, #464), before the iPhone copies the rules in X6.
- Fable also takes one session when an Opus PR in crypto, sync or auth draws a finding
  a user could hit.
- No session runs at `max` effort. Raise one session to `xhigh` only if its first
  attempt fails its evidence.
- Sub-agents run on the session's model.

## Orchestration

**One orchestrator session.** It runs the plan and builds nothing. For each session
whose **Needs** are all `done`, it:

1. Starts a new cloud session with the launch prompt below, the model and effort from
   the table, and the repository attached. Sessions with nothing between them start
   in one step and run at the same time, within the limits in **Parallel sessions**.
   Sessions that commit direct to `main` run one at a time.
2. Ends its turn. A finished session reports back, and a failed one raises an event.
   It also checks in on a schedule, hourly, as the owner asked on 2026-12-25: it lists
   the child sessions and the open PRs with their CI state, and tells the owner what
   is ready to merge, what is running and what is stuck. A check-in reads no
   transcripts.
3. Reads the report, checks it against the PR's diff and CI, and sets the row's
   **Status** in this file and on the tracker, once per batch of merges.
4. Merges the PR under the owner's rule (see **Steps that need the owner**), and stops
   for the owner where the brief says so.

**Parallel sessions.** Rules from 2026-12-26, after seven finished PRs blocked one
another and the account passed Vercel's limit of 100 deployments a day.

- **Three build sessions at most** at one time. A session counts until its PR is merged
  or closed, so a PR waiting on review or CI holds its place. The parked draft #414 does
  not count.
- **Never two in the same module.** Here a module is one package of a Gradle module, such
  as the editor or the export code in `android/app`. Before starting a session, compare
  its brief with the files of every open PR. If they overlap, wait.
- **Only the orchestrator edits this plan and `docs/progress.md`.** It does so in one
  commit per batch of merges, from the text in each PR's description, and pushes once.
- **More than two PRs ready: combine them** into one PR, and merge that. Close the others
  with a link to it.
- **Vercel deploys `main` only** since #442 (2026-12-26). It reads the setting from the
  branch, so merge `main` into an older branch before pushing to it (#414).

The owner can also run a session by hand: open a new session, pick the model and
effort from the table, and paste the launch prompt.

**Launch prompt.** The same for every session; only the id changes.

```
Build session K2-1 of docs/plans/2026-12-25-android-kotlin-app-plan.md.
Find your brief with: rg -n -A 14 '^#### K2-1 ' on that file. Read the brief, the
sections "Context rules" and "Report", and nothing else in the plan unless the brief
names it. Check the open PRs first. End with the report.
```

K8-1 to K8-5 share one brief, under `#### K8-1`; a K8 session greps for that heading
and builds its own element group.

**Report.** The last message of every build session, 15 lines at most:

```
Session: K2-1
Result: done | partial | blocked
Landed: PR #NNN, or the commit on main
Evidence: what ran and what it showed, with counts
Not done: each item left, and why
Owner steps: what the owner must do, or none
Next: what the following session needs to know that the code does not show
```

**The tracker.** A page that mirrors the session table:
https://claude.ai/artifact/CEuEAvPNJsGyLzG1ZDVdxN (artifact slug
`5b05615e-ff51-4be7-b91b-8e313eb22f3b`, private to the owner). The table in this file
is the record; the tracker is its picture. The orchestrator updates both in the same
step, with the artifact tool's small-edit call:

- A session's state: replace `"id":"K2-1","status":"todo","pr":""` with the new
  status (`running`, `review`, `done`, `blocked`) and the PR number.
- A decision: fill `"answer":""` on its `"id":"D1"` line.
- The date: the `"updated"` line. When the plan goes ACTIVE, the `"planStatus"` line.

The page works out "can start now" and "waiting on you" from that data, so nothing
else is edited. If the two disagree, this file wins and the tracker is corrected.

## Context rules

These add to **Session economy** in `CLAUDE.md`. Each one keeps a session from filling
its context before it has built anything.

1. **One brief, one session.** A session builds its brief and ends. It never goes on
   to the next brief, even with room left.
2. **Read the brief, not the plan.** The launch prompt reads about 15 lines. The
   brief names the contract sections to read; read those by heading.
3. **Port one file at a time.** Read the web file, then its Swift twin, then write
   the Kotlin file and its test, and run that test. Do not load a whole module first.
4. **Never read a large file whole.** `syncEngine.ts` is about 1,900 lines, and
   `SyncEngine.swift`, `NoteEditorController.swift` and the Swift test files are of
   that order. Grep for the symbol, or read a line range.
5. **Use a sub-agent to find, not to hold.** When a brief needs "how does Swift do
   X", ask an Explore agent for the answer with file and line references. Do not ask
   for file contents back.
6. **The Swift code is the second reference, not the first.** Where the web and
   Swift differ, the contract document decides; if it is silent, stop and report.
7. **Run only the test you changed** while iterating (`./gradlew :core:test --tests
   '<class>'`). Run the module's full tests once, before pushing.
8. **State lives in the repo.** The table, the tracker and the PR description hold
   progress. A session never relies on an earlier conversation.
9. **Split, do not stretch.** A session whose context has compacted once stops at its
   next green commit, pushes, and reports `partial` with what is left. The
   orchestrator opens the second half as a new row.
10. **The orchestrator stays small.** It keeps the table and the reports, not diffs.
    It restarts from this file at each milestone's end.
11. **Build sessions never poll.** Not a sub-agent, not CI. Only the orchestrator
    checks in, on its schedule.
12. **Leave the shared logs alone.** A build session does not edit this plan or
    `docs/progress.md`. It puts its progress entry in the PR description, under
    `Progress entry`, and the orchestrator copies it over. This replaces the rule in
    `CLAUDE.md` that a change carries its own progress entry.
13. **Test on an emulator locally where you can.** Where you cannot, use the
    `device-tests` jobs in `android.yml`. Do not add a temporary workflow: three sessions
    did, and every push to their branches started another run.

## Session briefs

Paths are fixed here so no session has to choose them.

- Modules: `android/core`, `android/store`, `android/supabase`, `android/app`.
  Packages: `com.yidhan.core`, `com.yidhan.store`, `com.yidhan.supabase`,
  `com.yidhan.app`. Sources under `src/main/kotlin`, tests under `src/test/kotlin`.
- The contract: `docs/reference/client-contract.md` (K0-1 creates it).
- Shared fixtures: `tests/contract-fixtures/` (K0-1 moves them there).
- Swift paths below are under `ios/YidhanCore/Sources/`.
- Versions are pinned in `android/gradle/libs.versions.toml` at the latest stable
  release when K1-1 runs. No brief names a version.

Learned from the first sessions (2026-12-25):

- Contract sections in `client-contract.md` are bold names, not headings: grep
  `'**Wire format**'`.
- `android.yml` does not yet run on `tests/contract-fixtures/**` or the web contract
  paths. The first session whose Kotlin tests read fixtures (K2-1) adds them.
- The iOS plan's "Realtime, conflicts and lifecycle" rules were not moved into the
  contract, and one is out of date. K5-4 follows `CLAUDE.md` for realtime and conflicts.
- PR #400 moves the vault to its own table. "Metadata writes" in the contract changes
  with it; K2-2 reads the contract as it is on `main` that day.
- The SDK is not preinstalled in a cloud session: `docs/setup/android-build.md` has the
  commands. Maven Central has answered 429, which Gradle reports as "plugin not
  found"; retry before concluding anything. In `store` and `supabase` the test task is
  `testDebugUnitTest`. Each session adds the libraries it needs to `libs.versions.toml`.
- When Maven Central answers 429, a local Gradle init script that puts Google's mirror
  first works: `https://maven-central.storage-download.googleapis.com/maven2`. For
  Robolectric, also set `robolectric.dependency.repo.url` and `.id` on the test JVM.
  Keep the script out of the repo.
- The Claude review runs only when a PR opens, and it did not run on #420, which likely
  conflicted with `main` at that moment. Merge `main` in just before opening a PR, and
  check a few minutes later that the review started. If not, ask for it once with an
  `@claude review` comment.
- Seven finished PRs waited on one another because each touched the same files and needed a
  30-minute CI run. #437 merged them as one. See **Parallel sessions**.
- `.gitignore` drops every `*.txt`. A new one under `android/` needs an exception.
- Never run the `cap:*` npm scripts: they write into `android/`.
- `main` requires a PR branch to be up to date, so every push to `main` restarts the
  CI of every open PR. The orchestrator pushes plan updates once per batch of merges.
  A macOS runner is sometimes not assigned and the iOS `build` is cancelled with no
  steps run; re-run it once.
- K4-1's findings are in `android/app/src/debug/kotlin/com/yidhan/app/spike/RESULTS.md`
  on draft PR #414. K4-3 reads it first.

Each brief's **Not** line is where the feature must not fire. Those tests are written
first (`CLAUDE.md`, Working rules).

#### K0-1 · The contract document
- Read: the iOS plan's sections "Web behaviours to match", "The encryption contract"
  and milestone 168's rules; `.github/workflows/ios.yml`.
- Build: `docs/reference/client-contract.md` from those sections, unchanged in
  meaning. Point the iOS plan at it. Move the fixtures all clients share to
  `tests/contract-fixtures/` and fix the Swift tests, the fixture scripts in
  `scripts/` and `ios.yml` to match. `CLAUDE.md`: three clients. Close roadmap item 170
  as overtaken.
- Evidence: `swift test` in CI and the web fixture checks pass on the PR.
- Not: no rule's wording changes; a diff of the moved text shows only the move.

#### K1-1 · Toolchain
- Read: `android/` as it is; `docs/setup/ios-build.md` for the guide's shape.
- Build: the four modules; an app that shows the logo on the theme background;
  `allowBackup="false"` and data extraction rules; `.github/workflows/android.yml`
  (`:core:test`, lint, `assembleDebug`); `docs/setup/android-build.md`; a Kotlin theme
  generator beside `scripts/theme-swift.ts`. Remove the Capacitor project from
  `android/`; leave `capacitor.config.ts`, `package.json` and `src/` alone (a later PR).
  Find out what a cloud session needs to install the Android SDK and say so in the
  report; do not edit the environment.
- Evidence: CI green on the PR; an emulator screenshot from the owner.
- Not: `android.yml` does not run on a docs-only change.
- Owner: D4; run the app on the emulator.

#### K2-1 · Wire format, keys, note cipher
- Read: contract "Wire format", "Keys", "Key checks", "Notes". Web
  `src/lib/encryption.ts`, `base64.ts`, `argon2Protocol.ts`. Swift `YidhanCore/Crypto/`.
- Build: `core/crypto/`: `AesGcm`, `Argon2id`, `Base64`, `KeyCheck`, `MasterKey`,
  `NoteCipher`, `NoteJson`, `LowercaseUuid`, `SecureBytes`. The Kotlin output of
  `scripts/crypto-vectors.mjs`. The Argon2id timing for each candidate library.
- Evidence: every web and Swift vector for these parts passes in `:core:test`.
- Not: the K2 list under **Milestones**, the AAD, Base64 and surrogate cases.

#### K2-2 · Vault procedures
- Read: contract "Metadata writes", "Recovery key text". Web `src/lib/vaultKey.ts`,
  `vaultMetadata.ts`, `recoveryKey.ts`, `recoveryKeyFormat.ts`,
  `src/services/vaultUnlock.ts`, `accountSetup.ts`, `recoveryKit.ts`,
  `src/utils/passphrasePolicy.ts`. Swift `YidhanCore/Vault/`.
- Build: `core/vault/`: the metadata store interface and a fake, `VaultMetadata`,
  `VaultBuilder`, `PassphraseUnlock` with the legacy fallback, `AccountSetup`,
  `VaultMigration`, `RecoveryKey`, `PassphrasePolicy`, `PassphraseSuggestion`.
- Evidence: vault and policy vectors pass; each procedure tested over the fake.
- Not: a `malformed` or `unsupported` vault is never written over; an unknown field
  survives a write; a recovery wrap does not open as a passphrase wrap.

#### K2-3 · Letters, backups, CI
- Read: contract "Letters", "Encrypted backups", "CI scope". Web
  `src/utils/encryptedBackup.ts`, the share code `crypto-vectors.mjs` reads. Swift
  `YidhanCore/Letters/Letter.swift`, `Backup/EncryptedBackup.swift`.
- Build: `core/letters/`, `core/backup/EncryptedBackup`; key zeroing on lock; the
  Kotlin vector file wired into `ios.yml` and the Swift one into `android.yml`.
- Evidence: three-way vectors green in both workflows.
- Not: a letter key never appears in a request; a backup with a wrong passphrase
  restores nothing.
- Then: review gate R1.

#### K3-1 · Sign-in and unlock
- Read: Swift `YidhanCore/Session/AppSession.swift`, `AuthGateway.swift`,
  `VaultKeyHolder.swift`; `YidhanSupabase/SupabaseAuthGateway.swift`,
  `SupabaseMetadataStore.swift`; `ios/Yidhan/Session/`.
- Build: `supabase/` auth gateway and metadata store; `app/session/` screens for
  sign-in, unlock, lock and auto-lock; the debug gallery's first entries.
- Evidence: a recording-client test, as on iOS; emulator screenshots.
- Not: a wrong passphrase unlocks nothing; lock clears keys from memory; the key is
  never written to disk.

#### K3-2 · Library
- Read: Swift `YidhanCore/Library/`, `Sync/NotePullServer.swift`,
  `YidhanSupabase/SupabaseNotePuller.swift`; `ios/Yidhan/Library/`.
- Build: `core/library/`, the puller, `app/library/` with locked cards;
  `FLAG_SECURE` on every window.
- Evidence: the server-row vectors pass; screenshots; the app switcher shows no text.
- Not: one plaintext row fails the read; a note that will not decrypt shows a locked
  card and never opens.
- Owner: use the app daily for a week before K4-3 starts.

#### K3-3 · Renderer, blocks
- Read: Swift `YidhanCore/NoteHTML/NoteHTMLParser.swift`, `NoteDocument.swift`;
  `ios/Yidhan/NoteRenderer/`. Fixture `web-note-html.json`.
- Build: `core/notehtml/` parser and document model (jsoup); `app/renderer/` blocks.
- Evidence: every corpus note parses; a gallery screenshot per block.
- Not: unknown HTML is shown as text or dropped by the sanitizer's rules, never run.

#### K3-4 · Renderer, inline
- Read: Swift `NoteHTML/InlineRun.swift`, `InlineStyle.swift`, `LinkPolicy.swift`,
  `LinkHref.swift`.
- Build: marks, lists, task lists and links in the renderer.
- Evidence: a gallery screenshot per mark; the link policy vectors.
- Not: a link the policy refuses is not tappable.

#### K4-1 · Editor spike
- Read: the iOS spike's `RESULTS.md` (draft PR #332) for its shape.
- Build: a throwaway `EditText` with spans in the debug gallery, and the K4 test
  cases under **Milestones**.
- Evidence: a results file in the draft PR: go or no-go, with each workaround.
- Owner: type the cases on a phone with Gboard, and with Samsung Keyboard if D3
  gives one.

#### K4-2 · Schema and fidelity gate
- Read: contract "Notes"; Swift `NoteHTML/EditableDocument.swift`,
  `FidelityGate.swift`, `NoteHTMLSerializer.swift`, `NoteHTMLSurvey.swift`;
  `scripts/note-html-corpus.mjs`.
- Build: `core/notehtml/` editable document, serializer and gate; the Kotlin corpus
  output; the headless Tiptap check in CI.
- Evidence: the corpus round-trips with no byte diff for the first subset; the rest
  is refused by the gate.
- Not: a note the gate refuses is never serialized.

#### K4-3 · Text view
- Read: Swift `YidhanCore/Editor/EditorEngine.swift`, `EditorText.swift`,
  `EditorSession.swift` by symbol; `ios/Yidhan/Editor/NoteEditorController.swift` by
  symbol.
- Build: `core/editor/` engine for paragraphs, headings, bold and italic;
  `app/editor/` the `EditText` host.
- Evidence: an `-EditorSelfCheck` twin; a note typed on the emulator opens unchanged
  on the web.
- Not: composing text is never serialized half-finished.

#### K4-4 · Lists, paste, title
- Read: Swift `Editor/EditorLists.swift`, `EditorPaste.swift`, `PasteHTMLReader.swift`,
  `PasteMarkdown.swift`, `NoteTitleRule.swift`, `EditorSmartTypography.swift`.
- Build: flat lists, paste from HTML and plain text, the title field, the failed-save
  state with Retry and Copy.
- Evidence: the self-check grows; paste fixtures pass.
- Not: pasted HTML outside the subset is reduced, never stored raw; a failed save
  keeps the words on screen.

#### K4-5 · Local tables and autosave
- Read: Swift `YidhanStore/StoreSchema.swift`, `LocalNoteDatabase.swift`,
  `NoteMutations.swift`; `YidhanCore/Store/NoteAutosaver.swift`, `NoteSave.swift`,
  `EditingPermission.swift`, `KeptDraft.swift`. Fixture `swift-store-vectors.json`.
- Build: `store/` SQLDelight schema matching the Swift one, the notes and queue
  tables, encrypted autosave, the test-account switch.
- Evidence: the store vectors pass on the JVM driver.
- Not: no plaintext title or content in any table; a locked note is never saved over;
  a real account cannot edit yet.
#### K4-6 · The editor in the app
Split from K4-5: an existing note has no local row until K5-3 stores what it pulls, and
the store refuses an update to a note with no row.

- Read: Swift `YidhanCore/Store/KeptDraft.swift`; `app/editor/`, `core/store/` and
  `app/library/` on Android.
- Build: the editor in place of `ReaderScreen` for notes the gate accepts, autosaving to
  the local store; the library shows the local version of an unsent note; kept drafts,
  for words a save at lock time could not store.
- Not: editing opens only for the test-account switch; opening and leaving a note writes
  nothing; a refused or locked note stays in the reader; a failed save keeps the words.
- Also: the formatting toolbar, the "Saved here" line, and the question when leaving with
  unsaved words. K4-4 built none of them.

#### K5-1 · Queue
- Read: contract "Before any write", "Queue and batches". Web
  `src/services/syncEngine.queue.test.ts`. Swift `YidhanStore/SyncQueue.swift`,
  `QueueBatches.swift`, `SyncDrain.swift`; `YidhanCore/Sync/SchemaGuard.swift`.
- Build: `store/sync/` queue, batches with the noteTag barrier, retries, the stale
  rule, the schema guard.
- Evidence: each web queue test has a named Kotlin twin, and passes.
- Not: a noteTag entry never shares a batch across its barrier; a create never
  auto-blocks.

#### K5-2 · Writes
- Read: contract "Writes". Web `syncEngine.state.test.ts`. Swift
  `YidhanStore/SyncWriteStore.swift`, `ServerSyncTransport.swift`;
  `YidhanSupabase/SupabaseNoteWriteServer.swift`.
- Build: note and tag writes: insert mapping without `user_id`, the `updated_at`
  filter, zero-row rebuild, no rebuild for a note in conflict.
- Evidence: the web tests' twins pass over a recording server.
- Not: a zero-row update on a conflicted note rebuilds nothing.
- Also: starter notes for a new account (Swift `Store/StarterNotes.swift`). K6-4 left
  them out because the queue did not exist.
- Also: local pin, trash and tag writes (Swift `YidhanStore/NoteMutations.swift`).

#### K5-3 · Pulls
- Read: contract "Pulls". Web `syncEngine.pull.test.ts`, `src/utils/syncCursor.ts`.
  Swift `YidhanStore/SyncPuller.swift`, `SyncPullStore.swift`.
- Build: paged pulls, cursors on the raw server stamp, the full `note_tags` scan on
  every pull.
- Evidence: the pull tests' twins pass, with a library past 1,000 rows.
- Not: the membership scan is not skipped when nothing else changed.

#### K5-4 · Realtime and conflicts
- Read: Web `syncEngine.conflicts.test.ts`, `src/services/noteConflicts.ts`. Swift
  `YidhanStore/SyncEngine+Realtime.swift`, `SyncConflictStore.swift`,
  `SyncHydrationStore.swift`, `LiveUpdatesFallback.swift`; `ios/Yidhan/Conflicts/`.
- Build: realtime apply without queueing, the stored conflict, the conflict screen,
  startup hydration.
- Evidence: the conflict tests' twins pass; a `-SyncSelfCheck` twin.
- Not: an echo queues nothing; an upsert never overwrites unsent words; "Not now"
  does not reopen on a sync; a pin does not clear a conflict.

#### K5-5 · Background, sign-out, two devices
- Read: Web `syncEngine.network.test.ts`. Swift `YidhanStore/NoteSyncHost.swift`,
  `SyncLifecycleParts.swift`; `docs/setup/ios-build.md` two-device test.
- Build: the WorkManager flush, sign-out with unsent work, process-death recovery.
- Evidence: the network tests' twins pass; a kill-mid-push test sends nothing twice.
- Owner: the two-device test, then the decision to turn editing on for real accounts.
- Then: review gate R2.
- Also: connect the starter notes (K5-2) to account setup (K6-4), with the line "A few
  starter notes are waiting."

#### K6-1 · Recovery key and migration
- Read: Swift `Vault/RecoveryKit.swift`, `VaultMigration.swift`; web
  `src/services/vaultUnlock.ts`.
- Build: recovery-key unlock that holds the keys until a new passphrase is saved;
  vault migration; key-check upgrade.
- Evidence: the K2-2 vectors drive the screens' model tests.
- Not: a recovery-key unlock shows no note before the new passphrase is saved.

#### K6-2 · Google and GitHub
- Read: Swift `Session/OAuthSignIn.swift`; `ios/Yidhan/Session/OAuthButtons.swift`.
- Build: Custom Tabs with PKCE and the deep link.
- Evidence: a model test of the callback; a sign-in on the emulator.
- Not: a callback URL the app did not ask for is ignored.
- Owner: the redirect URL in Supabase.

#### K6-3 · Sign in with Apple
- Build: the web flow through Custom Tabs.
- Owner: the Apple Services ID. The session waits on it, as iOS 169-3 does.

#### K6-4 · Setup and deletion
- Read: Swift `Vault/AccountSetup.swift`, `Session/AccountDeletion.swift`,
  `Store/StarterNotes.swift`; web `src/services/accountDeletion.ts`.
- Build: account setup on the phone with the suggested passphrase and starter notes;
  the deletion request with re-auth, and cancel.
- Not: typed-email confirmation is not accepted as proof; an OAuth account needs the
  server-checked code.

#### K7-1 · Tags, pin, trash
- Read: Swift `Library/TagRules.swift`, `FadedNotes.swift`; `YidhanStore/NoteActions.swift`.
- Not: a pin, fade or restore stores the whole row it gets back.
- Also: Copy as text, from milestone K7. No other brief has it.

#### K7-2 · Search
- Read: web `src/utils/searchQuery.ts`, `searchText.ts`; Swift `YidhanCore/Search/`;
  fixture `search-ranking.json`.
- Not: the index is never written to disk; a locked note is not in it.

#### K7-3 · Letters
- Read: Swift `Letters/LetterShares.swift`, `LetterSheetModel.swift`;
  `YidhanSupabase/SupabaseLetterServer.swift`; web `src/components/ShareModal.tsx`.
- Evidence: the letter-row vectors; a letter made on the emulator opens on the web.
- Not: the link is built from the canonical web origin; the key stays in the fragment.

#### K7-4 · Export, PDF, print, settings
- Read: Swift `Export/LibraryExport.swift`, `WebJSON.swift`, `Share/PrintedNote.swift`,
  `Settings/AppSettings.swift`.
- Not: a locked note is left out and counted.
- Also: the List view and its View menu, which the contract asks for. K3-2 built cards
  only.

#### K8-1 to K8-5 · The rest of the editor
- Read, in order: Swift `Editor/EditorLists.swift`; the task-item code in the same
  file; `EditorLinks.swift` and `LinkAddress.swift`; `EditorBlocks.swift`;
  `EditorAlignment.swift`. Read the matching iOS session in `docs/progress.md`
  (178-1, 178-2, 171-1 to 171-4) for the traps each one hit.
- Build: one element group per session, each widening the fidelity gate and the
  corpus.
- Evidence: per session, the notes that used to open read-only now open editable and
  round-trip with no byte diff.
- Not: a note with an element not yet done still opens read-only.
- Also, in K8-1: copy and cut inside the editor keep marks and lists. Today they give
  plain text only.
- Also, in K8-5: a paste over several paragraphs can still hide a line on screen until the
  next layout, in about 1 of 900 random runs (#449). Stored words are safe. Find the cause.
- Also, in K8-5: smart typography (Swift `Editor/EditorSmartTypography.swift`).

#### K9-1 · Encrypted backups
- Read: Swift `Backup/BackupController.swift`, `BackupRestore.swift`,
  `BackupRestorePlan.swift`, `ImportSanitizer.swift`; `YidhanStore/BackupRestorer.swift`.
- Evidence: `web-backup-restore.json` and the Swift backup files restore; a Kotlin
  backup restores on the web and in Swift.
- Not: import limits hold (10 MB, 1,000 notes); imported HTML is sanitized.

#### K9-2 · Markdown and account export
- Read: Swift `Export/MarkdownExport.swift`, `WebMarkdown.swift`, `AccountExport.swift`.
- Evidence: `web-markdown-export.json` matches byte for byte.

#### K10-1 · Biometric unlock
- Read: K10 under **Milestones**; Swift `YidhanCore/Biometric/`; `DECISIONS.md`
  2026-12-15.
- Build: `app/biometric/` and a `core` interface with a fake, as on iOS.
- Evidence: a model test over the fake; the emulator's simulated fingerprint.
- Not: a new enrollment forces the passphrase; sign-out leaves no key; a stale key
  fails the key check.
- Owner: a real fingerprint reader.

#### K11-1 · Play Store
- Read: `docs/setup/ios-app-store.md`, `ios-device-checklist.md`,
  `release-checklist.md`.
- Build: `docs/setup/android-play-store.md`, `android-device-checklist.md`; the
  `README.md` and `PRODUCT.md` rows.
- Owner: the Play account, the signing key, every upload, the closed test.
- Also: androidx.work (#450) adds the permissions WAKE_LOCK, RECEIVE_BOOT_COMPLETED and
  FOREGROUND_SERVICE; K4-6 added ACCESS_NETWORK_STATE. argon2kt ships no R8 keep rules:
  check a minified build.

### Briefs X1 to X12: the three apps in line

Building this app showed where the three apps differ. The owner went through the list on
2026-12-26 (`DECISIONS.md`). The findings come from reading code; most were not
reproduced. **Reproduce each one with a failing test first. If it does not hold, change
nothing and say so in the report.**

#### X1 · Web sync
- W1: the web's own sends move the pull mark (`latestSyncTime`), so another device's
  earlier change can be skipped. Only a finished pull may move it, as in the Kotlin and
  Swift stores.
- W4: a pull that meets an unencrypted note skips it and stores the rest. It must stop
  the whole load and store nothing, as `CLAUDE.md` says. A note that will not decrypt is
  not such a row: it stays a locked card.
- W6: a save can store half a surrogate pair. Replace it with U+FFFD before encrypting.
- R5: a permanent delete of a note in conflict deletes both versions. Open the conflict
  first, as Android does ("a note in conflict cannot be deleted for good").
- Not: a pull that fails halfway moves no mark; a whole emoji is untouched; a note that is
  not in conflict deletes as today.

#### X2 · Web keys
- #400 (`docs/plans/2026-12-21-vault-table-design.md`, pull request 2) is brought up to date
  with main. The owner agreed on 2026-12-26 to run migration A and ship it.
- W3: `upgradeLegacyKeyCheck` writes without reading. The table's revision should settle it.
  Prove it with a test.
- W5: #429, making a recovery key over a damaged recovery wrap. Refuse, and say why.
- **Merge only after the owner says that migration A ran**: `accounts_set_up` equals `rows`,
  and `schema_version` is 2.

#### X3 · iPhone
- P1: #428, "Nothing has changed yet" after a save that did go out.
- P2: the list button can join two other lists that touch.
- P3: a lost connection counts as a failed try, and a retry can send a change that was
  since undone. Follow the web and Kotlin (`RetryBlocked` tests).
- P4: auto-lock drops the key only on return. Drop it when the time is up.
- P5: a letter that is saved but whose read-back is refused loses its key. Keep it.
- R6: "Not now" on a conflict is not remembered, and the note cannot be pinned meanwhile.
  Follow the web and Kotlin.

#### X4 · Android sign-in tokens and account deletion
- R2: encrypt the stored session with an Android Keystore key. An update from a plain
  session keeps the reader signed in. A lost or broken key means signed out, never a crash,
  and no unsent note is deleted.
- R3: asking for the account's deletion asks about unsent notes first, as sign-out does.

#### X5 · Android, unlock without a connection
- R1: unlock from a saved copy of the account's key records. Start from the rules for the
  device copy in `2026-12-21-vault-table-design.md`. The copy goes at sign-out.
- Not: a stale copy after a passphrase change on another device must not be trusted once
  the server can be reached; no setup, passphrase or recovery change runs from the copy.

#### X6 · iPhone, unlock without a connection
- The same rules as X5, with the same tests.

#### X7 · The shared contract
- R11: conflicts, retries and live updates, written into
  `docs/reference/client-contract.md` from the web's code and `CLAUDE.md`.
- R7: a new note keeps its device's clock time. R9: a password manager may save the
  passphrase. Both are accepted; say so there and in the security notes.

#### X8 · Privacy link, privacy page, support page
- The gaps are listed in `docs/setup/android-play-store.md`, "Before you submit", 2 to 4,
  and "Account deletion".
- Build: a privacy policy link in the Android settings; `/privacy` covers the phone apps and
  what an account deletion keeps; `/support` says how to delete an account on Android and on
  the web, what is deleted, what is kept, and how to ask without signing in.
- Every sentence comes from the code. The contact address is the owner's choice.
- The owner reads the new wording before the merge (2026-12-26).

#### X9 · Web, unusual backup files
- R8: the web opens an encrypted backup that asks for 2 to 4 Argon2id lanes. No app has
  written one, and the phones refuse it. Refuse it on the web too, with a reason, and put
  the rule in the contract.

#### X10 and X11 · The vault table on the phones
- Pull request 3 of the vault design, for the iPhone and for Android: the reader, setup, the
  new passphrase and the recovery key use `account_vaults`. Until then the phones read
  `user_metadata`. They open accounts that existed at migration A, but not one set up on the
  web after #400, and a passphrase changed on the web does not reach them.
- X11 also fixes two findings of R3. The live stream opens its socket before the first
  account read (`SupabaseLiveServer.kt`): ask for the access token first. A Keystore that
  fails once at launch deletes the copy of the key records and the fingerprint key
  (`AuthSessions.kt`, `AppSession.showSignIn`): "stored, cannot be opened now" is not
  "nothing stored".
- Both come before editing is on for real accounts: until then a phone accepts an old
  passphrase after a change on the web.

#### X12 · Migration B
- Pull request 4 of the vault design: migration B, its undo script, and tests T7 to T10.
- The owner runs it by hand, and only after the new builds are on every phone, every web tab
  is reloaded, and every account was unlocked once online with its passphrase.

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
3. **How does a build reach a real phone?** Deferred by the owner on 2026-12-25 to
   before the public release. The owner has none. The emulator covers
   screens, sync and a simulated fingerprint. It does not cover real keyboards, real
   biometric hardware or performance. Recommendation: buy one used phone before K3
   ends, a Samsung if only one, since its keyboard and biometrics differ most from
   the emulator's.
4. **Minimum Android version.** 9 is proposed. Decide in K1 from current numbers.
5. **Sentry on Android.** **Settled 2026-12-27:** ship v1 with store-native crash reports
   only (Google Play Vitals); no Sentry SDK in v1.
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
