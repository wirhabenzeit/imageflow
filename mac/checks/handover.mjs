// The Electron app hands over to the native one: an installed Electron build finds the native app in the native feed (checkUpdateFeed in desktop/update-feed.ts of maintenance/1.1), Squirrel.Mac installs it in its own place, and the watcher that the Electron app leaves behind opens it (desktop/open-after-handover.ts), with the user's data.
// That is the pinned release (scripts/handover-pin.mjs). It takes over what the Electron app left, and then updates itself with Sparkle to the newest one, which HANDOVER.json does not name.
// Squirrel takes only an app with the installed one's bundle ID and team, so this needs a Developer ID (docs/development/native-release.md, What only a signed build proves), and it is
// not one of mac/checks/run.mjs. Both apps have the ID of the upgrade tests of the Electron app and stay in .build/upgrade-test of the bridge's checkout.
// The Electron app is built from its own branch, whose scripts prepare, package and sign it (mac/checks/bridge.mjs): by default in a temporary worktree of origin/maintenance/1.1, with npm ci.
//   APPLE_SIGNING_IDENTITY="Developer ID Application: …" node mac/checks/handover.mjs
//       trusts a certificate for 127.0.0.1 while it runs, for which macOS asks once
//   node mac/checks/handover.mjs --rehearsal
//       signs nothing and trusts nothing: the Electron app takes the native one for downloaded (`handover` of its fixture), and restarts into it as in a real hand-over, but the test puts it in place instead of Squirrel. Everything but the update itself is tried
//   --channel stable|beta    beta if not given. Both have to pass before a pin is moved
//   --bridge-ref REF         another commit, tag or branch to build the Electron app from
//   --bridge PATH            a checkout that is there, in which npm ci and npm run build have run. It stays
// First: npm run build && bash mac/build.sh
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { createHash } from 'node:crypto';
import { constants, createReadStream } from 'node:fs';
import { access, cp, mkdir, readFile, rename, rm, stat, writeFile } from 'node:fs/promises';
import { createServer as createWebServer } from 'node:http';
import { createServer } from 'node:https';
import { homedir } from 'node:os';
import { join, sep } from 'node:path';
import { pathToFileURL } from 'node:url';
import { setTimeout as sleep } from 'node:timers/promises';
import { parseArgs } from 'node:util';
import { chromium } from 'playwright-core';
import { macBuildOptions } from '../../scripts/mac-build-options.mjs';
import { createMacZip } from '../../scripts/mac-release-artifacts.mjs';
import { run } from '../../scripts/verify-mac-signing.mjs';
import { nativeUpdateURL } from '../../src/update-feed.ts';
import { appcast, signAppcast } from '../appcast.mjs';
import { bridgeCheckout } from './bridge.mjs';
import { buildNumber, helperId, helperSuffixes, setKeys, thumbnailExtension, thumbnailExtensionId } from '../identity.mjs';
import { signApp } from '../sign.mjs';
import { signUpdate, throwawayKey } from '../update-key.mjs';

