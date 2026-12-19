import { afterEach, beforeEach, describe, it, expect, vi } from 'vitest';
import { render, screen } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { TagFilterBar } from './TagFilterBar';
import { countRows } from './tagRowLayout';
import { TagPill } from './TagPill';
import { TAG_COLORS, type Tag, type TagColor } from '../types';

const tag = (id: string, name: string, color: TagColor): Tag => ({ id, name, color, createdAt: new Date() });

const tags = [tag('a', 'Journal', 'terracotta'), tag('b', 'Ideas', 'gold'), tag('c', 'Reading', 'plum')];

function renderBar(selectedTagIds: string[] = [], overrides = {}) {
  const props = {
    tags,
    selectedTagIds,
    onTagToggle: vi.fn(),
    onClearFilter: vi.fn(),
    onAddTag: vi.fn(),
    onEditTag: vi.fn(),
    ...overrides,
  };
  return { ...render(<TagFilterBar {...props} />), props };
}

describe('TagFilterBar', () => {
  it('marks only "All notes" as pressed when no tag is selected', () => {
    renderBar();
    expect(screen.getByRole('button', { name: 'All notes' })).toHaveAttribute('aria-pressed', 'true');
    for (const t of tags) {
      expect(screen.getByRole('button', { name: `Filter by ${t.name}` })).toHaveAttribute('aria-pressed', 'false');
    }
  });

  it('gives the active style to exactly the selected tag', () => {
    renderBar(['b']);
    const pressed = screen.getAllByRole('button', { pressed: true });
    expect(pressed).toHaveLength(1);
    expect(pressed[0]).toHaveAccessibleName('Filter by Ideas');
    expect(pressed[0]).toHaveStyle({ color: 'var(--color-accent-text)', textDecorationLine: 'underline' });
    expect(screen.getByRole('button', { name: 'Filter by Journal' })).toHaveStyle({
      color: 'var(--color-text-secondary)',
      textDecorationLine: 'none',
    });
  });

  it('never renders a stored tag colour, active or not', () => {
    const { container } = renderBar(['a', 'b', 'c']);
    const html = container.innerHTML.toLowerCase();
    for (const value of Object.values(TAG_COLORS)) {
      expect(html).not.toContain(value.toLowerCase());
    }
    expect(container.querySelector('.rounded-full.size-2')).toBeNull();
  });

  it('renders tags with different colours identically', () => {
    renderBar();
    const journal = screen.getByRole('button', { name: 'Filter by Journal' });
    const reading = screen.getByRole('button', { name: 'Filter by Reading' });
    expect(journal.getAttribute('style')).toBe(reading.getAttribute('style'));
    expect(journal.className).toBe(reading.className);
  });

  it('has no chip chrome: no border, fill or blur on tags', () => {
    renderBar(['a']);
    for (const button of screen.getAllByRole('button', { name: /^Filter by|^All notes$/ })) {
      expect(button.style.border).toBe('');
      expect(button.style.background).toBe('');
      expect(button.getAttribute('style') ?? '').not.toMatch(/backdrop|blur/);
    }
  });

  it('clears the filter from "All notes"', async () => {
    const user = userEvent.setup({ delay: null });
    const { props } = renderBar(['a']);
    await user.click(screen.getByRole('button', { name: 'All notes' }));
    expect(props.onClearFilter).toHaveBeenCalledTimes(1);
    expect(props.onTagToggle).not.toHaveBeenCalled();
  });

  it('does not toggle the filter when the edit control is used', async () => {
    const user = userEvent.setup({ delay: null });
    const { props } = renderBar();
    await user.click(screen.getAllByRole('button', { name: 'Edit tag' })[1]);
    expect(props.onEditTag).toHaveBeenCalledWith(tags[1]);
    expect(props.onTagToggle).not.toHaveBeenCalled();
  });

  it('keeps the edit control reachable by keyboard', async () => {
    const user = userEvent.setup({ delay: null });
    const { props } = renderBar();
    screen.getByRole('button', { name: 'Filter by Journal' }).focus();
    await user.tab();
    expect(screen.getAllByRole('button', { name: 'Edit tag' })[0]).toHaveFocus();
    await user.keyboard('{Enter}');
    expect(props.onEditTag).toHaveBeenCalledWith(tags[0]);
    expect(props.onTagToggle).not.toHaveBeenCalled();
  });

  it('opens the add flow from "Add tag"', async () => {
    const user = userEvent.setup({ delay: null });
    const { props } = renderBar();
    await user.click(screen.getByRole('button', { name: 'Add tag' }));
    expect(props.onAddTag).toHaveBeenCalledTimes(1);
  });

  it('shows just "All notes" and "Add tag" with no tags', () => {
    renderBar([], { tags: [] });
    expect(screen.getByRole('button', { name: 'All notes' })).toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Add tag' })).toBeInTheDocument();
    expect(screen.queryByRole('button', { name: /^Filter by/ })).toBeNull();
  });

  it('keeps the tag row uncollapsed and edit controls interactive at 375px with three tags', async () => {
    const user = userEvent.setup({ delay: null });
    const originalWidth = window.innerWidth;
    Object.defineProperty(window, 'innerWidth', { configurable: true, writable: true, value: 375 });
    try {
      const { props } = renderBar();

      // Three tags fit, so there is nothing to collapse and no control.
      expect(screen.queryByRole('button', { name: /Show \d+ more tags/i })).toBeNull();
      expect(screen.queryByRole('button', { name: 'Collapse tags' })).toBeNull();

      // Edit controls reveal on hover or keyboard focus-visible, not mouse focus.
      const editButtons = screen.getAllByRole('button', { name: 'Edit tag' });
      expect(editButtons).toHaveLength(3);
      editButtons[0].focus();
      expect(editButtons[0]).toHaveFocus();
      expect(editButtons[0].className).toMatch(/\bgroup-hover:w-7\b/);
      expect(editButtons[0].className).toMatch(/\bfocus-visible:w-7\b/);
      expect(editButtons[0].className).toMatch(/\bfocus-visible:opacity-100\b/);
      expect(editButtons[0].className).not.toMatch(/\bgroup-focus-within:opacity-100\b/);
      expect(editButtons[0].className).not.toMatch(/(^|\s)focus:opacity-100(\s|$)/);

      await user.click(editButtons[2]);
      expect(props.onEditTag).toHaveBeenCalledWith(tags[2]);
      expect(props.onTagToggle).not.toHaveBeenCalled();

      await user.click(screen.getByRole('button', { name: 'Add tag' }));
      expect(props.onAddTag).toHaveBeenCalledTimes(1);
    } finally {
      Object.defineProperty(window, 'innerWidth', { configurable: true, writable: true, value: originalWidth });
    }
  });

  it('expands the active tag edit button at 375px for touch phones while keeping unselected tags compact', () => {
    const originalWidth = window.innerWidth;
    Object.defineProperty(window, 'innerWidth', { configurable: true, writable: true, value: 375 });
    try {
      renderBar(['b']);
      const editButtons = screen.getAllByRole('button', { name: 'Edit tag' });
      // Selected tag ("Ideas") reveals its edit button on phones (hover: none).
      expect(editButtons[1].className).toMatch(/(^|\s)w-7(\s|$)/);
      expect(editButtons[1].className).toMatch(/(^|\s)overflow-visible(\s|$)/);
      expect(editButtons[1].className).toMatch(/\bmax-sm:opacity-100\b/);
      expect(editButtons[1].className).not.toMatch(/(^|\s)w-0(\s|$)/);

      // Unselected tags ("Journal", "Reading") stay compact below sm.
      for (const inactiveEdit of [editButtons[0], editButtons[2]]) {
        expect(inactiveEdit.className).toMatch(/(^|\s)w-0(\s|$)/);
        expect(inactiveEdit.className).not.toMatch(/(^|\s)w-7(\s|$)/);
      }
    } finally {
      Object.defineProperty(window, 'innerWidth', { configurable: true, writable: true, value: originalWidth });
    }
  });

  it('keeps TagPill remove control full-size and directly interactive below 640px', async () => {
    const user = userEvent.setup({ delay: null });
    const onRemove = vi.fn();
    const onClick = vi.fn();
    render(<TagPill tag={tags[0]} onClick={onClick} showRemove onRemove={onRemove} />);

    const removeButton = screen.getByRole('button', { name: 'Remove tag' });
    expect(removeButton.className).toMatch(/\bsize-7\b/);
    expect(removeButton.className).not.toMatch(/\bw-0\b/);

    await user.click(removeButton);
    expect(onRemove).toHaveBeenCalledTimes(1);
    expect(onClick).not.toHaveBeenCalled();
  });
});

