/**
 * The first line of a note's body, for a card whose note has no title.
 *
 * Display only: the card shows this in place of "Untitled", and its preview starts
 * from the second line. Nothing here is written back to the note.
 *
 * The HTML is parsed into an inert <template>, so nothing in it runs or loads. The
 * first line comes back as plain text: render it as text, or escape it once.
 * `splitFirstLine`'s `restHtml` and `withoutFirstLine` return HTML that must still go
 * through sanitizeHtml.
 */

/** Longer first lines are cut at a word end and end with an ellipsis. */
export const FIRST_LINE_MAX_CHARS = 80;

const BLOCK_TAGS = new Set([
  'P', 'H1', 'H2', 'H3', 'H4', 'H5', 'H6', 'PRE', 'LI', 'BLOCKQUOTE', 'DIV',
  'TD', 'TH', 'FIGCAPTION',
]);

interface FirstLine {
  root: HTMLElement;
  block: Element;
  text: string;
  /** Where the line ends inside the block: after a <br>, or inside a text node. */
  end: { node: Node; offset: number } | { after: Node } | null;
}

function parse(html: string): HTMLElement {
  const template = document.createElement('template');
  template.innerHTML = html;
  // Script and style text is not words on the page.
  template.content.querySelectorAll('script, style, template').forEach((node) => node.remove());
  // A wrapper element, so ranges and empty-ancestor cleanup have a fixed root.
  const root = document.createElement('div');
  root.appendChild(template.content);
  return root;
}

function blockOf(node: Node, root: HTMLElement): Element {
  let current = node.parentElement;
  while (current && current !== root) {
    if (BLOCK_TAGS.has(current.tagName)) return current;
    current = current.parentElement;
  }
  return root;
}

function findFirstLine(html: string): FirstLine | null {
  if (!html || typeof document === 'undefined') return null;
  const root = parse(html);
  const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
  let first: Text | null = null;
  for (let node = walker.nextNode(); node; node = walker.nextNode()) {
    if (node.textContent && node.textContent.trim()) {
      first = node as Text;
      break;
    }
  }
  if (!first) return null;

  const block = blockOf(first, root);
  const isPre = block.tagName === 'PRE';
  let text = '';
  let end: FirstLine['end'] = null;

  // Read the block in order until a <br> (or a newline in a code block) ends the line.
  const inner = document.createTreeWalker(block, NodeFilter.SHOW_TEXT | NodeFilter.SHOW_ELEMENT);
  for (let node = inner.nextNode(); node; node = inner.nextNode()) {
    if (node.nodeType === Node.ELEMENT_NODE) {
      if ((node as Element).tagName === 'BR' && text.trim()) {
        end = { after: node };
        break;
      }
      continue;
    }
    const value = node.textContent ?? '';
    if (isPre) {
      const newline = value.indexOf('\n', text.trim() ? 0 : value.search(/\S/));
      if (newline !== -1) {
        text += value.slice(0, newline);
        end = { node, offset: newline + 1 };
        break;
      }
    }
    text += value;
  }

  const clean = text.replace(/\s+/g, ' ').trim();
  if (!clean) return null;
  return { root, block, text: clean, end };
}

function capLength(text: string): string {
  if (text.length <= FIRST_LINE_MAX_CHARS) return text;
  const cut = text.slice(0, FIRST_LINE_MAX_CHARS);
  const lastSpace = cut.lastIndexOf(' ');
  const wordEnd = lastSpace > FIRST_LINE_MAX_CHARS / 2 ? cut.slice(0, lastSpace) : cut;
  return `${wordEnd.replace(/[\s.,;:!?-]+$/, '')}…`;
}

interface FirstLineSplit {
  /** The first line as plain text, length-capped. Empty if the body has no text. */
  text: string;
  /** True when the first line exceeded FIRST_LINE_MAX_CHARS and was capped. */
  cut: boolean;
  /**
   * The body with its first line taken out, as HTML for a preview. Unchanged
   * when the body has no text. Must still go through sanitizeHtml.
   */
  restHtml: string;
}

/** The first line of the body as plain text, length-capped. Empty if the body has no text. */
export function noteFirstLine(html: string): string {
  const line = findFirstLine(html);
  return line ? capLength(line.text) : '';
}

/** True when the first line is longer than the cap, so the card shows only part of it. */
export function isFirstLineCut(html: string): boolean {
  const line = findFirstLine(html);
  return line !== null && line.text.length > FIRST_LINE_MAX_CHARS;
}

function hasContent(element: Element): boolean {
  return Boolean(element.textContent?.trim()) || element.querySelector('img, hr') !== null;
}

function stripFirstLine(line: FirstLine): string {
  const { root, block, end } = line;

  const range = document.createRange();
  range.setStart(block, 0);
  if (!end) range.setEnd(block, block.childNodes.length);
  else if ('after' in end) range.setEndAfter(end.after);
  else range.setEnd(end.node, end.offset);
  range.deleteContents();

  // Take out the block, and its parents, if the cut left them with nothing to show.
  let current: Element | null = block;
  while (current && current !== root && !hasContent(current)) {
    const parent: Element | null = current.parentElement;
    current.remove();
    current = parent;
  }

  return root.innerHTML;
}

/**
 * Extract the first line, whether it exceeded the cap, and the remaining HTML
 * in a single <template> parse. `restHtml` must still go through sanitizeHtml.
 */
export function splitFirstLine(html: string): FirstLineSplit {
  const line = findFirstLine(html);
  if (!line) return { text: '', cut: false, restHtml: html };
  return {
    text: capLength(line.text),
    cut: line.text.length > FIRST_LINE_MAX_CHARS,
    restHtml: stripFirstLine(line),
  };
}

/**
 * The body with its first line taken out, as HTML for a preview. Blocks left empty
 * by the cut (a list item, then its list) go with it.
 */
export function withoutFirstLine(html: string): string {
  const line = findFirstLine(html);
  if (!line) return html;
  return stripFirstLine(line);
}
