// Presentation helpers for the React editor when it runs in the native app's embedded browser.
//
// The lifecycle itself (opening a spread by identity, finishing active editors and draining the real save queue,
// reloading a revision and disposing) lives in React (`src/embedded-editor.ts` and `App.tsx`) and is called by
// editor-bridge.js. This module only owns the embedded viewport styling and measurements, which are presentation
// details of the browser view rather than editor state:
//
// - injects the isolation stylesheet and class that reduce the full editor to one full-window live sheet;
// - keeps the sheet's cached artwork (or an optional host preview URL, see below) under the live iframe while a
//   revision handoff has cleared the frame (`data-ready` absent);
// - asks React's ResizeObserver to re-measure the stage after a sheet switch, without touching editor state or
//   synthesizing any user interaction;
// - clips the crop editor to its page half and keeps `.crop-ghost` outside the clipped half;
// - exposes `window.__imageflowDrag` so the native asset strip can drive the editor's own drag-and-drop
//   (see the drag bridge below): the host moves a native drag over the webview, the editor's real
//   `dragover`/`drop` handlers answer, place the asset and draw their own drop-target highlight.
//
// The host may supply a preview image for the fallback under the live iframe:
//
//   window.__imageflowPreviewURL = 'blob:...' | 'data:image/png;base64,...' | 'http://...'
//     // or: async ({ spreadId, revision }) => url | undefined
//
// It is read on mount and refreshed when a revision becomes ready. It never replaces a ready live iframe.

const STYLE_ID = 'imageflow-live-editor-isolation';
const HTML_CLASS = 'imageflow-live-editor-isolated';

