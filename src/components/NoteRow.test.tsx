import { fireEvent, render, screen, waitFor } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { readFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { describe, expect, it, vi } from 'vitest';
import { createMockNote, createMockTag } from '../test/factories';
import type { Note, NoteDeleteHandler } from '../types';
import { NoteRow } from './NoteRow';

function renderRow(note: Note, extra: Partial<Parameters<typeof NoteRow>[0]> = {}) {
  const props = {
    note,
    onClick: vi.fn(),
    onDelete: vi.fn<NoteDeleteHandler>(() => true),
    onTogglePin: vi.fn(),
    ...extra,
  };
  render(<NoteRow {...props} />);
  return props;
}

const rowOf = (name: string) => screen.getByRole('group', { name: `Note: ${name}` });

describe('NoteRow', () => {
  it('uses the card’s accessible names: the group and the open button', async () => {
    const user = userEvent.setup({ delay: null });
    const note = createMockNote({ id: 'n1', title: 'Grocery list' });
    const props = renderRow(note);

    const row = rowOf('Grocery list');
    expect(row).toHaveAttribute('data-library-card-id', 'n1');
    await user.click(screen.getByRole('button', { name: 'Open note: Grocery list' }));
    expect(props.onClick).toHaveBeenCalledWith('n1');
  });

  it('shows the title, a one-line preview, the tags and an upright date', () => {
    const note = createMockNote({
      title: 'Garden plan',
      content: '<p>Tomatoes along the fence.</p>',
      tags: [createMockTag({ name: 'Home' }), createMockTag({ name: 'Spring' })],
    });
    renderRow(note);
    const row = rowOf('Garden plan');

    expect(row.querySelector('h3')).toHaveTextContent('Garden plan');
    expect(row.querySelector('.note-row-preview')).toHaveTextContent('Tomatoes along the fence.');
    expect(row.querySelector('.note-row-preview')).toHaveClass('truncate');
    // One tag shows; the rest overflow as +N, as on a card.
    expect(row.querySelector('.note-row-tags')).toHaveTextContent('Home+1');
    expect(screen.getByLabelText('1 more tag')).toBeInTheDocument();
    // Dates are interface text, set upright (type plan, step 3).
    expect(row.querySelector('time')).not.toHaveClass('italic');
  });

  it('has no card background, shadow class or leaf corner', () => {
    renderRow(createMockNote({ title: 'Plain row' }));
    const row = rowOf('Plain row');
    expect(row).not.toHaveClass('note-card');
    expect(row.getAttribute('style') ?? '').not.toContain('--radius-card');
    expect(row.getAttribute('style') ?? '').not.toContain('background');
  });

  it('names an untitled note by its first line and previews from the second', () => {
    renderRow(createMockNote({ title: '', content: '<p>Call the plumber</p><p>About the sink</p>' }));
    expect(rowOf('Call the plumber')).toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Open note: Call the plumber' })).toBeInTheDocument();
    expect(rowOf('Call the plumber').querySelector('.note-row-preview')).toHaveTextContent('About the sink');
  });

  it('renders a title as text, never as markup', () => {
    renderRow(createMockNote({ title: '<img src=x onerror=alert(1)> & co' }));
    const title = document.querySelector('.note-row-title')!;
    expect(title.querySelector('img')).toBeNull();
    expect(title.textContent).toBe('<img src=x onerror=alert(1)> & co');
  });

  it('never renders markup from the preview', () => {
    renderRow(createMockNote({ title: 'Safe', content: '<p>Hi <img src=x onerror=alert(1)> there</p>' }));
    const preview = document.querySelector('.note-row-preview')!;
    expect(preview.querySelector('img')).toBeNull();
    expect(preview.textContent).toContain('Hi');
  });

  it('ends a long preview with an ellipsis', () => {
    const long = 'word '.repeat(200);
    renderRow(createMockNote({ title: 'Long', content: `<p>${long}</p>` }));
    const text = document.querySelector('.note-row-preview')!.textContent!;
    expect(text.endsWith('...')).toBe(true);
    expect(text.endsWith(' ...')).toBe(false);
    expect(text.length).toBeLessThanOrEqual(163);
  });

  it('says No content for an empty titled note', () => {
    renderRow(createMockNote({ title: 'Empty', content: '' }));
    expect(document.querySelector('.note-row-preview')).toHaveTextContent('No content');
  });

  it('highlights search matches in the title and the snippet', () => {
    renderRow(
      createMockNote({ title: 'Lake trip', content: '<p>Pack the lake map and snacks.</p>' }),
      { searchQuery: 'lake' }
    );
    const row = rowOf('Lake trip');
    expect(row.querySelector('h3 mark')).toHaveTextContent('Lake');
    expect(row.querySelector('.note-row-preview mark')).toHaveTextContent('lake');
  });

  it('pins and unpins, and a pinned row shows the pinned mark', async () => {
    const user = userEvent.setup({ delay: null });
    const props = renderRow(createMockNote({ id: 'p1', title: 'Pinned one', pinned: true }));
    expect(rowOf('Pinned one').querySelector('svg.pinned-mark')).not.toBeNull();
    await user.click(screen.getByRole('button', { name: 'Unpin note' }));
    expect(props.onTogglePin).toHaveBeenCalledWith('p1', false);
    expect(props.onClick).not.toHaveBeenCalled();
  });

  it('keeps an unpinned row’s icons hidden until hover, and full strength on touch', () => {
    renderRow(createMockNote({ title: 'Icons' }));
    for (const name of ['Pin note', 'Delete note']) {
      const button = screen.getByRole('button', { name });
      expect(button).toHaveClass('opacity-0', 'group-hover:opacity-40');
      expect(button.className).toContain('[@media(hover:none)]:!opacity-100');
      expect(button.className).toContain('[@media(hover:none)]:text-[var(--color-input-border)]');
    }
  });

  it('deletes after the fade, without opening the note', async () => {
    const user = userEvent.setup({ delay: null });
    const props = renderRow(createMockNote({ id: 'd1', title: 'To fade' }));
    const row = rowOf('To fade');

    await user.click(screen.getByRole('button', { name: 'Delete note' }));
    expect(row).toHaveClass('deleting');
    expect(props.onDelete).not.toHaveBeenCalled();

    fireEvent.animationEnd(row);
    await waitFor(() => expect(props.onDelete).toHaveBeenCalledTimes(1));
    expect(props.onDelete).toHaveBeenCalledWith('d1');
    expect(props.onClick).not.toHaveBeenCalled();
  });

  it('brings the row back with an inline error when the delete fails', async () => {
    const user = userEvent.setup({ delay: null });
    renderRow(createMockNote({ title: 'Stays' }), { onDelete: vi.fn<NoteDeleteHandler>(() => false) });
    const row = rowOf('Stays');

    await user.click(screen.getByRole('button', { name: 'Delete note' }));
    fireEvent.animationEnd(row);

    expect(await screen.findByRole('alert')).toHaveTextContent('This note could not be faded. Try again.');
    expect(row).not.toHaveClass('deleting');
  });

  it('takes roving focus and leaves the open button out of the tab order while it has it', () => {
    renderRow(createMockNote({ title: 'Focused' }), { isFocused: true });
    const row = rowOf('Focused');
    expect(row).toHaveFocus();
    expect(row).toHaveAttribute('tabindex', '0');
    expect(screen.getByRole('button', { name: 'Open note: Focused' })).toHaveAttribute('tabindex', '-1');
  });

  it('does not take focus when it is not the selected row', () => {
    renderRow(createMockNote({ title: 'Idle' }));
    expect(rowOf('Idle')).not.toHaveFocus();
    expect(rowOf('Idle')).toHaveAttribute('tabindex', '-1');
  });
});

describe('NoteRow CSS', () => {
  const css = readFileSync(resolve(__dirname, '../index.css'), 'utf8')
    .replace(/\r\n/g, '\n')
    .replace(/\/\*[\s\S]*?\*\//g, '');
  const rules = Array.from(css.matchAll(/([^{}]*\.note-row[^{}]*)\{([^}]*)\}/g))
    .map(([, selector, body]) => ({ selector: selector.trim(), body }));

  it('separates rows with the hairline and gives them no shadow, card fill or leaf corner', () => {
    const base = rules.find((rule) => rule.selector === '.note-row');
    expect(base?.body).toContain('border-bottom: 1px solid var(--glass-border)');
    for (const rule of rules) {
      expect(rule.body).not.toMatch(/box-shadow|--radius-card|--color-card-bg/);
    }
  });

  it('keeps every row at least 44px tall', () => {
    const base = rules.find((rule) => rule.selector === '.note-row');
    const minHeight = Number(base?.body.match(/min-height:\s*(\d+)px/)?.[1]);
    expect(minHeight).toBeGreaterThanOrEqual(44);
  });

  it('never fades the preview text with a mask', () => {
    for (const rule of rules) {
      expect(rule.body).not.toMatch(/mask-image|linear-gradient/);
    }
  });
});
