// Golden vectors for the iPhone and Android apps, written by the web code.
//
//   node scripts/crypto-vectors.mjs           writes the file
//   node scripts/crypto-vectors.mjs --check   fails if the committed file is stale
//
// The Swift tests in ios/YidhanCore and the Kotlin tests in android/core decrypt and
// re-derive the vectors, so both crypto cores must produce the same bytes as src/lib/. The
// contract is "The encryption contract" in docs/reference/client-contract.md. The other
// direction is swift-vectors.json and kotlin-vectors.json, written by those tests and read
// by swiftVectors.test.ts and kotlinVectors.test.ts in src/lib/__tests__/.
//
// Every secret here is fake: passphrases, keys, salts, IVs and ids are made up in this
// file. Nothing is read from an account, an .env file or the network.
//
// The web functions draw their salts and IVs from crypto.getRandomValues. To get the
// same file on every run, this script swaps that one function for a queue of fixed
// bytes while a web function runs, then puts the real one back. No production code is
// changed for it.
//
// The vault procedures (unlock, migration, setup, recovery kit, re-wrap) are the web's
// own service functions, run against a fake account held in this file. They import
// src/lib/supabase.ts, which this script swaps for that fake when it loads the modules,
// and they read the clock, which is fixed the same way as the random bytes. Each vector
// records the random bytes drawn and the exact metadata written, so the Swift port can
// be given the same bytes and must write the same patch.
//
// Letters (share links) and backups (session 165-3) are made by the web's own
// createNoteShare and createEncryptedBackup. createNoteShare writes a note_shares row;
// the fake records the row instead. The slug is generateSlug from ShareModal.tsx, a
// function the component does not export: this script reads its source text and runs
// that, and stops if the text is not found.

