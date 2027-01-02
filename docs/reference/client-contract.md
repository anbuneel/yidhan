# Client contract

What every Yidhan client must do so the same encrypted notes open on all of them: the
web app, the iPhone app and the Android app. This file owns these rules. The app plans
in `docs/plans/` point here and do not restate them.

The text was moved on 2026-12-25 from `docs/plans/2026-12-11-ios-swiftui-app-plan.md`
without changing a rule, so it still names Swift pitfalls, iOS sessions (165, 169) and
that plan's open questions. What differs in Kotlin is in
`docs/plans/2026-12-25-android-kotlin-app-plan.md`. The rules for realtime events and
conflicts are in `CLAUDE.md`, under **Architectural invariants**.

The fixtures that check the contract are in `tests/contract-fixtures/`. A `web-*.json`
file is written by the web code, a `swift-*.json` file by the Swift tests, and each is
read by the other side.

## Web behaviours to match (settled 2026-12-12)

The web app settled these after the design review of 2026-12-12 (`DECISIONS.md`, same
date). The iPhone screens should behave the same way, so a note looks the same on both.

- **A note opens with the caret in the body.** A blank note too. The title is optional.
- **An untitled note shows its first line as its title** in the list, cut near 80
  characters at a word end. Display only: the stored title stays empty, so do not write
  the first line into the payload.
- **Delete is not a standing button in the editor.** On the web it is the last item in
  the "Note actions" menu. Use the iOS equivalent, not a toolbar trash icon.
- **The iPhone note screen** puts the title first, its tags on one line under it, then the
  text. "Synced", "Saved here" and "Not saved" sit in the middle of the top bar, and an
  empty note shows none of them. The bar under the text holds Bold, Italic, Heading 1,
  Bullet list, Checklist, Link, Undo and ⋯, with nothing to scroll. ⋯ puts every other
  command, as words, in the keyboard's place (`EditorCommand`).
- **An empty note says "Add a title" and "Start writing."**, in the size of note text. The
  title keeps its full line height while empty, so typing one moves nothing. A name for an
  untitled note elsewhere (a file, a copy, a card) is still "Untitled".
- **A long preview ends with an ellipsis.** Note text is never faded.
- **An empty search says "No matching notes"** and offers a way to clear it.
- **Sharing says "Stop sharing", not "Revoke".**
- **Exports say they are not encrypted.**
- **Cards are the default, and List is the other choice**, as on the web. A card is the
  white sheet with the leaf corner, the title, up to five lines of preview, two tag names
  and the date. A row is the title, one line of preview, one tag and the date
  (`docs/ui-layout.md`, Note Card and List Row). The View menu sits in the library's top
  bar; the choice is remembered per account on the device under the web's key
  (`DECISIONS.md`, 2026-12-15). This replaces "a native list is the natural default on
  iPhone".
- **Chapters are Pinned, This week, each month of this year, then each past year**, newest
  first (`DECISIONS.md`, 2027-01-01). This week is today and the seven days before it; it
  wins over the month and the year. Months and years fold to one line with a count and open
  in place. They start closed from 20 notes, except that the newest starts open when nothing
  is pinned and nothing is from this week. The rule is `getChapterForDate` and `startsOpen`
  in `src/utils/temporalGrouping.ts`. The iPhone (`LibraryTime.swift`) and Android
  (`LibraryTime.kt`) follow the same rule.
- **Search, New note and the tag filter sit at the bottom of the library.** From iOS 26
  search and New note share the bottom toolbar row, with the tag words above it. Before
  iOS 26 search stays at the top (`DECISIONS.md`, 2026-12-15).

## The encryption contract

The Swift code must reproduce `src/lib/encryption.ts`, `vaultKey.ts`,
`vaultMetadata.ts`, `recoveryKey.ts`, `recoveryKeyFormat.ts` and
`src/utils/encryptedBackup.ts` exactly, and the service procedures in
`src/services/vaultUnlock.ts`, `accountSetup.ts` and `recoveryKit.ts` that call them.
Each line below is a place where a plausible Swift default produces data the web
cannot read, or loses access to data it could read.

**Wire format**

- Every AES-256-GCM ciphertext is stored as `ciphertext || 16-byte tag`, standard
  base64, with the 12-byte IV in its own field. CryptoKit's `SealedBox.combined` puts
  the nonce in front, and `.ciphertext` leaves the tag off: use
  `sealedBox.ciphertext + sealedBox.tag`, and split the last 16 bytes off on decrypt.
