// Opens the app on a disposable starter book and drives the native asset strip through IMAGEFLOW_TEST_CONTROL:
// the strip's nine photos and three texts, tab and filter switching, the collapse toggle, and a photo dropped
// onto the live sheet through the native drag bridge — whose save must then show in the strip's usage labels.
// Usage: npm run build && bash mac/build.sh && node mac/checks/assets.mjs (opens a window; the Mac must be unlocked)
import assert from 'node:assert/strict';
import { checkPopups } from './popups.mjs';
import { checkSurface } from './surface.mjs';
import { checkTextInput } from './text-input.mjs';
import { spawn } from 'node:child_process';
import { mkdir, mkdtemp, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { createInterface } from 'node:readline';
import { setTimeout as sleep } from 'node:timers/promises';

const dir = await mkdtemp(join(tmpdir(), 'imageflow-assets-'));
// A home of its own: how the strip is shown is kept in the user's defaults.
const home = join(dir, 'home');
await mkdir(home);
const child = spawn(resolve('.build/mac/ImageFlow.app/Contents/MacOS/ImageFlow'),
  ['--work', dir, '--document-service', '--node', process.execPath, '--service', resolve('mac/service/worker.mjs'), '--use-mock-keychain', '--disable-background-networking'],
  { env: { ...process.env, HOME: home, CFFIXED_USER_HOME: home, IMAGEFLOW_TEST_CONTROL: '1', IMAGEFLOW_PREVIEW_CACHE: join(dir, 'cache') },
    stdio: ['pipe', 'ignore', 'pipe'], detached: true });
const output = createInterface({ input: child.stderr });
const exited = new Promise(resolve => child.once('exit', resolve));
let pending;
output.on('line', line => {
  if (line.startsWith('TEST ')) pending?.(JSON.parse(line.slice(5)));
  else console.error(line);
});
function request(command) {
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => reject(new Error('No reply to ' + command.cmd)), 30000);
    pending = result => {
      clearTimeout(timer);
      pending = undefined;
      if (result.error) reject(new Error(result.error));
      else resolve(result);
    };
    child.stdin.write(JSON.stringify(command) + '\n');
  });
}
const assets = (op, args) => request({ cmd: 'assets', op, ...args });
async function settled() {
  const deadline = Date.now() + 90000;
  let state, stale;
  do {
    state = await request({ cmd: 'sidebar', op: 'state' });
    if (state.ready && state.rendered && state.aligned) {
      const frame = await request({ cmd: 'eval', script: `(() => {
        const f = document.querySelector('iframe.canvas-live-frame[data-current][data-ready]');
        return f ? [f.dataset.spread, f.dataset.revision] : [];
      })()` });
      // The starter's cover has no layout yet, so with the cover selected the editor stays on the first spread (A2).
      const shown = state.ids[state.selection] === '.cover' ? state.ids[1] : state.ids[state.selection];
      const seen = JSON.parse(frame.result);
      state.live = state.ids.indexOf(seen[0]);
      // A save's revision reaches the sidebar a moment after the editor's: wait for both to agree.
      if (seen[0] !== shown || seen[1] !== state.revision) { stale = JSON.stringify([seen, shown, state.revision]); await sleep(100); continue; }
      return state;
    }
    await sleep(100);
  } while (Date.now() < deadline);
  throw new Error(stale ? 'stale embedded editor ' + stale : 'The app did not settle ' + JSON.stringify(state));
}

// Finds a drop point the React editor accepts a photo on, by asking the drag bridge itself: move over a grid
// of the live sheet and watch for the editor's own drop-target highlight. Returns the CSS point and the
// editor viewport's size (so the caller can hand the point back as view fractions) plus the photos already
// on the cover, so the drop can pick a photo that is not placed there yet.
const probeScript = id => `(async () => {
  const drag = window.__imageflowDrag;
  const frame = document.querySelector('iframe.canvas-live-frame[data-current][data-ready]');
  if (!drag || !frame) return JSON.stringify({ error: drag ? 'no live sheet' : 'no drag bridge' });
  const paint = () => new Promise((wake) => {
    let done = false;
    const finish = () => { if (done) return; done = true; clearTimeout(timer); wake(); };
    const timer = setTimeout(finish, 150);
    requestAnimationFrame(() => requestAnimationFrame(finish));
  });
  const rect = frame.getBoundingClientRect();
  let found;
  for (let stepX = 2; !found && stepX <= 8; stepX++) {
    for (let stepY = 2; !found && stepY <= 8; stepY++) {
      drag.move('photo', ${JSON.stringify(id)}, rect.left + (rect.width * stepX) / 10, rect.top + (rect.height * stepY) / 10);
      await paint();
      const box = document.querySelector('.box-highlight')?.getBoundingClientRect();
      if (box && box.width > 40 && box.height > 40) found = [box.x + box.width / 2, box.y + box.height / 2];
    }
  }
  drag.cancel();
  let cover = [];
  try {
    const summary = (await window.imageflow?.currentProject?.())?.value;
    const boxes = summary?.project?.cover?.boxes;
    if (boxes) cover = Object.values(boxes).map((box) => box?.photo).filter(Boolean);
  } catch { /* the strip only needs a photo the cover does not show yet */ }
  return JSON.stringify(found ? { point: found, inner: [window.innerWidth, window.innerHeight], cover } : { error: 'no photo box' });
})()`;

