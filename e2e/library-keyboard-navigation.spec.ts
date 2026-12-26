import { test as publicTest, expect, type Locator, type Page } from '@playwright/test';
import { test as authenticatedTest } from './fixtures';
import { createNote, goToLibrary } from './fixtures';

async function createPracticeNote(page: import('@playwright/test').Page, title: string) {
  await page.getByRole('button', { name: 'New note', exact: true }).click();
  await page.getByPlaceholder(/untitled/i).fill(title);
  // The header's Notes action: below 640px the editor has no logo to click.
  await page.getByTestId('editor-header-back').click();
  await expect(page.getByTestId('library-view')).toBeVisible();
}

/** The ring as the browser computes it: a class name says nothing about what is drawn. */
const ringOf = (locator: Locator) => locator.evaluate((el) => {
  const style = getComputedStyle(el);
  const probe = document.createElement('span');
  probe.style.color = 'var(--color-accent)';
  document.body.append(probe);
  const accent = getComputedStyle(probe).color;
  probe.remove();
  if (style.outlineStyle !== 'solid') return 'none';
  return `${style.outlineWidth} ${style.outlineColor === accent ? 'accent' : style.outlineColor}`;
});
const expectAccentRing = (locator: Locator) => expect.poll(() => ringOf(locator)).toBe('2px accent');
const expectNoRing = (locator: Locator) => expect.poll(() => ringOf(locator)).toBe('none');

const shadowOf = (locator: Locator) => locator.evaluate((el) => getComputedStyle(el).boxShadow);

/** Resolves a shadow token to the form getComputedStyle reports. */
const shadowToken = (page: Page, token: string) => page.evaluate((name) => {
  const probe = document.createElement('span');
  probe.style.boxShadow = `var(${name})`;
  document.body.append(probe);
  const shadow = getComputedStyle(probe).boxShadow;
  probe.remove();
  return shadow;
}, token);

publicTest.describe('Library keyboard navigation in Practice Space', () => {
  publicTest('moves, opens, and visibly focuses cards without an account', async ({ page }) => {
    await page.goto('/demo');
    await expect(page.getByTestId('library-view')).toBeVisible();
    await createPracticeNote(page, 'Keyboard practice one');
    await createPracticeNote(page, 'Keyboard practice two');

    // The newest note comes first. Located by title: the masonry grid's DOM order
    // runs down columns, not along the row the keyboard follows.
    const firstCard = page.getByRole('group', { name: 'Note: Keyboard practice two', exact: true });
    const secondCard = page.getByRole('group', { name: 'Note: Keyboard practice one', exact: true });
    await expect(secondCard).toBeVisible();

    await page.keyboard.press('ArrowDown');
    await expect(firstCard).toBeFocused();
    await expectAccentRing(firstCard);
    await expectNoRing(secondCard);

    await page.keyboard.press('j');
    await expect(secondCard).toBeFocused();

    await page.keyboard.press('Enter');
    await expect(page.getByTestId('note-editor')).toBeVisible();
  });
});

for (const theme of ['light', 'dark'] as const) {
  publicTest.describe(`Card focus ring, ${theme} theme`, () => {
    publicTest.beforeEach(async ({ page }) => {
      await page.addInitScript((saved) => window.localStorage.setItem('yidhan-theme', saved), theme);
      await page.goto('/demo');
      await expect(page.locator('html')).toHaveAttribute('data-theme', theme);
      await createPracticeNote(page, 'Ring one');
    });

    publicTest('Tab rings the card, and the card keeps its shadow', async ({ page }) => {
      const card = page.getByRole('group', { name: 'Note: Ring one', exact: true });
      const open = card.getByRole('button', { name: 'Open note: Ring one' });
      // Phones show the compact card: a lighter shadow, no pin button and no lift on hover.
      await expect(card).toBeVisible();
      const compact = await card.evaluate((el) => el.classList.contains('note-card-compact'));
      const resting = await shadowToken(page, compact ? '--shadow-sm' : '--shadow-md');
      await page.mouse.move(0, 0);
      await expect.poll(() => shadowOf(card)).toBe(resting);

      await page.keyboard.press('Tab');
      await open.focus();
      await expectAccentRing(card);
      await expect.poll(() => shadowOf(card)).toBe(resting);

      // The pin button draws its own ring; the card must not claim to be the target too.
      await page.keyboard.press('Tab');
      await expect(open).not.toBeFocused();
      if (!compact) await expect(card.getByRole('button', { name: 'Pin note' })).toBeFocused();
      await expectNoRing(card);

      await card.hover();
      await expect.poll(() => shadowOf(card)).toBe(await shadowToken(page, compact ? '--shadow-sm' : '--shadow-lg'));
      await expectNoRing(card);
    });
  });
}

