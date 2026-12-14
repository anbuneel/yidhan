/**
 * Note rows and sync queue entries written by the iOS store, read with the web code.
 *
 * `ios/YidhanCore/Tests/Fixtures/swift-stored-rows.json` is written by the Swift tests
 * (`SwiftStoredRowsTests.swift`) through the iOS save pipeline and its GRDB store. Each
 * row goes into the web's own IndexedDB and is read back with `fetchDecryptedNotes`;
 * each queue payload is decrypted as the server row it will become, with
 * `decryptNoteFromServer`. So a note the iPhone saves is one the web can open, locally
 * and after upload.
 *
 * Real Web Crypto. Every key, IV, id and note text in the file is fake.
 */
import 'fake-indexeddb/auto';
import { describe, it, expect, vi, afterAll } from 'vitest';
import { readFileSync } from 'node:fs';
import { resolve } from 'node:path';
import Dexie from 'dexie';
import { computeContentHash } from '../encryption';
import { importMasterKey } from '../vaultKey';
import { getOfflineDb, type LocalNote } from '../offlineDb';
import type { Note } from '../../types';

vi.mock('../../utils/reliabilityTelemetry', () => ({
  reportReliabilityIssue: vi.fn(),
  addReliabilityBreadcrumb: vi.fn(),
}));

interface StoredRow {
  id: string;
  userId: string;
  pinned: boolean;
  deletedAt: number | null;
  createdAt: number;
  updatedAt: number;
  syncStatus: 'synced' | 'pending' | 'conflict';
  lastSyncedAt: number | null;
  serverUpdatedAt: number | null;
  localUpdatedAt: number;
  encryptedPayload: string;
  encryptionIv: string;
  encryptionVersion: number;
  contentHash: string;
  confirmedContentHash: string | null;
  expect: { title: string; content: string };
}

interface QueueEntry {
  operation: 'create' | 'update';
  entityType: 'note';
  entityId: string;
  payload: {
    title: string;
    content: string;
    pinned?: boolean;
    encrypted_payload: string;
    encryption_iv: string;
    encryption_version: number;
    content_hash: string;
  };
  createdAt: number;
  retryCount: number;
  status: 'pending' | 'blocked';
  expect: { title: string; content: string };
}

const fixture = JSON.parse(
  readFileSync(resolve(__dirname, '../../../ios/YidhanCore/Tests/Fixtures/swift-stored-rows.json'), 'utf8')
) as { userId: string; masterKeyHex: string; notes: StoredRow[]; syncQueue: QueueEntry[] };

function unhex(hex: string): Uint8Array {
  const out = new Uint8Array(hex.length / 2);
  for (let i = 0; i < out.length; i++) out[i] = parseInt(hex.slice(i * 2, i * 2 + 2), 16);
  return out;
}

async function keys() {
  return importMasterKey(unhex(fixture.masterKeyHex), new Uint8Array(16));
}

describe('swift-stored-rows.json, read by the web code', () => {
  afterAll(async () => {
    const db = getOfflineDb(fixture.userId);
    db.close();
    await Dexie.delete(db.name);
  });

  it('has rows and queue entries', () => {
    expect(fixture.notes.length).toBe(2);
    expect(fixture.syncQueue.map((entry) => entry.operation)).toEqual(['create', 'create', 'update']);
  });

  it('opens every Swift row from the web’s IndexedDB with fetchDecryptedNotes', async () => {
    const { fetchDecryptedNotes } = await import('../../services/encryptedNotes');
    const db = getOfflineDb(fixture.userId);
    for (const row of fixture.notes) {
      // The web's row shape: the same columns, plus its always-empty plaintext columns.
      const local: LocalNote = { ...row, title: '', content: '' };
      delete (local as Partial<StoredRow>).expect;
      await db.notes.put(local);
    }
    const notes = await fetchDecryptedNotes(fixture.userId, await keys());
    expect(notes.length).toBe(fixture.notes.length);
    for (const row of fixture.notes) {
      const note = notes.find((candidate) => candidate.id === row.id);
      expect(note?.decryptionFailed, row.id).toBeFalsy();
      expect({ title: note?.title, content: note?.content }, row.id).toEqual(row.expect);
      expect(note?.syncStatus).toBe('pending');
    }
  });

  it('opens every queued payload as the server row it becomes', async () => {
    const { decryptNoteFromServer } = await import('../../services/encryptedNotes');
    const k = await keys();
    for (const entry of fixture.syncQueue) {
      expect(entry.entityType).toBe('note');
      expect(entry.status).toBe('pending');
      expect(entry.retryCount).toBe(0);
      expect(entry.payload.title).toBe('');
      expect(entry.payload.content).toBe('');
      expect(entry.payload.encryption_version).toBe(1);
      expect('pinned' in entry.payload).toBe(entry.operation === 'create');
      const serverNote: Note = {
        id: entry.entityId,
        title: entry.payload.title,
        content: entry.payload.content,
        createdAt: new Date(entry.createdAt),
        updatedAt: new Date(entry.createdAt),
        tags: [],
        pinned: entry.payload.pinned ?? false,
        deletedAt: null,
        encryptedPayload: entry.payload.encrypted_payload,
        encryptionIv: entry.payload.encryption_iv,
        encryptionVersion: entry.payload.encryption_version,
        contentHash: entry.payload.content_hash,
      };
      const opened = await decryptNoteFromServer(serverNote, fixture.userId, k);
      expect({ title: opened.title, content: opened.content }, `${entry.entityId} ${entry.operation}`).toEqual(entry.expect);
    }
  });

  it('computes the same content hash for every row and payload', async () => {
    const k = await keys();
    for (const row of fixture.notes) {
      expect(await computeContentHash(row.expect.title, row.expect.content, k.hashKey), row.id).toBe(row.contentHash);
    }
    for (const entry of fixture.syncQueue) {
      expect(await computeContentHash(entry.expect.title, entry.expect.content, k.hashKey)).toBe(entry.payload.content_hash);
    }
  });

  it('keeps each row’s latest save in its last queued payload', () => {
    for (const row of fixture.notes) {
      const last = fixture.syncQueue.filter((entry) => entry.entityId === row.id).at(-1);
      expect(last?.payload.encrypted_payload, row.id).toBe(row.encryptedPayload);
      expect(last?.payload.content_hash, row.id).toBe(row.contentHash);
    }
  });
});
