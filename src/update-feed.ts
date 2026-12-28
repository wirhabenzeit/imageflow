import semver from 'semver';

export type UpdateChannel = 'stable' | 'beta';
// Builds before 1.0.0 read https://wirhabenzeit.github.io/imageflow/updates, which the Pages workflow keeps publishing.
export const updateBaseURL = 'https://imageflow.uk/updates';
export type UpdateRelease = { version: string; url: string; name: string; notes: string; pub_date: string; sha256: string; size: number };
export type UpdateFeed = { schemaVersion: 1; channel: UpdateChannel; platform: string; release: UpdateRelease | null };
export type PublishedRelease = { tag_name: string; draft: boolean; prerelease: boolean; published_at: string | null;
  name?: string | null; body?: string | null; assets: { name: string; browser_download_url: string; size: number; digest?: string | null; state?: string }[] };
export const isUpdateChannel = (value: unknown): value is UpdateChannel => value === 'stable' || value === 'beta';
export function releaseChannel(version: string): UpdateChannel | undefined {
  if (!semver.valid(version) || version.includes('+')) return;
  const pre = semver.prerelease(version);
  return !pre ? 'stable' : pre[0] === 'beta' ? 'beta' : undefined;
}
export function nativeUpdateURL(base: string, platform: string, version: string) {
  if (!/^darwin-(arm64|x64)$/.test(platform) || !releaseChannel(version)) throw new Error('Invalid update platform/version.');
  return `${base.replace(/\/$/, '')}/releases/${version}/${platform}/update.json`;
}
export function parseUpdateRelease(value: unknown): UpdateRelease {
  const r = value as UpdateRelease;
  if (!r || typeof r !== 'object' || !releaseChannel(r.version) || typeof r.url !== 'string' || new URL(r.url).protocol !== 'https:' ||
      typeof r.name !== 'string' || typeof r.notes !== 'string' || typeof r.pub_date !== 'string' || !Number.isFinite(Date.parse(r.pub_date)) ||
      !/^[a-f0-9]{64}$/.test(r.sha256) || !Number.isSafeInteger(r.size) || r.size <= 0) throw new Error('Invalid update release.');
  return { version: r.version, url: r.url, name: r.name, notes: r.notes, pub_date: r.pub_date, sha256: r.sha256, size: r.size };
}
export function selectUpdate(value: unknown, channel: UpdateChannel, platform: string, installed: string): UpdateRelease | null {
  const feed = value as UpdateFeed;
  if (!semver.valid(installed) || !feed || feed.schemaVersion !== 1 || feed.channel !== channel || feed.platform !== platform) throw new Error('Invalid update feed.');
  if (feed.release === null) return null;
  const release = parseUpdateRelease(feed.release);
  if (channel === 'stable' && releaseChannel(release.version) !== 'stable') throw new Error('The stable feed contains a prerelease.');
  return semver.gt(release.version, installed) ? release : null;
}

/** Published releases are the only source of channel heads; drafts and rehearsal tags never enter a feed. */
export function buildUpdateFeeds(releases: PublishedRelease[], platform = 'darwin-arm64', repo = 'wirhabenzeit/imageflow') {
  if (!/^darwin-(arm64|x64)$/.test(platform) || !/^[\w.-]+\/[\w.-]+$/.test(repo)) throw new Error('Invalid feed target.');
  const found = new Map<string, UpdateRelease>();
  for (const item of releases) {
    if (item.draft || !item.published_at || !item.tag_name.startsWith('v')) continue;
    const version = item.tag_name.slice(1), channel = releaseChannel(version);
    // The version decides the channel. A final version must also be a full GitHub release to reach stable; a beta may be
    // published either as a pre-release or, while ImageFlow has no final release, as GitHub's "Latest" release.
    if (!channel || (channel === 'stable' && item.prerelease)) continue;
    const name = `ImageFlow-${version}-mac-${platform.slice(7)}.zip`;
    const matches = item.assets.filter((a) => a.name === name && (!a.state || a.state === 'uploaded'));
    if (!matches.length) continue;
    if (matches.length !== 1 || found.has(version)) throw new Error('Ambiguous update assets/version: ' + version);
    const asset = matches[0];
    const expected = `https://github.com/${repo}/releases/download/${item.tag_name}/${name}`;
    if (asset.browser_download_url !== expected || !asset.digest?.startsWith('sha256:')) throw new Error('Missing digest or unexpected asset URL: ' + name);
    found.set(version, parseUpdateRelease({ version, url: expected, name: item.name || version,
      notes: (item.body || '').slice(0, 16000), pub_date: item.published_at, size: asset.size, sha256: asset.digest.slice(7) }));
  }
  const all = [...found.values()].sort((a, b) => semver.rcompare(a.version, b.version));
  const feed = (channel: UpdateChannel): UpdateFeed => ({ schemaVersion: 1, channel, platform,
    release: all.find((r) => channel === 'beta' || releaseChannel(r.version) === 'stable') ?? null });
  return { stable: feed('stable'), beta: feed('beta'), releases: all };
}