for (const theme of ['light', 'dark'] as const) {
  publicTest.describe(`Button focus rings, ${theme} theme`, () => {
    publicTest.beforeEach(async ({ page }) => {
      await page.addInitScript((saved) => window.localStorage.setItem('yidhan-theme', saved), theme);
      await page.goto('/demo');
      await expect(page.locator('html')).toHaveAttribute('data-theme', theme);
    });

    publicTest('New note shows a ring for the keyboard, not the mouse', async ({ page }) => {
      const newNote = page.getByRole('button', { name: 'New note', exact: true });
      await newNote.hover();
      await expectNoRing(newNote);
      expect(await shadowOf(newNote)).toBe('none');

      await page.keyboard.press('Tab');
      await newNote.focus();
      await expectAccentRing(newNote);
    });

    publicTest('Scroll to top shows a ring and keeps its resting and hover shadows', async ({ page }) => {
      await page.getByRole('button', { name: 'New note', exact: true }).click();
      await page.getByPlaceholder(/untitled/i).fill('Long note');
      await page.keyboard.press('Tab');
      await page.locator('.ProseMirror').click();
      for (let i = 0; i < 60; i += 1) await page.keyboard.press('Enter');
      await page.keyboard.type('The end');

      const scrollToTop = page.getByRole('button', { name: 'Scroll to top' });
      await expect(scrollToTop).toHaveCSS('opacity', '0.9');
      await page.mouse.move(0, 0);
      await expect.poll(() => shadowOf(scrollToTop)).toBe(await shadowToken(page, '--shadow-sm'));
      await scrollToTop.focus();
      await expectAccentRing(scrollToTop);
      await scrollToTop.hover();
      await expect.poll(() => shadowOf(scrollToTop)).toBe(await shadowToken(page, '--shadow-md'));
      await expectAccentRing(scrollToTop);

      await scrollToTop.click();
      await expect(scrollToTop).toHaveCSS('opacity', '0');
    });
  });
}

publicTest.describe('Card focus ring on a small screen', () => {
  publicTest.use({ viewport: { width: 390, height: 844 }, hasTouch: true });

  publicTest('rings a compact card inside its edge, where the swipe wrapper cannot clip it', async ({ page }) => {
    await page.goto('/demo');
    await createPracticeNote(page, 'Compact ring');
    const card = page.getByRole('group', { name: 'Note: Compact ring', exact: true });
    await expect(card).toHaveClass(/note-card-compact/);
    await expect(page.getByTestId('swipeable-note-card').filter({ has: card })).toBeVisible();

    await page.keyboard.press('ArrowDown');
    await expect(card).toBeFocused();
    await expectAccentRing(card);
    await expect(card).toHaveCSS('outline-offset', '-2px');
    expect(await shadowOf(card)).toBe(await shadowToken(page, '--shadow-sm'));
  });
});

authenticatedTest.describe('Library keyboard card actions', () => {
  authenticatedTest.use({ storageState: { cookies: [], origins: [] } });

  authenticatedTest('pins then fades the selected card with undo', async ({ authenticatedPage: page }) => {
    const title = `Keyboard action ${Date.now()}`;
    await createNote(page, title);
    await goToLibrary(page);

    await page.keyboard.press('ArrowDown');
    await page.keyboard.press('p');
    await expect(page.getByRole('button', { name: 'Unpin note' })).toBeVisible();

    await page.keyboard.press('Delete');
    await expect(page.getByRole('button', { name: 'Undo', exact: true })).toBeVisible();
  });
});