describe('countRows', () => {
  it('wraps as flex-wrap does', () => {
    expect(countRows([], 8, 100)).toBe(1);
    expect(countRows([40, 40], 10, 100)).toBe(1);
    expect(countRows([40, 40, 40], 10, 100)).toBe(2);
    // An item wider than the row still takes a row of its own.
    expect(countRows([150, 40], 10, 100)).toBe(2);
  });

  it('treats a row that fits by less than half a pixel as full', () => {
    expect(countRows([50, 49.7], 0, 100)).toBe(2);
    expect(countRows([50, 49], 0, 100)).toBe(1);
  });
});

// jsdom lays nothing out, so each test gives the row a width and every item 80px:
// five items to a 410px row, ten in the two collapsed rows.
describe('TagFilterBar collapse (issue #27)', () => {
  const ROW_WIDTH = 410;
  const ITEM_WIDTH = 80;
  const many = Array.from({ length: 25 }, (_, i) => tag(`t${i + 1}`, `tag${i + 1}`, 'forest'));
  const originalWidth = window.innerWidth;

  beforeEach(() => {
    vi.spyOn(HTMLElement.prototype, 'clientWidth', 'get').mockImplementation(function (this: HTMLElement) {
      return this.classList.contains('flex-wrap') ? ROW_WIDTH : 0;
    });
    vi.spyOn(HTMLElement.prototype, 'getBoundingClientRect').mockImplementation(
      () => ({ width: ITEM_WIDTH, height: 36, top: 0, left: 0, right: ITEM_WIDTH, bottom: 36, x: 0, y: 0, toJSON: () => ({}) }) as DOMRect,
    );
  });

  afterEach(() => {
    vi.restoreAllMocks();
    Object.defineProperty(window, 'innerWidth', { configurable: true, writable: true, value: originalWidth });
  });

  const setWidth = (width: number) =>
    Object.defineProperty(window, 'innerWidth', { configurable: true, writable: true, value: width });
  const shownTags = () => screen.queryAllByRole('button', { name: /^Filter by/ }).map((b) => b.textContent);

  describe.each([
    ['a phone', 390],
    ['desktop', 1024],
  ])('on %s', (_where, width) => {
    beforeEach(() => setWidth(width));

    it('shows no control when the tags fit', () => {
      renderBar();
      expect(shownTags()).toEqual(['Journal', 'Ideas', 'Reading']);
      expect(screen.queryByRole('button', { name: /more tags|Collapse tags/ })).toBeNull();
    });

    it('collapses 25 tags to two rows, then expands and collapses again', async () => {
      const user = userEvent.setup({ delay: null });
      renderBar([], { tags: many });

      // All notes, 7 tags, + Tag and the control: ten items, two rows.
      expect(shownTags()).toEqual(many.slice(0, 7).map((t) => t.name));
      const control = screen.getByRole('button', { name: 'Show 18 more tags' });
      expect(control).toHaveAttribute('aria-expanded', 'false');
      expect(control).toHaveTextContent('+18');
      expect(screen.getByRole('button', { name: 'Add tag' })).toBeInTheDocument();

      await user.click(control);
      expect(shownTags()).toHaveLength(25);
      expect(control).toHaveAttribute('aria-expanded', 'true');
      expect(control).toHaveAccessibleName('Collapse tags');
      // The same button, so focus stays on it.
      expect(control).toHaveFocus();

      await user.keyboard('{Enter}');
      expect(shownTags()).toHaveLength(7);
      expect(control).toHaveAccessibleName('Show 18 more tags');
      expect(control).toHaveFocus();
    });

    it('keeps collapsed tags out of the tab order', async () => {
      const user = userEvent.setup({ delay: null });
      const { container } = renderBar([], { tags: many });
      const collapsed = container.querySelectorAll('[data-collapsed-tag]');
      expect(collapsed).toHaveLength(18);
      for (const wrapper of collapsed) {
        expect(wrapper).toHaveAttribute('inert');
        expect(wrapper).toHaveStyle({ visibility: 'hidden', position: 'absolute' });
      }

      screen.getByRole('button', { name: 'Add tag' }).focus();
      await user.tab();
      expect(screen.getByRole('button', { name: 'Show 18 more tags' })).toHaveFocus();
    });

    it('shows a selected tag from the collapsed part', () => {
      renderBar(['t20'], { tags: many });
      // It takes the place of the seventh tag.
      expect(shownTags()).toEqual([...many.slice(0, 6).map((t) => t.name), 'tag20']);
      expect(screen.getByRole('button', { name: 'Filter by tag20' })).toHaveAttribute('aria-pressed', 'true');
      expect(screen.getByRole('button', { name: 'Show 18 more tags' })).toBeInTheDocument();
    });
  });

  it('gives the control a 44px touch target on a phone', () => {
    setWidth(390);
    renderBar([], { tags: many });
    const control = screen.getByRole('button', { name: /more tags/ });
    expect(control.className).toMatch(/(^|\s)min-h-11(\s|$)/);
    expect(control.className).toMatch(/(^|\s)min-w-11(\s|$)/);
  });

  it('drops the control when tags are deleted down to what fits', () => {
    const { rerender, props } = renderBar([], { tags: many });
    expect(screen.getByRole('button', { name: 'Show 18 more tags' })).toBeInTheDocument();

    rerender(<TagFilterBar {...props} tags={many.slice(0, 4)} />);
    expect(shownTags()).toHaveLength(4);
    expect(screen.queryByRole('button', { name: /more tags|Collapse tags/ })).toBeNull();
  });

  it('shows every tag when the row cannot be measured', () => {
    vi.mocked(Object.getOwnPropertyDescriptor(HTMLElement.prototype, 'clientWidth')!.get!).mockReturnValue(0);
    renderBar([], { tags: many });
    expect(shownTags()).toHaveLength(25);
    expect(screen.queryByRole('button', { name: /more tags/ })).toBeNull();
  });
});
