// The part of swift-document.mjs that edits a book as a user does: the controls of the window and its page, each edit compared with what is on disk.
// It picks sheets, parameters and photos by itself, so that it runs with any book.
import assert from 'node:assert/strict';
import { mkdir, readFile, stat, writeFile } from 'node:fs/promises';
import { join, resolve } from 'node:path';
import { setTimeout as sleep } from 'node:timers/promises';
import { painted } from './surface.mjs';

/** Notes when the page shows which book, and whether it was ever loaded again. */
const watch = `(() => {
  if (!window.__shown) {
    window.__shown = [];
    const look = () => {
      const frame = document.querySelector('iframe.canvas-live-frame[data-current][data-ready]');
      const id = frame && frame.dataset.revision + ' ' + frame.dataset.spread;
      if (id && window.__shown.at(-1)?.id !== id) window.__shown.push({ id, at: Date.now() });
    };
    new MutationObserver(look).observe(document.body, { subtree: true, childList: true, attributes: true, attributeFilter: ['data-current', 'data-ready', 'data-revision'] });
    look();
  }
  return JSON.stringify(window.__shown);
})()`;
/** A place where the page takes a photo, by asking its own drag bridge. */
const dropPlace = id => `(async () => {
  const drag = window.__imageflowDrag, frame = document.querySelector('iframe.canvas-live-frame[data-current][data-ready]');
  if (!drag || !frame) return 'null';
  const rect = frame.getBoundingClientRect();
  let found = null;
  for (let x = 1; !found && x < 10; x++) for (let y = 2; !found && y <= 8; y += 2) {
    drag.move('photo', ${JSON.stringify(id)}, rect.left + rect.width * x / 10, rect.top + rect.height * y / 10);
    // Turns of the page's loop, not timers: WebKit gives a window behind a locked screen one of those a second, and no frame.
    for (let turn = 0; turn < 8; turn++) await new Promise(done => { const { port1, port2 } = new MessageChannel(); port1.onmessage = done; port2.postMessage(0); });
    const box = document.querySelector('.box-highlight')?.getBoundingClientRect();
    if (box && box.width > 40 && box.height > 40) found = [(box.x + box.width / 2) / innerWidth, (box.y + box.height / 2) / innerHeight, box.height / innerHeight];
  }
  drag.cancel();
  return JSON.stringify(found);
})()`;

/** Without what the service writes out and the rules leave away: an empty record, and the id a book gets when it is first saved. */
const plain = value => Array.isArray(value) ? value.map(plain) : value && typeof value === 'object'
  ? Object.fromEntries(Object.entries(value).filter(([key]) => key !== 'bookId').map(([key, one]) => [key, plain(one)]).filter(([, one]) => !(one && typeof one === 'object' && !Object.keys(one).length)))
  : value;

/** The boxes of a sheet and of its two pages, by where they are. */
const boxesOf = sheet => Object.fromEntries([['', sheet.boxes], ...Object.entries(sheet.pages ?? {}).map(([page, one]) => [page + ':', one?.boxes])]
  .flatMap(([page, boxes]) => Object.entries(boxes ?? {}).map(([id, box]) => [page + id, box])));
/** Holds back what the page asks of the app: `refuse` answers the next edit itself, `delay` sends each one that much later. */
const requests = how => `(() => {
  const channel = window.__imageflowChannel, request = window.__request ??= channel.request, how = ${JSON.stringify(how)};
  channel.request = (type, ...rest) => {
    if (type !== 'requestEdit') return request(type, ...rest);
    if (how.refuse) { if (how.refuse !== 'all') channel.request = request; return Promise.resolve({ outcome: 'refused', code: 'CHECK', message: 'Refused by the check.' }); }
    return new Promise(done => setTimeout(done, how.delay ?? 0)).then(() => request(type, ...rest));
  };
  return 'true';
})()`;
/** The popover of a story, which edits a number. */
const popover = {
  open: `JSON.stringify(document.querySelector('.edit-popover input[type=number]')?.value ?? null)`,
  type: value => `(() => {
    const field = document.querySelector('.edit-popover input[type=number]');
    field.focus();
    Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set.call(field, ${JSON.stringify(String(value))});
    field.dispatchEvent(new Event('input', { bubbles: true }));
    return 'true';
  })()`,
  pressOutside: `(document.querySelector('.canvas-live-frame').parentElement.dispatchEvent(new PointerEvent('pointerdown', { bubbles: true })), 'true')`,
};

/** The caption panel of the selected photo. */
const captionPanel = {
  open: `JSON.stringify(document.querySelector('.caption-field textarea')?.value ?? null)`,
  type: text => `(() => {
    const field = document.querySelector('.caption-field textarea');
    field.focus();
    Object.getOwnPropertyDescriptor(HTMLTextAreaElement.prototype, 'value').set.call(field, ${JSON.stringify(text)});
    field.dispatchEvent(new Event('input', { bubbles: true }));
    return 'true';
  })()`,
  enter: `(document.querySelector('.caption-field textarea').dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', metaKey: true, bubbles: true })), 'true')`,
};
/** Drives one window. `tell(command)` sends a command of `TestControl` to it. */
export function windowOf(tell, until) {
  const evaluate = async script => JSON.parse((await tell({ cmd: 'eval', script })).result);
  const sidebar = (op, args) => tell({ cmd: 'sidebar', op, ...args });
  const inspector = (op, args) => tell({ cmd: 'inspector', op, ...args });
  const layouts = (op, args) => tell({ cmd: 'layouts', op, ...args });
  const settled = () => until('the sheet is in the editor', async () => { const state = await sidebar('state'); return state.ready && state; }, 60);
  const window = {
    tell, evaluate, sidebar, inspector, layouts, settled,
    async select(sheet) {
      await sidebar('select', { sheet });
      const state = await settled();
      await until('the panels are of the sheet', async () => state.ids[sheet] === '.cover' || (await layouts('state')).spreadId === state.ids[sheet] && (await inspector('state')).spreadId === state.ids[sheet], 30);
      return state;
    },
    /** Milliseconds from asking for an edit until the page shows the sheet with it. */
    async timed(act, what = 'the edit') {
      const before = await evaluate(watch), asked = Date.now();
      await act();
      const shown = await until('the page shows ' + what, async () => (await evaluate(watch).catch(() => [])).slice(before.length ? before.findLastIndex(one => one) + 1 : 0)[0], 30);
      return shown.at - asked;
    },
    watched: () => evaluate(watch),
    /** A sheet with another layout to choose, one with a parameter to set, and one whose page has a photo to crop and takes another. */
    async find(what) {
      const { ids, selection } = await settled();
      // From the one that is open: most sheets will do.
      for (let step = 0; step < ids.length; step += 1) {
        const sheet = (Math.max(selection, 0) + step) % ids.length;
        if (ids[sheet] === '.cover') continue;
        await window.select(sheet);
        const found = await what(sheet, ids[sheet]);
        if (found) return found;
      }
      throw new Error('This book has no sheet for the check');
    },
    findParameter: () => window.find(async (sheet, id) => {
      const field = (await inspector('state')).fields.find(({ isText, options }) => isText || options?.length > 1);
      return field && { sheet, id, key: field.key, value: field.isText ? field.value + ' x' : field.options.find(option => option !== field.value) };
    }),
    findLayout: () => window.find(async (sheet, id) => {
      const { allowedChoices, choices, spans, current } = await layouts('state');
      const definition = allowedChoices.find(one => one !== current && one !== '__blank__' && spans[choices.indexOf(one)] === spans[choices.indexOf(current)]);
      return definition && { sheet, id, definition, current };
    }),
    /** A photo on a page, and where; `any` is the id of a photo to look with. */
    findPhoto: async () => {
      const [any] = Object.keys((await tell({ cmd: 'assets', op: 'state' })).photoPlaces);
      return window.find(async (sheet, id) => {
        if (!Object.values((await tell({ cmd: 'assets', op: 'state' })).photoPlaces).some(places => places.includes(sheet))) return undefined;
        const place = await evaluate(dropPlace(any));
        // The sheet may be scrolled: not every point of it can be clicked.
        for (const part of place ? [0, -0.3, 0.3] : []) {
          const point = [place[0], place[1] + part * place[2]];
          if (await window.opensCrop(point)) return { sheet, id, place: point };
        }
      });
    },
    bar: async () => (await tell({ cmd: 'page', op: 'state' })).bar,
    /** A click as the view gets it; WebKit's gives checks no way in, so there it is one that the page is told of. */
    async click(x, y) {
      try { await tell({ cmd: 'surface', click: true, x, y }); return true; }
      catch (error) { if (error.message !== 'no document surface') throw error; }
      await evaluate(`(() => {
        const at = { clientX: ${x} * innerWidth, clientY: ${y} * innerHeight, bubbles: true, button: 0, detail: 1, pointerId: 1, isPrimary: true };
        const target = document.elementFromPoint(at.clientX, at.clientY);
        for (const [Kind, type] of [[PointerEvent, 'pointerdown'], [MouseEvent, 'mousedown'], [PointerEvent, 'pointerup'], [MouseEvent, 'mouseup'], [MouseEvent, 'click']]) target.dispatchEvent(new Kind(type, at));
        return 'true';
      })()`);
      return false;
    },
    /** A press on the page, moved to another place and let go there; for WebKit the page is told of it. */
    async drag(from, to) {
      const middle = { x: (from.x + to.x) / 2, y: (from.y + to.y) / 2 };
      const moves = [['down', from], ['drag', middle], ['drag', to], ['up', to]];
      const underWay = () => until('the photo is under way', () => evaluate(`JSON.stringify(!!document.querySelector('.photo-move-ghost'))`), 5);
      try {
        for (const [mouse, { x, y }] of moves) {
          // Let go once the page has drawn the photo under way, as any hand would.
          if (mouse === 'up') await underWay();
          await tell({ cmd: 'surface', mouse, x, y });
        }
        return;
      } catch (error) { if (error.message !== 'no document surface') throw error; }
      for (const [mouse, { x, y }] of moves) {
        if (mouse === 'up') await underWay();
        await evaluate(`(() => {
          const at = { clientX: ${x} * innerWidth, clientY: ${y} * innerHeight, bubbles: true, button: 0, pointerId: 1, isPrimary: true };
          document.elementFromPoint(at.clientX, at.clientY).dispatchEvent(new PointerEvent(${JSON.stringify({ down: 'pointerdown', drag: 'pointermove', up: 'pointerup' })}[${JSON.stringify(mouse)}], at));
          return 'true';
        })()`);
      }
    },
    /** Chooses from the menu the page asks the app for once `open` has been done; null closes it. Its titles. */
    async chooses(open, title) {
      await open();
      const { menu, place } = await until('the menu', async () => { const now = await tell({ cmd: 'pageMenu' }); return now.open && now; }, 10);
      await tell({ cmd: 'pageMenu', ...(title === null ? { dismiss: true } : { choose: title }) });
      return { menu, place };
    },
    /** A press of the other button of the mouse, which asks for the menu of what is there. */
    async rightClick(x, y) {
      try { await tell({ cmd: 'surface', mouse: 'right', x, y }); }
      catch (error) {
        if (error.message !== 'no document surface') throw error;
        await evaluate(`(() => {
          const at = { clientX: ${x} * innerWidth, clientY: ${y} * innerHeight, bubbles: true, cancelable: true, button: 2 };
          document.elementFromPoint(at.clientX, at.clientY).dispatchEvent(new MouseEvent('contextmenu', at));
          return 'true';
        })()`);
      }
    },
    async opensCrop([x, y]) {
      if (!await window.click(x, y).then(() => true, () => false)) return false;
      const opened = await until('', async () => await window.bar() === 'crop', 3).catch(() => false);
      if (opened) { await window.act('done'); await until('the crop is closed', async () => await window.bar() === 'none', 5); }
      return opened;
    },
    /** In one turn of the app, so that the page has them before it has made an edit of the first. */
    acts: (...actions) => tell({ cmd: 'page', op: 'actions', actions }),
    act: (name, payload) => tell({ cmd: 'page', op: 'actions', actions: [{ name, ...(payload ? { payload } : {}) }] }),
    async crop([x, y]) {
      await window.click(x, y);
      await until('the crop is open', async () => await window.bar() === 'crop', 10);
      await window.act('zoomStep', { factor: 1.3 });
      await sleep(150);
    },
    finishCrop: () => window.act('done'),
    async findDrop() {
      const strip = await tell({ cmd: 'assets', op: 'state' });
      return window.find(async (sheet, id) => {
        const photo = Object.keys(strip.photoPlaces).find(one => !strip.photoPlaces[one].includes(sheet));
        const place = photo && await evaluate(dropPlace(photo));
        return place && { sheet, id, photo, place };
      });
    },
    /** A text of the Inspector with something typed in it that was not entered yet. */
    typeInInspector: () => window.find(async (sheet, id) => {
      const { visibleFieldKeys, values } = await inspector('state');
      for (const key of visibleFieldKeys.filter(key => typeof values[key] === 'string')) {
        // As keys do, it goes to the end of what is there.
        if (await inspector('type', { key, text: ' typed' }).then(() => true, () => false)) return { sheet, id, key, value: values[key] + ' typed' };
      }
    }),
    drop: ({ photo, place }) => tell({ cmd: 'assets', op: 'drop', kind: 'photo', id: photo, x: place[0], y: place[1] }),
  };
  return window;
}

