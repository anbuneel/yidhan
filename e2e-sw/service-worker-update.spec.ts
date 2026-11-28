/**
 * Service worker update guard.
 *
 * This exists because the app once shipped `registerType: 'prompt'` while
 * nothing ever posted the SKIP_WAITING message that mode requires. New workers
 * installed, parked in `waiting`, and stayed there — browsers kept serving
 * whichever shell they first precached, for months, and clients ran old code
 * against a migrated database. Nothing caught it: unit tests do not run a
 * service worker, and the main e2e suite runs against the dev server, which
 * does not produce one.
 *
 * So this drives the real production build in a real browser: install a
 * worker, deploy a new version while the tab stays open, and assert the client
 * actually moves to it. Run with `npm run e2e:sw`.
 *
 * The two versions come from one build — a deploy is simulated by changing
 * index.html and its precache revision, which is exactly what a real deploy
 * does — so the test never mutates tracked source.
 */

import { test, expect, type Page } from '@playwright/test';
import type { Server } from 'node:http';
import { cp, mkdtemp, readFile, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { buildForProduction, repoRoot, startStaticServer } from './productionBuild';

/**
 * The precache revision v2's index.html is stamped with. Both the patch below and the
 * assertion that the client moved read it, because "did the new build take over?" is
 * exactly "is this revision the one being served?".
 */
const V2_REVISION = 'f'.repeat(32);

/**
 * Errors from a navigation that another navigation (autoUpdate's own reload) cut
 * short. Anything else is a real failure and is rethrown.
 */
const CUT_SHORT_NAVIGATION =
  /net::ERR_ABORTED|interrupted by another navigation|Execution context was destroyed|frame was detached/i;

function ignoreCutShortNavigation(error: unknown): void {
  if (error instanceof Error && CUT_SHORT_NAVIGATION.test(error.message)) return;
  throw error;
}

/** The v2 marker count; 0 while a navigation tears the page down under the query. */
async function markerCount(page: Page): Promise<number> {
  try {
    return await page.locator('#sw-smoke-marker').count();
  } catch (error) {
    ignoreCutShortNavigation(error);
    return 0;
  }
}

test.describe('service worker updates', () => {
  test.describe.configure({ mode: 'serial' });

  let workspace = '';
  let server: Server | undefined;
  let baseURL = '';
  const servedDir = { current: '' };

  test.beforeAll(async () => {
    workspace = await mkdtemp(path.join(tmpdir(), 'yidhan-sw-'));

    buildForProduction();

    const v1 = path.join(workspace, 'v1');
    const v2 = path.join(workspace, 'v2');
    await cp(path.join(repoRoot, 'dist'), v1, { recursive: true });
    await cp(path.join(repoRoot, 'dist'), v2, { recursive: true });

    // Simulate the next deploy: index.html changes, and its precache revision
    // changes with it. That is what makes the browser see a new worker.
    const markup = await readFile(path.join(v2, 'index.html'), 'utf8');
    await writeFile(
      path.join(v2, 'index.html'),
      markup.replace('<body>', '<body><div id="sw-smoke-marker">v2</div>', 1)
    );

    const worker = await readFile(path.join(v2, 'sw.js'), 'utf8');
    const bumped = worker.replace(
      /(\{url:"index\.html",revision:")[0-9a-f]+(")/,
      `$1${V2_REVISION}$2`
    );
    expect(bumped, 'index.html precache revision should be patchable').not.toBe(worker);
    await writeFile(path.join(v2, 'sw.js'), bumped);

    servedDir.current = v1;
    const started = await startStaticServer(servedDir);
    server = started.server;
    baseURL = `http://127.0.0.1:${started.port}`;
  });

  test.afterAll(async () => {
    server?.close();
    if (workspace) await rm(workspace, { recursive: true, force: true });
  });

  test('a client on an old build moves to a new one', async ({ page }) => {
    await page.goto(baseURL, { waitUntil: 'networkidle' });
    await page.evaluate(() => navigator.serviceWorker.ready);
    await page.reload({ waitUntil: 'networkidle' });

    await expect
      .poll(() => page.evaluate(() => !!navigator.serviceWorker.controller))
      .toBe(true);
    await expect(page.locator('#sw-smoke-marker')).toHaveCount(0);

    // Deploy, without the tab ever closing.
    servedDir.current = path.join(workspace, 'v2');

    // The periodic check in serviceWorkerUpdates.ts does exactly this for a
    // long-lived tab, which browsers otherwise only do on navigation.
    await page.evaluate(async () => {
      const registration = await navigator.serviceWorker.getRegistration();
      await registration?.update();
    });

    // The regression this guards: under `prompt` the new worker parks in `waiting`
    // forever, because nothing in the running (old) page can release it.
    //
    // Asking only "is `waiting` empty?" does not guard it. That is true *before* the
    // update is found and while the new worker is still `installing`, so the poll
    // resolves on its first tick and the reload below races an install that has not
    // finished — whichever finishes first decides whether the test passes. It held
    // only while installing happened to beat the next line; 12 KiB more precache was
    // enough to lose that race.
    //
    // So wait for the outcome instead: v2's revision precached, and nothing left
    // installing or waiting. Under `prompt` this never arrives, which is the point.
    // The page reloads itself when the new worker claims it, so an evaluate can be
    // torn down mid-flight — that is progress, not failure, and polls again.
    await expect
      .poll(
        () => page.evaluate(async ([revision]) => {
          const registration = await navigator.serviceWorker.getRegistration();
          if (registration?.installing) return 'installing';
          if (registration?.waiting) return 'waiting';
          for (const name of await caches.keys()) {
            const cache = await caches.open(name);
            for (const request of await cache.keys()) {
              if (request.url.includes(revision)) return 'live';
            }
          }
          return 'old build';
        }, [V2_REVISION]).catch(() => 'reloading'),
        { message: 'new worker should activate itself, not wait for the page' }
      )
      .toBe('live');

    // 'live' is true from `activating`. autoUpdate's registerSW then reloads the page
    // itself on `activated` (vite-plugin-pwa, client/build/register.js), which can land
    // on top of a reload started here and abort it (net::ERR_ABORTED). So look for v2
    // first, reload only when it is not there yet, and treat a navigation that was cut
    // short as one more try. Any other error fails the test. This still proves the
    // move: a reload under a worker parked in `waiting` serves v1 again, so under
    // `prompt` the marker never appears and the poll times out.
    await expect
      .poll(
        async () => {
          const shown = await markerCount(page);
          if (shown > 0) return shown;
          await page.reload({ waitUntil: 'load' }).catch(ignoreCutShortNavigation);
          return markerCount(page);
        },
        { message: 'the client should end up on the new build', timeout: 15000 }
      )
      .toBe(1);

    // Tolerating aborted reloads above must not hide a reload loop, which the
    // cooldown-guarded reload exists to prevent. Once on v2, the page stays put.
    let navigations = 0;
    const countNavigation = (frame: import('@playwright/test').Frame) => {
      if (frame === page.mainFrame()) navigations++;
    };
    page.on('framenavigated', countNavigation);
    await page.waitForTimeout(3000);
    page.off('framenavigated', countNavigation);
    expect(navigations, 'the page should not reload again once on the new build').toBe(0);
    await expect(page.locator('#sw-smoke-marker')).toHaveCount(1);
  });

  /**
   * The other thing the worker must not do. `navigateFallback` answers every
   * navigation with index.html so the app opens offline, and `/.well-known/` holds a
   * real file (security.txt) that a navigation must reach on the network. This is the
   * denylist's job, and only a real worker can show it doing that job.
   */
  test('a navigation to .well-known reaches the file, not the app shell', async ({ page }) => {
    await page.goto(baseURL, { waitUntil: 'networkidle' });
    await page.evaluate(() => navigator.serviceWorker.ready);
    await page.reload({ waitUntil: 'networkidle' });
    await expect
      .poll(() => page.evaluate(() => !!navigator.serviceWorker.controller))
      .toBe(true);

    const response = await page.goto(`${baseURL}/.well-known/security.txt`, {
      waitUntil: 'load',
    });

    expect(response?.status()).toBe(200);
    expect(response?.headers()['content-type']).toMatch(/text\/plain/);
    await expect(page.locator('#root')).toHaveCount(0);
    expect(await page.evaluate(() => document.body.innerText)).toMatch(/^Contact: mailto:/m);
  });

  // Item 155: the same denylist job for the sitemap, which is not precached.
  test('a navigation to sitemap.xml reaches the file, not the app shell', async ({ page }) => {
    await page.goto(baseURL, { waitUntil: 'networkidle' });
    await page.evaluate(() => navigator.serviceWorker.ready);
    await page.reload({ waitUntil: 'networkidle' });
    await expect
      .poll(() => page.evaluate(() => !!navigator.serviceWorker.controller))
      .toBe(true);

    const response = await page.goto(`${baseURL}/sitemap.xml`, { waitUntil: 'load' });

    expect(response?.status()).toBe(200);
    expect(response?.headers()['content-type']).toMatch(/xml/);
    await expect(page.locator('#root')).toHaveCount(0);
    expect(await response?.text()).toContain('<urlset');
  });

  test('the built worker activates without being told to', async ({ page }) => {
    await page.goto(baseURL, { waitUntil: 'networkidle' });

    const source = await page.evaluate(async () => {
      const response = await fetch('/sw.js', { cache: 'no-store' });
      return response.text();
    });

    // Under `registerType: 'prompt'` skipWaiting() appears only inside a
    // message handler, so this assertion is what separates the two modes.
    expect(source, 'sw.js should call skipWaiting() unconditionally').toMatch(
      /self\.skipWaiting\(\)/
    );
    expect(source).toContain('clientsClaim()');
  });
});
