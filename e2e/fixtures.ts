import { test as base, expect, Locator, Page } from '@playwright/test';
import { recordCreatedRows } from './createdRows.mjs';

/**
 * E2E Test Fixtures for Yidhan
 * Provides reusable test helpers and page objects
 */

// Test user credentials - MUST be set via environment variables
// Set these in .env.local (git-ignored) or as CI secrets
// See .env.example for documentation
//
// The passphrase is not optional. Every account is end-to-end encrypted, so
// signing in lands on the vault gate, not the library. Without it the fixture
// could sign in and go no further.
export const TEST_USER = {
  email: process.env.E2E_TEST_EMAIL || '',
  password: process.env.E2E_TEST_PASSWORD || '',
  passphrase: process.env.E2E_TEST_PASSPHRASE || '',
  name: 'E2E Test User',
};

// Check if E2E credentials are configured
export const E2E_CREDENTIALS_CONFIGURED = Boolean(
  TEST_USER.email && TEST_USER.password && TEST_USER.passphrase
);

// Extend base test with custom fixtures
export const test = base.extend<{
  authenticatedPage: Page;
}>({
  // Authenticated page fixture - logs in before each test
  // Skips test if E2E credentials are not configured
  authenticatedPage: async ({ page }, use, testInfo) => {
    if (!E2E_CREDENTIALS_CONFIGURED) {
      testInfo.skip(true, 'E2E credentials not configured. Set E2E_TEST_EMAIL, E2E_TEST_PASSWORD and E2E_TEST_PASSPHRASE in .env.local');
      return;
    }
    await loginUser(page, TEST_USER.email, TEST_USER.password);
    await use(page);
  },
});

export { expect };

/**
 * Login helper - navigates to app, signs in, and unlocks the vault.
 *
 * Signing in is not enough to reach the library. Every account is end-to-end
 * encrypted, so `renderAccountGate` stands one of two screens in the way:
 * `PassphraseUnlock` when the vault exists, `PassphraseSetup` when it does not.
 * This walks the unlock; it deliberately refuses to walk the setup.
 */
export async function loginUser(
  page: Page,
  email: string,
  password: string,
  passphrase: string = TEST_USER.passphrase
): Promise<void> {
  // Before anything can sync. The cleanup deletes only what is recorded here, so a test that
  // signs in to the real account another way must call this too.
  recordCreatedRows(page.context());

  await page.goto('/');

  // Click Sign In button on landing page
  await page.getByRole('button', { name: /sign in/i }).click();

  // Wait for auth modal with dialog role
  await expect(page.getByRole('dialog')).toBeVisible();
  await expect(page.getByRole('heading', { name: /welcome back/i })).toBeVisible();

  // Fill in credentials using accessible label associations
  await page.getByLabel(/^email$/i).fill(email);
  await page.getByLabel(/^password$/i).fill(password);

  // Submit login (use form's submit button, not header button)
  await page.locator('form').getByRole('button', { name: /sign in/i }).click();

  await unlockVault(page, passphrase);
}

/**
 * Wait out the vault gate after a sign-in, unlocking if asked.
 *
 * Three screens can follow a sign-in, so wait for whichever arrives first rather
 * than guessing. Both passphrase forms carry `id="passphrase"`, so they are told
 * apart by their headings.
 */
