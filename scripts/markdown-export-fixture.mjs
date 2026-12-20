// The web's Markdown export, for the iOS Markdown export (item 173-2).
//
//   node scripts/markdown-export-fixture.mjs           writes the file
//   node scripts/markdown-export-fixture.mjs --check   fails if the committed file is stale
//
// The file holds what the web's own code writes, so the Swift port (WebMarkdown.swift,
// MarkdownExport.swift) can be checked byte for byte:
//
//   corpus   every stored form in the note HTML corpus (web-note-html.json: `stored`,
//            `storedAfterFirstTransaction`, `storedAfterEdit`), once each, and what
//            htmlToMarkdown returns for it.
//   edges    hand-written HTML for the cases the corpus does not reach: characters that
//            JavaScript and ICU regular expressions read differently, entities, nested
//            and malformed markup. What htmlToMarkdown returns for each.
//   files    whole exports: notes given to downloadMarkdownZip, and the file it hands to
//            the browser, byte for byte, with its name.
//
// The other direction, a Markdown export the Swift code wrote and the web imports, is
// src/utils/swiftMarkdownImport.test.ts, in ci.yml's test run.
//
// Every note and tag here is made up.

import assert from 'node:assert/strict';
import { readFileSync, writeFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { pathToFileURL } from 'node:url';

const OUTPUT_PATH = 'ios/YidhanCore/Tests/Fixtures/web-markdown-export.json';
const CORPUS_PATH = 'ios/YidhanCore/Tests/Fixtures/web-note-html.json';
/** downloadMarkdownZip names the file from the clock: UTC date, local time. TZ=UTC below. */
const NOW = '2026-12-19T09:08:07.000Z';

// ---------------------------------------------------------------------------
// Inputs
// ---------------------------------------------------------------------------

/** [name, html]. Each is a body htmlToMarkdown may meet, stored or not. */
const EDGES = [
  ['empty', ''],
  ['text-only', 'plain made-up text'],
  ['paragraph', '<p>One made-up paragraph.</p>'],
  ['empty-paragraph', '<p></p>'],
  ['two-paragraphs', '<p>One.</p><p>Two.</p>'],
  ['hard-break', '<p>Line one<br>Line two</p>'],
  ['trailing-hard-break', '<p>Ends<br></p>'],
  ['headings', '<h1>One</h1><h2>Two</h2><h3>Three</h3><h4>Four</h4><h5>Five</h5><h6>Six</h6>'],
  ['heading-with-mark', '<h2>A <strong>bold</strong> heading</h2>'],
  ['marks', '<p><strong>b</strong> <em>i</em> <u>u</u> <s>s</s> <code>c</code> <mark>m</mark></p>'],
  ['marks-nested-schema-order', '<p><a href="https://example.invalid" target="_blank" rel="noopener noreferrer"><strong><em><s><u>all</u></s></em></strong></a></p>'],
  ['bold-italic', '<p><strong><em>both</em></strong></p>'],
  ['link', '<p><a href="https://example.invalid/a?b=c&amp;d=e" target="_blank" rel="noopener noreferrer">a link</a></p>'],
  ['bullet-list', '<ul><li><p>One</p></li><li><p>Two</p></li></ul>'],
  ['ordered-list', '<ol><li><p>One</p></li><li><p>Two</p></li></ol>'],
  ['ordered-list-start', '<ol start="3"><li><p>Three</p></li></ol>'],
  ['nested-bullets', '<ul><li><p>One</p><ul><li><p>One.one</p></li></ul></li><li><p>Two</p></li></ul>'],
  ['nested-mixed', '<ol><li><p>One</p><ul><li><p>Bullet</p><ol><li><p>Deep</p></li></ol></li></ul></li></ol>'],
  ['task-list', '<ul data-type="taskList"><li data-checked="true" data-type="taskItem"><label><input type="checkbox" checked="checked"><span></span></label><div><p>Done</p></div></li><li data-checked="false" data-type="taskItem"><label><input type="checkbox"><span></span></label><div><p>Not done</p></div></li></ul>'],
  ['task-list-nested', '<ul data-type="taskList"><li data-checked="false" data-type="taskItem"><label><input type="checkbox"><span></span></label><div><p>Parent</p><ul data-type="taskList"><li data-checked="true" data-type="taskItem"><label><input type="checkbox" checked="checked"><span></span></label><div><p>Child</p></div></li></ul></div></li></ul>'],
  ['blockquote', '<blockquote><p>Quoted.</p></blockquote>'],
  ['blockquote-two', '<blockquote><p>One.</p><p>Two.</p></blockquote>'],
  ['code-block', '<pre><code>if (a &lt; b) {\n  return "x";\n}</code></pre>'],
  ['code-block-blank-line', '<pre><code>one\n\ntwo</code></pre>'],
  // Kept as HTML, with blank lines written as &#10; (issue #390).
  ['kept-code-blank-lines', '<p><u>u</u></p><pre><code>a\n\n \t\n\nb\n\n</code></pre><p>after</p>'],
  ['kept-code-blank-crlf', '<p><u>u</u></p><pre><code>a&#13;\n&#13;\nb</code></pre>'],
  ['kept-text-blank-line', '<p><u>u</u>\n\nx</p>'],
  ['rule', '<p>Above</p><hr><p>Below</p>'],
  ['aligned', '<p style="text-align: center;">Centred</p>'],
  ['entities', '<p>&amp; &lt; &gt; &quot; &nbsp; &#39; &amp;lt; &copy;</p>'],
  ['markdown-specials', '<p>*stars* _under_ # hash [x](y) `tick` ~~tilde~~ &gt; quote 1. one - dash</p>'],
  ['leading-hash', '<p># not a heading</p>'],
  ['leading-dash', '<p>- not a list</p><p>---</p>'],
  ['unicode', '<p>caf\u00e9 and cafe\u0301, \u{1F331}, \u0BAE\u0BCA\u0BB4\u0BBF, \u05E9\u05DC\u05D5\u05DD</p>'],
  ['unicode-tag-names', '<p>a</p>\u017Ftrong <\u017Ftrong>x</\u017Ftrong> \u212A <p\u212A>y</p\u212A>'],
  ['js-line-terminators', '<p>a\u2028b</p><p>c\u2029d</p><h1>e\u2028f</h1>'],
  ['icu-only-line-ends', '<p>a\u000Bb</p><p>c\u000Cd</p><p>e\u0085f</p><h2>g\u0085h</h2><strong>i\u000Bj</strong>'],
  ['js-only-spaces', '<p>\uFEFFlead</p><br\uFEFF/><hr\u0085>'],
  ['uppercase-tags', '<P>Upper</P><H2>Head</H2><STRONG>b</STRONG><UL><LI>i</LI></UL>'],
  ['newlines-between-blocks', '<p>One</p>\n<p>Two</p>\n\n\n<p>Three</p>'],
  ['whitespace-around', '  <p>  spaced  </p>  '],
  ['underline-meets-list', '<ul><li><p>x <u>y</u></p></li></ul>'],
  ['span-and-strike', '<p><span>a<s>b</s></span></p>'],
  ['unknown-tags', '<div><b>bold</b> <i>it</i> <strike>old</strike> <font>f</font></div>'],
  ['unclosed', '<p>unclosed <strong>bold'],
  ['hostile', '<p onclick="x()">Hi<script>alert(1)</script></p><img src=x onerror=alert(1)><a href="javascript:alert(1)">bad</a>'],
  ['fence-in-text', '<p>```\ncode\n```</p>'],
  ['private-use', '<p>\uE000FENCE0\uE000 and \uE000FENCE9\uE000</p>'],
  ['raw-block-then-text', 'text first<p>then a block</p>'],
  ['digits-other-scripts', '<p>\u0661. Arabic-Indic one</p><ol><li><p>\u0967</p></li></ol>'],
  // Alone, so the HTML fallback does not hide a difference: each is kept as Markdown on
  // the web, and would come out differently if a pattern read it the ICU way.
  ['alone-heading-u0085', '<h2>g\u0085h</h2>'],
  ['alone-strong-vt', '<strong>i\u000Bj</strong>'],
  ['alone-em-ff', '<em>k\u000Cl</em>'],
  ['alone-long-s-tag', '<\u017F>x</\u017F> and <\u017Ftrong>y</\u017Ftrong>'],
  ['alone-kelvin-tag', '<\u212A>x</\u212A>'],
  ['alone-br-bom', 'a<br\uFEFF/>b'],
  ['alone-hr-u0085', 'a<hr\u0085>b'],
  ['alone-arabic-digit', '<p>\u0661. Arabic-Indic one</p>'],
  ['alone-u0085-hash', '<p>x\u0085# y</p>'],
  ['alone-u0085-dash', '<p>x\u0085- y</p>'],
  ['alone-crlf', '<p>a\r\n# b</p>'],
  ['alone-ls-hash', '<p>x\u2028# y</p>'],
  ['alone-pre-unicode-word', '<pre\u00e9>x</pre\u00e9>'],
];

const tag = (name) => ({ id: `tag-${name}`, name, color: 'stone' });
const fileNote = (n, title, content, tags = [], extra = {}) => ({ id: `note-${n}`, title, content, tags: tags.map(tag), pinned: false, decryptionFailed: false, ...extra });

/** [name, notes]. Whole exports. */
function fileCases() {
  return [
    ['small', [
      fileNote(1, 'A made-up shopping list', '<ul><li><p>Bread</p></li><li><p>Tea</p></li></ul>', ['home']),
      fileNote(2, '', '<p>An untitled made-up note.</p>'),
      fileNote(3, '', '', [], { decryptionFailed: true }),
      fileNote(4, 'Pinned made-up plan', '<h2>Plan</h2><p>Step <strong>one</strong>.</p>', ['work', 'home'], { pinned: true }),
    ]],
    ['titles', [
      fileNote(1, '../../etc/passwd', '<p>Path-like title.</p>'),
      fileNote(2, 'a/b\\c:d*e?f"g<h>i|j', '<p>File-name specials.</p>'),
      fileNote(3, '# *Markdown* _title_ `x` [y](z)', '<p>Markdown specials.</p>'),
      fileNote(4, 'Controls \u0001\u001F and delete \u007F and tab\there', '<p>Controls.</p>'),
      fileNote(5, 'Line\nbreak in a title', '<p>A newline in the title.</p>'),
      fileNote(6, '---', '<p>A rule as a title.</p>'),
      fileNote(7, 'Composed caf\u00e9 / decomposed cafe\u0301', '<p>caf\u00e9 cafe\u0301</p>', ['caf\u00e9', 'cafe\u0301']),
      fileNote(8, '   Padded   ', '<p>Padded title.</p>', ['a, b', ' spaced ']),
      fileNote(9, 'Emoji \u{1F44D}\u{1F3FD} \u{1F468}\u200D\u{1F469}\u200D\u{1F467}', ''),
    ]],
    ['only-locked', [fileNote(1, '', '', [], { decryptionFailed: true })]],
  ];
}

// ---------------------------------------------------------------------------
// The web code
// ---------------------------------------------------------------------------

async function installDom() {
  const { JSDOM, VirtualConsole } = await import('jsdom');
  // The anchor click inside downloadFile asks jsdom to navigate, which it reports as
  // not implemented. That is the only console output; nothing else is silenced.
  const virtualConsole = new VirtualConsole();
  const dom = new JSDOM('<!doctype html><html><body></body></html>', { url: 'http://localhost/', virtualConsole });
  const { window } = dom;
  Object.defineProperty(globalThis, 'window', { configurable: true, value: window });
  for (const key of Object.getOwnPropertyNames(window)) {
    if (key in globalThis) continue;
    Object.defineProperty(globalThis, key, { configurable: true, get: () => window[key] });
  }
  return () => window.close();
}

async function loadModules(root) {
  const { createServer } = await import('vite');
  const server = await createServer({
    root,
    configFile: false,
    logLevel: 'error',
    appType: 'custom',
    server: { middlewareMode: true, hmr: false, ws: false, watch: null },
    optimizeDeps: { noDiscovery: true, include: [] },
  });
  return {
    exportImport: await server.ssrLoadModule('/src/utils/exportImport.ts'),
    close: () => server.close(),
  };
}

async function withFixedClock(iso, fn) {
  const RealDate = globalThis.Date;
  const fixed = RealDate.parse(iso);
  class FixedDate extends RealDate {
    constructor(...args) {
      if (args.length === 0) super(fixed);
      else super(...args);
    }
    static now() {
      return fixed;
    }
  }
  globalThis.Date = FixedDate;
  try {
    return await fn();
  } finally {
    globalThis.Date = RealDate;
  }
}

/** What downloadMarkdownZip hands the browser: the file's text and name. */
async function webMarkdownFile(exportImport, notes) {
  const saved = [];
  const realCreate = URL.createObjectURL;
  const realRevoke = URL.revokeObjectURL;
  const realClick = window.HTMLAnchorElement.prototype.click;
  let blob;
  URL.createObjectURL = (value) => {
    blob = value;
    return 'blob:fixture';
  };
  URL.revokeObjectURL = () => {};
  window.HTMLAnchorElement.prototype.click = function click() {
    saved.push({ name: this.download, blob });
  };
  try {
    await withFixedClock(NOW, () => exportImport.downloadMarkdownZip(notes.map((note) => ({
      ...note,
      createdAt: new Date(NOW),
      updatedAt: new Date(NOW),
    }))));
  } finally {
    URL.createObjectURL = realCreate;
    URL.revokeObjectURL = realRevoke;
    window.HTMLAnchorElement.prototype.click = realClick;
  }
  assert.equal(saved.length, 1, 'downloadMarkdownZip must save one file');
  return { name: saved[0].name, text: await saved[0].blob.text() };
}

function corpusForms(root) {
  const corpus = JSON.parse(readFileSync(resolve(root, CORPUS_PATH), 'utf8'));
  const seen = new Set();
  const forms = [];
  for (const entry of corpus.cases) {
    for (const field of ['stored', 'storedAfterFirstTransaction', 'storedAfterEdit']) {
      const html = entry[field];
      if (typeof html !== 'string' || seen.has(html)) continue;
      seen.add(html);
      forms.push({ name: `${entry.name} ${field}`, html });
    }
  }
  return forms;
}

export async function buildFixture(root = process.cwd()) {
  // The file name's time is local time (toTimeString). Fixed to UTC so the file does not
  // depend on where it is written.
  assert.equal(process.env.TZ, 'UTC', 'run with TZ=UTC (the script sets it when run directly)');
  const closeDom = await installDom();
  const modules = await loadModules(root);
  try {
    const { exportImport } = modules;
    const convert = (html) => exportImport.htmlToMarkdown(html);
    const corpus = corpusForms(root).map(({ name, html }) => ({ name, html, markdown: convert(html) }));
    const edges = EDGES.map(([name, html]) => ({ name, html, markdown: convert(html) }));
    const files = [];
    for (const [name, notes] of fileCases()) {
      const file = await webMarkdownFile(exportImport, notes);
      files.push({
        name,
        notes: notes.map(({ title, content, tags, pinned, decryptionFailed }) => ({ title, content, tags: tags.map((t) => t.name), pinned, decryptionFailed })),
        fileName: file.name,
        fileText: file.text,
      });
    }
    return {
      about: [
        'The web\u2019s Markdown export, for the iOS port. Do not edit: run node scripts/markdown-export-fixture.mjs.',
        'Every note and tag here is made up.',
      ],
      exportedAt: NOW,
      corpus,
      edges,
      files,
    };
  } finally {
    await modules.close();
    closeDom();
  }
}

/** JSON with every character outside printable ASCII escaped, so no tool re-encodes or normalises it. */
function toAsciiJson(value) {
  const json = JSON.stringify(value, null, 2);
  return `${json.replace(/[\u007f-\uffff]/g, (ch) => `\\u${ch.charCodeAt(0).toString(16).padStart(4, '0')}`)}\n`;
}

if (process.argv[1] && import.meta.url === pathToFileURL(resolve(process.argv[1])).href) {
  process.env.TZ = 'UTC';
  const outputFile = resolve(process.cwd(), OUTPUT_PATH);
  const fresh = toAsciiJson(await buildFixture());
  if (process.argv.includes('--check')) {
    let committed = '';
    try {
      committed = readFileSync(outputFile, 'utf8');
    } catch {
      // Missing counts as stale.
    }
    if (committed !== fresh) {
      console.error(`${OUTPUT_PATH} is stale. Run: node scripts/markdown-export-fixture.mjs`);
      process.exit(1);
    }
    console.log(`${OUTPUT_PATH} is current.`);
  } else {
    writeFileSync(outputFile, fresh);
    console.log(`Wrote ${OUTPUT_PATH}`);
  }
}
