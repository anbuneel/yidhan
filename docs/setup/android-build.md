# Android build

How to build, test and run the native Android app under `android/`. The plan is
`docs/plans/2026-12-25-android-kotlin-app-plan.md`.

## Layout

| Path | What it is |
|---|---|
| `android/core/` | Plain Kotlin/JVM module: crypto, models, note schema, the rules sync decides by. No Android imports, so its tests need no device and no Android SDK |
| `android/store/` | Android library: the notes on the device, the sync queue, and the engine that pulls and sends |
| `android/supabase/` | Android library: every call to Supabase |
| `android/app/` | The app: Kotlin and Jetpack Compose, application id `com.yidhan.app` |
| `android/gradle/libs.versions.toml` | Every version, including the minimum and target Android |
| `android/app/src/main/kotlin/com/yidhan/app/theme/Theme.generated.kt` | Theme colours, written by `npm run theme:generate`. Do not edit by hand |

Sources are under `src/main/kotlin`, tests under `src/test/kotlin`. The local tables are
`.sq` files under `android/store/src/main/sqldelight/`.

This replaced the Capacitor project on 2026-12-25 (`DECISIONS.md`). Do not run
`npx cap sync` or the `cap:*` npm scripts: they write Capacitor files into this project.
They leave `package.json` in a later PR.

## Versions

| | |
|---|---|
| JDK | 17 or newer; CI uses 21 |
| Gradle | 9.9.4, downloaded by `./gradlew`. Android Gradle plugin 9.5 needs 9.6 or newer |
| SDK packages | `platform-tools`, `platforms;android-37.1`, `build-tools;37.0.0` |
| Minimum Android | 9 (API 28) |

Android 9 and later is 97.0% of devices in the
[figures Android Studio shows](https://dl.google.com/android/studio/metadata/distributions.json)
(file dated 2026-10-29). Android 8 would add 2.0 points, and has no `BiometricPrompt` or
StrongBox.

To move a version, change `libs.versions.toml` and run the four commands below. For
Gradle, run `./gradlew wrapper --gradle-version <version> --gradle-distribution-sha256-sum
<sum>` twice, with the sum from <https://gradle.org/release-checksums/>. The second run
updates the wrapper itself.

## Test and build

```bash
cd android
./gradlew :core:test            # core, no SDK needed by the tests
./gradlew testDebugUnitTest     # app, store, supabase
./gradlew :app:lintDebug        # lint for all three; a warning fails it
./gradlew :app:assembleDebug    # app/build/outputs/apk/debug/app-debug.apk
```

One test class: `./gradlew :core:test --tests '<class>'`. In the Android modules the task
is `testDebugUnitTest`.

## Release build

The release build shrinks and renames the code with R8, and drops unused resources. The debug build does not, so a failure that
only R8 causes shows only here.

```bash
cd android
./gradlew :app:assembleRelease    # app/build/outputs/apk/release/app-release-unsigned.apk
./gradlew :app:bundleRelease      # app/build/outputs/bundle/release/app-release.aab, for Google Play
```

The repo holds no signing key and no signing settings. Google Play takes the `.aab`; how to sign it is
in `docs/setup/android-play-store.md`. Put the Supabase project in `local.properties` first
(**The Supabase project**), and leave `yidhan.testAccount.userId` out.

`app/proguard-rules.pro` holds one rule, for argon2kt: its C code finds a Kotlin class by name and
writes a field of it, and the library ships no rules. CI builds the release app and checks that the
rule still covers that field.

Checked once, on 2026-12-26: a minified APK, signed with the local debug key, on an Android 9 x86_64
emulator. Argon2id gave the same bytes as the web's `hash-wasm`, the note database opened, a JSON
string was read, WorkManager ran `SendWorker`, and the app opened on its "Not configured" screen. That run used a temporary screen that is not in the
repo, and no account, so sign-in, sync and the editor have not been run minified. The device checklist
has that pass (`docs/setup/android-device-checklist.md`).

## Golden vectors

`core` must produce the same bytes as `src/lib/`. The files are in
`tests/contract-fixtures/`; `docs/setup/ios-build.md` describes the web and Swift ones.

| File | Written by | Read by |
|---|---|---|
| `web-vectors.json` | `npm run vectors:generate` | `ContractVectorTest.kt`, `CryptoRefusalTest.kt`, the tests in `core/vault`, `core/letters` and `core/backup`, and the Swift tests |
| `swift-vectors.json` | the Swift tests | `ContractVectorTest.kt`, `VaultVectorTest.kt`, `LetterTest.kt`, `EncryptedBackupTest.kt` and the web |
| `kotlin-vectors.json` | `KotlinVectorTest.kt`, with the vault accounts from `VaultKotlinVectors.kt` and the letters and backups from `LetterBackupKotlinVectors.kt` | `src/lib/__tests__/kotlinVectors.test.ts` and `KotlinVectorTests.swift` |

Two more files hold letters as the server stores them, with their links: `kotlin-letter-rows.json`,
written by `LetterServerTest.kt`, and the iPhone's `swift-letter-rows.json`. That test and the web
(`src/components/SwiftLetterRows.test.tsx`) open both. The keys are random, so the file is never
stale. After a change to the letter format, write a new one:

```bash
YIDHAN_WRITE_LETTER_ROWS=1 ./gradlew :supabase:testDebugUnitTest --tests '*LetterServerTest'
```

`KotlinVectorTest` fails when its file is stale. The file takes its note text and titles from
the web's, so rewrite the web file first, then this one:

```bash
YIDHAN_WRITE_KOTLIN_VECTORS=1 ./gradlew :core:test --tests '*KotlinVectorTest'
```

`core/src/testFixtures` holds `FakeAccountStore`, an account in memory, the web's test
accounts (`webAccount("migrated")`) and Argon2id for the JVM. Another module's tests get them
with `testImplementation(testFixtures(project(":core")))`.

`passphrase-words.txt` in `core`'s resources is a copy of `src/data/passphraseWords.ts`.
`PassphraseSuggestionTest` fails when the two differ; copy the new words in.
`StarterNotes.kt` holds the web's starter notes the same way, checked by `StarterNotesTest`.

A diff in a vector file is a change to what users' data looks like. If it was not meant, the
code is wrong, not the file.

## Note HTML

`core/notehtml` must write what the web editor stores. The files are in
`tests/contract-fixtures/`.

| File | Written by | Read by |
|---|---|---|
| `web-note-html.json` | `node scripts/note-html-corpus.mjs` | `NoteHtmlCorpusTest.kt`, `EditableCorpusTest.kt`, and the Swift tests |
| `kotlin-note-html.json` | `KotlinNoteHtmlTest.kt`. Its `typed/` notes are made by typing in the editor's engine | `src/components/kotlinNoteHtml.test.tsx`, which loads each note in headless Tiptap and fails on any change. It skips a note iOS writes byte for byte: `noteHtmlContractSuite.tsx` loads that one with the same checks |

`KotlinNoteHtmlTest` fails when its file is stale. It includes the web file's notes that
Android can edit, so rewrite the web file first, then this one:

```bash
YIDHAN_WRITE_KOTLIN_VECTORS=1 ./gradlew :core:test --tests '*KotlinNoteHtmlTest'
```

## Editor

`core/editor` holds the editor's rules, with no Android in them. `app/editor` holds the text
field and its spans. The gallery's **Editor** entry opens it on a sample note and shows what a
save would store, under the formatting bar. **Editor, title and a failed save** opens an empty note whose saves all fail.

`EditorListCorpusTest` replays the web's recorded edits (the `edit` cases of
`web-note-html.json`): the same keys, commands and pastes must store the web's bytes and leave
the caret in the same place. It skips a case only when its note, its result or one of its steps
is something Android's editor does not have, so it grows by itself as the editor does.

