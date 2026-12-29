import assert from 'node:assert/strict';
import { execFileSync, spawn } from 'node:child_process';
import type { ChildProcess } from 'node:child_process';
import { mkdir, mkdtemp, readFile, realpath, rename, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { describe, test } from 'node:test';
import { setTimeout as sleep } from 'node:timers/promises';
import { selectHandover } from '../src/update-feed';
import type { UpdateChannel } from '../src/update-feed';
import { checkUpdateFeed } from '../desktop/update-feed';
import { AppUpdater, handoverFailed } from '../desktop/updates';
import { openAfterHandover } from '../desktop/open-after-handover';

// The last Electron releases hand over to the native app (docs/development/native-release.md, The macOS cut-off).
const { release: template } = JSON.parse(await readFile('mac/Tests/UpdatesTests/Fixtures/update-feed.json', 'utf8'));
const native = (version: string, more = {}) => ({ ...template, version, ...more });
const electron = (version: string) => ({ version, url: `https://example.invalid/${version}.zip`, name: version, notes: '', pub_date: '2026-12-14T00:00:00Z', sha256: 'a'.repeat(64), size: 1000 });
const feed = (channel: UpdateChannel, release: object | null) => ({ schemaVersion: 1, channel, platform: 'darwin-arm64', release });
const chosen = (value: unknown, { channel = 'stable' as UpdateChannel, platform = 'darwin-arm64', installed = '1.1.0', system = '15.0' } = {}) =>
  selectHandover(value, channel, platform, installed, system)?.version;

test('the bridge hands over on Apple silicon with macOS 15 or later, and nowhere else', () => {
  const value = feed('stable', native('1.2.0'));
  for (const system of ['15.0', '15.0.0', '15.6.1', '26.0', '26.2.1']) assert.equal(chosen(value, { system }), '1.2.0', system);
  for (const system of ['13.7.8', '14.0', '14.8.3', '']) assert.equal(chosen(value, { system }), undefined, system);
  // Not even for a release that claims to run there.
  assert.equal(chosen(feed('stable', native('1.2.0', { minimumSystemVersion: '14.0' })), { system: '14.8.3' }), undefined);
  assert.equal(chosen(value, { platform: 'darwin-x64' }), undefined);
  assert.equal(chosen({ ...value, platform: 'darwin-x64' }, { platform: 'darwin-x64' }), undefined);
  assert.equal(chosen(feed('stable', native('1.3.0', { minimumSystemVersion: '26.0' })), { system: '15.6' }), undefined);
  assert.equal(chosen(feed('stable', native('1.3.0', { minimumSystemVersion: '26.0' })), { system: '26.0' }), '1.3.0');
});

test('the bridge takes only a later native release, and a native beta only in the beta channel', () => {
  const beta = feed('beta', native('1.2.0-beta.1'));
  for (const installed of ['1.1.0-beta.8', '1.1.0']) assert.equal(chosen(beta, { channel: 'beta', installed }), '1.2.0-beta.1', installed);
  for (const installed of ['1.2.0-beta.1', '1.2.0-beta.10', '1.2.0', '1.3.0']) assert.equal(chosen(beta, { channel: 'beta', installed }), undefined, installed);
  assert.equal(chosen(feed('beta', native('1.2.0')), { channel: 'beta', installed: '1.1.0-beta.8' }), '1.2.0');
  assert.equal(chosen(beta), undefined, 'the beta feed is not that of the stable channel');
  assert.equal(chosen(feed('stable', native('1.2.0-beta.1'))), undefined, 'a beta that got into the stable feed');
});

test('an empty or malformed native feed names nothing, and does not throw', () => {
  const values = [undefined, null, '', 'text', 1, [], {}, feed('stable', null), { ...feed('stable', native('1.2.0')), schemaVersion: 2 }, feed('stable', {}), feed('stable', electron('1.2.0')),
    feed('stable', native('1.2')), feed('stable', native('1.2.0', { minimumSystemVersion: undefined })), feed('stable', native('1.2.0', { url: 'http://example.invalid/a.zip' })), feed('stable', native('1.2.0', { url: 'none' }))];
  for (const value of values) assert.equal(chosen(value), undefined, JSON.stringify(value));
});

const base = 'https://example.invalid/updates', oldHead = base + '/stable/darwin-arm64/RELEASES.json', oldRelease = base + '/releases/1.1.1/darwin-arm64/update.json';
const nativeHead = base + '/native/stable/darwin-arm64/HANDOVER.json', nativeRelease = base + '/native/releases/1.2.0/darwin-arm64/update.json';
type Answer = () => Response | Promise<Response>;
const json = (value: unknown): Answer => () => new Response(JSON.stringify(value));
const never: Answer = () => new Promise(() => {}), http = (status: number): Answer => () => new Response('', { status });
const handover = { [nativeHead]: json(feed('stable', native('1.2.0'))), [nativeRelease]: json(native('1.2.0')) };
/** An Electron `version` in the old feed. */
const old = (version: string) => ({ [oldHead]: json(feed('stable', electron(version))), [`${base}/releases/${version}/darwin-arm64/update.json`]: json(electron(version)) });
const none = { [oldHead]: json(feed('stable', null)) };
const given = (version: string, folder = '') => [`default ${base}${folder}/releases/${version}/darwin-arm64/update.json`, 'check'], nativeGiven = ['handing over 1.2.0', ...given('1.2.0', '/native')];
/** One check of a 1.1.0: what was asked for, what Squirrel was given, and which trouble was logged. */
async function check(answers: Record<string, Answer>, options: { platform?: string; system?: string; refuse?: boolean } = {}) {
  const asked: string[] = [], calls: string[] = [], logged: string[] = [];
  await checkUpdateFeed({ baseURL: base, channel: 'stable', platform: options.platform ?? 'darwin-arm64', system: options.system ?? '15.0', installed: '1.1.0', patience: 200,
    request: (async (url: string) => { asked.push(url); return (answers[url] ?? http(404))(); }) as typeof fetch,
    current: () => { calls.push('current'); }, handingOver: (version) => { calls.push('handing over ' + version); }, log: (text) => { logged.push(text); },
    native: { setFeedURL: ({ url, serverType }) => { if (options.refuse) throw new Error('refused'); calls.push(serverType + ' ' + url); }, checkForUpdates: () => { calls.push('check'); } } });
  return { asked: asked.sort(), calls, logged };
}

test('Squirrel is given the native release, by the file that is for the bridge', async () => {
  const { asked, calls, logged } = await check({ ...none, ...handover });
  assert.deepEqual([asked, calls, logged], [[nativeHead, nativeRelease, oldHead].sort(), nativeGiven, []]);
});

test('an Electron release between the installed and the native one comes first, and one above the native one never', async () => {
  assert.deepEqual((await check({ ...old('1.1.1'), ...handover })).calls, given('1.1.1'));
  for (const version of ['1.1.0', '1.0.9', '1.2.0', '1.3.0']) assert.deepEqual((await check({ ...old(version), ...handover })).calls, nativeGiven, version);
});

test('trouble with the old feed does not block the hand-over', async () => {
  const head = json(feed('stable', electron('1.1.1')));
  const cases: Record<string, Record<string, Answer>> = { 'no feed': {}, 'a server error': { [oldHead]: http(503) }, 'no JSON': { [oldHead]: () => new Response('<html>') }, 'no answer': { [oldHead]: never },
    'no file of the release': { [oldHead]: head }, 'no answer for the release': { [oldHead]: head, [oldRelease]: never }, 'another file of the release': { [oldHead]: head, [oldRelease]: json(electron('1.1.2')) } };
  await Promise.all(Object.entries(cases).map(async ([what, answers]) => {
    const { calls, logged } = await check({ ...answers, ...handover });
    assert.deepEqual([calls, logged], [nativeGiven, ['the feed, before the hand-over']], what);
  }));
});

test('with no native release for this Mac, or any trouble with its feed, the check goes on with the old feed', async () => {
  const head = handover[nativeHead];
  const quiet: Record<string, Record<string, Answer>> = {
    'an empty one': { [nativeHead]: json(feed('stable', null)) },
    'a malformed release': { [nativeHead]: json(feed('stable', { version: '1.2.0' })) },
    'a later macOS needed': { [nativeHead]: json(feed('stable', native('1.2.0', { minimumSystemVersion: '26.0' }))) },
    'one that is not later': { [nativeHead]: json(feed('stable', native('1.1.0'))) },
  };
  const trouble: Record<string, Record<string, Answer>> = {
    'no native feed': {},
    'one that is no JSON': { [nativeHead]: () => new Response('<html>') },
    'a server error': { [nativeHead]: http(503) },
    'a network error': { [nativeHead]: () => { throw new TypeError('offline'); } },
    'no answer': { [nativeHead]: never },
    'an answer without an end': { [nativeHead]: () => new Response(new ReadableStream({ start: (stream) => stream.enqueue(new Uint8Array([123])) })) },
    'too much': { [nativeHead]: () => new Response('x'.repeat(65537)) },
    'no file of the release': { [nativeHead]: head },
    'another file of the release': { [nativeHead]: head, [nativeRelease]: json(native('1.2.0', { sha256: 'b'.repeat(64) })) },
    'no answer for the release': { [nativeHead]: head, [nativeRelease]: never },
  };
  await Promise.all([[quiet, []], [trouble, ['the native feed']]].flatMap(([cases, wanted]) => Object.entries(cases as typeof quiet).map(async ([what, answers]) => {
    const { calls, logged } = await check({ ...old('1.1.1'), ...answers });
    assert.deepEqual([calls, logged], [given('1.1.1'), wanted], what);
    assert.deepEqual((await check({ ...none, ...answers })).calls, ['current'], what);
  })));
});

test('macOS 14 and Intel ask only for the old feed', async () => {
  assert.deepEqual(await check({ ...old('1.1.1'), ...handover }, { system: '14.8.3' }), { asked: [oldHead, oldRelease].sort(), calls: given('1.1.1'), logged: [] });
  const intel = base + '/stable/darwin-x64/RELEASES.json';
  assert.deepEqual(await check({ ...handover, [intel]: json({ ...feed('stable', null), platform: 'darwin-x64' }) }, { platform: 'darwin-x64' }), { asked: [intel], calls: ['current'], logged: [] });
});

test('trouble with the old feed is reported when there is nothing to hand over to', async () => {
  await assert.rejects(check({ [oldHead]: http(503) }), /HTTP 503/);
  await assert.rejects(check({ [oldHead]: http(503), ...handover }, { system: '14.8.3' }), /HTTP 503/);
});

// Real failures (a signature, a download) come later, as an event: the next test.
test('an address that Squirrel refuses at once ends the check', async () => {
  await assert.rejects(check({ ...none, ...handover }, { refuse: true }), /refused/);
});

test('after a hand-over that failed, a repaired bridge is taken; without one the native app is tried again, with a message of its own', async (t) => {
  let answers: Record<string, Answer> = { ...none, ...handover }, calls: string[] = [];
  const checkFeed = () => checkUpdateFeed({ baseURL: base, channel: 'stable', platform: 'darwin-arm64', system: '15.0', installed: '1.1.0', patience: 200,
    request: (async (url: string) => (answers[url] ?? http(404))()) as typeof fetch, current: () => updater.current(), handingOver: (version) => updater.handingOver(version),
    native: { setFeedURL: ({ url }) => { calls.push(url); }, checkForUpdates: () => {
      // As Squirrel: what goes wrong is an event, long after the call.
      setImmediate(() => { updater.available(); updater.failed(new Error('Code signature did not pass validation')); });
    } } });
  const updater: AppUpdater = new AppUpdater({ driver: { initialize: checkFeed, check: checkFeed, install: () => {} }, quit: () => {}, changed: () => {} });
  t.after(() => updater.dispose());
  t.mock.method(console, 'warn', () => {});
  const next = async () => {
    calls = [];
    updater.check();
    while (updater.state.status !== 'error' && updater.state.status !== 'current') await new Promise((done) => setTimeout(done, 5));
    return [calls, updater.state];
  };
  const failed = { status: 'error', message: handoverFailed, byHand: true };
  assert.deepEqual(await next(), [[nativeRelease], failed]);
  assert.deepEqual(await next(), [[nativeRelease], failed]);
  answers = { ...old('1.1.1'), ...handover };
  const [urls, state] = await next();
  assert.deepEqual(urls, [oldRelease]);
  assert.match((state as { message: string }).message, /internet connection/, 'the bridge that failed is no hand-over');
  assert.equal('byHand' in (state as object), false);
  answers = none;
  assert.deepEqual(await next(), [[], { status: 'current' }]);
});

test('the native app is to be opened only when the user restarts into a hand-over', (t) => {
  const installed: (string | undefined)[] = [];
  /** What a check finds, and then a quit with or without Restart to Update. */
  const quit = (found: (string | undefined)[], restart: boolean) => {
    const updater = new AppUpdater({ driver: { initialize: () => {}, check: () => {}, install: (handover) => { installed.push(handover); } }, quit: () => {}, changed: () => {} });
    t.after(() => updater.dispose());
    for (const [index, handover] of found.entries()) {
      updater.check();
      if (handover) updater.handingOver(handover);
      if (index < found.length - 1) updater.failed(new Error('not this one'));
    }
    updater.downloaded('A name');
    if (restart) updater.restart();
    assert.equal(updater.finishQuit(), restart);
    return installed.splice(0);
  };
  t.mock.method(console, 'warn', () => {});
  assert.deepEqual(quit(['1.2.0'], true), ['1.2.0']);
  assert.deepEqual(quit(['1.2.0'], false), [], 'installed at an ordinary quit');
  assert.deepEqual(quit([undefined], true), [undefined], 'an Electron release, which Squirrel opens');
  assert.deepEqual(quit(['1.2.0', undefined], true), [undefined], 'a repaired bridge after a hand-over that failed');
});

/** A folder with an app at a path that a shell would take apart, a process that stands for the Electron app, and the watcher, which writes down what it opens. */
async function handing(t: { after(callback: () => Promise<void>): void }, seconds = 60) {
  const folder = await realpath(await mkdtemp(join(tmpdir(), 'imageflow-handover-'))), app = join(folder, `it's "ü" $(x)/ImageFlow.app`), next = join(folder, 'next/ImageFlow.app');
  const executable = join(app, 'Contents/MacOS/ImageFlow'), opened = join(folder, 'opened'), opener = join(folder, 'open');
  await writeFile(opener, `#!/bin/sh\nprintf '%s\\n' "$1" >> '${opened}'\n`, { mode: 0o755 });
  // macOS runs a copy of its own program only with another signature.
  const sign = (path: string) => { execFileSync('/usr/bin/codesign', ['--force', '--sign', '-', path], { stdio: 'ignore' }); };
  const program = (path: string) => { execFileSync('/bin/cp', ['/bin/cat', path]); sign(path); };
  /** A bundle with a program that waits for its input; `squirrel`: it is an Electron app. */
  const bundle = async (path: string, version: string, squirrel = false) => {
    await mkdir(join(path, 'Contents/MacOS'), { recursive: true });
    await writeFile(join(path, 'Contents/Info.plist'), `<?xml version="1.0"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>test.handover</string><key>CFBundleExecutable</key><string>ImageFlow</string>
      <key>CFBundlePackageType</key><string>APPL</string><key>CFBundleShortVersionString</key><string>${version}</string></dict></plist>`);
    program(join(path, 'Contents/MacOS/ImageFlow'));
    await mkdir(join(path, 'Contents/Resources'));
    await writeFile(join(path, 'Contents/Resources/data'), 'whole');
    sign(path);
    // Another Squirrel.framework than a real one, but at its place.
    if (squirrel) { await mkdir(join(path, shipIt, '..'), { recursive: true }); program(join(path, shipIt)); }
  };
  await bundle(app, '1.1.0', true);
  await bundle(next, '1.2.0');
  const electron = spawn('/bin/cat', { stdio: 'pipe' }), jobs: ChildProcess[] = [electron];
  const watcher = openAfterHandover({ version: '1.2.0', executable, pid: electron.pid, seconds, open: opener });
  jobs.push(watcher);
  const ended = new Promise<void>((done) => watcher.once('exit', () => done()));
  t.after(async () => { for (const job of jobs) job.kill('SIGKILL'); await rm(folder, { recursive: true, force: true }); });
  return { app, next, executable, ended, bundle, quit: () => electron.kill('SIGKILL'), start: (program: string) => { const job = spawn(program, { stdio: 'pipe' }); jobs.push(job); return job; },
    replace: async () => { await rm(app, { recursive: true }); await rename(next, app); },
    opened: () => readFile(opened, 'utf8').catch(() => '') };
}
const shipIt = 'Contents/Frameworks/Squirrel.framework/Resources/ShipIt';

describe('the watcher', { skip: process.platform !== 'darwin', concurrency: true }, () => {
  test('opens the native app once the Electron app and ShipIt have ended', async (t) => {
    const { app, ended, quit, start, replace, opened } = await handing(t);
    const installer = start(join(app, shipIt));
    // It has to be running before its file goes.
    await sleep(500);
    await replace();
    await sleep(1500);
    assert.equal(await opened(), '', 'the Electron app still runs');
    quit();
    await sleep(1500);
    assert.deepEqual([installer.exitCode, installer.signalCode, await opened()], [null, null, ''], 'ShipIt still runs');
    installer.kill('SIGKILL');
    await ended;
    assert.equal(await opened(), app + '\n');
  });

  test('waits for a whole app of the right version, and opens no other', async (t) => {
    const { app, next, ended, bundle, quit, replace, opened } = await handing(t), data = 'Contents/Resources/data';
    quit();
    await sleep(1500);
    assert.equal(await opened(), '', 'the Electron app is still there');
    await rm(app, { recursive: true });
    await bundle(app, '1.1.0');
    await sleep(1500);
    assert.equal(await opened(), '', 'another version');
    await rm(app, { recursive: true });
    await bundle(app, '1.2.0', true);
    await sleep(1500);
    assert.equal(await opened(), '', 'an Electron app of that version');
    await rm(join(next, data));
    await replace();
    await sleep(1500);
    assert.equal(await opened(), '', 'a part of the native app');
    await writeFile(join(app, data), 'whole');
    await ended;
    assert.equal(await opened(), app + '\n');
  });

  test('ends without opening anything when an app runs from there again', async (t) => {
    const { executable, ended, quit, start, opened } = await handing(t);
    // Squirrel failed and has opened the Electron app again.
    const again = start(executable);
    quit();
    await ended;
    assert.deepEqual([again.exitCode, again.signalCode, await opened()], [null, null, '']);
  });

  test('gives up after its time, whether or not the Electron app has ended', async (t) => {
    await Promise.all([true, false].map(async (quits) => {
      const { ended, quit, opened } = await handing(t, 2), began = Date.now();
      if (quits) quit();
      await ended;
      assert.ok(Date.now() - began < 20_000);
      assert.equal(await opened(), '');
    }));
  });
});
