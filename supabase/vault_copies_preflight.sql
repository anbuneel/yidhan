-- Before migration B: which accounts would stop it, and what to do about each (item 136)
--
-- Read-only. Run it in the Supabase SQL editor before
-- migrations/remove_old_vault_copies.sql, and again before the snapshot is dropped.
-- Design: docs/plans/2026-12-21-vault-table-design.md
--
-- It returns one line for each account, the ones that stop migration B first. Fewer lines than
-- there are accounts means that the role cannot see them all: stop, and use the SQL editor's
-- own `postgres` role. It prints names of fields and never what is in them.
--
--   finding          stops B  what it means
--   ---------------  -------  ---------------------------------------------------------------
--   old copy         no       user_metadata is as it was at migration A. B replaces it
--   marker           no       B has done this account, or the app that set it up has
--   nothing there    no       It has a row and no old copy. B adds the marker
--   not set up       no       Signed up, no passphrase yet. B leaves it alone
--   no row           YES      It has a key and no row in account_vaults
--   differs          YES      An old client wrote user_metadata after A. The same key
--   second key       YES      user_metadata holds a key that did not come from the same setup
--   marker changed   YES      An old client wrote beside the marker
--   no usable key    YES      Key fields, but no salt a client could use, and no copy of one
--
-- `revision` is the row's. 1 means that no new client has changed it since it was made.
-- `fields_that_differ` compares the old copy with the row, or with the marker for
-- "marker changed".
--
-- An error that "account_vaults_snapshot" does not exist means that it was dropped after
-- migration B, or that migration A never ran.
--
-- TO OPEN THE ROW, where what_to_do says so. An unlock alone proves nothing: when the web cannot
-- read the row in 3 seconds, or the browser remembers a key, it can open with the old copy.
--   1. Sign in on the web, online, in a new private window. Do not type the passphrase yet.
--   2. In the developer tools, under Local Storage, look for "yidhan-<user id>-vault-copy". The web
--      stores it only when it has read the row. If it is not there, reload the page and look again.
--      Go on only when it is there.
--   3. Type the passphrase. What opens now is the row.
--
-- TO SETTLE an account, once what_to_do says so. It tells migration B that this old copy may
-- go. It changes only the snapshot, and only for an account that has a row. Put the user id in
-- place of USER-ID. It must return that one id; then run this file again.
--
--   INSERT INTO public.account_vaults_snapshot (user_id, data)
--   SELECT u.id, (
--     SELECT jsonb_object_agg(field.key, field.value)
--     FROM jsonb_each(u.raw_user_meta_data) AS field
--     WHERE field.key IN (
--       'encryption_salt', 'encryption_key_check', 'encryption_key_check_iv',
--       'encryption_key_check_version', 'encryption_version', 'vault'))
--   FROM auth.users u
--   JOIN public.account_vaults v ON v.user_id = u.id
--   WHERE u.id = 'USER-ID'
--   ON CONFLICT (user_id) DO UPDATE SET data = EXCLUDED.data, taken_at = now()
--   RETURNING user_id;
--
-- TO TAKE THE OLD COPY INSTEAD, for "differs" only: when the passphrase in use was saved on an old
-- app, and the row does not open with it. It drops this account's row, so a passphrase or a
-- recovery key saved on a new app since then is lost. The key is the same, so no note is. It must
-- return the one id. Then run migrations/add_account_vaults.sql again at once: until then the apps
-- say that they cannot reach the account. Then reload every web tab, and run this file again.
--
--   WITH dropped AS (
--     DELETE FROM public.account_vaults v USING auth.users u
--     WHERE u.id = v.user_id AND u.id = 'USER-ID'
--       AND u.raw_user_meta_data -> 'encryption_salt' = v.data -> 'encryption_salt'
--     RETURNING v.user_id
--   ), snapshot_dropped AS (
--     DELETE FROM public.account_vaults_snapshot s USING dropped d WHERE s.user_id = d.user_id
--   )
--   SELECT user_id FROM dropped;

