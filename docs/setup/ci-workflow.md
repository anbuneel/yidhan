# CI Workflow

## Overview

Yidhan uses GitHub Actions for continuous integration. `scope` decides in a few seconds
which of the longer jobs run. `fast-checks`, `contract-checks` and `audit` start at once and
always run. `full-tests`,
`database`, `service-worker`, `perf` and `e2e` start as soon as `scope` answers, side by
side. `coverage` joins the unit shards' coverage, and `ci-passed` reports whether the whole
run passed. A newer push to a PR cancels that PR's older run. The diagram below predates
this and still shows `fast-checks` in front.

The iOS app has its own workflow, `.github/workflows/ios.yml`, which runs only when an
iOS-related path changes. See **iOS workflow** below. The Android app has
`.github/workflows/android.yml`; see **Android workflow**.

## Workflow Behavior

| Change | fast-checks | contract-checks | full-tests, coverage | database | service-worker, perf, e2e |
|--------|-------------|-----------------|----------------------|----------|---------------------------|
| PR: only Android files, iOS files and docs that no web test reads | Runs | Runs | Skipped | Skipped | Skipped |
| PR: those, plus unit-test files | Runs | Runs | Runs | Runs | Skipped |
| PR: anything else | Runs | Runs | Runs | Runs | Runs |
| Push to `main`: only docs and unread `ios/**`, with no undeployed web file since the last deploy | Runs | Runs | Skipped | Runs | Runs |
| Push to `main`: anything else (Android, undeployed web files, or unknown deploy) | Runs | Runs | Runs | Runs | Runs |

`scripts/ci-scope.mjs` holds the rule, and `src/test/ciScope.test.ts` tests it. The docs are
`docs/**` and root `*.md`, except `README.md` and `PRODUCT.md`, which tests read. The app
files are `android/**`, `ios/**` and the apps' own workflows (`android.yml`, `ios.yml`), except
those made or copied from the web's sources: the
generated theme files, the logo drawables and image sets, the launcher and app icons, and
the passphrase word lists. The unit-test files are `tests/contract-fixtures/**`,
`src/test/**` and `src/**/*.test.ts(x)`: the unit tests read them, the build leaves them out
and no browser suite opens them, so a PR that adds only those to the skipped set runs the
unit tests and the database job and skips the three browser jobs. Anything the rule does not
name runs everything: package files and workflow files among them. So does an empty file
list, or one git cannot give. If a new test reads a file from the skipped set, add that file
to the script.

A skipped web job is not a gap for the apps: `android.yml` and `ios.yml` run in full on that
pull request, and the merge to `main` runs the browser jobs. The same holds for a PR of
unit-test files: its merge runs the browser jobs. On a push to `main`, `scope` also checks
everything changed since the last deployed commit (`web-deploy-hook`). A docs-only or unread
iOS-only push skips `full-tests` and `coverage` only when no web file is pending since that
deploy; if an earlier web change failed unit tests (so it has not deployed), or the last
deployed commit is unknown or cannot be fetched, `full-tests` and `coverage` still run. An
Android merge runs them, and does not block later docs-only pushes from skipping them because
Android-only files are not web files.

## Workflow Structure

```
┌─────────────────┐
│   Push to main  │
│   or Open PR    │
│  (no filtering) │
└────────┬────────┘
         │
         ▼
┌─────────────────┐
│  fast-checks    │
│                 │
│  • docs sync    │
│  • typecheck    │
│  • lint         │
│  • lint:exports │
│  • build        │
└────────┬────────┘
         │
         ├──────────────────────┬──────────────────────┐
         ▼                      ▼                      ▼
    ┌────────────┐      ┌─────────────────┐   ┌─────────────────┐
    │ PR or tests│      │ service-worker  │   │      e2e        │
    │ needed?    │      │                 │   │                 │
    └────┬───────┘      │ • e2e:sw        │   │ • npm run e2e   │
         │ yes          │   (2 tests,     │   │   always runs   │
         ▼              │   real build)   │   │   + auth tests  │
┌─────────────────┐     └─────────────────┘   │   with secrets  │
│  full-tests     │                           └─────────────────┘
│                 │
│  • vitest       │
│    + coverage   │
└─────────────────┘
```

