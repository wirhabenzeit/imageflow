import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { cp, mkdtemp, readFile, readdir, realpath, rm, stat, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { basename, join, relative, resolve, sep } from 'node:path';
import { after, test } from 'node:test';
import type { TestContext } from 'node:test';
import { createNodeBackend } from '../mac/service/backend';
import { acquireProjectLock, bookStateFolder, configurePersistence } from '../desktop/persistence';

// The native app's document service opening a book in place (`node mac/run.mjs --edit PATH`), without a window:
// the desktop app's writer lock, and on a 1.0 compatibility book (tests/compat/README.md) an edit that changes only
// what Electron would. mac/checks/open-in-place.mjs covers the worker process (signals, stdin, a killed owner).
const compat = resolve('tests/compat/books/starter');
// Never the real ~/Library/Application Support/ImageFlow.
const userData = await realpath(await mkdtemp(join(tmpdir(), 'imageflow-open-user-data-')));
after(() => rm(userData, { recursive: true, force: true }));

// Every file of a book with its hash, `.imageflow/` included: the service must write nothing there either.
async function contents(folder: string) {
  const files: Record<string, string> = {};
  const walk = async (directory: string) => {
    for (const entry of await readdir(directory, { withFileTypes: true })) {
      const path = join(directory, entry.name);
      if (entry.isDirectory()) await walk(path);
      else files[relative(folder, path).split(sep).join('/')] = createHash('sha256').update(await readFile(path)).digest('hex');
    }
  };
  await walk(folder);
  return files;
}

// `assets-meta.json` is derived: any writable open of the desktop app writes it under the writer lock (ADR 0010), so
// whether it appears depends on whether a background digest finished, as in scripts/smoke-compat-books.mjs.
async function authored(folder: string) {
  const { 'assets-meta.json': _derived, ...files } = await contents(folder);
  return files;
}

async function copy(t: TestContext) {
  const work = await realpath(await mkdtemp(join(tmpdir(), 'imageflow-open-')));
  t.after(() => rm(work, { recursive: true, force: true }));
  const folder = join(work, 'Mine.imageflow');
  await cp(compat, folder, { recursive: true });
  return folder;
}

async function lockRecord(folder: string) {
  configurePersistence(join(userData, 'persistence'));
  const state = await bookStateFolder(folder, false);
  return state ? stat(join(state, 'writer.lock')).then(() => true, () => false) : false;
}

type Backend = Awaited<ReturnType<typeof createNodeBackend>>;
const exists = (path: string) => stat(path).then(() => true, () => false);
// The two that run every time start no Chromium to read the template in (there is none where pull requests are
// checked), and need nothing of it.
const templates: NonNullable<Parameters<typeof createNodeBackend>[0]>['templates'] = {
  info: () => Promise.reject(new Error('This test reads no template.')), defaults: () => Promise.reject(new Error('Nothing here asks for them.')), titles: async () => ({}), close: async () => {},
};
// Each test opens a book through the whole service, which takes seconds on a CI runner. The two that guard a real book
// (the lock, and a path left in the environment) run every time; the rest run with IMAGEFLOW_TEST_FULL=1, which
// `npm run test:unit:full` (nightly) sets.
const nightly = { skip: process.env.IMAGEFLOW_TEST_FULL === '1' ? false : 'runs in the nightly suite' };

async function open(t: TestContext, options: Parameters<typeof createNodeBackend>[0]) {
  const backend = await createNodeBackend({ userData, book: '', edit: '', ...options });
  t.after(() => backend.close());
  return backend;
}

async function sidebar(backend: Backend, request: Record<string, unknown>) {
  const result = await backend.call('sidebar', [request]) as { value?: { sidebar: { ids: string[] }; changed?: boolean }; error?: string };
  assert.equal(result.error, undefined);
  return result.value!;
}

test('a book opened in place is locked until close, which leaves it byte-identical when nothing was edited', async (t) => {
  const folder = await copy(t);
  const before = await contents(folder);
  const backend = await open(t, { edit: folder, templates });
  assert.equal(backend.bookFolder, folder);
  assert.equal(await lockRecord(folder), true);
  const work = backend.workDirectory;

  // The desktop app's own lock call sees the service's, and a second service is refused with the lock's message.
  await assert.rejects(acquireProjectLock(folder), /already open for editing in another ImageFlow session/);
  await assert.rejects(createNodeBackend({ userData, edit: folder, templates }), /already open for editing in another ImageFlow session/);
  // The refused opener gave up nothing that was not its own.
  assert.equal(await lockRecord(folder), true);
  assert.ok((await backend.call('currentProject', []) as { value?: unknown }).value);

  await backend.close();
  assert.equal(await lockRecord(folder), false);
  assert.equal(await exists(work), false);
  assert.deepEqual(await authored(folder), before);
  await (await acquireProjectLock(folder))();
});

test('a service refused by the desktop app\'s lock leaves the book and that lock alone', nightly, async (t) => {
  const folder = await copy(t);
  const before = await contents(folder);
  configurePersistence(join(userData, 'persistence'));
  const release = await acquireProjectLock(folder);
  t.after(() => release());
  await assert.rejects(createNodeBackend({ userData, edit: folder }), /already open for editing in another ImageFlow session/);
  assert.equal(await lockRecord(folder), true);
  assert.deepEqual(await contents(folder), before);
});

test('a start that fails after the lock was taken releases it', nightly, async (t) => {
  const folder = await copy(t);
  await writeFile(join(folder, 'template', 'index.tsx'), 'export default = ;\n');
  const before = await contents(folder);
  await assert.rejects(createNodeBackend({ userData, edit: folder }));
  assert.equal(await lockRecord(folder), false);
  assert.deepEqual(await authored(folder), before);
});

test('a moved spread in a 1.0 book saves only project.json, with no cover and the same format', nightly, async (t) => {
  const folder = await copy(t);
  const before = await authored(folder);
  const saved = JSON.parse(await readFile(join(folder, 'project.json'), 'utf8'));
  const backend = await open(t, { edit: folder });
  const { sidebar: state } = await sidebar(backend, { op: 'state', sheet: 0 });
  // The sidebar lists the cover the book has only in memory first; move the second content spread before the first.
  assert.equal(state.ids[0], '.cover');
  const moved = await sidebar(backend, { op: 'move', sheet: 3, target: 2, spread: state.ids[3] });
  assert.equal(moved.changed, true);
  await backend.close();

  const project = JSON.parse(await readFile(join(folder, 'project.json'), 'utf8'));
  assert.notDeepEqual(project.spreads, saved.spreads);
  assert.equal(Object.hasOwn(saved, 'cover'), false);
  assert.equal(Object.hasOwn(project, 'cover'), false);
  assert.equal(project.schemaVersion, saved.schemaVersion);
  const now = await authored(folder);
  assert.deepEqual(Object.keys(now).sort(), Object.keys(before).sort());
  assert.deepEqual(Object.keys(now).filter((name) => now[name] !== before[name]), ['project.json']);
  // The save is in the history the desktop app reads, outside the book.
  configurePersistence(join(userData, 'persistence'));
  const history = await bookStateFolder(folder, false);
  assert.match(await readFile(join(history!, 'history', 'ledger.jsonl'), 'utf8'), /"origin":"app"/);
  await assert.rejects(Promise.resolve(backend.call('sidebar', [{ op: 'undo', sheet: 0 }])
    .then((result) => { const error = (result as { error?: string }).error; if (error) throw new Error(error); })), /closing/);
});

test('a disposable copy takes no lock, leaves the original untouched and is removed on close', nightly, async (t) => {
  const folder = await copy(t);
  const before = await contents(folder);
  const backend = await open(t, { book: folder });
  assert.notEqual(backend.bookFolder, folder);
  assert.equal(basename(backend.bookFolder), basename(folder));
  assert.equal(await lockRecord(folder), false);
  const { sidebar: { ids } } = await sidebar(backend, { op: 'state', sheet: 0 });
  assert.equal((await sidebar(backend, { op: 'move', sheet: 3, target: 2, spread: ids[3] })).changed, true);
  await backend.close();
  assert.equal(await exists(backend.workDirectory), false);
  assert.deepEqual(await contents(folder), before);

  const starter = await open(t, {});
  assert.equal(basename(starter.bookFolder), 'Along the coast.imageflow');
  await starter.close();
  assert.equal(await exists(starter.workDirectory), false);

  await assert.rejects(createNodeBackend({ userData, book: folder, edit: folder }), /not both/);
});

test('a book path left in the environment opens nothing in place without the launch marker', async (t) => {
  const folder = await copy(t);
  const before = await contents(folder);
  const saved = { edit: process.env.IMAGEFLOW_EDIT, launch: process.env.IMAGEFLOW_EDIT_LAUNCH };
  t.after(() => {
    for (const [name, value] of [['IMAGEFLOW_EDIT', saved.edit], ['IMAGEFLOW_EDIT_LAUNCH', saved.launch]] as const) {
      if (value === undefined) delete process.env[name]; else process.env[name] = value;
    }
  });
  process.env.IMAGEFLOW_EDIT = folder;
  delete process.env.IMAGEFLOW_EDIT_LAUNCH;
  // What a check does: the service's defaults, with a private state folder.
  const stray = await createNodeBackend({ userData, book: '', templates });
  t.after(() => stray.close());
  assert.equal(basename(stray.bookFolder), 'Along the coast.imageflow');
  assert.notEqual(stray.bookFolder, folder);
  assert.equal(await lockRecord(folder), false);
  await stray.close();
  assert.deepEqual(await contents(folder), before);

  // `mac/run.mjs --edit` sets the marker beside the path.
  process.env.IMAGEFLOW_EDIT_LAUNCH = '1';
  const meant = await createNodeBackend({ userData, book: '', templates });
  t.after(() => meant.close());
  assert.equal(meant.bookFolder, folder);
  assert.equal(await lockRecord(folder), true);
  await meant.close();
  assert.equal(await lockRecord(folder), false);
});
