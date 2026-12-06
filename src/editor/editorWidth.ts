/**
 * Page width for the editor: the default measure or a wider one, saved per device.
 *
 * The choice is a `data-editor-width` attribute on <html>. CSS turns it into
 * `--editor-measure`, which only the editor sheet, its banner and its footer read, so
 * the landing shell, public pages and shared notes do not change. Below 900px the
 * sheet already fills the screen, so phones look the same either way.
 */
export const EDITOR_WIDTHS = ['default', 'wide'] as const;
export type EditorWidth = (typeof EDITOR_WIDTHS)[number];

export const EDITOR_WIDTH_LABELS: Record<EditorWidth, string> = {
  default: 'Default',
  wide: 'Wide',
};

const EDITOR_WIDTH_STORAGE_KEY = 'yidhan:editor:width';

function isEditorWidth(value: unknown): value is EditorWidth {
  return typeof value === 'string' && (EDITOR_WIDTHS as readonly string[]).includes(value);
}

export function loadEditorWidth(): EditorWidth {
  try {
    const stored = localStorage.getItem(EDITOR_WIDTH_STORAGE_KEY);
    return isEditorWidth(stored) ? stored : 'default';
  } catch {
    return 'default';
  }
}

function applyEditorWidth(width: EditorWidth): void {
  if (width === 'default') delete document.documentElement.dataset.editorWidth;
  else document.documentElement.dataset.editorWidth = width;
}

/** Called once at startup, before the first render, so the page does not jump. */
export function applyStoredEditorWidth(): void {
  applyEditorWidth(loadEditorWidth());
}

export function setEditorWidth(width: EditorWidth): void {
  try {
    localStorage.setItem(EDITOR_WIDTH_STORAGE_KEY, width);
  } catch {
    // The width still applies for this visit when storage is unavailable.
  }
  applyEditorWidth(width);
}
