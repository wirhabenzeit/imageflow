// Local HTTP bridge for the CEF / node-service editor spikes.
//
// `startEditor(backend, onSaved)` serves the built React ImageFlow editor on one loopback origin
// (`url`, ending in `/`) and the render-frame origin on a second loopback origin. The browser
// origin gets the browser-side `window.imageflow` shim from bridge.js. Allowlisted document calls
// (currentProject, renderData, saveProject, history, editorNetwork, requestBookStatus) and render
// requests are delegated to `backend`:
//   backend.call(method, args)              // bridge methods, validated here
//   backend.fetchRender(url, init)          // `{ status, headers, body }` for an imageflow://render URL
//   backend.frameHtml?(url, origins)        // optional `/render/<id>` HTML response (node-service CSP)
//   backend.subscribe?(emit)                // optional bookStatus / projectChanged event source
//   backend.setOrigins?.(origins)           // optional, called once both loopback origins exist
//   backend.close?.()                       // optional cleanup when the editor server closes
// `electronBackend(page, app)` adapts the existing hidden Playwright Electron editor page:
// imageflow://render requests go through Electron's `net.fetch`, and page.evaluate runs the API.
// `nodeBackend` (spikes/node-service) implements the same object without Electron.
//
// Returned object (the extra fields beyond { url, close } are documented deviations):
//   {
//     url,                  // editor origin + secret path, e.g. http://127.0.0.1:PORT/s/<secret>/
//     close(),              // stop both HTTP servers and reject pending waiters
//     ready(sheet?),        // resolves once `?sheet=sheet` (zero based) is mounted in the browser
//     select(sheet),        // warm-switches the existing browser document to sheet via poll, awaits ready
//     finish(),             // asks the browser (via its poll loop) to finish/save, resolves when saved
//     secret, origins,      // session secret and the two loopback origins, for harnesses/tests
//   }
//
// Browser endpoints (all under the unguessable secret base path, same-origin, Host-checked):
//   GET  <base>                        editor HTML (sets the HttpOnly session cookie used on the
//                                      render origin as well, since cookies ignore ports)
//   GET  <base>__imageflow/bridge.js   browser shim + live-editor adapter
//   GET  <base>__imageflow/live-editor.mjs
//   POST <base>__imageflow/bridge/<m>  allowlisted document calls; needs x-imageflow-secret
//   GET  <base>__imageflow/poll        browser poll loop (optional ?wait=ms long-poll); needs x-imageflow-secret
//   POST <base>__imageflow/report      ready/finish reports; needs x-imageflow-secret
//
// Parent control endpoints (GET/POST from the host):
//   GET  <base>control/state           readiness/finish state
//   POST <base>control/finish          trigger finish; waits for the saved project and returns it
//   The same routes exist at /control/state and /control/finish when `x-imageflow-secret` (or
//   `?secret=`) is supplied instead of the path token.
//
// In the CEF path `electronBackend(page, app)` wraps the hidden Playwright Electron editor page
// (with a disposable starter already open) and its ElectronApplication as in
// spikes/native-canvas/worker.mjs. In spikes/node-service/backend.ts the same backend object is
// implemented without Electron. No production files are modified.

import http from 'node:http';
import { randomBytes, timingSafeEqual } from 'node:crypto';
import { readFile, stat } from 'node:fs/promises';
import { extname, join, sep } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = fileURLToPath(new URL('../../', import.meta.url));
const bridgeSourcePath = fileURLToPath(new URL('./bridge.js', import.meta.url));
const liveEditorSourcePath = fileURLToPath(new URL('../native-canvas/live-editor.mjs', import.meta.url));
const MAX_BODY = 32 * 1024 * 1024;
const MAX_PICTURE_BODY = 64 * 1024 * 1024;
const READY_TIMEOUT_MS = 60000;
const FINISH_TIMEOUT_MS = 60000;
const MAX_POLL_WAIT_MS = 30000;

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

