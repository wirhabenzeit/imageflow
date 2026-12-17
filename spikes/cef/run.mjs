import { spawn, execFileSync } from 'node:child_process';
import { mkdtempSync, rmSync, readdirSync, copyFileSync } from 'node:fs';
import { createServer } from 'node:net';
import { tmpdir } from 'node:os';
import { resolve, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const cwd = fileURLToPath(new URL('../../', import.meta.url));
const webkit = process.argv.includes('--webkit');
const sidebar = process.argv.includes('--sidebar') || process.env.CANVAS_SIDEBAR === '1';
if (sidebar && (webkit || process.argv.includes('--electron') || process.env.CANVAS_FIXTURE)) {
  throw new Error('The native sidebar uses CEF and Node with generated previews. Remove --webkit, --electron and CANVAS_FIXTURE.');
}
if (sidebar) process.env.CANVAS_SIDEBAR = '1';
const engine = webkit ? 'webkit-canvas' : 'cef';
const binary = webkit ? 'CanvasWebKit' : 'CanvasCEF';
// WebKit defaults to the Node document service; `--node` selects it for CEF too.
// `--electron` keeps the hidden Electron worker and its captured previews for comparison.
const node = !process.argv.includes('--electron') && (sidebar || webkit || process.argv.includes('--node'));
const worker = node ? 'spikes/node-service/worker.mjs' : 'spikes/native-canvas/worker.mjs';
const cache = mkdtempSync(join(tmpdir(), 'imageflow-' + engine + '-'));
try {
  execFileSync('bash', [`spikes/${engine}/build.sh`], { cwd, stdio: 'inherit' });
  if (process.env.CANVAS_FIXTURE) {
    const fixture = resolve(process.env.CANVAS_FIXTURE);
    for (const name of readdirSync(fixture).filter(n => /^sheet-\d+\.png$/.test(n))) {
      copyFileSync(join(fixture, name), join(cache, name));
    }
  } else if (!node) {
    execFileSync(process.execPath, ['spikes/native-canvas/capture.mjs', cache], { cwd, stdio: 'inherit' });
  }
  delete process.env.CEF_PROBE_PORT;
  if (!webkit && process.env.CEF_SMOKE === '1') {
    const server = createServer();
    await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
    process.env.CEF_PROBE_PORT = String(server.address().port);
    await new Promise(resolve => server.close(resolve));
  }
  const app = spawn(join(cwd, `.build/${webkit ? engine : 'cef-canvas'}/${binary}.app/Contents/MacOS/${binary}`),
    [cache, process.execPath, join(cwd, worker), ...(webkit ? [] : ['--use-mock-keychain', '--disable-background-networking'])], { cwd, stdio: 'inherit' });
  await new Promise((done, fail) => {
    app.on('error', fail);
    app.on('exit', (code, signal) => code === 0 ? done() : fail(new Error(binary + ' exited ' + (signal ?? code))));
  });
} finally {
  rmSync(cache, { recursive: true, force: true });
}
