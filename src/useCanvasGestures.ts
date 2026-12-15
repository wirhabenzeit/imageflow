import { useEffect, useEffectEvent, useLayoutEffect, useRef, useState } from 'react';
import type { RefObject } from 'react';

/** How long a pinch must pause before its zoom is laid out. */
const pinchSettle = 140;

/**
 * Canvas gestures use native listeners so pinch can cancel the browser's own page zoom.
 * A pinch previews as a compositor-only transform of the stage around its first pointer position and lays out the new
 * zoom once it pauses. Zoom resizes the CSS Grid sheets and the live sheet iframe, which must not happen at every
 * frame of a gesture: the iframe would fit itself a frame behind the host and repaint everything at the new size.
 */
export function useCanvasGestures({ canvas, stage, instance, active, zoom, zoomAt, fit, scrolling }: {
  canvas: RefObject<HTMLElement | null>; stage: RefObject<HTMLElement | null>; instance: number; active: boolean; zoom: number;
  zoomAt: (factor: number, point: { x: number; y: number; start: boolean }) => void;
  fit: () => void; scrolling: () => void;
}) {
  const [panReady, setPanReady] = useState(false);
  const [panning, setPanning] = useState(false);
  const available = useEffectEvent(() => ({ active, zoom }));
  const pinch = useEffectEvent(zoomAt);
  const returnToFit = useEffectEvent(fit);
  const onScrollIntent = useEffectEvent(scrolling);
  // The stage that shows a pinch preview, cleared in the same layout pass that applies the pinched zoom.
  const previewed = useRef<HTMLElement>(undefined);
  const clearPreview = () => {
    const node = previewed.current;
    previewed.current = undefined;
    if (node) { node.style.transform = ''; node.style.transformOrigin = ''; node.style.willChange = ''; }
  };
  useLayoutEffect(clearPreview, [zoom]);
  // Lays out a pinch that has not paused yet, before another zoom change (Fit, the zoom buttons, the menu) applies.
  const settle = useRef<() => void>(undefined);
  useEffect(() => {
    const view = canvas.current;
    if (!view) return;
    let held = false;
    let drag: { id: number; x: number; y: number; left: number; top: number } | undefined;
    let suppressClickUntil = 0;
    let pinchFrame = 0;
    let settleTimer = 0;
    // The pinch in progress: its first pointer position, where in the stage that was, and its accumulated wheel delta.
    let gesture: { x: number; y: number; layout?: PinchLayout; delta: number } | undefined;
    const factorOf = (delta: number) => {
      const current = available().zoom;
      return Math.max(.3, Math.min(3, current * Math.exp(-delta * .01))) / current;
    };
    const commitPinch = () => {
      cancelAnimationFrame(pinchFrame); pinchFrame = 0;
      clearTimeout(settleTimer); settleTimer = 0;
      const done = gesture;
      gesture = undefined;
      if (!done) return;
      const factor = factorOf(done.delta);
      // The preview stays until the zoom it shows is laid out (see the layout effect above).
      if (available().active && Math.abs(factor - 1) > 1e-4) pinch(factor, { x: done.x, y: done.y, start: true });
      else clearPreview();
    };
    settle.current = commitPinch;
    const control = (target: EventTarget | null) => target instanceof Element &&
      !!target.closest('input, textarea, select, button, [contenteditable], dialog, .crop-editor, .inline-editor');
    const finish = () => {
      if (drag) {
        if (view.hasPointerCapture(drag.id)) view.releasePointerCapture(drag.id);
        drag = undefined;
        suppressClickUntil = performance.now() + 250;
      }
      setPanning(false);
    };
    const release = () => { held = false; setPanReady(false); finish(); };
    const down = (event: globalThis.KeyboardEvent) => {
      const { active, zoom } = available();
      if (!active || event.defaultPrevented || !(event.target instanceof Element) ||
          event.metaKey || event.ctrlKey || event.altKey) return;
      if (event.key === 'Escape' && zoom !== 1 && (view.contains(event.target) || event.target.closest('.canvas-zoom-controls')) &&
          !event.target.closest('input, textarea, select, [contenteditable], dialog')) {
        event.preventDefault(); release(); returnToFit(); return;
      }
      if (control(event.target) || !view.contains(event.target)) return;
      if (event.code === 'Space' && zoom > 1) { event.preventDefault(); held = true; setPanReady(true); }
    };
    const up = (event: globalThis.KeyboardEvent) => { if (event.code === 'Space') release(); };
    const wheel = (event: WheelEvent) => {
      if (event.defaultPrevented) return; // The photo cropper owns its own pinch gesture.
      if (!event.ctrlKey) { commitPinch(); onScrollIntent(); return; }
      event.preventDefault();
      if (!available().active || control(event.target)) return;
      const node = stage.current;
      if (!node) return;
      const delta = event.deltaY * (event.deltaMode === 1 ? 16 : event.deltaMode === 2 ? view.clientHeight : 1);
      if (!gesture) {
        // A preview still waiting for its layout already shows the zoom this pinch starts from.
        clearPreview();
        gesture = { x: event.clientX, y: event.clientY, layout: measurePinch(view, node, event.clientX, event.clientY), delta: 0 };
      }
      // Kept within the zoom limits, so a pinch reversed past 30% or 300% responds at once.
      const current = available().zoom;
      gesture.delta = Math.max(100 * Math.log(current / 3), Math.min(100 * Math.log(current / .3),
        gesture.delta + Math.max(-100, Math.min(100, delta))));
      clearTimeout(settleTimer);
      settleTimer = window.setTimeout(commitPinch, pinchSettle);
      if (!pinchFrame) pinchFrame = requestAnimationFrame(() => {
        pinchFrame = 0;
        if (!gesture) return;
        previewed.current = node;
        node.style.willChange = 'transform';
        node.style.transformOrigin = '0 0';
        node.style.transform = previewTransform(gesture.layout, factorOf(gesture.delta), gesture.x, gesture.y);
      });
    };
    const pointerDown = (event: PointerEvent) => {
      if (!held || !available().active || available().zoom <= 1 || event.button !== 0 || control(event.target)) return;
      event.preventDefault(); event.stopPropagation();
      commitPinch();
      onScrollIntent();
      drag = { id: event.pointerId, x: event.clientX, y: event.clientY, left: view.scrollLeft, top: view.scrollTop };
      view.setPointerCapture(event.pointerId);
      setPanning(true);
    };
    const pointerMove = (event: PointerEvent) => {
      if (!drag || drag.id !== event.pointerId) return;
      event.preventDefault(); event.stopPropagation();
      view.scrollTo({ left: drag.left + drag.x - event.clientX, top: drag.top + drag.y - event.clientY, behavior: 'instant' });
    };
    const pointerUp = (event: PointerEvent) => {
      if (!drag || drag.id !== event.pointerId) return;
      event.preventDefault(); event.stopPropagation(); finish();
    };
    const click = (event: MouseEvent) => {
      if (performance.now() >= suppressClickUntil) return;
      suppressClickUntil = 0;
      event.preventDefault(); event.stopPropagation();
    };
    view.addEventListener('wheel', wheel, { passive: false });
    view.addEventListener('pointerdown', pointerDown, true);
    view.addEventListener('pointermove', pointerMove, true);
    view.addEventListener('pointerup', pointerUp, true);
    view.addEventListener('pointercancel', pointerUp, true);
    view.addEventListener('lostpointercapture', finish);
    view.addEventListener('click', click, true);
    window.addEventListener('keydown', down);
    window.addEventListener('keyup', up);
    window.addEventListener('blur', release);
    return () => {
      cancelAnimationFrame(pinchFrame); clearTimeout(settleTimer); gesture = undefined; clearPreview();
      if (settle.current === commitPinch) settle.current = undefined;
      release();
      view.removeEventListener('wheel', wheel);
      view.removeEventListener('pointerdown', pointerDown, true);
      view.removeEventListener('pointermove', pointerMove, true);
      view.removeEventListener('pointerup', pointerUp, true);
      view.removeEventListener('pointercancel', pointerUp, true);
      view.removeEventListener('lostpointercapture', finish);
      view.removeEventListener('click', click, true);
      window.removeEventListener('keydown', down);
      window.removeEventListener('keyup', up);
      window.removeEventListener('blur', release);
    };
  }, [canvas, stage, instance]);
  return { panReady: active && zoom > 1 && panReady, panning: active && zoom > 1 && panning, settlePinch: () => settle.current?.(),
    // For a zoom change that ends where the canvas is already laid out, which the [zoom] layout effect never sees.
    clearPinchPreview: clearPreview };
}

