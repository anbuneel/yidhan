# Yidhan — working agreement

A calm, distraction-free, end-to-end-encrypted note-taking app. React 19 +
TypeScript + Vite, Tailwind v4, Tiptap, Supabase.
Native apps: SwiftUI in `ios/`, Kotlin in `android/`.
Live at https://yidhan.vercel.app.

This file owns operating rules and architectural invariants — the things an agent
must not violate. It deliberately does **not** mirror the codebase: counts, field
lists and file inventories belong to the files that own them.

## Where things live

| Question | Owner |
|---|---|
| Why does this product exist? Who is it for? What will it never do? | `PRODUCT.md` |
| Why did it become this way? | `DECISIONS.md`, foundational list first |
| Colour, type, spacing, component rules, voice | `DESIGN.md` |
| What shipped, and when | `docs/progress.md` |
| What's deferred, and what's refused | `docs/roadmap.md` |
| What we're working on right now | the `Status: ACTIVE` plans in `docs/plans/` |
| Database schema, and the order to change it in | `docs/technical-spec.md` |
| Screen layouts, keyboard shortcuts, slash commands | `docs/ui-layout.md` |
| What every client must do alike: encryption, sync rules, shared behaviours | `docs/reference/client-contract.md` |
| User-facing behaviour specs, incl. export and backup | `docs/reference/` |
| Why a review finding was rejected | `docs/reviews/` |
| Native build, test and device checklists | `docs/setup/ios-build.md`, `docs/setup/android-build.md` |
| Configuration how-to (OAuth, CI, E2E) | `docs/setup/` |
| Frozen history — **not authoritative for anything** | `docs/archive/` |

There is no doc index and no `status.md`. Glob and grep; the routing table above is
already in context.

## Working rules

**Retrieval lanes.** `docs/archive/` is excluded from default search by the repo-root
`.ignore`. It is frozen and describes surfaces that may no longer exist — a document
being there *is* the supersession notice. Never cite it as authority for current
behaviour. For archaeology use `rg --no-ignore` or a direct path. **Tools that bypass
ignore files — `grep`, `find`, `Select-String` — will happily return archive content;
scope them with a path or prefer `rg`.**

**Plans.** Live plans sit in `docs/plans/`, date-prefixed, opening with two plain-text
lines at column 0 — no bold, no emoji:

```
Status: PROPOSAL | ACTIVE | COMPLETE | SUPERSEDED
Last verified: YYYY-MM-DD
```

**The cap on ACTIVE plans is `MAX_ACTIVE_PLANS` in `.githooks/pre-commit`**, which
enforces it. The target is one. The cap is higher only while the plans named in the
hook's comments run side by side; lower it by one as each closes. To open another,
close one, or record why in `DECISIONS.md` and raise `MAX_ACTIVE_PLANS`.
Intent shifts → the old plan flips to SUPERSEDED in the same commit that creates its
replacement. Work ships → it flips to COMPLETE and moves to `docs/archive/`. A
blocker's detail belongs in its GitHub issue; the plan links it and records only the
effect on the milestone.

**Decisions.** When a consequential choice is made, append to `DECISIONS.md` (newest
first) with the constraint that forced it and what was rejected. It is append-only: the
only permitted edits are flipping `Status` to `Superseded` and adding a dated erratum.
The foundational list at its top is the exception: when a decision on it is superseded,
link the replacement there.

**Doc updates.** Significant changes update the owner from the routing table, and only
that owner. Also add a `src/data/changelog.ts` entry — that is a product surface
(release notes rendered in the app), not documentation.

**Review audits.** Write one only when findings were **rejected or disputed**. Otherwise
the PR thread is the record.

**Test where the feature should not fire, not just where it should.** A "done when"
says what the feature does, so tests written from it check only that. The bugs are
usually where new code meets old code. Write those cases first: does it fire from the
other surface, behind an open dialog, on the wrong element, or break after a remount?
Item 43 passed every check with six of these bugs, then passed again with one left
(`DECISIONS.md`, 2026-09-08).

**No agent-name file suffixes** (`-claude`, `-codex`). Date prefixes on dated artifacts
are fine. A doc may name a model where that is information: who builds or reviews a PR,
who raised a finding. No `Author:` header is required (`DECISIONS.md`, 2026-11-27).

## Session economy

Context is the scarce resource. Each rule below costs a sentence and saves tens of
thousands of tokens.

**Batch by area, not by item.** Related items that touch the same area belong in one
session, even several of them: four editor fixes share the cost of reading `Editor.tsx`
once. Start a fresh session, with a short state summary, when the work moves to an
unrelated large area or the context is already long. Holding `Editor.tsx` and
`syncEngine.ts` together is roughly 30k tokens of source before any reasoning happens.

