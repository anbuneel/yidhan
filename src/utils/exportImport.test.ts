import { sanitizeHtml } from './sanitize';
import { describe, it, expect, vi, beforeEach } from 'vitest';
import {
  exportNotesToJSON,
  parseImportedJSON,
  htmlToMarkdown,
  parseMultiNoteMarkdown,
  exportNoteToJSON,
  exportNoteToMarkdown,
  exportAllNotesToMarkdown,
  downloadMarkdownZip,
  readFileAsText,
  getSanitizedFilename,
  downloadFile,
  ValidationError,
  MAX_IMPORT_NOTES,
  MAX_TITLE_LENGTH,
  MAX_TAG_NAME_LENGTH,
  exportFullAccountData,
  exportAccountDataFiles,
  exportNotesToJSONFiles,
  partitionExportableNotes,
  describeOmittedNotes,
} from './exportImport';
import { markdownToHtml } from './markdownToHtml';
import {
  copyNoteToClipboard,
  copyNoteWithFormatting,
  formatNoteForClipboard,
  formatNoteForClipboardHtml,
  htmlToPlainText,
} from './noteClipboard';
import type { Note } from '../types';
import { createMockNote, createMockTag } from '../test/factories';

describe('exportImport', () => {
  describe('ValidationError', () => {
    it('creates an error with the correct name', () => {
      const error = new ValidationError('Test error');
      expect(error.name).toBe('ValidationError');
      expect(error.message).toBe('Test error');
    });

    it('is an instance of Error', () => {
      const error = new ValidationError('Test');
      expect(error).toBeInstanceOf(Error);
    });
  });

  describe('exportNotesToJSON', () => {
    it('exports empty arrays correctly', () => {
      const result = exportNotesToJSON([], []);
      const parsed = JSON.parse(result);

      expect(parsed.version).toBe(1);
      expect(parsed.notes).toEqual([]);
      expect(parsed.tags).toEqual([]);
      expect(parsed.exportedAt).toBeDefined();
    });

    it('exports notes with correct structure', () => {
      const note = createMockNote({
        title: 'Test Note',
        content: '<p>Content</p>',
        createdAt: new Date('2024-01-01T12:00:00Z'),
        updatedAt: new Date('2024-01-02T12:00:00Z'),
      });

      const result = exportNotesToJSON([note], []);
      const parsed = JSON.parse(result);

      expect(parsed.notes).toHaveLength(1);
      expect(parsed.notes[0].title).toBe('Test Note');
      expect(parsed.notes[0].content).toBe('<p>Content</p>');
      expect(parsed.notes[0].createdAt).toBe('2024-01-01T12:00:00.000Z');
      expect(parsed.notes[0].updatedAt).toBe('2024-01-02T12:00:00.000Z');
    });

    it('exports note tags as string array of names', () => {
      const tag1 = createMockTag({ name: 'Tag1' });
      const tag2 = createMockTag({ name: 'Tag2' });
      const note = createMockNote({ tags: [tag1, tag2] });

      const result = exportNotesToJSON([note], [tag1, tag2]);
      const parsed = JSON.parse(result);

      expect(parsed.notes[0].tags).toEqual(['Tag1', 'Tag2']);
    });

    it('exports tags with name and color', () => {
      const tag = createMockTag({ name: 'Important', color: 'terracotta' });

      const result = exportNotesToJSON([], [tag]);
      const parsed = JSON.parse(result);

      expect(parsed.tags).toHaveLength(1);
      expect(parsed.tags[0].name).toBe('Important');
      expect(parsed.tags[0].color).toBe('terracotta');
    });

    it('includes exportedAt timestamp', () => {
      const before = new Date();
      const result = exportNotesToJSON([], []);
      const after = new Date();
      const parsed = JSON.parse(result);

      const exportedAt = new Date(parsed.exportedAt);
      expect(exportedAt.getTime()).toBeGreaterThanOrEqual(before.getTime());
      expect(exportedAt.getTime()).toBeLessThanOrEqual(after.getTime());
    });
  });

  describe('parseImportedJSON', () => {
    it('parses valid export data', () => {
      const data = {
        version: 1,
        exportedAt: '2024-01-01T12:00:00Z',
        notes: [
          {
            title: 'Test',
            content: 'Content',
            tags: ['tag1'],
            createdAt: '2024-01-01T12:00:00Z',
            updatedAt: '2024-01-01T12:00:00Z',
          },
        ],
        tags: [{ name: 'tag1', color: 'terracotta' }],
      };

      const result = parseImportedJSON(JSON.stringify(data));

      expect(result.version).toBe(1);
      expect(result.notes).toHaveLength(1);
      expect(result.notes[0].title).toBe('Test');
      expect(result.tags).toHaveLength(1);
    });

    it('throws on invalid JSON', () => {
      expect(() => parseImportedJSON('not json')).toThrow(ValidationError);
      expect(() => parseImportedJSON('not json')).toThrow('Invalid JSON format');
    });

    it('throws on non-object data', () => {
      expect(() => parseImportedJSON('"string"')).toThrow('Invalid export format: expected an object');
      expect(() => parseImportedJSON('null')).toThrow('Invalid export format: expected an object');
    });

    it('throws on invalid version', () => {
      const data = { version: 99, notes: [], tags: [] };
      expect(() => parseImportedJSON(JSON.stringify(data))).toThrow(
        'Invalid or unsupported export version'
      );
    });

    it('throws on missing version', () => {
      const data = { notes: [], tags: [] };
      expect(() => parseImportedJSON(JSON.stringify(data))).toThrow(
        'Invalid or unsupported export version'
      );
    });

    it('throws when notes is not an array', () => {
      const data = { version: 1, notes: 'not array', tags: [] };
      expect(() => parseImportedJSON(JSON.stringify(data))).toThrow(
        'Invalid export format: notes must be an array'
      );
    });

    it('throws when too many notes', () => {
      const notes = Array.from({ length: MAX_IMPORT_NOTES + 1 }, (_, i) => ({
        title: `Note ${i}`,
        content: '',
        tags: [],
        createdAt: '2024-01-01T12:00:00Z',
        updatedAt: '2024-01-01T12:00:00Z',
      }));
      const data = { version: 1, notes, tags: [] };

      expect(() => parseImportedJSON(JSON.stringify(data))).toThrow(
        `Too many notes: maximum ${MAX_IMPORT_NOTES} allowed`
      );
    });

    it('throws on invalid note structure', () => {
      const data = { version: 1, notes: [null], tags: [] };
      expect(() => parseImportedJSON(JSON.stringify(data))).toThrow(
        'Note at index 0 is invalid'
      );
    });

    it('throws on note with invalid title', () => {
      const data = {
        version: 1,
        notes: [{ title: 123, content: '', tags: [] }],
        tags: [],
      };
      expect(() => parseImportedJSON(JSON.stringify(data))).toThrow(
        'Note at index 0 has invalid title'
      );
    });

    it('throws on note with invalid content', () => {
      const data = {
        version: 1,
        notes: [{ title: 'Test', content: null, tags: [] }],
        tags: [],
      };
      expect(() => parseImportedJSON(JSON.stringify(data))).toThrow(
        'Note at index 0 has invalid content'
      );
    });

    it('truncates long titles', () => {
      const longTitle = 'A'.repeat(MAX_TITLE_LENGTH + 100);
      const data = {
        version: 1,
        notes: [
          { title: longTitle, content: '', tags: [], createdAt: '2024-01-01T12:00:00Z', updatedAt: '2024-01-01T12:00:00Z' },
        ],
        tags: [],
      };

      const result = parseImportedJSON(JSON.stringify(data));
      expect(result.notes[0].title.length).toBe(MAX_TITLE_LENGTH);
    });

    it('truncates long tag names', () => {
      const longTagName = 'B'.repeat(MAX_TAG_NAME_LENGTH + 50);
      const data = {
        version: 1,
        notes: [
          { title: 'Test', content: '', tags: [longTagName], createdAt: '2024-01-01T12:00:00Z', updatedAt: '2024-01-01T12:00:00Z' },
        ],
        tags: [],
      };

      const result = parseImportedJSON(JSON.stringify(data));
      expect(result.notes[0].tags[0].length).toBe(MAX_TAG_NAME_LENGTH);
    });

    it('uses current date for invalid dates', () => {
      const data = {
        version: 1,
        notes: [
          { title: 'Test', content: '', tags: [], createdAt: 'invalid', updatedAt: 'also-invalid' },
        ],
        tags: [],
      };

      const before = new Date();
      const result = parseImportedJSON(JSON.stringify(data));
      const after = new Date();

      const createdAt = new Date(result.notes[0].createdAt);
      expect(createdAt.getTime()).toBeGreaterThanOrEqual(before.getTime());
      expect(createdAt.getTime()).toBeLessThanOrEqual(after.getTime());
    });

    it('caps future dates at the current time', () => {
      const future = new Date(Date.now() + 24 * 60 * 60 * 1000).toISOString();
      const data = {
        version: 1,
        notes: [
          { title: 'Future', content: '', tags: [], createdAt: future, updatedAt: future },
        ],
        tags: [],
      };

      const before = Date.now();
      const result = parseImportedJSON(JSON.stringify(data));
      const after = Date.now();

      const createdAt = new Date(result.notes[0].createdAt).getTime();
      const updatedAt = new Date(result.notes[0].updatedAt).getTime();

      expect(createdAt).toBeGreaterThanOrEqual(before);
      expect(createdAt).toBeLessThanOrEqual(after);
      expect(updatedAt).toBeGreaterThanOrEqual(before);
      expect(updatedAt).toBeLessThanOrEqual(after);
    });

    it('never allows updatedAt earlier than createdAt after normalization', () => {
      const data = {
        version: 1,
        notes: [
          {
            title: 'Skewed',
            content: '',
            tags: [],
            createdAt: '2024-01-05T12:00:00Z',
            updatedAt: '2024-01-01T12:00:00Z',
          },
        ],
        tags: [],
      };

      const result = parseImportedJSON(JSON.stringify(data));

      expect(result.notes[0].createdAt).toBe('2024-01-05T12:00:00.000Z');
      expect(result.notes[0].updatedAt).toBe('2024-01-05T12:00:00.000Z');
    });

    it('defaults invalid tag colors to stone', () => {
      const data = {
        version: 1,
        notes: [],
        tags: [{ name: 'Test', color: 'invalid-color' }],
      };

      const result = parseImportedJSON(JSON.stringify(data));
      expect(result.tags[0].color).toBe('stone');
    });

    it('accepts empty tags array', () => {
      const data = {
        version: 1,
        notes: [{ title: 'Test', content: '', tags: [] }],
        tags: [],
      };

      const result = parseImportedJSON(JSON.stringify(data));
      expect(result.tags).toEqual([]);
    });

    it('handles missing tags array', () => {
      const data = {
        version: 1,
        notes: [{ title: 'Test', content: '' }],
      };

      const result = parseImportedJSON(JSON.stringify(data));
      expect(result.tags).toEqual([]);
    });
  });

  describe('htmlToMarkdown', () => {
    it('converts headers', () => {
      expect(htmlToMarkdown('<h1>Title</h1>')).toBe('# Title');
      expect(htmlToMarkdown('<h2>Subtitle</h2>')).toBe('## Subtitle');
      expect(htmlToMarkdown('<h3>Section</h3>')).toBe('### Section');
    });

    it('converts bold and italic', () => {
      expect(htmlToMarkdown('<strong>bold</strong>')).toBe('**bold**');
      expect(htmlToMarkdown('<b>bold</b>')).toBe('**bold**');
      expect(htmlToMarkdown('<em>italic</em>')).toBe('*italic*');
      expect(htmlToMarkdown('<i>italic</i>')).toBe('*italic*');
    });

    it('converts strikethrough', () => {
      expect(htmlToMarkdown('<s>deleted</s>')).toBe('~~deleted~~');
      expect(htmlToMarkdown('<strike>deleted</strike>')).toBe('~~deleted~~');
    });

    it('converts inline code', () => {
      expect(htmlToMarkdown('<code>const x = 1</code>')).toBe('`const x = 1`');
    });

    it('preserves code blocks through a Markdown roundtrip', () => {
      const html = '<pre><code>function test() {}</code></pre>';
      // Assert real Markdown, not the raw-HTML fallback silently passing.
      expect(htmlToMarkdown(html)).toBe('```\nfunction test() {}\n```');
      expect(sanitizeHtml(markdownToHtml(htmlToMarkdown(html)))).toBe(sanitizeHtml(html));
    });

    it('preserves a multi-line code block as real fenced Markdown', () => {
      const html = '<pre><code>function test() {\n  return 1;\n}</code></pre>';
      expect(htmlToMarkdown(html)).toBe('```\nfunction test() {\n  return 1;\n}\n```');
      expect(sanitizeHtml(markdownToHtml(htmlToMarkdown(html)))).toBe(sanitizeHtml(html));
    });

    it('keeps a blank line inside a code block instead of splitting the block', () => {
      const html = '<pre><code>first\n\nsecond</code></pre>';
      expect(htmlToMarkdown(html)).toBe('```\nfirst\n\nsecond\n```');
      expect(sanitizeHtml(markdownToHtml(htmlToMarkdown(html)))).toBe(sanitizeHtml(html));
    });

    describe('a body kept as HTML with a blank line in its code block (issue #390)', () => {
      // A blank line ends a Markdown HTML block, so the export writes the newline
      // before each blank line as &#10;. Parsing gives back the same text.
      const blankLine = /\n[ \t]*\r?\n/;
      const cases: [string, string][] = [
        ['an empty line', '<h1>T</h1><blockquote><p>q <strong>b</strong></p><ul><li><p>i</p></li></ul></blockquote><pre><code>c\n\n\tt</code></pre><hr><p>end</p>'],
        ['a line of spaces and tabs', '<p><u>u</u></p><pre><code>a\n \t \nb</code></pre><p>after</p>'],
        ['several blank lines in a row', '<p><u>u</u></p><pre><code>a\n\n\n\nb</code></pre>'],
        ['a blank last line', '<p><u>u</u></p><pre><code>a\n\n</code></pre><p>after</p>'],
        ['two code blocks', '<p><u>u</u></p><pre><code>a\n\nb</code></pre><pre><code>c\n\nd</code></pre>'],
      ];

      it.each(cases)('imports back unchanged: %s', (_name, html) => {
        const md = htmlToMarkdown(html);
        expect(md).toContain('<pre>');
        expect(md).not.toMatch(blankLine);
        expect(sanitizeHtml(md)).toBe(sanitizeHtml(html));
        expect(sanitizeHtml(markdownToHtml(md))).toBe(sanitizeHtml(html));
      });

      it('leaves a kept body with no blank line byte for byte', () => {
        const html = '<p><u>u</u></p><pre><code>a\nb</code></pre>';
        expect(htmlToMarkdown(html)).toBe(sanitizeHtml(html));
      });

      it('leaves a body that converts to Markdown alone', () => {
        expect(htmlToMarkdown('<p>x</p><pre><code>a\n\nb</code></pre>')).toBe('x\n\n```\na\n\nb\n```');
      });

      it('imports a file exported before the fix as it always did', () => {
        // The old export wrote the blank line as is. The importer is unchanged, so
        // such a file still splits there: no file reads differently than before.
        const old = '<p><u>u</u></p><pre><code>a\n\nb</code></pre>';
        expect(markdownToHtml(old)).toBe('<p><u>u</u></p><pre><code>a</code></pre><p>b&lt;/code&gt;&lt;/pre&gt;</p>');
      });
    });

    it('converts an ordered list that follows a bullet list with no blank line', () => {
      // Markdown written elsewhere need not separate adjacent blocks.
      expect(markdownToHtml('- Bullet\n1. Number')).toBe('<ul><li>Bullet</li></ul><ol><li>Number</li></ol>');
    });

    it('preserves unordered lists through a Markdown roundtrip', () => {
      const html = '<ul><li>Item 1</li><li>Item 2</li></ul>';
      // Assert real Markdown, not the raw-HTML fallback silently passing.
      expect(htmlToMarkdown(html)).toBe('- Item 1\n- Item 2');
      expect(sanitizeHtml(markdownToHtml(htmlToMarkdown(html)))).toBe(sanitizeHtml(html));
    });

    it('preserves ordered lists through a Markdown roundtrip', () => {
      const html = '<ol><li>First</li><li>Second</li></ol>';
      // Assert real Markdown, not the raw-HTML fallback silently passing.
      expect(htmlToMarkdown(html)).toBe('1. First\n2. Second');
      expect(sanitizeHtml(markdownToHtml(htmlToMarkdown(html)))).toBe(sanitizeHtml(html));
    });

    it('preserves task lists through a Markdown roundtrip', () => {
      // Tiptap wraps task item text in a paragraph; match what the editor emits.
      const html = '<ul data-type="taskList"><li data-type="taskItem" data-checked="false"><p>Todo</p></li><li data-type="taskItem" data-checked="true"><p>Done</p></li></ul>';
      // Assert real Markdown, not the raw-HTML fallback silently passing.
      expect(htmlToMarkdown(html)).toBe('- [ ] Todo\n- [x] Done');
      expect(sanitizeHtml(markdownToHtml(htmlToMarkdown(html)))).toBe(sanitizeHtml(html));
    });

    it('preserves blockquotes through a Markdown roundtrip', () => {
      const html = '<blockquote>Quote</blockquote>';
      // Assert real Markdown, not the raw-HTML fallback silently passing.
      expect(htmlToMarkdown(html)).toBe('> Quote');
      expect(sanitizeHtml(markdownToHtml(htmlToMarkdown(html)))).toBe(sanitizeHtml(html));
    });

    it('converts links', () => {
      const html = '<a href="https://example.com">Example</a>';
      expect(htmlToMarkdown(html)).toBe('[Example](https://example.com)');
    });

    it('preserves paragraphs and line breaks through a Markdown roundtrip', () => {
      const html = '<p>Paragraph</p><br><hr>';
      expect(sanitizeHtml(markdownToHtml(htmlToMarkdown(html)))).toBe(sanitizeHtml(html));
    });

    it('decodes HTML entities', () => {
      // Note: entities are decoded in order defined in the function
      expect(htmlToMarkdown('&amp;')).toBe('&');
      expect(htmlToMarkdown('&lt;')).toBe('<');
      expect(htmlToMarkdown('&gt;')).toBe('>');
      expect(htmlToMarkdown('&quot;')).toBe('"');
      // &nbsp; becomes space, but trailing/leading spaces get trimmed
      expect(htmlToMarkdown('Hello&nbsp;World')).toBe('Hello World');
    });

    it('removes unknown HTML tags', () => {
      expect(htmlToMarkdown('<div><span>Text</span></div>')).toBe('Text');
    });
  });

  describe('markdownToHtml', () => {
    describe('a file that opens with a literal block tag', () => {
      it('parses the Markdown below the leading HTML block', () => {
        // CommonMark permits this: a raw-HTML block, a blank line, then
        // Markdown. The whole file used to be returned as raw HTML, so
        // everything after the first line rendered as literal text.
        const md = '<p> tags define paragraphs in HTML.</p>\n\n# A real heading\n\nSome **bold** prose.';
        const html = markdownToHtml(md);

        expect(html).toContain('<h1>A real heading</h1>');
        expect(html).toContain('<strong>bold</strong>');
        expect(html).not.toContain('# A real heading');
      });

      it('keeps the leading block as HTML rather than escaping it', () => {
        const html = markdownToHtml('<blockquote>quoted</blockquote>\n\nPlain prose.');

        expect(html).toContain('<blockquote>quoted</blockquote>');
        expect(html).not.toContain('&lt;blockquote&gt;');
      });

      it('keeps a blank line inside a leading <pre> block instead of splitting it', () => {
        // CommonMark treats <pre> as a type 1 HTML block: it ends at its
        // closing tag, not at a blank line. Ending it at the blank line cuts
        // the sample in half and escapes the tags after the break into
        // visible text — silent corruption of exactly the content a code
        // block exists to preserve.
        const html = markdownToHtml('<pre><code>alpha\n\nbeta</code></pre>\n\n# Heading');

        expect(html).toContain('alpha\n\nbeta');
        expect(html).not.toContain('&lt;/pre&gt;');
        expect(html).toContain('<h1>Heading</h1>');
      });

      it('runs an unclosed <pre> to the end of the input', () => {
        const html = markdownToHtml('<pre><code>alpha\n\nbeta');

        expect(html).toContain('alpha\n\nbeta');
      });

    it('walks thousands of blank-line separated blocks without recursing on the remainder', () => {
      // The scan must not recurse or re-slice what is left: either spends a
      // stack frame per block and copies the remainder each time, so a file
      // well under the 10MB import limit could overflow the stack or stall.
      //
      // There is no wall-clock assertion here on purpose. Cost at this scale
      // is dominated by DOMPurify, not by the scan — a bare loop of
      // sanitizeHtml('<hr>') shows the same superlinear curve under jsdom
      // (0.64 → 4.79 ms/call from 500 to 4000 calls), so a timing bound would
      // pin the test environment rather than this function. Every block is
      // sanitized separately because sanitizing the run as one string lets an
      // unclosed tag swallow the block after it.
      const md = `${Array.from({ length: 2000 }, (_, i) => `<p>block ${i}</p>`).join('\n\n')}\n\n# End`;

      const html = markdownToHtml(md);

      expect(html).toContain('<p>block 0</p>');
      expect(html).toContain('<p>block 1999</p>');
      expect(html).toContain('<h1>End</h1>');
    }, 60000);

      it('parses Markdown after several stacked HTML blocks', () => {
        const html = markdownToHtml('<hr>\n\n<p>intro</p>\n\n## Later heading');

        expect(html).toContain('<h2>Later heading</h2>');
      });
    });

    describe('does not fire where the passthrough is load-bearing', () => {
      it('returns our own whole-note fallback block verbatim', () => {
        // htmlToMarkdown stores a note it cannot convert losslessly as one
        // raw-HTML block with nothing after it. Tiptap's getHTML() emits no
        // blank lines, so there is no blank line to split on and the block
        // must come back unchanged.
        const fallback = '<p>Text with <strong>markup</strong> the serializer would mangle</p><ul><li>a</li></ul>';

        // Sanitized, not parsed: the block comes back as HTML rather than
        // being escaped into literal text.
        expect(markdownToHtml(fallback)).toBe(sanitizeHtml(fallback));
        expect(markdownToHtml(fallback)).toContain('<strong>markup</strong>');
      });

      it('survives a round trip through htmlToMarkdown for a fallback note', () => {
        const original = '<p>Alignment <span style="color: red">and marks</span></p>';

        expect(markdownToHtml(htmlToMarkdown(original))).toBe(sanitizeHtml(original));
      });

      it('leaves ordinary Markdown alone', () => {
        const html = markdownToHtml('# Heading\n\nProse with **bold**.');

        expect(html).toContain('<h1>Heading</h1>');
        expect(html).toContain('<strong>bold</strong>');
      });

      it('does not treat an inline tag mid-document as a block boundary', () => {
        const html = markdownToHtml('Prose mentioning <em>emphasis</em> inline.');

        expect(html).toContain('&lt;em&gt;');
      });
    });

    it('converts headers', () => {
      expect(markdownToHtml('# Title')).toContain('<h1>Title</h1>');
      expect(markdownToHtml('## Subtitle')).toContain('<h2>Subtitle</h2>');
      expect(markdownToHtml('### Section')).toContain('<h3>Section</h3>');
    });

    it('converts bold and italic', () => {
      expect(markdownToHtml('**bold**')).toContain('<strong>bold</strong>');
      expect(markdownToHtml('*italic*')).toContain('<em>italic</em>');
      expect(markdownToHtml('***both***')).toContain('<strong><em>both</em></strong>');
    });

    it('converts strikethrough', () => {
      expect(markdownToHtml('~~deleted~~')).toContain('<s>deleted</s>');
    });

    it('converts inline code', () => {
      expect(markdownToHtml('`code`')).toContain('<code>code</code>');
    });

    it('converts code blocks', () => {
      const md = '```\ncode\n```';
      expect(markdownToHtml(md)).toContain('<pre><code>');
    });

    it('converts unordered lists', () => {
      const md = '- Item 1\n- Item 2';
      const result = markdownToHtml(md);
      expect(result).toContain('<ul>');
      expect(result).toContain('<li>Item 1</li>');
    });

    it('converts task lists', () => {
      const md = '- [ ] Todo\n- [x] Done';
      const result = markdownToHtml(md);
      expect(result).toContain('data-type="taskList"');
      expect(result).toContain('data-checked="false"');
      expect(result).toContain('data-checked="true"');
    });

    it('converts blockquotes', () => {
      expect(markdownToHtml('> Quote')).toBe('<blockquote>Quote</blockquote>');
    });

    it('converts links', () => {
      expect(markdownToHtml('[Example](https://example.com)')).toContain(
        '<a href="https://example.com">Example</a>'
      );
    });

    it('converts horizontal rules', () => {
      expect(markdownToHtml('---')).toContain('<hr>');
    });

    it('escapes HTML in input', () => {
      const result = markdownToHtml('<script>alert("xss")</script>');
      expect(result).not.toContain('<script>');
      expect(result).toContain('&lt;script&gt;');
    });
  });

  describe('parseMultiNoteMarkdown', () => {
    it('returns null for non-combined format', () => {
      expect(parseMultiNoteMarkdown('Just regular text')).toBeNull();
      expect(parseMultiNoteMarkdown('# Not the right format')).toBeNull();
    });

    it('parses single note', () => {
      const md = '---\n# Note Title\n---\n\nContent here';
      const result = parseMultiNoteMarkdown(md);

      expect(result).not.toBeNull();
      expect(result).toHaveLength(1);
      expect(result![0].title).toBe('Note Title');
      expect(result![0].content).toBe('Content here');
      expect(result![0].tags).toEqual([]);
    });

    it('parses single note with tags', () => {
      const md = '---\n# Note Title\nTags: tag1, tag2\n---\n\nContent here';
      const result = parseMultiNoteMarkdown(md);

      expect(result).not.toBeNull();
      expect(result![0].tags).toEqual(['tag1', 'tag2']);
    });

    it('parses multiple notes', () => {
      const md = '---\n# First Note\n---\n\nFirst content\n\n---\n\n---\n# Second Note\n---\n\nSecond content';
      const result = parseMultiNoteMarkdown(md);

      expect(result).not.toBeNull();
      expect(result).toHaveLength(2);
      expect(result![0].title).toBe('First Note');
      expect(result![1].title).toBe('Second Note');
    });

    it('handles notes with empty content', () => {
      const md = '---\n# Empty Note\n---\n\n';
      const result = parseMultiNoteMarkdown(md);

      expect(result).not.toBeNull();
      expect(result![0].content).toBe('');
    });

    it('handles notes with multiline content', () => {
      const md = '---\n# Multiline\n---\n\nLine 1\n\nLine 2\n\nLine 3';
      const result = parseMultiNoteMarkdown(md);

      expect(result).not.toBeNull();
      expect(result![0].content).toContain('Line 1');
      expect(result![0].content).toContain('Line 2');
      expect(result![0].content).toContain('Line 3');
    });

    it('trims whitespace from tags', () => {
      const md = '---\n# Note\nTags:  tag1 ,  tag2 , tag3  \n---\n\nContent';
      const result = parseMultiNoteMarkdown(md);

      expect(result![0].tags).toEqual(['tag1', 'tag2', 'tag3']);
    });
  });

  describe('exportNoteToJSON', () => {
    it('exports single note with correct structure', () => {
      const note = createMockNote({
        title: 'Test',
        content: '<p>Content</p>',
        createdAt: new Date('2024-01-01T12:00:00Z'),
        updatedAt: new Date('2024-01-02T12:00:00Z'),
      });

      const result = JSON.parse(exportNoteToJSON(note));

      expect(result.version).toBe(1);
      expect(result.exportedAt).toBeDefined();
      expect(result.note.title).toBe('Test');
      expect(result.note.content).toBe('<p>Content</p>');
    });

    it('includes tag names', () => {
      const tag = createMockTag({ name: 'Important' });
      const note = createMockNote({ tags: [tag] });

      const result = JSON.parse(exportNoteToJSON(note));

      expect(result.note.tags).toEqual(['Important']);
    });
  });

  describe('exportNoteToMarkdown', () => {
    it('exports note with correct format', () => {
      const note = createMockNote({
        title: 'My Note',
        content: '<p>Hello world</p>',
      });

      const result = exportNoteToMarkdown(note);

      expect(result).toContain('---\n# My Note');
      expect(result).toContain('---\n\n');
      expect(result).toContain('Hello world');
    });

    it('includes tags line when tags exist', () => {
      const tag = createMockTag({ name: 'Work' });
      const note = createMockNote({ title: 'Tagged', tags: [tag] });

      const result = exportNoteToMarkdown(note);

      expect(result).toContain('Tags: Work');
    });

    it('omits tags line when no tags', () => {
      const note = createMockNote({ title: 'No Tags', tags: [] });

      const result = exportNoteToMarkdown(note);

      expect(result).not.toContain('Tags:');
    });

    it('uses Untitled for empty title', () => {
      const note = createMockNote({ title: '' });

      const result = exportNoteToMarkdown(note);

      expect(result).toContain('# Untitled');
    });
  });

  describe('exportAllNotesToMarkdown', () => {
    it('exports each note as separate file object', () => {
      const notes = [
        createMockNote({ title: 'First Note' }),
        createMockNote({ title: 'Second Note' }),
      ];

      const result = exportAllNotesToMarkdown(notes);

      expect(result).toHaveLength(2);
      expect(result[0].filename).toBe('First-Note.md');
      expect(result[0].content).toContain('# First Note');
      expect(result[1].filename).toBe('Second-Note.md');
      expect(result[1].content).toContain('# Second Note');
    });

    it('sanitizes filenames', () => {
      const note = createMockNote({ title: 'Test: Note! @#$%' });

      const result = exportAllNotesToMarkdown([note]);

      expect(result[0].filename).toBe('Test-Note-.md');
    });

    it('handles untitled notes with index', () => {
      const notes = [
        createMockNote({ title: '' }),
        createMockNote({ title: '' }),
      ];

      const result = exportAllNotesToMarkdown(notes);

      expect(result[0].filename).toBe('Untitled-1.md');
      expect(result[1].filename).toBe('Untitled-2.md');
    });

    it('truncates long filenames', () => {
      const note = createMockNote({ title: 'A'.repeat(100) });

      const result = exportAllNotesToMarkdown([note]);

      // Filename should be truncated to 50 chars + .md
      expect(result[0].filename.length).toBe(53); // 50 + '.md'
    });
  });

  describe('downloadMarkdownZip', () => {
    beforeEach(() => {
      const mockLink = {
        href: '',
        download: '',
        click: vi.fn(),
      };
      vi.spyOn(document, 'createElement').mockReturnValue(mockLink as unknown as HTMLAnchorElement);
      vi.spyOn(document.body, 'appendChild').mockImplementation(() => mockLink as unknown as HTMLAnchorElement);
      vi.spyOn(document.body, 'removeChild').mockImplementation(() => mockLink as unknown as HTMLAnchorElement);
    });

    it('creates combined markdown file', async () => {
      const notes = [
        createMockNote({ title: 'Note 1', content: '<p>Content 1</p>' }),
        createMockNote({ title: 'Note 2', content: '<p>Content 2</p>' }),
      ];

      await downloadMarkdownZip(notes);

      expect(URL.createObjectURL).toHaveBeenCalled();
      expect(document.createElement).toHaveBeenCalledWith('a');
    });

    it('triggers the download synchronously, before any await can retire the user gesture', async () => {
      // downloadMarkdownZip is async, but nothing in it may suspend before
      // downloadFile runs. Browsers only honour a programmatic download while
      // the user activation from the originating click is still live, so an
      // await here would silently break exports on the large libraries this
      // path exists for. Calling without awaiting proves the click already
      // happened in the caller's own task.
      const notes = Array.from({ length: 25 }, (_, i) =>
        createMockNote({ title: `Note ${i}`, content: `<p>Body ${i}</p>` })
      );

      const pending = downloadMarkdownZip(notes);

      expect(document.createElement).toHaveBeenCalledWith('a');
      await pending;
    });

    it('keeps every note and its separator in the combined file', async () => {
      const notes = Array.from({ length: 25 }, (_, i) =>
        createMockNote({ title: `Note ${i}`, content: `<p>Body ${i}</p>` })
      );
      const blobText: string[] = [];
      const RealBlob = globalThis.Blob;
      vi.stubGlobal('Blob', class extends RealBlob {
        constructor(parts: BlobPart[], options?: BlobPropertyBag) {
          super(parts, options);
          blobText.push(parts.join(''));
        }
      });

      await downloadMarkdownZip(notes);

      const content = blobText.join('');
      for (let i = 0; i < 25; i++) expect(content).toContain(`# Note ${i}`);
      expect(content.split('\n\n---\n\n')).toHaveLength(25);
      vi.unstubAllGlobals();
    });

    it('uses date-based filename with timestamp', async () => {
      const mockLink = { href: '', download: '', click: vi.fn() };
      vi.spyOn(document, 'createElement').mockReturnValue(mockLink as unknown as HTMLAnchorElement);

      await downloadMarkdownZip([createMockNote()]);

      // Filename should contain 'yidhan-export-' with date and time (HHMMSS) format
      expect(mockLink.download).toMatch(/yidhan-export-\d{4}-\d{2}-\d{2}-\d{6}\.md/);
    });
  });

  describe('readFileAsText', () => {
    it('resolves with file contents', async () => {
      const file = new File(['test content'], 'test.txt', { type: 'text/plain' });

      const result = await readFileAsText(file);

      expect(result).toBe('test content');
    });

    it('handles empty file', async () => {
      const file = new File([''], 'empty.txt', { type: 'text/plain' });

      const result = await readFileAsText(file);

      expect(result).toBe('');
    });

    it('handles unicode content', async () => {
      const file = new File(['Hello 世界 🌍'], 'unicode.txt', { type: 'text/plain' });

      const result = await readFileAsText(file);

      expect(result).toBe('Hello 世界 🌍');
    });
  });

  describe('getSanitizedFilename', () => {
    it('keeps alphanumeric characters', () => {
      expect(getSanitizedFilename('Test Note 123')).toBe('Test-Note-123');
    });

    it('removes special characters', () => {
      expect(getSanitizedFilename('Test: Note! @#$%')).toBe('Test-Note-');
    });

    it('truncates long filenames', () => {
      const longTitle = 'A'.repeat(100);
      expect(getSanitizedFilename(longTitle).length).toBe(50);
    });

    it('returns Untitled for empty string', () => {
      expect(getSanitizedFilename('')).toBe('Untitled');
    });

    it('returns Untitled when result would be empty', () => {
      expect(getSanitizedFilename('!@#$%')).toBe('Untitled');
    });

    it('replaces multiple spaces with single hyphen', () => {
      expect(getSanitizedFilename('Test    Note')).toBe('Test-Note');
    });
  });

  describe('formatNoteForClipboard', () => {
    it('formats note with title and content', () => {
      const note = createMockNote({
        title: 'My Note',
        content: '<p>Hello</p>',
        tags: [],
      });

      const result = formatNoteForClipboard(note);

      expect(result).toContain('My Note');
      expect(result).toContain('Hello');
    });

    it('includes tags when present', () => {
      const tag1 = createMockTag({ name: 'Work' });
      const tag2 = createMockTag({ name: 'Important' });
      const note = createMockNote({ tags: [tag1, tag2] });

      const result = formatNoteForClipboard(note);

      expect(result).toContain('Tags: Work, Important');
    });

    it('omits tags line when no tags', () => {
      const note = createMockNote({ tags: [] });

      const result = formatNoteForClipboard(note);

      expect(result).not.toContain('Tags:');
    });

    it('uses Untitled for empty title', () => {
      const note = createMockNote({ title: '' });

      const result = formatNoteForClipboard(note);

      expect(result).toContain('Untitled');
    });
  });

  describe('formatNoteForClipboardHtml', () => {
    it('wraps title in h1', () => {
      const note = createMockNote({ title: 'My Title' });

      const result = formatNoteForClipboardHtml(note);

      expect(result).toContain('<h1>My Title</h1>');
    });

    it('includes styled tags paragraph', () => {
      const tag = createMockTag({ name: 'Work' });
      const note = createMockNote({ tags: [tag] });

      const result = formatNoteForClipboardHtml(note);

      expect(result).toContain('Tags: Work');
      expect(result).toContain('style=');
    });

    it('includes note content', () => {
      const note = createMockNote({ content: '<p>My content</p>' });

      const result = formatNoteForClipboardHtml(note);

      expect(result).toContain('<p>My content</p>');
    });
  });

  describe('htmlToPlainText', () => {
    it('extracts text from HTML', () => {
      const result = htmlToPlainText('<p>Hello <strong>world</strong></p>');
      expect(result).toContain('Hello');
      expect(result).toContain('world');
    });

    it('converts task list items with checkboxes', () => {
      const html = '<ul data-type="taskList"><li data-type="taskItem" data-checked="false">Todo</li><li data-type="taskItem" data-checked="true">Done</li></ul>';
      const result = htmlToPlainText(html);
      expect(result).toContain('[ ] Todo');
      expect(result).toContain('[x] Done');
    });

    it('converts unordered list items with bullets', () => {
      const html = '<ul><li>Item 1</li><li>Item 2</li></ul>';
      const result = htmlToPlainText(html);
      expect(result).toContain('• Item 1');
      expect(result).toContain('• Item 2');
    });

    it('converts ordered list items with numbers', () => {
      const html = '<ol><li>First</li><li>Second</li></ol>';
      const result = htmlToPlainText(html);
      expect(result).toContain('1. First');
      expect(result).toContain('2. Second');
    });

    it('converts blockquotes with prefix', () => {
      const html = '<blockquote>Quote</blockquote>';
      const result = htmlToPlainText(html);
      expect(result).toContain('> Quote');
    });

    it('converts horizontal rules', () => {
      const html = '<p>Before</p><hr><p>After</p>';
      const result = htmlToPlainText(html);
      expect(result).toContain('---');
    });
  });

  describe('copyNoteToClipboard', () => {
    beforeEach(() => {
      vi.clearAllMocks();
    });

    it('copies formatted text to clipboard', async () => {
      const note = createMockNote({
        title: 'Test',
        content: '<p>Content</p>',
      });

      await copyNoteToClipboard(note);

      expect(navigator.clipboard.writeText).toHaveBeenCalled();
      const calledWith = vi.mocked(navigator.clipboard.writeText).mock.calls[0][0];
      expect(calledWith).toContain('Test');
      expect(calledWith).toContain('Content');
    });
  });

  describe('copyNoteWithFormatting', () => {
    beforeEach(() => {
      vi.clearAllMocks();
      // ClipboardItem is now mocked globally in setup.ts
    });

    it('copies with both plain text and HTML formats', async () => {
      const note = createMockNote({
        title: 'Test',
        content: '<p>Content</p>',
      });

      await copyNoteWithFormatting(note);

      expect(navigator.clipboard.write).toHaveBeenCalled();
      const writeCall = vi.mocked(navigator.clipboard.write).mock.calls[0][0];
      expect(writeCall).toHaveLength(1);
    });

    it('sanitizes rich HTML before writing to clipboard', async () => {
      const note = createMockNote({
        title: '<script>Title</script>',
        content: '<p onclick="alert(1)">Content</p><script>alert("xss")</script>',
        tags: [createMockTag({ name: '<tag>' })],
      });

      await copyNoteWithFormatting(note);

      const writeCall = vi.mocked(navigator.clipboard.write).mock.calls[0][0];
      expect(writeCall).toHaveLength(1);

      const html = formatNoteForClipboardHtml(note);
      expect(html).toContain('&lt;script&gt;Title&lt;/script&gt;');
      expect(html).toContain('Tags: &lt;tag&gt;');
      expect(html).toContain('<p>Content</p>');
      expect(html).not.toContain('onclick');
      expect(html).not.toContain('<script>');
    });
  });

  describe('downloadFile', () => {
    beforeEach(() => {
      // Mock DOM methods
      const mockLink = {
        href: '',
        download: '',
        click: vi.fn(),
      };
      vi.spyOn(document, 'createElement').mockReturnValue(mockLink as unknown as HTMLAnchorElement);
      vi.spyOn(document.body, 'appendChild').mockImplementation(() => mockLink as unknown as HTMLAnchorElement);
      vi.spyOn(document.body, 'removeChild').mockImplementation(() => mockLink as unknown as HTMLAnchorElement);
    });

    it('creates blob URL and triggers download', () => {
      downloadFile('content', 'test.txt', 'text/plain');

      expect(URL.createObjectURL).toHaveBeenCalled();
      expect(document.createElement).toHaveBeenCalledWith('a');
      expect(URL.revokeObjectURL).toHaveBeenCalled();
    });
  });

  describe('constants', () => {
    it('has correct MAX_IMPORT_NOTES value', () => {
      expect(MAX_IMPORT_NOTES).toBe(1000);
    });

    it('has correct MAX_TITLE_LENGTH value', () => {
      expect(MAX_TITLE_LENGTH).toBe(500);
    });

    it('has correct MAX_TAG_NAME_LENGTH value', () => {
      expect(MAX_TAG_NAME_LENGTH).toBe(20);
    });
  });
});

