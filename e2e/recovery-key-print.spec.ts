import { expect, test, type Page } from '@playwright/test';

/**
 * Printing a recovery key, on paper styles. Settings needs an account, so this mounts
 * the real key screen in the real sheet, over the signed-out practice pages. The
 * modules come from the Vite dev server.
 */
const KEY = 'ABCD-EFGH-JKLM-NPQR-STUV';

/** Mount the key screen the way Settings shows it, then press Print. */
async function printRecoveryKey(page: Page) {
  await page.evaluate(async (key) => {
    // Paths in variables: these are dev server addresses, not modules tsc can find.
    const load = (path: string) => import(path);
    const [react, client, { BottomSheet }, { RecoveryKeyKit }] = await Promise.all([
      load('/@id/react'),
      load('/@id/react-dom/client'),
      load('/src/components/BottomSheet.tsx'),
      load('/src/components/RecoveryKeyKit.tsx'),
    ]);
    const { createElement } = react.default ?? react;
    const { createRoot } = client.default ?? client;
    const host = document.createElement('div');
    document.getElementById('root')!.append(host);
    const prepare = async () => ({ displayKey: key, commit: async () => {}, discard: () => {} });
    createRoot(host).render(
      createElement(
        BottomSheet,
        { isOpen: true, onClose: () => {}, title: 'Settings' },
        createElement(RecoveryKeyKit, { prepare, onDone: () => {}, startWithIntro: false }),
      ),
    );
    // Stands in for the print dialog: the page stays as it was when Print was pressed.
    window.print = () => {};
  }, KEY);
  await page.getByRole('button', { name: 'Print', exact: true }).click();
  await page.emulateMedia({ media: 'print' });
}

const sheet = (page: Page) => page.locator('.recovery-kit-sheet');

/** The text a reader would see on paper, wherever it sits in the page. */
async function expectOnlyTheKeyPrints(page: Page) {
  await expect(sheet(page)).toBeVisible();
  await expect(sheet(page).getByText(KEY)).toBeVisible();
  const others = await page.evaluate(() => {
    const seen: string[] = [];
    const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
    while (walker.nextNode()) {
      const parent = walker.currentNode.parentElement!;
      if (!walker.currentNode.textContent?.trim() || parent.closest('.recovery-kit-sheet, script, style')) continue;
      if (parent.checkVisibility({ visibilityProperty: true })) seen.push(walker.currentNode.textContent);
    }
    return seen;
  });
  expect(others).toEqual([]);
  // One sheet of paper, whatever is behind it.
  const pdf = (await page.pdf()).toString('latin1');
  expect(pdf.match(/\/Type\s*\/Page\b/g)).toHaveLength(1);
}

test.describe('printing a recovery key', () => {
  test.use({ storageState: { cookies: [], origins: [] } });

  test('prints the key with a note open', async ({ page }) => {
    await page.goto('/demo/n/starter-opening');
    await expect(page.getByTestId('note-editor')).toBeVisible();
    await printRecoveryKey(page);
    await expectOnlyTheKeyPrints(page);
  });

  test('prints the key with no note open', async ({ page }) => {
    await page.goto('/demo');
    await expect(page.getByRole('button', { name: /new note/i }).first()).toBeVisible();
    await printRecoveryKey(page);
    await expectOnlyTheKeyPrints(page);
  });

  test('printing the note itself leaves the key off the paper', async ({ page }) => {
    await page.goto('/demo/n/starter-opening');
    await expect(page.getByTestId('note-editor')).toBeVisible();
    await printRecoveryKey(page);
    await page.evaluate(() => window.dispatchEvent(new Event('afterprint')));

    await expect(sheet(page)).toBeHidden();
    await expect(page.getByRole('dialog')).toBeHidden();
    await expect(page.locator('.editor-print-title')).toBeVisible();
    await expect(page.locator('.ProseMirror')).toBeVisible();
  });
});
