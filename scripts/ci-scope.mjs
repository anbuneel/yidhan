#!/usr/bin/env node
/**
 * Decides which of ci.yml's longer jobs run, and prints `full_tests=true` or `false` and
 * `browser_tests=true` or `false`. Every doubt answers true: an unknown file, no file
 * list, or a git error.
 *
 * - On a push to main, `full_tests=false` skips `full-tests` and `coverage` only. Docs and
 *   iOS files no test reads give false, provided no undeployed web file changed since the
 *   last deployed commit (`DEPLOYED`) and that commit is known. `browser_tests` is always true.
 * - On a pull request, `full_tests=false` skips every job but `fast-checks`. Android
 *   files, iOS files and docs no test reads give false. A merge to main still runs the
 *   web tests for Android files.
 * - On a pull request, `browser_tests=false` skips `service-worker`, `perf` and `e2e`.
 *   The files above give false, and so do unit-test files: the unit tests read them and
 *   no browser suite does. The merge to main runs the browser jobs.
 *
 * With `--deploy` it decides for deploy-web.yml, which runs after CI passed on a push to
 * main. It prints `deploy_web=false` when no file the web build reads changed since the
 * last deploy, or when main has since gained such a file that this run did not test.
 *
 * With `--gate` it is the `ci-passed` job: it reads the other jobs' results and fails
 * unless each one succeeded or was skipped by this rule.
 *
 * With `--ios-build` it decides for ios.yml's `build` job: it prints `run_build=false`
 * when no changed file is under `ios/` or `.github/workflows/ios.yml`.
 *
 * docs/setup/ci-workflow.md has the table. src/test/ciScope.test.ts tests the rule.
 */
import { spawnSync } from 'node:child_process';
import { pathToFileURL } from 'node:url';

/**
 * Android and iOS files made from, or copied from, the web's sources. A change to one of
 * these runs everything. src/test/ciScope.test.ts fails if a theme script writes one that
 * is missing here.
 */
const COPIED_FROM_WEB = [
  /(^|\/)[^/]*[._]generated\.[^/]+$/,
  /^android\/app\/src\/main\/res\/drawable[^/]*\/logo_[^/]+$/,
  /^android\/app\/src\/main\/res\/mipmap[^/]*\//,
  /^android\/core\/src\/main\/resources\/com\/yidhan\/core\/vault\/passphrase-words\.txt$/,
  /^ios\/Yidhan\/Assets\.xcassets\/AppIcon\.appiconset\//,
  /^ios\/Yidhan\/Assets\.xcassets\/Logo[^/]*\.imageset\//,
  /^ios\/YidhanCore\/Sources\/YidhanCore\/Resources\/passphrase-words\.txt$/,
];

/** Docs no test reads. Tests read README.md and PRODUCT.md. */
function isUnreadDoc(file) {
  if (file === 'README.md' || file === 'PRODUCT.md') return false;
  return file.startsWith('docs/') || /^[^/]+\.md$/.test(file);
}

/** The apps' own workflows. No web job reads them, and each runs itself when it changes. */
const APP_WORKFLOWS = ['.github/workflows/android.yml', '.github/workflows/ios.yml'];

/** A file of a native app that the web neither writes nor reads, or an app's workflow. */
function isUnreadAppFile(file) {
  if (APP_WORKFLOWS.includes(file)) return true;
  return (file.startsWith('android/') || file.startsWith('ios/')) && !COPIED_FROM_WEB.some((pattern) => pattern.test(file));
}

/**
 * Files only the unit tests read: a test, a helper in src/test/, or a contract fixture.
 * The build leaves them out and no browser suite opens them. src/test/ciScope.test.ts
 * fails if either stops being true.
 */
function isUnitTestFile(file) {
  return (
    file.startsWith('tests/contract-fixtures/') ||
    file.startsWith('src/test/') ||
    /^src\/.+\.test\.tsx?$/.test(file)
  );
}

/**
 * `files` is null when git could not list them. A rename must be listed as both paths.
 * On a push to main, `sinceDeployed` lists what changed since the last deployed commit (or
 * is null when unknown or unfetchable): any pending web file, or an unknown deploy record,
 * runs the unit tests so a later docs or iOS push cannot carry a failed web change into a
 * deploy.
 */
