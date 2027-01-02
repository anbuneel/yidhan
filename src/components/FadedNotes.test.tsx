import { afterEach, describe, expect, it, vi } from 'vitest';
import { fireEvent, render, screen, within } from '@testing-library/react';
import { createMockNote } from '../test/factories';
import * as sanitize from '../utils/sanitize';
import { FadedNoteCard } from './FadedNoteCard';
import { getDeletionCountdown } from '../utils/deletionCopy';
import { FadedNotesView } from './FadedNotesView';

afterEach(() => {
  vi.restoreAllMocks();
});

const DAY = 24 * 60 * 60 * 1000;

describe('Faded notes wording (design critique G1, G2, G4)', () => {
  it('counts down in days', () => {
    expect(getDeletionCountdown(30)).toBe('Deleted in 30 days');
    expect(getDeletionCountdown(2)).toBe('Deleted in 2 days');
    expect(getDeletionCountdown(1)).toBe('Deleted tomorrow');
    expect(getDeletionCountdown(0)).toBe('Deleted today');
  });

  it('shows the day count on the card', () => {
    const note = createMockNote({ deletedAt: new Date(Date.now() - 10 * DAY) });
    render(<FadedNoteCard note={note} onRestore={vi.fn()} onPermanentDelete={vi.fn()} />);
    expect(screen.getByText('Deleted in 20 days')).toBeInTheDocument();
    expect(screen.queryByText(/remaining|Resting|Fading|Nearly gone|Just arrived/)).toBeNull();
  });

  it('says "today" and "tomorrow" by calendar day', () => {
    vi.useFakeTimers();
    try {
      // 23:00 local; the note's 30 days end at 03:00 tomorrow.
      vi.setSystemTime(new Date(2026, 10, 26, 23, 0));
      const deletedAt = new Date(new Date(2026, 10, 27, 3, 0).getTime() - 30 * DAY);
      const { unmount } = render(
        <FadedNoteCard note={createMockNote({ deletedAt })} onRestore={vi.fn()} onPermanentDelete={vi.fn()} />
      );
      expect(screen.getByText('Deleted tomorrow')).toBeInTheDocument();
      unmount();

      // 01:00; the 30 days end at 22:00 today.
      vi.setSystemTime(new Date(2026, 10, 26, 1, 0));
      const today = new Date(new Date(2026, 10, 26, 22, 0).getTime() - 30 * DAY);
      render(<FadedNoteCard note={createMockNote({ deletedAt: today })} onRestore={vi.fn()} onPermanentDelete={vi.fn()} />);
      expect(screen.getByText('Deleted today')).toBeInTheDocument();
    } finally {
      vi.useRealTimers();
    }
  });

  it('asks plainly before deleting one note permanently', () => {
    const onPermanentDelete = vi.fn();
    const note = createMockNote({ id: 'n1', deletedAt: new Date() });
    render(<FadedNoteCard note={note} onRestore={vi.fn()} onPermanentDelete={onPermanentDelete} />);

    fireEvent.click(screen.getByRole('button', { name: 'Delete permanently' }));
    expect(screen.getByText('Delete permanently?')).toBeInTheDocument();
    expect(screen.getByText("This can't be undone.")).toBeInTheDocument();
    // The overlay still says which note.
    expect(screen.getAllByText(note.title).length).toBeGreaterThan(1);
    expect(screen.queryByText(/release|goodbye/i)).toBeNull();

    // The icon and the confirm button share the label; the confirm is the last.
    const buttons = screen.getAllByRole('button', { name: 'Delete permanently' });
    fireEvent.click(buttons[buttons.length - 1]);
    expect(onPermanentDelete).toHaveBeenCalledWith('n1');
  });

  it('cancels without deleting', () => {
    const onPermanentDelete = vi.fn();
    render(
      <FadedNoteCard
        note={createMockNote({ deletedAt: new Date() })}
        onRestore={vi.fn()}
        onPermanentDelete={onPermanentDelete}
      />
    );
    fireEvent.click(screen.getByRole('button', { name: 'Delete permanently' }));
    fireEvent.click(screen.getByRole('button', { name: 'Cancel' }));
    expect(onPermanentDelete).not.toHaveBeenCalled();
    expect(screen.queryByText('Delete permanently?')).toBeNull();
  });

  it('still restores, under the same name', () => {
    const onRestore = vi.fn();
    render(
      <FadedNoteCard note={createMockNote({ id: 'n2', deletedAt: new Date() })} onRestore={onRestore} onPermanentDelete={vi.fn()} />
    );
    fireEvent.click(screen.getByRole('button', { name: 'Restore note' }));
    expect(onRestore).toHaveBeenCalledWith('n2');
  });

  it('shows the delete icon on touch screens, where there is no hover', () => {
    render(
      <FadedNoteCard note={createMockNote({ deletedAt: new Date() })} onRestore={vi.fn()} onPermanentDelete={vi.fn()} />
    );
    const icon = screen.getByRole('button', { name: 'Delete permanently' });
    expect(icon.className).toMatch(/\[@media\(hover:none\)\]:opacity-100/);
    // Still hidden until hover on a mouse.
    expect(icon.className).toMatch(/(^|\s)opacity-0(\s|$)/);
  });

  it('shows Restore on touch screens too, and keeps it hover-only on a mouse', () => {
    render(
      <FadedNoteCard note={createMockNote({ deletedAt: new Date() })} onRestore={vi.fn()} onPermanentDelete={vi.fn()} />
    );
    const restore = screen.getByRole('button', { name: 'Restore note' });
    expect(restore.className).toMatch(/\[@media\(hover:none\)\]:opacity-100/);
    expect(restore.className).toMatch(/\[@media\(any-pointer:coarse\)\]:opacity-100/);
    // A mouse still sees it only on hover.
    expect(restore.className).toMatch(/(^|\s)opacity-0(\s|$)/);
  });

  it('asks plainly before deleting every faded note', () => {
    const onEmptyAll = vi.fn();
    render(
      <FadedNotesView
        notes={[createMockNote({ id: 'a', deletedAt: new Date() }), createMockNote({ id: 'b', deletedAt: new Date() })]}
        onBack={vi.fn()}
        onRestore={vi.fn()}
        onPermanentDelete={vi.fn()}
        onEmptyAll={onEmptyAll}
        theme="light"
        onThemeToggle={vi.fn()}
        onSettingsClick={vi.fn()}
      />
    );
    fireEvent.click(screen.getByRole('button', { name: 'Delete all' }));
    const dialog = screen.getByRole('dialog');
    expect(within(dialog).getByText('Delete all faded notes?')).toBeInTheDocument();
    expect(within(dialog).getByText("2 notes will be deleted. This can't be undone.")).toBeInTheDocument();
    fireEvent.click(within(dialog).getByRole('button', { name: 'Delete all' }));
    expect(onEmptyAll).toHaveBeenCalledOnce();
  });
});

