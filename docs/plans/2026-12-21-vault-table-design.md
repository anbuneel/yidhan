Status: ACTIVE
Last verified: 2026-12-26

# Move the vault into its own table (item 136)

The design for roadmap item 136. Approved by the owner on 2026-12-21; the answers are under
**Decisions**. Pull request 1 (the database) added `add_account_vaults.sql`. Pull request 2
(the web) moved the web in #400. Since this was written, the Kotlin app replaced the Android
wrapper around the web build (`DECISIONS.md`, 2026-12-25). It moved in #469, and the
iPhone in #472. Pull request 4 adds migration B and its undo script, for the owner to run.

It replaces two parts of `2026-09-07-key-migration-and-rotation-design.md`: where the
vault lives (§1.1) and how a write is made conditional (§4.1). The keys, wraps and key
checks do not change. No note is re-encrypted.

## In short

- A new table, `account_vaults`, holds one row per account with the six encryption
  fields that are in `user_metadata` today.
- Every write names the revision it read. If another device wrote first, the database
  refuses it.
- The move takes two hand-run migrations, which can run on the same day. The first copies
  every account. The second runs once the new clients are live, and removes the fields
  from `user_metadata`.
- There are no users yet (owner, 2026-12-21), so nothing keeps old clients working
  through the move. That removes the riskiest part, triggers on `auth.users`.
- No client copies anything, so there is no half-moved account to recover from.
- It lands before the first TestFlight build.

## Why move it

1. **Writes cannot be made safe where it is.** `updateUser` has no condition, so two
   devices can both change the passphrase and both report success. Items 25 (passphrase
   change) and 103 (key rotation) wait on this.
2. **The auth server rewrites the whole column.** `UpdateUserMetaData` in
   `supabase/auth` loads the user, merges in memory and writes all of
   `raw_user_meta_data`. It does this for a profile name change and for every Google or
   GitHub sign-in. One that overlaps a vault write can put the old vault back. Read in
   the source on 2026-12-21, not reproduced.
3. **Two devices can set up one account.** `accountSetup.ts` checks for
   `encryption_salt`, then writes. If two devices pass the check, the second write
   replaces the first one's `K`, and notes written under the first key cannot be opened.
   The window is short, but the loss is permanent. A primary key closes it.
4. **The JWT carries the salt and the wraps** on every request. This is untidy, not a
   hole: none of them opens anything without the passphrase or the recovery key.

## The table

`supabase/migrations/add_account_vaults.sql` is the definition. One row per account:
`user_id` (primary key), `data` (JSON, at most 16 KB, with a non-empty `encryption_salt`),
`revision`, `created_at` and `updated_at`.

**`data` keeps today's names**: `encryption_salt`, `encryption_key_check`,
`encryption_key_check_iv`, `encryption_key_check_version`, `encryption_version` and
`vault`. The functions that take `metadata` (`passphraseUnlock`, `selectKeyCheck`,
`readVaultMetadata` and their Swift ports) then work on it unchanged. One JSON value also
lets a client keep fields it does not know, which the contract requires. The display
name stays in `user_metadata`.

**`revision` is the condition on every write**, not `wrapVersion`. A new recovery key
changes the vault without moving `wrapVersion`, so a condition on `wrapVersion` would let
a passphrase change and a new recovery key overwrite each other. `revision` covers every
write. The item's "done when" names `wrap_version`; this is stricter.

**Access**

| Who | May |
|---|---|
| `anon` | Nothing |
| `authenticated` | Read its own row. Insert `data` for itself. Update `data` and `revision` on its own row |
| Any client | Never delete, and never set `user_id` (column grants) |
| `service_role` | Nothing. The server needs no access |

An insert trigger also refuses an account whose `user_metadata` still holds a salt or a
vault. A client that wrongly believes an account is new cannot give it a
second key.

**A trigger on update** refuses a write unless it sends the stored `revision` plus one. It
also refuses one that lowers or drops `wrapVersion`, `keyCheckVersion` or
`recoveryVersion`, or that removes the vault. The draft had the trigger add the one
itself. Then a client that forgot the `WHERE revision = n` filter would have overwritten
another device's change, and the rule would have been a convention again.

**Account deletion** needs no change. The worker's last step deletes the auth user, and
the row goes with it.

## How clients read and write

