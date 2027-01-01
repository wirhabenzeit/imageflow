import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { test } from 'node:test';
import { runsNativeApp, selectHandover } from '../scripts/update-feed';
import type { UpdateChannel } from '../scripts/update-feed';

// The last Electron releases hand over to the native app (docs/development/native-release.md, The macOS cut-off).
const { release: template } = JSON.parse(await readFile('tests/native-update-feed.json', 'utf8'));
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

test('the Macs that are pointed to the update are the ones the hand-over reaches', () => {
  // `runsNativeApp` is the rule of the hand-over, which 1.1 asked of its own platform and macOS.
  for (const [platform, system, runs] of [['darwin-arm64', '15.0', true], ['darwin-arm64', '26.1', true], ['darwin-arm64', '14.7.2', false],
    ['darwin-arm64', '13.6', false], ['darwin-x64', '15.3', false], ['darwin-x64', '13.0', false]] as const) {
    assert.equal(runsNativeApp(platform, system), runs, platform + ' on macOS ' + system);
  }
});