const ISOLATION_CSS = `
/* For full-bleed photos allow the image to extend over the gutter, without
   darkening the entire facing page during a drag. */
html.${HTML_CLASS} .crop-editor.active .crop-window { box-shadow: none !important; }
/* The edit bars are drawn natively at the bottom of the canvas (window.__imageflowEditBar), so they neither
   float inside the spread nor scale with zoom. They stay laid out, only invisible, so the flyouts anchored to them
   (discard prompt, save errors, restored drafts) still show. A popover's own bar keeps the focus, for its keys, and so
   is there, without a look of its own. */
html.${HTML_CLASS} :is(.crop-toolbar, .inline-editor-bar, .edit-popover-compact > *) { visibility: hidden !important; pointer-events: none !important; }
html.${HTML_CLASS} .edit-popover-compact { background: none !important; border-color: transparent !important; box-shadow: none !important; outline: none !important;
  backdrop-filter: none !important; pointer-events: none !important; }
html.${HTML_CLASS} :is(.crop-toolbar, .inline-editor-bar, .edit-popover-compact) .bar-flyout { visibility: visible !important; pointer-events: auto !important; }
html.${HTML_CLASS} .crop-editor[data-imageflow-clip="left"] { clip-path: inset(0 50% 0 0) !important; }
html.${HTML_CLASS} .crop-editor[data-imageflow-clip="right"] { clip-path: inset(0 0 0 50%) !important; }
html.${HTML_CLASS}, html.${HTML_CLASS} body {
  width: 100vw !important;
  height: 100vh !important;
  margin: 0 !important;
  overflow: hidden !important;
  background: #fff !important;
}
html.${HTML_CLASS} .studio {
  display: block !important;
  width: 100vw !important;
  height: 100vh !important;
  min-width: 0 !important;
  min-height: 0 !important;
  grid-template: none !important;
  overflow: hidden !important;
  background: #fff !important;
}
html.${HTML_CLASS} .editor-shell {
  display: block !important;
  width: 100vw !important;
  height: 100vh !important;
  overflow: hidden !important;
}
html.${HTML_CLASS} .toolbar,
html.${HTML_CLASS} .status-bar,
html.${HTML_CLASS} .project-panel,
html.${HTML_CLASS} .panel-divider,
html.${HTML_CLASS} .panel-track,
html.${HTML_CLASS} .panel-handle,
html.${HTML_CLASS} .sources-host,
html.${HTML_CLASS} .inspector-host,
html.${HTML_CLASS} .update-notice {
  display: none !important;
}
html.${HTML_CLASS} .workspace {
  display: block !important;
  position: relative !important;
  width: 100vw !important;
  height: 100vh !important;
  min-width: 0 !important;
  min-height: 0 !important;
  grid-template: none !important;
  overflow: hidden !important;
}
html.${HTML_CLASS} .workspace-center {
  display: block !important;
  position: absolute !important;
  inset: 0 !important;
  width: 100vw !important;
  height: 100vh !important;
  min-width: 0 !important;
  min-height: 0 !important;
  grid-template: none !important;
  overflow: hidden !important;
}
html.${HTML_CLASS} .canvas-wrap {
  position: absolute !important;
  inset: 0 !important;
  width: 100vw !important;
  height: 100vh !important;
  min-height: 0 !important;
  overflow: hidden !important;
  background: #fff !important;
}
html.${HTML_CLASS} .canvas-wrap > :is(.preview-state, .preview-message, .book-loading) {
  display: none !important;
}
html.${HTML_CLASS} .canvas {
  position: absolute !important;
  inset: 0 !important;
  width: 100vw !important;
  height: 100vh !important;
  overflow: hidden !important;
  background: #fff !important;
  container-type: size !important;
  scrollbar-gutter: auto !important;
}
html.${HTML_CLASS} .canvas:focus-visible {
  outline: none !important;
}
html.${HTML_CLASS} .stage {
  position: absolute !important;
  inset: 0 !important;
  width: 100vw !important;
  height: 100vh !important;
  max-width: none !important;
  margin: 0 !important;
  padding: 0 !important;
  border: 0 !important;
  gap: 0 !important;
  display: block !important;
  grid-template: none !important;
  overflow: hidden !important;
  --canvas-fit-width: 100vw !important;
  --canvas-zoom: 1 !important;
  --canvas-columns: 1 !important;
}
html.${HTML_CLASS} .stage > .canvas-sheet {
  display: none !important;
}
html.${HTML_CLASS} .stage > .canvas-sheet:has(.canvas-live-frame) {
  display: block !important;
  position: absolute !important;
  inset: 0 !important;
  width: 100vw !important;
  height: 100vh !important;
  min-width: 0 !important;
  margin: 0 !important;
  padding: 0 !important;
  gap: 0 !important;
}
html.${HTML_CLASS} .stage > .canvas-sheet:has(.canvas-live-frame) > .sheet-label {
  display: none !important;
}
html.${HTML_CLASS} .stage > .canvas-sheet:has(.canvas-live-frame) > .canvas-sheet-frame {
  position: absolute !important;
  inset: 0 !important;
  width: 100vw !important;
  height: 100vh !important;
  max-width: none !important;
  max-height: none !important;
  aspect-ratio: auto !important;
  margin: 0 !important;
  box-shadow: none !important;
  background: #fff !important;
}
/* Real cached artwork stays under the live frame as the fallback while a revision handoff clears it. */
html.${HTML_CLASS} .stage > .canvas-sheet:has(.canvas-live-frame) > .canvas-sheet-frame > .artwork-preview {
  position: absolute !important;
  inset: 0 !important;
  display: block !important;
  width: 100% !important;
  height: 100% !important;
  max-width: none !important;
  max-height: none !important;
  aspect-ratio: auto !important;
  background-color: #fff !important;
}
html.${HTML_CLASS} .stage > .canvas-sheet:has(.canvas-live-frame) > .canvas-sheet-frame.imageflow-live-fallback > iframe.canvas-live-frame:not([data-ready]) {
  opacity: 0 !important;
}
html.${HTML_CLASS} .stage > .canvas-sheet:has(.canvas-live-frame) > .canvas-sheet-frame > :is(
  .sheet-selection, .facing-page-selection, .active-spread-page, .guides, .cover-guides, .thumbnail-empty
) {
  display: none !important;
}
html.${HTML_CLASS} .canvas-live-frame {
  pointer-events: none !important;
}
html.${HTML_CLASS} .canvas-sheet-hover,
html.${HTML_CLASS} .sheet-hover {
  display: none !important;
}
`;

