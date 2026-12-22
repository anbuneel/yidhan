import { readFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { describe, it, expect } from 'vitest';
import {
  DEFAULT_DOCUMENT_TITLE,
  isPublicPageRoute,
  isSameRoute,
  isScrollRestoringRoute,
  normalizePath,
  parseRoute,
  routeToDocumentTitle,
  routeToPath,
  routeToViewMode,
  type Route,
} from './routes';

describe('normalizePath', () => {
  it('collapses trailing slashes', () => {
    expect(normalizePath('/faded/')).toBe('/faded');
    expect(normalizePath('/faded///')).toBe('/faded');
  });

  it('keeps the root as a single slash', () => {
    expect(normalizePath('/')).toBe('/');
    expect(normalizePath('//')).toBe('/');
    expect(normalizePath('')).toBe('/');
  });
});

describe('parseRoute', () => {
  it('reads the library at the root', () => {
    expect(parseRoute('/')).toEqual({ name: 'library' });
  });

  it('reads a note address', () => {
    expect(parseRoute('/n/9f8b2c1a-0000-4000-8000-abcdefabcdef')).toEqual({
      name: 'note',
      noteId: '9f8b2c1a-0000-4000-8000-abcdefabcdef',
    });
  });

  it('accepts the non-UUID ids the demo starters use', () => {
    expect(parseRoute('/n/starter-welcome')).toEqual({ name: 'note', noteId: 'starter-welcome' });
  });

  it('reads faded and demo', () => {
    expect(parseRoute('/faded')).toEqual({ name: 'faded' });
    expect(parseRoute('/demo')).toEqual({ name: 'demo' });
  });

  it('reads the new-note address before the note-id match (item 44)', () => {
    expect(parseRoute('/n/new')).toEqual({ name: 'newNote' });
    expect(parseRoute('/n/new/')).toEqual({ name: 'newNote' });
    expect(routeToPath({ name: 'newNote' })).toBe('/n/new');
    expect(routeToViewMode({ name: 'newNote' })).toBe('library');
    expect(isSameRoute({ name: 'newNote' }, { name: 'note', noteId: 'new' })).toBe(false);
    // Neighbours keep their meaning.
    expect(parseRoute('/n/new/more')).toEqual({ name: 'notFound', path: '/n/new/more' });
    expect(parseRoute('/n/newer')).toEqual({ name: 'note', noteId: 'newer' });
    expect(parseRoute('/demo/new')).toEqual({ name: 'demo', newNote: true });
  });

  it('reads the demo arrival address', () => {
    expect(parseRoute('/demo/new')).toEqual({ name: 'demo', newNote: true });
  });

  it('reads a demo sample note address', () => {
    expect(parseRoute('/demo/n/starter-used-books')).toEqual({
      name: 'demo',
      noteId: 'starter-used-books',
    });
  });

  it('does not mistake another demo path for an arrival address', () => {
    expect(parseRoute('/demo/anything')).toEqual({ name: 'notFound', path: '/demo/anything' });
    expect(parseRoute('/demo/n/')).toEqual({ name: 'notFound', path: '/demo/n' });
    expect(parseRoute('/demo/n/a/b')).toEqual({ name: 'notFound', path: '/demo/n/a/b' });
    expect(parseRoute('/demo/n/../../etc/passwd')).toEqual({
      name: 'notFound',
      path: '/demo/n/../../etc/passwd',
    });
  });

  it('reads every public page', () => {
    for (const page of ['changelog', 'roadmap', 'compare', 'privacy', 'terms', 'support', 'security'] as const) {
      expect(parseRoute(`/${page}`)).toEqual({ name: page });
    }
  });

  /**
   * `entryScreens` used to keep its own list of public page names, so `/security` parsed
   * as a route and then rendered the landing page — a duplicate that could only ever
   * drift. Every page the table parses must answer to this predicate, which is what the
   * renderer now asks.
   */
  it('agrees with itself about which routes are public pages', () => {
    for (const page of ['changelog', 'roadmap', 'compare', 'privacy', 'terms', 'support', 'security'] as const) {
      expect(isPublicPageRoute(parseRoute(`/${page}`))).toBe(true);
    }
    for (const route of [
      parseRoute('/'),
      parseRoute('/faded'),
      parseRoute('/demo'),
      parseRoute('/n/abc'),
      parseRoute('/nope'),
    ]) {
      expect(isPublicPageRoute(route)).toBe(false);
    }
  });

  it('reads a share route with and without a slug', () => {
    const token = 'abcdefghijklmnopqrstuv';
    expect(parseRoute(`/s/${token}`)).toEqual({ name: 'share', token });
    expect(parseRoute(`/s/${token}/my-letter`)).toEqual({ name: 'share', token });
  });

  it('rejects a share token of the wrong width', () => {
    expect(parseRoute('/s/tooshort')).toEqual({ name: 'notFound', path: '/s/tooshort' });
  });

  it('gates the playground behind the dev flag', () => {
    expect(parseRoute('/playground')).toEqual({ name: 'notFound', path: '/playground' });
    expect(parseRoute('/playground', { allowPlayground: true })).toEqual({ name: 'playground' });
  });

  it('treats a malformed note path as not found, not as a note', () => {
    expect(parseRoute('/n/')).toEqual({ name: 'notFound', path: '/n' });
    expect(parseRoute('/n/a/b')).toEqual({ name: 'notFound', path: '/n/a/b' });
    expect(parseRoute('/n/../../etc/passwd')).toEqual({
      name: 'notFound',
      path: '/n/../../etc/passwd',
    });
  });

  it('keeps the offending path on a 404 so the address bar still shows it', () => {
    expect(parseRoute('/nope')).toEqual({ name: 'notFound', path: '/nope' });
  });

  it('ignores a trailing slash everywhere', () => {
    expect(parseRoute('/n/abc/')).toEqual({ name: 'note', noteId: 'abc' });
    expect(parseRoute('/privacy/')).toEqual({ name: 'privacy' });
  });
});

describe('routeToPath', () => {
  const cases: Array<[Route, string]> = [
    [{ name: 'library' }, '/'],
    [{ name: 'note', noteId: 'abc' }, '/n/abc'],
    [{ name: 'faded' }, '/faded'],
    [{ name: 'demo' }, '/demo'],
    [{ name: 'demo', newNote: true }, '/demo/new'],
    [{ name: 'demo', noteId: 'starter-used-books' }, '/demo/n/starter-used-books'],
    [{ name: 'changelog' }, '/changelog'],
    [{ name: 'support' }, '/support'],
    [{ name: 'security' }, '/security'],
    [{ name: 'playground' }, '/playground'],
    [{ name: 'share', token: 'abcdefghijklmnopqrstuv' }, '/s/abcdefghijklmnopqrstuv'],
    [{ name: 'notFound', path: '/nope' }, '/nope'],
  ];

  it.each(cases)('serializes %j', (route, path) => {
    expect(routeToPath(route)).toBe(path);
  });

  it('round-trips every addressable route', () => {
    for (const [route] of cases) {
      if (route.name === 'notFound') continue;
      expect(parseRoute(routeToPath(route), { allowPlayground: true })).toEqual(route);
    }
  });
});

describe('routeToDocumentTitle', () => {
  it.each([
    ['/security', 'Security · Yidhan'],
    ['/privacy', 'Privacy · Yidhan'],
    ['/terms', 'Terms · Yidhan'],
    ['/support', 'Support · Yidhan'],
    ['/changelog', 'Changelog · Yidhan'],
    ['/roadmap', 'Roadmap · Yidhan'],
    ['/compare', 'Compare apps · Yidhan'],
    ['/demo', 'Practice space · Yidhan'],
    ['/demo/new', 'Practice space · Yidhan'],
    ['/demo/n/starter-used-books', 'Practice space · Yidhan'],
    ['/nowhere', 'Not found · Yidhan'],
  ])('names the page at %s', (path, title) => {
    expect(routeToDocumentTitle(parseRoute(path))).toBe(title);
  });

  // The title is visible metadata: a note's title must never reach the tab.
  it.each(['/', '/faded', '/n/abc123', '/s/abcdefghijklmnopqrstuv'])(
    'keeps the default title at %s',
    (path) => {
      expect(routeToDocumentTitle(parseRoute(path))).toBe(DEFAULT_DOCUMENT_TITLE);
    }
  );

  it('the default is the title index.html ships with', () => {
    const html = readFileSync(resolve(__dirname, '../../index.html'), 'utf8');
    expect(html).toContain(`<title>${DEFAULT_DOCUMENT_TITLE}</title>`);
  });
});

describe('isSameRoute', () => {
  it('separates two different notes', () => {
    expect(isSameRoute({ name: 'note', noteId: 'a' }, { name: 'note', noteId: 'b' })).toBe(false);
    expect(isSameRoute({ name: 'note', noteId: 'a' }, { name: 'note', noteId: 'a' })).toBe(true);
  });

  it('separates two different 404s', () => {
    expect(isSameRoute({ name: 'notFound', path: '/a' }, { name: 'notFound', path: '/b' })).toBe(
      false
    );
  });

  it('separates the demo from the demo with a note waiting', () => {
    // Replacing one with the other is how the arrival intent is consumed.
    expect(isSameRoute({ name: 'demo' }, { name: 'demo', newNote: true })).toBe(false);
    expect(isSameRoute({ name: 'demo', newNote: true }, { name: 'demo', newNote: true })).toBe(
      true
    );
    expect(isSameRoute({ name: 'demo' }, { name: 'demo', newNote: false })).toBe(true);
    expect(isSameRoute({ name: 'demo' }, { name: 'demo', noteId: 'starter-used-books' })).toBe(
      false
    );
    expect(
      isSameRoute(
        { name: 'demo', noteId: 'starter-used-books' },
        { name: 'demo', noteId: 'starter-revision' }
      )
    ).toBe(false);
    expect(
      isSameRoute(
        { name: 'demo', noteId: 'starter-used-books' },
        { name: 'demo', noteId: 'starter-used-books' }
      )
    ).toBe(true);
  });

  it('treats parameterless routes of the same name as one place', () => {
    expect(isSameRoute({ name: 'library' }, { name: 'library' })).toBe(true);
    expect(isSameRoute({ name: 'library' }, { name: 'faded' })).toBe(false);
  });
});

describe('routeToViewMode', () => {
  it('renders a note address through the editor view', () => {
    expect(routeToViewMode({ name: 'note', noteId: 'abc' })).toBe('editor');
  });

  it('renders the demo and unknown addresses through the library view', () => {
    expect(routeToViewMode({ name: 'demo' })).toBe('library');
    expect(routeToViewMode({ name: 'notFound', path: '/x' })).toBe('library');
    expect(routeToViewMode({ name: 'share', token: 'abcdefghijklmnopqrstuv' })).toBe('library');
  });

  it('passes public pages through by name', () => {
    expect(routeToViewMode({ name: 'privacy' })).toBe('privacy');
    // `/security` arrived with Lane B, after this table was written. A public page that
    // parses but has no view mode renders the library under its own address.
    expect(routeToViewMode({ name: 'security' })).toBe('security');
    expect(routeToViewMode({ name: 'faded' })).toBe('faded');
  });
});

describe('isScrollRestoringRoute', () => {
  it('remembers the two list views and nothing else', () => {
    expect(isScrollRestoringRoute({ name: 'library' })).toBe(true);
    expect(isScrollRestoringRoute({ name: 'faded' })).toBe(true);
    expect(isScrollRestoringRoute({ name: 'note', noteId: 'a' })).toBe(false);
    expect(isScrollRestoringRoute({ name: 'privacy' })).toBe(false);
  });
});
