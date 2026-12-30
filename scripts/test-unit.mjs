import { spawnSync } from 'node:child_process';
import { readdir, rm } from 'node:fs/promises';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { build } from 'esbuild';

// Unit tests of the TypeScript code: each tests/*.test.ts is bundled with esbuild and run by node's test runner.
const root = fileURLToPath(new URL('../', import.meta.url));
const out = join(root, '.build', 'unit');
await rm(out, { recursive: true, force: true });
// `--timings` prints the time of each file and of the slowest tests at the end (scripts/test-timings-reporter.mjs).
const timings = process.argv.includes('--timings');
// Other arguments name the test files to run (`node scripts/test-unit.mjs edit-bar layouts`, or their paths), for a quick
// run while working on one area; without any, every file runs.
const named = process.argv.slice(2).filter((arg) => !arg.startsWith('--'))
  .map((arg) => arg.split('/').pop().replace(/(\.test)?(\.ts)?$/, '') + '.test.ts');
const all = (await readdir(join(root, 'tests'))).filter((name) => name.endsWith('.test.ts'));
const unknown = named.filter((name) => !all.includes(name));
if (unknown.length) throw new Error('No such test file in tests/: ' + unknown.join(', ') + '.');
const tests = named.length ? named : all;
await build({
  entryPoints: tests.map((name) => join(root, 'tests', name)), outdir: out, outExtension: { '.js': '.mjs' },
  bundle: true, platform: 'node', format: 'esm', packages: 'external', logLevel: 'warning',
});
const { status } = spawnSync(process.execPath, ['--test', ...(timings ? [
  '--test-reporter=spec', '--test-reporter-destination=stdout',
  '--test-reporter=' + new URL('./test-timings-reporter.mjs', import.meta.url).href, '--test-reporter-destination=stdout',
] : []), ...tests.map((name) => join(out, name.replace(/\.ts$/, '.mjs')))], { stdio: 'inherit' });
process.exit(status ?? 1);
