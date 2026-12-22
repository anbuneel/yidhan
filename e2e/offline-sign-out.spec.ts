import type { BrowserContext, Page } from '@playwright/test';
import { test, expect } from '@playwright/test';

/**
 * Signing out with no server ends the session on this device, in every tab.
 *
 * It plants a placeholder session and drops every Supabase request, so nothing leaves
 * the browser and no account is needed. The page stays able to load the app's own files:
 * the dev server has no service worker to serve them offline.
 */
const SUPABASE_URL = process.env.VITE_SUPABASE_URL || 'https://placeholder.invalid';
const SESSION_KEY = `sb-${new URL(SUPABASE_URL).hostname.split('.')[0]}-auth-token`;

const encode = (value: object) => Buffer.from(JSON.stringify(value)).toString('base64url');

function storedSession(): string {
  const id = '00000000-0000-4000-8000-000000000402';
  const expiresAt = Math.floor(Date.now() / 1000) + 24 * 3600;
  return JSON.stringify({
    access_token: `${encode({ alg: 'HS256', typ: 'JWT' })}.${encode({ sub: id, exp: expiresAt, session_id: 'e2e' })}.signature`,
    refresh_token: 'placeholder-refresh',
    token_type: 'bearer',
    expires_in: 24 * 3600,
    expires_at: expiresAt,
    user: {
      id, aud: 'authenticated', role: 'authenticated', email: 'offline@example.invalid',
      app_metadata: { provider: 'email', providers: ['email'] }, user_metadata: {},
      created_at: '2026-01-01T00:00:00Z', updated_at: '2026-01-01T00:00:00Z',
    },
  });
}

async function openSignedIn(context: BrowserContext, page: Page) {
  await context.route(`${new URL(SUPABASE_URL).origin}/**`, (route) => route.abort('internetdisconnected'));
  await page.goto('/privacy');
  await page.evaluate(([key, value]) => localStorage.setItem(key, value), [SESSION_KEY, storedSession()] as const);
}

const stored = (page: Page) => page.evaluate((key) => localStorage.getItem(key), SESSION_KEY);
const accountButton = (page: Page) => page.getByRole('button', { name: /account|profile/i });

for (const onLine of [false, true]) {
  test(`signs out in both tabs when the server cannot be reached (browser says ${onLine ? 'online' : 'offline'})`, async ({ context, page }) => {
    await openSignedIn(context, page);
    if (!onLine) {
      await context.addInitScript(() => Object.defineProperty(Navigator.prototype, 'onLine', { get: () => false }));
    }
    await page.goto('/support');
    const other = await context.newPage();
    await other.goto('/support');
    await expect(accountButton(other)).toBeVisible();

    await accountButton(page).click();
    await page.getByRole('menuitem', { name: 'Sign out' }).click();

    await expect(accountButton(page)).toHaveCount(0);
    await expect(accountButton(other)).toHaveCount(0);
    expect(await stored(page)).toBeNull();

    await page.reload();
    await expect(page.getByRole('button', { name: 'Sign in' }).first()).toBeVisible();
    await expect(accountButton(page)).toHaveCount(0);
  });
}
