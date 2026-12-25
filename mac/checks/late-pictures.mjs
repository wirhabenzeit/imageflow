// Previews of a sheet whose template draws a picture from a network source that answers late, as a map does with its tiles
// (`<RenderedImage>`, ADR 0006), on a disposable book of three spreads and a server on this machine, not the internet (a
// template may name HTTPS origins only, so the server signs its own certificate and this run accepts it):
//  1. While the picture is still coming, every sheet gets its preview: the late one does not hold the others up.
//  2. Once it arrives, the preview of its sheet shows it, with nothing else changed or clicked.
//  3. Another launch shows that preview from the cache: the one without the picture was never kept.
//  4. When the picture cannot be drawn at all, the pass ends, and that preview is not kept either.
//  5. A sheet that is left before it has a preview and before its picture is there, and one that is left while an edit has its picture
//     drawn again, shows the picture once it arrives, and is not kept without it. In the app that opens books as documents too.
//  6. In a longer book, the picture of a sheet that is looked at is there before the sheets far from it have a preview.
// The sheets are 202 mm wide, which is not a whole number of CSS pixels and is rounded down: a viewport that grew with the
// fraction never fitted them, and each took a minute to fail.
// Usage: npm run build && bash mac/build.sh && node mac/checks/late-pictures.mjs (opens windows; the Mac must be unlocked)
// HOME and the preview cache are temporary folders. Not in the PR checks.
import assert from 'node:assert/strict';
import { execFileSync, spawn } from 'node:child_process';
import { createHash } from 'node:crypto';
import { mkdir, mkdtemp, readFile, readdir, rm, stat, writeFile } from 'node:fs/promises';
import { createServer } from 'node:https';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { createInterface } from 'node:readline';
import { setTimeout as sleep } from 'node:timers/promises';
import sharp from 'sharp';
import { copySample } from '../../desktop/sample-book.mjs';

const dir = await mkdtemp(join(tmpdir(), 'imageflow-late-pictures-'));
const home = join(dir, 'home');
await mkdir(join(home, 'tmp'), { recursive: true });
const colour = [208, 28, 139];
const edited = [28, 160, 90];
const paint = ([r, g, b]) => sharp({ create: { width: 2400, height: 2400, channels: 3, background: { r, g, b } } }).png().toBuffer();
const pictures = { plain: await paint(colour), edited: await paint(edited) };

// Answers no picture until it is released, or none at all once it is broken.
let release, held;
const hold = () => { held = new Promise((done) => { release = done; }); };
hold();
let broken = false, asked = 0, askedEdited = 0, delay = 0;
const [key, cert] = [join(dir, 'key.pem'), join(dir, 'cert.pem')];
execFileSync('/usr/bin/openssl', ['req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-days', '2', '-subj', '/CN=localhost', '-keyout', key, '-out', cert],
  { stdio: 'ignore' });
const server = createServer({ key: await readFile(key), cert: await readFile(cert) }, async (request, response) => {
  asked++;
  const isEdited = request.url.includes('edited');
  if (isEdited) askedEdited++;
  await held;
  await sleep(delay);
  response.writeHead(broken ? 500 : 200, { 'content-type': 'image/png', 'access-control-allow-origin': '*', 'cache-control': 'no-store' });
  response.end(broken ? '' : isEdited ? pictures.edited : pictures.plain);
});
await new Promise((done) => server.listen(0, '127.0.0.1', done));
const origin = 'https://127.0.0.1:' + server.address().port;

const book = join(dir, 'Late.imageflow');
await copySample(resolve('sample/starter'), book);
await writeFile(join(book, 'template/index.tsx'), `import { defineTemplate, mm, p, RenderedImage, Spread, printFormat } from 'imageflow';
export default defineTemplate({ id: 'late-pictures', version: '1', contract: 1, network: ['${origin}'],
  format: printFormat({ label: 'Late', trim: { width: mm(101), height: mm(101) }, bleed: mm(3), safe: mm(8),
    ends: 'inside-covers', pageCount: { min: 2, max: 120, step: 2 } }),
  spreads: ({ spread }) => ({
    plain: spread({ label: 'Plain', parameters: { heading: p.string({ label: 'Heading', default: 'Plain' }) },
      render: ctx => <Spread><ctx.Text parameter="heading" rect={ctx.geometry.page('left', 'safe')} /></Spread> }),
    late: spread({ label: 'Late', render: () => <Spread><RenderedImage label="Late picture" output="raster" inputs={1}
      style={{ position: 'absolute', inset: 0 }}
      draw={async ({ signal }) => {
        const response = await fetch('${origin}/picture.png', { signal });
        if (!response.ok) throw new Error('no picture');
        return await response.blob();
      }} /></Spread> }) }) });`);
