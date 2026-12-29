-- The parts of a Supabase database the migrations lean on, for tests on plain Postgres.
-- Not a migration. Never run it on a Supabase project.

DO $$
DECLARE
  r text;
BEGIN
  FOREACH r IN ARRAY ARRAY['anon', 'authenticated', 'service_role', 'supabase_auth_admin', 'sql_editor'] LOOP
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = r) THEN
      EXECUTE format('CREATE ROLE %I NOLOGIN', r);
    END IF;
  END LOOP;
END;
$$;
ALTER ROLE service_role BYPASSRLS;
-- `sql_editor` is what `postgres` is on a Supabase project: not a superuser, and not the
-- owner of auth.users. Here `postgres` is a superuser, which would hide a missing right.
-- As in supabase/postgres, migrations/db/migrations/10000000000000_demote-postgres.sql.
ALTER ROLE sql_editor NOSUPERUSER CREATEDB CREATEROLE BYPASSRLS;
GRANT pg_monitor TO sql_editor;

CREATE SCHEMA auth;
CREATE SCHEMA IF NOT EXISTS extensions;
CREATE EXTENSION IF NOT EXISTS pgcrypto WITH SCHEMA extensions;
GRANT USAGE ON SCHEMA auth, public, extensions TO anon, authenticated, service_role, supabase_auth_admin;
GRANT ALL ON SCHEMA auth, public, extensions TO sql_editor;

CREATE TABLE auth.users (
  id uuid PRIMARY KEY,
  raw_user_meta_data jsonb
);
ALTER TABLE auth.users OWNER TO supabase_auth_admin;
ALTER TABLE auth.users ENABLE ROW LEVEL SECURITY;
GRANT ALL ON auth.users TO sql_editor;

-- PostgREST puts the verified token's claims in this setting for each request.
CREATE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql STABLE AS $$
  SELECT (NULLIF(current_setting('request.jwt.claims', true), '')::jsonb ->> 'sub')::uuid
$$;

CREATE FUNCTION auth.role() RETURNS text LANGUAGE sql STABLE AS $$
  SELECT COALESCE(
    NULLIF(current_setting('request.jwt.claims', true), '')::jsonb ->> 'role',
    current_setting('role', true)
  )
$$;

-- Supabase does this too: a new public table is open to all three roles until a
-- migration takes the grant back.
ALTER DEFAULT PRIVILEGES FOR ROLE sql_editor IN SCHEMA public GRANT ALL ON TABLES TO anon, authenticated, service_role;
ALTER DEFAULT PRIVILEGES FOR ROLE sql_editor IN SCHEMA public GRANT ALL ON FUNCTIONS TO anon, authenticated, service_role;
