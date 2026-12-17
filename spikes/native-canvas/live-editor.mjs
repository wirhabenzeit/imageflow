// Drive the real ImageFlow Electron editor as one sheet-sized live viewport.
//
// `mountEditor(page, spreadId)` takes an existing Playwright page for the editor
// window opened on the starter book (see worker.mjs), selects `spreadId`, and
// injects temporary CSS so the real React `LiveSheetFrame`, `CropEditor` and
// `InlineTextEditor` fill the page viewport edge to edge. Only the selected
// sheet and the editor overlays/toolbars remain visible; the rest of the editor
// UI stays mounted behind the injected stylesheet, so selection, pointer
// handling, keyboard shortcuts, crop tools, inline text editing and navigation
// between sheets all keep working.
//
// `finishEditor(page)` closes/commits any open crop or inline-text editor, waits
// for the save and preview update to settle, and removes the injected CSS so the
// page returns to its normal editor view for the hidden preview capture.
//
// No production files are modified; the stylesheet is installed and removed at
// runtime through the page.
//
// While isolated, the sheet's cached artwork (if the editor has one) stays under
// the live iframe as a fallback, shown whenever a revision handoff clears the
// frame (`data-ready` absent). In an embedded browser whose editor has no cached
// canvas artwork, the host may expose a real preview image for that fallback:
//
//   window.__cefPreviewURL =
//     'blob:...' | 'data:image/png;base64,...' | 'http://...'
//     // or: async ({ spreadId, revision }) => url | undefined
//
// It is read on mount and refreshed when a revision becomes ready; it is never
// required when the editor supplies its own cached artwork, and it never
// replaces the live iframe once the iframe is ready.
//
// Testing with Playwright (from the repository root):
//
//   1. Build the app once: `npm run build` (or `node scripts/stage-desktop.mjs`).
//   2. Quick integrated smoke:
//        fixture=$(mktemp -d)
//        node spikes/native-canvas/refresh.mjs "$fixture"
//        node spikes/native-canvas/worker.mjs --smoke "$fixture/edited"
//   3. Standalone harness with a temp script (or Playwright inspector):
//        import electron from 'electron';
//        import { _electron } from 'playwright-core';
//        import { copySample } from './desktop/sample-book.mjs';
//        import { mountEditor, finishEditor } from './spikes/native-canvas/live-editor.mjs';
//      Launch `.build/desktop` with `IMAGEFLOW_HIDE_WINDOW: '1'`, open a
//      disposable copy of `sample/starter` through `window.imageflow.openProject`
//      (stubbing `dialog.showOpenDialog` as worker.mjs does), resize the editor
//      BrowserWindow to 900 × 455 with `setBounds`, then:
//        await mountEditor(page, 'contents');
//        // click an inline text node inside `iframe.canvas-live-frame[data-current][data-ready]`,
//        // fill `.inline-text-editor iframe [role="textbox"]`, or open `.crop-editor`
//        await finishEditor(page);
//        const saved = await page.evaluate(async () => (await window.imageflow.currentProject()).value.project);
//      Verify the viewport is filled by `.canvas-sheet-frame`, the live iframe is
//      ready, clicked titles/crops save to the disposable project, and after
//      `finishEditor` the injected style is gone and the normal editor chrome is
//      back. `mountEditor(page, anotherId)` can be called again for another sheet.

const STYLE_ID = 'imageflow-live-editor-isolation';
const HTML_CLASS = 'imageflow-live-editor-isolated';
const DEFAULT_TIMEOUT = 30000;

