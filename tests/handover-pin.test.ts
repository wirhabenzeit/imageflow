import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { mkdtemp, readFile, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { test } from 'node:test';
import { pathToFileURL } from 'node:url';
import { nativeAppAssets, selectHandover, selectNativeUpdate } from '../scripts/update-feed';
import type { PublishedRelease } from '../scripts/update-feed';

const load = (path: string) => import(pathToFileURL(resolve(path)).href);
const { firstNativeRelease, pinnedReleases } = await load('scripts/handover-pin.mjs');
const { generateUpdateFeeds, pinnedAssets, signedAppcasts } = await load('scripts/generate-update-feeds.mjs');
const { compareVersions, releaseAssets } = await load('scripts/release-app.mjs');
const { appcast, appcastAsset, channelOf, signAppcast, verifiedAppcast } = await load('mac/appcast.mjs');
const { describeUpdate, signedAppcasts: appcastsOf } = await load('mac/sign-update.mjs');
const { buildNumber } = await load('mac/identity.mjs');
const { throwawayKey } = await load('mac/update-key.mjs');

const repo = 'wirhabenzeit/imageflow', key = throwawayKey(), secret = { SPARKLE_ED_PRIVATE_KEY: key.privateKey };
type Published = { release: PublishedRelease; files: Map<string, Buffer> };
/** A native release as the release job makes it (mac/sign-update.mjs), with its small files. */
function published(version: string, { legacyImport = true, minimum = '15.0', prerelease = false, signer = key } = {}): Published {
  const zip = Buffer.from('the archive of ' + version), env = { SPARKLE_ED_PRIVATE_KEY: signer.privateKey };
  const info = { CFBundleIdentifier: 'ch.wirhabenzeit.imageflow', CFBundleShortVersionString: version, CFBundleVersion: buildNumber(version), LSMinimumSystemVersion: minimum, SUPublicEDKey: signer.publicKey, ImageFlowLegacyImport: legacyImport || undefined };
  const about = describeUpdate(zip, info, env), names = nativeAppAssets(version);
  const files = new Map([[names.zip, zip], [names.dmg, Buffer.from('dmg')], [names.symbols, Buffer.from('symbols')], [names.update, Buffer.from(JSON.stringify(about))],
    ...Object.entries(appcastsOf(about, info, env)).map(([name, text]) => [name, Buffer.from(text as string)] as [string, Buffer])]);
  assert.deepEqual([...files.keys()].sort(), releaseAssets(version).sort());
  if (version === firstNativeRelease) for (const channel of ['stable', 'beta']) files.delete(appcastAsset(version, channel));
  return { files, release: { tag_name: 'v' + version, draft: false, prerelease, published_at: '2027-01-01T00:00:00Z', name: version, body: '',
    assets: [...files].map(([name, bytes]) => ({ name, size: bytes.length, state: 'uploaded', digest: 'sha256:' + createHash('sha256').update(bytes).digest('hex'), browser_download_url: `https://github.com/${repo}/releases/download/v${version}/${name}` })) } };
}
const github = (all: Published[]) => async (url: string) => new Response(new Uint8Array(all.flatMap(({ release, files }) => [...files].filter(([name]) => url === `https://github.com/${repo}/releases/download/${release.tag_name}/${name}`))[0][1]));
/** The files of the website, by their path below `updates/`. */
async function website(all: Published[], pins: object) {
  const folder = await mkdtemp(join(tmpdir(), 'if-pin-')), releases = all.map(({ release }) => release), request = github(all);
  try {
    await generateUpdateFeeds(releases, folder, repo, { pins, assets: await pinnedAssets(releases, repo, { pins, request }), appcasts: await signedAppcasts(releases, repo, { publicKey: key.publicKey, request }) });
    const files = new Map<string, Buffer>();
    for (const channel of ['stable', 'beta']) for (const file of ['HANDOVER.json', 'RELEASES.json', 'appcast.xml']) files.set(channel + '/' + file, await readFile(join(folder, 'updates/native', channel, 'darwin-arm64', file)).catch(() => Buffer.alloc(0)));
    for (const { release } of all) for (const file of ['update.json', 'appcast.xml']) files.set(release.tag_name.slice(1) + '/' + file, await readFile(join(folder, 'updates/native/releases', release.tag_name.slice(1), 'darwin-arm64', file)).catch(() => Buffer.alloc(0)));
    return { json: (path: string) => JSON.parse(files.get(path)!.toString('utf8')), text: (path: string) => files.get(path)!.toString('utf8') };
  } finally { await rm(folder, { recursive: true, force: true }); }
}
const offers = (text: string) => /<sparkle:shortVersionString>(.*?)</.exec(verifiedAppcast(Buffer.from(text), key.publicKey))?.[1] ?? null;

test('the repository names one fixed release for each channel, and an app that can be it says that it carries the import', async () => {
  assert.deepEqual(Object.keys(pinnedReleases), ['stable', 'beta']);
  const { stable, beta } = pinnedReleases;
  assert.ok(stable === null || channelOf(stable) === 'stable', 'the stable channel hands over to a final release only');
  assert.ok(channelOf(beta), 'the beta channel has had a release to hand over to since 1.2.0-beta.1');
  for (const version of [stable, beta].filter(Boolean)) assert.ok(compareVersions(version, firstNativeRelease) >= 0 && !version.startsWith('1.3.') && version.startsWith('1.2.'), version);
  // The key goes with the import itself, the one call at the start: a release without it must not say that it has it, and one with it can be the pinned one only if it says so.
  // The module may outlive that call: a release without the import keeps `LegacyImport.leftOver` to see what was never taken over.
  const has = /\.atLaunch\(/.test(await readFile('mac/Sources/App/DocumentAppDelegate.swift', 'utf8'));
  assert.equal(/<key>ImageFlowLegacyImport<\/key>\s*<true\/>/.test(await readFile('mac/Info.plist', 'utf8')), has);
});

test('the bridge and 1.2.0-beta.1 get the pinned release, whatever comes later, and get on from there by the appcast', async () => {
  const all = ['1.4.0-beta.1', '1.3.0', '1.2.1', '1.2.0', '1.2.0-beta.2', '1.2.0-beta.1'].map((version) => published(version, { legacyImport: version < '1.3' }));
  const site = await website(all, { stable: '1.2.0', beta: '1.2.0-beta.2' });
  for (const [channel, pin, bridge] of [['stable', '1.2.0', '1.1.0'], ['beta', '1.2.0-beta.2', '1.1.0-beta.9'], ['beta', '1.2.0-beta.2', '1.1.7']] as const) {
    // Electron: HANDOVER.json, then the update.json of that release, which has to say the same; Squirrel reads `url` of it.
    const handover = selectHandover(site.json(channel + '/HANDOVER.json'), channel, 'darwin-arm64', bridge, '15.0');
    assert.equal(handover?.version, pin);
    assert.deepEqual(site.json(pin + '/update.json'), handover);
    // 1.2.0-beta.1: RELEASES.json and update.json, and then an appcast that is not signed and has this one item, without a channel (`isChosen` in its SparkleUpdater.swift).
    const choice = selectNativeUpdate(site.json(channel + '/RELEASES.json'), channel, 'darwin-arm64', '1.2.0-beta.1', '15.0');
    assert.ok(choice.kind === 'update');
    assert.deepEqual(choice.release, handover);
    const xml = site.text(pin + '/appcast.xml'), { release } = choice;
    assert.equal(xml.match(/<item>/g)?.length, 1);
    for (const part of [`<sparkle:version>${release.build}<`, `<sparkle:shortVersionString>${pin}<`, `<sparkle:minimumSystemVersion>15.0<`, `url="${release.url}"`, `length="${release.size}"`, `sparkle:edSignature="${release.edSignature}"`]) assert.ok(xml.includes(part), part);
    assert.doesNotMatch(xml, /sparkle:channel/);
  }
  assert.deepEqual([offers(site.text('stable/appcast.xml')), offers(site.text('beta/appcast.xml'))], ['1.3.0', '1.4.0-beta.1']);
  for (const version of ['1.4.0-beta.1', '1.3.0', '1.2.1', '1.2.0-beta.1']) assert.equal(site.text(version + '/update.json') + site.text(version + '/appcast.xml'), '', version);
});

test('a pin that no Mac could use, or that has no import, stops the publication', async () => {
  const pin = (version: string, all: Published[], channel = 'stable') => website(all, { stable: null, beta: null, [channel]: version });
  await pin('1.2.0', [published('1.2.0')]);
  await assert.rejects(pin('1.2.1', [published('1.2.0')]), /not published/);
  await assert.rejects(pin('1.2.0', [published('1.2.0', { prerelease: true })]), /not published/);
  await assert.rejects(pin('1.2.0-beta.2', [published('1.2.0-beta.2')]), /cannot hand over to a beta/);
  await assert.rejects(pin('1.2.0', [published('1.2.0', { minimum: '26.0' })]), /must run on macOS 15\.0/);
  await assert.rejects(pin('1.2.0', [published('1.2.0', { legacyImport: false })]), /must take over/);
  // The one that was published before a release could say it.
  await pin('1.2.0-beta.1', [published('1.2.0-beta.1', { legacyImport: false })], 'beta');
  await assert.rejects(pin('1.2.0-beta.2', [published('1.2.0-beta.2', { legacyImport: false })], 'beta'), /must take over/);
});

test('each channel has the signed appcast that its newest release brought, and never a beta on stable', async () => {
  const none = { stable: null, beta: null }, heads = async (...versions: string[]) => { const site = await website(versions.map((version) => published(version)), none); return ['stable', 'beta'].map((channel) => site.text(channel + '/appcast.xml')); };
  assert.deepEqual(await heads('1.2.0-beta.1'), ['', ''], 'it has none, and reads none');
  const [empty, beta] = await heads('1.2.0-beta.1', '1.2.0-beta.2', '1.2.0-beta.10');
  // An app that asks before there is a final release is told that it is up to date, and not that the feed is gone.
  assert.deepEqual([offers(empty), offers(beta)], [null, '1.2.0-beta.10']);
  assert.match(beta, /<sparkle:channel>beta<\/sparkle:channel>/);
  const [stable, final] = await heads('1.2.0', '1.2.0-beta.10');
  assert.deepEqual([offers(stable), offers(final)], ['1.2.0', '1.2.0']);
  assert.doesNotMatch(final, /sparkle:channel/);
  assert.deepEqual((await heads('1.2.0', '1.3.0-beta.1', '1.2.1')).map(offers), ['1.2.1', '1.3.0-beta.1']);

  const site = (all: Published[]) => website(all, none), file = appcastAsset('1.2.0', 'stable'), changed = (text: (old: string) => string) => {
    const one = published('1.2.0'), bytes = Buffer.from(text(one.files.get(file)!.toString('utf8'))), asset = one.release.assets.find(({ name }) => name === file)!;
    one.files.set(file, bytes);
    Object.assign(asset, { size: bytes.length, digest: 'sha256:' + createHash('sha256').update(bytes).digest('hex') });
    return [one];
  };
  await assert.rejects(site([published('1.2.0', { signer: throwawayKey() })]), /not that of the key in the app/);
  await assert.rejects(site(changed((old) => old.replace('length="', 'length="9'))), /not that of the key in the app/);
  await assert.rejects(site(changed(() => '<rss/>')), /not signed/);
  await assert.rejects(site(changed(() => published('1.2.1').files.get(appcastAsset('1.2.1', 'stable'))!.toString('utf8'))), /not that of its release/);
  const missing = published('1.2.0');
  missing.release.assets = missing.release.assets.filter(({ name }) => name !== file);
  await assert.rejects(site([missing]), /unexpected asset/);
});

test('an appcast is signed as Sparkle has it, for one app, and says whatever the release does', () => {
  const release = { version: '1.2.0', build: '1.2.999', minimumSystemVersion: '15.0', size: 5, edSignature: 'x', legacyImport: true, url: 'https://example.invalid/a?b=1&c="><item>' };
  const text = appcast('stable', release, { bundleID: 'ch.wirhabenzeit.imageflow', date: new Date(0) }), signed = signAppcast(text, key.publicKey, secret);
  assert.equal(text.match(/<item>/g)?.length, 1);
  assert.match(text, /url="https:\/\/example\.invalid\/a\?b=1&#38;c=&#34;&#62;&#60;item&#62;" length="5"/);
  assert.match(text, /<sparkle:bundleIdentifier>ch\.wirhabenzeit\.imageflow<.*\n.*<item>/);
  assert.match(text, /<imageflow:legacyImport>true</);
  assert.match(appcast('stable', { ...release, legacyImport: undefined }, { bundleID: 'x' }), /<imageflow:legacyImport>false</);
  assert.equal(signed.slice(0, text.length), text);
  assert.match(signed.slice(text.length), /^<!-- sparkle-signatures:\nedSignature: [A-Za-z0-9+/]{86}==\nlength: \d+\n-->\n$/);
  assert.equal(verifiedAppcast(Buffer.from(signed), key.publicKey), text);
  for (const other of [signed.replace('1.2.0', '1.2.1'), signed.replace(/length: \d+/, 'length: 1'), signed + ' ', text]) assert.throws(() => verifiedAppcast(Buffer.from(other), key.publicKey), /not signed|not that of the key/);
  assert.throws(() => signAppcast(signed, key.publicKey, secret), /signed already/);
  assert.throws(() => signAppcast(text, throwawayKey().publicKey, secret), /does not belong/);
  // A rehearsal is offered to nobody.
  for (const channel of ['stable', 'beta']) assert.doesNotMatch(appcast(channel, { ...release, version: '1.2.0-test.1' }, { bundleID: 'x' }), /<item>/);
});
