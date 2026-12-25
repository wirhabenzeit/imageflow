// Run by node mac/checks/assets.mjs on the disposable starter cover.
import assert from 'node:assert/strict';
import { setTimeout as sleep } from 'node:timers/promises';

/** Waits until the surface shows what is in view at the screen's own resolution or better, and says how. */
export async function painted(surface) {
  let paint;
  for (const end = Date.now() + 5000; Date.now() < end; await sleep(20)) {
    paint = JSON.parse((await surface({ popups: true })).popups).paint;
    if (paint.steady && paint.covers && paint.density > Math.min(paint.needed, 1e6) - 0.001) return paint;
  }
  throw new Error('The surface did not settle: ' + JSON.stringify(paint));
}

export async function checkSurface(request) {
  const evaluate = async script => JSON.parse((await request({ cmd: 'eval', script })).result);
  const surface = args => request({ cmd: 'surface', ...args });
  const geometry = () => evaluate(`(() => {
    const rect = document.querySelector('iframe.canvas-live-frame[data-current]').getBoundingClientRect();
    return [innerWidth, innerHeight, rect.width, rect.height, devicePixelRatio];
  })()`);
  const initial = await surface();
  const layout = (await geometry()).slice(0, 4);
  const widths = new Set();
  if (!process.env.IMAGEFLOW_OSR_SOFTWARE) {
    // Read a known pixel back from the layer's owned IOSurface, including after a scale change.
    await evaluate(`(() => {
      const patch = document.createElement('div');
      patch.id = 'surface-patch';
      patch.style.cssText = 'position:fixed;top:20%;left:20%;width:10%;height:10%;background:#ff0000;z-index:2147483647';
      document.body.append(patch);
      return true;
    })()`);
  }
  for (const zoom of [0.6, 2.8, 1.1, 2.3, initial.zoom]) {
    const before = await surface({ zoom });
    assert.ok(before.aligned && before.raster > 0, JSON.stringify(before));
    await painted(surface);
    const state = await surface();
    // The page never learns of the zoom: neither its size nor its scale may move.
    assert.deepEqual(await geometry(), [...layout, 2], 'the layout moved');
    if (!process.env.IMAGEFLOW_OSR_SOFTWARE) {
      const { pixel } = await surface({ pixel: true });
      assert.deepEqual(pixel, [255, 0, 0, 255], 'Metal layer pixel');
    }
    widths.add(state.raster);
  }
  assert.ok(widths.size > 1, 'zoom never changed raster resolution');
  await evaluate(`(() => {
    document.querySelector('#surface-patch')?.remove();
    const input = document.createElement('input');
    input.id = 'surface-input';
    input.style.cssText = 'position:fixed;inset:0;margin:auto;width:200px;height:50px;box-sizing:border-box;padding:0 8px;z-index:2147483647';
    input.onclick = e => input.dataset.x = e.clientX;
    document.body.append(input);
    return true;
  })()`);
  await sleep(150);
  await surface({ click: true });
  await sleep(100);
  await surface({ key: 'a', code: 0 });
  await sleep(100);
  assert.equal(await evaluate(`JSON.stringify(document.querySelector('#surface-input').value)`), 'a');
  await surface({ key: '\x7f', code: 51 });
  await sleep(100);
  await surface({ marked: 'Grue' });
  await sleep(80);
  const composing = await surface({ inputState: true });
  assert.ok(composing.marked && composing.markedLength === 4, JSON.stringify(composing));
  await surface({ text: 'Grüezi' });
  await sleep(100);
  const input = await evaluate(`(() => {
    const el = document.querySelector('#surface-input');
    return [Number(el.dataset.x), el.value];
  })()`);
  assert.deepEqual(input, [layout[0] / 2, 'Grüezi']);
  assert.equal((await surface({ inputState: true })).marked, false, 'composition did not end');
  // Move the pointer through the actual transformed AppKit view. Drag from
  // before the first glyph past the end, release, then type over the selection.
  // Wait for Chromium to install the zoomed hit-test data before the drag.
  await surface({ zoom: 1.5 });
  await painted(surface);
  await surface({ mouse: 'down', x: 0.42 });
  for (const x of [0.43, 0.46, 0.5, 0.55]) await surface({ mouse: 'drag', x });
  await surface({ mouse: 'up', x: 0.55 });
  await sleep(100);
  const range = await evaluate(`(() => {
    const el = document.querySelector('#surface-input');
    return [el.selectionStart, el.selectionEnd];
  })()`);
  assert.deepEqual(range, [0, 'Grüezi'.length], 'drag selection at zoom');
  await surface({ key: 'b', code: 11 });
  await sleep(100);
  assert.equal(await evaluate(`(() => {
    const el = document.querySelector('#surface-input');
    el.remove();
    return JSON.stringify(el.value);
  })()`), 'b', 'replacement typed over selection');
  await surface({ zoom: initial.zoom });
  await painted(surface);
  // Starter title page: the hero fills the right page, with the heading near its foot.
  for (const [kind, y] of [['crop', 0.32], ['text', 0.83]]) {
    await surface({ click: true, x: 0.73, y });
    const editor = () => evaluate(`(() => {
      const kind = window.__imageflowEditBar.getState().kind;
      const box = document.querySelector('.crop-editor, .inline-text-editor.showing')?.getBoundingClientRect();
      return [kind, box?.x, box?.y, box?.width, box?.height];
    })()`);
    const readyBy = Date.now() + 5000;
    // The text frame reports its measured height after editor-ready.
    let previous, start;
    do {
      previous = start;
      await sleep(60);
      start = await editor();
    } while ((start[0] !== kind || !start[3] || start[4] !== previous?.[4]) && Date.now() < readyBy);
    assert.equal(start[0], kind, JSON.stringify(start));
    assert.ok(start[3] > 0);
    for (const zoom of [2.5, 0.9, 1.8, initial.zoom]) {
      await surface({ zoom });
      await sleep(180);
      const current = await editor();
      assert.equal(current[0], kind);
      // Blink rounds fractional glyph positions differently at different DPRs.
      for (let i = 1; i < start.length; i++) {
        assert.ok(Math.abs(current[i] - start[i]) < 0.1, kind + ' moved: ' + start + ' -> ' + current);
      }
    }
    await evaluate(`window.__imageflowEditBar.action('done')`);
    await sleep(250);
  }
  console.log('Surface passed', { layout, widths: [...widths] });
}
