// The part of swift-document.mjs about what the sheets are called: the page names them, for the whole book, with every edit. The names are compared with those of a window whose
// book the document service edits, which reads them itself. The service is stopped (SIGSTOP) while an edit renames a sheet: the name cannot have come from it.
// IMAGEFLOW_NAMES=PATH writes the names of the three samples there, for a comparison with another app.
import assert from 'node:assert/strict';
import { readFile, writeFile } from 'node:fs/promises';
import { join, resolve } from 'node:path';
import { windowOf } from './swift-document-edits.mjs';

/** Notes when the page tells names, and of which book. */
const listen = `(() => {
  if (!window.__named) {
    window.__named = [];
    const channel = window.__imageflowChannel, event = channel.event;
    channel.event = (kind, state) => {
      if (kind === 'names') window.__named.push({ revision: state.revision, at: Date.now() });
      return event.call(channel, kind, state);
    };
  }
  return JSON.stringify(window.__named);
})()`;

export async function checkNames({ app, launch, copyOf, check, until }) {
  const books = { starter: 'Named', calendar: 'Months', typography: 'Types' }, found = {};
  const windows = Object.fromEntries(Object.values(books).map(book => [book, windowOf(command => app.request({ cmd: 'window', book, command }), until)]));
  const names = async book => { const { ids, labels } = await windows[book].sidebar('state'); return Object.fromEntries(ids.map((id, at) => [id, labels[at].name])); };
  const named = (book, what, test, seconds = 10) => {
    let last;
    return until(what, async () => test(last = await names(book)) && last, seconds).catch(error => { throw new Error(error.message + ' ' + JSON.stringify(last)); });
  };
  const alone = async (book, body) => {
    const { pid } = await windows[book].tell({ cmd: 'service' });
    process.kill(pid, 'SIGSTOP');
    try { return await body(); } finally { process.kill(pid, 'SIGCONT'); }
  };
  const undo = book => app.request({ cmd: 'action', book, action: 'undoBook:' });
  const followed = book => until('the service has followed', async () => { const now = await app.request({ cmd: 'editing', book }); return now.isCurrent && !now.dirty.length; }, 40);
  const open = async (book, folder) => {
    await app.open(folder);
    await app.page(book);
    await windows[book].settled();
    await windows[book].evaluate(listen);
  };

  // All three windows of the service at once: each takes some seconds to open.
  const read = async (sample, book) => {
    const other = launch(await copyOf(book + ' of the service', resolve('sample', sample)));
    await other.start();
    const state = await until('the window of the service', async () => { const now = await other.request({ cmd: 'sidebar', op: 'state' }).catch(() => undefined); return now?.ready && now; }, 60);
    await other.stop();
    return Object.fromEntries(state.ids.map((id, at) => [id, state.labels[at].name]));
  };
  const services = Object.fromEntries(Object.entries(books).map(([sample, book]) => [sample, read(sample, book)]));
  await Promise.allSettled(Object.values(services));
  for (const [sample, book] of Object.entries(books)) {
    await check('panels: names of ' + sample + ': the same as in a window of the document service', async () => {
      const expected = await services[sample], folder = await copyOf(book, resolve('sample', sample));
      await open(book, folder);
      found[sample] = await named(book, 'the names', now => JSON.stringify(now) === JSON.stringify(expected))
        .catch(async () => { assert.deepEqual(await names(book), expected); });
      if (process.env.IMAGEFLOW_NAMES) await writeFile(process.env.IMAGEFLOW_NAMES, JSON.stringify(found, null, 2) + '\n');
    });
  }

  await check('panels: names: a new heading renames its sheet without the document service, and Undo names it back', async () => {
    const book = books.starter, window = windows[book], { ids } = await window.settled(), times = [];
    await window.select(ids.indexOf('coast'));
    await followed(book);
    const before = await names(book);
    await alone(book, async () => {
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
    });
    console.log('     ms from the edit until the sidebar has the name, and until the page told it: ' + times.map(one => one.join(' and ')).join(', '));
    await followed(book);
    assert.deepEqual(await names(book), before);
  });

  await check('panels: names: edits in quick succession end with the last name', async () => {
    const book = books.starter, window = windows[book], told = (await window.evaluate(listen)).length;
    const texts = Array.from({ length: 12 }, (_, at) => 'Heading ' + (at + 1));
    for (const value of texts) await window.inspector('set', { key: 'heading', value });
    await named(book, 'the last one', now => now.coast === texts.at(-1));
    assert.ok((await window.evaluate(listen)).length - told <= texts.length);
    for (const _ of texts) await undo(book);
    await named(book, 'the first one', now => now.coast === 'The coast');
    await followed(book);
  });

  await check('panels: names: a copy gets the name of its sheet', async () => {
    const book = books.starter, window = windows[book], { ids } = await window.settled(), sheet = ids.indexOf('coast');
    await window.sidebar('duplicate', { sheet });
    await until('the copy is called the same', async () => { const { ids: now, labels } = await window.sidebar('state'); return now.length === ids.length + 1 && labels[sheet + 1].name === 'The coast'; }, 40);
    await window.settled();
    await undo(book);
    await until('undone', async () => (await window.settled()).ids.length === ids.length, 40);
    await followed(book);
  });

  await check('panels: names: sheets that are not on show are named too: another language, and a month that moves', async () => {
    const book = books.calendar, window = windows[book], before = await names(book), { ids } = await window.settled();
    await window.select(ids.indexOf('jan'));
    await followed(book);
    await alone(book, async () => {
      await window.inspector('set', { key: 'language', value: 'de', scope: 'document' });
      const german = await named(book, 'German months', now => now.dec === 'Dezember 2027');
      assert.deepEqual([german.jan, german.mar, german.oct], ['Januar 2027', 'März 2027', 'Oktober 2027']);
      await undo(book);
      await named(book, 'English months', now => JSON.stringify(now) === JSON.stringify(before));
      const from = ids.indexOf('may');
      await window.sidebar('move', { sheet: from, target: from + 1 });
      await named(book, 'the months in their order', now => now.jun === 'May 2027' && now.may === 'June 2027');
      await undo(book);
      await named(book, 'the months as they were', now => JSON.stringify(now) === JSON.stringify(before));
    });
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
