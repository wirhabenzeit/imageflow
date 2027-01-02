import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { mkdtemp, readdir, readFile, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { test } from 'node:test';
import { pathToFileURL } from 'node:url';
import { parse } from 'yaml';

// Import the scripts by URL: bundled into this file they would see themselves as the entry point and run their main code.
const script = <T>(name: string) => import(pathToFileURL(resolve('scripts', name + '.mjs')).href) as Promise<T>;
const { swiftRelevant } = await script<{ swiftRelevant(files: string[]): boolean }>('ci-changes');
const { versionChanged } = await script<{ versionChanged(before: string | undefined, after: string): boolean }>('version-changed');
const { pinned } = await script<{ pinned: { image: string } }>('select-xcode');

test('the native tests that need no window run nightly in full, and before the rest of `npm run test:mac`', async () => {
  const workflow = await readFile('.github/workflows/desktop-full.yml', 'utf8');
  const scripts = JSON.parse(await readFile('package.json', 'utf8')).scripts as Record<string, string>;
  // The steps are those of scripts/mac-suites.mjs, and of no other list.
  const steps = (parse(workflow).jobs.native.steps as { run?: string }[]).flatMap(({ run }) => run?.trim().split('\n') ?? []);
  assert.deepEqual(steps, ['node scripts/select-xcode.mjs', 'npm ci', 'swift --version && xcrun --show-sdk-version', 'node scripts/mac-suites.mjs nightly']);
  assert.match(scripts['test:mac'], /npm run build && npm run test:mac:unit && /);
});

test('the nightly suite runs the commands of `npm run test:mac`, with nothing left out', async () => {
  const scripts = JSON.parse(await readFile('package.json', 'utf8')).scripts as Record<string, string>;
  const { suites } = await script<{ suites: Record<string, { steps: string[] }> }>('mac-suites');
  for (const step of ['TEST_RUNNER_IMAGEFLOW_FULL_TESTS=1 ' + scripts['test:mac:unit'], 'swift test --package-path mac/AgentHelper', scripts['test:mac:app'], 'node mac/check-ios.mjs']) {
    assert.ok(suites.nightly.steps.includes(step), step);
  }
});

test('the test plan of the Swift package has every test target, and runs their classes side by side', async () => {
  const targets = [...(await readFile('mac/Package.swift', 'utf8')).matchAll(/\.testTarget\(\s*name: "(\w+)"/g)].map(([, name]) => name).filter((name) => name !== 'AppTests');
  const plan = JSON.parse(await readFile('mac/ImageFlow.xctestplan', 'utf8')).testTargets as { parallelizable: boolean; target: { name: string } }[];
  assert.ok(targets.length > 15);
  assert.deepEqual(plan.map(({ target }) => target.name).sort(), targets.sort());
  assert.ok(plan.every(({ parallelizable }) => parallelizable));
  // The build of the other plan, which is the one of the suite, has the tests of the scheme.
  const scheme = await readFile('mac/ImageFlow.xcodeproj/xcshareddata/xcschemes/ImageFlow.xcscheme', 'utf8');
  assert.deepEqual([...scheme.matchAll(/<TestableReference[^>]*><BuildableReference[^>]*BlueprintName="(\w+)"/g)].map(([, name]) => name).filter((name) => name !== 'ImageFlowAppTests').sort(), targets);
});

test('a pull request needs the Swift tests exactly when the Swift package, or what decides and runs them, changed', () => {
  for (const file of ['mac/Package.swift', 'mac/Package.resolved', 'mac/Sources/Book/BookSession.swift', 'mac/Tests/BookTests/Fixtures/a.json', 'mac/AgentHelper/Package.resolved', 'mac/AgentHelper/Sources/AgentHelper/AgentHelper.swift', 'mac/AgentHelper/Tests/a.swift', 'mac/ImageFlow.xctestplan', 'package-lock.json', 'scripts/local-mac-tests.mjs', 'scripts/mac-suites.mjs', 'scripts/ci-changes.mjs', 'mac/identity.mjs', 'mac/dependencies.mjs', 'scripts/generate-version.mjs', 'scripts/generate-page-protocol.mjs', 'scripts/page-protocol-swift.mjs', 'scripts/released-templates.mjs', 'scripts/template-hash.mjs']) {
    assert.equal(swiftRelevant(['src/render.tsx', file]), true, file);
  }
  assert.equal(swiftRelevant(['src/render.tsx', 'mac/README.md', 'mac/checks/zoom.mjs', 'scripts/generate-docs.mjs', 'mac/AgentHelper/licenses/a.txt', 'docs/decisions/0018-x.md']), false);
  // The job compiles the app too, which these decide.
  for (const file of ['mac/build.sh', 'mac/bundle.sh', 'mac/Info.plist', 'mac/entitlements/app.plist', 'mac/identity.mjs', 'mac/check-ios.mjs', 'mac/web/build.mjs', 'mac/web/page-base.ts', 'mac/web/sheet/sheet.css', 'mac/ImageFlow.xcodeproj/project.pbxproj']) assert.equal(swiftRelevant(['src/render.tsx', file]), true, file);
  assert.equal(swiftRelevant([]), true, 'an empty or unreadable diff runs the job');
});

test('CI is one job on Linux, which says at its end what no Mac has tested yet, and never fails for it', async () => {
  const text = await readFile('.github/workflows/ci.yml', 'utf8'), { permissions, jobs } = parse(text);
  assert.deepEqual([Object.keys(jobs), jobs.check['runs-on'], permissions], [['check'], 'ubuntu-latest', { contents: 'read' }]);
  assert.doesNotMatch(text, /macos-|secrets\./);
  // Reading is all that the token of a pull request from a fork may do.
  assert.deepEqual(jobs.check.permissions, { contents: 'read', statuses: 'read' });
  // The merge commit and its first parent are what the notice compares.
  assert.equal(jobs.check.steps[0].with['fetch-depth'], 2);
  const notice = jobs.check.steps.at(-1);
  assert.deepEqual([notice.run, notice['continue-on-error'], notice.if], ['node scripts/local-status-notice.mjs', true, "${{ !cancelled() && github.event_name == 'pull_request' }}"]);
  assert.deepEqual(notice.env, { GH_TOKEN: '${{ github.token }}', GH_REPO: '${{ github.repository }}', HEAD_SHA: '${{ github.event.pull_request.head.sha }}' });
});

test('hosted Macs test a version commit, or what is started by hand, and nothing else but the nightly suite', async () => {
  const folder = '.github/workflows/';
  for (const file of (await readdir(folder)).filter((name) => name.endsWith('.yml'))) {
    const text = await readFile(folder + file, 'utf8'), { on } = parse(text) as { on: Record<string, { branches?: string[]; tags?: string[] } | null> };
    if (!/macos-/.test(text)) continue;
    assert.ok(!Object.keys(on).some((event) => event.startsWith('pull_request')), file);
    assert.ok(!on.push || on.push.tags || file === 'packaged.yml', file);
  }
  const { on, jobs } = parse(await readFile(folder + 'packaged.yml', 'utf8'));
  assert.deepEqual(Object.keys(on), ['push', 'workflow_dispatch']);
  // One Mac for a version commit.
  assert.deepEqual(Object.entries(jobs).map(([name, job]) => [name, (job as { 'runs-on': string })['runs-on']]), [['version', 'ubuntu-latest'], ['packaged', pinned.image]]);
});

test('a cache has only folders that something builds into', async () => {
  // Of mac/bundle.sh, and of `swift test` in scripts/mac-suites.mjs. Xcode builds the package and the app in .build/xcode, never in mac/.build.
  const built = ['.build/cef', '.build/sparkle', '.build/mac-agent-helper', 'mac/AgentHelper/.build'], bundle = await readFile('mac/bundle.sh', 'utf8'), suites = await readFile('scripts/mac-suites.mjs', 'utf8');
  for (const folder of built.slice(0, 3)) assert.ok(bundle.includes(folder), folder);
  assert.ok(suites.includes('swift test --package-path mac/AgentHelper'));
  for (const file of await readdir('.github/workflows')) {
    for (const job of Object.values(parse(await readFile('.github/workflows/' + file, 'utf8')).jobs) as { steps?: { uses?: string; with?: { path: string } }[] }[]) {
      for (const { with: options } of (job.steps ?? []).filter(({ uses }) => uses?.startsWith('actions/cache@'))) for (const path of options!.path.trim().split('\n')) assert.ok(built.includes(path), file + ': ' + path);
    }
  }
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
