import { useEffect, useState } from 'react';
import type { DerivedKeys } from '../lib/encryption';
import { VaultLockedSaveError } from '../utils/saveErrors';
import { describe, it, expect, vi, beforeEach, afterEach } from 'vitest';
import { render, screen, fireEvent, waitFor, act, within } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import toast from 'react-hot-toast';
import { Editor } from './Editor';
import { resetNoteSaveQueue } from '../stores/noteSaveQueue';
import { resetHeldSaves } from '../stores/heldSaves';
import { createMockNote, createMockTag } from '../test/factories';
import { useAuth } from '../contexts/AuthContext';
import * as exportImport from '../utils/exportImport';
import * as noteClipboard from '../utils/noteClipboard';

const keyboardEditor = vi.hoisted(() => ({
  commands: { focus: vi.fn(), setContent: vi.fn() },
  isFocused: false,
  // Tests that need key events from inside the note point this at the fake editor.
  view: { dom: document.createElement('div') as Element },
  state: { selection: { empty: true, from: 1, to: 1 } },
  chain: vi.fn(() => {
    const chain = {
      extendMarkRange: vi.fn(() => chain),
      setMeta: vi.fn(() => chain),
      setContent: vi.fn(() => chain),
      run: vi.fn(),
    };
    return chain;
  }),
}));
const editorReadyControl = vi.hoisted(() => ({ current: true }));
const keepMock = vi.hoisted(() => ({ keepReleasedDraft: vi.fn() }));
vi.mock('../utils/keepReleasedDraft', () => keepMock);
// The real helper rebuilds ProseMirror state, which the fake editor below cannot do.
// Editor.remoteUndo.test.tsx runs it against the real Tiptap editor.
const historyMock = vi.hoisted(() => ({ replaceContentWithFreshHistory: vi.fn(), applyRemoteContent: vi.fn() }));
vi.mock('../utils/editorHistory', () => historyMock);

// Mock dependencies
vi.mock('../contexts/AuthContext', () => ({
  useAuth: vi.fn(),
}));

// The last props the body received, for focus-on-open checks.
const richTextProps = vi.hoisted(() => ({ current: null as null | { autoFocus?: boolean; onArrowUpAtTop?: () => boolean } }));
vi.mock('./RichTextEditor', () => ({
  RichTextEditor: ({ content, onChange, onBlur, onEditorReady, autoFocus, onArrowUpAtTop }: { content: string; onChange: (c: string) => void; onBlur: () => void; onEditorReady: (editor: unknown) => void; autoFocus?: boolean; onArrowUpAtTop?: () => boolean }) => {
    richTextProps.current = { autoFocus, onArrowUpAtTop };
    return (
    <div data-testid="rich-text-editor" onBlur={onBlur} ref={() => {
      if (editorReadyControl.current) onEditorReady(keyboardEditor);
    }}>
      <textarea
        data-testid="editor-content"
        value={content}
        onChange={(e) => onChange(e.target.value)}
      />
    </div>
    );
  },
}));

vi.mock('./EditorSidebar', () => ({ EditorSidebar: () => null }));

vi.mock('./EditorToolbar', () => ({
  EditorToolbar: () => <div data-testid="editor-toolbar">Toolbar</div>,
}));

vi.mock('./FindReplacePanel', () => ({
  FindReplacePanel: ({ onClose }: { onClose: () => void }) => (
    <section aria-label="Find and replace"><button type="button" onClick={onClose}>Close find</button></section>
  ),
}));

vi.mock('./LinkPopover', () => ({
  LinkPopover: () => <section role="dialog" aria-label="Edit link" />,
}));

vi.mock('./TagSelector', () => ({
  TagSelector: ({ onCreateTag }: { onCreateTag?: () => void }) => (
    <div data-testid="tag-selector">
      {onCreateTag && <button type="button" onClick={onCreateTag}>Create tag</button>}
    </div>
  ),
}));

vi.mock('./WhisperBack', () => ({
  WhisperBack: () => (
    <button data-testid="whisper-back">Scroll to top</button>
  ),
}));

vi.mock('./ShareModal', () => ({
  ShareModal: ({ isOpen, onClose }: { isOpen: boolean; onClose: () => void }) =>
    isOpen ? <div data-testid="share-modal"><button type="button" onClick={onClose}>Close</button></div> : null,
}));

vi.mock('./HeaderShell', () => ({
  HeaderShell: ({
    onThemeToggle,
    leftContent,
    rightActions,
    center,
  }: {
    theme: string;
    onThemeToggle: () => void;
    leftContent?: React.ReactNode;
    rightActions?: React.ReactNode;
    center?: React.ReactNode;
  }) => (
    <div data-testid="header-shell">
      <div data-testid="header-left">{leftContent}</div>
      <button type="button" onClick={onThemeToggle}>Toggle Theme</button>
      <div data-testid="header-center">{center}</div>
      <div data-testid="header-right">{rightActions}</div>
    </div>
  ),
}));

// Mock export/import utilities
vi.mock('../utils/exportImport', () => ({
  exportNoteToMarkdown: vi.fn().mockReturnValue('# Test'),
  getSanitizedFilename: vi.fn().mockReturnValue('test'),
  downloadFile: vi.fn(),
}));
vi.mock('../utils/noteClipboard', () => ({
  copyNoteToClipboard: vi.fn().mockResolvedValue(undefined),
  copyNoteWithFormatting: vi.fn().mockResolvedValue(undefined),
}));

// As NoteEditorView renders it: one Editor per note (issue #288), so a switch remounts.
function KeyedEditor(props: React.ComponentProps<typeof Editor>) {
  return <Editor key={props.note.id} {...props} />;
}

// Delete lives in the Note actions menu, as its last item.
async function chooseDelete(user: ReturnType<typeof userEvent.setup>) {
  await user.click(screen.getByRole('button', { name: 'Note actions' }));
  await user.click(screen.getByRole('menuitem', { name: 'Delete note' }));
}

