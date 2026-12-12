import { test, expect, type Page } from '@playwright/test';

/**
 * The library review fixes, run in the Practice Space (no account needed):
 * pinned notes as ordinary cards, previews that end on an ellipsis, a way out of an
 * empty search, focus back on the card you left, and untitled cards named by their
 * first line. The new visitor's starters no longer include a pinned welcome note.
 */

interface SeedNote {
  localId: string;
  title: string;
  content: string;
  pinned?: boolean;
  tagIds?: string[];
}

/** Replace the Practice Space with these notes (newest first) and a Journal tag. */
async function seedSpace(page: Page, notes: SeedNote[]) {
  await page.addInitScript((seed: SeedNote[]) => {
    const now = Date.now();
    window.localStorage.setItem(
      'yidhan-demo-state',
      JSON.stringify({
        version: 1,
        notes: seed.map((note, i) => ({
          pinned: false,
          tagIds: [],
          ...note,
          createdAt: now - i * 60_000,
          updatedAt: now - i * 60_000,
        })),
        tags: [{ localId: 'tag-journal', name: 'Journal', color: 'terracotta', createdAt: now }],
        metadata: {
          createdAt: now,
          lastVisit: now,
          totalNotesCreated: seed.length,
          promptDismissedAt: now,
          ribbonDismissedAt: null,
        },
      })
    );
  }, notes);
}

async function openLibrary(page: Page) {
  await page.goto('/demo');
  await expect(page.getByTestId('library-view')).toBeVisible();
  // Let the entrance animation finish so boxes are final.
  await page.waitForTimeout(600);
}

const note = (localId: string, title: string, extra: Partial<SeedNote> = {}): SeedNote => ({
  localId,
  title,
  content: `<p>${title} body.</p>`,
  ...extra,
});

test.describe('A new Practice Space', () => {
  test('has no pinned welcome note and no Pinned chapter', async ({ page }) => {
    await page.addInitScript(() => window.localStorage.clear());
    await openLibrary(page);

    await expect(page.getByText('Welcome to Yidhan')).toHaveCount(0);
    await expect(page.locator('#chapter-pinned')).toHaveCount(0);
    await expect(page.getByRole('button', { name: 'Open note: Opening draft' })).toBeVisible();
  });
});

test.describe('Pinned notes are ordinary cards', () => {
  test.use({ viewport: { width: 1440, height: 900 } });

  test('one pinned note is a full card with the mark and Unpin', async ({ page }) => {
    await page.addInitScript(() => window.localStorage.clear());
    await openLibrary(page);

    const card = page.getByRole('group', { name: 'Note: Opening draft' });
    await card.hover();
    await card.getByRole('button', { name: 'Pin note' }).click();

    const pinned = page.locator('#chapter-pinned .note-card');
    await expect(pinned).toHaveCount(1);
    await expect(pinned.first()).not.toHaveClass(/note-card-compact/);
    await expect(pinned.first().locator('svg.pinned-mark')).toBeVisible();
    await expect(pinned.first().getByRole('button', { name: 'Unpin note' })).toBeVisible();
    // Full card padding and preview, not the one-line compact card.
    await expect(pinned.first().locator('.note-card-preview')).toBeVisible();
  });

  test('eight pinned cards share the width of the cards below', async ({ page }) => {
    await seedSpace(page, [
      ...Array.from({ length: 8 }, (_, i) => note(`pin-${i}`, `Pinned ${i}`, { pinned: true })),
      ...Array.from({ length: 3 }, (_, i) => note(`plain-${i}`, `Plain ${i}`)),
    ]);
    await openLibrary(page);

    const pinned = page.locator('#chapter-pinned .note-card');
    const plain = page.locator('#chapter-thisWeek .note-card');
    await expect.poll(() => pinned.count()).toBeGreaterThanOrEqual(6);
    const plainWidth = (await plain.first().boundingBox())!.width;
    for (const card of (await pinned.all()).slice(0, 6)) {
      await expect(card).not.toHaveClass(/note-card-compact/);
      expect(Math.abs((await card.boundingBox())!.width - plainWidth)).toBeLessThan(2);
    }
  });

  test('a long pinned title wraps short of the pinned mark', async ({ page }) => {
    await seedSpace(page, [
      note('long', 'A pinned note whose title keeps going for far longer than one card is wide', { pinned: true }),
      note('other', 'Other'),
    ]);
    await openLibrary(page);

    const card = page.locator('#chapter-pinned .note-card').first();
    const title = (await card.locator('h3').boundingBox())!;
    const unpin = (await card.getByRole('button', { name: 'Unpin note' }).boundingBox())!;
    expect(title.x + title.width).toBeLessThanOrEqual(unpin.x + 1);
  });
});