const ISOLATION_CSS = `
/* For full-bleed photos allow the image to extend over the gutter, without
   darkening the entire facing page during a drag. */
html.${HTML_CLASS} .crop-editor.active .crop-window { box-shadow: none !important; }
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

function timeoutMessage(label, timeout) {
  return `Timed out after ${timeout} ms waiting for ${label}.`;
}

async function settleFrame(page) {
  if (page.isClosed?.()) return;
  await page.evaluate(() => new Promise((resolve) => {
    let settled = false;
    const done = () => { if (!settled) { settled = true; resolve(); } };
    requestAnimationFrame(() => requestAnimationFrame(done));
    setTimeout(done, 100);
  }));
}

// The app measures `.canvas-sheet-frame` rectangles with a ResizeObserver on the
// canvas and stage. Isolating the live sheet changes which sheet is displayed
// without changing their size, so after a sheet switch we briefly resize the
// stage by a pixel and restore it to make the observer re-run. The live iframe
// itself is sized independently (100vw × 100vh), so nothing visible moves.
// The app measures `.canvas-sheet-frame` rectangles with a ResizeObserver on the
// canvas and stage. Isolating the live sheet changes which sheet is displayed
// without changing their size, so after a sheet switch we briefly resize the
// stage by a pixel and restore it to make the observer re-run. The live iframe
// itself is sized independently (100vw × 100vh), so nothing visible moves.
//
// The same long-lived in-page runtime keeps two visual details tidy while the
// isolated document stays mounted across warm mounts:
//  - cached artwork (or an optional host preview URL, see the note at the top)
//    sits under the live iframe whenever `data-ready` is absent, so revision
//    handoffs show real sheet artwork instead of a cleared frame;
//  - `.crop-ghost` stays visible, while the crop editor is clipped to the page
//    half that owns the crop box so its ghost and drag scrim never dim facing
//    page text.
async function installGeometryRefresh(page) {
  await page.evaluate(() => {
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
    const stage = document.querySelector('.stage');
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
      const raw = window.__cefPreviewURL;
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
    if (stage) {
      state.observer = new MutationObserver(check);
      state.observer.observe(stage, {
        subtree: true, childList: true, attributes: true,
        attributeFilter: ['data-ready', 'data-current', 'data-spread', 'data-revision', 'class', 'style', 'src'],
      });
    }
    state.cropObserver = new MutationObserver(scheduleCropCheck);
    if (document.body) {
      state.cropObserver.observe(document.body, {
        subtree: true, childList: true, attributes: true, attributeFilter: ['class', 'style'],
      });
    }
    state.onResize = scheduleCropCheck;
    window.addEventListener('resize', state.onResize);
    state.onLoad = () => { if (!state.disposed) check(); };
    stage?.addEventListener('load', state.onLoad, true);
    stage?.addEventListener('error', state.onLoad, true);
    state.dispose = () => {
      if (state.disposed) return;
      state.disposed = true;
      state.observer?.disconnect();
      state.cropObserver?.disconnect();
      if (state.cropFrame) cancelAnimationFrame(state.cropFrame);
      window.removeEventListener('resize', state.onResize);
      stage?.removeEventListener('load', state.onLoad, true);
      stage?.removeEventListener('error', state.onLoad, true);
      state.previewToken++;
      state.previewLookupToken++;
      stage?.style.removeProperty('width');
      stage?.style.removeProperty('height');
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
  });
}

async function refreshStageGeometry(page, spreadId) {
  const refreshed = await page.evaluate(({ htmlClass, spreadId: id }) => new Promise((resolve) => {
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
      if (!state || state.disposed || !document.documentElement.classList.contains(htmlClass)) return resolve(false);
      const frame = [...document.querySelectorAll('.stage > .canvas-sheet iframe.canvas-live-frame[data-current][data-ready]')]
        .find((node) => getComputedStyle(node.closest('.canvas-sheet')).display !== 'none');
      const readyId = frame?.dataset.spread;
      // Every path is bounded: a measure that never lands must not hang the mount.
      if (performance.now() - started > 5000) {
        return resolve(false);
      }
      if (readyId === id && !state.pending) {
        if (state.lastMeasuredSpread !== id && measures < 3) {
          measures++;
          state.lastReadySpread = id;
          state.measureFor = id;
          state.measure?.();
          setTimeout(step, 16);
          return;
        }
        if (!waited && performance.now() - (state.lastMeasureAt ?? 0) < 80) {
          waited = true;
          requestAnimationFrame(() => requestAnimationFrame(step));
          return;
        }
        return resolve(true);
      }
      requestAnimationFrame(step);
    };
    step();
  }), { htmlClass: HTML_CLASS, spreadId });
  if (!refreshed) await settleFrame(page);
}

async function readEditorState(page) {
  return page.evaluate(() => ({
    inlineEditor: !!document.querySelector('.inline-text-editor'),
    inlineBar: !!document.querySelector('.inline-editor-bar'),
    cropEditor: !!document.querySelector('.crop-editor'),
    cropSettling: !!document.querySelector('.crop-editor.settling'),
    cropToolbar: !!document.querySelector('.crop-toolbar'),
    popover: !!document.querySelector('.edit-popover'),
  }));
}

async function waitForNoSelector(page, selector, deadline, label) {
  const remaining = Math.max(100, deadline - Date.now());
  try {
    await page.waitForFunction((selectors) => !document.querySelector(selectors), selector, { timeout: remaining, polling: 50 });
  } catch (error) {
    if (Date.now() >= deadline) throw new Error(timeoutMessage(label, DEFAULT_TIMEOUT));
    throw error;
  }
}

async function waitForIdle(page, deadline) {
  const remaining = Math.max(100, deadline - Date.now());
  try {
    await page.waitForFunction(() => {
      const studio = document.querySelector('.studio');
      const canvas = document.querySelector('main.canvas');
      return !studio?.classList.contains('is-busy') && !canvas?.hasAttribute('aria-busy');
    }, null, { timeout: remaining, polling: 50 });
  } catch (error) {
    if (Date.now() >= deadline) throw new Error(timeoutMessage('the editor to finish saving', DEFAULT_TIMEOUT));
    throw error;
  }
}

async function validateSheet(page, spreadId) {
  if (typeof spreadId !== 'string' || !spreadId) throw new Error('spreadId must be a non-empty string.');
  const result = await page.evaluate(async (id) => {
    const api = window.imageflow;
    if (!api?.currentProject) return { error: 'The ImageFlow editor API is not available on this page.' };
    const current = await api.currentProject();
    if (current?.error) return { error: current.error };
    if (!current?.value?.project) return { error: 'The editor has no open book.' };
    const project = current.value.project;
    const ids = [...(project.cover ? ['.cover'] : []), ...(project.spreads ?? []).map((spread) => spread.id)];
    return ids.includes(id) ? { ok: true } : { error: `Spread ${JSON.stringify(id)} does not exist in the open book.` };
  }, spreadId);
  if (result?.error) throw new Error(result.error);
}

async function selectSpread(page, spreadId, timeout) {
  const remaining = Math.max(100, timeout);
  const deadline = Date.now() + remaining;
  try {
    const handle = await page.waitForFunction((id) => {
      const buttons = [...document.querySelectorAll('button.spread-thumb[data-spread], button.cover-thumb[data-spread]')];
      const button = buttons.find((item) => item.dataset.spread === id);
      if (!button) return false;
      // Coordinates above/outside the thumbnail keep thumbPageAt() from choosing a
      // page side; selecting the sheet keeps its normal default page.
      button.dispatchEvent(new MouseEvent('click', {
        bubbles: true, cancelable: true, view: window, button: 0, clientX: -1000, clientY: -1000,
      }));
      return true;
    }, spreadId, { timeout: remaining, polling: 50 });
    await handle.dispose();
  } catch (error) {
    if (Date.now() >= deadline || /Timeout/i.test(String(error?.message))) {
      throw new Error(`Could not select spread ${JSON.stringify(spreadId)} in the editor.`);
    }
    throw error;
  }
}

async function waitForLiveSheet(page, spreadId, timeout) {
  try {
    await page.waitForFunction((id) => {
      const frames = [...document.querySelectorAll('iframe.canvas-live-frame')];
      const frame = frames.find((node) =>
        node.dataset.spread === id && node.hasAttribute('data-current') && node.hasAttribute('data-ready'));
      if (!frame) return false;
      const sheet = frame.closest('.canvas-sheet');
      const host = frame.closest('.canvas-sheet-frame');
      if (!sheet || !host) return false;
      const style = getComputedStyle(sheet);
      if (style.display === 'none' || style.visibility === 'hidden') return false;
      const rect = host.getBoundingClientRect();
      const width = window.innerWidth;
      const height = window.innerHeight;
      if (rect.width <= 0 || rect.height <= 0) return false;
      if (Math.abs(rect.left) > 1 || Math.abs(rect.top) > 1 ||
          Math.abs(rect.width - width) > 1 || Math.abs(rect.height - height) > 1) return false;
      const frameRect = frame.getBoundingClientRect();
      return Math.abs(frameRect.left - rect.left) <= 1 && Math.abs(frameRect.top - rect.top) <= 1 &&
        Math.abs(frameRect.width - rect.width) <= 1 && Math.abs(frameRect.height - rect.height) <= 1;
    }, spreadId, { timeout, polling: 'raf' });
  } catch (error) {
    if (/Timeout/i.test(String(error?.message))) {
      const detail = await page.evaluate((id) => {
        const frame = [...document.querySelectorAll('iframe.canvas-live-frame')]
          .find((node) => node.dataset.spread === id);
        const studio = document.querySelector('.studio');
        return JSON.stringify({
          spread: id,
          frame: !!frame,
          current: !!frame?.hasAttribute('data-current'),
          ready: !!frame?.hasAttribute('data-ready'),
          busy: !!studio?.classList.contains('is-busy'),
          status: document.querySelector('.status')?.textContent?.trim() ?? '',
        });
      }, spreadId).catch(() => '');
      throw new Error(`The live sheet for ${JSON.stringify(spreadId)} did not become ready.${detail ? ' ' + detail : ''}`);
    }
    throw error;
  }
}

export async function mountEditor(page, spreadId) {
  if (!page) throw new Error('A Playwright editor page is required.');
  page.setDefaultTimeout?.(DEFAULT_TIMEOUT);
  await validateSheet(page, spreadId);

  // If a previous edit is still open, commit/save it before switching sheets.
  const initial = await readEditorState(page);
  if (initial.inlineEditor || initial.cropEditor || initial.popover) {
    await finishEditor(page);
  }
  const isolation = await page.evaluate(({ styleId, htmlClass, css }) => {
    let style = document.getElementById(styleId);
    if (!style) {
      style = document.createElement('style');
      style.id = styleId;
      (document.head ?? document.documentElement).appendChild(style);
    }
    const styleChanged = style.textContent !== css;
    if (styleChanged) style.textContent = css;
    const hadClass = document.documentElement.classList.contains(htmlClass);
    if (!hadClass) document.documentElement.classList.add(htmlClass);
    const state = window.__imageflowNativeCanvasLive;
    return {
      warm: hadClass && !styleChanged && !!state && !state.disposed && !!state.observer,
    };
  }, { styleId: STYLE_ID, htmlClass: HTML_CLASS, css: ISOLATION_CSS });

  if (!isolation.warm) {
    // The geometry refresher binds to `.stage`; on a cold mount React may not have
    // rendered it yet, and a refresher without a stage can never measure.
    await page.waitForFunction(() => !!document.querySelector('.stage'), undefined, { timeout: DEFAULT_TIMEOUT, polling: 'raf' });
    await settleFrame(page);
    await installGeometryRefresh(page);
  }

  const deadline = Date.now() + DEFAULT_TIMEOUT;
  const alreadyShowing = await page.evaluate((id) => {
    const frames = [...document.querySelectorAll('iframe.canvas-live-frame')];
    const frame = frames.find((node) =>
      node.dataset.spread === id && node.hasAttribute('data-current') && node.hasAttribute('data-ready'));
    if (!frame) return false;
    const sheet = frame.closest('.canvas-sheet');
    const host = frame.closest('.canvas-sheet-frame');
    if (!sheet || !host) return false;
    const style = getComputedStyle(sheet);
    if (style.display === 'none' || style.visibility === 'hidden') return false;
    const rect = host.getBoundingClientRect();
    const width = window.innerWidth;
    const height = window.innerHeight;
    if (rect.width <= 0 || rect.height <= 0) return false;
    if (Math.abs(rect.left) > 1 || Math.abs(rect.top) > 1 ||
        Math.abs(rect.width - width) > 1 || Math.abs(rect.height - height) > 1) return false;
    const frameRect = frame.getBoundingClientRect();
    return Math.abs(frameRect.left - rect.left) <= 1 && Math.abs(frameRect.top - rect.top) <= 1 &&
      Math.abs(frameRect.width - rect.width) <= 1 && Math.abs(frameRect.height - rect.height) <= 1;
  }, spreadId);
  if (!alreadyShowing) {
    await selectSpread(page, spreadId, Math.max(100, deadline - Date.now()));
    await waitForLiveSheet(page, spreadId, Math.max(100, deadline - Date.now()));
  }

  // Reset scrolling and let React's ResizeObserver project the stage geometry
  // for the now-fullscreen sheet before callers click or inspect targets.
  await refreshStageGeometry(page, spreadId);
  const geometry = await page.evaluate((id) => {
    const canvas = document.querySelector('main.canvas');
    if (canvas && !document.querySelector('.crop-editor, .inline-text-editor, .edit-popover, .element-editor')) {
      canvas.focus({ preventScroll: true });
    }
    const sheet = [...document.querySelectorAll('.stage > .canvas-sheet')]
      .find((node) => node.dataset.canvasSpread === id);
    const frame = sheet?.querySelector('.canvas-sheet-frame');
    if (!frame) return undefined;
    const rect = frame.getBoundingClientRect();
    return {
      spreadId: id,
      x: rect.left, y: rect.top, width: rect.width, height: rect.height,
      viewport: { width: window.innerWidth, height: window.innerHeight },
    };
  }, spreadId);
  return geometry;
}

export async function finishEditor(page, { keepVisible = false } = {}) {
  if (!page) throw new Error('A Playwright editor page is required.');
  page.setDefaultTimeout?.(DEFAULT_TIMEOUT);
  if (page.isClosed?.()) return;

  const deadline = Date.now() + DEFAULT_TIMEOUT;

  for (let round = 0; round < 8 && Date.now() < deadline; round++) {
    const state = await readEditorState(page);

    if (state.inlineEditor || state.inlineBar) {
      const clicked = await page.evaluate(() => {
        const bar = document.querySelector('.inline-editor-bar');
        const button = bar?.querySelector('button.primary[aria-label="Done"], button[aria-label="Done"]');
        if (!button) return false;
        if (button.disabled) return false;
        button.click();
        return true;
      });
      if (!clicked) {
        // The bar can be busy flushing composition; let it settle and retry.
        await settleFrame(page);
      }
      await waitForNoSelector(page, '.inline-text-editor, .inline-editor-bar', deadline, 'the inline text editor to close after saving');
      continue;
    }

    if (state.cropEditor || state.cropToolbar) {
      if (state.cropSettling) {
        await waitForNoSelector(page, '.crop-editor', deadline, 'the crop editor to finish settling');
        continue;
      }
      // Commit an in-progress pointer drag, if any, before Done closes the editor.
      await page.evaluate(() => {
        const window_ = document.querySelector('.crop-window');
        if (!window_ || !document.querySelector('.crop-editor.active')) return;
        for (const type of ['pointerup', 'pointercancel']) {
          window_.dispatchEvent(new PointerEvent(type, {
            bubbles: true, cancelable: true, pointerId: 1, pointerType: 'mouse', isPrimary: true,
          }));
        }
      });
      const clicked = await page.evaluate(() => {
        const bar = document.querySelector('.crop-toolbar');
        const button = bar?.querySelector('button.primary[aria-label="Done"], button[aria-label="Done"]');
        if (!button || button.disabled) return false;
        button.click();
        return true;
      });
      if (!clicked) await settleFrame(page);
      await waitForNoSelector(page, '.crop-editor, .crop-toolbar', deadline, 'the crop editor to close after saving');
      continue;
    }

    if (state.popover) {
      const clicked = await page.evaluate(() => {
        const bar = document.querySelector('.item-controls.editing-bar');
        const done = bar?.querySelector('button.primary[aria-label="Done"], button[aria-label="Done"]');
        if (done && !done.disabled) { done.click(); return true; }
        const primary = document.querySelector('.edit-popover button.primary');
        if (primary && !primary.disabled) { primary.click(); return true; }
        const close = document.querySelector('.edit-popover .ep-close');
        if (close && !close.disabled) { close.click(); return true; }
        return false;
      });
      if (!clicked) await settleFrame(page);
      await waitForNoSelector(page, '.edit-popover', deadline, 'the parameter editor to close after saving');
      continue;
    }

    break;
  }

  // Wait for the save queue and preview update to go idle before returning.
  await waitForIdle(page, deadline);
  if (keepVisible) return;

  await page.evaluate(({ styleId, htmlClass }) => {
    const state = window.__imageflowNativeCanvasLive;
    if (state?.dispose) state.dispose();
    else state?.observer?.disconnect();
    delete window.__imageflowNativeCanvasLive;
    document.documentElement.classList.remove(htmlClass);
    document.getElementById(styleId)?.remove();
  }, { styleId: STYLE_ID, htmlClass: HTML_CLASS });

  await settleFrame(page);
}
