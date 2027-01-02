// The app by itself: copied out of this checkout, with an environment that knows no Node, a copy of the starter book is opened, edited, saved, previewed, checked
// and exported, and its template gets an npm package: the app says how to install it, this check does, and the app bundles it. Its template is not trusted, so it reaches no site: the maps are missing, and are said to wait for permission; all else is as in a trusted book. Every process the app starts meanwhile is of the app or of macOS, and none has a file of this checkout open.
// Usage: npm run build && bash mac/build.sh && node mac/checks/no-node.mjs    (opens a window; a locked screen is enough)
import assert from 'node:assert/strict';
import { execFileSync, spawn } from 'node:child_process';
import { constants } from 'node:fs';
import { access, cp, mkdir, mkdtemp, readFile, realpath, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { basename, join, resolve } from 'node:path';
import { createInterface } from 'node:readline';
import { setTimeout as sleep } from 'node:timers/promises';

const work = await realpath(await mkdtemp(join(tmpdir(), 'imageflow-no-node-')));
const app = join(work, 'ImageFlow.app'), home = join(work, 'home'), book = join(work, 'copies/Alone.imageflow'), started = Date.now();
const copy = { recursive: true, mode: constants.COPYFILE_FICLONE, verbatimSymlinks: true };
await cp(resolve('.build/mac/ImageFlow.app'), app, copy);
await mkdir(home);
await cp(resolve('sample/starter'), book, { ...copy, filter: path => basename(path) !== 'node_modules' });
await cp(resolve('sample/shared/photos'), join(book, 'photos'), copy);
// A template of ImageFlow's own is not asked about. This one was changed.
const index = join(book, 'template/index.tsx');
await writeFile(index, await readFile(index, 'utf8') + '\n// Changed.\n');
const project = JSON.parse(await readFile(join(book, 'project.json'), 'utf8'));
project.spreads.splice(project.spreads.findIndex(one => one.definition === 'panorama'), 1, { id: 'where', definition: 'map', params: {}, boxes: {} });
await writeFile(join(book, 'project.json'), JSON.stringify(project, null, 2) + '\n');
// No access to Photos: the real library is never asked, nor the user for it.
await writeFile(join(work, 'photos.json'), JSON.stringify({ status: 'denied', onRequest: 'denied', assets: [] }));

const child = spawn(join(app, 'Contents/MacOS/ImageFlow'), ['--user-data', join(work, 'data'), '--copies', join(work, 'copies'), '--book', book,
  '--use-mock-keychain', '--disable-background-networking', '-ApplePersistenceIgnoreState', 'YES'], {
  cwd: work, stdio: ['pipe', 'ignore', 'pipe'],
  env: { PATH: '/usr/bin:/bin', HOME: home, CFFIXED_USER_HOME: home, TMPDIR: tmpdir(), USER: process.env.USER, IMAGEFLOW_TEST_CONTROL: '1', IMAGEFLOW_VISIBLE: process.env.IMAGEFLOW_VISIBLE ?? '',
    IMAGEFLOW_FAKE_PHOTOS: join(work, 'photos.json'), IMAGEFLOW_PREVIEW_CACHE: join(work, 'cache') },
});
const exited = new Promise(done => child.once('exit', done)), pending = new Map();
let log = '', next = 0, refused = false;
child.stdin.on('error', () => {});
createInterface({ input: child.stderr }).on('line', line => {
  if (!line.startsWith('TEST ')) { log += line + '\n'; return; }
  const reply = JSON.parse(line.slice(5));
  pending.get(reply.id)?.(reply);
});
const request = command => new Promise((done, fail) => {
  const id = ++next, timer = setTimeout(() => fail(new Error('No answer to ' + command.cmd)), 40_000);
  pending.set(id, reply => { pending.delete(id); clearTimeout(timer); if (reply.error) fail(new Error(reply.error)); else done(reply); });
  child.stdin.write(JSON.stringify({ ...command, id }) + '\n');
});
const tell = command => request({ cmd: 'window', book: 'Alone', command });
async function until(what, read, seconds = 60) {
  for (const end = Date.now() + seconds * 1000; ;) {
    const value = await read();
    if (value) return value;
    if (Date.now() > end) throw new Error('Not within ' + seconds + ' s: ' + what);
    await sleep(50);
  }
}

/** The executables of the app and of everything that it has started, seen again and again. */
const seen = new Set();
function look() {
  const rows = execFileSync('/bin/ps', ['-axo', 'pid=,ppid=,comm='], { encoding: 'utf8' }).split('\n').map(line => /^\s*(\d+)\s+(\d+)\s+(.*)$/.exec(line)).filter(Boolean);
  const tree = new Set([String(child.pid)]);
  for (let size = 0; size !== tree.size;) { size = tree.size; for (const [, pid, parent] of rows) if (tree.has(parent)) tree.add(pid); }
  const found = rows.filter(([, pid]) => tree.has(pid));
  // macOS says /var or /private/var, as the process was started.
  for (const [, , , path] of found) if (path !== '<defunct>') seen.add(path.startsWith('/var/') ? '/private' + path : path);
  return found.map(([, pid]) => pid);
}
const watching = setInterval(look, 150);
const said = what => console.log('ok   ' + String(Math.round((Date.now() - started) / 1000)).padStart(3) + ' s  ' + what);

try {
  const list = await until('the live sheet', async () => {
    const one = (await request({ cmd: 'state' })).documents[0];
    if (one?.sheets.some(({ buttons }) => buttons.includes('Not Now'))) { await request({ cmd: 'press', title: 'Not Now' }); refused = true; }
    return refused && one?.page && await tell({ cmd: 'sidebar', op: 'state' }).then(state => state.ready && state, () => undefined);
  });
  said('the book is open, with ' + list.ids.length + ' sheets');
  await until('the previews', () => /Preview pass finished/.test(log));
  said('its previews are drawn');

  const manifest = join(book, 'project.json'), before = await readFile(manifest, 'utf8');
  const field = await until('a text in the Inspector', async () => {
    const { selection } = await tell({ cmd: 'sidebar', op: 'state' }), inspector = await tell({ cmd: 'inspector', op: 'state' });
    const found = inspector.spreadId === list.ids[selection] && inspector.fields.find(one => one.isText);
    if (!found && inspector.spreadId === list.ids[selection] && selection + 1 < list.ids.length) await tell({ cmd: 'sidebar', op: 'select', sheet: selection + 1 });
    return found;
  });
  await tell({ cmd: 'inspector', op: 'set', key: field.key, value: 'Made without Node' });
  // The starter in this checkout is a book in the format of 1.1, and its first edit asks for the conversion (#804).
  let converted = false;
  await until('the edit is drawn', async () => {
    const one = (await request({ cmd: 'state' })).documents[0];
    if (!converted && one?.sheets.some(({ buttons }) => buttons.includes('Convert'))) { await request({ cmd: 'press', title: 'Convert' }); converted = true; }
    const now = await request({ cmd: 'editing', book: 'Alone' });
    return now.undo && now.isCurrent && !now.dirty.length;
  });
  assert.ok(converted, 'The first edit of a book in the format of 1.1 did not ask for the conversion');
  await request({ cmd: 'save', book: 'Alone' });
  const after = await until('the edit is saved', async () => { const now = await readFile(manifest, 'utf8'); return now !== before && now; });
  assert.ok(after.includes('Made without Node'));
  said('an edit is drawn and saved');

  await tell({ cmd: 'check', op: 'run' });
  const check = await until('the Book check', async () => { const now = await tell({ cmd: 'check', op: 'state' }); return now.ready && !now.checking && now; }, 120);
  const errors = check.findings.filter(({ severity }) => severity === 'error');
  assert.equal(check.state, 'ready', JSON.stringify(check.findings).slice(0, 1000));
  assert.ok(errors.length && errors.every(one => one.code === 'rendered-image-failed'), JSON.stringify(errors).slice(0, 1000));
  said('the Book check has run: ' + errors.length + ' maps wait for permission, no other error');

  const path = join(work, 'Alone.pdf');
  await tell({ cmd: 'export', op: 'run', path, surface: 'content' });
  await until('the export', async () => { const now = await tell({ cmd: 'export', op: 'state' }); return !now.exporting && (now.outcome || now.status); }, 120);
  // What is wrong with the PDF is the maps again, and nothing that follows from them.
  assert.match(log, new RegExp('^Export: ' + errors.length + ' × error rendered-image-failed, \\d+ × warning photo-box-empty$', 'm'));
  const pdf = await readFile(path);
  assert.equal(pdf.subarray(0, 5).toString(), '%PDF-');
  assert.ok(pdf.length > 50e6, 'its photos are printed from their originals: ' + pdf.length);
  said('the book is exported: ' + (pdf.length / 1e6).toFixed(1) + ' MB');

  // A package with scripts of its own. npm is run here, as the user would in a terminal; the app starts neither it nor a script.
  const one = join(work, 'one'), ran = join(work, 'ran'), template = join(book, 'template'), install = { cwd: work, stdio: 'pipe' };
  await mkdir(one);
  await writeFile(join(one, 'package.json'), JSON.stringify({ name: 'one', version: '1.2.3', main: 'index.js', license: 'MIT', scripts: { preinstall: `touch '${ran}'`, postinstall: `touch '${ran}'` } }));
  await writeFile(join(one, 'index.js'), 'module.exports = "number one";\n');
  execFileSync('npm', ['pack', '--ignore-scripts', one], install);
  const dependencies = { one: 'file:' + join(work, 'one-1.2.3.tgz') };
  await rm(join(template, 'vendor'), { recursive: true });
  await rm(join(template, 'package-lock.json'));
  await writeFile(join(template, 'package.json'), JSON.stringify({ dependencies }));
  await writeFile(index, "import 'one';\n" + await readFile('docs/examples/minimal.tsx', 'utf8'));
  const sheet = () => request({ cmd: 'state' }).then(state => state.documents[0]?.sheets.find(({ buttons }) => buttons.includes('Copy Command')));
  await request({ cmd: 'menu', path: ['Book', 'Template', 'Rebuild Template Dependencies'] });
  const asked = await until('the question for the packages', sheet), command = asked.texts.find(text => text.startsWith('cd '));
  assert.match(command, /^cd '.*' && npm install --ignore-scripts /);
  assert.ok(command.includes(join(work, 'cache') + '/') && !command.includes(book), 'they are installed outside the book: ' + command);
  await request({ cmd: 'press', title: 'Rebuild' });
  await until('the question again, as nothing is installed', async () => (await sheet())?.texts.some(text => text.includes('not there yet')));
  execFileSync('/bin/bash', ['-c', command], install);
  await request({ cmd: 'press', title: 'Rebuild' });
  const vendor = JSON.parse(await until('the bundle of the packages', () => readFile(join(template, 'vendor/manifest.json'), 'utf8').catch(() => undefined)));
  assert.deepEqual([vendor.packages, Object.keys(vendor.modules)], [{ one: '1.2.3' }, ['one']]);
  assert.ok((await readFile(join(template, 'vendor', vendor.modules.one.js), 'utf8')).includes('number one'));
  await assert.rejects(access(ran), 'a script of a package has run');
  await assert.rejects(access(join(template, 'node_modules')));
  // They would have, had they been asked for.
  const scripts = join(work, 'scripts');
  await mkdir(scripts);
  await writeFile(join(scripts, 'package.json'), JSON.stringify({ dependencies }));
  execFileSync('npm', ['install', '--no-audit', '--no-fund'], { ...install, cwd: scripts });
  await access(ran);
  said('a package is bundled from where its user installed it, and none of its scripts ran');

  const pids = look();
  // `lsof` exits with 1 when a process has gone meanwhile.
  let files;
  try { files = execFileSync('/usr/sbin/lsof', ['-Fn', '-p', pids.join(',')], { encoding: 'utf8', maxBuffer: 1 << 28, stdio: ['ignore', 'pipe', 'ignore'] }); } catch (error) { files = error.stdout; }
  assert.ok(files.includes('n' + app), 'lsof tells what is open');
  assert.deepEqual(files.split('\n').filter(line => line.startsWith('n' + resolve('.') + '/')), []);
  // A process that has just ended has its name in brackets.
  const others = [...seen].filter(one => !one.startsWith(app + '/') && !/^\/(usr\/(bin|sbin|libexec)|bin|sbin|System)\//.test(one) && !/^\(.*\)$/.test(one));
  assert.deepEqual(others, []);
  assert.ok(![...seen].some(one => /node|electron/i.test(one.slice(one.startsWith(app) ? app.length : 0))), [...seen].join('\n'));
  assert.deepEqual([...seen].filter(one => /\/(ba|z|da|k|c|tc)?sh$|\/env$|\/npm$/.test(one)), [], 'the app starts no shell');
  said('nothing but the app and macOS has run: ' + [...new Set([...seen].map(one => basename(one)))].join(', '));
  await request({ cmd: 'quit' });
  assert.ok(await Promise.race([exited.then(() => true), sleep(20_000).then(() => false)]), 'it quits');
  said('it quits');
} catch (error) {
  console.log('FAIL ' + String(error.stack).slice(0, 2000) + '\n' + log.slice(-3000));
  process.exitCode = 1;
} finally {
  clearInterval(watching);
  if (child.exitCode === null && child.signalCode === null) { child.kill('SIGKILL'); await exited; }
  if (process.env.KEEP) console.log(work); else await rm(work, { recursive: true, force: true });
}
