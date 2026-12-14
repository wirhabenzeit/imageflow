import { useEffect, useLayoutEffect, useRef, useState } from 'react';
import type { RefObject } from 'react';
import { animateReorder } from './reorder-motion';

type List = RefObject<HTMLDivElement | null>;
type Picture = { revision: string; src: string; pixels: number };
type Inputs = ReturnType<typeof import('./thumbnail-preview').thumbnailInputs>;
const retained = 36;
const pixelBudget = 8 * 1024 * 1024;

// Reserve space in CSS. Only the browser decides which tiles are near enough to load.
// An old picture stays mounted until its replacement decodes, including through edits.
export function useThumbnailArtwork(list: List, revision: string | undefined, scope: string, order: string,
  batchSize: number, inputs?: Inputs) {
  const [cache, setCache] = useState({ scope, pictures: new Map<string, Picture>() });
  const previous = useRef<Inputs>(undefined);
  const pictures = cache.scope === scope ? cache.pictures : undefined;
  useEffect(() => {
    const root = list.current;
    if (!revision || !root || !window.imageflow || !inputs) return;
    const api = window.imageflow, project = revision;
    const near = new Set<string>();
    const current = new Map(pictures);
    const failed = new Set<string>();
    let disposed = false, running = false;
    const prior = previous.current;
    // Only carry over pictures that were current before the change. A stale picture from a cancelled
    // batch must not become valid merely because the next edit left this particular spread alone.
    if (prior && prior.shared === inputs.shared) for (const [id, picture] of current) {
      if (picture.revision === prior.revision && inputs.local.has(id) && inputs.local.get(id) === prior.local.get(id))
        current.set(id, { ...picture, revision: project });
    }
    previous.current = inputs;
    if (prior !== inputs) setCache({ scope, pictures: new Map(current) });

    async function capture(ids: string[]) {
      const batch = await api.thumbnailArtwork(project, ids).catch(() => null);
      if (disposed) return;
      if (!batch || !ids.every(id => batch.some(item => item.id === id))) {
        // A very tall sheet or a failing layout should not blank its neighbours.
        if (ids.length > 1) {
          for (const id of ids) if (!disposed && near.has(id)) await capture([id]);
        } else failed.add(ids[0]);
        return;
      }
      await Promise.all(batch.map(async ({ id, src }) => {
        const image = new Image();
        image.src = src;
        try { await image.decode(); } catch { failed.add(id); return; }
        if (disposed) return;
        current.delete(id);
        current.set(id, { revision: project, src, pixels: image.naturalWidth * image.naturalHeight });
      }));
      if (disposed) return;
      let pixels = [...current.values()].reduce((sum, entry) => sum + entry.pixels, 0);
      for (const [id, picture] of current) {
        if (current.size <= retained && pixels <= pixelBudget) break;
        if (near.has(id)) continue;
        current.delete(id);
        pixels -= picture.pixels;
      }
      setCache({ scope, pictures: new Map(current) });
    }
    async function load() {
      if (running || disposed) return;
      running = true;
      try {
        while (!disposed) {
          const ids = [...near].filter(id => !failed.has(id) && current.get(id)?.revision !== project).slice(0, batchSize);
          if (!ids.length) break;
          await capture(ids);
        }
      } finally { running = false; }
    }
    const observer = new IntersectionObserver(entries => {
      for (const entry of entries) {
        const id = (entry.target as HTMLElement).dataset.spread!;
        if (entry.isIntersecting) {
          near.add(id);
          const picture = current.get(id);
          if (picture) { current.delete(id); current.set(id, picture); }
        } else { near.delete(id); failed.delete(id); }
      }
      void load();
    }, { root: root.parentElement, rootMargin: '300px 0px' });
    root.querySelectorAll('button[data-spread]').forEach(button => observer.observe(button));
    return () => { disposed = true; observer.disconnect(); };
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
