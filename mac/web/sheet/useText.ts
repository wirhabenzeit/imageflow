// The text of the sheet that is being typed: a node the template marked with a text parameter, or a photo's caption
// (src/InlineTextEditor.tsx). The editor holds what it opened with. A change of the book that leaves its field alone
// does not disturb it, and one of the field itself pauses it, with what was typed kept.
import { useCallback, useEffect, useRef, useState } from 'react';
import type { InlineEditing } from '../../../src/BookFrame';
import type { EditOperations, TemplateInfo } from '../../../src/desktop';
import { resolveTarget, targetAnchor, targetKey } from '../../../src/edit-targets';
import type { TargetAnchor } from '../../../src/edit-targets';
import { readEdit, resolveEditPath } from '../../../src/editing';
import type { EmbeddedFinishRef } from '../../../src/embedded-editor';
import { scopeSpread } from '../../../src/project';
import type { Project, SpreadState } from '../../../src/project';
import { fieldEdit, storedValue } from './actions';
import type { EditQueue } from './edits';
import { hasSheet, sheetOf } from './facts';
import { templateOf } from './view';
import type { SheetView, Target } from './view';

type Context = { project: Project; spread: SpreadState; template: TemplateInfo; target: Target };
/** `session` names one opening of the editor: it stays while the node it is on is renamed (`key`). */
type Open = { session: number; key: string; held: Context; stored: unknown };

const fieldOf = ({ spread, template, target }: Context) => {
  const state = scopeSpread(spread, target.page);
  return target.edits.length ? resolveEditPath(template, state?.definition ?? '', target.edits[0], target.page, state) : undefined;
};
/** What the editor is about: the field as the template declares it with its value, or the photo whose caption it is. */
function subject(context: Context) {
  const state = scopeSpread(context.spread, context.target.page), field = fieldOf(context);
  return JSON.stringify([context.spread.split, state?.definition, field, field && readEdit(context.project, context.spread, field),
    context.target.caption !== undefined && state?.boxes[context.target.caption]?.photo]);
}

export function useText(view: SheetView, queue: EditQueue) {
  const [open, setOpen] = useState<Open>();
  const [showing, setShowing] = useState(false);
  /** The height of what is typed, which can be more than the text had when the sheet was drawn. */
  const [height, setHeight] = useState(0);
  const finishRef: EmbeddedFinishRef = useRef<(() => Promise<void>) | null>(null);
  const sessions = useRef(0);
  // The same function at every render: an editor that saved closes once, and then does what the click was that closed it.
  const close = useCallback(() => setOpen(undefined), []);
  const { summary } = view.facts;

  /** The node as it is drawn now. It is found by where it was, since a drawing can count its field's nodes anew. */
  const anchor = useRef<{ session: number; at: TargetAnchor }>(undefined);
  const spread = open?.held.spread.id;
  const sheet = open && view.geometry?.sheets.find((rect) => rect.spread === spread);
  const target = open && view.geometry && resolveTarget(view.geometry.targets, open.key,
    anchor.current?.session === open.session ? anchor.current.at : undefined, sheet) as Target | undefined;
  const key = target ? targetKey(target) : open?.key;
  useEffect(() => {
    if (!open) anchor.current = undefined;
    else if (target && sheet) anchor.current = { session: open.session, at: targetAnchor(target, sheet) };
    if (key !== undefined) setOpen((now) => now && now.session === open?.session && now.key !== key ? { ...now, key } : now);
  }, [open, target, sheet, key]);
  // A sheet that left the book, by an Undo in the app, takes its editor along; what was typed is backed up.
  const isGone = !!spread && !hasSheet(view.facts, spread);
  useEffect(() => { if (isGone) setOpen(undefined); }, [isGone]);

  const contextOf = (at: Target): Context | undefined => {
    const state = sheetOf(view.facts, at.spread), template = templateOf(view, at.spread);
    return summary && state && template ? { project: summary.project, spread: state, template, target: at } : undefined;
  };
  const live = target && contextOf(target);
  const isSame = !!open && !!live && subject(live) === subject(open.held);
  const { x, y, width, height: high } = target ?? open?.held.target ?? { x: 0, y: 0, width: 0, height: 0 };
  /** The node the editor opened on, where it is now. */
  const placed: Target | undefined = open && { ...(isSame && view.interactive ? live.target : open.held.target), x, y, width, height: high };
  const hidden: InlineEditing | undefined = placed && showing
    ? { spread: placed.spread, page: placed.page, edits: placed.edits.join(' '), occurrence: placed.occurrence } : undefined;

  return {
    /** What the open editor is given; undefined while there is none. */
    shown: open && placed && summary ? { session: open.session, target: placed, project: summary.project,
      // Without its sheet the editor finds its layout changed, and says so.
      spread: sheetOf(view.facts, placed.spread) ?? { ...open.held.spread, definition: '' }, template: templateOf(view, placed.spread) ?? open.held.template,
      blocked: isSame ? undefined : view.interactive ? 'This field changed while you were editing. Close it and open the field again to continue.'
        : 'Editing is paused while the preview is out of date.' } : undefined,
    key, hidden, finishRef, setShowing, setHeight,
    /** The place of the text on the sheet, for its outline: as high as what is typed. */
    place: placed && { ...placed, height: Math.max(high, showing ? height : 0) },
    start(at: Target) {
      const held = contextOf(at);
      if (!held) return;
      const field = fieldOf(held);
      setHeight(0);
      setOpen({ session: ++sessions.current, key: targetKey(at), held, stored: field && storedValue(held.project, held.spread, field) });
    },
    close,
    /** Saves what was typed, as the editor says it: over the value it opened with. */
    save(operations: EditOperations | undefined, label = 'Text updated'): Promise<boolean> {
      if (!open || !operations || typeof operations === 'function') return Promise.resolve(false);
      if ('caption' in operations) return queue.run({ label, caption: operations.caption });
      const { spread: state, target: { page } } = open.held, field = fieldOf(open.held), layout = scopeSpread(state, page)?.definition;
      if (!field || layout === undefined) return Promise.resolve(false);
      return queue.run(fieldEdit({ spread: state.id, ...(page ? { page } : {}), layout }, operations, field.path, open.stored, label));
    },
  };
}
export type Text = ReturnType<typeof useText>;
