import type { Note } from '../types';

/** A month of this year, `2027-03`, or a past year, `2026`. */
export type OlderChapterKey = `${number}` | `${number}-${number}`;

// Chapter keys including pinned (which is handled separately from temporal)
export type ChapterKey = 'pinned' | 'thisWeek' | OlderChapterKey;

/** Search results use one ranked section instead of chronology-based chapters. */
export type LibrarySectionKey = ChapterKey | 'search';

/**
 * Which timestamp decides the chapter a note falls into.
 *
 * `'updated'` is what the library has always done. `'created'` means an edit does not
 * move a note: something written in March stays in the chapter its writing date earned,
 * however often it is revised afterwards.
 */
export type ChapterBasis = 'updated' | 'created';

/** How notes are ordered inside a chapter. */
export type NoteSortKey = 'updated' | 'created' | 'title';

export interface ChapterArrangement {
  basis: ChapterBasis;
  sort: NoteSortKey;
}

export const CHAPTER_BASIS_VALUES: readonly ChapterBasis[] = ['updated', 'created'];
export const NOTE_SORT_VALUES: readonly NoteSortKey[] = ['updated', 'created', 'title'];

/** The library's long-standing behaviour: chapters by last edited, newest edit first. */
export const DEFAULT_ARRANGEMENT: ChapterArrangement = { basis: 'updated', sort: 'updated' };

/** "Written" reads warmer than "Created" and means the same timestamp. */
export const CHAPTER_BASIS_LABELS: Record<ChapterBasis, string> = {
  updated: 'Edited',
  created: 'Written',
};

export const NOTE_SORT_LABELS: Record<NoteSortKey, string> = {
  updated: 'Edited',
  created: 'Written',
  title: 'Title',
};

export function isChapterBasis(value: unknown): value is ChapterBasis {
  return CHAPTER_BASIS_VALUES.includes(value as ChapterBasis);
}

export function isNoteSortKey(value: unknown): value is NoteSortKey {
  return NOTE_SORT_VALUES.includes(value as NoteSortKey);
}

export interface ChapterGroup {
  key: ChapterKey;
  label: string;
  notes: Note[];
  isPinned?: boolean; // Special flag for pinned section
}

/** True for a month or a year: everything after Pinned and This week. */
export function isOlderChapter(key: LibrarySectionKey): key is OlderChapterKey {
  return key !== 'pinned' && key !== 'thisWeek' && key !== 'search';
}

/** "Pinned", "This week", "March" or "2026". */
export function getChapterLabel(key: ChapterKey): string {
  if (key === 'pinned') return 'Pinned';
  if (key === 'thisWeek') return 'This week';
  const [year, month] = key.split('-').map(Number);
  // English, as the rest of the interface is.
  return month ? new Date(year, month - 1).toLocaleDateString('en', { month: 'long' }) : key;
}

/** What the line under a part-loaded chapter says. */
export function getWaterlineText(key: LibrarySectionKey, count: number): string {
  if (key === 'search') return `${count} more results...`;
  if (key === 'pinned') return `${count} more pinned...`;
  return `${count} more from ${key === 'thisWeek' ? 'this week' : getChapterLabel(key)}...`;
}

function startOfDay(date: Date): number {
  return new Date(date.getFullYear(), date.getMonth(), date.getDate()).getTime();
}

/**
 * The chapter a date belongs to: This week for today and the seven days before it, then
 * its month while that is in this year, then its year. The iPhone and Android follow the
 * same rule (`docs/reference/client-contract.md`).
 *
 * Never returns 'pinned': the note's `pinned` flag decides that.
 *
 * @param startOfToday Pass it when sorting many notes, so it is worked out once.
 */
export function getChapterForDate(date: Date, startOfToday = startOfDay(new Date())): Exclude<ChapterKey, 'pinned'> {
  const days = Math.floor((startOfToday - startOfDay(date)) / (1000 * 60 * 60 * 24));
  if (days < 8) return 'thisWeek';

  const year = date.getFullYear();
  if (year < new Date(startOfToday).getFullYear()) return `${year}`;
  return `${year}-${String(date.getMonth() + 1).padStart(2, '0')}` as OlderChapterKey;
}

function isUsableDate(date: Date | null | undefined): date is Date {
  return date instanceof Date && !Number.isNaN(date.getTime());
}

function timeOf(date: Date | null | undefined): number {
  return isUsableDate(date) ? date.getTime() : 0;
}

