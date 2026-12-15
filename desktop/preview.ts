import { app, BrowserWindow } from 'electron';
import sharp from './sharp-runtime';
import { capturePanelCrops } from './panel-pixels';
import { canvasCaptureSize, desktopScheme, maxCanvasIds, maxThumbnailIds, thumbnailCaptureSize } from '../src/desktop';
import type { BookGeometry, CanvasBatch, Issue, LayoutArtwork, LayoutBatch, RenderStatus, SheetMetadata, TemplateInfo } from '../src/desktop';
import { coverInstance } from '../src/project';
import { maxPreviewEdge, parsePreviewRequest, PreviewError } from '../src/preview';
import type { PreviewMetadata, PreviewRequest } from '../src/preview';
import type { InspectionRequest } from '../src/inspection';
import { renderIdleMs } from '../src/render-budget';
import { formatSentinel, makeSentinel, sentinelMatches, sentinelSamples, sentinelStrip, sentinelWidth } from '../src/capture-sentinel';
import type { Rgb, Sentinel } from '../src/capture-sentinel';

type ReadyStatus = Extract<RenderStatus, { state: 'ready' }>;
export type BookPreview = PreviewMetadata & {
  bytes: Uint8Array;
  mimeType: 'image/png' | 'image/jpeg';
  status: ReadyStatus;
};

type RenderResult = { status: RenderStatus; preview: Window['imageflowPreview'] };

type RenderWindowSize = { width: number; height: number };
type IdleRenderWindow = { window: BrowserWindow; timer: ReturnType<typeof setTimeout> };

// Panel captures arrive one after another as the Sidebar scrolls and the Inspector changes. Creating a hidden window for
// each one spends most of the capture on a fresh renderer and compositor. A window is kept for the next batch of the same
// project render session URL and view, so it is never reused across revisions. Idle windows expire, and only a bounded
// number of them stay around: a revision change still costs at most the two panels of the new revision.
const maxIdleRenderWindows = 3;
const idleRenderWindowMs = 2_000;
const idleRenderWindows = new Map<string, IdleRenderWindow>();
const loadedPanelWindows = new WeakMap<BrowserWindow, string>();
const renderWindows = new Set<BrowserWindow>();
const renderWindowQueues = new Map<string, Promise<void>>();
// A cancelled panel capture returns its window to the pool at once, while its render or crop may still be running on
// that window (a cancel only ends the wait for it). The next capture on the window waits for it to stop first.
const unsettledRenderWindows = new WeakMap<BrowserWindow, Promise<void>>();
// Hidden book-status frames stay warm across ordinary edits of the same book and template bundle, keeping the loaded
// template module and its memoize() caches. They expire after a longer idle period, and a changed template, network
// permission list or format gives a fresh key (and window).
type WarmStatusWindow = { window: BrowserWindow; revision: string; job: number };
const warmStatusWindows = new Map<string, WarmStatusWindow>();
const maxWarmStatusWindows = 4;
const warmStatusIdleMs = 120_000;
const warmStatusTimers = new WeakMap<BrowserWindow, ReturnType<typeof setTimeout>>();
let statusJobCounter = 0;

function forgetRenderWindow(window: BrowserWindow) {
  renderWindows.delete(window);
  const timer = warmStatusTimers.get(window);
  if (timer) { clearTimeout(timer); warmStatusTimers.delete(window); }
  for (const [key, entry] of warmStatusWindows) if (entry.window === window) warmStatusWindows.delete(key);
  for (const [key, entry] of idleRenderWindows) {
    if (entry.window !== window) continue;
    clearTimeout(entry.timer);
    idleRenderWindows.delete(key);
  }
}

function keepWarmStatusWindow(key: string, window: BrowserWindow) {
  const previous = warmStatusTimers.get(window);
  if (previous) clearTimeout(previous);
  const timer = setTimeout(() => {
    const entry = warmStatusWindows.get(key);
    if (entry?.window === window) destroyRenderWindow(window);
  }, warmStatusIdleMs);
  timer.unref?.();
  warmStatusTimers.set(window, timer);
}

function clearWarmStatusTimer(window: BrowserWindow) {
  const timer = warmStatusTimers.get(window);
  if (timer) { clearTimeout(timer); warmStatusTimers.delete(window); }
}

/** Releases the idle capture windows and warm status window belonging to a closed book document. */
export function releaseDocumentRenderWindows(scope: string) {
  const needle = JSON.stringify(scope);
  for (const [key, entry] of [...warmStatusWindows]) if (key.includes(needle)) destroyRenderWindow(entry.window);
  for (const key of [...idleRenderWindows.keys()]) if (key.includes(needle)) expireIdleRenderWindow(key);
}

