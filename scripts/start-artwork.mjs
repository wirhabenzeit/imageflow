import { spawn } from 'node:child_process';
import { existsSync } from 'node:fs';
import { mkdir } from 'node:fs/promises';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import electron from 'electron';
import { copySample } from '../desktop/sample-book.mjs';
import { stageDesktop } from './stage-desktop.mjs';

// Separate profile, sample and staged app so testing never replaces the normal desktop build or the user's book.
const root = fileURLToPath(new URL('../', import.meta.url));
const work = join(root, '.build', 'artwork-poc');
const destination = join(work, 'desktop');
const sample = join(work, 'Artwork Preview.imageflow');
await mkdir(work, { recursive: true });
if (!existsSync(sample)) await copySample(join(root, 'sample', 'starter'), sample);
if (!process.argv.includes('--staged')) await stageDesktop({ destination });
const child = spawn(electron, [destination, '--user-data-dir=' + join(work, 'profile'), sample], {
  stdio: 'inherit', env: { ...process.env, ELECTRON_RUN_AS_NODE: undefined },
});
child.on('exit', code => { process.exitCode = code ?? 1; });
