// The app's document service: one plain Node process, started by the app, that owns the open book and serves
// the editor to the app's embedded browser. It speaks JSON lines on stdin/stdout.
//
// Usage: node mac/service/worker.mjs OUTPUT_DIRECTORY
//   stdout: {"id":0,"url":"http://127.0.0.1:PORT/s/SECRET/","previews":[...],"sidebar":{...},"revision":"...",
//           "history":{...},"assets":{"photos":[...],"texts":[...]}}
//   stdin:  {"id":1,"action":"open","sheet":3}
//           {"id":2,"action":"finish","sheet":3}
//           {"id":3,"action":"reload","sheet":3}  (re-read the book and rebuild its template)
//           {"id":4,"action":"sidebar","op":"move"|"swap"|"undo"|"redo"|"state"|"add"|"duplicate"|"delete"|"start"|"end"|"format",
//            "sheet":2,"target":3,"spread":"arriving"}  (indices include the cover at 0; target is final)
//           {"id":5,"action":"assets","op":"state"}  (the native asset strip's view of the book; sheet optional)
//           {"id":10,"action":"import","op":"files","sheet":2,"paths":["/…/IMG_4032.jpg","/…/notes.md"],
//            "mode":"copy"|"link"}  (imports what the host's Import… panel chose or a drop delivered, copy into
//            the book or linked, after the live editor finished)
//           {"id":11,"action":"import","op":"provided","sheet":2,"locators":[{provider:"photos",cloud:…,
//            local:…}|{provider:"lightroom",catalog:…,uuid:…}]}  (photos without a file the host named: the
//            Photos picker's, resolved in the app process, or the Lightroom plugin's selection)
//           {"id":12,"action":"source","op":"lightroom-state"|"lightroom-selection"|"show-lightroom"|"launch",
//            "sheet":2,"keys":["photo:ph-…"]}  (Lightroom Classic through the plugin bridge; only the plugin's
//            connection and jobs, never a dialog)
//           {"id":13,"action":"source","op":"locate","sheet":2,"key":"photo:ph-…","path":"/…/moved.jpg"}
//           {"id":14,"action":"source","op":"locate-folder","sheet":2,"folder":"/…/ originals"}  (repairs a
//            missing source with the file or folder the host's panel chose, once the live editor finished)
//           {"id":17,"action":"source","op":"remove","sheet":2,"keys":["photo:ph-…","markdown:tx-…","file:fl-…"]}
//            (Remove from Book: one undoable step; "rename","key":"markdown:tx-…","name":"Intro" renames the book's
//            own copy, not undoable like Electron's; "new-text","name":"Captions" adds an empty Markdown text)
//           {"id":6,"action":"layouts","op":"state","sheet":2,"page":"left"|"right"?}  (the native layout
//            picker's view of a sheet; a read, so it is allowed while a sheet is open)
//           {"id":7,"action":"layouts","op":"switch","sheet":2,"definition":"opener","page":"left"|"right"?}
//            (changes the sheet's layout like the editor's Inspector; "definition" is a choice ID from the
//            state — a layout ID, or "__blank__" to split a full facing sheet's page off as a blank page)
//           {"id":8,"action":"inspector","op":"state","sheet":2,"page":"left"|"right"?,"spread"?,"box"?,"attached"?}
//            (the native Inspector's view of a sheet: family choices, the layout's settings and the book's, with
//            conditions; with a box it also carries the selected photo's state, its box settings, caption and
//            attached marked fields; a read, allowed while a sheet is open)
//           {"id":9,"action":"inspector","op":"set","sheet":2,"key":"columns","value":3,"page"?,"scope":"spread"|"document"?}
//            or {"action":"inspector","op":"set","sheet":2,"path":"boxes.hero.caption","value":true,"box":"hero",
//            "attached"?:[paths],"spread"?,"page"?} or {"action":"inspector","op":"replacePhoto","sheet":2,
//            "photo":"island","box":"hero","spread"?,"page"?,"attached"?:[paths]} (sets one setting or replaces the
//            selected box's photo as one undoable step; the value must satisfy the declaration; waits for the active
//            editor to finish, like layouts switch)
//           {"id":15,"action":"export","op":"render","sheet":2,"surface":"content"|"cover"?}  (starts the print
//            export's background job; the reply only says it started — progress arrives as
//            {"id":null,"progress":{"text":"Rendering spreads…","done"?,"total"?,"cancel"?}} lines, the finished
//            render as {"id":null,"export":{"token":"…","path":"staged.pdf","warnings":[…],"errors":[…]}}; then
//            {"id":16,"action":"export","op":"commit","token":"…","path":"/…/Book.pdf"} saves it, or
//            {"action":"export","op":"discard","token":"…"} drops it, and {"action":"export","op":"cancel"} stops
//            a running render)
//           {"id":17,"action":"check","op":"run","sheet":2}  (starts the authoring check's background job; its
//            report arrives as {"id":null,"check":{"state":"ready","revision":"…","issues":[…]}} — one job at a
//            time, a second request queues a re-run)
//           {"id":18,"action":"bookInfo"}  (the book's title, whether it has a cover, and its sheets' print size
//            in mm; also rides the id=0 startup reply as "book")
//   reply:  {"id":1,"sheet":3}
//           {"id":2,"sheet":3,"preview":"http://...","sidebar":{...},"revision":"...","affectedSpreadIDs":[...],
//            "history":{...},"assets":{...}}
//           {"id":4,"sheet":3,"previews":[...],"sidebar":{"ids":[...],"movable":[...],"swappable":[...],"canUndo":true,"canRedo":false},
//            "revision":"...","affectedSpreadIDs":[...],"history":{"canUndo":true,"canRedo":false,"undo":"...","redo":"..."},
//            "assets":{...}}
//           {"id":5,"revision":"...","assets":{...}}
//           {"id":6,"sheet":2,"layouts":{"spreadId":"coast","page":null,"current":"opener","previewKey":"...",
//            "batchRenderURL":"http://127.0.0.1:PORT/render/REV?view=layouts&spread=coast&page=left&sentinel=...",
//            "choices":[{"id":"opener","label":"Chapter opener","allowed":true,"span":"spread","consequence":"",
//            "aspectRatio":1.5},...]},"revision":"..."}
//           {"id":8,"sheet":2,"inspector":{"spreadId":"coast","page":null,"title":"Spread settings","readOnly":false,
//            "familyChoices":[{"family":"grid","label":"Grid size","tag":"size","current":"2x2","options":[{"value":"2x2",
//            "label":"2 × 2","definition":"grid-2x2"},...]}],"sections":[{"title":null,"description":null,"when":null,
//            "fields":[{"key":"gap","scope":"spread","label":"Gap","description":null,"kind":"number","value":4,
//            "defaultValue":4,"min":0,"max":20,"step":1,"unit":"mm","when":null}]}],"values":{"gap":4},
//            "documentValues":{...}},"revision":"..."}
//           {"id":9,"sheet":2,"previews":[...],"sidebar":{...},"assets":{...},"layouts":{...},"inspector":{...},
//            "revision":"...","affectedSpreadIDs":["coast"],"history":{...}}
//           {"id":7,"sheet":2,"previews":[...],"sidebar":{...},"assets":{...},"layouts":{...},"revision":"...",
//            "affectedSpreadIDs":["coast"],"history":{"canUndo":true,"undo":"Panorama"}}
//   A book changed from outside (another editor, a sync, an agent) is loaded again and reported unasked, between
//   replies: {"id":null,"changed":{"building":true,"quiet":true?}} while it loads ("quiet": only texts, photos or
//   files changed), then either {"id":null,"changed":{"error":"…"}} (it does not load; the book shown stays) or
//   {"id":null,"changed":{},"revision":"...","previews":[...],"sidebar":{...},"history":{...},"assets":{...},
//   "book":{...}}. The embedded editor hears the same changes itself and keeps the mounted spread. A sidebar edit,
//   layouts switch or inspector edit may carry "revision", the latest one the sender has seen: it is refused when
//   project.json or photos.json changed from outside after it, as its sheet index may name another sheet.
//   A start that fails (such as a book another session holds the writer lock for) sends {"id":0,"error":"..."}
//   and exits 1. The process ends when stdin closes or on SIGINT, SIGTERM or SIGHUP: it finishes a live editor,
//   closes the book and releases its writer lock (IMAGEFLOW_EDIT; see backend.ts).
//   Errors reply {"id":N,"error":"..."} (or {"id":null,...} for a command that carried no usable id). Previews
//   are render URLs the app captures in its own browser. revision is the saved book's authoritative render
//   revision; affectedSpreadIDs are the spreads whose previews an edit invalidated (undo/redo list every
//   spread); history carries canUndo/canRedo and the undo/redo labels. assets is the strip's view of the
//   book — every photo and text with local thumbnail/original paths, ratings, flags and usage — and rides
//   along every reply that can follow a book change: startup, finish, sidebar, layouts switch and reload,
//   plus the assets command for an explicit refresh. Each photo's thumbnailPath is a readable file on disk,
//   so the host decodes it without an HTTP round-trip; originalPath feeds macOS Quick Look. layouts is the
//   native picker's view of one sheet (#535): the editor's own choices with what each switch would do, and
//   batchRenderURL — valid for the render origin's session cookie — drawing every choice as one tile per
//   layout in a single page load, its tiles in choices order, so the host's preview browser can capture
//   them without a round-trip per layout. A layouts switch is a book change: it waits for the active editor
//   to finish (like sidebar) and, once committed, makes the next open reload the live editor. An import or
//   source repair is a book change too, with the same reply as a sidebar command plus message — the notice
//   the Electron status bar shows (src/import-feedback.ts, the locate counts) — while the Lightroom source
//   queries answer {lightroom:{…}} (the connection) or {selection:{…}} (the photos selected in Lightroom).
import { spawnSync } from 'node:child_process';
import { copyFile, mkdir, open, readFile, rm } from 'node:fs/promises';
import { createHash, randomUUID } from 'node:crypto';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { createInterface } from 'node:readline';