function destroyRenderWindow(window: BrowserWindow) {
  forgetRenderWindow(window);
  if (!window.isDestroyed()) window.destroy();
}

function expireIdleRenderWindow(key: string) {
  const entry = idleRenderWindows.get(key);
  if (!entry) return;
  idleRenderWindows.delete(key);
  clearTimeout(entry.timer);
  destroyRenderWindow(entry.window);
}

function createRenderWindow({ width, height }: RenderWindowSize) {
  const window = new BrowserWindow({
    show: false, frame: false, useContentSize: true, enableLargerThanScreen: true,
    width, height,
    webPreferences: { sandbox: true, contextIsolation: true, nodeIntegration: false, backgroundThrottling: false },
  });
  window.webContents.on('will-navigate', (event) => event.preventDefault());
  window.webContents.on('will-redirect', (event) => event.preventDefault());
  window.webContents.setWindowOpenHandler(() => ({ action: 'deny' }));
  window.once('closed', () => forgetRenderWindow(window));
  renderWindows.add(window);
  return window;
}

function acquireRenderWindow(key: string | undefined, size: RenderWindowSize) {
  if (!key) return createRenderWindow(size);
  const idle = idleRenderWindows.get(key);
  if (!idle) return createRenderWindow(size);
  idleRenderWindows.delete(key);
  clearTimeout(idle.timer);
  if (!idle.window.isDestroyed() && !idle.window.webContents.isDestroyed() && !idle.window.webContents.isCrashed()) return idle.window;
  destroyRenderWindow(idle.window);
  return createRenderWindow(size);
}

function keepRenderWindow(key: string, window: BrowserWindow) {
  expireIdleRenderWindow(key);
  const timer = setTimeout(() => expireIdleRenderWindow(key), idleRenderWindowMs);
  timer.unref?.();
  idleRenderWindows.set(key, { window, timer });
  while (idleRenderWindows.size > maxIdleRenderWindows) {
    const oldest = idleRenderWindows.keys().next().value;
    if (oldest === undefined) break;
    expireIdleRenderWindow(oldest);
  }
}

// One capture at a time per window: a panel aborts its last batch, but that navigation may still be settling.
async function serializeRenderWindow<T>(key: string, run: () => Promise<T>) {
  const previous = renderWindowQueues.get(key) ?? Promise.resolve();
  let release = () => {};
  const done = new Promise<void>((resolve) => { release = () => resolve(); });
  const tail = previous.then(() => done);
  renderWindowQueues.set(key, tail);
  await previous;
  try {
    return await run();
  } finally {
    release();
    if (renderWindowQueues.get(key) === tail) renderWindowQueues.delete(key);
  }
}

app.on('will-quit', () => {
  for (const key of [...idleRenderWindows.keys()]) expireIdleRenderWindow(key);
  for (const window of [...renderWindows]) destroyRenderWindow(window);
});

