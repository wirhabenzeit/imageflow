// Imports no npm package, and nothing that does: the native app is signed and notarized where none is installed (mac/release.mjs).
import { X509Certificate } from 'node:crypto';
import { constants } from 'node:fs';
import { access, mkdir, mkdtemp, readFile, rename, rm } from 'node:fs/promises';
import { join } from 'node:path';
import { releaseAssets } from '../scripts/release-app.mjs';
import { createMacDmg } from './dmg.mjs';
import { run, verifyMacVersion, verifyNotarization } from './signing.mjs';

/** What mac/release.mjs writes: names that no released Electron app finds in its feed. `update`: what the feed says of the ZIP. */
export const nativeMacArtifactPaths = (root, version) => {
  const [zip, update, dmg, symbols] = releaseAssets(version, 'native').map((name) => join(root, 'out', name));
  return { zip, update, dmg, symbols };
};

export async function prepareMacRelease({ root, notarization, paths }) {
  // Clear stale release names before an attempt to notarize can fail.
  await Promise.all(Object.values(paths).map((path) => rm(path, { force: true })));
  if (!notarization.keychainProfile) await access(notarization.appleApiKey, constants.R_OK);
  await Promise.all([mkdir(join(root, 'out'), { recursive: true }), mkdir(join(root, '.build'), { recursive: true })]);
  return { ...paths, work: await mkdtemp(join(root, '.build/dmg-')) };
}

/** `app` is signed already. `notarize`, `verify` and `paths` are those of mac/release.mjs. */
export async function notarizeMacRelease({ verify, ...options }) {
  const { app, identity, version, notarize, notarization } = options;
  const prepared = await prepareMacRelease(options);
  try {
    await verifyMacVersion(app, version);
    await verify(app, identity);
    console.log('Submitting the signed app for notarization…');
    await notarize({ appPath: app, ...notarization });
    await verifyNotarization(app, true);
    return await macReleaseArtifacts(options, prepared);
  } finally {
    await rm(prepared.work, { recursive: true, force: true });
  }
}

/**
 * The archive that updates are installed from: ImageFlow.app is the one thing in it, where Sparkle (the native app, `ArchiveCheck`) looks for it, and Squirrel.Mac in the bridge (Electron
 * 1.1), which installs the pinned release (scripts/handover-pin.mjs). Any release that still imports the data of 1.1 can become the pinned one, so what Squirrel needs holds for each of
 * them, up to 1.3.0 (docs/development/native-release.md, What the bridge asks of a release).
 */
export async function createMacZip(app, archive) {
  await run('ditto', ['-c', '-k', '--sequesterRsrc', '--keepParent', app, archive]);
  return archive;
}

async function macReleaseArtifacts({ app, keychain, notarize, notarization }, { zip, dmg, work }) {
  const image = await createMacDmg(app, join(work, 'ImageFlow.dmg'), work);
  // Use the verified app's leaf certificate so codesign never reinterprets a non-ASCII identity name.
  const prefix = join(work, 'signer-');
  await run('codesign', ['--display', '--extract-certificates=' + prefix, app]);
  const signer = new X509Certificate(await readFile(prefix + '0')).fingerprint.replaceAll(':', '');
  await run('codesign', ['--force', '--sign', signer, '--timestamp', ...(keychain ? ['--keychain', keychain] : []), image]);
  await run('codesign', ['--verify', '--strict', image]);
  console.log('Submitting the signed DMG for notarization…');
  await notarize({ appPath: image, ...notarization });
  await verifyNotarization(image);
  const archive = join(work, 'ImageFlow.zip');
  await createMacZip(app, archive);
  await rename(archive, zip);
  await rename(image, dmg);
  console.log('Release ZIP: ' + zip + '\nRelease DMG: ' + dmg);
  return { zip, dmg };
}
