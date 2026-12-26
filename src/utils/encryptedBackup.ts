/**
 * The `.yidhan` encrypted backup (item 38).
 *
 * A full account export — notes, tags, pinned state, original timestamps — sealed
 * under a key derived from a **backup passphrase the reader chooses**, not under the
 * vault key.
 *
 * That separation is deliberate and it is the whole design. A backup encrypted under
 * the vault key would stop opening the moment the vault key changed: a compromise
 * rotation (item 103) would turn every old backup into noise, which is the opposite of
 * what a backup is for. Nothing in this file references the vault key, the wrap
 * version or the key-check, and nothing should be added that does — see
 * `docs/plans/2026-09-07-key-migration-and-rotation-design.md` §4.3.
 */

import { deriveArgon2id } from '../lib/argon2';
import { toBase64, fromBase64 } from '../lib/encryption';
import { BACKUP_FILE_EXTENSION, MAX_IMPORT_FILE_SIZE } from './fileLimits';

export const BACKUP_FORMAT = 'yidhan-backup';
export const BACKUP_FORMAT_VERSION = 1;

/** Same cost as the vault's KDF. A backup is offline-attackable, so it gets the same. */
const BACKUP_ARGON2_PARAMS = {
  parallelism: 1,
  iterations: 3,
  memorySize: 65536, // 64 MB
  hashLength: 32, // one AES-256 key; no HMAC half is needed here
} as const;

/**
 * Bounds on the KDF parameters a backup file names. The file is untrusted: without
 * these, a crafted file could ask for gigabytes or millions of passes, which kills
 * the worker or, on the main-thread fallback, hangs or crashes the tab.
 *
 * Every backup the app has written used `BACKUP_ARGON2_PARAMS` above (p=1, t=3,
 * m=64 MB); git history shows no other values. Each range holds that value with room
 * for a future cost change, and no more. Raise a bound in the same change that writes
 * a value outside it, or files that change writes will not open.
 */
const KDF_PARAM_BOUNDS = {
  // KiB. Floor 8 MB: well under the 64 MB ever written, and above Argon2's own
  // minimum of 8 KiB per lane. Ceiling 128 MB: 2x the written value.
  memorySize: { min: 8 * 1024, max: 128 * 1024 },
  // Floor 1: the Argon2 minimum. Ceiling 4: one pass above the 3 ever written.
  //
  // Together the two ceilings cap the worst case. Measured with hash-wasm in Node
  // (median of 5): 64 MB x 3 = 401 ms, 128 MB x 4 = 1,203 ms, about 3x a normal
  // open. Review measured 256 MB x 8 at about 23 s. The ceiling matters because a
  // worker that fails the allocation retries the same derivation on the main thread
  // (src/lib/argon2.ts), which freezes the tab for as long as it runs.
  iterations: { min: 1, max: 4 },
  // Outside 1 to 4 the file is damaged. 2 to 4 is refused too, with a reason of its own:
  // see SUPPORTED_PARALLELISM.
  parallelism: { min: 1, max: 4 },
} as const;

/**
 * The one lane count that opens. No app has written another, and the phones' Argon2id
 * runs one lane only. The rule is in docs/reference/client-contract.md, "Encrypted backups".
 */
const SUPPORTED_PARALLELISM = 1;

/** The salt is always 16 bytes; a file with any other length is rejected outright. */
const SALT_LENGTH_BYTES = 16;
const IV_LENGTH_BYTES = 12;
/** AES-GCM appends a 16-byte tag; anything shorter cannot be a sealed payload. */
const GCM_TAG_LENGTH_BYTES = 16;

/** Guard against a hostile file asking for gigabytes of allocation. */
const MAX_BACKUP_FILE_SIZE = 50 * 1024 * 1024;

/**
 * The largest payload whose sealed file the import screen still takes. Base64 turns 3
 * bytes into 4, and 1 KiB covers the rest of the envelope.
 */
export const MAX_BACKUP_PAYLOAD_SIZE =
  Math.floor((MAX_IMPORT_FILE_SIZE - 1024) / 4) * 3 - GCM_TAG_LENGTH_BYTES;

const textEncoder = new TextEncoder();
/** Throws on bytes that are not UTF-8, as the phones do. Drops a byte order mark. */
const utf8Decoder = new TextDecoder('utf-8', { fatal: true });

export interface EncryptedBackupEnvelope {
  format: typeof BACKUP_FORMAT;
  formatVersion: number;
  createdAt: string;
  kdf: {
    name: 'argon2id';
    salt: string;
    iterations: number;
    memorySize: number;
    parallelism: number;
  };
  cipher: {
    name: 'AES-256-GCM';
    iv: string;
  };
  ciphertext: string;
}

/** The file is not a Yidhan backup, or it is damaged or incomplete. */
export class BackupFormatError extends Error {
  constructor(message: string) {
    super(message);
    this.name = 'BackupFormatError';
  }
}

/** The file is a well-formed backup; this passphrase does not open it. */
export class BackupPassphraseError extends Error {
  constructor(message = 'That passphrase did not open this backup.') {
    super(message);
    this.name = 'BackupPassphraseError';
  }
}

