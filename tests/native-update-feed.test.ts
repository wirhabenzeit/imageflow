import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { resolve } from 'node:path';
import { test } from 'node:test';
import { pathToFileURL } from 'node:url';
import semver from 'semver';
import { buildDownloads, buildNativeUpdateFeeds, buildUpdateFeeds, nativeAppAssets, nativeAppcast, nativeUpdateURL, parseNativeUpdate, releaseChannel, selectNativeUpdate, selectUpdate, systemIsAtLeast } from '../scripts/update-feed';
import type { NativeUpdateAsset, PublishedRelease } from '../scripts/update-feed';

const load = (path: string) => import(pathToFileURL(resolve(path)).href);
const { buildNumber } = await load('mac/identity.mjs');
const { publicKeyOf, signUpdate, takePrivateKey, throwawayKey, updatePrivateKey, updatePublicKey, verifyUpdate } = await load('mac/update-key.mjs');

type Choice = { what: string; answer: string | { needsSystem: string }; electron?: string; release?: object | null; feed?: object; channel?: 'stable' | 'beta'; installed?: string; system?: string };
const vectors = JSON.parse(await readFile('tests/native-update-feed.json', 'utf8'));

// The rules by which the bridge and 1.2.0-beta.1 choose, which are in the field: 1.2.0-beta.1 had them in Swift too, and passed the same file.
test('the bridge and the first native beta choose as they do', () => {
  for (const [version, build] of vectors.builds) assert.equal(buildNumber(version), build);
  for (const version of vectors.withoutBuild) assert.throws(() => buildNumber(version), version);
  for (const [at, version] of vectors.ascending.entries()) for (const [other, than] of vectors.ascending.entries()) assert.equal(semver.compare(version, than), Math.sign(at - other), version + ' ' + than);
  for (const version of vectors.invalidVersions) assert.equal(semver.valid(version), null, version);
  for (const [version, channel] of vectors.channels) assert.equal(releaseChannel(version) ?? null, channel, version);
  for (const [system, minimum, answer] of vectors.systems) assert.equal(systemIsAtLeast(system, minimum), answer, system + ' ' + minimum);
  assert.equal(nativeUpdateURL(vectors.paths.base, 'darwin-arm64', '1.2.0'), vectors.paths.release);
  const answer = (choose: () => string | { needsSystem: string }) => { try { return choose(); } catch { return 'error'; } };
  for (const { what, answer: wanted, electron, release, feed, channel = 'stable', installed = '1.1.0', system = '15.6' } of vectors.choices as Choice[]) {
    const value = { schemaVersion: 1, channel: 'stable', platform: 'darwin-arm64', release: release === null ? null : { ...vectors.release, ...release }, ...feed };
    assert.deepEqual(answer(() => {
      const chosen = selectNativeUpdate(value, channel, 'darwin-arm64', installed, system);
      if (chosen.kind === 'update') assert.deepEqual(chosen.release, value.release);
      return chosen.kind === 'needsSystem' ? { needsSystem: chosen.minimumSystemVersion } : chosen.kind;
    }), wanted, what);
    assert.equal(answer(() => selectUpdate(value, channel, 'darwin-arm64', installed) ? 'update' : 'current'), electron ?? wanted, what + ', in the Electron app');
  }
});

const repo = 'wirhabenzeit/imageflow', asset = (version: string, name: string, size = 1000, digest = 'a'.repeat(64)) => ({ name, size, state: 'uploaded', digest: 'sha256:' + digest,
  browser_download_url: `https://github.com/${repo}/releases/download/v${version}/${name}` });
const release = (version: string, names: string[]): PublishedRelease => ({ tag_name: 'v' + version, draft: false, prerelease: false, published_at: '2026-12-14T00:00:00Z', name: version, body: '', assets: names.map((name) => asset(version, name)) });
const signed = (version: string, more = {}): NativeUpdateAsset => ({ version, build: buildNumber(version), minimumSystemVersion: '15.0', size: 1000, sha256: 'a'.repeat(64), edSignature: vectors.release.edSignature, ...more });
const electronOf = (version: string) => release(version, [`ImageFlow-${version}-mac-arm64.zip`, `ImageFlow-${version}-arm64.dmg`]);
const nativeOf = (version: string) => release(version, Object.values(nativeAppAssets(version)));

