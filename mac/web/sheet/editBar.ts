// The bar of the editor that is open on the sheet. The app draws it below its canvas: an editor says what its bar
// shows, the app hears of it as the event `editBar`, and what the user does there comes back as an action
// (`editBarAction`). The editors find it as `window.__imageflowEditBar` (`editBarHost` of src/edit-bar-host.ts), which
// is also what the checks read the open editor's state from (`getState`).
import type { BarAction, BarState, EditBarHost } from '../../../src/edit-bar-host';
import type { PageChannel } from '../../../src/page-channel';
import type { EditBarReport } from '../../../src/page-protocol';

type Run = (action: BarAction) => boolean;
/** The editor whose bar shows, of those that are open: one that is typed in comes before the box around it. */
const order = ['text', 'crop', 'element', 'popover'] as const;

export type SheetEditBar = EditBarHost & {
  getState(): EditBarReport;
  /** `ok`: an editor is open and took the action. */
  action(action: BarAction): { ok: boolean };
};

export function createEditBar(channel: Pick<PageChannel, 'event'>): SheetEditBar {
  const sources = new Map<BarState['kind'], { state: BarState; run: Run }>();
  let version = 0, telling = false;
  const current = () => order.map((kind) => sources.get(kind)).find(Boolean);
  const getState = (): EditBarReport => ({ version, ...(current()?.state ?? { kind: 'none' }) });
  const tell = () => {
    version++;
    if (telling) return;
    telling = true;
    // An editor that changes its state retracts the old one and publishes the new one in one go (a React effect): the
    // app hears of the two together, or its bar would go and come back with every keystroke.
    queueMicrotask(() => {
      telling = false;
      channel.event('editBar', getState());
    });
  };
  return {
    getState,
    action(action) {
      try { return { ok: !!current()?.run(action) }; } catch { return { ok: false }; }
    },
    publish(state, run) {
      const before = sources.get(state.kind);
      if (before && before.run === run && JSON.stringify(before.state) === JSON.stringify(state)) return;
      sources.set(state.kind, { state, run });
      tell();
    },
    retract(run) {
      for (const [kind, source] of sources) {
        if (source.run !== run) continue;
        sources.delete(kind);
        tell();
      }
    },
  };
}

/** Puts the bar where the editors look for it. */
export function installEditBar(channel: Pick<PageChannel, 'event'>) {
  const bar = createEditBar(channel);
  (window as unknown as { __imageflowEditBar: SheetEditBar }).__imageflowEditBar = bar;
  return bar;
}
