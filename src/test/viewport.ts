import { act } from '@testing-library/react';
import { vi } from 'vitest';

/**
 * A `matchMedia` that answers width queries for a given viewport width, and fires
 * `change` on the lists whose answer flips when `resize` is called. Only
 * `(min-width: …)` and `(max-width: …)` in px or rem are understood; every other
 * query reads false, as in the default mock in `setup.ts`.
 *
 * jsdom applies no CSS, so `hidden sm:flex` hides nothing there. A test that needs to
 * know which header slot a phone would see uses this instead.
 */
export function mockViewportWidth(initialWidth: number) {
  let width = initialWidth;
  const lists: Array<{ query: string; matches: boolean; listeners: Set<(event: MediaQueryListEvent) => void> }> = [];

  const evaluate = (query: string): boolean => {
    const match = /\((min|max)-width:\s*([\d.]+)(px|rem)\)/.exec(query);
    if (!match) return false;
    const px = Number(match[2]) * (match[3] === 'rem' ? 16 : 1);
    return match[1] === 'min' ? width >= px : width <= px;
  };

  const original = window.matchMedia;
  window.matchMedia = vi.fn((query: string) => {
    const entry = { query, matches: evaluate(query), listeners: new Set<(event: MediaQueryListEvent) => void>() };
    lists.push(entry);
    return {
      get matches() { return evaluate(query); },
      media: query,
      onchange: null,
      addEventListener: (_: string, cb: (event: MediaQueryListEvent) => void) => entry.listeners.add(cb),
      removeEventListener: (_: string, cb: (event: MediaQueryListEvent) => void) => entry.listeners.delete(cb),
      addListener: (cb: (event: MediaQueryListEvent) => void) => entry.listeners.add(cb),
      removeListener: (cb: (event: MediaQueryListEvent) => void) => entry.listeners.delete(cb),
      dispatchEvent: () => true,
    } as unknown as MediaQueryList;
  }) as unknown as typeof window.matchMedia;

  return {
    resize(nextWidth: number) {
      width = nextWidth;
      act(() => {
        for (const entry of lists) {
          const next = evaluate(entry.query);
          if (next === entry.matches) continue;
          entry.matches = next;
          const event = { matches: next, media: entry.query } as MediaQueryListEvent;
          entry.listeners.forEach((cb) => cb(event));
        }
      });
    },
    restore() {
      window.matchMedia = original;
    },
  };
}
