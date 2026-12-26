import { readFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { describe, it, expect, vi, beforeAll, beforeEach } from 'vitest';
import { deriveArgon2id } from '../lib/argon2';
import { toBase64 } from '../lib/encryption';
import {
  BACKUP_FORMAT,
  BACKUP_FORMAT_VERSION,
  BackupFormatError,
  BackupPassphraseError,
  buildBackupFilename,
  createEncryptedBackup,
  openEncryptedBackup,
  MAX_BACKUP_PAYLOAD_SIZE,
  parseBackupEnvelope,
  readBackupFile,
  type EncryptedBackupEnvelope,
} from './encryptedBackup';
import { exportFullAccountData, parseImportedJSON } from './exportImport';
import { MAX_IMPORT_FILE_SIZE } from './fileLimits';
import type { Note, Tag } from '../types';

// The real KDF runs by default. The spy lets the bounds tests prove that a rejected
// file never reaches it.
vi.mock('../lib/argon2', async (importOriginal) => {
  const actual = await importOriginal<typeof import('../lib/argon2')>();
  return { ...actual, deriveArgon2id: vi.fn(actual.deriveArgon2id) };
});

const PASSPHRASE = 'a-long-enough-backup-passphrase';

/**
 * Argon2id at 64 MB is slow by design. These tests derive real keys rather than mocking
 * the KDF, because the thing being tested is that a real file opens.
 */
const KDF_TIMEOUT = 30_000;

const journal: Tag = {
  id: 'tag-journal',
  name: 'Journal',
  color: 'terracotta',
  createdAt: new Date('2026-01-01T00:00:00.000Z'),
};

const NOTES: Note[] = [
  {
    id: 'note-1',
    title: 'A pinned thought',
    content: '<p>Kept at the top.</p>',
    createdAt: new Date('2026-02-01T09:00:00.000Z'),
    updatedAt: new Date('2026-03-04T17:30:00.000Z'),
    tags: [journal],
    pinned: true,
  },
  {
    id: 'note-2',
    title: 'An ordinary one',
    content: '<p>Not pinned.</p>',
    createdAt: new Date('2026-02-02T09:00:00.000Z'),
    updatedAt: new Date('2026-02-02T09:00:00.000Z'),
    tags: [],
    pinned: false,
  },
];

function makePayload(): string {
  return exportFullAccountData(NOTES, [journal], [], {
    displayName: 'A Writer',
    email: 'writer@example.com',
  });
}

describe('createEncryptedBackup', () => {
  it('produces an envelope that names its own format and parameters', async () => {
    const file = await createEncryptedBackup(makePayload(), PASSPHRASE);
    const envelope = JSON.parse(file) as EncryptedBackupEnvelope;

    expect(envelope.format).toBe(BACKUP_FORMAT);
    expect(envelope.formatVersion).toBe(BACKUP_FORMAT_VERSION);
    expect(envelope.kdf.name).toBe('argon2id');
    expect(envelope.cipher.name).toBe('AES-256-GCM');
    expect(envelope.createdAt).toMatch(/^\d{4}-\d{2}-\d{2}T/);
  }, KDF_TIMEOUT);

  it('leaks nothing of the payload into the file', async () => {
    const file = await createEncryptedBackup(makePayload(), PASSPHRASE);

    expect(file).not.toContain('A pinned thought');
    expect(file).not.toContain('Kept at the top');
    expect(file).not.toContain('writer@example.com');
    expect(file).not.toContain('Journal');
  }, KDF_TIMEOUT);

  it('uses a fresh salt and nonce every time', async () => {
    const a = JSON.parse(await createEncryptedBackup('{}', PASSPHRASE)) as EncryptedBackupEnvelope;
    const b = JSON.parse(await createEncryptedBackup('{}', PASSPHRASE)) as EncryptedBackupEnvelope;

    expect(a.kdf.salt).not.toBe(b.kdf.salt);
    expect(a.cipher.iv).not.toBe(b.cipher.iv);
    expect(a.ciphertext).not.toBe(b.ciphertext);
  }, KDF_TIMEOUT);

  it('refuses to seal without a passphrase', async () => {
    await expect(createEncryptedBackup('{}', '')).rejects.toBeInstanceOf(BackupFormatError);
  });
});

describe('a backup restores what went into it', () => {
  it('round-trips notes, tags, pinned state and original timestamps', async () => {
    const file = await createEncryptedBackup(makePayload(), PASSPHRASE);
    const restored = parseImportedJSON(await openEncryptedBackup(file, PASSPHRASE));

    expect(restored.version).toBe(2);
    expect(restored.notes).toHaveLength(2);

    const pinned = restored.notes.find((n) => n.title === 'A pinned thought');
    expect(pinned?.pinned).toBe(true);
    expect(pinned?.tags).toEqual(['Journal']);
    // The chronology is the point of a backup: a restore that renames every note
    // "today" has lost something even though every word survived.
    expect(pinned?.createdAt).toBe('2026-02-01T09:00:00.000Z');
    expect(pinned?.updatedAt).toBe('2026-03-04T17:30:00.000Z');

    const ordinary = restored.notes.find((n) => n.title === 'An ordinary one');
    expect(ordinary?.pinned).toBe(false);
    expect(ordinary?.tags).toEqual([]);

    expect(restored.tags.map((t) => t.name)).toEqual(['Journal']);
  }, KDF_TIMEOUT);

  it('survives a payload with no notes at all', async () => {
    const empty = exportFullAccountData([], [], [], { displayName: null, email: 'a@b.c' });
    const file = await createEncryptedBackup(empty, PASSPHRASE);

    const restored = parseImportedJSON(await openEncryptedBackup(file, PASSPHRASE));
    expect(restored.notes).toEqual([]);
  }, KDF_TIMEOUT);
});

describe('a backup that will not open', () => {
  it('rejects the wrong passphrase as a passphrase problem', async () => {
    const file = await createEncryptedBackup(makePayload(), PASSPHRASE);

    await expect(openEncryptedBackup(file, 'not-the-passphrase')).rejects.toBeInstanceOf(
      BackupPassphraseError
    );
  }, KDF_TIMEOUT);

  it('rejects a truncated file as damaged, not as a wrong passphrase', async () => {
    const file = await createEncryptedBackup(makePayload(), PASSPHRASE);
    const truncated = file.slice(0, Math.floor(file.length / 2));

    // The two failures need different messages: only one of them is something the
    // reader can do anything about.
    await expect(openEncryptedBackup(truncated, PASSPHRASE)).rejects.toBeInstanceOf(
      BackupFormatError
    );
    await expect(openEncryptedBackup(truncated, PASSPHRASE)).rejects.toThrow(
      /incomplete or damaged/i
    );
  }, KDF_TIMEOUT);

  it('rejects a file that is not a backup at all', () => {
    expect(() => parseBackupEnvelope(JSON.stringify({ version: 1, notes: [] }))).toThrow(
      /does not look like a Yidhan backup/i
    );
  });

  it('rejects a file that is not JSON', () => {
    expect(() => parseBackupEnvelope('not json at all')).toThrow(/incomplete or damaged/i);
  });

  it('rejects an array', () => {
    expect(() => parseBackupEnvelope('[]')).toThrow(/does not look like a Yidhan backup/i);
  });

  it('says so when the backup is from a newer version', () => {
    const envelope = {
      format: BACKUP_FORMAT,
      formatVersion: BACKUP_FORMAT_VERSION + 1,
      createdAt: new Date().toISOString(),
      kdf: { name: 'argon2id', salt: 'x', iterations: 3, memorySize: 1, parallelism: 1 },
      cipher: { name: 'AES-256-GCM', iv: 'x' },
      ciphertext: 'x',
    };

    expect(() => parseBackupEnvelope(JSON.stringify(envelope))).toThrow(
      /newer version of Yidhan/i
    );
  });

  async function envelopeWith(
    mutate: (envelope: EncryptedBackupEnvelope) => void
  ): Promise<string> {
    const envelope = JSON.parse(
      await createEncryptedBackup('{}', PASSPHRASE)
    ) as EncryptedBackupEnvelope;
    mutate(envelope);
    return JSON.stringify(envelope);
  }

  it('rejects a salt of the wrong length', async () => {
    const file = await envelopeWith((e) => {
      e.kdf.salt = 'AAAA';
    });
    expect(() => parseBackupEnvelope(file)).toThrow(/salt is the wrong length/i);
  }, KDF_TIMEOUT);

  it('rejects a nonce of the wrong length', async () => {
    const file = await envelopeWith((e) => {
      e.cipher.iv = 'AAAA';
    });
    expect(() => parseBackupEnvelope(file)).toThrow(/nonce is the wrong length/i);
  }, KDF_TIMEOUT);

  it('rejects a ciphertext too short to carry an authentication tag', async () => {
    const file = await envelopeWith((e) => {
      e.ciphertext = 'AAAA';
    });
    expect(() => parseBackupEnvelope(file)).toThrow(/contents are missing/i);
  }, KDF_TIMEOUT);

  it('rejects non-numeric KDF parameters', async () => {
    const file = await envelopeWith((e) => {
      (e.kdf as unknown as Record<string, unknown>).iterations = 'three';
    });
    expect(() => parseBackupEnvelope(file)).toThrow(/iterations is not a number/i);
  }, KDF_TIMEOUT);

  it('refuses an envelope whose salt was swapped for another file’s', async () => {
    // The salt is bound into the AAD, so relabelling one part of the header breaks
    // the seal rather than silently deriving a different key.
    const original = JSON.parse(
      await createEncryptedBackup(makePayload(), PASSPHRASE)
    ) as EncryptedBackupEnvelope;
    const other = JSON.parse(
      await createEncryptedBackup('{}', PASSPHRASE)
    ) as EncryptedBackupEnvelope;

    original.kdf.salt = other.kdf.salt;

    await expect(
      openEncryptedBackup(JSON.stringify(original), PASSPHRASE)
    ).rejects.toBeInstanceOf(BackupPassphraseError);
  }, KDF_TIMEOUT);
});

describe('KDF parameters read from the file are bounded', () => {
  // A crafted file can ask for a derivation big enough to kill the worker or hang
  // the tab. These run first: where the gate must hold, then where it must not fire.
  let written: EncryptedBackupEnvelope;

  beforeAll(async () => {
    written = JSON.parse(await createEncryptedBackup('{}', PASSPHRASE)) as EncryptedBackupEnvelope;
  }, KDF_TIMEOUT);

  beforeEach(() => {
    vi.mocked(deriveArgon2id).mockClear();
  });

  function withKdf(field: string, value: unknown): string {
    const envelope = structuredClone(written);
    (envelope.kdf as unknown as Record<string, unknown>)[field] = value;
    return JSON.stringify(envelope);
  }

  const outside: Array<[string, unknown]> = [
    ['memorySize', 8191],
    ['memorySize', 131073],
    ['memorySize', 4 * 1024 * 1024],
    ['iterations', 5],
    ['iterations', 1_000_000],
    ['parallelism', 5],
  ];
  const malformed: unknown[] = [0, -1, 2.5, 'three', '65536', null, true, [3], {}];

  for (const [field, value] of outside) {
    it(`rejects ${field} = ${String(value)} without deriving a key`, async () => {
      const error = await openEncryptedBackup(withKdf(field, value), PASSPHRASE).catch(
        (e: unknown) => e
      );
      expect(error).toBeInstanceOf(BackupFormatError);
      expect((error as Error).message).toMatch(/incomplete or damaged.*out of range/i);
      expect(deriveArgon2id).not.toHaveBeenCalled();
    });
  }

  for (const field of ['memorySize', 'iterations', 'parallelism']) {
    for (const value of malformed) {
      it(`rejects ${field} = ${JSON.stringify(value)} without deriving a key`, async () => {
        const error = await openEncryptedBackup(withKdf(field, value), PASSPHRASE).catch(
          (e: unknown) => e
        );
        expect(error).toBeInstanceOf(BackupFormatError);
        expect((error as Error).message).toMatch(/incomplete or damaged/i);
        expect(deriveArgon2id).not.toHaveBeenCalled();
      });
    }

    // Raw JSON text. 1e309 and -1e309 are valid JSON that overflow to Infinity and
    // -Infinity, so they reach the isFinite check. -0 and 1e20 are finite but not
    // allowed integers.
    const raw: Array<[string, RegExp]> = [
      ['1e309', /is not a number/i],
      ['-1e309', /is not a number/i],
      ['-0', /out of range/i],
      ['1e20', /out of range/i],
    ];
    for (const [text, message] of raw) {
      it(`rejects ${field} = ${text} without deriving a key`, async () => {
        const file = withKdf(field, '__X__').replace('"__X__"', text);
        const error = await openEncryptedBackup(file, PASSPHRASE).catch((e: unknown) => e);
        expect(error).toBeInstanceOf(BackupFormatError);
        expect((error as Error).message).toMatch(message);
        expect(deriveArgon2id).not.toHaveBeenCalled();
      });
    }

    // NaN is not JSON at all, so a file that writes it fails at parse.
    it(`rejects ${field} = NaN without deriving a key`, async () => {
      const file = withKdf(field, '__X__').replace('"__X__"', 'NaN');
      await expect(openEncryptedBackup(file, PASSPHRASE)).rejects.toBeInstanceOf(
        BackupFormatError
      );
      expect(deriveArgon2id).not.toHaveBeenCalled();
    });

    it(`rejects a missing ${field} without deriving a key`, async () => {
      const envelope = structuredClone(written);
      delete (envelope.kdf as unknown as Record<string, unknown>)[field];
      await expect(openEncryptedBackup(JSON.stringify(envelope), PASSPHRASE)).rejects.toBeInstanceOf(
        BackupFormatError
      );
      expect(deriveArgon2id).not.toHaveBeenCalled();
    });
  }

  // Raw JSON text, so -1e309 reaches the parser as written and becomes -Infinity.
  for (const raw of ['0', '-1', '0.5', '-1e309']) {
    it(`rejects formatVersion = ${raw} without deriving a key`, async () => {
      const text = JSON.stringify({ ...written, formatVersion: '__V__' }).replace(
        '"__V__"',
        raw
      );
      await expect(openEncryptedBackup(text, PASSPHRASE)).rejects.toBeInstanceOf(
        BackupFormatError
      );
      await expect(openEncryptedBackup(text, PASSPHRASE)).rejects.toThrow(
        /incomplete or damaged/i
      );
      expect(deriveArgon2id).not.toHaveBeenCalled();
    });
  }

  it('rejects a salt one byte too long without deriving a key', async () => {
    const envelope = structuredClone(written);
    const salt = new Uint8Array(17);
    envelope.kdf.salt = btoa(String.fromCharCode(...salt));
    await expect(openEncryptedBackup(JSON.stringify(envelope), PASSPHRASE)).rejects.toThrow(
      /salt is the wrong length/i
    );
    expect(deriveArgon2id).not.toHaveBeenCalled();
  });

  it('opens a backup written by the current code', async () => {
    const file = await createEncryptedBackup(makePayload(), PASSPHRASE);
    const restored = parseImportedJSON(await openEncryptedBackup(file, PASSPHRASE));
    expect(restored.notes).toHaveLength(2);
  }, KDF_TIMEOUT);

  it('opens a backup whose iterations is written as 3.0', async () => {
    // 3.0 in JSON is the integer 3, the value this backup was sealed with.
    const file = await createEncryptedBackup(makePayload(), PASSPHRASE);
    const text = file.replace(/"iterations":\s*3(?=\D)/, '"iterations": 3.0');
    expect(text).toContain('"iterations": 3.0');
    const restored = parseImportedJSON(await openEncryptedBackup(text, PASSPHRASE));
    expect(restored.notes).toHaveLength(2);
  }, KDF_TIMEOUT);

  // Values at each bound pass the gate and reach the KDF with the file's own values.
  // The derivation is stubbed: a real one at 128 MB is too slow for a unit test, and
  // the stub key cannot open the file, so success here is a passphrase error.
  const inside: Array<[string, number]> = [
    ['memorySize', 8192],
    ['memorySize', 131072],
    ['iterations', 1],
    ['iterations', 4],
    ['parallelism', 1],
  ];

  for (const [field, value] of inside) {
    it(`lets ${field} = ${value} through to the KDF`, async () => {
      vi.mocked(deriveArgon2id).mockResolvedValueOnce(new Uint8Array(32));
      await expect(openEncryptedBackup(withKdf(field, value), PASSPHRASE)).rejects.toBeInstanceOf(
        BackupPassphraseError
      );
      expect(deriveArgon2id).toHaveBeenCalledTimes(1);
      expect(vi.mocked(deriveArgon2id).mock.calls[0][0]).toMatchObject({ [field]: value });
    });
  }
});

/** What a web version sealed, or a file no app writes, with the parameters given. */
async function sealBy(
  payload: Uint8Array,
  cost: { iterations: number; memorySize: number; parallelism: number }
): Promise<string> {
  const salt = crypto.getRandomValues(new Uint8Array(16));
  const iv = crypto.getRandomValues(new Uint8Array(12));
  const keyBytes = await deriveArgon2id({ password: PASSPHRASE, salt, hashLength: 32, ...cost });
  const key = await crypto.subtle.importKey('raw', keyBytes as BufferSource, 'AES-GCM', false, ['encrypt']);
  const additionalData = new TextEncoder().encode(`yidhan-backup:1:${toBase64(salt)}`);
  const sealed = await crypto.subtle.encrypt({ name: 'AES-GCM', iv, additionalData }, key, payload as BufferSource);
  return JSON.stringify({
    format: 'yidhan-backup',
    formatVersion: 1,
    createdAt: '2026-12-26T00:00:00.000Z',
    kdf: { name: 'argon2id', salt: toBase64(salt), ...cost },
    cipher: { name: 'AES-256-GCM', iv: toBase64(iv) },
    ciphertext: toBase64(new Uint8Array(sealed)),
  }, null, 2);
}

const USUAL_COST = { iterations: 3, memorySize: 65536, parallelism: 1 };

interface FixtureBackup {
  name: string;
  passphrase: string;
  fileText: string;
}

function fixtureJson(name: string) {
  return JSON.parse(readFileSync(resolve(__dirname, `../../tests/contract-fixtures/${name}.json`), 'utf8'));
}

/** Every backup in tests/contract-fixtures that an app wrote. */
function writtenBackups(): FixtureBackup[] {
  const vectors = ['web', 'swift', 'kotlin'].flatMap((app) =>
    (fixtureJson(`${app}-vectors`).backups.files as FixtureBackup[]).map((f) => ({ ...f, name: `${app}-vectors ${f.name}` }))
  );
  const phones = ['swift', 'kotlin'].flatMap((app) =>
    (fixtureJson(`${app}-backup-files`).cases as Array<{ passphrase: string; files: FixtureBackup[] }>).flatMap((c) =>
      c.files.map((f) => ({ ...f, name: `${app}-backup-files ${f.name}`, passphrase: c.passphrase }))
    )
  );
  return [...vectors, ...phones, { ...fixtureJson('web-backup-restore').backup, name: 'web-backup-restore' }];
}

describe('a backup no app has written', () => {
  const NOTHING = /Nothing was restored\.$/;

  async function refusal(open: () => Promise<unknown>): Promise<Error> {
    vi.mocked(deriveArgon2id).mockClear();
    const error = await open().then(() => null, (e: unknown) => e);
    expect(error).toBeInstanceOf(BackupFormatError);
    return error as Error;
  }

  // The fixture's file is sound and its passphrase is right: only the lanes are wrong.
  it('is refused when it asks for two lanes, and not as damaged or a wrong passphrase', async () => {
    const { fileText, passphrase } = fixtureJson('web-vectors').backups.parallelismTwo;
    const error = await refusal(() => openEncryptedBackup(fileText, passphrase));
    expect(error.message).toBe('This backup was made with settings this app cannot open. Nothing was restored.');
    expect(deriveArgon2id).not.toHaveBeenCalled();
  });

  for (const lanes of [2, 3, 4]) {
    it(`is refused with ${lanes} lanes before a key is derived`, async () => {
      const file = JSON.parse(writtenBackups()[0].fileText) as EncryptedBackupEnvelope;
      file.kdf.parallelism = lanes;
      const error = await refusal(() => openEncryptedBackup(JSON.stringify(file), PASSPHRASE));
      expect(error.message).toMatch(/settings this app cannot open/);
      expect(deriveArgon2id).not.toHaveBeenCalled();
    });
  }

  it('is refused when the file is UTF-16', async () => {
    const { fileText } = writtenBackups()[0];
    const units = Uint16Array.from(`\uFEFF${fileText}`, (c) => c.charCodeAt(0));
    const error = await refusal(() => readBackupFile(new File([units], 'a.yidhan')));
    expect(error.message).toMatch(/incomplete or damaged/);
    expect(error.message).toMatch(NOTHING);
  });

  it('is refused when a byte outside the sealed part is not UTF-8', async () => {
    const { fileText } = writtenBackups()[0];
    const bytes = new TextEncoder().encode(fileText);
    bytes[fileText.indexOf('"createdAt": "') + 15] = 0xff;
    const error = await refusal(() => readBackupFile(new File([bytes], 'a.yidhan')));
    expect(error.message).toMatch(NOTHING);
  });

  it('is refused when the sealed export is not UTF-8', async () => {
    const payload = new TextEncoder().encode(makePayload());
    payload[makePayload().indexOf('A pinned')] = 0xff;
    const file = await sealBy(payload, USUAL_COST);
    const error = await refusal(() => openEncryptedBackup(file, PASSPHRASE));
    expect(error.message).toMatch(NOTHING);
  }, KDF_TIMEOUT);
});

describe('a backup an app has written still opens', () => {
  const backups = writtenBackups();

  it('finds the fixtures of all three apps', () => {
    expect(backups).toHaveLength(14);
  });

  it.each(backups)('$name', async ({ fileText, passphrase }) => {
    const text = await readBackupFile(new File([fileText], 'a.yidhan'));
    expect(text).toBe(fileText);
    expect(parseImportedJSON(await openEncryptedBackup(text, passphrase)).notes.length).toBeGreaterThan(0);
  }, KDF_TIMEOUT);

  // No web version has written another cost. The bounds leave room for one, with one lane.
  it.each([
    { iterations: 1, memorySize: 8192, parallelism: 1 },
    { iterations: 4, memorySize: 16384, parallelism: 1 },
  ])('with other costs inside the bounds: $iterations passes, $memorySize KiB', async (cost) => {
    const file = await sealBy(new TextEncoder().encode(makePayload()), cost);
    expect(parseImportedJSON(await openEncryptedBackup(file, PASSPHRASE)).notes).toHaveLength(2);
  }, KDF_TIMEOUT);

  it('with a byte order mark in front', async () => {
    const { fileText } = backups[0];
    expect(await readBackupFile(new File([`\uFEFF${fileText}`], 'a.yidhan'))).toBe(fileText);
  });

  it('with words outside ASCII in its notes', async () => {
    const payload = exportFullAccountData([{ ...NOTES[0], title: 'கடிதம் 🌿' }], [journal], [], { displayName: null, email: '' });
    const file = await createEncryptedBackup(payload, PASSPHRASE);
    expect(await openEncryptedBackup(file, PASSPHRASE)).toBe(payload);
  }, KDF_TIMEOUT);
});

describe('buildBackupFilename', () => {
  it('names the file for when it was made and ends in .yidhan', () => {
    const name = buildBackupFilename(new Date('2026-09-07T14:25:30Z'));
    expect(name).toMatch(/^yidhan-backup-2026-09-07-\d{6}\.yidhan$/);
  });
});

it('a payload of the largest size seals to a file the import screen takes', async () => {
  const sealed = await createEncryptedBackup('x'.repeat(MAX_BACKUP_PAYLOAD_SIZE), 'a passphrase for this');
  expect(sealed.length).toBeLessThanOrEqual(MAX_IMPORT_FILE_SIZE);
  expect(sealed.length).toBeGreaterThan(MAX_IMPORT_FILE_SIZE - 2048);
});