import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { readFileSync, writeFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { pathToFileURL } from 'node:url';
import { isDeepStrictEqual } from 'node:util';

const OUTPUT_PATH = 'tests/contract-fixtures/web-vectors.json';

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

/** Run `fn` with `new Date()` and `Date.now()` fixed at `iso`. */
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
// A fake account
// ---------------------------------------------------------------------------

// What the service procedures see as `supabase`: one signed-in user and that user's
// `account_vaults` row. A write replaces the whole row; the vectors record the top-level
// fields it changed, so a case still shows what a procedure touches and nothing else.
const fakeAccount = { user: null, row: null, store: null, writes: [] };

const fakeSupabase = {
  auth: {
    getUser: async () => ({ data: { user: fakeAccount.user ? structuredClone(fakeAccount.user) : null }, error: null }),
    // No session: the marker a setup leaves for old clients is not written here.
    getSession: async () => ({ data: { session: null }, error: null }),
  },
};

function writeRow(data, revision) {
  const before = fakeAccount.row?.data;
  for (const key of Object.keys(before ?? {})) assert.ok(key in data, `a write dropped ${key}`);
  let fields = Object.keys(data).filter((key) => !isDeepStrictEqual(data[key], before?.[key]));
  if (before) {
    // The phone apps still send an update as a merge of named fields. This list is what their
    // tests compare with: the vault first, and a key check always with its version.
    const keyCheck = ['encryption_key_check', 'encryption_key_check_iv', 'encryption_key_check_version'];
    fields = [...fields.filter((key) => !keyCheck.includes(key)), ...(fields.some((key) => keyCheck.includes(key)) ? keyCheck : [])];
  }
  fakeAccount.writes.push(structuredClone(Object.fromEntries(fields.map((key) => [key, data[key]]))));
  fakeAccount.row = { data: structuredClone(data), revision };
  return { data: { user_id: fakeAccount.user.id, ...structuredClone(fakeAccount.row) }, error: null };
}

const fakeVaultTable = {
  select: () => ({
    eq: (_column, userId) => ({
      maybeSingle: async () => ({ data: userId === fakeAccount.user.id ? structuredClone(fakeAccount.row) : null, error: null }),
    }),
  }),
  insert: ({ data }) => ({
    select: () => ({
      single: async () => {
        assert.equal(fakeAccount.row, null, 'setup must not run over an existing row');
        return writeRow(data, 1);
      },
    }),
  }),
  update: ({ data, revision }) => ({
    eq: (_userColumn, userId) => ({
      eq: (_revisionColumn, expected) => ({
        select: () => ({
          maybeSingle: async () => {
            assert.equal(userId, fakeAccount.user.id);
            assert.equal(expected, fakeAccount.row.revision, 'the vectors have no second writer');
            assert.equal(revision, expected + 1);
            return writeRow(data, revision);
          },
        }),
      }),
    }),
  }),
};

// The note_shares calls createNoteShare makes: look for a row (there is none), insert,
// read the row back. Each inserted row is recorded.
const fakeShares = { inserted: [] };
fakeSupabase.from = (table) => {
  if (table === 'account_vaults') return fakeVaultTable;
  assert.equal(table, 'note_shares', 'the vectors fake only account_vaults and note_shares');
  let row = null;
  const chain = {
    select: () => chain,
    eq: () => chain,
    maybeSingle: async () => ({ data: null, error: null }),
    insert: (inserted) => {
      row = structuredClone(inserted);
      fakeShares.inserted.push(structuredClone(inserted));
      return chain;
    },
    single: async () => ({
      data: { id: 'fake-share-row', user_id: USER_ID, created_at: '2026-12-13T00:00:00.000Z', revoked_at: null, ...row },
      error: null,
    }),
  };
  return chain;
};

/** Set by main, once the web modules have loaded. */
let createVaultStore;

/** With a key, `metadata` is the account's row. Without one, it is all `user_metadata`. */
function signIn(userId, metadata) {
  const isSetUp = Boolean(metadata.encryption_salt);
  fakeAccount.user = { id: userId, user_metadata: isSetUp ? {} : structuredClone(metadata) };
  fakeAccount.row = isSetUp ? { data: structuredClone(metadata), revision: 1 } : null;
  fakeAccount.writes = [];
  fakeAccount.store = createVaultStore();
  fakeAccount.store.open(structuredClone(fakeAccount.user));
}

const storedMetadata = () => structuredClone({ ...fakeAccount.user.user_metadata, ...fakeAccount.row?.data });
const recordedWrites = () => structuredClone(fakeAccount.writes);

/** Wait until `done()` is true, for the writes the web starts and does not await. */
async function waitFor(done, what) {
  for (let i = 0; i < 400; i++) {
    if (done()) return;
    await new Promise((resolveTimer) => setTimeout(resolveTimer, 5));
  }
  assert.fail(`timed out waiting for ${what}`);
}

// ---------------------------------------------------------------------------
// The web code
// ---------------------------------------------------------------------------

// CI runs Node 20, which has no `navigator`. The vault code asks it whether it is online.
globalThis.navigator ??= { onLine: true };

const FAKE_SUPABASE_MODULE = '\0yidhan-vectors-fake-supabase';
const FAKE_SANITIZE_MODULE = '\0yidhan-vectors-fake-sanitize';

async function loadWebModules(root) {
  const { createServer, normalizePath } = await import('vite');
  const supabaseModule = normalizePath(resolve(root, 'src/lib/supabase.ts'));
  // exportImport.ts imports the sanitizer, which needs a DOM to load. The account export
  // never calls it, so it is replaced by a stub that throws if it is called.
  const sanitizeModule = normalizePath(resolve(root, 'src/utils/sanitize.ts'));
  const server = await createServer({
    root,
    configFile: false,
    logLevel: 'error',
    appType: 'custom',
    // No listener, no websocket, no file watcher: this only compiles and runs modules.
    server: { middlewareMode: true, hmr: false, ws: false, watch: null },
    optimizeDeps: { noDiscovery: true, include: [] },
    plugins: [
      {
        // src/lib/supabase.ts needs a project URL and makes a network client. The
        // service procedures get the fake account above in its place. Nothing in src/
        // is changed for this.
        name: 'yidhan-vectors-fake-supabase',
        enforce: 'pre',
        async resolveId(source, importer) {
          if (!importer) return null;
          const resolved = await this.resolve(source, importer, { skipSelf: true });
          if (resolved?.id === supabaseModule) return FAKE_SUPABASE_MODULE;
          if (resolved?.id === sanitizeModule) return FAKE_SANITIZE_MODULE;
          return null;
        },
        load(id) {
          if (id === FAKE_SUPABASE_MODULE) return 'export const supabase = globalThis.__yidhanVectorSupabase;';
          if (id === FAKE_SANITIZE_MODULE) {
            return "export function sanitizeHtml() { throw new Error('the vectors do not sanitize'); }";
          }
          return null;
        },
      },
    ],
  });
  globalThis.__yidhanVectorSupabase = fakeSupabase;
  const modules = {
    encryption: await server.ssrLoadModule('/src/lib/encryption.ts'),
    vaultKey: await server.ssrLoadModule('/src/lib/vaultKey.ts'),
    vaultMetadata: await server.ssrLoadModule('/src/lib/vaultMetadata.ts'),
    validation: await server.ssrLoadModule('/src/utils/validation.ts'),
    recoveryKey: await server.ssrLoadModule('/src/lib/recoveryKey.ts'),
    recoveryKeyFormat: await server.ssrLoadModule('/src/lib/recoveryKeyFormat.ts'),
    passphrasePolicy: await server.ssrLoadModule('/src/utils/passphrasePolicy.ts'),
    vaultUnlock: await server.ssrLoadModule('/src/services/vaultUnlock.ts'),
    accountSetup: await server.ssrLoadModule('/src/services/accountSetup.ts'),
    recoveryKit: await server.ssrLoadModule('/src/services/recoveryKit.ts'),
    vaultStore: await server.ssrLoadModule('/src/services/vaultStore.ts'),
    notes: await server.ssrLoadModule('/src/services/notes.ts'),
    shareRoute: await server.ssrLoadModule('/src/utils/shareRoute.ts'),
    base64: await server.ssrLoadModule('/src/lib/base64.ts'),
    argon2: await server.ssrLoadModule('/src/lib/argon2.ts'),
    encryptedBackup: await server.ssrLoadModule('/src/utils/encryptedBackup.ts'),
    exportImport: await server.ssrLoadModule('/src/utils/exportImport.ts'),
    shareSlug: await loadShareSlug(root),
  };
  return { modules, close: () => server.close() };
}

/**
 * generateSlug and the link template from ShareModal.tsx. The component exports
 * neither, so the function's source text is cut out of the file and run. The script
 * stops if the function or the template is not where it was, rather than vectoring a
 * guess.
 */
async function loadShareSlug(root) {
  const { transformWithEsbuild } = await import('vite');
  const source = readFileSync(resolve(root, 'src/components/ShareModal.tsx'), 'utf8');
  const match = source.match(/^function generateSlug\(title: string\): string \{\n[\s\S]*?\n\}\n/m);
  assert.ok(match, 'generateSlug was not found in ShareModal.tsx; update the vector script');
  const template = '`${window.location.origin}/s/${token}${slug}#k=${toBase64Url(shareKey)}`';
  assert.ok(source.includes(template), 'the share link template in ShareModal.tsx changed; update the vector script');
  assert.ok(source.includes("const slug = includeSlug ? `/${generateSlug(note.title)}` : '';"), 'the slug rule in ShareModal.tsx changed');
  const { code } = await transformWithEsbuild(`${match[0]}\nexport { generateSlug };\n`, 'generateSlug.ts');
  const module = await import(`data:text/javascript,${encodeURIComponent(code)}`);
  return {
    generateSlug: module.generateSlug,
    // buildShareUrl, with the same template.
    buildShareUrl: (origin, token, slugTitle, shareKey, toBase64Url) => {
      const slug = slugTitle === null ? '' : `/${module.generateSlug(slugTitle)}`;
      return `${origin}/s/${token}${slug}#k=${toBase64Url(shareKey)}`;
    },
  };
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

  // Half an emoji, which a text field can hand over. TextEncoder writes it as U+FFFD; the
  // JVM's own encoder writes "?". The strings are given as UTF-16 hex because this file
  // could not be read with them in it.
  const unpairedSurrogate = [];
  const surrogateSalt = fakeBytes('legacy-salt:unpaired-surrogate', 16);
  for (const [name, passphrase] of [
    ['high-half', 'fake \ud83d passphrase'],
    ['low-half', 'fake \udd11 passphrase'],
    ['halves-swapped', 'fake passphrase \udd11\ud83d'],
  ]) {
    const keys = await encryption.deriveKeys(passphrase, surrogateSalt);
    unpairedSurrogate.push({
      name,
      passphraseUtf16Hex: utf16Hex(passphrase),
      passphraseUtf8Hex: hex(new TextEncoder().encode(passphrase)),
      salt: encryption.toBase64(surrogateSalt),
      encryptionKeyHex: hex(keys.rawEncryptionKey),
      hashKeyHex: hex(keys.rawHashKey),
    });
  }
  // The recorded bytes are what was derived from, not only what TextEncoder would write.
  const replaced = await encryption.deriveKeys('fake \ufffd passphrase', surrogateSalt);
  assert.equal(unpairedSurrogate[0].encryptionKeyHex, hex(replaced.rawEncryptionKey));

  return { legacy, kek, vaultWrap, unpairedSurrogate };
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
  // encryptNote replaces it since 2026-12-26, so these are sealed here, as older web
  // versions did: accounts still hold such notes.
  const loneSurrogate = [];
  for (const [name, title, content] of [
    ['in-title', 'half an emoji \ud83d', '<p>fine</p>'],
    ['in-content', 'fine', '<p>\udc00 low half first</p>'],
  ]) {
    const iv = fakeBytes(`note-iv:lone-surrogate:${name}`, 12);
    const plaintext = new TextEncoder().encode(JSON.stringify({ title, content }));
    const additionalData = new TextEncoder().encode(`${NOTE_ID}:${USER_ID}`);
    const sealed = await crypto.subtle.encrypt({ name: 'AES-GCM', iv, additionalData }, keys.encryptionKey, plaintext);
    const note = {
      ciphertext: encryption.toBase64(new Uint8Array(sealed)),
      iv: encryption.toBase64(iv),
      contentHash: await encryption.computeContentHash(title, content, keys.hashKey),
      version: encryption.ENCRYPTION_VERSION,
    };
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
// Recovery key text
// ---------------------------------------------------------------------------

function recoveryKeyTextVectors({ recoveryKeyFormat }) {
  const { formatRecoveryKey, parseRecoveryKey } = recoveryKeyFormat;

  const format = [
    ['zeros', new Uint8Array(32)],
    ['all-ones', new Uint8Array(32).fill(0xff)],
    ['counting', Uint8Array.from({ length: 32 }, (_, i) => i)],
    ...[1, 2, 3, 4].map((n) => [`fake-${n}`, fakeBytes(`recovery-key-text:${n}`, 32)]),
  ].map(([name, bytes]) => {
    const text = formatRecoveryKey(bytes);
    assert.equal(hex(parseRecoveryKey(text)), hex(bytes));
    return { name, bytesHex: hex(bytes), text };
  });

  // A made-up key whose text holds O, I and B (read from 0, 1 and 8), and S, SS and FI
  // (which toUpperCase makes out of three non-ASCII letters). It ends in Q, whose four
  // spare bits are zero.
  const canonical = 'OBIW-AN2K-FISH-BOSS-SIOB-7A3Q-ZZ5T-MNOP-QRST-UVWX-YZ23-4567-ABCQ';
  assert.equal(formatRecoveryKey(parseRecoveryKey(canonical)), canonical);
  const groups = canonical.split('-');
  const bare = groups.join('');

  const parseInputs = [
    ['canonical', canonical],
    ['lowercase', canonical.toLowerCase()],
    ['mixed-case', canonical.replace(/[A-M]/g, (ch) => ch.toLowerCase())],
    ['no-hyphens', bare],
    ['no-hyphens-lowercase', bare.toLowerCase()],
    ['spaces-for-hyphens', groups.join(' ')],
    ['padded', `  ${canonical}  \n`],
    ['tabs-and-newlines', groups.join('\t\n\r\n')],
    ['vertical-tab-and-form-feed', groups.join('\u000b\u000c')],
    ['unicode-spaces', groups.join('       　﻿')],
    ['double-hyphens', groups.join('--')],
    ['hyphens-and-spaces', groups.join(' - ')],
    ['a-space-between-every-character', [...bare].join(' ')],
    ['leading-and-trailing-hyphens', `-${canonical}-`],
    ['digits-for-letters', canonical.replace(/O/g, '0').replace(/I/g, '1').replace(/B/g, '8')],
    ['digits-for-letters-lowercase', canonical.toLowerCase().replace(/o/g, '0').replace(/i/g, '1').replace(/b/g, '8')],
    // toUpperCase turns these into ASCII letters, so the web reads them.
    ['dotless-i', canonical.toLowerCase().replace(/i/g, 'ı')],
    ['long-s', canonical.toLowerCase().replace('s', 'ſ')],
    ['sharp-s-for-ss', canonical.toLowerCase().replace('ss', 'ß')],
    ['fi-ligature', canonical.toLowerCase().replace('fi', 'ﬁ')],
    // A typo that stays inside the alphabet is a different key, not a refusal.
    ['one-wrong-letter', `P${canonical.slice(1)}`],
    ['two-letters-swapped', `BO${canonical.slice(2)}`],
    // Refused from here on.
    ['empty', ''],
    ['only-separators', ' - - \n'],
    ['one-character-short', bare.slice(0, 51)],
    ['one-character-long', `${bare}A`],
    ['one-group-short', groups.slice(0, 12).join('-')],
    ['twice', `${canonical} ${canonical}`],
    ['digit-9', canonical.replace('W', '9')],
    ['punctuation', canonical.replace('W', '!')],
    ['base64-padding', `${bare.slice(0, 51)}=`],
    ['accented-letter', canonical.replace('A', 'É')],
    ['dotted-capital-i', canonical.replace('I', 'İ')],
    ['kelvin-sign', canonical.replace('K', 'K')],
    ['fullwidth-letter', canonical.replace('O', 'Ｏ')],
    ['en-dashes', groups.join('–')],
    ['em-dashes', groups.join('—')],
    ['non-breaking-hyphens', groups.join('‑')],
    ['underscores', groups.join('_')],
    ['dots', groups.join('.')],
    ['zero-width-spaces', groups.join('​')],
    ['next-line-characters', groups.join('\u0085')],
    // One character outside the BMP is two UTF-16 code units: 53 here, then 52.
    ['astral-letter', canonical.replace('W', '𝐖')],
    ['astral-letter-at-52-units', `${bare.slice(0, 50)}𝐖`],
    // The last character's four spare bits must be zero. Q is 16; R is 17; B is 1.
    ['tail-bit-set-r', `${canonical.slice(0, -1)}R`],
    ['tail-bit-set-b', `${canonical.slice(0, -1)}B`],
    ['tail-bits-set-7', `${canonical.slice(0, -1)}7`],
    // 8 is read as B, so it fails the same way.
    ['tail-bit-set-8', `${canonical.slice(0, -1)}8`],
  ];
  const parse = parseInputs.map(([name, input]) => {
    const parsed = parseRecoveryKey(input);
    return { name, input, bytesHex: parsed ? hex(parsed) : null };
  });
  assert.ok(parse.filter((entry) => entry.bytesHex === hex(parseRecoveryKey(canonical))).length >= 20);
  assert.ok(parse.filter((entry) => entry.bytesHex === null).length >= 20);

  return { byteCount: recoveryKeyFormat.RECOVERY_KEY_BYTES, canonical, format, parse };
}

// ---------------------------------------------------------------------------
// Passphrase policy
// ---------------------------------------------------------------------------

function passphrasePolicyVectors({ passphrasePolicy }) {
  const classes = {
    lower: 'a',
    'lower-other': 'a ',
    'lower-upper': 'aB',
    'lower-digit': 'a1',
    'upper-digit-other': 'B1!',
    'lower-upper-digit': 'aB1',
    'all-four': 'aB1 ',
  };
  const inputs = [['empty', ''], ['one-character', 'a']];
  for (const length of [11, 12, 15, 16, 19, 20, 40]) {
    for (const [name, unit] of Object.entries(classes)) {
      inputs.push([`${length}-${name}`, unit.repeat(length).slice(0, length - unit.length) + unit]);
    }
  }
  inputs.push(
    ['12-digits', '123456789012'],
    ['12-uppercase', 'ABCDEFGHIJKL'],
    ['12-symbols', '!@#$%^&*()_+'],
    ['12-spaces', ' '.repeat(12)],
    ['words', 'fake correct horse battery'],
    ['untrimmed', '  fake pass  '],
    ['nul-character', `${'a'.repeat(11)}\u0000`],
    // One emoji is two UTF-16 code units and one Swift Character.
    ['6-emoji-12-units', '😀'.repeat(6)],
    ['5-emoji-and-a-letter-11-units', `a${'😀'.repeat(5)}`],
    ['6-letters-3-emoji-12-units', `aaaaaa${'😀'.repeat(3)}`],
    ['5-letters-3-emoji-11-units', `aaaaa${'😀'.repeat(3)}`],
    // One family emoji is 8 code units and one Swift Character.
    ['family-emoji-and-4-letters-12-units', '👩‍👩‍👧abcd'],
    ['family-emoji-and-3-letters-11-units', '👩‍👩‍👧abc'],
    // e with a combining accent is 2 code units and one Swift Character.
    ['6-decomposed-12-units', 'é'.repeat(6)],
    ['6-composed-6-units', 'é'.repeat(6)],
    ['12-composed', 'é'.repeat(12)],
    ['11-composed-and-a-letter', `${'é'.repeat(11)}a`],
    // Non-Latin letters are "other" to the web's ASCII classes.
    ['12-non-latin', 'ய'.repeat(12)],
    ['11-non-latin-and-a-digit', `${'ய'.repeat(11)}1`],
    ['11-non-latin', 'ய'.repeat(11)],
    ['12-non-latin-uppercase', 'Α'.repeat(12)],
    // Full-width digits are not \d.
    ['12-fullwidth-digits', '１'.repeat(12)],
    ['11-fullwidth-digits-and-a-digit', `${'１'.repeat(11)}1`]
  );

  const cases = inputs.map(([name, passphrase]) => ({
    name,
    passphrase,
    utf16Length: passphrase.length,
    strength: passphrasePolicy.evaluatePassphraseStrength(passphrase),
    error: passphrasePolicy.validatePassphrasePolicy(passphrase),
  }));
  assert.ok(cases.some((entry) => entry.error === null));
  assert.equal(new Set(cases.map((entry) => entry.error)).size >= 3, true);
  return { minimumLength: passphrasePolicy.MIN_PASSPHRASE_LENGTH, cases };
}

// ---------------------------------------------------------------------------
// The vault: reading it, unlocking, and every write
// ---------------------------------------------------------------------------

/** Every way `user_metadata.vault` and `vault.recoveryWrap` can read. */
function metadataClassVectors({ encryption, vaultMetadata }, validVault, validRecoveryWrap) {
  const b64 = (label, count) => encryption.toBase64(fakeBytes(`metadata-class:${label}`, count));
  const without = (object, key) => {
    const copy = structuredClone(object);
    delete copy[key];
    return copy;
  };
  const unpadded = (value) => value.replace(/=+$/, '');

  const vaultCases = [
    { name: 'absent', present: false },
    { name: 'null', raw: null },
    { name: 'valid', raw: validVault },
    { name: 'valid-with-recovery-wrap', raw: { ...validVault, recoveryWrap: validRecoveryWrap } },
    { name: 'valid-with-unknown-fields', raw: { ...validVault, futureField: { n: 1 }, anotherOne: [1, 'two', null] } },
    { name: 'valid-with-unsupported-recovery-wrap', raw: { ...validVault, recoveryWrap: { ...validRecoveryWrap, version: 2 } } },
    { name: 'valid-with-malformed-recovery-wrap', raw: { ...validVault, recoveryWrap: { version: 1 } } },
    { name: 'valid-with-null-recovery-wrap', raw: { ...validVault, recoveryWrap: null } },
    { name: 'valid-with-string-recovery-wrap', raw: { ...validVault, recoveryWrap: 'x' } },
    { name: 'valid-later-versions', raw: { ...validVault, wrapVersion: 7, keyCheckVersion: 9 } },
    { name: 'valid-unpadded-base64', raw: { ...validVault, kekSalt: unpadded(validVault.kekSalt), wrappedKey: unpadded(validVault.wrappedKey) } },
    { name: 'valid-base64-with-whitespace', raw: { ...validVault, wrapIv: ` ${validVault.wrapIv.slice(0, 8)}\n${validVault.wrapIv.slice(8)} ` } },
    { name: 'valid-one-byte-key-check', raw: { ...validVault, keyCheck: 'AA==' } },
    { name: 'valid-any-migrated-at-text', raw: { ...validVault, migratedAt: 'not a date' } },
    // Not an object.
    { name: 'string', raw: 'vault' },
    { name: 'empty-string', raw: '' },
    { name: 'number', raw: 1 },
    { name: 'zero', raw: 0 },
    { name: 'true', raw: true },
    { name: 'false', raw: false },
    { name: 'array', raw: [validVault] },
    { name: 'empty-array', raw: [] },
    // A version this build does not know.
    { name: 'empty-object', raw: {} },
    { name: 'version-missing', raw: without(validVault, 'version') },
    { name: 'version-2', raw: { ...validVault, version: 2 } },
    { name: 'version-0', raw: { ...validVault, version: 0 } },
    { name: 'version-string-1', raw: { ...validVault, version: '1' } },
    { name: 'version-null', raw: { ...validVault, version: null } },
    { name: 'version-true', raw: { ...validVault, version: true } },
    { name: 'version-fraction', raw: { ...validVault, version: 1.5 } },
    { name: 'version-2-and-nothing-else', raw: { version: 2 } },
    // Version 1, but not complete.
    { name: 'version-1-and-nothing-else', raw: { version: 1 } },
    ...['wrapVersion', 'kekSalt', 'wrappedKey', 'wrapIv', 'keyCheck', 'keyCheckIv', 'keyCheckVersion', 'migratedAt'].flatMap((field) => [
      { name: `${field}-missing`, raw: without(validVault, field) },
      { name: `${field}-null`, raw: { ...validVault, [field]: null } },
      { name: `${field}-wrong-type`, raw: { ...validVault, [field]: typeof validVault[field] === 'number' ? String(validVault[field]) : 12 } },
    ]),
    ...['wrapVersion', 'keyCheckVersion'].flatMap((field) => [
      { name: `${field}-zero`, raw: { ...validVault, [field]: 0 } },
      { name: `${field}-negative`, raw: { ...validVault, [field]: -1 } },
      { name: `${field}-fraction`, raw: { ...validVault, [field]: 1.5 } },
      { name: `${field}-true`, raw: { ...validVault, [field]: true } },
    ]),
    { name: 'kekSalt-15-bytes', raw: { ...validVault, kekSalt: b64('kek-salt-15', 15) } },
    { name: 'kekSalt-17-bytes', raw: { ...validVault, kekSalt: b64('kek-salt-17', 17) } },
    { name: 'kekSalt-empty', raw: { ...validVault, kekSalt: '' } },
    { name: 'kekSalt-not-base64', raw: { ...validVault, kekSalt: '!!!!!!!!!!!!!!!!!!!!!!!!' } },
    { name: 'kekSalt-base64url', raw: { ...validVault, kekSalt: '-_-_-_-_-_-_-_-_-_-_-g==' } },
    { name: 'wrappedKey-79-bytes', raw: { ...validVault, wrappedKey: b64('wrapped-79', 79) } },
    { name: 'wrappedKey-81-bytes', raw: { ...validVault, wrappedKey: b64('wrapped-81', 81) } },
    { name: 'wrappedKey-64-bytes-no-tag', raw: { ...validVault, wrappedKey: b64('wrapped-64', 64) } },
    { name: 'wrappedKey-92-bytes-nonce-in-front', raw: { ...validVault, wrappedKey: b64('wrapped-92', 92) } },
    { name: 'wrappedKey-empty', raw: { ...validVault, wrappedKey: '' } },
    { name: 'wrapIv-11-bytes', raw: { ...validVault, wrapIv: b64('wrap-iv-11', 11) } },
    { name: 'wrapIv-13-bytes', raw: { ...validVault, wrapIv: b64('wrap-iv-13', 13) } },
    { name: 'wrapIv-16-bytes', raw: { ...validVault, wrapIv: b64('wrap-iv-16', 16) } },
    { name: 'keyCheck-empty', raw: { ...validVault, keyCheck: '' } },
    { name: 'keyCheck-only-whitespace', raw: { ...validVault, keyCheck: '  ' } },
    { name: 'keyCheck-not-base64', raw: { ...validVault, keyCheck: 'not base64!' } },
    { name: 'keyCheckIv-11-bytes', raw: { ...validVault, keyCheckIv: b64('key-check-iv-11', 11) } },
    { name: 'keyCheckIv-empty', raw: { ...validVault, keyCheckIv: '' } },
    { name: 'migratedAt-empty', raw: { ...validVault, migratedAt: '' } },
  ].map((entry) => {
    const present = entry.present !== false;
    const read = vaultMetadata.readVaultMetadata(present ? entry.raw : undefined);
    const isObject = present && entry.raw !== null && typeof entry.raw === 'object' && !Array.isArray(entry.raw);
    return {
      name: entry.name,
      present,
      ...(present ? { raw: entry.raw } : {}),
      status: read.status,
      // What `readRecoveryWrap(raw.recoveryWrap)` says, whatever the vault's own status.
      recoveryWrapStatus: isObject ? vaultMetadata.readRecoveryWrap(entry.raw.recoveryWrap).status : null,
      // Whether the typed vault carries a recovery wrap: only a valid one.
      hasRecoveryWrap: read.status === 'valid' ? read.vault.recoveryWrap !== undefined : null,
      wrapVersion: read.status === 'valid' ? read.vault.wrapVersion : null,
      keyCheckVersion: read.status === 'valid' ? read.vault.keyCheckVersion : null,
    };
  });

  const recoveryCases = [
    { name: 'absent', present: false },
    { name: 'null', raw: null },
    { name: 'valid', raw: validRecoveryWrap },
    { name: 'valid-with-unknown-fields', raw: { ...validRecoveryWrap, hint: 'kept' } },
    { name: 'valid-later-version', raw: { ...validRecoveryWrap, recoveryVersion: 4 } },
    { name: 'valid-empty-created-at', raw: { ...validRecoveryWrap, createdAt: '' } },
    { name: 'string', raw: 'wrap' },
    { name: 'number', raw: 1 },
    { name: 'true', raw: true },
    { name: 'array', raw: [validRecoveryWrap] },
    { name: 'empty-object', raw: {} },
    { name: 'version-2', raw: { ...validRecoveryWrap, version: 2 } },
    { name: 'version-string-1', raw: { ...validRecoveryWrap, version: '1' } },
    { name: 'version-missing', raw: without(validRecoveryWrap, 'version') },
    { name: 'version-1-and-nothing-else', raw: { version: 1 } },
    ...['recoveryVersion', 'wrappedKey', 'wrapIv', 'createdAt'].flatMap((field) => [
      { name: `${field}-missing`, raw: without(validRecoveryWrap, field) },
      { name: `${field}-null`, raw: { ...validRecoveryWrap, [field]: null } },
      { name: `${field}-wrong-type`, raw: { ...validRecoveryWrap, [field]: typeof validRecoveryWrap[field] === 'number' ? String(validRecoveryWrap[field]) : 12 } },
    ]),
    { name: 'recoveryVersion-zero', raw: { ...validRecoveryWrap, recoveryVersion: 0 } },
    { name: 'recoveryVersion-fraction', raw: { ...validRecoveryWrap, recoveryVersion: 1.5 } },
    { name: 'wrappedKey-79-bytes', raw: { ...validRecoveryWrap, wrappedKey: b64('recovery-wrapped-79', 79) } },
    { name: 'wrappedKey-81-bytes', raw: { ...validRecoveryWrap, wrappedKey: b64('recovery-wrapped-81', 81) } },
    { name: 'wrapIv-11-bytes', raw: { ...validRecoveryWrap, wrapIv: b64('recovery-iv-11', 11) } },
    { name: 'wrapIv-13-bytes', raw: { ...validRecoveryWrap, wrapIv: b64('recovery-iv-13', 13) } },
  ].map((entry) => {
    const present = entry.present !== false;
    const read = vaultMetadata.readRecoveryWrap(present ? entry.raw : undefined);
    return {
      name: entry.name,
      present,
      ...(present ? { raw: entry.raw } : {}),
      status: read.status,
      recoveryVersion: read.status === 'valid' ? read.recoveryWrap.recoveryVersion : null,
    };
  });

  for (const status of ['absent', 'valid', 'unsupported', 'malformed']) {
    assert.ok(vaultCases.some((entry) => entry.status === status), `no vault case reads as ${status}`);
    assert.ok(recoveryCases.some((entry) => entry.status === status), `no recovery wrap case reads as ${status}`);
  }
  return { vault: vaultCases, recoveryWrap: recoveryCases };
}

async function vaultVectors(modules) {
  const { encryption, vaultKey, vaultMetadata, vaultUnlock, accountSetup, recoveryKit } = modules;
  const b64 = encryption.toBase64;
  const random = (label, count) => fakeBytes(`vault-flow:${label}`, count);

  const passphrase = 'fake vault passphrase 01';
  const wrongPassphrase = 'fake vault passphrase 02';
  const newPassphrase = 'Fake new passphrase 03';
  const setupPassphrase = 'fake setup passphrase 04';

  const procedures = [];
  const accounts = [];

  /**
   * Unlock attempts against one account, each from a fresh sign-in. `random` and
   * `expectWrites` cover the key-check upgrade, which the web starts without awaiting.
   */
  async function account(name, userId, metadata, attempts) {
    const results = [];
    for (const { passphrase: typed, random: chunks = [], expectWrites = 0 } of attempts) {
      signIn(userId, metadata);
      let outcome;
      if (!metadata.encryption_salt) {
        // EncryptionContext.unlockWithPassphrase refuses before it calls
        // passphraseUnlock: "Encryption is not set up for this account."
        outcome = { result: 'not-set-up' };
      } else {
        await withFixedRandom(chunks, async () => {
          try {
            const unlocked = await vaultUnlock.passphraseUnlock({
              passphrase: typed,
              salt: encryption.fromBase64(metadata.encryption_salt),
              userId,
              metadata: structuredClone(metadata),
              store: fakeAccount.store,
            });
            outcome = unlocked
              ? {
                  result: 'unlocked',
                  masterKeyHex: hex(vaultKey.copyMasterKey(unlocked.keys)),
                  hasMigration: unlocked.migration !== null,
                  offerRecoveryKey: unlocked.offerRecoveryKey,
                }
              : { result: 'wrong' };
          } catch (err) {
            outcome = { result: 'error', error: err.message };
          }
          await waitFor(() => fakeAccount.writes.length >= expectWrites, `${name}: the key-check upgrade`);
          // Long enough for a write nobody expected to show up.
          await new Promise((resolveTimer) => setTimeout(resolveTimer, 25));
        });
      }
      assert.equal(fakeAccount.writes.length, expectWrites, `${name}: unexpected number of writes`);
      results.push({ passphrase: typed, passphraseUtf8Hex: utf8Hex(typed), ...outcome, writes: recordedWrites() });
    }
    accounts.push({ name, userId, metadata: structuredClone(metadata), attempts: results });
    return results;
  }

  // -- An account that has not migrated: the legacy fields only. ------------------
  const legacySalt = random('legacy-salt', 16);
  const legacyKeys = await encryption.deriveKeys(passphrase, legacySalt);
  const master = vaultKey.copyMasterKey(legacyKeys);
  const masterKeyHex = hex(master);
  const legacyCheck = await withFixedRandom([random('legacy-key-check-iv', 12)], () =>
    encryption.createKeyCheck(legacyKeys.encryptionKey, USER_ID)
  );
  const unmigrated = {
    encryption_salt: b64(legacySalt),
    encryption_key_check: legacyCheck.keyCheck,
    encryption_key_check_iv: legacyCheck.keyCheckIv,
    encryption_key_check_version: legacyCheck.keyCheckVersion,
    encryption_version: 1,
    // Not an encryption field. It must survive every write.
    some_future_field: { kept: true },
  };

  // The same account with its key check in format v1: the sentinel with no AAD.
  const v1Iv = random('legacy-key-check-v1-iv', 12);
  const v1Ciphertext = await crypto.subtle.encrypt({ name: 'AES-GCM', iv: v1Iv }, legacyKeys.encryptionKey, new TextEncoder().encode('yidhan-key-check-v1'));
  const unmigratedV1 = { ...unmigrated, encryption_key_check: b64(new Uint8Array(v1Ciphertext)), encryption_key_check_iv: b64(v1Iv) };
  delete unmigratedV1.encryption_key_check_version;

  // -- Migration: the legacy unlock, then the one write that stores the vault. -----
  const migrationNow = '2026-03-04T05:06:07.089Z';
  const migrationRandom = [random('kek-salt', 16), random('wrap-iv', 12), random('key-check-iv', 12)];
  signIn(USER_ID, unmigrated);
  const legacyUnlock = await vaultUnlock.passphraseUnlock({ passphrase, salt: legacySalt, userId: USER_ID, metadata: structuredClone(unmigrated), store: fakeAccount.store });
  assert.ok(legacyUnlock?.migration, 'an unmigrated account must come back with a migration');
  const migratedOk = await withFixedClock(migrationNow, () =>
    withFixedRandom(migrationRandom, () => vaultUnlock.startMigration({ ...legacyUnlock.migration, userId: USER_ID, passphrase, legacySalt, store: fakeAccount.store }))
  );
  assert.equal(migratedOk, true);
  const migrated = storedMetadata();
  assert.equal(vaultMetadata.readVaultMetadata(migrated.vault).status, 'valid');
  procedures.push({
    name: 'migration',
    userId: USER_ID,
    passphrase,
    masterKeyHex,
    now: migrationNow,
    randomHex: migrationRandom.map(hex),
    before: unmigrated,
    writes: recordedWrites(),
    after: migrated,
  });

  // A newer build has since added a field to the vault. Every later write must keep it.
  const migratedByNewerBuild = structuredClone(migrated);
  migratedByNewerBuild.vault.futureField = { addedBy: 'a newer build', n: 1 };

  // -- A first recovery key, then a replacement. ------------------------------------
  const kitKeys = await vaultKey.importMasterKey(master.slice(), legacySalt);
  async function saveRecoveryKey(name, before, replace, now, chunks) {
    signIn(USER_ID, before);
    const recoveryKeyText = await withFixedClock(now, () =>
      withFixedRandom(chunks, async () => {
        const kit = await recoveryKit.prepareRecoveryKit({ keys: kitKeys, userId: USER_ID, replace, store: fakeAccount.store });
        const { displayKey } = kit;
        await kit.commit();
        return displayKey;
      })
    );
    const after = storedMetadata();
    procedures.push({
      name,
      userId: USER_ID,
      masterKeyHex,
      replace,
      now,
      randomHex: chunks.map(hex),
      recoveryKeyText,
      before,
      writes: recordedWrites(),
      after,
    });
    return { after, recoveryKeyText };
  }
  const firstKit = await saveRecoveryKey('recovery-kit-first', migratedByNewerBuild, false, '2026-03-05T00:00:00.000Z', [
    random('recovery-key-1', 32),
    random('recovery-iv-1', 12),
  ]);
  assert.equal(firstKit.after.vault.recoveryWrap.recoveryVersion, 1);
  const secondKit = await saveRecoveryKey('recovery-kit-replace', firstKit.after, true, '2026-03-06T12:34:56.700Z', [
    random('recovery-key-2', 32),
    random('recovery-iv-2', 12),
  ]);
  assert.equal(secondKit.after.vault.recoveryWrap.recoveryVersion, 2);
  const withRecovery = secondKit.after;

  // -- Recovery-key unlock, then the re-wrap under a new passphrase. -----------------
  const rewrapRandom = [
    random('rewrap-kek-salt', 16),
    random('rewrap-wrap-iv', 12),
    random('rewrap-key-check-iv', 12),
    random('rewrap-retired-key', 32),
    random('rewrap-retired-iv', 12),
  ];
  signIn(USER_ID, withRecovery);
  const recovered = await recoveryKit.recoveryUnlock({
    recoveryKey: secondKit.recoveryKeyText,
    userId: USER_ID,
    salt: legacySalt,
    metadata: structuredClone(withRecovery),
    store: fakeAccount.store,
  });
  assert.equal(recovered.status, 'ok');
  assert.equal(hex(vaultKey.copyMasterKey(recovered.keys)), masterKeyHex);
  assert.equal(fakeAccount.writes.length, 0, 'a recovery-key unlock must not write');
  // The replaced key no longer opens the vault.
  const replacedKey = await recoveryKit.recoveryUnlock({ recoveryKey: firstKit.recoveryKeyText, userId: USER_ID, salt: legacySalt, metadata: structuredClone(withRecovery), store: fakeAccount.store });
  assert.equal(replacedKey.status, 'wrong');
  await withFixedRandom(rewrapRandom, () => recovered.reset.setPassphrase(newPassphrase));
  const rewrapped = storedMetadata();
  assert.equal(rewrapped.vault.wrapVersion, withRecovery.vault.wrapVersion + 1);
  assert.equal(rewrapped.vault.keyCheckVersion, withRecovery.vault.keyCheckVersion + 1);
  assert.deepEqual(rewrapped.vault.recoveryWrap, withRecovery.vault.recoveryWrap);
  assert.deepEqual(rewrapped.vault.futureField, migratedByNewerBuild.vault.futureField);
  procedures.push({
    name: 'recovery-reset',
    userId: USER_ID,
    masterKeyHex,
    recoveryKeyText: secondKit.recoveryKeyText,
    replacedRecoveryKeyText: firstKit.recoveryKeyText,
    oldPassphrase: passphrase,
    newPassphrase,
    randomHex: rewrapRandom.map(hex),
    before: withRecovery,
    writes: recordedWrites(),
    after: rewrapped,
  });

  // -- A new account, set up straight into the vault. --------------------------------
  const setupNow = '2026-03-07T08:09:10.011Z';
  const setupRandom = [
    random('setup-master', 64),
    random('setup-legacy-salt', 16),
    random('setup-kek-salt', 16),
    random('setup-wrap-iv', 12),
    random('setup-key-check-iv', 12),
    random('setup-retired-key', 32),
    random('setup-retired-iv', 12),
    random('setup-recovery-key', 32),
    random('setup-recovery-iv', 12),
  ];
  const notSetUp = { some_future_field: { kept: true } };
  signIn(USER_ID, notSetUp);
  const setup = await withFixedClock(setupNow, () =>
    withFixedRandom(setupRandom, async () => {
      const prepared = await accountSetup.prepareAccountSetup({ passphrase: setupPassphrase, userId: USER_ID, store: fakeAccount.store });
      const setupMasterKeyHex = hex(vaultKey.copyMasterKey(prepared.keys));
      const kit = prepared.prepareRecoveryKit();
      const { displayKey } = kit;
      await kit.commit();
      return { recoveryKeyText: displayKey, masterKeyHex: setupMasterKeyHex };
    })
  );
  const newAccount = storedMetadata();
  procedures.push({
    name: 'setup',
    userId: USER_ID,
    passphrase: setupPassphrase,
    masterKeyHex: setup.masterKeyHex,
    recoveryKeyText: setup.recoveryKeyText,
    now: setupNow,
    randomHex: setupRandom.map(hex),
    before: notSetUp,
    writes: recordedWrites(),
    after: newAccount,
  });

  // -- Unlock, for every kind of account. --------------------------------------------
  const withVault = (metadata, vault) => ({ ...structuredClone(metadata), vault: structuredClone(vault) });
  /** The same vault with one bit of the wrap changed: still well-formed, and it does not open. */
  const withDamagedWrap = (metadata) => {
    const copy = structuredClone(metadata);
    const bytes = encryption.fromBase64(copy.vault.wrappedKey);
    bytes[0] ^= 0x01;
    copy.vault.wrappedKey = b64(bytes);
    return copy;
  };
  const malformedVault = { version: 1, wrapVersion: 1 };
  const unsupportedVault = { ...migrated.vault, version: 2 };
  const upgradeRandom = [random('key-check-upgrade-iv', 12)];

  await account('no-salt', USER_ID, {}, [{ passphrase }]);
  const noSaltWithVault = structuredClone(migrated);
  delete noSaltWithVault.encryption_salt;
  await account('no-salt-with-vault', USER_ID, noSaltWithVault, [{ passphrase }]);

  await account('unmigrated', USER_ID, unmigrated, [{ passphrase }, { passphrase: wrongPassphrase }]);
  const [upgraded] = await account('unmigrated-v1-key-check', USER_ID, unmigratedV1, [
    { passphrase, random: upgradeRandom, expectWrites: 1 },
    { passphrase: wrongPassphrase },
  ]);
  procedures.push({
    name: 'legacy-key-check-upgrade',
    userId: USER_ID,
    passphrase,
    masterKeyHex,
    randomHex: upgradeRandom.map(hex),
    before: unmigratedV1,
    writes: upgraded.writes,
    after: { ...unmigratedV1, ...upgraded.writes[0] },
  });
  await account('unmigrated-v1-key-check-version-as-string', USER_ID, { ...unmigratedV1, encryption_key_check_version: '1' }, [
    { passphrase, random: upgradeRandom, expectWrites: 1 },
  ]);
  await account('unmigrated-key-check-version-as-string', USER_ID, { ...unmigrated, encryption_key_check_version: '2' }, [{ passphrase }]);
  await account('unmigrated-unknown-key-check-version', USER_ID, { ...unmigrated, encryption_key_check_version: 3 }, [{ passphrase }]);
  const missingKeyCheck = structuredClone(unmigrated);
  delete missingKeyCheck.encryption_key_check;
  await account('unmigrated-missing-key-check', USER_ID, missingKeyCheck, [{ passphrase }]);
  await account('unmigrated-empty-key-check-iv', USER_ID, { ...unmigrated, encryption_key_check_iv: '' }, [{ passphrase }]);

  await account('migrated', USER_ID, migrated, [{ passphrase }, { passphrase: wrongPassphrase }]);
  await account('migrated-other-user', OTHER_USER_ID, migrated, [{ passphrase }]);
  await account('migrated-with-recovery-wrap', USER_ID, withRecovery, [{ passphrase }]);
  await account('migrated-unsupported-recovery-wrap', USER_ID, withVault(migrated, { ...migrated.vault, recoveryWrap: { version: 2 } }), [{ passphrase }]);
  await account('migrated-malformed-recovery-wrap', USER_ID, withVault(migrated, { ...migrated.vault, recoveryWrap: { version: 1 } }), [{ passphrase }]);
  await account('migrated-unknown-key-check-version', USER_ID, { ...migrated, encryption_key_check_version: 3 }, [
    { passphrase },
    { passphrase: wrongPassphrase },
  ]);

  // A vault this build cannot use, beside legacy fields that still describe K.
  await account('malformed-vault-valid-legacy', USER_ID, withVault(unmigrated, malformedVault), [{ passphrase }, { passphrase: wrongPassphrase }]);
  await account('unsupported-vault-valid-legacy', USER_ID, withVault(unmigrated, unsupportedVault), [{ passphrase }]);
  await account('non-object-vault-valid-legacy', USER_ID, withVault(unmigrated, 'vault'), [{ passphrase }]);
  await account('damaged-wrap-valid-legacy', USER_ID, withDamagedWrap(migrated), [{ passphrase }, { passphrase: wrongPassphrase }]);
  await account('malformed-vault-unknown-key-check-version', USER_ID, { ...withVault(unmigrated, malformedVault), encryption_key_check_version: 3 }, [{ passphrase }]);

  // After the passphrase change the legacy key check is a retired one.
  await account('rewrapped', USER_ID, rewrapped, [{ passphrase: newPassphrase }, { passphrase }]);
  await account('damaged-wrap-retired-legacy', USER_ID, withDamagedWrap(rewrapped), [{ passphrase: newPassphrase }, { passphrase }]);
  await account('malformed-vault-retired-legacy', USER_ID, withVault(rewrapped, malformedVault), [{ passphrase }, { passphrase: newPassphrase }]);

  await account('new-account', USER_ID, newAccount, [{ passphrase: setupPassphrase }, { passphrase: wrongPassphrase }]);
  await account('new-account-malformed-vault', USER_ID, withVault(newAccount, malformedVault), [{ passphrase: setupPassphrase }]);

  // The contract's own lines, checked here so a web change that breaks one stops the script.
  const attemptsOf = (name) => accounts.find((entry) => entry.name === name).attempts;
  assert.equal(attemptsOf('migrated')[0].masterKeyHex, masterKeyHex);
  assert.equal(attemptsOf('migrated')[1].result, 'wrong');
  assert.equal(attemptsOf('malformed-vault-valid-legacy')[0].masterKeyHex, masterKeyHex);
  assert.equal(attemptsOf('malformed-vault-valid-legacy')[0].hasMigration, false);
  assert.equal(attemptsOf('damaged-wrap-valid-legacy')[0].masterKeyHex, masterKeyHex);
  assert.equal(attemptsOf('rewrapped')[0].masterKeyHex, masterKeyHex);
  assert.equal(attemptsOf('rewrapped')[1].result, 'wrong');
  assert.equal(attemptsOf('damaged-wrap-retired-legacy')[1].result, 'wrong');
  assert.equal(attemptsOf('malformed-vault-retired-legacy')[0].result, 'wrong');
  assert.equal(attemptsOf('unmigrated-unknown-key-check-version')[0].result, 'error');
  assert.equal(attemptsOf('new-account')[0].masterKeyHex, setup.masterKeyHex);

  return {
    accounts,
    procedures,
    metadataClasses: metadataClassVectors(modules, migrated.vault, firstKit.after.vault.recoveryWrap),
  };
}

// ---------------------------------------------------------------------------
// Letters
// ---------------------------------------------------------------------------

const LETTER_ORIGIN = 'https://fake-letters.example';
const LETTER_SHARED_AT = '2026-12-13T09:30:15.250Z';

const LETTERS = [
  { name: 'plain', title: 'A fake letter', content: '<p>Hello from a fake note.</p>', tags: [{ name: 'fake', color: 'sage' }] },
  { name: 'empty', title: '', content: '', tags: [] },
  {
    name: 'escapes',
    title: 'Slashes / "quotes" \\ and a tab\t',
    content: `<p>${CONTROL_CHARACTERS}</p><a href="https://example.com/a/b">/</a>`,
    tags: [{ name: 'a/b', color: '"ink"' }, { name: 'two', color: 'rose' }],
  },
  {
    name: 'non-latin-and-emoji',
    title: 'மொழி \u{1F511} café café',
    content: '<p>日本語 \u{1F600}</p>',
    tags: [{ name: 'மொழி', color: 'sage' }],
  },
];

const SLUG_TITLES = [
  'A fake letter',
  '  Leading and trailing  ',
  'Multiple   spaces\tand\ttabs\nand lines',
  'Punctuation: commas, dots... and !?',
  'already-hyphenated--title',
  'Trailing hyphens ---',
  'İstanbul notes',
  'Kelvin scale',
  'café and café',
  'மொழி only',
  '日本語',
  '\u{1F511}\u{1F511}',
  'ideographic　space and no-break space and bom﻿here',
  'en quad and line separator',
  'UPPER CASE TITLE',
  'Straße ẞ',
  'x'.repeat(70),
  `${'word '.repeat(11)}end`,
  `${'a'.repeat(59)} b`,
  '',
];

function letterNote(letter) {
  return {
    id: NOTE_ID,
    title: letter.title,
    content: letter.content,
    tags: letter.tags.map((tag, index) => ({ id: `fake-tag-${index}`, name: tag.name, color: tag.color })),
    pinned: false,
    createdAt: new Date('2026-12-01T00:00:00.000Z'),
    updatedAt: new Date('2026-12-02T00:00:00.000Z'),
  };
}

/** The exact plaintext bytes of a sealed letter, for a byte-for-byte comparison. */
async function letterPlaintext(encryption, token, shareKey, row) {
  const key = await encryption.importAesKey(shareKey);
  const plaintext = await crypto.subtle.decrypt(
    { name: 'AES-GCM', iv: encryption.fromBase64(row.iv), additionalData: new TextEncoder().encode(`share:${token}:v1`) },
    key,
    encryption.fromBase64(row.encrypted_payload)
  );
  return new Uint8Array(plaintext);
}

async function letterVectors({ encryption, notes, shareRoute, base64, shareSlug }) {
  const letters = [];
  for (const letter of LETTERS) {
    const keyBytes = fakeBytes(`letter:${letter.name}:key`, 32);
    const tokenBytes = fakeBytes(`letter:${letter.name}:token`, 16);
    const ivBytes = fakeBytes(`letter:${letter.name}:iv`, 12);
    const before = fakeShares.inserted.length;
    // createNoteShare draws the key, then the token, then encryptSharePayload's IV.
    const { share, shareKey } = await withFixedClock(LETTER_SHARED_AT, () =>
      withFixedRandom([keyBytes, tokenBytes, ivBytes], () => notes.createNoteShare(NOTE_ID, USER_ID, letterNote(letter), 7))
    );
    assert.equal(fakeShares.inserted.length, before + 1);
    const row = fakeShares.inserted[before];
    assert.equal(hex(shareKey), hex(keyBytes));
    assert.equal(share.shareToken, base64.toBase64Url(tokenBytes));
    assert.equal(row.share_token.length, 22);

    const opened = await encryption.decryptSharePayload(row.share_token, shareKey, {
      ciphertext: row.encrypted_payload,
      iv: row.iv,
      version: row.encryption_version,
    });
    assert.equal(opened.sharedAt, LETTER_SHARED_AT);
    const plaintext = await letterPlaintext(encryption, row.share_token, shareKey, row);

    const linkWithSlug = shareSlug.buildShareUrl(LETTER_ORIGIN, row.share_token, letter.title, shareKey, base64.toBase64Url);
    const linkWithoutSlug = shareSlug.buildShareUrl(LETTER_ORIGIN, row.share_token, null, shareKey, base64.toBase64Url);
    for (const link of [linkWithSlug, linkWithoutSlug]) {
      const url = new URL(link);
      const parsed = shareRoute.parseShareRoute(url.pathname, url.hash);
      assert.equal(parsed.token, row.share_token);
      assert.equal(hex(parsed.shareKey), hex(keyBytes));
    }

    letters.push({
      name: letter.name,
      title: letter.title,
      content: letter.content,
      tags: letter.tags,
      sharedAt: LETTER_SHARED_AT,
      randomHex: [hex(keyBytes), hex(tokenBytes), hex(ivBytes)],
      keyHex: hex(keyBytes),
      keyFragment: base64.toBase64Url(keyBytes),
      token: row.share_token,
      encryptedPayload: row.encrypted_payload,
      iv: row.iv,
      encryptionVersion: row.encryption_version,
      payloadUtf8Hex: hex(plaintext),
      linkWithSlug,
      linkWithoutSlug,
    });
  }

  // parseShareRoute on a list of links. The web falls back to sessionStorage when the
  // fragment does not match; there is none here, so that reads as an empty key.
  const good = letters[0];
  const token = good.token;
  const key = good.keyFragment;
  // The last character of a 43-character key carries 4 bits of key and 2 spare bits;
  // atob ignores the spare bits, so this other spelling reads as the same key.
  const alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_';
  const lastIndex = alphabet.indexOf(key[42]);
  const spareBitsKey = key.slice(0, 42) + alphabet[lastIndex ^ 1];
  const linkInputs = [
    ['token-only-path', `/s/${token}`, `#k=${key}`],
    ['with-slug', `/s/${token}/a-fake-letter`, `#k=${key}`],
    ['empty-slug', `/s/${token}/`, `#k=${key}`],
    ['spare-bits-in-key', `/s/${token}`, `#k=${spareBitsKey}`],
    ['key-42', `/s/${token}`, `#k=${key.slice(0, 42)}`],
    ['key-44', `/s/${token}`, `#k=${key}A`],
    ['key-padded', `/s/${token}`, `#k=${key}=`],
    ['key-padded-to-44', `/s/${token}`, `#k=${key.slice(0, 42)}A=`],
    ['key-standard-alphabet', `/s/${token}`, `#k=${key.slice(0, 41)}+/`],
    ['key-trailing-parameter', `/s/${token}`, `#k=${key}&x=1`],
    // A combining mark after `k=` joins `=` in one Swift Character; the web's pattern
    // still refuses it.
    ['key-after-combining-mark', `/s/${token}`, `#k=\u0301${key}`],
    ['key-other-name', `/s/${token}`, `#key=${key}`],
    ['no-fragment', `/s/${token}`, ''],
    ['token-21', `/s/${token.slice(0, 21)}`, `#k=${key}`],
    ['token-23', `/s/${token}A`, `#k=${key}`],
    ['token-plus', `/s/${token.slice(0, 21)}+`, `#k=${key}`],
    ['token-padding', `/s/${token.slice(0, 21)}=`, `#k=${key}`],
    ['token-dot', `/s/${token.slice(0, 21)}.`, `#k=${key}`],
    ['token-then-other', `/s/${token}.html`, `#k=${key}`],
    ['uppercase-route', `/S/${token}`, `#k=${key}`],
    ['nested-route', `/app/s/${token}`, `#k=${key}`],
    ['no-route', '/', `#k=${key}`],
  ];
  const links = linkInputs.map(([name, pathname, hash]) => {
    const parsed = shareRoute.parseShareRoute(pathname, hash);
    return {
      name,
      pathname,
      hash,
      result: parsed === null ? null : { token: parsed.token, keyHex: hex(parsed.shareKey) },
    };
  });
  const resultOf = (name) => links.find((entry) => entry.name === name).result;
  assert.equal(resultOf('token-only-path').keyHex, good.keyHex);
  assert.equal(resultOf('spare-bits-in-key').keyHex, good.keyHex);
  assert.equal(resultOf('key-44').keyHex, '');
  assert.equal(resultOf('key-after-combining-mark').keyHex, '');
  assert.equal(resultOf('token-23'), null);

  return {
    origin: LETTER_ORIGIN,
    encryptionVersion: encryption.ENCRYPTION_VERSION,
    letters,
    links,
    slugs: SLUG_TITLES.map((title) => ({ title, slug: shareSlug.generateSlug(title) })),
  };
}

// ---------------------------------------------------------------------------
// Encrypted backups
// ---------------------------------------------------------------------------

const BACKUP_PASSPHRASE = 'fake backup passphrase 01';
const BACKUP_COMPOSED = 'café fake backup passphrase';
const BACKUP_DECOMPOSED = 'café fake backup passphrase';
const BACKUP_CREATED_AT = '2026-12-13T10:00:00.000Z';

function fakeAccountExport(exportImport) {
  const notes = [
    {
      id: NOTE_ID,
      title: 'A fake backed-up note',
      content: '<p>Only fake words.</p>',
      tags: [{ id: 'fake-tag-0', name: 'fake', color: 'sage' }],
      pinned: true,
      createdAt: new Date('2026-12-01T08:00:00.000Z'),
      updatedAt: new Date('2026-12-02T08:00:00.000Z'),
    },
    {
      id: 'f0e1d2c3-aaaa-4bbb-8ccc-ddddeeee0002',
      title: 'Non-Latin மொழி \u{1F511}',
      content: '<p>café / "quotes"</p>',
      tags: [],
      pinned: false,
      createdAt: new Date('2026-12-03T08:00:00.000Z'),
      updatedAt: new Date('2026-12-03T09:00:00.000Z'),
    },
  ];
  const tags = [{ id: 'fake-tag-0', name: 'fake', color: 'sage' }];
  const shareLinks = [{ noteTitle: 'A fake backed-up note', noteId: NOTE_ID, token: 'ZmFrZS1zaGFyZS10b2tlbg', expiresAt: null, createdAt: '2026-12-04T00:00:00.000Z' }];
  return exportImport.exportFullAccountData(notes, tags, shareLinks, { displayName: 'Fake Person', email: 'fake@example.invalid' });
}

async function backupOutcome(encryptedBackup, fileText, passphrase) {
  try {
    const payload = await encryptedBackup.openEncryptedBackup(fileText, passphrase);
    return { opened: true, payloadUtf8Hex: utf8Hex(payload) };
  } catch (error) {
    assert.ok(
      error instanceof encryptedBackup.BackupFormatError || error instanceof encryptedBackup.BackupPassphraseError,
      `unexpected backup error: ${error}`
    );
    return { opened: false, error: error.name, message: error.message };
  }
}

async function backupVectors({ encryptedBackup, exportImport, argon2, encryption }) {
  const payload = await withFixedClock(BACKUP_CREATED_AT, () => fakeAccountExport(exportImport));
  assert.equal(JSON.parse(payload).version, 2);

  const files = [];
  for (const [name, passphrase] of [['ascii', BACKUP_PASSPHRASE], ['composed', BACKUP_COMPOSED]]) {
    const salt = fakeBytes(`backup:${name}:salt`, 16);
    const iv = fakeBytes(`backup:${name}:iv`, 12);
    const fileText = await withFixedClock(BACKUP_CREATED_AT, () =>
      withFixedRandom([salt, iv], () => encryptedBackup.createEncryptedBackup(payload, passphrase))
    );
    assert.equal(await encryptedBackup.openEncryptedBackup(fileText, passphrase), payload);
    files.push({
      name,
      passphrase,
      passphraseUtf8Hex: utf8Hex(passphrase),
      createdAt: BACKUP_CREATED_AT,
      randomHex: [hex(salt), hex(iv)],
      payloadUtf8Hex: utf8Hex(payload),
      fileText,
    });
  }
  const base = files[0];
  const decomposedOutcome = await backupOutcome(encryptedBackup, files[1].fileText, BACKUP_DECOMPOSED);
  assert.equal(decomposedOutcome.error, 'BackupPassphraseError');

  // A sound file that no app writes and every app refuses: Argon2id with parallelism 2.
  // Built here by hand with the web's own Argon2id and the envelope's layout.
  const p2Salt = fakeBytes('backup:p2:salt', 16);
  const p2Iv = fakeBytes('backup:p2:iv', 12);
  const p2SaltText = encryption.toBase64(p2Salt);
  const p2KeyBytes = await argon2.deriveArgon2id({ password: BACKUP_PASSPHRASE, salt: p2Salt, parallelism: 2, iterations: 3, memorySize: 65536, hashLength: 32 });
  const p2Key = await crypto.subtle.importKey('raw', p2KeyBytes, { name: 'AES-GCM' }, false, ['encrypt']);
  const p2Sealed = await crypto.subtle.encrypt(
    { name: 'AES-GCM', iv: p2Iv, additionalData: new TextEncoder().encode(`yidhan-backup:1:${p2SaltText}`) },
    p2Key,
    new TextEncoder().encode(payload)
  );
  const parallelismTwo = JSON.stringify(
    {
      format: 'yidhan-backup',
      formatVersion: 1,
      createdAt: BACKUP_CREATED_AT,
      kdf: { name: 'argon2id', salt: p2SaltText, iterations: 3, memorySize: 65536, parallelism: 2 },
      cipher: { name: 'AES-256-GCM', iv: encryption.toBase64(p2Iv) },
      ciphertext: encryption.toBase64(new Uint8Array(p2Sealed)),
    },
    null,
    2
  );
  // Sound: its key opens it to the whole export. So the refusal is for the lanes alone.
  const p2Opened = await crypto.subtle.decrypt(
    { name: 'AES-GCM', iv: p2Iv, additionalData: new TextEncoder().encode(`yidhan-backup:1:${p2SaltText}`) },
    await crypto.subtle.importKey('raw', p2KeyBytes, { name: 'AES-GCM' }, false, ['decrypt']),
    encryption.fromBase64(JSON.parse(parallelismTwo).ciphertext)
  );
  assert.equal(new TextDecoder().decode(p2Opened), payload);
  assert.equal((await backupOutcome(encryptedBackup, parallelismTwo, BACKUP_PASSPHRASE)).error, 'BackupFormatError');

  // Changed files, and what the web says to each.
  const edit = (fn) => {
    const envelope = JSON.parse(base.fileText);
    fn(envelope);
    return JSON.stringify(envelope, null, 2);
  };
  const saltText = JSON.parse(base.fileText).kdf.salt;
  const ciphertextBytes = encryption.fromBase64(JSON.parse(base.fileText).ciphertext);
  const changed = [
    ['wrong-passphrase', base.fileText, 'not the backup passphrase 01'],
    ['salt-without-padding', edit((e) => { e.kdf.salt = saltText.replace(/=+$/, ''); })],
    ['salt-with-whitespace', edit((e) => { e.kdf.salt = `${saltText.slice(0, 8)} ${saltText.slice(8)}`; })],
    ['salt-other-bytes', edit((e) => { e.kdf.salt = encryption.toBase64(fakeBytes('backup:other-salt', 16)); })],
    ['salt-15-bytes', edit((e) => { e.kdf.salt = encryption.toBase64(fakeBytes('backup:short-salt', 15)); })],
    ['salt-not-base64', edit((e) => { e.kdf.salt = '!!!!'; })],
    ['salt-empty', edit((e) => { e.kdf.salt = ''; })],
    ['iv-11-bytes', edit((e) => { e.cipher.iv = encryption.toBase64(fakeBytes('backup:short-iv', 11)); })],
    ['format-version-2', edit((e) => { e.formatVersion = 2; })],
    ['format-version-0', edit((e) => { e.formatVersion = 0; })],
    ['format-version-fraction', edit((e) => { e.formatVersion = 1.5; })],
    ['format-version-string', edit((e) => { e.formatVersion = '1'; })],
    ['format-version-true', edit((e) => { e.formatVersion = true; })],
    ['format-version-missing', edit((e) => { delete e.formatVersion; })],
    ['format-other', edit((e) => { e.format = 'yidhan-backup-2'; })],
    ['kdf-other', edit((e) => { e.kdf.name = 'argon2i'; })],
    ['cipher-other', edit((e) => { e.cipher.name = 'AES-128-GCM'; })],
    ['memory-below', edit((e) => { e.kdf.memorySize = 8191; })],
    ['memory-above', edit((e) => { e.kdf.memorySize = 131073; })],
    ['memory-as-string', edit((e) => { e.kdf.memorySize = '65536'; })],
    ['memory-fraction', edit((e) => { e.kdf.memorySize = 65536.5; })],
    ['iterations-0', edit((e) => { e.kdf.iterations = 0; })],
    ['iterations-5', edit((e) => { e.kdf.iterations = 5; })],
    ['iterations-true', edit((e) => { e.kdf.iterations = true; })],
    ['parallelism-0', edit((e) => { e.kdf.parallelism = 0; })],
    ['parallelism-5', edit((e) => { e.kdf.parallelism = 5; })],
    // Refused before a key is derived, so it is not taken for a wrong passphrase.
    ['parallelism-2', edit((e) => { e.kdf.parallelism = 2; })],
    ['ciphertext-tag-only', edit((e) => { e.ciphertext = encryption.toBase64(ciphertextBytes.slice(0, 16)); })],
    ['ciphertext-cut', edit((e) => { e.ciphertext = encryption.toBase64(ciphertextBytes.slice(0, ciphertextBytes.length - 5)); })],
    ['file-cut', base.fileText.slice(0, Math.floor(base.fileText.length / 2))],
    ['not-json', 'not a backup'],
    ['json-array', '[]'],
    ['json-null', 'null'],
  ];
  const outcomes = [];
  for (const [name, fileText, passphrase = BACKUP_PASSPHRASE] of changed) {
    outcomes.push({ name, fileText, passphrase, web: await backupOutcome(encryptedBackup, fileText, passphrase) });
  }
  const outcomeOf = (name) => outcomes.find((entry) => entry.name === name).web;
  assert.equal(outcomeOf('salt-without-padding').error, 'BackupPassphraseError');
  assert.equal(outcomeOf('parallelism-2').error, 'BackupFormatError');
  assert.equal(outcomeOf('format-version-2').error, 'BackupFormatError');

  // The size limit, checked before parsing. The files are not written out: the Swift
  // test builds them from the length.
  const limit = 50 * 1024 * 1024;
  const overLimit = await backupOutcome(encryptedBackup, ' '.repeat(limit + 1), BACKUP_PASSPHRASE);
  const atLimit = await backupOutcome(encryptedBackup, ' '.repeat(limit), BACKUP_PASSPHRASE);
  assert.equal(overLimit.message, 'This backup file is too large to open.');
  assert.notEqual(atLimit.message, overLimit.message);

  return {
    format: encryptedBackup.BACKUP_FORMAT,
    formatVersion: encryptedBackup.BACKUP_FORMAT_VERSION,
    files,
    decomposedPassphrase: { passphrase: BACKUP_DECOMPOSED, file: 'composed', web: decomposedOutcome },
    parallelismTwo: { fileText: parallelismTwo, passphrase: BACKUP_PASSPHRASE, web: await backupOutcome(encryptedBackup, parallelismTwo, BACKUP_PASSPHRASE) },
    changed: outcomes,
    sizeLimit: { maxLength: limit, over: overLimit, at: atLimit },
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
  ({ createVaultStore } = modules.vaultStore);
  // The store keeps the device's copy of the row here. No vector reads it.
  globalThis.localStorage ??= { getItem: () => null, setItem: () => {}, removeItem: () => {}, key: () => null, length: 0 };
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
      recoveryKeyText: recoveryKeyTextVectors(modules),
      passphrasePolicy: passphrasePolicyVectors(modules),
      vault: await vaultVectors(modules),
      letters: await letterVectors(modules),
      backups: await backupVectors(modules),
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
