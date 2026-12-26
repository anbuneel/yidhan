# iOS App Store

What the App Store submission needs, as far as it can be prepared without the Apple
Developer Program membership. Plan item 105 in
`docs/plans/2026-12-11-ios-swiftui-app-plan.md`. Building, signing and TestFlight are in
`docs/setup/ios-build.md`. The device checklist is `docs/setup/ios-device-checklist.md`.

Written on 2026-12-14. The owner put off the membership that day (`DECISIONS.md`).

Anything about Apple's rules that could not be checked from files on this Mac is marked
**to confirm against Apple's current page**. Xcode 27.2's own definitions of the privacy
manifest (its property list editor, `DVTCorePlistStructDefs.dvtplugin`) were readable,
so the key names, reason codes, data types and purposes below are checked against them.
What each reason code *permits* is Apple's documentation, which was not read here.

## Privacy manifest

`ios/Yidhan/PrivacyInfo.xcprivacy`. The app target uses a synchronized folder, so the
file is copied into `Yidhan.app` with no `project.pbxproj` change (the build log shows a
`CpResource` step for it). It sits at the root of the built app:
`Yidhan.app/PrivacyInfo.xcprivacy`.

`ios/scripts/check-privacy-manifest.swift` checks the built app. CI runs it after the
simulator build (`.github/workflows/ios.yml`). It fails when the manifest is missing,
does not parse, differs from the source file, uses a key, category, reason code, data
type or purpose Xcode does not know, declares a category no linked code uses, or when
the code links a required-reason API the manifest does not declare. Run it by hand on a
Release build before an upload:

```bash
swift ios/scripts/check-privacy-manifest.swift <DerivedData>/Build/Products/Release-iphonesimulator/Yidhan.app ios/Yidhan/PrivacyInfo.xcprivacy
```

### Tracking

`NSPrivacyTracking` is false and `NSPrivacyTrackingDomains` is empty. The app has no
analytics, ads or crash reporting. Its only network destination is the Supabase project
named in the build settings (`YidhanSupabaseHost`, `ios/Info.plist`), plus the Google or
GitHub sign-in page in a browser sheet, and Apple's own services.

### Required-reason APIs

Found by reading the code and by listing the imported symbols and Objective-C selectors
of the built binary (`nm -u`, `otool -s __TEXT __objc_methname`), Release and Debug.
Every Swift package is linked statically, so the app binary holds all third-party code.

| Category | Reason | Code that needs it |
|---|---|---|
| `NSPrivacyAccessedAPICategoryUserDefaults` | `CA92.1` (read and write data only this app can access) | `AppSettings` keeps theme, text size and auto-lock in `UserDefaults.standard`: `ios/YidhanCore/Sources/YidhanCore/Settings/AppSettings.swift:129`, made at `ios/Yidhan/YidhanApp.swift:12`. `BiometricUnlock` keeps the Face ID setting and the install marker there (`ios/YidhanCore/Sources/YidhanCore/Biometric/BiometricUnlock.swift`), and `KeyRecordCopy` one flag for a delete that failed (`ios/YidhanCore/Sources/YidhanCore/Session/KeyRecordCopy.swift`), made at `ios/Yidhan/Session/SessionRootView.swift:23`. No app group, no shared suite |

Not declared, after checking:

- **File timestamps.** No app code reads file dates or sizes. One linked symbol is in
  the category: `fstat`, from libsodium's random-number code
  (`libsodium_la-randombytes_sysrandom.o` in swift-sodium's prebuilt
  `Clibsodium.xcframework`). It comes in with `sodium_init()` (`Argon2id.swift:43`).
  That object file also imports `open`, `read` and `close` and nothing date-related,
  which fits libsodium checking that `/dev/urandom` is a device. The C source is not
  in the package, so that use was not read. None of the four reason codes Xcode offers
  describes it. See open point 1. The check script lists it as a known gap and does
  not fail on it.
- **System boot time.** No `systemUptime` and no `mach_absolute_time` in the binary.
  The auto-lock timer uses `ContinuousClock` (`AppSession.swift`), which is not on
  Apple's list as far as the symbol scan shows (to confirm against Apple's current page).
- **Disk space, active keyboards.** No use in the code or the binary.
- `sysctl` is linked by Point-Free's issue-reporting package, to ask whether a debugger
  is attached (`BreakpointReporter.swift`). It is not one of the categories.

The debug-only code (`ios/Yidhan/Debug/`, `ios/YidhanCore/Sources/YidhanCore/Debug/`)
is inside `#if DEBUG` in every file, so it is not in a Release build. It uses
`UserDefaults` (already declared), `ContinuousClock` and `ProcessInfo.arguments`, none of
which adds a category. The symbol scan finds the same categories in the Debug and
Release builds. There is one manifest for both.

