-- The vault gets its own table (item 136, migration A)
--
-- Design: docs/plans/2026-12-21-vault-table-design.md
--
-- Creates `account_vaults` and copies every account's six encryption fields into it
-- from `auth.users.raw_user_meta_data`. The old copy is not changed, so clients that
-- read `user_metadata` keep working. Migration B, a later file, removes the old copy.
--
-- BEFORE running it, count the accounts. This only reads:
--
--   SELECT count(*) AS accounts,
--          count(*) FILTER (WHERE raw_user_meta_data ? 'encryption_salt') AS set_up,
--          count(*) FILTER (WHERE jsonb_typeof(raw_user_meta_data -> 'vault') = 'object') AS wrapped
--   FROM auth.users;
--
-- `accounts` should be only the owner's and the test accounts. If it is not, stop: the
-- plan has no window for people on old clients (see the design, "Order").
--
-- It runs in one transaction. If it stops with an error, nothing has changed. It can be
-- run again: an account that already has a row is left alone.
--
-- TO UNDO, only while no client reads the table. Since 2026-12-26 they all do, so do not:
--
--   DROP TABLE public.account_vaults, public.account_vaults_snapshot;
--   DROP FUNCTION public.account_vaults_before_insert(), public.account_vaults_before_update();
--   UPDATE public.schema_version SET version = 1 WHERE id AND version = 2;

BEGIN;

-- ---------------------------------------------------------------------------
-- Checks before anything is written
-- ---------------------------------------------------------------------------

DO $$
DECLARE
  unusable integer;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.schema_version WHERE version >= 1) THEN
    RAISE EXCEPTION 'schema_version is not at 1. Run verify_migration_state.sql first.';
  END IF;

  -- An account with a vault or a salt, but no salt a client could use, is one this file
  -- cannot copy. Leaving it out silently would show its owner the setup screen later.
  SELECT count(*) INTO unusable
  FROM auth.users u
  WHERE (COALESCE(jsonb_typeof(u.raw_user_meta_data -> 'encryption_salt'), 'null') <> 'null'
         OR COALESCE(jsonb_typeof(u.raw_user_meta_data -> 'vault'), 'null') <> 'null')
    AND (jsonb_typeof(u.raw_user_meta_data -> 'encryption_salt') IS DISTINCT FROM 'string'
         OR u.raw_user_meta_data ->> 'encryption_salt' = '');
  IF unusable > 0 THEN
    RAISE EXCEPTION '% account(s) have encryption fields but no usable encryption_salt. Nothing was changed.', unusable;
  END IF;
END;
$$;

-- ---------------------------------------------------------------------------
-- Tables
-- ---------------------------------------------------------------------------

CREATE TABLE IF NOT EXISTS public.account_vaults (
  user_id    uuid PRIMARY KEY DEFAULT auth.uid() REFERENCES auth.users(id) ON DELETE CASCADE,
  -- The six fields under the names they have in user_metadata: encryption_salt,
  -- encryption_key_check, encryption_key_check_iv, encryption_key_check_version,
  -- encryption_version, vault. Wraps and salts only. No key and no passphrase.
  data       jsonb NOT NULL,
  -- Every write sends the revision it read, plus one. See the update trigger.
  revision   bigint NOT NULL DEFAULT 1,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  -- A CHECK passes on NULL, so a missing key has to be compared with IS NOT DISTINCT FROM.
  -- 'moved' is the marker migration B leaves in user_metadata. It is never a salt.
  CONSTRAINT account_vaults_shape CHECK (
    jsonb_typeof(data) = 'object'
    AND jsonb_typeof(data -> 'encryption_salt') IS NOT DISTINCT FROM 'string'
    AND data ->> 'encryption_salt' NOT IN ('', 'moved')
    AND octet_length(data::text) <= 16384
  )
);

COMMENT ON TABLE public.account_vaults IS
  'One row per account: the wrapped key, salts and key checks. No key is stored. Item 136.';

-- What user_metadata held when the copy was made. Migration B compares against it, to
-- catch an old client that wrote user_metadata after the copy.
CREATE TABLE IF NOT EXISTS public.account_vaults_snapshot (
  user_id  uuid PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
  data     jsonb NOT NULL,
  taken_at timestamptz NOT NULL DEFAULT now()
);

