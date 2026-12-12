/**
 * useLibraryArrangement.test.ts — ledger item 48
 *
 * The reader's choice of chapter basis and within-chapter order, remembered per user.
 * The cases that matter are the ones where it must not fire: a second account must not
 * inherit the first's arrangement, a junk stored value must not reach the grouping code,
 * and a browser with storage blocked must still render a library.
 */

import { describe, it, expect, beforeEach, vi, afterEach } from 'vitest';
import { renderHook, act } from '@testing-library/react';
import { useLibraryArrangement, PRACTICE_SPACE_SCOPE } from './useLibraryArrangement';
import { DEFAULT_ARRANGEMENT } from '../utils/temporalGrouping';

const USER_ID = 'user-arrangement-1';
const OTHER_USER_ID = 'user-arrangement-2';

beforeEach(() => {
  localStorage.clear();
  vi.clearAllMocks();
});

afterEach(() => {
  vi.restoreAllMocks();
});

describe('useLibraryArrangement', () => {
  it('starts at the library default', () => {
    const { result } = renderHook(() => useLibraryArrangement(USER_ID));

    expect(result.current.arrangement).toEqual(DEFAULT_ARRANGEMENT);
  });

  it('remembers a chosen basis and sort for the same user', () => {
    const { result, unmount } = renderHook(() => useLibraryArrangement(USER_ID));

    act(() => {
      result.current.setBasis('created');
      result.current.setSort('title');
    });

    expect(result.current.arrangement).toEqual({ basis: 'created', sort: 'title' });

    unmount();
    const remounted = renderHook(() => useLibraryArrangement(USER_ID));
    expect(remounted.result.current.arrangement).toEqual({ basis: 'created', sort: 'title' });
  });

  it('keeps the two choices independent', () => {
    const { result } = renderHook(() => useLibraryArrangement(USER_ID));

    act(() => {
      result.current.setSort('created');
    });

    expect(result.current.arrangement).toEqual({ basis: DEFAULT_ARRANGEMENT.basis, sort: 'created' });
  });

  it('does not carry one account’s arrangement into another', () => {
    const { result, rerender } = renderHook(
      ({ userId }: { userId: string | null }) => useLibraryArrangement(userId),
      { initialProps: { userId: USER_ID as string | null } }
    );

    act(() => {
      result.current.setBasis('created');
    });

    rerender({ userId: OTHER_USER_ID });
    expect(result.current.arrangement).toEqual(DEFAULT_ARRANGEMENT);

    rerender({ userId: USER_ID });
    expect(result.current.arrangement).toEqual({ ...DEFAULT_ARRANGEMENT, basis: 'created' });
  });

  it('stores nothing when there is no user to store it against', () => {
    const { result } = renderHook(() => useLibraryArrangement(null));

    act(() => {
      result.current.setBasis('created');
    });

    expect(result.current.arrangement.basis).toBe('created');
    expect(localStorage.length).toBe(0);
  });

  it('ignores a stored value it has no ordering for', () => {
    localStorage.setItem(`yidhan-${USER_ID}-chapter-basis`, 'sideways');
    localStorage.setItem(`yidhan-${USER_ID}-note-sort`, '{}');

    const { result } = renderHook(() => useLibraryArrangement(USER_ID));

    expect(result.current.arrangement).toEqual(DEFAULT_ARRANGEMENT);
  });

  it('still arranges the library when storage cannot be read', () => {
    vi.spyOn(Storage.prototype, 'getItem').mockImplementation(() => {
      throw new Error('storage blocked');
    });

    const { result } = renderHook(() => useLibraryArrangement(USER_ID));

    expect(result.current.arrangement).toEqual(DEFAULT_ARRANGEMENT);
  });

  it('still applies a choice for this session when storage cannot be written', () => {
    vi.spyOn(Storage.prototype, 'setItem').mockImplementation(() => {
      throw new Error('storage blocked');
    });

    const { result } = renderHook(() => useLibraryArrangement(USER_ID));

    act(() => {
      result.current.setSort('title');
    });

    expect(result.current.arrangement.sort).toBe('title');
  });
});

describe('useLibraryArrangement view (cards or list)', () => {
  it('starts on cards for a new user', () => {
    const { result } = renderHook(() => useLibraryArrangement(USER_ID));
    expect(result.current.view).toBe('cards');
  });

  it.each(['grid', 'LIST', '', '{}'])('falls back to cards for a stored %j', (stored) => {
    localStorage.setItem(`yidhan-${USER_ID}-library-view`, stored);
    const { result } = renderHook(() => useLibraryArrangement(USER_ID));
    expect(result.current.view).toBe('cards');
  });

  it('remembers the list for the same user on this device', () => {
    const { result, unmount } = renderHook(() => useLibraryArrangement(USER_ID));
    act(() => {
      result.current.setView('list');
    });
    expect(result.current.view).toBe('list');
    expect(localStorage.getItem(`yidhan-${USER_ID}-library-view`)).toBe('list');

    unmount();
    expect(renderHook(() => useLibraryArrangement(USER_ID)).result.current.view).toBe('list');
  });

  it('does not change the arrangement', () => {
    const { result } = renderHook(() => useLibraryArrangement(USER_ID));
    act(() => {
      result.current.setView('list');
    });
    expect(result.current.arrangement).toEqual(DEFAULT_ARRANGEMENT);
  });

  it('does not carry one account’s view into another, not even for one render', () => {
    const seen: string[] = [];
    const { result, rerender } = renderHook(
      ({ userId }: { userId: string }) => {
        const value = useLibraryArrangement(userId);
        seen.push(`${userId}:${value.view}`);
        return value;
      },
      { initialProps: { userId: USER_ID } }
    );
    act(() => {
      result.current.setView('list');
    });

    seen.length = 0;
    rerender({ userId: OTHER_USER_ID });
    expect(result.current.view).toBe('cards');
    expect(seen).not.toContain(`${OTHER_USER_ID}:list`);

    rerender({ userId: USER_ID });
    expect(result.current.view).toBe('list');
  });

  it('keeps the Practice Space and an account apart', () => {
    const account = renderHook(() => useLibraryArrangement(USER_ID));
    act(() => {
      account.result.current.setView('list');
    });

    const practice = renderHook(() => useLibraryArrangement(PRACTICE_SPACE_SCOPE));
    expect(practice.result.current.view).toBe('cards');

    act(() => {
      practice.result.current.setView('list');
      account.result.current.setView('cards');
    });
    expect(localStorage.getItem('yidhan-demo-library-view')).toBe('list');
    expect(localStorage.getItem(`yidhan-${USER_ID}-library-view`)).toBe('cards');
  });

  it('shows cards when storage cannot be read', () => {
    vi.spyOn(Storage.prototype, 'getItem').mockImplementation(() => {
      throw new Error('storage blocked');
    });
    const { result } = renderHook(() => useLibraryArrangement(USER_ID));
    expect(result.current.view).toBe('cards');
  });
});
