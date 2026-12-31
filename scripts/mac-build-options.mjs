import { resolve } from 'node:path';

/** What the variables of docs/signing.md say, for mac/sign.mjs and mac/release.mjs. The app is for Apple silicon alone (mac/Config/Base.xcconfig). */
export function macBuildOptions({ env = process.env, release = false } = {}) {
  const value = (name) => env[name]?.trim() || undefined;
  const identity = value('APPLE_SIGNING_IDENTITY');
  if (identity && !identity.startsWith('Developer ID Application:')) {
    throw new Error('APPLE_SIGNING_IDENTITY must name a Developer ID Application certificate.');
  }
  const profile = value('APPLE_NOTARY_PROFILE');
  let notarization;
  if (release) {
    const required = profile ? ['APPLE_SIGNING_IDENTITY']
      : ['APPLE_SIGNING_IDENTITY', 'APPLE_API_KEY', 'APPLE_API_KEY_ID', 'APPLE_API_ISSUER'];
    const missing = required
      .filter((name) => !value(name));
    if (missing.length) throw new Error('Release builds require: ' + missing.join(', ') + '.');
    notarization = profile ? { keychainProfile: profile } : {
      appleApiKey: resolve(value('APPLE_API_KEY')), appleApiKeyId: value('APPLE_API_KEY_ID'),
      appleApiIssuer: value('APPLE_API_ISSUER'),
    };
  }
  // The Developer ID provisioning profile that lets the app use iCloud (#292); optional, and only with an identity.
  const provisioningProfile = value('APPLE_PROVISIONING_PROFILE');
  if (provisioningProfile && !identity) throw new Error('APPLE_PROVISIONING_PROFILE needs APPLE_SIGNING_IDENTITY: an ad-hoc build cannot use iCloud.');
  return { identity, keychain: value('APPLE_SIGNING_KEYCHAIN'), ...(provisioningProfile ? { provisioningProfile: resolve(provisioningProfile) } : {}), notarization };
}
