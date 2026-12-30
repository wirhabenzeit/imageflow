// An update from beginning to end, with the real Sparkle: version N of the app finds N+1 in a signed appcast on this Mac (mac/appcast.mjs), refuses everything that is not exactly what that says and
// signed with the key in the app, then installs it and is opened again as N+1, with the book, the settings and an edit that was not saved yet. Before that, a copy whose import of the Electron app's
// data failed is offered only a release that repeats it.
//
// Both are copies of the development build with an ID of their own, signed ad hoc, in a temporary folder: that is the only place where Sparkle can replace anything, as it replaces the app that runs it.
// An ad-hoc signature has no team, so what only a Developer ID proves is not tried here (docs/development/native-release.md, What only a signed build proves).
// Usage: npm run build && bash mac/build.sh && node mac/checks/upgrade.mjs
import assert from 'node:assert/strict';
import { execFile, execFileSync } from 'node:child_process';
import { randomBytes } from 'node:crypto';
import { constants, createReadStream } from 'node:fs';
import { cp, mkdir, mkdtemp, readFile, realpath, rm, stat, writeFile } from 'node:fs/promises';
import { createServer } from 'node:http';
import { homedir, tmpdir } from 'node:os';
import { join, sep } from 'node:path';
import { setTimeout as sleep } from 'node:timers/promises';
import { promisify } from 'node:util';
import { bundleId } from '../../scripts/mac-identity.mjs';
import { createMacZip } from '../../scripts/mac-release-artifacts.mjs';
import { appcast, signAppcast } from '../appcast.mjs';
import { buildNumber, helperId, helperSuffixes, setKeys, thumbnailExtension, thumbnailExtensionId } from '../identity.mjs';
import { signApp } from '../sign.mjs';
import { signUpdate, throwawayKey } from '../update-key.mjs';
import { launch } from './document-app.mjs';

const run = promisify(execFile), began = Date.now(), ok = (text) => console.log(`ok   ${text} (${Math.round((Date.now() - began) / 1000)} s)`);
const place = await realpath(await mkdtemp(join(tmpdir(), 'imageflow-upgrade-'))), id = bundleId + '.upgrade-check-' + randomBytes(4).toString('hex');
const installed = join(place, 'installed/ImageFlow.app'), next = join(place, 'next/ImageFlow.app'), zip = join(place, 'update.zip'), report = join(place, 'state.json');
// Sparkle replaces the app at `installed`, and nothing else has the ID.
for (const path of [installed, next]) assert.ok(path.startsWith(place + sep) && place.startsWith(await realpath(tmpdir()) + sep) && !path.includes('/Applications/'), path);
const users = () => stat('/Applications/ImageFlow.app').then(({ ino, mtimeMs, ctimeMs }) => [ino, mtimeMs, ctimeMs], () => undefined), before = await users();
const [from, to] = ['1.8.0', '1.9.0-beta.1'], key = throwawayKey(), stranger = throwawayKey();
const env = ({ privateKey }) => ({ SPARKLE_ED_PRIVATE_KEY: privateKey }), signed = (bytes, by) => signUpdate(bytes, by.publicKey, env(by));
/** The signed appcast of the beta channel, or of `channel`, which has `release`. */
const feedOf = (release, { channel = 'beta', by = key, bundleID = id } = {}) => signAppcast(appcast(channel, release, { bundleID }), by.publicKey, env(by));

/** The appcast that is there, by its channel; `spoil`: whether another archive of the same size is sent. */
let feeds = {}, spoil = false, archive, asked = [];
const server = createServer(async (request, response) => {
  asked.push(request.url);
  const send = (text) => response.end(text), channel = /^\/updates\/(stable|beta)\/darwin-arm64\/appcast\.xml$/.exec(request.url)?.[1];
  if (feeds[channel]) return send(feeds[channel]);
  if (request.url === '/update.zip' && archive) {
    response.setHeader('Content-Length', archive.length);
    if (!spoil) return createReadStream(zip).pipe(response);
    const other = Buffer.from(archive);
    other[other.length >> 1] ^= 1;
    return send(other);
  }
  response.statusCode = 404;
  send('');
});
await new Promise((done) => server.listen(0, '127.0.0.1', done));
const base = `http://127.0.0.1:${server.address().port}`;