**Never read a large file whole.** `changelog.ts`, `Editor.tsx`, `index.css`,
`syncEngine.ts` and `Editor.test.tsx` each exceed 10k tokens. Grep for the symbol, or
read a line range.

**The syncEngine tests are five files**, split by concern: `syncEngine.state`,
`.queue`, `.conflicts`, `.pull`, `.network`. Module mocks live in
`src/test/syncEngineMocks.ts`, builders and `resetSyncTestState` in
`src/test/syncEngineTestKit.ts` — add a mocked dependency to the first, a builder to the
second, never to the test files. `.network` uses no module mocks: it runs the real supabase
client over a fake `fetch`. Tests about failed requests go there.

**Appending to `src/data/changelog.ts`:** entries are newest-first. Read `head -40`, then
insert the new entry directly after `export const changelog: ChangelogEntry[] = [`. Never
read the file whole.

**Run only the test file you changed** while iterating —
`npx vitest run src/services/<name>.test.ts`. Run `npm run check:changed` once, before
pushing, not after every edit.

**Do not run the whole suite here.** Several sessions share this machine, and CI runs the suite
for each PR. `npm run check` and `npm run test:coverage` are for finding a failure that CI
reports. Local runs use at most four workers; do not raise it (`DECISIONS.md`, 2027-01-01).

**A docs-only change needs `node scripts/sync-agents.mjs --check`, not `npm run check:changed`.**
That is the only gate it can fail. CI agrees: the `full-tests` job skips a push to `main`
that touches only docs or iOS files no test reads (`docs/setup/ci-workflow.md`).

**Playwright is not in `npm run check:changed`, but the suite does run in CI** — the `e2e` job
runs `npm run e2e` on every PR except one that changes only Android files, iOS files,
docs and unit-test files (`scripts/ci-scope.mjs`), so a red spec shows there. Still do not run
`npm run e2e` by default; it is minutes. If you changed a flow it covers, run that spec
alone: `npx playwright test e2e/<name>.spec.ts --project=chromium --reporter=line`.
The authenticated specs need `E2E_TEST_EMAIL`, `E2E_TEST_PASSWORD` and
`E2E_TEST_PASSPHRASE` and skip without them.

**Never poll a subagent or a CI run.** Spawn independent agents in one message, then end
the turn — completion arrives as a notification. Re-checking "is it done yet" replays the
whole context each time. When only an external job remains, stop; do not keep reasoning
beside it.

**Don't delegate what you can do in three tool calls.** An agent costs a spawn, a wait and
a report. Multi-agent review is for changes touching encryption, sync or auth; a single
`/code-review` pass covers the rest.

## Commands

`package.json` is the full list. `npm run check:changed` (typecheck + lint + the tests that
import a file changed since `origin/main`) must pass before pushing anything that touches
`src/`. CI runs the whole suite, the build, the bundle budgets and the coverage thresholds.
A docs-only change runs
the sync check instead — see **Session economy**. `npm run e2e` runs against the dev server and produces
**no service worker** — `npm run e2e:sw` is the only suite that tests service worker
behaviour.

## Git workflow

Not every change needs a PR. Choose the route by area first, then by size
(`DECISIONS.md`, 2026-12-13). These rules pick a route once the user has asked for the
Git action; they do not authorise a commit, push or merge by themselves.

- **Direct to `main`:** docs, copy, CSS, test-only changes, small UI changes, and small
  bug fixes that come with a test that fails before and passes after, outside the PR
  areas below.
- **Direct to `main` after one diff review** by a model that did not write the change:
  medium changes (about 150 to 500 lines) outside the PR areas. iOS screens go this way.
- **Branch and PR:** encryption and key handling, the sync engine and offline store,
  auth and account deletion, sharing, migrations and Edge Functions, the service worker
  and `vite.config.ts`, CI, `vercel.json`, dependency changes, a new surface, the
  contract the web, iOS and Android share (`docs/reference/client-contract.md`, the
  crypto vectors, the note HTML schema), or anything over about 500 lines.

Before any push that touches `src/`, run `npm run check:changed`; a docs-only push runs the sync
check alone. Commit locally as often as needed and push once per finished piece of work:
every push to `main` runs CI, and a web change deploys once CI passes. If CI fails on `main`, fix or
revert it first: nothing deploys until it passes. Check the open PRs before starting, so two
sessions do not build the same thing. A direct change that alters behaviour carries its
`docs/progress.md` and changelog entries in the same commit.

