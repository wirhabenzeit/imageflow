import assert from 'node:assert/strict';
import { execFile } from 'node:child_process';
import { access, mkdtemp, readFile, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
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

const list = (value) => (Array.isArray(value) ? value : value === undefined ? [] : [value]);

/**
 * Why an embedded provisioning profile does not let the app use what its entitlements claim, or undefined when it does
 * (#292). A Developer ID app whose iCloud entitlements its profile does not cover is killed at launch, and a Mac with
 * the profile installed hides that, so releases check the profile in the bundle itself: there, for this App ID and
 * team, issued for the certificate the app is signed with (`certificate`, base64 DER; a renewed certificate needs a
 * new profile), for every Mac (Developer ID), Production, covering the containers, and not expired.
 */
export function provisioningProfileProblem(profile, entitlements, { team, bundleId, certificate, now = new Date() }) {
  if (!profile) return 'The app claims iCloud but has no embedded provisioning profile (Contents/embedded.provisionprofile); it would be killed at launch. Set APPLE_PROVISIONING_PROFILE to the Developer ID profile.';
  const granted = profile.Entitlements ?? {};
  const appId = team + '.' + bundleId;
  if (granted['com.apple.application-identifier'] !== appId) return 'The provisioning profile is for ' + granted['com.apple.application-identifier'] + ', not ' + appId + '.';
  if (entitlements['com.apple.application-identifier'] !== appId) return 'The app is signed as ' + entitlements['com.apple.application-identifier'] + ', not ' + appId + '.';
  if (!list(profile.TeamIdentifier).includes(team)) return 'The provisioning profile belongs to another team than the signature (' + team + ').';
  if (certificate !== undefined && !list(profile.DeveloperCertificates).includes(certificate)) {
    return 'The provisioning profile was issued for another Developer ID certificate than the one the app is signed with. Make a new profile for this certificate.';
  }
  if (profile.ProvisionsAllDevices !== true) return 'The provisioning profile is not a Developer ID profile: it runs only on the Macs it lists.';
  if (!(new Date(profile.ExpirationDate).getTime() > now.getTime())) return 'The provisioning profile expired on ' + profile.ExpirationDate + '.';
  if (entitlements['com.apple.developer.icloud-container-environment'] !== 'Production' || !list(granted['com.apple.developer.icloud-container-environment']).includes('Production')) {
    return 'A release uses the Production iCloud environment, in its entitlements and its profile.';
  }
  const containers = list(granted['com.apple.developer.icloud-container-identifiers']);
  const missing = list(entitlements['com.apple.developer.icloud-container-identifiers']).filter((container) => !containers.includes(container));
  if (missing.length) return 'The provisioning profile does not cover the iCloud container ' + missing.join(', ') + '.';
  const services = list(granted['com.apple.developer.icloud-services']);
  if (!services.includes('*') && !list(entitlements['com.apple.developer.icloud-services']).every((service) => services.includes(service))) return 'The provisioning profile does not grant CloudKit.';
  if (entitlements['com.apple.developer.aps-environment'] && granted['com.apple.developer.aps-environment'] !== entitlements['com.apple.developer.aps-environment']) return 'The provisioning profile does not grant push notifications in the ' + entitlements['com.apple.developer.aps-environment'] + ' environment.';
  return undefined;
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
