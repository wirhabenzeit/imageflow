// The message channel between the editor page and the app (README, "The channel between the page and the app"), in the
// real app on a disposable starter book: the edit bar follows a selection made in the page, nothing done to a stuck page
// is lost, a drop shows in the strip although the page goes before it can say so, a request in flight when the page
// reloads or its renderer ends gets its error, and what template code sends from its frame is refused.
// Usage: npm run build && bash mac/build.sh && node mac/checks/page-channel.mjs [--webkit] [--measure]
// (opens a window; the Mac must be unlocked). --measure also prints round-trip times and the edit bar's delay.
import assert from 'node:assert/strict';
import { execFileSync, spawn } from 'node:child_process';
import { appendFile, mkdtemp, rm } from 'node:fs/promises';
import { loadavg, tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { createInterface } from 'node:readline';
import { setTimeout as sleep } from 'node:timers/promises';

const webkit = process.argv.includes('--webkit');
let child, dir, exited, pending, book;
async function launch() {
  dir = await mkdtemp(join(tmpdir(), 'imageflow-page-channel-'));
  pending = book = undefined;
  child = spawn(resolve(`.build/${webkit ? 'mac-webkit' : 'mac'}/ImageFlow.app/Contents/MacOS/ImageFlow`),
    ['--work', dir, '--document-service', '--node', process.execPath, '--service', resolve('mac/service/worker.mjs'),
      ...(webkit ? [] : ['--use-mock-keychain', '--disable-background-networking'])],
    { env: { ...process.env, IMAGEFLOW_TEST_CONTROL: '1', IMAGEFLOW_PREVIEW_CACHE: join(dir, 'cache') },
      stdio: ['pipe', 'ignore', 'pipe'], detached: true });
  exited = new Promise(done => child.once('exit', done));
  createInterface({ input: child.stderr }).on('line', line => {
    if (line.startsWith('TEST ')) return pending?.(JSON.parse(line.slice(5)));
    console.error(line);
    book ??= /^ImageFlow document service book: (.+)$/.exec(line)?.[1];
  });
}
async function end() {
  if (child?.exitCode === null) {
    try { process.kill(-child.pid, 'SIGKILL'); } catch { /* already gone */ }
  }
  await rm(dir, { recursive: true, force: true });
}
function request(command) {
  return new Promise((done, reject) => {
    const timer = setTimeout(() => reject(new Error('No reply to ' + JSON.stringify(command))), 30000);
    pending = result => {
      clearTimeout(timer);
      pending = undefined;
      if (result.error) reject(new Error(result.error));
      else done(result);
    };
    child.stdin.write(JSON.stringify(command) + '\n');
  });
}
const evaluate = async script => (await request({ cmd: 'eval', script })).result;
const page = (op, more) => request({ cmd: 'page', op, ...more });
const sidebar = (op, more) => request({ cmd: 'sidebar', op, ...more });
async function until(what, read, done, timeout = 60000) {
  const deadline = Date.now() + timeout;
  let value;
  do {
    value = await read();
    if (done(value)) return value;
    await sleep(100);
  } while (Date.now() < deadline);
  throw new Error(what + ' did not happen: ' + JSON.stringify(value));
}
const settled = (more = () => true) => until('The app settling', () => sidebar('state'),
  state => state.ready && state.rendered && state.aligned && more(state), 120000);
const live = spread => until('The live sheet', () => evaluate(
  `document.querySelector('iframe.canvas-live-frame[data-current][data-ready]')?.dataset.spread ?? ''`), value => value === spread);
const closeEditor = `String(window.__imageflowEditBar.action('done').ok)`;
/** Clicks the photo of the open sheet and returns the state with its crop editor open. */
async function heroClick() {
  await evaluate(`void window.__imageflowSelect({ type: 'photo', id: 'hero' })`);
  return await bar('crop');
}
const bar = kind => until('The edit bar showing ' + kind, () => page('state'), state => state.bar === kind);

/** Everything the page can send arrives, whatever its size, and what is too long does not leave. */
async function checkRequests() {
  const state = await until('The page connecting', () => page('state'), value => value.connected, 15000).catch(async error => {
    // Which half is missing: the function the engine installs, or the page's end of the channel.
    error.message += ' ' + await evaluate(`JSON.stringify([typeof window.__imageflowToApp, typeof window.webkit?.messageHandlers?.imageflow,
      typeof window.__imageflowChannel, window.__imageflowChannel?.connected])`);
    throw error;
  });
  assert.match(state.page, /^[0-9a-f]{32}$/);
  assert.equal((await page('ping')).length, 4);
  for (const length of [100_000, 1_000_000]) {
    assert.equal((await page('ping', { length })).length, length);
    assert.equal((await page('ping', { send: length })).length, length);
  }
  assert.equal((await page('ping', { send: 3_000_000 })).failed, 'too-large');
  assert.equal((await page('ping', { length: 3_000_000 })).failed, 'too-large');
  // The page asks the app: one request it answers, one of a kind that is only kept for the edit path.
  await evaluate(`(window.__asked = [], void window.__imageflowChannel.request('ping', { text: 'from the page “ü” 📷' }).then(r => __asked.push(r.text)),
    void window.__imageflowChannel.request('requestEdit', {}).catch(e => __asked.push(e.code)))`);
  assert.deepEqual(JSON.parse(await until('The app answering', () => evaluate('JSON.stringify(window.__asked)'), value => JSON.parse(value).length === 2)).sort(),
    ['from the page “ü” 📷', 'unknown-kind']);
  await page('note', { text: 'there and back' });
  await until('The note coming back', () => page('state'), value => value.note === 'there and back');
}

async function checkEditBar(ids) {
  const open = await heroClick();
  assert.equal(open.editing, true, 'the service is not told that the user edits');
  assert.equal(await evaluate(closeEditor), 'true');
  assert.equal((await bar('none')).editing, false);
  const other = ids.indexOf('headlands');
  await sidebar('select', { sheet: other });
  await settled(state => state.selection === other);
  await live('headlands');
  await heroClick();
  await evaluate(closeEditor);
  await bar('none');
}

const heroZoom = async id => Math.max(1, ...Object.values(JSON.parse(await evaluate(`window.imageflow.currentProject().then(({ value }) =>
  JSON.stringify(value.project.spreads.find(s => s.id === ${JSON.stringify(id)}).boxes.hero.crops ?? {}))`))).map(crop => crop.zoom));

/** What the user does while the page is stuck is done when it goes on: every step of a zoom, and the Done behind them. */
async function checkSlowPage() {
  const before = await heroZoom('headlands');
  await heroClick();
  await evaluate(`(setTimeout(() => { const end = Date.now() + 1500; while (Date.now() < end) { /* stuck */ } }, 0), true)`);
  await page('actions', { actions: [{ name: 'zoomStep', payload: { factor: 1.006, x: 400, y: 300 }, count: 100 }, { name: 'done' }] });
  await until('Done closing the crop editor', () => page('state'), state => state.bar === 'none', 10000);
  const wanted = before * 1.006 ** 100;
  const zoom = await until('The zoom being saved', () => heroZoom('headlands'), value => value > before, 10000);
  assert.ok(Math.abs(zoom - wanted) < 0.01, `zoomed to ${zoom} instead of ${wanted}`);
  // The page takes nothing else while it takes in its own save, and says "Crop updated" for a moment after.
  await sleep(1500);
}

/** Another sheet chosen right after zooming: the document service finishes the editor, and the zooms come first. */
async function checkZoomThenSheet(ids) {
  const show = async spread => {
    const sheet = ids.indexOf(spread);
    await sidebar('select', { sheet });
    await settled(state => state.selection === sheet);
    await live(spread);
  };
  for (const [factor, stuck] of [[1.006, 1500], [1 / 1.006, 0]]) {
    // WebKit does not lay out a window nobody sees (covered, or the Mac locked). The page then goes on with the places of
    // the sheet before, and a click on a sheet it comes back to lands on that one.
    if (factor < 1 && await evaluate('String(document.hidden)') === 'true') {
      console.log('The window is hidden: left out the zoom on a page that is not stuck');
      return;
    }
    await show('headlands');
    const before = await heroZoom('headlands');
    await heroClick();
    if (stuck) await evaluate(`(setTimeout(() => { const end = Date.now() + ${stuck}; while (Date.now() < end) { /* stuck */ } }, 0), true)`);
    await page('actions', { actions: [{ name: 'zoomStep', payload: { factor, x: 400, y: 300 }, count: 40 }] });
    await show('title');
    const wanted = before * factor ** 40, zoom = await heroZoom('headlands');
    assert.ok(Math.abs(zoom - wanted) < 0.01, `zoomed to ${zoom} instead of ${wanted} before the sheet changed`);
  }
}

/** A photo that is not on the sheet shown, and that sheet. */
async function photoElsewhere() {
  const { sheet, photoPlaces } = await request({ cmd: 'assets', op: 'peek' });
  return { sheet, id: Object.keys(photoPlaces).find(photo => !photoPlaces[photo].includes(sheet)) };
}

/** A page that takes a drop and says nothing, neither that it did nor that it saved: the strip still shows the place. */
async function checkDropWithoutAnswer() {
  const { sheet, id } = await photoElsewhere();
  await evaluate(`(() => { const channel = window.__imageflowChannel, event = channel.event, bridge = window.__imageflowDrag, drop = bridge.drop;
    channel.event = (kind, state) => { if (kind !== 'saved') event(kind, state); };
    bridge.drop = (...all) => { drop(...all); return new Promise(() => {}); };
    window.__restore = () => { channel.event = event; bridge.drop = drop; }; return true; })()`);
  const { dropped } = await request({ cmd: 'assets', op: 'drop', kind: 'photo', id, x: 0.5, y: 0.5 });
  assert.equal(dropped, false, 'the drop was answered');
  await until('The strip showing the drop nobody answered', async () => (await request({ cmd: 'assets', op: 'peek' })).photoPlaces[id],
    places => places.includes(sheet), 5000);
  await evaluate('(window.__restore(), true)');
  await settled();
}

/** A page that goes between saving a drop and saying so: the strip shows the new place all the same. */
async function checkDropBeforeReload() {
  const { sheet, id } = await photoElsewhere();
  const { page: old } = await page('state');
  await evaluate(`(() => { const channel = window.__imageflowChannel, event = channel.event;
    channel.event = (kind, state) => { if (kind === 'saved') location.reload(); else event(kind, state); }; return true; })()`);
  const { dropped } = await request({ cmd: 'assets', op: 'drop', kind: 'photo', id, x: 0.5, y: 0.5 });
  assert.equal(dropped, true, 'the editor refused the drop');
  await until('The new page connecting', () => page('state'), state => state.connected && state.page !== old);
  // `peek` reads nothing anew, unlike `state`.
  await until('The strip showing where the photo is now', async () => (await request({ cmd: 'assets', op: 'peek' })).photoPlaces[id],
    places => places.includes(sheet), 9000).catch(async error => {
    const { photoPlaces: read } = await request({ cmd: 'assets', op: 'state' }).then(() => sleep(1000)).then(() => request({ cmd: 'assets', op: 'peek' }));
    throw new Error(`${error.message}; ${id} on ${sheet}; read anew: ${read[id]}`);
  });
  await settled();
}

/** Template code that sends whatever the check hands it, from its own frame. */
const forger = `
{
  const page = globalThis as any;
  if (page.document && page.top !== page) page.addEventListener('message', (event: any) => {
    if (!event.data?.forge) return;
    const said: Record<string, unknown> = {};
    try { said.parent = typeof page.parent.__imageflowChannel; } catch (error) { said.parent = (error as Error).name; }
    said.binding = typeof page.__imageflowToApp;
    said.webkit = typeof page.webkit?.messageHandlers?.imageflow;
    for (const text of event.data.forge) try {
      if (page.__imageflowToApp) page.__imageflowToApp(text);
      else page.webkit?.messageHandlers?.imageflow?.postMessage(text);
    } catch (error) { said.error = String(error); }
    event.source.postMessage({ forged: said }, '*');
  });
}
`;

async function checkTemplateFrame() {
  const before = await settled();
  await appendFile(join(book, 'template/index.tsx'), forger);
  await settled(state => state.revision !== before.revision);
  const { page: name, refused, barVersion } = await page('state');
  // The strongest forgery there is: the page's own name and a number far ahead, neither of which a frame can learn.
  const message = (header, body) => JSON.stringify({ page: name, seq: 1e9, ...header }) + '\n' + JSON.stringify(body);
  const forge = [
    message({ type: 'event', kind: 'editBar' }, { kind: 'crop', version: 1e6, label: 'forged' }),
    message({ type: 'request', kind: 'ping', id: 77 }, { text: 'forged' }),
    message({ type: 'hello', nonce: 'guessed', version: 1 }, null),
    'x'.repeat(100_000),
  ];
  await evaluate(`(window.__forged = [], addEventListener('message', e => { if (e.data?.forged) __forged.push(e.data.forged); }), true)`);
  const ask = async () => {
    await evaluate('(__forged.length = 0, true)');
    const said = await until('The template answering', async () => {
      await evaluate(`(() => { for (const frame of document.querySelectorAll('iframe')) frame.contentWindow.postMessage({ forge: ${JSON.stringify(forge)} }, '*'); return true; })()`);
      await sleep(300);
      return JSON.parse(await evaluate('JSON.stringify(window.__forged)'));
    }, value => value.length > 0);
    for (const frame of said) assert.equal(frame.parent, 'SecurityError', 'a template frame reads the page\'s channel');
    return said;
  };
  const said = await ask();
  console.log('A template frame reaches', said[0]);
  // In CEF only the page has the function; WebKit gives its handler to every frame.
  if (!webkit) assert.ok(said.every(frame => frame.binding === 'undefined'), 'a template frame can call the app');
  // That is one barrier. The other is that the app listens to the page's own context alone: with the function in every
  // frame there is, a blank one of the page's own origin included, each text is refused.
  await evaluate(`(document.body.append(Object.assign(document.createElement('iframe'), { id: 'forger' })), true)`);
  await page('expose');
  let reached = 0;
  await until('A frame of the page getting the function', async () => {
    reached = Number(await evaluate(`(() => {
      const inside = document.getElementById('forger').contentWindow;
      const send = inside.__imageflowToApp ? text => inside.__imageflowToApp(text)
        : inside.webkit?.messageHandlers?.imageflow ? text => inside.webkit.messageHandlers.imageflow.postMessage(text) : undefined;
      if (send) ${JSON.stringify(forge)}.forEach(send);
      return String(send ? 1 : 0);
    })()`));
    return reached;
  }, value => value === 1, 5000);
  const exposed = await ask();
  console.log('With the function in every frame, a template frame reaches', exposed[0]);
  const callers = 1 + (exposed[0].binding === 'function' || exposed[0].webkit === 'object' ? 1 : 0);
  const after = await until('The app refusing the frames', () => page('state'), state => state.refused >= refused + callers * forge.length, 5000);
  await evaluate(`(document.getElementById('forger').remove(), true)`);
  assert.deepEqual([after.bar, after.page, after.connected], ['none', name, true]);
  assert.ok(after.barVersion < 1e6 && after.barVersion >= barVersion);
  // The page itself is still heard.
  assert.equal((await page('ping')).length, 4);
}

async function checkReload() {
  const { page: old } = await page('state');
  await page('hold', { waitMs: 30000 });
  assert.equal((await page('state')).held, 'waiting');
  await evaluate('(location.reload(), true)').catch(() => {});
  const gone = await until('The request in flight failing', () => page('state'), state => state.held !== 'waiting', 15000);
  assert.equal(gone.held, 'page-gone');
  const next = await until('The new page connecting', () => page('state'), state => state.connected && state.page !== old);
  assert.equal(next.bar, 'none');
  assert.equal((await page('ping')).page, next.page);
}

/** The app's renderers, by pid: the app started them, and this check started the app. */
function renderers() {
  return execFileSync('ps', ['-axww', '-o', 'pid=,ppid=,command=']).toString().split('\n').flatMap(line => {
    const match = /^\s*(\d+)\s+(\d+)\s+.*--type=renderer/.exec(line);
    return match && Number(match[2]) === child.pid ? [Number(match[1])] : [];
  });
}
async function checkCrash() {
  await page('hold', { waitMs: 30000 });
  for (const pid of renderers()) process.kill(pid, 'SIGKILL');
  const gone = await until('The request in flight failing', () => page('state'), state => state.held !== 'waiting', 15000);
  assert.equal(gone.held, 'page-gone');
  assert.equal(gone.connected, false);
}

async function measure(ids) {
  const stats = values => { const sorted = values.sort((a, b) => a - b); const at = q => Math.round(sorted[Math.floor((sorted.length - 1) * q)] * 100) / 100;
    return { median: at(0.5), p95: at(0.95), n: sorted.length }; };
  const load = () => loadavg().map(value => Math.round(value * 100) / 100).join(' ');
  for (const [name, options, count] of [['small', {}, 200], ['100 KB to the page and back', { send: 100_000 }, 40], ['100 KB answer', { length: 100_000 }, 40],
    ['1 MB to the page and back', { send: 1_000_000 }, 20], ['1 MB answer', { length: 1_000_000 }, 20]]) {
    const times = [];
    for (let i = 0; i < count; i++) times.push((await page('ping', options)).ms);
    console.log(JSON.stringify({ roundTrip: name, ms: stats(times), load: load() }));
  }
  const sheet = ids.indexOf('headlands');
  await sidebar('select', { sheet });
  await settled(state => state.selection === sheet);
  await live('headlands');
  await evaluate(`(() => { const bar = window.__imageflowEditBar, publish = bar.publish;
    bar.publish = (...all) => { window.__published ??= performance.timeOrigin + performance.now(); return publish(...all); }; return true; })()`);
  const delays = [];
  for (let i = 0; i < 20; i++) {
    await evaluate('(window.__published = undefined, true)');
    const { barAt } = await heroClick();
    delays.push(barAt - Number(await evaluate('String(window.__published)')));
    await evaluate(closeEditor);
    await bar('none');
    await sleep(50 + i * 13);
  }
  console.log(JSON.stringify({ editBarDelay: stats(delays), load: load() }));
}

/** The app with its starter book open in the editor; the sheets' ids. */
async function open() {
  await launch();
  await until('The editor opening', async () => book ? (await sidebar('state')).ready : false, Boolean, 120000);
  const { ids } = await settled();
  await live('title');
  return ids;
}

try {
  const ids = await open();
  await checkRequests();
  await checkEditBar(ids);
  await checkSlowPage();
  await checkDropWithoutAnswer();
  await checkDropBeforeReload();
  await checkTemplateFrame();
  await checkReload();
  await page('hold', { waitMs: 30000 });
  await request({ cmd: 'close' });
  assert.equal(await Promise.race([exited, sleep(30000, 'running')]), 0, 'the app did not quit with a request in flight');
  await end();
  // On an app of its own: in WebKit, a page that was reloaded in a window nobody sees takes no clicks.
  await checkZoomThenSheet(await open());
  if (process.argv.includes('--measure')) await measure(ids);
  if (!webkit) await checkCrash();
  console.log('Page channel check passed');
} finally {
  await end();
}
