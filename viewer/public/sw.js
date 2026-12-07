// The app's render server (desktop/main.ts `serve`) in the browser, on the render origin: answers what a render frame
// asks for below /render/<id>/ from what the viewer sent the bridge (bridge.ts) to put in Cache Storage, and asks the
// bridges for previews not fetched yet. Everything else goes to the network: the scripts, and the frame's own page at
// /render/<id>, which the Worker serves with its Content Security Policy (worker.ts). That policy cannot come from
// here, since template code can write whatever this worker could read it from.
// A book is kept by the tab that presents it, in a cache named by the tab and the book (bridge.ts). Any tab's cache
// of a frame's book serves it; a book no tab presents any more has none, and its frames get nothing.
const prefix = 'imageflow-viewer-';
async function bookCaches(id) {
  const suffix = '/' + id.split('_')[0];
  const names = (await caches.keys()).filter((name) => name.startsWith(prefix) && name.endsWith(suffix));
  return Promise.all(names.map((name) => caches.open(name)));
}
async function cached(id, key) {
  for (const cache of await bookCaches(id)) {
    const response = await cache.match(key);
    if (response) return response;
  }
}

self.addEventListener('install', () => self.skipWaiting());
self.addEventListener('activate', (event) => event.waitUntil(self.clients.claim()));

const photoPath = /^\/render\/([\w-]+)\/(?:turned\/(0|90|180|270)(m?)\/)?(?:photo|proof-photo|thumb)\/([\w-]+)(?:\/\d+)?$/;

self.addEventListener('fetch', (event) => {
  const url = new URL(event.request.url);
  if (url.origin !== location.origin || !/^\/render\/[\w-]+\//.test(url.pathname)) return;
  event.respondWith(serve(url).catch((error) => new Response(String(error), { status: 500 })));
});

async function serve(url) {
  const path = url.pathname;
  const photo = photoPath.exec(path);
  if (photo) return servePhoto(photo[1], photo[4], { rotation: Number(photo[2] ?? 0), mirror: !!photo[3] });
  return await cached(/^\/render\/([\w-]+)\//.exec(path)[1], path) ?? new Response(null, { status: 404 });
}

async function servePhoto(id, photoId, orientation) {
  const index = await cached(id, `/render/${id}/photos.json`);
  // Only the book's own photos: a name like `toString` is no entry of the index.
  const listed = index ? await index.json() : {};
  const entry = Object.hasOwn(listed, photoId) ? listed[photoId] : undefined;
  if (typeof entry?.digest !== 'string') return new Response(null, { status: 404 });
  const key = `/preview/${entry.digest}`;
  let response = await cached(id, key);
  if (!response) {
    // Only the viewer can reach CloudKit: it fetches the photo's preview, and the bridge puts it in the cache. Frames
    // that ask for the same photo at once wait for one fetch.
    const flight = id.split('_')[0] + key;
    let fetching = inFlight.get(flight);
    if (!fetching) {
      fetching = askPages({ type: 'photo', book: id, photo: photoId, key, contentType: entry.type }).finally(() => inFlight.delete(flight));
      inFlight.set(flight, fetching);
    }
    response = await fetching ? await cached(id, key) : undefined;
  }
  if (!response) return new Response(null, { status: 404 });
  if (!orientation.rotation && !orientation.mirror) return response;
  // A box that turns or mirrors its photo (src/spread.ts, `orientedSource`): drawn turned, once, and kept.
  const turnedKey = `${key}/turned/${orientation.rotation}${orientation.mirror ? 'm' : ''}`;
  const turned = await cached(id, turnedKey);
  if (turned) return turned;
  // A PNG preview stays a PNG, so its transparency survives turning.
  const type = entry.type === 'image/png' ? 'image/png' : 'image/jpeg';
  const made = new Response(await turn(await response.blob(), orientation, type), { headers: { 'Content-Type': type } });
  const [cache] = await bookCaches(id);
  if (cache) await cache.put(turnedKey, made.clone()).catch(() => {});
  return made;
}

/** Mirrored left to right first, then turned clockwise, as desktop/photos.ts does with sharp (`flop`, then `rotate`). */
async function turn(blob, { rotation, mirror }, type) {
  const image = await createImageBitmap(blob);
  const quarter = rotation % 180 !== 0;
  const canvas = new OffscreenCanvas(quarter ? image.height : image.width, quarter ? image.width : image.height);
  const context = canvas.getContext('2d');
  context.translate(canvas.width / 2, canvas.height / 2);
  context.rotate(rotation * Math.PI / 180);
  if (mirror) context.scale(-1, 1);
  context.drawImage(image, -image.width / 2, -image.height / 2);
  image.close();
  return canvas.convertToBlob(type === 'image/png' ? { type } : { type, quality: 0.9 });
}

const inFlight = new Map();
const pending = new Map();
let next = 0;
const bridges = async () => (await self.clients.matchAll({ type: 'window', includeUncontrolled: true }))
  .filter((client) => new URL(client.url).pathname === '/bridge.html');

self.addEventListener('message', (event) => {
  if (event.data?.type === 'sweep') { event.waitUntil(sweep(event)); return; }
  const resolve = pending.get(event.data?.reply);
  if (resolve) { pending.delete(event.data.reply); resolve(event.data.ok); }
});

// A bridge that starts while it is the only one deletes what closed tabs left behind: their caches, and those of
// earlier builds. With other tabs open, their books stay.
async function sweep(event) {
  const { prefix: named, keep } = event.data;
  if (named === prefix && typeof keep === 'string' && (await bridges()).length <= 1) {
    await Promise.all((await caches.keys()).filter((name) => name.startsWith(prefix) && !name.startsWith(keep)).map((name) => caches.delete(name)));
  }
  event.ports[0]?.postMessage('swept');
}

// Every open tab's bridge is asked: the viewer that presents the book answers, any other refuses (viewer/main.ts).
async function askPages(request) {
  const pages = await bridges();
  if (!pages.length) return false;
  const answers = pages.map((page) => new Promise((resolve) => {
    const id = ++next;
    pending.set(id, resolve);
    page.postMessage({ ...request, id });
    setTimeout(() => { if (pending.delete(id)) resolve(false); }, 60000);
  }));
  return new Promise((resolve) => {
    let left = answers.length;
    for (const answer of answers) answer.then((ok) => { if (ok) resolve(true); else if (!--left) resolve(false); });
  });
}
