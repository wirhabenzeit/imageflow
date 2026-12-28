// Which app a version is: ImageFlow 1.0 and 1.1 are the Electron app, 1.2 and later the native one (mac/). The release workflow, the packaged-app tests and the update feeds
// ask here, so the rule is written once. It goes by major.minor: 1.2.0-beta.1 is native, although it sorts before 1.2.0.
//
//   node scripts/release-app.mjs    says it of package.json, and sets the workflow output `app`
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
/** The files of a release, all of which it needs. Those of the native app are `nativeAppAssets` of src/update-feed.ts, which needs a package; a test holds them together. */
export const releaseAssets = (version, app = appOfVersion(version)) => app === 'native'
  ? [`ImageFlow-${version}-native-mac-arm64.zip`, `ImageFlow-${version}-native-mac-arm64.json`, `ImageFlow-${version}-native-arm64.dmg`, `ImageFlow-${version}-native-mac-arm64.dSYM.zip`]
  : [`ImageFlow-${version}-mac-arm64.zip`, `ImageFlow-${version}-arm64.dmg`];

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const { version } = JSON.parse(await readFile(new URL('../package.json', import.meta.url), 'utf8')), app = appOfVersion(version);
  if (process.env.GITHUB_OUTPUT) await appendFile(process.env.GITHUB_OUTPUT, 'app=' + app + '\n');
  console.log('ImageFlow ' + version + ' is the ' + (app === 'native' ? 'native' : 'Electron') + ' app.');
}