`core/editor` and `app/editor` know nothing of the store. `SyncedNotes` in `app/library` opens a note
from it, saves to it and puts another device's version on screen. `SyncedNotesTest` and
`SyncedNoteScreenTest` run that over a real store file and a server in memory. The second draws the
note screen to `android/app/build/outputs/note-gallery/`.

`EditorScreensTest` draws the editor, the title and the banner of a failed save to PNGs in
`android/app/build/outputs/editor-gallery/`.

The checks that need a real text field run in the app, as the iPhone's `-EditorSelfCheck`
does. With an emulator or a phone connected and the debug build installed:

```bash
adb logcat -c
adb shell am start -n com.yidhan.app/.gallery.GalleryActivity --ez EditorSelfCheck true
adb logcat -s EditorSelfCheck
```

Each check logs `EDITOR-SELF-CHECK PASS` or `FAIL`. The last line is
`EDITOR-SELF-CHECK DONE passed=N failed=M`. The gallery's **Editor self-check** entry runs
the same. CI runs it on Robolectric (`EditorSelfCheckTest`) and on its emulators
(`EditorSelfCheckDeviceTest`). It types through Android's
input connection, not with a real keyboard, so try the **Editor** entry by hand too.

## Exports

`LibraryExportTest` reads `swift-export-files.json`, which the web's importer checks
(`src/utils/swiftExportImport.test.ts`): the same notes must give the same bytes here. After
the iPhone's exporter changes, rewrite that file first (`docs/setup/ios-build.md`).
`AccountExportTest` does the same with `swift-markdown-account-exports.json`.

`MarkdownExportTest` checks the web's own output, `web-markdown-export.json`, written by
`node scripts/markdown-export-fixture.mjs`. The converter is a list of regular expressions, and
Android's are not the JVM's, so `MarkdownDeviceTest` checks the same file on an emulator.

`BackupWriterTest` makes the backups of `swift-backup-files.json` again, whose payloads must have
the same bytes, and writes them to `kotlin-backup-files.json`. The web
(`src/utils/swiftBackupImport.test.ts`) and Swift (`KotlinBackupFilesTests.swift`) restore those.
`BackupRestorePlanTest` reads `web-backup-restore.json`, what the web's importer makes of a set of
files. After either of the two source files changes, rewrite the Kotlin one:

```bash
YIDHAN_WRITE_KOTLIN_VECTORS=1 ./gradlew :core:test --tests '*BackupWriterTest'
```

