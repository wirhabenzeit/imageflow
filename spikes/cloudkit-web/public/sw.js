// The app's render server (desktop/main.ts `serve`) in the browser, on the render origin: answers what a render frame
// asks for under /render/<id>/ from what the viewer sent the bridge (bridge.ts) to put in Cache Storage, and asks the
// bridge for previews not fetched yet. Frames get the app's Content Security Policy (desktop/main.ts, desktop/csp.ts),
// with the network origins allowed for the book. Everything else goes to the network (the Vite dev server).
const books = 'imageflow-viewer-books';
const photos = 'imageflow-viewer-photos';

self.addEventListener('install', () => self.skipWaiting());
self.addEventListener('activate', (event) => event.waitUntil(self.clients.claim()));

const frameHtml = `<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"></head>
<body><div id="root"></div><script type="module" src="/render-frame.ts"></script></body></html>`;
// The app's policy for a dev build (desktop/main.ts `csp`): its own scripts, and the dev server's modules and socket.
const csp = "default-src 'none'; script-src 'self' 'unsafe-inline'; style-src 'self' 'unsafe-inline'; font-src 'self'; " +
  "connect-src 'self'; img-src 'self' data:"; // 'self' covers the dev server's socket; CSP takes no IPv6 hosts
// desktop/csp.ts `renderPolicy`: pictures may be blobs, and the allowed origins may be reached for data, images and fonts.
function renderPolicy(policy, origins) {
  const list = origins.length ? ' ' + origins.join(' ') : '';
  const images = policy.replace("img-src 'self' data:", "img-src 'self' data: blob:" + list);
  if (!origins.length) return images;
  return images.replace(/connect-src 'self'/, "connect-src 'self'" + list).replace("font-src 'self'", "font-src 'self'" + list) +
    "; worker-src 'self' blob:; child-src blob:";
}
// A network origin as books.ts `isNetworkOrigin` allows it; the viewer checks too, but this is what reaches the header.
const isOrigin = (value) => typeof value === 'string' && /^https?:\/\/[a-z0-9.\-\[\]:]+$/i.test(value) && new URL(value).origin === value;
const photoPath = /^\/render\/([\w-]+)\/(?:turned\/(0|90|180|270)(m?)\/)?(?:photo|proof-photo|thumb)\/([\w-]+)(?:\/\d+)?$/;

self.addEventListener('fetch', (event) => {
  const url = new URL(event.request.url);
  if (url.origin !== location.origin || !url.pathname.startsWith('/render/')) return;
  event.respondWith(serve(url).catch((error) => new Response(String(error), { status: 500 })));
});

async function serve(url) {
  const path = url.pathname;
  const frame = /^\/render\/([\w-]+)$/.exec(path);
  if (frame) {
    // No frame without its policy: a book the viewer has not stored, or a policy that is not origins, is not served.
    const allowed = await (await caches.open(books)).match(`/render/${frame[1]}/network.json`);
    const { origins, viewer } = allowed ? await allowed.json().catch(() => ({})) : {};
    if (!Array.isArray(origins) || !origins.every((origin) => isOrigin(origin) && origin.startsWith('https://')) || !isOrigin(viewer)) {
      return new Response('This book has not been prepared by the viewer.', { status: 404 });
    }
    return new Response(frameHtml, { headers: { 'Content-Type': 'text/html; charset=utf-8',
      'Content-Security-Policy': renderPolicy(csp, origins) + '; frame-ancestors ' + viewer + "; base-uri 'self'" } });
  }
  const photo = photoPath.exec(path);
  if (photo) return servePhoto(photo[1], photo[4], { rotation: Number(photo[2] ?? 0), mirror: !!photo[3] });
  const cached = await (await caches.open(books)).match(path);
  return cached ?? new Response(null, { status: 404 });
}

async function servePhoto(id, photoId, orientation) {
  const index = await (await caches.open(books)).match(`/render/${id}/photos.json`);
  const entry = index && (await index.json())[photoId];
  if (!entry) return new Response(null, { status: 404 });
  const cache = await caches.open(photos);
  const key = `/preview/${entry.digest}`;
  let response = await cache.match(key);
  if (!response) {
    // Only the viewer can reach CloudKit: it fetches the photo's preview, and the bridge puts it in the cache. Frames
    // that ask for the same photo at once wait for one fetch.
    let fetching = inFlight.get(key);
    if (!fetching) {
      fetching = askPage({ type: 'photo', book: id, photo: photoId, key, contentType: entry.type }).finally(() => inFlight.delete(key));
      inFlight.set(key, fetching);
    }
    response = await fetching ? await cache.match(key) : undefined;
  }
  if (!response) return new Response(null, { status: 404 });
  if (!orientation.rotation && !orientation.mirror) return response;
  // A box that turns or mirrors its photo (src/spread.ts, `orientedSource`): drawn turned, once, and kept.
  const turnedKey = `${key}/turned/${orientation.rotation}${orientation.mirror ? 'm' : ''}`;
  const turned = await cache.match(turnedKey);
  if (turned) return turned;
  // A PNG preview stays a PNG, so its transparency survives turning.
  const type = entry.type === 'image/png' ? 'image/png' : 'image/jpeg';
  const made = new Response(await turn(await response.blob(), orientation, type), { headers: { 'Content-Type': type } });
  await cache.put(turnedKey, made.clone());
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
let pending = new Map();
let next = 0;
self.addEventListener('message', (event) => {
  const resolve = pending.get(event.data?.reply);
  if (resolve) { pending.delete(event.data.reply); resolve(event.data.ok); }
});
async function askPage(request) {
  const pages = (await self.clients.matchAll({ type: 'window', includeUncontrolled: true }))
    .filter((client) => new URL(client.url).pathname === '/bridge.html');
  if (!pages.length) return false;
  const id = ++next;
  return new Promise((resolve) => {
    pending.set(id, resolve);
    pages[0].postMessage({ ...request, id });
    setTimeout(() => { if (pending.delete(id)) resolve(false); }, 60000);
  });
}