async function unlockVault(page: Page, passphrase: string): Promise<void> {
  const library = page.getByTestId('library-view');
  const unlockGate = page.getByRole('heading', { name: 'Unlock your notes', exact: true });
  const setupGate = page.getByRole('heading', { name: 'Save your passphrase', exact: true });

  await expect(library.or(unlockGate).or(setupGate).first()).toBeVisible({ timeout: 15000 });

  // A vault that does not exist yet is a provisioning problem, not a test step.
  // Creating one here would derive a fresh key against whatever passphrase the
  // environment happens to hold, orphaning every note the account already has —
  // and a rerun against a half-provisioned account would do it silently. Fail
  // loudly and let a human create the vault once.
  if (await setupGate.isVisible()) {
    throw new Error(
      'The E2E test account has no vault. Sign in as this account once by hand, ' +
      'create its vault using the passphrase in E2E_TEST_PASSPHRASE, then re-run. ' +
      'The fixture will not create the vault: doing so on a half-provisioned ' +
      'account would silently create a second one and strand the existing notes.'
    );
  }

  if (await unlockGate.isVisible()) {
    if (!passphrase) {
      throw new Error(
        'The vault is locked but E2E_TEST_PASSPHRASE is not set. Set it in ' +
        '.env.local (locally) or as a repository secret (CI).'
      );
    }

    await page.getByLabel('Passphrase', { exact: true }).fill(passphrase);
    await page.getByRole('button', { name: 'Unlock', exact: true }).click();

    // Argon2id at 64 MB and 3 iterations is seconds of work in wasm, and a wrong
    // passphrase surfaces as the unlock form simply staying put.
    await expect(unlockGate).toBeHidden({ timeout: 20000 });
  }

  await expect(library).toBeVisible({ timeout: 15000 });
}

/** Step 1 to the filled-in check of step 2, with the suggested passphrase. Returns the passphrase. */
export async function typeTwoWords(page: Page): Promise<string> {
  const passphrase = (await page.getByTestId('suggested-passphrase').textContent())?.trim() ?? '';
  const words = passphrase.split('-');
  await page.getByRole('button', { name: 'Continue', exact: true }).click();
  await expect(page.getByRole('heading', { name: 'Check your copy' })).toBeVisible({ timeout: 30_000 });
  for (let i = 0; i < words.length; i++) {
    const field = page.getByLabel(`Word ${i + 1}`, { exact: true });
    if (await field.count()) await field.fill(words[i]);
  }
  return passphrase;
}

/**
 * Logout helper
 */
export async function logoutUser(page: Page): Promise<void> {
  // Click avatar to open menu
  await page.getByTestId('avatar-button').click();

  // Click sign out
  await page.getByRole('menuitem', { name: /sign out/i }).click();

  // Wait for landing page
  await expect(page.getByRole('button', { name: /^try writing$/i }).first()).toBeVisible();
}

/**
 * Whether this page is on a touch screen, by the same test the app uses
 * (`useTouchCapable`). On a touch screen the library mounts swipe and
 * pull-to-refresh, and phone cards hide the buttons a mouse would hover to find.
 */
async function isTouchScreen(page: Page): Promise<boolean> {
  return page.evaluate(() => 'ontouchstart' in window || navigator.maxTouchPoints > 0);
}

/**
 * Press a control the way a person on this device would: a finger tap on a
 * touch screen, a mouse click otherwise.
 */
export async function press(page: Page, target: Locator): Promise<void> {
  if (await isTouchScreen(page)) {
    await target.tap();
  } else {
    await target.click();
  }
}

/**
 * Create a new note
 */
export async function createNote(
  page: Page,
  title: string,
  content?: string
): Promise<void> {
  // Click new note button (use aria-label to avoid matching note card text)
  await press(page, page.getByRole('button', { name: 'New note', exact: true }));

  // Wait for editor
  await expect(page.getByTestId('note-editor')).toBeVisible();

  // Fill title
  await page.getByLabel('Note title').fill(title);

  // Fill content if provided
  if (content) {
    await page.getByTestId('rich-text-editor').click();
    await page.keyboard.type(content);
  }

  // Wait for auto-save
  await expect(saveStatus(page)).toHaveText(SAVED_LABEL, { timeout: 5000 });
}

/**
 * The editor's save status region. It is always mounted and empty while idle.
 * After a save it reads "Saved here" (local) or "Synced" (server-confirmed),
 * then clears after about two seconds.
 */
function saveStatus(page: Page): Locator {
  return page.getByTestId('editor-header-actions').getByRole('status');
}

/** A finished save. Does not match "Not saved". */
const SAVED_LABEL = /^(Saved here|Synced)$/;

