import { viewerAt } from './origins';
import { bookOfRenderId } from './policy';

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
const cacheName = (id: string) => prefix + tab + '/' + bookOfRenderId(id);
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
      // Drop earlier revisions' render files while keeping already-fetched /preview/ blobs for this book.
      await Promise.all((await cache.keys())
        .filter((request) => new URL(request.url).pathname.startsWith('/render/'))
        .map((request) => cache.delete(request)));
      await Promise.all(message.entries.map((entry) => cache.put(entry.path,
        new Response(entry.body, { headers: { 'Content-Type': entry.type, 'Cache-Control': 'no-store' } }))));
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

/**
 * Mirrored left to right first, then turned clockwise, as desktop/photos.ts does with sharp (`flop`, then `rotate`).
 * Done here in a normal window context with <img> + <canvas> rather than OffscreenCanvas inside the service worker,
 * which fails on iOS Safari.
 */
async function turn(blob: Blob, { rotation, mirror }: { rotation: number; mirror: boolean }, type: string): Promise<Blob> {
  const url = URL.createObjectURL(blob);
  const canvas = document.createElement('canvas');
  try {
    const image = await new Promise<HTMLImageElement>((resolve, reject) => {
      const img = new Image();
      img.onload = () => resolve(img);
      img.onerror = () => reject(new Error('Could not decode preview image.'));
      img.src = url;
    });
    const width = image.naturalWidth, height = image.naturalHeight;
    const quarter = rotation % 180 !== 0;
    canvas.width = quarter ? height : width;
    canvas.height = quarter ? width : height;
    const context = canvas.getContext('2d');
    if (!context) throw new Error('Could not acquire 2D canvas context.');
    context.translate(canvas.width / 2, canvas.height / 2);
    context.rotate(rotation * Math.PI / 180);
    if (mirror) context.scale(-1, 1);
    context.drawImage(image, -width / 2, -height / 2);
    return await new Promise<Blob>((resolve, reject) => {
      canvas.toBlob((out) => out ? resolve(out) : reject(new Error('Could not encode turned preview.')),
        type, type === 'image/png' ? undefined : 0.9);
    });
  } finally {
    URL.revokeObjectURL(url);
    canvas.width = 0;
    canvas.height = 0;
  }
}

async function cachedForBook(book: string, key: string): Promise<Response | undefined> {
  const suffix = '/' + bookOfRenderId(book);
  const names = (await caches.keys()).filter((name) => name.startsWith(prefix) && name.endsWith(suffix)).reverse();
  for (const name of names) {
    const match = await (await caches.open(name)).match(key);
    if (match) return match;
  }
}

navigator.serviceWorker?.addEventListener('message', async (event) => {
  const request = event.data;
  if (request?.type === 'photo') {
    const reply = await ask(request);
    // Kept with the book, if this tab still presents it: the viewer answers for the book on its screen only.
    const name = cacheName(String(request.book));
    // The service worker serves the preview from the cache, so it is there for it only once it is kept.
    let kept = false;
    if (reply.bytes && await caches.has(name)) {
      kept = await (await caches.open(name)).put(request.key, new Response(reply.bytes, { headers: { 'Content-Type': request.contentType } })).then(() => true, () => false);
    }
    (event.source as ServiceWorker | null)?.postMessage({ reply: request.id, ok: kept });
  } else if (request?.type === 'turn') {
    const name = cacheName(String(request.book));
    let kept = false;
    try {
      if (await caches.has(name)) {
        const source = await cachedForBook(String(request.book), String(request.key));
        if (source) {
          const type = request.contentType === 'image/png' ? 'image/png' : 'image/jpeg';
          const turned = await turn(await source.blob(), request.orientation, type);
          kept = await (await caches.open(name)).put(request.turnedKey,
            new Response(turned, { headers: { 'Content-Type': type } })).then(() => true, () => false);
        }
      }
    } catch { kept = false; }
    (event.source as ServiceWorker | null)?.postMessage({ reply: request.id, ok: kept });
  }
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
