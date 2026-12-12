/**
 * Preview text for a note in the library: a card or a list row.
 *
 * Shared by `NoteCard` and `NoteRow` through `useNotePreview`, so both read a note the
 * same way. The HTML returned here must still pass through `sanitizeHtml`.
 */

interface PreviewLimits {
  /** Stop at a block boundary after this many blocks with text. */
  maxBlocks: number;
  /** Stop at a block boundary after this many blocks, empty ones included. */
  maxTotalBlocks: number;
  /** Stop at a block boundary once this much text has been read. */
  maxTextChars: number;
  /** Cut inside a block (at a word end) once this much text has been read. */
  hardTextChars: number;
}

/** Full cards show five lines, so a few blocks are always enough. */
const FULL_PREVIEW_LIMITS: PreviewLimits = {
  maxBlocks: 8,
  maxTotalBlocks: 20,
  maxTextChars: 800,
  hardTextChars: 1200,
};

/**
 * A plain-text preview of `chars` characters cuts by text length only, never by block
 * count, so a note of many short lines still fills it.
 */
export function plainPreviewLimits(chars: number): PreviewLimits {
  return {
    maxBlocks: Infinity,
    maxTotalBlocks: Infinity,
    maxTextChars: chars + 1,
    hardTextChars: chars + 200,
  };
}

const VOID_HTML_TAGS = new Set([
  'area', 'base', 'br', 'col', 'embed', 'hr', 'img', 'input',
  'link', 'meta', 'param', 'source', 'track', 'wbr',
]);

const LEAF_BLOCK_TAGS = new Set(['p', 'h1', 'h2', 'h3', 'h4', 'h5', 'h6', 'pre']);
const CONTAINER_BLOCK_TAGS = new Set(['li', 'blockquote', 'div']);

function findTagEnd(html: string, start: number): number {
  let quote: '"' | "'" | null = null;
  for (let i = start; i < html.length; i++) {
    const ch = html[i];
    if (quote) {
      if (ch === quote) quote = null;
    } else if (ch === '"' || ch === "'") {
      quote = ch;
    } else if (ch === '>') {
      return i;
    }
  }
  return -1;
}

function closeOpenTags(openStack: string[]): string {
  let suffix = '';
  for (let i = openStack.length - 1; i >= 0; i--) {
    suffix += `</${openStack[i]}>`;
  }
  return suffix;
}

/**
 * Slice long note HTML to its first few blocks before DOMPurify runs so card
 * previews do not parse and mount an entire multi-thousand-word document only
 * to clip it at 8em. The returned fragment must still pass through sanitizeHtml.
 */
