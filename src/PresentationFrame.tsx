import { useEffect, useEffectEvent, useLayoutEffect, useMemo, useRef, useState } from 'react';
import { frameSandbox, isRenderOrigin, renderOrigin, renderTarget } from './origins';
import type { RenderStatus } from './render-status';
import type { PresentationGeometry, PresentationView } from './presentation-model';

// `presented`: the view last sent to the frame (JSON).
type FrameState = { element?: HTMLIFrameElement; geometry?: PresentationGeometry; status?: RenderStatus; published?: boolean; presented?: string };

/** The artwork of a presentation: its spreads, or its cover. A new revision of the book is drawn in a frame behind the one on show, which stays until it is ready. */
export function PresentationFrame({ project, view, query = '', title, presentation, zoom, onGeometry, onStatus }: {
  project: string; view: 'present' | 'cover'; query?: string; title: string;
  /** What the spreads' frame is to show. */
  presentation?: PresentationView;
  /** The pinch zoom, which the spreads' frame applies to its own artwork. */
  zoom?: { x: number; y: number; scale: number };
  onGeometry?: (geometry: PresentationGeometry) => void;
  onStatus: (status: RenderStatus) => void;
}) {
  // A frame for a later revision replaces one on show, so it waits to be told the spread on screen
  // (renderPresentation); the first one starts there. Decided once per revision, so the URL never changes under a frame.
  const shownRef = useRef<string>(undefined);
  const replacing = useMemo(() => view === 'present' && !!shownRef.current, [project, view]);
  const target = renderOrigin() + '/render/' + project + '?view=' + view + (query && '&' + query) + (replacing ? '&replacement' : '');
  const [shown, setShown] = useState<string>();
  shownRef.current = shown;
  // The frame shown before `shown`, kept beneath it for a moment: the new one showed nothing while Chromium painted it (F-042).
  const [retiring, setRetiring] = useState<string>();
  const [frames, setFrames] = useState<Record<string, FrameState>>({});
  const latest = useRef(new Map<string, FrameState>());
  const refs = useRef(new Map<string, HTMLIFrameElement>());
  const ids = [...new Set([retiring, shown, target].filter((id): id is string => id !== undefined))];
  const tell = (id: string, message: object) => refs.current.get(id)?.contentWindow?.postMessage(message, renderTarget());

  function storeFrame(id: string, frame: FrameState) {
    latest.current = new Map(ids.map((key) => [key, key === id ? frame : latest.current.get(key) ?? {}]));
    setFrames(Object.fromEntries(latest.current));
  }
  function publish(id: string, frame: FrameState) {
    frame.published = true;
    if (frame.status?.state === 'ready') {
      if (shown && shown !== id) setRetiring(shown);
      setShown(id);
      if (frame.geometry) onGeometry?.(frame.geometry);
    }
    if (frame.status) onStatus(frame.status);
  }
  const receive = useEffectEvent((event: MessageEvent<PresentationGeometry | RenderStatus | undefined>) => {
    if (!isRenderOrigin(event.origin) || !event.data) return;
    const id = ids.find((key) => refs.current.get(key)?.contentWindow === event.source);
    if (!id) return;
    const data = event.data, element = refs.current.get(id)!, previous = latest.current.get(id);
    // Revisiting a URL creates a new iframe. Readiness belongs to that instance, not its previous mount.
    const frame: FrameState = previous?.element === element ? { ...previous } : { element };
    if ('type' in data && data.type === 'geometry') {
      frame.geometry = data;
      // A new frame starts at the spread the presentation started on. It is sent the one on screen now, before it is
      // shown: its readiness waits for that crop's photos, which otherwise blinked out over the previous frame.
      if (presentation && id !== shown && frame.presented !== JSON.stringify(presentation)) {
        frame.presented = JSON.stringify(presentation);
        tell(id, { type: 'present', ...presentation });
      }
      if (presentation) tell(id, { type: 'present-zoom', zoom: zoom ?? null });
      if (id === shown) onGeometry?.(data);
    } else if ('state' in data && id === target && !frame.status) frame.status = data;
    else return;
    if (id === target && !frame.published && frame.status && (frame.status.state === 'error' || view === 'cover' || frame.geometry)) publish(id, frame);
    storeFrame(id, frame);
  });
  useEffect(() => {
    const listener = (event: MessageEvent) => receive(event);
    window.addEventListener('message', listener);
    return () => window.removeEventListener('message', listener);
  }, []);
  // Going back to the frame kept beneath (A → B → A within its moment): it has loaded and reports nothing new, so it is
  // shown again at once, or it would stay hidden behind B for good. B is not kept beneath it: moving an iframe in the page makes Chromium load it again.
  useEffect(() => {
    if (target !== retiring || target === shown) return;
    const kept = latest.current.get(target);
    if (kept?.status?.state === 'ready' && (view === 'cover' || kept.geometry)) {
      const frame = { ...kept };
      publish(target, frame);
      storeFrame(target, frame);
    }
    setRetiring(undefined);
  }, [target]);
  // The frame itself cannot tell when the window shows its pixels, so the previous one stays for a fixed time.
  useEffect(() => {
    if (!retiring) return;
    const timer = setTimeout(() => setRetiring((current) => current === retiring ? undefined : current), 600);
    return () => clearTimeout(timer);
  }, [retiring]);
  useLayoutEffect(() => {
    if (!presentation) return;
    if (shown) tell(shown, { type: 'present', ...presentation });
    // A candidate already drawing follows too, so it is ready on the spread shown when it is swapped in.
    const candidate = target !== shown ? latest.current.get(target) : undefined;
    if (candidate?.geometry && candidate.presented !== JSON.stringify(presentation)) {
      candidate.presented = JSON.stringify(presentation);
      tell(target, { type: 'present', ...presentation });
    }
  }, [presentation, shown]);
  const zoomKey = zoom ? zoom.x + ',' + zoom.y + ',' + zoom.scale : '';
  useLayoutEffect(() => {
    if (presentation) for (const id of refs.current.keys()) tell(id, { type: 'present-zoom', zoom: zoom ?? null });
  }, [zoomKey]);

  return ids.map((id) => {
    const frame = frames[id];
    const previous = id === retiring && id !== shown && id !== target;
    return <iframe key={id} title={title} tabIndex={-1} sandbox={frameSandbox}
      className={'book-frame book-frame-' + view + (id === shown ? '' : ' book-frame-pending') + (previous ? ' book-frame-retiring' : '')}
      data-current={id === target || undefined} data-revision={new URL(id).pathname.split('/').at(-1)}
      data-ready={frame?.status?.state === 'ready' && frame.published && !previous ? '' : undefined}
      aria-hidden={id !== shown || undefined} style={{ height: frame?.geometry?.height }}
      ref={(element) => {
        if (!element) return;
        refs.current.set(id, element);
        if (latest.current.get(id)?.element !== element) {
          // Clear the cached ready flag before a recreated frame is measured or shown.
          const fresh = { element };
          latest.current.set(id, fresh);
          setFrames((current) => ({ ...current, [id]: fresh }));
        }
        return () => { refs.current.delete(id); };
      }}
      src={id} />;
  });
}
