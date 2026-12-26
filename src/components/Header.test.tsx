import { useState, type ReactNode } from 'react';
import { describe, it, expect, vi } from 'vitest';
import { fireEvent, render, screen, waitFor } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { Header } from './Header';

vi.mock('./HeaderShell', () => ({
  HeaderShell: ({
    center,
    rightActions,
  }: {
    center?: ReactNode;
    rightActions?: ReactNode;
  }) => (
    <div>
      <div data-testid="header-center">{center}</div>
      <div data-testid="header-right">{rightActions}</div>
    </div>
  ),
}));

vi.mock('./SyncIndicator', () => ({
  SyncIndicator: () => <div data-testid="sync-indicator" />,
}));

describe('Header', () => {
  const defaultProps = {
    theme: 'dark' as const,
    onThemeToggle: vi.fn(),
    onNewNote: vi.fn(),
    searchFocusToken: 0,
    searchQuery: '',
    onSearchChange: vi.fn(),
    onExportJSON: vi.fn(),
    onExportMarkdown: vi.fn(),
    onImportFile: vi.fn(),
    onSettingsClick: vi.fn(),
    onFadedNotesClick: vi.fn(),
    fadedNotesCount: 0,
  };

  // A Tailwind ring is a box-shadow, which this button's inline style overrides.
  it('gives New note the outline focus ring', () => {
    render(<Header {...defaultProps} />);
    const newNote = screen.getByRole('button', { name: 'New note' });
    expect(newNote).toHaveClass('focus-ring');
    expect(newNote.className).not.toMatch(/focus:ring/);
  });

  // user-event drops files the accept list does not name, as the file picker does.
  it('takes a .yidhan backup for import, and still not a file import cannot read', async () => {
    const onImportFile = vi.fn();
    render(<Header {...defaultProps} onImportFile={onImportFile} />);
    const picker = screen.getByLabelText('Import notes file');
    await userEvent.upload(picker, new File(['x'], 'photo.png', { type: 'image/png' }));
    expect(onImportFile).not.toHaveBeenCalled();
    const backup = new File(['{}'], 'yidhan-backup-2026-12-26-090000.yidhan');
    await userEvent.upload(picker, backup);
    expect(onImportFile).toHaveBeenCalledExactlyOnceWith(backup);
  });

  // Design critique K9.
  it('does not scale the search box on focus, and keeps the focus border', () => {
    render(<Header {...defaultProps} />);
    const input = screen.getByRole('textbox', { name: /search notes/i });
    fireEvent.focus(input);
    // The input, its pill and the box around the pill.
    let el: HTMLElement | null = input;
    for (let i = 0; i < 3 && el; i++, el = el.parentElement) {
      expect(el.style.transform).not.toContain('scale');
    }
    expect((input.parentElement as HTMLElement).style.border).toContain('var(--color-accent)');
  });

  it('shows the updated search shortcut hint', () => {
    render(<Header {...defaultProps} />);

    const expectedShortcut = navigator.platform.toUpperCase().includes('MAC') ? '\u2318K' : 'Ctrl+K';
    expect(screen.getByText(expectedShortcut)).toBeInTheDocument();
  });

  it('focuses search when the focus token changes', async () => {
    const { rerender } = render(<Header {...defaultProps} />);

    rerender(<Header {...defaultProps} searchFocusToken={101} />);

    await waitFor(() => {
      expect(screen.getByPlaceholderText('Search notes...')).toHaveFocus();
    });
  });

  it('does not replay an old focus request after remount', async () => {
    const user = userEvent.setup({ delay: null });

    function Harness() {
      const [searchFocusToken, setSearchFocusToken] = useState(0);
      const [showHeader, setShowHeader] = useState(true);

      return (
        <>
          <button type="button" onClick={() => setSearchFocusToken((prev) => prev + 1000)}>Request focus</button>
          <button type="button" onClick={() => setShowHeader((prev) => !prev)}>Toggle header</button>
          {showHeader ? <Header {...defaultProps} searchFocusToken={searchFocusToken} /> : null}
        </>
      );
    }

    render(<Harness />);

    await user.click(screen.getByRole('button', { name: 'Request focus' }));

    await waitFor(() => {
      expect(screen.getByPlaceholderText('Search notes...')).toHaveFocus();
    });

    await user.click(screen.getByRole('button', { name: 'Toggle header' }));
    await user.click(screen.getByRole('button', { name: 'Toggle header' }));

    expect(screen.getByPlaceholderText('Search notes...')).not.toHaveFocus();
  });

  it('clears and blurs search on Escape', async () => {
    const user = userEvent.setup({ delay: null });
    const onSearchChange = vi.fn();
    render(<Header {...defaultProps} searchQuery="hello" onSearchChange={onSearchChange} />);

    const input = screen.getByDisplayValue('hello');
    await user.click(input);
    await user.keyboard('{Escape}');

    expect(onSearchChange).toHaveBeenCalledWith('');
    expect(input).not.toHaveFocus();
  });
});
