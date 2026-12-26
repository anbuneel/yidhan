/**
 * Encrypted backups written by the iOS and Android apps, restored with the web's importer.
 *
 * `tests/contract-fixtures/swift-backup-files.json` is written by the Swift tests
 * (`SwiftBackupFixtureTests.swift`) and `kotlin-backup-files.json` by the Kotlin ones
 * (`BackupWriterTest.kt`), each from its phone's backup writer. Each file must:
 *
 * - open with `openEncryptedBackup` under its passphrase, and not under another;
 * - be inside the import screen's 10 MB limit, as `File.size` measures it;
 * - hold the web's own v2 account export, byte for byte as `JSON.stringify(data, null, 2)`
 *   writes it, with every field the web's `exportFullAccountData` writes;
 * - pass `parseImportedJSON` and give back every title, body, tag and date exactly.
 *
 * The other direction, a web backup restored on a phone, is tested in Swift and Kotlin against
 * `web-backup-restore.json` (`scripts/backup-restore-fixture.mjs`). Every note and
 * passphrase here is made up.
 */

import { describe, it, expect } from 'vitest';
import { readFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { MAX_IMPORT_NOTES, parseImportedJSON } from './exportImport';
import { MAX_IMPORT_FILE_SIZE } from './fileLimits';
import { BackupPassphraseError, openEncryptedBackup, parseBackupEnvelope } from './encryptedBackup';

interface FixtureFile {
  name: string;
  noteCount: number;
  fileText: string;
}

interface ExpectedNote {
  title: string;
  content: string;
  tags: string[];
  pinned: boolean;
  createdAt: string;
  updatedAt: string;
}

interface FixtureCase {
  name: string;
  about: string;
  passphrase: string;
  maxNotes: number;
  noteCount: number;
  lockedCount: number;
  files: FixtureFile[];
  expectedNotes: ExpectedNote[];
}

interface Fixture {
  exportedAt: string;
  cases: FixtureCase[];
}


// Argon2id at 64 MiB runs once per file here; give it room on a slow runner.
const ARGON = 60_000;

describe.each(['swift', 'kotlin'])('%s backups, restored by the web importer', (phone) => {
  const fixture: Fixture = JSON.parse(
    readFileSync(resolve(__dirname, `../../tests/contract-fixtures/${phone}-backup-files.json`), 'utf8'),
  );

  function caseNamed(name: string): FixtureCase {
    const found = fixture.cases.find((c) => c.name === name);
    if (!found) throw new Error(`no case ${name}`);
    return found;
  }

  it('has the cases the plan asks for', () => {
    expect(fixture.cases.map((c) => c.name)).toEqual(['small', 'split']);
  });

  for (const testCase of fixture.cases) {
    describe(testCase.name, () => {
      it(
        'every file opens, is inside the limits, and reads back every note exactly',
        async () => {
          const imported: ExpectedNote[] = [];
          for (const file of testCase.files) {
            expect(Buffer.byteLength(file.fileText)).toBeLessThanOrEqual(MAX_IMPORT_FILE_SIZE);
            expect(file.name).toMatch(/\.yidhan$/);
            const envelope = parseBackupEnvelope(file.fileText);
            expect(envelope.createdAt).toBe(fixture.exportedAt);

            const payload = await openEncryptedBackup(file.fileText, testCase.passphrase);
            // Byte for byte what exportFullAccountData writes for the same data.
            expect(JSON.stringify(JSON.parse(payload), null, 2)).toBe(payload);

            const raw = JSON.parse(payload);
            expect(Object.keys(raw)).toEqual(['version', 'exportedAt', 'profile', 'notes', 'tags', 'shareLinks']);
            expect(raw.profile).toEqual({ displayName: null, email: '' });
            expect(raw.shareLinks).toEqual([]);

            const data = parseImportedJSON(payload);
            expect(data.version).toBe(2);
            expect(data.exportedAt).toBe(fixture.exportedAt);
            expect(data.notes.length).toBe(file.noteCount);
            expect(data.notes.length).toBeLessThanOrEqual(Math.min(testCase.maxNotes, MAX_IMPORT_NOTES));

            // Each file carries the tags its own notes use, so it restores alone.
            const listed = new Set(data.tags.map((t) => t.name));
            for (const note of data.notes) {
              for (const tag of note.tags) expect(listed.has(tag)).toBe(true);
            }
            imported.push(...data.notes);
          }
          expect(imported).toEqual(testCase.expectedNotes);
          expect(imported.length).toBe(testCase.noteCount);
        },
        ARGON,
      );
    });
  }

  it('leaves out a locked note and says so', () => {
    const small = caseNamed('small');
    expect(small.lockedCount).toBe(1);
    expect(small.noteCount).toBe(small.expectedNotes.length);
  });

  it('splits past the note limit into numbered parts', () => {
    expect(caseNamed('split').files.map((f) => [f.name.replace(/^.*(-part-)/, '$1'), f.noteCount])).toEqual([
      ['-part-1-of-2.yidhan', 2],
      ['-part-2-of-2.yidhan', 1],
    ]);
  });

  it(
    'a wrong passphrase does not open a phone backup',
    async () => {
      const small = caseNamed('small');
      await expect(openEncryptedBackup(small.files[0].fileText, 'not the passphrase 123')).rejects.toBeInstanceOf(
        BackupPassphraseError,
      );
    },
    ARGON,
  );
});
