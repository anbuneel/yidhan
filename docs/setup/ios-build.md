# iOS build

How to build, test and run the native iPhone app under `ios/`. The plan is
`docs/plans/2026-12-11-ios-swiftui-app-plan.md`.

## Layout

| Path | What it is |
|---|---|
| `ios/YidhanCore/` | Swift package with two libraries. `YidhanCore`: the crypto core, vault procedures, note schema and the sign-in and vault session (`Sources/YidhanCore/Session/`), with no network code. `YidhanSupabase`: the only target that links supabase-swift. Builds for macOS too, so its tests run with no simulator |
| `ios/Yidhan.xcodeproj` | The `Yidhan` app: SwiftUI, iPhone only, minimum iOS 17, bundle id `com.yidhan.app`. Links `YidhanCore` as a local package |
| `ios/Yidhan/` | App sources. The project uses a synchronized folder, so a file added here is in the target without editing `project.pbxproj` |
| `ios/Yidhan/Theme/Theme.generated.swift` | Theme colours, written by `npm run theme:generate`. Do not edit by hand |
| `ios/Config/Yidhan.xcconfig` | The app target's bundle id, signing team and Supabase project, the last two empty. Optionally includes `ios/Config/Local.xcconfig`, which is gitignored |

The Android app is separate (`docs/setup/android-build.md`).

## Xcode version

Xcode 27.2 (build 27B52), Swift 6.4.2. That is the version on the owner's Mac and the
version CI selects on GitHub's `xcode-27` runner image. The project's Swift language mode
is 6.0 and its file format is the Xcode 16+ one (`objectVersion = 77`).

## Test the core package

```bash
cd ios/YidhanCore && swift test
```

No simulator is needed. Tests use Swift Testing (`import Testing`).

## Dependencies

The package has four, each pinned exactly in `Package.swift`.

