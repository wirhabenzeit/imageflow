import { useEffect, useEffectEvent, useLayoutEffect, useRef, useState } from 'react';
import type { SheetMetadata } from './book-geometry';
import { frameSandbox, isRenderOrigin, renderOrigin, renderTarget } from './origins';
import type { PageSide, RenderProject } from './project';
import { canReuseRender } from './revision-reuse';

/** The occurrence that an inline editor is drawn over, whose artwork the sheet hides while it edits. `page` names the page of a spread shown as pages (ADR 0009); without it, the spread's own layout. */
export type InlineEditing = ({ spread: string; element: string } | { spread: string; edits: string; occurrence: number }) & { page?: PageSide };
/** A photo box emptied by an edit that is saving. */
export type EmptiedBox = { base: string; spread: string; box: string; page?: PageSide; saved?: boolean };
/** The unsaved placement of a crop gesture on a photo box with a render callback. */
export type CropPreview = { spread: string; box: string; page?: PageSide; placement: { centerX: number; centerY: number; zoom: number } };

type FrameState = {
  url: string;
  spread: string;
  bookKey: string;
  // The revision this frame displays (or, for a fresh frame still loading, the revision its URL loads).
  revision: string;
  ready: boolean;
  // Set once the iframe has completed its initial load, remaining true during later in-place revision updates.
  loaded?: boolean;
  hiding?: boolean;
  metadata?: SheetMetadata;
  metadataRevision?: string;
  // The last data reconciled into this frame, used to decide whether the next edit can update it in place.
  data?: RenderProject;
  // A newer revision or spread sent into this warm frame, ready to become current once the frame reports it ready.
  pending?: { revision: string; spread?: string; data?: RenderProject };
};

type SheetState = { frames: Record<string, FrameState>; shownId?: string; targetId?: string };

const sheetUrl = (revision: string, spread: string) =>
  renderOrigin() + '/render/' + revision + '?view=sheet&spread=' + encodeURIComponent(spread);

/**
 * Live single-spread iframe mounted inside a host CSS Grid sheet slot.
 * Renders only the active/editing/zoomed sheet at 100% of its CSS box so vector text stays crisp up to 300% zoom,
 * inline editing hides/reveals its target node atomically, and custom photo crop gestures preview at 60 fps.
 * Ordinary edits of the same book/template are pushed into the mounted iframe and reconciled in place, preserving
 * warm template modules, memoize() caches, fonts, decoded pictures and unchanged <RenderedImage> outputs. A fresh
 * iframe replaces it when the template bundle, network permissions, print format, reload or render error asks for one.
 */
