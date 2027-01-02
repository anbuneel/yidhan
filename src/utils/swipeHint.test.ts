import { beforeEach, describe, expect, it, vi } from 'vitest';
import { finishSwipeHint, markSwipeHintShown, resetSwipeHintForTests, shouldShowSwipeHint } from './swipeHint';

beforeEach(() => {
  localStorage.clear();
  resetSwipeHintForTests();
});

/** A page load: the module starts again, the browser's storage stays. */
const reload = () => resetSwipeHintForTests();

describe('swipe hint', () => {
  it('shows on the first three visits, then never again', () => {
    for (let visit = 1; visit <= 3; visit += 1) {
      expect(shouldShowSwipeHint(), `visit ${visit}`).toBe(true);
      markSwipeHintShown();
      reload();
    }
    expect(shouldShowSwipeHint()).toBe(false);
  });

  it('counts a visit once, however often the library comes back', () => {
    for (let i = 0; i < 10; i += 1) markSwipeHintShown();
    expect(shouldShowSwipeHint()).toBe(true);
    reload();
    expect(shouldShowSwipeHint()).toBe(true);
  });

  it('stays through the third visit rather than vanishing halfway', () => {
    localStorage.setItem('yidhan:swipe-hint', '2');
    markSwipeHintShown();
    expect(shouldShowSwipeHint()).toBe(true);
  });

  it('ends at once when the reader has pinned a note, and a later visit does not undo that', () => {
    finishSwipeHint();
    markSwipeHintShown();
    expect(shouldShowSwipeHint()).toBe(false);
    reload();
    expect(shouldShowSwipeHint()).toBe(false);
  });

  it('starts again from a stored value it does not know', () => {
    localStorage.setItem('yidhan:swipe-hint', 'nonsense');
    expect(shouldShowSwipeHint()).toBe(true);
  });

  it('stays away when the browser cannot remember that it was shown', () => {
    const get = vi.spyOn(localStorage, 'getItem').mockImplementation(() => { throw new Error('blocked'); });
    expect(shouldShowSwipeHint()).toBe(false);
    expect(() => { markSwipeHintShown(); finishSwipeHint(); }).not.toThrow();
    get.mockRestore();
  });
});
