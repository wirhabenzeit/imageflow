// Host-managed asynchronous rendering (ADR 0006). A layout element whose picture takes time to make, such as a map
// drawn by a WebGL library from remote tiles, renders through <RenderedImage>. The host tells it the element's size,
// the output resolution and a cancellation signal, limits how many run at once, and waits for all of them, with a
// timeout, before a Book check or an export page is final. The result is an image owned by the frame: rendering
// never changes the book's saved content. The book view and thumbnails reuse pictures from their book window's cache.
import { useLayoutEffect, useRef, useState } from 'react';
import { onPage, pageOf } from './page-scope';
import type { PageSide } from './project';
import type { CSSProperties, ReactNode } from 'react';
import { askPreviewPictures, previewPictureUrl, readPreviewPicture, savePreviewPicture } from './preview-picture';
import { renameIds } from './svg-ids';

export type RenderMode = 'preview' | 'check' | 'export';
export type RenderTarget = {
  // The element's size in CSS pixels (96 per inch), as laid out on the page.
  width: number; height: number;
  // Device pixels per CSS pixel: the screen's for previews, the format's target resolution ÷ 96 for export.
  pixelRatio: number;
  mode: RenderMode;
  // Aborted when the element unmounts, its inputs change, or the host gives up on it.
  signal: AbortSignal;
};
// A raster picture (a canvas, or a PNG or JPEG Blob) or a vector one (SVG markup, an <svg> element, or an
// image/svg+xml Blob).
export type RenderedPicture = Blob | HTMLCanvasElement | OffscreenCanvas | SVGSVGElement | string;
export type RenderedImageProps = {
  // Draws the picture for the target. Throw (or reject) to report a failure; the message is shown to the user. One that
  // timed out (an error named `TimeoutError`, or whose message says so) is drawn once more first.
  draw: (target: RenderTarget) => Promise<RenderedPicture>;
  // What `draw` makes. 'vector': SVG, drawn once for every view and resolution (its target's pixelRatio is 1), and an
  // error if it returns pixels. 'raster': pixels by intent, such as satellite imagery. Undeclared, either is accepted,
  // and a raster result is a Book check warning, since a drawn picture prints better as vectors.
  output?: 'vector' | 'raster';
  // Everything `draw` depends on, as JSON-like data. The picture is drawn again when it changes.
  inputs: unknown;
  // Names the picture in progress and failure messages, such as 'Map'.
  label?: string;
  alt?: string;
  className?: string;
  style?: CSSProperties;
  // The Inspector's layout previews draw a picture only for the spread's own layout. Another layout shows the same
  // picture if it was drawn already, else the picture last drawn in that layout for another spread, else `standIn` if
  // given; a layout the book has not drawn yet is drawn once. 'draw' always draws it there.
  layoutPreview?: 'stand-in' | 'draw';
  standIn?: ReactNode;
};

type Settings = { mode: RenderMode; pixelRatio: number; concurrency: number; timeoutMs: number; previewCache?: string; activeSpreads?: ReadonlySet<string>;
  // The cache scope of each template file's pictures, and the template's hash for a picture of no known file.
  pictureScopes?: Record<string, string>; templateHash?: string;
  // Layout previews: a picture not in the cache shows a stand-in instead of being drawn.
  standIns?: boolean;
  // A picture that is neither in the cache nor stood in for keeps its placeholder and is not drawn: the native app shows its
  // layout tiles at once so, and draws the missing pictures afterwards.
  restoredOnly?: boolean;
  // A copy of each picture is kept in the size a layout preview shows it: the native app's hidden sheets make them.
  layoutCopies?: boolean;
  // Time pictures by the clock even with a preview cache: the design proof's hidden window may draw no frames.
  wallClock?: boolean };
export type RenderedImageFailure = { label: string; message: string; spread?: string; element?: string; page?: PageSide; timedOut: boolean };
// Something worth changing about a picture that was drawn: it is pixels without saying so, or has far more of them
// than the output asks for.
export type RenderedImageNote = { label: string; code: 'rendered-image-raster' | 'rendered-image-oversized'; message: string;
  spread?: string; element?: string; page?: PageSide; details?: Record<string, number> };