- libsodium, for Argon2id, through
  [`jedisct1/swift-sodium`](https://github.com/jedisct1/swift-sodium) (ISC licence, by
  libsodium's author). Only its `Clibsodium` product is linked, which is a prebuilt
  libsodium 1.0.22; the Swift wrapper is not built. The package's last tag is from 2020,
  so the pin is a commit on `master`, by revision.
- [SwiftSoup](https://github.com/scinfu/SwiftSoup) 2.15.0 (MIT licence), which parses
  stored note HTML.
- [supabase-swift](https://github.com/supabase/supabase-swift) 2.55.8 (MIT licence),
  linked only by `YidhanSupabase`. It brings swift-crypto, swift-asn1, swift-http-types,
  swift-clocks, swift-concurrency-extras and Point-Free's issue-reporting packages; the
  pin files list them. `YidhanSupabase` builds every client with an injected URL session,
  and its tests answer every request from a recorder, so `swift test` makes no network
  call. Resolving the packages the first time needs the network, as for the other two.
- [GRDB](https://github.com/groue/GRDB.swift) 7.12.1 (MIT licence), SQLite for the local
  notes table and sync queue. Linked only by the `YidhanStore` target, which ships in the
  `YidhanCore` library product. The crypto, note HTML and editor code never imports it.

To move a pin, change it in `Package.swift`, run `swift package resolve` in
`ios/YidhanCore`, build the app once so Xcode rewrites its own pin file, and commit both
`Package.resolved` files. After a libsodium change the vectors below must still pass.

AES-GCM and HMAC come from CryptoKit.

## Golden vectors

The web and the iPhone app must produce the same bytes for every key, key check, note,
vault, letter (share link) and encrypted backup. Two files under
`tests/contract-fixtures/` hold that, one for each direction. Every secret in them
is fake.

| File | Written by | Read by |
|---|---|---|
| `web-vectors.json` | `npm run vectors:generate` (`scripts/crypto-vectors.mjs`, which runs the code in `src/lib/` with fixed salts and IVs) | `WebVectorTests.swift` and `ShouldNotFireTests.swift`, in `swift test` |
| `swift-vectors.json` | `SwiftVectorTests.swift` | `src/lib/__tests__/swiftVectors.test.ts`, in `npm run test:run`, and the Kotlin tests |

`KotlinVectorTests.swift` opens a third file, `kotlin-vectors.json`, which the Android
tests write (`docs/setup/android-build.md`).

Both files are committed, and CI fails when either is stale. After a change to the
crypto on either side, rewrite them in this order, because the Swift file takes its
note text and titles from the web file:

```bash
npm run vectors:generate
```

```bash
cd ios/YidhanCore && YIDHAN_WRITE_SWIFT_VECTORS=1 swift test --filter swiftVectorsFileIsCurrent
```

Then run both suites:

```bash
cd ios/YidhanCore && swift test
```

```bash
npx vitest run src/lib/__tests__/swiftVectors.test.ts
```

A diff in a vector file is a change to what users' data looks like. If it was not
meant, the code is wrong, not the file.

## Unlock timing on a phone

Milestone 165 asks how long an unlock takes on the oldest supported iPhone. iOS 17, the
provisional minimum, runs on iPhone XS and XR and later. `UnlockTiming.measure()` (debug
builds only) times one Argon2id derivation at the account parameters, a vault unlock, a
legacy unlock and a wrong passphrase, which derives twice. It builds its own fake
accounts, so it needs no fixture file. On this repo's Mac it reads about 60 ms per
derivation; a phone is slower.

Every step is the owner's. With the phone paired and in Developer Mode (steps 2 and 3
under **Run on your own iPhone** above):

1. In Xcode, File > Open, and choose the `ios/YidhanCore` folder.
2. Pick the `YidhanCore` scheme and your iPhone as the destination.
3. In the Test navigator, open **Unlock timing** and run
   `argon2idUnlockTimeForTheAccountParameters`.
4. In the Report navigator, open that test run's log and copy the five `UNLOCK-TIMING`
   lines into the PR or the plan.

Unconfirmed: whether Xcode signs a package's test bundle for a phone with a Personal
Team. A package has no Signing pane, so if Xcode stops with a signing error, the number
has to come from the app instead: a debug build that calls `UnlockTiming.measure()` and
prints `report.lines` to the Xcode console. The app does not have that call yet.

## Build and run the app

In Xcode: open `ios/Yidhan.xcodeproj`, pick the `Yidhan` scheme and an iPhone simulator,
and press Run. No team or signing setup is needed for the simulator.

From the command line, the same build CI runs:

```bash
xcodebuild build -project ios/Yidhan.xcodeproj -scheme Yidhan -configuration Debug -destination 'generic/platform=iOS Simulator' -derivedDataPath /tmp/yidhan-dd CODE_SIGNING_ALLOWED=NO
```

Running needs an iOS simulator runtime. Xcode does not always ship with one. Install it
from Xcode > Settings > Components, or:

```bash
xcodebuild -downloadPlatform iOS
```

Then boot a simulator and install the build:

```bash
xcrun simctl boot "iPhone 17"
```

```bash
xcrun simctl install booted /tmp/yidhan-dd/Build/Products/Debug-iphonesimulator/Yidhan.app
```

```bash
xcrun simctl launch booted com.yidhan.app
```

Device names vary by runtime; `xcrun simctl list devices available` lists them.

The bundle id depends on where you build. A build from a checkout with
`ios/Config/Local.xcconfig` (the main checkout, usually) is `com.yidhan.app.dev`; a
worktree has no `Local.xcconfig`, so its build is `com.yidhan.app`. Launch the id you
just installed. After a main-checkout build, `simctl launch booted com.yidhan.app` runs
an older install, and a self-check run that way tests stale code.

## Theme colours

`npm run theme:generate` reads `src/themes/light.ts` and `dark.ts` and writes
the generated block in `src/index.css`, `ios/Yidhan/Theme/Theme.generated.swift` and the
Android theme files. The
Swift side is `scripts/theme-swift.ts`. Every colour token becomes a `Theme` static that
follows the system appearance, for example `Theme.bgPrimary`. Tokens that are not
colours (weights, shadows, grain) are left out. The logo's marigold comes from
`src/components/logoPaths.ts` as `Theme.brandMarigold`.

After changing a theme file, run `npm run theme:generate` and commit every output.
`npm run theme:generate -- --check` fails if any file is stale; CI runs it.

Never type a colour into Swift by hand. `Color(light:dark:)` exists for the generated
file only.

## The logo

`ios/Yidhan/Assets.xcassets` holds the full leaf mark from `src/components/logoPaths.ts`
(`FULL_MARK`) as two single-colour SVGs, `LogoSun` and `LogoLeaf`, with the same view box.
`LogoScreen.swift` tints the sun marigold and the leaf with `Theme.accent`, as the web
does with `--color-brand-leaf`. If the web mark changes, copy the new `FULL_MARK` paths
into the two SVGs.

There is no app icon yet. It is needed before the first TestFlight upload.

## CI

`.github/workflows/ios.yml`, separate from `ci.yml`. See `docs/setup/ci-workflow.md`.

- `generated-files` (Ubuntu): `npm run theme:generate -- --check` and
  `npm run vectors:generate -- --check`.
- `build` (`xcode-27`, Xcode 27.2 selected): `swift test` in `ios/YidhanCore`, then the
  simulator build above, with no signing, then the privacy manifest check on the built
  app (`docs/setup/ios-app-store.md`). Swift packages are cached.

It runs only on PRs to `main` and pushes to `main` that touch `ios/`, the web paths the
shared contract depends on, the Swift theme generator's inputs, or the workflow
itself. It is not a required check.

## Connect the app to Supabase

The project host and anon key are not committed. With neither set, the app opens on
"Not configured" and makes no network call. CI builds it that way.

1. In the Supabase dashboard, open Project Settings, then API. Copy the project URL and
   the anon (public) key.
2. If you do not have `ios/Config/Local.xcconfig` yet, copy the example:

   ```bash
   cp ios/Config/Local.xcconfig.example ios/Config/Local.xcconfig
   ```

3. In `Local.xcconfig`, set:

   ```
   YIDHAN_SUPABASE_HOST = abcd.supabase.co
   YIDHAN_SUPABASE_ANON_KEY = <the anon key>
   ```

   The host is the project URL without `https://`: an xcconfig file reads `//` as the
   start of a comment. A value that still starts with `YOUR_` counts as not set.
4. Build and run. The app opens on sign-in. Sign in with the email and password you use
   on the web, then unlock with your passphrase.

Sign-in is email and password, Google or GitHub. An account with no passphrase yet is set up
on the phone.

The database must have `add_account_vaults.sql` (`schema_version` 2). The app reads and writes the
account's key records in that table (`SupabaseMetadataStore.swift`), and leaves only a marker for
older apps in `user_metadata`. Without the table it opens no account. The rules are in
`docs/reference/client-contract.md`, "The vault table". `FakeSupabaseServer` in the tests has the
rules of the real table: the column grants, the triggers, `23505`, and no row for a stale revision.

The sign-in session (access and refresh token) is stored by supabase-swift in the
Keychain, so the app opens on the unlock screen after a relaunch. The vault keys are
held in memory only. They are cleared by Lock now, by Sign out, and by auto-lock after an
hour in the background (the web's default) or the time chosen in Settings. Sign out ends
every session of the account, as it does on the web.

The passphrase and Face ID also open the notes without a connection, from a copy of the
account's key records in the Keychain (`KeyRecords.swift`, `KeyRecordCopy.swift`,
`SystemKeyRecordStorage.swift`). The phone must have read the account once since the last
sign-in. The rules are in `docs/reference/client-contract.md`, "The copy of the key records".

- Each read of the account that the server answers updates the copy. A sign-out deletes it.
- After such an unlock, `RequestGate` holds back every request until the account has been
  read and compared. A new kind of request goes through `GatedSession`, and a socket calls
  `RequestGate.pass()` first. `GatedSessionSourceTests` fails when a file goes around it.
- `OfflineUnlockTests` has the cases, `RequestGateTests` the order of the requests, and
  `OfflineUnlockNotesTests` the notes.

Auto-lock in the background is up to iOS. It suspends the app seconds after it leaves the
screen, and a suspended app runs nothing. So the app asks iOS for one background refresh
after the auto-lock time (`BackgroundAutoLock.swift`). When iOS grants it, the open note
is saved and the key is wiped. iOS may do this later than the time, or never: with
Background App Refresh off, in Low Power Mode, or for an app that is rarely opened. Then
the key is wiped when the app comes back, before anything is shown.

## Editing and the test-account setting

Editing and sync (168-5) are on for every signed-in account:
`EditingPermission.realAccountsMayEdit` is `true`. The owner turned it on on 2026-12-14
with most of the two-device test below still owed (`DECISIONS.md`, 2026-12-14). The test
is no longer a gate for the switch, but its open cases still need a run.

With the switch on, the test-account setting changes nothing: every account edits,
whether a test account is set or not. It stays so the switch can be turned off again
(see "The editing switch" below). With the switch off, only the account it names edits
and syncs; every other account gets the read-only library: no local database, no queue,
no sync, no realtime and no server write. With the switch off and no test account set,
editing is off for everyone.

To set a test account, for a build with the switch off:

1. Make a test account on the web. Never use your real account for the two-device
   test.
2. Copy its user id: Supabase dashboard, Authentication, Users, the account's UID.
3. In `ios/Config/Local.xcconfig` (gitignored), set:

   ```
   YIDHAN_TEST_ACCOUNT_USER_ID = 00000000-0000-0000-0000-000000000000
   ```

   with the UID in place of the zeros. The app reads it through `ios/Info.plist`
   (`YidhanTestAccountUserId`). A value that is not a UUID counts as not set.

The check is `EditingPermission.allowsEditing` in `YidhanCore`. The local store makes it
again before every write, so a screen that offered editing by mistake still writes
nothing. Edits are encrypted and stored in
`Application Support/Yidhan/LocalNotes/<user id>/notes.sqlite`, excluded from iCloud
backup, with `completeUntilFirstUserAuthentication` file protection.

A debug build can show the save path with no account and no network:

```bash
xcrun simctl launch booted com.yidhan.app -EditorStoreFlow -EditorFixture editable-subset
```

It opens the fixture from a fresh database in the app's temporary folder, under a fake
key, and shows the save state and the row and queue counts. Add `-StoreFlowAccount other`
to see what an account gets with the switch off: the reader and no database.

### What runs for a signed-in account

This is what every account gets with the switch on, and only the test account with it
off. After an unlock that holds the key, the app opens the local database, runs a full sync
(hydrating on first launch), then starts realtime. It syncs again when the app comes back
to the foreground and when the network comes back, and pushes after each save. Only one
sync runs at a time. Nothing new starts in the background: a retry or a returning
network waits for the foreground. A lock or auto-lock stops the sync before the key is
wiped, then saves the open note to the local database and drops every open note screen,
so no decrypted text stays in memory. Sign-out does the same, then deletes the
whole local database folder, as the web's sign-out deletes IndexedDB. Before it does,
the reader's own Sign out (library menu, unlock screen, setup, "Finish setup on the
web") saves the open note screens and counts the notes this phone holds that the server
does not: a queued write, a conflict or a kept draft. It reads row ids and file names
only, with no key, so it works on the unlock screen too. When there are any, or the
count cannot be read, it asks first; Cancel is the default and changes nothing. With
nothing unsent it signs out at once, as before. The web asks nothing. A
session the server refuses goes back to sign-in but keeps the local database, so words
not yet sent survive until the account signs in again. That includes a refusal inside
the account deletion flow.

A note another device deleted while this one holds unsaved words is not lost: the save
brings the row back with those words as a conflict, and the conflict screen offers to
restore it or accept the deletion. A note that goes into conflict while open is saved
once, then its screen closes.

When the server's `schema_version` is behind the app, the app writes nothing, pulls
nothing, and says so above the library.

A debug build checks the wiring against a server held in memory, with no account and no
network:

```bash
xcrun simctl launch --console-pty booted com.yidhan.app -SyncSelfCheck
```

It prints `SYNC-SELF-CHECK PASS` or `FAIL` per check and exits 1 on any failure.
`-SyncGallery library` (or `note`, `conflict`, `behind`) shows the real screens over the
same fake.

### The two-device test

This test is no longer a gate for the editing switch, which the owner turned on on
2026-12-14. Its open cases are still owed. Use a test account on the phone and on the web
in a desktop browser, never your real account. Use made-up text only. With the switch on,
any account edits, so no test account needs to be set.

Where it stands, as of 2026-12-14:

- Offline edit: the owner reports it passed on their iPhone. No date or build was
  recorded.
- Both sides offline, realtime, first real server (including the lock mid-sync and the
  account switch) and the device-only file protection check: not run. Deferred by the
  owner on 2026-12-14; still to run.

Offline edit (the owner reports it passed):

1. On the phone, open a note and wait for "Synced" under the title.
2. Turn on airplane mode. Edit the note. The status says "Saved here" and the library
   row says "Not synced yet".
3. Turn airplane mode off. Within a few seconds the row loses "Not synced yet" and the
   note says "Synced".
4. On the web, reload. The note shows the phone's words, unchanged: same paragraphs,
   lists, headings, bold and italic. Open and close it on the web without editing; the
   phone must not show a change afterwards.

Both sides offline (still to run):

1. Open the same note on both. Turn the phone's airplane mode on, and take the web
   offline (browser dev tools, Network, Offline).
2. Edit the note on both, with different words.
3. Bring the web online first and let it sync. Then the phone.
4. The phone's library row says "Changed on two devices". Open it: the conflict screen
   shows both versions. Choose "Keep this" on the phone's version. The other version must
   remain as a separate note, on the phone and, after a reload, on the web.
5. Repeat and choose "Keep both as separate notes". Both notes must exist on both sides.

Realtime (still to run):

1. With the phone's library open, create, edit and trash a note on the web. Each change
   shows on the phone within a few seconds, without pulling to refresh.
2. With the note open on the phone and no unsaved words, edit it on the web. The phone's
   editor shows the web's words. With unsaved words on the phone, the phone's words stay
   on screen and the next save records a conflict.

First real server (still to run):

1. An account with more than 1,000 notes loads every note on first unlock (the pull
   pages; nothing stops at 1,000).
2. After the first sync, edit one note on the web and pull to refresh on the phone. Only
   that note changes (the cursor filter works on the real server).
3. Lock the phone mid-sync (pull to refresh, then lock at once). Unlock. Nothing is
   duplicated and the queue empties.
4. Sign out on the phone, sign in as another account. No note of the test account shows.

On a device only (still to run; the simulator does not enforce file protection): with the phone locked
since a restart and not yet unlocked, the database file must not be readable. The
backup exclusion is checked by `swift test`.

### The editing switch

`EditingPermission.realAccountsMayEdit`
(`ios/YidhanCore/Sources/YidhanCore/Store/EditingPermission.swift`) is `true`.
`EditingSwitchTests.theSwitchIsOn` pins the value. To turn editing off again, set it to
`false` and change that test in the same commit. The guards behind the switch keep their
switch-off tests (the `switchOff…` tests, which read the switch as off through a
test-only setting), so a flip back is already tested.

## Run on your own iPhone with a free Apple ID

A free Apple ID gives an Xcode "Personal Team", which can install the app on your own
phone without the paid membership. Use it for device checks until the membership
arrives. Every step is the owner's: an agent does not sign in to Xcode, pick a team or
install on a phone.

### How the team is set

The repo is public, so the team id is never committed. `ios/Config/Yidhan.xcconfig`
sets an empty `DEVELOPMENT_TEAM` and includes `ios/Config/Local.xcconfig` if that file
exists. `Local.xcconfig` is gitignored. Without it, the build is unsigned, as in CI.

**Do not pick the team in Xcode's Signing & Capabilities pane.** Xcode writes the
choice into `project.pbxproj`, which is committed and would override the xcconfig. Set
it in `Local.xcconfig` instead; the pane then shows it.

### Bundle id: use `com.yidhan.app.dev`

`Local.xcconfig.example` sets `PRODUCT_BUNDLE_IDENTIFIER = com.yidhan.app.dev`. Keep it.
A Personal Team registers the bundle id as an App ID under itself. Apple says these App
IDs expire after 7 days, but no Apple page says whether one blocks the paid team from
registering the same id while it is live (unconfirmed). A separate dev id avoids the
question. It also lets a dev build and a later TestFlight build of `com.yidhan.app` sit
on the same phone. Apple's docs say Xcode refuses a bundle id that is not unique.

### Steps

1. Copy the example and set your team id:

   ```bash
   cp ios/Config/Local.xcconfig.example ios/Config/Local.xcconfig
   ```

   In Xcode > Settings > Apple Accounts, sign in with your Apple ID. The team appears as
   "(Personal Team)". Put its team id in `DEVELOPMENT_TEAM` in `Local.xcconfig`.

   Xcode's Settings > Apple Accounts does not show a Personal Team's id, and in Xcode 27
   `defaults read com.apple.dt.Xcode IDEProvisioningTeams` has no such key (both
   confirmed with Xcode 27.2). Once Xcode has made an Apple Development certificate for
   the team, this prints the id:

   ```bash
   security find-certificate -c "Apple Development" -p | openssl x509 -noout -subject -nameopt multiline | grep organizationalUnitName
   ```

   The `organizationalUnitName` value is the team id. The code in brackets after the
   name in the certificate's common name is not. The Signing & Capabilities pane also
   shows the id after you pick the team there; if you do, run
   `git checkout ios/Yidhan.xcodeproj/project.pbxproj` afterwards.
2. Pair the phone. A phone already paired with this Mac and in Developer Mode for
   another app needs neither step 2 nor step 3 again (confirmed 2026-12-14). Open Device
   Hub in Xcode. Connect the phone by cable, tap Trust on
   the phone, and click Pair if it appears. On iOS 27 or later you can pair over Wi-Fi
   instead: same network, then Add Device (+) > Pair Nearby Device.
3. Turn on Developer Mode on the phone: Settings > Privacy & Security > Developer Mode.
   Tap Restart. After the restart, tap Enable and enter the passcode. The switch only
   appears after you start pairing.
4. In Xcode, pick the phone as the run destination and press Run. With automatic
   signing, Xcode registers the device and makes the provisioning profile. Click
   Register if it appears under Signing.

   If you edited `Local.xcconfig` with the project open, close and reopen the project
   before Run. With Xcode 27.2, the build used the new bundle id but Run tried to launch
   the old one and failed with CoreDevice error 10002 ("the requested application
   com.yidhan.app is not installed"), though the app was installed. After reopening the
   project, Run used the new id.
5. If the phone refuses to open the app as an untrusted developer, go to Settings >
   General > VPN & Device Management, select your Apple ID's developer profile and trust
   it (unconfirmed: no readable Apple page states this step).

Sources:
<https://developer.apple.com/documentation/xcode/running-your-app-on-simulated-or-physical-devices>,
<https://developer.apple.com/documentation/xcode/managing-your-simulated-and-physical-devices-in-device-hub>,
<https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device>.

### Limits of a Personal Team

From Apple's developer account overview
(<https://developer.apple.com/help/account/basics/about-your-developer-account>):

- Provisioning profiles expire 7 days after they are issued. The app then stops
  opening; rebuild and run again from Xcode.
- Up to 10 App IDs, which expire after 7 days.
- Up to 3 devices, which expire after 7 days.
- Up to 3 apps per device. Every app you install with the same free team counts, so the owner's Inbax dev build takes one of the three.

Capabilities, from Apple's capability table
(<https://developer.apple.com/help/account/reference/supported-capabilities-ios>,
the "Apple Developer" column is the free account):

| Capability | Free team | Needed by |
|---|---|---|
| Sign in with Apple | No | 169-3. Needs the paid membership |
| Push notifications | No | Not planned for v1 |
| iCloud, Associated domains | No | Not planned for v1 |
| Background modes | Yes | 168 (background sync task) |
| Data protection | Yes | 168 (file protection) |
| Keychain sharing | Yes | Only if the app shares keychain items with an extension |

Face ID is not in the capability table. An app uses it through LocalAuthentication with
an `NSFaceIDUsageDescription` Info.plist entry, not an entitlement, so it should work on
a free team (106). Plain keychain storage in the app's own keychain needs no capability
either. Both of those are unconfirmed: no Apple page read for this guide says so.

## Signing and TestFlight

**Waiting on the Apple Developer Program membership (not applied for as of 2026-12-13).**

**Untested.** These steps come from Apple's documentation, read on 2026-12-13, and from
`xcodebuild -help` in Xcode 27.2. Apple's Xcode documentation pages render with
JavaScript and did not load in the agent's reader, so the Xcode UI steps marked
"unconfirmed" are from general knowledge. Correct this section the first time someone
runs it.

Every step here is the owner's. An agent does not sign, upload or sign in to an Apple ID.

### 1. Register the bundle id

Certificates, Identifiers & Profiles > Identifiers > (+) > App IDs > App. Choose an
explicit App ID and enter `com.yidhan.app`. Needs the Account Holder or Admin role.
Source: <https://developer.apple.com/help/account/identifiers/register-an-app-id>.

Xcode's automatic signing can also register it on first build. Unconfirmed.

### 2. Turn on signing in Xcode

Unconfirmed. Xcode > Settings > Apple Accounts: add the Apple ID. Set the paid team's id
in `ios/Config/Local.xcconfig` as described in "Run on your own iPhone with a free Apple
ID", and remove the dev bundle id line there so the build uses `com.yidhan.app`. Do not
pick the team in the Signing & Capabilities pane: that writes it into the committed
`project.pbxproj`. The project already sets `CODE_SIGN_STYLE = Automatic`.

### 3. Create the app record

App Store Connect > Apps > (+) > New App. Choose iOS, then enter the name, primary
language, bundle id `com.yidhan.app`, a SKU, and user access. The Account Holder must
have accepted the latest agreement under Business first.
Source: <https://developer.apple.com/help/app-store-connect/create-an-app-record/add-a-new-app>.

### 4. Archive and upload

Apple accepts uploads from Xcode, Transporter, `altool`, the App Store Connect API and
Xcode Cloud. Builds must use Xcode 26 or later with the iOS 26 SDK (in effect since
2026-04-28). Sources:
<https://developer.apple.com/help/app-store-connect/manage-builds/upload-builds>,
<https://developer.apple.com/news/upcoming-requirements/>.

From Xcode (unconfirmed): pick "Any iOS Device", then Product > Archive. The Organizer
opens; choose Distribute App > App Store Connect > Upload.

From the command line. The `ExportOptions` keys below are from `xcodebuild -help` in
Xcode 27.2. Write `ExportOptions.plist`:

```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key>
  <string>app-store-connect</string>
  <key>destination</key>
  <string>upload</string>
  <key>signingStyle</key>
  <string>automatic</string>
  <key>teamID</key>
  <string>YOUR_TEAM_ID</string>
</dict>
</plist>
```

```bash
xcodebuild archive -project ios/Yidhan.xcodeproj -scheme Yidhan -configuration Release -destination 'generic/platform=iOS' -archivePath build/Yidhan.xcarchive -allowProvisioningUpdates
```

```bash
xcodebuild -exportArchive -archivePath build/Yidhan.xcarchive -exportOptionsPlist ExportOptions.plist -exportPath build/export -allowProvisioningUpdates
```

`manageAppVersionAndBuildNumber` defaults to YES, so Xcode raises the build number on
upload. Apple emails when processing finishes.

### 5. Export compliance

This is open question 1 in the plan, and the owner's call. The app encrypts notes, so
App Store Connect asks about encryption. For a TestFlight build: TestFlight > Builds >
the build > Provide Export Compliance Information. Apple's page also says encryption
apps distributed in France are controlled by the French government (ANSSI).
Sources:
<https://developer.apple.com/help/app-store-connect/manage-app-information/overview-of-export-compliance>,
<https://developer.apple.com/help/app-store-connect/test-a-beta-version/provide-export-compliance-information-for-beta-builds>.

Once settled, the answer can live in the Info.plist key `ITSAppUsesNonExemptEncryption`
(set through `INFOPLIST_KEY_ITSAppUsesNonExemptEncryption` in the target's build
settings), so App Store Connect stops asking per build. The key's exact meaning was not
confirmed from Apple's page; read
<https://developer.apple.com/documentation/bundleresources/information-property-list/itsappusesnonexemptencryption>
before setting it. The project does not set it today.

### 6. Install on an iPhone

App Store Connect > the app > TestFlight > (+) next to Internal Testing. Name the group,
invite yourself (testers must be App Store Connect users), and add the build. Accept the
email invitation in the TestFlight app on the iPhone, then install. A build stays
available for 90 days.
Source: <https://developer.apple.com/help/app-store-connect/test-a-beta-version/add-internal-testers>.

Milestone 164 is done when this install works and a PR that breaks `ios/` fails CI.
