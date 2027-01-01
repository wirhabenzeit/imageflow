import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { cp, mkdir, mkdtemp, readFile, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { test } from 'node:test';
import { pathToFileURL } from 'node:url';
import { nativeAppAssets } from '../scripts/update-feed';
import type { PublishedRelease } from '../scripts/update-feed';

// Loaded as they are: bundled into this file, each would take itself for the script that was started.
const load = (path: string) => import(pathToFileURL(resolve(path)).href);
const { appOfTag, appOfVersion, releaseAssets, maintenanceBranch, branchOfApp, appOfBranch, compareVersions } = await load('scripts/release-app.mjs');
const { requireReleaseFiles, previousTag, publishDraft, notesFile } = await load('scripts/release-draft.mjs');
const { releaseBranch, requireVersionOfBranch } = await load('scripts/release-branch.mjs');
const { publishRelease } = await load('scripts/release-publish.mjs');
const { generateUpdateFeeds } = await load('scripts/generate-update-feeds.mjs');
const { appcastAsset, channels } = await load('mac/appcast.mjs');
const { buildNumber } = await load('mac/identity.mjs');
const { checkPrivateKey, throwawayKey } = await load('mac/update-key.mjs');

test('versions below 1.2 are the Electron app, and 1.2 with its prereleases and all later ones the native app', () => {
  for (const version of ['0.9.0', '1.0.0', '1.1.0-beta.8', '1.1.0-test.1', '1.1.0', '1.1.12']) assert.equal(appOfVersion(version), 'electron', version);
  for (const version of ['1.2.0-test.1', '1.2.0-beta.1', '1.2.0', '1.2.1-beta.1', '1.10.0', '2.0.0-beta.1', '2.0.0', '10.0.0']) assert.equal(appOfVersion(version), 'native', version);
  for (const version of ['', undefined, '1.2', 'v1.2.0', '1.2.0\n', '1.2.0\napp=electron']) assert.throws(() => appOfVersion(version), /No version of a release/);
  assert.equal(appOfTag('docs-2026'), undefined);
});

test('each app has one branch that releases it, and a branch only versions of its app', () => {
  assert.deepEqual([branchOfApp('native'), branchOfApp('electron'), appOfBranch('main'), appOfBranch(maintenanceBranch), appOfBranch('release/1.1.0-beta.7'), appOfBranch('')], ['main', maintenanceBranch, 'native', 'electron', undefined, undefined]);
  // Not among the branches of single versions, which the repository has many of.
  assert.doesNotMatch(maintenanceBranch, /^release\//);
  for (const version of ['1.2.0-beta.1', '1.2.0', '1.2.0-test.3', '2.0.0']) {
    assert.deepEqual(releaseBranch(version, 'v' + version), { app: 'native', branch: 'main' });
    assert.equal(requireVersionOfBranch('main', version), 'native');
    assert.throws(() => requireVersionOfBranch(maintenanceBranch, version), /is the native app, but maintenance\/1\.1 releases the Electron app\. Its releases are tagged on main/);
    assert.equal(requireVersionOfBranch('some/feature', version), undefined);
  }
  for (const version of ['1.1.0', '1.1.1-beta.1', '1.1.9', '1.1.0-test.1', '1.0.3']) {
    assert.deepEqual(releaseBranch(version, 'v' + version), { app: 'electron', branch: maintenanceBranch });
    assert.equal(requireVersionOfBranch(maintenanceBranch, version), 'electron');
    // main never goes back to a version of the Electron app.
    assert.throws(() => requireVersionOfBranch('main', version), /is the Electron app, but main releases the native app\. Its releases are tagged on maintenance\/1\.1/);
    assert.equal(requireVersionOfBranch('some/feature', version), undefined);
  }
  assert.throws(() => releaseBranch('1.1.1', 'v1.2.0'), /not of the same app/);
  assert.throws(() => releaseBranch('1.2.0', 'v1.1.1'), /not of the same app/);
  assert.throws(() => releaseBranch('1.2.0', 'main'), /not of the same app/);
  assert.throws(() => releaseBranch('next'), /No version of a release/);
});

test('the check of a pushed branch and the demand for one app go by package.json', async () => {
  const { version } = JSON.parse(await readFile('package.json', 'utf8')), app = appOfVersion(version), other = app === 'native' ? 'electron' : 'native';
  const start = (script: string, args: string[], env: Record<string, string> = {}) => spawnSync(process.execPath, [script, ...args], { encoding: 'utf8', env: { ...process.env, GITHUB_OUTPUT: '', GITHUB_REF_TYPE: '', GITHUB_REF_NAME: '', ...env } });
  const pushed = (name: string, type = 'branch') => start('scripts/release-branch.mjs', ['--pushed'], { GITHUB_REF_TYPE: type, GITHUB_REF_NAME: name });
  assert.equal(pushed(branchOfApp(app)).status, 0);
  const wrong = pushed(branchOfApp(other));
  assert.equal(wrong.status, 1);
  assert.match(wrong.stderr, /Its releases are tagged on/);
  assert.match(pushed('some/feature').stdout, /no branch that releases an app/);
  assert.match(pushed('main', 'tag').stdout, /no branch that releases an app/, 'a tag that is named like a branch');
  assert.equal(start('scripts/release-app.mjs', ['--require', app]).status, 0);
  const refused = start('scripts/release-app.mjs', ['--require', other]);
  assert.equal(refused.status, 1);
  assert.match(refused.stderr, new RegExp('this needs a version of the ' + other + ' app'));
});

test('versions are ordered as semantic versions', () => {
  const ordered = ['1.0.0', '1.1.0-beta.2', '1.1.0-beta.10', '1.1.0-beta.10.1', '1.1.0-test.1', '1.1.0', '1.1.1-beta.1', '1.1.1', '1.1.10', '1.2.0-beta.1', '1.2.0', '2.0.0'];
  for (const [i, a] of ordered.entries()) for (const [j, b] of ordered.entries()) assert.equal(Math.sign(compareVersions(a, b)), Math.sign(i - j), a + ' and ' + b);
  assert.ok(compareVersions('1.1.0-1', '1.1.0-beta') < 0, 'a number before a word');
});

test('the notes of a release start at the release before it of the same app', async () => {
  const listed = (tags: [string, boolean?][]) => async (path: string) => ({ status: 200, body: path.endsWith('page=1') ? tags.map(([tag_name, draft = false]) => ({ tag_name, draft })) : [] });
  const published: [string, boolean?][] = [['v1.2.0'], ['v1.2.0-beta.1'], ['v1.1.1-test.1', true], ['v1.1.0'], ['v1.1.0-beta.8'], ['v1.1.0-beta.10'], ['v1.0.2'], ['docs'], ['v1.1.5', true]];
  const before = (tag: string, tags = published) => previousTag(tag, listed(tags));
  // A repair of the bridge after the native app is out: not from 1.2.0, which is on the other branch.
  assert.equal(await before('v1.1.1'), 'v1.1.0');
  assert.equal(await before('v1.1.1-beta.1'), 'v1.1.0');
  assert.equal(await before('v1.1.0'), 'v1.1.0-beta.10', 'by number, and no draft');
  assert.equal(await before('v1.2.1'), 'v1.2.0');
  assert.equal(await before('v1.2.0'), 'v1.2.0-beta.1');
  assert.equal(await before('v1.2.0-beta.1'), undefined, 'the first of its app');
  assert.equal(await before('v1.2.0', [['v1.2.0', true], ['v1.1.0']]), undefined, 'not itself');
  // More than one page, and a page that fails.
  const pages = async (path: string) => ({ status: 200, body: path.endsWith('page=1') ? Array.from({ length: 100 }, () => ({ tag_name: 'v1.0.0', draft: false })) : [{ tag_name: 'v1.1.0', draft: false }] });
  assert.equal(await previousTag('v1.1.1', pages), 'v1.1.0');
  await assert.rejects(previousTag('v1.1.1', async (path: string) => path.endsWith('page=1') ? pages(path) : { status: 503 }), /Release listing failed with HTTP 503\. No release was created/);
  // What `gh release create` is told.
  const created = async (tag: string, notes?: string) => {
    let args: string[] = [];
    await publishDraft({ tag, prerelease: false, files: ['one.zip'], notes }, async (path: string) => path.includes('/tags/') ? { status: 404 } : listed(published.filter(([name]) => name !== tag))(path),
      async (_: string, given: string[]) => { if (given[1] === 'create') args = given; return { stdout: JSON.stringify({ isDraft: true, url: 'draft', assets: [{ name: 'one.zip' }] }) }; });
    return args.join(' ');
  };
  assert.match(await created('v1.1.1'), /--generate-notes --notes-start-tag v1\.1\.0 --title/);
  assert.match(await created('v1.2.0-beta.1'), /--verify-tag --generate-notes --title/);
  // Notes written by hand come above the generated ones.
  assert.equal(notesFile('v1.2.0'), 'docs/release-notes/1.2.0.md');
  assert.match(await created('v1.2.0', notesFile('v1.2.0')), /--verify-tag --notes-file docs\/release-notes\/1\.2\.0\.md --generate-notes /);
});

test('a draft gets exactly the files of its app', () => {
  assert.deepEqual(releaseAssets('1.2.0'), [...Object.values(nativeAppAssets('1.2.0')), ...channels.map((channel: string) => appcastAsset('1.2.0', channel))], 'by the names under which the feeds look for them');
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

const repo = 'wirhabenzeit/imageflow', signature = JSON.parse(await readFile('tests/native-update-feed.json', 'utf8')).release.edSignature;
const release = (version: string, published: string, names: string[] = releaseAssets(version)): PublishedRelease => ({ tag_name: 'v' + version, draft: false, prerelease: version.includes('-'), published_at: published, name: version, body: '',
  assets: names.map((name) => ({ name, size: 1000, state: 'uploaded', digest: 'sha256:' + 'a'.repeat(64), browser_download_url: `https://github.com/${repo}/releases/download/v${version}/${name}` })) });
const signed = (...versions: string[]) => new Map(versions.map((version) => [version, { version, build: buildNumber(version), minimumSystemVersion: '15.0', size: 1000, sha256: 'a'.repeat(64), legacyImport: true, edSignature: signature }]));
/** The versions that the generated files name: [stable, beta] of each feed and of what the bridge hands over to, and the disk images of the website. */
async function heads(releases: PublishedRelease[], pins: { stable: string | null, beta: string | null }) {
  const folder = await mkdtemp(join(tmpdir(), 'if-feeds-'));
  try {
    await generateUpdateFeeds(releases, folder, repo, { pins, assets: signed(...Object.values(pins).filter((pin) => pin !== null)) });
    const json = async (path: string) => JSON.parse(await readFile(join(folder, 'updates', path), 'utf8'));
    const of = async (base: string, file = 'RELEASES.json') => Promise.all(['stable', 'beta'].map(async (channel) => (await json(`${base}${channel}/darwin-arm64/${file}`)).release?.version ?? null));
    const images = async (path: string) => { const { stable, beta } = await json(path); return [stable?.version ?? null, beta?.version ?? null]; };
    return { electron: await of(''), native: await of('native/'), handover: await of('native/', 'HANDOVER.json'), downloads: await images('downloads.json'), nativeDownloads: await images('native/downloads.json') };
  } finally { await rm(folder, { recursive: true, force: true }); }
}

test('the feed of the Electron app names its newest release, and that of the native app the pinned one, in whichever order they were published', async () => {
  const bridge = [release('1.1.0-beta.8', '2027-01-01T00:00:00Z'), release('1.1.0', '2027-01-02T00:00:00Z')], none = { stable: null, beta: null }, first = { stable: null, beta: '1.2.0-beta.1' };
  assert.deepEqual(await heads(bridge, none), { electron: ['1.1.0', '1.1.0'], native: [null, null], handover: [null, null], downloads: ['1.1.0', '1.1.0'], nativeDownloads: [null, null] });
  const beta = [release('1.2.0-beta.1', '2027-01-03T00:00:00Z'), ...bridge], one = [null, '1.2.0-beta.1'];
  assert.deepEqual(await heads(beta, first), { electron: ['1.1.0', '1.1.0'], native: one, handover: one, downloads: ['1.1.0', '1.1.0'], nativeDownloads: one });
  // GitHub lists the newest first: here a fix for macOS 13 and 14, after the native app was final. No later release changes what is handed over.
  const all = [release('1.1.2-beta.1', '2027-03-02T00:00:00Z'), release('1.1.1', '2027-03-01T00:00:00Z'), release('1.3.0-beta.1', '2027-02-02T00:00:00Z'), release('1.2.0', '2027-02-01T00:00:00Z'), ...beta];
  const wanted = { electron: ['1.1.1', '1.1.2-beta.1'], native: one, handover: one, downloads: ['1.1.1', '1.1.2-beta.1'], nativeDownloads: ['1.2.0', '1.3.0-beta.1'] };
  assert.deepEqual(await heads(all, first), wanted);
  assert.deepEqual(await heads([...all].reverse(), first), wanted);
  // Until the pin is moved.
  assert.deepEqual((await heads(all, { stable: '1.2.0', beta: '1.2.0' })).handover, ['1.2.0', '1.2.0']);
  // Files that someone put into a release of the other app by hand, and a tag that is no version.
  const mixed = [release('1.3.0', '2027-04-01T00:00:00Z', releaseAssets('1.3.0', 'electron')), release('1.1.3', '2027-04-02T00:00:00Z', releaseAssets('1.1.3', 'native')), { ...release('1.0.0', '2027-04-03T00:00:00Z'), tag_name: 'docs' }, ...all];
  assert.deepEqual(await heads(mixed, first), wanted);
});

test('what the release jobs run before or without `npm ci` needs no package', async () => {
  const folder = await mkdtemp(join(tmpdir(), 'if-release-scripts-'));
  try {
    for (const path of ['scripts', 'src', 'package.json']) await cp(path, join(folder, path), { recursive: true });
    await mkdir(join(folder, 'mac'));
    for (const file of ['update-key', 'appcast', 'sign-update', 'signing', 'credentials', 'artifacts', 'dmg']) await cp(`mac/${file}.mjs`, join(folder, `mac/${file}.mjs`));
    const files = [...['branch', 'metadata', 'secrets', 'draft', 'publish', 'app'].map((name) => `scripts/release-${name}.mjs`), 'scripts/released-templates.mjs', 'scripts/version-changed.mjs', 'scripts/rerun-unacquired.mjs', 'mac/update-key.mjs', 'mac/sign-update.mjs', 'mac/signing.mjs', 'mac/credentials.mjs', 'mac/artifacts.mjs'];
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