`YidhanCore` has no manifest of its own. It is this app's code, linked only into this
app, so the app's manifest covers it. A package manifest is for an SDK that other apps
link (to confirm against Apple's current page). Adding one would also add a resource
bundle and a `Package.swift` change for no gain.

### Collected data types

From `docs/reference/outbound-data.md` and from what the iOS code sends
(`ios/YidhanCore/Sources/YidhanSupabase/`). All three are linked to the user, not used
for tracking, and used only for app functionality.

| Type | Why |
|---|---|
| Email Address | Email sign-in (`SupabaseAuthGateway.swift`) and the account deletion code (`SupabaseAccountDeletion.swift`). outbound-data §4, §5 |
| User ID | The account id owns every note, tag and letter row, and names the realtime channels. outbound-data §1 to §6 |
| Other User Content | Tag names are plaintext (outbound-data §2). Note metadata is plaintext: pinned, created, changed, deleted (§1). Notes and letters go as ciphertext only (§1, §3) |

Not collected by the iOS app: name, phone, address, location, contacts, photos, health,
financial info, browsing or search history (search runs on the device, in memory),
diagnostics, crash data, usage data, device ID. See open points 2 and 3 for name and for
note ciphertext.

## Third-party code

Everything the app links, from `ios/YidhanCore/Package.resolved` (the app's own pin file
matches it). "Linked" was checked against the built app's object files. No pin was
changed for this work.

| Package | Pinned | Linked into the app | Ships a privacy manifest at that pin |
|---|---|---|---|
| swift-sodium (libsodium 1.0.22, prebuilt `Clibsodium.xcframework`) | revision `19d6edb` | Yes, the C library only | No. Not in the package, not in the xcframework |
| SwiftSoup | 2.15.0 | Yes | No |
| supabase-swift | 2.55.8 | Yes: Supabase, Auth, PostgREST, Realtime, Functions, Storage, Helpers | No |
| GRDB.swift | 7.12.1 | Yes | Yes, empty (no API, no data). Ships as `GRDB_GRDB.bundle` in the app |
| swift-crypto | 4.5.2 | Yes, the `Crypto` target. On Apple platforms it uses CryptoKit; no BoringSSL symbol is in the binary | Yes, empty. Ships as `swift-crypto_Crypto.bundle` |
| swift-http-types | 1.8.0 | Yes | No |
| swift-clocks | 1.1.1 | Yes | No |
| swift-concurrency-extras | 1.4.3 | Yes | No |
| xctest-dynamic-overlay | 1.13.1 | Yes: IssueReporting, XCTestDynamicOverlay | No |
| swift-issue-reporting | 2.1.2 | Resolved; its code is the same as the line above | No |
| swift-asn1 | 1.7.6 | No object in the build | No |

Apple keeps a list of commonly used SDKs that must ship a manifest and, as binaries, a
signature. Whether any of these is on it, and whether a prebuilt static library like
libsodium's needs a signature, is to confirm against Apple's current page. None of the
packages needs a pin move for a manifest today: the two that ship one are empty, and
the others' required-reason use is covered by the app's manifest or open point 1.

## Privacy label answers

App Store Connect > the app > App Privacy. The question wording below is from memory of
the form, to confirm against Apple's current page when it opens. Each answer comes from
`docs/reference/outbound-data.md` or from the iOS code, and matches the manifest.

1. **Do you or your third-party partners collect data from this app?** Yes. The account
   email, the account id and user content reach the Supabase project and are stored
   there.
2. **Data types.** Select:
   - Contact Info > **Email Address**.
   - Identifiers > **User ID**.
   - User Content > **Other User Content**.
   Leave every other type unselected (list under "Collected data types" above).
3. **For each of the three: purposes.** App Functionality only. Not analytics, not
   advertising, not personalisation. The app has no analytics or ad code.
4. **Linked to the user's identity?** Yes for all three. Every row belongs to the
   account.
5. **Used for tracking?** No for all three. No data goes to another company for ads or
   to a data broker. The manifest says `NSPrivacyTracking` false.

Where iOS differs from the web:

- **No Sentry on iOS.** The web can send crash and error reports when
  `VITE_SENTRY_DSN` is set (outbound-data §7). The iOS app has no crash reporting
  (plan, open question 2). So no Crash Data and no Diagnostics on iOS. If Sentry is
  added, the label, the manifest and the check change with it.
- **No Practice Space.** The web's demo notes stay in `localStorage` (§8). iOS has no
  demo path.
- **Realtime channels.** iOS opens three, named `notes-<id>`, `tags-<id>` and
  `note-tags-<id>` (`SupabaseRealtimeSource.swift:40`). outbound-data §6 lists two; the
  web code today opens three (`notes-changes`, `tags-changes`, `note-tags-<id>`). No
  new data type either way.
- **Sign-in.** iOS has email and password, Google and GitHub (169-2). No sign-up with
  email on the phone yet, and no Sign in with Apple (169-3, needs the membership).

## Export compliance

What the plan says: open question 1. The app ships libsodium's Argon2id, which is crypto
from outside the operating system. Apple asks for the French declaration when an app
uses standard algorithms from outside the OS and ships in France. Apple's page does not
say whether a key derivation function counts. The plan leaves the choice to the owner:
file the declaration, or leave France out of the first release.

What the app ships, checked in the built binary:

| Crypto | From | Used for |
|---|---|---|
| AES-256-GCM, HMAC-SHA-256, SHA-256 | CryptoKit (the OS), linked as `CryptoKit.framework` | Note, letter and backup encryption, key checks, the content hash |
| Argon2id (`crypto_pwhash`) | libsodium, statically linked | Deriving keys from the passphrase |
| TLS | The OS (`URLSession`, the realtime socket) | Every request to Supabase |
| swift-crypto | Re-exports CryptoKit on Apple platforms; BoringSSL is not linked | Pulled in by supabase-swift |

The project does not set `ITSAppUsesNonExemptEncryption` (`ios/Info.plist` has no such
key). `docs/setup/ios-build.md`, "5. Export compliance", has where App Store Connect
asks and how the key can carry the answer.

**Decision left to the owner:** the encryption answers in App Store Connect, the French
declaration or leaving France out, and whether to set `ITSAppUsesNonExemptEncryption`.
This doc does not decide them.

## Review notes

App Review needs a working account to see the app. Make a separate review account for
it. Never the owner's own account, and no real notes in it.

Before the account can show every feature, editing must be on for every account.
`EditingPermission.realAccountsMayEdit` is on, by the owner's decision on 2026-12-14
(`docs/setup/ios-build.md`, "The editing switch").

Template. Fill the brackets in App Store Connect only, never in the repo.

```text
Sign-in
- Email: [review account email]
- Password: [review account password]
- After sign-in the app asks for an encryption passphrase. Passphrase: [review passphrase]

Yidhan encrypts every note on the device before it is sent. The passphrase is never
sent to us. The account above holds a few sample notes.

How to reach each feature
- Library: shown after unlock. Search is the field at the top.
- Open a note: tap it. Type to edit; it saves by itself.
- New note: the pencil button at the top left of the library.
- Tags, pin, delete: a note row's menu, or swipe. Deleted notes are in Faded notes.
- Share as letter: in an open note, Share as letter. The link opens on the web.
- Settings: the library's menu > Settings. Theme, text size, auto-lock, Face ID,
  Export (JSON), and account deletion ("Let go of Yidhan").
- Lock: the padlock in the library > Lock now. Unlock asks for the passphrase again,
  or Face ID when it is on.
- Account deletion: Settings > Let go of Yidhan. It asks for the password, then
  schedules deletion in 14 days, with a way to cancel.
- Background mode "fetch": the app asks for one background refresh after the auto-lock
  time, to wipe the encryption key from memory. It sends and fetches nothing then.
```

Check each line against the build that is submitted. The pencil button
(`LibraryScreen.swift:159`) shows only when editing is on.

## Release checklist line: Sign in with Apple secret

Once Sign in with Apple ships (169-3), the client secret JWT in Supabase expires every
six months (plan, 169). Add it to every release:

- [ ] The Sign in with Apple client secret in Supabase was made less than five months
      ago. If not, make a new one from the `.p8` key and replace it before release.
      Record the new expiry date in the PR.

## What still needs the membership

In order. Every step is the owner's.

1. Join the Apple Developer Program.
2. Register `com.yidhan.app` and turn on signing (`docs/setup/ios-build.md`, "Signing
   and TestFlight", steps 1 and 2).
3. Sign in with Apple (169-3): the capability, an Apple Services ID and `.p8` key, the
   Apple provider in Supabase, the client secret, and the private email relay for the
   auth sender. Then the code exchange and revocation (169-4), which use the same key.
4. Settle export compliance (above).
5. Create the app record, archive and upload the first build, and install it from
   TestFlight (`ios-build.md`, steps 3 to 6).
6. Run `docs/setup/ios-device-checklist.md` on the TestFlight build, on two iPhones or
   two sizes, and record it.
7. Enter the privacy label answers, the privacy policy URL, and the review notes.
8. Submit for review.

## Open points for the owner

1. **libsodium's `fstat`.** The binary links `fstat`, a file-timestamp API, through
   libsodium's random-number code. No reason code fits a check that `/dev/urandom` is a
   device. Choose before the first upload: declare File Timestamp with the closest code
   and say why in the review notes; or ask upstream (swift-sodium) for a manifest; or
   upload once and read Apple's answer (an upload scan names any missing category).
   To confirm against Apple's current page.
2. **Name from Google and GitHub.** The app never sends a name. When someone signs in
   with Google or GitHub, the provider gives Supabase a profile, which may include a
   name and an avatar URL. Whether that counts as Name collected by this app is to
   confirm against Apple's current page and against what the Supabase project stores.
3. **Note ciphertext.** Notes leave the device only as ciphertext the server cannot
   read. Whether Apple counts end-to-end encrypted content as collected is to confirm
   against Apple's current page. The answer above includes Other User Content either
   way, because tag names and note metadata are plaintext.
4. **Privacy policy URL.** The web has `/privacy` and `/support` pages. Check they
   describe the iOS app before submission, and use the custom domain if it is live
   (#157).
5. **Sign in with Apple.** The app offers Google and GitHub. Apple's guideline on
   third-party sign-in likely requires Sign in with Apple as well (to confirm against
   Apple's current page). 169-3 is in the plan and waits on the membership.
6. **outbound-data §6** lists two web realtime channels; the web code has three. The
   doc's owner should fix it; it changes no label answer.