let settings: Settings = { mode: 'preview', pixelRatio: 1, concurrency: 2, timeoutMs: 60_000 };
let running = 0;
const queue: (() => void)[] = [];
const pending = new Set<Promise<unknown>>();
// The picture each pending task draws, and the pictures still waiting for their spread to be shown or for a pause to end.
const pendingNodes = new Map<Promise<unknown>, HTMLElement>();
const waiting = new Set<HTMLElement>();
const restoring = new Set<Promise<void>>();
const failures = new Map<HTMLElement, RenderedImageFailure>();
const notes = new Map<HTMLElement, RenderedImageNote[]>();

/** Set by the render frame before it renders layouts. */
export function configureRenderedImages(next: Partial<Settings>) {
  settings = { ...settings, ...next };
}

const activationListeners = new Set<() => void>();
let pauseCount = 0;
/** Holds asynchronous picture starts while a two-pass facing-page render settles; resumes when the last hold clears. */
export function pauseRenderedImages(hold: boolean) {
  if (hold) { pauseCount++; return; }
  if (pauseCount > 0 && --pauseCount === 0) {
    for (const listener of activationListeners) listener();
  }
}
/** Whether picture starts are currently held by one or more overlapping two-pass renders. */
export const renderedImagesPaused = () => pauseCount > 0;
/** Lets every picture draw, after a frame drew only those of some spreads first (`activeSpreads`). */
export function activateAllRenderedImages() {
  if (!settings.activeSpreads) return;
  settings = { ...settings, activeSpreads: undefined };
  for (const listener of activationListeners) listener();
}
// Presentation draws pictures only for the current spread and its neighbours. Checks and exports draw all.
export function activateRenderedImageSpreads(spreads: string[]) {
  if (!settings.activeSpreads) return;
  settings.activeSpreads = new Set(spreads);
  for (const listener of activationListeners) listener();
}
const isActive = (node: HTMLElement) => {
  const spread = node.closest<HTMLElement>('[data-spread]')?.dataset.spread;
  return !settings.activeSpreads || !spread || settings.activeSpreads.has(spread);
};
function whenActive(node: HTMLElement, signal: AbortSignal) {
  const active = () => signal.aborted || (pauseCount === 0 && isActive(node));
  if (active()) return Promise.resolve();
  waiting.add(node);
  return new Promise<void>((resolve) => {
    const check = () => {
      if (!active()) return;
      activationListeners.delete(check); signal.removeEventListener('abort', check);
      waiting.delete(node); changed(); resolve();
    };
    activationListeners.add(check); signal.addEventListener('abort', check, { once: true });
    check();
  });
}

const watchers = new Set<() => void>();
const changed = () => { for (const watcher of watchers) watcher(); };
/** Calls `listener` whenever a picture starts drawing, is drawn, fails or goes; returns a function that stops it. */
export function watchRenderedImages(listener: () => void) {
  watchers.add(listener);
  return () => { watchers.delete(listener); };
}
/** The pictures still drawing and the failures on the page now, without waiting. */
export function renderedImageState() {
  return { pending: pending.size, failures: [...failures].filter(([node]) => node.isConnected).map(([, failure]) => failure) };
}

/** Whether a picture is being drawn now; the purity guards allow the declared rendering work meanwhile. */
export const renderingImages = () => running > 0;

const drawingImages = () => [...pending].filter((task) => {
  const node = pendingNodes.get(task);
  return !node || !waiting.has(node) || isActive(node);
});
/** Whether settleRenderedImages would wait for a picture now. */
export const renderedImagesDrawing = () => drawingImages().length > 0;

/**
 * Waits until every picture started so far, and any they start, has finished; returns the failures still on the page.
 * A picture waiting for a spread that is not shown is not waited for: a capture mounts spreads only to flow text into
 * them, and their pictures never draw. One whose spread is shown while this waits is waited for again.
 */
export async function settleRenderedImages(): Promise<RenderedImageFailure[]> {
  for (let busy = drawingImages(); busy.length; busy = drawingImages()) {
    let stop = () => {};
    await Promise.race([Promise.allSettled(busy), new Promise<void>((resolve) => { stop = () => resolve(); watchers.add(stop); })]);
    watchers.delete(stop);
  }
  return [...failures].filter(([node]) => node.isConnected).map(([, failure]) => failure);
}

/** The notes of the pictures on the page now, for the Book check. */
export const renderedImageNotes = () => [...notes].filter(([node]) => node.isConnected).flatMap(([, list]) => list);

// A replacement book or thumbnail frame must restore cached pictures before it becomes visible. Cache misses still draw
// progressively: a slow new map must not delay every other page.
export async function settleRestoredImages() {
  while (restoring.size) await Promise.allSettled([...restoring]);
}

