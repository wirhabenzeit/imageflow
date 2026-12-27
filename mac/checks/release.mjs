// The app as users get it: `mac/build.sh --release`, signed ad hoc with the hardened runtime and the entitlements of mac/entitlements (mac/sign.mjs).
//
// 1. The bundle: its ID, versions, icons and documents, and nothing in the program of what only checks may do.
// 2. It runs, is given all that a check would give it, and takes none of it: no command, no folder, no switch of Chromium. The editor draws a sheet, and the agent helper answers and
//    has the book checked, for which the template is compiled, its types are checked and its sheets are drawn.
// 3. Nobody can tell a release build to export, so a development build signed in the same way opens a book and exports a proof.
//
// What is launched is a copy with an ID of its own, which owns no documents: with ImageFlow's, macOS might take it for the installed app. It has a home folder of its own, too.
// Usage: npm run build && bash mac/build.sh && node mac/checks/release.mjs
//        node mac/checks/release.mjs --built        with the release build that is there
//        node mac/checks/release.mjs --signed APP   1 and 2 with this app as it is, for one that is signed with a Developer ID, on a Mac without the user's ImageFlow (CI)
import assert from 'node:assert/strict';
import { execFileSync, spawn } from 'node:child_process';
import { constants } from 'node:fs';
import { cp, mkdir, mkdtemp, readdir, readFile, realpath, rm, stat, writeFile } from 'node:fs/promises';
import { createRequire } from 'node:module';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { setTimeout as sleep } from 'node:timers/promises';
import { Client } from '@modelcontextprotocol/client';
import { StdioClientTransport } from '@modelcontextprotocol/client/stdio';
import { bundleId, copyright, iconFiles } from '../../scripts/mac-identity.mjs';
import { buildNumber, helperId, helperSuffixes, setKeys } from '../identity.mjs';
import { throwawayKey } from '../update-key.mjs';
import { developmentDocuments, printReport, releaseApp, signApp, verifyApp } from '../sign.mjs';
import { withApp } from './document-app.mjs';

const signed = process.argv[2] === '--signed' ? resolve(process.argv[3]) : undefined;
const testId = bundleId + '.release-check';
const { version } = JSON.parse(await readFile('package.json', 'utf8'));
const plist = (file) => JSON.parse(execFileSync('plutil', ['-convert', 'json', '-o', '-', file], { encoding: 'utf8' }));
const work = await realpath(await mkdtemp(join(tmpdir(), 'imageflow-release-')));
const there = (path) => stat(path).then(() => true, () => false);
const running = new Set();

/** A copy that macOS takes for neither ImageFlow nor a development build, signed again. */
async function rehearsal(source, name, opensNone = false) {
  const app = join(work, name, 'ImageFlow.app');
  await mkdir(join(work, name));
  await cp(source, app, { recursive: true, verbatimSymlinks: true, mode: constants.COPYFILE_FICLONE });
  const { CFBundleDocumentTypes, UTImportedTypeDeclarations } = plist('mac/Info.plist');
  // One for each: a release build does not start beside another app with its ID.
  const id = testId + '.' + name;
  setKeys(join(app, 'Contents/Info.plist'), { CFBundleIdentifier: id, CFBundleDocumentTypes, UTImportedTypeDeclarations, UTExportedTypeDeclarations: undefined, LSUIElement: true,
    ...opensNone ? developmentDocuments({ UTImportedTypeDeclarations }) : {} });
  for (const suffix of helperSuffixes) setKeys(join(app, 'Contents/Frameworks/ImageFlow Helper' + suffix + '.app/Contents/Info.plist'), { CFBundleIdentifier: helperId(id, suffix) });
  await signApp(app);
  return app;
}

