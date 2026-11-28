import { test, expect, createNote, goToLibrary, noteCard } from './fixtures';

/**
 * A mouse or trackpad on a touch-capable device: a touchscreen laptop, or a tablet
 * with a trackpad.
 *
 * On such a device the library mounts swipe (SwipeableNoteCard) and
 * pull-to-refresh (PullToRefresh), both after first paint. PullToRefresh used
 * use-gesture's `filterTaps`, which listens to touch only and so stopped every
 * mouse click inside the library once the gesture chunk loaded (PR #317). The
 * `chromium` project has no touch, so it never mounts these; the `Mobile Chrome`
 * fixtures tap. This spec is the one place a mouse click meets the touch library.
 *
 * Every click here is a mouse `.click()` on purpose. Do not change them to taps.
 */
test.use({ hasTouch: true, viewport: { width: 1280, height: 800 } });

test.describe('Library on a touch-capable device, used with a mouse', () => {
  test('a mouse click opens, pins and deletes a note after swipe has loaded', async ({ authenticatedPage: page }) => {
    const title = `Touch mouse ${Date.now()}`;
    await createNote(page, title, 'Clicked with a mouse on a touch screen');
    await goToLibrary(page);

    const card = noteCard(page, title);
    const swipeable = page.getByTestId('swipeable-note-card').filter({ has: card });
    // The gesture chunk has loaded and the swipe layer is in place. The bug only
    // shows from here on; before it, the library has no gesture listeners.
    await expect(swipeable.getByTestId('swipe-action')).toHaveCount(1);

    // Open
    await card.getByRole('button', { name: `Open note: ${title}`, exact: true }).click();
    await expect(page.getByTestId('note-editor')).toBeVisible({ timeout: 3000 });
    await goToLibrary(page);
    await expect(swipeable.getByTestId('swipe-action')).toHaveCount(1);

    // Pin
    await card.hover();
    await card.getByRole('button', { name: 'Pin note', exact: true }).click();
    await expect(card.getByRole('button', { name: 'Unpin note', exact: true })).toBeVisible({ timeout: 3000 });

    // Delete
    await card.hover();
    await card.getByRole('button', { name: 'Delete note', exact: true }).click();
    await expect(page.getByRole('button', { name: /^undo$/i })).toBeVisible({ timeout: 3000 });
  });
});
