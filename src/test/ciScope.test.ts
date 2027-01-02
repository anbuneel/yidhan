import { execFileSync } from 'node:child_process';
import { mkdirSync, mkdtempSync, readdirSync, readFileSync, renameSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import {
  changedFiles,
  deployAfterCi,
  filesBetween,
  gateFailures,
  needsBrowserTests,
  needsFullTests,
  needsIosBuild,
} from '../../scripts/ci-scope.mjs';
import { generateThemeAndroid } from '../../scripts/theme-kotlin';
import { THEME_SWIFT_PATH } from '../../scripts/theme-swift';

const root = resolve(__dirname, '../..');
const KOTLIN = 'android/app/src/main/kotlin/com/yidhan/app/MainActivity.kt';
const SWIFT = 'ios/Yidhan/App.swift';
const pr = (...files: string[]) => needsFullTests('pull_request', files);
const push = (...files: string[]) => needsFullTests('push', files);
const prBrowser = (...files: string[]) => needsBrowserTests('pull_request', files);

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
    '.github/workflows/deploy-web.yml',
    '.github/workflows/claude.yml',
    '.github/workflows/android.yml.bak',
    '.github/android.yml',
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

  it("the apps' own workflows, alone or beside app files", () => {
    for (const file of ['.github/workflows/android.yml', '.github/workflows/ios.yml']) {
      expect(pr(file), file).toBe(false);
      expect(pr(KOTLIN, SWIFT, 'DECISIONS.md', file), file).toBe(false);
      expect(prBrowser(file), file).toBe(false);
      expect(prBrowser(KOTLIN, 'tests/contract-fixtures/kotlin-note-html.json', file), file).toBe(false);
      expect(push(file), file).toBe(true);
    }
  });

  it('iOS files the web does not write, alone or beside Android files and docs', () => {
    expect(pr(SWIFT)).toBe(false);
    expect(pr(SWIFT, 'ios/Yidhan.xcodeproj/project.pbxproj', 'ios/YidhanCore/Package.swift')).toBe(false);
    expect(pr(SWIFT, 'ios/Yidhan/Assets.xcassets/Leaf.imageset/leaf.pdf', 'ios/Yidhan/Fonts/A.ttf')).toBe(false);
    expect(pr(SWIFT, KOTLIN, 'docs/progress.md', 'DECISIONS.md')).toBe(false);
  });
});

describe('a pull request of only unit-test files', () => {
  const UNIT = [
    'tests/contract-fixtures/kotlin-note-html.json',
    'src/components/kotlinNoteHtml.test.tsx',
    'src/utils/swiftBackupImport.test.ts',
    'src/test/noteEditorMount.tsx',
    'src/test/fixtures/a.json',
  ];

  it('runs the unit tests and skips the browser jobs', () => {
    for (const file of UNIT) {
      expect(pr(file), file).toBe(true);
      expect(prBrowser(file), file).toBe(false);
      expect(prBrowser(KOTLIN, SWIFT, 'DECISIONS.md', file), file).toBe(false);
    }
    expect(prBrowser(...UNIT)).toBe(false);
  });

  it('skips the browser jobs whenever it skips the unit tests', () => {
    expect(prBrowser(KOTLIN)).toBe(false);
    expect(prBrowser(SWIFT, 'docs/progress.md')).toBe(false);
  });

  it.each([
    'src/App.tsx',
    'src/test.ts',
    'src/testing/helper.ts',
    'src/components/__snapshots__/A.test.tsx.snap',
    'tests/manual/checklist.md',
    'tests/contract-fixtures.json',
    'e2e/auth.spec.ts',
    'e2e-sw/update.spec.ts',
    'supabase/tests/account-vaults.test.mjs',
    'scripts/ci-scope.test.ts',
    'package.json',
    '.github/workflows/ci.yml',
    'android/app/src/main/res/drawable/logo_leaf.xml',
    'README.md',
  ])('runs the browser jobs for %s', (file) => {
    expect(prBrowser(file)).toBe(true);
    expect(prBrowser(...UNIT, KOTLIN, file)).toBe(true);
  });

  it('runs the browser jobs on a push, an empty list, a failed diff or an unknown event', () => {
    expect(needsBrowserTests('push', UNIT)).toBe(true);
    expect(needsBrowserTests('push', ['docs/progress.md'])).toBe(true);
    expect(prBrowser()).toBe(true);
    expect(needsBrowserTests('pull_request', null)).toBe(true);
    expect(needsBrowserTests('workflow_dispatch', UNIT)).toBe(true);
    expect(needsBrowserTests(undefined, UNIT)).toBe(true);
  });
});

