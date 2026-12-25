/**
 * Golden vectors from the Android crypto core, read with the web code.
 *
 * `tests/contract-fixtures/kotlin-vectors.json` is written by the Kotlin tests
 * (`KotlinVectorTest.kt` in `android/core`). Every entry must open, verify or re-derive
 * with `src/lib/`, so a note or key the Android app writes is one the web can read. The
 * other direction is `scripts/crypto-vectors.mjs` and the Kotlin `ContractVectorTest`.
 *
 * Real Web Crypto and real Argon2id. Every secret in the file is fake.
 */

import { describe, it, expect, beforeAll } from 'vitest';
import { webcrypto } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { resolve } from 'node:path';

beforeAll(() => {
  if (!globalThis.crypto?.subtle) {
    Object.defineProperty(globalThis, 'crypto', { value: webcrypto, writable: true, configurable: true });
  }
});

import { computeContentHash, decryptNote, deriveKeys, fromBase64, importAesKey, toBase64, verifyKeyCheck } from '../encryption';
import { deriveKekBytes, importKek, importMasterKey, unwrapMasterKey } from '../vaultKey';
import { parseKeyCheckVersion } from '../vaultMetadata';
import { validateNoteTitle } from '../../utils/validation';

interface DerivedVector {
  name: string;
  passphraseUtf8Hex: string;
  salt: string;
  encryptionKeyHex: string;
  hashKeyHex: string;
}