COMMENT ON TABLE public.account_vaults_snapshot IS
  'Temporary. user_metadata as it was when account_vaults was filled. No client may read it. '
  'Dropped by hand after migration B.';

-- ---------------------------------------------------------------------------
-- The copy
-- ---------------------------------------------------------------------------

-- The insert trigger refuses an account whose user_metadata holds a salt, which is every
-- account copied here. It is created again below, in this same transaction.
DROP TRIGGER IF EXISTS account_vaults_before_insert ON public.account_vaults;

-- An account that already has a row is skipped here too. If an old client set up such an
-- account a second time, a snapshot taken now would hide that from migration B.
INSERT INTO public.account_vaults_snapshot (user_id, data)
SELECT u.id, picked.data
FROM auth.users u
CROSS JOIN LATERAL (
  SELECT jsonb_object_agg(field.key, field.value) AS data
  FROM jsonb_each(u.raw_user_meta_data) AS field
  WHERE field.key IN (
    'encryption_salt', 'encryption_key_check', 'encryption_key_check_iv',
    'encryption_key_check_version', 'encryption_version', 'vault')
) picked
WHERE u.raw_user_meta_data ? 'encryption_salt'
  AND jsonb_typeof(u.raw_user_meta_data -> 'encryption_salt') = 'string'
  AND u.raw_user_meta_data ->> 'encryption_salt' <> 'moved'
  AND NOT EXISTS (SELECT 1 FROM public.account_vaults v WHERE v.user_id = u.id)
ON CONFLICT (user_id) DO NOTHING;

-- From the snapshot, not from auth.users again: both tables must hold the same reading.
-- ON CONFLICT alone is not enough on a second run: the shape check comes before it, and a
-- snapshot settled by hand (vault_copies_preflight.sql) can hold 'moved'.
INSERT INTO public.account_vaults (user_id, data)
SELECT s.user_id, s.data FROM public.account_vaults_snapshot s
WHERE NOT EXISTS (SELECT 1 FROM public.account_vaults v WHERE v.user_id = s.user_id)
ON CONFLICT (user_id) DO NOTHING;

-- ---------------------------------------------------------------------------
-- Triggers
-- ---------------------------------------------------------------------------

-- Setup. SECURITY DEFINER because a client may not read auth.users. A client can only
-- insert for itself (column grants below), so this says nothing about another account.
CREATE OR REPLACE FUNCTION public.account_vaults_before_insert()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  -- With a row already there, fall through: the primary key answers 23505, which is what
  -- a client reads as "another device set this account up first".
  IF NOT EXISTS (SELECT 1 FROM public.account_vaults v WHERE v.user_id = NEW.user_id)
     AND EXISTS (
       SELECT 1 FROM auth.users u
       WHERE u.id = NEW.user_id
         AND (COALESCE(jsonb_typeof(u.raw_user_meta_data -> 'encryption_salt'), 'null') <> 'null'
              OR COALESCE(jsonb_typeof(u.raw_user_meta_data -> 'vault'), 'null') <> 'null'))
  THEN
    RAISE EXCEPTION 'account_vaults: this account already has a key in user_metadata'
      USING ERRCODE = 'check_violation';
  END IF;

  NEW.revision := 1;
  NEW.created_at := now();
  NEW.updated_at := now();
  RETURN NEW;
END;
$$;

CREATE TRIGGER account_vaults_before_insert
  BEFORE INSERT ON public.account_vaults
  FOR EACH ROW EXECUTE FUNCTION public.account_vaults_before_insert();

-- Every later write. The client filters on the revision it read, so a lost race changes
-- no row. This trigger also refuses a write that forgot the filter.
CREATE OR REPLACE FUNCTION public.account_vaults_before_update()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  path text[];
  old_count numeric;
  new_count numeric;
