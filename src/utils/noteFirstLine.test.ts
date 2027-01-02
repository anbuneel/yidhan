import { afterEach, describe, expect, it, vi } from 'vitest';
import {
  FIRST_LINE_MAX_CHARS,
  isFirstLineCut,
  noteFirstLine,
  splitFirstLine,
  withoutFirstLine,
} from './noteFirstLine';

afterEach(() => {
  vi.restoreAllMocks();
});

describe('noteFirstLine', () => {
  it('returns the first paragraph as plain text', () => {
    expect(noteFirstLine('<p>Bought <strong>bread</strong> today.</p><p>Second.</p>')).toBe('Bought bread today.');
  });

  it('skips empty paragraphs before the first words', () => {
    expect(noteFirstLine('<p></p><p>  </p><h2>Heading here</h2><p>Body</p>')).toBe('Heading here');
  });

  it('stops at a line break inside a paragraph', () => {
    expect(noteFirstLine('<p>Line one<br>Line two</p>')).toBe('Line one');
  });

  it('reads the first item of a list, including a task list', () => {
    expect(noteFirstLine('<ul><li><p>Milk</p></li><li><p>Eggs</p></li></ul>')).toBe('Milk');
    expect(noteFirstLine(
      '<ul data-type="taskList"><li data-checked="false"><label><input type="checkbox"></label><div><p>Call Sam</p></div></li></ul>'
    )).toBe('Call Sam');
  });

  it('takes the first line of a code block', () => {
    expect(noteFirstLine('<pre><code>const a = 1;\nconst b = 2;</code></pre>')).toBe('const a = 1;');
  });

  it('returns entities as the characters they stand for, never as markup', () => {
    expect(noteFirstLine('<p>Fish &amp; chips &lt;b&gt;</p>')).toBe('Fish & chips <b>');
  });

  it('never runs or returns markup from the body', () => {
    const line = noteFirstLine('<p><img src=x onerror="window.__pwned=1">Hello<script>window.__pwned=1</script></p>');
    expect(line).toBe('Hello');
    expect((window as unknown as { __pwned?: number }).__pwned).toBeUndefined();
  });

  it('caps a long line at a word end with an ellipsis', () => {
    const words = 'word '.repeat(40).trim();
    const line = noteFirstLine(`<p>${words}</p>`);
    expect(line.length).toBeLessThanOrEqual(FIRST_LINE_MAX_CHARS + 1);
    expect(line.endsWith('…')).toBe(true);
    expect(line).not.toMatch(/\s…$/);
  });

  it('returns an empty string for a body with no text', () => {
    expect(noteFirstLine('')).toBe('');
    expect(noteFirstLine('<p></p><p><br></p>')).toBe('');
  });
});

describe('withoutFirstLine', () => {
  it('drops the first paragraph and keeps the rest', () => {
    expect(withoutFirstLine('<p>One</p><p>Two</p>')).toBe('<p>Two</p>');
  });

  it('keeps what follows a line break in the same paragraph', () => {
    expect(withoutFirstLine('<p>One<br>Two</p><p>Three</p>')).toBe('<p>Two</p><p>Three</p>');
  });

  it('drops the first list item and, when it was the only one, the list', () => {
    expect(withoutFirstLine('<ul><li><p>Milk</p></li><li><p>Eggs</p></li></ul>')).toBe('<ul><li><p>Eggs</p></li></ul>');
    expect(withoutFirstLine('<ul><li><p>Milk</p></li></ul><p>After</p>')).toBe('<p>After</p>');
  });

  it('drops an emptied task item with its checkbox', () => {
    const html = '<ul data-type="taskList"><li data-checked="false"><label><input type="checkbox"></label><div><p>Call Sam</p></div></li>'
      + '<li data-checked="true"><label><input type="checkbox" checked=""></label><div><p>Post letter</p></div></li></ul>';
    const rest = withoutFirstLine(html);
    expect(rest).not.toContain('Call Sam');
    expect(rest).toContain('Post letter');
    expect(rest.match(/<li/g)).toHaveLength(1);
  });

  it('returns an empty body when the first line was all there was', () => {
    expect(withoutFirstLine('<p>Only line</p>')).toBe('');
  });

  it('returns the body unchanged when it has no text', () => {
    expect(withoutFirstLine('<p></p>')).toBe('<p></p>');
  });
});

