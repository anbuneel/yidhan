import { test, expect, type Page } from '@playwright/test';

/**
 * Months and years in the library, in the Practice Space (no account needed). The clock is
 * fixed at 2027-03-24, so the chapters do not depend on the day the test runs.
 */
const NOW = '2027-03-24T10:00:00';

async function openLibrary(page: Page, dates: string[]) {
  await page.clock.setFixedTime(new Date(NOW));
  await page.addInitScript((seed: string[]) => {
    if (localStorage.getItem('yidhan-demo-state')) return;
    const now = Date.now();
    localStorage.setItem('yidhan-demo-state', JSON.stringify({
      version: 1,
      notes: seed.map((date, i) => {
        const at = new Date(date).getTime();
        return { localId: `n${i}`, title: `Note ${i}`, content: '<p>Words.</p>', pinned: false, tagIds: [], createdAt: at, updatedAt: at };
      }),
      tags: [],
      metadata: { createdAt: now, lastVisit: now, totalNotesCreated: seed.length, promptDismissedAt: now, ribbonDismissedAt: now },
    }));
  }, dates);
  await page.goto('/demo');
  await expect(page.getByTestId('library-view')).toBeVisible();
}

const headings = (page: Page) => page.locator('section[id^="chapter-"]').evaluateAll(
  (sections) => sections.map((section) => section.getAttribute('aria-label')),
);
const days = (month: string, count: number) =>
  Array.from({ length: count }, (_, i) => `${month}-${String(i + 1).padStart(2, '0')}T10:00:00`);

test.describe('Months in the library', () => {
  test('older notes fold to one line a month, open in place, and stay open after a note', async ({ page }) => {
    await openLibrary(page, ['2027-03-23T10:00:00', ...days('2027-03', 3), ...days('2027-02', 12), ...days('2026-11', 6), ...days('2025-05', 2)]);

    expect(await headings(page)).toEqual(['This week - 1 note', 'March - 3 notes', 'February - 12 notes', '2026 - 6 notes', '2025 - 2 notes']);
    await expect(page.getByRole('button', { name: /^Open note/ })).toHaveCount(1);

    const march = page.getByRole('button', { name: 'March, 3 notes' });
    expect((await march.boundingBox())!.height).toBeLessThan(60);
    await march.click();
    await expect(march).toHaveAttribute('aria-expanded', 'true');
    await expect(page.locator('#chapter-2027-03').getByRole('button', { name: /^Open note/ })).toHaveCount(3);

    await page.getByRole('button', { name: 'Open note: Note 2', exact: true }).click();
    await expect(page.getByTestId('note-editor')).toBeVisible();
    await page.keyboard.press('Escape');
    await expect(march).toHaveAttribute('aria-expanded', 'true');
    await expect(page.getByRole('button', { name: 'February, 12 notes' })).toHaveAttribute('aria-expanded', 'false');

    await march.click();
    await expect(march).toHaveAttribute('aria-expanded', 'false');
  });

  test('a jump to a folded month near the end puts it at the top, with its notes open', async ({ page }) => {
    await page.setViewportSize({ width: 1280, height: 800 });
    await openLibrary(page, ['2027-03-23T10:00:00', ...days('2027-03', 3), ...days('2027-02', 12), ...days('2026-11', 24)]);

    await page.getByRole('button', { name: 'Jump to 2026' }).click();
    await expect(page.getByRole('button', { name: '2026, 24 notes' })).toHaveAttribute('aria-expanded', 'true');
    await expect.poll(async () => Math.abs((await page.locator('#chapter-2026').boundingBox())!.y)).toBeLessThan(3);
  });

  test('a jump does not pull back a reader who scrolls away while the month fills in', async ({ page }) => {
    await page.setViewportSize({ width: 1280, height: 800 });
    await openLibrary(page, ['2027-03-23T10:00:00', ...days('2027-03', 3), ...days('2027-02', 12), ...days('2026-11', 24)]);

    await page.getByRole('button', { name: 'Jump to 2026' }).evaluate((button) => {
      (button as HTMLButtonElement).click();
      button.dispatchEvent(new WheelEvent('wheel', { bubbles: true, deltaY: -400 }));
      window.scrollTo({ top: 0, behavior: 'instant' });
    });
    // It has grown past its first cards, which is when a jump aims again.
    await expect.poll(() => page.locator('#chapter-2026').getByRole('button', { name: /^Open note/ }).count()).toBeGreaterThan(6);
    await page.waitForTimeout(500);
    expect(await page.evaluate(() => window.scrollY)).toBe(0);
  });

  test('a small library starts open, and a search ignores folding', async ({ page }) => {
    await openLibrary(page, ['2027-03-23T10:00:00', ...days('2027-02', 4)]);
    const february = page.getByRole('button', { name: 'February, 4 notes' });
    await expect(february).toHaveAttribute('aria-expanded', 'true');

    await february.click();
    await expect(page.getByRole('button', { name: /^Open note/ })).toHaveCount(1);
    await page.getByPlaceholder(/search notes/i).first().fill('words');
    await expect(page.getByRole('button', { name: /^Open note/ })).toHaveCount(5);
  });
});