describe('a push to main', () => {
  it('runs the full tests for an Android file', () => {
    expect(push(KOTLIN)).toBe(true);
    expect(push('docs/progress.md', KOTLIN)).toBe(true);
  });

  it('keeps the rule it had for docs and unread iOS files', () => {
    expect(push('docs/progress.md', 'DECISIONS.md', 'ios/Yidhan/App.swift')).toBe(false);
    expect(push()).toBe(false);
    for (const file of ['README.md', 'PRODUCT.md', 'src/App.tsx', 'tests/contract-fixtures/a.json', 'LICENSE']) {
      expect(push('docs/progress.md', file), file).toBe(true);
    }
  });

  it('runs the full tests for a docs or iOS push when an undeployed web change is pending', () => {
    // Sequence: web change lands and fails unit tests (not deployed), then a docs-only or
    // iOS-only push follows. deployAfterCi sees the pending web change and would deploy, so
    // scope must not skip full-tests/coverage.
    const sinceDeployed = ['src/App.tsx', 'docs/progress.md'];
    expect(deployAfterCi({ sinceDeployed, sinceTested: [] })).toBe('deploy');
    expect(needsFullTests('push', ['docs/progress.md'], sinceDeployed)).toBe(true);
    expect(needsFullTests('push', [SWIFT], ['src/App.tsx', SWIFT])).toBe(true);
    expect(needsFullTests('push', [], ['src/App.tsx'])).toBe(true);
  });

  it('runs the full tests for every file that triggers a web deploy, including web-copied iOS files', () => {
    for (const file of [
      'src/App.tsx',
      'vercel.json',
      'README.md',
      'ios/Yidhan/Theme/Theme.generated.swift',
      'ios/Yidhan/Assets.xcassets/AppIcon.appiconset/AppIcon.png',
      'ios/YidhanCore/Sources/YidhanCore/Resources/passphrase-words.txt',
      'android/app/src/main/res/drawable/logo_leaf.xml',
    ]) {
      expect(deployAfterCi({ sinceDeployed: [file], sinceTested: [] }), file).toBe('deploy');
      expect(push(file), file).toBe(true);
      expect(needsFullTests('push', ['docs/progress.md'], [file, 'docs/progress.md']), file).toBe(true);
    }
  });

  it('runs the full tests when the last deployed commit is unknown or could not be fetched', () => {
    expect(needsFullTests('push', ['docs/progress.md'], null)).toBe(true);
    expect(needsFullTests('push', [SWIFT], null)).toBe(true);
    expect(needsFullTests('push', [], null)).toBe(true);
  });

  it('still skips the full tests for a docs or iOS push when no undeployed web change is pending', () => {
    expect(needsFullTests('push', ['docs/progress.md'], ['docs/progress.md'])).toBe(false);
    expect(needsFullTests('push', ['docs/progress.md'], ['docs/a.md', SWIFT, 'docs/progress.md'])).toBe(false);
    // An Android merge or unit-test push does not advance the web deploy record; a later
    // docs-only push still has no undeployed web change and must keep skipping unit tests.
    const nonWebSinceDeployed = [KOTLIN, 'src/test/noteEditorMount.tsx', '.github/workflows/ci.yml', 'docs/progress.md'];
    expect(deployAfterCi({ sinceDeployed: nonWebSinceDeployed, sinceTested: [] })).toBe('unchanged');
    expect(needsFullTests('push', ['docs/progress.md'], nonWebSinceDeployed)).toBe(false);
    expect(needsFullTests('push', [SWIFT], nonWebSinceDeployed)).toBe(false);
  });

  it('still runs the full tests when re-running CI on an already-deployed web commit', () => {
    expect(needsFullTests('push', ['src/App.tsx'], [])).toBe(true);
  });
});

