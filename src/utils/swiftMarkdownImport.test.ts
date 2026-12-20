/**
 * Markdown exports written by the iOS app, read with the web's importer (item 173-2).
 *
 * `ios/YidhanCore/Tests/Fixtures/swift-markdown-account-exports.json` is written by the
 * Swift tests (`SwiftMarkdownAccountFixtureTests.swift`) from the phone's exporter. Each
 * Markdown file must:
 *
 * - be the text the web's own export writes for the same notes: `exportNoteToMarkdown`
 *   for each note that opens, joined as `downloadMarkdownZip` joins them;
 * - be within the import screen's 10 MB limit (`MAX_IMPORT_FILE_SIZE`);
 * - import: `parseMultiNoteMarkdown` finds every note, with its title and tags, and
 *   `markdownToHtml` then `sanitizeHtml`, as `importFile` runs them, give back the
 *   sanitized body the phone exported.
 *
 * The other direction, the web's output checked against the Swift port, is
 * scripts/markdown-export-fixture.mjs and WebMarkdownTests.swift. Every note is made up.
 */

import { describe, it, expect } from 'vitest';
import { readFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { exportNoteToMarkdown, htmlToMarkdown, parseMultiNoteMarkdown } from './exportImport';
import { markdownToHtml } from './markdownToHtml';
import { sanitizeHtml } from './sanitize';
import { MAX_IMPORT_FILE_SIZE } from './fileLimits';
import type { Note } from '../types';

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

interface MarkdownCase {
  name: string;
  about: string;
  maxBytes: number;
  lockedCount: number;
  notes: FixtureNote[];
  files: FixtureFile[];
}

const fixture: { exportedAt: string; markdown: MarkdownCase[] } = JSON.parse(
  readFileSync(resolve(__dirname, '../../ios/YidhanCore/Tests/Fixtures/swift-markdown-account-exports.json'), 'utf8'),
);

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

/** htmlToMarkdown's own test for a body it may keep as HTML. */
const OPENS_WITH_BLOCK = /^<(?:p|h[1-6]|ul|ol|pre|blockquote|hr)(?:\s|>)/i;

const byteLength = (text: string) => new TextEncoder().encode(text).length;

/**
 * The corpus case runs about 950 notes through the web's converter and sanitizer. Alone
 * it takes a few seconds; beside the rest of the suite, and under coverage on CI, far
 * longer. A generous limit, so a slow runner does not fail it.
 */
const timeoutFor = (name: string) => (name === 'corpus' ? 180_000 : undefined);

describe('Swift Markdown exports, read by the web', () => {
  it('has every case', () => {
    expect(fixture.markdown.map((c) => c.name)).toEqual(['small', 'titles', 'corpus', 'split']);
  });

  for (const testCase of fixture.markdown) {
    describe(testCase.name, () => {
      const exportable = testCase.notes.filter((note) => !note.decryptionFailed);

      it('leaves out and counts the locked notes', () => {
        expect(testCase.lockedCount).toBe(testCase.notes.length - exportable.length);
        expect(testCase.files.reduce((sum, file) => sum + file.noteCount, 0)).toBe(exportable.length);
      });

      it('is the text the web writes for the same notes', () => {
        let start = 0;
        for (const file of testCase.files) {
          const notes = exportable.slice(start, start + file.noteCount);
          start += file.noteCount;
          expect(file.text).toBe(notes.map((note) => exportNoteToMarkdown(webNote(note))).join('\n\n---\n\n'));
          expect(byteLength(file.text)).toBe(file.byteCount);
          expect(file.byteCount).toBeLessThanOrEqual(Math.min(testCase.maxBytes, MAX_IMPORT_FILE_SIZE));
        }
        if (testCase.files.length === 1) {
          expect(testCase.files[0].name).toMatch(/^yidhan-export-\d{4}-\d{2}-\d{2}-\d{6}\.md$/);
        } else {
          testCase.files.forEach((file, index) => {
            expect(file.name).toMatch(new RegExp(`^yidhan-export-\\d{4}-\\d{2}-\\d{2}-\\d{6}-part-${index + 1}-of-${testCase.files.length}\\.md$`));
          });
        }
      }, timeoutFor(testCase.name));

      it('imports every note with its title, tags and body', () => {
        let start = 0;
        let loose = 0;
        for (const file of testCase.files) {
          const expected = exportable.slice(start, start + file.noteCount);
          start += file.noteCount;
          const parsed = parseMultiNoteMarkdown(file.text);
          expect(parsed).not.toBeNull();
          expect(parsed!.length).toBe(expected.length);
          parsed!.forEach((note, index) => {
            const source = expected[index];
            expect(note.title).toBe((source.title || 'Untitled').trim());
            expect(note.tags).toEqual(source.tags);
            // importFile: sanitizeHtml(markdownToHtml(content)). A body that opens with a
            // block, as every body the editor stores does, comes back exactly:
            // htmlToMarkdown keeps the HTML whenever its Markdown would not. A body that
            // does not (bare text from an old import) comes back as the web's own export
            // of it does, wrapped in a paragraph.
            const imported = sanitizeHtml(markdownToHtml(note.content));
            const sanitized = sanitizeHtml(source.content);
            if (OPENS_WITH_BLOCK.test(sanitized)) {
              if (imported !== sanitized) {
                // The web's own export loses this body too: kept as raw HTML, a blank
                // line inside its code block ends the Markdown HTML block on import
                // (issue #390). The phone must match the web, so it comes back as the
                // web's does. Checked only here: the web's round trip for every note
                // ran past the timeout under coverage.
                expect(source.content).toMatch(/<pre><code>[^<]*\n[ \t]*\n/);
                expect(imported).toBe(sanitizeHtml(markdownToHtml(htmlToMarkdown(source.content))));
              }
            } else {
              expect(imported).toBe(sanitizeHtml(markdownToHtml(htmlToMarkdown(source.content))));
              loose += 1;
            }
          });
        }
        // Only the corpus holds bodies that do not open with a block.
        if (testCase.name !== 'corpus') expect(loose).toBe(0);
      }, timeoutFor(testCase.name));
    });
  }
});
