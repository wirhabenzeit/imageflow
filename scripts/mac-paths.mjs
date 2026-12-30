import { join } from 'node:path';
import { releaseAssets } from './release-app.mjs';

/** What mac/release.mjs writes: names that no released Electron app finds in its feed. `update`: what the feed says of the ZIP. */
export const nativeMacArtifactPaths = (root, version) => {
  const [zip, update, dmg, symbols] = releaseAssets(version, 'native').map((name) => join(root, 'out', name));
  return { zip, update, dmg, symbols };
};