async function withRenderedBook<T>(
  url: string, query: URLSearchParams, signal: AbortSignal | undefined,
  useRender: (window: BrowserWindow, status: ReadyStatus, preview: PreviewMetadata | undefined) => T | Promise<T>,
  onActivity?: () => void,
  reuseKey?: string,
) {
  signal?.throwIfAborted();
  const address = URL.parse(url);
  if (!address || address.protocol !== desktopScheme + ':' || address.host !== 'render' ||
      address.username || address.password || !/^\/render\/[a-f0-9-]{36}$/.test(address.pathname)) {
    throw new PreviewError('render-failed', 'The render session URL is invalid.');
  }
  const view = query.get('view');
  // The Inspector's layout, Sidebar thumbnail and main-canvas captures render into fixed-width windows that grow
  // dynamically up to `maxPanelCaptureHeight` if a batch is taller than the initial surface.
  const fixed = view === 'layouts' ? { width: 840, height: 2400 }
    : view === 'thumbs' ? { width: thumbnailCaptureSize.width, height: 2200 }
    : view === 'canvas' ? canvasCaptureSize
    : view === 'book-status' ? { width: 1024, height: 800 } : undefined;
  const size = {
    // Room below the largest artwork for the capture sentinel (capture-sentinel.ts).
    width: fixed?.width ?? maxPreviewEdge,
    height: (fixed?.height ?? maxPreviewEdge) + sentinelStrip.height * 2,
  };
  address.search = query.toString();
  address.hash = '';
  // A reused window is named by the book's stable document/template/permission/format identity and view, not by the
  // revision's render session path: ordinary edits update the warm window in place.
  const key = reuseKey ? address.protocol + '//' + address.host + '\0' + reuseKey : undefined;
  const revisionId = address.pathname.split('/').pop() ?? '';
  const run = async () => {
    signal?.throwIfAborted();
    const window = acquireRenderWindow(key, size);
    let reusable = false;
    const lifecycle = new AbortController();
    // No fixed deadline: the render may take as long as its pictures need, each within its own timeout, and times out
    // only when nothing has started or finished drawing for longer than one picture may take (render-budget).
    const idleMs = renderIdleMs(view === 'check' || view === 'cover-check' ? 'check' : 'preview');
    let last = Date.now();
    const stop = setInterval(() => {
      if (Date.now() - last > idleMs) {
        lifecycle.abort(new PreviewError('render-timeout', 'Timed out rendering the book: nothing finished drawing for ' + idleMs / 1000 + ' s.'));
      } else if (!window.isDestroyed()) {
        void window.webContents.executeJavaScript('globalThis.imageflowRenderActivity || 0').then((at: unknown) => {
          if (typeof at === 'number' && at > last) { last = at; onActivity?.(); }
        }, () => {});
      }
    }, 1000);
    const failed = () => {
      reusable = false;
      lifecycle.abort(new PreviewError('render-failed', 'The book renderer stopped before it was ready.'));
    };
    window.webContents.once('render-process-gone', failed);
    window.once('closed', failed);
    const runSignal = signal ? AbortSignal.any([signal, lifecycle.signal]) : lifecycle.signal;
    let abort = () => {};
    const cancelled = new Promise<never>((_, reject) => {
      abort = () => reject(runSignal.reason);
      runSignal.addEventListener('abort', abort, { once: true });
    });
    const render = async () => {
      const earlier = unsettledRenderWindows.get(window);
      if (earlier) {
        await earlier;
        unsettledRenderWindows.delete(window);
      }
      runSignal.throwIfAborted();
      let result: RenderResult;
      if (key && loadedPanelWindows.get(window) === key) {
        // Reuse the loaded template module, fonts, styles and memoize() caches across revisions. The page fetches the
        // new revision's data from the same origin and reconciles its React root in place.
        result = await window.webContents.executeJavaScript(`(async () => {
          const response = await fetch(${JSON.stringify(address.pathname + '/data')});
          if (!response.ok) throw new Error('Could not load the book data (' + response.status + ').');
          const data = await response.json();
          return await window.imageflowRunPanelBatch(${JSON.stringify(address.search)}, data, ${JSON.stringify(revisionId)});
        })()`);
      } else {
        try {
          await window.loadURL(address.href);
        } catch (error) {
          if (runSignal.aborted) throw error;
          // An aborted subresource can still leave a renderable document.
          if (window.webContents.getURL() !== address.href) throw error;
        }
        runSignal.throwIfAborted();
        result = await window.webContents.executeJavaScript(`
          window.imageflowRenderStatus
            ? { status: window.imageflowRenderStatus, preview: window.imageflowPreview }
            : (window.imageflowRenderReady ?? new Promise((resolve) => {
                function check() {
                  if (window.imageflowRenderStatus) resolve({ status: window.imageflowRenderStatus, preview: window.imageflowPreview });
                  else setTimeout(check, 50);
                }
                check();
              }))
        `);
        if (key && result.status.state === 'ready') loadedPanelWindows.set(window, key);
      }
      const { status, preview } = result;
      runSignal.throwIfAborted();
      if (status.state === 'error') {
        throw new PreviewError(preview?.state === 'error' ? preview.code : 'render-failed', status.message,
          { template: status.template, failure: { layoutFailures: status.layoutFailures, declarationIssues: status.declarationIssues, stack: status.stack } });
      }
      return useRender(window, status, preview?.state === 'ready' ? preview.metadata : undefined);
    };
    const rendering = render();
    try {
      const value = await Promise.race([cancelled, rendering]);
      runSignal.throwIfAborted();
      reusable = true;
      return value;
    } catch (error) {
      if (runSignal.aborted) throw error;
      if (error instanceof PreviewError) throw error;
      throw new PreviewError('render-failed', 'The book renderer stopped before it was ready.', { cause: error });
    } finally {
      clearInterval(stop);
      runSignal.removeEventListener('abort', abort);
      if (!window.isDestroyed()) {
        window.webContents.removeListener('render-process-gone', failed);
        window.removeListener('closed', failed);
        // A healthy in-page panel runner survives caller cancellation: the next batch replaces its DOM and verifies
        // pixels with a fresh sentinel. Crashes, timeouts, failed captures or incomplete initial loads are destroyed.
        const keepCancelled = !!key && !!signal?.aborted && !lifecycle.signal.aborted && loadedPanelWindows.get(window) === key;
        if (keepCancelled && !reusable) unsettledRenderWindows.set(window, rendering.then(() => {}, () => {}));
        if ((reusable || keepCancelled) && key) keepRenderWindow(key, window);
        else destroyRenderWindow(window);
      } else {
        forgetRenderWindow(window);
      }
    }
  };
  return key ? serializeRenderWindow(key, run) : run();
}

