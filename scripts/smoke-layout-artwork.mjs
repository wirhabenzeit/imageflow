import assert from 'node:assert/strict';
import { mkdtemp, rm } from 'node:fs/promises';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import electron from 'electron';
import { _electron } from 'playwright-core';
import { closeApp, copySpreadStarter, testBook } from './ui-actions.mjs';

// The Inspector shows real artwork in its layout picker. The pictures stay the same nodes while the
// picker is narrowed and widened, the gaps between its cards stay constant, and every card settles where it ends up.
const root = fileURLToPath(new URL('../', import.meta.url));
const work = await mkdtemp(join(root, '.build', 'layout-artwork-'));
const project = join(work, 'Book.imageflow');
const app = await _electron.launch({ executablePath: electron, args: [join(root, '.build/desktop'), '--user-data-dir=' + join(work, 'profile')],
  env: { ...process.env, ELECTRON_RUN_AS_NODE: undefined, IMAGEFLOW_HIDE_WINDOW: '1' } });
try {
  await copySpreadStarter(project);
  const w = await testBook(app, project);
  w.setDefaultTimeout(20000);
  await app.evaluate(({ BrowserWindow }) => BrowserWindow.getAllWindows()[0].setContentSize(1400, 900));

  await w.locator('.spread-thumb[data-spread="settlements"]').click();
  const picker = w.locator('.layout-picker.artwork-grid');
  await picker.locator('img').first().waitFor();
  const results = await picker.evaluate(async grid => {
    const images = [...grid.querySelectorAll('img')];
    await Promise.all(images.map(image => image.decode()));
    const canvas = document.createElement('canvas');
    canvas.width = canvas.height = 64;
    const context = canvas.getContext('2d', { willReadFrequently: true });
    const detailed = images.filter(image => {
      context.drawImage(image, 0, 0, 64, 64);
      return new Set(new Uint32Array(context.getImageData(0, 0, 64, 64).data.buffer)).size > 100;
    }).length;
    const frame = () => new Promise(resolve => requestAnimationFrame(resolve));
    function sample() {
      const boxes = [...grid.querySelectorAll('.layout-option')].map(node => node.getBoundingClientRect());
      const rows = new Map();
      for (const box of boxes) rows.set(box.top, Math.max(rows.get(box.top) ?? -Infinity, box.bottom));
      const ordered = [...rows.entries()];
      return {
        width: grid.offsetWidth,
        gaps: ordered.slice(1).map(([top], i) => top - ordered[i][1]),
        boxes: boxes.map(box => [box.x, box.y, box.width, box.height]),
        reused: images.every((image, i) => grid.querySelectorAll('img')[i] === image),
      };
    }
    const samples = [];
    for (const end of [480, 240]) {
      for (let step = 0; step <= 20; step++) {
        grid.style.width = (end === 480 ? 240 + step * 12 : 480 - step * 12) + 'px';
        await frame();
        samples.push(sample());
      }
      // BookFrame used to refit after 200 ms. Compare against the last drag frame.
      await new Promise(resolve => setTimeout(resolve, 400));
      samples.push(sample());
    }
    grid.style.removeProperty('width');
    return { samples, detailed, count: images.length };
  });
  const { samples, detailed, count } = results;
  assert.ok(detailed > 0, 'Expected detailed artwork in the photo fixture');
  assert.equal(count, await picker.locator('.layout-option').count());
  assert.ok(samples.every(sample => sample.reused && sample.gaps.length));
  const gaps = samples.flatMap(sample => sample.gaps);
  assert.ok(Math.max(...gaps) - Math.min(...gaps) < 0.1, 'Row gaps changed during resize');
  assert.equal(samples[20].width, 480);
  assert.equal(samples[42].width, 240);
  assert.deepEqual(samples[20], samples[21]);
  assert.deepEqual(samples[42], samples[43]);
  const next = picker.getByRole('radio', { name: 'Two photos', exact: true });
  await next.click();
  await w.waitForFunction(() => document.querySelector('.artwork-grid:not([aria-busy]) [aria-label="Two photos"][aria-checked="true"] img')?.naturalWidth);
  console.log('Verified', count, 'layout previews across both resize directions.');
} finally {
  await closeApp(app);
  await rm(work, { recursive: true, force: true });
}
