Status: ACTIVE
Last verified: 2026-12-27

# Public launch plan

What is committed for the public launch, in order. Nothing else.

This replaces `world-class-execution-plan-claude.md`, which flipped to SUPERSEDED in
the same commit. Its two unfinished items (153 and 87) carry over below unchanged.
Its lookup table from old IDs to ledger numbers stays in that file.

The review that produced this plan is published as a page in the app's own design
system; the lists below are the same lists. The reasoning behind the order is in
`DECISIONS.md` (2026-11-07).

## How to read this

- **Item.** One thing to do, with its ledger number and the area it touches. Numbers
  154 and up are new; everything else kept its number from `docs/roadmap.md`.
- **Now** holds the launch blockers, in two lanes. They were moved out of
  `docs/roadmap.md` in the commit that created this plan, with their "done when"
  intact. Launch means announcing publicly; nothing in **Now** may be skipped for it.
- **Next** holds the launch story: the features to build once the door is open, in
  build order. **They are not promoted.** They stay on `docs/roadmap.md`, which owns
  their "done when", until each moves into **Now**. Listing them here records the
  order, not approval.
- **PR.** A pull request closes one or more items and names them in its title:
  `Fix items 154 and 155: licence, page titles`.

Effort is **days** (under a week), **weeks** (one to three), or **a month or more**.
"Needs" names items that must land first.

---

## Gates that jump the queue

Two issues could lose words or leak metadata. Both are bugs, so they live in the
issue tracker, not here, but neither may be open on launch day:

- **#205** — a delete from another device discarded an open draft that failed to save.
  Closed by PR #248 on 2026-11-08.
- **#207** — `note_tags` realtime RLS has not been confirmed with a two-account test.
  Still open. Needs two real accounts against the deployed project; the maintainer runs
  it before strangers share a database.

---

## Now

### Lane 1 · Keep the promises

Closed. Its one item, 156, shipped on 2026-11-08: the hero claims only what the
security page backs, "nothing set up" applies to trying the app, and `/support` says
who runs Yidhan (`docs/progress.md`).

### Lane 2 · Survive launch day

| # | Area | Item | Effort | Needs / start when | Done when |
|---|------|------|--------|--------------------|-----------|
| 86 | Auth | Custom SMTP for auth email on the custom domain (SPF, DKIM, DMARC); magic-link sign-in; the auth email rate limit raised to what the sender allows; a new account can write locally before the confirmation email arrives and syncs once it does | weeks | Needs #157 (the sender needs a domain you own). Maintainer provisions the sender | OTP and magic-link emails arrive within one minute in production for 50 consecutive sends; a sign-up whose confirmation is delayed can still create and edit a note, and that note syncs after confirmation without a second save · manual verification log and E2E |
| 61 | Speed | First-visit weight, `2026-11-07-first-visit-weight-proposal.md` | — | Maintainer, with access to the deployed site | Only the closing Lighthouse run against the deployed site remains: steps 1 to 7 shipped, the six targets hold in CI, and the local run is in `docs/progress.md` |
| 81 | Testing | Cross-browser matrix: Chrome, Edge, Firefox, Safari; real iPhone, iPad, Android; installed PWA | days | Needs a real iPhone for an afternoon | Matrix documented; the release checklist records a pass per release; the outstanding iOS Safari toolbar check from item 83 is recorded as passed or filed · checklist |
| 85 | Testing | Real-device testing checklist per release (keyboards, installed PWA, gestures) | days | Needs #81 | A release cannot merge without a recorded device pass · checklist in repo, referenced from the release PR template |
| 153 | Testing | Verify the "done when" tests for items 6, 8, and 18 (killed-tab recovery, cross-device latency, authenticated backup restore); closes #210 | days | Item 37 shipped the fixture and the CI job. Still needs the maintainer to provision the test account and add the five repository secrets, or the authenticated tests skip. | Each of the three tests runs in CI and passes; a later `docs/progress.md` entry corrects the #201, #202, #204 entries · CI log |

### Lane 3 · Design critique

Closed. All four PRs from the 2026-11-26 design critique shipped on 2026-11-26: #290
(session timeout), #291 (editor toolbar and text size), #292 (wording and polish) and
#293 (security presets). The plan is archived at
`docs/archive/2026-11-26-design-critique-decisions.md`.

Follow-ups shipped on 2026-11-27: #303 fixed the screen-reader and keyboard gaps found
in code (tab roles, menu semantics, announced errors and empty states, focus rings, one
tab stop per card), and #305 added a signed-in E2E for the Security tab presets and the
"Change passphrase" row.