test('a native build is only in the native feed, so a released Electron app on macOS 13 or 14 is never offered it', () => {
  const releases = [electronOf('1.1.0'), nativeOf('1.2.0-beta.1'), nativeOf('1.2.0')], assets = new Map([signed('1.2.0-beta.1'), signed('1.2.0')].map((one) => [one.version, one]));
  const old = buildUpdateFeeds(releases), native = buildNativeUpdateFeeds(releases, assets);
  assert.deepEqual([old.stable, old.beta].map((feed) => feed.release?.version), ['1.1.0', '1.1.0']);
  assert.deepEqual(old.releases.map(({ version }) => version), ['1.1.0']);
  assert.deepEqual([native.stable, native.beta].map((feed) => feed.release?.version), ['1.2.0', '1.2.0']);
  assert.deepEqual(native.releases.map(({ version }) => version), ['1.2.0', '1.2.0-beta.1']);
  assert.equal(native.stable.release?.url, `https://github.com/${repo}/releases/download/v1.2.0/ImageFlow-1.2.0-native-mac-arm64.zip`);
  assert.equal(native.stable.release?.edSignature, vectors.release.edSignature);
  assert.equal(buildDownloads(releases, native, repo, (version) => nativeAppAssets(version).dmg).stable?.version, '1.2.0');
  // One that is not signed for updates, or whose ZIP is another than the signed one, stops the publication.
  assert.throws(() => buildNativeUpdateFeeds(releases, new Map()), /does not say how/);
  assert.throws(() => buildNativeUpdateFeeds(releases, new Map(assets).set('1.2.0', signed('1.2.0', { sha256: 'b'.repeat(64) }))), /does not say how/);
  assert.throws(() => buildNativeUpdateFeeds(releases, new Map(assets).set('1.2.0', signed('1.2.0', { edSignature: '' }))), /Invalid native update/);
});

test('the appcast says what the JSON says, whatever is in it', () => {
  const text = nativeAppcast(parseNativeUpdate({ ...vectors.release, url: 'https://example.invalid/a?b=1&c="><item>' }));
  assert.equal(text.match(/<item>/g)?.length, 1);
  assert.match(text, /url="https:\/\/example\.invalid\/a\?b=1&#38;c=&#34;&#62;&#60;item&#62;" length="1000"/);
  assert.match(text, /<sparkle:version>1\.2\.999<.*\n.*<sparkle:shortVersionString>1\.2\.0<.*\n.*<sparkle:minimumSystemVersion>15\.0</);
});

test('an update is signed only with the key that belongs to the app, and a release has the key of the owner', () => {
  const mine = throwawayKey(), other = throwawayKey(), zip = Buffer.from('an archive');
  const signature = signUpdate(zip, mine.publicKey, { SPARKLE_ED_PRIVATE_KEY: mine.privateKey });
  assert.ok(verifyUpdate(zip, signature, mine.publicKey));
  assert.ok(!verifyUpdate(Buffer.from('another archive'), signature, mine.publicKey) && !verifyUpdate(zip, signature, other.publicKey));
  assert.throws(() => signUpdate(zip, mine.publicKey, {}), /SPARKLE_ED_PRIVATE_KEY is required/);
  assert.throws(() => signUpdate(zip, mine.publicKey, { SPARKLE_ED_PRIVATE_KEY: other.privateKey }), /does not belong/);
  assert.throws(() => updatePrivateKey({ SPARKLE_ED_PRIVATE_KEY: Buffer.alloc(96).toString('base64') }), /96 bytes/);
  const env: Record<string, string | undefined> = { PATH: '/bin', SPARKLE_ED_PRIVATE_KEY: mine.privateKey }, taken = takePrivateKey(env);
  assert.deepEqual([env, publicKeyOf(updatePrivateKey(taken))], [{ PATH: '/bin' }, mine.publicKey], 'no program that is started later gets it');
  assert.throws(() => updatePublicKey('release', {}, 'THE-OWNER-SETS-THIS'), /no release can be built/);
  assert.equal(updatePublicKey('release', {}, mine.publicKey), mine.publicKey);
  assert.equal(updatePublicKey('release', { SPARKLE_ED_PUBLIC_KEY: other.publicKey }, 'THE-OWNER-SETS-THIS'), other.publicKey);
  assert.throws(() => updatePublicKey('release', { SPARKLE_ED_PUBLIC_KEY: 'short' }), /base64|bytes/);
  assert.equal(Buffer.from(updatePublicKey('development', {}), 'base64').length, 32);
});
