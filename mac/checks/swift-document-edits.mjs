// The part of swift-document.mjs that edits a book as a user does: the controls of the window and its page, each edit compared with what is on disk.
// It picks sheets, parameters and photos by itself, so that it runs with any book.
import assert from 'node:assert/strict';
import { mkdir, readFile, stat, writeFile } from 'node:fs/promises';
import { join, resolve } from 'node:path';
import { setTimeout as sleep } from 'node:timers/promises';
import { pageBook } from './document-app.mjs';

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
/** What a drag of a photo tells the page at a point of its window. */
const dragsOver = `const tell = (type, photo, x, y) => {
  const dataTransfer = new DataTransfer(), event = new DragEvent(type, { bubbles: true, cancelable: true, clientX: x, clientY: y, dataTransfer });
  dataTransfer.setData('application/x-imageflow-photo', photo);
  document.elementFromPoint(x, y)?.dispatchEvent(event);
  return event.defaultPrevented;
};`;
/** A place where the page takes a photo, by dragging it over the sheet. */
const dropPlace = id => `(async () => {
  ${dragsOver}
  const frame = document.querySelector('iframe.canvas-live-frame[data-current][data-ready]'), photo = ${JSON.stringify(id)};
  if (!frame) return 'null';
  const rect = frame.getBoundingClientRect();
  let found = null, x, y;
  for (let column = 1; !found && column < 10; column++) for (let row = 2; !found && row <= 8; row += 2) {
    [x, y] = [rect.left + rect.width * column / 10, rect.top + rect.height * row / 10];
    tell('dragover', photo, x, y);
    // Turns of the page's loop, not timers: a window behind a locked screen gets no frame.
    for (let turn = 0; turn < 8; turn++) await new Promise(done => { const { port1, port2 } = new MessageChannel(); port1.onmessage = done; port2.postMessage(0); });
    const box = document.querySelector('.box-highlight')?.getBoundingClientRect();
    if (box && box.width > 40 && box.height > 40) found = [(box.x + box.width / 2) / innerWidth, (box.y + box.height / 2) / innerHeight, box.height / innerHeight];
  }
  tell('dragleave', photo, x, y);
  return JSON.stringify(found);
})()`;
/** The same photo let go there. */
const letGo = (photo, [x, y]) => `(() => {
  ${dragsOver}
  const at = [${JSON.stringify(photo)}, ${x} * innerWidth, ${y} * innerHeight];
  return JSON.stringify(tell('dragover', ...at) && tell('drop', ...at));
})()`;

/** Without what the Electron app writes out and the rules leave away: an empty record, and the id a book gets when it is first saved. */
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
    /** A box for a photo as the app was told of it, for a page that takes no drag over it: its middle and its height. */
    async photoBox(sheet) {
      const box = ((await tell({ cmd: 'pointer', op: 'places', sheet })).live ?? []).find(({ kind, width, height }) => kind === 'photo' && width > 0.05 && height > 0.05);
      return box && [box.x + box.width / 2, box.y + box.height / 2, box.height];
    },
    /** A photo on a page, and where; `any` is the id of a photo to look with. */
    findPhoto: async () => {
      const [any] = Object.keys((await tell({ cmd: 'assets', op: 'state' })).photoPlaces);
      return window.find(async (sheet, id) => {
        if (!Object.values((await tell({ cmd: 'assets', op: 'state' })).photoPlaces).some(places => places.includes(sheet))) return undefined;
        const place = await evaluate(dropPlace(any)) ?? await window.photoBox(sheet);
        // The sheet may be scrolled: not every point of it can be clicked.
        for (const part of place ? [0, -0.3, 0.3] : []) {
          const point = [place[0], place[1] + part * place[2]];
          if (await window.opensCrop(point)) return { sheet, id, place: point };
        }
      });
    },
    bar: async () => (await tell({ cmd: 'page', op: 'state' })).bar,
    /** A click as the view gets it. */
    click: (x, y) => tell({ cmd: 'surface', click: true, x, y }),
    /** A press on the page, moved to another place and let go there. */
    async drag(from, to) {
      const middle = { x: (from.x + to.x) / 2, y: (from.y + to.y) / 2 };
      for (const [mouse, { x, y }] of [['down', from], ['drag', middle], ['drag', to], ['up', to]]) {
        // Let go once the page has drawn the photo under way, as any hand would.
        if (mouse === 'up') await until('the photo is under way', () => evaluate(`JSON.stringify(!!document.querySelector('.photo-move-ghost'))`), 5);
        await tell({ cmd: 'surface', mouse, x, y });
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
    /** In the page itself, as a photo dragged within it. */
    dropInPage: ({ photo, place }) => evaluate(letGo(photo, place)),
  };
  return window;
}