/** The stage as a pinch starts: what lays out in proportion to the zoom, and what keeps its size in pixels. */
type PinchLayout = {
  view: { left: number; width: number }; stage: { left: number; top: number; width: number };
  padding: number; gap: number; columns: number;
  // The sheet the pointer is on, or the one nearest it, which the preview places where the laid out zoom will show it.
  sheet: { left: number; top: number; width: number; height: number; spanning: boolean };
};

function measurePinch(view: HTMLElement, stage: HTMLElement, x: number, y: number): PinchLayout | undefined {
  const frames = [...stage.querySelectorAll<HTMLElement>('.canvas-sheet-frame')].map((frame) => ({ frame, box: frame.getBoundingClientRect() }));
  const distance = ({ box }: { box: DOMRect }) => Math.max(0, box.top - y, y - box.bottom) * 1e4 + Math.max(0, box.left - x, x - box.right);
  const nearest = frames.sort((a, b) => distance(a) - distance(b))[0];
  if (!nearest) return undefined;
  const style = getComputedStyle(stage);
  const box = stage.getBoundingClientRect(), viewBox = view.getBoundingClientRect();
  const columns = Math.max(1, Number(style.getPropertyValue('--canvas-columns')) || 1);
  return {
    view: { left: viewBox.left + view.clientLeft, width: view.clientWidth },
    stage: { left: box.left, top: box.top, width: box.width },
    padding: parseFloat(style.paddingLeft) || 0, gap: parseFloat(style.columnGap) || 0, columns,
    sheet: { left: nearest.box.left, top: nearest.box.top, width: nearest.box.width, height: nearest.box.height,
      spanning: columns > 1 && !!nearest.frame.closest('.canvas-sheet-cover') },
  };
}

