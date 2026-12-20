/**
 * Undo after a remote update (issue #284). These run the real Tiptap editor, because
 * the bug lives in its undo history: a remote update applied with `setContent` used
 * to record an undo step, so undo brought back the text another device had replaced
 * and autosave wrote it over that device's edit.
 */
import { useCallback, useState, type ReactNode } from 'react';
import { describe, it, expect, vi, beforeEach, afterEach, type Mock } from 'vitest';
import { render, screen, act, fireEvent, waitFor } from '@testing-library/react';
import type { Editor as TiptapEditor } from '@tiptap/react';
import { Editor } from './Editor';
import { resetNoteSaveQueue } from '../stores/noteSaveQueue';
import { resetHeldSaves } from '../stores/heldSaves';
import { createMockNote } from '../test/factories';
import { useAuth } from '../contexts/AuthContext';
import type { Note } from '../types';

const tiptap = vi.hoisted(() => ({ current: null as TiptapEditor | null }));
const keep = vi.hoisted(() => ({ keepReleasedDraft: vi.fn() }));

vi.mock('./RichTextEditor', async (importOriginal) => {
  const actual = await importOriginal<typeof import('./RichTextEditor')>();
  type Props = Parameters<typeof actual.RichTextEditor>[0];
  return {
    RichTextEditor: (props: Props) => (
      <actual.RichTextEditor
        {...props}
        onEditorReady={(editor: TiptapEditor) => {
          tiptap.current = editor;
          props.onEditorReady?.(editor);
        }}
      />
    ),
  };
});
vi.mock('../contexts/AuthContext', () => ({ useAuth: vi.fn() }));
vi.mock('../utils/keepReleasedDraft', () => keep);
vi.mock('./EditorSidebar', () => ({ EditorSidebar: () => null }));
vi.mock('./EditorToolbar', () => ({ EditorToolbar: () => null }));
vi.mock('./TagSelector', () => ({ TagSelector: () => null }));
vi.mock('./WhisperBack', () => ({ WhisperBack: () => null }));
vi.mock('./ShareModal', () => ({ ShareModal: () => null }));
vi.mock('./HeaderShell', () => ({
  HeaderShell: ({ leftContent, rightActions }: { leftContent?: ReactNode; rightActions?: ReactNode }) => (
    <div>{leftContent}{rightActions}</div>
  ),
}));
vi.mock('../utils/exportImport', () => ({
  exportNoteToMarkdown: vi.fn().mockReturnValue('# Test'),
  getSanitizedFilename: vi.fn().mockReturnValue('test'),
  downloadFile: vi.fn(),
}));
vi.mock('../utils/noteClipboard', () => ({
  copyNoteToClipboard: vi.fn().mockResolvedValue(undefined),
  copyNoteWithFormatting: vi.fn().mockResolvedValue(undefined),
}));

// jsdom has no layout. ProseMirror measures ranges when it scrolls the selection
// into view after the editor's autofocus.
if (!Range.prototype.getClientRects) {
  Range.prototype.getClientRects = () => [] as unknown as DOMRectList;
  Range.prototype.getBoundingClientRect = () => new DOMRect();
}

const AUTOSAVE_MS = 800;

const base = createMockNote({ id: 'note-1', title: 'Shared', content: '<p>Alpha</p>', syncStatus: 'synced' });

type Save = (note: Note) => Promise<void>;

interface HarnessApi {
  /** Another device's copy of the open note arriving through sync. */
  remote: (content: string) => void;
  /** Another device's copy, with any fields it changed. */
  remoteNote: (patch: Partial<Note>) => void;
  /** Leave the note: the Editor unmounts, as on Back or a switch. */
  leave: () => void;
  /** Open the note again in a new Editor. */
  reopen: () => void;
  /** The list's copy of the note now. */
  stored: () => Note;
}

/** As the app: a save updates the list's copy at once, so its echo is the prop. */
function Harness({ save, api, released, onKeptReplacedDraft }: {
  save: Save;
  api: { current: HarnessApi | null };
  released: boolean;
  onKeptReplacedDraft: (note: Note) => void;
}) {
  const [note, setNote] = useState(base);
  const [open, setOpen] = useState(true);
  const [mounts, setMounts] = useState(0);
  const onUpdate = useCallback(async (updated: Note) => {
    let previous: Note | undefined;
    setNote((prev) => { previous = prev; return updated; });
    try {
      await save(updated);
    } catch (error) {
      // As the app: a failed save puts the list's copy back.
      setNote((prev) => (prev === updated && previous ? previous : prev));
      throw error;
    }
  }, [save]);
  api.current = {
    remote: (content) => act(() => setNote((prev) => ({ ...prev, content }))),
    remoteNote: (patch) => act(() => setNote((prev) => ({ ...prev, ...patch }))),
    leave: () => act(() => setOpen(false)),
    reopen: () => act(() => { setOpen(true); setMounts((n) => n + 1); }),
    stored: () => note,
  };
  if (!open) return null;
  return (
    <Editor
      key={mounts}
      note={note}
      tags={[]}
      userId="user-1"
      onBack={vi.fn()}
      onRequestSearch={vi.fn()}
      onUpdate={onUpdate}
      onDelete={vi.fn().mockResolvedValue(true)}
      onToggleTag={vi.fn()}
      onCreateTag={vi.fn()}
      theme="dark"
      onThemeToggle={vi.fn()}
      onSettingsClick={vi.fn()}
      releasedElsewhere={released}
      onKeptReplacedDraft={onKeptReplacedDraft}
    />
  );
}

function editor(): TiptapEditor {
  if (!tiptap.current) throw new Error('editor not ready');
  return tiptap.current;
}

/** Types into the editor one character at a time, as a keyboard would. */
function typeText(text: string) {
  act(() => {
    const ed = editor();
    ed.commands.focus('end', { scrollIntoView: false });
    for (const character of text) {
      const { from, to } = ed.state.selection;
      ed.view.dispatch(ed.state.tr.insertText(character, from, to));
    }
  });
}

