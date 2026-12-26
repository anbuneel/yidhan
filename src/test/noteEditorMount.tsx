/**
 * The real `RichTextEditor`, mounted for the note HTML contract tests
 * (`noteHtmlContract.test.tsx` for iOS, `kotlinNoteHtml.test.tsx` for Android).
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