const { values: { rehearsal, channel, bridge: path, 'bridge-ref': ref } } = parseArgs({ options: { rehearsal: { type: 'boolean', default: false }, channel: { type: 'string', default: 'beta' }, bridge: { type: 'string' }, 'bridge-ref': { type: 'string' } } });
if (!['stable', 'beta'].includes(channel)) throw new Error('No channel: ' + channel);
const { identity, keychain } = rehearsal ? {} : macBuildOptions();
if (!rehearsal && !identity) {
  console.error('APPLE_SIGNING_IDENTITY is required: Squirrel installs only an app of the same Developer ID team. Without one, --rehearsal tries everything but the update.');
  process.exit(1);
}
await access('.build/mac/ImageFlow.app');
const bridge = await bridgeCheckout({ path, ref }), ofBridge = (script) => import(pathToFileURL(join(bridge.folder, 'scripts', script)).href);
const { child, planFile, readPlan, work } = await ofBridge('upgrade-fixtures.mjs'), { waitForPage, waitForProject } = await ofBridge('ui-actions.mjs');
const id = 'ch.wirhabenzeit.imageflow.upgrade-test', to = '9.9.10', [from, newest] = channel === 'beta' ? ['9.9.9-beta.1', '9.9.11-beta.1'] : ['9.9.9', '9.9.11'], platform = 'darwin-arm64', heading = 'Kept through the hand-over';
const began = Date.now(), ok = (text) => console.log(`ok   ${text} (${Math.round((Date.now() - began) / 1000)} s)`);
const until = async (what, read, seconds = 120) => {
  let last;
  for (const end = Date.now() + seconds * 1000; Date.now() < end; await sleep(200)) try { const value = await read(); if (value) return value; } catch (error) { last = error; }
  throw new Error('Not within ' + seconds + ' s: ' + what, { cause: last });
};
const infoOf = async (app) => JSON.parse((await run('plutil', ['-convert', 'json', '-o', '-', join(app, 'Contents/Info.plist')])).stdout);
const teamOf = async (app) => /^TeamIdentifier=(.+)$/m.exec((await run('codesign', ['--display', '--verbose=4', app])).stderr)?.[1];
const exists = (path) => access(path).then(() => true, () => false);
const fixtures = (command) => child(['scripts/upgrade-fixtures.mjs', command]);
/** What macOS keeps for the ID: what was there before stays. */
const traces = ['Caches/' + id, 'Caches/' + id + '.ShipIt', 'HTTPStorages/' + id, 'Preferences/' + id + '.plist', 'Application Support/' + id, 'Saved Application State/' + id + '.savedState', 'WebKit/' + id].map((path) => join(homedir(), 'Library', path));
const earlier = new Set();
for (const path of traces) if (await exists(path)) earlier.add(path);
/** What Squirrel's installer says of each installation. One of the user's earlier tests may have left some. */
const shipItLog = join(homedir(), 'Library/Caches', id + '.ShipIt', 'ShipIt_stderr.log');
const logged = await stat(shipItLog).then(({ size }) => size, () => 0);
async function shipItSaid() {
  const bytes = await readFile(shipItLog).catch(() => Buffer.alloc(0));
  return bytes.subarray(bytes.length < logged ? 0 : logged).toString('utf8').trim().split('\n').slice(-40).join('\n');
}

if (work.startsWith('/Volumes/')) console.warn('This checkout is on another volume. If that is a removable one, macOS asks whether the native app may read it, and the test waits for the answer: use a checkout on the internal disk.');
await fixtures('prepare');
const plan = { ...await readPlan(), versions: [from] }, { installed } = plan, state = join(work, 'state.json');
assert.ok(installed.startsWith(work + sep), 'Squirrel replaces the app that runs it, which must be that of the test');
await writeFile(planFile, JSON.stringify(plan, null, 2));
const fixture = join(work, 'fixture-0.json');
await writeFile(fixture, JSON.stringify({ ...JSON.parse(await readFile(fixture, 'utf8')), version: from, ...rehearsal && { handover: to } }));
/** The two native releases: their apps, and the ZIPs that Squirrel and Sparkle get. */
const appOf = (version) => join(work, 'native', version, 'ImageFlow.app'), zipOf = (version) => join(work, version + '.zip');
const key = throwawayKey(), env = { SPARKLE_ED_PRIVATE_KEY: key.privateKey };

