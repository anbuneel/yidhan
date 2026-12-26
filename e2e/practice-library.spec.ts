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

test.describe('A long chapter keeps the reader’s place', () => {
  test.use({ viewport: { width: 1440, height: 900 } });

  test('when a note deep in it is pinned', async ({ page }) => {
    await seedSpace(page, [
      note('pin', 'Already pinned', { pinned: true }),
      ...Array.from({ length: 60 }, (_, i) => note(`long-${i}`, `Long ${i}`)),
    ]);
    await openLibrary(page);
    // Safari has no scroll anchoring, so the page must hold its place without it.
    await page.addStyleTag({ content: '* { overflow-anchor: none !important; }' });

    // The Practice Space scrolls the page itself.
    const cards = page.locator('#chapter-thisWeek .note-card');
    await expect(async () => {
      await page.evaluate(() => window.scrollTo(0, document.documentElement.scrollHeight));
      expect(await cards.count()).toBeGreaterThanOrEqual(36);
    }).toPass();
    const card = page.getByRole('group', { name: 'Note: Long 30', exact: true });
    await card.scrollIntoViewIfNeeded();
    await card.hover();
    const before = await page.evaluate(() => window.scrollY);
    const loaded = await cards.count();
    expect(before).toBeGreaterThan(900);

    // The lowest the count and the scroll position go, frame by frame, while it settles.
    const lowest = page.evaluate(() => new Promise<{ count: number; top: number }>((resolve) => {
      const seen = { count: Infinity, top: Infinity };
      const start = performance.now();
      const step = () => {
        seen.count = Math.min(seen.count, document.querySelectorAll('#chapter-thisWeek .note-card').length);
        seen.top = Math.min(seen.top, window.scrollY);
        if (performance.now() - start < 1500) requestAnimationFrame(step);
        else resolve(seen);
      };
      step();
    }));
    await card.getByRole('button', { name: 'Pin note' }).click();
    await expect(page.locator('#chapter-pinned .note-card')).toHaveCount(2);

    const { count, top } = await lowest;
    expect(count).toBeGreaterThanOrEqual(loaded - 1);
    expect(top).toBeGreaterThan(before - 50);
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

/**
 * The optional list view (roadmap item 30): one line per note, chosen in the Arrange
 * row, remembered per device. Cards stay the default.
 */
const listButton = (page: Page) => page.getByRole('button', { name: 'Show notes as list' });
const cardsButton = (page: Page) => page.getByRole('button', { name: 'Show notes as cards' });
const rows = (page: Page) => page.locator('.note-row');

async function showList(page: Page) {
  await listButton(page).click();
  await expect(listButton(page)).toHaveAttribute('aria-pressed', 'true');
  await expect(rows(page).first()).toBeVisible();
}

test.describe('List view', () => {
  test('cards are the default; the list is remembered across a reload', async ({ page }) => {
    await page.goto('/demo');
    await page.evaluate(() => window.localStorage.clear());
    await openLibrary(page);

    await expect(cardsButton(page)).toHaveAttribute('aria-pressed', 'true');
    await expect(page.locator('.note-card').first()).toBeVisible();
    await expect(rows(page)).toHaveCount(0);

    await showList(page);
    await expect(page.locator('.note-card')).toHaveCount(0);
    // Switching is not a first load: nothing replays the entrance animation.
    await expect(page.locator('.note-card-entrance')).toHaveCount(0);
    expect(await page.evaluate(() => window.localStorage.getItem('yidhan-demo-library-view'))).toBe('list');

    await page.reload();
    await expect(page.getByTestId('library-view')).toBeVisible();
    await expect(listButton(page)).toHaveAttribute('aria-pressed', 'true');
    await expect(rows(page).first()).toBeVisible();
    await expect(page.locator('.note-card')).toHaveCount(0);

    await cardsButton(page).click();
    await expect(page.locator('.note-card').first()).toBeVisible();
    await expect(rows(page)).toHaveCount(0);
  });

  test('an unknown stored value, or an account’s choice, does not switch the Practice Space', async ({ page }) => {
    await page.addInitScript(() => {
      window.localStorage.clear();
      window.localStorage.setItem('yidhan-demo-library-view', 'grid');
      window.localStorage.setItem('yidhan-6f1c2a9e-0000-4000-8000-000000000001-library-view', 'list');
    });
    await openLibrary(page);

    await expect(cardsButton(page)).toHaveAttribute('aria-pressed', 'true');
    await expect(rows(page)).toHaveCount(0);
  });

  test('the View choice is absent on an empty search, and only View is offered here', async ({ page }) => {
    await page.addInitScript(() => window.localStorage.clear());
    await openLibrary(page);
    await expect(page.getByRole('group', { name: 'Show notes as' })).toBeVisible();
    await expect(page.getByRole('group', { name: 'Group chapters by' })).toHaveCount(0);

    await page.getByRole('textbox', { name: 'Search notes' }).fill('zzzqqq');
    await expect(page.getByTestId('search-empty')).toBeVisible();
    await expect(page.getByRole('group', { name: 'Show notes as' })).toHaveCount(0);
  });

  test('an untitled row is named by its first line', async ({ page }) => {
    await seedSpace(page, [
      note('untitled', '', { content: '<p>Buy stamps</p><p>And envelopes.</p>' }),
      note('titled', 'Titled'),
    ]);
    await openLibrary(page);
    await showList(page);

    const row = page.getByRole('group', { name: 'Note: Buy stamps' });
    await expect(row.locator('h3')).toHaveText('Buy stamps');
    await expect(row.locator('.note-row-preview')).toHaveText('And envelopes.');
  });

  test('search keeps its query and results when the view changes', async ({ page }) => {
    await seedSpace(page, [
      note('deep', 'Sundial notes', { content: '<p>Intro.</p><p>The sundial is here.</p>' }),
      note('other', 'Other'),
    ]);
    await openLibrary(page);
    await showList(page);
    const search = page.getByRole('textbox', { name: 'Search notes' });

    await search.fill('sundial');
    const row = page.getByRole('group', { name: 'Note: Sundial notes' });
    await expect(row.locator('h3 mark')).toHaveText(/sundial/i);
    await expect(row.locator('.note-row-preview mark')).toHaveText(/sundial/i);
    await expect(page.getByRole('button', { name: 'Open note: Other' })).toHaveCount(0);

    await cardsButton(page).click();
    await expect(search).toHaveValue('sundial');
    await expect(page.getByRole('group', { name: 'Note: Sundial notes' })).toHaveClass(/note-card/);
    await listButton(page).click();
    await expect(search).toHaveValue('sundial');
    await expect(rows(page)).toHaveCount(1);
  });

  test('J and K walk the rows top to bottom and Enter opens one', async ({ page }) => {
    await seedSpace(page, [note('a', 'First row'), note('b', 'Second row'), note('c', 'Third row')]);
    await openLibrary(page);
    await showList(page);
    // Leave the toggle, so the keys go to the library.
    await page.evaluate(() => (document.activeElement as HTMLElement | null)?.blur());

    await page.keyboard.press('j');
    await expect(page.getByRole('group', { name: 'Note: First row' })).toBeFocused();
    await page.keyboard.press('j');
    await expect(page.getByRole('group', { name: 'Note: Second row' })).toBeFocused();
    await page.keyboard.press('k');
    await page.keyboard.press('j');
    await page.keyboard.press('Enter');
    await expect(page.getByTestId('note-editor')).toBeVisible();
    await expect(page.getByPlaceholder(/untitled/i)).toHaveValue('Second row');
  });

  test('leaving a note focuses its row', async ({ page }) => {
    await seedSpace(page, [note('a', 'First row'), note('b', 'Second row')]);
    await openLibrary(page);
    await showList(page);

    await page.getByRole('button', { name: 'Open note: Second row', exact: true }).click();
    await expect(page.getByTestId('note-editor')).toBeVisible();
    await page.getByRole('button', { name: 'Notes', exact: true }).click();

    const open = page.getByRole('button', { name: 'Open note: Second row', exact: true });
    await expect(open).toBeFocused();
    await expect(open.locator('xpath=..')).toHaveClass(/note-row/);
  });

  test('with a dialog open, no key switches the view', async ({ page }) => {
    await seedSpace(page, [note('a', 'First row')]);
    await openLibrary(page);
    await page.keyboard.press('?');
    await expect(page.getByRole('dialog')).toBeVisible();
    for (const key of ['l', 'v', 'L', 'V', 'c']) await page.keyboard.press(key);
    await page.keyboard.press('Escape');
    await expect(cardsButton(page)).toHaveAttribute('aria-pressed', 'true');
    await expect(rows(page)).toHaveCount(0);
  });
});

test.describe('List view on a desktop', () => {
  // A mouse, not touch, in every project.
  test.use({ viewport: { width: 1440, height: 900 }, hasTouch: false, isMobile: false });

  test('one line per note: title, preview, tags, date, left to right', async ({ page }) => {
    await seedSpace(page, [
      note('a', 'Garden plan', {
        content: `<p>${'Tomatoes along the fence and beans by the shed. '.repeat(8)}</p>`,
        tagIds: ['tag-journal'],
      }),
      note('b', 'Second'),
    ]);
    await openLibrary(page);
    await showList(page);

    const row = page.getByRole('group', { name: 'Note: Garden plan' });
    const box = async (selector: string) => (await row.locator(selector).boundingBox())!;
    const [title, preview, tags, date] = await Promise.all(
      ['.note-row-title', '.note-row-preview', '.note-row-tags', '.note-row-date'].map(box)
    );
    expect(title.x).toBeLessThan(preview.x);
    expect(preview.x).toBeLessThan(tags.x);
    expect(tags.x).toBeLessThan(date.x);
    const rowBox = (await row.boundingBox())!;
    expect(rowBox.height).toBeGreaterThanOrEqual(44);
    expect(rowBox.height).toBeLessThan(64);
    await expect(row.locator('.note-row-tags')).toHaveText('Journal');

    const styles = await row.evaluate((el) => {
      const preview = el.querySelector('.note-row-preview')!;
      const ps = getComputedStyle(preview);
      const rs = getComputedStyle(el);
      return {
        overflow: ps.textOverflow,
        clipped: preview.scrollWidth > preview.clientWidth,
        mask: ps.getPropertyValue('mask-image') || ps.getPropertyValue('-webkit-mask-image'),
        radius: rs.borderTopRightRadius,
        shadow: rs.boxShadow,
        dateStyle: getComputedStyle(el.querySelector('time')!).fontStyle,
      };
    });
    expect(styles.overflow).toBe('ellipsis');
    expect(styles.clipped).toBe(true);
    expect(styles.mask).toMatch(/^(none|)$/);
    expect(styles.radius).toBe('0px');
    expect(styles.shadow).toBe('none');
    // Dates are upright interface text (type plan, step 3).
    expect(styles.dateStyle).toBe('normal');
  });

  test('pin and delete stay hidden until hover, then pin, delete and open work', async ({ page }) => {
    await seedSpace(page, [note('a', 'Keep me'), note('b', 'Fade me'), note('c', 'Open me')]);
    await openLibrary(page);
    await showList(page);

    const row = page.getByRole('group', { name: 'Note: Keep me' });
    await page.mouse.move(0, 0);
    const pin = row.getByRole('button', { name: 'Pin note' });
    expect(await pin.evaluate((el) => Number(getComputedStyle(el).opacity))).toBe(0);
    await row.hover();
    await expect.poll(() => pin.evaluate((el) => Number(getComputedStyle(el).opacity))).toBeCloseTo(0.4);
    await pin.click();
    const pinned = page.locator('#chapter-pinned .note-row');
    await expect(pinned).toHaveCount(1);
    await expect(pinned.locator('svg.pinned-mark')).toBeVisible();
    await expect(pinned.getByRole('button', { name: 'Unpin note' })).toBeVisible();

    const fade = page.getByRole('group', { name: 'Note: Fade me' });
    await fade.hover();
    await fade.getByRole('button', { name: 'Delete note' }).click();
    await expect(page.getByRole('group', { name: 'Note: Fade me' })).toHaveCount(0);
    await expect(page.getByTestId('note-editor')).toHaveCount(0);

    await page.getByRole('button', { name: 'Open note: Open me', exact: true }).click();
    await expect(page.getByTestId('note-editor')).toBeVisible();
  });
});

test.describe('List view on a phone', () => {
  test.use({ viewport: { width: 390, height: 844 }, hasTouch: true, isMobile: true });

  test('stacks title and date over the preview, with visible icons and no horizontal scroll', async ({ page }) => {
    await seedSpace(page, [
      note('a', 'A title long enough to need cutting short on a narrow phone screen', {
        content: `<p>${'A long preview line. '.repeat(20)}</p>`,
        tagIds: ['tag-journal'],
      }),
      note('b', 'Second'),
    ]);
    await openLibrary(page);
    await showList(page);

    const row = rows(page).first();
    const box = async (selector: string) => (await row.locator(selector).boundingBox())!;
    const [title, preview, date] = await Promise.all(
      ['.note-row-title', '.note-row-preview', '.note-row-date'].map(box)
    );
    expect(Math.abs(title.y - date.y)).toBeLessThan(12);
    expect(preview.y).toBeGreaterThan(title.y + title.height - 2);
    expect(date.x).toBeGreaterThan(title.x);
    await expect(row.locator('.note-row-tags')).toBeHidden();

    const rowBox = (await row.boundingBox())!;
    expect(rowBox.height).toBeGreaterThanOrEqual(44);
    expect(rowBox.x + rowBox.width).toBeLessThanOrEqual(390);
    for (const name of ['Pin note', 'Delete note']) {
      const button = row.getByRole('button', { name });
      expect(await button.evaluate((el) => Number(getComputedStyle(el).opacity))).toBeCloseTo(1);
    }
    const scrolls = await page.evaluate(
      () => document.documentElement.scrollWidth > document.documentElement.clientWidth
    );
    expect(scrolls).toBe(false);

    // Tapping the visible delete takes the note out.
    await row.getByRole('button', { name: 'Delete note' }).tap();
    await expect(rows(page)).toHaveCount(1, { timeout: 5000 });
  });
});

for (const theme of ['light', 'dark'] as const) {
  test.describe(`List view in ${theme}`, () => {
    test('rows use the hairline and the theme text colours', async ({ page }) => {
      await page.addInitScript((value) => window.localStorage.setItem('yidhan-theme', value), theme);
      await seedSpace(page, [note('a', 'Themed row', { tagIds: ['tag-journal'] }), note('b', 'Second')]);
      await openLibrary(page);
      await expect(page.locator('html')).toHaveAttribute('data-theme', theme);
      await showList(page);

      const row = page.getByRole('group', { name: 'Note: Themed row' });
      const colours = await row.evaluate((el) => {
        const probe = (value: string) => {
          const span = document.createElement('span');
          span.style.color = value;
          document.body.appendChild(span);
          const colour = getComputedStyle(span).color;
          span.remove();
          return colour;
        };
        return {
          border: getComputedStyle(el).borderBottomColor,
          hairline: probe('var(--glass-border)'),
          title: getComputedStyle(el.querySelector('h3')!).color,
          primary: probe('var(--color-text-primary)'),
          preview: getComputedStyle(el.querySelector('.note-row-preview')!).color,
          secondary: probe('var(--color-text-secondary)'),
          previewOpacity: getComputedStyle(el.querySelector('.note-row-preview')!).opacity,
        };
      });
      expect(colours.border).toBe(colours.hairline);
      expect(colours.title).toBe(colours.primary);
      expect(colours.preview).toBe(colours.secondary);
      expect(colours.previewOpacity).toBe('1');
      await page.screenshot({ path: test.info().outputPath(`list-${theme}.png`) });
    });
  });
}