function settleFrame() {
  return new Promise((resolve) => {
    let settled = false;
    const done = () => { if (!settled) { settled = true; resolve(); } };
    requestAnimationFrame(() => requestAnimationFrame(done));
    setTimeout(done, 100);
  });
}

// requestAnimationFrame never fires while the webview is occluded or hidden, so every frame wait schedules
// a timer alongside it; whichever runs first wins and the other becomes a no-op. Without the fallback,
// deadlines would stop advancing in occluded webviews.
function afterPaint(step) {
  let ran = false;
  const run = () => { if (ran) return; ran = true; step(); };
  requestAnimationFrame(run);
  setTimeout(run, 100);
}

function afterTwoPaints(step) {
  let ran = false;
  const run = () => { if (ran) return; ran = true; step(); };
  requestAnimationFrame(() => requestAnimationFrame(run));
  setTimeout(run, 100);
}

// Native→React drag-and-drop (#534). The native asset strip owns the drag; the React editor owns the drop
// targets. The host drives the drag through `window.__imageflowDrag` as the pointer moves over the webview:
//
//   move(kind, id, x, y)  → { hit, target? }  hit: the editor accepted a drop at (x, y) — its real dragover
//                                  handler called preventDefault() exactly as for a platform drag.
//   drop(kind, id, x, y)  → { dropped }       ends the drag with a real drop event; dropped: the editor
//                                  took it (the drop was legal where dragover was accepted).
//   cancel()              → { cancelled }      dragleave on the last target, drag state cleared.
//
// `kind` is 'photo' | 'text' and `id` the asset's ID in the book. (x, y) are CSS pixels relative to the
// editor viewport, i.e. clientX/clientY. The events carry what the editor's handlers read for a platform
// drag (src/source-items.ts): 'application/x-imageflow-photo' / 'application/x-imageflow-text', with the
// ID as the data. The editor draws its own drop-target highlight (App.tsx renders .box-highlight from the
// same dragover), so the host only needs `hit` to allow the drop and `target` to tell targets apart.
const PHOTO_MIME = 'application/x-imageflow-photo';
const TEXT_MIME = 'application/x-imageflow-text';
// The drag the host is driving: the last element dragenter'd (for dragleave), and the last point.
const dragState = { kind: 'photo', id: '', x: 0, y: 0, target: null };

function dragMimeOf(kind) {
  return kind === 'photo' ? PHOTO_MIME : kind === 'text' ? TEXT_MIME : '';
}

// A DataTransfer the editor's handlers read like a platform drag's: `types` gates the dragover (App.tsx),
// getData feeds the drop. Where the engine has no DataTransfer constructor, or one that drops custom MIME
// types, a plain object stands in: the editor only reads types/items/files/getData/setData and writes
// dropEffect/effectAllowed.
function makeDataTransfer(mime, id) {
  try {
    const transfer = new DataTransfer();
    transfer.setData(mime, id);
    const types = transfer.types;
    const listed = Array.isArray(types) ? types.includes(mime)
      : typeof types?.includes === 'function' ? types.includes(mime)
      : [...(types ?? [])].includes(mime);
    if (listed && transfer.getData(mime) === id) return transfer;
  } catch { /* no usable DataTransfer constructor (older WebKit) */ }
  const data = new Map([[mime, id]]);
  return {
    types: [mime],
    items: [],
    files: [],
    effectAllowed: 'uninitialized',
    dropEffect: 'none',
    getData(type) { return data.get(type) ?? ''; },
    setData(type, value) { data.set(type, value); },
    clearData(type) { if (type === undefined) data.clear(); else data.delete(type); },
  };
}

