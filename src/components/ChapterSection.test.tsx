import { fireEvent, render, screen } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import type { ComponentProps } from 'react';
import { describe, expect, it, vi } from 'vitest';
import type { Note } from '../types';
import { createMockNote } from '../test/factories';
import type { ChapterKey } from '../utils/temporalGrouping';
import { ChapteredLibrary } from './ChapteredLibrary';
import { ChapterSection } from './ChapterSection';

function chapterProps(chapterKey: ChapterKey, notes: Note[]) {
  return {
    chapterKey,
    label: chapterKey,
    notes,
    expanded: true,
    isPinned: chapterKey === 'pinned',
    onNoteClick: vi.fn(),
    onRetryLockedNote: vi.fn(),
    onNoteDelete: vi.fn(),
    onTogglePin: vi.fn(),
  };
}

function renderChapter(chapterKey: ChapterKey) {
  render(<ChapterSection {...chapterProps(chapterKey, [createMockNote()])} />);

  const content = document.getElementById(`chapter-content-${chapterKey}`);
  if (!content) throw new Error(`${chapterKey} chapter content was not rendered`);
  return content;
}

function pinnedNotes(count: number): Note[] {
  return Array.from({ length: count }, (_, i) =>
    createMockNote({ id: `pin-${i}`, title: `Pinned ${i}`, pinned: true })
  );
}

const grid = () => document.querySelector('.masonry-grid');
const cards = () => Array.from(document.querySelectorAll('.note-card'));

describe('ChapterSection age fade', () => {
  it.each([
    ['2023-11', '0.9'],
    ['2022', '0.9'],
    ['pinned', '1'],
  ] satisfies [ChapterKey, string][])('sets %s chapter opacity to %s', (chapterKey, opacity) => {
    expect(renderChapter(chapterKey).style.opacity).toBe(opacity);
  });
});

describe('ChapterSection pinned notes are ordinary cards', () => {
  const layoutOf = (chapterKey: ChapterKey, notes: Note[]) => {
    const { unmount } = render(<ChapterSection {...chapterProps(chapterKey, notes)} />);
    const band = grid()?.parentElement as HTMLElement;
    const layout = {
      gridClass: grid()?.className,
      maxWidth: band.style.maxWidth,
      columns: document.querySelectorAll('.masonry-grid-column').length,
      compact: cards().some((card) => card.classList.contains('note-card-compact')),
    };
    unmount();
    return layout;
  };

  it.each([1, 2, 3, 8])('lays out %i pinned notes exactly as This week lays out as many', (count) => {
    const thisWeek = Array.from({ length: count }, (_, i) => createMockNote({ id: `n-${i}` }));
    expect(layoutOf('pinned', pinnedNotes(count))).toEqual(layoutOf('thisWeek', thisWeek));
    expect(layoutOf('pinned', pinnedNotes(count)).compact).toBe(false);
  });

  it('shows the pinned mark and an Unpin button on a full card', () => {
    const props = chapterProps('pinned', pinnedNotes(1));
    render(<ChapterSection {...props} />);

    expect(cards()[0]).not.toHaveClass('note-card-compact');
    expect(cards()[0].querySelector('.pinned-mark')).not.toBeNull();
    // fireEvent: the swipe wrapper's pointer capture is not in jsdom.
    fireEvent.click(screen.getByRole('button', { name: 'Unpin note' }));
    expect(props.onTogglePin).toHaveBeenCalledWith('pin-0', false);
  });

  it('keeps a long pinned title clear of the pinned mark', () => {
    const long = createMockNote({ id: 'long', pinned: true, title: 'A very long pinned title '.repeat(6).trim() });
    render(<ChapterSection {...chapterProps('pinned', [long])} />);

    const title = cards()[0].querySelector('h3')!;
    expect(title.parentElement).toHaveClass('pr-6');
    expect(title).toHaveClass('line-clamp-2');
  });

  it('keeps Unpin on every phone card in the Pinned chapter, at any count', () => {
    render(<ChapterSection {...chapterProps('pinned', pinnedNotes(8))} isCompact />);

    expect(cards()).toHaveLength(6); // progressive rendering: the first batch
    expect(screen.getAllByRole('button', { name: 'Unpin note' })).toHaveLength(6);
  });

  it('gives phone cards outside the Pinned chapter no pin button', () => {
    render(<ChapterSection {...chapterProps('thisWeek', [createMockNote({ pinned: true })])} isCompact />);

    expect(screen.queryByRole('button', { name: /pin note/i })).toBeNull();
  });

  it('keeps keyboard selection on a pinned card', () => {
    render(<ChapterSection {...chapterProps('pinned', pinnedNotes(1))} focusedNoteId="pin-0" />);

    const card = cards()[0];
    expect(card).toHaveAttribute('tabindex', '0');
    expect(card).toHaveAttribute('data-library-card-id', 'pin-0');
  });

  it('puts one or two pinned cards in reading order', () => {
    render(<ChapterSection {...chapterProps('pinned', pinnedNotes(2))} />);

    expect(cards().map((card) => card.getAttribute('data-library-card-id'))).toEqual(['pin-0', 'pin-1']);
  });
});