export function checkBookRender(url: string, signal?: AbortSignal, inspect?: InspectionRequest, onActivity?: () => void) {
  const query = new URLSearchParams({ view: inspect?.cover ? 'cover-check' : 'check' });
  if (inspect) query.set('inspect', JSON.stringify(inspect));
  return withRenderedBook(url, query, signal, (_window, status) => status, onActivity);
}

export function checkCoverRender(url: string, signal?: AbortSignal, onActivity?: () => void) {
  return withRenderedBook(url, new URLSearchParams({ view: 'cover-check' }), signal, (_window, status) => status, onActivity);
}
// The least time before each capture attempt, beyond a fresh paint; a capture without the sentinel is retried after
// the next wait, and the preview fails after the last. The waits grow: retrying after just two more frames, eight times,
// gave up on contact sheets of several spreads with large pictures that were still compositing (beta.16, "painted
// before the artwork"), while the same sheet with fewer spreads went through.
const captureWaitsMs = [0, 0, 100, 250, 500, 1000, 1500, 2500];

/**
 * Checks, in the page, that the artwork frame of this request is the one on screen: placed at the origin at the size
 * of its metadata, not covered by other content, and with its pictures loaded. Returns a problem, or ''.
 */
function artworkOnScreen(window: BrowserWindow, sentinel: string, width: number, height: number): Promise<string> {
  return window.webContents.executeJavaScript(`(() => {
    const frame = [...document.querySelectorAll('[data-preview-artwork]')].at(-1);
    if (!frame || frame.dataset.previewArtwork !== ${JSON.stringify(sentinel)}) return 'the artwork for this request is not in the page';
    const box = frame.getBoundingClientRect();
    if (Math.round(box.left) !== 0 || Math.round(box.top) !== 0 || Math.round(box.width) !== ${width} || Math.round(box.height) !== ${height})
      return 'the artwork is not placed at the capture area';
    for (const [x, y] of [[1, 1], [${width} - 2, 1], [${width} / 2, ${height} / 2], [1, ${height} - 2], [${width} - 2, ${height} - 2]]) {
      const top = document.elementFromPoint(x, y);
      if (top && top !== frame && !frame.contains(top)) return 'other content covers the artwork';
    }
    if ([...frame.querySelectorAll('img[src]')].some((img) => !img.complete)) return 'pictures in the artwork are still loading';
    return '';
  })()`);
}

// After two animation frames (or 250 ms when the hidden window draws none), and at least `waitMs`.
const nextFrame = (window: BrowserWindow, waitMs: number) => window.webContents.executeJavaScript(`Promise.all([
  new Promise((resolve) => { requestAnimationFrame(() => requestAnimationFrame(resolve)); setTimeout(resolve, 250); }),
  new Promise((resolve) => setTimeout(resolve, ${waitMs})),
])`);

/** Captures the artwork and the sentinel below it in one frame: the artwork's pixels, or undefined without the sentinel. */
async function captureArtwork(window: BrowserWindow, sentinel: Sentinel, width: number, height: number) {
  const area = { x: 0, y: 0, width: Math.max(width, sentinelWidth), height: height + sentinelStrip.height };
  const image = await window.webContents.capturePage(area, { stayHidden: true });
  if (image.isEmpty()) return undefined;
  const png = image.toPNG();
  // Decode the PNG once: sampling each sentinel cell straight from its pixels avoids decoding the whole capture
  // again for every sample and once more for the crop, which kept several full frames' allocator memory (#486).
  const { data, info } = await sharp(png).raw().toBuffer({ resolveWithObject: true });
  const { width: pixelsX, height: pixelsY, channels } = info;
  if (!pixelsX || !pixelsY) return undefined;
  const scaleX = pixelsX / area.width, scaleY = pixelsY / area.height;
  const samples = sentinelSamples(height).map(({ x, y }): Rgb => {
    const at = (Math.min(pixelsY - 1, Math.floor(y * scaleY)) * pixelsX +
      Math.min(pixelsX - 1, Math.floor(x * scaleX))) * channels;
    return [data[at], data[at + 1], data[at + 2]];
  });
  if (!sentinelMatches(samples, sentinel)) return undefined;
  // Normalize the encoded dimensions on displays with a device scale factor other than one.
  return sharp(data, { raw: { width: pixelsX, height: pixelsY, channels } })
    .extract({ left: 0, top: 0, width: Math.min(pixelsX, Math.round(width * scaleX)), height: Math.min(pixelsY, Math.round(height * scaleY)) })
    .resize(width, height, { fit: 'fill' });
}

