/**
 * Account exports ("Full backup") written by the iOS app, read with the web's code
 * (item 173-2).
 *
 * `ios/YidhanCore/Tests/Fixtures/swift-markdown-account-exports.json` is written by the
 * Swift tests (`SwiftMarkdownAccountFixtureTests.swift`). Each account file must:
 *
 * - be the text the web's own `exportFullAccountData` writes for the same notes, tags,
 *   share links and profile, at the same time: the same keys, order, escapes and
 *   "Untitled" for a share link whose note has no title or is not in the library;
 * - pass `parseImportedJSON`, the importer's type guard, within its limits.
 *
 * Every note, tag, email and token is made up.
 */

import { describe, it, expect, afterEach, vi } from 'vitest';
import { readFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { exportFullAccountData, parseImportedJSON, MAX_IMPORT_NOTES } from './exportImport';
import { MAX_IMPORT_FILE_SIZE } from './fileLimits';
import type { Note, Tag, TagColor } from '../types';

interface FixtureNote {
  id: string;
  title: string;
  content: string;
  tags: string[];
  pinned: boolean;
  decryptionFailed: boolean;
  createdAt: string;
  updatedAt: string;
}

interface FixtureFile {
  name: string;
  noteCount: number;
  byteCount: number;
  text: string;
}

/** The note as the web's library holds it. */
function webNote(note: FixtureNote): Note {
  return {
    id: note.id,
    title: note.title,
    content: note.content,
    tags: note.tags.map((name, index) => ({ id: `${note.id}-tag-${index}`, name, color: 'stone' })),
    pinned: note.pinned,
    createdAt: new Date(note.createdAt),
    updatedAt: new Date(note.updatedAt),
    ...(note.decryptionFailed ? { decryptionFailed: true } : {}),
  } as Note;
}

interface AccountCase {
  name: string;
  about: string;
  notes: FixtureNote[];
  profile: { displayName: string | null; email: string };
  tags: { name: string; color: string }[];
  shareLinks: { noteId: string; token: string; expiresAt: string | null; createdAt: string }[];
  files: FixtureFile[];
}

const fixture: { exportedAt: string; account: AccountCase[] } = JSON.parse(
  readFileSync(resolve(__dirname, '../../ios/YidhanCore/Tests/Fixtures/swift-markdown-account-exports.json'), 'utf8'),
);

afterEach(() => {
  vi.useRealTimers();
});

describe('Swift account exports, read by the web', () => {
  it('has every case', () => {
    expect(fixture.account.map((c) => c.name)).toEqual(['full', 'bare', 'empty', 'only-locked']);
  });

  for (const testCase of fixture.account) {
    describe(testCase.name, () => {
      it('is the text exportFullAccountData writes for the same account', () => {
        expect(testCase.files).toHaveLength(1);
        vi.useFakeTimers();
        vi.setSystemTime(new Date(fixture.exportedAt));
        const tags: Tag[] = testCase.tags.map((tag, index) => ({ id: `tag-${index}`, name: tag.name, color: tag.color as TagColor }) as Tag);
        // fetchAllNoteShares' shape: the server's noteTitle is replaced by the export.
        const shareLinks = testCase.shareLinks.map((link) => ({ ...link, noteTitle: 'from the server' }));
        const web = exportFullAccountData(testCase.notes.map(webNote), tags, shareLinks, testCase.profile);
        expect(testCase.files[0].text).toBe(web);
        expect(testCase.files[0].name).toMatch(/^yidhan-full-backup-\d{4}-\d{2}-\d{2}-\d{6}\.json$/);
      });

      it('passes the importer type guard, within its limits', () => {
        const file = testCase.files[0];
        expect(new TextEncoder().encode(file.text).length).toBe(file.byteCount);
        expect(file.byteCount).toBeLessThanOrEqual(MAX_IMPORT_FILE_SIZE);
        const data = parseImportedJSON(file.text);
        expect(data.version).toBe(2);
        expect(data.notes.length).toBe(testCase.notes.filter((note) => !note.decryptionFailed).length);
        expect(data.notes.length).toBeLessThanOrEqual(MAX_IMPORT_NOTES);
        expect(data.tags.map((tag) => tag.name)).toEqual(testCase.tags.map((tag) => tag.name));
      });

      it('imports what the web imports for the same account', () => {
        // useImport hands parseImportedJSON's notes and tags to the importer: an account
        // with no note to export gives no notes and its tags.
        const data = parseImportedJSON(testCase.files[0].text);
        expect(data.notes.map((note) => note.title)).toEqual(
          testCase.notes.filter((note) => !note.decryptionFailed).map((note) => note.title),
        );
      });
    });
  }
});