function usage(message) {
  if (message) console.error(message);
  console.error('Usage: node mac/service/worker.mjs OUTPUT_DIRECTORY');
  process.exit(2);
}

const args = process.argv.slice(2);
if (args.length !== 1 || !args[0] || args[0].startsWith('-')) usage();
const outputDirectory = resolve(args[0]);

// stdout is the JSON-lines protocol and nothing else may ever write there: one stray console.log from the
// backend or a dependency would interleave with a reply and corrupt the stream. Keep the real writer for
// protocol lines, route every other stdout write to stderr, and send log/info/debug to stderr as well.
const protocolWrite = process.stdout.write.bind(process.stdout);
process.stdout.write = (chunk, encoding, callback) => {
  if (typeof encoding === 'function') return process.stderr.write(chunk, encoding);
  return process.stderr.write(chunk, callback);
};
console.log = console.error;
console.info = console.error;
console.debug = console.error;

// Concurrent worker launches all bundle the same backend into one shared backend.generated.mjs. Serialize
// the build with a machine-local lock keyed to this checkout, then import this process's own copy under a
// unique name (in the same folder, so the bundle's import.meta-relative paths still resolve): another
// launch's rebuild can then never rewrite the module this worker is loading, since Node caches ESM by URL.
const serviceDirectory = fileURLToPath(new URL('./', import.meta.url));
const buildScript = join(serviceDirectory, 'build.mjs');
const generatedBundle = join(serviceDirectory, 'backend.generated.mjs');
const backendBundle = join(serviceDirectory, 'backend.generated.' + process.pid + '-' + randomUUID() + '.mjs');
const buildLockPath = join(tmpdir(), 'imageflow-backend-build-' +
  createHash('sha256').update(serviceDirectory).digest('hex').slice(0, 16) + '.lock');