-- The next lines, to "end of the shared part", are the same in vault_copies_preflight.sql,
-- migrations/remove_old_vault_copies.sql and undo_remove_old_vault_copies.sql. A test compares
-- them.
WITH old_copy AS (
  -- The key fields in user_metadata. A JSON null counts as missing, as it does in every client.
  -- The auth server can store the whole column as a JSON null.
  SELECT u.id AS user_id, COALESCE((
    SELECT jsonb_object_agg(field.key, field.value)
    FROM jsonb_each(CASE WHEN jsonb_typeof(u.raw_user_meta_data) = 'object'
                         THEN u.raw_user_meta_data ELSE '{}' END) AS field
    WHERE field.key IN (
      'encryption_salt', 'encryption_key_check', 'encryption_key_check_iv',
      'encryption_key_check_version', 'encryption_version', 'vault')
      AND jsonb_typeof(field.value) <> 'null'
  ), '{}') AS fields
  FROM auth.users u
), compared AS (
  SELECT o.user_id, o.fields, v.data AS row_data, v.revision, s.data IS NOT NULL AS in_snapshot,
    COALESCE((
      SELECT jsonb_object_agg(field.key, field.value) FROM jsonb_each(s.data) AS field
      WHERE jsonb_typeof(field.value) <> 'null'
    ), '{}') AS snapshot
  FROM old_copy o
  LEFT JOIN public.account_vaults v ON v.user_id = o.user_id
  LEFT JOIN public.account_vaults_snapshot s ON s.user_id = o.user_id
), found AS (
  SELECT c.*, CASE
    WHEN row_data IS NULL AND fields = '{}' AND NOT in_snapshot THEN 'not set up'
    WHEN row_data IS NULL AND (in_snapshot
      OR (jsonb_typeof(fields -> 'encryption_salt') = 'string'
          AND fields ->> 'encryption_salt' NOT IN ('', 'moved'))) THEN 'no row'
    WHEN row_data IS NULL THEN 'no usable key'
    WHEN fields = '{"encryption_salt": "moved", "vault": {"version": 2}}' THEN 'marker'
    WHEN fields = '{}' THEN 'nothing there'
    WHEN in_snapshot AND fields = snapshot THEN 'old copy'
    WHEN fields ->> 'encryption_salt' = 'moved' THEN 'marker changed'
    -- The salt never changes after a setup, so the same salt as the row means the same key.
    WHEN fields -> 'encryption_salt' = row_data -> 'encryption_salt' THEN 'differs'
    ELSE 'second key'
  END AS finding
  FROM compared c
)
-- end of the shared part
, explained AS (
  SELECT f.*,
    f.finding IN ('no row', 'differs', 'second key', 'marker changed', 'no usable key') AS stops_migration_b,
    CASE f.finding
      WHEN 'differs' THEN f.row_data
      WHEN 'second key' THEN f.row_data
      WHEN 'marker changed' THEN '{"encryption_salt": "moved", "vault": {"version": 2}}'
    END AS other
  FROM found f
)
SELECT
  e.user_id,
  e.finding,
  e.stops_migration_b,
  e.revision,
  -- Names only. `vault` is compared field by field when both sides are objects.
  CASE WHEN e.other IS NOT NULL THEN (
    SELECT string_agg(d.name, ', ' ORDER BY d.name COLLATE "C") FROM (
      SELECT k.key AS name
      FROM jsonb_object_keys(e.fields || e.other) AS k(key)
      WHERE e.fields -> k.key IS DISTINCT FROM e.other -> k.key
        AND NOT (k.key = 'vault' AND jsonb_typeof(e.fields -> 'vault') = 'object'
                 AND jsonb_typeof(e.other -> 'vault') IS NOT DISTINCT FROM 'object')
      UNION ALL
      SELECT 'vault.' || k.key
      FROM jsonb_object_keys(
        CASE WHEN jsonb_typeof(e.fields -> 'vault') = 'object' AND jsonb_typeof(e.other -> 'vault') = 'object'
             THEN (e.fields -> 'vault') || (e.other -> 'vault') ELSE '{}' END) AS k(key)
      WHERE e.fields -> 'vault' -> k.key IS DISTINCT FROM e.other -> 'vault' -> k.key
    ) d
  ) END AS fields_that_differ,
  CASE e.finding
    WHEN 'no row' THEN
      'Run migrations/add_account_vaults.sql again. It copies this account and leaves the others alone. Then run this query again.'
    WHEN 'differs' THEN
      'The new apps use the row. Open the row with the passphrase (top of this file). If it opens, settle it. '
      'If not, do not settle: the passphrase in use was saved on an old app. Take the old copy instead (top of this file). '
      'After settling, a recovery key made on the old app no longer works, so make a new one in Settings.'
    WHEN 'second key' THEN
      'Do not settle yet. Notes may be locked under either key. Open the row with the passphrase (top of this file), '
      'then look through all notes, Faded Notes too. If it opens, none is shown as locked, and no old app still holds '
      'unsent notes, settle it. If it does not open, or one is locked, stop and look by hand: the old copy is the only key to something.'
    WHEN 'marker changed' THEN
      'An old app was still open when the marker came. Open the row with the passphrase (top of this file), and look '
      'through the notes. If it opens and none is locked, settle it. If not, stop and look by hand.'
    WHEN 'no usable key' THEN
      'Stop and look by hand. No client can open this account as it is, and no script here can repair it.'
    ELSE 'Nothing.'
  END AS what_to_do
FROM explained e
ORDER BY e.stops_migration_b DESC, e.finding, e.user_id;