## Jobs

### fast-checks

Runs on every qualifying push/PR. Quick validation that catches most issues.

- **Docs sync check** - Verifies `AGENTS.md` is in sync with `CLAUDE.md` (`npm run docs:sync-agents:check`)
- **Type check** - `npm run typecheck`, which is `tsc -b`. It must stay `tsc -b`: the root
  `tsconfig.json` holds `"files": []` and only project references, so `tsc --noEmit` against
  it compiles zero files and always passes. The real coverage is `tsconfig.app.json`.
- **Lint** - ESLint plus the removed-plaintext-API guard
- **Unused exports** - `npm run lint:exports`
- **Build** - Production build verification

### contract-checks

Runs on every PR and push in parallel with `fast-checks` (not behind `scope`). Runs
`npm run contract:check`, which checks all six generated and contract fixture files:
`theme:generate -- --check`, `vectors:generate -- --check`, `note-html-corpus.mjs --check`,
`linkify-vectors.mjs --check`, `backup-restore-fixture.mjs --check` and
`markdown-export-fixture.mjs --check`. Takes about 3 minutes in CI (`note-html-corpus.mjs`
is most of it), so running it beside `fast-checks` avoids slowing `fast-checks`. Replaces
the duplicate `generated-files` jobs formerly in `ios.yml` and `android.yml`.

### audit

Runs `npm run audit:prod` on every PR and push, without waiting for `scope`. It fails on a
known high or critical vulnerability in a package the web app ships with, which blocks the
merge and the web deploy. It reads the lockfile and installs nothing. To clear it, run
`npm audit fix`, then `npm run check`. For an urgent deploy with no fix out yet, run
`deploy-web.yml` by hand, which skips CI.

Development packages do not fail it. npm cannot set one advisory aside, so one with no fix
would block everything. `.github/dependabot.yml` opens weekly update PRs for them, for the
production packages and for the actions. `parse5` is held at 8.0.0 on purpose
(`DECISIONS.md`, 2027-01-01), so a plain `npm audit` still lists it. Gradle and Swift packages are updated by hand.

### full-tests and coverage

`full-tests` is three shards, each on its own runner, unless `scope` skips them
(**Workflow Behavior**). Vitest shards by file, so a file that runs for minutes caps what sharding can do.
The note HTML contract is eight files for that reason: its tests are in
`src/test/noteHtmlContractSuite.tsx`, and each `src/components/noteHtmlContract.<n>.test.tsx`
runs one eighth of the cases. Notes with the same HTML load once, however many cases hold it.

Each shard runs `npm run test:coverage` with the thresholds set to zero and writes its
results as a blob (`.vitest-reports/`). `coverage` downloads the three blobs and runs
`vitest run --merge-reports --coverage`, which holds the thresholds in `vite.config.ts`
against the whole suite. So a PR that drops coverage below the floor is red before it
merges. `npm run check` does not hold the thresholds.

The `Decide which of the longer jobs run` step in `scope` makes the choice. It compares a
push with the commit before it and with the last deployed commit (`web-deploy-hook`), and a
PR's merge commit with `main`, and runs everything if any needed commit is unknown or cannot
be fetched. `coverage` is skipped with `full-tests`.

### ci-passed

One job that needs every other job. It always runs and always reports. It passes when each
job succeeded or was skipped by the scope rule, and fails on a failed, cancelled or
otherwise skipped job (`gateFailures` in `scripts/ci-scope.mjs`, tested in
`src/test/ciScope.test.ts`). It is the one check branch protection requires on `main`,
since 2026-12-26: a red suite blocks the merge, and adding or sharding a job needs no
settings change. Before that the required check was `fast-checks`, and a pull request
could merge with failing tests. Required checks guard pull requests only: admin
enforcement is off, so direct pushes to `main` bypass them.

