import { createHash } from 'node:crypto';
import { mkdir, writeFile } from 'node:fs/promises';
import { dirname, join, resolve } from 'node:path';
import { pathToFileURL } from 'node:url';
import { appOfTag } from './release-app.mjs';
import { buildNumber } from './mac-identity.mjs';
import { buildDownloads, buildHandoverFeed, buildNativeUpdateFeeds, buildUpdateFeeds, nativeAppAssets, nativeAppcast } from '../src/update-feed.ts';

export async function publishedReleases(repo, request = fetch) {
  if (!/^[\w.-]+\/[\w.-]+$/.test(repo)) throw new Error('Invalid repository.');
  const releases = [];
  for (let page = 1; page <= 100; page++) {
    const response = await request(`https://api.github.com/repos/${repo}/releases?per_page=100&page=${page}`, {
      headers: { Accept: 'application/vnd.github+json', ...(process.env.GH_TOKEN ? { Authorization: 'Bearer ' + process.env.GH_TOKEN } : {}) },
      signal: AbortSignal.timeout(30000), redirect: 'error',
    });
    if (!response.ok) throw new Error('Release listing failed with HTTP ' + response.status + '. Existing feeds must not be replaced.');
    const items = await response.json();
    if (!Array.isArray(items)) throw new Error('Invalid release-list response.');
    releases.push(...items);
    if (items.length < 100) return releases;
  }
  throw new Error('Release-list pagination limit exceeded.');
}
/** What the published releases with a native build say of it (`NativeUpdateAsset`), by version. */
export async function nativeUpdateAssets(releases, repo, request = fetch) {
  const found = new Map();
  for (const { tag_name: tag, draft, published_at: published, assets } of releases) {
    const version = tag.slice(1), names = nativeAppAssets(version);
    if (draft || !published || !assets.some(({ name }) => name === names.zip)) continue;
    const asset = assets.find(({ name }) => name === names.update), url = `https://github.com/${repo}/releases/download/${tag}/${names.update}`;
    if (asset?.browser_download_url !== url || !asset.digest?.startsWith('sha256:') || !(asset.size < 64 * 1024)) throw new Error('Missing digest or unexpected asset: ' + names.update);
    // GitHub sends to where it keeps the file. The digest is from its list of the releases.
    const response = await request(url, { signal: AbortSignal.timeout(30000) });
    if (!response.ok) throw new Error(names.update + ' failed with HTTP ' + response.status + '. Existing feeds must not be replaced.');
    const bytes = Buffer.from(await response.arrayBuffer());
    if (createHash('sha256').update(bytes).digest('hex') !== asset.digest.slice(7)) throw new Error('Not the file that was released: ' + names.update);
    const about = JSON.parse(bytes.toString('utf8'));
    if (about.build !== buildNumber(version)) throw new Error('The build number is not that of ' + version + ': ' + about.build);
    found.set(version, about);
  }
  return found;
}
export async function generateUpdateFeeds(releases, destination, repo = 'wirhabenzeit/imageflow', nativeAssets = new Map()) {
  // Validate every platform before writing any files or replacing a published site.
  // By its version, not only by the names of its files, a release is in the feed of one app: macOS 13 and 14 keep the newest 1.1.
  const of = (app) => releases.filter(({ tag_name: tag }) => appOfTag(tag) === app);
  const platforms = ['darwin-arm64', 'darwin-x64'].map((platform) => ({ platform, ...buildUpdateFeeds(of('electron'), platform, repo) }));
  const native = buildNativeUpdateFeeds(of('native'), nativeAssets, repo);
  for (const { platform, stable, beta, releases: entries } of platforms) {
    for (const feed of [stable, beta]) {
      const folder = join(destination, 'updates', feed.channel, platform);
      await mkdir(folder, { recursive: true });
      await writeFile(join(folder, 'RELEASES.json'), JSON.stringify(feed, null, 2) + '\n');
    }
    for (const release of entries) {
      const folder = join(destination, 'updates', 'releases', release.version, platform);
      await mkdir(folder, { recursive: true });
      await writeFile(join(folder, 'update.json'), JSON.stringify(release, null, 2) + '\n');
    }
  }
  const arm = platforms.find((p) => p.platform === 'darwin-arm64');
  await writeFile(join(destination, 'updates', 'downloads.json'), JSON.stringify(buildDownloads(releases, arm, repo), null, 2) + '\n');
  // The native app's: the same layout below a folder of its own, and an appcast beside each release.
  const ofNative = join(destination, 'updates/native');
  const write = async (path, text) => { await mkdir(dirname(path), { recursive: true }); await writeFile(path, text); };
  for (const feed of [native.stable, native.beta]) await write(join(ofNative, feed.channel, feed.platform, 'RELEASES.json'), JSON.stringify(feed, null, 2) + '\n');
  for (const channel of ['stable', 'beta']) await write(join(ofNative, channel, 'darwin-arm64', 'HANDOVER.json'), JSON.stringify(buildHandoverFeed(native.releases, channel), null, 2) + '\n');
  for (const release of native.releases) {
    const folder = join(ofNative, 'releases', release.version, 'darwin-arm64');
    await write(join(folder, 'update.json'), JSON.stringify(release, null, 2) + '\n');
    await write(join(folder, 'appcast.xml'), nativeAppcast(release));
  }
  await write(join(ofNative, 'downloads.json'), JSON.stringify(buildDownloads(releases, native, repo, (version) => nativeAppAssets(version).dmg), null, 2) + '\n');
  await writeFile(join(destination, '.nojekyll'), '');
}
if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const destination = resolve(process.argv[2] || '.build/update-site'), repo = process.env.GH_REPO || 'wirhabenzeit/imageflow';
  const releases = await publishedReleases(repo);
  await generateUpdateFeeds(releases, destination, repo, await nativeUpdateAssets(releases, repo));
  console.log('Stable and beta update feeds prepared at ' + destination);
}