describe('ChapterSection collapsed preview', () => {
  it('names an untitled note by its first line, as its card does', () => {
    const notes = Array.from({ length: 20 }, (_, i) =>
      createMockNote({ id: `c-${i}`, title: i === 0 ? '' : `Note ${i}`, content: '<p>First words</p><p>More</p>' })
    );
    render(<ChapterSection {...chapterProps('2023-11', notes)} expanded={false} />);

    expect(screen.getByText('First words, Note 1, Note 2')).toBeInTheDocument();
  });
});

describe('ChapterSection folding', () => {
  const many = (count: number) => Array.from({ length: count }, (_, i) => createMockNote({ id: `f-${i}`, title: `F ${i}` }));

  it('folds a month of one note to a line with its name, title and count', async () => {
    const onExpandedChange = vi.fn();
    render(<ChapterSection {...chapterProps('2023-11', many(1))} expanded={false} onExpandedChange={onExpandedChange} />);

    const line = screen.getByRole('button', { name: '2023-11, 1 note' });
    expect(line).toHaveAttribute('aria-expanded', 'false');
    expect(line).toHaveAccessibleDescription('F 0');
    expect(cards()).toHaveLength(0);

    await userEvent.click(line);
    expect(onExpandedChange).toHaveBeenCalledWith('2023-11', true);
  });

  it('does not fold Pinned, a short This week, or a month during a search', () => {
    const { rerender } = render(<ChapterSection {...chapterProps('pinned', pinnedNotes(30))} expanded={false} />);
    const foldable = () => screen.queryByRole('button', { name: /\d+ notes?$/ });
    expect(foldable()).toBeNull();
    expect(cards()).not.toHaveLength(0);

    rerender(<ChapterSection key="week" {...chapterProps('thisWeek', many(19))} expanded={false} />);
    expect(foldable()).toBeNull();
    expect(cards()).not.toHaveLength(0);

    rerender(<ChapterSection key="search" {...chapterProps('2023-11', many(3))} expanded={false} isSearching searchQuery="F" />);
    expect(foldable()).toBeNull();
    expect(cards()).toHaveLength(3);
  });

  it('opens for a note selected by keyboard, and lets the reader close it again', () => {
    const onExpandedChange = vi.fn();
    const props = { ...chapterProps('2023-11', many(3)), onExpandedChange };
    const { rerender } = render(<ChapterSection {...props} expanded={false} />);
    rerender(<ChapterSection {...props} expanded={false} focusedNoteId="f-1" />);
    expect(onExpandedChange).toHaveBeenCalledExactlyOnceWith('2023-11', true);

    rerender(<ChapterSection {...props} expanded focusedNoteId="f-1" />);
    rerender(<ChapterSection {...props} expanded={false} focusedNoteId="f-1" />);
    expect(onExpandedChange).toHaveBeenCalledTimes(1);
  });
});

