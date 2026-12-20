import { expect, test, type Page } from '@playwright/test';

/** Focus mode, printing and the writing font, on the signed-out practice note. */
test.describe('writing experience', () => {
  test.use({ storageState: { cookies: [], origins: [] }, viewport: { width: 1440, height: 900 } });
  test.skip(({ isMobile }) => Boolean(isMobile), 'Widths here are desktop widths.');

  const body = (page: Page) => page.getByRole('textbox', { name: 'Note body' });
  const opacities = (page: Page) =>
    body(page).locator('p').evaluateAll((blocks) => blocks.map((block) => getComputedStyle(block).opacity));

  async function openNote(page: Page) {
    await page.goto('/demo/n/starter-opening');
    await expect(body(page)).toBeFocused();
  }

  test('focus mode runs the words across the window and dims the other paragraphs', async ({ page }) => {
    await openNote(page);
    const narrow = (await body(page).boundingBox())!.width;

    await page.keyboard.press('ControlOrMeta+Shift+F');
    await expect.poll(async () => (await body(page).boundingBox())!.width).toBeGreaterThan(1200);
    // One paragraph at full strength and every other one dimmed, once the fade ends.
    await expect.poll(async () => (await opacities(page)).sort()).toEqual(['0.35', '0.35', '1']);

    // With the caret in the title, nothing is dimmed.
    await page.getByRole('textbox', { name: 'Note title' }).focus();
    await expect.poll(async () => new Set(await opacities(page))).toEqual(new Set(['1']));

    await page.keyboard.press('ControlOrMeta+Shift+F');
    await expect.poll(async () => (await body(page).boundingBox())!.width).toBeLessThan(narrow + 1);
  });

  test('printing keeps the title and the words, at full strength, and drops the rest', async ({ page }) => {
    await openNote(page);
    await page.keyboard.press('ControlOrMeta+Shift+F');
    await page.emulateMedia({ media: 'print', colorScheme: 'dark' });

    await expect(page.locator('.editor-print-title')).toBeVisible();
    await expect(body(page)).toBeVisible();
    for (const hidden of ['.editor-sticky-zone', '.editor-metadata-row', '.focus-mode-indicator', 'footer', '.editor-title']) {
      await expect(page.locator(hidden).first()).toBeHidden();
    }
    await expect.poll(async () => new Set(await opacities(page))).toEqual(new Set(['1']));
    // Nothing clips the note to one screen.
    const overflow = await page.getByTestId('note-editor').evaluate((node) => getComputedStyle(node).overflowY);
    expect(overflow).toBe('visible');
  });

  test('Literata loads only when chosen', async ({ page }) => {
    const fetched: string[] = [];
    page.on('request', (request) => {
      if (/literata-.*latin/.test(request.url())) fetched.push(request.url());
    });
    await openNote(page);
    await page.evaluate(() => document.fonts.ready);
    expect(fetched).toEqual([]);

    await page.evaluate(() => localStorage.setItem('yidhan:editor:writing-font', 'literata'));
    // The practice address rewrites itself, so open the note again instead of reloading.
    await openNote(page);
    await expect(body(page)).toHaveCSS('font-family', /Literata Latin/);
    await expect.poll(() => fetched.length).toBeGreaterThan(0);
    await expect.poll(() => page.evaluate(() => document.fonts.check('16px "Literata Latin"'))).toBe(true);
  });

  // Everything on the editor page that is not the note body, with the family it computes to.
  const otherFamilies = (page: Page) =>
    page.evaluate(() => {
      const bodyEl = document.querySelector('.ProseMirror')!;
      const seen: Record<string, string> = {};
      for (const el of document.querySelectorAll<HTMLElement>('body *')) {
        if (bodyEl.contains(el) || !el.offsetParent || !el.textContent?.trim()) continue;
        if (el.closest('code, pre, kbd')) continue;
        seen[`${el.tagName.toLowerCase()}.${el.className}`] = getComputedStyle(el).fontFamily;
      }
      return seen;
    });

  for (const [font, family] of [
    ['mono', /Courier Prime/],
    ['literata', /Literata Latin/],
  ] as const) {
    test(`${font} changes the note body and nothing else, also after a remount`, async ({ page }) => {
      await openNote(page);
      const title = page.getByRole('textbox', { name: 'Note title' });
      await expect(body(page)).toHaveCSS('font-family', /^"?Piazzolla"?, /);
      const before = await otherFamilies(page);
      expect(Object.keys(before).length).toBeGreaterThan(5);

      await page.evaluate((value) => localStorage.setItem('yidhan:editor:writing-font', value), font);
      // The practice address rewrites itself, so open the note again instead of reloading.
      await openNote(page);
      await expect(body(page)).toHaveCSS('font-family', family);
      await expect(body(page).locator('p').first()).toHaveCSS('font-family', family);
      await expect(title).toHaveCSS('font-family', /^"?Piazzolla"?, /);
      expect(await otherFamilies(page)).toEqual(before);

      // The library never takes the writing font.
      await page.goto('/demo');
      await expect(page.getByTestId('library-view')).toBeVisible();
      const card = page.locator('.note-card').first();
      await expect(card).toBeVisible();
      // The card's words stay in the note face; the card itself is interface text.
      await expect(card.locator('h3')).toHaveCSS('font-family', /^"?Piazzolla"?, /);
      await expect(card).toHaveCSS('font-family', /^"?Commissioner"?, /);

      // Remount the editor from inside the app: open a note from the library.
      await card.click();
      await expect(body(page)).toBeVisible();
      await expect(body(page)).toHaveCSS('font-family', family);
      await expect(page.getByRole('textbox', { name: 'Note title' })).toHaveCSS('font-family', /^"?Piazzolla"?, /);
      expect(await page.evaluate(() => getComputedStyle(document.body).fontFamily)).toMatch(/^"?Commissioner"?, /);
    });
  }

  test('a stored serif choice is Piazzolla and sets no override', async ({ page }) => {
    await page.addInitScript(() => localStorage.setItem('yidhan:editor:writing-font', 'serif'));
    await openNote(page);
    await expect(body(page)).toHaveCSS('font-family', /^"?Piazzolla"?, /);
    expect(await page.evaluate(() => document.documentElement.dataset.writingFont)).toBeUndefined();
  });
});
