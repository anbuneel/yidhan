import { test, expect, type Page } from '@playwright/test';

/**
 * The landing shell: a static copy of the first screen inside `index.html`, painted
 * before the bundle arrives and replaced by React on mount. `public/boot.js` sets the
 * theme first and hides the shell off the home path or when a session exists.
 */
test.describe('Landing shell', () => {
  test.describe('without JavaScript', () => {
    test.use({ javaScriptEnabled: false });

    test('the offer is readable before the app loads', async ({ page }) => {
      await page.goto('/');

      await expect(
        page.getByRole('heading', { name: /write anything\. we can’t read it/i })
      ).toBeVisible();
      await expect(page.getByText(/encrypts your notes on your device before they sync/i)).toBeVisible();
      await expect(page.getByRole('link', { name: /^free and open source$/i })).toHaveAttribute(
        'href',
        'https://github.com/anbuneel/yidhan/blob/main/LICENSE'
      );
      await expect(page.getByRole('link', { name: /^try writing$/i })).toHaveAttribute(
        'href',
        '/demo/new'
      );
    });
  });

  test('the app replaces the shell rather than stacking on it', async ({ page }) => {
    await page.goto('/');

    await expect(page.getByRole('button', { name: /^try writing$/i }).first()).toBeVisible();
    await expect(page.locator('.boot-landing')).toHaveCount(0);
    await expect(page.getByRole('heading', { level: 1 })).toHaveCount(1);
  });

  test('the theme is set before the app runs, from the stored choice', async ({ page }) => {
    await page.addInitScript(() => {
      window.localStorage.setItem('yidhan-theme', 'light');
    });
    await page.goto('/');

    await expect(page.locator('html')).toHaveAttribute('data-theme', 'light');
  });

  test('a public page never shows the landing shell', async ({ page }) => {
    // Paused before the bundle can run: only boot.js has had its say.
    await page.route('**/src/main.tsx', (route) => route.abort());
    await page.goto('/privacy', { waitUntil: 'domcontentloaded' });

    await expect(page.locator('html')).toHaveClass(/boot-hidden/);
    await expect(page.locator('.boot-landing')).toBeHidden();
  });

  test('a signed-in visitor never sees the landing shell', async ({ page }) => {
    await page.addInitScript(() => {
      window.localStorage.setItem('sb-test-auth-token', '{}');
    });
    await page.route('**/src/main.tsx', (route) => route.abort());
    await page.goto('/', { waitUntil: 'domcontentloaded' });

    await expect(page.locator('html')).toHaveClass(/boot-hidden/);
    await expect(page.locator('.boot-landing')).toBeHidden();
  });

  test('the editor sheet top edge is inside the first screen on laptop (1280x800)', async ({ page }) => {
    await page.setViewportSize({ width: 1280, height: 800 });
    await page.goto('/');
    await expect(page.locator('.landing-sheet')).toBeVisible();

    const box = await page.locator('.landing-sheet').boundingBox();
    expect(box).not.toBeNull();
    expect(box!.y).toBeGreaterThan(0);
    // Old hero pushed the sheet to ~y=719; keep a tight bound so regressions fail here.
    expect(box!.y).toBeLessThan(550);
  });

  test('the editor sheet top edge is inside the first screen on phone (390x844)', async ({ page }) => {
    await page.setViewportSize({ width: 390, height: 844 });
    await page.goto('/');
    await expect(page.locator('.landing-sheet')).toBeVisible();

    const box = await page.locator('.landing-sheet').boundingBox();
    expect(box).not.toBeNull();
    expect(box!.y).toBeGreaterThan(0);
    // Old hero pushed the sheet to ~y=715; keep a tight bound so regressions fail here.
    expect(box!.y).toBeLessThan(550);
  });

  test('hard-loading /demo/n/<id> opens that starter note directly in the practice space', async ({ page }) => {
    await page.goto('/demo/n/starter-revision');
    await expect(page.getByTestId('note-editor')).toBeVisible();
    await expect(page.getByLabel('Note title')).toHaveValue('Revision notes');
    await expect(page).toHaveURL(/\/demo$/);
  });

  test('each sample link opens its own note and does not duplicate an edited starter', async ({ page }) => {
    await page.goto('/');

    await page.getByRole('link', { name: /why i still buy used books/i }).click();
    await expect(page.getByTestId('note-editor')).toBeVisible();
    await expect(page.getByLabel('Note title')).toHaveValue('Why I still buy used books');
    await expect(page).toHaveURL(/\/demo$/);

    // Edit that starter, return home, and open the same sample link again.
    await page.getByLabel('Note title').fill('Edited used books note');
    await expect
      .poll(async () =>
        page.evaluate(() => {
          const raw = window.localStorage.getItem('yidhan-demo-state');
          const state = JSON.parse(raw ?? '{"notes":[]}') as {
            notes: { localId: string; title: string }[];
          };
          return state.notes.find((n) => n.localId === 'starter-used-books')?.title;
        })
      )
      .toBe('Edited used books note');

    await page.goto('/');
    await page.getByRole('link', { name: /why i still buy used books/i }).click();
    await expect(page.getByTestId('note-editor')).toBeVisible();
    await expect(page.getByLabel('Note title')).toHaveValue('Edited used books note');

    const copies = await page.evaluate(() => {
      const raw = window.localStorage.getItem('yidhan-demo-state');
      const state = JSON.parse(raw ?? '{"notes":[]}') as {
        notes: { localId: string }[];
      };
      return state.notes.filter((n) => n.localId === 'starter-used-books').length;
    });
    expect(copies).toBe(1);
  });

  test('the shell and the page lay out the first screen the same, so nothing jumps', async ({ page }) => {
    const boxes = (selectors: string[]) =>
      page.evaluate(
        (list) => list.map((selector) => {
          const { x, y, width, height } = document.querySelector(selector)!.getBoundingClientRect();
          return [x, y, width, height].map(Math.round);
        }),
        selectors
      );
    await page.route(/\/src\/main\.tsx/, (route) => route.abort());
    await page.goto('/');
    await page.evaluate(() => document.fonts.ready);
    const shell = await boxes(['.boot-hero h1', '.boot-manuscript', '.boot-cipher', '.boot-cta', '.boot-sub']);

    await page.unroute(/\/src\/main\.tsx/);
    await page.goto('/');
    await expect(page.locator('.landing-sheet')).toBeVisible();
    await page.evaluate(() => document.fonts.ready);
    expect(await boxes(['.landing-headline', '.landing-sheet', '.landing-cipher', '.landing-cta', '.landing-sub'])).toEqual(shell);
  });
});