function processIsAlive(pid) {
  try { process.kill(pid, 0); return true; }
  catch (error) { return error?.code !== 'ESRCH'; }
}

async function buildBackendBundle() {
  const built = spawnSync(process.execPath, [buildScript], { stdio: ['ignore', 'ignore', 'inherit'] });
  if (built.error) {
    throw new Error(built.error instanceof Error ? built.error.message : String(built.error));
  }
  if (built.status !== 0) {
    throw new Error('Building the document service backend failed with exit code ' + (built.status ?? 1) + '.');
  }
  await copyFile(generatedBundle, backendBundle);
}

async function withBuildLock(task) {
  const sleep = (ms) => new Promise((wake) => setTimeout(wake, ms));
  for (let attempt = 0; ; attempt++) {
    let handle;
    try {
      handle = await open(buildLockPath, 'wx');
    } catch (error) {
      if (error?.code !== 'EEXIST') throw error;
      // Somebody else holds the lock. Steal it only once its holder is gone (or its file has been unreadable
      // for a long while); otherwise wait, and after a generous grace period build without the lock rather
      // than refuse to launch the app.
      let stale = false;
      try {
        const pid = Number((await readFile(buildLockPath, 'utf8')).trim());
        stale = !Number.isInteger(pid) || pid <= 0 || !processIsAlive(pid);
      } catch { stale = attempt >= 40; }
      if (stale) await rm(buildLockPath, { force: true }).catch(() => {});
      else if (attempt >= 120) {
        console.error('ImageFlow document service waited too long for the backend build lock; building without it.');
        return await task();
      } else await sleep(250);
      continue;
    }
    try {
      await handle.writeFile(process.pid + '\n');
    } catch (error) {
      await handle.close().catch(() => {});
      await rm(buildLockPath, { force: true }).catch(() => {});
      throw error;
    }
    await handle.close();
    try {
      return await task();
    } finally {
      await rm(buildLockPath, { force: true }).catch(() => {});
    }
  }
}

