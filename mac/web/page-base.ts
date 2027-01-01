// What the pages of a book's window have, the sheet editor (sheet-editor.tsx) and the presentation (presentation-bridge.ts): the message channel to the
// app (src/page-channel.ts), and what the page says and answers without knowing what it shows.
//
// Template code does not run in this document. It runs in frames of another origin, which cannot reach
// `window.__imageflowChannel`; what it can reach, and why the app does not listen to it, is in docs/development/native/pages-and-editor.md.
import { createPageChannel, type PageChannel } from '../../src/page-channel';
import { sheetPlaces } from '../../src/sheet-places';
import type { SheetMetadata } from '../../src/book-geometry';

/** The channel of this page. `announce` it once everything the app may ask has its answer. */
export function connectPage(): PageChannel {
  // The way to the app: CEF's DevTools binding (mac/Sources/Editor/CEF/Bridge.mm).
  const host = window as unknown as { __imageflowToApp?: (text: string) => void };
  const channel = createPageChannel({
    page: [...crypto.getRandomValues(new Uint8Array(16))].map((byte) => byte.toString(16).padStart(2, '0')).join(''),
    post(text) {
      if (!host.__imageflowToApp) throw new Error('This page is not in the app.');
      host.__imageflowToApp(text);
    },
  });
  Object.defineProperty(window, '__imageflowChannel', { value: channel });

  channel.answer('ping', async ({ text, waitMs, length }) => {
    if (waitMs) await new Promise((resolve) => setTimeout(resolve, waitMs));
    return { text: length === undefined ? text : 'x'.repeat(length) };
  });
  channel.onEvent('note', (note) => channel.event('note', note));

  // The frame of a sheet says where its boxes are (`measureSheetMetadata` of src/render.tsx). The app outlines and finds them there itself where no page does.
  window.addEventListener('message', ({ data, source }: MessageEvent<{ type?: string; metadata?: SheetMetadata } | undefined>) => {
    if (data?.type !== 'sheet-geometry' || !data.metadata) return;
    if (![...document.querySelectorAll<HTMLIFrameElement>('iframe.canvas-live-frame')].some((frame) => frame.contentWindow === source)) return;
    channel.event('places', sheetPlaces(data.metadata));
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
  return channel;
}