// ============================================================================
// Locked notes in exports (item 41)
// ============================================================================

describe('exports leave out notes that could not be opened', () => {
  function note(overrides: Partial<Note> & { id: string }): Note {
    return {
      title: overrides.id,
      content: `<p>${overrides.id}</p>`,
      createdAt: new Date('2026-01-01'),
      updatedAt: new Date('2026-01-01'),
      tags: [],
      pinned: false,
      ...overrides,
    };
  }

  const readable = note({ id: 'readable' });
  const locked = note({ id: 'locked', title: '', content: '', decryptionFailed: true });

  it('partitions readable notes from locked ones', () => {
    const { exportable, omittedCount } = partitionExportableNotes([readable, locked]);

    expect(exportable.map((n) => n.id)).toEqual(['readable']);
    expect(omittedCount).toBe(1);
  });

  it('reports nothing omitted when every note is readable', () => {
    expect(partitionExportableNotes([readable]).omittedCount).toBe(0);
    expect(describeOmittedNotes(0)).toBe('');
  });

  it('says "1 note could not be included" for exactly one', () => {
    expect(describeOmittedNotes(1)).toMatch(/^1 note could not be included/);
  });

  it('pluralises for more than one', () => {
    expect(describeOmittedNotes(3)).toMatch(/^3 notes could not be included/);
  });

  it('keeps a locked note out of the JSON export', () => {
    const parsed = JSON.parse(exportNotesToJSON([readable, locked], [])) as {
      notes: { title: string }[];
    };

    expect(parsed.notes).toHaveLength(1);
    expect(parsed.notes[0].title).toBe('readable');
  });

  it('keeps a locked note out of the Markdown export', () => {
    const files = exportAllNotesToMarkdown([readable, locked]);

    expect(files).toHaveLength(1);
    expect(files[0].content).toContain('readable');
  });

  it('keeps a locked note out of a full account backup', () => {
    const backup = JSON.parse(
      exportFullAccountData([readable, locked], [], [], { displayName: null, email: 'a@b.c' })
    ) as { notes: { title: string }[] };

    expect(backup.notes).toHaveLength(1);
    expect(backup.notes[0].title).toBe('readable');
  });
});

