// Serves the built React editor to the app's embedded browser (CEF or WebKit) on one loopback origin, and the
// sandboxed render frames on a second one, both under an unguessable secret path.
//
// `startEditor(backend)` takes the document service from backend.ts:
//   backend.call(method, args)              // allowlisted document calls, validated here
//   backend.fetchRender(url, init)          // `{ status, headers, body }` for an imageflow://render URL
//   backend.frameHtml?(url, origins)        // `/render/<id>` HTML response with the render CSP
//   backend.subscribe?(emit)                // bookStatus / projectChanged events
//   backend.setOrigins?.(origins)           // called once both origins exist, with the session secret and cookie name
//   backend.close?.()                       // cleanup when the editor server closes
//   backend.hostWithout?.()                 // the panel surfaces the app lacks, for the bridge (ADR 0016)
//
// It returns:
//   {
//     url,                  // editor origin + secret path, e.g. http://127.0.0.1:PORT/s/<secret>/
//     close(),              // stop both HTTP servers and reject pending waiters
//     ready(sheet?),        // resolves once `?sheet=sheet` (zero based) is mounted in the browser
//     openSpread(spreadId), // opens a spread by its stable ID and resolves when the live sheet is ready
//     select(sheet),        // legacy worker API: resolves the sheet index to its ID and opens it
//     finishEditing(),      // flushes active editors, drains the save queue and returns the committed revision
//     finish(),             // legacy worker API: finishEditing() with `saved: true`
//     reload(revision?),    // reloads the mounted spread at a revision (fresh live frame, no spread bounce)
//     dispose(),            // disposes the browser lifecycle, then closes the server
//     secret, origins,      // session secret and the two loopback origins
//     cookieName,           // the name the render origin expects the secret's cookie under
//   }
//
// Browser endpoints (all under the secret base path, same-origin, Host-checked):
//   GET  <base>                        editor HTML (sets the HttpOnly session cookie the render origin
//                                      also accepts, since cookies ignore ports)
//   GET  <base>__imageflow/bridge.js   `window.imageflow` shim and embedded lifecycle transport (editor-bridge.js)
//   GET  <base>__imageflow/live-editor.mjs
//   POST <base>__imageflow/bridge/<m>  allowlisted document calls; needs x-imageflow-secret
//   GET  <base>__imageflow/poll        command/event long poll (?wait=ms); needs x-imageflow-secret
//   POST <base>__imageflow/report      ready/finish/reload/dispose reports; needs x-imageflow-secret
//
// Host control endpoints:
//   GET  <base>control/state           readiness/finish state
//   POST <base>control/finish          trigger finish; waits for the saved project and returns it
//   POST <base>control/dispose         dispose the embedded editor lifecycle
//   The same routes exist at /control/state, /control/finish and /control/dispose with `x-imageflow-secret` (or `?secret=`).

import http from 'node:http';
import { randomBytes, timingSafeEqual } from 'node:crypto';
import { readFile, stat } from 'node:fs/promises';
import { extname, join, sep } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = fileURLToPath(new URL('../../', import.meta.url));
const bridgeSourcePath = fileURLToPath(new URL('./editor-bridge.js', import.meta.url));
const liveEditorSourcePath = fileURLToPath(new URL('./live-editor.mjs', import.meta.url));
const MAX_BODY = 32 * 1024 * 1024;
const MAX_PICTURE_BODY = 64 * 1024 * 1024;
const READY_TIMEOUT_MS = 60000;
const FINISH_TIMEOUT_MS = 60000;
const MAX_POLL_WAIT_MS = 30000;
// A reader that never polls must not grow the outbox without bound; dropping the oldest events only starves
// a reader that is already hundreds of events behind.
const MAX_OUTBOX_EVENTS = 512;

const contentTypes = {
  '.js': 'text/javascript; charset=utf-8',
  '.mjs': 'text/javascript; charset=utf-8',
  '.css': 'text/css; charset=utf-8',
  '.html': 'text/html; charset=utf-8',
  '.json': 'application/json; charset=utf-8',
  '.svg': 'image/svg+xml',
  '.png': 'image/png',
  '.jpg': 'image/jpeg',
  '.jpeg': 'image/jpeg',
  '.webp': 'image/webp',
  '.woff': 'font/woff',
  '.woff2': 'font/woff2',
  '.ttf': 'font/ttf',
};

class HttpError extends Error {
  constructor(status, message) {
    super(message);
    this.status = status;
  }
}

async function pathExists(path) {
  try { await stat(path); return true; } catch { return false; }
}

function isLoopbackAddress(address) {
  return address === '127.0.0.1' || address === '::1' || address === '::ffff:127.0.0.1';
}

function safeEqual(a, b) {
  if (typeof a !== 'string' || typeof b !== 'string') return false;
  const left = Buffer.from(a);
  const right = Buffer.from(b);
  return left.length === right.length && timingSafeEqual(left, right);
}

function parseCookies(header) {
  const cookies = {};
  if (typeof header !== 'string') return cookies;
  for (const part of header.split(';')) {
    const index = part.indexOf('=');
    if (index < 0) continue;
    const name = part.slice(0, index).trim();
    const value = part.slice(index + 1).trim();
    if (name) {
      try { cookies[name] = decodeURIComponent(value); } catch { cookies[name] = value; }
    }
  }
  return cookies;
}

function closeServer(server) {
  return new Promise((resolve) => {
    if (!server || !server.listening) { resolve(); return; }
    server.close(() => resolve());
    server.closeAllConnections?.();
  });
}

