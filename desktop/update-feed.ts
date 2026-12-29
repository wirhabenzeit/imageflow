import semver from 'semver';
import { nativeUpdateURL, parseNativeUpdate, parseUpdateRelease, runsNativeApp, selectHandover, selectUpdate } from '../src/update-feed';
import type { UpdateChannel } from '../src/update-feed';

declare const __IMAGEFLOW_UPDATE_TEST__: { baseURL: string; profile: string; book: string; debugPort: number;
  /** Only for the rehearsal of the hand-over (mac/checks/handover.mjs): this native version counts as downloaded, and the check puts it in place instead of Squirrel. */ handover?: string } | null;
// esbuild embeds this only in explicitly isolated upgrade fixtures. Production has no runtime URL override.
export const updateTestConfiguration = typeof __IMAGEFLOW_UPDATE_TEST__ === 'undefined' ? null : __IMAGEFLOW_UPDATE_TEST__;

export async function readUpdateJSON(url: string, request: typeof fetch = fetch) {
  const response = await request(url, { signal: AbortSignal.timeout(15000), cache: 'no-store', redirect: 'error' });
  if (!response.ok || !response.body) throw new Error('Update feed returned HTTP ' + response.status);
  const reader = response.body.getReader(), chunks: Uint8Array[] = [];
  let length = 0;
  try {
    for (;;) {
      const { value, done } = await reader.read();
      if (done) break;
      length += value.byteLength;
      if (length > 64 * 1024) throw new Error('Update metadata exceeds 64 KiB.');
      chunks.push(value);
    }
  } finally { await reader.cancel(); }
  return JSON.parse(Buffer.concat(chunks).toString('utf8')) as unknown;
}
type FeedCheck = { baseURL: string; channel: UpdateChannel; platform: string; installed: string;
  request?: typeof fetch; current: () => void; native: { setFeedURL(options: { url: string; serverType: 'default' }): void; checkForUpdates(): void } };
/** The Electron release to update to, if there is one, and where Squirrel finds it. */
async function electronRelease({ baseURL, channel, platform, installed, request }: FeedCheck) {
  const release = selectUpdate(await readUpdateJSON(`${baseURL}/${channel}/${platform}/RELEASES.json`, request), channel, platform, installed);
  if (!release) return;
  const url = nativeUpdateURL(baseURL, platform, release.version);
  const payload = parseUpdateRelease(await readUpdateJSON(url, request));
  if (JSON.stringify(payload) !== JSON.stringify(release)) throw new Error('Update release metadata changed during the check.');
  return { version: release.version, url };
}
/** The native release to hand over to, if there is one. Its `update.json` has what Squirrel reads (`url`, `name`, `notes`, `pub_date`), and more that it ignores. */
async function nativeRelease({ baseURL, channel, platform, installed, request }: FeedCheck, system: string) {
  const base = baseURL + '/native';
  const release = selectHandover(await readUpdateJSON(`${base}/${channel}/${platform}/HANDOVER.json`, request), channel, platform, installed, system);
  if (!release) return;
  const url = nativeUpdateURL(base, platform, release.version);
  if (JSON.stringify(parseNativeUpdate(await readUpdateJSON(url, request))) !== JSON.stringify(release)) throw new Error('Native release metadata changed during the check.');
  return { version: release.version, url };
}
/**
 * One check for updates, and the bridge to the native app (docs/development/native-release.md, The macOS cut-off). Where the native app runs, both feeds are read, and Squirrel gets
 * the earlier of the two releases that are later than this app: a repaired bridge comes before the hand-over, as Squirrel's failures arrive long after this and the next check would
 * only repeat them. An Electron release above the native one does not count. Whatever is wrong with one feed, or takes longer than `patience`, leaves the check to the other.
 */
export async function checkUpdateFeed(options: FeedCheck & { system: string; patience?: number;
  /** Squirrel is about to be given a native release. */ handingOver?: (version: string) => void; log?: (text: string, error: unknown) => void }) {
  const { platform, system, native, current, handingOver, log, patience = 10000 } = options;
  // Server mode avoids Squirrel's numeric-string comparison, which orders 1.0.0-beta above 1.0.0.
  // SemVer/channel checks above decide eligibility; Squirrel verifies and installs the signed ZIP.
  const install = (url: string) => { native.setFeedURL({ url, serverType: 'default' }); native.checkForUpdates(); };
  const own = electronRelease(options);
  if (runsNativeApp(platform, system)) {
    let timer: ReturnType<typeof setTimeout> | undefined;
    // One limit for all that is read before a hand-over.
    const late = new Promise<never>((_, reject) => { timer = setTimeout(() => reject(new Error('The update feeds took too long.')), patience); });
    late.catch(() => {});
    own.catch(() => {});
    const next = await Promise.race([nativeRelease(options, system), late]).catch((error) => { log?.('the native feed', error); });
    const before = next && await Promise.race([own, late]).catch((error) => { log?.('the feed, before the hand-over', error); });
    clearTimeout(timer);
    if (next && !(before && semver.lt(before.version, next.version))) { handingOver?.(next.version); install(next.url); return; }
  }
  const release = await own;
  if (release) install(release.url); else current();
}
