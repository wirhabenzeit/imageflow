// A book that ImageFlow 1.2 or later saved or synced (issue 802), end to end in the app with the folder backend, as on
// a Mac that cannot run 1.2 (`IMAGEFLOW_TEST_NATIVE_APP=0`: an Intel Mac, or macOS 13 or 14) and then as on one that can.
// Two books sync. Another Mac's 1.2 then pushes a commit of a later header version for the first: its status becomes a
// state of its own that says why, a sync asked for is refused in the same words, and neither the book nor the remote is
// written; the second book goes on syncing. An agent sees the state and the reason in list_books and inspect_book. The
// Start window and the Synced Books window list the book, and one that is only on the remote, with their state and
// nothing to press. A book of a later book format is not opened, and left as it is. On a Mac that can run 1.2, the same
// rows offer the update.
import assert from 'node:assert/strict';
import { createHash, randomUUID } from 'node:crypto';
import { mkdir, mkdtemp, readdir, readFile, realpath, writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import electron from 'electron';
import { Client } from '@modelcontextprotocol/client';
import { StdioClientTransport } from '@modelcontextprotocol/client/stdio';
import { _electron } from 'playwright-core';
import { closeApp, testBook, waitForPage } from './ui-actions.mjs';

const root = fileURLToPath(new URL('../', import.meta.url));
const work = await realpath(await mkdtemp(join(root, '.build/newer-book-smoke-')));
const backend = join(work, 'Sync');
const profile = join(work, 'profile');
const first = join(work, 'Books', 'Saved by 1.2.imageflow');
const second = join(work, 'Books', 'Still syncing.imageflow');
const unreadable = join(work, 'Books', 'Later format.imageflow');
for (const path of [backend, profile, join(work, 'Books')]) await mkdir(path);
await writeFile(join(profile, 'settings.json'), JSON.stringify({ agentAccess: true, sync: { kind: 'folder', path: backend } }));
const stderr = [];

const cannotSync = 'This book was synced by ImageFlow 1.2 or later, which needs macOS 15 or later on a Mac with Apple silicon. This Mac can no longer open or sync it. The book was not changed.';
const cannotOpen = 'This book was saved by ImageFlow 1.2 or later (book format 99), which needs macOS 15 or later on a Mac with Apple silicon. This Mac can no longer open it. The book was not changed.';

async function launch(nativeApp) {
  const app = await _electron.launch({ executablePath: electron, args: [join(root, '.build/desktop'), '--user-data-dir=' + profile],
    env: { ...process.env, IMAGEFLOW_HIDE_WINDOW: '1', IMAGEFLOW_SYNC_FOLDER: '1', IMAGEFLOW_SYNC_IDLE_MS: '1500', IMAGEFLOW_SYNC_POLL_MS: '2000', IMAGEFLOW_TEST_NATIVE_APP: nativeApp } });
  app.process().stderr.on('data', (bytes) => stderr.push(String(bytes)));
  await app.evaluate(({ dialog }) => { dialog.showMessageBox = async () => ({ response: 0, checkboxChecked: false }); });
  return app;
}
const until = async (check, label, timeout = 30000) => {
  const deadline = Date.now() + timeout;
  while (Date.now() < deadline) {
    if (await check()) return;
    await new Promise((resolve) => setTimeout(resolve, 100));
  }
  throw new Error('Timed out: ' + label);
};
const current = async (page) => (await page.evaluate(() => window.imageflow.currentProject())).value;
const statusIs = (page, value) => waitForPage(page, (value) => document.querySelector('.sync-status')?.getAttribute('data-state') === value, value);
async function startSyncing(page) {
  await page.locator('iframe.canvas-live-frame[data-current][data-ready]').waitFor({ timeout: 30000 });
  for (let attempt = 0; ; attempt++) {
    const started = await page.evaluate(() => window.imageflow.syncAction('start'));
    if (!('error' in started)) break;
    assert.ok(attempt < 100 && /finishing another operation|not trusted/.test(started.error), JSON.stringify(started));
    await new Promise((resolve) => setTimeout(resolve, 100));
  }
  await statusIs(page, 'in-sync');
  const bookId = (await current(page)).project.bookId;
  // Its originals go up after the commit: the remote is compared only once they have.
  await until(async () => (await readdir(join(backend, 'books', bookId, 'originals')).catch(() => [])).some((name) => !name.startsWith('.')) &&
    !await page.locator('.sync-status[data-uploading]').count(), 'the originals upload after the commit');
  return bookId;
}
/** Every file below `folder` with the hash of its bytes. */
async function contents(folder) {
  const files = {};
  for (const entry of await readdir(folder, { recursive: true, withFileTypes: true })) {
    if (entry.isFile()) files[join(entry.parentPath, entry.name).slice(folder.length + 1)] = createHash('sha256').update(await readFile(join(entry.parentPath, entry.name))).digest('hex');
  }
  return files;
}
const headers = async (bookId) => {
  const directory = join(backend, 'books', bookId, 'snapshots');
  return Promise.all((await readdir(directory)).filter((name) => name.endsWith('.json') && !name.startsWith('.')).map(async (name) => JSON.parse(await readFile(join(directory, name), 'utf8'))));
};
const tip = async (bookId) => {
  const all = await headers(bookId), parents = new Set(all.flatMap((header) => header.parents));
  return all.find((header) => !parents.has(header.commitId));
};
const windowAt = async (app, url) => {
  let page;
  await until(() => (page = app.windows().find((page) => page.url() === url)), url + ' opens');
  page.setDefaultTimeout(30000);
  await page.waitForFunction(() => !!window.imageflow);
  return page;
};
async function syncWindow(app) {
  await app.evaluate(({ Menu }) => { Menu.getApplicationMenu().getMenuItemById('sync-manage').click(); });
  return windowAt(app, 'imageflow://editor/sync');
}

let app;
const client = new Client({ name: 'ImageFlow newer book test', version: '1.0.0' });
try {
  app = await launch('0');
  const one = await testBook(app, first, true);
  const firstId = await startSyncing(one);
  const two = await testBook(app, second, true);
  const secondId = await startSyncing(two);
  assert.notEqual(firstId, secondId);

  // ImageFlow 1.2 on another Mac pushes a commit for the first book, and syncs a book this Mac does not have.
  const parent = await tip(firstId);
  const later = { ...parent, version: parent.version + 1, commitId: randomUUID(), parents: [parent.commitId], createdAt: new Date().toISOString() };
  const book = await contents(first);
  await writeFile(join(backend, 'books', firstId, 'snapshots', later.commitId + '.json'), JSON.stringify(later));
  const elsewhere = randomUUID();
  await mkdir(join(backend, 'books', elsewhere, 'snapshots'), { recursive: true });
  await writeFile(join(backend, 'books', elsewhere, 'snapshots', randomUUID() + '.json'), JSON.stringify({ ...later, bookId: elsewhere, commitId: randomUUID(), parents: [] }));
  const remote = await contents(backend);

  // The open book finds it at its next look: a state of its own, with the reason, and no update to point to.
  await statusIs(one, 'newer');
  const status = one.locator('.sync-status');
  assert.equal((await status.textContent()).trim(), 'Needs ImageFlow 1.2');
  assert.match(await status.getAttribute('title'), /needs macOS 15 or later on a Mac with Apple silicon\. This Mac can no longer open or sync it/);
  assert.doesNotMatch(await status.getAttribute('title'), /Update ImageFlow|Click to sync/);
  // A sync asked for is refused in the same words, as often as it is asked, and the status stays.
  for (let attempt = 0; attempt < 2; attempt++) assert.deepEqual(await one.evaluate(() => window.imageflow.syncAction('sync')), { error: cannotSync });
  await statusIs(one, 'newer');
  // Nothing by itself either: several look intervals later the book and the remote are as they were.
  await new Promise((resolve) => setTimeout(resolve, 5000));
  assert.equal(await status.getAttribute('data-state'), 'newer');
  assert.deepEqual(await contents(first), book, 'the book was not written');
  assert.deepEqual(await contents(backend), remote, 'the remote was not written');

  // An agent sees the book, how it stands and why; nothing throws.
  await client.connect(new StdioClientTransport({ command: electron, args: [join(root, '.build/desktop/mcp-bridge.cjs'), '--connection', join(profile, 'mcp-connection.json')],
    env: { ...process.env, ELECTRON_RUN_AS_NODE: '1' }, stderr: 'pipe' }));
  const call = async (name, args = {}) => {
    const { structuredContent } = await client.callTool({ name, arguments: args }, { timeout: 30000 });
    assert.ok(!structuredContent.error, name + ': ' + JSON.stringify(structuredContent.error));
    return structuredContent;
  };
  const listed = (await call('list_books')).projects;
  const entry = listed.find((entry) => entry.folder === first);
  assert.equal(entry.sync.state, 'needs-update');
  assert.equal(entry.sync.detail, cannotSync);
  assert.equal(listed.find((entry) => entry.folder === second).sync.state, 'in-sync');
  const summary = await call('inspect_book', { project: entry.project, view: 'summary' });
  assert.equal(summary.sync.state, 'needs-update');
  assert.equal(summary.sync.detail, cannotSync);
  const preview = await call('resolve_sync_conflicts', { project: entry.project, dryRun: true });
  assert.equal(preview.canMerge, false);
  assert.equal(preview.notice, cannotSync);

  // The other book goes on syncing: an edit of it goes up by itself.
  const before = (await tip(secondId)).commitId;
  const saved = await two.evaluate(async () => {
    const { value } = await window.imageflow.currentProject();
    value.photoIndex.shore.caption = 'Edited beside a book 1.2 synced';
    return window.imageflow.saveProject(value.id, { project: value.project, photoIndex: value.photoIndex });
  });
  assert.ok(saved.value, JSON.stringify(saved));
  await until(async () => (await tip(secondId)).commitId !== before, 'the second book pushes by itself');
  await statusIs(two, 'in-sync');
  assert.equal((await headers(firstId)).length, 2, 'nothing was pushed for the first book');

  // The Start window: the book that is only on the remote says how it stands, and offers no update. The book on this
  // Mac is listed as before: the listing reads no commits, so its row learns of 1.2 only from a tombstone, and the book
  // still opens here as this Mac has it.
  const start = await windowAt(app, 'imageflow://editor/start');
  // The listing this run read before the other Mac synced is read again, as the app does when it is shown anew.
  assert.ok(!(await start.evaluate(() => window.imageflow.libraryRemote(true))).error);
  await start.reload();
  await start.waitForFunction(() => !!window.imageflow);
  const here = start.locator('li[data-book="' + firstId + '"]');
  await here.waitFor();
  const away = start.locator('li.library-remote[data-book="' + elsewhere + '"]');
  await waitForPage(start, (id) => document.querySelector('li.library-remote[data-book="' + id + '"]')?.getAttribute('data-state') === 'newer', elsewhere);
  assert.match(await away.textContent(), /A book synced by a newer ImageFlow.*Needs ImageFlow 1\.2/);
  assert.ok(await away.locator('.recent-open').isDisabled());
  assert.match(await away.locator('.recent-open').getAttribute('title'), /this Mac can no longer open or sync it/);
  for (const row of [here, away]) assert.equal(await row.getByRole('button', { name: /Update|Download|Restart/ }).count(), 0, 'nothing to press');
  // Its details are read without a failure, and a download is refused before anything is written.
  assert.deepEqual(await start.evaluate((id) => window.imageflow.libraryBook(id), elsewhere), { value: { bookId: elsewhere, title: '', versions: 0, newer: true } });
  assert.deepEqual(await start.evaluate((id) => window.imageflow.libraryAction({ action: 'download', bookId: id }), elsewhere), { error: cannotSync });

  // The Synced Books window lists the three books: two as they stand, the second in sync.
  const sync = await syncWindow(app);
  const rowOf = (id) => sync.locator('.sync-row[data-book="' + id + '"]');
  for (const id of [firstId, elsewhere]) {
    await rowOf(id).locator('.sync-state', { hasText: 'Needs ImageFlow 1.2' }).waitFor();
    assert.match(await rowOf(id).locator('.sync-state').getAttribute('title'), /This Mac can no longer open or sync it|this Mac can no longer open or sync it/);
    assert.equal(await rowOf(id).locator('.sync-state button').count(), 0, 'no action in the row');
  }
  await rowOf(secondId).locator('.sync-state', { hasText: 'Up to date' }).waitFor();

  // Before the sync format changes, 1.2 may push a book of a later book format under a commit header this version
  // reads. A status read sees only changes to fetch; the sync that tries to take them finds the later format, and from
  // then on the status is the same state of its own, not changes to fetch that are tried again and again.
  const base = await tip(secondId);
  const state = JSON.parse(await readFile(join(backend, 'books', secondId, 'content', base.stateDigest), 'utf8'));
  const bytes = Buffer.from(JSON.stringify({ ...state, project: { ...state.project, schemaVersion: 99 } }));
  const stateDigest = createHash('sha256').update(bytes).digest('hex');
  const mine = await contents(second);
  await writeFile(join(backend, 'books', secondId, 'content', stateDigest), bytes);
  const format = { ...base, commitId: randomUUID(), parents: [base.commitId], stateDigest, bookStateRevision: 'f'.repeat(64), createdAt: new Date().toISOString() };
  await writeFile(join(backend, 'books', secondId, 'snapshots', format.commitId + '.json'), JSON.stringify(format));
  const after = await contents(backend);
  await statusIs(two, 'newer');
  assert.match(await two.locator('.sync-status').getAttribute('title'), /This Mac can no longer open or sync it/);
  await new Promise((resolve) => setTimeout(resolve, 5000));
  assert.equal(await two.locator('.sync-status').getAttribute('data-state'), 'newer', 'it does not go back to changes to fetch');
  assert.deepEqual(await contents(second), mine, 'the book was not written');
  assert.deepEqual(await contents(backend), after, 'the remote was not written');
  await rowOf(secondId).locator('.sync-state', { hasText: 'Needs ImageFlow 1.2' }).waitFor();

  // A book of a later book format is not opened, and is left as it is.
  const { copySample } = await import('../desktop/sample-book.mjs');
  await copySample(join(root, 'sample/starter'), unreadable);
  const project = JSON.parse(await readFile(join(unreadable, 'project.json'), 'utf8'));
  await writeFile(join(unreadable, 'project.json'), JSON.stringify({ ...project, schemaVersion: 99, writtenBy: '1.2' }, null, 2) + '\n');
  const saved12 = await contents(unreadable);
  await assert.rejects(testBook(app, unreadable), { message: cannotOpen });
  assert.deepEqual(await contents(unreadable), saved12);
  assert.deepEqual(await contents(first), book);
  await client.close();
  await closeApp(app);

  // The same Mac as one that can run 1.2: the update is what the rows and the refusals point to.
  app = await launch('1');
  const capable = await windowAt(app, 'imageflow://editor/start');
  const row = capable.locator('li.library-remote[data-book="' + elsewhere + '"]');
  await waitForPage(capable, (id) => document.querySelector('li.library-remote[data-book="' + id + '"]')?.getAttribute('data-state') === 'newer', elsewhere);
  assert.match(await row.textContent(), /Needs an update/);
  await row.getByRole('button', { name: 'Update ImageFlow…', exact: true }).waitFor();
  assert.equal(await row.locator('.recent-open').getAttribute('title'), 'Update ImageFlow to open this book.');
  await assert.rejects(testBook(app, unreadable), { message: 'This book was saved by ImageFlow 1.2 or later (book format 99). Update ImageFlow to open it. The book was not changed.' });
  assert.deepEqual(await contents(unreadable), saved12);
  assert.deepEqual(stderr.filter((line) => /Uncaught|unhandled/i.test(line)), []);
  console.log('Newer book smoke passed');
} finally {
  await client.close().catch(() => {});
  if (app) await closeApp(app);
}
