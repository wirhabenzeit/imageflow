// Sync against the real iCloud, in CloudKit's Development environment, with this Mac's iCloud account: two Macs, as two connections with state of their own, sync generated books.
//   APPLE_PROVISIONING_PROFILE=<Mac Development profile> node mac/checks/icloud.mjs [CLASS…]
// It needs the Apple Development certificate in the keychain (APPLE_SIGNING_IDENTITY if there are several) and that profile, with this Mac in it. Without them it says so and does nothing.
// So it is in neither mac/checks/run.mjs nor CI. There the same tests run over the stand-in (mac/Tests/SyncTests/ICloudTests.swift).
//
// CloudKit only talks to a program with the ID and the entitlements of ImageFlow. This makes one in a temporary folder that loads the bundle of SyncTests, signs it as mac/sign.mjs signs an app
// for development, and starts it with a home folder of its own. What it cannot keep from the real app is in docs/development/icloud-sync-test.md.
//
// Every zone and subscription it makes begins with `check-<time>-<random>-`. They are deleted at the end, also after a failure or Ctrl-C, with those that runs left over an hour ago.
import assert from 'node:assert/strict';
import { execFileSync, spawn } from 'node:child_process';
import { randomBytes } from 'node:crypto';
import { access, cp, mkdir, mkdtemp, readdir, lstat, realpath, rm, writeFile } from 'node:fs/promises';
import { homedir, tmpdir } from 'node:os';
import { join } from 'node:path';
import { createInterface } from 'node:readline';
import { fileURLToPath } from 'node:url';
import { bundleId } from '../../scripts/mac-identity.mjs';
import { findIdentity } from '../../scripts/mac-signing-identity.mjs';
import { embeddedProfile, run, signingCertificate } from '../../scripts/verify-mac-signing.mjs';
import { developmentOptions, developmentProfileProblem, entitlementsOf, signApp, signatureKind } from '../sign.mjs';

const root = fileURLToPath(new URL('../../', import.meta.url)), environment = 'com.apple.developer.icloud-container-environment';
const began = Date.now(), seconds = (since) => ((Date.now() - since) / 1000).toFixed(1) + ' s';
const output = (command, args) => execFileSync(command, args, { encoding: 'utf8', maxBuffer: 1 << 28, stdio: ['ignore', 'pipe', 'pipe'] });
const skip = (why) => { console.log('Skipped, nothing was done: ' + why); process.exit(0); };
const refuse = (why) => { console.error('Not started: ' + why); process.exit(2); };

/** Each of these runs in a process of its own, all at once: mostly they wait for iCloud. `:1/3` is every third test of a class. */
const groups = [['ICloudStoreTests:1/3'], ['ICloudStoreTests:2/3'], ['ICloudStoreTests:3/3'], ['ICloudEngineTests:1/2'], ['ICloudEngineTests:2/2'], ['CloudKitConformanceTests:1/2'], ['CloudKitConformanceTests:2/2'],
  ['ICloudOriginalsTests'], ['ICloudDownloadTests', 'ICloudLibraryTests']];
/** What is timed runs after them, alone. */
const timed = ['ICloudTimingTests'];
const className = (name) => name.split(':')[0], classes = [...new Set([...groups.flat(), ...timed].map(className))];
const given = process.argv.slice(2), unknown = given.filter((name) => !classes.includes(name));
if (unknown.length) refuse('there are no tests ' + unknown.join(', ') + '. There are: ' + classes.join(', '));

// MARK: What it needs

