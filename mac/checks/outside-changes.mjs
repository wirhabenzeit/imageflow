// Headless check of changes made to a book from outside the document service (another editor, a sync, an agent):
// the service loads the book again, the embedded page follows and the worker says so in unrequested `changed`
// lines, while the service's own writes produce none. The book is opened in place, in temporary folders, with a
// temporary HOME; the page runs in a Playwright Chromium instead of the app.
// Usage: npm run build && node mac/checks/outside-changes.mjs
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { access, cp, mkdtemp, readFile, readdir, realpath, rm, writeFile } from 'node:fs/promises';
import { homedir, tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { createInterface } from 'node:readline';
import { chromium } from 'playwright-core';
import sharp from 'sharp';

const root = fileURLToPath(new URL('../../', import.meta.url));

async function findChromium() {
  if (process.env.PLAYWRIGHT_CHROMIUM_EXECUTABLE) return process.env.PLAYWRIGHT_CHROMIUM_EXECUTABLE;
  const cache = join(homedir(), 'Library', 'Caches', 'ms-playwright');
  let names = [];
  try { names = await readdir(cache); } catch { /* use Playwright's default lookup */ }
  for (const name of names.filter((entry) => /^chromium-\d+$/.test(entry)).sort((a, b) => Number(b.split('-')[1]) - Number(a.split('-')[1]))) {
    for (const arch of ['chrome-mac-arm64', 'chrome-mac-x64']) {
      const candidate = join(cache, name, arch, 'Google Chrome for Testing.app', 'Contents', 'MacOS', 'Google Chrome for Testing');
      try { await access(candidate); return candidate; } catch { /* try next */ }
    }
  }
  return undefined;
}

const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
// Longer than the watcher's debounce and a load of this book.
const settle = () => sleep(1500);

const work = await realpath(await mkdtemp(join(tmpdir(), 'imageflow-outside-changes-')));
const book = join(work, 'Mine.imageflow');
await cp(join(root, 'tests/compat/books/starter'), book, { recursive: true });
const projectPath = join(book, 'project.json');
const readProject = async () => JSON.parse(await readFile(projectPath, 'utf8'));
const writeProject = (project) => writeFile(projectPath, JSON.stringify(project, null, 2) + '\n');
const editProject = async (change) => {
  const project = await readProject();
  change(project);
  await writeProject(project);
};
const env = { ...process.env, HOME: join(work, 'home'), IMAGEFLOW_EDIT: book, IMAGEFLOW_EDIT_LAUNCH: '1' };
delete env.IMAGEFLOW_BOOK;
const worker = spawn(process.execPath, [join(root, 'mac/service/worker.mjs'), join(work, 'edits')], { cwd: root, env, stdio: 'pipe' });
let stderr = '';
worker.stderr.setEncoding('utf8');
worker.stderr.on('data', (chunk) => { stderr += chunk; });
const exited = new Promise((resolve) => worker.on('exit', (code, signal) => resolve({ code, signal })));

// The unrequested `changed` lines, in order, and the replies by their command id.
const changes = [];
const pending = new Map();
let resolveHello;
const hello = new Promise((resolve) => { resolveHello = resolve; });
createInterface({ input: worker.stdout }).on('line', (line) => {
  const message = JSON.parse(line);
  if (message.id === 0) resolveHello(message);
  else if (message.id === null && message.changed) changes.push(message);
  else pending.get(message.id)?.(message);
});
let nextId = 1;
function command(fields) {
  const id = nextId++;
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => reject(new Error('No reply to ' + fields.action + '. ' + stderr)), 90000);
    pending.set(id, (message) => { clearTimeout(timer); pending.delete(id); resolve(message); });
    worker.stdin.write(JSON.stringify({ id, ...fields }) + '\n');
  });
}
async function succeed(fields) {
  const reply = await command(fields);
  assert.equal(reply.error, undefined, fields.action + ' ' + (fields.op ?? '') + ': ' + reply.error);
  return reply;
}

