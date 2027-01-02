import type { Editor } from '@tiptap/react';
import { calculateDocumentWritingMetrics, countDocumentSentences } from '../editor/writingMetrics';

function plural(count: number, noun: string): string {
  return count === 1 ? noun : `${noun}s`;
}

/**
 * Words, sentences, characters and reading time, at the foot of the ⋯ menu. Counted only
 * while the menu is open. With words selected, each count reads against the note's: "12 of
 * 340 words". A selection with no text in it, such as a divider, shows the note's own counts.
 */
export function WritingDetails({ editor, id }: { editor: Editor; id: string }) {
  const { doc, selection } = editor.state;
  const note = calculateDocumentWritingMetrics(doc);
  const sentences = countDocumentSentences(doc);
  const selected = !selection.empty && doc.textBetween(selection.from, selection.to, ' ').trim() !== '';
  const shown = selected ? calculateDocumentWritingMetrics(doc, selection.from, selection.to) : note;
  const count = (part: number, total: number, noun: string) =>
    selected ? `${part} of ${total} ${plural(total, noun)}` : `${total} ${plural(total, noun)}`;

  return (
    <p id={id} className="editor-writing-details">
      {[
        count(shown.words, note.words, 'word'),
        count(selected ? countDocumentSentences(doc, selection.from, selection.to) : sentences, sentences, 'sentence'),
        count(shown.characters, note.characters, 'character'),
        shown.readingMinutes === 0 ? 'Less than 1 min read' : `${shown.readingMinutes} min read`,
      ].join(' · ')}
    </p>
  );
}
