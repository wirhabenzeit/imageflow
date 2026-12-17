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
  const page = pages.find(p => p.type === 'page' && p.url.startsWith('http://127.0.0.1:'));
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
  try {
    const fingerprint = '(async () => JSON.stringify((await window.imageflow.currentProject()).value.project))()';
    const initial = await evaluate(fingerprint);
    const [width, height] = await evaluate('[innerWidth,innerHeight]');
    const screenshot = await call('Page.captureScreenshot', { format: 'png' });
    console.error('Preview to live text alignment', await alignment(reference, Buffer.from(screenshot.data, 'base64')));
    const x = Math.round(width * .24), y = Math.round(height * .43);
    for (let i = 0; i < 2; i++) {
      await mouse('mousePressed', x, y);
      await mouse('mouseReleased', x, y);
      await sleep(350);
      if (await evaluate('!!document.querySelector(".crop-window")')) break;
    }
    assert.ok(await evaluate('!!document.querySelector(".crop-window")'), 'Photo did not open');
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
