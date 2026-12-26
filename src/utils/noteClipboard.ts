// Copy a note to the clipboard. Kept apart from the export and import code, which
// loads on the user's click (shell-size plan A5): a held save's Copy action must work
// offline and at once, so this module stays in the app shell.
import type { Note } from '../types';
import { escapeHtml, sanitizeHtml } from './sanitize';

/** An element's text, with a line break for each `<br>`. */
function inlineText(node: Node): string {
  if (node.nodeName === 'BR') return '\n';
  if (!node.firstChild) return node.textContent ?? '';
  return [...node.childNodes].map(inlineText).join('');
}

/** A list's items, each with its marker. Every list counts from its own start. */
function listLines(list: Element, indent: string): string[] {
  const isTasks = list.getAttribute('data-type') === 'taskList';
  let number = (list as HTMLOListElement).start;
  return [...list.children].flatMap((item) => {
    const marker = isTasks
      ? item.getAttribute('data-checked') === 'true' ? '[x] ' : '[ ] '
      : list.nodeName === 'OL' ? `${number++}. ` : '• ';
    const [first = '', ...rest] = blockLines(item, indent, indent + '  ');
    return [indent + marker + first.slice(indent.length), ...rest];
  });
}

/** One entry per block. `listIndent` is where a list inside this parent starts. */
function blockLines(parent: Node, indent = '', listIndent = ''): string[] {
  const lines: string[] = [];
  let loose = '';
  // Text outside any block, such as a list item's own words in an imported note.
  const endLoose = () => {
    if (loose.trim()) lines.push(indent + loose.trim());
    loose = '';
  };
  for (const node of parent.childNodes) {
    const name = node.nodeName;
    if (!/^(P|H\d|PRE|HR|[UO]L|LI|DIV|BLOCKQUOTE)$/.test(name)) {
      loose += inlineText(node);
      continue;
    }
    endLoose();
    if (name === 'HR') lines.push(indent + '---');
    else if (/L$/.test(name)) lines.push(...listLines(node as Element, listIndent));
    else if (name === 'BLOCKQUOTE') {
      lines.push(...blockLines(node).join('\n').split('\n').map((line) => `${indent}> ${line}`));
    } else if (/^(DIV|LI)$/.test(name)) lines.push(...blockLines(node, indent, listIndent));
    else lines.push(indent + inlineText(node));
  }
  endLoose();
  return lines;
}

/**
 * A note's HTML as plain text, one line per block. The iOS app copies the same layout
 * (NoteCopyText.swift).
 */
export function htmlToPlainText(html: string): string {
  return blockLines(new DOMParser().parseFromString(html, 'text/html').body).join('\n').trim();
}

/**
 * Format a note for clipboard (plain text format)
 */
export function formatNoteForClipboard(note: Note): string {
  const title = note.title || 'Untitled';
  const tags =
    note.tags.length > 0
      ? `Tags: ${note.tags.map((t) => t.name).join(', ')}\n\n`
      : '';
  const content = htmlToPlainText(note.content);

  return `${title}\n\n${tags}${content}`;
}

/**
 * Format a note for clipboard with HTML formatting
 */
export function formatNoteForClipboardHtml(note: Note): string {
  const title = escapeHtml(note.title || 'Untitled');
  const tagsHtml =
    note.tags.length > 0
      ? `<p style="color: #666; font-size: 0.9em;">Tags: ${note.tags.map((t) => escapeHtml(t.name)).join(', ')}</p>`
      : '';
  const content = sanitizeHtml(note.content);

  return `<h1>${title}</h1>${tagsHtml}${content}`;
}

/**
 * Copy note to clipboard as plain text
 */
export async function copyNoteToClipboard(note: Note): Promise<void> {
  const text = formatNoteForClipboard(note);
  await navigator.clipboard.writeText(text);
}

/**
 * Copy note to clipboard with HTML formatting (for rich paste targets)
 */
export async function copyNoteWithFormatting(note: Note): Promise<void> {
  const plainText = formatNoteForClipboard(note);
  const html = formatNoteForClipboardHtml(note);

  // Use ClipboardItem API to provide both formats
  const clipboardItem = new ClipboardItem({
    'text/plain': new Blob([plainText], { type: 'text/plain' }),
    'text/html': new Blob([html], { type: 'text/html' }),
  });

  await navigator.clipboard.write([clipboardItem]);
}