/**
 * Run an edit and wait for a save that started after it.
 *
 * "Saving…" shows only while the local write runs, a few milliseconds, so a test
 * cannot wait for it. Instead, wait for the status to clear first, so the saved
 * label that follows belongs to this edit and not to an earlier save.
 */
export async function editAndWaitForSave(page: Page, edit: () => Promise<void>): Promise<void> {
  await expect(saveStatus(page)).toHaveText('', { timeout: 5000 });
  await edit();
  await expect(saveStatus(page)).toHaveText(SAVED_LABEL, { timeout: 5000 });
}

/**
 * A library note card, by its accessible name ("Note: <title>").
 */
export function noteCard(page: Page, title: string): Locator {
  return page.getByRole('group', { name: `Note: ${title}`, exact: true });
}

/**
 * Navigate back to library from editor
 */
export async function goToLibrary(page: Page): Promise<void> {
  // In the editor, the header's Notes action shows at every width; below 640px it
  // replaces the logo. Elsewhere the logo is the way back (a button, not a link).
  const back = page.getByTestId('editor-header-back');
  await press(page, (await back.isVisible()) ? back : page.getByRole('button', { name: /yidhan/i }));
  await expect(page.getByTestId('library-view')).toBeVisible();
}

/**
 * Delete a note from the library view.
 *
 * With a mouse the delete button shows on hover. A touch screen has no hover, so
 * the button is always shown there, and a finger taps it.
 */
export async function deleteNoteFromLibrary(page: Page, title: string): Promise<void> {
  const card = noteCard(page, title);
  const del = card.getByRole('button', { name: 'Delete note', exact: true });

  if (await isTouchScreen(page)) {
    await del.tap();
  } else {
    await card.hover();
    await del.click();
  }

  // Wait for undo toast (use button with exact role to avoid matching note titles)
  await expect(page.getByRole('button', { name: /^undo$/i })).toBeVisible({ timeout: 3000 });
}

/**
 * Pin a note from the library view.
 *
 * With a mouse, hover the card and click Pin. On a touch screen, swipe the card
 * right: phone cards are compact and have no Pin button, so the swipe is the way a
 * phone user pins.
 */
export async function pinNoteFromLibrary(page: Page, title: string): Promise<void> {
  const card = noteCard(page, title);

  if (await isTouchScreen(page)) {
    await swipeCardRight(page, card);
  } else {
    await card.hover();
    await card.getByRole('button', { name: 'Pin note', exact: true }).click();
  }
}

/**
 * Unpin a note from the library view.
 *
 * Every card in the Pinned chapter shows an Unpin button, phone cards included
 * (`ChapterSection` passes `keepPin`). A pinned card found in search results is
 * outside that chapter; on a phone it has no button, so the swipe unpins it.
 */
export async function unpinNoteFromLibrary(page: Page, title: string): Promise<void> {
  const card = noteCard(page, title);
  const unpin = card.getByRole('button', { name: 'Unpin note', exact: true });
  await expect(card).toBeVisible();

  if (!(await isTouchScreen(page))) {
    await card.hover();
    await unpin.click();
  } else if ((await unpin.count()) > 0) {
    await unpin.tap();
  } else {
    await swipeCardRight(page, card);
  }
}

/**
 * The action a touch card's swipe would take: its label reads "Pin" or "Unpin".
 * Present only once the swipe layer has loaded.
 */
export function swipeAction(page: Page, title: string): Locator {
  return page
    .getByTestId('swipeable-note-card')
    .filter({ has: noteCard(page, title) })
    .getByTestId('swipe-action');
}

/**
 * Swipe a library card right with one finger, far enough to pin or unpin it.
 *
 * Playwright has no touch drag, so this sends real touch input through the Chrome
 * DevTools Protocol. Chromium projects only. It waits for the swipe layer first:
 * swipe loads after first paint, and a swipe before then does nothing.
 */
