/**
 * Classes and icon paths shared by a library note card and a list row, so the pin and
 * delete buttons look and behave the same in both views.
 */

/** Hidden until the card or row is hovered, on a pointer device. */
export const HOVER_ICON_CLASSES = 'opacity-0 group-hover:opacity-40 hover:!opacity-85';

// On touch there is no hover, so the unpinned pin and delete show at full strength
// in the input border colour (3:1 on the card). Fading the tertiary text to 40% gave
// about 1.8:1. The hover rule is matched so a touch laptop does not fade it again.
export const TOUCH_ICON_CLASSES = [
  '[@media(hover:none)]:!opacity-100',
  '[@media(any-pointer:coarse)]:!opacity-100',
  '[@media(any-pointer:coarse)]:hover:!opacity-100',
  '[@media(hover:none)]:text-[var(--color-input-border)]',
  '[@media(any-pointer:coarse)]:text-[var(--color-input-border)]',
].join(' ');

/** The unpinned bookmark outline, 24x24 viewBox. */
export const PIN_ICON_PATH = 'M5 5a2 2 0 012-2h10a2 2 0 012 2v16l-7-3.5L5 21V5z';

/** The delete (fade) bin, 24x24 viewBox. */
export const DELETE_ICON_PATH = 'M19 7l-.867 12.142A2 2 0 0116.138 21H7.862a2 2 0 01-1.995-1.858L5 7m5 4v6m4-6v6m1-10V4a1 1 0 00-1-1h-4a1 1 0 00-1 1v3M4 7h16';