try {
  await withBuildLock(buildBackendBundle);
} catch (error) {
  console.error(error instanceof Error ? error.message : String(error));
  process.exit(1);
}
const { createNodeBackend } = await import(pathToFileURL(backendBundle).href);
// The module and everything it pulled in is now in memory; this process's private copy can go.
await rm(backendBundle, { force: true }).catch(() => {});
const { startEditor } = await import('./editor-server.mjs');
let backend;
let service;
let mounted = false;
let active;
let sheetList = [];
// The cover is the first sheet whenever the format has one, and the editor server numbers the sheets the same way.
function setSheets(sidebar) {
  sheetList = sidebar.ids;
}
const editorSheet = (sheet) => sheet;
const sidebarSheet = (sheet) => sheet;
let refreshPending = false;
let cleaning;
let lastRevision;
// Settles once startup has either a backend to close or has failed: closing waits for it, so a signal that arrives
// while the book is being opened cannot leave its writer lock half taken.
let startupDone;
const started = new Promise((resolve) => { startupDone = resolve; });

function historyMetadata(history) {
  const undo = typeof history?.undo === 'string' ? history.undo : undefined;
  const redo = typeof history?.redo === 'string' ? history.redo : undefined;
  const reset = typeof history?.reset === 'string' ? history.reset : undefined;
  return {
    canUndo: !!undo,
    canRedo: !!redo,
    ...(undo ? { undo } : {}),
    ...(redo ? { redo } : {}),
    ...(reset ? { reset } : {}),
  };
}

// The native asset strip's view of the open book: photos and texts with local thumbnail files the host
// decodes straight from disk, the originals' paths for Quick Look, ratings, flags and readable usage.
async function assetsForReply() {
  try {
    const result = await backend.call('assets', []);
    if (result.error) throw new Error(result.error);
    return result.value;
  } catch (error) {
    // A strip refresh must never fail a command that changed the book; the host keeps its last assets.
    console.error('ImageFlow document service could not read the book’s assets:', error);
    return undefined;
  }
}

async function currentRevision() {
  if (lastRevision) return lastRevision;
  const current = await backend.call('currentProject', []);
  return current.value?.id;
}

// What the app needs to know about the book as a whole: its title (the export panel's default name), whether
// it has a cover (the export menu's cover item), and the print size of its sheets in mm (zoom to actual size).
// Never fails a reply that carries it; the app falls back without it.
async function bookInfoForReply() {
  try {
    const result = await backend.call('bookInfo', []);
    if (result.error) throw new Error(result.error);
    return result.value;
  } catch (error) {
    console.error('ImageFlow document service could not read the book’s print sizes:', error);
    return undefined;
  }
}

// One thing at a time: commands and outside changes both read and set the sheet list, the revision and the live
// sheet. Changes wait for the startup reply.
let turn = started;
function inTurn(task) {
  const next = turn.then(task);
  turn = next.catch((error) => console.error('ImageFlow document service:', error));
  return next;
}

// An outside change of the book, as the app refreshes from it: what a reload command and a sidebar command answer.
async function reportBookChange(change) {
  // Nobody is left to tell once the worker is closing.
  if (cleaning) return;
  if (!('value' in change)) {
    const changed = 'error' in change ? { error: change.error } : { building: true, ...(change.quiet ? { quiet: true } : {}) };
    protocolWrite(JSON.stringify({ id: null, changed }) + '\n');
    return;
  }
  try {
    const state = await backend.call('sidebar', [{ op: 'state', sheet: 0 }]);
    if (state.error) throw new Error(state.error);
    const { sidebar, revision, history } = state.value;
    // The live editor keeps its spread, wherever that is now.
    const spread = active === undefined ? undefined : sheetList[active];
    setSheets(sidebar);
    if (spread !== undefined) {
      const moved = sheetList.indexOf(spread);
      active = moved < 0 ? undefined : moved;
    }
    lastRevision = revision;
    protocolWrite(JSON.stringify({
      id: null, changed: {}, revision, previews: await previewURLs(revision), sidebar, history,
      assets: await assetsForReply(), book: await bookInfoForReply(),
    }) + '\n');
  } catch (error) {
    protocolWrite(JSON.stringify({ id: null, changed: { error: error instanceof Error ? error.message : String(error) } }) + '\n');
  }
}