It covers `ci.yml` only. `ios.yml` and `android.yml` are not required checks, so look at
them yourself before merging a change that runs them.

### database

Runs `npm run test:db`: migrations against a real Postgres 15 service, with
`supabase/tests/supabase-stand-in.sql` in place of Supabase's roles and `auth` schema. It
exists because the vault table's rules are about two devices writing at once, which needs
two connections. It gets no secrets. `npm run check` does not run it. To run it locally,
start any local Postgres and set `TEST_DATABASE_URL`; the tests refuse a host that is not
local, because they create roles and drop databases.

### service-worker

Runs `npm run e2e:sw` against a real production build. Unit tests cannot run a service
worker, and the main browser suite runs against the dev server, which produces none — so
the update path is untestable anywhere else. `registerType: 'prompt'` stranded clients on
an old build for months before this job existed.

### perf

Runs `npm run e2e:perf`, the timing harness (`docs/setup/perf-harness.md`), against a
production build under 4x CPU throttling, and uploads `perf-results/` as an artifact. It
fails only when a median passes a loose ceiling, set many times above a local run, so it
catches a step change, not drift. It is its own job so a missed ceiling never turns the
service worker guard red. It gets no E2E secrets, so the signed-in cases skip.

### e2e

The full browser suite, `npm run e2e`, on Desktop Chrome and Pixel 5: 650 runs on
2026-12-26. It runs on every push to `main` and on every PR that the scope rule does not
skip (**Workflow Behavior**), and a red spec fails the build.

**Four shards, each on its own runner** (`e2e (1/4)` to `e2e (4/4)`). Playwright splits the
tests between them by count, about 163 each, so the suite takes about 4 minutes of wall
time where one runner took 12. The total is written three times in the job (the matrix, the
name, `--shard`); `src/test/ciScope.test.ts` fails if they differ. `ci-passed` needs all four.

**Each shard has its own test account, or none.** Shard N reads `E2E_TEST_EMAIL_N`,
`E2E_TEST_PASSWORD_N` and `E2E_TEST_PASSPHRASE_N`. Two shards on one account would delete
each other's notes: `globalTeardown` removes what the account created since its shard
began. With some accounts set and not its own, a shard fails. The unnumbered secrets are
never passed to a test. As of 2026-12-26 no account is set, so CI runs no authenticated
test. See `docs/setup/e2e-testing-setup.md`.

**It is not gated on any secret.** `src/lib/supabase.ts` throws without a URL and anon
key, so the app cannot boot without them, but the unauthenticated half of the suite makes
no Supabase network call — so the job supplies `https://placeholder.invalid` and a
placeholder key when the secrets are absent. Measured on the commit that introduced this:
66 passed, 128 skipped, 0 failed against those placeholders — 33 of the 97 tests per
project need no credentials. A fork and a
first-time contributor's PR therefore get the same gating suite as the maintainer
(`DECISIONS.md`, 2026-09-08).

Real secrets, when set, override the placeholders. The tests using the `authenticatedPage`
fixture additionally need the shard's `E2E_TEST_EMAIL_N`, `E2E_TEST_PASSWORD_N` and
`E2E_TEST_PASSPHRASE_N`; without all three they skip cleanly. The passphrase is what carries the fixture past the
vault gate — every account is end-to-end encrypted, so sign-in alone reaches
`PassphraseUnlock`, not the library.

Each test account has to be provisioned by hand once, including creating its vault. The
fixture unlocks a vault; it will not create one. See `docs/setup/e2e-testing-setup.md`.

**The failure report is not uploaded from a credentialed run.** A Playwright report
embeds typed values in plaintext — the error-context attachment renders the password
field's value in its accessibility tree, and the trace carries it too — so a failing
authenticated test would publish the account password and the vault passphrase to anyone
who can read the run's artifacts. The upload is gated on the credentials being absent;
a credentialed failure prints a notice instead (`DECISIONS.md`, 2026-09-08). Do not
re-open that gate without a redaction step.

