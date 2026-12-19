import assert from 'node:assert/strict';
import { mkdir, mkdtemp, readFile, rm, writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import electron from 'electron';
import { _electron } from 'playwright-core';
import { createRouteFixture } from './route-fixture.mjs';
import { clickPage, closeApp, menuAction, testBook } from './ui-actions.mjs';

// The fallbacks of template frames in the app's panel (ADR 0016, #544), drawn from the inspector model:
//  1. The test run without template frames (IMAGEFLOW_NO_TEMPLATE_FRAMES=1) is the reference of a host that lacks
//     `panel-editors` and `picker-components`: an element editor's parameters are generated controls (the starter with
//     the route editor fixture), a component picker shows its axes, a component-only picker nothing, the template's
//     `capabilities` omit both names, and editing on the page by the template keeps working.
//  2. In a normal run a frame that fails keeps its error line and gets the same controls below it; a component-only
//     picker keeps the error line alone.
const root = fileURLToPath(new URL('../', import.meta.url));
const work = await mkdtemp(join(root, '.build', 'fallback-controls-'));
let app;
const launch = (profile, env = {}) => _electron.launch({ executablePath: electron, args: [join(root, '.build/desktop'), '--user-data-dir=' + join(work, profile)],
  env: { ...process.env, ELECTRON_RUN_AS_NODE: undefined, IMAGEFLOW_HIDE_WINDOW: '1', IMAGEFLOW_NO_TEMPLATE_FRAMES: undefined, ...env } });

// A fixture template: a family whose picker is a component with axes beside it, a component-only family, an element whose
// dialog editor owns two parameters, and one whose editor is on the page. `failing`: every component throws.
const fixture = (failing) => `import { Choice, defineTemplate, Element, mm, p, printFormat, Spread, capabilities } from 'imageflow';
import type { ElementEditorProps, LayoutPickerProps } from 'imageflow';
const failing = ${failing};
const badgeParameters = {
  label: p.string({ label: 'Badge label', default: 'Hello', maxLength: 30 }),
  size: p.integer({ label: 'Badge size', default: 3, min: 1, max: 9 }),
  tint: p.string({ label: 'Badge tint', default: 'plain', maxLength: 10 }),
};
function BadgeEditor({ values, set }: ElementEditorProps<typeof badgeParameters, 'label' | 'size'>) {
  if (failing) throw new Error('the badge editor is broken');
  return <input aria-label="Template badge label" value={values.label} onChange={(event) => set({ label: event.target.value })} />;
}
// The note's other parameters are for its bar, which names two of them in another order than declared.
const noteParameters = { note: p.string({ label: 'Page note', default: 'Plain', maxLength: 30 }),
  byline: p.string({ label: 'Byline', default: '', maxLength: 30 }),
  weight: p.integer({ label: 'Weight', default: 1, min: 1, max: 9 }),
  align: p.string({ label: 'Align', default: 'left', options: ['left', 'right'] }),
  shadow: p.boolean({ label: 'Shadow', default: false }),
};
function NoteEditor({ values, set }: ElementEditorProps<typeof noteParameters, 'note'>) {
  return <input aria-label="Note on the page" value={values.note} onChange={(event) => set({ note: event.target.value })} />;
}
function GridPicker({ variants, current, choose, find, readOnly }: LayoutPickerProps) {
  if (failing) throw new Error('the picker is broken');
  const tags = variants.find(({ id }) => id === current)?.variant ?? {};
  return <Choice label="Template columns" value={tags.columns as number} disabled={readOnly}
    options={[2, 3].map((value) => ({ value, label: value + ' template columns' }))} onChange={(value) => choose(find({ columns: value, rows: tags.rows })!)} />;
}
function SoloPicker({ variants }: LayoutPickerProps) {
  if (failing) throw new Error('the solo picker is broken');
  return <p>{variants.length} variants</p>;
}
const plain = (label: string) => ({ label, render: () => <Spread><p>{label}</p></Spread> });
const withElement = (label: string, id: string, element: object, text: string) => ({ label, elements: { [id]: element },
  render: (ctx: any) => <Spread><Element id={id} rect={ctx.geometry.spread('bleed')}><p data-text>{text}</p></Element></Spread> });
export default defineTemplate({ id: 'fallback-controls', version: '1', contract: 1, requires: ['layout-family-choices'],
  format: printFormat({ label: 'Square', trim: { width: mm(100), height: mm(100) }, bleed: mm(0), safe: mm(5), ends: 'inside-covers', pageCount: { min: 2, max: 100, step: 2 } }),
  layoutFamilies: {
    grid: { label: 'Photo grid', picker: { label: 'Grid size', component: GridPicker, choices: [
      { tag: 'columns', label: 'Columns', options: { 2: '2 columns', 3: '3 columns' } },
      { tag: 'rows', label: 'Rows', options: { 2: '2 rows', 3: '3 rows' } },
    ] } },
    solo: { label: 'Solo', picker: { label: 'Solo picker', component: SoloPicker } },
  },
  spreads: {
    g22: { ...plain('Grid 2 × 2'), family: 'grid', variant: { columns: 2, rows: 2 } },
    g32: { ...plain('Grid 3 × 2'), family: 'grid', variant: { columns: 3, rows: 2 } },
    g33: { ...plain('Grid 3 × 3'), family: 'grid', variant: { columns: 3, rows: 3 } },
    s1: { ...plain('Solo one'), family: 'solo', variant: { which: 1 } },
    s2: { ...plain('Solo two'), family: 'solo', variant: { which: 2 } },
    badge: withElement('Badge', 'badge', { label: 'Badge', parameters: badgeParameters,
      editor: { label: 'Edit badge', parameters: ['label', 'size'], component: BadgeEditor } },
      'panel-editors ' + capabilities.includes('panel-editors') + ', picker-components ' + capabilities.includes('picker-components')),
    note: withElement('Note', 'note', { label: 'Note', parameters: noteParameters, bar: ['shadow', 'weight'],
      editor: { label: 'Edit note', parameters: ['note'], component: NoteEditor, presentation: 'inline' } }, 'A note'),
  },
});`;

async function fixtureBook(name, failing) {
  const folder = join(work, name + '.imageflow');
  await mkdir(join(folder, 'template'), { recursive: true });
  await writeFile(join(folder, 'template/index.tsx'), fixture(failing));
  const spreads = ['g22', 's1', 'badge', 'note'].map((definition) => ({ id: definition, definition }));
  await writeFile(join(folder, 'project.json'), JSON.stringify({ schemaVersion: 1, title: name, template: { id: 'fallback-controls', version: '1' }, spreads }));
  await writeFile(join(folder, 'photos.json'), '{}');
  return folder;
}

try {
  // ---- Without template frames: the starter with the route editor fixture ----
  const route = join(work, 'Route.imageflow');
  await createRouteFixture(route);
  app = await launch('profile-route', { IMAGEFLOW_NO_TEMPLATE_FRAMES: '1' });
  const w = await testBook(app, route);
  w.setDefaultTimeout(30000);
  await app.evaluate(({ BrowserWindow }) => BrowserWindow.getAllWindows()[0].setContentSize(1400, 900));
  assert.deepEqual(await w.evaluate(() => window.imageflow.hostWithout()), ['picker-components', 'panel-editors']);
  const readProject = async (folder) => JSON.parse(await readFile(join(folder, 'project.json'), 'utf8'));
  const until = async (read, check, message) => {
    for (let wait = Date.now(); ; await w.waitForTimeout(100)) {
      const value = await read();
      if (check(value)) return value;
      if (Date.now() - wait > 20000) throw new Error(message + ' ' + JSON.stringify(value));
    }
  };
  const showSpread = async (id) => {
    const live = 'iframe.canvas-live-frame[data-spread="' + id + '"][data-current]';
    if (!await w.locator(live).count()) await w.locator('.spread-thumb[data-spread="' + id + '"]').click();
    await w.locator(live + '[data-ready]').waitFor({ timeout: 30000 });
  };
  const live = w.frameLocator('iframe.canvas-live-frame[data-current]');
  const clickElement = async (id, element) => {
    await showSpread(id);
    const target = live.locator('[data-spread="' + id + '"] [data-element="' + element + '"]');
    await target.scrollIntoViewIfNeeded();
    await w.waitForTimeout(200);
    const box = await target.boundingBox();
    await clickPage(w, box.x + box.width / 2, box.y + box.height / 2);
  };
  const undo = (page) => page.getByRole('button', { name: 'Undo', exact: true }).click();
  const routeParams = async () => (await readProject(route)).spreads.find(({ id }) => id === 'road').elements.route.params;

  await clickElement('road', 'route');
  const dialog = w.getByRole('dialog', { name: 'Edit route' });
  await dialog.waitFor();
  // No frame and no error line: the editor's parameters are generated controls, as for a host that cannot run its component.
  assert.equal(await dialog.locator('iframe').count(), 0, 'no editor frame');
  assert.equal(await dialog.getByRole('alert').count(), 0, 'no error line');
  assert.equal(await dialog.getByText('Loading…').count(), 0, 'not loading');
  assert.equal(await dialog.getByRole('combobox', { name: 'GPX track' }).inputValue(), 'kvaenan');
  const zoom = dialog.getByRole('spinbutton', { name: 'Zoom' });
  assert.equal(await zoom.inputValue(), '1');
  await zoom.fill('2');
  await zoom.blur();
  await until(routeParams, (params) => params.zoom === 2, 'The zoom did not reach the book.');
  assert.deepEqual(await routeParams(), { track: 'kvaenan', zoom: 2 });
  // The dialog stays open and usable after its own save (the book's own change does not make the editor stale).
  assert.equal(await dialog.getByRole('alert').count(), 0, 'still no error line after a change');
  await dialog.getByRole('button', { name: 'Close', exact: true }).click();
  await dialog.waitFor({ state: 'detached' });
  await undo(w);
  await until(routeParams, (params) => !('zoom' in params), 'Undo did not restore the zoom.');
  assert.deepEqual(await routeParams(), { track: 'kvaenan' });
  await showSpread('road');
  console.log('without frames: the route editor\'s parameters are generated controls that write and undo');
  await closeApp(app);

  // ---- Without template frames: a fixture with component pickers and editors ----
  const folder = await fixtureBook('Fixture', false);
  app = await launch('profile-fixture', { IMAGEFLOW_NO_TEMPLATE_FRAMES: '1' });
  const f = await testBook(app, folder);
  f.setDefaultTimeout(30000);
  await app.evaluate(({ BrowserWindow }) => BrowserWindow.getAllWindows()[0].setContentSize(1400, 900));
  const read = () => readProject(folder);
  const state = async (id) => (await read()).spreads.find((spread) => spread.id === id);
  const live2 = f.frameLocator('iframe.canvas-live-frame[data-current]');
  const open = async (id) => {
    await f.locator('.spread-thumb[data-spread="' + id + '"]').click();
    await f.locator('iframe.canvas-live-frame[data-spread="' + id + '"][data-current][data-ready]').waitFor({ timeout: 30000 });
  };
  const inspector = f.locator('.inspector').first();
  const waitFor = async (check, message) => {
    for (let wait = Date.now(); ; await f.waitForTimeout(100)) {
      if (await check()) return;
      if (Date.now() - wait > 20000) throw new Error(message);
    }
  };

  // The host lacks both surfaces: the template reads that from `capabilities` too.
  await open('badge');
  assert.equal(await live2.locator('[data-spread="badge"] [data-text]').textContent(), 'panel-editors false, picker-components false');
  // The Book check names what the host replaces, as a host without the surfaces does (here: a template whose `spreads` is a record).
  const warned = async (page) => (await page.evaluate(async () => window.imageflow.checkBook((await window.imageflow.currentProject()).value.id, {}))).value.diagnostics.map(({ code }) => code);
  const named = await warned(f);
  assert.ok(named.includes('declaration-host-editor') && named.includes('declaration-host-picker'), 'The Book check does not name what the host replaces: ' + JSON.stringify(named));
  // A component picker with axes shows them, without a frame.
  await open('g22');
  const columns = inspector.getByRole('radiogroup', { name: 'Columns' });
  await columns.waitFor();
  await inspector.getByRole('radiogroup', { name: 'Rows' }).waitFor();
  assert.equal(await inspector.locator('iframe.element-editor-frame').count(), 0, 'no picker frame');
  assert.equal(await inspector.getByRole('alert').count(), 0, 'no error line');
  assert.equal(await inspector.getByText('Template columns').count(), 0, 'the template\'s own picker is not shown');
  await columns.getByRole('radio', { name: '3 columns' }).click();
  await waitFor(async () => (await state('g22'))?.definition === 'g32', 'The picker\'s axis did not switch the layout.');
  await undo(f);
  await waitFor(async () => (await state('g22'))?.definition === 'g22', 'Undo did not restore the layout.');
  // A component-only picker has no axes: nothing is drawn for it, and there is no error either.
  await open('s1');
  assert.equal(await inspector.locator('iframe.element-editor-frame').count(), 0, 'no frame for a component-only picker');
  assert.equal(await inspector.locator('.layout-family-field').count(), 0, 'nothing for a component-only picker');
  assert.equal(await inspector.getByRole('alert').count(), 0);

  // An element editor in the dialog is generated controls: its owned parameters, and the others below.
  const clickIn = async (id, element) => {
    await open(id);
    const target = live2.locator('[data-spread="' + id + '"] [data-element="' + element + '"]');
    await target.scrollIntoViewIfNeeded();
    await f.waitForTimeout(200);
    const box = await target.boundingBox();
    await clickPage(f, box.x + box.width / 2, box.y + box.height / 2);
  };
  await clickIn('badge', 'badge');
  const badge = f.getByRole('dialog', { name: 'Edit badge' });
  await badge.waitFor();
  assert.equal(await badge.locator('iframe').count(), 0);
  assert.equal(await badge.getByRole('alert').count(), 0);
  assert.equal(await badge.getByLabel('Template badge label').count(), 0, 'the template\'s editor is not drawn');
  const label = badge.getByRole('textbox', { name: 'Badge label' });
  assert.equal(await label.inputValue(), 'Hello');
  assert.equal(await badge.getByRole('spinbutton', { name: 'Badge size' }).inputValue(), '3');
  assert.equal(await badge.getByRole('textbox', { name: 'Badge tint' }).inputValue(), 'plain', 'the element\'s other parameters stay');
  await label.fill('Changed');
  await label.blur();
  await waitFor(async () => (await state('badge')).elements?.badge?.params?.label === 'Changed', 'The label did not reach the book.');
  const tint = badge.getByRole('textbox', { name: 'Badge tint' });
  await tint.fill('red');
  await tint.blur();
  await waitFor(async () => (await state('badge')).elements.badge.params.tint === 'red', 'The other parameter did not reach the book.');
  await badge.getByRole('button', { name: 'Close', exact: true }).click();
  await badge.waitFor({ state: 'detached' });
  await undo(f);
  await undo(f);
  await waitFor(async () => !(await state('badge')).elements?.badge?.params || Object.keys((await state('badge')).elements.badge.params).length === 0, 'Undo did not restore the parameters.');

  // Editing on the page by the template keeps working: the inline editor is the template's own frame.
  await clickIn('note', 'note');
  const note = f.frameLocator('iframe.inline-editor-frame').getByLabel('Note on the page');
  await note.waitFor();
  assert.equal(await f.locator('.element-editor').count(), 0, 'no panel for an editor on the page');
  await note.fill('On the page');
  await waitFor(async () => (await state('note')).elements?.note?.params?.note === 'On the page', 'The inline editor did not save.');
  await f.getByRole('toolbar', { name: 'Edit note' }).getByRole('button', { name: /^Done/ }).click();
  await f.locator('iframe.inline-editor-frame').waitFor({ state: 'detached' });
  console.log('without frames: the fixture shows axes, generated editor controls, no error lines; the page editor works');

  // The element's `bar` (#562): the named parameters are in the bar, in its order, and the others under More settings.
  // With the Inspector docked, it holds these controls and the bar keeps none, so hide it.
  await menuAction(app, 'Hide Inspector');
  assert.ok(!(await warned(f)).includes('declaration-bar-ignored'), 'the Book check accepts the bar');
  await clickIn('note', 'note');
  await note.waitFor();
  const bar = f.getByRole('toolbar', { name: 'Edit note' });
  const shadow = bar.getByRole('checkbox', { name: 'Shadow' }), weight = bar.getByRole('spinbutton', { name: 'Weight' });
  await shadow.waitFor();
  await weight.waitFor();
  // A number with limits is a slider and a number field, both named for the parameter.
  const inBar = await bar.locator('input, select, textarea').evaluateAll((controls) => [...new Set(controls.map((control) =>
    (control.getAttribute('aria-label') ?? control.closest('label').textContent).trim().replace(/ slider$/, '')))]);
  assert.deepEqual(inBar, ['Shadow', 'Weight'], 'only the named parameters are in the bar, in its order');
  assert.ok((await shadow.boundingBox()).x < (await weight.boundingBox()).x, 'in the order bar declares');
  await bar.getByRole('button', { name: 'More settings', exact: true }).click();
  const more = bar.getByRole('dialog', { name: 'More settings', exact: true });
  const byline = more.getByRole('textbox', { name: 'Byline' });
  await byline.waitFor();
  assert.equal(await more.getByText('Align').count(), 1);
  assert.equal(await more.getByRole('checkbox', { name: 'Shadow' }).count() + await more.getByRole('spinbutton', { name: 'Weight' }).count(), 0,
    'what is in the bar is not repeated under More settings');
  const noteParams = async () => (await state('note')).elements?.note?.params ?? {};
  await byline.fill('Ana');
  await byline.blur();
  await waitFor(async () => (await noteParams()).byline === 'Ana', 'The setting under More settings did not save.');
  await bar.getByRole('button', { name: /^Done/ }).click();
  await f.locator('iframe.inline-editor-frame').waitFor({ state: 'detached' });
  await undo(f);
  await waitFor(async () => !('byline' in await noteParams()), 'Undo did not restore the setting.');
  assert.equal((await noteParams()).note, 'On the page', 'and only that');
  console.log('the element bar shows what `bar` names, in its order, with the rest under More settings; a change there saves and undoes');
  await closeApp(app);

  // ---- Normal run, failing frames: the error line stays, the fallback is drawn below it ----
  const broken = await fixtureBook('Broken', true);
  app = await launch('profile-broken');
  const b = await testBook(app, broken);
  b.setDefaultTimeout(30000);
  await app.evaluate(({ BrowserWindow }) => BrowserWindow.getAllWindows()[0].setContentSize(1400, 900));
  assert.deepEqual(await b.evaluate(() => window.imageflow.hostWithout()), []);
  const readBroken = async () => JSON.parse(await readFile(join(broken, 'project.json'), 'utf8'));
  const brokenState = async (id) => (await readBroken()).spreads.find((spread) => spread.id === id);
  const live3 = b.frameLocator('iframe.canvas-live-frame[data-current]');
  const wait3 = async (check, message) => {
    for (let wait = Date.now(); ; await b.waitForTimeout(100)) {
      if (await check()) return;
      if (Date.now() - wait > 20000) throw new Error(message);
    }
  };
  const open3 = async (id) => {
    await b.locator('.spread-thumb[data-spread="' + id + '"]').click();
    await b.locator('iframe.canvas-live-frame[data-spread="' + id + '"][data-current][data-ready]').waitFor({ timeout: 30000 });
  };
  const inspector3 = b.locator('.inspector').first();
  assert.deepEqual((await warned(b)).filter((code) => code.startsWith('declaration-host')), [], 'the desktop app lacks nothing');
  await open3('badge');
  // The desktop app has both surfaces.
  assert.equal(await live3.locator('[data-spread="badge"] [data-text]').textContent(), 'panel-editors true, picker-components true');
  await open3('g22');
  const failed = inspector3.getByRole('region', { name: 'Grid size' });
  await failed.getByRole('alert').waitFor();
  assert.match(await failed.getByRole('alert').textContent(), /The picker stopped working: the picker is broken/);
  await failed.getByRole('radiogroup', { name: 'Columns' }).waitFor();
  await failed.getByRole('radiogroup', { name: 'Rows' }).waitFor();
  await failed.getByRole('radiogroup', { name: 'Columns' }).getByRole('radio', { name: '3 columns' }).click();
  await wait3(async () => (await brokenState('g22'))?.definition === 'g32', 'The failed picker\'s axis did not switch the layout.');
  await b.getByRole('button', { name: 'Undo', exact: true }).click();
  await wait3(async () => (await brokenState('g22'))?.definition === 'g22', 'Undo did not restore the layout.');
  // A component with no axes keeps the error line alone.
  await open3('s1');
  const solo = inspector3.getByRole('region', { name: 'Solo picker' });
  await solo.getByRole('alert').waitFor();
  assert.match(await solo.getByRole('alert').textContent(), /The picker stopped working: the solo picker is broken/);
  assert.equal(await solo.getByRole('radiogroup').count(), 0, 'no axes to draw');
  // The editor's frame fails: the error line, and the generated controls beneath it.
  await open3('badge');
  const target = live3.locator('[data-spread="badge"] [data-element="badge"]');
  await target.scrollIntoViewIfNeeded();
  await b.waitForTimeout(200);
  const box = await target.boundingBox();
  await clickPage(b, box.x + box.width / 2, box.y + box.height / 2);
  const editor = b.getByRole('dialog', { name: 'Edit badge' });
  await editor.getByRole('alert').waitFor();
  assert.match(await editor.getByRole('alert').textContent(), /The editor stopped working: the badge editor is broken/);
  const label3 = editor.getByRole('textbox', { name: 'Badge label' });
  await label3.waitFor();
  await label3.fill('Fallback');
  await label3.blur();
  await wait3(async () => (await brokenState('badge')).elements?.badge?.params?.label === 'Fallback', 'The fallback control did not reach the book.');
  // Still the error, and no second message: the book changed by our own write is not a conflict.
  assert.equal(await editor.getByRole('alert').count(), 1);
  assert.equal(await editor.getByRole('spinbutton', { name: 'Badge size' }).inputValue(), '3');
  await editor.getByRole('button', { name: 'Close', exact: true }).click();
  await editor.waitFor({ state: 'detached' });
  await b.getByRole('button', { name: 'Undo', exact: true }).click();
  await wait3(async () => { const params = (await brokenState('badge')).elements?.badge?.params; return !params || !('label' in params); }, 'Undo did not restore the label.');
  console.log('failing frames: error lines stay, the fallback is drawn below them, component-only picker has the error alone');
} finally {
  if (app) await closeApp(app);
  await rm(work, { recursive: true, force: true }).catch(() => {});
}