const ids = ['first', 'late', 'last'];
await writeFile(join(book, 'project.json'), JSON.stringify({ schemaVersion: 1, title: 'Late', template: { id: 'late-pictures', version: '1' },
  spreads: ids.map((id) => ({ id, definition: id === 'late' ? 'late' : 'plain', params: {}, boxes: {}, elements: {} })) }));

/** `--only left`: only the fifth step, while it is being written. */
const only = process.argv.includes('--only') ? process.argv[process.argv.indexOf('--only') + 1] : undefined;
const launched = [];
async function launch(name, { documents = false } = {}) {
  const work = join(dir, name);
  const env = { ...process.env, HOME: home, CFFIXED_USER_HOME: home, TMPDIR: join(home, 'tmp') + '/', IMAGEFLOW_TEST_CONTROL: '1',
    IMAGEFLOW_PREVIEW_CACHE: join(dir, 'cache'), IMAGEFLOW_EDIT: book, IMAGEFLOW_EDIT_LAUNCH: '1' };
  delete env.IMAGEFLOW_BOOK;
  if (documents) { delete env.IMAGEFLOW_EDIT; delete env.IMAGEFLOW_EDIT_LAUNCH; await mkdir(work, { recursive: true }); }
  const child = spawn(resolve('.build/mac/ImageFlow.app/Contents/MacOS/ImageFlow'),
    ['--work', work, '--use-mock-keychain', '--disable-background-networking',
      '--ignore-certificate-errors',
      ...(documents ? ['--user-data', join(dir, 'user'), '--copies', join(dir, 'copies'), '--book', book, '-ApplePersistenceIgnoreState', 'YES'] : ['--document-service', '--node', process.execPath, '--service', resolve('mac/service/worker.mjs')])],
    { env, stdio: ['pipe', 'ignore', 'pipe'], detached: true });
  const exited = new Promise((done) => child.once('exit', done));
  let log = '', pending;
  createInterface({ input: child.stderr }).on('line', (line) => {
    if (line.startsWith('TEST ')) return pending?.(JSON.parse(line.slice(5)));
    log += line + '\n';
    if (process.env.VERBOSE) console.error(line);
  });
  child.stdin.on('error', () => {});
  const request = (inner) => new Promise((done, fail) => {
    const command = documents && inner.cmd !== 'quit' ? { cmd: 'window', book: 'Late', command: inner } : inner;
    const timer = setTimeout(() => fail(new Error('No reply to ' + command.cmd + '\n' + log.slice(-2000))), 30_000);
    pending = (result) => {
      clearTimeout(timer);
      pending = undefined;
      if (result.error) fail(new Error(result.error)); else done(result);
    };
    child.stdin.write(JSON.stringify(command) + '\n');
  });
  const app = {
    /** Where the window keeps the previews. */
    folder: work,
    request, log: () => log,
    running: () => child.exitCode === null && child.signalCode === null,
    async until(what, read, ok, timeout = 45_000) {
      const deadline = Date.now() + timeout;
      let value;
      do {
        value = await read();
        if (ok(value)) return value;
        assert.ok(app.running(), 'the app ended while waiting for ' + what + '\n' + log.slice(-2000));
        await sleep(100);
      } while (Date.now() < deadline);
      throw new Error('Timed out waiting for ' + what + ': ' + JSON.stringify(value) + '\n' + log.slice(-2000));
    },
    /** Waits until every sheet has a preview. */
    previewed: (what) => app.until(what, async () => Promise.all(ids.map((id) => stat(app.file(id)).then(() => true, () => false))),
      (found) => found.every(Boolean)),
    file: (id) => join(app.folder, 'spread-' + createHash('sha256').update(id).digest('hex') + '.png'),
    /** Whether the sheet's preview, in the file the sidebar and the canvas draw, shows the picture at its centre. */
    async shows(id, expected = colour) {
      try {
        const { data, info } = await sharp(await readFile(app.file(id))).removeAlpha().raw().toBuffer({ resolveWithObject: true });
        const at = 3 * (Math.floor(info.height / 2) * info.width + Math.floor(info.width / 4));
        return expected.every((value, channel) => Math.abs(data[at + channel] - value) < 12);
      } catch { return false; } // Missing, or replaced while it was read.
    },
    passes: () => (log.match(/^Preview pass finished/gm) ?? []).length,
    cached: () => Number(/Preview cache: (\d+) of \d+ sheets cached/.exec(log)?.[1] ?? NaN),
    async quit() {
      await request({ cmd: documents ? 'quit' : 'close' }).catch(() => {});
      assert.equal(await Promise.race([exited, sleep(20_000, 'still running', { ref: false })]), 0, 'the app quits\n' + log.slice(-2000));
      assert.equal(/Preview failed|Previews failed/.test(log), false, 'a preview failed\n' + log.slice(-2000));
    },
    finish() { if (app.running()) { try { process.kill(-child.pid, 'SIGKILL'); } catch { /* gone */ } } },
  };
  launched.push(app);
  return app;
}

