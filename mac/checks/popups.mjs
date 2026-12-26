// Run by node mac/checks/input.mjs next to checkSurface, on the disposable starter cover with the CEF editor.
// Covers cursors, the native context menu, <select> dropdowns (paint, click, wheel, dismissal, zoom) and mouse buttons.
import assert from 'node:assert/strict';
import { setTimeout as sleep } from 'node:timers/promises';

const MENU_ID_PASTE = 114;
const MENU_ID_SELECT_ALL = 117;

export async function checkPopups(request) {
  const evaluate = async script => JSON.parse((await request({ cmd: 'eval', script: 'JSON.stringify(' + script + ')' })).result ?? 'null');
  const surface = args => request({ cmd: 'surface', ...args });
  const state = async () => JSON.parse((await surface({ popups: true })).popups);
  const until = async (label, read, ok = Boolean, timeout = 5000) => {
    const deadline = Date.now() + timeout;
    let value;
    do {
      value = await read();
      if (ok(value)) return value;
      await sleep(60);
    } while (Date.now() < deadline);
    assert.fail(`${label}: ${JSON.stringify(value)}`);
  };
  const [width, height] = await evaluate(`[innerWidth, innerHeight]`);
  const startZoom = (await surface()).zoom;
  const at = (px, py) => ({ x: px / width, y: py / height });
  const center = async id => evaluate(`(() => {
    const r = document.getElementById(${JSON.stringify(id)}).getBoundingClientRect();
    return [r.x + r.width / 2, r.y + r.height / 2, r.x, r.y, r.width, r.height];
  })()`);

  // A column of probes down the left edge, each with its own cursor.
  const cursors = [['pointer', 'hand'], ['text', 'ibeam'], ['crosshair', 'cross'], ['nwse-resize', 'northwest-southeast-resize'],
    ['ew-resize', 'east-west-resize'], ['grab', 'grab'], ['none', 'none'], ['not-allowed', 'not-allowed']];
  await evaluate(`(() => {
    const host = document.createElement('div');
    host.id = 'popup-probes';
    host.style.cssText = 'position:fixed;inset:0;z-index:2147483646;pointer-events:none';
    ${JSON.stringify(cursors.map(c => c[0]))}.forEach((cursor, i) => {
      const probe = document.createElement('div');
      probe.id = 'cursor-' + i;
      probe.style.cssText = 'position:absolute;pointer-events:auto;left:2%;width:6%;height:3%;background:#09f;top:' + (22 + i * 5) + '%;cursor:' + cursor;
      host.append(probe);
    });
    const input = document.createElement('input');
    input.id = 'popup-input';
    input.value = 'hello world';
    input.style.cssText = 'position:absolute;pointer-events:auto;left:20%;top:23%;width:20%;height:5%';
    window.__contextmenus = 0;
    input.addEventListener('contextmenu', () => window.__contextmenus++);
    const custom = document.createElement('div');
    custom.id = 'popup-custom';
    custom.style.cssText = 'position:absolute;pointer-events:auto;left:20%;top:33%;width:20%;height:5%;background:#fa0';
    custom.addEventListener('contextmenu', e => { e.preventDefault(); window.__contextmenus++; });
    const blank = document.createElement('div');
    blank.id = 'popup-blank';
    blank.style.cssText = 'position:absolute;pointer-events:auto;left:20%;top:43%;width:20%;height:5%;background:#0c8';
    const small = document.createElement('select');
    small.id = 'popup-small';
    ['a', 'b', 'c', 'd', 'e'].forEach(v => small.add(new Option(v, v)));
    small.style.cssText = 'position:absolute;pointer-events:auto;left:50%;top:31%;width:20%;height:5%';
    const long = document.createElement('select');
    long.id = 'popup-long';
    for (let i = 0; i < 80; i++) long.add(new Option('row ' + i, String(i)));
    long.style.cssText = 'position:absolute;pointer-events:auto;left:50%;top:60%;width:20%;height:5%';
    host.append(input, custom, blank, small, long);
    document.body.append(host);
    return true;
  })()`);
  await sleep(150);

  try {
    // Cursors follow the element under the pointer.
    const initial = await state();
    assert.equal(initial.popup.visible, false);
    for (let i = 0; i < cursors.length; i++) {
      const [x, y] = await center(`cursor-${i}`);
      await surface({ mouse: 'move', ...at(x, y) });
      const now = await until(`cursor ${cursors[i][0]}`, state, s => s.cursor === cursors[i][1]);
      assert.equal(now.cursor, cursors[i][1]);
    }

    // Right click: a native menu for an editable field. The page sees the contextmenu event.
    const [ix, iy] = await center('popup-input');
    await surface({ mouse: 'right', ...at(ix, iy) });
    const menu = await until('context menu', state, s => s.menu.open);
    const ids = menu.menu.items.map(item => item.id);
    assert.ok(ids.includes(MENU_ID_PASTE) && ids.includes(MENU_ID_SELECT_ALL), JSON.stringify(menu.menu.items));
    assert.ok(menu.menu.items.every(item => item.title.length > 0 && !item.title.includes('&')), 'a menu item without a title, or with the mark of a key');
    assert.ok(!ids.some(id => id >= 100 && id <= 104), 'navigation commands left in the menu');
    assert.equal(await evaluate(`window.__contextmenus`), 1);
    // Choosing a command runs it in the page.
    assert.equal((await surface({ menu: MENU_ID_SELECT_ALL })).chosen, true);
    await until('select all', () => evaluate(`(() => {
      const input = document.getElementById('popup-input');
      return [document.activeElement === input, input.selectionStart, input.selectionEnd];
    })()`), r => r[0] && r[1] === 0 && r[2] === 11);
    assert.equal((await state()).menu.open, false);
    // Cancelling leaves the text alone and the page responsive.
    await surface({ mouse: 'right', ...at(ix, iy) });
    await until('second menu', state, s => s.menu.open);
    assert.equal((await surface({ menu: -1 })).chosen, true);
    assert.equal((await state()).menu.open, false);
    assert.equal(await evaluate(`document.getElementById('popup-input').value`), 'hello world');
    // A page that handles the right click itself gets no native menu, and neither does empty page background.
    const shows = (await state()).menu.shows;
    for (const id of ['popup-custom', 'popup-blank']) {
      const [x, y] = await center(id);
      await surface({ mouse: 'right', ...at(x, y) });
      await sleep(250);
      const after = await state();
      assert.equal(after.menu.open, false, id + ' opened a menu');
      assert.equal(after.menu.shows, shows, id + ' showed a menu');
    }
    assert.equal(await evaluate(`window.__contextmenus`), 3);

    // A <select> dropdown paints inside the sheet and picks with a click, at the resolution it opens in.
    const open = async (id, wait = 'popup') => {
      const [x, y] = await center(id);
      await surface({ click: true, ...at(x, y) });
      const now = await until(wait, state, s => s.popup.visible && s.popup.painted && s.popup.layerHasContents);
      const [px, py, pw, ph] = now.popup.rect;
      assert.ok(pw > 20 && ph > 20, 'empty popup ' + JSON.stringify(now.popup));
      assert.ok(px >= -1 && py >= -1 && px + pw <= width + 1 && py + ph <= height + 1, 'popup left the sheet ' + now.popup.rect);
      assert.ok(Math.abs(now.popup.pixels[0] / pw - now.popup.pixels[1] / ph) < 0.05, 'popup pixels stretched');
      assert.equal(now.popup.layerHidden, false);
      return now.popup;
    };
    const dismissed = async label => {
      await surface({ dismiss: true });
      const now = await until(label, state, s => !s.popup.visible);
      assert.equal(now.popup.layerHasContents, false, 'closed popup kept its picture');
    };
    for (const zoom of [undefined, 2.3, 0.7]) {
      if (zoom) {
        await surface({ zoom, ...at(...await center('popup-small')) });
        await sleep(400);
      }
      const label = zoom ? ' at ' + zoom + 'x' : '';
      await evaluate(`document.getElementById('popup-small').value = 'a'`);
      const popup = await open('popup-small', 'dropdown' + label);
      const [, py, , ph] = popup.rect;
      const [px, , pw] = popup.rect;
      // Five options share the popup's height. Pick the fourth.
      await surface({ click: true, ...at(px + pw / 2, py + ph * 0.7) });
      await until('picked' + label, () => evaluate(`document.getElementById('popup-small').value`), v => v === 'd');
      await until('closed after pick' + label, state, s => !s.popup.visible);
    }

    // A keyboard selection must reach Blink's popup, not the underlying editor.
    await evaluate(`document.getElementById('popup-small').value = 'a'`);
    await open('popup-small', 'keyboard dropdown');
    await surface({ key: '\uF701', code: 125 });
    await surface({ key: '\r', code: 36 });
    await until('keyboard selection', () => evaluate(`document.getElementById('popup-small').value`), v => v === 'b');
    await until('keyboard dismissal', state, s => !s.popup.visible);

    // The wheel scrolls a long list under the pointer, and a wheel elsewhere closes it for the canvas.
    const list = await open('popup-long', 'long dropdown');
    const [lx, ly, lw, lh] = list.rect;
    const overList = at(lx + lw / 2, ly + lh / 2);
    assert.equal((await surface({ wheel: { dx: 0, dy: -400 }, ...overList })).consumed, true, 'wheel over popup');
    await sleep(300);
    await surface({ click: true, ...at(lx + lw / 2, ly + lh / 2) });
    const picked = Number(await until('long pick', () => evaluate(`document.getElementById('popup-long').value`), v => v !== '0'));
    assert.ok(picked > 18, 'popup did not scroll');
    await until('long closed', state, s => !s.popup.visible);
    await open('popup-long', 'long dropdown again');
    const away = await surface({ wheel: { dx: 0, dy: -50 }, ...at(width * 0.9, height * 0.1) });
    assert.equal(away.consumed, false, 'wheel outside the popup');
    await until('wheel away closes', state, s => !s.popup.visible);

    // Dismissal by clicking elsewhere in the app and by a resolution change.
    await open('popup-small', 'dropdown for dismiss');
    await dismissed('dismiss hook');
    await open('popup-small', 'dropdown for outside click');
    await surface({ outsideClick: true });
    await until('outside click closes', state, s => !s.popup.visible);
    await open('popup-small', 'dropdown for zoom');
    const before = (await surface()).raster;
    await surface({ zoom: 2.9 });
    await until('zoom closes', state, s => !s.popup.visible);
    await until('resolution change', () => surface(), s => s.raster !== before);
  } finally {
    await surface({ dismiss: true });
    await surface({ zoom: startZoom });
    await evaluate(`(() => { document.getElementById('popup-probes')?.remove(); return true; })()`);
  }
  console.log('Popups passed');
}