/** Selects the whole note and types over it, so the undo step starts at position 0. */
function replaceAll(text: string) {
  act(() => {
    const ed = editor();
    ed.commands.selectAll();
    ed.view.dispatch(ed.state.tr.insertText(text));
  });
}

function undo() {
  act(() => {
    editor().commands.undo();
  });
}

async function autosave() {
  await act(async () => { vi.advanceTimersByTime(AUTOSAVE_MS + 50); });
  await act(async () => { await Promise.resolve(); await Promise.resolve(); });
}

/** Moves past ProseMirror's undo grouping window, so the next typing is its own step. */
async function pause() {
  await act(async () => { vi.advanceTimersByTime(1000); });
}

function savedContents(save: Mock<Save>) {
  return save.mock.calls.map(([n]) => n.content);
}

describe('undo after a remote update (issue #284)', () => {
  let api: { current: HarnessApi | null };
  let save: Mock<Save>;
  let onKeptReplacedDraft: Mock<(note: Note) => void>;
  const keptCopy = createMockNote({ id: 'note-copy', title: 'Shared (my version)', content: '<p>Alpha unsaved</p>' });

  async function mount(released = false) {
    render(<Harness save={save} api={api} released={released} onKeptReplacedDraft={onKeptReplacedDraft} />);
    await waitFor(() => expect(tiptap.current).not.toBeNull());
  }

  beforeEach(() => {
    tiptap.current = null;
    api = { current: null };
    save = vi.fn<Save>().mockResolvedValue(undefined);
    onKeptReplacedDraft = vi.fn();
    keep.keepReleasedDraft.mockReset().mockResolvedValue(keptCopy);
    resetNoteSaveQueue();
    resetHeldSaves();
    vi.useFakeTimers({ shouldAdvanceTime: true });
    vi.mocked(useAuth).mockReturnValue({ user: { id: 'user-1' } } as unknown as ReturnType<typeof useAuth>);
  });

  afterEach(() => {
    vi.useRealTimers();
  });

  it('keeps the remote text when undo is pressed after a remote update to a clean editor', async () => {
    await mount();

    api.current!.remote('<p>Remote words</p>');
    expect(editor().getText()).toBe('Remote words');

    undo();
    await autosave();

    expect(editor().getText()).toBe('Remote words');
    expect(save).not.toHaveBeenCalled();
  });

  it('does not bring back the writer\'s saved text that a remote update replaced', async () => {
    await mount();

    typeText(' mine');
    await autosave();
    expect(savedContents(save)).toEqual(['<p>Alpha mine</p>']);
    api.current!.remote('<p>Remote words</p>');
    expect(editor().getText()).toBe('Remote words');

    undo();
    undo();
    await autosave();

    expect(editor().getText()).toBe('Remote words');
    expect(savedContents(save)).toEqual(['<p>Alpha mine</p>']);
  });

  it('does not bring back replaced text from an undo step at the start of the note', async () => {
    await mount();

    // Select-all and type: the undo step starts at document position 0, where a
    // whole-document replacement does not map it away.
    replaceAll('Rewritten');
    await autosave();
    expect(savedContents(save)).toEqual(['<p>Rewritten</p>']);
    api.current!.remote('<p>Remote words</p>');
    save.mockClear();

    undo();
    expect(editor().getText()).toBe('Remote words');
    act(() => { editor().commands.redo(); });
    expect(editor().getText()).toBe('Remote words');
    await autosave();

    expect(save).not.toHaveBeenCalled();
  });

  it('a remote update does not trigger an autosave of its own', async () => {
    await mount();

    api.current!.remote('<p>Remote words</p>');
    await autosave();
    await act(async () => { vi.advanceTimersByTime(11_000); });

    expect(save).not.toHaveBeenCalled();
  });

  it('still undoes the writer\'s typing after a remote update, and stops at the remote text', async () => {
    await mount();

    api.current!.remote('<p>Remote words</p>');
    await pause();
    typeText(' and mine');
    expect(editor().getText()).toBe('Remote words and mine');

    undo();
    expect(editor().getText()).toBe('Remote words');
    undo();
    expect(editor().getText()).toBe('Remote words');

    await autosave();
    // Back at the remote text, nothing differs from the stored note.
    expect(save).not.toHaveBeenCalled();
  });

  it('keeps the writer\'s undo history when their own save echoes back', async () => {
    await mount();

    typeText(' mine');
    await autosave();
    expect(savedContents(save)).toEqual(['<p>Alpha mine</p>']);

    undo();
    expect(editor().getText()).toBe('Alpha');
  });

  it('"Load changes" keeps the writer\'s words as a new note, then applies the remote text outside undo history', async () => {
    await mount();

    // Unsaved typing when the remote copy arrives shows the banner.
    typeText(' unsaved');
    api.current!.remote('<p>Remote words</p>');
    expect(screen.getByText('Updated on another device')).toBeInTheDocument();
    fireEvent.click(screen.getByText('Load changes'));
    await waitFor(() => expect(editor().getText()).toBe('Remote words'));

    // The words undo can no longer reach are in a new note the writer can open.
    expect(keep.keepReleasedDraft).toHaveBeenCalledTimes(1);
    expect(keep.keepReleasedDraft).toHaveBeenCalledWith(
      'user-1', null, 'Shared (my version)', '<p>Alpha unsaved</p>',
      expect.objectContaining({ id: 'note-1', pinned: false }), [], 'Your version was kept as a new note.',
    );
    expect(onKeptReplacedDraft).toHaveBeenCalledWith(keptCopy);
    expect(screen.queryByText('Updated on another device')).not.toBeInTheDocument();

    undo();
    undo();
    await autosave();

    expect(editor().getText()).toBe('Remote words');
    expect(save).not.toHaveBeenCalled();
  });

  it('"Load changes" replaces nothing when the writer\'s words cannot be kept', async () => {
    keep.keepReleasedDraft.mockRejectedValue(new Error('vault locked'));
    vi.spyOn(console, 'error').mockImplementation(() => {});
    await mount();

    typeText(' unsaved');
    api.current!.remote('<p>Remote words</p>');
    fireEvent.click(screen.getByText('Load changes'));
    await waitFor(() => expect(keep.keepReleasedDraft).toHaveBeenCalled());
    await act(async () => { await Promise.resolve(); });

    expect(editor().getText()).toBe('Alpha unsaved');
    expect(screen.getByText('Updated on another device')).toBeInTheDocument();
    expect(onKeptReplacedDraft).not.toHaveBeenCalled();
    // Their own typing still undoes. That puts the screen back at the saved text, so the
    // editor is clean and takes the remote text, on screen as in its state. It used to
    // show "Alpha" while its state held the remote text, and the next keystroke saved
    // "Alpha" over it (issue #380).
    undo();
    expect(editor().getText()).toBe('Remote words');
    expect(screen.queryByText('Updated on another device')).not.toBeInTheDocument();
  });

  it('"Load changes" leaves words typed while the copy was written on screen', async () => {
    let finishKeep!: (note: Note) => void;
    keep.keepReleasedDraft.mockReturnValue(new Promise<Note>((resolve) => { finishKeep = resolve; }));
    await mount();

    typeText(' unsaved');
    api.current!.remote('<p>Remote words</p>');
    fireEvent.click(screen.getByText('Load changes'));
    await waitFor(() => expect(keep.keepReleasedDraft).toHaveBeenCalled());
    typeText(' more');
    await act(async () => { finishKeep(keptCopy); await Promise.resolve(); });

    expect(editor().getText()).toBe('Alpha unsaved more');
    expect(screen.getByText('Updated on another device')).toBeInTheDocument();
  });

  it('"Load changes" lets no save of the replaced words reach the open note', async () => {
    let finishKeep!: (note: Note) => void;
    keep.keepReleasedDraft.mockReturnValue(new Promise<Note>((resolve) => { finishKeep = resolve; }));
    await mount();

    typeText(' unsaved');
    api.current!.remote('<p>Remote words</p>');
    // An autosave of the typing is pending when the writer chooses.
    await act(async () => { vi.advanceTimersByTime(500); });
    const loadButton = screen.getByText('Load changes');
    // Pressing the button does not blur the editor, which would start a save.
    expect(fireEvent.mouseDown(loadButton)).toBe(false);
    expect(fireEvent.mouseDown(screen.getByText('Keep mine'))).toBe(false);
    fireEvent.click(loadButton);
    await waitFor(() => expect(keep.keepReleasedDraft).toHaveBeenCalled());
    // Keep mine cannot undo the choice halfway.
    expect(screen.getByText('Keep mine')).toBeDisabled();

    // The copy takes a while; no save of the old words lands meanwhile.
    await act(async () => { vi.advanceTimersByTime(5_000); });
    expect(savedContents(save)).not.toContain('<p>Alpha unsaved</p>');

    await act(async () => { finishKeep(keptCopy); await Promise.resolve(); });
    await waitFor(() => expect(editor().getText()).toBe('Remote words'));
    await autosave();
    expect(save).not.toHaveBeenCalled();
  });

  it('"Load changes" waits for a save already running, and loads nothing if it landed', async () => {
    let finishSave!: () => void;
    await mount();

    typeText(' unsaved');
    save.mockReturnValueOnce(new Promise<void>((resolve) => { finishSave = resolve; }));
    await act(async () => { vi.advanceTimersByTime(AUTOSAVE_MS + 50); });
    expect(savedContents(save)).toEqual(['<p>Alpha unsaved</p>']);
    // The remote copy arrives while that save is still running.
    api.current!.remote('<p>Remote words</p>');
    expect(screen.getByText('Updated on another device')).toBeInTheDocument();

    fireEvent.click(screen.getByText('Load changes'));
    await waitFor(() => expect(keep.keepReleasedDraft).toHaveBeenCalled());
    await act(async () => { await Promise.resolve(); });
    // Still waiting on the save: nothing replaced yet.
    expect(editor().getText()).toBe('Alpha unsaved');

    await act(async () => { finishSave(); await Promise.resolve(); await Promise.resolve(); });
    // The save wrote the writer's words, so loading now would leave the screen and
    // the stored note apart. The screen keeps their words.
    expect(editor().getText()).toBe('Alpha unsaved');
  });

  it('"Keep mine" leaves the writer\'s text and its undo history alone', async () => {
    await mount();

    typeText(' unsaved');
    api.current!.remote('<p>Remote words</p>');
    fireEvent.click(screen.getByText('Keep mine'));

    expect(editor().getText()).toBe('Alpha unsaved');
    undo();
    expect(editor().getText()).toBe('Alpha');
  });

  it('a note released elsewhere keeps undo for the writer\'s typing and saves nothing', async () => {
    await mount(true);

    typeText(' kept');
    expect(editor().getText()).toBe('Alpha kept');
    undo();
    expect(editor().getText()).toBe('Alpha');
    await autosave();

    expect(save).not.toHaveBeenCalled();
  });
});

