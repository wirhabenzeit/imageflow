// A book whose template is not one of the app's own, and declares a site it loads maps from, asks once whether to trust it
// (ADR 0006), as the Electron app does, and the sites are allowed only when the user agrees. The question is a sheet on the
// book window; the book opens and renders without waiting for it. Nothing here reaches the internet: it holds what the
// service allows (the sites in the editor's summary, and the frames loading again under them), not what a server answers.
//
//  1. A book edited in place, "Not Now": the sheet has Electron's wording and buttons and names the declared sites, the
//     book is open and rendered while it is up, no site is allowed, and nothing is written to the desktop app's store.
//  2. The same book, "Trust This Book": the sites are allowed, the editor and the previews load again under a new
//     revision, and the approvals and the trust mark are in the desktop app's store (`source-access`).
//  3. The same book opened again asks nothing and has the sites from the first revision on.
//     Every launch shares one preview cache (the on-disk previews a reopened book shows at once): the launch after trusting
//     must not show the previews the untrusted launch drew, which have no map tiles, but those drawn after the answer.
//  4. A disposable copy of that book (`IMAGEFLOW_BOOK`) is another folder: it asks again, and its answer is kept in its own
//     workspace, so the desktop app's store holds exactly what it did and the copy's work folder takes the rest away.
//  5. The same for books that the app edits itself, where the app asks and keeps the answer: swift-trust.mjs.
//
// Usage: npm run build && bash mac/build.sh && node mac/checks/template-trust.mjs [--only service|swift] (opens windows; the Mac must be unlocked).
// HOME is a temporary folder: neither the app nor its service touches the account's own ImageFlow folder.
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { cp, mkdir, mkdtemp, readFile, readdir, rm, stat, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { createInterface } from 'node:readline';
import { setTimeout as sleep } from 'node:timers/promises';
import { fileURLToPath } from 'node:url';
import { checkSwiftTrust } from './swift-trust.mjs';

const root = resolve(fileURLToPath(new URL('../..', import.meta.url)));
const dir = await mkdtemp(join(tmpdir(), 'imageflow-template-trust-'));
const home = join(dir, 'home');
const store = join(home, 'Library', 'Application Support', 'ImageFlow', 'source-access');
const bundle = join(root, '.build/mac/ImageFlow.app');
const launched = [];
const only = process.argv.includes('--only') ? process.argv[process.argv.indexOf('--only') + 1] : undefined;

// What the starter's template declares, read from its own source: the book below is the starter with its template edited,
// so that its hash is nobody's and the app trusts it for nothing.
const sources = join(root, 'tests/compat/books/starter/template/map-styles.ts');
const text = await readFile(sources, 'utf8');
const declared = ['mapOrigin', 'elevationOrigin'].map((name) => new RegExp('export const ' + name + " = '([^']+)'").exec(text)?.[1]);
assert.ok(declared.every(Boolean), 'the starter template declares its two sites');

const book = join(dir, 'Theirs.imageflow');
await mkdir(join(home, 'tmp'), { recursive: true });
await cp(join(root, 'tests/compat/books/starter'), book, { recursive: true });
const template = join(book, 'template/index.tsx');
await writeFile(template, (await readFile(template, 'utf8')) + "\n// A change that makes this template nobody's own.\n");

/** What the desktop app's store holds: every file's text, in one string, and how many files there are. */
async function stored() {
  const names = (await readdir(store).catch(() => [])).filter((name) => name.endsWith('.json')).sort();
  const texts = await Promise.all(names.map((name) => readFile(join(store, name), 'utf8')));
  return { names, text: texts.join('\n') };
}

async function launch(label, { copy = false } = {}) {
  const env = { ...process.env, HOME: home, CFFIXED_USER_HOME: home, TMPDIR: join(home, 'tmp') + '/',
    IMAGEFLOW_TEST_CONTROL: '1', IMAGEFLOW_PREVIEW_CACHE: join(dir, 'cache') };
  delete env.IMAGEFLOW_BOOK;
  delete env.IMAGEFLOW_EDIT;
  if (copy) env.IMAGEFLOW_BOOK = book;
  else Object.assign(env, { IMAGEFLOW_EDIT: book, IMAGEFLOW_EDIT_LAUNCH: '1' });
  const child = spawn(join(bundle, 'Contents/MacOS/ImageFlow'),
    ['--work', join(dir, label, 'work'), '--document-service', '--node', process.execPath, '--service', join(root, 'mac/service/worker.mjs'),
      '--use-mock-keychain', '--disable-background-networking'],
    { env, stdio: ['pipe', 'ignore', 'pipe'], detached: true });
  const exited = new Promise((done) => child.once('exit', done));
  let log = '';
  let pending;
  createInterface({ input: child.stderr }).on('line', (line) => {
    if (line.startsWith('TEST ')) return pending?.(JSON.parse(line.slice(5)));
    log += line + '\n';
    if (process.env.VERBOSE) console.error(line);
  });
  child.stdin.on('error', () => {});
  const request = (command, timeout = 60_000) => new Promise((done, fail) => {
    const timer = setTimeout(() => fail(new Error('No reply to ' + JSON.stringify(command))), timeout);
    pending = (result) => {
      clearTimeout(timer);
      pending = undefined;
      if (result.error) fail(new Error(result.error + ' (' + JSON.stringify(command) + ')'));
      else done(result);
    };
    child.stdin.write(JSON.stringify(command) + '\n');
  });
  const app = {
    child, label, request, log: () => log,
    running: () => child.exitCode === null && child.signalCode === null,
    async until(what, read, ok, timeout = 120_000) {
      const deadline = Date.now() + timeout;
      let value;
      do {
        value = await read();
        if (ok(value)) return value;
        assert.ok(app.running(), 'the app ended while waiting for ' + what + '\n' + log.slice(-3000));
        await sleep(100);
      } while (Date.now() < deadline);
      throw new Error('Timed out waiting for ' + what + ': ' + JSON.stringify(value)?.slice(0, 1500) + '\n' + log.slice(-3000));
    },
    sidebar: () => request({ cmd: 'sidebar', op: 'state' }),
    trust: (op = 'state', args = {}) => request({ cmd: 'trust', op, ...args }),
    /** The book shown: opened, its previews drawn, the live editor on its sheet. */
    settled: (what = 'the book to settle') => app.until(what, app.sidebar, (state) => state.ready && state.rendered && state.aligned),
    /** The sites the editor's own summary of the book allows, which is what its render frames, the previews, the check and the
     *  export load under: read from the editor page, which asks the service. */
    async sites() {
      await request({ cmd: 'eval', script: `window.__sites = undefined; window.imageflow.currentProject().then((reply) => {
        window.__sites = JSON.stringify(reply.value?.network ?? null); }); 0` });
      const reply = await app.until('the editor to say which sites are allowed', () => request({ cmd: 'eval', script: `window.__sites ?? ''` }),
        (value) => value.result !== '');
      return JSON.parse(reply.result);
    },
    /** The revision the live frame shows. */
    async frame() {
      const reply = await request({ cmd: 'eval', script: `(() => {
        const frame = document.querySelector('iframe.canvas-live-frame[data-current][data-ready]');
        return frame ? frame.dataset.revision : '';
      })()` });
      return reply.result;
    },
    async quit() {
      await request({ cmd: 'close' }, 10_000).catch(() => {});
      const code = await Promise.race([exited, sleep(30_000, 'still running', { ref: false })]);
      assert.equal(code, 0, 'the app did not quit cleanly: ' + code + '\n' + log.slice(-2000));
    },
    finish() {
      if (app.running()) { try { process.kill(-child.pid, 'SIGKILL'); } catch { /* gone */ } }
    },
  };
  launched.push(app);
  return app;
}

/** Waits for the question, and checks that it is Electron's, naming the sites the template declares. */
async function question(app) {
  const asked = await app.until('the question', () => app.trust(), (value) => value.asking && value.sheet, 150_000);
  assert.equal(asked.message, 'Trust this book’s template?');
  assert.deepEqual(asked.buttons, ['Trust This Book', 'Not Now']);
  assert.deepEqual([...asked.origins].sort(), [...declared].sort());
  assert.equal(asked.detail, 'Its template contains code that loads maps or data from:\n' + asked.origins.join('\n') +
    '\n\nTrust only books you made or got from someone you trust. A trusted book does not ask again, even when its template changes.');
  return asked;
}

/** How many sheets the launch took from the preview cache at its first pass. */
const cached = (app) => {
  const found = /Preview cache: (\d+) of (\d+) sheets cached/.exec(app.log());
  assert.ok(found, 'the launch reported its preview cache\n' + app.log().slice(-2000));
  return Number(found[1]);
};

/** When each preview in the cache was drawn. A preview that is only linked to another name keeps its time. */
async function drawnAt() {
  const names = (await readdir(join(dir, 'cache'), { recursive: true })).filter((name) => /(^|\/)sheet-[^/]*\.png$/.test(name));
  return Promise.all(names.map(async (name) => ({ name, time: (await stat(join(dir, 'cache', name))).mtimeMs })));
}

const results = [];
const note = (message) => { results.push(message); console.log(message); };

try {
  if (only !== 'swift') {
    // 1. Not Now -------------------------------------------------------------------------------------------------------------
    const first = await launch('first');
    await question(first);
    // The sheet is still up: the book opens, renders and shows its editor without waiting for it.
    const shown = await first.settled('the book to open under the sheet');
    assert.equal((await first.trust()).asking, true, 'the question waits for the user');
    assert.deepEqual(await first.sites(), [], 'no site is allowed while the question waits');
    const before = await first.frame();
    assert.ok(before, 'the live editor shows a revision');
    assert.equal((await first.trust('answer', { trust: false })).asking, false, 'the sheet goes');
    await sleep(1500);
    assert.deepEqual(await first.sites(), [], 'Not Now allows no site');
    assert.equal(await first.frame(), before, 'the frames stay as they are');
    assert.deepEqual((await first.settled()).ids, shown.ids);
    assert.equal((await first.trust()).asking, false, 'it is not asked again');
    assert.equal((await stored()).text.includes('network:'), false, 'Not Now writes no approval');
    assert.equal(cached(first), 0, 'the first launch has nothing cached');
    await first.quit();
    note('Not Now: the book opened and rendered under the sheet, no site was allowed and nothing was stored');

    // 2. Trust This Book -----------------------------------------------------------------------------------------------------
    const second = await launch('second');
    await question(second);
    await second.settled('the book to open under the sheet');
    assert.ok(cached(second) > 0, 'still untrusted, the book shows the previews the first launch drew');
    const unchanged = await second.frame();
    const revision = (await second.sidebar()).revision;
    const passes = () => second.log().split('Preview pass finished').length - 1;
    await second.until('the previews of before the answer', async () => passes(), (count) => count > 0);
    const early = await drawnAt(), drawnBefore = passes(), answered = Date.now();
    assert.ok(early.length > 0 && early.every(({ time }) => time < answered), 'the previews in the cache are those without the sites');
    await second.trust('answer', { trust: true });
    await second.until('the sites to be allowed', () => second.sites(), (sites) => sites.length === declared.length);
    assert.deepEqual([...(await second.sites())].sort(), [...declared].sort());
    const now = await second.until('the frames to load again', async () => ({ frame: await second.frame(), state: await second.sidebar() }),
      ({ frame, state }) => frame && frame !== unchanged && state.ready && state.rendered && state.aligned);
    assert.notEqual(now.state.revision, revision, 'the previews were drawn again for a new revision');
    assert.equal(now.frame, now.state.revision, 'the live frame shows that revision');
    const approved = await stored();
    for (const site of declared) assert.ok(approved.text.includes('network:' + site), 'the approval of ' + site + ' is in the desktop app\'s store');
    assert.ok(approved.text.includes('trust:book'), 'the book is marked as trusted there');
    await second.until('all previews to be drawn with the sites', async () => passes(), (count) => count > drawnBefore);
    const kept = await second.until('the previews to be kept', drawnAt, (files) => files.length === early.length && files.every(({ time }) => time > answered), 20_000);
    assert.ok(kept.every(({ name }) => !early.some((other) => other.name === name)), 'no preview keeps the name it had without the sites');
    await second.quit();
    note('Trust This Book: the sites were allowed, the frames and previews loaded again under a new revision, the store has the approvals');

    // 3. Opened again --------------------------------------------------------------------------------------------------------
    const third = await launch('third');
    await third.settled('the book to open again');
    // Those drawn before have no map tiles. They are gone, so what it shows was drawn after the answer.
    assert.equal(cached(third), kept.length, 'trusted, the book shows the previews drawn since');
    assert.ok((await drawnAt()).every(({ time }) => time > answered), 'and none of those drawn before it was');
    assert.deepEqual([...(await third.sites())].sort(), [...declared].sort(), 'the sites are allowed from the first revision');
    await sleep(3000);
    assert.equal((await third.trust()).asking, false, 'a trusted book asks nothing');
    await third.quit();
    note('Opened again: nothing was asked, the sites were allowed at once');

    // 4. A disposable copy ---------------------------------------------------------------------------------------------------
    const approvals = await stored();
    const copy = await launch('copy', { copy: true });
    await question(copy);
    await copy.settled('the copy to open under the sheet');
    assert.deepEqual(await copy.sites(), []);
    await copy.trust('answer', { trust: true });
    await copy.until('the sites to be allowed', () => copy.sites(), (sites) => sites.length === declared.length);
    assert.deepEqual(await stored(), approvals, 'the copy wrote nothing into the desktop app\'s store');
    await copy.quit();
    note('A disposable copy: asked again, allowed the sites, and left the desktop app\'s store as it was');
  }

  // 5. Books as documents. The one above was trusted in the desktop app's store.
  if (only !== 'service') await checkSwiftTrust({ dir, note, ...(only ? {} : { trusted: book, electron: join(home, 'Library', 'Application Support', 'ImageFlow') }) });

  console.log('\ntemplate-trust: ' + results.length + ' scenarios passed');
} catch (error) {
  for (const app of launched) console.error('--- app ' + app.label + ' log (tail) ---\n' + app.log().slice(-3000));
  throw error;
} finally {
  for (const app of launched) app.finish();
  await rm(dir, { recursive: true, force: true, maxRetries: 5 });
}
