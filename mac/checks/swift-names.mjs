// The part of swift-document.mjs about what the sheets are called: the page names them, for the whole book, with every edit.
import assert from 'node:assert/strict';
import { readFile, writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { windowOf } from './swift-document-edits.mjs';

/** Notes when the page tells names, which, and of which book. */
const listen = `(() => {
  if (!window.__named) {
    window.__named = [];
    const channel = window.__imageflowChannel, event = channel.event;
    channel.event = (kind, state) => {
      if (kind === 'names') window.__named.push({ ...state, at: Date.now() });
      return event.call(channel, kind, state);
    };
  }
  return JSON.stringify(window.__named);
})()`;

export async function checkNames({ app, copyOf, check, until }) {
  const windows = { Named: windowOf(command => app.request({ cmd: 'window', book: 'Named', command }), until) };
  const names = async book => { const { ids, labels } = await windows[book].sidebar('state'); return Object.fromEntries(ids.map((id, at) => [id, labels[at].name])); };
  const named = (book, what, test, seconds = 10) => {
    let last;
    return until(what, async () => test(last = await names(book)) && last, seconds).catch(error => { throw new Error(error.message + ' ' + JSON.stringify(last)); });
  };
  const undo = book => app.request({ cmd: 'action', book, action: 'undoBook:' });
  const followed = book => until('the book is drawn', async () => { const now = await app.request({ cmd: 'editing', book }); return now.isCurrent && !now.dirty.length; }, 40);
  const open = async (book, folder) => {
    await app.open(folder);
    await app.page(book);
    await windows[book].settled();
    await windows[book].evaluate(listen);
  };

  await check('panels: names: every sheet has one', async () => {
    await open('Named', await copyOf('Named'));
    await named('Named', 'the names', now => Object.values(now).every(Boolean));
  });
  await check('panels: names: a new heading renames its sheet, and Undo names it back', async () => {
    const book = 'Named', window = windows[book], { ids } = await window.settled(), times = [];
    await window.select(ids.indexOf('coast'));
    await followed(book);
    const before = await names(book);
    for (const heading of ['The shore', 'The bay', 'The cliffs']) {
      const asked = Date.now(), told = (await window.evaluate(listen)).length;
      times.push([]);
      await window.inspector('set', { key: 'heading', value: heading });
      const now = await named(book, heading, now => now.coast === heading);
      times.at(-1).push(Date.now() - asked);
      times.at(-1).push((await window.evaluate(listen))[told].at - asked);
      assert.deepEqual({ ...now, coast: before.coast }, before, 'the others keep theirs');
    }
    for (const heading of ['The bay', 'The shore', before.coast]) {
      await undo(book);
      await named(book, 'Undo: ' + heading, now => now.coast === heading);
    }
    console.log('     ms from the edit until the sidebar has the name, and until the page told it: ' + times.map(one => one.join(' and ')).join(', '));
    await followed(book);
    assert.deepEqual(await names(book), before);
  });

  await check('panels: names: edits in quick succession end with the last name', async () => {
    const book = 'Named', window = windows[book], told = (await window.evaluate(listen)).length;
    const texts = Array.from({ length: 12 }, (_, at) => 'Heading ' + (at + 1));
    for (const value of texts) await window.inspector('set', { key: 'heading', value });
    await named(book, 'the last one', now => now.coast === texts.at(-1));
    assert.ok((await window.evaluate(listen)).length - told <= texts.length);
    for (const _ of texts) await undo(book);
    await named(book, 'the first one', now => now.coast === 'The coast');
    await followed(book);
  });

  /** The names after an edit, once the page has named the sheets of the book it made: what it shows then is what the page told of that very book, not a name left over from another sheet. */
  const told = async (book, what, act) => {
    const { revision: before } = await app.request({ cmd: 'editing', book });
    await act();
    let last;
    return until(what, async () => {
      const { revision } = await app.request({ cmd: 'editing', book }), page = (await windows[book].evaluate(listen)).findLast(one => one.revision === revision), shown = await names(book);
      last = { before, revision, page: page?.names, shown };
      return revision !== before && page && Object.entries(shown).every(([id, name]) => id === '.cover' || page.names[id] === name) && Object.keys(page.names).every(id => id in shown) && shown;
    }).catch(error => { throw new Error(error.message + ' ' + JSON.stringify(last)); });
  };
  const added = (now, before) => { const [id, ...more] = Object.keys(now).filter(id => !(id in before)); assert.ok(id && !more.length, 'one sheet more'); return id; };
  const same = (book, before) => named(book, 'Undo', now => JSON.stringify(now) === JSON.stringify(before));

  await check('panels: names: a copy and a new sheet are named, each by what it holds itself, and Undo', async () => {
    const book = 'Named', window = windows[book], { ids } = await window.settled(), sheet = ids.indexOf('coast');
    await window.select(sheet);
    await followed(book);
    const before = await names(book);
    const copied = await told(book, 'the names with the copy', () => window.sidebar('duplicate', { sheet })), copy = added(copied, before);
    assert.deepEqual(copied, { ...before, [copy]: before.coast });
    await until('the settings of the copy', async () => (await window.inspector('state')).spreadId === copy);
    assert.deepEqual(await told(book, 'the names with the heading of the copy', () => window.inspector('set', { key: 'heading', value: 'The copy' })), { ...before, [copy]: 'The copy' });
    await undo(book);
    await named(book, 'Undo of the heading', now => now[copy] === before.coast);
    await undo(book);
    await same(book, before);
    const more = await told(book, 'the names with the new sheet', () => window.sidebar('add', { sheet })), fresh = added(more, before);
    // The heading a new chapter opener of this template starts with.
    assert.deepEqual(more, { ...before, [fresh]: 'Field notes' });
    await undo(book);
    await same(book, before);
    await followed(book);
    assert.deepEqual(await names(book), before, 'the names of before');
  });


  await check('panels: names: a sheet that the template fails to name keeps its name, and the others get theirs', async () => {
    const book = 'Failing', folder = await copyOf(book), index = join(folder, 'template/index.tsx'), code = await readFile(index, 'utf8');
    const at = code.indexOf("anchors: ({ params }) => [{ id: 'chapter'"), title = 'title: (ctx) => oneLine(ctx.params.heading) || undefined,', place = code.indexOf(title, at);
    assert.ok(at > 0 && place > at, 'the starter has a chapter opener');
    await writeFile(index, code.slice(0, place) + `title: (ctx) => {
        if (ctx.document.textSize === 12 && ctx.spread === 'coast') throw new Error('No name for this one');
        return oneLine(ctx.params.heading) + ' ' + ctx.document.textSize;
      },` + code.slice(place + title.length));
    windows[book] = windowOf(command => app.request({ cmd: 'window', book, command }), until);
    await open(book, folder);
    const before = await named(book, 'the names', now => / \d/.test(now.coast) && / \d/.test(now.weather));
    await windows[book].inspector('set', { key: 'textSize', value: 12, scope: 'document' });
    const after = await named(book, 'the other opener', now => now.weather.endsWith(' 12'));
    assert.equal(after.coast, before.coast);
    await undo(book);
    await named(book, 'Undo', now => JSON.stringify(now) === JSON.stringify(before), 30);
  });
}