// Adapts the hidden Playwright Electron editor page used by spikes/native-canvas/worker.mjs --cef.
// Its behavior is the same as the original page/app path of startEditor.
export function electronBackend(page, app) {
  if (!page) throw new Error('A Playwright Electron editor page is required.');
  if (!app) throw new Error('The ElectronApplication is required.');
  let emit = null;
  return {
    kind: 'electron',
    async dist() {
      const appPath = await app.evaluate(({ app: electronApp }) => electronApp.getAppPath());
      return join(appPath, 'dist');
    },
    async call(method, args) {
      switch (method) {
        case 'currentProject':
          return page.evaluate(() => window.imageflow.currentProject());
        case 'renderData': {
          const [id] = args;
          return page.evaluate((projectId) => window.imageflow.renderData(projectId), id);
        }
        case 'saveProject': {
          const [id, files, label] = args;
          return page.evaluate(({ projectId, projectFiles, saveLabel }) =>
            window.imageflow.saveProject(projectId, projectFiles, saveLabel), { projectId: id, projectFiles: files, saveLabel: label });
        }
        case 'history': {
          const [id, direction] = args;
          return page.evaluate(({ projectId, action }) => window.imageflow.history(projectId, action), { projectId: id, action: direction });
        }
        case 'editorNetwork': {
          const [id, origins] = args;
          return page.evaluate(({ projectId, list }) => window.imageflow.editorNetwork(projectId, list), { projectId: id, list: origins });
        }
        case 'requestBookStatus': {
          const [project] = args;
          await page.evaluate((projectId) => window.imageflow.requestBookStatus(projectId), project);
          return null;
        }
        default:
          throw new Error('Bridge method is not allowlisted.');
      }
    },
    async fetchRender(url) {
      const result = await app.evaluate(async ({ net }, requestUrl) => {
        const response = await net.fetch(requestUrl, { redirect: 'error' });
        const bytes = Buffer.from(await response.arrayBuffer());
        const headers = {};
        for (const name of ['content-type', 'cache-control', 'content-disposition']) {
          const value = response.headers.get(name);
          if (value) headers[name] = value;
        }
        return { status: response.status, headers, body: bytes.toString('base64') };
      }, url);
      const headers = {};
      if (result.headers) for (const [name, value] of Object.entries(result.headers)) {
        if (typeof value === 'string') headers[name] = value;
      }
      return {
        status: result.status || 200,
        headers,
        body: Buffer.from(typeof result.body === 'string' ? result.body : '', 'base64'),
      };
    },
    async subscribe(listener) {
      emit = listener;
      const emitName = '__imageflowCefEmit_' + randomBytes(6).toString('hex');
      await page.exposeFunction(emitName, (channel, payload) => {
        if (emit) emit(channel, payload);
      });
      await page.evaluate((name) => {
        if (!window.imageflow) throw new Error('The hidden Electron editor API is not available on the page.');
        window.__imageflowCefHooks = window.__imageflowCefHooks || [];
        const emitEvent = (channel, payload) => { try { void window[name]?.(channel, payload); } catch { /* page closing */ } };
        window.__imageflowCefHooks.push(window.imageflow.onBookStatus((event) => emitEvent('bookStatus', event)));
        window.__imageflowCefHooks.push(window.imageflow.onProjectChanged((change) => emitEvent('projectChanged', change)));
      }, emitName);
      return async () => {
        emit = null;
        if (page.isClosed?.() !== true) {
          await Promise.race([
            page.evaluate(() => {
              for (const unsubscribe of window.__imageflowCefHooks || []) {
                try { if (typeof unsubscribe === 'function') unsubscribe(); } catch { /* already gone */ }
              }
              window.__imageflowCefHooks = [];
            }).catch(() => {}),
            new Promise((resolve) => { const timer = setTimeout(resolve, 2000); timer.unref?.(); }),
          ]);
        }
      };
    },
  };
}

