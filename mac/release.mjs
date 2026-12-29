// Makes the disk image and the ZIP of the signed release app (mac/build.sh --release, then mac/sign.mjs), with the names by which the feed of the native app
// (src/update-feed.ts) finds them. mac/sign-update.mjs then signs the ZIP for updates.
//   node mac/release.mjs              notarizes the app and the image, and writes both files into out/. Needs the variables of the Electron release: APPLE_SIGNING_IDENTITY, and
//                                     APPLE_NOTARY_PROFILE or APPLE_API_KEY, APPLE_API_KEY_ID and APPLE_API_ISSUER (docs/signing.md)
//   node mac/release.mjs --rehearsal  neither notarizes nor sends anything: all of the app as it is, into .build/mac-release/rehearsal/
// It uses Node and the tools of macOS and Xcode, and no npm package: the job that has the credentials installs none (tests/sign-update.test.ts).
// With SPARKLE_ED_PRIVATE_KEY (mac/update-key.mjs) both also start mac/sign-update.mjs at the end, as on the owner's Mac. The release job does that in a step of its own.
import { execFileSync } from 'node:child_process';
import { access, cp, mkdir, mkdtemp, readFile, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { basename, dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { parseArgs } from 'node:util';
import { macBuildOptions } from '../scripts/mac-build-options.mjs';
import { run, verifyMacVersion } from '../scripts/verify-mac-signing.mjs';
import { createMacDmg } from '../scripts/mac-dmg.mjs';
import { nativeMacArtifactPaths } from '../scripts/mac-paths.mjs';
import { createMacZip, notarizeMacRelease } from '../scripts/mac-release-artifacts.mjs';
import { notarize } from './notarize.mjs';
import { printReport, releaseApp, verifyApp } from './sign.mjs';
import { publicKeyOf, takePrivateKey, updatePrivateKey } from './update-key.mjs';

if (process.platform !== 'darwin') throw new Error('Run Mac releases on a Mac.');
// Before anything is started, which would inherit it.
const key = takePrivateKey();
const root = fileURLToPath(new URL('../', import.meta.url));
const { version } = JSON.parse(await readFile(join(root, 'package.json'), 'utf8'));
const { values } = parseArgs({ options: { rehearsal: { type: 'boolean', default: false } } });
/**
 * The debug information of this build (mac/build.sh), beside the ZIP it belongs to: without it a crash report of this release has no files and lines. That of the app, and that of
 * the program of Chromium's helpers, for a renderer, the GPU or the network process, and that of the extension for the Finder.
 */
async function keepSymbols(to) {
  const others = [['ImageFlow Helper.dSYM', 'the helpers'], ['ImageFlowThumbnail.appex.dSYM', 'the thumbnail extension']], work = await mkdtemp(join(tmpdir(), 'imageflow-symbols-'));
  try {
    // Of a folder, as ditto takes only one: all lie side by side in the archive.
    await cp(releaseApp + '.dSYM', join(work, basename(releaseApp) + '.dSYM'), { recursive: true });
    for (const [name, whose] of others) {
      const symbols = join(dirname(releaseApp), name);
      if (await access(symbols).then(() => true, () => false)) await cp(symbols, join(work, name), { recursive: true });
      else console.warn('No ' + symbols + ': crash reports of ' + whose + ' of this release will have no files and lines.');
    }
    await run('ditto', ['-c', '-k', work, to]);
  } finally { await rm(work, { recursive: true, force: true }); }
}
/** Only this process gets the key. */
function signForUpdates(folder) {
  if (key.SPARKLE_ED_PRIVATE_KEY) execFileSync(process.execPath, [fileURLToPath(new URL('./sign-update.mjs', import.meta.url)), folder], { stdio: 'inherit', env: { ...process.env, ...key } });
  else console.log('No SPARKLE_ED_PRIVATE_KEY: the ZIP is not signed for updates. With the key, run: node mac/sign-update.mjs "' + folder + '"');
}
if (values.rehearsal) {
  await verifyMacVersion(releaseApp, version);
  await verifyApp(releaseApp);
  const place = join(root, '.build/mac-release/rehearsal'), { zip, dmg, symbols } = nativeMacArtifactPaths(place, version);
  await rm(place, { recursive: true, force: true });
  await mkdir(join(place, 'out'), { recursive: true });
  const work = await mkdtemp(join(place, 'dmg-'));
  try { await Promise.all([createMacZip(releaseApp, zip), createMacDmg(releaseApp, dmg, work)]); } finally { await rm(work, { recursive: true, force: true }); }
  await keepSymbols(symbols);
  signForUpdates(join(place, 'out'));
  console.log('Not notarized, for trying only:\n' + zip + '\n' + dmg);
} else {
  const options = macBuildOptions({ release: true, arch: 'arm64' });
  // Before anything is sent to Apple: with another key the release is of no use.
  const publicKey = (await run('plutil', ['-extract', 'SUPublicEDKey', 'raw', join(releaseApp, 'Contents/Info.plist')])).stdout.trim();
  if (key.SPARKLE_ED_PRIVATE_KEY && publicKeyOf(updatePrivateKey(key)) !== publicKey) throw new Error('SPARKLE_ED_PRIVATE_KEY does not belong to the public key in the app.');
  const paths = nativeMacArtifactPaths(root, version);
  await notarizeMacRelease({ root, version, app: releaseApp, notarize, ...options, paths, verify: async (app, identity) => printReport(app, await verifyApp(app, { identity })) });
  await keepSymbols(paths.symbols);
  signForUpdates(join(root, 'out'));
}
