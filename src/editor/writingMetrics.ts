import type { Node as ProseMirrorNode } from '@tiptap/pm/model';

export interface WritingMetrics {
  words: number;
  characters: number;
  readingMinutes: number;
}

function calculateMetrics(wordText: string, characterText: string): WritingMetrics {
  const normalized = wordText.trim();
  const words = normalized ? normalized.split(/\s+/u).length : 0;
  return {
    words,
    characters: Array.from(characterText).length,
    readingMinutes: words === 0 ? 0 : Math.max(1, Math.ceil(words / 200)),
  };
}

// Built once: the popover counts on every editor transaction. Segmenter knows the
// full stops of other scripts; the split is for a browser without it.
const sentenceSegmenter = typeof Intl.Segmenter === 'function'
  ? new Intl.Segmenter(undefined, { granularity: 'sentence' })
  : null;

/** Sentences in text whose blocks are separated by newlines. A block with no full stop counts once. */
export function countSentences(text: string): number {
  const parts = sentenceSegmenter
    ? Array.from(sentenceSegmenter.segment(text), (part) => part.segment)
    : text.split(/[.!?。！？\n]+/u);
  return parts.filter((part) => /[\p{L}\p{N}]/u.test(part)).length;
}

export function calculateWritingMetrics(text: string): WritingMetrics {
  return calculateMetrics(text, text);
}

/** Metrics for the whole note, or for the range `from`..`to` of it. */
export function calculateDocumentWritingMetrics(
  doc: ProseMirrorNode,
  from = 0,
  to = doc.content.size,
): WritingMetrics {
  const wordText = doc.textBetween(from, to, ' ');
  const characterText = doc.textBetween(from, to, '');
  // Block separators make words from adjacent paragraphs distinct, but they
  // are document structure rather than characters the writer entered.
  return calculateMetrics(wordText, characterText);
}

export function countDocumentSentences(
  doc: ProseMirrorNode,
  from = 0,
  to = doc.content.size,
): number {
  return countSentences(doc.textBetween(from, to, '\n', ' '));
}
