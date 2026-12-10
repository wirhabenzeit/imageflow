// Account-level template-library sync through the development folder backend: an import on one Mac reaches another
// with no book open on either, and the receiving Mac validates it without inheriting network trust.
import assert from 'node:assert/strict';
import { cp, mkdir, mkdtemp, readdir, readFile, realpath, writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import electron from 'electron';
import { _electron } from 'playwright-core';
import { closeApp } from './ui-actions.mjs';

const root = fileURLToPath(new URL('../', import.meta.url));
const work = await realpath(await mkdtemp(join(root, '.build/template-library-sync-smoke-')));
const remote = join(work, 'Sync Folder');
const source = join(work, 'travel');
await mkdir(remote);
await cp(join(root, 'sample/starter/template'), source, { recursive: true });
await writeFile(join(source, 'index.tsx'), (await readFile(join(source, 'index.tsx'), 'utf8'))
  .replace("id: 'imageflow-starter',", "id: 'travel',")
  .replace(/version: '[^']+',/, "version: '1.0.0',")
  .replace("label: 'Photobook',", "label: 'Travel journal',"));

async function launch(name) {
  const profile = join(work, name + '-profile');
  await mkdir(profile, { recursive: true });
  await writeFile(join(profile, 'settings.json'), JSON.stringify({ sync: { kind: 'folder', path: remote } }));
  const app = await _electron.launch({ executablePath: electron, args: [join(root, '.build/desktop'), '--user-data-dir=' + profile],
    env: { ...process.env, ELECTRON_RUN_AS_NODE: undefined, IMAGEFLOW_HIDE_WINDOW: '1', IMAGEFLOW_SYNC_FOLDER: '1', IMAGEFLOW_TEMPLATES: join(work, name + '-templates') } });
  await app.evaluate(({ dialog }) => {
    dialog.showOpenDialog = async () => ({ canceled: false, filePaths: [globalThis.templateSource] });
    dialog.showMessageBox = async () => ({ response: 0, checkboxChecked: false });
  });
  return app;
}
async function templatesWindow(app) {
  const start = await app.firstWindow();
  start.setDefaultTimeout(30000);
  await start.locator('.start-window').waitFor();
  await app.evaluate(({ Menu }) => Menu.getApplicationMenu().items.flatMap((item) => item.submenu?.items ?? [])
    .find((item) => item.label === 'Manage Templates…').click());
  for (let attempt = 0; attempt < 400; attempt++) {
    const page = app.windows().find((candidate) => candidate.url() === 'imageflow://editor/templates');
    if (page) { page.setDefaultTimeout(30000); return page; }
    await new Promise((resolve) => setTimeout(resolve, 50));
  }
  throw new Error('The Templates window did not open.');
}

let app;
try {
  // The first profile imports through the ordinary review UI. No book is open, so only the account-level controller
  // can publish the source archive and operation.
  app = await launch('desktop');
  await app.evaluate((path) => { globalThis.templateSource = path; }, source);
  const desktop = await templatesWindow(app);
  const imported = await desktop.evaluate((path) => window.imageflow.importTemplates([path]), source);
  assert.equal(imported.error, undefined, JSON.stringify(imported));
  assert.equal(imported.value[0].status, 'imported', JSON.stringify(imported));
  await desktop.getByRole('option').filter({ has: desktop.getByText('Travel journal', { exact: true }) }).waitFor();
  // Wait for a complete pass: a finished operation (not the store's `.sync-*.tmp` staging file) and the saved baseline.
  // Quitting earlier aborts the upload, which the next launch would simply repeat.
  for (let attempt = 0; attempt < 400; attempt++) {
    const operations = (await readdir(join(remote, 'templates', 'operations', 'travel')).catch(() => []))
      .filter((name) => !name.startsWith('.') && name.endsWith('.json'));
    const state = await readFile(join(work, 'desktop-profile', 'template-library-sync.json'), 'utf8').then(JSON.parse, () => undefined);
    const synced = state && Object.values(state.remotes ?? {}).some((entries) => entries.travel);
    if (operations.length === 1 && synced) break;
    assert.ok(attempt < 399, 'the imported template was synced');
    await new Promise((resolve) => setTimeout(resolve, 50));
  }
  assert.equal((await readdir(join(remote, 'templates', 'archives'))).length, 1);
  await closeApp(app);
  app = undefined;

  // A fresh profile and empty library pull it at launch. Sync applies the normal import validation but does not show
  // an import/security question and does not allow the template's map sites on this Mac.
  app = await launch('laptop');
  const laptop = await templatesWindow(app);
  const entry = laptop.getByRole('option').filter({ has: laptop.getByText('Travel journal', { exact: true }) });
  await entry.waitFor();
  await entry.click();
  const detail = laptop.getByRole('region', { name: 'Template details' });
  await detail.getByText(/https:\/\/tiles\.openfreemap\.org/).first().waitFor();
  assert.equal(await detail.getByRole('checkbox', { name: 'Allow network access' }).isChecked(), false);
  assert.deepEqual(await readdir(join(remote, 'templates', 'operations', 'travel'))
    .then((names) => names.filter((name) => !name.startsWith('.')).length), 1,
    'the quiet pull created no echo operation');
  await closeApp(app);
  app = undefined;
} finally {
  if (app) await closeApp(app);
}
