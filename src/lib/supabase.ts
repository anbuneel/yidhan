import { createClient } from '@supabase/supabase-js';
import type { Database } from '../types/database';

const supabaseUrl = import.meta.env.VITE_SUPABASE_URL;
const supabaseAnonKey = import.meta.env.VITE_SUPABASE_ANON_KEY;

if (!supabaseUrl || !supabaseAnonKey) {
  throw new Error('Missing Supabase environment variables');
}

/** Names the account a request is for. Read and taken off by `ownerFetch`; never sent. */
const OWNER_HEADER = 'x-yidhan-owner';

/** The account a token belongs to. Null for the anon key, which belongs to none. */
function tokenOwner(authorization: string | null): string | null {
  try {
    const payload = authorization!.split('.')[1].replace(/-/g, '+').replace(/_/g, '/');
    return JSON.parse(atob(payload)).sub ?? null;
  } catch {
    return null;
  }
}

/**
 * With no session, or when a refresh fails, the client sends the anon key instead of a token.
 * Row level security then answers with no rows and no error, which reads as an empty library.
 * So a request made with `ownTable` goes out only with a token of its own account. It is
 * checked here, on the token being sent, because a session can end in the middle of a sync.
 * Refused, it fails like a dropped connection: queued changes wait and use up no try.
 */
const ownerFetch: typeof fetch = async (input, init) => {
  const headers = new Headers(init?.headers);
  const owner = headers.get(OWNER_HEADER);
  if (owner === null) return fetch(input, init);
  if (tokenOwner(headers.get('Authorization')) !== owner) {
    throw new Error('Not signed in to the account these notes belong to');
  }
  headers.delete(OWNER_HEADER);
  return fetch(input, { ...init, headers });
};

export const supabase = createClient<Database>(supabaseUrl, supabaseAnonKey, {
  global: { fetch: ownerFetch },
});

/**
 * A query on `userId`'s own rows, which fails unless it is sent as that user. Everything that
 * fills or empties the offline store, or sends its queue, goes through here.
 */
export function ownTable<Table extends 'notes' | 'tags' | 'note_tags' | 'schema_version'>(
  userId: string,
  table: Table
) {
  const query = supabase.from(table);
  query.headers.set(OWNER_HEADER, userId);
  return query;
}

/**
 * Paginated fetch helper for Supabase queries.
 *
 * Supabase returns a maximum of 1000 rows per request by default.
 * This helper paginates through all results using .order('id') for
 * deterministic pagination (UUIDs are immutable across concurrent writes).
 *
 * On mid-pagination error (e.g. pages 1-3 succeeded, page 4 failed),
 * returns both the data collected so far AND the error. Callers decide:
 * - For data upserts: apply what was fetched, report 'partial'
 * - For membership queries: skip deletion reconciliation entirely
 */
const PAGE_SIZE = 1000;

/** Minimal interface for a Supabase query builder that supports pagination */
interface PaginatableQuery<T> {
  order(column: string): this;
  range(from: number, to: number): PromiseLike<{
    data: T[] | null;
    error: { message: string; code?: string } | null;
  }>;
}

export async function fetchAllPaginated<T>(
  queryBuilder: () => PaginatableQuery<T>
): Promise<{ data: T[]; error: Error | null }> {
  const allData: T[] = [];
  let offset = 0;

  while (true) {
    // .order('id') ensures deterministic pagination:
    // without stable ordering, concurrent inserts/updates can shift rows
    // between pages, causing duplicates or skipped entries.
    const { data, error } = await queryBuilder()
      .order('id')
      .range(offset, offset + PAGE_SIZE - 1);

    if (error) {
      // Preserve the error code (e.g. PostgreSQL '42703' for missing column)
      // so callers can make decisions based on specific error types
      const err = new Error(error.message);
      if (error.code) {
        (err as Error & { code?: string }).code = error.code;
      }
      return { data: allData, error: err };
    }
    // No list at all, such as a 404 with no body, is not an empty one.
    if (!data) return { data: allData, error: new Error('The server answered without a list') };

    allData.push(...data);
    if (data.length < PAGE_SIZE) break; // Last page
    offset += PAGE_SIZE;
  }

  return { data: allData, error: null };
}
