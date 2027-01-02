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
        page.getByRole('heading', { name: /^start with a sentence\.$/i })
      ).toBeVisible();
      await expect(page.getByText(/yidhan is a writing app for notes, drafts and letters/i)).toBeVisible();
      await expect(page.getByRole('link', { name: /^open the editor$/i })).toHaveAttribute('href', '/demo/new');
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

  for (const [width, height] of [[1280, 800], [1280, 640], [390, 844], [360, 640]]) {
    test(`the whole offer is inside the first screen, clear of the note (${width}x${height})`, async ({ page }) => {
      await page.setViewportSize({ width, height });
      await page.goto('/');
      const note = (await page.locator('.landing-note').boundingBox())!;
      const offer = (await page.locator('.landing-offer').boundingBox())!;
      expect(note.y + note.height).toBeLessThanOrEqual(offer.y + 24);
      const button = (await page.locator('.landing-offer .landing-cta').boundingBox())!;
      expect(button.y + button.height).toBeLessThan(height);
    });
  }

  test('hard-loading /demo/n/<id> opens that starter note directly in the practice space', async ({ page }) => {
    await page.goto('/demo/n/starter-revision');
    await expect(page.getByTestId('note-editor')).toBeVisible();
    await expect(page.getByLabel('Note title')).toHaveValue('Revision notes');
    await expect(page).toHaveURL(/\/demo$/);
  });

  for (const [width, height] of [[1440, 900], [820, 1180], [390, 844]]) {
    test(`the shell and the page lay out the first screen the same, so nothing jumps (${width}x${height})`, async ({ page }) => {
      const boxes = (selectors: string[]) =>
        page.evaluate(
          (list) => list.map((selector) => {
            const { x, y, width, height } = document.querySelector(selector)!.getBoundingClientRect();
            return [x, y, width, height].map(Math.round);
          }),
          selectors
        );
      await page.setViewportSize({ width, height });
      await page.route(/\/src\/main\.tsx/, (route) => route.abort());
      await page.goto('/');
      await page.evaluate(() => document.fonts.ready);
      const shell = await boxes(['.boot-hero', '.boot-hero h1', '.boot-note', '.boot-sub', '.boot-micro', '.boot-cta']);

      await page.unroute(/\/src\/main\.tsx/);
      await page.goto('/');
      await expect(page.locator('.landing-sheet')).toBeVisible();
      await page.evaluate(() => document.fonts.ready);
      const sheet = (name: string) => `.landing-sheet .landing-${name}`;
      expect(
        await boxes(['.landing-sheet', sheet('headline'), sheet('note'), sheet('sub'), sheet('micro'), sheet('cta')])
      ).toEqual(shell);
    });
  }
});

/** Scroll to a share of the way down the landing page's one continuous shot. */
async function scrollShot(page: Page, share: number) {
  await page.evaluate((share) => {
    const height = (name: string) => document.querySelector<HTMLElement>(name)!.offsetHeight;
    window.scrollTo(0, (height('.landing-track') - height('.landing-stage')) * share);
  }, share);
}

/**
 * The page is one note. What is typed on the first screen follows the visitor down the page,
 * and goes with them into the Practice Space or sign-up.
 */
