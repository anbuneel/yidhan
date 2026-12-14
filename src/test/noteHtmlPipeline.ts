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

/**
 * A place in the document as both editors can name it: the index of a textblock (a
 * paragraph, a heading, or a list item's paragraph, in document order) and an offset
 * inside it, where a character is one UTF-16 unit and a hard break is one. The iOS
 * editor holds one paragraph per textblock, so it finds the same place.
 */
export type EditPoint = [block: number, offset: number];

/** One step of an edit, as a writer makes it. */
export type EditStep =
  | { at: EditPoint }
  | { select: [EditPoint, EditPoint] }
  | { key: 'Enter' | 'Backspace' | 'Delete' | 'Tab' | 'Shift-Tab' }
  | { type: string }
  | { command: 'bulletList' | 'orderedList' | 'paragraph' | 'heading1' | 'heading2' | 'heading3' };

function positionOf(editor: Editor, [block, offset]: EditPoint): number {
  let index = 0;
  let found = -1;
  editor.state.doc.descendants((node, pos) => {
    if (found >= 0) return false;
    if (!node.isTextblock) return true;
    if (index === block) found = pos + 1 + offset;
    index += 1;
    return false;
  });
  if (found < 0) throw new Error(`no textblock ${block}`);
  return found;
}

function pressKey(editor: Editor, key: string): void {
  const [modifier, name] = key.startsWith('Shift-') ? ['shift', key.slice(6)] : ['', key];
  const event = new KeyboardEvent('keydown', { key: name, shiftKey: modifier === 'shift', bubbles: true, cancelable: true });
  const handled = editor.view.someProp('handleKeyDown', (handler) => handler(editor.view, event));
  // ProseMirror's own Backspace and Delete fall back to the browser, which deletes one
  // character. No browser here, so do what it would.
  if (!handled && (name === 'Backspace' || name === 'Delete')) {
    const { from, to, empty } = editor.state.selection;
    if (!empty) editor.view.dispatch(editor.state.tr.deleteSelection());
    else if (name === 'Backspace' && from > 0) editor.view.dispatch(editor.state.tr.delete(from - 1, to));
    else if (name === 'Delete') editor.view.dispatch(editor.state.tr.delete(from, from + 1));
  }
}

/**
 * Makes an edit in a loaded editor, as a writer would. The keys run through the
 * editor's real keymaps (StarterKit's list keymap included); commands run as the
 * toolbar runs them (`src/editor/editorCommands.tsx`). Returns where the caret ends.
 */
export function runEditSteps(editor: Editor, steps: EditStep[]): EditPoint {
  for (const step of steps) {
    if ('at' in step) {
      editor.commands.setTextSelection(positionOf(editor, step.at));
    } else if ('select' in step) {
      editor.commands.setTextSelection({ from: positionOf(editor, step.select[0]), to: positionOf(editor, step.select[1]) });
    } else if ('key' in step) {
      pressKey(editor, step.key);
    } else if ('type' in step) {
      editor.view.dispatch(editor.state.tr.insertText(step.type));
    } else {
      const chain = editor.chain().focus();
      switch (step.command) {
        case 'bulletList': chain.toggleBulletList().run(); break;
        case 'orderedList': chain.toggleOrderedList().run(); break;
        case 'paragraph': chain.setParagraph().run(); break;
        case 'heading1': chain.toggleHeading({ level: 1 }).run(); break;
        case 'heading2': chain.toggleHeading({ level: 2 }).run(); break;
        case 'heading3': chain.toggleHeading({ level: 3 }).run(); break;
      }
    }
  }
  return pointOf(editor, editor.state.selection.head);
}

/** Loads `input` in a headless editor, makes the edit, and returns what the web would store. */
export function editorStoredFormAfter(input: string, steps: EditStep[]): { stored: string; caret: EditPoint } {
  const editor = new Editor({
    element: document.createElement('div'),
    extensions: noteSchemaExtensions(),
    content: input,
  });
  try {
    const caret = runEditSteps(editor, steps);
    return { stored: toStoredForm(editor.getHTML()), caret };
  } finally {
    editor.destroy();
  }
}

function pointOf(editor: Editor, position: number): EditPoint {
  let index = 0;
  let point: EditPoint | null = null;
  editor.state.doc.descendants((node, pos) => {
    if (point) return false;
    if (!node.isTextblock) return true;
    if (position >= pos + 1 && position <= pos + 1 + node.content.size) point = [index, position - pos - 1];
    index += 1;
    return false;
  });
  if (!point) throw new Error(`position ${position} is not in a textblock`);
  return point;
}

/** What an import stores: the sanitizer alone, with no editor in between. */
export function importStoredForm(input: string): string {
  return toStoredForm(input);
}
