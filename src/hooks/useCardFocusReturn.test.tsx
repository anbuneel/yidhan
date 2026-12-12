import { act, render, screen } from '@testing-library/react';
import { afterEach, describe, expect, it, vi } from 'vitest';
import { useCardFocusReturn } from './useCardFocusReturn';

const SEARCH_ID = 'test-search';

interface HarnessProps {
  /** Cards rendered in the library, in screen order. */
  cards: string[];
  /** Notes the library lists, rendered or not. Defaults to `cards`. */
  listed?: string[];
  openNoteId: string | null;
  isLibraryVisible: boolean;
  dialog?: boolean;
  onReady: (open: (id: string) => void) => void;
}

function Harness({ cards, listed, openNoteId, isLibraryVisible, dialog, onReady }: HarnessProps) {
  const { noteOpenedFromLibrary } = useCardFocusReturn({
    openNoteId,
    isLibraryVisible,
    libraryNoteIds: listed ?? cards,
    searchInputId: SEARCH_ID,
  });
  onReady(noteOpenedFromLibrary);
  return (
    <>
      <input id={SEARCH_ID} aria-label="Search notes" />
      {isLibraryVisible && cards.map((id) => (
        <div key={id} data-library-card-id={id}>
          <button type="button" aria-label={`Open note: ${id}`} />
          <button type="button" aria-label="Delete note" />
        </div>
      ))}
      {dialog && <div role="dialog" aria-modal="true"><button type="button">In dialog</button></div>}
    </>
  );
}

function setup(cards: string[]) {
  let open: (id: string) => void = () => {};
  const props: HarnessProps = {
    cards,
    openNoteId: null,
    isLibraryVisible: true,
    onReady: (fn) => { open = fn; },
  };
  const view = render(<Harness {...props} />);
  const update = (next: Partial<HarnessProps>) => {
    Object.assign(props, next);
    view.rerender(<Harness {...props} />);
  };
  return { open: (id: string) => open(id), update };
}

/** Open a note from its card, show the editor, then come back. */
function openAndReturn(
  harness: ReturnType<typeof setup>,
  id: string,
  back: Partial<HarnessProps> = {}
) {
  harness.open(id);
  harness.update({ isLibraryVisible: false, openNoteId: id });
  harness.update({ isLibraryVisible: true, openNoteId: null, ...back });
}

const openButton = (id: string) => screen.getByRole('button', { name: `Open note: ${id}` });

afterEach(() => {
  vi.restoreAllMocks();
  (document.activeElement as HTMLElement | null)?.blur();
});

describe('useCardFocusReturn', () => {
  it('focuses the open button of the note just left, without scrolling', () => {
    const focusSpy = vi.spyOn(HTMLElement.prototype, 'focus');
    const harness = setup(['a', 'b', 'c']);

    openAndReturn(harness, 'b');

    expect(openButton('b')).toHaveFocus();
    expect(focusSpy).toHaveBeenCalledWith({ preventScroll: true });
  });

  it('does nothing on first load', () => {
    setup(['a', 'b']);
    expect(document.body).toHaveFocus();
  });

  it('does nothing after a note created from the library', () => {
    const harness = setup(['a', 'b']);
    harness.update({ isLibraryVisible: false, openNoteId: 'new-note' });
    harness.update({ isLibraryVisible: true, openNoteId: null, cards: ['new-note', 'a', 'b'] });

    expect(document.body).toHaveFocus();
  });

  it('does nothing on a return from a page that opened no note', () => {
    const harness = setup(['a', 'b']);
    harness.update({ isLibraryVisible: false });
    harness.update({ isLibraryVisible: true });

    expect(document.body).toHaveFocus();
  });

  it('does not fire later for an open that never reached the editor', () => {
    const harness = setup(['a', 'b']);
    harness.open('a');
    // The editor never showed 'a'; the reader went to another page and back.
    harness.update({ isLibraryVisible: false });
    harness.update({ isLibraryVisible: true });

    expect(document.body).toHaveFocus();
  });

  it('leaves focus alone while a dialog is open', () => {
    const harness = setup(['a', 'b']);
    openAndReturn(harness, 'a', { dialog: true });

    expect(openButton('a')).not.toHaveFocus();
  });

  it('leaves focus where something else already put it', () => {
    const harness = setup(['a', 'b']);
    harness.open('a');
    harness.update({ isLibraryVisible: false, openNoteId: 'a' });
    screen.getByRole('textbox', { name: 'Search notes' }).focus();
    harness.update({ isLibraryVisible: true, openNoteId: null });

    expect(screen.getByRole('textbox', { name: 'Search notes' })).toHaveFocus();
  });

  it('focuses the next card when the note was deleted, then the previous one', () => {
    const harness = setup(['a', 'b', 'c']);
    openAndReturn(harness, 'b', { cards: ['a', 'c'] });
    expect(openButton('c')).toHaveFocus();

    openAndReturn(harness, 'c', { cards: ['a'] });
    expect(openButton('a')).toHaveFocus();
  });

  it('focuses the search box when no card is left', () => {
    const harness = setup(['a']);
    openAndReturn(harness, 'a', { cards: [] });

    expect(screen.getByRole('textbox', { name: 'Search notes' })).toHaveFocus();
  });

  it('waits for a card that is listed but not rendered yet', () => {
    const frames: FrameRequestCallback[] = [];
    vi.spyOn(window, 'requestAnimationFrame').mockImplementation((cb) => {
      frames.push(cb);
      return frames.length;
    });
    const harness = setup(['a', 'b', 'c']);
    openAndReturn(harness, 'c', { cards: ['a', 'b'], listed: ['a', 'b', 'c'] });
    expect(openButton('a')).not.toHaveFocus();
    expect(document.body).toHaveFocus();

    harness.update({ cards: ['a', 'b', 'c'] });
    act(() => frames.shift()?.(0));

    expect(openButton('c')).toHaveFocus();
  });

  it('follows a new note started from the editor', () => {
    const harness = setup(['a', 'b']);
    harness.open('a');
    harness.update({ isLibraryVisible: false, openNoteId: 'a' });
    harness.update({ openNoteId: 'fresh' });
    harness.update({ isLibraryVisible: true, openNoteId: null, cards: ['fresh', 'a', 'b'] });

    expect(openButton('fresh')).toHaveFocus();
  });
});
