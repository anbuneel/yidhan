import { test, expect, type Page } from '@playwright/test';
import { changelog } from '../src/data/changelog';
import { roadmap } from '../src/data/roadmap';

/**
 * Item 60: the public pages are readable with JavaScript off. Each has a static
 * document built from the page component (src/prerender/publicPageDocument.tsx), served
 * by the dev server here and written to dist/<page>.html by the build. With JavaScript
 * on, boot.js hides the static copy and the app renders the page as before.
 */

const PAGES = [
  { path: '/privacy', heading: 'Privacy', text: /how yidhan handles your data, honestly and simply/i, title: 'Privacy · Yidhan' },
  { path: '/terms', heading: 'Terms', text: /plain language, no legalese/i, title: 'Terms · Yidhan' },
  { path: '/support', heading: 'Support', text: /questions, issues, or just want to say hello/i, title: 'Support · Yidhan' },
  {
    path: '/security',
    heading: 'Security',
    text: /what is protected, what is visible, and what we have not solved yet/i,
    title: 'Security · Yidhan',
  },
  { path: '/changelog', heading: "What's new", text: /every release, newest first/i, title: 'Changelog · Yidhan' },
  { path: '/roadmap', heading: 'Roadmap', text: /what has shipped, and what is planned/i, title: 'Roadmap · Yidhan' },
  { path: '/compare', heading: 'Compare note and writing apps', text: /we make yidhan, so check our work/i, title: 'Compare apps · Yidhan' },
];

const APP_SHELL_MODULE = '**/src/shells/AppShell.tsx*';

async function expectLandingShell(page: Page) {
  await expect(page.locator('.boot-landing')).toHaveCount(1);
  await expect(
    page.getByRole('heading', { level: 1, name: /write anything\. we can’t read it/i })
  ).toBeVisible();
  await expect(page.locator('.static-page')).toHaveCount(0);
}

test.describe('Public pages without JavaScript', () => {
  test.use({ javaScriptEnabled: false });

  for (const { path, heading, text, title } of PAGES) {
    test(`${path} shows its own content, not the landing shell`, async ({ page }) => {
      await page.goto(path);

      await expect(page.getByRole('heading', { level: 1, name: heading, exact: true })).toBeVisible();
      await expect(page.getByText(text)).toBeVisible();
      await expect(page).toHaveTitle(title);
      await expect(page.locator('.boot-landing')).toHaveCount(0);
      await expect(page.getByText(/write anything\./i)).toHaveCount(0);
      // Controls that need JavaScript are not offered.
      await expect(page.getByTestId('theme-toggle')).toBeHidden();
      await expect(page.getByRole('button', { name: /sign in/i })).toBeHidden();
    });
  }

  test('/changelog shows the current entries, not faded out', async ({ page }) => {
    await page.goto('/changelog');

    const [latest] = changelog;
    // Releases are grouped by day; a day's versions show in small text beside its date.
    await expect(page.getByTestId('changelog-versions').filter({ hasText: latest.version }).first()).toBeVisible();
    await expect(page.getByText(latest.changes[0].text, { exact: true })).toBeVisible();
    // Items fade in from an IntersectionObserver in the app; here nothing runs it.
    await expect(page.locator('.changelog-item').first()).not.toHaveCSS('opacity', '0');
    const oldest = changelog[changelog.length - 1];
    await expect(page.getByTestId('changelog-versions').filter({ hasText: oldest.version })).toHaveCount(1);
  });

  test('/roadmap shows the current roadmap, not faded out', async ({ page }) => {
    await page.goto('/roadmap');

    for (const item of roadmap) {
      await expect(page.getByText(item.title, { exact: true })).toHaveCount(1);
    }
    await expect(page.getByText(roadmap[0].title, { exact: true })).toBeVisible();
    await expect(page.locator('.roadmap-item').first()).not.toHaveCSS('opacity', '0');
  });

  test('footer links are real links between the pages', async ({ page }) => {
    await page.goto('/privacy');

    await page.getByRole('link', { name: 'Terms', exact: true }).click();
    await expect(page).toHaveURL(/\/terms$/);
    await expect(page.getByRole('heading', { level: 1, name: 'Terms', exact: true })).toBeVisible();

    await page.getByRole('link', { name: 'Changelog', exact: true }).click();
    await expect(page).toHaveURL(/\/changelog$/);
    await expect(page.getByRole('heading', { level: 1, name: "What's new" })).toBeVisible();
  });

  test('the theme follows the OS preference', async ({ browser }) => {
    for (const [colorScheme, background] of [
      ['dark', 'rgb(21, 28, 24)'],
      ['light', 'rgb(242, 247, 240)'],
    ] as const) {
      const context = await browser.newContext({ javaScriptEnabled: false, colorScheme });
      const page = await context.newPage();
      await page.goto('/privacy');
      await expect(page.locator('.static-page > div').first()).toHaveCSS('background-color', background);
      await context.close();
    }
  });

  test('/ still shows the landing shell', async ({ page }) => {
    await page.goto('/');
    await expectLandingShell(page);
  });

  for (const path of ['/demo', '/s/abc', '/no-such-page', '/privacy/extra']) {
    test(`${path} gets no static page document`, async ({ page }) => {
      await page.goto(path);
      await expectLandingShell(page);
    });
  }
});

