import { fireEvent, render, waitFor } from '@testing-library/react';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import type { Editor } from '@tiptap/react';
import { RichTextEditor } from './RichTextEditor';

function typeThroughEditor(editor: Editor, text: string): void {
  for (const character of text) {
    const { from, to } = editor.state.selection;
    let handled = false;
    editor.view.someProp('handleTextInput', (handler) => {
      if (handler(editor.view, from, to, character)) {
        handled = true;
        return true;
      }
      return false;
    });
    if (!handled) editor.view.dispatch(editor.state.tr.insertText(character, from, to));
  }
}

describe('RichTextEditor extensions', () => {
  beforeEach(() => localStorage.clear());

  it('registers Underline once without a duplicate-name console warning', async () => {
    const warn = vi.spyOn(console, 'warn').mockImplementation(() => {});
    const ready = vi.fn<(editor: Editor) => void>();
    try {
      const view = render(<RichTextEditor content="<p><u>Underlined</u></p>" onChange={vi.fn()} onEditorReady={ready} />);
      await waitFor(() => expect(ready).toHaveBeenCalled());
      const editor = ready.mock.calls[0][0];
      expect(editor.extensionManager.extensions.filter(extension => extension.name === 'underline')).toHaveLength(1);
      expect(editor.extensionManager.extensions.find(extension => extension.name === 'link')?.options.openOnClick).toBe(false);
      expect(editor.getHTML()).toContain('<u>Underlined</u>');
      expect(warn.mock.calls.flat().join(' ')).not.toMatch(/duplicate extension names/i);
      view.unmount();
    } finally {
      warn.mockRestore();
    }
  });

  it('names the editing surface as a multiline text box', async () => {
    const view = render(<RichTextEditor content="<p></p>" onChange={vi.fn()} />);
    const body = await view.findByRole('textbox', { name: 'Note body' });
    expect(body).toHaveAttribute('aria-multiline', 'true');
    expect(body).toHaveClass('ProseMirror');
  });

  it('turns on the browser spellcheck in the reader\'s language, and drops the dead prose-editor class', async () => {
    const language = vi.spyOn(navigator, 'language', 'get').mockReturnValue('fr-FR');
    try {
      const view = render(<RichTextEditor content="<p></p>" onChange={vi.fn()} />);
      const body = await view.findByRole('textbox', { name: 'Note body' });
      expect(body).toHaveAttribute('spellcheck', 'true');
      expect(body).toHaveAttribute('lang', 'fr-FR');
      expect(body).not.toHaveClass('prose-editor');
      view.unmount();
    } finally {
      language.mockRestore();
    }
  });

  it('falls back to English when the browser names no language', async () => {
    const language = vi.spyOn(navigator, 'language', 'get').mockReturnValue('');
    try {
      const view = render(<RichTextEditor content="<p></p>" onChange={vi.fn()} />);
      const body = await view.findByRole('textbox', { name: 'Note body' });
      expect(body).toHaveAttribute('lang', 'en');
      view.unmount();
    } finally {
      language.mockRestore();
    }
  });

  it('converts plain-text Markdown paste while leaving HTML clipboard content to the browser', async () => {
    const ready = vi.fn<(editor: Editor) => void>();
    render(<RichTextEditor content="<p></p>" onChange={vi.fn()} onEditorReady={ready} />);
    await waitFor(() => expect(ready).toHaveBeenCalled());
    const editor = ready.mock.calls[0][0];

    fireEvent.paste(editor.view.dom, {
      clipboardData: {
        getData: (type: string) => type === 'text/plain' ? '## Heading' : '',
      },
    });
    expect(editor.getHTML()).toContain('<h2>Heading</h2>');

    const preventDefault = vi.fn();
    const handled = editor.options.editorProps.handlePaste?.(
      editor.view,
      { clipboardData: { getData: (type: string) => type === 'text/html' ? '<strong>Heading</strong>' : '## Heading' }, preventDefault } as unknown as ClipboardEvent,
      editor.state.selection.content(),
    );
    expect(handled).toBe(false);
    expect(preventDefault).not.toHaveBeenCalled();
  });

  it('shapes quotes, dashes, and ellipses when enabled and keeps code blocks literal', async () => {
    const ready = vi.fn<(editor: Editor) => void>();
    render(<RichTextEditor content="<p></p>" onChange={vi.fn()} onEditorReady={ready} />);
    await waitFor(() => expect(ready).toHaveBeenCalled());
    const editor = ready.mock.calls[0][0];
    editor.commands.focus('end', { scrollIntoView: false });
    typeThroughEditor(editor, '"Hello"--...');
    expect(editor.getText()).toBe('“Hello”—…');

    editor.commands.setContent('<pre><code>seed</code></pre>');
    editor.commands.setTextSelection(5);
    typeThroughEditor(editor, '--...');
    expect(editor.getText().trim()).toBe('seed--...');

    editor.commands.setContent('<p><code>seed</code></p>');
    editor.commands.setTextSelection(5);
    typeThroughEditor(editor, '--...');
    expect(editor.getText().trim()).toBe('seed--...');
  });

  it('keeps smart punctuation literal after the setting is disabled', async () => {
    const ready = vi.fn<(editor: Editor) => void>();
    render(<RichTextEditor content="<p></p>" onChange={vi.fn()} onEditorReady={ready} />);
    await waitFor(() => expect(ready).toHaveBeenCalled());
    const editor = ready.mock.calls[0][0];
    editor.commands.setSmartTypography(false);
    editor.commands.focus('end', { scrollIntoView: false });
    typeThroughEditor(editor, '"Hello"--...');
    expect(editor.getText()).toBe('"Hello"--...');
    expect(localStorage.getItem('yidhan:editor:smart-typography')).toBe('false');
  });

  it('clears undo history when switching notes without emitting an update', async () => {
    const onChange = vi.fn();
    const ready = vi.fn<(editor: Editor) => void>();
    const view = render(
      <RichTextEditor noteId="note-a" content="<p>Alpha</p>" onChange={onChange} onEditorReady={ready} />,
    );
    await waitFor(() => expect(ready).toHaveBeenCalled());
    const editor = ready.mock.calls[0][0];

    editor.commands.focus('end', { scrollIntoView: false });
    typeThroughEditor(editor, ' edited');
    expect(editor.getText()).toBe('Alpha edited');
    expect(editor.can().undo()).toBe(true);

    onChange.mockClear();
    const onTransaction = vi.fn();
    editor.on('transaction', onTransaction);

    view.rerender(
      <RichTextEditor noteId="note-b" content="<p>Beta</p>" onChange={onChange} onEditorReady={ready} />,
    );

    expect(editor.getText()).toBe('Beta');
    expect(onChange).not.toHaveBeenCalled();
    expect(editor.can().undo()).toBe(false);
    expect(onTransaction).toHaveBeenCalled();

    editor.commands.undo();
    expect(editor.getText()).toBe('Beta');
    expect(onChange).not.toHaveBeenCalled();

    // Editing note B and undoing twice must stop at Beta and never leak Alpha.
    editor.commands.focus('end', { scrollIntoView: false });
    typeThroughEditor(editor, ' two');
    expect(editor.getText()).toBe('Beta two');
    editor.commands.undo();
    expect(editor.getText()).toBe('Beta');
    editor.commands.undo();
    expect(editor.getText()).toBe('Beta');
  });

  it('keeps undo working inside one note after an autosave updates props', async () => {
    const onChange = vi.fn();
    const ready = vi.fn<(editor: Editor) => void>();
    const view = render(
      <RichTextEditor noteId="note-a" content="<p>Alpha</p>" onChange={onChange} onEditorReady={ready} />,
    );
    await waitFor(() => expect(ready).toHaveBeenCalled());
    const editor = ready.mock.calls[0][0];

    editor.commands.focus('end', { scrollIntoView: false });
    typeThroughEditor(editor, ' edited');
    expect(editor.getText()).toBe('Alpha edited');

    // Simulate autosave echoing the saved HTML back on the same noteId.
    view.rerender(
      <RichTextEditor noteId="note-a" content="<p>Alpha edited</p>" onChange={onChange} onEditorReady={ready} />,
    );

    expect(editor.can().undo()).toBe(true);
    editor.commands.undo();
    expect(editor.getText()).toBe('Alpha');
  });

  it('shows one still placeholder, and updates it when switching between empty and populated notes', async () => {
    const ready = vi.fn<(editor: Editor) => void>();
    const view = render(
      <RichTextEditor noteId="note-empty" content="<p></p>" onChange={vi.fn()} onEditorReady={ready} />,
    );
    await waitFor(() => expect(ready).toHaveBeenCalled());

    expect(view.container.querySelector('.editor-placeholder')).toBeInTheDocument();

    view.rerender(
      <RichTextEditor noteId="note-full" content="<p>Populated note</p>" onChange={vi.fn()} onEditorReady={ready} />,
    );
    await waitFor(() => {
      expect(view.container.querySelector('.editor-placeholder')).not.toBeInTheDocument();
    });

    view.rerender(
      <RichTextEditor noteId="note-empty-2" content="<p></p>" onChange={vi.fn()} onEditorReady={ready} />,
    );
    await waitFor(() => {
      expect(view.container.querySelector('.editor-placeholder')).toBeInTheDocument();
    });
  });
});

