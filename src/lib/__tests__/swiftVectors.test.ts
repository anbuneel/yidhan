/**
 * Golden vectors from the iOS crypto core, read with the web code.
 *
 * `ios/YidhanCore/Tests/Fixtures/swift-vectors.json` is written by the Swift tests
 * (`SwiftVectorTests.swift`). Every entry here must open, verify or re-derive with
 * `src/lib/`, so a note or key the iPhone app writes is one the web can read. The
 * other direction is `scripts/crypto-vectors.mjs` and the Swift `WebVectorTests`.
 *
 * Real Web Crypto and real Argon2id. Every secret in the file is fake.
 */

import { describe, it, expect, beforeAll } from 'vitest';
import { webcrypto } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { resolve } from 'node:path';

beforeAll(() => {
  if (!globalThis.crypto?.subtle) {
    Object.defineProperty(globalThis, 'crypto', {
      value: webcrypto,
      writable: true,
      configurable: true,
    });
  }
});

import {
  computeContentHash,
  decryptNote,
  deriveKeys,
  fromBase64,
  importAesKey,
  toBase64,
  verifyKeyCheck,
} from '../encryption';
import { deriveKekBytes, importKek, importMasterKey, unwrapMasterKey } from '../vaultKey';
import { parseKeyCheckVersion } from '../vaultMetadata';
import { validateNoteTitle } from '../../utils/validation';

interface SwiftVectors {
  wireFormat: { base64: Array<{ bytesHex: string; encoded: string }> };
  keys: {
    legacy: Array<{ name: string; passphrase: string; passphraseUtf8Hex: string; salt: string; encryptionKeyHex: string; hashKeyHex: string }>;
    kek: Array<{ name: string; passphrase: string; passphraseUtf8Hex: string; kekSalt: string; kekHex: string }>;
    vaultWrap: Array<{ name: string; userId: string; wrapVersion: number; kekHex: string; masterKeyHex: string; wrappedKey: string; wrapIv: string }>;
  };
  keyChecks: {
    sealed: Array<{ name: string; format: number; userId: string; encryptionKeyHex: string; keyCheck: string; keyCheckIv: string }>;
    legacyVersions: Array<{ name: string; present: boolean; stored?: unknown; format: number | null }>;
  };
  notes: {
    masterKeyHex: string;
    encrypted: Array<{
      name: string;
      noteId: string;
      userId: string;
      title: string;
      content: string;
      plaintextJsonHex: string;
      ciphertext: string;
      iv: string;
      contentHash: string;
      version: number;
    }>;
    titles: Array<{ name: string; input: string; output: string | null }>;
  };
}

const vectors = JSON.parse(
  readFileSync(resolve(process.cwd(), 'ios/YidhanCore/Tests/Fixtures/swift-vectors.json'), 'utf8')
) as SwiftVectors;

const OTHER_ID = '99999999-9999-4999-8999-999999999999';

function unhex(hex: string): Uint8Array {
  const bytes = new Uint8Array(hex.length / 2);
  for (let i = 0; i < bytes.length; i++) bytes[i] = parseInt(hex.slice(i * 2, i * 2 + 2), 16);
  return bytes;
}

function hex(bytes: Uint8Array): string {
  return Array.from(bytes, (byte) => byte.toString(16).padStart(2, '0')).join('');
}

const utf8Hex = (text: string) => hex(new TextEncoder().encode(text));