describe('Faded note title is plain text (roadmap 174)', () => {
  it('shows < and & as typed, and markup as text, on the card and in the delete confirmation', () => {
    const title = '<img src=x onerror=alert(1)> a < b & c';
    const { container } = render(
      <FadedNoteCard note={createMockNote({ title, deletedAt: new Date() })} onRestore={vi.fn()} onPermanentDelete={vi.fn()} />
    );
    expect(screen.getByRole('heading', { name: title })).toBeInTheDocument();
    fireEvent.click(screen.getAllByRole('button', { name: /delete permanently/i })[0]);
    expect(screen.getAllByText(title).length).toBeGreaterThanOrEqual(2);
    expect(container.querySelector('img')).toBeNull();
  });
});

describe('FadedNoteCard memoization and preview truncation (C15)', () => {
  it('does not re-sanitize on unrelated re-renders or delete-confirm toggle when note.content is unchanged', () => {
    const sanitizeSpy = vi.spyOn(sanitize, 'sanitizeHtml');
    const note = createMockNote({
      id: 'memo-faded',
      title: 'Old note',
      content: '<p>Steady <strong>words</strong> inside a faded card.</p>',
      deletedAt: new Date(),
    });
    const onRestore = vi.fn();
    const onPermanentDelete = vi.fn();

    const { rerender } = render(
      <FadedNoteCard note={note} onRestore={onRestore} onPermanentDelete={onPermanentDelete} />
    );
    expect(sanitizeSpy).toHaveBeenCalledTimes(1);

    // Same props re-render (memo short-circuits)
    rerender(
      <FadedNoteCard note={note} onRestore={onRestore} onPermanentDelete={onPermanentDelete} />
    );
    expect(sanitizeSpy).toHaveBeenCalledTimes(1);

    // New callback props with same note.content (useMemo short-circuits)
    rerender(
      <FadedNoteCard
        note={{ ...note, title: 'Renamed old note' }}
        onRestore={vi.fn()}
        onPermanentDelete={vi.fn()}
      />
    );
    expect(sanitizeSpy).toHaveBeenCalledTimes(1);

    // Internal state toggle (delete confirmation overlay)
    fireEvent.click(screen.getByRole('button', { name: 'Delete permanently' }));
    fireEvent.click(screen.getByRole('button', { name: 'Cancel' }));
    expect(sanitizeSpy).toHaveBeenCalledTimes(1);

    // Changing note.content re-sanitizes and updates the preview
    rerender(
      <FadedNoteCard
        note={{ ...note, content: '<p>Updated faded body.</p>' }}
        onRestore={onRestore}
        onPermanentDelete={onPermanentDelete}
      />
    );
    expect(sanitizeSpy).toHaveBeenCalledTimes(2);
    expect(screen.getByText('Updated faded body.')).toBeInTheDocument();
  });

  it('truncates large HTML before sanitizing and still strips malicious markup', () => {
    const sanitizeSpy = vi.spyOn(sanitize, 'sanitizeHtml');
    const blocks = Array.from(
      { length: 40 },
      (_, i) => `<p>Paragraph ${i + 1}: steady writing across the page.</p>`
    );
    const content = `<p><script>window.__xss=1</script><img src="x" onerror="alert(1)" />Lead paragraph.</p>${blocks.join('')}`;
    const note = createMockNote({ id: 'huge-faded', content, deletedAt: new Date() });

    const { container } = render(
      <FadedNoteCard note={note} onRestore={vi.fn()} onPermanentDelete={vi.fn()} />
    );

    expect(sanitizeSpy).toHaveBeenCalledTimes(1);
    const passedToSanitize = sanitizeSpy.mock.calls[0][0];
    expect(passedToSanitize.length).toBeLessThan(content.length / 2);
    expect(passedToSanitize).not.toContain('Paragraph 40');

    const preview = container.querySelector('.note-card-preview');
    expect(preview).toHaveTextContent('Lead paragraph.');
    expect(preview).not.toHaveTextContent('Paragraph 40');
    expect(preview?.querySelector('script')).toBeNull();
    expect(preview?.querySelector('img')).toBeNull();
  });

  it('does not re-sanitize cards when FadedNotesView opens the Delete all modal or toggles theme', () => {
    const sanitizeSpy = vi.spyOn(sanitize, 'sanitizeHtml');
    const notes = [
      createMockNote({ id: 'f1', title: 'First', content: '<p>One</p>', deletedAt: new Date() }),
      createMockNote({ id: 'f2', title: 'Second', content: '<p>Two</p>', deletedAt: new Date() }),
    ];
    const onBack = vi.fn();
    const onRestore = vi.fn();
    const onPermanentDelete = vi.fn();
    const onEmptyAll = vi.fn();
    const onThemeToggle = vi.fn();
    const onSettingsClick = vi.fn();

    const { rerender } = render(
      <FadedNotesView
        notes={notes}
        onBack={onBack}
        onRestore={onRestore}
        onPermanentDelete={onPermanentDelete}
        onEmptyAll={onEmptyAll}
        theme="light"
        onThemeToggle={onThemeToggle}
        onSettingsClick={onSettingsClick}
      />
    );
    expect(sanitizeSpy).toHaveBeenCalledTimes(2);

    // Opening and closing the parent confirmation dialog should not re-sanitize cards
    fireEvent.click(screen.getByRole('button', { name: 'Delete all' }));
    expect(screen.getByRole('dialog')).toBeInTheDocument();
    fireEvent.click(within(screen.getByRole('dialog')).getByRole('button', { name: 'Cancel' }));
    expect(sanitizeSpy).toHaveBeenCalledTimes(2);

    // Toggling theme re-renders FadedNotesView without re-sanitizing cards
    rerender(
      <FadedNotesView
        notes={notes}
        onBack={onBack}
        onRestore={onRestore}
        onPermanentDelete={onPermanentDelete}
        onEmptyAll={onEmptyAll}
        theme="dark"
        onThemeToggle={onThemeToggle}
        onSettingsClick={onSettingsClick}
      />
    );
    expect(sanitizeSpy).toHaveBeenCalledTimes(2);
  });
});
