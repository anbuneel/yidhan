import { describe, it, expect, vi, beforeEach, afterEach } from 'vitest';
import { act, render, screen } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { ChapteredLibrary } from './ChapteredLibrary';
import { resetLibraryEntranceForTests } from '../utils/libraryEntrance';
import { resetChapterChoicesForTests } from '../utils/openChapters';
import { createMockNote } from '../test/factories';

// Mock the grouping, keeping the module's real vocabulary — the arrange
// controls read their option lists from it.
vi.mock('../utils/temporalGrouping', async (importOriginal) => ({
  ...(await importOriginal<typeof import('../utils/temporalGrouping')>()),
  groupNotesByChapter: vi.fn(),
}));

// Import after mocking
import * as temporalGrouping from '../utils/temporalGrouping';

// Mock child components
vi.mock('./ChapterSection', () => ({
  ChapterSection: ({
    chapterKey,
    label,
    notes,
    isCompact,
    expanded,
    onExpandedChange,
    animateEntrance,
    onNoteClick,
    onNoteDelete,
    onTogglePin,
    view,
  }: {
    chapterKey: string;
    label: string;
    notes: { id: string }[];
    view?: string;
    isCompact?: boolean;
    expanded: boolean;
    onExpandedChange: (key: string, expanded: boolean) => void;
    animateEntrance?: boolean;
    onNoteClick: (id: string) => void;
    onNoteDelete: (id: string) => void;
    onTogglePin: (id: string, pinned: boolean) => void;
  }) => (
    <div
      data-testid={`chapter-${chapterKey}`}
      id={`chapter-${chapterKey}`}
      data-compact={String(Boolean(isCompact))}
      data-animate-entrance={String(Boolean(animateEntrance))}
      data-view={view}
      data-expanded={String(expanded)}
    >
      <h2>{label}</h2>
      <button type="button" onClick={() => onExpandedChange(chapterKey, !expanded)}>Fold {label}</button>
      <span data-testid={`${chapterKey}-count`}>{notes.length} notes</span>
      {notes.map((note) => (
        <div key={note.id} data-testid={`note-${note.id}`}>
          <button type="button" onClick={() => onNoteClick(note.id)}>Click {note.id}</button>
          <button type="button" onClick={() => onNoteDelete(note.id)}>Delete {note.id}</button>
          <button type="button" onClick={() => onTogglePin(note.id, true)}>Pin {note.id}</button>
        </div>
      ))}
    </div>
  ),
}));

vi.mock('./ChapterNav', () => ({
  ChapterNav: ({
    chapters,
    currentChapter,
    onChapterClick,
  }: {
    chapters: { key: string; label: string }[];
    currentChapter: string | null;
    onChapterClick: (key: string) => void;
  }) => (
    <nav data-testid="chapter-nav">
      {chapters.map((c) => (
        <button type="button"
          key={c.key}
          data-testid={`nav-${c.key}`}
          data-current={currentChapter === c.key}
          onClick={() => onChapterClick(c.key)}
        >
          {c.label}
        </button>
      ))}
    </nav>
  ),
}));

vi.mock('./TimeRibbon', () => ({
  TimeRibbon: ({
    chapters,
    currentChapter,
    onChapterClick,
  }: {
    chapters: { key: string; label: string }[];
    currentChapter: string | null;
    onChapterClick: (key: string) => void;
  }) => (
    <div data-testid="time-ribbon">
      {chapters.map((c) => (
        <button type="button"
          key={c.key}
          data-testid={`ribbon-${c.key}`}
          data-current={currentChapter === c.key}
          onClick={() => onChapterClick(c.key)}
        >
          {c.label}
        </button>
      ))}
    </div>
  ),
}));

