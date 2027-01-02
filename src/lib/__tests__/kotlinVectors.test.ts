/**
 * Golden vectors from the Android crypto core, read with the web code.
 *
 * `tests/contract-fixtures/kotlin-vectors.json` is written by the Kotlin tests
 * (`KotlinVectorTest.kt` in `android/core`). Every entry must open, verify or re-derive
 * with `src/lib/`, so a note or key the Android app writes is one the web can read. The
 * other direction is `scripts/crypto-vectors.mjs` and the Kotlin `ContractVectorTest`.
 *
 * The vault part holds whole accounts the Kotlin procedures built: migrated, given a recovery
 * key, given a second one, re-wrapped under a new passphrase, upgraded from a v1 key check, and
 * set up new. Each must unlock here exactly as a web-built account does.
 *
 * Real Web Crypto and real Argon2id. Every secret in the file is fake.
 */

import { describe, it, expect, beforeAll, vi } from 'vitest';
import { webcrypto } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { resolve } from 'node:path';

beforeAll(() => {
  if (!globalThis.crypto?.subtle) {
    Object.defineProperty(globalThis, 'crypto', { value: webcrypto, writable: true, configurable: true });
  }
});

import { computeContentHash, decryptNote, decryptSharePayload, deriveKeys, fromBase64, importAesKey, toBase64, verifyKeyCheck } from '../encryption';
import { copyMasterKey, deriveKekBytes, importKek, importMasterKey, unlockVault, unwrapMasterKey } from '../vaultKey';
import { parseKeyCheckVersion, readRecoveryWrap, readVaultMetadata, selectKeyCheck } from '../vaultMetadata';
import { openVaultWithRecoveryKey } from '../recoveryKey';
import { formatRecoveryKey, parseRecoveryKey } from '../recoveryKeyFormat';
import { passphraseUnlock } from '../../services/vaultUnlock';
import { evaluatePassphraseStrength, validatePassphrasePolicy, MIN_PASSPHRASE_LENGTH } from '../../utils/passphrasePolicy';
import { validateNoteTitle } from '../../utils/validation';
import { parseShareRoute } from '../../utils/shareRoute';
import { BackupPassphraseError, openEncryptedBackup } from '../../utils/encryptedBackup';

// `passphraseUnlock` writes when it upgrades a v1 key check. Watched, so a write shows.
const supabaseAuth = vi.hoisted(() => ({
  getUser: vi.fn(async () => ({ data: { user: null }, error: null })),
  updateUser: vi.fn(async () => ({ data: { user: null }, error: null })),
}));
vi.mock('../supabase', () => ({ supabase: { auth: supabaseAuth } }));

interface VaultAccount {
  name: string;
  userId: string;
  passphrase: string;
  oldPassphrase?: string;
  masterKeyHex: string;
  recoveryKeyText?: string;
  replacedRecoveryKeyText?: string;
  metadata: Record<string, unknown>;
  expect: { path: 'VAULT' | 'LEGACY' | 'LEGACY_FALLBACK'; hasMigration: boolean; offerRecoveryKey: boolean };
}

