// The editor page's end of the message channel to the app (src/page-channel.ts), and what the page does when the app
// asks it something. editor-server.mjs serves this in front of every other script of the page, so nothing of the page
// runs before the channel is there; in a browser without the app (mac/checks/editor-lifecycle.mjs) it stays unconnected.
//
// Template code does not run in this document. It runs in frames of another origin, which cannot reach
// `window.__imageflowChannel`; what it can reach, and why the app does not listen to it, is in mac/README.md.
import { createPageChannel } from '../../src/page-channel';
import type { PageAsks } from '../../src/page-protocol';
import { createHostEdits } from '../../src/host-edits';
import { createHostWindow, createPageMenus } from './page-menus';
import { sheetPlaces } from '../../src/sheet-places';
import type { SheetMetadata } from '../../src/desktop';

type Result<K extends keyof PageAsks> = PageAsks[K]['result'];
type Drag = { move(kind: string, id: string, x: number, y: number): Result<'dragMove'>;
  drop(kind: string, id: string, x: number, y: number): Result<'dragDrop'>; cancel(): Result<'dragCancel'> };
type Host = {
  // The two ways to the app: CEF's DevTools binding (mac/Sources/Editor/CEF/Bridge.mm) and WebKit's message handler.
  __imageflowToApp?: (text: string) => void;
  webkit?: { messageHandlers?: { imageflow?: { postMessage(text: string): void } } };
  // What live-editor.mjs and editor-bridge.js put on the page, there once the editor is.
  __imageflowEditBar?: { action(name: string, payload?: unknown): Result<'editBarAction'> };
  __imageflowSelect?: (owner: unknown) => Promise<Result<'selectOwner'>>;
  __imageflowOpenEditor?: (request: unknown) => Promise<Result<'openEditor'>>;
  __imageflowSourceCommand?: (command: unknown) => boolean;
  __imageflowDrag?: Drag;
  __imageflowEmbedded?: { finishEditing(): Promise<{ revision: string; spreadId: string | null }>; selectPage?(spread: string, page: 'left' | 'right'): boolean;
    showFinding?(finding: { spread: string; box: string; page?: 'left' | 'right' } | undefined): boolean };
  /** Of a page the app itself serves (editor-bridge.js). */
  __imageflowOpenSheet?: (spread: string, page?: 'left' | 'right') => Promise<Result<'openSheet'>>;
  // For editor-bridge.js, where the app edits the book itself.
  __imageflowHostEdits?: (service: Parameters<typeof createHostEdits>[1]) => ReturnType<typeof createHostEdits>;
  /** For editor-bridge.js: the menus of the page, and the commands in them that the window carries out. */
  __imageflowMenus?: ReturnType<typeof createPageMenus>;
  /** The same for what the window does of a page that the app itself serves. */
  __imageflowWindow?: () => ReturnType<typeof createPageMenus> & ReturnType<typeof createHostWindow>;
};
const host = window as unknown as Host;

const channel = createPageChannel({
  page: [...crypto.getRandomValues(new Uint8Array(16))].map((byte) => byte.toString(16).padStart(2, '0')).join(''),
  post(text) {
    if (host.__imageflowToApp) return host.__imageflowToApp(text);
    const handler = host.webkit?.messageHandlers?.imageflow;
    if (!handler) throw new Error('This page is not in the app.');
    handler.postMessage(text);
  },
});
Object.defineProperty(window, '__imageflowChannel', { value: channel });

channel.answer('ping', async ({ text, waitMs, length }) => {
  if (waitMs) await new Promise((resolve) => setTimeout(resolve, waitMs));
  return { text: length === undefined ? text : 'x'.repeat(length) };
});
channel.onEvent('note', (note) => channel.event('note', note));

channel.answer('editBarAction', ({ name, payload }) => host.__imageflowEditBar?.action(name, payload) ?? { ok: false });
channel.answer('selectOwner', (owner) => host.__imageflowSelect?.(owner) ?? { opened: false });
channel.answer('openEditor', (request) => host.__imageflowOpenEditor?.(request) ?? { opened: false });
channel.answer('placeSources', ({ keys }) => ({ ok: host.__imageflowSourceCommand?.({ action: 'place', keys }) ?? false }));
channel.answer('dragMove', ({ kind, id, x, y }) => host.__imageflowDrag?.move(kind, id, x, y) ?? { hit: false });
channel.answer('dragDrop', ({ kind, id, x, y }) => host.__imageflowDrag?.drop(kind, id, x, y) ?? { dropped: false });
channel.answer('dragCancel', () => host.__imageflowDrag?.cancel() ?? { cancelled: false });

// The frame of a sheet says where its boxes are (`measureSheetMetadata` of src/render.tsx). The app outlines and finds them there itself where no page does.
window.addEventListener('message', ({ data, source }: MessageEvent<{ type?: string; metadata?: SheetMetadata } | undefined>) => {
  if (data?.type !== 'sheet-geometry' || !data.metadata) return;
  if (![...document.querySelectorAll<HTMLIFrameElement>('iframe.canvas-live-frame')].some((frame) => frame.contentWindow === source)) return;
  channel.event('places', sheetPlaces(data.metadata));
});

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

// A frame other than the sheet's is one of the template's editors, whose fields are not seen from here.
const takesText = (element: Element | null) => !!element && (element.matches('textarea, [contenteditable="true"], [contenteditable="plaintext-only"], iframe:not(.canvas-live-frame)')
  || (element instanceof HTMLInputElement && !['button', 'checkbox', 'radio', 'range', 'color', 'submit', 'reset', 'file', 'image'].includes(element.type)));
let typing = false;
function lookForTyping() {
  const now = takesText(document.activeElement);
  if (now === typing) return;
  typing = now;
  channel.event('typing', { active: typing });
}
document.addEventListener('focusin', lookForTyping);
// The next element has the focus only after this event; an element that is taken out sends none.
document.addEventListener('focusout', () => setTimeout(lookForTyping));
new MutationObserver(() => { if (typing) lookForTyping(); }).observe(document, { childList: true, subtree: true });

// The key of src/inline-draft.ts, which keeps its backups of typed text there.
const draftKey = 'imageflow.inline-text-drafts';
type Draft = { session: string; at: number };
channel.answer('readDrafts', () => ({ json: localStorage.getItem(draftKey) }));
// The app's copies join the page's: a session the page has is the page's own, and a field keeps its newest three.
channel.answer('addDrafts', ({ json }) => {
  const incoming = JSON.parse(json) as Record<string, Draft[]>;
  const current = JSON.parse(localStorage.getItem(draftKey) || '{}') as Record<string, Draft[]>;
  for (const [field, list] of Object.entries(incoming)) {
    const have = Array.isArray(current[field]) ? current[field] : [];
    const sessions = new Set(have.map((draft) => draft.session));
    current[field] = [...have, ...list.filter((draft) => !sessions.has(draft.session))].sort((a, b) => b.at - a.at).slice(0, 3);
  }
  localStorage.setItem(draftKey, JSON.stringify(current));
  return { ok: true };
});

channel.announce();