// A drag event with clientX/clientY and our dataTransfer. Chromium honours the DragEvent constructor's
// dataTransfer member; WebKit may drop it and older engines lack the constructor, so a MouseEvent of the
// same type serves (React reads only dataTransfer off it) with the dataTransfer installed on the instance.
function makeDragEvent(type, x, y, transfer) {
  const init = { bubbles: true, cancelable: true, clientX: x, clientY: y };
  let event;
  try {
    event = new DragEvent(type, { ...init, dataTransfer: transfer });
  } catch {
    event = new MouseEvent(type, init);
  }
  if (!event || event.dataTransfer == null) {
    try {
      Object.defineProperty(event, 'dataTransfer', { value: transfer, configurable: true, writable: true });
    } catch { /* the engine keeps its own value; the drag carries no data here */ }
  }
  return event;
}

// The deepest element at CSS-pixel (x, y) in the editor viewport, or null outside it.
function elementAt(x, y) {
  if (!Number.isFinite(x) || !Number.isFinite(y)) return null;
  const element = document.elementFromPoint(x, y);
  return element && element.nodeType === 1 ? element : null;
}

// A stable name for what the drag is over: the sheet it is on and the element beneath the pointer. The
// editor's own highlight says which box; this tells the host when that changed.
function targetLabel(element) {
  if (!element) return undefined;
  const sheet = element.closest?.('[data-canvas-spread]')?.getAttribute('data-canvas-spread') ?? '';
  const tag = (element.tagName || '').toLowerCase();
  const classes = typeof element.className === 'string' && element.className.trim()
    ? '.' + element.className.trim().split(/\s+/).slice(0, 3).join('.') : '';
  const identity = element.id ? '#' + element.id : '';
  return (sheet ? sheet + ':' : '') + tag + identity + classes;
}

// dragleave on the last target, as a platform drag sends when it moves on (App.tsx clears its highlight).
function leaveTarget(transfer) {
  const target = dragState.target;
  dragState.target = null;
  if (target?.isConnected) target.dispatchEvent(makeDragEvent('dragleave', dragState.x, dragState.y, transfer));
}

function dragMove(kind, id, x, y) {
  const mime = dragMimeOf(kind);
  if (!mime) return { hit: false };
  const assetId = String(id ?? '');
  const transfer = makeDataTransfer(mime, assetId);
  dragState.kind = kind;
  dragState.id = assetId;
  dragState.x = x;
  dragState.y = y;
  const element = elementAt(x, y);
  if (!element) {
    leaveTarget(transfer);
    return { hit: false };
  }
  if (dragState.target && dragState.target !== element) leaveTarget(transfer);
  if (dragState.target !== element) {
    dragState.target = element;
    element.dispatchEvent(makeDragEvent('dragenter', x, y, transfer));
  }
  const over = makeDragEvent('dragover', x, y, transfer);
  element.dispatchEvent(over);
  return { hit: over.defaultPrevented, ...(element ? { target: targetLabel(element) } : {}) };
}

function dragDrop(kind, id, x, y) {
  const mime = dragMimeOf(kind);
  if (!mime) return { dropped: false };
  const assetId = String(id ?? '');
  const transfer = makeDataTransfer(mime, assetId);
  dragState.kind = kind;
  dragState.id = assetId;
  dragState.x = x;
  dragState.y = y;
  const element = elementAt(x, y);
  // A platform drag ends with dragover then drop where the pointer released; the drop is legal only where
  // the dragover was accepted, which is exactly what the editor's own handlers check.
  let hit = false;
  if (element) {
    if (dragState.target && dragState.target !== element) leaveTarget(transfer);
    if (dragState.target !== element) {
      dragState.target = element;
      element.dispatchEvent(makeDragEvent('dragenter', x, y, transfer));
    }
    const over = makeDragEvent('dragover', x, y, transfer);
    element.dispatchEvent(over);
    hit = over.defaultPrevented;
  } else {
    leaveTarget(transfer);
  }
  let dropped = false;
  if (hit) {
    const event = makeDragEvent('drop', x, y, transfer);
    element.dispatchEvent(event);
    dropped = event.defaultPrevented;
  }
  dragState.target = null;
  return { dropped };
}

function dragCancel() {
  const had = !!dragState.target;
  leaveTarget(makeDataTransfer(dragMimeOf(dragState.kind), dragState.id));
  return { cancelled: had };
}