test.describe('Public pages with JavaScript', () => {
  for (const { path, heading, title } of PAGES) {
    test(`${path} renders in the public shell, with the static copy replaced`, async ({ page }) => {
      const appShellRequests: string[] = [];
      page.on('request', (request) => {
        if (request.url().includes('/src/shells/AppShell.tsx')) appShellRequests.push(request.url());
      });
      await page.goto(path);

      await expect(page.getByRole('heading', { level: 1, name: heading, exact: true })).toBeVisible();
      await expect(page.getByRole('heading', { level: 1 })).toHaveCount(1);
      await expect(page.locator('.static-page')).toHaveCount(0);
      await expect(page.getByTestId('theme-toggle')).toBeVisible();
      await expect(page).toHaveTitle(title);
      expect(appShellRequests).toEqual([]);
    });
  }

  test('the static copy is hidden before the app renders', async ({ page }) => {
    // Paused before the bundle can run: only boot.js has had its say.
    await page.route('**/src/main.tsx', (route) => route.abort());
    await page.goto('/privacy', { waitUntil: 'domcontentloaded' });

    await expect(page.locator('html')).toHaveClass(/boot-hidden/);
    await expect(page.locator('.static-page')).toHaveCount(1);
    await expect(page.locator('.static-page')).toBeHidden();
  });

  test('theme toggle, home and sign-in work as before', async ({ page }) => {
    await page.goto('/privacy');
    await expect(page.getByRole('heading', { level: 1, name: 'Privacy', exact: true })).toBeVisible();

    const html = page.locator('html');
    const before = await html.getAttribute('data-theme');
    await page.getByTestId('theme-toggle').click();
    await expect(html).not.toHaveAttribute('data-theme', before ?? '');

    // Sign in hands over to the app shell, which opens the auth modal. The modal needs
    // Supabase configured; the handoff is what this page owns.
    const appShell = page.waitForRequest(APP_SHELL_MODULE);
    await page.getByRole('button', { name: /sign in/i }).click();
    await appShell;
  });

  test('the logo leads home to the landing page', async ({ page }) => {
    await page.goto('/terms');
    await expect(page.getByRole('heading', { level: 1, name: 'Terms', exact: true })).toBeVisible();

    await page.getByRole('banner').getByRole('button', { name: /yidhan/i }).click();
    await expect(page).toHaveURL(/\/$/);
    await expect(page.getByRole('button', { name: /^try writing$/i }).first()).toBeVisible();
  });

  test('a signed-in-looking visitor on /privacy still starts the app shell', async ({ page }) => {
    await page.addInitScript(() => {
      window.localStorage.setItem('sb-test-auth-token', '{}');
    });
    const appShell = page.waitForRequest(APP_SHELL_MODULE);
    await page.goto('/privacy');

    await appShell;
    await expect(page.locator('.static-page')).toHaveCount(0);
  });
});

test.describe('Public page fonts, JavaScript off against JavaScript on', () => {
  const type = (page: Page, selector: string) =>
    page.locator(selector).first().evaluate((el) => {
      const style = getComputedStyle(el);
      return { family: style.fontFamily, weight: style.fontWeight, size: style.fontSize, spacing: style.letterSpacing };
    });

  for (const { path } of PAGES) {
    test(`${path} paints with the font the app renders it with, from this origin only`, async ({ browser, baseURL }) => {
      const origin = new URL(baseURL!).origin;
      const still = await browser.newContext({ javaScriptEnabled: false });
      const doc = await still.newPage();
      const fonts: string[] = [];
      const foreign: string[] = [];
      doc.on('request', (request) => {
        const url = new URL(request.url());
        if (/^https?:$/.test(url.protocol) && url.origin !== origin) foreign.push(request.url());
        if (/\.woff2(\?|$)/.test(url.pathname)) fonts.push(url.pathname);
      });
      await doc.goto(baseURL! + path);
      await expect(doc.locator('.static-page h1')).toBeVisible();
      await doc.waitForLoadState('networkidle');
      const staticHeading = await type(doc, '.static-page h1');
      const staticText = await type(doc, '.static-page p');
      await still.close();

      expect(staticHeading.family).toMatch(/^"?Piazzolla"?, /);
      expect(staticText.family).toMatch(/^"?Piazzolla"?, /);
      // Latin pages: Piazzolla's latin files, Commissioner's latin roman for the
      // links and labels, and Courier Prime where a page shows code. No Cyrillic or
      // Greek subset, no Literata, and nothing from Google.
      expect(fonts.some((url) => /\/piazzolla-roman-latin[.-]/.test(url))).toBe(true);
      expect(
        fonts.filter((url) => !/\/(piazzolla-(roman|italic)|commissioner-roman|courier-prime-[a-z]+)-latin[.-]/.test(url))
      ).toEqual([]);
      expect(foreign).toEqual([]);

      const live = await browser.newContext();
      const page = await live.newPage();
      await page.goto(baseURL! + path);
      await expect(page.locator('.static-page')).toHaveCount(0);
      await expect(page.getByRole('heading', { level: 1 })).toBeVisible();
      expect(await type(page, 'h1')).toEqual(staticHeading);
      await live.close();
    });
  }
});
