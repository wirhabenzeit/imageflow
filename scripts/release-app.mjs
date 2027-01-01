// Which app a version is: ImageFlow 1.0 and 1.1 are the Electron app, 1.2 and later the native one (mac/). The release workflow, the packaged-app tests and the update feeds
// ask here, so the rule is written once. It goes by major.minor: 1.2.0-beta.1 is native, although it sorts before 1.2.0.
//
//   node scripts/release-app.mjs                      says it of package.json, and sets the workflow output `app`
//   node scripts/release-app.mjs --require electron   fails unless package.json has a version of that app
//
// It also says which branch releases which app. The native app is released from `main`. The Electron app is released from one maintenance branch, so that `main` never
// has an Electron version again (#794, docs/development/native-release.md, Two release lines).
//
// The release jobs run this without installed packages, so it imports none.
import { appendFile, readFile } from 'node:fs/promises';
import { pathToFileURL } from 'node:url';

/** 'electron' or 'native', or undefined for a tag that is no version. */
export function appOfTag(tag) {
  const [, major, minor] = /^v(\d+)\.(\d+)\.\d+(?:-[0-9A-Za-z.-]+)?$/.exec(tag ?? '')?.map(Number) ?? [];
  if (major === undefined) return undefined;
  return major > 1 || (major === 1 && minor >= 2) ? 'native' : 'electron';
}
export function appOfVersion(version) {
  const app = appOfTag('v' + version);
  if (!app) throw new Error('No version of a release: ' + version);
  return app;
}
/**
 * The branch that every 1.1.x is tagged on. Not below `release/`: the branches there (`release/1.1.0-beta.7`, `release/native-pipeline`) are finished pull requests of single
 * versions, which a protection rule for `release/*` would cover too, and `release/1.1` beside `release/1.1.0-beta.1` reads as one more of them.
 */
export const maintenanceBranch = 'maintenance/1.1';
/** The branch whose history a tag of this app has to be in. */
export const branchOfApp = (app) => app === 'native' ? 'main' : maintenanceBranch;
/** The app that a branch releases, or undefined for a branch that releases none. */
export const appOfBranch = (branch) => branch === 'main' ? 'native' : branch === maintenanceBranch ? 'electron' : undefined;
/** Below zero if `a` is the earlier version, as semantic versions are ordered: 1.1.0-beta.8 before 1.1.0, beta.9 before beta.10. */
export function compareVersions(a, b) {
  const parts = (version) => { const [core, ...rest] = version.split('-'); return [core.split('.').map(Number), rest.length ? rest.join('-').split('.') : undefined]; };
  const [coreA, preA] = parts(a), [coreB, preB] = parts(b);
  for (let i = 0; i < 3; i++) if (coreA[i] !== coreB[i]) return coreA[i] - coreB[i];
  if (!preA || !preB) return preA ? -1 : preB ? 1 : 0;
  for (let i = 0; i < Math.max(preA.length, preB.length); i++) {
    const [x, y] = [preA[i], preB[i]];
    if (x === y) continue;
    if (x === undefined || y === undefined) return x === undefined ? -1 : 1;
    const [numberX, numberY] = [/^\d+$/.test(x), /^\d+$/.test(y)];
    if (numberX && numberY) return Number(x) - Number(y);
    return numberX ? -1 : numberY ? 1 : x < y ? -1 : 1;
  }
  return 0;
}
/**
 * The files of a release, all of which it needs. The first four of the native app are `nativeAppAssets` of scripts/update-feed.ts, which needs a package; a test holds them together. By those
 * names the pinned release is found (scripts/handover-pin.mjs), so `-native-` can go from them once no later release can become the pinned one. The last two are the signed appcasts
 * (mac/appcast.mjs).
 */
export const releaseAssets = (version, app = appOfVersion(version)) => app === 'native'
  ? [`ImageFlow-${version}-native-mac-arm64.zip`, `ImageFlow-${version}-native-mac-arm64.json`, `ImageFlow-${version}-native-arm64.dmg`, `ImageFlow-${version}-native-mac-arm64.dSYM.zip`,
    ...['stable', 'beta'].map((channel) => `ImageFlow-${version}-appcast-${channel}.xml`)]
  : [`ImageFlow-${version}-mac-arm64.zip`, `ImageFlow-${version}-arm64.dmg`];

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const { version } = JSON.parse(await readFile(new URL('../package.json', import.meta.url), 'utf8')), app = appOfVersion(version);
  const required = process.argv[2] === '--require' ? process.argv[3] : undefined;
  if (required && app !== required) throw new Error('ImageFlow ' + version + ' is the ' + app + ' app, and this needs a version of the ' + required + ' app.');
  if (process.env.GITHUB_OUTPUT) await appendFile(process.env.GITHUB_OUTPUT, 'app=' + app + '\n');
  console.log('ImageFlow ' + version + ' is the ' + (app === 'native' ? 'native' : 'Electron') + ' app.');
}
