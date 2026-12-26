// What a book does with its assets, on a copy of the starter book with originals outside it:
//  - the Inspector of a selected photo and text, whose words and syntax are edited;
//  - Manage Assets: its filters, what needs attention, Copy into Book for one and for all, which leaves the originals alone and is no step of Undo;
//  - files the book no longer uses, which only go to the Trash (a folder of this check) and only while nothing can bring them back.
// Usage: npm run build && bash mac/build.sh && node mac/checks/manage-assets.mjs [--app path/to/ImageFlow.app] [--shots FOLDER] (opens windows; a locked screen is enough)
import assert from 'node:assert/strict';
import { mkdir, readFile, readdir, rename, writeFile } from 'node:fs/promises';
import { join, resolve } from 'node:path';
import { setTimeout as sleep } from 'node:timers/promises';
import sharp from 'sharp';
import { launch } from './document-app.mjs';
import { windowOf } from './swift-document-edits.mjs';

const option = name => { const at = process.argv.indexOf(name); return at > 0 ? resolve(process.argv[at + 1]) : undefined; };
const shots = option('--shots');
let outside, trash;
const env = {}, app = await launch({ env, app: option('--app') ?? '.build/mac/ImageFlow.app', prepare: async ({ work, book }) => {
  [outside, trash] = [join(work, 'outside'), join(work, 'trash')];
  for (const folder of [outside, trash]) await mkdir(folder);
  env.IMAGEFLOW_TEST_TRASH = trash;
  for (const [name, background] of [['pier.jpg', '#b3543a'], ['far.jpg', '#208040']]) await sharp({ create: { width: 320, height: 240, channels: 3, background } }).toFile(join(outside, name));
  await writeFile(join(outside, 'Note.md'), '---\nplace: Senja\n---\n\n# A note\n\nWe left ==early==.\n');
  // What an import that was undone long ago has left, and a file that somebody else put there.
  await writeFile(join(book, 'photos/ph-0123abcd-012-Old.jpg'), 'a photo of long ago');
  await writeFile(join(book, 'texts/tx-0123abcd-012-loose.md'), 'Loose.\n');
  // A photo more than the layout of its set shows.
  const project = JSON.parse(await readFile(join(book, 'project.json'), 'utf8')), road = project.spreads.find(({ id }) => id === 'road'), items = Array.from({ length: 61 }, (_, index) => 'item-' + index);
  Object.assign(road, { definition: 'dayByDay', params: { dayTitle: 'All of it' }, sets: { days: items }, boxes: Object.fromEntries(items.map(item => [item, { photo: 'shore' }])) });
  await writeFile(join(book, 'project.json'), JSON.stringify(project, null, 2) + '\n');
} });
const { ask, inWindow, until, book } = app;
const manifest = async name => JSON.parse(await readFile(join(book, name), 'utf8'));
const manage = (more = {}) => ask({ cmd: 'manage', ...more });
const editing = () => ask({ cmd: 'editing' });
const saved = () => until('the book is saved', async () => { const [document] = (await ask({ cmd: 'state' })).documents; return !document.unsaved && (await editing()).isCurrent; });
const inspector = (op, more) => inWindow({ cmd: 'inspector', op, ...more });
const asset = async id => until('the Inspector shows ' + id, async () => { const { asset } = await inspector('state'); return asset.visible && asset.id === id && asset; });
const picture = async (name, take) => { if (shots) { await sleep(600); await take(join(shots, name + '.png')); } };
try {
  await app.opened();
  const { message } = await inWindow({ cmd: 'import', op: 'files', paths: ['pier.jpg', 'far.jpg', 'Note.md'].map(name => join(outside, name)), mode: 'link' });
  assert.match(message, /2 photos and 1 text/);
  await saved();
  const photos = await manifest('photos.json'), project = await manifest('project.json');
  const id = name => Object.keys(photos).find(one => photos[one].path?.endsWith('/' + name)), pier = id('pier.jpg'), far = id('far.jpg');
  const note = Object.keys(project.texts).find(one => project.texts[one].path?.endsWith('/Note.md'));

  // The Inspector of an asset.
  await inWindow({ cmd: 'assets', op: 'tab', tab: 'photo' });
  await until('the photos in the strip', async () => (await inWindow({ cmd: 'assets', op: 'select', ids: [pier] })).selectedIDs?.includes(pier));
  let shown = await until('its size', async () => { const now = await asset('photo:' + pier); return now.facts.Size && now; });
  assert.match(shown.facts.Size, /^320 × 240 px/);
  assert.ok(shown.facts['Prints up to'] && shown.actions.includes('Copy into Book…'), JSON.stringify(shown));
  await inspector('assetField', { key: 'title', text: 'The pier', commit: true });
  await inspector('assetField', { key: 'credit', text: 'M. Example' });
  // Left with something still typed.
  await inWindow({ cmd: 'assets', op: 'select', ids: ['shore'] });
  shown = await asset('photo:shore');
  assert.ok(shown.places.length && shown.places.every(([label, layout]) => /^Page/.test(label) && layout), JSON.stringify(shown.places));
  await picture('inspector-photo', path => inWindow({ cmd: 'panels', op: 'snapshot', panel: 'inspector', path }));
  await until('both words in the book', async () => { const { title, credit } = (await manifest('photos.json'))[pier]; return title === 'The pier' && credit === 'M. Example'; });
  assert.equal((await editing()).undo, 'Credit updated');
  await inspector('assetGoTo', { sheet: 6 });
  assert.equal((await inspector('state')).asset.visible, true, 'going to a sheet it is on keeps the asset in the Inspector');
  await inWindow({ cmd: 'assets', op: 'tab', tab: 'text' });
  await inWindow({ cmd: 'assets', op: 'select', ids: [note] });
  shown = await asset('markdown:' + note);
  assert.match(shown.facts.Length, /^\d+ words/);
  await inspector('assetSyntax', { value: 'obsidian' });
  await until('the syntax in the book', async () => (await manifest('project.json')).texts[note].dialect === 'obsidian');
  await picture('inspector-text', path => inWindow({ cmd: 'panels', op: 'snapshot', panel: 'inspector', path }));
  console.log('ok   The Inspector shows a photo and a text, and what is entered there is in the book, for the photo it was typed for');

  // A photo in a box: its bar, and the photos to replace it by.
  const bar = (op, more) => inWindow({ cmd: 'editBar', op, ...more });
  const box = async (sheet, id) => { const { boxes, pages } = (await manifest('project.json')).spreads[sheet - 1]; return (boxes ?? pages?.left?.boxes)[id]; };
  const show = async sheet => { await inWindow({ cmd: 'sidebar', op: 'select', sheet }); await until('sheet ' + sheet, async () => { const place = await inWindow({ cmd: 'place' }); return place.isLive && place.sheet === sheet; }); };
  await show(3);
  await until('the crop bar', async () => { await inspector('selectContent', { id: 'hero' }); await sleep(300); return (await bar('state')).kind === 'crop'; });
  let crop = await until('the photo in the Inspector', async () => { const now = await bar('state'); return now.choices.length && now.center && now; });
  await bar('turn', { by: 'flip-horizontal' });
  await until('the flip', async () => (await box(3, 'hero')).mirror === true);
  await bar('turn', { by: 'left' });
  await until('the turn', async () => (await box(3, 'hero')).rotation === 270);
  await bar('crop', { key: 'zoom', value: 2 });
  await until('the zoom', async () => (await bar('state')).zoom === 2);
  await bar('crop', { key: 'centerX', value: 0.4 });
  await until('the crop', async () => { const { zoom, centerX } = (await box(3, 'hero')).crops?.opener ?? {}; return zoom === 2 && Math.abs(centerX - 0.4) < 0.001; });
  assert.equal((await editing()).undo, 'Crop updated');
  for (const panel of ['values', 'photos']) { await bar('panel', { panel }); await picture(panel === 'values' ? 'crop-values' : 'photo-picker', path => bar('popover', { path })); }
  await bar('panel');
  await inspector('replacePhoto', { photo: 'aurora' });
  await until('the other photo', async () => (await box(3, 'hero')).photo === 'aurora');
  await bar('done');
  await until('no editor', async () => (await bar('state')).kind === 'none');
  await saved();
  const page = windowOf(inWindow, until);
  const { menu } = await page.chooses(() => page.rightClick(0.5, 0.4), 'Show in Assets');
  assert.ok(menu.includes('Flip Horizontally') && !menu.some(title => /Lightroom|Photos$/.test(title)), menu.join(' | '));
  assert.equal((await asset('photo:aurora')).name, 'Northern lights');
  console.log('ok   The bar of a photo turns and flips it, sets its crop as numbers and replaces it, and its menu shows it in Assets');

  // Beyond the limit of a set, and settings that are as the template has them again.
  await show(14);
  await until('the photo beyond the limit', async () => (await inspector('state')).sheet === 14 && inspector('removeContent', { id: 'item-60' }).then(() => true, () => false));
  await until('one less', async () => { const { sets, boxes } = (await manifest('project.json')).spreads[13]; return sets.days.length === 60 && !boxes['item-60'] && boxes['item-59']; });
  assert.match((await editing()).undo, /removed from Photos$/);
  const align = async () => Object.values((await manifest('project.json')).spreads[5].pages).map(({ params }) => params?.align).find(Boolean);
  const shows = value => until('its setting ' + value, async () => { const { fields, sheet } = await inspector('state'); return sheet === 6 && fields.find(({ key }) => key === 'align')?.value === value; });
  await show(6);
  await shows('own');
  await inspector('set', { key: 'align', value: 'facing' });
  await until('the setting in the book', async () => await align() === 'facing');
  await shows('facing');
  await inspector('resetSettings');
  await until('no setting', async () => await align() === undefined);
  assert.equal((await editing()).undo, 'Page settings reset');
  console.log('ok   A photo that its set has no place for can be removed, and the settings of a sheet can be reset');

  // Manage Assets.
  await rename(join(outside, 'far.jpg'), join(outside, 'gone.jpg'));
  await manage({ open: true });
  let list = await until('the photo that is missing', async () => { const now = await manage(); return now.states?.['photo:' + far] === 'Missing' && now; });
  assert.equal(list.canBeMain, false, 'the menu bar stays that of the book');
  const total = list.shown.length;
  assert.deepEqual((await manage({ attention: true })).shown, ['photo:' + far]);
  assert.ok(list.buttons.includes('Locate Folder…') && list.buttons.includes('Copy All 3 into Book…'), JSON.stringify(list.buttons));
  await picture('manage-assets-attention', path => manage({ path }));
  assert.deepEqual((await manage({ attention: false, kind: 'text', search: 'note' })).shown.includes('markdown:' + note), true);
  await manage({ search: '' });
  await inWindow({ cmd: 'source', op: 'locate', key: 'photo:' + far, path: join(outside, 'gone.jpg') });
  await until('nothing needs attention', async () => (await manage()).states['photo:' + far] === '');
  await saved();
  console.log('ok   Manage Assets lists all ' + total + ' assets, by kind and name, and those that need attention');

  // Copy into Book, first not and then in earnest.
  const undo = (await editing()).undo, original = await readFile(join(outside, 'pier.jpg'));
  list = await manage({ open: true, select: ['markdown:' + note], press: 'Copy 1 Selected into Book…' });
  await until('the question', async () => (await manage()).sheet?.some(text => /Undo does not take this back/.test(text)));
  await picture('copy-into-book', path => manage({ path }));
  await ask({ cmd: 'press', title: 'Cancel' });
  await until('no question', async () => !(await manage()).sheet);
  assert.equal((await manifest('project.json')).texts[note].path, join(outside, 'Note.md'));
  await manage({ select: [], press: 'Copy All 3 into Book…' });
  await until('the question', async () => (await manage()).sheet);
  await ask({ cmd: 'press', title: 'Copy into Book' });
  await until('all are copies', async () => Object.values((await manage()).sources).every(source => source === 'package'));
  await saved();
  const now = await manifest('photos.json'), text = (await manifest('project.json')).texts[note];
  assert.equal(now[pier].linked, undefined);
  assert.equal(now[pier].title, 'The pier');
  assert.deepEqual(await readFile(join(book, now[pier].path)), original);
  assert.deepEqual(await readFile(join(outside, 'pier.jpg')), original, 'the original is as it was');
  assert.equal(text.dialect, 'obsidian');
  assert.match(await readFile(join(book, text.path), 'utf8'), /We left ==early==/);
  assert.equal((await editing()).undo, undo, 'no step of Undo');
  await inWindow({ cmd: 'sidebar', op: 'undo' });
  await saved();
  assert.deepEqual((await manifest('photos.json'))[pier].path, now[pier].path, 'Undo of the step before leaves the copies');
  console.log('ok   Copy into Book asks, copies one or all, leaves the originals alone and is no step of Undo');

  // What the book does not use. A photo that was just removed is not among it: Undo needs its file.
  const kept = now[pier].path;
  await manage({ kind: '', select: ['photo:' + pier], press: 'Remove from Book' });
  await until('the photo is gone', async () => !(await manifest('photos.json'))[pier]);
  await saved();
  list = await until('the files', async () => { const found = await manage(); return found.unused?.length === 2 && found; });
  assert.deepEqual([...list.unused].sort(), ['photos/ph-0123abcd-012-Old.jpg', 'texts/tx-0123abcd-012-loose.md']);
  assert.match(list.unusedTitle, /^2 files the book no longer uses/);
  await manage({ select: [], review: true });
  await picture('manage-assets-unused', path => manage({ path }));
  await manage({ review: false, keep: ['texts/tx-0123abcd-012-loose.md'], trash: true });
  await until('the file is in the Trash', async () => (await readdir(trash)).length === 1);
  assert.deepEqual(await readdir(trash), ['ph-0123abcd-012-Old.jpg']);
  await until('one file is left', async () => (await manage()).unused.length === 1);
  await readFile(join(book, kept));
  await readFile(join(book, 'texts/tx-0123abcd-012-loose.md'));
  await inWindow({ cmd: 'sidebar', op: 'undo' });
  await saved();
  assert.equal((await manifest('photos.json'))[pier].path, kept);
  console.log('ok   Of the files that the book does not use only the chosen one is in the Trash, and none that Undo needs is offered');
  if (shots) {
    await manage({ select: ['photo:shore', 'photo:peaks'] });
    await picture('manage-assets', path => manage({ path }));
  }
} catch (error) {
  console.log('FAIL ' + (error.stack ?? error) + '\n' + app.log.split('\n').filter(line => !/^Preview/.test(line)).slice(-15).join('\n'));
  process.exitCode = 1;
} finally { await app.stop(); }
process.exit();
