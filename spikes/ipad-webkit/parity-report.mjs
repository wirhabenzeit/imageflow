// Reads out/parity/report.json: what differs, per book and block of text.
import { readFileSync } from 'node:fs';
const report = JSON.parse(readFileSync(new URL('out/parity/report.json', import.meta.url)));
const verbose = process.argv.includes('-v');
const total = {};
for (const e of report) {
  const t = (total[e.book] ??= { sheets: 0, errors: 0, blocks: 0, lines: 0, blocksBrokenElsewhere: 0, linesDiffer: 0, countDiffers: 0, maxLineShift: 0, maxBoxShift: 0, structure: 0, off: [], mean: [], ready: [] });
  t.sheets++;
  if (e.error) { t.errors++; console.log('ERROR', e.book, e.sheet, e.error); continue; }
  t.off.push(e.pixels.off); t.mean.push(e.pixels.mean); t.ready.push(e.times.pictured);
  if (e.webkit.text.length !== e.chrome.text.length || e.webkit.boxes.length !== e.chrome.boxes.length) { t.structure++; console.log('STRUCTURE', e.book, e.sheet, e.webkit.text.length, e.chrome.text.length, e.webkit.boxes.length, e.chrome.boxes.length); }
  e.webkit.text.forEach((w, i) => {
    const c = e.chrome.text[i]; if (!c) return;
    t.blocks++; t.lines += c.lines.length;
    const a = w.lines.map((l) => l.text), b = c.lines.map((l) => l.text);
    if (a.join('\n') !== b.join('\n')) {
      t.blocksBrokenElsewhere++; if (a.length !== b.length) t.countDiffers++;
      const seen = new Set(a); t.linesDiffer += b.filter((x) => !seen.has(x)).length;
      if (verbose) { const k = b.findIndex((x, j) => x !== a[j]); console.log(`${e.book}/${e.sheet} ${w.hyphens} ${w.align} ${w.wrap} ${w.size} lines ${a.length}/${b.length}\n   webkit ${a[k]}\n   chrome ${b[k]}`); }
    } else w.lines.forEach((l, j) => { t.maxLineShift = Math.max(t.maxLineShift, Math.abs(l.at[1] + l.at[3] / 2 - c.lines[j].at[1] - c.lines[j].at[3] / 2)); });
  });
  if (e.webkit.boxes.length === e.chrome.boxes.length) e.webkit.boxes.forEach((w, i) => {
    const d = Math.max(...w.box.map((n, j) => Math.abs(n - e.chrome.boxes[i].box[j])));
    if (d > 2 && verbose) console.log('  box', e.book, e.sheet, w.name, w.box, e.chrome.boxes[i].box);
    t.maxBoxShift = Math.max(t.maxBoxShift, d);
  });
}
const median = (l) => l.toSorted((a, b) => a - b)[l.length >> 1];
console.table(Object.fromEntries(Object.entries(total).map(([k, t]) => [k, { ...t, off: median(t.off) + ' / ' + Math.max(...t.off), mean: median(t.mean) + ' / ' + Math.max(...t.mean), ready: Math.round(median(t.ready)) }])));
