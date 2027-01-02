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
    expect(titleHeight(210, 35, true)).toEqual({ height: 210, clipped: false });
  });

  it('stops at two lines at rest', () => {
    expect(titleHeight(210, 35, false)).toEqual({ height: 70, clipped: true });
  });

  it('does not clip a title of exactly two lines', () => {
    expect(titleHeight(70, 35, false)).toEqual({ height: 70, clipped: false });
    expect(titleHeight(71, 35.4, false)).toEqual({ height: 71, clipped: false });
  });

  it('does not clip a one-line title', () => {
    expect(titleHeight(35, 35, false)).toEqual({ height: 35, clipped: false });
  });

  // Piazzolla's letters reach 3px past the last line box, and scrollHeight counts that.
  it('counts whole lines, so letters that reach past the last line add no height', () => {
    expect(titleHeight(48, 45, true)).toEqual({ height: 45, clipped: false });
    expect(titleHeight(93, 45, true)).toEqual({ height: 90, clipped: false });
    expect(titleHeight(93, 45, false)).toEqual({ height: 90, clipped: false });
    expect(titleHeight(138, 45, false)).toEqual({ height: 90, clipped: true });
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
    const el = makeTitle(210, '35px');
    el.scrollTop = 40;
    fitTitle(el);
    expect(el.style.height).toBe('70px');
    expect(el.dataset.clipped).toBe('true');
    expect(el.scrollTop).toBe(0);
    el.remove();
  });

  it('opens the title in full on focus and removes the mark', () => {
    const el = makeTitle(210, '35px');
    fitTitle(el);
    el.focus();
    fitTitle(el);
    expect(el.style.height).toBe('210px');
    expect(el.dataset.clipped).toBeUndefined();
    el.remove();
  });

  it('adds the room under the last line to a title in full, and not to a clipped one', () => {
    const short = makeTitle(45, '35px');
    short.style.paddingBottom = '10px';
    fitTitle(short);
    expect(short.style.height).toBe('45px');
    short.remove();

    const long = makeTitle(220, '35px');
    long.style.paddingBottom = '10px';
    fitTitle(long);
    expect(long.style.height).toBe('70px');
    expect(long.dataset.clipped).toBe('true');
    long.remove();
  });

  it('leaves a short title unmarked', () => {
    const el = makeTitle(35, '35px');
    fitTitle(el);
    expect(el.style.height).toBe('35px');
    expect(el.dataset.clipped).toBeUndefined();
    el.remove();
  });
});
