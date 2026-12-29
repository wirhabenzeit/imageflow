// What the user does with the boxes of the live sheet besides editing them: a double click on a text shows it in Quick Look, a photo that is dragged onto a
// photo set joins it until the set is full, and a text is chosen from the disk. And the cover of a book whose file names no layout the template has: the page shows
// the first one the template offers.
// Usage: npm run build && bash mac/build.sh && node mac/checks/page-boxes.mjs    (opens a window; a locked screen is enough)
import assert from 'node:assert/strict';
import { readFile, writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { withApp } from './document-app.mjs';
import { windowOf } from './swift-document-edits.mjs';

const photos = (...ids) => Object.fromEntries(ids.map((photo, at) => ['i' + at, { photo, params: {} }]));
const page = (definition, boxes, more = {}) => ({ definition, params: {}, elements: {}, boxes, ...more });

await withApp({ async prepare(book) {
  const file = join(book, 'project.json'), project = JSON.parse(await readFile(file, 'utf8')), template = join(book, 'template/index.tsx');
  // A set that is full with two photos, beside two photos.
  await writeFile(template, (await readFile(template, 'utf8')).replace('dayPhotos(36)', 'dayPhotos(2)'));
  project.spreads.find(({ id }) => id === 'turning').pages = {
    left: page('dayByDayPage', photos('segla'), { sets: { days: ['i0'] } }),
    right: page('gridPage', { hero: { photo: 'hiker', params: {} }, second: { photo: 'segla', params: {} } }),
  };
  project.cover = page('a-layout-of-another-template', {});
  await writeFile(file, JSON.stringify(project, null, 2));
} }, async (app) => {
  const window = windowOf(app.request, (what, read, seconds = 15) => app.until(what, read, Boolean, seconds * 1000)), { ids } = await app.settled();
  const shown = () => app.evaluate('window.__imageflowSheetTest.shown().project');
  const sheet = async (id) => { await window.select(ids.indexOf(id)); await app.until('the sheet', () => app.request({ cmd: 'place' }), ({ isLive, spread }) => isLive && spread === id); };
  const spread = async (id) => (await shown()).spreads.find((one) => one.id === id);
  /** The middles of the live sheet's places of a kind, from the top, once the page takes a press on them. */
  const places = (kind, count) => app.until('the sheet as the book is', () => app.evaluate(`!!document.querySelector('.canvas-grid-stage[data-ready]')`)).then(() => app.until(count + ' of ' + kind, async () => ((await app.request({ cmd: 'pointer', op: 'places', sheet: (await app.settled()).selection })).live ?? [])
    .filter((one) => one.kind === kind).map(({ id, x, y, width, height }) => ({ id, x: x + width / 2, y: y + height / 2 })).sort((a, b) => a.y - b.y || a.x - b.x), (now) => now.length === count, 15_000));
  const notice = (words) => app.until('the notice ' + words, async () => (await app.request({ cmd: 'place' })).notice, (now) => now && words.test(now.text), 15_000);

  await sheet('.cover');
  // The boxes of the first cover layout, live on the page, though the file names another layout.
  await places('photo', 1);
  assert.equal((await shown()).cover.definition, 'a-layout-of-another-template', 'opening the book changes nothing of it');
  console.log('ok   a cover without a layout of the template has the first one it offers');

  await sheet('turning');
  // On the left page the set with one photo, on the right the four places of the grid, the upper two with a photo.
  const [target] = await places('set', 1);
  const box = async (id, count) => (await places('photo', count)).find((one) => one.id === id);
  await window.drag(await box('hero', 5), target);
  await app.until('the photo in the set', () => spread('turning'), ({ pages }) => pages.left.sets.days.length === 2 && !pages.right.boxes.hero?.photo);
  const { pages } = await spread('turning');
  assert.deepEqual(pages.left.sets.days.map((item) => pages.left.boxes[item].photo), ['segla', 'hiker']);
  assert.equal((await notice(/ moved to Photos$/)).isError, false);
  console.log('ok   a photo dragged onto a photo set joins it');

  const full = await spread('turning'), [slot] = await places('set', 1), left = await box('second', 6);
  await window.drag(left, slot);
  await notice(/^Photo set Photos is full: it holds at most 2 photos\.$/);
  assert.deepEqual(await spread('turning'), full, 'the photo stays where it is');
  console.log('ok   a full photo set says so, and the photo stays');

  await sheet('arriving');
  const [text] = await places('markdown', 1);
  await app.request({ cmd: 'surface', click: true, ...text });
  await app.request({ cmd: 'surface', click: true, count: 2, ...text });
  await app.until('Quick Look of the text', async () => (await app.request({ cmd: 'place' })).opened, (opened) => opened.some((one) => /^quick-look .+\.md$/.test(one)), 10_000);
  console.log('ok   a double click on a text shows it in Quick Look');

  await sheet('arriving');
  const chosen = join(app.book, '../../chosen.md');
  await writeFile(chosen, 'Chosen from the disk.\n');
  await window.chooses(() => window.rightClick(text.x, text.y), 'Choose Markdown File…');
  await app.until('the app asks for a file', () => app.request({ cmd: 'place' }), ({ asksFor }) => asksFor === 'text', 10_000);
  await app.request({ cmd: 'place', import: chosen });
  await app.until('the text in the box', async () => {
    const { project, texts } = await app.evaluate('window.__imageflowSheetTest.shown()');
    return texts[project.spreads.find(({ id }) => id === 'arriving').pages.right.boxes.body.text];
  }, (now) => /Chosen from the disk/.test(now ?? ''), 15_000);
  console.log('ok   a text chosen from the disk goes into its box');
});