### iOS workflow (`ios.yml`)

A separate workflow for the native app under `ios/` (`docs/setup/ios-build.md`). Generated
theme and contract fixture freshness checks run in `contract-checks` in `ci.yml`.

- **`scope`** (`ubuntu-latest`): runs `node scripts/ci-scope.mjs --ios-build` (`needsIosBuild`)
  to decide whether the Xcode `build` job should run. It skips `build` when no changed file is
  under `ios/` or `.github/workflows/ios.yml` (for example, a contract-fixture-only PR), and
  fails open to run `build` on any error. `core-tests` does not wait for it.
- **`core-tests`** (`xcode-27` runner, Xcode 27.2 selected): runs `swift test` in
  `ios/YidhanCore` (with `SearchScaleTests` run alone after the parallel pass). It opens every
  web and Kotlin crypto vector, verifies `swift-vectors.json` and `swift-note-html.json` are
  current, and checks `src/data/passphraseWords.ts` and `src/components/PassphraseSetup.tsx`
  against the iOS copies. SwiftPM's clone cache (`~/Library/Caches/org.swift.swiftpm`) is
  cached, keyed on both `Package.resolved` files. The web side of `swift-vectors.json` is
  `src/lib/__tests__/swiftVectors.test.ts`, which runs in `ci.yml`.
- **`build`** (`xcode-27` runner, Xcode 27.2 selected, gated on `scope`): runs
  `xcodebuild build` of the `Yidhan` scheme for `generic/platform=iOS Simulator` with
  `CODE_SIGNING_ALLOWED=NO` and a fresh `DerivedData` under `$RUNNER_TEMP`, then
  `ios/scripts/check-privacy-manifest.swift` (`docs/setup/ios-app-store.md`) and
  `ios/scripts/check-fonts.swift` on the built app.

It triggers on PRs to `main` and pushes to `main` that touch `ios/**`, the shared fixtures
(`tests/contract-fixtures/**`), the two web files Swift tests read directly
(`src/data/passphraseWords.ts`, `src/components/PassphraseSetup.tsx`), or `ios.yml` itself.
Leftover web paths (`src/lib/**`, `src/utils/**`, `src/services/**`, `package*.json`, themes,
generator scripts) are intentionally omitted: `contract-checks` in `ci.yml` runs on every PR
and push and fails `ci-passed` if any generated theme or contract fixture goes stale, and
updating that file triggers `ios.yml`. A newer push to the same PR cancels the older run,
since macOS minutes cost more.

**It is not a required check, and must not become one as it stands.** It is
path-filtered, so on a PR that touches none of those paths it never reports, and a
required status would sit in "expected" forever, which is the problem described under
Path Filtering. To make it required, first change it to trigger on everything and skip
its steps inside the job when no iOS path changed, so it always reports.

### Android workflow (`android.yml`)

A separate workflow for the native app under `android/` (`docs/setup/android-build.md`).
Both jobs run on Ubuntu. Generated theme and contract fixture freshness checks run in
`contract-checks` in `ci.yml`.

- **`build`**: checks that `gradle-wrapper.jar` is one Gradle published, then runs
  `:core:test`, which opens every web and Swift crypto vector and fails if
  `kotlin-vectors.json` or `kotlin-note-html.json` is stale. The web side of those files is
  `src/lib/__tests__/kotlinVectors.test.ts` and `src/components/kotlinNoteHtml.test.tsx`
  (headless Tiptap), in `ci.yml`. The Swift side of `kotlin-vectors.json` is
  `KotlinVectorTests.swift`, in `ios.yml`. Then it runs the unit tests of the other modules,
  `:app:lintDebug`, `:app:assembleDebug` and `:app:assembleRelease` (with R8 keep-rule
  verification). It uploads the debug APK, and the reports when it fails.
