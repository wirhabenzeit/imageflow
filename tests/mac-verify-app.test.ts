import assert from 'node:assert/strict';
import { chmod, mkdir, mkdtemp, readdir, readFile, realpath, rm, symlink, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { delimiter, dirname, join, resolve } from 'node:path';
import { after, test } from 'node:test';
import { pathToFileURL } from 'node:url';

// What `signApp` and `verifyApp` of mac/sign.mjs do with a whole app. The app has only names and property lists, and `codesign` and `plutil` say what a case wants them to, so that
// this runs in CI, which has neither. mac/checks/release.mjs signs and verifies a real one.
const load = (path: string) => import(pathToFileURL(resolve(path)).href);
const { expectedEntitlements, releaseTeam, signApp, verifyApp } = await load('mac/sign.mjs');
const { bundleId, extensionId, extensions, helperId, helperSuffixes, identity } = await load('mac/identity.mjs');
const { releasePublicKey, throwawayKey } = await load('mac/update-key.mjs');

const work = await realpath(await mkdtemp(join(tmpdir(), 'imageflow-verify-'))), tools = join(work, 'tools');
after(() => rm(work, { recursive: true, force: true }));
await mkdir(tools);
// Property lists are JSON here, and those of mac/entitlements are read from the folder of the case.
await writeFile(join(tools, 'plutil'), `#!/bin/sh
for last; do :; done
case "$last" in
  -) exec cat ;;
  */mac/entitlements/*) exec cat "$FAKE/files/$(basename "$last")" ;;
  *) exec cat "$last" ;;
esac
`);
await writeFile(join(tools, 'codesign'), `#!/bin/sh
for last; do :; done
case "$*" in
  --force*) echo "$last" >> "$FAKE/signed" ;;
  --verify*) ;;
  *--entitlements*) cat "$FAKE/signature$last/entitlements" ;;
  *) cat "$FAKE/signature$last/details" >&2 ;;
esac
`);
for (const tool of ['plutil', 'codesign']) await chmod(join(tools, tool), 0o755);
process.env.PATH = tools + delimiter + process.env.PATH;

type Info = Record<string, unknown>;
type Part = { info?: Info; signedAs: string; team: string; entitlements: Info };
type Case = { files: Record<string, Info>; parts: Record<string, Part>; adHoc: boolean };
const helper = (suffix: string) => 'Contents/Frameworks/ImageFlow Helper' + suffix + '.app', extension = 'Contents/' + extensions[0].path;
const chromium = 'Contents/Frameworks/Chromium Embedded Framework.framework/Versions/A', sparkle = 'Contents/Frameworks/Sparkle.framework/Versions/B';
const programOf: Record<string, string> = { '': 'Contents/MacOS/ImageFlow', ...Object.fromEntries(extensions.map(({ name, path }: { name: string; path: string }) => ['Contents/' + path, `Contents/${path}/Contents/MacOS/${name}`])), [chromium]: chromium + '/Chromium Embedded Framework', [sparkle]: sparkle + '/Sparkle',
  [sparkle + '/Updater.app']: sparkle + '/Updater.app/Contents/MacOS/Updater', ...Object.fromEntries(helperSuffixes.map((suffix: string) => [helper(suffix), helper(suffix) + '/Contents/MacOS/ImageFlow Helper' + suffix])) };
const { jit, app: photos } = expectedEntitlements, library = { 'com.apple.security.cs.disable-library-validation': true };

/** A release as it has to be, with a Developer ID or signed ad hoc. */
function release(adHoc = false): Case {
  const info: Info = { ...identity('release', '1.2.0'), NSPhotoLibraryUsageDescription: 'x', SUPublicEDKey: releasePublicKey, SURequireSignedFeed: true, SUSignedFeedFailureExpirationInterval: 0, SURequireFeedBundleIdentifier: true,
    SUVerifyUpdateBeforeExtraction: true, SUAllowsKeyRotationBeforeExtraction: false, SUEnableAutomaticChecks: false, SUAllowsAutomaticUpdates: false, SUAllowsPackageUpdates: false };
  const version = { CFBundleShortVersionString: info.CFBundleShortVersionString, CFBundleVersion: info.CFBundleVersion }, extra = adHoc ? library : {};
  const part = (id: string, entitlements: Info = {}, own?: Info): Part => ({ signedAs: id, team: releaseTeam, entitlements, ...(own ? { info: own } : {}) });
  const parts: Case['parts'] = { '': part(bundleId, { ...photos, ...extra }, info) };
  for (const one of extensions) parts['Contents/' + one.path] = part(extensionId(bundleId, one), expectedEntitlements[one.entitlements], { ...version, CFBundleIdentifier: extensionId(bundleId, one) });
  for (const suffix of helperSuffixes) parts[helper(suffix)] = part(helperId(bundleId, suffix), { ...(/Renderer|GPU/.test(suffix) ? jit : {}), ...extra }, { ...version, CFBundleIdentifier: helperId(bundleId, suffix) });
  for (const path of [chromium, sparkle, sparkle + '/Updater.app', sparkle + '/Autoupdate', 'Contents/Helpers/esbuild', 'Contents/Helpers/tsc', 'Contents/Helpers/imageflow-mcp']) parts[path] = part('other');
  return { files: structuredClone(expectedEntitlements), parts, adHoc };
}

let count = 0;
async function write({ files, parts, adHoc }: Case) {
  const fake = join(work, String(count++)), app = join(fake, 'ImageFlow.app');
  const put = async (path: string, text: string | Buffer) => { await mkdir(dirname(path), { recursive: true }); await writeFile(path, text); };
  for (const [name, own] of Object.entries(files)) await put(join(fake, 'files', name + '.plist'), JSON.stringify(own));
  for (const [path, { info, signedAs, team, entitlements }] of Object.entries(parts)) {
    const target = join(app, path);
    await put(join(app, programOf[path] ?? path), Buffer.from('cffaedfe', 'hex'));
    if (info) await put(join(target, 'Contents/Info.plist'), JSON.stringify(info));
    await put(join(fake, 'signature' + target, 'entitlements'), Object.keys(entitlements).length ? JSON.stringify(entitlements) : '');
    await put(join(fake, 'signature' + target, 'details'), ['Identifier=' + signedAs, 'CodeDirectory v=20500 size=1 flags=0x10000(runtime) hashes=1', ...(adHoc ? ['Signature=adhoc', 'TeamIdentifier=not set']
      : ['Authority=Developer ID Application: Zoë Möller (' + team + ')', 'Timestamp=1 Jan 2027', 'TeamIdentifier=' + team]), ''].join('\n'));
  }
  const pages = Object.fromEntries(['editor', 'presentation', 'render'].map((name) => [name, { document: name + '.html', files: ['assets/' + name + '-1.js'] }]));
  await put(join(app, 'Contents/Resources/editor/pages.json'), JSON.stringify({ pages }));
  for (const { document, files } of Object.values(pages)) for (const name of [document, ...files]) await put(join(app, 'Contents/Resources/editor', name), '');
  await put(join(app, 'Contents/Resources/template-types/lib/lib.d.ts'), '');
  await symlink('../Resources/template-types/lib/lib.d.ts', join(app, 'Contents/Helpers/lib.d.ts'));
  process.env.FAKE = fake;
  return { fake, app };
}
/** `verifyApp` of a release that `change` made another one. */
async function verified(change: (one: Case) => void = () => {}, adHoc = false) {
  const one = release(adHoc);
  change(one);
  return verifyApp((await write(one)).app);
}

test('an app that is as it has to be is accepted', async () => {
  const { kind, team, programs } = await verified();
  assert.deepEqual([kind, team, programs.length], ['release', releaseTeam, 15]);
  // A rehearsal: signed ad hoc, with a throwaway key.
  assert.equal((await verified(({ parts }) => { parts[''].info!.SUPublicEDKey = throwawayKey().publicKey; }, true)).kind, 'adhoc');
});

test('verifyApp refuses an app with another identity, key or entitlement', async () => {
  const gpu = helper(' (GPU)'), cases: [string, (one: Case) => void, RegExp][] = [
    ['the ID of a helper', ({ parts }) => { parts[gpu].info!.CFBundleIdentifier = 'other'; }, /Another bundle ID.*GPU/],
    ['the ID in the signature of the extension', ({ parts }) => { parts[extension].signedAs = 'other'; }, /Signed under another ID.*Thumbnail/],
    ['the version of a helper', ({ parts }) => { parts[gpu].info!.CFBundleVersion = '1'; }, /Another version.*GPU/],
    ['the team of all of it', ({ parts }) => { for (const part of Object.values(parts)) part.team = 'TEAM123456'; }, /signed by the team DX96FWY9AX, not by TEAM123456/],
    ['the team of one program', ({ parts }) => { parts['Contents/Helpers/tsc'].team = 'TEAM123456'; }, /another team.*tsc/],
    ['the documents', ({ parts }) => { parts[''].info!.CFBundleDocumentTypes = [{ LSHandlerRank: 'Alternate' }]; }, /Not what a release.*CFBundleDocumentTypes/],
    ['a throwaway key', ({ parts }) => { parts[''].info!.SUPublicEDKey = throwawayKey().publicKey; }, /another public key/],
    ['an entitlement more', ({ parts }) => { parts[gpu].entitlements = { ...jit, 'com.apple.security.get-task-allow': true }; }, /entitlements are not those.*GPU/],
    ['an entitlement less', ({ parts }) => { parts[''].entitlements = {}; }, /entitlements are not those.*MacOS\/ImageFlow/],
    // The signature and the file agree, and both are wrong.
    ['a file and what is signed with it', ({ parts, files }) => { files.app = parts[''].entitlements = { ...photos, ...jit }; }, /app\.plist does not have exactly/],
    ['a file that this app does not get', ({ files }) => { files['app.icloud'] = { ...files['app.icloud'], ...jit }; }, /app\.icloud\.plist does not have exactly/],
  ];
  for (const [name, change, message] of cases) await assert.rejects(verified(change), message, name);
});

test('signApp signs nothing if one file of mac/entitlements is wrong, also one that is needed last or not at all', async () => {
  const signed = (fake: string) => readFile(join(fake, 'signed'), 'utf8').then((text) => text.trim().split('\n').length, () => 0);
  const good = await write(release(true));
  await signApp(good.app);
  assert.equal(await signed(good.fake), 15);
  for (const name of Object.keys(expectedEntitlements)) {
    const one = release(true);
    one.files[name] = { ...one.files[name], 'com.apple.security.get-task-allow': true };
    const { fake, app } = await write(one), before = await readdir(join(app, 'Contents'));
    await assert.rejects(signApp(app), new RegExp(name.replace('.', '\\.') + '\\.plist does not have exactly'));
    assert.deepEqual([await signed(fake), await readdir(join(app, 'Contents'))], [0, before], name);
  }
});
