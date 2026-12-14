-- Put the synced tables in the Realtime publication
--
-- Supabase Realtime sends a table's changes only when the table is in the
-- `supabase_realtime` publication. Both clients subscribe to `notes`, `tags` and
-- `note_tags`, but no migration ever added them: it was a dashboard setting, and on
-- production it held no tables. Nothing failed. The socket opened, no change arrived,
-- and every edit from another device waited for the next pull (found 2026-12-14 in the
-- first iOS two-device run).
--
-- Safe to run again: a table already in the publication is skipped. A project with no
-- `supabase_realtime` publication is not a Supabase project with Realtime; the DO block
-- raises there rather than creating one with the wrong settings.
--
-- Privacy: Realtime applies row level security to every change it sends, so a client
-- receives only its own rows, and note rows are ciphertext. Replica identity is left
-- at the default: a delete carries the primary key only, which is all the clients read.

DO $$
DECLARE
  wanted text;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_publication WHERE pubname = 'supabase_realtime') THEN
    RAISE EXCEPTION 'publication supabase_realtime does not exist';
  END IF;

  FOREACH wanted IN ARRAY ARRAY['notes', 'tags', 'note_tags'] LOOP
    IF NOT EXISTS (
      SELECT 1 FROM pg_publication_tables
      WHERE pubname = 'supabase_realtime' AND schemaname = 'public' AND tablename = wanted
    ) THEN
      EXECUTE format('ALTER PUBLICATION supabase_realtime ADD TABLE public.%I', wanted);
    END IF;
  END LOOP;
END $$;