export function LiveSheetFrame({
  project, spread, bookKey = project, reloadEpoch = 0, busy = false, hold = false, inlineEditing, onInlineEditing, cropPreview, emptied, onMetadata, onNames, onReady, onFailed, accept, renderData,
}: {
  project: string;
  spread: string;
  bookKey?: string;
  reloadEpoch?: number;
  busy?: boolean;
  hold?: boolean;
  inlineEditing?: InlineEditing;
  onInlineEditing?: (key: string) => void;
  cropPreview?: CropPreview;
  emptied?: EmptiedBox;
  onMetadata?: (metadata: SheetMetadata, project: string) => void;
  /** What all sheets of the book are called, before this one is drawn; without those that their layout fails to name. */
  onNames?: (names: Record<string, string>, project: string) => void;
  onReady?: (project: string, spread: string) => void;
  /** The sheet cannot be drawn, and why: it does not become ready until the book or the sheet is another. */
  onFailed?: (project: string, spread: string, message: string) => void;
  accept?: (project: string) => boolean;
  /** What a revision of the book is drawn with. */
  renderData: (revision: string) => Promise<RenderProject | null>;
}) {
  const origin = renderTarget();
  const frameSeq = useRef(0);
  const nextFrameId = () => 'f' + (++frameSeq.current);
  const [initialId] = useState(() => nextFrameId());
  const [state, setState] = useState<SheetState>(() => ({
    frames: { [initialId]: { url: sheetUrl(project, spread), spread, bookKey, revision: project, ready: false } },
    shownId: undefined,
    targetId: initialId,
  }));
  const stateRef = useRef(state);
  const commit = (next: SheetState) => { stateRef.current = next; setState(next); };
  const refs = useRef(new Map<string, HTMLIFrameElement>());
  const dataCache = useRef(new Map<string, RenderProject>());
  const lastProps = useRef<{ project: string; spread: string; bookKey: string; reloadEpoch: number } | null>(null);
  const lastReloadEpoch = useRef(reloadEpoch);
  const forceFresh = useRef(false);
  const propsRef = useRef({ project, spread, bookKey });
  propsRef.current = { project, spread, bookKey };

  const prune = (frames: Record<string, FrameState>, shownId?: string, targetId?: string) => {
    const keep = new Set([shownId, targetId].filter((id): id is string => !!id));
    for (const id of Object.keys(frames)) if (!keep.has(id)) delete frames[id];
    return frames;
  };
  const assignData = (revision: string, data: RenderProject | undefined) => {
    if (!data) return;
    dataCache.current.set(revision, data);
    while (dataCache.current.size > 8) {
      const oldest = dataCache.current.keys().next().value;
      if (oldest === undefined) break;
      dataCache.current.delete(oldest);
    }
    const current = stateRef.current;
    let changed = false;
    const frames = { ...current.frames };
    for (const [id, frame] of Object.entries(frames)) {
      if (frame.revision === revision && !frame.data) {
        frames[id] = { ...frame, data };
        changed = true;
      }
    }
    if (changed) {
      const next = { ...current, frames };
      const shownId = next.shownId && next.frames[next.shownId] ? next.shownId : undefined;
      const targetId = next.targetId && next.frames[next.targetId] ? next.targetId : shownId;
      commit({ frames: prune(next.frames, shownId, targetId), shownId, targetId });
    }
  };
  const fetchData = async (revision: string) => {
    try {
      const data = await renderData(revision);
      if (data) assignData(revision, data);
      return data ?? undefined;
    } catch {
      return undefined;
    }
  };
  // The latest sheet state for message/event handlers.
  const latestEditing = useRef(inlineEditing);
  latestEditing.current = inlineEditing;
  const editingKey = JSON.stringify(inlineEditing ?? null);
  const latestKey = useRef(editingKey);
  latestKey.current = editingKey;
  const latestApplied = useRef(onInlineEditing);
  latestApplied.current = onInlineEditing;
  const latestBusy = useRef(busy);
  latestBusy.current = busy;
  const latestCrop = useRef(cropPreview);
  latestCrop.current = cropPreview;

  const updateFrame = (id: string, update: (frame: FrameState) => FrameState, after?: (frame: FrameState, state: SheetState) => void) => {
    const current = stateRef.current;
    const previous = current.frames[id];
    if (!previous) return;
    const updated = update(previous);
    if (updated === previous) return;
    const frames = { ...current.frames, [id]: updated };
    const next = { ...current, frames };
    commit(next);
    after?.(updated, next);
  };

  const receive = useEffectEvent((event: MessageEvent<
    | { type: 'sheet-geometry'; spread: string; revision?: string; metadata: SheetMetadata }
    | { type: 'sheet-names'; revision: string; names: Record<string, string> }
    | { type: 'sheet-ready'; spread: string; revision?: string }
    | { type: 'sheet-update-failed'; spread: string; revision: string; message: string }
    | { type: 'inline-editing-applied'; key: string }
    | { state: 'ready' | 'error'; message?: string }
  >) => {
    if (!isRenderOrigin(event.origin) || !event.data || typeof event.data !== 'object') return;
    const current = stateRef.current;
    const id = Object.keys(current.frames).find((key) => refs.current.get(key)?.contentWindow === event.source);
    if (!id) return;
    const frame = current.frames[id];
    if (!frame) return;
    // A frame that is switching sheets is not shown, and still has the revision from before an edit made meanwhile.
    if (id !== current.shownId && accept && !accept(frame.pending?.revision ?? frame.revision)) return;
    const data = event.data;
    if (!('type' in data)) {
      if (data.state === 'error' && id === current.targetId && !frame.ready) onFailed?.(frame.revision, frame.spread, data.message || 'The sheet could not be drawn.');
      return;
    }
    if (data.type === 'sheet-names') return onNames?.(data.names, data.revision);
    if (data.type === 'sheet-geometry') {
      const revision = typeof data.revision === 'string' ? data.revision : frame.revision;
      if (frame.pending && (revision !== frame.pending.revision || (frame.pending.spread && data.spread !== frame.pending.spread))) return;
      const element = event.source as Window;
      if (latestCrop.current) element.postMessage({ type: 'crop-preview', ...latestCrop.current }, origin);
      element.postMessage({ type: 'busy', busy: latestBusy.current }, origin);
      if (latestEditing.current) {
        if (id !== current.shownId) {
          updateFrame(id, (old) => ({ ...old, hiding: true, metadata: data.metadata, metadataRevision: revision }));
        } else {
          updateFrame(id, (old) => ({ ...old, metadata: data.metadata, metadataRevision: revision }));
        }
        element.postMessage({ type: 'inline-editing', key: latestKey.current, ...latestEditing.current }, origin);
      } else updateFrame(id, (old) => ({ ...old, metadata: data.metadata, metadataRevision: revision }));
      if (id === current.shownId && revision === frame.revision) onMetadata?.(data.metadata, revision);
      return;
    }
    if (data.type === 'inline-editing-applied') {
      const updated = { ...frame, hiding: false };
      const frames = { ...current.frames, [id]: updated };
      let shownId = current.shownId;
      let show = false;
      if (current.targetId === id && updated.ready && !updated.hiding && shownId !== id) {
        shownId = id;
        show = true;
      }
      const next = { ...current, frames: prune(frames, shownId, current.targetId), shownId };
      commit(next);
      if (show) {
        if (updated.metadata && updated.metadataRevision === updated.revision) onMetadata?.(updated.metadata, updated.revision);
        if (accept && !accept(updated.revision)) return;
        onReady?.(updated.revision, updated.spread);
      } else if (id === shownId && data.key === latestKey.current) {
        latestApplied.current?.(data.key);
      }
      return;
    }
    if (data.type === 'sheet-update-failed') {
      if (frame.pending && data.revision !== frame.pending.revision) return;
      const wanted = propsRef.current;
      const replacementId = nextFrameId();
      const fresh: FrameState = { url: sheetUrl(wanted.project, wanted.spread), spread: wanted.spread, bookKey: wanted.bookKey,
        revision: wanted.project, ready: false, data: dataCache.current.get(wanted.project) };
      commit({ frames: { [replacementId]: fresh }, shownId: undefined, targetId: replacementId });
      return;
    }
    if (data.type !== 'sheet-ready') return;
    const revision = typeof data.revision === 'string' ? data.revision : frame.revision;
    if (frame.pending) {
      if (revision !== frame.pending.revision) return;
      if (frame.pending.spread && data.spread !== frame.pending.spread) return;
      const nextSpread = frame.pending.spread ?? frame.spread;
      const updated: FrameState = { ...frame, spread: nextSpread, pending: undefined, loaded: true, ready: true, revision, data: frame.pending.data ?? frame.data };
      const isTarget = current.targetId === id;
      const shownId = isTarget && !updated.hiding ? id : current.shownId;
      const frames = { ...current.frames, [id]: updated };
      const next: SheetState = { ...current, frames: prune(frames, shownId, current.targetId), shownId };
      commit(next);
      if (!isTarget || updated.hiding) return;
      if (updated.metadata && updated.metadataRevision === revision) onMetadata?.(updated.metadata, revision);
      if (accept && !accept(revision)) return;
      onReady?.(revision, updated.spread);
      return;
    }
    if (revision !== frame.revision) return;
    const updated: FrameState = { ...frame, loaded: true, ready: true };
    const frames = { ...current.frames, [id]: updated };
    let shownId = current.shownId;
    let show = false;
    if (current.targetId === id && updated.ready && !updated.hiding && shownId !== id) {
      shownId = id;
      show = true;
    }
    const next = { ...current, frames: prune(frames, shownId, current.targetId), shownId };
    commit(next);
    if (show) {
      if (updated.metadata && updated.metadataRevision === updated.revision) onMetadata?.(updated.metadata, updated.revision);
      if (accept && !accept(updated.revision)) return;
      onReady?.(updated.revision, updated.spread);
    }
  });

  useEffect(() => {
    const listener = (event: MessageEvent) => receive(event);
    window.addEventListener('message', listener);
    return () => window.removeEventListener('message', listener);
  }, []);

  // Follow the current revision: update a warm frame in place when the template, permissions and format are
  // unchanged, otherwise mount a fresh iframe for the revision while keeping the last shown frame visible until it is
  // ready. Reloads and book switches reset the frame.
  useEffect(() => {
    const current = stateRef.current;
    if (hold) {
      if (reloadEpoch !== lastReloadEpoch.current) {
        lastReloadEpoch.current = reloadEpoch;
        forceFresh.current = true;
      }
      if (current.shownId && current.targetId !== current.shownId) {
        const frames = { ...current.frames };
        if (current.targetId) delete frames[current.targetId];
        commit({ frames, shownId: current.shownId, targetId: current.shownId });
      }
      return;
    }
    const previous = lastProps.current;
    if (!previous) {
      lastProps.current = { project, spread, bookKey, reloadEpoch };
      void fetchData(project);
      return;
    }
    if (previous.project === project && previous.spread === spread && previous.bookKey === bookKey && previous.reloadEpoch === reloadEpoch) return;
    const reloaded = reloadEpoch !== previous.reloadEpoch || forceFresh.current;
    if (reloaded) forceFresh.current = true;
    lastProps.current = { project, spread, bookKey, reloadEpoch };
    const replaceFresh = (keepDisplayed: boolean) => {
      const currentNow = stateRef.current;
      const oldShown = currentNow.shownId ? currentNow.frames[currentNow.shownId] : undefined;
      const id = nextFrameId();
      const fresh: FrameState = { url: sheetUrl(project, spread), spread, bookKey, revision: project, ready: false,
        data: dataCache.current.get(project) };
      const frames: Record<string, FrameState> = { [id]: fresh };
      let shownId: string | undefined;
      if (keepDisplayed && oldShown && oldShown.spread === spread && oldShown.bookKey === bookKey && currentNow.shownId) {
        frames[currentNow.shownId] = oldShown;
        shownId = currentNow.shownId;
      }
      commit({ frames, shownId, targetId: id });
    };
    if (previous.bookKey !== bookKey) {
      forceFresh.current = false;
      replaceFresh(false);
      void fetchData(project);
      return;
    }
    if (previous.spread !== spread) {
      const activeId = current.targetId;
      const active = activeId ? current.frames[activeId] : undefined;
      // Not while another revision is on its way into the frame: it would switch the sheet of that one.
      const settled = !active?.pending || !!active.pending.spread;
      if (!reloaded && previous.project === project && activeId && active?.loaded && active.bookKey === bookKey && active.revision === project && settled) {
        const pending = { revision: project, spread, data: active.data };
        const frames = { ...current.frames, [activeId]: { ...active, spread, ready: false, pending } };
        // Hide the frame until the new spread reports ready so the previous spread cannot flash in its place.
        commit({ ...current, frames, shownId: undefined });
        refs.current.get(activeId)?.contentWindow?.postMessage({ type: 'sheet-spread', spread, revision: project }, origin);
        return;
      }
      forceFresh.current = false;
      replaceFresh(false);
      void fetchData(project);
      return;
    }
    if (previous.project === project) {
      if (forceFresh.current) {
        forceFresh.current = false;
        replaceFresh(true);
      }
      return;
    }
    const tokenRevision = project;
    // While the next revision is being fetched and checked, the old frame is not ready for it: a selector waiting for
    // the current ready frame must not mistake the previous revision for this one.
    const beforeFetch = stateRef.current;
    const previousTargetId = beforeFetch.targetId;
    const previousTarget = previousTargetId ? beforeFetch.frames[previousTargetId] : undefined;
    const optimisticallyUpdating = !!previousTarget?.loaded && previousTarget.spread === spread && previousTarget.bookKey === bookKey;
    const previousTargetWasReady = !!previousTarget?.ready;
    if (optimisticallyUpdating && previousTargetWasReady && previousTargetId && previousTarget) {
      commit({ ...beforeFetch, frames: { ...beforeFetch.frames, [previousTargetId]: { ...previousTarget, ready: false } } });
    }
    const previousShown = beforeFetch.shownId ? beforeFetch.frames[beforeFetch.shownId] : undefined;
    void (async () => {
      const data = await fetchData(tokenRevision);
      // Another sheet was selected meanwhile: its frame is of this revision already.
      if (propsRef.current.project !== tokenRevision || propsRef.current.spread !== spread) return;
      const latest = stateRef.current;
      const activeId = latest.targetId;
      const active = activeId ? latest.frames[activeId] : undefined;
      if (!reloaded && data && active && active.spread === spread && active.bookKey === bookKey && active.pending && active.data &&
          canReuseRender(active.data, data)) {
        const pending = { revision: tokenRevision, data };
        const frames = { ...latest.frames, [activeId!]: { ...active, pending } };
        commit({ ...latest, frames });
        refs.current.get(activeId!)?.contentWindow?.postMessage({ type: 'sheet-revision', revision: tokenRevision, spread, data }, origin);
        return;
      }
      if (!reloaded && data && optimisticallyUpdating && active && active.spread === spread && active.bookKey === bookKey &&
          previousTarget?.data && canReuseRender(previousTarget.data, data)) {
        const pending = { revision: tokenRevision, data };
        const frames = { ...latest.frames, [activeId!]: { ...active, ready: false, pending } };
        commit({ ...latest, frames });
        refs.current.get(activeId!)?.contentWindow?.postMessage({ type: 'sheet-revision', revision: tokenRevision, spread, data }, origin);
        return;
      }
      if (reloaded) forceFresh.current = false;
      const oldShown = previousShown && previousShown.spread === spread && previousShown.bookKey === bookKey
        ? (optimisticallyUpdating && previousTargetWasReady && beforeFetch.shownId === previousTargetId ? { ...previousShown, ready: true } : previousShown) : undefined;
      const id = nextFrameId();
      const fresh: FrameState = { url: sheetUrl(tokenRevision, spread), spread, bookKey, revision: tokenRevision, ready: false, data };
      const frames: Record<string, FrameState> = { [id]: fresh };
      let shownId: string | undefined;
      if (oldShown && beforeFetch.shownId) {
        frames[beforeFetch.shownId] = oldShown;
        shownId = beforeFetch.shownId;
      }
      commit({ frames, shownId, targetId: id });
    })();
  }, [project, spread, bookKey, reloadEpoch, hold]);

  useEffect(() => {
    for (const id of Object.keys(stateRef.current.frames)) {
      refs.current.get(id)?.contentWindow?.postMessage({ type: 'busy', busy }, origin);
    }
  }, [busy]);

  const cropKey = JSON.stringify(cropPreview ?? null);
  useEffect(() => {
    for (const id of Object.keys(stateRef.current.frames)) {
      refs.current.get(id)?.contentWindow?.postMessage({ type: 'crop-preview', ...(cropPreview ?? {}) }, origin);
    }
  }, [cropKey]);

  useEffect(() => {
    let sent = false;
    for (const id of Object.keys(stateRef.current.frames)) {
      const element = refs.current.get(id);
      if (element?.contentWindow) {
        sent = true;
        element.contentWindow.postMessage({ type: 'inline-editing', key: editingKey, ...inlineEditing }, origin);
      }
    }
    if (!sent) onInlineEditing?.(editingKey);
  }, [editingKey]);

  const emptiedKey = JSON.stringify(emptied ?? null);
  const emptiedIn = useRef<string>(undefined);
  const shownId = state.shownId;
  const shownRevision = shownId ? state.frames[shownId]?.revision : undefined;
  useLayoutEffect(() => {
    if (!shownId) return;
    if (emptied?.saved) return;
    const frame = refs.current.get(shownId)?.contentWindow;
    if (emptied && shownRevision === emptied.base && emptied.spread === spread) {
      frame?.postMessage({ type: 'provisional-empty', spread: emptied.spread, box: emptied.box, page: emptied.page }, origin);
      emptiedIn.current = shownId;
    } else if (!emptied && emptiedIn.current === shownId) {
      frame?.postMessage({ type: 'provisional-empty' }, origin);
      emptiedIn.current = undefined;
    }
  }, [emptiedKey, shownId, shownRevision, spread]);

  const ids = [...new Set([shownId, state.targetId].filter((id): id is string => !!id && !!state.frames[id]))];
  return <>
    {ids.map((id) => {
      const frame = state.frames[id];
      const isShown = id === shownId;
      const isCurrent = id === state.targetId;
      return <iframe key={id} title={'Sheet ' + spread} tabIndex={-1} sandbox={frameSandbox}
        className={'canvas-live-frame' + (isShown ? '' : ' canvas-live-frame-pending')}
        data-spread={spread} data-current={isCurrent || undefined} data-revision={frame.revision}
        data-ready={frame.ready && isShown ? '' : undefined}
        aria-hidden={!isShown || undefined}
        ref={(element) => {
          if (!element) return;
          refs.current.set(id, element);
          return () => { if (refs.current.get(id) === element) refs.current.delete(id); };
        }}
        src={frame.url} />;
    })}
  </>;
}
