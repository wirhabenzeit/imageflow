import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { mkdtemp, readdir, readFile, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { test } from 'node:test';
import { pathToFileURL } from 'node:url';

// Import the scripts by URL: bundled into this file they would see themselves as the entry point and run their main code.
const script = <T>(name: string) => import(pathToFileURL(resolve('scripts', name + '.mjs')).href) as Promise<T>;
const { desktopRelevant, swiftRelevant, onlyMacScriptsDiffer, nativeTested } = await script<{ desktopRelevant(files: string[]): boolean; swiftRelevant(files: string[]): boolean; onlyMacScriptsDiffer(before: string, after: string): boolean; nativeTested(target?: string): boolean }>('ci-changes');
const { versionChanged } = await script<{ versionChanged(before: string | undefined, after: string): boolean }>('version-changed');
const { reloadBook } = await script<{ reloadBook(page: unknown, options?: { timeout?: number }): Promise<unknown> }>('ui-actions');
const { shardOf, storeReruns } = await script<{ shardOf(names: string[], shard: string): string[]; storeReruns: string[] }>('test-parts');

test('the nightly jobs together run the complete desktop suite', async () => {
  const workflow = await readFile('.github/workflows/desktop-full.yml', 'utf8');
  const scripts = JSON.parse(await readFile('package.json', 'utf8')).scripts as Record<string, string>;
  // The unit tests without the store reruns, and each rerun by itself.
  assert.match(workflow, /npm run test:unit:full -- --without-stores/);
  assert.deepEqual(/store: \[(.*)\]/.exec(workflow)![1].split(', ').sort(), [...storeReruns].sort());
  const files = await readdir('tests');
  for (const name of storeReruns) assert.ok(files.includes(name + '.test.ts'), name);
  // A test file that runs the sync scenarios again belongs to the reruns, or it would run beside them in the unit job.
  for (const name of files.filter((file) => file.endsWith('.test.ts') && file !== 'ci-workflow.test.ts')) {
    if (/import\('\.\/sync\.test'\)/.test(await readFile('tests/' + name, 'utf8'))) assert.ok(storeReruns.includes(name.replace('.test.ts', '')), name);
  }
  // Every smoke script of the suite in exactly one shard.
  const smokes = scripts['test:desktop:suite'].split(' ').filter((word) => word.startsWith('smoke-'));
  const shards = JSON.parse(/shard: (\[.*\])/.exec(workflow)![1].replaceAll("'", '"')) as string[];
  assert.deepEqual(shards.map((shard) => Number(shard.split('/')[1])), shards.map(() => shards.length));
  assert.deepEqual(shards.flatMap((shard) => shardOf(smokes, shard)).sort(), [...smokes].sort());
  assert.ok(smokes.length > 50 && new Set(smokes).size === smokes.length);
  // The native app's tests that need no window run nightly too, and `npm run test:mac` runs them before the rest.
  assert.match(workflow, /npm run test:mac:headless/);
  assert.match(scripts['test:mac'], /npm run build && node mac\/test\.mjs && /);
  // `npm run test:desktop` is all of it at once, and passes its arguments on.
  assert.match(scripts['test:desktop'], /test-unit\.mjs --full && npm run test:desktop:suite --$/);
});

test('a shard is every nth name, and a wrong one is refused', () => {
  assert.deepEqual(shardOf(['a', 'b', 'c', 'd', 'e'], '1/2'), ['a', 'c', 'e']);
  assert.deepEqual(shardOf(['a', 'b', 'c', 'd', 'e'], '2/2'), ['b', 'd']);
  for (const shard of ['0/2', '3/2', '1', '1/0', 'x']) assert.throws(() => shardOf(['a'], shard), /A shard is one of several/);
});

test('the desktop job is skipped only when every changed file is one no smoke script reads', () => {
  assert.equal(desktopRelevant(['site/index.html', 'docs/decisions/0009-x.md', 'README.md', 'docs/images/calendar-month.png', 'notes/beta-testing-2026-11-18.md', '.github/workflows/pages.yml']), false);
  assert.equal(desktopRelevant(['viewer/main.ts', 'viewer/viewer.css', 'viewer/wrangler.jsonc', 'tests/viewer-policy.test.ts']), false, 'the web viewer');
  for (const file of ['src/App.tsx', 'desktop/main.ts', 'scripts/smoke-desktop.mjs', 'sample/starter/template/index.tsx', 'package-lock.json',
    'docs/template-api/index.md', 'docs/guide/templates.md', 'skills/imageflow/SKILL.md', 'tests/compat/README.md', '.github/workflows/ci.yml', 'new-top-level-file', 'src/styles.css', 'tests/render.test.ts']) {
    assert.equal(desktopRelevant(['site/index.html', file]), true, file);
  }
  assert.equal(desktopRelevant(['mac/Sources/Book/BookSession.swift', 'mac/Tests/BookTests/Fixtures/a.json', 'mac/web/page-base.ts', 'mac/checks/zoom.mjs', 'mac/README.md',
    'tests/mac-icloud-signing.test.ts', 'tests/book-core-session.test.ts']), false, 'the native Mac app');
  assert.equal(desktopRelevant(['mac/web/page-base.ts', 'src/page-protocol.ts']), true, 'the native app together with shared code');
  assert.equal(desktopRelevant([]), true, 'an empty or unreadable diff runs the job');
});

test('nothing the desktop job runs reads the native app, which is why it is skipped for it', async () => {
  const read = async (folder: string): Promise<string[]> => (await Promise.all((await readdir(folder, { withFileTypes: true })).map((entry) =>
    entry.isDirectory() ? read(folder + '/' + entry.name) : /\.(?:m?[jt]sx?|json)$/.test(entry.name) ? [folder + '/' + entry.name] : []))).flat();
  // Three scripts name the folder without the job depending on it: this decision itself, and the generators of the Swift
  // protocol and of the Swift agent contract, whose `--check` in `npm run build` also runs in the `check` job.
  const apart = ['scripts/ci-changes.mjs', 'scripts/page-protocol-swift.mjs', 'scripts/generate-mcp-contract.mjs'];
  const files = [...await read('src'), ...await read('desktop'), ...(await read('scripts')).filter((file) => !apart.includes(file))];
  for (const file of files) assert.doesNotMatch(await readFile(file, 'utf8'), /['"`](?:\.\.?\/)*mac\//, file);
});

test('the Swift tests run on a pull request exactly when the Swift package, or what decides the job, changed', async () => {
  for (const file of ['mac/Package.swift', 'mac/Package.resolved', 'mac/Sources/Book/BookSession.swift', 'mac/Tests/BookTests/Fixtures/a.json', 'mac/AgentHelper/Package.resolved', 'mac/AgentHelper/Sources/AgentHelper/AgentHelper.swift', 'mac/AgentHelper/Tests/a.swift', 'desktop/project.ts', 'desktop/template-library.ts', 'package-lock.json', '.github/workflows/ci.yml', 'scripts/ci-changes.mjs']) {
    assert.equal(swiftRelevant(['src/App.tsx', file]), true, file);
  }
  assert.equal(swiftRelevant(['src/App.tsx', 'mac/README.md', 'mac/checks/zoom.mjs', 'mac/web/page-base.ts', 'mac/AgentHelper/licenses/a.txt', 'docs/decisions/0018-x.md']), false);
  // The job compiles the app too, which these decide.
  for (const file of ['mac/build.sh', 'mac/bundle.sh', 'mac/Info.plist', 'mac/entitlements/app.plist', 'mac/identity.mjs', 'mac/ImageFlow.xcodeproj/project.pbxproj']) assert.equal(swiftRelevant(['src/App.tsx', file]), true, file);
  assert.match(await readFile('.github/workflows/ci.yml', 'utf8'), /\n      - name: Compile the app\n        run: bash mac\/build\.sh\n/);
  assert.equal(swiftRelevant([]), true, 'an empty or unreadable diff runs the job');
  const workflow = await readFile('.github/workflows/ci.yml', 'utf8');
  assert.match(workflow, /swift: \$\{\{ steps\.filter\.outputs\.swift \}\}/);
  assert.match(workflow, /if: needs\.changes\.outputs\.swift == 'true'[^\n]*\n(?:.*\n)*?      - run: swift test --package-path mac\n/);
  assert.match(workflow, /\n      - run: swift test --package-path mac\/AgentHelper\n/);
});

test('the maintenance branch of 1.1 does not wait for the tests of the native app', async () => {
  assert.deepEqual([nativeTested('main'), nativeTested('some/feature'), nativeTested(undefined), nativeTested(''), nativeTested('maintenance/1.1')], [true, true, true, true, false]);
  // The job is told the branch a pull request is for, or the one that was pushed.
  const workflow = await readFile('.github/workflows/ci.yml', 'utf8');
  assert.match(workflow, /TARGET_BRANCH: \$\{\{ github\.base_ref \|\| github\.ref_name \}\}\n\s+run: node scripts\/ci-changes\.mjs/);
  const run = (target: string) => spawnSync(process.execPath, ['scripts/ci-changes.mjs'], { encoding: 'utf8', env: { ...process.env, EVENT_NAME: 'push', BASE_SHA: '', HEAD_SHA: '', TARGET_BRANCH: target, GITHUB_OUTPUT: '' } }).stdout;
  assert.match(run('maintenance/1.1'), /Swift tests skipped/);
  assert.doesNotMatch(run('main'), /Swift tests skipped/);
});

test('the packaged app is built for a push that changes the version, and when that cannot be told', async () => {
  const manifest = (version: string, dependency = '1') => JSON.stringify({ version, dependencies: { react: dependency } });
  assert.equal(versionChanged(manifest('1.2.0-beta.1'), manifest('1.2.0-beta.2')), true);
  assert.equal(versionChanged(manifest('1.2.0-beta.1'), manifest('1.2.0-beta.1', '2')), false, 'a dependency');
  assert.equal(versionChanged(undefined, manifest('1.2.0')), true);
  assert.equal(versionChanged('{', manifest('1.2.0')), true);
  // The script itself, in a repository whose last push had two commits: the first changed the version, the second did not.
  const folder = await mkdtemp(join(tmpdir(), 'imageflow-version-'));
  try {
    const git = (...args: string[]) => { const done = spawnSync('git', ['-c', 'user.name=Test', '-c', 'user.email=test@example.invalid', '-c', 'commit.gpgsign=false', ...args], { cwd: folder, encoding: 'utf8' }); assert.equal(done.status, 0, done.stderr); return done.stdout.trim(); };
    git('init', '-q');
    const commits: string[] = [];
    for (const text of [manifest('1.0.0'), manifest('1.0.1'), manifest('1.0.1', '2')]) {
      await writeFile(join(folder, 'package.json'), text);
      git('add', '.');
      git('commit', '-qm', 'one');
      commits.push(git('rev-parse', 'HEAD'));
    }
    const build = (event: string, before: string) => { const done = spawnSync(process.execPath, [resolve('scripts/version-changed.mjs')], { cwd: folder, encoding: 'utf8', env: { ...process.env, EVENT_NAME: event, BEFORE_SHA: before, GITHUB_OUTPUT: '' } }); assert.equal(done.status, 0, done.stderr); return /is built and tested/.test(done.stdout); };
    assert.equal(build('push', commits[0]), true, 'against the commit before the push, not the parent');
    assert.equal(build('push', commits[1]), false);
    assert.equal(build('push', '0'.repeat(40)), false, 'a new branch: against the parent');
    assert.equal(build('workflow_dispatch', ''), true);
  } finally { await rm(folder, { recursive: true, force: true }); }
});

test('reloading the book waits out a busy book and fails loudly if the reload never happens', async () => {
  const page = (replies: unknown[]) => {
    let calls = 0;
    return { calls: () => calls, evaluate: async () => replies[Math.min(calls++, replies.length - 1)] } as never;
  };
  const busy = { error: 'ImageFlow is finishing another operation in this book.' };
  const ready = page([busy, { error: 'x', code: 'BOOK_BUSY' }, { value: { id: 'revision' } }]);
  assert.deepEqual(await reloadBook(ready), { id: 'revision' });
  assert.equal((ready as unknown as { calls(): number }).calls(), 3);
  await assert.rejects(reloadBook(page([{ error: 'Open a book first.' }])), /did not reload/);
  await assert.rejects(reloadBook(page([busy]), { timeout: 150 }), /did not reload/);
});

test('a package.json that differs only in the native app\'s own commands needs no desktop run', () => {
  const manifest = (scripts: Record<string, string>, extra: object = {}) => JSON.stringify({ name: 'imageflow', scripts, dependencies: { react: '1' }, ...extra });
  const before = manifest({ build: 'tsc', 'test:mac': 'a', 'test:mac:headless': 'b', 'start:mac': 'c', 'test:unit': 'u' });
  assert.equal(onlyMacScriptsDiffer(before, manifest({ build: 'tsc', 'test:mac': 'a2', 'test:mac:headless': 'b2', 'start:mac': 'c', 'test:unit': 'u' })), true);
  assert.equal(onlyMacScriptsDiffer(before, manifest({ build: 'tsc', 'test:mac:headless': 'b', 'start:mac': 'c', 'test:unit': 'u' })), true, 'a command of its own removed');
  assert.equal(onlyMacScriptsDiffer(before, manifest({ build: 'tsc', 'test:mac': 'a', 'test:mac:headless': 'b', 'start:mac': 'c', 'test:unit': 'u2' })), false, 'another command');
  assert.equal(onlyMacScriptsDiffer(before, manifest({ build: 'tsc', 'test:mac': 'a', 'test:mac:headless': 'b', 'start:mac': 'c', 'test:unit': 'u', 'test:macro': 'm' })), false, 'a name that only starts alike');
  assert.equal(onlyMacScriptsDiffer(before, manifest({ build: 'tsc', 'test:mac': 'a2', 'test:mac:headless': 'b', 'start:mac': 'c', 'test:unit': 'u' }, { dependencies: { react: '2' } })), false, 'a dependency');
  assert.equal(onlyMacScriptsDiffer(before, '{'), false, 'a file that cannot be read');
});