test.describe('Landing note', () => {
  const ownNotes = (page: Page) =>
    page.evaluate(() => {
      const state = JSON.parse(window.localStorage.getItem('yidhan-demo-state') ?? '{"notes":[]}') as {
        notes: { localId: string; content: string }[];
      };
      return state.notes.filter((n) => !n.localId.startsWith('starter-')).map((n) => n.content);
    });
  const note = (page: Page) => page.getByRole('textbox', { name: 'Your note' });

  test('a letter key starts the note, and the words open in the editor with their blank line', async ({ page }) => {
    await page.goto('/');
    await expect(note(page)).toBeVisible();
    await page.keyboard.type('Call the <bank> & ask');
    await page.keyboard.press('Enter');
    await page.keyboard.press('Enter');
    await page.keyboard.type('Then lunch');
    expect(await note(page).innerText()).toBe('Call the <bank> & ask\n\nThen lunch');
    expect(await ownNotes(page)).toEqual([]);

    await page.getByRole('link', { name: 'keep writing in the editor' }).click();
    const body = page.locator('.ProseMirror').first();
    await expect(body).toBeFocused();
    await expect(body.locator('p')).toHaveText(['Call the <bank> & ask', '', 'Then lunch']);
    await page.keyboard.type(' out');
    await expect.poll(() => ownNotes(page)).toEqual(['<p>Call the &lt;bank&gt; &amp; ask</p><p></p><p>Then lunch out</p>']);

    // Back on the page, the words are still there.
    await page.goBack();
    await expect(note(page)).toContainText('Call the <bank> & ask');
  });

  test('the note stays on screen down the page: a device, a card, a search, and open again', async ({ page }) => {
    await page.goto('/');
    await expect(note(page)).toBeVisible();
    await page.keyboard.type('My grandmother kept every letter.');
    const sheet = page.locator('.landing-sheet');
    const stage = page.locator('.landing-stage');
    const first = (await sheet.boundingBox())!;
    const theme = await stage.getAttribute('data-theme');

    await scrollShot(page, 0.33);
    await expect(stage).not.toHaveAttribute('data-theme', theme!);
    await expect.poll(async () => (await sheet.boundingBox())!.width).toBeLessThan(first.width - 20);
    expect(Math.round((await stage.boundingBox())!.y)).toBe(0);

    await scrollShot(page, 0.76);
    await expect(stage).toHaveAttribute('data-theme', theme!);
    await expect(page.locator('.landing-typed')).toHaveText('grandmother');
    await expect(sheet).toBeInViewport({ ratio: 1 });
    // A card like the ones it was among, down to each corner.
    const corners = (name: string) =>
      page.locator(name).first().evaluate((el) => {
        const style = getComputedStyle(el);
        return [style.borderTopLeftRadius, style.borderTopRightRadius, style.borderBottomRightRadius, style.borderBottomLeftRadius];
      });
    expect(await corners('.landing-sheet')).toEqual(await corners('.landing-other'));

    await scrollShot(page, 1);
    await expect.poll(async () => Math.round((await sheet.boundingBox())!.width)).toBe(Math.round(first.width));
    await expect(note(page)).toContainText('My grandmother');

    await scrollShot(page, 0);
    await expect.poll(async () => await sheet.boundingBox()).toEqual(first);
  });

  test('pasted markup stays text', async ({ page }) => {
    await page.goto('/');
    await note(page).click();
    await page.evaluate(() => {
      const data = new DataTransfer();
      data.setData('text/plain', '<img src=x> one');
      data.setData('text/html', '<img src=x> <b>one</b>');
      document.activeElement!.dispatchEvent(new ClipboardEvent('paste', { clipboardData: data, bubbles: true, cancelable: true }));
    });
    await expect(note(page)).toHaveText('<img src=x> one');
    await expect(note(page).locator('img, b')).toHaveCount(0);
  });

  test('sign-in opens over the page part way down, and the page does not move or take the keys', async ({ page }) => {
    await page.goto('/');
    await expect(note(page)).toBeVisible();
    await page.getByRole('button', { name: 'Sign in' }).click();
    await expect(page.locator('input[type="email"]')).toBeVisible();
    await page.evaluate(() => (document.activeElement as HTMLElement | null)?.blur());
    await page.keyboard.press('a');
    // By class: the dialog hides the page behind it from roles.
    await expect(page.locator('.landing-note')).toContainText('By nine, everyone');
    await page.keyboard.press('Escape');
    await expect(page.locator('input[type="email"]')).toBeHidden();

    await scrollShot(page, 0.33);
    await page.locator('.landing-top').getByRole('button', { name: 'Create an account' }).click();
    await expect(page.locator('input[type="email"]')).toBeVisible();
    expect(Math.round((await page.locator('.landing-stage').boundingBox())!.y)).toBe(0);
  });

  test('Create an account keeps the words for the new account', async ({ page }) => {
    await page.goto('/');
    await note(page).fill('Bring this along');
    await page.getByRole('button', { name: 'Create an account' }).first().click();
    await expect(page.locator('input[type="email"]')).toBeVisible();
    expect(await ownNotes(page)).toEqual(['<p>Bring this along</p>']);
    await expect(page.locator('.landing-note')).toHaveText('Bring this along');
  });

  test('untouched, Try writing opens a blank note and the sample is not saved', async ({ page }) => {
    await page.goto('/');
    await page.getByRole('button', { name: /^try writing$/i }).click();
    await expect(page.getByRole('textbox', { name: 'Note body' })).toBeFocused();
    await expect(page.getByLabel('Note title')).toHaveValue('');
    expect((await ownNotes(page)).join('')).not.toContain('By nine');
  });

  test('leaving the page part way down does not leave its colours on the app', async ({ page }) => {
    await page.goto('/');
    await expect(note(page)).toBeVisible();
    const edges = () => page.evaluate(() => [document.documentElement, document.body].map((el) => el.style.backgroundColor));
    await page.evaluate(() => window.scrollTo(0, document.body.scrollHeight));
    await expect.poll(edges).toEqual(['rgb(22, 48, 38)', 'rgb(22, 48, 38)']);
    await page.getByRole('button', { name: 'Support' }).click();
    await expect(page).toHaveURL(/\/support$/);
    await expect(page.locator('.landing-stage')).toHaveCount(0);
    expect(await edges()).toEqual(['', '']);
  });

  test('the page still reads, and keeps the words, when the scroll code cannot load', async ({ page }) => {
    await page.route(/landingStage/, (route) => route.abort());
    await page.goto('/');
    await expect(note(page)).toBeVisible();
    await page.keyboard.type('Still here');
    await expect(page.locator('.landing-still')).toBeVisible();
    expect(await page.evaluate(() => document.querySelector<HTMLElement>('.landing-track')!.offsetHeight)).toBeLessThan(1400);
    await page.getByText('It works on a plane.').scrollIntoViewIfNeeded();
    await expect(page.getByText('It works on a plane.')).toBeInViewport();
    await expect(note(page)).toHaveText('Still here');
  });

  test('works by touch', async ({ browser }) => {
    const context = await browser.newContext({ viewport: { width: 390, height: 844 }, isMobile: true, hasTouch: true });
    const page = await context.newPage();
    await page.goto('/');
    await expect(page.getByText('Tap the page and write')).toBeVisible();
    // The blank part of the sheet, not the words.
    await page.touchscreen.tap(200, 430);
    await expect(note(page)).toBeFocused();
    await page.keyboard.type('On the bus');
    await expect(note(page)).toHaveText('On the bus');
    await page.getByRole('link', { name: 'keep writing in the editor' }).tap();
    await expect(page.locator('.ProseMirror').first()).toHaveText('On the bus');
    await context.close();
  });
});

