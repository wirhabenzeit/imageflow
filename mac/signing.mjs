// What signing, notarizing and releasing the app share: how a program of macOS is run, which certificate and profile an app gets, and whether what it has is right. Imports no npm package.
import assert from 'node:assert/strict';
import { execFile } from 'node:child_process';
import { access, mkdtemp, readFile, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { promisify } from 'node:util';

const execute = promisify(execFile);
export function run(command, args, { input, ...options } = {}) {
  const result = execute(command, args, { maxBuffer: 4 * 1024 * 1024, ...options });
  if (input !== undefined) result.child.stdin.end(input);
  return result;
}

export async function verifyMacVersion(app, expected, execute = run) {
  const { stdout } = await execute('plutil', ['-convert', 'json', '-o', '-', join(app, 'Contents/Info.plist')]);
  const actual = JSON.parse(stdout).CFBundleShortVersionString;
  assert.equal(actual, expected, `Packaged app version ${actual ?? '(missing)'} does not match package.json version ${expected}. Rebuild the app before notarizing it.`);
}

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

/**
 * The SHA-1 hash of the one valid identity with this name, from what `security find-identity -v` prints. `codesign --sign` does not match names with letters such as "ö"
 * (docs/signing.md), so it gets the hash. One certificate that is in two keychains is listed twice, and is one.
 */
export function identityHash(output, name) {
  const wanted = name.trim().normalize('NFC');
  const found = new Set([...output.matchAll(/^\s*\d+\)\s+([0-9A-F]{40})\s+"(.*)"\s*$/gim)].filter(([, , other]) => other.normalize('NFC') === wanted).map(([, hash]) => hash.toUpperCase()));
  if (found.size === 1) return [...found][0];
  throw new Error(found.size ? found.size + ' certificates have the name in APPLE_SIGNING_IDENTITY. Remove the old ones, or name a keychain with only one of them in APPLE_SIGNING_KEYCHAIN.'
    : 'No valid identity has the name in APPLE_SIGNING_IDENTITY. `security find-identity -v -p codesigning` lists them; see docs/signing.md if the certificate is installed but not listed.');
}

export async function findIdentity(name, keychain) {
  const { stdout } = await run('security', ['find-identity', '-v', '-p', 'codesigning', ...(keychain ? [keychain] : [])]);
  return identityHash(stdout, name);
}

const list = (value) => (Array.isArray(value) ? value : value === undefined ? [] : [value]);

const icloud = { environment: 'com.apple.developer.icloud-container-environment', container: 'com.apple.developer.icloud-container-identifiers', service: 'com.apple.developer.icloud-services', push: 'com.apple.developer.aps-environment' };
const grantWords = { [icloud.environment]: 'the iCloud environment', [icloud.container]: 'the iCloud container', [icloud.service]: 'the iCloud service', [icloud.push]: 'push notifications in the environment' };

/**
 * Why an embedded provisioning profile does not let the app use what its entitlements claim, or undefined when it does (#292). An app whose iCloud entitlements its profile does not
 * cover is killed at launch, and a Mac with the profile installed hides that, so the profile in the bundle itself is checked: there, for this App ID and team, issued for the
 * certificate the app is signed with (`certificate`, base64 DER; a renewed certificate needs a new profile), granting all that is claimed, and not expired.
 *
 * A release has a profile for every Mac (Developer ID) and uses iCloud's Production environment. With `development` it is the other way round: one that lists its Macs, and Development.
 */
