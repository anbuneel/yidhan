import DOMPurify from 'dompurify';
import { describe, it, expect, vi } from 'vitest';
import { sanitizeHtml, escapeHtml, sanitizeText, htmlToPlainText } from './sanitize';

describe('sanitizeHtml', () => {
  it('allows safe HTML tags', () => {
    const input = '<p>Hello <strong>world</strong></p>';
    expect(sanitizeHtml(input)).toBe(input);
  });

  it('allows headings', () => {
    const input = '<h1>Title</h1><h2>Subtitle</h2>';
    expect(sanitizeHtml(input)).toBe(input);
  });

  it('allows lists', () => {
    const input = '<ul><li>Item 1</li><li>Item 2</li></ul>';
    expect(sanitizeHtml(input)).toBe(input);
  });

  it('removes script tags', () => {
    const input = '<p>Hello</p><script>alert("xss")</script>';
    expect(sanitizeHtml(input)).toBe('<p>Hello</p>');
  });

  it('removes iframe tags', () => {
    const input = '<p>Content</p><iframe src="evil.com"></iframe>';
    expect(sanitizeHtml(input)).toBe('<p>Content</p>');
  });

  it('removes event handlers', () => {
    const input = '<p onclick="alert(1)">Click me</p>';
    expect(sanitizeHtml(input)).toBe('<p>Click me</p>');
  });

  it('removes onerror handlers from images', () => {
    const input = '<img src="x" onerror="alert(1)">';
    // img is not in allowed tags, so it gets stripped
    expect(sanitizeHtml(input)).toBe('');
  });

  it('allows links with href', () => {
    const input = '<a href="https://example.com">Link</a>';
    expect(sanitizeHtml(input)).toContain('href="https://example.com"');
  });

  it('adds noopener noreferrer to links with target="_blank"', () => {
    const input = '<a href="https://example.com" target="_blank">External Link</a>';
    const output = sanitizeHtml(input);
    expect(output).toContain('rel="noopener noreferrer"');
    expect(output).toContain('target="_blank"');
  });

  it('strips class attributes', () => {
    const input = '<p class="custom-note">Styled text</p>';
    expect(sanitizeHtml(input)).toBe('<p>Styled text</p>');
  });

  it('preserves safe text-align styles on supported block elements', () => {
    const input = '<p style="text-align: center">Centered text</p>';
    expect(sanitizeHtml(input)).toBe('<p style="text-align: center;">Centered text</p>');
  });

  it('strips unsafe inline styles', () => {
    const input = '<p style="background:url(https://tracker.test/pixel.png)">Tracked</p>';
    expect(sanitizeHtml(input)).toBe('<p>Tracked</p>');
  });

  it('strips mixed style declarations even when they include text-align', () => {
    const input = '<p style="text-align: center; color: red">Mixed</p>';
    expect(sanitizeHtml(input)).toBe('<p>Mixed</p>');
  });

  it('strips text-align styles from unsupported elements', () => {
    const input = '<span style="text-align: center">Inline</span>';
    expect(sanitizeHtml(input)).toBe('<span>Inline</span>');
  });

  it('preserves task list structural attributes', () => {
    const input = '<ul data-type="taskList"><li data-checked="true"><label><input type="checkbox" checked disabled></label><div>Done</div></li></ul>';
    const output = sanitizeHtml(input);
    expect(output).toContain('data-type="taskList"');
    expect(output).toContain('data-checked="true"');
    expect(output).toContain('type="checkbox"');
    expect(output).toContain('checked=""');
    expect(output).toContain('disabled=""');
  });

  it('forces task list checkboxes to be disabled', () => {
    const input = '<input type="checkbox" checked>';
    const output = sanitizeHtml(input);
    expect(output).toContain('type="checkbox"');
    expect(output).toContain('disabled=""');
  });

  it('removes non-checkbox inputs', () => {
    const input = '<p>Before</p><input type="text" value="secret"><p>After</p>';
    expect(sanitizeHtml(input)).toBe('<p>Before</p><p>After</p>');
  });
});

