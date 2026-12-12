import { test, expect, type Browser, type Page } from '@playwright/test';

/**
 * The Practice Space header at every width. At 768px the search box covered the
 * "Practice space" label and part of New note, and with the header's account link it
 * overlapped up to about 950px. The search box now joins row 1 only from 1024px, and
 * one account invitation shows at a time. jsdom has no layout, so this is the test.
 */

type Box = { x: number; y: number; width: number; height: number };
type State = 'fresh' | 'edited' | 'edited, ribbon dismissed';

const WIDTHS = [639, 640, 767, 768, 850, 950, 1024, 1280];
const STATES: State[] = ['fresh', 'edited', 'edited, ribbon dismissed'];

/** A Practice Space with one note of the reader's own, as a saved draft leaves it. */
function seed(page: Page, state: State, theme: 'light' | 'dark') {
  return page.addInitScript(
    ({ state, theme }) => {
      window.localStorage.setItem('yidhan-theme', theme);
      if (state === 'fresh') return;
      const now = Date.now();
      window.localStorage.setItem(
        'yidhan-demo-state',
        JSON.stringify({
          version: 1,
          notes: [
            { localId: 'demo-mine', title: 'Something of mine', content: '<p>A line.</p>', pinned: false, tagIds: [], createdAt: now, updatedAt: now },
          ],
          tags: [],
          metadata: {
            createdAt: now,
            lastVisit: now,
            totalNotesCreated: 1,
            promptDismissedAt: null,
            ribbonDismissedAt: state === 'edited' ? null : now,
          },
        })
      );
    },
    { state, theme }
  );
}

const intersects = (a: Box, b: Box) =>
  a.x < b.x + b.width && b.x < a.x + a.width && a.y < b.y + b.height && b.y < a.y + a.height;

/** Boxes of every header control that is visible, by name. */
async function headerBoxes(page: Page): Promise<Record<string, Box>> {
  const header = page.locator('header').first();
  const search = page.getByRole('textbox', { name: 'Search notes' });
  const controls = {
    logo: header.getByRole('button', { name: /yidhan/i }).first(),
    label: header.getByText('Practice space', { exact: true }),
    // The pill around the input, not the input alone.
    search: search.locator('xpath=..'),
    'new note': header.getByRole('button', { name: 'New note', exact: true }),
    theme: header.getByTestId('theme-toggle'),
    'sign in': header.getByRole('button', { name: 'Sign in', exact: true }),
    invitation: header.getByTestId('demo-keep-cta'),
  };
  const boxes: Record<string, Box> = {};
  for (const [name, locator] of Object.entries(controls)) {
    if (!(await locator.isVisible())) continue;
    const box = await locator.boundingBox();
    if (box) boxes[name] = box;
  }
  return boxes;
}

/** Visible account invitations anywhere on the page ("Sign in" is not one). */
async function visibleInvitations(page: Page): Promise<number> {
  const all = page.getByRole('button', { name: /create an account/i });
  let count = 0;
  for (let i = 0; i < (await all.count()); i++) {
    if (await all.nth(i).isVisible()) count++;
  }
  return count;
}

async function expectCleanHeader(page: Page, width: number) {
  const boxes = await headerBoxes(page);
  const names = Object.keys(boxes);
  for (const name of ['logo', 'search', 'new note', 'theme', 'sign in']) {
    expect(names, `${name} is visible`).toContain(name);
  }
  for (let i = 0; i < names.length; i++) {
    const box = boxes[names[i]];
    expect(box.x, `${names[i]} left edge`).toBeGreaterThanOrEqual(0);
    expect(box.x + box.width, `${names[i]} right edge`).toBeLessThanOrEqual(width);
    for (let j = i + 1; j < names.length; j++) {
      expect(intersects(box, boxes[names[j]]), `${names[i]} overlaps ${names[j]}`).toBe(false);
    }
  }
  // Wide enough to read its placeholder.
  expect(boxes.search.width, 'search box width').toBeGreaterThanOrEqual(200);

  // Nothing in the header is cut off inside its own box, and the page does not scroll sideways.
  const clipped = await page.locator('header').first().evaluate((header) =>
    [...header.querySelectorAll<HTMLElement>('button, span')]
      .filter((el) => el.offsetParent !== null && el.scrollWidth > el.clientWidth + 1 && el.clientWidth > 0)
      .map((el) => el.textContent?.trim() || el.getAttribute('aria-label') || el.tagName)
  );
  expect(clipped, 'clipped header elements').toEqual([]);
  expect(await page.evaluate(() => document.documentElement.scrollWidth)).toBeLessThanOrEqual(width);
}

async function open(browser: Browser, width: number, state: State, theme: 'light' | 'dark' = 'light') {
  const context = await browser.newContext({ viewport: { width, height: 800 } });
  const page = await context.newPage();
  await seed(page, state, theme);
  await page.goto('/demo');
  await expect(page.getByTestId('library-view')).toBeVisible();
  return { context, page };
}