/**
 * The sheet under the headline is a real text box. What is typed there is encrypted on
 * the page, and goes with the visitor into the Practice Space or sign-up.
 */
test.describe('Landing note', () => {
  const ownNotes = (page: Page) =>
    page.evaluate(() => {
      const state = JSON.parse(window.localStorage.getItem('yidhan-demo-state') ?? '{"notes":[]}') as {
        notes: { localId: string; content: string }[];
      };
      return state.notes.filter((n) => !n.localId.startsWith('starter-')).map((n) => n.content);
    });

  test('typing replaces the sample, changes our copy, and opens in the editor ready to continue', async ({ page }) => {
    await page.goto('/');
    const note = page.getByRole('textbox', { name: /your note/i });
    // The sample fits, so no line of it is cut off.
    expect(await note.evaluate((el) => el.scrollHeight - el.clientHeight)).toBeLessThanOrEqual(0);
    const before = await page.locator('.landing-cipher').textContent();
    await note.click();
    await page.keyboard.type('Call the <bank> & ask');
    await expect(note).toHaveValue('Call the <bank> & ask');
    await expect(page.locator('.landing-cipher')).not.toHaveText(before!);
    expect(await ownNotes(page)).toEqual([]);

    await page.getByRole('button', { name: 'Keep writing' }).first().click();
    const body = page.locator('.ProseMirror').first();
    await expect(body).toHaveText('Call the <bank> & ask');
    await expect(body).toBeFocused();
    await page.keyboard.type(' about fees');
    await expect.poll(() => ownNotes(page)).toEqual(['<p>Call the &lt;bank&gt; &amp; ask about fees</p>']);

    // Back on the page, the words are still there.
    await page.goBack();
    await expect(page.getByRole('textbox', { name: /your note/i })).toHaveValue('Call the <bank> & ask');
  });

  test('Create an account keeps the words for the new account', async ({ page }) => {
    await page.goto('/');
    await page.getByRole('textbox', { name: /your note/i }).fill('Bring this along');
    await page.getByRole('button', { name: 'Create an account' }).first().click();
    await expect(page.locator('input[type="email"]')).toBeVisible();
    expect(await ownNotes(page)).toEqual(['<p>Bring this along</p>']);
    await expect(page.locator('.landing-note')).toHaveValue('Bring this along');
  });

  test('untouched, Try writing opens a blank note and the sample is not saved', async ({ page }) => {
    await page.goto('/');
    await page.getByRole('button', { name: /^try writing$/i }).first().click();
    await expect(page.getByRole('textbox', { name: 'Note body' })).toBeFocused();
    await expect(page.getByLabel('Note title')).toHaveValue('');
    expect((await ownNotes(page)).join('')).not.toContain('Martin');
  });
});