- UUIDs are lowercase in every AAD and every stored id. Swift's `uuidString` is
  uppercase, so lowercase it before use. Tests include mixed-case input.
- Binary values are standard base64, except share tokens and the share key, which are
  unpadded base64url.
- A passphrase is its UTF-8 bytes as typed: no trim, no Unicode normalisation
  (hash-wasm does none). Vectors include a non-ASCII passphrase in composed and
  decomposed forms, which must derive different keys.
- A new passphrase (setup, recovery reset, change) must pass the web's policy
  (`validatePassphrasePolicy`): at least 12 UTF-16 code units, at least two character
  classes, and a strength score of at least 2 from `evaluatePassphraseStrength`. Port
  both functions, with vectors from the web for passing and failing passphrases.

**Keys**

- Every account key costs 3 passes over 64 MiB (65,536 KiB) with one lane, Argon2
  version 1.3 (`ARGON2_PARAMS` in `encryption.ts`). Another cost derives another key.
- Legacy derivation: Argon2id over the passphrase and the 16-byte `encryption_salt`,
  64 bytes out. The first 32 bytes are the AES-256-GCM key, the last 32 the
  HMAC-SHA-256 key.
- Vault: a 32-byte KEK from Argon2id over a 16-byte `kekSalt`; the 64-byte `K` wrapped
  with AES-256-GCM, AAD `vault:<userId>:<wrapVersion>`.
- Recovery wrap: the 32-byte recovery key is the AES-256-GCM key itself, **with no
  Argon2id**. It wraps the same `K` with AAD `vault-recovery:<userId>:<recoveryVersion>`.
- `wrapVersion`, `keyCheckVersion` and `recoveryVersion` start at 1. A new recovery key
  is stored with the last `recoveryVersion` plus one.
