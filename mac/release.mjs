// Makes the disk image and the ZIP of the signed release app (mac/build.sh --release, then mac/sign.mjs), with the names by which the feed of the native app
// (src/update-feed.ts) finds them, and a file that has the update signature of the ZIP.
//   node mac/release.mjs              notarizes the app and the image, and writes all into out/. Needs the variables of the Electron release: APPLE_SIGNING_IDENTITY, and
//                                     APPLE_NOTARY_PROFILE or APPLE_API_KEY, APPLE_API_KEY_ID and APPLE_API_ISSUER (docs/signing.md); and SPARKLE_ED_PRIVATE_KEY (mac/update-key.mjs)
//   node mac/release.mjs --rehearsal  neither notarizes nor sends anything: all of the app as it is, into .build/mac-release/rehearsal/. Without SPARKLE_ED_PRIVATE_KEY,
//                                     the update has no signature and the file is not written
import { createHash } from 'node:crypto';
import { mkdir, mkdtemp, readFile, rm, writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { parseArgs } from 'node:util';
import { macBuildOptions } from '../scripts/mac-build-options.mjs';
import { createMacDmg } from '../scripts/mac-dmg.mjs';
import { nativeMacArtifactPaths } from '../scripts/mac-paths.mjs';
import { createMacZip, notarizeMacRelease } from '../scripts/mac-release-artifacts.mjs';
import { run, verifyMacVersion } from '../scripts/verify-mac-signing.mjs';
import { printReport, releaseApp, verifyApp } from './sign.mjs';
import { publicKeyOf, signUpdate, takePrivateKey, updatePrivateKey } from './update-key.mjs';

if (process.platform !== 'darwin') throw new Error('Run Mac releases on a Mac.');
// Before anything is started: codesign, ditto and Apple's tools have no use for it.
const key = takePrivateKey();
const root = fileURLToPath(new URL('../', import.meta.url));
const { version } = JSON.parse(await readFile(join(root, 'package.json'), 'utf8'));
const { values } = parseArgs({ options: { rehearsal: { type: 'boolean', default: false } } });
const about = async () => JSON.parse((await run('plutil', ['-convert', 'json', '-o', '-', join(releaseApp, 'Contents/Info.plist')])).stdout);
/** What the feed says of the ZIP besides what GitHub does (`NativeUpdateAsset`), all of it read from the app and the archive. */
async function writeUpdate({ zip, update }) {
  const info = await about(), bytes = await readFile(zip);
  await writeFile(update, JSON.stringify({ version: info.CFBundleShortVersionString, build: info.CFBundleVersion, minimumSystemVersion: info.LSMinimumSystemVersion, size: bytes.length,
    sha256: createHash('sha256').update(bytes).digest('hex'), edSignature: signUpdate(bytes, info.SUPublicEDKey, key) }, null, 2) + '\n');
  console.log('Signed for updates: ' + update);
}
if (values.rehearsal) {
  await verifyMacVersion(releaseApp, version);
  await verifyApp(releaseApp);
  const place = join(root, '.build/mac-release/rehearsal'), paths = nativeMacArtifactPaths(place, version), { zip, dmg } = paths;
  await rm(place, { recursive: true, force: true });
  await mkdir(join(place, 'out'), { recursive: true });
  const work = await mkdtemp(join(place, 'dmg-'));
  try { await Promise.all([createMacZip(releaseApp, zip), createMacDmg(releaseApp, dmg, work)]); } finally { await rm(work, { recursive: true, force: true }); }
  if (key.SPARKLE_ED_PRIVATE_KEY) await writeUpdate(paths); else console.log('No SPARKLE_ED_PRIVATE_KEY: the ZIP is not signed for updates.');
  console.log('Not notarized, for trying only:\n' + zip + '\n' + dmg);
} else {
  const options = macBuildOptions({ release: true, arch: 'arm64' });
  // Before anything is sent to Apple: without this key the release is of no use.
  if (publicKeyOf(updatePrivateKey(key)) !== (await about()).SUPublicEDKey) throw new Error('SPARKLE_ED_PRIVATE_KEY does not belong to the public key in the app.');
  const paths = nativeMacArtifactPaths(root, version);
  await notarizeMacRelease({ root, version, app: releaseApp, ...options, paths, verify: async (app, identity) => printReport(app, await verifyApp(app, { identity })) });
  await writeUpdate(paths);
}
