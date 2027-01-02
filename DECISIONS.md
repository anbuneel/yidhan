# Decisions

Append-only, newest first. Why the codebase became what it is.

The historical core is immutable. Only two edits are allowed: flipping `Status`
to `Superseded` with a pointer to the replacement, and adding a dated erratum
(`**Erratum YYYY-MM-DD:** …`). Never rewrite the original reasoning — a decision
that turned out wrong is more useful with its reasoning intact than deleted.

This file carries **no live state**. No open-issue gates, no "do not change until
X", no `file:line` references offered as current guidance. Those rot, and an
immutable file containing them becomes confidently wrong. Current rules live in
`CLAUDE.md`.

Entries dated on or before 2026-03-22 are reconstructed from the plan documents
that recorded them: the working clone's git history is shallow and bottoms out at
that date, so commit evidence for older decisions is not available here. Their
reasoning is sourced from the plans now in `docs/archive/`, not invented.

## Foundational decisions

The choices everything else rests on. Read these before reopening one. Each line only points to
its entry, which has the reasoning. Keep it to 15: when one is superseded, link its replacement.

### Product

- [Yidhan is for general writing, by anyone who wants it kept private](#2026-12-19--yidhan-is-for-general-writing-and-note-taking-not-one-kind-of-writer) (2026-12-19)

### Privacy and trust

- [The server accepts only encrypted notes, with no plaintext path](#2026-06-21--server-note-rows-must-be-encrypted-no-plaintext-compatibility-path) (2026-06-21)
- [Tag names stay readable to the server; note titles and content do not](#2026-02-21--tags-stay-plaintext-while-note-title-and-content-are-encrypted) (2026-02-21)
- [The sign-in password and the encryption passphrase are two separate secrets](#2026-11-26--sign-in-uses-a-password-encryption-uses-a-separate-passphrase) (2026-11-26)
- [A new account saves one secret, and nothing is written until it is checked](#2027-01-01--a-new-account-saves-one-secret-the-recovery-key-is-optional-with-the-suggested-passphrase) (2027-01-01)
- [Error reports carry no session recording](#2026-11-27--session-replay-is-removed) (2026-11-27)
- [Account deletion runs on the server, after a 14-day grace period](#2026-07-14--account-deletion-is-server-owned-with-a-14-day-grace-period) (2026-07-14)

### Never losing words

- [A conflict stays until the reader settles it](#2026-12-25--a-conflict-is-kept-until-the-reader-settles-it) (2026-12-25)
- [An edit from another device never replaces unsent words](#2026-12-25--a-live-edit-never-replaces-unsent-words-and-a-conflict-needs-unseen-words) (2026-12-25)
- [A sync request goes out only as the user whose notes it touches](#2026-12-28--a-sync-request-goes-out-only-as-the-user-whose-notes-it-touches) (2026-12-28)

### Platforms

- [The iPhone app is native SwiftUI, at the cost of a second client](#2026-12-11--the-ios-app-is-native-swiftui-not-a-capacitor-wrapper) (2026-12-11)
- [The Android app is native Kotlin, at the cost of a third](#2026-12-25--the-android-app-is-native-kotlin-the-capacitor-wrapper-is-retired) (2026-12-25)
- [An old app version is told to update, and never loses access to its notes](#2026-12-27--cross-platform-guardrails-minimum-version-policy-and-native-v1-release-defaults) (2026-12-27)

### Running the project

- [Each fact has one owner](#2026-09-07--one-owner-per-fact-six-canonical-docs-and-no-statusmd) (2026-09-07)
- [The web deploys only after CI passes](#2026-12-27--the-web-deploys-only-after-ci-passes) (2026-12-27)

---

## 2027-01-02 — A pull request need not be up to date with `main` to merge

**Status:** Active

**Why:** Each merge made every other open pull request bring in `main` and run its whole CI again. From
2026-12-26 to 2027-01-02, 69 of 200 pull request CI runs came right after bringing in `main`. Some of those also
resolved conflicts, so up to a third of the runs were repeats. Several sessions work at once here, and the jobs
then waited for each other at GitHub's limit of 20.

**Decision:** "Require branches to be up to date before merging" is off on `main`. `ci-passed` is still required,
and no test is removed.

**Trade-off:** Two pull requests that each pass can break `main` together. The push to `main` runs CI on the
result, and the web deploys only after that passes. Whoever sees `main` red fixes or reverts it first.

**Rejected:** Keeping the rule and merging in batches: it needs someone to hold finished work back.

---

## 2027-01-01 — The landing page is one note, followed down the page

**Status:** Active

**Why:** The owner had turned down several landing pages. Each described the app beside a
picture of it, and the last ones put encryption in front: ciphertext next to the note. The
owner asked for a page that leads with writing, ease and every device, with privacy as one
plain fact. They saw this page as a working mock-up, asked for it to be refined, then to be
built.

**Decision:** The page is one note. It fills the window with a caret in it. Scrolling turns
it into a phone (a laptop, for someone reading on a phone), then a card in a library, then the
card a search finds, and then the same note, open again. The facts carry on down that sheet in
Focus mode. What a visitor types is the note that makes the trip, and its longest word is the
one searched for. The scene changes theme on the device and back in the library.

- The note is an editable element, not a text box, so its words can reflow, be marked and be cut
  to a card. Nothing is stored before the visitor moves on, as before.
- CSS lays out the first screen alone; `landingStage.ts` reads it back. `index.html`'s shell
  copies that CSS, so nothing moves when React mounts.
- Lines faded by Focus mode stay at 60%, so the large text keeps 3:1.
- A blank line a visitor types now reaches the editor. It was dropped before.
- `landingStage.ts` loads after the first screen, in its own chunk. Signed-in readers' app code stays
  free of it. If it cannot load, the note stays still and the facts follow it.
- The body paints each scene, because iPhone Safari colours its bars from it. Found by scrolling the
  page with a finger in the iOS 27.2 simulator: a scripted scroll did not show the problem.
- The light theme's tokens now also apply to any element with `data-theme="light"`, so part of
  a dark page can be light.

**Cost:** The page no longer lists what we can see, or how to install and share. `/security` has
the first and `/support` has help. The sample notes can no longer be opened from it; they are in
the Practice Space. The share image still shows an older line.
The offline cache grows by 4.1 KB, so its limit goes from 1,220 to 1,224 KB (the measurement, 1,222.8, plus
1 KB rounded up). `main` had 1.3 KB left. A first visit downloads 194.6 KB, up from about 191, so that limit goes from 192 to
196 KB; its target stays 309. Both numbers were proposed in the pull request, for the owner to accept or
refuse there.

**Rejected:** The landing page as a library of cards that carry the pitch, and a headline beside a
note card: the owner disliked both. Keeping the ciphertext as a smaller second scene. Saving
each keystroke, as the mock-up did, for the reason given on 2026-12-17.

---

## 2027-01-01 — A serious vulnerability in a shipped package blocks merges and deploys

**Status:** Active

**Why:** Nothing checked dependencies. On this date the lockfile held four packages with known high
vulnerabilities, one of them (`ws`) among the production packages. The repository is public and the app
holds private notes.

**Decision:** The `audit` job in `ci.yml` fails on a high or critical advisory in a production package, and
`ci-passed` needs it. Dependabot opens weekly update PRs for npm packages and actions. `SECURITY.md` says
how to report a problem, with the address already on `/security`. `package.json` holds `parse5`, which only the
tests use, at 8.0.0. From 8.1.1 it writes `<` in a link address as `&lt;`, the change that keeps the tests on
jsdom 27 (2026-12-26), and `contract:check` fails.

**Cost accepted:** One high advisory stays open on `parse5`. It is a denial of service, and the tests parse only
our own text. A new advisory can turn `main` red with no change of ours, and hold a web deploy until a
fix is in. Running `deploy-web.yml` by hand skips CI.

**Rejected:** Failing on development packages too. They do not reach a reader's browser, and npm cannot set
one advisory aside, so one with no fix would block every merge. Dependabot for Gradle and Swift: a Swift
update has to change two `Package.resolved` files together, and each one starts a macOS build.

**Revisit:** If the audit blocks a deploy for an advisory that does not affect the app.

---

## 2027-01-01 — The precache limit goes to 1,220 KB for the one-secret setup

**Status:** Active

**Why:** The two-word check, the setup without a recovery key and the library reminder (PR #502) take the
precache from 1,217 to 1,218.7 KB. The limit was 1,218. An unused screen in the recovery kit was removed
first; what is left is the feature.

**Decision:** The precache limit and target go from 1,218 to 1,220 KB, the measurement plus 1 KB rounded up.
The owner approved this. The app shell limit is a separate entry.

**Rejected:** Leaving the new screens out of the precache. Setup needs a connection, but the reminder and the
recovery kit share those files and must open in an installed app after a deploy.

**Revisit:** The next change that grows the precache by more than about 1 KB.

---

## 2027-01-01 — A new account saves one secret; the recovery key is optional with the suggested passphrase

**Status:** Active

**Why:** A new user had to save a six-word passphrase and a 52-character recovery key before the
first note. The suggested passphrase is random, so people save it rather than learn it, and the
recovery key usually goes in the same place. The check did not help: a writer could copy the
passphrase, copy the recovery key over it, paste that back, and finish with neither saved.

**Decision:**

- With the suggested passphrase, setup asks for two of its six words and makes no recovery key. With a
  passphrase the writer types, a recovery key is still required, because those are easier to forget.
- Nothing is written until that check passes, and then everything is, in one write. This part of the
  2026-11-08 decision stays.
- The setup service refuses to go without a recovery key for a passphrase this device did not suggest.
- The library reminds once, at five notes. It replaces the offer after every passphrase unlock.
- The web goes first. A phone follows only once it can make a recovery key after setup (item 185).

The owner accepted the cost: someone with no recovery key who loses the words, and has no unlocked
browser, loses their notes for good.

**Rejected:**

- Passkeys as the answer. They are bound to the domain, which will change, and a synced passkey does not
  yet give every device the same secret.
- No check at all. It would be one step shorter, and a skipped save would go unnoticed.
- A form that lets a password manager save the words, for now. Saved under the account's email it could
  replace the account password. It needs a test in real browsers and managers first.

**Revisit:** When passkeys (item 135) or a passphrase change (item 25) ship.

---

## 2027-01-01 — The app shell limit goes to 289 KB

**Status:** Active

**Why:** Three small web fixes pushed to `main` (28a14d2f) took the app shell to 287.1 KB. The limit was 287,
so `fast-checks` failed on `main`, the web could not deploy, and every open PR failed with it. PR #503
measures 287.2 KB on top, and PR #502 had already measured 287 without either.

**Decision:** The `appShellJs` limit and target go from 287 to 289 KB, the measurement plus 1 KB rounded up.
The owner approved this. The precache limit stays at 1,218 KB here.

**Rejected:** Trimming 0.2 KB. The next change would reach the limit again.

---

## 2027-01-01 — One library page with months, tags as palm-leaf bundles, and a quieter editor

**Status:** Active

**Why:** A design review by Codex, checked by Claude, found that the library becomes a wall of cards past
a few hundred notes, and that an empty note puts 240px and a large "Untitled" before the first word. The
owner decided from drawings, one question at a time.

**Decision:**

- The library stays one page: bundles, Pinned, This week, then one line for each month and each past year.
  Months replace Last week, This month, Earlier and Archive in all three apps.
- A tag is drawn as a bundle of palm leaves: a long thin strip in young-leaf green, with two holes and one
  thread. A bundle is the tag itself, so the database does not change.
- In the editor the writing starts higher. An empty note has a small "Add a title" and one still "Start
  writing." set like note text. Web paragraphs get 0.6em between them; the iPhone already has 1em.
  The iPhone toolbar becomes seven buttons and ⋯.
- The landing page is decided separately.

The measurements, pictures, open questions and unanswered suggestions are in
`docs/design/2027-01-01-design-review/decisions.md`.

**Rejected:**

- A separate Home with All notes behind it. It adds a tap, and repeats itself in a small library.
- Smart collections as the bundles. Their rules hold private words, so they need encryption and a new table.
- Brown, wood-like leaves, and a fan of leaves for each tag.
- Tags and dates below the text on new notes only.
- A weaker marigold glow. The 8% chosen on 2026-11-24 stands.

---

## 2027-01-01 — Sessions run only the tests their change affects; CI runs the whole suite

**Status:** Active

**Why:** Each session ran the whole unit suite before a push, and CI then ran it again for the PR. Several
sessions work on one Mac, which another project's CI also uses. Its load stood between 75 and 110 on 15
cores. Two full runs of one change failed on 2 and then 8 tests, with none in common, and the same change
passed every unit test in CI. The full local run cost minutes and its result could not be trusted. Yidhan's CI
runs on GitHub's machines, takes about 2 minutes for the unit tests, and does not share them between PRs.

**Decision:** Before a push, `npm run check:changed`: typecheck, lint and the tests that import a file
changed since `origin/main`. CI holds the whole suite, the build, the bundle budgets and coverage. A PR
cannot merge and the web does not deploy until it passes. Local Vitest runs use at most four workers.

**Accepted cost:** A break in code the change does not import, a test that reads a file from disk, or a
bundle over its budget shows a few minutes later, in CI. On a direct push to `main` it shows after the push,
and it holds every deploy until it is fixed.

**Rejected:** Only the worker cap, which keeps the repeated work. A lock that lets one session test at a time,
because sessions would wait on each other. Fewer CI jobs, because CI is not what fills the Mac.

---

## 2026-12-28 — The precache limit goes to 1,218 KB for the web minimum client version gate

**Status:** Active

**Why:** `main` stood at 1,212.8 KB of the 1,213 KB precache limit (0.2 KB left) before P2 PR 2 (web minimum client version gate and unsent-work sign-out protection). The new version-check service, lazy update notices, unsent-work sign-out confirmation modal, and changelog lines took the app shell to 285.9 KB (under its 287 KB limit) and the precache to 1,216.4 KB (+3.6 KB).

**Decision:** The `precache` limit and target go `1213 -> 1218`, by the usual rule (measurement plus 1 KB, rounded up). The owner approved it. The `appShellJs` limit stays at 287 KB.

**Rejected:** Leaving the update notices or unsent-work sign-out modal out of the precache. An outdated browser tab that loses connectivity still needs those notices offline.

---

## 2026-12-28 — A sync request goes out only as the user whose notes it touches

**Status:** Active

**Why:** A test account with over 1,000 notes showed one note on the web after its session was ended from
another device. The Supabase client sends the anon key when there is no session or a refresh fails. Row
level security then answers with an empty list and no error, so the pull deleted every synced note and tag.
A queued delete sent that way matched no row and counted as done. The pull marks and the hydration record
stayed, so after the next sign-in only newer rows were asked for.

**Decision:**

- `ownTable(userId, table)` names the account on each request, and the client's `fetch` compares it with the
  token being sent. Without a match the request fails like a dropped connection: nothing is deleted, no mark
  moves, no hydration is complete, and queued changes wait without using up a try.
- A pull that finds the server listing a note or tag this device lacks, and did not delete, reads all of them
  again. This repairs the browsers already affected, at their next sync, and any later gap.

**Rejected:**

- A session check at the start of a sync. The session can end between two reads of the same sync.
- Raising `OFFLINE_CACHE_SCHEMA_VERSION`. Hydration runs only at launch and is skipped while changes are
  queued, so a browser with a blocked change would never recover, and every healthy one would download its
  library again.
- Refusing a list because it is empty. An account can really be empty.

---

## 2026-12-27 — The web deploys only after CI passes

**Status:** Active

**Why:** `deploy-web.yml` called the Vercel hook on every web push to `main` without
waiting for CI, so a commit that failed its tests reached users.

**Decision:** The workflow runs when the CI workflow succeeds for a push to `main`. It
compares the tested commit with the last one deployed, recorded as a GitHub deployment,
not with the push before. A web change whose own CI run failed, or was replaced while
waiting in the queue, therefore deploys with the next commit that passes, even a
docs-only one. The hook builds the newest commit on `main`, so a run does not deploy when
`main` has since gained a web file; that file's own run does. This changes when the
workflow of "GitHub decides when the web deploys, not Vercel" (2026-12-26) runs and what it
compares. The rest of that entry stands.

**Trade-off:** A web change now waits for CI. While web pushes keep arriving faster than
CI finishes, nothing deploys until the newest one passes. A push in the seconds between
the check and Vercel reading `main` is built untested. A run started by hand skips CI. The
record is written when Vercel accepts the hook, so a Vercel build that then fails is retried
only by hand or by the next web change.

**Rejected:** A deploy job inside `ci.yml` judged by the files of its own push: CI keeps
only one waiting run on `main`, so a replaced run's web change would be lost behind a docs
push. Letting every run on `main` finish does not help when a run fails.

---

## 2026-12-27 — The cap on ACTIVE plans is four, and comes down to one

**Status:** Active

**Why:** `CLAUDE.md` still said the cap was one, while the pre-commit hook allowed four and
four plans were ACTIVE: launch, iOS, vault table and Android.

**Decision:** The cap stays four while those four run, and comes down by one as each closes,
back to one. `MAX_ACTIVE_PLANS` in `.githooks/pre-commit` owns the number. `CLAUDE.md`
points to it and does not repeat it.

**Rejected:** Closing or demoting three plans to get back to one now. All four are being
worked on.

---

## 2026-12-27 — Cross-platform guardrails, minimum-version policy and native v1 release defaults

**Status:** Active

**Why:** All three clients (web, iOS, Android) are now implemented on `main`. Mobile builds cannot be updated
on page reload and cannot be rolled back once installed, while PR agent workflows run in the same repository
and GitHub hosted Mac runners have repeatedly failed to provision. A solo maintainer also cannot afford 3x
ceremony on every small change.

**Decision:**

- **Minimum client version gate is a separate advisory safeguard.** Clients read `min_*_version` in a
  request separate from `schema_version.version` and carry on if it fails, so a missing column (`42703`)
  cannot become `databaseBehind`. Because it fails open offline or when unreachable, breaking server changes
  still require backward-compatible migrations. Outdated clients enter a separate `clientOutdated` state
  rather than reusing `databaseBehind`: local reads, search, local saves, pulls, export, Stop sharing,
  account deletion and post-recovery passphrase reset stay allowed; background vault/key-check upgrades skip
  silently so unlock succeeds; sync sends, Settings passphrase change, creating or replacing a recovery key,
  creating new letters and first-time account setup are blocked. Unsent edits must survive session expiry,
  automatic sign-out, restart and upgrade without leaking to another account.
- **Store-native crash reporting only for v1.** Apple Organizer and Google Play Vitals carry symbolicated
  crashes with zero SDK overhead and no changes to App Store privacy labels or Play Data Safety answers.
- **First two store releases by hand.** Release signing keys stay out of GitHub Actions secrets while PR
  agent workflows run in the repository.
- **Required native CI checks stay deferred.** Contract freshness checks run in `ci.yml` under `ci-passed`
  on Linux; making iOS checks required while hosted Mac runners fail to provision would block merges on
  runner outages.
- **Cross-platform workflow scales by blast radius.** Platform-specific tweaks stay on that platform; shared
  visual changes update `DESIGN.md`; shared product behaviour leads on one stack, freezes `client-contract.md`
  and contract fixtures, ports in parallel and logs differences back to the reference stack; stored-data,
  encryption and sync changes carry compatibility review and mixed-version testing.
- **Android Part 3 (blocked-write test) is an accepted gap against a real server.** It requires revoking
  table grants and must never run against production; it stays covered against an in-memory server rather
  than maintaining a second Supabase project.

**Rejected:**

- Reusing `databaseBehind` / `checkWritable` / the pre-unlock web gate for outdated clients: it blocks local
  saves and export and risks losing words.
- Sharing a Rust/WASM core: Kotlin Multiplatform was already rejected, three native cores are already built
  and tested, and WASM would press against the web bundle budgets.
- A separate `platform-parity.md` document: duplicates owners that `client-contract.md` and `docs/roadmap.md`
  already hold.
- Cross-platform pixel-diff CI baselines and corner-radius code generation: high churn and low return
  compared to behavioural UX parity and existing Debug galleries.
- A permanent staging Supabase project: migrations are applied by hand, so a second project doubles manual
  migration work and drift risk.

## 2026-12-26 — The test suite was audited, and tests stay on jsdom 27

**Status:** Active

**Why:** The unit suite cost eight minutes of processor time. Most of it was not our tests. In jsdom 27 every
document that `DOMParser` makes adds nine listeners to the test window, and each new one is checked against
all the others, so `sanitizeHtml` slowed with every call. The iOS and Android note corpora also loaded the
same HTML more than once.

**Decision:**

- `src/test/setup.ts` drops a window listener only while a document is being parsed or made. Those are jsdom's
  own, and nothing sends events to such a document.
- The note corpora load each distinct HTML once. The byte check still reads every case.
- A test goes when it cannot fail, repeats another in the same suite, tests a framework, or only checks that
  removed copy or UI is still gone. "Should not fire" tests of live features stay. So do the vectors, and any
  test that guards encryption, sync, auth behaviour or account deletion and can fail.

**Rejected:**

- jsdom 29, which fixes the listeners. It writes `<` in a link address as `&lt;`, which the note HTML corpora
  do not hold. Moving to it changes the contract the three clients share, so it is its own change.
- Loading only a sample of the corpora.

---

## 2026-12-26 — The web refuses backup files that no app has written

**Status:** Active

**Why:** The web opened three forms of a `.yidhan` file that both phone apps refuse: Argon2id with 2 to 4
lanes, a file that is not UTF-8 (one saved again as UTF-16, or with a bad byte outside the sealed part), and
a sealed export that is not UTF-8. The history of `encryptedBackup.ts` on `main`, back to its first version
on 2026-09-07, shows one cost only (3 passes, 64 MB, 1 lane) and UTF-8 only. The phones have written the
same since their first version. A reader could only have found that a file opens on the web and not on their
phone.

**Decision:** The web refuses all three (owner, 2026-12-26), says why and that nothing was restored. The
rule is in `docs/reference/client-contract.md`. The bounds on passes and memory stay, so a later change of
cost still has room.

**Left alone:** The web still opens a file with a field nested thousands deep that nothing reads, where
the phones' JSON readers give up. That is a limit of those readers, not a rule. It also takes a backup with
no notes, which the phones refuse because there is nothing to restore: the web can write one.

**Cost accepted:** To use more lanes one day, all three readers must change and be released before any
writer does.

**Rejected:** Teaching the phones to run more lanes. It means another Argon2 library for files that do not
exist.

---

## 2026-12-26 — No app makes a recovery key over a recovery wrap it cannot read

**Status:** Active

**Why:** Issue #429. The client contract says that a recovery wrap that reads as damaged is never
overwritten, and both phone apps follow it. The web replaced a damaged one, and the vault table design
told it to count on from the stored number.

**Decision:** The contract wins (owner, 2026-12-26). The web refuses, writes nothing, and says that the
record cannot be read, that the passphrase still opens the notes, and how to reach us. It checks when it
makes the key and again just before the write. The repair is by hand (`2026-12-21-vault-table-design.md`,
"Accounts that need care").

**Cost accepted:** Until the repair, the account has no recovery key and cannot change its passphrase.

**Rejected:** Letting a reader with an open vault replace a damaged wrap, on all three apps. It would
repair itself, but one app that reads a good wrap as damaged would then destroy a working recovery key.

---

## 2026-12-26 — The web drops its Capacitor code

**Status:** Active

**Why:** The vault table's web part put the app shell at 287.3 KB of 287 and the precache at 1214.3 KB of
1212. The Android wrapper went on 2026-12-25, so every `isNativePlatform()` branch in `src/` was dead.

**Decision:** `src/` no longer imports Capacitor. The app shell is 283.7 KB. The precache is
1211.7 KB with the privacy and support pages (PR #465) in it. The app shell's limit stays at 287. The
precache limit and target go from 1218 back to 1213: the measurement plus 1 KB, rounded up. The packages,
`capacitor.config.ts` and the `cap:` scripts are still there, and go in a later change.

**Rejected:** Raising both limits. Leaving another page out of the precache: it would no longer open
offline.

---

## 2026-12-26 — The iPhone unlocks without a connection too, and one gate holds back every request

**Status:** Active

**Why:** The iPhone could open offline with Face ID only, checked against a key check stored beside the key.
It then showed no notes and started no sync until the server had been asked. A passphrase opened nothing
offline. The owner agreed on 2026-12-26 that both phones follow the same rules
(`docs/reference/client-contract.md`, "The copy of the key records").

**Decision:**

- The copy is one Keychain item: this device only, never synchronized, readable while the phone is unlocked.
  It asks for no face, because a reader without Face ID needs it too. The security trade is the one in the
  Android entry below.
- After an unlock from the copy the notes on the phone open and edits queue. One gate stands before every
  request. It opens when the server has confirmed the records. The code that sends takes a type that has the
  gate inside, not a plain URL session, so a new request cannot forget it.
- The key behind Face ID no longer carries a key check of its own. The copy decides offline. Without a copy
  Face ID opens nothing offline, and the key stays.
- A request that waits at the gate when the vault closes is not sent. The iPhone sends nothing while locked, so
  the queue waits for the next unlock.
- A sign-in that the Keychain cannot read at launch is no longer taken for a sign-out. Nothing is deleted, and
  it is read again when the app comes to the front.

**Cost accepted:**

- After the update, Face ID and the passphrase open nothing offline until the app has read the account once.
- Each request waits at most 30 seconds for an answer, not the system's 60, so an unlock on a connection that
  answers nothing takes up to 30 seconds, and up to 60 when the sign-in needs a refresh first.

**Rejected:**

- A check at each place that sends: Android had one that opened a socket too early.
- Keeping the key check beside the Face ID key as a second way in: two sets of rules for one question, and it
  does not show that the vault was wrapped again.
- A Keychain item that needs Face ID or the phone's passcode.
- Taking any network error for "no connection": a cancelled request is one, and would have opened the copy.

---

## 2026-12-26 — The precache limit goes to 1,218 KB for the privacy and support pages, and the vault table

**Status:** Active

**Why:** The privacy and support pages now cover the Android and iPhone apps, and say how to delete an
account and what is kept (PR #465). The new text and the changelog lines took the precache from 1210.6
to 1212.1 KB, over its 1212 KB limit. Sharing the repeated styles and link code between
sections was tried, and saved nothing after compression.

**Decision:** The `precache` limit and target go 1212 -> 1218. The owner approved it. That is more than
this pull request needs: it leaves room for the vault table (PR #400), about 4 KB. The app-shell limit
stays at 287.

**Rejected:** Cutting more text from the pages: what is left is what a reader, Google Play and Apple
need. 1214 KB, enough for this pull request only: the vault table would need another raise.

**Erratum 2026-12-26:** The vault table came without needing its room, because the dead Capacitor code left
`src/`. The limit and target are 1213. See "The web drops its Capacitor code".

---

## 2026-12-26 — The browser suite runs in four shards, and each has its own test account

**Status:** Active

**Why:** `e2e` took 12 minutes on one runner, and every other job ended within 4. With the
up-to-date rule and several sessions merging, a web pull request paid those 12 minutes again
each time `main` moved. The split had been held back because shards would share one test
account, and the cleanup deletes what the account created since its shard began.

**Decision:** Four shards, one runner each. Shard N reads its own account from
`E2E_TEST_EMAIL_N`, `E2E_TEST_PASSWORD_N` and `E2E_TEST_PASSPHRASE_N`. The unnumbered secrets
are never passed to a test. A shard fails if any account is set and its own is not.

**Trade-off:** Four accounts to make and keep, each with its own vault, where there was one.
When this was decided no account secret was set at all, so CI ran no authenticated test; the
shared-account risk was a future one. The split costs about three more minutes of runner
time for setup, on a public repository where minutes are free.

---

## 2026-12-26 — Android unlocks without a connection, from a copy of the key records on the phone

**Status:** Active

**Why:** The notes are on the phone, but every unlock read the account from the server first. On a plane the
app stayed locked. The web can unlock offline, because the session in `localStorage` carries the same records.
The owner agreed on 2026-12-26 that both phone apps should.

**Decision:** The app keeps a copy of the account's key records: the wrapped key, the salts and the key checks.
It is encrypted with an Android Keystore key of its own. The server's records win whenever it answers. The copy
is used only when there is no connection, and only to unlock. Before the next request goes out, the app reads the
account and compares. If the passphrase or the key was changed on another device, it saves the words on screen,
locks, and deletes the copy and the fingerprint key. The rules for both apps are in
`docs/reference/client-contract.md`, "The copy of the key records".

**The security trade:** Before this, a phone in the wrong hands held no wrapped key, and guessing the passphrase
needed the server. Now whoever can copy the phone's files and also use its Keystore key, which takes root or
code running as the app, can guess the passphrase on their own machine for as long as they like. The app's
lockout does not count there, and neither a sign-out elsewhere nor a new passphrase takes the copied records
back. The copied notes open with the passphrase of that day. What slows it:

- Each guess costs one Argon2id run: 64 MiB and three passes.
- A passphrase has at least 12 characters and must pass the strength policy, and the app suggests a random one.
- The files alone open nothing on another machine: the Keystore key does not leave the phone.
- A sign-out on this phone deletes the copy and its key.

**Cost accepted:**

- The old passphrase opens a phone that stays offline after a change on another device. The phone cannot know.
- A connection that is there but answers nothing makes the unlock wait for the request to time out, 15 to 30
  seconds, and as long again when the sign-in needs a refresh first. Without any connection it is immediate.
- While the account cannot be read, nothing syncs after an offline unlock, even if the notes could be reached.

**Rejected:**

- Using the copy after 3 seconds without an answer, as the design for the web's vault table says
  (`docs/plans/2026-12-21-vault-table-design.md`): the server may be about to say that the passphrase changed.
- Comparing only `K` with the fresh key check: a new passphrase keeps `K`, so nothing would show.
- Replacing the copy with the fresh records after a change, in place of deleting it: the next unlock with a
  connection stores them anyway, and until then an offline unlock asks for that connection.
- Keeping the recovery wrap in the copy: a second secret to guess at, for a recovery that has to write anyway.
- A key that needs a fingerprint or an unlocked phone: a reader without a fingerprint set up needs this too.

---

## 2026-12-26 — On the iPhone, a note in conflict can be changed, and auto-lock asks iOS for a wake

**Status:** Active

**Why:** Two of the iPhone's own rules differed from the web and Android. It refused a pin, a tag, a
trash or a restore of a note in conflict, and held back the ones already queued. And auto-lock
wiped the key only when the reader came back, so a phone put down for a day held it all day.

**Decision:**

- A pin, a tag, a trash and a restore of a note in conflict go ahead and are sent. The note stays in
  conflict, and the kept version follows the server's row, words included. Its words are still held,
  and so is every change to a note another device deleted: sending one would put it back. A
  permanent delete stays refused, as on Android.
- At the auto-lock time the app saves the open note and wipes the key if it is running. iOS
  suspends it long before that, so it also asks for one background refresh after the time. This adds
  the `fetch` background mode. The task sends and fetches nothing.
- When iOS grants no refresh, the key goes when the app comes back, before anything shows, as before.

**Cost accepted:** iOS decides if and when it runs the refresh. The wait has no upper bound, and with
Background App Refresh off it never runs. App Review may ask what the background mode is for; the
answer is in `docs/setup/ios-app-store.md`.

**Rejected:** Wiping the key as soon as iOS suspends the app: every switch to another app would then
ask for the passphrase. A silent push at the auto-lock time: it needs a server that knows when each
phone was put down.

**Not changed:** "Not now". On the iPhone the conflict screen opens only when the reader taps the note,
so no sync can bring it back.

---

## 2026-12-26 — Android encrypts the stored sign-in with a Keystore key that needs no fingerprint

**Status:** Active

**Why:** The access and refresh tokens were plain text in the app's private preferences. Android keeps other
apps out of that file, but a copy of it, from a rooted phone or a forensic tool, was a working sign-in. That
opens no note, because the vault has its own key. It does open tag names and dates, and it can delete notes.

**Decision:** One AES-256-GCM key in the Android Keystore encrypts the tokens. It asks for no fingerprint and no
unlocked screen: the background send refreshes the session while the phone is locked. A plain sign-in from an
earlier build is encrypted and removed at the first launch. When the key is lost or the Keystore fails, the
app shows the sign-in screen, and unsent notes stay on the phone. Tokens that cannot be encrypted are not
stored: that sign-in lasts until the process ends. A sign-out deletes the key too.

**Cost accepted:** A phone with a broken Keystore asks for a sign-in after each restart of the app. Code that
runs as the app itself, or as root on the phone, can still use the key. This protects a copy, not a phone
that someone else controls.

**Rejected:**

- `androidx.security-crypto` (`EncryptedSharedPreferences`): deprecated, and known to crash on a lost key. Tink
  or another library: one key and one cipher do not need it.
- A key that needs a fingerprint or an unlocked phone (`setUnlockedDeviceRequired`): edits would stop
  syncing in the background.
- StrongBox: not on every phone, and slow. The default is the phone's secure hardware where it has some.
- Falling back to plain text when the Keystore fails: nobody would know, and the phones that need care
  would get none.
- A lock across processes: the app has one process, and `OneProcessTest` fails if that changes.

---

## 2026-12-26 — On the web too, a note in conflict cannot be deleted for good

**Status:** Active

**Why:** The entry below on Android left the web as it was: a permanent delete of a note in conflict
took both versions, and the reader may never have seen the other device's. The owner then decided the
web should do as Android does.

**Decision:** The web refuses a permanent delete while the note is in conflict, and opens the conflict.
"Delete all" deletes the other notes, keeps the ones in conflict and opens the first. Faded notes had no
conflict screen. It has one now, so a conflict that a sync finds while that view is open shows there too,
as it does in the library.

**Cost accepted:** "Delete all" can leave notes behind. A conflict with a version that will not decrypt
cannot be settled, so that note cannot be deleted for good either.

**Rejected:** The same two as on Android: keeping the other version as a note of its own, and refusing
"Delete all" as a whole.

---
## 2026-12-26 — GitHub decides when the web deploys, not Vercel

**Status:** Active

**Why:** Vercel deployed every push to `main`. In seven hours 22 merges deployed, most of
them with only Android files, each building the same site and each counted against the
account's 100 deployments a day. Vercel's own skip, the Ignored Build Step, is counted too.

**Decision:** `vercel.json` turns off all of Vercel's automatic deployments. A workflow,
`deploy-web.yml`, runs on each push to `main` and calls a Vercel Deploy Hook only when a file
the web build reads changed. `scripts/ci-scope.mjs` holds that rule; any doubt deploys.

**Trade-off:** The deploy now depends on a secret, the hook's URL, and on GitHub Actions
being up. If the workflow fails, `main` is not deployed until it is run again. Vercel's docs
do not say that a hook works while automatic deployments are off, so the first merge is the
test, and the way back is one line in `vercel.json`.

## 2026-12-26 — A pull request of only unit-test files skips the browser jobs

**Status:** Active

**Why:** After the app-only rule, 10 of 14 Android pull requests still waited 13 to 15
minutes. Seven of them changed a contract fixture or a unit test beside their Android files,
and that ran `e2e`, which reads neither. Everything else in those runs ended within 4 minutes.

**Decision:** A pull request whose files are all unit-test files, app files or unread docs
skips `service-worker`, `perf` and `e2e`, and runs the unit tests and the database job. The
unit-test files are `tests/contract-fixtures/**`, `src/test/**` and `src/**/*.test.ts(x)`.
`scripts/ci-scope.mjs` prints `browser_tests` for this, beside `full_tests`. A test fails if a
browser suite or the app starts to read one of those files.

**Trade-off:** A change to a unit-test file cannot break a browser suite, so nothing is
skipped that could fail. `main` still runs the browser jobs on every merge.

---

## 2026-12-26 — Where the three apps differ, and which ones change

**Status:** Active

**Why:** Building the Android app meant comparing it with the web and the iPhone line by line. That
turned up 22 differences. The owner went through them.

**Decision:**

- **Fixed on the web:** the pull mark that the web's own sends move, an unencrypted row that does not
  stop a pull, half an emoji that can be saved, the old key check that is rewritten without a read, a
  damaged recovery wrap that is replaced, and a permanent delete that takes both versions of a conflict.
- **Fixed on the iPhone:** the wrong "Nothing has changed yet", the list button that joins other lists,
  how a lost connection and a retry count, the key that auto-lock leaves until the app comes back, the
  letter key that can be lost, and "Not now" on a conflict.
- **Added:** unlocking without a connection on both phones, encrypted sign-in tokens on Android, and a
  question about unsent notes before an Android account deletion. A recovery key can be made or
  replaced later on both phones after their first version.
- **Left as it is:** a new note keeps its device's clock time, because notes written offline should keep
  the time they were written. A password manager may save the passphrase.

**Rejected:** A second check in the web's account setup, for the newer kind of key record. The owner
decided against it.

**Open:** Unusual backup files that only the web opens, and the wrong-passphrase lockout that a restart
clears on the phones.

**Erratum 2026-12-26:** Both were settled the same day. The web will refuse the unusual backup files, as
the phones do. The lockout on the phones stays as it is: the slow key step is the real protection.

---

## 2026-12-26 — On Android, a note in conflict cannot be deleted for good

**Status:** Active

**Why:** A note in conflict can be moved to the trash, as on the web, and stays in conflict there. A
permanent delete then took the note, its conflict and the version another device wrote. The reader may
never have seen that version, and it was the only copy.

**Decision:** Android refuses a permanent delete while the note is in conflict, and opens the conflict
instead. "Delete all" deletes the other notes, keeps the ones in conflict and opens the first. Once the
reader has chosen a version, the delete works as before. The web and the iPhone stay as they are.

**Cost accepted:** The three apps differ. "Delete all" can leave notes behind.

**Rejected:** Keeping the other version as a note of its own before the delete: the reader asked for
fewer notes and would get one they did not ask for. Refusing "Delete all" as a whole: one old conflict
would then keep the trash full.

**Erratum 2026-12-26:** The web no longer stays as it is. See "On the web too, a note in conflict cannot
be deleted for good".

---

## 2026-12-26 — Android tries blocked changes again at an unlock and a refresh

**Status:** Active

**Why:** A change is blocked after one refusal, five failures, or 24 hours with three tries. Nothing sent
it again until its note was edited. The web and the iPhone show a line with a Retry button. A reader who
does not see it, or does not know what it means, keeps words on one phone only.

**Decision:** Android has the same line and button, in the library and in the open note. The first sync
of an unlock and a manual refresh also let blocked changes wait again. No other sync does, so a server
that refuses for good is asked once each time the reader does something. As on the web, a retry drops a
change that this device has since undone.

**Rejected:** A retry by the clock or at each return to the front: against a server that refuses, that
asks for ever. Only the button, as on the web and the iPhone.

---

## 2026-12-26 — On Android, restoring the same backup twice adds nothing the second time

**Status:** Active

**Why:** A `.yidhan` file holds no note ids, so the web and the iPhone add every note again on each
restore. The plan session for Android backups (K9-1) asked that the same file restored twice makes
no duplicates.

**Decision:** The Android restore leaves out a note that is already here: the same title and content,
by content hash, and the same creation time when the file gives one. A note here that is locked, in
the trash or in conflict does not count, because the restored one may be the only copy that can be
read. Each note here stands for one note of the file, so two equal notes in a file restore as two.
Everything else is as on the web and the iPhone: a restored note is always a new one, and nothing
here is replaced.

**Rejected:** Matching by title or date alone, which could leave out words that are nowhere else.
Ids derived from the content, which would bring back a note deleted on another device under its old id.

**Cost accepted:** The clients differ. A note edited since the backup comes back beside the edited
one. So does a note whose stored HTML the import sanitizer changes, the first time only.

## 2026-12-26 — On Android, a sign-out deletes unsent notes only when the reader has said so

**Status:** Active

**Why:** A sign-out takes the account's notes off the phone, so the next person finds nothing. Some
of them may not be on the server. The iPhone asks before its own Sign out, but deletes without asking
after a request to delete the account. The person can come back from that request for some days.
Android can also end the app between the deletion of the database and that of the kept words.

**Decision:** Sign out counts what is unsent, without a key, and asks when there is any or when it
cannot tell. "Continue letting go" on the unlock screen is the reader's own sign-out too, and asks.
Every sign-out that asks nothing deletes the files only when nothing in them is unsent, and looks
again right before it deletes. A session the server ended deletes nothing. An empty file named after
the account is written before the first deletion and removed after the last. The next launch finishes
what it finds there. The next sign-in waits for the deletion.

**Cost accepted:** After a request to delete the account, unsent notes stay on the phone, encrypted,
until that person signs in again or the app is removed. When kept words are on the phone and other
notes are unsent, the question gives no number: the file does not say which note it is of.

**Rejected:** Deleting without asking after a deletion request, as on the iPhone. A sync before the
sign-out, for the reason of 2026-12-14: offline is the common case there. Deleting in the same step
as the server's sign-out: the server can take its time to answer, or never.

**Erratum 2026-12-26:** A request to delete the account now asks too, before the password or the code.
What the reader agrees to lose is deleted with the rest. When nothing was unsent, the last look before
the deletion stays as described.

---

## 2026-12-26 — Android sends from the background with WorkManager, and only what waits

**Status:** Active

**Why:** Android can end the app at any time once it leaves the front. The iPhone gets a few seconds
to finish a sync there. Android gives no such promise, and an edit made offline would wait for the
next unlock.

**Decision:** Leaving the front or locking stops the live stream and every sync. When a change waits,
the app asks WorkManager for one run as soon as there is a network. That run sends the queue and pulls
nothing. The queue is ciphertext, so it needs no key and never asks for the passphrase. It carries no
account id: it sends for whoever is signed in when it runs, and does nothing for an account that may
not edit. Each return to the front does the same, because a crash leaves no work behind. WorkManager
starts at its first use, so an account that may not edit never starts it.

**Cost accepted:** Android chooses the moment, and can wait minutes or hours when it saves battery. A
send that was on its way when the app left the front is cut and sent again. The server has it once
either way. Force-stopping the app in Android's settings stops this until it is opened again.

**Rejected:** A foreground service: it needs a notification for a second of work. Work that runs every
few hours to pull: the notes are only read after an unlock, which syncs. Asking for a run at each
save: the app sends by itself while it is open.

---

## 2026-12-26 — On Android, words that could not be saved go back on screen by themselves

**Status:** Active

**Why:** A lock wipes the keys. When the last save before it fails (a title over the limit, a full
disk, a database that lacks a migration), the words exist only on a screen that is about to go.
The iPhone writes them to an encrypted file, says so after the unlock, and waits for a tap on
Restore. It can hold several such drafts, so it has a list of them.

**Decision:** Android keeps the same kind of file, sealed with the vault's key. It has one note open
at a time, so there is one file. After the unlock the app opens that note with the words in it, as
unsaved words, with the reason above them. They are saved over the version they were written on: if
another device has changed or deleted the note since, both versions are kept as a conflict. Leaving
the note asks, as for any words that are not saved, and leaving without saving deletes the file. The
same path brings words back when Android rebuilds the screen.

**Cost accepted:** A second note that also fails to save replaces the first one's file. A disk too
full for the file loses the words, and nothing says so. The iPhone records that loss.

**Erratum 2026-12-26:** The loss is said since session K5-5, after the next unlock. Only while the app
has not been ended in between: a full disk has no room for a mark either.

**Rejected:** The iPhone's list and its Restore button. With one open note, the words' own screen
says the same and needs no other. Saving the words cut to the limit: the app would change what was
written.

---

## 2026-12-26 — Conflicts on Android follow the web, and are open or quiet in the table

**Status:** Active

**Why:** The web and the iPhone differ in what may happen while a conflict waits. The iPhone
refuses a pin or a trash of such a note and holds its queued changes back. The web lets both go
on. `CLAUDE.md` says a pin, fade or restore must not clear the mark, so it expects them. The
web also reports a conflict through a handler, which must never be missing. When it was, the
conflict screen never opened.

**Decision:** Android does as the web does (session K5-4). A waiting pin or trash of a note in
conflict is sent, and the conflict stays. Its words are compared again on each send, and stay a
conflict. Three things are Android's own:

- Whether the conflict screen should be open is a column beside the conflict (`dismissed`). The
  app reads the list after each sync and each live change, so no handler can be missing. "Not
  now" sets it. Launch, opening the note and a manual refresh clear it. A sync never does.
- A live row over a waiting pin or trash is stored, except for the column that waits. The web
  compares the phone's clock with the server's to choose between the two.
- When the reader keeps this device's version, its pin and its trash are queued as changes of
  their own, beside the words. In one change, as on the web, an edit made before it is sent
  replaces all of it, and the other device's fade would stay.

**Cost accepted:** Keeping this device's version can take three requests. A version that does
not open here blocks every choice, as on the web, until a device that can open both settles it.

**Rejected:** Holding the queued changes back, as on the iPhone: a pin touches no words, and the
app has no place to say why it was refused. Letting the reader keep a version that opens over
one that does not, as on the iPhone: Android would have to send ciphertext it cannot read.

---

## 2026-12-26 — Android hears of changes over its own socket, on one channel

**Status:** Active

**Why:** The two entries on `supabase-kt` below left Realtime open. The app needs four messages
from it: join, heartbeat, a new token, and a row that changed. The library would bring its own
client and its own idea of a session, and the session rule here is ours (`AuthSessions`).

**Decision:** `SupabaseLiveServer.kt` sends what supabase-js sends, over Ktor's WebSocket on the
OkHttp engine the other requests use. All three tables share one channel, where the web and the
iPhone open three, so a note's changes and its tag links come in the order they were made. The
stream counts as open when the server says it listens to the tables, not when it accepts the
join. A full sync follows each opening and one runs every 60 seconds, since a stream can miss a
change.

A row can come without its ciphertext: Postgres leaves out a large column that an update did not
change, so a pin of a long note arrives that way. Android then reads the note from the server.
The iPhone refuses the row and waits for the next pull.

**Cost accepted:** The message format is written by hand, and is version 1.0.0 of the protocol. No
test has talked to a real Supabase project: they use a scripted socket and a WebSocket server on
the same machine. The two-device test of session K5-5 is the first real run.

**Rejected:** `supabase-kt`'s Realtime client, for the reason above. Three channels as on the web:
a link could then come before its note, and be dropped.

---

## 2026-12-26 — Android's note editor is `EditText`, with our own rules over it

**Status:** Active

**Why:** The Android plan left the editor to a spike (session K4-1, PR #414). Keyboards edit
text while a word is still being composed, and Android's own handling of styled text is wrong
for an editor: replacing a half-bold word drops the bold, its undo keeps plain strings, and
keyboards add spans of their own.

**Decision:** The editor is an `EditText`. It lets the keyboard change the text as it likes.
After each change, rules in `core/editor` compare the letters with what was there and write
the marks and blocks back. Undo is ours. The rules know nothing of Android, so they are
tested on a plain JVM.

**Cost accepted:** No phone has run it: the owner has no Android phone. Gboard typed into it
on an Android 15 emulator, where it composes nothing: it commits each letter, and corrects a
word by deleting it and committing another. The rules treat that pair as one replacement. The
other keyboard tests send the calls Android documents. A run with Gboard and Samsung Keyboard
on a phone is due before the public release. `QuietEditable` finds a private
Android class by name; if that changes, typing in a long note gets slower.

**Rejected:** Taking each key from the keyboard and editing the text ourselves, as the
iPhone's editor does for Return and deletes. Android keyboards replace whole words and expect
to find the text they sent.

---

## 2026-12-26 — Android's readable copies never touch the app's storage

**Status:** Active

**Why:** An exported or shared note is plain text. Android's usual way to share a file is
`FileProvider`, which first writes it to the app's cache. The app cannot tell when the other app
has finished reading, so the file stays there until something deletes it.

**Decision:** The export goes from memory to the place the reader picks in the system's file
screen (`ACTION_CREATE_DOCUMENT`). A shared PDF is served from memory by the app's own provider
(`SharedFiles.kt`), to the one app the reader picked. It holds one file, and drops it at a
lock, a sign-out or the next share. Print writes only to the file Android's print screen gives,
and a lock drops the note there too. An export already being written when the notes lock is
finished: half a backup is worse than a whole one in the place the reader chose.

**Cost accepted:** An app that reads the shared file only after the notes have locked, or after
Android has ended Yidhan, finds nothing. The pipe cannot be read from the middle; an app that
insists on that fails to open the file. A library in several parts is saved one file at a time.

**Rejected:** `FileProvider` with a clean-up at launch or lock: a crash leaves the note on
disk. Save as PDF through the file screen in place of the share sheet: Android's print screen
already offers it.

---

## 2026-12-26 — Android fingerprint unlock: what differs from the iPhone's

**Status:** Active

**Why:** Fingerprint unlock on Android (plan session K10-1) follows the iPhone's rules: off by
default, a fresh key check at every unlock, Lock now keeps the key, sign-out deletes it, and a
new fingerprint or face destroys it. Android forces three differences. Its Keystore asks for a
match to encrypt as well as to decrypt, so the app cannot quietly store the key again after a
passphrase unlock, as the iPhone does. It does not tell the app which of a fingerprint or a
face a prompt will ask for. And Android has no offline copy of the notes yet.

**Decision:**

- The stored key is the setting. There is no separate on or off to disagree with it. When the
  key is deleted for the reader (a sign-out, a passphrase changed on another device, a new
  fingerprint), the setting is off, and the next passphrase unlock asks "Use your fingerprint
  next time?" again. Only "Not now", or turning it off, stops the question for that account.
- Each unlock with a fingerprint needs the server. Offline it says so and opens nothing, as the
  passphrase does on Android today. The iPhone opens offline on a key check stored beside the
  key.
- The words name what the phone has: "your fingerprint", "your face", or both.
- No fallback to the phone's PIN. The fallback is the passphrase.

**Rejected:** A second Keystore key that needs no match to encrypt, so the key could be stored
again quietly: Android offers that only with a public and private key pair, which adds a second
wrap format to save one question after a passphrase change. Storing the key check for offline use
now: nothing can be read offline until the offline store (K5) exists.

---

## 2026-12-26 — Android writes no starter notes until it has a write queue

**Status:** Superseded: the queue exists, and session K5-5 writes them through it for an account that may
edit. The rest get none until the editing switch is on.

**Why:** The web and the iPhone give a new account two starter notes. The contract says every
note write goes to the local store and a queue first, and Android has neither until K5. K6-4
built account setup before them.

**Decision:** Setup on Android writes no notes, and its last step leaves out "A few starter
notes are waiting." The iPhone does the same for an account whose notes it does not write.
K5-2 adds the notes, through the queue.

**Cost accepted:** An account set up on Android before K5-2 never gets them. No Android build
has shipped, so that is test accounts only.

**Rejected:** Inserting them straight into `notes`, encrypted. It goes around the queue, and a
failed insert would have no retry.

---

## 2026-12-26 — Android's Google and GitHub sign-in waits on disk, and its callback proves nothing

**Status:** Active

**Why:** On the iPhone the callback comes only from the browser sheet the app opened, and the
app ignores every URL opened from outside. Android has no such sheet in every browser: the
callback is an ordinary link to the app, which any app or web page can open. Android can also
end the app's process while the browser is in front, so a sign-in kept in memory could be lost.

**Decision:** One browser sign-in waits at a time, with its PKCE verifier, in the app's private
preferences. The first callback uses it up. It is also dropped when the reader comes back
without a callback, signs in another way or signs out. A callback with nothing waiting is
ignored. The callback has its own activity, so the main screen keeps Android's default launch
mode: with `singleTask`, opening the app from its icon would close the browser tab, and a
reader who left it to read a two-factor code would lose the sign-in. The tab is ephemeral where
the browser allows it, for the iPhone's reason: the next person is asked which account to use.

**Cost accepted:** The verifier is on disk for the minutes a sign-in takes. It is no use without
the code. Another app can send a false callback while a sign-in waits; the reader then sees an
error and tries again, and nobody is signed in.

**Rejected:** A marker in the redirect URL, to tell a false callback apart while one waits:
Supabase would need a wildcard redirect URL, which is a wider hole than the one it closes. Auth
Tab, which returns the callback privately: only some browsers have it, so the link would still
be needed. It can be added later.
## 2026-12-26 — A pull request of only app files skips the web's CI jobs, and only `main` deploys

**Status:** Active

**Why:** An Android pull request waited about 29 minutes for web tests that read none of its
files; its own workflow takes 3 to 5. An iPhone pull request waited the same way. Each push
to a branch also used a Vercel deployment, and the account had reached its daily limit of 100.

**Decision:** A pull request with only Android files, iOS files and docs that no web test
reads runs `fast-checks` alone in `ci.yml`. `scripts/ci-scope.mjs` names what may skip;
anything else, or any doubt, runs everything. App files made or copied from the web's
sources run everything: generated theme files, logos, icons and the passphrase word lists.
`main` still runs the browser jobs on every merge, and the unit tests on an Android merge.
`ci-passed` is one check that passes only when each job succeeded or this rule skipped it.
It is the required check on `main`, in place of `fast-checks`, so a failing test blocks a merge.
`vercel.json` turns off Vercel's automatic deployments for every branch but `main`.

**iOS was left running everything in the first version of this rule (#438).** No reason is
recorded in that pull request, its commits or its comments; it kept what a pull request did
before. It is safe to skip for the reason Android is: no web test names a path under `ios/`
(a test in `src/test/ciScope.test.ts` fails if one starts to), `ios.yml` runs in full on any
`ios/**` change, and a push to `main` of only iOS files has skipped the unit tests since
2026-12-22.

**Cost accepted:** If the rule is wrong about a file, `main` finds out, not the pull request.
There are no Vercel preview deployments.

**Rejected:** `paths-ignore` on the workflow: the required check would never report.
Vercel's Ignored Build Step: the builds it cancels still count toward the limit. Turning off
deployments for `claude/android-*` alone (#438): every other branch still used the limit.

---

## 2026-12-26 — Android's local store uses the phone's own SQLite

**Status:** Active

**Why:** The iPhone's tables are `STRICT` and check a queued payload with SQLite's JSON
functions. `STRICT` needs SQLite 3.37, and Android has the JSON functions only from version
14. The oldest supported phone, Android 9, has SQLite 3.22.

**Decision:** Keep the platform's SQLite, through SQLDelight, with the iPhone's columns.
SQLDelight's typed queries stand in for `STRICT`. The check that a queued note carries no
plaintext compares text instead of reading JSON, so the payload must be written without
spaces; a payload written another way is refused, not stored. If a file is damaged, opening it
fails and the file stays. Android's default deletes it, with the unsent changes in it.

**Cost accepted:** The tests' SQLite is newer than an old phone's, so a function that phone
lacks would pass them.

**Rejected:** Shipping our own SQLite in the app. It allows the iPhone's SQL as it is, for a
native library in every download that we would then have to keep patched.

---

## 2026-12-26 — Android reads the notes with its own three requests, by key

**Status:** Active

**Why:** The entry below left PostgREST open: `supabase-kt`'s client could still be used, with an
`accessToken` function. That function does not say which token a refused request carried. The
session rule needs to know: refresh once, only if that token is still the session's, and end
only that session. The library's pull (K3-2) is three `GET`s.

**Decision:** `SupabaseNotePuller.kt` sends them with the Ktor client the auth requests use.
Two things differ from the web and the iPhone's first library:

- Pages follow a key (`id=gt.…`), not an offset. A row deleted on another device between two
  pages would shift a later row out of an offset read.
- Only 401 counts as a refused token. PostgREST answers 403 for a missing grant, which no
  refresh mends, so a server mistake does not sign readers out.

**Cost accepted:** Filters are written by hand. Only UUIDs go into them. The sync engine
(K5-1 to K5-3) needs more queries and a set of writes, and can look again; Realtime (K5-4) is
not decided here.

**Rejected:** `postgrest-kt` for three reads: a second HTTP setup, with the session rule built
around it from outside.

---

## 2026-12-26 — Android talks to the auth server itself, not through supabase-kt's auth plugin

**Status:** Active

**Why:** The Android plan names `supabase-kt` for auth, PostgREST and Realtime, behind
interfaces in `core`. Its auth plugin (3.6.0, read in source during session K3-1) breaks two
rules the iPhone app keeps:

- Its refresh ends the session on any error that is not one of ten 5xx codes. A rate limit
  (429) or a timeout (408) signs the reader out.
- An error reply with the code `session_not_found` clears whatever session is stored when the
  clearing runs, later and on another thread. A late refusal for one user can sign out the
  next.

It also stores the whole user with the session, vault metadata included. None of this can be
turned off without turning off its session handling, which is most of the plugin.

**Decision:** The `supabase` module sends the five auth requests itself with Ktor
(`AuthApi.kt`) and keeps the session itself (`AuthSessions.kt`). A session ends only on a
sign-out, on a refresh the server refuses for good, or when a token is refused right after a
refresh. Two tokens, their expiry and the user id are stored in the app's private
preferences, which Android does not back up. The vault keys and the passphrase are never
stored. PostgREST and Realtime can still come from `supabase-kt`: its client takes an
`accessToken` function in place of the auth plugin.

**Cost accepted:** Google and GitHub sign-in (K6-2) has to do its own PKCE exchange. The
tokens are not encrypted under the Keystore, so someone with root on an unlocked phone can
read them. They give access to the account's rows, so to its plaintext tags and to deleting
notes, but they do not decrypt a note.

**Rejected:** The plugin with auto-refresh off (the second fault stays). Encrypting the
tokens now (it cannot be tested without a device, and a Keystore fault would sign people out;
K10-1 brings the Keystore in and can revisit it).

---

## 2026-12-26 — The precache limit goes to 1,212 KB for the web bug fixes

**Status:** Active

**Why:** `main` measured 1,209.8 KB in CI against a limit of 1,210. The fourteen fixes in
PR #419 add about 0.3 KB after a trim of their code and release notes, so any small change
would now have failed the check.

**Decision:** The `precache` limit and target go 1210 -> 1212, by the usual rule: the
measurement (1,210.1 KB), rounded up, plus 1 KB. The target moves because a limit may not
sit above it. The owner approved the number.

**Cost accepted:** An installed app downloads up to 2 KB more. The web part of the vault
table (PR #400) adds about 4 KB and needs its own decision.

**Rejected:** Leaving the "What's new" page out of the precache, as the Compare page is. It
would free about 32 KB, but the page would no longer open offline.

---

## 2026-12-25 — Argon2id on Android is native code, through argon2kt

**Status:** Active

**Why:** The Android plan left the library to a spike (session K2-1): Bouncy Castle, which is
pure JVM, or a native one. One derivation at the account cost (t = 3, 64 MiB, p = 1) was
timed for each on two emulator images, on a GitHub runner. All three gave the same key. The
time is the first run in a new process, then the median of the next five:

| Library | Android 9 | Android 16 |
|---|---|---|
| Bouncy Castle 1.87 | 475 ms, 299 ms | 2623 ms, 1122 ms |
| argon2kt 1.6.0 (the reference C code) | 223 ms, 158 ms | 1464 ms, 234 ms |
| lazysodium 5.2.0 (libsodium) | 106 ms, 108 ms | 830 ms, 357 ms |

The Android 16 image was busy and its times are noisy. These are server processors. A phone
is slower, and none was measured. An unlock with a wrong passphrase runs two derivations.
Bouncy Castle also takes its 64 MiB from the app's Java heap, which was 192 MB on the
Android 16 image.

**Decision:** The app uses argon2kt (`NativeArgon2.kt`), behind the `Argon2Engine` interface
in `core`. `core`'s tests run on a plain JVM, which cannot load it, so they use Bouncy Castle
against the same vectors. `NativeArgon2Test` checks the native library against the web's
vectors on an emulator or a phone.

**Cost accepted:** The engine the tests in CI run is not the one the phone runs.
`NativeArgon2Test` has to be run by hand after a change to argon2kt. The library adds about
245 KB per processor type, and its two files are aligned for 16 KB memory pages, which
Google Play requires.

**Rejected:** Bouncy Castle on the phone (about twice the time, and the Java heap).
lazysodium (the fastest here, but libsodium's faster Argon2 code is for Intel processors,
which phones do not have, and it needs JNA, a second native library). Signal's `argon2`
(last released in 2020, and not aligned for 16 KB pages on x86_64).

---

## 2026-12-25 — The Android app is native Kotlin; the Capacitor wrapper is retired

**Status:** Active

**Why:** A review of the Capacitor app on 2026-12-25 found it unfit to hand out. Letter
links and sign-in redirects were built from `https://localhost`. Android backup was on,
and could copy a remembered key. No CSP applied inside the app. Exports saved nothing in a
WebView without native code. An installed APK does not update on deploy, so a migration
would break it. The owner wants a real Android app, as on iOS, and has double usage for a
week to build it with.

**Decision:** Build the Android app in Kotlin and Jetpack Compose, in `android/`, against
the same Supabase project, schema and encryption format. A plain Kotlin module holds the
crypto, the note HTML schema and the sync engine, ported from the web code with the Swift
code as a second reference. Vectors run three ways in CI. The Capacitor project is removed
from `android/`; its packages leave the web code in a later PR. Until the Kotlin app ships,
Android users install the web app from Chrome. The work starts now, beside the launch and
iOS plans. Cloud sessions may download the Android SDK. The plan is
`docs/plans/2026-12-25-android-kotlin-app-plan.md`. The cap on ACTIVE plans is four while
it runs beside the launch, iOS and vault table plans.

**Cost accepted:** Three clients. Every change to the encryption format, vault metadata,
note schema or sync rules lands three times. The owner has no Android phone; the emulator
stands in until one is bought, and no public release happens before a real-device check.
The work competes with the launch and iOS plans for one maintainer's attention.

**Rejected:** Fixing the Capacitor app (three to five weeks, still a web UI in a WebView).
A Trusted Web Activity (days of work and always current, but no Keystore-backed unlock and
not a native app). Kotlin Multiplatform shared with iOS (the Swift core exists and passes
its vectors). Waiting until after the launch and the App Store release, which this entry's
author recommended and the owner declined.

---

## 2026-12-25 — A conflict is kept until the reader settles it

**Status:** Active

**Why:** A conflict lived only in memory. "Not now", a failed attempt or a reload dropped it,
and this device's words then stayed here with nothing to send them. A choice was also written
straight to the server without checking its version, so an edit made while the screen was
open was replaced. A pin, fade or restore had a similar fault: it stored the time of the row
it got back but not the row, which hid another device's words.

**Decision:** The conflict is stored on the device, in the `conflicts` table that already
existed, with the other version still encrypted. Only the reader's choice ends it, or a push
that finds nothing left to ask. The screen opens when the conflict is found, at launch, when
the note is opened and on a manual refresh. A failed choice leaves the screen open.

A choice is queued like any other edit and the push sends it, as on iOS. If either version
changed while the screen was open, nothing is written and the newest versions are shown. If a
newer row turns up at the push, keeping this device's version asks again, and keeping the
other device's version takes the newer row.

A pin, fade or restore stores the whole row it gets back, unless this device has unsent
words. Then the push of those words finds the conflict.

A note deleted for good elsewhere while its conflict waits is not rebuilt by a queued change.

**Rejected:**
- *Keeping the change in the queue.* Every sync would raise the conflict and open the screen
  again. For a deleted note, sending the change is what brought the note back.
- *Holding back only the time after a pin.* That stops the overwrite, but this device would
  not see the other words once another note moved the pull forward.
- *Refusing a pin or fade while a conflict waits, as iOS does.* The web has no place to
  explain the refusal, and neither change touches the words.

---

## 2026-12-25 — A live edit never replaces unsent words, and a conflict needs unseen words

**Status:** Active

**Why:** On the web the conflict screen never opened. Its handler was registered once, at
startup, and the clean-up for a signed-out user removed it a moment later, before the stored
session was found. An edit made on two devices was sent over the other device's words. A
live edit that arrived over words not yet sent had the same result: it replaced them on this
device, moved the last sync time forward, and hid the clash from the push. With the screen
working, clashes that are not real would open it too.

**Decision:** Realtime does not write a row over a note with unsent words or in conflict,
whichever is newer. The push finds the clash and the reader chooses. This is what the pull
and the iPhone app already do. The hook owns the handler for as long as the app is open, and
clears waiting conflicts when the user changes.

A newer server row is a conflict only if it holds words this device has not seen, or a fade
under words written here. Words it has seen are its own, the ones the server last confirmed,
and the ones it last sent. The last one is new: `sentContentHash` is stored before each
request, because the answer can be lost after the write lands. A pin made on another device
is kept, on both sides.

**Rejected:**
- *Comparing clocks, as before.* The server's time and this device's edit time come from two
  clocks, and the newer edit is not the one to keep anyway.
- *Refusing a live row over a waiting pin, fade or restore too.* No words are at stake, and
  this device would show old text until the next event.
- *Comparing times alone to find a conflict.* An import, a pin elsewhere or a lost answer
  moves the time without changing a word.

---

## 2026-12-25 — A dropped connection never blocks a queued change

**Status:** Active

**Why:** A change whose request failed once was blocked until the reader pressed Retry.
postgrest-js does not reject on a failed request: it resolves with a plain-object error and
leaves the HTTP status on the response, so the engine could not tell a lost connection from
a refusal. Once it can, the limit of five tries would still block every waiting change
after about five minutes on a connection that is up but goes nowhere.

**Decision:** A request with no answer (status exactly 0) stays queued and does not count
towards the five tries. An answer of 408, 425, 429 or 5xx is retried and counted. Any other
error blocks at once with its code. A missing status is an unknown failure, not a dropped
connection.

The cost: a browser also reports status 0 when it may not read the answer, for example an
error page sent without CORS headers. Such a change stays pending and is tried on every
sync instead of being blocked. It is still on the device, and the sync indicator still
shows it as waiting.

**Rejected:**
- *Counting it like any other failure.* The reader would have to press Retry after a train
  tunnel.
- *Treating a missing status as 0.* An error with no status would then retry for ever.

---

## 2026-12-22 — The app-shell and precache budgets go up once, for two pull requests

**Status:** Active

**Why:** The Compare page left `main` at 284.6 KB of 285 for the app shell and 1204.7 KB of
1205 for the precache. The offline sign-out fix (PR #402) measures 285.2 and 1205.4 KB on
top of it. With the web part of the vault table (PR #400) as well, the two measure 285.7
and 1209.0 KB. Both limits were already at their targets, so there was no room to use.

**Decision** (owner approved): in `scripts/bundle-budget.json`, `appShellJs` limit and
target go 285 -> 287, and `precache` limit and target go 1205 -> 1210. Each is the
measurement with both pull requests, rounded up, plus 1 KB. The targets move because a
limit may not sit above its target.

**Rejected:**
- *Trimming older code first.* It would hold up two finished pull requests, one of them a
  bug fix, for less than 1 KB of app shell.
- *A raise in each pull request.* Two decisions and a conflict in the same lines.

---

## 2026-12-22 — Web sign-out always ends the session on this device, with or without the server

**Status:** Active

**Why:** `supabase.auth.signOut()` sends its request first and keeps the stored session if
that fails, even with `scope: 'local'`. The app ignored the error, after it had deleted the
offline notes, so an offline sign-out left the reader signed in to an empty library.

**Decision:** The app no longer calls `supabase.auth.signOut()`. `src/services/endSession.ts`
sends the sign-out for the token it holds, waits at most 5 seconds, and asks nothing when
the browser says it is offline. Then it removes the stored session itself, whatever the
answer. The result with a connection is unchanged: every session of the account ends.
Without one, only this device signs out, and the server's record of this session stays
until it expires or a later sign-out ends it. Other tabs hear of it through the `storage`
event. A refresh that was already running can store the session again; it is recognised by
its `session_id`, removed, and ended on the server.

**Rejected:**
- *Refusing to sign out while offline.* Someone leaving a shared computer must be able to.
- *Calling `signOut()` and giving up on it after 5 seconds.* It keeps running, waits for the
  auth client's lock, and ends whichever session is stored by then. The review reproduced it
  ending a new sign-in.
- *Keeping the token to end the session later.* A token kept after sign-out is what
  sign-out is meant to remove.
- *Asking before unsynced notes are deleted.* The web still does not
  (2026-12-14, iOS editing turns on for real accounts).

---

## 2026-12-22 — `/compare` is one table of popular note and writing apps, from sourced answers, outside the precache

**Status:** Active

**Why:** The owner asked for the Apple Notes comparison (`docs/reference/apple-notes-comparison.html`)
to become a page in the app that covers note and writing apps in general, so readers can judge for
themselves. That page was written from general knowledge and said so. A public page makes claims
about other companies' products, so each claim needs a source a reader can open.

**Decision:**
- One table: Yidhan and 11 other apps, 16 features, in marks alone, sized to fit a phone. The owner
  chose the apps. Below it, each app opens to its notes and sources.
- Every confirmed answer links to the page it was checked on, nearly always the maker's own. What
  could not be confirmed says "Not confirmed". `src/data/comparison.test.ts` fails on an answer with
  no source.
- One rule for all apps, Yidhan included. A device row means an app for that device, so Yidhan
  answers No for iPhone, Android, Mac and Windows until it ships there. The rows where Yidhan is
  behind stay in.
- No prices in figures: they differ by country and change often. The page links to each maker's
  price page.
- The page's chunk is not precached, and `/compare` is on the service worker's navigation
  denylist. The precache is full and nobody needs the page offline. With the denylist, its document
  always comes from the network and names a chunk the server still has. Offline, the page says it
  needs a connection.

**Rejected:**
- A first version with 24 apps, 34 features, and pickers to mark needs and choose apps. The owner saw
  it and called it overkill.
- Raising the precache budget for a page most people open once, if at all.

**Cost accepted:** the answers go out of date. `COMPARISON_CHECKED` is the date on the page; move it
only after rechecking the table.

---

## 2026-12-21 — The web reads the vault from its table, and never treats a failed read as a new account

**Status:** Active

**Why:** The encryption fields used to arrive with the session, so they were always there.
In a table they take a request, which can fail. Showing the setup screen on a failed read
would let a writer make a second key for an account that has one.

**Decision:** The account is loading, set up, not set up, or unavailable. "Not set up"
needs two answers: no row, and no key in a freshly read `user_metadata`. No row on a device
that holds a copy is reported and shown as unavailable, because rows are never deleted. An
open library never closes because a later read failed. The copy in localStorage holds only
what the server already has, is kept on lock so offline unlock works, and goes on sign-out
or account switch. An unlock waits up to 3 seconds for the current row, then uses the copy.
The store belongs to the provider and is passed to the lazy modules, so no key state sits
in a module. After a setup the web leaves the `moved` marker in `user_metadata`. Without
it, an old tab or a phone app sees a new account and makes a second key.

Size: the two account notices, the passphrase policy and the practice-notes migration load on
demand. See also 2026-12-26, "The web drops its Capacitor code".

**Rejected:**
- *Sending an unlock straight to the copy.* After a passphrase change on another device the
  old passphrase would still open this one while online.
- *Retrying a write that lost its revision.* The other device may have changed the
  passphrase. The write is worked out again from the new row, or refused.
- *Letting clients send `user_id` with the setup insert.* It would stop a write that lands in
  another account when a second tab switches the session in the milliseconds before it. The
  client checks which account the row landed in instead, so the first account is safe.
- *Loading the conflict or session-timeout dialog on demand to save more.* They guard
  unsaved work and stay in the shell on purpose.

---

## 2026-12-21 — The vault moves to its own table, in two migrations with no window for old clients

**Status:** Active

**Why:** Items 25 and 103 need a write that fails when another device wrote first, and
`supabase.auth.updateUser` has no condition. The auth server also rewrites all of
`user_metadata` on a profile change or an OAuth sign-in, so one that overlaps a vault write
can put the old vault back. The owner confirmed there are no users yet.

**Decision:** `account_vaults` holds one row per account, with the six encryption fields
under their old names. A write must send the revision it read plus one, and a trigger
refuses anything else, so a client that forgets the filter fails instead of overwriting.
Migration A copies every account and changes nothing in `user_metadata`. Migration B runs
once the new clients are live, stops if any old copy changed since, and leaves a marker so
an old client never offers setup. The iOS change lands before the first TestFlight build.
Items 25 and 103 wait for migration B. Design:
`docs/plans/2026-12-21-vault-table-design.md`.

**Rejected:**
- *A database function that updates `user_metadata` conditionally.* The auth server would
  still rewrite the column around it.
- *A two-week window with triggers that keep both places in step.* It protects people on
  old clients, and there are none. A bug in a trigger on `auth.users` could block every
  sign-in.
- *A condition on `wrapVersion`.* A new recovery key does not move it, so it could
  overwrite a passphrase change.

---

## 2026-12-20 — A remote edit that lands during a save stays on the banner and counts as stored

**Status:** Active

**Why:** Issue #380. A remote edit that reached the open note while autosave was writing
the writer's words raised the banner. The save then closed the banner. On the next
render the screen matched the saved words, so the editor counted itself clean and took
the remote text into React state, but Tiptap kept showing the writer's words. The next
keystroke saved them over the remote edit with no copy. A remount during the save lost
the writer's words the other way: the new Editor took the remote text silently.

**Decision:** A save that ends while the banner shows a version it did not cover and did
not keep leaves the banner up. It records that version as the stored text, so the words
on screen are unsaved against it. The #307 path then applies: the next save (autosave,
a keystroke, leaving, blur) keeps the remote version as "… (other device)" before writing
the writer's words. "Load changes" and "Keep mine" work as before. A remote copy that
differs from the words a queued save is writing counts as arriving over unsaved words,
also in an Editor opened while an earlier one's save runs. The effect that puts a remote
copy into Tiptap also runs when only the editor's content changes, so the clean path
never leaves React state and the screen apart.

**Rejected:**
- Keeping the banner after every save. Undo back to the saved text, with no save since,
  would keep it too. That case still takes the remote text quietly: nothing is lost.
- Putting the remote text into Tiptap after the save. The words just saved would leave
  the screen and the store with no copy.
- A new choice for the writer when both sides changed mid-save. #307 already decided
  what a save does over a version on the banner; this reuses it.

---

## 2026-12-20 — The interface sans raises the landing and precache budgets, and the precache target

**Status:** Active

**Why:** Type plan step 3 turns Commissioner on for the interface. The landing page
paints labels and "Try writing" in it above the fold, so its latin file is preloaded
beside Piazzolla's. Measured locally: the landing page total in the browser rose
157.9 -> 191.0 KB (Commissioner latin roman is 32.8 KB). Precache rose 1069.2 ->
1203.8 KB: the six Commissioner files are 132.4 KB in all. The coordinating session
raised both under the owner's instruction to complete the plan, by the rule of the
measurement plus 1 KB. The owner confirmed the numbers on 2026-12-20, shown the table:
landing limit 192, precache limit and target 1205, all six subsets kept.

**Decision:** `landingPageTotal` limit 159 -> 192; its 309 KB target is unchanged.
`precache` limit 1070 -> 1205, each the measurement rounded up plus 1 KB. The precache
target moves 1108 -> 1205 with it: the budget file's rule keeps a limit at or under its
target, so the raise cannot take effect otherwise. The owner confirmed the target too. To keep the raise small,
Commissioner ships roman only (the interface sets no italic), variable weight 400 to
700 with its flare, volume and slant axes at their defaults, in the six subsets Google
has: Latin, Latin-extended, Vietnamese, Cyrillic, Cyrillic-extended and Greek.

**Rejected:** Leaving Commissioner's Cyrillic, Greek and Vietnamese files out of the
precache. Fonts are precached and never runtime-cached (`CLAUDE.md`), so an offline
interface in those scripts would fall to the system sans while the note beside it
stays in Piazzolla.

**Rejected:** Not preloading Commissioner on the landing page. The first screen's
labels and button would paint in the system sans and swap when the file arrived.

**Rejected:** An italic file. About 130 KB more for text the interface never sets.

---

## 2026-12-20 — iOS bundles Commissioner for the interface, not the system font

**Status:** Active

**Why:** The type plan of 2026-12-19 left the interface font on iOS open. The owner
chose the plan's recommendation: bundle Commissioner, so the iPhone app and the web set
buttons, tags, dates and settings in the same sans and read as one product. SF would
have cost nothing to ship, but it is the font every other iOS app uses, and the owner
asked for a look other apps do not have. Commissioner's lowercase (0.496 em) sits level
with Piazzolla's (0.487), so a date beside a title needs no size correction; SF's does
not match it as closely.

**What it costs:** two faces, regular and semibold, roman only, 175 KB each, with
Latin, Vietnamese, Cyrillic and Greek. Commissioner's line (1.22 em) differs from the
serif's set line, so every SwiftUI font now carries its family (`AppFont`) and sets its
own line with it; a single line height for the whole app, as before, would have cut the
sans to 1 em.

**Rejected:** SF for the interface (above). Commissioner with its flair or volume axes
moved off 0: the plain design is the one the web trial measured. Medium (500) for
controls: the bundle keeps the two weights the app already used, and semibold stands
in for 500 as it did with the serif.

---

## 2026-12-19 — Notes are set in Piazzolla and the interface in Commissioner; Newsreader goes

**Status:** Active

**Why:** The owner was still not satisfied with the fonts and wanted a look other apps
do not have that is easy to read on laptops and phones. Newsreader's lowercase is 0.426
of the point size, which is why small text read small (2026-12-16). Measured the same
way, Piazzolla is 0.487 and Commissioner 0.499. A trial on the real app, with the fonts
laid over `/demo`, showed dates, tags, counts and toolbar labels clearer in a sans than
in any serif tried. The owner chose the pairing from those screens.

**Decision:** Words the writer wrote, and headings, are Piazzolla. Words you press or
scan are Commissioner. Newsreader is removed completely and is not kept as a
writing-font choice. Piazzolla covers Cyrillic and Greek, so Literata's fallback files
go; Literata stays as a writing-font choice. Courier Prime and the Fraunces wordmark do
not change. Dates lose their italic. The order of work and the surface-by-surface split
belong to `docs/plans/2026-12-19-notes-serif-and-ui-sans-plan.md`. Its first step ships
Piazzolla alone, still one serif, so the work can stop there if the sans disappoints.

**Rejected:** Piazzolla for every word. It fixes note text, but small labels stay a
serif at 12 to 14px.

**Rejected:** Petrona, Labrada and Alegreya. Their lowercase is 4 to 7% taller than
Newsreader's, too little to matter.

**Rejected:** Bitter and Charter, which are common, and Besley, which is 23% wider than
Newsreader and costs words per line on a phone.

**Rejected:** Faustina for notes. As narrow as Newsreader and taller, but quieter than
Piazzolla.

**Rejected:** Atkinson Hyperlegible Next, Inclusive Sans and Golos Text for the
interface. Atkinson's zero has a slash; the other two are wide enough to wrap a line on
a phone.

**Rejected:** Keeping Newsreader as a writing-font choice. It costs about 81 KB of
precache for a font the app is leaving.

---

## 2026-12-19 — Up to four plans may be ACTIVE while the type plan runs beside launch and iOS

**Status:** Superseded by "The cap on ACTIVE plans is four, and comes down to one" (2026-12-27)

**Why:** The launch plan and the iOS SwiftUI plan are both ACTIVE and neither is ready
to close. The owner accepted the type plan the same day and wanted it started at once.
Its web steps touch fonts, tokens and the landing shell; the launch and iOS plans do not
wait on it.

**Decision:** `MAX_ACTIVE_PLANS` in the pre-commit hook is 4. Three plans are ACTIVE;
the owner asked for four, which leaves one slot free. The cap comes down by one as each
plan closes, back to one.

**Rejected:** Holding the type plan as a PROPOSAL until a slot freed. The work is
independent, and the owner did not want to wait.

---

## 2026-12-19 — The web editor keeps another device's edit as a new note before saving over it

**Status:** Active

**Why:** Issue #307. When the open note had unsaved words and another device's edit
arrived, the editor showed "Updated on another device". Autosave fired about 800 ms later
and wrote the screen over that edit, and the banner closed. Leaving the note or blurring
the editor did the same. No copy was kept. Holding autosave until the writer chooses
would leave their words only in memory, which is worse.

**Decision:** `performSave` in `Editor.tsx` is the one path for autosave, leave, blur, the
checkpoint and the page-hide flush. Before it writes the writer's words, it keeps the
banner's version as a new note titled "… (other device)". It uses the same encrypted
create as "Load changes" (`keepReleasedDraft`). The writer's words then go into the open
note and the banner closes. The other device's text sits in the library, and a toast says
so. This is how conflict resolution keeps the losing side. If the copy fails, nothing is
written and the save fails with the words on screen.

**Rejected:**
- A base check in the offline store, as iOS does: there, `applyEditorSave(basedOn:)`
  records a conflict when the stored copy is not the one the words were based on. The web
  store has no save-with-base path. Adding one touches `offlineNotes.ts` and the
  conflict flow, and the Editor already holds the version on the banner.
- Keeping the banner up after the copy. "Load changes" would then make a third version,
  and the writer would have two copies to sort out.
- Pausing autosave while the banner is up. The words would live only in memory.

---

## 2026-12-19 — Two bundle limits rise once, on main, ahead of five open PRs

**Status:** Active

**Why:** `main` sat exactly on two size limits: 283.9 KB of 284 for the app shell, and
1091.0 KB of 1091 for the precache. Any PR that added web code or a release note failed
`fast-checks`. Five PRs were open at once (#379, #381, #382, #383, #384). Three of them
each raised the limits in their own commit, with their own entry here, and would have
conflicted with each other at merge. One, an iOS PR, failed on its release note alone.

**Decision:** The owner approved one raise on `main`, before the PRs merge. The PRs drop
their own raises and rebase.

- `appShellJs.limitKB` goes from 284 to 285, its target. #379 and #382 together measure
  about 284.4 KB.
- `precache.limitKB` goes from 1091 to 1094. All five together measure about 1092.2 KB;
  that rounds up to 1093, plus the usual 1 KB of headroom. The target stays 1108.

The app shell now has about 0.6 KB left under its 285 KB target. The next change to the
shell needs a trim or a decision on the target; the limit cannot rise again without one.
If the batch lands smaller than estimated, the precache limit drops to the measurement
plus 1 KB.

**Rejected:** Letting each PR carry its own raise. Three entries for one decision, three
conflicts in the same lines, and a limit that depends on merge order.

**Rejected:** Trimming instead. `main` had 0.1 KB of headroom, less than any of the fixes,
and one failure came from a release note with no code behind it.

---

## 2026-12-19 — The rest of the iOS editor and iOS backups start now, not after the App Store

**Status:** Active

**Why:** Items 171 (the rest of the editor schema) and 173 (backups, Markdown and account
export) were gated on the app being in the App Store. The App Store release waits on the
Apple Developer Program, which the owner put off (2026-12-14). Every other build session
in the iOS plan has landed, so the gate left the iOS work idle. Meanwhile a note with a
link, a quote or a code block still opens read-only on the phone.

**Decision:** The owner lifted the gate on 2026-12-19. Items 171 and 173 move from
`docs/roadmap.md` into the iOS plan and start now. They do not block item 105: when the
membership arrives, the first App Store build ships with whatever has merged. The fidelity
rule does not change: a note the editor cannot keep byte for byte still opens read-only.

**Cost:** More to check on a real iPhone before the release, and the owner's list of
device checks grows with each PR.

**Rejected:** Waiting for the App Store, as first planned. It leaves the iOS work stopped
for a reason that has nothing to do with the code.

**Rejected:** Making 171 and 173 release blockers. The release should not wait on them.

---

## 2026-12-19 — Yidhan is for general writing and note taking, not one kind of writer

**Status:** Active

**Why:** `PRODUCT.md` named the audience as reflective writers and minimalist
professionals, roughly 25 to 50, writing for personal reflection. The owner's daughter, a
student who writes in Google Docs, suggested making the app friendly for high-school and
college students. Under the old audience that was a positioning question before it was a
feature list: students were outside it, so every student feature had to argue its way in.
The owner decided the audience was too narrow.

**Decision:** Yidhan is a general-purpose app for writing and taking notes. `PRODUCT.md`
now names anyone who writes things down and wants them private, students included, with no
age range and no one kind of writing assumed. What defines the audience is how they want
to work: calm, quick to capture, loosely organised, any device.

General purpose is the range of writing, not the range of features. This entry changes the
audience only. The hard constraints, the product principles and the permanent non-goals
are unchanged: it is still one person's app, the server still cannot read a note, and
restraint is still the product.

**Rejected:** Keeping the narrow audience and pitching only to the students who already
fit it, the essay and journal writers. That was the agent's recommendation; the owner
chose the wider audience. Rebuilding the app around students: the request was general
purpose, and a student edition would be a second product.

---

## 2026-12-17 — The landing page proves the privacy claim, on a split sheet

**Status:** Superseded by 2027-01-01 — The landing page is one note, followed down the page

**Why:** The owner wanted more sign-ups and a design that could only be Yidhan's, and said
the copy still read as written by an AI. The page was a centred headline over a product
card, its headline used "calm", a word `DESIGN.md` bans, and sign-up was one small button
under the sample note. It asserted encryption and never showed it. The owner compared the
live page and a mock-up side by side and chose the mock-up.

**Decision:** The headline is "Write anything. We can't read it." Each sentence sits over
one half of a leaf-corner sheet: the visitor's note, and our copy of it. The note is a
real text box. Typing encrypts it on the page with Web Crypto, in the format a synced note
uses, with a key made there and thrown away. Below it: the library with a note open on a
phone, six plain facts in place of the feature grid and FAQ, then a horizon with the
logo's sun half set, and deep green ground holding what we can and can't see, sign-up and
the footer.

What is typed goes with the visitor. "Try writing" becomes "Keep writing" and opens the
words as a Practice Space note; "Create an account" saves them the same way first, so the
existing migration carries them into the account. Nothing is stored before that click.

This reverses three earlier choices. The headline leads with privacy, though its first two
words are still about writing. The first screen holds a text box, which 2026-09-10 rejected
because a text box shows nothing the editor does not; here it shows the encryption. And
marigold gains a job: the logo's sun, drawn large, twice on this page only.

**Rejected:** A first version of the same hero with rules and text blocks below it: it
never showed the app. Loading the real editor in the hero: it would pull Tiptap into the
public shell. Saving on each keystroke: a visitor who only plays with the box has not
asked us to keep anything.

---

## 2026-12-16 — Nested lists and checklists come before the App Store release

**Status:** Active

**Why:** The v1 editor opens a note read-only when it holds anything outside its subset
(2026-12-11). On a real phone, the owner's own to-do note opened read-only because of one
list inside a list. Indented lists and checklists are common in everyday notes, and a
to-do list that cannot be ticked off on a phone is a gap a first user would meet.

**Decision:** Editing nested lists and checklists is split out of item 171 as item 178,
and lands before the App Store release (105). The rest of 171 still waits until after it.
The fidelity rule does not change: a note with anything the editor cannot keep exactly
still opens read-only.

**Cost:** The release moves back by this work.

**Rejected:** All of 171 before the release. It delays the release for formatting that is
less common in short notes and can still be read on the phone.

**Rejected:** Leaving lists until after the release, as first planned.

---

## 2026-12-16 — iOS draws its own PDF for sharing and printing

**Status:** Active

**Why:** The iPhone app could share a note only as a letter. People also need a file, a
printout or plain text. All three are readable copies that leave the encrypted app, so
where the bytes go and when the screen closes matter as much as the layout.

**Decision:** The app lays the note out itself with TextKit, from the parsed note, and
makes one PDF in memory. Share as PDF and Print use the same file. The menu says these
copies are not encrypted. The app writes no file, and a lock closes the share sheet, the
print panel and anything opened from them.

**Rejected:** Loading the note's HTML in a web view and printing that. It needs less
layout code, but it gives untrusted note HTML a browser engine with network access, and
the app has none today.

**Rejected:** Printing the note screen's own view. It carries the theme, Dynamic Type and
a phone's width, and breaks lines across pages.

**Rejected:** Markdown in the same menu. It is part of roadmap item 173, with backups and
account export.

---

## 2026-12-16 — iOS sets Newsreader larger instead of changing the font

**Status:** Active

**Why:** A UI designer found the iPhone app hard to read and said its font was better
suited to print. Measured, Newsreader's lowercase letters are 0.426 of the point size
and SF's are 0.526, so they are about 19% shorter. The app used Newsreader at iOS's own
sizes: note text at 17pt read like SF at 14, and dates and tags at 13pt like SF at 10.5.
The smallest text was also in the lightest grey.

**Decision:** Every Newsreader size on iOS goes up by about 2pt, small text moves from
`textTertiary` to `textSecondary`, and wrapped hints get more line spacing. The owner
chose this from screenshots of three versions. The font, and the rule that there is no
sans-serif, do not change. The web is unchanged: its note text was already about 19px.

**Rejected:** SF for settings, buttons, dates and tags, with Newsreader kept for notes
and titles. Settings was the easiest to scan that way, but it reverses the one-serif
decision (2026-11-09) for one person's comment. It is the next step if small text is
still reported as hard to read at the new sizes.

**Rejected:** Replacing Newsreader. The complaint was mostly about size, and the font
carries much of the app's character.

**Rejected:** Darkening `textTertiary` itself. The web shares the token, and disabled
controls need a grey lighter than the text around them.

**Erratum 2026-12-19:** The font does change. Piazzolla replaces Newsreader and the
interface moves to a sans (entry of 2026-12-19). The sizes raised here are revisited
for Piazzolla, whose lowercase is 14% taller.

**Erratum 2026-12-20:** The sizes went back to their values before this entry (note
text 17, previews 15, dates and tags 13), because Piazzolla's lowercase is taller. The
owner chose them from simulator screenshots. Lines are set to the height Newsreader
gave them at the old, larger sizes, because Piazzolla's own line is 42% taller. The
`textSecondary` rule and the extra spacing on wrapped hints stay.

---

## 2026-12-15 — iOS Lock now keeps the Face ID key

**Status:** Active

**Why:** With Face ID on, the owner still landed on the passphrase screen. The cause was
the library's padlock, Lock now: it deleted the Face ID key, as the web's manual lock
clears the remembered key, so the next unlock needed the passphrase. On a phone the
padlock reads as the way to put the app away, and it quietly cost Face ID each time.
The entry below had rejected keeping the key across Lock now earlier the same day.

**Decision:** On iOS, Lock now wipes the vault keys from memory and keeps the Face ID
item, as auto-lock does. With Face ID on, the next unlock is a glance. Face ID does not
start by itself right after Lock now, while the app is still in front; it starts on the
next return to the app, or on a tap. The item is still deleted by sign-out, a passphrase
change (the re-wrap, or a stale `keyCheckVersion` found at unlock), a changed set of
faces, and turning the setting off. The web is unchanged: its manual lock still clears
the remembered key.

**Rejected:** Keeping the web's behaviour on iOS (the padlock became a trap for the
reader who turned Face ID on). Removing or hiding the padlock (locking on purpose is
still wanted, and with Face ID on it now costs a glance). Starting Face ID the moment
Lock now is tapped (it would unlock again at once, with the phone in the same hand).

The trade: anyone who can pass the phone's Face ID can open the notes after Lock now.
With Face ID on, that was already true after auto-lock, and turning it on asks for a
phone no one else uses.

---

## 2026-12-15 — iOS Face ID starts by itself, and a passphrase unlock asks once to turn it on

**Status:** Active

**Why:** The owner typed the passphrase on every open of the iPhone app and asked why
Face ID was not enough. Face ID unlock existed (item 106) but was off until turned on in
Settings, which nothing pointed to, and even when on it waited for a tap on the unlock
screen. Most iPhone apps scan the face as soon as their lock screen appears.

**Decision:** Face ID starts by itself once each time the unlock screen is reached at
launch or after auto-lock, when the app is in front. Not after Lock now (which deletes
the key, as before), not on the recovery-key form, not during a lockout, and not again
after a prompt that was cancelled or failed: the reader taps from then on. After a
passphrase unlock with the setting off, on a phone that can use Face ID, the app asks
once, "Use Face ID next time?". Yes turns the setting on through the same path as
Settings (prompt, fresh read, key check). Either answer is remembered per account on the
device and the question is not asked again. A lock while it is up drops it unanswered,
so it is asked at the next passphrase unlock.

**Rejected:** Face ID on by default (it stores the vault key behind the phone's
biometrics, which suits only a phone no one else uses; the reader should choose).
Keeping the key across Lock now (Lock now means "ask for the passphrase", as on the web,
where a manual lock clears every stored key). **Erratum 2026-12-15:** reversed the same
day; Lock now keeps the key on iOS (see "iOS Lock now keeps the Face ID key", above). Asking after every passphrase unlock until
the reader says yes (nagging).

---

## 2026-12-15 — iOS library: cards by default, and the controls at the bottom

**Status:** Active

**Why:** The owner found the iOS library plain next to the web. It had list rows only:
the iOS plan chose "a native list is the natural default on iPhone". The leaf-corner card
is where the web's library gets its look, so without it the iOS library read like any
notes app. The owner also asked for New note and the tags within reach of the thumb.

**Decision:** The iOS library shows cards by default, one column on a phone, with List as
the other choice. The card follows the web's: card colour with the faint green at the
foot, hairline, the leaf corner, a slight shadow in light and none in dark, a 20pt
semibold title, up to five lines of preview, two tag names and `+N`, the date. Search
results and locked notes take the card's sheet in card view. The choice is a View menu
at the top left, where New note was. It is stored per account on the device under the
web's key, `yidhan-<userId>-library-view`; an unknown value reads as cards.

New note, search and the tag words move to the bottom. From iOS 26 search and New note
share the bottom toolbar row and the tags sit above it, so the controls take two short
rows. Before iOS 26 the bottom search placement does not exist: search stays at the top
and New note sits alone at the bottom right.

**Rejected:** List as the iOS default (the plan's choice; it left the library without
the product's look). The web's Arrange row on iOS (a phone has no room for three choices
above the notes, and only View is wanted now). A card preview longer than the row's 160
characters (the card shows the same preview text; a longer one is a change to
`NotePreview` for later). New note on its own row under the tags (two rows of controls
where one fits).

---

## 2026-12-14 — iOS editing turns on for real accounts, and sign-out asks first when the phone holds unsent work

**Status:** Active

**Why:** From 2026-12-14 the owner runs the app on their own iPhone with their real
account. Until then, editing on iOS was on only for one configured test account. That
gate existed so that no early build left queued edits on a real account before the
uploader (168) was done. 168 is on `main`.

On 2026-12-14 the owner chose to turn editing on with most of the two-device test in
`docs/setup/ios-build.md` still owed. The owner reports that the offline-edit case passed
on their iPhone; no date or build was recorded for it. Not run, deferred by the owner on
2026-12-14: both sides offline (the conflict screen), realtime, the "first real server"
items including a lock mid-sync and the account switch, and the device-only file
protection check. They stay owed.

On iOS, sign-out deletes the local store. With editing on, that would discard words not
yet sent, and words still on screen, with no warning. `CLAUDE.md` says never to discard
words to reach a clean state.

**Decision:** Turn `EditingPermission.realAccountsMayEdit` on, so every signed-in account
edits and syncs. The test-account setting stays, so the switch can be turned off again.
The reader's own sign-out first saves the open note screens. It then counts the notes
this phone holds that the server does not: a queued write, a conflict or a kept draft.
The count reads only the signed-in account's own files, with no key. When there are any,
or the count cannot be read, it asks before deleting. Cancel is the default and changes
nothing. With nothing unsent it signs out at once. A session the server refused, and
account deletion, sign out without asking, as before.

The web still signs out with no confirmation. This is a known difference between the
two apps, not a task.

**Rejected:** Keeping editing to the test account until the App Store build. Matching
the web and signing out with no question. A "sync first" flow at sign-out: offline is
the common case there. Keeping the local store across an explicit sign-out: another
person who signs in on the phone must find nothing of the last account. Holding the
switch until every case of the two-device test had passed: the owner chose to use the
app on their own phone first. The cases are covered by the package tests and the
simulator self-checks, not yet by a real phone against the real server.

## 2026-12-14 — The Apple Developer Program waits until the owner has test-driven the app

**Status:** Active

**Why:** The owner wants to use the iOS app themselves before joining the program
($99 a year, per the iOS plan). Until then a build reaches their phone through a free
Personal Team install from Xcode, as decided on 2026-12-13. Most of the plan can be
built and checked without the membership.

**Decision:** Do not apply yet. Sign in with Apple (169-3), the Apple token exchange and
revocation (169-4), TestFlight, and the App Store submission (105) wait. The parts of
105 that need no account are done now: the privacy manifest, checked in CI, the privacy
label answers, the export compliance facts for the owner to decide on, a review-notes
template, and the iOS device checklist (`docs/setup/ios-app-store.md`,
`docs/setup/ios-device-checklist.md`).

**Rejected:** Applying now, before the owner has used the app. Leaving all of 105 until
the membership, which would leave the manifest and labels to be found and fixed on the
day of the first upload.

## 2026-12-13 — Not every change needs a PR; the route is chosen by area

**Status:** Active

**Why:** `CLAUDE.md` sent all feature work through a branch and a PR. The iOS plan is
about 30 sessions of work. A PR and a review round for every screen costs more than it
finds, and nothing under `ios/` reaches a user until the owner uploads a TestFlight
build. The owner's other project, Inbax, already chooses the route by area and asked for
the same here.

**Decision:** Three routes. Docs, copy, CSS, tests and small fixes go direct to `main`.
Medium changes outside the risky areas go direct after one diff review by a model that
did not write them. Encryption, sync, auth, sharing, migrations, the service worker, CI,
dependencies, new surfaces, the web and iOS contract, and anything over about 500 lines
go through a branch and a PR. Another review round is owed only when the last one found
something a user could hit in normal use. The iOS plan carries a table of sessions, PRs
and models per milestone.

**Rejected:** A PR for everything (the cost above). Direct to `main` for everything (a
defect in encryption, sync or auth is silent and reaches stored data). Taking Inbax's
standing permission for an agent to merge its own PR in the same change: merging stays
an explicit request here.

## 2026-12-12 — Focus mode fills the window, with long lines, and two more writing fonts

**Status:** Active

**Why:** The owner compared Yidhan with iA Writer and asked for five things: counts for a
selection, a choice of writing fonts, paragraph dimming, print to PDF, and a focus mode
that uses almost the whole window.

**Decision:** In focus mode the sheet loses its edges and the text runs the width of the
window less a margin, whatever the Page width setting says. Every block but the current one
is dimmed, and the vignette is gone. Settings → Editor offers Newsreader, Literata or
Courier Prime for the note body. Courier Prime was for code and the recovery key only, and
Literata for Cyrillic and Greek only; both are now also writing fonts by choice. There is
still no sans-serif. Literata's latin files are a separate family, so text in the default
font never fetches them. They are precached like every font, which raises
`precache.limitKB` from 1015 to 1091. The target is unchanged.

**Rejected:** Holding focus mode text to 75 to 80 characters a line, which was
recommended: at a 1440px window the lines are now about 160 characters. The owner chose
width. Literata's latin-ext files: they would take the precache past its 1108 KB target,
so accented letters outside latin-1 show in Newsreader.

---

## 2026-12-12 — Two bundle limits rise for the design review work

**Status:** Active

**Why:** PR #327 failed `fast-checks` on two size budgets. Built with a Sentry DSN as CI
does, main measured 279.7 KB for the app shell and 1008.2 KB for the precache. The
branch measures 282.9 KB and 1013.1 KB. The growth is about 3.1 KB gzip in the library
chunk (the list row, the shared card and row hook, first-line titles, focus return, the
empty-search actions), 0.6 KB of release notes, 0.4 KB in the Editor chunk and 0.3 KB of
CSS. It is about 1,100 net new lines of library code. No leftover or duplicated code
was found, so no trim recovers 1.9 KB without dropping a feature.

**Decision:** Raise `appShellJs.limitKB` from 281 to 284 and `precache.limitKB` from
1009 to 1015 (measurement rounded up, plus 1 KB). Both targets are unchanged. The app
shell is now 2.1 KB under its 285 KB target, which is the promise: the next library
feature will need a trim or a decision on the target. Raised in its own commit, by the
agent that fixed the CI failure, so the owner can confirm or drop it at review.

**Erratum, 2026-12-12:** The owner confirmed the raise the same day.

**Rejected:** Loading the list row lazily (it would cut about 1 KB from the shell and
nothing from the precache, and a reader who chose the list would see the library paint
twice). Dropping a feature the owner agreed the same day. Raising the 285 KB target.

## 2026-12-12 — The list view is an option in the Arrange row, and rows are not small cards

**Status:** Active

**Why:** The owner chose to build the design review's Folio idea as an option, with
cards as the default. That is roadmap item 30, pulled forward ahead of its gate ("start
when the cohort asks for one") on the owner's call.

**Decision:** The switch is `View [Cards] [List]` in the Arrange row, beside "Chapters
by" and "Notes by", in the same plain-text style. The roadmap said "toggle in header";
the Arrange row is where the library's other display choices already are, and the
header has no room on a phone. The choice is remembered per user, per device, and an
unknown stored value falls back to cards. The Practice Space has the switch too, with
its own key.

A row is one line: title, plain preview, one tag, date. It has no card fill, shadow or
leaf corner. It shares the card's preview, title-escaping, delete and focus code, so
the two cannot drift. Rows have no swipe to pin: on touch the pin button is always
visible instead. Rows show one tag name and `+N`, where cards show two. There is no
keyboard shortcut for the switch.

**The 2,000-note check is weaker than the roadmap asked for.** Item 30 said "2,000
notes render without jank", proved by the item 80 fixture. That fixture does not exist
yet. What ships is a unit test that 2,000 notes in list view mount 20 rows at first.
Nobody has timed a real browser. Item 99 (virtualize the list) still stands.

**Rejected:** Rows as the only layout. A toggle in the header. Swipe to pin on rows
(a second gesture surface to keep correct, for an action one tap away). Multi-select,
which stays roadmap item 98.

## 2026-12-12 — A new note starts in the body, and an untitled note shows its first line

**Status:** Active

**Why:** A new note opened with the caret in the title. A thought caught in a hurry had
to get past "Untitled" first, and a note saved without a title showed as "Untitled" on
its card, which says nothing about it. The product's second success criterion is that a
thought lands before the impulse passes. The design review of 2026-12-12 raised it and
the owner agreed.

**Decision:** A note opens with the caret in the body, a blank note included. The title
is optional. ArrowUp on the first line of the body moves to the title, and Enter in the
title moves to the body, so the keyboard reaches both. A note with no title shows the
first line of its body as its card title, cut at a word end near 80 characters, and the
preview starts at the second line. This is display only. Nothing is written into the
title, the encrypted payload or the sync queue, so an untitled note stays untitled on
every device and in every export. The iPhone app should match.

**Rejected:** Writing the first line into the title on save (it changes the writer's
note, and every device would then disagree about whether the title was typed). Keeping
"Untitled" on the card while moving the caret (the card would still say nothing).
Leaving the caret in the title.

## 2026-12-12 — The library after the design review: full pinned cards, readable previews, a way out of an empty search

**Status:** Active

**Why:** The owner went through the rest of `docs/reviews/2026-12-12-ui-ux-review.md`
one finding at a time. `docs/reviews/2026-12-12-ui-ux-review-outcome.md` lists every
finding and what was decided. These are the library decisions.

**Decision:** Pinned notes are full cards in the same grid as every other chapter, at
every pin count. The compact pinned row is gone: one small card alone in a wide row
looked less important than the notes below it. A long preview ends on a full-contrast
line with an ellipsis, after five lines; the fade made real words unreadable. A search
with no results says "No matching notes" and offers "Clear search", and "Search all
notes" when a tag filter is on, which drops the filter and keeps the query. Coming back
from a note opened from a card puts keyboard focus on that card. A screen reader hears
the result count once typing stops. The Practice Space no longer gives new visitors a
pinned welcome note; a visitor who has one keeps it.

Two wording choices go with these. The Share as letter dialog leads with who can read
the link, and "Revoke" is "Stop sharing". The export menus say that exported files are
not encrypted.

A list view, one line per note, will be built as an option with cards as the default.
That pulls roadmap item 30 forward on the owner's call, ahead of its gate.

**Rejected:** A wide spread for a single pinned note, as the review's Folio design drew
it (the owner chose a normal card). Keeping "No thoughts found" with the new actions.
Rows as the only library layout. The review's other two designs, a large page title,
the notice beside "Try writing", new sync wording and a user study: reasons are in the
outcome file.

## 2026-12-12 — Trial: a bare marigold bookmark for pinned notes, and the landing sample opens the note it shows

**Status:** Active (trial)

**Why:** An outside design review (`docs/reviews/2026-12-12-ui-ux-review.md`) drew the
pinned mark as a plain marigold bookmark, and found that the landing sample shows a
caret, "Add tag" and "Saved here" but opens a blank note when tapped. The owner asked
to try both before deciding.

**Decision:** Two trials, each small enough to undo.

The pinned mark is a bare marigold bookmark with a notched foot, where the pin button
sits. The disc and the deep-green bookmark are gone. The known cost: marigold is 2.11:1
on the white card, under the 3:1 a graphic needs, where the disc design carried the
meaning in deep green. On the dark card it is 7.15:1. The shape and the button's name
carry the meaning in light. If the trial ends, the disc of 2026-11-11 returns.

The overlay on the landing sample opens that same note in the Practice Space, with the
caret at the end of its text. It is a link, not a button, so a modified click behaves
like one. The page still shows a picture of the editor and holds no editor of its own.
Every "Try writing" button still opens a blank note.

**Rejected:** A live editor in the hero: the reasons of 2026-09-10 stand, and it would
pull the editor into the public shell. Renaming "Try writing" to "Start a blank note",
which the review proposed: the buttons already do what they say. For the pin, a darker
marigold that reaches 3:1 on white: it stops being the logo's colour.

**Erratum 2026-12-17:** The landing half of this trial is over. The sample sheet it
describes was replaced by the split sheet (entry of 2026-12-17). Each sample card still
opens the note it shows. The bookmark trial is unchanged.

## 2026-12-12 — The Practice Space shows one account invitation, and its search takes a second row below 1024px

**Status:** Active

**Why:** The same review found the Practice Space header overlapping itself. At 768px
the search box covered the "Practice space" label and part of New note. After a draft
was saved, the header's "Create an account" link appeared beside the ribbon that says
the same thing, and the overlap lasted to about 950px. Automated accessibility checks
passed on that screen; they do not test for overlap.

**Decision:** Row 1 of that header holds the logo, the label, New note, the theme
switch, Sign in and sometimes the invitation: about 740px. Search needs about 280px
more. So in the Practice Space search joins row 1 only from 1024px, and has its own row
below that, as on a phone. The signed-in library keeps its 640px switch: its row is
shorter and fits.

One invitation shows at a time. While the ribbon is up, the ribbon carries it. Once it
is dismissed and there is practice work to keep, the header link carries it from 768px,
and a line under the tag row carries it below that. This narrows the earlier choice to
put the invitation in the header (item 46): it is in the header once the ribbon is
gone. With the ribbon dismissed and nothing to keep, no invitation shows, because there
is nothing to keep. A Playwright spec checks that no two header controls overlap from
639px to 1280px, in fresh and edited states.

**Rejected:** Shrinking the search box to fit row 1 at tablet widths (under about 250px
it is too short to read a query in). Moving the switch to 1024px for every header (the
library does not need it). Keeping both invitations and hiding one by width only (they
still showed together on a wide screen).

## 2026-12-12 — The editor header names the way back, and Delete moves into the Note actions menu

**Status:** Active

**Why:** The same review found that Delete was a standing icon in the editor header
while the named way back, "Return to notes", sat below the sheet. The logo and Escape
also went back, but nothing in the header said so. The destructive action was easier to
find than the exit.

**Decision:** The header has a "Notes" action with a left arrow. It runs the same
save-then-leave path as the logo and "Return to notes": a failed save keeps the note
open with its words, Retry and Copy. Delete is the last item in the header menu, after a
divider, in the destructive text colour. The confirmation dialog is unchanged.

The menu is renamed from "Share and export" to "Note actions", because it now holds
Delete and a reader looking for Delete would not look under the old name. Its icon
stays the share glyph.

Below 640px the logo is hidden in the editor and Notes takes its place. The row cannot
hold the wordmark, Notes, the save status, the menu, the theme switch and the avatar at
320 or 390px.

**Rejected:** Keeping the logo on phones (something else in the row would have to
shrink: an icon-only save status or a shorter wordmark). Naming the menu "More" (vague,
and the toolbar already has "More editor commands"). A "⋯" icon for it (two "⋯" buttons
on one phone screen). Removing the footer's "Return to notes" (it is where the reader
is when they finish a long note).

## 2026-12-11 — Note titles are plain text, not sanitized HTML

**Status:** Active

**Why:** `validateNoteTitle` ran every title through DOMPurify with no allowed tags.
DOMPurify returns serialized HTML, not text. A title with a `<` was stored with
entities (`a < b & c` became `a &lt; b &amp; c`, shown that way on the card) or lost
its end (`if a<b then` became `if a`). The comment on `htmlToPlainText` said it
decoded entities; it did not. The iOS app would have had to copy this with a
browser-grade HTML tokenizer (roadmap 174, gating iOS 165).

**Decision:** A title is plain text. It is trimmed and checked against 200 UTF-16 code
units, then stored as typed. Every surface renders it as a React text node or escapes
it once (`escapeHtml`, `highlightSearchText`). `htmlToPlainText` now really decodes, by
reading the text out of DOMPurify's sanitized fragment; its output is text and must be
escaped before any innerHTML. Titles already stored with entities are left as they
are: titles are encrypted, so the server cannot rewrite them, and decoding on read
would also change a title where someone typed `&amp;` on purpose. Those titles show as
they did before; editing the title once fixes it.

**Rejected:** Keeping DOMPurify and decoding after it (two transforms where none is
needed, and the stripping still deletes text after a `<`). Decoding stored titles on
read (cannot tell entities DOMPurify added from entities a user typed).

## 2026-12-11 — iOS v1 reads without writing, and leaves backups for later

**Status:** Active

**Why:** The second review of the iOS plan (Fable and Codex,
`docs/reviews/2026-12-11-ios-plan-review.md`) found that the web writes account
metadata and notes during plain unlock and load: a legacy key-check upgrade, expired
trash cleanup, and the re-wrap a recovery-key unlock needs. A "read-only" first build
that copied those paths would write before the write rules were ported. It also found
that the `.yidhan` backup format and the four export formats were promised but not
specified.

**Decision:** Milestone 166 unlocks by passphrase only and makes no writes, proved by a
test over a recording client. Recovery-key unlock, migration and the key-check upgrade
move to 169, behind the ported metadata write rules. iOS v1 exports Library JSON v1
only. The backup envelope goes into the encryption contract and its vectors now;
creating and restoring backups, Markdown and account export on iOS are item 173, after
the App Store release. The estimate moves from 8 to 12 weeks to 11 to 16.

**Erratum (2026-12-11):** "iOS v1 reads without writing" in the title means milestone
166. Later v1 milestones write.

**Rejected:** Backup creation and restore in v1 (a second passphrase flow and a 50 MiB
file path for a phone whose notes already live on the server). Dropping backups from
the contract (the format would drift before #173 starts). Keeping recovery-key unlock
in 166 with a single allowed write (one exception makes "no writes" untestable).

## 2026-12-11 — The iOS app is native SwiftUI, not a Capacitor wrapper

**Status:** Active

**Why:** The maintainer wants a real iOS app and wants to learn native iOS
development by building it. The Capacitor proposal of 2026-12-10 kept one codebase
but would have shipped the web UI in a WebView, with the editor's keyboard behaviour
in WKWebView still unproven.

**Decision:** Build the iPhone app in SwiftUI (iOS 17 and later), in `ios/` in this
repo, against the same Supabase project, schema, RLS and encryption format. A Swift
package, `YidhanCore`, reimplements the crypto, the note HTML schema and the sync
engine. Golden vectors generated from the web code, and from the Swift code, run in CI
in both directions. The native editor opens a note read-only when its HTML does not
round-trip exactly, and never saves it. v1 edits a subset of the schema (paragraphs,
headings, lists, bold, italic); notes using anything else open read-only until item
171 adds the rest. Face ID unlock (item 106) is in v1. Sign in
with Apple is in v1 on iOS and on the web. Roadmap item 84 (the Capacitor keyboard
spike) is dropped; item 105 now means the SwiftUI app on the App Store. The plan is
`docs/plans/2026-12-11-ios-swiftui-app-plan.md`.

**Cost accepted:** Two clients from now on. Every change to the encryption format,
vault metadata, note schema or sync rules has to land in both, and the iOS work
competes with the launch plan for one maintainer's time.

**Rejected:** The Capacitor wrapper (one codebase, about two months, but a web UI in
a WebView and no native learning). A hybrid of native screens with the web editor in a
WebView (the maintainer chose fully native; it also keeps two UI stacks inside one
app). SwiftData for the local store (migrations and queries too opaque for a sync
queue that must not lose work; GRDB instead)). The full editor schema in v1 (nested task lists
and code blocks are most of the editor's risk; the subset ships weeks sooner).

---

## 2026-12-11 — Two ACTIVE plans while the iOS app is built

**Status:** Superseded by "The cap on ACTIVE plans is four, and comes down to one" (2026-12-27)

**Why:** The iOS app runs for months beside the public launch plan. Folding it into
the launch plan would bury the launch list; waiting for launch to close would stall
the iOS work.

**Decision:** Raise `MAX_ACTIVE_PLANS` in `.githooks/pre-commit` from 1 to 2. The
launch plan keeps priority when the two compete for time.

**Rejected:** Making iOS the only ACTIVE plan and parking the launch plan (launch is
closer and blocks strangers using the product). Keeping the iOS plan as a proposal
(it is committed work, not a candidate).

---

## 2026-12-06 — The precache limit rises 1 KB for the editor batch

**Status:** Active

**Why:** The editor batch (Esc from the note body, a New note button, a Page width
setting, spellcheck) adds about 1.0 KB gzip to the precache: the Editor chunk 0.38 KB,
the release notes 0.28 KB, Settings 0.18 KB, CSS 0.12 KB, the entry 0.10 KB. Main
measured 1006.8 KB against a 1007 KB limit, so 0.2 KB was left, and no single trim
recovers 0.8 KB. The precache measured 1007.8 KB with this change, built with a Sentry
DSN as CI does.

**Decision:** Raise `precache.limitKB` from 1007 to 1009 (measurement rounded up, plus
1 KB). The 1108 KB target is unchanged and still well above. Raised in its own commit so
the owner can confirm or drop it at review.

**Rejected:** Shortening the release notes or splitting one feature out to fit under
1007 KB: the next small feature would hit the same wall, since the headroom was 0.2 KB
before this change.

---

## 2026-12-06 — New note in the editor sits in two places; spellcheck uses the browser's language

**Status:** Active

**Why:** The editor had only a shortcut for a new note. The header is the natural place
for a button, but on a 390px phone the header row already holds the wordmark, the save
status and three buttons, and `e2e/phone-header.spec.ts` guards the gap between the
wordmark and the status. A 375px phone leaves about 90px for the status, which "Saved
here" fills. A fourth 36px button overlaps it. Separately, roadmap item 112 asked for
`spellcheck` and `lang` on the note body. A fixed `lang="en"` tells some browsers to
check a French note against English.

**Decision:** A + icon in the editor header from 640px, and a "New note" text button
beside "Return to notes" in the footer at every width. Both run the same save-then-create
path as Ctrl+Alt+N, so a failed save keeps the note open. The note body's `lang` is the
browser's language, English if it names none. Spelling suggestions come only from the
browser's own on-device spellcheck.

**Rejected:** A New note item in the editor's ⋯ menu: that menu lists formatting
commands, and the same list feeds the slash menu, where "/new" would leave the note
mid-sentence. A floating button on phones: one more element over the bottom toolbar.
Shrinking the wordmark to make room. A bundled dictionary, or a spelling or grammar
service: the first is a large download, the second sends note text off the device.

---

## 2026-12-05 — Sessions batch related items by area

**Status:** Active

**Why:** "One lane per session" (added 2026-09-07 with #224) split every item into its
own session. Small fixes in one area then each paid for reading the same large files
again, and the owner had more sessions to start and review than the work needed. The
cost the rule guarded against is holding several large, unrelated files at once, not
the number of items. Related items in one area now share a session; a new session
starts when the work moves to an unrelated large area or the context is already long.

**Rejected:** Keeping one item per session (repeats the same reads for each item).
Dropping the rule (lets one session hold the editor and the sync engine together).

---

## 2026-12-05 — A new service worker reloads the page only when it is hidden and idle

**Status:** Active

**Why:** With `registerType: 'autoUpdate'`, vite-plugin-pwa's register script calls
`window.location.reload()` as soon as a new worker activates. Navigation is served
from the precache, so the first visit after any deploy booted the old shell, then the
new worker installed a few seconds after `load` and reloaded the page. Readers saw the
app load twice on most visits, because `main` deploys several times a day. The same
reload could fire in an open tab after the hourly update check, mid-sentence, and
drop held saves, which live only in memory. The page now passes `onNeedReload` and
reloads the next time it is hidden, with no Editor open, no held save, and no save
still running. `registerType` stays `'autoUpdate'`: the worker still activates
itself, so no client is pinned to an old shell.

**Rejected:** Never reloading (a long-lived installed window would run old code until
closed). Reloading on return to the tab (the reader sees the double load again).
Network-first navigation alone (the new worker still activates afterwards and fires
the same reload).

---

## 2026-12-03 — Three bundle limits rise for the security dependency updates

**Status:** Active

**Why:** PR #320 updates dependencies to clear the production findings from `npm audit`.
The newer packages are larger and CI failed three budgets. App-shell JS rose from 275.9
to 279.4 KB, which the `dompurify` 3.3.1 to 3.5.1 update accounts for. The largest chunk,
`vendor-tiptap`, rose from 116.1 to 137.7 KB with Tiptap 3.35.1. Tiptap 3.30.5, which
also cleared the production audit, still gave 134.2 KB. The precache rose from 980.8 to
1005.9 KB. All sizes are gzip, built with a Sentry DSN as CI does.

**Decision:** Raise `appShellJs.limitKB` to 281, `largestChunk.limitKB` to 139 and
`precache.limitKB` to 1007 (measurement plus 1 KB, rounded up). All three targets are
unchanged and still above the new limits. The owner confirmed this on 2026-12-03.

**Rejected:** Dropping the Tiptap and `dompurify` updates, which leaves known flaws in
production dependencies. Staying on Tiptap 3.30.5, which still needs the raise.

---

## 2026-11-28 — Shell-size plan closed; decrypt cache (PR 4) and editor typing (PR 6) dropped

**Status:** Active

**Why:** Both PRs were gated on a measurement. It ran on 2026-11-28: production builds,
4x CPU throttle, a Windows dev box, no real phone. With 304 notes, the local read plus
decrypt took 47 to 87 ms, under the 100 ms gate set for C6, and the repeat decrypt after
a sync took 10 to 50 ms. Typing p95 was 28 ms on a short note, 36 ms on a 400-word rich
note and 59 ms on a 2,500-word rich note.

**Decision:** Build neither. The plan is complete with PRs 0, 1, 2, 3 and 5 and the
285 KB target. Boot to library went from 1,129 to 760 ms and the app shell from 329.9
to 276.1 KB gzip. The per-keystroke `getHTML()` cost stays on the roadmap as item 62.
The measurement found one new cost, a 200 to 440 ms search index build after the
library paints at 300 notes; that is a roadmap item, not part of this plan.

**Rejected:** Building the decrypt cache anyway (it holds decrypted text in memory for a
gain of tens of milliseconds). Building the typing change anyway (it touches the save
path for about 10 ms a key on long notes only). Waiting for a real-phone run before
deciding (a phone result can reopen either item from the roadmap).

---

## 2026-11-28 — Lazy search index with plain-scan fallback and single-copy staleness check (A4, C20)

**Status:** Active

**Why:** `useNoteSearch` statically imported `minisearch` (~6 KB gzip, ~18 KB raw) into the app shell and ran `htmlToPlainText` over every note during the first library render before first paint. Each `SearchDocument` also pinned an older copy of every note's raw HTML (`source`) across sync refreshes solely to detect staleness.

**Decision:** Move `minisearch` into a lazy `vendor-minisearch` chunk loaded via `src/utils/miniSearchRuntime.ts` after the library paints on idle, or immediately on search focus, the search shortcut, or a free-text query. Practice Space (`/demo`) opts out of idle preload so visitors who do not search never fetch the chunk. On lock, sign-out, or user switch, the hook drops its in-memory state synchronously and bumps a generation counter so an in-flight chunk load cannot repopulate the index. If the chunk fails to load, the loader clears its in-flight promise, warns once, never reloads the page (a held save lives only in memory), and retries on the next search focus. Retry recovers from transient network failures and routine deploys whose `vendor-minisearch` hash stays unchanged; if a mid-session service worker update changes `vendor-minisearch`'s hash and drops the old chunk, retries request the same compiled URL baked into the running bundle and search stays on the plain-text fallback until the reader reloads.

This split lowers `appShellJs` from 279.8 to 276.0 KB (`limitKB` 280 → 277, `targetKB` stays 285) and raises `precache` from 978.2 to 980.7 KB (`limitKB` 980 → 982, pre-approved by the owner on 2026-11-28 in the entry below).

Before MiniSearch is ready — or if its chunk fails to load — free-text queries fall back to a synchronous plain-text scan (exact one-character tokens, prefix matching at two or more characters, exact quoted phrases, metadata filters, and title-first ordering with ties broken by library order). Because the fallback has no fuzzy matching, if it finds zero matches while MiniSearch is still loading, the hook holds the previous non-empty results (or filter-matching notes) so "No thoughts found" only appears after the real index answers or if the chunk fails to load. Plain-text documents extracted during the fallback scan are reused when MiniSearch attaches so `htmlToPlainText` runs once per note, and the active query upgrades automatically to MiniSearch's ranked and fuzzy results. Once the index exists, it stays on the main thread and reconciles synchronously on create, edit, delete, title-only rename, and lock.

For staleness (C20), drop `SearchDocument.source` from the document handed to MiniSearch and keep a `contentRef` pointing to the note's latest live `note.content` string beside a `WeakMap<Note, IndexedEntry>` fast path. On an unchanged `Note` object, the `WeakMap` skips in O(1) while still catching rollbacks that restore an earlier `Note` object. After a sync refresh replaces the list with new decrypted `Note` objects, `contentRef === note.content` uses native string comparison and rebinds `contentRef = note.content` on match so the older decrypted string is released for GC and only one copy of the HTML stays in memory. Title-only edits reindex the title synchronously without reparsing unchanged HTML.

**Rejected:** Holding all search results until MiniSearch loads (leaves search broken if a chunk import fails offline or after a service worker swap). Using `lazyWithRetry` (can reload the page and wipe held saves). Moving search to a Web Worker (already rejected on 2026-09-08; main-thread query latency is well under budget). Keying staleness on a JS content hash like `cyrb53` (measured 60–80 ms at 5,000 notes on every sync refresh versus ~3.5 ms for native `===`). Keying staleness on `contentHash` or `updatedAt` alone (`contentHash` is absent on Practice Space notes and stale during optimistic edits before encryption completes; `updatedAt` can collide within a millisecond and changes on tag edits in Practice Space).

---

## 2026-11-28 — Precache limit raised 968 → 980 KB for the Argon2id worker

**Status:** Active

**Why:** Shell-size PR 3 (C1) runs Argon2id in a worker. Vite bundles a worker on its own,
so the worker file (`argon2.worker-*.js`, 11.4 KB gzip) holds a second copy of hash-wasm
beside the main-thread fallback chunk (`vendor-hash-wasm`, 11.4 KB gzip). Both must be
precached: the worker for an offline unlock, the fallback for browsers where no worker
runs. The precache rose from 966.1 to 978.3 KB against a 968 KB limit. The budget rule
allows a raise only with an entry here.

**Decision:** Raise `precache.limitKB` to 980 (measurement rounded up, plus 1 KB). The
target (1108 KB) is unchanged. The cost is about 12 KB more in the background precache,
which installs after the load event; nothing is added before the library paints. The owner
confirmed this on 2026-11-28 and kept the fallback copy, and pre-approved about 982 KB
overall so that PR #316 (search index, about 1.8 KB) can ratchet to its own measurement.

**Rejected:** Dropping the fallback copy (old Android WebViews without module workers,
and a failed worker fetch, would then have no way to unlock). Loading the worker file
itself as a module on the main thread for the fallback, so one copy serves both (needs
an ES-format worker that exports its function and installs its handler only in a worker
scope; more moving parts in an encryption path, and a failed fetch of that one file
would leave nothing to fall back to).

---

## 2026-11-27 — Argon2id runs in a Web Worker; the unlocked key stays on the main thread

**Status:** Active

**Why:** Argon2id at 64 MB and 3 iterations ran on the main thread, so the unlock screen
froze for the whole derivation. The timing harness measured `unlock.longestTask` at about
1.4 s on one run and 0.8 s on another at 4x CPU throttle, with the frame gap the same
size: the spinner could not move. Shell-size plan item C1.

**Decision:** Every Argon2id call (legacy 64-byte key, 32-byte KEK, backup key) goes
through `deriveArgon2id` in `src/lib/argon2.ts`, which runs it in a same-origin worker
file (`src/lib/argon2.worker.ts`). The passphrase and a copy of the salt go over
`postMessage`; the derived bytes come back as a transferred `ArrayBuffer` and are then
used exactly as before. The keys are held on the main thread as today.

- Roadmap item 102 (holding the unlocked key inside a Worker) is deliberately not done
  here. This moves only the derivation.
- One worker per derivation, terminated after its reply. Terminating frees the 64 MB of
  wasm memory at once and leaves nothing that ever saw a passphrase. Cost: a worker
  start and a wasm compile per unlock, tens of milliseconds, against an unlock that
  takes a second. To keep that off the unlock, an empty spare worker is started on idle
  after sign-in, and again straight after each derivation a worker completed. It has
  seen no request and holds no secret.
- Deploys: a worker started after a deploy removed its file fails to load. The idle
  preload therefore also loads the main-thread fallback chunk, which then stays in the
  module registry for the tab (the reason item 61 step 7 preloaded it), so the fallback
  needs no fetch. Once a worker fails to load, the tab stops starting workers and
  leaves one constant breadcrumb, so a browser class that loses workers is visible.
- Fallback: when a worker cannot be created, fails to load, crashes or reports an
  error, the same derivation runs on the main thread through the existing lazy
  `vendor-hash-wasm` chunk. A reply of the wrong shape or length is an error, never a
  key, and is not retried. Key-check verification is unchanged.
- Cancellation: a lock, sign-out or user change terminates running workers and makes
  pending calls reject with `KdfCancelledError`. Passphrase unlock also counts attempts,
  so a result that finishes after a lock, an account switch or a newer attempt installs
  nothing and is not counted as a wrong passphrase. This guard is new: while the main
  thread was blocked, nothing could happen during a derivation.

**Rejected:** Keeping one worker warm across unlocks (the 64 MB stays allocated in a
context that saw a passphrase, to save a few tens of milliseconds). A blob or inline
worker (the CSP allows one, but a file is precached and inspectable). Dropping the
main-thread fallback (old Android WebViews and a failed worker fetch would then lock the
user out). Moving the key into the worker as well (item 102: every encrypt and decrypt
would cross a message boundary; a separate decision).

---

## 2026-11-27 — The boot loader waits 150 ms before showing; no minimum hold (C7)

**Status:** Active

**Why:** `useAppLoader` held the loading screen for at least 200 ms so a fast boot would
not flash it. That made every fast boot wait: a local boot that finished in 30 ms still
showed the loader for 200 ms. A delay before showing solves the same flash without the
wait.

**Decision:** For the first 150 ms of boot the screen is blank in the theme's background.
If boot finishes inside that window, the destination paints with no loader. Past it, the
loader shows until boot finishes, with no minimum. The 150 ms is counted once per page
load, shared by Root's Suspense fallback (app shell chunk) and App's own gate. Two things
the old hold had been hiding now block explicitly: App renders nothing past the gate while
`authLoading` is true, because `renderEntryScreen` reads the null user as signed out and
would paint the landing page; and boot includes the first vault key restore
(`isRestoringKeys` in `EncryptionContext`), because between auth resolving and the
restored keys arriving the account gate would paint the unlock screen.

**Rejected:** Shortening the minimum hold (still makes fast boots wait). Returning false
from the hook during the delay (paints the landing page on every signed-in reload).
Showing the static landing shell during the delay (wrong for a signed-in reader, and
`boot.js` already hides it whenever the app shell starts).

---

## 2026-11-27 — App-shell target lowered 330 → 285 KB

**Status:** Active

**Why:** The shell-size plan took the signed-in app shell from 329.9 to 278.8 KB gzip
(PR 1, #311, and PR 2, #313). The 330 KB target was set for the first-visit plan, and the
build is now 51 KB under it. A target that far above the measurement protects nothing: the
limit could be raised back toward 330 without anyone deciding the shell should grow.

**Decision:** `appShellJs.targetKB` is 285. The limit stays 280 (the measurement, 278.8,
rounded up, plus 1 KB), as the budget rule sets it once a target is met. That leaves about
6 KB between today's shell and the promise: room for a few small shell features, each of
which can still raise the limit toward 285 with an entry here, but not for a regression of
the size the plan just removed.

**Rejected:** Leaving the target at 330 (it no longer bounds anything). Setting the target
at the measurement, 279 or 280: every small feature that has to live in the shell would
then be a target decision rather than a limit decision.

---

## 2026-11-28 — Precache limit raised 964 → 968 KB for the deferred gesture chunk

**Status:** Active

**Why:** Shell-size PR 2 (#310) moves `@react-spring/web` and `@use-gesture/react` out of
the app shell into a `gestureBundle` chunk loaded after the library paints. The shell fell
from 298.6 to 278.8 KB gzip. The precache counts every chunk, and it rose from 962.5 to
966.1 KB: in a chunk of their own the gesture libraries compress about 2.3 KB worse than
inside the shared chunk they left (22.7 KB in, 20.4 KB out), and the PR adds about 1 KB of
code (truncation, the sheet rewrite, the gesture loader, changelog text). The budget rule
allows a raise only with an entry here.

**Decision:** Raise `precache.limitKB` to 968 (measurement rounded up, plus 1 KB) and lower
`appShellJs.limitKB` to 280 in the same change. The precache target (1108 KB) is unchanged.
The trade is about 20 KB less JavaScript before the library paints for about 3.6 KB more in
the background precache, which installs after the load event.

**Rejected:** Keeping the gesture libraries in the shared chunk (gives back the shell win
that A1c exists for). Trimming unrelated precache entries to make room (out of scope for
this PR, and hides the cost of the split).

---

## 2026-11-27 — The mobile bottom sheet owns its springs; it does not use `useSpring`

**Status:** Active

**Why:** On a phone the Settings sheet slid up on its first open after a page load, then
slid back to `translateY(innerHeight)` and stayed mounted, untappable (PR #312). Logging
the sheet's spring showed `useSpring` replaying its stored initial props from its own
layout effect and stopping its controllers in an effect cleanup. When React detached and
re-attached the sheet's effects, the spring returned to its off-screen start and later
`start()` calls did not move it. StrictMode does that on every mount in development; in a
production build it happened on some first opens (1 of 4 runs), trigger not pinned down.

**Decision:** `BottomSheet` renders one plain sheet element whether or not the gesture
chunk has loaded, and drives its transform and backdrop opacity from two `SpringValue`s
that its own layout effect creates and stops. A re-attach makes fresh springs from the
sheet's current position, and the open/close effect sets the target again. This also
keeps an open sheet's contents mounted when the chunk arrives (review finding F1 on
PR #310).

**Rejected:** Keeping `useSpring` and re-asserting the target in a layout effect (tried;
the sheet still stuck off-screen in 1 of 3 dev runs). Disabling StrictMode (hides the
development symptom, not the production one). Changing `AppModals.tsx` or
`SettingsModal.tsx` (owned by PR #311, and the sheet should not depend on how its
parent mounts it).

---

## 2026-11-27 — Defer gesture and spring libraries until after library paint (A1c)

**Status:** Active

**Why:** `@react-spring/web` and `@use-gesture/react` sat inside the static `AppShell`
chunk (~23 KB gzip / ~62 KB raw), so every cold boot parsed them before the library
painted, including on phones where parse time dominates. Rewriting all three gesture
surfaces (`SwipeableNoteCard`, `PullToRefresh`, `BottomSheet`) in Pointer Events and CSS
risked losing rubber-banding, velocity hand-off and interruptible springs; loading them
only on touch devices saved nothing on phones.

**Decision:** Keep both libraries and `springMotion.ts`, isolate them behind a single
dynamic import (`src/utils/gestureBundle.ts`) scheduled strictly after first library
paint (`src/utils/gestureRuntime.ts`) on every device, and load them immediately only if
a mobile `BottomSheet` opens first. `PullToRefresh` and `SwipeableNoteCard` bind drag
listeners to stable wrapper refs once loaded so neither the list nor `NoteCard` remounts.
Reduced-motion handling through `springMotion.ts` and `Globals.skipAnimation` is unchanged.
The chunk stays precached for offline use; static `appShellJs` drops by ~20.7 KB gzip
because only static imports are counted, though those bytes still load after paint.

**Rejected:** Touch-only loading (A1a — no parse-time win on phones). Removing both
libraries and rewriting in CSS/Pointer Events (A1b — deferred until the timing harness
shows the post-paint parse is still a bottleneck).

---

## 2026-11-27 — Tighter card stagger and 150 ms library search debounce (C9, C10)

**Status:** Active

**Why:** A 60 ms-per-card stagger capped at 0.6 s made the library feel slow to settle,
especially when returning from a note or viewing search results. A 300 ms debounce on a
local in-memory search index added a noticeable pause once `NoteCard` stopped running
DOMPurify twice per card (C2).

**Decision:** Keep the card entrance stagger on the first library load of a session,
tightened to 30 ms per card capped at 0.3 s, and skip it on back-navigation (subsequent
library mounts) and search results. Lower the library search debounce from 300 ms to
150 ms while keeping query clear immediate and progressive rendering suspended during
search.

**Rejected:** Removing the first-load stagger altogether (retains the intended first-load
entrance rhythm). Dropping the search debounce to 0 ms (re-renders every match on every
keystroke while progressive rendering is suspended).
## 2026-11-27 — Sentry sends errors only: no performance tracing

**Status:** Active

**Why:** `browserTracingIntegration` with `tracesSampleRate: 0.1` sent page-load and
navigation spans for one session in ten. It was about 17.5 KB gzip of the app shell,
parsed on every signed-in load. The owner confirmed on 2026-11-28 that Sentry's
Performance tab is not in use, so tracing goes.

**Decision:** No tracing integration, no trace sampling, and Sentry's build-time flags
`__SENTRY_TRACING__` and `__SENTRY_DEBUG__` set to false in `vite.config.ts`, which drop
the SDK's tracing and debug-logging code. Error reporting is unchanged. The bundle check
fails if tracing code returns. Web vitals and page-load timings are no longer reported;
`npm run e2e:perf` is the timing tool.

**Rejected:** A lower trace sample rate. The cost is the integration's code and its
observers on every load, not the share of sessions uploaded.

---

## 2026-11-27 — Session Replay is removed

**Status:** Active

**Why:** `replaysOnErrorSampleRate: 1.0` kept Replay's recorder attached on every
signed-in session, so an error could be replayed; the 10% session rate only decided what
was uploaded. That is a DOM observer running while the reader types, and a 38.7 KB gzip
chunk (120.7 KB raw) parsed on every signed-in load. Note text was masked and the cards
and the editor were blocked, so a replay showed little. The shell-size plan (item D2)
measured this; the owner chose to drop it.

**Decision:** No Session Replay. The integration, `src/utils/sentryReplay.ts`, its sample
rates, its chunk and the app-shell-started signal that only it used are gone. Error
reporting is unchanged: Sentry still loads after `load` on every route, the scrubbers run
on every event and breadcrumb, and errors thrown before Sentry loads are queued and sent
once it does. The bundle check fails if Replay's recorder (rrweb) is in any chunk.

**Rejected:** Lowering `replaysOnErrorSampleRate`. Any rate above zero keeps the recorder
attached on every session, which is the cost. Keeping Replay because the app-shell
budget never counted it: it still downloaded and ran on every signed-in load.

---

## 2026-11-27 — Docs may name a model again

**Status:** Active

**Why:** The 2026-09-07 entry banned per-doc model attribution along with the `Author:`
header and the filename suffix. Work is now split between two models, with one building
a PR and the other reviewing it. A plan that cannot say which model owns which PR, or
which one raised a disputed finding, has to keep that in chat, where it is lost.

**Decision:** A doc may name a model where the name is information: who builds or reviews
a PR, who raised a finding. Nothing is required. The filename-suffix ban stays, for the
reason given in 2026-09-07: a suffix misleads once a different model edits the file.

**Rejected:** Bringing back the mandatory `Author:` header (it recorded who typed, on
every doc, and went stale). Keeping the ban and tracking owners outside the repo (the
plan is where the next session looks).

---

## 2026-11-26 — App-shell JS limit 329 → 330 KB for saving the note you leave

**Status:** Active

**Why:** The fix for #288 puts a small amount of code in the signed-in app shell: the
held-save store, the per-note save queue and the lock-after-saving hook. Locks run from
the shell, so these cannot load on demand. The shell measured 329.8 KB gzip against a
329 KB limit.

**Decision:** Raise `appShellJs.limitKB` to 330, the target. The budget file's rule
gives the lower of the target and the measurement plus 1 KB, which is 330. The target
stays the promise: the next shell growth needs code removed or a target decision.

**Rejected:** Leaving the notice, its Retry/Copy code and the per-note save queue in
the shell (they load with the Editor or on demand; the notice chunk is fetched when the
vault opens). Lazy-loading the lock hook (a lock must not wait on a network fetch).

---

## 2026-11-26 — One Editor per note; leaving a note saves it

**Status:** Active

**Why:** Issue #288 listed five ways to lose words when leaving a note. One Editor
instance served every note, so a switch ran a render-time block that reset state and
refs. Saves could pair one note's id with another's words, and the 10s checkpoint saved
the note arriving, not the one leaving. #287 tried to patch this with a snapshot, a
per-switch token and a failure list held in the Editor; two reviews found new losses
each time.

**Decision:** `NoteEditorView` keys the Editor by `note.id`. The leaving Editor saves its
own last words under its own id on unmount, through the normal save path. A save that
fails after the writer left goes to an in-memory store above the Editor and shows with
Retry and Copy. Retry saves over the note only if it is unchanged since; otherwise it
keeps the words as a new note. Saves for one note are ordered across Editor instances,
and a reopened Editor starts from words still waiting to be written. Held words are
decrypted text: the store closes on every lock and user change, and a save that started
in an earlier vault session can neither write nor hold. Lock now saves first and stays
unlocked while words are held; auto-lock saves for at most 3s, then drops held words and
locks; sign-out drops them at once, since it deletes the offline database anyway.

**Rejected:** Patching the single Editor further (#287's path: each new piece of state
added a new way to lose words). Persisting held words (decrypted text on disk). Holding
the vault open on auto-lock until saves finish (a hung write would keep an idle vault
unlocked). Flushing before sign-out (the write would be deleted by `clearOfflineData`).

---

## 2026-11-26 — App-shell JS limit 327 → 329 KB for the password toggle

**Status:** Active

**Why:** The touch, trust and button-shape PR added a show/hide toggle to every password
and passphrase field (one shared component, two icons) and a Revoke & Re-create flow
that makes the new link. Those screens are part of the signed-in app shell. The shell
measured 327.7 KB gzip against a 327 KB limit.

**Decision:** Raise `appShellJs.limitKB` to 329: the measurement rounded up plus 1 KB, as
the budget file's rule says. It stays under the 330 KB target, so the promise holds.

**Rejected:** Lazy-loading the toggle (it renders on the unlock screen, the first thing a
returning user sees, so a lazy chunk would flash the field without it).

---

## 2026-11-26 — One button shape: 8px, not pills

**Status:** Active

**Why:** Pill buttons looked too bouncy next to the serif type and the 8px inputs. Two
shapes also sat side by side in the header: "Sign in" was `rounded-lg`, which this app
resolves to 12px, next to a pill "New note". Dialogs mixed 12px and pill actions.

**Decision:** Every text button uses `--radius-button: 8px`, the same as inputs.
Icon-only buttons stay circles. Modals, menus, popovers and toolbars stay 12px
(`--radius-plain`); the leaf corner is unchanged. The tag filter bar and the library
Arrange row are plain text with an underline on the active option. `--radius-pill` is
removed, and `src/test/buttonShape.test.ts` fails on `rounded-full` or `rounded-lg` on a
text button and on `--radius-pill` anywhere.

This reverses the pill rule in `DESIGN.md` and B15 of the 2026-11-24 launch review work
order, which moved shared-letter and empty-state buttons to `--radius-pill`.

**Rejected:** Keeping pills and only fixing "Sign in" (the bounce was the complaint, not
only the mismatch). A 12px button (it would match panels, so a button inside a dialog
would echo the dialog's own corner). An ESLint rule (the repo has no JSX class-name rule
to build on, and telling an icon-only button from a text one needs the whole tag).

---

## 2026-11-26 — Security settings are one choice per device; trusted device goes

**Status:** Active

**Why:** The Security tab had four timers and switches that overlapped: vault
auto-lock, "Remember this browser", session timeout, and "This is a trusted device".
The 2026-11-25 design critique found that a non-technical writer could not tell which
one made a shared computer safe. After PR 1 (#290) the trusted-device switch did only
one thing: it made a session timeout of Never available, for 90 days.

**Decision:** Settings → Security leads with "On this device": three presets plus Lock
now. Shared device is auto-lock 15 minutes, not remembered, signed out after 1 hour
idle. My device is 1 hour, not remembered, 1 week. Stay unlocked is auto-lock off,
remembered, 1 week. A preset is only a name for a combination of the existing stored
settings, so nothing new is stored; when the stored values match no preset the tab
shows Custom. The individual controls sit under Details. New accounts start on My
device, on the browser where they finish setup; the settings are per browser, so a new
account's second device starts on the old defaults and shows Custom, like an existing
account. Existing accounts keep their values and usually show Custom. The trusted-device
switch and the "Keep me signed in" login checkbox, whose only effect was to set it, are
removed. Never is offered to everyone and lasts 90 days from when it was chosen, read
from the same storage keys trust used, so an account on Never keeps its end date.

**Rejected:**
- A 90-day timeout for Stay unlocked, as drafted. It is not an option, and a browser
  timer cannot hold more than about 24.8 days: a longer one fires at once.
- Never for Stay unlocked. It would make a preset that turns itself into Custom when
  the 90 days end.
- Changing the stored defaults so existing accounts land on My device. It would turn on
  a 1-hour auto-lock for every account that never touched the setting.

## 2026-11-26 — Sign-in uses a password; encryption uses a separate passphrase

**Status:** Active

**Why:** The critique asked why a writer has two secrets. The server checks the
password at sign-in, so whatever the server sees must never be enough to derive the
encryption key. If the passphrase were the password, Supabase would receive it on
every sign-in and could decrypt every note.

**Decision:** Keep two secrets. The password signs in through Supabase Auth. The
passphrase never leaves the device; Argon2id turns it into the key that unwraps the
vault key. A recovery key is a second wrap of the same vault key.

**Rejected:**
- One secret with a derived auth hash (the client sends a hash of the passphrase as
  the password and keeps a separate derivation for the key). It replaces Supabase
  password auth, and reworks password reset and recovery: a month or more of auth and
  crypto work near launch.
- Leading sign-up with Google and GitHub so there is no password to remember. It pushes
  a privacy-minded audience toward the large accounts many of them want to avoid.

## 2026-11-26 — Five buttons on every editor toolbar; ⋯ lists the rest

**Status:** Active

**Why:** From 900px the inline toolbar showed 19 controls, flagged by the 2026-11-25
design critique, with a different set on each of the three surfaces, and an overflow
menu that repeated every command in one flat list of about 29 items. `PRODUCT.md` says
restraint is the product; a writer opening a note saw a word processor. The 2026-09-10
entry "One toolbar per width" rested on the overflow menu listing every command, so any
toolbar could show any subset without making a command unreachable.

**Decision:** Every toolbar (inline, phone bar, sidebar rail) shows the same row at
every width: Bold, Italic, H1, Bullet list, Link, then focus mode and ⋯. The phone bar
also keeps Undo and Redo. ⋯ lists only the commands that are not in the row, under
Text, Blocks, Insert, Edit and View. The reachability rule changes from "⋯ lists every
command" to "every command is reachable from the row plus ⋯"; one toolbar surface per
width still holds, and the Playwright check asserts both. Left, right and justify
alignment leave the menus and the slash menu but keep their shortcuts, and the
`TextAlign` extension and the sanitizer rule stay: removing the extension would strip
alignment from existing notes on their next autosave. Centre stays, as a toggle. Time
is removed; Date and Now are slash-only. Smart typography moves to Settings → Editor,
beside a new three-step text size.

**Rejected:** Keeping the wide-screen extra buttons from 900px — a toolbar that changes
with the window is harder to learn than one that does not. Removing the `TextAlign`
extension with the menu items — it silently rewrites old notes. A menu that still lists
every command, row included — it doubles the menu for nothing. Hiding Undo and Redo on
the phone bar too — touch has no reliable Ctrl+Z, so they stay as icons there.

## 2026-11-25 — The landing page leads with private writing, editor first

**Status:** Superseded by 2026-12-17 — The landing page proves the privacy claim, on a split sheet

**Why:** Three reviews on 2026-11-24 found that leading with
"A notes app built around writing" left encryption too low in the hierarchy and pushed
the editor sheet below the fold on laptops and near y=700 on phones. Visitors had to
scroll before seeing the product or why it differs from unencrypted editors, sample
notes all opened the Practice Space library instead of the clicked note, and the page
left out library features (chapters, search, Share as Letter, offline install) and basic
questions (browsers, cost, import, recovery).

**Decision:** The headline becomes "A calm, private place to write.", paired with
"Notes are encrypted on your device before they sync. Works offline. Free and open
source." Because "private" is the softer word, "encrypted" stays in the supporting line
on the first screen, with links to `/security` and the AGPL-3.0 licence. Tighter hero
spacing brings the editor sheet's top edge into the first screen on both 1280×800 and
390×844. Each sample note links directly to `/demo/n/<id>` and opens that existing note
without duplicating an edited starter. Below the samples sit a short overview of what
the editor hides (chapters, search, Share as Letter, phone and offline use) and a
four-question FAQ (browsers/installing, free/funding with no "free forever", importing,
recovery). `index.html`, `DEFAULT_DOCUMENT_TITLE`, Open Graph metadata and the share
image (`og-image.png?v=5`) move with the headline.

**Rejected:** Keeping "A notes app built around writing." (dropped during the 2026-11-24
review). Leading with encryption jargon alone (Standard Notes and Notesnook already own
pure encryption positioning; Yidhan's claim is private writing). Promising "free forever"
or adding unverified claims not backed by `/security`.

---

## 2026-11-24 — The editor glow is marigold, in both themes

**Status:** Active

**Why:** Light had no glow after 2026-11-11, because green and neutral tints read as a
smudge on the white sheet. Every tint darkens white, but yellow is the lightest hue, so
it darkens white the least. On a comparison of marigold at 3, 4, 5, 6 and 8%, beside no
glow and the old green 8%, the owner found marigold reads as warm light rather than a
patch, and chose 8%. The logo calls marigold the brightness, and a glow is brightness.

**Decision:** `editorGlow` is the brand marigold `#F2A21B` at 8% in light and dark. Dark
drops its neutral 4% so both themes have one glow. Marigold now has two jobs: the logo's
sun, with the pinned mark, and the editor glow. It is still never text. At the glow's
centre the note text measures 12.61:1 in light (13.33:1 on plain white) and 8.59:1 in
dark (9.94:1 with no glow). The landing's sample sheet follows the same token.

**Rejected:** Marigold in light only, with neutral kept in dark. Dark's glow already
worked, but two glows would need two rules. Lower strengths: 3 to 6% were on the same
comparison and the owner chose 8%. This reverses two earlier rejections: marigold at 6%
on 2026-11-10, for warming the page toward cream and for breaking the logo-only rule, and
the transparent light glow of 2026-11-11.

---

## 2026-11-14 — Tags are plain words, with no colour in the UI

**Status:** Active

**Why:** The owner said the tags looked AI-generated. They were the stock UI-kit chip:
a coloured dot in a rounded pill with a hairline border and a leftover glass blur.
Eight tag colours, and an active filter painted in its tag's colour, broke the rule
that green is the one working colour. Hierarchy elsewhere comes from size, weight and
italic; tags were the one place everything sat in a box.

**Decision:** Every tag surface renders tag names as text. The filter row uses
secondary text, with the active filter alone in the accent text colour and
underlined. Cards, the editor control and shared letters use small upright names
joined by middots. The colour picker is gone.

**Kept:** the stored `color` field on each tag, in IndexedDB, Supabase, exports,
imports and share payloads. Removing it would need a database migration and a change to
every export format, for no visible gain. New tags store `stone`; renaming keeps the
existing value.

**Rejected:**
- *Folders, notebooks or nested tags* as part of this change. Folders stay refused
  (`PRODUCT.md`, `docs/roadmap.md`); nested tags are folders under another name.
- *Keeping colour as a small dot.* Any per-tag colour brings the rainbow back once a
  user has more than a few tags.
- *Forcing names to lowercase.* It looked calmer in the mockup but rewrites how the
  user typed their own words, such as acronyms.

---

## 2026-11-11 — The landing page becomes one sheet

**Status:** Superseded by 2026-12-17 — The landing page proves the privacy claim, on a split sheet

**Why:** Two visual reviews found the landing used the common template: headline left,
product card right, a trust row, three cards, two-column text, a closing call to action.
The privacy section left half the screen empty and the samples section's subtext
floated at the far right. The owner wanted a layout only Yidhan would have.

**Decision:** Option C of three mockups. A centred headline and buttons sit on the
page. Below them one leaf-corner sheet holds everything else at reading width: the
sample draft, finding notes, privacy, and the closing button. Sections are separated by
their headings and space. The copy is not final; the owner will revisit the messaging
separately.

The same day the decorative three dots were removed everywhere: from under every note
in the editor, and as the rendering of a divider inside a note, which is now a short
centred hairline. They came from the retired letter framing and nothing depended on
them.

**Rejected:** Option A, the landing as one note with facts in a right margin. The margin
stayed mostly empty and the sample cards were cramped. Option B, the landing built from
library chapters and cards: closest to the app, but card-heavy. A version of C with the
editor's formatting sidebar reused as a section menu: most visitors have not seen the
editor, so the reference does not read, and it is a toolbar posing as a menu.

---

## 2026-11-11 — No editor glow in the light theme

**Status:** Superseded by 2026-11-24 — The editor glow is marigold, in both themes

**Why:** Two visual reviews found that the light glow, the accent at 8%, read as a grey
smudge in the middle of the white editor sheet. The 2026-11-10 entry chose it over a
neutral shade for the same reason it now fails: nothing is lighter than white, so any
tint on the sheet darkens it.

**Decision:** `editorGlow` in light is fully transparent. The token, the glow layer and
its scroll handler stay, so dark keeps its neutral 4% glow and the landing's sample sheet
follows the same token. The same pass made light card shadows a slight lift, lowered the
light grain from 7% to 4%, and lifted the dark card (`#1D2922`) and hairline (`#33423A`)
so cards separate from the page without a shadow.

**Rejected:** A fainter accent. The owner already found 5% too faint, and below that the
glow cannot be seen at all. Tinting the sheet off-white so a white glow could show: the
sheet is white by rule, and contrast is measured on it.

---

## 2026-11-11 — The logo drops the Tamil letter, and the share image says what the app is

**Status:** Active

**Why:** The owner looked at the mark after the sun was tucked behind the leaf and said
it was trying to do too much: a leaf, a page, text lines, a sun and a letter. Both blind
reviews had said the same of the large mark. The letter showed only from 128px, so most
people never saw it, and tucking the sun left it less room. Separately, the share image
still carried "A quiet home for your personal notes", the line the 2026-11-10 entry
retired from the landing page.

**Decision:** The sun holds no letter at any size. This reverses the letter part of the
2026-11-09 logo decision. There are now two drawings, small (to 48px) and full (from
49px), and the files that existed only to carry or omit the letter are gone. The letter
artwork is kept in `images/brand/archive/letter-in-sun/`. The share image's line is the
landing headline: "A notes app built around writing".

**Rejected:** Keeping the letter for the app icon and share image only (two versions of
one mark, and the letter would still be the smallest thing in it). Making the letter
the mark itself (legible only from about 32px, and it would restart the logo).

---

## 2026-11-11 — The small mark has two lines, and marigold marks a pinned note

**Status:** Active

**Why:** Two blind reviews of the redesign found the same two faults. At header size the
one-line small mark read as a minus sign in a green square, not as a page. And marigold
appeared only in the logo, so the brand and the product looked like two systems.

**Decision:** The small drawing (17 to 48px) cuts two lines, a long one and a short one.
Unequal lengths read as text. The 16px favicon drops the lines, because two 1px lines
blur there. This amends the size rule of 2026-11-09, which gave the small drawing one
line. Marigold gets one job in the product: a pinned note carries the logo's sun behind
its top-left corner, with the same gap, and the sun is the unpin button. The card is
already the leaf shape, so a pinned card is the logo. `DESIGN.md` principle 2 now names
that one exception to "green is the one working colour".

**Rejected:** No line at every small size (clean, but loses the page). The full
three-line drawing in the header (thin at 30px). A diagonal leaf vein (reads as a
"disabled" slash). For marigold: a highlighter colour for search matches and the
editor's Highlight (useful, but says nothing about the brand), and both uses together
(one job keeps marigold rare).

**Erratum 2026-11-11:** The sun behind the card's corner shipped for an hour and was
withdrawn the same day. Centred on the corner it read as a different shape; moved out to
the logo's offset it looked stuck on. The owner kept the idea of marigold for pinned but
not the placement. The pinned mark is now a marigold disc holding a deep-green bookmark,
inside the card where the pin button sits. The same review found the small mark's sun
was 1.5 units left of the leaf's corner but only 0.5 above it. It is now 1.5 both ways,
matching the full mark, and the small mark's box is square with the drawing centred.

**Erratum 2026-11-11 (2):** The owner then asked for a thinner gap with more of the sun
behind the leaf, "almost a quarter but not quite". Both drawings changed. Full mark: the
sun's centre is 2.75 from the leaf's corner each way (was 10.75) and the gap is 1.75 (was
3.5). Small mark: 0.5 each way and a 0.5 gap. The wide gap and small bite had read as a
badge stuck on the leaf. No gap at all was considered and set aside: the one-colour mark
needs a gap, and marigold and the dark theme's light green are close in brightness. The
letter shrank from 17 to 13 units to stay inside the visible part of the sun.

**Erratum 2026-11-11 (3):** After seeing three depths side by side the owner chose the
middle one: the sun's centre 4.5 from the corner in the full mark and 0.75 in the small
one, about a sixth hidden. The letter is gone (next entry up), so its size no longer
matters.

**Erratum 2026-12-12:** The pinned mark is on trial as a bare marigold bookmark, without
the disc (entry of 2026-12-12). The disc described above is the design to return to if
the trial ends.

---

## 2026-11-10 — The landing page leads with writing, in plain words

**Status:** Superseded (headline) by 2026-11-25 — The landing page leads with private writing, editor first

**Why:** The owner said the landing page did not sound like them and read as artificial,
and the sample notes were too wistful. The copy leaned on metaphor ("A quiet home for
your personal notes"), slogan fragments ("Small thoughts, worth keeping", "Your words
stay yours") and notes that each ended in a small life lesson. Together they implied the
app expected one kind of reflective writer.

**Decision:** The hero says what the app is for: "A notes app built around writing",
then drafts, ideas, focus mode, tags and search. One clause keeps encryption on the
first screen ("With an account, your notes sync across your devices and are encrypted
before they leave this one"). The passphrase, recovery key and visible metadata move to
the privacy section, which now also states that losing both passphrase and recovery key
loses the notes. Sample notes become work in progress: a story opening with a revision
note, an essay outline, revision notes, a short journal entry. New accounts get two
starters, a welcome note and a list of things to type, and no Recipes tag. `DESIGN.md`
Voice now says: describe the writing, the action, or the feature; let the reader decide
how it feels.

**Rejected:** Leading with privacy in the hero as before. It is the differentiator, but a
first screen of passphrase and ciphertext detail did not say what the app is for.
Dropping encryption from the hero entirely, as first proposed. "Built around writing"
alone is a claim Bear or iA Writer could also make. Practical utility samples (recipes,
house reminders, a reading list). They removed the wistfulness but did not show writing.

---

## 2026-11-10 — The day page becomes a new leaf, and the green turns toward leaf

**Status:** Active

**Why:** After the redesign shipped, the owner asked how the green relates to the name.
Yidhan means "Bright Spring": green is the spring (Ishya) and marigold is the brightness
(Idhanth), as the logo entry of 2026-11-09 records. The shipped accent `#2E7D55` sits at
hue 150°, a blue-leaning jade that reads as evergreen. The day page `#FAFAF6` is a warm
near-white. Neither one says spring.

The owner's first palette idea, "New leaf", had already put spring in the ground: keep
green and marigold because they are the two names, and make the page "the pale, cool
white of a leaf that has just opened". That idea was never written down here. When the
calm page replaced cream with near-white, the leaf ground went with it.

The owner compared four options on mock panels, in day and night: the current colours, a
leafier green, a new-leaf page, and both together. The owner chose both:

- Day page `#F2F7F0` (hue 103°), secondary `#EBF1E9`, tinted surface `#E5EEE1`, hairline
  `#D9E4D4`. Cards and sheets stay white, so they stand off the page a little more.
- Day accent `#357A45` (hue 134°), hover `#2D693B`, accent as text `#2A6638`.
- Night accent `#8FC79A`, accent as text and hover `#A0D2A6`. The night page does not
  change. It is already a green-black.
- The logo leaf follows the accent, so the icons, the share image and the logo exports
  are drawn again from the new values.

*Editor glow.* The calm-page redesign made the glow a 4% shade of the text colour. In
dark that lifts the sheet. In light it darkens a white sheet very slightly, so the owner
could not find it. Nothing is lighter than white, so no neutral glow can show there. The
owner compared six light glows and chose the accent at 8%. Dark keeps the neutral 4%. Each
theme now sets the glow as its own token, and the landing's sample sheet uses it too.

Contrast is the same or better. White on the day button is 5.22:1 (was 5.02), the day
link on a card 6.87:1 (was 6.53), and the accent on the tinted surface 4.39:1, as before.
Marigold on the day page is 1.94:1, so it is still never text.

This is not the cream that the 2026-11-09 calm-page entry removed. Cream is a warm
yellow-white. The new page is cool and faintly green, and the ink, type and grain are
unchanged.

**Rejected:** Keeping the current colours. Spring would live only in the logo story, and
the page would not show it.

**Rejected:** A true spring yellow-green (around hue 88°, such as `#7CB342`) for the
accent. It measures 2.1 to 2.5:1 on white, too faint for a button, a link or an icon.
Darkened until it passes, it reads as moss or olive.

**Rejected:** A spring yellow-green for the logo leaf only. Logos are exempt from
contrast rules, but the leaf would stop matching the accent, and the app has one green.

**Rejected for the light glow:** a neutral shade at 8%, which reads as a grey patch, not
light; marigold at 6%, which breaks the rule that marigold is only in the logo and warms
the page toward cream; the accent at 5%, which the owner found too faint; and no glow.

**Rejected:** The "New leaf" typefaces, Tiro Tamil and Catamaran. The calm-page entry
chose Newsreader for every word, and that stands.

---

## 2026-11-10 — The redesign ships to main, and the ACTIVE-plan cap returns to one

**Status:** Superseded by "The cap on ACTIVE plans is four, and comes down to one" (2026-12-27)

**Why:** The redesign was built on the `redesign` branch in five PRs (265 to 269), so
`main` never showed a half-finished look. All five merged, and one PR takes the branch
to `main` on 2026-11-10. The logo and icons plan and the themes and type plan are
COMPLETE and moved to `docs/archive/`. The cap was raised to three for those two plans
only (2026-11-09). With them closed, the launch plan is the one ACTIVE plan, so
`MAX_ACTIVE_PLANS` is 1 again.

**Rejected:** Keeping the cap at three for later work. An exception that outlives its
reason becomes the default (2026-09-08).

---

## 2026-11-09 — The wordmark gets the sun on its i, and the header logo draws from a sprite in index.html

**Status:** Active

**Why:** The review board settled on a plain i (logo plan, answer 4). After seeing the
rollout in the header, the owner asked for the sun over the i and a larger header
logo. The sun replaces the i's dot, in marigold, at the size and place of the earlier
sun-dot wordmark. The header lockup grew from 26px (phone) and 30px (desktop) to 30px
and 36px. Both sizes are under 48px, so the mark is still the one-line small drawing.

The landing's JS before load was at its 90 KB limit with no room. The logo as path data
in the JS entry measured 94.5 KB. So the header drawings ship once, as an SVG sprite in
`index.html` outside `#root`, and both the landing shell and `Logo.tsx` draw them with
`<use>`. The shell and React then show the same markup, and the entry carries only ids
and viewBoxes. The full mark, which the header never shows, ships in `LogoMark.tsx`
outside the entry.

**Rejected:** path data in `Logo.tsx` (over the JS budget); an external SVG file (an
extra request on first paint, and the header would be blank until it arrived); a CSS
mask, as the enso used (an image request, and masks cannot hold two token colours in
one layer).

---

## 2026-11-09 — Big titles use a Newsreader display cut, and two first-visit budgets rise for it

**Status:** Active

**Why:** Full variable Newsreader, with its optical-size and weight axes, is 129 KB
roman and 143 KB italic for latin alone. That would have put the first visit at about
485 KB against a 292 KB limit, and the precache at about 1540 KB against 1100. So the
text files pin the optical size at 18 and keep weight 400 to 700. At that cut the note
title and the landing headline lose the finer, narrower shapes Newsreader has at large
sizes. The owner picked Newsreader partly for those titles. After seeing both side by
side, the owner chose a display cut for big titles: one static file, optical size 72,
weight 500, latin roman, 23.2 KB. It is declared as its own family, with Newsreader
behind it for any other glyph. The landing headline moved from weight 300 to 500 to use
it.

The landing page total, measured in the browser until network idle, rose from 287.0 KB
to 307.8 KB. Its limit went from 292 to 309 KB and its target from 300 to 309 KB. The
precache rose from 1083.5 KB to 1106.9 KB. Its limit and target went from 1100 to
1108 KB. Each new value is the measurement rounded up, plus 1 KB.

**Rejected:** The text cut at all sizes. It needed no budget change, but the large titles
looked heavier and rounder.

**Rejected:** A variable display file covering weight 400 to 500. It is 36.2 KB, about
13 KB more, for one weight the titles do not use.

**Rejected:** Full variable Newsreader. It is far over both budgets.

---

## 2026-11-09 — Three plans are ACTIVE while the redesign runs beside the launch plan

**Status:** Superseded by "The cap on ACTIVE plans is four, and comes down to one" (2026-12-27)

**Why:** The cap on ACTIVE plans was one, so that "what are we working on now" has one
answer. The owner started the redesign while the public launch plan was still open, and
split it into two plans: the logo and icons, and the themes and type. They are separate
lanes with separate sessions, and they share one order of work that both plans carry.
The launch plan keeps running. So three plans are ACTIVE, and `MAX_ACTIVE_PLANS` in the
pre-commit hook is 3. The cap returns to one when the two redesign plans are COMPLETE.

**Rejected:** One redesign plan holding both the logo and the themes. The logo needs
drawing and the owner's approval before any code; the font work does not. One plan would
tie the two together.

**Rejected:** Pausing the launch plan. Its work does not wait on the redesign.

---

## 2026-11-09 — The design direction is a calm page and one serif: Newsreader, Courier Prime, grain behind the page

**Status:** Active

**Why:** The owner looked at Bright Spring on mock-ups the same day it was decided and
found it still read as generated: a cream page, a soft serif for headings and one warm
accent is the most common look AI tools produce. The owner wants a look with its own
personality that stays true to "a calm space for your thoughts", and does not want bold
colour. The app is for everyone, so it does not need Tamil-script typefaces. The owner's
other app, Inbax, uses no sans-serif at all, and the owner asked whether that would
work here. The owner chose the following from mock-ups of the landing page, library and
editor. None of it is in the code yet; the values and the order of work belong to the
themes and type plan in `docs/plans/`.

*What stays from Bright Spring.* Green is the brand colour in both themes. Marigold
`#F2A21B` is the one small accent and never carries text on the light page. The leaf
corner stays on note cards and the editor sheet only. The theme follows the device. The
Japanese framing stays dropped.

*Colour.* The light page is near-white, not cream, with white sheets and dark green
ink. The night page is a soft dark green-grey, taken from the unused Mori theme without
its gold. Marigold appears only in the logo sun and the pin.

*Type.* Newsreader for every word: titles, note text, buttons, labels and forms.
Hierarchy comes from size, weight and italic. Newsreader was tested and has no small
capitals, so counts and dates are italic and there are no capital-letter labels, which
is what the three earlier reviews asked for. Fraunces remains only in the wordmark.

*Monospace.* Courier Prime, because a typewriter is the one monospace that says
writing. It is used only for inline code, code blocks and keys copied by hand. Its zero
and capital O look alike. The recovery key is base32, which has no zero, so that does
not affect it.

*Other scripts.* Newsreader and Courier Prime have no Cyrillic or Greek, which the app
shipped before. Literata is the fallback serif for those scripts and loads only when a
note needs it. Monospace in those scripts uses the system font.

*Texture.* A faint, untinted grain on the page background only. Sheets, cards, modals
and inputs are smooth, so the grain reads as a desk under paper. The grain that covered
the whole screen, text included, is removed.

**Rejected:** The cream page. The owner asked why it was there, and the honest answer
was habit. It is the largest part of the generated look.

**Rejected:** Bolder palettes drawn from a silk sari, a doorstep at dawn and a floor
tile. They had a clear source, but they were too loud for a calm writing app.

**Rejected:** Typefaces chosen to draw Tamil and English as one design. The app does not
need to support Tamil writing specially.

**Rejected:** Fraunces for titles with Source Sans 3 for the interface. Two families,
one of them the default humanist sans, read as a template.

**Rejected:** Literata and Vollkorn as the one serif. Literata's upright is quiet and
most of its character is in the italic. Vollkorn is heavy for long notes. Literata is
kept only as the Cyrillic and Greek fallback.

**Rejected:** Geist Serif. It is a display face with one weight and no italic, its tone
is sharp, and it ships in a package many generated sites already use.

**Rejected:** JetBrains Mono. It was made for code editors and looks like one.

**Rejected:** Small capitals for labels. The font has none, and the browser's imitation
is lighter and thinner than the text around it.

**Rejected:** Keeping the full-screen grain. It sits on top of text, and its brown tint
would pull the page back toward cream.

**Erratum 2026-11-10:** Marigold did not ship on the pin. The pin is green, and stays
green: marigold is under 3:1 on the light page, too faint for an icon that shows state.
The day page and the green changed the same day (the entry "The day page becomes a new
leaf").

**Erratum 2026-12-19:** The *Type* and *Other scripts* paragraphs are reversed by the
entry of 2026-12-19: Piazzolla for notes, Commissioner for the interface, no Literata
fallback. Colour, monospace and texture stand.

---

## 2026-11-09 — The logo is a leaf that is a page, with a sun behind it and இ inside the sun

**Status:** Active

**Why:** The owner looked again at the wordmark-and-monogram logo decided earlier the
same day and found it too plain to be a logo. Forty-one sketches followed. The owner
liked three: a quotation mark made of a leaf and a flame, a fan of palm leaves, and a
leaf that is also a page. The third was chosen.

The mark is a green leaf in the shape of the app's leaf corner, with three lines of
text cut out of it. A leaf is a page in English, and the first Tamil books were palm
leaves. A small marigold sun sits behind its top-left corner. The leaf is spring, for
Ishya; the sun is brightness, for Idhanth. Inside the sun, in dark green, is the letter
இ, which both names begin with. It shows only at large sizes. At icon sizes the sun is
plain, so the letter is something to find. The outline of the letter is the one the
owner's Inbax app uses, taken from Noto Serif Tamil, so the two apps share it.

The wordmark stays lowercase "yidhan" in Fraunces. The y is green and the rest is ink:
the name is the y of Ishya joined to the "idhan" of Idhanth.

This is a chosen sketch, not final artwork. The final drawing, the icon tile and the
size at which the letter appears belong to the logo plan in `docs/plans/`. No trademark
clearance has been done.

**Rejected:** The wordmark alone as the logo, with the "yi" monogram as the icon. The
owner found it too plain.

**Rejected:** The letter shown outright, as the mark or on the leaf. The owner wants it
subtle and joined to another idea.

**Rejected:** The letter as the dot on the i of the wordmark. It was the first version
of "a dot that is a letter up close". The owner preferred it inside the sun of the mark.

**Rejected:** The sun in front of the leaf, a leaf without text lines, and a letter in
the same colour family as the sun. The owner asked for lines, the sun behind, and a
letter in a different colour.

**Rejected:** A cream letter. Cream is leaving the palette. A burnt orange letter was
the quietest option; the owner chose dark green.

**Rejected:** A large sun. The owner asked for a smaller one, which is why the letter
only reads at large sizes.

---

## 2026-11-09 — The design direction is Bright Spring: green on paper, a marigold accent, Fraunces and Source Sans 3

**Status:** Superseded by the 2026-11-09 entry "The design direction is a calm page and one serif"

**Why:** Three design reviews (two in `docs/reviews/`, dated 2026-11-08 and 2026-11-09,
and one outside the repo) found these faults between them. The two themes share no brand
colour: light is terracotta, dark is gold. Dark's `#D4AF37` on near-black reads as a
luxury or crypto template. Light's terracotta on greige with a light serif reads as
Claude.ai. The Japanese framing (wabi-sabi, kintsugi, Muji, the enso) has no link to the
name, and the theme called Kintsugi has no gold in it. The owner reviewed all three on
2026-11-09 and decided the following. None of it is in the code yet; the token values
and the order of work belong to a themes and type plan in `docs/plans/`.

*Direction.* Bright Spring, the meaning of the name. The Japanese framing is dropped.
The logo entry below already made this move for the mark; this entry makes it for the
rest of the design.

*Colour.* Green is the brand colour in both themes. The light theme is a paper page.
Marigold `#F2A21B`, the sun in the logo, is the one small accent. It never carries text
on the light page, where it measures 1.9:1. The constraint is one brand across both
themes and the logo: green is the spring, marigold is the brightness, and both are
already in the logo.

*Night.* The page is `#0F1F18` and cards are `#163026`, the logo tile colour. The old
page `#050A06` reads as black on screen, so the green only showed on cards.

*Fonts.* Fraunces for titles and quotes, because it is the logo's font. Source Sans 3
for body text and UI. Cormorant Garamond is removed. Real italic font files are added:
today no italic face is shipped, so every italic is synthesized by the browser.

*Leaf corner.* The asymmetric corner (`2px 24px 4px 24px`) stays on note cards and the
editor sheet only. Applied to every card and small element, it read as a template quirk,
not as a shape with a meaning.

*Editor glow.* It stays, fainter. The reviews flagged glows as a template pattern. One
named the editor glow as worth keeping.

*Default theme.* The theme keeps following the device setting, as the code already
does. One review asked whether light should be the default.

**Rejected:** Persimmon or terracotta as the brand colour. It is too close to the
Claude.ai look, and it has nothing to do with the name.

**Rejected:** Gold in both themes. It turns mustard on a light page.

**Rejected:** Two brand colours, one per theme. That is the fault the reviews found:
switching themes changed the brand.

**Rejected:** Fraunces as the only font. Small UI labels in a serif can look fussy.

**Rejected:** Keeping Cormorant Garamond. Its thin strokes are weak at small sizes and on
dark backgrounds, and it would be a different serif from the logo.

**Rejected:** A fixed default theme, light or dark. A first visit should arrive in the
theme the device is already in.

---

## 2026-11-09 — New logo: a Fraunces wordmark with a sun on the i, and a "yi" monogram as the app icon

**Status:** Superseded by the 2026-11-09 entry "The logo is a leaf that is a page"

**Why:** The owner is moving the product away from its Japanese design language, starting
with the enso mark. The name comes from the owner's children, Ishya (spring) and Idhanth
(brightness). Both names begin with I, written இ in Tamil. The brief: carry spring and
brightness, hide இ well enough that a reader who doesn't know Tamil sees a logo rather
than a letter, and work for a writing app.

The logo is the wordmark: lowercase "yidhan" in Fraunces (SOFT 100, weight 440),
outlined, with a marigold sun as the dot on the i, set on the i's optical centre. Yidhan
stays the product name; "yi" is its monogram. The app icon is that monogram, taken from
the wordmark and cut heavier (weight 560, opsz 24), cream on an evergreen tile
(`#163026`), with the same sun dot. The favicon is a separate drawing of that tile for
16 to 48 px (weight 620, opsz 9, a wider y-i gap and a bigger dot), used on light and dark
tabs alike. A sprout under a sun arch, drawn on the shape of இ, stays as secondary artwork
for the splash screen, empty states and the About page. That is where the Tamil Easter
egg now lives. Existing "yi" apps were checked in the stores. YI Home's icon is a camera
outline, though its screenshots use a sans-serif "yi". The closest icon is YI Smart's
uppercase sans-serif "YI" on blue. The lowercase serif, sun dot and evergreen tile keep
Yidhan apart from both. This is not a trademark clearance. Sources, exports and
the review board are in `images/brand/`. The app
palette is not decided here; the themes are a separate decision.

**Rejected:** The sprout under the sun as the logo (two rounds). Three independent reviews
read it as a gardening, wellness or habit app, and found that the arch read as a doorway,
not a sun. Fixing its geometry would not change what a sprout signals. Reviewers also
recognised இ only once told.

**Rejected:** The letter drawn as one continuous line. Simplifying its crossing loop made
it look like an ear. A faithful tracing was legible as the letter but was not a picture.

**Rejected:** A lone "i" as the icon. A dotted i on a tile is the standard information
icon, and the name starts with Y.

**Rejected:** A "y" with the sun above it, or between its arms. The first reads as ẏ, or a
person with raised arms, and moves the sun off the i, so the icon stops matching the
wordmark. The second reads as a y holding a ball, and the sun clogs the fork at 16px.

**Rejected:** A pen nib in the mark. The owner wanted a logo that suits a writing app, not
one that depicts writing. The writing signal comes from the book typeface.

**Rejected:** A rounded sans wordmark (Outfit). It reads as a wellness app rather than a
place to write.

**Rejected:** A bare, untiled favicon. Its dark letters disappear on dark tab bars, and a
favicon cannot switch with the tab colour reliably.

---

## 2026-11-08 — Public pages get a static document each, built from their components

**Status:** Active

**Why:** Item 60 asks that `/privacy`, `/terms`, `/support`, `/security`, `/changelog` and
`/roadmap` be readable with JavaScript off. Until now each served `index.html`, so a
visitor without scripts saw the landing shell on every one of them, which the 2026-09-10
entry accepted.

Each page now has its own document, `dist/<page>.html`. A script run after `vite build`
renders the page component with `renderToStaticMarkup` and puts the markup where the
landing shell sits in a copy of the built `index.html`: same head, stylesheet, boot.js
and bundle, its own title and canonical URL. `/changelog` and `/roadmap` render from
`src/data/` at every build, so nothing is maintained by hand. Vercel serves the files
through six explicit rewrites ahead of the catch-all; `vite preview` finds them on its
own; the dev server, which the Playwright suite runs against, renders them on request
from the same module.

It is the 2026-09-10 pattern extended, not replaced. Nothing is hydrated: React's root
render replaces the static copy, as it replaces the landing shell. With JavaScript on,
boot.js already adds `boot-hidden` off `/`, and that class now hides the static copy
too, so the page loads exactly as before: hidden, then the public shell renders it. The
static copy shows only when boot.js never ran. Its theme comes from the OS, because the
stored choice needs boot.js; the dark tokens are repeated under
`prefers-color-scheme: dark` for a root with no `data-theme`, generated from the same
theme definition as `index.css`. The theme toggle and Sign in are hidden there, since
they need JavaScript, and the footer and in-text links render as plain links because no
handlers are passed.

The documents stay out of the service worker's precache: the script runs after the
worker is generated, and the budget check forbids any HTML but `index.html` in it. A
visitor with the worker installed has JavaScript and gets `index.html` from the precache
as before. No first-visit budget moves.

**Rejected:** A prerender with hydration — it would show the page sooner with JavaScript
on, but the server render cannot know the stored theme or whether the visitor is
signed in, so the first client render would disagree with it on both, and a signed-in
visitor on `/privacy` starts the app shell, not the public one. That mismatch was the
cost 2026-09-10 declined, and it buys nothing a JavaScript-off reader needs. Showing the
static copy with JavaScript on until React mounts — the lazy page chunk shows a loading
fallback first, so the page would flash from content to spinner to content; a change in
what JavaScript visitors see is out of item 60's scope. Hand-written HTML per route —
the changelog and roadmap change with every release, and copies drift. Precaching the
documents — they serve only visitors who cannot run the worker.

---

## 2026-11-08 — Session Replay waits for the app shell; a budget at its target is capped there

**Status:** Superseded in part by 2026-11-27, "Session Replay is removed". The Replay half
no longer applies; the rule that caps a budget at its target still stands.

**Why:** Item 61 step 5 split the landing page and the public pages into a public shell
that loads no Supabase. With that done, the landing still requested 329 KB before
network idle against the 300 KB target, and 39 KB of it was Session Replay, which step 2
loads right after Sentry on every route but `/s/*`. The proposal's 300 KB arithmetic
counts "Sentry after `load` (~45 without Replay)", so the target assumed Replay was not
on the landing, but step 2 did not do that and nothing said so. Separately, the landing
JS measured 89.9 KB against its 90 KB target. The headroom rule (2026-11-08, "Ratcheted
bundle budgets carry 1 KB of headroom") would set its limit to 91 KB, which lets CI pass a
build that misses the target.

**Decision:** Replay loads once the app shell starts: at startup when the visitor has a
session, an auth callback or a non-public route, or at the handoff when they open
sign-in or leave the public routes. Sentry itself still loads after `load` on every
route, so errors on the public pages are still reported. Replay is still never loaded on
`/s/*`, and that is now checked again at the moment Replay would load, not only at page
start. A budget whose measurement meets its target has its limit capped at the target:
the lower of the target and the measurement plus 1 KB. The landing JS limit is 90 KB.

**Rejected:** Keeping Replay on the landing and leaving the page total over target.
Replays of a static, signed-out page show little, and the target is the item's "done
when".

**Rejected:** A 91 KB limit, following the headroom rule literally. The headroom exists so
small features in the entry path do not each need a budget decision. Since step 5, the
signed-in app is no longer in the landing's path, so features rarely touch it; growth
there past the target should need a decision.

## 2026-11-08 — A client-side conditional write is a launch gate; the server write contract is not

**Status:** Active

**Why:** An outside launch review found what the sync engine's own comments imply: the
note update reads the server row, compares timestamps, then updates filtered only by
id. A write from another device that lands between the read and the update is
overwritten with no conflict shown. The window is one round trip, so it is rare, but the
failure is a lost paragraph, and the plan's own rule says anything that can lose words
jumps the queue. The full fix, roadmap item 35, is a database RPC with an expected
version, a `client_mutation_id` and replay safety: a migration applied by hand, verified
against production, and a new failure mode (a lost response) to handle. That is weeks,
and it is not what the window needs.

**Decision:** Item 159 enters the launch plan: the same update also filters on the
`updated_at` the pre-write read returned, and a zero-row result re-reads the row to tell
stale from missing. Stale raises the existing conflict path with both versions
preserved; missing keeps the current reinsert. Item 35 stays on the roadmap as the
post-launch contract. Item 160, a one-time accessibility pass on the rendered app, also
enters the plan: WCAG AA is a hard constraint in `PRODUCT.md` and nothing has verified
it in a browser.

**Rejected:** Promoting item 35 whole. The RPC's replay safety protects against a lost
response after a successful write, which the current code already tolerates by
re-reading; the migration risk and the hand-applied step are not worth taking in the
week before launch for a window that a filter closes.

**Rejected:** Leaving the race for the writer cohort to find. A silent overwrite is the
one failure a writer cannot report, because nothing tells them it happened.

**Taken from the same review as copy, not items:** the account password and the vault
passphrase named as two different things in setup; "resetting your login does not
unlock your notes" where the reset is requested; what happens on other devices after a
recovery (into item 27); "Nothing to set up" qualified, and a support-page paragraph on
how a one-person free service is maintained (into item 156). **Recorded as roadmap
candidates:** Return to a thought (161), Make a book (162), Share just this passage
(163). **Declined:** moving import earlier than the launch story's eighth slot; Markdown
and JSON import already work, and the preview the review asks for needs the real parser
first.

---

## 2026-11-08 — A new account writes nothing until its recovery key is confirmed

**Status:** Superseded by 2027-01-01 — A new account saves one secret; the recovery key is optional with the suggested passphrase

**Why:** Item 27 sets new accounts up straight into the wrapped vault with a recovery
key. The key design covers migrating existing accounts (§3) and making a recovery key
for a vault that exists (§2.4); it says nothing about creating an account. Two choices
fell out. First, when to write: the passphrase is chosen in step 1 and the recovery key
is confirmed in step 2, and a tab can close in between. A vault written at step 1 with
no recovery key is the state the item forbids, and if the writer did not keep the
generated passphrase, nothing could open it. Second, what `K` is and what the legacy
fields say: the design makes `K` random, but a new account still needs
`encryption_salt`, which is what marks it as set up.

**Decision:** Step 1 only computes: a random 64-byte `K`, its wrap under an Argon2id KEK,
the vault key-check. Everything stays in memory until the writer has typed the
recovery key back. Then one `updateUser` call writes `encryption_salt`, a legacy
key-check made under a random key that is thrown away, and the whole vault including
`recoveryWrap`. An interruption before that write leaves the account unset, and the
next sign-in starts setup again at step 1; after it, the account is complete. The
write is refused when the account gained an `encryption_salt` since the page loaded.
The legacy key-check is retired from the start, as after a passphrase change: the
legacy derivation can never produce a random `K`, so an old client and the legacy
fallback answer "wrong passphrase" for a new account and fail closed. The suggested
passphrase is six words from the BIP-0039 English list with 217 words removed, about
65 bits; Argon2id at 64 MB per guess puts that out of reach of an offline search.

**Rejected:**
- *Write the vault at step 1 and mark the setup pending until the recovery key is
  saved.* The next sign-in could resume at step 2, but an account abandoned at step 1
  with an unsaved generated passphrase would hold a vault nothing can open.
- *Derive `K` from the passphrase, as the legacy setup did, so old clients can open new
  accounts.* It keeps `K` tied to the first passphrase, which the design moves away
  from (§1), and an old client could only open the account until the first passphrase
  change anyway.
- *Keep the legacy setup and let the first unlock migrate.* That is a second
  Argon2id run and a window with no vault and no recovery key, which the item rules out.
- *Seven words, about 76 bits.* Longer to type on a second device, for margin the
  Argon2id cost already provides.

**Revisit:** Item 136, when the vault moves to a table with a conditional write: the
"already set up" check becomes part of the write instead of a read before it. Item 86,
if a new account can write locally before its email is confirmed: setup would then have
to run before the first note.

---

## 2026-11-08 — A passphrase set after recovery retires the legacy key-check

**Status:** Active

**Why:** Item 26 runs §2.1 of the key design after a recovery-key unlock. §2.1 step 5
and §3.3 say to re-encrypt the legacy `encryption_key_check` so that an old client
opens with the *new* passphrase and not the old one. That cannot be built. The legacy
path uses whatever Argon2id derives from the passphrase and `encryption_salt` as the
note key. For a new passphrase that is never `K`, so a legacy key-check that the new
passphrase verifies would unlock with the wrong key: notes would not open, and new
notes would be written under a key no other device holds. The same holds for the
legacy fallback in this client (2026-11-08, the vault fallback entry).

**Decision:** The write that sets the new passphrase replaces the legacy key-check with
one made under a random key that is thrown away. No passphrase verifies it. An old
client, and the legacy fallback, answer "wrong passphrase" for both the old and the
new one, and fail closed. `encryption_salt` is left as it is. Item 25 should reuse
this. Two smaller choices made with it: the recovery key keeps working after it is
used, so the printed kit stays valid; and the keys a recovery key opens are held back
until the new passphrase is saved, so a refresh in between asks for the recovery key
again rather than skipping the new passphrase.

**Rejected:**
- *Re-encrypt the legacy key-check for the new passphrase, as §2.1 step 5 reads.* It
  unlocks old clients with the wrong key.
- *Leave the legacy key-check alone.* The old passphrase would keep opening the vault
  on an old client and on the legacy fallback, which is the revocation that did not
  happen that §3.3 warns about.
- *Retire the recovery key once used, and show a new one.* Safer if the key was seen
  while typed, but it adds a second kit to the moment the writer is already locked
  out, and replacing it is one step in Settings.

**Revisit:** Item 136, when the vault moves to a table with a conditional write. Item
25 and item 26's writes are then compare-and-set; today they are a fresh read, the
write and a read-back.

---

## 2026-11-08 — Ratcheted bundle budgets carry 1 KB of headroom

**Status:** Active

**Why:** The first-visit budgets (item 61) ratchet: each landed step lowers the limit to
what it measured. PR #246 set three limits at the exact measurement, rounded up to the
next KB, which left between 0 and 300 bytes of room. The next two PRs failed the build
for growth they could not avoid: #248 adds about 190 bytes to the app shell because the
decision to keep a released note's editor mounted has to run in `App`, and #247 adds
about 200 bytes for the vault unlock. Each would have needed its own budget decision for
a change smaller than a comment, and the second would have failed after the first landed.
The same tight limits also failed every Vercel preview, because Vercel inlines the
production Supabase key, which does not compress, and measures a few hundred bytes more
than CI's placeholder build.

**Decision:** A ratcheted limit is the CI measurement after the last landed step, rounded
up to the next whole KB, plus 1 KB. Limits still only move down, each time a step lands,
to the new measurement plus 1 KB. The targets in the proposal are unchanged. CI is the
only gate: on Vercel the script prints the same report as a warning and the deploy
proceeds (`e769d27`).

**Rejected:** Zero headroom, with a `DECISIONS.md` entry per PR that grows the entry path.
It turns every feature into a budget negotiation over bytes that a comment would outweigh,
and it blocks a lose-words fix behind a process step.

**Rejected:** Percentage headroom. One per cent of the app shell is 3.4 KB, enough for
the creep the ratchet exists to stop. One KB bounds creep between steps to less than the
smallest step saves.

**Rejected:** Moving #248's hook out of the entry path to fit. The hook decides whether the
editor stays mounted, which is `App`'s decision, and the review fixes it carries are the
point of the change.

---

## 2026-11-08 — A vault that does not open falls back to the legacy key path

**Status:** Active

**Why:** Item 24 adds the wrapped master key. The design says to read
`vault.wrappedKey` first and fall back to the legacy derivation only when the vault
is absent. It does not say what happens when the vault is present and does not
open. Read strictly, that is a wrong passphrase, and a corrupted or mis-written
vault would lock the user out on every new client, even though the legacy fields
still describe the same `K` and an old client still opens the account. Item 24's
rule is that a failed migration never leaves a user locked out.

**Decision:** When the vault is readable but does not unwrap, or unwraps and fails
its key-check, the unlock tries the legacy derivation with the same passphrase. If
the legacy key-check verifies, the vault unlocks with those keys and the event is
reported. The vault is never overwritten in that case. A vault with a version this
client does not know, or a malformed one, is treated the same way: legacy path, no
overwrite. A wrong passphrase on a migrated account now costs two Argon2id
derivations instead of one.

**Rejected:**
- *Fail closed on a vault that does not open.* Safe for secrecy, but it turns any
  bad vault write into a lockout on the current client, with no recovery short of
  an old client.
- *Rewrite the vault when the legacy path succeeds.* It would repair corruption,
  but it would also overwrite state this client does not understand. After item 25
  or 103 a mismatch can mean the vault is newer than the legacy fields, and
  overwriting it would undo a key change.

**Revisit:** Item 25. Once a passphrase change re-encrypts the legacy key-check
(design §3.3), the legacy path stops opening with a retired passphrase, so the
fallback cannot reopen one. Item 25 should confirm that and keep a test for it.
When a later release removes the legacy fields, the fallback goes with them.

---

## 2026-11-07 — The execution plan is superseded by a public launch plan

**Status:** Active

**Why:** The improvement plan had emptied its **Now** list; what remained was one
testing item blocked on the maintainer and the validation cohort. A fresh review
of the app against the landing page found that three promises on that page run
ahead of the product: "nothing to set up" leads to a passphrase that cannot be
recovered; "free and open source" has no licence file behind it; "not even us" has
no outside review behind it. Two more things fail under load rather than at rest:
the built-in Supabase auth email, and a first visit that pulls 270 KB of script and
a 6 MB precache. None of these is a feature. A plan organised around lanes of
product work had no place to say "these come before anyone is invited".

**Decision:** Open `docs/plans/2026-11-07-public-launch-plan.md` as the one ACTIVE
plan and flip the execution plan to SUPERSEDED. **Now** holds only launch blockers,
moved out of the roadmap with their "done when" intact (items 24, 26, 27, 60, 61,
81, 85, 86, 111) plus four new ones (154 licence, 155 page titles and sitemap, 156
honest hero, 157 domain and plan). **Next** lists the features to build after
launch, in order, but does not promote them: they stay on the roadmap, which owns
their acceptance tests, until each enters **Now**. Open bugs #205 and #207 gate the
launch from the issue tracker, not from the plan.

**Rejected:** Promoting the feature list into the plan as well. Twenty-five items in
one ACTIVE plan is a roadmap with a different heading, and it would have moved every
"done when" out of the file that owns it before anyone had decided to build them.

**Rejected:** Promoting item 104 (independent security review) as a launch blocker.
It needs item 101 (encrypted tag names), which is weeks of work, and an unmet need
cannot be promoted. Item 156 is the fallback: the hero claims only what the security
page can already back, and links to it.

**Rejected:** Leaving the old plan ACTIVE with a new "Launch" lane. Its lanes were
closed or shipped and its lookup table is history; a launch is a change of intent,
and the working agreement says a change of intent is a new plan.

**Revisit when:** the launch has happened. The plan then flips to COMPLETE and the
next plan starts from **Next**, reordered by whatever the first real writers say.

---

## 2026-09-14 — Modal focus containment uses `inert`, not a portal with `showModal()`

**Status:** Active

**Why:** The auth close-confirmation renders as a sibling of the auth dialog, and both
carried `aria-modal="true"` at once — a state some assistive technology, VoiceOver and
Safari notably, announces as two active modal containers. #189 proposed the textbook
remedy: portal the confirmation to `document.body` and call `showModal()` for a native
focus trap.

**Decision:** Mark the dialog behind the confirmation `inert` and drop its `aria-modal`,
leaving exactly one live container. `inert` also makes the form genuinely unreachable
rather than merely unlabelled, which is the half that actually traps a keyboard user.

**Rejected:** The portal plus `showModal()` route, for two reasons found by checking
before following it. jsdom does not implement `showModal` — `typeof dialog.showModal` is
`undefined` — so the native focus trap that is the whole point of the change could not be
asserted in any test. And `createPortal` appears nowhere else in this codebase, so one
call site would introduce a pattern the repo does not otherwise use.

**Revisit when:** several places need real portalled modals. At that point `showModal()`
is worth taking as a shared component, with whatever test-environment shim it needs, not
as a one-off here.

---

## 2026-09-14 — A leading raw-HTML block ends at the first blank line, not at the end of the file

**Status:** Active

**Why:** `markdownToHtml` short-circuited on its first line: an input opening with a
block tag was returned as sanitized raw HTML in its entirety. That shortcut exists to
reverse our own export fallback — `htmlToMarkdown` stores a note as a raw HTML block
when the regex serializer would mangle it — but `App.tsx` calls the same function on
arbitrary uploaded `.md` files, where it misfires. A note that merely *opens* with a
literal tag, say one about HTML starting `<p> tags define paragraphs...`, had its
entire remainder returned verbatim, so real Markdown below rendered as literal text.
CommonMark explicitly permits a leading raw-HTML block followed by Markdown, so this
was valid input we mishandled. Filed as #208.

The import path cannot tell "our own fallback block" from "a Markdown file that starts
with a tag" by inspection — there is nothing to compare an arbitrary upload against,
unlike the export path, which guards its fallback with a round-trip check.

**Decision:** Honour CommonMark's own rule. A raw HTML block runs until the first blank
line; everything after it is parsed as Markdown. Our export fallback is a single block
with nothing after it — Tiptap's `getHTML()` emits no blank lines — so it still returns
verbatim and already-exported files keep round-tripping unchanged.

**Rejected:** An explicit marker or fenced wrapper around fallback blocks on export.
It would make the two cases distinguishable, but it changes the export format and
breaks every file already exported, to fix input we can handle correctly without it.

**Rejected:** Accepting the limitation and documenting it. The failure is silent and
looks like corruption to the person importing; no notice makes that acceptable.

**Cost:** The passthrough is now recursive over blank-line-separated blocks. The
remainder must have its leading blank lines stripped before recursing or a remainder
that itself opens with a tag matches at offset zero and recurses forever — that bug
was written and caught by its own test before merge.

---

## 2026-09-14 — Markdown export stays synchronous, and its cost is accepted

**Status:** Active

**Why:** `htmlToMarkdown` verifies its own output before returning it, falling back to
a raw sanitized HTML block when the conversion would be lossy. Because Tiptap always
emits a top-level block element, essentially every real note takes that path, so every
note pays sanitize → convert → sanitize → compare on top of the conversion. Measured in
jsdom: ~9ms for a twenty-paragraph note, and a whole library in one pass ran ~0.9s at
100 notes, ~5s at 500, ~19s at 1000 — the import ceiling. A full account backup is
exactly where a user has the most notes. Filed as #209.

**Decision:** Keep the verification, keep the loop synchronous, and accept the cost —
which #209's own acceptance criteria allow, as the alternative to not blocking.

**Rejected:** Chunking the loop and yielding to the main thread between batches. This
was implemented first and reverted during review of #240. `downloadFile` triggers the
download by clicking an anchor, and browsers only honour a programmatic download while
the user activation from the originating gesture is still live. Yielding pushes that
click past many event-loop turns — on a 500-note library, several seconds and hundreds
of task boundaries after the click — so the very libraries the change was meant to help
are the ones whose download a browser may silently decline. A slow export the user
waits through is a far better failure than a backup that appears to succeed and saves
nothing. The synchronous call is now pinned by a test that fails if any `await` is
introduced before `downloadFile`.

**Rejected:** Verifying only constructs the serializer is known to struggle with. It
would cut the cost most, but the check is the thing standing between a lossy regex
conversion and a silently corrupted note, and the list of constructs it must cover is
the same list that has no tripwire today.

**Rejected:** Caching by content hash. It helps a repeat export of an unchanged library
and does nothing for the first one, which is the case that hurts.

**Left open:** Making a large export responsive needs a progress indicator and a second
user gesture to save, or the conversion moved to a worker. Both are UI changes rather
than a yield, and neither belongs in a cleanup PR.

---

## 2026-09-10 — One toolbar per width in the editor

**Status:** Active

**Why:** PR #219 kept the inline toolbar on every desktop width and added the vertical
sidebar beside it from 1100px, so that every command stayed mouse-reachable from one
surface. On a wide screen that put two toolbars on one note: a strip under the title and
a rail in the margin, both offering Bold, Italic and the rest. Two surfaces for one job
is the opposite of the quiet page the product promises, and the sidebar's overflow menu
already lists every command, so the sidebar can carry the wide layout alone. From
1100px the inline toolbar is hidden again wherever the sidebar renders, as it was before
#219. 768px to 1099px keeps the inline toolbar; phones keep the bottom one. Touch
tablets never render the sidebar, so they keep the inline toolbar at every width —
before #219 they had no toolbar at all above 1100px, which is the one thing #219's
layout fixed and this keeps. The Playwright reachability check now also asserts that
exactly one surface is visible at each width.

**Rejected:** Keeping both and dimming the inline toolbar — the count is the problem,
not the contrast. Dropping the sidebar instead — it is the surface that was there first
and the one the wide layout was designed around. A preference — a setting hands the
decision back to the writer.

## 2026-09-10 — A static first screen in the shell, not a prerender

**Status:** Active

**Why:** The app mounts into an empty root, so a share link opened to a blank page until
the whole bundle had arrived and run. Roadmap item 60's answer is to prerender the public
routes and hydrate, and it is a weeks-long item because hydration has to agree with two
things that live only in the browser: the theme, and whether the visitor is signed in.
Launch needed the first second fixed now. So `index.html` carries a static copy of the
landing's first screen, styled by an inline block that mirrors the landing CSS and both
themes, and a tiny same-origin script runs before paint to set the theme the way
`useAppTheme` would and to hide the shell on any path but `/` or when a Supabase
session key exists. React's root render replaces the shell's children, so there is no
hydration and nothing to keep in sync at runtime; the only coupling is copy and CSS
values, which the shell's comment says to keep in step. The script is a file rather than
inline because the Content Security Policy allows only same-origin scripts, and a hash
would have to change with every edit.

**Rejected:** Prerendering with hydration now — the mismatch risk on theme and session is
the whole of item 60's cost, and it is not worth carrying before launch. A loading
spinner in the shell — it fixes the blank page by showing a different nothing. Showing the
shell on every route without JavaScript — it does, and that is accepted: a visitor with
scripts off cannot use the app anyway, and the shell at least says what Yidhan is.

**Erratum 2026-11-08:** The accepted limitation, the landing shell on every route without
JavaScript, is superseded for the six public pages by item 60 ("Public pages get a
static document each, built from their components"). Every other route still serves
`index.html` and its shell.

---

## 2026-09-10 — The landing page shows the product beside the promise

**Status:** Active

**Why:** Four landing pages have shipped since January and none turned a visitor's
attention into a sentence about what Yidhan is. The archive blamed the first three on
their arrangement — a headline beside a product card, the shape of every SaaS hero. The
fourth removed the product entirely and led with mood, and it failed the same way. The
common factor was never the layout. In every version the copy pitched a feeling and never
said "notes", the card showed fiction, and the encryption promise arrived last and hedged.
The fourth also revealed a plain textarea as its signature moment while the real editor
sat one route away.

This version names the product in the headline, carries both messages in the
sub-headline — nothing to set up, locked on the device before it syncs — and renders the
real editor beside them as a static picture under an overlay button, so the page shows the
editor rather than imitating one. Every "Try writing" opens the Practice Space draft at
every width; the account is asked for from inside the Practice Space, or from one link
under the preview. Proof is one line of facts and the promise is stated once. The Practice
Space starters became four short personal notes so the landing samples and the Practice
Space agree about what a first note looks like.

**Rejected:** A single centred column with the editor below the headline — it cannot hold
a headline, a sub-headline, a button, a legible editor and a proof line in one 1440×900
viewport without shrinking the editor, which is the one thing that must not shrink. A live
editor in the hero — a textarea demonstrates nothing the real editor does not, and on a
phone the keyboard fights any in-place transition; the one-tap route from item 45 stands.
A full-bleed dark trust band, a proof rail with dividers and a "Why Yidhan" nav item — the
elements that make a page read as a product site; the calm is in the chrome, not the
columns. Deferring the privacy message below the fold — it is the answer to "why not the
notes app already on the phone", and the unencrypted trial is disclosed once in the
preview footer rather than by hedging the promise three times.

**Erratum 2026-12-12:** The overlay on the editor picture no longer opens a blank
draft. On trial, it opens the note the picture shows (entry of 2026-12-12). The "Try
writing" buttons still open the blank draft, and the hero still holds no live editor.

---

## 2026-09-10 — The editor's header title waits for the scroll, and its width floor moves into JS

**Status:** Active

**Why:** The note title rendered twice (ledger item 83). The header copy was hidden by
`hidden sm:inline`, so a phone in portrait was fine and everything from 640px up was
not: a phone in landscape, a small tablet, and every desktop sitting at the top of a
note showed the title twice.

The cheaper fix was to hide the header copy on mobile through `useMobileDetect()`
instead of the CSS breakpoint. It was rejected. It swaps one width test for another and
leaves the desktop duplication in place, which is the same defect at a width nobody
called mobile.

The header copy is a scroll-to-top button. It has nothing to say while the title it
scrolls to is on screen, so it now appears only once the editable title has passed under
the header. Its `display` is written straight to the node from a rAF-throttled scroll
handler, the same pattern as the manuscript glow, because scrolling the editor must not
re-render it. Focus mode is checked in the same expression: it strips the chrome, and a
fix for a doubled title must not put chrome back.

The 640px floor survives, but as a term in that expression rather than a `sm:` class.
Below it the header is already logo, save status, delete, theme and avatar, which leaves
far less than the 200px the breadcrumb reserves — it would overflow the row, and
WhisperBack already offers scrolling back at every width. Leaving the floor in CSS would have meant two owners of one
question, which is how the original defect read: a class that answered "is there room?"
being used to answer "is this a duplicate?".

Scroll is not the only thing that moves a title. A rotation into landscape crosses the
width floor without scrolling, and the resume chip and the remote-update banner are in
flow above the writing area, so showing one carries the title back under the reader's
eye at an unchanged scroll position. The handler therefore listens for resize and
watches the scroll container's own children, not just scroll.

---

## 2026-09-10 — List view goes back to the roadmap unbuilt

**Status:** Active

**Why:** Item 30 — a one-line-per-note list view with a header toggle — was the last
item in Lane E and the only one left that was not blocked on the maintainer. It was
deferred rather than started, on the grounds that it makes the app more complicated.

A second layout is not one feature. Every library feature now has to work in both:
temporal chapters, keyboard navigation, the preview mask and age fade, ranked search
results, and the arrange controls — five things that shipped in the last two days
alone. The plan itself expected the cost: item 99 exists to virtualize the list once
someone measures 2,000 notes, which reads as an admission that item 30 ships something
slow and fixes it later.

Nothing in the product said a list view was wanted. `PRODUCT.md` describes a calm
surface, and the cards are that surface. Item 87 — the validation cohort of 8 to 12
writers — is the mechanism for finding out what readers actually want, and it is now
unblocked. Building a second layout before asking would be answering a question nobody
had put.

So it returns to `docs/roadmap.md` with a start condition rather than a number: when the
cohort asks for one. Items 98 and 99 keep depending on it and stay deferred behind it.

**Rejected:** Building it now because it was already in the plan — being in the plan is
not evidence, and the plan's own rules say order changes when a real writer or a
measurement says so. Refusing it permanently in `PRODUCT.md` — this is a "not now", not a
principle; a writer with two thousand notes may well want a denser view, and that is
exactly what the cohort would surface.

---

## 2026-09-08 — The in-memory search index stays on the main thread

**Status:** Active

**Why:** Item 51 says to add a Worker only after measurement shows the main thread is
a problem. A local 10,000-note generator now lives beside the search tests; it does not
pretend to be item 80's fixture, which has not been built. On this machine, 40 mixed
queries measured 42.13 ms at p95 and 79.91 ms at the maximum. Building the index took
306.98 ms, and reconciling one edited note and running its query took 11.13 ms. The
benchmark excludes HTML-to-text sanitization because item 11 already owns and caches
that cost; it measures the index work item 51 adds.

Those numbers leave the 200 ms query budget clear and show that the incremental path is
short. The hook therefore keeps synchronous query results and a component-owned index.
The index contains plaintext title and content only in process memory. It is never
exported or connected to localStorage, IndexedDB, or a network API. Persisting an
encrypted index remains item 142.

**Rejected:** A Worker now — it would add asynchronous lifecycle, message ordering, and
plaintext copies across the thread boundary without fixing a measured latency problem.
Move the same index behind a Worker only if browser measurements on real libraries show
long main-thread tasks or the 200 ms p95 budget fails.

---

## 2026-09-08 — MiniSearch earns the search dependency

**Status:** Active

**Why:** Item 51 needs ranked title and content fields, controlled fuzziness, and exact
incremental add, replace, and removal. MiniSearch supplies those primitives directly.
It has no runtime dependencies, supports a per-field boost and edit-distance cutoff,
and lets the hook remove the exact old document before adding its replacement. The app
still places every title match ahead of content-only matches explicitly, then uses the
library score within those tiers.

The feature increases the production entry chunk by 19,638 bytes raw and 6,787 bytes
gzip against the same `origin/main` build. That is a real runtime cost, but it replaces
a linear scan with the ranking, prefix search, fuzziness, and mutable index this item
requires. Fuzzy matching starts at four characters, is weighted below exact and prefix
matches, and is capped at two edits. Quoted phrases stay exact.

**Rejected:** FlexSearch — its strongest advantages are raw throughput, configurable
tokenizers and encoders, and built-in Worker variants. The measured workload does not
need a Worker, and its tokenizer/encoder approach would require more policy around
field-result merging and typo tolerance than this search contract needs. A hand-built
index was also rejected: it would save a small bundle addition by taking ownership of
ranking and fuzzy-search correctness indefinitely.

---

## 2026-09-08 — Chapter grouping owns the within-chapter order

**Status:** Active

**Why:** Item 48 lets the reader pick which timestamp decides a chapter and how notes
order inside one. The order could have lived in `useVisibleNotes`, which already sorted
the library before filtering, with `groupNotesByChapter` left as a pure grouper. It
lives in `groupNotesByChapter` instead, because that function is called twice per render
from two places: `ChapteredLibrary` to draw the cards, and `useLibraryCardNavigation` to
build the keyboard order. A sort held anywhere else is a sort the second caller can
disagree with, and a keyboard that walks notes in an order the reader cannot see is the
same defect shape item 43 shipped six of.

Two rules fall out of the same reasoning. Pinned notes ignore the basis — a pinned note
is pinned whichever timestamp is read — while the order *within* Pinned does follow the
chosen sort, since Pinned is a chapter like any other. And grouping only reorders: every
note in, exactly once out, under any arrangement. Nothing about the reader's choice may
filter, or a search result would quietly stop being one.

Ties are broken explicitly — newest edit, then id — rather than left to `Array.sort`
stability over whatever order the caller happened to supply. Duplicate titles and
identical timestamps are common (an untitled note, a bulk import), and an order that
depends on the input order shuffles when an unrelated note changes.

**Rejected:** Sorting in `useVisibleNotes` and leaving grouping pure — the two callers
drift, as above. Sorting in `ChapterSection` — the keyboard order never sees it at all,
and item 49 is in that file. Making the card's timestamp follow the basis in the same
change — it is the right thing to do and is recorded as unfinished in
`docs/progress.md`, but it lands in `ChapterSection` and `NoteCard` alongside item 49's
age-fade work, so it waits for that to land rather than colliding with it.

---

## 2026-09-08 — Back to one ACTIVE plan

**Status:** Superseded by "The cap on ACTIVE plans is four, and comes down to one" (2026-12-27)

**Why:** The documentation overhaul shipped. Every box in its Execution section
is ticked and the six canonical docs it installed are the ones in use, so it is
COMPLETE and lives in `docs/archive/`. The second lane no longer exists.

The exception that raised `MAX_ACTIVE_PLANS` to 2 named that specific pair of
plans. An exception that outlives the thing it was granted for stops being an
exception and quietly becomes the default — which is the drift the cap exists to
prevent. The comment in `.githooks/pre-commit` justifying the 2 named a plan now
sitting in the archive, so it would have been false on its face.

The cap is 1 again. Raising it is still allowed and still needs an entry here
saying why, which is the same door the overhaul came through.

**Rejected:** Leaving the cap at 2 because a second plan might be wanted later —
nothing is using the slot today, and raising it again costs one paragraph at the
moment there is a real second lane, which is when the decision can actually be
judged. Deleting the cap now that the exception is spent — the cap is the only
thing that stopped nine documents claiming to own "now".

---

## 2026-09-08 — Adversarial cases are written before the happy path

**Status:** Active

**Why:** Item 43 (keyboard navigation over library cards) passed every gate —
typecheck, lint, the export audit, 1,255 unit tests and the browser suite — while
carrying six bugs. A second push fixed five and passed again with the sixth still
there. None were in the new code by itself. All six were where it met old code:

- `Delete` destroyed Practice Space notes outright, with no undo. The signed-in
  path fades with an Undo toast. A keystroke could take words back with no way
  to recover them.
- `Enter`, `P` and `Delete` acted on the selected card after `Tab` had moved focus
  to another control.
- Card shortcuts stayed armed behind an open dialog, including one that appears on
  its own and so never moves focus off the card.
- `P` passed the current pin state where the caller expects the desired one, so it
  never toggled.
- Selection could move to a card outside the viewport, with nothing scrolled.
- `Cmd/Ctrl+K` stopped focusing Practice Space search after leaving and returning
  to `/demo`, because the shortcut was rerouted through component state guarded by
  a module-scoped value that does not reset with it.

The item's "done when" was "library usable without a mouse; focus ring visible".
That says what the feature does. Tests written from it checked that and nothing
else, so every check passed. No test asked the other question: where should this
*not* fire? Acceptance criteria should keep saying what done means, so the fix is
in how tests are written, not in rewriting the criteria.

**Rejected:** Raising the coverage threshold or requiring a test count per item —
coverage was already enforced and already green; the gap was the kind of case
written, not the number. Requiring a reviewer sign-off before merge — the defects
survived an automated review pass and a human read of the summary, and a second
pair of eyes on the same happy-path framing finds the same nothing. Writing the
rule as "test edge cases" — too vague to act on, which is why the rule in
`CLAUDE.md` names the shapes: the other surface, behind a dialog, the wrong
target, after a remount.

---

## 2026-09-08 — The Playwright failure report is not uploaded from a credentialed CI run

**Status:** Active

**Why:** A Playwright failure report embeds the values typed into the page, in
plaintext. Verified with a canary string on the branch that made the `e2e` job
live: `playwright-report/data/<hash>.md` — the error-context attachment written on
every failure — renders the accessibility tree as
`textbox "Password" [active]: <the value>`, and the trace zip carries the same
string four more times across the action log and the source snapshot.
`type="password"` on the input is a rendering mask, not value redaction.

That matters because `loginUser()` now types the vault passphrase. Once
`E2E_TEST_PASSWORD` and `E2E_TEST_PASSPHRASE` are set as repository secrets, one
failing authenticated test would publish the test account's password *and* its
vault passphrase to anyone who can read the run's artifacts. The passphrase is
E2EE key material; the repository already treats leaked test credentials as an
incident (`docs/setup/e2e-testing-setup.md`, 2025-12-28).

So the upload step is gated on the credentials being *absent*. Without them there
is nothing to leak — the placeholders are in the workflow file — so the report
still uploads for the runs contributors and forks actually debug. A credentialed
run that fails prints a notice instead, pointing at local reproduction.

The cost is accepted and real: an authenticated test that fails only in CI has no
downloadable trace, which is exactly the case item 153 will care about. The fix
when that bites is a redaction pass over the report before upload, not re-opening
the upload.

**Rejected:** Turning off `trace` and `video` — the plainest leak is
error-context, which is written on the first failure whether or not tracing is on,
so this looks like a fix and is not one. Uploading with a shorter retention or a
restricted artifact — retention is not a permission, and the exposure is to
everyone who can read the run either way. Scrubbing the secrets out of the report
in the job — the right long-term answer, but a redaction pass that misses one
encoding fails open silently, and this PR should not be where that is written
under time pressure. Doing nothing because no secrets are configured yet — this
PR is precisely what makes the credentialed path executable for the first time.

---

## 2026-09-08 — The browser suite runs on placeholder Supabase values, not behind a secret gate

**Status:** Active

**Why:** `npm run e2e` had a CI job that was gated, step by step, on the
`VITE_SUPABASE_URL` secret being present. No secret was ever added, so the job
passed in seconds having run nothing. That is worse than no job: the suite read
as coverage while `e2e/auth.spec.ts` sat on `main` asserting behaviour item 45
had already replaced, green through CI on two PRs (#223).

`src/lib/supabase.ts` throws at import without a URL and anon key, so the app
cannot boot without them and the gate looked forced. It is not. The
unauthenticated half of the suite makes no Supabase network call — it exercises
routing, 404s, the public pages, the Practice Space (localStorage only), editor
fluency and cross-tab sync-lock ownership. Measured on this commit against
`https://placeholder.invalid`: 66 passed, 128 skipped, 0 failed across Desktop Chrome
and Pixel 5 — the same 66 the issue measured. 33 of the 97 tests per project need no
credentials. The
one unauthenticated spec that does POST to Supabase, "shows error for invalid
credentials", already accepts a connectivity error as a pass, so an unreachable
host is a pass by its own terms.

So the job now supplies placeholders when the secrets are absent and runs
unconditionally. A fork, a first-time contributor and the maintainer all get the
same gating suite; real secrets, when present, override the placeholders and add
the 64 authenticated tests per project on top.

The cost is accepted: the unauthenticated specs now prove only that the app works
against a Supabase that is not there. Any future spec that needs a real server
belongs in the authenticated half, which still skips without credentials. If a
spec is ever added that quietly depends on a reachable Supabase, it will fail on
forks first, which is the right place to find out.

**Rejected:** Keeping the gate on the Supabase secrets and ungating only once the
maintainer adds them — it leaves #223 open and keeps the job reading as coverage
it does not provide, and it makes contributor PRs and forks permanently ungated
even after the secrets land. Pointing the placeholder at a real but empty
Supabase project — a second project to provision and pay attention to, to buy
network calls that no unauthenticated spec makes. Splitting the suite into two
jobs, one ungated and one gated — the skip logic in `e2e/fixtures.ts` already
draws that line per test, and duplicating it in the workflow gives two places to
keep in agreement.

---

## 2026-09-07 — Two ACTIVE plans are allowed, capped at two

**Status:** Superseded by "Back to one ACTIVE plan" (2026-09-08)

**Why:** The one-ACTIVE-plan rule exists so "what are we working on now" has a
single answer. Two lanes were genuinely in flight and orthogonal: the product
engineering ledger and the documentation overhaul. Forcing one to PROPOSAL would
have made the file lie about what was being worked on, which is the failure the
rule was meant to prevent, not an instance of following it.

The cap was raised to two in `.githooks/pre-commit` rather than removed, so a
third ACTIVE plan still fails and raising it again requires an entry here saying
why. The `Last verified` requirement now applies to every ACTIVE plan, not just
the first one found.

The cost is accepted and real: with two ACTIVE plans, "now" has two answers, and
that only stays legible while the lanes stay orthogonal. If two ACTIVE plans ever
contend for the same files or the same week, close one.

**Rejected:** Deleting the cap entirely — it is the only thing stopping the
drift back to nine owners of "now". Keeping the overhaul at PROPOSAL — an ACTIVE
plan is supposed to describe reality, and the overhaul was reality. A per-lane
ACTIVE allowance — inventing a lane concept to justify a count of two is more
structure than the problem needs.

---

## 2026-09-07 — The execution ledger owns only committed work

**Status:** Active

**Why:** The 60KB ledger was the ninth owner of "what's true now", and it had
become internally inconsistent: items 5–22 appeared in **both** its Next and Done
tables, contradicting its own stated rule that every item sits in exactly one of
four lists. A file that contradicts itself cannot be the answer to "what next".

Split along ownership lines: shipped items to `docs/progress.md`, the 128
deferred items to `docs/roadmap.md`, review-coverage appendices frozen in
`docs/archive/`. Item numbers were preserved through the move because commit
messages, PR titles and GitHub issues cross-reference them — renumbering would
have broken that for no gain. The ledger keeps Now and Next only.

**Rejected:** Leaving the deferred items in the plan — a plan holding 128
someday-items is a roadmap wearing a plan's header, and it is what let the Next
list go stale unnoticed. Renumbering into the roadmap's own scheme.

---

## 2026-09-07 — The docs corpus is quarantined behind a retrieval lane rather than curated in place

**Status:** Active

**Why:** 132 of 169 markdown files had not been touched since the first commit in
visible history while 99 code commits landed on top. 45 live-lane docs still named
the pre-rebrand product "Zenote"; 21 described a share target that had been
deliberately removed. Stale docs are written in the same authoritative present
tense as current ones, so retrieval cannot tell them apart and a grep returns
confident wrong answers. Moving them to a flat `docs/archive/` excluded by a
repo-root `.ignore` fixes retrieval, which is the thing that actually hurts,
without destroying history.

**Rejected:** Per-document triage — it re-litigates the same judgment 95 times and
still leaves the reader trusting whatever survives. Deleting the corpus — archiving
is reversible and costs nothing. Warning banners on stale files — they help a human
reading one file and do nothing for a grep, which is how these docs are actually
read.

---

## 2026-09-07 — One owner per fact; six canonical docs, and no `status.md`

**Status:** Active

**Why:** Nine files claimed to own "what's true now" — `CLAUDE.md`, `README.md`,
`docs/Index.md`, `prd.md`, `roadmap.md`, `backlog.md`, the execution ledger, the
launch-readiness assessment, and `src/data/changelog.ts`. Three were separately
marked "Living Document", and `backlog.md` opened by deferring to the ledger. Every
task paid to reconcile them. Each fact now has exactly one owner and every other doc
links to it.

`status.md` is deliberately absent: it fails the update-trigger test. Nothing
compels a solo developer to refresh a standing summary, so it rots silently. The
one ACTIVE plan in `docs/plans/` owns "now" instead, because work moving *is* the
event that forces the plan to change.

**Rejected:** An `ARCHITECTURE.md` — its real content is invariants, and invariants
belong always-loaded in `CLAUDE.md` where an agent cannot violate what is in
context. Creating it would either duplicate tier 0 or move invariants out of
guaranteed context. Revisit only once `CLAUDE.md` genuinely overflows.

---

## 2026-09-07 — The instruction layer drops rituals that compensated for weaker harnesses

**Status:** Active

**Why:** `CLAUDE.md` mandated a per-document `Author: Claude (Opus 4.x)` header, an
`## Original Prompt` block, and a `-claude` filename suffix. 95 docs carried the
attribution across four different Opus versions, 86 carried the prompt block, and 77
files carried an agent-name suffix. All three encode *who typed it*, not what it is,
and the suffix actively misleads once a different model edits the file. A
409-line hand-maintained `docs/Index.md` and a context-exhaustion handoff prompt
served the same era. Agents glob and grep; the routing table is already in context.

**Erratum 2026-11-27:** The ban on naming a model in a doc was lifted; see 2026-11-27,
"Docs may name a model again". The header and the suffix stay gone.

**Rejected:** Renaming the 77 suffixed files — pure churn, and the archive is
non-authoritative anyway. Stripping stale headers from surviving docs — the same
churn for a smaller corpus.

---

## 2026-09-04 — Service worker `registerType` stays `'autoUpdate'`

**Status:** Active

**Why:** Under `'prompt'`, a new worker parks in `waiting` until the page posts
`SKIP_WAITING` — but a client running stale code cannot post it. Browsers stayed
pinned to an old precached shell indefinitely. This is what stranded clients on
pre-hardening code against an already-migrated database. The failure is invisible
in the main E2E suite because it runs against the dev server, which produces no
service worker at all; `npm run e2e:sw` exists specifically to cover it against a
real build.

**Rejected:** `'prompt'` with an update toast — it is the more polite UX and it is
exactly what broke. The politeness is worthless if the client that needs the update
is the one that cannot ask for it.

---

## 2026-09-04 — Fonts are self-hosted, never fetched from Google Fonts

**Status:** Active

**Why:** A third-party font origin is a privacy leak and a CSP hole on an app whose
entire proposition is that notes are private. Subsets live in `src/assets/fonts/`,
`font-src` in `vercel.json` allows `'self'` only, and the service worker precaches
them. Runtime font caching with `statuses: [0, 200]` is specifically avoided — it
can pin a browser to fallback fonts permanently.

**Rejected:** Google Fonts CDN for the smaller bundle and edge caching.

---

## 2026-07-14 — Account deletion is server-owned, with a 14-day grace period

**Status:** Active

**Why:** Client-driven deletion cannot be trusted to complete, and immediate
deletion has no recovery path for a mistaken or coerced action. A service-role
worker processes due requests, re-checks cancellation state, deletes app data,
deletes the Supabase Auth user, and writes an audit trail. OAuth accounts verify by
server-checked email OTP: typed-email confirmation is not proof of control of the
account.

**Rejected:** Immediate hard delete on request. Typed-email confirmation for OAuth
users — it proves the user knows their address, which is public information.

---

## 2026-06-21 — Server note rows must be encrypted; no plaintext compatibility path

**Status:** Active

**Why:** `launch_security_hardening.sql` requires encrypted payload metadata and
empty plaintext `title`/`content` columns, and intentionally *fails* if existing
rows violate that. A migration that silently tolerates bad rows leaves them
forever. Legacy plaintext rows were repaired before hardening and the repair tooling
was then removed: keeping a repair UI in launch builds means keeping a code path
that reads plaintext notes, which is the thing being eliminated. If preflight ever
reports unsafe rows again that is a data incident, and the app should fail closed.

**Rejected:** A tolerant migration plus a repair UI. It keeps the vulnerable read
path alive indefinitely to serve a population that should be empty.

---

## 2026-06-21 — `default_user_id_to_auth_uid.sql` is required, not optional

**Status:** Active

**Why:** Clients stopped sending `user_id` on note and tag inserts. Without the
column default, every create fails RLS (`42501`) or NOT NULL (`23502`) and blocks in
the sync queue. Because migrations are applied by hand, a client shipped ahead of
its migration fails **only on writes**, silently, while reads keep working — which
looks like a sync bug rather than a missing migration. `verify_migration_state.sql`
exists to catch exactly this drift.

**Rejected:** Continuing to send `user_id` from the client.

---

## 2026-03-22 — Dark themes use polarity-flipped CTAs

**Status:** Active

**Why:** The "gold luminance trap": darkening gold enough to carry white text at AA
produces dull olive. Dark themes instead use a bright gold background with dark
text. Measured contrast — Kintsugi 5.44:1, Washi 7.10:1, Midnight 8.55:1, Mori
7.29:1 — clears AA everywhere and AAA on the dark themes.

**Rejected:** A single CTA treatment across all themes with per-theme darkening.

---

## 2026-02-21 — Tags stay plaintext while note title and content are encrypted

**Status:** Active

**Why:** Notes are encrypted as a title+content JSON blob under AES-256-GCM with
AAD (`noteId:userId`), which prevents note-swapping. Tags are deliberately left in
plaintext so filtering, the `note_tags` junction, and RLS scoping stay server-side
queries. Encrypting tags would force every filter to become a full client-side
decrypt pass over the library.

**Rejected:** Encrypting tag names too. The metadata leak is real and accepted:
tag *names* are visible to the server, note contents are not.