/**
 * The banner does not hold autosave (issue #307). A save of the writer's words over
 * another device's edit first keeps that edit as a new note.
 */
describe('saving over another device\'s edit while the banner is up (issue #307)', () => {
  let api: { current: HarnessApi | null };
  let save: Mock<Save>;
  let onKeptReplacedDraft: Mock<(note: Note) => void>;
  const remoteCopy = createMockNote({ id: 'note-remote-copy', title: 'Shared (other device)', content: '<p>Remote words</p>' });
  const KEPT_REMOTE = 'The other device\'s version was kept as a new note.';

  async function mount() {
    render(<Harness save={save} api={api} released={false} onKeptReplacedDraft={onKeptReplacedDraft} />);
    await waitFor(() => expect(tiptap.current).not.toBeNull());
  }

  /** The other device's text, wherever the writer can still reach it. */
  function reachableCopies(): string[] {
    const kept = keep.keepReleasedDraft.mock.calls.map((call) => call[3] as string);
    return [api.current!.stored().content, ...kept];
  }

  beforeEach(() => {
    tiptap.current = null;
    api = { current: null };
    save = vi.fn<Save>().mockResolvedValue(undefined);
    onKeptReplacedDraft = vi.fn();
    keep.keepReleasedDraft.mockReset().mockResolvedValue(remoteCopy);
    resetNoteSaveQueue();
    resetHeldSaves();
    vi.useFakeTimers({ shouldAdvanceTime: true });
    vi.mocked(useAuth).mockReturnValue({ user: { id: 'user-1' } } as unknown as ReturnType<typeof useAuth>);
  });

  afterEach(() => {
    vi.useRealTimers();
  });

  it('autosave keeps the other device\'s text when it saves the writer\'s words', async () => {
    await mount();

    typeText(' unsaved');
    api.current!.remote('<p>Remote words</p>');
    expect(screen.getByText('Updated on another device')).toBeInTheDocument();
    await autosave();

    expect(reachableCopies()).toContain('<p>Remote words</p>');
  });

  /** One remote edit over unsaved typing, with the banner up. */
  async function bannerOverUnsavedWords() {
    await mount();
    typeText(' unsaved');
    api.current!.remote('<p>Remote words</p>');
    expect(screen.getByText('Updated on another device')).toBeInTheDocument();
  }

  async function settle() {
    await act(async () => { for (let i = 0; i < 5; i++) await Promise.resolve(); });
  }

  it('keeps the remote version as a new note, then saves the writer\'s words', async () => {
    await bannerOverUnsavedWords();
    await autosave();

    expect(keep.keepReleasedDraft).toHaveBeenCalledTimes(1);
    expect(keep.keepReleasedDraft).toHaveBeenCalledWith(
      'user-1', null, 'Shared (other device)', '<p>Remote words</p>',
      expect.objectContaining({ id: 'note-1', content: '<p>Remote words</p>', pinned: false }), [], KEPT_REMOTE,
    );
    expect(onKeptReplacedDraft).toHaveBeenCalledWith(remoteCopy);
    expect(savedContents(save)).toEqual(['<p>Alpha unsaved</p>']);
    // The copy is written before the save replaces the remote text.
    expect(keep.keepReleasedDraft.mock.invocationCallOrder[0]).toBeLessThan(save.mock.invocationCallOrder[0]);
    expect(editor().getText()).toBe('Alpha unsaved');
    expect(screen.queryByText('Updated on another device')).not.toBeInTheDocument();
  });

  it('leaving the note keeps the remote version before saving the writer\'s words', async () => {
    await bannerOverUnsavedWords();
    api.current!.leave();
    await settle();

    expect(keep.keepReleasedDraft).toHaveBeenCalledTimes(1);
    expect(keep.keepReleasedDraft.mock.calls[0][3]).toBe('<p>Remote words</p>');
    expect(savedContents(save)).toEqual(['<p>Alpha unsaved</p>']);
  });

  it('blurring the editor keeps the remote version before saving the writer\'s words', async () => {
    await bannerOverUnsavedWords();
    // As Tab out of the note: the editor loses focus without a click on the banner.
    fireEvent.blur(editor().view.dom);
    await settle();

    expect(keep.keepReleasedDraft).toHaveBeenCalledTimes(1);
    expect(keep.keepReleasedDraft.mock.calls[0][3]).toBe('<p>Remote words</p>');
    expect(savedContents(save)).toEqual(['<p>Alpha unsaved</p>']);
  });

  it('blurring the title keeps the remote version too', async () => {
    await mount();
    const title = screen.getByDisplayValue('Shared');
    act(() => { title.focus(); });
    fireEvent.change(title, { target: { value: 'Shared, renamed' } });
    api.current!.remoteNote({ title: 'Shared elsewhere' });
    expect(screen.getByText('Updated on another device')).toBeInTheDocument();
    fireEvent.blur(title);
    await settle();

    expect(keep.keepReleasedDraft).toHaveBeenCalledTimes(1);
    expect(keep.keepReleasedDraft.mock.calls[0][2]).toBe('Shared elsewhere (other device)');
    expect(save.mock.calls.map(([n]) => n.title)).toEqual(['Shared, renamed']);
  });

  it('"Keep mine" saves the writer\'s words over the remote edit without a copy', async () => {
    await bannerOverUnsavedWords();
    fireEvent.click(screen.getByText('Keep mine'));
    await autosave();

    expect(keep.keepReleasedDraft).not.toHaveBeenCalled();
    expect(savedContents(save)).toEqual(['<p>Alpha unsaved</p>']);
  });

  it('"Load changes" keeps only the writer\'s words, as before', async () => {
    keep.keepReleasedDraft.mockResolvedValue(createMockNote({ id: 'mine', title: 'Shared (my version)' }));
    await bannerOverUnsavedWords();
    fireEvent.click(screen.getByText('Load changes'));
    await waitFor(() => expect(editor().getText()).toBe('Remote words'));
    await autosave();

    expect(keep.keepReleasedDraft).toHaveBeenCalledTimes(1);
    expect(keep.keepReleasedDraft.mock.calls[0][2]).toBe('Shared (my version)');
    expect(save).not.toHaveBeenCalled();
  });

  it('makes no copy when the editor has no unsaved words', async () => {
    await mount();
    api.current!.remote('<p>Remote words</p>');
    await autosave();
    api.current!.leave();
    await settle();

    expect(keep.keepReleasedDraft).not.toHaveBeenCalled();
    expect(save).not.toHaveBeenCalled();
  });

  it('makes no copy for the echo of this editor\'s own save', async () => {
    await mount();
    typeText(' mine');
    await autosave();
    typeText(' more');
    await autosave();

    expect(savedContents(save)).toEqual(['<p>Alpha mine</p>', '<p>Alpha mine more</p>']);
    expect(keep.keepReleasedDraft).not.toHaveBeenCalled();
  });

  it('makes no copy when the remote text is what is on screen', async () => {
    await mount();
    typeText(' unsaved');
    api.current!.remote('<p>Alpha unsaved</p>');
    expect(screen.queryByText('Updated on another device')).not.toBeInTheDocument();
    await autosave();

    expect(keep.keepReleasedDraft).not.toHaveBeenCalled();
    expect(save).not.toHaveBeenCalled();
  });

  it('a second remote edit while the banner is up makes one copy, of the newest version', async () => {
    await bannerOverUnsavedWords();
    api.current!.remote('<p>Remote words, edited again</p>');
    await autosave();

    expect(keep.keepReleasedDraft).toHaveBeenCalledTimes(1);
    expect(keep.keepReleasedDraft.mock.calls[0][3]).toBe('<p>Remote words, edited again</p>');
    expect(savedContents(save)).toEqual(['<p>Alpha unsaved</p>']);
  });

  it('a remote edit that arrives while the copy is written is kept too', async () => {
    let finishKeep!: (note: Note) => void;
    keep.keepReleasedDraft.mockReturnValueOnce(new Promise<Note>((resolve) => { finishKeep = resolve; }));
    await bannerOverUnsavedWords();
    await act(async () => { vi.advanceTimersByTime(AUTOSAVE_MS + 50); });
    expect(keep.keepReleasedDraft).toHaveBeenCalledTimes(1);

    api.current!.remote('<p>Remote words, edited again</p>');
    await act(async () => { finishKeep(remoteCopy); });
    await settle();

    expect(keep.keepReleasedDraft.mock.calls.map((call) => call[3])).toEqual([
      '<p>Remote words</p>', '<p>Remote words, edited again</p>',
    ]);
    expect(savedContents(save)).toEqual(['<p>Alpha unsaved</p>']);
  });

  it('a retried save does not keep the same remote version twice', async () => {
    vi.spyOn(console, 'error').mockImplementation(() => {});
    save.mockRejectedValueOnce(new Error('disk full'));
    await bannerOverUnsavedWords();
    await autosave();
    expect(keep.keepReleasedDraft).toHaveBeenCalledTimes(1);
    // The failed save keeps the words on screen, and the banner stays.
    expect(editor().getText()).toBe('Alpha unsaved');
    expect(screen.getByText('Updated on another device')).toBeInTheDocument();

    typeText(' more');
    await autosave();

    expect(keep.keepReleasedDraft).toHaveBeenCalledTimes(1);
    expect(savedContents(save)).toEqual(['<p>Alpha unsaved</p>', '<p>Alpha unsaved more</p>']);
  });

  it('writes nothing over the remote edit when the copy cannot be kept', async () => {
    vi.spyOn(console, 'error').mockImplementation(() => {});
    keep.keepReleasedDraft.mockRejectedValue(new Error('vault locked'));
    await bannerOverUnsavedWords();
    await autosave();

    expect(save).not.toHaveBeenCalled();
    expect(api.current!.stored().content).toBe('<p>Remote words</p>');
    expect(editor().getText()).toBe('Alpha unsaved');
    expect(screen.getByText('Updated on another device')).toBeInTheDocument();
    expect(screen.getByRole('button', { name: /retry/i })).toBeInTheDocument();
  });

  it('a remount with the banner up loses neither version', async () => {
    await bannerOverUnsavedWords();
    api.current!.leave();
    api.current!.reopen();
    await settle();
    await waitFor(() => expect(editor().getText()).toBe('Alpha unsaved'));
    await autosave();
    await act(async () => { vi.advanceTimersByTime(11_000); });
    await settle();

    expect(keep.keepReleasedDraft).toHaveBeenCalledTimes(1);
    expect(keep.keepReleasedDraft.mock.calls[0][3]).toBe('<p>Remote words</p>');
    expect(api.current!.stored().content).toBe('<p>Alpha unsaved</p>');
    expect(editor().getText()).toBe('Alpha unsaved');
  });

  it('never saves over a note this device cannot read', async () => {
    await mount();
    typeText(' unsaved');
    api.current!.remoteNote({ title: '', content: '', decryptionFailed: true });
    await autosave();
    await act(async () => { vi.advanceTimersByTime(11_000); });
    api.current!.leave();
    await settle();

    expect(keep.keepReleasedDraft).not.toHaveBeenCalled();
    expect(save).not.toHaveBeenCalled();
  });
});