- **`device-tests`**: runs `android/app/src/androidTest` and `android/store/src/androidTest`
  on two emulators, API 28 (the oldest Android the app supports) and API 36. It checks the
  native Argon2id, Android's own AES-GCM and HMAC, and SQLite sync against the web's vectors,
  and prints unlock and pull timings. `android/start-emulator.sh` downloads and starts the
  emulators.

`build` keeps its own download cache, which only `main` saves. It holds Gradle's files and the
Android versions Robolectric downloads. The emulator jobs share `setup-java`'s cache, which
lacks the unit tests' libraries. When Maven Central refuses a download (429), Gradle tries six
times over about a minute (`GRADLE_OPTS`), in place of three times in three seconds.

It triggers on PRs to `main` and pushes to `main` that touch `android/**`, the shared
fixtures (`tests/contract-fixtures/**`), the web and iOS files Android tests read directly
(`src/data/passphraseWords.ts`, `src/components/PassphraseSetup.tsx`,
`src/components/logoPaths.ts`, `ios/Yidhan/Fonts/**`,
`ios/YidhanCore/Sources/YidhanStore/StoreSchema.swift`), or `android.yml` itself. Leftover
web paths are omitted for the same reason as `ios.yml`: `contract-checks` in `ci.yml` already
catches stale generated themes and fixtures on every PR and push. It is not a required check,
for the same reason as `ios.yml`.

## Path Filtering

There is none in `ci.yml`, deliberately. It was removed on 2026-09-07.

The push trigger used to carry `paths-ignore: ['docs/**', '*.md', 'LICENSE']`, which
conflicted with branch protection. `main` required the `fast-checks` status then (it
requires `ci-passed` now), and a workflow that never triggers never reports one — so on a docs-only push the check sat in
**"expected"** forever rather than failing. The push could then only land by bypassing
the rule, which `enforce_admins: false` silently permitted for the repository owner and
denied to everyone else, with no way for them to satisfy it. That contradicted the
"small doc touch-ups may go direct to main" rule in `CLAUDE.md`.

Filtering by path and requiring a status check on the same branch cannot both hold. The
required check won: a minute of CI on a docs commit is the price of the protection rule
meaning something. Do not reintroduce `paths-ignore` on the push trigger without also
removing the required check (`ci-passed`) on `main`.

## Configuration

The workflow is defined in `.github/workflows/ci.yml`.

### Key Configuration

```yaml
on:
  push:
    branches: [main]
  pull_request:
    branches: [main]
```

Branch protection on `main` (classic, not a ruleset):

```json
"required_status_checks": { "contexts": ["ci-passed"], "strict": false },
"enforce_admins": false
```

`strict` is the "Require branches to be up to date before merging" rule. It is off: a PR whose
checks passed can merge without the newest `main`. Bring `main` into a branch only to resolve a
conflict, or when the branch needs something from it.

### Conditional Test Execution

```yaml
full-tests: # and coverage
  needs: scope
  if: needs.scope.outputs.full_tests != 'false'

database:
  needs: scope
  if: github.event_name != 'pull_request' || needs.scope.outputs.full_tests != 'false'

service-worker: # and perf, e2e
  needs: scope
  if: github.event_name != 'pull_request' || needs.scope.outputs.browser_tests != 'false'
```

The output comes from `git diff`, not from the push event: GitHub leaves the per-commit file
lists out of the event it gives Actions, so a rule that reads
`github.event.commits.*.modified` is always false.

## Local Equivalent

Before a push, run only what the change can break. CI runs everything else on its own
machines, for each PR:

```bash
# Typecheck, lint, and the tests that import a file changed since origin/main
npm run check:changed
```

`--changed` follows imports. It does not see a test that reads a file from disk (fixtures, SQL,
workflow files, docs), nor a change to `package.json` or `vite.config.ts`. Run the tests for
those by name, or leave them to CI. Vitest sometimes prints an esbuild error as it ends, after
selecting the right tests; the exit code is what counts.

