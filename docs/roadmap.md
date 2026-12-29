# Roadmap

What is deferred, and what is refused. Nothing here is approved work.

**Entries are candidates, not commitments.** Approval happens by moving an item
into the `Status: ACTIVE` plan in `docs/plans/` — not by appearing in this table.
An item can sit here indefinitely without that meaning anything is owed.

Shipped work is **not** listed here; `docs/progress.md` owns history and
`src/data/changelog.ts` is the user-facing release surface. Reasoning behind
architectural choices belongs in `DECISIONS.md`. Permanent non-goals — the things
refused on principle rather than on current fit — belong to `PRODUCT.md`.

**Update trigger:** an outcome is deferred, or refused.

## How to read it

Items carry the numbers used by the engineering ledger, so commit messages, PR
titles and issue cross-references keep resolving. A number is an identifier, not a
priority: **lower is not sooner** once an item is here.

- **Effort** is an order of magnitude — `days` (under a week), `weeks` (one to
  three), `a month or more` — not an estimate.
- **Needs** names items that must land first. An item with unmet needs cannot be
  promoted.
- **Done when** is the acceptance test the item ships with: the observable behaviour,
  then the evidence that proves it. It travels with the item into the ACTIVE plan.
- Items marked `—` came from the product roadmap and never had a ledger number.

To start work on an item, move it into the ACTIVE plan and delete it from here.

---

## Deferred work

### Keys and privacy

Items 25 and 103 are designed in
`docs/plans/2026-09-07-key-migration-and-rotation-design.md` (item 23), alongside
items 24 and 26, which moved to the launch plan on 2026-11-07. The design names the
flow each key change belongs to and carries the test list each item must satisfy;
the "done when" below is the summary, that document is the detail.

Item 136, moving the vault into its own table, is in progress under
`docs/plans/2026-12-21-vault-table-design.md`. Items 25 and 103 wait for its last step,
migration B.

