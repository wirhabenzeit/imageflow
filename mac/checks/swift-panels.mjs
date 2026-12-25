// The part of swift-document.mjs about the sidebar, the layout picker and the Inspector: the app computes them from the book and the declarations of its template, so they show an
// edit as soon as the book has it.
import assert from 'node:assert/strict';
import { readFile, writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { isDeepStrictEqual } from 'node:util';
import { windowOf } from './swift-document-edits.mjs';

/** A setting of every kind for the chapter opener, in a group and a group inside it, each with a condition. */
const parameters = `
        mode: p.enum({ label: 'Mode', default: 'plain', options: { plain: 'Plain', rich: 'Rich' }, description: 'About the mode' }),
        opened: p.date({ label: 'Opened', default: '2024-02-01', min: '2020-01-01', max: '2030-12-31' }),
        season: p.date({ label: 'Season', default: '2024-03-01', precision: 'month' }),
        track: p.file({ label: 'Track', accept: ['.gpx'] }),
        tint: p.color({ label: 'Tint', default: '#aa3322' }),
        steps: p.integer({ label: 'Steps', default: 2, min: 0, max: 9, unit: 'km' }),
        lined: p.boolean({ label: 'Lined', default: false }),
        stops: p.list({ label: 'Stops', max: 3, item: { name: p.string({ label: 'Name', default: '' }), days: p.integer({ label: 'Days', default: 1, min: 0, max: 9 }), colour: p.color({ label: 'Colour', default: '#336699' }) } }),
        unlisted: p.string({ label: 'Unlisted', default: '' }),`;
const controls = `
      controls: ['heading', 'eyebrow', 'mode', { group: 'Rich', description: 'Only for a rich opener', when: { mode: 'rich' }, controls: [
        'opened', 'season', { parameter: 'track', description: 'Below the control' }, 'tint', { group: 'Steps', when: { lined: true }, controls: ['steps'] }, 'lined', 'stops'] }],`;
const rich = ['mode', 'opened', 'season', 'track', 'tint', 'lined', 'stops'];

/**
 * The tiles of the layout picker come at once with the choice of a sheet: also while the previews of the other sheets are being drawn, and without waiting for a map.
 * The time is the app's own (`TileClock`), from the choice to the tiles on screen.
 */
async function checkTiles({ app, copyOf, check, until }) {
  // A hosted Mac takes several times as long; what the tiles must not wait for takes it longer still.
  const most = process.env.CI ? 6000 : 1500;
  await check('panels: the tiles of a sheet that is chosen come at once, a map later', async () => {
    const folder = await copyOf('Tiles'), manifest = join(folder, 'project.json'), project = JSON.parse(await readFile(manifest, 'utf8'));
    // No place that anything has drawn before.
    for (const [id, longitude] of [['headlands', 17.2], ['road', 18.9]]) project.spreads.splice(project.spreads.findIndex(one => one.id === id), 1, { id, definition: 'map', params: { longitude, latitude: 69.3, zoom: 8 }, boxes: {} });
    await writeFile(manifest, JSON.stringify(project, null, 2) + '\n');
    // Changed, it is not a template of ImageFlow's own, and is not trusted here: the maps fail, on any network.
    const index = join(folder, 'template/index.tsx');
    await writeFile(index, await readFile(index, 'utf8') + '\n// Changed.\n');
    await app.start(folder);
    await app.page('Tiles');
    const window = windowOf(command => app.request({ cmd: 'window', book: 'Tiles', command }), until), read = () => window.layouts('read');
    const { ids } = await window.settled(), isDrawing = () => !app.log.includes('Preview pass finished');
    const choose = async id => {
      const sheet = ids.indexOf(id);
      await window.sidebar('select', { sheet });
      const state = await until('the tiles of ' + id, async () => { const state = await read(); return state.clock?.sheet === sheet && state.clock.done && state; }, 60);
      assert.deepEqual([state.spreadId, state.renderedTileCount], [id, state.choiceCount]);
      return state.clock;
    };
    const first = await choose('road'), early = isDrawing();
    assert.ok(early, 'they do not wait for the previews of the whole book');
    assert.ok(!first.cached && first.milliseconds < most, 'the first sheet with a map: ' + JSON.stringify(first));
    const second = await choose('headlands');
    assert.ok(!second.cached && second.milliseconds < most, 'another sheet with a map: ' + JSON.stringify(second));
    await until('the tiles have what became of their maps', async () => !(await read()).owed, 60);
    // Until its own tiles are there, a sheet shows those of the last one, never grey ones.
    const last = await read(), sheet = ids.indexOf('coast'), seen = { earlier: 0, placeholder: [] };
    await window.sidebar('select', { sheet });
    const plain = (await until('the tiles of coast', async () => {
      const state = await read();
      if (state.spreadId === 'coast') for (const [id, look] of Object.entries(state.looks)) {
        if (look === 'earlier') seen.earlier++;
        if (look === 'placeholder' && last.choices.includes(id)) seen.placeholder.push(id);
      }
      return state.clock?.sheet === sheet && state.clock.done && state;
    }, 60, 10)).clock;
    assert.deepEqual(seen.placeholder, [], 'tiles went grey in between');
    if (!process.env.CI) assert.ok(seen.earlier, 'the tiles of the last sheet stayed until then');
    assert.ok(Object.values((await read()).looks).every(look => look === 'preview'));
    assert.ok(!plain.cached && plain.milliseconds < most, 'a sheet without a map: ' + JSON.stringify(plain));
    const again = await choose('headlands');
    assert.ok(again.cached && again.milliseconds < most, 'a sheet that was on show before: ' + JSON.stringify(again));
    console.log('     the tiles took ' + [first, second, plain, again].map(one => one.milliseconds + ' ms').join(', '));
    await window.settled();
  });
}

/**
 * A book that is opened again shows the previews of the last time at once, whatever edit came last, and draws none again. One that was changed meanwhile shows them too,
 * until each sheet is drawn again. The times are the app's own (`LaunchClock`).
 */
async function checkPreviews({ launch, copyOf, check, until }) {
  // Some twenty times what a Mac takes that is used for work, for a hosted one is slow.
  const most = process.env.CI ? 60_000 : 20_000;
  await check('panels: a book that is opened again shows its previews at once', async () => {
    const folder = await copyOf('Previews'), manifest = join(folder, 'project.json');
    const open = async () => {
      const app = launch();
      await app.start(folder);
      await app.page('Previews');
      const passes = () => app.log.match(/^Preview pass finished: .*/gm) ?? [];
      const drawn = count => until('the previews', () => passes().length >= count && passes().at(-1), 120);
      const at = step => Number(new RegExp('^Launch: ' + step + ' at (\\d+) ms', 'm').exec(app.log)?.[1]);
      const cached = () => /^Preview cache: (\d+) of (\d+) sheets cached, (\d+) as they were before/m.exec(app.log).slice(1).map(Number);
      await until('the live sheet', () => at('live sheet'), 60);
      // What the next launch finds is written after the last sheet is shown.
      const quit = async () => { await new Promise(done => setTimeout(done, 1500)); await app.request({ cmd: 'quit' }); await app.exited(); };
      return { app, drawn, at, cached, quit, window: windowOf(command => app.request({ cmd: 'window', book: 'Previews', command }), until) };
    };
    const first = await open(), { ids } = await first.window.settled();
    assert.match(await first.drawn(1), / 0 failures/);
    assert.ok(first.at('first preview') < most && first.at('live sheet') < most && first.at('previews') < 3 * most, first.app.log);
    await first.window.sidebar('delete', { sheet: ids.length - 2 });
    await first.drawn(2);
    const count = ids.length - 1;
    await first.quit();

    const second = await open();
    assert.match(await second.drawn(1), /all cached/);
    assert.deepEqual(second.cached(), [count, count, 0]);
    assert.ok(second.at('previews') < most && second.at('live sheet') < most, second.app.log);
    await second.quit();

    const project = JSON.parse(await readFile(manifest, 'utf8'));
    [project.spreads[1], project.spreads[2]] = [project.spreads[2], project.spreads[1]];
    await writeFile(manifest, JSON.stringify(project, null, 2) + '\n');
    const third = await open();
    assert.deepEqual(third.cached(), [0, count, count]);
    assert.match(await third.drawn(1), new RegExp(': ' + count + ' sheets, 0 failures'));
    console.log('     first preview, live sheet and all previews: ' + [first, second, third].map(one => ['first preview', 'live sheet', 'previews'].map(one.at).join(', ')).join('; ') + ' ms');
    await third.quit();
    const fourth = await open();
    assert.deepEqual(fourth.cached(), [count, count, 0]);
    await fourth.quit();
  });
}

export async function checkPanels({ app, launch, copyOf, check, until }) {
  const folder = await copyOf('Panels'), index = join(folder, 'template/index.tsx'), code = await readFile(index, 'utf8');
  const start = code.indexOf("label: 'Chapter opener',\n      parameters: {"), head = "label: 'Chapter opener',\n      parameters: {";
  assert.ok(start > 0, 'the starter has a chapter opener');
  const changed = code.slice(0, start) + "label: 'Chapter opener'," + controls + "\n      parameters: {" + parameters + code.slice(start + head.length);
  await writeFile(index, changed);

  const window = windowOf(command => app.request({ cmd: 'window', book: 'Panels', command }), until);
  const read = () => window.inspector('read'), picker = () => window.layouts('read');
  const saved = async () => JSON.parse(await readFile(join(folder, 'project.json'), 'utf8'));
  const set = (key, value, scope) => window.inspector('set', { key, value, scope });
  const inspector = (what, test) => until(what, async () => { const state = await read(); return test(state) && state; });
  const keys = state => state.visibleFieldKeys.join();
  let sheets;

  const other = launch();
  await checkTiles({ app: other, copyOf, check, until });
  // Not started when the step is left out.
  if (other.pid) {
    await other.request({ cmd: 'quit' });
    await other.exited();
  }
  await checkPreviews({ launch, copyOf, check, until });

  await check('panels: the settings that the page edits are left out, its texts are listed', async () => {
    await app.start(folder);
    await app.page('Panels');
    sheets = (await window.settled()).ids;
    await window.select(sheets.indexOf('coast'));
    const state = await inspector('the page tells what is marked', state => state.spreadId === 'coast' && !state.visibleFieldKeys.includes('heading'));
    assert.equal(keys(state), 'mode');
    assert.deepEqual([state.title, state.contentsTitle, state.held, state.notice], ['Spread settings', 'On this spread', false, null]);
    assert.deepEqual(state.contents.map(({ kind, label, value }) => [kind, label, value]).sort(), [['photo', 'Chapter photo', state.contents.find(one => one.kind === 'photo').value],
      ['text', 'Chapter label', 'Empty'], ['text', 'Heading', 'The coast']].sort());
    assert.deepEqual(state.fields.map(({ about, caption }) => [about, caption]), [['About the mode', null]]);
    assert.deepEqual(state.bookFields.map(one => one.path), ['theme', 'headingFont', 'textSize', 'spacing', 'showPageNumbers'].map(key => 'document.' + key));
  });

  await check('panels: an edit shows at once', async () => {
    await until('the tiles can be drawn', async () => (await picker()).drawable, 30);
    const before = await picker();
    await set('mode', 'rich');
    assert.equal(keys(await inspector('the group', state => state.values.mode === 'rich')), rich.join());
    await until('the picker', async () => { const state = await picker(); return state.previewKey !== before.previewKey && state; });
    await set('lined', true);
    const state = await inspector('the inner group', state => state.values.lined === true);
    assert.equal(keys(state), 'mode,opened,season,track,tint,steps,lined,stops');
    assert.equal(state.fields.find(one => one.path === 'track').caption, 'Below the control');
    await window.sidebar('undo');
    await window.sidebar('undo');
    await inspector('Undo', state => keys(state) === 'mode');
    assert.equal((await picker()).previewKey, before.previewKey, 'the same book has the same tiles');
    await until('the tiles can be drawn again', async () => (await picker()).drawable, 30);
  });

  await check('panels: a value of every kind is saved', async () => {
    const values = { mode: 'rich', lined: true, opened: '2025-06-30', season: '2025-07-01', tint: '#00aa11', steps: 7,
      stops: [{ id: 'one', name: 'Bern', days: 2, colour: '#112233' }, { id: 'two', name: 'Basel', days: 1, colour: '#336699' }] };
    for (const [key, value] of Object.entries(values)) {
      await set(key, value);
      await inspector(key, state => isDeepStrictEqual(state.values[key], value));
    }
    assert.equal((await app.request({ cmd: 'save', book: 'Panels' })).answer, 'saved');
    const own = await until('the file', async () => { const { params } = (await saved()).spreads.find(one => one.id === 'coast'); return params.stops && params; }, 30);
    assert.deepEqual({ ...own, heading: undefined }, { ...values, heading: undefined });
    await set('textSize', 12, 'document');
    await inspector('a setting of the book', state => state.documentValues.textSize === 12);
  });

  await check('panels: a value that the template does not allow is refused, and the form shows the book', async () => {
    const refused = async () => (await app.request({ cmd: 'editing', book: 'Panels' })).refused, { count } = await refused();
    await set('opened', '2035-01-01');
    await until('the refusal', async () => (await refused()).count === count + 1);
    assert.match((await refused()).words, /opened rejects this value/);
    await inspector('the date of the book', state => state.values.opened === '2025-06-30');
  });

  await check('panels: the axis of a family switches the layout of its page, whose settings follow', async () => {
    await window.select(sheets.indexOf('contents'));
    const [axis] = (await inspector('the left page', state => state.spreadId === 'contents' && state.axes.length)).axes;
    assert.deepEqual([axis.tag, axis.current, (await read()).title], ['style', 'bleed', 'Page settings']);
    const framed = axis.layouts.find(id => /framed/i.test(id));
    await window.inspector('family', { definition: framed });
    await inspector('the axis', state => state.axes[0].current === 'framed');
    assert.equal((await until('the picker', async () => { const state = await picker(); return state.current === framed && state; })).spreadId, 'contents');
    const state = await inspector('its settings', state => !state.held && state.visibleFieldKeys.includes('align'));
    assert.equal(state.notice, null);
  });

  await check('panels: the sidebar shows every edit of the sheets, and what did not change keeps its preview', async () => {
    const bar = () => window.sidebar('state'), undo = () => app.request({ cmd: 'action', book: 'Panels', action: 'undoBook:' });
    const drawn = async () => {
      let last;
      try {
        return await until('every sheet has a preview', async () => {
          const { isCurrent, dirty } = await app.request({ cmd: 'editing', book: 'Panels' }), state = await bar();
          const { placeholders, ready, selection, opening, status } = state;
          last = { isCurrent, dirty, placeholders, ready, selection, opening, status };
          return isCurrent && !dirty.length && !placeholders.length && ready && state;
        }, 25);
      } catch (error) { throw new Error(error.message + ' ' + JSON.stringify(last)); }
    };
    /** What the list says, without the pictures. */
    const listed = ({ ids, labels, movable, swappable, actions, layouts, book }) => ({ ids, labels, movable, swappable, actions, layouts, book });
    const pictures = state => Object.fromEntries(state.ids.map((id, index) => [id, state.items[index]]));
    /** One edit and its Undo: the list at once, with a placeholder only for `added`, which may be one that came back. */
    const step = async (what, sheet, act, shows) => {
      await window.select(sheet);
      const before = await drawn(), live = before.ids[sheet];
      await act();
      let last;
      const after = await until(what, async () => { last = await bar(); return shows(last, before) && last; }, 5)
        .catch(async error => { throw new Error(error.message + ' ' + JSON.stringify([last.ids, last.labels, last.selection, last.status])); });
      const added = after.ids.filter(id => !before.ids.includes(id)), gone = before.ids.filter(id => !after.ids.includes(id));
      const kept = (state, others) => {
        assert.deepEqual(state.placeholders, others, what);
        // The live sheet leaves its picture as it leaves the page.
        for (const id of state.ids) if (id !== live && pictures(before)[id] && !others.includes(id)) assert.equal(pictures(state)[id], pictures(before)[id], what + ': ' + id);
      };
      kept(after, added);
      await undo();
      const back = await until('undo of ' + what, async () => { const now = await bar(); return isDeepStrictEqual(listed(now), listed(before)) && now; }, 5)
        .catch(async () => { assert.deepEqual(listed(await bar()), listed(before)); });
      kept(back, gone);
      assert.deepEqual(listed(await drawn()), listed(before), 'the list of before');
    };
    const { ids, movable, swappable, layouts, labels } = await drawn(), sheet = ids.indexOf('coast');
    // The page names a copy as well. Before that it has the label of its layout, for a moment that this may miss (swift-names.mjs).
    const count = delta => (now, before) => now.ids.length === before.ids.length + delta && now.book.spreads === before.book.spreads + delta && now.book.pages === before.book.pages + 2 * delta;
    await step('add', sheet, () => window.sidebar('add', { sheet }), (now, before) => count(1)(now, before) && now.selection === sheet + 1);
    await step('duplicate', sheet, () => window.sidebar('duplicate', { sheet }), (now, before) => count(1)(now, before) && now.labels[sheet + 1].name === labels[sheet].name);
    await step('delete', sheet, () => window.sidebar('delete', { sheet }), (now, before) => count(-1)(now, before) && !now.ids.includes('coast'));
    const from = movable.findIndex((can, index) => can && movable[index + 1]);
    await step('move', from, () => window.sidebar('move', { sheet: from, target: from + 1 }),
      now => now.ids[from + 1] === ids[from] && now.selection === from + 1 && now.labels[from].pages === labels[from].pages);
    const pair = swappable.findIndex(Boolean);
    await step('swap', pair, () => window.sidebar('swap', { sheet: pair }), now => now.labels[pair].name === labels[pair].name.split(' / ').reverse().join(' / ') && now.layouts[pair].current !== layouts[pair].current);
    const other = layouts[sheet].choices.find(one => one.id === 'panorama');
    await step('Change Layout', sheet, () => window.sidebar('menu', { sheet, choose: other.label }), now => now.layouts[sheet].current === other.id && now.labels[sheet].name === other.label);
    const { settingsFormat } = await bar(), covered = ids[0] === '.cover', format = settingsFormat.ids.find(id => id !== settingsFormat.selected);
    await step(covered ? 'without the cover' : 'with a cover', sheet, () => window.sidebar('settings', { format }), now => (now.ids[0] === '.cover') !== covered && now.book.cover === (covered ? 'none' : 'laid-out'));
  });

  await check('panels: a sheet that is new opens once it is drawn, and another one can be chosen before', async () => {
    const { ids } = await window.settled(), sheet = ids.indexOf('coast');
    await window.select(sheet);
    await window.sidebar('add', { sheet });
    const state = await until('the new sheet', async () => { const now = await window.sidebar('state'); return now.ids.length === ids.length + 1 && now; }, 5);
    assert.deepEqual([state.selection, state.ready], [sheet + 1, false]);
    await window.sidebar('select', { sheet: 1 });
    await window.sidebar('select', { sheet: sheet + 1 });
    assert.equal((await window.settled()).selection, sheet + 1);
    await app.request({ cmd: 'action', book: 'Panels', action: 'undoBook:' });
    await until('undone', async () => (await window.settled()).ids.length === ids.length, 30);
  });

  await check('panels: the picker’s tiles are drawn', async () => {
    await window.layouts('state');
    const state = await until('the tiles', async () => { const state = await picker(); return state.renderedTileCount > 0 && state.renderedTileCount === state.choiceCount && state; }, 60);
    assert.ok(state.allowedChoices.includes('__blank__') && state.allowedChoices.length < state.choiceCount + 1);
  });

  await check('panels: a change of the template shows without a change of the book', async () => {
    await window.select(sheets.indexOf('coast'));
    await writeFile(index, changed.replace("label: 'Steps', default: 2", "label: 'Strides', default: 2"));
    await until('the new name', async () => (await read()).fields.some(one => one.label === 'Strides'), 60);
    // The changed template asks for its map sites again. The app does not quit before that is answered.
    await until('the question', async () => (await app.state()).documents.some(one => one.sheets.some(sheet => sheet.buttons.includes('Not Now'))), 60);
    await app.document('Panels');
  });
}
