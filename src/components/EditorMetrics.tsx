import type { Editor } from '@tiptap/react';
import { useState } from 'react';
import { useEditorTransactions } from '../editor/useEditorTransactions';
import {
  calculateDocumentWritingMetrics,
  calculateWritingMetrics,
  countDocumentSentences,
} from '../editor/writingMetrics';

interface EditorMetricsProps {
  editor: Editor | null;
  isMobile: boolean;
}

function plural(count: number, noun: string): string {
  return count === 1 ? noun : `${noun}s`;
}

export function EditorMetrics({ editor, isMobile }: EditorMetricsProps) {
  const [isRevealed, setIsRevealed] = useState(false);
  useEditorTransactions(editor);

  const doc = editor?.state?.doc;
  const metrics = doc ? calculateDocumentWritingMetrics(doc) : calculateWritingMetrics('');
  const summary = `${metrics.words} ${plural(metrics.words, 'word')}, ${metrics.characters} ${plural(metrics.characters, 'character')}, ${metrics.readingMinutes || 'less than 1'} min read`;

  // Selected words are counted against the note: "12 of 340 words". A selection with
  // no text in it, such as a divider, shows the note's own counts.
  const selection = editor?.state?.selection;
  const selected = doc && selection && !selection.empty
    && doc.textBetween(selection.from, selection.to, ' ').trim() !== ''
    ? selection
    : null;
  const shown = doc && selected
    ? calculateDocumentWritingMetrics(doc, selected.from, selected.to)
    : metrics;
  // Sentences are the slow count, so only while the details are open.
  const sentences = isRevealed && doc ? countDocumentSentences(doc) : 0;
  const selectedSentences = isRevealed && doc && selected
    ? countDocumentSentences(doc, selected.from, selected.to)
    : 0;
  const count = (part: number, total: number, noun: string) =>
    selected ? `${part} of ${total} ${plural(total, noun)}` : `${total} ${plural(total, noun)}`;

  return (
    <span
      className="editor-metrics"
      data-revealed={isRevealed || undefined}
      onPointerEnter={() => { if (!isMobile) setIsRevealed(true); }}
      onPointerLeave={() => { if (!isMobile) setIsRevealed(false); }}
    >
      <button
        type="button"
        className="editor-metrics-trigger"
        aria-label={`Writing details: ${summary}`}
        /**
         * Only where the control actually toggles. On a pointer device this reveals on
         * hover, which is not a disclosure the reader operates — and it left an
         * `aria-expanded="true"` in the document for as long as the pointer rested
         * here, which the editor's Escape guard reads as an open menu and stands down
         * for. Escape stopped working while the pointer sat on a word count. The
         * summary is in `aria-label` either way, so nothing is lost by omitting it.
         */
        aria-expanded={isMobile ? isRevealed : undefined}
        onClick={() => { if (isMobile) setIsRevealed((visible) => !visible); }}
        onFocus={() => { if (!isMobile) setIsRevealed(true); }}
        onBlur={() => setIsRevealed(false)}
      >
        <svg aria-hidden="true" className="size-3.5" fill="none" stroke="currentColor" strokeWidth={1.5} viewBox="0 0 24 24">
          <path strokeLinecap="round" strokeLinejoin="round" d="M6 4h12M6 9h12M6 14h7M6 19h9" />
        </svg>
        <span className="sr-only">Writing details</span>
      </button>
      <output className="editor-metrics-detail" hidden={!isRevealed} aria-live="polite">
        {count(shown.words, metrics.words, 'word')}
        <span aria-hidden="true"> · </span>
        {count(selectedSentences, sentences, 'sentence')}
        <span aria-hidden="true"> · </span>
        {count(shown.characters, metrics.characters, 'character')}
        <span aria-hidden="true"> · </span>
        {shown.readingMinutes === 0 ? 'Less than 1 min read' : `${shown.readingMinutes} min read`}
      </output>
    </span>
  );
}