describe('Editor', () => {
  const mockNote = createMockNote({
    id: 'note-123',
    title: 'Test Note',
    content: '<p>Test content</p>',
    tags: [createMockTag({ id: 'tag-1', name: 'Work' })],
  });

  const mockTags = [
    createMockTag({ id: 'tag-1', name: 'Work' }),
    createMockTag({ id: 'tag-2', name: 'Personal' }),
  ];

  const defaultProps = {
    note: mockNote,
    tags: mockTags,
    userId: 'user-123',
    onBack: vi.fn(),
    onRequestSearch: vi.fn(),
    onUpdate: vi.fn().mockResolvedValue(undefined),
    onDelete: vi.fn(),
    onToggleTag: vi.fn(),
    onCreateTag: vi.fn(),
    theme: 'dark' as const,
    onThemeToggle: vi.fn(),
    onSettingsClick: vi.fn(),
  };

  // Resume chip: seeded straight into localStorage, which is what
  // getEditorPosition reads. Positions above RESUME_SCROLL_THRESHOLD_PX (400)
  // are the ones that offer to resume.
  function seedPositions(entries: Record<string, number>) {
    const now = Date.now();
    localStorage.setItem(
      'yidhan-editor-positions',
      JSON.stringify(
        Object.fromEntries(
          Object.entries(entries).map(([id, scroll]) => [id, { scroll, cursor: { from: 0, to: 0 }, updatedAt: now }])
        )
      )
    );
  }

  describe('resume chip across rapid note switches', () => {
    it('follows the note being shown rather than the note it was opened for', () => {
      seedPositions({ 'note-a': 900, 'note-b': 1500, 'note-c': 10 });
      const noteA = createMockNote({ id: 'note-a', title: 'A', content: '<p>a</p>' });
      const noteB = createMockNote({ id: 'note-b', title: 'B', content: '<p>b</p>' });
      const noteC = createMockNote({ id: 'note-c', title: 'C', content: '<p>c</p>' });

      const view = render(<KeyedEditor {...defaultProps} note={noteA} />);
      expect(screen.getByLabelText('Resume editing at your last position')).toBeInTheDocument();

      // Switch before anything settles. The chip state is decided during render
      // from a ref comparison, so a switch that outruns the effects must still
      // leave the chip describing the note on screen.
      view.rerender(<KeyedEditor {...defaultProps} note={noteB} />);
      expect(screen.getByLabelText('Resume editing at your last position')).toBeInTheDocument();

      // note-c is below the threshold: the chip must go, not linger from B.
      view.rerender(<KeyedEditor {...defaultProps} note={noteC} />);
      expect(screen.queryByLabelText('Resume editing at your last position')).not.toBeInTheDocument();
    });

    it('dismisses when switching to a note with no stored position at all', () => {
      seedPositions({ 'note-a': 900 });
      const noteA = createMockNote({ id: 'note-a', title: 'A', content: '<p>a</p>' });
      const unseen = createMockNote({ id: 'note-unseen', title: 'U', content: '<p>u</p>' });

      const view = render(<KeyedEditor {...defaultProps} note={noteA} />);
      expect(screen.getByLabelText('Resume editing at your last position')).toBeInTheDocument();

      view.rerender(<KeyedEditor {...defaultProps} note={unseen} />);

      expect(screen.queryByLabelText('Resume editing at your last position')).not.toBeInTheDocument();
    });

    it('scrolls to the position belonging to the note on screen after a switch', async () => {
      const user = userEvent.setup({ delay: null });
      seedPositions({ 'note-a': 900, 'note-b': 1500 });
      const noteA = createMockNote({ id: 'note-a', title: 'A', content: '<p>a</p>' });
      const noteB = createMockNote({ id: 'note-b', title: 'B', content: '<p>b</p>' });
      const view = render(<KeyedEditor {...defaultProps} note={noteA} />);
      view.rerender(<KeyedEditor {...defaultProps} note={noteB} />);

      // Stubbed on the scroll container itself, not Element.prototype. jsdom
      // leaves scrollTo undefined, so a prototype assignment would persist for
      // every later test in this file rather than being restorable.
      const scrollTo = vi.fn();
      Object.defineProperty(screen.getByTestId('note-editor'), 'scrollTo', {
        value: scrollTo,
        writable: true,
        configurable: true,
      });

      await user.click(screen.getByLabelText('Resume editing at your last position'));

      // 1500, not 900 — resuming after a switch must not carry the previous
      // note's saved position onto the note now open.
      expect(scrollTo).toHaveBeenCalledWith(expect.objectContaining({ top: 1500 }));
    });

    it('comes back when switching to a note that does have a position', () => {
      seedPositions({ 'note-a': 900, 'note-low': 10 });
      const noteA = createMockNote({ id: 'note-a', title: 'A', content: '<p>a</p>' });
      const noteLow = createMockNote({ id: 'note-low', title: 'L', content: '<p>l</p>' });

      const view = render(<KeyedEditor {...defaultProps} note={noteLow} />);
      expect(screen.queryByLabelText('Resume editing at your last position')).not.toBeInTheDocument();

      // Dismissal must not be sticky: the chip is a property of the note shown,
      // not a one-shot that stays spent for the rest of the session.
      view.rerender(<KeyedEditor {...defaultProps} note={noteA} />);

      expect(screen.getByLabelText('Resume editing at your last position')).toBeInTheDocument();
    });
  });

  beforeEach(() => {
    vi.clearAllMocks();
    localStorage.clear();
    keyboardEditor.isFocused = false;
    keyboardEditor.state.selection = { empty: true, from: 1, to: 1 };
    editorReadyControl.current = true;
    resetNoteSaveQueue();
    resetHeldSaves();
    vi.useFakeTimers({ shouldAdvanceTime: true });
    vi.mocked(useAuth).mockReturnValue({
      user: {
        id: 'user-123',
        email: 'test@example.com',
        user_metadata: { full_name: 'Test User' },
        app_metadata: {},
        aud: 'authenticated',
        created_at: '2024-01-01',
      },
      signOut: vi.fn(),
      signIn: vi.fn(),
      signUp: vi.fn(),
      signInWithGoogle: vi.fn(),
      signInWithGitHub: vi.fn(),
      resetPassword: vi.fn(),
      updatePassword: vi.fn(),
      updateProfile: vi.fn(),
      clearPasswordRecovery: vi.fn(),
      initiateOffboarding: vi.fn(),
      cancelOffboarding: vi.fn(),
      isPasswordRecovery: false,
      isDeparting: false,
      daysUntilRelease: null,
      loading: false,
    });
  });

  afterEach(() => {
    vi.useRealTimers();
  });

  it('does not leave the note when Escape has already been handled', async () => {
    render(<Editor {...defaultProps} />);
    const event = new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true });
    event.preventDefault();
    fireEvent(document, event);
    await act(async () => {});
    expect(defaultProps.onBack).not.toHaveBeenCalled();
  });

  describe('Escape from inside the note', () => {
    // ProseMirror calls preventDefault on every Escape it sees (captureKeyDown), so a
    // keydown from the note body always arrives here already "handled".
    const pressEscapeInNote = () => {
      const event = new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true });
      event.preventDefault();
      fireEvent(screen.getByTestId('editor-content'), event);
    };

    beforeEach(() => {
      keyboardEditor.view = { dom: document.createElement('div') };
    });

    it('leaves focus mode, then saves and goes back', async () => {
      render(<Editor {...defaultProps} />);
      keyboardEditor.view = { dom: screen.getByTestId('rich-text-editor') };
      fireEvent.keyDown(window, { key: 'f', ctrlKey: true, shiftKey: true });
      expect(screen.getByText('Focus mode on')).toBeInTheDocument();

      pressEscapeInNote();
      await act(async () => {});
      expect(screen.getByText('Focus mode off')).toBeInTheDocument();
      expect(defaultProps.onBack).not.toHaveBeenCalled();

      pressEscapeInNote();
      await waitFor(() => expect(defaultProps.onBack).toHaveBeenCalledTimes(1));
    });

    it('stays in focus mode when the note is behind an open menu', async () => {
      render(<Editor {...defaultProps} />);
      keyboardEditor.view = { dom: screen.getByTestId('rich-text-editor') };
      fireEvent.keyDown(window, { key: 'f', ctrlKey: true, shiftKey: true });
      const menu = document.createElement('div');
      menu.setAttribute('role', 'menu');
      document.body.appendChild(menu);
      try {
        pressEscapeInNote();
        await act(async () => {});
        expect(screen.getByText('Focus mode on')).toBeInTheDocument();
      } finally {
        menu.remove();
      }
    });

    it('stays in focus mode when a handled Escape comes from outside the note', async () => {
      render(<Editor {...defaultProps} />);
      keyboardEditor.view = { dom: screen.getByTestId('rich-text-editor') };
      fireEvent.keyDown(window, { key: 'f', ctrlKey: true, shiftKey: true });
      const event = new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true });
      event.preventDefault();
      fireEvent(screen.getByTestId('editor-toolbar'), event);
      await act(async () => {});
      expect(screen.getByText('Focus mode on')).toBeInTheDocument();
    });
  });

  it.each(['menu', 'dialog'])('does not leave the note behind an open %s', async (role) => {
    render(<Editor {...defaultProps} />);
    const popup = document.createElement('div');
    popup.setAttribute('role', role);
    document.body.appendChild(popup);
    try {
      fireEvent.keyDown(document, { key: 'Escape' });
      await act(async () => {});
      expect(defaultProps.onBack).not.toHaveBeenCalled();
    } finally {
      popup.remove();
    }
  });

  describe('rendering', () => {
    it('renders the note title', () => {
      render(<Editor {...defaultProps} />);
      expect(screen.getByDisplayValue('Test Note')).toBeInTheDocument();
    });

    it('keeps the mobile header title slot empty and uses the dynamic viewport height', () => {
      render(<Editor {...defaultProps} />);
      expect(screen.getByTestId('header-center')).toBeEmptyDOMElement();
      expect(screen.getByTestId('note-editor')).toHaveClass('h-[100dvh]');
    });

    it('renders the header breadcrumb, with the title held back until it scrolls away', () => {
      render(<Editor {...defaultProps} />);
      // The header left content should include the note title
      expect(within(screen.getByTestId('header-left')).getByRole('button', { name: 'Yidhan' })).toBeInTheDocument();
      expect(screen.getByTestId('header-left')).toHaveTextContent('Test Note');
      // ...but not on screen beside the editable title. See 'header note title'.
      expect(screen.getByTestId('header-note-title')).not.toBeVisible();
    });

    it('renders the editor toolbar', () => {
      render(<Editor {...defaultProps} />);
      expect(screen.getAllByTestId('editor-toolbar')).toHaveLength(2);
    });

    it('renders the tag selector', () => {
      render(<Editor {...defaultProps} />);
      expect(screen.getByTestId('tag-selector')).toBeInTheDocument();
    });

    it('renders the rich text editor', () => {
      render(<Editor {...defaultProps} />);
      expect(screen.getByTestId('rich-text-editor')).toBeInTheDocument();
    });

    it('renders return to notes link in footer', () => {
      render(<Editor {...defaultProps} />);
      expect(screen.getByText('Return to notes')).toBeInTheDocument();
    });

    it('renders whisper back button', () => {
      render(<Editor {...defaultProps} />);
      expect(screen.getByTestId('whisper-back')).toBeInTheDocument();
    });
  });

  describe('title editing', () => {
    it('marks a title past 60 characters as long, and not one at 60', () => {
      const { rerender } = render(
        <Editor {...defaultProps} note={createMockNote({ title: 'a'.repeat(60) })} />,
      );
      expect(screen.getByLabelText('Note title')).not.toHaveAttribute('data-long');
      rerender(<Editor {...defaultProps} note={createMockNote({ id: 'note-long', title: 'a'.repeat(61) })} />);
      expect(screen.getByLabelText('Note title')).toHaveAttribute('data-long', 'true');
    });
    it('drops the long mark when the title is shortened', () => {
      render(<Editor {...defaultProps} note={createMockNote({ title: 'a'.repeat(80) })} />);
      const title = screen.getByLabelText('Note title');
      expect(title).toHaveAttribute('data-long', 'true');
      fireEvent.change(title, { target: { value: 'Short' } });
      expect(title).not.toHaveAttribute('data-long');
    });
    it('opens a blank note with the caret in the body, not the title', async () => {
      const blank = createMockNote({ id: 'note-blank', title: '', content: '' });
      render(<Editor {...defaultProps} note={blank} />);
      await act(async () => { await vi.advanceTimersByTimeAsync(50); });
      expect(richTextProps.current?.autoFocus).toBe(true);
      expect(screen.getByLabelText('Note title')).not.toHaveFocus();
      expect(screen.getByLabelText('Note title')).toHaveAttribute('placeholder', 'Add a title');
      expect(screen.getByLabelText('Note title')).toHaveValue('');
    });
    it('shows no date on an empty note, and shows it once there is a title or a word', async () => {
      const dates = () => document.querySelector('.editor-timestamps');
      const { unmount } = render(<Editor {...defaultProps} note={createMockNote({ id: 'note-blank', title: '', content: '' })} />);
      expect(dates()).toBeNull();
      fireEvent.change(screen.getByLabelText('Note title'), { target: { value: 'P' } });
      expect(dates()).toBeInTheDocument();
      fireEvent.change(screen.getByLabelText('Note title'), { target: { value: '' } });
      expect(dates()).toBeNull();
      unmount();
      render(<Editor {...defaultProps} note={createMockNote({ id: 'note-body', title: '', content: '<p>A word</p>' })} />);
      expect(dates()).toBeInTheDocument();
    });
    it('opens a titled note with an empty body in the body too', async () => {
      render(<Editor {...defaultProps} note={createMockNote({ id: 'note-titled', title: 'Plan', content: '' })} />);
      await act(async () => { await vi.advanceTimersByTimeAsync(50); });
      expect(richTextProps.current?.autoFocus).toBe(true);
      expect(screen.getByLabelText('Note title')).not.toHaveFocus();
    });
    it('opens a note with words in the body, as before', () => {
      render(<Editor {...defaultProps} />);
      expect(richTextProps.current?.autoFocus).toBe(true);
    });
    it('queues no save for a blank note that only took focus', async () => {
      const onUpdate = vi.fn().mockResolvedValue(undefined);
      render(<Editor {...defaultProps} onUpdate={onUpdate} note={createMockNote({ id: 'note-idle', title: '', content: '' })} />);
      await act(async () => { await vi.advanceTimersByTimeAsync(5000); });
      expect(onUpdate).not.toHaveBeenCalled();
    });
    it('does not focus the body of a note released elsewhere', () => {
      render(<Editor {...defaultProps} releasedElsewhere note={createMockNote({ id: 'note-released', title: '', content: '' })} />);
      expect(richTextProps.current?.autoFocus).toBe(false);
    });
    it('keeps the open-time focus decision when the note is released later', () => {
      const note = createMockNote({ id: 'note-later', title: '', content: '' });
      const view = render(<Editor {...defaultProps} note={note} />);
      view.rerender(<Editor {...defaultProps} note={note} releasedElsewhere />);
      expect(richTextProps.current?.autoFocus).toBe(true);
    });
    it('does not move focus to the title when the body is emptied', async () => {
      render(<Editor {...defaultProps} />);
      const body = screen.getByTestId('editor-content');
      body.focus();
      fireEvent.change(body, { target: { value: '' } });
      await act(async () => { await vi.advanceTimersByTimeAsync(50); });
      expect(screen.getByLabelText('Note title')).not.toHaveFocus();
      expect(body).toHaveFocus();
    });
    it('moves ArrowUp from the top of the body to the end of the title', () => {
      render(<Editor {...defaultProps} />);
      const title = screen.getByLabelText<HTMLTextAreaElement>('Note title');
      let handled = false;
      act(() => { handled = richTextProps.current?.onArrowUpAtTop?.() ?? false; });
      expect(handled).toBe(true);
      expect(title).toHaveFocus();
      expect(title.selectionStart).toBe('Test Note'.length);
      expect(title.selectionEnd).toBe('Test Note'.length);
    });
    it('moves title Enter to the start of the body, except during composition', () => {
      render(<Editor {...defaultProps} />);
      const title = screen.getByLabelText('Note title');
      fireEvent.keyDown(title, { key: 'Enter', isComposing: true });
      expect(keyboardEditor.commands.focus).not.toHaveBeenCalled();
      fireEvent.keyDown(title, { key: 'Enter' });
      expect(keyboardEditor.commands.focus).toHaveBeenCalledWith('start');
    });
    it('updates title on change', async () => {
      const user = userEvent.setup({ advanceTimers: vi.advanceTimersByTime });
      render(<Editor {...defaultProps} />);

      const titleInput = screen.getByDisplayValue('Test Note');
      await user.clear(titleInput);
      await user.type(titleInput, 'New Title');

      expect(screen.getByDisplayValue('New Title')).toBeInTheDocument();
    });
  });

  describe('auto-save', () => {
    it('checkpoints continuous typing within ten seconds', async () => {
      render(<Editor {...defaultProps} />);
      const title = screen.getByDisplayValue('Test Note');
      for (let i = 0; i < 20; i++) {
        fireEvent.change(title, { target: { value: 'Draft ' + i } });
        await act(async () => { vi.advanceTimersByTime(500); });
      }
      expect(defaultProps.onUpdate).toHaveBeenCalledWith(expect.objectContaining({ title: 'Draft 19' }));
    });

    it.each(['Escape', 'logo', 'footer', 'header Notes'])('keeps failed drafts open on %s and exposes Retry and Copy in focus mode', async (exit) => {
      const update = vi.fn().mockRejectedValue(new VaultLockedSaveError());
      render(<Editor {...defaultProps} onUpdate={update} />);
      fireEvent.change(screen.getByDisplayValue('Test Note'), { target: { value: 'Keep these words' } });
      if (exit === 'Escape') fireEvent.keyDown(window, { key: 'Escape' });
      if (exit === 'logo') fireEvent.click(screen.getByRole('button', { name: 'Yidhan' }));
      if (exit === 'footer') fireEvent.click(screen.getByText('Return to notes'));
      if (exit === 'header Notes') fireEvent.click(screen.getByRole('button', { name: 'Notes' }));
      await act(async () => { await Promise.resolve(); });
      expect(defaultProps.onBack).not.toHaveBeenCalled();
      fireEvent.keyDown(window, { key: 'F', ctrlKey: true, shiftKey: true });
      await act(async () => { vi.advanceTimersByTime(6000); });
      expect(screen.getByRole('alert')).toHaveTextContent('Not saved');
      expect(screen.getByRole('alert')).toHaveTextContent('Unlock your notes before retrying');
      expect(screen.getByRole('alert').closest('.focus-mode-target')).toBeNull();
      expect(screen.getByDisplayValue('Keep these words')).toBeInTheDocument();
      update.mockResolvedValue(undefined);
      fireEvent.click(screen.getByRole('button', { name: 'Retry' }));
      await act(async () => { await Promise.resolve(); });
      expect(screen.queryByRole('alert')).not.toBeInTheDocument();
    });
    it('triggers save after 800ms of inactivity', async () => {
      const onUpdate = vi.fn().mockResolvedValue(undefined);
      render(<Editor {...defaultProps} onUpdate={onUpdate} />);

      const titleInput = screen.getByDisplayValue('Test Note');
      fireEvent.change(titleInput, { target: { value: 'Updated Title' } });

      // Should not save immediately
      expect(onUpdate).not.toHaveBeenCalled();

      // Fast-forward 800ms
      await act(async () => {
        vi.advanceTimersByTime(800);
      });

      expect(onUpdate).toHaveBeenCalledWith(
        expect.objectContaining({ title: 'Updated Title' })
      );
    });

    it('resets timer when content changes again', async () => {
      const onUpdate = vi.fn().mockResolvedValue(undefined);
      render(<Editor {...defaultProps} onUpdate={onUpdate} />);

      const titleInput = screen.getByDisplayValue('Test Note');

      // First change
      fireEvent.change(titleInput, { target: { value: 'First' } });

      // Wait 500ms (within debounce)
      await act(async () => {
        vi.advanceTimersByTime(500);
      });

      // Second change - should reset timer
      fireEvent.change(titleInput, { target: { value: 'Second' } });

      // Wait another 500ms (should not save yet - timer was reset, only 500ms of 800ms)
      await act(async () => {
        vi.advanceTimersByTime(500);
      });
      expect(onUpdate).not.toHaveBeenCalled();

      // Wait remaining time (300ms to reach 800ms from last change)
      await act(async () => {
        vi.advanceTimersByTime(300);
      });
      expect(onUpdate).toHaveBeenCalledWith(
        expect.objectContaining({ title: 'Second' })
      );
    });

    it('does not duplicate saves when blur fires during an in-flight save', async () => {
      let resolveSave: (() => void) | undefined;
      const onUpdate = vi.fn().mockImplementation(() => new Promise<void>((resolve) => {
        resolveSave = resolve;
      }));

      render(<Editor {...defaultProps} onUpdate={onUpdate} />);

      const titleInput = screen.getByDisplayValue('Test Note');
      fireEvent.change(titleInput, { target: { value: 'Updated Title' } });

      await act(async () => {
        vi.advanceTimersByTime(800);
      });

      fireEvent.blur(titleInput);
      expect(onUpdate).toHaveBeenCalledTimes(1);

      await act(async () => {
        resolveSave?.();
      });

      await waitFor(() => {
        expect(onUpdate).toHaveBeenCalledTimes(1);
      });
    });
  });

  describe('delete confirmation', () => {
    it('shows delete confirmation when Delete is chosen from the menu', async () => {
      const user = userEvent.setup({ advanceTimers: vi.advanceTimersByTime });
      render(<Editor {...defaultProps} />);

      await chooseDelete(user);

      expect(screen.getByText('Let this note fade?')).toBeInTheDocument();
      expect(screen.getByText('Keep writing')).toBeInTheDocument();
      expect(screen.getByRole('button', { name: 'Let it fade' })).toBeInTheDocument();
    });

    it('has no standalone Delete button in the header', () => {
      render(<Editor {...defaultProps} />);
      expect(screen.queryByRole('button', { name: 'Delete note' })).not.toBeInTheDocument();
      expect(within(screen.getByTestId('editor-header-actions')).queryByLabelText('Delete note')).not.toBeInTheDocument();
    });

    it('opens from the keyboard: ArrowUp on the trigger, Enter, then Escape returns focus to the trigger', async () => {
      const user = userEvent.setup({ advanceTimers: vi.advanceTimersByTime });
      const onBack = vi.fn();
      const onDelete = vi.fn();
      render(<Editor {...defaultProps} onBack={onBack} onDelete={onDelete} />);
      const trigger = screen.getByRole('button', { name: 'Note actions' });
      trigger.focus();
      await user.keyboard('{ArrowUp}');
      expect(screen.getByRole('menuitem', { name: 'Delete note' })).toHaveFocus();
      await user.keyboard('{Enter}');
      expect(screen.queryByRole('menu')).not.toBeInTheDocument();
      expect(screen.getByRole('button', { name: 'Keep writing' })).toHaveFocus();

      fireEvent.keyDown(document, { key: 'Escape' });
      expect(screen.queryByText('Let this note fade?')).not.toBeInTheDocument();
      expect(trigger).toHaveFocus();
      await act(async () => { await new Promise((resolve) => setTimeout(resolve, 0)); });
      expect(onBack).not.toHaveBeenCalled();
      expect(onDelete).not.toHaveBeenCalled();
    });

    it('in the practice space, says the note is removed and still deletes it', async () => {
      const user = userEvent.setup({ advanceTimers: vi.advanceTimersByTime });
      const onDelete = vi.fn();
      render(<Editor {...defaultProps} isDemo onDelete={onDelete} />);
      await chooseDelete(user);
      expect(screen.getByText('This note will be permanently removed from your practice space.')).toBeInTheDocument();
      await user.click(screen.getByRole('button', { name: 'Let it fade' }));
      expect(onDelete).toHaveBeenCalledWith('note-123');
    });

    it('outside the practice space, says the note goes to Faded notes', async () => {
      const user = userEvent.setup({ advanceTimers: vi.advanceTimersByTime });
      render(<Editor {...defaultProps} />);
      await chooseDelete(user);
      expect(screen.getByText('It stays in Faded notes for 30 days, then is deleted permanently.')).toBeInTheDocument();
    });

    it('hides confirmation when Keep writing clicked', async () => {
      const user = userEvent.setup({ advanceTimers: vi.advanceTimersByTime });
      render(<Editor {...defaultProps} />);

      await chooseDelete(user);
      await user.click(screen.getByText('Keep writing'));

      expect(screen.queryByText('Let this note fade?')).not.toBeInTheDocument();
    });

    it('calls onDelete when Delete confirmed', async () => {
      const user = userEvent.setup({ advanceTimers: vi.advanceTimersByTime });
      const onDelete = vi.fn();
      render(<Editor {...defaultProps} onDelete={onDelete} />);

      await chooseDelete(user);
      await user.click(screen.getByRole('button', { name: 'Let it fade' }));

      expect(onDelete).toHaveBeenCalledWith('note-123');
    });

    it('still releases the note when the pending save fails', async () => {
      const user = userEvent.setup({ advanceTimers: vi.advanceTimersByTime });
      const onDelete = vi.fn();
      render(<Editor {...defaultProps} onDelete={onDelete}
        onUpdate={vi.fn().mockRejectedValue(new Error('Disk unavailable'))} />);

      fireEvent.change(screen.getByDisplayValue('Test Note'), { target: { value: 'Doomed' } });
      await chooseDelete(user);
      await user.click(screen.getByRole('button', { name: 'Let it fade' }));

      expect(onDelete).toHaveBeenCalledWith('note-123');
    });

    it('closes confirmation when clicking backdrop', async () => {
      const user = userEvent.setup({ advanceTimers: vi.advanceTimersByTime });
      render(<Editor {...defaultProps} />);

      await chooseDelete(user);

      fireEvent.click(screen.getByLabelText('Cancel deleting note'));

      expect(screen.queryByText('Let this note fade?')).not.toBeInTheDocument();
    });

    it('focuses Keep writing (never Let it fade), traps Tab/Shift+Tab, makes background inert, and returns focus on Escape', async () => {
      const user = userEvent.setup({ advanceTimers: vi.advanceTimersByTime });
      const onBack = vi.fn();
      const onDelete = vi.fn();
      render(<Editor {...defaultProps} onBack={onBack} onDelete={onDelete} />);

      const trigger = screen.getByRole('button', { name: 'Note actions' });
      await chooseDelete(user);

      const keepWriting = screen.getByRole('button', { name: 'Keep writing' });
      const letItFade = screen.getByRole('button', { name: 'Let it fade' });

      // Safe non-destructive control receives initial focus, never the destructive button.
      expect(keepWriting).toHaveFocus();
      expect(letItFade).not.toHaveFocus();
      expect(trigger.closest('[inert]')).not.toBeNull();

      // Tab wraps between Keep writing and Let it fade without escaping to the editor behind.
      await user.tab();
      expect(letItFade).toHaveFocus();
      await user.tab();
      expect(keepWriting).toHaveFocus();
      await user.tab({ shift: true });
      expect(letItFade).toHaveFocus();

      // Escape closes the confirmation without exiting the editor and returns focus to the menu trigger.
      fireEvent.keyDown(document, { key: 'Escape' });
      expect(screen.queryByText('Let this note fade?')).not.toBeInTheDocument();
      expect(onBack).not.toHaveBeenCalled();
      expect(onDelete).not.toHaveBeenCalled();
      expect(trigger.closest('[inert]')).toBeNull();
      expect(trigger).toHaveFocus();
    });
  });

  describe('export menu', () => {
    it('shows export menu when export button clicked', async () => {
      const user = userEvent.setup({ advanceTimers: vi.advanceTimersByTime });
      render(<Editor {...defaultProps} />);

      await user.click(screen.getByLabelText('Note actions'));

      expect(screen.getByText('Copy as text')).toBeInTheDocument();
      expect(screen.getByText('Copy with formatting')).toBeInTheDocument();
      // E2EE sharing re-enabled — share option should be visible
      expect(screen.getByText('Share as letter')).toBeInTheDocument();
      expect(screen.getByText('Download (.md)')).toBeInTheDocument();
      // Share as letter comes first.
      const labels = [...document.querySelectorAll('button')].map((b) => b.textContent?.trim());
      expect(labels.indexOf('Share as letter')).toBeLessThan(labels.indexOf('Copy as text'));
    });

    it('copies note as text', async () => {
      const user = userEvent.setup({ advanceTimers: vi.advanceTimersByTime });
      render(<Editor {...defaultProps} />);

      await user.click(screen.getByLabelText('Note actions'));
      await user.click(screen.getByText('Copy as text'));

      expect(noteClipboard.copyNoteToClipboard).toHaveBeenCalled();
    });

    it.each([
      ['Copy as text', noteClipboard.copyNoteToClipboard],
      ['Copy with formatting', noteClipboard.copyNoteWithFormatting],
    ])('%s says so and closes the menu when the browser refuses (#471)', async (label, copy) => {
      const error = vi.spyOn(toast, 'error');
      vi.mocked(copy).mockRejectedValueOnce(new Error('denied'));
      const user = userEvent.setup({ advanceTimers: vi.advanceTimersByTime });
      render(<Editor {...defaultProps} />);

      await user.click(screen.getByLabelText('Note actions'));
      await user.click(screen.getByText(label));

      expect(error).toHaveBeenCalledWith(expect.stringContaining('Could not copy'));
      expect(screen.queryByText(label)).not.toBeInTheDocument();
      expect(screen.queryByText('Copied')).not.toBeInTheDocument();
      error.mockRestore();
    });

    it('copies note with formatting', async () => {
      const user = userEvent.setup({ advanceTimers: vi.advanceTimersByTime });
      render(<Editor {...defaultProps} />);

      await user.click(screen.getByLabelText('Note actions'));
      await user.click(screen.getByText('Copy with formatting'));

      expect(noteClipboard.copyNoteWithFormatting).toHaveBeenCalled();
    });

    it('downloads markdown', async () => {
      const user = userEvent.setup({ advanceTimers: vi.advanceTimersByTime });
      render(<Editor {...defaultProps} />);

      await user.click(screen.getByLabelText('Note actions'));
      await user.click(screen.getByText('Download (.md)'));

      // The export code is a lazy chunk (shell-size plan A5), so the download follows
      // a dynamic import.
      await waitFor(() => expect(exportImport.downloadFile).toHaveBeenCalled());
      expect(exportImport.exportNoteToMarkdown).toHaveBeenCalled();
    });

    // ShareModal is a lazy chunk (shell-size plan B3). It must still open, reopen after
    // closing, and open again after the Editor remounts.
    it('opens the lazy share modal, again after closing, and after a remount', async () => {
      const user = userEvent.setup({ advanceTimers: vi.advanceTimersByTime });
      const openShare = async () => {
        await user.click(screen.getByLabelText('Note actions'));
        await user.click(screen.getByText('Share as letter'));
        expect(await screen.findByTestId('share-modal')).toBeInTheDocument();
      };
      const { unmount } = render(<Editor {...defaultProps} />);
      expect(screen.queryByTestId('share-modal')).not.toBeInTheDocument();

      await openShare();
      await user.click(screen.getByRole('button', { name: 'Close' }));
      expect(screen.queryByTestId('share-modal')).not.toBeInTheDocument();
      await openShare();

      unmount();
      render(<Editor {...defaultProps} />);
      expect(screen.queryByTestId('share-modal')).not.toBeInTheDocument();
      await openShare();
    });

    it('offers no share in the demo, so the share chunk is never needed there', async () => {
      const user = userEvent.setup({ advanceTimers: vi.advanceTimersByTime });
      render(<Editor {...defaultProps} isDemo />);

      await user.click(screen.getByLabelText('Note actions'));
      expect(screen.queryByText('Share as letter')).not.toBeInTheDocument();
      expect(screen.queryByTestId('share-modal')).not.toBeInTheDocument();
    });

    it('closes export menu when clicking outside', async () => {
      const user = userEvent.setup({ advanceTimers: vi.advanceTimersByTime });
      render(<Editor {...defaultProps} />);

      await user.click(screen.getByLabelText('Note actions'));
      expect(screen.getByText('Copy as text')).toBeInTheDocument();

      // Click outside
      fireEvent.mouseDown(document.body);

      await waitFor(() => {
        expect(screen.queryByText('Copy as text')).not.toBeInTheDocument();
      });
    });

    it('is a menu button: haspopup, expanded state and menuitems, first item focused on open', async () => {
      const user = userEvent.setup({ advanceTimers: vi.advanceTimersByTime });
      render(<Editor {...defaultProps} />);
      const trigger = screen.getByRole('button', { name: 'Note actions' });
      expect(trigger).toHaveAttribute('aria-haspopup', 'menu');
      expect(trigger).toHaveAttribute('aria-expanded', 'false');
      expect(trigger).not.toHaveAttribute('aria-controls');

      await user.click(trigger);
      const menu = screen.getByRole('menu', { name: 'Note actions' });
      expect(trigger).toHaveAttribute('aria-expanded', 'true');
      expect(trigger).toHaveAttribute('aria-controls', menu.id);
      const items = within(menu).getAllByRole('menuitem');
      expect(items.map((item) => item.textContent?.trim())).toEqual([
        'Share as letter', 'Copy as text', 'Copy with formatting', 'Print or save as PDF', 'Download (.md)', 'Delete note',
      ]);
      for (const item of items) expect(item).toHaveAttribute('tabindex', '-1');
      expect(items[0]).toHaveFocus();
    });

    it('says under Download (.md) that exported files are not encrypted, as text, not an item', async () => {
      const user = userEvent.setup({ advanceTimers: vi.advanceTimersByTime });
      render(<Editor {...defaultProps} />);
      await user.click(screen.getByRole('button', { name: 'Note actions' }));
      const hint = screen.getByText('Exported files are not encrypted.');
      expect(screen.getByRole('menuitem', { name: 'Download (.md)' })).toHaveAccessibleDescription('Exported files are not encrypted.');
      expect(screen.getByRole('menuitem', { name: 'Copy as text' })).not.toHaveAttribute('aria-describedby');
      expect(hint).not.toHaveAttribute('role');
      expect(hint).not.toHaveAttribute('tabindex');
      expect(hint.getAttribute('style')).not.toMatch(/opacity/);

      // Roving focus steps from Download straight to Delete.
      screen.getByRole('menuitem', { name: 'Download (.md)' }).focus();
      await user.keyboard('{ArrowDown}');
      expect(screen.getByRole('menuitem', { name: 'Delete note' })).toHaveFocus();
    });

    it('prints from the menu and closes it', async () => {
      const user = userEvent.setup({ advanceTimers: vi.advanceTimersByTime });
      const print = vi.fn();
      vi.stubGlobal('print', print);
      render(<Editor {...defaultProps} />);
      await user.click(screen.getByRole('button', { name: 'Note actions' }));
      await user.click(screen.getByRole('menuitem', { name: 'Print or save as PDF' }));
      expect(print).toHaveBeenCalledTimes(1);
      expect(screen.queryByRole('menu', { name: 'Note actions' })).not.toBeInTheDocument();
      vi.unstubAllGlobals();
    });

    it('moves through items with the arrow keys, wrapping, and with Home and End', async () => {
      const user = userEvent.setup({ advanceTimers: vi.advanceTimersByTime });
      render(<Editor {...defaultProps} />);
      await user.click(screen.getByRole('button', { name: 'Note actions' }));
      const item = (name: string) => screen.getByRole('menuitem', { name });

      await user.keyboard('{ArrowDown}');
      expect(item('Copy as text')).toHaveFocus();
      await user.keyboard('{End}');
      expect(item('Delete note')).toHaveFocus();
      await user.keyboard('{ArrowUp}');
      expect(item('Download (.md)')).toHaveFocus();
      await user.keyboard('{ArrowDown}{ArrowDown}');
      expect(item('Share as letter')).toHaveFocus();
      await user.keyboard('{ArrowUp}');
      expect(item('Delete note')).toHaveFocus();
      await user.keyboard('{Home}');
      expect(item('Share as letter')).toHaveFocus();
    });

    it('opens from the trigger with ArrowUp on the last item', async () => {
      const user = userEvent.setup({ advanceTimers: vi.advanceTimersByTime });
      render(<Editor {...defaultProps} />);
      screen.getByRole('button', { name: 'Note actions' }).focus();
      await user.keyboard('{ArrowUp}');
      expect(screen.getByRole('menuitem', { name: 'Delete note' })).toHaveFocus();
    });

    it('closes on Escape and returns focus to the trigger without leaving the editor or reaching a handler behind', async () => {
      const user = userEvent.setup({ advanceTimers: vi.advanceTimersByTime });
      const onBack = vi.fn();
      const behind = vi.fn();
      document.addEventListener('keydown', behind);
      try {
        render(<Editor {...defaultProps} onBack={onBack} />);
        const trigger = screen.getByRole('button', { name: 'Note actions' });
        await user.click(trigger);
        await user.keyboard('{ArrowDown}');

        await user.keyboard('{Escape}');
        expect(screen.queryByRole('menu')).not.toBeInTheDocument();
        expect(trigger).toHaveFocus();
        expect(trigger).toHaveAttribute('aria-expanded', 'false');
        await act(async () => {
          await new Promise((resolve) => setTimeout(resolve, 0));
        });
        expect(onBack).not.toHaveBeenCalled();
        expect(behind).not.toHaveBeenCalledWith(expect.objectContaining({ key: 'Escape' }));
      } finally {
        document.removeEventListener('keydown', behind);
      }
    });

    it('returns focus to the trigger after choosing an item', async () => {
      const user = userEvent.setup({ advanceTimers: vi.advanceTimersByTime });
      render(<Editor {...defaultProps} />);
      const trigger = screen.getByRole('button', { name: 'Note actions' });
      await user.click(trigger);
      await user.keyboard('{End}{ArrowUp}{Enter}');
      expect(exportImport.downloadFile).toHaveBeenCalled();
      expect(screen.queryByRole('menu')).not.toBeInTheDocument();
      expect(trigger).toHaveFocus();
    });

    it('does not take focus back when closed by a click elsewhere', async () => {
      const user = userEvent.setup({ advanceTimers: vi.advanceTimersByTime });
      render(<Editor {...defaultProps} />);
      const trigger = screen.getByRole('button', { name: 'Note actions' });
      await user.click(trigger);
      const title = screen.getByRole('textbox', { name: 'Note title' });
      await user.click(title);
      expect(screen.queryByRole('menu')).not.toBeInTheDocument();
      expect(title).toHaveFocus();
    });
  });

  describe('navigation', () => {
    it('calls onBack when logo clicked', async () => {
      const user = userEvent.setup({ advanceTimers: vi.advanceTimersByTime });
      const onBack = vi.fn();
      render(<Editor {...defaultProps} onBack={onBack} />);

      await user.click(screen.getByRole('button', { name: 'Yidhan' }));

      expect(onBack).toHaveBeenCalled();
    });

    it('header Notes action saves the draft, then goes back', async () => {
      const onBack = vi.fn();
      const onUpdate = vi.fn().mockResolvedValue(undefined);
      render(<Editor {...defaultProps} onBack={onBack} onUpdate={onUpdate} />);
      fireEvent.change(screen.getByDisplayValue('Test Note'), { target: { value: 'Last words' } });

      const back = within(screen.getByTestId('header-left')).getByRole('button', { name: 'Notes' });
      fireEvent.click(back);

      await waitFor(() => expect(onBack).toHaveBeenCalledTimes(1));
      expect(onUpdate).toHaveBeenCalledWith(expect.objectContaining({ title: 'Last words' }));
      expect(onUpdate.mock.invocationCallOrder[0]).toBeLessThan(onBack.mock.invocationCallOrder[0]);
    });

    it('header Notes action fades with the rest of the header in focus mode', () => {
      render(<Editor {...defaultProps} />);
      const back = screen.getByRole('button', { name: 'Notes' });
      expect(back.closest('.focus-mode-target')).not.toBeNull();
      fireEvent.keyDown(window, { key: 'f', ctrlKey: true, shiftKey: true });
      expect(screen.getByText('Focus mode on')).toBeInTheDocument();
      expect(screen.getByRole('button', { name: 'Notes' })).toBe(back);
    });

    it('header Notes action is inert behind the delete dialog', async () => {
      const user = userEvent.setup({ advanceTimers: vi.advanceTimersByTime });
      const onBack = vi.fn();
      render(<Editor {...defaultProps} onBack={onBack} />);
      await chooseDelete(user);
      // Inert takes it out of the accessibility tree, so find it by test id.
      expect(screen.queryByRole('button', { name: 'Notes' })).not.toBeInTheDocument();
      expect(screen.getByTestId('editor-header-back').closest('[inert]')).not.toBeNull();
      expect(onBack).not.toHaveBeenCalled();
    });

    it('Escape closes nothing past an open find bar: it stays in the editor until find is closed', async () => {
      const onBack = vi.fn();
      render(<Editor {...defaultProps} onBack={onBack} />);
      fireEvent.keyDown(window, { key: 'f', ctrlKey: true });
      expect(screen.getByRole('region', { name: 'Find and replace' })).toBeInTheDocument();
      fireEvent.keyDown(window, { key: 'Escape' });
      await act(async () => { await new Promise((resolve) => setTimeout(resolve, 0)); });
      expect(onBack).not.toHaveBeenCalled();
      fireEvent.click(screen.getByRole('button', { name: 'Close find' }));
      fireEvent.keyDown(window, { key: 'Escape' });
      await waitFor(() => expect(onBack).toHaveBeenCalledTimes(1));
    });

    it('calls onBack when Return to notes clicked', async () => {
      const user = userEvent.setup({ advanceTimers: vi.advanceTimersByTime });
      const onBack = vi.fn();
      render(<Editor {...defaultProps} onBack={onBack} />);

      await user.click(screen.getByText('Return to notes'));

      expect(onBack).toHaveBeenCalled();
    });
  });

  describe('keyboard shortcuts', () => {
    it('opens find and replace while focus mode is active', () => {
      render(<Editor {...defaultProps} />);
      fireEvent.keyDown(window, { key: 'f', ctrlKey: true, shiftKey: true });
      expect(screen.getByText('Focus mode on')).toBeInTheDocument();
      fireEvent.keyDown(window, { key: 'f', ctrlKey: true });
      expect(screen.getByRole('region', { name: 'Find and replace' })).toBeInTheDocument();
    });

    it('does not overlap find and replace with an open editor menu', () => {
      const menu = document.createElement('div');
      menu.setAttribute('role', 'menu');
      document.body.appendChild(menu);
      try {
        render(<Editor {...defaultProps} />);
        const event = new KeyboardEvent('keydown', {
          key: 'f',
          ctrlKey: true,
          bubbles: true,
          cancelable: true,
        });
        window.dispatchEvent(event);
        expect(event.defaultPrevented).toBe(true);
        expect(screen.queryByRole('region', { name: 'Find and replace' })).not.toBeInTheDocument();
      } finally {
        menu.remove();
      }
    });

    it('does not overlap find and replace with a native <dialog open> without role="dialog"', () => {
      const dialog = document.createElement('dialog');
      dialog.setAttribute('open', '');
      document.body.appendChild(dialog);
      try {
        render(<Editor {...defaultProps} />);
        const event = new KeyboardEvent('keydown', {
          key: 'f',
          ctrlKey: true,
          bubbles: true,
          cancelable: true,
        });
        act(() => {
          window.dispatchEvent(event);
        });
        expect(event.defaultPrevented).toBe(true);
        expect(screen.queryByRole('region', { name: 'Find and replace' })).not.toBeInTheDocument();
      } finally {
        dialog.remove();
      }
    });

    it('does not exit the editor on Escape while a native <dialog open> without role="dialog" is open', async () => {
      const dialog = document.createElement('dialog');
      dialog.setAttribute('open', '');
      document.body.appendChild(dialog);
      const onBack = vi.fn();
      const onUpdate = vi.fn().mockResolvedValue(undefined);
      try {
        render(<Editor {...defaultProps} onBack={onBack} onUpdate={onUpdate} />);
        fireEvent.keyDown(window, { key: 'Escape' });
        await act(async () => {
          await new Promise((resolve) => setTimeout(resolve, 0));
        });
        expect(onBack).not.toHaveBeenCalled();
      } finally {
        dialog.remove();
      }
    });

    it('does not queue find and replace before the editor is ready', () => {
      editorReadyControl.current = false;
      const { rerender } = render(<Editor {...defaultProps} />);
      fireEvent.keyDown(window, { key: 'f', ctrlKey: true });

      editorReadyControl.current = true;
      rerender(<Editor {...defaultProps} />);
      expect(screen.queryByRole('region', { name: 'Find and replace' })).not.toBeInTheDocument();
    });
    it('saves and goes back on Escape', async () => {
      const onBack = vi.fn();
      const onUpdate = vi.fn().mockResolvedValue(undefined);
      render(<Editor {...defaultProps} onBack={onBack} onUpdate={onUpdate} />);

      // Make a change first
      const titleInput = screen.getByDisplayValue('Test Note');
      fireEvent.change(titleInput, { target: { value: 'Changed' } });

      // Press Escape - now async, await the save before checking
      fireEvent.keyDown(window, { key: 'Escape' });

      // Wait for the async save and navigation to complete
      await waitFor(() => {
        expect(onUpdate).toHaveBeenCalled();
        expect(onBack).toHaveBeenCalled();
      });
    });

    // With Shift held, Windows and Linux report 'C'; macOS reports 'c' while Cmd is down.
    it.each([
      ['Ctrl+Shift+C', { key: 'C', ctrlKey: true }],
      ['Cmd+Shift+C', { key: 'c', metaKey: true }],
    ])('copies note on %s', async (_label, keys) => {
      vi.mocked(noteClipboard.copyNoteToClipboard).mockClear();
      render(<Editor {...defaultProps} />);

      // False means the browser's own shortcut was prevented.
      expect(fireEvent.keyDown(window, { ...keys, shiftKey: true })).toBe(false);

      await waitFor(() => {
        expect(noteClipboard.copyNoteToClipboard).toHaveBeenCalledTimes(1);
      });
    });

    it('says so when the browser refuses the shortcut copy (#471)', async () => {
      const error = vi.spyOn(toast, 'error');
      vi.mocked(noteClipboard.copyNoteToClipboard).mockRejectedValueOnce(new Error('denied'));
      render(<Editor {...defaultProps} />);
      fireEvent.keyDown(window, { key: 'C', ctrlKey: true, shiftKey: true });
      await waitFor(() => expect(error).toHaveBeenCalledWith(expect.stringContaining('Could not copy')));
      error.mockRestore();
    });

    it.each([
      ['Ctrl+C', { key: 'c', ctrlKey: true }],
      ['Ctrl+C with Caps Lock', { key: 'C', ctrlKey: true }],
      ['Shift+C', { key: 'C', shiftKey: true }],
    ])('leaves %s to the browser', (_label, keys) => {
      vi.mocked(noteClipboard.copyNoteToClipboard).mockClear();
      render(<Editor {...defaultProps} />);

      expect(fireEvent.keyDown(window, keys)).toBe(true);
      expect(noteClipboard.copyNoteToClipboard).not.toHaveBeenCalled();
    });

    it('opens Link at a collapsed editor caret on unshifted Ctrl/Cmd+K', () => {
      const onRequestSearch = vi.fn();
      keyboardEditor.isFocused = true;
      keyboardEditor.state.selection = { empty: true, from: 1, to: 1 };
      render(<Editor {...defaultProps} onRequestSearch={onRequestSearch} />);

      fireEvent.keyDown(document, {
        key: 'k',
        code: 'KeyK',
        ctrlKey: true,
      });

      expect(screen.getByRole('dialog', { name: 'Edit link' })).toBeInTheDocument();
      expect(keyboardEditor.chain).toHaveBeenCalled();
      expect(onRequestSearch).not.toHaveBeenCalled();
    });

    /**
     * The shortcuts modal and `docs/ui-layout.md` both promise Cmd/Ctrl+K focuses
     * search. The editor rebinds it to Link only while the cursor is in the note; with
     * focus anywhere else on the screen the promise has to hold. It briefly did not:
     * the unfocused branch returned without acting and without preventing default, so
     * the key did nothing and the browser took it to its own address bar.
     */
    it('reaches search on unshifted Cmd+K when the cursor is not in the note', async () => {
      const onRequestSearch = vi.fn();
      const onUpdate = vi.fn().mockResolvedValue(undefined);
      keyboardEditor.isFocused = false;
      render(<Editor {...defaultProps} onUpdate={onUpdate} onRequestSearch={onRequestSearch} />);

      const titleInput = screen.getByDisplayValue('Test Note');
      fireEvent.change(titleInput, { target: { value: 'Changed' } });

      const notPrevented = fireEvent.keyDown(document, {
        key: 'k',
        code: 'KeyK',
        metaKey: true,
      });

      // fireEvent returns false when the handler called preventDefault. Without it the
      // browser takes Cmd/Ctrl+K to its address bar and the reader loses the keystroke.
      expect(notPrevented).toBe(false);
      await waitFor(() => {
        expect(onRequestSearch).toHaveBeenCalled();
      });
      expect(screen.queryByRole('dialog', { name: 'Edit link' })).not.toBeInTheDocument();
    });

    it('saves and requests search on Cmd+Shift+K', async () => {
      const onRequestSearch = vi.fn();
      const onUpdate = vi.fn().mockResolvedValue(undefined);
      render(<Editor {...defaultProps} onUpdate={onUpdate} onRequestSearch={onRequestSearch} />);

      const titleInput = screen.getByDisplayValue('Test Note');
      fireEvent.change(titleInput, { target: { value: 'Changed' } });

      fireEvent.keyDown(document, {
        key: 'K',
        metaKey: true,
        shiftKey: true,
      });

      await waitFor(() => {
        expect(onUpdate).toHaveBeenCalled();
        expect(onRequestSearch).toHaveBeenCalled();
      });
    });

    it('does not request search when save fails on Cmd+Shift+K', async () => {
      const onRequestSearch = vi.fn();
      const onUpdate = vi.fn().mockRejectedValue(new Error('save failed'));
      render(<Editor {...defaultProps} onUpdate={onUpdate} onRequestSearch={onRequestSearch} />);

      const titleInput = screen.getByDisplayValue('Test Note');
      fireEvent.change(titleInput, { target: { value: 'Changed' } });

      fireEvent.keyDown(document, {
        key: 'K',
        ctrlKey: true,
        shiftKey: true,
      });

      await waitFor(() => {
        expect(onUpdate).toHaveBeenCalled();
      });

      expect(onRequestSearch).not.toHaveBeenCalled();
    });

    describe('new note (item 44)', () => {
      it('saves, then starts a new note on Ctrl+Alt+N from the title', async () => {
        const onNewNote = vi.fn();
        const onUpdate = vi.fn().mockResolvedValue(undefined);
        render(<Editor {...defaultProps} onUpdate={onUpdate} onNewNote={onNewNote} />);
        const titleInput = screen.getByDisplayValue('Test Note');
        fireEvent.change(titleInput, { target: { value: 'Changed' } });

        const notPrevented = fireEvent.keyDown(titleInput, { key: 'n', code: 'KeyN', ctrlKey: true, altKey: true });

        expect(notPrevented).toBe(false);
        await waitFor(() => expect(onNewNote).toHaveBeenCalledOnce());
        expect(onUpdate).toHaveBeenCalled();
      });

      it('reads the key code for Cmd+Option+N, where Option changes the key', async () => {
        const onNewNote = vi.fn();
        render(<Editor {...defaultProps} onNewNote={onNewNote} />);
        fireEvent.keyDown(window, { key: '˜', code: 'KeyN', metaKey: true, altKey: true });
        await waitFor(() => expect(onNewNote).toHaveBeenCalledOnce());
      });

      it('accepts Cmd/Ctrl+N, which reaches the page in the installed app', async () => {
        const onNewNote = vi.fn();
        render(<Editor {...defaultProps} onNewNote={onNewNote} />);
        fireEvent.keyDown(window, { key: 'n', code: 'KeyN', ctrlKey: true });
        await waitFor(() => expect(onNewNote).toHaveBeenCalledOnce());
      });

      it('starts one note for two quick presses while the save runs', async () => {
        const onNewNote = vi.fn();
        let finishSave: () => void = () => {};
        const onUpdate = vi.fn(() => new Promise<void>((resolve) => { finishSave = resolve; }));
        render(<Editor {...defaultProps} onUpdate={onUpdate} onNewNote={onNewNote} />);
        fireEvent.change(screen.getByDisplayValue('Test Note'), { target: { value: 'Changed' } });

        fireEvent.keyDown(window, { key: 'n', code: 'KeyN', ctrlKey: true, altKey: true });
        fireEvent.keyDown(window, { key: 'n', code: 'KeyN', ctrlKey: true, altKey: true });
        await waitFor(() => expect(onUpdate).toHaveBeenCalled());
        await act(async () => { finishSave(); });

        await waitFor(() => expect(onNewNote).toHaveBeenCalledOnce());
      });

      it('keeps the note open when the save fails', async () => {
        const onNewNote = vi.fn();
        const onUpdate = vi.fn().mockRejectedValue(new Error('save failed'));
        render(<Editor {...defaultProps} onUpdate={onUpdate} onNewNote={onNewNote} />);
        fireEvent.change(screen.getByDisplayValue('Test Note'), { target: { value: 'Changed' } });

        fireEvent.keyDown(window, { key: 'n', code: 'KeyN', ctrlKey: true, altKey: true });

        await waitFor(() => expect(onUpdate).toHaveBeenCalled());
        expect(onNewNote).not.toHaveBeenCalled();
        expect(screen.getByDisplayValue('Changed')).toBeInTheDocument();
      });

      describe('New note buttons', () => {
        const headerNewNote = () =>
          within(screen.getByTestId('editor-header-actions')).getByRole('button', { name: 'New note' });
        it('saves, then starts a new note', async () => {
          const onNewNote = vi.fn();
          const onUpdate = vi.fn().mockResolvedValue(undefined);
          render(<Editor {...defaultProps} onUpdate={onUpdate} onNewNote={onNewNote} />);
          fireEvent.change(screen.getByDisplayValue('Test Note'), { target: { value: 'Changed' } });

          fireEvent.click(headerNewNote());

          await waitFor(() => expect(onNewNote).toHaveBeenCalledOnce());
          expect(onUpdate).toHaveBeenCalledWith(expect.objectContaining({ title: 'Changed' }));
          expect(onUpdate.mock.invocationCallOrder[0]).toBeLessThan(onNewNote.mock.invocationCallOrder[0]);
        });

        it('keeps the note and its words open when the save fails', async () => {
          const onNewNote = vi.fn();
          const onUpdate = vi.fn().mockRejectedValue(new Error('Disk unavailable'));
          render(<Editor {...defaultProps} onUpdate={onUpdate} onNewNote={onNewNote} />);
          fireEvent.change(screen.getByDisplayValue('Test Note'), { target: { value: 'Unsaved words' } });

          fireEvent.click(headerNewNote());

          await waitFor(() => expect(screen.getByRole('button', { name: 'Retry' })).toBeInTheDocument());
          expect(onNewNote).not.toHaveBeenCalled();
          expect(screen.getByDisplayValue('Unsaved words')).toBeInTheDocument();

          // A second click while the save still fails does not let the note go either.
          fireEvent.click(headerNewNote());
          await act(async () => { await Promise.resolve(); });
          expect(onNewNote).not.toHaveBeenCalled();
          expect(screen.getByDisplayValue('Unsaved words')).toBeInTheDocument();
        });

        it('the footer button, for phones, takes the same path and keeps a failed draft', async () => {
          const onNewNote = vi.fn();
          const onUpdate = vi.fn().mockRejectedValueOnce(new Error('Disk unavailable')).mockResolvedValue(undefined);
          render(<Editor {...defaultProps} onUpdate={onUpdate} onNewNote={onNewNote} />);
          fireEvent.change(screen.getByDisplayValue('Test Note'), { target: { value: 'Footer words' } });

          fireEvent.click(screen.getByTestId('editor-footer-new-note'));
          await waitFor(() => expect(screen.getByRole('button', { name: 'Retry' })).toBeInTheDocument());
          expect(onNewNote).not.toHaveBeenCalled();
          expect(screen.getByDisplayValue('Footer words')).toBeInTheDocument();

          fireEvent.click(screen.getByTestId('editor-footer-new-note'));
          await waitFor(() => expect(onNewNote).toHaveBeenCalledOnce());
        });

        it('starts one note for two quick clicks while the save runs', async () => {
          const onNewNote = vi.fn();
          let finishSave: () => void = () => {};
          const onUpdate = vi.fn(() => new Promise<void>((resolve) => { finishSave = resolve; }));
          render(<Editor {...defaultProps} onUpdate={onUpdate} onNewNote={onNewNote} />);
          fireEvent.change(screen.getByDisplayValue('Test Note'), { target: { value: 'Changed' } });

          const button = headerNewNote();
          fireEvent.click(button);
          fireEvent.click(button);
          await waitFor(() => expect(onUpdate).toHaveBeenCalled());
          await act(async () => { finishSave(); });

          await waitFor(() => expect(onNewNote).toHaveBeenCalledOnce());
        });

        it('is absent where there is no new-note path, as in the practice space', () => {
          render(<Editor {...defaultProps} />);
          expect(screen.queryAllByRole('button', { name: 'New note' })).toHaveLength(0);
        });

        it('is disabled while the note is released on another device', () => {
          render(<Editor {...defaultProps} onNewNote={vi.fn()} releasedElsewhere />);
          expect(headerNewNote()).toBeDisabled();
          expect(screen.getByTestId('editor-footer-new-note')).toBeDisabled();
        });

        it('names its shortcut', () => {
          render(<Editor {...defaultProps} onNewNote={vi.fn()} />);
          expect(headerNewNote()).toHaveAttribute('aria-keyshortcuts', expect.stringMatching(/\+Alt\+N$/));
        });
      });

      it('does nothing from a field outside the note', async () => {
        const onNewNote = vi.fn();
        render(<Editor {...defaultProps} onNewNote={onNewNote} />);
        const field = document.createElement('input');
        document.body.appendChild(field);
        try {
          const notPrevented = fireEvent.keyDown(field, { key: 'n', code: 'KeyN', ctrlKey: true, altKey: true });
          await act(async () => { await new Promise((resolve) => setTimeout(resolve, 0)); });
          expect(notPrevented).toBe(true);
          expect(onNewNote).not.toHaveBeenCalled();
        } finally {
          field.remove();
        }
      });

      it('does nothing behind an open dialog', async () => {
        const onNewNote = vi.fn();
        const dialog = document.createElement('div');
        dialog.setAttribute('role', 'dialog');
        document.body.appendChild(dialog);
        try {
          render(<Editor {...defaultProps} onNewNote={onNewNote} />);
          fireEvent.keyDown(window, { key: 'n', code: 'KeyN', ctrlKey: true, altKey: true });
          await act(async () => { await new Promise((resolve) => setTimeout(resolve, 0)); });
          expect(onNewNote).not.toHaveBeenCalled();
        } finally {
          dialog.remove();
        }
      });

      it('lets AltGr letters through, and does nothing without onNewNote', async () => {
        const onNewNote = vi.fn();
        const { unmount } = render(<Editor {...defaultProps} onNewNote={onNewNote} />);
        // Polish AltGr+N types n with an acute accent, and reports Ctrl+Alt.
        const altGr = fireEvent.keyDown(window, { key: 'ń', code: 'KeyN', ctrlKey: true, altKey: true });
        await act(async () => { await new Promise((resolve) => setTimeout(resolve, 0)); });
        expect(altGr).toBe(true);
        expect(onNewNote).not.toHaveBeenCalled();
        unmount();

        // The practice space passes no onNewNote.
        render(<Editor {...defaultProps} />);
        const demo = fireEvent.keyDown(window, { key: 'n', code: 'KeyN', ctrlKey: true, altKey: true });
        expect(demo).toBe(true);
      });
    });
  });

  it('copies a failed draft without discarding its words and clears the copied indicator', async () => {
    vi.useFakeTimers();
    render(<Editor {...defaultProps} onUpdate={vi.fn().mockRejectedValue(new Error('Disk unavailable'))} />);
    fireEvent.change(screen.getByDisplayValue('Test Note'), { target: { value: 'Rescue me' } });
    fireEvent.keyDown(window, { key: 'Escape' });
    await act(async () => { await Promise.resolve(); });
    fireEvent.click(screen.getByRole('button', { name: 'Copy', exact: true }));
    await act(async () => { await Promise.resolve(); });
    expect(noteClipboard.copyNoteToClipboard).toHaveBeenCalledWith(expect.objectContaining({ title: 'Rescue me' }));
    expect(screen.getByText('Copied')).toBeInTheDocument();
    await act(async () => { await vi.advanceTimersByTimeAsync(2000); });
    expect(screen.queryByText('Copied')).not.toBeInTheDocument();
    vi.useRealTimers();
    expect(screen.queryByRole('alert')).not.toBeInTheDocument();
    expect(defaultProps.onBack).not.toHaveBeenCalled();
  });

  it('says so when the clipboard refuses, keeping the draft and its actions on screen', async () => {
    vi.mocked(noteClipboard.copyNoteToClipboard).mockRejectedValueOnce(new Error('Clipboard blocked'));
    render(<Editor {...defaultProps} onUpdate={vi.fn().mockRejectedValue(new Error('Disk unavailable'))} />);
    fireEvent.change(screen.getByDisplayValue('Test Note'), { target: { value: 'Rescue me' } });
    fireEvent.keyDown(window, { key: 'Escape' });
    await act(async () => { await Promise.resolve(); });
    fireEvent.click(screen.getByRole('button', { name: 'Copy', exact: true }));
    await act(async () => { await Promise.resolve(); });
    expect(screen.getByRole('alert')).toHaveTextContent('Could not copy');
    expect(screen.getByRole('button', { name: 'Copy', exact: true })).toBeInTheDocument();
    expect(defaultProps.onBack).not.toHaveBeenCalled();
  });

  it('keeps the clipboard warning while background checkpoints keep failing', async () => {
    vi.useFakeTimers();
    vi.mocked(noteClipboard.copyNoteToClipboard).mockRejectedValueOnce(new Error('Clipboard blocked'));
    render(<Editor {...defaultProps} onUpdate={vi.fn().mockRejectedValue(new Error('Disk unavailable'))} />);
    fireEvent.change(screen.getByDisplayValue('Test Note'), { target: { value: 'Rescue me' } });
    fireEvent.keyDown(window, { key: 'Escape' });
    await act(async () => { await Promise.resolve(); });
    fireEvent.click(screen.getByRole('button', { name: 'Copy', exact: true }));
    await act(async () => { await Promise.resolve(); });
    expect(screen.getByRole('alert')).toHaveTextContent('Could not copy');

    // The 10s checkpoint retries on its own; failing again fixes nothing.
    await act(async () => { await vi.advanceTimersByTimeAsync(11000); });
    expect(screen.getByRole('alert')).toHaveTextContent('Could not copy');
    vi.useRealTimers();
  });

  it('clears the banner when Retry runs on a draft reverted to its saved text', async () => {
    const onUpdate = vi.fn().mockRejectedValue(new Error('Vault is locked'));
    render(<Editor {...defaultProps} onUpdate={onUpdate} />);
    const title = screen.getByDisplayValue('Test Note');

    fireEvent.change(title, { target: { value: 'Typed while locked' } });
    fireEvent.keyDown(window, { key: 'Escape' });
    await act(async () => { await Promise.resolve(); });
    expect(screen.getByRole('alert')).toHaveTextContent('Not saved');

    // Undo the edit: the note now matches what is already on disk, so there is
    // nothing left unsaved and Retry must say so rather than do nothing.
    fireEvent.change(title, { target: { value: 'Test Note' } });
    fireEvent.click(screen.getByRole('button', { name: 'Retry' }));
    await act(async () => { await Promise.resolve(); });
    expect(screen.queryByRole('alert')).not.toBeInTheDocument();
  });

  describe('save status indicator', () => {
    it('shows saving indicator during save', async () => {
      // Use a deferred promise to control when save completes
      let resolveSave: () => void;
      const savePromise = new Promise<void>((resolve) => {
        resolveSave = resolve;
      });
      const onUpdate = vi.fn().mockReturnValue(savePromise);

      render(<Editor {...defaultProps} onUpdate={onUpdate} />);

      const titleInput = screen.getByDisplayValue('Test Note');
      fireEvent.change(titleInput, { target: { value: 'Changed' } });

      // Trigger save (debounce timeout)
      await act(async () => {
        vi.advanceTimersByTime(1500);
      });

      // Should show "Saving…" while save is in progress
      expect(screen.getByText('Saving…')).toBeInTheDocument();

      // Resolve the save
      await act(async () => {
        resolveSave!();
      });
    });

    it('shows saved indicator after save completes', async () => {
      render(<Editor {...defaultProps} />);

      const titleInput = screen.getByDisplayValue('Test Note');
      fireEvent.change(titleInput, { target: { value: 'Changed' } });

      // Trigger save
      await act(async () => {
        vi.advanceTimersByTime(1500);
      });

      // Wait for promise to resolve and state to update
      await act(async () => {
        await Promise.resolve();
      });

      expect(screen.getByText('Saved here')).toBeInTheDocument();
    });

    // Item 160: a live region only announces changes made after it mounts, so the
    // status region must already be there, empty, before the first save.
    it('announces the save status through a status region that is mounted while idle', async () => {
      render(<Editor {...defaultProps} />);

      const region = () =>
        screen.getAllByRole('status').find((el) => !el.textContent?.includes('Focus mode'));
      expect(region()).toBeDefined();
      expect(region()).toHaveTextContent('');
      const mounted = region();

      fireEvent.change(screen.getByDisplayValue('Test Note'), { target: { value: 'Changed' } });
      await act(async () => {
        vi.advanceTimersByTime(1500);
      });
      await act(async () => {
        await Promise.resolve();
      });

      expect(region()).toBe(mounted);
      expect(mounted).toHaveTextContent('Saved here');
    });

    it('shows error indicator when save fails', async () => {
      const onUpdate = vi.fn().mockRejectedValue(new Error('Save failed'));

      render(<Editor {...defaultProps} onUpdate={onUpdate} />);

      const titleInput = screen.getByDisplayValue('Test Note');
      fireEvent.change(titleInput, { target: { value: 'Changed' } });

      // Trigger save
      await act(async () => {
        vi.advanceTimersByTime(1500);
      });

      // Wait for promise to reject and state to update
      await act(async () => {
        await Promise.resolve();
      });

      // One failure, one message: the actionable banner replaces the header pill,
      // and no empty indicator is left behind in its place.
      expect(screen.getByRole('alert')).toHaveTextContent('Not saved');
      expect(screen.queryByText('Save failed')).toBeNull();
      expect(document.querySelector('[data-save-status]')).toBeNull();
    });
  });

  describe('sync confirmation indicator', () => {
    // Review fix 9: the accent is green, so the state must read without colour.
    const showSynced = async (note: typeof mockNote) => {
      const { rerender } = render(<Editor {...defaultProps} note={note} noteSyncStatus="pending" />);
      await act(async () => {
        vi.advanceTimersByTime(2500);
      });
      rerender(<Editor {...defaultProps} note={note} noteSyncStatus="synced" />);
      return document.querySelector('[data-save-status]') as HTMLElement;
    };

    it('does not show "Synced" or its cloud icon before the server confirms the content hash', async () => {
      const pill = await showSynced({ ...mockNote, contentHash: 'h1', confirmedContentHash: null });
      expect(pill).toHaveTextContent('Saved here');
      expect(pill).not.toHaveTextContent('Synced');
      expect(pill.querySelector('[data-sync-icon="synced"]')).toBeNull();
      expect(pill.querySelector('[data-sync-icon="saved"]')).not.toBeNull();
    });

    it('does not tint the pill green: the word and the icon carry the state', async () => {
      const pill = await showSynced({ ...mockNote, contentHash: 'h1', confirmedContentHash: 'h1' });
      expect(pill.style.color).toBe('var(--color-text-secondary)');
      expect(pill.style.background).toBe('');
      expect(pill.className).not.toContain('italic');
    });

    it('shows "Synced" with the cloud icon once the server hash matches', async () => {
      const pill = await showSynced({ ...mockNote, contentHash: 'h1', confirmedContentHash: 'h1' });
      expect(pill).toHaveTextContent('Synced');
      expect(pill.querySelector('[data-sync-icon="synced"]')).not.toBeNull();
      expect(pill.querySelector('[data-sync-icon="saved"]')).toBeNull();
    });

    it('shows "Saved" when noteSyncStatus transitions from pending to synced', async () => {
      const { rerender } = render(
        <Editor {...defaultProps} noteSyncStatus="pending" />
      );

      // Wait for initial save status to settle to idle
      await act(async () => {
        vi.advanceTimersByTime(2500);
      });

      // Transition to synced
      rerender(<Editor {...defaultProps} noteSyncStatus="synced" />);

      expect(screen.getByText('Saved here')).toBeInTheDocument();
    });

    it('does not show "Saved" if noteSyncStatus was already synced (no transition)', async () => {
      const { rerender } = render(
        <Editor {...defaultProps} noteSyncStatus="synced" />
      );

      // Re-render with same status — no transition
      rerender(<Editor {...defaultProps} noteSyncStatus="synced" />);

      // Should not show saved indicator (no pending→synced transition occurred)
      expect(screen.queryByText('Saved here')).not.toBeInTheDocument();
    });

    it('does not show "Saved" during active save (saveStatus is saving)', async () => {
      // Start with a save in progress
      let resolveSave: () => void;
      const savePromise = new Promise<void>((resolve) => {
        resolveSave = resolve;
      });
      const onUpdate = vi.fn().mockReturnValue(savePromise);

      const { rerender } = render(
        <Editor {...defaultProps} onUpdate={onUpdate} noteSyncStatus="pending" />
      );

      // Trigger a save to put editor in 'saving' state
      const titleInput = screen.getByDisplayValue('Test Note');
      fireEvent.change(titleInput, { target: { value: 'Changed' } });

      await act(async () => {
        vi.advanceTimersByTime(800);
      });

      expect(screen.getByText('Saving…')).toBeInTheDocument();

      // Now transition sync status — should NOT override the 'Saving…' indicator
      rerender(
        <Editor {...defaultProps} onUpdate={onUpdate} noteSyncStatus="synced" />
      );

      // Still showing Saving… not Saved
      expect(screen.getByText('Saving…')).toBeInTheDocument();

      // Cleanup
      await act(async () => {
        resolveSave!();
      });
    });

    it('auto-hides "Saved" indicator after 2 seconds', async () => {
      const { rerender } = render(
        <Editor {...defaultProps} noteSyncStatus="pending" />
      );

      // Wait for initial state to settle to idle
      await act(async () => {
        vi.advanceTimersByTime(2500);
      });

      rerender(<Editor {...defaultProps} noteSyncStatus="synced" />);

      expect(screen.getByText('Saved here')).toBeInTheDocument();

      // Advance 2 seconds
      await act(async () => {
        vi.advanceTimersByTime(2000);
      });

      expect(screen.queryByText('Saved here')).not.toBeInTheDocument();
    });
  });

  describe('tag creation', () => {
    it('calls onCreateTag when create tag clicked', async () => {
      const user = userEvent.setup({ advanceTimers: vi.advanceTimersByTime });
      const onCreateTag = vi.fn();
      render(<Editor {...defaultProps} onCreateTag={onCreateTag} />);

      await user.click(screen.getByText('Create tag'));

      expect(onCreateTag).toHaveBeenCalled();
    });
  });

  describe('remote update detection (2B)', () => {
    it('silently updates editor when remote change arrives on clean editor', async () => {
      const { rerender } = render(<Editor {...defaultProps} />);

      // Verify initial state
      expect(screen.getByDisplayValue('Test Note')).toBeInTheDocument();

      // Simulate remote change arriving via prop update (clean editor — no local edits)
      const updatedNote = createMockNote({
        id: 'note-123',
        title: 'Remote Title',
        content: '<p>Remote content</p>',
        tags: [createMockTag({ id: 'tag-1', name: 'Work' })],
      });
      rerender(<Editor {...defaultProps} note={updatedNote} />);

      // Should silently update — no banner shown
      expect(screen.queryByText('Updated on another device')).not.toBeInTheDocument();
      expect(screen.getByDisplayValue('Remote Title')).toBeInTheDocument();
    });

    it('shows banner when remote change arrives on dirty editor', async () => {
      const onUpdate = vi.fn().mockResolvedValue(undefined);
      const { rerender } = render(<Editor {...defaultProps} onUpdate={onUpdate} />);

      // Make a local edit (dirty the editor)
      const titleInput = screen.getByDisplayValue('Test Note');
      fireEvent.change(titleInput, { target: { value: 'My Local Edit' } });

      // Simulate remote change arriving via prop update
      const updatedNote = createMockNote({
        id: 'note-123',
        title: 'Remote Title',
        content: '<p>Remote content</p>',
        tags: [createMockTag({ id: 'tag-1', name: 'Work' })],
      });
      rerender(<Editor {...defaultProps} note={updatedNote} onUpdate={onUpdate} />);

      // Should show the conflict banner
      expect(screen.getByText('Updated on another device')).toBeInTheDocument();
      expect(screen.getByText('Keep mine')).toBeInTheDocument();
      expect(screen.getByText('Load changes')).toBeInTheDocument();
    });

    it('does not show banner for self-echo (own save returning via props)', async () => {
      const onUpdate = vi.fn().mockResolvedValue(undefined);
      const { rerender } = render(<Editor {...defaultProps} onUpdate={onUpdate} />);

      // Make a local edit
      const titleInput = screen.getByDisplayValue('Test Note');
      fireEvent.change(titleInput, { target: { value: 'My Edit' } });

      // Trigger auto-save
      await act(async () => {
        vi.advanceTimersByTime(800);
      });

      // Wait for the save to complete (updates lastSaved refs)
      await act(async () => {
        await Promise.resolve();
      });

      expect(onUpdate).toHaveBeenCalled();

      // Now simulate the note prop updating to match what we just saved (self-echo)
      const echoedNote = createMockNote({
        id: 'note-123',
        title: 'My Edit',
        content: '<p>Test content</p>',
        tags: [createMockTag({ id: 'tag-1', name: 'Work' })],
      });
      rerender(<Editor {...defaultProps} note={echoedNote} onUpdate={onUpdate} />);

      // Should NOT show the banner — it's our own save echoing back
      expect(screen.queryByText('Updated on another device')).not.toBeInTheDocument();
    });

    it('goes on quietly over half an emoji while someone types', async () => {
      // Like the app: a save is shown at once, and later the note is read from the store again.
      const saves: { title: string; content: string }[] = [];
      type Stored = { title: string; content: string };
      const app = { readAgain: undefined as unknown as (stored: Stored) => void };
      function App() {
        const [note, setNote] = useState(mockNote);
        useEffect(() => { app.readAgain = (stored) => setNote((shown) => ({ ...shown, ...stored })); }, []);
        return <Editor {...defaultProps} note={note} onUpdate={async (next) => {
          saves.push({ title: next.title, content: next.content });
          setNote(next);
        }} />;
      }
      render(<App />);
      const title = screen.getByLabelText('Note title');
      const body = screen.getByTestId('editor-content');
      const pass = (ms: number) => act(async () => { await vi.advanceTimersByTimeAsync(ms); });
      const codes = () => [...(title as HTMLTextAreaElement).value].map((c) => c.codePointAt(0));

      fireEvent.change(title, { target: { value: 'Half \ud83d' } });
      fireEvent.change(body, { target: { value: '<p>half \ud83d</p>' } });
      await pass(800);
      const stored = { title: 'Half \ufffd', content: '<p>half \ufffd</p>' };
      expect(saves).toEqual([stored]);

      // The next words are typed, and then the first save is read back.
      fireEvent.change(body, { target: { value: '<p>half \ud83d more</p>' } });
      act(() => app.readAgain(stored));
      expect(screen.queryByText('Updated on another device')).not.toBeInTheDocument();
      expect(codes().at(-1)).toBe(0xd83d);
      await pass(800);
      expect(saves).toHaveLength(2);

      // Once the second is read back too, nothing is left to save, however long the note stays open.
      act(() => app.readAgain({ ...stored, content: '<p>half \ufffd more</p>' }));
      await pass(10_000);
      expect(saves).toHaveLength(2);

      // The second half completes the emoji, as some keyboards send it.
      fireEvent.change(title, { target: { value: 'Half \ud83d\ude00' } });
      expect(codes().at(-1)).toBe(0x1f600);
      await pass(800);
      expect(saves.at(-1)?.title).toBe('Half \ud83d\ude00');
    });

    it('"Load changes" applies remote content and dismisses banner', async () => {
      const user = userEvent.setup({ advanceTimers: vi.advanceTimersByTime });
      const onUpdate = vi.fn().mockResolvedValue(undefined);
      const { rerender } = render(<Editor {...defaultProps} onUpdate={onUpdate} />);

      // Dirty the editor
      const titleInput = screen.getByDisplayValue('Test Note');
      fireEvent.change(titleInput, { target: { value: 'My Local Edit' } });

      // Remote change arrives
      const updatedNote = createMockNote({
        id: 'note-123',
        title: 'Remote Title',
        content: '<p>Remote content</p>',
        tags: [createMockTag({ id: 'tag-1', name: 'Work' })],
      });
      rerender(<Editor {...defaultProps} note={updatedNote} onUpdate={onUpdate} />);

      // Click "Load changes". The writer's words are kept as a new note first.
      await user.click(screen.getByText('Load changes'));
      await waitFor(() => expect(screen.queryByText('Updated on another device')).not.toBeInTheDocument());
      expect(keepMock.keepReleasedDraft).toHaveBeenCalledWith(
        'user-123', null, 'My Local Edit (my version)', '<p>Test content</p>',
        expect.objectContaining({ id: 'note-123', pinned: false }), mockTags, 'Your version was kept as a new note.',
      );

      // Title should be remote
      expect(screen.getByDisplayValue('Remote Title')).toBeInTheDocument();
    });

    it('"Keep mine" dismisses banner and prevents reappearance', async () => {
      const user = userEvent.setup({ advanceTimers: vi.advanceTimersByTime });
      const onUpdate = vi.fn().mockResolvedValue(undefined);
      const { rerender } = render(<Editor {...defaultProps} onUpdate={onUpdate} />);

      // Dirty the editor
      const titleInput = screen.getByDisplayValue('Test Note');
      fireEvent.change(titleInput, { target: { value: 'My Local Edit' } });

      // Remote change arrives
      const remoteNote = createMockNote({
        id: 'note-123',
        title: 'Remote Title',
        content: '<p>Remote content</p>',
        tags: [createMockTag({ id: 'tag-1', name: 'Work' })],
      });
      rerender(<Editor {...defaultProps} note={remoteNote} onUpdate={onUpdate} />);
      expect(screen.getByText('Updated on another device')).toBeInTheDocument();

      // Click "Keep mine"
      await user.click(screen.getByText('Keep mine'));

      // Banner should be gone, local edit should remain
      expect(screen.queryByText('Updated on another device')).not.toBeInTheDocument();
      expect(screen.getByDisplayValue('My Local Edit')).toBeInTheDocument();

      // Simulate another rehydration with the SAME remote content
      // (e.g., sync pulls remote changes again)
      rerender(<Editor {...defaultProps} note={remoteNote} onUpdate={onUpdate} />);

      // Banner should NOT reappear — this version was already dismissed
      expect(screen.queryByText('Updated on another device')).not.toBeInTheDocument();
    });

    it('does not show false banner during own save (optimistic update race)', async () => {
      // This tests the fix for finding #2: the optimistic setNotes() in
      // handleNoteUpdate can trigger a re-render before lastSaved refs
      // were updated. The fix moves ref updates before the async call.
      const onUpdate = vi.fn().mockImplementation(async (updatedNote: unknown) => {
        // Simulate what handleNoteUpdate does: nothing observable here,
        // but the key is that onUpdate is async
        await Promise.resolve();
        return updatedNote;
      });

      const { rerender } = render(<Editor {...defaultProps} onUpdate={onUpdate} />);

      // Make a local edit
      const titleInput = screen.getByDisplayValue('Test Note');
      fireEvent.change(titleInput, { target: { value: 'Saving This' } });

      // Trigger auto-save
      await act(async () => {
        vi.advanceTimersByTime(800);
      });

      // Simulate the optimistic update arriving as a prop change
      // WHILE the save is still in flight
      const optimisticNote = createMockNote({
        id: 'note-123',
        title: 'Saving This',
        content: '<p>Test content</p>',
        tags: [createMockTag({ id: 'tag-1', name: 'Work' })],
      });
      rerender(<Editor {...defaultProps} note={optimisticNote} onUpdate={onUpdate} />);

      // Should NOT show the banner — this is our own save, not a remote update
      expect(screen.queryByText('Updated on another device')).not.toBeInTheDocument();
    });
    it('does not show the banner for tag-only prop changes', () => {
      const { rerender } = render(<Editor {...defaultProps} />);

      const titleInput = screen.getByDisplayValue('Test Note');
      fireEvent.change(titleInput, { target: { value: 'My Local Edit' } });

      const tagOnlyUpdate = createMockNote({
        id: 'note-123',
        title: 'Test Note',
        content: '<p>Test content</p>',
        tags: [
          createMockTag({ id: 'tag-1', name: 'Work' }),
          createMockTag({ id: 'tag-2', name: 'Personal' }),
        ],
      });

      rerender(<Editor {...defaultProps} note={tagOnlyUpdate} />);

      expect(screen.queryByText('Updated on another device')).not.toBeInTheDocument();
      expect(screen.getByDisplayValue('My Local Edit')).toBeInTheDocument();
    });
  });
  // The header title is a scroll-to-top button. It duplicated the editable title
  // at every width from 640px up (ledger item 83), so the cases that matter are
  // the ones where it must stay hidden.
  describe('header note title', () => {
    type Viewport = { width: number; height: number; touch: boolean };

    const PORTRAIT_PHONE: Viewport = { width: 375, height: 812, touch: true };
    const LANDSCAPE_PHONE: Viewport = { width: 812, height: 375, touch: true };
    const TABLET: Viewport = { width: 820, height: 1180, touch: true };
    const DESKTOP: Viewport = { width: 1440, height: 900, touch: false };

    const VIEWPORTS: [string, Viewport][] = [
      ['a phone in portrait', PORTRAIT_PHONE],
      ['a phone in landscape', LANDSCAPE_PHONE],
      ['a tablet', TABLET],
      ['a desktop', DESKTOP],
    ];

    // Wide enough for the header to hold a breadcrumb beside the save status.
    const ROOMY: [string, Viewport][] = [
      ['a phone in landscape', LANDSCAPE_PHONE],
      ['a tablet', TABLET],
      ['a desktop', DESKTOP],
    ];

    const originalMatchMedia = window.matchMedia;
    const originalWidth = window.innerWidth;
    const originalHeight = window.innerHeight;
    const originalTouchPoints = navigator.maxTouchPoints;

    const define = (target: object, prop: string, value: unknown) => {
      Object.defineProperty(target, prop, { value, writable: true, configurable: true });
    };

    // matchMedia is defined non-configurable in the test setup, so it is assigned
    // rather than redefined, and put back after each test.
    const setMatchMedia = (value: typeof window.matchMedia) => {
      window.matchMedia = value;
    };

    const setViewport = ({ width, height, touch }: Viewport) => {
      define(window, 'innerWidth', width);
      define(window, 'innerHeight', height);
      define(navigator, 'maxTouchPoints', touch ? 5 : 0);
      setMatchMedia(vi.fn().mockImplementation((query: string) => ({
        matches: touch && query.includes('coarse'),
        media: query,
        onchange: null,
        addListener: vi.fn(),
        removeListener: vi.fn(),
        addEventListener: vi.fn(),
        removeEventListener: vi.fn(),
        dispatchEvent: vi.fn(),
      })) as unknown as typeof window.matchMedia);
    };

    // jsdom does no layout, so every offset the measurement reads is 0. Fake the
    // three it needs: the title's bottom edge lands at 128px of scroll content,
    // under a 56px header, so it is out of view from 72px of scroll.
    const HEADER_HEIGHT = 56;
    const SCROLLED_PAST = 400;

    const stubLayout = () => {
      const container = screen.getByTestId('note-editor');
      define(container.querySelector('.editor-sticky-zone')!, 'offsetHeight', HEADER_HEIGHT);
      define(container.querySelector('.editor-writing-area')!, 'offsetTop', HEADER_HEIGHT);
      define(screen.getByLabelText('Note title'), 'offsetTop', 24);
      define(screen.getByLabelText('Note title'), 'offsetHeight', 48);
      return container;
    };

    const scrollTo = (container: HTMLElement, top: number) => {
      define(container, 'scrollTop', top);
      act(() => {
        fireEvent.scroll(container);
      });
    };

    const headerTitle = () => screen.getByTestId('header-note-title');
    const titleButtons = (name: string) => screen.queryAllByRole('button', { name });

    beforeEach(() => {
      // Run the rAF callbacks inline so a scroll settles within the test.
      vi.spyOn(window, 'requestAnimationFrame').mockImplementation((cb: FrameRequestCallback) => {
        cb(0);
        return 0;
      });
    });

    afterEach(() => {
      setMatchMedia(originalMatchMedia);
      define(window, 'innerWidth', originalWidth);
      define(window, 'innerHeight', originalHeight);
      define(navigator, 'maxTouchPoints', originalTouchPoints);
    });

    it.each(VIEWPORTS)('shows one title at the top of the note on %s', (_label, viewport) => {
      setViewport(viewport);
      render(<Editor {...defaultProps} />);
      stubLayout();

      expect(headerTitle()).not.toBeVisible();
      expect(titleButtons('Test Note')).toHaveLength(0);
      expect(screen.getByLabelText('Note title')).toHaveValue('Test Note');
    });

    it.each(ROOMY)('shows one title once the editable title has scrolled away on %s', (_label, viewport) => {
      setViewport(viewport);
      render(<Editor {...defaultProps} />);
      const container = stubLayout();

      scrollTo(container, SCROLLED_PAST);

      expect(headerTitle()).toBeVisible();
      expect(titleButtons('Test Note')).toHaveLength(1);

      // ...and hides again on the way back up, so the two are never both on screen.
      scrollTo(container, 0);
      expect(headerTitle()).not.toBeVisible();
      expect(titleButtons('Test Note')).toHaveLength(0);
    });

    it('leaves a phone in portrait with no header title however far it scrolls', () => {
      setViewport(PORTRAIT_PHONE);
      render(<Editor {...defaultProps} />);
      const container = stubLayout();

      scrollTo(container, SCROLLED_PAST);
      expect(headerTitle()).not.toBeVisible();

      scrollTo(container, SCROLLED_PAST * 10);
      expect(headerTitle()).not.toBeVisible();
      expect(titleButtons('Test Note')).toHaveLength(0);
    });

    it('picks the header title up when a scrolled phone is turned into landscape', () => {
      setViewport(PORTRAIT_PHONE);
      render(<Editor {...defaultProps} />);
      const container = stubLayout();

      scrollTo(container, SCROLLED_PAST);
      expect(headerTitle()).not.toBeVisible();

      // Rotating crosses the width test without a scroll event of its own.
      setViewport(LANDSCAPE_PHONE);
      act(() => {
        fireEvent(window, new Event('resize'));
      });

      expect(headerTitle()).toBeVisible();
      expect(titleButtons('Test Note')).toHaveLength(1);
    });

    it('holds the header title back until the title is under the header, not at the first pixel', () => {
      setViewport(DESKTOP);
      render(<Editor {...defaultProps} />);
      const container = stubLayout();

      scrollTo(container, 71); // Title bottom at 128, header 56 — one pixel short
      expect(headerTitle()).not.toBeVisible();

      scrollTo(container, 72);
      expect(headerTitle()).toBeVisible();
    });

    it('keeps the header title hidden until layout has placed the editable title', () => {
      setViewport(DESKTOP);
      render(<Editor {...defaultProps} />);
      const container = screen.getByTestId('note-editor');

      // No stubbed offsets: every measurement reads 0, as it does before first paint.
      scrollTo(container, SCROLLED_PAST);

      expect(headerTitle()).not.toBeVisible();
    });

    it('scrolls a long note back to the title on a desktop', () => {
      setViewport(DESKTOP);
      render(<Editor {...defaultProps} />);
      const container = stubLayout();
      const scrollToSpy = vi.fn();
      define(container, 'scrollTo', scrollToSpy);

      scrollTo(container, SCROLLED_PAST);
      fireEvent.click(screen.getByRole('button', { name: 'Test Note' }));

      expect(scrollToSpy).toHaveBeenCalledWith({ top: 0, behavior: 'smooth' });
    });

    it('calls an untitled note Untitled only in the header, once its title scrolls away', () => {
      setViewport(DESKTOP);
      const untitled = createMockNote({ id: 'note-123', title: '', content: '<p>Test content</p>' });
      render(<Editor {...defaultProps} note={untitled} />);
      const container = stubLayout();

      expect(titleButtons('Untitled')).toHaveLength(0);
      expect(screen.getByLabelText('Note title')).toHaveAttribute('placeholder', 'Add a title');

      scrollTo(container, SCROLLED_PAST);
      expect(titleButtons('Untitled')).toHaveLength(1);
    });

    it('does not resurrect the header title in focus mode', () => {
      setViewport(DESKTOP);
      render(<Editor {...defaultProps} />);
      const container = stubLayout();

      scrollTo(container, SCROLLED_PAST);
      expect(headerTitle()).toBeVisible();

      act(() => {
        fireEvent.keyDown(window, { key: 'f', ctrlKey: true, shiftKey: true });
      });
      expect(screen.getByText('Focus mode on')).toBeInTheDocument();
      expect(headerTitle()).not.toBeVisible();

      // Scrolling further inside focus mode must not bring it back either.
      scrollTo(container, SCROLLED_PAST * 2);
      expect(headerTitle()).not.toBeVisible();

      // Leaving focus mode while still scrolled returns it.
      act(() => {
        fireEvent.keyDown(window, { key: 'f', ctrlKey: true, shiftKey: true });
      });
      expect(headerTitle()).toBeVisible();
    });

    // Chrome that sits above the writing area in flow moves the editable title
    // without a scroll or a resize. Miss that and the header copy is left showing
    // beside a title that is back on screen — the defect, from the other side.
    it('re-measures when the remote-update banner pushes the title back into view', async () => {
      setViewport(DESKTOP);
      const onUpdate = vi.fn().mockResolvedValue(undefined);
      const { rerender } = render(<Editor {...defaultProps} onUpdate={onUpdate} />);
      const container = stubLayout();

      scrollTo(container, 100); // Title bottom at 128, header 56 — just past it
      expect(headerTitle()).toBeVisible();

      // Dirty the editor so the incoming change banners rather than applying.
      fireEvent.change(screen.getByLabelText('Note title'), { target: { value: 'My Local Edit' } });
      // The banner is 80px of new chrome above the writing area, which carries the
      // title back under the reader's eye without moving the scroll position.
      define(container.querySelector('.editor-writing-area')!, 'offsetTop', HEADER_HEIGHT + 80);
      const remote = createMockNote({ id: 'note-123', title: 'Remote Title', content: '<p>Remote</p>' });
      await act(async () => {
        rerender(<Editor {...defaultProps} note={remote} onUpdate={onUpdate} />);
      });

      expect(screen.getByText('Updated on another device')).toBeInTheDocument();
      expect(headerTitle()).not.toBeVisible();
      expect(titleButtons('My Local Edit')).toHaveLength(0);
    });

    it('leaves the header title alone when a rerender changes nothing in flow', async () => {
      setViewport(DESKTOP);
      const { rerender } = render(<Editor {...defaultProps} />);
      const container = stubLayout();

      scrollTo(container, SCROLLED_PAST);
      expect(headerTitle()).toBeVisible();

      await act(async () => {
        rerender(<Editor {...defaultProps} theme="light" />);
      });

      expect(headerTitle()).toBeVisible();
    });

    it('hides the header title again when a different note opens at the top', () => {
      setViewport(DESKTOP);
      const { rerender } = render(<Editor {...defaultProps} />);
      const container = stubLayout();

      scrollTo(container, SCROLLED_PAST);
      expect(headerTitle()).toBeVisible();

      const other = createMockNote({ id: 'note-456', title: 'Other Note', content: '<p>Other</p>' });
      define(container, 'scrollTop', 0);
      rerender(<Editor {...defaultProps} note={other} />);

      expect(headerTitle()).not.toBeVisible();
      expect(titleButtons('Other Note')).toHaveLength(0);
    });
  });

  // Issue #205: a note released on another device while this screen holds words.
  describe('released elsewhere', () => {
    it('reports a clean note as holding nothing unsaved', () => {
      const report = vi.fn();
      render(<Editor {...defaultProps} onDraftStateChange={report} />);
      expect(report).toHaveBeenLastCalledWith({ noteId: 'note-123', unsaved: false });
    });

    it('reports a dirty draft mid-debounce, and clean again once it saves', async () => {
      const report = vi.fn();
      const { rerender } = render(<Editor {...defaultProps} onDraftStateChange={report} />);
      fireEvent.change(screen.getByDisplayValue('Test Note'), { target: { value: 'Half a thought' } });
      expect(report).toHaveBeenLastCalledWith({ noteId: 'note-123', unsaved: true });
      await act(async () => { vi.advanceTimersByTime(800); });
      // App applies the saved note back onto the prop.
      rerender(<Editor {...defaultProps} note={{ ...mockNote, title: 'Half a thought' }} onDraftStateChange={report} />);
      expect(report).toHaveBeenLastCalledWith({ noteId: 'note-123', unsaved: false });
    });

    it('reports a failed save as unsaved, and null on unmount', async () => {
      const report = vi.fn();
      const update = vi.fn().mockRejectedValue(new Error('offline'));
      const { unmount } = render(<Editor {...defaultProps} onUpdate={update} onDraftStateChange={report} />);
      fireEvent.change(screen.getByDisplayValue('Test Note'), { target: { value: 'Words on a train' } });
      await act(async () => { vi.advanceTimersByTime(800); });
      expect(screen.getByRole('alert')).toHaveTextContent('Not saved');
      expect(report).toHaveBeenLastCalledWith({ noteId: 'note-123', unsaved: true });
      unmount();
      expect(report).toHaveBeenLastCalledWith(null);
    });

    it('shows no released banner on an ordinary note', () => {
      render(<Editor {...defaultProps} />);
      expect(screen.queryByTestId('released-draft-banner')).not.toBeInTheDocument();
    });

    it('keeps the draft on screen, replaces Not saved, and stops writing when released', async () => {
      const update = vi.fn().mockRejectedValue(new Error('offline'));
      const props = { ...defaultProps, onUpdate: update };
      const { rerender } = render(<Editor {...props} />);
      fireEvent.change(screen.getByDisplayValue('Test Note'), { target: { value: 'Words on a train' } });
      await act(async () => { vi.advanceTimersByTime(800); });
      expect(update).toHaveBeenCalledTimes(1);

      rerender(<Editor {...props} releasedElsewhere />);
      const banner = screen.getByRole('alert');
      expect(banner).toHaveTextContent('released on another device');
      expect(banner).not.toHaveTextContent('Not saved');
      expect(screen.getByDisplayValue('Words on a train')).toBeInTheDocument();

      // Neither more typing, the checkpoint, Escape, nor hiding the page writes.
      fireEvent.change(screen.getByDisplayValue('Words on a train'), { target: { value: 'Words on a late train' } });
      await act(async () => { vi.advanceTimersByTime(12_000); });
      fireEvent.keyDown(window, { key: 'Escape' });
      window.dispatchEvent(new Event('pagehide'));
      await act(async () => { await Promise.resolve(); });
      expect(update).toHaveBeenCalledTimes(1);
      expect(defaultProps.onBack).not.toHaveBeenCalled();
      expect(screen.getByDisplayValue('Words on a late train')).toBeInTheDocument();
    });

    it('copies the draft without leaving', async () => {
      render(<Editor {...defaultProps} note={mockNote} releasedElsewhere />);
      fireEvent.change(screen.getByDisplayValue('Test Note'), { target: { value: 'Copy me' } });
      fireEvent.click(screen.getByRole('button', { name: 'Copy' }));
      await act(async () => { await Promise.resolve(); });
      expect(noteClipboard.copyNoteToClipboard).toHaveBeenCalledWith(expect.objectContaining({ title: 'Copy me' }));
      expect(defaultProps.onBack).not.toHaveBeenCalled();
      expect(screen.getByTestId('released-draft-banner')).toBeInTheDocument();
    });

    it('keeps the draft as a new note, and says so if that fails', async () => {
      const kept = createMockNote({ id: 'kept', title: 'Keep me' });
      keepMock.keepReleasedDraft.mockReset()
        .mockRejectedValueOnce(new Error('vault locked'))
        .mockResolvedValue(kept);
      const onKept = vi.fn();
      const keys = {} as DerivedKeys;
      render(<Editor {...defaultProps} releasedElsewhere vaultKeys={keys} onKeptReleasedDraft={onKept} />);
      fireEvent.change(screen.getByDisplayValue('Test Note'), { target: { value: 'Keep me' } });
      const keepButton = () => screen.getByRole('button', { name: 'Keep as new note' });

      fireEvent.click(keepButton());
      await act(async () => { await Promise.resolve(); });
      // The released copy and the live tags, so the new note keeps its pin and tags.
      expect(keepMock.keepReleasedDraft).toHaveBeenCalledWith('user-123', keys, 'Keep me', '<p>Test content</p>', mockNote, mockTags);
      expect(onKept).not.toHaveBeenCalled();
      expect(screen.getByRole('alert')).toHaveTextContent('Could not keep them as a new note');
      expect(screen.getByDisplayValue('Keep me')).toBeInTheDocument();

      fireEvent.click(keepButton());
      await act(async () => { await Promise.resolve(); });
      expect(onKept).toHaveBeenCalledWith(kept);
      expect(screen.getByRole('alert')).not.toHaveTextContent('Could not keep');
    });

    it('lets go only when the writer asks', () => {
      render(<Editor {...defaultProps} releasedElsewhere />);
      expect(defaultProps.onBack).not.toHaveBeenCalled();
      fireEvent.click(screen.getByRole('button', { name: 'Let go' }));
      expect(defaultProps.onBack).toHaveBeenCalledTimes(1);
    });

    it('lets go through the dedicated handler when one is given', () => {
      const letGo = vi.fn();
      render(<Editor {...defaultProps} releasedElsewhere onLetGoReleasedDraft={letGo} />);
      fireEvent.click(screen.getByRole('button', { name: 'Let go' }));
      expect(letGo).toHaveBeenCalledTimes(1);
      expect(defaultProps.onBack).not.toHaveBeenCalled();
    });

    it('offers no delete or tagging on a released note', async () => {
      const user = userEvent.setup({ advanceTimers: vi.advanceTimersByTime });
      render(<Editor {...defaultProps} releasedElsewhere />);
      await user.click(screen.getByRole('button', { name: 'Note actions' }));
      const del = screen.getByRole('menuitem', { name: 'Delete note' });
      expect(del).toBeDisabled();
      expect(screen.queryByTestId('tag-selector')).not.toBeInTheDocument();
      // Roving focus skips it: End lands on the last enabled item.
      await user.keyboard('{End}');
      expect(screen.getByRole('menuitem', { name: 'Download (.md)' })).toHaveFocus();
      await user.click(del);
      expect(screen.queryByText('Let this note fade?')).not.toBeInTheDocument();
    });

    it('closes an open delete dialog when the note is released', async () => {
      const user = userEvent.setup({ advanceTimers: vi.advanceTimersByTime });
      const { rerender } = render(<Editor {...defaultProps} />);
      await chooseDelete(user);
      expect(screen.getByText('Let this note fade?')).toBeInTheDocument();
      rerender(<Editor {...defaultProps} releasedElsewhere />);
      expect(screen.queryByText('Let this note fade?')).not.toBeInTheDocument();
    });

    it('starts the released banner without an earlier copy failure', async () => {
      vi.mocked(noteClipboard.copyNoteToClipboard).mockRejectedValueOnce(new Error('denied'));
      const update = vi.fn().mockRejectedValue(new Error('offline'));
      const { rerender } = render(<Editor {...defaultProps} onUpdate={update} />);
      fireEvent.change(screen.getByDisplayValue('Test Note'), { target: { value: 'Words' } });
      await act(async () => { vi.advanceTimersByTime(800); });
      fireEvent.click(screen.getByRole('button', { name: 'Copy' }));
      await act(async () => { await Promise.resolve(); });
      expect(screen.getByRole('alert')).toHaveTextContent('Could not copy');
      rerender(<Editor {...defaultProps} onUpdate={update} releasedElsewhere />);
      expect(screen.getByRole('alert')).not.toHaveTextContent('Could not copy');
    });

    it('keeps words typed during Keep when the parent switches notes inside the callback', async () => {
      let finishWrite: () => void = () => {};
      const kept = createMockNote({ id: 'kept', title: 'First words', content: '<p>Test content</p>' });
      keepMock.keepReleasedDraft.mockReset().mockImplementation(
        () => new Promise((resolve) => { finishWrite = () => resolve(kept); })
      );
      const update = vi.fn();
      function Parent() {
        const [current, setCurrent] = useState<{ note: typeof mockNote; released: boolean }>({ note: mockNote, released: true });
        // As App does: the switch to the new note is scheduled inside the callback, and
        // a save updates the list before it is written.
        return <KeyedEditor {...defaultProps} note={current.note} releasedElsewhere={current.released}
          onUpdate={async (note) => {
            update(note);
            setCurrent((c) => (c.note.id === note.id ? { ...c, note } : c));
          }}
          onKeptReleasedDraft={(note) => setCurrent({ note, released: false })} />;
      }
      render(<Parent />);
      fireEvent.change(screen.getByDisplayValue('Test Note'), { target: { value: 'First words' } });
      fireEvent.click(screen.getByRole('button', { name: 'Keep as new note' }));
      fireEvent.change(screen.getByDisplayValue('First words'), { target: { value: 'First words, and more' } });
      await act(async () => { finishWrite(); await Promise.resolve(); await Promise.resolve(); });
      expect(screen.getByDisplayValue('First words, and more')).toBeInTheDocument();
      // The newer words went into the kept note, never into the released one.
      expect(update).toHaveBeenCalledTimes(1);
      expect(update).toHaveBeenCalledWith(expect.objectContaining({ id: 'kept', title: 'First words, and more' }));
    });

    it('does not hold the editor open for the writer\'s own delete of a failed draft', async () => {
      const user = userEvent.setup({ advanceTimers: vi.advanceTimersByTime });
      const report = vi.fn();
      const update = vi.fn().mockRejectedValue(new Error('offline'));
      const onDelete = vi.fn().mockResolvedValue(true);
      render(<KeyedEditor {...defaultProps} onUpdate={update} onDelete={onDelete} onDraftStateChange={report} />);
      fireEvent.change(screen.getByDisplayValue('Test Note'), { target: { value: 'Unsaved' } });
      await act(async () => { vi.advanceTimersByTime(800); });
      expect(report).toHaveBeenLastCalledWith({ noteId: 'note-123', unsaved: true });

      await chooseDelete(user);
      await user.click(screen.getByRole('button', { name: 'Let it fade' }));
      // Reported clean before the delete runs, so App closes the note as asked.
      const cleanCall = report.mock.calls.findIndex(([state]) => state?.unsaved === false);
      expect(cleanCall).toBeGreaterThan(-1);
      expect(report.mock.invocationCallOrder[cleanCall]).toBeLessThan(onDelete.mock.invocationCallOrder[0]);
      expect(report).toHaveBeenLastCalledWith({ noteId: 'note-123', unsaved: false });
    });

    it('reports the draft unsaved again if the writer\'s own delete fails', async () => {
      const user = userEvent.setup({ advanceTimers: vi.advanceTimersByTime });
      const report = vi.fn();
      const update = vi.fn().mockRejectedValue(new Error('offline'));
      const onDelete = vi.fn().mockResolvedValue(false);
      render(<KeyedEditor {...defaultProps} onUpdate={update} onDelete={onDelete} onDraftStateChange={report} />);
      fireEvent.change(screen.getByDisplayValue('Test Note'), { target: { value: 'Unsaved' } });
      await act(async () => { vi.advanceTimersByTime(800); });
      await chooseDelete(user);
      await user.click(screen.getByRole('button', { name: 'Let it fade' }));
      await act(async () => { await Promise.resolve(); });
      expect(report).toHaveBeenLastCalledWith({ noteId: 'note-123', unsaved: true });
    });

    it('resumes saving when the note comes back', async () => {
      const update = vi.fn().mockResolvedValue(undefined);
      const { rerender } = render(<KeyedEditor {...defaultProps} onUpdate={update} releasedElsewhere />);
      fireEvent.change(screen.getByDisplayValue('Test Note'), { target: { value: 'Back again' } });
      await act(async () => { vi.advanceTimersByTime(800); });
      expect(update).not.toHaveBeenCalled();

      rerender(<KeyedEditor {...defaultProps} onUpdate={update} />);
      await act(async () => { vi.advanceTimersByTime(800); });
      expect(update).toHaveBeenCalledWith(expect.objectContaining({ title: 'Back again' }));
      expect(screen.queryByTestId('released-draft-banner')).not.toBeInTheDocument();
    });
  });

  describe('practice editor unencrypted label', () => {
    it('shows the unencrypted browser-local label in demo mode', () => {
      render(<KeyedEditor {...defaultProps} isDemo />);
      expect(screen.getByTestId('demo-editor-notice')).toHaveTextContent(
        'Demo · saved in this browser · not encrypted',
      );
    });

    it('never shows the unencrypted label for a signed-in note', () => {
      render(<KeyedEditor {...defaultProps} />);
      expect(screen.queryByTestId('demo-editor-notice')).not.toBeInTheDocument();
      expect(screen.queryByText(/not encrypted/i)).not.toBeInTheDocument();
    });
  });

  describe('note switch while saving (issue #285)', () => {
    const noteB = createMockNote({
      id: 'note-456',
      title: 'Second Note',
      content: '<p>Second content</p>',
      tags: [],
    });

    it('does not show the first note’s saved status on the next note when switched mid-save', async () => {
      let resolveFirstSave!: () => void;
      const onUpdate = vi.fn().mockImplementation(
        () => new Promise<void>((resolve) => { resolveFirstSave = resolve; })
      );

      const { container, rerender } = render(<KeyedEditor {...defaultProps} onUpdate={onUpdate} />);

      fireEvent.change(screen.getByDisplayValue('Test Note'), { target: { value: 'Edited A' } });
      await act(async () => { vi.advanceTimersByTime(800); });
      expect(onUpdate).toHaveBeenCalledTimes(1);
      expect(container.querySelector('[data-save-status="saving"]')).not.toBeNull();

      // Switch to note B while note A's save is still in flight.
      rerender(<KeyedEditor {...defaultProps} note={noteB} onUpdate={onUpdate} />);
      expect(screen.getByDisplayValue('Second Note')).toBeInTheDocument();
      expect(container.querySelector('[data-save-status]')).toBeNull();

      // Note A's save resolves after the switch.
      await act(async () => {
        resolveFirstSave();
        await Promise.resolve();
      });

      expect(container.querySelector('[data-save-status]')).toBeNull();
      expect(screen.queryByRole('alert')).not.toBeInTheDocument();
    });

    it('does not show the first note’s failed-save banner on the next note when switched mid-save', async () => {
      let rejectFirstSave!: (err: Error) => void;
      const onUpdate = vi.fn().mockImplementation(
        () => new Promise<void>((_, reject) => { rejectFirstSave = reject; })
      );

      const { container, rerender } = render(<KeyedEditor {...defaultProps} onUpdate={onUpdate} />);

      fireEvent.change(screen.getByDisplayValue('Test Note'), { target: { value: 'Edited A' } });
      await act(async () => { vi.advanceTimersByTime(800); });
      expect(onUpdate).toHaveBeenCalledTimes(1);

      // Switch to note B while note A's save is still in flight.
      rerender(<KeyedEditor {...defaultProps} note={noteB} onUpdate={onUpdate} />);

      // Note A's save fails after the switch: must not appear as note B's error banner or status.
      await act(async () => {
        rejectFirstSave(new Error('offline'));
        await Promise.resolve();
      });

      expect(container.querySelector('[data-save-status]')).toBeNull();
      expect(screen.queryByRole('alert')).not.toBeInTheDocument();
    });

    it('does not flash Saved when switching from a pending note to a synced note', () => {
      const { container, rerender } = render(
        <KeyedEditor {...defaultProps} note={mockNote} noteSyncStatus="pending" />
      );
      expect(container.querySelector('[data-save-status]')).toBeNull();

      rerender(<KeyedEditor {...defaultProps} note={noteB} noteSyncStatus="synced" />);
      expect(container.querySelector('[data-save-status]')).toBeNull();
    });

    it('ignores an older in-flight save for note A after switching A -> B -> A', async () => {
      let resolveOldSave!: () => void;
      const onUpdate = vi.fn().mockImplementation(
        () => new Promise<void>((resolve) => { resolveOldSave = resolve; })
      );

      const { container, rerender } = render(<KeyedEditor {...defaultProps} onUpdate={onUpdate} />);

      fireEvent.change(screen.getByDisplayValue('Test Note'), { target: { value: 'Older edit' } });
      await act(async () => { vi.advanceTimersByTime(800); });
      expect(onUpdate).toHaveBeenCalledTimes(1);

      // Switch A -> B -> A while the older save is still in flight.
      rerender(<KeyedEditor {...defaultProps} note={noteB} onUpdate={onUpdate} />);
      rerender(<KeyedEditor {...defaultProps} note={mockNote} onUpdate={onUpdate} />);
      expect(container.querySelector('[data-save-status]')).toBeNull();

      // The older save settles after returning to A: the per-switch token must reject it.
      await act(async () => {
        resolveOldSave();
        await Promise.resolve();
      });

      expect(container.querySelector('[data-save-status]')).toBeNull();
      expect(screen.queryByRole('alert')).not.toBeInTheDocument();
    });

    it('keeps the kept note clean when a pre-release in-flight save settles after Keep as new note switches notes', async () => {
      let rejectOldSave!: (err: Error) => void;
      const onUpdate = vi.fn().mockImplementation(
        () => new Promise<void>((_, reject) => { rejectOldSave = reject; })
      );
      const kept = createMockNote({ id: 'kept-note', title: 'Draft before release', content: '<p>Test content</p>' });
      keepMock.keepReleasedDraft.mockReset().mockResolvedValue(kept);

      function Parent() {
        const [current, setCurrent] = useState<{ note: typeof mockNote; released: boolean }>({
          note: mockNote,
          released: false,
        });
        return (
          <>
            <button
              type="button"
              data-testid="trigger-release"
              onClick={() => setCurrent((s) => ({ ...s, released: true }))}
            >
              Release
            </button>
            <KeyedEditor
              {...defaultProps}
              note={current.note}
              releasedElsewhere={current.released}
              onUpdate={onUpdate}
              onKeptReleasedDraft={(next) => setCurrent({ note: next, released: false })}
            />
          </>
        );
      }

      const { container } = render(<Parent />);

      fireEvent.change(screen.getByDisplayValue('Test Note'), { target: { value: 'Draft before release' } });
      await act(async () => { vi.advanceTimersByTime(800); });
      expect(onUpdate).toHaveBeenCalledTimes(1);

      fireEvent.click(screen.getByTestId('trigger-release'));
      expect(screen.getByTestId('released-draft-banner')).toBeInTheDocument();

      await act(async () => {
        fireEvent.click(screen.getByRole('button', { name: 'Keep as new note' }));
        await Promise.resolve();
        await Promise.resolve();
      });
      expect(screen.queryByTestId('released-draft-banner')).not.toBeInTheDocument();

      await act(async () => {
        rejectOldSave(new Error('note deleted'));
        await Promise.resolve();
      });

      expect(container.querySelector('[data-save-status]')).toBeNull();
      expect(screen.queryByRole('alert')).not.toBeInTheDocument();
    });

    it('still shows saving, saved, and error for the active note after switching away and back', async () => {
      let resolveActiveSave!: () => void;
      const onUpdate = vi
        .fn()
        .mockImplementationOnce(
          () => new Promise<void>((resolve) => { resolveActiveSave = resolve; })
        )
        .mockRejectedValueOnce(new Error('offline'));

      const { container, rerender } = render(<KeyedEditor {...defaultProps} onUpdate={onUpdate} />);

      // Switch away to B and back to A.
      rerender(<KeyedEditor {...defaultProps} note={noteB} onUpdate={onUpdate} />);
      rerender(<KeyedEditor {...defaultProps} note={mockNote} onUpdate={onUpdate} />);

      // Active note save shows "saving" while in flight, then "saved" on resolve.
      fireEvent.change(screen.getByDisplayValue('Test Note'), { target: { value: 'Back and saved' } });
      await act(async () => { vi.advanceTimersByTime(800); });
      expect(container.querySelector('[data-save-status="saving"]')).not.toBeNull();

      await act(async () => {
        resolveActiveSave();
        await Promise.resolve();
      });
      expect(container.querySelector('[data-save-status="saved"]')).not.toBeNull();

      // Parent echoes the saved note back (as App.tsx does after onUpdate resolves).
      const echoedA = { ...mockNote, title: 'Back and saved' };
      rerender(<KeyedEditor {...defaultProps} note={echoedA} onUpdate={onUpdate} />);

      // A failed save for the active note still keeps the draft with Retry and Copy.
      fireEvent.change(screen.getByDisplayValue('Back and saved'), { target: { value: 'Back and unsaved' } });
      await act(async () => { vi.advanceTimersByTime(800); });
      await act(async () => { await Promise.resolve(); });

      expect(screen.getByDisplayValue('Back and unsaved')).toBeInTheDocument();
      const alert = screen.getByRole('alert');
      expect(alert).toHaveTextContent('Not saved');
      // The alert is announced, so it holds only the message; the buttons sit beside it.
      expect(within(alert).queryByRole('button')).toBeNull();
      const banner = within(screen.getByTestId('save-failed-banner'));
      expect(banner.getByRole('button', { name: 'Retry' })).toBeInTheDocument();
      expect(banner.getByRole('button', { name: 'Copy' })).toBeInTheDocument();
    });

    it('still writes a queued second save for A after switching to B, without showing status on B', async () => {
      let resolveV1!: () => void;
      let resolveV2!: () => void;
      const onUpdate = vi
        .fn()
        .mockImplementationOnce(
          () => new Promise<void>((resolve) => { resolveV1 = resolve; })
        )
        .mockImplementationOnce(
          () => new Promise<void>((resolve) => { resolveV2 = resolve; })
        );

      const { container, rerender } = render(<KeyedEditor {...defaultProps} onUpdate={onUpdate} />);

      // Type v1 on A and start a slow save.
      fireEvent.change(screen.getByDisplayValue('Test Note'), { target: { value: 'v1' } });
      await act(async () => { vi.advanceTimersByTime(800); });
      expect(onUpdate).toHaveBeenCalledTimes(1);
      expect(onUpdate).toHaveBeenNthCalledWith(1, expect.objectContaining({ id: 'note-123', title: 'v1' }));

      // Type v2 on A and let its debounce queue behind v1.
      fireEvent.change(screen.getByDisplayValue('v1'), { target: { value: 'v2' } });
      await act(async () => { vi.advanceTimersByTime(800); });
      expect(onUpdate).toHaveBeenCalledTimes(1);

      // Switch to B before v1 resolves.
      rerender(<KeyedEditor {...defaultProps} note={noteB} onUpdate={onUpdate} />);
      expect(container.querySelector('[data-save-status]')).toBeNull();

      // Resolve v1: the queued v2 save must still write, with no status shown on B.
      await act(async () => {
        resolveV1();
        await Promise.resolve();
        await Promise.resolve();
      });

      expect(onUpdate).toHaveBeenCalledTimes(2);
      expect(onUpdate).toHaveBeenNthCalledWith(2, expect.objectContaining({ id: 'note-123', title: 'v2' }));
      expect(container.querySelector('[data-save-status]')).toBeNull();

      // Resolve v2: B must still show no save status or alert.
      await act(async () => {
        resolveV2();
        await Promise.resolve();
        await Promise.resolve();
      });

      expect(container.querySelector('[data-save-status]')).toBeNull();
      expect(screen.queryByRole('alert')).not.toBeInTheDocument();
    });

    it('keeps saves serialized across A -> B -> A while A’s first save is in flight', async () => {
      let resolveFirst!: () => void;
      const onUpdate = vi
        .fn()
        .mockImplementationOnce(
          () => new Promise<void>((resolve) => { resolveFirst = resolve; })
        )
        .mockResolvedValueOnce(undefined);

      const { rerender } = render(<KeyedEditor {...defaultProps} onUpdate={onUpdate} />);

      fireEvent.change(screen.getByDisplayValue('Test Note'), { target: { value: 'v1' } });
      await act(async () => { vi.advanceTimersByTime(800); });
      expect(onUpdate).toHaveBeenCalledTimes(1);

      // Switch A -> B -> A while the first save is still in flight.
      rerender(<KeyedEditor {...defaultProps} note={noteB} onUpdate={onUpdate} />);
      rerender(<KeyedEditor {...defaultProps} note={mockNote} onUpdate={onUpdate} />);

      // The reopened A starts from v1, which is still being written, not the older
      // stored text. Type on it: the second save must wait for the first to settle.
      fireEvent.change(screen.getByDisplayValue('v1'), { target: { value: 'v2' } });
      await act(async () => {
        vi.advanceTimersByTime(800);
        await Promise.resolve();
      });
      expect(onUpdate).toHaveBeenCalledTimes(1);

      // Once the first settles, the second runs.
      await act(async () => {
        resolveFirst();
        await Promise.resolve();
        await Promise.resolve();
      });
      expect(onUpdate).toHaveBeenCalledTimes(2);
      expect(onUpdate).toHaveBeenNthCalledWith(2, expect.objectContaining({ id: 'note-123', title: 'v2' }));
    });

    it('does not hold Back on B for A’s in-flight save, which still lands', async () => {
      let resolveFirst!: () => void;
      const onBack = vi.fn();
      const onUpdate = vi.fn().mockImplementation(
        () => new Promise<void>((resolve) => { resolveFirst = resolve; })
      );

      const { rerender } = render(
        <KeyedEditor {...defaultProps} onBack={onBack} onUpdate={onUpdate} />
      );

      fireEvent.change(screen.getByDisplayValue('Test Note'), { target: { value: 'v1' } });
      await act(async () => { vi.advanceTimersByTime(800); });
      expect(onUpdate).toHaveBeenCalledTimes(1);

      // Switch to B while A's save is still running, then click Back.
      rerender(<KeyedEditor {...defaultProps} note={noteB} onBack={onBack} onUpdate={onUpdate} />);
      fireEvent.click(screen.getByText('Return to notes'));
      await act(async () => {
        await Promise.resolve();
        await Promise.resolve();
      });

      // B has nothing unsaved. A's save belongs to A and keeps running on its own;
      // if it failed, the held-save notice would show it (issue #288).
      expect(onBack).toHaveBeenCalledTimes(1);
      await act(async () => {
        resolveFirst();
        await Promise.resolve();
      });
      expect(onUpdate).toHaveBeenCalledTimes(1);
      expect(onUpdate).toHaveBeenCalledWith(expect.objectContaining({ id: 'note-123', title: 'v1' }));
    });
  });
});
