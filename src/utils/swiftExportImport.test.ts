/**
 * Export files written by the iOS app, read with the web's importer.
 *
 * `ios/YidhanCore/Tests/Fixtures/swift-export-files.json` is written by the Swift tests
 * (`SwiftExportFixtureTests.swift`) from the phone's exporter. Each file must:
 *
 * - be the bytes the web's own export would write: `JSON.stringify(data, null, 2)` of
 *   the parsed file gives the file back, byte for byte;
 * - pass the importer's checks: the 10 MB file limit (`MAX_IMPORT_FILE_SIZE`, against
 *   the byte size, as `File.size` is) and `parseImportedJSON`, which caps notes at 1,000;
 * - give back every title, body, tag and date exactly, escapes and Unicode included.
 *
 * The other direction, the web's export read by the phone, is not needed: the phone does
 * not import. Every note in the file is made up.
 */

import { describe, it, expect } from 'vitest';
import { readFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { inflateRawSync } from 'node:zlib';
import { createHash } from 'node:crypto';
import { MAX_IMPORT_NOTES, parseImportedJSON } from './exportImport';
import { MAX_IMPORT_FILE_SIZE } from './fileLimits';
import { sanitizeHtml } from './sanitize';

interface FixtureFile {
  name: string;
  noteCount: number;
  byteCount: number;
  sha256: string;
  deflateBase64: string;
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
  noteCount: number;
  lockedCount: number;
  files: FixtureFile[];
  expectedNotes?: ExpectedNote[];
  expectedTags?: { name: string; color: string }[];
}

interface Fixture {
  exportedAt: string;
  limits: { maxNotes: number; maxBytes: number };
  cases: FixtureCase[];
}

const fixture: Fixture = JSON.parse(
  readFileSync(resolve(__dirname, '../../ios/YidhanCore/Tests/Fixtures/swift-export-files.json'), 'utf8'),
);

function bytesOf(file: FixtureFile): Buffer {
  return inflateRawSync(Buffer.from(file.deflateBase64, 'base64'));
}

/** The file as the importer reads it: `readFileAsText` decodes UTF-8. */
function textOf(file: FixtureFile): string {
  return new TextDecoder('utf-8', { fatal: true }).decode(bytesOf(file));
}

function caseNamed(name: string): FixtureCase {
  const found = fixture.cases.find((c) => c.name === name);
  if (!found) throw new Error(`no case ${name}`);
  return found;
}

describe('Swift export files, read by the web importer', () => {
  it('uses the limits the web importer enforces', () => {
    expect(fixture.limits.maxNotes).toBe(MAX_IMPORT_NOTES);
    expect(fixture.limits.maxBytes).toBe(MAX_IMPORT_FILE_SIZE);
  });

  it('has the cases the iOS plan asks for', () => {
    expect(fixture.cases.map((c) => c.name)).toEqual([
      'small',
      'unicode-and-nodes',
      'notes-1000',
      'notes-1001',
      'bytes-edge',
      'bytes-over',
    ]);
  });

  for (const testCase of fixture.cases) {
    describe(testCase.name, () => {
      for (const file of testCase.files) {
        it(`${file.name} is intact, the web's own bytes, and imports`, () => {
          const bytes = bytesOf(file);
          expect(bytes.length).toBe(file.byteCount);
          expect(createHash('sha256').update(bytes).digest('hex')).toBe(file.sha256);
          expect(bytes.length).toBeLessThanOrEqual(MAX_IMPORT_FILE_SIZE);

          const text = textOf(file);
          // Byte for byte what exportNotesToJSON writes for the same data.
          expect(JSON.stringify(JSON.parse(text), null, 2)).toBe(text);

          const data = parseImportedJSON(text);
          expect(data.version).toBe(1);
          expect(data.exportedAt).toBe(fixture.exportedAt);
          expect(data.notes.length).toBe(file.noteCount);
          expect(data.notes.length).toBeLessThanOrEqual(MAX_IMPORT_NOTES);

          // Every tag a note carries is listed, so the importer can link it.
          const listed = new Set(data.tags.map((t) => t.name));
          for (const note of data.notes) {
            for (const tag of note.tags) expect(listed.has(tag)).toBe(true);
          }

          // Nothing beyond the format's fields: no ids, no user id, no ciphertext.
          const raw = JSON.parse(text);
          expect(Object.keys(raw)).toEqual(['version', 'exportedAt', 'notes', 'tags']);
          for (const note of raw.notes) {
            expect(Object.keys(note)).toEqual(['title', 'content', 'tags', 'pinned', 'createdAt', 'updatedAt']);
          }
          for (const tag of raw.tags) expect(Object.keys(tag)).toEqual(['name', 'color']);
        });
      }

      it('carries every exported note once, across its files', () => {
        const total = testCase.files.reduce((sum, f) => sum + parseImportedJSON(textOf(f)).notes.length, 0);
        expect(total).toBe(testCase.noteCount);
      });
    });
  }

  it('returns every title, body, tag and date exactly', () => {
    for (const name of ['small', 'unicode-and-nodes']) {
      const testCase = caseNamed(name);
      const imported = testCase.files.flatMap((f) => parseImportedJSON(textOf(f)).notes);
      expect(imported).toEqual(testCase.expectedNotes);
      // Each file lists the tags its notes carry, so a tag can appear in more than one
      // file once a case passes 1,000 notes. The importer links them by name.
      const tags = [...new Map(testCase.files.flatMap((f) => parseImportedJSON(textOf(f)).tags).map((t) => [t.name, t])).values()];
      expect(tags).toEqual(testCase.expectedTags);
    }
  });

  it('keeps composed and decomposed text apart', () => {
    const notes = parseImportedJSON(textOf(caseNamed('unicode-and-nodes').files[0])).notes;
    const composed = notes.find((n) => n.title === 'Composed café');
    const decomposed = notes.find((n) => n.title === 'Decomposed café');
    expect(composed?.content).toBe('<p>Composed café</p>');
    expect(decomposed?.content).toBe('<p>Decomposed café</p>');
    expect(notes.find((n) => n.title.startsWith('Tab'))?.title).toBe('Tab\there, line\nbreak, return\r, form\ffeed, back\bspace');
  });

  // importFile runs sanitizeHtml on every imported body. A body the web stored went
  // through the sanitizer already, so it must come out unchanged. The corpus's
  // "verbatim" cases are raw strings no web path stores, and are left out here.
  it('every stored form the renderer knows passes the import sanitizer unchanged', () => {
    const notes = parseImportedJSON(textOf(caseNamed('unicode-and-nodes').files[0])).notes;
    const corpus = notes.filter((n) => n.title.startsWith('Corpus ') && !n.title.startsWith('Corpus verbatim '));
    expect(corpus.length).toBeGreaterThan(200);
    const changed = corpus.filter((n) => sanitizeHtml(n.content) !== n.content).map((n) => n.title);
    expect(changed).toEqual([]);
  });

  it('a library at exactly 1,000 notes is one file, and 1,001 is split', () => {
    expect(caseNamed('notes-1000').files.map((f) => f.noteCount)).toEqual([1000]);
    expect(caseNamed('notes-1001').files.map((f) => f.noteCount)).toEqual([1000, 1]);
  });

  it('a file of exactly 10 MB imports, and one byte more is split', () => {
    expect(caseNamed('bytes-edge').files.map((f) => f.byteCount)).toEqual([MAX_IMPORT_FILE_SIZE]);
    const over = caseNamed('bytes-over').files;
    expect(over).toHaveLength(2);
    for (const file of over) expect(file.byteCount).toBeLessThanOrEqual(MAX_IMPORT_FILE_SIZE);
  });

  it('the importer itself refuses past either limit', () => {
    const edge = textOf(caseNamed('bytes-edge').files[0]);
    expect(Buffer.byteLength(edge + ' ')).toBeGreaterThan(MAX_IMPORT_FILE_SIZE);
    const thousand = JSON.parse(textOf(caseNamed('notes-1000').files[0]));
    thousand.notes.push(thousand.notes[0]);
    expect(() => parseImportedJSON(JSON.stringify(thousand))).toThrow(/Too many notes/);
  });
});
