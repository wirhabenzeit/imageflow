import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { readdir, readFile } from 'node:fs/promises';
import { resolve } from 'node:path';
import { test } from 'node:test';
import { pathToFileURL } from 'node:url';

// Loaded as they are: bundled into this file, each would take itself for the script that was started.
const load = (path: string) => import(pathToFileURL(resolve(path)).href);
const { developmentDocuments, developmentOptions, entitlementsFor: entitlementsWith, expectedEntitlements, signatureKind, signatureLine, verifyDocuments, verifyIdentity, verifyUpdateKeys } = await load('mac/sign.mjs');
const { identity } = await load('mac/identity.mjs');
const { releasePublicKey, throwawayKey } = await load('mac/update-key.mjs');
const { macBuildOptions, provisioningProfileProblem } = await load('mac/signing.mjs');
const { withMacCredentials } = await load('mac/credentials.mjs');

const [team, bundleId] = ['TEAM123456', 'ch.wirhabenzeit.imageflow'], development = 'Apple Development: Zoë Möller (PERSON1234)', release = 'Developer ID Application: Zoë Möller (TEAM123456)';
const environment = 'com.apple.developer.icloud-container-environment', push = 'com.apple.developer.aps-environment', library = 'com.apple.security.cs.disable-library-validation';
const app = { entitlements: 'app', loadsChromium: true };

/** An entitlement file without plutil, which only macOS has. Throws for anything but true, strings and lists of strings. */
async function readPlist(file: string) {
  const text = (await readFile(file, 'utf8')).replace(/<!--.*?-->/gs, ''), dict = /<dict>(.*)<\/dict>/s.exec(text)![1];
  const found: Record<string, unknown> = {}, rest = dict.replace(/<key>([^<]+)<\/key>\s*(?:<(true)\/>|<string>([^<]*)<\/string>|<array>((?:\s*<string>[^<]*<\/string>)*)\s*<\/array>)/g, (_, key, yes, string, list) => {
    found[key] = yes ? true : string ?? [...list.matchAll(/<string>([^<]*)<\/string>/g)].map(([, one]) => one);
    return '';
  });
  assert.equal(rest.trim(), '', file);
  return found;
}
const entitlementsFor = (program: object, options: object) => entitlementsWith(program, options, readPlist);

test('an app signed for development gets the entitlements of a release, but for the Development database and its push service', async () => {
  const released = await entitlementsFor(app, { icloud: true }), own = await entitlementsFor(app, { icloud: true, development: true });
  assert.deepEqual([released[environment], released[push]], ['Production', 'production']);
  assert.deepEqual([own[environment], own[push]], ['Development', 'development']);
  assert.deepEqual({ ...own, [environment]: 'Production', [push]: 'production' }, released);
  // Neither a weaker runtime nor a debugger is needed: the certificate has a team.
  for (const key of [library, 'com.apple.security.get-task-allow', 'com.apple.security.cs.allow-jit']) assert.ok(!(key in own), key);
});

test('only the app claims iCloud, and only an ad-hoc signature turns off library validation', async () => {
  const helper = { entitlements: 'jit', loadsChromium: true }, service = { loadsChromium: true }, tool = {};
  for (const options of [{ icloud: true }, { icloud: true, development: true }]) {
    assert.deepEqual(await entitlementsFor(helper, options), { 'com.apple.security.cs.allow-jit': true });
    assert.deepEqual([await entitlementsFor(service, options), await entitlementsFor(tool, options)], [{}, {}]);
  }
  assert.deepEqual(Object.keys(await entitlementsFor(app, { isAdHoc: true })).sort(), [library, 'com.apple.security.personal-information.photos-library']);
  assert.deepEqual([await entitlementsFor(service, { isAdHoc: true }), await entitlementsFor(tool, { isAdHoc: true })], [{ [library]: true }, {}]);
});

test('an entitlement that is added, lost or changed in mac/entitlements stops the signing and the verification', async () => {
  const files = (await readdir(resolve('mac/entitlements'))).map((name) => name.replace(/\.plist$/, ''));
  assert.deepEqual(files.sort(), Object.keys(expectedEntitlements).sort());
  for (const name of files) assert.deepEqual(await readPlist(resolve('mac/entitlements', name + '.plist')), expectedEntitlements[name], name);
  const icloud = expectedEntitlements['app.icloud'], { [push]: _, ...lost } = icloud;
  for (const wrong of [{ ...icloud, 'com.apple.security.cs.allow-jit': true }, lost, { ...icloud, [environment]: 'Development' }, { ...icloud, 'com.apple.application-identifier': 'DX96FWY9AX.other' }]) {
    await assert.rejects(entitlementsWith(app, { icloud: true }, async () => wrong), /does not have exactly the entitlements/);
  }
  await assert.rejects(entitlementsWith({ entitlements: 'jit' }, {}, async () => ({})), /jit\.plist/);
});

