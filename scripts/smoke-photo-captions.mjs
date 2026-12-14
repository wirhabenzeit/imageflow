import assert from 'node:assert/strict';
import { mkdir, mkdtemp, writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import sharp from 'sharp';
import electron from 'electron';
import { _electron } from 'playwright-core';
import { checkCompositionKeys, clickPage, closeApp, menuAction, popupAction, testBook } from './ui-actions.mjs';

// The 25 November evening beta findings in the app: a photo only set aside is not marked used (UI-016), a choice too
// wide for the Inspector becomes a menu instead of scrolling it sideways (UI-015), and a placed photo's caption is
// edited where the photo is, switching on the box setting that shows it (UI-014), and only boxes that print a caption
// offer Caption… in their toolbar (UI-017); the caption ctx.Caption prints is typed on the page (UI-019).
const root = fileURLToPath(new URL('../', import.meta.url));
const work = await mkdtemp(join(root, '.build/photo-captions-'));
const folder = join(work, 'Captions.imageflow');
for (const dir of ['template', 'photos']) await mkdir(join(folder, dir), { recursive: true });
const variants = { bleed: 'Full bleed', margins: 'In the margins', landscape: 'Landscape', framed: 'Framed', small: 'Small' };
await writeFile(join(folder, 'template/index.tsx'), `import {defineTemplate,mm,p,printFormat,box,Spread} from 'imageflow';
const caption = p.boolean({label:'Show caption',default:false,shows:'caption'});
const single = (style: string, label: string) => ({label, family:'single', variant:{style}, boxes:{hero:box.photo('Photo',{caption,credit:p.string({label:'Credit',default:''})})},
  render:(ctx: any)=><Spread><ctx.PhotoBox id="hero" rect={ctx.geometry.page('left','safe')}/><ctx.Caption box="hero" className="caption" rect={{x:120,y:20,width:60,height:20}}/></Spread>});
export default defineTemplate({id:'captions',version:'1',contract:1,
format:printFormat({label:'Book',trim:{width:mm(100),height:mm(120)},bleed:{all:mm(3),binding:mm(0)},safe:mm(8),ends:'inside-covers',pageCount:{min:2,max:100,step:2}}),
layoutFamilies:{single:{label:'Single photo',picker:{label:'Single photo',choice:{tag:'style',options:${JSON.stringify(variants)}}}}},
spreads:{${Object.entries(variants).map(([style, label]) => `${style}:single('${style}','${label}')`).join(',')},
trio:{label:'Three photos',boxes:{hero:box.photo('Photo'),third:box.photo('Third')},render:(ctx: any)=><Spread><ctx.PhotoBox id="hero" rect={ctx.geometry.page('left','safe')}/><ctx.PhotoBox id="third" rect={ctx.geometry.page('right','safe')}/></Spread>}}});`);
// As after switching from Three photos: the third photo is stored on the spread, and its layout has no box for it.
await writeFile(join(folder, 'project.json'), JSON.stringify({ schemaVersion: 1, title: 'Captions', template: { id: 'captions', version: '1' },
  spreads: [{ id: 'one', definition: 'bleed', boxes: { hero: { photo: 'shown' }, third: { photo: 'aside' } } },
    { id: 'two', definition: 'trio', boxes: { hero: { photo: 'grid' } } }] }));
for (const [id, background] of [['shown', '#709fb0'], ['aside', '#cbb68b'], ['loose', '#8b6f9a'], ['grid', '#6f9a7a']]) {
  await sharp({ create: { width: 800, height: 600, channels: 3, background } }).jpeg().toFile(join(folder, 'photos', id + '.jpg'));
}
await writeFile(join(folder, 'photos.json'), JSON.stringify(Object.fromEntries(['shown', 'aside', 'loose', 'grid'].map((id) => [id, { path: 'photos/' + id + '.jpg', title: id }]))));
const app = await _electron.launch({ executablePath: electron, args: [join(root, '.build/desktop'), '--user-data-dir=' + join(work, 'profile')], env: { ...process.env, IMAGEFLOW_HIDE_WINDOW: '1' } });
const until = async (check, message = 'Operation completed') => { for (let i = 0; i < 250; i++) { if (await check()) return; await new Promise((resolve) => setTimeout(resolve, 40)); } assert.ok(await check(), message); };
const current = async (page) => (await page.evaluate(() => window.imageflow.currentProject())).value;
try {
  const page = await testBook(app, folder);
  const errors = []; page.on('pageerror', (error) => errors.push(error.message));
  await page.locator('.canvas .canvas-live-frame[data-current][data-ready]').waitFor();

  // UI-016: the placed photo has its check mark; the one set aside has none, and says where it is.
  await page.locator('.source-photo[data-id="shown"] .badge[aria-label="Used once"]').waitFor();
  await until(async () => /set aside on page/.test(await page.locator('.source-photo[data-id="aside"]').getAttribute('title') ?? ''), 'the tile names where it is set aside');
  assert.equal(await page.locator('.source-photo[data-id="aside"] .badge').count(), 0);
  await page.locator('.source-photo[data-id="aside"]').click();
  await page.locator('.source-inspector').getByText('Not placed').waitFor();
  await page.locator('.source-inspector').getByText('Set aside on').waitFor();
  await page.locator('.sources-bar .photo-filter-trigger').click();
  await page.getByRole('dialog', { name: 'Filter photos' }).getByRole('radio', { name: 'Unused' }).click();
  await page.keyboard.press('Escape');
  await until(async () => await page.locator('.source-photo').count() === 2, 'Unused lists the photo set aside and the loose one');
  assert.deepEqual(await page.locator('.source-photo').evaluateAll((tiles) => tiles.map((tile) => tile.dataset.id).sort()), ['aside', 'loose']);

  // UI-015: five variants do not fit the Inspector, so the choice is a menu, and the Inspector does not scroll sideways.
  await page.locator('.spread-thumb[data-spread="one"]').click();
  const family = page.locator('.inspector .layout-family-field');
  await family.waitFor();
  await until(async () => await family.locator('select').count() === 1, 'the overflowing choice became a menu');
  const inspector = page.locator('.inspector');
  assert.ok(await inspector.evaluate((node) => node.scrollWidth <= node.clientWidth), 'the Inspector does not scroll sideways');
  await family.locator('select').selectOption({ label: 'Framed' });
  await until(async () => (await current(page)).project.spreads[0].definition === 'framed', 'the menu chooses a variant');

  // UI-014: Caption… beside the box's settings; the first caption switches on Show caption, a click elsewhere saves it.
  await page.locator('.canvas .canvas-live-frame[data-current][data-ready]').waitFor();
  await page.getByRole('button', { name: 'Edit Photo', exact: true }).click();
  const toolbar = page.locator('.crop-toolbar');
  // The photo's bar is named after its box like the other bars, its buttons are one height, and Done shows its key.
  assert.equal(await page.getByRole('toolbar', { name: 'Edit Photo', exact: true }).count(), 1);
  assert.equal(await toolbar.getByRole('button', { name: 'Done', exact: true }).getAttribute('title'), 'Done (↩)');
  const heights = await toolbar.locator('button').evaluateAll((nodes) => [...new Set(nodes.map((node) => node.getBoundingClientRect().height))]);
  assert.equal(heights.length, 1, 'the toolbar’s buttons are one height: ' + heights.join(', '));
  // Reset Crop is named and reported as elsewhere.
  const status = () => page.locator('.status-bar .status').innerText();
  await toolbar.getByRole('button', { name: 'Zoom in', exact: true }).click();
  await until(async () => (await status()).startsWith('Crop updated'), 'zooming updates the crop');
  assert.match(await toolbar.getByRole('button', { name: 'Reset Crop', exact: true }).getAttribute('title'), /^Fit the photo to its frame/);
  await toolbar.getByRole('button', { name: 'Reset Crop', exact: true }).click();
  await until(async () => (await status()).startsWith('Crop reset'), 'Reset Crop says “Crop reset”');
  const photoPanel = page.locator('.selection-editor');
  await photoPanel.getByRole('textbox', { name: 'Credit' }).waitFor();
  await menuAction(app, 'Focus Mode');
  await toolbar.getByRole('button', { name: 'More settings', exact: true }).click();
  await toolbar.getByRole('textbox', { name: 'Credit' }).fill('From the canvas');
  await menuAction(app, 'Show Sidebar');
  await until(async () => (await current(page)).project.spreads[0].boxes.hero.params.credit === 'From the canvas',
    'leaving Focus Mode via Sidebar commits the canvas field before docking');
  await photoPanel.getByRole('textbox', { name: 'Credit' }).waitFor();
  // Model a template flyout with its own Escape handler. Crop listens in capture phase,
  // so the event must reach the dialog even when focus is on one of its buttons.
  await photoPanel.evaluate(panel => {
    const dialog = document.createElement('div');
    dialog.setAttribute('role', 'dialog');
    const button = document.createElement('button');
    dialog.append(button);
    panel.append(dialog);
    dialog.addEventListener('keydown', event => {
      if (event.key === 'Escape') { event.preventDefault(); dialog.remove(); }
    });
    button.focus();
  });
  await page.keyboard.press('Escape');
  assert.equal(await photoPanel.getByRole('dialog').count(), 0);
  assert.equal(await toolbar.count(), 1, 'Escape in an Inspector dialog leaves crop editing active');
  await photoPanel.screenshot({ path: join(work, 'photo-inspector.png') });
  await photoPanel.getByRole('textbox', { name: 'Credit' }).fill('Edited in the inspector');
  await menuAction(app, 'Hide Inspector');
  await until(async () => (await current(page)).project.spreads[0].boxes.hero.params.credit === 'Edited in the inspector', 'the photo settings save without ending the crop');
  // The box's settings that do not fit the row are under More settings, a cog; More photo actions is three dots.
  const more = toolbar.getByRole('button', { name: 'More settings', exact: true });
  const glyphs = await Promise.all([more, toolbar.locator('.crop-more .action-menu-trigger')].map((button) => button.locator('svg path').getAttribute('d')));
  assert.notEqual(glyphs[0], glyphs[1], 'the two menus of the photo toolbar have different icons');
  await more.click();
  const settings = toolbar.getByRole('dialog', { name: 'More settings', exact: true });
  await settings.getByRole('textbox', { name: 'Credit' }).fill('Anna');
  // Escape closes the flyout, not the photo's toolbar, and applies what was typed in it, as Done would.
  await page.keyboard.press('Escape');
  await settings.waitFor({ state: 'detached' });
  assert.equal(await toolbar.count(), 1, 'Escape closed More settings, not the photo toolbar');
  await until(async () => (await current(page)).project.spreads[0].boxes.hero.params.credit === 'Anna', 'the typed setting is applied');
  await page.mouse.move(5, 5);
  await page.getByRole('button', { name: 'Reveal Inspector' }).click();
  await page.locator('.inspector-host[data-preview]').waitFor({ timeout: 3000 });
  assert.equal(await photoPanel.count(), 0, 'previewing the Inspector keeps crop controls on the canvas');
  await more.waitFor();
  await page.getByRole('button', { name: 'Pin Inspector' }).hover();
  await page.mouse.move(5, 5);
  await page.locator('.inspector-host[data-preview]').waitFor({ state: 'detached' });
  await menuAction(app, 'Show Inspector');
  await photoPanel.locator('.inspect-caption').click();
  await toolbar.getByRole('textbox', { name: 'Caption of shown' }).fill('At the pass');
  await page.locator('.spread-thumb[data-spread="one"]').click();
  await until(async () => (await current(page)).photoIndex.shown.caption === 'At the pass', 'the caption is saved when the photo is deselected');
  assert.equal((await current(page)).project.spreads[0].boxes.hero.params.caption, true, 'Show caption is switched on for the first caption');

  // Edit Caption… in the Inspector's list opens the field at once; Escape keeps the saved caption.
  await page.locator('.canvas .canvas-live-frame[data-current][data-ready]').waitFor();
  const items = await popupAction(app, page, page.getByRole('button', { name: 'Edit Photo', exact: true }), 'Edit Caption…', { button: 'right' });
  assert.ok(items.some(({ label }) => label === 'Edit Caption…'));
  const field = page.getByRole('textbox', { name: 'Caption of shown' });
  await until(async () => await field.count() === 1 && await field.evaluate((node) => node === document.activeElement), 'the caption field opens in focus');
  assert.equal(await field.evaluate((node) => getComputedStyle(node).resize), 'vertical', 'the field has the app’s field styles');
  await field.fill('Discarded');
  await checkCompositionKeys(field);
  await page.keyboard.press('Escape');
  // Escape asks before it discards a typed caption, as it does on the page; Escape again keeps editing.
  const discardCaption = page.getByRole('alertdialog', { name: 'Discard changes' });
  await discardCaption.getByRole('button', { name: 'Keep Editing', exact: true }).waitFor();
  await page.keyboard.press('Escape');
  await until(async () => await discardCaption.count() === 0 && await field.evaluate((node) => node === document.activeElement && node.value === 'Discarded'), 'Keep Editing returns to the typed caption');
  assert.equal((await current(page)).photoIndex.shown.caption, 'At the pass', 'asking saves nothing');
  // Escape keeps editing from anywhere in the panel while it asks: from its Close button, and from the field itself.
  for (const elsewhere of [toolbar.getByRole('button', { name: 'Close caption', exact: true }), field]) {
    await page.keyboard.press('Escape');
    await discardCaption.getByRole('button', { name: 'Keep Editing', exact: true }).waitFor();
    await elsewhere.focus();
    await page.keyboard.press('Escape');
    await until(async () => await discardCaption.count() === 0, 'Escape answers the question');
    assert.ok(await field.evaluate((node) => node === document.activeElement && node.value === 'Discarded'), 'Escape kept the caption panel and its typing');
    await new Promise((resolve) => setTimeout(resolve, 200));
    assert.equal((await current(page)).photoIndex.shown.caption, 'At the pass', 'Escape while asking saves nothing');
  }
  await page.keyboard.press('Escape');
  await discardCaption.getByRole('button', { name: 'Discard Changes', exact: true }).click();
  await until(async () => await field.count() === 0, 'Discard Changes closes the caption');
  assert.equal((await current(page)).photoIndex.shown.caption, 'At the pass');
  // With nothing typed, Escape closes the caption at once and leaves the photo selected.
  await toolbar.getByRole('button', { name: 'Caption…' }).click();
  await field.waitFor();
  await page.keyboard.press('Escape');
  await until(async () => await field.count() === 0, 'Escape closes an unchanged caption');
  assert.equal(await toolbar.count(), 1, 'Escape closed the caption, not the photo toolbar');
  assert.ok(await toolbar.getByRole('button', { name: 'Caption…' }).evaluate((node) => node === document.activeElement), 'Escape restores the caption trigger');
  assert.equal((await current(page)).photoIndex.shown.caption, 'At the pass');
  // A request is used up: selecting the photo again later opens its toolbar without the caption.
  await toolbar.getByRole('button', { name: 'Done', exact: true }).click();
  await toolbar.waitFor({ state: 'detached' });
  await page.getByRole('button', { name: 'Edit Photo', exact: true }).click();
  await toolbar.getByRole('button', { name: 'Caption…' }).waitFor();
  assert.equal(await field.count(), 0, 'the caption stays closed');

  // UI-019: the caption ctx.Caption prints is typed where it prints and saved with the photo; discarding with Escape keeps it.
  await toolbar.getByRole('button', { name: 'Done', exact: true }).click();
  await toolbar.waitFor({ state: 'detached' });
  const ready = '.canvas .canvas-live-frame[data-current][data-ready]';
  const printed = page.frameLocator(ready).locator('[data-spread="one"] [data-caption="hero"]');
  const typing = page.frameLocator('.inline-text-editor iframe').getByRole('textbox');
  const openCaption = async () => {
    await page.locator(ready).waitFor();
    const at = await printed.boundingBox();
    await clickPage(page, at.x + at.width / 2, at.y + at.height / 2);
    await typing.waitFor();
    await page.locator('.inline-text-editor.showing').waitFor();
  };
  assert.equal(await printed.innerText(), 'At the pass');
  await openCaption();
  assert.equal(await typing.innerText(), 'At the pass', 'typing starts from the printed caption');
  await typing.fill('Discarded');
  await typing.evaluate((node) => node.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true })));
  // Escape asks before it discards typing.
  await page.getByRole('alertdialog', { name: 'Discard changes' }).getByRole('button', { name: 'Discard Changes', exact: true }).click();
  await page.locator('.inline-text-editor').waitFor({ state: 'detached' });
  assert.equal((await current(page)).photoIndex.shown.caption, 'At the pass', 'Escape keeps the saved caption');
  await openCaption();
  await typing.fill('Over the pass');
  await page.getByRole('button', { name: 'Done', exact: true }).click();
  await page.locator('.inline-text-editor').waitFor({ state: 'detached' });
  await until(async () => (await current(page)).photoIndex.shown.caption === 'Over the pass', 'Done saves the caption with the photo');
  await until(async () => await printed.innerText() === 'Over the pass', 'the page prints the new caption');

  // UI-017: Three photos has no Show caption, so its photo offers no Caption…; Edit Caption… still opens the field,
  // which says the layout doesn't print it.
  await page.locator('.spread-thumb[data-spread="two"]').click();
  await page.locator('.canvas .canvas-live-frame[data-current][data-ready]').waitFor();
  await page.getByRole('button', { name: 'Edit Photo', exact: true }).click();
  await toolbar.getByRole('button', { name: 'Done', exact: true }).waitFor();
  assert.equal(await toolbar.getByRole('button', { name: 'Caption…' }).count(), 0, 'no Caption… where the layout prints no caption');
  await toolbar.getByRole('button', { name: 'Done', exact: true }).click();
  await toolbar.waitFor({ state: 'detached' });
  await popupAction(app, page, page.getByRole('button', { name: 'Edit Photo', exact: true }), 'Edit Caption…', { button: 'right' });
  await page.getByRole('textbox', { name: 'Caption of grid' }).waitFor();
  await page.getByText('This layout doesn’t print captions.').waitFor();
  assert.deepEqual(errors, []);
  await page.screenshot({ path: join(work, 'captions.png') });
  // Edit Caption… can open a panel even on layouts without a Caption button.
  await page.keyboard.press('Escape');
  await page.getByRole('textbox', { name: 'Caption of grid' }).waitFor({ state: 'detached' });
  assert.ok(await toolbar.evaluate((node) => node.contains(document.activeElement) && document.activeElement.matches('button:enabled')),
    'a layout without a Caption button returns focus to an enabled toolbar button');
  await page.keyboard.press('Escape');
  await toolbar.waitFor({ state: 'detached' });
  console.log('Set-aside photos, overflowing choices and captions passed:', work);
} finally { await closeApp(app); }