/** Exposes the drag bridge for the native shell. Idempotent. */
function installDragBridge() {
  if (window.__imageflowDrag) return;
  window.__imageflowDrag = {
    photoMime: PHOTO_MIME,
    textMime: TEXT_MIME,
    move: dragMove,
    drop: dragDrop,
    cancel: dragCancel,
  };
}


// The app measures `.canvas-sheet-frame` rectangles with a ResizeObserver on the canvas and stage. Isolating the live
// sheet changes which sheet is displayed without changing their size, so after a sheet switch we briefly resize the
// stage by a pixel and restore it to make the observer re-run. The live iframe itself is sized independently
// (100vw x 100vh), so nothing visible moves.
function installGeometryRefresh() {
  const stage = document.querySelector('.stage');
  if (!stage) return false;
  const previous = window.__imageflowNativeCanvasLive;
  if (previous?.dispose) previous.dispose();
  else previous?.observer?.disconnect();
  const state = window.__imageflowNativeCanvasLive = {};
  state.disposed = false;
  state.pending = false;
  state.lastReadySpread = null;
  state.lastMeasuredSpread = null;
  state.lastMeasureAt = 0;
  state.previewUrl = '';
  state.previewLoadedUrl = '';
  state.previewStatus = 'idle';
  state.previewToken = 0;
  state.previewKey = '';
  state.previewLookupToken = 0;
  const liveSheet = () => [...document.querySelectorAll('.stage > .canvas-sheet')]
    .find((sheet) => sheet.querySelector('iframe.canvas-live-frame') && getComputedStyle(sheet).display !== 'none');
  const applyPreviewBackground = (preview, url) => {
    if (!preview || preview.dataset.imageflowPreviewUrl === url) return;
    preview.dataset.imageflowPreviewUrl = url;
    preview.style.backgroundImage = 'url(' + JSON.stringify(url) + ')';
    preview.style.backgroundSize = 'contain';
    preview.style.backgroundPosition = 'center';
    preview.style.backgroundRepeat = 'no-repeat';
  };
  const updateFallback = () => {
    const sheet = liveSheet();
    const host = sheet?.querySelector('.canvas-sheet-frame');
    if (state.fallbackHost && state.fallbackHost !== host) state.fallbackHost.classList.remove('imageflow-live-fallback');
    state.fallbackHost = host ?? null;
    if (!host) return;
    const iframe = sheet.querySelector('iframe.canvas-live-frame');
    const ready = !!iframe?.hasAttribute('data-ready');
    const spreadId = iframe?.dataset.spread ?? '';
    const revision = iframe?.dataset.revision ?? '';
    const key = spreadId + ':' + revision + ':' + (ready ? '1' : '0');
    const raw = window.__imageflowPreviewURL;
    if (typeof raw === 'string') {
      if (raw && raw !== state.previewStringUrl) {
        state.previewStringUrl = raw;
        loadPreview(raw);
      }
    } else if (typeof raw === 'function') {
      if (raw !== state.previewFunction) {
        state.previewFunction = raw;
        state.previewKey = '';
      }
      const covered = state.previewStatus === 'ok' || state.previewStatus === 'loading';
      if ((ready || !covered) && state.previewKey !== key) {
        state.previewKey = key;
        const token = ++state.previewLookupToken;
        Promise.resolve().then(() => raw({ spreadId, revision })).then((value) => {
          if (state.disposed || token !== state.previewLookupToken) return;
          if (typeof value === 'string' && value) loadPreview(value);
        }).catch(() => {});
      }
    } else if (raw === undefined || raw === null) {
      state.previewStringUrl = '';
      state.previewFunction = undefined;
    }
    const artwork = host.querySelector(':scope > .artwork-preview > .artwork-preview-image');
    const artworkReady = !!artwork && artwork.complete && artwork.naturalWidth > 0;
    const preview = host.querySelector(':scope > .artwork-preview');
    const previewReady = state.previewStatus === 'ok' && !!state.previewLoadedUrl;
    if (previewReady) applyPreviewBackground(preview, state.previewLoadedUrl);
    host.classList.toggle('imageflow-live-fallback', artworkReady || previewReady);
  };
  function loadPreview(url) {
    if (url === state.previewUrl && (state.previewStatus === 'ok' || state.previewStatus === 'loading')) return;
    state.previewUrl = url;
    state.previewStatus = 'loading';
    const token = ++state.previewToken;
    const image = new Image();
    image.onload = () => {
      if (state.disposed || token !== state.previewToken) return;
      state.previewStatus = 'ok';
      state.previewLoadedUrl = url;
      updateFallback();
    };
    image.onerror = () => {
      if (state.disposed || token !== state.previewToken) return;
      state.previewStatus = 'error';
      state.previewUrl = '';
      updateFallback();
    };
    image.decoding = 'async';
    image.src = url;
  }
  const checkCrop = () => {
    for (const editor of document.querySelectorAll('.crop-editor')) {
      const window_ = editor.querySelector('.crop-window');
      if (!window_) {
        editor.removeAttribute('data-imageflow-clip');
        continue;
      }
      const editorRect = editor.getBoundingClientRect();
      const frameRect = window_.getBoundingClientRect();
      if (!(editorRect.width > 0 && editorRect.height > 0 && frameRect.width > 0 && frameRect.height > 0)) {
        editor.removeAttribute('data-imageflow-clip');
        continue;
      }
      const middle = editorRect.left + editorRect.width / 2;
      // A full-page photo fills its entire page. Clipping there would hide
      // the whole area outside the crop, including the edge across the gutter.
      if (frameRect.width >= editorRect.width / 2 - 2) {
        editor.removeAttribute('data-imageflow-clip');
        continue;
      }
      const clip = frameRect.right <= middle + 2 ? 'left' : frameRect.left >= middle - 2 ? 'right' : '';
      if (clip) editor.setAttribute('data-imageflow-clip', clip);
      else editor.removeAttribute('data-imageflow-clip');
    }
  };
  const scheduleCropCheck = () => {
    if (state.cropFrame) return;
    state.cropFrame = requestAnimationFrame(() => {
      state.cropFrame = 0;
      if (!state.disposed) checkCrop();
    });
  };
  const measure = () => {
    if (state.pending || !stage) return;
    state.pending = true;
    const target = state.measureFor ?? state.lastReadySpread;
    stage.style.setProperty('width', 'calc(100vw - 1px)', 'important');
    stage.style.setProperty('height', 'calc(100vh - 1px)', 'important');
    requestAnimationFrame(() => requestAnimationFrame(() => {
      stage.style.removeProperty('width');
      stage.style.removeProperty('height');
      state.pending = false;
      if (state.disposed) return;
      state.lastMeasuredSpread = target;
      state.lastMeasureAt = performance.now();
    }));
  };
  const check = () => {
    if (state.disposed) return;
    updateFallback();
    checkCrop();
    const frame = [...document.querySelectorAll('.stage > .canvas-sheet iframe.canvas-live-frame[data-current][data-ready]')]
      .find((node) => getComputedStyle(node.closest('.canvas-sheet')).display !== 'none');
    const id = frame?.dataset.spread;
    if (!id || id === state.lastReadySpread) return;
    state.lastReadySpread = id;
    state.measureFor = id;
    measure();
  };
  state.measure = measure;
  state.check = check;
  state.observer = new MutationObserver(check);
  state.observer.observe(stage, {
    subtree: true, childList: true, attributes: true,
    attributeFilter: ['data-ready', 'data-current', 'data-spread', 'data-revision', 'class', 'style', 'src'],
  });
  state.cropObserver = new MutationObserver(scheduleCropCheck);
  if (document.body) {
    state.cropObserver.observe(document.body, {
      subtree: true, childList: true, attributes: true, attributeFilter: ['class', 'style'],
    });
  }
  state.onResize = scheduleCropCheck;
  window.addEventListener('resize', state.onResize);
  state.onLoad = () => { if (!state.disposed) check(); };
  stage.addEventListener('load', state.onLoad, true);
  stage.addEventListener('error', state.onLoad, true);
  state.dispose = () => {
    if (state.disposed) return;
    state.disposed = true;
    state.observer?.disconnect();
    state.cropObserver?.disconnect();
    if (state.cropFrame) cancelAnimationFrame(state.cropFrame);
    window.removeEventListener('resize', state.onResize);
    stage.removeEventListener('load', state.onLoad, true);
    stage.removeEventListener('error', state.onLoad, true);
    state.previewToken++;
    state.previewLookupToken++;
    stage.style.removeProperty('width');
    stage.style.removeProperty('height');
    for (const node of document.querySelectorAll('.canvas-sheet-frame.imageflow-live-fallback')) node.classList.remove('imageflow-live-fallback');
    for (const node of document.querySelectorAll('.crop-editor[data-imageflow-clip]')) node.removeAttribute('data-imageflow-clip');
    for (const node of document.querySelectorAll('.artwork-preview[data-imageflow-preview-url]')) {
      node.style.removeProperty('background-image');
      node.style.removeProperty('background-size');
      node.style.removeProperty('background-position');
      node.style.removeProperty('background-repeat');
      delete node.dataset.imageflowPreviewUrl;
    }
  };
  check();
  return true;
}

