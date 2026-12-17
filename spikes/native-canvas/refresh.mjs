// A controlled delay in the worker process, before asking Chromium for new artwork.
import { setTimeout } from 'node:timers/promises';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

await setTimeout(500);
const result = spawnSync(process.execPath, [
  fileURLToPath(new URL('capture.mjs', import.meta.url)), process.argv[2],
], { stdio: 'inherit' });
if (result.error) throw result.error;
process.exitCode = result.status ?? 1;
