import { test, expect } from './fixtures';
import type { Page } from '@playwright/test';

/**
 * Cmd/Ctrl+K on a phone-width viewport. The header used to render its search input
 * twice, one copy hidden per breakpoint, both with the same id. The focus helper found
 * the first copy by id, which is the hidden one below 640px, so the shortcut did
 * nothing. Runs on Mobile Chrome (Pixel 5, 393px wide).
 */

async function expectVisibleSearchFocused(page: Page, inputId: string) {
  const focused = page.locator(':focus');
  await expect(focused).toHaveAttribute('id', inputId);
  await expect(focused).toBeVisible();
  // One input, one id. Two copies is what broke the shortcut.
  await expect(page.locator(`[id="${inputId}"]`)).toHaveCount(1);
}

test.skip(({ isMobile }) => !isMobile, 'Phone-width case only');

test('Practice Space: Ctrl+K focuses the visible search box on a phone', async ({ page }) => {
  await page.goto('/demo');
  await expect(page.getByRole('textbox', { name: 'Search notes' })).toBeVisible();
  await page.keyboard.press('Control+k');
  await expectVisibleSearchFocused(page, 'demo-search-input');
});

test('Library: Ctrl+K focuses the visible search box on a phone', async ({ authenticatedPage: page }) => {
  await expect(page.getByTestId('library-view')).toBeVisible();
  await page.keyboard.press('Control+k');
  await expectVisibleSearchFocused(page, 'library-search-input');
});
