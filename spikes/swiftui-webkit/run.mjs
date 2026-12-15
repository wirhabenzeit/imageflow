// Bundles one of the spike's Node steps with esbuild (as scripts/test-unit.mjs does for tests) and runs it.
//
//   node spikes/swiftui-webkit/run.mjs dump <book folder> <out folder>
//   node spikes/swiftui-webkit/run.mjs postprocess <out folder> <pdf>
//   node spikes/swiftui-webkit/run.mjs sample <out folder>          # copies the starter sample book (SAMPLE=…), then dumps it
//   node spikes/swiftui-webkit/run.mjs chromium <dump folder> <out.pdf> [--cover]   # the app's own export, for comparison
import { spawnSync } from 'node:child_process';
import { mkdtemp } from 'node:fs/promises';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { build } from 'esbuild';
import { copySample } from '../../desktop/sample-book.mjs';

const here = fileURLToPath(new URL('.', import.meta.url));
const root = join(here, '../..');
const [step, ...args] = process.argv.slice(2);
const entries = { dump: 'dump-book.ts', postprocess: 'postprocess.ts', chromium: 'chromium-baseline.ts' };
// Electron for the baseline: this checkout's, or ELECTRON (a worktree may not have downloaded it).
const electron = process.env.ELECTRON ?? join(root, 'node_modules/electron/dist/Electron.app/Contents/MacOS/Electron');

async function run(name, argv) {
  const outfile = join(root, '.build', 'swiftui-webkit', name + '.mjs');
  await build({ entryPoints: [join(here, entries[name])], outfile, bundle: true, platform: 'node', format: 'esm',
    packages: 'external', logLevel: 'warning', external: ['electron'] });
  const env = { ...process.env };
  delete env.ELECTRON_RUN_AS_NODE;
  const command = name === 'chromium' ? [electron, [outfile, ...argv]] : [process.execPath, [outfile, ...argv]];
  const { status, error } = spawnSync(command[0], command[1], { stdio: 'inherit', env });
  if (error) throw error;
  if (status) process.exit(status);
}

if (step === 'sample') {
  const book = join(await mkdtemp(join(root, '.build', 'swiftui-webkit-sample-')), 'Starter.imageflow');
  await copySample(join(root, 'sample', process.env.SAMPLE ?? 'starter'), book);
  await run('dump', [book, args[0]]);
} else if (entries[step]) {
  await run(step, args);
} else {
  console.error('Usage: run.mjs dump|postprocess|sample …');
  process.exit(1);
}
