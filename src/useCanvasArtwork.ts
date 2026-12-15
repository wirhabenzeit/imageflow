import { useEffect, useLayoutEffect, useRef, useState } from 'react';
import type { RefObject } from 'react';
import type { SheetMetadata } from './desktop';
import type { RevisionedSheetMetadata } from './canvas-geometry';
import { animateReorder } from './reorder-motion';

type Container = RefObject<HTMLDivElement | null>;
type CanvasPicture = { revision: string; src: string; bytes: number; maxWidth: number };
type Inputs = ReturnType<typeof import('./thumbnail-preview').thumbnailInputs>;

// Captures are kept as their encoded WebP files, a few hundred kilobytes a sheet, so every sheet of an ordinary book
// stays ready once seen and scrolling back never re-renders it. Chromium keeps decoded pixels only for the sheets it
// paints, so the budget is the files' size, not their decoded pixels (which held only about a dozen 2400 px sheets).
const canvasByteBudget = 256 * 1024 * 1024;

/**
 * Viewport-driven high-resolution WebP sheet captures for the main canvas.
 * Retains old sheet images across edits until replacements decode, reuses unchanged spreads across local edits,
 * preempts off-screen batches on fast jumps, and returns normalized per-sheet metadata alongside each bitmap.
 */
export function useCanvasArtwork(
  stage: Container,
  scrollRoot: RefObject<HTMLElement | null>,
  revision: string | undefined,
  scope: string,
  order: string,
  batchSize: number,
  maxWidth: number,
  inputs?: Inputs,
) {
  const [cache, setCache] = useState({
    scope,
    pictures: new Map<string, CanvasPicture>(),
    metadata: new Map<string, RevisionedSheetMetadata>(),
  });
  const previous = useRef<Inputs>(undefined);
  const ownedUrls = useRef(new Set<string>());
  const pictures = cache.scope === scope ? cache.pictures : undefined;
  const metadata = cache.scope === scope ? cache.metadata : undefined;

  useEffect(() => {
    const live = new Set([...cache.pictures.values()].map((entry) => entry.src));
    for (const url of [...ownedUrls.current]) {
      if (live.has(url)) continue;
      ownedUrls.current.delete(url);
      URL.revokeObjectURL(url);
    }
  }, [cache]);

  useEffect(() => () => {
    for (const url of ownedUrls.current) URL.revokeObjectURL(url);
    ownedUrls.current.clear();
  }, []);

  useEffect(() => {
    const root = stage.current;
    const viewport = scrollRoot.current;
    if (!revision || !root || !viewport || !window.imageflow || !inputs) return;
    const api = window.imageflow, project = revision;
    const near = new Map<string, HTMLElement>();
    const current = new Map(pictures);
    const meta = new Map(metadata);
    const failed = new Set<string>();
    let disposed = false;
    let token = 0;
    let inFlight: { ids: string[]; token: number } | undefined;
    let retryTimer: ReturnType<typeof setTimeout> | undefined;

    const prior = previous.current;
    if (prior && prior.shared === inputs.shared) {
      for (const [id, picture] of current) {
        if (picture.revision === prior.revision && inputs.local.has(id) && inputs.local.get(id) === prior.local.get(id)) {
          current.set(id, { ...picture, revision: project });
          const entry = meta.get(id);
          if (entry && entry.revision === prior.revision) meta.set(id, { ...entry, revision: project });
        }
      }
    }
    for (const id of [...current.keys()]) {
      if (!inputs.local.has(id)) current.delete(id);
    }
    for (const id of [...meta.keys()]) {
      if (!inputs.local.has(id) || !current.has(id)) meta.delete(id);
    }
    previous.current = inputs;
    if (prior !== inputs) setCache({ scope, pictures: new Map(current), metadata: new Map(meta) });

    function needsCapture(id: string) {
      if (failed.has(id)) return false;
      const entry = current.get(id);
      if (!entry || entry.revision !== project) return true;
      // Upgrade low-resolution grid captures if the user switched back to single-column Fit view.
      return entry.maxWidth < maxWidth;
    }

    function nextBatch() {
      const box = viewport?.getBoundingClientRect();
      const center = box ? box.top + box.height / 2 : 0;
      return [...near.entries()]
        .filter(([id]) => needsCapture(id))
        .sort(([, a], [, b]) => {
          const rectA = a.getBoundingClientRect(), rectB = b.getBoundingClientRect();
          return Math.abs(rectA.top + rectA.height / 2 - center) - Math.abs(rectB.top + rectB.height / 2 - center);
        })
        .slice(0, batchSize)
        .map(([id]) => id);
    }

    async function capture(ids: string[], runToken: number): Promise<'ok' | 'stale' | 'failed'> {
      const batch = await api.canvasArtwork(project, ids, maxWidth).catch(() => null);
      if (disposed || runToken !== token) return 'stale';
      if (batch && 'stale' in batch) return 'stale';
      if (!batch || !ids.every((id) => batch.artwork.some((item) => item.id === id))) {
        if (ids.length > 1) {
          for (const id of ids) {
            if (disposed || runToken !== token) return 'stale';
            if (near.has(id)) {
              const single = await capture([id], runToken);
              if (single === 'stale') return 'stale';
            }
          }
          return 'ok';
        }
        failed.add(ids[0]);
        return 'failed';
      }
      const batchSheets = new Map(batch.sheets.map((sheet) => [sheet.spread, sheet]));
      await Promise.all(batch.artwork.map(async ({ id, bytes, mimeType }) => {
        const src = URL.createObjectURL(new Blob([bytes as Uint8Array<ArrayBuffer>], { type: mimeType }));
        const image = new Image();
        image.src = src;
        try { await image.decode(); } catch { URL.revokeObjectURL(src); failed.add(id); return; }
        if (disposed) { URL.revokeObjectURL(src); return; }
        ownedUrls.current.add(src);
        current.delete(id);
        current.set(id, { revision: project, src, bytes: (bytes as Uint8Array).byteLength, maxWidth });
        const sheet = batchSheets.get(id);
        if (sheet) meta.set(id, { revision: project, meta: sheet });
        else meta.delete(id);
      }));
      if (disposed) return 'stale';
      let stored = [...current.values()].reduce((sum, entry) => sum + entry.bytes, 0);
      for (const [id, picture] of current) {
        if (stored <= canvasByteBudget) break;
        if (near.has(id)) continue;
        current.delete(id);
        meta.delete(id);
        stored -= picture.bytes;
      }
      setCache({ scope, pictures: new Map(current), metadata: new Map(meta) });
      return 'ok';
    }

    async function pump(runToken: number) {
      try {
        while (!disposed && runToken === token) {
          const ids = nextBatch();
          if (!ids.length) break;
          inFlight = { ids, token: runToken };
          const outcome = await capture(ids, runToken);
          if (inFlight?.token === runToken) inFlight = undefined;
          if (outcome === 'stale') {
            if (!disposed && runToken === token && nextBatch().length) {
              clearTimeout(retryTimer);
              retryTimer = setTimeout(() => { if (!disposed && runToken === token) start(false); }, 60);
            }
            break;
          }
        }
      } finally {
        if (inFlight?.token === runToken) inFlight = undefined;
      }
    }

    function start(preempt: boolean) {
      if (disposed) return;
      if (inFlight && (!preempt || inFlight.ids.some((id) => near.has(id)))) return;
      if (!nextBatch().length) return;
      clearTimeout(retryTimer);
      void pump(++token);
    }

    const observer = new IntersectionObserver((entries) => {
      for (const entry of entries) {
        const node = entry.target as HTMLElement;
        const id = node.dataset.canvasSpread!;
        if (entry.isIntersecting) {
          near.set(id, node);
          const picture = current.get(id);
          if (picture) { current.delete(id); current.set(id, picture); }
        } else { near.delete(id); failed.delete(id); }
      }
      start(true);
    }, { root: viewport, rootMargin: '600px 0px' });

    root.querySelectorAll<HTMLElement>('.canvas-sheet[data-canvas-spread]').forEach((node) => observer.observe(node));
    return () => { disposed = true; clearTimeout(retryTimer); observer.disconnect(); };
  }, [revision, scope, order, batchSize, maxWidth, stage, scrollRoot, inputs]);

  return { pictures, metadata };
}

