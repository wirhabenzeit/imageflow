// How often a line ends elsewhere: the starter's story in its own font at 60 widths, in both engines.
import { chromium } from 'playwright-core';
import { readdirSync, readFileSync } from 'node:fs';
import { call, raw } from './call.mjs';
const paragraphs = readdirSync('Resources/books/starter/texts').flatMap((f) => readFileSync('Resources/books/starter/texts/' + f, 'utf8').split(/\n\s*\n/)).map((p) => p.replace(/\s+/g, ' ').trim()).filter((p) => p.length > 150 && /^[A-Z]/.test(p)).slice(0, 14);
const script = `(async () => {
  const until = performance.now() + 20000; while (window.imageflowRenderStatus?.state !== 'ready' && performance.now() < until) await new Promise((r) => setTimeout(r, 30));
  await document.fonts.load('400 14px "Field Serif"'); await document.fonts.ready;
  const texts = ${JSON.stringify(paragraphs)}, out = {};
  const host = document.createElement('div'); host.lang = 'en'; host.style.cssText = 'position:fixed;left:0;top:0;font:400 14px/1.5 "Field Serif"'; document.body.append(host);
  const range = document.createRange();
  for (const css of ['hyphens:manual', 'hyphens:auto', 'hyphens:auto;text-align:justify']) {
    out[css] = [];
    for (let w = 160; w < 760; w += 10) { host.style.width = w + 'px';
      host.innerHTML = texts.map((t) => '<p style="margin:0;' + css + '"></p>').join(''); [...host.children].forEach((p, i) => { p.textContent = texts[i]; });
      out[css].push([...host.children].map((p) => { const t = p.firstChild, ends = []; let top; for (let i = 0; i < t.length; i++) { if (t.data[i] === ' ') continue; range.setStart(t, i); range.setEnd(t, i + 1); const y = [...range.getClientRects()].at(-1).top; if (top !== undefined && y > top + 3) ends.push(i); top = y; } return ends; }));
    }
  }
  host.remove(); return JSON.stringify({ out, font: [...document.fonts].filter((f) => f.status === 'loaded').map((f) => f.family + f.weight) });
})()`;
await call('open', { book: 'starter' });
const url = (await call('drawing')).previews.arriving;
const browser = await chromium.launch({ channel: 'chrome' }), page = await (await browser.newContext({ deviceScaleFactor: 2 })).newPage();
await page.route('**/*', async (route) => {
  const s = await raw({ do: 'answer', url: route.request().url().replace('https://render', 'imageflow-render://render') }), type = s.headers.get('content-type') ?? '';
  let body = Buffer.from(await s.arrayBuffer()); if (/html|script|css|json/.test(type)) body = Buffer.from(body.toString().replaceAll('imageflow-render://render', 'https://render'));
  return route.fulfill({ status: s.status, contentType: type, body });
});
const [w, c] = await Promise.all([call('preview', { url, script }).then((r) => r.report), page.goto(url.replace('imageflow-render://render', 'https://render')).then(() => page.evaluate(script)).then(JSON.parse)]);
await browser.close();
console.log(paragraphs.length, 'paragraphs × 60 widths; fonts', w.font.join(), '|', c.font.join());
for (const css of Object.keys(w.out)) {
  let blocks = 0, differ = 0, count = 0, lines = 0, more = 0;
  w.out[css].forEach((set, i) => set.forEach((ends, j) => { const other = c.out[css][i][j]; blocks++; lines += other.length + 1; if (ends.join() !== other.join()) differ++; if (ends.length !== other.length) count++; more += ends.length - other.length; }));
  console.log(css.padEnd(34), `lines ${lines}, paragraphs ${blocks}, broken elsewhere ${differ} (${(100 * differ / blocks).toFixed(1)}%), other number of lines ${count} (${(100 * count / blocks).toFixed(1)}%), WebKit has ${more} more`);
}