let stageWaitObserver;
function ensureGeometryRefresh() {
  if (installGeometryRefresh()) {
    stageWaitObserver?.disconnect();
    stageWaitObserver = undefined;
    return;
  }
  if (stageWaitObserver) return;
  // React may not have rendered `.stage` yet when the embedded page boots; install the observers once it exists.
  stageWaitObserver = new MutationObserver(() => {
    if (!document.documentElement.classList.contains(HTML_CLASS)) return;
    if (installGeometryRefresh()) {
      stageWaitObserver?.disconnect();
      stageWaitObserver = undefined;
    }
  });
  const root = document.body ?? document.documentElement;
  if (root) stageWaitObserver.observe(root, { childList: true, subtree: true });
}

/**
 * The state of the crop or text editor currently open, for the native edit bar. Every change is told to the app over the
 * message channel (event `editBar`, src/page-protocol.ts); `getState` answers a check, and an app that has to take the
 * page down in one read:
 *   getState() -> { version, kind: 'none' }
 *              | { version, kind: 'crop', label, zoom, minZoom, maxZoom, ppi | null, resolutionStatus: 'ok' | 'low' | 'warn',
 *                  canReset, canTurn, canRemove, spread, box, page?, attached: [edit path, …] }
 *              | { version, kind: 'text', label, buttons: [{ id, label, symbol?, active, disabled? }] }
 *   action(name, payload?) -> { ok }, with name one of
 *     'zoom' {value, final?}, 'reset', 'turn' {by: 90 | -90}, 'remove', 'caption', 'format' {id}, 'done', 'discard'.
 * `version` only ever increases and changes whenever the state does.
 * The editors publish through publish()/retract(); nothing in the standalone app calls this.
 */