describe('ChapterSection entrance stagger (C9)', () => {
  it('skips entrance stagger on search results', () => {
    const notes = Array.from({ length: 4 }, (_, i) => createMockNote({ id: `s-${i}` }));
    render(<ChapterSection {...chapterProps('thisWeek', notes)} isSearching searchQuery="note" />);

    expect(document.querySelectorAll('.note-card-entrance')).toHaveLength(0);
  });

  it('skips entrance stagger when animateEntrance is false', () => {
    const notes = Array.from({ length: 4 }, (_, i) => createMockNote({ id: `b-${i}` }));
    render(<ChapterSection {...chapterProps('thisWeek', notes)} animateEntrance={false} />);

    expect(document.querySelectorAll('.note-card-entrance')).toHaveLength(0);
  });

  it('applies a tighter stagger capped at 0.3s on initial load', () => {
    // 14 notes with focusedNoteId on the last reveals all 14 cards so we can verify the cap.
    const notes = Array.from({ length: 14 }, (_, i) => createMockNote({ id: `n-${i}` }));
    render(<ChapterSection {...chapterProps('thisWeek', notes)} animateEntrance focusedNoteId="n-13" />);

    const delayOf = (id: string) =>
      document.querySelector(`[data-library-card-id="${id}"]`)?.closest<HTMLElement>('.note-card-entrance')?.style.animationDelay;
    expect(document.querySelectorAll('.note-card-entrance').length).toBeGreaterThanOrEqual(12);
    expect(delayOf('n-0')).toBe('0s');
    expect(delayOf('n-1')).toBe('0.03s');
    expect(delayOf('n-10')).toBe('0.3s');
    expect(delayOf('n-13')).toBe('0.3s');
  });
});