describe('the deploy after CI passed on main', () => {
  const decide = (sinceDeployed: string[] | null, sinceTested: string[] | null = []) =>
    deployAfterCi({ sinceDeployed, sinceTested });
  const deploy = (...files: string[]) => decide(files);

  it('skips the deploy for app files, docs, unit-test files and .github/', () => {
    expect(deploy(KOTLIN)).toBe('unchanged');
    expect(deploy(SWIFT, 'docs/progress.md', 'DECISIONS.md')).toBe('unchanged');
    expect(deploy(KOTLIN, 'tests/contract-fixtures/kotlin-note-html.json', 'src/components/kotlinNoteHtml.test.tsx')).toBe('unchanged');
    expect(deploy(KOTLIN, '.github/workflows/android.yml', 'src/test/noteEditorMount.tsx')).toBe('unchanged');
    expect(deploy()).toBe('unchanged');
  });

  it.each([
    'src/App.tsx',
    'src/index.css',
    'public/changelog.html',
    'index.html',
    'vercel.json',
    'package.json',
    'package-lock.json',
    'vite.config.ts',
    'scripts/public-page-documents.mjs',
    'supabase/migrations/a.sql',
    'README.md',
    'ios/Yidhan/Theme/Theme.generated.swift',
    'android/app/src/main/res/drawable/logo_leaf.xml',
    'some-new-folder/file.txt',
  ])('deploys for %s', (file) => {
    expect(deploy(file)).toBe('deploy');
    expect(deploy(KOTLIN, 'docs/progress.md', file)).toBe('deploy');
  });

  it('deploys when the last deploy is unknown', () => {
    expect(decide(null)).toBe('deploy');
  });

  // The web change is still undeployed when a later docs-only commit is the one that passed.
  it('deploys a waiting web change on the run of a later docs push', () => {
    expect(decide(['src/App.tsx', 'docs/progress.md'])).toBe('deploy');
  });

  it('deploys when main has since gained only files the build leaves out', () => {
    expect(decide(['src/App.tsx'], ['docs/progress.md', KOTLIN])).toBe('deploy');
  });

  it('leaves it to the newer run when main has web files CI has not passed here', () => {
    expect(decide(['src/App.tsx'], ['src/main.tsx'])).toBe('superseded');
    expect(decide(null, ['src/main.tsx'])).toBe('superseded');
    expect(decide(['src/App.tsx'], null)).toBe('superseded');
  });

  it('is the only thing that deploys: vercel.json turns off every automatic deployment', () => {
    const vercel = JSON.parse(readFileSync(join(root, 'vercel.json'), 'utf8'));
    expect(vercel.git.deploymentEnabled).toBe(false);
    const workflow = readFileSync(join(root, '.github/workflows/deploy-web.yml'), 'utf8');
    expect(workflow).toContain('secrets.VERCEL_DEPLOY_HOOK_URL');
    expect(workflow).toContain('node scripts/ci-scope.mjs --deploy');
  });

  it('deploys only after the CI workflow succeeded for a push', () => {
    const workflow = readFileSync(join(root, '.github/workflows/deploy-web.yml'), 'utf8');
    const ci = readFileSync(join(root, '.github/workflows/ci.yml'), 'utf8');
    expect(ci).toMatch(/^name: CI$/m);
    expect(workflow).toContain('workflows: [CI]');
    expect(workflow).toContain("github.event.workflow_run.conclusion == 'success'");
    expect(workflow).toContain("github.event.workflow_run.event == 'push'");
    expect(workflow).not.toMatch(/^ {2}push:/m);
  });

  // A concurrency group drops the older waiting run. A dropped run of web files, followed
  // by a run of docs, would leave the web change undeployed.
  it('runs for every push: the workflow has no concurrency group', () => {
    const workflow = readFileSync(join(root, '.github/workflows/deploy-web.yml'), 'utf8');
    expect(workflow).not.toMatch(/^\s*concurrency:/m);
  });
});