/**
 * Host-DOM 2D FLIP reorder animation for main-canvas sheets (works in both single-column and multi-column grid).
 * Positions come from CSS Grid and stay untouched during resize and zoom.
 */
export function useSheetMotion(stage: Container, order: string) {
  const previous = useRef(new Map<string, { left: number; top: number; width: number }>());
  useLayoutEffect(() => {
    const root = stage.current;
    if (!order || !root) { previous.current.clear(); return; }
    const nodes = [...root.querySelectorAll<HTMLElement>('.canvas-sheet[data-canvas-spread]')];
    const animations: Animation[] = [];
    const remember = () => {
      previous.current = new Map(nodes.map((node) => [node.dataset.canvasSpread!, {
        left: node.offsetLeft, top: node.offsetTop, width: node.offsetWidth,
      }]));
    };
    if (!matchMedia('(prefers-reduced-motion: reduce)').matches) for (const node of nodes) {
      const spread = node.dataset.canvasSpread!;
      const old = previous.current.get(spread);
      if (old && old.width === node.offsetWidth && (old.left !== node.offsetLeft || old.top !== node.offsetTop)) {
        animations.push(animateReorder(node, { spread, x: old.left - node.offsetLeft, y: old.top - node.offsetTop }));
      }
    }
    remember();
    const observer = new ResizeObserver(remember);
    observer.observe(root);
    const cancel = () => animations.forEach((animation) => animation.cancel());
    root.addEventListener('pointerdown', cancel, true);
    return () => { observer.disconnect(); root.removeEventListener('pointerdown', cancel, true); cancel(); };
  }, [stage, order]);
}