async function inspect(app) {
  // iCloud is claimed as the Electron app claims it: by a wrong ID the app would be killed at launch, or see another container. The app itself compiles nothing at run time.
  const { 'com.apple.security.cs.allow-jit': _, ...electron } = plist('resources/entitlements.icloud.mac.plist');
  assert.deepEqual(plist('mac/entitlements/app.icloud.plist'), electron);
  const info = plist(join(app, 'Contents/Info.plist'));
  assert.deepEqual([info.CFBundleIdentifier, info.CFBundleShortVersionString, info.CFBundleVersion, info.NSHumanReadableCopyright, info.LSApplicationCategoryType, info.LSMinimumSystemVersion],
    [bundleId, version, buildNumber(version), copyright, 'public.app-category.photography', '15.0']);
  assert.deepEqual(info.CFBundleDocumentTypes.map((type) => [type.LSItemContentTypes[0], type.LSHandlerRank, type.CFBundleTypeIconFile]),
    [[bundleId + '.book', 'Owner', 'ImageFlowBook.icns'], [bundleId + '.template', 'Owner', 'ImageFlowTemplate.icns']]);
  assert.deepEqual(info.UTExportedTypeDeclarations.map((type) => type.UTTypeIdentifier), [bundleId + '.book', bundleId + '.template']);
  assert.equal(info.UTImportedTypeDeclarations, undefined);
  for (const file of iconFiles) assert.ok(await there(join(app, 'Contents/Resources', file)), file);
  for (const suffix of helperSuffixes) {
    const helper = plist(join(app, 'Contents/Frameworks/ImageFlow Helper' + suffix + '.app/Contents/Info.plist'));
    assert.deepEqual([helper.CFBundleIdentifier, helper.CFBundleVersion], [helperId(bundleId, suffix), buildNumber(version)]);
  }
  const program = join(app, 'Contents/MacOS/ImageFlow'), read = (tool, ...args) => execFileSync(tool, [...args, program], { encoding: 'utf8', maxBuffer: 1 << 29 });
  const names = read('nm').split('\n'), words = read('strings', '-a').split('\n');
  assert.ok(names.some((name) => name.includes('BookWindowController')), 'the program has its symbols');
  assert.deepEqual(names.filter((name) => /TestControl|FakePhotosLibrary|UpdateFixture/.test(name)), [], 'the code that only checks use');
  for (const word of ['TEST ', 'hiddenPages', 'Editing the book in place', 'IMAGEFLOW_OSR_SOFTWARE']) assert.ok(!words.includes(word), 'The program has “' + word + '”');
  // The feed of the updates is a constant of the release build, and of no other.
  const feed = 'https://imageflow.uk/updates/native', development = resolve('.build/mac/ImageFlow.app/Contents/MacOS/ImageFlow');
  assert.ok(words.includes(feed), 'The program does not have the address of its updates');
  if (!signed) assert.ok(!execFileSync('strings', ['-a', development], { encoding: 'utf8', maxBuffer: 1 << 29 }).includes('imageflow.uk/updates'), 'A development build has the address of the real updates');
  console.log('ok   ' + info.CFBundleIdentifier + ' ' + version + ' (' + info.CFBundleVersion + '), owner of its documents, without the code of checks');
}

async function until(what, read, seconds, log = () => '') {
  for (const end = Date.now() + seconds * 1000; ;) {
    const value = await read();
    if (value) return value;
    if (Date.now() > end) throw new Error('Not within ' + seconds + ' s: ' + what + '\n' + log().slice(-3000));
    await sleep(100);
  }
}