/** The next change the service reports as finished (a book or an error), with whether it was announced as quiet. */
async function nextChange() {
  const deadline = Date.now() + 30000;
  let quiet;
  for (;;) {
    while (changes.length) {
      const message = changes.shift();
      if (message.changed.building) { quiet = !!message.changed.quiet; continue; }
      return { ...message, quiet };
    }
    assert.ok(Date.now() < deadline, 'no outside change was reported. ' + stderr);
    await sleep(50);
  }
}
async function loaded() {
  const change = await nextChange();
  assert.equal(change.changed.error, undefined, change.changed.error);
  assert.ok(change.previews.every((url) => url.includes('/render/' + change.revision + '?')));
  assert.equal(change.previews.length, change.sidebar.ids.length);
  assert.ok(change.history && change.assets && change.book);
  return change;
}
async function noChange(after) {
  await settle();
  assert.deepEqual(changes.map(({ changed }) => changed), [], after + ' was reported as an outside change');
}

let browser;
let exitCode = 0;
try {
  const start = await hello;
  assert.ok(start.url, 'the service did not open the book: ' + start.error + stderr);
  browser = await chromium.launch({ headless: true, executablePath: await findChromium() });
  const page = await browser.newPage({ viewport: { width: 900, height: 455 }, deviceScaleFactor: 1 });
  page.setDefaultTimeout(30000);
  const pageErrors = [];
  page.on('pageerror', (error) => pageErrors.push(error.message));
  const liveFrame = 'iframe.canvas-live-frame[data-current][data-ready]';
  const sheetFrame = () => page.frameLocator(liveFrame);
  const showsRevision = (revision) => page.waitForFunction(({ selector, revision }) =>
    document.querySelector(selector)?.dataset.revision === revision, { selector: liveFrame, revision }, { timeout: 60000 });
  const heading = () => sheetFrame().locator('[data-edit="heading"]').first();
  const headingSays = async (text) => {
    const deadline = Date.now() + 30000;
    let shown;
    do {
      shown = await heading().innerText({ timeout: 1000 }).catch(() => undefined);
      if (shown?.trim().toLowerCase() === text.toLowerCase()) return;
      await sleep(100);
    } while (Date.now() < deadline);
    assert.fail('the live sheet shows ' + JSON.stringify(shown) + ', not ' + JSON.stringify(text));
  };

  // Sheet 0 is the cover; the title spread follows it.
  await page.goto(start.url + '?sheet=1', { waitUntil: 'domcontentloaded' });
  await succeed({ action: 'open', sheet: 1 });
  await page.waitForSelector(liveFrame, { timeout: 60000 });
  await noChange('opening the book');

  // An outside edit of project.json reaches the page and the app.
  await editProject((project) => {
    project.title = 'Renamed outside';
    project.spreads[0].params.heading = 'Outside heading';
  });
  let change = await loaded();
  assert.notEqual(change.revision, start.revision);
  assert.equal(change.quiet, false);
  assert.equal(change.sidebar.book.title, 'Renamed outside');
  await showsRevision(change.revision);
  await headingSays('Outside heading');
  await succeed({ action: 'finish', sheet: 1 });
  await noChange('one outside edit');

  // Spreads moved outside while a sheet is open: an edit chosen against the old sheets is refused, then applies.
  await succeed({ action: 'open', sheet: 1 });
  const before = change;
  await editProject((project) => { project.spreads.splice(2, 0, ...project.spreads.splice(1, 1)); });
  change = await loaded();
  const moved = [...before.sidebar.ids];
  moved.splice(3, 0, ...moved.splice(2, 1));
  assert.deepEqual(change.sidebar.ids, moved);
  await succeed({ action: 'finish', sheet: 1 });
  const swap = change.sidebar.swappable.indexOf(true);
  assert.ok(swap >= 0, 'the book has a spread with pages to swap');
  const swapFields = { action: 'sidebar', op: 'swap', sheet: swap, spread: change.sidebar.ids[swap] };
  for (const refused of [
    { ...swapFields, revision: before.revision },
    { action: 'inspector', op: 'set', sheet: 1, key: 'heading', value: 'Stale', revision: before.revision },
    { action: 'layouts', op: 'switch', sheet: 1, definition: 'cover', revision: before.revision },
  ]) assert.match((await command(refused)).error ?? '', /The book changed/, refused.action);
  await noChange('a refused edit');

  // The service's own saves, the editor's save and its imports are not outside changes.
  const swapped = await succeed({ ...swapFields, revision: change.revision });
  await noChange('a sidebar edit');
  // A revision from before an own save is still current: nothing changed outside since it.
  await succeed({ action: 'sidebar', op: 'undo', sheet: swap, spread: swapped.sidebar.ids[swap], revision: change.revision });
  await noChange('an undo');
  await succeed({ action: 'open', sheet: 1 });
  const bridgeSave = await page.evaluate(async () => {
    const current = (await window.imageflow.currentProject()).value;
    const files = structuredClone({ project: current.project, photoIndex: current.photoIndex });
    files.project.title = 'Saved by the editor';
    return await window.imageflow.saveProject(current.id, files, 'Title');
  });
  assert.equal(bridgeSave.error, undefined);
  await succeed({ action: 'finish', sheet: 1 });
  await noChange('the editor’s save');
  const photo = join(work, 'outside.jpg');
  await sharp({ create: { width: 64, height: 48, channels: 3, background: '#357' } }).jpeg().toFile(photo);
  const text = join(work, 'captions.md');
  await writeFile(text, 'Imported\n');
  const imported = await succeed({ action: 'import', op: 'files', sheet: 1, paths: [photo, text], mode: 'copy' });
  assert.match(imported.message ?? '', /Imported/);
  await noChange('a copying import');
  const created = await succeed({ action: 'source', op: 'new-text', sheet: 1, name: 'Fresh' });
  assert.ok(created.assets.texts.some((entry) => entry.id && /Fresh/.test(JSON.stringify(entry))));
  await noChange('New Text');
  const fresh = created.assets.texts.find((entry) => /Fresh/.test(JSON.stringify(entry)));
  await succeed({ action: 'source', op: 'rename', sheet: 1, key: 'markdown:' + fresh.id, name: 'Renamed' });
  await noChange('renaming a stored text');

  // A text edited outside reloads quietly.
  await succeed({ action: 'open', sheet: 1 });
  let revision = (await succeed({ action: 'assets', op: 'state' })).revision;
  await writeFile(join(book, 'texts', 'arrival.md'), '# Arrival\n\nWritten in another editor.\n');
  change = await loaded();
  assert.equal(change.quiet, true);
  assert.notEqual(change.revision, revision);
  await showsRevision(change.revision);

  // A linked text outside the book is watched where it is.
  await succeed({ action: 'finish', sheet: 1 });
  const linked = join(work, 'linked.md');
  await writeFile(linked, 'Linked\n');
  await succeed({ action: 'import', op: 'files', sheet: 1, paths: [linked], mode: 'link' });
  await noChange('a linking import');
  await writeFile(linked, 'Linked, then edited outside\n');
  change = await loaded();
  await noChange('one edit of a linked text');

  // A project.json that does not load reports why and keeps the book shown; fixing it recovers.
  await succeed({ action: 'open', sheet: 1 });
  const good = await readFile(projectPath, 'utf8');
  await writeFile(projectPath, good.slice(0, 40));
  const broken = await nextChange();
  assert.ok(broken.changed.error, 'a broken project.json is reported');
  await page.getByText(broken.changed.error).first().waitFor({ state: 'attached' });
  await succeed({ action: 'finish', sheet: 1 });
  // Another sheet cannot be rendered meanwhile: the command says why at once, rather than timing out.
  const asked = Date.now();
  const refusedOpen = await command({ action: 'open', sheet: 2 });
  assert.equal(refusedOpen.error, broken.changed.error);
  assert.ok(Date.now() - asked < 10000, 'the refusal took ' + (Date.now() - asked) + ' ms');
  await writeFile(projectPath, good);
  change = await loaded();
  await succeed({ action: 'open', sheet: 2 });
  await showsRevision(change.revision);
  await succeed({ action: 'finish', sheet: 2 });

  // Typing in an open inline editor survives an outside change of something else, and is saved.
  await succeed({ action: 'open', sheet: 1 });
  const openHeading = async () => {
    await heading().waitFor();
    const box = await heading().boundingBox();
    await page.mouse.click(box.x + box.width / 2, box.y + box.height / 2);
    await page.locator('.inline-text-editor').waitFor();
    const input = page.frameLocator('.inline-text-editor iframe').locator('[contenteditable="true"]').first();
    await input.waitFor();
    return input;
  };
  let input = await openHeading();
  await input.fill('Typed here');
  await editProject((project) => { project.title = 'Changed while typing'; });
  change = await loaded();
  await showsRevision(change.revision);
  assert.equal((await input.innerText()).trim(), 'Typed here', 'the draft stays in the open editor');
  await succeed({ action: 'finish', sheet: 1 });
  const typed = await readProject();
  assert.equal(typed.spreads[0].params.heading, 'Typed here');
  assert.equal(typed.title, 'Changed while typing');
  await noChange('saving the draft');

  // An outside change of the field being typed keeps the editor open with the draft: leaving the sheet fails.
  await succeed({ action: 'open', sheet: 1 });
  input = await openHeading();
  await input.fill('My unsaved words');
  await editProject((project) => { project.spreads[0].params.heading = 'Theirs'; });
  change = await loaded();
  await page.getByText('This field changed while you were typing').waitFor();
  const kept = await command({ action: 'finish', sheet: 1 });
  assert.match(kept.error ?? '', /cannot be saved right now/);
  assert.equal(await page.getByLabel('Unsaved text — copy before discarding').inputValue(), 'My unsaved words');
  assert.equal((await readProject()).spreads[0].params.heading, 'Theirs');
  // Discard is on the bar the app draws.
  await page.evaluate(() => window.__imageflowEditBar.action('discard'));
  await succeed({ action: 'finish', sheet: 1 });
  await noChange('discarding the draft');

  // The sheet being typed on is removed outside: the draft stays on screen until it is discarded, then another opens.
  await succeed({ action: 'open', sheet: 1 });
  input = await openHeading();
  await input.fill('Words for a sheet that goes');
  const goneWhileTyping = change.sidebar.ids[1];
  await editProject((project) => { project.spreads = project.spreads.filter((spread) => spread.id !== goneWhileTyping); });
  change = await loaded();
  const stuck = await command({ action: 'finish', sheet: 1 });
  assert.match(stuck.error ?? '', /cannot be saved right now/);
  const draft = page.getByLabel('Unsaved text — copy before discarding');
  assert.equal(await draft.inputValue(), 'Words for a sheet that goes');
  assert.ok(await draft.isVisible(), 'the draft of a removed sheet is on screen');
  await page.evaluate(() => window.__imageflowEditBar.action('discard'));
  await succeed({ action: 'finish', sheet: 1 });
  await succeed({ action: 'open', sheet: 1 });
  await showsRevision(change.revision);
  await succeed({ action: 'finish', sheet: 1 });

  // The sheet that is open is removed outside: the editor finishes and another sheet opens.
  await succeed({ action: 'open', sheet: 1 });
  const gone = change.sidebar.ids[1];
  await editProject((project) => { project.spreads = project.spreads.filter((spread) => spread.id !== gone); });
  change = await loaded();
  assert.ok(!change.sidebar.ids.includes(gone));
  await succeed({ action: 'finish', sheet: 1 });
  await succeed({ action: 'open', sheet: 1 });
  await showsRevision(change.revision);
  await succeed({ action: 'finish', sheet: 1 });

  assert.deepEqual(pageErrors, []);

  // Nothing fires once the service closes, also for a change made just before.
  await editProject((project) => { project.title = 'Changed while closing'; });
  worker.stdin.end();
  await editProject((project) => { project.title = 'Changed after closing'; });
  assert.deepEqual(await exited, { code: 0, signal: null });
  assert.deepEqual(changes.filter(({ changed }) => !changed.building), []);
  console.log('Outside changes: the page and the app follow them, own writes are not reported, stale edits are refused.');
} catch (error) {
  exitCode = 1;
  console.error(error instanceof Error ? error.stack ?? error.message : error);
  console.error(stderr.slice(-3000));
} finally {
  if (browser) await browser.close().catch(() => {});
  worker.kill('SIGKILL');
  await rm(work, { recursive: true, force: true }).catch(() => {});
}
process.exit(exitCode);
