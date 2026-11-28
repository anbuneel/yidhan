// First-visit weight budgets (item 61). Runs after `vite build`, reads the built
// files in dist/, and fails the build when a budget in scripts/bundle-budget.json
// is exceeded. The budgets and their reasoning are in
// docs/plans/2026-11-07-first-visit-weight-proposal.md; the limits that are not yet
// at target are set to the last measurement, so they can only go down.
//
// What this measures, statically:
// - "before load" JS: classic scripts (boot.js), the entry module, its static
//   import closure, and every modulepreload in dist/index.html.
// - page total: that JS plus index.html, classic scripts, stylesheets and preloads
//   named in index.html. Images and fonts the page requests after mount are only
//   visible in a browser; e2e-sw/first-visit.spec.ts measures the full number.
// - precache: the URLs in dist/sw.js, text at gzip level 9, binaries as stored.
import assert from 'node:assert/strict';
import { readdirSync, readFileSync } from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { KB, gzipBytes, readBudget, readEntry, readPrecacheUrls, staticClosure, transferBytes } from './bundle-budget-lib.mjs';

const repoRoot = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const distDir = path.join(repoRoot, 'dist');
const budget = readBudget(repoRoot);
const failures = [];
const rows = [];

const kb = (bytes) => Math.round((bytes / KB) * 10) / 10;

function check(name, measuredBytes, { limitKB, targetKB }) {
  const measured = kb(measuredBytes);
  const ok = measured <= limitKB;
  rows.push(`${ok ? 'ok  ' : 'FAIL'} ${name}: ${measured} KB (limit ${limitKB}, target ${targetKB})`);
  if (!ok) failures.push(`${name} is ${measured} KB, over its ${limitKB} KB limit`);
}

function requireThat(name, condition, message) {
  rows.push(`${condition ? 'ok  ' : 'FAIL'} ${name}`);
  if (!condition) failures.push(message);
}

const allJs = readdirSync(path.join(distDir, 'assets'))
  .filter((file) => file.endsWith('.js'))
  .map((file) => `assets/${file}`);
const read = (file) => readFileSync(path.join(distDir, file), 'utf8');

// A build without VITE_SENTRY_DSN folds `if (sentryDsn)` to false and drops Sentry,
// which takes about 78 KB gzip out of the entry path. Measuring that bundle would pass
// by accident. Production always sets a DSN, so CI must build with a dummy one.
// `sentry_key` is the DSN parameter Sentry's transport sends: present in any build
// that reports errors, whatever integrations it has.
const SENTRY_MARKER = 'sentry_key';
const sentryBuiltIn = allJs.some((file) => read(file).includes(SENTRY_MARKER));
if (!sentryBuiltIn) {
  const message =
    'Sentry is not in this build, so the JS budgets would measure the wrong bundle. ' +
    'Build with a dummy VITE_SENTRY_DSN (CI does: see .github/workflows/ci.yml).';
  if (process.env.GITHUB_ACTIONS) {
    console.error(`Bundle budget: ${message}`);
    process.exit(1);
  }
  console.warn(`Bundle budget: skipping the JS budgets. ${message}`);
}

const entry = readEntry(distDir);
const closure = new Set(entry.closure);

