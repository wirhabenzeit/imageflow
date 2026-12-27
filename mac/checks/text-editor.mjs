// Edits texts of a copy of the starter book in their own windows, one of the book and one whose original is outside it:
//  - what is typed is saved by itself, into the book as one step of Undo, and into an original in place, once the user has said so;
//  - a change outside is taken over, or waits for the user where something was typed;
//  - the header, the words, the preview and the find bar;
//  - neither the window nor the book closes over a text that is not saved.
// Usage: npm run build && bash mac/build.sh && node mac/checks/text-editor.mjs [--app path/to/ImageFlow.app] [--shots FOLDER] (opens windows; a locked screen is enough)
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { mkdir, mkdtemp, readFile, realpath, rm, stat, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { createInterface } from 'node:readline';
import { setTimeout as sleep } from 'node:timers/promises';
import { copySample } from '../../desktop/sample-book.mjs';

const option = name => { const at = process.argv.indexOf(name); return at > 0 ? resolve(process.argv[at + 1]) : undefined; };
const bundle = option('--app') ?? resolve('.build/mac/ImageFlow.app'), shots = option('--shots');
const work = await realpath(await mkdtemp(join(tmpdir(), 'imageflow-text-editor-')));
const home = join(work, 'home'), copies = join(work, 'copies'), folder = join(copies, 'Texts.imageflow'), vault = join(work, 'Notes');
for (const path of [home, copies, vault, join(vault, '.obsidian'), join(work, 'user')]) await mkdir(path);
await copySample(resolve('sample/starter'), folder);
const project = JSON.parse(await readFile(join(folder, 'project.json'), 'utf8'));
project.texts.day = 'texts/Day.md';
await writeFile(join(folder, 'texts/Day.md'), '---\ntitle: The first day\nplace: Bishkek\n---\n\n# Morning\n\nWe left **early**.\n\n- water\n- bread\n');
await writeFile(join(folder, 'project.json'), JSON.stringify(project, null, 2) + '\n');
const note = join(vault, 'Note.md'), onDisk = () => readFile(join(folder, 'texts/Day.md'), 'utf8');
await writeFile(note, 'A [[Lake|lake]] and ==light==.\n');

async function until(what, read, seconds = 30) {
  let last;
  for (const end = Date.now() + seconds * 1000; ;) {
    const value = await read(found => { last = found; });
    if (value) return value;
    if (Date.now() > end) throw new Error('Not in time: ' + what + (last === undefined ? '' : ' ' + JSON.stringify(last)));
    await sleep(50);
  }
}
const child = spawn(join(bundle, 'Contents/MacOS/ImageFlow'), ['--work', join(work, 'run'), '--user-data', join(work, 'data'), '--copies', copies, '--book', folder,
  '--use-mock-keychain', '--disable-background-networking', '-ApplePersistenceIgnoreState', 'YES'],
{ env: { ...process.env, HOME: home, CFFIXED_USER_HOME: home, IMAGEFLOW_TEST_CONTROL: '1', IMAGEFLOW_PREVIEW_CACHE: join(work, 'cache'), IMAGEFLOW_USER_DATA: join(work, 'user') }, stdio: ['pipe', 'ignore', 'pipe'] });
let log = '', next = 0, ended = false;
const pending = new Map();
child.on('exit', () => { ended = true; });
createInterface({ input: child.stderr }).on('line', line => {
  if (!line.startsWith('TEST ')) { log += line + '\n'; return; }
  const reply = JSON.parse(line.slice(5));
  pending.get(reply.id)?.(reply);
  pending.delete(reply.id);
});
const request = command => new Promise((done, fail) => {
  const id = ++next, timer = setTimeout(() => fail(new Error('No answer to ' + JSON.stringify(command))), 30000);
  pending.set(id, reply => { clearTimeout(timer); if (reply.error) fail(new Error(reply.error)); else done(reply); });
  child.stdin.write(JSON.stringify({ ...command, id }) + '\n');
});
const tell = command => request({ cmd: 'window', book: 'Texts', command });
const text = (id, action, more) => request({ cmd: 'text', book: 'Texts', text: id, ...(action ? { do: action } : {}), ...more });
const when = (id, what, test) => until(what, async see => { const now = await text(id); see(now); return test(now) && now; });
const editing = () => request({ cmd: 'editing', book: 'Texts' });
const picture = async (id, name) => { if (shots) { await sleep(400); await text(id, '', { path: join(shots, name + '.png') }); } };
const sheets = async () => (await request({ cmd: 'state' })).documents[0]?.sheets ?? [];

let failed = 0;
async function step(name, run) {
  try { await run(); console.log('ok   ' + name); } catch (error) { failed++; console.log('FAIL ' + name + '\n     ' + error.message.split('\n').slice(0, 6).join('\n     ')); }
}

try {
  await until('the book', async () => {
    const document = (await request({ cmd: 'state' })).documents[0];
    if (document?.sheets.some(sheet => sheet.buttons.includes('Not Now'))) await request({ cmd: 'press', title: 'Not Now' });
    return document?.page && (await tell({ cmd: 'sidebar', op: 'state' })).ready;
  }, 60);

  await step('a text of the book: header, words, preview, find bar', async () => {
    await text('day', 'open');
    const open = await when('day', 'its window', now => now.open);
    assert.deepEqual([open.name, open.original, open.status, open.words], ['Day.md', null, 'Saved', 6]);
    assert.deepEqual(open.fields, [['title', 'The first day'], ['place', 'Bishkek']]);
    assert.equal(open.blocks, 4);
    // The find bar shows what was last looked for in any app, which is no business of a picture.
    await picture('day', 'markdown-editor');
    assert.equal((await text('day', 'find')).findBar, true);
  });
  await step('the menus act on the book of the text', async () => {
    const actions = ['exportContentPDF', 'manageAssets', 'runImportPanel', 'checkBook', 'zoomInAction:', 'resetZoomToFit', 'toggleSidebarAction:', 'toggleInspectorAction:', 'toggleAssetStrip', 'showBookInFinder:'];
    const { offers } = await request({ cmd: 'validate', book: 'Texts', text: 'day', actions });
    assert.deepEqual(actions.filter(action => !offers[action].enabled), []);
    assert.equal(offers['toggleSidebarAction:'].title, 'Hide Sidebar');
    const sidebar = async () => (await tell({ cmd: 'panels' })).sidebar.mode;
    await request({ cmd: 'action', book: 'Texts', text: 'day', action: 'toggleSidebarAction:' });
    assert.equal(await sidebar(), 'hidden');
    await request({ cmd: 'action', book: 'Texts', text: 'day', action: 'toggleSidebarAction:' });
    assert.equal(await sidebar(), 'expanded');
  });
  await step('typing is saved by itself, as one step of Undo in the book', async () => {
    const before = await onDisk();
    await text('day', 'type', { words: '\nThen' });
    await when('day', 'the first save', now => now.status === 'Saved' && !now.isEdited);
    await text('day', 'type', { words: ' it rained.' });
    await when('day', 'the second save', now => now.status === 'Saved' && now.words === 9);
    await until('the text on the disk', async () => (await onDisk()) === before + '\nThen it rained.');
    assert.equal((await editing()).undo, 'Edit text');
    await request({ cmd: 'action', book: 'Texts', action: 'undoBook:' });
    await when('day', 'the text as it was', now => now.contents === before);
    await until('the old text on the disk', async () => (await onDisk()) === before);
  });
  await step('a change outside is taken over, or waits for the user', async () => {
    const { contents: before } = await text('day');
    await writeFile(join(folder, 'texts/Day.md'), 'From another program\n');
    await when('day', 'the text from outside', now => now.contents === 'From another program\n' && now.status === 'Saved');
    // Undo has the text from before, also what was typed in it.
    await text('day', 'undo');
    await when('day', 'the text from before', now => now.contents === before && now.status === 'Saved' && !now.isEdited);
    await until('it on the disk', async () => (await onDisk()) === before);
    await writeFile(join(folder, 'texts/Day.md'), 'From another program\n');
    await when('day', 'the text from outside again', now => now.contents === 'From another program\n' && now.status === 'Saved');
    await text('day', 'type', { words: 'mine' });
    await writeFile(join(folder, 'texts/Day.md'), 'Once more from outside\n');
    // Whichever came first: the book has one of them, and the other is not lost without a word.
    const now = await until('one of both', async see => { const now = await text('day'); see(now); return (now.conflict !== null || now.status === 'Saved') && now; });
    assert.ok(now.contents.endsWith('mine') || now.contents === 'Once more from outside\n', JSON.stringify(now));
    await when('day', 'the choice', now => now.conflict !== null || now.contents === 'Once more from outside\n');
    assert.equal((await text('day', 'take')).contents, 'Once more from outside\n');
  });

  await step('an original outside the book: asked first, written in place', async () => {
    await tell({ cmd: 'import', op: 'files', paths: [note], mode: 'link' });
    const id = await until('the note in the book', async see => {
      const { texts } = JSON.parse(await readFile(join(folder, 'project.json'), 'utf8'));
      see(texts);
      return Object.keys(texts).find(key => texts[key].path === note);
    });
    const { ino } = await stat(note);
    await text(id, 'open');
    const question = await until('the question', async () => (await sheets())[0]);
    assert.deepEqual(question.buttons.slice(0, 3).sort(), ['Cancel', 'Copy into Book First', 'Edit Original']);
    if (shots) await request({ cmd: 'sheet', book: 'Texts', path: join(shots, 'markdown-editor-question.png') });
    await request({ cmd: 'press', title: 'Edit Original' });
    const open = await when(id, 'its window', now => now.open);
    assert.equal(open.original, note);
    assert.equal(await readFile(note, 'utf8'), 'A [[Lake|lake]] and ==light==.\n');
    await text(id, 'type', { words: 'More.' });
    await until('the words in the original', async () => (await readFile(note, 'utf8')) === 'A [[Lake|lake]] and ==light==.\nMore.');
    assert.equal((await stat(note)).ino, ino);

    // Another program writes several times in a row, also while the window looks: it shows the last.
    await when(id, 'the save', now => now.status === 'Saved' && !now.isEdited);
    for (let turn = 0; turn < 40; turn += 1) { await writeFile(note, `Turn ${turn}.\n`); await sleep(15); }
    await writeFile(note, 'A [[Lake|lake]] and ==light==.\nAgain.\nMore.');
    await when(id, 'the last of many changes', now => now.contents.endsWith('Again.\nMore.') && now.status === 'Saved');

    // Something else is there by the time it would be saved.
    await writeFile(note, 'Theirs');
    await text(id, 'type', { words: ' Mine.' });
    const conflict = await when(id, 'the conflict', now => now.conflict === 'Theirs' || now.contents === 'Theirs Mine.');
    if (conflict.conflict === null) return;
    await picture(id, 'markdown-editor-conflict');
    assert.equal(await readFile(note, 'utf8'), 'Theirs');
    // Nothing closes over it.
    await text(id, 'close');
    const { sheet } = await when(id, 'the question of the window', now => now.sheet);
    assert.ok(sheet.some(words => words.includes('is not saved')), sheet.join(' | '));
    await request({ cmd: 'press', title: 'Return to Text' });
    await request({ cmd: 'close', book: 'Texts' });
    await when(id, 'the question again', now => now.sheet);
    await request({ cmd: 'press', title: 'Return to Text' });
    await sleep(300);
    assert.equal((await request({ cmd: 'state' })).documents.length, 1);
    await text(id, 'keep');
    await until('the words that were kept', async () => (await readFile(note, 'utf8')).endsWith('More. Mine.'));
    await text(id, 'close');
    await when(id, 'no window', now => !now.open);
  });
  await step('the last words are saved when the book closes', async () => {
    await text('day', 'replace', { words: 'The last words' });
    await request({ cmd: 'close', book: 'Texts' });
    await until('the book closed', async () => ended || !(await request({ cmd: 'state' })).documents.length);
    assert.equal(await onDisk(), 'The last words');
  });
} catch (error) {
  failed++;
  console.log('FAIL ' + (error.stack ?? error) + '\n' + log.slice(-3000));
} finally {
  child.kill();
  await until('the app ended', () => ended, 10).catch(() => child.kill('SIGKILL'));
  await rm(work, { recursive: true, force: true, maxRetries: 5, retryDelay: 200 });
}
if (failed && log) console.log(log.slice(-2000));
process.exit(failed ? 1 : 0);
