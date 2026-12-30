import { useEffect, useEffectEvent, useLayoutEffect, useMemo, useRef, useState } from 'react';
import { flushSync } from 'react-dom';
import { bookLayout, isRenderOrigin, renderOrigin, renderTarget } from './desktop';
import { frameRange, refitBookGeometry, scaleBookGeometry } from './view-anchor';
import type { BookGeometry, BookView, RenderStatus, TemplateInfo } from './desktop';
import type { PresentationView } from './presentation-model';
import { reorderOffsets, reorderTiming } from './reorder-motion';
import type { ReorderOffset } from './reorder-motion';
import type { Issue } from './desktop';
import type { PageSide } from './project';
export type PictureStatus = { type: 'pictures'; pending: number; errors: Issue[] };

// `geometry` is the frame's own report. `box` is the width the frame is given to lay out at, from its first report on:
// the canvas keeps this width while its host resizes.
type FrameState = { element?: HTMLIFrameElement; geometry?: BookGeometry; box?: number; status?: RenderStatus; published?: boolean; pictures?: PictureStatus;
  reorder?: 'preparing' | 'ready' | 'skipped'; offsets?: ReorderOffset[]; preparedAt?: number; hiding?: boolean; start?: number;
  // The presentation view last sent to the frame (JSON).
  presented?: string };

// The occurrence an inline editor is drawn over, whose artwork the book view hides while it edits.
// `page` names the page of a spread shown as pages (ADR 0009); without it, the spread's own layout.
export type InlineEditing = ({ spread: string; element: string } | { spread: string; edits: string; occurrence: number }) & { page?: PageSide };

// The unsaved placement of a crop gesture on a photo box with a render callback.
export type EmptiedBox = { base: string; spread: string; box: string; page?: PageSide; saved?: boolean };
export type CropPreview = { spread: string; box: string; page?: PageSide; placement: { centerX: number; centerY: number; zoom: number } };