/** A copy of the development build with this version, which starts itself again with `args` and `env` when Sparkle opens it. */
async function make(app, version, { args, env }) {
  await rm(app, { recursive: true, force: true });
  await cp('.build/mac/ImageFlow.app', app, { recursive: true, verbatimSymlinks: true, mode: constants.COPYFILE_FICLONE });
  const versions = { CFBundleShortVersionString: version, CFBundleVersion: buildNumber(version) };
  setKeys(join(app, 'Contents/Info.plist'), { ...versions, CFBundleIdentifier: id, SUPublicEDKey: key.publicKey, NSAppTransportSecurity: { NSAllowsLocalNetworking: true }, LSUIElement: true,
    CFBundleDocumentTypes: undefined, UTImportedTypeDeclarations: undefined });
  for (const suffix of helperSuffixes) setKeys(join(app, 'Contents/Frameworks/ImageFlow Helper' + suffix + '.app/Contents/Info.plist'), { ...versions, CFBundleIdentifier: helperId(id, suffix) });
  setKeys(join(app, 'Contents', thumbnailExtension, 'Contents/Info.plist'), { ...versions, CFBundleIdentifier: thumbnailExtensionId(id) });
  await writeFile(join(app, 'Contents/Resources/update-fixture.json'), JSON.stringify({ base: base + '/updates', environment: env, arguments: args, state: report }));
  await signApp(app);
}
const appLog = () => { try { return execFileSync('tail', ['-n', '25', join(app.home, 'Library/Logs/ImageFlow/app.log')], { encoding: 'utf8' }); } catch { return ''; } };
const says = async () => JSON.parse(await readFile(report, 'utf8').catch(() => '{}'));
const versionOf = (app) => execFileSync('plutil', ['-extract', 'CFBundleShortVersionString', 'raw', join(app, 'Contents/Info.plist')], { encoding: 'utf8' }).trim();
/** What the release job says of the archive (mac/sign-update.mjs), and `more`. */
const release = (more = {}) => { const version = more.version ?? to; return { version, url: base + '/update.zip', size: archive.length, build: buildNumber(version), minimumSystemVersion: '15.0', legacyImport: true, edSignature: signed(archive, key), ...more }; };
/** Every process of a program in the temporary folder. */
const left = async () => (await run('ps', ['-axo', 'pid=,command='], { maxBuffer: 1 << 26 })).stdout.split('\n').filter((line) => line.includes(place + sep) || line.includes('/Caches/' + id + '/'))
  .map((line) => Number(/^\s*(\d+)/.exec(line)[1])).filter((pid) => pid !== process.pid);

