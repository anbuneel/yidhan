-- Migration: advisory minimum client versions on schema_version (P2, part 1)
--
-- Design: docs/plans/2026-11-07-public-launch-plan.md ("Cross-platform launch gates")
--         DECISIONS.md (2026-12-27)
--
-- Adds per-platform minimum client version floors (`min_web_version`, `min_ios_version`,
-- `min_android_version`) to the single-row `public.schema_version` table.
--
-- Clients read these columns in a request separate from `version` and carry on if that
-- request fails, so `schema_version.version` stays at 2. Apply this migration and confirm
-- `verify_migration_state.sql` reads `applied` before shipping clients that read these
-- columns.
--
-- To raise or lower a floor in the SQL editor:
--
--   UPDATE public.schema_version
--   SET min_ios_version = 2
--   WHERE id;
--
-- It runs in one transaction and can be run again: existing values above 1 are kept.
--
-- ORDER: safe to undo before or after rolling back clients. Clients read `min_*_version`
-- in a separate fail-open request, and `schema_version.version` stays unchanged, so
-- dropping these columns only removes the advisory floor check and never stops saves.
--
-- TO UNDO:
--
--   ALTER TABLE public.schema_version DROP COLUMN IF EXISTS min_web_version, DROP COLUMN IF EXISTS min_ios_version, DROP COLUMN IF EXISTS min_android_version;

BEGIN;

ALTER TABLE public.schema_version
  ADD COLUMN IF NOT EXISTS min_web_version integer NOT NULL DEFAULT 1
    CONSTRAINT chk_schema_version_min_web CHECK (min_web_version >= 1),
  ADD COLUMN IF NOT EXISTS min_ios_version integer NOT NULL DEFAULT 1
    CONSTRAINT chk_schema_version_min_ios CHECK (min_ios_version >= 1),
  ADD COLUMN IF NOT EXISTS min_android_version integer NOT NULL DEFAULT 1
    CONSTRAINT chk_schema_version_min_android CHECK (min_android_version >= 1);

COMMENT ON COLUMN public.schema_version.min_web_version IS
  'Advisory minimum web CLIENT_VERSION allowed to send writes. Raised or lowered from the SQL editor.';
COMMENT ON COLUMN public.schema_version.min_ios_version IS
  'Advisory minimum iOS build number (CURRENT_PROJECT_VERSION) allowed to send writes. Raised or lowered from the SQL editor.';
COMMENT ON COLUMN public.schema_version.min_android_version IS
  'Advisory minimum Android versionCode allowed to send writes. Raised or lowered from the SQL editor.';

COMMIT;
