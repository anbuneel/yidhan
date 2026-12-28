/**
 * An in-memory `notes` table behind a fake Supabase client. It sets `updated_at` as the
 * database trigger does, and keeps a list of realtime events that a test delivers when it
 * likes. Use it with `vi.mock('../lib/supabase', async () => (await import('../test/fakeNotesServer')).fakeSupabase())`.
 */
import type { DbNote } from '../types/database';

type Filter = (row: DbNote) => boolean;
export type RealtimeEvent = ['INSERT' | 'UPDATE' | 'DELETE', DbNote];

export const srv = {
  rows: new Map<string, unknown>() as Map<string, never>,
  handlers: {} as Record<string, (payload: { new: unknown; old: unknown }) => void>,
  events: [] as unknown[],
  last: 0,
  skew: 0,
  /** The next write lands but its answer is lost. */
  loseNextReply: false,
  /** Runs while the next single-row read is on its way. */
  duringNextRead: null as (() => Promise<unknown>) | null,
};
export const table = srv.rows as unknown as Map<string, DbNote>;
export const events = srv.events as RealtimeEvent[];

function stamp(): string {
  srv.last = Math.max(srv.last + 1, Date.now() + srv.skew);
  return new Date(srv.last).toISOString();
}

export function serverUpdate(id: string, patch: Partial<DbNote>): DbNote {
  const old = table.get(id)!;
  const row = { ...old, ...patch, updated_at: stamp() };
  if (row.display_updated_at === old.display_updated_at) row.display_updated_at = row.updated_at;
  table.set(id, row);
  events.push(['UPDATE', { ...row }]);
  return row;
}

export function serverInsert(row: Partial<DbNote>): DbNote {
  const now = stamp();
  const inserted = {
    created_at: now, display_updated_at: now, deleted_at: null, pinned: false, user_id: 'u', ...row, updated_at: now,
  } as DbNote;
  table.set(inserted.id, inserted);
  events.push(['INSERT', { ...inserted }]);
  return inserted;
}

export function serverDelete(id: string): void {
  const row = table.get(id);
  table.delete(id);
  if (row) events.push(['DELETE', { ...row }]);
}

/** What `vi.mock('../lib/supabase')` returns. */
export function fakeSupabase() {
  const from = (name: string) => {
    let operation = 'select';
    let body: Partial<DbNote> = {};
    const filters: Filter[] = [];
    const run = (): DbNote[] => {
      if (name !== 'notes') return [];
      if (operation === 'insert') return [serverInsert(body)];
      const hit = [...table.values()].filter((row) => filters.every((filter) => filter(row)));
      if (operation === 'delete') hit.forEach((row) => serverDelete(row.id));
      return operation === 'update' ? hit.map((row) => serverUpdate(row.id, body)) : hit.map((row) => ({ ...row }));
    };
    const query = {
      select: () => query,
      insert: (row: Partial<DbNote>) => { operation = 'insert'; body = row; return query; },
      update: (row: Partial<DbNote>) => { operation = 'update'; body = row; return query; },
      delete: () => { operation = 'delete'; return query; },
      eq: (column: keyof DbNote, value: unknown) => { filters.push((row) => row[column] === value); return query; },
      gt: (column: keyof DbNote, value: string) => {
        filters.push((row) => Date.parse(String(row[column])) > Date.parse(value));
        return query;
      },
      maybeSingle: async () => {
        const during = operation === 'select' ? srv.duringNextRead : null;
        if (during) {
          srv.duringNextRead = null;
          await during();
        }
        const data = run()[0] ?? null;
        if (operation !== 'select' && srv.loseNextReply) {
          srv.loseNextReply = false;
          return { data: null, error: { message: 'TypeError: Failed to fetch', code: '' }, status: 0 };
        }
        return { data, error: null, status: 200 };
      },
      then: (resolve: (value: unknown) => unknown) => Promise.resolve({ data: run(), error: null }).then(resolve),
    };
    return query;
  };
  const channel = {
    on: (_type: unknown, options: { event: string }, handler: (payload: { new: unknown; old: unknown }) => void) => {
      srv.handlers[options.event] = handler;
      return channel;
    },
    subscribe: () => channel,
  };
  return {
    supabase: { from, channel: () => channel, removeChannel: async () => {} },
    ownTable: (_userId: string, name: string) => from(name),
    fetchAllPaginated: async (build: () => PromiseLike<{ data: unknown }>) => ({ data: (await build()).data, error: null }),
  };
}
