import { createDocument, type Editor } from '@tiptap/react';
import { EditorState } from '@tiptap/pm/state';

/**
 * Replaces the editor's document and starts undo history afresh. Emits no update,
 * so it does not trigger an autosave.
 *
 * Used for text that did not come from the writer's typing here: another note on a
 * switch, or another device's edit to the open note (issue #284). Undo must not
 * reach past it. `addToHistory: false` alone is not enough: an earlier undo step that
 * starts at the very start of the document survives mapping through a whole-document
 * replacement, and undoing it puts the replaced text back.
 *
 * Never use it for the writer's own edits: it removes their undo history.
 */
export function replaceContentWithFreshHistory(editor: Editor, content: string): void {
  // setContent fails only when Tiptap's enableContentCheck rejects the content, and
  // this app does not turn it on. Callers then mark the content as on screen.
  editor.commands.setContent(content, { emitUpdate: false });
  startFreshHistory(editor);
}

/**
 * Applies another device's copy of the open note, keeping the caret where it was.
 *
 * Replaces only the range that differs, so ProseMirror maps the selection through
 * the change: a caret in a list item stays in that item when the other device edited
 * a paragraph above it. Replacing the whole document, as on a note switch, put the
 * caret at the end of the note. Emits no update and starts undo history afresh, as
 * `replaceContentWithFreshHistory` does, and for the same reason (issue #284).
 */
export function applyRemoteContent(editor: Editor, content: string): void {
  const next = createDocument(content, editor.schema, {}, {
    errorOnInvalidContent: editor.options.enableContentCheck,
  });
  const { doc } = editor.state;
  const start = doc.content.findDiffStart(next.content);
  if (start !== null) {
    let { a: endA, b: endB } = doc.content.findDiffEnd(next.content)!;
    // Repeated text can make the two scans overlap. Push both ends past the start.
    const overlap = start - Math.min(endA, endB);
    if (overlap > 0) {
      endA += overlap;
      endB += overlap;
    }
    editor.view.dispatch(
      editor.state.tr
        .replace(start, endA, next.slice(start, endB))
        .setMeta('preventUpdate', true)
        .setMeta('addToHistory', false),
    );
    // A slice that did not fit exactly could leave the structure a little off. The
    // other device's text must land exactly, so fall back to a whole replacement.
    if (!editor.state.doc.eq(next)) {
      editor.commands.setContent(content, { emitUpdate: false });
    }
  }
  startFreshHistory(editor);
}

function startFreshHistory(editor: Editor): void {
  const { doc, plugins, selection } = editor.state;
  editor.view.updateState(EditorState.create({ doc, plugins, selection }));
  // Tell transaction listeners (toolbar undo state, metrics) without changing the
  // document or adding a history entry.
  editor.view.dispatch(editor.state.tr.setMeta('addToHistory', false));
}