test.describe('Pinned card on a phone', () => {
  test.use({ viewport: { width: 390, height: 844 } });

  test('fills the column, keeps Unpin and adds no horizontal scroll', async ({ page }) => {
    await seedSpace(page, [note('pin', 'Pinned one', { pinned: true }), note('other', 'Other')]);
    await openLibrary(page);

    const band = (await page.locator('#chapter-pinned').boundingBox())!;
    const card = page.locator('#chapter-pinned .note-card').first();
    const box = (await card.boundingBox())!;
    expect(box.x).toBeGreaterThanOrEqual(0);
    expect(box.x + box.width).toBeLessThanOrEqual(390);
    expect(box.width).toBeGreaterThan(band.width - 80);
    await expect(card.getByRole('button', { name: 'Unpin note' })).toBeVisible();
    const scrolls = await page.evaluate(
      () => document.documentElement.scrollWidth > document.documentElement.clientWidth
    );
    expect(scrolls).toBe(false);
  });
});

test.describe('Card previews end on an ellipsis', () => {
  test.use({ viewport: { width: 1280, height: 900 } });

  const paragraphs = (count: number) =>
    Array.from({ length: count }, (_, i) => `<p>Paragraph ${i + 1} of a long note.</p>`).join('');
  const list = Array.from({ length: 15 }, (_, i) => `<li><p>Item ${i + 1}</p></li>`).join('');
  const tasks = Array.from(
    { length: 12 },
    (_, i) => `<li data-type="taskItem" data-checked="false"><label><input type="checkbox"><span></span></label><div><p>Task ${i + 1}</p></div></li>`
  ).join('');

  async function preview(page: Page, title: string) {
    const element = page.getByRole('group', { name: `Note: ${title}` }).locator('.note-card-preview');
    return element.evaluate((el) => {
      const style = getComputedStyle(el);
      return {
        clamp: style.getPropertyValue('-webkit-line-clamp'),
        mask: style.getPropertyValue('mask-image') || style.getPropertyValue('-webkit-mask-image'),
        clipped: el.scrollHeight > el.clientHeight + 1,
        height: el.clientHeight,
        lineHeight: parseFloat(style.lineHeight),
      };
    });
  }

  test('long notes, lists and task lists clamp at five lines with no fade; short ones do not', async ({ page }) => {
    await seedSpace(page, [
      note('short', 'Short note', { content: '<p>One line.</p>' }),
      note('fits', 'Exactly fits', { content: paragraphs(5) }),
      note('long', 'Long note', { content: paragraphs(12) }),
      note('list', 'List note', { content: `<ul>${list}</ul>` }),
      note('tasks', 'Task note', { content: `<ul data-type="taskList">${tasks}</ul>` }),
    ]);
    await openLibrary(page);

    for (const title of ['Short note', 'Exactly fits', 'Long note', 'List note', 'Task note']) {
      const result = await preview(page, title);
      expect(result.clamp, title).toBe('5');
      expect(result.mask, title).toMatch(/^(none|)$/);
    }
    expect((await preview(page, 'Short note')).clipped).toBe(false);
    expect((await preview(page, 'Exactly fits')).clipped).toBe(false);
    for (const title of ['Long note', 'List note', 'Task note']) {
      const result = await preview(page, title);
      expect(result.clipped, title).toBe(true);
      // Five lines plus the small gaps between blocks, not the whole note.
      expect(result.height, title).toBeLessThan(result.lineHeight * 7.5);
    }
    await page.screenshot({ path: test.info().outputPath('previews.png') });
  });

  test('a search snippet still highlights its match', async ({ page }) => {
    await seedSpace(page, [
      note('deep', 'Deep match', { content: `${paragraphs(10)}<p>The sundial is here.</p>` }),
    ]);
    await openLibrary(page);

    await page.getByRole('textbox', { name: 'Search notes' }).fill('sundial');
    const snippet = page.getByRole('group', { name: 'Note: Deep match' }).locator('.search-snippet');
    await expect(snippet.locator('mark')).toHaveText(/sundial/i);
    expect(await snippet.evaluate((el) => getComputedStyle(el).getPropertyValue('-webkit-line-clamp'))).toBe('5');
  });
});