/** The development build under the ID of the Electron fixture, which starts itself again as a check when it is opened (mac/Sources/App/UpdateFixture.swift). */
async function makeNative(version) {
  const next = appOf(version);
  await mkdir(join(work, 'native', version), { recursive: true });
  await cp('.build/mac/ImageFlow.app', next, { recursive: true, verbatimSymlinks: true, mode: constants.COPYFILE_FICLONE });
  const versions = { CFBundleShortVersionString: version, CFBundleVersion: buildNumber(version) };
  setKeys(join(next, 'Contents/Info.plist'), { ...versions, CFBundleIdentifier: id, SUPublicEDKey: key.publicKey, NSAppTransportSecurity: { NSAllowsLocalNetworking: true }, LSUIElement: true, CFBundleDocumentTypes: undefined, UTImportedTypeDeclarations: undefined });
  for (const suffix of helperSuffixes) setKeys(join(next, 'Contents/Frameworks/ImageFlow Helper' + suffix + '.app/Contents/Info.plist'), { ...versions, CFBundleIdentifier: helperId(id, suffix) });
  setKeys(join(next, 'Contents', thumbnailExtension, 'Contents/Info.plist'), { ...versions, CFBundleIdentifier: thumbnailExtensionId(id) });
  const home = join(work, 'home');
  await mkdir(home, { recursive: true });
  await writeFile(join(next, 'Contents/Resources/update-fixture.json'), JSON.stringify({ base: web + '/updates/native', state,
    environment: { IMAGEFLOW_TEST_HOME: home, IMAGEFLOW_PREVIEW_CACHE: join(work, 'cache'), IMAGEFLOW_USER_DATA: join(work, 'user') },
    arguments: ['--work', join(work, 'app'), '--user-data', plan.profile, '--copies', work, '--use-mock-keychain', '--disable-background-networking', '--book', plan.book, '-ApplePersistenceIgnoreState', 'YES'] }));
  await signApp(next, { identity, keychain });
  if (!rehearsal || version === newest) await createMacZip(next, zipOf(version));
}

let server, browser, electron, offered, latest;
const requests = [];
/** What Sparkle asks, in both kinds of run: only the pinned release and later ones read this, with the key of this run. A server of its own, as the certificate of the other is for Squirrel. */
const asked = [], sparkle = createWebServer((request, response) => {
  asked.push(request.url);
  if (latest && request.url === `/updates/native/${channel}/darwin-arm64/appcast.xml`) return response.end(latest.feed);
  if (latest && request.url === '/newest.zip') { response.setHeader('Content-Length', latest.size); return createReadStream(zipOf(newest)).pipe(response); }
  response.statusCode = 404;
  response.end();
});
await new Promise((done) => sparkle.listen(0, '127.0.0.1', done));
const web = 'http://127.0.0.1:' + sparkle.address().port;
const serve = async () => {
  server = createServer({ key: await readFile(join(work, 'tls.key')), cert: await readFile(join(work, 'tls.crt')) }, (request, response) => {
    const path = new URL(request.url, plan.baseURL).pathname, json = (value) => { response.setHeader('Content-Type', 'application/json'); response.end(JSON.stringify(value)); };
    requests.push(path);
    const asks = /^\/updates\/(?:native\/)?(stable|beta)\/darwin-arm64\/(?:RELEASES|HANDOVER)\.json$/.exec(path)?.[1];
    if (asks) return json({ schemaVersion: 1, channel: asks, platform, release: path.startsWith('/updates/native/') ? offered : null });
    if (path === new URL(nativeUpdateURL(plan.baseURL + '/native', platform, to)).pathname) return json(offered);
    if (path === '/native.zip') { response.setHeader('Content-Length', offered.size); return createReadStream(zipOf(to)).pipe(response); }
    response.statusCode = 404;
    response.end();
  });
  await new Promise((done, failed) => { server.once('error', failed); server.listen(Number(new URL(plan.baseURL).port), '127.0.0.1', done); });
};
/** Opens the Electron app and its book. */
async function editor() {
  electron = spawn(join(installed, 'Contents/MacOS/ImageFlow'), [], { env: { ...process.env, IMAGEFLOW_HIDE_WINDOW: '1' }, stdio: 'ignore' });
  browser = await until('the Electron app runs', () => chromium.connectOverCDP('http://127.0.0.1:' + plan.debugPort));
  const page = await until('its book is open', () => browser.contexts()[0]?.pages().find((page) => page.url() === 'imageflow://editor/'));
  page.setDefaultTimeout(30_000);
  await waitForPage(page, async (version) => (await window.imageflow?.updateState())?.installedVersion === version, from);
  await page.locator('iframe.canvas-live-frame[data-current][data-ready]').waitFor();
  return page;
}