describe('exports split to what the importer takes', () => {
  const bytes = (text: string) => new TextEncoder().encode(text).length;
  const notesOf = (count: number, content: string) => Array.from({ length: count }, (_, i) =>
    createMockNote({ id: `n${i}`, title: `T${i}`, content }));
  const titles = (files: string[]) => files.flatMap((file) => parseImportedJSON(file).notes.map((n) => n.title));

  it('counts notes: 1,000 fit in one file, 1,001 do not', () => {
    expect(exportNotesToJSONFiles(notesOf(1000, ''), [])).toHaveLength(1);
    expect(exportNotesToJSONFiles(notesOf(1001, ''), [])).toHaveLength(2);
  });

  it('counts UTF-8 bytes with the tags in every part, and keeps every note in order', () => {
    const notes = notesOf(40, `<p>${'நன்றி"\n'.repeat(20)}</p>`);
    const tags = Array.from({ length: 40 }, (_, i) => createMockTag({ name: `tag ${i}` })); // over half a file
    const files = exportNotesToJSONFiles(notes, tags, 5000);
    expect(files.length).toBeGreaterThan(2);
    for (const file of files) {
      expect(bytes(file)).toBeLessThanOrEqual(5000);
      expect(parseImportedJSON(file).tags).toHaveLength(40);
    }
    expect(titles(files)).toEqual(notes.map((n) => n.title));
  });

  it('gives a note too large for any file its own, and drops nothing', () => {
    const notes = [...notesOf(2, 'x'), createMockNote({ title: 'big', content: 'x'.repeat(9000) })];
    expect(titles(exportNotesToJSONFiles(notes, [], 5000))).toEqual(['T0', 'T1', 'big']);
  });

  it('writes one file, as before, when there is nothing to export', () => {
    expect(exportNotesToJSONFiles([], [])).toHaveLength(1);
  });

  it('names a share link in every part, also when its note is in another part', () => {
    const share = { noteTitle: '', noteId: 'n0', token: 't', expiresAt: null, createdAt: '2026-01-01T00:00:00Z' };
    const files = exportAccountDataFiles(notesOf(1001, ''), [], [share], { displayName: null, email: 'a@b.c' });
    expect(files.map((file) => JSON.parse(file).shareLinks[0].noteTitle)).toEqual(['T0', 'T0']);
  });
});
