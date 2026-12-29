// Every sheet of every sample book in WebKit (the simulator) and in Chrome, from the same bytes and in the same viewport:
//   node parity.mjs [book…]   →  out/parity/<book>/<sheet>.{webkit,chrome}.png, out/parity/report.json
import { chromium } from 'playwright-core';
import { mkdirSync, writeFileSync, readdirSync } from 'node:fs';
import { call, raw } from './call.mjs';

const out = new URL('out/parity/', import.meta.url).pathname;
const size = 1100;
const books = process.argv.length > 2 ? process.argv.slice(2) : readdirSync(new URL('Resources/books', import.meta.url));

// Runs in both engines. A line is what shares a vertical position within one block, character by character, so a hyphenated word shows as cut.
const measure = `(async () => {
  const until = performance.now() + 30000;
  const sheet = () => [...document.querySelectorAll('.if-view-sheet .if-sheet, .if-view-sheet .if-cover-sheet')].find((s) => s.getBoundingClientRect().width);
  while (!(window.imageflowRenderStatus?.state === 'ready' && sheet()?.getBoundingClientRect().width)) {
    if (window.imageflowRenderStatus?.state === 'error' || performance.now() > until) throw new Error('not ready ' + JSON.stringify(window.imageflowRenderStatus));
    await new Promise((r) => setTimeout(r, 15));
  }
  await window.imageflowSheetPictures?.settle?.();
  await document.fonts.ready;
  await Promise.all([...document.images].map((i) => i.decode().catch(() => {})));
  const root = sheet(), base = root.getBoundingClientRect(), round = (n) => Math.round(n * 100) / 100;
  const box = (r) => [r.left - base.left, r.top - base.top, r.width, r.height].map(round);
  const blocks = new Map(), boxes = [], fonts = new Set();
  const all = function* (node) { for (const c of node.childNodes) { yield c; if (c.shadowRoot) yield* all(c.shadowRoot); yield* all(c); } };
  const range = document.createRange();
  for (const node of all(root)) {
    if (node.nodeType === 1) {
      const r = node.getBoundingClientRect();
      if (r.width && r.height) boxes.push({ name: node.tagName.toLowerCase() + (typeof node.className === 'string' && node.className ? '.' + node.className.trim().split(/\\s+/).join('.') : ''), box: box(r) });
      continue;
    }
    if (node.nodeType !== 3 || !node.data.trim() || ['STYLE', 'SCRIPT'].includes(node.parentElement?.tagName)) continue;
    let block = node.parentElement;
    while (block.parentElement && getComputedStyle(block).display.startsWith('inline')) block = block.parentElement;
    const style = getComputedStyle(node.parentElement);
    fonts.add([style.fontFamily, style.fontWeight, style.fontStyle].join(' | '));
    if (!blocks.has(block)) blocks.set(block, { lines: [], box: box(block.getBoundingClientRect()), hyphens: style.hyphens || style.webkitHyphens, align: style.textAlign, wrap: style.textWrapStyle ?? style.textWrap, size: style.fontSize });
    const lines = blocks.get(block).lines;
    for (let i = 0; i < node.length; i++) {
      range.setStart(node, i); range.setEnd(node, i + 1);
      const r = [...range.getClientRects()].at(-1); // Chrome names the end of the line before, too, for the letter after a hyphen.
      if (!r || !r.width) { if (lines.length && /\\s/.test(node.data[i])) lines.at(-1).text += ' '; continue; }
      const last = lines.at(-1);
      if (!last || Math.min(last.bottom, r.bottom) - Math.max(last.top, r.top) < Math.min(last.bottom - last.top, r.height) * 0.4 || r.left < last.right - r.height * 3) lines.push({ text: node.data[i], top: r.top, bottom: r.bottom, left: r.left, right: r.right });
      else { last.text += node.data[i]; last.right = Math.max(last.right, r.right); }
    }
  }
  const text = [...blocks.values()].map((b) => ({ ...b, lines: b.lines.map((l) => ({ text: l.text.replace(/\\s+/g, ' ').trim(), at: [l.left - base.left, l.top - base.top, l.right - l.left, l.bottom - l.top].map(round) })) }));
  return JSON.stringify({ rect: [base.left, base.top, base.width, base.height], text, boxes, fonts: [...fonts], loaded: [...document.fonts].filter((f) => f.status === 'loaded').length, failed: [...document.fonts].filter((f) => f.status === 'error').map((f) => f.family) });
})()`;

