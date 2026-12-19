// How the tag filter row wraps, for its collapse (issue #27).

/** Rows the bar shows before it collapses, on every width (issue #27). */
export const COLLAPSED_ROWS = 2;

/** Sub-pixel widths can round either way; a row that fits by less is treated as full. */
const FIT_TOLERANCE_PX = 0.5;

/** Rows that items of these widths take when they wrap, as `flex-wrap` places them. */
export function countRows(widths: number[], gap: number, available: number): number {
  let rows = 1;
  let x = -1;
  for (const width of widths) {
    if (x < 0) {
      x = width;
    } else if (x + gap + width > available - FIT_TOLERANCE_PX) {
      rows += 1;
      x = width;
    } else {
      x += gap + width;
    }
  }
  return rows;
}
