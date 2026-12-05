// The note title shrinks one step once it is long, and rests at two lines.
// Roadmap item 65.

/** Past this many characters the title uses the smaller size. */
export const LONG_TITLE_LENGTH = 60;

/** How many lines the title shows while it is not being edited. */
const TITLE_REST_LINES = 2;

export function isLongTitle(title: string): boolean {
  return title.trim().length > LONG_TITLE_LENGTH;
}

/**
 * The height for the title field. While the writer is in it, every line shows.
 * At rest it stops at two lines, so a very long title does not push the note
 * down the page. `clipped` says whether lines are hidden.
 */
export function titleHeight(
  scrollHeight: number,
  lineHeight: number,
  focused: boolean,
): { height: number; clipped: boolean } {
  // Before layout, or in a test DOM, the line height is unknown. Do not clip.
  if (focused || !(lineHeight > 0)) return { height: scrollHeight, clipped: false };
  const rest = Math.ceil(lineHeight * TITLE_REST_LINES);
  // One pixel of slack: scrollHeight is rounded and the line height is not.
  if (scrollHeight <= rest + 1) return { height: scrollHeight, clipped: false };
  return { height: rest, clipped: true };
}

/** Sizes the title field to its text and marks it when lines are hidden. */
export function fitTitle(el: HTMLTextAreaElement): void {
  el.style.height = 'auto';
  const lineHeight = parseFloat(getComputedStyle(el).lineHeight);
  const focused = el.ownerDocument.activeElement === el;
  const { height, clipped } = titleHeight(el.scrollHeight, lineHeight, focused);
  el.style.height = `${height}px`;
  if (clipped) {
    el.dataset.clipped = 'true';
    // A blurred field keeps its scroll position. Show the start of the title.
    el.scrollTop = 0;
  } else {
    delete el.dataset.clipped;
  }
}