/** The previews kept for the next launch. */
const kept = async () => (await readdir(join(dir, 'cache'), { recursive: true }).catch(() => [])).filter((name) => name.endsWith('.png')).length;

/** A sheet is opened and left before its picture is there: at first before it has any preview, then after an edit. */
async function leftEarly(documents, asks) {
  const name = documents ? 'left-document' : 'left';
  const how = documents ? 'a book opened as a document' : 'the book';
  await rm(join(dir, 'cache'), { recursive: true, force: true });
  const project = await readFile(join(book, 'project.json'), 'utf8');
  hold();
  askedEdited = 0;
  const app = await launch(name, { documents });
  const sidebar = () => app.request({ cmd: 'sidebar', op: 'state' }).catch(() => ({}));
  const open = async (sheet) => {
    await app.request({ cmd: 'sidebar', op: 'select', sheet });
    await app.until('sheet ' + sheet + ' in the editor', sidebar, (state) => state.ready && state.selection === sheet);
  };
  const left = () => (app.log().match(/^preview spread 2:/gm) ?? []).length;
  if (asks) {
    await app.until('the trust question', () => app.request({ cmd: 'trust', op: 'state' }).catch(() => ({})), (value) => value.asking);
    await app.request({ cmd: 'trust', op: 'answer', trust: true });
  }
  await app.until('the book', sidebar, (state) => state.ready);
  // A document's window has a folder of its own.
  if (documents) app.folder = join(app.folder, 'windows', (await readdir(join(app.folder, 'windows')))[0]);
  await open(1);
  assert.equal(await stat(app.file('late')).then(() => true, () => false), false, 'the sheet had a preview before it was left');
  await open(2);
  await app.until('the picture of the sheet as it was left', async () => left(), (count) => count === 1);
  await app.previewed('a preview of every sheet');
  await sleep(1000);
  assert.equal(await app.shows('late'), false, 'the picture has not arrived');
  assert.ok(await kept() < ids.length, 'the preview without its picture was kept');
  release();
  await app.until('the preview of a sheet left early to show its picture, in ' + how, () => app.shows('late'), Boolean, 20_000);

  hold();
  await open(1);
  await app.request({ cmd: 'inspector', op: 'set', key: 'shade', value: 'edited' });
  await app.until('the edited picture to be asked for', async () => askedEdited, (count) => count > 0);
  await app.until('the edited sheet in the editor', sidebar, (state) => state.ready && state.selection === 1);
  await open(2);
  await sleep(500);
  assert.equal(await app.shows('late', edited), false, 'the edited picture has not arrived');
  release();
  await app.until('the preview of an edited sheet left early to show its picture, in ' + how, () => app.shows('late', edited), Boolean, 20_000);
  await app.quit();
  await writeFile(join(book, 'project.json'), project);
  console.log(`A sheet left before its picture was there, in ${how}: its preview shows the picture, also after an edit`);
}