async function deriveBackupKey(passphrase: string, salt: Uint8Array): Promise<CryptoKey> {
  const keyBytes = await deriveArgon2id({
    password: passphrase,
    salt,
    parallelism: BACKUP_ARGON2_PARAMS.parallelism,
    iterations: BACKUP_ARGON2_PARAMS.iterations,
    memorySize: BACKUP_ARGON2_PARAMS.memorySize,
    hashLength: BACKUP_ARGON2_PARAMS.hashLength,
  });

  try {
    return await crypto.subtle.importKey('raw', keyBytes as BufferSource, { name: 'AES-GCM' }, false, [
      'encrypt',
      'decrypt',
    ]);
  } finally {
    keyBytes.fill(0);
  }
}

/**
 * Bind the ciphertext to the header describing it, so an envelope cannot be relabelled
 * — a v1 blob presented as a future v2, or one file's salt swapped onto another's
 * ciphertext.
 */
function buildAad(formatVersion: number, saltBase64: string): Uint8Array {
  return textEncoder.encode(`${BACKUP_FORMAT}:${formatVersion}:${saltBase64}`);
}

/** Seal a JSON payload into a `.yidhan` file body. */
export async function createEncryptedBackup(
  payloadJson: string,
  passphrase: string
): Promise<string> {
  if (!passphrase) {
    throw new BackupFormatError('A backup passphrase is required.');
  }

  const salt = crypto.getRandomValues(new Uint8Array(SALT_LENGTH_BYTES));
  const iv = crypto.getRandomValues(new Uint8Array(IV_LENGTH_BYTES));
  const saltBase64 = toBase64(salt);

  const key = await deriveBackupKey(passphrase, salt);
  const ciphertext = await crypto.subtle.encrypt(
    {
      name: 'AES-GCM',
      iv: iv as BufferSource,
      additionalData: buildAad(BACKUP_FORMAT_VERSION, saltBase64) as BufferSource,
    },
    key,
    textEncoder.encode(payloadJson)
  );

  const envelope: EncryptedBackupEnvelope = {
    format: BACKUP_FORMAT,
    formatVersion: BACKUP_FORMAT_VERSION,
    createdAt: new Date().toISOString(),
    kdf: {
      name: 'argon2id',
      salt: saltBase64,
      iterations: BACKUP_ARGON2_PARAMS.iterations,
      memorySize: BACKUP_ARGON2_PARAMS.memorySize,
      parallelism: BACKUP_ARGON2_PARAMS.parallelism,
    },
    cipher: { name: 'AES-256-GCM', iv: toBase64(iv) },
    ciphertext: toBase64(new Uint8Array(ciphertext)),
  };

  return JSON.stringify(envelope, null, 2);
}

const DAMAGED = 'This backup file looks incomplete or damaged.';
const NOTHING_RESTORED = 'Nothing was restored.';

function decodeUtf8(bytes: ArrayBuffer): string {
  try {
    return utf8Decoder.decode(bytes);
  } catch {
    throw new BackupFormatError(`${DAMAGED} ${NOTHING_RESTORED}`);
  }
}

/**
 * The text of a `.yidhan` file. Every app writes UTF-8, so anything else is refused.
 * `FileReader.readAsText` would take UTF-16 and replace bad bytes without a word.
 */
export function readBackupFile(file: File): Promise<string> {
  return new Promise<ArrayBuffer>((resolve, reject) => {
    const reader = new FileReader();
    reader.onload = () => resolve(reader.result as ArrayBuffer);
    reader.onerror = () => reject(reader.error);
    reader.readAsArrayBuffer(file);
  }).then(decodeUtf8);
}

function decodeOrThrow(value: unknown, field: string): Uint8Array {
  if (typeof value !== 'string' || value.length === 0) {
    throw new BackupFormatError(DAMAGED);
  }
  try {
    return fromBase64(value);
  } catch {
    throw new BackupFormatError(`${DAMAGED} (${field} could not be read)`);
  }
}

/**
 * Read a `.yidhan` file body and check its shape before touching any crypto.
 *
 * A truncated file fails here rather than at decryption, which is what lets the two
 * failures carry different messages: "this file is damaged" and "that passphrase did
 * not open it" are different problems and a reader can only act on one of them.
 */
export function parseBackupEnvelope(fileText: string): EncryptedBackupEnvelope {
  return readBackupEnvelope(fileText).envelope;
}

/** The checked envelope and the bytes decoded while checking it, so none is decoded twice. */
interface ReadEnvelope {
  envelope: EncryptedBackupEnvelope;
  salt: Uint8Array;
  iv: Uint8Array;
  ciphertext: Uint8Array;
}

