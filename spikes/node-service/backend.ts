// Plain-Node document service backend for the native-canvas editor spike.
//
// Bundled by spikes/node-service/build.mjs with esbuild (desktop/*.ts uses parameter properties,
// which Node's strip-types cannot run directly); it keeps sharp/esbuild external. It copies
// sample/starter to a disposable temp folder, loads it with the production desktop/project.ts
// loader, saves through desktop/project-session.ts (the same updateProject + persistence path
// as desktop/main.ts channels.save/history), and serves the render-origin routes that
// desktop/main.ts serve() exposes in Electron. Undo/Redo checkpoints are the in-memory
// ProjectSession past/future stacks (no on-disk checkpoint history is consulted on reopen).

import { mkdir, mkdtemp, readFile, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { extname, join } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { randomUUID } from 'node:crypto';
import sharp from 'sharp';
import * as React from 'react';
import * as jsxRuntime from 'react/jsx-runtime';
import { copySample } from '../../desktop/sample-book.mjs';
import { assetTypes, loadProject, projectSummary, renderData } from '../../desktop/project';
import type { OpenProject } from '../../desktop/project';
import { ProjectSession } from '../../desktop/project-session';
import { photoFile } from '../../desktop/photos';
import { photosLibrary } from '../../desktop/photos-library';
import { resolveKeyedPhoto } from '../../desktop/photo-route';
import type { PhotoScopes } from '../../desktop/photo-route';
import { PreviewPictureCache, ensurePreviewPictureScope, previewPictureScope, respondPreviewPicture } from '../../desktop/preview-picture-cache';
import { renderPolicy } from '../../desktop/csp';
import { configurePersistence } from '../../desktop/persistence';
import { configureSourceStore } from '../../desktop/source-store';
import { readTemplatePreview } from '../../desktop/template-preview-file';
import { parseOrientation, upright } from '../../src/spread';
import { pageSequence } from '../../src/format';
import { layoutFootprint, swapPages } from '../../src/layouts';
import { canSwapPagesOf } from '../../src/spread-commands';
import { spreadOrder } from '../../src/spread-order';
import { chooseFormat, normalizeTemplate, runtime, templateInfo, templateSchema, unsupportedTemplate } from '../../src/template';
import type { Issue, RenderStatus, TemplateInfo } from '../../src/desktop';

const root = fileURLToPath(new URL('../../', import.meta.url));
// Same production render-frame CSP desktop/main.ts installs (non-dev value).
const productionCsp = "default-src 'none'; script-src 'self'; style-src 'self' 'unsafe-inline'; font-src 'self'; connect-src 'self'; img-src 'self' data:";
// Desktop renders editor previews through the ImageIO addon and keeps sharp for print work. The bundle
// loads that addon from the staged desktop folder (build.mjs banner); sharp remains the fallback for
// formats ImageIO does not render and for print work. Disabling libvips' operation cache and decoding
// one photo at a time keeps the worker's footprint bounded when sharp fallback jobs run.
sharp.cache(false);
sharp.concurrency(1);
const contentTypesByExt: Record<string, string> = {
  '.png': 'image/png',
  '.jpg': 'image/jpeg',
  '.jpeg': 'image/jpeg',
  '.webp': 'image/webp',
  '.gif': 'image/gif',
  '.css': 'text/css; charset=utf-8',
  '.js': 'text/javascript; charset=utf-8',
  '.json': 'application/json; charset=utf-8',
  '.html': 'text/html; charset=utf-8',
  '.svg': 'image/svg+xml',
  '.woff': 'font/woff',
  '.woff2': 'font/woff2',
  '.ttf': 'font/ttf',
  '.otf': 'font/otf',
};

type RenderSnapshot = {
  id: string;
  book: OpenProject;
  pictureSession: {
    book: { templateHash?: string };
    pictures: ReturnType<PreviewPictureCache['view']>;
    network: () => readonly string[];
    pictureScope?: string;
  };
};

type BackendResult = { status: number; headers: Record<string, string>; body: Buffer };
type RenderInit = { method?: string; headers?: Record<string, string>; body?: Buffer };

const errorMessage = (error: unknown) => error instanceof Error ? error.message : String(error);

function result(status: number, body: Buffer | string, headers: Record<string, string> = {}): BackendResult {
  const bytes = Buffer.isBuffer(body) ? body : Buffer.from(body, 'utf8');
  return { status, headers: { ...headers }, body: bytes };
}

function notFound(message = 'Not found.') {
  return result(404, message, { 'content-type': 'text/plain; charset=utf-8', 'cache-control': 'no-store' });
}

export async function createNodeBackend({ dist = join(root, 'dist') }: { dist?: string } = {}) {
  const work = await mkdtemp(join(tmpdir(), 'imageflow-node-service-'));
  const bookFolder = join(work, 'Along the coast.imageflow');
  const cache = join(work, 'cache');
  await mkdir(cache, { recursive: true });
  // Same Electron-free machine-local stores production configures under app.getPath('userData')
  // (desktop/main.ts): save journal/ledger and the source cache, both inside this disposable work folder.
  configurePersistence(join(work, 'persistence'));
  configureSourceStore(join(work, 'source-cache'));
  await copySample(join(root, 'sample', 'starter'), bookFolder);
  const loaded = await loadProject(bookFolder, cache, false, false, { previews: 'none' });
  const session = new ProjectSession(loaded);
  const photoScope = randomUUID();
  const photoEpoch = 0;
  const photoRoute = { scope: photoScope, epoch: photoEpoch };
  const photoScopes: PhotoScopes = new Map();
  const previewPictures = new PreviewPictureCache().view(randomUUID());
  const renders = new Map<string, RenderSnapshot>();
  let activeId = '';
  let editorOrigin = '';
  let renderOrigin = '';
  let closed = false;

  photoScopes.set(photoScope, (photoId, key) => {
    const current = session.book.photos.get(photoId);
    if (current?.key === key) return current;
    for (const snapshot of renders.values()) {
      const photo = snapshot.book.photos.get(photoId);
      if (photo?.key === key) return photo;
    }
    return undefined;
  });

  function activate(book: OpenProject) {
    session.book = book;
    const id = randomUUID();
    activeId = id;
    const pictureSession = {
      book: { templateHash: book.templateHash },
      pictures: previewPictures,
      network: () => [] as readonly string[],
      pictureScope: previewPictureScope([]),
    };
    renders.set(id, { id, book, pictureSession });
    // Keep the active revision and a handful of recent ones (warm frames may still ask for an older id).
    while (renders.size > 24) {
      const oldest = renders.keys().next().value;
      if (oldest === undefined || oldest === id) break;
      renders.delete(oldest);
    }
  }

  activate(session.book);

  const nativePhotos = photosLibrary();
  const imageioLoaded = !!nativePhotos && typeof nativePhotos.rendition === 'function' && typeof nativePhotos.decode === 'function';
  console.error('ImageFlow node-service photo decoder: ' + (imageioLoaded ? 'ImageIO native photos addon' : 'sharp (serialized decodes)'));

  // The editor's book-status pass normally renders the whole book in a hidden frame. Without Electron,
  // compute the declarations directly in Node from the bundled template module instead, and report a
  // minimal ready status: the editor uses the template info, pages, empty findings, flow and titles.
  // The template module expects the renderer globals; evaluate it once per template hash.
  let statusListener: ((channel: string, payload: unknown) => void) | undefined;
  const templateModules = new Map<string, Promise<{ default?: unknown }>>();
  const templateInfos = new Map<string, Promise<{ info: TemplateInfo; pages: number }>>();

  function loadTemplateModule(book: OpenProject) {
    const hash = book.templateHash ?? 'no-hash';
    let pending = templateModules.get(hash);
    if (!pending) {
      pending = (async () => {
        const bytes = book.assets.files.get('template.js');
        if (!bytes) throw new Error('The template has no compiled template.js.');
        const directory = join(work, 'template-status');
        await mkdir(directory, { recursive: true });
        const file = join(directory, (/^[a-f0-9]+$/i.test(hash) ? hash : 'template') + '.mjs');
        await writeFile(file, bytes);
        Object.assign(globalThis, { ImageFlowRuntime: runtime, ImageFlowReact: React, ImageFlowJSX: jsxRuntime });
        return await import(pathToFileURL(file).href) as { default?: unknown };
      })();
      templateModules.set(hash, pending);
      pending.catch(() => { templateModules.delete(hash); });
    }
    return pending;
  }

  function loadTemplateInfo(book: OpenProject) {
    const hash = book.templateHash ?? 'no-hash';
    const key = hash + '\0' + (book.project.format ?? '');
    let pending = templateInfos.get(key);
    if (!pending) {
      pending = (async () => {
        const loaded = await loadTemplateModule(book);
        const exported = normalizeTemplate(loaded.default);
        const unsupported = unsupportedTemplate(exported);
        if (unsupported) {
          throw new Error('Template' + (unsupported.path ? ' → ' + unsupported.path.split('.').join(' → ') : '') + ': ' + unsupported.message);
        }
        const declared = templateSchema.safeParse(exported);
        if (!declared.success) {
          const issue = declared.error.issues[0];
          throw new Error('Template' + (issue?.path?.length ? ' → ' + issue.path.join(' → ') : '') + ': ' + (issue?.message ?? 'Invalid declaration.'));
        }
        const template = chooseFormat(declared.data, book.project.format);
        if (template.id !== book.project.template.id && template.basedOn?.id !== book.project.template.id) {
          throw new Error('The template ID does not match project.json.');
        }
        const info = templateInfo(template);
        let pages = 0;
        try {
          const footprints = book.project.spreads.map((spread) => layoutFootprint(spread, template.spreads));
          pages = pageSequence(footprints, template.format).count;
        } catch { /* pages is advisory for the status shape */ }
        return { info, pages };
      })();
      templateInfos.set(key, pending);
      pending.catch(() => { templateInfos.delete(key); });
    }
    return pending;
  }

  function emitBookStatus(payload: unknown) {
    statusListener?.('bookStatus', payload);
  }

  async function requestBookStatus(project: string) {
    if (project !== activeId) return;
    try {
      const { info, pages } = await loadTemplateInfo(session.book);
      if (project !== activeId) return;
      const status: RenderStatus = {
        state: 'ready', template: info, pages, units: [],
        errors: [] as Issue[], warnings: [] as Issue[],
        flow: {}, anchors: [],
      };
      emitBookStatus({ project, type: 'template', template: info });
      emitBookStatus({ project, type: 'status', status });
      emitBookStatus({ project, type: 'pictures', pending: 0, errors: [] as Issue[] });
    } catch (error) {
      if (project !== activeId) return;
      emitBookStatus({ project, type: 'status', status: { state: 'error', message: errorMessage(error) } });
      emitBookStatus({ project, type: 'pictures', pending: 0, errors: [] as Issue[] });
    }
  }

  function summary() {
    return {
      ...projectSummary(session.book, activeId, { scope: photoScope, epoch: photoEpoch }),
      handle: session.handle,
      history: session.history,
      network: [] as string[],
    };
  }

  function emitProjectChanged() {
    statusListener?.('projectChanged', { value: summary() });
  }

  type SidebarRequest = { op?: unknown; sheet?: unknown; target?: unknown; spread?: unknown };
  type SidebarMetadata = { ids: string[]; movable: boolean[]; swappable: boolean[]; canUndo: boolean; canRedo: boolean };

  function sheetIds(book: OpenProject) {
    return [...(book.project.cover ? ['.cover'] : []), ...book.project.spreads.map((spread) => spread.id)];
  }

  async function sidebarMetadata(): Promise<SidebarMetadata> {
    const book = session.book;
    const { info } = await loadTemplateInfo(book);
    const spreads = book.project.spreads;
    const coverCount = book.project.cover ? 1 : 0;
    const ids = sheetIds(book);
    const sequence = pageSequence(spreads.map((spread) => layoutFootprint(spread, info.spreads)), info.format);
    const movable = ids.map((id, sheetIndex) => {
      if (sheetIndex < coverCount) return false;
      const start = spreadIndexById(spreads, id);
      if (start < 0) return false;
      for (let target = 0; target < spreads.length; target++) {
        if (target !== start && spreadOrder(spreads, id, target, info)) return true;
      }
      return false;
    });
    const swappable = ids.map((id, sheetIndex) => sheetIndex >= coverCount &&
      canSwapPagesOf({ spreads, template: info, sequence }, id));
    const history = session.history;
    return { ids, movable, swappable, canUndo: !!history.undo, canRedo: !!history.redo };
  }

  function spreadIndexById(spreads: OpenProject['project']['spreads'], id: string) {
    return spreads.findIndex((spread) => spread.id === id);
  }

  async function sidebarCommand(request: SidebarRequest) {
    if (!request || typeof request !== 'object') throw new Error('Invalid sidebar request.');
    const op = request.op;
    if (op !== 'move' && op !== 'swap' && op !== 'undo' && op !== 'redo' && op !== 'state') throw new Error('Unknown sidebar action.');
    const sheet = request.sheet;
    const idsBefore = sheetIds(session.book);
    if (!Number.isInteger(sheet) || (sheet as number) < 0 || (sheet as number) >= idsBefore.length) throw new Error('Invalid spread.');
    const sheetIndex = sheet as number;
    if (op === 'state') {
      return { sheet: sheetIndex, sidebar: await sidebarMetadata(), changed: false };
    }
    if (typeof request.spread !== 'string' || request.spread !== idsBefore[sheetIndex]) {
      throw new Error('The book changed. Refresh the sidebar and try again.');
    }
    const sourceId = request.spread;
    const coverCount = session.book.project.cover ? 1 : 0;
    if (sheetIndex < coverCount) {
      throw new Error(op === 'swap' ? 'The cover has no pages to swap.' : op === 'move' ? 'The cover cannot be moved.' : 'The cover has no pages to change.');
    }
    if (op === 'move') {
      const target = request.target;
      if (!Number.isInteger(target) || (target as number) < coverCount || (target as number) >= idsBefore.length) {
        throw new Error('Invalid position.');
      }
      if (target === sheetIndex) {
        return { sheet: sheetIndex, sidebar: await sidebarMetadata(), changed: false };
      }
      const { info } = await loadTemplateInfo(session.book);
      const files = structuredClone({ project: session.book.project, photoIndex: session.book.photoIndex });
      const ordered = spreadOrder(files.project.spreads, sourceId, (target as number) - coverCount, info);
      if (!ordered) {
        throw new Error('This move would put a spread where ' + info.format.label + ' does not allow it: the book must open on a single right page and close on a single left page, with full spreads between them. Spreads cannot move into or out of those ends.');
      }
      files.project.spreads = ordered;
      const next = await session.save(files, 'Spread moved');
      activate(next);
      emitProjectChanged();
      const sidebar = await sidebarMetadata();
      const selected = sidebar.ids.indexOf(sourceId);
      return { sheet: selected >= 0 ? selected : target as number, sidebar, changed: true };
    }
    if (op === 'swap') {
      const { info } = await loadTemplateInfo(session.book);
      const sequence = pageSequence(session.book.project.spreads.map((spread) => layoutFootprint(spread, info.spreads)), info.format);
      if (!canSwapPagesOf({ spreads: session.book.project.spreads, template: info, sequence }, sourceId)) {
        throw new Error('This spread has no pages to swap.');
      }
      const files = structuredClone({ project: session.book.project, photoIndex: session.book.photoIndex });
      const spread = files.project.spreads.find((item) => item.id === sourceId);
      if (!spread) throw new Error('Spread ' + sourceId + ' does not exist.');
      swapPages(spread);
      const next = await session.save(files, 'Pages swapped');
      activate(next);
      emitProjectChanged();
      const sidebar = await sidebarMetadata();
      const selected = sidebar.ids.indexOf(sourceId);
      return { sheet: selected >= 0 ? selected : sheetIndex, sidebar, changed: true };
    }
    const history = session.history;
    if (op === 'undo' && !history.undo) throw new Error('Nothing to undo.');
    if (op === 'redo' && !history.redo) throw new Error('Nothing to redo.');
    const next = await session.undo(op);
    activate(next);
    emitProjectChanged();
    const sidebar = await sidebarMetadata();
    const selected = sidebar.ids.indexOf(sourceId);
    const fallback = Math.min(sheetIndex, Math.max(0, sidebar.ids.length - 1));
    return { sheet: selected >= 0 ? selected : fallback, sidebar, changed: true };
  }

  // Edit render data as production serves it: 1400 px preview renditions. render.tsx swaps in thumbnails
  // only for its thumbs/layouts panels; view=sheet renders as view=book with full previews.
  function renderDataFor(book: OpenProject, id: string) {
    return renderData(book, id, 'edit', undefined, 'imageflow://render', photoRoute);
  }

  function currentBook(id: string) {
    if (id !== activeId) throw new Error('The book changed. Try again using the current book.');
    return session.book;
  }

  // One photo decode at a time: when a format falls back to sharp, four concurrent full-size decodes
  // from desktop/photos.ts's 4 slots retain several hundred MB in libvips/allocator arenas (measured
  // ~430 MB for the nine thumbnails of the starter, against ~150-220 MB serialized).
  let photoWork: Promise<unknown> = Promise.resolve();
  function queuedPhotoFile(...args: Parameters<typeof photoFile>) {
    const next = photoWork.then(() => photoFile(...args));
    photoWork = next.then(() => undefined, () => undefined);
    return next;
  }

  async function webResponse(response: Response): Promise<BackendResult> {
    const bytes = Buffer.from(await response.arrayBuffer());
    const headers: Record<string, string> = {};
    for (const name of ['content-type', 'cache-control', 'content-disposition']) {
      const value = response.headers.get(name);
      if (value) headers[name] = value;
    }
    return { status: response.status, headers, body: bytes };
  }

  async function photoResponse(pathname: string) {
    const keyed = await resolveKeyedPhoto(pathname, photoScopes, async (photo, rendition, priority, orientation, width) => {
      const file = await queuedPhotoFile(photo, rendition as 'thumb' | 'preview' | 'export', width, priority, orientation);
      const bytes = await readFile(file);
      const type = contentTypesByExt[extname(file).toLowerCase()] ?? 'image/jpeg';
      return new Response(new Uint8Array(bytes), { status: 200, headers: { 'Content-Type': type } });
    });
    return keyed ? await webResponse(keyed) : undefined;
  }

  function frameHtmlResponse(pathname: string, editorOriginValue: string) {
    const match = /^\/render\/([a-f0-9-]{36})\/?$/.exec(pathname);
    if (!match) return undefined;
    const snapshot = renders.get(match[1]);
    if (!snapshot) return notFound();
    ensurePreviewPictureScope(snapshot.pictureSession);
    const origin = editorOriginValue || editorOrigin || 'http://127.0.0.1';
    const policy = renderPolicy(productionCsp, []) + '; frame-ancestors ' + origin + "; base-uri 'self'";
    return { policy, snapshot };
  }

  const backend = {
    kind: 'node-service',
    allowsPictureWrites: true,
    bookFolder,
    workDirectory: work,
    get activeId() { return activeId; },
    get renderOrigin() { return renderOrigin; },

    setOrigins(origins: { editorOrigin: string; renderOrigin: string }) {
      editorOrigin = origins.editorOrigin;
      renderOrigin = origins.renderOrigin;
    },

    async subscribe(listener: (channel: string, payload: unknown) => void) {
      statusListener = listener;
      return () => { if (statusListener === listener) statusListener = undefined; };
    },

    async call(method: string, args: unknown[]) {
      switch (method) {
        case 'currentProject':
          return { value: summary() };
        case 'renderData': {
          const [id] = args as [string];
          if (id !== activeId) return null;
          const snapshot = renders.get(id) ?? { id: activeId, book: session.book };
          ensurePreviewPictureScope(renders.get(activeId)!.pictureSession);
          return renderDataFor(snapshot.book, id);
        }
        case 'saveProject': {
          const [id, files, label] = args as [string, any, string | undefined];
          try {
            currentBook(id);
            const next = await session.save(files, typeof label === 'string' ? label : 'Book edit');
            activate(next);
            return { value: summary() };
          } catch (error) {
            return { error: errorMessage(error) };
          }
        }
        case 'reload': {
          // Reload the opened book from disk, bundling its template again (the standalone service has no folder watcher).
          try {
            const next = await loadProject(bookFolder, join(work, 'cache'));
            session.adoptExternal(next);
            activate(next);
            return { value: summary() };
          } catch (error) {
            return { error: errorMessage(error) };
          }
        }
        case 'history': {
          const [id, direction] = args as [string, 'undo' | 'redo'];
          try {
            currentBook(id);
            if (direction !== 'undo' && direction !== 'redo') throw new Error('Unknown history action.');
            const next = await session.undo(direction);
            activate(next);
            return { value: summary() };
          } catch (error) {
            return { error: errorMessage(error) };
          }
        }
        case 'editorNetwork': {
          const [id] = args as [string];
          try {
            currentBook(id);
            // Offline stub: the starter declares no network origins and this service allows none.
            return { value: { origins: [] as string[] } };
          } catch (error) {
            return { error: errorMessage(error) };
          }
        }
        case 'requestBookStatus': {
          const [project] = args as [string];
          await requestBookStatus(project);
          return null;
        }
        case 'sidebar': {
          const [request] = args as [SidebarRequest];
          try {
            return { value: await sidebarCommand(request) };
          } catch (error) {
            return { error: errorMessage(error) };
          }
        }
        default:
          throw new Error('Bridge method is not allowlisted.');
      }
    },

    async frameHtml(url: URL, origins: { editorOrigin: string }) {
      const found = frameHtmlResponse(url.pathname, origins.editorOrigin);
      if (!found) return undefined;
      if (found.status === 404) return found;
      const html = await readFile(join(dist, 'index.html'), 'utf8');
      return result(200, html, {
        'content-type': 'text/html; charset=utf-8',
        'cache-control': 'no-store',
        'content-security-policy': found.policy,
      });
    },

    async fetchRender(target: string, init: RenderInit = {}): Promise<BackendResult> {
      const url = new URL(target);
      const pathname = url.pathname;
      const method = (init.method ?? 'GET').toUpperCase();
      if (!pathname.startsWith('/render/')) return notFound();

      if (pathname.startsWith('/render/photos/')) {
        if (method !== 'GET' && method !== 'HEAD') return notFound();
        const photo = await photoResponse(pathname);
        return photo ?? notFound();
      }

      const picture = /^\/render\/([a-f0-9-]{36})\/(picture|place)\/([a-f0-9]{64})$/.exec(pathname);
      if (picture) {
        const [, id, kind, hash] = picture;
        const snapshot = renders.get(id);
        if (!snapshot) return notFound();
        ensurePreviewPictureScope(snapshot.pictureSession);
        const headers = new Headers();
        if (init.headers) {
          for (const [name, value] of Object.entries(init.headers)) {
            if (typeof value === 'string') headers.set(name, value);
          }
        }
        const request = new Request('http://127.0.0.1' + pathname + url.search, {
          method,
          headers,
          body: method === 'PUT' || method === 'POST' ? init.body : undefined,
        });
        return await webResponse(await respondPreviewPicture(snapshot.pictureSession, request, kind as 'picture' | 'place', hash));
      }

      const html = frameHtmlResponse(pathname, editorOrigin);
      if (html && !('policy' in html)) return html;
      if (html && 'policy' in html) {
        const index = await readFile(join(dist, 'index.html'), 'utf8');
        return result(200, index, {
          'content-type': 'text/html; charset=utf-8',
          'cache-control': 'no-store',
          'content-security-policy': html.policy,
        });
      }

      const template = /^\/render\/([^/]+)\/template\/(.+)$/.exec(pathname);
      if (template) {
        let id: string;
        let asset: string;
        try {
          id = decodeURIComponent(template[1]);
          asset = decodeURIComponent(template[2]);
        } catch {
          return notFound();
        }
        let book: OpenProject | undefined = renders.get(id)?.book;
        if (!book) {
          for (const snapshot of renders.values()) {
            if (snapshot.book.templateHash === id) { book = snapshot.book; break; }
          }
        }
        if (!book && session.book.templateHash === id) book = session.book;
        const bytes = book?.assets.files.get(asset);
        if (!bytes) return notFound();
        return result(200, Buffer.from(bytes), {
          'content-type': assetTypes[extname(asset).toLowerCase()] ?? 'application/octet-stream',
        });
      }

      const view = /^\/render\/([a-f0-9-]{36})(?:\/(.*))?$/.exec(pathname);
      if (!view) return notFound();
      const [, id, resource = ''] = view;
      const snapshot = renders.get(id);
      if (!snapshot) return notFound();
      if (resource === 'data') {
        ensurePreviewPictureScope(snapshot.pictureSession);
        const data = renderDataFor(snapshot.book, id);
        return result(200, JSON.stringify(data), {
          'content-type': 'application/json; charset=utf-8',
          'cache-control': 'no-store',
        });
      }
      const photoMatch = /^(?:turned\/(\d+m?)\/)?(photo|proof-photo|thumb)\/([\w-]+)(?:\/([1-9]\d{0,5}))?$/.exec(resource);
      if (photoMatch) {
        if (method !== 'GET' && method !== 'HEAD') return notFound();
        const [, turned, kind, photoId, size] = photoMatch;
        const orientation = turned === undefined ? upright : parseOrientation(turned);
        if (!orientation) return notFound();
        const photo = snapshot.book.photos.get(photoId);
        if (!photo) return notFound();
        const rendition = kind === 'thumb' ? 'thumb' : kind === 'proof-photo' ? 'export' : 'preview';
        const width = size && rendition === 'export' ? Number(size) : undefined;
        const priority = rendition === 'preview' ? 0 : 1;
        const file = await queuedPhotoFile(photo, rendition, width, priority, orientation);
        const bytes = await readFile(file);
        return result(200, bytes, {
          'content-type': contentTypesByExt[extname(file).toLowerCase()] ?? 'image/jpeg',
        });
      }
      if (resource === 'template-preview') {
        const declared = url.searchParams.get('path') ?? '';
        const { file: _file, ...report } = await readTemplatePreview(join(snapshot.book.folder, 'template'), declared);
        return result(200, JSON.stringify(report), {
          'content-type': 'application/json; charset=utf-8',
          'cache-control': 'no-store',
        });
      }
      return notFound();
    },

    async close() {
      if (closed) return;
      closed = true;
      await session.close().catch(() => {});
      await rm(work, { recursive: true, force: true }).catch(() => {});
    },
  };

  return backend;
}
