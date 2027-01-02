import { existsSync, readdirSync, readFileSync, statSync } from 'node:fs';
import { join, resolve } from 'node:path';
import { describe, expect, it } from 'vitest';

// Fonts: a serif for the writer's words (Piazzolla, DECISIONS.md, 2026-12-19), a sans
// for the interface (Commissioner, type plan step 3), Courier Prime for code, and
// Literata's latin as a chosen writing font. Most cases here check where a face must
// not be: Literata on latin text, a removed family anywhere, faked caps.

const root = resolve(__dirname, '..');
const read = (path: string) => readFileSync(resolve(root, path), 'utf8');
const fontsCss = read('src/fonts.css');

type Face = { family: string; style: string; weight: string; file: string; ranges: [number, number][] };

function parseRanges(value: string): [number, number][] {
  return value.split(',').map((part) => {
    const [lo, hi] = part.trim().replace(/^U\+/i, '').split('-');
    return [parseInt(lo, 16), parseInt(hi ?? lo, 16)];
  });
}

const faces: Face[] = [...fontsCss.matchAll(/@font-face\s*\{([^}]*)\}/g)].map(([, body]) => {
  const prop = (name: string) => body.match(new RegExp(`${name}:\\s*([^;]+);`))?.[1].trim() ?? '';
  return {
    family: prop('font-family').replace(/['"]/g, ''),
    style: prop('font-style'),
    weight: prop('font-weight'),
    file: body.match(/url\('\.\/assets\/fonts\/([^']+)'\)/)?.[1] ?? '',
    ranges: parseRanges(prop('unicode-range')),
  };
});

const facesOf = (family: string) => faces.filter((face) => face.family === family);
const covers = (weight: string, lo: number, hi: number) => {
  const [min, max = min] = weight.split(/\s+/).map(Number);
  return min <= lo && max >= hi;
};
const overlaps = (ranges: [number, number][], lo: number, hi: number) =>
  ranges.some(([a, b]) => a <= hi && b >= lo);

/** Every file under a directory, skipping build output and dependencies. */
function walk(dir: string): string[] {
  return readdirSync(dir).flatMap((name) => {
    const path = join(dir, name);
    if (statSync(path).isDirectory()) return walk(path);
    return [path];
  });
}

describe('self-hosted fonts', () => {
  it('declares only the four families', () => {
    expect(new Set(faces.map((face) => face.family))).toEqual(
      new Set(['Piazzolla', 'Commissioner', 'Literata Latin', 'Courier Prime'])
    );
  });

  const SANS_SUBSETS = ['cyrillic', 'cyrillic-ext', 'greek', 'latin', 'latin-ext', 'vietnamese'];

  it('gives Commissioner a real roman for 400 to 700 in its six subsets, and no italic', () => {
    const set = facesOf('Commissioner');
    expect(set.map((face) => face.file).sort()).toEqual(
      SANS_SUBSETS.map((subset) => `commissioner-roman-${subset}.woff2`).sort()
    );
    for (const face of set) {
      expect(face.style, face.file).toBe('normal');
      expect(covers(face.weight, 400, 700), face.file).toBe(true);
    }
    expect(set[set.length - 1].file).toBe('commissioner-roman-latin.woff2');
    // Each Commissioner subset claims the same characters as Piazzolla's.
    for (const face of set) {
      const serif = faces.find((f) => f.file === face.file.replace('commissioner', 'piazzolla'))!;
      expect(face.ranges, face.file).toEqual(serif.ranges);
    }
  });

  it('ships no display cut: big titles use the text family at the title weight', () => {
    const indexCss = read('src/index.css');
    expect(indexCss).toMatch(/--font-title: var\(--font-serif\);/);
    expect(indexCss).toMatch(/--title-weight: 550;/);
    expect(readdirSync(resolve(root, 'src/assets/fonts')).filter((file) => /display/.test(file))).toEqual([]);
    // 550 is real only in a variable face that covers it.
    for (const face of facesOf('Piazzolla')) expect(covers(face.weight, 550, 550), face.file).toBe(true);
    const users = walk(resolve(root, 'src'))
      .filter((file) => /\.(css|tsx?)$/.test(file) && file !== __filename)
      .filter((file) => /var\(--font-title\)/.test(readFileSync(file, 'utf8')))
      .map((file) => file.replace(/\\/g, '/').replace(/^.*\/src\//, 'src/'))
      .sort();
    expect(users).toEqual(['src/components/Editor.tsx', 'src/components/LandingPage.tsx']);
    expect(read('src/components/Editor.tsx')).toMatch(
      /aria-label="Note title"[\s\S]{0,200}className="editor-title [\s\S]{0,200}fontFamily: 'var\(--font-title\)',\s*fontWeight: 'var\(--title-weight\)'/
    );
    expect(read('src/components/Editor.tsx')).not.toMatch(/className="editor-title [^"]*font-(medium|semibold|bold)/);
    expect(read('src/components/LandingPage.tsx')).toMatch(
      /\.landing-headline \{\s*font-family: var\(--font-title\);\s*font-weight: var\(--title-weight\);/
    );
  });

  const SUBSETS = ['cyrillic', 'cyrillic-ext', 'greek', 'greek-ext', 'latin', 'latin-ext', 'vietnamese'];

  it('gives Piazzolla a real roman and italic for 400 to 700 in all seven subsets', () => {
    for (const style of ['normal', 'italic']) {
      const set = facesOf('Piazzolla').filter((face) => face.style === style);
      expect(set.map((face) => face.file).sort()).toEqual(
        SUBSETS.map((subset) => `piazzolla-${style === 'normal' ? 'roman' : 'italic'}-${subset}.woff2`).sort()
      );
      // 600 is what <strong> and the buttons ask for. A face that stops short of it
      // is how the old body face rendered a faked bold.
      for (const face of set) expect(covers(face.weight, 400, 700), face.file).toBe(true);
    }
  });

  it('keeps Cyrillic and Greek out of the latin files, so a latin page fetches neither', () => {
    const script = (face: Face) => face.file.match(/-(roman|italic)-(.+)\.woff2$/)![2];
    for (const face of [...facesOf('Piazzolla'), ...facesOf('Commissioner')]) {
      const subset = script(face);
      const greek = overlaps(face.ranges, 0x0370, 0x03ff) || overlaps(face.ranges, 0x1f00, 0x1fff);
      const cyrillic = overlaps(face.ranges, 0x0400, 0x052f);
      expect(greek, face.file).toBe(subset.startsWith('greek'));
      expect(cyrillic, face.file).toBe(subset.startsWith('cyrillic'));
      // And the other way: no Cyrillic or Greek file claims a basic latin letter.
      if (greek || cyrillic) expect(overlaps(face.ranges, 0x0020, 0x024f), face.file).toBe(false);
    }
  });

  it('declares the same ranges for the roman and the italic of a subset', () => {
    for (const subset of SUBSETS) {
      const [roman, italic] = ['roman', 'italic'].map(
        (variant) => faces.find((face) => face.file === `piazzolla-${variant}-${subset}.woff2`)!
      );
      expect(italic.ranges, subset).toEqual(roman.ranges);
    }
  });

  it('declares latin last in each style, so it wins where ranges overlap', () => {
    for (const style of ['normal', 'italic']) {
      const set = facesOf('Piazzolla').filter((face) => face.style === style);
      expect(set[set.length - 1].file).toMatch(/-latin\.woff2$/);
    }
  });

  it('gives Courier Prime a regular, an italic and a bold, and nothing variable', () => {
    const variants = new Set(facesOf('Courier Prime').map((face) => `${face.style} ${face.weight}`));
    expect(variants).toEqual(new Set(['normal 400', 'italic 400', 'normal 700']));
  });

  it('has no Literata fallback family: Piazzolla covers Cyrillic and Greek', () => {
    expect(facesOf('Literata')).toEqual([]);
    expect(readdirSync(resolve(root, 'src/assets/fonts')).filter((file) => /^literata-/.test(file)).sort()).toEqual([
      'literata-italic-latin.woff2',
      'literata-roman-latin.woff2',
    ]);
  });

  it('keeps Literata latin out of every stack but the chosen writing font', () => {
    expect(facesOf('Literata Latin').map((face) => face.file).sort()).toEqual([
      'literata-italic-latin.woff2',
      'literata-roman-latin.woff2',
    ]);
    // Every place the family is named must sit behind the writer's choice.
    const rules = read('src/index.css').split('}').filter((rule) => rule.includes("'Literata Latin'"));
    expect(rules).toHaveLength(1);
    expect(rules[0]).toContain(':root[data-writing-font="literata"]');
  });

  it('references only files that exist, and leaves no file unreferenced', () => {
    const onDisk = readdirSync(resolve(root, 'src/assets/fonts')).sort();
    expect(faces.map((face) => face.file).sort()).toEqual(onDisk);
  });

  it('ships a licence for every family and none for a removed one', () => {
    expect(readdirSync(resolve(root, 'public/licenses/fonts')).sort()).toEqual([
      'commissioner-OFL.txt',
      'courier-prime-OFL.txt',
      'literata-OFL.txt',
      'piazzolla-OFL.txt',
    ]);
    for (const file of readdirSync(resolve(root, 'public/licenses/fonts'))) {
      const text = read(`public/licenses/fonts/${file}`);
      expect(text).toMatch(/^Copyright /);
      expect(text).toMatch(/SIL OPEN FONT LICENSE Version 1\.1/);
    }
  });
});

describe('the font tokens', () => {
  const indexCss = read('src/index.css');
  const token = (name: string) => indexCss.match(new RegExp(`--${name}:\\s*([^;]+);`))?.[1].trim();

  it('sets the writer\'s words and headings in Piazzolla, and only the interface in the sans', () => {
    expect(token('font-serif')).toBe("'Piazzolla', Georgia, serif");
    expect(token('font-sans')).toBe("'Commissioner', system-ui, -apple-system, 'Segoe UI', Roboto, sans-serif");
    expect(token('font-note')).toBe('var(--font-serif)');
    expect(token('font-display')).toBe('var(--font-serif)');
    expect(token('font-title')).toBe('var(--font-serif)');
    expect(token('font-ui')).toBe('var(--font-sans)');
    // The sans is reached only through --font-ui, so a rule names a role, not a face.
    const users = walk(resolve(root, 'src'))
      .filter((file) => /\.(css|tsx?)$/.test(file) && file !== __filename)
      .filter((file) => /--font-sans\b|'Commissioner'/.test(readFileSync(file, 'utf8')))
      .map((file) => file.replace(/\\/g, '/').replace(/^.*\/src\//, 'src/'))
      .sort();
    expect(users).toEqual(['src/fonts.css', 'src/index.css']);
    expect(indexCss.match(/var\(--font-sans\)/g)).toHaveLength(1);
  });

  it('sets the mono token in Courier Prime with the system monospace behind it', () => {
    expect(token('font-mono')).toMatch(/^'Courier Prime', ui-monospace, monospace$/);
  });

  it('sets the recovery key in the mono token, and the toolbar labels out of it', () => {
    const kit = read('src/components/RecoveryKeyKit.tsx');
    expect(kit).toMatch(/data-testid="recovery-key"[\s\S]{0,200}fontFamily: 'var\(--font-mono\)'/);
    expect(read('src/components/RecoveryKeyUnlockForm.tsx')).toContain(`fontFamily: 'var(--font-mono)'`);
    expect(read('src/components/RecoveryKeyKit.css')).toMatch(/recovery-kit-sheet-key \{[^}]*var\(--font-mono\)/);
    // Toolbar labels are interface text. On the landing a mono label also pulled
    // Courier Prime into the first visit.
    expect(read('src/editor/editorCommands.tsx')).not.toMatch(/textLabel\([^)]*font-mono/);
    expect(read('src/components/LandingPage.tsx')).not.toMatch(/\.landing-tb[^{]*\{[^}]*--font-mono/);
  });

  it('keeps the search box and status text out of the mono token', () => {
    // The search box, its help text, and the save and sync status are interface text.
    const header = read('src/components/Header.tsx');
    const search = header.match(/id=\{LIBRARY_SEARCH_INPUT_ID\}[\s\S]*?\/>/)?.[0];
    expect(search).toBeDefined();
    expect(search).toMatch(/fontFamily: 'var\(--font-ui\)'/);
    expect(header).not.toMatch(/font-mono/);
    for (const file of ['src/components/SyncIndicator.tsx', 'src/utils/searchQuery.ts', 'src/components/KeyboardShortcutsModal.tsx']) {
      expect(read(file), file).not.toMatch(/font-mono/);
    }
    const editor = read('src/components/Editor.tsx');
    const status = editor.match(/data-save-status=[\s\S]*?<\/span>/)?.[0];
    expect(status).toBeDefined();
    expect(status).not.toMatch(/font-mono/);
    // Status classes in the stylesheet: none set the mono face.
    for (const [, selector, body] of indexCss.matchAll(/([^{}]*(?:status|sync|search)[^{}]*)\{([^}]*)\}/gi)) {
      expect(body, selector.trim()).not.toMatch(/--font-mono/);
    }
  });

  it('keeps the phone title out of the iOS zoom rule, and every input in it', () => {
    const rule = indexCss.match(/Prevent iOS zoom[\s\S]*?\{([\s\S]*?)\{\s*font-size:\s*16px !important;/)?.[1];
    expect(rule).toBeDefined();
    // The title is a textarea. 16px !important beat its 2.25rem inline size, so on a
    // phone the title was the same size as the note text.
    expect(rule).toMatch(/textarea:not\(\.editor-title, \.landing-note\)/);
    expect(rule).not.toMatch(/(^|,)\s*textarea\s*,/);
    for (const type of ['text', 'email', 'password', 'search']) {
      expect(rule).toContain(`input[type="${type}"]`);
    }
    expect(read('src/components/Editor.tsx')).toMatch(/aria-label="Note title"[\s\S]{0,200}className="editor-title /);
  });
});

describe('removed faces stay removed', () => {
  const gone = /Cormorant|Source Sans|JetBrains|Newsreader/i;
  // Old release notes name the faces that shipped then. They are history, not use.
  const history = resolve(root, 'src/data/changelog.ts');

  it('names no removed family in src/, index.html or public/', () => {
    const files = [...walk(resolve(root, 'src')), ...walk(resolve(root, 'public')), resolve(root, 'index.html')]
      .filter((file) => file !== history && file !== __filename)
      .filter((file) => !/\.(woff2|png|webp|jpg|ico)$/.test(file));
    const hits = files.filter((file) => gone.test(readFileSync(file, 'utf8')));
    expect(hits).toEqual([]);
  });

  it('never fakes small capitals: the Piazzolla files ship none', () => {
    const files = walk(resolve(root, 'src')).filter((file) => /\.(css|tsx?|html)$/.test(file) && file !== __filename);
    const hits = files.filter((file) =>
      /font-variant-caps|font-variant:\s*small-caps|fontVariantCaps|\bsmall-caps\b/.test(readFileSync(file, 'utf8'))
    );
    expect(hits).toEqual([]);
  });
});

describe('the landing shell', () => {
  const html = read('index.html');
  const style = html.match(/<style>([\s\S]*?)<\/style>/)?.[1] ?? '';

  it('preloads and declares the two latin faces the first screen uses, exactly as fonts.css does', () => {
    // Piazzolla for the words; Commissioner for the labels and "Try writing".
    const expected = ['piazzolla-roman-latin.woff2', 'commissioner-roman-latin.woff2'];
    const preloads = [...html.matchAll(/<link rel="preload" href="\/src\/assets\/fonts\/([^"]+)"/g)].map((m) => m[1]);
    expect(preloads).toEqual(expected);

    const shellFaces = [...style.matchAll(/@font-face \{([^}]*)\}/g)].map(([, body]) => body);
    expect(shellFaces).toHaveLength(expected.length);
    for (const file of expected) {
      const face = faces.find((f) => f.file === file)!;
      const body = shellFaces.find((b) => b.includes(`/src/assets/fonts/${file}`));
      expect(body, file).toBeDefined();
      expect(body).toContain(`font-family: '${face.family}';`);
      expect(body).toContain(`font-style: ${face.style};`);
      expect(body).toContain(`font-weight: ${face.weight};`);
      expect(parseRanges(body!.match(/unicode-range: ([^;]+);/)![1])).toEqual(face.ranges);
    }
  });

  it('sets the shell headline as the page does: same stack, weight and letter-spacing', () => {
    const indexCss = read('src/index.css');
    const serif = indexCss.match(/--font-serif:\s*([^;]+);/)![1];
    const weight = indexCss.match(/--title-weight:\s*([^;]+);/)![1];
    const spacing = read('src/components/LandingPage.tsx').match(/\.landing-headline \{[^}]*letter-spacing: ([^;]+);/)![1];
    const h1 = style.match(/\.boot-hero h1 \{([^}]*)\}/)![1];
    expect(h1).toContain(`font-family: ${serif};`);
    expect(h1).toContain(`font-weight: ${weight};`);
    expect(h1).toContain(`letter-spacing: ${spacing};`);
    // The shell's own text uses the same stack as the landing's paragraphs.
    expect(style).toMatch(new RegExp(`\\.boot-landing \\{[^}]*font-family: ${serif.replace(/'/g, "'")};`));
  });

  it('sets the shell\'s labels and buttons in the sans, as the page does, and its paragraphs in the serif', () => {
    const sans = read('src/index.css').match(/--font-sans:\s*([^;]+);/)![1];
    expect(style).toContain(`.boot-label, .boot-cta, .boot-signup { font-family: ${sans}; }`);
    // Nothing else in the shell names the sans: .boot-micro and .boot-sub stay serif.
    const rules = style.replace(/\/\*[\s\S]*?\*\//g, '').replace(/@font-face \{[^}]*\}/g, '');
    expect(rules.match(/Commissioner/g)).toHaveLength(1);
    expect(rules).not.toMatch(/(^|\n)\s*\.boot-(micro|sub|note)\b[^{]*\{[^}]*font-family/);
  });

  it('names no family that fonts.css does not declare', () => {
    const declared = new Set(faces.map((face) => face.family));
    const fallbacks = new Set(['Georgia', 'serif', 'system-ui', '-apple-system', 'Segoe UI', 'Roboto', 'sans-serif']);
    const named = [...style.replace(/@font-face \{[^}]*\}/g, '').matchAll(/font-family:\s*([^;}]+)/g)]
      .flatMap(([, stack]) => stack.split(',').map((name) => name.trim().replace(/['"]/g, '')));
    expect(named.length).toBeGreaterThan(0);
    for (const name of named) expect(declared.has(name) || fallbacks.has(name), name).toBe(true);
  });
});

describe('font roles (type plan, step 2)', () => {
  const indexCss = read('src/index.css');
  const source = (path: string) => read(path);
  /** The declaration block of the first rule whose selector list matches exactly. */
  const rule = (selector: string) => {
    const escaped = selector.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
    const at = indexCss.search(new RegExp('(^|\\n)' + escaped + '\\s*\\{'));
    expect(at, selector).toBeGreaterThanOrEqual(0);
    return indexCss.slice(at, indexCss.indexOf('}', at));
  };

  it('has no --font-body anywhere: every use names its role', () => {
    // Retired in step 2. An alias would hide uses nobody decided.
    const files = [...walk(resolve(root, 'src')), ...walk(resolve(root, 'public')), resolve(root, 'index.html')]
      .filter((file) => file !== __filename)
      .filter((file) => !/\.(woff2|png|webp|jpg|ico)$/.test(file));
    const hits = files.filter((file) => /font-body/.test(readFileSync(file, 'utf8')));
    expect(hits).toEqual([]);
  });

  it('defaults the page to the interface role, so a new component is interface text unless it says otherwise', () => {
    expect(rule('body')).toMatch(/font-family: var\(--font-ui\);/);
  });

  it("sets the writer's words in the note role", () => {
    expect(rule('.rich-text-editor .ProseMirror,\n.rich-text-editor .animated-placeholder')).toMatch(/font-family: var\(--font-note\);/);
    expect(rule('.note-card-preview')).toMatch(/font-family: var\(--font-note\);/);
    expect(rule('.landing-note')).toMatch(/font-family: var\(--font-note\);/);
    // Landing paragraphs are note text (owner, 2026-12-20); its buttons and links are not.
    expect(rule('.landing-main, .landing-ground > *')).toMatch(/font-family: var\(--font-note\);/);
    expect(rule('.landing-ground .landing-footer')).toMatch(/font-family: var\(--font-ui\);/);
    expect(rule('.landing-half-label, .landing-library-bar, .landing-phone-back, .landing-phone-tag')).toMatch(/font-family: var\(--font-ui\);/);
    expect(rule('.landing-phone-bar')).toMatch(/font-family: var\(--font-ui\);/);
    expect(rule('.landing-text-action')).toMatch(/font: 500 1\.0625rem\/1\.5 var\(--font-ui\);/);
    expect(source('src/components/LandingPage.tsx')).toMatch(/\.landing-cta \{\s*font-family: var\(--font-ui\);/);
    expect(source('src/components/SharedNoteView.tsx')).toMatch(
      /className="ProseMirror shared-note-content"\s*style=\{\{\s*fontFamily: 'var\(--font-note\)'/
    );
    // Card and row excerpts, ordinary and search snippets.
    expect(source('src/components/NoteCard.tsx').match(/var\(--font-note\)/g)).toHaveLength(3);
    expect(source('src/components/NoteRow.tsx').match(/var\(--font-note\)/g)).toHaveLength(2);
    // Both conflict previews.
    const conflict = source('src/components/ConflictModal.tsx');
    expect(conflict.match(/fontFamily: 'var\(--font-note\)',\s*color: 'var\(--color-text-secondary\)',\s*\}\}\s*>\s*\{(getPlainTextPreview\(localNote\.content\)|serverPreview)\}/g)).toHaveLength(2);
  });

  it('keeps the note role off controls, dates, tags and status words', () => {
    const editor = source('src/components/Editor.tsx');
    expect(editor).not.toMatch(/var\(--font-note\)/);
    expect(editor.match(/data-save-status=[\s\S]*?<\/span>/)![0]).toMatch(/var\(--font-ui\)/);
    expect(rule('.editor-command-button')).toMatch(/font-family: var\(--font-ui\);/);
    for (const file of ['TagBadge', 'TagSelector', 'TagFilterBar', 'TagFilterPills', 'SyncIndicator', 'Header', 'HeaderShell', 'SettingsModal', 'EditorSettings', 'KeyboardShortcutsModal', 'SlashCommandList']) {
      expect(source(`src/components/${file}.tsx`), file).not.toMatch(/var\(--font-note\)/);
    }
    // A card's date stays interface text while its excerpt is note text.
    expect(source('src/components/NoteCard.tsx')).toMatch(/dateTime=\{note\.updatedAt\.toISOString\(\)\}\s*style=\{\{\s*fontFamily: 'var\(--font-ui\)'/);
    expect(source('src/components/NoteRow.tsx')).toMatch(/dateTime=\{note\.updatedAt\.toISOString\(\)\}\s*style=\{\{ fontFamily: 'var\(--font-ui\)'/);
  });

  it('sets the empty-note placeholder exactly like the note text, so the first letter does not jump', () => {
    const css = indexCss.replace(/\/\*[\s\S]*?\*\//g, '');
    const shared = [...css.matchAll(/([^{}]*)\{([^}]*)\}/g)].find(([, selector]) =>
      /^\s*\.rich-text-editor \.ProseMirror,\s*\.rich-text-editor \.animated-placeholder\s*$/.test(selector));
    expect(shared, 'one rule for both').toBeDefined();
    for (const property of ['font-family', 'font-size', 'font-weight', 'line-height']) {
      expect(shared![2], property).toMatch(new RegExp(`(^|[;\\s])${property}:`));
    }
    // Nothing of its own that would set it apart again.
    const rte = source('src/components/RichTextEditor.tsx');
    const overlay = rte.slice(rte.indexOf('className="animated-placeholder"'), rte.indexOf('{PLACEHOLDER_MESSAGES[placeholderIndex]}'));
    expect(overlay).not.toMatch(/font(Family|Size|Weight|Style)|lineHeight/);
    // Each writing font reaches it too.
    for (const font of ['literata', 'mono']) {
      expect(css).toContain(`:root[data-writing-font="${font}"] .editor-writing-area .rich-text-editor .animated-placeholder`);
    }
  });

  it('lets the writing font override the note body only, falling back to the note role', () => {
    const css = indexCss.replace(/\/\*[\s\S]*?\*\//g, '');
    const rules = [...css.matchAll(/([^{}]*data-writing-font[^{}]*)\{([^}]*)\}/g)];
    expect(rules.length).toBeGreaterThan(0);
    for (const [, selector, body] of rules) {
      for (const part of selector.split(/,\s*\n/).map((p) => p.trim()).filter(Boolean)) {
        expect(part, part).toMatch(/^:root\[data-writing-font="(literata|mono)"\] \.editor-writing-area \.rich-text-editor \.(ProseMirror|animated-placeholder)\b/);
      }
      expect(body).not.toMatch(/--font-ui/);
    }
    expect(indexCss).toContain("font-family: 'Literata Latin', var(--font-note);");
  });
});

describe('the font build script', () => {
  it('exists, so the trimmed files can be rebuilt', () => {
    expect(existsSync(resolve(root, 'scripts/build-fonts.py'))).toBe(true);
  });
});
