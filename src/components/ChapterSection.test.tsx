import { fireEvent, render, screen } from '@testing-library/react';
import { describe, expect, it, vi } from 'vitest';
import type { Note } from '../types';
import { createMockNote } from '../test/factories';
import type { ChapterKey } from '../utils/temporalGrouping';
import { ChapterSection } from './ChapterSection';

function chapterProps(chapterKey: ChapterKey, notes: Note[]) {
  return {
    chapterKey,
    label: chapterKey,
    notes,
    defaultExpanded: true,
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
    ['earlier', '0.9'],
    ['archive', '0.9'],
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
    render(<ChapterSection {...chapterProps('earlier', notes)} defaultExpanded={false} />);

    expect(screen.getByText(/First words · Note 1 · Note 2/)).toBeInTheDocument();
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
