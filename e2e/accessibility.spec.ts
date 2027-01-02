import { typeTwoWords } from './fixtures';
import AxeBuilder from '@axe-core/playwright';
import type { Page, Route, TestInfo } from '@playwright/test';
import { test, expect } from '@playwright/test';
import { mkdirSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';

/**
 * Item 160 — a one-time accessibility pass on the rendered app. Tagged @a11y.
 *
 * axe-core (WCAG 2.0/2.1/2.2 A and AA rules) on six screens: the landing page, the
 * library, the editor, the unlock screen, the passphrase setup and
 * Settings. Each runs in both themes (Light and Dark), at 100% and
 * 200% zoom, with `prefers-reduced-motion: reduce`.
 *
 * **200% zoom** is a 640×360 CSS viewport at deviceScaleFactor 2: what Chrome does
 * at 200% on a 1280×720 window. The layout viewport halves, `devicePixelRatio`
 * doubles and media queries respond, so the app lays out exactly as it would for a
 * reader who zoomed. CSS `zoom` on the root does none of that: breakpoints keep
 * matching the desktop width, so it would test a layout nobody sees.
 *
 * **No server.** The library and editor are the Practice Space (`/demo`), which
 * needs no account. Setup, unlock and Settings need a session, so this plants a
 * placeholder one in localStorage and answers every Supabase request inside the
 * browser: auth, `account_vaults` and the other REST tables. Nothing is forwarded, so a
 * run with real `VITE_SUPABASE_*` values still never reaches that server. The setup
 * runs for real (Argon2id in wasm), which gives the unlock screen and Settings a
 * real vault to open.
 *
 * In CI (roadmap item 67): it runs with `npm run e2e`, in the chromium project only,
 * because it sets its own viewport. A new violation fails the `e2e` job. Alone:
 *   npx playwright test e2e/accessibility.spec.ts --project=chromium
 * `A11Y_AUDIT=0` skips it.
 * Set `A11Y_REPORT_DIR` to also write each scan's violations as JSON.
 */

const AUDIT = process.env.A11Y_AUDIT !== '0';
const REPORT_DIR = process.env.A11Y_REPORT_DIR;
const WCAG_TAGS = ['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa', 'wcag22aa'];

const SUPABASE_URL = process.env.VITE_SUPABASE_URL || 'https://placeholder.invalid';
const SUPABASE_ORIGIN = new URL(SUPABASE_URL).origin;
const STORAGE_KEY = `sb-${new URL(SUPABASE_URL).hostname.split('.')[0]}-auth-token`;

const THEMES = [
  { name: 'Light', value: 'light' },
  { name: 'Dark', value: 'dark' },
] as const;

const ZOOMS = [
  { name: '100%', viewport: { width: 1280, height: 720 }, deviceScaleFactor: 1 },
  { name: '200%', viewport: { width: 640, height: 360 }, deviceScaleFactor: 2 },
] as const;

interface Finding {
  rule: string;
  impact: string | null | undefined;
  help: string;
  nodes: number;
  targets: string[];
  html: string[];
}

/** Scan the page; return violations rather than fail, so one run reports everything. */
async function scan(page: Page, testInfo: TestInfo, screen: string, label: string): Promise<Finding[]> {
  // Reduced motion collapses transitions to 0.01ms, but React may still be settling.
  await page.waitForTimeout(150);
  const results = await new AxeBuilder({ page }).withTags(WCAG_TAGS).analyze();
  const findings = results.violations.map((v) => ({
    rule: v.id,
    impact: v.impact,
    help: v.help,
    nodes: v.nodes.length,
    targets: v.nodes.map((n) => {
      // Contrast failures carry the colours and ratio; worth keeping for the fix.
      const data = n.any[0]?.data as { fgColor?: string; bgColor?: string; contrastRatio?: number } | undefined;
      const colours = data?.fgColor ? ` [${data.fgColor} on ${data.bgColor}: ${data.contrastRatio}]` : '';
      return `${n.target.join(' ')}${colours}`;
    }),
    html: v.nodes.map((n) => n.html.slice(0, 200)),
  }));
  const name = `${label} · ${screen}`;
  await testInfo.attach(`${name}.json`, {
    body: JSON.stringify(findings, null, 2),
    contentType: 'application/json',
  });
  if (REPORT_DIR) {
    mkdirSync(REPORT_DIR, { recursive: true });
    const file = name.replace(/[^a-z0-9%]+/gi, '_');
    writeFileSync(join(REPORT_DIR, `${file}.json`), JSON.stringify({ screen, label, findings }, null, 2));
    if (findings.length > 0) {
      await page.screenshot({ path: join(REPORT_DIR, `${file}.png`), fullPage: true });
    }
  }
  return findings;
}

function writeMotion(label: string, group: string, motion: Record<string, string[]>) {
  if (!REPORT_DIR) return;
  mkdirSync(REPORT_DIR, { recursive: true });
  writeFileSync(join(REPORT_DIR, `motion_${label.replace(/[^a-z0-9%]+/gi, '_')}_${group}.txt`), JSON.stringify(motion, null, 2));
}

/**
 * CSS animations and transitions still running once reduced motion has had its say.
 * Web Animations only: motion driven from JavaScript frame by frame (react-spring in
 * the mobile bottom sheet) does not appear in `getAnimations()`.
 */
async function runningAnimations(page: Page): Promise<string[]> {
  // Guard the guard: a misplaced option once left reduced motion off without a sound.
  expect(await page.evaluate(() => matchMedia('(prefers-reduced-motion: reduce)').matches)).toBe(true);
  await page.waitForTimeout(100);
  return page.evaluate(() =>
    document
      .getAnimations()
      // Reduced motion collapses durations to 0.01ms, so one can still be caught in
      // the frame it starts. What must not survive is real motion: anything longer.
      .filter((a) => a.playState === 'running' && Number(a.effect?.getComputedTiming().activeDuration ?? 0) > 1)
      .map((a) => {
        const target = (a.effect as KeyframeEffect | null)?.target as Element | null;
        const name = (a as CSSAnimation).animationName ?? (a as CSSTransition).transitionProperty ?? 'script';
        return `${name} on ${target?.tagName.toLowerCase() ?? '?'}.${target?.className ?? ''}`;
      })
  );
}

function fakeJwt(sub: string): string {
  const encode = (value: object) => Buffer.from(JSON.stringify(value)).toString('base64url');
  const exp = Math.floor(Date.now() / 1000) + 24 * 3600;
  return `${encode({ alg: 'HS256', typ: 'JWT' })}.${encode({ sub, exp, role: 'authenticated', aud: 'authenticated' })}.signature`;
}

/** From step 1 of setup to the library, with the suggested passphrase. */
async function finishSuggestedSetup(page: Page, screenshotPath?: string) {
  await typeTwoWords(page);
  if (screenshotPath) await page.screenshot({ path: screenshotPath });
  await page.getByRole('button', { name: 'Open my notes', exact: true }).click();
  await expect(page.getByTestId('library-view')).toBeVisible({ timeout: 20_000 });
}

/**
 * A placeholder account: a stored session plus a Supabase that lives in the page.
 * The account starts with no vault, as a new one would, so the app opens the setup.
 */
async function playSupabase(page: Page) {
  const userId = '00000000-0000-4000-8000-000000000160';
  let row: { user_id: string; data: Record<string, unknown>; revision: number } | null = null;
  // Rows the app wrote. A sync deletes a synced note the server does not list, so a server
  // that accepts a note and then lists none empties the library during the test.
  const tables = new Map<string, Record<string, unknown>[]>();
  const user = () => ({
    id: userId,
    aud: 'authenticated',
    role: 'authenticated',
    email: 'a11y@example.invalid',
    email_confirmed_at: '2026-01-01T00:00:00Z',
    app_metadata: { provider: 'email', providers: ['email'] },
    user_metadata: {},
    created_at: '2026-01-01T00:00:00Z',
    updated_at: '2026-01-01T00:00:00Z',
  });
  const session = () => ({
    access_token: fakeJwt(userId),
    refresh_token: 'placeholder-refresh',
    token_type: 'bearer',
    expires_in: 24 * 3600,
    expires_at: Math.floor(Date.now() / 1000) + 24 * 3600,
    user: user(),
  });

  await page.addInitScript(
    ([key, value]) => {
      if (!window.localStorage.getItem(key)) window.localStorage.setItem(key, value);
    },
    [STORAGE_KEY, JSON.stringify(session())] as const
  );

  await page.route(`${SUPABASE_ORIGIN}/**`, async (route: Route) => {
    const request = route.request();
    const url = new URL(request.url());
    const method = request.method();

    if (url.pathname.startsWith('/auth/v1/user')) {
      await route.fulfill({ json: user() });
      return;
    }
    if (url.pathname.startsWith('/auth/v1/token')) {
      await route.fulfill({ json: session() });
      return;
    }
    if (url.pathname.startsWith('/auth/v1/logout')) {
      await route.fulfill({ status: 204, body: '' });
      return;
    }
    if (url.pathname.startsWith('/auth/v1/')) {
      await route.fulfill({ json: {} });
      return;
    }
    if (url.pathname.startsWith('/rest/v1/')) {
      const wantsObject = (request.headers()['accept'] ?? '').includes('vnd.pgrst.object');
      if (url.pathname === '/rest/v1/schema_version') {
        await route.fulfill({ json: wantsObject ? { version: 2 } : [{ version: 2 }] });
        return;
      }
      if (url.pathname === '/rest/v1/account_vaults') {
        if (method !== 'GET') {
          const { data, revision = 1 } = request.postDataJSON();
          row = { user_id: userId, data, revision };
        }
        await route.fulfill({ json: wantsObject ? row : row ? [row] : [] });
        return;
      }
      const stored = tables.get(url.pathname) ?? [];
      const matches = (candidate: Record<string, unknown>) =>
        [...url.searchParams].every(([column, filter]) => {
          if (['select', 'columns', 'order', 'offset', 'limit'].includes(column)) return true;
          if (filter.startsWith('eq.')) return String(candidate[column]) === filter.slice(3);
          if (filter.startsWith('gt.')) return String(candidate[column]) > filter.slice(3);
          return false; // Only the faded-note queries use others, and nothing here is faded.
        });
      const now = new Date().toISOString();
      let rows = stored.filter(matches);
      if (method === 'POST') {
        rows = [request.postDataJSON()].flat().map((body) => ({
          user_id: userId, created_at: now, updated_at: now, deleted_at: null, ...body,
        }));
        tables.set(url.pathname, [...stored, ...rows]);
      } else if (method === 'PATCH') {
        for (const match of rows) Object.assign(match, request.postDataJSON(), { updated_at: now });
      } else if (method === 'DELETE') {
        tables.set(url.pathname, stored.filter((candidate) => !matches(candidate)));
      }
      await route.fulfill({
        status: method === 'POST' ? 201 : 200,
        json: wantsObject ? rows[0] ?? null : rows,
        headers: { 'content-range': `*/${rows.length}` },
      });
      return;
    }
    // Realtime, storage, functions: nothing to say.
    await route.abort('blockedbyclient');
  });
}

for (const theme of THEMES) {
  for (const zoom of ZOOMS) {
    const label = `${theme.name} ${zoom.name}`;

    test.describe(`Accessibility · ${label} @a11y`, () => {
      test.skip(!AUDIT, 'A11Y_AUDIT=0 skips the accessibility pass.');
      test.use({
        viewport: zoom.viewport,
        deviceScaleFactor: zoom.deviceScaleFactor,
        // Not a top-level option: `reducedMotion` only takes effect as a context option.
        contextOptions: { reducedMotion: 'reduce' },
        colorScheme: theme.value,
        storageState: { cookies: [], origins: [] },
      });

      test.beforeEach(async ({ page }, testInfo) => {
        test.skip(testInfo.project.name !== 'chromium', 'The accessibility pass sets its own viewport.');
        await page.addInitScript((value) => window.localStorage.setItem('yidhan-theme', value), theme.value);
      });

      test('landing, library and editor', async ({ page }, testInfo) => {
        const all: Record<string, Finding[]> = {};
        const motion: Record<string, string[]> = {};

        await page.goto('/');
        await expect(page.getByRole('button', { name: /^try writing$/i }).first()).toBeVisible();
        all.landing = await scan(page, testInfo, 'landing', label);
        motion.landing = await runningAnimations(page);

        await page.goto('/compare');
        await expect(page.getByRole('table')).toBeVisible();
        await page.locator('summary', { hasText: 'Notion' }).click();
        all.compare = await scan(page, testInfo, 'compare', label);
        motion.compare = await runningAnimations(page);

        await page.goto('/demo');
        await expect(page.getByTestId('library-view')).toBeVisible();
        all.library = await scan(page, testInfo, 'library', label);
        motion.library = await runningAnimations(page);

        // The optional list view (roadmap item 30): the same checks on rows.
        await page.getByRole('button', { name: 'Show notes as list' }).click();
        await expect(page.locator('.note-row').first()).toBeVisible();
        all.libraryList = await scan(page, testInfo, 'library-list', label);
        motion.libraryList = await runningAnimations(page);
        await page.getByRole('button', { name: 'Show notes as cards' }).click();

        await page.goto('/demo/new');
        await expect(page.getByTestId('note-editor')).toBeVisible();
        await page.getByPlaceholder(/untitled/i).fill('A title');
        all.editor = await scan(page, testInfo, 'editor', label);
        motion.editor = await runningAnimations(page);

        writeMotion(label, 'public', motion);
        expect.soft(motion, 'animations left running under reduced motion').toEqual({ landing: [], compare: [], library: [], libraryList: [], editor: [] });
        expect(all).toEqual({ landing: [], compare: [], library: [], libraryList: [], editor: [] });
      });

      test('setup, unlock and settings', async ({ page }, testInfo) => {
        test.setTimeout(180_000);
        const all: Record<string, Finding[]> = {};
        const motion: Record<string, string[]> = {};
        await playSupabase(page);

        await page.goto('/');
        await expect(page.getByRole('heading', { name: 'Save your passphrase', exact: true })).toBeVisible({ timeout: 20_000 });
        all['setup step 1'] = await scan(page, testInfo, 'setup step 1', label);
        motion['setup step 1'] = await runningAnimations(page);

        await page.getByRole('button', { name: 'Continue', exact: true }).click();
        await expect(page.getByRole('heading', { name: 'Check your copy' })).toBeVisible({ timeout: 30_000 });
        all['setup step 2'] = await scan(page, testInfo, 'setup step 2', label);

        // The other route: a passphrase of the writer's own, and its recovery key.
        await page.getByRole('button', { name: 'Show the words again' }).click();
        await expect(page.getByRole('heading', { name: 'Save your passphrase' })).toBeFocused();
        await page.getByRole('button', { name: 'Type my own instead' }).click();
        await page.getByLabel('Passphrase', { exact: true }).fill('a quiet harbour 42');
        await page.getByLabel('Confirm passphrase', { exact: true }).fill('a quiet harbour 42');
        all['setup own passphrase'] = await scan(page, testInfo, 'setup own passphrase', label);
        await page.getByRole('button', { name: 'Continue', exact: true }).click();
        const shown = page.getByTestId('recovery-key');
        await expect(shown).toBeVisible({ timeout: 30_000 });
        all['setup recovery key'] = await scan(page, testInfo, 'setup recovery key', label);
        const recoveryKey = (await shown.textContent())?.trim() ?? '';
        await page.getByRole('button', { name: 'I’ve saved it' }).click();
        await page.getByLabel('Recovery key', { exact: true }).fill(recoveryKey);
        all['setup recovery key confirm'] = await scan(page, testInfo, 'setup recovery key confirm', label);
        await page.getByRole('button', { name: 'Save recovery key' }).click();
        await expect(page.getByTestId('library-view')).toBeVisible({ timeout: 20_000 });

        await page.getByTestId('avatar-button').click();
        await page.getByRole('menuitem', { name: /settings/i }).click();
        const dialog = page.getByRole('dialog');
        await expect(dialog).toBeVisible();
        all['settings profile'] = await scan(page, testInfo, 'settings profile', label);
        motion.settings = await runningAnimations(page);
        await dialog.getByRole('tab', { name: 'Password', exact: true }).click();
        all['settings password'] = await scan(page, testInfo, 'settings password', label);
        await dialog.getByRole('tab', { name: 'Security', exact: true }).click();
        all['settings security'] = await scan(page, testInfo, 'settings security', label);

        // What axe cannot see: Tab stays in the open dialog, and Escape closes it.
        for (let i = 0; i < 25; i++) {
          await page.keyboard.press('Tab');
          expect(await dialog.evaluate((el) => el.contains(document.activeElement)), `Tab ${i + 1} left Settings`).toBe(true);
        }
        await page.keyboard.press('Escape');
        await expect(dialog).toBeHidden();

        // A new tab session: the vault asks for the passphrase.
        await page.evaluate(() => sessionStorage.clear());
        await page.reload();
        await expect(page.getByRole('heading', { name: 'Unlock your notes', exact: true })).toBeVisible({ timeout: 20_000 });
        all.unlock = await scan(page, testInfo, 'unlock', label);
        motion.unlock = await runningAnimations(page);

        writeMotion(label, 'account', motion);
        expect.soft(motion, 'animations left running under reduced motion').toEqual({
          'setup step 1': [],
          settings: [],
          unlock: [],
        });
        expect(Object.fromEntries(Object.entries(all).filter(([, f]) => f.length > 0))).toEqual({});
      });
    });
  }
}

/**
 * Roadmap item 30 in the signed-in library, which the Practice Space specs cannot
 * reach: the View choice is offered there too, and remembered under the account.
 */
test.describe('Signed-in list view', () => {
  test.use({ viewport: { width: 1280, height: 800 }, storageState: { cookies: [], origins: [] } });

  test('offers the View choice and stores it under the account', async ({ page }, testInfo) => {
    test.skip(testInfo.project.name !== 'chromium', 'One project is enough for the wiring.');
    test.setTimeout(120_000);
    await playSupabase(page);

    await page.goto('/');
    await expect(page.getByRole('heading', { name: 'Save your passphrase', exact: true })).toBeVisible({ timeout: 20_000 });
    await finishSuggestedSetup(page);

    // A new account starts with its starter notes, one of them pinned.
    await expect(page.getByRole('button', { name: /^Open note:/ }).first()).toBeVisible();

    await expect(page.getByRole('group', { name: 'Group chapters by' })).toBeVisible();
    await expect(page.getByRole('button', { name: 'Show notes as cards' })).toHaveAttribute('aria-pressed', 'true');
    await page.getByRole('button', { name: 'Show notes as list' }).click();
    await expect(page.locator('#chapter-pinned .note-row svg.pinned-mark')).toBeVisible();
    await expect(page.locator('.note-card')).toHaveCount(0);
    const rowCount = await page.locator('.note-row').count();
    expect(rowCount).toBeGreaterThanOrEqual(2);
    await page.screenshot({ path: testInfo.outputPath('signed-in-list.png') });

    // Leaving a note and coming back keeps the list.
    await page.locator('.note-row').first().getByRole('button', { name: /^Open note:/ }).click();
    await expect(page.getByTestId('note-editor')).toBeVisible();
    await page.getByRole('button', { name: 'Notes', exact: true }).click();
    await expect(page.locator('.note-row')).toHaveCount(rowCount);

    const stored = await page.evaluate(() =>
      Object.entries(window.localStorage).filter(([key]) => key.endsWith('-library-view'))
    );
    expect(stored).toEqual([['yidhan-00000000-0000-4000-8000-000000000160-library-view', 'list']]);
  });
});

/** The recovery-key reminder, on an account set up with the suggested passphrase alone. */
test.describe('Recovery-key reminder', () => {
  test.use({ storageState: { cookies: [], origins: [] } });

  test('waits for five notes, opens the kit, and "Not now" ends it', async ({ page }, testInfo) => {
    test.setTimeout(120_000);
    await playSupabase(page);
    await page.goto('/');
    await expect(page.getByRole('heading', { name: 'Save your passphrase', exact: true })).toBeVisible({ timeout: 20_000 });
    await page.screenshot({ path: testInfo.outputPath('setup-1.png') });
    await finishSuggestedSetup(page, testInfo.outputPath('setup-2.png'));
    const reminder = page.getByTestId('recovery-key-reminder');

    for (let i = 1; i <= 3; i++) {
      await expect(reminder).toHaveCount(0);
      await page.goto('/n/new');
      await expect(page.getByTestId('note-editor')).toBeVisible({ timeout: 20_000 });
      await page.getByPlaceholder(/untitled/i).fill(`Note ${i}`);
      // Never over the editor.
      await expect(reminder).toHaveCount(0);
      await expect(page.getByText(/^(Saved here|Synced)$/).first()).toBeVisible({ timeout: 15_000 });
      await page.goto('/');
      await expect(page.getByTestId('library-view')).toBeVisible({ timeout: 20_000 });
    }
    await expect(reminder).toBeVisible();
    expect(await scan(page, testInfo, 'recovery-reminder', 'Light 100%')).toEqual([]);
    await page.screenshot({ path: testInfo.outputPath('reminder.png') });

    await reminder.getByRole('button', { name: 'Make a recovery key' }).click();
    await expect(page.getByTestId('recovery-key')).toBeVisible({ timeout: 15_000 });
    // A stray key must not make a note behind the screen.
    await page.keyboard.press('n');
    await page.waitForTimeout(500);
    await expect(page).toHaveURL(/\/$/);
    await page.getByRole('button', { name: 'Not now', exact: true }).click();
    await expect(reminder).toBeVisible();

    await reminder.getByRole('button', { name: 'Not now' }).click();
    await expect(reminder).toHaveCount(0);
    await page.reload();
    await expect(page.getByTestId('library-view')).toBeVisible({ timeout: 20_000 });
    await expect(reminder).toHaveCount(0);
  });
});

/** Item 136: a failed read of the vault row must never look like a new account. */
test.describe('Account that cannot be read', () => {
  test.use({ viewport: { width: 1280, height: 800 }, storageState: { cookies: [], origins: [] } });

  test('says so instead of offering a setup, and recovers with Try again', async ({ page }, testInfo) => {
    test.skip(testInfo.project.name !== 'chromium', 'One project is enough for the wiring.');
    await playSupabase(page);
    const vaultRow = /\/rest\/v1\/account_vaults/;
    await page.route(vaultRow, (route) => route.abort('connectionfailed'));

    await page.goto('/');
    await expect(page.getByRole('heading', { name: 'Could not reach your account.' })).toBeVisible({ timeout: 20_000 });
    await expect(page.getByRole('heading', { name: 'Save your passphrase', exact: true })).toHaveCount(0);
    expect(await scan(page, testInfo, 'account-unavailable', 'Light 100%')).toEqual([]);
    if (REPORT_DIR) await page.screenshot({ path: join(REPORT_DIR, 'account-unavailable.png') });

    await page.unroute(vaultRow);
    await page.getByRole('button', { name: 'Try again' }).click();
    await expect(page.getByRole('heading', { name: 'Save your passphrase', exact: true })).toBeVisible({ timeout: 20_000 });
  });
});
