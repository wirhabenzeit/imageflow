// Opens the app on a disposable starter book and drives imports and source repairs through IMAGEFLOW_TEST_CONTROL:
// a copy import and an Option-drop linked import through the strip's own drop handler, undo and redo of an
// import, a reload that keeps the new assets, and the repair path of a linked original that goes missing —
// Locate… with the file back, Locate Folder… with a same-named copy elsewhere, and the menu items that offer them.
// Usage: npm run build && bash mac/build.sh && node mac/checks/import.mjs (opens a window; the Mac must be unlocked)
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { copyFile, mkdtemp, mkdir, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { basename, join, resolve } from 'node:path';
import { createInterface } from 'node:readline';
import { setTimeout as sleep } from 'node:timers/promises';
import sharp from 'sharp';

const dir = await mkdtemp(join(tmpdir(), 'imageflow-import-'));
const child = spawn(resolve('.build/mac/ImageFlow.app/Contents/MacOS/ImageFlow'),
  ['--work', dir, '--document-service', '--node', process.execPath, '--service', resolve('mac/service/worker.mjs'), '--use-mock-keychain', '--disable-background-networking'],
  { env: { ...process.env, IMAGEFLOW_TEST_CONTROL: '1', IMAGEFLOW_PREVIEW_CACHE: join(dir, 'cache') },
    stdio: ['pipe', 'ignore', 'pipe'], detached: true });
const output = createInterface({ input: child.stderr });
const exited = new Promise(resolve => child.once('exit', resolve));
let pending;
output.on('line', line => {
  if (line.startsWith('TEST ')) pending?.(JSON.parse(line.slice(5)));
  else console.error(line);
});
function request(command, timeout = 60000) {
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => reject(new Error('No reply to ' + command.cmd)), timeout);
    pending = result => {
      clearTimeout(timer);
      pending = undefined;
      if (result.error) reject(new Error(result.error));
      else resolve(result);
    };
    child.stdin.write(JSON.stringify(command) + '\n');
  });
}
const assets = (op, args) => request({ cmd: 'assets', op, ...args });
async function settled() {
  const deadline = Date.now() + 90000;
  let state;
  do {
    state = await request({ cmd: 'sidebar', op: 'state' });
    if (state.ready && state.rendered && state.aligned) {
      const frame = await request({ cmd: 'eval', script: `(() => {
        const f = document.querySelector('iframe.canvas-live-frame[data-current][data-ready]');
        return f ? [f.dataset.spread, f.dataset.revision] : [];
      })()` });
      // The starter's cover has no layout yet, so with the cover selected the editor stays on the first spread (A2).
      const shown = state.ids[state.selection] === '.cover' ? state.ids[1] : state.ids[state.selection];
      assert.deepEqual(JSON.parse(frame.result), [shown, state.revision], 'stale embedded editor');
      state.live = state.ids.indexOf(shown);
      return state;
    }
    await sleep(100);
  } while (Date.now() < deadline);
  throw new Error('The app did not settle ' + JSON.stringify(state));
}

// The fixture files the imports bring in: two photos of distinct bytes (the book would count a photo it holds
// already as existing, not as a new one) and a Markdown text.
const photoA = join(dir, 'cove.jpg');
const photoB = join(dir, 'summit.jpg');
const notes = join(dir, 'field-notes.md');
await sharp({ create: { width: 320, height: 240, channels: 3, background: '#b3543a' } }).jpeg().toFile(photoA);
await sharp({ create: { width: 280, height: 200, channels: 3, background: '#3a62b3' } }).jpeg().toFile(photoB);
await writeFile(notes, '# Field notes\n\nThe light went down at four; the ridge kept it a while longer.\n');