describe('the sharded jobs in ci.yml', () => {
  const workflow = readFileSync(join(root, '.github/workflows/ci.yml'), 'utf8');
  const job = (name: string) => {
    const start = workflow.indexOf(`\n  ${name}:\n`);
    expect(start, name).toBeGreaterThan(-1);
    const next = workflow.slice(start + 1).search(/\n {2}[a-z][a-z-]*:\n/);
    return workflow.slice(start, next === -1 ? undefined : start + 1 + next);
  };

  // A wrong total skips tests or runs them twice, and the suite stays green.
  it.each([
    ['full-tests', 3],
    ['e2e', 4],
  ])('%s names its shard total the same way three times', (name, total) => {
    const text = job(name as string);
    const shards = Array.from({ length: total as number }, (_, i) => i + 1).join(', ');
    expect(text).toContain(`shard: [${shards}]`);
    expect(text).toContain(`name: ${name} (\${{ matrix.shard }}/${total})`);
    expect(text).toContain(`--shard=\${{ matrix.shard }}/${total}`);
    expect(text.match(/--shard=/g)).toHaveLength(1);
  });

  // Shards on one account see each other's notes, and the empty-library test never runs.
  it('gives each e2e shard its own account and never the unnumbered one', () => {
    const text = job('e2e');
    for (const key of ['EMAIL', 'PASSWORD', 'PASSPHRASE']) {
      expect(text).toContain(`E2E_TEST_${key}: \${{ secrets[format('E2E_TEST_${key}_{0}', matrix.shard)] }}`);
      expect(text).not.toMatch(new RegExp(`E2E_TEST_${key}: \\$\\{\\{ secrets\\.E2E_TEST_${key} \\}\\}`));
    }
    for (const shard of [1, 2, 3, 4]) expect(text).toContain(`secrets.E2E_TEST_PASSWORD_${shard} != ''`);
    expect(text).not.toContain("secrets.E2E_TEST_PASSWORD_5");
  });

  // A cancelled run never reaches globalTeardown, so its notes would stay in the account.
  it('cleans up after a cancelled e2e run, from the list the suite wrote', () => {
    const text = job('e2e');
    const suite = text.indexOf('run: npm run e2e');
    const cleanup = text.indexOf('run: node e2e/createdRows.mjs');
    expect(cleanup).toBeGreaterThan(suite);
    expect(text.slice(suite, cleanup)).toContain("if: always() && steps.creds.outputs.authenticated == 'true'");
    expect(text.match(/E2E_CREATED_ROWS_FILE: \$\{\{ runner\.temp \}\}\/e2e-created-rows\.jsonl/g)).toHaveLength(2);
  });

  it('runs contract-checks on every run without waiting for scope, and requires it in ci-passed', () => {
    const contract = job('contract-checks');
    expect(contract).not.toMatch(/^\s*needs:/m);
    expect(contract).not.toMatch(/^\s*if:/m);
    expect(contract).toContain('npm run contract:check');
    const passed = job('ci-passed');
    expect(passed).toMatch(/needs:\s*\[[^\]]*contract-checks[^\]]*\]/);
  });

  it('gives scope read access to deployments and looks up web-deploy-hook on push', () => {
    const scope = job('scope');
    const deployWorkflow = readFileSync(join(root, '.github/workflows/deploy-web.yml'), 'utf8');
    expect(deployWorkflow).toContain('DEPLOY_ENVIRONMENT: web-deploy-hook');
    expect(scope).toMatch(/^\s*permissions:/m);
    expect(scope).toMatch(/^\s*contents:\s*read$/m);
    expect(scope).toMatch(/^\s*deployments:\s*read$/m);
    expect(scope).toContain('DEPLOY_ENVIRONMENT: web-deploy-hook');
    expect(scope).toContain('GH_TOKEN: ${{ github.token }}');
    expect(scope).toContain('deployments?environment=$DEPLOY_ENVIRONMENT&per_page=1');
    expect(scope).toContain('DEPLOYED=');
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

  it('lists what differs from the last deployed commit, across several pushes', () => {
    const deployed = git('rev-parse', 'HEAD');
    write('src/a.ts', 'a');
    commit();
    write('docs/a.md', 'a');
    commit();
    expect(filesBetween(cwd, deployed, 'HEAD')).toEqual(['docs/a.md', 'src/a.ts']);
    expect(filesBetween(cwd, '', 'HEAD')).toBeNull();
    expect(filesBetween(cwd, '0'.repeat(40), 'HEAD')).toBeNull();
  });

  describe('CLI push scope from a shallow clone', () => {
    const scriptPath = join(root, 'scripts/ci-scope.mjs');
    const runScope = (repoDir: string, env: Record<string, string>) =>
      execFileSync(process.execPath, [scriptPath], {
        cwd: repoDir,
        encoding: 'utf8',
        stdio: 'pipe',
        env: { ...process.env, ...env },
      }).trim();

    /** Clones `cwd` via a bare origin at depth 2, as ci.yml's scope job does. */
    const shallowClone = () => {
      const originDir = mkdtempSync(join(tmpdir(), 'ci-scope-origin-'));
      const cloneDir = mkdtempSync(join(tmpdir(), 'ci-scope-shallow-'));
      execFileSync('git', ['init', '--quiet', '--bare', '-b', 'main', originDir], { stdio: 'pipe' });
      execFileSync('git', ['-C', originDir, 'config', 'uploadpack.allowReachableSHA1InWant', 'true'], { stdio: 'pipe' });
      git('push', '--quiet', originDir, 'HEAD:main');
      execFileSync('git', ['clone', '--quiet', '--depth=2', `file://${originDir}`, cloneDir], { stdio: 'pipe' });
      return {
        cloneDir,
        cleanup: () => {
          rmSync(originDir, { recursive: true, force: true });
          rmSync(cloneDir, { recursive: true, force: true });
        },
      };
    };

    it('runs full tests on a docs-only push when an earlier undeployed web change is pending', () => {
      // 1. Last deployed commit
      const deployed = git('rev-parse', 'HEAD');
      // 2. Web change lands on main and fails unit tests (not deployed)
      write('src/App.tsx', 'broken web change');
      commit();
      // 3. Docs-only pushes follow (deep enough that `deployed` is outside depth=2)
      write('docs/a.md', 'first doc');
      const before = commit();
      write('docs/b.md', 'second doc');
      commit();

      const { cloneDir, cleanup } = shallowClone();
      try {
        const out = runScope(cloneDir, { GITHUB_EVENT_NAME: 'push', BEFORE: before, DEPLOYED: deployed });
        expect(out).toBe('full_tests=true\nbrowser_tests=true');
      } finally {
        cleanup();
      }
    });

    it('skips full tests on a docs-only push right after a web deploy', () => {
      write('src/App.tsx', 'deployed web change');
      const deployed = commit();
      write('docs/a.md', 'doc only');
      commit();

      const { cloneDir, cleanup } = shallowClone();
      try {
        const out = runScope(cloneDir, { GITHUB_EVENT_NAME: 'push', BEFORE: deployed, DEPLOYED: deployed });
        expect(out).toBe('full_tests=false\nbrowser_tests=true');
      } finally {
        cleanup();
      }
    });

    it('skips full tests on a docs-only push when no undeployed web change is pending', () => {
      // Last deployed commit, followed by an Android commit (did not deploy) and docs pushes
      const deployed = git('rev-parse', 'HEAD');
      write(KOTLIN, 'android only');
      commit();
      write('docs/a.md', 'first doc');
      const before = commit();
      write('docs/b.md', 'second doc');
      commit();

      const { cloneDir, cleanup } = shallowClone();
      try {
        const out = runScope(cloneDir, { GITHUB_EVENT_NAME: 'push', BEFORE: before, DEPLOYED: deployed });
        expect(out).toBe('full_tests=false\nbrowser_tests=true');
      } finally {
        cleanup();
      }
    });

    it('runs full tests on a docs-only push when DEPLOYED is missing or cannot be fetched', () => {
      const before = git('rev-parse', 'HEAD');
      write('docs/a.md', 'doc only');
      commit();

      const { cloneDir, cleanup } = shallowClone();
      try {
        expect(runScope(cloneDir, { GITHUB_EVENT_NAME: 'push', BEFORE: before, DEPLOYED: '' })).toBe(
          'full_tests=true\nbrowser_tests=true',
        );
        expect(runScope(cloneDir, { GITHUB_EVENT_NAME: 'push', BEFORE: before, DEPLOYED: '0'.repeat(40) })).toBe(
          'full_tests=true\nbrowser_tests=true',
        );
      } finally {
        cleanup();
      }
    });

    it('ignores DEPLOYED on a pull request', () => {
      const prHead = mergePr(() => write('docs/a.md', 'doc only'));
      const out = runScope(cwd, { GITHUB_EVENT_NAME: 'pull_request', PR_HEAD: prHead, DEPLOYED: '' });
      expect(out).toBe('full_tests=false\nbrowser_tests=false');
    });

    describe('--ios-build CLI', () => {
      const runIosBuild = (repoDir: string, env: Record<string, string>) =>
        execFileSync(process.execPath, [scriptPath, '--ios-build'], {
          cwd: repoDir,
          encoding: 'utf8',
          stdio: 'pipe',
          env: { ...process.env, ...env },
        }).trim();

      it('skips build on a fixture-only PR and runs build when ios/ or ios.yml changes', () => {
        const fixturePr = mergePr(() => write('tests/contract-fixtures/web-vectors.json', '{}'));
        expect(runIosBuild(cwd, { GITHUB_EVENT_NAME: 'pull_request', PR_HEAD: fixturePr })).toBe('run_build=false');
      });

      it('runs build on a PR that changes an ios/ file', () => {
        const iosPr = mergePr(() => write('ios/Yidhan/App.swift', 'struct App {}'));
        expect(runIosBuild(cwd, { GITHUB_EVENT_NAME: 'pull_request', PR_HEAD: iosPr })).toBe('run_build=true');
      });

      it('runs build on a PR that changes .github/workflows/ios.yml', () => {
        const wfPr = mergePr(() => write('.github/workflows/ios.yml', 'name: iOS'));
        expect(runIosBuild(cwd, { GITHUB_EVENT_NAME: 'pull_request', PR_HEAD: wfPr })).toBe('run_build=true');
      });

      it('runs build on a PR that renames a file out of ios/', () => {
        write('ios/old.swift', 'the same words in both places\n'.repeat(20));
        commit();
        const renamePr = mergePr(() => {
          mkdirSync(join(cwd, 'other'), { recursive: true });
          renameSync(join(cwd, 'ios/old.swift'), join(cwd, 'other/old.swift'));
        });
        expect(runIosBuild(cwd, { GITHUB_EVENT_NAME: 'pull_request', PR_HEAD: renamePr })).toBe('run_build=true');
      });

      it('skips build on a fixture-only push from a shallow clone and fails open when BEFORE is missing', () => {
        const before = git('rev-parse', 'HEAD');
        write('tests/contract-fixtures/web-vectors.json', '{}');
        commit();

        const { cloneDir, cleanup } = shallowClone();
        try {
          expect(runIosBuild(cloneDir, { GITHUB_EVENT_NAME: 'push', BEFORE: before })).toBe('run_build=false');
          expect(runIosBuild(cloneDir, { GITHUB_EVENT_NAME: 'push', BEFORE: '' })).toBe('run_build=true');
          expect(runIosBuild(cloneDir, { GITHUB_EVENT_NAME: 'push', BEFORE: '0'.repeat(40) })).toBe('run_build=true');
        } finally {
          cleanup();
        }
      });

      it('runs build on a push that changes an ios/ file from a shallow clone', () => {
        const before = git('rev-parse', 'HEAD');
        write('ios/Yidhan/App.swift', 'struct App {}');
        commit();

        const { cloneDir, cleanup } = shallowClone();
        try {
          expect(runIosBuild(cloneDir, { GITHUB_EVENT_NAME: 'push', BEFORE: before })).toBe('run_build=true');
        } finally {
          cleanup();
        }
      });
    });
  });
});