`BackupRestorerTest` in `app` runs a restore over a real store file and a server in memory.

Robolectric has no PDF writer, so the JVM tests use a stand-in (`FakePdfDocument.kt`).
`NotePdfTest` checks the real one. It is one of the device tests under **Argon2id**, which CI
runs on emulators.

## Argon2id

The phone runs Argon2id in native code (`NativeArgon2.kt`, the argon2kt library). The JVM
cannot load it, so `core`'s tests use Bouncy Castle and check the same vectors. The native
library is checked by `app/src/androidTest`, which CI runs on emulators with API 28 and 36.
Those tests also check Android's own AES-GCM and HMAC. To run them yourself:

```bash
./gradlew :app:connectedDebugAndroidTest   # on the one device connected
```

`android/start-emulator.sh` starts an emulator the way CI does, on a Linux PC with KVM.

They also log how long one derivation takes. In Logcat, search for `UNLOCK-TIMING`.

Before its first derivation in a process, `NativeArgon2` must give one known answer
(`Argon2SelfCheck`). If it does not, it derives nothing and the unlock fails with a general
error, not "wrong passphrase".

## Fingerprint unlock

`KeystoreBiometricStoreTest` runs the real Keystore and Android's own prompt. It needs an
emulator with a Google APIs image, and something to touch its sensor. The script sets a PIN,
adds a fingerprint through Settings, runs the tests, then adds a second fingerprint and checks
that it destroyed the key. The Android 9 emulator cannot show that last part: its sensor does
not report the change. Use an emulator you can throw away. Run it after any change to
`app/biometric/` or to the `androidx.biometric` version; CI does not:

```bash
./gradlew :app:assembleDebug :app:assembleDebugAndroidTest
scripts/fingerprint-test.sh
```

By hand, a running emulator has a touch button under Extended controls > Fingerprint.

## The stored sign-in

The access and refresh tokens are in the app's private preferences (`shared_prefs/auth.xml`), encrypted by
an AES key in the Android Keystore (`SessionStorage.kt` and `KeystoreSeal.kt` in `supabase`). The key asks for
no fingerprint and works while the phone is locked, because the background send needs the tokens then.

- An app that still has a plain sign-in from an earlier build encrypts it at the next launch and removes the plain copy.
- Without its key, the app shows the sign-in screen. The notes on the phone stay, and what was unsent goes
  out after the next sign-in to the same account.
- A sign-out deletes the tokens and the key.

The JVM has no Keystore, so the tests in `supabase` use one in memory (`FakeKeystore`).
`KeystoreSealDeviceTest` uses the real one, also with the phone locked. It sets the PIN 1111 and
takes it away again, so run the device tests on an emulator that has no PIN. CI runs the locked part
on API 28 only: its API 36 image is made for tests and takes no PIN.

## Unlock without a connection

A copy of the account's key records is in `shared_prefs/key-records.xml`, encrypted by its own Keystore key
(`KeyRecords.kt` and `KeyRecordCopy.kt` in `core`, `PreferencesKeyRecordStorage.kt` in `supabase`). The rules are in
`docs/reference/client-contract.md`, "The copy of the key records".

- Each read of the account that the server answers updates it. A sign-out deletes it with its key.
- After an unlock from it, `AuthGateway.beforeRequests` holds back every request until the account has been read
  and compared. A new kind of request must go through `AuthSessions.send`, or call `beforeRequests` itself.
- `OfflineUnlockTest` in `core` has the cases, `KeyRecordStorageTest` in `supabase` the storage and the order of
  requests, and `OfflineUnlockNotesTest` in `app` the notes and the background send.

## The Supabase project

A build signs in only when it knows a Supabase project. Without one the app says "Not
configured" and makes no network call, which is how CI builds it. Put both values in
`android/local.properties`, which is not committed:

```properties
yidhan.supabase.host=YOUR-PROJECT-REF.supabase.co
yidhan.supabase.anonKey=the anon (public) key
```

They are in the Supabase dashboard, under Project Settings > API. The host has no `https://`.
The environment variables `YIDHAN_SUPABASE_HOST` and `YIDHAN_SUPABASE_ANON_KEY` win over the
file. Use a test account, not your real one.

The tests in `supabase/` never reach a network. `LiveServerTest` opens one real WebSocket, to a
server it starts on the same machine. `RecordingServer` is a Supabase project in
memory, its auth server and tables, behind the real gateway. It records every request and
refuses any that is not on its list of reads, so a test fails when signing in, unlocking or
loading the library writes something. `VaultWriteTest` allows writes, for the migration, the
key-check upgrade and a recovery's new passphrase.
Its `account_vaults` has the rules of the real table (`add_account_vaults.sql`): the column grants, the
triggers, `23505`, and no row for a stale revision.
`AccountSetupTest` allows the one write of a new account and the marker after it, and `AccountDeletionTest` the
deletion calls.

## The test account

Only one account can edit notes in the Android app: the test account. Every other account
reads. Put its user id (Supabase dashboard > Authentication > Users) in
`android/local.properties`, or in `YIDHAN_TEST_ACCOUNT_USER_ID`:

