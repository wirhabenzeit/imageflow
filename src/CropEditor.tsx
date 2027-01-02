import { composingKey } from './editor-keys';
import { useEditBar } from './edit-bar-host';
import { useEffect, useEffectEvent, useRef, useState } from 'react';
import type { PointerEvent as ReactPointerEvent } from 'react';
import type { Rect } from './book-geometry';
import type { PageSide } from './project';
import { centered, getCrop, maxZoom, placementOf } from './spread';
import type { Dimensions, Placement, Turn } from './spread';
import type { FinishRef } from './editor-session';

// A selected photo. Dragging it moves the photo inside its frame; pinching (or ctrl-scrolling) and the zoom of the app's bar zoom
// it. While it is selected, the whole photo shows faded around the frame, so you see what can be brought in; it
// lets clicks through to neighbouring boxes. While a gesture runs, the rest of the book dims as well. Each gesture
// is saved when it ends, as its own undoable edit; there is nothing to confirm. Plain scrolling keeps scrolling the
// book. `[` and `]` turn the photo a quarter left or right in its box; `photo` and `src` are the turned picture's.
//
// A box the template draws with a render callback (`custom`) is not covered by a plain copy of the photo: the book frame
// draws the gesture's placement through the template (`preview`), and the frame here only takes the gestures, so the
// template's mask or artwork follows the crop. The faded photo still shows around the frame.
export function CropEditor({ label, frame, photo, src, placement: saved, inchesPerPixel, resolution, settling, save, close, remove, turn, identity, custom = false, preview, finishRef }: {
  // The label of the box, which names the bar.
  label: string;
  // Which box it is, with the marked edits attached to it: the app shows its settings beside the page.
  identity: { spread: string; page?: PageSide; box: string; attached: string[] };
  frame: Rect; photo: Dimensions; src: string; placement?: Placement;
  // Backspace or Delete: takes the photo out of its box (UI-020), as Remove Photo does.
  remove?: () => void;
  inchesPerPixel?: number; resolution?: { min: number; target: number };
  settling: boolean;
  // `notice` replaces "Crop updated", for Reset Crop.
  save: (placement: Placement, notice?: string) => void | boolean | Promise<boolean>; close: () => void; turn?: (by: Turn) => void; custom?: boolean; preview?: (placement: Placement | undefined) => void;
  // For a page that finishes the editor itself: commit a drag or pending gesture and wait for its save before closing.
  finishRef?: FinishRef;
}) {
  const aspect = frame.width / frame.height;
  const normal = (value?: Placement) => placementOf(getCrop(photo, value ?? centered, aspect), value?.zoom ?? 1);
  const [placement, setPlacement] = useState(() => normal(saved));
  const [active, setActive] = useState(false);
  const latest = useRef(placement);
  latest.current = placement;
  const window_ = useRef<HTMLDivElement>(null);
  const drag = useRef<{ x: number; y: number; start: Placement } | undefined>(undefined);
  const pending = useRef<ReturnType<typeof setTimeout>>(undefined);

  // Saved values that change from elsewhere (Undo, the Inspector's crop values) show unless a gesture is running.
  const savedKey = JSON.stringify(normal(saved));
  useEffect(() => {
    if (!drag.current && !pending.current) setPlacement(normal(saved));
  }, [savedKey]);

  // Saves the current placement now, or after a pause for gestures that arrive as many small events.
  function commit(notice?: string) {
    clearTimeout(pending.current);
    pending.current = undefined;
    setActive(false);
    // The App compares with the project when the edit applies; an unchanged crop saves nothing.
    return save(latest.current, notice);
  }
  function commitSoon() {
    setActive(true);
    clearTimeout(pending.current);
    pending.current = setTimeout(() => commit(), 450);
  }
  function finish() {
    // A drag can leave the embedded browser before it delivers pointerup.
    // Commit the visible placement before Done or an outside click unmounts it.
    if (drag.current) pointerUp();
    else if (pending.current) commit();
    close();
  }
  async function finishNow() {
    if (settling) { close(); return; }
    // An idle finish saves nothing: the placement on show is the saved one, and a save a quiet reload would refuse
    // would read as a failure although nothing was lost.
    const changed = JSON.stringify(latest.current) !== savedKey;
    const saving = drag.current ? pointerUp() : pending.current ? commit() : changed ? save(latest.current) : undefined;
    if ((await saving) === false) throw new Error('The crop could not be saved.');
    close();
  }
  const finishLatest = useRef(finishNow);
  finishLatest.current = finishNow;
  useEffect(() => {
    if (!finishRef) return;
    const finish = () => finishLatest.current();
    finishRef.current = finish;
    return () => { if (finishRef.current === finish) finishRef.current = null; };
  }, [finishRef]);
  useEffect(() => () => clearTimeout(pending.current), []);

  const crop = getCrop(photo, placement, aspect);
  const width = frame.width / crop.width;
  const height = frame.height / crop.height;
  const left = frame.x - crop.x * width;
  const top = frame.y - crop.y * height;
  const ppi = inchesPerPixel ? photo.width * crop.width / (frame.width * inchesPerPixel) : undefined;

  // Moves the view so the photo point (u, v) sits at stage point (x, y) at the given zoom, then clamps it.
  function place(zoom: number, u: number, v: number, x: number, y: number) {
    const z = Math.min(maxZoom, Math.max(1, zoom));
    const base = getCrop(photo, { ...centered, zoom: z }, aspect);
    const w = frame.width / base.width;
    const h = frame.height / base.height;
    const cropX = (frame.x - (x - u * w)) / w;
    const cropY = (frame.y - (y - v * h)) / h;
    const next = placementOf(getCrop(photo, { centerX: cropX + base.width / 2, centerY: cropY + base.height / 2, zoom: z }, aspect), z);
    latest.current = next;
    setPlacement(next);
  }
  // Zooms by `factor` around a stage point, keeping the photo point under it in place.
  function zoomAround(factor: number, x = frame.x + frame.width / 2, y = frame.y + frame.height / 2) {
    place(latest.current.zoom * factor, (x - left) / width, (y - top) / height, x, y);
  }

  function pointerDown(event: ReactPointerEvent<HTMLDivElement>) {
    // The stage underneath would start moving the photo to another box.
    event.stopPropagation();
    if (settling || event.button !== 0) return;
    event.preventDefault();
    event.currentTarget.setPointerCapture(event.pointerId);
    clearTimeout(pending.current);
    pending.current = undefined;
    drag.current = { x: event.clientX, y: event.clientY, start: latest.current };
    setActive(true);
  }
  function pointerMove(event: ReactPointerEvent<HTMLDivElement>) {
    const start = drag.current;
    if (!start) return;
    const from = getCrop(photo, start.start, aspect);
    const w = frame.width / from.width;
    const h = frame.height / from.height;
    const centerX = start.start.centerX - (event.clientX - start.x) / w;
    const centerY = start.start.centerY - (event.clientY - start.y) / h;
    const next = placementOf(getCrop(photo, { centerX, centerY, zoom: start.start.zoom }, aspect), start.start.zoom);
    latest.current = next;
    setPlacement(next);
  }
  function pointerUp() {
    if (!drag.current) return;
    drag.current = undefined;
    return commit();
  }

  // Trackpad pinch arrives as a wheel event with ctrlKey set (so does ctrl-scrolling with a mouse); it zooms around
  // the pointer. Other wheel events scroll the book as usual.
  const wheel = useEffectEvent((event: WheelEvent) => {
    if (settling || !event.ctrlKey) return;
    event.preventDefault();
    const bounds = window_.current!.offsetParent!.getBoundingClientRect();
    zoomAround(Math.exp(-event.deltaY * 0.01), event.clientX - bounds.left, event.clientY - bounds.top);
    commitSoon();
  });
  useEffect(() => {
    const element = window_.current;
    if (!element) return;
    const listener = (event: WheelEvent) => wheel(event);
    element.addEventListener('wheel', listener, { passive: false });
    return () => element.removeEventListener('wheel', listener);
  }, []);

  // Escape and Enter deselect the photo, as Done does: every gesture is already saved as its own Undo step, so there is nothing for Escape to discard.
  const keys = useEffectEvent((event: KeyboardEvent) => {
    if (settling || event.defaultPrevented || composingKey(event)) return;
    if ((event.target as HTMLElement).closest?.('button, input, select, textarea, a[href], [contenteditable]')) return;
    if ((event.key === 'Backspace' || event.key === 'Delete') && remove && !event.metaKey && !event.ctrlKey && !event.altKey && !event.shiftKey) {
      // A crop change still waiting to be saved is dropped rather than saved first: the removal is one Undo step, and
      // undoing it brings back the crop the box had.
      clearTimeout(pending.current);
      pending.current = undefined;
      event.preventDefault();
      event.stopPropagation();
      remove();
      return;
    }
    const step = event.shiftKey ? 0.05 : 0.01;
    // With Command, Control or Option these keys are not the photo's: ⌘+ and ⌘− zoom the canvas from the View menu,
    // which only sees a key this handler leaves alone. Shift is the larger nudge.
    const plain = !event.metaKey && !event.ctrlKey && !event.altKey;
    const nudge = plain ? { ArrowLeft: [-step, 0], ArrowRight: [step, 0], ArrowUp: [0, -step], ArrowDown: [0, step] }[event.key] : undefined;
    if (event.key === 'Escape' || event.key === 'Enter') finish();
    // Option is allowed: German and Swiss layouts, among others, type the brackets with it.
    else if (turn && (event.key === '[' || event.key === ']') && !event.metaKey && !event.ctrlKey) {
      // A pending gesture saves first, so the turn applies to the crop on screen and is its own Undo step.
      if (drag.current) pointerUp();
      else if (pending.current) commit();
      turn(event.key === '[' ? 'left' : 'right');
    }
    else if (plain && (event.key === '+' || event.key === '=')) {
      zoomAround(1.1);
      commitSoon();
    } else if (plain && event.key === '-') {
      zoomAround(1 / 1.1);
      commitSoon();
    } else if (nudge) {
      const current = latest.current;
      const now = getCrop(photo, current, aspect);
      const next = placementOf(getCrop(photo, { ...current, centerX: current.centerX + nudge[0] * now.width,
        centerY: current.centerY + nudge[1] * now.height }, aspect), current.zoom);
      latest.current = next;
      setPlacement(next);
      commitSoon();
    } else return;
    event.preventDefault();
    event.stopPropagation();
  });
  // Pressing anywhere else on the page deselects it; what was pressed then handles the click.
  const outside = useEffectEvent((event: PointerEvent) => {
    const target = event.target as Node;
    if (settling || window_.current?.contains(target)) return;
    finish();
  });
  useEffect(() => {
    const key = (event: KeyboardEvent) => keys(event);
    const down = (event: PointerEvent) => outside(event);
    window.addEventListener('keydown', key, true);
    document.addEventListener('pointerdown', down, true);
    return () => {
      window.removeEventListener('keydown', key, true);
      document.removeEventListener('pointerdown', down, true);
    };
  }, []);

  const image = { width, height };
  // The placement the book frame draws for a custom box: the current one while selected, none once closed.
  const placementKey = JSON.stringify(placement);
  useEffect(() => { if (custom) preview?.(placement); }, [custom, placementKey]);
  useEffect(() => () => preview?.(undefined), []);
  // The faded photo around a custom box leaves the frame clear, so the template's artwork shows unchanged inside it.
  const hole = custom ? { clipPath: `path(evenodd, 'M0 0H${width}V${height}H0Z M${frame.x - left} ${frame.y - top}h${frame.width}v${frame.height}h${-frame.width}Z')` } : {};
  // The app's bar acts through the same handlers as the keys and gestures.
  useEditBar(settling ? undefined : {
    kind: 'crop', label, zoom: Math.round(placement.zoom * 1000) / 1000, minZoom: 1, maxZoom,
    centerX: Math.round(placement.centerX * 1000) / 1000, centerY: Math.round(placement.centerY * 1000) / 1000,
    ppi: ppi === undefined ? null : Math.round(ppi), resolutionStatus: ppi === undefined || !resolution || ppi >= resolution.target ? 'ok' : ppi < resolution.min ? 'low' : 'warn',
    canReset: JSON.stringify(placement) !== JSON.stringify(normal(centered)), canTurn: !!turn, canRemove: !!remove,
    frame: { x: Math.round(frame.x), y: Math.round(frame.y), width: Math.round(frame.width), height: Math.round(frame.height) },
    spread: identity.spread, ...(identity.page ? { page: identity.page } : {}), box: identity.box, attached: identity.attached,
  }, (action) => {
    switch (action.name) {
      case 'zoom':
        if (!Number.isFinite(action.value)) return false;
        zoomAround(Math.min(maxZoom, Math.max(1, action.value)) / latest.current.zoom);
        if (action.final) commit(); else commitSoon();
        return true;
      case 'zoomStep': {
        if (!Number.isFinite(action.factor) || action.factor <= 0) return false;
        const bounds = window_.current?.offsetParent?.getBoundingClientRect();
        zoomAround(action.factor, bounds && action.x - bounds.left, bounds && action.y - bounds.top);
        commitSoon();
        return true;
      }
      case 'reset':
        latest.current = normal(centered);
        setPlacement(latest.current);
        commit('Crop reset');
        return true;
      case 'turn':
        if (!turn) return false;
        if (drag.current) pointerUp();
        else if (pending.current) commit();
        turn(action.by);
        return true;
      case 'place': {
        const value = (key: 'centerX' | 'centerY' | 'zoom') => { const next = action[key]; return next !== undefined && Number.isFinite(next) ? next : latest.current[key]; };
        latest.current = normal({ centerX: value('centerX'), centerY: value('centerY'), zoom: Math.min(maxZoom, Math.max(1, value('zoom'))) });
        setPlacement(latest.current);
        commit('Crop updated');
        return true;
      }
      case 'remove':
        if (!remove) return false;
        clearTimeout(pending.current);
        pending.current = undefined;
        remove();
        return true;
      case 'done':
        finish();
        return true;
      default: return false;
    }
  });
  return <div className={'crop-editor' + (settling ? ' settling' : '') + (active ? ' active' : '')}
    onClick={(event) => event.stopPropagation()} onDoubleClick={(event) => event.stopPropagation()}>
    {!settling && <img className="crop-ghost" src={src} alt="" draggable={false} style={{ left, top, ...image, ...hole }} />}
    <div ref={window_} className={'crop-window' + (custom ? ' custom' : '')} style={{ left: frame.x, top: frame.y, width: frame.width, height: frame.height }}
      onPointerDown={pointerDown} onPointerMove={pointerMove} onPointerUp={pointerUp} onPointerCancel={pointerUp} onLostPointerCapture={pointerUp}>
      {!custom && <img src={src} alt="" draggable={false} style={{ left: left - frame.x, top: top - frame.y, ...image }} />}
    </div>
  </div>;
}