export async function captureBookPreview(url: string, request: PreviewRequest, signal?: AbortSignal, inspect?: InspectionRequest,
  onActivity?: () => void): Promise<BookPreview> {
  const options = parsePreviewRequest(request);
  const sentinel = makeSentinel();
  const marker = formatSentinel(sentinel);
  const query = new URLSearchParams({ view: 'cover' in options.target ? 'cover-artwork' : 'artwork', request: JSON.stringify(options), sentinel: marker });
  if (inspect) query.set('inspect', JSON.stringify(inspect));
  return withRenderedBook(url, query, signal, async (window, status, metadata) => {
    if (!metadata) throw new PreviewError('preview-capture-failed', 'The renderer did not produce the requested artwork.');
    const { width, height } = metadata;
    const [availableWidth, availableHeight] = window.getContentSize();
    const longest = Math.max(width, height);
    const wrongEdge = 'kind' in metadata ? longest > options.maxEdge : longest !== options.maxEdge;
    if (!Number.isInteger(width) || !Number.isInteger(height) || width < 1 || height < 1 ||
        wrongEdge || width > availableWidth || height + sentinelStrip.height > availableHeight) {
      throw new PreviewError('preview-capture-failed', 'The rendered artwork does not fit the preview dimensions.');
    }
    let problem = 'the artwork was not painted';
    try {
      await window.webContents.executeJavaScript('document.fonts.ready.then(() => true)');
      for (const waitMs of captureWaitsMs) {
        signal?.throwIfAborted();
        // A ready layout can precede its compositor paint in a hidden window, especially on Linux and after heavy GPU
        // work such as large maps. Ask for a fresh paint, and accept only a frame that shows this request's sentinel.
        window.webContents.invalidate();
        await nextFrame(window, waitMs);
        problem = await artworkOnScreen(window, marker, width, height);
        if (problem) continue;
        const raster = await captureArtwork(window, sentinel, width, height);
        if (!raster) { problem = 'the captured frame was painted before the artwork'; continue; }
        const jpeg = options.format === 'jpeg';
        const bytes = await (jpeg ? raster.jpeg({ quality: 90, chromaSubsampling: '4:4:4' }) : raster.png()).toBuffer();
        return { ...metadata, status, bytes, mimeType: jpeg ? 'image/jpeg' : 'image/png' };
      }
    } catch (error) {
      if (signal?.aborted) throw error;
      throw new PreviewError('preview-capture-failed', 'ImageFlow could not capture the rendered artwork.', { cause: error });
    }
    // Never return pixels that may show another spread, or an unpainted page, under this request's metadata.
    throw new PreviewError('preview-capture-failed', 'ImageFlow could not capture the requested artwork: ' + problem +
      '. No image was returned, because it might not show what was requested. Try again.');
  }, onActivity);
}

type SheetRect = { id: string; x: number; y: number; width: number; height: number };
// Cap panel capture height so 2x Retina backing stores stay within Metal/Skia's 16,384 px texture limit.
const maxPanelCaptureHeight = 7600;

