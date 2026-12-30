// What templates of today need of the page.
(async () => {
  const able = {}, of = async (name, f) => { try { able[name] = await Promise.race([f(), new Promise((_, no) => setTimeout(() => no(Error('no answer')), 4000))]); } catch (e) { able[name] = 'no: ' + (e.message || e.name); } };
  await of('origin', () => origin);
  await of('module', async () => (await import(new URL('module.js', document.URL).href)).yes);
  await of('fetch self', async () => (await fetch('module.js')).ok);
  await of('woff2', async () => { const f = new FontFace('Probe', 'url(font.woff2)'); await f.load(); return f.status; });
  await of('webgl2', () => !!document.createElement('canvas').getContext('webgl2'));
  await of('wasm', async () => { await WebAssembly.instantiate(new Uint8Array([0, 97, 115, 109, 1, 0, 0, 0])); return true; });
  await of('svg', () => { document.body.insertAdjacentHTML('beforeend', '<svg width=20 height=20><rect width=20 height=20 /></svg>'); return document.querySelector('svg').getBoundingClientRect().width === 20; });
  await of('blob image', async () => { const c = document.createElement('canvas'); c.width = c.height = 4; c.getContext('2d').fillRect(0, 0, 4, 4); const b = await new Promise((r) => c.toBlob(r)); const i = new Image(); i.src = URL.createObjectURL(b); await i.decode(); return i.naturalWidth === 4; });
  await of('canvas reads back', async () => { const i = new Image(); i.src = 'pixel.svg'; await i.decode(); const c = document.createElement('canvas'); c.width = c.height = 4; const x = c.getContext('2d'); x.drawImage(i, 0, 0); return x.getImageData(0, 0, 1, 1).data.length === 4; });
  await of('blob worker', () => new Promise((done, no) => { const w = new Worker(URL.createObjectURL(new Blob(['postMessage(typeof OffscreenCanvas !== "undefined" && !!new OffscreenCanvas(4, 4).getContext("webgl2") ? "with webgl2" : "without webgl2")']))); w.onmessage = (e) => done(e.data); w.onerror = (e) => no(Error('refused')); }));
  await of('storage', () => { localStorage.setItem('a', '1'); return true; });
  await of('ms of a loop', () => { const t = performance.now(); let s = 0; const o = Array.from({ length: 1000 }, (_, i) => ({ v: i })); for (let k = 0; k < 20000; k++) for (let i = 0; i < 1000; i++) s = (s + o[i].v * k) | 0; return Math.round(performance.now() - t); });
  webkit.messageHandlers.done.postMessage(able);
})();
