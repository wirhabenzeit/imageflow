// The update feeds of the website, made anew from the published releases with every publication. Who reads which file is in docs/development/native-release.md, The feeds.
import { createHash } from 'node:crypto';
import { mkdir, writeFile } from 'node:fs/promises';
import { dirname, join, resolve } from 'node:path';
import { pathToFileURL } from 'node:url';
import { appOfTag, compareVersions } from './release-app.mjs';
import { buildNumber } from '../mac/identity.mjs';
import { firstNativeRelease, pinnedReleases } from './handover-pin.mjs';
import { appcastAsset, channelOf, channels, verifiedAppcast } from '../mac/appcast.mjs';
import { releasePublicKey } from '../mac/update-key.mjs';
import { buildDownloads, buildNativeUpdateFeeds, buildUpdateFeeds, nativeAppAssets, nativeAppcast, systemIsAtLeast } from '../src/update-feed.ts';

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

/** A small file of a published release, which has to be the one that GitHub lists. */
async function assetOf({ tag_name: tag, assets }, name, repo, request) {
  const asset = assets.find((one) => one.name === name && (!one.state || one.state === 'uploaded')), url = `https://github.com/${repo}/releases/download/${tag}/${name}`;
  if (asset?.browser_download_url !== url || !asset.digest?.startsWith('sha256:') || !(asset.size < 64 * 1024)) throw new Error('Missing digest or unexpected asset: ' + name);
  // GitHub sends to where it keeps the file. The digest is from its list of the releases.
  const response = await request(url, { signal: AbortSignal.timeout(30000) });
  if (!response.ok) throw new Error(name + ' failed with HTTP ' + response.status + '. Existing feeds must not be replaced.');
  const bytes = Buffer.from(await response.arrayBuffer());
  if (createHash('sha256').update(bytes).digest('hex') !== asset.digest.slice(7)) throw new Error('Not the file that was released: ' + name);
  return bytes;
}
const versionOf = ({ tag_name: tag }) => tag.slice(1);
/** The native releases of a channel, the newest first. The version decides, and a final one must also be a full release on GitHub, as for the Electron app (`buildUpdateFeeds`). */
const nativeReleases = (releases) => releases.filter(({ tag_name: tag, draft, published_at: published, prerelease }) => {
  const channel = !draft && published && appOfTag(tag) === 'native' ? channelOf(tag.slice(1)) : undefined;
  return channel === 'beta' || channel === 'stable' && !prerelease;
}).sort((a, b) => compareVersions(versionOf(b), versionOf(a)));

/** What the pinned releases say of their native build (`NativeUpdateAsset`), by version. */
export async function pinnedAssets(releases, repo, { pins = pinnedReleases, request = fetch } = {}) {
  const found = new Map();
  for (const version of new Set(Object.values(pins).filter(Boolean))) {
    const release = nativeReleases(releases).find((one) => versionOf(one) === version);
    if (!release) throw new Error('The pinned release is not published: ' + version + ' (scripts/handover-pin.mjs). Existing feeds must not be replaced.');
    const about = JSON.parse((await assetOf(release, nativeAppAssets(version).update, repo, request)).toString('utf8'));
    if (about.build !== buildNumber(version)) throw new Error('The build number is not that of ' + version + ': ' + about.build);
    found.set(version, about);
  }
  return found;
}
/**
 * The one release that a channel hands over to and that apps without the signed appcast get, or null: that of scripts/handover-pin.mjs, whatever was published since. An error if it
 * is not one that every Mac which asks can take, and that takes over what the Electron app left.
 */
export function pinnedFeed(channel, releases, assets, repo, pins = pinnedReleases) {
  const version = pins[channel], feed = { schemaVersion: 1, channel, platform: 'darwin-arm64', release: null };
  if (!version) return feed;
  if (channel === 'stable' && channelOf(version) !== 'stable') throw new Error('The stable channel cannot hand over to a beta: ' + version);
  const [release] = buildNativeUpdateFeeds(nativeReleases(releases).filter((one) => versionOf(one) === version), assets, repo).releases;
  if (!release) throw new Error('The pinned release is not published: ' + version);
  if (!systemIsAtLeast('15.0', release.minimumSystemVersion)) throw new Error('The pinned release must run on macOS 15.0: ' + version);
  if (version !== firstNativeRelease && assets.get(version).legacyImport !== true) throw new Error('The pinned release must take over what the Electron app left: ' + version);
  return { ...feed, release };
}
/**
 * The signed appcast of each channel, as the newest release of it brought it. While the stable channel has no final release, that is the empty one of the newest beta. None at all as
 * long as only the first native release is out, which has none and reads none.
 */
