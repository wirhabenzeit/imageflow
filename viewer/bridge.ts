import { viewerAt } from './origins';

/*
 * The render origin's end of the viewer (ADR 0006): a hidden frame the viewer embeds. It registers the service worker
 * that serves the render frames (public/sw.js), keeps what the viewer sends of the book on screen in this origin's
 * Cache Storage, and relays the service worker's requests for previews to the viewer, which alone holds the CloudKit session. It
 * accepts messages from the viewer's origin only, and never sees the session.
 */

// What this tab keeps of a book: its render data, compiled template and the previews fetched so far, in a cache of its
// own, named by this tab and the book. It is deleted when the viewer presents another book, closes this one or signs
// out, so a book's template code finds no other book here, and nothing stays after sign-out. The service worker serves
// a frame from any tab's cache of its book, so two tabs do not take each other's books away.
const prefix = 'imageflow-viewer-';
const tab = crypto.randomUUID();
const bookOf = (id: string) => id.split('_')[0];
const cacheName = (id: string) => prefix + tab + '/' + bookOf(id);
type Entry = { path: string; body: ArrayBuffer | string; type: string };
const describe = (error: unknown) => String((error as Error)?.message ?? error);

/** Deletes this tab's caches, but the one named; or every tab's (sign-out). */
async function forget(keep?: string, everyTab = false) {
  const mine = prefix + tab + '/';
  await Promise.all((await caches.keys()).filter((name) => name.startsWith(everyTab ? prefix : mine) && name !== keep).map((name) => caches.delete(name)));
}

let nextRequest = 0;
const waiting = new Map<number, (reply: { bytes?: ArrayBuffer; type?: string }) => void>();

// Storing and forgetting run one after another, in the order the viewer asked: a book closed and another opened at
// once must not have the first's forgetting delete the second.
let queue: Promise<unknown> = Promise.resolve();
const inOrder = (run: () => Promise<void>) => { queue = queue.then(run, run); };

window.addEventListener('message', (event) => {
  if (event.source !== parent || event.origin !== viewerAt) return;
  const message = event.data;
  if (message?.type === 'photo-bytes') {
    waiting.get(message.request)?.(message);
    waiting.delete(message.request);
  } else if (message?.type === 'book' || message?.type === 'forget') inOrder(() => keep(message));
});

async function keep(message: { type: 'book'; id: string; entries: Entry[] } | { type: 'forget'; request: number; all?: boolean }) {
  if (message.type === 'book') {
    // The viewer waits for one of the two answers: a full storage must not leave it waiting.
    try {
      const name = cacheName(String(message.id));
      await forget(name);
      const cache = await caches.open(name);
      await Promise.all(message.entries.map((entry) => cache.put(entry.path, new Response(entry.body, { headers: { 'Content-Type': entry.type } }))));
      parent.postMessage({ type: 'book-stored', id: message.id }, viewerAt);
    } catch (error) {
      parent.postMessage({ type: 'book-failed', id: message.id, message: describe(error) }, viewerAt);
    }
  } else {
    // `all`: the user signed out, so no tab keeps anything.
    await forget(undefined, message.all === true).catch(() => {});
    parent.postMessage({ type: 'forgotten', request: message.request }, viewerAt);
  }
}

const ask = (request: { book: string; photo: string }) => new Promise<{ bytes?: ArrayBuffer; type?: string }>((resolve) => {
  const id = ++nextRequest;
  waiting.set(id, resolve);
  parent.postMessage({ type: 'photo', request: id, book: request.book, photo: request.photo }, viewerAt);
  setTimeout(() => { if (waiting.delete(id)) resolve({}); }, 60000);
});

navigator.serviceWorker?.addEventListener('message', async (event) => {
  const request = event.data;
  if (request?.type !== 'photo') return;
  const reply = await ask(request);
  // Kept with the book, if this tab still presents it: the viewer answers for the book on its screen only.
  const name = cacheName(String(request.book));
  // The service worker serves the preview from the cache, so it is there for it only once it is kept.
  let kept = false;
  if (reply.bytes && await caches.has(name)) {
    kept = await (await caches.open(name)).put(request.key, new Response(reply.bytes, { headers: { 'Content-Type': request.contentType } })).then(() => true, () => false);
  }
  (event.source as ServiceWorker | null)?.postMessage({ reply: request.id, ok: kept });
});

/** Asks the service worker to delete what closed tabs left behind; it does when this is the only tab. */
const sweep = (worker: ServiceWorker) => new Promise<void>((resolve) => {
  const channel = new MessageChannel();
  channel.port1.onmessage = () => resolve();
  worker.postMessage({ type: 'sweep', prefix, keep: prefix + tab + '/' }, [channel.port2]);
  setTimeout(resolve, 3000);
});

void (async () => {
  try {
    if (!navigator.serviceWorker) throw new Error('service workers are not available');
    await navigator.serviceWorker.register('/sw.js');
    const registration = await navigator.serviceWorker.ready;
    if (registration.active) await sweep(registration.active);
    parent.postMessage({ type: 'bridge-ready' }, viewerAt);
  } catch (error) {
    parent.postMessage({ type: 'bridge-failed', message: describe(error) }, viewerAt);
  }
})();
