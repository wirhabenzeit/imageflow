// Signs or notarizes the release build with the credentials of a CI job, in a temporary keychain that is deleted
// afterwards. The variables are those of Electron's release (scripts/mac-credentials.mjs).
//
//   node mac/credentials.mjs sign        mac/sign.mjs, with the provisioning profile
//   node mac/credentials.mjs notarize    mac/release.mjs
import { fileURLToPath } from 'node:url';
import { runCredentialChild, withMacCredentials } from '../scripts/mac-credentials.mjs';
import { validateProvisioningProfile } from '../scripts/release-secrets.mjs';

const scripts = { sign: 'sign.mjs', notarize: 'release.mjs' };
const mode = process.argv[2];
if (process.argv.length !== 3 || !Object.hasOwn(scripts, mode)) throw new Error('Usage: node mac/credentials.mjs sign|notarize');
const controller = new AbortController();
const stop = () => controller.abort();
process.on('SIGINT', stop); process.on('SIGTERM', stop);
try {
  if (mode === 'sign') validateProvisioningProfile();
  await withMacCredentials({ mode }, (env) => {
    controller.signal.throwIfAborted();
    return runCredentialChild([fileURLToPath(new URL(scripts[mode], import.meta.url))], { env, signal: controller.signal });
  });
} finally { process.off('SIGINT', stop); process.off('SIGTERM', stop); }