try {
  await child(['scripts/package-mac.mjs', '--upgrade-fixture', fixture], rehearsal ? { ...process.env, APPLE_SIGNING_IDENTITY: '', APPLE_PROVISIONING_PROFILE: '' } : process.env);
  if (!rehearsal) await child(['scripts/sign-upgrade-fixtures.mjs']);
  for (const version of [to, newest]) await makeNative(version);
  const last = await readFile(zipOf(newest));
  latest = { size: last.length, feed: signAppcast(appcast(channel, { version: newest, build: buildNumber(newest), minimumSystemVersion: '15.0', url: web + '/newest.zip', size: last.length, legacyImport: true,
    edSignature: signUpdate(last, key.publicKey, env) }, { bundleID: id }), key.publicKey, env) };
  await mkdir(join(work, 'Applications'), { recursive: true });
  await rename(join(work, '0/ImageFlow-darwin-arm64/ImageFlow.app'), installed);
  if (!rehearsal) {
    const bytes = await readFile(zipOf(to));
    offered = { version: to, url: new URL('/native.zip', plan.baseURL).href, name: to, notes: '', pub_date: new Date().toISOString(), sha256: createHash('sha256').update(bytes).digest('hex'), size: bytes.length,
      // Squirrel does not read these; the signature only has to look like one.
      build: buildNumber(to), minimumSystemVersion: '15.0', edSignature: Buffer.alloc(64, 7).toString('base64') };
    assert.equal(await teamOf(appOf(to)), await teamOf(installed), 'Both apps are of one team');
    await fixtures('trust');
    await serve();
  }
  ok(`Electron ${from} and the native ${to} and ${newest}, all with the ID ${id}`);

  const page = await editor(), field = page.getByRole('textbox', { name: 'Heading', exact: true });
  await field.fill(heading);
  await field.blur();
  await waitForProject(page, ({ project }) => project.spreads[0].params.heading === heading);
  await page.evaluate((updateChannel) => window.imageflow.updateSettings({ automaticUpdates: false, updateChannel, appearance: 'dark' }), channel);
  if (!rehearsal) await page.evaluate(() => window.imageflow.checkUpdates());
  await until('the update is ready', async () => {
    const now = await page.evaluate(() => window.imageflow.updateState());
    if (now.status === 'error') throw new Error(now.message);
    return now.status === 'ready';
  }, 180);
  if (!rehearsal) assert.ok(requests.includes(`/updates/native/${channel}/darwin-arm64/HANDOVER.json`) && requests.includes('/native.zip'));
  // The app's own quit, its watcher, and Squirrel's quitAndInstall.
  await page.evaluate(() => window.imageflow.restartUpdate()).catch((error) => { if (!/closed|destroyed/i.test(error.message)) throw error; });
  if (rehearsal) {
    await until('the Electron app has quit', () => electron.exitCode !== null || electron.signalCode !== null, 60);
    await rm(installed, { recursive: true });
    await rename(appOf(to), installed);
  }
  const now = await until('the native app runs and has the book', async () => { const now = JSON.parse(await readFile(state, 'utf8')); return now.books.length && now; });
  assert.deepEqual([now.version, now.bundle, now.userData, now.books], [to, installed, plan.profile, [plan.book]]);
  const info = await infoOf(installed);
  assert.deepEqual([info.CFBundleIdentifier, info.CFBundleShortVersionString], [id, to]);
  await run('codesign', ['--verify', '--deep', '--strict', installed]);
  assert.equal(JSON.parse(await readFile(join(plan.book, 'project.json'), 'utf8')).spreads[0].params.heading, heading);
  const settings = JSON.parse(await readFile(join(plan.profile, 'preferences.json'), 'utf8'));
  assert.deepEqual([settings.appearance, settings.automaticUpdates, settings.updateChannel], ['dark', false, channel]);
  ok((rehearsal ? 'rehearsal, installed by the test and opened by the watcher: ' : 'Squirrel installed it and the watcher opened it: ') + 'the native app has the book, its edit, the settings and the user data of the Electron app');

  // It looks for nothing by itself, as the Electron app did not. Asked, it finds the newest release, which no Electron app was told of.
  const says = async () => JSON.parse(await readFile(state, 'utf8')), press = (title) => writeFile(state + '.press', title);
  await until('the import has ended', async () => (await says()).update === 'idle');
  await sleep(3000);
  assert.deepEqual([(await says()).update, asked], ['idle', []]);
  await press('Check Now');
  await until('the newest release is ready', async () => {
    const { update } = await says();
    if (update.startsWith('failed')) throw new Error(update);
    return update.startsWith('ready') && update.includes(newest);
  }, 180);
  await press('Restart to Update');
  const then = await until('the newest release runs and has the book', async () => { const then = await says(); return then.version === newest && then.process !== now.process && then.books.length && then; });
  assert.deepEqual([then.bundle, then.userData, then.books], [installed, plan.profile, [plan.book]]);
  assert.equal((await infoOf(installed)).CFBundleShortVersionString, newest);
  await run('codesign', ['--verify', '--deep', '--strict', installed]);
  assert.equal(JSON.parse(await readFile(join(plan.book, 'project.json'), 'utf8')).spreads[0].params.heading, heading);
  const kept = JSON.parse(await readFile(join(plan.profile, 'preferences.json'), 'utf8'));
  assert.deepEqual([kept.appearance, kept.automaticUpdates, kept.updateChannel], ['dark', false, channel]);
  await press('Check Now');
  await until('it is the newest', async () => (await says()).update.startsWith('current(later: nil)'));
  ok(`${to} updated itself to ${newest} with Sparkle, in the ${channel} channel, and has the same`);
} catch (error) {
  console.error('FAIL ' + (error.stack ?? error) + (error.cause ? '\n' + (error.cause.stack ?? error.cause) : ''));
  if (requests.length) console.error('Asked for: ' + requests.join(', '));
  const said = await shipItSaid();
  if (said) console.error('Squirrel\'s installer said (' + shipItLog + '):\n' + said);
  process.exitCode = 1;
} finally {
  for (const pid of await running()) try { process.kill(pid, 'SIGKILL'); } catch { /* it has ended */ }
  await browser?.close().catch(() => {});
  for (const one of [server, sparkle]) { one?.closeAllConnections(); one?.close(); }
  if (!rehearsal) await fixtures('untrust').catch((error) => { console.error('FAIL The certificate of the test is still trusted: ' + error.message); process.exitCode = 1; });
  const register = '/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister';
  const known = [...(await run(register, ['-dump'], { maxBuffer: 1 << 29 })).stdout.matchAll(/^path: +(.*?)(?: \(0x[0-9a-f]+\))?$/gm)].map(([, path]) => path).filter((path) => path.startsWith(work + sep));
  for (const path of known) await run(register, ['-u', path]).catch(() => {});
  for (const path of traces) if (!earlier.has(path)) await rm(path, { recursive: true, force: true });
  // A development build with a Developer ID is for nobody.
  await rm(work, { recursive: true, force: true, maxRetries: 5 });
  await bridge.remove().catch((error) => { console.error('The bridge\'s checkout is still there: ' + error.message); });
}
async function running() {
  return (await run('ps', ['-axo', 'pid=,command='], { maxBuffer: 1 << 26 })).stdout.split('\n').filter((line) => line.includes(work + sep)).map((line) => Number(/^\s*(\d+)/.exec(line)[1])).filter((pid) => pid !== process.pid);
}
process.exit();
