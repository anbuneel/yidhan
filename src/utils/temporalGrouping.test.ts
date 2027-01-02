import { describe, it, expect, vi, beforeEach, afterEach } from 'vitest';
import {
  compareNotes,
  getChapterForDate,
  groupNotesByChapter,
  getChapterLabel,
  getWaterlineText,
  startsOpen,
  CHAPTER_BASIS_VALUES,
  NOTE_SORT_VALUES,
  DEFAULT_ARRANGEMENT,
  isChapterBasis,
  isNoteSortKey,
  type ChapterArrangement,
  type ChapterKey,
} from './temporalGrouping';
import { createMockNote, createMockNoteWithDate } from '../test/factories';
import type { Note } from '../types';

describe('temporalGrouping', () => {
  // Fix the current date for consistent tests
  beforeEach(() => {
    vi.useFakeTimers();
    vi.setSystemTime(new Date('2024-01-15T12:00:00'));
  });

  afterEach(() => {
    vi.useRealTimers();
  });

  describe('getChapterForDate', () => {
    it('returns "thisWeek" for today', () => {
      const today = new Date('2024-01-15T10:00:00');
      expect(getChapterForDate(today)).toBe('thisWeek');
    });

    it('returns "thisWeek" for 7 days ago', () => {
      const sevenDaysAgo = new Date('2024-01-08T10:00:00');
      expect(getChapterForDate(sevenDaysAgo)).toBe('thisWeek');
    });

    it.each([
      ['2024-01-07T10:00:00', '2024-01'], // eight days ago, this year
      ['2024-01-01T00:00:00', '2024-01'],
      ['2023-12-31T23:59:00', '2023'], // one minute earlier is last year
      ['2023-01-01T00:00:00', '2023'],
      ['2019-06-15T10:00:00', '2019'],
    ])('puts %s in %s', (date, key) => {
      expect(getChapterForDate(new Date(date))).toBe(key);
    });

    it('gives each month of this year its own chapter', () => {
      vi.setSystemTime(new Date('2024-12-20T12:00:00'));
      expect(getChapterForDate(new Date('2024-12-12T10:00:00'))).toBe('2024-12');
      expect(getChapterForDate(new Date('2024-09-30T23:59:00'))).toBe('2024-09');
      expect(getChapterForDate(new Date('2024-02-29T10:00:00'))).toBe('2024-02');
    });

    it('keeps the last days of December in This week on New Year’s Day', () => {
      vi.setSystemTime(new Date('2024-01-01T09:00:00'));
      expect(getChapterForDate(new Date('2023-12-25T10:00:00'))).toBe('thisWeek');
      expect(getChapterForDate(new Date('2023-12-24T10:00:00'))).toBe('2023');
    });

    it('reads a date from a fast clock as this week', () => {
      expect(getChapterForDate(new Date('2025-03-01T10:00:00'))).toBe('thisWeek');
    });
  });

  describe('groupNotesByChapter', () => {
    it('returns empty array for empty notes', () => {
      const result = groupNotesByChapter([]);
      expect(result).toEqual([]);
    });

    it('groups a single note into the correct chapter', () => {
      const note = createMockNote({ updatedAt: new Date('2024-01-15T10:00:00') });
      const result = groupNotesByChapter([note]);

      expect(result).toHaveLength(1);
      expect(result[0].key).toBe('thisWeek');
      expect(result[0].notes).toHaveLength(1);
      expect(result[0].notes[0].id).toBe(note.id);
    });

    it('separates pinned notes into their own chapter', () => {
      const pinnedNote = createMockNote({
        pinned: true,
        updatedAt: new Date('2024-01-15T10:00:00'),
      });
      const unpinnedNote = createMockNote({
        pinned: false,
        updatedAt: new Date('2024-01-15T10:00:00'),
      });

      const result = groupNotesByChapter([pinnedNote, unpinnedNote]);

      expect(result).toHaveLength(2);
      expect(result[0].key).toBe('pinned');
      expect(result[0].isPinned).toBe(true);
      expect(result[0].notes).toHaveLength(1);
      expect(result[1].key).toBe('thisWeek');
      expect(result[1].notes).toHaveLength(1);
    });

    it('puts pinned chapter first regardless of note dates', () => {
      const oldPinnedNote = createMockNote({
        pinned: true,
        updatedAt: new Date('2020-01-01T10:00:00'),
      });
      const recentNote = createMockNote({
        pinned: false,
        updatedAt: new Date('2024-01-15T10:00:00'),
      });

      const result = groupNotesByChapter([recentNote, oldPinnedNote]);

      expect(result[0].key).toBe('pinned');
      expect(result[1].key).toBe('thisWeek');
    });

    it('omits empty chapters (honest presence)', () => {
      const thisWeekNote = createMockNoteWithDate(0);
      const archiveNote = createMockNoteWithDate(120);

      const result = groupNotesByChapter([thisWeekNote, archiveNote]);

      // No line for a month with no notes.
      expect(result).toHaveLength(2);
      expect(result.map((c) => c.key)).toEqual(['thisWeek', '2023']);
    });

    it('orders months newest first, then years newest first', () => {
      vi.setSystemTime(new Date('2024-11-20T12:00:00'));
      const at = (date: string) => createMockNote({ createdAt: new Date(date), updatedAt: new Date(date) });
      const notes = ['2022-05-01', '2024-09-10', '2024-11-19', '2023-12-31', '2024-10-02', '2024-11-02', '2024-01-05'].map(at);

      const result = groupNotesByChapter([...notes, createMockNote({ pinned: true })]);

      expect(result.map((c) => c.label))
        .toEqual(['Pinned', 'This week', 'November', 'October', 'September', 'January', '2023', '2022']);
    });

    it('includes correct labels for each chapter', () => {
      const pinnedNote = createMockNote({ pinned: true });
      const thisWeekNote = createMockNoteWithDate(0);

      const result = groupNotesByChapter([pinnedNote, thisWeekNote]);

      expect(result[0].label).toBe('Pinned');
      expect(result[1].label).toBe('This week');
    });
  });

  describe('groupNotesByChapter arrangement', () => {
    /** Every combination the reader can choose, for the invariants that hold across all. */
    const ALL_ARRANGEMENTS: ChapterArrangement[] = CHAPTER_BASIS_VALUES.flatMap((basis) =>
      NOTE_SORT_VALUES.map((sort) => ({ basis, sort }))
    );

    const chapterOf = (notes: Note[], id: string, arrangement?: Partial<ChapterArrangement>) =>
      groupNotesByChapter(notes, arrangement).find((chapter) =>
        chapter.notes.some((note) => note.id === id)
      )?.key;

    const idsOf = (notes: Note[], arrangement?: Partial<ChapterArrangement>) =>
      groupNotesByChapter(notes, arrangement).flatMap((chapter) =>
        chapter.notes.map((note) => note.id)
      );

    describe('chapter basis', () => {
      it.each([
        ['no arrangement is given', undefined],
        ['the basis is "updated"', { basis: 'updated' as const }],
      ])('groups by last edited when %s', (_name, arrangement) => {
        const revived = createMockNoteWithDate(40, { updatedAt: new Date('2024-01-15T09:00:00') });

        const result = groupNotesByChapter([revived], arrangement);

        expect(result.map((c) => c.key)).toEqual(['thisWeek']);
      });

      it('leaves an edited old note in its original chapter when the basis is "created"', () => {
        // The item's "done when": editing an old note does not drag it into This Week.
        const revived = createMockNoteWithDate(40, { updatedAt: new Date('2024-01-15T09:00:00') });

        const result = groupNotesByChapter([revived], { basis: 'created' });

        expect(result.map((c) => c.key)).toEqual(['2023']);
      });

      it('moves nothing when both timestamps sit in the same chapter', () => {
        const notes = [createMockNoteWithDate(2), createMockNoteWithDate(40)];

        expect(idsOf(notes, { basis: 'updated' })).toEqual(idsOf(notes, { basis: 'created' }));
      });

      it('falls back to the edit date when a note has no usable created date', () => {
        // An invalid date reads as the epoch, which would silently mean 1970.
        const broken = createMockNoteWithDate(2, { createdAt: new Date('nonsense') });

        const result = groupNotesByChapter([broken], { basis: 'created' });

        expect(result.map((c) => c.key)).toEqual(['thisWeek']);
      });

      it('keeps the default when an unknown arrangement value is asked for', () => {
        expect(isChapterBasis('sideways')).toBe(false);
        expect(isNoteSortKey('sideways')).toBe(false);
        expect(isChapterBasis(DEFAULT_ARRANGEMENT.basis)).toBe(true);
        expect(isNoteSortKey(DEFAULT_ARRANGEMENT.sort)).toBe(true);
      });
    });

    describe('what the basis must not touch', () => {
      it('keeps a pinned note in Pinned under either basis', () => {
        // Pinned is not a temporal chapter, so no timestamp may move a note out of it.
        const pinned = createMockNoteWithDate(200, {
          pinned: true,
          updatedAt: new Date('2024-01-15T09:00:00'),
        });

        for (const basis of CHAPTER_BASIS_VALUES) {
          const result = groupNotesByChapter([pinned], { basis });
          expect(result.map((c) => c.key)).toEqual(['pinned']);
        }
      });

      it('keeps Pinned first even when the basis would order chapters differently', () => {
        const pinned = createMockNoteWithDate(200, { pinned: true });
        const recent = createMockNoteWithDate(1);

        for (const basis of CHAPTER_BASIS_VALUES) {
          const result = groupNotesByChapter([pinned, recent], { basis });
          expect(result.map((c) => c.key)).toEqual(['pinned', 'thisWeek']);
        }
      });

      it('shows every note exactly once under every arrangement', () => {
        // A note whose two timestamps disagree is the one that could be lost or doubled.
        const notes = [
          createMockNoteWithDate(40, { id: 'revived', updatedAt: new Date('2024-01-15T09:00:00') }),
          createMockNoteWithDate(0, { id: 'fresh' }),
          createMockNoteWithDate(120, { id: 'old' }),
          createMockNoteWithDate(200, { id: 'pinned-old', pinned: true }),
          createMockNoteWithDate(9, { id: 'last-week' }),
        ];

        for (const arrangement of ALL_ARRANGEMENTS) {
          const ids = idsOf(notes, arrangement);
          expect(new Set(ids).size).toBe(notes.length);
          expect([...ids].sort()).toEqual(notes.map((n) => n.id).sort());
        }
      });

      it('does not change chapter membership when only the sort changes', () => {
        const notes = [
          createMockNoteWithDate(1, { id: 'a', title: 'Zebra' }),
          createMockNoteWithDate(20, { id: 'b', title: 'Apple' }),
          createMockNoteWithDate(120, { id: 'c', title: 'Mango' }),
        ];

        for (const sort of NOTE_SORT_VALUES) {
          expect(chapterOf(notes, 'a', { sort })).toBe('thisWeek');
          expect(chapterOf(notes, 'b', { sort })).toBe('2023');
          expect(chapterOf(notes, 'c', { sort })).toBe('2023');
        }
      });

      it('does not reorder the array it was handed', () => {
        // `useVisibleNotes` memoizes the list it passes in; sorting it in place would
        // corrupt that cache for every other reader of it.
        const notes = [
          createMockNoteWithDate(1, { id: 'a', title: 'Zebra' }),
          createMockNoteWithDate(2, { id: 'b', title: 'Apple' }),
        ];

        groupNotesByChapter(notes, { sort: 'title' });

        expect(notes.map((n) => n.id)).toEqual(['a', 'b']);
      });
    });

    describe('within-chapter order', () => {
      it('puts the newest edit first by default', () => {
        const older = createMockNoteWithDate(3, { id: 'older' });
        const newer = createMockNoteWithDate(1, { id: 'newer' });

        const result = groupNotesByChapter([older, newer]);

        expect(result[0].notes.map((n) => n.id)).toEqual(['newer', 'older']);
      });

      it('orders by created date when the sort is "created"', () => {
        // Written first but edited last: the two orders are opposites, so one cannot
        // pass by accident.
        const writtenFirst = createMockNoteWithDate(5, {
          id: 'written-first',
          updatedAt: new Date('2024-01-15T11:00:00'),
        });
        const writtenSecond = createMockNoteWithDate(3, {
          id: 'written-second',
          updatedAt: new Date('2024-01-15T10:00:00'),
        });

        const byCreated = groupNotesByChapter([writtenFirst, writtenSecond], { sort: 'created' });
        const byUpdated = groupNotesByChapter([writtenFirst, writtenSecond], { sort: 'updated' });

        expect(byCreated[0].notes.map((n) => n.id)).toEqual(['written-second', 'written-first']);
        expect(byUpdated[0].notes.map((n) => n.id)).toEqual(['written-first', 'written-second']);
      });

      it('orders by title when the sort is "title"', () => {
        const notes = [
          createMockNoteWithDate(1, { id: 'c', title: 'Mountains' }),
          createMockNoteWithDate(2, { id: 'a', title: 'apples' }),
          createMockNoteWithDate(3, { id: 'b', title: 'Bread' }),
        ];

        const result = groupNotesByChapter(notes, { sort: 'title' });

        expect(result[0].notes.map((n) => n.id)).toEqual(['a', 'b', 'c']);
      });

      it('reads digits in a title as numbers', () => {
        const notes = [
          createMockNoteWithDate(1, { id: 'ten', title: 'Chapter 10' }),
          createMockNoteWithDate(2, { id: 'two', title: 'Chapter 2' }),
        ];

        const result = groupNotesByChapter(notes, { sort: 'title' });

        expect(result[0].notes.map((n) => n.id)).toEqual(['two', 'ten']);
      });

      it('sends untitled notes to the end rather than the top', () => {
        const notes = [
          createMockNoteWithDate(1, { id: 'blank', title: '' }),
          createMockNoteWithDate(2, { id: 'spaces', title: '   ' }),
          createMockNoteWithDate(3, { id: 'named', title: 'Willow' }),
        ];

        const result = groupNotesByChapter(notes, { sort: 'title' });

        expect(result[0].notes.map((n) => n.id)).toEqual(['named', 'blank', 'spaces']);
      });

      it('keeps a stable order for notes sharing one title', () => {
        // Duplicate titles decide nothing, so the newest edit breaks the tie and the
        // order does not shuffle between renders.
        const notes = [
          createMockNoteWithDate(3, { id: 'stale', title: 'Draft' }),
          createMockNoteWithDate(1, { id: 'recent', title: 'Draft' }),
          createMockNoteWithDate(2, { id: 'middling', title: 'draft' }),
        ];

        const first = groupNotesByChapter(notes, { sort: 'title' });
        const second = groupNotesByChapter(notes, { sort: 'title' });

        expect(first[0].notes.map((n) => n.id)).toEqual(['recent', 'middling', 'stale']);
        expect(second[0].notes.map((n) => n.id)).toEqual(first[0].notes.map((n) => n.id));
      });

      it('keeps a stable order for notes sharing every timestamp', () => {
        const shared = { createdAt: new Date('2024-01-14T08:00:00'), updatedAt: new Date('2024-01-14T08:00:00') };
        const notes = [
          createMockNote({ id: 'b-id', title: 'Same', ...shared }),
          createMockNote({ id: 'a-id', title: 'Same', ...shared }),
        ];

        for (const sort of NOTE_SORT_VALUES) {
          const result = groupNotesByChapter(notes, { sort });
          expect(result[0].notes.map((n) => n.id)).toEqual(['a-id', 'b-id']);
        }
      });

      it('orders every chapter, not just the first', () => {
        const notes = [
          createMockNoteWithDate(1, { id: 'week-z', title: 'Zebra' }),
          createMockNoteWithDate(2, { id: 'week-a', title: 'Apple' }),
          createMockNoteWithDate(120, { id: 'archive-z', title: 'Zither' }),
          createMockNoteWithDate(121, { id: 'archive-a', title: 'Anchor' }),
        ];

        const result = groupNotesByChapter(notes, { sort: 'title' });

        expect(result.map((c) => c.key)).toEqual(['thisWeek', '2023']);
        expect(result[0].notes.map((n) => n.id)).toEqual(['week-a', 'week-z']);
        expect(result[1].notes.map((n) => n.id)).toEqual(['archive-a', 'archive-z']);
      });

      it('orders the Pinned chapter by the chosen sort too', () => {
        const notes = [
          createMockNoteWithDate(1, { id: 'z', title: 'Zebra', pinned: true }),
          createMockNoteWithDate(2, { id: 'a', title: 'Apple', pinned: true }),
        ];

        expect(groupNotesByChapter(notes, { sort: 'title' })[0].notes.map((n) => n.id))
          .toEqual(['a', 'z']);
        expect(groupNotesByChapter(notes, { sort: 'updated' })[0].notes.map((n) => n.id))
          .toEqual(['z', 'a']);
      });
    });

    describe('compareNotes', () => {
      it('is symmetric, so a sort cannot depend on argument order', () => {
        const early = createMockNoteWithDate(5, { id: 'early', title: 'Anchor' });
        const late = createMockNoteWithDate(1, { id: 'late', title: 'Zither' });

        for (const sort of NOTE_SORT_VALUES) {
          expect(Math.sign(compareNotes(early, late, sort)))
            .toBe(-Math.sign(compareNotes(late, early, sort)));
        }
      });

      it('reports no difference between a note and itself', () => {
        const note = createMockNoteWithDate(4, { title: 'Anchor' });

        for (const sort of NOTE_SORT_VALUES) {
          expect(compareNotes(note, note, sort)).toBe(0);
        }
      });
    });
  });

  describe('startsOpen', () => {
    const chapters = [{ key: 'pinned' }, { key: 'thisWeek' }, { key: '2024-01' }, { key: '2023' }] as const;

    it('opens everything in a library of fewer than 20 notes', () => {
      for (const { key } of chapters) expect(startsOpen(key, chapters, 19)).toBe(true);
    });

    it('opens only Pinned and This week from 20 notes', () => {
      expect(chapters.map(({ key }) => startsOpen(key, chapters, 20))).toEqual([true, true, false, false]);
    });

    it('opens the newest chapter when there is nothing pinned and nothing from this week', () => {
      const older = chapters.slice(2);
      expect(older.map(({ key }) => startsOpen(key, older, 300))).toEqual([true, false]);
    });

    it('always opens a ranked search', () => {
      expect(startsOpen('search', [{ key: 'search' }], 300)).toBe(true);
    });
  });

  it('names chapters and the line under a part-loaded one', () => {
    expect((['pinned', 'thisWeek', '2024-03', '2023'] satisfies ChapterKey[]).map(getChapterLabel))
      .toEqual(['Pinned', 'This week', 'March', '2023']);
    expect(getWaterlineText('2024-03', 15)).toBe('15 more from March...');
    expect(getWaterlineText('2023', 4)).toBe('4 more from 2023...');
    expect(getWaterlineText('thisWeek', 7)).toBe('7 more from this week...');
  });
});
