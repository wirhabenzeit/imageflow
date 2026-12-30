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
const { chosenSuites, statusRefusal, repositoryOf, countTests, statusOf, postStatus, outdatedPackage, runSuite, isPullRequestHead } = await load('local-mac-tests');
const { suites } = await load('mac-suites');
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
  assert.match(statusRefusal({ ...good, interrupted: true }), /interrupted/);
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
  const sideBySide = ['passed', 'failed', 'skipped'].map((state) => `Test case 'SyncTests.test_${state}()' ${state} on 'My Mac - xctest (57605)' (0.384 seconds)\n`).join('');
  assert.equal(countTests("Test suite 'SyncTests' started on 'My Mac - xctest (57605)'\n" + sideBySide), 3, 'Xcode');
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

test('a suite stops at the first step that fails, and an interrupted one has no result', async () => {
  const [first, second] = suites.swift.steps, asked: string[] = [], said = "Test Suite 'A.xctest' passed at x.\n\t Executed 3 tests, with 0 failures\n";
  let stopped = false;
  const go = (run: (step: string) => object) => runSuite('swift', { run: async (step: string) => { asked.push(step); return { said, ...run(step) }; }, interrupted: () => stopped, now: () => 0 });
  assert.deepEqual(await go((step) => ({ passed: step === first })), { suite: 'swift', passed: false, tests: 6, timedOut: false, failedStep: second, seconds: 0 });
  assert.deepEqual(asked, [first, second]);
  assert.deepEqual(await go(() => ({ passed: true })), { suite: 'swift', passed: true, tests: 3 * suites.swift.steps.length, seconds: 0 });
  // Ctrl-C stops the step, which then looks like one that failed. An earlier success on the commit must not be overwritten by that.
  assert.equal(await go(() => { stopped = true; return { passed: false }; }), undefined);
});

test('the time of a suite is for all its steps, and a suite that takes longer failed', async () => {
  const minute = 60_000, times: number[] = [];
  let clock = 0;
  const result = await runSuite('swift', { interrupted: () => false, now: () => clock, run: async (_step: string, _env: object, time: number) => {
    times.push(time / minute);
    const timedOut = times.length === 2;
    clock += timedOut ? time : 30 * minute;
    return { passed: !timedOut, said: '', timedOut };
  } });
  assert.deepEqual(times, [45, 15]);
  assert.deepEqual([result.passed, result.timedOut, result.seconds], [false, true, 45 * 60]);
  assert.deepEqual([statusOf('swift', { ...result, macOS: '27.3', swift: '6.4.4' }).state, statusOf('swift', { ...result, macOS: '27.3', swift: '6.4.4' }).description], ['failure', 'Timed out: no tests counted, 45 min, macOS 27.3, Swift 6.4.4']);
  assert.deepEqual([suites.swift.minutes, suites.desktop.minutes], [45, 20]);
});

test('the status says how far the branch is behind its base', () => {
  const said = (behind: number) => statusOf('desktop', { passed: true, tests: 12, macOS: '27.3', swift: '6.4.4', seconds: 180, behind, base: 'main' }).description;
  assert.deepEqual([said(0), said(1), said(3)], ['', ', tested 1 commit behind main', ', tested 3 commits behind main'].map((end) => 'Passed: 12 smoke scripts, 3 min, macOS 27.3, Swift 6.4.4' + end));
});

test('the last commit of a pull request may get a status, also from a fork', () => {
  const [head, other] = ['a'.repeat(40), 'b'.repeat(40)], listed = `${other}\trefs/pull/1/head\n${head}\trefs/pull/22/head\n`;
  assert.equal(isPullRequestHead(listed, head), true);
  assert.equal(isPullRequestHead(listed, 'c'.repeat(40)), false);
  assert.equal(isPullRequestHead('', head), false);
  assert.equal(isPullRequestHead(`${head}\trefs/pull/22/merge\n`, head), false);
});

test('the script of the suites refuses a name that it does not have', () => {
  for (const names of [[], ['toString'], ['swift', 'desktop']]) assert.equal(spawnSync(process.execPath, ['scripts/mac-suites.mjs', ...names]).status, 2, names.join());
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
