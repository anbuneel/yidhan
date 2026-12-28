import { ownTable, supabase } from '../lib/supabase';
import { getOfflineDb } from '../lib/offlineDb';
import { subscribeRealtime } from './realtimeSubscribe';

/**
 * Every note_tags row the account can see, or one note's. Paged, because the server
 * caps a reply at 1,000 rows. `fetchAllPaginated` cannot do it: it orders by `id`,
 * which this table does not have. Throws if any page fails, so a caller never infers
 * removals from a partial listing.
 */
export async function fetchNoteTagRows(userId: string, noteId?: string): Promise<{ note_id: string; tag_id: string }[]> {
  const rows: { note_id: string; tag_id: string }[] = [];
  for (let offset = 0; ; offset += 1000) {
    let query = ownTable(userId, 'note_tags').select('note_id, tag_id').order('note_id').order('tag_id');
    if (noteId) query = query.eq('note_id', noteId);
    const { data, error } = await query.range(offset, offset + 999);
    if (error) throw error;
    if (!data) throw new Error('The server answered without a list');
    rows.push(...data);
    if (data.length < 1000) return rows;
  }
}

// Junction rows have no clock column. Realtime pulls only the affected note;
// a complete, ordered membership scan repairs events missed while disconnected.
//
// note_tags also carries no user_id, so neither this query nor the realtime
// channel below can filter by one. Both are scoped server-side by the
// note_tags_select_own RLS policy in launch_security_hardening.sql, which joins
// through notes.user_id = auth.uid() and tags.user_id = auth.uid(); Supabase
// Realtime enforces RLS for postgres_changes, so a client sees only its rows.
export async function reconcileNoteTags(userId: string, noteId?: string): Promise<number> {
  const startedAt = Date.now();
  return mergeNoteTags(userId, await fetchNoteTagRows(userId, noteId), startedAt, noteId);
}

/**
 * Make the local links match `rows`, which the server listed after `startedAt`. A slow first
 * download also passes the links held `before` it: one gone since was removed here, and stays so.
 */
export async function mergeNoteTags(
  userId: string,
  rows: { note_id: string; tag_id: string }[],
  startedAt: number,
  noteId?: string,
  before: { noteId: string; tagId: string }[] = []
): Promise<number> {
  const db = getOfflineDb(userId);
  let changed = 0;
  await db.transaction('rw', db.notes, db.noteTags, db.syncQueue, async () => {
    const queued = await db.syncQueue.where('entityType').equals('noteTag').toArray();
    const protectedLinks = new Set(queued.map(entry => entry.entityId));
    const local = noteId ? await db.noteTags.where('noteId').equals(noteId).toArray() : await db.noteTags.toArray();
    const localMembership = new Set(local.map(link => `${link.noteId}:${link.tagId}`));
    for (const link of before) {
      const id = `${link.noteId}:${link.tagId}`;
      if (!localMembership.has(id)) protectedLinks.add(id);
    }
    const membership = new Set(rows.map(row => `${row.note_id}:${row.tag_id}`));
    for (const link of local) {
      const id = `${link.noteId}:${link.tagId}`;
      if (protectedLinks.has(id)) continue;
      if (link.syncStatus !== 'synced') {
        // Older versions never marked a sent link. One the server has, with nothing
        // queued, was sent.
        if (membership.has(id)) await db.noteTags.put({ ...link, syncStatus: 'synced', lastSyncedAt: Date.now() });
        else protectedLinks.add(id);
      } else if ((link.lastSyncedAt ?? 0) >= startedAt) {
        protectedLinks.add(id); // Sent while the rows were being read, so they may lack it.
      }
    }
    // A targeted reconcile only ever touches one note, so ask for that one
    // rather than reading every note to answer a single existence question.
    const knownNotes = noteId
      ? new Set(await db.notes.get(noteId) ? [noteId] : [])
      : new Set((await db.notes.toArray()).map(note => note.id));
    for (const row of rows) {
      if (!knownNotes.has(row.note_id) || protectedLinks.has(`${row.note_id}:${row.tag_id}`)) continue;
      // A link we already hold needs no write: by now it is 'synced', so a rewrite
      // would only touch lastSyncedAt. Rewriting anyway cost one sequential IndexedDB
      // write per link on every pull.
      if (localMembership.has(`${row.note_id}:${row.tag_id}`)) continue;
      changed++;
      await db.noteTags.put({ noteId: row.note_id, tagId: row.tag_id, syncStatus: 'synced', lastSyncedAt: Date.now() });
    }
    for (const link of local) {
      const id = `${link.noteId}:${link.tagId}`;
      if (!protectedLinks.has(id) && !membership.has(id)) { await db.noteTags.delete([link.noteId, link.tagId]); changed++; }
    }
  });
  return changed;
}

/** Mark a link the server now has, unless a newer change to it is still queued. */
export async function markNoteTagSynced(userId: string, noteId: string, tagId: string): Promise<void> {
  const db = getOfflineDb(userId);
  await db.transaction('rw', db.noteTags, db.syncQueue, async () => {
    if (await db.syncQueue.where('entityId').equals(`${noteId}:${tagId}`).count()) return;
    await db.noteTags.update([noteId, tagId], { syncStatus: 'synced', lastSyncedAt: Date.now() });
  });
}

export function subscribeToNoteTags(userId: string, onChange: () => void, onReady: () => void = onChange): () => void {
  let stopped = false;
  let work = Promise.resolve();
  // A socket that cannot open never reports SUBSCRIBED. The caller runs its
  // catch-up pull on ready, so a failed subscribe calls onReady once instead:
  // the pull still runs, and nothing waits for a ready that will not come.
  const stop = subscribeRealtime(supabase, `note-tags-${userId}`, channel => channel.on('postgres_changes', {
    event: '*', schema: 'public', table: 'note_tags',
  }, payload => {
    const noteId = ('note_id' in payload.new ? payload.new.note_id : undefined) ??
      ('note_id' in payload.old ? payload.old.note_id : undefined);
    if (typeof noteId !== 'string') return;
    work = work.then(async () => {
      // A membership event can outrun the creation of the note it belongs to.
      // Skip it rather than reconcile against a note we do not have yet; the
      // next full reconcile picks it up.
      if (stopped || !await getOfflineDb(userId).notes.get(noteId)) return;
      await reconcileNoteTags(userId, noteId);
      if (!stopped) onChange();
    }).catch(error => { if (!stopped) console.warn('Tag links could not be refreshed', error); });
  }).subscribe(status => { if (!stopped && status === 'SUBSCRIBED') onReady(); }), onReady);
  return () => { stopped = true; stop(); };
}