function restorePicture() {
  let done!: () => void;
  const restored = new Promise<void>((resolve) => { done = resolve; });
  restoring.add(restored);
  return () => { restoring.delete(restored); done(); };
}

// When a picture last started or finished drawing; jobs waiting for this frame wait while it moves (render-budget).
const progress = () => { (globalThis as { imageflowRenderActivity?: number }).imageflowRenderActivity = Date.now(); };

async function slot<T>(work: () => Promise<T>) {
  if (running >= settings.concurrency) await new Promise<void>((resolve) => queue.push(resolve));
  running++;
  progress();
  try { return await work(); }
  finally { running--; progress(); queue.shift()?.(); }
}

export const svgType = 'image/svg+xml';
let vectorCopies = 0;

/**
 * An SVG picture as an element of the page, so it prints as vectors and its text uses the template's fonts. Its ids
 * are made unique, because one page may show the same picture twice; it fills the box and is cropped like a raster
 * picture unless it sets its own preserveAspectRatio.
 */
export function vectorPicture(text: string, document: Document) {
  const parsed = new DOMParser().parseFromString(text, svgType);
  const root = parsed.documentElement;
  if (parsed.querySelector('parsererror') || root.localName !== 'svg' || root.namespaceURI !== 'http://www.w3.org/2000/svg') {
    throw new Error('the SVG picture is not well-formed SVG.');
  }
  // Scripts would run in the render frame outside the declared drawing work; a picture never needs them.
  for (const node of [root, ...root.querySelectorAll('*')]) {
    if (node.localName === 'script' || node.localName === 'foreignObject') { node.remove(); continue; }
    for (const { name } of [...node.attributes]) if (/^on/i.test(name)) node.removeAttribute(name);
  }
  if (!root.getAttribute('viewBox')) throw new Error('the SVG picture has no viewBox, so it cannot be scaled to the box.');
  if (!root.hasAttribute('preserveAspectRatio')) root.setAttribute('preserveAspectRatio', 'xMidYMid slice');
  root.setAttribute('width', '100%');
  root.setAttribute('height', '100%');
  root.classList.add('if-rendered-vector');
  const svg = document.importNode(root, true);
  renameIds(svg, '.v' + ++vectorCopies);
  return svg;
}

async function toBlob(picture: RenderedPicture): Promise<Blob> {
  if (picture instanceof Blob) return picture;
  if (typeof picture === 'string') return new Blob([picture], { type: svgType });
  if (!('toBlob' in picture) && !('convertToBlob' in picture)) return new Blob([new XMLSerializer().serializeToString(picture)], { type: svgType });
  if ('convertToBlob' in picture) return picture.convertToBlob({ type: 'image/png' });
  return new Promise((resolve, reject) => picture.toBlob((blob) => blob ? resolve(blob) : reject(new Error('The canvas could not be encoded.')), 'image/png'));
}

/**
 * Calls `expire` once `ms` of drawing time has passed, and returns a function that stops it. Drawing time advances
 * with the window's animation frames, which MapLibre needs to draw a map: while the window is hidden, minimised or on
 * another Space the browser delivers none, and that time is not held against the picture. A long pause between two
 * frames, such as a busy main thread, counts as at most a quarter of a second.
 */
export function frameTimer(expire: () => void, ms: number) {
  let elapsed = 0, last = performance.now(), frame = 0;
  const tick = (now: number) => {
    elapsed += Math.min(Math.max(0, now - last), 250);
    last = now;
    if (elapsed >= ms) { frame = 0; expire(); return; }
    frame = requestAnimationFrame(tick);
  };
  frame = requestAnimationFrame(tick);
  return () => { if (frame) cancelAnimationFrame(frame); frame = 0; };
}

/**
 * Pictures layered in one box, such as shaded relief under a map's lines, may fail together: their messages are
 * stacked one above the other instead of printed over each other. Each failed picture learns its line and the count.
 */
function arrangeFailures(parent: HTMLElement | null) {
  if (!parent) return;
  const failed = [...parent.children].filter((child): child is HTMLElement => child instanceof HTMLElement &&
    child.classList.contains('if-rendered-image') && child.dataset.rendered === 'failed');
  failed.forEach((picture, line) => {
    picture.style.setProperty('--if-failure-line', String(line));
    picture.style.setProperty('--if-failure-lines', String(failed.length));
  });
}

