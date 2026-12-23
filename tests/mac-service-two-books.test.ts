import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { mkdir, mkdtemp, readFile, readdir, realpath, rm, stat, symlink, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { pathToFileURL } from 'node:url';
import { after, test } from 'node:test';
import { createNodeBackend, createServiceContext } from '../mac/service/backend';
import { inPhotoTurn } from '../mac/service/context';
import { sourceBookKey } from '../desktop/source-identity';
import { SourceStore } from '../desktop/source-store';
import { copySample } from '../desktop/sample-book.mjs';

// Two books in one document service process (mac/service/context.ts and backend.ts), without a window: what the process
// holds once must survive a second book's open and close, and each book's machine-local state stays its own. The tests
// that run for every pull request start no Chromium; those that do are nightly.
const work = await realpath(await mkdtemp(join(tmpdir(), 'imageflow-two-books-')));
after(() => rm(work, { recursive: true, force: true }));
// Never the real ~/Library/Application Support/ImageFlow.
const userData = join(work, 'user-data');

type Backend = Awaited<ReturnType<typeof createNodeBackend>>;
const templates: NonNullable<Parameters<typeof createNodeBackend>[0]>['templates'] = {
  info: () => Promise.reject(new Error('This test reads no template.')), defaults: () => Promise.reject(new Error('Nothing here asks for them.')), titles: async () => ({}), close: async () => {},
};
const exists = (path: string) => stat(path).then(() => true, () => false);
const names = (folder: string) => readdir(folder).then((found) => found.sort(), () => [] as string[]);

// As little as a book can be: what is under test needs no photos, and this runs for every pull request.
async function book(name: string) {
  const folder = join(work, name + '.imageflow');
  await mkdir(join(folder, 'template'), { recursive: true });
  await writeFile(join(folder, 'template', 'index.tsx'), 'export default {};\n');
  await writeFile(join(folder, 'project.json'), JSON.stringify({ schemaVersion: 1, title: name,
    template: { id: 'two-books', version: '1' }, spreads: [{ id: 'one', definition: 'any' }] }));
  await writeFile(join(folder, 'photos.json'), '{}');
  return folder;
}

async function call<T>(backend: Backend, method: string, ...args: unknown[]) {
  const reply = await backend.call(method, args) as { value?: T; error?: string };
  assert.equal(reply.error, undefined);
  return reply.value!;
}

/** A save: an empty text in the book, which goes through the journal and the history. */
const newText = (backend: Backend, name: string) => call(backend, 'source', { op: 'new-text', name });

/** An approval: a text outside the book, linked where it is. */
async function linkText(backend: Backend, name: string) {
  const path = join(work, name + '.md');
  await writeFile(path, '# ' + name + '\n');
  const { imported } = await call<{ imported: string[] }>(backend, 'import', { op: 'files', paths: [path], mode: 'link' });
  assert.equal(imported.length, 1);
}

/** The states of the book's linked texts, read again from disk: unapproved if its approvals were lost. */
async function linkedStates(backend: Backend) {
  await call(backend, 'reload');
  const { texts } = await call<{ texts: { provider: string; sourceState: string }[] }>(backend, 'assets');
  return texts.filter((text) => text.provider === 'linked').map((text) => text.sourceState);
}

const history = async (state: string, folder: string) =>
  (await readFile(join(state, await sourceBookKey(folder), 'history', 'ledger.jsonl'), 'utf8')).trim().split('\n').length;
const locked = async (folder: string) => exists(join(userData, 'persistence', await sourceBookKey(folder), 'writer.lock'));

test('books that share a process keep their own locks, saves, approvals and source stores', async (t) => {
  const open: Backend[] = [];
  t.after(async () => { for (const backend of open) await backend.close(); });
  const openBook = async (options: Parameters<typeof createNodeBackend>[0]) => {
    const backend = await createNodeBackend({ userData, book: '', edit: '', templates, ...options });
    open.push(backend);
    return backend;
  };
  const bridge = () => readFile(join(userData, 'lightroom-bridge.json'), 'utf8');

  const firstFolder = await book('First');
  const first = await openBook({ edit: firstFolder });
  await linkText(first, 'first-note');
  const store = await SourceStore.forBook(firstFolder, join(work, 'unused'));
  const token = await bridge();

  const copiedFolder = await book('Copied');
  const copy = await openBook({ book: copiedFolder });
  // The copy's state is in its workspace, beside the book.
  const workspace = dirname(copy.bookFolder);
  await linkText(copy, 'copy-note');
  await newText(copy, 'Copy text');
  assert.deepEqual(await linkedStates(copy), ['available']);
  assert.equal(await history(join(workspace, 'persistence'), copy.bookFolder), 2);
  assert.deepEqual(await names(join(workspace, 'source-access')), [await sourceBookKey(copy.bookFolder) + '.json']);
  assert.equal(await exists(join(workspace, 'source-cache', 'books', await sourceBookKey(copy.bookFolder) + '.json')), true);

  // Nothing of the copy is under userData, and the first book is as it was.
  const firstKey = await sourceBookKey(firstFolder);
  assert.deepEqual(await names(join(userData, 'persistence')), [firstKey]);
  assert.deepEqual(await names(join(userData, 'source-access')), [firstKey + '.json']);
  assert.equal(await locked(firstFolder), true);
  assert.equal(await SourceStore.forBook(firstFolder, join(work, 'unused')), store);
  assert.deepEqual(await linkedStates(first), ['available']);
  assert.equal(await bridge(), token);

  // Another state folder is refused while a book is open, and the refusal disturbs nothing.
  await assert.rejects(createNodeBackend({ userData: join(work, 'other-user-data'), book: '', edit: '', templates }),
    /keeps its state in .* while a book is open/);
  assert.equal(await exists(join(work, 'other-user-data')), false);
  await assert.rejects(openBook({ edit: firstFolder }), /already open for editing/);
  assert.equal(await SourceStore.forBook(firstFolder, join(work, 'unused')), store);

  await copy.close();
  assert.equal(await exists(copy.workDirectory), false);
  assert.equal(await bridge(), token);
  assert.equal(await locked(firstFolder), true);
  assert.equal(await SourceStore.forBook(firstFolder, join(work, 'unused')), store);
  assert.deepEqual(await linkedStates(first), ['available']);
  await newText(first, 'After the copy');
  assert.equal(await history(join(userData, 'persistence'), firstFolder), 2);

  const secondFolder = await book('Second');
  const second = await openBook({ edit: secondFolder });
  assert.equal(await locked(firstFolder), true);
  assert.equal(await locked(secondFolder), true);
  await newText(second, 'Second text');
  await first.close();
  assert.equal(await locked(firstFolder), false);
  assert.equal(await locked(secondFolder), true);
  await newText(second, 'After the first');
  assert.equal(await history(join(userData, 'persistence'), secondFolder), 2);
  assert.equal(await history(join(userData, 'persistence'), firstFolder), 2);
  assert.equal(await bridge(), token);

  // The bridge stops with the last book, and with no book open the service takes another state folder.
  await second.close();
  assert.equal(await exists(join(userData, 'lightroom-bridge.json')), false);
  const elsewhere = await openBook({ userData: join(work, 'other-user-data') });
  assert.equal(await exists(join(work, 'other-user-data', 'lightroom-bridge.json')), true);
  await elsewhere.close();
  assert.equal(await exists(join(work, 'other-user-data', 'lightroom-bridge.json')), false);
});

/** What a check that opens a tiny book in place passes. */
const inPlace = (edit: string) => ({ userData, book: '', edit, templates });
const bridgeFile = (state = userData) => join(state, 'lightroom-bridge.json');

/** A book that gets as far as its load, with the lock taken and the process joined, and fails there. */
async function brokenBook(name: string) {
  const folder = await book(name);
  await writeFile(join(folder, 'project.json'), JSON.stringify({ schemaVersion: 1, title: name, template: { id: 'two-books', version: '1' }, spreads: 'none' }));
  return folder;
}

test('books opened at once share one context, and closing it closes them', async (t) => {
  const context = createServiceContext({ userData });
  t.after(() => context.close());
  const folders = [await book('Once'), await book('Twice')];
  const [one, two] = await Promise.all(folders.map((edit) => context.openBook({ edit, templates })));
  assert.notEqual(one.handle, two.handle);
  assert.deepEqual(new Set(context.books().map(({ handle }) => handle)), new Set([one.handle, two.handle]));
  assert.throws(() => createServiceContext({ userData }), /already has a document service context/);
  await newText(one, 'One');
  await newText(two, 'Two');

  await context.close();
  assert.deepEqual(context.books(), []);
  for (const folder of folders) assert.equal(await locked(folder), false);
  assert.equal(await exists(bridgeFile()), false);
  assert.equal(await exists(one.workDirectory) || await exists(two.workDirectory), false);
  await assert.rejects(context.openBook({ edit: folders[0], templates }), /closing/);

  // A context closed while a book is still opening closes that one too.
  const third = createServiceContext({ userData: join(work, 'third-user-data') });
  const opening = third.openBook({ edit: folders[0], templates });
  const closing = third.close();
  await assert.rejects(opening, /closing/);
  await closing;
  assert.deepEqual(third.books(), []);
  assert.equal(await exists(bridgeFile(join(work, 'third-user-data'))), false);
  await (await createNodeBackend(inPlace(folders[0]))).close();
});

test('a book that fails to open leaves the next open, and a book beside it, as they were', async (t) => {
  const broken = await brokenBook('Broken');
  // The only book: its context goes with it, so the process takes another state folder again.
  await assert.rejects(createNodeBackend(inPlace(broken)));
  assert.equal(await locked(broken), false);
  assert.equal(await exists(bridgeFile()), false);
  await createServiceContext({ userData: join(work, 'after-failure') }).close();

  // Beside one that opens at the same time, also naming the state folder through a link.
  const linked = join(work, 'linked-user-data');
  await symlink(userData, linked);
  const goodFolder = await book('Good');
  const [good, failed] = await Promise.allSettled([createNodeBackend(inPlace(goodFolder)), createNodeBackend({ ...inPlace(broken), userData: linked })]);
  assert.equal(failed.status, 'rejected');
  assert.ok(good.status === 'fulfilled', String((good as PromiseRejectedResult).reason));
  t.after(() => good.value.close());
  const token = await readFile(bridgeFile(), 'utf8');
  await assert.rejects(createNodeBackend(inPlace(broken)));
  await newText(good.value, 'Still saving');
  assert.equal(await locked(goodFolder), true);
  assert.equal(await locked(broken), false);
  assert.equal(await readFile(bridgeFile(), 'utf8'), token);
});

test('a book opened while the last one closes keeps what the process holds', async (t) => {
  const folders = [await book('Leaving'), await book('Arriving')];
  const first = await createNodeBackend(inPlace(folders[0]));
  const closing = first.close();
  const opening = createNodeBackend(inPlace(folders[1]));
  // A second caller waits for the same close.
  await Promise.all([closing, first.close()]);
  assert.equal(await locked(folders[0]), false);
  const second = await opening;
  t.after(() => second.close());
  assert.equal(await locked(folders[1]), true);
  assert.equal(await exists(bridgeFile()), true);
  await newText(second, 'Arrived');

  // The closed book's folder takes no more writes of its own, until it is opened again.
  await assert.rejects(SourceStore.forBook(folders[0], join(work, 'unused')), /The book is closed/);
  const again = await createNodeBackend(inPlace(folders[0]));
  t.after(() => again.close());
  await SourceStore.forBook(folders[0], join(work, 'unused'));
  await newText(again, 'Back');
  await again.close();
  await second.close();
  assert.equal(await exists(bridgeFile()), false);
});

test('a write that arrives after a copy closed does not create its workspace again', async () => {
  const copy = await createNodeBackend({ userData, book: await book('Gone'), edit: '', templates });
  const workspace = dirname(copy.bookFolder);
  await copy.close();
  await assert.rejects(SourceStore.forBook(copy.bookFolder, join(work, 'unused')), /The book is closed/);
  assert.equal(await exists(workspace), false);
  assert.equal(await exists(join(work, 'unused')), false);
});

test('the photo decoded next is the most urgent one waiting, whichever book asked', async () => {
  const order: string[] = [];
  let finish!: () => void;
  const running = inPhotoTurn(1, () => new Promise<void>((done) => { finish = done; }));
  const waiting = ([[2, 'background'], [1, 'export'], [0, 'on screen'], [1, 'thumbnail']] as const)
    .map(([priority, name]) => inPhotoTurn(priority, async () => { order.push(name); }));
  await new Promise((done) => setImmediate(done));
  assert.deepEqual(order, []);
  finish();
  await Promise.all([running, ...waiting]);
  assert.deepEqual(order, ['on screen', 'export', 'thumbnail', 'background']);
  // A decode that fails gives up its turn.
  await assert.rejects(inPhotoTurn(0, () => Promise.reject(new Error('unreadable'))), /unreadable/);
  assert.equal(await inPhotoTurn(1, async () => 'next'), 'next');
});

// The rest wait out real timeouts or start Playwright's Chromium: they run with IMAGEFLOW_TEST_FULL=1 (nightly), the
// ones with Chromium after `npm run build`.
const nightly = { skip: process.env.IMAGEFLOW_TEST_FULL === '1' ? false : 'runs in the nightly suite' };

test('a write still running when its book closes keeps the process on its state folder until it ends', nightly, async () => {
  let stall = false;
  let finish!: () => void;
  const stalled = new Promise<void>((done) => { finish = done; });
  const slow: typeof templates = { ...templates, info: async () => { if (stall) await stalled; throw new Error('No template.'); } };
  const folder = await book('Slow');
  const backend = await createNodeBackend({ ...inPlace(folder), templates: slow });
  stall = true;
  const running = backend.call('sidebar', [{ op: 'state', sheet: 0 }]);
  await backend.close();
  const elsewhere = join(work, 'while-writing');
  assert.equal(await locked(folder), true);
  assert.throws(() => createServiceContext({ userData: elsewhere }), /while a write there is still running/);
  await createServiceContext({ userData }).close();
  finish();
  await running;
  await new Promise((done) => setImmediate(done));
  await createServiceContext({ userData: elsewhere }).close();
});

/** This process's headless browsers, and the renderer processes of those with the CPU seconds each has used. */
function browserProcesses() {
  const all = execFileSync('ps', ['-axo', 'pid=,ppid=,time=,command=']).toString().split('\n').flatMap((line) => {
    const found = /^\s*(\d+)\s+(\d+)\s+([\d:.]+)\s+(.*)$/.exec(line);
    return found ? [{ pid: Number(found[1]), parent: Number(found[2]),
      cpu: found[3].split(':').reduce((sum, part) => sum * 60 + Number(part), 0), command: found[4] }] : [];
  });
  const browsers = all.filter((found) => found.parent === process.pid && /chrom/i.test(found.command));
  const renderers = all.filter((found) => found.command.includes('--type=renderer') && browsers.some(({ pid }) => pid === found.parent));
  return { browsers, renderers };
}

/** The names the sidebar gives the sheets. */
const sheetNames = async (backend: Backend) => (await call<{ sidebar: { labels: { name: string }[] } }>(backend, 'sidebar', { op: 'state', sheet: 0 }))
  .sidebar.labels.map(({ name }) => name);

/** The template as the book status reports it. */
async function status(backend: Backend) {
  let found: { state: string; message?: string; template?: { id: string; spreads: Record<string, unknown> } } | undefined;
  const stop = await backend.subscribe((channel, payload: any) => { if (channel === 'bookStatus' && payload.type === 'status') found = payload.status; });
  await backend.call('requestBookStatus', [(await call<{ id: string }>(backend, 'currentProject')).id]);
  stop();
  assert.equal(found?.state, 'ready', found?.message);
  return found!.template!;
}

const language = (backend: Backend, value: string) => call(backend, 'inspector', { op: 'set', sheet: 0, key: 'language', value, scope: 'document' });

async function calendarBook(name: string) {
  const folder = join(work, name + '.imageflow');
  await copySample(resolve('sample/calendar'), folder);
  return folder;
}

test('two books read their templates in one shared browser, and closing one leaves the other its pages', nightly, async (t) => {
  const context = createServiceContext({ userData });
  let editor: { close(): Promise<void> } | undefined;
  t.after(async () => { await editor?.close(); await context.close(); });
  const [starter, calendar] = await Promise.all([context.openBook({}), context.openBook({ book: await calendarBook('Year') })]);

  const [first, second] = await Promise.all([status(starter), status(calendar)]);
  assert.equal(first.id, JSON.parse(await readFile(resolve('sample/starter/project.json'), 'utf8')).template.id);
  assert.equal(second.id, 'imageflow-calendar');
  const starterNames = await sheetNames(starter);
  assert.ok((await sheetNames(calendar)).includes('January 2027'), (await sheetNames(calendar)).join(', '));
  assert.ok(!starterNames.includes('January 2027'));
  assert.equal(browserProcesses().browsers.length, 1);

  await language(calendar, 'de');
  assert.ok((await sheetNames(calendar)).includes('Januar 2027'));
  assert.deepEqual(await sheetNames(starter), starterNames);

  // A check and a print export of one book run on while the other closes. Built from the repository root, where the
  // unit tests run.
  const { startEditor } = await import(pathToFileURL(resolve('mac/service/editor-server.mjs')).href);
  editor = await startEditor(calendar);
  let checked!: (report: unknown) => void;
  let exported!: (done: { path?: string; error?: string }) => void;
  const report = new Promise<unknown>((done) => { checked = done; });
  const pdf = new Promise<{ path?: string; error?: string }>((done) => { exported = done; });
  calendar.setJobListener((event) => {
    if (event.kind === 'checkDone') checked(event.report);
    if (event.kind === 'exportDone') exported(event);
  });
  await call(calendar, 'check', { op: 'run' });
  await call(calendar, 'export', { op: 'render' });
  await starter.close();
  assert.doesNotMatch(JSON.stringify(await report), /authoring-check-failed/);
  const { path, error } = await pdf;
  assert.equal(error, undefined);
  assert.equal((await readFile(path!)).subarray(0, 5).toString(), '%PDF-');
  assert.deepEqual(context.books(), [calendar]);

  // Titles after an edit, from the kept frame and then from a new one: the changed template is read again.
  await language(calendar, 'fr');
  assert.ok((await sheetNames(calendar)).includes('janvier 2027'));
  const source = join(calendar.bookFolder, 'template', 'index.tsx');
  await writeFile(source, await readFile(source, 'utf8') + '\n// changed\n');
  await call(calendar, 'reload');
  assert.ok((await sheetNames(calendar)).includes('janvier 2027'));
});

test('closing a book whose template keeps its frame busy stops that frame and no other', nightly, async (t) => {
  const context = createServiceContext({ userData });
  t.after(() => context.close());
  const folder = await book('Busy');
  const source = join(folder, 'template', 'index.tsx');
  const template = (effects: string) => `import { defineTemplate, mm, printFormat, Spread } from 'imageflow';
${effects}
export default defineTemplate({ id: 'two-books', version: '1', contract: 1,
  format: printFormat({ label: 'Square', trim: { width: mm(100), height: mm(100) }, bleed: mm(0), safe: mm(5), ends: 'inside-covers', pageCount: { min: 2, max: 100, step: 2 } }),
  spreads: { any: { label: 'Any', render: () => <Spread /> } },
});`;
  await writeFile(source, template(''));
  const busy = await context.openBook({ edit: folder });
  const calendar = await context.openBook({ book: await calendarBook('Beside') });
  await status(busy);
  await sheetNames(calendar);

  await writeFile(source, template('for (;;) {}'));
  const asked = busy.call('reload', []).catch(() => {});
  await new Promise((done) => setTimeout(done, 3000));
  const before = new Map(browserProcesses().renderers.map(({ pid, cpu }) => [pid, cpu]));
  await new Promise((done) => setTimeout(done, 1000));
  const spinning = browserProcesses().renderers.filter(({ pid, cpu }) => cpu - (before.get(pid) ?? cpu) > 0.2).map(({ pid }) => pid);
  assert.equal(spinning.length, 1);
  const started = Date.now();
  await busy.close();
  assert.ok(Date.now() - started < 10_000, 'close took ' + (Date.now() - started) + ' ms');
  await asked;
  await new Promise((done) => setTimeout(done, 500));
  assert.ok(!browserProcesses().renderers.some(({ pid }) => pid === spinning[0]));
  await language(calendar, 'de');
  assert.ok((await sheetNames(calendar)).includes('Januar 2027'));
});