export async function startEditor(backend) {
  if (!backend || typeof backend.call !== 'function' || typeof backend.fetchRender !== 'function') {
    throw new Error('An editor backend with call() and fetchRender() is required.');
  }

  let dist = typeof backend.dist === 'function' ? await backend.dist() : join(root, 'dist');
  if (!(await pathExists(join(dist, 'index.html')))) dist = join(root, 'dist');
  if (!(await pathExists(join(dist, 'index.html')))) {
    throw new Error('ImageFlow is not built: dist/index.html is missing. Run `npm run build` first.');
  }
  const assetsDir = join(dist, 'assets');
  await stat(assetsDir);

  const secret = randomBytes(32).toString('hex');
  const basePath = '/s/' + secret + '/';
  // Cookies are scoped by host, not by port, and every book's servers are on 127.0.0.1: each needs a name of its own,
  // or one book's cookie replaces another's. Not derived from the secret, which a cookie name must not reveal.
  const cookieName = 'if_session_' + randomBytes(8).toString('hex');
  const bridgeSource = await readFile(bridgeSourcePath, 'utf8');
  const liveEditorSource = await readFile(liveEditorSourcePath, 'utf8');

  let editorOrigin = '';
  let renderOrigin = '';
  let closed = false;
  let disposed = false;
  let disposePromise = null;
  let currentReady = null;
  let readyError = null;
  let lastFinish = null;
  let lastReload = null;
  let finishSeq = 0;
  let eventSeq = 0;
  let editorPageServed = 0;
  let selectSeq = 0;
  let reloadSeq = 0;
  let disposeSeq = 0;
  const outbox = [];
  const readyWaiters = new Set();
  const finishRequests = new Map();
  const selectRequests = new Map();
  const reloadRequests = new Map();
  const disposeRequests = new Map();
  const pollWaiters = new Set();
  const assetCache = new Map();

  function rewriteText(text) {
    return text
      .replaceAll('imageflow://editor/', editorOrigin + '/')
      .replaceAll('imageflow://editor', editorOrigin)
      .replaceAll('imageflow://render', renderOrigin);
  }

  // Only whole-string URL values are rewritten. A user's caption or title that merely contains
  // "imageflow://render" must never be mangled, so JSON payloads rewrite strings that ARE such a URL, not
  // every occurrence anywhere in the text.
  function rewriteUrlValue(text) {
    if (typeof text !== 'string' || !text.startsWith('imageflow://')) return text;
    return rewriteText(text);
  }

  function rewriteJsonUrls(value, depth = 0) {
    if (typeof value === 'string') return rewriteUrlValue(value);
    if (!value || typeof value !== 'object' || depth > 64) return value;
    if (Array.isArray(value)) return value.map((item) => rewriteJsonUrls(item, depth + 1));
    const out = {};
    for (const [key, item] of Object.entries(value)) out[key] = rewriteJsonUrls(item, depth + 1);
    return out;
  }

  function sendJson(res, status, value, headers = {}) {
    const body = Buffer.from(JSON.stringify(rewriteJsonUrls(value === undefined ? null : value)), 'utf8');
    res.writeHead(status, {
      'Content-Type': 'application/json; charset=utf-8',
      'Content-Length': body.length,
      'Cache-Control': 'no-store',
      'X-Content-Type-Options': 'nosniff',
      ...headers,
    });
    res.end(body);
  }

  function sendText(res, status, text, type, headers = {}) {
    const body = Buffer.from(text, 'utf8');
    res.writeHead(status, {
      'Content-Type': type,
      'Content-Length': body.length,
      'X-Content-Type-Options': 'nosniff',
      ...headers,
    });
    res.end(body);
  }

  function enqueueEvent(event) {
    if (closed) return;
    outbox.push({ seq: ++eventSeq, ...event });
    while (outbox.length > MAX_OUTBOX_EVENTS) outbox.shift();
    for (const waiter of [...pollWaiters]) waiter.wake();
  }

  // Events at or before a reader's cursor are consumed (later pages start from the current tail, so no
  // reader begins in the past); dropping them keeps the outbox flat over long sessions.
  function pruneOutbox(since) {
    let drop = 0;
    while (drop < outbox.length && outbox[drop].seq <= since) drop++;
    if (drop) outbox.splice(0, drop);
  }

  function transformBundle(source) {
    let output = source;
    output = output.replaceAll('"imageflow://render"', JSON.stringify(renderOrigin));
    output = output.replaceAll("'imageflow://render'", JSON.stringify(renderOrigin));
    output = output.replaceAll('"imageflow://editor/"', JSON.stringify(editorOrigin + '/'));
    output = output.replaceAll("'imageflow://editor/'", JSON.stringify(editorOrigin + '/'));
    // The minified desktop chunk writes `renderOrigin = scheme + "://render"` from `const scheme = "imageflow"`.
    output = output.replace(/[A-Za-z_$][\w$]*\+"[:]\/\/render"/g, JSON.stringify(renderOrigin));
    output = output.replace(/[A-Za-z_$][\w$]*\+"[:]\/\/editor\/"/g, JSON.stringify(editorOrigin + '/'));
    // The entry chunk chooses the render app by hostname (`render` / `thumbs`) in Electron.
    output = output.replace(/(?:window\.)?location\.hostname\s*===\s*["']render["']/g, 'window.location.origin===' + JSON.stringify(renderOrigin));
    return output;
  }

  function editorHtml(indexHtml) {
    // The first browser page sees every event since start; the host then keeps that document warm
    // and switches spreads through poll events. If a later page is ever served (reload/navigation),
    // start at the current tail so old select/finish commands are not replayed into the fresh page.
    const cursor = editorPageServed === 0 ? 0 : eventSeq;
    if (editorPageServed > 0) currentReady = null;
    editorPageServed++;
    const config = JSON.stringify({ secret, basePath, cursor, embedded: true, without: backend.hostWithout?.() ?? [] });
    // The bridge consumes the host config and removes it from the page (the session secret must not sit on
    // a global); the script after it restores a secret-free marker, so `window.__imageflowHost.embedded`
    // stays observable for the React app and mac/checks/editor-lifecycle.mjs.
    const injection = '<script>window.__imageflowHost=' + config + ';</script>\n    ' +
      '<script src="' + basePath + '__imageflow/bridge.js"></script>\n    ' +
      '<script>window.__imageflowHost={embedded:true};</script>\n    ';
    const match = /<script\b/i.exec(indexHtml);
    if (match) return indexHtml.slice(0, match.index) + injection + indexHtml.slice(match.index);
    const bodyEnd = indexHtml.search(/<\/body>/i);
    return bodyEnd < 0 ? indexHtml + injection : indexHtml.slice(0, bodyEnd) + injection + indexHtml.slice(bodyEnd);
  }

  function validateHost(req, port) {
    const host = req.headers.host;
    if (host !== '127.0.0.1:' + port) throw new HttpError(403, 'Request host is not allowed.');
    if (!isLoopbackAddress(req.socket.remoteAddress)) throw new HttpError(403, 'Request is not from loopback.');
  }

  function checkOrigin(req, expected, allowMissing = true) {
    const origin = req.headers.origin;
    if (origin === undefined) {
      if (allowMissing) return;
      throw new HttpError(403, 'Request origin is missing.');
    }
    if (origin !== expected) throw new HttpError(403, 'Request origin is not allowed.');
  }

  function checkSameSiteFetch(req) {
    const site = req.headers['sec-fetch-site'];
    if (site !== undefined && site !== 'same-origin' && site !== 'none') {
      throw new HttpError(403, 'Cross-site browser request is not allowed.');
    }
  }

  // The render origin is reached by the editor page's iframes (same-site: both loopback hosts, ports are no
  // part of a site) and by the host's own preview browser (no initiator). Everything cross-site is refused:
  // a stray public website must not even probe this server.
  function checkRenderSiteFetch(req) {
    const site = req.headers['sec-fetch-site'];
    if (site !== undefined && site !== 'same-origin' && site !== 'same-site' && site !== 'none') {
      throw new HttpError(403, 'Cross-site browser request is not allowed.');
    }
  }

  function requireHeaderSecret(req) {
    const provided = req.headers['x-imageflow-secret'];
    if (!safeEqual(provided, secret)) throw new HttpError(403, 'Invalid or missing session secret.');
  }

  function hasAnySecret(req, url) {
    const header = req.headers['x-imageflow-secret'];
    if (typeof header === 'string' && safeEqual(header, secret)) return true;
    const authorization = req.headers.authorization;
    if (typeof authorization === 'string' && authorization.startsWith('Bearer ') && safeEqual(authorization.slice(7), secret)) return true;
    const query = url.searchParams.get('secret');
    if (query !== null && safeEqual(query, secret)) return true;
    return false;
  }

  function requireRenderSession(req) {
    const cookies = parseCookies(req.headers.cookie);
    const header = req.headers['x-imageflow-secret'];
    if (safeEqual(cookies[cookieName], secret) || safeEqual(header, secret)) return;
    const authorization = req.headers.authorization;
    if (typeof authorization === 'string' && authorization.startsWith('Bearer ') && safeEqual(authorization.slice(7), secret)) return;
    throw new HttpError(403, 'Render origin requires the editor session.');
  }

  function readRawBody(req, limit = MAX_BODY) {
    const contentLength = Number(req.headers['content-length'] ?? 0);
    if (Number.isFinite(contentLength) && contentLength > limit) throw new HttpError(413, 'Request body is too large.');
    return new Promise((resolve, reject) => {
      const chunks = [];
      let size = 0;
      let rejected = false;
      req.on('data', (chunk) => {
        if (rejected) return;
        size += chunk.length;
        if (size > limit) {
          rejected = true;
          // Stop the upload instead of buffering the rest of an oversized body.
          req.destroy();
          reject(new HttpError(413, 'Request body is too large.'));
          return;
        }
        chunks.push(chunk);
      });
      req.on('end', () => { if (!rejected) resolve(Buffer.concat(chunks)); });
      req.on('error', (error) => { if (!rejected) reject(error); });
    });
  }

  async function readBody(req) {
    return (await readRawBody(req)).toString('utf8');
  }

  async function readJson(req) {
    const text = await readBody(req);
    if (!text) return {};
    try {
      const value = JSON.parse(text);
      if (!value || typeof value !== 'object' || Array.isArray(value)) throw new Error('not an object');
      return value;
    } catch {
      throw new HttpError(400, 'Request body must be a JSON object.');
    }
  }

  async function serveAsset(res, pathname, method) {
    if (method !== 'GET' && method !== 'HEAD') throw new HttpError(405, 'Method not allowed.');
    const name = pathname.slice('/assets/'.length);
    if (!name || !/^[A-Za-z0-9._-]+$/.test(name) || name === '.' || name === '..') throw new HttpError(404, 'Asset not found.');
    const file = join(assetsDir, name);
    if (!file.startsWith(assetsDir + sep)) throw new HttpError(404, 'Asset not found.');
    let entry = assetCache.get(name);
    if (!entry) {
      let bytes;
      try { bytes = await readFile(file); } catch { throw new HttpError(404, 'Asset not found.'); }
      let body = bytes;
      if (name.endsWith('.js')) body = Buffer.from(transformBundle(bytes.toString('utf8')), 'utf8');
      entry = { body, type: contentTypes[extname(name).toLowerCase()] || 'application/octet-stream' };
      assetCache.set(name, entry);
    }
    res.writeHead(200, {
      'Content-Type': entry.type,
      'Content-Length': entry.body.length,
      // Vite fingerprints these assets. Each run also has a fresh origin and browser profile.
      'Cache-Control': 'private, max-age=3600, immutable',
      'X-Content-Type-Options': 'nosniff',
    });
    res.end(method === 'HEAD' ? undefined : entry.body);
  }

  const bridgeValidators = {
    currentProject() {},
    renderData(args) {
      const [id] = args;
      if (typeof id !== 'string' || !id || id.length > 256) throw new HttpError(400, 'Invalid project id.');
    },
    saveProject(args) {
      const [id, files, label] = args;
      if (typeof id !== 'string' || !id || id.length > 256) throw new HttpError(400, 'Invalid project id.');
      if (!files || typeof files !== 'object' || Array.isArray(files) ||
          !files.project || typeof files.project !== 'object' || Array.isArray(files.project) ||
          !files.photoIndex || typeof files.photoIndex !== 'object' || Array.isArray(files.photoIndex)) {
        throw new HttpError(400, 'Invalid project files.');
      }
      if (label !== undefined && (typeof label !== 'string' || label.length > 500)) throw new HttpError(400, 'Invalid save label.');
    },
    history(args) {
      const [id, direction] = args;
      if (typeof id !== 'string' || !id || id.length > 256) throw new HttpError(400, 'Invalid project id.');
      if (direction !== 'undo' && direction !== 'redo') throw new HttpError(400, 'Invalid history direction.');
    },
    editorNetwork(args) {
      const [id, origins] = args;
      if (typeof id !== 'string' || !id || id.length > 256) throw new HttpError(400, 'Invalid project id.');
      if (!Array.isArray(origins) || origins.length > 100 ||
          origins.some((origin) => typeof origin !== 'string' || origin.length > 300)) throw new HttpError(400, 'Invalid origins.');
    },
    requestBookStatus(args) {
      const [project] = args;
      if (typeof project !== 'string' || !project || project.length > 256) throw new HttpError(400, 'Invalid project id.');
    },
  };

  async function callBridge(method, args) {
    const validate = Object.hasOwn(bridgeValidators, method) ? bridgeValidators[method] : undefined;
    if (!validate) throw new HttpError(404, 'Bridge method is not allowlisted.');
    if (!Array.isArray(args) || args.length > 8) throw new HttpError(400, 'Invalid bridge arguments.');
    validate(args);
    const result = await backend.call(method, args);
    return result;
  }

  function summaryOf(result) {
    if (!result || typeof result !== 'object') return undefined;
    if (typeof result.error === 'string') throw new Error(result.error);
    const value = Object.hasOwn(result, 'value') ? result.value : result;
    if (!value || typeof value !== 'object') return undefined;
    return value.summary && typeof value.summary === 'object' ? value.summary : value;
  }

  async function currentSummary() {
    const summary = summaryOf(await backend.call('currentProject', []));
    if (!summary || !summary.project) throw new Error('The editor has no open book.');
    return summary;
  }

  // The service's own list (the cover only where the book's format has one); a leftover cover in a format without one
  // is not a sheet.
  function sheetIds(summary) {
    if (Array.isArray(summary.sheets)) return summary.sheets;
    return [...(summary.project.cover ? ['.cover'] : []), ...(summary.project.spreads || []).map((spread) => spread.id)];
  }

  async function resolveSheet(sheet) {
    if (!Number.isInteger(sheet) || sheet < 0) throw new Error('sheet must be a zero-based integer.');
    const summary = await currentSummary();
    const ids = sheetIds(summary);
    const spreadId = ids[sheet];
    if (!spreadId) throw new Error('Sheet ' + sheet + ' does not exist in the open book.');
    return { spreadId, revision: typeof summary.id === 'string' ? summary.id : null, sheet };
  }

  function requestOpen(spreadId, { sheet, revision } = {}) {
    if (closed) return Promise.reject(new Error('Editor server is closed.'));
    if (disposed) return Promise.reject(new Error('Editor was disposed.'));
    if (typeof spreadId !== 'string' || !spreadId) return Promise.reject(new Error('spreadId must be a non-empty string.'));
    for (const waiter of selectRequests.values()) {
      if (waiter.spreadId === spreadId && waiter.sheet === sheet && waiter.revision === revision) return waiter.promise;
    }
    readyError = null;
    const id = ++selectSeq;
    let resolveRequest;
    let rejectRequest;
    const promise = new Promise((resolve, reject) => {
      resolveRequest = resolve;
      rejectRequest = reject;
    });
    const waiter = { id, spreadId, sheet, revision, promise, settled: false };
    waiter.resolve = (value) => {
      if (waiter.settled) return;
      waiter.settled = true;
      clearTimeout(waiter.timer);
      selectRequests.delete(id);
      resolveRequest(value);
    };
    waiter.reject = (error) => {
      if (waiter.settled) return;
      waiter.settled = true;
      clearTimeout(waiter.timer);
      selectRequests.delete(id);
      rejectRequest(error);
    };
    waiter.timer = setTimeout(() => {
      waiter.reject(new Error('Timed out waiting for spread ' + spreadId + ' to be opened.'));
    }, READY_TIMEOUT_MS);
    waiter.timer.unref?.();
    selectRequests.set(id, waiter);
    const event = { type: 'open', id, spreadId };
    if (sheet !== undefined) event.sheet = sheet;
    if (revision !== undefined) event.revision = revision;
    enqueueEvent(event);
    return promise;
  }

  function openSpread(spreadId) {
    return requestOpen(spreadId);
  }

  async function select(sheet) {
    if (closed) return Promise.reject(new Error('Editor server is closed.'));
    if (disposed) return Promise.reject(new Error('Editor was disposed.'));
    if (!Number.isInteger(sheet) || sheet < 0) {
      return Promise.reject(new Error('sheet must be a zero-based integer.'));
    }
    const resolved = await resolveSheet(sheet);
    return await requestOpen(resolved.spreadId, resolved);
  }

  function finishEditing() {
    if (closed) return Promise.reject(new Error('Editor server is closed.'));
    if (disposed) return Promise.reject(new Error('Editor was disposed.'));
    const id = ++finishSeq;
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => {
        finishRequests.delete(id);
        reject(new Error('Timed out waiting for the editor to finish and save.'));
      }, FINISH_TIMEOUT_MS);
      timer.unref?.();
      finishRequests.set(id, {
        resolve: (value) => { clearTimeout(timer); resolve(value); },
        reject: (error) => { clearTimeout(timer); reject(error); },
      });
      enqueueEvent({ type: 'finish', id });
    });
  }

  async function finish() {
    const result = await finishEditing();
    return { saved: true, ...result };
  }

  async function reload(revision) {
    if (closed) return Promise.reject(new Error('Editor server is closed.'));
    if (disposed) return Promise.reject(new Error('Editor was disposed.'));
    let target = revision;
    if (target === undefined) {
      target = (await currentSummary()).id;
    } else if (typeof target !== 'string' || !target) {
      return Promise.reject(new Error('revision must be a non-empty string.'));
    }
    const id = ++reloadSeq;
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => {
        reloadRequests.delete(id);
        reject(new Error('Timed out waiting for revision ' + target + ' to reload.'));
      }, READY_TIMEOUT_MS);
      timer.unref?.();
      reloadRequests.set(id, {
        resolve: (value) => { clearTimeout(timer); resolve(value); },
        reject: (error) => { clearTimeout(timer); reject(error); },
      });
      enqueueEvent({ type: 'reload', id, revision: target });
    });
  }

  function requestDispose() {
    if (closed) return Promise.resolve();
    if (disposed) return disposePromise ?? Promise.resolve();
    disposed = true;
    const rejection = new Error('Editor was disposed.');
    for (const waiter of [...readyWaiters]) waiter.reject(rejection);
    for (const waiter of [...selectRequests.values()]) waiter.reject(rejection);
    for (const waiter of [...finishRequests.values()]) waiter.reject(rejection);
    for (const waiter of [...reloadRequests.values()]) waiter.reject(rejection);
    if (editorPageServed === 0) return Promise.resolve();
    const id = ++disposeSeq;
    const promise = new Promise((resolve, reject) => {
      const timer = setTimeout(() => {
        disposeRequests.delete(id);
        resolve();
      }, 5000);
      timer.unref?.();
      disposeRequests.set(id, {
        resolve: () => { clearTimeout(timer); disposeRequests.delete(id); resolve(); },
        reject: (error) => { clearTimeout(timer); disposeRequests.delete(id); reject(error); },
      });
      enqueueEvent({ type: 'dispose', id });
    });
    disposePromise = promise;
    return promise;
  }

  async function dispose() {
    try {
      await requestDispose();
    } catch { /* close the server even if the browser could not confirm disposal */ }
    await close();
  }

  function waitForPollEvents(res, since, waitMs) {
    return new Promise((resolve) => {
      let settled = false;
      const finish = (events) => {
        if (settled) return;
        settled = true;
        clearTimeout(timer);
        pollWaiters.delete(waiter);
        resolve(events === null ? null : { cursor: eventSeq, events });
      };
      const waiter = {
        since,
        wake: () => {
          if (eventSeq > since) finish(outbox.filter((event) => event.seq > since));
        },
        cancel: () => finish(null),
      };
      const timer = setTimeout(() => finish(outbox.filter((event) => event.seq > since)), waitMs);
      timer.unref?.();
      pollWaiters.add(waiter);
      res.once('close', () => waiter.cancel());
    });
  }

  function ready(sheet) {
    if (closed) return Promise.reject(new Error('Editor server is closed.'));
    if (sheet !== undefined && (!Number.isInteger(sheet) || sheet < 0)) {
      return Promise.reject(new Error('sheet must be a zero-based integer.'));
    }
    if (currentReady && (sheet === undefined || currentReady.sheet === sheet)) return Promise.resolve(currentReady);
    if (readyError) return Promise.reject(new Error(readyError));
    if (currentReady && sheet !== undefined && currentReady.sheet !== sheet) {
      return Promise.reject(new Error('Sheet ' + sheet + ' is not mounted; sheet ' + currentReady.sheet + ' is.'));
    }
    return new Promise((resolve, reject) => {
      const waiter = { sheet, resolve: undefined, reject: undefined, timer: undefined };
      waiter.resolve = (value) => { clearTimeout(waiter.timer); readyWaiters.delete(waiter); resolve(value); };
      waiter.reject = (error) => { clearTimeout(waiter.timer); readyWaiters.delete(waiter); reject(error); };
      waiter.timer = setTimeout(() => {
        waiter.reject(new Error('Timed out waiting for sheet ' + (sheet === undefined ? 'mount' : sheet) + ' to be ready.'));
      }, READY_TIMEOUT_MS);
      waiter.timer.unref?.();
      readyWaiters.add(waiter);
    });
  }

  async function handleReport(body) {
    const kind = body.kind;
    if (kind === 'ready') {
      const sheet = body.sheet;
      if (!Number.isInteger(sheet) || sheet < 0) throw new HttpError(400, 'Invalid ready sheet.');
      if (typeof body.spreadId !== 'string' || !body.spreadId) throw new HttpError(400, 'Invalid ready spread id.');
      const revision = typeof body.revision === 'string' && body.revision ? body.revision : currentReady?.revision ?? null;
      currentReady = { sheet, spreadId: body.spreadId, geometry: body.geometry ?? null, revision };
      readyError = null;
      for (const waiter of [...readyWaiters]) {
        if (waiter.sheet === undefined || waiter.sheet === sheet) waiter.resolve(currentReady);
        else waiter.reject(new Error('Sheet ' + waiter.sheet + ' is not the mounted sheet (' + sheet + ').'));
      }
      const requestId = Number.isInteger(body.id) ? body.id : null;
      for (const waiter of [...selectRequests.values()]) {
        if (requestId !== null) {
          if (waiter.id !== requestId) continue;
          if (waiter.spreadId && waiter.spreadId !== body.spreadId) {
            waiter.reject(new Error('Spread ' + waiter.spreadId + ' is not the mounted spread (' + body.spreadId + ').'));
          } else if (waiter.sheet !== undefined && waiter.sheet !== null && waiter.sheet !== sheet) {
            waiter.reject(new Error('Sheet ' + waiter.sheet + ' is not the mounted sheet (' + sheet + ').'));
          } else {
            waiter.resolve(currentReady);
          }
        } else if (waiter.spreadId === body.spreadId || waiter.sheet === sheet) {
          waiter.resolve(currentReady);
        }
      }
      return { ok: true };
    }
    if (kind === 'ready-error') {
      readyError = typeof body.error === 'string' && body.error ? body.error : 'Could not mount the selected spread.';
      currentReady = null;
      for (const waiter of [...readyWaiters]) waiter.reject(new Error(readyError));
      const requestId = Number.isInteger(body.id) ? body.id : null;
      if (requestId !== null && selectRequests.has(requestId)) {
        selectRequests.get(requestId).reject(new Error(readyError));
      } else if (requestId === null) {
        for (const waiter of [...selectRequests.values()]) waiter.reject(new Error(readyError));
      }
      return { ok: true };
    }
    if (kind === 'finish') {
      const id = body.id;
      if (!Number.isInteger(id)) throw new HttpError(400, 'Invalid finish request id.');
      const waiter = finishRequests.get(id);
      if (!waiter) return { ok: true };
      finishRequests.delete(id);
      if (body.ok) {
        const summary = body.summary ?? null;
        const result = {
          sheet: Number.isInteger(body.sheet) ? body.sheet : currentReady?.sheet ?? null,
          spreadId: typeof body.spreadId === 'string' && body.spreadId ? body.spreadId : currentReady?.spreadId ?? null,
          revision: typeof body.revision === 'string' && body.revision ? body.revision : summary?.id ?? currentReady?.revision ?? null,
          summary,
        };
        if (currentReady) {
          currentReady = {
            ...currentReady,
            ...(result.spreadId ? { spreadId: result.spreadId } : {}),
            ...(Number.isInteger(result.sheet) ? { sheet: result.sheet } : {}),
            ...(result.revision ? { revision: result.revision } : {}),
          };
        }
        lastFinish = { ok: true, id, sheet: result.sheet, spreadId: result.spreadId, revision: result.revision, summaryId: summary?.id ?? null };
        // The browser keeps the document and its mounted spread visible after finish, so warm
        // select() calls can switch away from (or stay on) this sheet without a navigation.
        waiter.resolve(result);
      } else {
        const message = typeof body.error === 'string' && body.error ? body.error : 'Could not finish the editor.';
        lastFinish = { ok: false, id, error: message, ...(typeof body.revision === 'string' ? { revision: body.revision } : {}) };
        const error = new Error(message);
        if (typeof body.revision === 'string') error.revision = body.revision;
        waiter.reject(error);
      }
      return { ok: true };
    }
    if (kind === 'reload') {
      const id = body.id;
      if (!Number.isInteger(id)) throw new HttpError(400, 'Invalid reload request id.');
      const waiter = reloadRequests.get(id);
      if (!waiter) return { ok: true };
      reloadRequests.delete(id);
      if (body.ok) {
        const result = {
          sheet: Number.isInteger(body.sheet) ? body.sheet : currentReady?.sheet ?? null,
          spreadId: typeof body.spreadId === 'string' && body.spreadId ? body.spreadId : currentReady?.spreadId ?? null,
          revision: typeof body.revision === 'string' && body.revision ? body.revision : currentReady?.revision ?? null,
          geometry: body.geometry ?? currentReady?.geometry ?? null,
        };
        if (result.spreadId) currentReady = { ...result };
        lastReload = { ok: true, id, sheet: result.sheet, spreadId: result.spreadId, revision: result.revision };
        waiter.resolve(result);
      } else {
        const message = typeof body.error === 'string' && body.error ? body.error : 'Could not reload the editor.';
        lastReload = { ok: false, id, error: message, ...(typeof body.revision === 'string' ? { revision: body.revision } : {}) };
        const error = new Error(message);
        if (typeof body.revision === 'string') error.revision = body.revision;
        waiter.reject(error);
      }
      return { ok: true };
    }
    if (kind === 'dispose') {
      const id = body.id;
      if (!Number.isInteger(id)) throw new HttpError(400, 'Invalid dispose request id.');
      const waiter = disposeRequests.get(id);
      if (!waiter) return { ok: true };
      if (body.ok === false) waiter.reject(new Error(typeof body.error === 'string' && body.error ? body.error : 'Could not dispose the editor.'));
      else waiter.resolve();
      return { ok: true };
    }
    throw new HttpError(400, 'Unknown report kind.');
  }

  function controlState() {
    return {
      ready: currentReady,
      readyError,
      pendingReady: readyWaiters.size,
      finishing: finishRequests.size,
      opening: selectRequests.size,
      reloading: reloadRequests.size,
      disposing: disposeRequests.size,
      lastFinish,
      lastReload,
      closed,
      disposed,
    };
  }

  function checkRenderTarget(pathname) {
    if (!pathname.startsWith('/render/')) throw new HttpError(404, 'Not found.');
    if (pathname.length > 4096) throw new HttpError(414, 'Request path is too long.');
    let decoded;
    try { decoded = decodeURIComponent(pathname); } catch { throw new HttpError(400, 'Invalid request path.'); }
    if (decoded.includes('\0') || decoded.includes('\\') || decoded.split('/').some((segment) => segment === '..' || segment === '.')) {
      throw new HttpError(400, 'Invalid request path.');
    }
    return 'imageflow://render' + pathname;
  }

  function writeProxyResponse(res, status, headers, body) {
    const type = (headers['content-type'] || 'application/octet-stream').toLowerCase();
    // Template SVGs (and any HTML) are book content, not app code: served as documents they must not run
    // scripts or fetch anything. Loaded as <img> or fetch() sources the policy does not apply to consumers.
    const contentPolicy = type.includes('svg') || type.includes('html')
      ? { 'Content-Security-Policy': "default-src 'none'; style-src 'unsafe-inline'; img-src data:" }
      : {};
    res.writeHead(status, {
      'Content-Type': headers['content-type'] || 'application/octet-stream',
      'Content-Length': body.length,
      'X-Content-Type-Options': 'nosniff',
      ...(headers['cache-control'] ? { 'Cache-Control': headers['cache-control'] } : {}),
      ...contentPolicy,
    });
    res.end(body);
  }

  async function handleEditor(req, res) {
    validateHost(req, editorPort);
    const url = new URL(req.url, editorOrigin);
    const pathname = url.pathname;
    if (pathname === '/favicon.ico' && (req.method === 'GET' || req.method === 'HEAD')) {
      res.writeHead(204);
      res.end();
      return;
    }

    if (pathname === basePath && (req.method === 'GET' || req.method === 'HEAD')) {
      const indexHtml = await readFile(join(dist, 'index.html'), 'utf8');
      const html = editorHtml(indexHtml);
      const body = Buffer.from(html, 'utf8');
      res.writeHead(200, {
        'Content-Type': 'text/html; charset=utf-8',
        'Content-Length': body.length,
        'Cache-Control': 'no-store',
        'X-Content-Type-Options': 'nosniff',
        // Mirrors the production editor page policy (desktop/main.ts), with the real render origin in
        // place of the desktop scheme. Inline scripts stay allowed: the injected bootstrap scripts above
        // are inline (mac/checks/editor-lifecycle.mjs also serves a fixture page of inline scripts).
        'Content-Security-Policy': "default-src 'none'; script-src 'self' 'unsafe-inline'; style-src 'self' 'unsafe-inline'; font-src 'self'; connect-src 'self'; img-src 'self' data: blob: " +
          renderOrigin + '; frame-src ' + renderOrigin + "; frame-ancestors 'none'; base-uri 'none'",
        // Strict is safe for both flows that carry it: the editor page's render iframes (same-site: both
        // loopback hosts) and the host's own preview browser (a fresh top-level navigation). The cookie's
        // value stays the session secret because the app's engines set exactly that (CEFEngine/WebKitEngine).
        // No Max-Age: a book stays open for hours, and nothing sets the editor view's cookie again, so one that
        // expired would refuse the live editor's frames. A session cookie also stays out of the browser's
        // cookie file; the host removes it when the book's servers stop.
        'Set-Cookie': cookieName + '=' + secret + '; Path=/; HttpOnly; SameSite=Strict',
      });
      res.end(req.method === 'HEAD' ? undefined : body);
      return;
    }
    if (pathname.startsWith('/assets/')) {
      await serveAsset(res, pathname, req.method);
      return;
    }
    if (pathname === basePath + '__imageflow/bridge.js' && (req.method === 'GET' || req.method === 'HEAD')) {
      sendText(res, 200, bridgeSource, 'text/javascript; charset=utf-8', { 'Cache-Control': 'no-store' });
      return;
    }
    if (pathname === basePath + '__imageflow/live-editor.mjs' && (req.method === 'GET' || req.method === 'HEAD')) {
      sendText(res, 200, liveEditorSource, 'text/javascript; charset=utf-8', { 'Cache-Control': 'no-store' });
      return;
    }
    if (pathname.startsWith(basePath + '__imageflow/bridge/') && req.method === 'POST') {
      requireHeaderSecret(req);
      checkOrigin(req, editorOrigin);
      checkSameSiteFetch(req);
      const method = decodeURIComponent(pathname.slice((basePath + '__imageflow/bridge/').length));
      if (!/^[A-Za-z]+$/.test(method)) throw new HttpError(404, 'Bridge method is not allowlisted.');
      const body = await readJson(req);
      const result = await callBridge(method, body.args ?? []);
      sendJson(res, 200, { result: result === undefined ? null : result });
      return;
    }
    if (pathname === basePath + '__imageflow/poll' && req.method === 'GET') {
      requireHeaderSecret(req);
      checkOrigin(req, editorOrigin);
      checkSameSiteFetch(req);
      const rawSince = url.searchParams.get('since');
      const since = rawSince === null ? 0 : Number(rawSince);
      if (!Number.isInteger(since) || since < 0) throw new HttpError(400, 'Invalid event cursor.');
      const rawWait = url.searchParams.get('wait');
      let waitMs = 0;
      if (rawWait !== null) {
        waitMs = Number(rawWait);
        if (!Number.isInteger(waitMs) || waitMs < 0 || waitMs > MAX_POLL_WAIT_MS) throw new HttpError(400, 'Invalid poll wait.');
      }
      let events = outbox.filter((event) => event.seq > since);
      let cursor = eventSeq;
      if (!events.length && waitMs > 0) {
        const pending = await waitForPollEvents(res, since, waitMs);
        if (pending === null || closed) return;
        events = pending.events;
        cursor = pending.cursor;
      }
      sendJson(res, 200, { cursor, events });
      // This reader has everything up to `since`; consumed events can leave the outbox.
      pruneOutbox(since);
      return;
    }
    if (pathname === basePath + '__imageflow/report' && req.method === 'POST') {
      requireHeaderSecret(req);
      checkOrigin(req, editorOrigin);
      checkSameSiteFetch(req);
      const body = await readJson(req);
      sendJson(res, 200, await handleReport(body));
      return;
    }
    if (pathname === basePath + 'control/state' && req.method === 'GET') {
      checkOrigin(req, editorOrigin);
      sendJson(res, 200, controlState());
      return;
    }
    if (pathname === basePath + 'control/finish' && req.method === 'POST') {
      checkOrigin(req, editorOrigin);
      try {
        const result = await finish();
        sendJson(res, 200, result);
      } catch (error) {
        sendJson(res, 500, { error: error instanceof Error ? error.message : String(error), ...(typeof error?.revision === 'string' ? { revision: error.revision } : {}) });
      }
      return;
    }
    if (pathname === basePath + 'control/dispose' && req.method === 'POST') {
      checkOrigin(req, editorOrigin);
      try {
        await requestDispose();
        sendJson(res, 200, { ok: true, disposed: true });
      } catch (error) {
        sendJson(res, 500, { error: error instanceof Error ? error.message : String(error) });
      }
      return;
    }
    if (pathname === '/control/state' && req.method === 'GET') {
      if (!hasAnySecret(req, url)) throw new HttpError(403, 'Invalid or missing session secret.');
      checkOrigin(req, editorOrigin);
      sendJson(res, 200, controlState());
      return;
    }
    if (pathname === '/control/finish' && req.method === 'POST') {
      if (!hasAnySecret(req, url)) throw new HttpError(403, 'Invalid or missing session secret.');
      checkOrigin(req, editorOrigin);
      try {
        const result = await finish();
        sendJson(res, 200, result);
      } catch (error) {
        sendJson(res, 500, { error: error instanceof Error ? error.message : String(error), ...(typeof error?.revision === 'string' ? { revision: error.revision } : {}) });
      }
      return;
    }
    if (pathname === '/control/dispose' && req.method === 'POST') {
      if (!hasAnySecret(req, url)) throw new HttpError(403, 'Invalid or missing session secret.');
      checkOrigin(req, editorOrigin);
      try {
        await requestDispose();
        sendJson(res, 200, { ok: true, disposed: true });
      } catch (error) {
        sendJson(res, 500, { error: error instanceof Error ? error.message : String(error) });
      }
      return;
    }
    throw new HttpError(404, 'Not found.');
  }

  async function handleRender(req, res) {
    validateHost(req, renderPort);
    checkRenderSiteFetch(req);
    const url = new URL(req.url, renderOrigin);
    const pictureWrite = req.method === 'PUT' && backend.allowsPictureWrites === true &&
      /^\/render\/[a-f0-9-]{36}\/(?:picture|place)\/[a-f0-9]{64}$/.test(url.pathname);
    if (req.method !== 'GET' && req.method !== 'HEAD' && !pictureWrite) throw new HttpError(405, 'Method not allowed.');
    if (url.pathname === '/favicon.ico') {
      res.writeHead(204);
      res.end();
      return;
    }
    if (url.pathname.startsWith('/assets/')) {
      await serveAsset(res, url.pathname, req.method);
      return;
    }
    if (!url.pathname.startsWith('/render/')) throw new HttpError(404, 'Not found.');
    requireRenderSession(req);
    checkOrigin(req, renderOrigin);
    if (/^\/render\/[a-f0-9-]{36}\/?$/.test(url.pathname)) {
      // The render app's own document (sheet, inline-text, editor, etc. frames).
      if (typeof backend.frameHtml === 'function') {
        const frame = await backend.frameHtml(url, { editorOrigin, renderOrigin });
        if (frame) {
          const body = Buffer.isBuffer(frame.body) ? frame.body : Buffer.from(String(frame.body ?? ''), 'utf8');
          const headers = {};
          for (const [name, value] of Object.entries(frame.headers || {})) {
            if (typeof value === 'string') headers[name.toLowerCase()] = value;
          }
          const type = headers['content-type'] || 'text/html; charset=utf-8';
          delete headers['content-type'];
          delete headers['content-length'];
          res.writeHead(frame.status || 200, {
            'Content-Type': type,
            'Content-Length': body.length,
            'X-Content-Type-Options': 'nosniff',
            ...headers,
          });
          res.end(req.method === 'HEAD' ? undefined : body);
          return;
        }
      }
      const indexHtml = await readFile(join(dist, 'index.html'), 'utf8');
      sendText(res, 200, indexHtml, 'text/html; charset=utf-8', {
        'Cache-Control': 'no-store',
        // The same policy backend.ts serves its render frames with (renderPolicy of the production CSP).
        'Content-Security-Policy': "default-src 'none'; script-src 'self'; style-src 'self' 'unsafe-inline'; font-src 'self'; connect-src 'self'; img-src 'self' data: blob:; frame-ancestors " +
          editorOrigin + "; base-uri 'self'",
      });
      return;
    }
    const target = checkRenderTarget(url.pathname) + url.search;
    const init = { method: req.method };
    if (pictureWrite) {
      init.headers = {};
      if (typeof req.headers['content-type'] === 'string') init.headers['content-type'] = req.headers['content-type'];
      init.body = await readRawBody(req, MAX_PICTURE_BODY);
    }
    let result;
    try {
      result = await backend.fetchRender(target, init);
    } catch (error) {
      if (error instanceof HttpError) throw error;
      throw new HttpError(502, 'The render service could not serve that resource: ' + (error instanceof Error ? error.message : String(error)));
    }
    const headers = {};
    if (result.headers) for (const [name, value] of Object.entries(result.headers)) {
      if (typeof value === 'string') headers[name.toLowerCase()] = value;
    }
    const type = (headers['content-type'] || '').toLowerCase();
    let body = Buffer.isBuffer(result.body) ? result.body
      : Buffer.from(typeof result.body === 'string' ? result.body : '', 'utf8');
    const textual = type.startsWith('text/') || type.includes('json') || type.includes('javascript') ||
      type.includes('xml') || /\/data$/.test(url.pathname) || /\.(js|css|json|html|svg)$/i.test(url.pathname);
    if (textual && body.length) {
      if (type.includes('json')) {
        // The same rule as sendJson: rewrite URL values, never arbitrary user text inside the payload.
        try {
          body = Buffer.from(JSON.stringify(rewriteJsonUrls(JSON.parse(body.toString('utf8')))), 'utf8');
        } catch {
          body = Buffer.from(rewriteText(body.toString('utf8')), 'utf8');
        }
      } else {
        // Code and markup assets reference the origins as URLs by design; rewrite them textually.
        body = Buffer.from(rewriteText(body.toString('utf8')), 'utf8');
      }
    }
    writeProxyResponse(res, result.status || 200, headers, body);
  }

  let editorPort = 0;
  let renderPort = 0;
  const editorServer = http.createServer((req, res) => {
    if (closed) { res.writeHead(503); res.end(); return; }
    handleEditor(req, res).catch((error) => respondError(res, error));
  });
  const renderServer = http.createServer((req, res) => {
    if (closed) { res.writeHead(503); res.end(); return; }
    handleRender(req, res).catch((error) => respondError(res, error));
  });

  function respondError(res, error) {
    if (res.headersSent) { res.destroy?.(); return; }
    const status = error instanceof HttpError ? error.status : 500;
    const message = error instanceof Error ? error.message : String(error);
    if (status >= 500) console.error('ImageFlow editor server error:', error);
    try {
      sendJson(res, status, { error: message });
    } catch {
      try { res.writeHead(status, { 'Content-Type': 'text/plain; charset=utf-8' }); res.end(message); } catch { /* connection gone */ }
    }
  }

  await new Promise((resolve, reject) => {
    editorServer.once('error', reject);
    editorServer.listen(0, '127.0.0.1', () => { editorServer.off('error', reject); resolve(); });
  });
  try {
    await new Promise((resolve, reject) => {
      renderServer.once('error', reject);
      renderServer.listen(0, '127.0.0.1', () => { renderServer.off('error', reject); resolve(); });
    });
  } catch (error) {
    await closeServer(editorServer);
    throw error;
  }
  editorPort = editorServer.address().port;
  renderPort = renderServer.address().port;
  editorOrigin = 'http://127.0.0.1:' + editorPort;
  renderOrigin = 'http://127.0.0.1:' + renderPort;

  backend.setOrigins?.({ editorOrigin, renderOrigin, secret, cookieName });

  // Subscribe the document service's events so the browser's requestBookStatus() gets template/status/pictures events.
  let unsubscribeEvents;
  try {
    if (typeof backend.subscribe === 'function') {
      unsubscribeEvents = await backend.subscribe((channel, payload) => {
        if (channel === 'bookStatus') enqueueEvent({ type: 'event', channel: 'bookStatus', payload });
        else if (channel === 'projectChanged') enqueueEvent({ type: 'event', channel: 'projectChanged', payload });
      });
    }
  } catch (error) {
    await closeServer(editorServer);
    await closeServer(renderServer);
    throw error;
  }

  async function close() {
    if (closed) return;
    closed = true;
    disposed = true;
    const error = new Error('Editor server is closed.');
    for (const waiter of [...readyWaiters]) waiter.reject(error);
    for (const waiter of [...finishRequests.values()]) waiter.reject(error);
    for (const waiter of [...selectRequests.values()]) waiter.reject(error);
    for (const waiter of [...reloadRequests.values()]) waiter.reject(error);
    for (const waiter of [...disposeRequests.values()]) waiter.reject(error);
    for (const waiter of [...pollWaiters]) waiter.cancel();
    finishRequests.clear();
    selectRequests.clear();
    reloadRequests.clear();
    disposeRequests.clear();
    await Promise.all([closeServer(editorServer), closeServer(renderServer)]);
    if (typeof unsubscribeEvents === 'function') {
      await Promise.resolve(unsubscribeEvents()).catch(() => {});
    }
    await Promise.resolve(backend.close?.()).catch(() => {});
  }

  return {
    url: editorOrigin + basePath,
    close,
    openSpread,
    finishEditing,
    finish,
    ready,
    select,
    reload,
    dispose,
    secret,
    cookieName,
    origins: { editor: editorOrigin, render: renderOrigin },
  };
}