async function swipeCardRight(page: Page, card: Locator): Promise<void> {
  const swipeable = page.getByTestId('swipeable-note-card').filter({ has: card });
  await expect(swipeable.getByTestId('swipe-action')).toHaveCount(1);

  // boundingBox() is in page coordinates as rendered; the touch must land on screen.
  await card.scrollIntoViewIfNeeded();
  const box = await card.boundingBox();
  if (!box) throw new Error('The card to swipe is not on screen.');
  // Start left of centre, clear of the buttons in the corners.
  const startX = box.x + box.width * 0.25;
  const y = box.y + box.height / 2;

  const cdp = await page.context().newCDPSession(page);
  try {
    await cdp.send('Input.dispatchTouchEvent', { type: 'touchStart', touchPoints: [{ x: startX, y }] });
    for (let step = 1; step <= 12; step += 1) {
      await cdp.send('Input.dispatchTouchEvent', {
        type: 'touchMove',
        touchPoints: [{ x: startX + step * 18, y }],
      });
    }
    // Hold still before lifting. Released at speed, Chrome treats the swipe as a
    // fling, and a tap that stops a fling gets no click: the next press in the
    // test would silently do nothing.
    await page.waitForTimeout(150);
    await cdp.send('Input.dispatchTouchEvent', { type: 'touchEnd', touchPoints: [] });
  } finally {
    await cdp.detach();
  }
}

/**
 * Create a tag
 */
export async function createTag(page: Page, name: string): Promise<void> {
  // Click add tag button in filter bar
  await page.getByRole('button', { name: /add tag/i }).click();

  // Wait for modal
  await expect(page.getByRole('dialog')).toBeVisible();

  // Fill tag name
  await page.getByPlaceholder(/tag name/i).fill(name);

  // Save
  await page.getByRole('dialog').getByRole('button', { name: /create|save/i }).click();

  // Wait for modal to close
  await expect(page.getByRole('dialog')).not.toBeVisible();
}

/** Unfold the filter bar. Tags past its first rows are out of reach until then, sooner on a phone. */
export async function showAllTags(page: Page): Promise<void> {
  const more = page.getByRole('button', { name: /^Show \d+ more tags$/ });
  if (await more.isVisible()) await more.click();
}

/**
 * Filter notes by tag
 */
export async function filterByTag(page: Page, tagName: string): Promise<void> {
  await showAllTags(page);
  await page.getByRole('button', { name: new RegExp(tagName, 'i') }).click();
}

/**
 * Clear tag filters
 */
export async function clearTagFilters(page: Page): Promise<void> {
  await page.getByRole('button', { name: /all notes/i }).click();
}

/**
 * The library search box a person can see.
 *
 * The header renders the search bar twice, one copy for wide screens and one for
 * phones, and hides the other with CSS. Taking the first match picks the hidden
 * wide-screen copy on a phone.
 */
export function searchInput(page: Page): Locator {
  return page.getByRole('textbox', { name: 'Search notes', exact: true }).filter({ visible: true });
}

/**
 * Search for notes
 */
export async function searchNotes(page: Page, query: string): Promise<void> {
  await searchInput(page).fill(query);
  // Wait for search results to update
  await page.waitForTimeout(500);
}

/**
 * Clear search
 */
export async function clearSearch(page: Page): Promise<void> {
  await searchInput(page).clear();
}

/**
 * Open settings modal
 */
export async function openSettings(page: Page): Promise<void> {
  await page.getByTestId('avatar-button').click();
  await page.getByRole('menuitem', { name: /settings/i }).click();
  await expect(page.getByRole('dialog')).toBeVisible();
}

/**
 * Close any open modal
 */
export async function closeModal(page: Page): Promise<void> {
  await page.keyboard.press('Escape');
  await expect(page.getByRole('dialog')).not.toBeVisible();
}

/**
 * Toggle theme
 */
export async function toggleTheme(page: Page): Promise<void> {
  await page.getByTestId('theme-toggle').click();
}

