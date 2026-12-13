/**
 * The note body's typeface, saved per device.
 *
 * The choice is a `data-writing-font` attribute on <html>, which only the editor
 * sheet reads. Titles, the interface, shared notes and public pages keep
 * Newsreader. Every face is self-hosted (fonts.css).
 */
export const WRITING_FONTS = ['serif', 'literata', 'mono'] as const;
export type WritingFont = (typeof WRITING_FONTS)[number];

export const WRITING_FONT_LABELS: Record<WritingFont, string> = {
  serif: 'Newsreader',
  literata: 'Literata',
  mono: 'Courier Prime',
};

const WRITING_FONT_STORAGE_KEY = 'yidhan:editor:writing-font';

function isWritingFont(value: unknown): value is WritingFont {
  return typeof value === 'string' && (WRITING_FONTS as readonly string[]).includes(value);
}

export function loadWritingFont(): WritingFont {
  try {
    const stored = localStorage.getItem(WRITING_FONT_STORAGE_KEY);
    return isWritingFont(stored) ? stored : 'serif';
  } catch {
    return 'serif';
  }
}

function applyWritingFont(font: WritingFont): void {
  if (font === 'serif') delete document.documentElement.dataset.writingFont;
  else document.documentElement.dataset.writingFont = font;
}

/** Called once at startup, before the first render, so text does not jump. */
export function applyStoredWritingFont(): void {
  applyWritingFont(loadWritingFont());
}

export function setWritingFont(font: WritingFont): void {
  try {
    localStorage.setItem(WRITING_FONT_STORAGE_KEY, font);
  } catch {
    // The font still applies for this visit when storage is unavailable.
  }
  applyWritingFont(font);
}
