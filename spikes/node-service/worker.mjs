// Node-service worker: same stdin/stdout JSON-line protocol as spikes/native-canvas/worker.mjs --cef,
// but with no Electron process at all. The document lives in the plain-Node backend; the editor is
// served over loopback for whatever browser (CEF/WebKit) the native app hosts.
//
// Usage: node spikes/node-service/worker.mjs OUTPUT_DIRECTORY
//   stdout: {"id":0,"url":"http://127.0.0.1:PORT/s/SECRET/"}
//   stdin:  {"id":1,"action":"open","sheet":3}
//           {"id":2,"action":"finish","sheet":3}
//           {"id":3,"action":"probe","sheet":3}   (CEF_SMOKE=1 only)
//           {"id":4,"action":"reload","sheet":3}  (re-read the book and rebuild its template)
//   reply:  {"id":1,"sheet":3}
//           {"id":2,"sheet":3}   (no preview path; the native side renders previews from the URLs)
import { spawnSync } from 'node:child_process';
import { mkdir } from 'node:fs/promises';
import { resolve, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { createInterface } from 'node:readline';

function usage(message) {
  if (message) console.error(message);
  console.error('Usage: node spikes/node-service/worker.mjs OUTPUT_DIRECTORY');
  process.exit(2);
}

// The native host passes the CEF worker's `--cef` flag; it means nothing here.
const args = process.argv.slice(2).filter((arg) => arg !== '--cef');
if (args.length !== 1 || !args[0] || args[0].startsWith('-')) usage();
const outputDirectory = resolve(args[0]);
const buildScript = fileURLToPath(new URL('./build.mjs', import.meta.url));
const built = spawnSync(process.execPath, [buildScript], { stdio: ['ignore', 'ignore', 'inherit'] });
if (built.error) {
  console.error(built.error instanceof Error ? built.error.message : String(built.error));
  process.exit(1);
}
if (built.status !== 0) process.exit(built.status ?? 1);

const { createNodeBackend } = await import('./backend.generated.mjs');
const { startEditor } = await import('../cef/server.mjs');

let backend;
let service;
let mounted = false;
let active;
let sheetList = [];
let cleaned = false;

async function cleanup() {
  if (cleaned) return;
  cleaned = true;
  if (service) await Promise.resolve(service.close()).catch(console.error);
  else if (backend) await Promise.resolve(backend.close?.()).catch(console.error);
  service = undefined;
  backend = undefined;
}

async function handleCommand({ id, action, sheet }) {
  try {
    if (!Number.isInteger(sheet) || !sheetList[sheet]) throw new Error('Invalid spread');
    if (action === 'open') {
      if (!mounted) await service.ready(sheet);
      else await service.select(sheet);
      mounted = true;
      active = sheet;
      return { id, sheet };
    }
    if (action === 'reload') {
      const reloaded = await backend.call('reload', []);
      if (reloaded.error) throw new Error(reloaded.error);
      if (mounted && active !== undefined) await service.select(active);
      return { id, sheet, ...(reloaded.value?.templateHash ? { templateHash: reloaded.value.templateHash } : {}) };
    }
    if (action === 'probe' && process.env.CEF_SMOKE === '1') {
      const { probe } = await import('../cef/probe.mjs');
      const { sampleMemory } = await import('../cef/memory.mjs');
      sampleMemory();
      await probe(Number(process.env.CEF_PROBE_PORT), join(outputDirectory, '..', 'sheet-004.png'));
      return { id, sheet };
    }
    if (action === 'finish') {
      const saved = await service.finish();
      active = undefined;
      const finished = Number.isInteger(saved?.sheet) ? saved.sheet : sheet;
      return { id, sheet: finished, preview: (await previewURLs())[finished] };
    }
    throw new Error('Unknown editor action');
  } catch (error) {
    active = undefined;
    return { id, error: error instanceof Error ? error.message : String(error) };
  }
}

// Render URLs the native side snapshots for its sheet previews, at the current revision.
async function previewURLs() {
  const current = await backend.call('currentProject', []);
  const revision = current.value.id;
  return sheetList.map((spread) => service.origins.render + '/render/' + revision + '?view=sheet&spread=' + encodeURIComponent(spread));
}

let stopping = false;
async function stop(exitCode) {
  if (stopping) return;
  stopping = true;
  await cleanup();
  process.exit(exitCode);
}
process.on('SIGINT', () => { void stop(130); });
process.on('SIGTERM', () => { void stop(143); });
process.stdout.on('error', () => {});

try {
  await mkdir(outputDirectory, { recursive: true });
  backend = await createNodeBackend();
  const current = await backend.call('currentProject', []);
  if (current.error || !current.value) throw new Error('Could not read the opened book: ' + (current.error ?? JSON.stringify(current)));
  const summary = current.value;
  sheetList = [...(summary.project.cover ? ['.cover'] : []), ...summary.project.spreads.map((spread) => spread.id)];
  if (!sheetList.length) throw new Error('The starter book has no sheets.');
  service = await startEditor(backend);
  // stderr for diagnostics (stdout is the JSON protocol); smoke.mjs reads the disposable copy path here.
  console.error('ImageFlow node-service book: ' + backend.bookFolder);
} catch (error) {
  console.error(error instanceof Error ? error.message : error);
  await cleanup();
  process.exit(1);
}

process.stdout.write(JSON.stringify({ id: 0, url: service?.url, previews: await previewURLs() }) + '\n');
const lines = createInterface({ input: process.stdin, crlfDelay: Infinity });
try {
  for await (const rawLine of lines) {
    const line = rawLine.trim();
    if (!line) continue;
    let command;
    try {
      command = JSON.parse(line);
    } catch (error) {
      process.stdout.write(JSON.stringify({ id: null, error: 'Invalid JSON: ' + (error instanceof Error ? error.message : String(error)) }) + '\n');
      continue;
    }
    const reply = await handleCommand(command);
    process.stdout.write(JSON.stringify(reply) + '\n');
  }
} finally {
  lines.close();
  await cleanup();
}