export type Download = { version: string; url: string; size: number };
export type Downloads = { schemaVersion: 1; stable: Download | null; beta: Download | null };
/** The disk image of each channel's head, for the documentation's download button. A head without one has no link. */
export function buildDownloads(releases: PublishedRelease[], feeds: { stable: UpdateFeed; beta: UpdateFeed }, repo = 'wirhabenzeit/imageflow',
  image = (version: string) => `ImageFlow-${version}-arm64.dmg`): Downloads {
  const download = ({ release }: UpdateFeed): Download | null => {
    if (!release) return null;
    const tag = 'v' + release.version, name = image(release.version);
    const expected = `https://github.com/${repo}/releases/download/${tag}/${name}`;
    const asset = releases.find((r) => r.tag_name === tag && !r.draft)?.assets
      .find((a) => a.name === name && (!a.state || a.state === 'uploaded') && a.browser_download_url === expected);
    return asset ? { version: release.version, url: expected, size: asset.size } : null;
  };
  return { schemaVersion: 1, stable: download(feeds.stable), beta: download(feeds.beta) };
}

/*
 * The feed of the native app (mac/, docs/development/native-release.md, The macOS cut-off). It has paths of its own, with the same layout below them: every Electron
 * release up to now compares only versions, so on macOS 13 and 14 it would take whatever is in its feed. mac/Sources/Updates is the Swift side of what is here;
 * mac/Tests/UpdatesTests/Fixtures/update-feed.json holds both to the same answers.
 */
export const nativeAppUpdateBaseURL = updateBaseURL + '/native';
/** `build`: CFBundleVersion. `edSignature`: of the ZIP, by the key whose public half is in the app. */
export type NativeUpdateRelease = UpdateRelease & { build: string; minimumSystemVersion: string; edSignature: string };
export type NativeUpdateFeed = Omit<UpdateFeed, 'release'> & { release: NativeUpdateRelease | null };
/** What mac/sign-update.mjs says of the ZIP: the asset beside it, named by `nativeAppAssets`. */
export type NativeUpdateAsset = Pick<NativeUpdateRelease, 'version' | 'build' | 'minimumSystemVersion' | 'edSignature' | 'size' | 'sha256'>;
/** Other names than the Electron app's, by which `buildUpdateFeeds` takes no native build. */
export const nativeAppAssets = (version: string) => ({ zip: `ImageFlow-${version}-native-mac-arm64.zip`, update: `ImageFlow-${version}-native-mac-arm64.json`, dmg: `ImageFlow-${version}-native-arm64.dmg`, symbols: `ImageFlow-${version}-native-mac-arm64.dSYM.zip` });

export function parseNativeUpdate(value: unknown): NativeUpdateRelease {
  const release = parseUpdateRelease(value), { build, minimumSystemVersion, edSignature } = value as NativeUpdateRelease;
  if (semver.valid(release.version) !== release.version || typeof build !== 'string' || !/^\d{1,9}\.\d{1,9}\.\d{1,9}$/.test(build) ||
      typeof minimumSystemVersion !== 'string' || !/^\d{1,4}\.\d{1,4}(\.\d{1,4})?$/.test(minimumSystemVersion) ||
      typeof edSignature !== 'string' || !/^[A-Za-z0-9+/]{85}[AQgw]==$/.test(edSignature)) throw new Error('Invalid native update release.');
  return { ...release, build, minimumSystemVersion, edSignature };
}
/** Whether macOS `system` is at least `minimum`. */
export function systemIsAtLeast(system: string, minimum: string) {
  const [has, needs] = [system, minimum].map((text) => text.split('.').map(Number));
  for (let at = 0; at < 3; at += 1) if ((has[at] ?? 0) !== (needs[at] ?? 0)) return (has[at] ?? 0) > (needs[at] ?? 0);
  return true;
}
export type NativeUpdateChoice = { kind: 'current' } | { kind: 'update'; release: NativeUpdateRelease } | { kind: 'needsSystem'; version: string; minimumSystemVersion: string };
/** `selectUpdate`, and only what runs on this Mac. */
export function selectNativeUpdate(value: unknown, channel: UpdateChannel, platform: string, installed: string, system: string): NativeUpdateChoice {
  const isLater = !!selectUpdate(value, channel, platform, installed), head = (value as NativeUpdateFeed).release, release = head && parseNativeUpdate(head);
  if (!release || !isLater) return { kind: 'current' };
  return systemIsAtLeast(system, release.minimumSystemVersion) ? { kind: 'update', release } : { kind: 'needsSystem', version: release.version, minimumSystemVersion: release.minimumSystemVersion };
}

