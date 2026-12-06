import assert from 'node:assert/strict';
import { once } from 'node:events';
import { mkdir, mkdtemp, readdir, readFile, rm } from 'node:fs/promises';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import electron from 'electron';
import { _electron } from 'playwright-core';

// A quit that has begun but not ended (a window that does not close, cleanup that takes long, an update that does not
// install) leaves ImageFlow running while it refuses to open books. New Book then made the book and could not open it
// ("ImageFlow is closing."). It now makes nothing, and the app log says how the quit went.
const root = fileURLToPath(new URL('../', import.meta.url));
const work = await mkdtemp(join(root, '.build/quit-new-book-'));
const out = join(work, 'books');
await mkdir(out);
const profile = join(work, 'profile');
const app = await _electron.launch({ executablePath: electron, args: [join(root, '.build/desktop'), '--user-data-dir=' + profile],
  env: { ...process.env, IMAGEFLOW_HIDE_WINDOW: '1' }, timeout: 15000 });
const appProcess = app.process();
/** Waits up to 10 s for `check` to pass, then fails with its last error. */
async function eventually(check) {
  for (const deadline = Date.now() + 10_000; ; await new Promise((resolve) => setTimeout(resolve, 100))) {
    try { return await check(); } catch (error) { if (Date.now() > deadline) throw error; }
  }
}
const windows = () => app.evaluate(({ BrowserWindow }) => BrowserWindow.getAllWindows().map((window) => window.getTitle()));
const newBook = () => app.evaluate(({ Menu }) => Menu.getApplicationMenu().items.flatMap((item) => item.submenu?.items ?? [])
  .find((item) => item.label === 'New Book…').click());
try {
  await (await app.firstWindow()).waitForLoadState();
  // The save panel stays open until the test answers it.
  await app.evaluate(({ dialog }, filePath) => {
    dialog.showSaveDialog = () => new Promise((resolve) => { globalThis.answerSave = () => resolve({ canceled: false, filePath }); });
  }, join(out, 'Calendar.imageflow'));
  const opened = app.waitForEvent('window');
  await newBook();
  const picker = await opened;
  await picker.locator('[data-template="imageflow-calendar"]').click();
  await picker.locator('button.primary').click();
  await app.evaluate(() => new Promise((resolve) => { const wait = () => globalThis.answerSave ? resolve() : setTimeout(wait, 20); wait(); }));

  // Quit is asked while the panel is open, and does not end: the New Book window does not close.
  await app.evaluate(({ app, BrowserWindow }) => {
    BrowserWindow.getAllWindows().find((window) => window.getTitle() === 'New Book').on('close', (event) => event.preventDefault());
    app.quit();
  });
  await eventually(async () => assert.deepEqual(await windows(), ['New Book']));
  await app.evaluate(() => globalThis.answerSave());
  await picker.locator('.starter-notice', { hasText: 'ImageFlow is quitting, so it cannot make a new book now.' }).waitFor({ timeout: 10000 });
  assert.deepEqual(await readdir(out), [], 'no book is made');

  // New Book asked again (the menu) opens no other window, and the refusal is not an uncaught error.
  await newBook();
  const log = () => readFile(join(profile, 'Logs', 'app.log'), 'utf8').catch(() => '');
  await eventually(async () => assert.equal((await log()).match(/refused New Book while quitting/g)?.length, 2));
  assert.deepEqual(await windows(), ['New Book']);
  for (const line of [/ ImageFlow \S+ started \(pid \d+\)$/m, / quit: asked, 0 open book\(s\), 0 opening$/m, / quit: approved, closing windows$/m])
    assert.match(await log(), line);
  console.log('quit new book smoke passed');
} finally {
  if (appProcess.exitCode === null) { appProcess.kill('SIGKILL'); await once(appProcess, 'exit'); }
  await rm(work, { recursive: true, force: true });
}
