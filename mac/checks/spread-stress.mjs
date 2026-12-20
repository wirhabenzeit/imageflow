// Called by sidebar.mjs on a disposable starter book. Exercise real edits while
// navigation is coalescing, including the interval between open and first paint.
import assert from 'node:assert/strict';
import { setTimeout as sleep } from 'node:timers/promises';

export async function checkSpreadStress(request, settled) {
  const sidebar = (op, args) => request({ cmd: 'sidebar', op, ...args });
  const surface = args => request({ cmd: 'surface', ...args });
  const evaluate = async script => JSON.parse((await request({ cmd: 'eval', script })).result);
  const project = () => evaluate(`(async () => {
    const { value } = await window.imageflow.currentProject();
    const title = value.project.spreads.find(s => s.id === 'title');
    return [value.id, title.params.heading, title.boxes.hero];
  })()`);
  const initial = await settled();
  let samples = 0;
  let selections = 0;
  let markers;
  async function checkFrame(index) {
    const { pixel } = await surface({ pixel: true });
    assert.deepEqual(pixel, [...markers[index], 255], 'first presented frame for spread ' + index);
  }
  function check(state) {
    if (state.opening) {
      samples++;
      assert.equal(state.hasFrame, false, 'a previous frame was presented during open');
    }
    assert.equal(state.placeholderDraws, initial.placeholderDraws, 'canvas placeholder');
    assert.equal(state.blankedTiles, initial.blankedTiles, 'sidebar blanked');
  }
  async function burst(sheets) {
    selections += sheets.length;
    for (const sheet of sheets) {
      check(await sidebar('select', { sheet }));
      await sleep(14);
    }
    const deadline = Date.now() + 30000;
    do {
      const state = await sidebar('state');
      check(state);
      if (state.ready && state.aligned) {
        assert.equal(state.selection, sheets.at(-1), 'lost latest selection');
        if (markers) await checkFrame(state.selection);
        return settled(); // checks spread and revision of the live iframe
      }
      await sleep(12);
    } while (Date.now() < deadline);
    throw new Error('Navigation stalled after ' + sheets);
  }
  async function waitForEditor(kind) {
    const deadline = Date.now() + 5000;
    do {
      const bar = await evaluate('window.__imageflowEditBar.getState()');
      if (bar.kind === kind && (kind !== 'text' || bar.buttons.every(b => !b.disabled))) return;
      await sleep(30);
    } while (Date.now() < deadline);
    throw new Error('Could not edit ' + kind);
  }

  // Typed text travels through Chromium's input pipeline and a navigation does not wait for it (#590). Until the
  // page and the app share one ordered channel, navigate only once the editor has the text: it backs every
  // reported draft up in localStorage (src/inline-draft.ts), which is where this looks.
  async function reached(text) {
    const script = `(() => {
      try {
        for (let i = 0; i < localStorage.length; i++) {
          if ((localStorage.getItem(localStorage.key(i)) ?? '').includes(${JSON.stringify(JSON.stringify(text))})) return true;
        }
      } catch {}
      return false;
    })()`;
    const deadline = Date.now() + 5000;
    do {
      if (await evaluate(script)) return;
      await sleep(15);
    } while (Date.now() < deadline);
    throw new Error('Typed text never reached the editor');
  }

  const before = await project();
  // Click the incoming preview before its editor opens. Replaying the mouse
  // alone is insufficient: typing must go to the editor, not the sidebar.
  // The cover is sheet 0 (the sidebar lists it first), so the spreads sit at 1 and up.
  await burst([2]);
  await sidebar('select', { sheet: 1 });
  await sidebar('previewClick', { sheet: 1, x: 0.73, y: 0.83 });
  await waitForEditor('text');
  assert.equal((await sidebar('state')).editorFocus, true, 'queued click lost keyboard focus');
  await surface({ text: 'Grüezi' });
  await reached('Grüezi');
  const typed = await burst([2, 3, 1, 4, 3, 2]);
  const afterText = await project();
  assert.notEqual(typed.revision, before[0], 'text was lost on navigation');
  assert.equal(afterText[0], typed.revision);
  assert.equal(afterText[1], 'Grüezi', 'new text should replace the selected heading');
  assert.notEqual(typed.items[1], initial.items[1], 'the edited title preview was not replaced');

  await burst([5, 2, 1]);
  await surface({ click: true, x: 0.73, y: 0.32 });
  await waitForEditor('crop');
  assert.ok((await evaluate("window.__imageflowEditBar.action('zoomStep', {factor: 1.3})")).ok);
  const cropped = await burst([3, 4, 2, 3, 2]);
  const afterCrop = await project();
  assert.equal(afterCrop[0], cropped.revision);
  assert.notDeepEqual(afterCrop[2], afterText[2], 'pending crop was lost');
  assert.equal(afterCrop[1], afterText[1]);
  assert.notEqual(cropped.items[1], typed.items[1], 'crop preview was not replaced');

  // Give each ready iframe a distinct pixel in the real Metal layer. Check the
  // first observed frame after each burst, not just the browser's current DOM.
  // Install this only after editing, so no saved thumbnail contains a marker.
  if (!process.env.IMAGEFLOW_OSR_SOFTWARE) {
    markers = [[255, 0, 0], [0, 255, 0], [0, 0, 255], [255, 255, 0], [255, 0, 255], [0, 255, 255]];
    await evaluate(`(() => {
      const style = document.createElement('style');
      style.id = 'handoff-markers';
      const ids = ${JSON.stringify(initial.ids)};
      style.textContent = ${JSON.stringify(markers)}.map((rgb, i) =>
        'body:has(iframe.canvas-live-frame[data-current][data-ready][data-spread="' + CSS.escape(ids[i]) + '"])::after' +
        '{content:"";position:fixed;left:20%;top:20%;width:10%;height:10%;pointer-events:none;' +
        'z-index:2147483647;background:rgb(' + rgb.join(',') + ')}').join('');
      document.head.append(style);
      return true;
    })()`);
  }
  for (const sheets of [[3, 4, 5, 2, 3, 1], [2, 3, 2, 4, 5, 4], [5, 4, 3, 2, 1]]) {
    const state = await burst(sheets);
    assert.equal(state.revision, cropped.revision, 'navigation created a spurious edit');
  }
  if (markers) await evaluate("(() => { document.querySelector('#handoff-markers').remove(); return true; })()");
  assert.deepEqual(await project(), afterCrop, 'a later handoff overwrote saved edits');
  assert.ok(samples > 0, 'never observed an in-flight open');
  console.log('Spread stress passed:', selections, 'selections, text and crop saves,', samples, 'in-flight samples.');
}
