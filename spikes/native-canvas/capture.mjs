// Renders every sheet of a real copy of the built-in Photobook starter through ImageFlow's existing
// Chromium/Electron renderer and saves the sheets as zero-padded PNGs in OUTPUT_DIRECTORY.
//
//   node spikes/native-canvas/capture.mjs OUTPUT_DIRECTORY
//
// Requires a built renderer bundle (`npm run build`) and the repository's installed Electron/Playwright packages.
// If the staged development app (`.build/desktop`) is missing, this script stages it before launching.
import { copyFile, mkdir, mkdtemp, readdir, readFile, rm, stat, writeFile } from 'node:fs/promises';
import { join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import electron from 'electron';
import { _electron } from 'playwright-core';
import { copySample } from '../../desktop/sample-book.mjs';

const root = fileURLToPath(new URL('../../', import.meta.url));
const desktopApp = join(root, '.build', 'desktop');
const capturedWidth = 2400;
const captureWindowHeight = 1600;

function usage(message) {
  if (message) console.error(message);
  console.error('Usage: node spikes/native-canvas/capture.mjs OUTPUT_DIRECTORY');
  process.exit(2);
}

const args = process.argv.slice(2);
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

function pngSize(bytes) {
  if (bytes.length < 24 || bytes.readUInt32BE(0) !== 0x89504e47 || bytes.readUInt32BE(4) !== 0x0d0a1a0a) {
    throw new Error('Capture did not write a PNG file.');
  }
  return { width: bytes.readUInt32BE(16), height: bytes.readUInt32BE(20) };
}

async function openStarter(app, bookFolder) {
  const owner = await app.firstWindow();
  await owner.waitForFunction(() => !!window.imageflow);
  const before = new Set(app.windows());
  await app.evaluate(({ dialog }, folder) => {
    dialog.showOpenDialog = async () => ({ canceled: false, filePaths: [folder] });
  }, bookFolder);
  const opened = await owner.evaluate(() => window.imageflow.openProject('open'));
  if (opened.error) throw new Error('Could not open the starter copy: ' + opened.error);
  const page = app.windows().find((candidate) => !before.has(candidate) && candidate.url().startsWith('imageflow://editor')) ?? owner;
  page.setDefaultTimeout(30000);
  await page.waitForFunction(() => !!window.imageflow && !!(window.imageflow.currentProject));
  const current = await page.evaluate(() => window.imageflow.currentProject());
  if (current.error || !current.value) throw new Error('Could not read the opened book: ' + (current.error ?? JSON.stringify(current)));
  return { summary: current.value };
}

// Capture one sheet in a hidden Electron window of its own. The renderer fits the live sheet to the window width
// (2400 CSS px, matching the app's main-canvas artwork); capturePage reads that window's compositor directly as PNG,
// without editor chrome or a screen-sized limitation. The window is built by the app's main process so it uses the
// same imageflow://render protocol and compiled template as the editor.
async function captureSheet(app, url) {
  return app.evaluate(async ({ BrowserWindow }, { url, width, height }) => {
    const win = new BrowserWindow({
      show: false, frame: false, useContentSize: true, enableLargerThanScreen: true, width, height,
      webPreferences: { sandbox: true, contextIsolation: true, nodeIntegration: false, backgroundThrottling: false },
    });
    try {
      try {
        await win.loadURL(url);
      } catch (error) {
        // A subresource load can reject after the document itself arrived; the readiness wait below decides.
        if (win.isDestroyed() || !win.webContents.getURL().startsWith('imageflow://render/')) throw error;
      }
      const result = await win.webContents.executeJavaScript(`(async () => {
        const deadline = Date.now() + 60000;
        let rawStatus;
        while (Date.now() < deadline) {
          const status = window.imageflowRenderStatus;
          if (status) {
            rawStatus = status;
            if (status.state === 'error') return { error: 'Sheet failed to render: ' + (status.message ?? 'unknown render error') };
            const sheet = [...document.querySelectorAll('.if-view-sheet .if-sheet')]
              .find((node) => !node.closest('[hidden]') && node.getBoundingClientRect().width > 0 && node.getBoundingClientRect().height > 0);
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
        // Let the finished sheet paint before reading the compositor. A hidden window may draw no animation frames,
        // so a short timer stands in, as in the app's own capture frames.
        await new Promise((resolve) => {
          const timer = setTimeout(resolve, 250);
          requestAnimationFrame(() => requestAnimationFrame(() => { clearTimeout(timer); resolve(); }));
        });
        await new Promise((resolve) => setTimeout(resolve, 250));
        const sheet = [...document.querySelectorAll('.if-view-sheet .if-sheet')]
          .find((node) => !node.closest('[hidden]') && node.getBoundingClientRect().width > 0 && node.getBoundingClientRect().height > 0);
        if (!sheet) return { error: 'The rendered sheet is not visible.' };
        const rect = sheet.getBoundingClientRect();
        return { x: Math.round(rect.left), y: Math.round(rect.top), width: Math.round(rect.width), height: Math.round(rect.height) };
      })()`);
      if (result.error) throw new Error(result.error);
      if (![result.x, result.y, result.width, result.height].every(Number.isInteger) || result.width < 1 || result.height < 1) {
        throw new Error('The renderer reported invalid sheet bounds.');
      }
      let image;
      for (let attempt = 0; attempt < 3 && (!image || image.isEmpty()); attempt++) {
        win.webContents.invalidate();
        await new Promise((resolve) => setTimeout(resolve, 150 + attempt * 250));
        image = await win.webContents.capturePage(
          { x: result.x, y: result.y, width: result.width, height: result.height }, { stayHidden: true },
        );
      }
      if (!image || image.isEmpty()) throw new Error('The sheet capture was empty.');
      const png = image.toPNG();
      return { width: image.getSize().width, height: image.getSize().height, base64: png.toString('base64') };
    } finally {
      if (!win.isDestroyed()) win.destroy();
    }
  }, { url, width: capturedWidth, height: captureWindowHeight });
}

async function captureSheets(app, summary, targetDirectory) {
  const spreads = summary.project.spreads.map(({ id }) => id);
  if (!spreads.length) throw new Error('The starter book has no sheets.');
  // A saved exterior cover ('.cover') precedes the interior spreads on the editor's canvas.
  const sheetIds = [...(summary.project.cover ? ['.cover'] : []), ...spreads];
  const padding = Math.max(3, String(sheetIds.length).length);

  for (const [index, spread] of sheetIds.entries()) {
    const name = 'sheet-' + String(index + 1).padStart(padding, '0') + '.png';
    const url = 'imageflow://render/render/' + encodeURIComponent(summary.id) +
      '?view=sheet&spread=' + encodeURIComponent(spread);
    const captured = await captureSheet(app, url);
    const bytes = Buffer.from(captured.base64, 'base64');
    const size = pngSize(bytes);
    if (size.width !== captured.width || size.height !== captured.height) throw new Error('Sheet ' + spread + ' has inconsistent capture dimensions.');
    await writeFile(join(targetDirectory, name), bytes);
    console.log(`Captured ${name}: ${spread} (${size.width} × ${size.height} px)`);
  }
  return { count: sheetIds.length };
}

let app;
let work;
try {
  await mkdir(join(root, '.build'), { recursive: true });
  if (!(await exists(join(desktopApp, 'main.cjs'))) || !(await exists(join(desktopApp, 'dist', 'index.html')))) {
    if (!(await exists(join(root, 'dist', 'index.html')))) {
      throw new Error('ImageFlow is not built: dist/index.html is missing. Run `npm run build` first.');
    }
    console.log('Staging the desktop app for capture…');
    const { stageDesktop } = await import('../../scripts/stage-desktop.mjs');
    await stageDesktop({ destination: desktopApp });
  }

  work = await mkdtemp(join(root, '.build', 'native-canvas-capture-'));
  const bookFolder = join(work, 'Along the coast.imageflow');
  await copySample(join(root, 'sample', 'starter'), bookFolder);
  const staged = join(work, 'sheets');
  await mkdir(staged, { recursive: true });

  // Parent processes (including agent clients) may run Electron in Node mode.
  const { ELECTRON_RUN_AS_NODE: _nodeMode, ...environment } = process.env;
  const launchArgs = [desktopApp, '--user-data-dir=' + join(work, 'profile'), '--force-device-scale-factor=1'];
  // Chromium refuses to run as root, as in CI containers, unless its sandbox is off.
  if (process.getuid?.() === 0) launchArgs.push('--no-sandbox');
  app = await _electron.launch({
    executablePath: electron,
    args: launchArgs,
    env: { ...environment, IMAGEFLOW_HIDE_WINDOW: '1' },
    timeout: 30000,
  });
  const { summary } = await openStarter(app, bookFolder);
  const { count } = await captureSheets(app, summary, staged);
  await closeApp(app);
  app = undefined;

  await mkdir(outputDirectory, { recursive: true });
  // Replace this script's own previous sheets so a rerun never leaves stale numbered files in the output folder.
  for (const name of await readdir(outputDirectory)) {
    if (/^sheet-\d+\.png$/.test(name)) await rm(join(outputDirectory, name), { force: true });
  }
  const files = (await readdir(staged)).filter((name) => /^sheet-\d+\.png$/.test(name)).sort();
  if (files.length !== count) throw new Error('Expected ' + count + ' captured sheets, found ' + files.length + '.');
  for (const name of files) await copyFile(join(staged, name), join(outputDirectory, name));
  console.log('Captured ' + count + ' starter sheets to ' + outputDirectory);
} catch (error) {
  console.error(error instanceof Error ? error.message : error);
  process.exitCode = 1;
} finally {
  if (app) await closeApp(app).catch(() => {});
  if (work) await rm(work, { recursive: true, force: true }).catch(() => {});
}