**Review rounds.** Check each finding against the code before acting on it. Another
round is owed only when the last one found something a user could hit in normal use; an
edge case is fixed or filed as an issue, with no new round.

`AGENTS.md` is generated from `CLAUDE.md` — never edit it directly. The pre-commit hook
regenerates and stages it from the staged blob. Arm hooks once with
`git config core.hooksPath .githooks`.

## Architectural invariants

Rules an agent would plausibly "clean up" and thereby break. `DECISIONS.md` holds the
incident history behind them.

**Service worker `registerType` stays `'autoUpdate'`** (`vite.config.ts`). Under
`'prompt'` a new worker parks in `waiting` until the page posts `SKIP_WAITING`, and a
client running stale code cannot post it — so browsers stay pinned to an old precached
shell indefinitely. Registration is explicit in `src/utils/serviceWorkerUpdates.ts`, not
vite-plugin-pwa's injected script, so the path is testable. Keep its `onNeedReload`:
the plugin's default reloads the page the moment a new worker activates, which made
every first visit after a deploy load twice. Only `npm run e2e:sw` can catch a
regression here.

**Migrations are applied by hand.** A client shipped ahead of its migration fails **only
on writes**, silently, while reads keep working — which presents as a sync bug, not a
missing migration. Run `supabase/migrations/verify_migration_state.sql` in the SQL editor
after deploying; every row should read `applied`. `default_user_id_to_auth_uid.sql` is
**required**: clients stopped sending `user_id` on note and tag inserts, so without the
column default every create fails RLS (`42501`) or NOT NULL (`23502`) and blocks in the
sync queue.

**`reconcileNoteTags` runs a full paginated scan on every pull, not just on reconnect.**
`note_tags` has no `updated_at` column, so there is no incremental signal. Realtime is the
only steady-state signal for membership; gating the scan would leave a dropped event
uncorrected until the next reconnect. One membership scan per sync cycle is the accepted
cost. Revisit if `note_tags` gains a timestamp column.

**Server note rows must be encrypted.** `launch_security_hardening.sql` requires encrypted
payload metadata and empty plaintext `title`/`content` columns, and intentionally *fails*
if existing rows violate it. Do not reintroduce plaintext-note compatibility, a repair UI,
or the removed legacy plaintext APIs — lint checks that those service APIs have not
returned. If preflight reports unsafe rows, that is a data incident: fail closed.

**Encrypted reads fail closed — but a locked note is not a plaintext one.** Reads, realtime
upserts, sync pulls, conflict resolution and authenticated imports reject **plaintext**
payloads rather than degrading; one such row fails the whole read. No permissive fallback.
A note whose *ciphertext* will not open is different: it returns `decryptionFailed` with
empty title and content and renders as a locked card (`NoteDecryptionError.reason`). It is
never opened in the editor and never saved over — an empty autosave would destroy
ciphertext another device can still read — and exports omit it and report the count.

**Fonts are self-hosted and never fetched from Google Fonts.** Subsets live in
`src/assets/fonts/`, declared in `src/fonts.css`; `font-src 'self'` only in `vercel.json`.
The service worker precaches them — **no runtime font caching**, and never a
`statuses: [0, 200]` cache, which can pin a browser to fallback fonts permanently.
Upstream licences in `public/licenses/fonts/` must travel with the fonts.

**Server timestamps are authoritative on UPDATE only.** `notes_updated_at_trigger` fires
on UPDATE to defeat client clock skew; INSERT deliberately preserves client-supplied
timestamps so imports keep their original chronology.

**The landing shell in `index.html` is deliberate, not duplication.** It paints the
first screen before the bundle arrives; React replaces it on mount. `public/boot.js` must
run before it, from a file (the CSP allows only same-origin scripts), and must keep
choosing the theme exactly as `useAppTheme` does, and hiding the shell exactly when
`src/appGate.ts` starts the app shell. That gate starts signed-out visitors on public routes in the
public shell, without Supabase; keep Supabase, Dexie and the sync engine out of
`src/shells/PublicShell.tsx`'s imports (the budget check fails the build otherwise). Copy there mirrors
`LandingPage.tsx`, and its rules mirror `.landing-sheet` in `src/index.css`; change both together
(`DECISIONS.md`, 2026-09-10).