test('a release is ImageFlow of its own team, and all that is in it belongs to it', async () => {
  const version = '1.2.0', info = { ...identity('release', version), NSPhotoLibraryUsageDescription: 'x' }, own = 'DX96FWY9AX';
  const part = (name: string, wanted: string, changes: object = {}, signedAs = wanted) => ({ name, wanted, signedAs, info: { CFBundleIdentifier: wanted, CFBundleShortVersionString: version, CFBundleVersion: info.CFBundleVersion, ...changes } });
  const parts = [part('the app', bundleId), part('a helper', bundleId + '.helper')], check = (changes: object = {}, as: object = {}) => verifyIdentity({ info, parts, ...changes }, { kind: 'release', team: own, ...as });
  check();
  assert.throws(() => check({}, { team }), /signed by the team DX96FWY9AX, not by TEAM123456/);
  for (const changes of [{ CFBundleIdentifier: bundleId + '.native' }, { CFBundleVersion: '1' }, { CFBundleDocumentTypes: undefined }, { UTImportedTypeDeclarations: [] }]) assert.throws(() => check({ info: { ...info, ...changes }, parts: [] }), /Not what a release/);
  for (const kind of ['release', 'development', 'adhoc']) {
    assert.throws(() => check({ parts: [part('a helper', bundleId + '.helper', { CFBundleIdentifier: 'other.helper' })] }, { kind }), /Another bundle ID/);
    assert.throws(() => check({ parts: [part('a helper', bundleId + '.helper', {}, 'other')] }, { kind }), /Signed under another ID/);
    assert.throws(() => check({ parts: [part('a helper', bundleId + '.helper', { CFBundleVersion: '9' })] }, { kind }), /Another version/);
  }
});

test('a release has the key of the updates that is committed, and no app one that is no key', () => {
  const settings = { SURequireSignedFeed: true, SUSignedFeedFailureExpirationInterval: 0, SURequireFeedBundleIdentifier: true, SUVerifyUpdateBeforeExtraction: true, SUAllowsKeyRotationBeforeExtraction: false,
    SUEnableAutomaticChecks: false, SUAllowsAutomaticUpdates: false, SUAllowsPackageUpdates: false };
  const throwaway = { ...settings, SUPublicEDKey: throwawayKey().publicKey };
  verifyUpdateKeys({ ...settings, SUPublicEDKey: releasePublicKey }, true);
  verifyUpdateKeys(throwaway, false);
  assert.throws(() => verifyUpdateKeys(throwaway, true), /another public key/);
  assert.throws(() => verifyUpdateKeys({ ...settings, SUPublicEDKey: 'c2hvcnQ=' }, false), /5 bytes/);
  assert.throws(() => verifyUpdateKeys({ ...throwaway, SURequireSignedFeed: false }, false), /settings of Sparkle/);
});

test('each mode takes only its own kind of certificate, and development needs the profile', () => {
  const env = { APPLE_SIGNING_IDENTITY: development, APPLE_PROVISIONING_PROFILE: '/p.provisionprofile' };
  assert.deepEqual(developmentOptions(env), { identity: development, keychain: undefined, provisioningProfile: '/p.provisionprofile', development: true });
  assert.throws(() => developmentOptions({ ...env, APPLE_SIGNING_IDENTITY: release }), /Apple Development certificate/);
  assert.throws(() => developmentOptions({}), /Apple Development certificate/);
  assert.throws(() => developmentOptions({ ...env, APPLE_PROVISIONING_PROFILE: ' ' }), /APPLE_PROVISIONING_PROFILE/);
  assert.throws(() => macBuildOptions({ env }), /Developer ID Application/);
});

// As `codesign --display --verbose=4` prints it.
const signed = (...authorities: string[]) => ['Identifier=' + bundleId, 'Signature size=9000', ...authorities.map((one) => 'Authority=' + one), 'TeamIdentifier=' + team, ''].join('\n');
const byDevelopment = signed(development, 'Apple Worldwide Developer Relations Certification Authority', 'Apple Root CA'), byRelease = signed(release, 'Developer ID Certification Authority', 'Apple Root CA');

test('an app signed for development is refused wherever none is asked for', () => {
  assert.equal(signatureKind(byDevelopment, true), 'development');
  assert.throws(() => signatureKind(byDevelopment), /not for distribution/);
  assert.equal(signatureKind(byRelease), 'release');
  assert.throws(() => signatureKind(byRelease, true), /not with an Apple Development/);
  assert.equal(signatureKind('Signature=adhoc\nTeamIdentifier=not set\n'), 'adhoc');
  assert.throws(() => signatureKind('Signature=adhoc\n', true), /ad hoc/);
  assert.throws(() => signatureKind(signed('Apple Distribution: Zoë Möller (TEAM123456)')), /not signed with a Developer ID/);
  // The name of a certificate decides, not that of one further up.
  assert.throws(() => signatureKind(signed('Somebody', release)), /not signed with a Developer ID/);
});