// One isolated render and compositor read shared by the Inspector's layout cards and its thumbnails. `sheetsOf` picks
// the sheets to crop, once their geometry is in and before any pixel is extracted, so every rectangle stays inside the
// captured frame and a batch stays bounded.
async function captureSheetArtwork(url: string, query: URLSearchParams, sentinel: Sentinel, signal: AbortSignal,
  maxSheets: number, maxCropWidth: number, sheetsOf: (geometry: BookGeometry) => SheetRect[], reuseKey?: string): Promise<{ artwork: LayoutArtwork; geometry: BookGeometry; metadata?: SheetMetadata[] }> {
  return withRenderedBook(url, query, signal, async (window) => {
    const { geometry, metadata }: { geometry: BookGeometry; metadata?: SheetMetadata[] } = await window.webContents.executeJavaScript(
      '({ geometry: window.imageflowLayoutGeometry, metadata: window.imageflowSheetMetadata })',
    );
    if (!geometry || typeof geometry !== 'object') throw new Error('The renderer did not report its artwork');
    const { width, height } = geometry;
    let [w, h] = window.getContentSize();
    const neededHeight = height + sentinelStrip.height * 2;
    if (!Number.isInteger(width) || !Number.isInteger(height) || width < 1 || height < 1 || width > w ||
        neededHeight > maxPanelCaptureHeight) throw new Error('Invalid artwork size');
    let resized = false;
    if (height + sentinelStrip.height > h) {
      window.setContentSize(w, neededHeight);
      [w, h] = window.getContentSize();
      if (height + sentinelStrip.height > h) throw new Error('Invalid artwork size');
      resized = true;
    }
    const sheets = sheetsOf(geometry);
    if (!sheets.length || sheets.length > maxSheets) throw new Error('Invalid artwork batch');
    const crops = sheets.map(({ id, x, y, width: dx, height: dy }) => {
      const left = Math.round(x), top = Math.round(y), right = Math.round(x + dx), bottom = Math.round(y + dy);
      if (![x, y, dx, dy].every(Number.isFinite) || left < 0 || top < 0 || right > width || bottom > height ||
          right - left < 1 || bottom - top < 1) throw new Error('Invalid artwork bounds');
      return { id, crop: { left, top, width: right - left, height: bottom - top } };
    });
    for (let attempt = 0; attempt < captureWaitsMs.length; attempt++) {
      signal.throwIfAborted();
      // `finishLayoutPreviews` already waited for paint after placing the sentinel; capture immediately on the first
      // attempt unless the window was just resized, and invalidate/wait only on retries.
      if (attempt > 0 || resized) {
        window.webContents.invalidate();
        await nextFrame(window, captureWaitsMs[attempt]);
      }
      const artwork = await capturePanelCrops(window, sentinel, width, height, crops, maxCropWidth, signal);
      if (!artwork) continue;
      return { artwork, geometry, metadata };
    }
    throw new Error('Artwork did not paint');
  }, undefined, reuseKey);
}

// One isolated render and compositor read for the entire Inspector, independent of the panel width.
export async function captureLayoutBatch(url: string, spread: string, page: string | undefined, signal: AbortSignal, reuseKey?: string): Promise<LayoutBatch> {
  const sentinel = makeSentinel();
  const query = new URLSearchParams({ view: 'layouts', spread, sentinel: formatSentinel(sentinel) });
  if (page) query.set('page', page);
  const { artwork, geometry } = await captureSheetArtwork(url, query, sentinel, signal, 128, 840,
    ({ sheets }) => sheets.map(({ spread: id, x, y, width, height }) => ({ id, x, y, width, height })), reuseKey);
  return { artwork, targets: geometry.targets };
}

// The Sidebar's thumbnails, rendered together in the one column they show. The cover stays out unless a batch names it
// (`.cover`), as the editor's own thumbnails hide it with `cover=hidden`. The result is in the order asked.
export async function captureThumbnailArtwork(url: string, ids: string[], signal: AbortSignal, reuseKey?: string): Promise<LayoutArtwork> {
  if (!Array.isArray(ids) || ids.length < 1 || ids.length > maxThumbnailIds || new Set(ids).size !== ids.length ||
      ids.some((id) => typeof id !== 'string' || id.length < 1 || id.length > 256)) throw new Error('Invalid thumbnail batch');
  const sentinel = makeSentinel();
  const query = new URLSearchParams({ view: 'thumbs', sentinel: formatSentinel(sentinel) });
  for (const id of ids) query.append('tile', id);
  if (!ids.includes(coverInstance)) query.set('cover', 'hidden');
  const { artwork } = await captureSheetArtwork(url, query, sentinel, signal, maxThumbnailIds, 720, (geometry) => {
    const found = new Map(geometry.sheets.map((sheet) => [sheet.spread, sheet]));
    return ids.map((id) => {
      const sheet = found.get(id);
      if (!sheet) throw new Error('The thumbnails do not show ' + id);
      return { id, ...sheet };
    });
  }, reuseKey);
  return artwork;
}

