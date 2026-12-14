import assert from 'node:assert/strict';
import { mkdtemp, rm } from 'node:fs/promises';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import electron from 'electron';
import { _electron } from 'playwright-core';
import { closeApp, testBook } from './ui-actions.mjs';

const root = fileURLToPath(new URL('../', import.meta.url));
const work = await mkdtemp(join(root, '.build', 'thumbnail-artwork-'));
const app = await _electron.launch({ executablePath: electron, args: [join(root, '.build/desktop'), '--user-data-dir=' + join(work, 'profile')],
  env: { ...process.env, ELECTRON_RUN_AS_NODE: undefined, IMAGEFLOW_HIDE_WINDOW: '1' } });
try {
  const page = await testBook(app, join(work, 'Resize.imageflow'), true);
  const owner = await app.browserWindow(page);
  await owner.evaluate(window => window.setContentSize(1500, 1000));
  const list = page.locator('.artwork-list');
  const buttons = list.locator('.spread-thumb');
  await page.waitForFunction(() => document.querySelector('.artwork-list .spread-thumb img')?.naturalWidth);
  await page.locator('.book-frame-book[data-current][data-ready]').waitFor();
  const cover = list.locator('.cover-thumb');
  await cover.locator('img').waitFor();
  await cover.click();
  await page.locator('.cover-thumb[aria-pressed="true"]').waitFor();
  await page.locator('.artwork-grid img').first().waitFor();
  await buttons.first().click();
  await page.waitForFunction(() => document.querySelector('.artwork-grid:not([aria-busy]) img')?.naturalWidth);
  const divider = page.getByRole('separator', { name: 'Resize Sidebar' });
  const sample = () => list.evaluate(node => {
    const images = [...node.querySelectorAll('.spread-thumb .artwork-preview')];
    const boxes = images.map(image => image.getBoundingClientRect());
    return { width: boxes[0].width, gaps: boxes.slice(1).map((box, i) => box.top - boxes[i].bottom),
      height: node.offsetHeight, same: node.querySelector('.spread-thumb img') === window.firstPicture };
  });
  await list.evaluate(node => { window.firstPicture = node.querySelector('.spread-thumb img'); });
  const samples = [await sample()];
  for (const direction of [1, -1]) {
    const box = await divider.boundingBox();
    const x = box.x + box.width / 2, y = box.y + box.height / 2;
    await page.mouse.move(x, y);
    await page.mouse.down();
    for (let i = 1; i <= 14; i++) {
      await page.mouse.move(x + direction * i * 10, y);
      samples.push(await sample());
    }
    await page.mouse.up();
    await page.waitForTimeout(450);
    assert.deepEqual(await sample(), samples.at(-1), 'The sidebar moved after releasing the divider');
  }
  assert.ok(samples[14].width - samples[0].width > 100);
  assert.ok(samples.every(s => s.same && s.gaps.length && s.gaps.every(gap => Math.abs(gap - 34) < 0.1)));
  await buttons.nth(1).click();
  await buttons.nth(1).locator('img').waitFor();
  assert.equal(await buttons.nth(1).getAttribute('aria-current'), 'page');
  const order = () => buttons.evaluateAll(items => items.map(node => node.dataset.spread));
  const before = await order();
  await buttons.nth(1).dragTo(buttons.nth(3));
  await page.waitForFunction(id => document.querySelectorAll('.artwork-list .spread-thumb')[1]?.dataset.spread !== id, before[1]);
  assert.notDeepEqual(await order(), before);
  await buttons.last().scrollIntoViewIfNeeded();
  await buttons.last().locator('img').waitFor();
  assert.equal(await list.locator('iframe').count(), 0);
  console.log('Sidebar artwork passed resizing, selection, reordering and scrolling.');
} finally {
  await closeApp(app);
  await rm(work, { recursive: true, force: true });
}
