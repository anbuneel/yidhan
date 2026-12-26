/**
 * The real `RichTextEditor`, mounted for the note HTML contract tests
 * (`noteHtmlContractSuite.tsx` for iOS, `kotlinNoteHtml.test.tsx` for Android).
 */

import { render, waitFor } from '@testing-library/react';
import { expect, vi } from 'vitest';
import type { Editor } from '@tiptap/react';
import { TextSelection } from '@tiptap/pm/state';
import { RichTextEditor } from '../components/RichTextEditor';

export async function mountEditor(content: string) {
  const ready = vi.fn<(editor: Editor) => void>();
  const onChange = vi.fn<(html: string) => void>();
  const view = render(<RichTextEditor content={content} onChange={onChange} onEditorReady={ready} />);
  await waitFor(() => expect(ready).toHaveBeenCalled());
  return { editor: ready.mock.calls[0][0], onChange, unmount: view.unmount };
}

/** A transaction with no edit, then a caret move to the end: what opening a note does. */
export function touch(editor: Editor): void {
  editor.view.dispatch(editor.state.tr.setMeta('noteHtmlContract', 'no edit'));
  editor.view.dispatch(editor.state.tr.setSelection(TextSelection.atEnd(editor.state.doc)));
}

/**
 * `sanitizeHtml` rewrites a task item's checkbox: Tiptap writes `checked="checked"` and no
 * `disabled`, the stored form has `checked=""` and `disabled=""`. So for a task list the
 * raw `getHTML()` never equals the stored form, on the web's own notes too, and those
 * cases compare after sanitizing. This is the only rewrite allowed; the test checks it.
 */
export function checkboxStoredForm(raw: string): string {
  return raw
    .replaceAll('<input type="checkbox" checked="checked">', '<input type="checkbox" checked="" disabled="">')
    .replaceAll('<input type="checkbox">', '<input type="checkbox" disabled="">');
}
