// Signs or notarizes the release build with the credentials of a CI job, in a temporary keychain that is deleted
// afterwards. The variables are those of Electron's release (scripts/mac-credentials.mjs).
//
//   node mac/credentials.mjs sign        mac/sign.mjs, with the provisioning profile
//   node mac/credentials.mjs notarize    mac/release.mjs
import { fileURLToPath, pathToFileURL } from 'node:url';
import { runCredentialChild, withMacCredentials } from '../scripts/mac-credentials.mjs';
import { takePrivateKey } from './update-key.mjs';
import { publishedTag, validateProvisioningProfile } from '../scripts/release-secrets.mjs';

/**
 * Throws for a tag that the release workflow would publish. The updater and the macOS cut-off are there; what is missing is named here, and this goes with it
 * (docs/development/native-release.md, Before the first release).
 */
export function refusePublished(env = process.env) {
  if (!publishedTag(env.GITHUB_REF_NAME)) return;
  throw new Error(env.GITHUB_REF_NAME + ' would be published, and the native app is not ready for that: no released Electron app looks for it (the bridging release is missing), and it is not ' +
    'proven that Squirrel installs it in the place of the Electron app (mac/checks/handover.mjs with a Developer ID). Only -test.N tags, which stay drafts, are signed.');
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const scripts = { sign: 'sign.mjs', notarize: 'release.mjs' };
  const mode = process.argv[2];
  if (process.argv.length !== 3 || !Object.hasOwn(scripts, mode)) throw new Error('Usage: node mac/credentials.mjs sign|notarize');
  refusePublished();
  // `security` inherits this environment, and only mac/release.mjs needs the key.
  const key = takePrivateKey();
  const controller = new AbortController();
  const stop = () => controller.abort();
  process.on('SIGINT', stop); process.on('SIGTERM', stop);
  try {
    if (mode === 'sign') validateProvisioningProfile();
    await withMacCredentials({ mode }, (env) => {
      controller.signal.throwIfAborted();
      return runCredentialChild([fileURLToPath(new URL(scripts[mode], import.meta.url))], { env: mode === 'notarize' ? { ...env, ...key } : env, signal: controller.signal });
    });
  } finally { process.off('SIGINT', stop); process.off('SIGTERM', stop); }
}
