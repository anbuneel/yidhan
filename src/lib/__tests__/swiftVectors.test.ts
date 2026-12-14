/**
 * Golden vectors from the iOS crypto core, read with the web code.
 *
 * `ios/YidhanCore/Tests/Fixtures/swift-vectors.json` is written by the Swift tests
 * (`SwiftVectorTests.swift`). Every entry here must open, verify or re-derive with
 * `src/lib/`, so a note or key the iPhone app writes is one the web can read. The
 * other direction is `scripts/crypto-vectors.mjs` and the Swift `WebVectorTests`.
 *
 * The vault part holds whole accounts the Swift procedures built: migrated, given a
 * recovery key, re-wrapped under a new passphrase, set up from nothing. The web's own
 * unlock service opens each one. Supabase is replaced by a stub that records writes,
 * and no unlock here may write.
 *
 * Real Web Crypto and real Argon2id. Every secret in the file is fake.
 */

import { describe, it, expect, beforeAll, vi } from 'vitest';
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
  decryptSharePayload,
  fromBase64Url,
  deriveKeys,
  fromBase64,
  importAesKey,
  toBase64,
  verifyKeyCheck,
} from '../encryption';
import { copyMasterKey, deriveKekBytes, importKek, importMasterKey, unlockVault, unwrapMasterKey } from '../vaultKey';
import { parseKeyCheckVersion, readRecoveryWrap, readVaultMetadata, selectKeyCheck } from '../vaultMetadata';
import { openVaultWithRecoveryKey } from '../recoveryKey';
import { formatRecoveryKey, parseRecoveryKey, recoveryKeysMatch } from '../recoveryKeyFormat';
import { passphraseUnlock } from '../../services/vaultUnlock';
import { evaluatePassphraseStrength, validatePassphrasePolicy, MIN_PASSPHRASE_LENGTH } from '../../utils/passphrasePolicy';
import { validateNoteTitle } from '../../utils/validation';
import { parseShareRoute } from '../../utils/shareRoute';
import { BackupPassphraseError, openEncryptedBackup, parseBackupEnvelope } from '../../utils/encryptedBackup';

// The unlock service imports the Supabase client. Nothing here may reach it: an unlock
// of these accounts writes nothing, and the stub records a call if one happens.
const supabaseAuth = vi.hoisted(() => ({
  getUser: vi.fn(async () => ({ data: { user: null }, error: null })),
  updateUser: vi.fn(async () => ({ data: { user: null }, error: null })),
}));
vi.mock('../supabase', () => ({ supabase: { auth: supabaseAuth } }));

