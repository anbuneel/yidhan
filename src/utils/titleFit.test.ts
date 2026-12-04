import { describe, it, expect } from 'vitest';
import { isLongTitle, titleHeight, fitTitle, LONG_TITLE_LENGTH } from './titleFit';

describe('isLongTitle', () => {
  it('is false at the limit and true one past it', () => {
    expect(isLongTitle('a'.repeat(LONG_TITLE_LENGTH))).toBe(false);
    expect(isLongTitle('a'.repeat(LONG_TITLE_LENGTH + 1))).toBe(true);
  });

  it('does not count surrounding spaces', () => {
    expect(isLongTitle(` ${'a'.repeat(LONG_TITLE_LENGTH)}   `)).toBe(false);
  });

  it('is false for an empty title', () => {
    expect(isLongTitle('')).toBe(false);
  });
});

describe('titleHeight', () => {
  it('shows every line while focused', () => {
    expect(titleHeight(200, 35, true)).toEqual({ height: 200, clipped: false });
  });

  it('stops at two lines at rest', () => {
    expect(titleHeight(200, 35, false)).toEqual({ height: 70, clipped: true });
  });

  it('does not clip a title of exactly two lines', () => {
    expect(titleHeight(70, 35, false)).toEqual({ height: 70, clipped: false });
    expect(titleHeight(71, 35.4, false)).toEqual({ height: 71, clipped: false });
  });

  it('does not clip a one-line title', () => {
    expect(titleHeight(35, 35, false)).toEqual({ height: 35, clipped: false });
  });

  it('does not clip when the line height is unknown', () => {
    expect(titleHeight(200, NaN, false)).toEqual({ height: 200, clipped: false });
    expect(titleHeight(200, 0, false)).toEqual({ height: 200, clipped: false });
  });
});

describe('fitTitle', () => {
  function makeTitle(scrollHeight: number, lineHeight: string) {
    const el = document.createElement('textarea');
    el.style.lineHeight = lineHeight;
    Object.defineProperty(el, 'scrollHeight', { configurable: true, value: scrollHeight });
    document.body.appendChild(el);
    return el;
  }

  it('clips a long title at rest and marks it', () => {
    const el = makeTitle(200, '35px');
    el.scrollTop = 40;
    fitTitle(el);
    expect(el.style.height).toBe('70px');
    expect(el.dataset.clipped).toBe('true');
    expect(el.scrollTop).toBe(0);
    el.remove();
  });

  it('opens the title in full on focus and removes the mark', () => {
    const el = makeTitle(200, '35px');
    fitTitle(el);
    el.focus();
    fitTitle(el);
    expect(el.style.height).toBe('200px');
    expect(el.dataset.clipped).toBeUndefined();
    el.remove();
  });

  it('leaves a short title unmarked', () => {
    const el = makeTitle(35, '35px');
    fitTitle(el);
    expect(el.style.height).toBe('35px');
    expect(el.dataset.clipped).toBeUndefined();
    el.remove();
  });
});
