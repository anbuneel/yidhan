import { test, expect, type Page } from '@playwright/test';

/**
 * Fonts in a real browser: which subset a note fetches, the real italic, the title,
 * the landing shell and the phone title. Runs in the Practice Space, so it needs no
 * account. `src/fonts.test.ts` checks the declarations; this checks what the browser
 * actually fetches and uses.
 */

/** Families Chrome actually drew a node with, from the DevTools protocol. */
async function usedFonts(page: Page, selector: string): Promise<string[]> {
  const cdp = await page.context().newCDPSession(page);
  await cdp.send('DOM.enable');
  await cdp.send('CSS.enable');
  const { root } = await cdp.send('DOM.getDocument', { depth: -1 });
  const { nodeId } = await cdp.send('DOM.querySelector', { nodeId: root.nodeId, selector });
  const { fonts } = await cdp.send('CSS.getPlatformFontsForNode', { nodeId });
  await cdp.detach();
  return fonts.map((font) => font.familyName);
}

function fontRequests(page: Page): string[] {
  const urls: string[] = [];
  page.on('request', (request) => {
    if (/\.woff2(\?|$)/.test(request.url())) urls.push(new URL(request.url()).pathname);
  });
  return urls;
}

async function openDraft(page: Page) {
  await page.goto('/');
  await page.getByRole('button', { name: /^try writing$/i }).first().click();
  await expect(page.getByTestId('note-editor')).toBeVisible();
}

async function writeBody(page: Page, text: string) {
  await page.getByTestId('rich-text-editor').click();
  await page.keyboard.type(text);
  await page.evaluate(() => document.fonts.ready);
}

/** Every request that left for another origin. Fonts are self-hosted, so none may be a font. */
function foreignRequests(page: Page, baseURL: string): string[] {
  const urls: string[] = [];
  page.on('request', (request) => {
    const url = new URL(request.url());
    if (!/^https?:$/.test(url.protocol)) return;
    if (url.origin !== new URL(baseURL).origin) urls.push(request.url());
  });
  return urls;
}

const NON_LATIN = /(piazzolla|commissioner)-(roman|italic)-(cyrillic|cyrillic-ext|greek|greek-ext|vietnamese|latin-ext)\b/;

