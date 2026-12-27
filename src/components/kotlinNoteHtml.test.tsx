/**
 * The note HTML contract between the web editor and the Android editor.
 *
 * `tests/contract-fixtures/kotlin-note-html.json` is written by the Kotlin tests
 * (`KotlinNoteHtmlTest.kt` in `android/core`) with the serializer every Android save goes
 * through. Each note must load in the real `RichTextEditor` with no change to its HTML and
 * no update event, even after a transaction, so a note Android saves is one the web opens
 * without rewriting or autosaving. `noteHtmlContractSuite.tsx` does the same for iOS.
 *
 * Most of the cases are, byte for byte, a note iOS writes too. The iOS suite already loads
 * those with the same checks, so only the rest load here.
 *
 * Every case is synthetic.
 */

import { describe, expect, it } from 'vitest';
import { readFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { checkboxStoredForm, mountEditor, touch } from '../test/noteEditorMount';
import { sanitizeHtml } from '../utils/sanitize';

const readCases = (name: string) =>
  (JSON.parse(readFileSync(resolve(process.cwd(), 'tests/contract-fixtures', name), 'utf8')) as {
    cases: { name: string; html: string; htmlUtf8Hex: string }[];
  }).cases;
const cases = readCases('kotlin-note-html.json');
const loadedForIos = new Set(readCases('swift-note-html.json').map((entry) => entry.html));

describe('kotlin-note-html.json: what Android saves loads unchanged in the web editor', () => {
  it('has cases, with their byte check right', () => {
    // A floor, so a file that lost its cases fails instead of passing on nothing.
    expect(cases.length).toBeGreaterThan(400);
    expect(cases.filter((entry) => entry.html.includes('data-type="taskList"')).length).toBeGreaterThan(90);
    for (const tag of ['<a ', '<u>', '<s>', '<code>', '<mark>']) expect(cases.filter((entry) => entry.html.includes(tag)).length, tag).toBeGreaterThan(10);
    for (const entry of cases) expect(Buffer.from(entry.html, 'utf8').toString('hex'), entry.name).toBe(entry.htmlUtf8Hex);
  });

  it.each(cases.filter((entry) => !loadedForIos.has(entry.html)))('$name', async ({ html }) => {
    const { editor, onChange, unmount } = await mountEditor(html);
    try {
      // On a note with no checklist this changes nothing.
      expect(checkboxStoredForm(editor.getHTML())).toBe(html);
      touch(editor);
      expect(checkboxStoredForm(editor.getHTML())).toBe(html);
      expect(sanitizeHtml(editor.getHTML())).toBe(html);
      expect(onChange).not.toHaveBeenCalled();
    } finally {
      unmount();
    }
  });
});
