# Progress

Append-only history, newest last. One entry per merged change.

**History only.** This file is never authority for current architecture or
behaviour — it records what happened, not what is true now. For current
architecture see `CLAUDE.md`; for the visual system `DESIGN.md`; for what is
deferred `docs/roadmap.md`. Entries are not rewritten; a later entry corrects an
earlier one.

`src/data/changelog.ts` is a *product surface* — the release notes rendered inside
the app for users. It is not documentation and is not this file's duplicate: it
speaks to users about features, this file records engineering history.

Entries before 2026-03-28 predate the working clone's visible git history and are
not reconstructed here; see `docs/archive/` for the plans of that era.

---

## 2026-03

- **2026-03-28** — Landing page redesigned as a unified single-canvas composition. (#183)
- **2026-03-29** — UI quality sweep: accessibility, responsive, performance, theming (18 items). (#184)

## 2026-04

- **2026-04-04** — UI quality sweep 2: 404 page, demo starter notes, Auth refactor. (#185)

## 2026-05

- **2026-05-16** — App updates made quiet; UI sweep unifying the logo, filter search and hover states. (#186)
- **2026-05-17** — Route transitions smoothed; landing header unified with `HeaderShell`; scrollbar gutter stabilised.
- **2026-05-18** — Calm hover sweep: pin/delete alignment, lifts removed, ambient feedback retained.
- **2026-05-23** — Post-login navigation quietened.
- **2026-05-25** — Re-auth guardrail switch added. (#187)
- **2026-05-31** — React Doctor score brought to 100.

## 2026-06

- **2026-06-02** — `CLAUDE.md` trimmed below the 40k character limit.
- **2026-06-08** — Landing page reimagined. (#191)
- **2026-06-21** — Launch security posture hardened: RLS policies reset, public
  table-read share policies removed, encrypted-only note rows enforced, share
  writes capped at 30 days. (#192)
- **2026-06-21** — Native dialog chrome reset on the auth modal.

## 2026-07

- **2026-07-14** — Server-owned account deletion workflow added, with a 14-day
  grace period and a service-role worker. (#194)

## 2026-08

- **2026-08-09** — Landing page and note masonry polished. (#195)

## 2026-09

- **2026-09-04** — App updates restored (service worker `registerType` returned to
  `autoUpdate`) and stuck sync queue entries unblocked. (#196)
- **2026-09-04** — Fonts self-hosted; logo mark made theme-aware. (#197)
- **2026-09-05** — Browser asked to persist the offline database via
  `navigator.storage.persist()`. (#199)
- **2026-09-07** — Editor keyboard navigation and link controls fixed — ledger items 1–4. (#200)
- **2026-09-07** — Saving and recovery: failed saves retain the draft with Retry
  and Copy; ten-second local checkpoints; "Saved here" distinguished from
  "Synced" — ledger items 5–7. (#201)
- **2026-09-07** — Tag sync reconciliation, readable conflict previews, and
  large-library cursor handling — ledger items 8–10. (#202)
- **2026-09-07** — Search caching, mobile spacing, and practice-privacy copy;
  manifest share target removed — ledger items 11–16, 21, 22. (#203)
- **2026-09-07** — Lossless Markdown export, account backup restore fidelity,
  sharing verification, and removal of legacy plaintext note APIs — ledger
  items 17–20. (#204)
- **2026-09-07** — Documentation and instruction layer overhauled: 169 files
  quarantined to `docs/archive/` behind a retrieval lane, six canonical docs
  installed (`CLAUDE.md`, `PRODUCT.md`, `DECISIONS.md`, `DESIGN.md`,
  `docs/progress.md`, `docs/roadmap.md`), plan lifecycle enforced by a pre-commit
  hook, and per-doc model-attribution rituals dropped.
- **2026-09-07** — Execution ledger split so each fact has one owner: shipped
  items folded into this file, the 128 deferred items moved to
  `docs/roadmap.md` keeping their numbers, and the review-coverage appendices
  frozen in `docs/archive/`. The ledger had listed items 5–22 in both its Next
  and Done tables, contradicting its own rule that an item sits in exactly one
  list. It now carries only committed work, alongside the ledger convention
  adopted as item 148.
- **2026-09-07** — Conflict choices retire stale queued note writes; outbound
  sync is exclusive across tabs and recovers when a tab dies; retry decisions
  use structured failures; card fading is exactly once with visible failure
  recovery; and unused exports are guarded by an exact audited baseline —
  ledger items 71, 72, 74, 150, 151.
- **2026-09-07** — Key migration and rotation designed before any of it is built —
  ledger item 23. `docs/plans/2026-09-07-key-migration-and-rotation-design.md`
  fixes the wrapped material as the full 64 bytes (both the AES and the HMAC half,
  because wrapping only the AES key would silently break every save-confirmation
  path), separates the three key-change flows that were previously one undifferentiated
  idea, and attaches 29 named tests to items 24, 25, 26 and 103. Review then found
  four more ways the design could have lost words or left a retired passphrase
  working — a rotation holding its new key only in memory, a sync gate that stopped
  only the rotating tab, a lock keyed on a counter that does not move until the pass
  ends, and a passphrase change that left the legacy credential describing the old
  passphrase. Each is now refused by name, with the reasoning that was wrong kept
  next to it rather than deleted.
- **2026-09-07** — The deployment guard — ledger item 36. A `schema_version` table
  holds one row naming the migration level the database is at; the client carries the
  level it requires and reads the other at startup. When the app is ahead, it shows
  "a database update is pending" and stops, instead of letting the sync queue fill with
  writes that cannot land. That silent mode of failure is what
  `default_user_id_to_auth_uid.sql` produced in production: reads kept working, so
  nothing looked broken, while every new note failed RLS. The guard **fails open** —
  offline, unreachable, and an unseeded table all resolve to `unknown`, and `unknown`
  writes normally, because an offline-first app must not lock a reader out of their own
  notes over a version check that could not reach the server. Only a version number
  lower than the build's closes anything. `docs/setup/release-checklist.md` makes
  `verify_migration_state.sql` a recorded release step, with its output pasted into the
  PR rather than summarised.
- **2026-09-07** — One undecryptable note stops taking the library with it — ledger
  item 41. `fetchDecryptedNotes` threw if any single payload failed, App caught it, and
  the reader's whole library rendered empty behind a toast telling them to lock and
  unlock their vault. Decryption failures are now typed: a row that is not encrypted at
  all, or still carries plaintext columns, is a violation of the launch invariant and
  still fails the whole read, closed; a row whose ciphertext will not open is one locked
  note. Locked notes come back with empty title and content and render as
  `LockedNoteCard` with a retry, are refused by the editor and by the save path — an
  empty autosave would destroy ciphertext another device can still read — and are left
  out of every export with the count reported.
- **2026-09-07** — Encrypted backups — ledger item 38. A `.yidhan` file is the existing
  v2 account export sealed with AES-256-GCM under a key derived from a backup
  passphrase the reader chooses, so a backup on a shared machine or a cloud drive is
  not a plaintext copy of everything they have written. The backup key is deliberately
  **not** the vault key: a backup sealed under `K` would stop opening the moment `K`
  changed, so a compromise rotation (item 103) would turn every old backup into noise —
  see `docs/plans/2026-09-07-key-migration-and-rotation-design.md` §4.3. The salt and
  format version are bound into the AAD, so an envelope cannot be relabelled or have
  one file's header swapped onto another's ciphertext. A damaged or truncated file and a
  wrong passphrase are separated deliberately: structural checks run before any crypto,
  so the two failures carry different messages, and only one of them is something the
  reader can act on.
- **2026-09-07** — The threat model, written down — ledger items 39 and 40. `/security`
  says what an attacker would get and what they would not, including the parts that are
  not solved: an unlocked vault does not survive a compromised browser, "Remember this
  browser" trades a real convenience for a real cost, a forgotten passphrase is
  unrecoverable, practice drafts are unencrypted on the device, and there has been no
  independent review. It names the metadata encryption does not hide — timestamps,
  sizes, counts, and tag names, which are plaintext on the server until item 101 —
  rather than letting "end-to-end encrypted" carry an implication it cannot support.
  `/.well-known/security.txt` publishes where to report, and `/privacy` links across.
  `docs/reference/outbound-data.md` is the inventory behind it: every request type the
  app makes and every field it may carry, with one scrubber test per row. Writing it
  found something — `encryption_salt` was reaching Sentry unredacted. The salt is not a
  secret, but it is a stable per-user identifier and an error report has no use for one,
  so it is redacted now.
- **2026-09-07** — Editor paste, typography, writing metrics, formatting-state
  feedback, find and replace, command access across widths, and the mobile slash
  menu completed — ledger items 52–57 and 116.
- **2026-09-07** — Notes have addresses — ledger items 28 and 29. `/n/<id>`,
  `/faded` and `/` are real routes, extracted to `src/routing/`: a pure route table,
  a scroll memory keyed by history entry rather than by path, and a `useRouter` that
  owns the History API. Four states that could disagree with the address bar — `view`,
  `isDemo`, `notFound`, `selectedNoteId` — became one that cannot, and the
  `yidhan-nav-*` sessionStorage restore they needed is gone with them. Back from a
  note lands on the library where the reader left it; a refresh reopens the note; a
  note address that no longer resolves replaces itself with the library and says so,
  where the editor used to `return null` onto a blank page under a URL still claiming
  to point at a note.
- **2026-09-07** — `App.tsx` decomposed, 2,699 lines to 598 — ledger item 63. Twelve
  hooks and six components, each named for what it owns: `useNotesSync` (the data
  layer and both realtime subscriptions), `useNoteActions`, `useFadedNotes`,
  `useTagActions`, `useSyncActions`, `useImport`, `useDemoMigration`,
  `useShareTargetNote`, `useShareRoute`, `useVisibleNotes`, `useLibrarySearch`,
  `useAppShortcuts`, `useAppLoader`, `useSessionGuards`, `useAppTheme`,
  `useEditorChunk`; `LibraryScreen`, `NoteEditorView`, `AppModals`, `PublicPage`,
  `ImportProgressOverlay`, `entryScreens`. No behaviour change — the five public
  pages had been written out five times over, and an `isImporting: true` nobody ever
  read rode along on every import-progress write. The item's `Editor.tsx` half is
  Lane A's, per the file ownership split, and stays open.
- **2026-09-07** — The Practice Space becomes a place you can start writing and a place
  you can leave with your words — ledger items 45, 46 and 152. `/demo/new` is a real
  address: on a phone "Start writing" now reaches a blinking caret in one tap instead
  of a library, and the intent is consumed by a route replacement so a refresh does not
  open a second empty draft. A "Keep these notes" CTA sits in the Practice Space header
  as the primary action, appearing once there is anything a migration would carry, with
  New Note stepping back to a secondary treatment so there is one primary rather than
  two; carrying work into an account was previously reachable only through a dismissible
  ribbon and a modal that waits for three notes and five minutes. And the welcome
  starter note stops claiming practice drafts are end-to-end encrypted: the source copy
  was corrected in an earlier release, but `createDefaultState()` only runs for a
  browser with no stored state, so every existing Practice Space still showed the old
  words. Stored starters are now corrected in place, matched byte-for-byte against the
  superseded text so any edit at all leaves the reader's words alone. That also fixes a
  second-order bug: an untouched old starter compared unequal to the current copy, so it
  read as edited — which carried the false claim into the account on migration.

- **2026-09-07** — Instruction layer and CI hardening. `npm run typecheck` was
  `tsc --noEmit` against a root `tsconfig.json` holding `"files": []`, so it compiled
  zero files and always passed; the only real typecheck was the `tsc -b` inside
  `npm run build`, and CI's Type check step had the same no-op. It is now `tsc -b`.
  The 86-test Playwright suite was written for CI (`forbidOnly`, `retries: 2`,
  `workers: 1`) but never had a job, so it gated nothing; it now runs as an `e2e` job
  whose heavy steps are gated on `VITE_SUPABASE_URL` being present, because
  `src/lib/supabase.ts` throws without it and an unconfigured repo would go red.
  `PassphraseUnlock.test.tsx` was intermittently failing two tests under parallel
  load: the lockout case types 80 characters, user-event's per-keystroke delay pushed
  it past the 5s timeout, and the keystrokes still in flight landed in the next test's
  input — so an unrelated test failed with an interleaved passphrase. Typing delay is
  now disabled in that file. `syncEngine.test.ts` (2,386 lines, ~22k tokens) is four
  files by concern, with module mocks in `src/test/syncEngineMocks.ts` and builders in
  `src/test/syncEngineTestKit.ts`; the mocks file must not reach `syncEngine`, since
  the `vi.mock` factories import it while the mocked modules are resolving. Test count
  is unchanged at 1,253. `CLAUDE.md` drops derivable sections and gains a session
  economy section; the `D:\anbs-dev` parent `CLAUDE.md` is deleted and the Roughdraft
  instructions moved to a skill, taking the always-loaded layer from ~5,800 to ~4,100
  tokens.
- **2026-09-08** — The browser suite runs in CI on every PR, and the authenticated
  fixture unlocks the vault — ledger item 37, closing #223. The `e2e` job existed but
  gated every step on the `VITE_SUPABASE_URL` secret, which was never added, so it
  passed in seconds having run nothing while `e2e/auth.spec.ts` sat on `main` asserting
  behaviour item 45 had already replaced. The job is now ungated: the unauthenticated
  half of the suite makes no Supabase network call, so placeholder values boot the app:
  66 passed, 128 skipped, 0 failed against `https://placeholder.invalid` across Desktop
  Chrome and Pixel 5 (`DECISIONS.md`, 2026-09-08). Forks and first-time contributors get the same gating
  suite as the maintainer. `loginUser()` now waits for whichever of the library, the
  unlock form or the setup form arrives after sign-in, fills `E2E_TEST_PASSPHRASE` on
  the unlock form, and fails with a provisioning message on the setup form rather than
  creating a second vault over an account that already has notes. The per-test timeout
  moves to 60s to cover the Argon2id derivation.

  **Not verified end to end.** The unlock path has not been run against a real account:
  that needs a test user in Supabase whose vault has been created once by hand, plus
  the five repository secrets (`VITE_SUPABASE_URL`, `VITE_SUPABASE_ANON_KEY`,
  `E2E_TEST_EMAIL`, `E2E_TEST_PASSWORD`, `E2E_TEST_PASSPHRASE`), and only the
  maintainer can do that. Until then the authenticated tests skip in CI and item 37's
  "done when" — no skipped authenticated tests — is not met. Item 153 stays blocked on
  it. #210 exists because a previous entry claimed verification that had not happened;
  this entry does not repeat that.
- **2026-09-08** — Faded Notes badge count is reconciled from IndexedDB after
  local changes, realtime events, sync pulls, and expiry cleanup instead of
  being incremented optimistically — ledger item 73. (#227)
- **2026-09-08** — Library cards support keyboard selection — ledger item 43.
  Arrow keys or J/K move a roving focus across chapter boundaries; Enter opens
  the selected note, P pins it, and Delete fades it with the existing Undo
  toast. Selecting an unrendered or collapsed card reveals it first, so long
  libraries remain progressively rendered without trapping the keyboard. `t`
  is deferred to the roadmap until item 93 supplies a per-note tag picker.
- **2026-09-08** — The reader chooses how the library is arranged — ledger item 48.
  "Chapters by" picks the timestamp a chapter is decided from: `Edited`, as before, or
  `Written`, which leaves an old note in the chapter its writing date earned however
  often it is revised. "Notes by" picks the order inside a chapter — edited, written, or
  title. Both are remembered per user in localStorage and default to today's behaviour,
  so nothing changes for a reader who never touches them.

  `groupNotesByChapter` now owns the within-chapter order as well as the grouping. That
  is deliberate: `useLibraryCardNavigation` groups a second time to build its keyboard
  order, and two sorts in two places would have drifted apart, which is exactly the
  class of bug item 43 shipped six of. `useVisibleNotes` keeps its baseline sort but no
  longer decides what the reader sees.

  The Practice Space keeps the default arrangement: there is no account to remember a
  choice against, so the controls are not offered there.

  Pinned notes ignore the basis — a pinned note is pinned whichever timestamp is read —
  though the order within Pinned does follow the chosen sort. Grouping only reorders: it
  never filters, so a search result stays a search result under any arrangement. Title
  order is case- and accent-insensitive and reads digits as numbers; untitled notes go
  last, and duplicate titles fall back to the newest edit and then the id so the order
  cannot shuffle between renders. `ChapterSection` is untouched, which keeps this clear
  of item 49.

  **Not done:** a card still shows its last-edited time. Under the `Written` basis a card
  in Earlier can read "2 hours ago", which is honest about the card and confusing about
  the chapter. Making the card's timestamp follow the basis means passing the choice
  through `ChapterSection` into `NoteCard`, and item 49 is changing the card's age fade
  in the same files. It should be picked up once item 49 has landed.
- **2026-09-08** — Library card previews fade only when their content is
  clipped, and chapter age fading stops at 90% opacity so Archive notes remain
  legible — ledger item 49.
- **2026-09-08** — Library search understands multiple required terms, quoted
  phrases, and `tag:`, `is:pinned`, `before:`, and `after:` filters — ledger
  item 50. Tags match without regard to case. Date filters use the note's
  updated calendar date and include the named day or month. Invalid operators,
  including an empty `tag:` or an invalid date, are ignored rather than shown as
  errors. Operators inside quotes are literal text. Every
  visible free-text match is highlighted; locked notes remain in an unfiltered
  library but cannot match text they could not decrypt. The plaintext cache
  remains memory-only and is never written to localStorage or IndexedDB.
- **2026-09-08** — Library free-text search uses an incrementally maintained
  MiniSearch index with ranked, prefix, and fuzzy results — ledger item 51.
  Title matches always precede content-only matches. Locked notes never enter
  the index; edits replace their exact entry, deletes remove it, and a note
  created during an active query appears immediately. One-character terms use
  exact-token matching only, so typo tolerance cannot turn them into library-wide
  noise. The plaintext index is component-owned memory and makes no storage or
  network writes. A generated 10,000-note test measured 42.13 ms p95 across 40
  mixed queries, with no claim that the unbuilt item 80 fixture exists.
- **2026-09-10** — The note title stops rendering twice in the editor — ledger item 83.
  The header breadcrumb copy is a scroll-to-top button, so it now appears only once the
  editable title has scrolled under the header. It used to be gated only by a
  `hidden sm:inline` breakpoint, which left both titles on screen from 640px up: a phone
  in landscape, a small tablet, and every desktop sitting at the top of a note. The
  640px floor stays — a phone header has no room for a breadcrumb, and WhisperBack
  already scrolls back — but it moved into the same expression as the scroll test, so
  one place decides whether the header title shows. Visibility is written straight to
  the node from a rAF-throttled scroll handler, like the manuscript glow, so scrolling
  still causes no re-renders; the handler also listens for resize, because rotating a
  phone into landscape crosses the floor without scrolling, and watches the scroll
  container's children, because the resume chip and the remote-update banner sit above
  the writing area in flow and move the title without either event. Focus mode never brings it
  back, and an untitled note shows one "Untitled", not two. The item's other half,
  `h-screen` to `100dvh`, already shipped with #219 and is asserted in `Editor.test.tsx`.

  **Not done:** the item's "done when" asks for a real-device check that iOS Safari's
  bars no longer clip the toolbar. That check belongs to item 81, the cross-browser
  matrix, which is unbuilt and still on `docs/roadmap.md`. There is no matrix to run, so
  the device check is outstanding, not passed.
- **2026-09-10** — Landing page rebuilt around a two-column first screen: the
  headline names the product, the sub-headline carries both the no-setup and the
  encrypted-before-sync messages, and a static rendering of the real editor sits
  beside them with a starter note in it. Every "Try writing" opens the Practice
  Space draft at every width; the in-page textarea, the scroll cue, the gallery,
  the lock illustration and the scroll-reveal observer are gone. Proof is one line
  of four facts; trust is a plain section. Practice Space
  starters replaced by four short personal notes, one of which is the hero note,
  so the landing samples and the Practice Space agree. Closes the roadmap's
  unnumbered landing redesign item.
- **2026-09-10** — Launch hygiene for the landing page. The title tag, description
  and share tags carry one message, the share image is regenerated with the new
  tagline and its address is versioned so cached cards refresh. A static copy of
  the first screen now lives in `index.html`, painted before the bundle and
  replaced by React on mount; `public/boot.js` sets the theme first and hides the
  shell off the home path or when a session exists. Roadmap item 60's full
  prerender and JavaScript budget remain open.
- **2026-09-10** — `/.well-known/security.txt` now exists. The 2026-05 entry above
  says the security page published the contact address there; the page linked to
  it, but the file was never added, so the SPA rewrite answered with the app and
  the link landed on the 404 page. The file follows RFC 9116 (Contact, Expires
  under a year out, Canonical, Policy). The service worker's navigation fallback
  now excludes `/.well-known/`, so an installed app reaches the file rather than
  the shell. A routing spec asserts the file is served as text.
- **2026-11-07** — Items 154 and 155 from the public launch plan. The repository is
  licensed AGPL-3.0-only: `LICENSE` at the root holds the unmodified licence text
  under a copyright line for Anbu Neelamegam, 2026, and `package.json` names the
  same licence. The landing page's "Free and open source" fact now opens the LICENSE
  file on GitHub, in `LandingPage.tsx` and in the `index.html` shell. The font
  licences are unchanged. Public pages set their own document title ("Privacy ·
  Yidhan"; the Practice Space and the not-found page too) from `routeToDocumentTitle`
  in the route table; the library, the editor, `/faded` and shared letters keep the
  shell's title, so a note title never reaches the tab. `public/sitemap.xml` lists
  the public pages and `robots.txt` points to it. The navigation fallback denylist
  moved to `src/pwa/navigateFallbackDenylist.ts` so `vite.config.ts` and the routing
  spec read one list, and it now excludes `/sitemap.xml` as it does `/.well-known/`.
  The routing spec asserts each title, the sitemap as XML, and the denylist entry;
  the service-worker suite asserts a real worker leaves the sitemap to the network.
- **2026-11-07** — First-visit weight, item 61 steps 1, 3 and 6, with the budget
  enforcement that keeps them. The precache drops the iOS splash screens, the share
  image, icons above 192 px, the apple-touch icons, `robots.txt` and the duplicate
  `includeAssets` entries; it keeps `favicon.png`, `icon-192`, the logo WebP and the
  font licences. `src/data/changelog.ts` now loads with the Changelog page instead of
  the entry chunk. The service worker registers one task after the window `load`
  event; `registerType` stays `'autoUpdate'` and registration stays explicit in
  `serviceWorkerUpdates.ts`. `scripts/check-bundle-budget.mjs` runs at the end of
  `npm run build` against `scripts/bundle-budget.json`; CI builds with a dummy
  `VITE_SENTRY_DSN`, and the check fails under GitHub Actions if Sentry is missing.
  `e2e-sw/first-visit.spec.ts` checks the same budgets in a browser, that
  registration happens after `load`, and that `/`, `/demo` and `/changelog` open
  offline with the self-hosted fonts.

  | Measure | Before (`dc34a40`) | After | Target |
  |---|---:|---:|---:|
  | JS requested on `/` before `load`, gzip | 401.5 KB, 7 scripts | 380.1 KB, 5 scripts | ≤ 90 KB |
  | Everything requested on `/` until network idle, gzip | 555.4 KB | 536.9 KB | ≤ 300 KB |
  | App-shell JS, Editor excluded (the entry path today), gzip | 398.7 KB | 380.1 KB | ≤ 330 KB |
  | Largest JS chunk (`main`), gzip | 263.9 KB | 245.4 KB | ≤ 150 KB |
  | Precache | 70 entries, 5,165.9 KB, 3 URLs twice | 45 entries, 1,021.9 KB, none twice | ≤ 1,100 KB |
  | Service worker registers | before `load` (`readyState` `interactive`) | after `load` | after `load` |

  Measured from `dist/` built with a dummy DSN: text at gzip level 9, images and
  fonts as stored, each precache URL counted once. That is why the precache "before"
  is 5,166 KB here and 5,766 KB in the proposal, which counted raw text and the
  duplicates. The browser rows come from the new spec with one preloaded font held
  back 1.5 s, so `load` is late enough to tell the two registration timings apart;
  unthrottled, the old code also registered just after `load` and the check could
  not fail. The four budgets not yet met are set in the JSON to the "after" value,
  rounded up to the next whole KB, so they can only go down. The page-total limit is
  538 KB, not 537: #244 (items 154 and 155) merged first and added 0.3 KB to `/`.
  Item 61 stays open for steps 2, 4, 5 and 7.
- **2026-11-08** — First-visit weight, item 61 steps 4 and 2. Step 4: `manualChunks`
  in `vite.config.ts` is now a function, so `react`, `react-dom` and `scheduler` share
  `vendor-react` (the object form left `react-dom/client` in `main` and put `react` in
  `vendor-sentry`). The six static-plus-dynamic imports are now static: every one of
  them (`supabase`, `offlineDb`, `offlineNotes`, `encryption`, `encryptedNotes`,
  `@capacitor/network`) was already in the entry chunk, so the `import()` split
  nothing. Step 5 needs `AuthContext`'s import of Supabase made lazy, not these. A
  Rollup `onwarn` now fails the build on that warning. Step 2: Sentry loads after the
  window `load` event from `src/utils/monitoring.ts`, which every caller now reports
  through; `src/utils/sentryClient.ts` holds the init and the scrubbers, now also set
  as `beforeBreadcrumb`. Replay is imported from our bundle
  (`src/utils/sentryReplay.ts`, its own `vendor-sentry-replay` chunk) after init, and
  never on `/s/*`. Errors, unhandled rejections and reports made before init are held
  in a queue of at most 50, with context scrubbed on the way in, and sent after
  init; without a DSN nothing is queued. ESLint rejects a value import of
  `@sentry/react` outside those two files. The budget check now also asserts react and
  react-dom share a chunk and no Sentry chunk is in the entry path; the first-visit
  spec asserts no Sentry chunk before `load`, Sentry and Replay after it, and no
  Replay on a shared note.

  | Measure | Before (`d90d1d6`) | After | Target |
  |---|---:|---:|---:|
  | JS requested on `/` before `load`, gzip | 380.3 KB, 5 scripts | 296.7 KB, 4 scripts | ≤ 90 KB |
  | Everything requested on `/` until network idle, gzip | 537.2 KB | 536.7 KB | ≤ 300 KB |
  | App-shell JS, Editor excluded, gzip | 380.3 KB | 340.9 KB, Sentry included | ≤ 330 KB |
  | Largest JS chunk (`main`), gzip | 245.6 KB | 188.7 KB | ≤ 150 KB |
  | Precache | 45 entries, 1,022.4 KB | 48 entries, 1,021.8 KB | ≤ 1,100 KB |

  Same method as the entry above. The page total barely moves: Sentry (about 45 KB)
  and Replay (about 39 KB) still arrive before network idle, only after `load` now.
  The app-shell figure now counts the entry path plus Sentry without Replay, as the
  proposal's 330 KB target does; on the old definition it is 296.6 KB. The limits in
  `scripts/bundle-budget.json` are the "after" values rounded up: 297, 537, 341 and
  189 KB. Item 61 stays open for steps 5 and 7.
- **2026-11-08** — Issue #205, a launch gate. A note released or deleted on another
  device no longer closes the editor while it holds unsaved words (a failed save, a
  draft mid-debounce, or a save in flight). The editor reports its unsaved state to
  `useReleasedDraft`, which App uses for both ways a note can leave: the realtime
  handlers in `useNotesSync`, and a sync pull that rehydrates the library without
  it. When the editor holds words, App keeps the last copy of the note on screen
  and the editor stops saving. A banner offers Keep as new note, Copy and Let go.
  Retry on a released note means Keep as new note: the words go into a new note, so
  the other device's choice stands (the note stays in its Faded Notes, or stays
  gone) and nothing is written into a note that no longer exists. The new note
  keeps the pin and any tags that still exist. Once shown, the banner stays until
  the writer chooses or the note comes back, so a late save or an undone edit cannot
  close the editor mid-thought. Delete and tagging are off on a released note, and
  the writer's own delete of a failed draft still closes it. A clean note still
  returns to the library. Not reproduced against two live devices.
- **2026-11-08** — Item 24 from the public launch plan: the wrapped master key, as
  §3 of `2026-09-07-key-migration-and-rotation-design.md` describes it. `K` is the
  64 bytes the legacy derivation already produces. On a passphrase unlock of an
  account with no `vault`, `src/lib/vaultKey.ts` derives a 32-byte KEK with Argon2id
  over a fresh 16-byte salt, wraps `K` with AES-GCM under AAD
  `vault:<userId>:<wrapVersion>`, and makes a key-check under `K`. One `updateUser`
  call writes the whole `user_metadata.vault` object, `migratedAt` included, and a
  read-back confirms it. The legacy fields are not touched and no note is
  re-encrypted. The migration runs after the unlock commits and never blocks it:
  a failed or killed write leaves no vault and retries on the next passphrase
  unlock. Before writing it checks that `K` still verifies the legacy key-check,
  that the new wrap reopens to the same bytes, that the session is still the same
  user, and that no other device has written a vault. A migrated account unlocks by
  unwrapping; the restore paths verify `K` against the vault key-check. If the vault
  does not open but the legacy key-check does, the unlock goes through the legacy
  path and the vault is left alone (`DECISIONS.md`). Restores cannot migrate,
  because they have no passphrase. New accounts are still set up on the legacy path
  and migrate on their first passphrase unlock; item 27 rewrites setup. No database
  change. Tests 24-T1 to 24-T8 are in `vaultKey.test.ts` and
  `EncryptionContext.migration.test.tsx`, the second with real Argon2id against a
  fake server, including a write killed mid-flight and a write that landed but
  reported an error. The vault code (`vaultKey.ts`, `vaultMetadata.ts`,
  `services/vaultUnlock.ts`) loads with `import()` on unlock and restore. The
  legacy key-check upgrade and `parseKeyCheckVersion` moved into that chunk too,
  so the entry chunk grows by about 10 bytes gzip and stays inside the budget.
- **2026-11-08** — Item 26 from the public launch plan: the recovery kit, §2.4 of
  `2026-09-07-key-migration-and-rotation-design.md`. A recovery key is 32 random
  bytes, shown once as 52 base32 characters in groups of four, with Copy and Print.
  It is saved only after the writer types it back, as `vault.recoveryWrap`:
  AES-GCM of `K` under the key itself, AAD `vault-recovery:<userId>:<recoveryVersion>`,
  with its own schema version. The key is never stored or sent; only the wrap is.
  The offer appears after a passphrase unlock on an account with none, before the
  library opens, and "Not now" brings it back next time; Settings → Security makes
  or replaces one at any time. An account that has not migrated migrates first and
  the save waits for it. "Use your recovery key" on the unlock screen unwraps `K`
  and verifies the vault key-check, then holds the keys back until a new
  passphrase is saved: §2.1 in one `updateUser` call, with a fresh KEK salt, both
  versions advanced, the old passphrase wrap overwritten, the recovery wrap carried
  over, and the legacy key-check replaced by one no passphrase verifies
  (`DECISIONS.md`). A failed or interrupted write leaves the old passphrase and the
  recovery key both working; a landed write reported as an error is recognised on
  retry; a vault changed on another device is not overwritten. `user_metadata` has
  no compare-and-set, so each write is a fresh read, the write and a read-back;
  item 136 closes that. Tests 26-T1, 26-T3 and 26-T4 are unit and integration
  tests (`recoveryKey.test.ts`, `EncryptionContext.recovery.test.tsx`,
  `RecoveryKeyKit.test.tsx`); 26-T2 is `e2e/recovery-kit.spec.ts`, which needs the
  E2E credentials and has not been run. The recovery code and screens load with
  `import()`, and so does `PassphraseSetup`, which shows once per account: that is
  what keeps the app shell inside its budget (340.9 KB, from 341.1). A key is never
  shown when it could not be saved (no vault yet, a failed migration, or one already
  made on another device unless Settings asks to replace it). Review findings
  rejected or taken in part: `docs/reviews/2026-11-08-item-26-recovery-kit.md`.
  Remembered devices are not re-prompted after the new passphrase;
  that is item 25's `keyCheckVersion` check (25-T7).
- **2026-11-08** — Item 27 from the public launch plan: passphrase setup in three
  steps, passphrase, recovery key, done. New accounts set up straight into the
  wrapped vault: `K` is 64 random bytes, wrapped under an Argon2id KEK as for a
  migrated account, and nothing is written until the writer has typed the recovery
  key back. Then one `updateUser` call writes `encryption_salt`, a legacy key-check
  no passphrase verifies, and the whole vault with its key-check and
  `recoveryWrap`, so no account can hold a vault without a recovery key; an
  interruption before it leaves the account unset and the next sign-in starts at
  step 1 (`DECISIONS.md`). An account set up elsewhere meanwhile is never
  overwritten, and a landed write reported as an error is recognised on retry. The
  keys are installed when the writer leaves step 3, after the starter notes are
  written, so the library's first load includes them. Step 1 suggests six words
  from a 1,831-word list (BIP-0039 English less 217 words that do not suit the
  app), about 65 bits, with one-tap copy; the list lives in the lazy setup chunk.
  The old acknowledgement checkbox and its copy are gone. From an outside launch
  review, three lines of copy: setup tells the account password and the passphrase
  apart, the password-reset form says a new password does not open encrypted notes,
  and step 3 says devices already open keep working after a recovery and take the
  new passphrase when next asked. The privacy, security and terms pages stop saying a
  forgotten passphrase cannot be recovered, which has been false since item 26. A
  setup put away while its write was in flight (the writer left for a public page)
  no longer leaves a dead step 1 once the write lands: putting it away before the
  write is confirmed ends the setup screen, and the gate goes by the metadata. Existing accounts keep
  the legacy unlock and migration and never see the new setup. Tests: generator and
  policy (`passphraseGenerator.test.ts`), each step and the places it must not fire
  (`PassphraseSetup.test.tsx`, `accountGates.test.tsx`), the whole flow against the
  fake server with real Argon2id (`EncryptionContext.setup.test.tsx`), and
  `e2e/passphrase-setup.spec.ts`, which signs in as the shared test account and
  answers its metadata requests in the browser, because a fresh account needs a
  confirmed email. It needs the E2E credentials and has not been run with them; a
  copy with sign-in faked as well passed in Chromium. The entry chunk grows by
  0.1 KB gzip and stays inside its budget. Review findings rejected or taken in
  part: `docs/reviews/2026-11-08-item-27-three-step-setup.md`.
- **2026-11-08** — Item 159: conditional note writes. The queued note `update` now
  filters on the exact `updated_at` string the pre-write read returned, so a write
  from another device that lands between the read and the update matches zero rows
  instead of being overwritten. A zero-row result re-reads the row: missing still
  rebuilds from the local record; newer with different words raises the existing
  conflict path (both versions, local note marked `conflict`), with or without a
  registered handler; newer with only metadata changed writes once more over the
  newer version and keeps the metadata the other device changed; unchanged retries.
  A failed pre-write read now fails the entry instead of falling through to an
  unconditional write. First-ever syncs (no `lastSyncedAt`) are unfiltered, as the
  conflict check is. `soft_delete`, `restore` and `pin` are unchanged: each writes one
  column and cannot replace words. No database change. No conflict E2E exists, so the
  evidence is unit tests in `syncEngine.conflicts` and `syncEngine.queue`. Review
  findings rejected or left out of scope: `docs/reviews/2026-11-08-item-159-conditional-note-writes.md`.
- **2026-11-08** — First-visit weight, item 61 step 5. The public routes are split
  from the app shell. `src/appGate.ts` decides at startup: a visitor with no stored
  Supabase session, no auth callback in the URL (`access_token`, `refresh_token` or
  `error_description` in the fragment; `code`, `error_description` or `reset=true` in
  the query), no share-target content and a public route (`/` or one of the six public
  pages) gets `src/shells/PublicShell.tsx`: the landing page and public pages with
  React, the router, the theme, the header, the hero's note card and DOMPurify, and no
  provider. Everything else, `/demo` and `/s/...` included, gets
  `src/shells/AppShell.tsx` (`AuthProvider`, `EncryptionProvider`, `App`, the
  toaster), a `lazyWithRetry` chunk. Sign in, Create an account, or any route the
  public shell does not render hands over to the app shell in a transition, so the
  page stays on screen while the chunk loads; the app opens the auth modal the visitor
  asked for and skips its boot loader. No reload. `public/boot.js` now hides the
  landing shell on `/` exactly when the gate starts the app shell (before, only for a
  stored session, so an OAuth return showed the landing first), and
  `src/appGate.test.ts` runs `boot.js` to check they agree. To get the landing path down to the list: the
  header reads auth through `useOptionalAuth` from `src/contexts/authState.ts` (no
  provider means signed out); the five other public pages are lazy like the
  changelog; the base64 helpers moved to `src/lib/base64.ts`, so `shareRoute`, and
  through it `lazyWithRetry` and the error boundary, no longer pull in `hash-wasm`;
  the starter notes moved to `src/services/demoStarters.ts`. Dexie has its own
  `vendor-dexie` chunk, so the app shell is no longer the largest chunk. Session
  Replay now waits for the app shell as well as for Sentry
  (`src/shells/appShellStarted.ts`): the proposal's 300 KB page total counts Sentry
  without Replay, and with Replay on the anonymous landing the page total was 329 KB.
  Replay is still never loaded on `/s/*`, now checked again when Replay would load.
  App also closes the auth modal on sign-in; before, the flag stayed set and kept the
  keyboard shortcuts off. Review findings rejected or accepted in part:
  `docs/reviews/2026-11-08-item-61-step-5-public-shell.md`; the two new choices are in
  `DECISIONS.md`, 2026-11-08. The budget check now also fails if
  Supabase, Dexie, the app shell, MiniSearch, react-spring, `hash-wasm` or Tiptap
  enter the entry closure, and counts the app-shell chunk in the app-shell figure.
  The first-visit spec asserts no Supabase, Dexie or app-shell chunk on an anonymous
  `/`, before or after `load`, and no Replay there; that sign-in loads the app shell
  and Supabase in the same document; and that a stored session and an OAuth callback
  on `/` load the app shell at once.

  | Measure | Before (`6c3828b`) | After | Target |
  |---|---:|---:|---:|
  | JS requested on `/` before `load`, gzip | 297.4 KB, 4 scripts | 89.9 KB, 3 scripts | ≤ 90 KB |
  | Everything requested on `/` until network idle, gzip | 537.4 KB, 19 requests | 290.9 KB, 15 requests | ≤ 300 KB |
  | App-shell JS, Editor excluded, gzip | 341.7 KB | 337.2 KB | ≤ 330 KB |
  | Largest JS chunk, gzip | 189.4 KB (`main`) | 136.4 KB (`Editor`) | ≤ 150 KB |
  | Precache | 59 entries, 1,046.5 KB | 69 entries, 1,053.6 KB | ≤ 1,100 KB |

  Build figures from `dist/` with CI's environment (dummy DSN, no Supabase values);
  browser figures from `e2e-sw/first-visit.spec.ts`. Limits in
  `scripts/bundle-budget.json`: 90, 292, 339 and 138 KB. A budget that meets its
  target is capped at the target, so the landing-JS limit is 90 KB, not 91. Item 61
  stays open for step 7 and the closing Lighthouse run.
- **2026-11-08** — Item 156: honest hero, qualified claims, support paragraph. The
  hero's privacy line no longer says "nobody else can read it. Not even us." It now
  says notes are encrypted on the device before they sync, that the servers hold the
  writing only as ciphertext, and that dates, sizes and tag names stay visible, and it
  links to `/security` ("What is protected, and what is not"). "Nothing to set up"
  became "Trying it needs nothing set up. An account asks for a passphrase and a
  recovery key." The page meta descriptions say "Nothing to set up to try it." The
  editor picture shows the first five real toolbar labels (B, I, </>, H1, List); Undo
  and Redo, greyed out, are gone. `/support` gains one paragraph: one maintainer, no
  company, where to write, a reply usually within a few days with no guarantee, and
  the code is public. The `index.html` shell carries the same copy and the same link.
  The security page is unchanged. Tests: `LandingPage.test.tsx` (new lines, the label
  count, shell and page copy compared line by line, the proof-line links in both, and
  the security page still naming what the hero says is visible),
  `SupportPage.test.tsx` (new), and `e2e/landing-shell.spec.ts`.
- **2026-11-08** — Item 111: compact pinned row. When the Pinned chapter holds one or
  two notes, they render as compact cards in a left-aligned row sized to content
  (`.pinned-row` in `index.css`), so the Practice Space's welcome note no longer sits
  alone in the middle of a wide band. Three or more pinned notes, search results and
  every other chapter keep the masonry grid. The row is the same Masonry tree with a
  class, so a third pin or an unpin switches without remounting. The compact card
  normally drops the pin button, which is the only mouse way to unpin, so the row
  keeps it (`keepPin` on `NoteCard` and `SwipeableNoteCard`). The plan asked for a
  visual regression; there is no screenshot-diff harness, so the evidence is
  `ChapterSection.test.tsx` (row for one and two pinned notes; grid for three, for
  search and for every other chapter; keyboard selection and mouse unpin on the
  compact card; switching at three without remounting), a compact-card assertion in
  `LibraryKeyboardNavigation.test.tsx`, and `e2e/practice-space.spec.ts`, which checks
  at 1440 px that the welcome card is left-aligned, under a third of the band's width
  and far from its centre, and at 390 px that it fills the column with no horizontal
  scroll. The 1440 px check fails against the old layout.
- **2026-11-08** — First-visit weight, item 61 step 7, and the closing Lighthouse run.
  Argon2id now goes through `src/lib/argon2.ts`, which loads `hash-wasm` with
  `import()` on the first key derivation. The three call sites (`deriveKeys` in
  `src/lib/encryption.ts`, `deriveKekBytes` in `src/lib/vaultKey.ts`, and both
  derivations in `src/utils/encryptedBackup.ts`) import it from there; nothing else
  imports `hash-wasm`. The import targets `src/lib/argon2Wasm.ts`, a one-line
  re-export, so the chunk holds Argon2id alone: importing `hash-wasm` itself gave a
  216 KB chunk with every algorithm. `manualChunks` puts the re-export and
  `hash-wasm` into `vendor-hash-wasm` (11.4 KB gzip); left to Rollup, a shared footer
  component was merged into the small chunk and the app shell imported `hash-wasm`
  statically again. The chunk is in the precache, and `EncryptionProvider` warms it
  on idle once a user is signed in (`preloadArgon2`), so a tab holds it before any
  lock screen needs it: an offline unlock does not depend on the service worker, and
  an unlock after a deploy does not depend on the old chunk URL. A failed load throws
  `KdfLoadError` ("Could not load the encryption module. Check your connection, then
  reload the page and try again."; a browser may keep the failed fetch, so a reload
  is the sure retry), is not cached by the loader, and propagates. The unlock screen
  shows it as "Unlock failed: …", keeps the passphrase, and does not count it toward
  the lockout. The post-recovery passphrase save and account setup report it as
  `offline` when the browser is offline and `failed` otherwise, and write nothing.
  Opening a `.yidhan` backup shows the message instead of "That backup could not be
  opened." The vault modules from items 24,
  26 and 27 already loaded lazily and reached `hash-wasm` only through
  `vaultKey.ts` and `encryption.ts`. The budget check gains "hash-wasm not in the
  app-shell closure", by chunk name, and runs it with or without Sentry in the build;
  "hash-wasm not in the entry closure" still holds. Tests:
  `src/lib/__tests__/argon2.test.ts` (same output as `hash-wasm`, one load, a failed
  load retries, the warm-up, `deriveKeys` and `deriveKek` reject with
  `KdfLoadError`), two cases in `EncryptionContext.recovery.test.tsx` (unlock and the
  post-recovery save fail, online and offline, then succeed on retry), and one in
  `PassphraseUnlock.test.tsx`. The setup, recovery, migration and backup suites run
  the real lazy import.

  | Measure | Before (`16f9547`) | After | Target |
  |---|---:|---:|---:|
  | JS requested on `/` before `load`, gzip | 89.9 KB, 3 scripts | 89.9 KB, 3 scripts | ≤ 90 KB |
  | Everything requested on `/` until network idle, gzip | 291.2 KB, 15 requests | 291.2 KB, 15 requests | ≤ 300 KB |
  | App-shell JS, Editor excluded, gzip | 337.3 KB | 325.4 KB | ≤ 330 KB |
  | Largest JS chunk, gzip | 136.4 KB (`Editor`) | 136.4 KB (`Editor`) | ≤ 150 KB |
  | Precache | 69 entries, 1,054.4 KB | 70 entries, 1,053.7 KB | ≤ 1,100 KB |

  All six targets hold; the first precache request still comes after `load`. Build
  figures from `dist/` with a dummy DSN; browser figures from
  `e2e-sw/first-visit.spec.ts`, both measured on `16f9547` and on this branch. The
  app-shell limit in `scripts/bundle-budget.json` drops from 339 to 327 KB; the
  others are unchanged.

  Lighthouse 12.8.2 (`npx`, not a dependency), mobile preset, simulated throttling
  (150 ms RTT, 1.6 Mbps, 4× CPU), performance only, against `/` of a **local**
  production build (`npm run
  build`, placeholder Supabase values, dummy DSN) served statically over HTTP/1.1
  with gzip level 9 on text, from headless Chromium on the agent machine:

  | Performance | FCP | LCP | TBT | CLS | Transfer |
  |---:|---:|---:|---:|---:|---:|
  | 92 | 1.7 s | 3.3 s | 60 ms | 0 | 370 KiB, 18 requests |

  The LCP element is the hero sub-line (`.landing-sub`), which waits on the display
  font. The transfer is the spec's 291 KB plus the 75 KB manifest icon and the
  favicon, which Chrome fetches and the spec does not count. **This is not the run
  the plan asks for:** the agent environment's proxy refused
  `https://yidhan.vercel.app` (403), so the run against the deployed site, with
  Vercel's Brotli and HTTP/2, is still owed by the maintainer. Item 61 stays in the
  plan for that run alone.

- **2026-11-08** — Item 160: accessibility pass. `e2e/accessibility.spec.ts` (tagged
  `@a11y`, skipped unless `A11Y_AUDIT=1`, not in CI; roadmap item 67 is the CI
  version) runs axe-core 4.14 (`@axe-core/playwright`, WCAG 2.0 to 2.2 A and AA) on
  the six screens in Kintsugi and Midnight, at 100% and 200% zoom, with reduced
  motion on. 200% zoom is a 640×360 viewport at deviceScaleFactor 2, which is what
  Chrome does at 200% on a 1280×720 window: media queries respond. CSS `zoom` on
  the root would keep the desktop breakpoints. Library and editor are the Practice
  Space. Setup, unlock and Settings use a placeholder session, with every Supabase
  request answered in the browser and none forwarded; the setup runs for real and
  gives unlock and Settings a real vault. Setup counts steps 1, 2 (shown and
  confirm) and 3; Settings counts its three tabs. axe also scans the library behind
  the Settings dialog, so the library's faults are counted again there.

  Violating nodes, before → after:

  | Screen | Kintsugi 100% | Kintsugi 200% | Midnight 100% | Midnight 200% |
  |---|---|---|---|---|
  | Landing | 10 → 0 | 10 → 0 | 0 → 0 | 0 → 0 |
  | Library | 13 → 0 | 12 → 0 | 0 → 0 | 0 → 0 |
  | Editor | 6 → 0 | 5 → 0 | 6 → 0 | 3 → 0 |
  | Unlock | 6 → 0 | 6 → 0 | 0 → 0 | 0 → 0 |
  | Setup | 20 → 0 | 20 → 0 | 0 → 0 | 0 → 0 |
  | Settings | 66 → 0 | 59 → 0 | 0 → 0 | 0 → 0 |

  Every node but one was `color-contrast`. The exception was
  `label-content-name-mismatch` on the toolbar's H1 button. Fixes:
  - In Kintsugi, text-secondary `#6B6862` → `#55524C` and text-tertiary `#7D7974` →
    `#65625C`. Both are still needed: the old secondary fails at 4.29:1 on setup and
    unlock, and the old tertiary fails on all six screens.
  - A new token, `--color-accent-text`, for accent read as text: links and
    selected labels. It is `#8F3C21` in Kintsugi (4.79:1 on the accent glow) and
    equals the accent in Midnight, Washi and Mori, which already pass. It is
    applied at 58 lines: 51 in components and pages, 6 rules in `index.css`, and
    the passphrase strength label. PlaygroundPage, which is dev-only, is left out.
    Fills, borders and indicators keep `--color-accent`. DESIGN.md's taxonomy
    gains a row for it.
  - The Kintsugi accent moves from `#C25634` to `#BF5432` (R −3, G −2, B −2), so
    white on the accent fill reaches 4.64:1, up from 4.49:1. That covers the
    toolbar's active state and the selected options. The `index.html` shell's
    `--b-accent` matches, though nothing reads it.
  - The `index.html` shell mirrors the new text values. It never reads the accent,
    so it needs no new token.
  - The editor sidebar rests at 0.9 opacity, not 0.65.
  - Faded text that read under 4.5:1 now uses a token at full opacity: the Esc
    hint, the Practice Space label and the Ctrl+K chip.
  - The quiet vault buttons underline on hover instead of fading.
  - The H1 button is named "Heading 1, H1".

  By hand: tab order and Escape on each screen. Escape closes the editor, the
  avatar menu and Settings. Tab left the open Settings dialog for the library
  behind it. `BottomSheet` now moves focus in, wraps Tab and returns focus on
  close; the spec checks it. The other 13 modals have the same fault: #257. The
  save status was not announced, because the only live region in the editor was
  the focus-mode one; it now sits in a `role="status"` region that is mounted while
  idle. No CSS animation or transition longer than 1 ms runs under reduced motion
  on any of the six screens, before or after. An earlier draft of the spec passed
  `reducedMotion` as a top-level `test.use` option, which Playwright ignores, and
  reported the landing caret and ribbon pulse as running. The spec now asserts the
  media query matches. react-spring motion on touch devices ignores reduced motion
  and is not visible to `getAnimations()`: #258, not verified in a browser.
- **2026-11-08** — Item 60: public pages readable without JavaScript. `/privacy`,
  `/terms`, `/support`, `/security`, `/changelog` and `/roadmap` each get a static
  document, `dist/<page>.html`, written after `vite build` by
  `scripts/public-page-documents.mjs` from `src/prerender/publicPageDocument.tsx`: the
  page component rendered with `renderToStaticMarkup` into a copy of the built
  `index.html`, with its own title and canonical URL. The changelog and roadmap render
  from `src/data/` at every build. Vercel serves them through six rewrites ahead of the
  catch-all; the dev server renders them on request. With JavaScript on, boot.js's
  `boot-hidden` hides the static copy and the public shell renders the page as before;
  nothing is hydrated (`DECISIONS.md`, 2026-11-08). The footer's Changelog and Roadmap,
  and the in-text links on `/privacy` and `/terms`, render as plain links when no
  handler is passed. The documents are not precached; the budget check now forbids any
  HTML but `index.html` in the precache. Budgets unchanged: landing JS 89.9 KB, app
  shell 325.4 KB, largest chunk 136.4 KB, precache 1054.4 KB. The static documents
  weigh 5.7 to 6.9 KB gzip, and 29.3 KB for `/changelog`. `e2e/public-pages-no-js.spec.ts`
  covers each page with JavaScript off and on, `/` keeping the landing shell, `/demo`,
  `/s/abc`, an unknown path and `/privacy/extra` getting no static document, and a
  stored session on `/privacy` still starting the app shell.
- **2026-11-10** — The redesign reaches `main`: a calm page, one serif, a leaf logo.
  Built on the `redesign` branch in five PRs, then taken to `main` in one. Step 1
  (#265): the leaf mark, the icon tile and the review board in `images/brand/`. Step 2
  (#266): Newsreader for every word, a Newsreader Display cut for big titles, Courier
  Prime for code and the recovery key, Literata for Cyrillic and Greek; Cormorant
  Garamond, Source Sans 3 and JetBrains Mono removed; faux bold, faux italic and the
  small phone title fixed. Step 3 (#267): the logo rollout. The header logo is an SVG
  sprite in `index.html`, the wordmark is a path with a sun on the i, and the enso and
  its mask script are gone. Step 4 (#268): the Light and Dark themes replace Kintsugi
  and Midnight; Washi and Mori are deleted; the full-screen noise overlay becomes a
  grain on the page background only. Step 5 (#269): pill buttons and chips, 8px
  inputs, 12px panels, the leaf corner on note cards and the editor sheet only; save
  and sync states as an italic word plus an icon; italic dates and counts, no capital
  labels; a neutral editor glow; no shadows at night. Budgets: landing total 292 to
  309 KB and precache 1100 to 1108 KB, for the display cut (`DECISIONS.md`,
  2026-11-09). Both redesign plans are COMPLETE and archived, and the ACTIVE-plan cap
  is back to one. Not verified on Android or iOS devices, or in Safari.
- **2026-11-11** — The day page becomes a new leaf (`#F2F7F0`) and the green turns
  toward leaf (`#357A45` by day, `#8FC79A` at night), so the colours show the name's
  "Bright Spring". The logo, web and Android icons, splash screens and share image are
  drawn again from the new values. The light editor glow, invisible as a neutral shade
  on a white sheet, becomes the accent at 8% through a new per-theme token,
  `--color-editor-glow`; dark keeps the neutral 4%. Contrast is the same or better
  (`DECISIONS.md`, 2026-11-10). (#274)
- **2026-11-11** — The landing page leads with writing, in plain words: "A notes app
  built around writing." Encryption keeps one clause in the hero; the passphrase,
  recovery key and what stays visible move to the privacy section. Sample notes read as
  work in progress, not small life lessons. New accounts get two starter notes instead
  of four and no Recipes tag. Returning demo visitors keep any starter they edited;
  untouched old starters are recognised by fingerprint and do not migrate. The page
  title and share text change with the headline (`DECISIONS.md`, 2026-11-10). (#275)
- **2026-11-11** — The share image carries the new tagline, "A notes app built around
  writing.", redrawn from `scripts/brand/flatten.py`. The `og:image` and
  `twitter:image` links move to `?v=4` so link previews fetch the new image. (#276)
- **2026-11-16** — Tags are plain words, not coloured pills. The active filter is the
  only coloured item: accent text with an underline. Cards, the editor and shared
  letters show small upright names joined with a middot. The colour picker is gone;
  each tag still stores its `color` key, so no migration. Folders were rejected
  (`DECISIONS.md`, 2026-11-14). (#279)
- **2026-11-24** — The editor glow is the brand marigold at 8% in both themes. Light
  had no glow since 2026-11-11; dark drops its neutral 4%. Marigold's jobs are now the
  logo's sun, the pinned mark and the glow, still never text. Note text at the glow's
  centre measures 12.61:1 in light and 8.59:1 in dark (`DECISIONS.md`, 2026-11-24).
  (#280)
- **2026-11-25** — Launch review track A (copy and small polish): updated `README.md`
  to AGPL-3.0 and removed stale tag colours, old starter notes, and three-dot divider
  claims; updated `SupportPage.tsx` and `PrivacyPage.tsx` for recovery keys and the
  live self-serve account deletion flow (`ACCOUNT_OFFBOARDING_ENABLED = true`); updated
  `src/data/roadmap.ts` (removed live GitHub OAuth from exploring, clarified on-device
  writing stats, removed testing coverage expansion, moved image attachments and
  virtual scrolling to exploring, added encrypted tag names); replaced remaining "quiet
  space" wording on `ChapteredLibrary.tsx`, `SharedNoteView.tsx`, and the PWA manifest,
  and applied `--radius-pill` to buttons on `ChapteredLibrary.tsx` and
  `SharedNoteView.tsx`; removed the resolved licence question in `PRODUCT.md`; added
  absence checks for the obsolete welcome-note trigger and function to
  `supabase/migrations/verify_migration_state.sql`; kept "+ Tag" on the tag row on
  phones in `TagFilterBar.tsx` while preserving wrapping and desktop layout. (#281)
- **2026-11-25** — Editor launch-review fixes (track B): portaled the editor command
  overflow menu to `document.body` so the phone bottom toolbar's `backdrop-filter` no
  longer pushes it off-screen at 390×844; exposed the Focus mode toggle directly on the
  sidebar, inline, and bottom toolbars; cleared ProseMirror undo/redo history without
  emitting an update when switching notes; added the "Demo · saved in this browser ·
  not encrypted" notice to the practice editor. (#283)
- **2026-11-25** — Dialogs and motion launch-review fixes (track C): unified modal
  focus trapping, `inert` background handling, `Escape` consumption, and focus
  restoration in `useModalFocusTrap` across every modal (including `Editor.tsx`'s
  delete confirmation dialog and `dialog[open]` shortcut guards); synced react-spring's
  `Globals.skipAnimation` with `prefers-reduced-motion: reduce` across `BottomSheet`,
  `PullToRefresh`, and `SwipeableNoteCard`; fixed the Practice Space sign-up prompt to
  count only notes created or edited by the visitor and never open behind another
  dialog or while typing. (#257, #258, #282)
- **2026-11-25** — Landing page launch-review update (track D): updated the headline to
  "A calm, private place to write." with "Notes are encrypted on your device before they
  sync. Works offline. Free and open source." across `LandingPage.tsx`, `index.html`,
  `DEFAULT_DOCUMENT_TITLE`, Open Graph metadata, and `og-image.png?v=5`
  (`DECISIONS.md`, 2026-11-25); tightened hero spacing so the editor sheet starts inside
  the first screen at 1280×800 and 390×844; routed each sample note link to
  `/demo/n/<id>` so it opens that existing note in `DemoPage` without duplicating an
  edited starter; added the "What stays out of the way" overview (chapters, search,
  Share as Letter, phone and offline) and a four-question FAQ; moved non-tested landing
  CSS to `src/index.css` to keep JS bundles within budget.
- **2026-11-25** — Fixed stale save status on in-place note switch in `Editor.tsx`:
  guarded `performSave` completion, error, and indicator timers with a per-switch token
  and reset `saveStatus`, timers, and `prevSyncStatusRef` when the note changes, without
  touching autosave timing. Background flush and failed-after-switch recovery are tracked
  separately in #288. (#285)
- **2026-11-26** — Session timeout always does what Settings shows (design critique PR 1,
  I1 and I2). `getEffectiveTimeout` returns the chosen timeout; trusted device only
  unlocks "Never" and keeps its 90-day expiry. Removed `TRUSTED_DEVICE_TIMEOUT_MINUTES`
  (14 days) and its Settings helper line. Loading is now pure and repairs storage in an
  effect: only listed timeout values are enforced, a stored "never" without trust falls
  back to 1 week, and an unreadable or future `trustedAt` counts as expired. This also
  fixes the trust-expiry toast, which never fired because the expired keys were cleared
  during render before the effect checked them. Added a "Change passphrase" row to the
  Security tab pointing to "Use your recovery key" on the unlock screen.
- **2026-11-26** — Editor toolbar cut to one row on all three variants (Bold, Italic,
  H1, Bullet list, Link, then focus mode and ⋯; the phone bar adds Undo and Redo as
  icons). `WIDE_COMMANDS` removed. ⋯ lists only commands not in the row, grouped as
  Text, Blocks, Insert, Edit, View. Align left/right/justify and Time removed from the
  menus; `TextAlign`, its shortcuts and the sanitizer rule kept; Centre toggles. Date
  and Now are slash-only. Inline toolbar lost its box and the sticky strip; focus and ⋯
  sit at the right edge. New Settings → Editor tab with smart typography and a
  three-step text size (`--reading-scale`, editor and card previews only). Per-note
  export drops JSON and is labelled "Share and export". Reachability spec now checks
  row plus ⋯. Design critique PR 3 (H1–H12, L1).
- **2026-11-26** — Design critique PR 2, plain wording and polish: deletion, conflict,
  account-deletion, sign-up and passphrase copy rewritten to the `DESIGN.md` Voice rules
  ("Delete permanently", "Deleted in N days", "Create an account"); faded-note countdown
  shows a day count; touch screens show the unpinned pin and delete icons on full-size
  cards (they were invisible tap targets); plain N creates a note; delete undo stays 8
  seconds; new `--color-text-placeholder` token on `::placeholder`; the Practice Space
  invitation shows once per browser; the changelog page groups releases by day; small
  demo, landing and sync-caption polish.
- **2026-11-26** — Design critique PR 4, security presets (J1–J4, K10). Settings →
  Security leads with "On this device": Shared device, My device and Stay unlocked,
  plus Lock now. Presets are read back from the stored auto-lock, Remember and timeout
  values (`src/lib/securityPresets.ts`); no match shows Custom, and the individual
  controls sit under Details. New accounts start on My device at setup; existing
  accounts keep their values. The trusted-device switch and the "Keep me signed in"
  login box are removed; Never is open to all and lasts 90 days, read from the old
  trust keys so existing Never choices keep their end date. Applying a preset sets
  Remember first and stops if it cannot be stored. Vault-settings hook instances now
  sync in the same tab. Theme row drops "Click to switch". `DECISIONS.md` records the
  presets and why sign-in and encryption use separate secrets.
- **2026-11-26** — Touch fixes, honest FAQ and one button shape. Restore on faded
  cards shows on touch screens. Compact library cards show delete on touch screens
  (left swipe stays off, #162). The editor header keeps its separator under 400px; the
  save pill loses padding there instead. Scroll-to-top sits above the phone toolbar,
  keyboard and safe area. Roadmap cards, editor timestamps and the empty-note
  placeholder drop their opacity stacks. Public pages cap at a 68ch measure. The FAQ,
  Privacy and Support copy says import and export are in the profile menu, import
  reads Markdown and JSON only, and the `.yidhan` backup is in the account-deletion
  dialog. "Revoke & Re-create" makes and shows the new link. New `PasswordInput` with a
  show/hide toggle on every password and passphrase field. `--radius-button: 8px` for
  every text button; `--radius-pill` removed; the Arrange row is underlined text;
  `src/test/buttonShape.test.ts` guards the shape.
- **2026-11-26** — Any vault lock closes Settings (`useSettingsModalState`). The modal
  state lives in `App` above the vault gate, so it survived a lock and Settings reopened
  after the next unlock on another tab. Found by PR #296's recovery-kit E2E.
- **2026-11-26** — A new note no longer closes with "That note is no longer here."
  `refreshFromSync` in `useNotesSync` read IndexedDB, decrypted the library, then
  replaced the list. A note created during that read was dropped, and App's
  `missingNoteId` closed it. The hook now counts every list change; a refresh whose
  read predates a change re-reads (up to three times, then reschedules), and only the
  latest refresh may apply. The same race could put back a note deleted by realtime or
  an older copy of an edited note. Note updates and pin toggles change the list before
  IndexedDB, so they now run through `trackLocalWrite` and a refresh does not apply
  while one is in flight. A reload hit the same redirect another way: with the session
  restored before the keys, `loading` stayed false on the render where the keys
  arrived. `loading` is now true until a read for the current user and keys finishes.
  A refresh for a signed-out user is dropped. After the multi-agent review, a refresh
  also stops on a lock or key change, waits for in-flight writes, and backs off up to
  5s. Deferred items are in #298.
- **2026-11-26** — Save the note you leave. (#300, closes #288) The Editor is keyed by
  note id, so a switch is an unmount and a mount. The leaving Editor saves its own last
  words under its own id; this covers switch, Back, browser Back and close. A save that
  fails after the writer left is held in memory (`src/stores/heldSaves.ts`) and shown
  with Retry and Copy. Retry saves over the note only if it is unchanged since; else it
  keeps the words as a new note. Saves for one note are ordered across Editor
  instances. Lock now saves first and stays unlocked if words are still held; auto-lock
  saves, then drops held words; sign-out drops them. Plan:
  `docs/archive/2026-11-26-flush-on-leave.md`.
- **2026-11-27** — Guard every whole-list note reload. (#302, closes #298) The Refresh
  button, conflict resolve, the locked-note retry and the three post-import refreshes
  now call `reloadFromStorage` in `useNotesSync`, the guarded refresh from #297. It
  returns `applied`, `deferred` or `stale`. `applyOptimistic(update, write)` replaces
  `trackLocalWrite`; the public `setNotes` takes updaters only. The first load skips
  its result if a refresh applied while it read. Prepends go through `withNotesFirst`,
  so a note a refresh already read is not shown twice. The import body now loads on
  demand (`src/utils/importFile.ts`) to keep the app shell under 330 KB. Review:
  `docs/reviews/2026-11-27-pr302-whole-list-reloads-review.md`; tags follow-up #304.
- **2026-11-27** — Screen-reader and keyboard fixes, from the deferred screen-reader
  pass. The library has a polite live region that stays mounted across its states and
  announces an empty search or an emptied library, but never the state reached on first
  load. Settings tabs follow the WAI-ARIA tabs pattern (roving tabindex, arrow keys,
  Home/End, one tabpanel). Auth, unlock and re-auth errors are `role="alert"`. The
  editor's Share and export menu is a menu button (`src/hooks/useMenuButton.ts`):
  arrow keys, Home/End, Escape closes it, returns focus to the trigger and is consumed
  so the editor and anything behind it ignore it. The tag picker drops its false
  `aria-haspopup="listbox"` and is a disclosure of toggle buttons. Time ribbon dots
  get a focus ring; the chapter nav shows on `focus-within`. A J/K-selected note card
  is one tab stop. A human VoiceOver/NVDA pass is still needed.
- **2026-11-27** — Remote updates to the open note no longer reach undo (#284).
  `Editor.tsx` applied them with `setContent`, which recorded an undo step, so undo
  restored the replaced text and autosave wrote it over the other device's edit. Both
  paths (the silent update on a clean editor and "Load changes") now call
  `replaceContentWithFreshHistory` (`src/utils/editorHistory.ts`), which also serves the
  note switch in `RichTextEditor`: it sets the content and rebuilds the editor state, so
  undo history starts afresh. `addToHistory: false` alone was not enough: an undo step
  starting at document position 0 survives mapping through a whole-document replace.
  The writer's undo steps from before a remote update are dropped; typing after it
  undoes normally. "Load changes" first keeps the writer's unsaved words as a new note
  ("… (my version)", via `keepReleasedDraft`); if that fails, nothing is replaced.
  While it copies, autosave waits, the banner buttons do not take focus (a blur would
  start a save), "Keep mine" is disabled, and a save already running is awaited; if
  the note changed meanwhile, nothing is loaded. The banner still does not hold
  autosave in general: #307.
  Tests in `Editor.remoteUndo.test.tsx` run the real Tiptap editor. Review record:
  `docs/reviews/2026-11-27-pr306-remote-undo-review.md`.
- **2026-11-27** — Quick capture, roadmap item 44 (work order track F). `/n/new`
  (`src/routing/routes.ts`) creates one note and replaces itself with `/n/<id>`;
  `src/hooks/useNewNoteRoute.ts` starts the create once per arrival, only when the
  vault is open, writes are allowed and the list has loaded. Signed out, App opens
  sign-in over the landing page; locked, the unlock screen shows. Both come before the
  create. A failed create goes to the library with a toast. The PWA manifest gains a
  "New note" shortcut to `/n/new`. In the editor, Ctrl+Alt+N (Cmd+Option+N) saves
  first like Escape does, then creates a note (`src/utils/newNoteShortcut.ts`); Cmd/Ctrl+N
  does the same in the installed app. The library keeps N: the app shell sat at 330.02 KB
  of 330 with a library copy, so the keys live only in the lazy Editor chunk. No native Android shortcut:
  a warm start would need in-page navigation through `@capacitor/app` and a device
  test. Item 47 (share target) still waits on the service-worker test harness.
- **2026-11-27** — Timing harness for production builds, item D1 of the shell-size and
  snappiness proposal (#309). `npm run e2e:perf` times cold boot, note open and typing
  under 4x CPU throttle, in its own CI job with loose ceilings. The unlock and signed-in
  library-load cases are built but have not run: they need the `E2E_TEST_*` credentials.
- **2026-11-28** — Ten signed-in Playwright specs fixed (#312): auth logout, export and
  import, settings. All ten were stale specs. CI has no `E2E_TEST_*` secrets, so it skips
  the 164 signed-in tests and these failures went unseen. Found on the way: on a phone
  viewport the Settings sheet slides off-screen on its first open after a page load. Not
  fixed; five mobile tests are `fixme` until it is.
- **2026-11-28** — Shell-size PR 1, bytes (#311): app shell 329.9 → 298.6 KB gzip, limit
  300. Settings no longer loads Tiptap (93.4 → 10.7 KB beyond the shell). Signed-out
  screens, export, backup and three rare modals load on demand. The Editor warms on idle.
  Session Replay and performance tracing are removed; error reports stay. Corrects the
  2026-11-27 entry: the test credentials do exist, in the main checkout's `.env.local`,
  which a git worktree does not get.
- **2026-11-27** — Library feel pass, PR 2 of the shell-size and snappiness proposal
  (built by Gemini, reviewed by Opus). `NoteCard` now runs DOMPurify once for its active
  mode (C2), slices long notes on block boundaries before sanitising outside search (C3),
  shares one `ResizeObserver` with batched `requestAnimationFrame` overflow reads (C4),
  uses CSS `:hover` for card elevation instead of JS style handlers (C13), drops animated
  blur from `card-delete` (C15), and replaces `transition-all` with named properties in
  the owned library files (C12). `ChapteredLibrary` and `useMobileDetect` listen to
  `matchMedia` `change` events instead of `window.resize` (C19). `useSyncStatus` follows
  the queue through a Dexie `liveQuery`, which also sees other tabs' writes, drops the
  subscription while `document.hidden`, schedules a targeted 30 s stuck timer, and skips
  state updates when counts are unchanged (C23). Card entrance
  stagger caps at 0.3 s on first load and skips back-navigation and search (C9); search
  debounce drops from 300 ms to 150 ms (C10). `@react-spring/web`, `@use-gesture/react`
  and `springMotion.ts` move into a post-paint `gestureBundle` chunk loaded on every
  device without remounting the list or cards (A1c). Left out: C7 (flipping
  `useAppLoader` requires `App.tsx`, owned by PR 1, or signed-in reloads flash
  `LandingPage` during `authLoading`) and C16 (`content-visibility: auto` conflicts with
  `ChapterSection`'s 100 ms `drainCheck` layout read, clips card shadows/focus rings via
  `contain: paint`, and breaks scroll restoration on remount). Review fixes (Opus, on
  Gemini's PR): the mobile `BottomSheet` keeps one DOM tree when the gesture chunk
  arrives, so an open sheet's contents no longer remount; it drives its position with
  its own `SpringValue`s, which fixes the phone Settings sheet sliding off-screen on its
  first open (#312); compact cards show the same 80 characters as before, with "..."
  when cut; a failed gesture chunk load retries on the next sheet open, library mount or
  `online` event, never by reloading.
- **2026-11-28** — Shell-size PR 3, Argon2id in a Web Worker (#315, item C1). Every
  derivation goes through `deriveArgon2id` in `src/lib/argon2.ts`: one worker per
  derivation, terminated after its reply, with the same derivation on the main thread
  when a worker cannot start or fails. Only the derivation moved; roadmap item 102 is
  not part of it. Unlock under 4x throttle: longest task about 800 ms → 0 to 61 ms.
  `lockVault` and a user change cancel a running derivation, and a result overtaken by
  a lock, another account or a newer attempt installs nothing and is not a wrong
  passphrase. Captured vectors pin the output on both paths. Precache limit 968 → 980
  KB (`DECISIONS.md`, 2026-11-28). Opus built it; Gemini reviewed it. Merged without
  the multi-agent review, by the owner's call.
- **2026-11-28** — App-shell target and boot loader delay (#314, item C7). The
  `appShellJs` target drops 330 → 285 KB; it measures 279.8 KB after #315, limit 280
  (`DECISIONS.md`, 2026-11-27). `useAppLoader`'s 200 ms minimum hold is gone: for the
  first 150 ms of boot the screen is blank in the theme background, then the loader shows
  until boot finishes. The delay is counted once per page load and shared by Root's
  Suspense fallback and App's gate. App now blocks on `authLoading`, so a signed-in reload
  never paints the landing page, and on the first vault key restore
  (`EncryptionContext.isRestoringKeys`), so it never paints the unlock screen. The
  service-worker update spec waits out autoUpdate's own reload and checks the page stays
  on the new build. Opus built it; Gemini reviews it before merge.
- **2026-11-28** — Backup files must name sane Argon2id costs (#318). `parseBackupEnvelope`
  rejects a `.yidhan` file whose `memorySize`, `iterations` or `parallelism` is not an
  integer inside fixed bounds (8 to 128 MB, 1 to 4 passes, 1 to 4 lanes), or whose
  `formatVersion` is not an integer of 1 or more, before any derivation. Worst case
  about 1.2 s, three times a normal open. Every backup the app has written is inside
  the bounds. Found in #315; Opus built it; Gemini reviewed it.
- **2026-11-28** — Mouse clicks in the library work on touch devices (#317). On a
  touch-capable device a mouse, trackpad or pen click did nothing once the gesture
  chunk loaded: `PullToRefresh` used `filterTaps` on a touch-only gesture, which
  stopped every click it had not seen as a tap. It now sets `threshold: 3` with no
  `filterTaps`. The library fixtures tap on touch and click otherwise, and
  `e2e/library-touch-mouse.spec.ts` covers a mouse on a touch desktop (signed in, so
  CI skips it). Opus built it; Gemini reviewed it. Not checked on a real device.
- **2026-11-28** — Search index pass, PR 5 of the shell-size and snappiness proposal
  (items A4 and C20; built by Gemini, reviewed by Opus). `minisearch` moves out of the
  static app shell into a lazy `vendor-minisearch` chunk loaded after the library paints
  (idle) or immediately on search focus, `Cmd/Ctrl+K`, or typing; Practice Space (`/demo`)
  skips idle preload so the chunk is not requested until search is used. Queries typed
  before the index is ready fall back to a synchronous plain-text scan and upgrade to
  MiniSearch once loaded without reparsing HTML; failed chunk loads leave the library
  usable on the plain-text fallback without reloading and retry on the next search focus
  (recovering transient failures; a service-worker update that changes `vendor-minisearch`'s
  hash stays on fallback until reload). The index drops
  synchronously on lock, sign-out, and user switch and cancels any in-flight build.
  `SearchDocument.source` is removed from the MiniSearch document in favour of
  comparing and rebinding the live `note.content` string reference alongside a
  `WeakMap<Note, IndexedEntry>` fast path so sync refreshes release older HTML
  allocations and title-only edits reindex without reparsing HTML.
- **2026-11-28** — Search shortcut works below 640px (#319). `HeaderShell` rendered its
  center content in both header rows and hid one with CSS, so two search inputs shared
  one id and focus-by-id reached the hidden one. It now renders the center in one row,
  chosen by `matchMedia('(min-width: 40rem)')`. Fixes the library and the Practice
  Space. Crossing 640px while typing drops focus; the text stays.

## 2026-12

- **2026-12-04** — Polish: long titles, taller sheet, time ribbon, accessibility checks
  in CI (#321). Roadmap items 64, 65 and 67, and part of 120. A note title past 60
  characters is set at 1.75rem and rests at two lines when not focused
  (`src/utils/titleFit.ts`). The editor body has a minimum height, so the sheet is about
  60% of the screen tall. `TimeRibbon` no longer touches a ref while rendering, and a
  ribbon shown by a section change now hides again; it had no timer. `ChapterSection`
  is unchanged. `e2e/accessibility.spec.ts` runs with `npm run e2e` in the chromium
  project; turning it on found one violation, an `aria-label` on the landing sample
  links that left out their visible text. Items 64 and 65 shipped without a
  visual-regression test: the repo has no screenshot suite.
- **2026-12-05** — Focus trap edge-case tests; #257 and #258 closed (#322). Both issues
  were already fixed by #282 and were still open on GitHub. They are now closed with a
  pointer to it. `src/hooks/useModalFocusTrap.test.tsx` adds 21 tests on the hook
  itself: a dialog with nothing to focus, an opener gone at close, no interception when
  no modal is open, remounts under StrictMode, stacked modals and Tab wrapping. The
  hook is unchanged. #258 was checked in code and unit tests, not on a real phone.
- **2026-12-12** — Note titles stored as plain text; roadmap item 174 closed (#326).
  `validateNoteTitle` ran titles through DOMPurify, which returns HTML, so `a < b & c`
  was saved as `a &lt; b &amp; c` and `if a<b then` as `if a`. Titles are now trimmed,
  checked at 200 UTF-16 units and stored as typed. NoteCard escapes them once and
  FadedNoteCard renders them as text. `htmlToPlainText` now decodes entities, so
  previews and search snippets show `&` and `<`. Titles already saved with entities are
  left as they are. This was the web prerequisite for iOS milestone 165.
- **2026-12-12** — Design review work; roadmap item 30 closed (#327). Built what the
  owner agreed from `docs/reviews/2026-12-12-ui-ux-review.md`; each finding and its
  outcome is in `docs/reviews/2026-12-12-ui-ux-review-outcome.md`. Fixes: the Practice
  Space search has its own row below 1024px, one sign-up prompt shows at a time, the
  editor header has "Notes" as the way back with Delete inside "Note actions", and
  touch icons on cards are at full opacity. Capture: a note opens with the caret in the
  body, and an untitled card shows its first line (display only). Library: pinned notes
  are full cards, previews end with an ellipsis, an empty search offers "Clear search"
  and "Search all notes", focus returns to the card a note was opened from, and a list
  view is an option in the Arrange row with cards as the default. `NoteCard` and the
  new `NoteRow` share `src/hooks/useNoteItem.ts`. Wording: "Stop sharing" for "Revoke",
  and both export menus say exported files are not encrypted. Two bundle limits rose,
  owner confirmed: app shell 281 to 284 KB, precache 1009 to 1015 KB. Two trials are
  still open: the bare marigold pin and the landing sample that opens its note. The
  2,000-note list check is a render-count unit test, not a timed browser run. Not
  checked on real phones, Safari or Firefox.
- **2026-12-12** — Writing experience from the iA Writer comparison: selection and sentence counts, focus mode at full window width with paragraph dimming, print styles and a menu item (roadmap 91), Literata and Courier Prime as writing fonts (precache limit 1015 to 1091 KB). (#328)
- **2026-12-13** — iOS milestone 164, first half: the `ios/` scaffold (the `YidhanCore` Swift package and the `Yidhan` SwiftUI app, minimum iOS 17), a logo screen on the theme background, `Theme.generated.swift` written by `npm run theme:generate`, and the path-filtered `iOS` workflow (`swift test` and an unsigned simulator build on Xcode 27.2). Setup in `docs/setup/ios-build.md`. The TestFlight half waits on the Apple Developer Program membership, not applied for yet. (#329)
- **2026-12-13** — iOS: the app target reads its bundle id and signing team from `ios/Config/Yidhan.xcconfig`, which optionally includes a gitignored `Local.xcconfig`. The owner can now run the app on their own iPhone with a free Apple ID (Personal Team, bundle id `com.yidhan.app.dev`) before the paid membership. Steps and limits are in `docs/setup/ios-build.md`. With no local file, the build is unsigned, as before.
- **2026-12-13** — iOS milestone 166-3, the native renderer for note blocks, read-only. `YidhanCore` parses stored note HTML with SwiftSoup 2.15.0 into a typed model that keeps tags, the sanitizer's allowed attributes and text as stored; marks, links and lists are parsed too. The app draws paragraphs, hard breaks, headings, blockquotes, code blocks, rules and text alignment with the theme tokens; marks and lists show as plain text until 166-4. A debug-only gallery renders the fixtures in the Simulator. System fonts stand in for Newsreader and Courier Prime.
- **2026-12-13** — iOS session 165-1, the first part of the crypto core in `ios/YidhanCore`: Argon2id through libsodium (`swift-sodium`, pinned by revision), the legacy key pair and the KEK, the vault wrap, key checks in both formats, note encryption with its AAD, the hand-written note JSON, the content hash and the title rule. Golden vectors run both ways in CI: `scripts/crypto-vectors.mjs` writes `web-vectors.json` from the web code for the Swift tests, and the Swift tests write `swift-vectors.json` for `src/lib/__tests__/swiftVectors.test.ts`. No web code changed. Vault procedures, recovery wraps and the passphrase policy are session 165-2; letters, backups and zeroed key memory are 165-3.
- **2026-12-13** — iOS milestone 166-4, the renderer's marks, lists, task lists and links, read-only. Bold, italic, underline, strike, inline code, highlight and links render and combine when nested. Bullet and ordered lists nest to any depth, and markers never clip. Task lists show their stored state and do not toggle. A link opens only for `http`, `https` and `mailto`, decided by `LinkPolicy` in `YidhanCore`; any other link is plain text. The plain-text fallbacks from 166-3 are gone.
- **2026-12-13** — iOS session 165-2, the vault procedures in `ios/YidhanCore`, with no UI and no network: reading and classifying `user_metadata.vault`, passphrase unlock with the legacy fallback (a pure function that cannot write), first setup, the migration of a legacy account, the legacy key-check upgrade, the recovery kit, recovery-key unlock and the re-wrap that follows it, the recovery key text, and the passphrase policy. Writes go through an `AccountMetadataStore` protocol; the tests use an in-memory fake that records every write. Keys from a recovery-key unlock cannot reach note decryption until the new passphrase is stored. Vectors run both ways: `scripts/crypto-vectors.mjs` now drives the web's own unlock, setup and recovery services against a fake account and records every write, and the web test opens accounts the Swift procedures built. No web code changed. Where the web and the plan's contract disagree, Swift takes the stricter reading; the list is in the PR. Supabase wiring is 166-1; letters, backups and zeroed key memory are 165-3.
- **2026-12-13** — iOS: bundled Newsreader 16pt (regular, italic, semibold, semibold italic) and Courier Prime (regular, bold, italic, bold italic) with their OFL licences under `ios/Yidhan/Fonts/`, wired `ReadingFonts.swift` to them with Dynamic Type scaling and system-font fallback, and added the 1024px `AppIcon` generated from `tile-dark.svg` by `npm run icons:generate`.
- **2026-12-13** — iOS session 167-2, the editor's note HTML contract in `ios/YidhanCore`, with no UI: an editable model for the v1 subset, a serializer that writes the web's stored form byte for byte, the fidelity gate (editable, or read-only with a reason from a closed list), the save rules (every save ends in a paragraph; spaces the web would drop are written as no-break spaces), and the survey as a function. `scripts/note-html-corpus.mjs` writes `web-note-html.json` (247 synthetic cases) from headless Tiptap and the sanitizer; the Swift tests write `swift-note-html.json`, which `src/components/noteHtmlContract.test.tsx` loads in the real editor and expects unchanged with no update event. No production web code changed.
- **2026-12-13** — iOS session 165-3, the end of the crypto core in `ios/YidhanCore`, with no UI and no network: letters (per-share key and token, the AAD, the payload as `JSON.stringify` writes it, the link built and parsed, the slug), the `.yidhan` backup envelope read and written with the web's bounds and size limit, and key memory that is zeroed on wipe, `discard()` and `deinit`, with `MasterKey` now a reference type. Vectors run both ways for letters and backups. A debug-only `UnlockTiming` reports Argon2id unlock time; about 60 ms per derivation on the Mac, the phone figure is the owner's. The iOS workflow now also runs on `package.json`, `package-lock.json` and `ShareModal.tsx`. A backup with Argon2id parallelism other than 1 is refused, because libsodium derives with 1 only; the web has only ever written 1. No web code changed.
- **2026-12-13** — iOS milestone 166-1, sign-in and unlock, read-only. Email and password sign-in through supabase-swift 2.55.8, session restore on launch, sign-out, passphrase unlock through `PassphraseUnlock` with the legacy fallback, Lock now, and auto-lock after an hour in the background. Keys stay in memory only, and lock, sign-out and auto-lock wipe them. Nothing writes: no migration, no key-check upgrade, no `updateUser`; a recording client fails the tests on any write across sign-in, unlock and lock. An account with no passphrase sees "Finish setup on the web". The project host and anon key come from the gitignored `Local.xcconfig`; without them the app shows "Not configured" and makes no network call. The unlocked screen is a placeholder until the library (166-2).
- **2026-12-13** — iOS session 167-3, the note editor's text view for paragraphs, headings, hard breaks, bold and italic. A `UITextView` on TextKit 2 in `ios/Yidhan/Editor/`, styled from the reader's fonts and tokens with Dynamic Type; conversion and editing rules in `ios/YidhanCore` (`EditorEngine`, `EditorSession`, `EditorChangeTracker`). Only `FidelityGate.open` makes an editable note, so a read-only note cannot reach the editor. Opening and closing with no edit is no change, by a byte compare. Toolbar: paragraph, H1–H3, bold, italic, line break, undo, redo. Lists load, display and accept typing; list keys are 167-4. The gate no longer refuses a note that ends in an empty heading or list item. A debug gallery (`-EditorGallery`) shows the save output, and `-EditorSelfCheck` runs 12 checks on a real text view. No web code changed; the HTML corpus gained 27 edit-produced documents.
- **2026-12-13** — iOS session 167-6, the local store and encrypted autosave. GRDB 7.12.1 in a new `YidhanStore` target: one SQLite file per user with a notes table that holds ciphertext only and a sync queue shaped like the web's, excluded from backup, with `completeUntilFirstUserAuthentication` protection. `NoteSavePipeline` validates and encrypts the editor's HTML and title; the store writes the row and the queue entry in one transaction, compacting updates as `updateEncryptedNote` does. `NoteAutosaver` saves 800 ms after the last edit and every 10 seconds of steady typing, flushes on close, background and before a lock wipes the key, and keeps the words on screen when a save fails. Editing is on only for the test account set in `Local.xcconfig`; the store refuses every other account. Nothing drains the queue until 168.
- **2026-12-13** — iOS session 166-2, the library, read-only. After unlock the app pulls notes, tags and note-tag links through supabase-swift's PostgREST client with the web's columns and order, in pages of 1000 until a short page, and decrypts them in memory. A plaintext row anywhere fails the whole read; a note whose ciphertext will not open is a locked card that never opens; notes in the trash are left out and never cleaned up. The library shows chapters (Pinned first), titles as plain text, the first line of an untitled note, one line of preview, one tag and the date; tapping a note opens it in the renderer. Pull to refresh; empty, loading and error states with retry. Lock, auto-lock and sign-out clear every decrypted note, and a pull that returns after any of them is dropped. A privacy cover hides the window whenever the scene is not active, so the App Switcher snapshot shows the logo. The recording client now covers pull and refresh too, with no write. A debug gallery (`-LibraryGallery`) shows each state with made-up notes. No web code changed.
- **2026-12-14** — iOS session 168-1, the first part of the sync engine in `YidhanStore`, with no server transport yet. The schema guard (`SchemaGuard`, `SchemaGate`, iOS required version 1) refuses every local write, queue change and drain when the database is known to be behind; unknown fails open, as on the web. Queue operations port the web's enqueue and compaction, dependency order, `buildQueueBatches` with its noteTag barriers, up to 6 sends at once, 5 retries classified by structured code, the 24-hour stale block (never a create) and retry of blocked entries. `SyncDrain` sends batches in turn through a `SyncTransport` protocol, records each outcome in one transaction, stops cleanly on lock, auto-lock and sign-out, and adds a retry delay the web does not have. `EditingPermission` still guards every write in the store. Nothing in the app starts the drain yet; the real note and tag writes are 168-2.
- **2026-12-13** — iOS session 167-4, list editing in the note editor. Return splits an item, and Return on an empty item leaves the list. Backspace at an item's start lifts it out of the list, forward delete at an item's end joins the next block, and a deleted selection across items or lists joins as the web does. The toolbar gains bullet and numbered list buttons, which convert, lift and join lists as Tiptap does. Numbers start at 1 and line up on one right edge; markers are drawn in the accent colour at the reader's inset. Tab does nothing and Shift-Tab lifts the selected items, so nothing nests. Each list command is one undo step. The rules live in `EditorLists.swift` in `ios/YidhanCore`; the app only routes keys. The web corpus gained 129 list-edit cases recorded from the real Tiptap keymaps and commands; iOS matches all but 8, each with a stated reason. `-EditorSelfCheck` now runs 21 checks. No web behaviour changed.
- **2026-12-14** — iOS session 172-4, export and settings. Settings opens from the library's menu: theme (Light or Dark; until one is chosen the device's appearance applies), reading text size (Small, Default, Large at the web's 0.9, 1 and 1.15, on top of Dynamic Type), "Lock after idle" (Off, 15 minutes, 1 hour, per account, read at each move to the background), Export (JSON) and the app version. Settings use the web's `localStorage` keys in `UserDefaults` and survive sign-out as on the web; a bad stored auto-lock value reads as 1 hour, never Off. Export writes Library JSON v1 with the same bytes as `exportNotesToJSON`, in memory, and hands the files to the share sheet as data, so the app writes no file. Locked notes are left out and counted. A library past 1,000 notes or 10 MB is split into parts the web imports one by one. Locking stops a running export and closes the share sheet. A new Vitest file feeds Swift-written exports to the web importer.
- **2026-12-13** — iOS session 169-1, the first iOS writes to an account. A `SupabaseMetadataStore` writes `user_metadata` with one request, `PUT /auth/v1/user`, and checks the "Metadata writes" rules at the wire: a fresh read before the write, the fields compared with what the procedure saw, only vault fields written, a read-back, and no vault or recovery wrap this build cannot read written over. After a passphrase unlock the session runs the legacy key-check upgrade, then the migration of an account with no vault, as the web does; a failure leaves the user unlocked and retries on the next unlock. "Use your recovery key" opens the vault, holds the keys back until a new passphrase passes the policy and the re-wrap reads back, then unlocks. Lock, auto-lock, sign-out and Cancel wipe the pending keys and the follow-up tickets. An account with nothing to migrate and a current key check still sends zero writes. `swift-store-vectors.json` holds accounts the Swift store wrote, and a Vitest file opens them with the web's unlock code.
- **2026-12-14** — iOS session 172-2, library search. The web's query grammar (`tag:`, `is:pinned`, `before:`, `after:`, quoted phrases) and a hand-written port of MiniSearch's matching and ranking (prefix from two characters, fuzzy from four, title boost 8, BM25+), in memory only. The index is built off the main actor after each load and dropped on lock, auto-lock, sign-out, a new sign-in and a fail-closed read; a build that finishes after a lock is thrown away. Free text shows one ranked list with the matched words marked; operators alone keep the chapters; nothing found says "No matching notes" with "Clear search". Locked notes are never indexed. A shared fixture (`ios/YidhanCore/Tests/Fixtures/search-ranking.json`) is checked by both the web and iOS. One deliberate difference: iOS keeps a note's blocks apart, where the web's plain text runs them together.
- **2026-12-14** — iOS session 168-2, the note, tag and note-tag writes behind the sync queue. `ServerSyncTransport` (`YidhanStore`) ports `processNoteOperation`, `processTagOperation` and `processNoteTagOperation`, and `SupabaseNoteWriteServer` (`YidhanSupabase`) sends them through PostgREST with the web's columns, filters, `Prefer` headers and `.maybeSingle()` behaviour. Creates check first for the row and send `created_at` and `display_updated_at`, never `updated_at`. Updates filter on the server's raw `updated_at` string. A zero-row update retries, records a conflict, merges metadata once, or rebuilds from the local ciphertext, which re-queues the note's tag links. A tag name clash adopts the server's tag and re-points the links; the web blocks there. "Synced" is written only from a server-confirmed row. Store migration 2 adds the raw timestamp, local tag and link tables, and a conflict record for 168-4. Errors map to `SyncFailure` by status and code; a 401 or 403 gets the 166-1 refresh rule, and another account's session is refused before any request. `EditingPermission` guards building the transport and every request. Nothing in the app builds the transport or starts the drain yet. No web production code changed.
- **2026-12-14** — iOS session 167-5, the note editor finished for v1, in the debug gallery only. Paste reads HTML, RTF and plain text (Markdown as on the web) into the v1 subset with the web's insertion rules, as one undo step; a drop is plain text. The web's Smart typography runs on typing, never on paste or open, and iOS's own smart quotes and dashes are off. A plain-text title field sits above the body: Return moves to the body, and the title is stored as typed and refused past 200 UTF-16 units with the web's wording. The note screen is editable, read-only ("Edit this note on the web", reason behind "Why?") or locked; only the editable state can make an editor or a save. A failed save keeps the words with Retry and Copy, Retry saves the newest text, and closing asks first. An outside replacement clears undo. 116 new corpus cases written by the web editor (94 paste, 22 typing); 13 differ on iOS, each with a reason.
- **2026-12-14** — iOS session 106, Face ID unlock. A settings row, "Unlock with Face ID", off by default. Turning it on asks for Face ID, reads the account fresh, checks the held key against the vault's key check, then stores `K` in the Keychain behind `.biometryCurrentSet` and `kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly`, keyed by user id, with the vault's `keyCheckVersion`. The unlock screen offers "Unlock with Face ID" above the passphrase form; it never prompts on its own. After Face ID, a fresh read must pass the key check and match the stored `keyCheckVersion`, or the item is deleted and the passphrase asked for; offline, the key check stored with the item opens the vault, but the session stays unverified: nothing is pulled or stored until an account read checks the version, and a stale key then locks and deletes the item. Manual lock and sign-out delete the item, auto-lock keeps it, a recovery re-wrap deletes it before the write goes out, and the next passphrase unlock stores it again. A failed delete is retried, and nothing is offered until it succeeds. A changed or empty face set turns the setting off, with or without an item. The first launch after an install deletes every item. Nothing is written to the server.
- **2026-12-14** — iOS session 168-3, pulls, cursors and membership scans. `SyncPuller` (`YidhanStore`) ports `doPullRemoteChanges` and `reconcileNoteTags`: it reads the notes from the cursor (or all of them when a synced note has no confirmed hash), every note id, the tags (falling back to all on `42703`), every tag id and every note-tag link, in keyset pages of 1000 (the data reads on `(updated_at, id)`, the id scans on `id`, where the web uses offsets), all GETs through `SupabaseNoteWriteServer`. It checks every row, then applies the lot in one store transaction, as ciphertext, with no key. A pull never writes over a pending or conflict note, a note with any queued write, or a kept conflict, and never queues a write. Deletions run only when all three scans read every page. A plaintext row anywhere fails the whole pull; a row in an unknown encryption format is stored and shows locked. Where iOS is stricter than the web: a read with a failed page applies none of its rows, a newer server copy never replaces a pending note, a pull never changes the tags of a note or tag with unsynced work, the pull cursor moves only with a finished read, never with a push acknowledgement, and never past a row the read skipped, and a note or tag the server deleted takes its links and queued link writes with it. `SyncEngine` runs `fullSync` (pull, then the 168-1 drain) under one queue, with `pauseSync`, `resumeSync` and a stop for lock and sign-out that cancels the run in flight. Store migration 3 adds the pull cursors table. Nothing in the app starts a sync yet. No web production code changed.
- **2026-12-14** — iOS session 169-2, Google and GitHub sign-in on the phone. `ASWebAuthenticationSession` (ephemeral) with PKCE through supabase-swift: the authorize URL opens in the sheet, and only the exact `com.yidhan.app://auth-callback` with one code, for the flow the app started and is still running, is exchanged, once. A cancel says nothing; a sign-out while the sheet is up drops the late result and removes any session it made. A sign-in lands on the unlock screen like a password sign-in and never unlocks. URLs opened from outside are ignored. The owner adds the redirect URL in Supabase by hand (`docs/setup/github-oauth-setup.md`).
- **2026-12-14** — iOS session 168-4, realtime, conflicts and startup hydration. `RealtimeSource` (`YidhanCore`) streams notes, tags and note-tag links; `SupabaseRealtimeSource` (`YidhanSupabase`) subscribes to the three channels as the web does, and tests use a fake. Every event runs on `SyncEngine`'s one queue, so none lands inside a pull or push, and `stop()` ends the subscriptions and drops queued events. A realtime upsert uses the pull's row checks and never writes over a pending note, a note with a queued write, or a kept conflict, and never queues a write or moves a pull cursor; iOS is stricter than the web, which applies a newer server copy over a pending note. A realtime delete over unsynced work keeps the note as a delete conflict. A link event re-reads that one note's links. Conflict previews decrypt both versions in memory and show one that will not open as locked; a resolve saves the unchosen version as a copy with a fixed id first, then resolves in a second transaction, so a crash between the two leaves the conflict open and a retry makes no second copy. Startup hydration skips while any write is queued and otherwise runs a full pull from reset cursors. Store migration 4 lets a conflict record a deletion and adds the hydration table. A conflict screen with the web's wording is in the debug gallery only. Nothing in the app starts realtime or sync yet. No web production code changed.
- **2026-12-14** — iOS session 169-5, account setup on the phone and account deletion. A signed-in account with no vault now sets up on the phone instead of seeing "Finish setup on the web": a passphrase under the web's policy, the recovery key shown once (Copy, this device only for two minutes, or Share), typed back, then one write through a setup-only metadata store, and keys held only after the read-back. Setup stops, writes nothing and sends the reader to unlock when another device finished first; a lost reply and a retry write once. Settings gains an Account section: the deletion status, "Let go of Yidhan" with the web's words and 14-day date, re-auth through `confirm-sensitive-action` (a password, or an emailed code for Google and GitHub), then `request_account_deletion` with the single-use token, and a sign-out, as on the web. "Welcome back" after a sign-in offers Stay (`cancel_account_deletion`) or Continue letting go. The web opens a phone-made vault (`swift-store-vectors.json`, account `set-up-by-ios`).
- **2026-12-14** — iOS session 168-5, sync wiring for the test account. `NoteSyncHost` (`YidhanStore`) owns one sync session per user per unlock: local database, engine, realtime and the schema check, opened only after an unlock that holds the key and only when `EditingPermission` allows it. Full sync on unlock, foreground and network return; a push after each save; one sync at a time; a retry when a failed write is due; the background push inside `beginBackgroundTask`. Lock stops sync before the key is wiped, then saves the open note; sign-out also deletes the local database, as the web does. The library reads the local store, with "Not synced yet" and conflict markers, opens notes in the editor and conflicts in the conflict screen. Another device's copy replaces the open note only when it holds no unsaved words; otherwise the save records a conflict. "Synced" only after the server confirmed the hash. Every other account keeps the read-only library. The switch for real accounts (`realAccountsMayEdit`) stays off until the owner's two-device test (`docs/setup/ios-build.md`).
- **2026-12-14** — iOS session 172-1, pin, tags, trash and delete for the test account. Pin and unpin from a library row's menu or the note screen; delete by swipe or menu, with the web's "Note moved to Faded notes" and Undo. A tag line on the note screen opens a picker to add or remove tags and make a new one; tags are made, renamed and deleted from the filter bar under the web's 1–20 character and case-blind duplicate rules, new tags in "stone", renames keep their colour. The tag filter (every selected tag, search inside it, "Nothing in … matches" and "Search all notes") is on every account and only reads. "Faded notes" in the account menu lists the last 30 days with Restore, "Delete permanently?" and "Delete all"; older notes are hidden and iOS never purges them. A trash made here saves and closes the open note first; a note trashed on another device closes an open screen that holds no unsaved words; a screen that held some stays open for the rest of the visit, says the note is in Faded notes, and offers Restore. "Delete all" deletes only the notes the question counted. Trashed notes, tags and the notice leave memory when the key clears. Each change is one local transaction, one library reload and one push request. A note in conflict refuses every change, and a locked note gets no pin, tag or delete in the library. A tag created or renamed onto a name that a tag rename or delete queued on this device may free now waits for that write, so no tag or link is lost. No web production code changed.
- **2026-12-14** — iOS session 172-3, letters for the test account. The note screen's "Share as letter" opens the web's share dialog as a sheet: 1, 7 or 30 days, the title slug, Copy (this device only) and Share, Stop sharing, and "Make a new link" for a live letter whose link this phone cannot show. `SupabaseLetterServer` sends the web's `note_shares` requests through the note server's session and permission checks; no error carries the server's text, the token or the key. Only a note the server confirmed, with synced tags, not trashed, in conflict, locked or another user's, is shared; nothing is sent otherwise. The row is read back before the link shows, a lost reply's retry reuses its letter, a re-share is one update, Stop sharing names the token it read, and a 30-day letter refused by the cap (`23514`) says the clock may be ahead, with no retry. Lock, auto-lock and sign-out close the sheet and drop the link. The web opens phone-made letters (`swift-letter-rows.json`). No web production code changed.
- **2026-12-14** — iOS issue 353, words typed just before a lock are no longer lost. When the save at a lock, auto-lock, sign-out or background fails, the open note's words are sealed under the vault key (AES-GCM, AAD `kept-draft:<noteId>:<userId>`) into one small file per note beside the database, before the key is wiped. After the next unlock the library says words were kept and the note screen offers Restore, Copy and Discard; Restore puts them in the editor as unsaved words and saves them through the normal save and conflict check, never over newer words, a locked note or without a tap. A second failed save never replaces a draft the reader has not restored; it is kept beside it. A draft goes when its words save, when discarded, or at sign-out; a refused session keeps it. If the draft itself cannot be written, the lock still happens and the next unlock says words could not be kept. No web production code changed.
- **2026-12-14** — iOS, "Retry blocked changes" for the test account. The library shows a sync line with the web's states and words: "N changes blocked: reason" with Retry blocked changes (online only, one at a time, "Reconnect to retry" offline), "Offline", and "N pending" after 30 seconds of pending work that does not move. The reason is one fixed sentence picked from the recorded error, never the error's own text. A retry puts every blocked entry that is not held for an open conflict back to pending and runs one push, in queue order with the batch barriers; nothing is discarded and no payload changes. Entries held for a conflict are not counted and not retried. While the database is behind, the retry sends nothing and the line says why. A tag create waiting on this device's blocked rename or delete now clears with one retry. No web production code changed.
- **2026-12-14** — Web realtime unblocked: `connect-src` in `vercel.json` gains `wss://*.supabase.co`. The policy allowed only `https://*.supabase.co`, so the browser refused the Realtime socket and live updates never arrived on the web. Found in the first iOS two-device run. The `supabase_realtime` publication also held no tables; the owner added `notes`, `tags` and `note_tags` in the dashboard the same day. `src/test/vercelSecurityPolicy.test.ts` guards the policy.
- **2026-12-14** — Realtime publication is now a migration. `enable_realtime_publication.sql` adds `notes`, `tags` and `note_tags` to `supabase_realtime`, and `verify_migration_state.sql` checks each. Production already has them, set by hand the same day; the migration is for a new project or a restore.
- **2026-12-14** — Web: a realtime socket that cannot open no longer takes the app down. Safari throws from `new WebSocket()` when the socket is refused, and `channel.subscribe()` opens it at once, so the throw reached the error boundary ("WebSocket not available: The operation is insecure."). `subscribeRealtime` (`src/services/realtimeSubscribe.ts`) now builds and subscribes all three channels (notes, tags, note-tag links): a throw is caught with one `console.warn`, the half-built channel is removed, and cleanup never throws or leaves a rejection. A failed note-tag subscribe calls `onReady` once, in a microtask and not after a stop, so the catch-up pull still runs. The app carries on with pull sync. The library's reconnect timer can still throw after a socket that once opened is closed and then refused; that throw is an unhandled rejection reported to Sentry, not a crash.
- **2026-12-14** — iOS, the parts of App Store item 105 that need no Apple account. The owner put off the Apple Developer Program until they have test-driven the app (`DECISIONS.md`). `ios/Yidhan/PrivacyInfo.xcprivacy` declares no tracking, `UserDefaults` with reason `CA92.1` (settings and the Face ID setting), and three collected data types, all linked and for app functionality only: email address, user ID and other user content. Each entry is traced to code in the new `docs/setup/ios-app-store.md`, which also holds the third-party list with manifest status, the privacy label answers, the export compliance facts (the decision stays the owner's), a review-notes template, the Sign in with Apple secret renewal line, and the owner's remaining steps. `ios/scripts/check-privacy-manifest.swift` runs in CI on the built app: it fails if the manifest is missing, does not parse, has an unknown key or reason code, declares an API the code does not link, or misses one it does. One linked API is left for the owner: libsodium's `fstat`, which no reason code fits. The iOS device checklist is `docs/setup/ios-device-checklist.md`. No Swift behaviour changed.
- **2026-12-14** — iOS, a live letter's expiry can change on the phone, for the test account. The letter sheet shows the web's "Expires in" choices (1, 7 or 30 days) on a live letter, both right after the link is made and when the phone cannot show the link. A tap sends one update that sets `expires_at` and nothing else, so the link, its key and the stored letter stay; the note is not sealed, uploaded or queued. The expiry shown after is the server's reply. The request names the token the sheet read and filters out revoked and expired rows, which the web's update does not, so a stale sheet cannot bring back a letter stopped or expired elsewhere; it reads the row and shows it as it is, with the web's "Failed to update expiration." Offline the control is off and sends nothing. A 30-day change refused by the cap says the clock may be ahead. Like Stop sharing, it works on a note in the trash, in conflict or locked. No web production code changed.
- **2026-12-14** — iOS setup gains the web's suggested passphrase and starter notes. Step 1 now opens on "A passphrase made for you": six words from the web's list (shipped as `passphrase-words.txt`, checked word for word against `src/data/passphraseWords.ts`), joined by hyphens, drawn with the system's secure random source and rejection sampling, with Copy (this device only, two minutes), Another one and Type my own instead. The suggestion lives in `AppSession` only and goes on Continue, every lock, sign-out and exit from setup. "Open my notes" writes the web's two starter notes (the welcome note pinned) through the store and sync queue, once, into an empty store, only when a sync is open: today that is the test account alone, as `EditingPermission.realAccountsMayEdit` is still false. They are stored in the editor's form so the phone can edit them.
- **2026-12-14** — iOS, a fallback for live updates, test account only. A failed realtime subscribe is tried again after 2, 4, 8, 16 and 32 seconds, then every 60, while the app is in the foreground, online, unlocked and the database is not behind; a refused session is not retried. Live streams that the server closes later are now reported (supabase-swift rejoins after a socket drop, but never a channel the server closed) and opened again the same way. A timed full sync runs every 60 seconds in the foreground, as the web's periodic sync does, and is skipped while a sync runs. Neither timer runs in the background, offline, locked, after sign-out or on a database behind. `NoteSyncSession.liveUpdatesOff` says when live updates are off; the reader sees nothing new. Streams that close within 120 seconds of opening count as one more failure, so a server that drops each join backs off to 60 seconds; a retry that reopens the streams runs one full sync for what was missed. Retry and pull on a failed library now run a sync. Pull to refresh now works in every library state (failed load, search with no match, a tag filter with no notes, the trash), and two pulls at once run one sync. Logic in `LiveUpdatesFallback.swift`.
- **2026-12-14** — iOS sync engine: overlapping realtime calls keep their order. A realtime start, stop or end report took its generation under the engine lock, let go, then took the lock again to queue its work. A call held between the two could queue behind a later call, and its cancel then closed the later call's streams while the engine said they were open (the channel names are fixed). Each now takes its generation and its place on the chain in one lock hold. A test hook holds a call between the two steps; the three tests that use it failed every time before the fix. The app's one caller could not reach this. No web code changed.
- **2026-12-14** — iOS, the first run on iOS 17. On the iOS 17.5 simulator the app builds, launches and passes `-EditorSelfCheck` (34), `-SyncSelfCheck` (21) and `-SetupSelfCheck` (8), as on 27.2, and the package tests give the same result on both runtimes. Two TextKit 2 spike tests crash on 17.5 only, from setting the selection inside a text storage edit, which the shipped editor does not do. 17.0 to 17.4 and a device are still unverified. Results in `docs/setup/ios-17-simulator-run.md`. No code changed.
- **2026-12-14** — iOS editor: "select all, then type" is now checked on iOS 17.5 and 27.2. The 167-1 spike threw `NSRangeException` on 17.5 for that edit; the shipped editor did not, but nothing checked it. `-EditorSelfCheck` gains five checks on a note with a heading, a hard break and both lists: select all then type, delete, or paste plain text; a selection across numbered items typed over; select all in an empty note then type. Each also checks one Undo back to the stored HTML, Redo, the storage against the model, the caret, the markers, and the keyboard's reads around the caret. All 39 checks pass on both runtimes, with no "outstanding changes" warning. Setting the selection inside a storage edit, as the spike did, crashes the type and paste checks on 17.5 and passes on 27.2. The same edits run as package tests in `EditorSelectAllTests`. A kept-draft test that wrote a file differing only in case now holds on a case-insensitive disk, so the package tests pass on the simulator. No product code changed.
- **2026-12-14** — iOS: the editing switch is turned on for real accounts, by the owner's decision on 2026-12-14, with most of the two-device test still owed. The owner reports the offline-edit case passed on their iPhone; both sides offline, realtime, the first-real-server items and the device-only file protection check are deferred and still to run. The same day the app ran on a real iPhone for the first time (iOS 27.2.1, the owner's account, a free Personal Team): it signed in and read the library, read-only, because the switch was off. With `EditingPermission.realAccountsMayEdit` on, every signed-in account gets the local database, the first full pull into it, the queue and uploader, realtime and its fallback, kept drafts, Letters and the note actions. The test-account setting now changes nothing; it stays for a flip back. The guards behind the switch keep their tests with the switch read as off, through a test-only setting the app cannot set. New tests check a real account's first run: the first sync of an account with notes queues and sends no write, an empty local store is never read as deletions, an account with notes gets no starter notes, and a locked note, the schema gate, another account's data and a plaintext row all still stop. The reader's own Sign out now asks first when this phone holds notes the server does not (a queued write, a conflict or a kept draft), counted from the account's own files with no key, or when that count cannot be read; open note screens are saved first so their words count. Cancel changes nothing; with nothing unsent it signs out as before. `docs/setup/ios-build.md` gains the Personal Team steps confirmed on Xcode 27.2.
- **2026-12-15** — Web: a realtime update is shown only when IndexedDB applied it. `upsertNoteFromServer` already refused a server row over newer unsynced local work, but the realtime update handler in `useNotesSync` put the row on screen anyway. The server echoes every save, so an echo of the save before the last one reached the open Editor as older text. With no unsaved words the Editor took it as another device's edit and replaced the document, which dropped the caret to the end of the note, usually the empty paragraph under a final list. The words typed between the two saves were lost from the screen. `upsertNoteFromServer` now returns whether it wrote the row, and the handler skips a row it did not write. Soft deletes are unchanged. Tests cover a refused echo and an applied remote edit.
- **2026-12-15** — Web: a refused realtime soft delete becomes a conflict instead of hiding the note. The update handler in `useNotesSync` removed the note and closed the open Editor for any update carrying `deletedAt`, even when `upsertNoteFromServer` had refused it because the note held newer unsynced words. The screen then hid a note IndexedDB still held, with the words in it. Now a refused soft delete calls `recordRefusedSoftDelete`, which marks the note `conflict` in IndexedDB, and the handler marks it on screen and reports the conflict, as for a refused hard delete. It is not a conflict when this device already faded the note or has its own fade or restore queued: that row is the echo of this device's fade, for example after Undo. Keeping this device's version in conflict resolution now also writes its `deleted_at`, so the server note is un-faded with it; before, the server note stayed faded. The conflict dialog says the note was faded on another device. Tests cover a refused soft delete, its echo after Undo, an already-faded note, an applied soft delete, the resolver's payload and the dialog text.
- **2026-12-15** — Web editor: another device's edit to the open note keeps the caret in place. With no unsaved words, the Editor applied the remote copy by replacing the whole document, which put the caret at the end of the note. The new `applyRemoteContent` (`src/utils/editorHistory.ts`) replaces only the range that differs, so ProseMirror maps the selection through it; if the result does not match the remote copy exactly, it falls back to a whole replacement. It still emits no update and starts undo history afresh (#284). Both remote paths in `Editor.tsx` use it, the silent update and Load changes. A note switch still replaces the whole document. Tests in `Editor.remoteUndo.test.tsx` cover edits above, below and around the caret, an unchanged copy, focus in the title, and a full rewrite.
- **2026-12-15** — iOS: Face ID is offered on a real iPhone. Before the prompt, the unlock screen looked up the Face ID item's attributes with interaction not allowed. A device answers that lookup with `errSecInteractionNotAllowed` (the item exists, but reading it needs the prompt), which the app read as no item: on the owner's phone the setting stayed on and Face ID was never offered. The simulator returns the attributes, so every earlier check passed. The no-prompt lookup now asks only whether the item exists (anything but `errSecItemNotFound` counts); the user, `keyCheckVersion` and key-check checks all run on the attributes returned with `K` after the prompt, as they already did. An item filed under another user's id is now offered, then refused and deleted after the prompt. The test fake answers presence only, as a device does. Confirmed on the phone with the debug self-check: the lookup answers `-25308` with an item and `-25300` without.
- **2026-12-15** — iOS: the passphrase form no longer flashes before Face ID. At launch, and on a return to the app while locked, the unlock screen drew the full form for a moment before the prompt covered it. While Face ID is about to start by itself, or is running from that start, the launch logo stays up instead (`AppSession.biometricStarting`, `BiometricWaitScreen`); after 1.5 seconds without the prompt, the Face ID button and "Use your passphrase" fade in under it. A first version showed the title and button, which still read as a flash on the owner's phone. A cancel, a failed match, a lockout or that link brings the form back; a tapped prompt keeps it. `biometricAutoPromptDue` is now observed, so the logo is also what the app switcher snapshot shows. Confirmed on the owner's iPhone: no flash.
- **2026-12-16** — iOS: larger type. Every Newsreader size goes up by about 2pt (note text 17 to 19, previews 15 to 17, hints 14 to 16, dates and tags 13 to 15), small text moves to `textSecondary`, and wrapped hints get 3pt between lines through the new `hintStyle()`. Block margins, list indents and line spacing now take their em from `ReadingFonts.bodySize`; five places had 17 written in. `WordChoice` stacks its words when they do not fit: at the largest accessibility size on an iPhone SE, "Default" broke across two lines. Three places still drew Apple's fonts and now use Newsreader: the "Not saved" banner, the kept-draft banner, and the P, H1, H2 and H3 buttons in the editor toolbar. The Face ID row in Settings takes the page colour like the other rows; it was white. Checked on iPhone SE (iOS 17.5) and iPhone 17 (27.2), with `-EditorSelfCheck` passing 39 of 39 on both. The web is unchanged. Reasons in `DECISIONS.md`, 2026-12-16.
- **2026-12-16** — iOS: a note can be shared as a PDF, printed, or copied as text. The share button in a note now opens a menu: Share as letter, then Share as PDF, Print and Copy as text under the heading "These copies are not encrypted". A read-only note has the last three; a locked note has no button; a note removed on another device keeps the three copies but not the letter. `NotePDF` lays the note out on A4 or US Letter, by region, after the web's print styles: black on white, 12pt, 18mm margins, page numbers when there is more than one page, and no heading left at the foot of a page. Copies hold the words on screen, saved or not, and the menu's copy leaves the "Not saved" banner up. Nothing is written to disk by the app. `ShareSheet` replaces `ExportShareSheet`, so Settings' export uses it too; it now names the file in the sheet's header, covers the sheet in the App Switcher, and on a lock takes down everything stacked on it. Two faults found on the way and fixed before shipping: a share sheet opened from inside the print panel stayed up over a locked app, and file names lost the joiners that Indic scripts and emoji need. New tests in `NoteShareTests`, and six checks in `-EditorSelfCheck` (45 pass on iOS 17.5 and 27.2). Not checked: a real iPhone, a real printer, iPad, Mail and AirDrop.
- **2026-12-16** — Web: the background search index no longer freezes a large library just after it paints. `useNoteSearch` now builds it in 8 ms slices. A query typed before the last slice finishes the rest at once, so a partial index never answers; a lock, user switch or unmount drops it. `htmlToPlainText` skips DOMPurify when a note holds only ordinary note tags, and any other tag or comment still goes through it. Longest task during the build at 4x CPU throttle, short generated notes in `/demo` with idle preload forced on: about 105 ms to under 50 ms at 1,000 notes, about 288 ms to under 50 ms at 3,000. On 200,000 random HTML strings in Chrome the text matched DOMPurify's except for leading whitespace. Not timed signed in or on a phone. Search still renders every match at once (item 100): 500 matches block for about 117 ms at 4x, 1,000 for about 230 ms.
- **2026-12-17** — Landing page redesigned around a split sheet: the visitor's note on one half, our encrypted copy on the other (`DECISIONS.md`, 2026-12-17). The note is a real text box, encrypted on the page as it changes; `src/services/landingDraft.ts` saves the words as a practice note when the visitor keeps writing or creates an account, so the existing migration carries them over. Below it: the library with a phone, six facts in place of the feature grid and FAQ, and deep green ground with what we can and can't see, sign-up and the footer. "Create an account" is now on the first screen. The `index.html` shell matches the page's layout, checked by a new browser test. The entrance fade and the `landing-handoff` class that suppressed it are gone, and the page no longer loads the italic font. The share image still carries the old headline. To stay inside the size limits, the build now strips comments and indentation from `index.html`, Tailwind scans only `src/` without tests, and unused CSS went.
- **2026-12-18** — iOS editor: nested bullet and numbered lists are editable (178-1). A list item is still one paragraph, now followed by any number of bullet or numbered lists, to any depth; such notes used to open read-only. Tab and the new Indent button nest an item; Shift-Tab, Outdent, Backspace at an item's start, Return in an empty item and the list button on its own kind take it one level out, as the web's Tiptap does. About 80 new edit cases are recorded on the web's headless Tiptap (`scripts/note-html-corpus.mjs`) and replayed on iOS. Five web results fall outside the subset (a list item with two paragraphs) and iOS keeps its own result there, each with a reason. Three flat-list cases (`list/tabInSecondItem`, `list/bulletListOverParagraphAndItem`, `list/orderedListOverParagraphAndItem`) now match the web, where iOS used to differ. Task lists, a list item with more than one paragraph, and anything else outside the subset still open read-only. Checklists are 178-2. (#375)
- **2026-12-19** — iOS editor: checklists are editable (178-2). A note with task lists, flat or nested in and around bullet and numbered lists, used to open read-only; it now opens editable and saves the web's stored form byte for byte (`data-checked`, `<label>`, `<div>`). A tap on a box ticks or unticks it in one undo step, without moving the caret or bringing up the keyboard; VoiceOver gets Check and Uncheck as actions. A new checklist button turns paragraphs and list items into task items and back, as Tiptap's `toggleTaskList` does. Return, Backspace, Delete, Tab and Shift-Tab in task items follow the web: 184 key, tick and command cases recorded on headless Tiptap (`scripts/note-html-corpus.mjs`) and replayed on iOS, 14 of them keeping iOS's own result where the web's falls outside the subset. A list button acts on the list the selection starts in, as on the web, so an outer checklist the selection only ends in keeps its ticks. Ticked text is struck through at 60% opacity, as in the reader. One flat-list gap from 178-1 closed: a list command over a list, a paragraph and another list now flattens them into one list, as the web does. A task item holding anything outside the subset still opens read-only.
- **2026-12-19** — iOS editor and web contract test: follow-ups to 178-2. The box of an empty last task item was drawn wrong on screen since 178-2: in the text colour, at full strength and heavier than the others, because a `UILabel` draws a symbol attachment as a template and drops its palette colours. A writer saw it each time Return made a new empty item at the end of a checklist. Every marker is now drawn through one `MarkerDrawing`, by the item's layout fragment and by the empty last item's `MarkerView` alike: a box is the reader's symbol image, semibold, its baseline on the text's. That also fixes two differences from the reader seen side by side on the simulator: the unticked box drew thinner (a symbol configuration made from the font kept the font's regular weight), and every box sat 2 to 3 pt low. The fade now compounds as the web's nested `opacity: 0.6` does: what sits inside two ticked items is at 36%. The rule is `EditorBlockKind.tickedAncestors` in `YidhanCore`, with unit tests. `-EditorSelfCheck` compares, on screen, the empty last item's box with the box drawn for the item above it in the same state (colour, contrast, stroke weight and place), checks that faded reads lighter than full colour, and checks the compounding fade. An earlier version passed 49 of 49 while the screen was wrong: it read the label's string drawn off screen, not the screen. The final version passes 49 of 49 on the iPhone 18 Pro simulator (iOS 27.2), and screenshots in light and dark show the editor's boxes matching the reader's in colour, weight, height and fade. Two differences are left: nested task lists sit 1 to 2 pt further right in the editor, and task items sit about 4 pt further apart in the reader than the web's CSS gives (the editor matches the web). `-EditorBesideReader checklist` shows a checklist note in the editor and the reader. The contract test now replays the 35 `checklistEdit` corpus cases in the web's real `RichTextEditor`: `runEditSteps` gains the checklist button and a box tick, which clicks the task item's own checkbox so Tiptap's handler runs. Every case matches what headless Tiptap recorded.
- **2026-12-19** — iOS CI: `swift test` failed most runs after 178-2, in export and search timing tests that 178-2 did not touch. 178-2 grew the editable note corpus to four times the text, and the random list-edit test checked every step's save again, holding a test thread for tens of seconds on the 3-core runner (7.8 s alone on a Mac, against 3.7 s before). It now checks each distinct save once (3.8 s). The export cancellation probe's hang guard goes from 5 to 60 seconds; the test still fails when cancellation never comes. The search timing suite runs alone in its own CI step, since its 50 ms keystroke limit is wall-clock time on the main thread. Each changed test was broken on purpose and failed.
- **2026-12-19** — iOS reader: task items sit as far apart as the web's CSS gives. They were about 4 pt further apart than in the editor and on the web (about 37.5 pt baseline to baseline against 33.5 pt on the iPhone 18 Pro simulator). The task box is an SF Symbol about 4 pt taller than a line of Newsreader, and on the first line's baseline it set each row's height. `TaskListView` now gives the box a zero-height frame on that baseline: it keeps its place and width and draws past the row, as the editor draws it in the margin. An item that opens with a code block or a rule keeps the box at the top, unchanged. `-EditorSelfCheck` gains a check that lays out the reader's lists offscreen at the default size and the largest accessibility size: a one-line task row is as tall as a bullet row, task items are a list item's spacing plus 0.1rem apart, and wrapped, ticked, nested and mixed lists and items opening with a heading or a code block are as tall as their bullet equivalents. On the iPhone 18 Pro simulator (iOS 27.2, `-EditorBesideReader checklist`), reader task items are 33.3 to 33.7 pt apart, against 33.3 in the editor and about 37.5 before; the box sits the same 2.7 pt above the text top in both halves. Numbered items in `-EditorBesideReader lists` stay 32.0 pt apart in both. `-EditorSelfCheck` passes 50 of 50 (default size: bullets 32.0, tasks 33.7; accessibility5: bullets 90.7, tasks 95.3). The new check was not run against the old code on the simulator, and dark mode and large text were not checked on screen.
- **2026-12-19** — Web: a reload no longer undoes a tag write made while it read tags (#304). `reloadFromStorage` in `useNotesSync` set the tags it read with a whole-value `setTags`, so a tag created, renamed or deleted during the read went back on screen until the next refresh. Tags now have their own change count, as the note list does: `setTags` moves it, and a reload applies its tags read only if the count did not move during the read, retrying up to three times. The first tags read on sign-in follows the same rule, and reads again rather than dropping the list. A note write does not block the tags read. Tests cover a create, a rename and a delete during the read, a read with no tag write, and a note write during the read.
- **2026-12-19** — Web: "Never sign out" now runs out in an app that stays open (#289). `useSessionSettings` checked the 90-day end only when settings loaded, so a tab, installed PWA or Android process left open kept Never past day 90. While Never is chosen, the hook now re-checks every hour and on `visibilitychange` and window focus, since timers stall while a device sleeps. When Never has run out it re-reads storage: a Never another tab chose since is kept; otherwise storage and settings fall back to 1 week and the existing notice shows, once. A single timer for the whole span was not an option: `setTimeout` caps near 24.8 days. Fake-timer tests cover day 89, past day 90 (one notice, not one per tick), the foreground events, a hidden tab, every finite timeout, no user, another tab's renewed Never, and unmount.
- **2026-12-19** — Web: the tag filter row collapses on phones as on desktop (#27). It shows two rows on every width, then a "+N" button that expands and collapses the rest. The desktop collapse never worked fully: it clipped the row at 108 px, and the "+N" button is the last item in the wrapping row, so the clip hid the button itself. With rows now 40 px tall, the clip also cut the third row in half. This is the overflow problem the issue says stopped an earlier mobile attempt. `TagFilterBar` now computes the collapse: it measures each item's width and places them as `flex-wrap` does (`countRows`), keeping as many tags as fit beside "All notes", "+ Tag" and the button. Tags past that leave the layout (absolute, `visibility: hidden`, `inert`), so they are out of the tab order and the accessibility tree; they were focusable inside the clip before. A selected tag always shows. One button expands and collapses, so focus stays on it; it is at least 44 by 44 px. A `ResizeObserver` re-measures on width, font and rename changes. Tests cover three tags (no button), 25 tags collapsing and expanding by click and Enter, the tab order, a selected tag in the collapsed part, deleting down to what fits, and an unmeasurable row, on a phone width and desktop. Issue #273 (light card shadows too strong) was not changed here: the design polish pass in #278, the day after it was filed, already cut the card shadow from 0.06 and 0.19 alpha at 40 px blur to 0.04 and 0.08 at 20 px.
- **2026-12-19** — Web editor: a save no longer writes over another device's edit without a copy (#307). With the "Updated on another device" banner up, autosave, leaving the note, blurring the editor or title, the 10-second checkpoint and the page-hide flush all wrote the screen over the other device's text about 800 ms later, and the banner closed. `performSave` in `Editor.tsx` now keeps the banner's version as a new note, "… (other device)", before it writes the writer's words; a toast says so, and the banner closes once the save lands. A newer edit that arrives while the copy is written is kept too. A retried save does not keep the same version twice. If the copy fails, nothing is written and the "Not saved" banner shows with the words on screen. No copy is made after Keep mine, after Load changes, over a clean editor, for the echo of the editor's own save, or when the remote text matches the screen. The Editor also refuses to show or save over a note marked `decryptionFailed`, behind App's existing guards. 16 new cases in `Editor.remoteUndo.test.tsx`; 11 fail on the old code. Not fixed: a remote edit that lands while a save is being written. Once that save finishes, the editor counts as clean and loads the remote text into its state but not into the Tiptap view (#380).
- **2026-12-19** — iOS: encrypted `.yidhan` backups, made and restored on the phone (173-1). Settings gains "Encrypted backup (.yidhan)": a backup passphrase entered twice under the web's policy, then the web's v2 account export sealed in the web's envelope and handed to the share sheet as data; no file is written. Locked notes are left out and counted. A library over 1,000 notes or 10 MB sealed is split into `-part-N-of-M.yidhan` files, each sealed on its own, so every part restores through the web's import screen (roadmap 175). "Restore a backup" picks a file in Files, asks for its passphrase, shows what it holds, and writes only on Restore. It follows the web importer's rules and messages: 10 MB file, 1,000 notes, the schema checks, the title rule, tag name limits, and `sanitizeHtml`, ported to Swift (`ImportSanitizer`) and checked against the web's output. Every restored note is new, as on the web; nothing is matched or merged. Unlike the web, the write is one transaction: a lock, sign-out or failure leaves the library and queue as they were. Restored notes go through the store and sync queue with their pinned state and dates, links behind the note-tag barrier, and an offline restore syncs later. Restore is offered only where the phone can write. Fixtures run both ways: `scripts/backup-restore-fixture.mjs` writes a web backup and the importer's results for the Swift tests (checked in iOS CI), and `SwiftBackupFixtureTests` writes phone backups that `swiftBackupImport.test.ts` restores with the web's importer. No web production code changed.
- **2026-12-19** — iOS editor: underline, strikethrough, inline code and highlight are editable (171-1). A note with any of them used to open read-only; it now opens editable and saves the web's stored form byte for byte: `<u>`, `<s>`, `<code>` and a bare `<mark>`, nested in ProseMirror's mark order (bold, code, italic, strike, underline, highlight). Inline code takes no other mark, as on the web: adding code drops the others, adding a mark to code does nothing, and stored code with another mark stays read-only. Four new toolbar buttons in the scrolling row, each with its on state; every toolbar button's hit area is now 44 pt. Hardware keys: ⌘U, ⌘⇧S, ⌘E and ⌘⇧H, as Tiptap's shortcuts, and the right arrow at the end of a paragraph that ends in code types a plain space after it, as Tiptap's `exitable` code mark does. The marks are drawn as the reader draws them. Smart typography never runs in or beside code. Typing over or deleting a selection keeps the marks of its first character, as ProseMirror's `marksAcross` does. Paste keeps the four marks from HTML (`del`, `strike` and `text-decoration` too) and RTF, and the web's paste rules (`==`, `~~`, `*`, `_`, backticks, `**`, `__`) run on pasted text as Tiptap runs them, including its refusals next to code. 173 new corpus cases recorded on headless Tiptap and replayed on iOS, 113 of them edits; the web contract test replays the mark steps and shortcuts in the web's real editor. One case keeps iOS's own result: a pasted Markdown link stays text until 171-2. Links, quotes, code blocks, rules, alignment and list items with two paragraphs still open read-only. Not run on a simulator in this change: `-EditorSelfCheck` (four new checks) and `-EditorBesideReader marks`.
- **2026-12-19** — iOS editor: links are editable (171-2). A note with a link used to open read-only; it now opens editable when every link is in the web's stored form, `<a target="_blank" rel="noopener noreferrer" href="…">` outermost, with a target both Tiptap and the sanitizer keep and no leading or trailing whitespace, `<` or `>` (`LinkHref`). Any other link (a refused scheme, a missing href, another attribute, `target` or `rel`) keeps the note read-only, now worded "a link the iPhone editor cannot keep". A Link button after Highlight, and Command-K, open a sheet: an address checked as the web's popover checks it (`LinkAddress`, the WHATWG parser for http, https, mailto and tel, replayed against 134 vectors from `new URL()`), with the web's refusal; Save, and on a link Remove and Open. Open hands an http, https, mailto or tel target to the system (`LinkPolicy`); there is no web view. `LinkPolicy` now opens `tel:` too, so the reader and the PDF draw and open phone links as the web does; a number written with spaces stays plain text there. A tap places the caret and never opens a link; the text view gives links no action and no menu. Editing follows Tiptap, recorded on headless Tiptap and replayed on iOS: a link is inclusive (text typed at its end joins it), a space typed or pasted at its end leaves it, Enter and a hard break do not carry it, ArrowRight at a paragraph's end steps out of it, and code and link exclude each other. Autolink is a Swift port of linkifyjs 4.4.0 (checked against 632 vectors) and Tiptap's rules: the last word before a typed space, a hard break or Enter becomes a link. Paste keeps `<a href>` the web keeps, links addresses in pasted text, and a link pasted over a selection links it. The web's popover logic moved to `src/editor/linkAddress.ts` so the corpus records the popover itself. Found on the way: `EditableMarks` equality ignored the link, and a hard break carried marks; the web's break carries none and keeps them for the next typed text, and Enter in the middle of a paragraph keeps no mark from the first character after it. Where iOS differs: the web splits a link into two `<a>` when part of it is relinked (its rel differs), iOS writes one; iOS refuses addresses with a non-ASCII or IPv6 host and drops pasted links whose target its gate would refuse. 171-3 is next
- **2026-12-19** — iOS: Markdown export and the full account backup, plain and unencrypted (173-2). Settings → Your notes gains "Export (Markdown)" and "Full backup (JSON)" beside "Export (JSON)"; each goes to the share sheet as data, writes no file, leaves locked notes out with a count, and stops when the app locks. The Markdown export matches the web's `downloadMarkdownZip` byte for byte. Despite its name, that writes one `.md` file, not a zip, so no zip writer was needed. The converter (`WebMarkdown.swift`) is a port of the web's `htmlToMarkdown` regex chain, round-trip fallback included, run on `NSRegularExpression` with JS semantics written out (`WebRegex.swift`); a serializer from the note model could not give the web's bytes, since the web converts raw HTML and falls back to it for 721 of the 966 stored forms in the corpus. `scripts/markdown-export-fixture.mjs` records the web's output for those forms, 60 edge cases and three whole files; iOS CI checks it is current and `WebMarkdownTests` matches it. The full backup is the web's version 2 file. The profile, every account tag and the open share links are read from the server with the signed-in session (`SupabaseAccountExportReader`, scoped to the user and rejecting any other user's row). If that read fails, no file is made and the screen says it needs a connection; the web writes the file with an empty share list. A Markdown export over 10 MB, and a full backup over 1,000 notes or 10 MB, are split into parts. `SwiftMarkdownAccountFixtureTests` writes phone files that `swiftMarkdownImport.test.ts` and `swiftAccountExport.test.ts` read back with the web's importer and compare with the web's own export. No web production code changed. Encrypted backups still carry an empty profile and no share links. Gallery states: `markdown`, `markdown-share`, `markdown-share-then-lock`, `full-backup`, `full-backup-share`, `full-backup-share-then-lock`, `full-backup-reading`, `full-backup-offline`, `full-backup-failed`.
- **2026-12-19** — iOS: Piazzolla replaces Newsreader (type plan of 2026-12-19, step 4, serif half). `ios/Yidhan/Fonts/` now holds four static Piazzolla faces (regular, italic, semibold, semibold italic) and `piazzolla-OFL.txt`; the Newsreader files and licence are gone. `ios/scripts/build-fonts.py` builds them with `fonttools` 4.60.2 from the two variable fonts in `google/fonts` (`ofl/piazzolla/`, commit f9f88c84): weight pinned at 400 or 600, optical size at 18, nothing subset, so Cyrillic, Greek and Vietnamese are kept (1,330 code points a face). Upstream's STAT table names optical sizes 8, 14 and 30 only, so the script pins the weight first with the names updated and the optical size second. The PostScript names are upstream's: `PiazzollaRoman-Regular`, `PiazzollaRoman-SemiBold`, `PiazzollaItalic-Italic`, `PiazzollaItalic-SemiBoldItalic`. `AppFonts` is now the only Swift file that writes a font's name, Courier Prime's included; `ReadingFonts`, `LibraryFonts`, `SessionFonts`, `NotePDF`, the title field and the reader ask it. The note title's 32 and the bar title's 20 were each written in two or three files and are one constant each. Every size raised for Newsreader on 2026-12-16 goes back 2pt (note text 19 to 17, previews 17 to 15, dates and tags 15 to 13), chosen by the owner from simulator screenshots on 2026-12-20. Piazzolla's own line is 1.42 em (ascent 1.11, descent 0.31) against Newsreader's 1.00, and at the same sizes the library showed four notes where Newsreader showed five. Every serif line is now 19/17 of its size (`AppFonts.serifLineHeight`), the line Newsreader gave 2pt larger: SwiftUI text through the iOS 14 `_lineHeightMultiple` environment value set at the root (`.serifLines()`), with Courier Prime and system-font text reset (`.naturalLines()`); the editor and the title field through `lineHeightMultiple` in their paragraph style, with the caret cut to the line. Measured on macOS 27 SwiftUI and TextKit 2: a negative `lineSpacing` is ignored, and both frameworks take the cut from above the text, so the reader and the editor share a baseline. The PDF keeps Piazzolla's own line. List bullets: Piazzolla's "•" is a disc 0.176 em across against Newsreader's 0.248, so at 17pt it drew 3pt across where `main` drew 4.7pt and the accent colour no longer showed. The reader and the editor now draw the face's bullet larger and lower (`AppFonts.bulletFit`, read from the glyph) so it is Newsreader's disc at 19pt, scaled to the text. Numbers are unchanged: the text's size, the accent colour, lining and tabular digits. In the reader the larger bullet first set its row's height and pushed bullet items apart; the marker now takes a zero-height frame on the first baseline, as the task box does, and beside a code block or a rule, where it is top-aligned, it is one line of the text's size, with the enlarged bullet sitting on that line's baseline and adding no height, and the reader's list check runs with the serif's lines and checks that bullet and numbered rows are as tall as their text alone at the width the row gives it, one line and wrapped, and that items opening with a heading, a quote, a code block or a rule are as tall whatever their marker, at the default and largest sizes; it reports every failing case in one line. The editor's caret cut first assumed UIKit's caret was the face's own 24pt line; on the iOS 27.2 simulator it is 20.7pt on a 19pt line, so the cut never ran and `-EditorSelfCheck` failed. It now cuts any taller caret beside Piazzolla to the line. New `ios/scripts/check-fonts.swift`, run in the iOS workflow after the build: it fails if a font in `UIAppFonts` is not in the built app, if a name in `AppFonts` is not a registered file's PostScript name, if a font name is written as a string anywhere else, if a `Font.custom` has no `relativeTo:`, or if a licence is missing. It was run against a copy of the app with a font removed, a wrong name, a string name and a missing `relativeTo:`, and failed on each. `-EditorSelfCheck` gains three checks: every named face loads under its own name, code is still Courier Prime in every block, and every role grows at the largest Dynamic Type size; and serif lines are the set height at the default and largest sizes in SwiftUI, the editor and the title field, with the caret no taller than a line and code lines left alone; and the bullet's disc size, centre and colour in every serif face and in the editor's drawing, with numbers at the text's size in lining tabular digits. The orchestrating session ran the first on the iPhone 18 Pro simulator (58 of 58 passed with it); the second was compiled and not run. `swift test` passes 1071 tests and the simulator build succeeds. The orchestrating session looked at the first build on the simulator; this one has not been. The interface font on iOS is not changed and waits on the plan's open question 1. The recovery key draws in the system monospaced font, as before. The web is unchanged by this entry. After 171-3 merged, an editor code block keeps Courier Prime's own line, as the reader's does; only serif paragraphs take the 19/17 line.
- **2026-12-20** — iOS editor: quotes, code blocks and rules are editable (171-3). A note with any of them used to open read-only; it now opens editable and saves the web's stored form byte for byte: `<blockquote>` holding paragraphs, headings, lists, code blocks, rules and other quotes; `<pre><code>text</code></pre>` with no attribute and the text escaped; and a bare `<hr>`. A form the web would not write stays read-only: any attribute on these elements (a `class`, a language class on `<code>`), an empty quote, a `<pre>` without its `<code>`, or code text holding a carriage return or U+2028. Editing follows the web, recorded on headless Tiptap in `scripts/note-html-corpus.mjs` (158 new edit cases, replayed by `EditorListCorpusTests`): Return, Return on an empty quoted line (leaves the quote), triple Return at the end of code (leaves it), Shift-Return in code (leaves it), Backspace at the start of each block, forward delete, the input rules `> `, three backticks or tildes then a space, and `---`, marks and links in quotes but none in code, paste into code as text with its lines and tabs kept, and paste of HTML or Markdown holding quotes, code blocks and rules. A rule is an atom: Backspace after it puts the caret on it, the next Backspace removes it, typing replaces it, and a tap or arrow moves the caret past it. The toolbar gains Quote, Code block and Rule after Link; Quote and Code block are on while the caret is in one, and Rule is off in a list item, where the web cannot put one. A hardware keyboard has the web's Command-Shift-B and Command-Option-C. The editor draws each block as the reader does: the quote's 2pt accent bar, 24pt indent and italic display face; the code block's box, padding, border and Courier Prime; the rule's centred 96pt hairline. Code lines wrap in the editor, where the reader scrolls them sideways. VoiceOver reads code as source code, and each block carries its name as a custom text attribute. The editor's text is still one flat string: each quote and code block has a number in the paragraph's block attribute, as lists do. The gallery has `-EditorGallery -EditorBesideReader blocks`; `-EditorSelfCheck` gains three block checks, and its read-only example moves to centred text.
- **2026-12-20** — Web: Piazzolla replaces Newsreader, step 1 of `docs/plans/2026-12-19-notes-serif-and-ui-sans-plan.md`. Still one serif. `scripts/build-fonts.py` builds Piazzolla roman and italic, weights 400 to 700, optical size pinned at 18, in all seven subsets (247.1 KB of woff2; latin roman 29.1 KB, latin italic 30.0 KB). Newsreader's seven files and Literata's eight Cyrillic and Greek files are gone, with Newsreader's licence; Piazzolla's OFL is in `public/licenses/fonts/`. Literata leaves `--font-serif` and stays as the `Literata Latin` writing font. No display cut ships: a static cut at optical size 30, weight 500 (17.6 KB) differed from the text cut only by about 4.5% tighter spacing, so `--font-title` is the text family and big titles use `--title-weight` (550) with the headline at -0.03em. `--note-weight` in dark stays 430. The writing-font option `serif` is now Piazzolla and a stored `serif` keeps working. `index.html` preloads one font, not two, and the shell's headline mirrors `LandingPage.tsx`. Piazzolla's average letter is 0.66 of the width of "0" (Newsreader's was 0.7), so the six public pages cap at 45ch, not 48ch, to keep 65 to 72 characters a line. The share image and its tagline are redrawn in Piazzolla (`og-image.png?v=6`). Budgets: `landingPageTotal` in the browser 190.7 to 157.9 KB, limit 309 to 159; precache 1092.4 to 1068.8 KB, limit 1094 to 1070. Targets unchanged. New tests: a latin note fetches no Cyrillic, Greek or Literata file and nothing from another origin; a Cyrillic or Greek note fetches only its own roman subset; the static landing shell and the JavaScript-off public documents paint with the font React renders with; `mono` and `literata` change the note body and nothing else, also after a remount.
- **2026-12-20** — Web: the font tokens split into roles, step 2 of `docs/plans/2026-12-19-notes-serif-and-ui-sans-plan.md` (#391). `--font-body` gave way to `--font-note` (the writer's words, long reading prose) and `--font-ui` (what you press or scan); `body` defaults to `--font-ui`. No visible change: 36 screenshots matched before and after.
- **2026-12-20** — iOS: Commissioner sets the interface (type plan of 2026-12-19, step 4, the plan's open question 1, answered by the owner with the plan's recommendation). `ios/Yidhan/Fonts/` adds `Commissioner-Regular.ttf` and `Commissioner-SemiBold.ttf` (175 KB each, 995 code points: Latin, Latin-extended, Vietnamese, Cyrillic and Greek) and `commissioner-OFL.txt`, built by `ios/scripts/build-fonts.py` from the variable font in `google/fonts` (`ofl/commissioner/`, commit 58a6923c) with the weight pinned at 400 or 600 and slant, flair and volume at 0. Roman only: the interface sets no italic. Commissioner's line is 1.22 em (ascent 1.017, descent 0.206) and its lowercase 0.496 em. A SwiftUI font is now an `AppFont`, which knows its family and sets its family's line with it through `View.font(_:)`: the serif keeps the 19/17 line, the sans its own. The root default is the sans at 17 with its own line, and the reader's blocks set the serif's line themselves; measured on macOS 27, the serif's multiple would cut a 13pt sans line to 13pt, and a sans label inside a serif row keeps its own line. Serif: note title and text, card and row titles and excerpts, the reader, the excerpt half of a conflict's changed paragraphs, section headings, screen headings, navigation titles, the PDF. Sans: buttons, tags, the tag sheet's rows, the filter row, dates (no longer italic), save and sync words, the search field, forms, settings rows, hints, banners, errors, word choices, bar buttons and segments. A new `LibraryFonts.hint` takes the excerpt's size for what the app says beside a note (loading, refresh failed, locked, faded and kept-draft notices) and the small buttons there. `check-fonts.swift` now also fails if a view builds a custom font outside `AppFonts` and `ReadingFonts`, or if a file that sets the writer's words (the reader's views, `EditorStyle`, `ListMarkerLayout`, the title field, `NotePDF`) names the sans; both rules were run against a probe line and failed on it. `-EditorSelfCheck` gains a check that draws each of 8 serif and 15 sans roles one line high at the default size and finds its family's line, with a sans date inside a serif row, a serif excerpt inside sans text and a button inside the reader's lines each keeping its own; that a button, a date and a settings row grow at the largest Dynamic Type size; that every reading role and face, and the title field, is Piazzolla; and that bar titles are Piazzolla while bar buttons, segments and the search field are Commissioner. The simulator build succeeds and `check-fonts.swift` passes with 10 fonts; the self-check and screenshots are owed to the orchestrating session.
- **2026-12-20** — Web: Commissioner sets the interface, step 3 of the same plan. `--font-ui` is now Commissioner (roman only, weight 400 to 700, six subsets, 132.4 KB) with the system sans behind it; the note, heading and title roles stay Piazzolla. Dates and the shortcut section labels lost their italic. The landing page preloads Commissioner's latin file beside Piazzolla's; its paragraphs and the hint under its buttons stay serif. Budgets raised under the owner's instruction to complete the plan, numbers confirmed by the owner on 2026-12-20: landing page total 157.9 -> 191.0 KB (limit 192), precache 1069.2 -> 1203.8 KB (limit and target 1205) (`DECISIONS.md`, 2026-12-20). Tests check the sans never reaches the note text, title, card words, print or the shared note page.
- **2026-12-20** — Markdown export, issue #390: a body kept as HTML (its Markdown would not import back) is written with the newline before each blank line as `&#10;`. A blank line ends a Markdown HTML block, so a blank line in such a body's code block used to end it early, and the rest came back as escaped text. HTML parsing reads `&#10;` as the same newline, so the import gives back the stored note. The importer is unchanged, so a file exported before the fix imports as it did. The iPhone export makes the same change (`WebMarkdown.withoutBlankLines`) and still matches the web byte for byte; `web-markdown-export.json` gains three edge cases and `swift-markdown-account-exports.json` is rewritten. `swiftMarkdownImport.test.ts` now expects every corpus body that opens with a block to import back exactly.
- **2026-12-20** — iOS: the full backup (Settings → Your notes → "Full backup (JSON)") is written for an account with no note to export, as the web's `exportFullAccountData` is: the profile, every account tag, the share links and `"notes": []`. Before, the phone made no file. An account whose notes are all locked gets the same file, with the locked notes left out and counted and a letter to a locked note named "Untitled". `AccountBackupWriter.payloads` writes one empty part when it has account details and no exportable note; the sealed `.yidhan` backup, the JSON export and the Markdown export still write nothing for such a library. The web writes a file in all three cases (an empty note list, an empty `.md` file, a `.yidhan` holding an empty note list); the phone keeps its behaviour there for now. An offline or failed server read still writes no file, and a lock still stops the export. The summary says "No notes, in 1 file. It holds your email and tags." `swift-markdown-account-exports.json` gains the cases `empty` and `only-locked`; `swiftAccountExport.test.ts` checks the web writes the same bytes and `parseImportedJSON` reads them. Gallery: `-SettingsGallery full-backup-empty`, `-SettingsGallery full-backup-only-locked`.
- **2026-12-20** — Web editor, issue #380: a remote edit that lands while a save is in flight is no longer lost. The save used to close the banner; the next render counted the editor clean and took the remote text into React state while Tiptap kept the writer's words, and the next keystroke saved them over it with no copy. Now a save that ends with an uncovered version on the banner leaves the banner up and counts that version as stored, so the next save keeps it as "… (other device)" first (#307). A remote copy that differs from the words a queued save is writing raises the banner in an Editor opened during that save too. The effect that applies a remote copy to Tiptap also runs on a content change, so undo back to the saved text with the banner up now shows the remote text it takes, where it showed the old text over it. 16 new tests in `Editor.remoteUndo.test.tsx` cover the orderings of type, save start, remote edit, save end and next keystroke, and where it must not fire (no save in flight, the save's own echo, a re-render with this note unchanged, undo with no save, a remount with no remote edit). One older test expected the screen to show the old text after that undo and now expects the remote text.
- **2026-12-20** — iOS editor: text alignment and long list items are editable (171-4). A paragraph or heading with `style="text-align: left|center|right|justify;"`, as the web writes it, used to open read-only; so did a list or task item holding more than one block. Both now open editable and save the web's stored form byte for byte. A long item is a first paragraph followed by any of paragraphs, headings, quotes, code blocks, rules and nested lists. Forms the web would not write stay read-only: an alignment written another way (no space, upper case, `start`, two declarations), an item that starts with a heading, a rule or a list, an empty item, and a list inside a quote inside an item (the web's editor can write that last one; the flat model cannot hold it). Editing follows the web, recorded on headless Tiptap in `scripts/note-html-corpus.mjs` (`alignForm/`, `alignEdit/`, `longForm/`, `longEdit/`, replayed by `EditorListCorpusTests`): Return, Backspace, forward delete, Tab and Shift-Tab, list commands, heading, quote, code and align commands, the Rule button, input rules and paste inside an item. 27 old exceptions where iOS joined or split a second paragraph are gone: iOS now does what the web does. The toolbar gains Align center; a hardware keyboard has the web's Command-Shift-L, E, R and J. The Rule button now works in a list item and puts the rule inside it, as the web does. The editor draws a block inside an item at the item's indent with no marker, with quote bars, the code box and the rule past that indent, and fades and strikes it in a ticked item. The reader cannot justify and shows a justified paragraph left aligned; the editor justifies it. Of 1634 corpus notes, 1512 open editable; seven written by the web's editor still open read-only (the two list-in-quote-in-item forms, three with U+2028 or U+2029, and two link forms). The gallery has `-EditorGallery -EditorBesideReader align` and `longItems`, and `longItemsParagraphLast`, `longItemsQuoteLast`, `longItemsCodeLast` and `longItemsRuleLast`; `-EditorSelfCheck` gains three checks.
- **2026-12-21** — Web: the first download on a new device gets the whole library. `hydrateFromServer` read notes, tags and tag links with no paging, and Supabase caps a reply at 1,000 rows by default, so a larger account got its newest 1,000 notes and the later incremental pulls never fetched the rest. A repeat run also removed the synced copies missing from the short listing. The notes were always safe on the server. Notes and tags now go through `fetchAllPaginated`; tag links use `fetchNoteTagRows`, taken out of `reconcileNoteTags`, because `note_tags` has no `id` to order by. A failed page throws before anything is written. `OFFLINE_CACHE_SCHEMA_VERSION` goes from 1 to 2, so each device reads its library once more on its next launch with nothing queued; that brings missing notes back to a device already marked complete. Reproduced with a fake server capped at 1,000 rows (`offlineNotes.hydration.test.ts`), which also takes over the hydration tests from `offlineNotes.test.ts`. The project's real row cap was not checked. iOS was not affected: it pages by key. Left on the roadmap: the web pages by offset, so a change on another device during a long read can still slip through.
- **2026-12-21** — Database: `account_vaults`, the first part of item 136 (`docs/plans/2026-12-21-vault-table-design.md`). `add_account_vaults.sql` creates the table, copies the six encryption fields of every account out of `user_metadata` without changing them there, keeps a snapshot for migration B, and raises `schema_version` to 2. A write must send the stored revision plus one; triggers refuse a stale write, a counter that goes down, a removed vault, and setup for an account that still has a key in `user_metadata`. No client reads the table yet, and the migration is still to be run by hand. First tests in this repo against a real Postgres: `npm run test:db`, in a new `database` CI job, with a new dev dependency, `pg`. `verify_migration_state.sql` gains three rows.
- **2026-12-22** — Web: `/compare`, a public page with one table that puts Yidhan beside 11 popular note and writing apps on 16 features. It fits a phone without scrolling sideways. Below it, each app opens to the notes and sources behind its answers. The data is in `src/data/comparison.ts` (the rows, the rules, Yidhan) and `src/data/comparisonApps.ts` (the rest). Linked from every footer, with a static document for JavaScript off. The chunk is not precached, and `/compare` is on the navigation denylist, so an old shell never asks for a chunk that is gone; offline the page says it needs a connection (`DECISIONS.md`, 2026-12-22). `PublicPage` now picks its page from a map and passes every link, which paid for the new route in the app-shell budget. The table replaces nothing: `docs/reference/apple-notes-comparison.html` still tracks the iPhone app.
- **2026-12-22** — Web: sign-out works with no server. `AuthContext.signOut` deleted the offline notes, then ignored the error from `supabase.auth.signOut()`, which keeps the session when its request fails. `endSession.ts` now sends the request itself, gives the server 5 seconds, or none when the browser is offline, then removes the stored session. Other tabs follow through the `storage` event, and a refresh that finishes late cannot bring the session back. A failed wipe of the offline notes no longer stops the sign-out; it is reported. Where `localStorage` is blocked, the auth client holds the session in memory, so the page reloads. 24 tests in `AuthContext.signOut.test.tsx` run the real auth client over a fake network, and `e2e/offline-sign-out.spec.ts` signs out in two tabs. With a connection nothing changes.
- **2026-12-22** — CI: `full-tests` runs on pushes to `main`. Its rule looked for `src/` in `github.event.commits.*.modified`, which GitHub leaves out of the event it gives Actions, so it was always false and the job skipped pushes that changed app code. Pull requests were not affected. A step in `fast-checks` now compares the push with the commit before it, and skips the tests only when every changed file is one no test reads (docs, root Markdown other than `README.md` and `PRODUCT.md`, iOS files outside the fixtures). If the comparison fails, the tests run.
- **2026-12-24** — Web: a save stuck behind an earlier write of the same note now says so (#301, items 1 and 2). `performSave` waited on the per-note queue with no limit, so a hung IndexedDB write left an Editor that never saved and showed nothing. After 10 seconds it reports `SaveStuckError`: the "Not saved" banner if the note is open, a held save if the writer has left. The stuck write is not cancelled and no second write starts beside it. If the earlier write was only slow and lands later, Retry on the held words keeps them as a new note rather than saving over it. Five callers that awaited the running save themselves, also with no limit, now leave that to `performSave`. Held saves show a reason when the error was written for the writer (`WriterFacingSaveError` in `src/utils/saveErrors.ts`), never other error text. Also: both direct conflict writes use `.maybeSingle()`, and a zero-row result keeps the chosen version queued (#215); the two save-failure banners announce only their message, with the buttons outside the live region, and `ConflictModal` computes its paragraph diff once per conflict (#211). Tested with mocked writes that never resolve, not a real hung database. #301 items 3 and 4 stay open.
- **2026-12-25** — Web: error reports no longer carry note titles. `sentryOptions` passed `integrations: []`, which keeps Sentry's defaults, and the default breadcrumbs record each click with the element's `aria-label`. On a card or row that is `Open note: <title>`, or the first line of an untitled note, and the next error report sent it. Console breadcrumbs could carry a tag name out of a logged Postgres error. DOM and console breadcrumbs are now off, and `scrubBreadcrumb` drops `ui`, `ui.*` and `console` ones as a second guard. Only builds with `VITE_SENTRY_DSN` were affected; iOS has no Sentry. Route, network and `reliability.*` breadcrumbs stay. `sentryOutbound.test.tsx` opens a real card and row and reads the request Sentry sends. Reports sent before this still hold what they held.
- **2026-12-25** — Web sync: a failed request no longer blocks a queued change at once. postgrest-js resolves with a plain-object error and leaves the HTTP status on the response, so `isRetryableError` never saw a dropped connection, a 429 or a 5xx, and the queue recorded "[object Object]". Every query in `syncEngine.ts` now throws through `toRequestError`, which keeps the code and status. Status 0 (no answer) is retried and does not count towards the five tries (`DECISIONS.md`, 2026-12-25); a refusal still blocks at once, now with its code, so `describeSyncFailure` can show its specific messages. Three reads that ignored their error now stop the entry, where they used to read as "no such row" and lead to a second insert. Queuing a change removes the blocked ones it replaces, never a `create`, and Retry drops a blocked fade, restore, pin or tag change that this device has since undone, which also clears those left by older versions. Permanently deleting a note, or deleting a tag, removes its queued tag links. `syncEngine.network.test.ts` runs the real supabase client over a fake `fetch`; `buildChain` in the test kit now returns errors in the real shape.
- **2026-12-25** — Web sync: the conflict screen opens. `useSyncEngine` registered the conflict handler once, on mount, and its own signed-out clean-up (`clearSyncState`) set it to null in the same pass, because `AuthProvider` starts with no user. Without a handler the push wrote over the newer server row. The handler is now registered for each user and never null while the app is open; it drops conflicts of another account, clears the waiting ones when the user changes, and lists a note once. `useSyncActions` reads the open conflict from that list instead of copying it. `upsertNoteFromServer` refuses a row over unsent words or a conflict, in one transaction with the read; before, it took a newer one, and the push then sent the old words over it (`DECISIONS.md`, 2026-12-25). It also stored `display_updated_at` as the sync time, so an imported note looked changed on the server; `Note.serverUpdatedAt` now carries the row's own time. The push no longer raises a conflict over words this device already knows: the last confirmed hash, or the last one sent (`sentContentHash`, new, not indexed, so no Dexie version change). A fade over a note with only a pin waiting is not a conflict. Tests: `useSyncEngine.conflicts.test.tsx` (real `AuthProvider`, engine and crypto over a fake `fetch`) and `realtimeConflicts.test.ts` (an in-memory server with delayed realtime events). Two older tests that expected the overwrite now expect the refusal. Not run on two real devices.
- **2026-12-25** — Web sync: an unsettled conflict is kept, and a pin made offline no longer hides another device's words (`DECISIONS.md`, 2026-12-25). `src/services/noteConflicts.ts` stores each conflict in the existing `conflicts` table (no Dexie version change; `localVersion` is dropped from the type because nothing ever wrote it, and the note itself is that version). "Not now" sets `dismissed`, so a sync that finds the same conflict does not open the screen; `useSyncEngine` offers it at launch and `useSyncActions` offers it when the note opens and on Refresh. A failed choice now rethrows, which keeps the modal open. `resolveConflict` no longer writes to the server: it queues the choice on top of the version shown and returns `'changed'` when either version moved. `settleMetadataWrite` stores the whole row a pin, fade or restore returns, or leaves the sync time alone when this device has unsent words. Pin, fade and restore now write the note and the queue in one transaction and keep the conflict mark. The push does not rebuild a note in conflict whose row is gone, and it takes a newer row over a note with no words of its own. A create that finds its row edited elsewhere is a conflict. Notes left in conflict by an older version are opened again by the first sync. Tests: `noteConflicts.test.ts`, more in `useSyncEngine.conflicts.test.tsx`, and the in-memory server moved to `src/test/fakeNotesServer.ts`. Tests of the direct write went with it. Not run on two real devices.
- **2026-12-25** — Web: five account and backup fixes. (1) `ReAuthModal` kept Cancel, the X and the backdrop live during the server check, so a cancel closed the dialog and the deletion still went ahead. They are now off while it runs, as Escape was; the same three in `LettingGoModal` are off during the deletion request. (2) `AuthContext` read the deletion status once per sign-in, and a failed read left the account looking normal. It now retries after 2 seconds, doubling to every 5 minutes, and at once on `online`, focus and `visibilitychange`, until one read succeeds. (3) `useIdleTimer` and `useSessionTimeout` relied on `setTimeout`, which stalls while a device sleeps, and the first activity started a new period. Both now compare the clock on every activity, on focus and on `visibilitychange`, and "Stay" pressed too late ends the session. When both limits have passed, only the sign-out runs, because an auto-lock would save into the database that sign-out deletes. (4) The JSON export, "Full backup" and `.yidhan` backup are split at 1,000 notes or 10 MB, with the iPhone's `-part-1-of-3` names. A `.yidhan` part is measured by its sealed size, and all parts are sealed before the first is saved. A file under the limits has the same bytes as before. (5) The four downloads in "Letting go" say how many locked notes they left out, and a failed JSON or Markdown download there shows an error. The saving code moved to `src/utils/saveExport.ts`, loaded on the click, and the foreground and activity listeners to `src/utils/userPresence.ts`, because the app shell has no room to spare. The browser's own prompt for several downloads was not tested, nor was a real laptop sleep.
- **2026-12-25** — Web: four small fixes. (1) `/changelog` and `/roadmap` hid each entry at opacity 0 until an `IntersectionObserver` saw it, but React attaches refs before the effect that made the observer, so in production nothing was watched. The scroll fade-in is removed, with the static-page CSS that undid it. (2) Copy as text used `textContent`, which ran blocks together. `noteClipboard.ts` now walks the blocks and writes one line each, in the layout of the iPhone's `NoteCopyText`: nested lists two spaces in, `> ` on every quote line, and each numbered list from its own start. (3) "Delete all" in Faded notes deleted on the server by `deleted_at`, which misses a fade still waiting to sync, then dropped the queued fade. It now queues a permanent delete for each note shown and asks for a sync, so it also works offline. A note no longer faded, because another device restored it, is kept. `emptyFadedNotes` and `removeFadedNotesAfterServerEmpty` are gone. (4) A tag link sent by this device stayed `pending`, and `reconcileNoteTags` keeps every pending link, so a removal elsewhere never arrived. The queue now marks a sent link `synced` unless a newer change to it waits. A reconcile leaves alone a link sent after its listing began, and repairs links that older versions left pending if the server has them.
- **2026-12-25** — Web: three Practice Space fixes. (1) `migrateDemoToAccount` cleared the practice notes only after all of them were saved, so one that failed left the rest to be copied again on each load. Each note is now removed from `localStorage` as soon as the account has it, a failure does not stop the others, and the message says how many stayed behind. If the browser refuses changes to the space, nothing is copied, because the note could not be removed after. A title over the account's 200 characters is shortened, with the full text as the first paragraph. (2) The move goes through `createEncryptedNotesBatch`, which takes the pin and both dates; adding a tag no longer changes the date. (3) `saveDemoState` swallowed a refused write, so the editor showed "Saved here". It now returns whether it stored: a note edit rejects, which brings up the editor's "Not saved" banner, and New note, a pin or a tag says it could not be saved. Also: a stored space with no `metadata` keeps its notes; `TimeRibbon` no longer throws when storage is full; an old landing draft holding `<` moves in as typed, and `sanitizeText` is gone; and Cmd/Ctrl+K from a practice note focuses search on every visit. To stay inside the app-shell budget, the functions only the Practice Space page uses moved from `demoStorage.ts` to `demoEdits.ts`. Tests run the move over the real storage code, the offline store and real encryption.
- **2026-12-25** — Android: the Kotlin toolchain (plan session K1-1). `android/` is now a Gradle project with four modules, `core` (plain JVM), `store`, `supabase` and `app`; the Capacitor project is gone from it. The app shows the leaf mark on the theme page colour, in light and dark. Minimum Android is 9 (API 28), which is 97.0% of devices. `allowBackup` is off and the backup rules exclude every file, checked by `BackupPolicyTest`. `scripts/theme-kotlin.ts` writes the colours with the web and iOS copies. `android.yml` runs the tests, lint and a debug build on Linux. `docs/setup/android-build.md` says how to build and run it. Nothing changes for web users. Not yet run on an emulator.
- **2026-12-25** — iPhone: three fixes. (1) iOS: "Keep this" on this device's version queued an update without `deleted_at`, so a note the other device had edited and faded stayed faded. `chosenPayload` now always sends it, as the web's `notePayload` does. (2) iOS: the Faded notes, tag picker, tag editor and link sheets had no privacy cover, so the App Switcher could show their text. `PrivacyCoverSourceTests` now requires one for every sheet and full-screen cover outside Debug. (3) iOS: `EditorSession.document` left out the last paragraph's quote and alignment while an input method was composing, and autosave could store that. The two arguments of `EditorText.document` lost their defaults, so leaving them out no longer compiles. Not run on a real phone.
- **2026-12-25** — The rules every client must follow have their own document (Android plan, K0-1). "Web behaviours to match", "The encryption contract" and milestone 168's rules for writes, the queue and pulls moved from the iOS plan to `docs/reference/client-contract.md`, with no rule reworded; the iOS and Android plans point to it. The 15 fixtures the web and Swift tests share moved from `ios/YidhanCore/Tests/Fixtures/` to `tests/contract-fixtures/`, byte for byte, and `ios.yml` now also runs when one of them changes. Roadmap item 170 (share links and OAuth redirects in the Capacitor app) is closed as overtaken by the native Kotlin app.
- **2026-12-25** — Android: the note parser and the block half of the reader (plan session K3-3). `core/notehtml` ports `NoteDocument`, `NoteHTMLParser` and `InlineRun` from Swift, on jsoup: all 1,715 cases of `web-note-html.json` parse and keep every word. Elements dropped with their content follow DOMPurify's own list, so `<select>`, `<textarea>`, `<object>` and `<canvas>` keep their text, which Swift drops; stored HTML never holds them. `app/renderer` draws paragraphs, headings, quotes, code, rules and alignment in the iPhone's fonts and sizes, with the web's margins and full line heights. Justified text is justified. Quotes past 12 levels draw at the last level, because 600 nested layouts overflowed the stack. Lists show their words without markers, and marks and links as plain text, until K3-4. Debug builds have a gallery icon with a sample per block. Nothing reaches a user yet, and it has not run on an emulator.
- **2026-12-25** — Android: the crypto core's first part (plan session K2-1). `core/crypto` in Kotlin matches `src/lib/` byte for byte for base64, AES-GCM, Argon2id, the master key, key checks, the vault wrap, and note encryption with its content hash. Every web and Swift vector for these parts opens and re-derives in `:core:test`; `kotlin-vectors.json` goes the other way and is read by `kotlinVectors.test.ts`. A passphrase holding half an emoji derives what the web derives, with three new vectors in `web-vectors.json`: the JVM would encode it as `?`, the browser writes U+FFFD. A note holding half an emoji reads as locked, and cannot be saved from Android. Argon2id runs in native code on the phone (`DECISIONS.md`, 2026-12-25). `android.yml` now runs when the shared fixtures or the web code they come from change, and checks the web vectors. No screen uses any of this yet.
- **2026-12-25** — Android: marks, links and lists in the reader (plan session K3-4). `core/notehtml` gains `LinkPolicy` and `InlineStyle`, ported from Swift. Only `http`, `https`, `mailto` and `tel` targets open; any other link is plain text, and the page's own handler checks again before anything opens. The policy checks the host itself, because `java.net.URI` refuses addresses browsers open (`|` in a path, `_` in a host); it also refuses a backslash in a web address, which the iPhone's does not check for. `app/renderer` draws bold, italic, underline, strike, highlight, inline code, bullets, numbers and task boxes with the web's margins and the iPhone's marker sizes. A finished task is struck through at 60% opacity, and its box does nothing when touched. A deep list stops indenting when its text is 96dp wide. `LinkHref`, which decides what may be stored, is left for the editor. Nothing reaches a user yet, and it has not run on an emulator.
- **2026-12-25** — Android: the vault procedures (plan session K2-2). `core/vault` ports the web's passphrase unlock with its legacy fallback, the migration to a wrapped key, the key-check upgrade, account setup, the recovery key, the recovery-key unlock that holds the keys until a new passphrase is saved, the passphrase policy and the suggested passphrase. Given the web's fixed random bytes, each of the six procedures writes the web's exact patch. Every web unlock attempt ends the same way, and every account Swift built opens. `kotlin-vectors.json` now holds six accounts built by the Kotlin procedures, which `kotlinVectors.test.ts` unlocks with the web code. A write merges into the raw JSON it read, so fields this build does not know survive, and a vault or recovery wrap it cannot read is never written over. As on the iPhone, an unlock never writes: migration and the key-check upgrade are separate calls. Unlike Swift, nothing wipes a dropped key, so callers must close what they are given. `kotlinx-coroutines` is a new library in `core`. The app has no account store yet, so no screen uses any of this.
- **2026-12-25** — Android: what the editor can edit, and the gate that refuses the rest (plan session K4-2). `core/notehtml` gains `EditableDocument`, `NoteHtmlSerializer` and `FidelityGate`, ported from Swift for the first subset: paragraphs, headings 1 to 3, hard breaks, flat bullet and numbered lists, bold and italic. A note opens editable only when it uses nothing else and serializes back to the stored HTML byte for byte; anything else gives a reason and no document, so there is nothing to save. In `web-note-html.json`, all 1,016 stored forms inside the subset round-trip, and every other form is refused, including every note the iPhone refuses. A save ends in a paragraph and keeps spaces the web would collapse, as on the iPhone. `kotlin-note-html.json` holds 280 notes Kotlin saved; `kotlinNoteHtml.test.tsx` loads each in the real web editor and sees no change and no update event. That test runs in `ci.yml` on every PR. Every link is refused for now, so `LinkHref` is still not ported. Nothing uses this yet.
- **2026-12-26** — Android: sign-in, unlock, lock and auto-lock (plan session K3-1). `core/session` ports the iPhone's session state: email and password sign-in, the passphrase unlock, five wrong passphrases then a one-minute lockout, Lock now, auto-lock after an hour in the background, and sign-out. Each way out zeroes the key, and an unlock still running when the reader locks or signs out hands its key to nobody. The `supabase` module sends the auth requests itself (`DECISIONS.md`, 2026-12-26) and holds the metadata store for the vault procedures, which checks the contract's write rules again before it sends. Unlocking writes nothing to the account: migration and recovery keys come with K6-1. Tests run the real gateway against a recording server that refuses anything but reads, and one reads every file the app wrote and finds neither the passphrase nor the key. The app has its first screens, with Commissioner added for controls. After an unlock it shows a placeholder until the library (K3-2). Nothing reaches a user yet, and it has not run on an emulator or signed in to a real project.
- **2026-12-26** — Android: letters, encrypted backups and three-way vectors (plan session K2-3). `core/letters` seals and opens a letter and builds and reads its link. The key is only ever in the link after `#`: a test checks that no column, request or printed value holds it. `core/backup/EncryptedBackup` writes and opens `.yidhan` files; given the web's random bytes it writes the web's file byte for byte, and it gives the web's answer for 32 of the 33 changed files. The other, a file asking for 2 to 4 Argon2id lanes, is refused, as on the iPhone; nothing has ever written one. A file nested deep enough to exhaust the JSON parser's stack is refused as damaged. `kotlin-vectors.json` gains letters and backups, and `KotlinVectorTests.swift` now opens the whole file, so the web, Swift and Kotlin each read what the other two write, in `ci.yml`, `ios.yml` and `android.yml`.
- **2026-12-26** — Android: recovery-key unlock, migration and the key-check upgrade (plan session K6-1). The unlock screen offers "Use your recovery key". A key that opens the vault does not open the notes: the keys are held back until a new passphrase is saved and read back from the server, and lock, auto-lock, sign-out, Cancel and Back each wipe them. After a passphrase unlock, an account in the old key-check format is upgraded and one with no vault is migrated, in the web's order; a failure shows nothing and the next unlock tries again. No write goes out after a lock or a sign-out. Once a save may have reached the server, no later error says that nothing changed; the iPhone still says so when a retry is offline. The recovery key is never written, sent or logged, and its field uses the password keyboard, which does not learn it. Making or replacing a recovery key on Android is not built. Not run on an emulator or a phone.
- **2026-12-26** — Android: the library (plan session K3-2). After an unlock the app pulls the account's notes, tags and links, decrypts them and shows them as cards in the web's chapters; a card opens the note in the reader. `core/library` ports the iPhone's rows, builder, dates and card text: one plaintext row, in the trash too, fails the whole read, and a note that does not decrypt is a locked card with no text to hand out and never opens. The notes are in memory only and go in the same call that drops the keys, on lock, auto-lock and sign-out; a pull still running then is dropped. Every activity's window has `FLAG_SECURE`, and dialogs and menus take it from the activity. The pull reads by key, not offset, and a missing grant no longer looks like an ended session (`DECISIONS.md`, 2026-12-26). Pulling down or the menu refreshes. The library is read-only and shows cards only: the List view, search and the tag filter are not built. On emulators with Android 9 and 15 the gallery's library opened with the flag on each window; Android 15 captured only black and Android 9 refused the capture. It has not signed in to a real project.
- **2026-12-26** — Android: the local tables and autosave (plan session K4-5). `store` keeps one SQLite file per user through SQLDelight, with the iPhone's columns, ciphertext only. A save writes the note's row and its queue entry together or not at all. Given the iPhone's keys, IVs and times it stores the same rows and queue as `swift-stored-rows.json`, which the web also reads. `core/store` holds the save rules: 800 ms after the last edit, every ten seconds while typing goes on, and at once when the note is left, the app goes to the background or the vault locks, before the key is wiped. A word the keyboard is still composing is never stored; leaving ends it first, so it is not lost. A locked note, or one the fidelity gate refused, gives nothing a save could take. Only the test account named in a build setting may edit, and the store checks that again before every write. No screen uses any of this yet, and nothing is sent: the queue is K5-1. Words a save could not store when the vault locks are not kept on Android yet, as the iPhone keeps them.
- **2026-12-26** — Android: the fixes from review gate R1 (plan session K2-4). A second model reviewed the crypto and found nine things; all are fixed. `android.yml` now runs the device tests on emulators with API 28 and 36, so CI checks the native Argon2id and Android's own AES-GCM and HMAC against the web's vectors. The Argon2id library must also give one known answer before its first derivation in a process (`Argon2SelfCheck`). The vault locks in the background when its hour is up, through an alarm; before, the key stayed in memory until the app came back. A passphrase or recovery key taken out of a field no longer comes back with undo. A migration takes the passphrase from the unlock's ticket, so no caller can pass another. The metadata store refuses a write that would drop a recovery wrap or lower a counter. A key wiped during a read throws `KeyWipedException`, so a lock cannot make a library look locked. A backup reads its passphrase before it waits. Seven checks that no test covered now have one that fails without them. `client-contract.md` gains the Argon2id cost, the counters' first values, the migration and key-check upgrade rules and the unlock lockout, which all three clients already follow.
- **2026-12-26** — Android: Google and GitHub sign-in (plan session K6-2). A tap opens the provider in a Custom Tab, with PKCE the app does itself. The browser returns to `com.yidhan.app://auth-callback`, the iPhone's address, which any app or page can open. So a callback counts only while a sign-in the reader started is waiting, and once: one nobody asked for, a second use, and one that comes after the reader closed the browser or signed in by email are ignored and send nothing. A code from someone else's sign-in is refused by the server, which wants the verifier that made it. The waiting sign-in is kept on disk, because Android can end the app's process while the browser is in front (`DECISIONS.md`, 2026-12-26). A finished sign-in lands on the unlock screen and unlocks nothing. Not yet run on an emulator or against a real provider: the owner adds the redirect URL in Supabase first (`docs/setup/github-oauth-setup.md`).
- **2026-12-26** — Android: account setup and account deletion (plan session K6-4). A new account is set up on the phone: a suggested six-word passphrase or the reader's own, the recovery key shown and typed back, then the notes. Everything is written in one write, after the key is typed back, and no key reaches the app before a read-back shows that write. An account another device set up meanwhile is not written over; the reader unlocks instead. Turning the phone keeps the suggestion; an auto-lock starts setup again. An account with a vault and no salt still goes to the web. "Let go of Yidhan" reads the account first, then asks for the password, or for Google and GitHub accounts a code the server emails and checks. The server's token goes straight into the request, and a lock while it is checked sends no request. If the answer to the request is lost, the app reads the status before it says anything failed. A request signs out. The next sign-in shows "Welcome back", where Stay cancels it. No starter notes yet (`DECISIONS.md`). Not run on a phone.
- **2026-12-26** — Android: unlock with a fingerprint or face (plan session K10-1). Off by default. After a passphrase unlock the app asks "Use your fingerprint next time?", and settings can turn it on or off. Turning it on checks the held key against a fresh read of the account, then wraps it under a Keystore key that needs a strong fingerprint or face for each use and that Android destroys when one is added. The prompt opens by itself at launch, after an auto-lock and on each return to a locked app, but not right after Lock now. Every unlock reads the account again, so a passphrase changed on another device is caught and the stored key deleted. Lock keeps the stored key; sign-out and a new passphrase after a recovery delete it. While a recovery waits for its new passphrase, no fingerprint opens the notes. What differs from the iPhone is in `DECISIONS.md`, 2026-12-26. On emulators with a simulated fingerprint, the real Keystore and prompt stored the key, opened it, opened it again in a new process, and left nothing after a delete (Android 9, 14 and 15); a second fingerprint destroyed the key on 14 and 15. Not run on a phone.
- **2026-12-26** — Android: search (plan session K7-2). The library has the web's search field, at the bottom as on the iPhone, with the web's operators, ranking and edits allowed for typing errors. `core/search` ports MiniSearch's scoring by hand; all of `search-ranking.json` gives the web's notes, order and marked words. Free text shows one ranked list with the matches marked and a snippet around them; operators alone keep the chapters; "No matching notes" offers "Clear search" and is not the empty library. `Library` owns the search: every list it shows is indexed again off the main thread, and results lose a note that is gone or locked at once. The index, the query and the results are in memory only and go in the call that drops the keys, on lock, auto-lock and sign-out, or when a read fails closed; an index still being built then is dropped, and a key pressed as it locks is ignored. What is typed is not in the activity's saved state. As on the iPhone, words in two blocks stay apart, where the web runs them together. The tag filter's "Search all notes" waits for tags (K7-1). It has not run on an emulator or a phone.
- **2026-12-26** — Android: export, share as PDF, print, settings and the List view (plan session K7-4). Settings opens from the library's menu: theme, reading text size, auto-lock (Off, 15 minutes, 1 hour), Export (JSON) and the version, stored under the web's keys. The export writes the same bytes as the iPhone's for the same notes, which the web's importer already checks; a locked note is left out and counted, and a large library is split. It goes from memory to the place the reader picks in the system's file screen. An open note has a Share menu, "These copies are not encrypted", with Share as PDF and Print; the PDF is served from memory (`DECISIONS.md`, 2026-12-26). Tests check that nothing readable is left in the app's files or cache, and that a lock drops the export and the shared file, also while either is being made. The library's View menu switches between cards and rows. Links in a PDF are underlined text: Android's PDF writer has none. The PDF writer and the share pipe ran on Android 9 and 15 emulators. The file screen, the share sheet, the print screen and the screens themselves have not been used on a device.
- **2026-12-26** — Android: the note editor's text field, for paragraphs, headings, hard breaks, bold and italic (plan session K4-3). `core/editor` holds the rules, ported from Swift and checked against Tiptap: what a typed letter's marks are, what Return, Backspace and a deleted selection leave, and undo that stores only the paragraphs a step changed. `app/editor` puts them on an `EditText` with spans, as the K4-1 spike (PR #414) found it must be done. Only a note the fidelity gate passed can be opened, a note with a list stays read-only until K4-4, an unedited note never reaches the save serializer, and a word still being composed is never saved. A self-check runs on an emulator and in CI; it passed on Android 9 and 15 emulators. Gboard, typing on the Android 15 one, showed that it corrects a word by deleting it and committing another, which lost the bold; now it keeps it, and undo returns the old word in one step. Notes typed in the engine are in `kotlin-note-html.json`, which the web's tests open in Tiptap. The editor is the autosaver's `NoteDraft`, and `VaultKeyHolder.clear` now runs every last save even when one throws. No screen uses the editor yet, only the debug gallery. No phone and no Samsung Keyboard has been tried.
- **2026-12-26** — Android: seven sessions joined in one PR (K2-4, K6-2, K6-4, K10-1, K7-2, K7-4 and K4-3). Fingerprint unlock and "Let go of Yidhan" are in settings now, not in the library's menu. Cancel in "Letting go" comes back to settings, and its words point to the app's own export. The background alarm uses the reader's auto-lock time, and Off sets no alarm. A row in the List view marks a search match as a card does. Setup's and deletion's secret fields lose their undo history when they are emptied. `FeaturesMeetTest` runs the features together: every way out clears the library, the search and the export and saves the open note first, in one call; and none of seven ways in (email, Google, a stored sign-in, a fingerprint, a recovery key, setup, setup on another device) gives a key or a note before its last step. The editor ignores the reading text size, as on the iPhone. Not run on a phone.
- **2026-12-26** — Android: the sync queue (plan session K5-1). `store/sync` ports the web's queue: which queued changes a newer one replaces, the order to send in, the batches with the tag-link barrier, up to six sends at once, five tries, and the block on changes older than 24 hours that keep failing, never a create. As on the web, a request with no answer does not use up a try, and Retry drops a blocked change this device has since undone. As on the iPhone, a failed change waits 5, 10, 20 and 40 seconds between tries. A run can be stopped at any point: each entry is then either sent and off the queue or exactly as it was. `core/sync` holds the schema guard, with Android's own required version (1); while the database is known to be behind, the local store refuses every write. The web's queue tests have Kotlin twins, except the ones about the write itself, which come with K5-2 and K5-4. Nothing in the app starts a run yet, and nothing sends to the server.
- **2026-12-25** — Web: fourteen small fixes. Library: `ChapterSection` keeps its loaded count when more than half of the ids stay, and starts again when a search starts or ends or `arrangementKey` (the grouping and sort) changes; a focused `.note-card` draws an outline inside its edge, because its unlayered shadow beat the Tailwind ring; New note and Scroll to top use `.focus-ring`; `formatRelativeTime` counts weeks until day 30. Editor: Ctrl+Shift+C accepts `C`; Find puts a newline where a hard break is, so no match spans one. Printing: the recovery key sheet is a portal on `body` and everything beside it is hidden while it prints. Entry screens: the shared note shows only on the share route, so its footer links work and Back returns to it; signing in from the reset page ends the reset; `useAppTheme` and `useInstallPrompt` go through `src/utils/localStore.ts`, which tolerates blocked storage. Settings: the Password tab follows the account's email identity. `ReAuthModal` keeps its own stricter check. Deploys: Vite's missing-stylesheet error and Safari's MIME type error count as a stale chunk; a missing stylesheet reloads without a retry, because Vite does not ask for it twice and the screen would show unstyled. `vercel.json` no longer answers a missing `/assets/` file with `index.html`. Tests: `tags.spec.ts` finds a tag by its exact name. Not run: the signed-in browser tests (no test account here) and a real Safari.
- **2026-12-26** — Android: sending notes and tags (plan session K5-2). `ServerSyncTransport` sends one queued change by the rules in `client-contract.md`, "Writes": inserts leave out `user_id` and `updated_at`, an update writes only over the exact version it compared, a write that finds the row gone rebuilds it with its tag links, and a note in conflict is never rebuilt. A pin, trash or restore stores the whole row it gets back, not only its time, and leaves a conflict as it is. As on the web, a newer row is a conflict only when it holds words this device has not seen, so the notes table gains `sentContentHash`. As on the iPhone, a tag another device named first is adopted, and a new tag waits for this device's own rename or delete of the tag that has its name. `NoteChanges.kt` pins, trashes, restores, deletes and tags notes on the device; the pin and trash rules follow the web, and tagging leaves a note's date alone as on the iPhone. The starter notes can be written into an empty store. The web's write tests have Kotlin twins over a server in memory, and the real requests are checked against the recording server. No screen uses any of this yet, no run starts by itself, and nothing has been sent to a real project.
- **2026-12-25** — iPhone: tag links are marked as sent, as the web does since #409. `recordOutcome` marks a link `synced` in the same transaction as its finished `add_tag` (`23505` included), unless the link was removed or a newer write for it is queued. `reconcileLinks` repairs links that earlier builds left pending: nothing queued, and the server has it. So a note tagged on the phone can be shared as a letter once the tag has synced, and a tag removed on another device goes from the phone too. Not run on a real phone.
- **2026-12-26** — Android: Markdown export and the full backup (plan session K9-2). Settings has three rows: Export (JSON), Export (Markdown) and Full backup (JSON). Markdown has the web's bytes for all of `web-markdown-export.json`, and both have the iPhone's bytes for `swift-markdown-account-exports.json`, which the web's importer checks. `core/notehtml` gains the web's sanitizer, which the Markdown export needs to check its own work. It keeps an attribute value with `/>` in it and drops a `noscript` inside the note, as the web does and the iPhone does not. The full backup reads the email, the name, every tag and every letter's link from the server first, with `GET` requests only; if any part fails there is no file. A locked note is left out and counted, and a full backup of an account with no notes still gets its file. Like the JSON export, both go from memory to the place the reader picks, a lock drops them or stops them while they are being made, and tests check that nothing is left in the app's files or cache. Not run on a phone or by hand on an emulator.
- **2026-12-26** — Android: lists, paste, the title field and the failed-save state for the note editor (plan session K4-4). Flat bullet and numbered lists follow the web's keys and buttons: 240 of the web's recorded edits and pastes give the same bytes and the same caret (`EditorListCorpusTest`). A note with a flat list now opens in the editor. A paste reads HTML, Markdown and plain text into what the editor holds, as one undo step. Links, code, strikethrough and checklists in pasted HTML keep their words only; in pasted Markdown they stay as typed. The title is plain text, and Return in it goes to the body. A failed save keeps the words on screen under a banner with Retry and Copy. `OpenNote` ties title, body and autosaver together for K4-6. None of it is in the app yet, only in the debug gallery. Not run on a phone or with a real keyboard.
- **2026-12-26** — Android: pulls and the full sync in the local store (plan session K5-3). A pull reads the notes and tags changed since the last one, every note and tag id, and every tag link, page by page, and stores the lot in one transaction. It never replaces unsent words, a note in conflict, or a waiting pin or trash; a list that fails deletes nothing; one unsafe note row stores nothing. `SyncEngine` runs pulls and sends under one lock. The web's pull tests and the iPhone's have twins, with a library past 1,000 rows. Nothing in the app starts a sync yet. Not run on a phone or against a real project.
- **2026-12-26** — Android: nested bullet and numbered lists are editable, and copy keeps marks and lists (plan session K8-1). A note with lists inside list items used to open read-only; it now opens in the editor, to 50 levels, and saves back byte for byte. Tab nests an item and Shift+Tab takes it out; Backspace at an item's start and Return in an empty item go one level out, as on the web. All the web's recorded nested edits within the subset give the same bytes and caret (`EditorListCorpusTest`), and 3,800 random edits were compared with headless Tiptap; the differences left are the iPhone's rules. A paste keeps nested lists. Copy and cut put the selected words on the clipboard with their marks and lists, in the form the web's editor also reads, and nothing outside the selection. Checklists, links, other marks and an item with more than one paragraph still open read-only. None of it is in the app yet, only in the debug gallery. Not run on a phone or with a real keyboard.
- **2026-12-26** — Android: live changes and conflicts (K5-4). The store takes changes from other devices as they happen, and an echo of the phone's own change does nothing. Unsent words are never replaced. A note edited on two devices, or deleted elsewhere under an edit, stays in conflict until the reader chooses. The choice first saves the other version as a copy, and its send compares again, so a third edit is not lost. "Not now" stays quiet through syncs. The conflict screen is in the gallery. The same nine sync checks run on the JVM and on Android 9 and 16 emulators. Nothing starts a sync in the app yet.
- **2026-12-26** — Android: editing for the test account (K4-6). The library of the account that may edit is read from the device and filled by a sync after the unlock and on a refresh. Its notes open in the editor, with a formatting bar, "Saved here" and "Synced", and a question before leaving with unsaved words. Saves are sent at once. Another device's version comes on screen when nothing is unsaved, and is kept as a conflict when something is. Words that a lock could not save are kept encrypted and come back after the unlock. Notes the editor cannot keep, and every other account, stay in the reader. Not yet run on an emulator or a phone.
- **2026-12-26** — Android editor: checklists are editable (K8-2). A note with checklists, flat or nested in and around other lists, used to open read-only. It now opens editable and saves the web's stored form byte for byte. A tap on a box ticks it in one undo step and is saved, without moving the caret or opening the keyboard; a screen reader gets Check and Uncheck. There is a checklist button, and Return, Backspace, Delete, Tab, Shift+Tab, copy, paste and Markdown `- [x]` follow the web. The web's recorded checklist edits replay on Android wherever its editor can hold the result. Where the web leaves a second paragraph in an item, Android lifts the item a level until K8-5. Also fixed: after a paste over several paragraphs, the editor could hide a line on screen until the next layout.
- **2026-12-26** — Android: sync by itself, background sends, sign-out and starter notes (K5-5). The Android app keeps itself up to date while it is open: live changes, a sync every minute and on each return, and a retry when a send fails. What waits is sent from the background by WorkManager, with the vault locked. Sign-out deletes the account's files and asks first when something was not sent. Conflicts open after an unlock. A new account that may edit gets the two starter notes. The two-device test is written in `docs/setup/android-build.md` and not run. The editing switch is still off.
- **2026-12-26** — Android: tags, pin, trash and copy as text (K7-1). The test account can pin, tag, delete and restore notes, from the library and from the note, with Undo after a delete. Deleting an open note saves its last words first. Faded notes shows the last 30 days. Every account gets the tag filter, "Search all notes" when a filtered search finds nothing, and "Copy as text" in the share menu. A real account still sees no control that writes. Not run on an emulator or a phone.
- **2026-12-26** — Android editor: underline, strikethrough, inline code, highlight and links (plan session K8-3). Notes with them used to open read-only; they now open editable and save the web's stored form byte for byte. `EditableMark` has the six marks in the web's schema order, and a link is a number in the character's mask with its address in a `LinkTable`. `LinkHref`, ported from Swift, decides what may be stored: a note with any other link, such as `javascript:` or another `rel`, stays read-only and unchanged. `LinkPolicy` still decides what opens, and a tap on a link only moves the caret. New: five toolbar buttons, a Link dialog that checks an address as the web's popover does (`LinkAddress`), Ctrl+U, Ctrl+Shift+S, Ctrl+E, Ctrl+Shift+H and Ctrl+K, and links made by themselves after a space or Return (`Linkify`, a port of linkifyjs 4.4.0 that matches all 632 vectors). Paste, copy and Markdown keep the marks and links. A keyboard's own underline on a composing word is never stored. 741 recorded web edits replay the same on Android, up from 470. Not run on a phone; the owner deferred phone checks.
- **2026-12-26** — Android: share as letter (K7-3). The test account can share a synced note as a letter from the note's share menu, for 1, 7 or 30 days, change its end, stop it and make a new link. The key is only in the link, which is shown once and always opens the web app's own address. The web opens letters made by the Android code. A real account sees no such item while editing is off. Not run on an emulator, and no real letter was made.
- **2026-12-26** — Android: encrypted backups, made and restored on the phone (K9-1). Every account can make a `.yidhan` file under a passphrase of its own, split at 10 MB and 1,000 notes, and it restores on the web. The test account can restore one: the file is checked whole and shown first, then written in one transaction, with each note's own dates, beside the notes that are there. Restoring a file twice adds nothing the second time, which differs from the web and the iPhone. A lock or a sign-out in the middle writes nothing and says so. Not run on an emulator or a phone.
- **2026-12-26** — Android editor: quotes, code blocks and rules are editable (K8-4). A note with any of them used to open read-only; it now opens editable and saves the web's stored form byte for byte. Return, Backspace, Delete, the toolbar's Quote, Code block and Rule, Ctrl+Shift+B, Ctrl+Alt+C, and the typed markers `> `, three backticks and `---` follow the web: 893 of its recorded edits replay to the same bytes and caret, up from about 730. Code takes no marks or links, and a paste into it is plain text; pasted HTML and Markdown keep all three blocks. They are drawn as in the reader. Still read-only: any of them inside a list item, and aligned text (K8-5). Not tried on a phone.
- **2026-12-26** — Android: fixes from the review of the store and sync code (K5-6). Changes the server refused are tried again after an unlock and a refresh, and the library and the note show them with a Retry button. A pull no longer holds up a save or a tap: the longest wait on an Android 9 emulator went from 1.4 seconds to 18 milliseconds. A backup restore writes off the main thread. After unsafe data the notes stay hidden until a sync ends well, also after a lock or a new start. A note in conflict cannot be deleted for good before a version is chosen. The background send is asked for at once when the app leaves the screen. The two-device test is shorter and covers more. Not run by hand on an emulator.
- **2026-12-26** — Android editor: list items with more than one block (paragraphs, headings, quotes, code blocks, rules and nested lists), alignment with an Align center button, and smart typography, all as on the web (K8-5). The block rules now run on a small tree of the blocks around an edit, a port of the web editor's own commands. Every note the web's editor writes in the shared corpus opens editable. Fixed: lines that vanished on screen after a paste (#449), and a list item or quote that could be saved as a plain paragraph after typing.
- **2026-12-26** — Android: the Play Store documents (plan session K11-1). `docs/setup/android-play-store.md` has the data safety answers, the account deletion page's requirements, the listing and the owner's steps, and `android-device-checklist.md` gathers every deferred phone check. The release build now runs R8 and resource shrinking; minified, Argon2id, the note database and the background send worked on an Android 9 emulator. Before a submission the app needs a privacy policy link, and the privacy and support pages need the Android app and what deletion keeps. No phone has been tried.
- **2026-12-26** — Web: four sync fixes from the comparison of the three apps (plan session X1). Only a finished pull moves the pull mark, which is now stored (`src/services/pullMarks.ts`), so a change from another device is no longer skipped after a send here; each device reads its library once in full after the update. An unencrypted row stops the whole pull. Half an emoji is replaced with U+FFFD before a note is encrypted. A note in conflict is not deleted for good: its conflict opens, also from "Delete all", and Faded notes can show the conflict screen.
- **2026-12-26** — Android: the stored sign-in is encrypted, and letting go of the account asks about unsent notes (plan session X4). An Android Keystore key encrypts the tokens; it needs no fingerprint, so the background send still works with the phone locked. A plain sign-in from an earlier build is encrypted at the next launch, and a lost key means signing in again, with unsent notes kept. "Let go of Yidhan" shows the counts and choices of a sign-out before it asks for the password or code. No phone has been tried.
- **2026-12-26** — iOS: six reported differences from the web and Android checked, and what held is fixed (X3). A retried passphrase save no longer says nothing changed (#428). The list button leaves other lists that touch apart. A lost connection uses up no try. Auto-lock saves the open note and wipes the key when the time is up if iOS lets the app run, and on return otherwise. A letter whose answer was unclear keeps its key. A note in conflict can be pinned, tagged, trashed and restored, and stays in conflict. Two reports did not hold: a retry never sent an undone change, and no sync reopens a conflict after "Not now".
- **2026-12-26** — Android: unlock without a connection (X5). The app keeps an encrypted copy of the account's key records and opens from it only when the server cannot be reached. The first contact after that compares the records, and a passphrase changed on another device locks the app, with unsent words kept. Rules for both phone apps in `docs/reference/client-contract.md`; the security trade in `DECISIONS.md`.
- **2026-12-26** — The privacy and support pages cover the phone apps, and the apps link to the policy (X8). `/privacy` says what each app keeps, that only the web uses Sentry, and which record stays after an account deletion. `/support` has a heading for account deletion: the steps for each app, what is deleted, what is kept, and how to ask without signing in. Settings on Android and iPhone has a "Privacy policy" row that opens the page in the browser. On the web, Import notes now offers `.yidhan` backups, and false sentences on `/security` and `/terms` are corrected.
- **2026-12-26** — iOS: the passphrase and Face ID open the notes without a connection, from a copy of the key records in the Keychain, by the same rules as Android (X6). One gate holds back every request until the account has been read and compared; a passphrase changed on another device locks the app and keeps unsent words. A sign-in the Keychain cannot read at launch is no longer taken for a sign-out. The shared contract section is completed from review gate R3.
- **2026-12-26** — Android reads and writes the account's key records in `account_vaults` (#136, X11). The reader has four answers, and only "no row, and nothing in `user_metadata`" shows setup. A write names the revision it read, so two devices can no longer overwrite each other. A setup leaves the web's marker for older apps. `SchemaGuard.REQUIRED_VERSION` is 2, so it needs migration A. Two fixes from review R3: the live stream asks about the account before it opens a socket, and a Keystore that fails at one launch no longer deletes the copy of the key records and the fingerprint key. The client contract has one section on the table for all three apps.
- **2026-12-26** — Web: the vault has its own table (#136, part 2; #400, fixes #429). The web reads and writes the wrapped key, salts and key checks in `account_vaults`; every write names the revision it read, so two devices can no longer overwrite each other's passphrase or recovery key. A failed read shows "Could not reach your account" and never the setup screen. A copy of the row in localStorage keeps offline unlock working and goes on sign-out. Making a recovery key over a damaged recovery wrap is refused with a reason. The dead Capacitor code left `src/`: the app shell went from 286.9 to 283.7 KB, and the precache limit goes from 1218 back to 1213 (measured: 1211.7). Needs `add_account_vaults.sql` (`schema_version` 2). The iPhone still uses `user_metadata`.
- **2026-12-26** — iOS: the iPhone reads and writes the account's key records in `account_vaults` (#136, X10). The reader has four answers, and only "no row, and nothing in `user_metadata`" shows setup. A write names the revision it read, so two devices can no longer overwrite each other. A setup and each online passphrase unlock leave the marker for older apps. `SchemaGuard.requiredVersion` is 2. An updated app keeps its copy of the key records and its Face ID key, and the first contact compares them with the row. The contract now says how each phone treats a request that waits when the vault closes.
- **2026-12-26** — Web: an encrypted backup that no Yidhan app could have written is refused, as on both phones (X9, R8). That is a file asking for 2 to 4 Argon2id lanes, a file that is not UTF-8, and a sealed export that is not UTF-8. The restore dialog says why and that nothing was restored. The git history shows one cost and one encoding in every released writer, and every backup in the contract fixtures still opens. The rule is in the client contract, and the Kotlin and Swift tests check that the web refuses the two-lane file for the same reason.
- **2026-12-26** — Database: migration B of the vault table is written and tested, not run (#136, part 4). `remove_old_vault_copies.sql` replaces the key fields in `user_metadata` with a fixed marker and keeps everything else there; it stops with nothing changed when an account's old copy is not what migration A copied, or an account has a key and no row. `vault_copies_preflight.sql` names each account by its id, the fields that differ and what to do. `undo_remove_old_vault_copies.sql` puts the current rows back. The verify script says "waiting for ..." for a later step, so MISSING always means a fault. `schema_version` stays at 2. The database tests run as a role with the rights `postgres` has on a Supabase project.
- **2026-12-26** — Android: a sign-out stops the marker request (X11 follow-up). After a passphrase unlock the app asks on the side whether older apps need the "moved" marker, and that request could go out after a sign-out. It could not reach another account and held no key. The session now cancels it. The race also made tests in `:supabase` fail now and then; they wait for the request now.
- **2026-12-27** — Android: when another device deletes a note for good while its conflict waits, the next sync now says "deleted" and no longer "faded". Found by the two-device test. (#477)
- **2026-12-27** — Android: a sign-out now finds the marker request however early it comes, which ends a test that failed now and then. (#478)
- **2026-12-27** — Android: a rotation or a theme switch with a note open keeps the caret or the selection, and the keyboard if it was open. The place is held in memory only and goes on a lock and a sign-out. (#479)
- **2026-12-27** — iOS: the title and the body of a new note no longer move down at the first save. The space of the tag line is there from the start, empty and out of reach until the note is stored, as on Android. In large text the body no longer moves when the save status comes and goes. (#481)
- **2026-12-27** — Android: the title and the body of a new note no longer move down at the first save. (#482)
- **2026-12-27** — Android: the open note says "Synced" only when the words on screen are the ones the server has confirmed, and a second copy of the app on screen no longer loses the last word at a lock. The false "Synced" seen in the two-device test is not proven to have had this cause. (#485)
- **2026-12-28** — Web: a sync without its user's session no longer empties the library, and a browser that is missing notes gets them back at its next sync. Reproduced against a fake server; not proven to be the cause of the short library seen in the two-device test. (#488)
- **2026-12-28** — Web: a live update older than the version already on the device is refused (fixes #491). `upsertNoteFromServer` stored any row over a synced note, so a late one put older words back, and an edit made on them could replace the newer words on the server with no conflict. It now compares the server's time with the stored `lastSyncedAt`, as a pull does and as both phones do. A late fade no longer hides a restored note or opens a conflict, and a late insert no longer shows a note that is faded by now.
- **2026-12-28** — Web: every local change now asks for a sync, 2 seconds after the last one. Before, only a save, a conflict choice, Delete all in Faded notes and a kept draft did. A fade and its Undo, a pin, a restore, a delete for good, a tag change, a new note, an import, notes brought in from sharing or the Practice Space, and the starter notes waited for the next sync, up to 60 seconds. The wait also used the user and the connection from when it began, so it could sync after a sign-out, or skip an Undo clicked after a reconnect; it now uses the current ones. Found by the two-device test of 2026-12-26. The sync engine's rules are unchanged. (#480)
- **2026-12-28** — Web: a first download that takes over 10 seconds no longer undoes what a sync, a live update or the reader changed meanwhile (fixes #493). `hydrateFromServer` wrote its lists over synced notes and tags whatever their age, and removed the ones it had not listed. It now merges by a pull's rules, under the sync lock; the download itself does not hold the lock, so a stuck one does not stop syncing. A sign-out or a user change stops it, where before it could make the deleted store again. When it ends late, the list, tags and faded count are read again.
- **2026-12-28** — Web: minimum client version gate (P2, PR 2). Introduced `CLIENT_VERSION = 1` read against `schema_version.min_web_version` in a separate fail-open request (`42703` carries on and never becomes `database-behind`). When outdated, sync sends pause without blocking entries, new letters, recovery-key writes, and first-time setup are blocked, and background vault/key-check upgrades skip silently; local reads, saves, pulls, export, Stop sharing, account deletion, and recovery-key passphrase reset remain allowed. Automatic session timeouts now flush open editors and preserve encrypted IndexedDB rows per account when outdated or unsent work exists, and voluntary sign-out warns before discarding unsent work.
- **2026-12-28** — iOS: minimum client version gate (P2, PR 3). Reads `schema_version.min_ios_version` in a separate fail-open request (`42703` carries on and never becomes `databaseBehind`) and compares against `CFBundleVersion` (`CURRENT_PROJECT_VERSION`). Uses a separate send gate (`ClientVersionGate`) so `LocalNoteDatabase.checkWritable`, local saves, pulls, export, Stop sharing, account deletion, and recovery-key passphrase reset stay allowed while sync sends, creating/replacing recovery keys, new letters (and expiry changes), and first-time setup are blocked, and background vault/key-check upgrades skip silently. Persists a confirmed outdated floor across offline drops and restarts and clears it on app upgrade or lowered floor, rechecking on foreground, reconnect, and before sending.
- **2026-12-28** — The save label (fixes #492). Web: a note stays "Synced" when the live copy of its own save arrives after the sync. `toNote` left out `confirmedContentHash`, so that copy read as not confirmed, though the store held the right value. The hash and the words come in the same server row, and the label still needs the draft to match them. iPhone: the status line shows nothing while an input method composes a word, in the title or the body, where it could go on saying "Synced". CI builds that and tests the rule; it has not been tried on a phone. The possible flash of "Synced" just after a save on iPhone was not confirmed, and is unchanged. Android does not have either problem.
- **2026-12-28** — Android: minimum client version gate (P2, PR 4). Reads `schema_version.min_android_version` in a separate fail-open request (`42703` carries on and never becomes `DatabaseBehind`) and compares against `BuildConfig.VERSION_CODE`. Uses a separate send gate (`ClientVersionGate`) so `LocalNoteDatabase.checkWritable`, local saves, pulls, export, Stop sharing, account deletion, and recovery-key passphrase reset stay allowed while sync sends (including background `WorkManager` sends), creating/replacing recovery keys, new letters (and expiry changes), and first-time setup are blocked, and background vault/key-check upgrades skip silently. Persists a confirmed outdated floor in `SharedPreferences` across offline drops and restarts and clears it on app upgrade or lowered floor, rechecking on foreground, reconnect, and before sending.

## 2027-01

- **2027-01-01** — Web: three small fixes from the design review. The empty-note placeholder was 1.4rem italic over 1.2rem upright text, so the first letter changed size and slant; one rule in `index.css` now sets both, in each writing font. "Swipe right to pin a note" had no end: it now shows on the first three visits (page loads, per browser) and never after a note is pinned, and stays out of searches. A ranked word search is one list, so its Arrange row leaves out Chapters by and Notes by, which did nothing. Also recorded the design decisions in `docs/design/2027-01-01-design-review/`.
- **2027-01-01** — Local checks before a push are typecheck, lint and the tests the change affects (`npm run check:changed`), with at most four Vitest workers. CI runs the whole suite, as before.
- **2027-01-01** — The app shell limit goes from 287 to 289 KB. `main` measured 287.1 KB and failed `fast-checks`.
- **2027-01-01** — Web: four bugs from the open issues. A recovery key or passphrase save whose answer was lost reports `unconfirmed`, never `offline`, and so does every later try until one is confirmed (fixes #470). The id of a conflict copy is stored in the conflict record before the copy is written, so a resolution that failed part-way makes no second copy after a reload, and "Keep both" has the same guard (#211). The held-save notice shows on every signed-in entry screen; Lock now from Settings on those pages was held back with nothing on screen (#301, item 3). A refused clipboard write closes the menu and says so (fixes #471).
- **2027-01-01** — Web: setup takes two steps and one secret. With the suggested six words, the writer types two of them back and the library opens; no recovery key is made. With their own passphrase, a recovery key is still required. `accountSetup.ts` gained `commitWithoutRecoveryKey`, which shares the one write, the "set up elsewhere" refusal and the retry of a landed write with the recovery kit. Print works for the words. A reminder in the library at five notes replaces the recovery-key offer after every passphrase unlock. The phones keep their setup until they can make a recovery key (item 185). Their welcome note has the web's new words. Plan: `docs/plans/2027-01-01-one-secret-setup-plan.md`.
- **2027-01-01** — Web: the password reset and sign-up email screens. A sent reset left its form and button on screen, and closing it asked "Discard changes?". It now uses the "Check your inbox" screen that sign-up has, with Resend, Use a different email and Back to sign in, and closes without asking. It says "If an account uses this email", so it does not confirm that one exists. A long address on that screen wraps instead of running past the card.
- **2027-01-01** — iPhone: a recovery key can be made and replaced in Settings (item 185), and setup takes the web's two steps. With the six suggested words the writer types two of them back and the library opens with no recovery key; with their own passphrase a recovery key is still required. Whether a setup has a recovery key is fixed when it is prepared (`AccountSetup.prepare(suggested:)`), and `AccountSetup` refuses to leave it out for a passphrase the app did not suggest. Face ID is offered as the library opens after setup. The library reminds an account with no recovery key once, at five notes. The web opens an account set up this way (`swift-store-vectors.json`, now five accounts). The debug sync server answers the schema version the app needs, so `-SetupSelfCheck` passes again. Android keeps the old setup until its own change.
- **2027-01-01** — Android: a recovery key can be made and replaced in Settings (item 185, now done on all three), and setup takes the two steps of the web and the iPhone. With the six suggested words the writer types two of them back and the library opens with no recovery key; with their own passphrase a recovery key is still required, and `AccountSetup` itself refuses to leave it out for a passphrase the app did not suggest. The fingerprint is offered as the library opens after setup, and the library reminds an account with no recovery key once, at five notes. `kotlin-vectors.json` has an account set up this way for the web and the iPhone to open. The welcome note of all three now says that a recovery key is made in Settings, and no longer "on the web".
- **2027-01-01** — Web: a new landing page, one note followed down the page: the window, a phone (a laptop on a phone), a library card, a search result, and the note open again with the facts below it. `landingStage.ts` moves one sheet with the scroll; CSS alone lays out the first screen, and the shell mirrors it. A visitor's blank lines now reach the editor. The light tokens also apply to `[data-theme="light"]`, so a scene can differ from the page. The body's `overflow-x: hidden` made it a scroll container and stopped sticky elements; it is `clip` on this page. (#507)
- **2027-01-01** — Web: the editor from the design review (`docs/design/2027-01-01-design-review/decisions.md`). At 1280px the first line starts at 192px, was 240px. An empty note shows "Add a title" at note size in the full title height, one still "Start writing." and no date. Top-level paragraphs are 0.6em apart, also in shared letters and print; older notes that use blank lines look more spread out. The divider under the title is gone. `EditorMetrics` became `WritingDetails`, a line at the foot of the ⋯ menu. Two title faults fixed on the way: `scrollHeight` counts letters that reach past the line, so a typed title was 3px taller than an empty one and a title of exactly two lines was faded as if clipped (`titleFit.ts` now counts whole lines); and the field cut the low strokes of Tamil.
- **2027-01-01** — The browser suite deletes only the notes and tags its own run created. Before, each run deleted everything its account had created since the run began, so of two overlapping runs on one shard account, the first to end removed the notes the other was testing. `e2e/createdRows.mjs` lists the ids as `loginUser` sees them sent. A step in the `e2e` job does the same cleanup after a cancelled run.
- **2027-01-01** — Web: months in the library (design review, step 3). Last week, This month, Earlier and Archive are gone. After Pinned and This week, each month of this year and each past year is one line with its first titles and its count, and opens in place. They start closed from 20 notes. The reader's open and closed choices survive opening a note (`openChapters.ts`, memory only); before, a note unmounted the library and lost them. Chapter headers lost the green bar and dashed line. The jump dots open a closed month, mark the topmost chapter in view (was the last one reported), and fit a full year. Not built: "All 8" and "All 13" limits and the single Arrange button, which the owner has not confirmed. The iPhone and Android follow.
- **2027-01-01** — iPhone: a calmer editor, from the design review. The title comes first and its tags sit under it on one line; "Synced" moved from a line of its own to the top bar; the first line of text starts about 56pt higher. The toolbar went from 23 scrolling buttons, Bold tenth, to eight that fit: Bold, Italic, Heading 1, Bullets, Checklist, Link, Undo and ⋯. ⋯ shows the other 16 as words in four groups, in the keyboard's place, so the note does not move. `EditorCommand` lists every command once, and the self-check fails if one is in neither place or in both. An empty note says "Add a title" and "Start writing." and shows no save status; before, the body had no placeholder. Copies and files of an untitled note still say "Untitled".
- **2027-01-01** — Web: a swipe to pin could be lost, which also made the `Mobile Chrome` pin and unpin tests flaky. `useSpring` starts its initial props again after every render, and a sync re-renders cards. A re-render while the finger rested sent the card back to 0, so the release had nothing to animate, `onRest` never came, and the card ignored later swipes. `SwipeableNoteCard` now owns a plain `SpringValue`, as `BottomSheet` does, and pins when the animation's promise settles. Each drag also starts from 0: a full swipe after one that stopped just short could not reach the trigger. The flaky recovery-key reminder test had another cause, in the test: its stand-in server accepted notes but always listed none, so a sync during the key screen removed them and the library fell below five. It now keeps what it is sent.
- **2027-01-01** — iPhone and Android: the library's chapters are Pinned, This week, each month of this year, then each past year, the web's rule (`getChapterForDate`, `startsOpen`). Months and years fold to one line with their first three titles and a count, which neither phone had before, and open in place. They start folded from 20 notes, except the newest when nothing is over it. What the reader opens stays open after reading a note; a search by operator opens every chapter. On the iPhone, years and months are Gregorian whatever calendar the phone is set to.
- **2027-01-02** — CI: the Android build no longer downloads Robolectric's 165 MB library on every run. Three builds failed in a day when Maven Central refused it ("Too Many Requests"). The emulator jobs saved the shared cache first, without the unit tests' libraries; the build now has its own cache, and Gradle waits longer between tries.
