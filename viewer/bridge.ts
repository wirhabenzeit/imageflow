import { viewerAt } from './origins';

/*
 * The render origin's end of the viewer (ADR 0006): a hidden frame the viewer embeds. It registers the service worker
 * that serves the render frames (public/sw.js), stores what the viewer sends of a book in this origin's Cache Storage,
 * and relays the service worker's requests for previews to the viewer, which alone holds the CloudKit session. It
 * accepts messages from the viewer's origin only, and never sees the session.
 */

const books = 'imageflow-viewer-books';
const photos = 'imageflow-viewer-photos';
type Entry = { path: string; body: ArrayBuffer | string; type: string };

let nextRequest = 0;
const waiting = new Map<number, (reply: { bytes?: ArrayBuffer; type?: string }) => void>();

window.addEventListener('message', async (event) => {
  if (event.source !== parent || event.origin !== viewerAt) return;
  const message = event.data;
  if (message?.type === 'book') {
    // The viewer waits for one of the two answers: a full storage must not leave it waiting.
    try {
      const cache = await caches.open(books);
      await Promise.all((message.entries as Entry[]).map((entry) => cache.put(entry.path, new Response(entry.body, { headers: { 'Content-Type': entry.type } }))));
      parent.postMessage({ type: 'book-stored', id: message.id }, viewerAt);
    } catch (error) {
      parent.postMessage({ type: 'book-failed', id: message.id, message: String((error as Error)?.message ?? error) }, viewerAt);
    }
  } else if (message?.type === 'photo-bytes') {
    waiting.get(message.request)?.(message);
    waiting.delete(message.request);
  }
});

const ask = (request: { book: string; photo: string }) => new Promise<{ bytes?: ArrayBuffer; type?: string }>((resolve) => {
  const id = ++nextRequest;
  waiting.set(id, resolve);
  parent.postMessage({ type: 'photo', request: id, book: request.book, photo: request.photo }, viewerAt);
  setTimeout(() => { if (waiting.delete(id)) resolve({}); }, 60000);
});

navigator.serviceWorker.addEventListener('message', async (event) => {
  const request = event.data;
  if (request?.type !== 'photo') return;
  const reply = await ask(request);
  if (reply.bytes) await (await caches.open(photos)).put(request.key, new Response(reply.bytes, { headers: { 'Content-Type': request.contentType } }));
  (event.source as ServiceWorker | null)?.postMessage({ reply: request.id, ok: !!reply.bytes });
});

void (async () => {
  try {
    if (!navigator.serviceWorker) throw new Error('service workers are not available');
    await navigator.serviceWorker.register('/sw.js');
    await navigator.serviceWorker.ready;
    parent.postMessage({ type: 'bridge-ready' }, viewerAt);
  } catch (error) {
    parent.postMessage({ type: 'bridge-failed', message: String((error as Error)?.message ?? error) }, viewerAt);
  }
})();