| # | Item | Effort | Needs | Done when |
|---|------|--------|-------|-----------|
| 25 | Passphrase change by re-wrapping `K` | days | Needs #24, **#136** | The new wrap is written and confirmed by the server before the old wrap is invalidated; the key-check version bumps; every other device requires re-unlock on next use; a concurrent change from a second device fails cleanly with a re-prompt · two-device integration test; offline attempt is queued and reported as pending, never as complete |
| 47 | Private capture: POST `share_target` with `multipart/form-data` intercepted by the service worker; content stored locally in IndexedDB and encrypted immediately when the vault is unlocked; when locked, held locally in a "waiting for unlock" state and encrypted on unlock; never sent to any server unencrypted; failure and fallback paths defined | weeks | Needs #28, service-worker test harness | A share from another app creates a note without any network request carrying the text, with the vault locked or unlocked · service-worker E2E asserting the request log; locked-vault case covered |
| 101 | Encrypt tag names (and future collection and attachment names) with AAD `tagId:userId`; append-only migration | weeks | Needs #24, #36 | The server holds no plaintext tag names; filtering and autocomplete still work offline · migration test and a database assertion |
| 102 | Key exposure at rest, stated honestly: on the web the unlocked key is held in a dedicated Worker so page scripts cannot read it directly (execution isolation, which limits but does not remove XSS reach); persistent protection comes only from a platform keystore (native, #106) or a passkey-wrapped blob (#135); "Remember this browser" copy states the device and XSS exposure plainly | weeks |  | Raw key bytes are no longer readable from `localStorage` or page scope; the setting's copy passes review · unit test on the Worker boundary |
| 103 | Compromise rotation: generate a new `K`, re-encrypt every note and attachment under it with sync paused, re-wrap, then resume; distinct from the #25 passphrase change | weeks | Needs #23, #24, **#136** | After rotation no ciphertext on the server decrypts under the old key; an old device is forced to re-unlock and re-pull · integration test |
| 185 | iPhone and Android: make or replace a recovery key after setup. Only the web can today | days | After version 1 of each app | A key made on a phone opens the vault on the web, and the old one no longer does · vectors both ways |
| 104 | Independent security review covering encryption, migrations, auth, deletion, sharing, recovery, and delivery chain; before broad public assurances | external review | Needs #24, #101 | Report received; every finding triaged into this ledger · report in `docs/reviews/` |
| 135 | Passkey unlock on the web via WebAuthn PRF | weeks | Start when #24 shipped; PRF support in the cohort's browsers measured | A passkey unlocks the vault without the passphrase; the passphrase still works · E2E in Chrome and Safari |

### Account deletion

| # | Item | Effort | Needs | Done when |
|---|------|--------|-------|-----------|
| — | Emails when a deletion is requested, about to happen, and finished | days | Transactional email sender | Requesting deletion sends a notice with the release date, a reminder goes out before release, and a confirmation email is sent once deleted · integration test |
| — | On web, notes cannot be opened or exported during the 14 days without cancelling | days |  | `WelcomeBackPrompt` can be dismissed to a persistent banner so the reader can read and export notes while the request stays active · component test and E2E |
| — | On web, Settings does not show or cancel a pending deletion | days |  | Settings displays the pending release date and a Stay / cancel action matching iPhone and Android · component test |
| — | Browsers on other devices keep local notes, and the key if "Remember this browser" was chosen, after the account is deleted | days |  | Session-rejection or token-refresh failure for a deleted account clears local IndexedDB notes and stored browser key material · unit test |
| — | Used and expired confirmation codes in `sensitive_action_confirmations` are never cleared | days |  | A scheduled job purges consumed and expired confirmation rows without touching active ones · Postgres test |
| — | `confirm-sensitive-action` accepts requests from any origin (`Access-Control-Allow-Origin: '*'`; low risk with bearer-token auth) | days |  | Allowed app origins receive their origin header and disallowed origins are not echoed · Edge Function test |
| — | No limit of our own on wrong password tries when confirming deletion | days |  | Repeated wrong password confirmations lock out per account instead of relying only on Supabase's shared egress-IP rate limit · Edge Function test |
| — | Each deletion confirmation leaves an unused sign-in session behind | days |  | Password and OTP confirmation in `confirm-sensitive-action` signs out or avoids minting a lingering refresh token · Edge Function test |
| — | The `released` request status (and `released_at`) is never used because rows cascade away when the auth user is deleted | days |  | Schema, constraints, client types, and docs agree on the live statuses without dead states · migration and typecheck |

### Sync

| # | Item | Effort | Needs | Done when |
|---|------|--------|-------|-----------|
| 35 | Server write contract: an RPC `update_note_checked(note_id, expected_hash, expected_updated_at, client_mutation_id, payload)` that returns one of `updated`, `stale` (with the current server row), `missing`, `forbidden`; `client_mutation_id` stored so a replay after a lost response returns the original result; `stale` raises a conflict with both versions preserved; `missing` alone may trigger the local rebuild path; `forbidden` blocks with its reason. Also covers the conflict-resolution direct writes in `useSyncEngine.ts`, which still filter on id alone after item 159 (shipped 2026-11-08 as a client-side filter on the queued update): a third device's write that lands while the conflict screen is open can still be replaced | days | Needs #36 | two clients writing the same note produce a conflict, never a silent overwrite; a replayed mutation is a no-op; a stale write is never mistaken for a missing row · integration tests for all four outcomes and for replay |
| 69 | Deletion policy, decided before anything purges: a queued update for a note hard-deleted or purged elsewhere becomes a conflict ("this note was released on another device: restore or discard"), never a silent reinsertion; a permanently failing `create` expires into a blocked state the user can export or discard | days | Needs #35 | the reinsertion path only runs for the `missing` outcome on notes with no server tombstone · integration test with a tombstoned note |
| 70 | Tombstones for notes and tags written by trigger and pulled by cursor; end the two full-table sweeps | weeks | Needs #36 | Sync makes no `select id` sweep; a note deleted on device A disappears on device B via the tombstone · integration test and query log assertion |
| 75 | Server-side `pg_cron` purge for faded notes instead of client-load purge | days | Needs #69, #70 | A purged note leaves a tombstone; a device with a queued update for it gets the #69 conflict, not a resurrection · integration test |
| 143 | Delta uploads instead of the full blob per autosave | weeks | Start when #118 shipped and #80 shows autosave payloads above 100 KB in normal use | A one-word edit to a 200 KB note uploads under 5 KB · network assertion |
| 144 | Evaluate Yjs or Automerge for note bodies | a month or more | Start when #143 shipped and conflicts exceed one per user-week in the cohort | Written evaluation with a prototype and a decision · doc |
| — | Web: page server reads by key, not by offset. `fetchAllPaginated` (`src/lib/supabase.ts`) and `fetchNoteTagRows` use `.range()`, so in an account past 1,000 rows a change on another device during the read can slip through: a hard delete shifts a surviving row out of the listing, and a note edited after its page was read can stay on the older copy. The first download, the full pull and the membership scans all use them. iOS already pages by key (`NotePullServer.swift`), for this reason. Found by reading the code on 2026-12-21, not reproduced | days |  | A row deleted, or a note edited, between two pages leaves no surviving note missing or out of date · unit test with a fake server that changes between pages |

### Saving

| # | Item | Effort | Needs | Done when |
|---|------|--------|-------|-----------|
| 58 | Revision id on every save; the UI acknowledges a specific revision; the #35 RPC carries it | days | Needs #35 | "Synced" names the revision the server confirmed · unit test on the state machine |
| 59 | Bounded local encrypted revision history per note (last 20 snapshots or 7 days), preview, restore, save-as-copy; snapshot before conflict resolution | weeks | Needs #58 | A replaced paragraph is recoverable from the history panel; restoring creates a new revision rather than rewriting history · E2E |
| 118 | Revision history synced so recovery survives a lost device; retention and deletion defined | weeks | Needs #59, #38 | A revision made on a lost device restores on a new one; deleted notes purge their revisions with #75 · integration test |
| 119 | Remove `savePhaseTimeoutRef` dead code; stop listener churn in the visibility effect | days |  | Listeners attach once per mount · unit test counting listeners |

### Editor

| # | Item | Effort | Needs | Done when |
|---|------|--------|-------|-----------|
| 31 | Structured document format: ProseMirror JSON is the canonical stored form with a `docVersion` inside the encrypted payload; a schema validator (node and mark allow-list checked with the editor schema, not DOMPurify) rejects unknown or malformed nodes on read and write; HTML is derived from JSON for cards, exports, and letters and still passes `sanitizeHtml`; older clients that meet a newer `docVersion` open the note read-only with an "update Yidhan to edit" notice | weeks | Needs #36 | A note with a new node type renders in a newer client, opens read-only in an older client, and exports to clean HTML and Markdown; a malformed JSON payload is rejected without crashing · unit tests for validator, degradation, and export |
| 34 | Images in the editor: paste, drop, slash command; 5 MB cap, 2048 px downscale, WebP; blob URLs at render | a month or more | Needs #32 | A photo pasted offline syncs and renders on another device; a 20 MB photo is downscaled below the cap · E2E |
| 97 | Heading outline for long notes, hover-revealed on desktop | weeks |  | The outline follows scroll and clicking a heading scrolls to it · E2E |
| 113 | Code block language and highlighting via lowlight | days | Needs #31 | Language picker in the block; highlighting survives export · unit test |
| 114 | Undo history isolated per note (`setContent` with history cleared, `emitUpdate: false`) | days |  | Undo after switching notes cannot alter the previous note · unit test |
| 115 | Untouched new note fades silently on leave | days |  | Leaving a blank new note leaves no card behind · E2E |
| 117 | Overflow menu: touch and scroll close, `menuitem` roles, arrow keys | days |  | Axe clean; arrow keys move focus · component test |
| 127 | Simple tables (Tiptap Table, no formulas, no sorting) | weeks | Start when #31 shipped and the cohort asks for tables | A three-column table round-trips through export and a letter · E2E |
| 128 | Heading folding | weeks | Start when #97 shipped and long notes over 3,000 words exceed 10 % of the cohort's notes | Folded state persists per note · E2E |
| 129 | Footnotes | weeks | Start when #31 shipped and cohort demand | Footnotes export to Markdown and print correctly · unit test |
| 130 | Replace triple-tap focus mode with a gesture that does not fight the OS | days | Start when Real-device testing (#81) records a conflict | No accidental focus-mode toggles in a 10-minute device session · device test |
| — | Typewriter mode: keep the current line vertically centred, smooth scroll while typing | weeks |  |

### Library

| # | Item | Effort | Needs | Done when |
|---|------|--------|-------|-----------|
| 92 | Note links: `[[` opens the switcher and inserts `/n/<id>`; titles resolve client-side; "Mentioned in" list at the bottom | weeks | Needs #28, #42, #31 | Renaming a note updates every link's text; the linked note lists the mention · E2E |
| 93 | Tag quality of life: search in selector, rename preserves assignments, Tags page with counts, `#tag` autocomplete in the editor | days |  | Typing `#jour` and Enter assigns "journal" without leaving the editor · E2E |
| — | Keyboard tag assignment from a selected library card | days | Needs item 93's note tag picker | `t` opens the existing per-note picker without adding a second card control · E2E |
| 94 | Templates (notes tagged `template`) and a "Today" daily page in the palette | days | Needs #42 | "Today" opens today's note or creates it once · E2E |
| 95 | Saved searches in the palette | days | Needs #42, #50 | A saved search reopens with its operators and result set · E2E |
| 98 | Multi-select and bulk actions in list view only: tag, pin, fade, export | weeks | List view (#30) was built 2026-12-12 | Shift-click ranges; bulk fade is undoable in one step · E2E |
| 99 | Virtualize the list view once measured at 2,000 notes | weeks | List view (#30) was built 2026-12-12 without a timed 2,000-note run | 10k-note fixture scrolls at 60 fps with search open · #80 fixture |
| 139 | "Set aside" true archive action | days | Start when the cohort asks for an archive (#30 was built 2026-12-12) | Set-aside notes leave the chapters and return on request · E2E |
| 140 | Lightweight named collections | weeks | Start when #95 shipped and the cohort still asks for collections | A collection is a saved query with a name, not a container; deleting it deletes no notes · E2E |
| 161 | Return to a thought: from an older note, "Add a reflection" creates a dated companion note linked to the original and leaves the original untouched; "Related" lists similar notes on request from the in-memory search index. No server, no notification, no streak | weeks | Needs #28 for the link; start when the cohort (#87) is observed revisiting old notes | A reflection sits under its source note and in its own chapter; the source is byte-identical after; related notes come from the device only · E2E and a unit test that nothing leaves the client |

### Search

| # | Item | Effort | Needs | Done when |
|---|------|--------|-------|-----------|
| 100 | Search results honour progressive rendering and virtualization instead of rendering every match at once | days | Needs #99 | 10k matching notes render in under 200 ms · #80 fixture |
| 142 | Persisted encrypted search index | weeks | Start when #80 shows load-time indexing above 500 ms at the cohort's library size | Cold start with 10k notes reaches a searchable state under 1 s · #80 |

### Navigation

| # | Item | Effort | Needs | Done when |
|---|------|--------|-------|-----------|
| 42 | Quick switcher and command palette: `Cmd+K` focuses it in the library, `Cmd+P` opens it anywhere, `>` lists actions, arrow keys and Enter | weeks | Needs #28 | Any note reachable in three keystrokes from anywhere · E2E |
| 96 | Append-to-existing-note capture (append to today's page from the share target) | days | Needs #47, #94 | Shared text lands at the end of today's page, encrypted · service-worker E2E |
| 145 | Browser clipper with encrypted staging | a month or more | Start when #47 shipped and cohort demand | A clipped page becomes an encrypted note without plaintext leaving the browser · extension test |

### Import and export

| # | Item | Effort | Needs | Done when |
|---|------|--------|-------|-----------|
| 76 | Per-note Markdown export in a real zip with front matter | days | Needs #78 | Obsidian opens the folder with titles, tags, and dates intact · fixture comparison |
| 77 | Timestamps, tag colours, and pinned state preserved on every import path | days |  | Round-trip equality on all three fields · property test |
| 78 | Real Markdown parser and serializer with fixtures, replacing the regex chain | weeks |  | Fixture suite of at least 40 documents passes; #17 property test still passes · CI |
| 89 | Importers: Markdown folders and zips, Bear and TextBundle, Notion export, Apple Notes export workflows, Obsidian folders with `[[links]]` mapped to #92 | weeks | Needs #78 | Each importer is a pure function with at least five real-world fixtures; counts match the source · unit tests |
| 90 | Import preview before, counts and reconciliation after, unsupported formatting explained | days | Needs #89 | The preview lists what will and will not carry over; the summary matches the created notes · E2E |
| 162 | Make a book: select notes or a date range, arrange them, and print a clean anthology with a contents page, entirely on the device | weeks | Print styles for one note exist (2026-12-12) | A twelve-note selection prints with a contents page, one note per section and no UI chrome · print snapshot |
| 133 | Evernote `.enex` importer with attachments | weeks | Start when #34 shipped | An `.enex` with images imports with counts matching · fixture test |
| 134 | DOCX export | weeks | Start when #78 shipped and cohort demand | A note exports to a `.docx` that opens in Word with headings and lists intact · fixture comparison |

### Sharing

| # | Item | Effort | Needs | Done when |
|---|------|--------|-------|-----------|
| 122 | Optional passphrase on a letter (second wrap of the share key) | days |  | The link alone shows a passphrase prompt; the wrong phrase reveals nothing · E2E |
| 123 | "Refresh this letter" re-encrypts under the existing token; opt-in live letters | days |  | The link stays valid after refresh and shows the new text · E2E |
| 141 | Public Garden as static pre-rendered pages | a month or more | Start when #28 and #34 shipped, and at least a quarter of the cohort asks to publish | A published note is readable with JavaScript disabled and unpublishes within a minute · E2E |
| 163 | Share just this passage: select paragraphs, preview exactly what the recipient will see, and create an expiring encrypted letter holding only that excerpt | days | Needs #122 | The letter contains only the selected paragraphs; the source note is unchanged · E2E |

### Pictures and files

| # | Item | Effort | Needs | Done when |
|---|------|--------|-------|-----------|
| 32 | Attachment model: per-attachment key inside the note payload; Supabase Storage under `attachments/<userId>/<id>` with path RLS; Dexie blob table; sanitizer allows `img[data-attachment-id]` only and never an external `src` | weeks | Needs #31, #24 | An image uploaded from device A renders on device B, including offline after sync; the server holds only ciphertext; a note payload referencing an external `src` is rejected · integration tests and a storage-bucket assertion |
| 33 | Encrypted originals, filenames, thumbnails, and manifests; resumable upload; offline availability; quota handling; orphan cleanup; included in export and backup | weeks | Needs #32 | A 5 MB upload interrupted at 50 % resumes and completes; deleting the last referencing note removes the blob within a day; the account quota is shown and enforced · integration tests |
| 88 | Letters carry attachments; Markdown zip includes an `attachments/` folder; encrypted backup includes them | days | Needs #34, #38 | A shared letter shows its images; a restored backup restores them · E2E |
| 131 | PDFs as attachments | weeks | Start when #34 shipped | A PDF attached offline syncs and opens on another device · E2E |
| 132 | Local OCR for images and PDFs | a month or more | Start when #131 shipped and search for image text is requested by the cohort | Text in an attached image is searchable without leaving the device · unit test with a fixture image |
| 180 | A sketch block: draw with a finger or a stylus inside a note. Strokes (points, pressure, colour, width) are stored in our own format as an encrypted attachment, with a rendered image beside them for the reader, letters and exports. Pointer Events on a canvas on the web and Android; PencilKit or a touch canvas on iOS, converting to the shared format. A new block in the note HTML, so the contract the web and iOS share changes. One block in a note, not a handwriting-first canvas; handwriting is not searchable | a month or more | Start when #34 shipped and the cohort asks for drawing | A sketch drawn on the web opens and can be edited on the iPhone, and the other way round; the server holds only ciphertext; a letter and a Markdown export show the image · E2E, corpus cases and a storage-bucket assertion |

### Phone

| # | Item | Effort | Needs | Done when |
|---|------|--------|-------|-----------|
| 107 | Touch targets under 44 px on narrow layouts fixed; metadata and navigation legibility on phones | days |  | Axe target-size rule passes at 390 px · axe |
| 175 | Web: an encrypted backup over 10 MiB cannot be restored. The import screen refuses any file over 10 MiB before it checks for a backup, though the backup reader allows 50 MiB. Since 2026-12-25 the web splits what it writes, so this is only for files made before; those with over 1,000 notes are refused too | days | None | A 20 MiB `.yidhan` backup restores; a 20 MiB JSON export is still refused · unit test on the import size check |
| 137 | Home-screen widget (quick capture, today's page), share extension, Siri Shortcuts | a month or more | Start when #105 in the App Store | A widget tap opens a new note in under 1 s; the share extension creates an encrypted note · device test |
| 138 | Landscape and iPad: max line length, sidebar at the iPad breakpoint | weeks | Start when #105 in the App Store | Lines are 60 to 75 characters on iPad landscape · visual regression |

### Design

| # | Item | Effort | Needs | Done when |
|---|------|--------|-------|-----------|
| 66 | Edge states designed: locked note, offline editor, failed sync, expired letter, on-this-device-only | days |  | Each state has a screen and a Storybook-style fixture · visual regression |
| 68 | Screen-reader verification: editor labelling, status announcements, focus order, modal behaviour | days |  | Checklist passed with VoiceOver and NVDA; the save status is announced · checklist in repo |
| 108 | Card-to-manuscript view transition and its reverse, progressive enhancement | weeks | Needs #28 | Works in Chrome and Safari; instant elsewhere; respects reduced motion · visual check per browser |
| 110 | In-product hints: one per first three notes; empty search suggests an operator; no tour | days |  | Hints dismiss forever and never reappear after sign-in elsewhere · E2E |
| 124 | Task tests for long titles, dense tags, RTL, Tamil and CJK input, zoom, real virtual keyboards | days |  | Each fixture renders without clipping or overlap · visual regression |
| — | App icon and OG image as shippable branding assets | days |  |
| 176 | Decide the remaining trial from the design review (#327): the bare marigold bookmark for pinned notes. It is `Active (trial)` in `DECISIONS.md`, 2026-12-12. The landing half ended with the new landing page (2026-12-17) | days | Owner decision | The entry is flipped to kept or reverted. If the bare pin is kept, its 2.11:1 contrast on the light card is accepted in writing or fixed · `DECISIONS.md` |
| 179 | Landing page wording, rewritten by the owner in their own words. The layout stays; the headline needs two short sentences, one over each half of the sheet. Every line on the page is open, and so are the link preview text, the manifest description and the share image, which still shows the headline from before 2026-12-17 | days | Owner writes the copy | The owner's text is live on the page, in the `index.html` shell and in the link previews, and the share image is regenerated to match (`scripts/brand/flatten.py`, then `npm run og:generate`) · `LandingPage.test.tsx` |
| 181 | Revisit the logo's leaf against the note card's shape. Same corner pattern, different proportions: the logo's big corners are half its width, the card's about 8%. The logo stays. Open: equal small corners on the card (3px and 3px), and the true leaf shape on brand surfaces such as the landing sheet and an empty state. Measurements and both opinions are in `docs/plans/2026-12-20-logo-and-card-shape-proposal.md` | days | Owner decision | The owner has picked from mocks in both themes; the choice is in `DECISIONS.md`, and any radius change lands in the web token, the `index.html` shell and the iOS card together · `DECISIONS.md` |

### Onboarding

| # | Item | Effort | Needs | Done when |
|---|------|--------|-------|-----------|
| — | Additional OAuth providers, Apple Sign-In first | days |  |

### Speed and code

| # | Item | Effort | Needs | Done when |
|---|------|--------|-------|-----------|
| 62 | Input-path work: stop lifting `getHTML()` into `Editor` state on every keystroke; stop re-attaching visibility listeners per character; measure KDF and library decryption | weeks |  | Typing p95 under 100 ms on the long-note fixture · #80 |
| 120 | Retire react-doctor suppressions progressively. `TimeRibbon` no longer touches a ref while rendering (2026-12-04); `ChapterSection` sets state while rendering in the guarded previous-value form React documents, and removing it would change when a collapsed chapter reopens | days |  | Suppressions under 5 with no behaviour change · lint |
| 121 | Migration ordering and drift verification automated in CI against a staging database, plus the release-time check against production from #36 | weeks | Needs #36 | CI fails when the app is ahead of the staging schema; the release PR records the production check · CI |

### Testing

| # | Item | Effort | Needs | Done when |
|---|------|--------|-------|-----------|
| 79 | Journeys, first half: continuous typing, interrupt, reload, recover; two tabs with one offline; network flaps, expired auth, rejected writes, quota pressure, denied persistence, blocked mutations | weeks | Needs #37 | Each scenario asserts the acknowledged revision survives and the UI shows the true state; none is skipped in CI · CI log |
| 80 | Acceptance targets measured nightly on a defined device and dataset: warm launch to editable p95 under 1 s; typing p95 under 100 ms; search p95 under 200 ms at 10k notes; cross-device visibility p95 under 5 s; zero lost acknowledged edits in fault injection; backup restores in a fresh profile | weeks | Needs #37 | The nightly job fails when any target regresses and publishes the numbers in its summary · CI |
| 82 | Editor fixture tests: selection preserved, native undo, IME composition, paste fidelity, mobile keyboard | days |  | Each fixture asserts the document after the interaction · unit tests |
| 125 | Journeys, second half: PWA upgrade with dirty work and lazy chunks; import, export, restore with nested formatting, Unicode, attachments, links; lock, sign out, rotate, recover, older offline device; account deletion gates | weeks | Needs #79, #24, #103 | Each scenario asserts the acknowledged revision survives and the resulting state is the documented one; none is skipped · CI |
| 177 | Check the design review work (#327) where it was not checked: a real iPhone and Android phone, Safari and Firefox. Cover the five-line preview clamp, the list view, the caret in the body with the keyboard open, the editor header at 320 px signed in, and focus return to a card | days |  | Each one is seen working or has an issue filed · a dated note in `docs/progress.md` |

### Process

| # | Item | Effort | Needs | Done when |
|---|------|--------|-------|-----------|
| 126 | Test willingness to pay before promising unlimited attachments and backups; model storage, transfer, retention, support, and review costs; Bloom tier | days | Needs #87 | Pricing decision and cost model recorded · doc |
| 146 | Re-validate Quiet Intelligence against the privacy and writing goals; keep publishing, collaboration, databases, graph view, and cloud AI deferred until demand is observed. Feature names (Daily Whisper, The Unsaid and the rest) must also pass the `DESIGN.md` Voice rules: no metaphor, no mood words | days | Start when #87 findings available | Decision recorded per idea · doc |
| 147 | Keep `docs/prd.md`, `docs/roadmap.md`, and `src/data/roadmap.ts` in step with each shipped phase; mark ledger items done with their PR | days | Start when every phase exit | Docs match shipped behaviour · review at phase exit |
| — | Privacy-respecting usage insights for the writer, computed client-side | weeks |  |
| — | Quiet Intelligence suite (Daily Whisper, Weekly Digest, Resonance Threads, Seasonal Echo, Quiet Questions, The Convergence, Gentle Grounding, The Unsaid) — each must clear the client-side-only bar in PRODUCT.md before it becomes a candidate | a month or more | Needs #146 |
| — | Subscription system: paid tier, payments, feature gating | weeks | Needs #126 |
| 158 | Backend cost review: evaluate PocketBase and self-hosted Supabase against the solo-maintenance constraint in `PRODUCT.md`; the Postgres core, RLS and the fail-closed plaintext constraint are the parts to keep, auth and realtime the parts to compare | days | Start when the Supabase bill passes $50 a month, or when the first real usage numbers exist | Decision recorded with the measured bill and usage · doc, and a `DECISIONS.md` entry |

---

## Won't Do

Refused, with reasons, so they stop resurfacing. The **permanent** non-goals —
the ones refused on principle rather than on current fit — are owned by
`PRODUCT.md`; this table is the working list and repeats a few of them for
convenience.

A recovery key exists. Server-side account recovery is refused, not forgotten.

| Feature | Why not |
|---------|---------|
| Databases | That's Notion's game |
| Graph view | That's Obsidian's game |
| Real-time collaboration | That's Notion/Craft's game. Single-user only is a design choice |
| Folders / hierarchy | Contradicts temporal chapters philosophy |
| Push notifications | Contradicts calm technology philosophy |
| Gamification | Contradicts calm technology philosophy |
| Floating selection toolbar | Feels out of place with Yidhan's calm, static aesthetic — works for Notion/Medium but not for a quiet journal |
| Bundled dictionary or network spellcheck and grammar | Note text would leave the device or need a large download. The browser's own on-device spellcheck covers it (item 112) |

---

## Open GitHub issues

The issue tracker is authoritative for open work. Tracked here for orientation
only, as of 2026-12-27: #207 (two-account RLS test, a launch gate), #210 (closes with
item 153), #211 (editor and sync polish), #249 (the P3 review debt deferred from the
spring reviews, #29 included), #272 (test the redesign on Android, iOS and Safari), #301
(held-save follow-ups), #470 (a key save that loses its connection can report that
nothing changed) and #471 (copy says nothing when the browser refuses the clipboard).
Issues that duplicated roadmap items were closed with a pointer
to the item.