describe('escapeHtml', () => {
  it('escapes ampersand', () => {
    expect(escapeHtml('Tom & Jerry')).toBe('Tom &amp; Jerry');
  });

  it('escapes less than', () => {
    expect(escapeHtml('1 < 2')).toBe('1 &lt; 2');
  });

  it('escapes greater than', () => {
    expect(escapeHtml('2 > 1')).toBe('2 &gt; 1');
  });

  it('escapes double quotes', () => {
    expect(escapeHtml('Say "hello"')).toBe('Say &quot;hello&quot;');
  });

  it('escapes single quotes', () => {
    expect(escapeHtml("It's fine")).toBe('It&#39;s fine');
  });

  it('escapes multiple special characters', () => {
    expect(escapeHtml('<script>"alert"</script>')).toBe(
      '&lt;script&gt;&quot;alert&quot;&lt;/script&gt;'
    );
  });

  it('leaves normal text unchanged', () => {
    expect(escapeHtml('Hello World')).toBe('Hello World');
  });
});

describe('sanitizeText', () => {
  it('strips HTML tags and escapes special chars', () => {
    const input = '<p>Hello World</p>';
    expect(sanitizeText(input)).toBe('Hello World');
  });

  it('escapes ampersands after stripping HTML', () => {
    // DOMPurify converts & to &amp; first, then escapeHtml escapes again
    // This is intentional for display safety
    const input = '<p>Tom & Jerry</p>';
    const result = sanitizeText(input);
    expect(result).toContain('amp');
  });

  it('removes all HTML tags', () => {
    const input = '<div><strong>Bold</strong> text</div>';
    expect(sanitizeText(input)).toBe('Bold text');
  });

  it('handles nested malicious content', () => {
    const input = '<script>alert("<xss>")</script>';
    expect(sanitizeText(input)).toBe('');
  });
});

describe('htmlToPlainText', () => {
  it('decodes entities instead of re-encoding them', () => {
    expect(htmlToPlainText('<p>R&amp;D &lt;draft&gt;</p>')).toBe('R&D <draft>');
  });

  it('strips tags and keeps their text', () => {
    expect(htmlToPlainText('<p>Visible <strong>text</strong></p>')).toBe('Visible text');
  });

  it('drops script and style content', () => {
    expect(htmlToPlainText('<p>a</p><script>window.__x=1</script><style>p{}</style>')).toBe('a');
  });

  it('returns encoded markup as text, which callers must escape', () => {
    expect(htmlToPlainText('&lt;img src=x onerror=alert(1)&gt;')).toBe('<img src=x onerror=alert(1)>');
  });

  it('returns an empty string for empty input', () => {
    expect(htmlToPlainText('')).toBe('');
  });

  it('does not call DOMPurify for a note made of ordinary tags', () => {
    const purify = vi.spyOn(DOMPurify, 'sanitize');
    expect(htmlToPlainText('<h2>A</h2><ul data-type="taskList"><li data-checked="true"><label><input type="checkbox"><span></span></label><div><p>b<br>c</p></div></li></ul>')).toBe('Abc');
    expect(purify).not.toHaveBeenCalled();
    purify.mockRestore();
  });

  it.each([
    ['svg', '<p>a</p><svg><title>hidden</title></svg>'],
    ['comment', '<p>a</p><!-- hidden -->'],
    ['template', '<template>hidden</template><p>a</p>'],
    ['upper case', '<P>a</P><SCRIPT>hidden</SCRIPT>'],
    ['unclosed', '<p>a</p><style>hidden'],
    ['a tag that only starts like an allowed one', '<p>a</p><picture><video>hidden</video></picture>'],
  ])('drops hidden content: %s', (_, html) => {
    expect(htmlToPlainText(html)).toBe('a');
  });

  it('reads the same text as DOMPurify from awkward but ordinary HTML', () => {
    for (const html of [
      '  leading space', '\n<p>a</p>\n<p>b</p>', 'a < b and c > d', '<p>1 &lt; 2 &amp;&amp; 3</p>', '<p>a&nbsp;b&#39;c</p>',
      '<a href="/x?a=<b>">link</a>', '<p>unclosed <strong>bold', '<pre>\n  code\n</pre>', 'no tags &copy;', '<',
    ]) {
      const fragment = DOMPurify.sanitize(html, { ALLOWED_TAGS: [], RETURN_DOM_FRAGMENT: true });
      expect(htmlToPlainText(html)).toBe(fragment.textContent);
    }
  });
});