export async function startEditor(backend, onSaved) {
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
  const bridgeSource = await readFile(bridgeSourcePath, 'utf8');
  const liveEditorSource = await readFile(liveEditorSourcePath, 'utf8');

  let editorOrigin = '';
  let renderOrigin = '';
  let closed = false;
  let currentReady = null;
  let readyError = null;
  let lastFinish = null;
  let finishSeq = 0;
  let eventSeq = 0;
  let editorPageServed = 0;
  let selectSeq = 0;
  const outbox = [];
  const readyWaiters = new Set();
  const finishRequests = new Map();
  const selectRequests = new Map();
  const pollWaiters = new Set();
  const assetCache = new Map();

  function rewriteText(text) {
    return text
      .replaceAll('imageflow://editor/', editorOrigin + '/')
      .replaceAll('imageflow://editor', editorOrigin)
      .replaceAll('imageflow://render', renderOrigin);
  }

  function sendJson(res, status, value, headers = {}) {
    const body = Buffer.from(rewriteText(JSON.stringify(value === undefined ? null : value)), 'utf8');
    res.writeHead(status, {
      'Content-Type': 'application/json; charset=utf-8',
      'Content-Length': body.length,
      'Cache-Control': 'no-store',
      ...headers,
    });
    res.end(body);
  }

  function sendText(res, status, text, type, headers = {}) {
    const body = Buffer.from(text, 'utf8');
    res.writeHead(status, { 'Content-Type': type, 'Content-Length': body.length, ...headers });
    res.end(body);
  }

  function enqueueEvent(event) {
    if (closed) return;
    outbox.push({ seq: ++eventSeq, ...event });
    for (const waiter of [...pollWaiters]) waiter.wake();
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
    const config = JSON.stringify({ secret, basePath, cursor });
    const injection = '<script>window.__imageflowCef=' + config + ';</script>\n    ' +
      '<script src="' + basePath + '__imageflow/bridge.js"></script>\n    ';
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
    if (safeEqual(cookies.if_session, secret) || safeEqual(header, secret)) return;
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
      req.on('data', (chunk) => {
        size += chunk.length;
        if (size > limit) {
          reject(new HttpError(413, 'Request body is too large.'));
          return;
        }
        chunks.push(chunk);
      });
      req.on('end', () => resolve(Buffer.concat(chunks)));
      req.on('error', reject);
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
      // Vite fingerprints these assets. Each run also has a fresh origin and CEF profile.
      'Cache-Control': 'private, max-age=3600, immutable',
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
    if ((method === 'saveProject' || method === 'history') && result?.value?.id) {
      onSaved?.(result.value.id);
    }
    return result;
  }

  function finish() {
    if (closed) return Promise.reject(new Error('Editor server is closed.'));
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

  function select(sheet) {
    if (closed) return Promise.reject(new Error('Editor server is closed.'));
    if (!Number.isInteger(sheet) || sheet < 0) {
      return Promise.reject(new Error('sheet must be a zero-based integer.'));
    }
    for (const waiter of selectRequests.values()) {
      if (waiter.sheet === sheet) return waiter.promise;
    }
    if (currentReady && currentReady.sheet === sheet && selectRequests.size === 0 && finishRequests.size === 0) {
      return Promise.resolve(currentReady);
    }
    readyError = null;
    const id = ++selectSeq;
    let resolveRequest;
    let rejectRequest;
    const promise = new Promise((resolve, reject) => {
      resolveRequest = resolve;
      rejectRequest = reject;
    });
    const waiter = { id, sheet, promise, settled: false };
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
      waiter.reject(new Error('Timed out waiting for sheet ' + sheet + ' to be selected.'));
    }, READY_TIMEOUT_MS);
    waiter.timer.unref?.();
    selectRequests.set(id, waiter);
    enqueueEvent({ type: 'select', id, sheet });
    return promise;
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
      currentReady = { sheet, spreadId: body.spreadId, geometry: body.geometry ?? null };
      readyError = null;
      for (const waiter of [...readyWaiters]) {
        if (waiter.sheet === undefined || waiter.sheet === sheet) waiter.resolve(currentReady);
        else waiter.reject(new Error('Sheet ' + waiter.sheet + ' is not the mounted sheet (' + sheet + ').'));
      }
      const requestId = Number.isInteger(body.id) ? body.id : null;
      for (const waiter of [...selectRequests.values()]) {
        if (requestId !== null) {
          if (waiter.id !== requestId) continue;
          if (waiter.sheet === sheet) waiter.resolve(currentReady);
          else waiter.reject(new Error('Sheet ' + waiter.sheet + ' is not the mounted sheet (' + sheet + ').'));
        } else if (waiter.sheet === sheet) {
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
        const result = {
          sheet: Number.isInteger(body.sheet) ? body.sheet : currentReady?.sheet ?? null,
          spreadId: typeof body.spreadId === 'string' ? body.spreadId : currentReady?.spreadId ?? null,
          saved: true,
          summary: body.summary ?? null,
        };
        lastFinish = { ok: true, id, sheet: result.sheet, spreadId: result.spreadId, summaryId: result.summary?.id ?? null };
        // The browser keeps the document and its mounted spread visible after finish, so warm
        // select() calls can switch away from (or stay on) this sheet without a navigation.
        waiter.resolve(result);
      } else {
        const message = typeof body.error === 'string' && body.error ? body.error : 'Could not finish the editor.';
        lastFinish = { ok: false, id, error: message };
        waiter.reject(new Error(message));
      }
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
      lastFinish,
      closed,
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
    res.writeHead(status, {
      'Content-Type': headers['content-type'] || 'application/octet-stream',
      'Content-Length': body.length,
      ...(headers['cache-control'] ? { 'Cache-Control': headers['cache-control'] } : {}),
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
        'Set-Cookie': 'if_session=' + secret + '; Path=/; HttpOnly; SameSite=Lax; Max-Age=3600',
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
        sendJson(res, 500, { error: error instanceof Error ? error.message : String(error) });
      }
      return;
    }
    throw new HttpError(404, 'Not found.');
  }

  async function handleRender(req, res) {
    validateHost(req, renderPort);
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
            ...headers,
          });
          res.end(req.method === 'HEAD' ? undefined : body);
          return;
        }
      }
      const indexHtml = await readFile(join(dist, 'index.html'), 'utf8');
      sendText(res, 200, indexHtml, 'text/html; charset=utf-8', { 'Cache-Control': 'no-store' });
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
      const label = backend.kind === 'electron'
        ? 'The Electron renderer could not serve that resource: '
        : 'The render service could not serve that resource: ';
      throw new HttpError(502, label + (error instanceof Error ? error.message : String(error)));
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
    if (textual && body.length) body = Buffer.from(rewriteText(body.toString('utf8')), 'utf8');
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
    if (status >= 500) console.error('ImageFlow CEF server error:', error);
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

  backend.setOrigins?.({ editorOrigin, renderOrigin });

  // Subscribe the backend's event source (the hidden Electron page in the CEF path, or the Node document
  // service) so the browser's requestBookStatus() gets template/status/pictures events.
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
    const error = new Error('Editor server is closed.');
    for (const waiter of [...readyWaiters]) waiter.reject(error);
    for (const waiter of [...finishRequests.values()]) waiter.reject(error);
    for (const waiter of [...selectRequests.values()]) waiter.reject(error);
    for (const waiter of [...pollWaiters]) waiter.cancel();
    finishRequests.clear();
    selectRequests.clear();
    await Promise.all([closeServer(editorServer), closeServer(renderServer)]);
    if (typeof unsubscribeEvents === 'function') {
      await Promise.resolve(unsubscribeEvents()).catch(() => {});
    }
    await Promise.resolve(backend.close?.()).catch(() => {});
  }

  return {
    url: editorOrigin + basePath,
    close,
    finish,
    ready,
    select,
    secret,
    origins: { editor: editorOrigin, render: renderOrigin },
  };
}
