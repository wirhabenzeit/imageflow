// The bar of an open editor, which the app draws below its canvas (mac/Sources/UI/EditBarContentView.swift). An editor says what its bar shows, and does what the
// user does in it. mac/web/sheet/editBar.ts carries the two over the page's channel.
import { useEffect, useRef } from 'react';
import { editBarSignature, resolveEditBarAction } from './edit-bar';
import type { EditBar, EditBarAction } from './edit-bar';
import type { EditBarReport, PageAsks } from './page-protocol';

/** What the user does in the bar, as the app sends it. */
export type BarAction = PageAsks['editBarAction']['params']['action'];
/** What an editor says of its bar. */
export type BarState = Omit<EditBarReport, 'version'> & { kind: 'crop' | 'text' | 'element' | 'popover' };
/** `run` does one of a bar's actions; false: the editor does not take it now. */
export type EditBarHost = { publish(state: BarState, run: (action: BarAction) => boolean): void; retract(run: (action: BarAction) => boolean): void };
export const editBarHost = () => (window as unknown as { __imageflowEditBar?: EditBarHost }).__imageflowEditBar;

/** Says what the bar of this editor shows for as long as the editor is there; undefined while it has none. */
export function useEditBar(state: BarState | undefined, run: (action: BarAction) => boolean) {
  const latest = useRef(run);
  latest.current = run;
  const key = JSON.stringify(state ?? null);
  useEffect(() => {
    const host = editBarHost();
    if (!host || !state) return;
    const run = (action: BarAction) => latest.current(action);
    host.publish(state, run);
    return () => host.retract(run);
  }, [key]);
}

// Revisions are counted over all bars: a box or field of the same name opened later never has a closed bar's revision.
let revisions = 0;
/**
 * The bar with the revision it has now: a new one when its items, their targets, its menus' options or what is enabled
 * change (`editBarSignature`). Builders are given revision 0.
 */
export function useBarRevision(bar: EditBar): EditBar {
  const last = useRef({ signature: '', revision: 0 });
  const signature = editBarSignature(bar);
  if (signature !== last.current.signature) last.current = { signature, revision: ++revisions };
  return { ...bar, revision: last.current.revision };
}

/**
 * The bar of an element or a popover, which the app draws from its description (ADR 0017). `item` comes with the action's item, revision and value; `done` is of
 * whatever the bar is by then, after what was entered just before it. `cancel` is Escape in one of the app's own fields.
 */
export function useDescribedBar(bar: EditBar | undefined, onAction: (action: EditBarAction) => void, cancel: () => void) {
  const kind = bar?.owner.kind;
  useEditBar(bar && (kind === 'element' || kind === 'popover') ? { kind, label: bar.label, bar } : undefined, (action) => {
    if (!bar) return false;
    if (action.name === 'item') onAction({ owner: bar.owner, revision: action.revision, itemId: action.item, ...('value' in action ? { value: action.value } : {}) });
    else if (action.name === 'done') onAction({ owner: bar.owner, revision: bar.revision, itemId: 'done' });
    else if (action.name === 'cancel') cancel();
    else return false;
    return true;
  });
}
export { resolveEditBarAction };