function readBackupEnvelope(fileText: string): ReadEnvelope {
  if (fileText.length > MAX_BACKUP_FILE_SIZE) {
    throw new BackupFormatError('This backup file is too large to open.');
  }

  let parsed: unknown;
  try {
    parsed = JSON.parse(fileText);
  } catch {
    // A file cut off partway through is not valid JSON, so this is where truncation
    // usually lands.
    throw new BackupFormatError(DAMAGED);
  }

  if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) {
    throw new BackupFormatError('This does not look like a Yidhan backup.');
  }

  const envelope = parsed as Partial<EncryptedBackupEnvelope>;

  if (envelope.format !== BACKUP_FORMAT) {
    throw new BackupFormatError('This does not look like a Yidhan backup.');
  }

  // Version 1 is the first. Zero, negatives, fractions and -1e309 (valid JSON that
  // parses to -Infinity) are damage, not an older format.
  if (
    typeof envelope.formatVersion !== 'number' ||
    !Number.isSafeInteger(envelope.formatVersion) ||
    envelope.formatVersion < 1
  ) {
    throw new BackupFormatError(DAMAGED);
  }

  if (envelope.formatVersion > BACKUP_FORMAT_VERSION) {
    throw new BackupFormatError(
      'This backup was made by a newer version of Yidhan. Update the app, then try again.'
    );
  }

  if (!envelope.kdf || envelope.kdf.name !== 'argon2id') {
    throw new BackupFormatError(`${DAMAGED} (unknown key derivation)`);
  }

  if (!envelope.cipher || envelope.cipher.name !== 'AES-256-GCM') {
    throw new BackupFormatError(`${DAMAGED} (unknown cipher)`);
  }

  const salt = decodeOrThrow(envelope.kdf.salt, 'salt');
  if (salt.length !== SALT_LENGTH_BYTES) {
    throw new BackupFormatError(`${DAMAGED} (salt is the wrong length)`);
  }

  const iv = decodeOrThrow(envelope.cipher.iv, 'iv');
  if (iv.length !== IV_LENGTH_BYTES) {
    throw new BackupFormatError(`${DAMAGED} (nonce is the wrong length)`);
  }

  const ciphertext = decodeOrThrow(envelope.ciphertext, 'contents');
  if (ciphertext.length <= GCM_TAG_LENGTH_BYTES) {
    throw new BackupFormatError(`${DAMAGED} (its contents are missing)`);
  }

  // Fail closed: a value outside its bounds rejects the file. There is no fallback to
  // the default parameters, which would derive the wrong key and only look like a
  // wrong passphrase.
  for (const field of ['iterations', 'memorySize', 'parallelism'] as const) {
    const value: unknown = envelope.kdf[field];
    if (typeof value !== 'number' || !Number.isFinite(value)) {
      throw new BackupFormatError(`${DAMAGED} (${field} is not a number)`);
    }
    const { min, max } = KDF_PARAM_BOUNDS[field];
    if (!Number.isSafeInteger(value) || value < min || value > max) {
      throw new BackupFormatError(`${DAMAGED} (${field} is out of range)`);
    }
  }

  if (envelope.kdf.parallelism !== SUPPORTED_PARALLELISM) {
    throw new BackupFormatError(
      `This backup was made with settings this app cannot open. ${NOTHING_RESTORED}`
    );
  }

  return { envelope: envelope as EncryptedBackupEnvelope, salt, iv, ciphertext };
}

/**
 * Open a `.yidhan` file body and return the JSON payload inside.
 *
 * Throws `BackupFormatError` when the file is not a backup or is damaged, and
 * `BackupPassphraseError` when it is a backup this passphrase does not open.
 */
export async function openEncryptedBackup(
  fileText: string,
  passphrase: string
): Promise<string> {
  const { envelope, salt, iv, ciphertext } = readBackupEnvelope(fileText);

  // Read the parameters from the file rather than from the constants above, so a
  // backup made under different costs still opens after they are changed.
  const keyBytes = await deriveArgon2id({
    password: passphrase,
    salt,
    parallelism: envelope.kdf.parallelism,
    iterations: envelope.kdf.iterations,
    memorySize: envelope.kdf.memorySize,
    hashLength: BACKUP_ARGON2_PARAMS.hashLength,
  });
  let key: CryptoKey;
  try {
    key = await crypto.subtle.importKey('raw', keyBytes as BufferSource, { name: 'AES-GCM' }, false, ['decrypt']);
  } finally {
    keyBytes.fill(0);
  }

  let plaintext: ArrayBuffer;
  try {
    plaintext = await crypto.subtle.decrypt(
      {
        name: 'AES-GCM',
        iv: iv as BufferSource,
        additionalData: buildAad(envelope.formatVersion, envelope.kdf.salt) as BufferSource,
      },
      key,
      ciphertext as BufferSource
    );
  } catch {
    // GCM does not distinguish a wrong key from tampering, and it does not need to:
    // the structural checks above have already ruled out a merely damaged file, so
    // what is left is a passphrase that does not open this backup.
    throw new BackupPassphraseError();
  }

  return decodeUtf8(plaintext);
}

/** `yidhan-backup-2026-09-07-142530.yidhan` */
export function buildBackupFilename(now: Date = new Date()): string {
  const date = now.toISOString().split('T')[0];
  const time = now.toTimeString().slice(0, 8).replace(/:/g, '');
  return `yidhan-backup-${date}-${time}${BACKUP_FILE_EXTENSION}`;
}