if (sentryBuiltIn) {
  // boot.js is a classic script and runs before the bundle; the browser counts it too.
  const beforeLoadJs = [...entry.classicScripts, ...entry.closure].reduce(
    (sum, file) => sum + gzipBytes(distDir, file),
    0
  );
  check('landing JS before load (gzip)', beforeLoadJs, budget.landingJsBeforeLoad);

  const staticPage =
    beforeLoadJs +
    transferBytes(distDir, 'index.html') +
    [...entry.stylesheets, ...entry.preloads].reduce(
      (sum, file) => sum + (transferBytes(distDir, file) ?? 0),
      0
    );
  check('landing page total, static part (gzip)', staticPage, budget.landingPageTotal);

  // The unlocked library renders from the entry closure, the app shell
  // (src/shells/AppShell.tsx, lazy since step 5) and what it imports, plus Sentry,
  // which loads after `load` since step 2 (src/utils/sentryClient.ts and what it
  // imports). The Editor is a lazy chunk of its own and is not counted.
  const sentryClient = allJs.filter((file) => /^assets\/sentryClient-/.test(file));
  const appShellChunk = allJs.filter((file) => /^assets\/AppShell-/.test(file));
  assert.equal(appShellChunk.length, 1, `Expected one AppShell chunk, found ${appShellChunk.join(', ') || 'none'}`);
  const appShell = new Set([
    ...entry.classicScripts,
    ...entry.closure,
    ...staticClosure(distDir, appShellChunk),
    ...staticClosure(distDir, sentryClient),
  ]);
  const appShellJs = [...appShell].reduce((sum, file) => sum + gzipBytes(distDir, file), 0);
  check('app-shell JS, Editor excluded (gzip)', appShellJs, budget.appShellJs);

  const largest = allJs
    .map((file) => ({ file, bytes: gzipBytes(distDir, file) }))
    .sort((a, b) => b.bytes - a.bytes)[0];
  check(`largest JS chunk (gzip, ${largest.file})`, largest.bytes, budget.largestChunk);
}

// Shell-size plan A4: MiniSearch loads lazily after the library paints or on
// search focus, never statically in the app shell. Named in manualChunks so any
// accidental static import fails the build by file name.
{
  const appShellChunk = allJs.filter((file) => /^assets\/AppShell-/.test(file));
  const appShellPath = new Set([...entry.closure, ...staticClosure(distDir, appShellChunk)]);
  const miniSearchChunks = allJs.filter((file) => /^assets\/vendor-minisearch-/.test(file));
  const miniSearchInAppShell = [...appShellPath].filter((file) => miniSearchChunks.includes(file));
  requireThat(
    'MiniSearch not in the app-shell closure',
    appShellChunk.length === 1 && miniSearchChunks.length === 1 && miniSearchInAppShell.length === 0,
    appShellChunk.length !== 1
      ? `Expected one AppShell chunk, found ${appShellChunk.join(', ') || 'none'}`
      : miniSearchChunks.length !== 1
        ? `Expected one vendor-minisearch chunk, found ${miniSearchChunks.join(', ') || 'none'}`
        : `MiniSearch is in the app shell's static path (${miniSearchInAppShell.join(', ')}); load it through src/utils/miniSearchRuntime.ts`
  );
}