/** Let the editor's focus frame run. */
async function nextFrame(): Promise<void> {
  await new Promise<void>((resolve) => requestAnimationFrame(() => resolve()));
  await new Promise<void>((resolve) => requestAnimationFrame(() => resolve()));
}

async function renderReady(props: Partial<React.ComponentProps<typeof RichTextEditor>> & { noteId: string }) {
  const ready = vi.fn<(editor: Editor) => void>();
  const onChange = vi.fn();
  const view = render(<RichTextEditor content="<p></p>" onChange={onChange} onEditorReady={ready} {...props} />);
  await waitFor(() => expect(ready).toHaveBeenCalled());
  return { view, editor: ready.mock.calls[0][0], onChange };
}

describe('RichTextEditor focus on open', () => {
  // Focusing scrolls the caret into view, which measures a Range. jsdom has no layout.
  const rangeProto = Range.prototype as unknown as Record<string, unknown>;
  const originalRects = rangeProto.getClientRects;
  const originalBox = rangeProto.getBoundingClientRect;
  beforeEach(() => {
    localStorage.clear();
    (document.activeElement as HTMLElement | null)?.blur?.();
    rangeProto.getClientRects = () => [];
    rangeProto.getBoundingClientRect = () => new DOMRect(0, 0, 0, 0);
  });
  afterEach(() => {
    rangeProto.getClientRects = originalRects;
    rangeProto.getBoundingClientRect = originalBox;
  });

  it('puts the caret in an empty body, and focus alone writes nothing', async () => {
    const { editor, onChange } = await renderReady({ noteId: 'focus-blank', autoFocus: true });
    await waitFor(() => expect(editor.view.dom).toHaveFocus());
    expect(editor.state.selection.from).toBe(1);
    await nextFrame();
    expect(onChange).not.toHaveBeenCalled();
  });

  it('puts the caret at the end of a note with content, not the start', async () => {
    const { editor } = await renderReady({ noteId: 'focus-full', autoFocus: true, content: '<p>First</p><p>Last line</p>' });
    await waitFor(() => expect(editor.view.dom).toHaveFocus());
    expect(editor.state.selection.from).toBe(editor.state.doc.content.size - 1);
  });

  it('does not focus without autoFocus', async () => {
    const { editor } = await renderReady({ noteId: 'focus-off', autoFocus: false });
    await nextFrame();
    expect(editor.view.dom).not.toHaveFocus();
  });

  it('does not take focus from another field, such as the title', async () => {
    const title = document.createElement('textarea');
    document.body.appendChild(title);
    title.focus();
    try {
      const { editor } = await renderReady({ noteId: 'focus-title', autoFocus: true });
      await nextFrame();
      expect(title).toHaveFocus();
      expect(editor.view.dom).not.toHaveFocus();
    } finally {
      title.remove();
    }
  });

  it('does not take focus from an open dialog', async () => {
    const dialog = document.createElement('div');
    dialog.setAttribute('role', 'dialog');
    const button = document.createElement('button');
    dialog.appendChild(button);
    document.body.appendChild(dialog);
    button.focus();
    try {
      const { editor } = await renderReady({ noteId: 'focus-dialog', autoFocus: true });
      await nextFrame();
      expect(button).toHaveFocus();
      expect(editor.view.dom).not.toHaveFocus();
    } finally {
      dialog.remove();
    }
  });

  it('does not steal focus back on a remount of the same note while the title is in use', async () => {
    // Words, so the first open records a caret position the remount would restore.
    const first = await renderReady({ noteId: 'focus-remount', autoFocus: true, content: '<p>Words</p>' });
    await waitFor(() => expect(first.editor.view.dom).toHaveFocus());
    first.view.unmount();

    const title = document.createElement('textarea');
    document.body.appendChild(title);
    title.focus();
    try {
      const second = await renderReady({ noteId: 'focus-remount', autoFocus: true, content: '<p>Words</p>' });
      await nextFrame();
      expect(title).toHaveFocus();
      expect(second.editor.view.dom).not.toHaveFocus();
    } finally {
      title.remove();
    }
  });
});

