import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { mkdir, mkdtemp, readFile, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { test } from 'node:test';
import { pathToFileURL } from 'node:url';
import { parse } from 'yaml';

type Needed = { swift: boolean; desktop: boolean; unread?: string };
type State = { head: string; clean: boolean };
// Loaded as they are: bundled into this file, each would take itself for the script that was started.
const load = (name: string) => import(pathToFileURL(resolve('scripts', name + '.mjs')).href);
const { suites, chosenSuites, statusRefusal, repositoryOf, countTests, statusOf, postStatus, outdatedPackage } = await load('local-mac-tests');
const { notices } = await load('local-status-notice') as { notices(needed: Needed, statuses?: { context: string; state: string }[]): string[] };
const { neededSuites } = await load('ci-changes') as { neededSuites(given: { git(...args: string[]): string; base: string; head?: string; target?: string; read?(file: string): string }): Needed };

/** A git that has `files` as the change. */
const git = (files: string[], manifests: [string, string] = ['{}', '{}'], untracked: string[] = []) => (...args: string[]) => {
  if (args[0] === 'merge-base') return 'start\n';
  if (args[0] === 'diff') return files.join('\n') + '\n';
  if (args[0] === 'ls-files') return untracked.join('\n');
  if (args[0] === 'show') return manifests[args[1].startsWith('start:') ? 0 : 1];
  throw new Error(args.join(' '));
};

test('a change runs the suites that it touches, against the merge base with its branch', () => {
  const needed = (files: string[], target = 'main') => { const { swift, desktop } = neededSuites({ git: git(files), base: 'origin/' + target, head: 'HEAD', target }); return [swift, desktop]; };
  assert.deepEqual(needed(['mac/Sources/Book/BookSession.swift']), [true, false]);
  assert.deepEqual(needed(['src/App.tsx']), [false, true]);
  assert.deepEqual(needed(['src/App.tsx', 'mac/Sources/Book/BookSession.swift']), [true, true]);
  assert.deepEqual(needed(['docs/decisions/0001-x.md', '.github/workflows/ci.yml']), [false, false]);
  assert.deepEqual(needed([]), [false, false], 'no change at all');
  // The maintenance branch releases no native app.
  assert.deepEqual(needed(['src/App.tsx', 'mac/Sources/Book/BookSession.swift'], 'maintenance/1.1'), [false, true]);
  // The commands of the native app in package.json are no change of the Electron app, whether committed or not.
  const manifest = (command: string) => JSON.stringify({ scripts: { 'test:mac': command } }), files = ['package.json', 'mac/README.md'];
  assert.equal(neededSuites({ git: git(files, [manifest('a'), manifest('b')]), base: 'b', head: 'HEAD' }).desktop, false);
  assert.equal(neededSuites({ git: git(files, [manifest('a'), 'unused']), base: 'b', read: () => manifest('b') }).desktop, false);
  // Without a commit to look at, files that git does not know yet count.
  assert.equal(neededSuites({ git: git([], undefined, ['src/new.ts']), base: 'b' }).desktop, true);
  // What cannot be read runs both.
  const unread = neededSuites({ git: () => { throw new Error('no such commit'); }, base: 'gone', target: 'main' });
  assert.deepEqual([unread.swift, unread.desktop, unread.unread], [true, true, 'no such commit']);
});

test('a flag runs a suite whether it is needed or not, and alone', () => {
  const never = () => { throw new Error('not asked'); }, needs = (swift: boolean, desktop: boolean) => () => ({ swift, desktop });
  assert.deepEqual(chosenSuites({ all: true }, never), ['swift', 'desktop']);
  assert.deepEqual(chosenSuites({ swift: true }, never), ['swift']);
  assert.deepEqual(chosenSuites({ desktop: true }, never), ['desktop']);
  assert.deepEqual(chosenSuites({ desktop: true, swift: true }, never), ['swift', 'desktop']);
  assert.deepEqual(chosenSuites({}, needs(false, true)), ['desktop']);
  assert.deepEqual(chosenSuites({}, needs(false, false)), []);
});

test('a status is posted only for a commit that is what was tested, and that the remote has', () => {
  const state = (over: Partial<State> = {}): State => ({ head: 'a', clean: true, ...over }), good = { before: state(), after: state(), pushed: true, repository: 'owner/name' };
  assert.equal(statusRefusal(good), undefined);
  assert.match(statusRefusal({ ...good, noStatus: true }), /--no-status/);
  assert.match(statusRefusal({ ...good, before: state({ clean: false }) }), /uncommitted/);
  assert.match(statusRefusal({ ...good, after: state({ clean: false }) }), /files changed/);
  assert.match(statusRefusal({ ...good, after: state({ head: 'b' }) }), /another commit/);
  assert.match(statusRefusal({ ...good, pushed: false }), /push it/);
  assert.match(statusRefusal({ ...good, repository: undefined }), /GitHub/);
});

test('the status names the suite, the versions and the count, and nothing of the Mac', () => {
  const calls: string[][] = [], result = { passed: true, tests: 1290, macOS: '27.3', swift: '6.4.4', seconds: 432 };
  postStatus((args: string[]) => calls.push(args), 'owner/name', 'abc', statusOf('swift', result));
  assert.deepEqual(calls, [['api', '--method', 'POST', '--silent', 'repos/owner/name/statuses/abc', '-f', 'state=success', '-f', 'context=local/swift',
    '-f', 'description=Passed: 1290 tests, 7 min, macOS 27.3, Swift 6.4.4']]);
  const failed = statusOf('desktop', { ...result, passed: false, tests: 12, failedStep: 'npm run test:desktop:smoke -- --visible' });
  assert.deepEqual([failed.state, failed.context, failed.description], ['failure', 'local/desktop', 'Failed at npm run test:desktop:smoke: 12 smoke scripts, 7 min, macOS 27.3, Swift 6.4.4']);
  // GitHub refuses a longer one.
  for (const step of suites.swift.steps) assert.ok(statusOf('swift', { ...result, passed: false, failedStep: step }).description.length <= 140);
});

test('the repository is that of origin, however its address is written', () => {
  for (const url of ['https://github.com/owner/some.name.git', 'https://github.com/owner/some.name\n', 'https://user@github.com/owner/some.name', 'git@github.com:owner/some.name.git', 'ssh://git@github.com/owner/some.name.git']) assert.equal(repositoryOf(url), 'owner/some.name', url);
  for (const url of ['', '/a/folder', 'https://example.invalid/owner/name', 'https://github.com/owner']) assert.equal(repositoryOf(url), undefined, url);
});

test('the tests are counted from what the runners print', () => {
  // A number for each class, bundle and run, and a run for each bundle.
  const bundle = (name: string, count: number, state = 'passed') => ['One', name + '.xctest', 'All tests'].map((suite) => `Test Suite '${suite}' ${state} at 2026-12-30 10:00:00.000.\n\t Executed ${count} tests, with 1 test skipped and 0 failures (0 unexpected) in 1.0 (1.1) seconds\n`).join('');
  assert.equal(countTests(bundle('BookTests', 40) + bundle('SyncTests', 3, 'failed') + '✔ Test run with 5 tests in 1 suite passed'), 48);
  assert.equal(countTests('Test run with 0 tests in 0 suites passed'), 0);
  for (const said of ['All 12 passed.', '1 of 12 failed.', 'No new failures in 12. 1 known to fail.']) assert.equal(countTests('\n' + said), 12, said);
});

test('packages that are not those of the lock file are named', () => {
  const lock = { packages: { '': {}, 'node_modules/a': { version: '1' }, 'node_modules/b': { version: '1', optional: true }, 'node_modules/c': { link: true } } };
  const installed = (packages: object) => outdatedPackage(lock, { packages });
  assert.equal(installed({ 'node_modules/a': { version: '1' } }), undefined, 'an optional one is of another system');
  assert.equal(installed({ 'node_modules/a': { version: '2' } }), 'node_modules/a');
  assert.equal(installed({}), 'node_modules/a');
});

test('the suites are those of the hosted jobs, step by step', async () => {
  const { jobs } = parse(await readFile('.github/workflows/packaged.yml', 'utf8')) as { jobs: Record<string, { env?: object; steps: { run?: string }[] }> };
  // What only a new machine needs, or says about itself.
  const apart = /^(?:npm ci\b|brew install|node -e|swift --version)/;
  for (const [name, { steps }] of Object.entries(suites) as [string, { steps: string[] }][]) assert.deepEqual(steps, jobs[name].steps.flatMap(({ run }) => run && !apart.test(run) ? [run] : []), name);
  const own = Object.keys(suites.desktop.env).filter((name) => name !== 'SMOKE_RETRIES');
  assert.deepEqual(own, Object.keys(jobs.desktop.env!).filter((name) => !name.startsWith('HOMEBREW')));
  assert.equal(JSON.parse(await readFile('package.json', 'utf8')).scripts['test:pr'], 'node scripts/local-mac-tests.mjs');
});

test('a pull request without a green local status gets a warning for each suite that it needs', () => {
  const all = { swift: true, desktop: true };
  assert.deepEqual(notices(all, [{ context: 'local/swift', state: 'success' }, { context: 'local/desktop', state: 'success' }]), []);
  assert.deepEqual(notices({ swift: false, desktop: false }, []), []);
  const [swift, desktop, ...more] = notices(all, [{ context: 'local/desktop', state: 'failure' }, { context: 'ci/other', state: 'success' }]);
  assert.match(swift, /^::warning title=local\/swift is missing::.*npm run test:pr/);
  assert.match(desktop, /^::warning title=local\/desktop is not green::/);
  assert.deepEqual([more, notices(all, undefined)], [[], []]);
});

test('the notice reads the merge commit of a pull request, and ends well whatever GitHub answers', async () => {
  const folder = await mkdtemp(join(tmpdir(), 'imageflow-notice-'));
  try {
    const run = (command: string, args: string[], env = {}) => { const done = spawnSync(command, args, { cwd: folder, encoding: 'utf8', env: { ...process.env, ...env } }); assert.equal(done.status, 0, done.stderr); return done.stdout; };
    const commit = async (file: string) => {
      await mkdir(dirname(join(folder, file)), { recursive: true });
      await writeFile(join(folder, file), 'x');
      run('git', ['add', file]);
      run('git', ['-c', 'user.name=Test', '-c', 'user.email=test@example.invalid', '-c', 'commit.gpgsign=false', 'commit', '-qm', 'one']);
    };
    run('git', ['init', '-q']);
    await commit('src/base.ts');
    await commit('mac/Sources/a.swift');
    // A `gh` that answers, or refuses as it does without the permission.
    await mkdir(join(folder, 'bin'));
    const answer = (script: string) => writeFile(join(folder, 'bin/gh'), '#!/bin/sh\n' + script + '\n', { mode: 0o755 });
    const notice = () => run(process.execPath, [resolve('scripts/local-status-notice.mjs')], { PATH: join(folder, 'bin') + ':' + process.env.PATH, GH_REPO: 'owner/name', HEAD_SHA: 'abc', TARGET_BRANCH: 'main' });
    await answer('echo \'{"statuses":[]}\'');
    assert.match(notice(), /^::warning title=local\/swift is missing::[^\n]*\n$/);
    await answer('[ "$2" = "repos/owner/name/commits/abc/status?per_page=100" ] && echo \'{"statuses":[{"context":"local/swift","state":"success"}]}\'');
    assert.match(notice(), /^No local Mac test is missing/);
    await answer('exit 1');
    assert.match(notice(), /could not be read/);
  } finally { await rm(folder, { recursive: true, force: true }); }
});