// High-resolution main-canvas sheet captures (screen-sized photos + full pixel-ratio RenderedImages) along with
// sheet-relative normalized interactive geometry for each captured sheet.
export async function captureCanvasArtwork(url: string, ids: string[], maxCropWidth: number, signal: AbortSignal, reuseKey?: string): Promise<CanvasBatch> {
  if (!Array.isArray(ids) || ids.length < 1 || ids.length > maxCanvasIds || new Set(ids).size !== ids.length ||
      ids.some((id) => typeof id !== 'string' || id.length < 1 || id.length > 256)) throw new Error('Invalid canvas batch');
  const capped = Math.max(400, Math.min(2400, Math.round(maxCropWidth || 2400)));
  const sentinel = makeSentinel();
  const query = new URLSearchParams({ view: 'canvas', sentinel: formatSentinel(sentinel) });
  for (const id of ids) query.append('tile', id);
  if (!ids.includes(coverInstance)) query.set('cover', 'hidden');
  const { artwork, metadata } = await captureSheetArtwork(url, query, sentinel, signal, maxCanvasIds, capped, (geometry) => {
    const found = new Map(geometry.sheets.map((sheet) => [sheet.spread, sheet]));
    return ids.map((id) => {
      const sheet = found.get(id);
      if (!sheet) throw new Error('The canvas capture does not show ' + id);
      return { id, ...sheet };
    });
  }, reuseKey);
  return { artwork, sheets: metadata ?? [] };
}