/**
 * The copy of a picture the preview cache keeps. Only screens show it, never a check or an export, so pixels are kept
 * as WebP: a canvas arrives as PNG, which for shaded relief or imagery is about thirteen times larger at the same look
 * (a 3652 × 1860 relief: 9.1 MB as PNG, 0.7 MB as WebP). Vectors, and pictures already compressed, stay as they are.
 */
export async function screenCopy(blob: Blob): Promise<Blob> {
  if (blob.type !== 'image/png' && blob.type !== 'image/bmp') return blob;
  try {
    const bitmap = await createImageBitmap(blob);
    const canvas = new OffscreenCanvas(bitmap.width, bitmap.height);
    canvas.getContext('2d')!.drawImage(bitmap, 0, 0);
    bitmap.close();
    const webp = await canvas.convertToBlob({ type: 'image/webp', quality: .9 });
    return webp.type === 'image/webp' && webp.size < blob.size ? webp : blob;
  } catch { return blob; }
}

/**
 * The copy of a picture that the layout previews show, where it is about a hundred points wide. A vector map can have ten
 * megabytes, and a picker shows a dozen: as they are, loading them took longer than all else a preview does.
 */
export async function layoutCopy(blob: Blob, width: number, height: number): Promise<Blob | undefined> {
  const url = URL.createObjectURL(blob);
  try {
    const image = new Image();
    image.src = url;
    await image.decode();
    const scale = Math.min(1, layoutCopyEdge / Math.max(width, height));
    const canvas = new OffscreenCanvas(Math.max(1, Math.round(width * scale)), Math.max(1, Math.round(height * scale)));
    // It covers the box, cropped to its proportions, as it does on the page.
    const natural = { width: image.naturalWidth || width, height: image.naturalHeight || height };
    const cover = Math.max(canvas.width / natural.width, canvas.height / natural.height);
    const drawn = { width: natural.width * cover, height: natural.height * cover };
    const context = canvas.getContext('2d')!;
    context.imageSmoothingQuality = 'high';
    context.drawImage(image, (canvas.width - drawn.width) / 2, (canvas.height - drawn.height) / 2, drawn.width, drawn.height);
    return await canvas.convertToBlob({ type: 'image/webp', quality: .9 });
  } catch { return undefined; } finally { URL.revokeObjectURL(url); }
}
const layoutCopyEdge = 800;

// Libraries also reject with plain objects or events that carry a message.
const messageOf = (error: unknown) => error instanceof Error ? error.message
  : error && typeof error === 'object' && typeof (error as { message?: unknown }).message === 'string' ? (error as { message: string }).message : String(error);

/**
 * Whether `draw` failed because something it waited for took too long, such as a map tile. `TimeoutError` is the name
 * the web platform gives it (`AbortSignal.timeout`); libraries often say it only in their message (maplibre-contour:
 * "timed out").
 */
export const isTimeout = (error: unknown) => (error as { name?: unknown } | null | undefined)?.name === 'TimeoutError' ||
  /\btimed[ -]?out\b|\btimeout\b/i.test(messageOf(error));

/**
 * Draws, and once more if that timed out: a server that was slow for a moment has often answered by then. Both share the
 * time a picture has, so the second attempt never makes a check or an export wait longer than one slow picture would.
 */
export async function drawWithRetry<T>(draw: () => T | Promise<T>, signal: AbortSignal): Promise<T> {
  try { return await draw(); } catch (error) {
    if (signal.aborted || !isTimeout(error)) throw error;
    return await draw();
  }
}

/**
 * The size of a picture's box in whole CSS pixels. The native app zooms its WebKit page of a sheet, and WebKit rounds `offsetWidth` in zoomed pixels: a box of 1212 pixels is then one
 * of 1213, and the picture that the preview of the sheet has drawn does not fit. The computed size is not rounded. Only that WebKit has this address.
 */
function boxSize(node: HTMLElement): [width: number, height: number] {
  const rounded: [number, number] = [node.offsetWidth, node.offsetHeight];
  if (location.protocol !== 'imageflow-render:' || !rounded[0] || !rounded[1]) return rounded;
  const style = getComputedStyle(node), sum = (...values: string[]) => values.reduce((all, value) => all + parseFloat(value), 0);
  const around = style.boxSizing === 'border-box' ? [0, 0] : [
    sum(style.paddingLeft, style.paddingRight, style.borderLeftWidth, style.borderRightWidth), sum(style.paddingTop, style.paddingBottom, style.borderTopWidth, style.borderBottomWidth)];
  const exact = [parseFloat(style.width) + around[0], parseFloat(style.height) + around[1]];
  // An inline box has no computed size.
  return exact.every(Number.isFinite) ? [Math.round(exact[0]), Math.round(exact[1])] : rounded;
}

