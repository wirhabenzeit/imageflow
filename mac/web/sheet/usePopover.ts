// The editor of a node with parameters, or of a box or element (src/EditPopover.tsx). The app draws it as a bar, but for
// a photo box, whose photo is chosen in it on the page.
import { useCallback, useEffect, useRef, useState } from 'react';
import type { EditOperations } from '../../../src/desktop';
import type { EmbeddedFinishRef } from '../../../src/embedded-editor';
import { targetKey } from '../../../src/edit-targets';
import type { BoxOperation } from '../../../src/BoxContent';
import type { Placement } from '../../../src/spread';
import { boxEdit } from './actions';
import type { Place, SheetEdit } from './actions';
import type { EditQueue } from './edits';
import { ownerTarget } from './owner';
import type { Owner } from './owner';
import { createParameterSaves } from './parameters';
import { useNode } from './useNode';
import { sourceOf, stateOf, templateOf } from './view';
import type { SheetView, Target } from './view';
import { sheetOf } from './facts';

/** `caption`: opened to type the caption of the box's photo. */
type Open = { session: number; spread: string; key: string; owner?: Owner; caption?: boolean };

/** What the open popover is about, as the book is and as the sheet is drawn. */
function shownOf(view: SheetView, open: Open, target: Target | undefined) {
  const { summary } = view.facts, sheet = sheetOf(view.facts, open.spread), template = templateOf(view, open.spread);
  const state = target && stateOf(view, open.spread, target.page);
  return summary && sheet && template && target && state ? { open, target, summary, sheet, template, state } : undefined;
}
export type ShownPopover = NonNullable<ReturnType<typeof shownOf>>;

export function usePopover(view: SheetView, queue: EditQueue) {
  const [open, setOpen] = useState<Open>();
  const sessions = useRef(0);
  const finishRef: EmbeddedFinishRef = useRef<(() => Promise<void>) | null>(null);
  const [save] = useState(() => createParameterSaves(queue.run));
  // The same function at every render: the popover closes on a press outside, which it listens to anew with another.
  const close = useCallback(() => setOpen(undefined), []);
  const node = useNode(view, open?.owner ? undefined : open);
  const target = open?.owner ? ownerTarget(view, open.spread, open.owner) : node.target;
  const shown = open && shownOf(view, open, target);
  // A node that the sheet no longer has, in another layout say, or after an Undo in the app, takes its editor along.
  const isGone = !!open && (open.spread !== view.spread || (view.interactive && !shown));
  useEffect(() => { if (isGone) setOpen(undefined); }, [isGone]);

  const placeOf = ({ open: { spread }, target: { page }, state }: ShownPopover): Place => ({ spread, ...(page ? { page } : {}), layout: state.definition });
  function runInBox(label: string, operation: ReturnType<BoxOperation>): void {
    const owner = open?.owner;
    if (!shown || !owner || owner.type === 'element' || !operation) return;
    const at = placeOf(shown), kind = owner.type === 'photo' ? 'photo' as const : 'text' as const;
    const edit: SheetEdit = boxEdit({ ...at, box: owner.id, kind, source: sourceOf(view, { ...at, box: owner.id })?.id }, label, operation);
    void queue.run(edit);
  }
  return {
    shown, close, finishRef,
    /** The key of the node it is on, for its outline and for Tab. */
    key: open?.owner ? undefined : node.key,
    /** For a marked node. */
    start: (at: Target) => setOpen({ session: ++sessions.current, spread: at.spread, key: targetKey(at) }),
    /** For a box or element. */
    startOwner: (spread: string, owner: Owner, caption = false) => setOpen({ session: ++sessions.current, spread, key: '', owner, ...(caption ? { caption } : {}) }),
    /** Saves values, as the popover says them. */
    save(operations: EditOperations | undefined, label = 'Settings updated'): Promise<boolean> {
      if (!shown || !Array.isArray(operations)) return Promise.resolve(false);
      return save({ at: placeOf(shown), project: shown.summary.project, sheet: shown.sheet, operations, label });
    },
    /** What was done with the photo or text of the box. */
    changeBox: (label: string, operation: BoxOperation) => runInBox(label, shown && operation(shown.state)),
    setCrop: ({ centerX, centerY, zoom }: Placement, label: string) => runInBox(label, { op: 'set_crop', centerX, centerY, zoom }),
  };
}
export type Popover = ReturnType<typeof usePopover>;
