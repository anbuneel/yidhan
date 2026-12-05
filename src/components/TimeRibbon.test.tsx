import { describe, it, expect, vi, beforeEach, afterEach } from 'vitest';
import { render, screen, act, fireEvent } from '@testing-library/react';
import { TimeRibbon } from './TimeRibbon';
import type { ChapterKey } from '../utils/temporalGrouping';

const chapters: { key: ChapterKey; label: string }[] = [
  { key: 'thisWeek', label: 'This week' },
  { key: 'lastWeek', label: 'Last week' },
  { key: 'earlier', label: 'Earlier' },
];

function ribbon(currentChapter: ChapterKey | null, noteCount = 30) {
  return (
    <TimeRibbon
      chapters={chapters}
      noteCount={noteCount}
      currentChapter={currentChapter}
      onChapterClick={() => {}}
    />
  );
}

const nav = () => screen.getByRole('navigation', { name: 'Time navigation' });
const isShown = () => nav().className.includes('opacity-100 translate-y-0');
const wait = (ms: number) => act(() => { vi.advanceTimersByTime(ms); });

describe('TimeRibbon', () => {
  beforeEach(() => {
    vi.useFakeTimers();
    // A returning user: the first wait is 5s, the same as every later one.
    localStorage.setItem('yidhan-ribbon-seen', 'true');
  });

  afterEach(() => {
    vi.useRealTimers();
    localStorage.clear();
  });

  it('shows at first and hides after 5s for a returning user', () => {
    render(ribbon('thisWeek'));
    expect(isShown()).toBe(true);
    wait(4999);
    expect(isShown()).toBe(true);
    wait(1);
    expect(isShown()).toBe(false);
  });

  it('gives a first-time user 6s, and remembers they have seen it', () => {
    localStorage.clear();
    render(ribbon('thisWeek'));
    wait(5999);
    expect(isShown()).toBe(true);
    wait(1);
    expect(isShown()).toBe(false);
    expect(localStorage.getItem('yidhan-ribbon-seen')).toBe('true');
  });

  it('shows again when the chapter changes, then hides after 5s', () => {
    const { rerender } = render(ribbon('thisWeek'));
    wait(5000);
    expect(isShown()).toBe(false);

    rerender(ribbon('lastWeek'));
    expect(isShown()).toBe(true);
    wait(4999);
    expect(isShown()).toBe(true);
    wait(1);
    expect(isShown()).toBe(false);
  });

  it('restarts the wait when the chapter changes while it is still shown', () => {
    const { rerender } = render(ribbon('thisWeek'));
    wait(4000);
    rerender(ribbon('lastWeek'));
    wait(4000);
    expect(isShown()).toBe(true);
    wait(1000);
    expect(isShown()).toBe(false);
  });

  it('stays hidden when the chapter is unchanged', () => {
    const { rerender } = render(ribbon('thisWeek'));
    wait(5000);
    rerender(ribbon('thisWeek'));
    expect(isShown()).toBe(false);
  });

  it('stays hidden when the reader leaves every chapter and returns to the same one', () => {
    const { rerender } = render(ribbon('thisWeek'));
    wait(5000);
    rerender(ribbon(null));
    expect(isShown()).toBe(false);
    rerender(ribbon('thisWeek'));
    expect(isShown()).toBe(false);
  });

  it('shows on a touch and hides again after 5s', () => {
    render(ribbon('thisWeek'));
    wait(5000);
    act(() => { fireEvent.touchStart(window); });
    expect(isShown()).toBe(true);
    wait(5000);
    expect(isShown()).toBe(false);
  });

  it('renders nothing for a small library, even when the chapter changes', () => {
    const { rerender } = render(ribbon('thisWeek', 5));
    expect(screen.queryByRole('navigation')).toBeNull();
    rerender(ribbon('lastWeek', 5));
    expect(screen.queryByRole('navigation')).toBeNull();
  });

  it('leaves no timer running after unmount', () => {
    const { rerender, unmount } = render(ribbon('thisWeek'));
    rerender(ribbon('lastWeek'));
    unmount();
    expect(vi.getTimerCount()).toBe(0);
  });
});
