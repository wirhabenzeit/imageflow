// The photo that is selected on the sheet, whose crop drags, pinches and keys change (src/CropEditor.tsx). Every
// gesture is an edit of its own, asked of the app as it ends. When the selection ends, its overlay stays (`leaving`)
// until the edits are answered and the sheet is drawn as the book then is, so the old crop does not show in between.
import { useEffect, useRef, useState } from 'react';
import type { CropPreview, EmptiedBox } from '../../../src/BookFrame';
import type { EmbeddedFinishRef } from '../../../src/embedded-editor';
import { orientedSize, placementIn } from '../../../src/spread';
import type { Placement, Turn } from '../../../src/spread';
import { clearEdit, cropEdit, resetCropEdit, turnEdit } from './actions';
import type { BoxPlace, SheetEdit } from './actions';
import type { EditQueue } from './edits';
import { declarationOf, stateOf } from './view';
import type { BoxAt, SheetView } from './view';

/** How long the overlay of a selection that ended waits for the sheet at most, when it is never drawn say. */
const leavingMs = 4000;
type Open = BoxAt & { layout: string; leaving?: boolean;
  /** Edit Caption… was asked for; another number asks again. */
  caption?: number };

/** Why a photo cannot be selected to crop it, for the user; nothing where it can be. */
export function cropBlocked(view: SheetView, { spread, page, box }: BoxAt): string | undefined {
  if (!view.interactive) return 'The book preview is updating.';
  const photo = stateOf(view, spread, page)?.boxes[box]?.photo, { summary } = view.facts;
  if (!photo || !summary?.photos[photo] || !summary.photoSizes[photo]) return 'Add a photo to this box first.';
  const frame = view.geometry?.boxes.find((rect) => rect.spread === spread && rect.page === page && rect.id === box);
  if (!frame) return 'The book is still rendering.';
  return frame.upright ? undefined : 'The template rotates or mirrors this frame; use its crop values.';
}

/** What the open crop editor shows: the frame as it is drawn, the photo and its crop as the book has them. */
function cropOf(view: SheetView, open: Open) {
  const { summary } = view.facts;
  const state = stateOf(view, open.spread, open.page), held = state?.boxes[open.box], photo = held?.photo;
  const frame = view.geometry?.boxes.find((rect) => rect.spread === open.spread && rect.page === open.page && rect.id === open.box);
  const sheet = view.geometry?.sheets.find((rect) => rect.spread === open.spread);
  const size = photo ? summary?.photoSizes[photo] : undefined;
  if (!summary || !photo || !size || !frame || !sheet || state?.definition !== open.layout) return undefined;
  return { summary, held, photo, frame, sheet, size: orientedSize(size, held), placement: placementIn(held, open.layout),
    label: declarationOf(view, open)?.label ?? open.box };
}
export type ShownCrop = NonNullable<ReturnType<typeof cropOf>> & { open: Open };

export function useCrop(view: SheetView, queue: EditQueue) {
  const [open, setOpen] = useState<Open>();
  const [preview, setPreview] = useState<CropPreview>();
  /** A photo taken out of its box: the sheet on show empties the box at once, before it is drawn anew. */
  const [emptied, setEmptied] = useState<EmptiedBox>();
  const finishRef: EmbeddedFinishRef = useRef<(() => Promise<void>) | null>(null);
  const asked = useRef(0);
  /** The edits of the selection that the app has not answered. The count is state too, since the overlay waits for it. */
  const under = useRef(0);
  const [, setUnder] = useState(0);
  const run = (edit: SheetEdit) => {
    setUnder(++under.current);
    return queue.run(edit).finally(() => setUnder(--under.current));
  };

  const crop = open && cropOf(view, open);
  const at: BoxPlace | undefined = open && crop && { spread: open.spread, ...(open.page ? { page: open.page } : {}), layout: open.layout,
    box: open.box, kind: 'photo', source: crop.photo };
  // The selection is of a photo in a layout: it ends when the box, its photo, the layout or the sheet is no longer there.
  const state = open && stateOf(view, open.spread, open.page);
  const isGone = !!open && (open.spread !== view.spread || state?.definition !== open.layout || !state.boxes[open.box]?.photo);
  const settled = !under.current && view.interactive;
  useEffect(() => { if (isGone || (open?.leaving && settled)) setOpen(undefined); }, [isGone, open, settled]);
  useEffect(() => {
    if (!open?.leaving) return undefined;
    const timer = setTimeout(() => setOpen(undefined), leavingMs);
    return () => clearTimeout(timer);
  }, [open?.leaving]);

  /** Empties the box, on the sheet at once. If the app refuses, the photo shows again. */
  function empty(from: BoxPlace, name: string) {
    const base = view.facts.summary?.id;
    if (!base) return;
    const box: EmptiedBox = { base, spread: from.spread, box: from.box, ...(from.page ? { page: from.page } : {}) };
    setEmptied(box);
    void queue.run(clearEdit(from, name)).then((applied) => setEmptied((now) => now !== box ? now : applied ? { ...box, saved: true } : undefined));
  }

  return {
    /** The open editor's photo; undefined where there is none, or it is not drawn. */
    shown: open && crop && { ...crop, open } as ShownCrop | undefined,
    /** Selected, and not on its way out. */
    active: open && !open.leaving ? open : undefined,
    /** Its overlay is on the sheet. */
    isOpen: !!open,
    preview, emptied, finishRef, empty,
    setPreview: (placement: Placement | undefined) =>
      setPreview(placement && open && { spread: open.spread, box: open.box, page: open.page, placement }),
    /** Selects the photo of a box; with `caption`, to type its caption. Answers why it cannot, if so. */
    start(box: BoxAt, caption = false): string | undefined {
      const blocked = cropBlocked(view, box), layout = stateOf(view, box.spread, box.page)?.definition;
      if (blocked || !layout) return blocked ?? 'The book is still rendering.';
      setOpen({ ...box, layout, ...(caption ? { caption: ++asked.current } : {}) });
      return undefined;
    },
    askCaption: () => setOpen((now) => now && { ...now, caption: ++asked.current }),
    /** Ends the selection, as Done does, once what it saved is on the sheet. */
    close: () => setOpen((now) => now && (under.current || !view.interactive ? { ...now, leaving: true } : undefined)),
    /** Ends it at once, for an editor that opens in its place. */
    drop: () => setOpen(undefined),
    save(placement: Placement, label?: string): Promise<boolean> {
      if (!at || !crop || open.leaving) return Promise.resolve(false);
      return run(label === 'Crop reset' ? resetCropEdit(at) : cropEdit(at, placement, crop.size, crop.frame.width / crop.frame.height, label));
    },
    turn(by: Turn) {
      if (!at) return;
      // The editor of the turned photo is another one, which does not open the caption that was asked for before.
      setOpen((now) => now && { ...now, caption: undefined });
      void run(turnEdit(at, by));
    },
    remove() {
      if (!at || !crop || open.leaving) return;
      empty(at, crop.label);
      setOpen(undefined);
    },
  };
}
export type Crop = ReturnType<typeof useCrop>;