if (process.platform !== 'darwin') skip('this needs a Mac.');
const env = { ...process.env };
if (!env.APPLE_SIGNING_IDENTITY?.trim()) {
  const names = new Set([...output('security', ['find-identity', '-v', '-p', 'codesigning']).matchAll(/"(Apple Development: .*)"$/gm)].map(([, name]) => name));
  if (!names.size) skip('there is no Apple Development certificate in the keychain.');
  if (names.size > 1) skip('there are several Apple Development certificates. Name one in APPLE_SIGNING_IDENTITY.');
  [env.APPLE_SIGNING_IDENTITY] = names;
}
if (!env.APPLE_PROVISIONING_PROFILE?.trim()) skip('APPLE_PROVISIONING_PROFILE does not name the Mac Development provisioning profile.');
let options;
// Refuses every identity but an Apple Development one, so also a Developer ID.
try { options = developmentOptions(env); } catch (error) { refuse(error.message); }
await access(options.provisioningProfile).catch(() => skip('there is no provisioning profile at APPLE_PROVISIONING_PROFILE.'));
// The agents' helpers run from the app's bundle, too, but are not listed as the app.
const isAppRunning = () => output('lsappinfo', ['list']).includes(`bundleID="${bundleId}"`);
if (isAppRunning()) refuse('ImageFlow is running. Quit it first.');

// MARK: What must stay as it is

const library = join(homedir(), 'Library'), cloudKitCache = 'Caches/CloudKit/' + bundleId;
const places = ['Application Support/ImageFlow', 'Application Support/' + bundleId, 'Caches/' + bundleId, cloudKitCache, `Preferences/${bundleId}.plist`, 'Logs/ImageFlow', 'HTTPStorages/' + bundleId,
  `Saved Application State/${bundleId}.savedState`, `Application Support/com.apple.sharedfilelist/com.apple.LSSharedFileList.ApplicationRecentDocuments/${bundleId}.sfl4`];
/** Sizes and times of all that the real app has. Nothing is read. */
async function realPlaces() {
  const found = new Map();
  async function look(path) {
    const info = await lstat(join(library, path)).catch(() => undefined);
    if (!info) return;
    found.set(path, info.size + ' ' + info.mtimeMs);
    if (info.isDirectory()) await Promise.all((await readdir(join(library, path)).catch(() => [])).map((name) => look(join(path, name))));
  }
  await Promise.all(places.map(look));
  return found;
}
const before = await realPlaces();
const lsregister = '/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister';

// MARK: The program

const namespace = `check-${Math.floor(began / 1000)}-${randomBytes(4).toString('hex')}-`;
const work = await realpath(await mkdtemp(join(tmpdir(), 'imageflow-icloud-')));
// Not an .app, which macOS would register with Launch Services as another ImageFlow when it runs.
const bundle = join(work, 'Runner.bundle'), program = join(bundle, 'Contents/MacOS/ImageFlow'), tests = join(work, 'SyncTests.xctest'), home = join(work, 'home'), temporary = join(work, 'tmp');