/** The oldest macOS of the first native releases. The released Electron apps have it built in. */
const handoverSystem = '26.0';
/** Whether the native app runs on such a Mac at all: macOS 26 on Apple silicon. No other one asks for its feed. */
export const runsNativeApp = (platform: string, system: string) => platform === 'darwin-arm64' && systemIsAtLeast(system, handoverSystem);
/**
 * The native release that the Electron app `installed` hands over to, by the HANDOVER.json of its channel. None for a feed that is empty, malformed or of another channel, for a
 * release that is not later, and for one that needs a later macOS: then the Electron app's own feed decides, as if there were no native one.
 */
export function selectHandover(value: unknown, channel: UpdateChannel, platform: string, installed: string, system: string): NativeUpdateRelease | null {
  if (!runsNativeApp(platform, system)) return null;
  try {
    const choice = selectNativeUpdate(value, channel, platform, installed, system);
    return choice.kind === 'update' ? choice.release : null;
  } catch { return null; }
}

/** The releases that have a native build, and what each says of it, by version. One whose ZIP is another than that stops the publication, as in `buildUpdateFeeds`. */
export function buildNativeUpdateFeeds(releases: PublishedRelease[], assets: Map<string, NativeUpdateAsset>, repo = 'wirhabenzeit/imageflow') {
  // Everything but the names of the assets is decided there.
  const renamed = releases.map((release) => {
    const version = release.tag_name.slice(1), { zip } = nativeAppAssets(version), electron = `ImageFlow-${version}-mac-arm64.zip`;
    return { ...release, assets: release.assets.filter(({ name }) => name !== electron).map((asset) => asset.name !== zip ? asset
      : { ...asset, name: electron, browser_download_url: asset.browser_download_url.endsWith('/' + zip) ? asset.browser_download_url.slice(0, -zip.length) + electron : '' }) };
  });
  const found = new Map(buildUpdateFeeds(renamed, 'darwin-arm64', repo).releases.map((release) => {
    const { version } = release, about = assets.get(version);
    if (!about || about.version !== version || about.size !== release.size || about.sha256 !== release.sha256) throw new Error('The release does not say how its native build was signed: ' + version);
    return [version, parseNativeUpdate({ ...release, url: release.url.replace(/[^/]+$/, nativeAppAssets(version).zip), build: about.build, minimumSystemVersion: about.minimumSystemVersion, edSignature: about.edSignature })];
  }));
  const feed = (channel: UpdateChannel): NativeUpdateFeed => {
    const head = [...found.keys()].find((version) => channel === 'beta' || releaseChannel(version) === 'stable');
    return { schemaVersion: 1, channel, platform: 'darwin-arm64', release: head ? found.get(head)! : null };
  };
  return { stable: feed('stable'), beta: feed('beta'), releases: [...found.values()] };
}
/**
 * What the Electron app reads (HANDOVER.json) instead of the head of `channel`: the newest of the native `releases` that every Mac which asks can run. A later one that needs a
 * later macOS does not hide it; from there the native app updates itself.
 */
export function buildHandoverFeed(releases: NativeUpdateRelease[], channel: UpdateChannel): NativeUpdateFeed {
  const [release = null] = releases.filter(({ version, minimumSystemVersion }) => (channel === 'beta' || releaseChannel(version) === 'stable') && systemIsAtLeast(handoverSystem, minimumSystemVersion))
    .sort((a, b) => semver.rcompare(a.version, b.version));
  return { schemaVersion: 1, channel, platform: 'darwin-arm64', release };
}

const escapeXML = (text: string) => text.replace(/[&<>"']/g, (letter) => `&#${letter.charCodeAt(0)};`);
/**
 * The same release as the one item of an appcast, which is the only form in which Sparkle takes it, and only over HTTP. The app chooses by the JSON files, and lets Sparkle
 * go on only if the item says the same (mac/Sources/App/SparkleUpdater.swift).
 */
export function nativeAppcast(release: NativeUpdateRelease) {
  return `<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>ImageFlow</title>
    <item>
      <title>${escapeXML(release.version)}</title>
      <pubDate>${new Date(release.pub_date).toUTCString()}</pubDate>
      <sparkle:version>${escapeXML(release.build)}</sparkle:version>
      <sparkle:shortVersionString>${escapeXML(release.version)}</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>${escapeXML(release.minimumSystemVersion)}</sparkle:minimumSystemVersion>
      <enclosure url="${escapeXML(release.url)}" length="${release.size}" type="application/octet-stream" sparkle:edSignature="${escapeXML(release.edSignature)}" />
    </item>
  </channel>
</rss>
`;
}
