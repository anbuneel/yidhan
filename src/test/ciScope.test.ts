import { execFileSync } from 'node:child_process';
import { mkdirSync, mkdtempSync, readdirSync, readFileSync, renameSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { changedFiles, gateFailures, needsFullTests } from '../../scripts/ci-scope.mjs';
import { generateThemeAndroid } from '../../scripts/theme-kotlin';
import { THEME_SWIFT_PATH } from '../../scripts/theme-swift';

const root = resolve(__dirname, '../..');
const KOTLIN = 'android/app/src/main/kotlin/com/yidhan/app/MainActivity.kt';
const SWIFT = 'ios/Yidhan/App.swift';
const pr = (...files: string[]) => needsFullTests('pull_request', files);
const push = (...files: string[]) => needsFullTests('push', files);

describe('a pull request that must run everything', () => {
  it.each([
    'src/App.tsx',
    'tests/contract-fixtures/kotlin-vectors.json',
    'android/app/src/main/res/drawable/logo_leaf.xml',
    'android/app/src/main/res/mipmap-hdpi/ic_launcher_foreground.png',
    'android/core/src/main/resources/com/yidhan/core/vault/passphrase-words.txt',
    'ios/Yidhan/Theme/Theme.generated.swift',
    'ios/YidhanCore/Sources/YidhanCore/Anything.generated.swift',
    'ios/Yidhan/Assets.xcassets/AppIcon.appiconset/AppIcon.png',
    'ios/Yidhan/Assets.xcassets/AppIcon.appiconset/Contents.json',
    'ios/Yidhan/Assets.xcassets/LogoLeaf.imageset/logo-leaf.svg',
    'ios/YidhanCore/Sources/YidhanCore/Resources/passphrase-words.txt',
    'iosish/file.swift',
    'package.json',
    'package-lock.json',
    'vercel.json',
    '.github/workflows/ci.yml',
    '.github/workflows/android.yml',
    'scripts/ci-scope.mjs',
    'supabase/migrations/a.sql',
    'e2e/auth.spec.ts',
    'README.md',
    'PRODUCT.md',
    'LICENSE',
    'some-new-folder/file.md',
    'androidish/file.kt',
  ])('one Android file plus %s', (file) => {
    expect(pr(KOTLIN, file)).toBe(true);
    expect(pr(SWIFT, file)).toBe(true);
    expect(pr(file)).toBe(true);
  });

  it('the iOS theme file the web script writes', () => {
    expect(THEME_SWIFT_PATH.startsWith('ios/')).toBe(true);
    expect(pr(SWIFT, THEME_SWIFT_PATH)).toBe(true);
    expect(pr(THEME_SWIFT_PATH)).toBe(true);
  });

  it('every Android theme file the web script writes', () => {
    const written = Object.keys(generateThemeAndroid());
    expect(written.length).toBeGreaterThan(0);
    for (const file of written) expect(pr(KOTLIN, file), file).toBe(true);
  });

  it('an empty list, a failed diff, or an event the rule does not know', () => {
    expect(pr()).toBe(true);
    expect(needsFullTests('pull_request', null)).toBe(true);
    expect(needsFullTests('push', null)).toBe(true);
    expect(needsFullTests('workflow_dispatch', [KOTLIN])).toBe(true);
    expect(needsFullTests(undefined, [KOTLIN])).toBe(true);
  });
});

describe('a pull request that skips the web jobs', () => {
  it('Android files, docs no test reads, or both', () => {
    expect(pr(KOTLIN)).toBe(false);
    expect(pr(KOTLIN, 'android/gradle/libs.versions.toml', 'DECISIONS.md', 'docs/progress.md')).toBe(false);
    expect(pr('docs/progress.md')).toBe(false);
  });

  it('iOS files the web does not write, alone or beside Android files and docs', () => {
    expect(pr(SWIFT)).toBe(false);
    expect(pr(SWIFT, 'ios/Yidhan.xcodeproj/project.pbxproj', 'ios/YidhanCore/Package.swift')).toBe(false);
    expect(pr(SWIFT, 'ios/Yidhan/Assets.xcassets/Leaf.imageset/leaf.pdf', 'ios/Yidhan/Fonts/A.ttf')).toBe(false);
    expect(pr(SWIFT, KOTLIN, 'docs/progress.md', 'DECISIONS.md')).toBe(false);
  });
});

describe('a push to main', () => {
  it('runs the full tests for an Android file', () => {
    expect(push(KOTLIN)).toBe(true);
    expect(push('docs/progress.md', KOTLIN)).toBe(true);
  });

  it('keeps the rule it had for docs and iOS files', () => {
    expect(push('docs/progress.md', 'DECISIONS.md', 'ios/Yidhan/App.swift')).toBe(false);
    expect(push()).toBe(false);
    for (const file of ['README.md', 'PRODUCT.md', 'src/App.tsx', 'tests/contract-fixtures/a.json', 'LICENSE']) {
      expect(push('docs/progress.md', file), file).toBe(true);
    }
  });
});

describe('the changed files git reports', () => {
  let cwd: string;
  const git = (...args: string[]) =>
    execFileSync('git', ['-c', 'user.name=t', '-c', 'user.email=t@example.invalid', '-c', 'commit.gpgsign=false', ...args], {
      cwd,
      encoding: 'utf8',
      stdio: 'pipe',
    }).trim();
  const write = (file: string, text: string) => {
    mkdirSync(dirname(join(cwd, file)), { recursive: true });
    writeFileSync(join(cwd, file), text);
  };
  const commit = () => {
    git('add', '-A');
    git('commit', '--quiet', '--allow-empty', '-m', 'x');
    return git('rev-parse', 'HEAD');
  };
  /** Commits `change` on a branch, moves main on, and checks out the merge, as GitHub does. */
  const mergePr = (change: () => void) => {
    git('checkout', '--quiet', '-b', 'pr');
    change();
    const prHead = commit();
    git('checkout', '--quiet', 'main');
    write('later.ts', 'main moved on');
    commit();
    git('merge', '--quiet', '--no-ff', '-m', 'merge', 'pr');
    return prHead;
  };
  const list = (prHead?: string) => changedFiles({ eventName: 'pull_request', prHead, cwd });

  beforeEach(() => {
    cwd = mkdtempSync(join(tmpdir(), 'ci-scope-'));
    git('init', '--quiet', '-b', 'main');
    write('src/moved.ts', 'the same words in both places\n'.repeat(20));
    commit();
  });
  afterEach(() => rmSync(cwd, { recursive: true, force: true }));

  it("lists the pull request's files and not what main gained since", () => {
    const head = mergePr(() => write('android/a.kt', 'a'));
    expect(list(head)).toEqual(['android/a.kt']);
  });

  it('lists both paths of a rename out of src/', () => {
    const head = mergePr(() => {
      mkdirSync(join(cwd, 'android'));
      renameSync(join(cwd, 'src/moved.ts'), join(cwd, 'android/moved.ts'));
    });
    const files = list(head);
    expect(files).toEqual(['android/moved.ts', 'src/moved.ts']);
    expect(needsFullTests('pull_request', files)).toBe(true);
  });

  it('gives no list when the checkout is not the merge of this pull request', () => {
    const notAMerge = git('rev-parse', 'HEAD');
    expect(list(notAMerge)).toBeNull();
    mergePr(() => write('android/a.kt', 'a'));
    expect(list(notAMerge)).toBeNull();
    expect(list(undefined)).toBeNull();
  });

  it('gives an empty list for a pull request that changes nothing', () => {
    expect(list(mergePr(() => {}))).toEqual([]);
  });

  it('compares a push with the commit before it, and gives no list without one', () => {
    git('remote', 'add', 'origin', cwd);
    const before = git('rev-parse', 'HEAD');
    write('docs/a.md', 'a');
    commit();
    expect(changedFiles({ eventName: 'push', before, cwd })).toEqual(['docs/a.md']);
    expect(changedFiles({ eventName: 'push', before: '0'.repeat(40), cwd })).toBeNull();
    expect(changedFiles({ eventName: 'push', before: '', cwd })).toBeNull();
  });
});

describe('the rule matches what the tests read', () => {
  // If this fails, a test now reads a file the rule skips. Add that file to
  // scripts/ci-scope.mjs, then to the list here.
  it('no web test names a path in android/, ios/ or docs/', () => {
    const tests = ['src', 'e2e', 'e2e-sw', 'e2e-perf', 'supabase/tests'].flatMap((dir) =>
      readdirSync(join(root, dir), { recursive: true, encoding: 'utf8' })
        .filter((file) => dir !== 'src' || /\.test\.tsx?$/.test(file))
        .filter((file) => /\.(ts|tsx|mjs)$/.test(file) && !file.endsWith('ciScope.test.ts'))
        .map((file) => join(dir, file)),
    );
    expect(tests.length).toBeGreaterThan(100);
    const hits = tests.filter((file) => /['"](\.{1,2}\/)*(android|ios|docs)\//.test(readFileSync(join(root, file), 'utf8')));
    expect(hits).toEqual([]);
  });
});

describe('the ci-passed check', () => {
  const all = (result: string) =>
    Object.fromEntries(
      ['scope', 'fast-checks', 'full-tests', 'coverage', 'database', 'service-worker', 'perf', 'e2e'].map((job) => [job, { result }]),
    );
  const gate = (eventName: string, fullTests: string, changed: Record<string, string> = {}) =>
    gateFailures({
      eventName,
      fullTests,
      needs: { ...all('success'), ...Object.fromEntries(Object.entries(changed).map(([job, result]) => [job, { result }])) },
    });
  const WEB = { 'full-tests': 'skipped', coverage: 'skipped', database: 'skipped', 'service-worker': 'skipped', perf: 'skipped', e2e: 'skipped' };

  it('passes when every job succeeded', () => {
    expect(gate('pull_request', 'true')).toEqual([]);
    expect(gate('push', 'true')).toEqual([]);
  });

  it('passes a pull request whose web jobs the rule skipped', () => {
    expect(gate('pull_request', 'false', WEB)).toEqual([]);
  });

  it('passes a push whose unit tests the rule skipped, and no other job', () => {
    expect(gate('push', 'false', { 'full-tests': 'skipped', coverage: 'skipped' })).toEqual([]);
    expect(gate('push', 'false', WEB)).toEqual(['database', 'service-worker', 'perf', 'e2e']);
  });

  it.each(['failure', 'cancelled'])('fails on a %s job, whatever the rule said', (result) => {
    for (const job of Object.keys(all('success'))) {
      expect(gate('pull_request', 'true', { [job]: result }), job).toEqual([job]);
      expect(gate('pull_request', 'false', { ...WEB, [job]: result }), job).toEqual([job]);
    }
  });

  it('fails on a skip the rule did not ask for', () => {
    expect(gate('pull_request', 'true', WEB)).toEqual(Object.keys(WEB));
    expect(gate('pull_request', '', WEB)).toEqual(Object.keys(WEB));
    expect(gate('pull_request', 'false', { scope: 'skipped' })).toEqual(['scope']);
    expect(gate('pull_request', 'false', { 'fast-checks': 'skipped' })).toEqual(['fast-checks']);
    expect(gate('workflow_dispatch', 'false', WEB)).toEqual(['database', 'service-worker', 'perf', 'e2e']);
  });

  it('fails when it is told nothing', () => {
    expect(gateFailures({ eventName: 'pull_request', fullTests: 'true', needs: {} })).toEqual(['no jobs']);
    expect(gateFailures({ eventName: 'pull_request', fullTests: 'true', needs: null })).toEqual(['no jobs']);
  });
});
