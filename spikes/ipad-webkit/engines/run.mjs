// Runs the bench by LaunchServices, so that macOS holds it responsible for its engine's processes: node run.mjs BOOK ROUNDS [cef webkit]  → out/runs/*.json
// GAP=app in the environment: WebKit with the Mac app's own pages (mac/Sources/WebPages) in place of the spike's.
import { execFileSync } from 'node:child_process';
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
const here = fileURLToPath(new URL('.', import.meta.url)), [book = 'starter', rounds = '1', ...only] = process.argv.slice(2);
mkdirSync(here + 'out/runs', { recursive: true });
for (let round = 0; round < Number(rounds); round++) for (const engine of round % 2 ? ['webkit', 'cef'] : ['cef', 'webkit']) {
  if (only.length && !only.includes(engine)) continue;
  const out = `${here}out/runs/${book}-${engine}-${round}${process.env.PROBE ?? ''}`;
  writeFileSync(out + '.json', '');
  execFileSync('open', ['-n', '-W', '--stdout', out + '.json', '--stderr', out + '.err', ...(process.env.GAP ? ['--env', 'GAP=' + process.env.GAP] : []), here + 'out/Bench.app', '--args', engine, book, ...(process.env.PROBE ? [process.env.PROBE] : [])], { timeout: 90000 });
  const r = JSON.parse(readFileSync(out + '.json')), median = (l) => l?.toSorted((a, b) => a - b)[l.length >> 1];
  console.log(engine, round, Object.entries(r.times).map(([k, v]) => `${k} ${median(v)}`).join(' | '));
  console.log('   ', r.frames, r.memory.map((m) => `${m.at}: ${m.totalMB} MB [${m.processes.map((p) => p.name.replace('ImageFlow Helper', 'H') + ' ' + Math.round(p.footprintMB) + '/' + p.cpuMs).join(', ')}]`).join('\n    '), r.notes.filter((n) => /FAIL|occl|TOLD|REST|TEMPLATE|EVENTS/.test(n)).join());
}