```properties
yidhan.testAccount.userId=00000000-0000-0000-0000-000000000000
```

It is empty in the repo and in CI, so a CI build edits for nobody. `EditingPermission` in
`core/store` holds the check and the switch for every account, which is off. The local store
asks it again before it opens a file and before every write. Letters follow it too: sharing a note is
a write to the server.

That account's library is read from the local store. `SyncedNotes` in `app/library` has the list of
what syncs, and when. While the app is open and online, changes from other devices show by
themselves. In the background and while locked, `SendWorker` sends what waits, through WorkManager.
Every other account reads the server, stores nothing and has nothing sent.

A change that the server refuses, or fails on five times, is **blocked**. No sync sends it again by
itself. An unlock, a manual refresh and **Retry blocked changes** each try it once more. The line with
that button is at the top of the library and of the open note (`SyncLine` in `core/sync`).

**Sign out** deletes that account's files from the phone: `notes-<user id>.sqlite` and
`kept-words-<user id>`. When something in them is not on the server, it asks first. A session the
server ended asks nothing, so it keeps whatever was not sent.

**Let go of Yidhan** signs out too, so it asks the same before the password or the code. **Let go
anyway** deletes the files once the server has the request. Signing in again and choosing **Stay** keeps
the account, not what was unsent.

An account set up on Android gets the two starter notes only if it may edit. Until the switch is on,
that is the test account alone. Every other account ends its setup with an empty library. It does not
get them later either.

### Try editing on an emulator

1. Make a test account on the web, with two or three notes in it. Centre a paragraph in one.
2. Put the project and the account's user id in `android/local.properties` (above and **The
   Supabase project**). Run the app on an emulator (**Run on the emulator**), sign in and unlock.
3. Open one of the others. The formatting bar is at the bottom, on the keyboard when that is
   open. Type, and wait a second: **Saved here**, then **Synced**. Open the note on the web and
   compare. The bar's buttons, a link, an undo and a list inside a list should all arrive.
4. Tap **+** in the library, type a note and go back. It is on the list, and on the web.
5. Open the note with the centred paragraph and edit it. The paragraph is still centred on the web.
6. Turn on airplane mode, edit a note and go back. The library has the new words. The line in the
   note said **Saved here**, never **Synced**. Turn it off and choose **Refresh**: the web has them.
7. Leave a note open on the emulator and edit it on the web. In the emulator lock and unlock, and
   open it: the web's words are there.
8. Put more than 200 characters in a title. **Not saved** shows. Back asks before it leaves. Choose
   **Stay**, put the app in the background, open it from the recent apps and turn the emulator: the
   words are still there. To lock with the title still too long, set **Lock after idle** to 15 minutes
   and leave the app in the background that long. After the unlock the note opens by itself with
   those words.
9. Edit the same note in airplane mode and on the web, then refresh with the network back. Opening
   the note asks which version to keep. The other one becomes a note of its own.
10. Hold a note in the library: pin it, then delete it and choose **Undo**. In a note, the menu at the
    top right does the same and has **Tags**. Make a tag, filter by it in the row over the search field,
    and hold its name there to rename or delete it. Delete a note right after typing in it, then restore it
    from **Faded notes** in the library's menu: the last words are there. The web has all of it.
11. In the note's share menu choose **Copy as text** and paste it in another app.
12. In Settings, make an **Encrypted backup** and save it. Restore it on the web, and a web backup here.
    Restore the same file again: no note is added. Try a wrong passphrase, and lock the app while the
    file screen is open.

### Try a letter on an emulator

**Share as letter** is in a note's share menu, for the account that may edit and only in the editor.
The link always goes to `https://yidhan.vercel.app` (`LetterLink.ORIGIN`), whatever the build. This check
writes to the real project, so use the test account and made-up text. No agent runs it.

1. Do steps 1 and 2 of **Try editing on an emulator**. Give a note a title, a heading, a list and two
   tags on the web.
2. On the emulator open the note and wait for **Synced**. Share > **Share as letter**. Tick **Include note
   title in link**, leave 7 days and choose **Create share link**.
3. Turn the emulator: the link is still there. Open the recent apps: the app's picture is blank.
4. Choose **Copy**, and paste the link into a browser where nobody is signed in. A private window will do. The letter
   opens with the same title, words and tags. The address has the title's words, then `#k=`.
5. Choose **Share**. Android's share sheet opens. Press Home with the sheet open, then look at the recent apps:
   the link is in no picture. Go back to the app.
6. Choose **Done**, then **Share as letter** again. It says that the note is shared and cannot show the link.
   **Make a new link**, open the new one, and reload the first: it says that the letter is not there.
7. Choose **30 days**. The date changes, and no error shows.
8. Edit the note in airplane mode and choose **Share as letter**. It could not load the status. Turn airplane mode off,
   choose **Try again** and wait a moment: the note syncs, and a new link can be made.
9. Choose **Stop sharing** and reload the letter in the browser: it is gone. On the web, the note's share
   dialog offers a new link.

### The two-device test

The owner decides on the editing switch after this test. It takes an emulator and the web app in a
desktop browser, signed in to one test account. Never use your real account. Use made-up text only.
Write the date and what failed under each part. The first run is not finished:

**2026-12-26, API 37 emulator, debug build of `e0a2ec4`.** No words were lost so far.

- Part 1: passed. Step 6 was done on 2026-12-27: locked and offline for 77 minutes, then online and still locked. The word
  reached the web, the app was still signed in, and the notes opened with the passphrase.
- Part 2: steps 1 to 3, 5 and 6 passed. Step 4 found a bug. B was faded and then deleted for good on the web,
  and the emulator said it was only faded. "Keep this" still brought B back. Fixed in #477, and
  right when tried again on 2026-12-27. It did not ask about C. That is right when the web's fade arrives after the
  emulator's words (`FadeOrderTest`).
- Part 2, step 5: after "Keep both", the web's version of E stays in Faded notes, because E was deleted on
  the emulator. The copy is in the library.
- Part 4: passed, except step 4. The second account was skipped, at the owner's choice.
- Part 5: passed on 2026-12-27. After a rotation and after a theme switch no letter was lost, but the cursor went
  and the keyboard closed. Fixed in #479, and right when tried again. A fade on the web took 5 seconds to show: the web
  does not send it at once (#480).
- Part 6: passed.
- Part 7: 1,000 notes load, and an edit at the end of the 300,000-character note arrives. Its slowest frame took
  about 1.8 seconds. Typing during the first download stayed smooth. The title of a
  new note moved down at its first save. Fixed in #482, and right when tried again.
- Part 8: passed. The word was in no file of the app, and in the log only where the test's own commands put it.
- Part 10: steps 1, 3 and 6 passed. Not tried: step 2, the old passphrase in airplane mode (step 4), and the
  fingerprint (step 5).
- Open: once, offline, a note said "Synced" with a word on screen that the web did not have. Later it said
  "Saved here". It did not happen again. The cause is not proven. #485 fixes one order that gives the same symptom (two
  copies of the app on top of each other, which `am start -n` can make) and compares the words themselves. Tried
  again on 2026-12-27 with two and three copies open: "Saved here" offline and "Synced" online each time, and the web
  had the same words. The exact order from `SecondScreenTest` was not repeated by hand.
- Open, on the web: the label of an open note went from "Synced" back to "Saved here" with no typing. Seen once.
- Fixed, on the web: on 2026-12-27 a new sign-in in an incognito window showed 1 note of more than 1,000, also after a
  reload. Safari showed them all, so the server has them. #488 fixes one cause that fits (a sync after the session has
  ended) and repairs such a browser at its next sync. With #488 live, all the notes came back.
- Part 3 is skipped: there is no Supabase project for tests. Part 9 and the API 28 run are not done.
- To open the app with `adb`, use `am start -n com.yidhan.app/.MainActivity`. The debug build has a second
  launcher screen, the gallery.

**Parts 1 to 4 matter most.** They are where words could be lost. Run every part twice: on an API 28
image and on a recent one, such as API 37. If time is short, run parts 1 to 4 on both and the rest
on one.

Set up:

