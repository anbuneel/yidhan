import { fireEvent, render, screen, waitFor } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { readFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { describe, expect, it, vi } from 'vitest';
import { createMockNote } from '../test/factories';
import type { NoteDeleteHandler } from '../types';
import * as notePreview from '../utils/notePreview';
import * as sanitize from '../utils/sanitize';
import { NoteCard } from './NoteCard';

function renderPreviewCard(content: string, isCompact = false) {
  const note = createMockNote({ id: 'preview-note', content });
  const onClick = vi.fn();
  const onDelete = vi.fn();
  const onTogglePin = vi.fn();
  const rendered = render(
    <NoteCard
      note={note}
      onClick={onClick}
      onDelete={onDelete}
      onTogglePin={onTogglePin}
      isCompact={isCompact}
    />
  );

  const rerenderCard = (nextContent: string, nextIsCompact = isCompact) => {
    rendered.rerender(
      <NoteCard
        note={{ ...note, content: nextContent }}
        onClick={onClick}
        onDelete={onDelete}
        onTogglePin={onTogglePin}
        isCompact={nextIsCompact}
      />
    );
  };

  return { ...rendered, rerenderCard };
}

function renderCard(onDelete: NoteDeleteHandler) {
  const note = createMockNote({ id: 'note-to-fade', title: 'A passing thought' });
  const rendered = render(
    <NoteCard
      note={note}
      onClick={vi.fn()}
      onDelete={onDelete}
      onTogglePin={vi.fn()}
    />
  );
  const card = screen.getByRole('button', { name: /Open note/ }).closest('.note-card');
  if (!card) throw new Error('Note card was not rendered');
  return { ...rendered, card, note };
}

describe('NoteCard deletion', () => {
  it('still deletes exactly once when search unmounts the card mid-animation', async () => {
    const onDelete = vi.fn().mockResolvedValue(true);
    const user = userEvent.setup({ delay: null });
    const { unmount } = renderCard(onDelete);

    await user.click(screen.getByRole('button', { name: 'Delete note' }));
    unmount();

    await waitFor(() => expect(onDelete).toHaveBeenCalledTimes(1));
    expect(onDelete).toHaveBeenCalledWith('note-to-fade');
  });

  it('does not repeat deletion when animation completion is followed by unmount', async () => {
    const onDelete = vi.fn().mockResolvedValue(true);
    const user = userEvent.setup({ delay: null });
    const { card, unmount } = renderCard(onDelete);

    await user.click(screen.getByRole('button', { name: 'Delete note' }));
    fireEvent.animationEnd(card);
    await waitFor(() => expect(onDelete).toHaveBeenCalledTimes(1));
    unmount();

    await Promise.resolve();
    expect(onDelete).toHaveBeenCalledTimes(1);
  });

  it('restores the card and explains a rejected delete', async () => {
    const onDelete = vi.fn().mockRejectedValue(new Error('IndexedDB write failed'));
    const user = userEvent.setup({ delay: null });
    const { card } = renderCard(onDelete);

    await user.click(screen.getByRole('button', { name: 'Delete note' }));
    expect(card).toHaveClass('deleting');
    fireEvent.animationEnd(card);

    expect(await screen.findByRole('alert')).toHaveTextContent(
      'This note could not be faded. Try again.'
    );
    expect(card).not.toHaveClass('deleting');
    expect(screen.getByRole('button', { name: 'Delete note' })).toBeEnabled();
    expect(onDelete).toHaveBeenCalledTimes(1);
  });

  it('restores the card with one inline message when deletion returns false', async () => {
    const onDelete = vi.fn().mockResolvedValue(false);
    const user = userEvent.setup({ delay: null });
    const { card } = renderCard(onDelete);

    await user.click(screen.getByRole('button', { name: 'Delete note' }));
    fireEvent.animationEnd(card);

    expect(await screen.findAllByRole('alert')).toHaveLength(1);
    expect(screen.getByRole('alert')).toHaveTextContent(
      'This note could not be faded. Try again.'
    );
    expect(card).not.toHaveClass('deleting');
    expect(screen.getByRole('button', { name: 'Delete note' })).toBeEnabled();
  });
});

describe('NoteCard delete button on compact cards', () => {
  it('renders delete on compact cards, visible only on touch screens', () => {
    renderPreviewCard('Short', true);
    const del = screen.getByRole('button', { name: 'Delete note' });
    expect(del.className).toMatch(/(^|\s)hidden(\s|$)/);
    expect(del.className).toMatch(/\[@media\(hover:none\)\]:flex/);
    expect(del.className).toMatch(/\[@media\(any-pointer:coarse\)\]:flex/);
  });

  it('does not hide delete on full cards', () => {
    renderPreviewCard('Short', false);
    const del = screen.getByRole('button', { name: 'Delete note' });
    expect(del.className).not.toMatch(/(^|\s)hidden(\s|$)/);
    expect(del.className).toMatch(/(^|\s)flex(\s|$)/);
  });

  it('does not render delete on decorative cards', () => {
    render(
      <NoteCard note={createMockNote()} onClick={vi.fn()} onDelete={vi.fn()} onTogglePin={vi.fn()} isCompact isDecorative />
    );
    expect(screen.queryByRole('button', { name: 'Delete note' })).toBeNull();
  });
});

describe('NoteCard preview ends on an ellipsis, not a fade', () => {
  const css = readFileSync(resolve(__dirname, '../index.css'), 'utf8')
    .replace(/\r\n/g, '\n')
    .replace(/\/\*[\s\S]*?\*\//g, '');
  const previewRules = Array.from(css.matchAll(/([^{}]*\.note-card-preview[^{}]*)\{([^}]*)\}/g));

  it('clamps the preview to five lines in CSS, so the browser draws the ellipsis', () => {
    const base = previewRules.find(([, selector]) => selector.trim() === '.note-card-preview');
    expect(base?.[2]).toContain('-webkit-line-clamp: 5');
    expect(base?.[2]).toContain('display: -webkit-box');
    expect(base?.[2]).toContain('overflow: hidden');
  });

  it('never masks or fades note text', () => {
    for (const [, , body] of previewRules) expect(body).not.toMatch(/mask-image/);
    expect(css).not.toContain('note-card-preview-overflowing');
  });

  it('keeps blocks inside the preview in one formatting context, or the clamp cannot count them', () => {
    // A flex item or an overflow box is its own context: its lines escape the clamp.
    for (const [selector, body] of previewRules) {
      if (selector.trim() === '.note-card-preview') continue;
      expect(body, selector).not.toMatch(/display:\s*(flex|grid|inline-block)/);
      expect(body, selector).not.toMatch(/overflow:\s*(hidden|auto|scroll)/);
    }
  });

  it('renders the preview without an inline height cap or a measuring observer', () => {
    const observerSpy = vi.spyOn(window, 'ResizeObserver');
    const { container } = renderPreviewCard('<p>One.</p><p>Two.</p><ul><li><p>Three</p></li></ul>');
    const preview = container.querySelector<HTMLElement>('.note-card-preview')!;

    expect(preview.style.maxHeight).toBe('');
    expect(preview).not.toHaveClass('note-card-preview-overflowing');
    expect(observerSpy).not.toHaveBeenCalled();
    observerSpy.mockRestore();
  });

  it('clamps a search snippet to five lines too', () => {
    const note = createMockNote({ title: 'T', content: `<p>${'alpha beta '.repeat(80)}</p>` });
    const { container } = render(
      <NoteCard note={note} onClick={vi.fn()} onDelete={vi.fn()} onTogglePin={vi.fn()} searchQuery="alpha" />
    );
    const snippet = container.querySelector<HTMLElement>('.search-snippet')!;
    expect(snippet).toHaveClass('line-clamp-5');
    expect(snippet.style.maxHeight).toBe('');
    expect(snippet.querySelector('mark')).not.toBeNull();
  });
});

describe('NoteCard untitled note shows its first line', () => {
  function renderUntitled(content: string, props: { isCompact?: boolean; searchQuery?: string } = {}) {
    const note = createMockNote({ id: 'untitled', title: '', content });
    return render(
      <NoteCard note={note} onClick={vi.fn()} onDelete={vi.fn()} onTogglePin={vi.fn()} {...props} />
    );
  }

  it('uses the first line as the title and in both accessible names', () => {
    const { container } = renderUntitled('<p>Call the plumber</p><p>Ask about Friday.</p>');

    expect(container.querySelector('h3')).toHaveTextContent('Call the plumber');
    expect(screen.getByRole('button', { name: 'Open note: Call the plumber' })).toBeInTheDocument();
    expect(screen.getByRole('group', { name: 'Note: Call the plumber' })).toBeInTheDocument();
  });

  it('starts the preview from the second line, so the first is not shown twice', () => {
    const { container } = renderUntitled('<p>Call the plumber</p><p>Ask about Friday.</p>');
    const preview = container.querySelector('.note-card-preview')!;

    expect(preview).toHaveTextContent('Ask about Friday.');
    expect(preview).not.toHaveTextContent('Call the plumber');
  });

  it('shows no "No content" under a note that is only its first line', () => {
    const { container } = renderUntitled('<p>Just this</p>');

    expect(container.querySelector('h3')).toHaveTextContent('Just this');
    expect(container.querySelector('.note-card-preview')).toHaveTextContent('');
  });

  it('still shows "Untitled" and "No content" for a note with no title and no body', () => {
    const { container } = renderUntitled('');

    expect(container.querySelector('h3')).toHaveTextContent('Untitled');
    expect(container.querySelector('.note-card-preview')).toHaveTextContent('No content');
    expect(screen.getByRole('button', { name: 'Open note: Untitled' })).toBeInTheDocument();
  });

  it('shows a search match that sits past the cut in a long first line', () => {
    const longLine = `${'Notes from the long meeting about the kitchen '.repeat(3)}and the sundial in the yard`;
    const { container } = renderUntitled(`<p>${longLine}</p><p>Second line.</p>`, { searchQuery: 'sundial' });

    // The title is cut before the match, so the snippet has to carry it.
    expect(container.querySelector('h3')).not.toHaveTextContent('sundial');
    expect(container.querySelector('.search-snippet mark')).toHaveTextContent('sundial');
  });

  it('does not repeat a short first line in the search snippet', () => {
    const { container } = renderUntitled('<p>Call the plumber</p><p>Ask the plumber about Friday.</p>', {
      searchQuery: 'plumber',
    });

    expect(container.querySelector('h3 mark')).toHaveTextContent('plumber');
    expect(container.querySelector('.search-snippet')).toHaveTextContent('Ask the plumber about Friday.');
    expect(container.querySelector('.search-snippet')).not.toHaveTextContent('Call the plumber');
  });

  it('starts a compact preview from the second line too', () => {
    const { container } = renderUntitled('<p>Groceries</p><ul><li><p>Milk</p></li></ul>', { isCompact: true });

    expect(container.querySelector('h3')).toHaveTextContent('Groceries');
    expect(container.querySelector('p.truncate')).toHaveTextContent('Milk');
    expect(container.querySelector('p.truncate')).not.toHaveTextContent('Groceries');
  });

  it('shows markup in the first line as text, never as elements', () => {
    const { container } = renderUntitled('<p>&lt;img src=x onerror=alert(1)&gt; &amp; more</p>');
    const title = container.querySelector('h3')!;

    expect(title).toHaveTextContent('<img src=x onerror=alert(1)> & more');
    expect(title.querySelector('img')).toBeNull();
  });

  it('highlights a search match in the first-line title', () => {
    const { container } = renderUntitled('<p>Sundial repair</p><p>Bring the brass gnomon.</p>', { searchQuery: 'sundial' });

    expect(container.querySelector('h3 mark')).toHaveTextContent('Sundial');
  });

  it('leaves a titled note alone', () => {
    const note = createMockNote({ title: 'Kept title', content: '<p>Body line</p>' });
    const { container } = render(
      <NoteCard note={note} onClick={vi.fn()} onDelete={vi.fn()} onTogglePin={vi.fn()} />
    );

    expect(container.querySelector('h3')).toHaveTextContent('Kept title');
    expect(container.querySelector('.note-card-preview')).toHaveTextContent('Body line');
  });

  it('parses <template> at most once per untitled card across full, compact, and search modes', () => {
    const origCreateElement = document.createElement.bind(document);
    let templateCount = 0;
    const spy = vi.spyOn(document, 'createElement').mockImplementation(((
      tagName: string,
      options?: ElementCreationOptions
    ) => {
      if (tagName.toLowerCase() === 'template') templateCount++;
      return origCreateElement(tagName, options);
    }) as typeof document.createElement);

    try {
      const html = '<p>Sundial notes</p><p>Check the brass gnomon at noon.</p><p>Third line.</p>';

      // Full card
      templateCount = 0;
      const full = renderUntitled(html);
      expect(templateCount).toBe(1);
      expect(full.container.querySelector('h3')).toHaveTextContent('Sundial notes');
      expect(full.container.querySelector('.note-card-preview')).toHaveTextContent('Check the brass gnomon at noon.');
      full.unmount();

      // Compact card
      templateCount = 0;
      const compact = renderUntitled(html, { isCompact: true });
      expect(templateCount).toBe(1);
      expect(compact.container.querySelector('h3')).toHaveTextContent('Sundial notes');
      expect(compact.container.querySelector('p.truncate')).toHaveTextContent('Check the brass gnomon at noon.');
      compact.unmount();

      // Search card matching body (was 3 parses before splitFirstLine)
      templateCount = 0;
      const searchBody = renderUntitled(html, { searchQuery: 'gnomon' });
      expect(templateCount).toBe(1);
      expect(searchBody.container.querySelector('.search-snippet mark')).toHaveTextContent('gnomon');
      searchBody.unmount();

      // Search card matching only first line -> falls back to HTML preview (was 4 parses)
      templateCount = 0;
      const searchTitleOnly = renderUntitled(html, { searchQuery: 'sundial' });
      expect(templateCount).toBe(1);
      expect(searchTitleOnly.container.querySelector('h3 mark')).toHaveTextContent('Sundial');
      expect(searchTitleOnly.container.querySelector('.note-card-preview')).toHaveTextContent(
        'Check the brass gnomon at noon.'
      );
      searchTitleOnly.unmount();

      // Titled card must not parse <template> at all
      templateCount = 0;
      const titled = render(
        <NoteCard
          note={createMockNote({ id: 'titled-no-parse', title: 'Named', content: html })}
          onClick={vi.fn()}
          onDelete={vi.fn()}
          onTogglePin={vi.fn()}
          searchQuery="gnomon"
        />
      );
      expect(templateCount).toBe(0);
      titled.unmount();
    } finally {
      spy.mockRestore();
    }
  });

  it('does not call truncateHtmlForPreview redundantly for untitled or titled cards', () => {
    const truncateSpy = vi.spyOn(notePreview, 'truncateHtmlForPreview');
    try {
      const html = '<p>Sundial notes</p><p>Check the brass gnomon at noon.</p><p>Third line.</p>';

      // Untitled full card: sliced once (was twice before previewSource sharing)
      truncateSpy.mockClear();
      const untitledFull = renderUntitled(html);
      expect(truncateSpy).toHaveBeenCalledTimes(1);
      untitledFull.unmount();

      // Titled full card: sliced once
      truncateSpy.mockClear();
      const titledFull = render(
        <NoteCard
          note={createMockNote({ id: 'titled-full', title: 'Named', content: html })}
          onClick={vi.fn()}
          onDelete={vi.fn()}
          onTogglePin={vi.fn()}
        />
      );
      expect(truncateSpy).toHaveBeenCalledTimes(1);
      titledFull.unmount();

      // Titled compact card: sliced once with plain limits, no wasted full-preview slice
      truncateSpy.mockClear();
      const titledCompact = render(
        <NoteCard
          note={createMockNote({ id: 'titled-compact', title: 'Named', content: html })}
          onClick={vi.fn()}
          onDelete={vi.fn()}
          onTogglePin={vi.fn()}
          isCompact
        />
      );
      expect(truncateSpy).toHaveBeenCalledTimes(1);
      titledCompact.unmount();
    } finally {
      truncateSpy.mockRestore();
    }
  });
});

describe('NoteCard search highlighting', () => {
  it('highlights every free-text match while leaving operators out of the highlight', () => {
    const note = createMockNote({
      id: 'search-result',
      title: 'Alpha alpha',
      content: '<p>Beta beta and alpha.</p>',
    });
    const { container } = render(
      <NoteCard
        note={note}
        onClick={vi.fn()}
        onDelete={vi.fn()}
        onTogglePin={vi.fn()}
        searchQuery="tag:journal alpha beta"
      />
    );

    expect([...container.querySelectorAll('mark')].map((mark) => mark.textContent))
      .toEqual(['Alpha', 'alpha', 'Beta', 'beta', 'alpha']);
    expect(container.querySelector('mark')?.closest('.note-card')).not.toHaveTextContent(
      'tag:journal'
    );
  });

  it('highlights the indexed word and builds a snippet for a fuzzy content match', () => {
    const note = createMockNote({
      id: 'fuzzy-result',
      title: 'Autumn plans',
      content: '<p>A long introduction before the orchard harvest begins.</p>',
    });
    const { container } = render(
      <NoteCard
        note={note}
        onClick={vi.fn()}
        onDelete={vi.fn()}
        onTogglePin={vi.fn()}
        searchQuery="harvst"
        searchMatchTerms={['harvest']}
      />
    );

    expect(container.querySelector('mark')).toHaveTextContent('harvest');
    expect(container.querySelector('.search-snippet')).toHaveTextContent('orchard harvest');
  });
});

describe('NoteCard sanitization per render mode (C2)', () => {
  it('does not run htmlToPlainText on a full card outside search, and still sanitises HTML', () => {
    const plainSpy = vi.spyOn(sanitize, 'htmlToPlainText');
    const htmlSpy = vi.spyOn(sanitize, 'sanitizeHtml');
    const note = createMockNote({
      id: 'c2-full',
      title: 'Safe title',
      content: '<p>Visible <strong>text</strong></p><script>window.__xss=1</script><img src="x" onerror="alert(1)" />',
    });

    const { container } = render(
      <NoteCard note={note} onClick={vi.fn()} onDelete={vi.fn()} onTogglePin={vi.fn()} />
    );

    expect(plainSpy).not.toHaveBeenCalled();
    expect(htmlSpy).toHaveBeenCalledTimes(1);
    const preview = container.querySelector('.note-card-preview');
    expect(preview).toHaveTextContent('Visible text');
    expect(preview?.querySelector('script')).toBeNull();
    expect(preview?.querySelector('img')).toBeNull();
  });

  it('does not run sanitizeHtml on a compact card outside search', () => {
    const plainSpy = vi.spyOn(sanitize, 'htmlToPlainText');
    const htmlSpy = vi.spyOn(sanitize, 'sanitizeHtml');
    const note = createMockNote({
      id: 'c2-compact',
      content: '<p>Compact <em>preview</em> text</p>',
    });

    render(
      <NoteCard note={note} onClick={vi.fn()} onDelete={vi.fn()} onTogglePin={vi.fn()} isCompact />
    );

    expect(htmlSpy).not.toHaveBeenCalled();
    expect(plainSpy).toHaveBeenCalledTimes(1);
    expect(screen.getByText('Compact preview text')).toBeInTheDocument();
  });

  it('does not run sanitizeHtml when a search card renders a content snippet', () => {
    const htmlSpy = vi.spyOn(sanitize, 'sanitizeHtml');
    const note = createMockNote({
      id: 'c2-search',
      title: 'Notes',
      content: '<p>Found the <strong>lantern</strong> in the shed.</p>',
    });

    const { container } = render(
      <NoteCard
        note={note}
        onClick={vi.fn()}
        onDelete={vi.fn()}
        onTogglePin={vi.fn()}
        searchQuery="lantern"
      />
    );

    expect(htmlSpy).not.toHaveBeenCalled();
    expect(container.querySelector('.search-snippet mark')).toHaveTextContent('lantern');
  });

  it('falls back to sanitized HTML when search matches only the title on a full card', () => {
    const htmlSpy = vi.spyOn(sanitize, 'sanitizeHtml');
    const note = createMockNote({
      id: 'c2-title-only',
      title: 'Lantern notes',
      content: '<p>Body without that word.</p>',
    });

    const { container } = render(
      <NoteCard
        note={note}
        onClick={vi.fn()}
        onDelete={vi.fn()}
        onTogglePin={vi.fn()}
        searchQuery="lantern"
      />
    );

    expect(htmlSpy).toHaveBeenCalledTimes(1);
    expect(container.querySelector('.note-card-preview')).toHaveTextContent('Body without that word.');
  });
});

describe('NoteCard compact preview (F2)', () => {
  function compactText(content: string): string {
    const note = createMockNote({ id: 'f2', content });
    const { container, unmount } = render(
      <NoteCard note={note} onClick={vi.fn()} onDelete={vi.fn()} onTogglePin={vi.fn()} isCompact />
    );
    const text = container.querySelector('p.truncate')?.textContent ?? '';
    unmount();
    return text;
  }

  // What main showed: the first 80 characters of the whole note's plain text.
  function mainCompactText(content: string): string {
    const plain = sanitize.htmlToPlainText(content);
    return plain.slice(0, 80) + (plain.length > 80 ? '...' : '');
  }

  it('shows every line of a note made of 14 short lines, as main does', () => {
    const content = Array.from({ length: 14 }, (_, i) => `<p>item${i}</p>`).join('');
    const text = compactText(content);
    expect(text).toBe(mainCompactText(content));
    expect(text).toContain('item13');
    expect(text.endsWith('...')).toBe(false);
  });

  it('does not add an ellipsis to a short note that was not cut', () => {
    const content = '<p>Milk</p><p>Eggs</p><p>Bread</p>';
    expect(compactText(content)).toBe('MilkEggsBread');
  });

  it('adds an ellipsis when a note of many short lines is cut', () => {
    const content = Array.from({ length: 60 }, (_, i) => `<p>line ${i}</p>`).join('');
    const text = compactText(content);
    expect(text).toBe(mainCompactText(content));
    expect(text.endsWith('...')).toBe(true);
  });

  it('adds an ellipsis when one long paragraph is cut', () => {
    const content = `<p>${'word '.repeat(400)}</p>`;
    const text = compactText(content);
    expect(text).toBe(mainCompactText(content));
    expect(text.endsWith('...')).toBe(true);
  });

  it('matches main for a long task list', () => {
    const content =
      '<ul data-type="taskList">' +
      Array.from(
        { length: 30 },
        (_, i) => `<li data-checked="false" data-type="taskItem"><label><input type="checkbox"><span></span></label><div><p>t${i}</p></div></li>`
      ).join('') +
      '</ul>';
    expect(compactText(content)).toBe(mainCompactText(content));
  });
});

describe('NoteCard preview block truncation (C3)', () => {
  it('does not truncate short notes and preserves their full visible text', () => {
    const htmlSpy = vi.spyOn(sanitize, 'sanitizeHtml');
    const content = '<p>First line with <strong>bold</strong>.</p><p>Second line.</p>';
    const note = createMockNote({ id: 'c3-short', content });

    const { container } = render(
      <NoteCard note={note} onClick={vi.fn()} onDelete={vi.fn()} onTogglePin={vi.fn()} />
    );

    expect(htmlSpy).toHaveBeenCalledWith(content);
    expect(container.querySelector('.note-card-preview')).toHaveTextContent('First line with bold.Second line.');
  });

  it('truncates a long multi-block note on block boundaries before sanitising', () => {
    const htmlSpy = vi.spyOn(sanitize, 'sanitizeHtml');
    const blocks = Array.from({ length: 40 }, (_, i) => `<p>Paragraph ${i + 1}: steady writing across the page.</p>`);
    const content = blocks.join('');
    const note = createMockNote({ id: 'c3-long', content });

    const { container } = render(
      <NoteCard note={note} onClick={vi.fn()} onDelete={vi.fn()} onTogglePin={vi.fn()} />
    );

    expect(htmlSpy).toHaveBeenCalledTimes(1);
    const passedToSanitize = htmlSpy.mock.calls[0][0];
    expect(passedToSanitize.length).toBeLessThan(content.length / 2);
    expect(passedToSanitize.endsWith('</p>')).toBe(true);
    expect(passedToSanitize).not.toContain('Paragraph 40');
    expect(container.querySelector('.note-card-preview')).toHaveTextContent('Paragraph 1');
    expect(container.querySelector('.note-card-preview')).not.toHaveTextContent('Paragraph 40');
  });

  it('closes open list tags when truncating a long task list before sanitising', () => {
    const htmlSpy = vi.spyOn(sanitize, 'sanitizeHtml');
    const items = Array.from(
      { length: 25 },
      (_, i) =>
        `<li data-checked="${i % 2 === 0 ? 'true' : 'false'}" data-type="taskItem"><label><input type="checkbox" ${i % 2 === 0 ? 'checked="checked"' : ''}><span></span></label><div><p>Task item ${i + 1}</p></div></li>`
    ).join('');
    const content = `<ul data-type="taskList">${items}</ul>`;
    const note = createMockNote({ id: 'c3-tasks', content });

    const { container } = render(
      <NoteCard note={note} onClick={vi.fn()} onDelete={vi.fn()} onTogglePin={vi.fn()} />
    );

    const passedToSanitize = htmlSpy.mock.calls[0][0];
    expect(passedToSanitize.endsWith('</ul>')).toBe(true);
    expect(passedToSanitize).not.toContain('Task item 25');
    expect(container.querySelectorAll('.note-card-preview li').length).toBe(8);
  });

  it('bounds a single giant paragraph and still sanitises dangerous markup', () => {
    const htmlSpy = vi.spyOn(sanitize, 'sanitizeHtml');
    const words = Array.from({ length: 600 }, (_, i) => `word${i}`).join(' ');
    const content = `<p><script>alert(1)</script>${words}</p>`;
    const note = createMockNote({ id: 'c3-giant', content });

    const { container } = render(
      <NoteCard note={note} onClick={vi.fn()} onDelete={vi.fn()} onTogglePin={vi.fn()} />
    );

    const passedToSanitize = htmlSpy.mock.calls[0][0];
    expect(passedToSanitize.length).toBeLessThan(content.length / 2);
    expect(passedToSanitize.endsWith('</p>')).toBe(true);
    expect(container.querySelector('.note-card-preview script')).toBeNull();
    expect(container.querySelector('.note-card-preview')).toHaveTextContent('word0');
  });

  it('does not truncate before search snippet matching so deep matches still highlight', () => {
    const filler = Array.from({ length: 30 }, (_, i) => `<p>Filler paragraph ${i + 1} with ordinary words.</p>`).join('');
    const note = createMockNote({
      id: 'c3-deep-search',
      title: 'Long note',
      content: `${filler}<p>Hidden needle near the end.</p>`,
    });

    const { container } = render(
      <NoteCard
        note={note}
        onClick={vi.fn()}
        onDelete={vi.fn()}
        onTogglePin={vi.fn()}
        searchQuery="needle"
      />
    );

    expect(container.querySelector('.search-snippet mark')).toHaveTextContent('needle');
  });
});

describe('NoteCard hover shadow via CSS (C13)', () => {
  it('does not write inline boxShadow on mouse enter or leave', () => {
    const { container } = render(
      <NoteCard note={createMockNote({ id: 'c13-full' })} onClick={vi.fn()} onDelete={vi.fn()} onTogglePin={vi.fn()} />
    );
    const card = container.querySelector<HTMLElement>('.note-card')!;

    expect(card.style.boxShadow).toBe('');
    expect(card).not.toHaveClass('note-card-decorative');
    expect(card).not.toHaveClass('note-card-compact');

    fireEvent.mouseEnter(card);
    expect(card.style.boxShadow).toBe('');
    fireEvent.mouseLeave(card);
    expect(card.style.boxShadow).toBe('');
  });

  it('marks decorative cards so hover elevation rules skip them', () => {
    const { container } = render(
      <NoteCard note={createMockNote({ id: 'c13-deco' })} onClick={vi.fn()} onDelete={vi.fn()} onTogglePin={vi.fn()} isDecorative />
    );
    const card = container.querySelector<HTMLElement>('.note-card')!;
    expect(card).toHaveClass('note-card-decorative');
    fireEvent.mouseEnter(card);
    expect(card.style.boxShadow).toBe('');
  });
});

describe('NoteCard title is plain text (roadmap 174)', () => {
  const renderCard = (title: string, search?: { query: string; terms: string[] }) =>
    render(
      <NoteCard
        note={createMockNote({ id: 'title-text', title })}
        onClick={vi.fn()}
        onDelete={vi.fn()}
        onTogglePin={vi.fn()}
        {...(search ? { searchQuery: search.query, searchMatchTerms: search.terms } : {})}
      />
    );

  it('shows < and & exactly as typed, outside search', () => {
    renderCard('a < b & c');
    expect(screen.getByRole('heading', { name: 'a < b & c' })).toBeInTheDocument();
  });

  it('shows < and & exactly as typed, with a search highlight', () => {
    const { container } = renderCard('a < b & c', { query: 'b', terms: ['b'] });
    expect(screen.getByRole('heading', { name: 'a < b & c' })).toBeInTheDocument();
    expect(container.querySelector('h3 mark')).toHaveTextContent('b');
  });

  it('shows markup in a title as text, never as elements, outside search', () => {
    const { container } = renderCard('<img src=x onerror=alert(1)>Note');
    expect(screen.getByRole('heading', { name: '<img src=x onerror=alert(1)>Note' })).toBeInTheDocument();
    expect(container.querySelector('img')).toBeNull();
  });

  it('shows markup in a title as text, never as elements, with a search highlight', () => {
    const { container } = renderCard('<img src=x onerror=alert(1)>Note', { query: 'note', terms: ['note'] });
    expect(container.querySelector('img')).toBeNull();
    expect(container.querySelector('h3')).toHaveTextContent('<img src=x onerror=alert(1)>Note');
  });

  it('shows a title stored with entities before this fix as it was shown before', () => {
    renderCard('a &lt; b &amp; c');
    expect(screen.getByRole('heading', { name: 'a &lt; b &amp; c' })).toBeInTheDocument();
  });

  it('shows & in a compact preview once, not as &amp;', () => {
    const { container } = render(
      <NoteCard
        note={createMockNote({ id: 'amp-preview', content: '<p>R&amp;D &lt;draft&gt;</p>' })}
        onClick={vi.fn()}
        onDelete={vi.fn()}
        onTogglePin={vi.fn()}
        isCompact
      />
    );
    expect(container.querySelector('p.truncate')).toHaveTextContent('R&D <draft>');
  });

  it('keeps encoded markup in content inert in a search snippet', () => {
    const { container } = render(
      <NoteCard
        note={createMockNote({ id: 'snippet-xss', content: '<p>harvest &lt;img src=x onerror=alert(1)&gt;</p>' })}
        onClick={vi.fn()}
        onDelete={vi.fn()}
        onTogglePin={vi.fn()}
        searchQuery="harvest"
        searchMatchTerms={['harvest']}
      />
    );
    expect(container.querySelector('.search-snippet img')).toBeNull();
    expect(container.querySelector('.search-snippet')).toHaveTextContent(/harvest <img src=x/);
  });
});

describe('NoteCard touch icon contrast', () => {
  // On touch the unpinned pin and delete were the tertiary text at 40%: about 1.8:1
  // on the white card. They now show at full strength in the input border colour.
  const TOUCH = [
    '[@media(hover:none)]:!opacity-100',
    '[@media(any-pointer:coarse)]:!opacity-100',
    '[@media(any-pointer:coarse)]:hover:!opacity-100',
    '[@media(hover:none)]:text-[var(--color-input-border)]',
    '[@media(any-pointer:coarse)]:text-[var(--color-input-border)]',
  ];

  function renderNote(overrides: Parameters<typeof createMockNote>[0] = {}, props: { isCompact?: boolean; keepPin?: boolean } = {}) {
    return render(
      <NoteCard note={createMockNote(overrides)} onClick={vi.fn()} onDelete={vi.fn()} onTogglePin={vi.fn()} {...props} />
    );
  }

  function classes(el: HTMLElement) {
    return el.className.split(/\s+/).filter(Boolean);
  }

  it('shows the unpinned pin and delete at full strength in the input border colour on touch', () => {
    renderNote({ pinned: false });
    for (const name of ['Pin note', 'Delete note']) {
      const button = screen.getByRole('button', { name });
      expect(classes(button)).toEqual(expect.arrayContaining(TOUCH));
      expect(button.className).not.toMatch(/\[@media\([^)]*\)\]:opacity-40/);
      expect(button.getAttribute('style') ?? '').not.toContain('color');
    }
  });

  it('keeps desktop hidden until card hover, in the tertiary colour', () => {
    renderNote({ pinned: false });
    for (const name of ['Pin note', 'Delete note']) {
      const c = classes(screen.getByRole('button', { name }));
      expect(c).toEqual(expect.arrayContaining(['opacity-0', 'group-hover:opacity-40', 'hover:!opacity-85', 'text-[var(--color-text-tertiary)]']));
    }
  });

  it('applies the touch rule to delete on compact cards too', () => {
    renderNote({ pinned: false }, { isCompact: true });
    const del = screen.getByRole('button', { name: 'Delete note' });
    expect(classes(del)).toEqual(expect.arrayContaining(['hidden', ...TOUCH]));
    expect(screen.queryByRole('button', { name: 'Pin note' })).not.toBeInTheDocument();
  });

  it('leaves the pinned mark at full strength and out of the touch rule', () => {
    renderNote({ pinned: true });
    const unpin = screen.getByRole('button', { name: 'Unpin note' });
    expect(classes(unpin)).toContain('opacity-100');
    expect(classes(unpin)).not.toContain('opacity-0');
    for (const cls of TOUCH) expect(classes(unpin)).not.toContain(cls);
  });

  it('keeps the pin on a compact card in the Pinned chapter at full strength', () => {
    renderNote({ pinned: true }, { isCompact: true, keepPin: true });
    const unpin = screen.getByRole('button', { name: 'Unpin note' });
    expect(classes(unpin)).toContain('opacity-100');
    for (const cls of TOUCH) expect(classes(unpin)).not.toContain(cls);
  });
});