/**
 * The caret through a remote update to a clean editor. The update used to replace the
 * whole document, which put the caret at the end of the note: out of the list being
 * written in, onto the empty line under it. Only the part that changed is replaced
 * now, so the caret keeps its place in the words around it.
 */
describe('the caret after a remote update', () => {
  let api: { current: HarnessApi | null };
  let save: Mock<Save>;
  const LIST = '<ul><li><p>one</p></li><li><p>two</p></li></ul><p></p>';

  async function mount() {
    render(<Harness save={save} api={api} released={false} onKeptReplacedDraft={vi.fn()} />);
    await waitFor(() => expect(tiptap.current).not.toBeNull());
  }

  /** Puts the caret `offset` characters into the first text block that reads `text`. */
  function placeCaret(text: string, offset: number) {
    act(() => {
      const ed = editor();
      let at = -1;
      ed.state.doc.descendants((node, pos) => {
        if (at === -1 && node.isTextblock && node.textContent === text) at = pos + 1 + offset;
        return at === -1;
      });
      if (at === -1) throw new Error(`no block reads ${text}`);
      ed.commands.focus(null, { scrollIntoView: false });
      ed.commands.setTextSelection(at);
    });
  }

  /** The caret's block text and its offset in that block. */
  function caret() {
    const { $from, empty } = editor().state.selection;
    return { block: $from.parent.textContent, offset: $from.parentOffset, empty, inList: $from.node(-1)?.type.name === 'listItem' };
  }

  beforeEach(() => {
    tiptap.current = null;
    api = { current: null };
    save = vi.fn<Save>().mockResolvedValue(undefined);
    resetNoteSaveQueue();
    resetHeldSaves();
    vi.useFakeTimers({ shouldAdvanceTime: true });
    vi.mocked(useAuth).mockReturnValue({ user: { id: 'user-1' } } as unknown as ReturnType<typeof useAuth>);
  });

  afterEach(() => {
    vi.useRealTimers();
  });

  it('stays in the list item when the other device changed text above it', async () => {
    await mount();
    api.current!.remote(`<p>Intro</p>${LIST}`);
    placeCaret('two', 2);

    api.current!.remote(`<p>Intro, now longer</p>${LIST}`);

    expect(editor().getText()).toContain('Intro, now longer');
    expect(caret()).toEqual({ block: 'two', offset: 2, empty: true, inList: true });
  });

  it('stays put when the other device changed text below it', async () => {
    await mount();
    api.current!.remote(`<p>Intro</p>${LIST}`);
    placeCaret('one', 1);

    api.current!.remote(`<p>Intro</p><ul><li><p>one</p></li><li><p>two, and three</p></li></ul><p>Below</p>`);

    expect(editor().getText()).toContain('two, and three');
    expect(caret()).toEqual({ block: 'one', offset: 1, empty: true, inList: true });
  });

  it('keeps a caret inside words the other device changed in a valid place in that block', async () => {
    await mount();
    api.current!.remote(`<p>Intro</p>${LIST}`);
    placeCaret('two', 2);

    api.current!.remote(`<p>Intro</p><ul><li><p>one</p></li><li><p>twelve</p></li></ul><p></p>`);

    const now = caret();
    expect(now.block).toBe('twelve');
    expect(now.inList).toBe(true);
    expect(editor().getHTML()).toBe(`<p>Intro</p><ul><li><p>one</p></li><li><p>twelve</p></li></ul><p></p>`);
  });

  it('leaves the document and caret alone when the remote copy is what is on screen', async () => {
    await mount();
    api.current!.remote(`<p>Intro</p>${LIST}`);
    placeCaret('two', 3);
    const before = editor().state.doc;

    // Same words, as another device's save of them would carry.
    api.current!.remote(`<p>Intro</p>${LIST}`);

    expect(editor().state.doc.eq(before)).toBe(true);
    expect(caret()).toEqual({ block: 'two', offset: 3, empty: true, inList: true });
  });

  it('does not take focus when the writer is in the title', async () => {
    await mount();
    api.current!.remote(`<p>Intro</p>${LIST}`);
    const title = screen.getByDisplayValue('Shared');
    act(() => { title.focus(); });

    api.current!.remote(`<p>Intro, now longer</p>${LIST}`);

    expect(document.activeElement).toBe(title);
    expect(editor().isFocused).toBe(false);
  });

  it('a remote update that rewrites everything still lands whole, with no autosave', async () => {
    await mount();
    api.current!.remote(`<p>Intro</p>${LIST}`);
    placeCaret('two', 2);

    api.current!.remote('<h2>New</h2><ol><li><p>a</p></li></ol><p></p>');
    await autosave();

    expect(editor().getHTML()).toBe('<h2>New</h2><ol><li><p>a</p></li></ol><p></p>');
    expect(save).not.toHaveBeenCalled();
  });
});