0. The database must have had `add_account_vaults.sql`, and the web must be the version that reads it
   (#400). Otherwise the phone opens no account, and parts 9 and 10 cannot pass.
1. Make a test account on the web, and a second one for part 4. Put six short notes in the first, A to
   F. Start each with its letter, and put the word `zorvintel` in all of them for part 8.
2. Do step 2 of **Try editing on an emulator** with the first account's user id.
3. Airplane mode is in the emulator's quick settings: swipe down from the top. `adb` is in the SDK's
   `platform-tools` folder. To take the web offline, open the browser's dev tools, Network, Offline.

**Part 1. Offline, and an app that Android ends**

1. Open A and wait for **Synced**. Turn on airplane mode and edit A. It says **Saved here**, never
   **Synced**. Go back. Pin B, put a new tag on C, and delete D.
2. Edit A once more, press Home, and one second later run `adb shell am kill com.yidhan.app`. Turn
   airplane mode off and do not open the app. Within a few minutes the web has all of it: both edits, the
   pin, the tag, and D in Faded notes. Android chooses the moment.
3. Open the app and unlock. A says **Synced**, and nothing is there twice. On the web A has the same
   paragraphs, lists and bold. Open and close it there without an edit: nothing changes on the emulator.
4. Repeat steps 1 and 2 with one edit, and choose **Lock now** before Home. The edit still arrives.
5. Repeat them with one edit and `adb shell am force-stop com.yidhan.app`. Nothing is sent until you
   open the app. Then the edit arrives, before you unlock.
6. Set a PIN on the emulator. Turn on airplane mode, edit A, press Home and lock the emulator with its power
   button. Wait more than an hour, so that the sign-in's token runs out. Turn airplane mode off and leave the
   emulator locked: from the lock screen's quick settings, or on API 30 and later with
   `adb shell cmd connectivity airplane-mode disable`. Within a few minutes the web has the edit. Open the
   app: it is still signed in.

**Part 2. The same note on both**

1. Open A on both and take both offline. Write different words on each. Bring the web back first, then
   the emulator. The emulator asks which version to keep.
2. Choose **Not now**. Pin A on the web and wait two minutes in the emulator's library: it does not ask.
   Choose **Refresh**: it asks.
3. Leave the question open and edit A on the web once more. Choose **Keep this** under
   **This device**. It does not go over words you have not seen: it shows the web's newest words and asks
   again. Choose the same. The web's words are now a note of their own, on both.
4. Turn on airplane mode and edit B and C. On the web delete B for good, and move C to Faded notes. Wait until
   the web has sent both. Turn airplane mode off. The emulator asks about both, one after the other.
5. Turn on airplane mode, edit E and delete it. Edit E on the web. Turn airplane mode off and
   **Refresh**: it asks, though E is in the trash. Choose **Not now**, open **Faded notes** and choose
   **Delete permanently** for E. It is not deleted: the question opens again. Keep both.
6. Type in F on the emulator and stop in the middle of a word. Delete F from its menu at once. In Faded
   notes it has the last letters. Restore it. Then delete it on the emulator while you type in it on
   the web. The web's words are in the faded note, or the web asks.

**Part 3. A blocked change**

**Only on a Supabase project made for tests. Never on the production project: this stops every user's
edits from being saved.** Without such a project, skip this part. `RetryBlockedShouldNotFireTest` runs
the same steps against a server in memory.

1. In the test project's SQL editor, run `revoke update on public.notes from authenticated;`.
2. Edit A on the emulator and pin B. The note and the library say that 2 changes are blocked.
3. Choose **Retry blocked changes**. They are blocked again, and the app does not keep trying.
4. Choose **Sign out**. The question says that some changes are blocked. Choose **Cancel**.
5. Run `grant update on public.notes to authenticated;`. Wait two minutes: nothing is sent. **Retry
   blocked changes** sends both, and the line goes. Repeat steps 1, 2 and 5 with a lock and an unlock in
   place of the button, and once with **Refresh**.

There is no way to do this from the phone alone. One way without SQL, which nobody has tried yet: in the
test project's API settings, take `public` out of the exposed schemas, and put it back after. Reads fail too then.

**Part 4. Sign out, and a second account**

1. With nothing unsent, sign out. It asks nothing. Then
   `adb shell run-as com.yidhan.app ls databases files` shows no name with the account's user id in it.
2. Sign in, turn on airplane mode, edit a note and sign out. It says that one note has changes.
   **Cancel** keeps you signed in, with the edit there. Sign out again and choose **Sign out anyway**.
   Turn airplane mode off, sign in and unlock: the note is as the web has it.
3. End the session from outside, with an edit unsent. Sign in on the web first: a sign-out on the emulator ended
   the web's session too, and signing out of a dead one ends nothing. Turn on airplane mode on the emulator and
   edit a note. Sign out on the web, which ends every session of the account. Set the emulator's clock two hours
   ahead, or further ahead than in any earlier try, or the app still trusts its token. Turn airplane mode off and
   open the app. It shows the sign-in screen. Set the clock right again.
4. Sign in as the second account. It shows nothing of the first, and the edit is not on the web.
5. Sign out and sign in as the first account. The edit is there and arrives on the web.
6. Make a conflict in B, as in part 2, and choose **Not now**. In Settings choose **Let go of Yidhan**, then
   **Let go**. It says that one note has changes. **Cancel**, then open B: it still asks which version to keep.
   Choose **Not now**.
7. Do the same and choose **Let go anyway**, then give the password. The app signs out, and the `adb` command of
   step 1 shows nothing of the account. Sign in again, choose **Stay** and unlock: B is as the web has it. Do not
   leave this step out half way: without **Stay** the test account is deleted after 14 days.
8. With nothing unsent, **Let go** goes straight to the password. Choose **Cancel**.

**Part 5. The screen**

1. Type half a word, turn the emulator, and type the rest. Do it again and switch the dark theme with
   `adb shell cmd uimode night yes`, or in Developer options on API 28. No letter is lost or doubled.
2. Leave the library open. On the web make a note, edit it and fade it. Each shows within a few seconds.
   Open a note on the emulator, type nothing and edit it on the web: the new words show.
3. Leave the app open for ten minutes, then edit a note on the web. It shows within a minute.
4. Choose **Refresh** and lock at once. Unlock. Nothing is there twice, and new edits still sync.

**Part 6. The clock**

1. In the emulator's date settings turn off the automatic time and set the clock a day ahead. Edit a note
   on the emulator, then on the web, then on the emulator, and wait each time until it has arrived. It
   never asks which version to keep.
2. Do the same with the clock a day behind. Then turn the automatic time on again.

**Part 7. Many notes, and a long one**

1. Make a file with 999 notes and one of 300,000 characters, and import it on the web:

   ```bash
   node -e 'const at = new Date().toISOString(), note = (title, content) => ({ title, content, tags: [], pinned: false, createdAt: at, updatedAt: at });
   const notes = Array.from({ length: 999 }, (_, i) => note(`Made-up ${i}`, `<p>${"some words ".repeat(200)}</p>`));
   notes.push(note("Long", "<p>" + "ten letter ".repeat(27273) + "</p>"));
   console.log(JSON.stringify({ version: 1, exportedAt: at, notes, tags: [] }))' > many-notes.json
   ```

2. Clear the app's data in Android's settings, sign in and unlock. As soon as the first notes show, or with
   **+** while it still loads, open a note and type without a stop until the sync has ended. The typing does
   not stall, and every letter is there. Then all the notes are there.
3. Open **Long**, type at its end and go back. The words arrive on the web.

**Part 8. Traces**

Nothing readable may be left on the phone. Lock the app. Both of these find nothing:

```bash
adb shell run-as com.yidhan.app grep -rl zorvintel .
adb logcat -d | grep -i zorvintel
```

**Part 9. A new account**

1. Sign up on the web with a third address, and stop before you choose a passphrase. Put its user id in
   `local.properties` in place of the first, and run the app again.
2. Sign in on the emulator, save the six words and type the two it asks for. The library opens. Both
   starter notes are there, with the welcome pinned, and on the web, which opens with the same
   passphrase. Then make a recovery key in Settings. It opens the notes on the web too.
3. In the Supabase dashboard, `account_vaults` has one row for this user, with `revision` 1. Under
   Authentication > Users, the user's metadata holds `"encryption_salt": "moved"`.
4. The other way round: sign up on the web with a fourth address and finish the setup there. Put that user id
   in `local.properties`, run the app again and sign in. It asks for the passphrase, never for a setup, and
   that passphrase opens the notes.

**Part 10. Unlock without a connection**

1. Unlock with a connection and wait for **Synced**. Turn on airplane mode, run
   `adb shell am force-stop com.yidhan.app`, open the app and enter the passphrase. The library opens, and says
   that you are offline. Edit A: it says **Saved here**, never **Synced**.
2. Press Home, run `adb shell am kill com.yidhan.app` and turn airplane mode off. Do not open the app. Within a few
   minutes the web has the edit.
3. Do step 1 again. Then change the passphrase on another device: in a private browser window sign in, choose
   **Use your recovery key** (the test account needs one), and set a new one. It goes into `account_vaults`,
   where the emulator reads it at the next contact. In the emulator type two more words in A and do not leave the note. Turn
   airplane mode off. The app locks and says that the passphrase was changed on another device.
4. The old passphrase is refused, now and in airplane mode. The new one opens the notes, and the web has the two
   words.
5. Do steps 1 and 3 once more with the fingerprint on. After the lock there is no fingerprint button until you turn
   it on again.
6. Sign out, turn on airplane mode and open the app: it shows the sign-in screen.
   `adb shell run-as com.yidhan.app cat shared_prefs/key-records.xml` has no `sealed_records`, or there is no such file.

If all of it passed, `EditingPermission.realAccountsMayEdit` can be turned on. `EditingPermissionTest`
pins it, and changes in the same commit.

## Local tables

`store` keeps one SQLite file per user, `notes-<user id>.sqlite`, through SQLDelight. It holds
ciphertext only. The tables have the iPhone's columns (`StoreSchema.swift`), and
`LocalNoteDatabaseTest` reads that file and fails when the two differ.

- Write SQL for SQLite 3.22, which Android 9 has: no `STRICT`, no `ON CONFLICT DO UPDATE`, no
  JSON functions. The SQLDelight dialect (3.18) refuses newer syntax, but not a function the
  phone lacks. The tests cannot catch that either: their SQLite is newer.
- A save and a tap on the main thread wait for whatever transaction is open, also one that only reads.
  So a pull stores its rows in steps of a few milliseconds (`applyPull`), and reads what waits here
  again in each one. A read of the whole library is no transaction. A change of many rows goes through
  `SyncedNotes.changeMany`, off the main thread. Reads do not wait, because the file is in WAL mode.
  `PullWaitDeviceTest` logs how long a save and a tap wait: `adb logcat -s PullTiming`, or the CI step
  **Show the timings**.
- Once a build with these tables is on someone's phone, change them only with a numbered
  migration: `1.sqm` beside the `.sq` files, and the same change in the `CREATE TABLE`.
- Most tests run on the JVM's SQLite. `AndroidDatabaseTest` opens real files with the Android
  driver, on Robolectric.
- `SyncSelfCheck` is the twin of the iPhone's `-SyncSelfCheck`, for the store and the sync
  engine. `SyncSelfCheckTest` runs it on the JVM, and `SyncSelfCheckDeviceTest` on CI's
  emulators, where Android 9 has SQLite 3.22. By hand, with one device connected:
  `./gradlew :store:connectedDebugAndroidTest`.
- What both runs share, such as `FakeNoteServer` and `TwoDevices`, is in
  `store/src/sharedTest`. No name there can hold a space: Android 9 cannot load it.

`SwiftStoredRowsTest` saves the notes in `swift-stored-rows.json` with the iPhone's keys, IVs
and times, and must store the iPhone's rows and queue. The web's tests read the same file.

## Run on the emulator

1. Install [Android Studio](https://developer.android.com/studio) and open the `android/`
   folder, not the repo root. Let it sync; it installs the missing SDK packages.
2. Tools > Device Manager > add a virtual device. Pick a Pixel and an API 37 image. Add a
   second one with an API 28 image to check the oldest supported Android.
3. Choose the device in the toolbar and press Run. The app shows the leaf mark, then the
   sign-in screen, or "Not configured" (**The Supabase project**).
4. Dark theme: in the emulator, Settings > Display > Dark theme. The page and the leaf
   change colour; the sun does not.

Without Android Studio's build: download `yidhan-debug-apk` from the Android workflow run
on GitHub, unzip it, and drag the `.apk` onto the running emulator. CI signs each build
with a new debug key, so uninstall the last one first.

## Run on a phone

The owner has no Android phone. On one: Settings > About phone, tap Build number seven
times, then Developer options > USB debugging. Connect it and press Run.

## Debug gallery

Debug builds install a second icon, **Yidhan gallery**, for screens checked by eye. They
live in `android/app/src/debug/`, so release builds do not have them. Add one to `entries`
in `GalleryActivity.kt`; the note renderer's are in `RendererSamples.kt`, the sign-in and
unlock screens in `SessionSamples.kt`, the library in `LibrarySamples.kt`, settings in
`SettingsSamples.kt`, the conflict screen in `ConflictSamples.kt`, "Share as letter" in `LetterSamples.kt`. Tests of debug
code go in `src/testDebug/kotlin`.

Tests that need Android itself, such as Compose layout, use Robolectric. Its first run
downloads one Android jar per version tested (100 to 200 MB each) to `~/.m2`. `RendererTest`
also draws every renderer sample, in light and dark, to PNGs in
`android/app/build/outputs/renderer-gallery/`, so a cloud session can look at them.
`SessionScreensTest` does the same in `session-gallery/`, and `LibraryScreenTest` in
`library-gallery/`, `SettingsScreenTest` in `settings-gallery/`,
`ConflictScreenTest` in `conflict-gallery/`, `LetterDialogTest` in `letter-gallery/`, and `NoteShareTest` a printed note's pages in `print-gallery/`.

Every window has `FLAG_SECURE`, the gallery's too, so a screenshot of the emulator or a phone
is blank. Use the PNGs above.

## Fonts

`app/src/main/res/font/` holds copies of the font files in `ios/Yidhan/Fonts/`, with their licences in `src/main/assets/licenses/`. After
`ios/scripts/build-fonts.py` writes new ones, copy them; `NoteFontsTest` fails until they
match.

## Cloud sessions

A cloud session can run everything above except the emulators, which need KVM, if its environment has the
SDK and its network allows these hosts:

| Host | For |
|---|---|
| `dl.google.com` | The SDK, the Android Gradle plugin, AndroidX |
| `services.gradle.org`, `downloads.gradle.org` | Gradle. The first redirects to the second |
| `repo.maven.apache.org`, `plugins.gradle.org` | Kotlin and other libraries |

Install the SDK (about 650 MB):

```bash
export ANDROID_HOME=/opt/android-sdk
mkdir -p "$ANDROID_HOME/cmdline-tools" && t=$(mktemp -d)
curl -fsSL -o "$t/tools.zip" https://dl.google.com/android/repository/commandlinetools-linux-17093898_latest.zip
echo "004febf4fc1c08a429c3a8bb9811ce5b48c69652  $t/tools.zip" | sha1sum -c -
unzip -q "$t/tools.zip" -d "$t" && mv "$t/cmdline-tools" "$ANDROID_HOME/cmdline-tools/latest"
"$ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager" "platform-tools" "platforms;android-37.1" "build-tools;37.0.0"
```

`ANDROID_HOME` must be set when Gradle runs, or `android/local.properties` must hold
`sdk.dir=/opt/android-sdk`.

Maven Central sometimes answers `429 Too Many Requests` to a cloud session, because many
sessions share one address. Gradle reports it as a plugin or library that "was not
found". Wait and run it again.

## Theme colours

`npm run theme:generate` writes the Android files with the web and iOS ones
(`scripts/theme-kotlin.ts`): `Theme.generated.kt` for Compose, and `theme_generated.xml`
in `res/values` and `res/values-night` for the window Android paints before Compose draws.
Use `Theme.colors.bgPrimary` inside `YidhanTheme`. Never type a colour into Kotlin or XML
by hand.

## The logo

`logo_sun.xml` and `logo_leaf.xml` in `res/drawable` hold the paths of `FULL_MARK` in
`src/components/logoPaths.ts`. `LogoPathsTest` fails if the web's mark changes; copy the
new paths in. The launcher icon's foreground comes from `npm run icons:generate`.

## Backups

Android must not copy the app's files to a Google backup or a new phone. The manifest
sets `allowBackup="false"`, and `data_extraction_rules.xml` (Android 12 and later) and
`backup_rules.xml` (Android 11 and earlier) exclude everything. `BackupPolicyTest` checks
all three.

## CI

`.github/workflows/android.yml` runs the theme and vector checks, the four commands above, the
release build and the device tests on Linux, and keeps the debug APK for 14 days. It runs on PRs to `main` and pushes to `main`
that touch `android/`, the shared fixtures, the web code the client contract covers, the
theme and logo sources, or the workflow. A docs-only change does not
run it. It is not a required check (`docs/setup/ci-workflow.md`, Path Filtering).