export async function checkEdits({ app, book, folder, check, until, work }) {
  const window = windowOf(command => app.request({ cmd: 'window', book, command }), until);
  const { tell } = window;
  const state = () => app.request({ cmd: 'editing', book });
  const project = async () => plain(JSON.parse(await readFile(join(folder, 'project.json'), 'utf8')));
  const sheetOf = (project, id) => project.spreads.find(one => one.id === id);
  const page = async () => plain(await window.evaluate(`window.imageflow.currentProject().then(one => JSON.stringify(one.value.project))`));
  const menu = action => app.request({ cmd: 'action', book, action });
  /** The book on disk, once everything shows and has saved the last edit. */
  const agreed = async what => {
    const last = await until(what + ': everything shows the edit', async () => {
      const now = await state(), document = await app.document(book);
      return now.isCurrent && now.dirty.length === 0 && !document.unsaved && now;
    }, 60);
    const saved = await project();
    const shown = await window.watched();
    assert.ok(shown.length);
    assert.deepEqual(await page(), saved, 'the page has the book that is on disk');
    return { ...last, saved };
  };
  const timings = {};
  /** One edit: done, shown by the page, saved. */
  const edit = async (what, act) => {
    const before = await state();
    timings[what] = await window.timed(act, what);
    await until(what + ': applied', async () => (await state()).number > before.number);
    return agreed(what);
  };

  let loaded;
  await check('edits: the window shows the book that the app has', async () => {
    await window.settled();
    const now = await agreed('opened');
    loaded = await window.evaluate('JSON.stringify(window.__loaded = Date.now())');
    assert.equal(now.saved.title, (await page()).title);
    assert.deepEqual([now.undo, now.redo], [null, null]);
  });
  await check('edits: a parameter from the Inspector, Undo and Redo', async () => {
    const one = await window.findParameter(), before = await project();
    const after = await edit('parameter', () => window.inspector('set', { key: one.key, value: one.value }));
    assert.ok(JSON.stringify(sheetOf(after.saved, one.id)).includes(JSON.stringify(one.value)));
    assert.deepEqual(after.saved.spreads.filter(sheet => sheet.id !== one.id), before.spreads.filter(sheet => sheet.id !== one.id));
    assert.ok(after.undo, 'named');
    await edit('undo', () => menu('undoBook:'));
    assert.deepEqual(await project(), before);
    await edit('redo', () => menu('redoBook:'));
    assert.deepEqual(await project(), after.saved);
  });
  await check('edits: an edit right after a sheet was selected, before the page shows it', async () => {
    const start = await project(), { ids } = await window.settled(), [text] = Object.keys(start.texts ?? {});
    const sheets = [ids.indexOf('.cover'), (await window.findParameter()).sheet].filter(sheet => sheet >= 0);
    // What the page was told by its frames, for when it waits in vain.
    await window.evaluate(`(window.__told = [], window.addEventListener('message', ({ data }) => /^sheet-(ready|update-failed)$/.test(data?.type) && window.__told.push([data.type, data.spread, data.revision])), 'true')`);
    for (const sheet of sheets) for (const from of ['the Inspector', ...(text ? ['elsewhere'] : [])]) {
      await window.select(sheet ? sheet - 1 : 1);
      await window.sidebar('select', { sheet });
      const { number } = await state(), what = 'an edit from ' + from + ' while ' + ids[sheet] + ' is being shown';
      if (from === 'elsewhere') await tell({ cmd: 'writeText', id: text, text: 'Written while ' + ids[sheet] + ' is being shown.\n' });
      else {
        const field = await until('its fields in the Inspector', async () => { const now = await window.inspector('state'); return now.spreadId === ids[sheet] && now.fields.find(({ isText, options }) => isText || options?.length > 1); }, 10);
        await window.inspector('set', { key: field.key, value: field.isText ? 'Zz' : field.options.find(option => option !== field.value) });
      }
      await until(what, async () => { const now = await state(); return now.number > number && now.isCurrent && !now.dirty.length; }, 20)
        .catch(async error => { throw new Error(error.message + ' ' + JSON.stringify([(await state()).dirty, await window.evaluate(`JSON.stringify([...document.querySelectorAll('iframe.canvas-live-frame')].map(one => ({ ...one.dataset })))`), await window.evaluate('JSON.stringify(window.__told.slice(-6))')])); });
      await agreed(what);
      assert.ok((await window.watched()).at(-1).id.endsWith(' ' + ids[sheet]), 'the page shows the sheet that was selected');
      await edit('undo of ' + what, () => menu('undoBook:'));
      assert.deepEqual(await project(), start);
    }
  });
  await check('edits: a parameter of the whole document', async () => {
    const { documentValues } = await window.inspector('state');
    const key = Object.keys(documentValues ?? {}).find(key => typeof documentValues[key] === 'boolean');
    if (!key) return console.log('     (this book has none to switch)');
    const after = await edit('document parameter', () => window.inspector('set', { key, value: !documentValues[key], scope: 'document' }));
    assert.equal(after.saved.params[key], !documentValues[key]);
  });
  await check('edits: a text typed on the page, and Undo of the typing alone', async () => {
    // The heading of the starter's title page.
    const { ids } = await window.settled(), sheet = ids.indexOf('title');
    if (sheet < 0) return console.log('     (only the starter has a heading at a known place)');
    await window.select(sheet);
    if (!await window.click(0.73, 0.83)) return console.log('     (WebKit takes no keys from a check)');
    await until('the text is open', async () => await window.bar() === 'text', 10);
    await until('typing', async () => (await state()).typing, 5);
    const { number } = await state(), before = await project();
    const type = text => tell({ cmd: 'surface', text });
    const typed = async () => (await window.evaluate('JSON.stringify(window.__imageflowEditBar.getState())')).draft?.text;
    const heading = await typed();
    await type('typed ');
    await until('typed', async () => (await typed())?.includes('typed'), 5);
    await menu('undoBook:');
    await until('the typing is gone', async () => await typed() === heading, 5);
    assert.equal((await state()).number, number, 'no edit of the book was taken back');
    await type('kept ');
    await until('typed again', async () => (await typed())?.includes('kept'), 5);
    const after = await edit('text', () => window.act('done'));
    assert.ok(JSON.stringify(sheetOf(after.saved, 'title')).includes('kept '));
    assert.notDeepEqual(after.saved, before);
  });
  await check('edits: another layout', async () => {
    const one = await window.findLayout(), before = await project();
    const after = await edit('layout', () => window.layouts('switch', { definition: one.definition }));
    assert.notDeepEqual(sheetOf(after.saved, one.id), sheetOf(before, one.id));
    assert.ok(JSON.stringify(sheetOf(after.saved, one.id)).includes(one.definition));
    await until('the picker follows', async () => (await window.layouts('state')).current === one.definition, 10);
  });
  await check('edits: one page is left blank, takes a layout again, and Undo brings its content back', async () => {
    const start = await project();
    const found = await window.find(async (sheet, id) => (await window.layouts('state')).allowedChoices.includes('__blank__') && { sheet, id }).catch(() => undefined);
    if (!found) return console.log('     (this book has no facing pages)');
    const { saved, undo } = await edit('blank page', () => window.layouts('switch', { definition: '__blank__' }));
    assert.equal(undo, 'Blank page');
    const spread = sheetOf(saved, found.id), side = ['left', 'right'].find(page => !spread.pages[page]?.definition);
    assert.ok(spread.split && side, JSON.stringify(spread));
    const { allowedChoices, choices, spans } = await until('the layouts of the blank page', async () => { const now = await window.layouts('state'); return now.current === '__blank__' && now; }, 10).catch(() => window.layouts('state'));
    const definition = allowedChoices.find(one => one !== '__blank__' && spans[choices.indexOf(one)] === 'page');
    if (definition) {
      const after = await edit('a layout for the page', () => window.layouts('switch', { definition }));
      assert.ok(Object.values(sheetOf(after.saved, found.id).pages).some(page => page?.definition === definition));
      await edit('undo of the layout of the page', () => menu('undoBook:'));
    }
    await edit('undo of the blank page', () => menu('undoBook:'));
    assert.deepEqual(await project(), start);
  });
  await check('edits: what a layout set aside is placed and discarded in the Inspector, and a box filled meanwhile is not overwritten', async () => {
    // The page of the starter with nine photos.
    const start = await project(), { ids } = await window.settled(), sheet = ids.indexOf('frames'), page = 'left';
    if (sheet < 0) return console.log('     (only the starter has a page with many photos at a known place)');
    await window.select(sheet);
    const lists = async () => (await window.inspector('state')).kept;
    /** The list once it shows this many photos, and takes a choice. */
    const listed = count => until(count + ' photos set aside', async () => { const [aside] = await lists(); return aside.enabled && aside.rows.length === count && aside; }, 15);
    const boxes = async () => sheetOf(await project(), 'frames').pages[page].boxes, photoOf = async box => (await boxes())[box]?.photo;
    assert.deepEqual((await lists()).map(one => [one.rows.length, one.hidden]), [[0, true], [0, true]]);
    const definition = (await window.layouts('state')).allowedChoices.find(one => one.startsWith('photo'));
    await edit('one photo', () => window.layouts('switch', { definition }));
    const aside = await listed(8), was = await boxes(), row = photo => aside.rows.findIndex(one => one.photo === photo);
    assert.deepEqual([aside.title, aside.hidden], ['Set aside · 8 photos', false]);
    assert.deepEqual(aside.rows.map(one => one.photo).sort(), Object.keys(was).filter(box => box !== 'hero').map(box => was[box].photo).sort());
    assert.ok(aside.rows.every(one => one.place.endsWith(' · on the left page') && one.targets.length === 1 && one.targets[0].includes(' · swap with ')), JSON.stringify(aside.rows));
    if (process.env.IMAGEFLOW_CHECK_PICTURES) await tell({ cmd: 'panels', op: 'snapshot', panel: 'window', path: join(process.env.IMAGEFLOW_CHECK_PICTURES, 'set-aside.png') });

    // Discarding counts whatever else has changed: here somebody empties the first box just before.
    const { refused } = await state();
    await window.inspector('discardKept', { row: row(was.ninth.photo), meanwhile: [{ op: 'clear_box', spread: 'frames', page, box: 'hero' }] });
    const left = await listed(7), empty = left.rows[0].targets.find(title => !title.includes('swap with'));
    const discarded = await agreed('discard');
    assert.deepEqual([await photoOf('ninth'), await photoOf('hero')], [undefined, undefined]);
    assert.match(discarded.undo, / removed from this spread$/);
    assert.ok(empty, JSON.stringify(left.rows));

    // Into the empty box, and back.
    const at = left.rows.findIndex(one => one.photo === was.fifth.photo), before = await project();
    const placed = await edit('place', () => window.inspector('placeKept', { row: at, target: empty }));
    assert.deepEqual([await photoOf('hero'), await photoOf('fifth')], [was.fifth.photo, undefined]);
    assert.match(placed.undo, / placed in /);
    await listed(6);
    await edit('undo of place', () => menu('undoBook:'));
    assert.deepEqual(await project(), before);
    await listed(7);

    // The box is filled while the menu still says that it is empty.
    await window.inspector('placeKept', { row: at, target: empty, meanwhile: [{ op: 'assign_source', kind: 'photo', spread: 'frames', page, box: 'hero', source: was.hero.photo }] });
    await until('refused', async () => (await state()).refused.count === refused.count + 1, 10);
    assert.match((await state()).refused.words, /holds another photo/);
    await agreed('a stale place');
    assert.deepEqual([await photoOf('hero'), await photoOf('fifth')], [was.hero.photo, was.fifth.photo]);

    // Exchanged with what the box holds, which the menu says.
    const full = await until('the list says that the box is filled', async () => { const now = await listed(7); return now.rows[0].targets.every(title => title.includes('swap with')) && now; }, 15);
    await edit('exchange', () => window.inspector('placeKept', { row: at, target: full.rows[at].targets[0] }));
    assert.deepEqual([await photoOf('hero'), await photoOf('fifth')], [was.fifth.photo, was.hero.photo]);
    for (const what of ['exchange', 'other photo', 'discard', 'emptied box', 'layout']) await edit('undo of the ' + what, () => menu('undoBook:'));
    assert.deepEqual(await project(), start);
  });
  await check('edits: a spread moves in the sidebar, and stays selected', async () => {
    const { ids, movable } = await window.settled(), before = await project();
    const sheet = movable.findIndex((can, index) => can && movable[index + 1]);
    await window.select(sheet);
    const number = (await state()).number;
    await window.sidebar('move', { target: sheet + 1 });
    await until('moved', async () => (await state()).number > number);
    const after = await agreed('move');
    const order = before.spreads.map(one => one.id), at = order.indexOf(ids[sheet]);
    [order[at], order[at + 1]] = [order[at + 1], order[at]];
    assert.deepEqual(after.saved.spreads.map(one => one.id), order);
    assert.equal(after.ids[after.requested], ids[sheet]);
  });
  await check('edits: a spread is added, duplicated and deleted, each selected as it should be, and Undo brings all back', async () => {
    const start = await project(), { ids, movable } = await window.settled();
    const sheet = movable.findIndex(Boolean), id = ids[sheet];
    await window.select(sheet);
    /** One edit or Undo by the sidebar, and which sheet is selected then. */
    const change = async (what, act, named) => {
      const before = await state();
      timings[what] = await window.timed(act);
      await until(what, async () => (await state()).number > before.number);
      const after = await agreed(what);
      if (named) assert.equal(after.undo, named);
      return { ...after, selected: after.ids[after.requested] };
    };
    const undo = () => menu('undoBook:');
    const added = await change('add', () => window.sidebar('add', { sheet }), 'Spread added');
    assert.equal(added.saved.spreads.length, start.spreads.length + 1);
    assert.equal(added.ids[sheet + 1], added.selected);
    assert.ok(!ids.includes(added.selected));
    const same = await change('undo of add', undo);
    assert.deepEqual(same.saved, start);
    assert.equal(same.selected, id);

    const copied = await change('duplicate', () => window.sidebar('duplicate', { sheet }), 'Spread duplicated');
    assert.deepEqual({ ...sheetOf(copied.saved, copied.selected), id }, sheetOf(start, id));
    assert.equal(copied.ids[sheet + 1], copied.selected);
    assert.equal((await change('undo of duplicate', undo)).selected, id);

    const deleted = await change('delete', () => window.sidebar('delete', { sheet }), 'Spread deleted');
    assert.deepEqual(deleted.ids, ids.filter(one => one !== id));
    assert.equal(deleted.selected, ids[sheet + 1], 'the sheet that follows');
    const back = await change('undo of delete', undo);
    assert.deepEqual([back.saved, back.ids, back.selected], [start, ids, id]);

    // The Delete key with the sheet on the page.
    const pressed = await change('Delete on the page', () => window.evaluate(`(document.querySelector('.canvas').dispatchEvent(new KeyboardEvent('keydown', { key: 'Backspace', bubbles: true })), 'true')`), 'Spread deleted');
    assert.deepEqual([pressed.ids, pressed.selected], [deleted.ids, deleted.selected]);
    assert.deepEqual((await change('undo of Delete', undo)).saved, start);
  });
  await check('edits: the pages of a spread are swapped, and Undo swaps them back', async () => {
    const { swappable, ids } = await window.settled(), sheet = swappable.findIndex(Boolean), start = await project();
    if (sheet < 0) return console.log('     (this book has no pages to swap)');
    await window.select(sheet);
    const was = sheetOf(start, ids[sheet]).pages ?? {};
    // At once the pictures there are, the other way round, in the sidebar, on the canvas and over the live sheet; then what is drawn takes their place.
    let first;
    const blanks = await window.sidebar('state');
    const after = await edit('swap', async () => { first = await window.sidebar('swap', { sheet }); });
    assert.deepEqual(first.swapped, [ids[sheet]], 'the halves are exchanged before anything is drawn');
    assert.notEqual(first.items[sheet], blanks.items[sheet]);
    assert.ok(first.coversLiveSheet, 'the live sheet too');
    const drawn = await until('what is drawn takes its place', async () => { const now = await window.sidebar('state'); return !now.swapped.length && !now.coversLiveSheet && now; }, 15);
    assert.notEqual(drawn.items[sheet], first.items[sheet]);
    assert.deepEqual([drawn.placeholderDraws, drawn.blankedTiles], [blanks.placeholderDraws, blanks.blankedTiles], 'without a blank in between');
    const now = sheetOf(after.saved, ids[sheet]).pages ?? {};
    assert.deepEqual([now.left, now.right], [was.right, was.left]);
    assert.equal(after.undo, 'Pages swapped');
    assert.equal(after.ids[after.requested], ids[sheet]);
    await edit('undo of a swap', () => menu('undoBook:'));
    assert.deepEqual(await project(), start);
  });
  await check('edits: another format of the book, with the cover it has or not, and Undo', async () => {
    const { movable, ids } = await window.settled(), start = await project();
    await window.select(movable.findIndex(Boolean));
    const on = ids[movable.findIndex(Boolean)];
    const setting = async () => (await window.sidebar('state')).settingsFormat;
    const choices = await until('the settings', async () => { await window.sidebar('settings', { collapsed: false }); return (await window.inspector('state')).spreadId && { now: await setting() }; }, 10);
    if (!choices.now) return console.log('     (this book has one format)');
    const { selected } = choices.now, at = choices.now.ids.findLastIndex(id => id !== selected), other = { id: choices.now.ids[at], label: choices.now.labels[at] };
    const after = await edit('format', () => window.sidebar('settings', { format: other.id }));
    assert.equal(after.saved.format, other.id);
    assert.equal(after.undo, 'Format changed to ' + other.label);
    assert.deepEqual(after.saved.spreads, start.spreads);
    assert.deepEqual(after.ids.filter(id => id !== '.cover'), ids.filter(id => id !== '.cover'));
    await until('the settings show it', async () => (await setting()).selected === other.id, 10);
    assert.equal(after.ids[after.requested], on, 'the same spread is selected');
    await edit('undo of a format', () => menu('undoBook:'));
    assert.deepEqual(await project(), start);
    assert.deepEqual((await window.settled()).ids, ids);
    await until('the settings show the old one', async () => (await setting()).selected === selected, 10);
  });
  await check('edits: a crop, and Undo with the page in focus', async () => {
    const one = await window.findPhoto(), before = await project();
    await window.crop(one.place);
    const after = await edit('crop', () => window.finishCrop());
    assert.notDeepEqual(sheetOf(after.saved, one.id), sheetOf(before, one.id));
    assert.ok(JSON.stringify(sheetOf(after.saved, one.id)).includes('"crops"'));
    await window.sidebar('select', { sheet: one.sheet });
    await edit('undo of a crop', () => menu('undoBook:'));
    assert.deepEqual(await project(), before);
  });
  await check('edits: a crop that is open when the user saves is saved too', async () => {
    const one = await window.findPhoto(), before = await project();
    await window.crop(one.place);
    assert.equal((await menu('saveDocument:')).done, true);
    await until('the crop is on disk', async () => JSON.stringify(sheetOf(await project(), one.id)) !== JSON.stringify(sheetOf(before, one.id)));
    await agreed('save');
  });
  await check('edits: a turn right after a crop keeps the crop, and two turns are two', async () => {
    const one = await window.findPhoto(), before = boxesOf(sheetOf(await project(), one.id));
    await window.click(...one.place);
    await until('the crop is open', async () => await window.bar() === 'crop', 10);
    const { number } = await state();
    const turn = { name: 'turn', payload: { by: 90 } };
    await window.acts({ name: 'zoomStep', payload: { factor: 1.3 } }, turn);
    await until('cropped and turned', async () => (await state()).number >= number + 2);
    const box = async () => {
      const boxes = boxesOf(sheetOf((await agreed('turned')).saved, one.id));
      const changed = Object.keys(boxes).filter(id => JSON.stringify(boxes[id]) !== JSON.stringify(before[id]));
      assert.equal(changed.length, 1);
      return { ...boxes[changed[0]], was: before[changed[0]] };
    };
    const first = await box(), turned = (first.was.rotation ?? 0) + 90;
    assert.equal(first.rotation ?? 0, turned % 360);
    const zooms = crops => Object.values(crops ?? {}).map(one => one.zoom);
    assert.ok(Math.max(1, ...zooms(first.crops)) > Math.max(1, ...zooms(first.was.crops)), 'the crop is still there: ' + JSON.stringify(first));
    await window.acts(turn, turn);
    await until('turned twice', async () => (await state()).number >= number + 4);
    const second = await box();
    assert.equal(second.rotation ?? 0, (turned + 180) % 360);
    assert.deepEqual(zooms(second.crops), zooms(first.crops));
    await window.finishCrop();
  });
  await check('edits: a number typed in the popover of a story is saved by a press outside, and kept when it is refused', async () => {
    const { ids } = await window.settled(), sheet = ids.indexOf('notebook');
    if (sheet < 0) return console.log('     (only the starter has such a story at a known place)');
    await window.select(sheet);
    const story = (await window.inspector('state')).contents.find(one => one.kind === 'markdown');
    const open = () => window.evaluate(popover.open);
    const start = async () => { await window.inspector('selectContent', { id: story.id }); return until('the popover', async () => await open(), 10); };
    const before = Number(await start()), [first, second] = [before + 1, before + 2];
    await window.evaluate(popover.type(first));
    await window.evaluate(popover.pressOutside);
    await until('closed', async () => await open() === null, 10);
    assert.equal((await agreed('popover')).saved.params.textSize, first);
    await start();
    await window.evaluate(requests({ refuse: true }));
    await window.evaluate(popover.type(second));
    await window.evaluate(popover.pressOutside);
    await sleep(500);
    assert.equal(await open(), String(second), 'the typing is still there');
    assert.equal((await project()).params.textSize, first);
    await window.evaluate(popover.pressOutside);
    await until('closed', async () => await open() === null, 10);
    assert.equal((await agreed('popover again')).saved.params.textSize, second);
  });
  await check('edits: Save does not say that the book is saved while the page keeps what was typed', async () => {
    const { ids } = await window.settled(), sheet = ids.indexOf('notebook');
    if (sheet < 0) return console.log('     (only the starter has such a story at a known place)');
    await window.select(sheet);
    const story = (await window.inspector('state')).contents.find(one => one.kind === 'markdown'), before = (await project()).params?.textSize;
    await window.inspector('selectContent', { id: story.id });
    const typed = Number(await until('the popover', () => window.evaluate(popover.open), 10)) - 1;
    // The page may ask more than once for one save.
    await window.evaluate(requests({ refuse: 'all' }));
    await window.evaluate(popover.type(typed));
    const save = async () => (await app.request({ cmd: 'save', book })).answer;
    assert.equal(await save(), 'cancelled');
    assert.equal((await project()).params?.textSize, before);
    assert.deepEqual((await app.document(book)).sheets, [], 'no second message');
    await window.evaluate(requests({}));
    assert.equal(await save(), 'saved');
    assert.equal((await project()).params?.textSize, typed);
    await agreed('saved after all');
  });
  await check('edits: a caption is saved with its photo, the first one switches the box on, and Undo takes both back', async () => {
    const photos = async () => JSON.parse(await readFile(join(folder, 'photos.json'), 'utf8'));
    // Of the starter, a sheet whose photos have the switch turned off.
    const { ids } = await window.settled();
    if (ids.includes('water')) await window.select(ids.indexOf('water'));
    const one = await window.findPhoto(), start = await photos(), before = await project();
    const type = async text => {
      if (await window.bar() !== 'crop') {
        await window.click(...one.place);
        await until('the photo is selected', async () => await window.bar() === 'crop', 10);
      }
      if (await window.evaluate(captionPanel.open) === null) await window.act('caption');
      await until('the caption panel', async () => await window.evaluate(captionPanel.open) !== null, 10);
      await window.evaluate(captionPanel.type(text));
    };
    const changed = async () => { const now = await photos(); return Object.keys(now).filter(id => (now[id].caption ?? null) !== (start[id].caption ?? null)); };
    const enter = () => window.evaluate(captionPanel.enter);
    await type('');
    const none = await edit('caption taken away', enter);
    assert.equal(none.undo, 'Caption updated');
    const [photo, ...others] = await changed();
    assert.deepEqual([others, (await photos())[photo].caption], [[], '']);
    assert.deepEqual(none.saved, before);
    await type('A first caption');
    const first = await edit('caption', enter);
    assert.equal((await photos())[photo].caption, 'A first caption');
    if (ids.includes('water')) assert.ok(JSON.stringify(sheetOf(first.saved, one.id)).includes('"caption":true'));
    await edit('undo of a caption', () => menu('undoBook:'));
    assert.deepEqual([await project(), (await photos())[photo].caption], [before, '']);
    // Typed and not entered yet.
    await type('A caption saved with the book');
    assert.equal((await app.request({ cmd: 'save', book })).answer, 'saved');
    assert.equal((await photos())[photo].caption, 'A caption saved with the book');
    await agreed('caption by Save');
  });
  await check('edits: another text is chosen for a story, and taken out', async () => {
    const { ids } = await window.settled(), sheet = ids.indexOf('notebook'), start = await project();
    if (sheet < 0) return console.log('     (only the starter has such a story at a known place)');
    await window.select(sheet);
    const story = (await window.inspector('state')).contents.find(one => one.kind === 'markdown');
    const choose = async label => {
      if (!await window.evaluate(`JSON.stringify(!!document.querySelector('.edit-popover .text-source-menu'))`)) await window.inspector('selectContent', { id: story.id });
      await until('the menu of the text', () => window.evaluate(`JSON.stringify(!!document.querySelector('.edit-popover .text-source-menu'))`), 10);
      const { place } = await window.chooses(() => window.evaluate(`(document.querySelector('.edit-popover .text-source-menu .action-menu-trigger').click(), 'true')`), label);
      assert.equal(place.length, 2, 'it opens at its button');
    };
    const texts = async () => Object.values(boxesOf(sheetOf((await agreed('text')).saved, 'notebook'))).map(one => one.text ?? null);
    const was = await texts(), other = Object.keys(start.texts).find(id => !was.includes(id));
    const names = await window.evaluate(`window.imageflow.currentProject().then(({ value }) => JSON.stringify(value.texts))`);
    const title = /^(?:title:|#+) (.*)$/m.exec(names[other])?.[1];
    await edit('text chosen', () => choose(title));
    const now = await texts();
    assert.equal(now.filter((text, at) => text !== was[at]).join(), other);
    assert.match((await state()).undo, / placed in /);
    await edit('undo of the text', () => menu('undoBook:'));
    assert.deepEqual(await texts(), was);
    await edit('text taken out', () => choose('Remove Text'));
    assert.match((await state()).undo, /^Text removed from /);
    assert.equal((await texts()).filter(Boolean).length, was.length - 1);
    await edit('undo of taking it out', () => menu('undoBook:'));
    assert.deepEqual(await project(), start);
  });
  await check('edits: new contents of a text are drawn and saved, Undo brings the old ones back, and an outdated edit is refused', async () => {
    const { ids } = await window.settled(), sheet = ids.indexOf('notebook'), start = await project();
    if (sheet < 0) return console.log('     (only the starter has such a story at a known place)');
    await window.select(sheet);
    const id = Object.values(boxesOf(sheetOf(start, 'notebook'))).find(one => one.text).text, place = start.texts[id], file = join(folder, place.path ?? place);
    const read = () => readFile(file, 'utf8'), before = await read();
    const drawn = words => until('the page has ' + words, async () => JSON.stringify(await window.evaluate(`window.imageflow.currentProject().then(({ value }) => JSON.stringify(value.texts))`)).includes(words), 30);
    const saved = async () => { assert.equal((await app.request({ cmd: 'save', book })).answer, 'saved'); return read(); };
    await edit('text written', () => tell({ cmd: 'writeText', id, text: before + '\nWritten in Swift.\n' }));
    assert.equal((await state()).undo, 'Text edited');
    assert.equal(await saved(), before + '\nWritten in Swift.\n');
    await drawn('Written in Swift.');
    assert.equal((await tell({ cmd: 'writeText', id, text: 'Late', stale: true })).written, false);
    assert.equal(await saved(), before + '\nWritten in Swift.\n');
    await edit('undo of the text written', () => menu('undoBook:'));
    assert.equal(await saved(), before);
    assert.deepEqual(await project(), start);
  });
  await check('edits: the menu of a photo on the page turns it, resets its crop and removes it, and that of a sheet is for its spread', async () => {
    const { sheet, id, place: [x, y] } = await window.findPhoto();
    await window.finishCrop();
    await window.settled();
    const start = await project(), was = JSON.stringify(sheetOf(start, id));
    const from = title => () => window.chooses(() => window.rightClick(x, y), title);
    const { menu: titles } = await from(null)();
    for (const title of ['Adjust Crop', 'Reset Crop', 'Rotate Left', 'Rotate Right', 'Flip Horizontally', 'Flip Vertically', 'Remove Photo']) assert.ok(titles.some(one => one.includes(title)), title + ' in ' + titles);
    // The page could do nothing with these here.
    for (const title of ['Choose Photo File…', 'Quick Look', 'Show in Assets']) assert.ok(!titles.some(one => one.includes(title)), title);
    assert.deepEqual(await project(), start, 'closed without a choice');
    const photosOf = book => boxesOf(sheetOf(book, id)), changed = after => Object.keys(photosOf(start)).filter(key => JSON.stringify(photosOf(after)[key]) !== JSON.stringify(photosOf(start)[key]));
    const turned = await edit('turned by the menu', from('Rotate Right'));
    const [box] = changed(turned.saved);
    assert.equal(changed(turned.saved).length, 1);
    assert.equal(photosOf(turned.saved)[box].rotation ?? 0, ((photosOf(start)[box].rotation ?? 0) + 90) % 360);
    await edit('undo of the turn', () => menu('undoBook:'));
    assert.equal(JSON.stringify(sheetOf(await project(), id)), was);
    const flipped = await edit('flipped by the menu', from('Flip Horizontally'));
    assert.notEqual(!!photosOf(flipped.saved)[box].mirror, !!photosOf(start)[box].mirror);
    await edit('undo of the flip', () => menu('undoBook:'));
    const removed = await edit('removed by the menu', from('Remove Photo'));
    assert.ok(!photosOf(removed.saved)[box]?.photo);
    assert.match(removed.undo, /^Photo removed from /);
    await edit('undo of the removal', () => menu('undoBook:'));
    assert.deepEqual(await project(), start);
    // Beside the photos: the sheet's own menu, whose commands are the window's.
    const beside = await window.find(async (sheet) => {
      await window.settled();
      for (const at of [[0.03, 0.03], [0.5, 0.05], [0.97, 0.97], [0.25, 0.5]]) {
        const { menu: titles } = await window.chooses(() => window.rightClick(...at), null);
        if (titles.includes('Duplicate Spread')) return { sheet, at };
      }
    });
    const copied = await edit('duplicated by the menu', () => window.chooses(() => window.rightClick(...beside.at), 'Duplicate Spread'));
    assert.equal(copied.saved.spreads.length, start.spreads.length + 1);
    assert.equal(copied.undo, 'Spread duplicated');
    await until('the copy is selected', async () => (await window.settled()).selection === beside.sheet + 1, 30);
    await edit('undo of the copy', () => menu('undoBook:'));
    assert.deepEqual(await project(), start);
  });
  await check('edits: a setting of a photo in its box is for that photo alone', async () => {
    const strip = await tell({ cmd: 'assets', op: 'state' }), photos = Object.keys(strip.photoPlaces);
    const selected = async () => (await window.inspector('state')).selectedPhoto;
    // By its row in the Inspector: no point of the page has to be found and clicked.
    const open = async row => {
      await window.inspector('selectContent', { id: row });
      return until('the photo in the Inspector', async () => { const now = await selected(); return now.loaded && now.active && now; }, 5).catch(() => undefined);
    };
    const one = await window.find(async (sheet, id) => {
      for (const { id: row } of (await window.inspector('state')).contents.filter(item => item.kind === 'photo' && item.value)) {
        const photo = await open(row), key = photo && photo.boxFieldKeys.find(key => typeof photo.values[key] === 'boolean');
        if (key) return { ...photo, id, row, key };
        if (photo) await window.act('done');
      }
    });
    const box = async () => { const sheet = sheetOf(await project(), one.id); return (one.page ? sheet.pages[one.page] : sheet).boxes[one.box]; };
    const set = (value, ...meanwhile) => window.inspector('setSelected', { key: one.key, value, meanwhile });
    const { title } = await project(), { refused } = await state();
    await set(!one.values[one.key], { op: 'set_title', title: title + ' meanwhile' });
    await until('set beside another edit', async () => (await box()).params?.[one.key] === !one.values[one.key], 10);
    await agreed('a setting of a photo');
    assert.equal((await project()).title, title + ' meanwhile');
    assert.equal((await state()).refused.count, refused.count);

    const again = await until('the photo again', async () => await open(one.row), 20), other = photos.find(photo => photo !== again.photoId);
    assert.equal(again.values[one.key], !one.values[one.key]);
    await set(one.values[one.key], { op: 'assign_source', kind: 'photo', spread: one.id, ...(one.page ? { page: one.page } : {}), box: one.box, source: other });
    await until('refused', async () => (await state()).refused.count === refused.count + 1, 10);
    assert.match((await state()).refused.words, /another photo/);
    await agreed('another photo');
    assert.deepEqual([(await box()).photo, (await box()).params[one.key]], [other, !one.values[one.key]]);
    await until('the Inspector shows the book', async () => { const now = await selected(); return !now.active || now.photoId === other && now.values[one.key] === !one.values[one.key]; }, 10);
    if ((await selected()).active) await window.act('done');
  });
  await check('edits: a photo is replaced in the Inspector, turned, removed, and swapped with another on the page, and Undo takes each back', async () => {
    const selected = async () => (await window.inspector('state')).selectedPhoto;
    const open = async row => {
      await window.inspector('selectContent', { id: row });
      return until('the photo in the Inspector', async () => { const now = await selected(); return now.loaded && now.active && now; }, 15);
    };
    const close = async () => { if (await window.bar() === 'crop') { await window.act('done'); await until('the crop is closed', async () => await window.bar() === 'none', 5); } };
    await window.settled();
    await close();
    const one = await window.find(async (sheet, id) => {
      const rows = (await window.inspector('state')).contents.filter(item => item.kind === 'photo' && item.value).map(item => item.id);
      return rows.length > 1 && { sheet, id, rows };
    });
    const before = await project(), was = boxesOf(sheetOf(before, one.id));
    /** What the edit changed on the sheet, box by box. Then it is taken back. */
    const changes = async (what, label, act) => {
      const after = await edit(what, act), now = boxesOf(sheetOf(after.saved, one.id));
      assert.match(after.undo, label);
      await close();
      await edit('undo of ' + what, () => menu('undoBook:'));
      assert.deepEqual(await project(), before);
      return Object.fromEntries(Object.keys(was).filter(id => JSON.stringify(now[id]) !== JSON.stringify(was[id])).map(id => [id, now[id]]));
    };
    const photo = await open(one.rows[0]), box = (photo.page ? photo.page + ':' : '') + photo.box;
    const other = Object.keys((await tell({ cmd: 'assets', op: 'state' })).photoPlaces).find(id => id !== photo.photoId);
    const replaced = await changes('another photo', / placed in /, async () => {
      await window.inspector('replacePhoto', { photo: other });
      await until('the section closes', async () => !(await selected()).active, 15);
    });
    assert.deepEqual([Object.keys(replaced), replaced[box].photo, replaced[box].params], [[box], other, was[box].params]);
    await open(one.rows[0]);
    const turned = await changes('turn', /^Photo rotated right$/, () => window.act('turn', { by: 90 }));
    assert.deepEqual([Object.keys(turned), turned[box].rotation], [[box], ((was[box].rotation ?? 0) + 90) % 360]);
    await open(one.rows[0]);
    const removed = await changes('photo removed', /^Photo removed from /, () => window.act('remove'));
    assert.deepEqual([Object.keys(removed), removed[box]?.photo], [[box], undefined]);

    // Where the two are, by the frame that is drawn around the selected one.
    const places = [];
    for (const row of one.rows.slice(0, 2)) {
      const { page, box } = await open(row);
      const [x, y] = await window.evaluate(`(() => { const at = document.querySelector('.crop-window').getBoundingClientRect(); return JSON.stringify([(at.x + at.width / 2) / innerWidth, (at.y + at.height / 2) / innerHeight]); })()`);
      places.push({ id: (page ? page + ':' : '') + box, x, y });
      await close();
    }
    const [from, to] = places;
    const swapped = await changes('swap of two photos', / swapped$/, () => window.drag(from, to));
    assert.deepEqual([swapped[from.id].photo, swapped[to.id].photo], [was[to.id].photo, was[from.id].photo]);
    assert.equal(Object.keys(swapped).length, 2);
  });
  await check('edits: a photo dropped from the strip', async () => {
    const one = await window.findDrop();
    const after = await edit('drop', async () => assert.equal((await window.drop(one)).dropped, true));
    assert.ok(JSON.stringify(sheetOf(after.saved, one.id)).includes(JSON.stringify(one.photo)));
    await until('the strip follows', async () => (await tell({ cmd: 'assets', op: 'state' })).photoPlaces[one.photo].includes(one.sheet), 15);
  });
  // Of a drag from the strip only what AppKit does between its two ends is left out (PointerTestControl): the tile writes the pasteboard, and the view under each point answers.
  const dragged = async (photo, { sheet, place }) => {
    const [x, y, width, height] = (await tell({ cmd: 'pointer', op: 'rect', sheet })).rect, at = [x + place[0] * width, y + place[1] * height];
    const drag = await tell({ cmd: 'pointer', op: 'dragAsset', asset: photo, path: [[at[0], at[1] + 30], at] });
    assert.ok(drag.dropped, 'taken: ' + JSON.stringify(drag));
  };
  const picture = async sheet => (await window.sidebar('state')).items[sheet];
  await check('edits: a photo dragged from the strip onto a box of the live sheet', async () => {
    const one = await window.findDrop(), before = await project(), drawn = await picture(one.sheet);
    const after = await edit('drag from the strip', () => dragged(one.photo, one));
    assert.ok(JSON.stringify(sheetOf(after.saved, one.id)).includes(JSON.stringify(one.photo)));
    await until('its preview is drawn again', async () => await picture(one.sheet) !== drawn, 20);
    await edit('undo of the drag', () => menu('undoBook:'));
    assert.deepEqual(await project(), before);
  });
  await check('edits: a photo dragged from the strip onto a sheet that is only a preview', async () => {
    const one = await window.findDrop(), { ids } = await window.settled(), before = await project();
    // Next to it, so that both are in view.
    await window.select(one.sheet + 1 < ids.length ? one.sheet + 1 : one.sheet - 1);
    await sleep(500);
    const drawn = await picture(one.sheet);
    const after = await edit('drag onto a preview', () => dragged(one.photo, one));
    assert.equal((await window.settled()).selection, one.sheet, 'the sheet is selected');
    assert.ok(JSON.stringify(sheetOf(after.saved, one.id)).includes(JSON.stringify(one.photo)));
    await until('its preview is drawn again', async () => await picture(one.sheet) !== drawn, 20);
    await edit('undo of the drag onto a preview', () => menu('undoBook:'));
    assert.deepEqual(await project(), before);
  });
  /** A point of the window: the middle of what the canvas shows of a place of a sheet, which is in parts of it. */
  const pointOf = async (sheet, { x, y, width, height }) => {
    const { rect } = await tell({ cmd: 'pointer', op: 'rect', sheet }), { canvas } = await tell({ cmd: 'pointer', op: 'canvas' });
    const [top, bottom] = [Math.max(rect[1] + y * rect[3], canvas[1]), Math.min(rect[1] + (y + height) * rect[3], canvas[1] + canvas[3])];
    assert.ok(bottom - top > 10, 'in view: ' + JSON.stringify([rect, canvas, y, height]));
    return [rect[0] + (x + width / 2) * rect[2], (top + bottom) / 2];
  };
  const near = (a, b) => a.length === b.length && a.every((one, at) => Math.abs(one - b[at]) < 0.002);
  const boxOf = (project, id, { page, id: box }) => boxesOf(sheetOf(project, id))[(page ? page + ':' : '') + box];
  /** Makes a sheet live with the next one in view, wherever the canvas was: a sheet that is partly in view is not scrolled to, so it comes from far away. */
  const together = async sheet => {
    const { ids } = await window.settled();
    for (const one of [sheet + 1 > ids.length / 2 ? 0 : ids.length - 1, sheet + 1, sheet]) {
      await window.select(one);
      await sleep(400);
    }
  };
  /** Two sheets next to each other with a filled photo box each, the first live and the second a preview that is in view. */
  const neighbours = async () => {
    await until('the previews', async () => !(await window.sidebar('state')).placeholders.length, 60);
    const { ids } = await window.settled(), book = await project();
    for (let sheet = 1; sheet + 1 < ids.length; sheet++) {
      const filled = async (at, live) => {
        const known = (await tell({ cmd: 'pointer', op: 'places', sheet: at })), places = live ? known.live : known.preview;
        // In front of nothing else: the middle of it is its own.
        return places?.find(one => one.kind === 'photo' && boxOf(book, ids[at], one)?.photo && !places.some(other => other !== one && other.kind !== 'markdown'
          && other.x < one.x + one.width / 2 && other.x + other.width > one.x + one.width / 2 && other.y < one.y + one.height / 2 && other.y + other.height > one.y + one.height / 2));
      };
      if (ids[sheet] === '.cover' || !await filled(sheet, false) && (await window.sidebar('state')).selection !== sheet || !await filled(sheet + 1, false)) continue;
      await together(sheet);
      const from = await filled(sheet, true), to = await filled(sheet + 1, false);
      if (from && to && boxOf(book, ids[sheet], from).photo !== boxOf(book, ids[sheet + 1], to).photo) return { sheet, ids, book, from, to };
    }
    throw new Error('no two such sheets');
  };
  await check('edits: files of the Finder dropped on a box, beside the boxes, on the sidebar and on the strip', async () => {
    const { sheet, ids, book, to } = await neighbours(), folder = join(work, 'dropped'), { default: sharp } = await import('sharp');
    await mkdir(folder, { recursive: true });
    const file = async (name, background) => { await sharp({ create: { width: 90, height: 60, channels: 3, background } }).toFile(join(folder, name)); return join(folder, name); };
    const files = [await file('one.jpg', '#a03010'), await file('two.png', '#1030a0')], text = join(folder, 'note.md'), other = join(folder, 'archive.zip');
    await writeFile(text, 'Dropped.\n');
    await writeFile(other, 'x');
    const photos = async () => Object.keys((await tell({ cmd: 'assets', op: 'state' })).photoPlaces).length, before = await photos();
    const drop = (files, ...path) => tell({ cmd: 'pointer', op: 'dragFiles', files, path });
    const on = await pointOf(sheet + 1, to);

    const placed = await edit('files on a box of a preview', async () => {
      const drag = await drop([text, ...files, other], on);
      assert.ok(drag.dropped, JSON.stringify(drag));
      assert.deepEqual([drag.outlines.at(-1).sheet, drag.counts.at(-1)], [sheet + 1, 3]);
      assert.ok(near(drag.outlines.at(-1).box, [to.x, to.y, to.width, to.height]), 'the box is outlined: ' + JSON.stringify(drag.outlines));
    });
    const taken = boxOf(placed.saved, ids[sheet + 1], to).photo;
    assert.ok(!JSON.stringify(book).includes(taken) && /^ph-/.test(taken), 'a new photo is in the box: ' + taken);
    assert.equal(placed.undo, 'Import assets');
    await until('all of them are in the strip', async () => await photos() === before + 2, 15);
    assert.equal(Object.keys(placed.saved.texts).length, Object.keys(book.texts).length + 1);
    await until('the sheet is live', async () => (await window.settled()).selection === sheet + 1, 10);
    await edit('undo of files on a box', () => menu('undoBook:'));
    assert.deepEqual(await project(), book, 'one step takes back the import and the placement');
    await until('the strip has them no more', async () => await photos() === before, 15);

    // Between two sheets: the live one is outlined by nothing.
    const [x, y, width, height] = (await tell({ cmd: 'pointer', op: 'rect', sheet })).rect, { canvas } = await tell({ cmd: 'pointer', op: 'canvas' });
    for (const [where, point, taker] of [['between two sheets', [x + width / 2, y + height + 6], 'CanvasScrollView'], ['on the sidebar', [60, 400], 'FileDropView'],
      ['on the strip', [canvas[0] + canvas[2] / 2, canvas[1] + canvas[3] + 90], 'AssetStripView']]) {
      const refused = await drop([other], point);
      assert.deepEqual([refused.dropped, refused.answers.at(-1), refused.outlines.at(-1)], [false, 0, null], 'a type that no book takes is refused ' + where);
      const after = await edit('files ' + where, async () => {
        const drag = await drop(files, point);
        assert.deepEqual([drag.dropped, drag.outlines.at(-1), drag.taker], [true, null, taker], where + ' ' + JSON.stringify(drag));
      });
      assert.deepEqual(after.saved.spreads, book.spreads, 'imported only');
      await until('they are in the strip', async () => await photos() === before + 2, 15);
      await edit('undo of files ' + where, () => menu('undoBook:'));
      await until('the strip has them no more', async () => await photos() === before, 15);
    }
  });
  await check('edits: a selection of the strip dropped on a sheet that is only a preview, and a tile outside it', async () => {
    const { sheet, ids, book, to } = await neighbours();
    const { displayedIDs } = await tell({ cmd: 'assets', op: 'state' }), here = boxOf(book, ids[sheet + 1], to).photo;
    const [first, second, third, alone] = displayedIDs.filter(id => id !== here), on = await pointOf(sheet + 1, to);
    const selected = [first, second, third], drag = asset => tell({ cmd: 'pointer', op: 'dragAsset', asset, selected, path: [on] });
    const after = await edit('a selection on a preview', async () => {
      // Any tile of the selection.
      const all = await drag(second);
      assert.ok(all.dropped, JSON.stringify(all));
      assert.ok(near(all.outlines.at(-1).box, [to.x, to.y, to.width, to.height]), JSON.stringify(all.outlines));
    });
    const was = boxesOf(sheetOf(book, ids[sheet + 1])), now = boxesOf(sheetOf(after.saved, ids[sheet + 1]));
    const changed = Object.keys(now).filter(id => now[id].photo !== was[id]?.photo);
    assert.equal(boxOf(after.saved, ids[sheet + 1], to).photo, first, 'the first is in the box under the pointer');
    assert.equal(after.undo, `Placed ${changed.length} of 3 assets`);
    assert.ok(changed.every(id => selected.includes(now[id].photo)));
    await edit('undo of a selection', () => menu('undoBook:'));
    assert.deepEqual(await project(), book);
    await window.select(sheet);
    await sleep(400);
    const one = await edit('a tile outside the selection', async () => assert.deepEqual((({ dropped, counts }) => [dropped, counts.at(-1)])(await drag(alone)), [true, 1]));
    assert.equal(boxOf(one.saved, ids[sheet + 1], to).photo, alone);
    assert.match(one.undo, / placed in /);
    await edit('undo of a tile outside the selection', () => menu('undoBook:'));
    assert.deepEqual(await project(), book);
    // Beside the boxes: only where there is an empty one is the sheet outlined.
    const free = (await tell({ cmd: 'pointer', op: 'rect', sheet: sheet + 1 })).rect;
    const beside = await tell({ cmd: 'pointer', op: 'dragAsset', asset: alone, selected: [], cancel: true, path: [[free[0] + free[2] / 2, free[1] - 6]] });
    assert.deepEqual([beside.answers.at(-1), beside.outlines.at(-1)], [0, null], 'between two sheets nothing takes a tile');
  });
  await check('edits: a photo dragged out of a box onto one of another sheet, and the canvas scrolls at its edge', async () => {
    const { sheet, ids, book, from, to } = await neighbours();
    const [here, there] = [boxOf(book, ids[sheet], from).photo, boxOf(book, ids[sheet + 1], to).photo];
    const content = { isPhoto: true, source: here, spread: ids[sheet], box: from.id, ...(from.page ? { page: from.page } : {}) };
    // The page begins, and says what it is about; the app then takes the drag from it. A session of the system needs a real pointer, and is left out.
    const [x0, y0] = [from.x + from.width / 2, from.y + from.height / 2], { number: untouched } = await state();
    for (const [mouse, x] of [['down', x0], ['drag', x0 + 0.03], ['drag', x0 + 0.05]]) await tell({ cmd: 'surface', mouse, x, y: y0 });
    const carried = await until('the page says what is dragged', async () => (await tell({ cmd: 'pointer', op: 'carried' })).content, 5);
    assert.deepEqual(plain(carried), content);
    await tell({ cmd: 'pointer', op: 'carried', end: true });
    await until('the page has ended its drag', async () => !(await tell({ cmd: 'pointer', op: 'carried' })).content && await window.evaluate(`JSON.stringify(!document.querySelector('.photo-move-ghost'))`), 5);
    await sleep(300);
    assert.equal((await state()).number, untouched, 'and changed nothing');
    const drag = (path, more) => tell({ cmd: 'pointer', op: 'dragContent', content, path, ...more });
    const own = await drag([await pointOf(sheet, from)]);
    assert.deepEqual([own.dropped, own.outlines.at(-1)], [false, null], 'its own box is no target');
    const swap = await edit('swap across sheets', async () => {
      const one = await drag([await pointOf(sheet + 1, to)]);
      assert.ok(one.dropped, JSON.stringify(one));
      assert.ok(near(one.outlines.at(-1).box, [to.x, to.y, to.width, to.height]));
    });
    assert.deepEqual([boxOf(swap.saved, ids[sheet], from).photo, boxOf(swap.saved, ids[sheet + 1], to).photo], [there, here]);
    assert.match(swap.undo, / swapped$/);
    await until('the other sheet is live', async () => (await window.settled()).selection === sheet + 1, 10);
    await edit('undo of the swap across sheets', () => menu('undoBook:'));
    assert.deepEqual(await project(), book);
    // Held at the lower edge the canvas scrolls; let go outside, nothing changes.
    await window.select(1);
    await sleep(400);
    const { number } = await state(), at = async () => (await tell({ cmd: 'pointer', op: 'rect', sheet: 1 })).rect, [x, top, width] = await at();
    const { canvas } = await tell({ cmd: 'pointer', op: 'canvas' });
    await drag(Array(12).fill([x + width / 2, canvas[1] + canvas[3] - 20]), { cancel: true });
    assert.ok((await at())[1] < top - 100, 'scrolled: ' + top + ' ' + (await at())[1]);
    assert.equal((await state()).number, number);
  });
  await check('edits: a sheet with empty boxes takes tiles beside them, and a photo moves into one of them', async () => {
    const { sheet, ids, book, from } = await neighbours();
    await edit('a spread is added', () => window.sidebar('add', { sheet }));
    const { ids: now } = await window.settled(), empty = sheet + 1, id = now[empty], places = async () => (await tell({ cmd: 'pointer', op: 'places', sheet: empty })).live ?? [];
    // A layout with a photo box, and room beside it if there is one.
    // On the page that has the photo box, if the sheet is shown as two.
    const gap = () => [0.01, 0.48, 0.52, 0.99].filter(x => live.some(one => one.kind === 'photo' && (!one.page || (one.page === 'left') === x < 0.5))).flatMap(x => [0.01, 0.05, 0.1, 0.2, 0.3].map(y => [x, y])).find(([x, y]) =>
      !live.some(one => one.kind !== 'markdown' && x >= one.x && x <= one.x + one.width && y >= one.y && y <= one.y + one.height));
    let steps = 1, live = await places();
    const { allowedChoices, current } = await window.layouts('state');
    for (const definition of [...allowedChoices].sort((a, b) => (a === 'opener') - (b === 'opener')).filter(one => one !== '__blank__' && one !== current)) {
      if (live.some(one => one.kind === 'photo') && gap()) break;
      await edit('layout ' + definition, () => window.layouts('switch', { definition }));
      steps += 1;
      await sleep(300);
      live = await places();
    }
    const box = live.find(one => one.kind === 'photo'), with_ = await project();
    assert.ok(box, 'a layout with a photo box');
    await together(sheet);
    await until('the preview of the new spread', async () => (await tell({ cmd: 'pointer', op: 'places', sheet: empty })).preview?.length && !(await window.sidebar('state')).placeholders.length, 20);
    await sleep(400);
    // A point of the sheet that no photo box has.
    const { rect } = await tell({ cmd: 'pointer', op: 'rect', sheet: empty }), beside = gap();
    const { displayedIDs: [photo] } = await tell({ cmd: 'assets', op: 'state' });
    if (beside) {
      const placed = await edit('a tile beside the boxes', async () => {
        const drag = await tell({ cmd: 'pointer', op: 'dragAsset', asset: photo, selected: [], path: [[rect[0] + beside[0] * rect[2], rect[1] + beside[1] * rect[3]]] });
        assert.deepEqual([drag.dropped, drag.outlines.at(-1)], [true, { sheet: empty, box: null }], 'the sheet is outlined: ' + JSON.stringify([drag, beside, live, sheetOf(with_, id)]));
      });
      assert.equal(Object.values(boxesOf(sheetOf(placed.saved, id))).filter(one => one.photo === photo).length, 1, 'in one of its boxes');
      await edit('undo of a tile beside the boxes', () => menu('undoBook:'));
      assert.deepEqual(await project(), with_);
      await together(sheet);
    } else console.log('     (the photo boxes of the new spread fill it)');
    const content = { isPhoto: true, source: boxOf(book, ids[sheet], from).photo, spread: ids[sheet], box: from.id, ...(from.page ? { page: from.page } : {}) };
    const moved = await edit('a photo into an empty box', async () => assert.ok((await tell({ cmd: 'pointer', op: 'dragContent', content, path: [await pointOf(empty, box)] })).dropped));
    assert.deepEqual([boxOf(moved.saved, id, box).photo, boxOf(moved.saved, ids[sheet], from)?.photo], [content.source, undefined]);
    assert.match(moved.undo, / moved to /);
    await edit('undo of the move', () => menu('undoBook:'));
    for (; steps; steps -= 1) await edit('undo of the new spread', () => menu('undoBook:'));
    assert.deepEqual(await project(), book);
  });
  await check('edits: zoomed in, where only a part of the sheet is painted, a photo lands in the box under the pointer', async () => {
    const { ids } = await window.settled(), sheet = ids.indexOf('frames'), surface = command => tell({ cmd: 'surface', ...command });
    if (sheet < 0) return console.log('     (only for the starter)');
    const start = await project(), was = boxesOf(sheetOf(start, 'frames'));
    const photo = Object.keys((await tell({ cmd: 'assets', op: 'state' })).photoPlaces).find(id => !Object.values(was).some(box => box.photo === id)) ?? was['left:ninth'].photo;
    const changed = after => { const now = boxesOf(sheetOf(after.saved, 'frames')); return Object.keys(now).filter(id => JSON.stringify(now[id]) !== JSON.stringify(was[id])).sort(); };
    await window.select(sheet);
    // The boxes of the page of nine, by what the page outlines under a drag: the parts of the sheet they take.
    const rects = await window.evaluate(`(async () => {
      const drag = window.__imageflowDrag, found = {};
      for (let x = 1; x < 24; x++) for (let y = 1; y < 24; y++) {
        drag.move('photo', ${JSON.stringify(photo)}, innerWidth * x / 48, innerHeight * y / 24);
        await new Promise(done => setTimeout(done, 5));
        const at = document.querySelector('.box-highlight')?.getBoundingClientRect();
        if (at) found[[at.x, at.y].map(Math.round)] = [at.x / innerWidth, at.y / innerHeight, at.width / innerWidth, at.height / innerHeight];
      }
      drag.cancel();
      return JSON.stringify(Object.values(found));
    })()`);
    assert.equal(rects.length, 9, 'nine boxes: ' + JSON.stringify(rects));
    rects.sort((a, b) => Math.abs(a[1] - b[1]) > 0.02 ? a[1] - b[1] : a[0] - b[0]);
    // On both sides of the gap between two boxes, which is in view at every zoom: a point that is mapped wrongly is in another one.
    const [middle, next] = [rects[4], rects[5]];
    const inMiddle = [middle[0] + middle[2] * 0.9, middle[1] + middle[3] / 2], inNext = [next[0] + next[2] * 0.1, next[1] + next[3] / 2];
    const taken = [];
    try {
      for (const zoom of [1, 3.6]) {
        if (zoom > 1) {
          await surface({ backing: 2, zoom, x: middle[0] + middle[2], y: middle[1] + middle[3] / 2 });
          const paint = await painted(surface), [width] = await window.evaluate('JSON.stringify([visualViewport.width])');
          assert.ok(paint.needed > 3 && width < 1100, 'a part is painted: ' + width + ' ' + JSON.stringify(paint));
        }
        const drop = await edit('drag at zoom ' + zoom, () => dragged(photo, { sheet, place: inMiddle }));
        const [box, ...more] = changed(drop);
        assert.deepEqual([more, boxesOf(sheetOf(drop.saved, 'frames'))[box]?.photo], [[], photo]);
        taken.push(box);
        await edit('undo at zoom ' + zoom, () => menu('undoBook:'));
        const [from, to] = [inMiddle, inNext].map(([x, y]) => ({ x, y }));
        const swap = await edit('swap at zoom ' + zoom, () => window.drag(from, to)), both = changed(swap);
        assert.ok(both.length === 2 && both.includes(box) && / swapped$/.test(swap.undo), both + ' ' + swap.undo);
        taken.push(both.join());
        await edit('undo of the swap at zoom ' + zoom, () => menu('undoBook:'));
        if (await window.bar() === 'crop') await window.act('done');
      }
    } finally {
      await surface({ backing: 0 });
      await tell({ cmd: 'zoom', op: 'fit' });
    }
    assert.deepEqual(taken.slice(2), taken.slice(0, 2), 'the same boxes as at fit zoom');
    assert.deepEqual(await project(), start);
  });
  await check('edits: a sheet chosen in the sidebar is scrolled to, near and far', async () => {
    const { ids } = await window.settled(), last = ids.length - 1;
    await until('the previews', async () => !(await window.sidebar('state')).placeholders.length, 60);
    // From the top, wherever the canvas was: a sheet that is partly in view is not scrolled to.
    for (const sheet of [last, 0, 1]) {
      await window.select(sheet);
      await sleep(500);
    }
    // The second is out of view after the first; from there to the end, and back.
    for (const sheet of [3, last, 1]) {
      await tell({ cmd: 'pointer', op: 'record' });
      await window.select(sheet);
      await sleep(300);
      const { samples, viewport } = await tell({ cmd: 'pointer', op: 'recorded' });
      const ys = samples.map(one => one[1]), way = ys.at(-1) - ys[0], moving = samples.filter(one => Math.abs(one[1] - ys[0]) > 1 && Math.abs(one[1] - ys.at(-1)) > 1);
      const steps = ys.slice(1).map((y, at) => (y - ys[at]) * Math.sign(way));
      assert.ok(Math.abs(way) > viewport / 4, 'it moved: ' + way);
      assert.ok(moving.length >= 8, 'positions on the way: ' + moving.length);
      const took = moving.at(-1)[0] - moving[0][0];
      assert.ok(took > 180 && took < 700, 'it took ' + took + ' ms');
      assert.ok(Math.min(...steps) >= -1, 'one direction');
      if (Math.abs(way) < viewport * 2) assert.ok(Math.max(...steps) < Math.abs(way) / 2, 'no jump: ' + Math.max(...steps));
      assert.ok(moving.every(one => one[2] !== sheet), 'the editor waits for the end');
      assert.equal(samples.at(-1)[3], samples[0][3], 'no sheet was drawn without a picture');
    }
  });
  await check('edits: a text still being typed in the Inspector is saved too', async () => {
    const one = await window.typeInInspector();
    assert.equal((await menu('saveDocument:')).done, true);
    await until('on disk', async () => JSON.stringify(sheetOf(await project(), one.id)).includes(JSON.stringify(one.value)), 5);
    await agreed('typed');
  });
  await check('edits: a setting of a photo in a photo set, and one of the book that the template marked on a photo', async () => {
    const path = join(folder, 'template/index.tsx'), template = await readFile(path, 'utf8');
    // No template of the repository has either.
    const marked = template.replace("box.photoSet('Photos', { max })", "box.photoSet('Photos', { max, parameters: { framed: p.boolean({ label: 'Framed', default: false }) } })")
      .replace('<ctx.PhotoBox id="hero" rect={ctx.geometry.page(\'bleed\')} />', '<ctx.PhotoBox id="hero" rect={ctx.geometry.page(\'bleed\')} {...ctx.edit(\'document.textSize\')} />');
    const { ids } = await window.settled(), sheet = ids.indexOf('coast'), single = ids.indexOf('arriving');
    if (sheet < 0 || marked === template) return console.log('     (only for the starter)');
    const start = await project();
    const other = async source => {
      const loaded = (await tell({ cmd: 'sidebar', op: 'state' })).revision;
      await writeFile(path, source);
      await until('the template is read', async () => { const now = await window.sidebar('state'); return now.ready && now.revision !== loaded; }, 60);
    };
    await other(marked);
    const selected = async () => (await window.inspector('state')).selectedPhoto;
    const open = async id => {
      await window.inspector('selectContent', { id });
      return until('the photo in the Inspector', async () => { const now = await selected(); return now.loaded && now.active && now; }, 15);
    };
    const contents = async () => (await window.inspector('state')).contents;
    await window.select(sheet);
    await edit('layout with a set', () => window.layouts('switch', { definition: 'dayByDay' }));
    const photos = Object.keys((await tell({ cmd: 'assets', op: 'state' })).photoPlaces).slice(0, 3);
    const filled = await edit('photos in the set', () => window.evaluate(`window.imageflow.hostEdits.request({ operations: ${JSON.stringify([{ op: 'add_set_items', spread: 'coast', box: 'days', sources: photos }])}, label: 'Photos added' }).then(() => 'true')`));
    const items = Object.keys(boxesOf(sheetOf(filled.saved, 'coast'))).filter(id => id.startsWith('days-'));
    assert.ok(items.length >= 3);
    const item = await until('a photo of the set', () => open(items[1]).catch(() => undefined), 20);
    assert.equal(item.box, items[1]);
    assert.deepEqual(item.boxFieldKeys, ['framed']);
    const framed = await edit('setting of a photo in a set', () => window.inspector('setSelected', { key: 'framed', value: true }));
    assert.equal(framed.undo, 'Framed updated');
    const boxes = boxesOf(sheetOf(framed.saved, 'coast'));
    assert.deepEqual(Object.entries(boxes).filter(([, box]) => box.params?.framed).map(([id]) => id), [item.box]);
    await edit('undo of it', () => menu('undoBook:'));
    assert.deepEqual(boxesOf(sheetOf(await project(), 'coast'))[item.box].params, undefined);
    await window.act('done');

    await window.select(single);
    await open((await contents()).find(one => one.kind === 'photo').id);
    await until('the marked setting', async () => (await selected()).attachedFieldKeys?.join() === 'textSize', 10);
    const size = (await project()).params?.textSize ?? 10;
    const sized = await edit('setting marked on a photo', () => window.inspector('setSelected', { path: 'document.textSize', value: size + 1 }));
    assert.equal(sized.saved.params.textSize, size + 1);
    await edit('undo of the marked one', () => menu('undoBook:'));
    if (await window.bar() === 'crop') await window.act('done');
    for (let left = 2; left; left -= 1) await edit('undo of the set', () => menu('undoBook:'));
    assert.deepEqual(await project(), start);
    await other(template);
  });
  await check('edits: a file that no book can take changes nothing', async () => {
    const before = await project(), { number } = await state();
    const { message } = await tell({ cmd: 'import', op: 'files', paths: [join(folder, 'photos.json')] });
    assert.match(message, /^No supported files were selected/);
    assert.equal((await state()).number, number);
    assert.deepEqual(await project(), before);
  });
  await check('edits: the check and the export are of the book with the last edit', async () => {
    const one = await window.findParameter();
    await window.inspector('set', { key: one.key, value: one.value });
    const path = join(work, 'export.pdf');
    await tell({ cmd: 'export', op: 'run', path });
    // A book of 40 spreads takes a minute.
    const done = await until('exported', async () => { const now = await tell({ cmd: 'export', op: 'state' }); return !now.exporting && now.outcome && now; }, 180);
    assert.match(done.outcome, /^saved:/);
    assert.ok((await stat(path)).size > 10000);
    assert.ok(JSON.stringify(sheetOf(await project(), one.id)).includes(JSON.stringify(one.value)));
    await tell({ cmd: 'check', op: 'run' });
    await agreed('check');
  });
  await check('edits: another program changes the book while it is open', async () => {
    const other = JSON.parse(await readFile(join(folder, 'project.json'), 'utf8')), { ids } = await state();
    other.title = 'From outside';
    await writeFile(join(folder, 'project.json'), JSON.stringify(other, null, 2) + '\n');
    await until('taken in', async () => (await page()).title === 'From outside', 20);
    await agreed('outside');
    const one = await window.findParameter();
    const after = await edit('parameter afterwards', () => window.inspector('set', { key: one.key, value: one.value }));
    assert.equal(after.saved.title, 'From outside');
    assert.deepEqual(after.ids, ids);
  });
  await check('edits: the page was never loaded again', async () => {
    assert.equal(await window.evaluate('JSON.stringify(window.__loaded ?? null)'), loaded);
    console.log('     ' + Object.entries(timings).map(([what, ms]) => `${what} ${ms} ms`).join(', '));
  });
  await check('edits: the book is renamed, and its photos are read at the new place', async () => {
    const elsewhere = join(folder, '..', 'Edits elsewhere.imageflow');
    await app.request({ cmd: 'move', book, path: elsewhere });
    [folder, book] = [elsewhere, 'Edits elsewhere'];
    await window.settled();
    await agreed('moved');
    // The sheets are drawn again of the new place, which the page hears of after that.
    const shown = await until('the page has the new place', async () => { const now = await window.evaluate(`window.imageflow.currentProject().then(({ value }) => JSON.stringify([value.folder, Object.values(value.sources).map(one => one.state)]))`); return now[0] === 'Edits elsewhere.imageflow' && now; }, 15);
    assert.ok(!shown[1].includes('missing'), JSON.stringify(shown));
    const one = await window.findParameter();
    await edit('parameter after the move', () => window.inspector('set', { key: one.key, value: one.value }));
  });
  await check('edits: closed right after an edit and opened again, the book is the same', async () => {
    const one = await window.findPhoto();
    await window.crop(one.place);
    const before = await project();
    await app.close(book);
    await app.gone(book);
    const saved = await project();
    assert.notDeepEqual(sheetOf(saved, one.id), sheetOf(before, one.id), 'the open crop is in the book');
    await app.open(folder);
    await app.page(book);
    await window.settled();
    assert.deepEqual((await agreed('opened again')).saved, saved);
  });
  const reopen = async () => {
    await app.close(book);
    await app.gone(book);
    const saved = await project();
    await app.open(folder);
    await app.page(book);
    await window.settled();
    return saved;
  };
  await check('edits: closed while a text of the Inspector is typed, the text is in the book', async () => {
    const one = await window.typeInInspector();
    assert.ok(JSON.stringify(sheetOf(await reopen(), one.id)).includes(JSON.stringify(one.value)));
  });
  await check('edits: closed while the page still has two drops to tell, both are in the book', async () => {
    const one = await window.findDrop(), { photoPlaces } = await tell({ cmd: 'assets', op: 'state' });
    const other = Object.keys(photoPlaces).find(photo => photo !== one.photo && !photoPlaces[photo].includes(one.sheet));
    const { number } = await state();
    // As while the template is read, or the app is busy.
    await window.evaluate(requests({ delay: 700 }));
    for (const photo of [one.photo, other]) assert.equal((await window.drop({ ...one, photo })).dropped, true);
    assert.equal((await state()).number, number, 'the app knows of neither');
    // The second is where the first was: what counts is the last one.
    assert.ok(JSON.stringify(sheetOf(await reopen(), one.id)).includes(JSON.stringify(other)));
  });
}

/** A book of one spread that loses it, as Electron's `EmptyBook` shows it, and starts again. `cover`: with the cover that stays. */
export async function checkEmptyBook({ app, copyOf, check, until }) {
  for (const cover of [false, true]) {
    await check('edits: the only spread is deleted ' + (cover ? 'and the cover stays' : 'and nothing is left') + ', Undo, and a new start', async () => {
      // The starter's format has a cover; the calendar's has none.
      const book = cover ? 'Covered' : 'Short', folder = await copyOf(book, ...cover ? [] : [resolve('sample/calendar')]), path = join(folder, 'project.json');
      const start = JSON.parse(await readFile(path, 'utf8'));
      if (cover) {
        // Among the opening spreads of this template is a pair of two blank pages.
        const template = join(folder, 'template/index.tsx'), source = await readFile(template, 'utf8'), changed = source.replace(/openingSpreads: \[\n\s*\{ layout: 'cover' \},/, '$& { pages: { left: {}, right: {} } },');
        assert.notEqual(changed, source);
        await writeFile(template, changed);
      }
      await writeFile(path, JSON.stringify({ ...start, spreads: start.spreads.slice(0, 1) }, null, 2) + '\n');
      await app.open(folder);
      await app.page(book);
      const window = windowOf(command => app.request({ cmd: 'window', book, command }), until);
      const state = () => app.request({ cmd: 'editing', book }), choices = async () => (await window.tell({ cmd: 'emptyBook' })).choices;
      const spreads = async () => JSON.parse(await readFile(path, 'utf8')).spreads;
      const { ids } = await window.settled(), sheet = ids.findIndex(id => id !== '.cover');
      assert.equal(ids.includes('.cover'), cover);
      assert.deepEqual(await choices(), []);
      const shows = (what, count) => until(what, async () => {
        const now = await state(), { unsaved } = await app.document(book);
        return now.ids.filter(id => id !== '.cover').length === count && now.isCurrent && now.dirty.length === 0 && !unsaved && (await choices()).length > 0 === (count === 0) && now;
      }, 40);
      const [first] = await spreads();
      await window.select(sheet);

      await window.sidebar('delete', { sheet });
      const gone = await shows('the book without spreads', 0);
      assert.equal(gone.undo, 'Spread deleted');
      assert.deepEqual([gone.ids, await spreads()], [cover ? ['.cover'] : [], []]);
      if (!cover) assert.deepEqual([(await window.layouts('state')).allowedChoices, (await window.inspector('state')).visibleFieldKeys], [[], []], 'the Inspector has nothing of the spread that went');
      const { text } = await window.tell({ cmd: 'emptyBook' });
      assert.equal(text, 'This book has no spreads yet');
      if (process.env.IMAGEFLOW_CHECK_PICTURES) await window.tell({ cmd: 'panels', op: 'snapshot', panel: 'window', path: join(process.env.IMAGEFLOW_CHECK_PICTURES, 'empty-' + book + '.png') });

      await app.request({ cmd: 'action', book, action: 'undoBook:' });
      const back = await shows('the spread again', 1);
      assert.deepEqual([back.ids, await spreads()], [ids, [first]]);
      await window.settled();

      await window.sidebar('delete', { sheet });
      await shows('empty again', 0);
      const [opening, layout] = await choices();
      assert.match(opening, /^Add the \d+ Opening Spreads$/);
      await window.tell({ cmd: 'emptyBook', press: layout });
      const one = await shows('one spread', 1);
      assert.equal(one.undo, 'Added ' + layout);
      assert.equal(one.ids[one.requested], (await spreads())[0].id, 'the new spread is selected');
      await window.settled();
      await app.request({ cmd: 'action', book, action: 'undoBook:' });
      await shows('empty after Undo', 0);

      await window.tell({ cmd: 'emptyBook', press: opening });
      const count = Number(opening.match(/\d+/)[0]), all = await shows('the opening spreads', count);
      assert.equal(all.undo, "Added the template's opening spreads");
      const saved = await spreads();
      assert.equal(saved.length, count);
      if (cover) assert.deepEqual([saved[1].split, Object.values(saved[1].pages).map(page => page.definition ?? 'blank')], [true, ['blank', 'blank']]);
      assert.equal(all.ids[all.requested], saved[0].id);
      await window.settled();
      await app.request({ cmd: 'action', book, action: 'undoBook:' });
      await shows('empty once more', 0);

      // Opened as it is, and the sidebar's New Spread.
      await app.close(book);
      await app.gone(book);
      await app.open(folder);
      await until('the choices', async () => (await choices().catch(() => [])).length, 60);
      await window.sidebar('add', { sheet: 0 });
      const added = await shows('the first layout', 1);
      assert.equal(added.undo, 'Added ' + layout);
      await window.settled();
      await app.close(book);
      await app.gone(book);
    });
  }
}
