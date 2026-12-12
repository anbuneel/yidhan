import { render, screen } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { describe, expect, it, vi } from 'vitest';
import { LibraryArrangeBar } from './LibraryArrangeBar';

function renderBar() {
  const onBasisChange = vi.fn();
  const onSortChange = vi.fn();
  render(
    <LibraryArrangeBar
      arrangement={{ basis: 'updated', sort: 'title' }}
      onBasisChange={onBasisChange}
      onSortChange={onSortChange}
    />
  );
  return { onBasisChange, onSortChange };
}

describe('LibraryArrangeBar', () => {
  it('underlines the active option in plain text, with no chip fill, border or pill', () => {
    renderBar();
    const active = screen.getByRole('button', { name: 'Order notes by title' });
    expect(active).toHaveAttribute('aria-pressed', 'true');
    expect(active).toHaveStyle({ textDecorationLine: 'underline', color: 'var(--color-accent-text)' });
    expect(active.style.background).toBe('');
    expect(active.style.border).toBe('');
    expect(active.style.borderRadius).toBe('');
    expect(active.className).not.toMatch(/rounded-(full|lg)/);
  });

  it('does not underline the inactive options', () => {
    renderBar();
    for (const name of ['Order notes by edited', 'Order notes by written', 'Group chapters by written']) {
      const option = screen.getByRole('button', { name });
      expect(option).toHaveAttribute('aria-pressed', 'false');
      expect(option).toHaveStyle({ textDecorationLine: 'none' });
    }
  });

  it('still changes the arrangement', async () => {
    const user = userEvent.setup({ delay: null });
    const { onBasisChange, onSortChange } = renderBar();
    await user.click(screen.getByRole('button', { name: 'Group chapters by written' }));
    expect(onBasisChange).toHaveBeenCalledWith('created');
    expect(onSortChange).not.toHaveBeenCalled();
  });
});

describe('LibraryArrangeBar view group', () => {
  const arrangement = { basis: 'updated' as const, sort: 'updated' as const };

  it('offers cards and list as plain text, with the active one underlined', async () => {
    const user = userEvent.setup({ delay: null });
    const onViewChange = vi.fn();
    render(<LibraryArrangeBar arrangement={arrangement} view="cards" onViewChange={onViewChange} />);

    expect(screen.getByText('View')).toBeInTheDocument();
    const cards = screen.getByRole('button', { name: 'Show notes as cards' });
    const list = screen.getByRole('button', { name: 'Show notes as list' });
    expect(cards).toHaveAttribute('aria-pressed', 'true');
    expect(cards).toHaveStyle({ textDecorationLine: 'underline' });
    expect(list).toHaveAttribute('aria-pressed', 'false');
    expect(list).toHaveStyle({ textDecorationLine: 'none' });
    expect(list.textContent).toBe('List');

    await user.click(list);
    expect(onViewChange).toHaveBeenCalledWith('list');
  });

  it('shows only the groups whose handlers are supplied', () => {
    render(<LibraryArrangeBar arrangement={arrangement} view="list" onViewChange={vi.fn()} />);
    expect(screen.queryByRole('group', { name: 'Group chapters by' })).not.toBeInTheDocument();
    expect(screen.queryByRole('group', { name: 'Order notes by' })).not.toBeInTheDocument();
  });

  it('leaves the View group out without a handler', () => {
    render(
      <LibraryArrangeBar arrangement={arrangement} onBasisChange={vi.fn()} onSortChange={vi.fn()} />
    );
    expect(screen.queryByRole('group', { name: 'Show notes as' })).not.toBeInTheDocument();
  });
});
