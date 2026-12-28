/**
 * The new-account default (design critique PR 4, J1): a new account starts on
 * "My device". An existing account's settings are never touched.
 */

import { describe, it, expect, vi, beforeEach, afterEach } from 'vitest';
import { act, renderHook } from '@testing-library/react';
import { useSessionGuards, type UseSessionGuardsOptions } from './useSessionGuards';
import { presetForSettings } from '../lib/securityPresets';
import { resetClientVersionForTests } from '../services/schemaVersion';

vi.mock('react-hot-toast', () => ({ default: Object.assign(vi.fn(), { success: vi.fn() }) }));

const USER_ID = 'user-guards-1';
const key = (suffix: string) => `yidhan-${USER_ID}-${suffix}`;

function render(initial: Partial<UseSessionGuardsOptions>) {
  const base: UseSessionGuardsOptions = {
    userId: USER_ID,
    isEncryptionSetup: false,
    isUnlocked: false,
    isAccountSetup: false,
    lockVault: vi.fn(),
    signOut: vi.fn(async () => {}),
  };
  return renderHook((props: Partial<UseSessionGuardsOptions>) => useSessionGuards({ ...base, ...props }), {
    initialProps: initial,
  });
}

const presetOf = (result: ReturnType<typeof render>['result']) => presetForSettings({
  autoLockMinutes: result.current.vaultSettings.settings.autoLockMinutes,
  rememberBrowser: result.current.vaultSettings.settings.rememberBrowser,
  timeoutMinutes: result.current.sessionSettings.settings.timeoutMinutes,
});

beforeEach(() => {
  localStorage.clear();
  resetClientVersionForTests();
});

describe('useSessionGuards new-account default', () => {
  it('puts a new account on "My device"', () => {
    const { result } = render({ isAccountSetup: true });

    expect(presetOf(result)).toBe('personal');
    expect(localStorage.getItem(key('vault-auto-lock-minutes'))).toBe('60');
    expect(localStorage.getItem(key('vault-remember-browser'))).toBe('false');
    expect(localStorage.getItem(key('session-timeout'))).toBe('10080');
  });

  it('does not fire for an existing account, which stays on its old values', () => {
    const { result } = render({ isAccountSetup: false });

    expect(presetOf(result)).toBe('custom');
    expect(localStorage.getItem(key('vault-auto-lock-minutes'))).toBeNull();
    expect(localStorage.getItem(key('session-timeout'))).toBeNull();
  });

  it.each([
    ['vault-auto-lock-minutes', '0'],
    ['vault-remember-browser', 'true'],
    ['session-timeout', '30'],
  ])('does not overwrite settings already stored on this browser (%s)', (suffix, value) => {
    localStorage.setItem(key(suffix), value);

    render({ isAccountSetup: true });

    expect(localStorage.getItem(key(suffix))).toBe(value);
    if (suffix !== 'vault-auto-lock-minutes') expect(localStorage.getItem(key('vault-auto-lock-minutes'))).toBeNull();
  });

  it('applies once, so a change made during setup is not undone on a re-render', () => {
    const { result, rerender } = render({ isAccountSetup: true });
    result.current.vaultSettings.setAutoLockMinutes(15);

    rerender({ isAccountSetup: false });
    rerender({ isAccountSetup: true });

    expect(localStorage.getItem(key('vault-auto-lock-minutes'))).toBe('15');
  });

  it('still tightens auto-lock in memory when storage cannot be read', () => {
    vi.spyOn(console, 'warn').mockImplementation(() => {});
    const realGet = vi.mocked(localStorage.getItem).getMockImplementation();
    const realSet = vi.mocked(localStorage.setItem).getMockImplementation();
    const blocked = () => { throw new DOMException('blocked', 'SecurityError'); };
    vi.mocked(localStorage.getItem).mockImplementation(blocked);
    vi.mocked(localStorage.setItem).mockImplementation(blocked);
    try {
      const { result } = render({ isAccountSetup: true });

      expect(result.current.vaultSettings.settings.autoLockMinutes).toBe(60);
      expect(result.current.vaultSettings.settings.rememberBrowser).toBe(false);
    } finally {
      if (realGet) vi.mocked(localStorage.getItem).mockImplementation(realGet);
      if (realSet) vi.mocked(localStorage.setItem).mockImplementation(realSet);
    }
  });

  it('does nothing while signed out', () => {
    render({ userId: undefined, isAccountSetup: true });

    expect(localStorage.length).toBe(0);
  });
});