// Long jobs (a print export, an authoring check) report beside the command stream, as unattributed lines the app
// routes to its progress and job state: progress while one runs, then its result — a staged PDF with its
// findings, or a check's report. The `id` is null so the lines can never match a pending command.
function forwardServiceEvents() {
  if (typeof backend.setJobListener !== 'function') return;
  backend.setJobListener((event) => {
    if (event.kind === 'progress') {
      const { text, done, total, cancel } = event;
      protocolWrite(JSON.stringify({
        id: null, progress: { text, ...(Number.isInteger(done) && Number.isInteger(total) ? { done, total } : {}),
          ...(cancel ? { cancel: true } : {}) },
      }) + '\n');
    } else if (event.kind === 'exportDone') {
      const { kind: _kind, token, ...outcome } = event;
      protocolWrite(JSON.stringify({ id: null, export: { token, ...outcome } }) + '\n');
    } else if (event.kind === 'checkDone') {
      protocolWrite(JSON.stringify({ id: null, check: event.report }) + '\n');
    } else if (event.kind === 'bookChanged') {
      // At once, not in turn: a command queued after the change must reload the mounted page at this revision.
      if (event.change.value) lastRevision = event.change.value.id;
      void inTurn(() => reportBookChange(event.change));
    }
  });
}

// One close for every way out; a second caller (a signal during a close) waits for the same one.
function cleanup() {
  cleaning ??= closeAll();
  return cleaning;
}

async function closeAll() {
  await started;
  // The app finishes its editor before it quits. Otherwise ask the page once: it saves if it is still there.
  if (service && active !== undefined) {
    await Promise.race([
      service.finish().catch((error) => console.error('ImageFlow document service could not finish the live editor:', error.message)),
      new Promise((resolve) => { const timer = setTimeout(resolve, 3000); timer.unref?.(); }),
    ]);
  }
  if (service) await Promise.resolve(service.close()).catch(console.error);
  else if (backend) await Promise.resolve(backend.close?.()).catch(console.error);
  service = undefined;
  backend = undefined;
  // A failed import can leave the private bundle copy behind; a successful one already removed it.
  await rm(backendBundle, { force: true }).catch(() => {});
}

// Closing the editor server and the book session should take milliseconds; bound it anyway so a stalled
// close can never wedge the shutdown into a zombie that ignores further signals with temp folders behind. The
// limit is longer than every wait of the backend's own close together (backend.ts: 5 + 10 + 5 + 5 s), so the
// backend decides whether a write still runs and the lock stays. A writer lock left by giving up here belongs to
// a dead process, which the next open recognizes.
async function boundedCleanup() {
  await Promise.race([
    cleanup(),
    new Promise((resolve) => { const timer = setTimeout(resolve, 30_000); timer.unref?.(); }),
  ]);
}