**Sync requests go through `ownTable(userId, …)`** (`src/lib/supabase.ts`), never
`supabase.from('notes' | 'tags' | 'note_tags')`. With no session, or when a refresh fails, the
Supabase client sends the anon key, and row level security answers with an empty list and no
error. The sync once took that as an empty library and deleted every synced note. `ownTable`
checks the token of each request. A check at the start of a sync is not enough: the session can
end midway. A pull also reads everything again when the server lists a note or tag missing here
(`lacksServerRows`); keep it, because nothing else repairs such a gap.

**Realtime never queues a write, and never overwrites unsynced work.**
`upsertNoteFromServer` and `deleteNoteFromServer` (`src/services/offlineNotes.ts`) apply
server rows to IndexedDB without queueing a sync, so an echo of the client's own change
cannot loop. An upsert is refused, however new it is, while the note has unsent words or is
in conflict; the push then raises the conflict. Over a waiting pin, fade or restore it applies
when newer. A row older than the version stored here (`lastSyncedAt`) is refused in every
state; an equal time is not older. A delete over unsynced work becomes a conflict. Sync compares the row's
`updated_at` (`Note.serverUpdatedAt`), never the date shown. The `pendingMutations` set in
`syncEngine.ts` is filled but read by no production code — it is not the echo guard.

**The conflict handler is never null while the app is open.** `useSyncEngine` registers it for
each user and drops conflicts that belong to another account. `clearSyncState()` must not
clear it: it runs on every page load, before the session is found, and that once kept the
conflict screen from ever opening on the web.

**A conflict stays stored until the reader settles it.** It lives in the Dexie `conflicts`
table (`src/services/noteConflicts.ts`) and the note keeps `syncStatus: 'conflict'`. A pin,
fade or restore must not clear that mark. "Not now" closes the screen; a sync must not reopen
it. Launch, opening the note and a manual refresh do. `resolveConflict` sends nothing: it
queues the choice, and the push compares again, so a third edit is not overwritten. A pin,
fade or restore stores the whole row it gets back, never the time alone: the row can hold
another device's words, and the time alone hides them from the pull and the push.

## Security invariants

- **RLS on every table**; all note and tag operations are scoped to the authenticated
  user. Public share access goes through the ciphertext-only `fetch_shared_note` RPC —
  **not** a public table SELECT policy.
- **E2EE:** title + content encrypted together as a JSON blob, AES-256-GCM with AAD
  (`noteId:userId`) to prevent note-swapping. The 64-byte key pair `K` (AES half, HMAC
  half) is wrapped by a KEK that Argon2id (`hash-wasm`) derives from the passphrase and
  its own salt, stored as `vault` in the account's `account_vaults` row; accounts not yet migrated derive `K`
  directly from the passphrase (`src/lib/vaultKey.ts`, design in
  `docs/plans/2026-09-07-key-migration-and-rotation-design.md`). A recovery key
  (`src/lib/recoveryKey.ts`) is an optional second wrap of the same `K`, `vault.recoveryWrap`;
  setup requires one only for a passphrase the writer typed (`DECISIONS.md`, 2027-01-01);
  the key itself is never stored, sent or logged, and a recovery-key unlock holds the
  keys back until a new passphrase is saved. **Tags and metadata stay plaintext** — an accepted, documented
  trade (`DECISIONS.md`), not an oversight to fix casually.
- **The vault row** (`src/services/vaultStore.ts`): a failed or empty read is never "not
  set up", because a second setup makes a second key. A write names the `revision` it
  read; when it loses, re-read and decide again, never resend. The localStorage copy
  opens the notes offline, and goes on sign-out or account switch, not on lock. The iPhone
  and Android use the table too (`docs/reference/client-contract.md`, "The vault table").
- **Key storage:** React state plus sessionStorage; optional localStorage via opt-in
  "Remember this browser" (default off). Every restore path — including refresh-time
  sessionStorage — must verify the key-check before unlocking, so a stale key after a
  passphrase change is caught: `vault.keyCheck` on a migrated account,
  `encryption_key_check` otherwise. The blob checksum is FNV-1a for corruption
  detection only; `verifyKeyCheck()` is the security gate. **Fails closed:** if
  localStorage is unavailable, the preference is not enabled.
- **Lock reason changes behaviour:** `auto-lock` preserves localStorage for silent
  re-unlock; `manual` and `sign-out` clear all storage. On iOS and Android, Lock now keeps
  the key behind the fingerprint or face, and sign-out deletes it (`DECISIONS.md`,
  2026-12-15).
- **Re-auth for deletion:** email/password users verify by password; Google/GitHub users
  need a server-checked email OTP. Typed-email confirmation is not proof.
- **Share as Letter:** per-share random AES-256-GCM key lives in the URL fragment (`#k=…`),
  so it never reaches the server. Max 30-day TTL, capped in the database.
