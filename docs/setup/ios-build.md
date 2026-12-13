# iOS build

How to build, test and run the native iPhone app under `ios/`. The plan is
`docs/plans/2026-12-11-ios-swiftui-app-plan.md`.

## Layout

| Path | What it is |
|---|---|
| `ios/YidhanCore/` | Swift package: the crypto core (`Sources/YidhanCore/Crypto/`), then models, schema and sync as later milestones add them. Builds for macOS too, so its tests run with no simulator |
| `ios/Yidhan.xcodeproj` | The `Yidhan` app: SwiftUI, iPhone only, minimum iOS 17, bundle id `com.yidhan.app`. Links `YidhanCore` as a local package |
| `ios/Yidhan/` | App sources. The project uses a synchronized folder, so a file added here is in the target without editing `project.pbxproj` |
| `ios/Yidhan/Theme/Theme.generated.swift` | Theme colours, written by `npm run theme:generate`. Do not edit by hand |

The Capacitor Android app is separate. `capacitor.config.ts` points Capacitor's iOS path
at a folder that does not exist, so `npx cap sync` never touches `ios/`.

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

`YidhanCore` has one: libsodium, for Argon2id, through
[`jedisct1/swift-sodium`](https://github.com/jedisct1/swift-sodium) (ISC licence, by
libsodium's author). Only its `Clibsodium` product is linked, which is a prebuilt
libsodium 1.0.22; the Swift wrapper is not built. The package's last tag is from 2020, so
`Package.swift` pins a commit on `master` by revision. To move the pin, change the
revision, run `swift package resolve` in `ios/YidhanCore`, build the app once so Xcode
rewrites its own pin file, and commit both `Package.resolved` files. The vectors below
must still pass.

AES-GCM and HMAC come from CryptoKit.

## Golden vectors

The web and the iPhone app must produce the same bytes for every key, key check and
note. Two files under `ios/YidhanCore/Tests/Fixtures/` hold that, one for each direction.
Every secret in them is fake.

| File | Written by | Read by |
|---|---|---|
| `web-vectors.json` | `npm run vectors:generate` (`scripts/crypto-vectors.mjs`, which runs the code in `src/lib/` with fixed salts and IVs) | `WebVectorTests.swift` and `ShouldNotFireTests.swift`, in `swift test` |
| `swift-vectors.json` | `SwiftVectorTests.swift` | `src/lib/__tests__/swiftVectors.test.ts`, in `npm run test:run` |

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

## Theme colours

`npm run theme:generate` reads `src/themes/light.ts` and `dark.ts` and writes two files:
the generated block in `src/index.css` and `ios/Yidhan/Theme/Theme.generated.swift`. The
Swift side is `scripts/theme-swift.ts`. Every colour token becomes a `Theme` static that
follows the system appearance, for example `Theme.bgPrimary`. Tokens that are not
colours (weights, shadows, grain) are left out. The logo's marigold comes from
`src/components/logoPaths.ts` as `Theme.brandMarigold`.

After changing a theme file, run `npm run theme:generate` and commit both outputs.
`npm run theme:generate -- --check` fails if either file is stale; CI runs it.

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
  simulator build above, with no signing. Swift packages are cached.

It runs only on PRs to `main` and pushes to `main` that touch `ios/`, the web paths the
shared contract depends on, the Swift theme generator's inputs, or the workflow
itself. It is not a required check.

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

Unconfirmed. Xcode > Settings > Accounts: add the Apple ID. Then in the project, select
the `Yidhan` target > Signing & Capabilities, keep "Automatically manage signing" on (the
project already sets `CODE_SIGN_STYLE = Automatic`), and pick the team. Xcode writes the
team id into `DEVELOPMENT_TEAM` in `project.pbxproj`; commit that change.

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