async function handleCommand(command) {
  // Only a well-formed object can name a reply target; anything else is answered with an unknown id
  // instead of crashing the worker on destructuring.
  const replyId = command && typeof command === 'object' && !Array.isArray(command) && Number.isInteger(command.id)
    ? command.id : null;
  try {
    if (!command || typeof command !== 'object' || Array.isArray(command)) {
      throw new Error('Commands must be JSON objects.');
    }
    const { id, action, sheet } = command;
    // The assets state names the whole book, so it needs no particular sheet.
    if (action === 'assets') {
      if (command.op !== 'state') throw new Error('Unknown assets action.');
      const revision = await currentRevision();
      const assets = await assetsForReply();
      return {
        id, ...(Number.isInteger(sheet) && sheetList[sheet] ? { sheet } : {}),
        ...(assets ? { assets } : {}), ...(revision ? { revision } : {}),
      };
    }
    // Print export and the authoring check name the whole book too: they start, steer or answer a background
    // job whose result arrives as unattributed progress and result lines, never as this reply.
    if (action === 'export') {
      const result = await backend.call('export', [{ op: command.op, surface: command.surface, path: command.path, token: command.token }]);
      if (result.error) throw new Error(result.error);
      return { id, ...(Number.isInteger(sheet) && sheetList[sheet] ? { sheet } : {}), export: result.value };
    }
    if (action === 'check') {
      const result = await backend.call('check', [{ op: command.op }]);
      if (result.error) throw new Error(result.error);
      return { id, ...(Number.isInteger(sheet) && sheetList[sheet] ? { sheet } : {}), check: result.value };
    }
    if (action === 'bookInfo') {
      return { id, ...(Number.isInteger(sheet) && sheetList[sheet] ? { sheet } : {}), book: await bookInfoForReply() };
    }
    if (!Number.isInteger(sheet) || !sheetList[sheet]) throw new Error('Invalid spread');
    if (action === 'open') {
      if (!mounted) {
        await service.ready(editorSheet(sheet));
        mounted = true;
        refreshPending = false;
      } else {
        // A sidebar mutation or a disk reload has already changed the mounted page's data. Refresh the
        // mounted spread on the next open without replaying the mutation or selecting an unrelated spread.
        if (refreshPending) {
          await service.reload(lastRevision);
          refreshPending = false;
        }
        await service.select(editorSheet(sheet));
      }
      active = sheet;
      return { id, sheet };
    }
    if (action === 'sidebar') {
      const op = command.op;
      if (op !== 'move' && op !== 'swap' && op !== 'undo' && op !== 'redo' && op !== 'state' &&
          op !== 'add' && op !== 'duplicate' && op !== 'delete' && op !== 'start' && op !== 'end' && op !== 'format') {
        throw new Error('Unknown sidebar action.');
      }
      if (op !== 'state' && active !== undefined) throw new Error('Finish the active editor before changing the book.');
      const result = await backend.call('sidebar', [{ op, sheet, target: command.target, spread: command.spread, format: command.format, revision: command.revision }]);
      if (result.error) throw new Error(result.error);
      const { sheet: selected, sidebar, changed, revision: mutationRevision, affectedSpreadIDs, history } = result.value;
      setSheets(sidebar);
      const revision = mutationRevision;
      const affected = affectedSpreadIDs ?? [];
      if (changed) refreshPending = true;
      lastRevision = revision;
      return {
        id, sheet: selected, previews: await previewURLs(revision), sidebar,
        revision, affectedSpreadIDs: affected,
        history: history ?? { canUndo: !!sidebar.canUndo, canRedo: !!sidebar.canRedo },
        assets: await assetsForReply(),
        // The format sets the sheets' print size, which zoom and the export menu read.
        ...(op === 'format' || op === 'undo' || op === 'redo' ? { book: await bookInfoForReply() } : {}),
      };
    }
    if (action === 'layouts') {
      const op = command.op;
      if (op !== 'state' && op !== 'switch') throw new Error('Unknown layouts action.');
      // A layout switch changes the book like a sidebar command: it must wait for the active editor to finish.
      // The state query is a read, so the picker can fill in while a sheet is open.
      if (op === 'switch' && active !== undefined) throw new Error('Finish the active editor before changing the book.');
      const page = command.page === 'left' ? 'left' : command.page === 'right' ? 'right' : undefined;
      const result = await backend.call('layouts', [{ op, sheet, page, definition: command.definition, revision: command.revision }]);
      if (result.error) throw new Error(result.error);
      if (op === 'state') {
        return { id, sheet, layouts: result.value, revision: await currentRevision() };
      }
      const { sheet: selected, sidebar, changed, revision, affectedSpreadIDs, history, layouts } = result.value;
      setSheets(sidebar);
      const affected = affectedSpreadIDs ?? [];
      // The mounted live frame still shows the previous revision: the next open reloads it first.
      if (changed) refreshPending = true;
      lastRevision = revision;
      return {
        id, sheet: selected, previews: await previewURLs(revision), sidebar, layouts,
        revision, affectedSpreadIDs: affected,
        history: history ?? { canUndo: !!sidebar.canUndo, canRedo: !!sidebar.canRedo },
        assets: await assetsForReply(),
      };
    }
    if (action === 'inspector') {
      const op = command.op;
      if (op !== 'state' && op !== 'set' && op !== 'replacePhoto') throw new Error('Unknown inspector action.');
      // Setting a parameter or replacing a photo changes the book like a layout switch: it must wait for the active
      // editor to finish. The state query is a read, so the Inspector can fill in while a sheet is open.
      if (op !== 'state' && active !== undefined) throw new Error('Finish the active editor before changing the book.');
      const page = command.page === 'left' ? 'left' : command.page === 'right' ? 'right' : undefined;
      const result = await backend.call('inspector', [{ op, sheet, page, key: command.key, value: command.value, scope: command.scope,
        path: command.path, box: command.box, spread: command.spread, photo: command.photo, attached: command.attached,
        revision: command.revision }]);
      if (result.error) throw new Error(result.error);
      if (op === 'state') {
        return { id, sheet, inspector: result.value, revision: await currentRevision() };
      }
      const { sheet: selected, sidebar, changed, revision, affectedSpreadIDs, history, layouts, inspector } = result.value;
      setSheets(sidebar);
      // The mounted live frame still shows the previous revision: the next open reloads it first.
      if (changed && mounted) refreshPending = true;
      lastRevision = revision;
      return {
        id, sheet: selected, previews: await previewURLs(revision), sidebar, layouts, inspector,
        revision, affectedSpreadIDs: affectedSpreadIDs ?? [],
        history: history ?? { canUndo: !!sidebar.canUndo, canRedo: !!sidebar.canRedo },
        assets: await assetsForReply(),
      };
    }
    if (action === 'import') {
      const op = command.op;
      if (op !== 'files' && op !== 'provided') throw new Error('Unknown import action.');
      // An import changes the book like a sidebar command: the live editor finishes first, and once the import
      // commits the next open reloads the mounted page's data.
      if (active !== undefined) throw new Error('Finish the active editor before changing the book.');
      const result = await backend.call('import', [{ op, paths: command.paths, mode: command.mode, kind: command.kind, accept: command.accept, locators: command.locators }]);
      if (result.error) throw new Error(result.error);
      const { changed, message } = result.value;
      const state = await backend.call('sidebar', [{ op: 'state', sheet }]);
      if (state.error) throw new Error(state.error);
      const { sidebar, revision, history } = state.value;
      setSheets(sidebar);
      if (revision) lastRevision = revision;
      // Imports add sources; no spread's output changes, so nothing needs rendering again.
      if (changed && mounted) refreshPending = true;
      return {
        id, sheet, previews: await previewURLs(revision), sidebar, revision, affectedSpreadIDs: [],
        history: history ?? { canUndo: !!sidebar.canUndo, canRedo: !!sidebar.canRedo },
        assets: await assetsForReply(), ...(message ? { message } : {}),
      };
    }
    if (action === 'source') {
      const op = command.op;
      if (op !== 'locate' && op !== 'locate-folder' && op !== 'retry' && op !== 'launch' && op !== 'show-lightroom' &&
          op !== 'lightroom-state' && op !== 'lightroom-selection' && op !== 'remove' && op !== 'rename' && op !== 'new-text') throw new Error('Unknown source action.');
      // A retry or a locating changes the book like an import; asking Lightroom or opening it does not.
      const mutating = op === 'locate' || op === 'locate-folder' || op === 'retry' || op === 'remove' || op === 'rename' || op === 'new-text';
      if (mutating && active !== undefined) throw new Error('Finish the active editor before changing the book.');
      const result = await backend.call('source', [{ op, key: command.key, keys: command.keys, path: command.path, folder: command.folder, name: command.name }]);
      if (result.error) throw new Error(result.error);
      const { changed, message, connection, selection, affected } = result.value;
      // A repair moves no spread's output either; the strip's fresh state rides the reply.
      if (!mutating) {
        return {
          id, sheet, ...(message ? { message } : {}),
          ...(connection ? { lightroom: connection } : {}), ...(selection ? { selection } : {}),
        };
      }
      const state = await backend.call('sidebar', [{ op: 'state', sheet }]);
      if (state.error) throw new Error(state.error);
      const { sidebar, revision, history } = state.value;
      setSheets(sidebar);
      if (revision) lastRevision = revision;
      if (changed && mounted) refreshPending = true;
      return {
        id, sheet, previews: await previewURLs(revision), sidebar, revision, affectedSpreadIDs: affected ?? [],
        history: history ?? { canUndo: !!sidebar.canUndo, canRedo: !!sidebar.canRedo },
        assets: await assetsForReply(), ...(message ? { message } : {}),
      };
    }
    if (action === 'reload') {
      const reloaded = await backend.call('reload', []);
      if (reloaded.error) throw new Error(reloaded.error);
      const value = reloaded.value ?? {};
      // The book on disk may hold different sheets after a reload; keep the sheet list current so later
      // commands and preview URLs point at real spreads. The cover stays wherever the sidebar's own state
      // keeps it: a format with an exterior cover lists it even before the book has chosen a layout.
      const ids = value.project && Array.isArray(value.project.spreads)
        ? [...(sheetList[0] === '.cover' ? ['.cover'] : []), ...value.project.spreads.map((spread) => spread?.id)]
        : undefined;
      if (ids && ids.length && ids.every((entry) => typeof entry === 'string') &&
          (ids.length !== sheetList.length || ids.some((entry, index) => entry !== sheetList[index]))) {
        sheetList = ids;
      }
      const revision = typeof value.id === 'string' ? value.id : undefined;
      if (revision) lastRevision = revision;
      if (mounted && active !== undefined) await service.select(editorSheet(active));
      // The mounted live frame still shows the previous revision, but no sheet is active to re-select:
      // the next open must reload it first.
      else if (mounted) refreshPending = true;
      return {
        id, sheet,
        ...(value.templateHash ? { templateHash: value.templateHash } : {}),
        ...(revision ? { revision } : {}),
        ...(value.history ? { history: historyMetadata(value.history) } : {}),
        assets: await assetsForReply(),
        book: await bookInfoForReply(),
      };
    }
    if (action === 'finish') {
      const saved = await service.finish();
      active = undefined;
      const finished = Number.isInteger(saved?.sheet) ? sidebarSheet(saved.sheet) : sheet;
      const state = await backend.call('sidebar', [{ op: 'state', sheet: finished }]);
      if (state.error) throw new Error(state.error);
      const { sidebar, revision: stateRevision, history } = state.value;
      setSheets(sidebar);
      const revision = stateRevision ?? (typeof saved?.summary?.id === 'string' ? saved.summary.id : undefined);
      const affected = revision && lastRevision && revision !== lastRevision ? sidebar.ids.slice() : [];
      if (revision) lastRevision = revision;
      return {
        id, sheet: finished, preview: (await previewURLs(revision))[finished], sidebar,
        revision, affectedSpreadIDs: affected, history,
        assets: await assetsForReply(),
      };
    }
    throw new Error('Unknown editor action');
  } catch (error) {
    // A rejected finish leaves the editor live. Keep blocking mutations until it succeeds.
    return { id: replyId, error: error instanceof Error ? error.message : String(error) };
  }
}

