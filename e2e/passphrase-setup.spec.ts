import type { Page, Route } from '@playwright/test';
import { test, expect, typeTwoWords, E2E_CREDENTIALS_CONFIGURED, TEST_USER } from './fixtures';

/**
 * Item 27 — account setup, in a real browser with real Argon2id.
 *
 * A fresh account needs a confirmed email, and the E2E fixtures have no inbox.
 * So this signs in as the shared test account and then plays its `account_vaults`
 * row inside the browser: the account starts with no row and empty `user_metadata`,
 * as a new one would, and every write the app makes lands in that in-browser copy.
 * **The real account's vault is never read or written:** no request for that table,
 * and no `PUT /auth/v1/user`, is forwarded. Note, tag
 * and membership writes are blocked too, so the starter notes, encrypted under a
 * key the real account does not hold, never reach the shared database.
 *
 * What this does not cover, and why:
 * - Sign-up and email confirmation. The fixtures have no inbox.
 * - The setup write landing on a real Supabase server, and the starter notes
 *   syncing. Both would orphan data on the shared account. The write itself is
 *   covered against a fake server in `src/contexts/EncryptionContext.setup.test.tsx`.
 *
 * Skips without E2E credentials.
 */

type VaultData = Record<string, unknown>;

interface FakeServer {
  row: { user_id: string; data: VaultData; revision: number } | null;
  /** Every write to the row the app made, in order. */
  writes: VaultData[];
}

async function playVaultServer(page: Page): Promise<FakeServer> {
  const fake: FakeServer = { row: null, writes: [] };

  let userId = '';
  let metadata: Record<string, unknown> = {};
  const asNewAccount = (user: Record<string, unknown>) => {
    userId = user.id as string;
    return { ...user, user_metadata: metadata };
  };

  // Sign-in and token refresh: the session's user has no key in its metadata.
  await page.route(/\/auth\/v1\/token(\?|$)/, async (route: Route) => {
    const response = await route.fetch();
    const body = await response.json();
    if (body?.user) body.user = asNewAccount(body.user);
    await route.fulfill({ response, json: body });
  });

  await page.route(/\/auth\/v1\/user(\?|$)/, async (route: Route) => {
    if (route.request().method() !== 'GET') {
      // The marker a finished setup leaves for old clients. Kept here, never forwarded.
      metadata = { ...metadata, ...route.request().postDataJSON().data };
      await route.fulfill({ json: { id: userId, aud: 'authenticated', user_metadata: metadata, app_metadata: {}, created_at: '2026-01-01T00:00:00Z' } });
      return;
    }
    const response = await route.fetch();
    await route.fulfill({ response, json: asNewAccount(await response.json()) });
  });

  // Never forwarded: the shared account keeps its own vault.
  await page.route(/\/rest\/v1\/account_vaults(\?|$)/, async (route: Route) => {
    const request = route.request();
    if (request.method() !== 'GET') {
      const { data, revision = 1 } = request.postDataJSON() as { data: VaultData; revision?: number };
      fake.writes.push(data);
      fake.row = { user_id: userId, data, revision };
    }
    const wantsObject = (request.headers()['accept'] ?? '').includes('vnd.pgrst.object');
    await route.fulfill({ json: wantsObject ? fake.row : fake.row ? [fake.row] : [] });
  });

  // No note, tag or membership write leaves the browser.
  await page.route(/\/rest\/v1\/(notes|tags|note_tags)(\?|$|\/)/, async (route: Route) => {
    if (route.request().method() === 'GET' || route.request().method() === 'HEAD') {
      await route.continue();
      return;
    }
    await route.abort('blockedbyclient');
  });

  return fake;
}

async function signIn(page: Page) {
  await page.goto('/');
  await page.getByRole('button', { name: /sign in/i }).click();
  await expect(page.getByRole('dialog')).toBeVisible();
  await page.getByLabel(/^email$/i).fill(TEST_USER.email);
  await page.getByLabel(/^password$/i).fill(TEST_USER.password);
  await page.locator('form').getByRole('button', { name: /sign in/i }).click();
}

const stepOne = (page: Page) => page.getByRole('heading', { name: 'Save your passphrase', exact: true });

const OWN = 'a quiet harbour 42';
async function chooseOwn(page: Page) {
  const own = page.getByRole('button', { name: 'Type my own instead' });
  if (await own.isVisible()) await own.click();
  await page.getByLabel('Passphrase', { exact: true }).fill(OWN);
  await page.getByLabel('Confirm passphrase', { exact: true }).fill(OWN);
  await page.getByRole('button', { name: 'Continue', exact: true }).click();
}