describe('ChapteredLibrary', () => {
  const defaultProps = {
    notes: [],
    onNoteClick: vi.fn(),
    onNoteDelete: vi.fn(),
    onTogglePin: vi.fn(),
  };

  beforeEach(() => {
    vi.clearAllMocks();
    resetLibraryEntranceForTests();
    resetChapterChoicesForTests();
    // Set default mock implementations
    vi.mocked(temporalGrouping.groupNotesByChapter).mockReturnValue([]);
  });

  describe('empty state', () => {
    it('shows empty state with create button when no notes', () => {
      const onNewNote = vi.fn();
      render(<ChapteredLibrary {...defaultProps} onNewNote={onNewNote} />);

      expect(screen.getByText('Your notes await')).toBeInTheDocument();
      expect(screen.getByText('Write a note to get started.')).toBeInTheDocument();
      expect(screen.queryByText(/quiet space/i)).not.toBeInTheDocument();
      // Shared by /demo (unencrypted Practice Space), so the empty state must never claim encryption.
      expect(document.body).not.toHaveTextContent(/encrypt/i);
      const createButton = screen.getByRole('button', { name: 'Create your first note' });
      expect(createButton).toBeInTheDocument();
      expect(createButton).toHaveStyle({ borderRadius: 'var(--radius-button)' });
      expect(createButton.className).not.toMatch(/\brounded-lg\b/);
      expect(createButton.className).toMatch(/\bfocus-ring\b/);
    });

    it('keeps search-empty distinct from library-empty and without a create button', () => {
      render(<ChapteredLibrary {...defaultProps} isSearching searchQuery="nothing" onNewNote={vi.fn()} />);

      expect(screen.getByRole('heading', { name: 'No matching notes' })).toBeInTheDocument();
      expect(screen.queryByText('Your notes await')).not.toBeInTheDocument();
      expect(screen.queryByRole('button', { name: 'Create your first note' })).not.toBeInTheDocument();
    });

    it('calls onNewNote when create button clicked', async () => {
      const user = userEvent.setup({ delay: null });
      const onNewNote = vi.fn();
      render(<ChapteredLibrary {...defaultProps} onNewNote={onNewNote} />);

      await user.click(screen.getByText('Create your first note'));

      expect(onNewNote).toHaveBeenCalled();
    });

    it('does not show create button when onNewNote not provided', () => {
      render(<ChapteredLibrary {...defaultProps} />);

      expect(screen.getByText('Your notes await')).toBeInTheDocument();
      expect(screen.queryByText('Create your first note')).not.toBeInTheDocument();
    });

    it('shows keyboard shortcut hint', () => {
      render(<ChapteredLibrary {...defaultProps} onNewNote={vi.fn()} />);

      expect(screen.getByText('N')).toBeInTheDocument();
    });

    it('shows normal empty state even when search is active with no notes', () => {
      render(<ChapteredLibrary {...defaultProps} searchQuery="nonexistent" />);

      // With 0 notes, shows the standard empty state (focused-gaze search only applies when notes exist)
      expect(screen.getByText('Your notes await')).toBeInTheDocument();
    });

    it('keeps the library surface quiet while notes are loading', () => {
      render(<ChapteredLibrary {...defaultProps} isLoading />);

      expect(screen.getByTestId('library-view')).toHaveAttribute('aria-busy', 'true');
      expect(screen.queryByText('Your notes await')).not.toBeInTheDocument();
      expect(screen.queryByText('Create your first note')).not.toBeInTheDocument();
    });
  });

  describe('empty search', () => {
    it('offers Clear search, as accent text rather than a filled button', async () => {
      const user = userEvent.setup({ delay: null });
      const onClearSearch = vi.fn();
      render(<ChapteredLibrary {...defaultProps} isSearching searchQuery="sundial" onClearSearch={onClearSearch} />);

      const clear = screen.getByRole('button', { name: 'Clear search' });
      expect(clear).toHaveStyle({ color: 'var(--color-accent-text)' });
      expect(clear.getAttribute('style')).not.toContain('--color-cta-bg');
      expect(clear.className).not.toMatch(/rounded-(full|lg)\b/);
      await user.click(clear);
      expect(onClearSearch).toHaveBeenCalledTimes(1);
    });

    it('offers Clear search for a query made only of operators', () => {
      render(<ChapteredLibrary {...defaultProps} isSearching searchQuery="tag:missing is:pinned" onClearSearch={vi.fn()} />);

      expect(screen.getByRole('button', { name: 'Clear search' })).toBeInTheDocument();
    });

    it('names the tag filter and offers to search all notes, keeping the query', async () => {
      const user = userEvent.setup({ delay: null });
      const onSearchAllNotes = vi.fn();
      render(
        <ChapteredLibrary
          {...defaultProps}
          isSearching
          searchQuery=" sundial "
          onClearSearch={vi.fn()}
          filterTagNames={['Journal']}
          onSearchAllNotes={onSearchAllNotes}
        />
      );

      expect(screen.getByText('Nothing in Journal matches “sundial”.')).toBeInTheDocument();
      await user.click(screen.getByRole('button', { name: 'Search all notes' }));
      expect(onSearchAllNotes).toHaveBeenCalledTimes(1);
    });

    it('names every tag of a multi-tag filter', () => {
      render(
        <ChapteredLibrary
          {...defaultProps}
          isSearching
          searchQuery="sundial"
          filterTagNames={['Journal', 'Ideas', 'Reading']}
          onSearchAllNotes={vi.fn()}
        />
      );

      expect(screen.getByText('Nothing in Journal, Ideas and Reading matches “sundial”.')).toBeInTheDocument();
    });

    it('offers no scope line or Search all notes without a tag filter', () => {
      render(
        <ChapteredLibrary {...defaultProps} isSearching searchQuery="sundial" onClearSearch={vi.fn()} filterTagNames={[]} onSearchAllNotes={vi.fn()} />
      );

      expect(screen.queryByText(/Nothing in/)).not.toBeInTheDocument();
      expect(screen.queryByRole('button', { name: 'Search all notes' })).not.toBeInTheDocument();
    });

    it('does not show on an empty library with no search', () => {
      render(<ChapteredLibrary {...defaultProps} onClearSearch={vi.fn()} filterTagNames={['Journal']} onSearchAllNotes={vi.fn()} />);

      expect(screen.getByText('Your notes await')).toBeInTheDocument();
      expect(screen.queryByText('No matching notes')).not.toBeInTheDocument();
      expect(screen.queryByRole('button', { name: 'Clear search' })).not.toBeInTheDocument();
    });

    it('does not show while a search has results', () => {
      const note = createMockNote({ id: 'hit' });
      vi.mocked(temporalGrouping.groupNotesByChapter).mockReturnValue([
        { key: 'thisWeek', label: 'This week', notes: [note], isPinned: false },
      ]);
      render(<ChapteredLibrary {...defaultProps} notes={[note]} isSearching searchQuery="hit" onClearSearch={vi.fn()} />);

      expect(screen.queryByText('No matching notes')).not.toBeInTheDocument();
      expect(screen.queryByRole('button', { name: 'Clear search' })).not.toBeInTheDocument();
    });

    it('does not take focus from an open dialog when a search empties the list', () => {
      const note = createMockNote({ id: 'hit' });
      vi.mocked(temporalGrouping.groupNotesByChapter).mockReturnValue([
        { key: 'thisWeek', label: 'This week', notes: [note], isPinned: false },
      ]);
      const { rerender } = render(
        <>
          <div role="dialog" aria-modal="true"><button type="button">Dialog action</button></div>
          <ChapteredLibrary {...defaultProps} notes={[note]} isSearching searchQuery="h" onClearSearch={vi.fn()} />
        </>
      );
      const dialogAction = screen.getByRole('button', { name: 'Dialog action' });
      dialogAction.focus();

      rerender(
        <>
          <div role="dialog" aria-modal="true"><button type="button">Dialog action</button></div>
          <ChapteredLibrary {...defaultProps} notes={[]} isSearching searchQuery="hzz" onClearSearch={vi.fn()} />
        </>
      );

      expect(screen.getByText('No matching notes')).toBeInTheDocument();
      expect(dialogAction).toHaveFocus();
    });
  });

  describe('with notes', () => {
    const mockNotes = [
      createMockNote({ id: 'note-1', title: 'Note 1', pinned: true }),
      createMockNote({ id: 'note-2', title: 'Note 2' }),
      createMockNote({ id: 'note-3', title: 'Note 3' }),
    ];

    const mockChapters = [
      { key: 'pinned', label: 'Pinned', notes: [mockNotes[0]], isPinned: true },
      { key: 'thisWeek', label: 'This week', notes: [mockNotes[1], mockNotes[2]], isPinned: false },
    ];

    beforeEach(() => {
      vi.mocked(temporalGrouping.groupNotesByChapter).mockReturnValue(mockChapters);
    });

    it('renders chapter sections', () => {
      render(<ChapteredLibrary {...defaultProps} notes={mockNotes} />);

      expect(screen.getByTestId('chapter-pinned')).toBeInTheDocument();
      expect(screen.getByTestId('chapter-thisWeek')).toBeInTheDocument();
      // Use getAllByText since text appears in multiple elements (h2, nav, ribbon)
      expect(screen.getAllByText('Pinned').length).toBeGreaterThan(0);
      expect(screen.getAllByText('This week').length).toBeGreaterThan(0);
    });

    it('renders correct note counts per chapter', () => {
      render(<ChapteredLibrary {...defaultProps} notes={mockNotes} />);

      expect(screen.getByTestId('pinned-count')).toHaveTextContent('1 notes');
      expect(screen.getByTestId('thisWeek-count')).toHaveTextContent('2 notes');
    });

    it('renders ChapterNav with chapters', () => {
      render(<ChapteredLibrary {...defaultProps} notes={mockNotes} />);

      expect(screen.getByTestId('chapter-nav')).toBeInTheDocument();
      expect(screen.getByTestId('nav-pinned')).toBeInTheDocument();
      expect(screen.getByTestId('nav-thisWeek')).toBeInTheDocument();
    });

    it('renders TimeRibbon with chapters', () => {
      render(<ChapteredLibrary {...defaultProps} notes={mockNotes} />);

      expect(screen.getByTestId('time-ribbon')).toBeInTheDocument();
      expect(screen.getByTestId('ribbon-pinned')).toBeInTheDocument();
      expect(screen.getByTestId('ribbon-thisWeek')).toBeInTheDocument();
    });

    it('calls onNoteClick when note is clicked', async () => {
      const user = userEvent.setup({ delay: null });
      const onNoteClick = vi.fn();
      render(
        <ChapteredLibrary {...defaultProps} notes={mockNotes} onNoteClick={onNoteClick} />
      );

      await user.click(screen.getByText('Click note-1'));

      expect(onNoteClick).toHaveBeenCalledWith('note-1');
    });

    it('calls onNoteDelete when note delete is clicked', async () => {
      const user = userEvent.setup({ delay: null });
      const onNoteDelete = vi.fn();
      render(
        <ChapteredLibrary {...defaultProps} notes={mockNotes} onNoteDelete={onNoteDelete} />
      );

      await user.click(screen.getByText('Delete note-2'));

      expect(onNoteDelete).toHaveBeenCalledWith('note-2');
    });

    it('calls onTogglePin when note pin is clicked', async () => {
      const user = userEvent.setup({ delay: null });
      const onTogglePin = vi.fn();
      render(
        <ChapteredLibrary {...defaultProps} notes={mockNotes} onTogglePin={onTogglePin} />
      );

      await user.click(screen.getByText('Pin note-3'));

      expect(onTogglePin).toHaveBeenCalledWith('note-3', true);
    });

    it('scrolls to chapter when nav is clicked', async () => {
      const user = userEvent.setup({ delay: null });
      const scrollIntoViewMock = vi.fn();

      render(<ChapteredLibrary {...defaultProps} notes={mockNotes} />);

      // Mock scrollIntoView on the chapter element
      const chapterElement = screen.getByTestId('chapter-thisWeek');
      chapterElement.scrollIntoView = scrollIntoViewMock;

      await user.click(screen.getByTestId('nav-thisWeek'));

      expect(scrollIntoViewMock).toHaveBeenCalledWith({
        behavior: 'smooth',
        block: 'start',
      });
    });

    it('scrolls to chapter when time ribbon is clicked', async () => {
      const user = userEvent.setup({ delay: null });
      const scrollIntoViewMock = vi.fn();

      render(<ChapteredLibrary {...defaultProps} notes={mockNotes} />);

      // Mock scrollIntoView on the chapter element
      const chapterElement = screen.getByTestId('chapter-pinned');
      chapterElement.scrollIntoView = scrollIntoViewMock;

      await user.click(screen.getByTestId('ribbon-pinned'));

      expect(scrollIntoViewMock).toHaveBeenCalledWith({
        behavior: 'smooth',
        block: 'start',
      });
    });

    it('uses a single IntersectionObserver for all chapters', () => {
      const observerSpy = vi.spyOn(window, 'IntersectionObserver');
      render(<ChapteredLibrary {...defaultProps} notes={mockNotes} />);

      expect(observerSpy).toHaveBeenCalledTimes(1);

      // Verify observe was called for each chapter
      // We need to access the mock instance returned by the constructor
      const observerInstance = observerSpy.mock.results[0].value;

      // There are 2 chapters in mockChapters (pinned and thisWeek)
      expect(observerInstance.observe).toHaveBeenCalledTimes(2);
    });
  });

  describe('chapter grouping', () => {
    it('calls groupNotesByChapter with notes as provided', () => {
      const olderNote = createMockNote({
        id: 'old',
        updatedAt: new Date('2024-01-01'),
      });
      const newerNote = createMockNote({
        id: 'new',
        updatedAt: new Date('2024-12-01'),
      });

      vi.mocked(temporalGrouping.groupNotesByChapter).mockReturnValue([]);

      // Pass notes sorted (as App.tsx would provide them)
      render(
        <ChapteredLibrary {...defaultProps} notes={[newerNote, olderNote]} />
      );

      expect(temporalGrouping.groupNotesByChapter).toHaveBeenCalled();
      const callArg = vi.mocked(temporalGrouping.groupNotesByChapter).mock.calls[0][0];
      expect(callArg[0].id).toBe('new');
      expect(callArg[1].id).toBe('old');
    });

    it('passes the reader’s arrangement to the grouping', () => {
      render(
        <ChapteredLibrary
          {...defaultProps}
          notes={[createMockNote({ id: '1' })]}
          arrangement={{ basis: 'created', sort: 'title' }}
        />
      );

      expect(temporalGrouping.groupNotesByChapter).toHaveBeenCalledWith(
        expect.anything(),
        { basis: 'created', sort: 'title' }
      );
    });

    it('groups by last edited when no arrangement is given', () => {
      render(<ChapteredLibrary {...defaultProps} notes={[createMockNote({ id: '1' })]} />);

      expect(temporalGrouping.groupNotesByChapter).toHaveBeenCalledWith(
        expect.anything(),
        { basis: 'updated', sort: 'updated' }
      );
    });

    it('keeps search results in the relevance order supplied by the index', () => {
      const titleMatch = createMockNote({ id: 'title-match', title: 'Harvest' });
      const contentMatch = createMockNote({ id: 'content-match', content: '<p>Harvest</p>' });

      render(
        <ChapteredLibrary
          {...defaultProps}
          notes={[titleMatch, contentMatch]}
          isSearching
          isRankedSearch
          searchQuery="harvest"
          arrangement={{ basis: 'updated', sort: 'title' }}
        />
      );

      expect(temporalGrouping.groupNotesByChapter).not.toHaveBeenCalled();
      const resultSection = screen.getByTestId('chapter-search');
      expect([...resultSection.querySelectorAll('[data-testid^="note-"]')]
        .map((element) => element.getAttribute('data-testid')))
        .toEqual(['note-title-match', 'note-content-match']);
    });

    it('keeps operator-only results in the existing chapter arrangement', () => {
      const filteredNote = createMockNote({ id: 'pinned-filter', pinned: true });
      vi.mocked(temporalGrouping.groupNotesByChapter).mockReturnValue([
        { key: 'pinned', label: 'Pinned', notes: [filteredNote], isPinned: true },
      ]);

      render(
        <ChapteredLibrary
          {...defaultProps}
          notes={[filteredNote]}
          isSearching
          searchQuery="is:pinned"
        />
      );

      expect(temporalGrouping.groupNotesByChapter).toHaveBeenCalled();
      expect(screen.getByTestId('chapter-pinned')).toBeInTheDocument();
      expect(screen.queryByTestId('chapter-search')).not.toBeInTheDocument();
    });
  });

  describe('arrange controls', () => {
    const notes = [createMockNote({ id: '1' })];

    const arrangeProps = {
      arrangement: { basis: 'updated' as const, sort: 'updated' as const },
      onBasisChange: vi.fn(),
      onSortChange: vi.fn(),
    };

    beforeEach(() => {
      vi.mocked(temporalGrouping.groupNotesByChapter).mockReturnValue([
        { key: 'thisWeek', label: 'This week', notes },
      ]);
    });

    it('offers the basis and order choices', () => {
      render(<ChapteredLibrary {...defaultProps} notes={notes} {...arrangeProps} />);

      expect(screen.getByRole('group', { name: 'Group chapters by' })).toBeInTheDocument();
      expect(screen.getByRole('group', { name: 'Order notes by' })).toBeInTheDocument();
    });

    it('marks the current choice as pressed', () => {
      render(
        <ChapteredLibrary
          {...defaultProps}
          notes={notes}
          {...arrangeProps}
          arrangement={{ basis: 'created', sort: 'title' }}
        />
      );

      // Both groups offer "Edited"; the spoken name has to say which one is meant.
      expect(
        screen.getByRole('button', { name: 'Group chapters by written', pressed: true })
      ).toBeInTheDocument();
      expect(
        screen.getByRole('button', { name: 'Group chapters by edited', pressed: false })
      ).toBeInTheDocument();
      expect(
        screen.getByRole('button', { name: 'Order notes by title', pressed: true })
      ).toBeInTheDocument();
    });

    it('reports a basis choice without touching the order', async () => {
      const onBasisChange = vi.fn();
      const onSortChange = vi.fn();
      const user = userEvent.setup();
      render(
        <ChapteredLibrary
          {...defaultProps}
          notes={notes}
          {...arrangeProps}
          onBasisChange={onBasisChange}
          onSortChange={onSortChange}
        />
      );

      await user.click(screen.getByRole('button', { name: 'Group chapters by written' }));

      expect(onBasisChange).toHaveBeenCalledWith('created');
      expect(onSortChange).not.toHaveBeenCalled();
    });

    it('reports an order choice without touching the basis', async () => {
      const onBasisChange = vi.fn();
      const onSortChange = vi.fn();
      const user = userEvent.setup();
      render(
        <ChapteredLibrary
          {...defaultProps}
          notes={notes}
          {...arrangeProps}
          onBasisChange={onBasisChange}
          onSortChange={onSortChange}
        />
      );

      await user.click(screen.getByRole('button', { name: 'Order notes by title' }));

      expect(onSortChange).toHaveBeenCalledWith('title');
      expect(onBasisChange).not.toHaveBeenCalled();
    });

    it('leaves out the chapter and order choices on a ranked search, which uses neither', () => {
      const notes = [createMockNote({ id: '1', title: 'Kettle' })];
      const { rerender } = render(
        <ChapteredLibrary {...defaultProps} notes={notes} isSearching isRankedSearch searchQuery="k" {...arrangeProps} view="cards" onViewChange={vi.fn()} />
      );

      expect(screen.queryByRole('group', { name: 'Group chapters by' })).not.toBeInTheDocument();
      expect(screen.queryByRole('group', { name: 'Order notes by' })).not.toBeInTheDocument();
      expect(screen.getByRole('group', { name: 'Show notes as' })).toBeInTheDocument();

      // Clearing the search brings them back.
      vi.mocked(temporalGrouping.groupNotesByChapter).mockReturnValue([
        { key: 'thisWeek', label: 'This Week', notes, isPinned: false },
      ]);
      rerender(<ChapteredLibrary {...defaultProps} notes={notes} {...arrangeProps} view="cards" onViewChange={vi.fn()} />);
      expect(screen.getByRole('group', { name: 'Order notes by' })).toBeInTheDocument();
    });

    it('stays out of the way when the reader cannot change the arrangement', () => {
      render(<ChapteredLibrary {...defaultProps} notes={notes} />);

      expect(screen.queryByRole('group', { name: 'Group chapters by' })).not.toBeInTheDocument();
    });

    it('does not offer arranging an empty library', () => {
      vi.mocked(temporalGrouping.groupNotesByChapter).mockReturnValue([]);

      render(<ChapteredLibrary {...defaultProps} notes={[]} {...arrangeProps} />);

      expect(screen.queryByRole('group', { name: 'Group chapters by' })).not.toBeInTheDocument();
      expect(screen.getByText('Your notes await')).toBeInTheDocument();
    });

    it('does not offer arranging a search that found nothing', () => {
      vi.mocked(temporalGrouping.groupNotesByChapter).mockReturnValue([]);

      render(<ChapteredLibrary {...defaultProps} notes={[]} isSearching {...arrangeProps} />);

      expect(screen.queryByRole('group', { name: 'Group chapters by' })).not.toBeInTheDocument();
    });

    it('does not offer arranging a library that has not loaded yet', () => {
      vi.mocked(temporalGrouping.groupNotesByChapter).mockReturnValue([]);

      render(<ChapteredLibrary {...defaultProps} notes={[]} isLoading {...arrangeProps} />);

      expect(screen.queryByRole('group', { name: 'Group chapters by' })).not.toBeInTheDocument();
    });

    it('still offers arranging while a search is showing matches', () => {
      render(
        <ChapteredLibrary {...defaultProps} notes={notes} isSearching searchQuery="k" {...arrangeProps} />
      );

      expect(screen.getByRole('group', { name: 'Group chapters by' })).toBeInTheDocument();
    });
  });

  describe('view choice (cards or list)', () => {
    const notes = [createMockNote({ id: '1' }), createMockNote({ id: '2' })];
    const chapters = [{ key: 'thisWeek' as const, label: 'This week', notes }];

    beforeEach(() => {
      vi.mocked(temporalGrouping.groupNotesByChapter).mockReturnValue(chapters);
    });

    const viewOf = () => screen.getByTestId('chapter-thisWeek').getAttribute('data-view');

    it('shows cards when no view is given', () => {
      render(<ChapteredLibrary {...defaultProps} notes={notes} />);
      expect(viewOf()).toBe('cards');
    });

    it('offers only the View group when the arrangement handlers are absent', () => {
      render(<ChapteredLibrary {...defaultProps} notes={notes} view="cards" onViewChange={vi.fn()} />);

      expect(screen.getByRole('group', { name: 'Show notes as' })).toBeInTheDocument();
      expect(screen.queryByRole('group', { name: 'Group chapters by' })).not.toBeInTheDocument();
      expect(screen.queryByRole('group', { name: 'Order notes by' })).not.toBeInTheDocument();
    });

    it('does not offer the View group without a handler', () => {
      render(
        <ChapteredLibrary
          {...defaultProps}
          notes={notes}
          arrangement={{ basis: 'updated', sort: 'updated' }}
          onBasisChange={vi.fn()}
          onSortChange={vi.fn()}
        />
      );
      expect(screen.queryByRole('group', { name: 'Show notes as' })).not.toBeInTheDocument();
    });

    it.each([
      ['an empty library', { notes: [] }],
      ['a search that found nothing', { notes: [], isSearching: true, searchQuery: 'zzz' }],
      ['a library still loading', { notes: [], isLoading: true }],
    ])('is absent on %s', (_name, props) => {
      vi.mocked(temporalGrouping.groupNotesByChapter).mockReturnValue([]);
      render(<ChapteredLibrary {...defaultProps} {...props} view="list" onViewChange={vi.fn()} />);
      expect(screen.queryByRole('group', { name: 'Show notes as' })).not.toBeInTheDocument();
    });

    it('reports the choice and passes the view to every chapter', async () => {
      const onViewChange = vi.fn();
      const user = userEvent.setup();
      const { rerender } = render(
        <ChapteredLibrary {...defaultProps} notes={notes} view="cards" onViewChange={onViewChange} />
      );

      await user.click(screen.getByRole('button', { name: 'Show notes as list' }));
      expect(onViewChange).toHaveBeenCalledWith('list');

      rerender(<ChapteredLibrary {...defaultProps} notes={notes} view="list" onViewChange={onViewChange} />);
      expect(viewOf()).toBe('list');
      expect(screen.getByRole('button', { name: 'Show notes as list', pressed: true })).toBeInTheDocument();
    });

    it('does not change chapter grouping when the view changes', () => {
      const { rerender } = render(
        <ChapteredLibrary {...defaultProps} notes={notes} view="cards" onViewChange={vi.fn()} />
      );
      const callsBefore = vi.mocked(temporalGrouping.groupNotesByChapter).mock.calls.length;

      rerender(<ChapteredLibrary {...defaultProps} notes={notes} view="list" onViewChange={vi.fn()} />);

      // Same notes, same arrangement: the chapters are not even recomputed.
      expect(vi.mocked(temporalGrouping.groupNotesByChapter).mock.calls.length).toBe(callsBefore);
      expect(screen.getByTestId('thisWeek-count')).toHaveTextContent('2 notes');
    });

    it('does not replay the entrance animation when the view changes on first load', () => {
      const { rerender } = render(
        <ChapteredLibrary {...defaultProps} notes={notes} view="cards" onViewChange={vi.fn()} />
      );
      expect(screen.getByTestId('chapter-thisWeek')).toHaveAttribute('data-animate-entrance', 'true');

      rerender(<ChapteredLibrary {...defaultProps} notes={notes} view="list" onViewChange={vi.fn()} />);
      expect(screen.getByTestId('chapter-thisWeek')).toHaveAttribute('data-animate-entrance', 'false');
    });

    it('keeps search results in one section when the view changes', () => {
      const props = {
        ...defaultProps,
        notes,
        isSearching: true,
        isRankedSearch: true,
        searchQuery: 'test',
        onViewChange: vi.fn(),
      };
      const { rerender } = render(<ChapteredLibrary {...props} view="cards" />);
      rerender(<ChapteredLibrary {...props} view="list" />);

      const section = screen.getByTestId('chapter-search');
      expect(section).toHaveAttribute('data-view', 'list');
      expect(screen.getByTestId('search-count')).toHaveTextContent('2 notes');
    });
  });

  describe('open and closed chapters', () => {
    const notes = Array.from({ length: 25 }, (_, i) => createMockNote({ id: `n-${i}` }));
    const chapters: temporalGrouping.ChapterGroup[] = [
      { key: 'thisWeek', label: 'This week', notes: notes.slice(0, 5) },
      { key: '2024-03', label: 'March', notes: notes.slice(5, 15) },
      { key: '2023', label: '2023', notes: notes.slice(15) },
    ];
    const isOpen = (key: string) => screen.getByTestId(`chapter-${key}`).getAttribute('data-expanded');

    beforeEach(() => {
      vi.mocked(temporalGrouping.groupNotesByChapter).mockReturnValue(chapters);
      Element.prototype.scrollIntoView = vi.fn();
    });

    it('starts months and years closed, and remembers what the reader opened after a note', async () => {
      const { unmount } = render(<ChapteredLibrary {...defaultProps} notes={notes} />);
      expect(['thisWeek', '2024-03', '2023'].map(isOpen)).toEqual(['true', 'false', 'false']);

      await userEvent.click(screen.getByText('Fold March'));
      expect(isOpen('2024-03')).toBe('true');

      // Opening a note unmounts the library.
      unmount();
      render(<ChapteredLibrary {...defaultProps} notes={notes} />);
      expect(['thisWeek', '2024-03', '2023'].map(isOpen)).toEqual(['true', 'true', 'false']);
    });

    it('keeps the reader’s choice when the note count crosses the small-library limit', async () => {
      const { rerender } = render(<ChapteredLibrary {...defaultProps} notes={notes.slice(0, 19)} />);
      expect(isOpen('2023')).toBe('true');
      await userEvent.click(screen.getByText('Fold March'));

      rerender(<ChapteredLibrary {...defaultProps} notes={notes} />);
      expect(['2024-03', '2023'].map(isOpen)).toEqual(['false', 'false']);
      rerender(<ChapteredLibrary {...defaultProps} notes={notes.slice(0, 19)} />);
      expect(['2024-03', '2023'].map(isOpen)).toEqual(['false', 'true']);
    });

    it('opens a closed month when the reader jumps to it', async () => {
      render(<ChapteredLibrary {...defaultProps} notes={notes} />);
      await userEvent.click(screen.getByTestId('nav-2023'));
      expect(['2024-03', '2023'].map(isOpen)).toEqual(['false', 'true']);
    });
  });

  describe('empty-state announcements', () => {
    const someNotes = [createMockNote({ id: 'a' }), createMockNote({ id: 'b' })];
    const announcer = () => screen.getByTestId('library-announcer');

    it('is a polite live region that says nothing on first load, even when the library is empty', () => {
      const { rerender } = render(<ChapteredLibrary {...defaultProps} isLoading />);
      expect(announcer()).toHaveAttribute('aria-live', 'polite');
      rerender(<ChapteredLibrary {...defaultProps} />);
      expect(screen.getByText('Your notes await')).toBeInTheDocument();
      expect(announcer()).toBeEmptyDOMElement();
    });

    it('says nothing when the first state is already an empty search', () => {
      render(<ChapteredLibrary {...defaultProps} isSearching searchQuery="nothing" />);
      expect(announcer()).toBeEmptyDOMElement();
    });

    it('announces a search that empties the list, and clears when results return', () => {
      const { rerender } = render(<ChapteredLibrary {...defaultProps} notes={someNotes} />);
      const region = announcer();
      rerender(<ChapteredLibrary {...defaultProps} notes={[]} isSearching searchQuery="zzz" />);
      // The same node stays mounted, so screen readers hear the change.
      expect(announcer()).toBe(region);
      expect(region).toHaveTextContent('No matching notes.');

      rerender(<ChapteredLibrary {...defaultProps} notes={someNotes} isSearching searchQuery="a" />);
      expect(announcer()).toBe(region);
      expect(region).toBeEmptyDOMElement();
    });

    it('does not announce a search that still has results', () => {
      const { rerender } = render(<ChapteredLibrary {...defaultProps} notes={someNotes} />);
      rerender(<ChapteredLibrary {...defaultProps} notes={someNotes.slice(0, 1)} isSearching searchQuery="a" />);
      expect(announcer()).toBeEmptyDOMElement();
    });

    it('announces the library becoming empty after the last note goes', () => {
      const { rerender } = render(<ChapteredLibrary {...defaultProps} notes={someNotes} />);
      rerender(<ChapteredLibrary {...defaultProps} notes={[]} />);
      expect(announcer()).toHaveTextContent('Your notes await.');
    });
  });

  describe('search count announcements', () => {
    const notesOf = (count: number) => Array.from({ length: count }, (_, i) => createMockNote({ id: `n${i}` }));
    const announcer = () => screen.getByTestId('library-announcer');
    const settle = () => act(() => { vi.advanceTimersByTime(500); });

    beforeEach(() => { vi.useFakeTimers(); });
    afterEach(() => { vi.useRealTimers(); });

    it('announces the count once after quick typing settles', () => {
      const { rerender } = render(<ChapteredLibrary {...defaultProps} notes={notesOf(5)} />);
      rerender(<ChapteredLibrary {...defaultProps} notes={notesOf(4)} isSearching searchQuery="w" />);
      act(() => { vi.advanceTimersByTime(200); });
      rerender(<ChapteredLibrary {...defaultProps} notes={notesOf(3)} isSearching searchQuery="wo" />);
      act(() => { vi.advanceTimersByTime(200); });
      rerender(<ChapteredLibrary {...defaultProps} notes={notesOf(3)} isSearching searchQuery="wor" />);
      act(() => { vi.advanceTimersByTime(499); });
      expect(announcer()).toBeEmptyDOMElement();
      act(() => { vi.advanceTimersByTime(1); });
      expect(announcer()).toHaveTextContent('3 notes match');
      expect(announcer().querySelectorAll('span')).toHaveLength(1);
    });

    it('uses the singular for one match', () => {
      const { rerender } = render(<ChapteredLibrary {...defaultProps} notes={notesOf(5)} />);
      rerender(<ChapteredLibrary {...defaultProps} notes={notesOf(1)} isSearching searchQuery="rare" />);
      settle();
      expect(announcer()).toHaveTextContent('1 note matches');
    });

    it('announces nothing when the search is cleared, even mid-wait', () => {
      const { rerender } = render(<ChapteredLibrary {...defaultProps} notes={notesOf(5)} />);
      rerender(<ChapteredLibrary {...defaultProps} notes={notesOf(2)} isSearching searchQuery="a" />);
      act(() => { vi.advanceTimersByTime(300); });
      rerender(<ChapteredLibrary {...defaultProps} notes={notesOf(5)} />);
      settle();
      expect(announcer()).toBeEmptyDOMElement();
    });

    it('announces the same count again for a new query, as a fresh node', () => {
      const { rerender } = render(<ChapteredLibrary {...defaultProps} notes={notesOf(5)} />);
      rerender(<ChapteredLibrary {...defaultProps} notes={notesOf(2)} isSearching searchQuery="cat" />);
      settle();
      const first = announcer().firstElementChild;
      expect(first).toHaveTextContent('2 notes match');
      rerender(<ChapteredLibrary {...defaultProps} notes={notesOf(2)} isSearching searchQuery="dog" />);
      settle();
      expect(announcer()).toHaveTextContent('2 notes match');
      expect(announcer().firstElementChild).not.toBe(first);
    });

    it('does not announce again when nothing changed', () => {
      const { rerender } = render(<ChapteredLibrary {...defaultProps} notes={notesOf(5)} />);
      rerender(<ChapteredLibrary {...defaultProps} notes={notesOf(2)} isSearching searchQuery="cat" />);
      settle();
      const first = announcer().firstElementChild;
      rerender(<ChapteredLibrary {...defaultProps} notes={notesOf(2)} isSearching searchQuery="cat " />);
      settle();
      expect(announcer().firstElementChild).toBe(first);
    });

    it('does not announce on first load or on a remount with the search still active', () => {
      const { unmount } = render(<ChapteredLibrary {...defaultProps} notes={notesOf(3)} isSearching searchQuery="cat" />);
      settle();
      expect(announcer()).toBeEmptyDOMElement();
      unmount();
      render(<ChapteredLibrary {...defaultProps} notes={notesOf(3)} isSearching searchQuery="cat" />);
      settle();
      expect(announcer()).toBeEmptyDOMElement();
    });

    it('still announces an empty search at once, and a count when results return', () => {
      const { rerender } = render(<ChapteredLibrary {...defaultProps} notes={notesOf(5)} />);
      rerender(<ChapteredLibrary {...defaultProps} notes={[]} isSearching searchQuery="zzz" />);
      expect(announcer()).toHaveTextContent('No matching notes.');
      settle();
      expect(announcer()).toHaveTextContent('No matching notes.');
      rerender(<ChapteredLibrary {...defaultProps} notes={notesOf(4)} isSearching searchQuery="z" />);
      expect(announcer()).toBeEmptyDOMElement();
      settle();
      expect(announcer()).toHaveTextContent('4 notes match');
    });
  });

  describe('responsive compact mode (C19)', () => {
    it('tracks compact mode via matchMedia change events without a window resize listener', () => {
      const originalMatchMedia = window.matchMedia;
      const listeners = new Set<(event: MediaQueryListEvent) => void>();
      let matches = false;

      const compactMql = {
        get matches() { return matches; },
        media: '(max-width: 699px)',
        onchange: null,
        addEventListener: vi.fn((_type: string, cb: (event: MediaQueryListEvent) => void) => {
          listeners.add(cb);
        }),
        removeEventListener: vi.fn((_type: string, cb: (event: MediaQueryListEvent) => void) => {
          listeners.delete(cb);
        }),
        addListener: vi.fn(),
        removeListener: vi.fn(),
        dispatchEvent: vi.fn(),
      };

      window.matchMedia = vi.fn((query: string) => {
        if (query === '(max-width: 699px)') return compactMql as unknown as MediaQueryList;
        return {
          matches: false,
          media: query,
          onchange: null,
          addEventListener: vi.fn(),
          removeEventListener: vi.fn(),
          addListener: vi.fn(),
          removeListener: vi.fn(),
          dispatchEvent: vi.fn(),
        } as unknown as MediaQueryList;
      });

      const addListenerSpy = vi.spyOn(window, 'addEventListener');
      const note = createMockNote({ id: 'n-compact' });
      vi.mocked(temporalGrouping.groupNotesByChapter).mockReturnValue([
        { key: 'thisWeek', label: 'This week', notes: [note] },
      ]);

      try {
        const { unmount } = render(<ChapteredLibrary {...defaultProps} notes={[note]} />);
        expect(addListenerSpy.mock.calls.some(([type]) => type === 'resize')).toBe(false);
        expect(screen.getByTestId('chapter-thisWeek')).toHaveAttribute('data-compact', 'false');

        matches = true;
        act(() => {
          listeners.forEach((cb) => cb({ matches: true, media: '(max-width: 699px)' } as MediaQueryListEvent));
        });
        expect(screen.getByTestId('chapter-thisWeek')).toHaveAttribute('data-compact', 'true');

        unmount();
        expect(compactMql.removeEventListener).toHaveBeenCalledTimes(1);
      } finally {
        window.matchMedia = originalMatchMedia;
      }
    });
  });

  describe('entrance stagger lifecycle (C9)', () => {
    it('staggers on first library load, skips on remount (back-navigation), and skips on search', () => {
      const note = createMockNote({ id: 'n-stagger' });
      vi.mocked(temporalGrouping.groupNotesByChapter).mockReturnValue([
        { key: 'thisWeek', label: 'This week', notes: [note] },
      ]);

      // First library load: stagger enabled.
      const firstMount = render(<ChapteredLibrary {...defaultProps} notes={[note]} />);
      expect(screen.getByTestId('chapter-thisWeek')).toHaveAttribute('data-animate-entrance', 'true');

      // Entering search disables stagger, and clearing search does not re-stagger.
      firstMount.rerender(
        <ChapteredLibrary {...defaultProps} notes={[note]} isSearching searchQuery="n" />
      );
      expect(screen.getByTestId('chapter-thisWeek')).toHaveAttribute('data-animate-entrance', 'false');

      firstMount.rerender(<ChapteredLibrary {...defaultProps} notes={[note]} />);
      expect(screen.getByTestId('chapter-thisWeek')).toHaveAttribute('data-animate-entrance', 'false');
      firstMount.unmount();

      // Returning from a note remounts ChapteredLibrary: stagger stays skipped.
      render(<ChapteredLibrary {...defaultProps} notes={[note]} />);
      expect(screen.getByTestId('chapter-thisWeek')).toHaveAttribute('data-animate-entrance', 'false');
    });
  });

  // Note: IntersectionObserver behavior is tested implicitly via the global mock in test/setup.ts
  // The nav click tests verify scroll-to-chapter behavior which relies on the observer updating currentChapter
});
