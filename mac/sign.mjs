// Signs a bundle of mac/build.sh --release from the inside out, with the hardened runtime and for each program only the entitlements it needs, verifies it and prints a report.
//   node mac/sign.mjs [APP]             signs and verifies; APP is .build/mac-release/ImageFlow.app if not given
//   node mac/sign.mjs --verify [APP]    only verifies
// The identity is that of APPLE_SIGNING_IDENTITY, with APPLE_SIGNING_KEYCHAIN and APPLE_PROVISIONING_PROFILE as for the Electron app (scripts/mac-build-options.mjs).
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
import { helperSuffixes } from './identity.mjs';
import { updatePublicKey } from './update-key.mjs';

const root = fileURLToPath(new URL('../', import.meta.url));
export const releaseApp = join(root, '.build/mac-release/ImageFlow.app');
const framework = 'Contents/Frameworks/Chromium Embedded Framework.framework';
const plist = (name) => join(root, 'mac/entitlements', name + '.plist');
const libraryValidation = 'com.apple.security.cs.disable-library-validation';

/** Every program and library of the bundle by what it is: its entitlements, and why. A Mach-O file that is not here fails the signing, so none is added without a decision. */
const known = [
  { path: /^Contents\/MacOS\/ImageFlow$/, bundle: '', entitlements: 'app', loadsChromium: true, why: 'Photos; with the profile also iCloud and push' },
  { path: /^Contents\/Frameworks\/ImageFlow Helper \((Renderer|GPU)\)\.app\//, entitlements: 'jit', loadsChromium: true, why: 'compiles JavaScript or shaders' },
  { path: /^Contents\/Frameworks\/ImageFlow Helper( \((Plugin|Alerts)\))?\.app\//, loadsChromium: true, why: 'network and other services: compiles nothing' },
  { path: /^Contents\/Helpers\/imageflow-mcp$/, why: 'talks to the app over a socket' },
  { path: /^Contents\/Helpers\/(esbuild|tsc)$/, why: 'a Go program: compiles nothing at run time' },
  { path: /^Contents\/Frameworks\/Chromium Embedded Framework\.framework\/Versions\/A\/Chromium Embedded Framework$/, library: true, bundle: framework + '/Versions/A' },
  { path: /^Contents\/Frameworks\/Chromium Embedded Framework\.framework\/Versions\/A\/Libraries\/[^/]+\.dylib$/, library: true },
  { path: /^Contents\/Frameworks\/Sparkle\.framework\/Versions\/B\/Sparkle$/, library: true, bundle: 'Contents/Frameworks/Sparkle.framework/Versions/B' },
  { path: /^Contents\/Frameworks\/Sparkle\.framework\/Versions\/B\/Autoupdate$/, why: 'verifies an update and puts it in the place of the app' },
  { path: /^Contents\/Frameworks\/Sparkle\.framework\/Versions\/B\/Updater\.app\//, why: 'quits the app for an update and opens the new one' },
];

const needed = ['Contents/MacOS/ImageFlow', ...helperSuffixes.map((suffix) => `Contents/Frameworks/ImageFlow Helper${suffix}.app/Contents/MacOS/ImageFlow Helper${suffix}`),
  'Contents/Helpers/esbuild', 'Contents/Helpers/tsc', 'Contents/Helpers/imageflow-mcp', 'Contents/Frameworks/Sparkle.framework/Versions/B/Autoupdate', 'Contents/Frameworks/Sparkle.framework/Versions/B/Updater.app/Contents/MacOS/Updater', 'Contents/Resources/template-types/lib/lib.d.ts', 'Contents/Resources/editor/index.html', 'Contents/Resources/editor/page-host.js'];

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

export async function signApp(app, { identity, keychain, provisioningProfile } = {}) {
  const signer = identity ? await findIdentity(identity, keychain) : '-';
  const work = await mkdtemp(join(tmpdir(), 'imageflow-sign-')), embedded = join(app, 'Contents/embedded.provisionprofile');
  try {
    await rm(embedded, { force: true });
    const profile = identity ? provisioningProfile : undefined;
    if (profile) await copyFile(profile, embedded);
    for (const { target, entitlements, loadsChromium } of await programs(app)) {
      let file = entitlements && plist(entitlements === 'app' && profile ? 'app.icloud' : entitlements);
      if (!identity && loadsChromium) {
        // An ad-hoc signature has no team, so the hardened runtime takes the framework for a stranger's. With a Developer ID both have the same one.
        const own = file ? await entitlementsIn(file) : {};
        file = join(work, 'ad-hoc.plist');
        await run('plutil', ['-convert', 'xml1', '-o', file, '-'], { input: JSON.stringify({ ...own, [libraryValidation]: true }) });
      }
      await run('codesign', ['--force', '--sign', signer, '--options', 'runtime', identity ? '--timestamp' : '--timestamp=none',
        ...(identity && keychain ? ['--keychain', keychain] : []), ...(file ? ['--entitlements', file] : []), target]);
    }
  } finally { await rm(work, { recursive: true, force: true }); }
}
const entitlementsIn = async (file) => JSON.parse((await run('plutil', ['-convert', 'json', '-o', '-', file])).stdout);
/** Those of a signed file; none is {}. */
async function entitlementsOf(target) {
  const { stdout } = await run('codesign', ['--display', '--entitlements', '-', '--xml', target]);
  return stdout.trim() ? JSON.parse((await run('plutil', ['-convert', 'json', '-o', '-', '-'], { input: stdout.replace(/\0+$/, '') })).stdout) : {};
}

/** Throws unless the bundle is signed as `signApp` does it. `identity`: the Developer ID it has to have; without one it may be ad hoc. Returns a line for each program. */
export async function verifyApp(app, { identity, icloud } = {}) {
  await run('codesign', ['--verify', '--deep', '--strict', '--verbose=2', app]);
  const details = async (path) => (await run('codesign', ['--display', '--verbose=4', path])).stderr;
  const main = await details(app), isAdHoc = /^Signature=adhoc$/m.test(main), team = isAdHoc ? undefined : /^TeamIdentifier=(.+)$/m.exec(main)?.[1];
  if (identity) assert.ok(main.normalize('NFC').includes('Authority=' + identity.normalize('NFC') + '\n'), 'The app must have the selected Developer ID identity.');
  if (!isAdHoc) {
    assert.match(main, /Authority=Developer ID Application:/);
    assert.ok(team && team !== 'not set', 'A Developer ID build must have a Team ID.');
  }
  // Without one of these the app starts all the same, and cannot open a book, check it, or answer agents.
  for (const part of needed) await access(join(app, part)).catch(() => { throw new Error('The app has no ' + part + '.'); });
  const report = [], profile = await embeddedProfile(app);
  if (icloud !== undefined) assert.equal(!!profile, icloud, icloud ? 'The provisioning profile is missing.' : 'The app has a provisioning profile that it should not have.');
  for (const one of await programs(app)) {
    // The file itself, as `--deep` does not look at a program in a place where it expects none.
    await run('codesign', ['--verify', '--strict', one.target]);
    const about = await details(one.target), has = await entitlementsOf(one.target);
    assert.match(about, /^CodeDirectory .*flags=0x[0-9a-f]+\(.*\bruntime\b.*\)/m, 'The hardened runtime is off: ' + one.name);
    if (!isAdHoc) {
      assert.equal(/^TeamIdentifier=(.+)$/m.exec(about)?.[1], team, 'Signed by another team: ' + one.name);
      assert.match(about, /^Timestamp=/m, 'No secure timestamp, without which Apple does not notarize: ' + one.name);
    }
    const wanted = one.entitlements ? await entitlementsIn(plist(one.entitlements === 'app' && profile ? 'app.icloud' : one.entitlements)) : {};
    if (isAdHoc && one.loadsChromium) wanted[libraryValidation] = true;
    assert.deepEqual(has, wanted, 'The entitlements are not those of mac/entitlements: ' + one.name);
    report.push({ name: one.name, entitlements: Object.keys(has), why: one.library ? 'a library' : one.why });
  }
  const { stdout } = await run('plutil', ['-convert', 'json', '-o', '-', join(app, 'Contents/Info.plist')]), info = JSON.parse(stdout);
  verifyUpdateKeys(info, !isAdHoc);
  assert.ok(info.NSPhotoLibraryUsageDescription?.trim(), 'The app must say why it reads the Photos library, or macOS ends it when it asks.');
  if (profile) {
    const problem = provisioningProfileProblem(profile, await entitlementsOf(app), { team, bundleId: info.CFBundleIdentifier, certificate: await signingCertificate(app) });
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
  return { isAdHoc, team, profile: !!profile, info, links, programs: report };
}

/** Throws unless Sparkle takes only archives that the key of the updates has signed. With a Developer ID that has to be the owner's: an app with another one never gets an update. */
function verifyUpdateKeys(info, isRelease) {
  assert.deepEqual([info.SUVerifyUpdateBeforeExtraction, info.SUAllowsKeyRotationBeforeExtraction, info.SUEnableAutomaticChecks, info.SUAllowsAutomaticUpdates, info.SUAllowsPackageUpdates, info.SUFeedURL],
    [true, false, false, false, false, undefined], 'The settings of Sparkle in Info.plist are not those of mac/Info.plist.');
  assert.ok(info.SUPublicEDKey, 'The app has no public key of the updates.');
  if (isRelease) assert.equal(info.SUPublicEDKey, updatePublicKey('release', {}), 'The app has another public key of the updates than mac/update-key.mjs.');
}

export function printReport(app, { isAdHoc, team, profile, info, links, programs: list }) {
  console.log(`${basename(app)}: ${info.CFBundleIdentifier} ${info.CFBundleShortVersionString} (${info.CFBundleVersion}), ` +
    (isAdHoc ? 'signed ad hoc: only for trying on this Mac' : 'Developer ID of team ' + team) + (profile ? ', with a provisioning profile' : ', without iCloud'));
  console.log(`${list.length} programs and libraries, all signed with the hardened runtime; ${links} links, all within the bundle`);
  for (const { name, entitlements, why } of list) {
    console.log('  ' + name + '\n      ' + (entitlements.map((key) => key.replace(/^com\.apple\.(security\.|developer\.)?/, '')).join(', ') || 'no entitlements') + (why ? ' — ' + why : ''));
  }
  if (isAdHoc) console.log('cs.disable-library-validation is there because an ad-hoc signature has no team. A Developer ID signature does not get it.');
}

/** What Gatekeeper says. It accepts only what is notarized, so a refusal is no failure here. */
async function assessment(app) {
  return run('spctl', ['--assess', '--verbose=4', '--type', 'execute', app]).then(({ stdout, stderr }) => stdout + stderr, ({ stdout, stderr }) => stdout + stderr);
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  if (process.platform !== 'darwin') throw new Error('Run Mac signing on a Mac.');
  const { values, positionals } = parseArgs({ options: { verify: { type: 'boolean', default: false } }, allowPositionals: true });
  const app = resolve(positionals[0] ?? releaseApp), options = macBuildOptions({ arch: 'arm64' }), { version } = JSON.parse(await readFile(join(root, 'package.json'), 'utf8'));
  await access(app, constants.R_OK).catch(() => { throw new Error('No app at ' + app + '. Build it first: bash mac/build.sh --release'); });
  await verifyMacVersion(app, version);
  if (options.identity) assert.equal(JSON.parse((await run('plutil', ['-convert', 'json', '-o', '-', join(app, 'Contents/Info.plist')])).stdout).CFBundleIdentifier, bundleId, 'Only a release build is signed with a Developer ID (mac/build.sh --release).');
  if (options.identity) verifyUpdateKeys(JSON.parse((await run('plutil', ['-convert', 'json', '-o', '-', join(app, 'Contents/Info.plist')])).stdout), true);
  if (!values.verify) await signApp(app, options);
  printReport(app, await verifyApp(app, { identity: options.identity, icloud: values.verify ? undefined : !!options.provisioningProfile }));
  console.log('Gatekeeper: ' + (await assessment(app)).trim().split('\n').join(' ').replaceAll(app, basename(app)));
}
