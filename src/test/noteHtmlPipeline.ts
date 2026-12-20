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
 * Only extensions that shape the schema or the HTML are in `noteSchemaExtensions`.
 * Placeholder, FindReplace, CurrentBlock, SlashCommand, SmartTypography and the ArrowUp
 * handler add decorations, keys and input rules, none of which reach `getHTML()` on load.
 * `editorStoredFormAfter` adds SmartTypography and the editor's `handlePaste`, because
 * the typing and paste cases (167-5) need them.
 */

import { Editor, type AnyExtension } from '@tiptap/core';
import { DOMParser as ProseMirrorDOMParser } from '@tiptap/pm/model';
import type { EditorView } from '@tiptap/pm/view';
import StarterKit from '@tiptap/starter-kit';
import TextAlign from '@tiptap/extension-text-align';
import Highlight from '@tiptap/extension-highlight';
import TaskList from '@tiptap/extension-task-list';
import TaskItem from '@tiptap/extension-task-item';
import { SmartTypography } from '../editor/SmartTypography';
import { applyLink, parseLinkAddress, removeLink } from '../editor/linkAddress';
// The corpus script records the popover's address rule for the iOS Link sheet.
export { parseLinkAddress };

import { markdownToHtml } from '../utils/markdownToHtml';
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

/** The marks the toolbar toggles, by their schema names. */
type EditMark = 'bold' | 'italic' | 'underline' | 'strike' | 'code' | 'highlight';

/** One step of an edit, as a writer makes it. */
export type EditStep =
  | { at: EditPoint }
  | { select: [EditPoint, EditPoint] }
  /** `Mod-` is the platform's command key, as Tiptap's keymaps read it (`pressKey`). */
  | { key: 'Enter' | 'Shift-Enter' | 'Backspace' | 'Delete' | 'Tab' | 'Shift-Tab' | 'ArrowRight' | 'ArrowDown' | 'ArrowUp' | 'Mod-b' | 'Mod-i' | 'Mod-u' | 'Mod-e' | 'Mod-Shift-s' | 'Mod-Shift-h' | 'Mod-Shift-b' | 'Mod-Alt-c' | 'Mod-Shift-l' | 'Mod-Shift-e' | 'Mod-Shift-r' | 'Mod-Shift-j' }
  | { type: string }
  | { command: 'bulletList' | 'orderedList' | 'taskList' | 'paragraph' | 'heading1' | 'heading2' | 'heading3' | 'blockquote' | 'codeBlock' | 'horizontalRule' | 'alignCenter' }
  /** A mark button on the toolbar (171-1): Tiptap's `toggle…` command, as `editorCommands.tsx` runs it. */
  | { mark: EditMark }
  /** A click on the box of the task item whose paragraph is textblock n (178-2). */
  | { check: number }
  /**
   * The Link button, then Save link with this address typed in the popover (171-2), as
   * `Editor.tsx` opens it and `LinkPopover.tsx` saves it. An address the popover refuses
   * throws: the corpus records refusals as `linkAddresses` vectors instead.
   */
  | { link: string }
  /** The Link button, then Remove link (171-2). */
  | { unlink: true }
  /** A paste whose clipboard holds this HTML (and plain text the editor does not use). */
  | { pasteHTML: string }
  /** A paste whose clipboard holds only this plain text. */
  | { pasteText: string }
  /** Typed on a keyboard, one character at a time, so input rules (SmartTypography) run. */
  | { typeKeys: string };

/**
 * A copy of `isMarkdownClipboardText` and `handlePaste` in `RichTextEditor.tsx`, which are
 * not exported. The headless editor needs them to paste as the app does. The contract
 * test (`noteHtmlContract.test.tsx`) runs every paste case in the real `RichTextEditor`
 * too and fails if the two disagree.
 */
