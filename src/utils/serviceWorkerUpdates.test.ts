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
