// The asset panel's own surfaces, on a copy of the starter book with more texts and files, two photos of Lightroom Classic and two of Apple Photos:
//  - the header at a wide and a narrow window: every control inside, none over another, none cut; a control without its title has an icon with a tooltip;
//  - the panel's edge: dragged, the tiles follow, the canvas keeps its zoom and what is in its middle, as when the window is resized, and the height is there again when the book is opened again;
//  - the cards of Texts and Files: one headline, no part over another, the pencil always there;
//  - Files is one row that scrolls sideways, as Photos and Texts; the wheel over any part of the panel moves the tiles or nothing, never the canvas behind it;
//  - no tooltip and nothing VoiceOver reads names a place of the app's own on the disk;
//  - where a photo comes from, with the libraries connected, and with Lightroom gone and Photos denied;
//  - what is done with assets: the Inspector of one, a photo in its box, Copy into Book, and files that the book no longer uses.
// Both libraries are stand-ins (tests/lightroom-fake.ts, FakePhotosLibrary): neither Lightroom nor the Photos library is asked anything.
// Usage: npm run build && bash mac/build.sh && node mac/checks/asset-panel.mjs [--app path/to/ImageFlow.app] (opens a window; a locked screen is enough)
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { copyFile, mkdir, mkdtemp, readFile, readdir, realpath, rename, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { createInterface } from 'node:readline';
import { setTimeout as sleep } from 'node:timers/promises';
import { pathToFileURL } from 'node:url';
import { build } from 'esbuild';
import { copySample } from '../../desktop/sample-book.mjs';
import { launch } from './document-app.mjs';
import { windowOf } from './swift-document-edits.mjs';

const at = process.argv.indexOf('--app');
const bundle = resolve(at > 0 ? process.argv[at + 1] : '.build/mac/ImageFlow.app');
const work = await realpath(await mkdtemp(join(tmpdir(), 'imageflow-asset-panel-')));
const home = join(work, 'home'), copies = join(work, 'copies'), folder = join(copies, 'Panel.imageflow'), user = join(work, 'user'), library = join(work, 'photos.json');
for (const path of [home, copies, user, join(work, 'elsewhere')]) await mkdir(path);

// The book: texts whose first line is their name, in each of the ways to say it, and files of each kind.
await copySample(resolve('sample/starter'), folder);
const project = JSON.parse(await readFile(join(folder, 'project.json'), 'utf8'));
const body = 'We left early and drove along the lake for hours, stopping whenever the light changed. '.repeat(12).trim();
const long = 'The very long day on which we crossed two passes, lost the map and found the shepherds again';
for (const [id, name, text] of [
  ['heading', 'Kegety.md', `# Towards Kegety\n\n${body}`], ['plain', 'Karakol valley.md', `Karakol valley\n\n${body}`],
  ['long', 'Day 14.md', `# ${long}\n\n${body}`], ['twice', 'Twice.md', `---\ntitle: Written twice\n---\n\nWritten twice\n\n${body}`], ['empty', 'Empty.md', ''],
]) { project.texts[id] = 'texts/' + name; await writeFile(join(folder, 'texts', name), text); }
project.texts.gone = 'texts/Gone.md';
project.files ??= {};
const track = 'Day 14 from Bishkek over the Kegety pass to Issyk-Kul, recorded by the bicycle computer.gpx';
for (const [id, name, text] of [['notes', 'notes.txt', 'Some notes'], ['track', track, '<gpx/>']]) { project.files[id] = 'files/' + name; await writeFile(join(folder, 'files', name), text); }
await copyFile(resolve('sample/shared/photos/segla.jpg'), join(folder, 'files/map.jpg'));
Object.assign(project.files, { map: 'files/map.jpg', lost: 'files/lost.gpx' });
await writeFile(join(folder, 'project.json'), JSON.stringify(project, null, 2) + '\n');

const picked = [1, 2].map(n => ({ local: `LOCAL-ID-000${n}/L0/001`, cloud: `CLOUD-ID-000${n}:001:Ab`, filename: `ph${n}.HEIC` }));
const photos = status => writeFile(library, JSON.stringify({ status, assets: picked.map(one => ({ ...one, color: '#d01c8b', width: 2000, height: 1500, created: 1.7e12 })) }));
await build({ entryPoints: [resolve('tests/lightroom-fake.ts')], bundle: true, platform: 'node', format: 'esm', packages: 'external', outfile: join(resolve('.build/unit'), 'lightroom-fake.mjs'), logLevel: 'error' });
const { FakeLightroom, uuid } = await import(pathToFileURL(resolve('.build/unit/lightroom-fake.mjs')));
const lightroom = new FakeLightroom(join(user, 'lightroom-bridge.json'), '1.3.1');
for (let n = 0; n < 2; n++) lightroom.add(n, { color: n ? '#406080' : '#e0d0b0' });

async function until(what, read, seconds = 60) {
  let last;
  for (const end = Date.now() + seconds * 1000; ;) {
    const value = await read(found => { last = found; });
    if (value) return value;
    if (Date.now() > end) throw new Error('Not in time: ' + what + (last === undefined ? '' : ' ' + JSON.stringify(last)));
    await sleep(100);
  }
}

let child, log = '', next = 0;
const pending = new Map();
function start() {
  child = spawn(join(bundle, 'Contents/MacOS/ImageFlow'), ['--work', join(work, 'run'), '--user-data', join(work, 'data'), '--copies', copies, '--book', folder,
    '--use-mock-keychain', '--disable-background-networking', '-ApplePersistenceIgnoreState', 'YES'],
  { env: { ...process.env, HOME: home, CFFIXED_USER_HOME: home, IMAGEFLOW_TEST_CONTROL: '1', IMAGEFLOW_PREVIEW_CACHE: join(work, 'cache'), IMAGEFLOW_USER_DATA: user, IMAGEFLOW_FAKE_PHOTOS: library },
    stdio: ['pipe', 'ignore', 'pipe'] });
  createInterface({ input: child.stderr }).on('line', line => {
    if (!line.startsWith('TEST ')) { log += line + '\n'; return; }
    const reply = JSON.parse(line.slice(5));
    pending.get(reply.id)?.(reply);
    pending.delete(reply.id);
  });
}
const request = command => new Promise((done, fail) => {
  const id = ++next, timer = setTimeout(() => fail(new Error('No answer to ' + JSON.stringify(command))), 30000);
  pending.set(id, reply => { clearTimeout(timer); if (reply.error) fail(new Error(reply.error)); else done(reply); });
  child.stdin.write(JSON.stringify({ ...command, id }) + '\n');
});
const tell = command => request({ cmd: 'window', book: 'Panel', command });
const assets = (op, more) => tell({ cmd: 'assets', op, ...more });
const drag = async extent => { await tell({ cmd: 'panels', op: 'drag', panel: 'assets', extent }); return assets('state'); };
const canvas = () => tell({ cmd: 'zoom', op: 'state' });
const shown = () => until('the book', async () => {
  const document = (await request({ cmd: 'state' })).documents[0];
  if (document?.sheets.some(sheet => sheet.buttons.includes('Not Now'))) await request({ cmd: 'press', title: 'Not Now' });
  return document?.page && (await tell({ cmd: 'sidebar', op: 'state' })).ready;
});
const aligned = () => until('the live sheet lies on its place', async see => { const state = await tell({ cmd: 'sidebar', op: 'state' }); see(state); return state.ready && state.rendered && state.aligned; });

let failed = 0;
async function step(name, run) {
  try { await run(); console.log('ok   ' + name); } catch (error) { failed++; console.log('FAIL ' + name + '\n     ' + error.message.split('\n').slice(0, 6).join('\n     ')); }
}
const overlap = ([ax, ay, aw, ah], [bx, by, bw, bh]) => Math.min(ax + aw, bx + bw) - Math.max(ax, bx) > 0.5 && Math.min(ay + ah, by + bh) - Math.max(ay, by) > 0.5;
function apart(parts, what) {
  parts.forEach((one, index) => parts.slice(index + 1).forEach(other => assert.ok(!overlap(one.frame, other.frame), `${what}: ${one.name} ${one.frame} lies over ${other.name} ${other.frame}`)));
}
const smallest = 126, usual = 170;

try {
  await photos('authorized');
  start();
  await shown();
  await until('the bridge', () => readFile(join(user, 'lightroom-bridge.json')).then(() => true, () => false));
  await lightroom.connect();
  lightroom.selection = [uuid(0), uuid(1)];
  await tell({ cmd: 'import', op: 'lightroom' });
  await until('the question', async () => (await tell({ cmd: 'import', op: 'sheet' })).texts.some(text => text.includes('Import 2')));
  await tell({ cmd: 'import', op: 'sheet', press: 'Import' });
  await tell({ cmd: 'import', op: 'picked', ids: picked.map(one => one.local) });
  await until('the pictures of both libraries', async () => { const now = await assets('state'); return now.photos === 13 && Object.values(now.thumbnails).every(Boolean); });

  await step('libraries connected: the Filter popover names both, and no tile complains', async () => {
    const open = await assets('popover', { do: 'open' });
    for (const name of ['In Book', 'Lightroom Classic', 'Apple Photos']) assert.ok(open.menu.includes(name), name + ' in ' + open.menu.join(' | '));
    await assets('popover', { do: 'close' });
    const from = Object.values(open.providers);
    assert.equal(from.filter(one => one === 'lightroom').length, 2);
    assert.equal(from.filter(one => one === 'photos').length, 2);
    assert.ok(Object.values(open.badges).flat().includes('source'), 'a badge says where a photo is from');
    for (const [id, one] of Object.entries(open.providers)) if (one === 'lightroom' || one === 'photos') assert.ok([null, 'available'].includes(open.sourceStates[id]), id + ' is ' + open.sourceStates[id]);
  });

  for (const [width, wide] of [[1440, true], [880, false]]) {
    await step(`the header in a window of ${width} points`, async () => {
      await tell({ cmd: 'surface', window: [width, 900] });
      for (const tab of ['photo', 'text', 'file']) {
        for (const chips of [false, true]) {
          await assets('tab', { tab });
          const { bar, tiles, chips: names } = await assets('filter', { placement: chips ? 'unused' : 'all' });
          assert.ok(bar.controls, 'the header tells its controls');
          const what = `${tab}${chips ? ' with a filter' : ''}`, controls = bar.controls, listed = controls.map(one => one.name);
          const expected = ['Tabs', 'Search', 'Filter', ...(tab === 'file' ? [] : ['View']), ...(tab === 'text' ? ['New Text'] : []), 'Import'];
          assert.deepEqual(listed.filter(name => name !== 'Chip'), expected, what);
          if (chips) assert.ok(names.length, what + ': the filter is set');
          for (const { name, title, toolTip, isCut, frame: [x, , w] } of controls) {
            assert.ok(!isCut && !/…$/.test(title.replace('Import…', '')), `${what}: ${name} is cut: ${title}`);
            assert.ok(x >= 0 && x + w <= bar.width, `${what}: ${name} ends at ${x + w}`);
            assert.ok(title || toolTip, `${what}: ${name} has neither title nor tooltip`);
            if (wide) assert.ok(title, `${what}: there is room for the title of ${name}`);
          }
          apart(controls, what);
          assert.ok(tiles);
        }
        await assets('filter', { placement: 'all' });
      }
    });
  }
  await tell({ cmd: 'surface', window: [1440, 900] });
  await assets('tab', { tab: 'photo' });

  await step('the edge is dragged: the tiles follow, and the canvas keeps its zoom and place', async () => {
    const start = await drag(usual);
    assert.ok(Math.abs(start.stripHeight - usual) < 1, 'the usual height: ' + start.stripHeight);
    // The second place is one that a drag pushes the edited sheet out of.
    for (const [zoom, down] of [[1.5, 200], [1.5, 400], [1, 0]]) {
      await tell({ cmd: 'surface', zoom, scroll: [0, down] });
      await aligned();
      const middle = async () => { const { magnification, visible: [x, y, w, h] } = await canvas(); return [magnification, x + w / 2, y + h / 2]; };
      const before = await middle(), selected = (await tell({ cmd: 'sidebar', op: 'state' })).selection;
      for (const extent of [220, 300, 380, 300, 180, smallest, 160, usual]) {
        const state = await drag(extent), now = await middle();
        assert.ok(Math.abs(state.stripHeight - extent) < 1, `dragged to ${extent}: ${state.stripHeight}`);
        assert.ok(Math.abs(state.tiles[0].height - start.tiles[0].height - (extent - usual)) < 1.5, `the tiles are ${state.tiles[0].height} at ${extent}`);
        assert.ok(state.tiles.every(tile => Math.abs(tile.y - state.tiles[0].y) < 1), 'one row at ' + extent);
        assert.ok(Math.abs(state.height + state.stripHeight - start.height - start.stripHeight) < 1.5, 'the canvas has the rest at ' + extent);
        assert.ok(Math.abs(now[0] - before[0]) < 1e-6, `the zoom ${before[0]} became ${now[0]} at ${extent}`);
        // A preview that is drawn may correct its sheet's proportions, and the next resize takes that up: 1.9 points here, once.
        assert.ok(Math.abs(now[1] - before[1]) < 2.5 && Math.abs(now[2] - before[2]) < 2.5, `the canvas moved from ${before} to ${now} at ${extent}`);
        await aligned();
      }
      await sleep(300);
      assert.equal((await tell({ cmd: 'sidebar', op: 'state' })).selection, selected, 'a drag selects no other sheet');
    }
  });
  await step('there is an end to it, and no control for the size of the tiles', async () => {
    const tall = await drag(2000);
    assert.ok(tall.stripHeight > 300 && tall.stripHeight <= tall.height + 2, `at most half: ${tall.stripHeight} of ${tall.height + tall.stripHeight}`);
    const low = await drag(smallest - 8);
    assert.ok(Math.abs(low.stripHeight - smallest) < 1, 'at least ' + smallest + ': ' + low.stripHeight);
    const items = (await assets('menu', { menu: 'view' })).menu;
    assert.ok(!items.some(title => /Thumbnails/.test(title)), items.join(' | '));
  });

  for (const height of [smallest, usual, 400]) {
    await step(`the cards at a height of ${height}`, async () => {
      await drag(height);
      const names = { heading: 'Towards Kegety', plain: 'Karakol valley.md', long, twice: 'Written twice', empty: 'Empty.md' }, seen = new Set();
      for (const tab of ['text', 'file']) {
        await assets('tab', { tab });
        const ids = (await assets('state')).displayedIDs;
        for (const id of ids) {
          const { cards, tiles } = await assets('select', { ids: [id] });
          assert.ok(cards, 'the strip tells its cards');
          for (const [card, parts] of Object.entries(cards)) {
            seen.add(card);
            const part = name => parts.find(one => one.name === name), size = tiles[0];
            apart(parts, card);
            for (const { name, frame: [x, y, w, h] } of parts) assert.ok(x >= 0 && y >= 0 && x + w <= size.width + 0.5 && y + h <= size.height + 0.5, `${card}: ${name} is not inside`);
            assert.ok(part('title')?.text && part('line')?.text, card + ' has a headline and a last line');
            if (tab === 'file') continue;
            assert.ok(part('edit'), card + ' has the pencil');
            if (names[card]) assert.equal(part('title').text, names[card]);
            const excerpt = part('excerpt')?.text ?? '';
            if (excerpt) assert.ok(!excerpt.startsWith(part('title').text), `${card} says its headline twice: ${excerpt.slice(0, 60)}`);
            if (['heading', 'plain', 'long', 'twice'].includes(card)) assert.ok(excerpt.startsWith('We left early'), card + ' goes on after the headline: ' + excerpt.slice(0, 60));
            if (card === 'gone') assert.match(parts.map(one => one.text).join(' '), /Missing/);
          }
          if (tab === 'file' && cards.lost) assert.match(cards.lost.find(one => one.name === 'line').text, /Missing/);
        }
        for (const id of ids) assert.ok(seen.has(id), id + ' was seen');
      }
      await assets('tab', { tab: 'photo' });
    });
  }

  await step('files are one row, and the wheel over the panel never reaches the canvas behind it', async () => {
    // The live sheet is larger than the canvas, so that it goes on behind the panel.
    await tell({ cmd: 'surface', zoom: 1.5, scroll: [0, 200] });
    await aligned();
    // Headings of groups would take from the height of the tiles.
    await assets('view', { grouping: 'none' });
    const turns = async () => (await tell({ cmd: 'wheel', op: 'places' })).turns;
    for (const [tab, extent] of [['file', smallest], ['file', 400], ['photo', usual]]) {
      await assets('tab', { tab });
      const { tiles, stripHeight } = await drag(extent);
      assert.ok(tiles.length > 1 && tiles.every(tile => Math.abs(tile.y - tiles[0].y) < 1 && tile.height > stripHeight - 60), `${tab}: one row of whole height at ${extent}`);
    }
    const { panel, canvas: around } = await tell({ cmd: 'wheel', op: 'places' }), [left, bottom, width, height] = panel, x = left + width / 2, before = await turns();
    for (const [where, y] of [['the header', bottom + height - 6], ['the gap below it', bottom + height - 36], ['the tiles', bottom + 60], ['the edge below them', bottom + 3]]) {
      const from = (await assets('state')).scrolledBy;
      await tell({ cmd: 'wheel', x, y, dx: -60 });
      await until(where + ' scrolls the tiles sideways', async see => { const now = (await assets('state')).scrolledBy; see([from, now]); return now > from + 20; }, 3);
      const there = (await assets('state')).scrolledBy;
      await tell({ cmd: 'wheel', x, y, dy: -60 });
      await sleep(200);
      assert.equal((await assets('state')).scrolledBy, there, where + ': up and down does nothing');
      assert.equal(await turns(), before, where + ': the canvas got it');
      await tell({ cmd: 'wheel', x, y, dx: 1000 });
      // The turns of one frame are added up: the next one would be lost in this.
      await until('the beginning of the tiles', async () => (await assets('state')).scrolledBy === 0, 3);
    }
    await tell({ cmd: 'wheel', x: around[0] + around[2] / 2, y: around[1] + around[3] / 2, dy: -60 });
    assert.equal(await turns(), before + 1, 'over the canvas it is the canvas’s');
  });

  await step('no tooltip or description names a place of the app on the disk', async () => {
    for (const tab of ['photo', 'text', 'file']) {
      await assets('tab', { tab });
      const { descriptions } = await tell({ cmd: 'descriptions' });
      assert.ok(descriptions.length > 20, 'the window tells its descriptions');
      // A file that is missing is said with the place the user gave it, in the book.
      const internal = descriptions.filter(text => /\/var\/|\/Users\/|Caches?\b|\.png\b|^file:/.test(text) && !/missing/i.test(text));
      assert.deepEqual(internal, [], tab);
    }
    await assets('tab', { tab: 'photo' });
  });

  await step('the height is there again when the book is opened again', async () => {
    await drag(260);
    await tell({ cmd: 'close' }).catch(() => {});
    await until('closed', async () => !(await request({ cmd: 'state' })).documents.length);
    await request({ cmd: 'open', paths: [folder] });
    await shown();
    const again = await until('the strip', async () => { const state = await assets('state'); return state.tiles.length && state; });
    assert.ok(Math.abs(again.stripHeight - 260) < 1, 'the height is ' + again.stripHeight);
    await drag(usual);
  });

  // Lightroom is closed, and the access to Photos is taken away: the app is started again.
  await photos('denied');
  await lightroom.quit?.(true);
  const ended = new Promise(done => child.once('exit', done));
  await tell({ cmd: 'close' });
  await until('closed', async () => !(await request({ cmd: 'state' })).documents.length);
  child.kill('SIGKILL');
  await ended;
  start();
  await shown();
  await step('Lightroom gone and Photos denied: the tiles say so, and the filter still names both', async () => {
    const state = await until('what the libraries are', async see => {
      const now = await assets('state'), of = provider => Object.keys(now.providers).filter(id => now.providers[id] === provider).map(id => now.sourceStates[id]);
      see([of('lightroom'), of('photos')]);
      return of('lightroom').length === 2 && of('lightroom').every(one => one === 'offline') && of('photos').length === 2 && of('photos').every(one => one === 'denied') && now;
    });
    const labels = Object.values(state.badges).flat().join(' ');
    assert.match(labels, /Offline|No access/, labels);
    assert.ok(Object.values(state.badges).flat().includes('source'));
    const open = await assets('popover', { do: 'open' });
    for (const name of ['Lightroom Classic', 'Apple Photos']) assert.ok(open.menu.includes(name), name + ' in ' + open.menu.join(' | '));
    await assets('popover', { do: 'close' });
  });
} catch (error) {
  failed++;
  console.log('FAIL ' + error.stack + '\n' + log.slice(-1500));
} finally {
  child?.kill('SIGKILL');
  await lightroom.quit?.(true).catch(() => {});
  await rm(work, { recursive: true, force: true, maxRetries: 5 });
}

// What a book does with its assets, on another copy with originals outside it.
{
  let outside, trash;
  const env = {}, app = await launch({ env, prepare: async ({ work: place, book }) => {
    [outside, trash] = [join(place, 'outside'), join(place, 'trash')];
    for (const path of [outside, trash]) await mkdir(path);
    env.IMAGEFLOW_TEST_TRASH = trash;
    await copyFile(resolve('sample/shared/photos/segla.jpg'), join(outside, 'pier.jpg'));
    await writeFile(join(outside, 'Note.md'), 'We left ==early==.\n');
    // What an import that was undone long ago has left.
    await writeFile(join(book, 'photos/ph-0123abcd-012-Old.jpg'), 'a photo of long ago');
  } });
  const { ask, inWindow, until: soon, book } = app;
  const manifest = async name => JSON.parse(await readFile(join(book, name), 'utf8')), photosNow = () => manifest('photos.json');
  const manage = more => ask({ cmd: 'manage', ...more }), editing = () => ask({ cmd: 'editing' });
  const saved = () => soon('the book is saved', async () => !(await ask({ cmd: 'state' })).documents[0].unsaved && (await editing()).isCurrent);
  const inspector = (op, more) => inWindow({ cmd: 'inspector', op, ...more }), bar = (op, more) => inWindow({ cmd: 'editBar', op, ...more });
  const shows = key => soon('the Inspector of ' + key, async () => { const { asset } = await inspector('state'); return asset.visible && asset.id === key; });
  try {
    await app.opened();
    await inWindow({ cmd: 'import', op: 'files', paths: ['pier.jpg', 'Note.md'].map(name => join(outside, name)), mode: 'link' });
    await saved();
    const list = await photosNow(), pier = Object.keys(list).find(one => list[one].path?.endsWith('/pier.jpg'));

    await step('the Inspector of a selected photo: what was typed is entered for that photo, although another is selected', async () => {
      await inWindow({ cmd: 'assets', op: 'tab', tab: 'photo' });
      await soon('the photo in the strip', async () => (await inWindow({ cmd: 'assets', op: 'select', ids: [pier] })).selectedIDs?.includes(pier));
      await shows('photo:' + pier);
      await inspector('assetField', { key: 'title', text: 'The pier' });
      await inWindow({ cmd: 'assets', op: 'select', ids: ['shore'] });
      await soon('the title in the book', async () => (await photosNow())[pier].title === 'The pier');
    });

    await step('the bar of a photo in its box sets the crop as numbers, the picker replaces the photo, and the menu shows it in Assets', async () => {
      const box = async () => (await manifest('project.json')).spreads[2].boxes.hero;
      await inWindow({ cmd: 'sidebar', op: 'select', sheet: 3 });
      await soon('the sheet', async () => { const place = await inWindow({ cmd: 'place' }); return place.isLive && place.sheet === 3; });
      await soon('the bar', async () => { await inspector('selectContent', { id: 'hero' }); await sleep(300); const now = await bar('state'); return now.kind === 'crop' && now.center; });
      await bar('crop', { key: 'zoom', value: 2 });
      await soon('the zoom', async () => (await bar('state')).zoom === 2);
      await bar('crop', { key: 'centerX', value: 0.4 });
      await soon('the crop', async () => { const { zoom, centerX } = (await box()).crops?.opener ?? {}; return zoom === 2 && Math.abs(centerX - 0.4) < 0.001; });
      await inspector('replacePhoto', { photo: 'aurora' });
      await soon('the other photo', async () => (await box()).photo === 'aurora');
      await bar('done');
      await soon('no editor', async () => (await bar('state')).kind === 'none');
      await saved();
      const page = windowOf(inWindow, soon);
      await page.chooses(() => page.rightClick(0.5, 0.4), 'Show in Assets');
      await shows('photo:aurora');
    });

    await step('Place on Current Spread puts a photo into an empty box of the selected page, says so, and Undo takes it back', async () => {
      // "details": a photo on the left, which has it, and a grid on the right with two of its boxes filled.
      const pages = async () => (await manifest('project.json')).spreads[8].pages, held = boxes => Object.values(boxes).map(box => box.photo);
      const place = () => inWindow({ cmd: 'assets', op: 'menu', choose: 'Place on Current Spread' });
      const words = text => soon(text, async () => (await inWindow({ cmd: 'assets', op: 'state' })).status === text);
      await inWindow({ cmd: 'sidebar', op: 'select', sheet: 9 });
      await soon('the sheet', async () => { const now = await inWindow({ cmd: 'place' }); return now.isLive && now.sheet === 9; });
      await inWindow({ cmd: 'assets', op: 'tab', tab: 'photo' });
      await soon('the photo in the strip', async () => (await inWindow({ cmd: 'assets', op: 'select', ids: [pier] })).selectedIDs?.includes(pier));
      const before = await pages();
      await inWindow({ cmd: 'place', side: 'left' });
      assert.equal((await place()).error, undefined);
      await words('There are no empty matching boxes in the spread.');
      assert.deepEqual(await pages(), before);

      await inWindow({ cmd: 'place', side: 'right' });
      await soon('the page', async () => (await inWindow({ cmd: 'place' })).side === 'right');
      assert.equal((await place()).error, undefined);
      await soon('the photo in a box of the page', async () => held((await pages()).right.boxes).includes(pier));
      await words('Placed 1 of 1 assets.');
      assert.deepEqual((await pages()).left, before.left);
      assert.equal((await editing()).undo, 'Placed 1 of 1 assets');
      await saved();
      await inWindow({ cmd: 'sidebar', op: 'undo' });
      await soon('the box is empty again', async () => !held((await pages()).right.boxes).includes(pier));
      await saved();
    });

    await step('Copy into Book leaves the originals alone and is no step of Undo', async () => {
      const { undo } = await editing(), original = await readFile(join(outside, 'pier.jpg')), { texts } = await manifest('project.json');
      const note = Object.keys(texts).find(key => texts[key].path?.endsWith('/Note.md')), editor = action => ask({ cmd: 'text', text: note, ...action });
      await editor({ do: 'open' });
      await soon('the question about the original', async () => (await ask({ cmd: 'state' })).documents[0].sheets.length);
      await ask({ cmd: 'press', title: 'Edit Original' });
      await soon('the editor', async () => (await editor()).open);
      await manage({ open: true });
      await soon('the assets', async () => (await manage()).sources?.['photo:' + pier] === 'linked');
      // An original that is away is said before anything is asked, with the others to go on with.
      await rename(join(outside, 'pier.jpg'), join(outside, 'away.jpg'));
      await soon('the photo is missing', async () => /missing/i.test((await manage()).states['photo:' + pier]));
      await manage({ press: 'Copy All 2 into Book…' });
      const away = await soon('what cannot be read', async () => (await manage()).sheet);
      assert.ok(away[0].startsWith('1 of 2 originals') && away.includes('pier.jpg') && away.some(line => line.endsWith('/outside')), away.join('|'));
      if (process.env.IMAGEFLOW_PICTURES) await manage({ path: join(process.env.IMAGEFLOW_PICTURES, 'unreachable.png') });
      assert.match((await ask({ cmd: 'press', title: 'Copy List' })).list, /outside\n\tpier\.jpg$/);
      await ask({ cmd: 'press', title: 'Copy the Other One…' });
      await soon('the question about the text alone', async () => (await manage()).sheet?.some(line => line.includes('“Note.md” into the book?')));
      await ask({ cmd: 'press', title: 'Cancel' });
      await soon('no question', async () => !(await manage()).sheet);
      await rename(join(outside, 'away.jpg'), join(outside, 'pier.jpg'));
      await soon('the photo is back', async () => !/missing/i.test((await manage()).states['photo:' + pier]));
      await manage({ press: 'Copy All 2 into Book…' });
      await soon('the question', async () => (await manage()).sheet);
      // What is typed last is in the copy and in the original, and the editor goes on with the copy.
      await editor({ do: 'type', words: 'Typed late.' });
      await ask({ cmd: 'press', title: 'Copy into Book' });
      await soon('all are copies', async () => Object.values((await manage()).sources).every(source => source === 'package'));
      await saved();
      const { path, title } = (await photosNow())[pier];
      assert.equal(title, 'The pier');
      assert.deepEqual([await readFile(join(book, path)), await readFile(join(outside, 'pier.jpg'))], [original, original]);
      assert.equal((await editing()).undo, undo);
      const own = (await manifest('project.json')).texts[note], words = 'We left ==early==.\nTyped late.';
      assert.deepEqual([await readFile(join(book, own.path ?? own), 'utf8'), await readFile(join(outside, 'Note.md'), 'utf8')], [words, words]);
      await soon('the editor on the copy', async () => { const now = await editor(); return now.original === null && now.contents === words && now.status === 'Saved'; });
      await editor({ do: 'type', words: ' And more.' });
      await soon('the copy', async () => (await readFile(join(book, own.path ?? own), 'utf8')) === words + ' And more.');
      assert.equal(await readFile(join(outside, 'Note.md'), 'utf8'), words);
      await editor({ do: 'close' });
    });

    await step('a file that nothing uses goes to the Trash, and one that Undo needs is not offered', async () => {
      const { path } = (await photosNow())[pier];
      await manage({ select: ['photo:' + pier], press: 'Remove from Book' });
      await soon('the photo is gone', async () => !(await photosNow())[pier]);
      await saved();
      assert.deepEqual((await soon('the list', async () => { const now = await manage(); return now.unused?.length && now; })).unused, ['photos/ph-0123abcd-012-Old.jpg']);
      // Nothing is chosen for the user.
      await manage({ trash: true });
      await sleep(300);
      assert.deepEqual(await readdir(trash), []);
      await manage({ choose: ['photos/ph-0123abcd-012-Old.jpg'], trash: true });
      await soon('it is in the Trash', async () => (await readdir(trash)).length);
      await inWindow({ cmd: 'sidebar', op: 'undo' });
      await saved();
      assert.equal((await photosNow())[pier].path, path);
      await readFile(join(book, path));
    });
  } catch (error) {
    failed++;
    console.log('FAIL ' + error.stack + '\n' + app.log.slice(-1500));
  } finally { await app.stop(); }
}
console.log(failed ? `${failed} failed` : 'Asset panel passed.');
process.exit(failed ? 1 : 0);