try {
  if (only !== 'left') {
    const first = await launch('first');
    await first.until('the trust question', () => first.request({ cmd: 'trust', op: 'state' }), (value) => value.asking);
    await first.request({ cmd: 'trust', op: 'answer', trust: true });
    await first.previewed('a preview of every sheet while the picture is held back');
    await first.until('the picture to be asked for', async () => asked, (count) => count > 0);
    assert.equal(await first.shows('late'), false, 'the picture has not arrived');
    release();
    await first.until('the preview to show the late picture', () => first.shows('late'), Boolean);
    await first.until('the pass to end', async () => first.passes(), (count) => count > 0);
    await first.quit();
    console.log('A late picture: it held no other sheet up, and its sheet’s preview shows it');

    // Trusted from the start, as any launch after the first: the previews of this one are kept.
    const second = await launch('second');
    await second.until('the pass to end', async () => second.passes(), (count) => count > 0);
    assert.equal(await second.shows('late'), true, 'the next launch shows the picture');
    await second.quit();
    const third = await launch('third');
    await third.until('the pass to end', async () => third.passes(), (count) => count > 0);
    assert.equal(third.cached(), ids.length, 'every preview was kept');
    assert.equal(await third.shows('late'), true, 'the kept preview shows the picture');
    await third.quit();
    console.log('Kept previews: all of them, with the picture');

    // No picture kept from before, and a source that fails.
    await rm(join(dir, 'cache'), { recursive: true, force: true });
    await writeFile(join(book, 'template/index.tsx'), (await readFile(join(book, 'template/index.tsx'), 'utf8')).replace('inputs={1}', 'inputs={2}'));
    broken = true;
    const fourth = await launch('fourth');
    await fourth.until('the pass to end', async () => fourth.passes(), (count) => count > 0);
    assert.equal(await fourth.shows('late'), false);
    await fourth.quit();
    broken = false;
    const fifth = await launch('fifth');
    await fifth.until('the pass to end', async () => fifth.passes(), (count) => count > 0);
    assert.equal(fifth.cached(), ids.length - 1, 'the preview without its picture was kept');
    assert.equal(await fifth.shows('late'), true, 'drawn once the source answers');
    await fifth.quit();
    console.log('A picture that failed: its preview was not kept, and the next launch drew it');
  }

  // Its first preview takes its page a while, so that the user is on the sheet, and off it again, before.
  const source = await readFile(join(book, 'template/index.tsx'), 'utf8');
  await writeFile(join(book, 'template/index.tsx'), 'let slowed = false;\n' + source.replace(/inputs=\{\d\}/, 'inputs={[3, ctx.params.shade]}')
    .replace("label: 'Late', render: () => <Spread>", `label: 'Late', parameters: { shade: p.string({ label: 'Shade', default: 'plain' }) }, render: ctx => {
      const page = globalThis as any;
      const query = new URLSearchParams(page.location?.search);
      if (!slowed && page.document && page.top === page && query.get('view') === 'sheet') {
        slowed = true;
        const until = page.performance.now() + 4000;
        while (page.performance.now() < until);
      }
      return <Spread>`)
    .replace('/picture.png\'', "/picture.png?' + ctx.params.shade")
    .replace('</Spread> }) }) });', '</Spread>; } }) }) });'));
  broken = false;
  await leftEarly(false, only === 'left');
  await leftEarly(true, true);
  await writeFile(join(book, 'template/index.tsx'), source);

  if (only !== 'left') {
    // Many sheets out of view, whose previews are quick.
    await rm(join(dir, 'cache'), { recursive: true, force: true });
    const project = JSON.parse(await readFile(join(book, 'project.json'), 'utf8'));
    const far = Array.from({ length: 60 }, (_, index) => 'far-' + index);
    project.spreads.push(...far.map((id) => ({ id, definition: 'plain', params: {}, boxes: {}, elements: {} })));
    await writeFile(join(book, 'project.json'), JSON.stringify(project));
    delay = 700; // Too late for the first look at the sheet.
    const sixth = await launch('sixth');
    await sixth.until('the late picture in a longer book', () => sixth.shows('late'), Boolean);
    const without = (await Promise.all(far.map((id) => stat(sixth.file(id)).then(() => false, () => true)))).filter(Boolean).length;
    assert.ok(without > 0, 'the picture of a visible sheet waited for every sheet out of view');
    await sixth.until('the pass to end', async () => sixth.passes(), (count) => count > 0);
    await sixth.quit();
    console.log(`A longer book: the visible picture was there with ${without} of ${far.length} far sheets still to draw`);
  }
  console.log('late-pictures passed');
} finally {
  for (const app of launched) app.finish();
  server.closeAllConnections();
  server.close();
  await rm(dir, { recursive: true, force: true, maxRetries: 5 }).catch(() => {});
}
