import { describe, it, expect } from 'vitest';

describe('formatSharedContent', () => {
  it('formats title and text into note content', async () => {
    const { formatSharedContent } = await import('./useShareTarget');
    const result = formatSharedContent({
      title: 'My Title',
      text: 'Some text content',
      url: null,
    });

    expect(result.title).toBe('My Title');
    expect(result.content).toContain('Some text content');
  });

  it('creates clickable link for safe URLs', async () => {
    const { formatSharedContent } = await import('./useShareTarget');
    const result = formatSharedContent({
      title: null,
      text: null,
      url: 'https://example.com',
    });

    expect(result.content).toContain('href="https://example.com"');
    expect(result.content).toContain('<a');
  });

  it('escapes HTML in text content', async () => {
    const { formatSharedContent } = await import('./useShareTarget');
    const result = formatSharedContent({
      title: null,
      text: '<script>alert("xss")</script>',
      url: null,
    });

    expect(result.content).not.toContain('<script>');
    expect(result.content).toContain('&lt;script&gt;');
  });

  it('renders unsafe URLs as plain text (XSS prevention)', async () => {
    const { formatSharedContent } = await import('./useShareTarget');
    const result = formatSharedContent({
      title: null,
      text: null,
      url: 'javascript:alert("xss")',
    });

    // Should not create a link
    expect(result.content).not.toContain('href=');
    expect(result.content).not.toContain('<a');
    // Should still show the URL as escaped text
    expect(result.content).toContain('javascript:alert');
  });

  it('uses default title when none provided', async () => {
    const { formatSharedContent } = await import('./useShareTarget');
    const result = formatSharedContent({
      title: null,
      text: 'Some content',
      url: null,
    });

    expect(result.title).toBe('Shared note');
  });

  it('returns empty paragraph when no content', async () => {
    const { formatSharedContent } = await import('./useShareTarget');
    const result = formatSharedContent({
      title: 'Title Only',
      text: null,
      url: null,
    });

    expect(result.content).toBe('<p></p>');
  });

  it('combines text and URL', async () => {
    const { formatSharedContent } = await import('./useShareTarget');
    const result = formatSharedContent({
      title: 'Shared Link',
      text: 'Check this out',
      url: 'https://example.com',
    });

    expect(result.title).toBe('Shared Link');
    expect(result.content).toContain('Check this out');
    expect(result.content).toContain('href="https://example.com"');
  });
});
