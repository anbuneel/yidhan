import { Suspense, type ComponentType } from 'react';
import { act, render, screen } from '@testing-library/react';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { ErrorBoundary } from '../components/ErrorBoundary';
import { lazyWithRetry } from './lazyWithRetry';
import * as updateRecovery from './updateRecovery';

const Screen: ComponentType = () => <div data-testid="screen" />;
const cssError = new Error('Unable to preload CSS for /assets/AppShell-abc123.css');
const safariError = new TypeError("'text/html' is not a valid JavaScript MIME type.");
const missingChunk = new TypeError('Failed to fetch dynamically imported module: /assets/App.js');

function show(importFn: () => Promise<{ default: ComponentType }>) {
  const Lazy = lazyWithRetry(importFn);
  render(
    <ErrorBoundary onReload={() => {}}>
      <Suspense fallback={<div data-testid="loading" />}><Lazy /></Suspense>
    </ErrorBoundary>
  );
}
const wait = (ms: number) => act(async () => { await vi.advanceTimersByTimeAsync(ms); });

describe('lazyWithRetry', () => {
  let online = true;
  let reload: ReturnType<typeof vi.spyOn>;

  beforeEach(() => {
    vi.useFakeTimers();
    online = true;
    vi.spyOn(navigator, 'onLine', 'get').mockImplementation(() => online);
    vi.spyOn(console, 'error').mockImplementation(() => {});
    vi.spyOn(console, 'log').mockImplementation(() => {});
    reload = vi.spyOn(updateRecovery, 'reloadForUpdatedApp').mockReturnValue(true);
  });
  afterEach(() => {
    vi.useRealTimers();
    vi.restoreAllMocks();
  });

  // Vite skips a stylesheet it has already asked for, so a second import can succeed
  // and show the screen without its styles.
  it('reloads for a missing stylesheet and never shows the screen unstyled', async () => {
    const load = vi.fn().mockRejectedValueOnce(cssError).mockResolvedValue({ default: Screen });
    show(load);
    await wait(2000);
    expect(reload).toHaveBeenCalledTimes(1);
    expect(load).toHaveBeenCalledTimes(1);
    expect(screen.queryByTestId('screen')).toBeNull();
    expect(screen.getByTestId('loading')).toBeInTheDocument();
  });

  it.each([['Safari given a page for a script', safariError], ['a missing script', missingChunk]])(
    'retries once, then reloads, for %s',
    async (_name, error) => {
      const load = vi.fn().mockRejectedValue(error);
      show(load);
      await wait(0);
      expect(reload).not.toHaveBeenCalled();
      await wait(1000);
      expect(load).toHaveBeenCalledTimes(2);
      expect(reload).toHaveBeenCalledTimes(1);
      expect(screen.getByTestId('loading')).toBeInTheDocument();
    }
  );

  it('does not reload when the retry works', async () => {
    show(vi.fn().mockRejectedValueOnce(safariError).mockResolvedValue({ default: Screen }));
    await wait(1000);
    expect(screen.getByTestId('screen')).toBeInTheDocument();
    expect(reload).not.toHaveBeenCalled();
  });

  it.each([['a stylesheet', cssError], ['a script', missingChunk]])(
    'shows the error screen when a reload has just been tried for %s',
    async (_name, error) => {
      reload.mockReturnValue(false);
      show(vi.fn().mockRejectedValue(error));
      await wait(1000);
      expect(screen.queryByTestId('loading')).toBeNull();
      expect(screen.queryByTestId('screen')).toBeNull();
    }
  );

  // Waiting for a reload offline would leave the reader on the loading screen for good.
  it('gives up while offline, so the error screen can offer a retry', async () => {
    online = false;
    show(vi.fn().mockRejectedValue(missingChunk));
    await wait(1000);
    expect(screen.queryByTestId('loading')).toBeNull();
  });

  it('neither retries nor reloads for an error in the screen itself', async () => {
    const load = vi.fn().mockRejectedValue(new Error('Cannot read properties of undefined'));
    show(load);
    await wait(2000);
    expect(load).toHaveBeenCalledTimes(1);
    expect(reload).not.toHaveBeenCalled();
  });
});
