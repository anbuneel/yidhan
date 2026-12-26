/**
 * The note HTML contract between the web editor and the iOS editor (plan milestone 167).
 *
 * 1. The headless pipeline in `src/test/noteHtmlPipeline.ts`, which
 *    `scripts/note-html-corpus.mjs` runs to write the iOS corpus, builds the same schema
 *    as `RichTextEditor`.
 * 2. Every case in `web-note-html.json` is what the real `RichTextEditor` stores for its
 *    input, so the corpus the Swift gate reads is the web's own output.
 * 3. Every `edit` case (167-4) gives the same HTML and caret in the real `RichTextEditor`
 *    as in the headless pipeline, so the list edits iOS is checked against are the web's.
 *    The paste and typing cases (167-5) run the same way: a paste goes through the real
 *    editor's `handlePaste` and paste rules, and typing through its SmartTypography input
 *    rules, so the headless copies of them cannot drift. The `checklistEdit` cases (178-2)
 *    do too: the checklist button, and a click on a task item's box, which the corpus
 *    script records with its own copy of TaskItem's handler.
 * 4. Every document in `swift-note-html.json`, which the Swift tests write with
 *    `serializeForSave`, loads in the real `RichTextEditor` with no change to its HTML
 *    and no update event, even after a transaction. A note iOS saves is one the web
 *    opens without rewriting or autosaving. A note with a task list is compared after
 *    `sanitizeHtml`, as the web stores every note (see `checkboxStoredForm`).
 *
 * Every case in both files is synthetic.
 */

