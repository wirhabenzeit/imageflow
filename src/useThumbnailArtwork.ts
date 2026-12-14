import { useEffect, useLayoutEffect, useRef, useState } from 'react';
import type { RefObject } from 'react';
import { animateReorder } from './reorder-motion';

type List = RefObject<HTMLDivElement | null>;
type Picture = { revision: string; src: string; pixels: number };
type Inputs = ReturnType<typeof import('./thumbnail-preview').thumbnailInputs>;
const retained = 36;
const pixelBudget = 12 * 1024 * 1024;

// Reserve space in CSS. Only the browser decides which tiles are near enough to load.
// An old picture stays mounted until its replacement decodes, including through edits.
export function useThumbnailArtwork(list: List, revision: string | undefined, scope: string, order: string,
  batchSize: number, inputs?: Inputs) {
  const [cache, setCache] = useState({ scope, pictures: new Map<string, Picture>() });
  const previous = useRef<Inputs>(undefined);
  const ownedUrls = useRef(new Set<string>());
  const pictures = cache.scope === scope ? cache.pictures : undefined;
  useEffect(() => {
    const live = new Set([...cache.pictures.values()].map(entry => entry.src));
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
    const root = list.current;
    if (!revision || !root || !window.imageflow || !inputs) return;
    const api = window.imageflow, project = revision;
    const near = new Map<string, HTMLElement>();
    const current = new Map(pictures);
    const failed = new Set<string>();
    let disposed = false;
    let token = 0;
    let inFlight: { ids: string[]; token: number } | undefined;
    let retryTimer: ReturnType<typeof setTimeout> | undefined;
    const prior = previous.current;
    // Only carry over pictures that were current before the change. A stale picture from a cancelled
    // batch must not become valid merely because the next edit left this particular spread alone.
    if (prior && prior.shared === inputs.shared) for (const [id, picture] of current) {
      if (picture.revision === prior.revision && inputs.local.has(id) && inputs.local.get(id) === prior.local.get(id))
        current.set(id, { ...picture, revision: project });
    }
    previous.current = inputs;
    if (prior !== inputs) setCache({ scope, pictures: new Map(current) });

    function nextBatch() {
      const container = root?.parentElement;
      const center = container ? container.getBoundingClientRect().top + container.clientHeight / 2 : 0;
      return [...near.entries()]
        .filter(([id]) => !failed.has(id) && current.get(id)?.revision !== project)
        .sort(([, a], [, b]) => {
          const rectA = a.getBoundingClientRect(), rectB = b.getBoundingClientRect();
          return Math.abs(rectA.top + rectA.height / 2 - center) - Math.abs(rectB.top + rectB.height / 2 - center);
        })
        .slice(0, batchSize)
        .map(([id]) => id);
    }

    async function capture(ids: string[], runToken: number): Promise<'ok' | 'stale' | 'failed'> {
      const batch = await api.thumbnailArtwork(project, ids).catch(() => null);
      if (disposed || runToken !== token) return 'stale';
      if (batch && !Array.isArray(batch)) return 'stale';
      if (!batch || !ids.every(id => batch.some(item => item.id === id))) {
        // A very tall sheet or a failing layout should not blank its neighbours.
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
      await Promise.all(batch.map(async ({ id, bytes, mimeType }) => {
        const src = URL.createObjectURL(new Blob([bytes as Uint8Array<ArrayBuffer>], { type: mimeType }));
        const image = new Image();
        image.src = src;
        try { await image.decode(); } catch { URL.revokeObjectURL(src); failed.add(id); return; }
        if (disposed) { URL.revokeObjectURL(src); return; }
        ownedUrls.current.add(src);
        current.delete(id);
        current.set(id, { revision: project, src, pixels: image.naturalWidth * image.naturalHeight });
      }));
      if (disposed) return 'stale';
      let pixels = [...current.values()].reduce((sum, entry) => sum + entry.pixels, 0);
      for (const [id, picture] of current) {
        if (current.size <= retained && pixels <= pixelBudget) break;
        if (near.has(id)) continue;
        current.delete(id);
        pixels -= picture.pixels;
      }
      setCache({ scope, pictures: new Map(current) });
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
      if (inFlight) {
        // Let an in-flight batch finish if any of its sheets are still near the viewport; preempt only when scrolled away.
        if (!preempt || inFlight.ids.some(id => near.has(id))) return;
      }
      if (!nextBatch().length) return;
      clearTimeout(retryTimer);
      void pump(++token);
    }
    const observer = new IntersectionObserver(entries => {
      for (const entry of entries) {
        const node = entry.target as HTMLElement;
        const id = node.dataset.spread!;
        if (entry.isIntersecting) {
          near.set(id, node);
          const picture = current.get(id);
          if (picture) { current.delete(id); current.set(id, picture); }
        } else { near.delete(id); failed.delete(id); }
      }
      start(true);
    }, { root: root.parentElement, rootMargin: '300px 0px' });
    root.querySelectorAll('button[data-spread]').forEach(button => observer.observe(button));
    return () => { disposed = true; clearTimeout(retryTimer); observer.disconnect(); };
  }, [revision, scope, order, batchSize, list, inputs]);
  return pictures;
}

// Only animate order changes. The layout positions come from CSS and remain untouched during resize.
export function useTileMotion(list: List, order: string) {
  const previous = useRef(new Map<string, { top: number; width: number }>());
  useLayoutEffect(() => {
    const root = list.current;
    if (!order || !root) { previous.current.clear(); return; }
    const nodes = [...root.querySelectorAll<HTMLElement>('.spread-thumb')];
    const animations: Animation[] = [];
    const remember = () => {
      previous.current = new Map(nodes.map(node => [node.dataset.spread!, { top: node.offsetTop, width: node.offsetWidth }]));
    };
    if (!matchMedia('(prefers-reduced-motion: reduce)').matches) for (const node of nodes) {
      const spread = node.dataset.spread!;
      const old = previous.current.get(spread);
      if (old && old.width === node.offsetWidth && old.top !== node.offsetTop)
        animations.push(animateReorder(node, { spread, x: 0, y: old.top - node.offsetTop }));
    }
    remember();
    const observer = new ResizeObserver(remember);
    observer.observe(root);
    const cancel = () => animations.forEach(animation => animation.cancel());
    root.addEventListener('pointerdown', cancel, true);
    return () => { observer.disconnect(); root.removeEventListener('pointerdown', cancel, true); cancel(); };
  }, [list, order]);
}
