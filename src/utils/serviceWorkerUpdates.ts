/**
 * Service worker registration and update handling.
 *
 * History worth knowing before changing `registerType` in vite.config.ts:
 * the app previously used `registerType: 'prompt'` while nothing in the app
 * ever sent the SKIP_WAITING message that mode requires. New workers installed,
 * moved to `waiting`, and stayed there — browsers kept serving the precached
 * shell from whenever they first installed, for as long as that lasted. Clients
 * ran months-old code against a migrated database.
 *
 * `autoUpdate` is what rescues those clients: a waiting worker cannot be
 * activated by code the stale client is not running, so the worker has to
 * activate itself. The known cost is that activating mid-session can invalidate
 * the lazy chunk URLs the running page still expects; `lazyWithRetry` and the
 * `unhandledrejection` handler in main.tsx already recover from that with a
 * single cooldown-guarded reload.
 */

import { heldSaves } from '../stores/heldSaves';
import { whenPageLoaded } from './whenPageLoaded';

const UPDATE_CHECK_INTERVAL_MS = 60 * 60 * 1000;
const VISIBILITY_UPDATE_COOLDOWN_MS = 15 * 60 * 1000;

/**
 * Runtime caches from when fonts were fetched from Google Fonts. Fonts are
 * self-hosted and precached now, so no worker reads these; Workbox only cleans
 * up old precaches, not retired runtime caches, so the page drops them.
 */
const LEGACY_RUNTIME_CACHES = ['google-fonts-cache', 'gstatic-fonts-cache'];

export type UpdateApplier = (reloadPage?: boolean) => Promise<void>;

interface RegisterOptions {
  onNeedRefresh?: () => void;
  onNeedReload?: () => void;
  onRegisteredSW?: (swUrl: string, registration: ServiceWorkerRegistration | undefined) => void;
  immediate?: boolean;
}

type Registrar = (options: RegisterOptions) => UpdateApplier;

let applyUpdate: UpdateApplier | null = null;
let updateIntervalId: ReturnType<typeof setInterval> | null = null;
let updateVisibilityListener: (() => void) | null = null;

/**
 * Ask the browser to re-check for a new service worker.
 *
 * Browsers only check on navigation by default, and this app is a long-lived
 * single-page session — without a periodic nudge an open tab can miss a deploy
 * for its entire lifetime. Visibility-triggered checks use a cooldown so rapid
 * tab switching does not re-fetch `/sw.js` every time the reader returns.
 */
function scheduleUpdateChecks(registration: ServiceWorkerRegistration | undefined): void {
  if (!registration || updateIntervalId !== null) return;

  // Registration itself just checked /sw.js, so start the visibility cooldown from now.
  let lastUpdateCheckAt = Date.now();

  const checkForUpdate = () => {
    if (typeof document !== 'undefined' && document.visibilityState !== 'visible') return;
    lastUpdateCheckAt = Date.now();
    void registration.update().catch(() => {
      // A failed check is not actionable — the next one will retry.
    });
  };

  updateIntervalId = setInterval(checkForUpdate, UPDATE_CHECK_INTERVAL_MS);

  if (typeof document !== 'undefined') {
    updateVisibilityListener = () => {
      if (document.visibilityState !== 'visible') return;
      const elapsed = Date.now() - lastUpdateCheckAt;
      if (elapsed >= 0 && elapsed < VISIBILITY_UPDATE_COOLDOWN_MS) return;
      checkForUpdate();
    };
    document.addEventListener('visibilitychange', updateVisibilityListener);
  }
}

/** How long a hidden page waits for running saves before it gives up on this reload. */
const RELOAD_SAVE_DRAIN_MS = 2000;

let reloadPending = false;
let reloadListening = false;
let reloadPage: () => void = () => window.location.reload();

/**
 * True when reloading now loses nothing the reader can see or has written: the page
 * is hidden, no Editor is open (its save on hide may still be running), and no held
 * save is waiting for Retry or Copy. Held saves live in memory only.
 */
function canReloadQuietly(): boolean {
  return (
    document.visibilityState === 'hidden' &&
    !heldSaves.hasOpenEditors() &&
    heldSaves.getSnapshot().length === 0
  );
}

async function reloadIfQuiet(): Promise<void> {
  if (!reloadPending || !canReloadQuietly()) return;
  if (!(await heldSaves.drainSaves(RELOAD_SAVE_DRAIN_MS))) return;
  if (!reloadPending || !canReloadQuietly()) return;
  reloadPending = false;
  reloadPage();
}

