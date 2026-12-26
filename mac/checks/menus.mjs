// The menu bar of the app, with a book and without one: every menu and shortcut of the milestone, that the commands of the Book menu act on the selected spread, that the View menu says what a click does, that Help opens the right pages (which a check only notes), and what else a user is told of: the access of agents in the status bar, an import in the Dock, and the logs.
// Usage: npm run build && bash mac/build.sh && node mac/checks/menus.mjs [folder for a list of the menus]
import assert from 'node:assert/strict';
import { readFile, writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { launch } from './document-app.mjs';

const out = process.argv[2];
const listed = (items, indent = '') => items.map((one) => one.title === '-' ? indent + '—' : indent + [one.on ? '✓ ' : '', one.title, one.key ? '  ' + one.key : '',
  one.enabled || one.items ? '' : '  (off)', one.hidden ? '  (hidden)' : ''].join('') + (one.items ? '\n' + listed(one.items, indent + '    ') : '')).join('\n');
const find = (menus, ...path) => path.reduce((items, title) => {
  const found = items.find((one) => one.title === title);
  assert.ok(found, path.join(' › ') + ' is not in the menu: ' + items.map(({ title }) => title).join(', '));
  return found.items ?? found;
}, menus);
const keys = (menus, table) => { for (const [path, key] of table) assert.equal(find(menus, ...path.split(' › ')).key, key || undefined, path); };
const always = [['ImageFlow › About ImageFlow', ''], ['ImageFlow › Settings…', '⌘,'], ['ImageFlow › Connect an Agent…', ''], ['ImageFlow › Hide ImageFlow', '⌘H'], ['ImageFlow › Hide Others', '⌥⌘H'],
  ['ImageFlow › Show All', ''], ['ImageFlow › Quit ImageFlow', '⌘Q'], ['File › New Book…', '⌘N'], ['File › Open…', '⌘O'], ['File › Close', '⌘W'], ['Edit › Delete', ''],
  ['Window › Minimize', '⌘M'], ['Window › Zoom', ''], ['Window › Welcome to ImageFlow', '⇧⌘1'], ['Window › Templates', ''], ['Window › Synced Books', '⌃⌘4'], ['Window › Bring All to Front', ''], ['Help › ImageFlow Help', '⌘?'], ['Help › Keyboard Shortcuts', ''],
  ['Help › Template Authoring Guide', ''], ['Help › Report an Issue…', ''], ['Help › Show Sync Log', ''], ['Help › Acknowledgements', '']];

const app = await launch();
try {
  const menus = async () => (await app.ask({ cmd: 'menus' })).menus;
  const choose = async (...path) => assert.equal((await app.ask({ cmd: 'menu', path })).enabled, true, path.join(' › ') + ' is off');
  const book = () => app.ask({ cmd: 'editing' });
  await app.opened();
  // The page is in no edit and the sheets are known.
  await app.until('the book can be edited', async () => find(await menus(), 'Book', 'New Spread').enabled);
  await app.inWindow({ cmd: 'sidebar', op: 'select', sheet: 2 });
  await app.until('a spread that can be copied is selected', async () => find(await menus(), 'Book', 'Duplicate Spread').enabled);
  let now = await menus();
  if (out) await writeFile(join(out, 'menus-with-a-book.txt'), listed(now));
  assert.deepEqual(now.map(({ title }) => title), ['ImageFlow', 'File', 'Edit', 'Book', 'Assets', 'View', 'Window', 'Help']);
  keys(now, always);
  keys(now, [['File › Save', '⌘S'], ['File › Duplicate…', '⇧⌘S'], ['File › Show in Finder', ''], ['File › Revert To › Last Opened…', ''], ['File › Revert To › Version on Disk', ''], ['Book › Template › Stop Trusting This Book’s Template…', ''], ['File › Export PDF…', '⌘E'], ['File › Export Proof…', '⌥⌘E'], ['Book › New Spread', '⇧⌘N'], ['Book › Duplicate Spread', '⌘D'], ['Book › Delete Spread', ''], ['Book › Move Up', '⌥⌘↑'], ['Book › Move Down', '⌥⌘↓'],
    ['Book › Swap Pages', ''], ['Book › Check Book', '⇧⌘K'], ['Assets › Copy Imported Files into Book', ''], ['View › Hide Sidebar', '⌃⌘S'], ['View › Hide Inspector', '⌥⌘I'], ['View › Hide Assets', '⌥⌘3'], ['View › Zoom In', '⌘+'], ['View › Presentation', '⇧W']]);
  const { title: name } = (await app.ask({ cmd: 'state' })).documents[0];
  assert.ok(find(now, 'ImageFlow', 'Services'));
  assert.equal(find(now, 'View').filter(({ title, hidden }) => title === 'Enter Full Screen' && !hidden).length, 1);
  assert.ok(find(now, 'Window').some(({ title }) => title === name), 'the window is in the Window menu');
  console.log('ok   the menus and their shortcuts');

  const changed = async (what, ids, ...path) => {
    await choose('Book', path[0]);
    await app.until(what, async () => { const { ids: next, requested } = await book(); return ids(next, requested); });
    await app.until('the book can be edited again', async () => find(await menus(), 'Book', 'New Spread').enabled);
  };
  const { ids: before, requested: at } = await book();
  await changed('a copy after the spread', (ids, place) => ids.length === before.length + 1 && place === at + 1, 'Duplicate Spread');
  const copied = (await book()).ids, copy = copied[at + 1];
  await changed('the copy one further up', (ids, place) => ids[at] === copy && place === at, 'Move Up');
  await changed('the copy down again', (ids) => ids[at + 1] === copy, 'Move Down');
  await changed('the copy is gone', (ids) => ids.length === before.length && !ids.includes(copy), 'Delete Spread');
  assert.deepEqual((await book()).ids, before);
  await app.inWindow({ cmd: 'sidebar', op: 'select', sheet: at });
  await changed('a new spread', (ids) => ids.length === before.length + 1, 'New Spread');
  await app.until('Undo is offered', async () => find(await menus(), 'Edit').some(({ title, enabled }) => /^Undo ./.test(title) && enabled), 10);
  console.log('ok   Book › New, Duplicate, Move and Delete Spread');

  await app.inWindow({ cmd: 'sidebar', op: 'select', sheet: 0 });
  await app.until('the first sheet cannot go up', async () => !find(await menus(), 'Book', 'Move Up').enabled);
  for (const [title, other] of [['Hide Sidebar', 'Show Sidebar'], ['Hide Inspector', 'Show Inspector'], ['Hide Assets', 'Show Assets']]) {
    await choose('View', title);
    await app.until(other, async () => find(await menus(), 'View').some((one) => one.title === other));
    await choose('View', other);
  }
  for (let step = 0; step < 30 && find(await menus(), 'View', 'Zoom In').enabled; step += 1) await choose('View', 'Zoom In');
  assert.equal(find(await menus(), 'View', 'Zoom In').enabled, false, 'Zoom In is off at its limit');
  assert.equal(find(await menus(), 'View', 'Zoom Out').enabled, true);
  console.log('ok   View says what it does, and stops at the limits of the zoom');

  await choose('Book', 'Check Book');
  await app.until('the findings of the check are shown', async () => (await app.inWindow({ cmd: 'check' })).popover, 60);
  console.log('ok   Book › Check Book shows what it found');

  for (const title of ['ImageFlow Help', 'Keyboard Shortcuts', 'Template Authoring Guide', 'Report an Issue…', 'Acknowledgements']) await choose('Help', title);
  const { outside } = await app.ask({ cmd: 'menus' });
  assert.deepEqual(outside.slice(0, 4), ['https://imageflow.uk/guide/getting-started', 'https://imageflow.uk/guide/workspace', 'https://imageflow.uk/templates/', 'https://github.com/wirhabenzeit/imageflow/issues/new']);
  assert.match(outside[4], /Acknowledgements\.txt$/);
  console.log('ok   Help');

  const mode = async () => { await app.ask({ cmd: 'save' }); return JSON.parse(await readFile(join(app.book, 'project.json'), 'utf8')).importMode ?? 'copy'; };
  const copies = async () => find(await menus(), 'Assets', 'Copy Imported Files into Book').on;
  const first = { mode: await mode(), on: await copies() };
  assert.equal(first.on, first.mode === 'copy');
  await choose('Assets', 'Copy Imported Files into Book');
  await app.until('the menu item is turned over', async () => await copies() !== first.on);
  assert.notEqual(await mode(), first.mode);
  await choose('Edit', find(await menus(), 'Edit').find(({ title }) => title.startsWith('Undo')).title);
  await app.until('Undo takes it back', async () => await copies() === first.on);
  assert.equal(await mode(), first.mode);
  console.log('ok   Assets › Copy Imported Files into Book is saved with the book, and undone');

  assert.equal((await app.ask({ cmd: 'agentStatus' })).shown, null);
  await app.ask({ cmd: 'agents', on: true });
  await app.ask({ cmd: 'settings', close: true });
  assert.deepEqual(await app.until('the status bar shows that agents may connect', async () => { const { shown, tooltip } = await app.ask({ cmd: 'agentStatus' }); return shown && { shown, tooltip }; }), { shown: [], tooltip: 'No agent connected' });
  await app.ask({ cmd: 'agentStatus', click: true });
  const pane = await app.ask({ cmd: 'settings' });
  assert.deepEqual([pane.pane, pane.isVisible], ['agents', true]);
  await app.ask({ cmd: 'settings', close: true });
  console.log('ok   the status bar shows the access of agents, and opens its settings');

  // Large enough to take a moment, each with bytes of its own.
  const photo = await readFile('sample/shared/photos/cottage.jpg'), files = Array.from({ length: 12 }, (_, at) => join(app.work, `photo ${at}.jpg`));
  for (const [at, path] of files.entries()) await writeFile(path, Buffer.concat([photo, Buffer.alloc(16e6, at + 1)]));
  await app.inWindow({ cmd: 'import', op: 'files', paths: files, mode: 'copy' });
  const { dock } = await app.ask({ cmd: 'menus' });
  assert.ok(dock.length > 1 && dock.every((share, at) => share >= 0 && share <= 1 && (!at || share >= dock[at - 1])), 'the Dock showed ' + dock);
  await choose('Help', 'Show Sync Log');
  assert.equal((await app.ask({ cmd: 'menus' })).outside.at(-1).replace(/^file:\/\/|\/$/g, ''), join(app.home, 'Library/Logs/ImageFlow/sync.log'));
  assert.match(await readFile(join(app.home, 'Library/Logs/ImageFlow/app.log'), 'utf8'), /^\d{4}-\d\d-\d\dT\S+ /);
  console.log('ok   an import in the Dock, and the logs');

  await app.ask({ cmd: 'close' });
  now = await app.until('no book is open', async () => { const next = await menus(); return next.some(({ title }) => title === 'Book') ? undefined : next; });
  if (out) await writeFile(join(out, 'menus-without-a-book.txt'), listed(now));
  assert.deepEqual(now.map(({ title }) => title), ['ImageFlow', 'File', 'Edit', 'View', 'Window', 'Help']);
  keys(now, always);
  for (const path of [['ImageFlow', 'Settings…'], ['ImageFlow', 'Connect an Agent…'], ['File', 'Open…'], ['Window', 'Synced Books'], ['Help', 'Keyboard Shortcuts']]) assert.equal(find(now, ...path).enabled, true, path.join(' › '));
  console.log('ok   without a book');
} catch (error) {
  console.log('FAIL ' + (error.stack ?? error) + '\n' + app.log.slice(-1500));
  process.exitCode = 1;
} finally { await app.stop(); }
