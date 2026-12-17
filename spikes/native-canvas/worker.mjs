// One hidden document session. Only the selected spread becomes a live React window.
import sharp from 'sharp';
import { stageLive } from './stage-live.mjs';
import { mountEditor, finishEditor } from './live-editor.mjs';
import { mkdir, mkdtemp, rm, stat, writeFile } from 'node:fs/promises';
import { randomUUID } from 'node:crypto';
import { join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { createInterface } from 'node:readline';
import electron from 'electron';
import { _electron } from 'playwright-core';
import { copySample } from '../../desktop/sample-book.mjs';


const root = fileURLToPath(new URL('../../', import.meta.url));
const desktopApp = join(root, '.build', 'desktop');
const capturedWidth = 2400;
const captureWindowHeight = 1600;

function usage(message) {
  if (message) console.error(message);
  console.error('Usage: node spikes/native-canvas/worker.mjs OUTPUT_DIRECTORY');
  process.exit(2);
}

const args = process.argv.slice(2);
const embedded = args[0] === '--cef';
if (embedded) args.shift();
let service;
let mounted = false;
let delayedCapture;
let latestRevision;
let captureQueue = Promise.resolve();
const smoke = args[0] === "--smoke";
if (smoke) args.shift();
if (args.length !== 1 || !args[0] || args[0].startsWith('-')) usage();
const outputDirectory = resolve(args[0]);

async function exists(path) {
  try { await stat(path); return true; } catch { return false; }
}

async function closeApp(app) {
  const child = app.process();
  let timer;
  const closed = await Promise.race([
    app.close().then(() => true, () => true),
    new Promise((resolve) => { timer = setTimeout(() => resolve(false), 10000); timer.unref?.(); }),
  ]);
  clearTimeout(timer);
  if (!closed && child.exitCode === null) {
    console.error('The app did not close in 10 s; stopping it.');
    process.kill(child.pid, 'SIGKILL');
  }
}

let app;
let work;
let owner;
let page;
let summary;
let sheetList = [];
let active;
let editor;
let cleaned = false;

async function openStarter(app, bookFolder) {
  owner = await app.firstWindow();
  await owner.waitForFunction(() => !!window.imageflow);
  const before = new Set(app.windows());
  await app.evaluate(({ dialog }, folder) => {
    dialog.showOpenDialog = async () => ({ canceled: false, filePaths: [folder] });
  }, bookFolder);
  const opened = await owner.evaluate(() => window.imageflow.openProject('open'));
  if (opened.error) throw new Error('Could not open the starter copy: ' + opened.error);
  page = app.windows().find((candidate) => !before.has(candidate) && candidate.url().startsWith('imageflow://editor')) ?? owner;
  page.setDefaultTimeout(30000);
  await page.waitForFunction(() => !!window.imageflow && !!(window.imageflow.currentProject));
  const current = await page.evaluate(() => window.imageflow.currentProject());
  if (current.error || !current.value) throw new Error('Could not read the opened book: ' + (current.error ?? JSON.stringify(current)));
  return { summary: current.value };
}

async function init() {
  await mkdir(join(root, '.build'), { recursive: true });
  if (!(await exists(join(desktopApp, 'main.cjs'))) || !(await exists(join(desktopApp, 'dist', 'index.html')))) {
    if (!(await exists(join(root, 'dist', 'index.html')))) {
      throw new Error('ImageFlow is not built: dist/index.html is missing. Run `npm run build` first.');
    }
    console.error('Staging the desktop app for the worker…');
    const { stageDesktop } = await import('../../scripts/stage-desktop.mjs');
    await stageDesktop({ destination: desktopApp });
  }

  await mkdir(outputDirectory, { recursive: true });
  work = await mkdtemp(join(root, '.build', 'native-canvas-worker-'));
  const bookFolder = join(work, 'Along the coast.imageflow');
  await copySample(join(root, 'sample', 'starter'), bookFolder);

  const { ELECTRON_RUN_AS_NODE: _nodeMode, ...environment } = process.env;
  const live = embedded ? desktopApp : join(work, 'app');
  if (!embedded) await stageLive(desktopApp, live);
  const launchArgs = [live, '--user-data-dir=' + join(work, 'profile')];
  if (process.getuid?.() === 0) launchArgs.push('--no-sandbox');
  app = await _electron.launch({
    executablePath: electron,
    args: launchArgs,
    env: { ...environment, IMAGEFLOW_HIDE_WINDOW: '1' },
    timeout: 30000,
  });
  ({ summary } = await openStarter(app, bookFolder));
  sheetList = [...(summary.project.cover ? ['.cover'] : []), ...summary.project.spreads.map(s => s.id)];
  if (embedded) {
    const { startEditor, electronBackend } = await import('../cef/server.mjs');
    service = await startEditor(electronBackend(page, app), schedulePreview);
    return;
  }
  editor = await app.browserWindow(page);
  await editor.evaluate(win => {
    win.setMinimumSize(1, 1);
    win.setResizable(false);
    win.webContents.setBackgroundThrottling(false);
    win.on('close', event => {
      if (win.isVisible()) { event.preventDefault(); win.hide(); }
    });
  });
  if (!sheetList.length) throw new Error('The starter book has no sheets.');
}

// Evaluated inside the hidden sheet window by executeJavaScript. Self-contained: no worker-scope references.
function inspectInPage(options) {
  const visibleSheet = () => [...document.querySelectorAll('.if-view-sheet .if-sheet')]
    .find((node) => !node.closest('[hidden]') && node.getBoundingClientRect().width > 0 && node.getBoundingClientRect().height > 0);
  return (async () => {
    const deadline = Date.now() + 60000;
    let rawStatus;
    while (Date.now() < deadline) {
      const status = window.imageflowRenderStatus;
      if (status) {
        rawStatus = status;
        if (status.state === 'error') return { error: 'Sheet failed to render: ' + (status.message ?? 'unknown render error') };
        const sheet = visibleSheet();
        if (status.state === 'ready' && sheet) break;
      }
      await new Promise((resolve) => setTimeout(resolve, 50));
    }
    if (!rawStatus) return { error: 'Timed out waiting for the renderer.' };
    if (Date.now() >= deadline) return { error: 'Timed out waiting for the sheet artwork.' };
    await document.fonts.ready;
    await Promise.all([...document.images].map((image) => image.complete ? Promise.resolve() : new Promise((resolve) => {
      image.addEventListener('load', resolve, { once: true });
      image.addEventListener('error', resolve, { once: true });
    })));
    if (options.capture) {
      await new Promise((resolve) => {
        const timer = setTimeout(resolve, 250);
        requestAnimationFrame(() => requestAnimationFrame(() => { clearTimeout(timer); resolve(); }));
      });
      if (!options.embedded) await new Promise((resolve) => setTimeout(resolve, 250));
    }
    const sheet = visibleSheet();
    if (!sheet) return { error: 'The rendered sheet is not visible.' };
    const sheetRect = sheet.getBoundingClientRect();
    return { sheet: {
      x: Math.round(sheetRect.left), y: Math.round(sheetRect.top),
      width: Math.round(sheetRect.width), height: Math.round(sheetRect.height),
    } };
  })();
}

async function loadSheetWindow(sheetId, revision) {
  const url = 'imageflow://render/render/' + encodeURIComponent(revision) +
    '?view=sheet&spread=' + encodeURIComponent(sheetId);
  const result = await app.evaluate(async ({ BrowserWindow }, { url, width, height }) => {
    const state = globalThis.__nativeCanvasWorker ??= { win: null };
    if (!state.win || state.win.isDestroyed()) {
      state.win = new BrowserWindow({
        show: false, frame: false, useContentSize: true, enableLargerThanScreen: true, width, height,
        webPreferences: { sandbox: true, contextIsolation: true, nodeIntegration: false, backgroundThrottling: false },
      });
    }
    const win = state.win;
    try {
      await win.loadURL(url);
    } catch (error) {
      if (win.isDestroyed() || !win.webContents.getURL().startsWith('imageflow://render/')) {
        return { error: error instanceof Error ? error.message : String(error) };
      }
    }
    return { ok: true };
  }, { url, width: capturedWidth, height: captureWindowHeight });
  if (result.error) throw new Error(result.error);
}

async function inspectWindow(options) {
  const script = '(' + inspectInPage.toString() + ')(' + JSON.stringify(options) + ')';
  const result = await app.evaluate(async ({}, { script, capture, fast }) => {
    const win = globalThis.__nativeCanvasWorker?.win;
    if (!win || win.isDestroyed()) return { error: 'The render window is not available.' };
    let measured;
    try {
      measured = await win.webContents.executeJavaScript(script);
    } catch (error) {
      return { error: error instanceof Error ? error.message : String(error) };
    }
    if (measured?.error || !capture) return measured;
    const { x, y, width, height } = measured.sheet;
    if (![x, y, width, height].every(Number.isInteger) || width < 1 || height < 1) {
      return { error: 'The renderer reported invalid sheet bounds.' };
    }
    let image;
    for (let attempt = 0; attempt < 3 && (!image || image.isEmpty()); attempt++) {
      win.webContents.invalidate();
      if (attempt || !fast) await new Promise((resolve) => setTimeout(resolve, 150 + attempt * 250));
      image = await win.webContents.capturePage({ x, y, width, height }, { stayHidden: true });
    }
    if (!image || image.isEmpty()) return { error: 'The sheet capture was empty.' };
    return {
      ...measured,
      width: image.getSize().width,
      height: image.getSize().height,
      base64: image.toPNG({ scaleFactor: 1 }).toString('base64'),
    };
  }, { script, capture: !!options.capture, fast: options.embedded });
  if (result?.error) throw new Error(result.error);
  return result;
}

async function place(bounds) {
  if (!bounds || !['x','y','width','height'].every(k => Number.isInteger(bounds[k])) ||
      bounds.width < 1 || bounds.height < 1) throw new Error('Invalid sheet bounds');
  await editor.evaluate((win, rect) => {
    win.setBounds(rect, false);
    if (win.isVisible()) win.moveTop();
  }, bounds);
}

async function finish() {
  const sheet = active;
  if (sheet === undefined) return {};
  await editor.evaluate(win => { win.moveTop(); win.setIgnoreMouseEvents(true); });
  await finishEditor(page, { keepVisible: true });
  active = undefined;
  return preview(sheet);
}

// One hidden capture window. Coalesce successive gesture saves and never
// publish a capture for a different revision, even when a save overtakes it.
function schedulePreview(revision) {
  clearTimeout(delayedCapture);
  latestRevision = revision;
  const sheet = active;
  if (sheet === undefined) return;
  delayedCapture = setTimeout(() => {
    captureQueue = captureQueue.then(async prior => {
      if (prior) await rm(prior.path, { force: true });
      if (latestRevision !== revision) return;
      return { ...await capturePreview(sheet, revision), revision };
    }).catch(error => console.error('Background preview failed:', error.message));
  }, 220);
}

async function preview(sheet) {
  const current = await page.evaluate(() => window.imageflow.currentProject());
  if (!current.value) throw new Error(current.error ?? 'Cannot refresh document');
  summary = current.value;
  return capturePreview(sheet, summary.id);
}

async function capturePreview(sheet, revision) {
  await loadSheetWindow(sheetList[sheet], revision);
  const measured = await inspectWindow({ capture: true, embedded });
  const path = join(outputDirectory, randomUUID() + '.png');
  const png = Buffer.from(measured.base64, 'base64');
  if (png.readUInt32BE(16) === capturedWidth) await writeFile(path, png);
  else await sharp(png).resize({ width: capturedWidth }).png({ compressionLevel: 1 }).toFile(path);
  return { sheet, path };
}

async function handleCommand({ id, action, sheet, bounds }) {
  try {
    if (embedded) {
      if (!Number.isInteger(sheet) || !sheetList[sheet]) throw new Error('Invalid spread');
      if (action === 'open') {
        if (!mounted) await service.ready(sheet);
        else await service.select(sheet);
        mounted = true;
        active = sheet;
        return { id, sheet };
      }
      if (action === 'probe' && process.env.CEF_SMOKE === '1') {
        const { probe } = await import('../cef/probe.mjs');
        const { sampleMemory } = await import("../cef/memory.mjs");
        sampleMemory();
        await probe(Number(process.env.CEF_PROBE_PORT), join(outputDirectory, '..', 'sheet-004.png'));
        return { id, sheet };
      }
      if (action !== 'finish') throw new Error('Invalid editor action');
      const saved = await service.finish();
      clearTimeout(delayedCapture);
      const cached = await captureQueue;
      captureQueue = Promise.resolve();
      active = undefined;
      if (cached && cached.sheet === sheet && cached.revision === saved.summary?.id) {
        summary = saved.summary;
        return { id, sheet, path: cached.path };
      }
      if (cached) await rm(cached.path, { force: true });
      if (saved.summary?.id === summary.id) return { id, sheet };
      return { id, ...await preview(sheet) };
    }
    if (action === 'open') {
      if (active !== undefined || !Number.isInteger(sheet) || !sheetList[sheet]) throw new Error('Invalid spread selection');
      await place(bounds);
      await mountEditor(page, sheetList[sheet]);
      await editor.evaluate(win => { win.setIgnoreMouseEvents(false); win.show(); win.focus(); });
      active = sheet;
    } else if (action === 'move') {
      if (active === sheet) await place(bounds);
    } else if (action === 'presented') {
      await editor.evaluate(win => { win.hide(); win.setIgnoreMouseEvents(false); });
    } else if (action === 'finish') {
      return { id, ...await finish() };
    } else throw new Error('Unknown editor action');
    return { id, sheet };
  } catch (error) {
    await editor?.evaluate(win => win.hide()).catch(() => {});
    active = undefined;
    return { id, error: error.message };
  }
}

async function cleanup() {
  if (cleaned) return;
  cleaned = true;
  clearTimeout(delayedCapture);
  if (service) await Promise.resolve(service.close()).catch(console.error);
  if (app) {
    await app.evaluate(() => {
      const win = globalThis.__nativeCanvasWorker?.win;
      if (win && !win.isDestroyed()) win.destroy();
    }).catch(() => {});
    await editor?.evaluate(win => win.hide()).catch(() => {});
    await closeApp(app).catch(() => {});
    app = undefined;
  }
  if (work) {
    await rm(work, { recursive: true, force: true }).catch(() => {});
    work = undefined;
  }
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
  await init();
} catch (error) {
  console.error(error instanceof Error ? error.message : error);
  await cleanup();
  process.exit(1);
}

if (smoke) {
  try {
    const { exerciseEditor } = await import('./smoke-live.mjs');
    await exerciseEditor(page, handleCommand);
  } finally {
    await cleanup();
  }
  process.exit(0);
}

process.stdout.write(JSON.stringify({ id: 0, url: service?.url }) + '\n');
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