- A vault or recovery wrap that reads as `unsupported` or `malformed`
  (`vaultMetadata.ts`) is never overwritten. Making a recovery key over one is refused,
  writes nothing and tells the reader why (#429).
- **Legacy fallback** (`vaultUnlock.ts`, `DECISIONS.md` 2026-11-08): when the vault is
  `malformed` or `unsupported`, or does not open with the passphrase, try the legacy
  derivation. Unlock only if the legacy key check verifies, and never replace the
  vault. Permission to unlock and permission to migrate are separate decisions.

**Key checks**

- The plaintext is the sentinel `yidhan-key-check-v1`, encrypted under the AES half
  of `K`, never under the KEK.
- Format v1 has no AAD. Format v2 uses AAD `yidhan-key-check:<userId>:v2`.
- **`vault.keyCheck` always uses format v2.** `vault.keyCheckVersion` is a generation
  counter that starts at 1 and rises with every key change; it is not the format.
  Reading 1 as format v1 fails every vault unlock.
- `encryption_key_check` on an unmigrated account carries its own format version,
  stored as a string, a number or not at all (`parseKeyCheckVersion`). An unknown
  version refuses to unlock.
- Every restore path verifies the key check before unlocking, Face ID included.
- A re-wrap keeps `K`, so a key check made before a passphrase change still verifies
  after it. Only `keyCheckVersion` shows that the passphrase changed (see 106).
- Five wrong passphrases in a row close the passphrase form for one minute, counted by
  user. A wrong recovery key does not count.

**The vault table**

An account's key records are one row in `account_vaults`: `encryption_salt`, the three
`encryption_key_check` fields, `encryption_version` and `vault`, under those names, in the JSON column
`data`, with a `revision` beside it. The reasons are in
`docs/plans/2026-12-21-vault-table-design.md`, and the database's own rules in
`supabase/migrations/add_account_vaults.sql`. The web (`vaultStore.ts`, `vaultWrites.ts`,
`vaultMarker.ts`), Android (`SupabaseMetadataStore.kt`) and the iPhone (`SupabaseMetadataStore.swift`,
and `SupabaseMetadataReader` in `SupabaseAuthGateway.swift`) use the table. Each app needs
`schema_version` 2.

*Reading*

Ask for the row: `account_vaults?select=user_id,data,revision&user_id=eq.<user>`. Only when the answer
is "no row", ask the auth server too (`getUser`), with the same session. There are four answers:

| The server says | It means | The app |
|---|---|---|
| A row | Set up | Unlocks from it |
| No row, and `user_metadata` holds neither an `encryption_salt` nor a `vault` | Not set up | Shows setup |
| No row, and `user_metadata` holds either of them, the marker below included | It has a key, and not in the table | Never shows setup. Says "Could not reach your account", and to write to us if it keeps happening |
| Nothing, or an error, to either request | Not known | Never shows setup. No connection is told apart from an error |

- Any value but a missing one or `null` in those two fields counts, an empty text too. The database's
  insert trigger asks the same.
- A row with no salt, with the marker as its salt or with no revision is an error, not a new account.
- A 401 from the table is a refused token. Its 403 and 404 are about the table, and end no session. The
  table trusts a token until it runs out, so a session that was ended elsewhere can still read for up to
  an hour, until the next refresh.
- On the phones both requests go around "The first contact with the server" below. That contact waits for this
  read, so a read that waited for it would never end.

*Writing*

- **An update** sends the whole `data` it read with the change merged in, and `revision: n + 1`,
  filtered on `user_id` and `revision = n`, and asks for the row back. The base is always a read of the
  row made for this write, never a copy.
- **No row back** means that this request wrote nothing. Read again. If the row holds what this device
  sent, its own write landed earlier and lost its answer: done. Otherwise another device won: write
  nothing, and tell the reader.
- **No answer at all** is neither "saved" nor "nothing changed". The next try reads first, and
  recognises its own write.
- **A setup** is an insert of `data` alone: a client may not send `user_id` or `revision`. `23505` is another
  device that was first, and `23514` a key in `user_metadata`. Read again, as above.
- Never an upsert, and never a blind retry.
- `revision` moves with every write, a new recovery key included. It never says that the passphrase
  changed, and it is not in the copy on a phone.

*The marker*

- An app from before the table reads a missing salt in `user_metadata` as a new account, and would make a
  second key. So the app that set the account up leaves a marker there: `encryption_salt: "moved"` and
  `vault: { "version": 2 }`. Migration B leaves the same one.
- Write it only once the row is known to be stored: the database refuses to set up an account that has a
  salt there. Every unlock with the passphrase, online, does it again, for a marker that was lost.
- First ask `getUser` with one token. Write with that same token, and only if the answer is this user and
  holds neither field. Nobody waits for it, and a failure shows nothing.
- `moved` is not a salt. It is never read as key records and never stored as a copy. A phone stores a copy
  only when the salt is valid base64, which `moved` is not.

*An app that is updated*

- Its last copy of the records came from `user_metadata`. The row began as the same records, so the copy
  still opens the notes without a connection, and the first contact checks it like any other.
- If the passphrase was changed in the table since, that contact locks the app and says so.
- A copy that holds the marker counts as no copy.

*Where the apps differ, on purpose:*

- When the server says "not set up" and the device still holds a copy, the web says that it could not
  reach the account, and a phone deletes the copy and shows setup.
- The web shows one message, "Could not reach your account", for no connection and for an error.
- The web asks for `data` and `revision` only. When there is no row, it asks the auth server in whatever
  session the browser has by then, and an answer for another user is "not known".

**Metadata writes**

The key records are written by the service procedures, not by the `vaultKey.ts`
functions alone. Port those procedures and their checks. "Fresh" below is a read of the row, and every
write follows "The vault table" above.

- Read fresh immediately before every write. Merge the
  change into the raw object (`{ ...fresh.raw, ...next }`) so fields this build does
  not know survive. Never decode `vault` into a Codable struct and encode it back, and
  never write a cached copy.
- Before writing a re-wrap, compare `vault.wrappedKey` with the fresh row. If another
  device changed it, stop and say so (`recoveryKit.ts`).
- A re-wrap is one write: the new wrap, `wrapVersion` and `keyCheckVersion` each up by
  one, **the recovery wrap carried over** (`rewrapVault` returns a vault without it),
  and `retiredLegacyKeyCheck`. Without the retired check, the old passphrase still
  unlocks a migrated account through the legacy fallback. Read back afterwards and
  confirm the new wrap is stored.
- Migration (`migrateToWrappedKey` in `vaultUnlock.ts`) runs only after a legacy unlock of
  an account whose vault is `absent`, with the passphrase that unlock used. Refuse unless
  `K` opens the legacy key check. Read fresh after Argon2id and stop if the user changed or
  a vault is there in any form. Write the whole vault in one write that leaves the legacy
  fields alone, then read back and confirm a complete vault.
- The key-check upgrade (`upgradeLegacyKeyCheck`) runs only after the legacy key check
  has verified in format v1. It writes the three `encryption_key_check` fields and nothing
  else.
- New account setup (`accountSetup.ts`): refuse if `encryption_salt` already exists,
  because another device finished first. Write `encryption_salt`, `retiredLegacyKeyCheck`,
  `encryption_version: 1` and the vault, with any recovery wrap, in one write, then read
  back. Nothing is written before the reader passes the check below.
  - **Their own passphrase:** a recovery key is required. They type it back, and the wrap
    must reopen to `K`.
  - **The suggested passphrase:** a recovery key is optional. They type two of the six
    words, at random positions, ignoring case and outer spaces. `recoveryWrap` is left out
    of the vault, never null or empty. The setup procedure itself refuses this for a
    passphrase the app did not suggest, because the server cannot tell them apart.
  - A retry that sent no recovery wrap knows its own write by the salt, `wrappedKey` and
    `keyCheck`. A wrap it finds there is another device's, and stays.
  - An app may leave the recovery key out only if it can make one after setup. All three do.
- The reminder: an account with no recovery wrap is reminded in the library once it holds
  five notes, the two starter notes counted. "Not now" ends it for that account on that
  device. It never shows over a wrap that is `malformed` or `unsupported`, or on a client
  too old to write. No app offers a recovery key after every unlock.

**The copy of the key records**

A phone app unlocks without a connection from a copy of the account's key records on that phone:
Android (`KeyRecords.kt`, `KeyRecordCopy.kt`) and the iPhone (`KeyRecords.swift`, `KeyRecordCopy.swift`).
The reasons and the security trade are in `DECISIONS.md`, 2026-12-26.

This section binds the phones only. The web keeps its own copy of the row in `localStorage`, by the rules
in `docs/plans/2026-12-21-vault-table-design.md`, which differ from these.

*What it holds*

- The user id, `encryption_salt`, the three `encryption_key_check` fields, and `vault` without
  `recoveryWrap`. Known fields only. A vault this build cannot read is left out.
- Never a passphrase, a key, a recovery key, the recovery wrap or any other metadata.
- `encryption_salt` as the word `moved` is not a salt. It says that the records are in the vault table.
  It is never stored as key records, whatever stands beside it.
- One copy, of one user. It is stored encrypted by a key that does not leave the phone's Keystore or
  Keychain, and is in no phone backup.

*When it changes*

- Every read of the account's row replaces it, and it is built from the row only. If the account is not
  set up, it is deleted. If the account has a key and not in the table, it is neither used nor replaced.
  An answer to a read that began before a newer one, or before the last write was answered, is not kept:
  it may hold what was there before the write.
- It is deleted right before any insert or update of the row is sent. The marker is not such a write.
  The write waits until the copy is off the disk, since the app can end at any moment. Whether the write
  may still go is asked after that. The read-back stores the new one.
- It is deleted by a sign-out, an account deletion, a session the server refuses, a lost sign-in, a
  sign-in as someone else, and the check below. A lock and an auto-lock keep it. A stored sign-in that
  cannot be read right now is not a lost one: show sign-in, and delete neither the copy nor the Face ID or
  fingerprint key.
- When it cannot be encrypted or written, the old one still goes. A copy that could not be deleted is
  not used.
- The iPhone's Keychain outlives the app, so the first launch after an install deletes it.

*When it is used*

- Only to unlock with the passphrase or with Face ID or a fingerprint, and only when the read of the
  account failed for lack of a connection.
- "No connection" is any failure before an HTTP status: DNS, connect, TLS, a timeout, a dropped answer.
  Any status is an answer, and so is a body that does not parse, or one that says there is no vault. The
  copy is then not used. A cancelled request is neither: it opens nothing and says nothing about the
  connection.
- The token refresh is part of the read. No answer to it is no connection. A refresh token refused for
  good is a refused session. A 429 or a 5xx is an answer.
- A copy of another user is refused. A missing, damaged or unreadable copy means "no copy", and the
  app says that there is no connection. It never means "no vault", so setup never shows.
- The unlock verifies the key check, as always. A wrong passphrase counts towards the lockout. A
  stored Face ID or fingerprint key must match the copy's `keyCheckVersion`.
- It is never the base for a write. An unlock from it runs no migration and no key-check upgrade, does
  not offer or turn on Face ID or a fingerprint, and a recovery key does not open it. The iPhone also
  does not store the Face ID key again, as it does after every other passphrase unlock.
- What such an unlock skips stays skipped until the next unlock, also after the check below has passed.
  The one exception is a reader who turns Face ID or a fingerprint on in Settings: that asks the server
  first.

*What the reader sees*

| When | Text |
|---|---|
| No connection and no copy, by passphrase, Face ID or fingerprint | "Unlock failed: Network error. Please check your connection" |
| A wrong passphrase, checked against the copy | The usual line, then "You’re offline: a passphrase changed on another device works here once you’re back online." |
| The check below finds a change | "Your passphrase was changed on another device. Unlock with the new one." |
| Turning Face ID or a fingerprint on without a connection | Android: "You’re offline. Turning this on needs a connection." The iPhone names Face ID or Touch ID in place of "this" |

*The first contact with the server*

- After an unlock from the copy, the account is read before any other request goes out: a pull, a
  send, live updates, a letter, a backup, the background send. Requests that wait share that read. The
  read is also made when the connection returns and when the app comes to the front.
- Only the token calls, the read itself and the server sign-out go around this. No socket opens before it.
- When that read fails, nothing else is sent, the notes stay open and the next request asks again.
- A request that waits for that read never hangs. When the vault closes meanwhile, the apps differ, because
  only one of them sends while it is locked. The iPhone sends nothing then, so the request fails at once and
  its change stays queued. On Android it goes on waiting, and is sent once the server has answered the read.
- An answer about an earlier unlock says nothing about a later one.
- The unlock stands when the held `K` opens the fresh key check, and `vault.wrappedKey` and
  `vault.keyCheckVersion` are the copy's. `K` alone is not enough: a new passphrase wraps the same
  `K`. An account that had no vault stands with none, or with one at `wrapVersion` 1 and
  `keyCheckVersion` 1, which another device's migration made. A new recovery key changes nothing here.
- Otherwise the passphrase or the key was changed on another device. In this order the app deletes the
  stored Face ID or fingerprint key, locks, deletes the copy, and says why. The lock saves the words on
  screen first, while the key still works. The queue stays. Android sends it as it is while locked: it is
  ciphertext. The iPhone sends nothing while locked, so it goes out after the next unlock.
- A session the server refuses at this point goes to sign-in, as anywhere else. The copy and the Face ID
  or fingerprint key go, and no note about a changed passphrase shows.
- Until a send is confirmed, a note edited after such an unlock is not "Synced".

**Notes**

- Title and content as one JSON blob, AES-256-GCM, 12-byte random IV, AAD
  `<noteId>:<userId>`.
- Content hash: HMAC-SHA-256 over `JSON.stringify({ title, content })`, stored as
  standard base64. **Swift's `JSONEncoder` does not produce the same bytes**: it
  escapes `/` and does not promise key order. Write the two-key JSON by hand with
  ECMAScript's string escaping: `\"`, `\\`, `\b`, `\f`, `\n`, `\r`, `\t`, other
  characters below U+0020 as lowercase `\u00xx`, and nothing else escaped. Vectors
  cover slashes, quotes, control characters, emoji and non-Latin text.
- A decrypted blob containing a lone surrogate (`\udxxx`) fails Swift's JSON decoder.
  Treat that note as locked: show the locked card, never save over it. The web stored such
  notes until 2026-12-26. Since then it replaces each half with U+FFFD before it encrypts and
  hashes, and Android refuses the save.
- Title rule: trim, then refuse more than 200 UTF-16 code units. The title is plain
  text, stored as typed and shown as text. Content is capped at 500,000 UTF-16 code
  units. Count with `utf16.count`, not `count`. A title iOS stores over the limit makes
  every web save of that note fail. Vectors come from the web code.
- **#174 made this rule true on the web (merged 2026-12-12, #326).** Before it,
  `validateNoteTitle` ran the title through DOMPurify, which returns HTML: `a < b & c`
  was stored as `a &lt; b &amp; c` and shown that way, and `if a<b then` was stored as
  `if a`. Matching that in Swift would have needed a browser-grade HTML tokenizer. Titles
  already stored with entities are shown as stored, as the web shows them now.

**Letters**

- A fresh 32-byte key per share, AAD `share:<token>:v1`. The token is 16 random
  bytes as unpadded base64url. The link is `/s/<token>[/<slug>]#k=<43 characters>`.
- The payload is `{ version: 1, title, content, tags: [{ name, color }], sharedAt }`
  with `sharedAt` in ISO 8601; the stored record has `version: 1`.
- `note_shares` holds one row per note, revoked and expired rows included
  (`unique(note_id)`). Sharing a note that has a row updates it with a new token, new
  ciphertext and `revoked_at: null`, so the old link stops working (`createNoteShare`
  in `notes.ts`). Revoking sets `revoked_at`. The IV column is `iv`, not
  `encryption_iv`. The public reads a letter only through `fetch_shared_note`.
- Expiry is 1, 7 or 30 days, capped at 30 by the database. A device clock running
  ahead makes a 30-day letter fail the cap with `23514`; allow for that and test it.

**Encrypted backups**

- `.yidhan` files (`encryptedBackup.ts`): envelope format `yidhan-backup`, version 1,
  its own backup passphrase, a fresh salt, a 32-byte Argon2id output used directly as
  the AES-256-GCM key, and AAD `yidhan-backup:<formatVersion>:<salt string as written
  in the file>`.
- KDF parameters are read from the file, memory in KiB, and refused outside the web's
  bounds. The decrypted payload is the version 2 account export.
- Every app writes one Argon2id lane (`parallelism` 1), and every app refuses a file that
  names 2 to 4, with its own reason and before it derives a key. It is not a wrong
  passphrase. Below 1 or above 4 the file is damaged.
- Every app writes UTF-8, and every app refuses a file, or a decrypted payload, that is not
  UTF-8. A byte order mark in front of the file is ignored.
- A form that any released version wrote must still open. Before a reader refuses a form,
  check the history of all three writers.
- The backup reader accepts up to 50 MiB, but the web's import screen refuses any file
  over 10 MiB before it checks for a backup (`useImport.ts`). A backup larger than
  10 MiB does not import on the web today. That is a web bug, #175.

**Recovery key text**

- 32 bytes as 52 unpadded RFC 4648 base32 characters, in groups of four.
- The parser ignores case, spaces and hyphens, reads `0`, `1`, `8` as `O`, `I`, `B`,
  and rejects a final character whose four spare bits are not zero.

**Golden vectors, both ways.** `scripts/crypto-vectors.mjs` runs the web code with
fixed salts and IVs and writes `tests/contract-fixtures/web-vectors.json`.
Swift tests decrypt and re-derive every vector. Swift writes `swift-vectors.json`;
a Vitest test decrypts those with the web code. Kotlin does the same with
`kotlin-vectors.json`, and Swift and Kotlin read each other's file. The vectors cover
every item above, including new-account, migration, re-wrap, backup envelope and title
outputs.

**CI scope.** `contract-checks` in `ci.yml` runs on every PR and every push to `main`
(required under `ci-passed`) and fails if any generated theme or contract fixture in
`tests/contract-fixtures/` is stale. Because of that, the native workflows trigger only
on files their tests or builds actually read:

- `ios.yml`: `ios/**`, `tests/contract-fixtures/**`, `src/data/passphraseWords.ts`,
  `src/components/PassphraseSetup.tsx`, `.github/workflows/ios.yml`. When neither `ios/**`
  nor `ios.yml` changed, `core-tests` runs and the Xcode `build` job skips.
- `android.yml`: `android/**`, `tests/contract-fixtures/**`, `src/data/passphraseWords.ts`,
  `src/components/PassphraseSetup.tsx`, `src/components/logoPaths.ts`, `ios/Yidhan/Fonts/**`,
  `ios/YidhanCore/Sources/YidhanStore/StoreSchema.swift`, `.github/workflows/android.yml`.

A web change that alters any contract output must regenerate the fixture or generated
theme file to pass `contract-checks`, which then triggers the native workflows.

## Sync rules

**Before any write**

- Port the schema guard (`schemaVersion.ts`) with iOS's own required version. A
  database known to be behind blocks writes; an unreachable one allows offline work.
  A migration iOS depends on bumps both versions, and `verify_migration_state.sql`
  reads `applied` before that build ships.

**Queue and batches**

- Writes go to the local store and a queue first; the queue survives app kill.
- A batch ends when an entry crosses between entities and noteTag links, **and** when
  the same `entityType:entityId` appears again. **Batches run one after another**;
  within one batch, up to 6 entries run at once (`SYNC_BATCH_CONCURRENCY_LIMIT`).
- Retries stop at 5 (`MAX_SYNC_RETRIES`). Retryable errors are classified by
  structured code (HTTP, Postgres, PostgREST, `URLError`), never by message text:
  `23503` (a noteTag racing its parent) retries; `23505` on a `note_tags` insert is
  ignored.
- Stale entries (over 24 h, 3 or more retries, non-create) auto-block.
- Creates check first whether the row already exists, so a retried create does not
  duplicate.

**Writes**

- Note inserts and updates send `title: ''` and `content: ''`, and leave out
  `user_id`; the database fills it from `auth.uid()`.
- **Insert mapping:** send `created_at` and `display_updated_at` from the client;
  never send `updated_at`. The database sets it to now, which puts an imported note
  ahead of every other device's pull cursor. An old `updated_at` would put it behind,
  and that device would never pull it; the membership scan only reconciles deletions.
- Updates filter on `updated_at` equal to the server's **raw** timestamp string.
  Parsing it to a `Date` drops Postgres microseconds and breaks the comparison.
- A zero-row update re-reads the server row and handles four cases: RLS hid the
  returned row (retry, never reinsert); the content changed (conflict); only metadata
  changed (`pinned`, `deleted_at`, `display_updated_at`; merge once and retry); the
  row is gone (rebuild from the local encrypted record).
- A rebuild re-queues the note's tag links, which the server's cascade deleted, and
  clears queued creates for that note (`settleRebuiltNote`).
- No conflict is raised when the content hashes match.
- Tags are `UNIQUE(user_id, name)`. The web checks for an existing tag by id only, so
  the same name created offline on two devices fails with `23505` and blocks. iOS does
  better: on `23505` for a tag create, fetch the server tag with that name, re-point
  local note links to its id, and drop the local duplicate. A tag colour must be a
  `TAG_COLORS` key.

**Pulls**

- `fullSync` runs pull then push under one lock. `pauseSync` and `resumeSync` stop it
  during key changes.
- Notes and tags pull independently. The pull cursor is stored, one for notes and one for
  tags: the newest `updated_at` a finished pull has read. A send and a live change never
  move it, and neither does a pull that fails part way. Without a cursor, or when a
  confirmed content hash is missing, everything is read.
- So a client's own changes come back in its next pull. A row that is already here is left
  alone and does not count as pulled. So is one over unsent words, or of a note whose
  permanent delete still waits. Under a waiting pin, fade or restore, the cursor stops
  before the row, so it is read again.
- One unencrypted note row stops the pull: nothing of it is stored or deleted.
- The first download on a device keeps the same rules as a pull: it never stores a row older
  than the one here, and never removes a row that arrived after its lists were read. On the
  phones it is a pull. The web's runs beside the sync when it is slow, and only its merge
  takes the sync lock.
- Every pull scans all note ids and all tag ids, paginated, and deletes local synced
  rows the server no longer has. **If any page fails, nothing is deleted.**
- Every read and write of notes, tags and links goes out with a token of the account whose
  store it is, checked for each request. The anon key and another account's token get empty
  lists and no error, so an answer without that token is a failed read, never an empty library.
- Web only so far: when those id lists hold a row this device lacks and has not deleted, all
  notes (or tags) are read again in the same pull. The phones do not notice such a gap.
- `reconcileNoteTags` runs a full paginated scan on every pull.
- Plaintext server or local rows fail the read closed.
- `display_updated_at` is tracked apart from the server's `updated_at`. A trigger sets
  it to now on any update that leaves it unchanged, so pin and trash move it.
- "Synced" only after a server-confirmed content hash, and only over the words that hash is of. A
  row read from the server, by a pull or live, confirms its own words and no others. A word
  still being composed is not saved, so the label claims neither "Synced" nor "Saved here" over it.
