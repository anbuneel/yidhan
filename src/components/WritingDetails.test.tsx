import { render, screen } from '@testing-library/react';
import { describe, expect, it } from 'vitest';
import type { Editor } from '@tiptap/react';
import { Editor as CoreEditor } from '@tiptap/core';
import StarterKit from '@tiptap/starter-kit';
import { calculateDocumentWritingMetrics, calculateWritingMetrics, countSentences } from '../editor/writingMetrics';
import { WritingDetails } from './WritingDetails';

describe('WritingDetails', () => {
  it('counts Unicode characters, words, and reading time', () => {
    expect(calculateWritingMetrics('A calm note 🌱')).toEqual({ words: 4, characters: 13, readingMinutes: 1 });
  });

  it('does not count structural separators between empty paragraphs as characters', () => {
    const editor = new CoreEditor({
      extensions: [StarterKit],
      content: '<p></p><p></p><p></p>',
    });
    expect(editor.state.doc.textBetween(0, editor.state.doc.content.size, ' ')).toBe('  ');
    expect(calculateDocumentWritingMetrics(editor.state.doc)).toEqual({
      words: 0,
      characters: 0,
      readingMinutes: 0,
    });
    editor.destroy();
  });

  it('counts sentences across blocks, other scripts and text with no full stop', () => {
    expect(countSentences('')).toBe(0);
    expect(countSentences('no full stop')).toBe(1);
    expect(countSentences('One. Two! Three?')).toBe(3);
    expect(countSentences('A heading\nThen a line.')).toBe(2);
    expect(countSentences('今日は雨です。明日は晴れです。')).toBe(2);
    expect(countSentences('வணக்கம். நன்றி.')).toBe(2);
    expect(countSentences('...\n\n')).toBe(0);
  });

  const realEditor = () => new CoreEditor({
    extensions: [StarterKit],
    content: '<h2>Title here</h2><p>One two. Three four.</p><ul><li><p>five</p></li></ul><hr><p>six</p>',
  });

  const details = (editor: CoreEditor) => {
    render(<WritingDetails editor={editor as unknown as Editor} id="details" />);
    return screen.getByText(/read$/).textContent;
  };

  it('counts a selection against the whole note', () => {
    const editor = realEditor();
    // "One two." inside the first paragraph.
    let start = 0;
    editor.state.doc.descendants((node, pos) => {
      if (node.textContent.startsWith('One') && node.isTextblock) start = pos + 1;
    });
    editor.commands.setTextSelection({ from: start, to: start + 'One two.'.length });
    const text = details(editor);
    expect(text).toContain('2 of 8 words');
    expect(text).toContain('1 of 5 sentences');
    expect(text).toContain('8 of ');
    editor.destroy();
  });

  it('shows the note counts for a caret or a selection with no text', () => {
    const editor = realEditor();
    let rule = 0;
    editor.state.doc.descendants((node, pos) => {
      if (node.type.name === 'horizontalRule') rule = pos;
    });
    editor.commands.setNodeSelection(rule);
    const text = details(editor);
    expect(text).toContain('8 words');
    expect(text).toContain('5 sentences');
    expect(text).not.toContain(' of ');
    editor.destroy();
  });
});