test.describe('Cyrillic and Greek subsets', () => {
  test('a latin-only note fetches no Cyrillic, Greek or Literata file, and nothing from Google', async ({
    page,
    baseURL,
  }) => {
    const fonts = fontRequests(page);
    const foreign = foreignRequests(page, baseURL!);
    await openDraft(page);
    await page.getByPlaceholder(/untitled/i).fill('Plain words');
    await writeBody(page, 'Only latin letters here, nothing else.');

    // Give a late unicode-range fetch the chance to show up before asserting none did.
    await page.waitForLoadState('networkidle');
    expect(fonts.some((url) => /piazzolla-roman-latin\.woff2/.test(url))).toBe(true);
    expect(fonts.some((url) => /commissioner-roman-latin\.woff2/.test(url))).toBe(true);
    expect(fonts.filter((url) => NON_LATIN.test(url))).toEqual([]);
    expect(fonts.filter((url) => /literata/.test(url))).toEqual([]);
    expect(fonts.filter((url) => !/\/src\/assets\/fonts\//.test(url)), 'fonts from outside the app').toEqual([]);
    expect(foreign.filter((url) => /fonts\.(googleapis|gstatic)\.com|\.woff2?(\?|$)/.test(url))).toEqual([]);
  });

  test('a note with a Cyrillic word fetches only the Cyrillic roman file and draws the word in Piazzolla', async ({
    page,
  }) => {
    const fonts = fontRequests(page);
    await openDraft(page);
    await writeBody(page, 'Привет');

    await expect.poll(() => fonts.filter((url) => /piazzolla-roman-cyrillic\.woff2/.test(url)).length).toBeGreaterThan(0);
    // Not a system font: the browser drew the Cyrillic with the Piazzolla face.
    await expect.poll(() => usedFonts(page, '.ProseMirror p')).toEqual([expect.stringMatching(/^Piazzolla\b/)]);
    // And only the subset it needed: no italic, no Greek, no extended Cyrillic.
    await page.waitForLoadState('networkidle');
    expect(
      fonts.filter((url) => NON_LATIN.test(url) && !/piazzolla-roman-cyrillic\.woff2/.test(url))
    ).toEqual([]);
    expect(fonts.filter((url) => /literata/.test(url))).toEqual([]);
  });

  test('a note with a Greek word fetches only the Greek roman file', async ({ page }) => {
    const fonts = fontRequests(page);
    await openDraft(page);
    await writeBody(page, 'Καλημέρα');

    await expect.poll(() => fonts.filter((url) => /piazzolla-roman-greek\.woff2/.test(url)).length).toBeGreaterThan(0);
    await expect.poll(() => usedFonts(page, '.ProseMirror p')).toEqual([expect.stringMatching(/^Piazzolla\b/)]);
    await page.waitForLoadState('networkidle');
    expect(fonts.filter((url) => NON_LATIN.test(url) && !/piazzolla-roman-greek\.woff2/.test(url))).toEqual([]);
  });
});

test.describe('Real faces, not faked ones', () => {
  test('italic text loads the Piazzolla italic file and draws with it', async ({ page }) => {
    const fonts = fontRequests(page);
    await openDraft(page);
    await page.getByTestId('rich-text-editor').click();
    await page.keyboard.press('ControlOrMeta+i');
    await page.keyboard.type('slanted');
    await page.evaluate(() => document.fonts.ready);

    await expect.poll(() => fonts.filter((url) => /piazzolla-italic-latin\.woff2/.test(url)).length).toBeGreaterThan(0);
    const italicLoaded = await page.evaluate(() =>
      [...document.fonts].some((f) => f.family.includes('Piazzolla') && f.style === 'italic' && f.status === 'loaded')
    );
    expect(italicLoaded).toBe(true);
    await expect.poll(() => usedFonts(page, '.ProseMirror em').catch(() => [])).toEqual([expect.stringMatching(/^Piazzolla\b/)]);
  });
});

test.describe('Big titles', () => {
  test('the note title is Piazzolla at the title weight, from the text file: no display file exists', async ({ page }) => {
    const fonts = fontRequests(page);
    await openDraft(page);
    await page.getByPlaceholder(/untitled/i).fill('A title');
    await writeBody(page, 'Body text.');
    // Chrome reports no platform font for a textarea's value, so check the style.
    const title = page.locator('textarea[aria-label="Note title"]');
    expect(await title.evaluate((el) => getComputedStyle(el).fontFamily)).toMatch(/^"?Piazzolla"?, /);
    expect(await title.evaluate((el) => getComputedStyle(el).fontWeight)).toBe('550');
    // The note text keeps its own weight.
    expect(await page.locator('.ProseMirror p').evaluate((el) => getComputedStyle(el).fontWeight)).not.toBe('550');
    await page.waitForLoadState('networkidle');
    expect(fonts.filter((url) => /display/.test(url))).toEqual([]);
  });

  test('draws the landing headline at the title weight, with no faked weight', async ({ page }) => {
    await page.goto('/');
    const headline = page.locator('.landing-headline');
    await expect(headline).toBeVisible();
    expect(await headline.evaluate((el) => getComputedStyle(el).fontWeight)).toBe('550');
    await expect.poll(() => usedFonts(page, '.landing-headline')).toEqual([expect.stringMatching(/^Piazzolla\b/)]);
  });
});

test.describe('The landing shell', () => {
  const FONT_PROPS = ['fontFamily', 'fontWeight', 'fontSize', 'fontStyle', 'letterSpacing', 'lineHeight'] as const;
  const typeOf = (page: Page, selector: string) =>
    page.locator(selector).first().evaluate(
      (el, props) => {
        const style = getComputedStyle(el);
        const range = document.createRange();
        range.selectNodeContents(el);
        return {
          ...Object.fromEntries(props.map((prop) => [prop, style[prop]])),
          text: el.textContent?.replace(/\s+/g, ' ').trim(),
          width: Math.round(range.getBoundingClientRect().width),
        };
      },
      [...FONT_PROPS]
    );

  // Shell selector, then the React element that replaces it.
  const PAIRS: [string, string][] = [
    ['.boot-hero h1', '.landing-headline'],
    ['.boot-cta', '.landing-cta'],
    ['.boot-label', '.landing-half-label'],
    ['.boot-micro', '.landing-micro'],
  ];

  test('paints with the font React then renders with, so nothing swaps on mount', async ({ browser, baseURL }) => {
    // The shell alone: JavaScript off, so React never replaces it.
    const still = await browser.newContext({ javaScriptEnabled: false, viewport: { width: 1280, height: 800 } });
    const shell = await still.newPage();
    const shellFonts = fontRequests(shell);
    await shell.goto(baseURL! + '/');
    await expect(shell.locator('.boot-hero h1')).toBeVisible();
    await shell.waitForLoadState('networkidle');
    const before = await Promise.all(PAIRS.map(([selector]) => typeOf(shell, selector)));
    const shellDrew = await usedFonts(shell, '.boot-hero h1');
    const shellCta = await usedFonts(shell, '.boot-cta');
    await still.close();

    const live = await browser.newContext({ viewport: { width: 1280, height: 800 } });
    const page = await live.newPage();
    await page.goto(baseURL! + '/');
    await expect(page.locator('.landing-headline')).toBeVisible();
    await expect(page.locator('.boot-landing')).toHaveCount(0);
    await page.evaluate(() => document.fonts.ready);
    const after = await Promise.all(PAIRS.map(([, selector]) => typeOf(page, selector)));
    const reactDrew = await usedFonts(page, '.landing-headline');
    const reactCta = await usedFonts(page, '.landing-cta');
    await live.close();

    expect(before).toEqual(after);
    expect(shellDrew).toEqual([expect.stringMatching(/^Piazzolla\b/)]);
    expect(reactDrew).toEqual(shellDrew);
    expect(shellCta).toEqual([expect.stringMatching(/^Commissioner\b/)]);
    expect(reactCta).toEqual(shellCta);
    // The shell needs two font files, the two index.html preloads.
    expect([...shellFonts].sort()).toEqual([
      '/src/assets/fonts/commissioner-roman-latin.woff2',
      '/src/assets/fonts/piazzolla-roman-latin.woff2',
    ]);
  });
});

test.describe('The phone title', () => {
  test.use({ viewport: { width: 390, height: 844 } });

  const px = (page: Page, selector: string) =>
    page.locator(selector).first().evaluate((el) => parseFloat(getComputedStyle(el).fontSize));

  test('is larger than the note text', async ({ page }) => {
    await openDraft(page);
    await writeBody(page, 'Body text.');
    const title = await px(page, 'textarea[aria-label="Note title"]');
    const body = await px(page, '.ProseMirror p');
    expect(title).toBeGreaterThan(body);
  });

  test('leaves every input at 16px or more, so iOS does not zoom', async ({ page }) => {
    await page.goto('/demo');
    await expect(page.getByTestId('library-view')).toBeVisible();
    // Measure every search box, shown or not: the rule applies by width, not by visibility.
    const searches = page.getByPlaceholder(/search notes/i);
    expect(await searches.count()).toBeGreaterThan(0);
    for (const size of await searches.evaluateAll((els) => els.map((el) => parseFloat(getComputedStyle(el).fontSize)))) {
      expect(size).toBeGreaterThanOrEqual(16);
    }

    await page.goto('/');
    await page.getByRole('button', { name: /sign in/i }).first().click();
    const dialog = page.getByRole('dialog');
    for (const field of [dialog.getByLabel(/^email$/i), dialog.getByLabel(/^password$/i)]) {
      await expect(field).toBeVisible();
      expect(await field.evaluate((el) => parseFloat(getComputedStyle(el).fontSize))).toBeGreaterThanOrEqual(16);
    }
  });
});

/**
 * Which words get which font (type plan, step 3). The writer's words are Piazzolla;
 * what you press or scan is Commissioner. Most cases check where the sans must not
 * reach: the note, the title, the card's words, print, the shared note page.
 */
test.describe('Note words in the serif, the interface in the sans', () => {
  const SERIF = /^"?Piazzolla"?,/;
  const SANS = /^"?Commissioner"?,/;
  const family = (page: Page, selector: string) =>
    page.locator(selector).first().evaluate((el) => getComputedStyle(el).fontFamily);

  /** Every visible element whose own text is drawn in the sans and set italic. The
   *  Italic button's "I" is the one exception: a sample of the style it applies. */
  const slantedSans = (page: Page) =>
    page.evaluate(() =>
      [...document.querySelectorAll<HTMLElement>('body *')]
        .filter((el) => [...el.childNodes].some((n) => n.nodeType === 3 && n.textContent!.trim()))
        .filter((el) => {
          const style = getComputedStyle(el);
          if (el.closest('[aria-label^="Italic"]')) return false;
          return /Commissioner/.test(style.fontFamily.split(',')[0]) && style.fontStyle !== 'normal' && el.offsetParent;
        })
        .map((el) => `${el.tagName.toLowerCase()}.${el.className}: ${el.textContent!.trim().slice(0, 30)}`)
    );

  test('library: card titles and excerpts are serif; dates, tags, search and buttons are sans', async ({ page }) => {
    await page.goto('/demo');
    // A phone shows a one-line excerpt, a laptop the rich preview: the same words.
    const excerpt = page.getByText(/^By nine, everyone in the building/).first();
    await expect(excerpt).toBeVisible();
    await page.evaluate(() => document.fonts.ready);

    expect(await family(page, '[role="group"] h3')).toMatch(SERIF);
    expect(await excerpt.evaluate((el) => getComputedStyle(el).fontFamily)).toMatch(SERIF);
    await expect.poll(() => usedFonts(page, '[role="group"] h3')).toEqual([expect.stringMatching(/^Piazzolla\b/)]);

    const date = page.locator('[role="group"] time').first();
    expect(await date.evaluate((el) => getComputedStyle(el).fontFamily)).toMatch(SANS);
    expect(await date.evaluate((el) => getComputedStyle(el).fontStyle)).toBe('normal');
    expect(await page.getByRole('textbox', { name: 'Search notes' }).evaluate((el) => getComputedStyle(el).fontFamily)).toMatch(SANS);
    expect(await page.getByRole('button', { name: /^sign in$/i }).first().evaluate((el) => getComputedStyle(el).fontFamily)).toMatch(SANS);
    expect(await page.getByText('Ideas', { exact: true }).first().evaluate((el) => getComputedStyle(el).fontFamily)).toMatch(SANS);
    await expect.poll(() => usedFonts(page, '[role="group"] time')).toEqual([expect.stringMatching(/^Commissioner\b/)]);
    expect(await slantedSans(page)).toEqual([]);

    // The list view: the row's words are serif, its date sans.
    await page.getByRole('button', { name: / list$/i }).click();
    await expect(page.locator('.note-row-date').first()).toBeVisible();
    expect(await family(page, '.note-row-date')).toMatch(SANS);
    expect(await page.locator('.note-row-date').first().evaluate((el) => getComputedStyle(el).fontStyle)).toBe('normal');
    expect(await slantedSans(page)).toEqual([]);
  });

  test('editor: title and note text are serif; toolbar, tag row and save status are sans', async ({ page }) => {
    await openDraft(page);
    await page.getByPlaceholder(/untitled/i).fill('A title');
    await writeBody(page, 'Body text.');

    expect(await family(page, 'textarea[aria-label="Note title"]')).toMatch(SERIF);
    await expect.poll(() => usedFonts(page, '.ProseMirror p')).toEqual([expect.stringMatching(/^Piazzolla\b/)]);
    expect(await family(page, '[data-save-status]')).toMatch(SANS);
    expect(await page.getByRole('button', { name: /^add tag$/i }).evaluate((el) => getComputedStyle(el).fontFamily)).toMatch(SANS);
    expect(await page.getByRole('button', { name: /^bold/i }).first().evaluate((el) => getComputedStyle(el).fontFamily)).toMatch(SANS);
    expect(await slantedSans(page)).toEqual([]);
  });

  test('the writer\'s font changes the note text and nothing in the interface', async ({ page }) => {
    await openDraft(page);
    await writeBody(page, 'Typed words.');
    await page.evaluate(() => document.documentElement.setAttribute('data-writing-font', 'mono'));
    await expect.poll(() => usedFonts(page, '.ProseMirror p')).toEqual([expect.stringMatching(/^Courier Prime\b/)]);
    expect(await family(page, '[data-save-status]')).toMatch(SANS);
    expect(await page.getByRole('button', { name: /^add tag$/i }).evaluate((el) => getComputedStyle(el).fontFamily)).toMatch(SANS);
    expect(await family(page, 'textarea[aria-label="Note title"]')).toMatch(SERIF);
  });

  test('print: the title and the note text are serif', async ({ page }) => {
    await openDraft(page);
    await page.getByPlaceholder(/untitled/i).fill('Printed');
    await writeBody(page, 'On paper.');
    await page.emulateMedia({ media: 'print' });
    expect(await family(page, '.editor-print-title')).toMatch(SERIF);
    expect(await family(page, '.ProseMirror p')).toMatch(SERIF);
  });

  test('landing: paragraphs and the hint under the buttons are serif; buttons and labels are sans', async ({ page }) => {
    await page.goto('/');
    await expect(page.locator('.landing-cta').first()).toBeVisible();
    await page.evaluate(() => document.fonts.ready);
    for (const selector of ['.landing-sub', '.landing-micro', '.landing-note', '.landing-sample-text', '.landing-fact dd']) {
      expect(await family(page, selector), selector).toMatch(SERIF);
    }
    for (const selector of ['.landing-cta', '.landing-text-action', '.landing-half-label', '.landing-library-bar', '.landing-phone-bar', '.landing-nav-link']) {
      expect(await family(page, selector), selector).toMatch(SANS);
    }
    expect(await slantedSans(page)).toEqual([]);
  });

  test('a shared note: its title and text are serif', async ({ page, baseURL }) => {
    const token = 'AbCdEfGhIjKlMnOpQrStUv';
    await page.goto('/');
    // Encrypt a share in the page with the app's own code, as the sender's browser would.
    const { row, key } = await page.evaluate(async (token) => {
      const encryption = await import('/src/lib/encryption.ts');
      const base64 = await import('/src/lib/base64.ts');
      const shareKey = encryption.generateShareKey();
      const sealed = await encryption.encryptSharePayload(token, shareKey, {
        version: 1,
        title: 'A shared letter',
        content: '<p>Words someone wrote.</p>',
        tags: [],
        sharedAt: new Date().toISOString(),
      });
      return {
        row: { encrypted_payload: sealed.ciphertext, iv: sealed.iv, encryption_version: sealed.version },
        key: base64.toBase64Url(shareKey),
      };
    }, token);
    await page.route('**/rest/v1/rpc/fetch_shared_note*', (route) =>
      route.fulfill({ status: 200, contentType: 'application/json', body: JSON.stringify([row]) })
    );
    await page.goto(`${baseURL}/s/${token}#k=${key}`);
    await expect(page.locator('.shared-note-content')).toContainText('Words someone wrote.');
    expect(await family(page, '.shared-note-content')).toMatch(SERIF);
    expect(await page.getByRole('heading', { name: 'A shared letter' }).evaluate((el) => getComputedStyle(el).fontFamily)).toMatch(SERIF);
    expect(await slantedSans(page)).toEqual([]);
  });
});