/**
 * An image drawn asynchronously by template code, at the element's size and the output's resolution. Until it is
 * ready the box shows a quiet placeholder; a failure shows on the page and is a Book check error, so a missing
 * picture never becomes an incomplete print silently.
 */
// `pictureModule`: the template file that places the picture, set by the bundle (desktop/picture-scopes.ts); not API.
export function RenderedImage({ draw, inputs, output, label = 'Picture', alt = '', className, style, layoutPreview, standIn, pictureModule }:
  RenderedImageProps & { pictureModule?: string }) {
  const [standing, setStanding] = useState(false);
  // Pictures are cached by their source file and its imports (picture-scopes.ts), so other template edits keep them.
  const scope = (pictureModule !== undefined ? settings.pictureScopes?.[pictureModule] : undefined) ?? settings.templateHash ?? '';
  const wrapper = useRef<HTMLDivElement>(null);
  const image = useRef<HTMLImageElement>(null);
  const vector = useRef<HTMLDivElement>(null);
  // The object URL of the raster picture on show; it is released when another picture replaces it or the box goes.
  const shown = useRef<string>(undefined);
  useLayoutEffect(() => () => { if (shown.current) URL.revokeObjectURL(shown.current); }, []);
  // Drawn again when the inputs, the output settings or the box's size change; each drawing keeps the `draw` and
  // settings of the render that started it, so a queued or slow drawing never mixes old and new values.
  const [size, setSize] = useState('');
  const drawnSize = useRef('');
  const { mode, timeoutMs, previewCache } = settings;
  // A declared vector picture is the same at every resolution: it is drawn for a pixel ratio of 1, once for all views.
  const pixelRatio = output === 'vector' ? 1 : settings.pixelRatio;
  const key = JSON.stringify([inputs ?? null, mode, pixelRatio, size, output ?? '', scope]);
  useLayoutEffect(() => {
    const node = wrapper.current!;
    const observer = new ResizeObserver(() => {
      const next = boxSize(node).join('x');
      if (next !== drawnSize.current) setSize(next);
    });
    observer.observe(node);
    return () => observer.disconnect();
  }, []);
  useLayoutEffect(() => {
    const node = wrapper.current!;
    const img = image.current!;
    const controller = new AbortController();
    let [width, height] = boxSize(node);
    drawnSize.current = width + 'x' + height;
    const vectorBox = vector.current!;
    // The picture shown so far stays until a new one replaces it, so a redraw never blanks the box.
    node.dataset.rendered = 'pending';
    arrangeFailures(node.parentElement);
    failures.delete(node);
    notes.delete(node);
    const where = () => ({ ...onPage(pageOf(node)), spread: node.closest<HTMLElement>('[data-spread]')?.dataset.spread, element: node.closest<HTMLElement>('[data-element]')?.dataset.element });
    const found: RenderedImageNote[] = [];
    // In a check or export, a raster picture with far more pixels than the output asks for is scaled down to what it
    // asks for, so it cannot bloat the PDF, and the check says so.
    const fit = async (blob: Blob) => {
      if (blob.type === svgType || mode === 'preview') return blob;
      const bitmap = await createImageBitmap(blob);
      const excess = Math.min(bitmap.width / width, bitmap.height / height) / pixelRatio;
      if (!(excess > 1.25)) { bitmap.close(); return blob; }
      const canvas = new OffscreenCanvas(Math.ceil(bitmap.width / excess), Math.ceil(bitmap.height / excess));
      const context = canvas.getContext('2d')!;
      context.imageSmoothingQuality = 'high';
      context.drawImage(bitmap, 0, 0, canvas.width, canvas.height);
      bitmap.close();
      found.push({ label, code: 'rendered-image-oversized', ...where(),
        message: label + ' is drawn at ' + (Math.round(excess * 10) / 10) + '× the resolution the output asks for' +
          (mode === 'export' ? ' (' + Math.round(excess * pixelRatio * 96) + ' instead of ' + Math.round(pixelRatio * 96) + ' ppi)' : '') +
          '; ImageFlow scales it down.',
        details: { excess: Math.round(excess * 100) / 100 } });
      return canvas.convertToBlob({ type: blob.type === 'image/jpeg' ? 'image/jpeg' : 'image/png', quality: .92 });
    };
    const fail = (message: string, timedOut: boolean) => {
      // On screen the last picture drawn here stays under the message, such as the map before a slow redraw; a check
      // or an export shows none, so a stale picture is never taken for the requested one.
      if (mode !== 'preview') {
        img.style.display = 'none';
        vectorBox.style.display = 'none';
      }
      node.dataset.rendered = 'failed';
      node.title = message;
      failures.set(node, { label, message, timedOut, spread: node.closest<HTMLElement>('[data-spread]')?.dataset.spread,
        element: node.closest<HTMLElement>('[data-element]')?.dataset.element, ...onPage(pageOf(node)) });
      arrangeFailures(node.parentElement);
    };
    // Shows a picture in the box; false when the drawing was replaced meanwhile. `check` is false for a stale picture
    // shown only until the new one is drawn.
    const show = async (blob: Blob, check: boolean) => {
      if (blob.type === svgType) {
        // Vectors have no resolution to check: they print sharp at any size.
        const svg = vectorPicture(await blob.text(), node.ownerDocument);
        if (controller.signal.aborted) return false;
        vectorBox.replaceChildren(svg);
        vectorBox.style.display = 'block';
        img.style.display = 'none';
        node.dataset.vector = '';
        delete node.dataset.ppi;
        return true;
      }
      const next = URL.createObjectURL(blob);
      // Loaded in the image on the page: Chromium keeps showing the picture it had until the new one has loaded. Its
      // load event, not decode(): decode() may never settle in a frame that is still hidden, such as a presentation
      // frame being prepared in a visible window.
      const decoded = img;
      const loaded = new Promise<void>((resolve, reject) => {
        decoded.addEventListener('load', () => resolve(), { once: true });
        decoded.addEventListener('error', () => reject(new Error('the picture could not be loaded.')), { once: true });
      });
      decoded.src = next;
      const old = shown.current;
      shown.current = next;
      try { await loaded; } finally { if (old) URL.revokeObjectURL(old); }
      if (controller.signal.aborted) return false;
      // The picture covers the box, cropped to its proportions, so its resolution is the lower of the two axes. It
      // must have the pixels asked for on both; a small or stretched picture would print blurred.
      const ratio = Math.min(decoded.naturalWidth / width, decoded.naturalHeight / height);
      if (check && ratio < pixelRatio * 0.98) {
        const needed = Math.floor(width * pixelRatio) + ' × ' + Math.floor(height * pixelRatio);
        throw new Error('the picture is ' + decoded.naturalWidth + ' × ' + decoded.naturalHeight + ' px, but the box needs at least ' + needed +
          ' px' + (mode === 'export' ? ' (' + Math.round(pixelRatio * 96) + ' ppi)' : '') + '.');
      }
      img.style.display = 'block';
      vectorBox.style.display = 'none';
      vectorBox.replaceChildren();
      delete node.dataset.vector;
      node.dataset.ppi = String(Math.round(ratio * 96));
      return true;
    };
    // Only pictures that draw now hold a frame back; one waiting for its slide in a presentation must not.
    const restored = previewCache && mode === 'preview' && isActive(node) ? restorePicture() : () => {};
    const task = (async () => {
      await whenActive(node, controller.signal);
      if (controller.signal.aborted) return;
      // Re-read after activation so a picture whose box resized during a two-pass facing render draws at its final size.
      [width, height] = boxSize(node);
      drawnSize.current = width + 'x' + height;
      if (!width || !height) throw new Error('the element has no size on the page.');
      const spread = node.closest<HTMLElement>('[data-spread]');
      // Counted, and keyed, within the layout the picture is in: a split sheet's page, so the Inspector's preview of
      // that page layout finds the picture the book view drew.
      const layout = node.closest<HTMLElement>('[data-layout]') ?? spread;
      const pictureIndex = layout ? [...layout.querySelectorAll('.if-rendered-image')].indexOf(node) : 0;
      const cacheUrl = mode === 'preview' && previewCache ? await previewPictureUrl(previewCache,
        [scope, layout?.dataset.layout ?? spread?.dataset.spread, pictureIndex, draw.toString(), inputs ?? null, width, height, pixelRatio]) : undefined;
      // The last picture this place showed, whatever its inputs: a replacement frame shows it while it draws the new one.
      const placeUrl = mode === 'preview' && previewCache ? await previewPictureUrl(previewCache.replace(/\/picture\/$/, '/place/'),
        ['place', spread?.dataset.spread, spread?.dataset.layout, pictureIndex, width, height, pixelRatio]) : undefined;
      // A vector picture does not depend on the pixel ratio, so the book view and its thumbnails share one: whichever
      // draws it first saves it under this key too.
      const vectorUrl = mode === 'preview' && previewCache ? await previewPictureUrl(previewCache,
        ['vector', scope, layout?.dataset.layout ?? spread?.dataset.spread, pictureIndex, draw.toString(), inputs ?? null, width, height]) : undefined;
      // The picture last drawn in this layout and place, for any spread: what the layout looks like with a real map.
      const latestUrl = mode === 'preview' && previewCache ? await previewPictureUrl(previewCache,
        ['latest', scope, layout?.dataset.layout ?? spread?.dataset.spread, pictureIndex]) : undefined;
      // A layout preview also takes the picture the book view drew at its own resolution: sharper than it needs, and free.
      const elsewhereUrls = !settings.standIns || !previewCache || mode !== 'preview' || output === 'vector' ? []
        : await Promise.all([2, 1].filter((ratio) => ratio !== pixelRatio).map((ratio) => previewPictureUrl(previewCache,
          [scope, layout?.dataset.layout ?? spread?.dataset.spread, pictureIndex, draw.toString(), inputs ?? null, width, height, ratio])));
      // The copies in the size of a layout preview: of this very picture, and of the latest in this layout and place.
      const [copyUrl, latestCopyUrl] = mode === 'preview' && previewCache && (settings.standIns || settings.layoutCopies) ? await Promise.all([
        ['copy', scope, layout?.dataset.layout ?? spread?.dataset.spread, pictureIndex, draw.toString(), inputs ?? null, width, height],
        ['latest copy', scope, layout?.dataset.layout ?? spread?.dataset.spread, pictureIndex]].map((name) => previewPictureUrl(previewCache, name))) : [];
      const takesLatest = settings.standIns && layoutPreview !== 'draw' && !node.closest('[data-current-layout]');
      // The layout previews wait for all their pictures, most of which are not there: a round trip for every name takes
      // longer than drawing the layouts does.
      const copies = settings.standIns ? askPreviewPictures([copyUrl, takesLatest ? latestCopyUrl : undefined], controller.signal) : undefined;
      const copy = copyUrl ? await copies?.read(copyUrl) : undefined;
      const latestCopy = !copy && takesLatest && latestCopyUrl ? await copies?.read(latestCopyUrl) : undefined;
      copies?.end();
      if (controller.signal.aborted) return;
      if ((copy ?? latestCopy) && await show((copy ?? latestCopy)!, false).catch(() => false)) {
        node.dataset.rendered = 'ready';
        return;
      }
      const asked = settings.standIns ? askPreviewPictures([cacheUrl, vectorUrl, ...elsewhereUrls, takesLatest ? latestUrl : undefined, placeUrl], controller.signal) : undefined;
      const read = (url: string) => asked ? asked.read(url) : readPreviewPicture(url, controller.signal);
      const shared = async () => {
        const found = vectorUrl ? await read(vectorUrl) : undefined;
        return found?.type === svgType ? found : undefined;
      };
      const drawnElsewhere = async () => {
        for (const url of elsewhereUrls) {
          const found = await read(url);
          if (found) return found;
        }
        return undefined;
      };
      const cached = (cacheUrl ? await read(cacheUrl) : undefined) ?? await shared() ?? await drawnElsewhere();
      if (cached) asked?.end();
      if (controller.signal.aborted) return;
      // A layout preview shows what a layout would look like; drawing a map for each one cost about a second per
      // selected spread. Another layout than the spread's own shows the picture last drawn in that layout, from another
      // spread, or the template's stand-in; only a layout the book has not drawn yet is drawn, once.
      if (!cached && takesLatest) {
        const latest = latestUrl ? await read(latestUrl) : undefined;
        if (controller.signal.aborted) return;
        if (latest && await show(latest, false).catch(() => false)) {
          node.dataset.rendered = 'ready';
          asked?.end();
          return;
        }
        if (standIn !== undefined) {
          asked?.end();
          setStanding(true);
          img.style.display = 'none';
          vectorBox.style.display = 'none';
          node.dataset.rendered = 'ready';
          node.dataset.standIn = '';
          return;
        }
      }
      if (!cached && placeUrl && img.style.display === 'none' && vectorBox.style.display === 'none') {
        const stale = await read(placeUrl);
        if (stale && !controller.signal.aborted) await show(stale, false).catch(() => false);
        if (controller.signal.aborted) return;
      }
      asked?.end();
      if (!cached && settings.restoredOnly) return;
      if (!cached) restored();
      const blob = cached ?? await slot(async () => {
        controller.signal.throwIfAborted();
        let stop = () => {};
        const timeout = new Promise<never>((_, reject) => {
          const expire = () => { controller.abort(); reject(Object.assign(new Error(label + ' did not finish rendering within ' +
            Math.round(timeoutMs / 1000) + ' s.'), { expired: true })); };
          // In the editor and the presentation, only time the window draws counts (frameTimer).
          stop = previewCache && mode === 'preview' && !settings.wallClock ? frameTimer(expire, timeoutMs) : (() => {
            const timer = setTimeout(expire, timeoutMs);
            return () => clearTimeout(timer);
          })();
        });
        const started = import.meta.env.IMAGEFLOW_PROFILE ? performance.now() : 0;
        // A draw that returns its canvas directly, not a promise of it, works too (and one that throws fails the picture).
        try { return await Promise.race([drawWithRetry(async () => toBlob(await draw({ width, height, pixelRatio, mode, signal: controller.signal })), controller.signal), timeout]); }
        finally {
          stop();
          // Profiling builds time every picture actually drawn, that is, every miss of the preview cache.
          if (import.meta.env.IMAGEFLOW_PROFILE) performance.measure('imageflow.picture.' + label + ' ' + (spread?.dataset.spread ?? '') + '#' + pictureIndex, { start: started, end: performance.now() });
        }
      });
      if (controller.signal.aborted) return;
      if (output === 'vector' && blob.type !== svgType) throw new Error('it is declared output="vector", but draw returned pixels (' + (blob.type || 'a canvas') + ').');
      if (!output && blob.type !== svgType && mode !== 'preview') {
        found.push({ label, code: 'rendered-image-raster', ...where(),
          message: label + ' is drawn as pixels, so it prints at a fixed resolution and its text is not the book’s.' });
      }
      const shownBlob = await fit(blob);
      if (controller.signal.aborted) return;
      if (!await show(shownBlob, true)) return;
      setStanding(false);
      delete node.dataset.standIn;
      if (found.length) notes.set(node, found);
      const saved = cacheUrl || placeUrl ? await screenCopy(blob) : blob;
      const small = settings.layoutCopies && copyUrl ? await layoutCopy(saved, width, height) : undefined;
      // A vector picture is found under the name for every resolution. Each name is sent the whole picture.
      const names = blob.type === svgType && vectorUrl ? [cached ? undefined : vectorUrl, placeUrl] : [cached ? undefined : cacheUrl, placeUrl];
      await Promise.all([
        ...[...names, cached || small ? undefined : latestUrl].filter((url) => url !== undefined).map((url) => savePreviewPicture(url, saved)),
        ...(small ? [copyUrl!, latestCopyUrl!].map((url) => savePreviewPicture(url, small)) : []),
      ]);
      if (controller.signal.aborted) return;
      node.dataset.rendered = 'ready';
      node.removeAttribute('title');
      arrangeFailures(node.parentElement);
    })().catch((error) => {
      // The picture's own time ran out, which also aborted the signal. Any other failure after an abort is of a drawing
      // that was replaced or removed, and is not reported.
      const expired = !!(error as { expired?: boolean })?.expired;
      if (controller.signal.aborted && !expired) return;
      fail(expired ? messageOf(error) : label + ' could not be rendered: ' + messageOf(error), expired || isTimeout(error));
    }).finally(restored);
    pending.add(task);
    pendingNodes.set(task, node);
    changed();
    void task.finally(() => { pending.delete(task); pendingNodes.delete(task); changed(); });
    return () => {
      controller.abort();
      restored();
      failures.delete(node);
      notes.delete(node);
      arrangeFailures(node.parentElement);
      changed();
    };
  }, [key]);
  return <div ref={wrapper} className={'if-rendered-image' + (className ? ' ' + className : '')} style={style} data-rendered="pending"
    data-rendered-label={label}>
    <img ref={image} alt={alt} style={{ display: 'none', width: '100%', height: '100%', objectFit: 'cover' }} />
    <div ref={vector} role={alt ? 'img' : undefined} aria-label={alt || undefined} style={{ display: 'none', width: '100%', height: '100%' }} />
    {standing && <div className="if-rendered-stand-in" style={{ width: '100%', height: '100%' }}>{standIn}</div>}
  </div>;
}