async function build() {
  const mac = join(root, 'mac');
  try { output('swift', ['build', '--package-path', mac, '--build-tests']); } catch (error) { throw new Error('The tests do not build:\n' + String(error.stdout).slice(-4000)); }
  await cp(join(output('swift', ['build', '--package-path', mac, '--show-bin-path']).trim(), 'SyncTests.xctest'), tests, { recursive: true, verbatimSymlinks: true });
  await Promise.all([join(bundle, 'Contents/MacOS'), join(home, 'Library'), temporary].map((folder) => mkdir(folder, { recursive: true })));
  const xctest = join(output('xcode-select', ['-p']).trim(), 'Platforms/MacOSX.platform/Developer'), frameworks = join(xctest, 'Library/Frameworks'), libraries = join(xctest, 'usr/lib');
  output('swiftc', ['-swift-version', '5', '-F', frameworks, '-I', libraries, '-L', libraries, ...[frameworks, libraries].flatMap((path) => ['-Xlinker', '-rpath', '-Xlinker', path]), join(root, 'mac/checks/icloud/main.swift'), '-o', program]);
  await writeFile(join(bundle, 'Contents/Info.plist'), `<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>CFBundleIdentifier</key><string>${bundleId}</string><key>CFBundleExecutable</key><string>ImageFlow</string><key>CFBundleName</key><string>ImageFlow iCloud check</string><key>CFBundlePackageType</key><string>BNDL</string></dict></plist>
`);
}
async function sign() {
  const waiting = setTimeout(() => console.log('codesign is waiting: macOS may be asking to let it use the key of the certificate.'), 15_000);
  try {
    await signApp(bundle, options);
    output('codesign', ['--force', '--sign', await findIdentity(options.identity, options.keychain), '--timestamp=none', ...(options.keychain ? ['--keychain', options.keychain] : []), tests]);
  } finally { clearTimeout(waiting); }
}
/** From what was signed, not from what was to be. The program looks at its own entitlement once more before it loads anything. */
async function verify() {
  output('codesign', ['--verify', '--strict', bundle]);
  const { stderr } = await run('codesign', ['--display', '--verbose=4', bundle]);
  assert.equal(signatureKind(stderr, true), 'development');
  const entitlements = await entitlementsOf(bundle), team = /^TeamIdentifier=(.+)$/m.exec(stderr)?.[1], profile = await embeddedProfile(bundle);
  assert.equal(entitlements[environment], 'Development', 'The program must be signed for the Development environment.');
  const problem = developmentProfileProblem(profile, entitlements, { team, bundleId, certificate: await signingCertificate(bundle) });
  assert.equal(problem, undefined, problem);
  const device = /Provisioning UDID: (\S+)/.exec(output('system_profiler', ['SPHardwareDataType']))?.[1];
  assert.ok(profile.ProvisionedDevices?.includes(device), 'This Mac is not in the provisioning profile.');
}

/** Those that a signal kills. */
const children = new Set();
let isVerified = false, isStopped = false;
/** Runs the program itself, never by Launch Services. Its lines go to `each`. One that is to be `spared` goes on after Ctrl-C. */
async function start(args, { each, spared = false } = {}) {
  assert.ok(isVerified);
  const child = spawn(program, [tests, namespace, ...args], { cwd: work, stdio: ['ignore', 'pipe', 'pipe'], detached: true, env: { PATH: '/usr/bin:/bin', CFFIXED_USER_HOME: home, HOME: home, TMPDIR: temporary + '/' } });
  if (!spared) children.add(child);
  const said = [];
  for (const stream of [child.stdout, child.stderr]) createInterface({ input: stream }).on('line', (line) => { said.push(line); each?.(line); });
  const code = await new Promise((done) => child.once('close', (code, signal) => done(code ?? signal)));
  children.delete(child);
  return { code, said };
}
const kill = () => { for (const child of children) try { process.kill(-child.pid, 'SIGKILL'); } catch { /* it has ended */ } };

// MARK: The tests

const results = [], notes = [];
const words = (name) => name.replace(/^-\[(?:SyncTests\.)?(\w+?)Tests test(.*)\]$/, (_, group, test) => group.replace('ICloud', '') + ': ' + test.split(/(?<=[a-z0-9])(?=[A-Z])|(?<=[A-Z])(?=[A-Z][a-z])/).join(' ').toLowerCase());
async function runGroup(names) {
  let said = [];
  const { code, said: all } = await start(['run', ...names], { each: (line) => {
    if (line.startsWith('NOTE ')) said.push(line.slice(5));
    if (!line.startsWith('RESULT ')) return;
    const { name, seconds, failures } = JSON.parse(line.slice(7));
    results.push({ name, passed: !failures.length });
    console.log([`${failures.length ? 'FAIL' : 'ok  '} ${seconds.toFixed(1).padStart(5)} s  ${words(name)}`, ...failures.map((text) => '       ! ' + text), ...said.map((text) => '         ' + text)].join('\n'));
    said = [];
  } });
  if (code === 0 || code === 1 || isStopped) return;
  results.push({ name: names.join(), passed: false });
  console.log(`FAIL ${names.join(', ')} ended with ${code}:\n` + all.filter((line) => !/^(RESULT|Test (Suite|Case))/.test(line)).slice(-15).join('\n'));
}

