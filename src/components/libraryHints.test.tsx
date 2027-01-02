/** The swipe hint in the real library, where it should go as well as where it should show. */
import { afterEach, beforeEach, expect, it, vi } from 'vitest';
import { render, screen } from '@testing-library/react';
import { ChapteredLibrary } from './ChapteredLibrary';
import { createMockNote } from '../test/factories';
import { resetSwipeHintForTests } from '../utils/swipeHint';

vi.mock('../hooks/useMobileDetect', () => ({ useMobileDetect: () => true, useTouchCapable: () => false }));

const HINT = 'Swipe right to pin a note.';
const note = (pinned = false) => createMockNote({ id: 'n1', pinned });
const library = (pinned = false, extra = {}) => (
  <ChapteredLibrary notes={[note(pinned)]} onNoteClick={vi.fn()} onNoteDelete={vi.fn()} onTogglePin={vi.fn()} {...extra} />
);

beforeEach(() => { localStorage.clear(); resetSwipeHintForTests(); });
afterEach(() => vi.restoreAllMocks());

it('goes away after three visits', () => {
  for (let visit = 1; visit <= 3; visit += 1) {
    const { unmount } = render(library());
    expect(screen.getByText(HINT), `visit ${visit}`).toBeInTheDocument();
    unmount();
    resetSwipeHintForTests();
  }
  render(library());
  expect(screen.queryByText(HINT)).not.toBeInTheDocument();
});

it('goes as soon as a note is pinned, and unpinning does not bring it back', () => {
  const { rerender } = render(library());
  expect(screen.getByText(HINT)).toBeInTheDocument();
  rerender(library(true));
  expect(screen.queryByText(HINT)).not.toBeInTheDocument();
  rerender(library());
  expect(screen.queryByText(HINT)).not.toBeInTheDocument();
});

it('does not show, or use up a visit, during a search or in the list view', () => {
  const { rerender } = render(library(false, { isSearching: true, isRankedSearch: true, searchQuery: 'n' }));
  expect(screen.queryByText(HINT)).not.toBeInTheDocument();
  rerender(library(false, { view: 'list' }));
  expect(screen.queryByText(HINT)).not.toBeInTheDocument();
  expect(localStorage.getItem('yidhan:swipe-hint')).toBeNull();
});