/** A sample card opens the note it shows in the Practice Space, caret at the end. */
test.describe('Landing sample card', () => {
  const CARD = { name: /^opening draft/i };
  const HERO_ID = 'starter-opening';

  const heroCopies = (page: Page) =>
    page.evaluate((id) => {
      const state = JSON.parse(window.localStorage.getItem('yidhan-demo-state') ?? '{"notes":[]}') as {
        notes: { localId: string; title: string }[];
      };
      return state.notes.filter((n) => n.localId === id);
    }, HERO_ID);

  test('opens the note it shows, with the caret at the end of the text, ready to type', async ({ page }) => {
    await page.goto('/');
    await page.getByRole('link', CARD).click();

    await expect(page.getByTestId('note-editor')).toBeVisible();
    await expect(page.getByLabel('Note title')).toHaveValue('Opening draft');
    const body = page.locator('.ProseMirror').first();
    await expect(body).toContainText('By nine, everyone in the building had received the same letter. Except Sam.');
    await expect(body).toContainText('[Try starting with the knock. Explain the letter later.]');
    await expect(body).toBeFocused();
    await expect(page).toHaveURL(/\/demo$/);

    await page.keyboard.type(' Then the knock.');
    await expect(body.locator('p').last()).toHaveText('[Try starting with the knock. Explain the letter later.] Then the knock.');
  });

  test('works on a phone too, and Try writing there still opens a blank draft', async ({ browser }) => {
    const context = await browser.newContext({ viewport: { width: 390, height: 844 }, isMobile: true, hasTouch: true });
    const page = await context.newPage();
    await page.goto('/');
    await page.getByRole('link', CARD).tap();
    await expect(page.getByLabel('Note title')).toHaveValue('Opening draft');
    await expect(page.locator('.ProseMirror').first()).toBeFocused();

    await page.goto('/');
    await page.getByRole('button', { name: /^try writing$/i }).first().tap();
    await expect(page.getByRole('textbox', { name: 'Note body' })).toBeFocused();
    await expect(page.getByLabel('Note title')).toHaveValue('');
    await context.close();
  });

  test('repeat taps reopen the same note: no duplicate, and an edit is kept', async ({ page }) => {
    await page.goto('/');
    await page.getByRole('link', CARD).click();
    await expect(page.getByLabel('Note title')).toHaveValue('Opening draft');
    await page.getByLabel('Note title').fill('My opening');
    await expect.poll(async () => (await heroCopies(page))[0]?.title).toBe('My opening');

    await page.goto('/');
    await page.getByRole('link', CARD).click();
    await expect(page.getByLabel('Note title')).toHaveValue('My opening');

    await page.goto('/');
    await page.getByRole('link', CARD).click();
    await expect(page.getByLabel('Note title')).toHaveValue('My opening');
    expect(await heroCopies(page)).toHaveLength(1);
  });

  test('a sample deleted earlier comes back once, beside the visitor’s other notes', async ({ page }) => {
    const now = Date.now();
    await page.addInitScript((now) => {
      if (window.localStorage.getItem('yidhan-demo-state')) return;
      window.localStorage.setItem(
        'yidhan-demo-state',
        JSON.stringify({
          version: 1,
          notes: [
            { localId: 'demo-mine', title: 'Something of mine', content: '<p>A line.</p>', pinned: false, tagIds: [], createdAt: now, updatedAt: now },
          ],
          tags: [],
          metadata: { createdAt: now, lastVisit: now, totalNotesCreated: 1, promptDismissedAt: null, ribbonDismissedAt: null },
        })
      );
    }, now);
    await page.goto('/');
    await page.getByRole('link', CARD).click();
    await expect(page.getByLabel('Note title')).toHaveValue('Opening draft');

    const ids = await page.evaluate(() =>
      (JSON.parse(window.localStorage.getItem('yidhan-demo-state')!) as { notes: { localId: string }[] }).notes.map((n) => n.localId)
    );
    expect(ids.sort()).toEqual(['demo-mine', 'starter-opening']);
  });

  test('Back returns to the landing page', async ({ page }) => {
    await page.goto('/');
    await page.getByRole('link', CARD).click();
    await expect(page.getByLabel('Note title')).toHaveValue('Opening draft');

    await page.goBack();
    await expect(page).toHaveURL(/\/$/);
    await expect(page.getByRole('heading', { name: /write anything\. we can’t read it/i })).toBeVisible();
  });

  test('a direct load opens the note, and a refresh afterwards does not reopen it', async ({ page }) => {
    await page.goto(`/demo/n/${HERO_ID}`);
    await expect(page.getByLabel('Note title')).toHaveValue('Opening draft');
    await expect(page.locator('.ProseMirror').first()).toBeFocused();
    await expect(page).toHaveURL(/\/demo$/);

    await page.reload();
    await expect(page.getByTestId('library-view')).toBeVisible();
    expect(await heroCopies(page)).toHaveLength(1);
  });
});