/**
 * A remote edit that lands while a save is in flight (issue #380). The save then
 * cleared the banner, and the next render took the clean-editor path: React state took
 * the remote text, Tiptap kept the writer's words, and the next keystroke saved those
 * words over the remote edit with no copy kept.
 *
 * The rule in every ordering: the other device's text and the writer's words both stay
 * reachable, and the screen never silently differs from what is stored. Either the
 * banner offers the remote edit, or it is kept as a new note before a save writes over it.
 */
describe('a remote edit that lands during a save (issue #380)', () => {
  let api: { current: HarnessApi | null };
  let save: Mock<Save>;
  let onKeptReplacedDraft: Mock<(note: Note) => void>;
  const remoteCopy = createMockNote({ id: 'note-remote-copy', title: 'Shared (other device)', content: '<p>Remote words</p>' });
  const mineCopy = createMockNote({ id: 'note-mine-copy', title: 'Shared (my version)', content: '<p>Alpha unsaved</p>' });
  const BANNER = 'Updated on another device';
  const REMOTE = '<p>Remote words</p>';
  let releases: Array<() => void>;

  async function mount() {
    render(<Harness save={save} api={api} released={false} onKeptReplacedDraft={onKeptReplacedDraft} />);
    await waitFor(() => expect(tiptap.current).not.toBeNull());
  }

  async function settle() {
    await act(async () => { for (let i = 0; i < 5; i++) await Promise.resolve(); });
  }

  /** The next save waits until `finishSave` lets it land. */
  function holdNextSave() {
    save.mockImplementationOnce(() => new Promise<void>((resolve) => { releases.push(resolve); }));
  }

  async function finishSave() {
    const release = releases.shift();
    if (!release) throw new Error('no save is held');
    await act(async () => { release(); });
    await settle();
  }

  /** Every place the writer can still reach a version: the stored note and every copy. */
  function reachable(): string[] {
    const kept = keep.keepReleasedDraft.mock.calls.map((call) => call[3] as string);
    return [api.current!.stored().content, ...kept];
  }

  /** What React holds for the open note and what Tiptap shows agree. */
  function screenMatchesStateOrBanner() {
    const banner = screen.queryByText(BANNER) !== null;
    const stored = api.current!.stored().content;
    if (!banner) expect(editor().getHTML()).toBe(stored);
  }

  beforeEach(() => {
    tiptap.current = null;
    api = { current: null };
    releases = [];
    save = vi.fn<Save>().mockResolvedValue(undefined);
    onKeptReplacedDraft = vi.fn();
    keep.keepReleasedDraft.mockReset().mockImplementation(
      async (_user: string, _keys: unknown, title: string) => (title.endsWith('(my version)') ? mineCopy : remoteCopy),
    );
    resetNoteSaveQueue();
    resetHeldSaves();
    vi.useFakeTimers({ shouldAdvanceTime: true });
    vi.mocked(useAuth).mockReturnValue({ user: { id: 'user-1' } } as unknown as ReturnType<typeof useAuth>);
  });

  afterEach(() => {
    vi.useRealTimers();
  });

  /** Type, the save starts and is held, the remote edit lands, the save ends. */
  async function remoteDuringSave() {
    await mount();
    holdNextSave();
    typeText(' unsaved');
    await autosave();
    expect(savedContents(save)).toEqual(['<p>Alpha unsaved</p>']);
    api.current!.remote(REMOTE);
    expect(screen.getByText(BANNER)).toBeInTheDocument();
    await finishSave();
  }

  it('the issue: the next keystroke keeps the remote edit before saving over it', async () => {
    await remoteDuringSave();
    typeText(' x');
    await autosave();

    expect(keep.keepReleasedDraft).toHaveBeenCalledTimes(1);
    expect(keep.keepReleasedDraft.mock.calls[0][3]).toBe(REMOTE);
    expect(keep.keepReleasedDraft.mock.invocationCallOrder[0]).toBeLessThan(save.mock.invocationCallOrder[1]);
    expect(savedContents(save)).toEqual(['<p>Alpha unsaved</p>', '<p>Alpha unsaved x</p>']);
    expect(reachable()).toEqual(['<p>Alpha unsaved x</p>', REMOTE]);
    expect(editor().getText()).toBe('Alpha unsaved x');
    expect(screen.queryByText(BANNER)).not.toBeInTheDocument();
  });

  it('after the save, the banner still offers the remote edit and the writer\'s words stay on screen', async () => {
    await remoteDuringSave();

    expect(screen.getByText(BANNER)).toBeInTheDocument();
    expect(editor().getText()).toBe('Alpha unsaved');
    expect(api.current!.stored().content).toBe(REMOTE);
    expect(keep.keepReleasedDraft).not.toHaveBeenCalled();
    // Then autosave runs as #307's does with the banner up: the copy first, then the
    // writer's words.
    await autosave();
    expect(keep.keepReleasedDraft).toHaveBeenCalledTimes(1);
    expect(keep.keepReleasedDraft.mock.calls[0][3]).toBe(REMOTE);
    expect(savedContents(save)).toEqual(['<p>Alpha unsaved</p>', '<p>Alpha unsaved</p>']);
    expect(reachable()).toEqual(['<p>Alpha unsaved</p>', REMOTE]);
    expect(screen.queryByText(BANNER)).not.toBeInTheDocument();
    expect(editor().getText()).toBe('Alpha unsaved');
  });

  it('leaving the note keeps the remote edit, then saves the writer\'s words', async () => {
    await remoteDuringSave();
    api.current!.leave();
    await settle();

    expect(keep.keepReleasedDraft).toHaveBeenCalledTimes(1);
    expect(keep.keepReleasedDraft.mock.calls[0][3]).toBe(REMOTE);
    expect(savedContents(save)).toEqual(['<p>Alpha unsaved</p>', '<p>Alpha unsaved</p>']);
    expect(reachable()).toEqual(['<p>Alpha unsaved</p>', REMOTE]);
  });

  it('"Load changes" keeps the writer\'s words as a new note and shows the remote edit', async () => {
    await remoteDuringSave();
    await act(async () => { fireEvent.click(screen.getByRole('button', { name: /load changes/i })); });
    await settle();

    expect(keep.keepReleasedDraft).toHaveBeenCalledTimes(1);
    expect(keep.keepReleasedDraft.mock.calls[0][3]).toBe('<p>Alpha unsaved</p>');
    expect(editor().getHTML()).toBe(REMOTE);
    expect(api.current!.stored().content).toBe(REMOTE);
    expect(screen.queryByText(BANNER)).not.toBeInTheDocument();
    await autosave();
    expect(save).toHaveBeenCalledTimes(1);
  });

  it('"Keep mine" saves the writer\'s words over the remote edit when they leave', async () => {
    await remoteDuringSave();
    act(() => { fireEvent.click(screen.getByRole('button', { name: /keep mine/i })); });
    expect(screen.queryByText(BANNER)).not.toBeInTheDocument();
    api.current!.leave();
    await settle();

    expect(keep.keepReleasedDraft).not.toHaveBeenCalled();
    expect(savedContents(save)).toEqual(['<p>Alpha unsaved</p>', '<p>Alpha unsaved</p>']);
    expect(api.current!.stored().content).toBe('<p>Alpha unsaved</p>');
  });

  it('a keystroke during the save, then the remote edit: the queued save keeps the remote edit first', async () => {
    await mount();
    holdNextSave();
    typeText(' unsaved');
    await autosave();
    typeText(' x');
    await autosave();
    api.current!.remote(REMOTE);
    await finishSave();
    await settle();

    expect(keep.keepReleasedDraft).toHaveBeenCalledTimes(1);
    expect(keep.keepReleasedDraft.mock.calls[0][3]).toBe(REMOTE);
    expect(savedContents(save)).toEqual(['<p>Alpha unsaved</p>', '<p>Alpha unsaved x</p>']);
    expect(reachable()).toEqual(['<p>Alpha unsaved x</p>', REMOTE]);
    expect(editor().getText()).toBe('Alpha unsaved x');
  });

  it('the remote edit, then a keystroke during the save: the same', async () => {
    await mount();
    holdNextSave();
    typeText(' unsaved');
    await autosave();
    api.current!.remote(REMOTE);
    typeText(' x');
    await autosave();
    await finishSave();
    await settle();

    expect(keep.keepReleasedDraft).toHaveBeenCalledTimes(1);
    expect(keep.keepReleasedDraft.mock.calls[0][3]).toBe(REMOTE);
    expect(savedContents(save)).toEqual(['<p>Alpha unsaved</p>', '<p>Alpha unsaved x</p>']);
    expect(editor().getText()).toBe('Alpha unsaved x');
  });

  it('the remote edit before the save starts: the save keeps it first, as #307 does', async () => {
    await mount();
    typeText(' unsaved');
    api.current!.remote(REMOTE);
    holdNextSave();
    await autosave();
    await finishSave();

    expect(keep.keepReleasedDraft).toHaveBeenCalledTimes(1);
    expect(savedContents(save)).toEqual(['<p>Alpha unsaved</p>']);
    expect(screen.queryByText(BANNER)).not.toBeInTheDocument();
    expect(reachable()).toEqual(['<p>Alpha unsaved</p>', REMOTE]);
  });

  it('a second remote edit during the same save: the banner offers the newest, and one copy is kept', async () => {
    await mount();
    holdNextSave();
    typeText(' unsaved');
    await autosave();
    api.current!.remote('<p>Remote one</p>');
    api.current!.remote(REMOTE);
    await finishSave();
    typeText(' x');
    await autosave();

    expect(keep.keepReleasedDraft).toHaveBeenCalledTimes(1);
    expect(keep.keepReleasedDraft.mock.calls[0][3]).toBe(REMOTE);
  });

  it('a save that fails with the remote edit on the banner keeps both on screen', async () => {
    vi.spyOn(console, 'error').mockImplementation(() => {});
    await mount();
    let fail!: (error: Error) => void;
    save.mockImplementationOnce(() => new Promise<void>((_resolve, reject) => { fail = reject; }));
    typeText(' unsaved');
    await autosave();
    api.current!.remote(REMOTE);
    await act(async () => { fail(new Error('disk full')); });
    await settle();

    expect(screen.getByText(BANNER)).toBeInTheDocument();
    expect(editor().getText()).toBe('Alpha unsaved');
    typeText(' x');
    await autosave();
    expect(keep.keepReleasedDraft).toHaveBeenCalledTimes(1);
    expect(keep.keepReleasedDraft.mock.calls[0][3]).toBe(REMOTE);
    expect(reachable()).toContain(REMOTE);
  });

  // Where it should not fire.

  it('a remote edit with no save in flight, to a clean editor, shows on screen with no banner or copy', async () => {
    await mount();
    typeText(' unsaved');
    await autosave();
    api.current!.remote(REMOTE);
    await settle();

    expect(screen.queryByText(BANNER)).not.toBeInTheDocument();
    expect(editor().getHTML()).toBe(REMOTE);
    screenMatchesStateOrBanner();
    typeText(' x');
    await autosave();
    expect(keep.keepReleasedDraft).not.toHaveBeenCalled();
    expect(savedContents(save)).toEqual(['<p>Alpha unsaved</p>', '<p>Remote words x</p>']);
  });

  it('the echo of the writer\'s own save during the save raises nothing', async () => {
    await mount();
    holdNextSave();
    typeText(' unsaved');
    await autosave();
    api.current!.remoteNote({ content: '<p>Alpha unsaved</p>', updatedAt: new Date(Date.now() + 5000) });
    await finishSave();
    typeText(' x');
    await autosave();

    expect(screen.queryByText(BANNER)).not.toBeInTheDocument();
    expect(keep.keepReleasedDraft).not.toHaveBeenCalled();
    expect(savedContents(save)).toEqual(['<p>Alpha unsaved</p>', '<p>Alpha unsaved x</p>']);
  });

  it('a change elsewhere in the list during the save, with this note unchanged, raises nothing', async () => {
    await mount();
    holdNextSave();
    typeText(' unsaved');
    await autosave();
    // Another note's edit re-renders the app; this note's copy is the same words.
    api.current!.remoteNote({});
    await finishSave();
    typeText(' x');
    await autosave();

    expect(screen.queryByText(BANNER)).not.toBeInTheDocument();
    expect(keep.keepReleasedDraft).not.toHaveBeenCalled();
    expect(savedContents(save)).toEqual(['<p>Alpha unsaved</p>', '<p>Alpha unsaved x</p>']);
  });

  it('undo back to the saved text with the banner up, and no save since, still takes the remote edit quietly', async () => {
    await mount();
    typeText(' unsaved');
    api.current!.remote(REMOTE);
    expect(screen.getByText(BANNER)).toBeInTheDocument();
    undo();
    await settle();

    expect(screen.queryByText(BANNER)).not.toBeInTheDocument();
    expect(editor().getHTML()).toBe(REMOTE);
    await autosave();
    expect(save).not.toHaveBeenCalled();
    expect(keep.keepReleasedDraft).not.toHaveBeenCalled();
  });

  it('a remount during the save loses neither version', async () => {
    await mount();
    holdNextSave();
    typeText(' unsaved');
    await autosave();
    api.current!.leave();
    api.current!.reopen();
    await settle();
    await waitFor(() => expect(editor().getText()).toBe('Alpha unsaved'));
    api.current!.remote(REMOTE);
    // The left Editor's save is still running, so the new one offers the remote edit.
    expect(screen.getByText(BANNER)).toBeInTheDocument();
    await finishSave();
    expect(screen.getByText(BANNER)).toBeInTheDocument();
    expect(editor().getText()).toBe('Alpha unsaved');
    typeText(' x');
    await autosave();
    await settle();

    expect(keep.keepReleasedDraft).toHaveBeenCalledTimes(1);
    expect(keep.keepReleasedDraft.mock.calls[0][3]).toBe(REMOTE);
    expect(reachable()).toEqual(['<p>Alpha unsaved x</p>', REMOTE]);
    expect(editor().getText()).toBe('Alpha unsaved x');
  });

  it('a remount during the save with no remote edit raises nothing', async () => {
    await mount();
    holdNextSave();
    typeText(' unsaved');
    await autosave();
    api.current!.leave();
    api.current!.reopen();
    await settle();
    await waitFor(() => expect(editor().getText()).toBe('Alpha unsaved'));
    await finishSave();
    typeText(' x');
    await autosave();
    await settle();

    expect(screen.queryByText(BANNER)).not.toBeInTheDocument();
    expect(keep.keepReleasedDraft).not.toHaveBeenCalled();
    expect(api.current!.stored().content).toBe('<p>Alpha unsaved x</p>');
    screenMatchesStateOrBanner();
  });
});
