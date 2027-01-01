// Dragging what is in a box to another box of the sheet, with the pointer: what is under way follows it as a small
// picture, and where it would land is outlined. The app is told what is carried (event `carrying`): it takes the drag
// over where it leaves the page, and ends the page's own by letting go far outside, which lands nowhere.
import { useEffect, useEffectEvent, useRef, useState } from 'react';
import type { BookGeometry, Rect } from '../../../src/book-geometry';
import type { PageSide } from '../../../src/project';
import { dropSet } from '../../../src/source-placement';
import { sourceTitle } from '../../../src/source-items';
import type { BoxPlace } from './actions';
import type { EditQueue } from './edits';
import { dropAt } from './geometry';
import type { Located } from './geometry';
import type { SheetHost } from './host';
import { moveEdit } from './moves';
import type { MoveTarget } from './moves';
import { declarationOf, sourceOf, stateOf, templateOf } from './view';
import type { BoxAt, SheetView } from './view';

type Point = { clientX: number; clientY: number };
/** How far the pointer goes before a press is a drag. */
const slack = 6;

export function useMove({ host, queue, view, pointerAt, select }: {
  host: Pick<SheetHost, 'edits'>; queue: EditQueue; view: SheetView; pointerAt: (event: Point) => { x: number; y: number }; select: (spread: string, page?: PageSide) => void;
}) {
  const pressed = useRef<BoxPlace & { from: Point }>(undefined);
  /** A drag has just ended: the click that follows is of it. */
  const ended = useRef(false);
  const [moving, setMoving] = useState<{ kind: 'photo' | 'text'; source: string; x: number; y: number; over?: Rect }>();

  /** The photo set of the layout that a set or an item of it (`target`) stands for, with what it holds at most. */
  function setAt({ spread, page }: Omit<BoxAt, 'box'>, target: string) {
    const state = stateOf(view, spread, page), layout = state && templateOf(view, spread)?.spreads[state.definition];
    const set = layout && dropSet(layout, state, target), declared = set === undefined ? undefined : layout?.boxes[set];
    return set !== undefined && declared?.type === 'photoSet' ? { set, label: declared.label ?? set, max: declared.max ?? 0 } : undefined;
  }
  /** Where it would land; nowhere on its own box. */
  function landing(from: BoxPlace, event: Point): { rect: BookGeometry['boxes'][number] | NonNullable<Located['setTarget']>; to: MoveTarget } | undefined {
    const { box, setTarget } = dropAt(view.geometry, pointerAt(event), from.kind);
    if (setTarget) {
      const at = { spread: setTarget.spread, ...(setTarget.page ? { page: setTarget.page } : {}) }, full = setAt(at, setTarget.set);
      return { rect: setTarget, to: { ...at, set: setTarget.set, label: full?.label ?? setTarget.set, ...(full ? { full } : {}) } };
    }
    if (!box || (box.spread === from.spread && box.page === from.page && box.id === from.box)) return undefined;
    const at: BoxAt = { spread: box.spread, ...(box.page ? { page: box.page } : {}), box: box.id }, full = setAt(at, box.id), held = sourceOf(view, at);
    return { rect: box, to: { ...at, label: declarationOf(view, at)?.label ?? box.id, ...(held?.kind === from.kind ? { held: held.id } : {}), ...(full ? { full } : {}) } };
  }

  const move = useEffectEvent((event: PointerEvent) => {
    const start = pressed.current;
    if (!start || !view.interactive) return;
    if (!moving) {
      if (Math.hypot(event.clientX - start.from.clientX, event.clientY - start.from.clientY) < slack) return;
      const { kind, source, spread, page, box } = start;
      host.edits.carrying({ kind, source, spread, page, box });
    }
    setMoving({ kind: start.kind, source: start.source, x: event.clientX, y: event.clientY, over: landing(start, event)?.rect });
  });
  const stop = useEffectEvent(() => {
    pressed.current = undefined;
    if (!moving) return;
    setMoving(undefined);
    host.edits.carrying();
  });
  const drop = useEffectEvent((event: PointerEvent) => {
    const from = pressed.current, isDrag = !!moving, { summary } = view.facts;
    stop();
    if (!from || !isDrag) return;
    ended.current = true;
    setTimeout(() => { ended.current = false; });
    const to = view.interactive ? landing(from, event)?.to : undefined;
    if (!to || !summary) return;
    const held = 'box' in to ? to.held : undefined;
    const names = { moved: sourceTitle(summary, from.kind, from.source), ...(held === undefined ? {} : { held: sourceTitle(summary, from.kind, held) }) };
    // The page that is selected follows what the app carried out.
    void queue.run(moveEdit(from, to, names, !!setAt(from, from.box))).then((applied) => { if (applied) select(to.spread, to.page); });
  });
  useEffect(() => {
    const [onMove, onUp, onCancel] = [(event: PointerEvent) => move(event), (event: PointerEvent) => drop(event), () => stop()];
    window.addEventListener('pointermove', onMove);
    window.addEventListener('pointerup', onUp);
    window.addEventListener('pointercancel', onCancel);
    return () => {
      window.removeEventListener('pointermove', onMove);
      window.removeEventListener('pointerup', onUp);
      window.removeEventListener('pointercancel', onCancel);
    };
  }, []);

  return {
    moving,
    /** The click that is only the end of a drag. */
    isEnd: () => ended.current,
    /** A press on a photo, or on a box of text while no editor has the pointer, may be the start of a drag. */
    press(event: Point & { button: number }, { top }: Located, isEditing: boolean) {
      pressed.current = undefined;
      if (event.button !== 0 || !top || top.type === 'element') return;
      const at: BoxAt = { spread: top.spread, ...(top.page ? { page: top.page } : {}), box: top.id };
      const source = sourceOf(view, at), layout = stateOf(view, at.spread, at.page)?.definition;
      const kind = top.type === 'photo' ? 'photo' as const : 'text' as const;
      if (source?.kind !== kind || layout === undefined || (kind === 'text' && isEditing)) return;
      pressed.current = { ...at, layout, kind, source: source.id, from: { clientX: event.clientX, clientY: event.clientY } };
    },
  };
}
export type Move = ReturnType<typeof useMove>;