The full runs are for finding a failure that CI reports. Local runs use at most four Vitest
workers (`vite.config.ts`), because several sessions share one machine. CI has no such cap.

```bash
# Every unit test and the build
npm run check

# Coverage thresholds — enforced by the coverage job, not by npm run check
npm run test:coverage
```

## Monitoring

View CI status at: https://github.com/anbuneel/yidhan/actions

## Troubleshooting

### CI not running on push

It should now run on every push to `main`. If it does not, check the trigger has not had
`paths-ignore` reintroduced — see Path Filtering above for why that breaks the required
status check.

### A required check is stuck on "expected"

The workflow never triggered, so no status was ever reported. "Expected" is not a failure;
it is GitHub waiting for a report that is not coming. Find out why the workflow did not
run rather than bypassing the rule.

### Tests not running

The change touched only files no test reads. The `Decide which of the longer jobs run` step
in `scope` prints `full_tests=true` or `full_tests=false`, and the same for `browser_tests`.

### Forcing full tests

An unread iOS change skips the unit tests on a push to `main` when no web change is
undeployed, and an app-only PR skips the web jobs. To have them sooner, run
`npm run test:coverage` locally. An Android PR gets them on the merge to `main`.

## Vercel

`git.deploymentEnabled` in `vercel.json` is `false`: Vercel deploys nothing by itself, on any
branch. `.github/workflows/deploy-web.yml` deploys instead. It runs when CI succeeds for a
push to `main`, and asks `scripts/ci-scope.mjs --deploy` whether a file the web build reads
changed since the last deploy. If so it calls a Vercel Deploy Hook for `main`, and Vercel
builds the newest commit there. App files, docs, unit-test files and `.github/` alone deploy
nothing.

- **Nothing pending is dropped, and nothing failed slips through.** The comparison is with
  the last deployed commit, not the push before. A web change whose run failed, or was
  cancelled while waiting for another run on `main`, deploys with the next commit that
  passes, a docs-only one included. `ci.yml`'s `scope` job reads the same deployment record
  on pushes to `main` and runs `full-tests` and `coverage` whenever a web file changed since
  that commit (or the commit is unknown or cannot be fetched), so a later docs-only or
  iOS-only push cannot pass with skipped unit tests and deploy a failed web change.
- **Newer untested web files hold it back.** If `main` has gained a web file since the tested
  commit, the run does not deploy; that file's own run does.
- **The last deployed commit** is a GitHub deployment in the environment `web-deploy-hook`,
  written after the hook answers. With no record, the run deploys.
- **The record means Vercel was asked, not that its build passed.** The hook answers before
  the build runs. If the Vercel build fails, a later docs-only push does not retry it: run the
  deploy by hand.
- **The hook** is made in Vercel under Settings > Git > Deploy Hooks, for the branch `main`.
  Its URL is the repository secret `VERCEL_DEPLOY_HOOK_URL`. Anyone with the URL can deploy,
  so it is never printed. Without the secret the workflow fails and says so.
- **To deploy by hand:** `gh workflow run deploy-web.yml`. It does not wait for CI.
- **To go back:** set `git.deploymentEnabled` to `{ "**": false, "main": true }` and delete
  the workflow. Vercel then deploys every push to `main` again.
- An Ignored Build Step would not help: Vercel counts the builds it cancels against the
  daily limit of 100 deployments. A deploy that never starts is not counted.
- Vercel reads `vercel.json` from the pushed branch, so an older branch deploys until it has
  `main` merged in. There are no preview deployments; to see a branch, run it locally.

## History

- **2027-01-02**: `android.yml`'s `build` job has its own download cache and waits longer between
  tries when Maven Central refuses a download.
- **2027-01-02**: The up-to-date rule is off on `main`. `ci-passed` is still required. See
  `DECISIONS.md`, 2027-01-02.
