import assert from 'node:assert/strict';
import { mkdtemp, rm, readFile, writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import electron from 'electron';
import { _electron } from 'playwright-core';
import { closeApp, testBook } from './ui-actions.mjs';
import { copySample } from '../desktop/sample-book.mjs';

const root = fileURLToPath(new URL('../', import.meta.url));
const work = await mkdtemp(join(root, '.build', 'bench-artwork-'));
const book = join(work, 'Large.imageflow');
await copySample(join(root, 'sample/starter'), book);
const file = join(book, 'project.json');
const project = JSON.parse(await readFile(file, 'utf8'));
const base = project.spreads.find(item => item.id === 'headlands');
project.spreads = [project.spreads[0], ...Array.from({ length: 120 }, (_, i) => ({ ...base, id: 'scene-' + i })), project.spreads.at(-1)];
await writeFile(file, JSON.stringify(project));
const app = await _electron.launch({ executablePath: electron, args: [join(root, '.build', process.argv[2] ?? 'desktop'), '--user-data-dir=' + join(work, 'profile')],
  env: { ...process.env, ELECTRON_RUN_AS_NODE: undefined, IMAGEFLOW_HIDE_WINDOW: '1' } });
try {
  const page = await testBook(app, book);
  const sample = () => app.evaluate(({ app, BrowserWindow }) => {
    const frames = BrowserWindow.getAllWindows().filter(win => win.webContents.getURL().includes('view=thumbs'));
    return { mb: Math.round(app.getAppMetrics().reduce((sum, m) => sum + m.memory.workingSetSize, 0) / 1024),
      windows: frames.map(win => win.id) };
  });
  const results = [];
  for (const at of [0, 20, 40, 60, 80, 100, 119, 100, 0]) {
    const start = Date.now();
    const button = page.locator('.artwork-list [data-spread="scene-' + at + '"]');
    await button.evaluate(node => node.scrollIntoView({ block: 'center' }));
    await button.locator('img').evaluate(img => img.decode());
    const ms = Date.now() - start;
    const images = await page.locator('.artwork-list img').count();
    const stats = await sample();
    results.push({ at, ms, images, ...stats });
    console.log(results.at(-1));
    assert.ok(images <= 36);
  }
  assert.equal(await page.locator('.artwork-list .spread-thumb').count(), 122);
  assert.ok(results.some((result, i) => i > 0 && result.windows.some(id => results[i - 1].windows.includes(id))),
    'Sequential batches should share a capture window');
  await page.waitForTimeout(4000);
  const idle = await sample();
  console.log('After scrolling stopped', idle);
  assert.equal(idle.windows.length, 0);
} finally {
  await closeApp(app);
  await rm(work, { recursive: true, force: true });
}
