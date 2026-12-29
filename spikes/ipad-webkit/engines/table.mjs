// The runs of run.mjs as one table: node table.mjs BOOK  (median of the runs; in brackets the lowest and highest)
import { readdirSync, readFileSync } from 'node:fs';
const book = process.argv[2] ?? 'starter', folder = new URL('out/runs/', import.meta.url), median = (l) => l.toSorted((a, b) => a - b)[l.length >> 1], rows = {};
for (const engine of ['cef', 'webkit']) for (const file of readdirSync(folder).filter((f) => new RegExp(`^${book}-${engine}-\\d+\\.json$`).test(f))) {
  const run = JSON.parse(readFileSync(new URL(file, folder))), add = (row, value) => ((rows[row] ??= {})[engine] ??= []).push(value);
  for (const [name, list] of Object.entries(run.times)) add(name + ', ms', median(list));
  for (const m of run.memory) {
    add('memory: ' + m.at + ', MB', m.totalMB);
    const kinds = Object.entries(Object.groupBy(m.processes, (p) => /GPU/.test(p.name) ? 'GPU' : /WebContent|Renderer/.test(p.name) ? 'pages' : p.name === 'app' ? 'app' : 'rest'));
    if (process.argv[3]) for (const [kind, l] of kinds) add(`  ${m.at}: ${kind}, MB`, l.reduce((s, p) => s + p.footprintMB, 0));
  }
  const frames = JSON.parse(run.frames ?? '{}'); add('frame, median ms', frames.median); add('frame, worst ms', frames.worst);
}
const show = (l) => l ? `${Math.round(median(l))} (${Math.round(Math.min(...l))}–${Math.round(Math.max(...l))})` : '–';
console.log('| | CEF | WebKit |\n| --- | --- | --- |'); for (const [row, r] of Object.entries(rows)) console.log(`| ${row} | ${show(r.cef)} | ${show(r.webkit)} |`);