test('nothing that notarizes, packages or publishes asks for an app signed for development', async () => {
  // Both ways through mac/release.mjs end in `verifyApp`, which then refuses it.
  const script = await readFile(resolve('mac/release.mjs'), 'utf8');
  assert.equal(script.match(/verifyApp\(/g)?.length, 2);
  assert.doesNotMatch(script + await readFile(resolve('mac/credentials.mjs'), 'utf8'), /--development|development: /);
  await assert.rejects(withMacCredentials({ mode: 'sign', temporary: '/none', env: { APPLE_SIGNING_IDENTITY: development } }, () => assert.fail('it was started')), /Developer ID Application/);
});

test('books open from the Finder in a release, never in a development build', () => {
  const declarations = [{ UTTypeIdentifier: bundleId + '.book' }], built = { CFBundleDocumentTypes: [{ LSHandlerRank: 'Owner' }], UTExportedTypeDeclarations: declarations, UTImportedTypeDeclarations: undefined };
  const own = { ...built, ...developmentDocuments(built) };
  assert.deepEqual(own, { CFBundleDocumentTypes: undefined, UTExportedTypeDeclarations: undefined, UTImportedTypeDeclarations: declarations });
  assert.deepEqual({ ...own, ...developmentDocuments(own) }, own, 'also when it is signed again');
  verifyDocuments(own, true);
  verifyDocuments(built);
  assert.throws(() => verifyDocuments(built, true), /must not/);
  assert.throws(() => verifyDocuments(own), /build it anew/);
});

test('the report says what a development build is', () => {
  const line = signatureLine({ kind: 'development', team, profile: true });
  assert.ok(line.includes('Apple Development') && line.includes('iCloud in the Development environment, not for distribution'), line);
  assert.equal(signatureLine({ kind: 'release', team, profile: true }), 'Developer ID of team TEAM123456, with a provisioning profile');
  assert.match(signatureLine({ kind: 'adhoc' }), /ad hoc.*without iCloud/);
});

test('a development build needs a Mac Development profile that grants what it claims', () => {
  const certificate = 'dGhlIGNlcnRpZmljYXRl', id = team + '.' + bundleId, container = 'iCloud.' + bundleId;
  const entitlements = { 'com.apple.application-identifier': id, 'com.apple.developer.icloud-container-identifiers': [container], 'com.apple.developer.icloud-services': ['CloudKit'], [environment]: 'Development', [push]: 'development' };
  const granted = { 'com.apple.application-identifier': id, 'com.apple.developer.icloud-container-identifiers': [container], 'com.apple.developer.icloud-services': '*', [environment]: ['Production', 'Development'], [push]: 'development' };
  const profile = { TeamIdentifier: [team], ProvisionsAllDevices: false, ExpirationDate: '2027-11-18T05:46:53Z', DeveloperCertificates: [certificate], Entitlements: granted };
  const check = (changes: object = {}, claims: object = {}, signer = certificate) =>
    provisioningProfileProblem({ ...profile, ...changes }, { ...entitlements, ...claims }, { development: true, team, bundleId, certificate: signer, now: new Date('2027-01-01T00:00:00Z') });
  assert.equal(check(), undefined);
  assert.match(provisioningProfileProblem(undefined, entitlements, { development: true, team, bundleId, certificate }), /no provisioning profile/);
  assert.match(check({ ProvisionsAllDevices: true }), /Developer ID profile/);
  assert.match(check({ Entitlements: { ...granted, 'com.apple.application-identifier': id + '.native' } }), /profile is for/);
  assert.match(check({}, { 'com.apple.application-identifier': id + '.native' }), /signed as/);
  assert.match(check({ TeamIdentifier: ['OTHER'] }), /another team/);
  assert.match(check({}, {}, 'b3RoZXI='), /does not have the Apple Development certificate/);
  assert.match(check({ ExpirationDate: '2026-12-31T00:00:00Z' }), /expired/);
  assert.match(check({}, { [environment]: 'Production' }), /never Production/);
  assert.match(check({ Entitlements: { ...granted, [environment]: 'Production' } }), /does not grant .*Development/);
  assert.match(check({ Entitlements: { ...granted, [push]: 'production' } }), /aps-environment = development/);
  assert.match(check({}, { 'com.apple.developer.icloud-container-identifiers': ['iCloud.other'] }), /iCloud\.other/);
});

test('the check with the real iCloud runs only by its own command, and only with an Apple Development certificate and a profile', { skip: process.platform !== 'darwin' }, async () => {
  const check = (env: object) => spawnSync(process.execPath, ['mac/checks/icloud.mjs'], { encoding: 'utf8', env: { ...process.env, APPLE_PROVISIONING_PROFILE: '', ...env } });
  const without = check({ APPLE_SIGNING_IDENTITY: development });
  assert.equal(without.status, 0);
  assert.match(without.stdout, /^Skipped, nothing was done: APPLE_PROVISIONING_PROFILE/);
  assert.match(check({ APPLE_SIGNING_IDENTITY: development, APPLE_PROVISIONING_PROFILE: '/nowhere/a.provisionprofile' }).stdout, /^Skipped, nothing was done: there is no provisioning profile/);
  const released = check({ APPLE_SIGNING_IDENTITY: release, APPLE_PROVISIONING_PROFILE: '/nowhere/a.provisionprofile' });
  assert.equal(released.status, 2);
  assert.match(released.stderr, /must name an Apple Development certificate/);
  assert.doesNotMatch(await readFile('mac/checks/run.mjs', 'utf8'), /icloud/i);
});
