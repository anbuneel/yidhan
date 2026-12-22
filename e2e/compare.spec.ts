import { test, expect } from '@playwright/test';

/** `/compare`: the comparison page in a real browser, where the layout and the router are real. */
test.describe('Compare', () => {
  test('opens from the landing footer without a reload, and Back returns', async ({ page }) => {
    await page.goto('/');
    await page.evaluate(() => Object.assign(window, { sameDocument: true }));
    await page.getByRole('button', { name: 'Compare', exact: true }).click();
    await expect(page.getByRole('heading', { level: 1, name: 'Compare note and writing apps' })).toBeVisible();

    // Choices replace the address, so one Back leaves the page however many were made.
    await page.getByRole('checkbox', { name: 'Tables' }).check();
    await page.getByRole('checkbox', { name: 'Images' }).check();
    await expect(page).toHaveURL(/\/compare#.*need=images,tables|\/compare#.*need=tables,images/);
    await page.goBack();
    await expect(page).toHaveURL(/\/$/);
    expect(await page.evaluate(() => 'sameDocument' in window)).toBe(true);
  });

  test('a reload keeps the comparison', async ({ page }) => {
    await page.goto('/compare#apps=yidhan,notion&need=e2ee');
    await page.reload();
    await expect(page.getByRole('checkbox', { name: /^Notion/ })).toBeChecked();
    await expect(page.getByRole('checkbox', { name: /^Obsidian/ })).not.toBeChecked();
  });

  test('the page itself never scrolls sideways, even with every app picked', async ({ page }) => {
    await page.goto('/compare');
    for (const box of await page.locator('.compare-apps input').all()) await box.check();
    const overflow = await page.evaluate(
      () => document.documentElement.scrollWidth - document.documentElement.clientWidth
    );
    expect(overflow).toBeLessThanOrEqual(0);
  });
});
