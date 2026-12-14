/**
 * The web's save pipeline for a note body, without React: Tiptap with the schema the
 * app's editor builds, then `getHTML()`, `validateNoteContentLength` and `sanitizeHtml`,
 * as `createEncryptedNote` and `updateEncryptedNote` run them before encrypting.
 *
 * Used by `scripts/note-html-corpus.mjs` to write the iOS corpus, and by
 * `src/components/noteHtmlContract.test.tsx`, which checks that these extensions give the
 * same schema and the same HTML as the real `RichTextEditor`. If the editor's extension
 * list changes, that test fails until this list matches it.
 *
 * Only extensions that shape the schema or the HTML are here. Placeholder, FindReplace,
 * CurrentBlock, SlashCommand, SmartTypography and the ArrowUp handler add decorations,
 * keys and input rules, none of which reach `getHTML()`.
 */

import { Editor, type AnyExtension } from '@tiptap/core';
import StarterKit from '@tiptap/starter-kit';
import TextAlign from '@tiptap/extension-text-align';
import Highlight from '@tiptap/extension-highlight';
import TaskList from '@tiptap/extension-task-list';
import TaskItem from '@tiptap/extension-task-item';
import { sanitizeHtml } from '../utils/sanitize';
import { validateNoteContentLength } from '../utils/validation';

/** The schema extensions of `RichTextEditor`, configured as it configures them. */
export function noteSchemaExtensions(): AnyExtension[] {
  return [
    StarterKit.configure({
      link: { openOnClick: false },
      heading: { levels: [1, 2, 3] },
    }),
    TextAlign.configure({ types: ['heading', 'paragraph'] }),
    Highlight.configure({ multicolor: false }),
    TaskList,
    TaskItem.configure({ nested: true }),
  ];
}

/** What the web stores for HTML that has just come out of the editor. */
function toStoredForm(editorHtml: string): string {
  validateNoteContentLength(editorHtml);
  return sanitizeHtml(editorHtml);
}

export interface EditorStoredForms {
  /** Loaded, then saved with no transaction: `getHTML()` straight after load. */
  stored: string;
  /**
   * Saved after the first transaction, which is what the web autosaves. StarterKit's
   * TrailingNode appends an empty paragraph to a document that ends in anything else.
   */
  storedAfterFirstTransaction: string;
}

/** Loads `input` in a headless editor and returns what the web would store. */
export function editorStoredForms(input: string): EditorStoredForms {
  const editor = new Editor({
    element: document.createElement('div'),
    extensions: noteSchemaExtensions(),
    content: input,
  });
  try {
    const stored = toStoredForm(editor.getHTML());
    editor.view.dispatch(editor.state.tr.setMeta('noteHtmlPipeline', 'first transaction'));
    const storedAfterFirstTransaction = toStoredForm(editor.getHTML());
    return { stored, storedAfterFirstTransaction };
  } finally {
    editor.destroy();
  }
}

/** What an import stores: the sanitizer alone, with no editor in between. */
export function importStoredForm(input: string): string {
  return toStoredForm(input);
}