export function needsFullTests(eventName, files, sinceDeployed = files) {
  if (!files) return true;
  if (eventName === 'push') {
    if (!sinceDeployed || sinceDeployed.some(isWebFile)) return true;
    return !files.every((file) => isUnreadDoc(file) || (file.startsWith('ios/') && isUnreadAppFile(file)));
  }
  if (eventName !== 'pull_request' || files.length === 0) return true;
  return !files.every((file) => isUnreadDoc(file) || isUnreadAppFile(file));
}

/** False only on a pull request whose every file is a unit-test file or one the full tests skip. */
export function needsBrowserTests(eventName, files) {
  if (eventName !== 'pull_request' || !files || files.length === 0) return true;
  return !files.every((file) => isUnreadDoc(file) || isUnreadAppFile(file) || isUnitTestFile(file));
}

/**
 * True unless every changed file is outside `ios/` and `.github/workflows/ios.yml`.
 * Every doubt answers true: an unknown file list, an empty list, or a git error.
 */
export function needsIosBuild(files) {
  if (!files || files.length === 0) return true;
  return files.some((file) => file.startsWith('ios/') || file === '.github/workflows/ios.yml');
}

/** The web build leaves out docs, app files, unit-test files and .github/. */
function isWebFile(file) {
  return !(isUnreadDoc(file) || isUnreadAppFile(file) || isUnitTestFile(file) || file.startsWith('.github/'));
}

/**
 * What deploy-web.yml does after CI passed on a commit of main.
 *
 * `sinceDeployed` lists the files between the last deployed commit and the tested one, or
 * is null when that is unknown. It is measured from the last deploy and not from the push
 * before, so a web change whose own run failed, or was replaced while waiting in CI's
 * queue, goes out with the next commit that passes.
 *
 * `sinceTested` lists the files main has gained since the tested commit. The deploy hook
 * builds the newest commit on main, so a web file there means this run must not deploy:
 * that file's own run will.
 */
export function deployAfterCi({ sinceDeployed, sinceTested }) {
  if (sinceDeployed && !sinceDeployed.some(isWebFile)) return 'unchanged';
  if (!sinceTested || sinceTested.some(isWebFile)) return 'superseded';
  return 'deploy';
}

/**
 * The jobs `full_tests=false` skips on every event, the one it skips on a pull request
 * only, and the ones `browser_tests=false` skips on a pull request.
 */
const SKIPPED_BY_RULE = ['full-tests', 'coverage'];
const SKIPPED_ON_A_PR = ['database'];
const BROWSER_JOBS = ['service-worker', 'perf', 'e2e'];

/**
 * The jobs that keep `ci-passed` from passing. `needs` is the workflow's `needs` context:
 * job name to `{ result }`. A job passes if it succeeded, or if it was skipped and this
 * rule is what skipped it. A failed, cancelled or otherwise skipped job is named.
 */
export function gateFailures({ eventName, fullTests, browserTests, needs }) {
  const jobs = Object.entries(needs ?? {});
  if (jobs.length === 0) return ['no jobs'];
  const skipped = fullTests === 'false';
  const onPr = eventName === 'pull_request';
  const maySkip = (job) =>
    (skipped && (SKIPPED_BY_RULE.includes(job) || (onPr && SKIPPED_ON_A_PR.includes(job)))) ||
    (onPr && browserTests === 'false' && BROWSER_JOBS.includes(job));
  return jobs
    .filter(([job, { result }]) => result !== 'success' && !(result === 'skipped' && maySkip(job)))
    .map(([job]) => job);
}

function git(cwd, ...args) {
  const run = spawnSync('git', args, { cwd, encoding: 'utf8', maxBuffer: 64 * 1024 * 1024 });
  return run.status === 0 ? run.stdout : null;
}

/** Ensures `commit` is in the local object store, fetching one commit from origin if needed. */
function ensureCommit(cwd, commit) {
  if (!commit || commit.startsWith('-')) return false;
  if (git(cwd, 'cat-file', '-e', `${commit}^{commit}`) !== null) return true;
  return git(cwd, 'fetch', '--quiet', '--depth=1', 'origin', commit) !== null;
}

