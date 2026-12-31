// Signs a bundle of mac/build.sh --release from the inside out, with the hardened runtime and for each program only the entitlements it needs, verifies it and prints a report.
//   node mac/sign.mjs [APP]             signs and verifies; APP is .build/mac-release/ImageFlow.app if not given
//   node mac/sign.mjs --verify [APP]    only verifies
//   node mac/sign.mjs --development [--verify] [APP]
//                                       with an Apple Development certificate and iCloud's Development environment, for trying sync on the Macs that the provisioning
//                                       profile lists (docs/development/icloud-sync-test.md). Never for users: mac/release.mjs refuses such an app. APP may be the
//                                       development build (.build/mac/ImageFlow.app), which has an ID and a profile of its own and keeps its documents
// The identity is that of APPLE_SIGNING_IDENTITY, with APPLE_SIGNING_KEYCHAIN and APPLE_PROVISIONING_PROFILE (scripts/mac-build-options.mjs).
// It has to be a Developer ID, or with --development an Apple Development one, which then needs the profile too: neither is taken for the other.
// Without it the signature is ad hoc: for trying the hardened runtime on this Mac, never for users. No identity is looked for.
import assert from 'node:assert/strict';
import { constants } from 'node:fs';
import { access, copyFile, lstat, mkdtemp, open, readdir, readFile, readlink, realpath, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { basename, dirname, isAbsolute, join, relative, resolve, sep } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { parseArgs } from 'node:util';
import { macBuildOptions } from '../scripts/mac-build-options.mjs';
import { embeddedProfile, provisioningProfileProblem, run, signingCertificate, verifyMacVersion } from '../scripts/verify-mac-signing.mjs';
import { bundleId } from '../scripts/mac-identity.mjs';
import { findIdentity } from '../scripts/mac-signing-identity.mjs';
import { developmentId, helperId, helperSuffixes, identity as identityOf, setKeys, thumbnailExtension, thumbnailExtensionId } from './identity.mjs';
import { updatePublicKey } from './update-key.mjs';

const root = fileURLToPath(new URL('../', import.meta.url));
export const releaseApp = join(root, '.build/mac-release/ImageFlow.app');
const framework = 'Contents/Frameworks/Chromium Embedded Framework.framework';
const plist = (name) => join(root, 'mac/entitlements', name + '.plist');
const libraryValidation = 'com.apple.security.cs.disable-library-validation';

/** The team of the App ID: that of every released ImageFlow. Squirrel and Sparkle take no update of another one, and iCloud's container is this team's. */
export const releaseTeam = 'DX96FWY9AX';
/**
 * All that each file of mac/entitlements says, a second time and on purpose: signing and verifying read the files, so an entitlement that is added, lost or changed there would
 * otherwise go unnoticed. With another ID the app would be killed at launch, or see another container; the app itself compiles nothing at run time, so it has no JIT.
 */
export const expectedEntitlements = {
  app: { 'com.apple.security.personal-information.photos-library': true },
  'app.icloud': {
    'com.apple.security.personal-information.photos-library': true,
    'com.apple.application-identifier': releaseTeam + '.' + bundleId, 'com.apple.developer.team-identifier': releaseTeam,
    'com.apple.developer.icloud-container-identifiers': ['iCloud.' + bundleId], 'com.apple.developer.icloud-services': ['CloudKit'],
    'com.apple.developer.icloud-container-environment': 'Production', 'com.apple.developer.aps-environment': 'production',
  },
  jit: { 'com.apple.security.cs.allow-jit': true },
  'thumbnail-extension': { 'com.apple.security.app-sandbox': true },
};
/** Throws unless every file of mac/entitlements says what is expected of it, whether this app gets it or not. */
const verifyEntitlementFiles = () => Promise.all(Object.keys(expectedEntitlements).map((name) => entitlementFile(name)));
/** What a file of mac/entitlements says. Throws unless that is what is expected of it. */
export async function entitlementFile(name, read = plistIn) {
  const found = await read(plist(name));
  assert.deepEqual(found, expectedEntitlements[name], 'mac/entitlements/' + name + '.plist does not have exactly the entitlements that mac/sign.mjs expects.');
  return found;
}

/** Every program and library of the bundle by what it is: its entitlements, and why. A Mach-O file that is not here fails the signing, so none is added without a decision. */
const known = [
  { path: /^Contents\/MacOS\/ImageFlow$/, bundle: '', entitlements: 'app', loadsChromium: true, why: 'Photos; with the profile also iCloud and push' },
  { path: /^Contents\/Frameworks\/ImageFlow Helper \((Renderer|GPU)\)\.app\//, entitlements: 'jit', loadsChromium: true, why: 'compiles JavaScript or shaders' },
  { path: /^Contents\/Frameworks\/ImageFlow Helper( \((Plugin|Alerts)\))?\.app\//, loadsChromium: true, why: 'network and other services: compiles nothing' },
  { path: /^Contents\/PlugIns\/ImageFlowThumbnail\.appex\/Contents\/MacOS\/ImageFlowThumbnail$/, bundle: 'Contents/PlugIns/ImageFlowThumbnail.appex', entitlements: 'thumbnail-extension', loadsChromium: false,
    why: 'renders book cover thumbnails in Finder, sandboxed' },
  { path: /^Contents\/Helpers\/imageflow-mcp$/, why: 'talks to the app over a socket' },
  { path: /^Contents\/Helpers\/(esbuild|tsc)$/, why: 'a Go program: compiles nothing at run time' },
  { path: /^Contents\/Frameworks\/Chromium Embedded Framework\.framework\/Versions\/A\/Chromium Embedded Framework$/, library: true, bundle: framework + '/Versions/A' },
  { path: /^Contents\/Frameworks\/Chromium Embedded Framework\.framework\/Versions\/A\/Libraries\/[^/]+\.dylib$/, library: true },
  { path: /^Contents\/Frameworks\/Sparkle\.framework\/Versions\/B\/Sparkle$/, library: true, bundle: 'Contents/Frameworks/Sparkle.framework/Versions/B' },
  { path: /^Contents\/Frameworks\/Sparkle\.framework\/Versions\/B\/Autoupdate$/, why: 'verifies an update and puts it in the place of the app' },
  { path: /^Contents\/Frameworks\/Sparkle\.framework\/Versions\/B\/Updater\.app\//, why: 'quits the app for an update and opens the new one' },
];

const needed = ['Contents/MacOS/ImageFlow', ...helperSuffixes.map((suffix) => `Contents/Frameworks/ImageFlow Helper${suffix}.app/Contents/MacOS/ImageFlow Helper${suffix}`),
  'Contents/PlugIns/ImageFlowThumbnail.appex/Contents/MacOS/ImageFlowThumbnail', 'Contents/Helpers/esbuild', 'Contents/Helpers/tsc', 'Contents/Helpers/imageflow-mcp', 'Contents/Frameworks/Sparkle.framework/Versions/B/Autoupdate', 'Contents/Frameworks/Sparkle.framework/Versions/B/Updater.app/Contents/MacOS/Updater', 'Contents/Resources/template-types/lib/lib.d.ts', 'Contents/Resources/editor/index.html',
  ...['sheet-editor.js', 'sheet-editor.css', 'presentation-bridge.js'].map((name) => 'Contents/Resources/editor/' + name)];

async function files(folder) {
  const found = [];
  for (const entry of await readdir(folder, { withFileTypes: true })) {
    const path = join(folder, entry.name);
    if (entry.isDirectory()) found.push(...await files(path)); else found.push({ path, isLink: entry.isSymbolicLink() });
  }
  return found;
}
const magic = new Set(['cffaedfe', 'cefaedfe', 'cafebabe', 'cafebabf', 'feedfacf', 'feedface']);
async function isMachO(path) {
  const file = await open(path);
  try { return magic.has((await file.read(Buffer.alloc(4), 0, 4, 0)).buffer.toString('hex')); } finally { await file.close(); }
}

/** The Mach-O files, each with what it is and the place that is signed for it: the bundle it is the program of, or itself. */
export async function programs(app) {
  const found = [];
  for (const { path, isLink } of await files(app)) {
    if (isLink || !await isMachO(path)) continue;
    const name = relative(app, path), kind = known.find((one) => one.path.test(name));
    assert.ok(kind, 'The bundle has a program that mac/sign.mjs does not know: ' + name);
    const helper = /^(.*\.app)\/Contents\/MacOS\/[^/]+$/.exec(name)?.[1];
    found.push({ ...kind, name, target: join(app, kind.bundle ?? helper ?? name) });
  }
  // The deepest first: a signature seals those within it.
  return found.sort((a, b) => b.target.split(sep).length - a.target.split(sep).length || a.name.localeCompare(b.name, 'en'));
}

/** What --development signs with. The profile is needed: without the iCloud that it grants there is nothing to try that an ad-hoc signature does not show. */
export function developmentOptions(env = process.env) {
  const value = (name) => env[name]?.trim() || undefined, identity = value('APPLE_SIGNING_IDENTITY'), profile = value('APPLE_PROVISIONING_PROFILE');
  if (!identity?.startsWith('Apple Development:')) throw new Error('With --development, APPLE_SIGNING_IDENTITY must name an Apple Development certificate.');
  if (!profile) throw new Error('With --development, APPLE_PROVISIONING_PROFILE must name the Mac Development provisioning profile.');
  return { identity, keychain: value('APPLE_SIGNING_KEYCHAIN'), provisioningProfile: resolve(profile), development: true };
}

/** The iCloud entitlements of a release, for the database and the push service that only development builds use. */
export const developmentEntitlements = (release, id = bundleId) => ({
  ...release, 'com.apple.application-identifier': release['com.apple.developer.team-identifier'] + '.' + id,
  'com.apple.developer.icloud-container-environment': 'Development', 'com.apple.developer.aps-environment': 'development',
});


/** Those that a program gets. No get-task-allow for development either: it only lets a debugger attach, and CloudKit works without. `read`: tests run where there is no plutil. */
export async function entitlementsFor({ entitlements, loadsChromium }, { isAdHoc, icloud, development, id } = {}, read = plistIn) {
  let own = entitlements ? await entitlementFile(entitlements === 'app' && icloud ? 'app.icloud' : entitlements, read) : {};
  if (entitlements === 'app' && development) own = developmentEntitlements(own, id);
  // An ad-hoc signature has no team, so the hardened runtime takes the framework for a stranger's. With a certificate, of either kind, both have the same one.
  return isAdHoc && loadsChromium ? { ...own, [libraryValidation]: true } : own;
}

/**
 * What Info.plist gets for development: no documents. The app has the ID of the installed one and a later build number, so a book would else open in it from the Finder. The types
 * stay declared, but as another app's: a declaration opens nothing, and File › Open needs it on a Mac without ImageFlow.
 */
export const developmentDocuments = (info) => ({ CFBundleDocumentTypes: undefined, UTExportedTypeDeclarations: undefined, UTImportedTypeDeclarations: info.UTExportedTypeDeclarations ?? info.UTImportedTypeDeclarations });
/** Throws unless a development build opens no documents, and any other does: signed for a release later, the bundle of a development build would lack them. */
export function verifyDocuments(info, development = false) {
  // A development build has another ID and only imports the types, so it is never their owner.
  if (development && info.CFBundleIdentifier === developmentId) return;
  if (development) assert.ok(!info.CFBundleDocumentTypes && !info.UTExportedTypeDeclarations, 'A development build must not be what books open in from the Finder.');
  else assert.ok(info.CFBundleDocumentTypes?.length, 'The app opens no documents. It was signed with --development before: build it anew.');
}

/** 'adhoc', 'release' or 'development', from what `codesign --display --verbose=4` says of the app. Throws for any other, and for one that is not what the caller wants. */
export function signatureKind(details, development = false) {
  if (/^Signature=adhoc$/m.test(details)) {
    assert.ok(!development, 'The app is signed ad hoc, not with an Apple Development certificate.');
    return 'adhoc';
  }
  // The first is the certificate itself; those that issued it follow.
  const authority = /^Authority=(.+)$/m.exec(details)?.[1] ?? '';
  if (authority.startsWith('Apple Development:')) {
    assert.ok(development, 'The app is signed with an Apple Development certificate, for trying iCloud\'s Development environment. It is not for distribution: build and sign it anew for a release.');
    return 'development';
  }
  assert.ok(authority.startsWith('Developer ID Application:'), 'The app is not signed with a Developer ID.');
  assert.ok(!development, 'The app is signed with a Developer ID, not with an Apple Development certificate.');
  return 'release';
}

/** Why the profile does not let a development build use what it claims, or undefined when it does: `provisioningProfileProblem` for the other kind of profile. */
export function developmentProfileProblem(profile, entitlements, { team, bundleId, certificate, now = new Date() }) {
  const list = (value) => (Array.isArray(value) ? value : value === undefined ? [] : [value]), appId = team + '.' + bundleId, granted = profile?.Entitlements ?? {};
  const grants = (key) => { const has = list(granted[key]); return has.includes('*') || list(entitlements[key]).every((one) => has.includes(one)); };
  if (!profile) return 'The app claims iCloud but has no provisioning profile.';
  if (profile.ProvisionsAllDevices) return 'The provisioning profile is a Developer ID profile. --development needs the Mac Development one.';
  if (granted['com.apple.application-identifier'] !== appId) return 'The provisioning profile is for ' + granted['com.apple.application-identifier'] + ', not ' + appId + '.';
  if (entitlements['com.apple.application-identifier'] !== appId) return 'The app is signed as ' + entitlements['com.apple.application-identifier'] + ', not ' + appId + '.';
  if (!list(profile.TeamIdentifier).includes(team)) return 'The provisioning profile belongs to another team than the signature (' + team + ').';
  if (!list(profile.DeveloperCertificates).includes(certificate)) return 'The provisioning profile does not have the Apple Development certificate that the app is signed with. Add it to the profile in the Apple Developer portal and download the profile again.';
  if (!(new Date(profile.ExpirationDate).getTime() > now.getTime())) return 'The provisioning profile expired on ' + profile.ExpirationDate + '.';
  if (entitlements['com.apple.developer.icloud-container-environment'] !== 'Development') return 'A development build uses the Development iCloud environment, never Production.';
  const missing = ['com.apple.developer.icloud-container-environment', 'com.apple.developer.icloud-container-identifiers', 'com.apple.developer.icloud-services', 'com.apple.developer.aps-environment'].filter((key) => !grants(key));
  return missing.length ? 'The provisioning profile does not grant ' + missing.map((key) => key + ' = ' + list(entitlements[key]).join(', ')).join('; ') + '.' : undefined;
}

/**
 * Throws unless the app and all that is in it say to be one app: its helpers and its extension have IDs of its own, its version, and the ID that their signature names. One with a
 * Developer ID has to be ImageFlow, of its team, with all that a release says of itself. `parts`: `{ name, info, wanted, signedAs }` of each bundle.
 */
export function verifyIdentity({ info, parts }, { kind, team }) {
  for (const { name, info: own, wanted, signedAs } of parts) {
    assert.equal(own.CFBundleIdentifier, wanted, 'Another bundle ID than belongs to the app: ' + name);
    assert.equal(signedAs, wanted, 'Signed under another ID: ' + name);
    assert.deepEqual([own.CFBundleShortVersionString, own.CFBundleVersion], [info.CFBundleShortVersionString, info.CFBundleVersion], 'Another version than the app: ' + name);
  }
  if (kind !== 'release') return;
  assert.equal(team, releaseTeam, 'A release is signed by the team ' + releaseTeam + ', not by ' + team + '.');
  for (const [key, value] of Object.entries(identityOf('release', info.CFBundleShortVersionString))) assert.deepEqual(info[key], value, 'Not what a release of ImageFlow has in Info.plist: ' + key);
}
async function identityParts(app, info) {
  const id = info.CFBundleIdentifier, bundles = [['', id], ...helperSuffixes.map((suffix) => ['Contents/Frameworks/ImageFlow Helper' + suffix + '.app', helperId(id, suffix)]), ['Contents/' + thumbnailExtension, thumbnailExtensionId(id)]];
  return Promise.all(bundles.map(async ([name, wanted]) => ({ name: name || 'the app', wanted, info: await plistIn(join(app, name, 'Contents/Info.plist')),
    signedAs: /^Identifier=(.+)$/m.exec((await run('codesign', ['--display', '--verbose=4', join(app, name)])).stderr)?.[1] })));
}

/** All programs and entitlements are checked before anything of the app is changed or signed. */
export async function signApp(app, { identity, keychain, provisioningProfile, development } = {}) {
  const signer = identity ? await findIdentity(identity, keychain) : '-', profile = identity ? provisioningProfile : undefined;
  await verifyEntitlementFiles();
  const plistFile = join(app, 'Contents/Info.plist'), about = await plistIn(plistFile), id = about.CFBundleIdentifier, plan = [];
  for (const one of await programs(app)) plan.push({ target: one.target, wanted: await entitlementsFor(one, { isAdHoc: !identity, icloud: !!profile, development, id }) });
  const work = await mkdtemp(join(tmpdir(), 'imageflow-sign-')), embedded = join(app, 'Contents/embedded.provisionprofile');
  try {
    await rm(embedded, { force: true });
    if (profile) await copyFile(profile, embedded);
    if (development && id !== developmentId) setKeys(plistFile, developmentDocuments(about));
    for (const { target, wanted } of plan) {
      const file = Object.keys(wanted).length ? join(work, 'entitlements.plist') : undefined;
      if (file) await run('plutil', ['-convert', 'xml1', '-o', file, '-'], { input: JSON.stringify(wanted) });
      // Only what Apple notarizes needs a timestamp from its server.
      await run('codesign', ['--force', '--sign', signer, '--options', 'runtime', identity && !development ? '--timestamp' : '--timestamp=none',
        ...(identity && keychain ? ['--keychain', keychain] : []), ...(file ? ['--entitlements', file] : []), target]);
    }
  } finally { await rm(work, { recursive: true, force: true }); }
}
/** What a property list has. */
const plistIn = async (file) => JSON.parse((await run('plutil', ['-convert', 'json', '-o', '-', file])).stdout);
/** Those of a signed file; none is {}. */
export async function entitlementsOf(target) {
  const { stdout } = await run('codesign', ['--display', '--entitlements', '-', '--xml', target]);
  return stdout.trim() ? JSON.parse((await run('plutil', ['-convert', 'json', '-o', '-', '-'], { input: stdout.replace(/\0+$/, '') })).stdout) : {};
}

/**
 * Throws unless the bundle is signed as `signApp` does it. `identity`: the one it has to have; without it, it may be ad hoc. An app signed for development is refused unless
 * `development` says that one is wanted, so nothing that releases an app takes it. Returns a line for each program.
 */
export async function verifyApp(app, { identity, icloud, development } = {}) {
  await verifyEntitlementFiles();
  await run('codesign', ['--verify', '--deep', '--strict', '--verbose=2', app]);
  const details = async (path) => (await run('codesign', ['--display', '--verbose=4', path])).stderr;
  const main = await details(app), kind = signatureKind(main, development), isAdHoc = kind === 'adhoc', team = isAdHoc ? undefined : /^TeamIdentifier=(.+)$/m.exec(main)?.[1];
  if (identity) assert.ok(main.normalize('NFC').includes('Authority=' + identity.normalize('NFC') + '\n'), 'The app must have the selected identity.');
  if (!isAdHoc) assert.ok(team && team !== 'not set', 'An app signed with a certificate must have a Team ID.');
  // Without one of these the app starts all the same, and cannot open a book, check it, or answer agents.
  for (const part of needed) await access(join(app, part)).catch(() => { throw new Error('The app has no ' + part + '.'); });
  const report = [], profile = await embeddedProfile(app);
  const id = JSON.parse((await run('plutil', ['-convert', 'json', '-o', '-', join(app, 'Contents/Info.plist')])).stdout).CFBundleIdentifier;
  if (icloud !== undefined) assert.equal(!!profile, icloud, icloud ? 'The provisioning profile is missing.' : 'The app has a provisioning profile that it should not have.');
  for (const one of await programs(app)) {
    // The file itself, as `--deep` does not look at a program in a place where it expects none.
    await run('codesign', ['--verify', '--strict', one.target]);
    const about = await details(one.target), has = await entitlementsOf(one.target);
    assert.match(about, /^CodeDirectory .*flags=0x[0-9a-f]+\(.*\bruntime\b.*\)/m, 'The hardened runtime is off: ' + one.name);
    if (!isAdHoc) {
      assert.equal(/^TeamIdentifier=(.+)$/m.exec(about)?.[1], team, 'Signed by another team: ' + one.name);
      if (kind === 'release') assert.match(about, /^Timestamp=/m, 'No secure timestamp, without which Apple does not notarize: ' + one.name);
    }
    const wanted = await entitlementsFor(one, { isAdHoc, icloud: !!profile, development, id });
    assert.deepEqual(has, wanted, 'The entitlements are not those of mac/entitlements: ' + one.name);
    report.push({ name: one.name, entitlements: Object.keys(has), why: one.library ? 'a library' : one.why });
  }
  const { stdout } = await run('plutil', ['-convert', 'json', '-o', '-', join(app, 'Contents/Info.plist')]), info = JSON.parse(stdout);
  verifyIdentity({ info, parts: await identityParts(app, info) }, { kind, team });
  // One signed for development never looks for updates (`UpdateLocation.team`), so any key will do.
  verifyUpdateKeys(info, kind === 'release');
  verifyDocuments(info, development);
  assert.ok(info.NSPhotoLibraryUsageDescription?.trim(), 'The app must say why it reads the Photos library, or macOS ends it when it asks.');
  if (profile || development) {
    const problem = (development ? developmentProfileProblem : provisioningProfileProblem)(profile, await entitlementsOf(app), { team, bundleId: info.CFBundleIdentifier, certificate: await signingCertificate(app) });
    assert.equal(problem, undefined, problem);
  }
  // A link that leaves the bundle leads elsewhere, or nowhere, on another Mac, and Gatekeeper refuses it.
  const real = await realpath(app);
  let links = 0;
  for (const { path, isLink } of await files(app)) {
    if (!isLink) {
      assert.ok(!((await lstat(path)).mode & 0o6000), 'A file with the set-user-ID bit: ' + relative(app, path));
      continue;
    }
    links += 1;
    const to = await readlink(path);
    assert.ok(!isAbsolute(to) && (await realpath(resolve(dirname(path), to)).catch(() => '')).startsWith(real + sep), 'A link that leaves the bundle or is broken: ' + relative(app, path) + ' → ' + to);
  }
  return { kind, team, profile: !!profile, info, links, programs: report };
}

/** Throws unless Sparkle takes only feeds and archives that the key of the updates has signed. With a Developer ID that has to be the owner's: an app with another one never gets an update. */
export function verifyUpdateKeys(info, isRelease) {
  assert.deepEqual([info.SURequireSignedFeed, info.SUSignedFeedFailureExpirationInterval, info.SURequireFeedBundleIdentifier, info.SUVerifyUpdateBeforeExtraction, info.SUAllowsKeyRotationBeforeExtraction,
    info.SUEnableAutomaticChecks, info.SUAllowsAutomaticUpdates, info.SUAllowsPackageUpdates, info.SUFeedURL], [true, 0, true, true, false, false, false, false, undefined], 'The settings of Sparkle in Info.plist are not those of mac/Info.plist.');
  assert.ok(info.SUPublicEDKey, 'The app has no public key of the updates.');
  updatePublicKey('release', { SPARKLE_ED_PUBLIC_KEY: info.SUPublicEDKey });
  if (isRelease) assert.equal(info.SUPublicEDKey, updatePublicKey('release', {}), 'The app has another public key of the updates than mac/update-key.mjs.');
}

/** What the signature is, in words that nobody takes for a release's when it is none. */
export function signatureLine({ kind, team, profile }) {
  if (kind === 'development') return 'Apple Development of team ' + team + ', iCloud in the Development environment, not for distribution: it opens only on the Macs that its provisioning profile lists';
  return (kind === 'adhoc' ? 'signed ad hoc: only for trying on this Mac' : 'Developer ID of team ' + team) + (profile ? ', with a provisioning profile' : ', without iCloud');
}

export function printReport(app, { kind, team, profile, info, links, programs: list }) {
  console.log(`${basename(app)}: ${info.CFBundleIdentifier} ${info.CFBundleShortVersionString} (${info.CFBundleVersion}), ${signatureLine({ kind, team, profile })}`);
  console.log(`${list.length} programs and libraries, all signed with the hardened runtime; ${links} links, all within the bundle`);
  for (const { name, entitlements, why } of list) {
    console.log('  ' + name + '\n      ' + (entitlements.map((key) => key.replace(/^com\.apple\.(security\.|developer\.)?/, '')).join(', ') || 'no entitlements') + (why ? ' — ' + why : ''));
  }
  if (kind === 'adhoc') console.log('cs.disable-library-validation is there because an ad-hoc signature has no team. A Developer ID signature does not get it.');
}

/** What Gatekeeper says. It accepts only what is notarized, so a refusal is no failure here. */
async function assessment(app) {
  return run('spctl', ['--assess', '--verbose=4', '--type', 'execute', app]).then(({ stdout, stderr }) => stdout + stderr, ({ stdout, stderr }) => stdout + stderr);
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  if (process.platform !== 'darwin') throw new Error('Run Mac signing on a Mac.');
  const { values, positionals } = parseArgs({ options: { verify: { type: 'boolean', default: false }, development: { type: 'boolean', default: false } }, allowPositionals: true });
  const app = resolve(positionals[0] ?? releaseApp), options = values.development ? developmentOptions() : macBuildOptions(), { version } = JSON.parse(await readFile(join(root, 'package.json'), 'utf8'));
  await access(app, constants.R_OK).catch(() => { throw new Error('No app at ' + app + '. Build it first: bash mac/build.sh --release'); });
  await verifyMacVersion(app, version);
  if (options.identity) {
    const info = JSON.parse((await run('plutil', ['-convert', 'json', '-o', '-', join(app, 'Contents/Info.plist')])).stdout);
    // Each ID has a provisioning profile of its own. A development build is never signed for users.
    assert.ok(info.CFBundleIdentifier === bundleId || (values.development && info.CFBundleIdentifier === developmentId),
      'Only a release build is signed with a Developer ID (mac/build.sh --release): its provisioning profile is for that bundle ID.');
    verifyUpdateKeys(info, !values.development);
  }
  if (!values.verify) await signApp(app, options);
  printReport(app, await verifyApp(app, { identity: options.identity, development: values.development, icloud: values.verify ? undefined : !!options.provisioningProfile }));
  console.log('Gatekeeper: ' + (await assessment(app)).trim().split('\n').join(' ').replaceAll(app, basename(app)));
}
