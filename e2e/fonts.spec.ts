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

const NON_LATIN = /piazzolla-(roman|italic)-(cyrillic|cyrillic-ext|greek|greek-ext|vietnamese|latin-ext)\b/;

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
    await still.close();

    const live = await browser.newContext({ viewport: { width: 1280, height: 800 } });
    const page = await live.newPage();
    await page.goto(baseURL! + '/');
    await expect(page.locator('.landing-headline')).toBeVisible();
    await expect(page.locator('.boot-landing')).toHaveCount(0);
    await page.evaluate(() => document.fonts.ready);
    const after = await Promise.all(PAIRS.map(([, selector]) => typeOf(page, selector)));
    const reactDrew = await usedFonts(page, '.landing-headline');
    await live.close();

    expect(before).toEqual(after);
    expect(shellDrew).toEqual([expect.stringMatching(/^Piazzolla\b/)]);
    expect(reactDrew).toEqual(shellDrew);
    // The shell needs one font file, the one index.html preloads.
    expect(shellFonts).toEqual(['/src/assets/fonts/piazzolla-roman-latin.woff2']);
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
