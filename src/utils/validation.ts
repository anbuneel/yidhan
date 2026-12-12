// Constants
export const MAX_NOTE_TITLE_LENGTH = 200;
export const MAX_NOTE_CONTENT_LENGTH = 500000; // ~500KB

/**
 * Validate a note title.
 * - Trims whitespace
 * - Checks the length limit, in UTF-16 code units (`String.length`)
 *
 * A title is plain text. It is stored exactly as typed and rendered as text, or
 * escaped once where it goes into HTML. It never passes through an HTML
 * sanitizer: DOMPurify returns serialized HTML, so `a < b & c` was stored as
 * `a &lt; b &amp; c` and `if a<b then` as `if a` (DECISIONS.md, 2026-12-11).
 */
export function validateNoteTitle(title: string): string {
  if (!title) return '';

  const trimmed = title.trim();

  if (trimmed.length > MAX_NOTE_TITLE_LENGTH) {
    throw new Error(`Title must be less than ${MAX_NOTE_TITLE_LENGTH} characters`);
  }

  return trimmed;
}

/**
 * Validate note content length.
 * - Checks length limit (DoS protection)
 * Note: HTML sanitization is handled separately by sanitizeHtml() in the service layer.
 */
export function validateNoteContentLength(content: string): void {
  if (content && content.length > MAX_NOTE_CONTENT_LENGTH) {
    throw new Error(`Content must be less than ${MAX_NOTE_CONTENT_LENGTH} characters`);
  }
}