/** Starts the release build with the arguments and variables of a check. */
async function runRelease(app) {
  const place = join(work, 'run'), home = join(place, 'home'), userData = join(place, 'data'), book = join(place, 'Release.imageflow'), untouched = join(place, 'untouched'), netLog = join(untouched, 'net.json');
  for (const folder of [home, userData, untouched]) await mkdir(folder, { recursive: true });
  await cp('sample/starter', book, { recursive: true, filter: (path) => !path.endsWith('node_modules') });
  await cp('sample/shared/photos', join(book, 'photos'), { recursive: true });
  await writeFile(join(userData, 'native-settings.json'), JSON.stringify({ agentAccess: true }));
  const names = Object.fromEntries(['PREVIEW_CACHE', 'DRAFT_STORE', 'USER_DATA', 'TEST_HOME', 'TEST_TRASH', 'TEST_PROBE', 'FAKE_PHOTOS'].map((name) => ['IMAGEFLOW_' + name, join(untouched, name)]));
  const child = spawn(join(app, 'Contents/MacOS/ImageFlow'), ['--user-data', userData, '--book', book, ...['--work', '--settings', '--state', '--copies'].flatMap((name) => [name, join(untouched, name.slice(2))]),
    '--log-net-log=' + netLog, '-ApplePersistenceIgnoreState', 'YES'],
  { env: { ...process.env, ...names, HOME: home, CFFIXED_USER_HOME: home, IMAGEFLOW_TEST_CONTROL: '1' }, stdio: ['pipe', 'ignore', 'pipe'] });
  running.add(child);
  let log = '', ended;
  child.stderr.on('data', (data) => { log += data; });
  child.stdin.on('error', () => {});
  child.on('exit', (code, signal) => { ended = { code, signal }; running.delete(child); });
  const step = (what, read, seconds) => until(what, () => { assert.ok(!ended, 'The app ended: ' + JSON.stringify(ended) + '\n' + log.slice(-3000)); return read(); }, seconds, () => log);
  child.stdin.write(JSON.stringify({ cmd: 'state', id: 1 }) + '\n' + JSON.stringify({ cmd: 'quit', id: 2 }) + '\n');
  await step('the editor has drawn a sheet', () => /^Launch: live sheet at/m.test(log), 120);

  const connection = join(userData, 'mcp-connection.json');
  await step('the app listens to agents', () => there(connection), 20);
  const client = new Client({ name: 'Release check', version: '1.0.0' });
  await client.connect(new StdioClientTransport({ command: join(app, 'Contents/Helpers/imageflow-mcp'), args: ['--connection', connection], env: { HOME: home }, stderr: 'ignore' }));
  try {
    const call = async (name, args) => {
      const answer = await client.callTool({ name, arguments: args }, { timeout: 120_000 });
      assert.notEqual(answer.isError, true, JSON.stringify(answer).slice(0, 1000));
      return answer;
    };
    const [project] = (await call('list_books', {})).structuredContent.projects;
    const spread = JSON.parse(await readFile(join(book, 'project.json'), 'utf8')).spreads[0].id;
    const checked = await call('check_book', { project: project.project, typescript: true, preview: { target: { spread } } }), { checks } = checked.structuredContent;
    assert.ok(checked.content.some((part) => part.type === 'image' && part.data.length > 10_000), 'a picture of the spread');
    assert.deepEqual([checks.bundle, checks.declarations, checks.layout, checks.typescript], ['passed', 'passed', 'completed', 'passed'], JSON.stringify(checked.structuredContent).slice(0, 1500));
  } finally { await client.close(); }
  assert.ok(!/^TEST /m.test(log), 'the app answers no test command');
  assert.equal(ended, undefined, 'and does not quit on one');
  assert.deepEqual(await readdir(untouched), [], 'no folder of a check is used, and no switch of Chromium');
  assert.ok((await readdir(userData)).length > 1);
  assert.ok(await there(join(home, 'Library/Caches', plist(join(app, 'Contents/Info.plist')).CFBundleIdentifier)), 'its caches are where a user has them');
  child.kill('SIGKILL');
  console.log('ok   the release build under the hardened runtime: ' + /^Launch: live sheet at .*$/m.exec(log)[0] + '; the agent helper answers, esbuild, tsc and Chromium work, and test commands do nothing');
}

try {
  // With a throwaway key for updates: the owner's is needed only for a release that goes out.
  if (!signed && !process.argv.includes('--built')) execFileSync('bash', ['mac/build.sh', '--release'], { stdio: ['ignore', 'ignore', 'inherit'], env: { ...process.env, SPARKLE_ED_PUBLIC_KEY: throwawayKey().publicKey } });
  await inspect(signed ?? releaseApp);
  if (signed) {
    printReport(signed, await verifyApp(signed));
    await runRelease(signed);
  } else {
    const [app, checkable] = await Promise.all([rehearsal(releaseApp, 'release'), rehearsal(resolve('.build/mac/ImageFlow.app'), 'development', true)]);
    printReport(app, await verifyApp(app));
    // Both have started before one fails: neither is left running.
    const results = await Promise.allSettled([runRelease(app), withApp({ bundle: checkable }, async ({ book, ask, request, until: wait, settled, quit, log }) => {
      await settled();
      // It names no documents, as one that is signed for testing iCloud (mac/sign.mjs --development).
      const items = (await ask({ cmd: 'menus' })).menus.find(({ title }) => title === 'File').items;
      assert.equal(items.find(({ title }) => title === 'Open…').enabled, true, 'File › Open works without document types');
      const state = () => request({ cmd: 'export', op: 'state' }), proof = join(resolve(book, '../../..'), 'proof.pdf');
      await wait('what can be exported', state, (now) => now.canProof);
      await request({ cmd: 'export', op: 'run', surface: 'proof', path: proof });
      const { outcome } = await wait('the export', state, (now) => !now.exporting && now.outcome, 120_000);
      assert.equal(outcome, 'saved:' + proof, log().slice(-2000));
      const { PDFDocument } = createRequire(resolve('package.json'))('pdf-lib'), pages = (await PDFDocument.load(await readFile(proof))).getPageCount();
      assert.ok(pages > 1);
      console.log('ok   a development build signed in the same way: without document types it opens a book, and File › Open is there; the sheets are drawn, and a proof of ' + pages + ' pages is exported');
      await quit();
    })]);
    for (const { reason } of results) if (reason) throw reason;
  }
} finally {
  for (const child of running) child.kill('SIGKILL');
  await rm(work, { recursive: true, force: true, maxRetries: 5 });
}
process.exit(0);