// Headless edit-mode Book Check, template declarations, normalized interactive geometry for every spread, and live
// `<RenderedImage>` status streaming. Destroyed automatically once all pictures settle, on idle timeout, or when replaced.
export async function runBookStatus(
  url: string,
  signal: AbortSignal,
  callbacks: {
    onTemplate: (template: TemplateInfo) => void;
    onStatus: (status: RenderStatus, sheets?: SheetMetadata[]) => void;
    onPictures: (pictures: { pending: number; errors: Issue[] }) => void;
  },
  reuseKey?: string,
) {
  let window: BrowserWindow | undefined;
  let entry: WarmStatusWindow | undefined;
  const lifecycle = new AbortController();
  const runSignal = AbortSignal.any([signal, lifecycle.signal]);
  let stop: ReturnType<typeof setInterval> | undefined;
  let abort = () => {};
  let failed = () => {};
  let statusSent = false;
  let picturesSettled = false;
  let destroyWindow = false;
  let lastPictureErrors: Issue[] = [];
  let job = 0;
  try {
    signal.throwIfAborted();
    const address = URL.parse(url);
    if (!address || address.protocol !== desktopScheme + ':' || address.host !== 'render' ||
        address.username || address.password || !/^\/render\/[a-f0-9-]{36}$/.test(address.pathname)) {
      throw new PreviewError('render-failed', 'The render session URL is invalid.');
    }
    const revisionId = address.pathname.split('/').pop() ?? '';
    address.search = new URLSearchParams({ view: 'book-status' }).toString();
    address.hash = '';
    if (reuseKey) {
      const existing = warmStatusWindows.get(reuseKey);
      if (existing && !existing.window.isDestroyed() && !existing.window.webContents.isDestroyed() && !existing.window.webContents.isCrashed()) {
        window = existing.window;
        entry = existing;
        clearWarmStatusTimer(window);
      } else {
        if (existing) destroyRenderWindow(existing.window);
        window = createRenderWindow({ width: 1024, height: 800 });
        entry = { window, revision: '', job: 0 };
        warmStatusWindows.set(reuseKey, entry);
        while (warmStatusWindows.size > maxWarmStatusWindows) {
          const oldest = warmStatusWindows.keys().next().value;
          if (oldest === undefined || oldest === reuseKey) break;
          const evicted = warmStatusWindows.get(oldest);
          warmStatusWindows.delete(oldest);
          if (evicted) destroyRenderWindow(evicted.window);
        }
      }
    } else {
      window = createRenderWindow({ width: 1024, height: 800 });
    }
    const host = window;
    job = ++statusJobCounter;
    if (entry) entry.job = job;
    const fresh = !entry || !entry.revision;
    const idleMs = renderIdleMs('preview');
    let last = Date.now();
    stop = setInterval(() => {
      if (Date.now() - last > idleMs) {
        lifecycle.abort(new PreviewError('render-timeout', statusSent
          ? 'Timed out drawing pictures: nothing finished drawing for ' + idleMs / 1000 + ' s.'
          : 'Timed out rendering the book: nothing finished drawing for ' + idleMs / 1000 + ' s.'));
      } else if (!host.isDestroyed()) {
        void host.webContents.executeJavaScript('globalThis.imageflowRenderActivity || 0').then((at: unknown) => {
          if (typeof at === 'number' && at > last) last = at;
        }, () => {});
      }
    }, 1000);
    failed = () => lifecycle.abort(new PreviewError('render-failed', statusSent
      ? 'The book renderer stopped while drawing pictures.'
      : 'The book renderer stopped before it was ready.'));
    host.webContents.once('render-process-gone', failed);
    host.once('closed', failed);
    const cancelled = new Promise<never>((_, reject) => {
      abort = () => reject(runSignal.reason);
      runSignal.addEventListener('abort', abort, { once: true });
    });
    await Promise.race([cancelled, (async () => {
      let result: RenderResult;
      let sheets: SheetMetadata[] | undefined;
      if (!fresh && reuseKey) {
        // Push the new revision's data into the warm status frame; it keeps its template module, memoize() caches and
        // React root, reconciling only the changed spreads.
        const updated: { status: RenderStatus; preview: Window['imageflowPreview']; sheets?: SheetMetadata[]; superseded?: true } =
          await host.webContents.executeJavaScript(`(async () => {
            const response = await fetch(${JSON.stringify(address.pathname + '/data')});
            if (!response.ok) throw new Error('Could not load the book data (' + response.status + ').');
            const data = await response.json();
            return await window.imageflowRunBookStatus(data, ${JSON.stringify(revisionId)});
          })()`);
        runSignal.throwIfAborted();
        if (updated.superseded) {
          picturesSettled = true;
          return;
        }
        result = updated;
        sheets = updated.sheets;
      } else {
        try {
          await host.loadURL(address.href);
        } catch (error) {
          if (runSignal.aborted) throw error;
          if (host.webContents.getURL() !== address.href) throw error;
        }
        runSignal.throwIfAborted();
        // Stream template declarations as soon as the template module finishes loading (before spreads finish validating).
        void host.webContents.executeJavaScript('window.imageflowTemplate ?? window.imageflowTemplateReady').then((info: unknown) => {
          if (!runSignal.aborted && info && typeof info === 'object') {
            last = Date.now();
            callbacks.onTemplate(info as TemplateInfo);
          }
        }, () => {});
        result = await host.webContents.executeJavaScript(`
          window.imageflowRenderStatus
            ? { status: window.imageflowRenderStatus, preview: window.imageflowPreview }
            : (window.imageflowRenderReady ?? new Promise((resolve) => {
                function check() {
                  if (window.imageflowRenderStatus) resolve({ status: window.imageflowRenderStatus, preview: window.imageflowPreview });
                  else setTimeout(check, 50);
                }
                check();
              }))
        `);
        runSignal.throwIfAborted();
        sheets = result.status.state === 'ready'
          ? await host.webContents.executeJavaScript('window.imageflowSheetMetadata') : undefined;
      }
      const status = result.status;
      runSignal.throwIfAborted();
      last = Date.now();
      statusSent = true;
      callbacks.onStatus(status, sheets);
      if (status.state !== 'ready') {
        picturesSettled = true;
        destroyWindow = true;
        return;
      }
      if (entry) entry.revision = revisionId;
      // Stream `<RenderedImage>` and custom photo-render progress until every picture settles, then keep the warm
      // window for the next edit (it is released when idle, replaced or closed).
      while (!runSignal.aborted) {
        const update: { pending: number; errors: Issue[] } | null = await host.webContents.executeJavaScript(
          'window.imageflowNextPictures ? window.imageflowNextPictures() : null',
        );
        if (runSignal.aborted) break;
        if (!update) {
          picturesSettled = true;
          break;
        }
        last = Date.now();
        lastPictureErrors = update.errors;
        callbacks.onPictures(update);
        if (update.pending === 0) {
          picturesSettled = true;
          break;
        }
      }
    })()]);
  } catch (error) {
    if (signal.aborted) return;
    destroyWindow = true;
    const message = error instanceof Error ? error.message : 'The book renderer stopped before it was ready.';
    if (!statusSent) {
      callbacks.onStatus({ state: 'error', message });
    } else if (!picturesSettled) {
      callbacks.onPictures({
        pending: 0,
        errors: [...lastPictureErrors, { message, code: 'rendered-image-failed' }],
      });
    }
  } finally {
    if (stop) clearInterval(stop);
    runSignal.removeEventListener('abort', abort);
    if (window) {
      if (!window.isDestroyed()) {
        window.webContents.removeListener('render-process-gone', failed);
        window.removeListener('closed', failed);
      }
      const owned = entry?.job === job;
      if (destroyWindow && (!entry || owned)) {
        destroyRenderWindow(window);
      } else if (reuseKey && owned) {
        keepWarmStatusWindow(reuseKey, window);
      } else if (!reuseKey) {
        destroyRenderWindow(window);
      }
    }
  }
}
