import { act, fireEvent, render, screen } from '@testing-library/react';
import type { SuggestionKeyDownProps } from '@tiptap/suggestion';
import { createRef } from 'react';
import { beforeEach, describe, expect, it, vi } from 'vitest';
import { CommandList, type CommandListRef, type SlashCommandItem } from './SlashCommandList';

const items: SlashCommandItem[] = ['Bold', 'Italic', 'Quote'].map((title) => ({
  title,
  description: `${title} text`,
  icon: title[0],
  searchTerms: [],
  command: () => {},
}));

function renderList() {
  const ref = createRef<CommandListRef>();
  const command = vi.fn();
  const view = render(<CommandList ref={ref} items={items} command={command} />);
  const press = (key: string) => act(() => {
    ref.current!.onKeyDown({ event: new KeyboardEvent('keydown', { key }) } as SuggestionKeyDownProps);
  });
  return { ...view, ref, command, press };
}

const option = (title: string) => screen.getByRole('menuitem', { name: new RegExp(title) });

describe('CommandList', () => {
  const scrollIntoView = vi.fn();

  beforeEach(() => {
    scrollIntoView.mockClear();
    Element.prototype.scrollIntoView = scrollIntoView;
  });

  it('does not scroll when it opens', () => {
    renderList();
    expect(scrollIntoView).not.toHaveBeenCalled();
  });

  it('scrolls the keyboard selection into view, including when it wraps', () => {
    const { press } = renderList();

    press('ArrowUp');
    expect(option('Quote')).toHaveAttribute('aria-current', 'true');
    expect(scrollIntoView.mock.contexts.at(-1)).toBe(option('Quote'));
    expect(scrollIntoView).toHaveBeenLastCalledWith({ block: 'nearest' });

    press('ArrowDown');
    expect(scrollIntoView.mock.contexts.at(-1)).toBe(option('Bold'));
  });

  it('selects with the moving pointer without scrolling', () => {
    const { press, command } = renderList();

    fireEvent.mouseMove(option('Italic'));
    expect(option('Italic')).toHaveAttribute('aria-current', 'true');
    expect(scrollIntoView).not.toHaveBeenCalled();

    press('Enter');
    expect(command).toHaveBeenCalledWith(items[1]);
  });

  it('keeps the selection when the list slides under a still pointer', () => {
    const { press } = renderList();

    press('ArrowDown');
    fireEvent.mouseEnter(option('Quote'));
    fireEvent.mouseOver(option('Quote'));
    expect(option('Italic')).toHaveAttribute('aria-current', 'true');
  });

  it('returns to the top for new results', () => {
    const { press, rerender, ref, command } = renderList();
    const menu = screen.getByRole('menu');
    press('ArrowUp');
    menu.scrollTop = 120;

    rerender(<CommandList ref={ref} items={items.slice(1)} command={command} />);

    expect(menu.scrollTop).toBe(0);
    expect(option('Italic')).toHaveAttribute('aria-current', 'true');
  });
});
