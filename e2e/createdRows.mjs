/**
 * createdRows.mjs — the list of notes and tags this run created, and their removal.
 *
 * Runs of different branches share a test account, and they overlap. So a run deletes only
 * the rows it created itself. `loginUser` watches each signed-in browser and writes the id
 * of every note and tag it sends to a file; the cleanup deletes those ids.
 *
 * Guardrails, because this deletes real rows on whatever account the credentials name:
 *
 * 1. Only ids this run sent in a create request.
 * 2. Of those, only rows whose `created_at` is at or after the start of the run. An id alone
 *    is nearly enough, but the app can send an old note again when its server row is gone.
 * 3. Nothing at all without a real Supabase URL and the account credentials.
 *
 * It never fails the run. A green suite must not turn red because its cleanup could not
 * reach the network. It warns instead, and keeps the file so the cleanup can run again.
 *
 * Plain JavaScript, so that CI can run it on its own with `node e2e/createdRows.mjs` after a
 * cancelled run, which never reaches Playwright's teardown.
 */
import { appendFileSync, existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';
import { createClient } from '@supabase/supabase-js';

const CREATE_PATH = /\/rest\/v1\/(notes|tags)$/;
const UUID = /^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i;
/** The ids travel in the request's URL, so a long list goes in parts. */
const IDS_PER_REQUEST = 100;

/**
 * Starts the file, and names it in E2E_CREATED_ROWS_FILE for the workers, which inherit it.
 * CI sets the name itself so that a later step can find the file.
 */
export function startCreatedRowsFile(env = process.env) {
  env.E2E_CREATED_ROWS_FILE ||= join(mkdtempSync(join(tmpdir(), 'yidhan-e2e-')), 'created-rows.jsonl');
  // A second of slack. Postgres stamps a tag's created_at from the server clock, which can
  // sit slightly behind the runner's.
  const startedAt = new Date(Date.now() - 1000).toISOString();
  writeFileSync(env.E2E_CREATED_ROWS_FILE, `${JSON.stringify({ startedAt })}\n`);
}

/** The notes or tags a request creates, as `{ table, id }`. Empty for any other request. */
export function rowsCreatedBy(method, url, body) {
  const table = method === 'POST' && CREATE_PATH.exec(new URL(url).pathname)?.[1];
  if (!table) return [];
  let rows;
  try {
    rows = [JSON.parse(body ?? '')].flat();
  } catch {
    return [];
  }
  return rows.filter((row) => UUID.test(row?.id)).map(({ id }) => ({ table, id }));
}

const watched = new WeakSet();

/**
 * Records every note and tag the pages of this browser context create. It reads the request,
 * not the response: a test can end before the answer comes, and the row exists all the same.
 */
export function recordCreatedRows(context, env = process.env) {
  if (!env.E2E_CREATED_ROWS_FILE || watched.has(context)) return;
  watched.add(context);
  context.on('request', (request) => {
    for (const row of rowsCreatedBy(request.method(), request.url(), request.postData())) {
      appendFileSync(env.E2E_CREATED_ROWS_FILE, `${JSON.stringify(row)}\n`);
    }
  });
}

/** What the file says: when the run started, and the ids for each table. */
export function readCreatedRows(file) {
  const created = { startedAt: undefined, notes: new Set(), tags: new Set() };
  for (const line of readFileSync(file, 'utf8').split('\n')) {
    let entry;
    try {
      entry = JSON.parse(line);
    } catch {
      continue; // The blank last line, or one cut short when the run was killed.
    }
    if (entry.startedAt) created.startedAt = entry.startedAt;
    else created[entry.table]?.add(entry.id);
  }
  return created;
}

/** Deletes what the run created, then the file. Does nothing when the file is gone. */
export async function removeCreatedRows(env = process.env, connect = createClient) {
  const {
    VITE_SUPABASE_URL: url,
    VITE_SUPABASE_ANON_KEY: anonKey,
    E2E_TEST_EMAIL: email,
    E2E_TEST_PASSWORD: password,
    E2E_CREATED_ROWS_FILE: file,
  } = env;

  if (!url || !anonKey || !email || !password || url.includes('placeholder.invalid')) return;
  if (!file || !existsSync(file)) return;

  try {
    const { startedAt, notes, tags } = readCreatedRows(file);
    if (!startedAt) {
      console.warn('[e2e cleanup] no start time recorded, leaving data in place');
      return;
    }

    const supabase = connect(url, anonKey, {
      auth: { persistSession: false, autoRefreshToken: false },
    });

    const { data: session, error: signInError } =
      await supabase.auth.signInWithPassword({ email, password });
    if (signInError || !session.user) {
      console.warn(`[e2e cleanup] sign-in failed, leaving data in place: ${signInError?.message ?? 'no session'}`);
      return;
    }

    const remove = async (table, ids) => {
      let removed = 0;
      for (let from = 0; from < ids.length; from += IDS_PER_REQUEST) {
        const { data, error } = await supabase
          .from(table)
          .delete()
          .eq('user_id', session.user.id)
          .in('id', ids.slice(from, from + IDS_PER_REQUEST))
          .gte('created_at', startedAt)
          .select('id');
        if (error) return { removed, error: error.message };
        removed += data.length;
      }
      return { removed };
    };

    // note_tags and note_shares cascade from notes; tags are deleted on their own.
    const removedNotes = await remove('notes', [...notes]);
    const removedTags = await remove('tags', [...tags]);

    // This client's session only. With no scope, signOut ends every session of the account,
    // and the account is shared: another run still in its tests would be signed out.
    await supabase.auth.signOut({ scope: 'local' });

    if (removedNotes.error || removedTags.error) {
      console.warn(`[e2e cleanup] partial: notes=${removedNotes.error ?? 'ok'} tags=${removedTags.error ?? 'ok'}`);
      return;
    }

    rmSync(file, { force: true });
    console.log(
      `[e2e cleanup] removed ${removedNotes.removed} of ${notes.size} notes and ` +
      `${removedTags.removed} of ${tags.size} tags this run created since ${startedAt}`
    );
  } catch (error) {
    console.warn(`[e2e cleanup] skipped: ${error instanceof Error ? error.message : String(error)}`);
  }
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  await removeCreatedRows();
}
