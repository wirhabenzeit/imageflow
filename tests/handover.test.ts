import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { test } from 'node:test';
import { selectHandover } from '../src/update-feed';
import type { UpdateChannel } from '../src/update-feed';
import { checkFeeds } from '../desktop/update-feed';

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
const nativeHead = base + '/native/stable/darwin-arm64/RELEASES.json', nativeRelease = base + '/native/releases/1.2.0/darwin-arm64/update.json';
type Answer = () => Response | Promise<Response>;
const json = (value: unknown): Answer => () => new Response(JSON.stringify(value));
/** One check of a 1.1.0, with an Electron 1.1.1 in the old feed: what was asked for, and what Squirrel was given. */
async function check(answers: Record<string, Answer>, options: { platform?: string; system?: string; refuse?: string } = {}) {
  const asked: string[] = [], given: string[] = [];
  const all: Record<string, Answer> = { [oldHead]: json(feed('stable', electron('1.1.1'))), [oldRelease]: json(electron('1.1.1')), ...answers };
  const { warn } = console;
  console.warn = () => {};
  try {
    await checkFeeds({ baseURL: base, channel: 'stable', platform: options.platform ?? 'darwin-arm64', system: options.system ?? '15.0', installed: '1.1.0', patience: 200,
      request: (async (url: string) => { asked.push(url); return (all[url] ?? (() => new Response('', { status: 404 })))(); }) as typeof fetch,
      current: () => { given.push('current'); },
      native: { setFeedURL: ({ url, serverType }) => { if (url === options.refuse) throw new Error('refused'); given.push(serverType + ' ' + url); }, checkForUpdates: () => { given.push('check'); } } });
  } finally { console.warn = warn; }
  return { asked, given };
}
const oldGiven = ['default ' + oldRelease, 'check'];

test('Squirrel is given the native release, and the old feed is not asked', async () => {
  assert.deepEqual(await check({ [nativeHead]: json(feed('stable', native('1.2.0'))), [nativeRelease]: json(native('1.2.0')) }),
    { asked: [nativeHead, nativeRelease], given: ['default ' + nativeRelease, 'check'] });
});

test('with no native release for this Mac, or any trouble with its feed, the check goes on with the old feed', async () => {
  const head = json(feed('stable', native('1.2.0'))), never: Answer = () => new Promise(() => {});
  const cases: Record<string, Record<string, Answer>> = {
    'no native feed': {},
    'an empty one': { [nativeHead]: json(feed('stable', null)) },
    'one that is no JSON': { [nativeHead]: () => new Response('<html>') },
    'a malformed release': { [nativeHead]: json(feed('stable', { version: '1.2.0' })) },
    'a server error': { [nativeHead]: () => new Response('', { status: 503 }) },
    'a network error': { [nativeHead]: () => { throw new TypeError('offline'); } },
    'no answer': { [nativeHead]: never },
    'an answer without an end': { [nativeHead]: () => new Response(new ReadableStream({ start: (stream) => stream.enqueue(new Uint8Array([123])) })) },
    'too much': { [nativeHead]: () => new Response('x'.repeat(65537)) },
    'a later macOS needed': { [nativeHead]: json(feed('stable', native('1.2.0', { minimumSystemVersion: '26.0' }))) },
    'one that is not later': { [nativeHead]: json(feed('stable', native('1.1.0'))) },
    'no file of the release': { [nativeHead]: head },
    'another file of the release': { [nativeHead]: head, [nativeRelease]: json(native('1.2.0', { sha256: 'b'.repeat(64) })) },
    'no answer for the release': { [nativeHead]: head, [nativeRelease]: never },
  };
  await Promise.all(Object.entries(cases).map(async ([what, answers]) => {
    const { asked, given } = await check(answers);
    assert.equal(asked[0], nativeHead, what);
    assert.deepEqual(asked.slice(-2), [oldHead, oldRelease], what);
    assert.deepEqual(given, oldGiven, what);
  }));
  assert.deepEqual((await check({ [nativeHead]: head, [nativeRelease]: json(native('1.2.0')) }, { refuse: nativeRelease })).given, oldGiven, 'Squirrel does not take the address');
});

test('macOS 14 and Intel ask only for the old feed', async () => {
  const answers = { [nativeHead]: json(feed('stable', native('1.2.0'))), [nativeRelease]: json(native('1.2.0')) };
  assert.deepEqual(await check(answers, { system: '14.8.3' }), { asked: [oldHead, oldRelease], given: oldGiven });
  const intel = base + '/stable/darwin-x64/RELEASES.json';
  assert.deepEqual(await check({ ...answers, [intel]: json({ ...feed('stable', null), platform: 'darwin-x64' }) }, { platform: 'darwin-x64', system: '15.0' }), { asked: [intel], given: ['current'] });
});

test('trouble with the old feed is still reported', async () => {
  await assert.rejects(check({ [oldHead]: () => new Response('', { status: 503 }) }), /HTTP 503/);
});