// Render URLs the native side snapshots for its sheet previews, at the current revision.
async function previewURLs(revision) {
  if (!revision) {
    const current = await backend.call('currentProject', []);
    revision = current.value.id;
  }
  return sheetList.map((spread) => service.origins.render + '/render/' + revision + '?view=sheet&spread=' + encodeURIComponent(spread));
}

let stopping = false;
async function stop(exitCode) {
  if (stopping) return;
  stopping = true;
  await boundedCleanup();
  process.exit(exitCode);
}
process.on('SIGINT', () => { void stop(130); });
process.on('SIGTERM', () => { void stop(143); });
process.on('SIGHUP', () => { void stop(129); });
// Any escape from the protocol's own error paths still cleans up temp state instead of leaking it.
process.on('unhandledRejection', (error) => {
  console.error('ImageFlow document service unhandled rejection:', error);
  void stop(1);
});
process.on('uncaughtException', (error) => {
  console.error('ImageFlow document service uncaught exception:', error);
  void stop(1);
});
process.stdout.on('error', () => {});

// A start that fails says why, on stderr and to the app, which shows it.
async function failStart(error) {
  const message = error instanceof Error ? error.message : String(error);
  console.error(message);
  startupDone();
  // The reason first: the app shows it while the cleanup, which can wait for a stalled close, still runs.
  await new Promise((written) => protocolWrite(JSON.stringify({ id: 0, error: message }) + '\n', () => written()));
  await cleanup();
  process.exit(1);
}