try {
  await settled();
  const initial = await assets('state');
  assert.equal(initial.photos, 9);
  assert.equal(initial.texts, 3);
  assert.equal(initial.importMode, 'copy', 'the starter book copies by default');
  const initialIDs = new Set(initial.displayedIDs);

  // A copy import through the panel's path (the check drives the same command the panel's choice would send).
  const copied = await request({ cmd: 'import', op: 'files', paths: [photoA, notes], mode: 'copy' });
  assert.equal(copied.error, null, JSON.stringify(copied));
  assert.equal(copied.photos, 10, 'the copied photo joined the book');
  assert.equal(copied.texts, 4, 'the copied text joined the book');
  assert.equal(copied.message, 'Imported 1 photo and 1 text.');
  const copiedState = await assets('state');
  const copiedID = copiedState.displayedIDs.find(id => !initialIDs.has(id));
  assert.ok(copiedID, 'the strip shows the new photo');
  assert.equal(copiedState.providers[copiedID], 'package', 'a copy lives in the book');
  assert.equal(copiedState.sourceStates[copiedID], 'available');

  // An Option-drop links where the book copies: the strip's own drop handler, with the Option convention.
  const dropped = await request({ cmd: 'import', op: 'drop', paths: [photoB], option: true });
  assert.equal(dropped.dropped, true);
  let linked = copiedState;
  const linkedDeadline = Date.now() + 30000;
  while (linked.photos < 11) {
    if (Date.now() > linkedDeadline) throw new Error('The linked drop never reached the strip');
    await sleep(300);
    linked = await assets('state');
  }
  const linkedID = linked.displayedIDs.find(id => !initialIDs.has(id) && id !== copiedID);
  assert.ok(linkedID, 'the strip shows the linked photo');
  assert.equal(linked.providers[linkedID], 'linked', 'an Option-drop links where the book copies');
  assert.equal(linked.sourceStates[linkedID], 'available');

  // The copy the strip shows for a linked original is still on this Mac, so Quick Look and Finder reach it.
  assert.equal((await assets('select', { ids: [linkedID] })).selectedIDs.includes(linkedID), true);

  // Undo takes the linked import back out; redo brings it in again (F-044's one undoable step per import). The
  // history command queues like any edit, so the strip catches up as its reply lands.
  await request({ cmd: 'sidebar', op: 'undo' });
  const undoDeadline = Date.now() + 30000;
  let afterUndo = await assets('state');
  while (afterUndo.photos > 10) {
    if (Date.now() > undoDeadline) throw new Error('Undo never removed the linked import');
    await sleep(300);
    afterUndo = await assets('state');
  }
  assert.equal(afterUndo.photos, 10, 'Undo removed the linked import');
  assert.equal(afterUndo.displayedIDs.includes(linkedID), false);
  await request({ cmd: 'sidebar', op: 'redo' });
  const redoDeadline = Date.now() + 30000;
  let afterRedo = await assets('state');
  while (afterRedo.photos < 11) {
    if (Date.now() > redoDeadline) throw new Error('Redo never brought the linked photo back');
    await sleep(300);
    afterRedo = await assets('state');
  }
  assert.equal(afterRedo.photos, 11, 'Redo brought the linked photo back');
  assert.equal(afterRedo.providers[afterRedo.displayedIDs.find(id => !initialIDs.has(id) && id !== copiedID)], 'linked');

  // A reload keeps both imports: the strip's state comes back with everything the book saved.
  const reloaded = await request({ cmd: 'source', op: 'retry' });
  assert.equal(reloaded.error, null, JSON.stringify(reloaded));
  const afterReload = await assets('state');
  assert.equal(afterReload.photos, 11, 'the imports survived the reload');
  assert.equal(afterReload.texts, 4);
  await settled();

  // The linked original goes missing: the repair menu offers what a file's provider offers (ADR 0005).
  await rm(photoB);
  await request({ cmd: 'source', op: 'retry' });
  const missing = await assets('state');
  assert.equal(missing.sourceStates[linkedID], 'missing', 'the linked photo reports its missing original');
  assert.equal(missing.sourceStates[copiedID], 'available', 'the copied photo is untouched');
  await assets('select', { ids: [linkedID] });
  const menu = await assets('menu');
  assert.ok(menu.menu.includes('Locate…'), 'the menu offers Locate…: ' + menu.menu.join(' | '));
  assert.ok(menu.menu.includes('Locate Folder…'), 'the menu offers Locate Folder…');
  assert.ok(!menu.menu.includes('Retry'), 'Retry stands back for a file its provider can locate');

  // Locate… with the file back where it was: the book links the original again.
  await sharp({ create: { width: 280, height: 200, channels: 3, background: '#3a62b3' } }).jpeg().toFile(photoB);
  const located = await request({ cmd: 'source', op: 'locate', key: 'photo:' + linkedID, path: photoB });
  assert.equal(located.error, null, JSON.stringify(located));
  assert.equal(located.message, 'Located ' + basename(photoB) + '.');
  const afterLocate = await assets('state');
  assert.equal(afterLocate.sourceStates[linkedID], 'available', 'Locate… repaired the photo');

  // The same original lost again, found by content in a folder of copies (Locate Folder…, F-045). The copy is
  // the original's own bytes, so the book's recorded digest names it.
  const elsewhere = join(dir, 'elsewhere');
  await mkdir(elsewhere);
  const sameName = join(elsewhere, basename(photoB));
  await copyFile(photoB, sameName);
  await rm(photoB);
  await request({ cmd: 'source', op: 'retry' });
  assert.equal((await assets('state')).sourceStates[linkedID], 'missing', 'the linked photo is missing again');
  const relinked = await request({ cmd: 'source', op: 'locate-folder', folder: elsewhere });
  assert.equal(relinked.error, null, JSON.stringify(relinked));
  assert.equal(relinked.message, '1 asset located.');
  const afterFolder = await assets('state');
  assert.equal(afterFolder.sourceStates[linkedID], 'available', 'Locate Folder… repaired the photo');
  assert.equal(afterFolder.providers[linkedID], 'linked');

  await request({ cmd: 'close' });
  assert.equal(await Promise.race([exited, sleep(15000, -1, { ref: false })]), 0, 'close after imports');
  console.log('Import passed: copy and linked imports, the Option-drop convention, undo and redo, a reload that keeps them, and the Locate… / Locate Folder… repairs of a missing linked original.');
} finally {
  if (child.exitCode == null && !child.signalCode) {
    try { process.kill(-child.pid, 'SIGTERM'); } catch {}
  }
  await Promise.race([exited, sleep(5000, undefined, { ref: false })]);
  await rm(dir, { recursive: true, force: true });
}
