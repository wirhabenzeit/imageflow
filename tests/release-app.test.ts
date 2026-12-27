import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { cp, mkdir, mkdtemp, readFile, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { test } from 'node:test';
import { pathToFileURL } from 'node:url';
import { nativeAppAssets } from '../src/update-feed';
import type { PublishedRelease } from '../src/update-feed';

// Loaded as they are: bundled into this file, each would take itself for the script that was started.
const load = (path: string) => import(pathToFileURL(resolve(path)).href);
const { appOfTag, appOfVersion, releaseAssets } = await load('scripts/release-app.mjs');
const { requireReleaseFiles } = await load('scripts/release-draft.mjs');
const { publishRelease } = await load('scripts/release-publish.mjs');
const { generateUpdateFeeds } = await load('scripts/generate-update-feeds.mjs');
const { buildNumber } = await load('scripts/mac-identity.mjs');
const { checkPrivateKey, throwawayKey } = await load('mac/update-key.mjs');

test('versions below 1.2 are the Electron app, and 1.2 with its prereleases and all later ones the native app', () => {
  for (const version of ['0.9.0', '1.0.0', '1.1.0-beta.8', '1.1.0-test.1', '1.1.0', '1.1.12']) assert.equal(appOfVersion(version), 'electron', version);
  for (const version of ['1.2.0-test.1', '1.2.0-beta.1', '1.2.0', '1.2.1-beta.1', '1.10.0', '2.0.0-beta.1', '2.0.0', '10.0.0']) assert.equal(appOfVersion(version), 'native', version);
  for (const version of ['', undefined, '1.2', 'v1.2.0', '1.2.0\n', '1.2.0\napp=electron']) assert.throws(() => appOfVersion(version), /No version of a release/);
  assert.equal(appOfTag('docs-2026'), undefined);
});

test('a draft gets exactly the files of its app', () => {
  assert.deepEqual(releaseAssets('1.2.0'), Object.values(nativeAppAssets('1.2.0')), 'by the names under which the feed looks for them');
  for (const version of ['1.1.0-beta.8', '1.2.0-beta.1', '1.2.0-test.1']) {
    const files = releaseAssets(version).map((name: string) => 'release-assets/' + name).reverse();
    requireReleaseFiles(version, files);
    assert.throws(() => requireReleaseFiles(version, files.slice(1)), /not the files/);
    assert.throws(() => requireReleaseFiles(version, [...files, 'release-assets/other.json']), /not the files/);
  }
  assert.throws(() => requireReleaseFiles('1.2.0', releaseAssets('1.1.0')), /not the files/);
  assert.throws(() => requireReleaseFiles('1.2.0', releaseAssets('1.2.0', 'electron')), /not the files/);
});

/** Publishes with GitHub stubbed: what `gh release edit` was told, or undefined when nothing was published. */
async function publish(version: string, published: string[], names = releaseAssets(version)) {
  let edit: string[] | undefined;
  const execute = async (_: string, args: string[]) => {
    if (args[1] === 'edit') edit = args;
    return { stdout: JSON.stringify({ isDraft: !edit, url: 'release', assets: names.map((name: string) => ({ name, size: 100 })) }) };
  };
  const result = await publishRelease({ tag: 'v' + version, version, prerelease: version.includes('-') },
    async () => ({ status: 200, body: published.map((tag) => ({ tag_name: 'v' + tag, draft: false })) }), execute);
  assert.equal(result.published, !!edit);
  return edit?.filter((word) => /^--(prerelease|latest)=/.test(word)).join(' ');
}

test('both apps are published, each only with all of its own files', async () => {
  const beta = '--prerelease=true --latest=false', latest = '--prerelease=false --latest=true';
  assert.equal(await publish('1.1.0-beta.8', ['1.0.0']), beta);
  assert.equal(await publish('1.1.0', ['1.0.0']), latest);
  assert.equal(await publish('1.2.0-beta.1', ['1.1.0', '1.0.0']), beta);
  assert.equal(await publish('1.2.0', ['1.2.0-beta.1', '1.1.0']), latest);
  assert.equal(await publish('1.2.0-test.1', ['1.1.0']), undefined, 'a rehearsal stays a draft');
  for (const version of ['1.1.0', '1.2.0', '1.2.0-test.1']) {
    const names = releaseAssets(version);
    for (const missing of names) await assert.rejects(publish(version, [], names.filter((name: string) => name !== missing)), /Missing release asset/);
    await assert.rejects(publish(version, [], releaseAssets(version, version === '1.1.0' ? 'native' : 'electron')), /Missing release asset/);
    await assert.rejects(publish(version, [], [...releaseAssets(version, 'native'), ...releaseAssets(version, 'electron')]), /of the other app/);
  }
});

test('no Electron release is published at 1.2 or above, and no native one below: the bridge relies on it', async () => {
  for (const [app, other, versions] of [['electron', 'native', ['1.2.0-beta.1', '1.2.0', '1.2.1', '1.10.0-beta.2', '2.0.0']], ['native', 'electron', ['1.0.1', '1.1.0-beta.8', '1.1.0', '1.1.99']]] as const) for (const version of versions) {
    // With its own files alone, and beside those that the version should have.
    await assert.rejects(publish(version, ['1.0.0'], releaseAssets(version, app)), /Missing release asset/, app + ' ' + version);
    await assert.rejects(publish(version, ['1.0.0'], [...releaseAssets(version, app), ...releaseAssets(version, other)]), /of the other app/, app + ' ' + version);
    assert.throws(() => requireReleaseFiles(version, releaseAssets(version, app)), /not the files/, app + ' ' + version);
  }
});

test('a later 1.1 for older Macs does not become the latest download again', async () => {
  const flags = '--prerelease=false --latest=false';
  assert.equal(await publish('1.1.1', ['1.2.0', '1.1.0']), flags);
  assert.equal(await publish('1.1.9', ['1.1.10']), flags, 'by number');
  assert.equal(await publish('1.1.1', ['1.2.0-beta.1', '1.1.0']), '--prerelease=false --latest=true', 'before the native app is final');
});

const repo = 'wirhabenzeit/imageflow', signature = JSON.parse(await readFile('mac/Tests/UpdatesTests/Fixtures/update-feed.json', 'utf8')).release.edSignature;
const release = (version: string, published: string, names: string[] = releaseAssets(version)): PublishedRelease => ({ tag_name: 'v' + version, draft: false, prerelease: version.includes('-'), published_at: published, name: version, body: '',
  assets: names.map((name) => ({ name, size: 1000, state: 'uploaded', digest: 'sha256:' + 'a'.repeat(64), browser_download_url: `https://github.com/${repo}/releases/download/v${version}/${name}` })) });
const signed = (...versions: string[]) => new Map(versions.map((version) => [version, { version, build: buildNumber(version), minimumSystemVersion: '15.0', size: 1000, sha256: 'a'.repeat(64), edSignature: signature }]));
/** The versions that the generated files name: [stable, beta] of each feed and of what the bridge hands over to, and the disk images of the website. */
async function heads(releases: PublishedRelease[], native: ReturnType<typeof signed>) {
  const folder = await mkdtemp(join(tmpdir(), 'if-feeds-'));
  try {
    await generateUpdateFeeds(releases, folder, repo, native);
    const json = async (path: string) => JSON.parse(await readFile(join(folder, 'updates', path), 'utf8'));
    const of = async (base: string, file = 'RELEASES.json') => Promise.all(['stable', 'beta'].map(async (channel) => (await json(`${base}${channel}/darwin-arm64/${file}`)).release?.version ?? null));
    const { stable, beta } = await json('downloads.json');
    return { electron: await of(''), native: await of('native/'), handover: await of('native/', 'HANDOVER.json'), downloads: [stable?.version ?? null, beta?.version ?? null] };
  } finally { await rm(folder, { recursive: true, force: true }); }
}

test('each feed names the newest release of its own app, in whichever order they were published', async () => {
  const bridge = [release('1.1.0-beta.8', '2027-01-01T00:00:00Z'), release('1.1.0', '2027-01-02T00:00:00Z')];
  assert.deepEqual(await heads(bridge, signed()), { electron: ['1.1.0', '1.1.0'], native: [null, null], handover: [null, null], downloads: ['1.1.0', '1.1.0'] });
  const beta = [release('1.2.0-beta.1', '2027-01-03T00:00:00Z'), ...bridge];
  assert.deepEqual(await heads(beta, signed('1.2.0-beta.1')), { electron: ['1.1.0', '1.1.0'], native: [null, '1.2.0-beta.1'], handover: [null, '1.2.0-beta.1'], downloads: ['1.1.0', '1.1.0'] });
  // GitHub lists the newest first: here a fix for macOS 13 and 14, after the native app was final.
  const all = [release('1.1.2-beta.1', '2027-03-02T00:00:00Z'), release('1.1.1', '2027-03-01T00:00:00Z'), release('1.2.0', '2027-02-01T00:00:00Z'), ...beta], both = signed('1.2.0-beta.1', '1.2.0');
  const wanted = { electron: ['1.1.1', '1.1.2-beta.1'], native: ['1.2.0', '1.2.0'], handover: ['1.2.0', '1.2.0'], downloads: ['1.1.1', '1.1.2-beta.1'] };
  assert.deepEqual(await heads(all, both), wanted);
  assert.deepEqual(await heads([...all].reverse(), both), wanted);
  // Files that someone put into a release of the other app by hand, and a tag that is no version.
  const mixed = [release('1.3.0', '2027-04-01T00:00:00Z', releaseAssets('1.3.0', 'electron')), release('1.1.3', '2027-04-02T00:00:00Z', releaseAssets('1.1.3', 'native')), { ...release('1.0.0', '2027-04-03T00:00:00Z'), tag_name: 'docs' }, ...all];
  assert.deepEqual(await heads(mixed, new Map([...both, ...signed('1.1.3')])), wanted);
  // With no other native release, there is none to hand over to.
  assert.deepEqual((await heads([release('1.1.3', '2027-04-02T00:00:00Z', releaseAssets('1.1.3', 'native')), ...bridge], signed('1.1.3'))).handover, [null, null]);
});

test('what the release jobs run before or without `npm ci` needs no package', async () => {
  const folder = await mkdtemp(join(tmpdir(), 'if-release-scripts-'));
  try {
    for (const path of ['scripts', 'src', 'desktop', 'package.json']) await cp(path, join(folder, path), { recursive: true });
    await mkdir(join(folder, 'mac'));
    for (const file of ['update-key', 'sign-update']) await cp(`mac/${file}.mjs`, join(folder, `mac/${file}.mjs`));
    const files = [...['main', 'packaged', 'metadata', 'secrets', 'draft', 'publish', 'app'].map((name) => `scripts/release-${name}.mjs`), 'scripts/released-templates.mjs', 'mac/update-key.mjs', 'mac/sign-update.mjs'];
    const result = spawnSync(process.execPath, ['--input-type=module', '-e', files.map((file) => `await import(${JSON.stringify(pathToFileURL(join(folder, file)).href)});`).join('\n')], { cwd: folder, encoding: 'utf8', timeout: 20000 });
    assert.equal(result.status, 0, result.stderr);
  } finally { await rm(folder, { recursive: true, force: true }); }
});

test('the workflows get the app of package.json from one command', async () => {
  const folder = await mkdtemp(join(tmpdir(), 'if-release-app-')), output = join(folder, 'output'), { version } = JSON.parse(await readFile('package.json', 'utf8'));
  try {
    const result = spawnSync(process.execPath, ['scripts/release-app.mjs'], { encoding: 'utf8', env: { ...process.env, GITHUB_OUTPUT: output } });
    assert.equal(result.status, 0, result.stderr);
    assert.equal(await readFile(output, 'utf8'), 'app=' + appOfVersion(version) + '\n');
  } finally { await rm(folder, { recursive: true, force: true }); }
});

test('a native release stops before the build without the private key that belongs to the app', () => {
  const mine = throwawayKey(), other = throwawayKey();
  checkPrivateKey({ SPARKLE_ED_PRIVATE_KEY: mine.privateKey }, mine.publicKey);
  assert.throws(() => checkPrivateKey({ SPARKLE_ED_PRIVATE_KEY: '' }, mine.publicKey), /is required/);
  assert.throws(() => checkPrivateKey({ SPARKLE_ED_PRIVATE_KEY: other.privateKey }, mine.publicKey), /does not belong/);
  assert.throws(() => checkPrivateKey({ SPARKLE_ED_PRIVATE_KEY: mine.privateKey, SPARKLE_ED_PUBLIC_KEY: mine.publicKey }, 'THE-OWNER-SETS-THIS'), /no release can be built/, 'a throwaway public key does not count');
});
