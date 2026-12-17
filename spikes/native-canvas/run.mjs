// Run from any directory. Keep all generated artwork outside the source tree.
import { spawnSync } from 'node:child_process';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = fileURLToPath(new URL('.', import.meta.url));
const root = join(here, '../..');
const capture = join(here, 'capture.mjs');
function run(command, args, env = {}) {
  const result = spawnSync(command, args, { cwd: root, stdio: 'inherit', env: { ...process.env, ...env } });
  if (result.error) throw result.error;
  if (result.status !== 0) throw new Error(command + ' exited with ' + (result.signal ?? result.status));
}
const cache = mkdtempSync(join(tmpdir(), 'native-canvas-'));
try {
  run('swift', ['build', '--package-path', here, '-c', 'release']);
  run(process.execPath, [capture, cache]);
  run(join(here, '.build/release/NativeCanvas'), [cache], {
    CANVAS_NODE: process.execPath, CANVAS_WORKER: join(here, 'worker.mjs'), CANVAS_CAPTURE: join(here, 'refresh.mjs'),
  });
} finally {
  rmSync(cache, { recursive: true, force: true });
}