BEGIN
  IF NEW.revision IS DISTINCT FROM OLD.revision + 1 THEN
    RAISE EXCEPTION 'account_vaults: stale revision'
      USING ERRCODE = 'check_violation';
  END IF;

  IF COALESCE(jsonb_typeof(OLD.data -> 'vault'), 'null') <> 'null'
     AND COALESCE(jsonb_typeof(NEW.data -> 'vault'), 'null') = 'null'
  THEN
    RAISE EXCEPTION 'account_vaults: the vault cannot be removed'
      USING ERRCODE = 'check_violation';
  END IF;

  -- These three only count up. They are bound into the wraps, or tell another device
  -- that the key check changed, so a lower one is an old vault coming back. A value that
  -- is not a number belongs to a vault this version cannot read, and is not compared.
  FOR path IN SELECT p.path FROM (VALUES
    ('{vault,wrapVersion}'::text[]),
    ('{vault,keyCheckVersion}'::text[]),
    ('{vault,recoveryWrap,recoveryVersion}'::text[])
  ) AS p(path) LOOP
    IF jsonb_typeof(OLD.data #> path) = 'number' THEN
      old_count := (OLD.data #>> path)::numeric;
      new_count := CASE WHEN jsonb_typeof(NEW.data #> path) = 'number'
                        THEN (NEW.data #>> path)::numeric END;
      IF new_count IS NULL OR new_count < old_count THEN
        RAISE EXCEPTION 'account_vaults: % cannot go down', path[array_upper(path, 1)]
          USING ERRCODE = 'check_violation';
      END IF;
    END IF;
  END LOOP;

  NEW.updated_at := now();
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS account_vaults_before_update ON public.account_vaults;
CREATE TRIGGER account_vaults_before_update
  BEFORE UPDATE ON public.account_vaults
  FOR EACH ROW EXECUTE FUNCTION public.account_vaults_before_update();

REVOKE ALL ON FUNCTION public.account_vaults_before_insert() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.account_vaults_before_update() FROM PUBLIC, anon, authenticated;

-- ---------------------------------------------------------------------------
-- Access
-- ---------------------------------------------------------------------------

ALTER TABLE public.account_vaults ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.account_vaults_snapshot ENABLE ROW LEVEL SECURITY;

-- Supabase grants every new public table to all three roles, so take it all back first.
-- service_role skips RLS and nothing on the server needs these tables.
REVOKE ALL ON TABLE public.account_vaults FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON TABLE public.account_vaults_snapshot FROM PUBLIC, anon, authenticated, service_role;

-- `user_id` is not in the insert list, so it is always auth.uid(). There is no DELETE:
-- the row goes when the auth user does.
GRANT SELECT ON TABLE public.account_vaults TO authenticated;
GRANT INSERT (data) ON TABLE public.account_vaults TO authenticated;
GRANT UPDATE (data, revision) ON TABLE public.account_vaults TO authenticated;

DROP POLICY IF EXISTS account_vaults_select_own ON public.account_vaults;
CREATE POLICY account_vaults_select_own ON public.account_vaults
  FOR SELECT TO authenticated
  USING ((SELECT auth.uid()) = user_id);

DROP POLICY IF EXISTS account_vaults_insert_own ON public.account_vaults;
CREATE POLICY account_vaults_insert_own ON public.account_vaults
  FOR INSERT TO authenticated
  WITH CHECK ((SELECT auth.uid()) = user_id);

DROP POLICY IF EXISTS account_vaults_update_own ON public.account_vaults;
CREATE POLICY account_vaults_update_own ON public.account_vaults
  FOR UPDATE TO authenticated
  USING ((SELECT auth.uid()) = user_id)
  WITH CHECK ((SELECT auth.uid()) = user_id);

-- ---------------------------------------------------------------------------
-- Version
-- ---------------------------------------------------------------------------

UPDATE public.schema_version
SET version = 2, applied_at = now(), note = 'account_vaults (item 136, migration A)'
WHERE id AND version < 2;

COMMIT;

-- What was copied. `accounts_set_up` and `rows` should match.
SELECT
  (SELECT count(*) FROM auth.users WHERE raw_user_meta_data ? 'encryption_salt') AS accounts_set_up,
  (SELECT count(*) FROM public.account_vaults) AS rows,
  (SELECT version FROM public.schema_version) AS schema_version;
