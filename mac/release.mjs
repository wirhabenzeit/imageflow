// Makes the disk image and the ZIP of the signed release app (mac/build.sh --release, then mac/sign.mjs), with the layout and the names of the Electron releases, by which the
// update feed (src/update-feed.ts) and the website find them.
//   node mac/release.mjs              notarizes the app and the image, and writes both into out/. Needs the variables of the Electron release: APPLE_SIGNING_IDENTITY, and
//                                     APPLE_NOTARY_PROFILE or APPLE_API_KEY, APPLE_API_KEY_ID and APPLE_API_ISSUER (docs/signing.md)
//   node mac/release.mjs --rehearsal  neither signs nor notarizes nor sends anything: both of the app as it is, into .build/mac-release/rehearsal/
import { mkdir, mkdtemp, readFile, rm } from 'node:fs/promises';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { parseArgs } from 'node:util';
import { macBuildOptions } from '../scripts/mac-build-options.mjs';
import { createMacDmg } from '../scripts/mac-dmg.mjs';
import { macArtifactPaths } from '../scripts/mac-paths.mjs';
import { createMacZip, notarizeMacRelease } from '../scripts/mac-release-artifacts.mjs';
import { verifyMacVersion } from '../scripts/verify-mac-signing.mjs';
import { printReport, releaseApp, verifyApp } from './sign.mjs';

if (process.platform !== 'darwin') throw new Error('Run Mac releases on a Mac.');
const root = fileURLToPath(new URL('../', import.meta.url));
const { version } = JSON.parse(await readFile(join(root, 'package.json'), 'utf8'));
const { values } = parseArgs({ options: { rehearsal: { type: 'boolean', default: false } } });
if (values.rehearsal) {
  await verifyMacVersion(releaseApp, version);
  await verifyApp(releaseApp);
  const place = join(root, '.build/mac-release/rehearsal'), { zip, dmg } = macArtifactPaths(place, version, 'arm64');
  await rm(place, { recursive: true, force: true });
  await mkdir(join(place, 'out'), { recursive: true });
  const work = await mkdtemp(join(place, 'dmg-'));
  try { await Promise.all([createMacZip(releaseApp, zip), createMacDmg(releaseApp, dmg, work)]); } finally { await rm(work, { recursive: true, force: true }); }
  console.log('Not notarized, for trying only:\n' + zip + '\n' + dmg);
} else {
  const options = macBuildOptions({ release: true, arch: 'arm64' });
  await notarizeMacRelease({ root, version, app: releaseApp, ...options, verify: async (app, identity) => printReport(app, await verifyApp(app, { identity })) });
}