/** A starter note opens in the Practice Space from its own address, caret at the end. */
test.describe('Starter note link', () => {
  const HERO_ID = 'starter-opening';

  const heroCopies = (page: Page) =>
    page.evaluate((id) => {
      const state = JSON.parse(window.localStorage.getItem('yidhan-demo-state') ?? '{"notes":[]}') as {
        notes: { localId: string; title: string }[];
      };
      return state.notes.filter((n) => n.localId === id);
    }, HERO_ID);

  test('a direct load opens the note, and a refresh afterwards does not reopen it', async ({ page }) => {
    await page.goto(`/demo/n/${HERO_ID}`);
    await expect(page.getByLabel('Note title')).toHaveValue('Opening draft');
    await expect(page.locator('.ProseMirror').first()).toBeFocused();
    await expect(page).toHaveURL(/\/demo$/);

    await page.reload();
    await expect(page.getByTestId('library-view')).toBeVisible();
    expect(await heroCopies(page)).toHaveLength(1);
  });

  test('opening it again reopens the same note: no duplicate, and an edit is kept', async ({ page }) => {
    await page.goto(`/demo/n/${HERO_ID}`);
    await page.getByLabel('Note title').fill('My opening');
    await expect.poll(async () => (await heroCopies(page))[0]?.title).toBe('My opening');

    await page.goto(`/demo/n/${HERO_ID}`);
    await expect(page.getByLabel('Note title')).toHaveValue('My opening');
    expect(await heroCopies(page)).toHaveLength(1);
  });

  test('a starter deleted earlier comes back once, beside the visitor’s other notes', async ({ page }) => {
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
    }, Date.now());
    await page.goto(`/demo/n/${HERO_ID}`);
    await expect(page.getByLabel('Note title')).toHaveValue('Opening draft');

    const ids = await page.evaluate(() =>
      (JSON.parse(window.localStorage.getItem('yidhan-demo-state')!) as { notes: { localId: string }[] }).notes.map((n) => n.localId)
    );
    expect(ids.sort()).toEqual(['demo-mine', 'starter-opening']);
  });
});