export function provisioningProfileProblem(profile, entitlements, { team, bundleId, certificate, development = false, now = new Date() }) {
  if (!profile) {
    return development ? 'The app claims iCloud but has no provisioning profile.'
      : 'The app claims iCloud but has no embedded provisioning profile (Contents/embedded.provisionprofile); it would be killed at launch. Set APPLE_PROVISIONING_PROFILE to the Developer ID profile.';
  }
  const granted = profile.Entitlements ?? {}, appId = team + '.' + bundleId, isForEveryMac = profile.ProvisionsAllDevices === true;
  if (development && isForEveryMac) return 'The provisioning profile is a Developer ID profile. --development needs the Mac Development one.';
  if (!development && !isForEveryMac) return 'The provisioning profile is not a Developer ID profile: it runs only on the Macs it lists.';
  if (granted['com.apple.application-identifier'] !== appId) return 'The provisioning profile is for ' + granted['com.apple.application-identifier'] + ', not ' + appId + '.';
  if (entitlements['com.apple.application-identifier'] !== appId) return 'The app is signed as ' + entitlements['com.apple.application-identifier'] + ', not ' + appId + '.';
  if (!list(profile.TeamIdentifier).includes(team)) return 'The provisioning profile belongs to another team than the signature (' + team + ').';
  if (!list(profile.DeveloperCertificates).includes(certificate)) {
    return development ? 'The provisioning profile does not have the Apple Development certificate that the app is signed with. Add it to the profile in the Apple Developer portal and download the profile again.'
      : 'The provisioning profile was issued for another Developer ID certificate than the one the app is signed with. Make a new profile for this certificate.';
  }
  if (!(new Date(profile.ExpirationDate).getTime() > now.getTime())) return 'The provisioning profile expired on ' + profile.ExpirationDate + '.';
  if (entitlements[icloud.environment] !== (development ? 'Development' : 'Production')) {
    return development ? 'A development build uses the Development iCloud environment, never Production.' : 'A release uses the Production iCloud environment, in its entitlements and its profile.';
  }
  // A profile for users names all but the services one by one.
  const grants = (key) => { const has = list(granted[key]); return (has.includes('*') && (development || key === icloud.service)) || list(entitlements[key]).every((one) => has.includes(one)); };
  const missing = Object.values(icloud).filter((key) => !grants(key)).map((key) => { const claimed = list(entitlements[key]).join(', '); return `${grantWords[key]} ${claimed} (${key} = ${claimed})`; });
  return missing.length ? 'The provisioning profile does not grant ' + missing.join('; ') + '.' : undefined;
}

/** The profile embedded in an app, as the parts `provisioningProfileProblem` reads, or undefined when there is none. */
export async function embeddedProfile(app, execute = run) {
  const file = join(app, 'Contents/embedded.provisionprofile');
  try { await access(file); } catch { return undefined; }
  const work = await mkdtemp(join(tmpdir(), 'imageflow-profile-'));
  try {
    const decoded = join(work, 'profile.plist');
    await execute('security', ['cms', '-D', '-i', file, '-o', decoded]);
    // Read key by key: the profile holds dates and data, which a JSON conversion of the whole refuses.
    const extract = async (key, format) => (await execute('plutil', ['-extract', key, format, '-o', '-', decoded])).stdout.trim();
    // Certificates are data: `raw` gives an array's length, and each element as base64 DER.
    const certificates = Number(await extract('DeveloperCertificates', 'raw').catch(() => '0')) || 0;
    const DeveloperCertificates = [];
    for (let index = 0; index < certificates; index++) DeveloperCertificates.push((await extract('DeveloperCertificates.' + index, 'raw')).replace(/\s/g, ''));
    return { Entitlements: JSON.parse(await extract('Entitlements', 'json')), TeamIdentifier: JSON.parse(await extract('TeamIdentifier', 'json')), DeveloperCertificates,
      ExpirationDate: await extract('ExpirationDate', 'raw'), ProvisionsAllDevices: await extract('ProvisionsAllDevices', 'raw').then((value) => value === 'true', () => false),
      // Only a profile for development has them: the Macs that it is for.
      ProvisionedDevices: await extract('ProvisionedDevices', 'json').then(JSON.parse, () => undefined) };
  } finally { await rm(work, { recursive: true, force: true }); }
}

/** The certificate an app is signed with, as base64 DER. */
export async function signingCertificate(app) {
  const work = await mkdtemp(join(tmpdir(), 'imageflow-signer-'));
  try {
    await run('codesign', ['--display', '--extract-certificates=' + join(work, 'signer-'), app]);
    return (await readFile(join(work, 'signer-0'))).toString('base64');
  } finally { await rm(work, { recursive: true, force: true }); }
}

export async function verifyNotarization(path, app = false) {
  await run('xcrun', ['stapler', 'validate', path]);
  const { stdout, stderr } = await run('spctl', ['--assess', '--verbose=4', '--type',
    ...(app ? ['execute'] : ['open', '--context', 'context:primary-signature']), path]);
  assert.match(stdout + stderr, /source=Notarized Developer ID/, 'Gatekeeper must accept the notarized ' + (app ? 'app' : 'DMG') + ': ' + path);
  console.log('Notarization ticket and Gatekeeper acceptance verified: ' + path);
}
