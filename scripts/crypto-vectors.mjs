// Golden vectors for the iOS app, written by the web code.
//
//   node scripts/crypto-vectors.mjs           writes the file
//   node scripts/crypto-vectors.mjs --check   fails if the committed file is stale
//
// The Swift tests in ios/YidhanCore decrypt and re-derive every vector, so the Swift
// crypto core must produce the same bytes as src/lib/. The contract is "The encryption
// contract" in docs/plans/2026-12-11-ios-swiftui-app-plan.md. The other direction is
// swift-vectors.json, written by the Swift tests and read by
// src/lib/__tests__/swiftVectors.test.ts.
//
// Every secret here is fake: passphrases, keys, salts, IVs and ids are made up in this
// file. Nothing is read from an account, an .env file or the network.
//
// The web functions draw their salts and IVs from crypto.getRandomValues. To get the
// same file on every run, this script swaps that one function for a queue of fixed
// bytes while a web function runs, then puts the real one back. No production code is
// changed for it.
//
// Sessions 165-2 and 165-3 add the vault procedures, recovery wraps, the passphrase
// policy, letters and backups.

import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { readFileSync, writeFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { pathToFileURL } from 'node:url';

const OUTPUT_PATH = 'ios/YidhanCore/Tests/Fixtures/web-vectors.json';

// ---------------------------------------------------------------------------
// Fake values
// ---------------------------------------------------------------------------

const USER_ID = '0a0b0c0d-1111-4222-8333-444455556666';
const OTHER_USER_ID = '0a0b0c0d-1111-4222-8333-44445555ffff';
const NOTE_ID = 'f0e1d2c3-aaaa-4bbb-8ccc-ddddeeee0001';

/** `count` fixed bytes for a label. Not random: SHA-256 of the label, stretched. */
function fakeBytes(label, count) {
  const out = new Uint8Array(count);
  let filled = 0;
  for (let block = 0; filled < count; block++) {
    const digest = createHash('sha256').update(`yidhan-fake-vector:${label}:${block}`).digest();
    const take = Math.min(digest.length, count - filled);
    out.set(digest.subarray(0, take), filled);
    filled += take;
  }
  return out;
}

const hex = (bytes) => Buffer.from(bytes).toString('hex');
const utf8Hex = (text) => Buffer.from(text, 'utf8').toString('hex');

/** UTF-16 code units as hex, for a string a JSON file cannot hold (a lone surrogate). */
function utf16Hex(text) {
  let out = '';
  for (let i = 0; i < text.length; i++) out += text.charCodeAt(i).toString(16).padStart(4, '0');
  return out;
}

/**
 * Run `fn` with crypto.getRandomValues handing out `chunks` in order. Fails if `fn`
 * asks for a different length, for more than was queued, or for less.
 */
async function withFixedRandom(chunks, fn) {
  const queue = [...chunks];
  const fixed = (target) => {
    const next = queue.shift();
    assert.ok(next, 'the web code asked for more random bytes than this vector fixes');
    assert.equal(target.byteLength, next.length, 'the web code asked for a different number of random bytes');
    new Uint8Array(target.buffer, target.byteOffset, target.byteLength).set(next);
    return target;
  };
  Object.defineProperty(globalThis.crypto, 'getRandomValues', { value: fixed, configurable: true, writable: true });
  try {
    const result = await fn();
    assert.equal(queue.length, 0, 'the web code used fewer random values than this vector fixes');
    return result;
  } finally {
    // The real function lives on the prototype; dropping the override restores it.
    delete globalThis.crypto.getRandomValues;
  }
}

// ---------------------------------------------------------------------------
// The web code
// ---------------------------------------------------------------------------

async function loadWebModules(root) {
  const { createServer } = await import('vite');
  const server = await createServer({
    root,
    configFile: false,
    logLevel: 'error',
    appType: 'custom',
    // No listener, no websocket, no file watcher: this only compiles and runs modules.
    server: { middlewareMode: true, hmr: false, ws: false, watch: null },
    optimizeDeps: { noDiscovery: true, include: [] },
  });
  const modules = {
    encryption: await server.ssrLoadModule('/src/lib/encryption.ts'),
    vaultKey: await server.ssrLoadModule('/src/lib/vaultKey.ts'),
    vaultMetadata: await server.ssrLoadModule('/src/lib/vaultMetadata.ts'),
    validation: await server.ssrLoadModule('/src/utils/validation.ts'),
  };
  return { modules, close: () => server.close() };
}

// ---------------------------------------------------------------------------
// Vectors, by contract part
// ---------------------------------------------------------------------------

function wireFormatVectors({ encryption }) {
  const decodeInputs = [
    '', 'AA==', 'AA', 'AAA=', 'AAA', 'AAAA', 'QUJD', 'QUJDRA==', 'QUJDRA', 'QUJDREU=', 'QUJDREU',
    // Spare bits that are not zero. atob ignores them.
    'AB==', 'AAB=', 'AB', '//8=', '+/+/',
    // ASCII whitespace is dropped: space, tab, line feed, form feed, carriage return.
    ' Q U J D ', 'QUJD\n', 'QU\tJD', 'QU\fJD', 'QU\r\nJD', 'AA\n==', ' A A = = ',
    // Refused.
    'A', 'AAAAA', 'AA=', 'A===', '=', '==', '====', 'AA===', 'AAAA=', 'AAAAA=', 'A=AA', 'AA=A',
    '-_-_', 'QUJD!', 'QUJD\u000b', 'QUJD\u00a0', 'QUJ\u00e9', 'QUJD\u0000',
  ];
  const decode = decodeInputs.map((input) => {
    let bytesHex = null;
    try {
      bytesHex = hex(encryption.fromBase64(input));
    } catch {
      // atob threw: the vector records a refusal.
    }
    return { input, bytesHex };
  });

  const allBytes = Uint8Array.from({ length: 256 }, (_, i) => i);
  const encodeInputs = [new Uint8Array(0), ...[1, 2, 3, 4, 5, 12, 16, 31, 32, 33].map((n) => fakeBytes(`base64:${n}`, n)), allBytes];
  const encode = encodeInputs.map((bytes) => ({ bytesHex: hex(bytes), encoded: encryption.toBase64(bytes) }));

  return { base64Decode: decode, base64Encode: encode };
}

const PASSPHRASES = [
  { name: 'ascii', passphrase: 'fake passphrase for vectors 01' },
  // The same visible text twice: U+00E9, then "e" with U+0301. They must derive different keys.
  { name: 'composed', passphrase: 'caf\u00e9 fake passphrase' },
  { name: 'decomposed', passphrase: 'cafe\u0301 fake passphrase' },
  // Spaces at both ends are part of the passphrase.
  { name: 'untrimmed', passphrase: '  fake passphrase, spaces kept  ' },
  { name: 'non-latin-and-emoji', passphrase: '\u0baf\u0bbf\u0ba4\u0ba9\u0bcd \u79d8\u5bc6 \ud83d\udd11 fake' },
];

async function keyVectors({ encryption, vaultKey }) {
  const legacy = [];
  for (const { name, passphrase } of PASSPHRASES) {
    const salt = fakeBytes(`legacy-salt:${name}`, 16);
    const keys = await encryption.deriveKeys(passphrase, salt);
    legacy.push({
      name,
      passphrase,
      passphraseUtf8Hex: utf8Hex(passphrase),
      salt: encryption.toBase64(salt),
      encryptionKeyHex: hex(keys.rawEncryptionKey),
      hashKeyHex: hex(keys.rawHashKey),
    });
  }

  // One salt for the composed and decomposed spellings, so only the passphrase bytes differ.
  const sharedSalt = fakeBytes('legacy-salt:normalisation', 16);
  for (const name of ['composed', 'decomposed']) {
    const { passphrase } = PASSPHRASES.find((entry) => entry.name === name);
    const keys = await encryption.deriveKeys(passphrase, sharedSalt);
    legacy.push({
      name: `${name}-shared-salt`,
      passphrase,
      passphraseUtf8Hex: utf8Hex(passphrase),
      salt: encryption.toBase64(sharedSalt),
      encryptionKeyHex: hex(keys.rawEncryptionKey),
      hashKeyHex: hex(keys.rawHashKey),
    });
  }
  const [composed, decomposed] = legacy.slice(-2);
  assert.notEqual(composed.encryptionKeyHex, decomposed.encryptionKeyHex, 'composed and decomposed passphrases must derive different keys');

  const kek = [];
  for (const { name, passphrase } of PASSPHRASES.slice(0, 3)) {
    const kekSalt = fakeBytes(`kek-salt:${name}`, 16);
    const raw = await vaultKey.deriveKekBytes(passphrase, kekSalt);
    assert.equal(raw.length, 32);
    kek.push({ name, passphrase, passphraseUtf8Hex: utf8Hex(passphrase), kekSalt: encryption.toBase64(kekSalt), kekHex: hex(raw) });
  }

  const vaultWrap = [];
  for (const [name, userId, wrapVersion] of [
    ['first-wrap', USER_ID, 1],
    ['later-wrap', USER_ID, 7],
    ['other-user', OTHER_USER_ID, 1],
  ]) {
    const kekRaw = fakeBytes(`wrap-kek:${name}`, 32);
    const master = fakeBytes(`wrap-master:${name}`, 64);
    const iv = fakeBytes(`wrap-iv:${name}`, 12);
    const kekKey = await vaultKey.importKek(kekRaw);
    const wrapped = await withFixedRandom([iv], () => vaultKey.wrapMasterKey(kekKey, master, userId, wrapVersion));
    const reopened = await vaultKey.unwrapMasterKey(kekKey, { ...wrapped, wrapVersion }, userId);
    assert.equal(hex(reopened), hex(master));
    vaultWrap.push({ name, userId, wrapVersion, kekHex: hex(kekRaw), masterKeyHex: hex(master), ...wrapped });
  }

  return { legacy, kek, vaultWrap };
}

const LEGACY_VERSION_INPUTS = [
  { name: 'absent', present: false },
  { name: 'null', present: true, stored: null },
  { name: 'number-1', present: true, stored: 1 },
  { name: 'string-1', present: true, stored: '1' },
  { name: 'number-2', present: true, stored: 2 },
  { name: 'string-2', present: true, stored: '2' },
  { name: 'number-3', present: true, stored: 3 },
  { name: 'string-3', present: true, stored: '3' },
  { name: 'number-0', present: true, stored: 0 },
  { name: 'negative', present: true, stored: -1 },
  { name: 'fraction', present: true, stored: 1.5 },
  { name: 'empty-string', present: true, stored: '' },
  { name: 'string-v2', present: true, stored: 'v2' },
  { name: 'string-padded', present: true, stored: ' 1' },
  { name: 'string-trailing-space', present: true, stored: '2 ' },
  { name: 'string-leading-zero', present: true, stored: '01' },
  { name: 'string-decimal', present: true, stored: '2.0' },
  { name: 'boolean-true', present: true, stored: true },
  { name: 'boolean-false', present: true, stored: false },
  { name: 'array', present: true, stored: [1] },
  { name: 'object', present: true, stored: { version: 2 } },
];

async function keyCheckVectors({ encryption, vaultKey, vaultMetadata }) {
  const sealed = [];

  // Format v2: what createKeyCheck writes today.
  for (const [name, userId] of [['v2', USER_ID], ['v2-other-user', OTHER_USER_ID]]) {
    const rawKey = fakeBytes(`key-check-key:${name}`, 32);
    const iv = fakeBytes(`key-check-iv:${name}`, 12);
    const key = await encryption.importAesKey(rawKey);
    const check = await withFixedRandom([iv], () => encryption.createKeyCheck(key, userId));
    assert.equal(check.keyCheckVersion, 2);
    assert.equal(await encryption.verifyKeyCheck(key, check.keyCheck, check.keyCheckIv, userId, 2), true);
    sealed.push({ name, format: 2, userId, encryptionKeyHex: hex(rawKey), keyCheck: check.keyCheck, keyCheckIv: check.keyCheckIv });
  }

  // Format v1: the sentinel with no AAD. No current web function writes it, so it is
  // built here the way early builds built it, and checked with the web's verifier.
  {
    const rawKey = fakeBytes('key-check-key:v1', 32);
    const iv = fakeBytes('key-check-iv:v1', 12);
    const key = await encryption.importAesKey(rawKey);
    const ciphertext = await crypto.subtle.encrypt({ name: 'AES-GCM', iv }, key, new TextEncoder().encode('yidhan-key-check-v1'));
    const keyCheck = encryption.toBase64(new Uint8Array(ciphertext));
    const keyCheckIv = encryption.toBase64(iv);
    assert.equal(await encryption.verifyKeyCheck(key, keyCheck, keyCheckIv, USER_ID, 1), true);
    assert.equal(await encryption.verifyKeyCheck(key, keyCheck, keyCheckIv, USER_ID, 2), false);
    sealed.push({ name: 'v1', format: 1, userId: USER_ID, encryptionKeyHex: hex(rawKey), keyCheck, keyCheckIv });
  }

  const legacyVersions = LEGACY_VERSION_INPUTS.map((input) => ({
    ...input,
    format: vaultMetadata.parseKeyCheckVersion(input.present ? input.stored : undefined),
  }));

  // A real vault, as the web's migration builds it. Its keyCheckVersion is 1, which is
  // a generation counter. The key check itself is format v2.
  const passphrase = PASSPHRASES[0].passphrase;
  const legacySalt = fakeBytes('vault:legacy-salt', 16);
  const legacyKeys = await encryption.deriveKeys(passphrase, legacySalt);
  const master = vaultKey.copyMasterKey(legacyKeys);
  const legacyCheck = await withFixedRandom([fakeBytes('vault:legacy-key-check-iv', 12)], () =>
    encryption.createKeyCheck(legacyKeys.encryptionKey, USER_ID)
  );
  const vault = await withFixedRandom(
    [fakeBytes('vault:kek-salt', 16), fakeBytes('vault:wrap-iv', 12), fakeBytes('vault:key-check-iv', 12)],
    () =>
      vaultKey.buildMigratedVault({
        passphrase,
        master,
        legacySalt,
        userId: USER_ID,
        legacyKeyCheck: legacyCheck,
        now: new Date('2026-01-02T03:04:05.000Z'),
      })
  );
  assert.equal(vault.keyCheckVersion, 1);
  assert.equal(vaultMetadata.readVaultMetadata(vault).status, 'valid');
  assert.equal(vaultMetadata.selectKeyCheck({ vault }).keyCheckVersion, 2);
  const reopened = await vaultKey.unlockVault(passphrase, vault, USER_ID, legacySalt);
  assert.ok(reopened, 'the built vault must open with its passphrase');

  const vaults = [
    {
      name: 'migrated',
      userId: USER_ID,
      passphrase,
      passphraseUtf8Hex: utf8Hex(passphrase),
      legacySalt: encryption.toBase64(legacySalt),
      masterKeyHex: hex(master),
      legacyKeyCheck: {
        encryption_key_check: legacyCheck.keyCheck,
        encryption_key_check_iv: legacyCheck.keyCheckIv,
        encryption_key_check_version: legacyCheck.keyCheckVersion,
      },
      vault,
    },
  ];

  return { sealed, legacyVersions, vaults };
}

// Every character below U+0020, U+007F, and the two separators JSON.stringify leaves alone.
const CONTROL_CHARACTERS = `${Array.from({ length: 0x20 }, (_, i) => String.fromCharCode(i)).join('')}\u007f\u2028\u2029`;

const NOTES = [
  { name: 'plain', title: 'A fake note', content: '<p>Hello from the vector script.</p>' },
  { name: 'empty', title: '', content: '' },
  { name: 'empty-title', title: '', content: '<p>Only content.</p>' },
  { name: 'slashes', title: 'a/b </script> http://example.invalid/x', content: '<p>1/2 and </p><p>//</p>' },
  { name: 'quotes-and-backslashes', title: 'say "hi" \\ \'bye\'', content: '<p>C:\\fake\\path "quoted" \\" \\\\</p>' },
  { name: 'html-in-title', title: 'a < b & c > d &amp; <b>not bold</b>', content: '<p>a &lt; b &amp; c</p>' },
  { name: 'control-characters', title: `tab\there`, content: CONTROL_CHARACTERS },
  { name: 'emoji', title: '\ud83d\udcdd notes \ud83d\udc69\u200d\ud83d\udc69\u200d\ud83d\udc67 \ud83c\uddee\ud83c\uddf3', content: '<p>\ud83d\ude00\ud83e\udee0 \u2764\ufe0f</p>' },
  { name: 'non-latin', title: '\u0baf\u0bbf\u0ba4\u0ba9\u0bcd \u2014 \u30ce\u30fc\u30c8 \u2014 \u0645\u0644\u0627\u062d\u0638\u0629', content: '<p>\u0b95\u0bc1\u0bb1\u0bbf\u0baa\u0bcd\u0baa\u0bc1 \u65e5\u672c\u8a9e \u05e2\u05d1\u05e8\u05d9\u05ea \u0395\u03bb\u03bb\u03b7\u03bd\u03b9\u03ba\u03ac</p>' },
  { name: 'composed', title: 'caf\u00e9', content: '<p>\u00c5ngstr\u00f6m</p>' },
  { name: 'decomposed', title: 'cafe\u0301', content: '<p>A\u030angstro\u0308m</p>' },
  { name: 'untrimmed-title', title: '  spaces kept by encryptNote  ', content: '<p></p>' },
  { name: 'tiptap', title: 'Lists and marks', content: '<h2>Heading</h2><ul><li><p><strong>bold</strong> <em>italic</em></p></li></ul><ul data-type="taskList"><li data-type="taskItem" data-checked="true"><label><input type="checkbox" checked="checked"><span></span></label><div><p>done</p></div></li></ul><p><a target="_blank" rel="noopener noreferrer nofollow" href="https://example.invalid/?a=1&amp;b=2">link</a></p>' },
  { name: 'long', title: 'x'.repeat(200), content: `<p>${'lorem ipsum \u00b7 '.repeat(400)}</p>` },
];

// Titles for validateNoteTitle. `null` output means the web refused it.
const TITLES = [
  { name: 'empty', input: '' },
  { name: 'plain', input: 'A title' },
  { name: 'spaces-both-ends', input: '   padded   ' },
  { name: 'only-spaces', input: '     ' },
  { name: 'tabs-and-newlines', input: '\t\n\u000b\u000c\r title \r\n' },
  { name: 'inner-whitespace-kept', input: 'a  \t b' },
  { name: 'no-break-space', input: '\u00a0title\u00a0' },
  { name: 'byte-order-mark', input: '\ufefftitle\ufeff' },
  { name: 'unicode-spaces', input: '\u1680\u2000\u2001\u2002\u2003\u2004\u2005\u2006\u2007\u2008\u2009\u200a\u202f\u205f\u3000title\u3000' },
  { name: 'line-separators', input: '\u2028\u2029title\u2029\u2028' },
  // Not whitespace to JavaScript, so they stay.
  { name: 'next-line-kept', input: '\u0085title\u0085' },
  { name: 'zero-width-space-kept', input: '\u200btitle\u200b' },
  { name: 'mongolian-vowel-separator-kept', input: '\u180etitle\u180e' },
  { name: 'word-joiner-kept', input: '\u2060title\u2060' },
  { name: 'file-separator-kept', input: '\u001ctitle\u001f' },
  { name: 'null-kept', input: '\u0000title\u0000' },
  // A space, then a combining mark: the space goes and the mark stays.
  { name: 'space-before-combining-mark', input: ' \u0301x ' },
  { name: 'combining-mark-before-space', input: 'x\u0301 ' },
  { name: 'html-kept', input: 'a < b & c &amp; <i>x</i>' },
  { name: '200-units', input: 'a'.repeat(200) },
  { name: '201-units', input: 'a'.repeat(201) },
  { name: '200-units-after-trim', input: `  ${'a'.repeat(200)}\n` },
  { name: '201-units-after-trim', input: ` ${'a'.repeat(201)} ` },
  // One emoji is two UTF-16 code units and one Swift Character.
  { name: '100-emoji-200-units', input: '\ud83d\ude00'.repeat(100) },
  { name: '101-emoji-202-units', input: '\ud83d\ude00'.repeat(101) },
  { name: '199-units-plus-emoji', input: `${'a'.repeat(199)}\ud83d\ude00` },
  // One family emoji is 8 UTF-16 code units and one Swift Character.
  { name: '25-families-200-units', input: '\ud83d\udc69\u200d\ud83d\udc69\u200d\ud83d\udc67'.repeat(25) },
  { name: '26-families-208-units', input: '\ud83d\udc69\u200d\ud83d\udc69\u200d\ud83d\udc67'.repeat(26) },
  // 200 code units either way, but 100 or 200 Swift Characters.
  { name: '100-decomposed-200-units', input: 'e\u0301'.repeat(100) },
  { name: '101-decomposed-202-units', input: 'e\u0301'.repeat(101) },
  { name: '200-non-latin', input: '\u0baf'.repeat(200) },
  { name: '201-non-latin', input: '\u0baf'.repeat(201) },
];

async function noteVectors({ encryption, vaultKey, validation }) {
  const master = fakeBytes('note-master', 64);
  const keys = await vaultKey.importMasterKey(master, fakeBytes('note-legacy-salt', 16));

  const encrypted = [];
  for (const { name, title, content } of NOTES) {
    const iv = fakeBytes(`note-iv:${name}`, 12);
    const note = await withFixedRandom([iv], () => encryption.encryptNote(NOTE_ID, USER_ID, title, content, keys));
    const back = await encryption.decryptNote(NOTE_ID, USER_ID, note, keys.encryptionKey);
    assert.deepEqual(back, { title, content });
    encrypted.push({
      name,
      noteId: NOTE_ID,
      userId: USER_ID,
      title,
      content,
      // The exact bytes that were encrypted and hashed.
      plaintextJsonHex: utf8Hex(JSON.stringify({ title, content })),
      ciphertext: note.ciphertext,
      iv: note.iv,
      contentHash: note.contentHash,
      version: note.version,
    });
  }

  // A lone surrogate. JSON.stringify writes it as the escape \ud83d, which Foundation's
  // JSON reader refuses. The contract says such a note is locked on iOS. The strings
  // are given as UTF-16 hex because this file could not be read with them in it.
  const loneSurrogate = [];
  for (const [name, title, content] of [
    ['in-title', 'half an emoji \ud83d', '<p>fine</p>'],
    ['in-content', 'fine', '<p>\udc00 low half first</p>'],
  ]) {
    const iv = fakeBytes(`note-iv:lone-surrogate:${name}`, 12);
    const note = await withFixedRandom([iv], () => encryption.encryptNote(NOTE_ID, USER_ID, title, content, keys));
    const back = await encryption.decryptNote(NOTE_ID, USER_ID, note, keys.encryptionKey);
    assert.deepEqual(back, { title, content });
    loneSurrogate.push({
      name,
      noteId: NOTE_ID,
      userId: USER_ID,
      titleUtf16Hex: utf16Hex(title),
      contentUtf16Hex: utf16Hex(content),
      plaintextJsonHex: utf8Hex(JSON.stringify({ title, content })),
      ciphertext: note.ciphertext,
      iv: note.iv,
      contentHash: note.contentHash,
      version: note.version,
    });
  }

  const titles = TITLES.map(({ name, input }) => {
    let output = null;
    try {
      output = validation.validateNoteTitle(input);
    } catch {
      // Over the limit: the vector records a refusal.
    }
    return { name, input, inputUtf16Length: input.length, output };
  });

  // Content is too large to store here at the limit, so a vector names a unit and a count.
  const contentLengths = [
    { name: 'at-limit', unit: 'a', count: 500000 },
    { name: 'over-limit', unit: 'a', count: 500001 },
    { name: 'emoji-at-limit', unit: '\ud83d\ude00', count: 250000 },
    { name: 'emoji-over-limit', unit: '\ud83d\ude00', count: 250001 },
    { name: 'empty', unit: 'a', count: 0 },
  ].map(({ name, unit, count }) => {
    const content = unit.repeat(count);
    let accepted = true;
    try {
      validation.validateNoteContentLength(content);
    } catch {
      accepted = false;
    }
    return { name, unit, count, utf16Length: content.length, accepted };
  });

  return {
    masterKeyHex: hex(master),
    maxTitleUtf16Length: validation.MAX_NOTE_TITLE_LENGTH,
    maxContentUtf16Length: validation.MAX_NOTE_CONTENT_LENGTH,
    encrypted,
    loneSurrogate,
    titles,
    contentLengths,
  };
}

// ---------------------------------------------------------------------------
// Output
// ---------------------------------------------------------------------------

/** JSON with every character outside printable ASCII escaped, so no tool re-encodes or normalises it. */
function toAsciiJson(value) {
  const json = JSON.stringify(value, null, 2);
  return `${json.replace(/[\u007f-\uffff]/g, (ch) => `\\u${ch.charCodeAt(0).toString(16).padStart(4, '0')}`)}\n`;
}

export async function buildWebVectors(root = process.cwd()) {
  const { modules, close } = await loadWebModules(root);
  try {
    const { encryption } = modules;
    return {
      about: [
        'Golden vectors written by the web code. Do not edit: run node scripts/crypto-vectors.mjs.',
        'Every passphrase, key, salt, IV and id in this file is fake.',
      ],
      parameters: {
        argon2: { ...encryption.ARGON2_PARAMS, memorySizeUnit: 'KiB', kekHashLength: modules.vaultKey.KEK_ARGON2_PARAMS.hashLength },
        encryptionVersion: encryption.ENCRYPTION_VERSION,
        keyCheckFormat: encryption.KEY_CHECK_VERSION,
      },
      wireFormat: wireFormatVectors(modules),
      keys: await keyVectors(modules),
      keyChecks: await keyCheckVectors(modules),
      notes: await noteVectors(modules),
    };
  } finally {
    await close();
  }
}

if (process.argv[1] && import.meta.url === pathToFileURL(resolve(process.argv[1])).href) {
  const outputFile = resolve(process.cwd(), OUTPUT_PATH);
  const fresh = toAsciiJson(await buildWebVectors());
  if (process.argv.includes('--check')) {
    let committed = '';
    try {
      committed = readFileSync(outputFile, 'utf8');
    } catch {
      // Missing counts as stale.
    }
    if (committed !== fresh) {
      console.error(`${OUTPUT_PATH} is stale. Run: node scripts/crypto-vectors.mjs`);
      process.exit(1);
    }
    console.log(`${OUTPUT_PATH} is current`);
  } else {
    writeFileSync(outputFile, fresh);
    console.log(`Wrote ${OUTPUT_PATH}`);
  }
}
