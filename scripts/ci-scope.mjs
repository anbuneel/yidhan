#!/usr/bin/env node
/**
 * Decides whether ci.yml's longer jobs run, and prints `full_tests=true` or `false`.
 * Every doubt answers true: an unknown file, no file list, or a git error.
 *
 * - On a push to main, false skips `full-tests` only. Docs and iOS files no test reads
 *   give false.
 * - On a pull request, false skips every job after `fast-checks`. Android files and docs
 *   no test reads give false. A merge to main still runs the web tests for Android files.
 *
 * docs/setup/ci-workflow.md has the table. src/test/ciScope.test.ts tests the rule.
 */
import { spawnSync } from 'node:child_process';
import { pathToFileURL } from 'node:url';

/**
 * Android files made from, or copied from, the web's sources. A change to one of these
 * runs everything. src/test/ciScope.test.ts fails if the theme script writes one that is
 * missing here.
 */
const COPIED_FROM_WEB = [
  /(^|\/)[^/]*[._]generated\.[^/]+$/,
  /^android\/app\/src\/main\/res\/drawable[^/]*\/logo_[^/]+$/,
  /^android\/app\/src\/main\/res\/mipmap[^/]*\//,
  /^android\/core\/src\/main\/resources\/com\/yidhan\/core\/vault\/passphrase-words\.txt$/,
];

/** Docs no test reads. Tests read README.md and PRODUCT.md. */
function isUnreadDoc(file) {
  if (file === 'README.md' || file === 'PRODUCT.md') return false;
  return file.startsWith('docs/') || /^[^/]+\.md$/.test(file);
}

function isUnreadAndroidFile(file) {
  return file.startsWith('android/') && !COPIED_FROM_WEB.some((pattern) => pattern.test(file));
}

/** `files` is null when git could not list them. A rename must be listed as both paths. */
export function needsFullTests(eventName, files) {
  if (!files) return true;
  if (eventName === 'push') {
    return !files.every((file) => isUnreadDoc(file) || file.startsWith('ios/'));
  }
  if (eventName !== 'pull_request' || files.length === 0) return true;
  return !files.every((file) => isUnreadDoc(file) || isUnreadAndroidFile(file));
}

function git(cwd, ...args) {
  const run = spawnSync('git', args, { cwd, encoding: 'utf8', maxBuffer: 64 * 1024 * 1024 });
  return run.status === 0 ? run.stdout : null;
}

/**
 * The files a run changes, or null. Asks git, not the event: GitHub leaves the per-commit
 * file lists out of the push event it gives Actions.
 *
 * A pull request run checks out GitHub's merge of the branch into main, so the first
 * parent is main and the difference is what the merge would change. The second parent
 * must be the pull request's head, or this is not that merge. ci.yml checks out two
 * commits deep so that both parents are there.
 */
export function changedFiles({ eventName, before, prHead, cwd }) {
  let base;
  if (eventName === 'push') {
    if (!before || git(cwd, 'fetch', '--quiet', '--depth=1', 'origin', before) === null) return null;
    base = before;
  } else {
    if (!prHead || git(cwd, 'rev-parse', '--verify', '--quiet', 'HEAD^2')?.trim() !== prHead) return null;
    base = 'HEAD^1';
  }
  const out = git(cwd, 'diff', '--name-only', '--no-renames', '-z', base, 'HEAD');
  return out === null ? null : out.split('\0').filter(Boolean);
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const eventName = process.env.GITHUB_EVENT_NAME;
  const files = changedFiles({
    eventName,
    before: process.env.BEFORE,
    prHead: process.env.PR_HEAD,
    cwd: process.cwd(),
  });
  console.error(files ? `${files.length} changed files` : 'Could not list the changed files.');
  console.log(`full_tests=${needsFullTests(eventName, files)}`);
}
