Status: SUPERSEDED
Last verified: 2026-12-11

# iOS native app

Superseded on 2026-12-11 by `2026-12-11-ios-swiftui-app-plan.md`: the iOS app is
built in SwiftUI, not as a Capacitor wrapper (`DECISIONS.md`, 2026-12-11).

How to ship Yidhan on the App Store as a Capacitor app, built from the same bundle as
the web app and the Android app. This covers roadmap items 84 and 105. It is a
proposal: nothing here is approved until it moves into the ACTIVE plan. The public
launch plan holds the one ACTIVE slot, so this waits for it to close or for a
`DECISIONS.md` entry that raises `MAX_ACTIVE_PLANS`.

A visual summary of this plan is published as a page in the app's design system. The
lists below are the same lists.

## The ask

1. Run the keyboard spike (item 84) now. It needs no other work and it decides
   whether the rest happens.
2. If the spike says go, fix the web code that assumes it runs on a web origin
   (M1). That work also fixes the Android app.
3. Then build the iOS project, polish it, and ship through TestFlight to the App Store
   (M2 to M6).

Effort is **days** (under a week), **weeks** (one to three), or **a month or more**,
as in `docs/roadmap.md`. The whole plan is about six to nine weeks of work after the
gates clear, plus Apple's review time.

## Approach

Wrap the existing React app in Capacitor 8 for iOS. Capacitor is already in the repo
for Android (`capacitor.config.ts`, `android/`, `@capacitor/network`). One codebase
keeps one encryption implementation, one sync engine and one test suite.

Rejected:

- **A SwiftUI rewrite.** It would mean a second implementation of the E2EE format
  (AES-256-GCM with AAD, the Argon2id-wrapped key pair, the recovery wrap) and of the
  sync engine's invariants. Two implementations of the crypto is two places to get it
  wrong. Revisit only if the spike finds the editor cannot work in WKWebView.
- **PWA only.** That is what iOS has today. Safari's install flow is hidden, and an
  installed PWA gets no share sheet target, no widgets and no Keychain. The PWA stays
  supported either way.

Record the choice in `DECISIONS.md` in the commit that makes this plan ACTIVE.

## Gates

From roadmap item 105. State as of 2026-12-10.