/**
 * A new worker has taken control. vite-plugin-pwa's default here is an immediate
 * `window.location.reload()`, which reloaded the page a few seconds into the first
 * visit after every deploy: the reader watched the app boot twice, and a reload
 * mid-sentence would drop held saves. The page keeps running instead, and reloads
 * the next time it is hidden with nothing unsaved. Until then it runs the old code;
 * a lazy chunk the new worker no longer serves recovers through lazyWithRetry, as
 * it always has. A reader who closes the tab first gets the new code on the next
 * visit, from the new worker's precache.
 */
function reloadWhenQuiet(): void {
  reloadPending = true;
  if (!reloadListening && typeof document !== 'undefined') {
    reloadListening = true;
    document.addEventListener('visibilitychange', () => { void reloadIfQuiet(); });
  }
  void reloadIfQuiet();
}

let pendingRegistration: Promise<boolean> | null = null;

/**
 * Register the service worker after the page has loaded, and start update checks.
 *
 * Only the timing is deferred. `registerType` stays `'autoUpdate'` and registration
 * stays explicit here, so a waiting worker still activates itself. `immediate: true`
 * is kept: by the time it is passed the page has loaded, so it only stops Workbox
 * from waiting for a second `load` that has already happened.
 *
 * `registrar` is injectable so tests can exercise this without the
 * `virtual:pwa-register` module, which only exists under a Vite build.
 */
export function registerServiceWorker(
  options: { onNeedRefresh?: () => void; registrar?: Registrar; reload?: () => void } = {}
): Promise<boolean> {
  if (options.reload) reloadPage = options.reload;
  if (applyUpdate) return Promise.resolve(true);
  // A second call while the first waits for `load` must not register twice.
  if (pendingRegistration) return pendingRegistration;

  pendingRegistration = (async () => {
    try {
      let registrar = options.registrar;

      if (!registrar) {
        if (typeof navigator === 'undefined' || !('serviceWorker' in navigator)) return false;
      }

      // Waits before the import too, so `workbox-window` stays off the
      // before-load path.
      await whenPageLoaded();

      if (!registrar) {
        try {
          ({ registerSW: registrar } = await import('virtual:pwa-register'));
        } catch {
          // No service worker in this build (dev server, tests) — nothing to do.
          return false;
        }
      }

      applyUpdate = registrar({
        immediate: true,
        onNeedRefresh: options.onNeedRefresh,
        onNeedReload: reloadWhenQuiet,
        onRegisteredSW: (_swUrl, registration) => scheduleUpdateChecks(registration),
      });

      return true;
    } finally {
      pendingRegistration = null;
    }
  })();

  return pendingRegistration;
}

/**
 * Hand control to a waiting worker without reloading.
 *
 * Returns whether an applier was available. The caller owns the reload so the
 * cooldown in `reloadForUpdatedApp` stays the single gate on reload loops.
 */
export async function activateWaitingUpdate(): Promise<boolean> {
  if (!applyUpdate) return false;

  try {
    await applyUpdate(false);
    return true;
  } catch {
    return false;
  }
}

/**
 * Delete runtime caches the app no longer uses.
 *
 * Returns the names that were actually present and removed. Safe to call on
 * every load: deleting a cache that does not exist is a cheap no-op.
 */
export async function removeLegacyRuntimeCaches(): Promise<string[]> {
  if (typeof caches === 'undefined') return [];

  const removed = await Promise.all(
    LEGACY_RUNTIME_CACHES.map(async (name) => {
      try {
        return (await caches.delete(name)) ? name : null;
      } catch {
        return null;
      }
    })
  );

  return removed.filter((name): name is string => name !== null);
}

/** Test seam — drops the registration so each test starts clean. */
export function resetServiceWorkerRegistrationForTests(): void {
  applyUpdate = null;
  pendingRegistration = null;
  reloadPending = false;
  reloadPage = () => window.location.reload();
  if (updateIntervalId !== null) {
    clearInterval(updateIntervalId);
    updateIntervalId = null;
  }
  if (updateVisibilityListener !== null && typeof document !== 'undefined') {
    document.removeEventListener('visibilitychange', updateVisibilityListener);
    updateVisibilityListener = null;
  }
}