const swap = (text) => text.replaceAll('imageflow-render://render', 'https://render').replaceAll('imageflow-editor://editor', 'https://editor');
const browser = await chromium.launch({ channel: 'chrome' });
const context = await browser.newContext({ viewport: { width: size, height: size }, deviceScaleFactor: 2 });
await context.route('**/*', async (route) => {
  const url = route.request().url();
  if (!url.startsWith('https://render/')) return route.abort();
  const served = await raw({ do: 'answer', url: url.replace('https://render', 'imageflow-render://render') });
  const headers = Object.fromEntries([...served.headers].filter(([n]) => !['connection', 'content-length'].includes(n)).map(([n, v]) => [n, swap(v)]));
  let body = Buffer.from(await served.arrayBuffer());
  if (/html|javascript|css|json/.test(headers['content-type'] ?? '')) body = Buffer.from(swap(body.toString()));
  return route.fulfill({ status: served.status, headers, body });
});
const lab = await browser.newPage();
/** Mean difference per channel (0–255), and the share of pixels off by more than 32 in a channel after a 3×3 mean, which forgives antialiasing. */
const compare = (a, b) => lab.evaluate(async ([a, b]) => {
  const read = async (s) => { const i = new Image(); i.src = 'data:image/png;base64,' + s; await i.decode(); const c = new OffscreenCanvas(i.width, i.height).getContext('2d'); c.drawImage(i, 0, 0); return c.getImageData(0, 0, i.width, i.height); };
  const [x, y] = await Promise.all([read(a), read(b)]), w = Math.min(x.width, y.width), h = Math.min(x.height, y.height);
  let sum = 0, off = 0, n = 0;
  for (let j = 1; j < h - 1; j++) for (let i = 1; i < w - 1; i++) {
    let worst = 0;
    for (let c = 0; c < 3; c++) {
      sum += Math.abs(x.data[(j * x.width + i) * 4 + c] - y.data[(j * y.width + i) * 4 + c]);
      let d = 0;
      for (let v = -1; v < 2; v++) for (let u = -1; u < 2; u++) d += x.data[((j + v) * x.width + i + u) * 4 + c] - y.data[((j + v) * y.width + i + u) * 4 + c];
      worst = Math.max(worst, Math.abs(d / 9));
    }
    n++; if (worst > 32) off++;
  }
  return { mean: +(sum / n / 3).toFixed(2), off: +(100 * off / n).toFixed(3), size: [x.width, x.height, y.width, y.height] };
}, [a, b]);

const report = [];
for (const book of books) {
  const { sheets, previews } = await call('open', { book });
  mkdirSync(out + book, { recursive: true });
  const waiting = sheets.map((sheet) => ({ book, sheet }));
  report.push(...waiting);
  const work = async () => { for (let entry; (entry = waiting.shift()); ) {
    const { sheet } = entry;
    try {
      const page = await context.newPage(), url = previews[sheet];
      const [webkit, chrome] = await Promise.all([
        call('preview', { url, width: size, height: size, script: measure }),
        (async () => {
          const begun = Date.now();
          await page.goto(url.replace('imageflow-render://render', 'https://render'));
          const got = JSON.parse(await page.evaluate(measure)), [x, y, width, height] = got.rect;
          return { report: got, png: (await page.screenshot({ clip: { x, y, width, height } })).toString('base64'), ms: Date.now() - begun };
        })(),
      ]);
      await page.close();
      for (const [name, one] of [['webkit', webkit], ['chrome', chrome]]) writeFileSync(`${out}${book}/${sheet}.${name}.png`, Buffer.from(one.png, 'base64'));
      entry.times = webkit.times;
      entry.bad = webkit.requests.filter((r) => r.status !== 200);
      entry.uploads = webkit.requests.filter((r) => r.uploaded).map((r) => r.uploaded);
      entry.pixels = await compare(webkit.png, chrome.png);
      entry.webkit = webkit.report; entry.chrome = chrome.report;
    } catch (error) { entry.error = String(error).slice(0, 500); }
  } };
  await Promise.all([1, 2, 3, 4].map(work));
}
await browser.close();
writeFileSync(out + 'report.json', JSON.stringify(report));