describe('isFirstLineCut', () => {
  it('is true only when the first line is longer than the cap', () => {
    expect(isFirstLineCut(`<p>${'a'.repeat(FIRST_LINE_MAX_CHARS + 1)}</p>`)).toBe(true);
    expect(isFirstLineCut(`<p>${'a'.repeat(FIRST_LINE_MAX_CHARS)}</p>`)).toBe(false);
  });

  it('judges the first line, not the whole note', () => {
    expect(isFirstLineCut(`<p>Short</p><p>${'a'.repeat(200)}</p>`)).toBe(false);
    expect(isFirstLineCut('')).toBe(false);
  });
});

describe('splitFirstLine', () => {
  const cases: Array<[string, string]> = [
    ['empty string', ''],
    ['empty paragraphs', '<p></p><p><br></p>'],
    ['single line', '<p>Only line</p>'],
    ['two paragraphs', '<p>Bought <strong>bread</strong> today.</p><p>Second.</p>'],
    ['line break inside paragraph', '<p>Line one<br>Line two</p><p>Three</p>'],
    ['heading after empty paragraphs', '<p></p><p>  </p><h2>Heading here</h2><p>Body</p>'],
    ['bullet list', '<ul><li><p>Milk</p></li><li><p>Eggs</p></li></ul>'],
    ['single-item list before paragraph', '<ul><li><p>Milk</p></li></ul><p>After</p>'],
    [
      'task list',
      '<ul data-type="taskList"><li data-checked="false"><label><input type="checkbox"></label><div><p>Call Sam</p></div></li>'
        + '<li data-checked="true"><label><input type="checkbox" checked=""></label><div><p>Post letter</p></div></li></ul>',
    ],
    ['code block', '<pre><code>const a = 1;\nconst b = 2;</code></pre>'],
    ['exact max length first line', `<p>${'a'.repeat(FIRST_LINE_MAX_CHARS)}</p><p>Rest</p>`],
    ['over-max first line', `<p>${'word '.repeat(40).trim()}</p><p>Rest</p>`],
    ['entities and scripts', '<p>Fish &amp; chips<script>window.__pwned=1</script></p><p>Next</p>'],
  ];

  it.each(cases)('matches noteFirstLine, isFirstLineCut, and withoutFirstLine for %s', (_label, html) => {
    const result = splitFirstLine(html);
    expect(result.text).toBe(noteFirstLine(html));
    expect(result.cut).toBe(isFirstLineCut(html));
    expect(result.restHtml).toBe(withoutFirstLine(html));
  });

  it('uses a single <template> parse instead of three separate parses', () => {
    const origCreateElement = document.createElement.bind(document);
    let templateCount = 0;
    vi.spyOn(document, 'createElement').mockImplementation(((
      tagName: string,
      options?: ElementCreationOptions
    ) => {
      if (tagName.toLowerCase() === 'template') templateCount++;
      return origCreateElement(tagName, options);
    }) as typeof document.createElement);

    const html = `<p>${'word '.repeat(30).trim()}</p><p>Second paragraph.</p>`;
    const split = splitFirstLine(html);
    expect(templateCount).toBe(1);
    expect(split.cut).toBe(true);
    expect(split.text.endsWith('…')).toBe(true);
    expect(split.restHtml).toBe('<p>Second paragraph.</p>');

    // Empty input short-circuits without creating a <template>.
    templateCount = 0;
    expect(splitFirstLine('')).toEqual({ text: '', cut: false, restHtml: '' });
    expect(templateCount).toBe(0);
  });
});