describe('NoteCard pinned mark', () => {
  function pinnedMarks(container: HTMLElement) {
    return Array.from(container.querySelectorAll('svg.pinned-mark'));
  }

  it('is a bare marigold bookmark, 13 by 17, with no disc', () => {
    const { container } = render(
      <NoteCard note={createMockNote({ pinned: true })} onClick={vi.fn()} onDelete={vi.fn()} onTogglePin={vi.fn()} />
    );
    const [mark] = pinnedMarks(container);
    expect(mark).toBeDefined();
    expect(mark.getAttribute('width')).toBe('13');
    expect(mark.getAttribute('height')).toBe('17');
    expect(mark.getAttribute('aria-hidden')).toBe('true');
    expect(mark.querySelector('circle')).toBeNull();
    const paths = mark.querySelectorAll('path');
    expect(paths).toHaveLength(1);
    expect(paths[0].getAttribute('fill')).toBe('var(--color-brand-marigold)');
    expect(paths[0].getAttribute('d')).toBe('M0 0H13V17L6.5 12.58L0 17Z');
  });

  it('keeps the pin control name, size and focus ring, and still toggles', async () => {
    const onTogglePin = vi.fn();
    const user = userEvent.setup({ delay: null });
    render(
      <NoteCard note={createMockNote({ id: 'p1', pinned: true })} onClick={vi.fn()} onDelete={vi.fn()} onTogglePin={onTogglePin} />
    );
    const unpin = screen.getByRole('button', { name: 'Unpin note' });
    expect(unpin).toHaveAttribute('title', 'Unpin note');
    expect(unpin.className).toMatch(/(^|\s)size-10(\s|$)/);
    expect(unpin.className).toContain('focus:ring-[var(--color-accent)]');
    await user.click(unpin);
    expect(onTogglePin).toHaveBeenCalledTimes(1);
  });

  it('draws the same mark inline on compact cards and on decorative cards', () => {
    const compact = render(
      <NoteCard note={createMockNote({ pinned: true })} onClick={vi.fn()} onDelete={vi.fn()} onTogglePin={vi.fn()} isCompact />
    );
    expect(pinnedMarks(compact.container)).toHaveLength(1);
    expect(pinnedMarks(compact.container)[0].querySelector('circle')).toBeNull();
    compact.unmount();

    const decorative = render(
      <NoteCard note={createMockNote({ pinned: true })} onClick={vi.fn()} onDelete={vi.fn()} onTogglePin={vi.fn()} isDecorative />
    );
    expect(pinnedMarks(decorative.container)).toHaveLength(1);
    expect(screen.queryByRole('button', { name: 'Unpin note' })).not.toBeInTheDocument();
  });

  it('is not drawn on an unpinned note', () => {
    const { container } = render(
      <NoteCard note={createMockNote({ pinned: false })} onClick={vi.fn()} onDelete={vi.fn()} onTogglePin={vi.fn()} />
    );
    expect(pinnedMarks(container)).toHaveLength(0);
  });
});
