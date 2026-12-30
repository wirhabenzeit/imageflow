// Imports no npm package, and nothing that does: the native app is signed and notarized where none is installed (mac/release.mjs).
import { X509Certificate } from 'node:crypto';
import { constants } from 'node:fs';
import { access, mkdir, mkdtemp, readFile, rename, rm } from 'node:fs/promises';
import { join } from 'node:path';
import { createMacDmg } from './mac-dmg.mjs';
import { macArtifactPaths } from './mac-paths.mjs';
import { run, verifyMacSigning, verifyMacVersion, verifyNotarization } from './verify-mac-signing.mjs';

export async function prepareMacRelease({ root, version, arch, notarization, paths = macArtifactPaths(root, version, arch) }) {
  // Clear stale release names before a rebuild or notarization attempt can fail.
  await Promise.all(Object.values(paths).map((path) => rm(path, { force: true })));
  if (!notarization.keychainProfile) await access(notarization.appleApiKey, constants.R_OK);
  await Promise.all([mkdir(join(root, 'out'), { recursive: true }), mkdir(join(root, '.build'), { recursive: true })]);
  return { ...paths, work: await mkdtemp(join(root, '.build/dmg-')) };
}

/** `notarize`: that of @electron/notarize for the Electron app, and mac/notarize.mjs for the native one, which has other `verify` and `paths` too (mac/release.mjs). */
export async function notarizeMacRelease({ verify = verifyMacSigning, ...options }, build) {
  const { identity, version, notarize, notarization } = options;
  const prepared = await prepareMacRelease(options);
  try {
    const app = build ? await build() : options.app;
    await verifyMacVersion(app, version);
    await verify(app, identity);
    console.log('Submitting the signed app for notarization…');
    await notarize({ appPath: app, ...notarization });
    await verifyNotarization(app, true);
    return await macReleaseArtifacts({ ...options, app }, prepared);
  } finally {
    await rm(prepared.work, { recursive: true, force: true });
  }
}

/** The archive that updates are installed from: ImageFlow.app is the one thing in it, where Squirrel.Mac (the bridge) and Sparkle (the native app, `ArchiveCheck`) look for it. */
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