function isMarkdownClipboardText(text: string): boolean {
  return /(^|\n)\s*(?:#{1,6}\s|>|[-*+]\s|\d+\.\s|```|---\s*$)/m.test(text)
    || /(?:\*\*[^*]+\*\*|~~[^~]+~~|`[^`]+`|\[[^\]]+\]\([^)]+\))/.test(text);
}

function handlePaste(view: EditorView, event: ClipboardEvent): boolean {
  const clipboard = event.clipboardData;
  if (!clipboard || clipboard.getData('text/html').trim()) return false;

  const text = clipboard.getData('text/plain');
  if (!text || !isMarkdownClipboardText(text)) return false;

  event.preventDefault();
  const wrapper = document.createElement('div');
  wrapper.innerHTML = sanitizeHtml(markdownToHtml(text));
  const slice = ProseMirrorDOMParser.fromSchema(view.state.schema).parseSlice(wrapper, {
    preserveWhitespace: true,
  });
  view.dispatch(view.state.tr.replaceSelection(slice).scrollIntoView().setMeta('paste', true));
  return true;
}

/** The paste event a browser gives the editor, with only the data a test needs. */
function clipboardEvent(data: { html?: string; text?: string }): ClipboardEvent {
  const clipboardData = {
    getData: (type: string) => (type === 'text/html' ? data.html ?? '' : type === 'text/plain' ? data.text ?? '' : ''),
  };
  return { clipboardData, preventDefault: () => {} } as unknown as ClipboardEvent;
}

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

/**
 * Clicks the box of the task item whose paragraph is textblock `block`, as a writer
 * does. The click reaches the `<input>` that TaskItem's node view draws, so its own
 * `change` handler makes the edit, in the headless editor and the real one alike.
 */
function clickTaskBox(editor: Editor, block: number): void {
  const paragraph = positionOf(editor, [block, 0]);
  const $paragraph = editor.state.doc.resolve(paragraph);
  const item = $paragraph.node($paragraph.depth - 1);
  if (item.type.name !== 'taskItem') throw new Error(`textblock ${block} is not a task item's paragraph`);
  const dom = editor.view.nodeDOM($paragraph.before($paragraph.depth - 1));
  const box = dom instanceof HTMLElement ? dom.querySelector(':scope > label > input[type="checkbox"]') : null;
  if (!(box instanceof HTMLInputElement)) throw new Error(`no box for textblock ${block}`);
  // A click on a box outside the document flips it but fires no `change` (HTML's
  // checkbox activation behaviour), so TaskItem would never hear it.
  if (!box.isConnected) throw new Error('the editor is not in the document, so a click on a box does nothing');
  box.click();
}

/**
 * What the Link button does before the popover shows (`openLinkPopover` in `Editor.tsx`):
 * a caret or selection that starts in a link widens to the whole link. The popover then
 * keeps that selection and whether it is in a link.
 */
function openLinkPopover(editor: Editor): { selection: { from: number; to: number }; hadLink: boolean } {
  editor.chain().extendMarkRange('link').run();
  const { from, to } = editor.state.selection;
  return { selection: { from, to }, hadLink: editor.isActive('link') };
}

/** How prosemirror-keymap reads `Mod`: Command on a Mac (Node's own `navigator`), Control elsewhere (jsdom's). */
const modIsMeta = typeof navigator !== 'undefined' && /Mac|iP(hone|[oa]d)/.test(navigator.platform);

function pressKey(editor: Editor, key: string): void {
  const parts = key.split('-');
  const name = parts[parts.length - 1];
  const modifiers = new Set(parts.slice(0, -1));
  const event = new KeyboardEvent('keydown', {
    key: name,
    shiftKey: modifiers.has('Shift'),
    ctrlKey: modifiers.has('Mod') && !modIsMeta,
    metaKey: modifiers.has('Mod') && modIsMeta,
    bubbles: true,
    cancelable: true,
  });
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
 * toolbar runs them (`src/editor/editorCommands.tsx`); a box is ticked by a click on
 * it. Returns where the caret ends.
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
    } else if ('check' in step) {
      clickTaskBox(editor, step.check);
    } else if ('link' in step) {
      const { selection, hadLink } = openLinkPopover(editor);
      const address = parseLinkAddress(step.link);
      if (!address) throw new Error(`the popover refuses ${JSON.stringify(step.link)}`);
      applyLink(editor, selection, hadLink, address);
    } else if ('unlink' in step) {
      const { selection, hadLink } = openLinkPopover(editor);
      if (!hadLink) throw new Error('Remove link shows only when the caret is in a link');
      removeLink(editor, selection);
    } else if ('mark' in step) {
      const chain = editor.chain().focus();
      switch (step.mark) {
        case 'bold': chain.toggleBold().run(); break;
        case 'italic': chain.toggleItalic().run(); break;
        case 'underline': chain.toggleUnderline().run(); break;
        case 'strike': chain.toggleStrike().run(); break;
        case 'code': chain.toggleCode().run(); break;
        case 'highlight': chain.toggleHighlight().run(); break;
      }
    } else if ('pasteHTML' in step) {
      editor.view.pasteHTML(step.pasteHTML, clipboardEvent({ html: step.pasteHTML }));
    } else if ('pasteText' in step) {
      editor.view.pasteText(step.pasteText, clipboardEvent({ text: step.pasteText }));
    } else if ('typeKeys' in step) {
      // As the browser's text input: ProseMirror offers each character to
      // `handleTextInput` (where input rules run) before inserting it itself.
      for (const character of Array.from(step.typeKeys)) {
        const { view } = editor;
        const { from, to } = view.state.selection;
        const insert = () => view.state.tr.insertText(character, from, to);
        if (!view.someProp('handleTextInput', (handler) => handler(view, from, to, character, insert))) {
          view.dispatch(insert());
        }
      }
    } else {
      const chain = editor.chain().focus();
      switch (step.command) {
        case 'bulletList': chain.toggleBulletList().run(); break;
        case 'orderedList': chain.toggleOrderedList().run(); break;
        case 'taskList': chain.toggleTaskList().run(); break;
        case 'paragraph': chain.setParagraph().run(); break;
        case 'heading1': chain.toggleHeading({ level: 1 }).run(); break;
        case 'heading2': chain.toggleHeading({ level: 2 }).run(); break;
        case 'heading3': chain.toggleHeading({ level: 3 }).run(); break;
        // The Quote, Code block and Divider commands (171-3), as `editorCommands.tsx` runs them.
        case 'blockquote': chain.toggleBlockquote().run(); break;
        case 'codeBlock': chain.toggleCodeBlock().run(); break;
        case 'horizontalRule': chain.setHorizontalRule().run(); break;
        // Align center (171-4), the one alignment `editorCommands.tsx` lists: a toggle.
        case 'alignCenter':
          if (editor.isActive({ textAlign: 'center' })) chain.unsetTextAlign().run();
          else chain.setTextAlign('center').run();
          break;
      }
    }
  }
  return pointOf(editor, editor.state.selection.head);
}

/** Loads `input` in a headless editor, makes the edit, and returns what the web would store. */
export function editorStoredFormAfter(input: string, steps: EditStep[]): { stored: string; caret: EditPoint } {
  // In the document, so a click on a task box fires `change` (see `clickTaskBox`).
  const element = document.body.appendChild(document.createElement('div'));
  const editor = new Editor({
    element,
    // SmartTypography adds input rules only; the schema is unchanged.
    extensions: [...noteSchemaExtensions(), SmartTypography],
    content: input,
    editorProps: { handlePaste },
  });
  try {
    const caret = runEditSteps(editor, steps);
    return { stored: toStoredForm(editor.getHTML()), caret };
  } finally {
    editor.destroy();
    element.remove();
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