interface KotlinVectors {
  wireFormat: { base64: Array<{ bytesHex: string; encoded: string }> };
  keys: {
    legacy: Array<DerivedVector & { passphrase: string }>;
    unpairedSurrogate: Array<DerivedVector & { passphraseUtf16Hex: string }>;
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
  readFileSync(resolve(process.cwd(), 'tests/contract-fixtures/kotlin-vectors.json'), 'utf8')
) as KotlinVectors;

/** Six 64 MiB derivations in one test pass the default 5 seconds on a busy machine. */
const DERIVATION_TIMEOUT = 30_000;

const OTHER_ID = '99999999-9999-4999-8999-999999999999';
const LOWERCASE_UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;

const unhex = (text: string) => Uint8Array.from(text.match(/../g) ?? [], (byte) => parseInt(byte, 16));
const hex = (bytes: Uint8Array) => Array.from(bytes, (byte) => byte.toString(16).padStart(2, '0')).join('');
const utf8Hex = (text: string) => hex(new TextEncoder().encode(text));
const fromUtf16Hex = (text: string) => String.fromCharCode(...(text.match(/..../g) ?? []).map((unit) => parseInt(unit, 16)));

describe('kotlin-vectors.json, read by the web code', () => {
  it('has every part', () => {
    // A floor, so a file that lost its vectors fails instead of passing on nothing.
    expect(vectors.wireFormat.base64.length).toBeGreaterThanOrEqual(14);
    expect(vectors.keys.legacy.length).toBeGreaterThanOrEqual(4);
    expect(vectors.keys.unpairedSurrogate.length).toBeGreaterThanOrEqual(2);
    expect(vectors.keys.kek.length).toBeGreaterThanOrEqual(2);
    expect(vectors.keys.vaultWrap.length).toBeGreaterThanOrEqual(3);
    expect(vectors.keyChecks.sealed.length).toBeGreaterThanOrEqual(2);
    expect(vectors.keyChecks.legacyVersions.length).toBeGreaterThanOrEqual(21);
    expect(vectors.notes.encrypted.length).toBeGreaterThanOrEqual(14);
    expect(vectors.notes.titles.length).toBeGreaterThanOrEqual(32);
  });

  it('reads and writes the same base64, with no line breaks', () => {
    for (const vector of vectors.wireFormat.base64) {
      expect(hex(fromBase64(vector.encoded))).toBe(vector.bytesHex);
      expect(toBase64(unhex(vector.bytesHex))).toBe(vector.encoded);
    }
    expect(vectors.wireFormat.base64.some((vector) => vector.encoded.length > 76)).toBe(true);
  });

  it('derives the same legacy key pair', async () => {
    const all = [
      ...vectors.keys.legacy,
      // The browser writes half an emoji as U+FFFD, and Kotlin must too.
      ...vectors.keys.unpairedSurrogate.map((vector) => ({ ...vector, passphrase: fromUtf16Hex(vector.passphraseUtf16Hex) })),
    ];
    for (const vector of all) {
      expect(utf8Hex(vector.passphrase), vector.name).toBe(vector.passphraseUtf8Hex);
      const keys = await deriveKeys(vector.passphrase, fromBase64(vector.salt));
      expect(hex(keys.rawEncryptionKey), vector.name).toBe(vector.encryptionKeyHex);
      expect(hex(keys.rawHashKey), vector.name).toBe(vector.hashKeyHex);
    }
  }, DERIVATION_TIMEOUT);

  it('derives the same KEK', async () => {
    for (const vector of vectors.keys.kek) {
      expect(utf8Hex(vector.passphrase), vector.name).toBe(vector.passphraseUtf8Hex);
      expect(hex(await deriveKekBytes(vector.passphrase, fromBase64(vector.kekSalt))), vector.name).toBe(vector.kekHex);
    }
  }, DERIVATION_TIMEOUT);

  it('unwraps K, and only for its own user and wrap version', async () => {
    for (const vector of vectors.keys.vaultWrap) {
      expect(vector.userId).toMatch(LOWERCASE_UUID);
      const kek = await importKek(unhex(vector.kekHex));
      expect(hex(await unwrapMasterKey(kek, vector, vector.userId)), vector.name).toBe(vector.masterKeyHex);
      await expect(unwrapMasterKey(kek, vector, OTHER_ID)).rejects.toThrow('Vault key did not unwrap');
      await expect(unwrapMasterKey(kek, { ...vector, wrapVersion: vector.wrapVersion + 1 }, vector.userId)).rejects.toThrow(
        'Vault key did not unwrap'
      );
    }
  });

  it('verifies a key check in format v2, and only for its own user', async () => {
    for (const vector of vectors.keyChecks.sealed) {
      expect(vector.format).toBe(2);
      expect(vector.userId).toMatch(LOWERCASE_UUID);
      const key = await importAesKey(unhex(vector.encryptionKeyHex));
      expect(await verifyKeyCheck(key, vector.keyCheck, vector.keyCheckIv, vector.userId, 2), vector.name).toBe(true);
      expect(await verifyKeyCheck(key, vector.keyCheck, vector.keyCheckIv, OTHER_ID, 2)).toBe(false);
      expect(await verifyKeyCheck(key, vector.keyCheck, vector.keyCheckIv, vector.userId, 1)).toBe(false);
    }
  });

  it('reads encryption_key_check_version the way Kotlin does', () => {
    for (const vector of vectors.keyChecks.legacyVersions) {
      expect(parseKeyCheckVersion(vector.present ? vector.stored : undefined), vector.name).toBe(vector.format);
    }
  });

  it('decrypts every note, over the bytes JSON.stringify writes, with the same content hash', async () => {
    const keys = await importMasterKey(unhex(vectors.notes.masterKeyHex), new Uint8Array(16));
    for (const note of vectors.notes.encrypted) {
      expect(note.version).toBe(1);
      expect(note.noteId).toMatch(LOWERCASE_UUID);
      expect(note.userId).toMatch(LOWERCASE_UUID);
      const text = { title: note.title, content: note.content };
      expect(await decryptNote(note.noteId, note.userId, note, keys.encryptionKey), note.name).toEqual(text);
      expect(utf8Hex(JSON.stringify(text)), note.name).toBe(note.plaintextJsonHex);
      expect(await computeContentHash(note.title, note.content, keys.hashKey), note.name).toBe(note.contentHash);
      // ciphertext || tag, with no IV in front.
      expect(fromBase64(note.ciphertext)).toHaveLength(note.plaintextJsonHex.length / 2 + 16);
      expect(fromBase64(note.iv)).toHaveLength(12);
    }
  });

  it('does not decrypt a note under another note id or user id', async () => {
    const keys = await importMasterKey(unhex(vectors.notes.masterKeyHex), new Uint8Array(16));
    const note = vectors.notes.encrypted[0];
    await expect(decryptNote(OTHER_ID, note.userId, note, keys.encryptionKey)).rejects.toThrow();
    await expect(decryptNote(note.noteId, OTHER_ID, note, keys.encryptionKey)).rejects.toThrow();
    await expect(decryptNote(note.noteId.toUpperCase(), note.userId, note, keys.encryptionKey)).rejects.toThrow();
  });

  it('applies the title rule the way the web does', () => {
    for (const note of vectors.notes.encrypted) {
      expect(validateNoteTitle(note.title), note.name).toBe(note.title);
    }
    for (const vector of vectors.notes.titles) {
      if (vector.output === null) {
        expect(() => validateNoteTitle(vector.input), vector.name).toThrow();
      } else {
        expect(validateNoteTitle(vector.input), vector.name).toBe(vector.output);
      }
    }
    expect(vectors.notes.titles.some((vector) => vector.output === null)).toBe(true);
  });
});
