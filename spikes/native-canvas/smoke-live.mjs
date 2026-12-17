// Run by worker.mjs --smoke against the disposable book, never a user's document.
import assert from 'node:assert/strict';

export async function exerciseEditor(page, handle) {
  page.setDefaultTimeout(10000);
  const bounds = { x: 160, y: 160, width: 900, height: 455 };
  let id = 0;
  async function command(action) {
    const result = await handle({ id: ++id, action, sheet: 1, bounds });
    assert.ifError(result.error);
    return result;
  }
  const project = () => page.evaluate(async () => (await window.imageflow.currentProject()).value.project);
  const live = page.frameLocator('iframe.canvas-live-frame[data-current][data-ready]');
  async function hit(selector, editor) {
    const target = live.locator(selector).first();
    await target.waitFor();
    const box = await target.boundingBox();
    assert.ok(box && box.width > 0 && box.height > 0, selector);
    for (let i = 0; i < 2; i++) {
      await page.mouse.click(box.x + box.width / 2, box.y + box.height / 2);
      if (await page.locator(editor).waitFor({ timeout: 1200 }).then(() => true, () => false)) return;
    }
    throw new Error('Click did not open ' + editor + ' at ' + JSON.stringify(box));
  }
  await command('open');
  await hit('[data-edit][data-inline-text]', '.inline-text-editor.showing');
  const input = page.frameLocator('.inline-text-editor iframe').getByRole('textbox');
  await input.fill('North coast');
  const title = await command('finish');
  assert.ok(title.path);
  await command('presented');
  const afterTitle = await project();
  assert.ok(JSON.stringify(afterTitle).includes('North coast'), 'Title missing from project');
  await command('open');
  await hit('[data-box][data-box-type="photo"]', '.crop-editor');
  const zoom = page.locator('.crop-toolbar .crop-zoom');
  const before = await zoom.innerText();
  await page.locator('.crop-toolbar [aria-label="Zoom in"]').click();
  await page.waitForFunction(old => document.querySelector('.crop-toolbar .crop-zoom')?.textContent !== old, before);
  assert.notEqual(await zoom.innerText(), before);
  const crop = await command('finish');
  await command('presented');
  assert.ok(crop.path && crop.path !== title.path);
  assert.notDeepEqual(await project(), afterTitle, 'Crop missing from project');
  console.log('Sheet 2 inline title and crop saved through React and returned as previews.');
}