Still open: a human screen-reader pass with VoiceOver or NVDA (roadmap 68). The code
fixes in #303 do not replace it.

### Maintainer

Blocked on the maintainer, not on code.

| # | Area | Item | Effort | Needs / start when | Done when |
|---|------|------|--------|--------------------|-----------|
| 157 | Operations | Custom domain in place of `yidhan.vercel.app`, completed **before the first mobile store upload** (also required by #86). Update Supabase Site URL, Redirect URLs and OAuth; web (`src/data/comparison.ts`, `src/prerender/publicPageDocument.tsx`, canonical URLs, sitemap); iOS (`ios/Config/Yidhan.xcconfig`, `AppSettings.swift`, `SessionCopy.swift`); and Android (`LetterLink.kt`, `AppSettings.kt`, `SessionCopy.kt`). For web users with unsent data on `yidhan.vercel.app`, the check runs **in the page on the old address** (`vercel.json` cannot see IndexedDB): load, send the queue, then redirect only when zero pending entries, conflicts or blocked entries remain. Before redirecting, also account for unsaved editor drafts, failed or in-flight saves, and user-created Practice Space content (including landing-page drafts awaiting account migration), keeping the old origin accessible until that work has been migrated, exported or explicitly discarded. Only `/s/*` letter links redirect at the server (`vercel.json`), and existing letter links must retain their `#k=` decryption fragment across the redirect; the old-origin transition code is an explicit exception to the "no production file points to `yidhan.vercel.app`" check. Supabase project on a plan that does not pause when idle and whose monthly-user cap exceeds the launch forecast; the launch-day forecast written down | days |  | OAuth, magic links, letters (preserving `#k=` across `/s/*` redirects), privacy/support links and old-origin in-page drain (preserving pending entries, conflicts, blocked entries, unsaved/failed drafts and Practice Space / landing drafts until migrated, exported or discarded) work on the new domain; the plan and forecast are recorded in `docs/setup/` · manual check |
| 87 | Process | Validation cohort: 8 to 12 target writers for several weeks with their own material and consent for content-free diagnostics; observe capture-to-save, finding an old note, long writing, interruptions, migration, restoration | ongoing | Needs items 1 to 22 shipped | Findings written up and used to reorder `docs/roadmap.md` · doc in `docs/plans/` |

### Cross-platform launch gates (settled 2026-12-27)

Applies across Web, iOS and Android before public mobile distribution:

- **CI contract checks:** PR #483 adds parallel `contract-checks` under `ci-passed` (not behind `scope`). Once it has passed on `main`, a follow-up PR removes the duplicate native generator steps from `ios.yml` and `android.yml` and updates the timing note in `ci.yml` and `docs/setup/ci-workflow.md` to about 3 minutes (`3m 12s` in CI). Required native CI checks stay deferred until GitHub hosted Mac runners are reliable (`iOS/build` and `iOS/core-tests` never ran on PR #483).
- **Release checklist and rollback:** PR #484 lists all three schema guards and adds rollback rules (`docs/setup/release-checklist.md`).
- **Minimum client version gate (spec approved; do not start until the owner says so):**
  - **Advisory compatibility safeguard:** because the check fails open offline or when unavailable, breaking server changes still require backward-compatible database migrations.
  - Build as **separate PRs**: migration first (`add_min_client_versions.sql`, applied by hand and verified), then web, iOS and Android. Each PR tests the allowed actions as well as the blocked ones.
  - Read `min_*_version` in a **request separate from `version`**; if that request fails (including `42703`), the app carries on so a missing column cannot become `databaseBehind` and block saves. Still apply the migration before shipping clients.
  - Numbers compared: iOS build number (`CURRENT_PROJECT_VERSION`, now `1`, bumped per TestFlight/App Store upload), Android `versionCode` (now `1`, bumped per Play upload), and Web `CLIENT_VERSION` in `src/services/schemaVersion.ts` (introduce at `1`, bumped in the PR shipping a breaking requirement or fix we may enforce).
  - Separate `clientOutdated` state — never reuse `databaseBehind`, `checkWritable` or `src/components/accountGates.tsx:58`. Add a separate send-check on both phones so `checkWritable` keeps local saves and **pulls** working.
  - **Block:** sync queue sends, changing the passphrase from Settings, creating or replacing a recovery key, creating new letters, and first-time account setup (show "update first" before setup starts; no notes exist yet).
  - **Allow:** local reads, search, local saves, pulls, export, **Stop sharing**, **account deletion**, and saving the new passphrase after a recovery-key unlock (`src/services/recoveryKit.ts`, `createRecoveryReset`, and iOS/Android equivalents — blocking it locks the reader out).
  - **Skip silently:** background vault migration and key-check upgrade after an unlock (`src/services/vaultUnlock.ts`, and iOS/Android equivalents); the unlock itself must still succeed.
  - **Data preservation & recheck:** fail open offline; recheck on reconnect, foreground and before sending (do not cache `Ok` forever in `NoteSyncSession.swift` or `SyncedNotes.kt`); retain a known `clientOutdated` block across offline drops until a definite `Ok`; lowering `min_*_version` unblocks prior builds. While an update is required, unsent edits must survive session expiry, automatic sign-out, application restart and upgrade (closing the web `clearOfflineData` on session-timeout path); a voluntary sign-out must warn before discarding unsent work; another account must never gain access to it.
- **Mixed-version compatibility:** Before v1 (no previous phone release exists yet), test the latest phone apps against the latest and previous released web builds. From the second store release onward, add previous released phone build rows (`Latest/Prev/Latest`, `Latest/Latest/Prev`, `Latest/Prev/Prev`). Record the exact versions tested, and verify open, edit, save and reopen across versions without formatting loss or silent overwrite. Keep platform-specific device checklists (`ios-build.md`, `android-build.md`) alongside the three-device convergence pass.
- **Crash reporting & release defaults:** Store-native crash reports only for v1 (Apple Organizer + Google Play Vitals; no Sentry SDK). First two store releases by hand (keep signing keys out of CI while PR agent workflows run). Defer `#35` (checked-write RPC), `#70` (tombstones) and corner-radius codegen until after v1.
- **Operating model & post-v1 maintenance:** Classify changes by impact (platform-specific / shared visual / shared product / data-encryption-sync). For shared behaviour: lead on one stack, freeze `client-contract.md` and fixtures, port in parallel, log differences and fix real bugs back in the reference stack. Post-v1 queue: content-free "Copy diagnostics" in Settings on all three stacks (with no-leak tests), shared sync decision fixtures (all five zero-row outcomes including conflict-deleted no-rebuild and Android `:store` `QueueBatches`), shared limits/copy fixtures, and a human-read gallery comparison sheet only if drift appears.

---

## Next · The launch story

Not promoted. Each stays on `docs/roadmap.md` until it moves into **Now**. The order
is the recommendation; a real writer or a measurement may change it.

Everything here runs on the device only, so the server stays ignorant.

| Order | Lane | Items | What the writer gets |
|---|---|---|---|
| 1 | Keys | 135 | Passkey unlock on the web. Touch the sensor, the vault opens. Start when #24 and #26 have shipped |
| 2 | Capture | 44, then 47, then 94 and 96 | A "New note" home-screen shortcut; a share target that encrypts on arrival; append to today's page |
| 3 | Saving | 58, then 59 | A per-note history panel: see earlier versions, bring one back. Local first; sync (#118) later |
| 4 | Navigation | 42, then 92 | Any note in three keystrokes; note links on the same switcher |
| 5 | Library | 161 (Return to a thought), then — (Quiet Intelligence) | "Return to a thought": from an older note, "Add a reflection" creates a dated companion note and keeps the original; related notes on request from the in-memory index. Then "On this day": one card at the top of the library from a year ago today. No server, no notification |
| 6 | Sharing | 122, then 123 | Optional passphrase on a letter; refresh a letter under the same link. Then the landing page talks about letters |
| 7 | Design | 109 | Reading settings: text size, line length. The Washi and Mori themes were deleted in the redesign (2026-11-09); extra themes would be new work |
| 8 | Import | 78, then 89, then 90 | A real Markdown parser; Apple Notes, Bear and Obsidian importers; a preview of what carries over |

Two things people will ask for on day one and should be told are coming, not built
first: images in notes (items 32 to 34) and a paid tier (item 126).

---

## Working rules

- Work from **Now**. Anything that risks losing or leaking words jumps the queue.
- A PR closes items. Its title names them. The same PR removes them from this file,
  adds a line to `src/data/changelog.ts`, and appends to `docs/progress.md`.
- The "done when" is the test. It ships in the same PR as the item, never later.
- Anything needing a database change ships with the migration guard (#36) and
  `verify_migration_state.sql` run against the deployment target.
- `npm run check` on every PR. `npm run e2e` runs in CI on every PR (item 37), so run it
  locally only for the spec covering a flow you changed.
- When a real writer or a measurement says the order is wrong, change the order.
  Nothing else reorders it.
- The plan holds planned work. GitHub issues hold bugs and loose ends discovered while
  shipping. Nothing lives in both; an item whose "done when" was never verified stays in **Now**.
- Permanent non-goals live in `PRODUCT.md`, not here.