describe('useSessionGuards after the computer slept', () => {
  beforeEach(() => { vi.useFakeTimers(); });
  afterEach(() => { vi.useRealTimers(); });

  async function sleepFor(minutes: number, stored: Record<string, string>) {
    for (const [suffix, value] of Object.entries(stored)) localStorage.setItem(key(suffix), value);
    const lockVault = vi.fn(async () => {});
    const signOut = vi.fn(async () => {});
    const view = render({ isEncryptionSetup: true, isUnlocked: true, lockVault, signOut });
    await act(async () => {});
    vi.setSystemTime(Date.now() + minutes * 60 * 1000);
    return { ...view, lockVault, signOut };
  }

  it('locks when only the auto-lock limit has passed', async () => {
    const { lockVault, signOut } = await sleepFor(20, { 'vault-auto-lock-minutes': '15', 'session-timeout': '30' });
    await act(async () => { window.dispatchEvent(new Event('mousedown')); });
    expect(lockVault.mock.calls).toEqual([['auto-lock']]);
    expect(signOut).not.toHaveBeenCalled();
  });

  // An auto-lock saves first. After a sign-out that would write to a deleted database.
  it.each([
    ['session listener first', false],
    ['auto-lock listener first', true],
  ])('only signs out when both limits have passed (%s)', async (_name, idleFirst) => {
    const { result, lockVault, signOut } = await sleepFor(0, {
      'vault-auto-lock-minutes': '15', 'session-timeout': idleFirst ? '60' : '30',
    });
    // A changed timeout registers its listeners again, now after the auto-lock's.
    if (idleFirst) await act(async () => { result.current.sessionSettings.setTimeoutMinutes(30); });
    vi.setSystemTime(Date.now() + 8 * 60 * 60 * 1000);
    await act(async () => { window.dispatchEvent(new Event('mousedown')); });
    expect(lockVault.mock.calls).toEqual([['sign-out']]);
    expect(signOut).toHaveBeenCalledOnce();
  });

  it('flushes editors and preserves offline data on automatic session timeout while outdated', async () => {
    localStorage.setItem('yidhan_client_outdated_floor', JSON.stringify({ minVersion: 2 }));
    resetClientVersionForTests({ clearStorage: false });

    const { lockVault, signOut } = await sleepFor(0, {
      'vault-auto-lock-minutes': '15', 'session-timeout': '30',
    });
    vi.setSystemTime(Date.now() + 8 * 60 * 60 * 1000);
    await act(async () => { window.dispatchEvent(new Event('mousedown')); });

    expect(lockVault.mock.calls).toEqual([['sign-out', { saveFirst: true }]]);
    expect(signOut).toHaveBeenCalledWith({ preserveOfflineData: true });
  });

  it('delegates voluntary modal sign-out to requestSignOut so unsent work warns before locking', async () => {
    const lockVault = vi.fn();
    const signOut = vi.fn(async () => {});
    const requestSignOut = vi.fn(async () => {});
    const { result } = render({ isEncryptionSetup: true, isUnlocked: true, lockVault, signOut, requestSignOut });

    await act(async () => { await result.current.handleSessionSignOut(); });

    expect(requestSignOut).toHaveBeenCalledOnce();
    expect(lockVault).not.toHaveBeenCalled();
    expect(signOut).not.toHaveBeenCalled();
  });
});
