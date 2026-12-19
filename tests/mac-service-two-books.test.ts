import assert from 'node:assert/strict';
import { mkdir, mkdtemp, readFile, readdir, realpath, rm, stat, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { after, test } from 'node:test';
import { createNodeBackend } from '../mac/service/backend';
import { sourceBookKey } from '../desktop/source-identity';
import { SourceStore } from '../desktop/source-store';

// Two books in one document service process (mac/service/backend.ts), without a window or a Chromium: what the process
// holds once must survive a second book's open and close, and each book's machine-local state stays its own.
const work = await realpath(await mkdtemp(join(tmpdir(), 'imageflow-two-books-')));
after(() => rm(work, { recursive: true, force: true }));
// Never the real ~/Library/Application Support/ImageFlow.
const userData = join(work, 'user-data');

type Backend = Awaited<ReturnType<typeof createNodeBackend>>;
const templates: NonNullable<Parameters<typeof createNodeBackend>[0]>['templates'] = {
  info: () => Promise.reject(new Error('This test reads no template.')), titles: async () => ({}), close: async () => {},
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
