// How WebKit's createPDF(rect:) draws a scrim (a dark overlay that fades in, like the starter cover's `.shade`) written
// in different ways, against the colour it should have. Each variant is a 160 × 160 px cell over an orange base (a div,
// or a JPEG <img>), captured on its own, rendered with Poppler and sampled at the top, middle and bottom; and what the
// PDF uses to draw it (a soft mask, an alpha in a graphics state, a transparency group, a shading, an image).
//
//   node spikes/swiftui-webkit/transparency.mjs [out folder]      (Shell's WebKitPage must be built)
import { execFileSync, spawn } from 'node:child_process';
import { mkdir, readFile } from 'node:fs/promises';
import { createInterface } from 'node:readline';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import sharp from 'sharp';
import { PDFArray, PDFDict, PDFDocument, PDFName, PDFNumber, PDFRawStream } from 'pdf-lib';

const root = fileURLToPath(new URL('../../', import.meta.url));
const out = process.argv[2] ?? join(root, '.build', 'swiftui-webkit', 'transparency');
await mkdir(out, { recursive: true });

const orange = [230, 120, 30];
const fade = (t) => 0.45 * t;              // alpha from top (t = 0) to bottom (t = 1)
const svgScrim = (from, to) => `<svg width="160" height="160" style="position:absolute;inset:0"><defs><linearGradient id="g" x1="0" y1="0" x2="0" y2="1">` +
  `<stop offset="0" stop-color="#000" stop-opacity="${from}"/><stop offset="1" stop-color="#000" stop-opacity="${to}"/></linearGradient></defs>` +
  `<rect width="160" height="160" fill="url(#g)"/></svg>`;
const variants = [
  { name: 'rgba(0,0,0,0) → rgba(0,0,0,.45) (the starter)', overlay: 'background: linear-gradient(rgba(0,0,0,0), rgba(0,0,0,.45))', alpha: fade },
  { name: '… over a JPEG <img>', overlay: 'background: linear-gradient(rgba(0,0,0,0), rgba(0,0,0,.45))', alpha: fade, image: true },
  { name: 'transparent → rgba(0,0,0,.45)', overlay: 'background: linear-gradient(transparent, rgba(0,0,0,.45))', alpha: fade },
  { name: 'rgba(0,0,0,.1) → rgba(0,0,0,.45)', overlay: 'background: linear-gradient(rgba(0,0,0,.1), rgba(0,0,0,.45))', alpha: (t) => 0.1 + 0.35 * t },
  { name: 'solid rgba(0,0,0,.45)', overlay: 'background: rgba(0,0,0,.45)', alpha: () => 0.45 },
  { name: 'solid black, opacity .45', overlay: 'background: #000; opacity: .45', alpha: () => 0.45 },
  { name: 'opaque gradient, opacity .45', overlay: 'background: linear-gradient(#000, #000); opacity: .45', alpha: () => 0.45 },
  { name: 'black, mask-image gradient', overlay: 'background: #000; mask-image: linear-gradient(transparent, rgba(0,0,0,.45)); -webkit-mask-image: linear-gradient(transparent, rgba(0,0,0,.45))', alpha: fade },
  { name: 'SVG <linearGradient> stop-opacity', svg: svgScrim(0, 0.45), alpha: fade },
  { name: 'SVG, over a JPEG <img>', svg: svgScrim(0, 0.45), alpha: fade, image: true },
  { name: 'canvas drawn with the gradient', canvas: true, alpha: fade },
  { name: 'PNG <img> of that canvas', png: true, alpha: fade },
  { name: 'PNG <img>, over a JPEG <img>', png: true, alpha: fade, image: true },
  // The same CSS gradients after the shell's Flatten.swift has redrawn them as PNGs.
  { name: 'flattened: the starter, over a JPEG <img>', overlay: 'background: linear-gradient(rgba(0,0,0,0), rgba(0,0,0,.45))', alpha: fade, image: true, flatten: true },
  { name: 'flattened: to top, 3 stops (0 → .45 at 50% → 0)', overlay: 'background: linear-gradient(to top, transparent, rgba(0,0,0,.45) 50%, rgba(0,0,0,0))', alpha: (t) => 0.45 * (1 - Math.abs(1 - 2 * t)), flatten: true },
  { name: 'flattened: 135deg (middle column)', overlay: 'background: linear-gradient(135deg, rgba(0,0,0,0), rgba(0,0,0,.45))', alpha: (t) => 0.45 * (0.25 + t / 2), flatten: true },
  { name: 'flattened: px stops, 0 → .45 at 80px, then flat', overlay: 'background: linear-gradient(rgba(0,0,0,0) 0px, rgba(0,0,0,.45) 80px)', alpha: (t) => 0.45 * Math.min(1, 2 * t), flatten: true },
];
const flattenSource = (await readFile(join(root, 'spikes/swiftui-webkit/Shell/Sources/ImageFlowShell/Flatten.swift'), 'utf8')).split('#"""\n')[1].split('\n"""#')[0];

const page = `<!doctype html><html><head><meta charset="utf-8"><style>
  body { margin: 0; background: #fff; }
  .cell { position: absolute; width: 160px; height: 160px; overflow: hidden; }
  .cell > * { position: absolute; inset: 0; width: 160px; height: 160px; }
  .base { background: rgb(${orange}); }
</style></head><body></body></html>`;