describe('swift-vectors.json, read by the web code', () => {
  it('has every part', () => {
    // A floor, so a file that lost its vectors fails instead of passing on nothing.
    expect(vectors.wireFormat.base64.length).toBeGreaterThanOrEqual(14);
    expect(vectors.keys.legacy.length).toBeGreaterThanOrEqual(4);
    expect(vectors.keys.kek.length).toBeGreaterThanOrEqual(2);
    expect(vectors.keys.vaultWrap.length).toBeGreaterThanOrEqual(3);
    expect(vectors.keyChecks.sealed.length).toBeGreaterThanOrEqual(2);
    expect(vectors.keyChecks.legacyVersions.length).toBeGreaterThanOrEqual(21);
    expect(vectors.notes.encrypted.length).toBeGreaterThanOrEqual(14);
    expect(vectors.notes.titles.length).toBeGreaterThanOrEqual(32);
  });

  describe('wire format', () => {
    it('reads and writes the same base64', () => {
      for (const vector of vectors.wireFormat.base64) {
        expect(hex(fromBase64(vector.encoded))).toBe(vector.bytesHex);
        expect(toBase64(unhex(vector.bytesHex))).toBe(vector.encoded);
      }
    });

    it('stores ciphertext and tag together, with no nonce in front', () => {
      // 64 bytes of K plus the 16-byte tag; a CryptoKit `combined` box would be 92.
      for (const vector of vectors.keys.vaultWrap) {
        expect(fromBase64(vector.wrappedKey)).toHaveLength(80);
        expect(fromBase64(vector.wrapIv)).toHaveLength(12);
      }
      for (const note of vectors.notes.encrypted) {
        expect(fromBase64(note.ciphertext)).toHaveLength(unhex(note.plaintextJsonHex).length + 16);
        expect(fromBase64(note.iv)).toHaveLength(12);
      }
    });

    it('writes every id in lowercase', () => {
      const ids = [
        ...vectors.keys.vaultWrap.map((vector) => vector.userId),
        ...vectors.keyChecks.sealed.map((vector) => vector.userId),
        ...vectors.notes.encrypted.flatMap((note) => [note.noteId, note.userId]),
      ];
      for (const id of ids) {
        expect(id).toMatch(/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/);
      }
    });
  });

  describe('keys', () => {
    it('derives the same legacy key pair', async () => {
      for (const vector of vectors.keys.legacy) {
        // The file kept the passphrase's bytes: no tool normalised it on the way here.
        expect(utf8Hex(vector.passphrase), vector.name).toBe(vector.passphraseUtf8Hex);
        const keys = await deriveKeys(vector.passphrase, fromBase64(vector.salt));
        expect(hex(keys.rawEncryptionKey), vector.name).toBe(vector.encryptionKeyHex);
        expect(hex(keys.rawHashKey), vector.name).toBe(vector.hashKeyHex);
      }
    });

    it('keeps composed and decomposed passphrases apart', () => {
      const composed = vectors.keys.legacy.find((vector) => vector.name === 'composed')!;
      const decomposed = vectors.keys.legacy.find((vector) => vector.name === 'decomposed')!;
      expect(composed.passphrase.normalize('NFC')).toBe(decomposed.passphrase.normalize('NFC'));
      expect(composed.passphrase).not.toBe(decomposed.passphrase);
      expect(composed.salt).toBe(decomposed.salt);
      expect(composed.encryptionKeyHex).not.toBe(decomposed.encryptionKeyHex);
    });

    it('derives the same KEK', async () => {
      for (const vector of vectors.keys.kek) {
        expect(utf8Hex(vector.passphrase), vector.name).toBe(vector.passphraseUtf8Hex);
        const kek = await deriveKekBytes(vector.passphrase, fromBase64(vector.kekSalt));
        expect(hex(kek), vector.name).toBe(vector.kekHex);
      }
    });

    it('unwraps K from a Swift wrap', async () => {
      for (const vector of vectors.keys.vaultWrap) {
        const kek = await importKek(unhex(vector.kekHex));
        const master = await unwrapMasterKey(kek, vector, vector.userId);
        expect(hex(master), vector.name).toBe(vector.masterKeyHex);
      }
    });

    it('does not unwrap for another user, another wrap version or an uppercase id', async () => {
      for (const vector of vectors.keys.vaultWrap) {
        const kek = await importKek(unhex(vector.kekHex));
        await expect(unwrapMasterKey(kek, vector, OTHER_ID)).rejects.toThrow('Vault key did not unwrap');
        await expect(unwrapMasterKey(kek, vector, vector.userId.toUpperCase())).rejects.toThrow('Vault key did not unwrap');
        await expect(unwrapMasterKey(kek, { ...vector, wrapVersion: vector.wrapVersion + 1 }, vector.userId)).rejects.toThrow(
          'Vault key did not unwrap'
        );
      }
    });
  });

  describe('key checks', () => {
    it('verifies a Swift key check in format v2', async () => {
      for (const vector of vectors.keyChecks.sealed) {
        expect(vector.format).toBe(2);
        const key = await importAesKey(unhex(vector.encryptionKeyHex));
        expect(await verifyKeyCheck(key, vector.keyCheck, vector.keyCheckIv, vector.userId, 2), vector.name).toBe(true);
      }
    });

    it('does not verify for another user, as format v1, or under another key', async () => {
      for (const vector of vectors.keyChecks.sealed) {
        const key = await importAesKey(unhex(vector.encryptionKeyHex));
        expect(await verifyKeyCheck(key, vector.keyCheck, vector.keyCheckIv, OTHER_ID, 2)).toBe(false);
        expect(await verifyKeyCheck(key, vector.keyCheck, vector.keyCheckIv, vector.userId.toUpperCase(), 2)).toBe(false);
        expect(await verifyKeyCheck(key, vector.keyCheck, vector.keyCheckIv, vector.userId, 1)).toBe(false);
        const otherKey = await importAesKey(new Uint8Array(32).fill(7));
        expect(await verifyKeyCheck(otherKey, vector.keyCheck, vector.keyCheckIv, vector.userId, 2)).toBe(false);
      }
    });

    it('reads encryption_key_check_version the way Swift does', () => {
      for (const vector of vectors.keyChecks.legacyVersions) {
        expect(parseKeyCheckVersion(vector.present ? vector.stored : undefined), vector.name).toBe(vector.format);
      }
      // Swift refuses every version it does not know. So does the web.
      expect(vectors.keyChecks.legacyVersions.filter((vector) => vector.format === null).length).toBeGreaterThanOrEqual(10);
    });
  });

  describe('notes', () => {
    it('decrypts every Swift note', async () => {
      const keys = await importMasterKey(unhex(vectors.notes.masterKeyHex), new Uint8Array(16));
      for (const note of vectors.notes.encrypted) {
        expect(note.version).toBe(1);
        const opened = await decryptNote(note.noteId, note.userId, note, keys.encryptionKey);
        expect(opened, note.name).toEqual({ title: note.title, content: note.content });
      }
    });

    it('encrypted exactly the bytes JSON.stringify writes', () => {
      for (const note of vectors.notes.encrypted) {
        expect(utf8Hex(JSON.stringify({ title: note.title, content: note.content })), note.name).toBe(note.plaintextJsonHex);
      }
    });

    it('computes the same content hash', async () => {
      const keys = await importMasterKey(unhex(vectors.notes.masterKeyHex), new Uint8Array(16));
      for (const note of vectors.notes.encrypted) {
        expect(await computeContentHash(note.title, note.content, keys.hashKey), note.name).toBe(note.contentHash);
      }
    });

    it('does not decrypt under another note id, another user id or an uppercase id', async () => {
      const keys = await importMasterKey(unhex(vectors.notes.masterKeyHex), new Uint8Array(16));
      const note = vectors.notes.encrypted[0];
      await expect(decryptNote(OTHER_ID, note.userId, note, keys.encryptionKey)).rejects.toThrow();
      await expect(decryptNote(note.noteId, OTHER_ID, note, keys.encryptionKey)).rejects.toThrow();
      await expect(decryptNote(note.userId, note.noteId, note, keys.encryptionKey)).rejects.toThrow();
      await expect(decryptNote(note.noteId.toUpperCase(), note.userId, note, keys.encryptionKey)).rejects.toThrow();
      // The HMAC half of K is not the note key.
      const hashHalf = await importAesKey(unhex(vectors.notes.masterKeyHex).slice(32));
      await expect(decryptNote(note.noteId, note.userId, note, hashHalf)).rejects.toThrow();
    });

    it('stores only titles the web accepts', () => {
      for (const note of vectors.notes.encrypted) {
        expect(validateNoteTitle(note.title), note.name).toBe(note.title);
      }
    });

    it('applies the title rule the way the web does', () => {
      for (const vector of vectors.notes.titles) {
        let output: string | null = null;
        try {
          output = validateNoteTitle(vector.input);
        } catch {
          // Over the limit.
        }
        expect(output, vector.name).toBe(vector.output);
      }
      expect(vectors.notes.titles.some((vector) => vector.output === null)).toBe(true);
    });
  });
});