// Keep the displayed frame and its geometry until the latest candidate has finished rendering successfully.
export function BookFrame({ busy = false, provisional, emptied, project, view, query = '', title, onGeometry, onStatus, onTemplate, onPictures, viewport, hold, accept, inlineEditing, onInlineEditing, presentation, presentationZoom, cropPreview }: {
  // While the app waits for an update, the frames show a progress cursor too.
  busy?: boolean;
  // The order of the spreads as edited, with the ones added since: the shown frame rearranges what it has into that
  // order at once, while the edit saves and until a newer frame shows it, so a structural edit shows immediately. An
  // edit that fails to save returns the order to the saved one.
  provisional?: { order: string[]; added: Record<string, { like?: string; copy?: boolean }> };
  // A photo box emptied by an edit that is saving: the frame showing the revision it was made on hides that photo at
  // once. Without it the photo shows again, as after a save that failed; once `saved`, the next revision takes over.
  emptied?: EmptiedBox;
  project: string; view: Exclude<BookView, 'thumbs' | 'layouts'> | 'cover'; query?: string; title: string;
  presentation?: PresentationView;
  // The presentation's pinch zoom, which a presentation frame applies to its own artwork.
  presentationZoom?: { x: number; y: number; scale: number };
  hold?: boolean;
  // Told to every frame, including a candidate with its first geometry, so the template draws the gesture's crop.
  cropPreview?: CropPreview;
  // Every frame of the book view is told, including a candidate before it is shown, so the artwork never flashes.
  inlineEditing?: InlineEditing;
  // Called once the shown frame has drawn the artwork as `inlineEditing` last asked (by its key), such as shown again
  // after an inline editor closed, so the editor leaves only when the artwork is back.
  onInlineEditing?: (key: string) => void;
  accept?: (project: string) => boolean;
  // The part of the frame on screen, for frames that load photos lazily, and the grid columns of the book view (0 for
  // one column); sent when a frame asks for it.
  viewport?: () => { top: number; bottom: number; left: number; right: number; columns: number } | undefined;
  onGeometry?: (geometry: BookGeometry | undefined, animateReorder?: boolean, start?: number, revision?: string) => void;
  onStatus?: (status: RenderStatus, project: string) => void;
  // The template's declarations, from a book view frame once its template has loaded, before it has rendered the book.
  onTemplate?: (template: TemplateInfo, project: string) => void;
  // Pictures the shown frame draws after it was ready (ADR 0006): how many are still drawing, and those that failed.
  onPictures?: (pictures: PictureStatus, project: string) => void;
}) {
  const origin = renderTarget;
  // A presentation frame for a later revision replaces one on show, so it waits to be told the spread on screen
  // (renderPresentation); the first one starts there. Decided once per revision, so the URL never changes under a frame.
  const shownRef = useRef<string>(undefined);
  const replacing = useMemo(() => view === 'present' && !!shownRef.current, [project, view]);
  // Refitting a scaled frame loads a fresh iframe at the new width off-screen so the shown frame stays steady and
  // scaled until the new layout is painted, instead of resizing the live cross-origin iframe in place and blinking.
  const [refit, setRefit] = useState<{ id: number; forProject: string }>();
  const refitCounter = useRef(0);
  const activeRefit = refit?.forProject === project ? refit.id : 0;
  const target = hold ? undefined : renderOrigin + '/render/' + project + '?view=' + view + (query && '&' + query) + (replacing ? '&replacement' : '') + (activeRefit ? '&refit=' + activeRefit : '');
  const [shown, setShown] = useState<string>();
  shownRef.current = shown;
  // The frame shown before `shown`, kept beneath it for a moment. Without it, a tall book's replacement frame showed
  // nothing at all for a moment while Chromium painted it (F-042).
  const [retiring, setRetiring] = useState<string>();
  const [frames, setFrames] = useState<Record<string, FrameState>>({});
  const latest = useRef(new Map<string, FrameState>());
  const refs = useRef(new Map<string, HTMLIFrameElement>());
  const projectOf = (id: string) => new URL(id).pathname.split('/').at(-1)!;
  const ids = [...new Set([retiring, shown, target].filter((id): id is string => id !== undefined))];

  function storeFrame(id: string, frame: FrameState) {
    latest.current = new Map(ids.map((key) => [key, key === id ? frame : latest.current.get(key) ?? {}]));
    setFrames(Object.fromEntries(latest.current));
  }
  // Keep canvas artwork and editing controls on the same scale until a new frame has painted at rest.
  const layout = view === 'book' ? bookLayout.book : undefined;
  const scaled = { rest: [.75, 1.33], limit: [.6, 2] };
  const within = (scale: number, [least, most]: number[]) => scale >= least && scale <= most;
  const [hostWidth, setHostWidth] = useState<number>();
  const hostWidthNow = useRef<number>(undefined);
  // The frame's geometry at the width of its box, which a report from before the box was resized is fitted to.
  function laidOut(frame: FrameState | undefined) {
    if (!frame?.geometry || !layout || !frame.box) return frame?.geometry;
    return refitBookGeometry(frame.geometry, frame.box, layout) ?? frame.geometry;
  }
  // The same as the app shows it, scaled to the width of its place.
  function displayed(frame: FrameState) {
    const geometry = laidOut(frame), width = hostWidthNow.current;
    if (!geometry || !frame.box || !width || width === frame.box) return geometry;
    return { ...scaleBookGeometry(geometry, width / frame.box), fitWidth: width };
  }
  function revertRefit() {
    const shownRefit = shown ? Number(new URL(shown).searchParams.get('refit')) || 0 : 0;
    setRefit(shownRefit ? { id: shownRefit, forProject: project } : undefined);
  }
  const resized = useEffectEvent((width: number, settled: boolean) => {
    const shownFrame = shown ? latest.current.get(shown) : undefined;
    const needsRefit = !!shownFrame?.box && !within(width / shownFrame.box, settled ? scaled.rest : scaled.limit);
    const refitting = !!target && !!shown && target !== shown && projectOf(target) === projectOf(shown);
    const pendingFrame = refitting ? latest.current.get(target) : undefined;
    // Start a replacement iframe when the shown frame is scaled too far and no newer revision is already loading;
    // if an in-flight refit already laid out at a stale width, replace it once the resize settles.
    const startRefit = needsRefit && (
      (!refitting && (!target || target === shown)) ||
      (settled && refitting && !!pendingFrame?.box && !within(width / pendingFrame.box, scaled.rest))
    );
    // If the width returned inside `rest` before an in-flight refit finished (e.g. rapid Focus Mode toggle), drop it.
    const cancelRefit = settled && refitting && !needsRefit;
    if (settled && !startRefit && !cancelRefit) return;
    // Before this frame of the app is painted, in which the frames are scaled to the new width.
    flushSync(() => {
      setHostWidth(width);
      if (startRefit) setRefit({ id: ++refitCounter.current, forProject: project });
      else if (cancelRefit) revertRefit();
      if (shown && shownFrame?.geometry) onGeometry?.(displayed(shownFrame), false, undefined, projectOf(shown));
    });
  });
  const mounted = ids.length > 0;
  useLayoutEffect(() => {
    const host = refs.current.values().next().value?.parentElement;
    if (!host || !layout || typeof ResizeObserver === 'undefined') return;
    hostWidthNow.current = host.clientWidth;
    setHostWidth(host.clientWidth);
    let timer: ReturnType<typeof setTimeout> | undefined;
    const observer = new ResizeObserver(() => {
      const width = host.clientWidth;
      // A place with no width, such as in a window too short for the canvas, shows nothing: the frames keep their
      // layout for when it has one again.
      if (width <= 0 || width === hostWidthNow.current) return;
      hostWidthNow.current = width;
      clearTimeout(timer);
      timer = setTimeout(() => resized(width, true), 120);
      resized(width, false);
    });
    observer.observe(host);
    return () => { observer.disconnect(); clearTimeout(timer); };
  }, [mounted]);
  const animationUntil = useRef(0);
  function publish(id: string, frame: FrameState) {
    // Finish the visible move before replacing it; intermediate candidates may be superseded. A kept frame has already
    // been prepared and published: going back to it must not wait, or clearing `retiring` would leave it hidden for good.
    if (!frame.published && view === 'book' && performance.now() < animationUntil.current) return;
    const sameProject = !!shown && shown !== id && projectOf(shown) === projectOf(id);
    if (sameProject && frame.status?.state === 'error') {
      // The same revision's working preview is still on show: keep its render status and editors intact, and discard
      // the failed refit so a later resize can retry.
      revertRefit();
      return;
    }
    if (frame.reorder === 'ready') {
      frame.start = performance.timeOrigin + performance.now();
      animationUntil.current = performance.now() + reorderTiming.duration;
    }
    frame.published = true;
    if (frame.status?.state === 'ready') {
      // A refit changes the unscaled gaps between sheets, so keeping the old scaled frame beneath would ghost its
      // shifted edges; the refit frame waits for paint before reporting ready, so it swaps cleanly on its own.
      if (sameProject) setRetiring(undefined);
      else if (shown && shown !== id && frame.reorder !== 'ready') setRetiring(shown);
      setShown(id);
      onGeometry?.(displayed(frame), frame.reorder !== 'skipped', frame.start, project);
      // If the canvas resized while this replacement was rendering so it landed outside `scaled.rest`, queue a refit
      // at the current width now that it is on show.
      const width = hostWidthNow.current;
      if (layout && frame.box && width && width > 0 && !within(width / frame.box, scaled.rest)) {
        setRefit({ id: ++refitCounter.current, forProject: projectOf(id) });
      }
    }
    if (frame.status && !sameProject) onStatus?.(frame.status, project);
    if (frame.status?.state === 'ready' && frame.pictures) onPictures?.(frame.pictures, project);
  }
  const skipReorder = useEffectEvent((id: string, element: HTMLIFrameElement | undefined) => {
    const previous = latest.current.get(id);
    if (id !== target || refs.current.get(id) !== element || previous?.reorder !== 'preparing') return;
    const frame: FrameState = { ...previous, reorder: 'skipped' };
    element?.contentWindow?.postMessage({ type: 'cancel-reorder' }, origin);
    // A timeout may skip animation, but never bypass the render revision gate.
    if (!accept || accept(project)) publish(id, frame);
    storeFrame(id, frame);
  });

  const receive = useEffectEvent((event: MessageEvent<BookGeometry | RenderStatus | PictureStatus | { type: 'viewport-request' | 'reorder-ready' } | { type: 'inline-editing-applied'; key: string }
    | { type: 'template'; template: TemplateInfo }>) => {
    if (!isRenderOrigin(event.origin) || !event.data) return;
    const id = ids.find((key) => refs.current.get(key)?.contentWindow === event.source);
    if (!id) return;
    if (id !== shown && accept && !accept(project)) return;
    const data = event.data;
    if ('type' in data && data.type === 'viewport-request') {
      const range = viewport?.();
      const box = latest.current.get(id)?.box, width = hostWidthNow.current;
      if (range) (event.source as Window).postMessage({ type: 'viewport', ...frameRange(range, box && width ? width / box : 1) }, origin);
      return;
    }
    if ('type' in data && data.type === 'template') {
      if (id === target && (!shown || projectOf(shown) !== project)) onTemplate?.(data.template, project);
      return;
    }
    const element = refs.current.get(id)!;
    const previous = latest.current.get(id);
    // Revisiting a URL creates a new iframe. Readiness belongs to that instance, not its previous mount.
    const frame: FrameState = previous?.element === element ? { ...previous } : { element };
    if ('type' in data && data.type === 'reorder-ready') {
      if (frame.reorder !== 'preparing') return;
      const offsets = matchMedia('(prefers-reduced-motion: reduce)').matches ? [] :
        reorderOffsets(shown ? latest.current.get(shown)?.geometry : undefined, frame.geometry);
      const unchanged = offsets.length === frame.offsets?.length && offsets.every((offset, i) => {
        const prepared = frame.offsets![i];
        return offset.spread === prepared.spread && offset.x === prepared.x && offset.y === prepared.y;
      });
      frame.reorder = unchanged ? 'ready' : 'skipped';
      if (!unchanged) element.contentWindow?.postMessage({ type: 'cancel-reorder' }, origin);
    } else if ('type' in data && data.type === 'pictures') {
      // Kept with the frame, and passed on once it is shown.
      frame.pictures = data;
      if (id === shown) onPictures?.(data, projectOf(id));
      storeFrame(id, frame);
      return;
    } else if ('type' in data && data.type === 'geometry') {
      if (latestCrop.current) (event.source as Window).postMessage({ type: 'crop-preview', ...latestCrop.current }, origin);
      (event.source as Window).postMessage({ type: 'busy', busy: latestBusy.current }, origin);
      // A candidate frame is shown only once it hides what the inline editor covers.
      if (latestEditing.current) {
        if (!frame.published) frame.hiding = true;
        (event.source as Window).postMessage({ type: 'inline-editing', key: latestKey.current, ...latestEditing.current }, origin);
      }
      frame.geometry = data;
      if (layout && !frame.box && data.fitWidth) frame.box = data.fitWidth;
      // A new presentation frame starts at the spread the presentation started on. It is sent the one on screen now,
      // before it is shown: its readiness waits for that crop's photos, which otherwise loaded only once it was shown
      // and blinked out over the previous frame.
      if (presentation && id !== shown && frame.presented !== JSON.stringify(presentation)) {
        frame.presented = JSON.stringify(presentation);
        (event.source as Window).postMessage({ type: 'present', ...presentation }, origin);
      }
      if (presentation) (event.source as Window).postMessage({ type: 'present-zoom', zoom: latestZoom.current ?? null }, origin);
      // A provisional order slides the shown sheets into place, from `motion`, on the frame's clock.
      const motion = (data as { motion?: number }).motion;
      if (id === shown) onGeometry?.(displayed(frame), motion !== undefined, motion, projectOf(id));
    } else if ('type' in data && data.type === 'inline-editing-applied') {
      frame.hiding = false;
      if (id === shown && data.key === latestKey.current) latestApplied.current?.(data.key);
    } else if ('state' in data && id === target && !frame.status) {
      frame.status = data;
    } else return;

    if (id === target && !frame.published && !frame.hiding && frame.status && (frame.status.state === 'error' || view === 'cover' || frame.geometry)) {
      const offsets = view === 'book' && shown && projectOf(shown) !== project && frame.status.state === 'ready' && !matchMedia('(prefers-reduced-motion: reduce)').matches
        ? reorderOffsets(latest.current.get(shown)?.geometry, frame.geometry) : [];
      if (offsets.length && !frame.reorder) {
        // Prepare the hidden candidate at its previous positions before revealing
        // it; otherwise the artwork flashes at its destination for one frame.
        frame.reorder = 'preparing';
        frame.offsets = offsets;
        frame.preparedAt = performance.now();
        element.contentWindow?.postMessage({ type: 'prepare-reorder', offsets }, origin);
      }
      if (frame.reorder !== 'preparing') {
        publish(id, frame);
      }
    }
    storeFrame(id, frame);
  });
  // Going back to the frame kept beneath (A → B → A within its moment, such as the layout previews of two spreads):
  // it has loaded and reports nothing new, so it is shown again at once, or it would stay hidden behind B for good. It
  // was on show a moment ago, so B is not kept beneath it: B goes, and A keeps its place in the page, since moving an
  // iframe makes Chromium load it again.
  useEffect(() => {
    if (!target || target !== retiring || target === shown) return;
    const kept = latest.current.get(target);
    if (kept?.status?.state === 'ready' && kept.geometry) {
      // The slide it was first shown with started from the frame before it, not from B: it is not played again.
      const frame: FrameState = { ...kept, reorder: undefined, offsets: undefined, preparedAt: undefined, start: undefined };
      publish(target, frame);
      storeFrame(target, frame);
    }
    setRetiring(undefined);
  }, [target]);
  // The frame itself cannot tell when the window shows its pixels (its animation frames run before), so the previous
  // one stays for a fixed time. It is drawn over by the new frame wherever that has artwork.
  // The frame kept beneath draws no shadows: the new frame on show draws its own, and the two, each partly see-through,
  // would add up to a darker shadow until it goes. A frame shown again (A → B → A) draws them once more.
  useLayoutEffect(() => {
    for (const [id, element] of refs.current) {
      element.contentWindow?.postMessage({ type: 'retiring', retiring: id === retiring && id !== shown }, origin);
    }
  }, [retiring, shown]);
  useEffect(() => {
    if (!retiring) return;
    const timer = setTimeout(() => setRetiring((current) => current === retiring ? undefined : current), 600);
    return () => clearTimeout(timer);
  }, [retiring]);
  const latestEditing = useRef(inlineEditing);
  latestEditing.current = inlineEditing;
  const editingKey = JSON.stringify(inlineEditing ?? null);
  const latestKey = useRef(editingKey);
  latestKey.current = editingKey;
  const latestApplied = useRef(onInlineEditing);
  latestApplied.current = onInlineEditing;
  const latestBusy = useRef(busy);
  latestBusy.current = busy;
  useEffect(() => {
    for (const { element } of latest.current.values()) element?.contentWindow?.postMessage({ type: 'busy', busy }, origin);
  }, [busy]);
  const latestZoom = useRef(presentationZoom);
  latestZoom.current = presentationZoom;
  const latestCrop = useRef(cropPreview);
  latestCrop.current = cropPreview;
  const cropKey = JSON.stringify(cropPreview ?? null);
  useEffect(() => {
    for (const { element, geometry } of latest.current.values()) {
      if (geometry) element?.contentWindow?.postMessage({ type: 'crop-preview', ...(cropPreview ?? {}) }, origin);
    }
  }, [cropKey]);
  useEffect(() => {
    // Frames still loading are told with their first geometry, above.
    for (const { element, geometry } of latest.current.values()) {
      if (geometry) element?.contentWindow?.postMessage({ type: 'inline-editing', key: editingKey, ...inlineEditing }, origin);
    }
    // Without a frame to ask, nothing is hidden.
    if (![...latest.current.values()].some(({ geometry }) => geometry)) onInlineEditing?.(editingKey);
  }, [editingKey]);
  useEffect(() => {
    const listener = (event: MessageEvent) => receive(event);
    window.addEventListener('message', listener);
    return () => window.removeEventListener('message', listener);
  }, []);
  useEffect(() => {
    const frame = target ? frames[target] : undefined;
    if (!target || frame?.reorder !== 'preparing' || frame.preparedAt === undefined) return;
    const id = target;
    const timer = setTimeout(() => skipReorder(id, frame.element), Math.max(0, 150 - (performance.now() - frame.preparedAt)));
    return () => clearTimeout(timer);
  }, [frames, target]);
  const publishWaiting = useEffectEvent(() => {
    const frame = target && latest.current.get(target);
    if (target && frame && !frame.published && !frame.hiding && frame.status &&
        (frame.status.state === 'error' || view === 'cover' || frame.geometry) && frame.reorder !== 'preparing' && (!accept || accept(project))) {
      publish(target, frame);
      storeFrame(target, frame);
    }
  });
  useEffect(() => {
    if (view !== 'book' || !target || frames[target]?.published || animationUntil.current <= performance.now()) return;
    const timer = setTimeout(() => publishWaiting(), animationUntil.current - performance.now() + 1);
    return () => clearTimeout(timer);
  }, [frames, target, view]);
  useLayoutEffect(() => {
    if (shown && latest.current.get(shown)?.reorder === 'ready') {
      refs.current.get(shown)?.contentWindow?.postMessage({ type: 'play-reorder', start: latest.current.get(shown)?.start }, origin);
    }
  }, [shown]);

  const provisionalKey = JSON.stringify(provisional ?? null);
  useLayoutEffect(() => {
    if (!provisional || !shown) return;
    const sheets = latest.current.get(shown)?.geometry?.sheets.map(({ spread }) => spread);
    if (!sheets || JSON.stringify(sheets) === JSON.stringify(provisional.order)) return;
    refs.current.get(shown)?.contentWindow?.postMessage({ type: 'provisional', ...provisional }, origin);
  }, [provisionalKey, shown, target]);
  const emptiedKey = JSON.stringify(emptied ?? null);
  const emptiedIn = useRef<string>(undefined);
  useLayoutEffect(() => {
    if (!shown || emptied?.saved) return;
    const frame = refs.current.get(shown)?.contentWindow;
    if (emptied && projectOf(shown) === emptied.base) {
      frame?.postMessage({ type: 'provisional-empty', spread: emptied.spread, box: emptied.box, page: emptied.page }, origin);
      emptiedIn.current = shown;
    } else if (!emptied && emptiedIn.current === shown) {
      frame?.postMessage({ type: 'provisional-empty' }, origin);
      emptiedIn.current = undefined;
    }
  }, [emptiedKey, shown]);
  useLayoutEffect(() => {
    if (!presentation) return;
    if (shown) refs.current.get(shown)?.contentWindow?.postMessage({ type: 'present', ...presentation }, origin);
    // A candidate already drawing follows too, so it is ready on the spread shown when it is swapped in.
    const candidate = target && target !== shown ? latest.current.get(target) : undefined;
    if (candidate?.geometry && candidate.presented !== JSON.stringify(presentation)) {
      candidate.presented = JSON.stringify(presentation);
      refs.current.get(target!)?.contentWindow?.postMessage({ type: 'present', ...presentation }, origin);
    }
  }, [presentation, shown]);
  const zoomKey = presentationZoom ? presentationZoom.x + ',' + presentationZoom.y + ',' + presentationZoom.scale : '';
  useLayoutEffect(() => {
    if (!presentation) return;
    for (const element of refs.current.values()) element?.contentWindow?.postMessage({ type: 'present-zoom', zoom: presentationZoom ?? null }, origin);
  }, [zoomKey]);

  return ids.map((id) => {
    const frame = frames[id];
    const previous = id === retiring && id !== shown && id !== target;
    // The frame kept beneath ends where the one on show does: a shorter book (a deleted spread, another format) must
    // not show the previous revision's pages below its end.
    // Each frame's height is its own layout's, before it is scaled: the two are compared as they show.
    const scaleOf = (state: FrameState | undefined) => state?.box && hostWidth && hostWidth !== state.box ? hostWidth / state.box : undefined;
    const shownFrame = shown ? frames[shown] : undefined;
    const shownHeight = laidOut(shownFrame)?.height;
    const ownHeight = laidOut(frame)?.height;
    const scale = scaleOf(frame);
    const height = previous && shownHeight !== undefined && ownHeight !== undefined
      ? Math.min(ownHeight, shownHeight * (scaleOf(shownFrame) ?? 1) / (scale ?? 1)) : ownHeight;
    return <iframe key={id} title={title} tabIndex={-1}
      className={'book-frame book-frame-' + view + (id === shown ? '' : ' book-frame-pending') + (previous ? ' book-frame-retiring' : '')}
      data-current={id === target || undefined} data-revision={projectOf(id)} data-scale={scale}
      data-ready={frame?.status?.state === 'ready' && frame.published && !previous ? '' : undefined}
      aria-hidden={id !== shown || undefined}
      style={{ height, width: frame?.box, ...(scale ? { transform: 'scale(' + scale + ')', transformOrigin: '0 0' } : {}) }}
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