/**
 * Stage width follows the zoom, but its padding, gaps and labels keep their size, so the sheets do not grow in
 * proportion to the stage. The preview scales the stage by what the pointer's sheet will grow by and moves it to where
 * the laid out zoom puts that sheet: under the pointer, or centred while the book is narrower than the view.
 */
function previewTransform(layout: PinchLayout | undefined, factor: number, x: number, y: number) {
  if (!layout) return 'scale(' + factor + ')';
  const { view, stage, padding, gap, columns, sheet } = layout;
  const column = (width: number) => (width - 2 * padding - (columns - 1) * gap) / columns;
  const before = column(stage.width), width = stage.width * factor, after = column(width);
  if (!(before > 0) || !(after > 0)) return 'scale(' + factor + ')';
  const scale = after / before;
  const offset = sheet.left - stage.left;
  const index = sheet.spanning ? 0 : Math.max(0, Math.round((offset - padding) / (before + gap)));
  const nextOffset = sheet.spanning ? padding + (width - 2 * padding - sheet.width * scale) / 2 : padding + index * (after + gap);
  const pointerLeft = x - (x - sheet.left) * scale - nextOffset;
  const stageLeft = width <= view.width + .5 ? view.left + (view.width - width) / 2
    : Math.min(view.left, Math.max(view.left + view.width - width, pointerLeft));
  const sheetTop = y - (y - sheet.top) * scale;
  const tx = stageLeft + nextOffset - stage.left - scale * offset;
  const ty = sheetTop - stage.top - scale * (sheet.top - stage.top);
  return 'translate(' + tx + 'px, ' + ty + 'px) scale(' + scale + ')';
}