let summary;
try {
  await mkdir(outputDirectory, { recursive: true });
  backend = await createNodeBackend();
  forwardServiceEvents();
  const current = await backend.call('currentProject', []);
  if (current.error || !current.value) throw new Error('Could not read the opened book: ' + (current.error ?? JSON.stringify(current)));
  summary = current.value;
  sheetList = Array.isArray(summary.sheets) ? summary.sheets : [...(summary.project.cover ? ['.cover'] : []), ...summary.project.spreads.map((spread) => spread.id)];
  if (!sheetList.length) throw new Error('The starter book has no sheets.');
  service = await startEditor(backend);
  // stderr for diagnostics (stdout is the JSON protocol); tests read the book's path here.
  console.error('ImageFlow document service book: ' + backend.bookFolder);
} catch (error) {
  await failStart(error);
}

// The startup protocol still owns temp state (the work folder and the editor server), so a failure here
// must clean up instead of crashing the process and leaking them.
try {
  const initial = await backend.call('sidebar', [{ op: 'state', sheet: 0 }]);
  if (initial.error) throw new Error(initial.error);
  setSheets(initial.value.sidebar);
  const initialRevision = initial.value.revision ?? summary.id;
  lastRevision = initialRevision;
  protocolWrite(JSON.stringify({
    id: 0, url: service.url, cookieName: service.cookieName, previews: await previewURLs(initialRevision), sidebar: initial.value.sidebar,
    revision: initialRevision,
    history: initial.value.history ?? { canUndo: !!initial.value.sidebar.canUndo, canRedo: !!initial.value.sidebar.canRedo },
    assets: await assetsForReply(),
    book: await bookInfoForReply(),
  }) + '\n');
} catch (error) {
  await failStart(error);
}
startupDone();

const lines = createInterface({ input: process.stdin, crlfDelay: Infinity });
// The app is gone once stdin ends. A command still running (a finish waiting for a page that no longer answers)
// gets a moment, then must not keep the book locked.
lines.once('close', () => { const timer = setTimeout(() => { void stop(0); }, 10_000); timer.unref?.(); });
try {
  for await (const rawLine of lines) {
    const line = rawLine.trim();
    if (!line) continue;
    let command;
    try {
      command = JSON.parse(line);
    } catch (error) {
      protocolWrite(JSON.stringify({ id: null, error: 'Invalid JSON: ' + (error instanceof Error ? error.message : String(error)) }) + '\n');
      continue;
    }
    await inTurn(async () => { protocolWrite(JSON.stringify(await handleCommand(command)) + '\n'); });
  }
} finally {
  lines.close();
  await boundedCleanup();
}