describe('RichTextEditor ArrowUp to the title', () => {
  beforeEach(() => localStorage.clear());

  // jsdom has no layout, and the gap cursor plugin measures lines before our key
  // handler runs. Report every line as the top line; position checks do the rest.
  async function renderWithLines(props: Parameters<typeof renderReady>[0]) {
    const result = await renderReady(props);
    vi.spyOn(result.editor.view, 'endOfTextblock').mockReturnValue(true);
    return result;
  }

  it('hands ArrowUp at the very start of the body to the title', async () => {
    const onArrowUpAtTop = vi.fn(() => true);
    const { editor } = await renderWithLines({ noteId: 'up-start', content: '<p>Alpha</p><p>Beta</p>', onArrowUpAtTop });
    editor.commands.setTextSelection(1);
    fireEvent.keyDown(editor.view.dom, { key: 'ArrowUp' });
    expect(onArrowUpAtTop).toHaveBeenCalledTimes(1);
  });

  it('leaves ArrowUp alone below the first line, with a selection, or with a modifier', async () => {
    const onArrowUpAtTop = vi.fn(() => true);
    const { editor } = await renderWithLines({ noteId: 'up-other', content: '<p>Alpha</p><p>Beta</p>', onArrowUpAtTop });
    // Start of the second paragraph.
    editor.commands.setTextSelection(8);
    fireEvent.keyDown(editor.view.dom, { key: 'ArrowUp' });
    // A selection that starts at the top.
    editor.commands.setTextSelection({ from: 1, to: 4 });
    fireEvent.keyDown(editor.view.dom, { key: 'ArrowUp' });
    // Shift+ArrowUp extends a selection; it does not leave the body.
    editor.commands.setTextSelection(1);
    fireEvent.keyDown(editor.view.dom, { key: 'ArrowUp', shiftKey: true });
    expect(onArrowUpAtTop).not.toHaveBeenCalled();
  });

  it('does nothing at the start when no handler is given', async () => {
    const { editor } = await renderWithLines({ noteId: 'up-none', content: '<p>Alpha</p>' });
    editor.commands.setTextSelection(1);
    expect(() => fireEvent.keyDown(editor.view.dom, { key: 'ArrowUp' })).not.toThrow();
    expect(editor.state.selection.from).toBe(1);
  });
});