let app;
const words = () => (app?.log ?? '').split('\n').filter((line) => !/^(Launch|Preview|Layout tiles|OSR|open spread|First preview)/.test(line)).join('\n').slice(-1500) + '\n' + appLog();
const updates = (more = {}) => app.ask({ cmd: 'updates', ...more }), busy = /^(initializing|held|idle|checking|downloading)/;
/** Looks once, with these appcasts there and no other. */
async function look(what, given, wanted, { downloads, spoils = false }) {
  [feeds, spoil, asked] = [given, spoils, []];
  await updates({ press: 'Check Now' });
  const now = await app.until(what, async () => { const now = await updates(); return !busy.test(now.phase) && now; }, 60);
  assert.match(now.phase, wanted, what);
  assert.equal(asked.includes('/update.zip'), downloads, what + ': ' + asked.join(', '));
  assert.equal(versionOf(installed), from, what);
}
try {
  // An app whose import failed: the Electron app's settings are there, and a file is where the record has to be.
  app = await launch({ bundle: installed, source: null, prepare: async (given) => {
    const books = join(given.userData, 'books');
    await mkdir(books, { recursive: true });
    await writeFile(join(books, 'legacy-import'), '');
    await writeFile(join(given.userData, 'settings.json'), JSON.stringify({ appearance: 'dark' }));
    await Promise.all([make(installed, from, given), make(next, to, given).then(() => createMacZip(next, zip))]);
    archive = await readFile(zip);
    await rm(next, { recursive: true });
    const later = { ...release({ version: '1.9.0' }), legacyImport: false };
    feeds = { stable: feedOf(later, { channel: 'stable' }) };
  } });
  ok(`two apps with the ID ${id}, and an archive of ${Math.round(archive.length / 1e6)} MB`);
  // The tool that comes with Sparkle takes an appcast of mac/appcast.mjs for one of its own.
  const [sample, secret] = [join(place, 'appcast.xml'), join(place, 'throwaway-key')];
  await writeFile(secret, key.privateKey, { mode: 0o600 });
  const verifies = async (text) => { await writeFile(sample, text); return run('.build/sparkle/bin/sign_update', ['--verify', '--ed-key-file', secret, sample]).then(() => true, () => false); };
  assert.deepEqual([await verifies(feeds.stable), await verifies(feedOf(release(), { by: stranger })), await verifies(feeds.stable.replace('1.9.0', '1.9.1'))], [true, false, false]);
  // The first look is the app's own, after the start, and asks for one file.
  const held = await app.until('the app has looked by itself', async () => { const now = await updates(); return !busy.test(now.phase) && now; });
  assert.match(held.phase, /^current.*1\.9\.0 is available, but it no longer takes over/);
  assert.deepEqual(asked, ['/updates/stable/darwin-arm64/appcast.xml']);
  // It goes on to the download, which nobody has signed here: a good one would be installed as soon as this app is gone.
  await look('a release that repeats the import', { stable: feedOf(release({ version: '1.9.0', edSignature: signed(archive, stranger) }), { channel: 'stable' }) }, /^failed.*verified/, { downloads: true });
  await app.stop();
  await run('defaults', ['delete', id]);
  ok('after an import that failed: a release without it is named and not taken, and one that repeats it is taken');

  asked = [];
  // The Electron app's settings are imported before the first look, which goes by their channel.
  feeds = { beta: feedOf(release({ version: '1.7.9' })) };
  app = await launch({ bundle: installed, prepare: async (given) => {
    await writeFile(join(given.userData, 'settings.json'), JSON.stringify({ updateChannel: 'beta', updateChannelGraduated: true, appearance: 'dark' }));
    // Sparkle opens the next version with what is in it.
    await Promise.all([make(installed, from, given), make(next, to, given).then(() => createMacZip(next, zip))]);
    archive = await readFile(zip);
    await rm(next, { recursive: true });
  } });
  await app.opened();
  await app.until('the app has looked by itself', async () => (await updates()).phase.startsWith('current(later: nil)'));
  assert.deepEqual(asked, ['/updates/beta/darwin-arm64/appcast.xml']);
  const change = async (channel, given) => {
    [feeds, asked] = [given, []];
    await updates({ channel });
    await app.until('the channel was changed, which looks at once', async () => asked.length && !busy.test((await updates()).phase));
    assert.deepEqual([(await updates()).channel, asked], [channel, [`/updates/${channel}/darwin-arm64/appcast.xml`]]);
    assert.match((await updates()).phase, /^current\(later: nil\)/);
  };
  // The file of the stable channel while there is only a beta.
  await change('stable', { stable: feedOf(release(), { channel: 'stable' }) });

  await look('a beta in the stable feed', { stable: feedOf(release()) }, /^current\(later: nil\)/, { downloads: false });
  await look('only a feed for betas', { beta: feedOf(release()) }, /^failed.*Could not check/, { downloads: false });
  await change('beta', { beta: feedOf(release({ version: '1.7.9' })) });
  await look('a version for a later macOS', { beta: feedOf(release({ minimumSystemVersion: '99.0' })) }, /^current.*1\.9\.0-beta\.1 needs macOS 99\.0/, { downloads: false });
  await look('an appcast without a signature', { beta: appcast('beta', release(), { bundleID: id }) }, /^failed.*verified/, { downloads: false });
  await look('an appcast signed with another key', { beta: feedOf(release(), { by: stranger }) }, /^failed.*verified/, { downloads: false });
  await look('an appcast that was changed', { beta: feedOf(release({ version: '1.7.9' })).replaceAll('1.7.9', '1.9.9') }, /^failed.*verified/, { downloads: false });
  await look('the appcast of another app', { beta: feedOf(release(), { bundleID: id + '.other' }) }, /^failed/, { downloads: false });
  await look('an archive without a signature', { beta: feedOf(release({ edSignature: '' })) }, /^failed.*verified/, { downloads: true });
  await look('an archive signed with another key', { beta: feedOf(release({ edSignature: signed(archive, stranger) })) }, /^failed.*verified/, { downloads: true });
  await look('a changed archive', { beta: feedOf(release()) }, /^failed.*verified/, { downloads: true, spoils: true });
  ok('refused or not offered: a beta in the stable channel, a lower version, a later macOS, and an appcast or an archive that is unsigned, signed with another key, changed, or of another app');
  // Signed with the right key, so Sparkle takes it: the app's own check does not, and calls back what Sparkle would do at the next quit.
  await look('an archive that is not the version that the feed names', { beta: feedOf(release({ version: '1.9.5' })) }, /^failed.*verified/, { downloads: true });
  await sleep(1500);
  assert.equal(versionOf(installed), from);
  assert.match(appLog(), /not the version that the feed names/);
  ok('refused after Sparkle accepted it: another version than the feed names');

  // Sparkle's helper ends while the app still looks into the archive: what comes of that look must not stand in the way of the next check.
  const helper = async () => (await run('ps', ['-axo', 'pid=,command='], { maxBuffer: 1 << 26 })).stdout.split('\n').filter((line) => line.includes('/Autoupdate') && line.includes(id)).map((line) => Number(/^\s*(\d+)/.exec(line)[1]));
  await writeFile(report + '.hold', '');
  [feeds, spoil, asked] = [{ beta: feedOf(release()) }, false, []];
  await updates({ press: 'Check Now' });
  await app.until('the helper runs', async () => (await helper()).length);
  // It has unpacked the archive by then and waits for the app's answer.
  await sleep(5000);
  assert.match((await updates()).phase, /^downloading/);
  for (const pid of await helper()) process.kill(pid, 'SIGKILL');
  await app.until('it failed', async () => (await updates()).phase.startsWith('failed'));
  await rm(report + '.hold');
  await sleep(3000);
  assert.match((await updates()).phase, /^failed/);
  ok('the helper of Sparkle was killed during the check of the archive, which is no update');
  await look('the update', { beta: feedOf(release()) }, /^ready/, { downloads: true });
  assert.equal((await updates()).notice, true);
  await app.ask({ cmd: 'edit', append: 'before the update' });
  // While a sheet is open AppKit does not quit, and says so to nobody.
  assert.equal((await app.ask({ cmd: 'menu', path: ['File', 'Revert To', 'Last Opened…'] })).enabled, true);
  await app.until('the question', async () => (await app.document()).sheets.length);
  await updates({ press: 'Restart to Update' });
  await sleep(1000);
  assert.ok(!app.ended && (await updates()).phase.startsWith('ready'));
  await app.ask({ cmd: 'press', title: 'Cancel' });
  await app.until('no question', async () => !(await app.document()).sheets.length);
  ok('Restart to Update did nothing while a question was open');
  const process1 = app.child.pid;
  await updates({ press: 'Restart to Update' });
  for (const end = Date.now() + 40_000; !app.ended;) { assert.ok(Date.now() < end, 'The app did not quit\n' + words()); await sleep(50); }
  assert.equal(app.ended.code, 0);
  let now;
  for (const end = Date.now() + 60_000; ;) {
    now = await says();
    if (now.version === to && now.process !== process1) break;
    assert.ok(Date.now() < end, 'The new version did not open: ' + JSON.stringify(now) + ', on the disk is ' + versionOf(installed));
    await sleep(100);
  }
  assert.deepEqual([await realpath(now.bundle), now.userData], [installed, app.userData]);
  assert.equal(versionOf(installed), to);
  execFileSync('codesign', ['--verify', '--deep', '--strict', installed]);
  assert.match(JSON.parse(await readFile(join(app.book, 'project.json'), 'utf8')).title, /before the update$/);
  const settings = JSON.parse(await readFile(join(app.userData, 'preferences.json'), 'utf8'));
  assert.deepEqual([settings.appearance, settings.updateChannel], ['dark', 'beta']);
  // It keeps the schedule, by which the last look was a moment ago. Asked, it finds that it is the newest.
  assert.equal((await says()).update, 'idle');
  await writeFile(report + '.press', 'Check Now');
  for (const end = Date.now() + 30_000; !(await says()).update.startsWith('current(later: nil)');) { assert.ok(Date.now() < end, JSON.stringify(await says())); await sleep(100); }
  ok(`${from} quit with an unsaved edit in the book, was replaced by ${to} and opened again, with the edit, the settings and the user data`);
  assert.deepEqual(await users(), before, '/Applications/ImageFlow.app is as it was');
} catch (error) {
  console.log('FAIL ' + (error.stack ?? error) + '\n' + (words()));
  process.exitCode = 1;
} finally {
  for (const pid of await left()) try { process.kill(pid, 'SIGKILL'); } catch { /* it has ended */ }
  await app?.stop();
  server.close();
  server.closeAllConnections();
  await run('defaults', ['delete', id]).catch(() => {});
  const library = join(homedir(), 'Library');
  for (const path of ['Caches/' + id, 'HTTPStorages/' + id, 'HTTPStorages/' + id + '.binarycookies', 'Preferences/' + id + '.plist', 'Application Support/' + id, 'Saved Application State/' + id + '.savedState', 'WebKit/' + id]) {
    await rm(join(library, path), { recursive: true, force: true });
  }
  await rm(place, { recursive: true, force: true, maxRetries: 5 });
  // Sparkle opened the app by Launch Services, which would remember it, its helpers and Sparkle's own. It notes some of them a while later, so only two looks in a row without any count.
  const register = '/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister', known = async () =>
    [...(await run(register, ['-dump'], { maxBuffer: 1 << 29 })).stdout.matchAll(/^path: +(.*?)(?: \(0x[0-9a-f]+\))?$/gm)].map(([, path]) => path).filter((path) => path.includes(place + sep) || path.includes(id));
  let clean = 0;
  for (let look = 0; look < 10 && clean < 2; look += 1) {
    const paths = await known();
    clean = paths.length ? 0 : clean + 1;
    for (const path of paths) await run(register, ['-u', path]).catch(() => {});
    await sleep(1500);
  }
  if (clean < 2) { console.log('FAIL Launch Services still knows an app of this check'); process.exitCode = 1; }
}
process.exit();