describe('ChapterSection list view', () => {
  const rows = () => Array.from(document.querySelectorAll<HTMLElement>('.note-row'));
  const ids = (elements: HTMLElement[]) => elements.map((el) => el.dataset.libraryCardId);

  it('renders 2,000 notes as at most one first step of rows', () => {
    // No perf harness exists for cards either; the guard is progressive rendering.
    const notes = Array.from({ length: 2000 }, (_, i) =>
      createMockNote({ id: `r-${i}`, title: `Row ${i}`, content: `<p>${'text '.repeat(200)}</p>` })
    );
    render(<ChapterSection {...chapterProps('thisWeek', notes)} view="list" />);

    expect(rows()).toHaveLength(20);
    expect(document.querySelectorAll('.note-card')).toHaveLength(0);
    expect(document.querySelector('.masonry-grid')).toBeNull();
    // The waterline says how many are still below.
    expect(screen.getByText(/1980/)).toBeInTheDocument();
  });

  it('keeps the same notes in the same order as the cards', () => {
    const notes = Array.from({ length: 5 }, (_, i) => createMockNote({ id: `o-${i}`, title: `Order ${i}` }));
    const { rerender } = render(<ChapterSection {...chapterProps('thisWeek', notes)} />);
    const cardOrder = ids(Array.from(document.querySelectorAll<HTMLElement>('[data-library-card-id]')))
      .sort((a, b) => notes.findIndex((n) => n.id === a) - notes.findIndex((n) => n.id === b));

    rerender(<ChapterSection {...chapterProps('thisWeek', notes)} view="list" />);
    expect(ids(rows())).toEqual(cardOrder);
    expect(ids(rows())).toEqual(notes.map((n) => n.id));
    expect(screen.getByRole('region', { name: 'thisWeek - 5 notes' })).toBeInTheDocument();
  });

  it('shows a locked note as a row with nothing to open', async () => {
    const user = userEvent.setup({ delay: null });
    const locked = createMockNote({ id: 'locked', title: '', content: '', decryptionFailed: true });
    const props = chapterProps('thisWeek', [locked, createMockNote({ id: 'ok', title: 'Fine' })]);
    render(<ChapterSection {...props} view="list" />);

    const lockedRow = screen.getByTestId('locked-note-card');
    expect(lockedRow).toHaveTextContent('This note could not be opened');
    expect(lockedRow.closest('[data-library-card-id]')).toBeNull();
    expect(lockedRow.querySelector('button[aria-label^="Open note:"]')).toBeNull();
    expect(screen.getAllByRole('button', { name: /^Open note:/ })).toHaveLength(1);

    await user.click(lockedRow);
    expect(props.onNoteClick).not.toHaveBeenCalled();
    await user.click(screen.getByRole('button', { name: 'Try again' }));
    expect(props.onRetryLockedNote).toHaveBeenCalledTimes(1);
  });

  it('shows no swipe hint, since a row has no swipe', () => {
    render(<ChapterSection {...chapterProps('thisWeek', [createMockNote()])} view="list" showGestureHint />);
    expect(screen.queryByText('Swipe right to pin a note.')).not.toBeInTheDocument();
  });

  it('skips entrance stagger on search results and when not a first load', () => {
    const notes = Array.from({ length: 4 }, (_, i) => createMockNote({ id: `e-${i}` }));
    const { rerender } = render(
      <ChapterSection {...chapterProps('thisWeek', notes)} view="list" isSearching searchQuery="note" />
    );
    expect(document.querySelectorAll('.note-card-entrance')).toHaveLength(0);

    rerender(<ChapterSection {...chapterProps('thisWeek', notes)} view="list" animateEntrance={false} />);
    expect(document.querySelectorAll('.note-card-entrance')).toHaveLength(0);
  });

  it('keeps the Pinned chapter’s Unpin on every row', () => {
    render(<ChapterSection {...chapterProps('pinned', pinnedNotes(3))} view="list" />);
    expect(screen.getAllByRole('button', { name: 'Unpin note' })).toHaveLength(3);
    expect(rows().every((row) => row.querySelector('svg.pinned-mark'))).toBe(true);
  });

  it('keeps the collapsible header and its preview', () => {
    const notes = Array.from({ length: 25 }, (_, i) => createMockNote({ id: `c-${i}`, title: `C ${i}` }));
    render(
      <ChapterSection {...chapterProps('2023-11', notes)} expanded={false} view="list" />
    );
    expect(screen.getByRole('button', { name: /25 notes/ })).toHaveAttribute('aria-expanded', 'false');
    expect(rows()).toHaveLength(0);
    expect(screen.getByText('C 0, C 1, C 2')).toBeInTheDocument();
  });

  it('never shows fewer notes after switching to the list', () => {
    const notes = Array.from({ length: 40 }, (_, i) => createMockNote({ id: `s-${i}` }));
    const props = chapterProps('thisWeek', notes);
    const { rerender } = render(<ChapterSection {...props} focusedNoteId="s-29" />);
    const cardsShown = document.querySelectorAll('[data-library-card-id]').length;
    expect(cardsShown).toBeGreaterThanOrEqual(30);

    rerender(<ChapterSection {...props} view="list" />);
    expect(rows().length).toBeGreaterThanOrEqual(cardsShown);
  });
});