**A write** is an update that sends `revision: n + 1`, with
`WHERE user_id = me AND revision = n`, and returns the row. Never an upsert: the database
refuses it.

- One row back: done.
- No row back: read again. If the stored wrap is the one this device just sent, the
  earlier write landed and only its answer was lost. Otherwise another device won: say
  so and ask for the passphrase again. Never retry over it.
- Account setup is an insert of `data` alone. A `23505` (duplicate key) goes through the same check.

**A read** needs a request, where today the fields arrive with the session. That changes
three things on the web.

1. **There is a fourth answer: "not known yet".** Today a missing salt means "new
   account" and shows passphrase setup. A failed read must never do that.

   | State | When | Screen |
   |---|---|---|
   | Loading | No cached copy, read in progress | The boot screen |
   | Set up | A row, or a cached copy | Unlock |
   | Not set up | The server answered for this user, there is no row, and a fresh `getUser` shows no `encryption_salt` | Setup |
   | Unavailable | The read failed with no cached copy, or there is no row but `getUser` shows a salt | "Could not reach your account", with Retry |

2. **Offline unlock needs a local copy.** Today it works because the session is in
   `localStorage`. The client keeps the last row it read there, per user. It is cleared
   on sign-out and account switch, as the session is, and kept on lock. It is as exposed
   as today and no more. It is used to unlock, never as the base for a write.
   - On the first launch after the update there is no copy yet. If the stored session
     still holds real fields, they seed it, so a writer who updates and then goes
     offline is not locked out.
   - Online, an unlock waits up to 3 seconds for a fresh row, then uses the copy.
3. **Changes from other devices** arrived with the hourly token refresh. The client now
   reads the row at sign-in, on return to the foreground and on reconnect.