let cleaning;
/** Once, whoever asks for it. */
const cleanUp = () => cleaning ??= (async () => {
  const problems = [];
  if (isVerified) {
    console.log('Deleting what the check made in iCloud…');
    const { said } = await start(['clean'], { spared: true }), line = said.find((line) => line.startsWith('CLEAN '));
    const answer = line ? JSON.parse(line.slice(6)) : undefined;
    if (!answer?.isKnown || answer.left.length) problems.push(`Test data is left in iCloud's Development environment, with names that begin with ${namespace}. The next run deletes it if that is over an hour from now.\n` + (answer ? [...answer.left, ...answer.failures].join('\n') : said.slice(-5).join('\n')));
    else console.log(`Deleted ${answer.zones} zones and ${answer.subscriptions} subscriptions of the check; none is left. Else there is in Development: ${[...answer.otherZones, ...answer.otherSubscriptions].join(', ') || 'nothing'}`);
  }
  await rm(work, { recursive: true, force: true });
  if (output(lsregister, ['-dump']).includes(work)) {
    try { output(lsregister, ['-u', bundle]); } catch { /* looked at next */ }
    problems.push('macOS had registered the program with Launch Services' + (output(lsregister, ['-dump']).includes(work) ? ', and still has it: ' + bundle : '. It is unregistered again.'));
  }
  const after = await realPlaces(), changed = [...new Set([...before.keys(), ...after.keys()])].filter((path) => before.get(path) !== after.get(path));
  // Written by macOS itself (cloudd), by the ID of the program, wherever that has its home. It has a folder for each environment.
  const caches = new Set(changed.filter((path) => path.startsWith(cloudKitCache + '/')).map((path) => path.slice(cloudKitCache.length + 1).split('/')[0]));
  const others = changed.filter((path) => path !== cloudKitCache && !path.startsWith(cloudKitCache + '/'));
  if (caches.size > 1) problems.push('CloudKit wrote into more than one of its caches of ImageFlow: ' + [...caches].join(', '));
  if (others.length) problems.push('Files of the real ImageFlow changed meanwhile' + (isAppRunning() ? ', which was started' : '') + ':\n' + others.slice(0, 20).join('\n'));
  else console.log(`Nothing of the real ImageFlow changed${caches.size ? ', but for CloudKit\'s own cache of Development: ~/Library/' + cloudKitCache + '/' + [...caches][0].slice(0, 8) + '…' : ''}`);
  return problems;
})();

for (const signal of ['SIGINT', 'SIGTERM', 'SIGHUP']) process.on(signal, async () => {
  if (isStopped) return;
  isStopped = true;
  console.log('\nStopped. Cleaning up…');
  kill();
  try { (await cleanUp()).forEach((problem) => console.error(problem)); } finally { process.exit(130); }
});

let failure, problems = [];
try {
  await build();
  await sign();
  await verify();
  isVerified = !isStopped;
  console.log(`Built, signed and verified in ${seconds(began)}: Apple Development, iCloud's Development environment. Zones: ${namespace}…`);
  const start = Date.now();
  await Promise.all(groups.map((names) => names.filter((name) => !given.length || given.includes(className(name)))).filter((names) => names.length).map(runGroup));
  if (!isStopped && (!given.length || given.includes(timed[0]))) await runGroup(timed);
  if (!isStopped) console.log(`${results.filter(({ passed }) => passed).length} of ${results.length} passed in ${seconds(start)}`);
} catch (error) { failure = error; }
if (isStopped) await new Promise(() => {});
problems = await cleanUp();
if (failure) console.error(failure);
for (const problem of problems) console.error('PROBLEM ' + problem);
process.exit(failure || problems.length || !results.length || results.some(({ passed }) => !passed) ? 1 : 0);