describe('ChapterSection keeps loaded notes when the list changes', () => {
  const make = (count: number, prefix = 'k') =>
    Array.from({ length: count }, (_, i) => createMockNote({ id: `${prefix}-${i}`, title: `${prefix} ${i}` }));
  const shown = () => document.querySelectorAll('[data-library-card-id]').length;
  const isShown = (id: string) => document.querySelector(`[data-library-card-id="${id}"]`) !== null;

  type Extra = Partial<ComponentProps<typeof ChapterSection>>;

  /** Render a chapter with 30 of its 60 notes loaded (44 rows in a list), and nothing selected. */
  function renderLoaded(notes = make(60), extra: Extra = {}) {
    const props = { ...chapterProps('thisWeek', notes), ...extra };
    const { rerender } = render(<ChapterSection {...props} focusedNoteId="k-24" />);
    const show = (next: Extra) => rerender(<ChapterSection {...props} {...next} />);
    show({});
    expect(shown()).toBe(extra.view === 'list' ? 44 : 30);
    return { notes, show };
  }

  it.each([['cards', 30], ['list', 44]] as const)('after one note leaves, in %s view', (view, loaded) => {
    const { notes, show } = renderLoaded(make(60), { view });
    show({ notes: notes.filter((note) => note.id !== 'k-20') });
    expect(shown()).toBe(loaded);
    expect(isShown('k-20')).toBe(false);
    expect(isShown('k-29')).toBe(true);
  });

  it('after a note arrives at the top, without dropping the last loaded one', () => {
    const { notes, show } = renderLoaded();
    show({ notes: [createMockNote({ id: 'new' }), ...notes] });
    expect(isShown('new')).toBe(true);
    expect(isShown('k-29')).toBe(true);
  });

  it('after an edited note moves to the top', () => {
    const { notes, show } = renderLoaded();
    show({ notes: [notes[25], ...notes.filter((note) => note.id !== 'k-25')] });
    expect(shown()).toBe(30);
  });

  it('through several single changes in a row', () => {
    const { notes, show } = renderLoaded();
    for (let left = 59; left > 40; left -= 1) show({ notes: notes.slice(0, left) });
    expect(shown()).toBe(30);
  });

  it('loads at most one more step when many notes arrive at once', () => {
    const { notes, show } = renderLoaded();
    show({ notes: [...make(50, 'pulled'), ...notes] });
    expect(shown()).toBe(36);
  });

  it('starts again when the list is replaced', () => {
    const { show } = renderLoaded();
    show({ notes: make(60, 'other') });
    expect(shown()).toBe(6);
  });

  it('starts again when a filter leaves a few of the notes, and when it is cleared', () => {
    const { notes, show } = renderLoaded();
    show({ notes: notes.slice(10, 30) });
    expect(shown()).toBe(6);
    show({ notes });
    expect(shown()).toBe(6);
  });

  it('starts again when the reader changes the sort, even if few notes move', () => {
    const { notes, show } = renderLoaded(make(60), { arrangementKey: 'updated:updated' });
    show({ notes: [notes[1], notes[0], ...notes.slice(2)], arrangementKey: 'updated:created' });
    expect(shown()).toBe(6);
  });

  it('hears about a new sort from the library', () => {
    const now = Date.now();
    const notes = make(60).map((note, i) => ({
      ...note,
      updatedAt: new Date(now - i * 1000),
      createdAt: new Date(now - (i < 2 ? 1 - i : i) * 1000),
    }));
    const props = { notes, onNoteClick: vi.fn(), onNoteDelete: vi.fn(), onTogglePin: vi.fn() };
    const byEdit = { basis: 'updated', sort: 'updated' } as const;
    const { rerender } = render(<ChapteredLibrary {...props} arrangement={byEdit} focusedNoteId="k-24" />);
    rerender(<ChapteredLibrary {...props} arrangement={byEdit} />);
    expect(shown()).toBe(30);

    rerender(<ChapteredLibrary {...props} arrangement={{ basis: 'updated', sort: 'created' }} />);
    expect(shown()).toBe(6);
  });

  it('shows every match while searching and starts again when the search ends', () => {
    const { notes, show } = renderLoaded();
    const matches = notes.slice(0, 55);
    show({ notes: matches, isSearching: true, searchQuery: 'k' });
    expect(shown()).toBe(55);
    show({ notes });
    expect(shown()).toBe(6);
  });

  it('still reveals a selected note further down after a change', () => {
    const { notes, show } = renderLoaded();
    show({ notes: notes.slice(1), focusedNoteId: 'k-45' });
    expect(isShown('k-45')).toBe(true);
  });

  it('keeps the count through a view switch and a change in the new view', () => {
    const { notes, show } = renderLoaded();
    show({ view: 'list' });
    show({ view: 'list', notes: notes.slice(1) });
    expect(shown()).toBe(30);
    show({ notes: notes.slice(1) });
    expect(shown()).toBe(30);
  });

  it('never shows less than the first step after a short chapter grows', () => {
    const notes = make(12);
    const props = chapterProps('thisWeek', notes.slice(0, 3));
    const { rerender } = render(<ChapterSection {...props} />);
    rerender(<ChapterSection {...props} notes={notes.slice(0, 4)} />);
    expect(shown()).toBe(4);
    rerender(<ChapterSection {...props} notes={notes} />);
    expect(shown()).toBeGreaterThanOrEqual(6);
  });
});