- **Sanitization** (`src/utils/sanitize.ts`): `sanitizeHtml` strips arbitrary classes and
  unsafe inline styles and adds `rel="noopener noreferrer"` to external links. Note titles
  are plain text: stored as typed (trimmed, length-checked), rendered as text or escaped
  once, never run through DOMPurify, which returns HTML and corrupted them
  (`DECISIONS.md`, 2026-12-11). Imported HTML blocks are sanitized before use.
- **Import limits:** 10MB file, 1000 notes, strict schema validation. Tag names 1–20
  chars, enforced client- and server-side.
- **Passwords:** account minimum 8 characters; E2EE passphrases minimum 12 plus a strength
  policy, enforced in both the UI and `EncryptionContext`.
- **Sentry:** a breadcrumb scrubber strips encrypted fields before send. Auth errors are
  mapped to user-friendly text to avoid information disclosure.
- **Never hardcode colours** — use the theme tokens (`DESIGN.md`).

## Sync engine

Offline-first: IndexedDB (Dexie) → sync queue → Supabase, every payload encrypted. The
mechanics live in `src/services/syncEngine.ts`. Five things not to change:

- **noteTag entries force batch barriers** in `buildQueueBatches()` — removing the barrier
  reorders tag writes against the notes they depend on.
- Note writes use `.maybeSingle()`: a zero-row update rebuilds the row from the local
  encrypted record rather than blocking on `PGRST116`. A note in conflict is not rebuilt:
  another device deleted it, and the reader decides.
- Stale entries (over 24h, 3+ retries, non-create) auto-block, so repeated failures stay
  recoverable instead of stuck in permanent "pending".
- Conflict previews decrypt both versions in memory and save the unchosen content as a
  separate copy *before* resolving.
- Startup hydration uses local metadata and merge behaviour so recovery paths cannot clear
  queued local work. The app waits 10 seconds for it; a slower one ends beside syncs and
  edits, so `hydrateFromServer` merges by a pull's rules, under the sync lock, and writes
  nothing after a sign-out or a user change.

**Persistent storage:** an unsynced note lives only in IndexedDB, which browsers may clear
under disk pressure. `useStoragePersistence` requests `navigator.storage.persist()` on
launch and on `appinstalled`. A browser without the API is not
flagged; an API that *throws* counts as denied, because only a grant makes storage safe.

## Area notes

**Editor** — content is Tiptap `getHTML()`, encrypted before storage. Focus mode fades
descendants through a parent class, not per-element state. A failed save keeps the draft
on screen with Retry and Copy; **never** discard words to reach a clean state. "Synced"
requires a server-confirmed content hash — do not show it optimistically. The manuscript
glow is positioned by a ref-based `requestAnimationFrame` scroll handler — zero
re-renders; keep it that way. Layout and timings: `docs/ui-layout.md`.

**Library** — search parses the query into metadata filters and a free-text remainder;
`src/utils/searchQuery.ts` owns the grammar, `docs/ui-layout.md` lists the operators.
Free text uses a component-owned MiniSearch index, reconciled synchronously on create,
edit, delete and lock — an index that lags the library returns notes it no longer holds.
**The plaintext index is in memory only and is never persisted or exported** — a
persisted encrypted index is roadmap item 142, not an optimisation to add in passing.
Progressive rendering suspends during search so all matches render at once; chapters
force-expand. Search-empty ("No matching notes") is deliberately distinct from
library-empty ("Your notes await").

**Lazy chunks** — mid-session service worker activation can invalidate lazy chunk URLs.
`lazyWithRetry` plus the `unhandledrejection` handler in `main.tsx` recover with one
cooldown-guarded reload.

## Environment

```
VITE_SUPABASE_URL=https://xxx.supabase.co
VITE_SUPABASE_ANON_KEY=xxx
VITE_SENTRY_DSN=...        # optional — leave empty to disable
```

Deployed on Vercel from `main` by `.github/workflows/deploy-web.yml`, which runs after CI
passes and deploys only when a web file changed since the last deploy. `vercel.json` holds the rewrites for
`/s/*` share routes, app-wide security headers, and no-store cache headers on shared note
pages. When deploying to a new domain, update Supabase → Authentication → URL
Configuration (Site URL and Redirect URLs) or OAuth will break.

## Writing style

Write in plain, direct language. Lead with what happened and what I need to do. No
literary phrasing, no build-up, no flourishes. Keep sentences short.

This applies to everything you write: chat replies, docs, code comments, commit messages,
and PR descriptions.
