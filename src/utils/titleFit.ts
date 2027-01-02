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
  if (!(lineHeight > 0)) return { height: scrollHeight, clipped: false };
  // Whole lines: the letters reach a few pixels past the last line box and scrollHeight
  // counts them, which made a typed title taller than an empty one.
  const lines = Math.max(1, Math.round(scrollHeight / lineHeight));
  const clipped = !focused && lines > TITLE_REST_LINES;
  return { height: Math.ceil(lineHeight * (clipped ? TITLE_REST_LINES : lines)), clipped };
}

/**
 * Sizes the title field to its text and marks it when lines are hidden. The field's bottom
 * padding (index.css) is room for the low strokes of Tamil; a clipped title has none.
 */
export function fitTitle(el: HTMLTextAreaElement): void {
  delete el.dataset.clipped;
  el.style.height = 'auto';
  const style = getComputedStyle(el);
  const room = parseFloat(style.paddingBottom) || 0;
  const focused = el.ownerDocument.activeElement === el;
  const { height, clipped } = titleHeight(el.scrollHeight - room, parseFloat(style.lineHeight), focused);
  if (clipped) {
    el.dataset.clipped = 'true';
    el.style.height = `${height}px`;
    // A blurred field keeps its scroll position. Show the start of the title.
    el.scrollTop = 0;
  } else {
    el.style.height = `${height + room}px`;
  }
}