function installEditBar() {
  if (window.__imageflowEditBar) return;
  let version = 0;
  const sources = new Map();
  const current = () => ['text', 'crop', 'element', 'popover'].map((kind) => sources.get(kind)).find(Boolean);
  const getState = () => {
    const source = current();
    return { version, ...(source ? source.state : { kind: 'none' }) };
  };
  let telling = false;
  const tell = () => {
    version++;
    if (telling) return;
    telling = true;
    // An editor that changes its state retracts the old one and publishes the new one in one go (a React effect): the app
    // hears of the two together, or its bar would go and come back with every keystroke.
    queueMicrotask(() => {
      telling = false;
      window.__imageflowChannel?.event('editBar', getState());
    });
  };
  window.__imageflowEditBar = {
    getState,
    action(name, payload) {
      const source = current();
      if (!source) return { ok: false };
      try {
        const data = payload && typeof payload === 'object' ? payload : {};
        return { ok: source.run(String(name), data) !== false };
      } catch {
        return { ok: false };
      }
    },
    publish(kind, state, run) {
      const before = sources.get(kind);
      if (before && before.run === run && JSON.stringify(before.state) === JSON.stringify(state)) return;
      sources.set(kind, { state, run });
      tell();
    },
    retract(kind, run) {
      if (sources.get(kind)?.run !== run) return;
      sources.delete(kind);
      tell();
    },
  };
}