| Gate | State | Effect |
|---|---|---|
| Keyboard spike (#84) says go | Not started | Blocks M1 onward |
| Recovery key (#23 to #27) shipped | #23, #24, #26, #27 shipped 2026-11-08. #25 (passphrase change) waits on #136 | Proposal: drop #25 from this gate. Passphrase change is not iOS-specific, and the recovery key already covers a lost passphrase |
| Real-device browser pass (#81) recorded | Not done. Needs a real iPhone for an afternoon | Blocks M6. It is also the device checklist M6 reuses |
| "Items 1 to 22 shipped" | These numbers no longer name a clear set; the ledger has moved since #105 was written | Proposal: replace with "the public launch plan's **Now** list is closed" |

## Milestones

### M0 · Keyboard spike (item 84) · days

Needs a Mac with Xcode and one real iPhone.

- `npx cap add ios` on a throwaway branch. Load the current `dist/`.
- Measure, on device and in the simulator:
  - keyboard height tracking while typing at the bottom of a long note
  - text selection handles and the edit menu inside Tiptap
  - focus mode fade and the manuscript glow while scrolling
  - cold start time to an unlocked library
  - Argon2id unlock time (hash-wasm, module worker) against Safari on the same phone
  - IndexedDB survives an app kill, a reboot and a week of no use
  - `crypto.subtle` is available on the `capacitor://localhost` origin
- Try Google sign-in once, to see how it fails (see M1).
- **Done when** `docs/plans/2026-12-xx-ios-keyboard-spike.md` holds the numbers and
  a go or no-go. A no-go names the blocker and flips this plan to SUPERSEDED.

### M1 · Native-origin fixes · weeks

In the app shell the page origin is `capacitor://localhost` on iOS and
`https://localhost` on Android. Three things build URLs from `window.location.origin`
and break there:

| Where | What breaks | Fix |
|---|---|---|
| `src/components/ShareModal.tsx:172` | A letter link starts with `capacitor://localhost/s/…` and opens nowhere | A new `src/utils/appOrigin.ts`: `window.location.origin` on the web, the canonical web origin on native |
| `src/contexts/AuthContext.tsx:36`, `:46` | Google and GitHub sign-in redirect to the app origin, which the system browser cannot reach | PKCE flow on native. Open the provider in `ASWebAuthenticationSession`; return through `com.yidhan.app://auth-callback`; `@capacitor/app` `appUrlOpen` passes the code to `exchangeCodeForSession` |
| `src/contexts/AuthContext.tsx:65` | The password reset link points at the app origin | Use `appOrigin()`. Reset finishes on the web, which is fine for v1 |

Also in M1:

- **Export and backup.** `src/utils/exportImport.ts:273` downloads through
  `<a download>`, which WKWebView ignores. On native, write the file with
  `@capacitor/filesystem` and hand it to `@capacitor/share`.
- **Service worker.** WKWebView on a custom scheme has none. Make
  `serviceWorkerUpdates.ts` skip registration on native, so no code path waits for
  one. The `autoUpdate` invariant is unchanged on the web.
- **Boot.** A native start goes straight to the app shell. The landing shell in
  `index.html` and the public shell are for web visitors. Check that `appGate.ts`
  and `public/boot.js` already do this when there is a session, and that a first
  launch shows sign-in, not the landing page.
- **CSP.** `vercel.json` headers do not reach the app bundle. Decide whether native
  builds get a `<meta>` CSP (open question 3).
- **Supabase.** Add `com.yidhan.app://auth-callback` to the Redirect URLs. This is
  a dashboard change, done by hand, before the build that needs it.

The Android app has the same origin problem (`androidScheme: 'https'`). M1 fixes both
platforms; record what Android did before, from a device, in the PR.

**Done when:**

- A letter shared from the iOS simulator opens in desktop Safari and decrypts.
- Google and GitHub sign-in from the iOS simulator return to the app, signed in.
- An export from the iOS simulator reaches the share sheet as a file.
- Unit tests for `appOrigin()` and the `appUrlOpen` handler.

**Test where it should not fire:**

- On the web, `appOrigin()` returns the page origin, so preview deploys still share
  preview links.
- An `appUrlOpen` URL that is not the auth callback, or a callback with no code or an
  error, changes nothing and does not sign anyone out.
- A callback that arrives while the vault is locked, or while a modal is open, does
  not unlock or close anything.
- No share link, in any test, contains `capacitor://` or `localhost`.
- The web build still registers the service worker (`npm run e2e:sw`).

### M2 · iOS project · days

- `npx cap add ios`, committed. Swift Package Manager rather than CocoaPods.
- `capacitor.config.ts` gets an `ios` block: `backgroundColor` from the active theme's
  page colour, `contentInset: 'never'` (the CSS already pads by
  `env(safe-area-inset-*)`), `limitsNavigationsToAppBoundDomains` where it helps.
- App icon and launch screen from the existing assets in `public/icons` and
  `public/splash`, through `@capacitor/assets`. No white flash in either theme.
- Bundle id `com.yidhan.app`, the same as Android.
- `docs/setup/ios-build.md`: Xcode version, signing, how to run on a device.

**Done when** `npx cap run ios` opens the app in the simulator, signed out, with the
right icon and no white flash, in light and dark.

### M3 · Platform polish · weeks

| Area | Plugin | Done when |
|---|---|---|
| Keyboard | `@capacitor/keyboard` | The caret stays visible while typing at the end of a long note; the toolbar sits on the keyboard. Settings come from the spike's numbers |
| Status bar | `@capacitor/status-bar` | Text colour follows the theme and changes with it, with no flash |
| Haptics | `@capacitor/haptics` | A light tap on pin, delete and save-failed. Nowhere else (`DESIGN.md`: calm) |
| Share sheet | `@capacitor/share` | Export and "Share as Letter" use the native sheet |
| Safe areas | CSS only | No content under the notch or home indicator in portrait, on the smallest and largest supported iPhone |
| Network | `@capacitor/network` | Already used by `syncEngine.ts`; verify offline and online on device |
| Back gesture | none | Swipe from the left edge does not leave the app or lose a draft |

**Test where it should not fire:** haptics never fire on the web or on Android; the
keyboard plugin does not resize the library view; the status bar does not change
while a modal is open.

### M4 · Key storage on iOS · days

The web keeps keys in React state and `sessionStorage`, with "Remember this browser"
writing to `localStorage` when the user opts in. In WKWebView, `localStorage` lives in
the app container, unencrypted at rest apart from iOS data protection.

Proposal for v1: hide "Remember this browser" on native. Keys live in memory and
`sessionStorage` only, so a cold start asks for the passphrase. Item 106 (biometric
unlock, key in the Keychain behind Face ID) replaces this and is the first item after
launch.

**Done when** the option does not render on native, and a cold start after an app kill
shows the unlock screen.

**Test where it should not fire:** the option still renders on the web; an account
that remembered a browser on the web is not affected; auto-lock on native still clears
keys.

### M5 · CI · days

- A GitHub Actions job on a macOS runner: `npm run build`, `npx cap sync ios`,
  `xcodebuild` for the simulator. Runs on PRs that touch `ios/`,
  `capacitor.config.ts` or `package.json`.
- No signing in CI for v1. Archive and upload to TestFlight from Xcode by hand,
  recorded in `docs/setup/release-checklist.md`.

**Done when** a PR that breaks the iOS build fails CI.

### M6 · App Store · weeks (mostly waiting)

- Apple Developer Program membership ($99 a year).
- `PrivacyInfo.xcprivacy` privacy manifest, required for new apps.
- App Store privacy labels. Account email and user id are collected and linked to the
  user. Note content is stored only as ciphertext. Sentry crash data is diagnostics.
  Check each answer against `docs/reference/outbound-data.md`.
- Export compliance. The app uses encryption beyond HTTPS. Set
  `ITSAppUsesNonExemptEncryption` and answer Apple's questions; standard algorithms
  through the platform usually qualify for the exemption, but confirm it before the
  first upload (open question 2).
- Account deletion is already in the app. Confirm it works on iOS for all three sign-in
  methods.
- A review account with a passphrase, given to Apple in the review notes.
- TestFlight build passes the #81 device checklist.

**Done when** the app is live on the App Store, and the TestFlight build passed the
#81 checklist and the M1 failure scenarios first.

## Out of scope

Each has its own roadmap item and starts after this ships:

- Biometric unlock, key in the Keychain (#106)
- Widget, share extension, Siri Shortcuts (#137)
- iPad and landscape layout (#138). v1 runs on iPad as a scaled iPhone app.
- Passkey unlock inside the app. The passkey design keeps it web-only in v1.
- Opening `/s/*` letter links in the app through universal links.

## Risks

| Risk | What we'd see | Mitigation |
|---|---|---|
| The editor fights WKWebView's keyboard | Caret hidden, toolbar jumps | M0 measures it; no-go stops the plan |
| Argon2id is slow on older iPhones | Unlock takes seconds | M0 times it; parameters are in the vault, so a change is a migration, not a fork |
| App Review rejects for login options | Rejection under guideline 4.8 | Open question 1 |
| A native build ships before its Supabase redirect URL | Sign-in fails only in the app | M1's dashboard change goes in the release checklist |
| iOS clears WKWebView storage | Unsynced notes lost | M0 checks persistence; `useStoragePersistence` already treats native as granted, which the spike must confirm |

## Open questions

1. **Sign in with Apple.** App Review guideline 4.8 asks apps that offer a third-party
   login (Google, GitHub) to also offer one that limits data collection, such as Sign in
   with Apple. Email and password may be enough; it may not. Adding Sign in with Apple
   through Supabase is about a week. Decide before M6.
2. **Export compliance.** Does the encryption qualify for the exemption, or does it need
   a self-classification report? Decide before the first TestFlight upload.
3. **CSP on native.** Add a `<meta>` CSP to native builds, or rely on the bundle being
   local? Recommendation: add one that mirrors `vercel.json`.
4. **Gates.** Accept the two gate changes proposed above?

## When this ships

- `DECISIONS.md`: Capacitor over SwiftUI, and the M4 key-storage choice.
- `docs/roadmap.md`: remove #84 and #105.
- `docs/progress.md` and `src/data/changelog.ts`: one entry each.
- `README.md`: the iOS (Native) row moves from Planned to the App Store link.