- **2026-12-28**: `scope` checks the last deployed commit (`web-deploy-hook`) on pushes to
  `main` and runs `full-tests` and `coverage` whenever an undeployed web file is pending or
  the deploy record is missing, closing the gap where a docs-only or iOS-only push could
  skip unit tests and deploy an earlier failed web change.
- **2026-12-27**: The web deploys only after CI passes on `main`.
- **2026-12-26**: `e2e` runs in four shards, each with its own test account or none. It was
  the whole wait of a web PR: 12 minutes on one runner, while every other job ended within 4.
- **2026-12-26**: A PR that changes `android.yml` or `ios.yml` beside app files skips the web
  jobs. No web job reads them, and each workflow runs itself when it changes.
- **2026-12-26**: `deploy-web.yml` deploys the web, and only when a push to `main` changes a
  file the web build reads. `vercel.json` turns off all of Vercel's own deployments. That
  morning 22 merges deployed in seven hours, most of them Android-only.
- **2026-12-26**: A PR of only unit-test files (contract fixtures, `src/test/**`,
  `*.test.ts(x)`), with or without app files and docs, skips `service-worker`, `perf` and
  `e2e`. Seven of ten Android PRs that morning waited 13 minutes on `e2e` for a fixture
  change. `scope` prints `browser_tests` beside `full_tests`.
- **2026-12-26**: `ci-passed` is the required check on `main`, in place of `fast-checks`.
  The up-to-date rule is unchanged.
- **2026-12-26**: CI made fast. No job waits for `fast-checks`; a newer push cancels a PR's
  older run; `full-tests` is three shards and `coverage` joins their coverage on the PR;
  `ci-passed` is one check for every job; the note HTML contract is eight test files, not
  one; `ios.yml` runs `swift test` and the app build on two runners. `e2e` stays on one
  runner: its shards would share one test account. `globalTeardown` signs out its own
  session only.
- **2026-12-26**: A PR of only Android files, iOS files and unread docs runs `fast-checks`
  alone in `ci.yml`. The rule moved from the workflow into `scripts/ci-scope.mjs`, in a
  `scope` job. `vercel.json` turns off Vercel's automatic deployments for every branch but
  `main`.
- **2026-12-26**: `android.yml` runs the Android device tests on emulators. (Android session K2-4)
- **2026-12-25**: `ci.yml` loads Kotlin-written notes in headless Tiptap. (Android session K4-2)
- **2026-12-25**: `android.yml` checks the golden vectors and runs when the shared fixtures
  or the web's crypto, sync or migration code changes. (Android session K2-1)
- **2026-12-22**: `full-tests` runs on pushes to `main` again. Its rule read file lists that
  GitHub does not send, so it had skipped every push. It now uses `git diff`.
- **2026-12-13**: `ios.yml` checks the golden vectors both ways and caches Swift
  packages; the `theme-swift` job is now `generated-files`. (iOS session 165-1)
- **2026-12-13**: Added the `iOS` workflow (`ios.yml`): `swift test` and an unsigned
  simulator build on Xcode 27.2, path-filtered, not required. (iOS milestone 164)
- **2026-09-07**: Removed `paths-ignore` from the push trigger — it conflicted with the
  `fast-checks` required status check on `main` (see Path Filtering).
- **2026-11-27**: Added the `perf` job (item D1 of the shell-size plan).
- **2026-09-08**: Ungated the `e2e` job — it now runs `npm run e2e` on every PR using
  placeholder Supabase values when the secrets are absent, so it gates merges on forks
  too. Added `E2E_TEST_PASSPHRASE` so the fixture can unlock the test account's vault.
  (item 37, #223)
- **2026-09-07**: Added the `e2e` job, secrets-gated. Fixed the Type check step, which ran
  `npx tsc --noEmit` against a `"files": []` root config and therefore checked nothing. (#224)
- **2026-09-04**: Added the `service-worker` job.
- **2025-12-28**: Optimized CI with path filtering and split workflows (commit `5f11ae6`)
- **Previous**: Single job running all checks on every push
