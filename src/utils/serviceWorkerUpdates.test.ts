import { describe, it, expect, vi, beforeEach, afterEach } from 'vitest';
import {
  activateWaitingUpdate,
  registerServiceWorker,
  removeLegacyRuntimeCaches,
  resetServiceWorkerRegistrationForTests,
} from './serviceWorkerUpdates';
import { heldSaves, resetHeldSaves } from '../stores/heldSaves';

describe('serviceWorkerUpdates', () => {
  beforeEach(() => {
    resetServiceWorkerRegistrationForTests();
    vi.clearAllMocks();
  });

  it('registers at once when the page has already loaded', async () => {
    const applyUpdate = vi.fn().mockResolvedValue(undefined);
    const registrar = vi.fn().mockReturnValue(applyUpdate);

    const registered = await registerServiceWorker({ registrar });

    expect(registered).toBe(true);
    expect(registrar).toHaveBeenCalledTimes(1);
    expect(registrar.mock.calls[0][0]).toMatchObject({ immediate: true });
  });

  it('registers only once even if called again', async () => {
    const registrar = vi.fn().mockReturnValue(vi.fn());

    await registerServiceWorker({ registrar });
    await registerServiceWorker({ registrar });

    expect(registrar).toHaveBeenCalledTimes(1);
  });

  it('forwards the need-refresh signal to the caller', async () => {
    const onNeedRefresh = vi.fn();
    let captured: (() => void) | undefined;
    const registrar = vi.fn().mockImplementation((options) => {
      captured = options.onNeedRefresh;
      return vi.fn();
    });

    await registerServiceWorker({ registrar, onNeedRefresh });
    captured?.();

    expect(onNeedRefresh).toHaveBeenCalledTimes(1);
  });

  it('hands over to the waiting worker without reloading', async () => {
    const applyUpdate = vi.fn().mockResolvedValue(undefined);
    await registerServiceWorker({ registrar: vi.fn().mockReturnValue(applyUpdate) });

    const activated = await activateWaitingUpdate();

    expect(activated).toBe(true);
    // The caller owns the reload — reloading here would bypass the cooldown
    // that stops chunk-error recovery from looping.
    expect(applyUpdate).toHaveBeenCalledWith(false);
  });

  it('reports no activation when registration never happened', async () => {
    await expect(activateWaitingUpdate()).resolves.toBe(false);
  });

  it('reports no activation when the worker rejects the handover', async () => {
    const applyUpdate = vi.fn().mockRejectedValue(new Error('no waiting worker'));
    await registerServiceWorker({ registrar: vi.fn().mockReturnValue(applyUpdate) });

    await expect(activateWaitingUpdate()).resolves.toBe(false);
  });

  describe('waiting for the load event', () => {
    let readyState: DocumentReadyState;

    beforeEach(() => {
      readyState = 'loading';
      vi.spyOn(document, 'readyState', 'get').mockImplementation(() => readyState);
    });

    afterEach(() => {
      vi.restoreAllMocks();
    });

    function fireLoad() {
      readyState = 'complete';
      window.dispatchEvent(new Event('load'));
    }

    it('does not register before the page has loaded', async () => {
      const registrar = vi.fn().mockReturnValue(vi.fn());

      const pending = registerServiceWorker({ registrar });
      await Promise.resolve();
      await Promise.resolve();

      expect(registrar).not.toHaveBeenCalled();

      fireLoad();
      await expect(pending).resolves.toBe(true);
      expect(registrar).toHaveBeenCalledTimes(1);
      expect(registrar.mock.calls[0][0]).toMatchObject({ immediate: true });
    });

    it('registers once when called again while waiting for load', async () => {
      const registrar = vi.fn().mockReturnValue(vi.fn());

      const first = registerServiceWorker({ registrar });
      const second = registerServiceWorker({ registrar });
      fireLoad();

      await expect(Promise.all([first, second])).resolves.toEqual([true, true]);
      expect(registrar).toHaveBeenCalledTimes(1);
    });

    it('has no update to hand over until registration has happened', async () => {
      const applyUpdate = vi.fn().mockResolvedValue(undefined);
      const pending = registerServiceWorker({ registrar: vi.fn().mockReturnValue(applyUpdate) });

      await expect(activateWaitingUpdate()).resolves.toBe(false);

      fireLoad();
      await pending;
      await expect(activateWaitingUpdate()).resolves.toBe(true);
    });

    it('ignores load events after the first registration', async () => {
      const registrar = vi.fn().mockReturnValue(vi.fn());
      const pending = registerServiceWorker({ registrar });
      fireLoad();
      await pending;

      window.dispatchEvent(new Event('load'));
      await registerServiceWorker({ registrar });

      expect(registrar).toHaveBeenCalledTimes(1);
    });
  });

  describe('a new worker taking control', () => {
    let visibility: DocumentVisibilityState;
    let reload: ReturnType<typeof vi.fn>;
    let needReload: () => void;

    beforeEach(async () => {
      resetHeldSaves();
      visibility = 'visible';
      vi.spyOn(document, 'visibilityState', 'get').mockImplementation(() => visibility);
      reload = vi.fn();
      const registrar = vi.fn().mockImplementation((options) => {
        needReload = options.onNeedReload;
        return vi.fn();
      });
      await registerServiceWorker({ registrar, reload });
    });

    afterEach(() => {
      vi.restoreAllMocks();
      resetHeldSaves();
    });

    async function hide() {
      visibility = 'hidden';
      document.dispatchEvent(new Event('visibilitychange'));
      await new Promise((resolve) => setTimeout(resolve, 0));
    }

    it('does not reload a page the reader is looking at', async () => {
      needReload();
      await new Promise((resolve) => setTimeout(resolve, 0));

      expect(reload).not.toHaveBeenCalled();
    });

    it('reloads once, the next time the page is hidden', async () => {
      needReload();
      await hide();
      expect(reload).toHaveBeenCalledTimes(1);

      visibility = 'visible';
      document.dispatchEvent(new Event('visibilitychange'));
      await hide();
      expect(reload).toHaveBeenCalledTimes(1);
    });

    it('reloads at once when the worker takes control of a hidden page', async () => {
      visibility = 'hidden';
      needReload();
      await new Promise((resolve) => setTimeout(resolve, 0));

      expect(reload).toHaveBeenCalledTimes(1);
    });

    it('does not reload on hide when no new worker took control', async () => {
      await hide();

      expect(reload).not.toHaveBeenCalled();
    });

    it('does not reload while an Editor is open', async () => {
      const unregister = heldSaves.registerFlusher(async () => true);
      needReload();
      await hide();
      expect(reload).not.toHaveBeenCalled();

      // The Editor closes; the next hide reloads.
      unregister();
      visibility = 'visible';
      document.dispatchEvent(new Event('visibilitychange'));
      await hide();
      expect(reload).toHaveBeenCalledTimes(1);
    });

    it('does not reload while a held save is waiting for Retry or Copy', async () => {
      heldSaves.hold({
        key: 'editor-1', noteId: 'n1', title: 't', content: 'words',
        baseTitle: '', baseContent: '', attemptedAt: 0, detail: '',
      }, heldSaves.session());
      needReload();
      await hide();

      expect(reload).not.toHaveBeenCalled();
    });

    it('waits for a running save before reloading', async () => {
      let finish!: () => void;
      heldSaves.trackSave(new Promise<void>((resolve) => { finish = resolve; }));
      needReload();
      await hide();
      expect(reload).not.toHaveBeenCalled();

      finish();
      await vi.waitFor(() => expect(reload).toHaveBeenCalledTimes(1));
    });

    it('does not reload if the reader came back while a save was finishing', async () => {
      let finish!: () => void;
      heldSaves.trackSave(new Promise<void>((resolve) => { finish = resolve; }));
      needReload();
      await hide();

      visibility = 'visible';
      finish();
      await new Promise((resolve) => setTimeout(resolve, 0));
      await new Promise((resolve) => setTimeout(resolve, 0));

      expect(reload).not.toHaveBeenCalled();
    });
  });

  describe('scheduled update checks', () => {
    const MINUTE_MS = 60 * 1000;
    let visibility: DocumentVisibilityState;
    let update: ReturnType<typeof vi.fn>;
    let onRegisteredSW:
      | ((swUrl: string, registration: ServiceWorkerRegistration | undefined) => void)
      | undefined;

    beforeEach(async () => {
      vi.useFakeTimers();
      vi.setSystemTime(new Date('2027-01-02T00:00:00Z'));
      visibility = 'visible';
      vi.spyOn(document, 'visibilityState', 'get').mockImplementation(() => visibility);
      update = vi.fn().mockResolvedValue(undefined);
      onRegisteredSW = undefined;

      const registrar = vi.fn().mockImplementation((options) => {
        onRegisteredSW = options.onRegisteredSW;
        return vi.fn();
      });

      await registerServiceWorker({ registrar });
    });

    afterEach(() => {
      resetServiceWorkerRegistrationForTests();
      vi.useRealTimers();
      vi.restoreAllMocks();
    });

    function registerWithMockSW(): void {
      onRegisteredSW?.('/sw.js', { update } as unknown as ServiceWorkerRegistration);
    }

    function setVisibility(next: DocumentVisibilityState): void {
      visibility = next;
      document.dispatchEvent(new Event('visibilitychange'));
    }

    it('does not re-fetch /sw.js on repeated tab switches within the cooldown', () => {
      registerWithMockSW();

      // 20 tab switches across 10 minutes after registration stay inside the 15-minute cooldown.
      for (let i = 0; i < 20; i++) {
        setVisibility('hidden');
        vi.advanceTimersByTime(30 * 1000);
        setVisibility('visible');
      }

      // Still just shy of 15 minutes (14m 59s elapsed total).
      setVisibility('hidden');
      vi.advanceTimersByTime(4 * MINUTE_MS + 59 * 1000);
      setVisibility('visible');

      expect(update).not.toHaveBeenCalled();
    });

    it('checks for updates when returning to the tab after the cooldown and re-arms the cooldown', () => {
      registerWithMockSW();

      setVisibility('hidden');
      vi.advanceTimersByTime(15 * MINUTE_MS);
      setVisibility('visible');
      expect(update).toHaveBeenCalledTimes(1);

      // Rapid switches over the next 14 minutes stay throttled.
      for (let i = 0; i < 5; i++) {
        setVisibility('hidden');
        vi.advanceTimersByTime(2 * MINUTE_MS);
        setVisibility('visible');
      }
      expect(update).toHaveBeenCalledTimes(1);

      // After another 15 minutes from the last check, visibility triggers again.
      setVisibility('hidden');
      vi.advanceTimersByTime(5 * MINUTE_MS);
      setVisibility('visible');
      expect(update).toHaveBeenCalledTimes(2);
    });

    it('does not check when the tab becomes hidden even after the cooldown', () => {
      registerWithMockSW();

      vi.advanceTimersByTime(20 * MINUTE_MS);
      setVisibility('hidden');
      expect(update).not.toHaveBeenCalled();

      // Returning to visible checks right away; the hidden event did not consume the cooldown.
      setVisibility('visible');
      expect(update).toHaveBeenCalledTimes(1);
    });

    it('keeps the 60-minute periodic check intact and resets the visibility cooldown', () => {
      registerWithMockSW();

      // Visibility check at 50 minutes.
      setVisibility('hidden');
      vi.advanceTimersByTime(50 * MINUTE_MS);
      setVisibility('visible');
      expect(update).toHaveBeenCalledTimes(1);

      // Periodic 60-minute check still fires 10 minutes later while visible.
      vi.advanceTimersByTime(10 * MINUTE_MS);
      expect(update).toHaveBeenCalledTimes(2);

      // A tab switch right after the periodic check does not duplicate it.
      setVisibility('hidden');
      vi.advanceTimersByTime(5 * MINUTE_MS);
      setVisibility('visible');
      expect(update).toHaveBeenCalledTimes(2);

      // Once 15 minutes pass after the periodic check, visibility triggers again.
      setVisibility('hidden');
      vi.advanceTimersByTime(10 * MINUTE_MS);
      setVisibility('visible');
      expect(update).toHaveBeenCalledTimes(3);
    });

    it('does not reset the visibility cooldown when a periodic check is skipped while hidden', () => {
      registerWithMockSW();

      setVisibility('hidden');
      // 60-minute interval fires while hidden and must be skipped without consuming cooldown.
      vi.advanceTimersByTime(60 * MINUTE_MS);
      expect(update).not.toHaveBeenCalled();

      // Returning 1 minute later checks immediately.
      vi.advanceTimersByTime(MINUTE_MS);
      setVisibility('visible');
      expect(update).toHaveBeenCalledTimes(1);
    });

    it('swallows a rejected update check, avoids offline tab-switch spam, and retries after cooldown', async () => {
      update.mockRejectedValueOnce(new TypeError('Failed to fetch')).mockResolvedValue(undefined);
      registerWithMockSW();

      setVisibility('hidden');
      vi.advanceTimersByTime(15 * MINUTE_MS);
      setVisibility('visible');
      await Promise.resolve();
      expect(update).toHaveBeenCalledTimes(1);

      // Switching tabs repeatedly while offline does not spam failing update checks.
      for (let i = 0; i < 5; i++) {
        setVisibility('hidden');
        vi.advanceTimersByTime(2 * MINUTE_MS);
        setVisibility('visible');
      }
      expect(update).toHaveBeenCalledTimes(1);

      // Once the cooldown elapses, the next return retries cleanly.
      setVisibility('hidden');
      vi.advanceTimersByTime(5 * MINUTE_MS);
      setVisibility('visible');
      await Promise.resolve();
      expect(update).toHaveBeenCalledTimes(2);
    });

    it('recovers instead of wedging when the system clock moves backwards', () => {
      const startTime = Date.now();
      registerWithMockSW();

      setVisibility('hidden');
      vi.setSystemTime(startTime - 60 * MINUTE_MS);
      setVisibility('visible');
      expect(update).toHaveBeenCalledTimes(1);

      // Cooldown re-arms from the adjusted clock.
      setVisibility('hidden');
      vi.advanceTimersByTime(MINUTE_MS);
      setVisibility('visible');
      expect(update).toHaveBeenCalledTimes(1);
    });

    it('is a no-op when registration is undefined', () => {
      onRegisteredSW?.('/sw.js', undefined);

      setVisibility('hidden');
      vi.advanceTimersByTime(60 * MINUTE_MS);
      setVisibility('visible');

      expect(update).not.toHaveBeenCalled();
    });
  });

  describe('removeLegacyRuntimeCaches', () => {
    afterEach(() => {
      vi.unstubAllGlobals();
    });

    it('deletes the retired Google Fonts runtime caches and reports which existed', async () => {
      const present = new Set(['google-fonts-cache']);
      const cacheDelete = vi.fn(async (name: string) => present.delete(name));
      vi.stubGlobal('caches', { delete: cacheDelete });

      const removed = await removeLegacyRuntimeCaches();

      expect(cacheDelete).toHaveBeenCalledWith('google-fonts-cache');
      expect(cacheDelete).toHaveBeenCalledWith('gstatic-fonts-cache');
      expect(removed).toEqual(['google-fonts-cache']);
    });

    it('is a no-op where Cache Storage is unavailable or refuses', async () => {
      vi.stubGlobal('caches', undefined);
      expect(await removeLegacyRuntimeCaches()).toEqual([]);

      vi.stubGlobal('caches', { delete: vi.fn().mockRejectedValue(new Error('SecurityError')) });
      expect(await removeLegacyRuntimeCaches()).toEqual([]);
    });
  });
});