test.describe('Passphrase setup', () => {
  test.use({ storageState: { cookies: [], origins: [] } });
  test.skip(!E2E_CREDENTIALS_CONFIGURED, 'E2E credentials not configured. Set E2E_TEST_EMAIL, E2E_TEST_PASSWORD and E2E_TEST_PASSPHRASE');

  // A request still open when the browser closes fails a test that has passed. Leave the app
  // first: with the routes gone, a late write would reach the shared account.
  test.afterEach(async ({ page }) => {
    await page.goto('about:blank');
    await page.unrouteAll({ behavior: 'ignoreErrors' });
  });

  test('the suggested passphrase: two words typed back, one write with no recovery key, and the library', async ({ page }) => {
    test.setTimeout(120_000);
    const fake = await playVaultServer(page);
    await signIn(page);
    await expect(stepOne(page)).toBeVisible({ timeout: 20_000 });
    const passphrase = await typeTwoWords(page);
    expect(fake.writes).toHaveLength(0);
    await page.getByRole('button', { name: 'Open my notes', exact: true }).click();
    await expect(page.getByTestId('library-view')).toBeVisible({ timeout: 30_000 });
    expect(fake.writes).toHaveLength(1);
    expect(fake.row?.data.vault).not.toHaveProperty('recoveryWrap');
    expect(JSON.stringify(fake.writes)).not.toContain(passphrase);

    await page.evaluate(() => sessionStorage.clear());
    await page.reload();
    await page.getByLabel('Passphrase', { exact: true }).fill(passphrase);
    await page.getByRole('button', { name: 'Unlock', exact: true }).click();
    await expect(page.getByTestId('library-view')).toBeVisible({ timeout: 30_000 });
    await expect(page.getByTestId('recovery-key')).toHaveCount(0);
  });

  test('own passphrase and a recovery key; an interruption before the key is saved changes nothing', async ({ page, browserName }) => {
    test.setTimeout(180_000);

    const fake = await playVaultServer(page);
    await signIn(page);

    // Step 1: a generated passphrase is the default.
    await expect(stepOne(page)).toBeVisible({ timeout: 20_000 });
    await expect(page.getByText('Step 1 of 2')).toBeVisible();
    const firstSuggestion = (await page.getByTestId('suggested-passphrase').textContent())?.trim() ?? '';
    expect(firstSuggestion).toMatch(/^[a-z]{3,8}(-[a-z]{3,8}){5}$/);
    await expect(page.getByRole('checkbox')).toHaveCount(0);

    if (browserName === 'chromium') {
      await page.context().grantPermissions(['clipboard-read', 'clipboard-write']);
      await page.getByRole('button', { name: 'Copy', exact: true }).click();
      await expect(page.getByRole('button', { name: 'Copied', exact: true })).toBeVisible();
      expect(await page.evaluate(() => navigator.clipboard.readText())).toBe(firstSuggestion);
    }

    // Step 2 for an own passphrase: the recovery key, with no way past it.
    await chooseOwn(page);
    await expect(page.getByTestId('recovery-key')).toBeVisible({ timeout: 30_000 });
    await expect(page.getByText('Step 2 of 2')).toBeVisible();
    await expect(page.getByRole('button', { name: /not now|skip/i })).toHaveCount(0);
    expect(fake.writes).toHaveLength(0);

    // Interruption: the tab goes away before the key is saved. Nothing was
    // written, so the next load starts the setup again at step 1.
    await page.reload();
    await expect(stepOne(page)).toBeVisible({ timeout: 20_000 });
    expect(fake.writes).toHaveLength(0);
    expect((await page.getByTestId('suggested-passphrase').textContent())?.trim()).not.toBe(firstSuggestion);

    // Back from step 2 returns to step 1, not forward.
    await chooseOwn(page);
    await expect(page.getByTestId('recovery-key')).toBeVisible({ timeout: 30_000 });
    await page.getByRole('button', { name: 'Back', exact: true }).click();
    await expect(page.getByText('Step 1 of 2')).toBeVisible();

    await page.getByRole('button', { name: 'Continue', exact: true }).click();
    const shown = page.getByTestId('recovery-key');
    await expect(shown).toBeVisible({ timeout: 30_000 });
    const recoveryKey = (await shown.textContent())?.trim() ?? '';
    expect(recoveryKey).toMatch(/^([A-Z2-7]{4}-){12}[A-Z2-7]{4}$/);

    await page.getByRole('button', { name: 'I’ve saved it' }).click();
    const save = page.getByRole('button', { name: 'Save recovery key' });
    await expect(save).toBeDisabled();
    await page.getByLabel('Recovery key', { exact: true }).fill(recoveryKey);
    await save.click();

    await expect(page.getByTestId('library-view')).toBeVisible({ timeout: 30_000 });
    expect(fake.writes).toHaveLength(1);
    const vault = fake.row?.data.vault as { recoveryWrap?: { recoveryVersion: number }; keyCheck?: string } | undefined;
    expect(fake.row?.data.encryption_salt).toEqual(expect.any(String));
    expect(vault?.keyCheck).toEqual(expect.any(String));
    expect(vault?.recoveryWrap?.recoveryVersion).toBe(1);
    const written = JSON.stringify(fake.writes);
    expect(written).not.toContain(OWN);
    expect(written).not.toContain(recoveryKey);


    // The next sign-in: a fresh tab session asks for the passphrase, and it
    // opens the vault. No offer follows.
    await page.evaluate(() => sessionStorage.clear());
    await page.reload();
    await expect(page.getByRole('heading', { name: 'Unlock your notes', exact: true })).toBeVisible({ timeout: 20_000 });
    await page.getByLabel('Passphrase', { exact: true }).fill(OWN);
    await page.getByRole('button', { name: 'Unlock', exact: true }).click();
    await expect(page.getByTestId('library-view')).toBeVisible({ timeout: 30_000 });
    await expect(page.getByRole('heading', { name: 'Make a recovery key' })).toHaveCount(0);
    await expect(stepOne(page)).toHaveCount(0);
    expect(fake.writes).toHaveLength(1);
  });
});
