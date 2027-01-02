// The app as users get it: `mac/build.sh --release`, signed ad hoc with the hardened runtime and the entitlements of mac/entitlements (mac/sign.mjs).
//
// 1. The bundle: its ID, versions, icons and documents, nothing in the program of what only checks may do, and beside it the debug information of the app, Chromium's helpers
//    and the extension that draws the covers of books for the Finder.
// 2. It runs, is given all that a check would give it, and takes none of it: no command, no folder, no switch of Chromium. The editor draws a sheet, and the agent helper answers and
//    has the book checked, for which the template is compiled, its types are checked and its sheets are drawn.
// 3. Nobody can tell a release build to export, so a development build signed in the same way opens a book and exports a proof.
//
// What is launched is a copy with an ID of its own, which owns no documents: with ImageFlow's, macOS might take it for the installed app. It has a home folder of its own, too.
// Usage: npm run build && bash mac/build.sh && node mac/checks/release.mjs
//        node mac/checks/release.mjs --built [APP]  with the release build that is there, or another one with its debug information beside it, as mac/checks/archive.mjs leaves that of an
//                                                   archive. One of a rehearsal needs its SPARKLE_ED_PUBLIC_KEY here too, as --signed does
//        node mac/checks/release.mjs --signed APP   1 and 2 with this app as it is, for one that is signed with a Developer ID, on a Mac without the user's ImageFlow (CI).
//                                                   Needs no npm package: the job that signs installs none
import assert from 'node:assert/strict';
import { execFileSync, spawn } from 'node:child_process';
import { constants } from 'node:fs';
import { cp, mkdir, mkdtemp, readdir, readFile, realpath, rm, stat, writeFile } from 'node:fs/promises';
import { homedir, tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { createInterface } from 'node:readline';
import { setTimeout as sleep } from 'node:timers/promises';
import { buildNumber, bundleId, copyright, helperId, helperSuffixes, iconFiles, identity, setKeys, thumbnailExtension, thumbnailExtensionId } from '../identity.mjs';
import { throwawayKey, updatePublicKey } from '../update-key.mjs';
import { developmentDocuments, entitlementFile, expectedEntitlements, printReport, releaseApp, signApp, verifyApp, webFiles } from '../sign.mjs';
import { builtWith, pinned } from '../../scripts/select-xcode.mjs';
import { withApp } from './document-app.mjs';

const signed = process.argv[2] === '--signed' ? resolve(process.argv[3]) : undefined;
const given = process.argv[2] === '--built' && process.argv[3] ? resolve(process.argv[3]) : releaseApp;
const testId = bundleId + '.release-check';
const { version } = JSON.parse(await readFile('package.json', 'utf8'));
const plist = (file) => JSON.parse(execFileSync('plutil', ['-convert', 'json', '-o', '-', file], { encoding: 'utf8' }));
const work = await realpath(await mkdtemp(join(tmpdir(), 'imageflow-release-')));
/** As macOS reads the PDF. */
const pageCount = (file) => Number(execFileSync('osascript', ['-l', 'JavaScript', '-e', "ObjC.import('PDFKit'); function run([file]) { return $.PDFDocument.alloc.initWithURL($.NSURL.fileURLWithPath(file)).pageCount; }", file], { encoding: 'utf8' }));
const there = (path) => stat(path).then(() => true, () => false);
const running = new Set();

/** A copy that macOS takes for neither ImageFlow nor a development build, signed again. */
async function rehearsal(source, name, opensNone = false, { uiElement = true } = {}) {
  const app = join(work, name, 'ImageFlow.app');
  await mkdir(join(work, name));
  await cp(source, app, { recursive: true, verbatimSymlinks: true, mode: constants.COPYFILE_FICLONE });
  const { CFBundleDocumentTypes, UTImportedTypeDeclarations } = identity('development', version);
  // One for each: a release build does not start beside another app with its ID.
  const id = testId + '.' + name;
  setKeys(join(app, 'Contents/Info.plist'), { CFBundleIdentifier: id, CFBundleDocumentTypes, UTImportedTypeDeclarations, UTExportedTypeDeclarations: undefined, ...(uiElement ? { LSUIElement: true } : {}),
    ...opensNone ? developmentDocuments({ UTImportedTypeDeclarations }) : {} });
  for (const suffix of helperSuffixes) setKeys(join(app, 'Contents/Frameworks/ImageFlow Helper' + suffix + '.app/Contents/Info.plist'), { CFBundleIdentifier: helperId(id, suffix) });
  setKeys(join(app, 'Contents', thumbnailExtension, 'Contents/Info.plist'), { CFBundleIdentifier: thumbnailExtensionId(id) });
  await signApp(app);
  return app;
}

/** `key`: the public key of the updates that the app was built with. */
async function inspect(app, key) {
  // Also those that this app, signed ad hoc, does not get: iCloud's.
  for (const name of Object.keys(expectedEntitlements)) await entitlementFile(name);
  const info = plist(join(app, 'Contents/Info.plist'));
  assert.deepEqual([info.CFBundleIdentifier, info.CFBundleShortVersionString, info.CFBundleVersion, info.NSHumanReadableCopyright, info.LSApplicationCategoryType, info.LSMinimumSystemVersion],
    [bundleId, version, buildNumber(version), copyright, 'public.app-category.photography', '15.0']);
  // By the Xcode of mac/xcode.json, which a developer's Mac need not have: what users get is built on a hosted one.
  if (process.env.GITHUB_ACTIONS) {
    const { DTXcode, DTXcodeBuild, DTSDKName } = info;
    assert.deepEqual({ DTXcode, DTXcodeBuild, DTSDKName }, builtWith(pinned), 'The app was built with another Xcode or SDK than mac/xcode.json names');
  }
  assert.deepEqual(info.CFBundleDocumentTypes.map((type) => [type.LSItemContentTypes[0], type.LSHandlerRank, type.CFBundleTypeIconFile]),
    [[bundleId + '.book', 'Owner', 'ImageFlowBook.icns'], [bundleId + '.template', 'Owner', 'ImageFlowTemplate.icns']]);
  assert.deepEqual(info.UTExportedTypeDeclarations.map((type) => type.UTTypeIdentifier), [bundleId + '.book', bundleId + '.template']);
  assert.equal(info.UTImportedTypeDeclarations, undefined);
  assert.equal(info.SUPublicEDKey, key, 'The key of the updates is not the one that this build was given');
  for (const file of iconFiles) assert.ok(await there(join(app, 'Contents/Resources', file)), file);
  // Squirrel takes the quarantine off every file of an update, and gives the update up at one it cannot write (the hand-over from the Electron app).
  assert.equal(execFileSync('find', [app, '!', '-perm', '-u+w'], { encoding: 'utf8' }), '', 'every file of the app can be written by its owner');
  for (const suffix of helperSuffixes) {
    const helper = plist(join(app, 'Contents/Frameworks/ImageFlow Helper' + suffix + '.app/Contents/Info.plist'));
    assert.deepEqual([helper.CFBundleIdentifier, helper.CFBundleVersion], [helperId(bundleId, suffix), buildNumber(version)]);
  }
  const extension = join(app, 'Contents', thumbnailExtension), about = plist(join(extension, 'Contents/Info.plist'));
  assert.deepEqual([about.CFBundleIdentifier, about.CFBundleShortVersionString, about.CFBundleVersion, about.LSMinimumSystemVersion], [thumbnailExtensionId(bundleId), version, buildNumber(version), '15.0']);
  assert.deepEqual([about.NSExtension.NSExtensionPointIdentifier, about.NSExtension.NSExtensionPrincipalClass], ['com.apple.quicklook.thumbnail', 'ImageFlowThumbnail.ThumbnailProvider']);
  assert.ok(about.NSExtension.NSExtensionAttributes.QLSupportedContentTypes.includes(bundleId + '.book'), 'The extension draws no covers of books');
  const extensionProgram = join(extension, 'Contents/MacOS/ImageFlowThumbnail');
  const extensionSymbols = execFileSync('xcrun', ['swift-demangle'], { input: execFileSync('nm', [extensionProgram], { encoding: 'utf8', maxBuffer: 1 << 24 }), encoding: 'utf8', maxBuffer: 1 << 24 });
  assert.match(extensionSymbols, /ImageFlowThumbnail\.ThumbnailProvider\.provideThumbnail/, 'The thumbnail extension binary lacks ThumbnailProvider.provideThumbnail');
  const extensionLibs = execFileSync('otool', ['-L', extensionProgram], { encoding: 'utf8' });
  assert.match(extensionLibs, /QuickLookThumbnailing\.framework/, 'The thumbnail extension must link QuickLookThumbnailing');
  assert.doesNotMatch(extensionLibs, /Chromium|Sparkle/, 'The thumbnail extension must not link Chromium or Sparkle');
  const program = join(app, 'Contents/MacOS/ImageFlow'), read = (tool, ...args) => execFileSync(tool, [...args, program], { encoding: 'utf8', maxBuffer: 1 << 29 });
  const names = read('nm').split('\n'), words = read('strings', '-a').split('\n');
  assert.ok(names.some((name) => name.includes('BookWindowController')), 'the program has its symbols');
  assert.deepEqual(names.filter((name) => /TestControl|FakePhotosLibrary|UpdateFixture|QuietChecks|CheckRecord|TestPages|TestFolder/.test(name)), [], 'the code that only checks use');
  for (const word of ['TEST ', 'hiddenPages', 'Editing the book in place']) assert.ok(!words.includes(word), 'The program has “' + word + '”');
  // All that the app reads of the variables of checks: whether one started it, which keeps it off the user's folders (AppRun.swift), and what the package's own tests set, which are no app.
  const variables = new Set(words.flatMap((word) => word.match(/\bIMAGEFLOW_[A-Z_]+/g) ?? []));
  for (const known of ['IMAGEFLOW_TEST_CONTROL', 'IMAGEFLOW_FULL_TESTS']) variables.delete(known);
  assert.deepEqual([...variables], [], 'the variables of checks');
  // The feed of the updates is a constant of the release build, and of no other.
  const feed = 'https://imageflow.uk/updates/native', development = resolve('.build/mac/ImageFlow.app/Contents/MacOS/ImageFlow');
  assert.ok(words.includes(feed), 'The program does not have the address of its updates');
  if (!signed) assert.ok(!execFileSync('strings', ['-a', development], { encoding: 'utf8', maxBuffer: 1 << 29 }).includes('imageflow.uk/updates'), 'A development build has the address of the real updates');
  // The page of the sheet has no handle for checks either (mac/web/sheet/testHook.ts), and a development build has it, so the search is for the right name.
  const hook = '__imageflowSheetTest', page = async (bundle) => (await Promise.all((await webFiles(bundle)).map((name) => readFile(join(bundle, name), 'utf8')))).join('\n');
  assert.ok(!(await page(app)).includes(hook), 'The pages have “' + hook + '”');
  if (!signed) assert.ok((await page(resolve('.build/mac/ImageFlow.app'))).includes(hook), 'The pages of a development build do not have “' + hook + '”');
  // A crash report names a program by its UUID, and is read with the debug information that has the same one. The job that signs a release checks only the app.
  if (!signed) {
    const uuids = (path) => [...execFileSync('xcrun', ['dwarfdump', '--uuid', path], { encoding: 'utf8' }).matchAll(/^UUID: (\S+ \S+)/gm)].map((match) => match[1]);
    const same = (path, symbols) => { const own = uuids(path); assert.equal(own.length, 1, path); assert.deepEqual(uuids(symbols), own, 'The debug information is of another build: ' + symbols); };
    same(program, app + '.dSYM');
    const symbols = join(dirname(app), 'ImageFlow Helper.dSYM');
    for (const suffix of helperSuffixes) same(join(app, 'Contents/Frameworks/ImageFlow Helper' + suffix + '.app/Contents/MacOS/ImageFlow Helper' + suffix), symbols);
    assert.match(execFileSync('xcrun', ['dwarfdump', '--name', 'EnterSandbox', symbols], { encoding: 'utf8' }), /Helper\.mm/, 'The debug information of the helpers has no files and lines');
    same(join(extension, 'Contents/MacOS/ImageFlowThumbnail'), join(dirname(app), 'ImageFlowThumbnail.appex.dSYM'));
  }
  console.log('ok   ' + info.CFBundleIdentifier + ' ' + version + ' (' + info.CFBundleVersion + '), owner of its documents, without the code of checks' + (signed ? '' : ', and the debug information is of its programs'));
}

async function until(what, read, seconds, log = () => '') {
  for (const end = Date.now() + seconds * 1000; ;) {
    const value = await read();
    if (value) return value;
    if (Date.now() > end) throw new Error('Not within ' + seconds + ' s: ' + what + '\n' + log().slice(-3000));
    await sleep(100);
  }
}

/** Speaks MCP with the agent helper, one JSON message a line, as agents do. Without the MCP SDK, which the other checks use, as this one runs where no package is installed. */
async function agent(command, args, env) {
  const helper = spawn(command, args, { env, stdio: ['pipe', 'pipe', 'ignore'] }), waiting = new Map();
  running.add(helper);
  let last = 0, gone;
  const end = (why) => { gone ??= new Error('The agent helper ' + why); for (const { reject } of waiting.values()) reject(gone); waiting.clear(); };
  helper.on('error', (error) => end('did not start: ' + error.message));
  helper.on('exit', (code, signal) => { running.delete(helper); end('ended with ' + (signal ?? code)); });
  helper.stdin.on('error', () => {});
  createInterface({ input: helper.stdout }).on('line', (line) => {
    const { id, method, result, error } = JSON.parse(line), one = method ? undefined : waiting.get(id);
    if (!one) return;
    waiting.delete(id);
    if (error) one.reject(new Error(JSON.stringify(error))); else one.resolve(result);
  });
  const send = (message) => helper.stdin.write(JSON.stringify({ jsonrpc: '2.0', ...message }) + '\n');
  const ask = async (method, params, seconds = 120) => {
    if (gone) throw gone;
    const id = ++last, timer = setTimeout(() => { waiting.get(id)?.reject(new Error('No answer to ' + method + ' within ' + seconds + ' s')); waiting.delete(id); }, seconds * 1000);
    try { return await new Promise((resolve, reject) => { waiting.set(id, { resolve, reject }); send({ id, method, params }); }); } finally { clearTimeout(timer); }
  };
  await ask('initialize', { protocolVersion: '2025-06-18', capabilities: {}, clientInfo: { name: 'Release check', version: '1.0.0' } });
  send({ method: 'notifications/initialized' });
  return { ask, close: () => helper.kill() };
}

/** Starts the release build with the arguments and variables of a check. */
async function runRelease(app) {
  const place = join(work, 'run'), home = join(place, 'home'), userData = join(place, 'data'), book = join(place, 'Release.imageflow'), untouched = join(place, 'untouched'), netLog = join(untouched, 'net.json');
  for (const folder of [home, userData, untouched]) await mkdir(folder, { recursive: true });
  await cp('sample/starter', book, { recursive: true, filter: (path) => !path.endsWith('node_modules') });
  await cp('sample/shared/photos', join(book, 'photos'), { recursive: true });
  await writeFile(join(userData, 'preferences.json'), JSON.stringify({ agentAccess: true }));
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
  const client = await agent(join(app, 'Contents/Helpers/imageflow-mcp'), ['--connection', connection], { PATH: process.env.PATH, HOME: home });
  try {
    const call = async (name, args) => {
      const answer = await client.ask('tools/call', { name, arguments: args });
      assert.notEqual(answer.isError, true, JSON.stringify(answer).slice(0, 1000));
      return answer;
    };
    const [project] = (await call('list_books', {})).structuredContent.projects;
    const spread = JSON.parse(await readFile(join(book, 'project.json'), 'utf8')).spreads[0].id;
    const checked = await call('check_book', { project: project.project, typescript: true, preview: { target: { spread } } }), { checks } = checked.structuredContent;
    assert.ok(checked.content.some((part) => part.type === 'image' && part.data.length > 10_000), 'a picture of the spread');
    assert.deepEqual([checks.bundle, checks.declarations, checks.layout, checks.typescript], ['passed', 'passed', 'completed', 'passed'], JSON.stringify(checked.structuredContent).slice(0, 1500));
  } finally { client.close(); }
  assert.ok(!/^TEST /m.test(log), 'the app answers no test command');
  assert.equal(ended, undefined, 'and does not quit on one');
  assert.deepEqual(await readdir(untouched), [], 'no folder of a check is used, and no switch of Chromium');
  assert.ok((await readdir(userData)).length > 1);
  assert.ok(await there(join(home, 'Library/Caches', plist(join(app, 'Contents/Info.plist')).CFBundleIdentifier)), 'its caches are where a user has them');
  child.kill('SIGKILL');
  console.log('ok   the release build under the hardened runtime: ' + /^Launch: live sheet at .*$/m.exec(log)[0] + '; the agent helper answers, esbuild, tsc and Chromium work, and test commands do nothing');
}

/** Genuine quit-and-relaunch window restoration cycle on a rehearsal release build in an isolated HOME, plus verifying --user-data never reopens the user's books. */
async function runRestoration(app) {
  const place = join(work, 'restore'), home = join(place, 'home'), userData = join(home, 'Library/Application Support/ImageFlow');
  const otherProfile = join(place, 'other-profile'), book = join(place, 'Restored.imageflow');
  const id = plist(join(app, 'Contents/Info.plist')).CFBundleIdentifier;
  const hostTraces = [join(homedir(), 'Library/Saved Application State', id + '.savedState'), join(homedir(), 'Library/Preferences', id + '.plist'), join(homedir(), 'Library/Caches', id)];
  for (const folder of [home, userData, otherProfile]) await mkdir(folder, { recursive: true });
  await cp('sample/starter', book, { recursive: true, filter: (path) => !path.endsWith('node_modules') });
  await cp('sample/shared/photos', join(book, 'photos'), { recursive: true });
  for (const folder of [userData, otherProfile]) await writeFile(join(folder, 'preferences.json'), JSON.stringify({ agentAccess: true }));

  const start = (args) => {
    const child = spawn(join(app, 'Contents/MacOS/ImageFlow'), ['-NSQuitAlwaysKeepsWindows', 'YES', ...args], { env: { ...process.env, HOME: home, CFFIXED_USER_HOME: home }, stdio: ['ignore', 'ignore', 'pipe'] });
    running.add(child);
    let log = '', ended;
    child.stderr.on('data', (data) => { log += data; });
    child.on('exit', (code, signal) => { ended = { code, signal }; running.delete(child); });
    const step = (what, read, seconds) => until(what, () => { assert.ok(!ended, 'The app ended: ' + JSON.stringify(ended) + '\n' + log.slice(-3000)); return read(); }, seconds, () => log);
    const quitCleanly = async () => {
      execFileSync('osascript', ['-l', 'JavaScript', '-e', `ObjC.import("AppKit"); var a = $.NSRunningApplication.runningApplicationWithProcessIdentifier(${child.pid}); a && a.terminate;`]);
      await until('the app quit cleanly', () => ended, 30, () => log);
      assert.equal(ended.code, 0, 'expected clean exit code 0, got ' + JSON.stringify(ended) + '\n' + log.slice(-2000));
    };
    return { step, quitCleanly, log: () => log };
  };
  const openBooks = async (connection) => {
    const client = await agent(join(app, 'Contents/Helpers/imageflow-mcp'), ['--connection', connection], { PATH: process.env.PATH, HOME: home });
    try {
      const answer = await client.ask('tools/call', { name: 'list_books', arguments: {} });
      assert.notEqual(answer.isError, true, JSON.stringify(answer).slice(0, 1000));
      return answer.structuredContent.projects;
    } finally { client.close(); }
  };

  try {
    // 1. First launch opens a book, then quits cleanly so macOS persists its window state.
    const first = start(['--book', book]);
    await first.step('initial launch drew the book', () => /^Launch: live sheet at/m.test(first.log()), 120);
    const connection = join(userData, 'mcp-connection.json');
    await first.step('initial launch listens to agents', () => there(connection), 20);
    const initial = await openBooks(connection);
    assert.equal(initial.length, 1, 'initial launch has 1 open book');
    await first.quitCleanly();

    // 2. Relaunch without --book: macOS restores the previously open book automatically.
    const second = start([]);
    await second.step('relaunch restored the book', () => /^Launch: live sheet at/m.test(second.log()), 120);
    await second.step('relaunch listens to agents', () => there(connection), 20);
    const restored = await openBooks(connection);
    assert.equal(restored.length, 1, 'relaunch restored 1 book: ' + JSON.stringify(restored));
    assert.equal(restored[0].folder, initial[0].folder);
    await second.quitCleanly();

    // 3. Launching with a separate --user-data profile must NOT reopen the user's restored books.
    const isolated = start(['--user-data', otherProfile]);
    const otherConnection = join(otherProfile, 'mcp-connection.json');
    await isolated.step('isolated profile listens to agents', () => there(otherConnection), 20);
    await sleep(1500);
    const isolatedBooks = await openBooks(otherConnection);
    assert.deepEqual(isolatedBooks, [], 'separate --user-data profile must not restore real books');
    await isolated.quitCleanly();
    console.log('ok   genuine quit-and-relaunch restored the open book, and --user-data stayed isolated');
  } finally {
    await Promise.all(hostTraces.map((path) => rm(path, { recursive: true, force: true })));
  }
}

try {
  // With a throwaway key for updates: the owner's is needed only for a release that goes out.
  const own = signed || process.argv[2] === '--built' ? undefined : throwawayKey().publicKey;
  if (own) execFileSync('bash', ['mac/build.sh', '--release'], { stdio: ['ignore', 'ignore', 'inherit'], env: { ...process.env, SPARKLE_ED_PUBLIC_KEY: own } });
  if (own) assert.notEqual(plist('.build/mac/ImageFlow.app/Contents/Info.plist').SUPublicEDKey, own, 'The development build has the key of this release build');
  await inspect(signed ?? given, own ?? updatePublicKey('release'));
  if (signed) {
    printReport(signed, await verifyApp(signed));
    await runRelease(signed);
  } else {
    const [app, restoreApp, checkable] = await Promise.all([rehearsal(given, 'release'), rehearsal(given, 'restore', false, { uiElement: false }), rehearsal(resolve('.build/mac/ImageFlow.app'), 'development', true)]);
    printReport(app, await verifyApp(app));
    // Both have started before one fails: neither is left running.
    const results = await Promise.allSettled([runRelease(app), runRestoration(restoreApp), withApp({ bundle: checkable }, async ({ book, ask, request, until: wait, settled, quit, log }) => {
      await settled();
      // It names no documents, as one that is signed for testing iCloud (mac/sign.mjs --development).
      const items = (await ask({ cmd: 'menus' })).menus.find(({ title }) => title === 'File').items;
      assert.equal(items.find(({ title }) => title === 'Open…').enabled, true, 'File › Open works without document types');
      const state = () => request({ cmd: 'export', op: 'state' }), proof = join(resolve(book, '../../..'), 'proof.pdf');
      await wait('what can be exported', state, (now) => now.canProof);
      await request({ cmd: 'export', op: 'run', surface: 'proof', path: proof });
      const { outcome } = await wait('the export', state, (now) => !now.exporting && now.outcome, 120_000);
      assert.equal(outcome, 'saved:' + proof, log().slice(-2000));
      const pages = pageCount(proof);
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