export function truncateHtmlForPreview(
  html: string,
  limits: PreviewLimits = FULL_PREVIEW_LIMITS
): { html: string; truncated: boolean } {
  if (!html) return { html, truncated: false };
  const cut = (fragment: string) => ({ html: fragment, truncated: true });

  const openStack: string[] = [];
  const countedInsideContainer: boolean[] = [];
  let nonEmptyBlocks = 0;
  let totalBlocks = 0;
  let textChars = 0;
  let blockHasText = false;
  let rawTextTag: 'script' | 'style' | null = null;
  let i = 0;

  while (i < html.length) {
    if (html[i] === '<') {
      if (html.startsWith('<!--', i)) {
        const endComment = html.indexOf('-->', i + 4);
        i = endComment === -1 ? html.length : endComment + 3;
        continue;
      }

      const end = findTagEnd(html, i + 1);
      if (end === -1) break;

      const rawTag = html.slice(i + 1, end).trim();
      const nextPos = end + 1;

      if (!rawTag || rawTag[0] === '!' || rawTag[0] === '?') {
        i = nextPos;
        continue;
      }

      const isClosing = rawTag[0] === '/';
      const nameMatch = (isClosing ? rawTag.slice(1) : rawTag).match(/^([a-zA-Z][a-zA-Z0-9-]*)/);
      if (!nameMatch) {
        i = nextPos;
        continue;
      }

      const tagName = nameMatch[1].toLowerCase();

      if (rawTextTag) {
        if (isClosing && tagName === rawTextTag) {
          rawTextTag = null;
        }
        i = nextPos;
        continue;
      }

      if (!isClosing) {
        const isSelfClosing = rawTag.endsWith('/') || VOID_HTML_TAGS.has(tagName);
        if (tagName === 'script' || tagName === 'style') {
          if (!isSelfClosing) rawTextTag = tagName;
          i = nextPos;
          continue;
        }
        if (tagName === 'hr') {
          totalBlocks += 1;
          nonEmptyBlocks += 1;
          blockHasText = false;
          if (countedInsideContainer.length > 0) {
            countedInsideContainer[countedInsideContainer.length - 1] = true;
          }
          if (
            openStack.length === 0 &&
            nextPos < html.length &&
            (nonEmptyBlocks >= limits.maxBlocks ||
              totalBlocks >= limits.maxTotalBlocks ||
              textChars >= limits.maxTextChars)
          ) {
            return cut(html.slice(0, nextPos));
          }
        } else if (!isSelfClosing) {
          openStack.push(tagName);
          if (CONTAINER_BLOCK_TAGS.has(tagName)) {
            countedInsideContainer.push(false);
          }
        }
        i = nextPos;
        continue;
      }

      // Closing tag: unwind stack to matching open tag if present.
      const matchIndex = openStack.lastIndexOf(tagName);
      let hadChildBlock = false;
      if (matchIndex !== -1) {
        for (let k = openStack.length - 1; k >= matchIndex; k--) {
          if (CONTAINER_BLOCK_TAGS.has(openStack[k])) {
            const popped = countedInsideContainer.pop() ?? false;
            if (k === matchIndex) hadChildBlock = popped;
          }
        }
        openStack.length = matchIndex;
      }

      let countedThisTag = false;
      if (LEAF_BLOCK_TAGS.has(tagName)) {
        totalBlocks += 1;
        if (blockHasText) nonEmptyBlocks += 1;
        blockHasText = false;
        countedThisTag = true;
      } else if (CONTAINER_BLOCK_TAGS.has(tagName) && !hadChildBlock) {
        if (tagName === 'li' || openStack.length === 0) {
          totalBlocks += 1;
          if (blockHasText) nonEmptyBlocks += 1;
          blockHasText = false;
          countedThisTag = true;
        }
      }

      if (countedThisTag && countedInsideContainer.length > 0) {
        countedInsideContainer[countedInsideContainer.length - 1] = true;
      }

      const insideListItem = openStack.includes('li');
      const isSafeBoundary =
        openStack.length === 0 ||
        tagName === 'li' ||
        (LEAF_BLOCK_TAGS.has(tagName) && !insideListItem);

      if (
        isSafeBoundary &&
        nextPos < html.length &&
        (nonEmptyBlocks >= limits.maxBlocks ||
          totalBlocks >= limits.maxTotalBlocks ||
          textChars >= limits.maxTextChars)
      ) {
        return cut(html.slice(0, nextPos) + closeOpenTags(openStack));
      }

      i = nextPos;
      continue;
    }

    // Text run up to the next tag.
    const nextTag = html.indexOf('<', i);
    const textEnd = nextTag === -1 ? html.length : nextTag;

    if (rawTextTag) {
      i = textEnd;
      continue;
    }

    let pos = i;
    while (pos < textEnd) {
      const ch = html[pos];
      if (ch === '&') {
        const semi = html.indexOf(';', pos + 1);
        if (semi !== -1 && semi < textEnd && semi - pos <= 10) {
          pos = semi + 1;
          textChars += 1;
          blockHasText = true;
        } else {
          pos += 1;
          textChars += 1;
          blockHasText = true;
        }
      } else {
        if (ch > ' ') blockHasText = true;
        textChars += 1;
        pos += 1;
      }

      if (textChars >= limits.hardTextChars && pos < html.length) {
        // Advance slightly to finish the current word without crossing a tag or entity.
        let wordEnd = pos;
        const limit = Math.min(textEnd, pos + 40);
        while (wordEnd < limit && html[wordEnd] > ' ' && html[wordEnd] !== '&') {
          wordEnd += 1;
        }
        return cut(html.slice(0, wordEnd) + closeOpenTags(openStack));
      }
    }

    i = textEnd;
  }

  return { html, truncated: false };
}
