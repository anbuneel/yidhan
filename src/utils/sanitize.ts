import DOMPurify from 'dompurify';

const ALLOWED_TEXT_ALIGN_TAGS = new Set(['p', 'h1', 'h2', 'h3', 'blockquote']);
const ALLOWED_TEXT_ALIGN_VALUES = new Set(['left', 'right', 'center', 'justify']);

// Add a hook to ensure all external links (target="_blank") have rel="noopener noreferrer"
// This prevents reverse tabnabbing attacks where the new page can access the original page's window object
DOMPurify.addHook('afterSanitizeAttributes', (node) => {
  if (!('tagName' in node) || !('getAttribute' in node) || !('setAttribute' in node) || !('removeAttribute' in node)) {
    return;
  }

  const tagName = node.tagName.toLowerCase();

  // Strip presentational classes from rendered note HTML.
  if (node.getAttribute('class')) {
    node.removeAttribute('class');
  }

  // Only preserve a narrow text-align style on block content elements.
  const style = node.getAttribute('style');
  if (style) {
    const match = style.trim().match(/^text-align\s*:\s*(left|right|center|justify)\s*;?$/i);
    const normalizedValue = match?.[1].toLowerCase();

    if (normalizedValue && ALLOWED_TEXT_ALIGN_TAGS.has(tagName) && ALLOWED_TEXT_ALIGN_VALUES.has(normalizedValue)) {
      node.setAttribute('style', `text-align: ${normalizedValue};`);
    } else {
      node.removeAttribute('style');
    }
  }

  if (tagName === 'a' && node.getAttribute('target') === '_blank') {
    node.setAttribute('rel', 'noopener noreferrer');
  }

  if (tagName === 'input') {
    const inputType = node.getAttribute('type')?.toLowerCase();
    if (inputType !== 'checkbox') {
      node.parentNode?.removeChild(node);
      return;
    }

    node.setAttribute('type', 'checkbox');
    node.setAttribute('disabled', '');
    if (node.getAttribute('checked') !== null) {
      node.setAttribute('checked', '');
    }
  }
});

/**
 * Sanitize HTML content to prevent XSS attacks.
 * Allows safe HTML tags from Tiptap editor (formatting, lists, etc.)
 * but strips dangerous elements like scripts and event handlers.
 */
export function sanitizeHtml(html: string): string {
  return DOMPurify.sanitize(html, {
    ALLOWED_TAGS: [
      // Text formatting
      'p', 'br', 'strong', 'em', 'u', 's', 'code', 'pre', 'mark',
      // Headings
      'h1', 'h2', 'h3', 'h4', 'h5', 'h6',
      // Lists (including task list elements)
      'ul', 'ol', 'li', 'label', 'input',
      // Quotes and blocks
      'blockquote', 'hr',
      // Links (href will be sanitized)
      'a',
      // Spans for styling
      'span', 'div',
    ],
    ALLOWED_ATTR: [
      'href', 'target', 'rel', 'style',
      // Task list attributes (Tiptap)
      'data-type', 'data-checked', 'type', 'checked', 'disabled',
    ],
    // Force links to open safely
    ADD_ATTR: ['target'],
    FORBID_TAGS: ['script', 'iframe', 'object', 'embed', 'form'],
    FORBID_ATTR: ['onerror', 'onload', 'onclick', 'onmouseover'],
  });
}

/**
 * Sanitize plain text by escaping HTML special characters.
 * Use this for user-provided text that should NOT contain HTML (e.g., titles, tag names).
 */
export function escapeHtml(text: string): string {
  const htmlEscapes: Record<string, string> = {
    '&': '&amp;',
    '<': '&lt;',
    '>': '&gt;',
    '"': '&quot;',
    "'": '&#39;',
  };
  return text.replace(/[&<>"']/g, (char) => htmlEscapes[char]);
}

/**
 * Sanitize a plain text string for safe display.
 * Strips any HTML tags and escapes special characters.
 * Use with innerHTML-based rendering (for HTML context).
 */
export function sanitizeText(text: string): string {
  // First strip any HTML tags, then escape remaining special chars
  const stripped = DOMPurify.sanitize(text, { ALLOWED_TAGS: [] });
  return escapeHtml(stripped);
}

/**
 * Matches any `<` that opens something other than the tags a stored note holds: an
 * unknown tag, a comment, `<script>`, `<svg>`. See htmlToPlainText.
 */
const BEYOND_NOTE_TAGS =
  /<(?!\/?(?:p|br|strong|b|em|i|u|s|code|pre|mark|h[1-6]|ul|ol|li|label|input|blockquote|hr|a|span|div)[\t\n\f\r />])[a-z/!?]/i;

/**
 * Convert HTML to plain text: strips tags and decodes entities.
 *
 * The result is text, not HTML. `&lt;img&gt;` comes back as `<img>`, so render it
 * as a React text node or escape it (`escapeHtml`, `highlightSearchText`) before
 * it goes anywhere near innerHTML.
 */
export function htmlToPlainText(html: string): string {
  // The search index reads every note in the library, and a DOMPurify pass per note was
  // half its cost. A note made only of ordinary note tags has no content to drop, so an
  // inert parse gives the same text. Anything else goes through DOMPurify below, which
  // owns the list of elements whose contents are not words (script, style, svg, ...).
  // The explicit <body> keeps leading whitespace, as DOMPurify does.
  if (!BEYOND_NOTE_TAGS.test(html)) {
    return new DOMParser().parseFromString(`<body>${html}`, 'text/html').body.textContent ?? '';
  }

  // DOMPurify.sanitize returns serialized HTML, which re-encodes `&` and `<`.
  // Read the text out of the sanitized fragment instead.
  const fragment = DOMPurify.sanitize(html, { ALLOWED_TAGS: [], RETURN_DOM_FRAGMENT: true });
  return fragment?.textContent ?? '';
}
