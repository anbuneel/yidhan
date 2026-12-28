/**
 * Server rows written by the iOS sync writes, read with the web code.
 *
 * `tests/contract-fixtures/swift-server-rows.json` is written by the Swift tests
 * (`SwiftServerRowsTests.swift`): notes the iOS transport created, updated over a
 * filtered version, and rebuilt from local ciphertext, as the fake PostgREST holds them.
 * Each row goes through the web's own hydration (`hydrateFromServer`, which checks it is
 * encrypted and maps its timestamps) into IndexedDB, and is read back with
 * `fetchDecryptedNotes`. So a note the iPhone uploads is one the web can pull and open.
 *
 * `swiftStoredRows.test.ts` (167-6) covers the queued payload's ciphertext. This covers
 * what the upload adds: `created_at` and `display_updated_at` sent from the local row,
 * and a server `updated_at` with microseconds and an offset.
 *
 * Real Web Crypto. Every key, IV, id and note text in the file is fake.
 */
import 'fake-indexeddb/auto';
import { describe, it, expect, vi, afterAll } from 'vitest';
import { readFileSync } from 'node:fs';
import { resolve } from 'node:path';
import Dexie from 'dexie';
import { importMasterKey } from '../vaultKey';
import { getOfflineDb } from '../offlineDb';
import { isLaunchEncryptedDbNote } from '../../utils/noteEncryptionInvariant';

interface ServerRow {
  id: string;
  user_id: string;
  title: string;
  content: string;
  pinned: boolean;
  deleted_at: string | null;
  created_at: string;
  display_updated_at: string | null;
  updated_at: string;
  encrypted_payload: string;
  encryption_iv: string;
  encryption_version: number;
  content_hash: string;
  expect: { title: string; content: string };
}

const fixture = JSON.parse(
  readFileSync(resolve(__dirname, '../../../tests/contract-fixtures/swift-server-rows.json'), 'utf8')
) as { userId: string; masterKeyHex: string; notes: ServerRow[] };

const serverRows = fixture.notes.map((row) => {
  const copy: Partial<ServerRow> = { ...row };
  delete copy.expect;
  return copy;
});

vi.mock('../../utils/reliabilityTelemetry', () => ({
  reportReliabilityIssue: vi.fn(),
  addReliabilityBreadcrumb: vi.fn(),
}));

// The three hydration reads, answered from the fixture. Notes and tags go through
// fetchAllPaginated; tag links are read from the client, a page at a time.
vi.mock('../supabase', () => {
  const answer = (table: string) => {
    const result = Promise.resolve({ data: table === 'notes' ? serverRows : [], error: null });
    const query = Object.assign(result, { order: () => query, range: () => result });
    return query;
  };
  return {
    supabase: { from: (table: string) => ({ select: () => answer(table) }) },
    ownTable: (_userId: string, table: string) => ({ select: () => answer(table) }),
    fetchAllPaginated: (query: () => PromiseLike<unknown>) => query(),
  };
});

function unhex(hex: string): Uint8Array {
  const out = new Uint8Array(hex.length / 2);
  for (let i = 0; i < out.length; i++) out[i] = parseInt(hex.slice(i * 2, i * 2 + 2), 16);
  return out;
}

describe('swift-server-rows.json, read by the web code', () => {
  afterAll(async () => {
    const db = getOfflineDb(fixture.userId);
    db.close();
    await Dexie.delete(db.name);
  });

  it('holds a created, an updated and a rebuilt note, each encrypted', () => {
    expect(fixture.notes.length).toBe(3);
    for (const row of fixture.notes) {
      expect(isLaunchEncryptedDbNote(row), row.id).toBe(true);
      expect(row.user_id).toBe(fixture.userId);
      expect(Object.keys(row)).not.toContain('updatedAt');
    }
  });

  it('hydrates every row and opens it with fetchDecryptedNotes', async () => {
    const { hydrateFromServer } = await import('../../services/offlineNotes');
    const { fetchDecryptedNotes } = await import('../../services/encryptedNotes');
    await hydrateFromServer(fixture.userId);

    const keys = await importMasterKey(unhex(fixture.masterKeyHex), new Uint8Array(16));
    const notes = await fetchDecryptedNotes(fixture.userId, keys);
    expect(notes.length).toBe(fixture.notes.length);
    for (const row of fixture.notes) {
      const note = notes.find((candidate) => candidate.id === row.id);
      expect(note?.decryptionFailed, row.id).toBeFalsy();
      expect({ title: note?.title, content: note?.content }, row.id).toEqual(row.expect);
      expect(note?.syncStatus, row.id).toBe('synced');
    }
  });

  it('reads the timestamps the insert mapping sent', async () => {
    const db = getOfflineDb(fixture.userId);
    for (const row of fixture.notes) {
      const local = await db.notes.get(row.id);
      expect(local?.createdAt, row.id).toBe(Date.parse(row.created_at));
      expect(Number.isNaN(local?.createdAt)).toBe(false);
      expect(local?.updatedAt, row.id).toBe(Date.parse(row.display_updated_at ?? row.updated_at));
      expect(local?.lastSyncedAt, row.id).toBe(Date.parse(row.updated_at));
      expect(Number.isNaN(local?.lastSyncedAt)).toBe(false);
    }
  });
});