interface SwiftVaultAccount {
  name: string;
  userId: string;
  passphrase: string;
  passphraseUtf8Hex: string;
  oldPassphrase?: string;
  masterKeyHex: string;
  recoveryKeyText?: string;
  replacedRecoveryKeyText?: string;
  metadata: Record<string, unknown>;
  expect: {
    vaultStatus: 'absent' | 'valid' | 'unsupported' | 'malformed';
    recoveryWrapStatus: 'absent' | 'valid' | 'unsupported' | 'malformed';
    path: 'vault' | 'legacy' | 'legacyFallback';
    hasMigration: boolean;
    hasLegacyKeyCheckUpgrade: boolean;
    offerRecoveryKey: boolean;
    keyCheckSource: 'vault' | 'legacy';
    wrapVersion?: number;
    keyCheckVersion?: number;
    recoveryVersion?: number;
    migratedAt?: string;
  };
}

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
  vault: {
    accounts: SwiftVaultAccount[];
    recoveryKeyText: {
      format: Array<{ name: string; bytesHex: string; text: string }>;
      parse: Array<{ name: string; input: string; bytesHex: string | null }>;
    };
    passphrasePolicy: {
      minimumLength: number;
      cases: Array<{
        name: string;
        passphrase: string;
        utf16Length: number;
        strength: { label: string; score: number } | null;
        error: string | null;
      }>;
    };
    metadataClasses: {
      vault: Array<{
        name: string;
        present: boolean;
        raw?: unknown;
        status: string;
        wrapVersion?: number;
        keyCheckVersion?: number;
        hasRecoveryWrap?: boolean;
      }>;
      recoveryWrap: Array<{ name: string; present: boolean; raw?: unknown; status: string }>;
    };
  };
  letters: {
    origin: string;
    letters: Array<{
      name: string;
      title: string;
      content: string;
      tags: Array<{ name: string; color: string }>;
      sharedAt: string;
      token: string;
      keyHex: string;
      keyFragment: string;
      encryptedPayload: string;
      iv: string;
      encryptionVersion: number;
      linkWithSlug: string;
      linkWithoutSlug: string;
    }>;
  };
  backups: {
    files: Array<{
      name: string;
      passphrase: string;
      passphraseUtf8Hex: string;
      payloadUtf8Hex: string;
      fileText: string;
    }>;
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
    expect(vectors.vault.accounts.map((account) => account.name)).toEqual([
      'migrated',
      'with-recovery-key',
      'recovery-key-replaced',
      'rewrapped',
      'legacy-key-check-upgraded',
      'new-account',
    ]);
    expect(vectors.vault.recoveryKeyText.format.length).toBeGreaterThanOrEqual(7);
    expect(vectors.vault.recoveryKeyText.parse.length).toBeGreaterThanOrEqual(48);
    expect(vectors.vault.passphrasePolicy.cases.length).toBeGreaterThanOrEqual(74);
    expect(vectors.vault.metadataClasses.vault.length).toBeGreaterThanOrEqual(83);
    expect(vectors.vault.metadataClasses.recoveryWrap.length).toBeGreaterThanOrEqual(33);
    expect(vectors.letters.letters.length).toBeGreaterThanOrEqual(4);
    expect(vectors.backups.files.length).toBeGreaterThanOrEqual(2);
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

  describe('vault accounts the Swift procedures built', () => {
    const salt = (account: SwiftVaultAccount) => fromBase64(account.metadata.encryption_salt as string);
    const unlock = (account: SwiftVaultAccount, passphrase: string, userId = account.userId) =>
      passphraseUnlock({ passphrase, salt: salt(account), userId, metadata: account.metadata });
    const validVault = (account: SwiftVaultAccount) => {
      const read = readVaultMetadata(account.metadata.vault);
      if (read.status !== 'valid') throw new Error(`${account.name} has no valid vault`);
      return read.vault;
    };
    const withVault = vectors.vault.accounts.filter((account) => account.expect.vaultStatus === 'valid');
    const withRecoveryKey = vectors.vault.accounts.filter((account) => account.recoveryKeyText);

    it('reads each account the way Swift read it', () => {
      for (const account of vectors.vault.accounts) {
        const read = readVaultMetadata(account.metadata.vault);
        expect(read.status, account.name).toBe(account.expect.vaultStatus);
        expect(selectKeyCheck(account.metadata).source, account.name).toBe(account.expect.keyCheckSource);
        if (read.status !== 'valid') continue;
        expect(read.vault.wrapVersion, account.name).toBe(account.expect.wrapVersion);
        expect(read.vault.keyCheckVersion, account.name).toBe(account.expect.keyCheckVersion);
        expect(read.vault.migratedAt, account.name).toBe(account.expect.migratedAt);
        expect(new Date(read.vault.migratedAt).toISOString(), account.name).toBe(read.vault.migratedAt);
        const recovery = readRecoveryWrap((account.metadata.vault as Record<string, unknown>).recoveryWrap);
        expect(recovery.status, account.name).toBe(account.expect.recoveryWrapStatus);
        expect(read.vault.recoveryWrap?.recoveryVersion, account.name).toBe(account.expect.recoveryVersion);
      }
      expect(withVault).toHaveLength(5);
      expect(withRecoveryKey).toHaveLength(4);
    });

    it('unlocks each account with its passphrase, to the same K, and writes nothing', async () => {
      supabaseAuth.getUser.mockClear();
      supabaseAuth.updateUser.mockClear();
      for (const account of vectors.vault.accounts) {
        expect(utf8Hex(account.passphrase), account.name).toBe(account.passphraseUtf8Hex);
        const result = await unlock(account, account.passphrase);
        if (!result) throw new Error(`${account.name} did not unlock`);
        expect(hex(copyMasterKey(result.keys)), account.name).toBe(account.masterKeyHex);
        expect(result.migration !== null, account.name).toBe(account.expect.hasMigration);
        expect(result.offerRecoveryKey, account.name).toBe(account.expect.offerRecoveryKey);

        // What a restore path does: the stored key check verifies under K.
        const check = selectKeyCheck(account.metadata);
        expect(check.keyCheckVersion, account.name).toBe(2);
        expect(
          await verifyKeyCheck(result.keys.encryptionKey, check.keyCheck as string, check.keyCheckIv as string, account.userId, 2),
          account.name
        ).toBe(true);
      }
      // The web upgrades a v1 legacy key check by writing. No write means the check
      // Swift upgraded was read as v2.
      expect(supabaseAuth.updateUser).not.toHaveBeenCalled();
      expect(supabaseAuth.getUser).not.toHaveBeenCalled();
    }, 60_000);

    it('does not unlock with a wrong passphrase, the old passphrase or another user id', async () => {
      for (const account of vectors.vault.accounts) {
        expect(await unlock(account, `${account.passphrase} `), account.name).toBeNull();
        expect(await unlock(account, account.passphrase, OTHER_ID), account.name).toBeNull();
        if (account.oldPassphrase) {
          expect(await unlock(account, account.oldPassphrase), account.name).toBeNull();
        }
      }
      expect(vectors.vault.accounts.some((account) => account.oldPassphrase)).toBe(true);
      expect(supabaseAuth.updateUser).not.toHaveBeenCalled();
    }, 60_000);

    it('opens each vault through the vault path, not the legacy fallback', async () => {
      for (const account of withVault) {
        const keys = await unlockVault(account.passphrase, validVault(account), account.userId, salt(account));
        if (!keys) throw new Error(`${account.name}: the vault did not open`);
        expect(hex(copyMasterKey(keys)), account.name).toBe(account.masterKeyHex);
      }
    }, 60_000);

    it('opens with the recovery key Swift showed, in any spelling the web accepts', async () => {
      for (const account of withRecoveryKey) {
        const text = account.recoveryKeyText as string;
        const key = parseRecoveryKey(text);
        if (!key) throw new Error(`${account.name}: the recovery key did not parse`);
        expect(formatRecoveryKey(key), account.name).toBe(text);
        expect(recoveryKeysMatch(text, text.toLowerCase().replace(/-/g, ' ')), account.name).toBe(true);
        const keys = await openVaultWithRecoveryKey(key, validVault(account), account.userId, salt(account));
        if (!keys) throw new Error(`${account.name}: the recovery key did not open the vault`);
        expect(hex(copyMasterKey(keys)), account.name).toBe(account.masterKeyHex);

        // Not under another user id, and not with a key one bit away.
        expect(await openVaultWithRecoveryKey(key, validVault(account), OTHER_ID, salt(account)), account.name).toBeNull();
        const flipped = key.slice();
        flipped[0] ^= 1;
        expect(await openVaultWithRecoveryKey(flipped, validVault(account), account.userId, salt(account)), account.name).toBeNull();
      }
    });

    it('does not open with a recovery key that was replaced', async () => {
      const replaced = vectors.vault.accounts.filter((account) => account.replacedRecoveryKeyText);
      expect(replaced.length).toBeGreaterThanOrEqual(2);
      for (const account of replaced) {
        const old = parseRecoveryKey(account.replacedRecoveryKeyText as string);
        if (!old) throw new Error(`${account.name}: the replaced recovery key did not parse`);
        expect(await openVaultWithRecoveryKey(old, validVault(account), account.userId, salt(account)), account.name).toBeNull();
      }
    });

    it('keeps the recovery wrap through a passphrase change, and retires the legacy key check', async () => {
      const before = vectors.vault.accounts.find((account) => account.name === 'recovery-key-replaced');
      const after = vectors.vault.accounts.find((account) => account.name === 'rewrapped');
      if (!before || !after) throw new Error('the re-wrap vectors are missing');
      expect(validVault(after).recoveryWrap).toEqual(validVault(before).recoveryWrap);
      expect(validVault(after).wrapVersion).toBe(validVault(before).wrapVersion + 1);
      expect(validVault(after).keyCheckVersion).toBe(validVault(before).keyCheckVersion + 1);
      expect(validVault(after).kekSalt).not.toBe(validVault(before).kekSalt);
      expect(validVault(after).kekSalt).not.toBe(after.metadata.encryption_salt);
      expect(after.metadata.encryption_salt).toBe(before.metadata.encryption_salt);
      expect(after.metadata.some_future_field).toEqual(before.metadata.some_future_field);

      // The legacy key check now belongs to a key nobody holds: K does not verify it.
      const keys = await importMasterKey(unhex(after.masterKeyHex), salt(after));
      const legacy = [after.metadata.encryption_key_check as string, after.metadata.encryption_key_check_iv as string] as const;
      expect(after.metadata.encryption_key_check_version).toBe(2);
      expect(legacy[0]).not.toBe(before.metadata.encryption_key_check);
      expect(await verifyKeyCheck(keys.encryptionKey, legacy[0], legacy[1], after.userId, 2)).toBe(false);
      expect(
        await verifyKeyCheck(
          keys.encryptionKey,
          before.metadata.encryption_key_check as string,
          before.metadata.encryption_key_check_iv as string,
          before.userId,
          2
        )
      ).toBe(true);
    });

    it('sets up a new account whose K is random, not derived from the passphrase', async () => {
      const account = vectors.vault.accounts.find((entry) => entry.name === 'new-account');
      if (!account) throw new Error('the new-account vector is missing');
      const derived = await deriveKeys(account.passphrase, salt(account));
      expect(hex(copyMasterKey(derived))).not.toBe(account.masterKeyHex);
      const legacy = [account.metadata.encryption_key_check as string, account.metadata.encryption_key_check_iv as string] as const;
      const keys = await importMasterKey(unhex(account.masterKeyHex), salt(account));
      expect(await verifyKeyCheck(derived.encryptionKey, legacy[0], legacy[1], account.userId, 2)).toBe(false);
      expect(await verifyKeyCheck(keys.encryptionKey, legacy[0], legacy[1], account.userId, 2)).toBe(false);
      expect(validVault(account).kekSalt).not.toBe(account.metadata.encryption_salt);
      expect(account.metadata.encryption_version).toBe(1);
    });
  });

  describe('recovery key text', () => {
    it('formats the same bytes to the same text', () => {
      for (const vector of vectors.vault.recoveryKeyText.format) {
        expect(formatRecoveryKey(unhex(vector.bytesHex)), vector.name).toBe(vector.text);
        const parsed = parseRecoveryKey(vector.text);
        expect(parsed && hex(parsed), vector.name).toBe(vector.bytesHex);
      }
    });

    it('accepts and refuses the same typed keys', () => {
      for (const vector of vectors.vault.recoveryKeyText.parse) {
        const parsed = parseRecoveryKey(vector.input);
        expect(parsed ? hex(parsed) : null, vector.name).toBe(vector.bytesHex);
      }
      const parse = vectors.vault.recoveryKeyText.parse;
      expect(parse.some((vector) => vector.bytesHex === null)).toBe(true);
      expect(parse.some((vector) => vector.bytesHex !== null)).toBe(true);
    });
  });

  describe('passphrase policy', () => {
    it('counts, scores and refuses the same passphrases', () => {
      expect(vectors.vault.passphrasePolicy.minimumLength).toBe(MIN_PASSPHRASE_LENGTH);
      for (const vector of vectors.vault.passphrasePolicy.cases) {
        expect(vector.passphrase.length, vector.name).toBe(vector.utf16Length);
        expect(evaluatePassphraseStrength(vector.passphrase), vector.name).toEqual(vector.strength);
        expect(validatePassphrasePolicy(vector.passphrase), vector.name).toBe(vector.error);
      }
      const cases = vectors.vault.passphrasePolicy.cases;
      expect(cases.some((vector) => vector.error === null)).toBe(true);
      expect(new Set(cases.map((vector) => vector.error)).size).toBeGreaterThanOrEqual(3);
    });
  });

  describe('stored vault metadata', () => {
    it('classifies every stored vault the way Swift did', () => {
      for (const vector of vectors.vault.metadataClasses.vault) {
        const read = readVaultMetadata(vector.present ? vector.raw : undefined);
        expect(read.status, vector.name).toBe(vector.status);
        if (read.status !== 'valid') continue;
        expect(read.vault.wrapVersion, vector.name).toBe(vector.wrapVersion);
        expect(read.vault.keyCheckVersion, vector.name).toBe(vector.keyCheckVersion);
        expect(read.vault.recoveryWrap !== undefined, vector.name).toBe(vector.hasRecoveryWrap);
      }
      const statuses = new Set(vectors.vault.metadataClasses.vault.map((vector) => vector.status));
      expect([...statuses].sort()).toEqual(['absent', 'malformed', 'unsupported', 'valid']);
    });

    it('classifies every stored recovery wrap the way Swift did', () => {
      for (const vector of vectors.vault.metadataClasses.recoveryWrap) {
        expect(readRecoveryWrap(vector.present ? vector.raw : undefined).status, vector.name).toBe(vector.status);
      }
      const statuses = new Set(vectors.vault.metadataClasses.recoveryWrap.map((vector) => vector.status));
      expect([...statuses].sort()).toEqual(['absent', 'malformed', 'unsupported', 'valid']);
    });
  });

  describe('letters', () => {
    const sealed = (letter: SwiftVectors['letters']['letters'][number]) => ({
      ciphertext: letter.encryptedPayload,
      iv: letter.iv,
      version: letter.encryptionVersion,
    });

    it('decrypts every Swift letter to the same payload', async () => {
      for (const letter of vectors.letters.letters) {
        const payload = await decryptSharePayload(letter.token, unhex(letter.keyHex), sealed(letter));
        expect(payload, letter.name).toEqual({
          version: 1,
          title: letter.title,
          content: letter.content,
          tags: letter.tags,
          sharedAt: letter.sharedAt,
        });
      }
    });

    it('sealed exactly the bytes JSON.stringify writes for the payload', async () => {
      for (const letter of vectors.letters.letters) {
        const key = await importAesKey(unhex(letter.keyHex));
        const plaintext = await crypto.subtle.decrypt(
          { name: 'AES-GCM', iv: fromBase64(letter.iv), additionalData: new TextEncoder().encode(`share:${letter.token}:v1`) },
          key,
          fromBase64(letter.encryptedPayload)
        );
        const expected = JSON.stringify({
          version: 1,
          title: letter.title,
          content: letter.content,
          tags: letter.tags.map((tag) => ({ name: tag.name, color: tag.color })),
          sharedAt: letter.sharedAt,
        });
        expect(hex(new Uint8Array(plaintext)), letter.name).toBe(utf8Hex(expected));
      }
    });

    it('opens each Swift link to the same token and key', () => {
      for (const letter of vectors.letters.letters) {
        expect(letter.token).toMatch(/^[A-Za-z0-9_-]{22}$/);
        expect(hex(fromBase64Url(letter.keyFragment))).toBe(letter.keyHex);
        for (const link of [letter.linkWithSlug, letter.linkWithoutSlug]) {
          expect(link.startsWith(`${vectors.letters.origin}/s/${letter.token}`), link).toBe(true);
          const url = new URL(link);
          const parsed = parseShareRoute(url.pathname, url.hash);
          expect(parsed?.token, link).toBe(letter.token);
          expect(hex(parsed?.shareKey ?? new Uint8Array()), link).toBe(letter.keyHex);
        }
      }
    });

    it('does not decrypt a Swift letter under another token or another key', async () => {
      const [first, second] = vectors.letters.letters;
      await expect(decryptSharePayload(second.token, unhex(first.keyHex), sealed(first))).rejects.toThrow();
      const offByOne = unhex(first.keyHex);
      offByOne[0] ^= 1;
      await expect(decryptSharePayload(first.token, offByOne, sealed(first))).rejects.toThrow();
    });
  });

  describe('encrypted backups', () => {
    it('opens every Swift backup to the same payload', async () => {
      for (const file of vectors.backups.files) {
        expect(utf8Hex(file.passphrase), file.name).toBe(file.passphraseUtf8Hex);
        const payload = await openEncryptedBackup(file.fileText, file.passphrase);
        expect(utf8Hex(payload), file.name).toBe(file.payloadUtf8Hex);
        expect(JSON.parse(payload).version, file.name).toBe(2);
      }
    });

    it('reads each Swift file as the envelope the web writes, in the same layout', () => {
      for (const file of vectors.backups.files) {
        const envelope = parseBackupEnvelope(file.fileText);
        expect(envelope.format).toBe('yidhan-backup');
        expect(envelope.formatVersion).toBe(1);
        expect(envelope.kdf).toMatchObject({ name: 'argon2id', iterations: 3, memorySize: 65536, parallelism: 1 });
        expect(JSON.stringify(JSON.parse(file.fileText), null, 2), file.name).toBe(file.fileText);
      }
    });

    it('does not open a Swift backup with a wrong passphrase', async () => {
      const [file] = vectors.backups.files;
      await expect(openEncryptedBackup(file.fileText, `${file.passphrase} wrong`)).rejects.toBeInstanceOf(BackupPassphraseError);
    });
  });
});
