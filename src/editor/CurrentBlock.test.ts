import { Editor } from '@tiptap/core';
import StarterKit from '@tiptap/starter-kit';
import { afterEach, describe, expect, it } from 'vitest';
import { CurrentBlock } from './CurrentBlock';

let editor: Editor | null = null;

afterEach(() => {
  editor?.destroy();
  editor = null;
});

function setup() {
  editor = new Editor({
    element: document.createElement('div'),
    extensions: [StarterKit, CurrentBlock],
    content: '<h2>head</h2><p>first</p><blockquote><p>quoted</p></blockquote><ul><li><p>item</p></li><li><p>other</p></li></ul><p></p>',
  });
  return editor;
}

const inside = (instance: Editor, text: string) => {
  let at = 0;
  instance.state.doc.descendants((node, pos) => {
    if (node.isTextblock && node.textContent === text) at = pos + 1;
  });
  return at;
};

const marked = (instance: Editor) =>
  Array.from(instance.view.dom.querySelectorAll('.is-current-block'), (element) => element.textContent);

describe('CurrentBlock', () => {
  it('marks only the block holding the caret, and follows it', () => {
    const instance = setup();
    instance.commands.setTextSelection(inside(instance, 'first'));
    expect(marked(instance)).toEqual(['first']);
    instance.commands.setTextSelection(inside(instance, 'quoted'));
    expect(marked(instance)).toEqual(['quoted']);
  });

  it('marks one list item, not the list', () => {
    const instance = setup();
    instance.commands.setTextSelection(inside(instance, 'item'));
    expect(marked(instance)).toEqual(['item']);
  });

  it('marks every block a selection touches', () => {
    const instance = setup();
    instance.commands.setTextSelection({ from: inside(instance, 'head'), to: inside(instance, 'quoted') + 2 });
    expect(marked(instance)).toEqual(['head', 'first', 'quoted']);
  });

  it('marks the empty paragraph a new line starts in', () => {
    const instance = setup();
    instance.commands.focus('end');
    expect(marked(instance)).toEqual(['']);
  });

  it('does not put the mark in the saved note', () => {
    const instance = setup();
    instance.commands.setTextSelection(inside(instance, 'first'));
    expect(instance.getHTML()).not.toContain('is-current-block');
  });
});
