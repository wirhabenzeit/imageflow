import { createPrivateKey } from 'node:crypto';
import { pathToFileURL } from 'node:url';

export function decodeSecret(env, name) {
  const encoded = env[name]?.replace(/\s/g, '');
  if (!encoded) throw new Error(name + ' is required and must not be empty.');
  const bytes = Buffer.from(encoded, 'base64');
  if (!bytes.length || bytes.toString('base64') !== encoded) throw new Error(name + ' must contain valid base64 data.');
  return bytes;
}
export function validateReleaseSecrets(env = process.env) {
  for (const name of ['APPLE_SIGNING_IDENTITY', 'APPLE_CERTIFICATE_PASSWORD', 'APPLE_API_KEY_ID', 'APPLE_API_ISSUER']) {
    if (!env[name]?.trim()) throw new Error(name + ' is required and must not be empty.');
  }
  if (!env.APPLE_SIGNING_IDENTITY.trim().startsWith('Developer ID Application:')) throw new Error('APPLE_SIGNING_IDENTITY must name a Developer ID Application certificate.');
  decodeSecret(env, 'APPLE_CERTIFICATE_P12_BASE64');
  const bytes = decodeSecret(env, 'APPLE_API_KEY_BASE64');
  try {
    const key = createPrivateKey(bytes);
    if (key.asymmetricKeyType !== 'ec' || key.asymmetricKeyDetails?.namedCurve !== 'prime256v1') throw new Error('Unsupported key');
  } catch {
    throw new Error('APPLE_API_KEY_BASE64 must decode to a valid P-256 private key.');
  }
}
/** The tags the release workflow publishes: final versions and betas. Rehearsals (`-test.N`) and other prereleases stay drafts (release-publish.mjs). */
export const betaVersion = (version) => /^\d+\.\d+\.\d+-beta\.\d+$/.test(version ?? '');
export const publishedTag = (tag) => /^v\d+\.\d+\.\d+$/.test(tag ?? '') || (!!tag?.startsWith('v') && betaVersion(tag.slice(1)));
/**
 * A release people install needs the Developer ID provisioning profile: without it the app is signed without iCloud
 * (docs/signing.md), which nothing else would notice. Required when the workflow runs for a tag it will publish;
 * a rehearsal tag, an upgrade-test fixture or a local build may go without. Returns whether it was required.
 */
export function validateProvisioningProfile(env = process.env) {
  if (env.GITHUB_REF_TYPE !== 'tag' || !publishedTag(env.GITHUB_REF_NAME)) return false;
  try { decodeSecret(env, 'APPLE_PROVISIONING_PROFILE_BASE64'); }
  catch (error) { throw new Error(error.message + ' ' + env.GITHUB_REF_NAME + ' will be published, and a release signed without the provisioning profile has no iCloud.'); }
  return true;
}
if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  validateReleaseSecrets();
  // The profile is checked here once the workflow step passes it (an unset secret arrives as an empty value), so its
  // absence stops the release before the build; `mac-credentials.mjs sign` requires it in any case.
  const profile = 'APPLE_PROVISIONING_PROFILE_BASE64' in process.env && validateProvisioningProfile();
  console.log('Required release secrets are present and the API private key is valid.' + (profile ? ' The provisioning profile is present.' : ''));
}