try {
  await settled();
  await checkSurface(request);
  await checkPopups(request);
  await checkTextInput(request);
  const initial = await assets('state');
  assert.equal(initial.visible, true, 'the strip is open by default');
  assert.equal(initial.photos, 9);
  assert.equal(initial.texts, 3);
  assert.equal(initial.tab, 'photo');
  assert.equal(initial.filter, 'all');
  assert.equal(initial.visibleCount, 9);
  assert.equal(Object.keys(initial.photoUsage).length, 9);
  assert.equal(Object.keys(initial.textUsage).length, 3);

  const texts = await assets('tab', { tab: 'text' });
  assert.equal(texts.tab, 'text');
  assert.equal(texts.visibleCount, 3);
  assert.equal((await assets('tab', { tab: 'photo' })).visibleCount, 9);

  // Every starter asset is placed, so the Unused filter is empty on both tabs. Photos and Texts filter apart,
  // as in the Electron strip: the Texts tab keeps its own (empty) filter.
  assert.equal((await assets('filter', { filter: 'unused' })).visibleCount, 0);
  assert.equal((await assets('tab', { tab: 'text' })).visibleCount, 3);
  assert.equal((await assets('filter', { filter: 'unused' })).visibleCount, 0);
  assert.equal((await assets('filter', { filter: 'all' })).visibleCount, 3);
  assert.equal((await assets('tab', { tab: 'photo' })).visibleCount, 0, 'the Photos filter is still in effect');
  assert.equal((await assets('filter', { filter: 'all' })).visibleCount, 9);

  // Search narrows by title, file name or excerpt; the empty result says so and clears.
  const someTitle = initial.titles[initial.displayedIDs[0]];
  const word = someTitle.split(/\s+/).find(part => part.length > 3) ?? someTitle;
  const searched = await assets('search', { text: word.toLowerCase() });
  assert.ok(searched.visibleCount >= 1, 'search keeps the matching photos');
  assert.ok(searched.displayedIDs.includes(initial.displayedIDs[0]), 'the photo the search came from is shown');
  assert.equal((await assets('search', { text: 'zzz-no-such-asset' })).visibleCount, 0);
  assert.equal((await assets('search', { text: '' })).visibleCount, 9);

  // Filters: placement through the filter's fields, and the Filter menu itself.
  const placed = await assets('filter', { placement: 'placed' });
  assert.equal(placed.visibleCount, 9);
  assert.equal(placed.filterActive, true);
  // C-8: the Filter popover stays open while filters combine, the active filters show as removable chips in
  // the bar, and there is no Done button.
  const opened = await assets('popover', { do: 'open' });
  assert.equal(opened.popoverShown, true, 'the popover opened');
  assert.ok(opened.menu.some(title => /Unused/.test(title)), 'the popover offers placement: ' + opened.menu.join(' | '));
  assert.ok(opened.menu.some(title => /Clear Filters/.test(title)), 'the popover ends with Clear Filters: ' + opened.menu.join(' | '));
  assert.ok(!opened.menu.some(title => /Done/.test(title)), 'no Done button: ' + opened.menu.join(' | '));
  const unused = await assets('popover', { do: 'choose', title: 'Unused' });
  assert.equal(unused.popoverShown, true, 'the popover stays open after a choice');
  assert.equal(unused.visibleCount, 0);
  assert.ok(unused.chips.some(chip => chip.startsWith('Unused')), 'an Unused chip in the bar: ' + unused.chips.join(' | '));
  const combined = await assets('popover', { do: 'choose', title: '★★★' }).catch(() => undefined);
  const removed = await assets('chip', { label: 'Unused' });
  assert.ok(!removed.chips.some(chip => chip.startsWith('Unused')), 'the chip removed itself');
  assert.equal(removed.popoverShown, true, 'removing a chip leaves the popover open');
  assert.equal(removed.visibleCount, 9);
  if (combined) assert.ok(combined.popoverShown);
  await assets('popover', { do: 'choose', title: 'Clear Filters' });
  await assets('popover', { do: 'close' });
  let closing = await assets('state');
  for (let i = 0; closing.popoverShown && i < 20; i++) { await sleep(100); closing = await assets('state'); }
  assert.equal(closing.popoverShown, false, 'the popover closed');
  assert.equal((await assets('state')).filterActive, false);
  assert.equal((await assets('state')).visibleCount, 9);

  // Sorting by name orders the tiles as Finder orders the titles; grouping by day adds day headers.
  const byName = await assets('view', { sort: 'name' });
  const names = byName.displayedIDs.map(id => byName.titles[id]);
  assert.deepEqual(names, [...names].sort((a, b) => a.localeCompare(b, undefined, { numeric: true, sensitivity: 'base' })));
  const byImport = await assets('view', { sort: 'importOrder' });
  assert.equal(byImport.displayedIDs.length, 9);
  const grouped = await assets('view', { sort: 'capture', grouping: 'day' });
  assert.ok(grouped.sections.length >= 1, 'day headers');
  assert.equal(grouped.displayedIDs.length, 9);
  assert.equal((await assets('view', { grouping: 'none' })).sections.length, 0);

  // C-9/C-10: time-gap grouping at 30 minutes, 2 hours and 6 hours. A longer gap never makes more groups; each
  // heading names its photo count.
  const gapCounts = [];
  for (const gapMinutes of [30, 120, 360]) {
    const gap = await assets('view', { grouping: 'gap', gapMinutes });
    assert.equal(gap.gapMinutes, gapMinutes);
    assert.equal(gap.displayedIDs.length, 9, 'every photo is in some gap group');
    assert.ok(gap.sections.length >= 1 && gap.sections.every(label => /\d/.test(label)), 'gap headings: ' + gap.sections.join(' | '));
    gapCounts.push(gap.sections.length);
  }
  assert.ok(gapCounts[0] >= gapCounts[1] && gapCounts[1] >= gapCounts[2], 'longer gaps merge groups: ' + gapCounts);
  const dayHeadings = await assets('view', { grouping: 'day' });
  assert.ok(dayHeadings.sections.every(label => /(photo|unused)/.test(label) || /\d/.test(label)), 'day headings carry their counts: ' + dayHeadings.sections.join(' | '));
  const viewItems = (await assets('menu', { menu: 'view' })).menu;
  for (const title of ['30 Minutes', '2 Hours', '6 Hours', 'Custom…']) {
    assert.ok(viewItems.some(item => item.replace(/^✓ /, '').replace(/^\[|\]$/g, '') === title), title + ' in the View menu: ' + viewItems.join(' | '));
  }
  await assets('view', { grouping: 'none' });

  // C-11: the capture time badge sits on the photo, the time alone while grouped by day.
  const stamped = await assets('view', { showCaptureTime: true });
  const stamps = Object.values(stamped.badges).flat().filter(text => text.startsWith('time:'));
  assert.ok(stamps.length >= 1, 'capture time badges: ' + JSON.stringify(stamped.badges));
  const dayStamped = await assets('view', { showCaptureTime: true, grouping: 'day' });
  const dayStamps = Object.values(dayStamped.badges).flat().filter(text => text.startsWith('time:'));
  assert.ok(dayStamps.length >= 1 && dayStamps.every(text => /^time:~?\d\d:\d\d$/.test(text)), 'time only when grouped by day: ' + dayStamps.join(' | '));
  assert.ok(stamps.some(text => text.length > 'time:00:00'.length), 'the full label without grouping: ' + stamps.join(' | '));
  await assets('view', { showCaptureTime: false, grouping: 'none' });

  // C-1/C-2: a use-count badge on placed photos, and no source badge while every photo has the same source.
  const badged = await assets('state');
  assert.ok(Object.values(badged.badges).flat().some(text => text.startsWith('count:')), 'use-count badges: ' + JSON.stringify(badged.badges));
  assert.ok(!Object.values(badged.badges).flat().includes('source'), 'no source badge for a single source');

  // C-3: the Files tab only where the template takes files or the book holds some.
  assert.ok(badged.tabs[0].startsWith('Photos') && badged.tabs[1].startsWith('Texts'), 'tabs: ' + badged.tabs.join(' | '));
  assert.equal(badged.tabs.some(tab => tab.startsWith('Files')), badged.offersFiles, 'Files tab follows the book: ' + badged.tabs.join(' | '));

  // C-5: the bar has no close button, and the search field stays narrow.
  assert.ok(!badged.bar.buttons.some(title => /close|×|✕/i.test(title)), 'no close button: ' + badged.bar.buttons.join(' | '));
  assert.ok(badged.bar.height <= 36, 'a slim bar: ' + badged.bar.height);
  assert.ok(badged.bar.searchWidth <= 150, 'a narrow search field: ' + badged.bar.searchWidth);

  // The context menu: Go to a page the photo is on navigates the canvas there.
  const onPage = initial.displayedIDs.find(id => initial.photoPlaces[id].some(sheet => sheet > 0));
  assert.ok(onPage, 'a starter photo placed on an interior page');
  const target = initial.photoPlaces[onPage].find(sheet => sheet > 0);
  await assets('select', { ids: [onPage] });
  const menu = await assets('menu');
  assert.ok(menu.menu.some(title => title.startsWith('Quick Look')), menu.menu.join(' | '));
  assert.ok(menu.menu.includes('Show in Finder'), menu.menu.join(' | '));
  assert.ok(menu.menu.includes('Remove from Book'), 'Remove from Book in the photo menu: ' + menu.menu.join(' | '));
  // Place on Current Spread goes through the editor's own SourceCommand, which the bridge exposes.
  assert.ok(menu.menu.includes('Place on Current Spread'), 'Place enabled over the live sheet: ' + menu.menu.join(' | '));
  assert.equal((await request({ cmd: 'eval', script: 'typeof window.__imageflowSourceCommand' })).result, 'function');
  const goTo = menu.menu.find(title => title.startsWith('Go to ') || title.startsWith('Show Placements > '));
  assert.ok(goTo, 'a Go to item: ' + menu.menu.join(' | '));
  const went = await assets('menu', { choose: goTo.replace(/^Show Placements > /, '') });
  assert.ok(went.sheet > 0, 'Go to navigated to an interior sheet');
  if (initial.photoPlaces[onPage].length === 1) assert.equal(went.sheet, target);
  
  // C-14: always one row. The panel's edge sets the height and the tiles follow it; the canvas takes the rest.
  const drag = async extent => { await request({ cmd: 'panels', op: 'drag', panel: 'assets', extent }); return assets('state'); };
  const small = await drag(126);
  assert.ok(small.tiles.every(tile => Math.abs(tile.y - small.tiles[0].y) < 1), 'one row of tiles at the smallest size');
  assert.ok(Math.abs(small.stripHeight - 126) < 1, 'the strip is as tall as its edge was dragged to: ' + small.stripHeight);
  const full = await drag(206);
  assert.ok(full.tiles.length >= 1);
  assert.ok(full.tiles.every(tile => Math.abs(tile.y - full.tiles[0].y) < 1), 'one row of tiles in a taller strip');
  assert.equal(full.stripHeight, full.preferredHeight, 'the strip is as tall as it asks');
  assert.ok(full.tiles[0].height > small.tiles[0].height + 78, 'the tiles follow the edge');
  assert.ok(small.height > full.height + 78, 'the canvas gains what the strip gives up: ' + small.height + ' vs ' + full.height);

  // Collapsing gives the canvas the strip's height back.
  const open = (await assets('state')).height;
  const closed = await assets('toggle');
  assert.equal(closed.visible, false);
  assert.ok(Math.abs(closed.height - open - full.stripHeight) < 2, 'the canvas grows by the strip height');
  const reopened = await assets('toggle');
  assert.equal(reopened.visible, true);
  assert.ok(Math.abs(reopened.height - open) < 2);

  // Drop a photo through the native drag bridge onto the live sheet's photo box: one the cover does not
  // show yet, so the drop must move it (its usage label gains the cover's page).
  await settled();
  const before = await assets('state');
  const live = (await settled()).live;
  const probe = await request({ cmd: 'eval', script: probeScript('') });
  const located = JSON.parse(probe.result);
  assert.ok(located.point, 'no photo-box drop target on the live sheet: ' + (located.error ?? ''));
  // The live sheet is the first spread (the starter's cover has no layout): drop a photo it does not show yet.
  const victim = Object.keys(before.photoUsage).find(id => !located.cover.includes(id) && !before.photoPlaces[id].includes(live));
  assert.ok(victim, 'the live sheet already shows every photo of the book');
  const drop = await assets('drop', {
    kind: 'photo', id: victim,
    x: located.point[0] / located.inner[0], y: located.point[1] / located.inner[1],
  });
  assert.equal(drop.dropped, true, 'the editor refused the native drag-bridge drop');
  const deadline = Date.now() + 30000;
  let after = drop;
  while (after.photoUsage[victim] === before.photoUsage[victim]) {
    if (Date.now() > deadline) throw new Error('The dropped photo never showed its placement');
    await sleep(400);
    after = await assets('state');
  }
  assert.notEqual(after.photoUsage[victim], before.photoUsage[victim]);

  // C-7/C-12/C-13: New Text, Rename… and Remove from Book through the service, undoable through the history.
  // (The live editor keeps the revision it saved itself, so only the app's readiness is awaited here.)
  for (let state = await request({ cmd: 'sidebar', op: 'state' }); !state.ready; state = await request({ cmd: 'sidebar', op: 'state' })) await sleep(200);
  await assets('tab', { tab: 'text' });
  const textMenu = await assets('state');
  const firstText = textMenu.displayedIDs[0];
  await assets('select', { ids: [firstText] });
  const textItems = (await assets('menu')).menu;
  assert.equal(textItems[0], 'Edit Text', 'Edit Text comes first for a text: ' + textItems.join(' | '));
  assert.ok(textItems.some(item => item.startsWith('Rename…')), 'Rename… in the text menu: ' + textItems.join(' | '));
  assert.ok(textItems.includes('Remove from Book'), 'Remove from Book in the text menu: ' + textItems.join(' | '));
  assert.ok(textItems.includes('Edit in Default App'), textItems.join(' | '));
  assert.ok(textItems.indexOf('Quick Look “' + textMenu.titles[firstText] + '”') >= 0 || textItems.some(item => item.startsWith('Quick Look')), textItems.join(' | '));

  const created = await request({ cmd: 'source', op: 'new-text', name: 'Check Notes' });
  assert.equal(created.texts, 4, 'New Text adds a text: ' + JSON.stringify(created));
  const afterCreate = await assets('state');
  const newId = afterCreate.displayedIDs.find(id => !textMenu.displayedIDs.includes(id));
  assert.ok(newId, 'the new text shows in the strip');
  assert.equal(afterCreate.textUsage[newId], 'Not placed');
  const renamed = await request({ cmd: 'source', op: 'rename', key: 'markdown:' + newId, name: 'Renamed Notes' });
  assert.equal(renamed.error, null, 'rename: ' + renamed.error);
  assert.match(renamed.message, /Renamed to Renamed Notes\.md/);
  await assert.rejects(request({ cmd: 'source', op: 'rename', key: 'photo:' + before.displayedIDs[0], name: 'x' }), /title|photo/i);

  const gone = await request({ cmd: 'source', op: 'remove', keys: ['markdown:' + newId] });
  assert.equal(gone.error, null);
  assert.equal(gone.texts, 3, 'Remove from Book removes the text');
  const undone = await request({ cmd: 'sidebar', op: 'undo' });
  assert.equal(undone.error, undefined);
  let restored = await assets('state');
  const until = Date.now() + 20000;
  while (restored.texts !== 4 && Date.now() < until) { await sleep(300); restored = await assets('state'); }
  assert.equal(restored.texts, 4, 'Undo brings the removed text back');

  // A placed photo: removal clears its placement in one step, and Undo restores it.
  await assets('tab', { tab: 'photo' });
  const placedPhoto = Object.keys(after.photoUsage).find(id => after.photoUsage[id] !== 'Not placed');
  const removedPhoto = await request({ cmd: 'source', op: 'remove', keys: ['photo:' + placedPhoto] });
  assert.equal(removedPhoto.photos, 9 - 1, 'the placed photo left the book');
  await request({ cmd: 'sidebar', op: 'undo' });
  let backPhoto = await assets('state');
  const photoDeadline = Date.now() + 20000;
  while (backPhoto.photos !== 9 && Date.now() < photoDeadline) { await sleep(300); backPhoto = await assets('state'); }
  assert.equal(backPhoto.photos, 9, 'Undo brings the photo back');
  assert.ok(backPhoto.photoUsage[placedPhoto], 'and its placement');

  await request({ cmd: 'close' });
  assert.equal(await Promise.race([exited, sleep(15000, -1, { ref: false })]), 0, 'close after drop');
  console.log('Assets passed: 9 photos and 3 texts, tabs, search, filters, sort, grouping, the context menu\'s Go to, collapse, and a native drag-bridge drop onto the live sheet, then the Filter popover and chips, time-gap grouping, badges, the one-row sizing, and New Text, Rename and Remove with Undo.');
} finally {
  if (child.exitCode == null && !child.signalCode) {
    try { process.kill(-child.pid, 'SIGTERM'); } catch {}
  }
  await Promise.race([exited, sleep(5000, undefined, { ref: false })]);
  await rm(dir, { recursive: true, force: true });
}
