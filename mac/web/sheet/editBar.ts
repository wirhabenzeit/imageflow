// The bar of the editor that is open on the sheet. The app draws it below its canvas: an editor publishes what its bar
// shows, the app hears of it as the event `editBar`, and what the user does there comes back as an action
// (`editBarAction`). The shared editors find it as `window.__imageflowEditBar` (`editBarHost` of src/EditBar.tsx), which
// is also what the checks read the open editor's state from (`getState`).
import type { EditBarHost } from '../../../src/EditBar';
import type { PageChannel } from '../../../src/page-channel';
import type { EditBarReport } from '../../../src/page-protocol';

type Run = Parameters<EditBarHost['publish']>[2];
/** The editor whose bar shows, of those that are open: one that is typed in comes before the box around it. */
const order = ['text', 'crop', 'element', 'popover'];

export type SheetEditBar = EditBarHost & {
  getState(): EditBarReport;
  /** `ok`: an editor is open and took the action. */
  action(name: string, payload?: Record<string, unknown>): { ok: boolean };
};

export function createEditBar(channel: Pick<PageChannel, 'event'>): SheetEditBar {
  const sources = new Map<string, { state: object; run: Run }>();
  let version = 0, telling = false;
  const current = () => order.map((kind) => sources.get(kind)).find(Boolean);
  const getState = () => ({ version, ...(current()?.state ?? { kind: 'none' }) }) as EditBarReport;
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
    action(name, payload = {}) {
      try { return { ok: !!current()?.run(name, payload) }; } catch { return { ok: false }; }
    },
    publish(kind, state, run) {
      const before = sources.get(kind);
      if (before && before.run === run && JSON.stringify(before.state) === JSON.stringify(state)) return;
      sources.set(kind, { state, run });
      tell();
    },
    retract(kind, run) {
      if (sources.get(kind)?.run !== run) return;
      sources.delete(kind);
      tell();
    },
  };
}

/** Puts the bar where the shared editors look for it. */
export function installEditBar(channel: Pick<PageChannel, 'event'>) {
  const bar = createEditBar(channel);
  (window as unknown as { __imageflowEditBar: SheetEditBar }).__imageflowEditBar = bar;
  return bar;
}
