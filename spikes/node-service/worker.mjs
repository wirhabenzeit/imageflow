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
//           {"id":5,"action":"sidebar","op":"move"|"swap"|"undo"|"redo"|"state",
//            "sheet":2,"target":3,"spread":"arriving"}  (indices include the cover at 0; target is final)
//   reply:  {"id":1,"sheet":3}
//           {"id":2,"sheet":3}   (no preview path; the native side renders previews from the URLs)
//           {"id":5,"sheet":3,"previews":[...],"sidebar":{"ids":[...],"movable":[...],"swappable":[...],"canUndo":true,"canRedo":false}}
//   CANVAS_SIDEBAR=1 also includes sidebar metadata in the id=0 hello and finish replies.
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

const sidebarEnabled = process.env.CANVAS_SIDEBAR === '1';
let backend;
let service;
let mounted = false;
let active;
let sheetList = [];
let editorSheet;
let refreshPending = false;
let cleaned = false;

async function cleanup() {
  if (cleaned) return;
  cleaned = true;
  if (service) await Promise.resolve(service.close()).catch(console.error);
  else if (backend) await Promise.resolve(backend.close?.()).catch(console.error);
  service = undefined;
  backend = undefined;
}

async function refreshEditor(sheet) {
  if (editorSheet === sheet) {
    const other = sheetList.findIndex((_, index) => index !== sheet);
    if (other >= 0) {
      // service.select() returns its cached ready state for the same sheet index; bounce through another
      // sheet so the browser remounts this spread from the saved revision.
      await service.select(other);
      editorSheet = other;
      await service.select(sheet);
      editorSheet = sheet;
      return;
    }
    // A one-sheet book cannot bounce; projectChanged has reloaded the editor, wait for it to settle.
    await service.finish();
    return;
  }
  await service.select(sheet);
  editorSheet = sheet;
}

async function handleCommand(command) {
  const { id, action, sheet } = command;
  try {
    if (!Number.isInteger(sheet) || !sheetList[sheet]) throw new Error('Invalid spread');
    if (action === 'open') {
      if (!mounted) {
        await service.ready(sheet);
        mounted = true;
        editorSheet = sheet;
        refreshPending = false;
      } else if (refreshPending) {
        refreshPending = false;
        await refreshEditor(sheet);
      } else {
        await service.select(sheet);
        editorSheet = sheet;
      }
      active = sheet;
      return { id, sheet };
    }
    if (action === 'sidebar') {
      const op = command.op;
      if (op !== 'move' && op !== 'swap' && op !== 'undo' && op !== 'redo' && op !== 'state') {
        throw new Error('Unknown sidebar action.');
      }
      if (op !== 'state' && active !== undefined) throw new Error('Finish the active editor before changing the book.');
      const result = await backend.call('sidebar', [{ op, sheet, target: command.target, spread: command.spread }]);
      if (result.error) throw new Error(result.error);
      const { sheet: selected, sidebar, changed } = result.value;
      sheetList = sidebar.ids;
      if (changed) {
        refreshPending = true;
        // Wait for the editor to receive and render the projectChanged event before replying. The native
        // host opens the selected sheet as soon as this reply arrives.
        if (mounted) await service.finish().catch((error) => console.error('ImageFlow sidebar refresh failed: ' + (error instanceof Error ? error.message : String(error))));
      }
      return { id, sheet: selected, previews: await previewURLs(), sidebar };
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
      if (mounted) editorSheet = finished;
      let sidebar;
      if (sidebarEnabled) {
        const state = await backend.call('sidebar', [{ op: 'state', sheet: finished }]);
        if (state.error) throw new Error(state.error);
        sidebar = state.value.sidebar;
        sheetList = sidebar.ids;
      }
      const reply = { id, sheet: finished, preview: (await previewURLs())[finished] };
      if (sidebar) reply.sidebar = sidebar;
      return reply;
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

let initialSidebar;
if (sidebarEnabled) {
  const state = await backend.call('sidebar', [{ op: 'state', sheet: 0 }]);
  if (state.error) throw new Error(state.error);
  initialSidebar = state.value.sidebar;
  sheetList = initialSidebar.ids;
}
process.stdout.write(JSON.stringify({ id: 0, url: service?.url, previews: await previewURLs(), ...(initialSidebar ? { sidebar: initialSidebar } : {}) }) + '\n');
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
