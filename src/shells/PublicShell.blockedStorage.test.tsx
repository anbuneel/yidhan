import { act, render, renderHook, screen } from '@testing-library/react';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { PublicShell } from './PublicShell';
import { useAppTheme } from '../hooks/useAppTheme';
import { useInstallPrompt } from '../hooks/useInstallPrompt';

// A browser set to block site data throws on the `localStorage` property itself, before
// any method is called. Safari's old private mode threw on writes only.
const original = Object.getOwnPropertyDescriptor(window, 'localStorage')!;
const blocked = () => { throw new DOMException('The operation is insecure.', 'SecurityError'); };

describe.each([
  ['the browser blocks site data', () => Object.defineProperty(window, 'localStorage', { configurable: true, get: blocked })],
  ['the browser refuses writes', () => {
    const real = window.localStorage;
    Object.defineProperty(window, 'localStorage', {
      configurable: true,
      value: { getItem: (key: string) => real.getItem(key), setItem: blocked, removeItem: blocked },
    });
  }],
])('when %s', (_name, block) => {
  beforeEach(() => {
    vi.mocked(window.matchMedia).mockImplementation(
      (query: string) => ({
        matches: query === '(prefers-color-scheme: light)',
        media: query,
        addEventListener: () => {},
        removeEventListener: () => {},
      }) as unknown as MediaQueryList,
    );
    block();
  });

  afterEach(() => {
    Object.defineProperty(window, 'localStorage', original);
    window.localStorage.clear();
    window.history.replaceState(null, '', '/');
    document.documentElement.removeAttribute('data-theme');
    vi.restoreAllMocks();
  });

  it('the landing page still renders, in the device theme', async () => {
    window.history.replaceState(null, '', '/');
    render(<PublicShell onStartApp={vi.fn()} />);
    expect(await screen.findAllByRole('button', { name: /^try writing$/i })).not.toHaveLength(0);
    expect(document.documentElement.getAttribute('data-theme')).toBe('light');
  });

  it('a public page still renders', async () => {
    window.history.replaceState(null, '', '/privacy');
    render(<PublicShell onStartApp={vi.fn()} />);
    expect(await screen.findAllByRole('heading', { name: /privacy/i }, { timeout: 5000 })).not.toHaveLength(0);
  });

  it('the theme still changes, for this visit only', () => {
    const { result } = renderHook(() => useAppTheme());
    act(() => result.current.toggleTheme());
    expect(result.current.theme).toBe('dark');
    expect(document.documentElement.getAttribute('data-theme')).toBe('dark');
  });

  it('counting a note and dismissing the install prompt still work', () => {
    const { result } = renderHook(() => useInstallPrompt());
    act(() => {
      result.current.trackNoteCreated();
      result.current.dismissPrompt();
      result.current.dismissIOSGuide();
    });
    expect(result.current.shouldShowPrompt).toBe(false);
  });
});
