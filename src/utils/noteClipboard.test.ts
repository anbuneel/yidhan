import { describe, expect, it } from 'vitest';
import { htmlToPlainText } from './noteClipboard';

const task = (checked: boolean, body: string) =>
  `<li data-checked="${checked}" data-type="taskItem"><label><input type="checkbox"><span></span></label><div>${body}</div></li>`;

describe('htmlToPlainText layout', () => {
  it.each([
    ['paragraphs', '<p>One</p><p>Two</p>', 'One\nTwo'],
    ['an empty paragraph', '<p>One</p><p></p><p>Two</p>', 'One\n\nTwo'],
    ['a line break inside marks', '<p>One<strong>a<br>b</strong></p>', 'Onea\nb'],
    ['a heading', '<h2>Plan</h2><p>Go</p>', 'Plan\nGo'],
    ['bullets', '<ul><li><p>Milk</p></li><li><p>Eggs</p></li></ul>', '• Milk\n• Eggs'],
    ['an empty item', '<ul><li><p>Milk</p></li><li><p></p></li><li><p>Eggs</p></li></ul>', '• Milk\n• \n• Eggs'],
    ['an item with two paragraphs', '<ul><li><p>Milk</p><p>Whole</p></li></ul>', '• Milk\nWhole'],
    ['tasks', `<ul data-type="taskList">${task(true, '<p>Done</p>')}${task(false, '<p>To do</p>')}</ul>`, '[x] Done\n[ ] To do'],
    ['a nested task list', `<ul data-type="taskList">${task(false, `<p>a</p><ul data-type="taskList">${task(true, '<p>b</p>')}</ul>`)}</ul>`, '[ ] a\n  [x] b'],
    ['two numbered lists', '<ol><li><p>a</p></li><li><p>b</p></li></ol><p>x</p><ol><li><p>c</p></li></ol>', '1. a\n2. b\nx\n1. c'],
    ['a nested numbered list', '<ol><li><p>a</p><ol><li><p>n</p></li></ol></li><li><p>b</p></li></ol>', '1. a\n  1. n\n2. b'],
    ['a list that starts at 3', '<ol start="3"><li><p>a</p></li><li><p>b</p></li></ol>', '3. a\n4. b'],
    ['three levels', '<ul><li><p>a</p><ul><li><p>b</p><ul><li><p>c</p></li></ul></li></ul></li></ul>', '• a\n  • b\n    • c'],
    ['a quote', '<blockquote><p>One</p><p>Two<br>Three</p></blockquote><p>x</p>', '> One\n> Two\n> Three\nx'],
    ['a list in a quote', '<blockquote><ul><li><p>a</p></li></ul></blockquote>', '> • a'],
    ['code, blank lines and all', '<pre><code>a\n\n\n  b</code></pre><p>x</p>', 'a\n\n\n  b\nx'],
    // The Markdown importer writes items and quotes with no paragraph inside.
    ['tasks with bare text', '<ul data-type="taskList"><li data-type="taskItem" data-checked="false">Todo</li><li data-type="taskItem" data-checked="true">Done</li></ul>', '[ ] Todo\n[x] Done'],
    ['a numbered list with bare text', '<ol><li>First</li><li>Second</li></ol>', '1. First\n2. Second'],
    ['a quote with bare text', '<blockquote>Quote</blockquote>', '> Quote'],
    ['a rule', '<p>a</p><hr><p>b</p>', 'a\n---\nb'],
    ['whitespace between tags', '<p>a</p>\n<ul>\n<li>b</li>\n<li>c</li>\n</ul>\n', 'a\n• b\n• c'],
    ['words outside any block', 'a <em>b</em><p>c</p>d', 'a b\nc\nd'],
    ['plain text', 'just words', 'just words'],
    ['nothing', '', ''],
  ])('%s', (_name, html, text) => {
    expect(htmlToPlainText(html)).toBe(text);
  });
});
