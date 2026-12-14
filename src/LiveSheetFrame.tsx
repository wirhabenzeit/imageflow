import { useEffect, useEffectEvent, useLayoutEffect, useRef, useState } from 'react';
import { renderOrigin } from './desktop';
import type { SheetMetadata } from './desktop';
import type { CropPreview, EmptiedBox, InlineEditing } from './BookFrame';

type SheetFrameState = { element?: HTMLIFrameElement; ready?: boolean; hiding?: boolean; metadata?: SheetMetadata };

/**
 * Live single-spread iframe mounted inside a host CSS Grid sheet slot.
 * Renders only the active/editing/zoomed sheet at 100% of its CSS box so vector text stays crisp up to 300% zoom,
 * inline editing hides/reveals its target node atomically, and custom photo crop gestures preview at 60 fps.
 */
export function LiveSheetFrame({
  project, spread, busy = false, hold = false, inlineEditing, onInlineEditing, cropPreview, emptied, onMetadata, onReady, accept,
}: {
  project: string;
  spread: string;
  busy?: boolean;
  hold?: boolean;
  inlineEditing?: InlineEditing;
  onInlineEditing?: (key: string) => void;
  cropPreview?: CropPreview;
  emptied?: EmptiedBox;
  onMetadata?: (metadata: SheetMetadata, project: string) => void;
  onReady?: (project: string, spread: string) => void;
  accept?: (project: string) => boolean;
}) {
  const origin = renderOrigin;
  const target = origin + '/render/' + project + '?view=sheet&spread=' + encodeURIComponent(spread);
  const [shown, setShown] = useState<string>();
  const [frames, setFrames] = useState<Record<string, SheetFrameState>>({});
  const latest = useRef(new Map<string, SheetFrameState>());
  const refs = useRef(new Map<string, HTMLIFrameElement>());
  const projectOf = (id: string) => new URL(id).pathname.split('/').at(-1)!;
  const spreadOf = (id: string) => new URL(id).searchParams.get('spread') ?? '';
  // Drop any shown frame from a different spread immediately; only cross-fade same-spread revisions.
  // While `hold` is set (reloading or failed reload), keep the last shown frame mounted without loading a replacement.
  const activeShown = shown && spreadOf(shown) === spread ? shown : undefined;
  const ids = [...new Set([activeShown, hold ? undefined : target].filter((id): id is string => id !== undefined))];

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

  function storeFrame(id: string, frame: SheetFrameState) {
    latest.current = new Map(ids.map((key) => [key, key === id ? frame : latest.current.get(key) ?? {}]));
    setFrames(Object.fromEntries(latest.current));
  }

  const receive = useEffectEvent((event: MessageEvent<
    | { type: 'sheet-geometry'; spread: string; metadata: SheetMetadata }
    | { type: 'sheet-ready'; spread: string }
    | { type: 'inline-editing-applied'; key: string }
  >) => {
    if (event.origin !== origin || !event.data || typeof event.data !== 'object' || !('type' in event.data)) return;
    const id = ids.find((key) => refs.current.get(key)?.contentWindow === event.source);
    if (!id) return;
    const frameProject = projectOf(id);
    if (id !== activeShown && accept && !accept(frameProject)) return;
    const element = refs.current.get(id)!;
    const previous = latest.current.get(id);
    const frame: SheetFrameState = previous?.element === element ? { ...previous } : { element };
    if (event.data.type === 'sheet-geometry') {
      frame.metadata = event.data.metadata;
      if (latestCrop.current) (event.source as Window).postMessage({ type: 'crop-preview', ...latestCrop.current }, origin);
      (event.source as Window).postMessage({ type: 'busy', busy: latestBusy.current }, origin);
      if (latestEditing.current) {
        if (id !== activeShown) frame.hiding = true;
        (event.source as Window).postMessage({ type: 'inline-editing', key: latestKey.current, ...latestEditing.current }, origin);
      }
      if (id === activeShown) onMetadata?.(event.data.metadata, frameProject);
    } else if (event.data.type === 'inline-editing-applied') {
      frame.hiding = false;
      if (id === activeShown && event.data.key === latestKey.current) latestApplied.current?.(event.data.key);
    } else if (event.data.type === 'sheet-ready') {
      frame.ready = true;
    } else {
      return;
    }
    if (id === target && frame.ready && !frame.hiding && id !== activeShown) {
      setShown(id);
      if (frame.metadata) onMetadata?.(frame.metadata, frameProject);
      onReady?.(frameProject, spread);
    }
    storeFrame(id, frame);
  });

  useEffect(() => {
    const listener = (event: MessageEvent) => receive(event);
    window.addEventListener('message', listener);
    return () => window.removeEventListener('message', listener);
  }, []);

  useEffect(() => {
    for (const { element } of latest.current.values()) element?.contentWindow?.postMessage({ type: 'busy', busy }, origin);
  }, [busy]);

  const cropKey = JSON.stringify(cropPreview ?? null);
  useEffect(() => {
    for (const { element } of latest.current.values()) {
      element?.contentWindow?.postMessage({ type: 'crop-preview', ...(cropPreview ?? {}) }, origin);
    }
  }, [cropKey]);

  useEffect(() => {
    let sent = false;
    for (const { element } of latest.current.values()) {
      if (element?.contentWindow) {
        sent = true;
        element.contentWindow.postMessage({ type: 'inline-editing', key: editingKey, ...inlineEditing }, origin);
      }
    }
    if (!sent) onInlineEditing?.(editingKey);
  }, [editingKey]);

  const emptiedKey = JSON.stringify(emptied ?? null);
  const emptiedIn = useRef<string>(undefined);
  useLayoutEffect(() => {
    if (!activeShown || emptied?.saved) return;
    const frame = refs.current.get(activeShown)?.contentWindow;
    if (emptied && projectOf(activeShown) === emptied.base && emptied.spread === spread) {
      frame?.postMessage({ type: 'provisional-empty', spread: emptied.spread, box: emptied.box, page: emptied.page }, origin);
      emptiedIn.current = activeShown;
    } else if (!emptied && emptiedIn.current === activeShown) {
      frame?.postMessage({ type: 'provisional-empty' }, origin);
      emptiedIn.current = undefined;
    }
  }, [emptiedKey, activeShown, spread]);

  return <>
    {ids.map((id) => {
      const frame = frames[id];
      const isShown = id === activeShown;
      return <iframe key={id} title={'Sheet ' + spread} tabIndex={-1}
        className={'canvas-live-frame' + (isShown ? '' : ' canvas-live-frame-pending')}
        data-spread={spread} data-current={id === target || undefined} data-revision={projectOf(id)}
        data-ready={frame?.ready && isShown ? '' : undefined}
        aria-hidden={!isShown || undefined}
        ref={(element) => {
          if (!element) return;
          refs.current.set(id, element);
          if (latest.current.get(id)?.element !== element) {
            const fresh: SheetFrameState = { element };
            latest.current.set(id, fresh);
            setFrames((current) => ({ ...current, [id]: fresh }));
          }
          return () => { refs.current.delete(id); };
        }}
        src={id} />;
    })}
  </>;
}