export async function signedAppcasts(releases, repo, { publicKey = releasePublicKey, request = fetch } = {}) {
  const found = {}, all = nativeReleases(releases).filter((release) => compareVersions(versionOf(release), firstNativeRelease) > 0);
  for (const channel of channels) {
    const head = all.find((release) => channel === 'beta' || channelOf(versionOf(release)) === 'stable'), release = head ?? all[0];
    if (!release) continue;
    const version = versionOf(release), name = appcastAsset(version, channel), bytes = await assetOf(release, name, repo, request), text = verifiedAppcast(bytes, publicKey);
    // The signature says that the release job made it. That it is of this release, and of the ZIP that is there now, is asked here, as no app could tell.
    const zip = nativeAppAssets(version).zip, size = release.assets.find((one) => one.name === zip)?.size, items = text.match(/<item>/g)?.length ?? 0;
    const says = [`<sparkle:shortVersionString>${version}</`, `<sparkle:version>${buildNumber(version)}</`, `url="https://github.com/${repo}/releases/download/v${version}/${zip}" length="${size}"`];
    if (items !== (head ? 1 : 0) || head && !says.every((one) => text.includes(one))) throw new Error('The appcast is not that of its release: ' + name);
    found[channel] = { version: head ? version : null, bytes };
  }
  return found;
}

/** `assets`: of `pinnedAssets`. `appcasts`: of `signedAppcasts`. */
export async function generateUpdateFeeds(releases, destination, repo = 'wirhabenzeit/imageflow', { pins = pinnedReleases, assets = new Map(), appcasts = {} } = {}) {
  // Validate every platform before writing any files or replacing a published site.
  // By its version, not only by the names of its files, a release is in the feed of one app: macOS 13 and 14 keep the newest 1.1.
  const electron = releases.filter(({ tag_name: tag }) => appOfTag(tag) === 'electron');
  const platforms = ['darwin-arm64', 'darwin-x64'].map((platform) => ({ platform, ...buildUpdateFeeds(electron, platform, repo) }));
  const pinned = channels.map((channel) => pinnedFeed(channel, releases, assets, repo, pins));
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
  const ofNative = join(destination, 'updates/native');
  const write = async (path, text) => { await mkdir(dirname(path), { recursive: true }); await writeFile(path, text); };
  for (const feed of pinned) {
    const text = JSON.stringify(feed, null, 2) + '\n', folder = join(ofNative, feed.channel, feed.platform);
    // For the bridge, and the same for 1.2.0-beta.1.
    await write(join(folder, 'HANDOVER.json'), text);
    await write(join(folder, 'RELEASES.json'), text);
    if (!feed.release) continue;
    const one = join(ofNative, 'releases', feed.release.version, feed.platform);
    await write(join(one, 'update.json'), JSON.stringify(feed.release, null, 2) + '\n');
    // For 1.2.0-beta.1 alone, whose Sparkle takes the release only as an appcast of one item that says what the JSON says.
    await write(join(one, 'appcast.xml'), nativeAppcast(feed.release));
  }
  for (const [channel, { bytes }] of Object.entries(appcasts)) await write(join(ofNative, channel, 'darwin-arm64', 'appcast.xml'), bytes);
  // The disk images are for whoever installs the app anew, so they are of the newest release.
  const newest = nativeReleases(releases).filter((release) => release.assets.some(({ name }) => name === nativeAppAssets(versionOf(release)).zip));
  const head = (release) => ({ release: release ? { version: versionOf(release) } : null });
  const heads = { stable: head(newest.find((release) => channelOf(versionOf(release)) === 'stable')), beta: head(newest[0]) };
  await write(join(ofNative, 'downloads.json'), JSON.stringify(buildDownloads(releases, heads, repo, (version) => nativeAppAssets(version).dmg), null, 2) + '\n');
  await writeFile(join(destination, '.nojekyll'), '');
}
if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const destination = resolve(process.argv[2] || '.build/update-site'), repo = process.env.GH_REPO || 'wirhabenzeit/imageflow';
  const releases = await publishedReleases(repo), appcasts = await signedAppcasts(releases, repo);
  await generateUpdateFeeds(releases, destination, repo, { assets: await pinnedAssets(releases, repo), appcasts });
  for (const channel of channels) console.log(`${channel}: hands over to ${pinnedReleases[channel] ?? 'nothing'}, signed appcast ${appcasts[channel] ? 'with ' + (appcasts[channel].version ?? 'no release') : 'not there yet'}`);
  console.log('Stable and beta update feeds prepared at ' + destination);
}