// Step 7: hash-wasm loads inside key derivation (src/lib/argon2.ts), not with the
// app shell. Every hash-wasm module goes to one named chunk (manualChunks in
// vite.config.ts), so a static import anywhere in the app shell's path shows up
// here by file name. Structural, so it runs with or without Sentry in the build.
{
  const appShellChunk = allJs.filter((file) => /^assets\/AppShell-/.test(file));
  const appShellPath = new Set([...entry.closure, ...staticClosure(distDir, appShellChunk)]);
  const hashWasmChunks = allJs.filter((file) => /^assets\/vendor-hash-wasm-/.test(file));
  const hashWasmInAppShell = [...appShellPath].filter((file) => hashWasmChunks.includes(file));
  requireThat(
    'hash-wasm not in the app-shell closure',
    appShellChunk.length === 1 && hashWasmChunks.length === 1 && hashWasmInAppShell.length === 0,
    appShellChunk.length !== 1
      ? `Expected one AppShell chunk, found ${appShellChunk.join(', ') || 'none'}`
      : hashWasmChunks.length !== 1
        ? `Expected one vendor-hash-wasm chunk, found ${hashWasmChunks.join(', ') || 'none'}`
        : `hash-wasm is in the app shell's static path (${hashWasmInAppShell.join(', ')}); call Argon2id through src/lib/argon2.ts`
  );

  // Shell-size plan C1: the derivation runs in a worker, which Vite bundles on its
  // own with a second copy of hash-wasm. Check it by name: there is exactly one, the
  // app shell never imports it, it is self-contained (an offline unlock needs only
  // this file), and it holds the wasm. The precache check below requires it too.
  const workerChunks = allJs.filter((file) => /^assets\/argon2\.worker-[^/]+\.js$/.test(file));
  const workerInAppShell = [...appShellPath].filter((file) => workerChunks.includes(file));
  const workerSource = workerChunks.length === 1 ? read(workerChunks[0]) : '';
  requireThat(
    'Argon2id worker is one self-contained file, outside the app-shell closure',
    workerChunks.length === 1 &&
      workerInAppShell.length === 0 &&
      workerSource.includes('WebAssembly') &&
      !/\bimport\s*\(|\bimportScripts\b|^\s*import\s/m.test(workerSource),
    workerChunks.length !== 1
      ? `Expected one argon2.worker chunk, found ${workerChunks.join(', ') || 'none'}`
      : workerInAppShell.length > 0
        ? `The Argon2id worker is in the app shell's static path (${workerInAppShell.join(', ')})`
        : `${workerChunks[0]} imports other files or holds no wasm; it must be one self-contained file`
  );
  // hash-wasm's code is in those two files and nowhere in the app shell's path. The
  // shell may name the worker's URL, but must not hold the algorithm itself.
  const wasmInAppShell = [...appShellPath].filter(
    (file) => !/^assets\/vendor-sentry-/.test(file) && read(file).includes('WebAssembly')
  );
  requireThat(
    'no WebAssembly code in the app-shell closure (hash-wasm stays in its two files)',
    wasmInAppShell.length === 0,
    `WebAssembly code is in the app shell's static path (${wasmInAppShell.join(', ')}); call Argon2id through src/lib/argon2.ts`
  );
}

// Shell-size plan B1/B2: Tiptap and ProseMirror load with the Editor. They go to one
// named chunk (manualChunks in vite.config.ts), so a static import from the app shell
// or from Settings shows up here by file name. Settings once pulled the whole chunk in
// through the Smart typography preference helpers.
{
  const tiptapChunks = allJs.filter((file) => /^assets\/vendor-tiptap-/.test(file));
  const appShellChunk = allJs.filter((file) => /^assets\/AppShell-/.test(file));
  const settingsChunk = allJs.filter((file) => /^assets\/SettingsModal-/.test(file));
  for (const [name, roots, hint] of [
    ['app-shell', [...entry.closure, ...appShellChunk], 'load editor code from the Editor route'],
    ['SettingsModal', settingsChunk, 'import preference helpers from a module with no Tiptap import'],
  ]) {
    const found = staticClosure(distDir, roots).filter((file) => tiptapChunks.includes(file));
    requireThat(
      `Tiptap not in the ${name} closure`,
      tiptapChunks.length === 1 && roots.length > 0 && found.length === 0,
      tiptapChunks.length !== 1
        ? `Expected one vendor-tiptap chunk, found ${tiptapChunks.join(', ') || 'none'}`
        : roots.length === 0
          ? `No chunk found for ${name}`
          : `Tiptap is in the ${name} static path (${found.join(', ')}); ${hint}`
    );
  }
}

// Step 4: react and react-dom in one chunk. Before, the object form of manualChunks
// left react-dom/client in main and put react itself in vendor-sentry. The markers are
// production strings unique to each package: Component#setState's error (react) and
// the root container key (react-dom/client).
const chunksWith = (marker) => allJs.filter((file) => read(file).includes(marker));
const reactChunks = chunksWith('takes an object of state variables to update');
const reactDomChunks = chunksWith('__reactContainer$');
requireThat(
  'react and react-dom in one chunk',
  reactChunks.length === 1 && reactDomChunks.length === 1 && reactChunks[0] === reactDomChunks[0],
  `react is in ${reactChunks.join(', ') || 'no chunk'} and react-dom in ${reactDomChunks.join(', ') || 'no chunk'}; ` +
    'they must share one (manualChunks in vite.config.ts)'
);

// Step 2: Sentry loads after `load`, from src/utils/monitoring.ts. A static import of
// @sentry/react anywhere in the entry path brings all of it back.
if (sentryBuiltIn) {
  const sentryInEntry = entry.closure.filter((file) => read(file).includes(SENTRY_MARKER));
  requireThat(
    'Sentry not in the entry closure',
    sentryInEntry.length === 0,
    `Sentry is in the entry path (${sentryInEntry.join(', ')}); report through src/utils/monitoring.ts, not @sentry/react`
  );
}

// Shell-size plan D2: Session Replay was removed. Its recorder (rrweb) must not come
// back in any chunk, lazy or not.
{
  const replayChunks = allJs.filter((file) => read(file).includes('rrweb'));
  requireThat(
    'no Session Replay in any chunk',
    replayChunks.length === 0,
    `Session Replay code is in the build (${replayChunks.join(', ')}); it was removed on purpose (DECISIONS.md, 2026-11-27)`
  );
}

// Shell-size plan A7: no performance tracing. BrowserTracing names the integration and
// `sentry-trace` is the header tracing adds to requests; neither may be in any chunk.
if (sentryBuiltIn) {
  const tracingChunks = allJs.filter((file) => /BrowserTracing|sentry-trace/.test(read(file)));
  requireThat(
    'no Sentry tracing in any chunk',
    tracingChunks.length === 0,
    `Sentry tracing code is in the build (${tracingChunks.join(', ')}); errors only (DECISIONS.md, 2026-11-27)`
  );
}

// Step 5: the landing page's static import closure is the public shell
// (src/shells/PublicShell.tsx): React, the router, the theme, the landing page, the
// header, the hero's note card and DOMPurify. The app shell loads lazily, and Supabase
// with it. Supabase and Dexie are named chunks (manualChunks in vite.config.ts); the
// rest are recognised by strings that survive minification.
const landingMustNotHold = [
  { name: 'Supabase', test: (file) => /^assets\/vendor-supabase-/.test(file) },
  { name: 'Dexie', test: (file) => /^assets\/vendor-dexie-/.test(file) },
  { name: 'the app shell', test: (file) => /^assets\/AppShell-/.test(file) },
  { name: 'MiniSearch', test: (file) => read(file).includes('MiniSearch') },
  { name: 'react-spring', test: (file) => read(file).includes('SpringValue') },
  { name: 'hash-wasm', test: (file) => read(file).includes('argon2') },
  { name: 'Tiptap', test: (file) => read(file).includes('tiptap') },
];
for (const { name, test } of landingMustNotHold) {
  const found = entry.closure.filter(test);
  requireThat(
    `${name} not in the entry closure`,
    found.length === 0,
    `${name} is in the landing page's path (${found.join(', ')}); import it from the app shell, not the public shell`
  );
}

// Step 3: the changelog data is read only by /changelog. Its longest entries are
// distinctive enough to survive minification; none may appear in the entry path.
const changelogSource = readFileSync(path.join(repoRoot, 'src', 'data', 'changelog.ts'), 'utf8');
const changelogMarkers = [...changelogSource.matchAll(/text: '((?:[^'\\]|\\.){60,})'/g)]
  .map((match) => match[1].replace(/\\'/g, "'"))
  .sort((a, b) => b.length - a.length)
  .slice(0, 3);
assert.ok(changelogMarkers.length === 3, 'Could not read markers from src/data/changelog.ts');
const changelogInEntry = entry.closure.filter((file) =>
  changelogMarkers.some((marker) => read(file).includes(marker))
);
requireThat(
  'changelog not in the entry closure',
  changelogInEntry.length === 0,
  `src/data/changelog.ts is in the entry path (${changelogInEntry.join(', ')}); load it with the Changelog page`
);

// Step 6, the build-time half: the registration code must not be in the entry path.
// e2e-sw/first-visit.spec.ts checks the runtime half (no worker request before load).
const registrationInEntry = entry.closure.filter((file) =>
  /virtual_pwa-register|workbox-window/.test(file)
);
requireThat(
  'service worker registration not in the entry closure',
  registrationInEntry.length === 0,
  `Service worker registration is loaded before load (${registrationInEntry.join(', ')})`
);

// Precache (step 1).
const precacheUrls = readPrecacheUrls(distDir);
const duplicates = [...new Set(precacheUrls.filter((url, index) => precacheUrls.indexOf(url) !== index))];
requireThat(
  `precache lists no URL twice (${precacheUrls.length} entries)`,
  duplicates.length <= budget.precacheDuplicateUrls.limit,
  `Precache lists these URLs more than once: ${duplicates.join(', ')}`
);

const missing = precacheUrls.filter((url) => transferBytes(distDir, url) === null);
assert.equal(missing.length, 0, `Precache lists files that are not in dist/: ${missing.join(', ')}`);

const precacheTotal = [...new Set(precacheUrls)].reduce((sum, url) => sum + transferBytes(distDir, url), 0);
check('precache transfer', precacheTotal, budget.precache);

const forbidden = precacheUrls.filter((url) => budget.precache.forbidden.some((pattern) => new RegExp(pattern).test(url)));
requireThat(
  'precache holds no splash screens or share image',
  forbidden.length === 0,
  `Precache holds files no offline visit reads: ${forbidden.join(', ')}`
);

const heavyPng = precacheUrls.filter(
  (url) => url.endsWith('.png') && transferBytes(distDir, url) > budget.precache.maxPngKB * KB
);
requireThat(
  `precache holds no PNG over ${budget.precache.maxPngKB} KB`,
  heavyPng.length === 0,
  `Precache holds PNGs over ${budget.precache.maxPngKB} KB: ${heavyPng.join(', ')}`
);

const kept = budget.precache.required.filter(
  (pattern) => !precacheUrls.some((url) => new RegExp(pattern).test(url))
);
requireThat(
  'precache keeps the shell icons and font licences',
  kept.length === 0,
  `Precache dropped files the offline shell needs: ${kept.join(', ')}`
);

// Shell-size plan C1: an offline unlock needs the Argon2id worker, or the main-thread
// fallback chunk where no worker runs. Both must be precached.
const kdfFiles = [/^assets\/argon2\.worker-[^/]+\.js$/, /^assets\/vendor-hash-wasm-[^/]+\.js$/];
const kdfMissing = kdfFiles.filter((pattern) => !precacheUrls.some((url) => pattern.test(url)));
requireThat(
  'precache holds the Argon2id worker and its main-thread fallback',
  kdfMissing.length === 0,
  `Precache is missing ${kdfMissing.map(String).join(', ')}; offline unlock would fail`
);

console.log(rows.join('\n'));
if (failures.length) {
  const report = `Bundle budget failed:\n- ${failures.join('\n- ')}\nBudgets: scripts/bundle-budget.json. Reasoning: docs/plans/2026-11-07-first-visit-weight-proposal.md`;
  // CI is the gate, not the deploy. Vercel inlines the production Supabase key, which is
  // incompressible, so its build measures a few hundred bytes more than CI's placeholder
  // build; with limits ratcheted to within 1 KB of the last measurement that difference
  // alone failed every preview deploy. Vercel reports and deploys; GitHub Actions fails.
  if (process.env.VERCEL) {
    console.warn(`\n${report}\nNot enforced on Vercel: the GitHub Actions build is the gate.`);
  } else {
    console.error(`\n${report}`);
    process.exit(1);
  }
} else {
  console.log('Bundle budget assertions passed');
}