/**
 * The files changed between `base` and `HEAD`, fetching `base` shallowly from origin if
 * needed, or null when `base` is missing or cannot be fetched.
 */
function filesSince(cwd, base) {
  if (!ensureCommit(cwd, base)) return null;
  return filesBetween(cwd, base, 'HEAD');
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
  if (eventName === 'push') {
    return filesSince(cwd, before);
  }
  if (!prHead || git(cwd, 'rev-parse', '--verify', '--quiet', 'HEAD^2')?.trim() !== prHead) return null;
  return filesBetween(cwd, 'HEAD^1', 'HEAD');
}

/** The files that differ between two commits, both sides of a rename included, or null. */
export function filesBetween(cwd, base, head) {
  if (!base || !head) return null;
  const out = git(cwd, 'diff', '--name-only', '--no-renames', '-z', base, head);
  return out === null ? null : out.split('\0').filter(Boolean);
}

const isMain = process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href;

if (isMain && process.argv.includes('--gate')) {
  let needs = null;
  try {
    needs = JSON.parse(process.env.NEEDS ?? '');
  } catch {
    // Reported below as "no jobs".
  }
  for (const [job, { result }] of Object.entries(needs ?? {})) console.log(`${job}: ${result}`);
  const failed = gateFailures({
    eventName: process.env.GITHUB_EVENT_NAME,
    fullTests: process.env.FULL_TESTS,
    browserTests: process.env.BROWSER_TESTS,
    needs,
  });
  if (failed.length > 0) {
    console.log(`::error::Not passed: ${failed.join(', ')}`);
    process.exit(1);
  }
  console.log('Every job passed, or was skipped by scripts/ci-scope.mjs.');
} else if (isMain && process.argv.includes('--deploy')) {
  const cwd = process.cwd();
  const { TESTED, DEPLOYED } = process.env;
  const head = git(cwd, 'fetch', '--quiet', 'origin', 'main') === null ? null : 'FETCH_HEAD';
  const sinceTested = filesBetween(cwd, TESTED, head);
  // Without this list nothing shows that the hook would build what CI tested.
  if (!sinceTested) {
    console.error('::error::Could not compare the tested commit with main. Nothing was deployed.');
    process.exit(1);
  }
  const decision = deployAfterCi({ sinceDeployed: filesBetween(cwd, DEPLOYED, TESTED), sinceTested });
  console.error(
    {
      deploy: 'Deploying main.',
      unchanged: 'No file the web build reads changed since the last deploy.',
      superseded: 'main has newer web files that this run did not test. Their own run deploys them.',
    }[decision],
  );
  console.log(`deploy_web=${decision === 'deploy'}`);
} else if (isMain && process.argv.includes('--ios-build')) {
  const files = changedFiles({
    eventName: process.env.GITHUB_EVENT_NAME,
    before: process.env.BEFORE,
    prHead: process.env.PR_HEAD,
    cwd: process.cwd(),
  });
  console.error(files ? `${files.length} changed files` : 'Could not list the changed files.');
  console.log(`run_build=${needsIosBuild(files)}`);
} else if (isMain) {
  const eventName = process.env.GITHUB_EVENT_NAME;
  const cwd = process.cwd();
  const files = changedFiles({
    eventName,
    before: process.env.BEFORE,
    prHead: process.env.PR_HEAD,
    cwd,
  });
  const sinceDeployed = eventName === 'push' ? filesSince(cwd, process.env.DEPLOYED) : files;
  console.error(files ? `${files.length} changed files` : 'Could not list the changed files.');
  if (eventName === 'push') {
    console.error(
      sinceDeployed
        ? `${sinceDeployed.length} changed files since last deploy`
        : 'Could not list the files changed since the last deploy.',
    );
  }
  console.log(`full_tests=${needsFullTests(eventName, files, sinceDeployed)}`);
  console.log(`browser_tests=${needsBrowserTests(eventName, files)}`);
}