export async function checkEdits({ app, book, folder, check, until, work }) {
  const window = windowOf(command => app.request({ cmd: 'window', book, command }), until);
  const { tell } = window;
  const state = () => app.request({ cmd: 'editing', book });
  const project = async () => plain(JSON.parse(await readFile(join(folder, 'project.json'), 'utf8')));
  const sheetOf = (project, id) => project.spreads.find(one => one.id === id);
  const page = async () => plain(await window.evaluate(`${pageBook}.then(one => JSON.stringify(one.project))`));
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
    // What the page of the sheet alone shows of it. The version of the file's format is not told with a change, and the
    // cover that the format completes the book to is, though the file has none.
    const patched = plain(await window.evaluate(`JSON.stringify(window.__imageflowSheetTest?.shown()?.project ?? null)`));
    if (patched) {
      if (!saved.cover && patched.cover) { assert.deepEqual(Object.keys(patched.cover), ['definition'], 'a cover that is not on disk'); delete patched.cover; }
      assert.deepEqual({ ...patched, schemaVersion: saved.schemaVersion }, saved, 'the page shows the book that is on disk');
    }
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
  await check('edits: a text typed on the page, and Undo of the typing alone', async () => {
    // The heading of the starter's title page.
    const { ids } = await window.settled(), sheet = ids.indexOf('title');
    if (sheet < 0) return console.log('     (only the starter has a heading at a known place)');
    await window.select(sheet);
    await window.click(0.73, 0.83);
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
  await check('edits: what the edit bar is about is outlined on the sheet, whatever its kind, until the bar goes', async () => {
    const edited = async () => (await tell({ cmd: 'canvas' })).edited;
    const outlined = (what, at) => until(what + ' is outlined', async () => {
      const mark = await edited();
      return mark && (!at || mark[0] <= at[0] && mark[1] <= at[1] && mark[0] + mark[2] >= at[0] && mark[1] + mark[3] >= at[1]) && mark;
    }, 10);
    const done = async what => {
      await window.act('done');
      await until('the bar goes', async () => await window.bar() === 'none', 10);
      await until('nothing is outlined after ' + what, async () => await edited() === null, 5);
    };
    const { ids } = await window.settled();
    if (ids.includes('title')) {
      await window.select(ids.indexOf('title'));
      assert.equal(await edited(), null);
      await window.click(0.73, 0.83);
      await outlined('a text that is typed', [0.73, 0.83]);
      await done('typing');
    }
    const photo = await window.findPhoto();
    await window.click(...photo.place);
    const mark = await outlined('a photo', photo.place);
    // The page's own frame of it, whose outline is not drawn here.
    const frame = await window.evaluate(`(() => { const at = document.querySelector('.crop-window').getBoundingClientRect();
      const part = (from, to, size) => [Math.max(0, from / size), Math.min(1, to / size)], [x, right] = part(at.left, at.right, innerWidth), [y, bottom] = part(at.top, at.bottom, innerHeight);
      return JSON.stringify([x, y, right - x, bottom - y]); })()`);
    // A box on one page of a sheet of two ends at the fold, in the outline.
    for (const side of [0, 1, 3]) assert.ok(Math.abs(mark[side] - frame[side]) < 0.02 || side === 0 && Math.abs(mark[0] - 0.5) < 0.001, JSON.stringify({ mark, frame }));
    await done('a photo');
    // A box of text, from its row in the Inspector: it opens with its settings, not for typing.
    const text = await window.find(async (sheet, id) => {
      const row = (await window.inspector('state')).contents.find(item => item.kind === 'text' && item.value);
      return row && { sheet, id, row: row.id };
    }).catch(() => undefined);
    if (!text) return console.log('     (no box of text in this book)');
    await window.inspector('selectContent', { id: text.row });
    await outlined('a box of text');
    await done('a box of text');
  });
  await check('edits: another layout', async () => {
    const one = await window.findLayout(), before = await project();
    const after = await edit('layout', () => window.layouts('switch', { definition: one.definition }));
    assert.notDeepEqual(sheetOf(after.saved, one.id), sheetOf(before, one.id));
    assert.ok(JSON.stringify(sheetOf(after.saved, one.id)).includes(one.definition));
    await until('the picker follows', async () => (await window.layouts('state')).current === one.definition, 10);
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
  await check('edits: new contents of a text are drawn and saved, Undo brings the old ones back, and an outdated edit is refused', async () => {
    const { ids } = await window.settled(), sheet = ids.indexOf('notebook'), start = await project();
    if (sheet < 0) return console.log('     (only the starter has such a story at a known place)');
    await window.select(sheet);
    const id = Object.values(boxesOf(sheetOf(start, 'notebook'))).find(one => one.text).text, place = start.texts[id], file = join(folder, place.path ?? place);
    const read = () => readFile(file, 'utf8'), before = await read();
    const drawn = words => until('the page has ' + words, async () => JSON.stringify(await window.evaluate(`${pageBook}.then(value => JSON.stringify(value.texts))`)).includes(words), 30);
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
    const { id, place: [x, y] } = await window.findPhoto();
    await window.finishCrop();
    await window.settled();
    const start = await project(), was = JSON.stringify(sheetOf(start, id));
    const from = title => () => window.chooses(() => window.rightClick(x, y), title);
    const { menu: titles } = await from(null)();
    for (const title of ['Adjust Crop', 'Reset Crop', 'Rotate Left', 'Rotate Right', 'Flip Horizontally', 'Flip Vertically', 'Choose Photo File…', 'Quick Look', 'Show in Assets', 'Remove Photo']) assert.ok(titles.some(one => one.includes(title)), title + ' in ' + titles);
    assert.ok(!titles.some(one => /Show in (Lightroom|Photos)/.test(one)), 'the photo is a file: ' + titles);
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
    const beside = await window.find(async (sheet, id) => {
      await window.settled();
      for (const at of [[0.03, 0.03], [0.5, 0.05], [0.97, 0.97], [0.25, 0.5]]) {
        const { menu: titles } = await window.chooses(() => window.rightClick(...at), null);
        if (titles.includes('Duplicate Spread')) return { sheet, id, at, titles };
      }
    });
    const copied = await edit('duplicated by the menu', () => window.chooses(() => window.rightClick(...beside.at), 'Duplicate Spread'));
    assert.equal(copied.saved.spreads.length, start.spreads.length + 1);
    assert.equal(copied.undo, 'Spread duplicated');
    await until('the copy is selected', async () => (await window.settled()).selection === beside.sheet + 1, 30);
    await edit('undo of the copy', () => menu('undoBook:'));
    assert.deepEqual(await project(), start);
    // Another layout from the same menu: the app says what it changes, as for a choice in its Layouts panel.
    const other = beside.titles.map(title => /^Change Layout > ([^✓\[].*)$/.exec(title)?.[1]).find(Boolean);
    assert.ok(other, 'the menu offers another layout: ' + beside.titles.join());
    await until('the sheet again', async () => (await window.settled()).selection === beside.sheet, 30);
    const laidOut = await edit('another layout by the menu', () => window.chooses(() => window.rightClick(...beside.at), other));
    assert.notEqual(JSON.stringify(sheetOf(laidOut.saved, beside.id)), JSON.stringify(sheetOf(start, beside.id)));
    assert.ok(laidOut.undo.startsWith(other), laidOut.undo);
    await edit('undo of the layout', () => menu('undoBook:'));
    assert.deepEqual(await project(), start);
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
    await until('the page has ended its drag', async () => !(await tell({ cmd: 'pointer', op: 'carried' })).content && await window.evaluate(`JSON.stringify(!document.querySelector('.photo-move-ghost'))`), 15);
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
  await check('edits: a text still being typed in the Inspector is saved too', async () => {
    const one = await window.typeInInspector();
    assert.equal((await menu('saveDocument:')).done, true);
    await until('on disk', async () => JSON.stringify(sheetOf(await project(), one.id)).includes(JSON.stringify(one.value)), 5);
    await agreed('typed');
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
    const shown = await until('the page has the new place', async () => { const now = await window.evaluate(`${pageBook}.then(value => JSON.stringify([value.folder, Object.values(value.sources).map(one => one.state)]))`); return now[0] === 'Edits elsewhere.imageflow' && now; }, 15);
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
    for (const photo of [one.photo, other]) assert.equal(await window.dropInPage({ ...one, photo }), true);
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
