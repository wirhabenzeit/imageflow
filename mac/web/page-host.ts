// The editor page's end of the message channel to the app (src/page-channel.ts), and what the page does when the app
// asks it something. The app serves this (mac/Sources/BookPages/EditorPage.swift) in front of every other script of the page, so nothing of the page
// runs before the channel is there.
//
// Template code does not run in this document. It runs in frames of another origin, which cannot reach
// `window.__imageflowChannel`; what it can reach, and why the app does not listen to it, is in mac/README.md.
import type { PageAsks } from '../../src/page-protocol';
import { createHostEdits } from '../../src/host-edits';
import { createHostWindow, createPageMenus } from './page-menus';
import { connectPage } from './page-base';

type Result<K extends keyof PageAsks> = PageAsks[K]['result'];
type Host = {
  // What live-editor.mjs and editor-bridge.js put on the page, there once the editor is.
  __imageflowEditBar?: { action(name: string, payload?: unknown): Result<'editBarAction'> };
  __imageflowSelect?: (owner: unknown) => Promise<Result<'selectOwner'>>;
  __imageflowOpenEditor?: (request: unknown) => Promise<Result<'openEditor'>>;
  __imageflowEmbedded?: { finishEditing(): Promise<{ revision: string; spreadId: string | null }>; selectPage?(spread: string, page: 'left' | 'right'): boolean;
    showFinding?(finding: { spread: string; box: string; page?: 'left' | 'right' } | undefined): boolean };
  __imageflowOpenSheet?: (spread: string, page?: 'left' | 'right') => Promise<Result<'openSheet'>>;
  // For editor-bridge.js.
  __imageflowHostEdits?: (service: Parameters<typeof createHostEdits>[1]) => ReturnType<typeof createHostEdits>;
  /** For editor-bridge.js: the menus of the page, and the commands in them that the window carries out. */
  __imageflowMenus?: ReturnType<typeof createPageMenus>;
  /** The same for what the window does. */
  __imageflowWindow?: () => ReturnType<typeof createPageMenus> & ReturnType<typeof createHostWindow>;
};
const host = window as unknown as Host;

const channel = connectPage();


channel.answer('editBarAction', ({ name, payload }) => host.__imageflowEditBar?.action(name, payload) ?? { ok: false });
channel.answer('selectOwner', (owner) => host.__imageflowSelect?.(owner) ?? { opened: false });
channel.answer('openEditor', (request) => host.__imageflowOpenEditor?.(request) ?? { opened: false });

host.__imageflowMenus = createPageMenus(channel);
host.__imageflowWindow = () => ({ ...createPageMenus(channel, true), ...createHostWindow(channel) });
host.__imageflowHostEdits = (service) => createHostEdits(channel, service);
channel.answer('finishEditing', async () => {
  const finished = await host.__imageflowEmbedded?.finishEditing();
  return finished ? { revision: finished.revision, ...(finished.spreadId ? { spread: finished.spreadId } : {}) } : {};
});

channel.answer('selectPage', ({ spread, page }) => ({ ok: host.__imageflowEmbedded?.selectPage?.(spread, page) ?? false }));
channel.answer('showFinding', ({ spread, box, page }) => ({ ok: host.__imageflowEmbedded?.showFinding?.(spread && box ? { spread, box, page } : undefined) ?? false }));
channel.answer('openSheet', ({ spread, page }) => {
  if (!host.__imageflowOpenSheet) throw new Error('The editor cannot open a sheet yet.');
  return host.__imageflowOpenSheet(spread, page);
});

channel.announce();