/** Adds the embedded viewport styling, observers and the native drag bridge. Idempotent. */
export function activate() {
  let style = document.getElementById(STYLE_ID);
  if (!style) {
    style = document.createElement('style');
    style.id = STYLE_ID;
    (document.head ?? document.documentElement).appendChild(style);
  }
  if (style.textContent !== ISOLATION_CSS) style.textContent = ISOLATION_CSS;
  document.documentElement.classList.add(HTML_CLASS);
  ensureGeometryRefresh();
  installDragBridge();
  installEditBar();
}

async function refreshStageGeometry(spreadId) {
  const refreshed = await new Promise((resolve) => {
    const started = performance.now();
    let waited = false;
    const canvas = document.querySelector('main.canvas');
    if (canvas) {
      canvas.scrollTop = 0;
      canvas.scrollLeft = 0;
    }
    let measures = 0;
    const step = () => {
      const state = window.__imageflowNativeCanvasLive;
      if (!state || state.disposed || !document.documentElement.classList.contains(HTML_CLASS)) return resolve(false);
      const frame = [...document.querySelectorAll('.stage > .canvas-sheet iframe.canvas-live-frame[data-current][data-ready]')]
        .find((node) => getComputedStyle(node.closest('.canvas-sheet')).display !== 'none');
      const readyId = frame?.dataset.spread;
      // Every path is bounded: a measure that never lands must not hang the call.
      if (performance.now() - started > 5000) return resolve(false);
      if (readyId === spreadId && !state.pending) {
        if (state.lastMeasuredSpread !== spreadId && measures < 3) {
          measures++;
          state.lastReadySpread = spreadId;
          state.measureFor = spreadId;
          state.measure?.();
          setTimeout(step, 16);
          return;
        }
        if (!waited && performance.now() - (state.lastMeasureAt ?? 0) < 80) {
          waited = true;
          afterTwoPaints(step);
          return;
        }
        return resolve(true);
      }
      afterPaint(step);
    };
    step();
  });
  if (!refreshed) await settleFrame();
}

function measureGeometry(spreadId) {
  const canvas = document.querySelector('main.canvas');
  if (canvas && !document.querySelector('.crop-editor, .inline-text-editor, .edit-popover, .element-editor')) {
    canvas.focus({ preventScroll: true });
  }
  const sheet = [...document.querySelectorAll('.stage > .canvas-sheet')]
    .find((node) => node.dataset.canvasSpread === spreadId);
  const frame = sheet?.querySelector('.canvas-sheet-frame');
  if (!frame) return null;
  const rect = frame.getBoundingClientRect();
  return {
    spreadId,
    x: rect.left, y: rect.top, width: rect.width, height: rect.height,
    viewport: { width: window.innerWidth, height: window.innerHeight },
  };
}

/** Completes presentation work after React has opened a spread: re-measures the stage and returns its geometry. */
export async function afterOpen(spreadId) {
  activate();
  const deadline = Date.now() + 5000;
  while (!document.querySelector('.stage') && Date.now() < deadline) {
    // The timer fallback keeps this deadline advancing while the webview is occluded.
    await new Promise((resolve) => {
      requestAnimationFrame(resolve);
      setTimeout(resolve, 100);
    });
  }
  ensureGeometryRefresh();
  await refreshStageGeometry(spreadId);
  await settleFrame();
  return measureGeometry(spreadId);
}

/** Removes the embedded viewport styling, observers and the native drag bridge. */
export function dispose() {
  stageWaitObserver?.disconnect();
  stageWaitObserver = undefined;
  const state = window.__imageflowNativeCanvasLive;
  if (state?.dispose) state.dispose();
  else state?.observer?.disconnect();
  delete window.__imageflowNativeCanvasLive;
  // End any drag the host left open and take the bridge with the styling.
  dragCancel();
  delete window.__imageflowDrag;
  delete window.__imageflowEditBar;
  document.documentElement.classList.remove(HTML_CLASS);
  document.getElementById(STYLE_ID)?.remove();
}