/**
 * The timestamp the chapter is decided by. A note whose basis date is missing or
 * unparseable falls back to the other timestamp: an invalid date sorts as the epoch,
 * so without the fallback choosing a basis would drop such a note into 1970.
 */
function chapterDate(note: Note, basis: ChapterBasis): Date {
  const preferred = basis === 'created' ? note.createdAt : note.updatedAt;
  if (isUsableDate(preferred)) return preferred;

  const fallback = basis === 'created' ? note.updatedAt : note.createdAt;
  return isUsableDate(fallback) ? fallback : new Date(0);
}

/**
 * Titles order A to Z, ignoring case and accents, with digits read as numbers so
 * "Chapter 2" precedes "Chapter 10". An untitled note has no title to order by, so it
 * goes last rather than heading the chapter.
 */
function compareTitles(a: Note, b: Note): number {
  const left = (a.title ?? '').trim();
  const right = (b.title ?? '').trim();
  if (!left || !right) return left ? -1 : right ? 1 : 0;
  return left.localeCompare(right, undefined, { sensitivity: 'base', numeric: true });
}

/**
 * Order two notes by the reader's chosen key. Ties fall through to the newest edit and
 * then the id, so duplicate titles and identical timestamps hold one stable order
 * instead of shuffling between renders.
 */
export function compareNotes(a: Note, b: Note, sort: NoteSortKey): number {
  const primary = sort === 'title'
    ? compareTitles(a, b)
    : timeOf(sort === 'created' ? b.createdAt : b.updatedAt)
      - timeOf(sort === 'created' ? a.createdAt : a.updatedAt);
  if (primary !== 0) return primary;

  const byEdit = timeOf(b.updatedAt) - timeOf(a.updatedAt);
  return byEdit !== 0 ? byEdit : a.id.localeCompare(b.id);
}

/**
 * Group notes into temporal chapters, ordered inside each chapter by the reader's
 * chosen key.
 *
 * `basis` picks the timestamp a chapter is decided by; `sort` picks the order within
 * one. Pinned notes are extracted into a separate "Pinned" chapter that appears first
 * and the basis never applies to them — a pinned note is pinned whichever timestamp is
 * being read. The order within Pinned does follow `sort`, since Pinned is a chapter.
 *
 * Grouping only reorders: every note in, exactly once out, under any arrangement. It
 * never filters, so a search result stays a search result whatever the reader chose.
 *
 * Returns only chapters that have notes (honest presence).
 */
export function groupNotesByChapter(
  notes: Note[],
  arrangement: Partial<ChapterArrangement> = {}
): ChapterGroup[] {
  const basis = arrangement.basis ?? DEFAULT_ARRANGEMENT.basis;
  const sort = arrangement.sort ?? DEFAULT_ARRANGEMENT.sort;
  const byChosenKey = (a: Note, b: Note) => compareNotes(a, b, sort);
  const startOfToday = startOfDay(new Date());

  const chapters = new Map<ChapterKey, Note[]>();
  for (const note of notes) {
    const key = note.pinned ? 'pinned' : getChapterForDate(chapterDate(note, basis), startOfToday);
    const chapter = chapters.get(key);
    if (chapter) chapter.push(note);
    else chapters.set(key, [note]);
  }

  // "2027-03" sorts after "2027-02" and after "2026", so newest first is plain reverse order.
  const order = [...chapters.keys()].filter(isOlderChapter).sort().reverse() as ChapterKey[];

  return (['pinned', 'thisWeek', ...order] as ChapterKey[]).flatMap((key) => {
    const chapterNotes = chapters.get(key);
    if (!chapterNotes) return [];
    return [{
      key,
      label: getChapterLabel(key),
      notes: chapterNotes.sort(byChosenKey),
      ...(key === 'pinned' && { isPinned: true }),
    }];
  });
}

/** A library this small starts with every chapter open. */
const SMALL_LIBRARY = 20;

/**
 * Whether a chapter starts open. Pinned and This week always do. Months and years start
 * closed, one line each, except in a small library. With nothing pinned and nothing from
 * this week the newest month or year opens, so the page never starts with no notes on it.
 */
export function startsOpen(key: LibrarySectionKey, chapters: readonly { key: LibrarySectionKey }[], totalNotes: number): boolean {
  return !isOlderChapter(key) || totalNotes < SMALL_LIBRARY || chapters[0]?.key === key;
}