import { describe, expect, it } from 'vitest';
import { readFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { Editor as HeadlessEditor } from '@tiptap/core';
import type { Schema } from '@tiptap/pm/model';
import { sanitizeHtml } from '../utils/sanitize';
import { mountEditor, touch } from './noteEditorMount';
import {
  editorStoredFormAfter,
  editorStoredForms,
  importStoredForm,
  noteSchemaExtensions,
  runEditSteps,
  type EditPoint,
  type EditStep,
} from './noteHtmlPipeline';

interface WebCase {
  name: string;
  source: 'editor' | 'import' | 'verbatim' | 'edit' | 'checklistEdit';
  expect: string;
  input: string;
  stored: string;
  storedAfterFirstTransaction?: string;
  storedUtf8Hex: string;
  steps?: EditStep[];
  storedAfterEdit?: string;
  caretAfterEdit?: EditPoint;
}

interface SwiftCase {
  name: string;
  html: string;
  htmlUtf8Hex: string;
}

const fixture = (name: string) => readFileSync(resolve(process.cwd(), 'tests/contract-fixtures', name), 'utf8');
const webCorpus = JSON.parse(fixture('web-note-html.json')) as { schemaMarkOrder: string[]; cases: WebCase[] };
const swiftCases = (JSON.parse(fixture('swift-note-html.json')) as { cases: SwiftCase[] }).cases;
const utf8Hex = (text: string) => Buffer.from(text, 'utf8').toString('hex');

/**
 * `sanitizeHtml` rewrites a task item's checkbox: Tiptap writes `checked="checked"` and no
 * `disabled`, the stored form has `checked=""` and `disabled=""`. So for a task list the
 * raw `getHTML()` never equals the stored form, on the web's own notes too, and those
 * cases compare after sanitizing. This is the only rewrite allowed; the test checks it.
 */
function checkboxStoredForm(raw: string): string {
  return raw
    .replaceAll('<input type="checkbox" checked="checked">', '<input type="checkbox" checked="" disabled="">')
    .replaceAll('<input type="checkbox">', '<input type="checkbox" disabled="">');
}

const hasTaskList = (html: string) => html.includes('data-type="taskList"');

/** The parts of a schema that decide what parses and what `getHTML()` writes. */
function schemaShape(schema: Schema) {
  const attrs = (spec: { attrs?: Record<string, { default?: unknown }> }) =>
    Object.entries(spec.attrs ?? {}).map(([name, attr]) => [name, attr.default ?? null]);
  return {
    nodes: Object.values(schema.nodes).map((type) => ({
      name: type.name,
      content: type.spec.content ?? '',
      group: type.spec.group ?? '',
      marks: type.spec.marks ?? null,
      attrs: attrs(type.spec),
    })),
    marks: Object.values(schema.marks).map((type) => ({
      name: type.name,
      excludes: type.spec.excludes ?? null,
      inclusive: type.spec.inclusive ?? null,
      attrs: attrs(type.spec),
    })),
  };
}

/**
 * Registers the contract's tests for one part of `parts`.
 *
 * The contract replays several thousand corpus cases in a mounted editor, and Vitest runs
 * the tests of one file one after another, so as a single file it was most of the unit
 * suite's wall-clock time. Each `noteHtmlContract.<n>.test.tsx` file calls this with its
 * own part: a per-case test runs in the part its index falls in, and the tests that are
 * not per-case run in the first part only. Every case runs in exactly one part.
 */
export function defineNoteHtmlContract(part: number, parts: number) {
  const mine = <T,>(cases: T[]) => cases.filter((_, index) => index % parts === part);
  const once: typeof it = part === 0 ? it : it.skip;

  describe('the headless pipeline behind the iOS corpus', () => {
    once('builds the same schema as RichTextEditor, in the same mark order', async () => {
      const { editor, unmount } = await mountEditor('<p></p>');
      const headless = new HeadlessEditor({ element: document.createElement('div'), extensions: noteSchemaExtensions() });
      try {
        expect(schemaShape(headless.schema)).toEqual(schemaShape(editor.schema));
        expect(Object.keys(editor.schema.marks)).toEqual(webCorpus.schemaMarkOrder);
      } finally {
        headless.destroy();
        unmount();
      }
    });
  });

  describe('web-note-html.json is what the web stores', () => {
    once('has its byte check right for every case', () => {
      expect(webCorpus.cases.length).toBeGreaterThan(200);
      for (const entry of webCorpus.cases) expect(utf8Hex(entry.stored), entry.name).toBe(entry.storedUtf8Hex);
    });

    it.each(mine(webCorpus.cases.filter((entry) => entry.source === 'editor')))('$name: the real editor stores it', async (entry) => {
      const { editor, unmount } = await mountEditor(entry.input);
      try {
        expect(sanitizeHtml(editor.getHTML())).toBe(entry.stored);
        touch(editor);
        expect(sanitizeHtml(editor.getHTML())).toBe(entry.storedAfterFirstTransaction);
        // The headless pipeline agrees with the real editor.
        expect(editorStoredForms(entry.input)).toEqual({ stored: entry.stored, storedAfterFirstTransaction: entry.storedAfterFirstTransaction });
      } finally {
        unmount();
      }
    });

    once('stores import cases through the sanitizer alone, and verbatim cases are ones the web cannot store', () => {
      for (const entry of webCorpus.cases) {
        if (entry.source === 'import') expect(importStoredForm(entry.input), entry.name).toBe(entry.stored);
        if (entry.source === 'verbatim') {
          expect(entry.stored, entry.name).toBe(entry.input);
          expect(sanitizeHtml(entry.input), entry.name).not.toBe(entry.input);
        }
      }
    });
  });

  /** Replays an edit case in the real editor and in the headless pipeline. */
  async function replayEdit(entry: WebCase) {
    const { editor, unmount } = await mountEditor(entry.input);
    try {
      const caret = runEditSteps(editor, entry.steps ?? []);
      expect(sanitizeHtml(editor.getHTML())).toBe(entry.storedAfterEdit);
      expect(caret).toEqual(entry.caretAfterEdit);
      expect(editorStoredFormAfter(entry.input, entry.steps ?? [])).toEqual({ stored: entry.storedAfterEdit, caret: entry.caretAfterEdit });
    } finally {
      unmount();
    }
  }

  describe('the edits in web-note-html.json (lists, paste, typing) are what the real editor does', () => {
    const edits = webCorpus.cases.filter((entry) => entry.source === 'edit');

    once('has list edit cases', () => {
      expect(edits.length).toBeGreaterThan(100);
    });

    it.each(mine(edits))('$name', replayEdit);
  });

  describe('the checklist edits in web-note-html.json are what the real editor does', () => {
    const edits = webCorpus.cases.filter((entry) => entry.source === 'checklistEdit');

    once('has checklist cases, each with the checklist button or a box tick', () => {
      expect(edits.length).toBeGreaterThan(30);
      for (const entry of edits) {
        expect(entry.steps?.some((step) => 'check' in step || ('command' in step && step.command === 'taskList')), entry.name).toBe(true);
      }
    });

    it.each(mine(edits))('$name', replayEdit);
  });

  describe('a box tick in the real editor', () => {
    const box = (checked: boolean, text: string) =>
      `<li data-checked="${checked}" data-type="taskItem"><label><input type="checkbox"${checked ? ' checked=""' : ''} disabled=""><span></span></label><div><p>${text}</p></div></li>`;
    const note = `<ul data-type="taskList">${box(false, 'one')}${box(false, 'two')}</ul><p>end</p>`;

    once('ticks only the item clicked, and a second click unticks it', async () => {
      const { editor, unmount } = await mountEditor(note);
      try {
        runEditSteps(editor, [{ check: 1 }]);
        expect(sanitizeHtml(editor.getHTML())).toBe(`<ul data-type="taskList">${box(false, 'one')}${box(true, 'two')}</ul><p>end</p>`);
        runEditSteps(editor, [{ check: 1 }]);
        expect(sanitizeHtml(editor.getHTML())).toBe(note);
      } finally {
        unmount();
      }
    });

    once('is refused for a paragraph that is not in a task item', async () => {
      const { editor, unmount } = await mountEditor(note);
      try {
        expect(() => runEditSteps(editor, [{ check: 2 }])).toThrow(/not a task item/);
        expect(sanitizeHtml(editor.getHTML())).toBe(note);
      } finally {
        unmount();
      }
    });

    once('changes nothing in an editor that is not editable', async () => {
      const { editor, unmount } = await mountEditor(note);
      try {
        editor.setEditable(false);
        runEditSteps(editor, [{ check: 0 }]);
        expect(sanitizeHtml(editor.getHTML())).toBe(note);
      } finally {
        unmount();
      }
    });
  });

  describe('swift-note-html.json: what iOS saves loads unchanged in the web editor', () => {
    once('has cases, with their byte check right', () => {
      expect(swiftCases.length).toBeGreaterThan(100);
      expect(swiftCases.filter((entry) => hasTaskList(entry.html)).length).toBeGreaterThan(100);
      for (const entry of swiftCases) expect(utf8Hex(entry.html), entry.name).toBe(entry.htmlUtf8Hex);
    });

    it.each(mine(swiftCases))('$name', async (entry) => {
      const { editor, onChange, unmount } = await mountEditor(entry.html);
      try {
        if (hasTaskList(entry.html)) {
          // Raw output differs from the stored form only in the checkbox attributes.
          expect(editor.getHTML()).not.toBe(entry.html);
          expect(checkboxStoredForm(editor.getHTML())).toBe(entry.html);
          expect(sanitizeHtml(editor.getHTML())).toBe(entry.html);
          touch(editor);
          expect(checkboxStoredForm(editor.getHTML())).toBe(entry.html);
        } else {
          expect(editor.getHTML()).toBe(entry.html);
          touch(editor);
          expect(editor.getHTML()).toBe(entry.html);
        }
        expect(sanitizeHtml(editor.getHTML())).toBe(entry.html);
        expect(onChange).not.toHaveBeenCalled();
      } finally {
        unmount();
      }
    });
  });
}
