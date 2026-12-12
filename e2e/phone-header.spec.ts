import { test, expect, type Browser } from '@playwright/test';

/**
 * The editor header on a 390px phone. Below 640px the Notes back action takes the
 * logo's place, and it and the "Saved here" pill share one row with the header's
 * buttons. Runs without an account, in the Practice Space.
 *
 * Two contexts: a phone (overlay scrollbars, the real case) and a desktop browser at
 * the same width, whose classic scrollbar takes 8px more from the row.
 */

async function measure(browser: Browser, theme: 'light' | 'dark', isMobile: boolean) {
  const context = await browser.newContext({ viewport: { width: 390, height: 844 }, isMobile, hasTouch: isMobile });
  await context.addInitScript((t) => window.localStorage.setItem('yidhan-theme', t), theme);
  const page = await context.newPage();
  await page.goto('/demo/new');
  const editor = page.locator('.ProseMirror').first();
  await editor.click();
  await page.keyboard.type('Leave the morning unplanned.');
  const pill = page.locator('[data-save-status="saved"]');
  await expect(pill).toBeVisible({ timeout: 10_000 });
  const back = page.getByTestId('editor-header-back');
  await expect(back).toBeVisible();
  const [w, p] = await Promise.all([back.boundingBox(), pill.boundingBox()]);
  await context.close();
  return { back: w!, pill: p! };
}

for (const theme of ['light', 'dark'] as const) {
  test(`${theme}: on a 390px phone the save pill clears the Notes action`, async ({ browser }) => {
    const { back, pill } = await measure(browser, theme, true);
    expect(pill.x - (back.x + back.width), 'gap between Notes and pill, px').toBeGreaterThanOrEqual(8);
  });
}

test('at 390px with a desktop scrollbar the pill still does not overlap the Notes action', async ({ browser }) => {
  const { back, pill } = await measure(browser, 'light', false);
  expect(pill.x).toBeGreaterThanOrEqual(back.x + back.width);
});

/** Under 400px the header used to drop the separator and leave the last action 4px
 *  from the theme toggle. The separator stays, and the two buttons stay at least 8px
 *  apart. Delete is now in the Note actions menu, so that trigger is last. */
for (const width of [360, 390]) {
  test(`at ${width}px the last header action and the theme toggle stay clearly apart`, async ({ browser }) => {
    const context = await browser.newContext({ viewport: { width, height: 800 }, isMobile: true, hasTouch: true });
    const page = await context.newPage();
    await page.goto('/demo/new');
    await page.locator('.ProseMirror').first().click();
    await page.keyboard.type('A line.');
    const del = page.getByTestId('editor-header-actions').getByRole('button', { name: 'Note actions' });
    const toggle = page.getByRole('button', { name: 'Toggle theme' }).first();
    await expect(del).toBeVisible();
    await expect(page.getByTestId('header-actions-separator')).toBeVisible();
    const [d, t] = await Promise.all([del.boundingBox(), toggle.boundingBox()]);
    expect(t!.x - (d!.x + d!.width), 'gap between Note actions and theme toggle, px').toBeGreaterThanOrEqual(8);
    await context.close();
  });
}

/** The scroll-to-top button sat under the phone bottom toolbar. It now sits above it. */
test('on a 375px phone scroll-to-top sits above the bottom toolbar', async ({ browser }) => {
  const context = await browser.newContext({ viewport: { width: 375, height: 700 }, isMobile: true, hasTouch: true });
  const page = await context.newPage();
  await page.goto('/demo/new');
  await page.locator('.ProseMirror').first().click();
  for (let i = 0; i < 40; i++) await page.keyboard.press('Enter');
  await page.keyboard.type('The end.');
  await page.getByTestId('note-editor').evaluate((el) => {
    el.scrollTop = el.scrollHeight;
    el.dispatchEvent(new Event('scroll'));
  });
  const back = page.getByRole('button', { name: 'Scroll to top' });
  await expect(back).toBeVisible();
  const toolbar = page.locator('.editor-toolbar-bottom');
  await expect(toolbar).toBeVisible();
  const [b, t] = await Promise.all([back.boundingBox(), toolbar.boundingBox()]);
  expect(b!.y + b!.height, 'button bottom vs toolbar top, px').toBeLessThanOrEqual(t!.y);
  await context.close();
});
