// CEF_SMOKE only. Inspect our disposable embedded browser via its loopback DevTools endpoint.
import { setTimeout as sleep } from 'node:timers/promises';
import assert from 'node:assert/strict';
import sharp from 'sharp';

// Search for the best integer translation of the right-side text area.
// The native preview and Chromium rasterize type differently, so compare
// low-pass luminance rather than requiring pixel equality.
async function alignment(reference, screenshot) {
  const { width, height } = await sharp(screenshot).metadata();
  const pixels = source => sharp(source).resize(width, height, { fit: 'fill' }).greyscale().blur(1).raw().toBuffer();
  const [a, b] = await Promise.all([pixels(reference), pixels(screenshot)]);
  let best = Infinity, result;
  for (let dy = -6; dy <= 6; dy++) for (let dx = -6; dx <= 6; dx++) {
    let error = 0;
    for (let y = Math.floor(height * .34); y < height * .8; y += 3) {
      for (let x = Math.floor(width * .57); x < width * .94; x += 3) {
        error += Math.abs(a[y * width + x] - b[(y + dy) * width + x + dx]);
      }
    }
    if (error < best) { best = error; result = { dx, dy, width, height }; }
  }
  return result;
}

export async function probe(port, reference) {
  const pages = await (await fetch('http://127.0.0.1:' + port + '/json/list')).json();
  const page = pages.find(p => p.type === 'page' && p.url.startsWith('http://127.0.0.1:') && new URL(p.url).pathname.startsWith('/s/'));
  assert.ok(page, 'No embedded document');
  const socket = new WebSocket(page.webSocketDebuggerUrl);
  await new Promise((resolve, reject) => { socket.onopen = resolve; socket.onerror = reject; });
  const pending = new Map();
  let serial = 0;
  const frames = [];
  function call(method, params = {}) {
    return new Promise((resolve, reject) => {
      const id = ++serial;
      pending.set(id, { resolve, reject });
      socket.send(JSON.stringify({ id, method, params }));
    });
  }
  socket.onmessage = ({ data }) => {
    const message = JSON.parse(data);
    if (message.method === 'Page.screencastFrame') {
      const { sessionId, data } = message.params;
      frames.push(Buffer.from(data, 'base64'));
      void call('Page.screencastFrameAck', { sessionId });
    }
    const entry = pending.get(message.id);
    if (!entry) return;
    pending.delete(message.id);
    if (message.error) entry.reject(new Error(message.error.message));
    else entry.resolve(message.result);
  };
  const evaluate = async expression => {
    const result = await call('Runtime.evaluate', { expression, returnByValue: true, awaitPromise: true });
    if (result.exceptionDetails) throw new Error(result.exceptionDetails.exception.description);
    return result.result.value;
  };
  const mouse = (type, x, y) => call('Input.dispatchMouseEvent', {
    type, x, y, button: 'left', buttons: type === 'mouseReleased' ? 0 : 1, clickCount: 1,
  });
  // The native host already selected the spread. A second browser click
  // would mask a regression where the editor only selects a page side.
  async function openPhoto(x, y) {
    await mouse('mousePressed', x, y);
    await mouse('mouseReleased', x, y);
    for (let attempt = 0; attempt < 30; attempt++) {
      if (await evaluate('!!document.querySelector(".crop-window")')) return;
      await sleep(25);
    }
    assert.fail('Photo did not open on the first click inside the selected spread');
  }
  try {
    const fingerprint = '(async () => JSON.stringify((await window.imageflow.currentProject()).value.project))()';
    const initial = await evaluate(fingerprint);
    const [width, height] = await evaluate('[innerWidth,innerHeight]');
    if (process.env.PROBE_SHEET === '2') {
      // Leave The coast mid-crop. The host switches to Arriving without clicking Done.
      const x = width * .6, y = height * .6;
      await openPhoto(x, y);
      await mouse('mousePressed', x, y);
      for (let i = 1; i <= 8; i++) {
        await mouse('mouseMoved', x, y - height * .25 * i / 8);
        await sleep(22);
      }
      await mouse('mouseReleased', x, y - height * .25);
      await sleep(500);
      assert.ok(await evaluate(fingerprint) !== initial, 'The coast crop did not save');
      assert.ok(await evaluate('!!document.querySelector(".crop-toolbar")'), 'Crop closed before switch');
      return;
    }
    if (process.env.PROBE_SHEET === '13') {
      // Panorama on sheet 14. Model a release outside the embedded view by
      // dropping pointerup, then click Done and check the saved and painted crop.
      const click = async (x, y) => {
        await mouse('mousePressed', x, y);
        await mouse('mouseReleased', x, y);
      };
      const pixels = async () => {
        const shot = await call('Page.captureScreenshot', { format: 'png' });
        return sharp(Buffer.from(shot.data, 'base64')).resize(320, 160, { fit: 'fill' })
          .extract({ left: 20, top: 20, width: 280, height: 95 }).greyscale().raw().toBuffer();
      };
      const difference = (a, b) => a.reduce((sum, v, i) => sum + Math.abs(v - b[i]), 0) / a.length;
      const x = width * .45, y = height * .5;
      for (const [i, dy] of [80, -100, 120, -90].entries()) {
        const before = await pixels();
        const project = await evaluate(fingerprint);
        await openPhoto(x, y);
        await mouse('mousePressed', x, y);
        for (let step = 1; step <= 8; step++) {
          await mouse('mouseMoved', x, y + dy * step / 8);
          await sleep(20);
        }
        if (i % 2 === 0) {
          await evaluate('window.addEventListener("pointerup", e => e.stopImmediatePropagation(), { capture: true, once: true })');
        }
        if (i === 2) {
          // Exercise Done's fallback when neither release notification arrives.
          await evaluate('window.addEventListener("lostpointercapture", e => e.stopImmediatePropagation(), { capture: true, once: true })');
        }
        await mouse('mouseReleased', x, y + dy);
        await sleep(250);
        const preview = await pixels();
        const [left, top] = await evaluate(`(() => {
          const r = document.querySelector('.crop-toolbar button[aria-label="Done"]').getBoundingClientRect();
          return [r.x + r.width / 2, r.y + r.height / 2];
        })()`);
        await click(left, top);
        await sleep(600);
        const after = await pixels();
        console.error('Panorama crop', i, 'change', difference(before, after), 'preview error', difference(preview, after));
        assert.ok(await evaluate(fingerprint) !== project, 'Done dropped crop ' + i);
        assert.ok(difference(before, after) > 5 && difference(preview, after) < 4, 'Done reverted crop ' + i);
      }
      return;
    }
    const screenshot = await call('Page.captureScreenshot', { format: 'png' });
    console.error('Preview to live text alignment', await alignment(reference, Buffer.from(screenshot.data, 'base64')));
    const x = Math.round(width * .24), y = Math.round(height * .43);
    await openPhoto(x, y);
    const ghost = await evaluate('document.querySelector(".crop-ghost")?.checkVisibility({visibilityProperty:true,opacityProperty:true})');
    const overflow = await evaluate(`(() => {
      const photo = document.querySelector('.crop-ghost');
      const frame = document.querySelector('.crop-window').getBoundingClientRect();
      const editor = document.querySelector('.crop-editor');
      if (!photo?.naturalWidth || getComputedStyle(editor).clipPath !== 'none') return 0;
      return Math.min(innerWidth, photo.getBoundingClientRect().right) - frame.right;
    })()`);
    await call('Page.startScreencast', { format: 'png', maxWidth: 1052, maxHeight: 640, everyNthFrame: 1 });
    for (const dx of [70, -90, 50]) {
      await mouse('mousePressed', x, y);
      for (let i = 1; i <= 8; i++) {
        await mouse('mouseMoved', x + dx * i / 8, y);
        await sleep(22);
      }
      await mouse('mouseReleased', x + dx, y);
      await sleep(850);
    }
    await call('Page.stopScreencast');
    const counts = [];
    for (const image of frames) {
      const { width: w, height: h } = await sharp(image).metadata();
      const pixels = await sharp(image).extract({ left: Math.floor(.64*w), top: Math.floor(.36*h),
        width: Math.floor(.28*w), height: Math.floor(.36*h) }).greyscale().raw().toBuffer();
      counts.push(pixels.reduce((n,v) => n + Number(v < 190), 0));
    }
    console.error('Crop probe', JSON.stringify({ ghost, overflow, frames: frames.length, minInk: Math.min(...counts), maxInk: Math.max(...counts), blank: counts.filter(n => !n).length }));
    assert.notEqual(await evaluate(fingerprint), initial, 'Crop was not saved');
    assert.ok(frames.length >= 3, 'Insufficient compositor frames');
    assert.ok(ghost && overflow > 1, 'No visible photo beyond crop');
    assert.ok(Math.min(...counts) > 0, 'Text vanished during drag');
  } finally { socket.close(); }
}