describe('the iOS app build gate', () => {
  it.each([
    'ios/Yidhan/App.swift',
    'ios/YidhanCore/Package.swift',
    'ios/Yidhan/Fonts/A.ttf',
    '.github/workflows/ios.yml',
  ])('runs build for %s', (file) => {
    expect(needsIosBuild([file])).toBe(true);
    expect(needsIosBuild(['tests/contract-fixtures/web-vectors.json', file])).toBe(true);
  });

  it.each([
    'tests/contract-fixtures/web-vectors.json',
    'src/data/passphraseWords.ts',
    'src/components/PassphraseSetup.tsx',
    'iosish/App.swift',
    '.github/workflows/ios.yml.bak',
    '.github/workflows/android.yml',
    'android/app/src/main/kotlin/com/yidhan/app/MainActivity.kt',
  ])('skips build for %s alone', (file) => {
    expect(needsIosBuild([file])).toBe(false);
  });

  it('fails open on an empty or unknown file list', () => {
    expect(needsIosBuild([])).toBe(true);
    expect(needsIosBuild(null)).toBe(true);
    expect(needsIosBuild(undefined)).toBe(true);
  });
});

describe('the rule matches what the tests read', () => {
  // If this fails, a test now reads a file the rule skips. Add that file to
  // scripts/ci-scope.mjs, then to the list here.
  it("no web test names a path in android/, ios/ or docs/, or an app's workflow", () => {
    const tests = ['src', 'e2e', 'e2e-sw', 'e2e-perf', 'supabase/tests'].flatMap((dir) =>
      readdirSync(join(root, dir), { recursive: true, encoding: 'utf8' })
        .filter((file) => dir !== 'src' || /\.test\.tsx?$/.test(file))
        .filter((file) => /\.(ts|tsx|mjs)$/.test(file) && !file.endsWith('ciScope.test.ts'))
        .map((file) => join(dir, file)),
    );
    expect(tests.length).toBeGreaterThan(100);
    const hits = tests.filter((file) =>
      /['"](\.{1,2}\/)*(android|ios|docs)\/|workflows\/(android|ios)\.yml/.test(readFileSync(join(root, file), 'utf8')),
    );
    expect(hits).toEqual([]);
  });

  // If either fails, a browser suite or the app now reads a unit-test file. Take that file
  // out of isUnitTestFile in scripts/ci-scope.mjs.
  it('no browser suite names a unit test, src/test/ or the contract fixtures', () => {
    const suites = ['e2e', 'e2e-sw', 'e2e-perf'].flatMap((dir) =>
      readdirSync(join(root, dir), { recursive: true, encoding: 'utf8' })
        .filter((file) => /\.(ts|tsx|mjs|js)$/.test(file))
        .map((file) => join(dir, file)),
    );
    suites.push('playwright.config.ts', 'playwright.sw.config.ts', 'playwright.perf.config.ts');
    expect(suites.length).toBeGreaterThan(10);
    const hits = suites.filter((file) => /contract-fixtures|src\/test\/|\.test['"]|\.test\.tsx?['"]/.test(readFileSync(join(root, file), 'utf8')));
    expect(hits).toEqual([]);
  });

  it('no app file imports from src/test/ or from a unit test', () => {
    const app = readdirSync(join(root, 'src'), { recursive: true, encoding: 'utf8' })
      .filter((file) => /\.tsx?$/.test(file) && !/\.test\.tsx?$/.test(file) && !/^test[\\/]/.test(file));
    expect(app.length).toBeGreaterThan(100);
    const hits = app.filter((file) => /from ['"][^'"]*(\/test\/|\.test)['"]?/.test(readFileSync(join(root, 'src', file), 'utf8')));
    expect(hits).toEqual([]);
  });
});

describe('the ci-passed check', () => {
  const all = (result: string) =>
    Object.fromEntries(
      ['scope', 'fast-checks', 'contract-checks', 'full-tests', 'coverage', 'database', 'service-worker', 'perf', 'e2e'].map((job) => [job, { result }]),
    );
  const gate = (eventName: string, fullTests: string, changed: Record<string, string> = {}, browserTests = fullTests) =>
    gateFailures({
      eventName,
      fullTests,
      browserTests,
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

  it('passes a pull request whose browser jobs the rule skipped, and no other job', () => {
    const BROWSER = { 'service-worker': 'skipped', perf: 'skipped', e2e: 'skipped' };
    expect(gate('pull_request', 'true', BROWSER, 'false')).toEqual([]);
    expect(gate('pull_request', 'true', WEB, 'false')).toEqual(['full-tests', 'coverage', 'database']);
    expect(gate('pull_request', 'true', BROWSER, 'true')).toEqual(Object.keys(BROWSER));
    expect(gate('pull_request', 'true', BROWSER, '')).toEqual(Object.keys(BROWSER));
    expect(gate('push', 'true', BROWSER, 'false')).toEqual(Object.keys(BROWSER));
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
    expect(gate('pull_request', 'false', { 'contract-checks': 'skipped' })).toEqual(['contract-checks']);
    expect(gate('workflow_dispatch', 'false', WEB)).toEqual(['database', 'service-worker', 'perf', 'e2e']);
  });

  it('fails when it is told nothing', () => {
    expect(gateFailures({ eventName: 'pull_request', fullTests: 'true', needs: {} })).toEqual(['no jobs']);
    expect(gateFailures({ eventName: 'pull_request', fullTests: 'true', needs: null })).toEqual(['no jobs']);
  });
});
