import { join } from 'node:path';
import { nativeAppAssets } from '../src/update-feed.ts';

export const packagedMacApp = (root, arch = process.arch) => join(root, 'out', `ImageFlow-darwin-${arch}`, 'ImageFlow.app');
export const packagedMacExecutable = (root, arch = process.arch) => join(packagedMacApp(root, arch), 'Contents/MacOS/ImageFlow');
export const macArtifactPaths = (root, version, arch) => ({
  zip: join(root, 'out', `ImageFlow-${version}-mac-${arch}.zip`),
  dmg: join(root, 'out', `ImageFlow-${version}-${arch}.dmg`),
});
/** Of the native app (mac/release.mjs): names that no released Electron app finds in its feed. `update`: what the feed says of the ZIP. */
export const nativeMacArtifactPaths = (root, version) => Object.fromEntries(Object.entries(nativeAppAssets(version)).map(([kind, name]) => [kind, join(root, 'out', name)]));
