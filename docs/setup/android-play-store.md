# Android Play Store

What a Google Play submission needs: the data safety answers, the account deletion page, the store
listing, and the steps in order. Plan session K11-1 in
`docs/plans/2026-12-25-android-kotlin-app-plan.md`. Building is in `docs/setup/android-build.md`.
The checks on a phone are in `docs/setup/android-device-checklist.md`.

Written on 2026-12-26, from the code on `main` that day.

**About Google's rules.** Google's help pages (`support.google.com`) could not be opened from the
session that wrote this. Where a rule below says **search result**, it comes from the text a web
search returned for the linked page. Where it says **unchecked**, nothing was read. Read the linked
page before you rely on either. Form wording changes often.

## Before you submit

This blocks a submission, and makes an answer below untrue. It is not done.

1. **Editing is off for real accounts.** `EditingPermission.realAccountsMayEdit`
   (`core/store`) is `false`. Everyone but the test account can only read. The listing below is for
   the release in which it is on. The two-device test decides it (`docs/setup/android-build.md`,
   "The two-device test").
Done on 2026-12-26 (session X8):

- **Privacy policy link in the app.** Settings > About > **Privacy policy** opens `/privacy` in the
  browser. Google asks for one inside the app as well as in Play Console (search result:
  [User Data policy](https://support.google.com/googleplay/android-developer/answer/10144311)).
- **The privacy page** (`src/components/PrivacyPage.tsx`) covers the phone apps, and says which
  record stays after a deletion.
- **The deletion page.** `/support` has the heading "Delete your Yidhan account" (**Account
  deletion** below).

## What the app sends, keeps and does not have

| Fact | From |
|---|---|
| The only server the app talks to is the Supabase project in the build, over HTTPS and `wss`. Google and GitHub sign-in happen in the phone's browser. The letter link points at `https://yidhan.vercel.app`, and the app does not request it | `supabase/.../AuthApi.kt`, `SupabaseLiveServer.kt`, `core/letters/LetterLink.kt` |
| Email and password at sign-in; the account id in every row | `AuthApi.kt` |
| Passphrase setup writes salts, the wrapped key and key checks to the account. No passphrase, key or recovery key is sent | `supabase/.../SupabaseMetadataStore.kt`, `CLAUDE.md`, "Security invariants" |
| Note titles and text leave only as ciphertext. Tag names and colours, which note has which tag, pin state and timestamps are **plaintext** | `docs/reference/outbound-data.md` §1 and §2, `supabase/.../SupabaseNoteWriteServer.kt` |
| A letter is encrypted with a key of its own, which is only in the link | outbound-data §3, `SupabaseLetterServer.kt` |
| Account deletion sends the password or an emailed code | `supabase/.../SupabaseAccountDeletion.kt` |
| No analytics, ads, crash reporting or push messaging SDK. **No Sentry on Android** | `android/gradle/libs.versions.toml`; a search of `android/` for Sentry, Firebase, Crashlytics and analytics finds nothing |
| The app logs no request or response | `AuthApi.kt`; no `Log` or `println` call in `src/main` |
| On the phone: notes as ciphertext in SQLite; unsaved words as ciphertext in a file; the sign-in tokens in private preferences, encrypted by an Android Keystore key; a copy of the wrapped vault key, its salts and key checks, encrypted by a Keystore key of its own; settings in private preferences as plain text; with fingerprint or face unlock on, the vault key encrypted by another Keystore key | `docs/setup/android-build.md`, "Local tables"; `library/KeptWordsFile.kt`, `SessionStorage.kt`, `PreferencesKeyRecordStorage.kt`, `KeystoreSeal.kt`, `biometric/KeystoreBiometricStore.kt` |
| Nothing is copied to a Google backup or a new phone. Screenshots and the recent apps picture are blocked | `AndroidManifest.xml`, `SecureWindows.kt` |

Files that leave the app do so only when the user asks: an export (not encrypted, except the
`.yidhan` backup), a PDF, a print job, copied text, or a letter link.

## Permissions

Read from a release APK with `aapt2 dump permissions`. None shows a prompt to the user.

| Permission | Added by | Why |
|---|---|---|
| `INTERNET` | `supabase` manifest | Sync and sign-in |
| `ACCESS_NETWORK_STATE` | The app (and WorkManager) | Sync does not try without a network |
| `USE_BIOMETRIC`, `USE_FINGERPRINT` | `androidx.biometric` | Fingerprint or face unlock |
| `WAKE_LOCK`, `RECEIVE_BOOT_COMPLETED`, `FOREGROUND_SERVICE` | `androidx.work` | Sends queued changes in the background. The app starts no foreground service of its own |
| `com.yidhan.app.DYNAMIC_RECEIVER_NOT_EXPORTED_PERMISSION` | `androidx.core` | Internal to the app |

The manifest declares no foreground service type, so Play should ask for no foreground service
declaration (unchecked).

Read again after a dependency change:
`$ANDROID_HOME/build-tools/<version>/aapt2 dump permissions app-release.apk`.

## Native libraries and target API

- **16 KB pages.** Required from 2027-02-01 for apps with native code that target Android 15 or
  later ([Android's page](https://developer.android.com/guide/practices/page-sizes), read
  2026-12-26). The release APK passed `zipalign -c -P 16 -v 4`, and the `arm64-v8a` and `x86_64`
  libraries (argon2kt, `androidx.graphics.path`) are aligned to 16 KB.
- **Target API.** The app targets 37. New apps must target 36 or later from 2026-08-31 (search
  result: [target API level](https://support.google.com/googleplay/android-developer/answer/11926878)).

## Data safety form

Play Console > Policy > App content > Data safety. The question wording is **unchecked**.

Google's terms, as search results and third-party guides give them
([Data safety](https://support.google.com/googleplay/android-developer/answer/10787469)):
"collected" means sent off the phone; data that only the user and a chosen recipient can read
(end-to-end encrypted) need not be declared; data handled by a service provider for you, such as
Supabase, is not "shared". Confirm all three on the page.

### Questions about all data

| Question | Answer | From |
|---|---|---|
| Does the app collect or share user data? | Yes | The table above |
| Is all collected data encrypted in transit? | Yes | HTTPS and `wss` only; Android blocks cleartext by default at this target |
| How can accounts be created? | Username and password; OAuth (Google, GitHub) | The phone signs up by Google or GitHub only. Email accounts are made on the web |
| Can users request that data be deleted? | Yes, in the app and on the web | **Account deletion** below |
| Deletion URL | `https://yidhan.vercel.app/support` | **Account deletion** below |
| Independent security review | No | None has been done |

### Data types

Declare these. Each is **collected**, **not shared**, processed to stay (not ephemeral).

| Google's type | Required or optional | Purposes | Why |
|---|---|---|---|
| Personal info > Email address | Required | App functionality, Account management | Sign-in and the deletion code |
| Personal info > User IDs | Required | App functionality, Account management | Every row is owned by the account id |
| Personal info > Name | Optional | Account management | The app sends no name. Google or GitHub may give Supabase one at sign-in. Declaring it is the cautious answer. Check what your Supabase users table holds |
| App activity > Other user-generated content | Required | App functionality | Tag names and note metadata are plaintext. Notes and letters themselves are end-to-end encrypted |

Declare nothing else: no location, financial, health, messages, photos, audio, files, calendar,
contacts, web history, search history (search runs on the phone, in memory), app interactions,
crash logs, diagnostics or device IDs. Crash data that Google Play collects by itself (Android
vitals) is not the app's collection (unchecked). The Supabase project's server logs see IP
addresses, as any server does; the form has no data type for that (unchecked).

If Sentry or any other SDK is added, change this table first.

These are not the iPhone's answers (`docs/setup/ios-app-store.md`): Name is declared here.

## Account deletion

Play asks for a way to delete the account inside the app and at a web address that works without
the app. The web page must name the app or developer, show the steps plainly, and say what is kept
and for how long (search result:
[account deletion](https://support.google.com/googleplay/android-developer/answer/13327111)).

**In the app:** Settings > **Let go of Yidhan**, then the password or an emailed code. Deletion
runs after 14 days; signing in before then offers to stay. A daily server job does it
(`supabase/functions/process-account-deletions`).

**What is deleted:** notes, tags, letters and the account itself, with its email, name and vault
(`add_account_deletion_workflow.sql`; the vault table cascades).

**What is kept:** `account_deletion_audit` keeps the account id, the two dates, the attempt count
and the result, with no end date. Database backups that Supabase keeps expire on Supabase's own
schedule (unchecked).

**Also outside its reach:** error reports the web app sent to Sentry, some with the account id, and
Supabase's own logs (unchecked).

**The web address:** `https://yidhan.vercel.app/support`, heading "Delete your Yidhan account"
(`src/components/SupportPage.tsx`). It names Yidhan, gives the steps for the web, Android and the
iPhone, says what is deleted and what is kept, and says how to ask by mail without signing in. It
is a heading on the support page, not a page of its own. Whether Google wants its own page is
unchecked. Change the page when the deletion job, the record or the labels in Settings change.

## Store listing

**For the release in which editing is on for every account.** Do not publish it before that.

Every claim is from `PRODUCT.md`, `DECISIONS.md` or the Android code. Voice: `DESIGN.md`.
Limits (search results:
[listing](https://support.google.com/googleplay/android-developer/answer/13393723),
[graphics](https://support.google.com/googleplay/android-developer/answer/9866151)): name 30
characters, short description 80, full description 4,000.

**App name**

```text
Yidhan
```

**Short description**

```text
Notes whose titles and text are encrypted on your device before they sync.
```

**Full description**

```text
Yidhan is an app for writing and keeping notes. It works with the Yidhan web app: the same account, the same notes.

Private
Titles and text are encrypted on your phone before they are sent. We cannot read them. Your passphrase is never sent to us. If you forget it, your recovery key opens your notes. Without both, no one can open them.

Tag names, the dates a note was made and changed, and whether it is pinned are not encrypted.

Writing
Headings, bold, italic, underline, strikethrough, highlight, links, code, quotes, lists and checklists. Notes save as you type, also without a connection, and sync when you are online.

Finding
Search your notes, or filter them with tag:, is:pinned, before: and after:. Add tags and pin notes. Deleted notes stay in Faded notes for 30 days.

Locking
It can lock itself after 15 minutes or an hour in the background. You can unlock with your fingerprint or face.

Sharing and keeping
Share one note as a letter: a link that opens in a browser and ends after 1, 7 or 30 days. Export your notes as JSON or Markdown, make an encrypted backup, or print a note or save it as a PDF.

No ads and no tracking.
```

Do not add: that everything is encrypted, that tags are encrypted, images or attachments, or
shared editing. Check each
sentence against the build you submit.

**Other fields**

| Field | Value |
|---|---|
| Category | Productivity |
| Contact email | `anbs.dev@gmail.com`, the owner's choice for now (2026-12-26). `/support` and `/privacy` show the same one |
| Website | `https://yidhan.vercel.app`, or the custom domain if it is live |
| Privacy policy | `https://yidhan.vercel.app/privacy` |
| Contains ads | No |
| Price | Free |

**Graphics**

| Asset | Size | Note |
|---|---|---|
| App icon | 512 × 512 PNG | `public/icons/icon-512.png` is that size. Check it matches the launcher icon |
| Feature graphic | 1024 × 500, JPEG or PNG without alpha | Has to be made |
| Phone screenshots | At least 2 (unchecked), at most 8; 9:16, at least 1,080 pixels wide for the larger slots (search result) | Made-up notes only |

The app blocks screenshots (`FLAG_SECURE`), so the phone's own screenshot and `adb screencap` come
out black. Capture the emulator's window from the computer it runs on (unchecked).

## App access for review

Google's reviewers need to get in. Make a review account on the web with an email and password,
set its passphrase there, and add a few made-up notes. Never your own account. Fill the brackets
in Play Console only.

```text
Sign-in: email [review account email], password [review account password].
The app then asks for an encryption passphrase: [review passphrase].
Notes are encrypted on the device. The passphrase is never sent to us.
Library: after unlock. New note: +. Settings and account deletion: the menu at the top of the library.
Share as letter: a note's share menu.
```

Check each line against the build you submit.

## Other forms in App content

Owner's choices, all **unchecked**:

- **Content rating:** a questionnaire. The app has no content of its own and no way to see other
  users.
- **Target audience:** `PRODUCT.md` names high-school students and sets no age. Choosing an age
  group under 13 brings in Google's Families rules.
- **Ads:** none. **News, health, financial, government:** none of these.

## The owner's steps, in order

1. **Audience.** Choose the age groups. The contact address is chosen for now (**Store listing**). If
   it changes, change the listing, `/support`, `/privacy` and `/security` together.
2. **Play Console account.** $25 once (unchecked). A personal account made after 13 November 2023
   must run a closed test with at least 12 testers, opted in for 14 days in a row, before it can
   apply for production (search result:
   [testing requirements](https://support.google.com/googleplay/android-developer/answer/14151465)).
   Start finding testers now.
3. **Read `/privacy` and `/support`.** The code changes they needed are done (**Before you
   submit**). Agree to answer deletion requests that come by mail, because `/support` offers it.
4. **Server.** In the Supabase dashboard check that `com.yidhan.app://auth-callback` is a redirect
   URL, that the account deletion job is scheduled, and run
   `supabase/migrations/verify_migration_state.sql`.
5. **The two-device test**, then turn on editing (`docs/setup/android-build.md`).
6. **The signing key.** Android Studio > Build > Generate Signed App Bundle > create a new upload
   key. Keep the key file and passwords outside the repo, with a backup. Play App Signing keeps
   the app key and lets you replace a lost upload key
   (unchecked: [Play App Signing](https://support.google.com/googleplay/android-developer/answer/9842756)).
7. **Build** with the Supabase project in `local.properties` and no test account
   (`android-build.md`, "Release build"). Raise `versionCode` in `android/app/build.gradle.kts` for
   every upload.
8. **Create the app** in Play Console (`com.yidhan.app`; the package name cannot change later), and
   upload the `.aab` to **internal testing**.
9. **Device checklist** on the build from internal testing
   (`docs/setup/android-device-checklist.md`). It needs a phone. Record the run.
10. **App content:** privacy policy, app access, data safety, content rating, target audience, ads.
11. **Store listing** and graphics.
12. **Closed test** for 14 days, then apply for production.

## Before each later upload

- [ ] `versionCode` is higher than the last upload's.
- [ ] No SDK, permission or data field was added without a change to the data safety table.
- [ ] The Supabase project has every migration the build needs (`release-checklist.md`).
- [ ] `./gradlew :app:bundleRelease` built, and the minified app was signed in, unlocked and synced once.
