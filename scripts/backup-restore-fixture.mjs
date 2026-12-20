// A `.yidhan` backup written by the web code, and what the web's importer makes of it,
// for the iOS restore (item 173-1).
//
//   node scripts/backup-restore-fixture.mjs           writes the file
//   node scripts/backup-restore-fixture.mjs --check   fails if the committed file is stale
//
// The file holds three things, each produced by the web's own code:
//
//   backup     a `.yidhan` file sealed by createEncryptedBackup (fixed salt and IV), its
//              passphrase, and what importing it gives: parseImportedJSON, then for each
//              note validateNoteTitle, validateNoteContentLength and sanitizeHtml, as
//              importFile and createEncryptedNotesBatch run them. Tag links follow
//              importFile: a note's tag links only when its name is one of the file's
//              tags, exactly. Dates are read with the clock fixed at `now`.
//   refused    payloads (the decrypted JSON) the importer refuses, and the web's words.
//   sanitizer  HTML inputs and what sanitizeHtml returns for each. The iOS sanitizer
//              must give the same text, or a difference listed in the Swift test.
//
// Every note, tag and passphrase here is made up.

import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { readFileSync, writeFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { pathToFileURL } from 'node:url';

const OUTPUT_PATH = 'ios/YidhanCore/Tests/Fixtures/web-backup-restore.json';
const NOW = '2026-12-19T09:00:00.000Z';
const PASSPHRASE = 'fake restore passphrase 07';

function fakeBytes(label, count) {
  const out = new Uint8Array(count);
  let filled = 0;
  for (let block = 0; filled < count; block++) {
    const digest = createHash('sha256').update(`yidhan-fake-restore:${label}:${block}`).digest();
    const take = Math.min(digest.length, count - filled);
    out.set(digest.subarray(0, take), filled);
    filled += take;
  }
  return out;
}

async function withFixedRandom(chunks, fn) {
  const queue = [...chunks];
  const original = Object.getOwnPropertyDescriptor(globalThis.crypto, 'getRandomValues');
  const fixed = (target) => {
    const next = queue.shift();
    assert.ok(next, 'the web code asked for more random bytes than this fixture fixes');
    assert.equal(target.byteLength, next.length);
    new Uint8Array(target.buffer, target.byteOffset, target.byteLength).set(next);
    return target;
  };
  Object.defineProperty(globalThis.crypto, 'getRandomValues', { value: fixed, configurable: true, writable: true });
  try {
    const result = await fn();
    assert.equal(queue.length, 0);
    return result;
  } finally {
    if (original) Object.defineProperty(globalThis.crypto, 'getRandomValues', original);
    else delete globalThis.crypto.getRandomValues;
  }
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

// ---------------------------------------------------------------------------
// Inputs
// ---------------------------------------------------------------------------

/** The account export inside the backup: version 2, as exportFullAccountData writes it, plus hand-made edge cases. */
function backupPayload() {
  return {
    version: 2,
    exportedAt: '2026-12-18T20:00:00.000Z',
    profile: { displayName: 'Fake Person', email: 'fake@example.invalid' },
    notes: [
      { title: 'A fake pinned note', content: '<p>Only <strong>fake</strong> words.</p>', tags: ['Work', 'Home'], pinned: true, createdAt: '2026-11-01T08:00:00.000Z', updatedAt: '2026-11-02T08:30:15.123Z' },
      { title: '   Spaced fake title   ', content: '<h2>Heading</h2><ul><li><p>One</p></li></ul>', tags: [], pinned: false, createdAt: '2026-11-03T08:00:00.000Z', updatedAt: '2026-11-03T08:00:00.000Z' },
      { title: 'a < b & c &amp; "q"', content: '<p>Title is plain text.</p>', tags: ['work'], pinned: false, createdAt: '2026-11-04T08:00:00.000Z', updatedAt: '2026-11-04T09:00:00.000Z' },
      { title: 'Hostile fake body', content: '<p onclick="steal()">Hi<script>alert(1)</script></p><img src=x onerror=alert(1)><a href="javascript:alert(1)">bad link</a><a href="https://example.invalid" target="_blank">good link</a>', tags: ['Not listed'], pinned: false, createdAt: '2026-11-05T08:00:00.000Z', updatedAt: '2026-11-05T08:00:00.000Z' },
      { title: 'Long fake tag', content: '<ul data-type="taskList"><li data-type="taskItem" data-checked="true"><label><input type="checkbox" checked="checked"><span></span></label><div><p>Done</p></div></li></ul>', tags: ['abcdefghijklmnopqrstuvwxyz', 42], pinned: 'true', createdAt: '2026-11-06T08:00:00.000Z', updatedAt: '2026-11-01T08:00:00.000Z' },
      { title: '', content: '', pinned: false, createdAt: 'not a date', updatedAt: '2999-01-01T00:00:00.000Z' },
      { title: 'Non-Latin fake மொழி \u{1F511} cafe\u0301', content: '<p>café / "quotes" &amp; &lt;tags&gt;</p>', tags: ['  padded  '], pinned: true },
    ],
    tags: [
      { name: 'Work', color: 'sage' },
      { name: 'Home', color: 'not-a-colour' },
      { name: 'abcdefghijklmnopqrstuvwxyz', color: 'plum' },
      { name: '  padded  ', color: 'ocean' },
      { name: 'Unused fake tag' },
    ],
    shareLinks: [
      { noteTitle: 'A fake pinned note', noteId: 'f0e1d2c3-aaaa-4bbb-8ccc-ddddeeee0001', token: 'ZmFrZS1zaGFyZS10b2tlbg', expiresAt: null, createdAt: '2026-12-04T00:00:00.000Z' },
    ],
  };
}

const note = (overrides = {}) => ({ title: 'Fake', content: '<p>Fake</p>', tags: [], pinned: false, createdAt: '2026-11-01T08:00:00.000Z', updatedAt: '2026-11-01T08:00:00.000Z', ...overrides });
const payload = (notes, extra = {}) => JSON.stringify({ version: 2, exportedAt: NOW, notes, tags: [], ...extra });

/** Payloads the importer refuses as a whole. `stage` is where the web refuses it. */
function refusedPayloads() {
  return [
    { name: 'not-json', stage: 'parse', payload: 'not json' },
    { name: 'json-null', stage: 'parse', payload: 'null' },
    { name: 'json-array', stage: 'parse', payload: '[]' },
    { name: 'version-3', stage: 'parse', payload: JSON.stringify({ version: 3, notes: [] }) },
    { name: 'version-string', stage: 'parse', payload: JSON.stringify({ version: '2', notes: [] }) },
    { name: 'notes-missing', stage: 'parse', payload: JSON.stringify({ version: 2 }) },
    { name: 'notes-object', stage: 'parse', payload: JSON.stringify({ version: 2, notes: {} }) },
    { name: 'notes-1001', stage: 'parse', payload: payload(Array.from({ length: 1001 }, () => ({ title: '', content: '' }))) },
    { name: 'note-null', stage: 'parse', payload: payload([null]) },
    { name: 'note-string', stage: 'parse', payload: payload(['fake']) },
    { name: 'note-array', stage: 'parse', payload: payload([note(), []]) },
    { name: 'title-number', stage: 'parse', payload: payload([{ ...note(), title: 7 }]) },
    { name: 'title-missing', stage: 'parse', payload: payload([{ content: '<p>x</p>' }]) },
    { name: 'content-missing', stage: 'parse', payload: payload([{ title: 'x' }]) },
    { name: 'content-null', stage: 'parse', payload: payload([{ title: 'x', content: null }]) },
    { name: 'tag-empty-name', stage: 'parse', payload: payload([note()], { tags: [{ name: '   ', color: 'sage' }] }) },
    { name: 'tag-null', stage: 'parse', payload: payload([note()], { tags: [null] }) },
    { name: 'tag-name-number', stage: 'parse', payload: payload([note()], { tags: [{ name: 5 }] }) },
    { name: 'title-201', stage: 'write', payload: payload([note(), note({ title: 'x'.repeat(201) })]) },
    // Too long to commit: `filler` says how to rebuild it (`x` repeated, in the one note's content).
    { name: 'content-500001', stage: 'write', payload: payload([note({ content: 'x'.repeat(500001) })]), filler: { char: 'x', count: 500001 } },
    { name: 'tags-same-but-case', stage: 'write', payload: payload([note()], { tags: [{ name: 'Fake', color: 'sage' }, { name: 'FAKE', color: 'sage' }] }) },
  ];
}

/** Payloads the importer accepts, with what it reads. The fake 501-unit title is cut to 500 and then refused at write. */
function acceptedPayloads() {
  return [
    { name: 'version-1', payload: JSON.stringify({ version: 1, exportedAt: NOW, notes: [note()], tags: [] }) },
    { name: 'tags-not-array', payload: payload([note()], { tags: 'fake' }) },
    { name: 'notes-1000', payload: payload(Array.from({ length: 1000 }, () => ({ title: '', content: '' }))), countOnly: true },
    { name: 'title-200-after-trim', payload: payload([note({ title: `  ${'y'.repeat(200)}  ` })]) },
    { name: 'emoji-title-200-units', payload: payload([note({ title: '\u{1F511}'.repeat(100) })]) },
    { name: 'dates-other-forms', payload: payload([
      note({ createdAt: '2026-11-01', updatedAt: '2026-11-01T08:00:00Z' }),
      note({ createdAt: '2026-11-01T08:00:00+05:30', updatedAt: '2026-11-01T08:00:00.5Z' }),
      note({ createdAt: '', updatedAt: null }),
      note({ createdAt: 12345, updatedAt: true }),
    ]) },
  ];
}

/** HTML for the sanitizer. Hostile input, every attribute rule, and the note forms. */
const SANITIZER_INPUTS = [
  ['plain', '<p>A plain fake paragraph.</p>'],
  ['script-inside', '<p>Hello <script>alert(1)</script>world</p>'],
  ['event-attribute', '<p onclick="x()" onmouseover="y()">Click</p>'],
  ['img-onerror', '<img src=x onerror=alert(1)><p>after</p>'],
  ['javascript-href', '<p><a href="javascript:alert(1)">bad</a></p>'],
  ['javascript-href-spaced', '<p><a href=" java&#x09;script:alert(1)">tab</a></p>'],
  ['javascript-href-case', '<p><a href="JaVaScRiPt:alert(1)">case</a></p>'],
  ['data-href', '<p><a href="data:text/html,fake">data</a></p>'],
  ['vbscript-href', '<p><a href="vbscript:fake">vb</a></p>'],
  ['https-blank', '<p><a href="https://example.invalid/a?b=1&amp;c=2" target="_blank">link</a></p>'],
  ['https-blank-rel', '<p><a href="https://example.invalid" target="_blank" rel="opener">link</a></p>'],
  ['https-self', '<p><a href="https://example.invalid" target="_self">self</a></p>'],
  ['mailto', '<p><a href="mailto:fake@example.invalid">mail</a></p>'],
  ['tel', '<p><a href="tel:+1000">tel</a></p>'],
  ['relative', '<p><a href="/fake/path">rel</a> <a href="#frag">frag</a> <a href="fake.html">file</a></p>'],
  ['unknown-scheme', '<p><a href="fake-scheme:thing">odd</a></p>'],
  ['class-and-colour', '<p class="fake" style="color: red">styled</p>'],
  ['text-align', '<p style="text-align: CENTER">c</p><h2 style="text-align:right;">r</h2><blockquote style="text-align: justify"><p>j</p></blockquote>'],
  ['text-align-wrong-tag', '<div style="text-align: center">d</div><span style="text-align: center">s</span><li style="text-align:left">l</li>'],
  ['text-align-mixed', '<p style="text-align: center; color: red">mixed</p>'],
  ['iframe', '<iframe src="https://example.invalid"></iframe><p>after</p>'],
  ['form-and-input', '<form><p>in form</p><input type="text" value="x"><input type="checkbox" checked></form>'],
  ['checkbox-forms', '<p><input type="CHECKBOX" checked="false"><input type="checkbox" disabled="disabled"><input></p>'],
  ['task-list', '<ul data-type="taskList"><li data-type="taskItem" data-checked="true"><label><input type="checkbox" checked="checked"><span></span></label><div><p>Done</p></div></li><li data-type="taskItem" data-checked="false"><label><input type="checkbox"><span></span></label><div><p>Not yet</p></div></li></ul>'],
  ['svg', '<svg><g onload="x()"><text>t</text></g></svg><p>ok</p>'],
  ['math', '<math><mi>x</mi></math><p>ok</p>'],
  ['style-element', '<style>p { color: red }</style><p>t</p>'],
  ['noscript', '<noscript><p>n</p></noscript><p>ok</p>'],
  ['template', '<template><p>t</p></template><p>ok</p>'],
  ['textarea', '<textarea><p>ta</p></textarea>'],
  ['object-embed', '<object data="x"><p>obj</p></object><embed src="x"><p>after</p>'],
  ['comment', '<!-- a fake comment --><p>c</p>'],
  ['entities', '<p>a &amp; b &lt; c &gt; d&nbsp;e "q" \'a\' &copy; &#128273;</p>'],
  ['other-attributes', '<p title="t" id="i" data-foo="bar" aria-label="lab" lang="en">attrs</p>'],
  ['quote-in-attribute', '<p><a href=\'https://example.invalid/?a="b"&c=d\'>q</a></p>'],
  ['unknown-elements', '<div><b>bold</b> <i>it</i> <font color="red">f</font> <center>c</center></div>'],
  ['table', '<table><tbody><tr><td>cell</td></tr></tbody></table>'],
  ['unclosed', '<p>unclosed <strong>bold'],
  ['code-block', '<pre><code class="language-js">if (a &lt; b) { return "x"; }</code></pre>'],
  ['headings-and-rules', '<h1>h1</h1><h4>h4</h4><h6>h6</h6><hr><p>a<br>b</p>'],
  ['mark-and-marks', '<p><mark>m</mark> <u>u</u> <s>s</s> <code>c</code> <em>e</em> <strong>s</strong></p>'],
  ['nested-lists', '<ul><li><p>One</p><ol><li><p>Two</p></li></ol></li></ul>'],
  ['unicode', '<p>emoji \u{1F331} and caf\u00e9 and cafe\u0301 and \u0BAE\u0BCA\u0BB4\u0BBF</p>'],
  ['whitespace', '<p>  two  spaces  </p>\n<p>\ttab</p>'],
  ['empty', ''],
  ['text-only', 'just fake text & more'],
  ['button-select', '<button>b</button><select><option>o</option></select><p>ok</p>'],
  ['xmp-plaintext', '<xmp><p>x</p></xmp><p>ok</p>'],
];

// ---------------------------------------------------------------------------
// The web code
// ---------------------------------------------------------------------------

async function installDom() {
  const { JSDOM } = await import('jsdom');
  const dom = new JSDOM('<!doctype html><html><body></body></html>', { url: 'http://localhost/' });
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
    sanitize: await server.ssrLoadModule('/src/utils/sanitize.ts'),
    validation: await server.ssrLoadModule('/src/utils/validation.ts'),
    encryptedBackup: await server.ssrLoadModule('/src/utils/encryptedBackup.ts'),
    fileLimits: await server.ssrLoadModule('/src/utils/fileLimits.ts'),
    close: () => server.close(),
  };
}

/** What importFile and createEncryptedNotesBatch store for a payload, or the error that stops them. */
function webImport(modules, payloadText) {
  const { exportImport, sanitize, validation } = modules;
  let data;
  try {
    data = exportImport.parseImportedJSON(payloadText);
  } catch (error) {
    assert.ok(error instanceof exportImport.ValidationError, `unexpected parse error: ${error}`);
    return { refused: 'parse', message: error.message, shown: `Import failed: ${error.message}` };
  }

  // Tags: importFile creates each tag the account lacks (case-insensitive name match);
  // createTagOffline refuses a second tag whose name differs only in case.
  const created = [];
  for (const tag of data.tags) {
    const name = tag.name.trim();
    if (created.some((other) => other.name.toLowerCase() === name.toLowerCase())) {
      return { refused: 'write', message: 'A tag with this name already exists', shown: 'Failed to import file. Please check the file format.' };
    }
    created.push({ key: tag.name, name, color: tag.color });
  }

  const notes = [];
  for (const entry of data.notes) {
    // importFile sanitizes once; createEncryptedNotesBatch checks the title and the
    // sanitized body's length, then sanitizes again.
    const once = sanitize.sanitizeHtml(entry.content);
    let title;
    try {
      title = validation.validateNoteTitle(entry.title);
      validation.validateNoteContentLength(once);
    } catch (error) {
      return { refused: 'write', message: error.message, shown: 'Failed to import file. Please check the file format.' };
    }
    const content = sanitize.sanitizeHtml(once);
    const keys = new Set(created.map((tag) => tag.key));
    notes.push({
      title,
      content,
      tags: entry.tags.filter((name) => keys.has(name)),
      pinned: entry.pinned,
      createdAt: entry.createdAt,
      updatedAt: entry.updatedAt,
    });
  }
  return { notes, tags: created };
}

export async function buildFixture(root = process.cwd()) {
  const closeDom = await installDom();
  const modules = await loadModules(root);
  try {
    const { encryptedBackup, sanitize, fileLimits, exportImport } = modules;
    const payloadText = JSON.stringify(backupPayload(), null, 2);
    const salt = fakeBytes('salt', 16);
    const iv = fakeBytes('iv', 12);
    const fileText = await withFixedClock(NOW, () =>
      withFixedRandom([salt, iv], () => encryptedBackup.createEncryptedBackup(payloadText, PASSPHRASE))
    );
    assert.equal(await encryptedBackup.openEncryptedBackup(fileText, PASSPHRASE), payloadText);
    const imported = await withFixedClock(NOW, () => webImport(modules, payloadText));
    assert.ok(imported.notes, 'the fixture backup must import');

    const refused = [];
    for (const entry of refusedPayloads()) {
      const result = await withFixedClock(NOW, () => webImport(modules, entry.payload));
      assert.equal(result.refused, entry.stage, `${entry.name}: refused at ${result.refused}, expected ${entry.stage}`);
      const payloadText = entry.filler ? entry.payload.replace(entry.filler.char.repeat(entry.filler.count), '') : entry.payload;
      refused.push({ name: entry.name, payload: payloadText, ...(entry.filler ? { filler: entry.filler } : {}), stage: result.refused, message: result.message, shown: result.shown });
    }

    const accepted = [];
    for (const entry of acceptedPayloads()) {
      const result = await withFixedClock(NOW, () => webImport(modules, entry.payload));
      assert.ok(result.notes, `${entry.name} must import`);
      const tags = result.tags.map(({ name, color }) => ({ name, color }));
      accepted.push(entry.countOnly
        ? { name: entry.name, payload: entry.payload, noteCount: result.notes.length, tags }
        : { name: entry.name, payload: entry.payload, notes: result.notes, tags });
    }

    const sanitizer = SANITIZER_INPUTS.map(([name, input]) => ({ name, input, output: sanitize.sanitizeHtml(input) }));
    for (const entry of sanitizer) {
      assert.equal(sanitize.sanitizeHtml(entry.output), entry.output, `${entry.name}: the sanitizer is not idempotent here`);
    }

    return {
      about: [
        'A .yidhan backup written by the web code, and what the web importer makes of it. Do not edit: run node scripts/backup-restore-fixture.mjs.',
        'Every note, tag and passphrase here is fake.',
      ],
      now: NOW,
      limits: { maxFileBytes: fileLimits.MAX_IMPORT_FILE_SIZE, maxNotes: exportImport.MAX_IMPORT_NOTES, maxTitleLength: exportImport.MAX_TITLE_LENGTH, maxTagNameLength: exportImport.MAX_TAG_NAME_LENGTH },
      backup: {
        passphrase: PASSPHRASE,
        fileText,
        notes: imported.notes,
        tags: imported.tags.map(({ name, color }) => ({ name, color })),
      },
      accepted,
      refused,
      sanitizer,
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
      console.error(`${OUTPUT_PATH} is stale. Run: node scripts/backup-restore-fixture.mjs`);
      process.exit(1);
    }
    console.log(`${OUTPUT_PATH} is current.`);
  } else {
    writeFileSync(outputFile, fresh);
    console.log(`Wrote ${OUTPUT_PATH}`);
  }
}