**The phones** read the row at every unlock, and keep a copy for an unlock without a
connection (#464, #468). Its rules are in the client contract, "The copy of the key records".

## The move

### Migration A: create and copy

In one transaction:

- creates the table, its policies and its update trigger
- copies every account that has an `encryption_salt`, including any never migrated to a
  wrapped key
- keeps a second, untouched copy in `account_vaults_snapshot`, which no client role can
  read
- raises `schema_version`

`user_metadata` is not changed, so the live site keeps working until the new build is out.
From then on the new build reads and writes the table only.

### Migration B: remove the old copy

`supabase/migrations/remove_old_vault_copies.sql`. In one transaction:

1. Compares `user_metadata` with the snapshot for every account, and checks that every
   account with a salt has a row. A difference means an old client wrote the old place
   after migration A. **Any difference stops it with nothing changed**, and the owner
   looks at that account by hand. `supabase/vault_copies_preflight.sql` is the read-only query
   that names each account by its id, the fields that differ and what to do.
2. Replaces the six fields in `user_metadata` with a fixed marker, the same for every
   account that has a row: `encryption_salt` as the word `moved`, and
   `vault: { "version": 2 }`. An account set up on the new web build already has it: the
   web writes the marker itself once the row is stored, or at the next passphrase unlock
   if that was lost, so an old client does not offer that account a setup. Step 1 takes an account
   that has a row and exactly the marker as it is, and one that has a row and nothing in
   `user_metadata`: there is no old copy to lose. A marker with no row stops it, and so does a
   marker with anything else beside it, which an old client that was still open can leave.

It locks `auth.users` against writes while it runs, for well under a second, and gives up after 10
seconds if something else holds that table. The lock does not cover one case. A sign-in or a name
change reads the whole column, merges in memory and writes it back (**Why move it**, point 2), so
one that read before migration B and writes after it brings the old copy back. It locks nobody out:
a client reads the row, and the web uses the old copy only to unlock when it has no row and no copy of
one. `verify_migration_state.sql` then says "waiting for migration B" again, and a second run
settles it.

**`schema_version` stays at 2.** A client refuses to write when the database is behind the version
it needs. No client needs migration B: each reads the same row before and after it. Raising it would
not hold back an old client either, because that needs only version 1.

**The browser tests' accounts will differ.** `e2e/recovery-kit.spec.ts` makes a recovery key and
saves the passphrase again on a real test account. Run with code from before #400, it writes
`user_metadata`. That happened in CI on `main` on 2026-12-26, after migration A, so step 1 can stop
on up to four accounts. Their emails are the secrets `E2E_TEST_EMAIL_1` to `_4`. To settle one,
once #400 is live and no old code runs:

1. Run the preflight. It must say "differs": the salt is the row's. An old client
   never makes a new key for an account that has a salt, so the row and the old copy then wrap the
   same `K`, and only the passphrase or the recovery key can be different. "Second key" is another
   case, with its own steps in the preflight.
2. Open the row with the passphrase in its secret, by the steps at the top of the preflight file. A
   plain unlock is no proof: when the row does not arrive within 3 seconds, or the browser remembers a
   key, the web can open with the old copy itself.
3. Run the settling statement at the top of the preflight file. For that account only, it sets
   `account_vaults_snapshot.data` to the six fields that `user_metadata` holds now. Step 1 of
   migration B then compares equal, and it replaces the old copy with the marker.
4. Run migration B soon after. A browser test on code from before #400 would write the old place again.

A recovery key made on the old client is lost with the old copy. The tests never need theirs again.
For any other account a difference still means: look by hand. The same steps apply, but step 2 can
fail, because the passphrase in use may be in the old copy only. Then do not settle. The preflight file
has a statement that takes the old copy instead: it drops that account's row, and migration A, run
again, copies the account anew.

The snapshot is dropped by hand about a week later, once every device has unlocked since and the
preflight shows nothing but "marker" and "not set up": `DROP TABLE public.account_vaults_snapshot;`.
After that neither the undo script nor migration B can run.

**Why a marker and not an empty space.** An old client, such as a tab left open or a phone
build from before its move, reads a missing salt as a new account and offers setup. It would then write notes
under a second key. The marker stops that.

**Why `moved`, which is not valid base64.** The old web client stops while decoding it and
shows "Unlock failed" with a technical message. That is ugly but safe: it writes nothing
and counts no failed attempt. The two tidier markers are worse. A valid salt with no key
check makes the old client say "Please sign out and sign back in", and on the web
sign-out deletes the offline database without asking, unsent notes included. A key check
that never verifies says "Incorrect passphrase", which is false and locks the writer out
for a while.

**What an old client loses.** It cannot unlock until it is updated, and it forgets a
remembered key. Notes on the device are untouched, and a signed-in client that is locked
still sends its queue, because queued notes are already encrypted. A web tab updates on
reload. A phone needs a new build.

Tokens issued before migration B carry the old fields until they refresh, normally within
an hour.

### Order

1. Count the accounts. It should match "no users yet": the owner's and the test accounts.
   If it does not, stop and bring back a window for old clients. `wrapped` must equal
   `set_up`. If it is lower, open each account once with its **passphrase** on the web as it
   is before the move, leave it open for a minute, and count again. A page that opens
   without asking for the passphrase does not count. A phone does this wrapping by itself at
   a passphrase unlock, in `user_metadata`, and after migration A that would stop
   migration B.
2. Run migration A by hand, then `verify_migration_state.sql`.
3. Merge the web change. Vercel deploys on merge, so the database must be ready first.
   If it is not, the existing "database update pending" screen shows.
4. Reload every open web tab. Install the iPhone and Android builds that read the table,
   once they exist. Migration B waits for both.
5. Unlock on each device once.
6. Run the preflight, settle what it names, and run migration B by hand. Then run
   `verify_migration_state.sql`. Items 25 and 103 can start.

Between steps 2 and 4, do not change the passphrase, replace the recovery key or set up an
account on an old client. Migration B catches it if that happens.

### The phones between the web's move and their own

A phone build that still reads `user_metadata` is an old client: every iPhone build from before
#472, and every Android build from before #469. Read in the code of both on 2026-12-26,
not run. A new key is never made in any of these, and no note becomes unreadable:

| On the web, after the deploy | On the phone |
|---|---|
| Nothing | Opens as before, with the passphrase, the recovery key or the fingerprint or face |
| A new account is set up | Shows the unlock screen, never setup. No passphrase opens it: "Unlock failed: Invalid salt length". It writes nothing and counts no failed try |
| A new passphrase is saved | Still opens with the **old** passphrase, and calls the new one incorrect. Same `K`, so notes read and sync |
| A recovery key is made or replaced | Does not know the new key. A replaced one still opens the phone |

Things to avoid until then:

- **Do not open an account with no `vault` on a phone after migration A.** Both apps then
  write one to `user_metadata` by themselves, and first update a key check in the old format.
  It wraps the same `K`, so no note is at risk, but migration B stops on that account. Step
  1 of the order prevents it: once an account has a vault that opens, no phone unlock with the
  passphrase writes.
- **Do not count on a new passphrase to shut out a phone.** The phone still opens with the
  old one, offline and online. Its check for a change made elsewhere reads
  `user_metadata`, where nothing changed. If the old passphrase is known to someone else,
  sign out on the phone.
- **Do not save a new passphrase on a phone.** It would go to `user_metadata` only, so the
  web would keep the other one. Migration B stops on it.
- **Do not open a new account on a phone just after setting it up on the web while the
  connection is bad.** The marker is sent right after the row. If it is lost, the phone sees
  a new account and offers setup, which would make a second key. The next passphrase unlock
  on the web sends the marker again.

### Interruption and rollback

| Point | Interrupted | Undo |
|---|---|---|
| Migration A | Rolls back whole | Drop the table and the snapshot. `user_metadata` was never changed |
| Between A and B | Nothing to resume | If no vault has changed since A, redeploy the old web build. If one has, run the undo script first |
| Migration B | Rolls back whole | The undo script, then redeploy the old build |

The undo script, `supabase/undo_remove_old_vault_copies.sql`, copies the rows back into
`user_metadata`, so today's passphrase opens the account. It stops with nothing changed when
`user_metadata` holds a key that it would destroy. It replaces the snapshot with what it restored, so
migration B can run again. Once old clients have written again, the preflight names those accounts, one
by one. **Never drop the tables to start over:** the undo takes only the web back, and the phones keep
their records in the table. It was tested **before** migration B is run.

A session keeps the marker for up to an hour after the undo. An old client says "Unlock failed" until
its token refreshes. Signing out and in is quicker, but on the web it deletes unsent notes.

## Accounts that need care

- **Never migrated to a wrapped key.** The legacy fields are copied as they are. The next
  passphrase unlock wraps the key as today, but writes to the table.
- **A vault this client cannot read.** Copied byte for byte, never overwritten. The
  legacy fallback still works (`DECISIONS.md`, 2026-11-08).
- **Recovery key.** It moves inside `vault`. A printed key keeps working, because the
  wrap and its bound data do not change.
- **A damaged recovery wrap.** No client replaces it. The passphrase still opens the notes,
  and Settings says that the record cannot be read and to write to us. Until it is repaired
  the reader can neither make a recovery key nor change the passphrase, so the passphrase
  is the only way in. The repair is by hand in the SQL editor: with
  `account_vaults_before_update` disabled for that one statement, remove `recoveryWrap`
  from the row's `vault` and raise `revision` by one. The trigger refuses it otherwise,
  because `recoveryVersion` may not go away. The reader then makes a new key.
- **Remembered browser and Face ID.** Both still verify the key check. Asking again after
  a passphrase change stays with item 25.
- **Passkeys.** `vault_passkey_wraps` stays a separate table, as its design recommends.
- **Key rotation.** Item 103 adds its own column for the lock and cursor. Not built here.

## What was rejected

- **A database function that updates `user_metadata` only if the version matches.** Much
  smaller, with no move. But the auth server still rewrites the column on every OAuth
  sign-in, so the guarantee would not hold, and rotation progress would sit in every JWT.
- **Hiding the fields from the JWT with an access-token hook.** It fixes the least
  important reason and none of the others.
- **Each client moves its own account at unlock.** Accounts would move over months, every
  interrupted case would need handling, and the old copy could never be removed safely.
- **One migration.** Between running it and the deploy finishing, the live site could not
  unlock anyone, and there would be no point at which the new build is proven before the
  old copy goes. Splitting it costs one more script.
- **A two-week window with triggers that keep both places in step.** The first draft of
  this document. It protects users on old clients, and there are none. A bug in a trigger
  on `auth.users` could block every sign-in.
- **A permanent trigger that strips the fields from `user_metadata`.** Also in the first
  draft. No current client reads or writes them after the move, and the marker covers a
  leftover old one.
- **Falling back to `user_metadata` when the table read fails.** After migration B the
  fallback is a marker, and before it a second source of truth. The seed for the local
  copy is the only exception, and only for unlocking.

## Tests

The database tests need real Postgres with two connections, because the point is a race.
They are in `supabase/tests/`, run by `npm run test:db` and the `database` CI job, with a
small stand-in for `auth.users` and `auth.uid()`. Item 35 needs the same job.

| # | Test | Asserts |
|---|---|---|
| T1 | Two connections write at the same revision | One lands. The other changes no row |
| T2 | A passphrase change races a new recovery key | One is refused; neither is lost silently |
| T3 | Two devices set up one account | The second gets `23505`; the first device's `K` is stored |
| T4 | Another user, and `anon` | Cannot read, insert, update or delete the row |
| T5 | A client sets `revision`, lowers a version, or deletes | Refused |
| T6 | Migration A | Every account matches field by field: migrated, legacy, unreadable vault, unknown extra field |
| T7 | Migration B with one account that differs, and with a salt but no row | Stops, and changes nothing |
| T8 | Migration B after a new client changed a vault | Runs, and the row keeps the change |
| T9 | Undo script after migration B | An old client unlocks again, with the current passphrase |
| T10 | End to end after migration B | A fresh JWT holds only the marker; unlock works on the web and iOS |

**Where it should not fire**

| # | Test | Asserts |
|---|---|---|
| N1 | Read fails, times out, or answers for another user | Setup is never shown |
| N2 | No row, but `getUser` shows a salt | "Unavailable" and a report, never setup |
| N3 | Setup insert while `user_metadata` holds a salt | Refused by the database |
| N4 | A profile name change and an OAuth sign-in | The row and its revision do not move |
| N5 | Old client after migration B, existing account | Nothing is written; it sees no setup screen, no "sign out" advice and no failed attempt |
| N6 | Offline launch, with a copy and with only a session | Unlocks |
| N7 | Offline launch after sign-out | No copy remains |
| N8 | The seed when the session holds the marker | Not used |
| N9 | A write whose answer was lost | Recognised as this device's own; not sent twice |
| N10 | A lock or sign-out during a write | Keys are wiped; no wrap of zeroes is written |

The web and Swift vectors keep their values. The fake account in
`scripts/crypto-vectors.mjs` writes to a row instead of `user_metadata`.

## The work, as pull requests

1. **Database.** Migration A, the verify rows, the Postgres CI job, T1 to T6 and N3. Nothing
   uses it yet.
2. **Web.** One vault store module, the four states, the local copy, and the four writers
   (`vaultUnlock`, `recoveryKit`, `accountSetup`, the key-check upgrade). Every reader of
   `user_metadata.vault` in `src/` moves to the store. `src/types/database.ts` gains the
   table and `REQUIRED_SCHEMA_VERSION` becomes 2. `recoveryKit.ts` refuses
   to make a recovery key over a damaged recovery wrap, writes nothing and says why, as the
   client contract and both phone apps do (#429; owner, 2026-12-26). See **Accounts that
   need care**.
3. **iOS**, and **Android** in a pull request of its own. The reader, the two stores and the
   vectors.
4. **Clean-up.** Migration B, its undo script, T7 to T10.

Encryption and auth are touched, so 1, 2 and 4 get a multi-agent review. The docs that
change with them: `technical-spec.md`, `outbound-data.md`, the security invariants in
`CLAUDE.md`, the iOS encryption contract, and `DECISIONS.md`. Item 35 also raises
`schema_version`, so whichever merges second takes the next number.

## Decisions

| # | Question | Answer |
|---|---|---|
| 1 | Two migrations on one day, no window for old clients | Yes (owner, 2026-12-21), because of answer 2 |
| 2 | Who else has the app? | No users yet (owner, 2026-12-21) |
| 3 | The iOS change lands before the first TestFlight build | Yes (owner, 2026-12-21). Closes open question 4 in the iOS plan |
| 4 | Items 25 and 103 wait for migration B | Yes (owner, 2026-12-21) |

If real users arrive before this ships, answer 1 has to be asked again.

## Not checked

- Migration B and the undo script have run only on plain Postgres with a stand-in for Supabase's
  roles and `auth` schema, not on a Supabase project. The stand-in gives `auth.users` to
  `supabase_auth_admin` with row level security on, and runs the scripts as a role with the rights
  `postgres` has there: no superuser, `BYPASSRLS`, all rights on the table (read in
  `supabase/postgres` on 2026-12-26). Migration A ran on the project on 2026-12-26: 8 accounts, all
  the owner's, each with a row.
- The old web build was not deployed again after the undo. Its reader functions, from the commit
  before #400, opened the restored record once by hand; the tests use today's, which differ only in
  the writes.
