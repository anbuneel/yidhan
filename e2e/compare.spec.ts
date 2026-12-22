import { test, expect } from '@playwright/test';

/** `/compare`: the comparison page in a real browser, where the layout and the router are real. */
test.describe('Compare', () => {
  test('opens from the landing footer without a reload, and Back returns', async ({ page }) => {
    await page.goto('/');
    await page.evaluate(() => Object.assign(window, { sameDocument: true }));
    await page.getByRole('button', { name: 'Compare', exact: true }).click();
    await expect(page.getByRole('heading', { level: 1, name: 'Compare note and writing apps' })).toBeVisible();
    await page.goBack();
    await expect(page).toHaveURL(/\/$/);
    expect(await page.evaluate(() => 'sameDocument' in window)).toBe(true);
  });

  test('the whole table fits the screen, phone included', async ({ page }) => {
    await page.goto('/compare');
    const table = page.getByRole('region', { name: 'Features and apps' });
    await expect(table).toBeVisible();
    expect(await table.evaluate((box) => box.scrollWidth - box.clientWidth)).toBeLessThanOrEqual(0);
    const overflow = await page.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth);
    expect(overflow).toBeLessThanOrEqual(0);
  });

  test('an app opens to its sources', async ({ page }) => {
    await page.goto('/compare');
    const source = page.getByRole('link', { name: 'Source for Notion, Tables' });
    await expect(source).toBeHidden();
    await page.locator('summary', { hasText: 'Notion' }).click();
    await expect(source).toBeVisible();
  });
});