test.describe('An empty search offers a way out', () => {
  test('Clear search empties the box and returns focus to it', async ({ page }) => {
    await page.addInitScript(() => window.localStorage.clear());
    await openLibrary(page);
    const search = page.getByRole('textbox', { name: 'Search notes' });

    await search.fill('zzzqqq');
    const empty = page.getByTestId('search-empty');
    await expect(empty.getByRole('heading', { name: 'No matching notes' })).toBeVisible();
    await expect(page.getByText('Your notes await')).toHaveCount(0);
    await empty.getByRole('button', { name: 'Clear search' }).click();

    await expect(search).toHaveValue('');
    await expect(search).toBeFocused();
    await expect(page.getByRole('button', { name: 'Open note: Revision notes' })).toBeVisible();
  });

  test('an operator-only search with no matches still offers Clear search', async ({ page }) => {
    await page.addInitScript(() => window.localStorage.clear());
    await openLibrary(page);

    await page.getByRole('textbox', { name: 'Search notes' }).fill('is:pinned');
    await expect(page.getByTestId('search-empty').getByRole('button', { name: 'Clear search' })).toBeVisible();
  });

  test('with a tag filter, names it and searches all notes with the same words', async ({ page }) => {
    await page.addInitScript(() => window.localStorage.clear());
    await openLibrary(page);
    const search = page.getByRole('textbox', { name: 'Search notes' });

    await page.getByRole('button', { name: 'Filter by Journal' }).click();
    await search.fill('station');
    await expect(page.getByText('Nothing in Journal matches “station”.')).toBeVisible();
    await page.getByRole('button', { name: 'Search all notes' }).click();

    await expect(search).toHaveValue('station');
    await expect(page.getByRole('button', { name: 'Filter by Journal' })).toHaveAttribute('aria-pressed', 'false');
    await expect(page.getByRole('button', { name: 'Open note: Revision notes' })).toBeVisible();
  });

  test('Escape in the search box still clears it', async ({ page }) => {
    await page.addInitScript(() => window.localStorage.clear());
    await openLibrary(page);
    const search = page.getByRole('textbox', { name: 'Search notes' });

    await search.fill('zzzqqq');
    await expect(page.getByTestId('search-empty')).toBeVisible();
    await search.press('Escape');

    await expect(search).toHaveValue('');
    await expect(page.getByTestId('search-empty')).toHaveCount(0);
  });
});

test.describe('Leaving a note focuses its card', () => {
  const openButton = (page: Page, title: string) =>
    page.getByRole('button', { name: `Open note: ${title}`, exact: true });
  const focusVisible = (page: Page) =>
    page.evaluate(() => document.activeElement?.matches(':focus-visible') ?? false);

  test('with the mouse: focus on the card, no ring', async ({ page }) => {
    await page.addInitScript(() => window.localStorage.clear());
    await openLibrary(page);

    await openButton(page, 'Revision notes').click();
    await expect(page.getByTestId('note-editor')).toBeVisible();
    await page.getByRole('button', { name: 'Notes', exact: true }).click();

    await expect(openButton(page, 'Revision notes')).toBeFocused();
    expect(await focusVisible(page)).toBe(false);
  });

  test('with Escape: focus on the card, with the ring, and J moves on', async ({ page }) => {
    await page.addInitScript(() => window.localStorage.clear());
    await openLibrary(page);

    await openButton(page, 'Revision notes').click();
    await expect(page.getByTestId('note-editor')).toBeVisible();
    await page.getByRole('textbox', { name: 'Note body' }).click();
    await page.keyboard.press('Escape');

    await expect(openButton(page, 'Revision notes')).toBeFocused();
    expect(await focusVisible(page)).toBe(true);
    await page.keyboard.press('j');
    await expect(page.locator('[data-library-card-id][tabindex="0"]')).toBeFocused();
  });

  test('does not fire on first load or after New note', async ({ page }) => {
    await page.addInitScript(() => window.localStorage.clear());
    await openLibrary(page);
    expect(await page.evaluate(() => document.activeElement === document.body)).toBe(true);

    await page.getByRole('button', { name: 'New note', exact: true }).click();
    await expect(page.getByTestId('note-editor')).toBeVisible();
    await page.getByRole('button', { name: 'Notes', exact: true }).click();
    await expect(page.getByTestId('library-view')).toBeVisible();
    await page.waitForTimeout(300);

    const label = await page.evaluate(() => document.activeElement?.getAttribute('aria-label') ?? '');
    expect(label).not.toMatch(/^Open note:/);
  });
});

test.describe('An untitled note shows its first line', () => {
  test('as the card title and name, with the preview from the second line', async ({ page }) => {
    await seedSpace(page, [
      note('untitled', '', { content: '<p>Buy stamps</p><p>And envelopes.</p>' }),
      note('empty', '', { content: '' }),
    ]);
    await openLibrary(page);

    const card = page.getByRole('group', { name: 'Note: Buy stamps' });
    await expect(card.locator('h3')).toHaveText('Buy stamps');
    // A phone card's preview is a plain one-line paragraph, so match by text.
    await expect(card.getByText('And envelopes.')).toBeVisible();
    await expect(card.getByText('Buy stamps')).toHaveCount(1);
    await expect(page.getByRole('group', { name: 'Note: Untitled' }).locator('h3')).toHaveText('Untitled');

    // Display only: the stored title stays empty.
    const stored = await page.evaluate(() => {
      const state = JSON.parse(window.localStorage.getItem('yidhan-demo-state') ?? '{}') as {
        notes: { localId: string; title: string }[];
      };
      return state.notes.find((n) => n.localId === 'untitled')?.title;
    });
    expect(stored).toBe('');
  });
});