interface StoredClass {
  name: string;
  present: boolean;
  raw?: unknown;
  status: string;
}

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
  vault: {
    accounts: VaultAccount[];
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
    metadataClasses: { vault: StoredClass[]; recoveryWrap: StoredClass[] };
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
      encryptedPayload: string;
      iv: string;
      encryptionVersion: number;
      linkWithSlug: string;
      linkWithoutSlug: string;
    }>;
  };
  backups: { files: Array<{ name: string; passphrase: string; passphraseUtf8Hex: string; payloadUtf8Hex: string; fileText: string }> };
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
    expect(vectors.vault.accounts.map((account) => account.name)).toEqual([
      'migrated',
      'with-recovery-key',
      'recovery-key-replaced',
      'rewrapped',
      'legacy-key-check-upgraded',
      'new-account',
      'new-account-without-recovery-key',
    ]);
    expect(vectors.vault.recoveryKeyText.format.length).toBeGreaterThanOrEqual(7);
    expect(vectors.vault.recoveryKeyText.parse.length).toBeGreaterThanOrEqual(48);
    expect(vectors.vault.passphrasePolicy.cases.length).toBeGreaterThanOrEqual(74);
    expect(vectors.vault.metadataClasses.vault.length).toBeGreaterThanOrEqual(83);
    expect(vectors.vault.metadataClasses.recoveryWrap.length).toBeGreaterThanOrEqual(33);
    expect(vectors.letters.letters.length).toBeGreaterThanOrEqual(4);
    expect(vectors.backups.files.length).toBeGreaterThanOrEqual(2);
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

  describe('vault accounts the Kotlin procedures built', () => {
    const { accounts } = vectors.vault;
    const salt = (account: VaultAccount) => fromBase64(account.metadata.encryption_salt as string);
    const unlock = (account: VaultAccount, passphrase = account.passphrase, userId = account.userId) =>
      passphraseUnlock({ passphrase, salt: salt(account), userId, metadata: account.metadata });
    const validVault = (account: VaultAccount) => {
      const read = readVaultMetadata(account.metadata.vault);
      if (read.status !== 'valid') throw new Error(`${account.name} has no valid vault`);
      return read.vault;
    };
    const named = (name: string) => {
      const account = accounts.find((entry) => entry.name === name);
      if (!account) throw new Error(`no account named ${name}`);
      return account;
    };

    it('unlock with their passphrase, to the same K, and write nothing', async () => {
      supabaseAuth.updateUser.mockClear();
      for (const account of accounts) {
        const result = await unlock(account);
        if (!result) throw new Error(`${account.name} did not unlock`);
        expect(hex(copyMasterKey(result.keys)), account.name).toBe(account.masterKeyHex);
        expect(result.migration !== null, account.name).toBe(account.expect.hasMigration);
        expect(result.offerRecoveryKey, account.name).toBe(account.expect.offerRecoveryKey);

        // What a restore path does: the stored key check verifies under K.
        const check = selectKeyCheck(account.metadata);
        expect(check.source, account.name).toBe(account.expect.path === 'VAULT' ? 'vault' : 'legacy');
        expect(
          await verifyKeyCheck(result.keys.encryptionKey, check.keyCheck as string, check.keyCheckIv as string, account.userId, 2),
          account.name
        ).toBe(true);
      }
      // The web upgrades a v1 legacy key check by writing. No write means the check Kotlin
      // upgraded was read as v2.
      expect(supabaseAuth.updateUser).not.toHaveBeenCalled();
    }, DERIVATION_TIMEOUT);

    it('open through the vault, not the legacy fallback', async () => {
      const withVault = accounts.filter((account) => account.expect.path === 'VAULT');
      expect(withVault).toHaveLength(6);
      for (const account of withVault) {
        const keys = await unlockVault(account.passphrase, validVault(account), account.userId, salt(account));
        expect(keys && hex(copyMasterKey(keys)), account.name).toBe(account.masterKeyHex);
        expect(new Date(validVault(account).migratedAt).toISOString()).toBe(validVault(account).migratedAt);
      }
    }, DERIVATION_TIMEOUT);

    it('do not open with the old passphrase or for another user', async () => {
      expect(await unlock(named('rewrapped'), named('rewrapped').oldPassphrase)).toBeNull();
      expect(await unlock(named('migrated'), named('migrated').passphrase, OTHER_ID)).toBeNull();
      expect(await unlock(named('new-account'), `${named('new-account').passphrase} `)).toBeNull();
    }, DERIVATION_TIMEOUT);

    it('open with the recovery key Kotlin showed, and not with one it replaced', async () => {
      const open = (account: VaultAccount, text: string, userId = account.userId) => {
        const key = parseRecoveryKey(text);
        if (!key) throw new Error(`${account.name}: the recovery key did not parse`);
        return openVaultWithRecoveryKey(key, validVault(account), userId, salt(account));
      };
      const withKey = accounts.filter((account) => account.recoveryKeyText);
      expect(withKey).toHaveLength(4);
      for (const account of withKey) {
        const text = account.recoveryKeyText as string;
        const keys = await open(account, text);
        expect(keys && hex(copyMasterKey(keys)), account.name).toBe(account.masterKeyHex);
        expect(await open(account, text, OTHER_ID), account.name).toBeNull();
        if (account.replacedRecoveryKeyText) {
          expect(await open(account, account.replacedRecoveryKeyText), account.name).toBeNull();
        }
      }
    });

    it('keep the recovery wrap and every other field through a passphrase change', () => {
      const before = named('recovery-key-replaced');
      const after = named('rewrapped');
      expect(validVault(before).recoveryWrap?.recoveryVersion).toBe(2);
      expect(validVault(after).recoveryWrap).toEqual(validVault(before).recoveryWrap);
      expect(validVault(after).wrapVersion).toBe(validVault(before).wrapVersion + 1);
      expect(validVault(after).keyCheckVersion).toBe(validVault(before).keyCheckVersion + 1);
      expect(after.metadata.encryption_salt).toBe(before.metadata.encryption_salt);
      expect(after.metadata.some_future_field).toEqual({ kept: true });
    });

    it('hold a legacy key check that K does not open, once retired', async () => {
      for (const account of [named('rewrapped'), named('new-account')]) {
        const keys = await importMasterKey(unhex(account.masterKeyHex), salt(account));
        const { encryption_key_check: check, encryption_key_check_iv: iv, encryption_key_check_version: version } = account.metadata;
        expect(version).toBe(2);
        expect(await verifyKeyCheck(keys.encryptionKey, check as string, iv as string, account.userId, 2), account.name).toBe(false);
      }
    });
  });

  it('formats and parses recovery keys the way Kotlin does', () => {
    for (const vector of vectors.vault.recoveryKeyText.format) {
      expect(formatRecoveryKey(unhex(vector.bytesHex)), vector.name).toBe(vector.text);
    }
    for (const vector of vectors.vault.recoveryKeyText.parse) {
      const parsed = parseRecoveryKey(vector.input);
      expect(parsed ? hex(parsed) : null, vector.name).toBe(vector.bytesHex);
    }
  });

  it('counts, scores and refuses the same passphrases', () => {
    expect(vectors.vault.passphrasePolicy.minimumLength).toBe(MIN_PASSPHRASE_LENGTH);
    for (const vector of vectors.vault.passphrasePolicy.cases) {
      expect(vector.passphrase.length, vector.name).toBe(vector.utf16Length);
      expect(evaluatePassphraseStrength(vector.passphrase), vector.name).toEqual(vector.strength);
      expect(validatePassphrasePolicy(vector.passphrase), vector.name).toBe(vector.error);
    }
  });

  it('classifies stored vaults and recovery wraps the way Kotlin does', () => {
    const { vault, recoveryWrap } = vectors.vault.metadataClasses;
    for (const vector of vault) {
      expect(readVaultMetadata(vector.present ? vector.raw : undefined).status, vector.name).toBe(vector.status);
    }
    for (const vector of recoveryWrap) {
      expect(readRecoveryWrap(vector.present ? vector.raw : undefined).status, vector.name).toBe(vector.status);
    }
    for (const classes of [vault, recoveryWrap]) {
      expect(new Set(classes.map((vector) => vector.status))).toEqual(new Set(['absent', 'malformed', 'unsupported', 'valid']));
    }
  });

  it('opens every letter from its link, over the bytes JSON.stringify writes', async () => {
    const { origin, letters } = vectors.letters;
    for (const letter of letters) {
      const { title, content, tags, sharedAt } = letter;
      const payload = { version: 1, title, content, tags: tags.map(({ name, color }) => ({ name, color })), sharedAt };
      const sealed = { ciphertext: letter.encryptedPayload, iv: letter.iv, version: letter.encryptionVersion };
      for (const link of [letter.linkWithSlug, letter.linkWithoutSlug]) {
        expect(link.startsWith(`${origin}/s/${letter.token}`), link).toBe(true);
        const url = new URL(link);
        const parsed = parseShareRoute(url.pathname, url.hash);
        expect(parsed?.token, link).toBe(letter.token);
        expect(hex(parsed?.shareKey ?? new Uint8Array()), link).toBe(letter.keyHex);
        expect(await decryptSharePayload(letter.token, unhex(letter.keyHex), sealed), letter.name).toEqual(payload);
      }
      const plaintext = await crypto.subtle.decrypt(
        { name: 'AES-GCM', iv: fromBase64(letter.iv), additionalData: new TextEncoder().encode(`share:${letter.token}:v1`) },
        await importAesKey(unhex(letter.keyHex)),
        fromBase64(letter.encryptedPayload)
      );
      expect(hex(new Uint8Array(plaintext)), letter.name).toBe(utf8Hex(JSON.stringify(payload)));
      expect(new Date(sharedAt).toISOString()).toBe(sharedAt);
    }
    const [first, second] = letters;
    const sealed = { ciphertext: first.encryptedPayload, iv: first.iv, version: first.encryptionVersion };
    await expect(decryptSharePayload(second.token, unhex(first.keyHex), sealed)).rejects.toThrow();
    await expect(decryptSharePayload(first.token, unhex(second.keyHex), sealed)).rejects.toThrow();
  });

  it('opens every backup, in the layout the web writes, and not with another passphrase', async () => {
    for (const file of vectors.backups.files) {
      expect(utf8Hex(file.passphrase), file.name).toBe(file.passphraseUtf8Hex);
      const payload = await openEncryptedBackup(file.fileText, file.passphrase);
      expect(utf8Hex(payload), file.name).toBe(file.payloadUtf8Hex);
      expect(JSON.stringify(JSON.parse(file.fileText), null, 2), file.name).toBe(file.fileText);
    }
    const [file] = vectors.backups.files;
    await expect(openEncryptedBackup(file.fileText, `${file.passphrase} `)).rejects.toBeInstanceOf(BackupPassphraseError);
  }, DERIVATION_TIMEOUT);
});
