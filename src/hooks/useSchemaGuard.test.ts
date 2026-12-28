import { act, renderHook, waitFor } from '@testing-library/react';
import { beforeEach, describe, expect, it, vi } from 'vitest';

const mockCheckSchemaCompatibility = vi.fn();
const mockCheckClientVersion = vi.fn();

vi.mock('../services/schemaVersion', async (importOriginal) => {
  const actual = await importOriginal<typeof import('../services/schemaVersion')>();
  return {
    ...actual,
    checkSchemaCompatibility: (...args: unknown[]) => mockCheckSchemaCompatibility(...args),
  };
});

vi.mock('../lib/supabase', () => ({
  supabase: {
    from: () => ({
      select: () => ({
        maybeSingle: () => mockCheckClientVersion(),
      }),
    }),
  },
  ownTable: () => ({
    select: () => ({
      maybeSingle: () => mockCheckClientVersion(),
    }),
  }),
}));

import { useSchemaGuard } from './useSchemaGuard';
import { resetClientVersionForTests } from '../services/schemaVersion';

beforeEach(() => {
  vi.clearAllMocks();
  resetClientVersionForTests();
  Object.defineProperty(navigator, 'onLine', { configurable: true, value: true });
  mockCheckSchemaCompatibility.mockResolvedValue({ status: 'ok', appliedVersion: 2 });
  mockCheckClientVersion.mockResolvedValue({ data: { min_web_version: 1 }, error: null });
});

describe('useSchemaGuard', () => {
  it('checks schema compatibility and client version on sign-in, and rechecks on online and visibility', async () => {
    const { result } = renderHook(() => useSchemaGuard(true, 'user-1'));

    await waitFor(() => expect(result.current.clientVersion.status).toBe('ok'));
    expect(result.current.compatibility).toEqual({ status: 'ok', appliedVersion: 2 });
    expect(mockCheckClientVersion).toHaveBeenCalledTimes(1);

    // Server raises floor -> online event rechecks and flags client-outdated.
    mockCheckClientVersion.mockResolvedValueOnce({ data: { min_web_version: 2 }, error: null });
    await act(async () => {
      window.dispatchEvent(new Event('online'));
    });
    await waitFor(() => expect(result.current.clientVersion.status).toBe('client-outdated'));
    expect(result.current.compatibility.status).toBe('ok');

    // Server lowers floor -> foregrounding (visibilitychange) rechecks and clears block.
    mockCheckClientVersion.mockResolvedValueOnce({ data: { min_web_version: 1 }, error: null });
    Object.defineProperty(document, 'visibilityState', { configurable: true, value: 'visible' });
    await act(async () => {
      document.dispatchEvent(new Event('visibilitychange'));
    });
    await waitFor(() => expect(result.current.clientVersion.status).toBe('ok'));
  });

  it('supports manual recheckClientVersion', async () => {
    mockCheckClientVersion
      .mockResolvedValueOnce({ data: { min_web_version: 2 }, error: null })
      .mockResolvedValueOnce({ data: { min_web_version: 1 }, error: null });

    const { result } = renderHook(() => useSchemaGuard(true, 'user-1'));
    await waitFor(() => expect(result.current.clientVersion.status).toBe('client-outdated'));

    act(() => result.current.recheckClientVersion());
    await waitFor(() => expect(result.current.clientVersion.status).toBe('ok'));
  });
});
