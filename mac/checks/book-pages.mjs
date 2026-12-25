// Compares what the app itself makes for the pages of a book (mac/Sources/BookPages) with what the document service makes of the same open book: the data the
// pages draw from and what the editor knows of the book, value by value. Then asks for the addresses in it: the photos, the template, the page.
// Usage: npm run build && bash mac/build.sh && node mac/checks/book-pages.mjs [--book PATH] [--user-data PATH] [--edit]
// Without --book it takes the three samples. --user-data is a folder to copy, whose Cache/proxies has the previews of the book. Of a --book only sizes and places are printed.
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { constants, existsSync } from 'node:fs';
import { copyFile, cp, mkdir, mkdtemp, readFile, readdir, realpath, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { basename, dirname, join, resolve } from 'node:path';
import { createInterface } from 'node:readline';
import { setTimeout as sleep } from 'node:timers/promises';

const option = name => process.argv.includes(name) ? resolve(process.argv[process.argv.indexOf(name) + 1]) : undefined;
const given = option('--book'), userData = option('--user-data');
const work = await realpath(await mkdtemp(join(tmpdir(), 'imageflow-book-pages-')));
const copies = join(work, 'copies'), dumps = join(work, 'dumps');
for (const folder of [copies, dumps, join(work, 'app')]) await mkdir(folder, { recursive: true });
if (userData) {
  // Only those of this book.
  const facts = await readFile(join(given, 'assets-meta.json'), 'utf8'), wanted = new Set(facts.match(/[a-f0-9]{64}/g)), from = join(userData, 'Cache/proxies'), to = join(work, 'user/Cache/proxies');
  const names = (await readdir(from, { recursive: true })).filter(name => wanted.has(basename(name).slice(0, 64)));
  for (const name of names) { await mkdir(dirname(join(to, name)), { recursive: true }); await copyFile(join(from, name), join(to, name)); }
  console.log('     previews: ' + names.length + ' of ' + wanted.size);
}

const child = spawn(resolve('.build/mac/ImageFlow.app/Contents/MacOS/ImageFlow'), ['--work', join(work, 'app'), '--node', process.execPath, '--service', resolve('mac/service/worker.mjs'), '--swift-document',
  '--user-data', join(work, 'home'), '--copies', join(work, 'app-copies'), '--use-mock-keychain', '--disable-background-networking', '-ApplePersistenceIgnoreState', 'YES'],
{ env: { ...process.env, IMAGEFLOW_TEST_CONTROL: '1', IMAGEFLOW_PREVIEW_CACHE: join(work, 'cache'), IMAGEFLOW_SERVICE_USER_DATA: join(work, 'user') }, stdio: ['pipe', 'ignore', 'pipe'] });
let next = 1, log = '';
const pending = new Map(), ended = new Promise(done => child.on('exit', done));
createInterface({ input: child.stderr }).on('line', line => {
  log += line + '\n';
  if (!line.startsWith('TEST ')) return;
  const reply = JSON.parse(line.slice(5));
  pending.get(reply.id ?? pending.keys().next().value)?.(reply);
});
const request = (command, seconds = 60) => new Promise((done, fail) => {
  const id = next++, timer = setTimeout(() => fail(new Error('No answer to ' + command.cmd + '\n' + (given ? '' : log.slice(-1500)))), seconds * 1000);
  pending.set(id, reply => { pending.delete(id); clearTimeout(timer); if (reply.error) fail(new Error(reply.error)); else done(reply); });
  child.stdin.write(JSON.stringify({ ...command, id }) + '\n');
});
async function until(what, read, seconds = 90) {
  for (const end = Date.now() + seconds * 1000; ;) {
    const value = await read();
    if (value) return value;
    if (Date.now() > end) throw new Error('Not within ' + seconds + ' s: ' + what);
    await sleep(100);
  }
}
const refuseSites = async () => {
  const { documents } = await request({ cmd: 'state' });
  if (documents.some(one => one.sheets.some(sheet => sheet.buttons.includes('Not Now')))) await request({ cmd: 'press', title: 'Not Now' });
  return documents;
};

/** Without what names the run: the origin, the open book, the drawing. */
const plain = (value, id) => JSON.parse(JSON.stringify(value).replaceAll(id, 'ID').replaceAll(value.summary.followed.revision, 'ID').replace(/(?:imageflow:\/\/render|https?:\/\/[a-z0-9.]*(?::\d+)?)(?=\/render\/)/g, 'ORIGIN')
  .replace(/\/render\/photos\/[a-f0-9-]{36}\/\d+-/g, '/render/photos/SCOPE/'));
/** Names of the app's own, and the names of Undo and Redo, which the service of a book that the app edits does not know. */
// The first save gives a book its ID, which no page reads. The service knows it at once (the summary has it), but keeps the data it drew the pages from before.
const notCompared = ['/data/project/bookId', '/summary/viewKey', '/summary/handle', '/summary/history/undo', '/summary/history/redo'];
/** Where two values differ, and how. */
function differences(a, b, path = '') {
  if (a && b && typeof a === 'object' && typeof b === 'object' && Array.isArray(a) === Array.isArray(b)) {
    return [...new Set([...Object.keys(a), ...Object.keys(b)])].flatMap(key => differences(a[key], b[key], path + '/' + key));
  }
  return Object.is(a, b) ? [] : [{ path, app: a, service: b }];
}
const kinds = found => {
  const counts = {};
  for (const { path, app, service } of found) {
    const what = path.split('/').slice(1).map((part, at) => at === 1 || /^(ph|tx|fl)-|^\d+$|:/.test(part) ? '*' : part).join('/') + (app === undefined ? ' only the service' : service === undefined ? ' only the app' : '');
    counts[what] = (counts[what] ?? 0) + 1;
  }
  return counts;
};

let failed = 0;
async function compare(name, folder, edit) {
  await request({ cmd: 'open', paths: [folder] });
  await until('the page of ' + name, async () => (await refuseSites()).find(one => one.book === name)?.page);
  const evaluate = async script => JSON.parse((await request({ cmd: 'window', book: name, command: { cmd: 'eval', script } })).result);
  const settled = () => until('the service has followed', async () => { const now = await request({ cmd: 'editing', book: name }); return now.isCurrent && !now.dirty.length; });
  await settled();
  await until('the editor', () => evaluate("JSON.stringify(!!window.imageflow?.currentProject && !!window.imageflow.renderData)").catch(() => false));
  if (edit) { await request({ cmd: 'edit', book: name, append: 'edited' }); await settled(); }
  // The previews that the pictures of the samples get are made at first.
  let service, found, app, page;
  const end = Date.now() + 8_000;
  do {
    await sleep(500);
    service = await evaluate(`(async () => { const { value } = await window.imageflow.currentProject(); return JSON.stringify({ summary: value, data: await window.imageflow.renderData(value.id) }); })()`);
    page = await request({ cmd: 'pages', book: name, folder: dumps, network: service.summary.network });
    app = { summary: JSON.parse(await readFile(join(dumps, 'summary.json'), 'utf8')), data: JSON.parse(await readFile(join(dumps, 'data.json'), 'utf8')) };
    found = differences(plain(app, page.page), plain(service, service.summary.id)).filter(({ path }) => !notCompared.includes(path));
  } while (found.length && Date.now() < end);
  const size = JSON.stringify(app.data).length, photos = Object.keys(app.data.photos).length;
  console.log((found.length ? 'FAIL ' : 'ok   ') + (given ? 'the book' : name) + (edit ? ', edited' : '') + `: ${app.summary.sheets.length} sheets, ${photos} photos, ${Object.keys(app.data.sources).length} sources, ${(size / 1024).toFixed(0)} KB, made in ${(page.seconds * 1000).toFixed(0)} ms, ${found.length} differences`);
  if (found.length) { failed += 1; console.log(given ? kinds(found) : found.slice(0, 12)); }

  const ask = async url => request({ cmd: 'pages', book: name, fetch: url });
  const photo = Object.values(app.data.photos)[0]?.src, answers = {
    page: await ask('https://render/render/' + app.summary.id + '?view=sheet'), data: await ask('https://render/render/' + app.summary.id + '/data'), script: await ask(app.data.template.script),
    ...(photo ? { photo: await ask(photo), thumb: await ask(photo.replace('/photo/', '/thumb/')), turned: await ask(photo.replace('/photo/', '/turned/90m/photo/')),
      print: await ask('https://render/render/' + app.summary.id + '/proof-photo/' + Object.keys(app.data.photos)[0] + '/300') } : {}),
  };
  const wrong = Object.entries(answers).filter(([, answer]) => answer.status !== 200 || !(answer.size ?? existsSync(answer.file)));
  console.log((wrong.length ? 'FAIL ' : 'ok   ') + 'its addresses: ' + Object.keys(answers).join(', '));
  if (wrong.length) { failed += 1; console.log(wrong); }
  // The copy for an export: each photo that is placed from its original, where that is here, the others from their previews.
  const first = Object.keys(app.data.photos)[0], print = await request({ cmd: 'pages', book: name, print: dumps, photo: first });
  const sources = Object.entries(JSON.parse(await readFile(join(dumps, 'print.json'), 'utf8')).sources).filter(([key]) => key.startsWith('photo:')).map(([, source]) => source);
  const previews = sources.filter(source => source.previewOnly).length, away = sources.filter(source => source.state !== 'available').length;
  const right = print.stops && (given || (print.originals === sources.length && !previews && print.bytes > 0));
  console.log((right ? 'ok   ' : 'FAIL ') + `for print: ${print.originals} originals, ${previews} only previews, ${away} unavailable, ${print.fonts.length} fonts, in ${(print.seconds * 1000).toFixed(0)} ms; ${print.stops ? 'an edit stops it' : 'an edit does not stop it'}`);
  if (!right) failed += 1;
  await request({ cmd: 'close', book: name });
}

try {
  await until('the app', async () => log.includes('TEST') || await request({ cmd: 'state' }).then(() => true, () => false));
  if (given) {
    const folder = join(copies, 'Book.imageflow');
    await cp(given, folder, { recursive: true, mode: constants.COPYFILE_FICLONE, filter: path => basename(path) !== 'node_modules' });
    await compare('Book', folder);
    await compare('Book', folder, true);
  } else {
    for (const sample of ['starter', 'calendar', 'typography']) {
      const folder = join(copies, sample + '.imageflow');
      await cp(resolve('sample', sample), folder, { recursive: true, filter: path => basename(path) !== 'node_modules' });
      await cp(resolve('sample/shared/photos'), join(folder, 'photos'), { recursive: true });
      await compare(sample, folder, sample === 'starter');
    }
  }
  assert.equal(failed, 0);
} catch (error) { console.log(String(error.message).slice(0, 2000)); process.exitCode = 1; } finally {
  child.stdin.write(JSON.stringify({ cmd: 'quit' }) + '\n');
  if (!await Promise.race([ended.then(() => true), sleep(15_000).then(() => false)])) { console.log('The app did not quit and is ended.'); child.kill('SIGKILL'); await ended; }
  if (!process.env.KEEP) await rm(work, { recursive: true, force: true }); else console.log(work);
}