test.describe('Practice Space header layout', () => {
  for (const width of WIDTHS) {
    for (const state of STATES) {
      test(`${width}px, ${state}: header controls do not overlap or clip`, async ({ browser }) => {
        const { context, page } = await open(browser, width, state);
        await expectCleanHeader(page, width);

        // The search box shares row 1 only from 1024px.
        const slot = width >= 1024 ? 'header-center-wide' : 'header-center-narrow';
        await expect(page.getByTestId(slot).getByRole('textbox', { name: 'Search notes' })).toBeVisible();

        // One invitation: the ribbon's while it shows, then the header's or the line under the tags.
        expect(await visibleInvitations(page), 'visible account invitations').toBe(1);
        const headerLink = page.getByTestId('demo-keep-cta');
        const phoneLine = page.getByTestId('demo-keep-cta-phone');
        if (state === 'edited, ribbon dismissed') {
          await expect(width >= 768 ? headerLink : phoneLine).toBeVisible();
        } else {
          await expect(headerLink).toBeHidden();
          await expect(phoneLine).toBeHidden();
        }
        await context.close();
      });
    }
  }

  test('a fresh space with the ribbon dismissed shows no invitation, since there is nothing to keep', async ({ browser }) => {
    const context = await browser.newContext({ viewport: { width: 1280, height: 800 } });
    const page = await context.newPage();
    await page.goto('/demo');
    await page.getByRole('button', { name: 'Dismiss' }).click();
    await expect(page.getByRole('button', { name: 'Dismiss' })).toBeHidden();
    expect(await visibleInvitations(page)).toBe(0);
    await context.close();
  });

  test('saving a real draft at 768px, then dismissing the ribbon, keeps one invitation and a clean header', async ({ browser }) => {
    const { context, page } = await open(browser, 768, 'fresh');
    await page.getByRole('button', { name: 'New note', exact: true }).click();
    await page.getByPlaceholder(/untitled/i).fill('Something of mine');
    // Back to the library: "Notes", or the logo where the editor header still shows it.
    await page
      .getByRole('button', { name: 'Notes', exact: true })
      .or(page.getByTestId('note-editor').getByRole('button', { name: /yidhan/i }))
      .first()
      .click();
    await expect(page.getByTestId('library-view')).toBeVisible();
    await expectCleanHeader(page, 768);
    expect(await visibleInvitations(page)).toBe(1);

    await page.getByRole('button', { name: 'Dismiss' }).click();
    await expect(page.getByTestId('demo-keep-cta')).toBeVisible();
    await expectCleanHeader(page, 768);
    expect(await visibleInvitations(page)).toBe(1);
    await context.close();
  });

  for (const width of [768, 1024]) {
    test(`${width}px: a focused search box with text still clears its neighbours`, async ({ browser }) => {
      const { context, page } = await open(browser, width, 'edited, ribbon dismissed');
      const search = page.getByRole('textbox', { name: 'Search notes' });
      await search.click();
      await search.fill('a long query that runs past the box');
      await expect(page.getByRole('button', { name: 'Clear search' })).toBeVisible();
      await expectCleanHeader(page, width);
      await context.close();
    });
  }

  for (const width of [768, 1024]) {
    test(`${width}px, dark theme: header controls do not overlap`, async ({ browser }) => {
      const { context, page } = await open(browser, width, 'edited, ribbon dismissed', 'dark');
      await expect(page.locator('html')).toHaveAttribute('data-theme', 'dark');
      await expectCleanHeader(page, width);
      await context.close();
    });
  }
});

test.describe('Practice Space header on a phone (unchanged)', () => {
  for (const width of [320, 390]) {
    test(`${width}px: search keeps its own row and the header keeps one row of controls`, async ({ browser }) => {
      const context = await browser.newContext({ viewport: { width, height: 800 }, isMobile: true, hasTouch: true });
      const page = await context.newPage();
      await seed(page, 'edited, ribbon dismissed', 'light');
      await page.goto('/demo');
      await expect(page.getByTestId('library-view')).toBeVisible();

      await expect(page.getByTestId('header-center-narrow').getByRole('textbox', { name: 'Search notes' })).toBeVisible();
      await expect(page.getByText('Practice space', { exact: true })).toBeHidden();
      await expect(page.getByTestId('demo-keep-cta')).toBeHidden();
      await expect(page.getByTestId('demo-keep-cta-phone')).toBeVisible();
      expect(await visibleInvitations(page)).toBe(1);

      const header = page.locator('header').first();
      const boxes = await Promise.all([
        header.getByRole('button', { name: /yidhan/i }).first().boundingBox(),
        header.getByRole('button', { name: 'New note', exact: true }).boundingBox(),
        header.getByTestId('theme-toggle').boundingBox(),
        header.getByRole('button', { name: 'Sign in', exact: true }).boundingBox(),
      ]);
      for (let i = 0; i < boxes.length; i++) {
        expect(boxes[i]!.x + boxes[i]!.width).toBeLessThanOrEqual(width);
        for (let j = i + 1; j < boxes.length; j++) expect(intersects(boxes[i]!, boxes[j]!)).toBe(false);
      }
      expect(await page.evaluate(() => document.documentElement.scrollWidth)).toBeLessThanOrEqual(width);
      await context.close();
    });
  }
});
