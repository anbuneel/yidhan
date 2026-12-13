import { Extension } from '@tiptap/core';
import { Plugin, PluginKey } from '@tiptap/pm/state';
import { Decoration, DecorationSet } from '@tiptap/pm/view';

/**
 * Marks the text blocks holding the caret or selection with `is-current-block`.
 * Only focus mode styles it (index.css), dimming every other block. A decoration,
 * so it follows the caret without a React render.
 */
export const CurrentBlock = Extension.create({
  name: 'currentBlock',
  addProseMirrorPlugins() {
    return [
      new Plugin({
        key: new PluginKey('currentBlock'),
        props: {
          decorations({ doc, selection }) {
            const marks: Decoration[] = [];
            doc.nodesBetween(selection.from, selection.to, (node, pos) => {
              if (!node.isTextblock) return true;
              marks.push(Decoration.node(pos, pos + node.nodeSize, { class: 'is-current-block' }));
              return false;
            });
            return DecorationSet.create(doc, marks);
          },
        },
      }),
    ];
  },
});
