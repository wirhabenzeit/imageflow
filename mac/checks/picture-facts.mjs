// A book with pictures of Lightroom Classic in the app with `--swift-document`, launched twice: the first launch fetches the pictures, and the
// app's own session writes what was learned into `assets-meta.json`; the second fetches none, and Lightroom connecting changes
// nothing on the page. Lightroom is a stand-in (tests/lightroom-fake.ts): no real one, no Photos library and none of the
// account's own ImageFlow folders is touched. How many are fetched after edits is in tests/mac-service-picture-facts.test.ts.
// Usage: npm run build && bash mac/build.sh [--webkit] && node mac/checks/picture-facts.mjs [--webkit]
// It opens a window; a locked screen is enough.
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { access, mkdir, mkdtemp, readFile, realpath, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { createInterface } from 'node:readline';
import { setTimeout as sleep } from 'node:timers/promises';
import { pathToFileURL } from 'node:url';
import { build } from 'esbuild';
import { copySample } from '../../desktop/sample-book.mjs';

const webkit = process.argv.includes('--webkit');
const bundle = resolve(webkit ? '.build/mac-webkit' : '.build/mac', 'ImageFlow.app');
const work = await realpath(await mkdtemp(join(tmpdir(), 'imageflow-picture-facts-')));
const folder = join(work, 'Pictures.imageflow'), user = join(work, 'user'), bridge = join(user, 'lightroom-bridge.json');
const count = 6;

async function until(what, read, seconds = 30) {
  for (const end = Date.now() + seconds * 1000; ;) {
    const value = await read();
    if (value) return value;
    if (Date.now() > end) throw new Error('Not within ' + seconds + ' s: ' + what);
    await sleep(50);
  }
}
const manifest = async name => JSON.parse(await readFile(join(folder, name), 'utf8'));

let child, log = '';
async function launch(name) {
  const pending = new Map(), home = join(work, name);
  let next = 1;
  await mkdir(home, { recursive: true });
  // The plugin's file is of the run before.
  await rm(bridge, { force: true });
  child = spawn(join(bundle, 'Contents/MacOS/ImageFlow'), ['--work', home, '--node', process.execPath, '--service', resolve('mac/service/worker.mjs'), '--swift-document',
    '--user-data', join(work, 'home'), '--copies', join(work, 'copies'), ...(webkit ? [] : ['--use-mock-keychain', '--disable-background-networking']),
    '--book', folder, '-ApplePersistenceIgnoreState', 'YES'],
  { env: { ...process.env, IMAGEFLOW_TEST_CONTROL: '1', IMAGEFLOW_PREVIEW_CACHE: join(work, 'cache'), IMAGEFLOW_SERVICE_USER_DATA: user }, stdio: ['pipe', 'ignore', 'pipe'] });
  const ended = new Promise(done => child.on('exit', done));
  createInterface({ input: child.stderr }).on('line', line => {
    log += line + '\n';
    if (!line.startsWith('TEST ')) return;
    const reply = JSON.parse(line.slice(5));
    pending.get(reply.id)?.(reply);
    pending.delete(reply.id);
  });
  const request = command => new Promise((done, fail) => {
    const id = next++, timer = setTimeout(() => fail(new Error('No answer to ' + JSON.stringify(command))), 40_000);
    pending.set(id, reply => { clearTimeout(timer); if (reply.error) fail(new Error(reply.error)); else done(reply); });
    child.stdin.write(JSON.stringify({ ...command, id }) + '\n');
  });
  const tell = command => request({ cmd: 'window', book: 'Pictures', command });
  await until('the sheet is in the editor', async () => {
    const document = (await request({ cmd: 'state' })).documents.find(one => one.book === 'Pictures');
    return document?.page && (await tell({ cmd: 'sidebar', op: 'state' })).ready;
  }, 60);
  return {
    evaluate: async script => JSON.parse((await tell({ cmd: 'eval', script })).result),
    document: async () => (await request({ cmd: 'state' })).documents.find(one => one.book === 'Pictures'),
    async quit() { await request({ cmd: 'quit' }); await ended; },
  };
}
/** The jobs that asked for pixels, by picture. */
const fetched = lightroom => lightroom.jobs.filter(({ type }) => type === 'thumbnails' || type === 'render').flatMap(job => job.photos ?? job.uuids).length;
/** Counts what the page is told of the book and how often a frame reads it again. */
const watch = `(() => {
  const api = window.imageflow, seen = window.__seen = { reads: 0, sheet: document.querySelector('iframe') };
  const { renderData } = api;
  api.renderData = (...args) => { seen.reads += 1; return renderData(...args); };
  new MutationObserver(() => { if (document.querySelector('iframe') !== seen.sheet) seen.replaced = true; }).observe(document.body, { subtree: true, childList: true });
  return JSON.stringify(!!seen.sheet);
})()`;
const seen = `JSON.stringify({ reads: window.__seen.reads, replaced: !!window.__seen.replaced })`;

try {
  await access(join(bundle, 'Contents/MacOS/ImageFlow'));
  await build({ entryPoints: [resolve('tests/lightroom-fake.ts')], bundle: true, platform: 'node', format: 'esm', packages: 'external', outfile: resolve('.build/unit/lightroom-fake.mjs'), logLevel: 'error' });
  const { FakeLightroom, catalogId, uuid } = await import(pathToFileURL(resolve('.build/unit/lightroom-fake.mjs')));
  await copySample(resolve('sample/starter'), folder);
  const photos = await manifest('photos.json'), project = await manifest('project.json');
  const ids = Array.from({ length: count }, (_, index) => 'lr' + index);
  ids.forEach((id, index) => { photos[id] = { title: id, lightroom: { catalog: catalogId, uuid: uuid(index), name: 'DSC_' + index + '.ARW' } }; });
  const boxes = project.spreads.flatMap(spread => [spread, ...Object.values(spread.pages ?? {})]).flatMap(one => Object.values(one.boxes ?? {})).filter(box => box?.photo);
  assert.ok(boxes.length >= 2, 'the starter has too few photos');
  boxes.slice(0, 2).forEach((box, index) => { box.photo = ids[index]; });
  await writeFile(join(folder, 'photos.json'), JSON.stringify(photos));
  await writeFile(join(folder, 'project.json'), JSON.stringify(project));
  const lightroomNow = () => {
    const lightroom = new FakeLightroom(bridge, '1.3.1');
    ids.forEach((id, index) => lightroom.add(index, { color: '#' + (0x204060 + index * 4099).toString(16) }));
    return lightroom;
  };
  const connect = async lightroom => { await until('the bridge file', () => access(bridge).then(() => true, () => false)); await lightroom.connect(); };

  let app = await launch('first'), lightroom = lightroomNow();
  await connect(lightroom);
  const facts = await until('the facts are in the book', async () => {
    const { assets } = await manifest('assets-meta.json').catch(() => ({ assets: {} }));
    return ids.every(id => assets[id]?.revisions) && assets;
  }, 60);
  // The session took its own write for no edit and no change from outside.
  const after = await app.document();
  assert.deepEqual([after.unsaved, after.dot, after.problem ?? null], [false, false, null]);
  assert.deepEqual(await manifest('project.json'), project);
  assert.equal(fetched(lightroom), count);
  console.log(`ok   first launch: ${count} fetched, and the app wrote their facts into the book`);
  await app.quit();
  await lightroom.quit(true);

  app = await launch('second');
  lightroom = lightroomNow();
  assert.equal(await app.evaluate(watch), true, 'the page has a sheet');
  await sleep(1500);
  const before = await app.evaluate(seen);
  await connect(lightroom);
  await until('Lightroom was asked', () => lightroom.jobs.some(({ type }) => type === 'metadata'));
  // The service waits 0.2 s before it reads the book again.
  await sleep(4000);
  assert.equal(fetched(lightroom), 0);
  assert.deepEqual(await app.evaluate(seen), before, 'the page drew nothing for the connection');
  assert.deepEqual((await manifest('assets-meta.json')).assets, facts);
  console.log('ok   second launch: 0 fetched, and Lightroom connecting changed nothing on the page');
  await app.quit();
  await lightroom.quit(true);
} catch (error) {
  console.log('FAIL ' + (error.stack ?? error) + '\n' + log.slice(-3000));
  process.exitCode = 1;
} finally {
  if (child?.exitCode === null && child.signalCode === null) child.kill('SIGKILL');
  await rm(work, { recursive: true, force: true, maxRetries: 5, retryDelay: 200 });
}
process.exit();