// Runs in the page: the cells, with the JPEG base and the PNG scrim made on a canvas.
const build = `
  const orange = ${JSON.stringify(orange)};
  const variants = ${JSON.stringify(variants.map(({ alpha, ...v }) => v))};
  const canvas = (draw, type) => { const c = document.createElement('canvas'); c.width = c.height = 160; draw(c.getContext('2d')); return type ? c.toDataURL(type, 0.95) : c; };
  const jpeg = canvas((g) => { g.fillStyle = 'rgb(' + orange + ')'; g.fillRect(0, 0, 160, 160); }, 'image/jpeg');
  const scrim = (g) => { const gradient = g.createLinearGradient(0, 0, 0, 160); gradient.addColorStop(0, 'rgba(0,0,0,0)'); gradient.addColorStop(1, 'rgba(0,0,0,.45)'); g.fillStyle = gradient; g.fillRect(0, 0, 160, 160); };
  const png = canvas(scrim, 'image/png');
  const loads = [];
  variants.forEach((v, i) => {
    const cell = document.createElement('div');
    cell.className = 'cell';
    cell.style.left = (20 + (i % 5) * 200) + 'px';
    cell.style.top = (20 + Math.floor(i / 5) * 200) + 'px';
    if (v.image) { const img = new Image(); img.src = jpeg; cell.append(img); loads.push(img.decode()); }
    else { const base = document.createElement('div'); base.className = 'base'; cell.append(base); }
    if (v.overlay) { const o = document.createElement('div'); o.style.cssText = v.overlay; cell.append(o); }
    if (v.svg) cell.insertAdjacentHTML('beforeend', v.svg);
    if (v.canvas) cell.append(canvas(scrim));
    if (v.png) { const img = new Image(); img.src = png; cell.append(img); loads.push(img.decode()); }
    if (v.flatten) cell.classList.add('if-print-page');
    document.body.append(cell);
  });
  await Promise.all(loads);
  const flattened = JSON.parse(await (async () => { ${flattenSource} })());
  if (flattened.flattened !== variants.filter((v) => v.flatten).length || flattened.unhandled.length) throw new Error('flattener: ' + JSON.stringify(flattened));
  await Promise.all([...document.querySelectorAll('.if-print-page > div')].filter((d) => getComputedStyle(d).backgroundImage.startsWith('url(')).map((d) => { const img = new Image(); img.src = getComputedStyle(d).backgroundImage.slice(5, -2); return img.decode(); }));
  await new Promise((resolve) => requestAnimationFrame(() => requestAnimationFrame(resolve)));
  return [...document.querySelectorAll('.cell')].map((c) => { const r = c.getBoundingClientRect(); return [r.left, r.top, r.width, r.height]; });`;

const runner = spawn(join(root, 'spikes/swiftui-webkit/Shell/.build/release/WebKitPage'), [], { stdio: ['pipe', 'pipe', 'inherit'] });
const replies = createInterface({ input: runner.stdout });
const waiting = [];
replies.on('line', (line) => waiting.shift()(JSON.parse(line)));
const send = (request) => new Promise((resolve, reject) => {
  waiting.push((reply) => reply.error ? reject(new Error(reply.error)) : resolve(reply));
  runner.stdin.write(JSON.stringify(request) + '\n');
});

/** What a one-cell PDF draws with. */
async function contents(file) {
  const pdf = await PDFDocument.load(await readFile(file), { updateMetadata: false });
  const found = new Set();
  for (const [, object] of pdf.context.enumerateIndirectObjects()) {
    const dict = object instanceof PDFRawStream ? object.dict : object;
    if (!(dict instanceof PDFDict)) continue;
    const get = (key) => dict.get(PDFName.of(key));
    if (get('SMask') && get('SMask') !== PDFName.of('None')) found.add('soft mask');
    if (get('S') === PDFName.of('Transparency')) found.add('transparency group');
    for (const key of ['ca', 'CA']) { const a = get(key); if (a instanceof PDFNumber && a.asNumber() < 1) found.add('alpha ' + a.asNumber().toFixed(2)); }
    if (get('ShadingType')) found.add('shading ' + get('ShadingType'));
    if (get('Subtype') === PDFName.of('Image')) found.add('image ' + get('Width') + '×' + get('Height') + (get('Filter') instanceof PDFArray ? '' : ' ' + String(get('Filter') ?? '').slice(1)));
  }
  return [...found].sort();
}

try {
  await send({ op: 'load', html: page });
  const { value: rects } = await send({ op: 'eval', script: build });
  console.log('variant'.padEnd(48), 'top'.padEnd(15), 'middle'.padEnd(15), 'bottom'.padEnd(15), 'worst Δ', ' PDF draws it with');
  for (const [i, variant] of variants.entries()) {
    const file = join(out, `cell-${i + 1}.pdf`);
    await send({ op: 'pdf', rect: rects[i], path: file });
    execFileSync('pdftoppm', ['-r', '72', '-png', '-singlefile', file, join(out, `cell-${i + 1}`)]);
    const { data, info } = await sharp(join(out, `cell-${i + 1}.png`)).removeAlpha().raw().toBuffer({ resolveWithObject: true });
    let worst = 0;
    const samples = [0.1, 0.5, 0.9].map((t) => {
      const y = Math.round(t * (info.height - 1)), x = Math.round(info.width / 2);
      const pixel = [0, 1, 2].map((c) => data[(y * info.width + x) * 3 + c]);
      const expected = orange.map((c) => Math.round(c * (1 - variant.alpha(t))));
      worst = Math.max(worst, ...pixel.map((v, c) => Math.abs(v - expected[c])));
      return pixel.join(',');
    });
    console.log(variant.name.padEnd(48), ...samples.map((s) => s.padEnd(15)), String(worst).padStart(7), ' ' + (await contents(file)).join(', '));
  }
  console.log('expected', orange.map((c) => Math.round(c * (1 - fade(0.1)))).join(','), orange.map((c) => Math.round(c * (1 - fade(0.5)))).join(','),
    orange.map((c) => Math.round(c * (1 - fade(0.9)))).join(','), '(for the fading variants)');
} finally {
  runner.stdin.end();
}
