// The document service behind the native app, in plain Node: no Electron process.
//
// Bundled by build.mjs with esbuild (desktop/*.ts uses parameter properties, which Node's type stripping cannot
// run). It copies sample/starter (or the book IMAGEFLOW_BOOK names) to a disposable folder, or opens the book
// IMAGEFLOW_EDIT names where it is, under the desktop app's writer lock (workspace.ts). It loads that with the
// production desktop/project.ts loader, saves through desktop/project-session.ts (the same update and persistence path as desktop/main.ts), and serves
// the render-origin routes desktop/main.ts serves in Electron. Undo and redo use the in-memory ProjectSession
// history. A change made to the book from outside the service (desktop/project-watch.ts, and the watch of its linked
// originals) loads it again and tells the page and the app. The sidebar's move, swap, undo and redo use the editor's own spreadOrder, canSwapPagesOf and swapPages;
// the layout picker's state and switches (#535) use the editor's own editorLayoutPreviews, editorLayoutChoices and
// switchLayout planner, and its preview tiles come from the same view=layouts render URL the Inspector captures.

import { mkdir, mkdtemp, readdir, readFile, rm, rmdir, stat, writeFile } from 'node:fs/promises';
import { homedir, tmpdir } from 'node:os';
import { basename, extname, join, resolve } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { randomUUID } from 'node:crypto';
import sharp from 'sharp';
import * as React from 'react';
import * as jsxRuntime from 'react/jsx-runtime';
import { assetTypes, containedPath, importIntoProject, importProvidedPhotos, loadProject, projectSummary, renderData } from '../../desktop/project';
import type { OpenProject } from '../../desktop/project';
import { ProjectSession } from '../../desktop/project-session';
import { ProjectWatcher } from '../../desktop/project-watch';
import { linkedProvider, watchLinkedFiles } from '../../desktop/providers/files';
import { createMarkdownSource, relocateSource, relinkFolder, removeSources, renameSource } from '../../desktop/source-actions';
import { photoFile } from '../../desktop/photos';
import { photosDrop } from '../../desktop/photos-drop';
import { photosLibrary, photosLibraryOf } from '../../desktop/photos-library';
import { registerProvider } from '../../desktop/providers';
import { lightroomProvider } from '../../desktop/providers/lightroom';
import { photosProvider } from '../../desktop/providers/photos';
import { LightroomBridge } from '../../desktop/lightroom/bridge';
import { launchLightroom } from '../../desktop/lightroom/launch';
import { showInLightroom } from '../../desktop/lightroom/show';
import { parseResult, selectionResultSchema } from '../../desktop/lightroom/protocol';
import { resolveKeyedPhoto } from '../../desktop/photo-route';
import type { PhotoScopes } from '../../desktop/photo-route';
import { PreviewPictureCache, ensurePreviewPictureScope, respondPreviewPicture } from '../../desktop/preview-picture-cache';
import { hostWithout, setHostWithout } from '../../desktop/host-surfaces';
import { capabilitiesFor } from '../../src/runtime-exports';
import { hashTemplateFiles, listTemplateFiles } from '../../desktop/template-hash.mjs';
import { renderPolicy } from '../../desktop/csp';
import { acquireProjectLock, configurePersistence } from '../../desktop/persistence';
import type { ProjectLock } from '../../desktop/persistence';
import { configureSourceStore, SourceStore } from '../../desktop/source-store';
import { configureSourceAccess } from '../../desktop/source-access';
import { AssetFacts } from '../../desktop/asset-facts';
import { readTemplatePreview } from '../../desktop/template-preview-file';
import { checkProject } from '../../desktop/check';
import { CheckRenditionCache } from '../../desktop/check-cache';
import { bundledFontNames } from '../../desktop/fonts';
import { finishBookPdf, printTarget, savePdf } from '../../desktop/export-pdf';
import { ServiceChromium } from './chromium';
import { createProjectWorkspace } from './workspace';
import type { ProjectWorkspace } from './workspace';
import { parseOrientation, upright } from '../../src/spread';
import { hasFacingPages, hasSingleEnds, pageLabel, pageSequence, resolveFormat, spanRequiredAt } from '../../src/format';
import { describeLayoutChange, editorLayoutChoices, editorLayoutPreviews, editorLayoutTarget, familyLayouts, layoutFootprint, pickerAxes, pickerFamily, planLayoutChange, resolveVariant, sheetLayoutLabel, swapPages, switchLayout } from '../../src/layouts';
import { captionSwitch, isParameterValue, resolveParams } from '../../src/parameters';
import type { Parameter, Parameters as ParameterSet } from '../../src/parameters';
import type { Condition, ControlItem } from '../../src/controls';
import { editorOwnedDocument } from '../../src/editor-session';
import { inspectorModel } from '../../src/inspector-model';
import { layoutPreviewKey } from '../../src/layout-preview';
import { formatSentinel, makeSentinel } from '../../src/capture-sentinel';
import { canSwapPagesOf, insertionAfter } from '../../src/spread-commands';
import { insertionProblem, spreadOrder, spreadSelectionOrder } from '../../src/spread-order';
import { continuedSpread, editorLayoutsAt, newEditorSpread, readEdit, resolveEditPath, writeEdit } from '../../src/editing';
import { assetUsage, asideText, fileExtensions, usageLabel } from '../../src/asset-usage';
import { captureWallTime, photoDate } from '../../src/photo-view';
import { propertiesOf, sourceColors } from '../../src/source-properties';
import { stripSource } from '../../src/photo-filter';
import { importFeedback } from '../../src/import-feedback';
import { isLightroomIdentifier, isPhotosIdentifier } from '../../src/source-locator';
import type { LightroomLocator, PhotoLocator, PhotosLocator } from '../../src/source-locator';
import { boxBase, coverInstance, coverSheet, projectSchema, scopeSpread, withBookFormat } from '../../src/project';
import type { PageSide, SpreadState } from '../../src/project';
import { coverLayoutsFor, resolveCover } from '../../src/cover';
import { coverTemplate } from '../../src/cover-sheet';
import { textDialect } from '../../src/dialects';
import type { SourcePlace } from '../../src/editing';
import { excerpt, sourceList, sourceTitle, words } from '../../src/source-items';
import { boxDeclaration, setItemKeys } from '../../src/photo-sets';
import type { FileSourceEntry, SourceEntry } from '../../src/source-locations';
import type { LinkedLocator } from '../../src/source-locator';
import { photoSourceName, sourceEntries, sourceFileName, sourceLinked, sourcePath } from '../../src/source-locations';
import type { PhotoSourceEntry } from '../../src/source-locations';
import type { TextReference } from '../../src/source-locations';
import { bookIndex, chooseFormat, normalizeTemplate, pageTitles, runtime, templateInfo, templateSchema, unsupportedTemplate } from '../../src/template';
import { textAssignments } from '../../src/text-assignments';
import { coverLayoutsOffered, storedCover, withDefaultCover } from '../../src/default-cover';
import type { HistoryState, ImportCounts, ImportRequest, Issue, ProjectChange, RenderStatus, TemplateInfo } from '../../src/desktop';

const root = fileURLToPath(new URL('../../', import.meta.url));
// Same production render-frame CSP desktop/main.ts installs (non-dev value).
const productionCsp = "default-src 'none'; script-src 'self'; style-src 'self' 'unsafe-inline'; font-src 'self'; connect-src 'self'; img-src 'self' data:";
// Desktop renders editor previews through the ImageIO addon and keeps sharp for print work. The bundle
// loads that addon from the staged desktop folder (build.mjs banner); sharp remains the fallback for
// formats ImageIO does not render and for print work. Disabling libvips' operation cache and decoding
// one photo at a time keeps the worker's footprint bounded when sharp fallback jobs run.
sharp.cache(false);
sharp.concurrency(1);
// The panel surfaces this app lacks (ADR 0016). Its Inspector is drawn in Swift from the template's declaration and
// mounts no family's picker component: the axes are drawn instead. `panel-editors` it has, since a custom element or
// document editor opens in the embedded page, over the sheet. Set once, before any book loads, so that render frames
// (`book.without`), the status pass below, and the embedded page (editor-server.mjs hands it to the bridge) agree.
setHostWithout(['picker-components']);
const hostCapabilities = capabilitiesFor({ without: hostWithout() });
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
  /** 'edit' frames read 1400 px preview renditions at the editor's own photo URLs; 'export' frames (print PDFs and
   *  authoring checks) read full-resolution originals, as Electron's export sessions do (document-session.ts). */
  mode: 'edit' | 'export';
  pictureSession: {
    book: { templateHash?: string };
    pictures: ReturnType<PreviewPictureCache['view']>;
    network: () => readonly string[];
    pictureScope?: string;
  };
};

type BackendResult = { status: number; headers: Record<string, string>; body: Buffer };
type RenderInit = { method?: string; headers?: Record<string, string>; body?: Buffer };

/** What the service tells the app unasked: a long job's stage progress while it runs, then the finished export's
 *  staged PDF and findings or the finished authoring check's report, and a change of the book from outside. */
type JobEvent =
  | { kind: 'progress'; text: string; done?: number; total?: number; cancel?: boolean }
  | { kind: 'exportDone'; token: string; path?: string; warnings?: Issue[]; errors?: Issue[]; error?: string; cancelled?: boolean }
  | { kind: 'checkDone'; report: unknown }
  | { kind: 'bookChanged'; change: ProjectChange };

const errorMessage = (error: unknown) => error instanceof Error ? error.message : String(error);
const bookChanged = 'The book changed. Try again using the current book.';

function result(status: number, body: Buffer | string, headers: Record<string, string> = {}): BackendResult {
  const bytes = Buffer.isBuffer(body) ? body : Buffer.from(body, 'utf8');
  return { status, headers: { ...headers }, body: bytes };
}

function notFound(message = 'Not found.') {
  return result(404, message, { 'content-type': 'text/plain; charset=utf-8', 'cache-control': 'no-store' });
}

// A real book (IMAGEFLOW_BOOK, IMAGEFLOW_EDIT) may hold Lightroom or Apple Photos pictures, which a book cannot load without their
// providers, and the import commands below can add either to any book — so the providers register for the starter
// too. Lightroom Classic connects through the same loopback bridge the Electron app starts (desktop/lightroom/bridge.ts):
// the plugin reads the port and token from ~/Library/Application Support/ImageFlow/lightroom-bridge.json, so this
// service writes exactly that file, as the app does. Only one ImageFlow holds the plugin at a time: an Electron app
// running beside this service reconnects the plugin to whoever wrote the file last. Photos pictures are read through
// PhotoKit where the addon runs; the plain Node process has no bundle, so its status is 'unsupported-build' and its
// photos show as unreadable — the app process picks and names photos for the import (BookWindowController), and this
// service writes the locators. Registered once per process; the bridge closes with the backend.
let providersRegistered = false;
let lightroom: LightroomBridge | undefined;
function registerSourceProviders(userData: string) {
  if (providersRegistered) return;
  providersRegistered = true;
  // The bridge file the plugin reads (resources/ImageFlow.lrplugin/Bridge.lua): the fixed place the Electron app writes.
  lightroom = new LightroomBridge({ file: join(userData, 'lightroom-bridge.json'), version: 'native' });
  registerProvider(lightroomProvider(lightroom));
  registerProvider(photosProvider(photosLibrary()));
}

/** The desktop app's userData folder: app.getPath('userData') for the product name ImageFlow, which the released app
 *  and a development run of Electron share (scripts/stage-desktop.mjs writes the name into both). */
function electronUserData() {
  return join(homedir(), 'Library', 'Application Support', 'ImageFlow');
}

export type BackendOptions = {
  dist?: string;
  /** A book to open a disposable copy of instead of the starter (IMAGEFLOW_BOOK, `mac/run.mjs --book PATH`). */
  book?: string;
  /** A book to open in place, under its writer lock (IMAGEFLOW_EDIT, `mac/run.mjs --edit PATH`). */
  edit?: string;
  /** The desktop app's userData folder. Tests pass a temporary one. */
  userData?: string;
};

/**
 * The book the environment asks to edit in place. IMAGEFLOW_EDIT counts only beside the marker `mac/run.mjs --edit`
 * sets with it: the variable alone, left in a shell, must never make a check or a plain run write a real book.
 */
function editFromEnvironment() {
  const edit = process.env.IMAGEFLOW_EDIT;
  if (!edit) return undefined;
  if (process.env.IMAGEFLOW_EDIT_LAUNCH === '1') return edit;
  console.error('ImageFlow document service ignores IMAGEFLOW_EDIT without `node mac/run.mjs --edit PATH`: ' + edit);
  return undefined;
}

export async function createNodeBackend({ dist = join(root, 'dist'), book: copied = process.env.IMAGEFLOW_BOOK,
  edit = editFromEnvironment(), userData = electronUserData() }: BackendOptions = {}) {
  if (copied && edit) throw new Error('Choose a book to copy (IMAGEFLOW_BOOK) or to edit in place (IMAGEFLOW_EDIT), not both.');
  const source = copied ? resolve(copied) : undefined;
  if (source && !(await stat(source).catch(() => undefined))?.isDirectory()) throw new Error('IMAGEFLOW_BOOK is not a book folder: ' + source);
  // The work folder is this service's own, made here; a book it did not create is never inside it (workspace.ts).
  const work = await mkdtemp(join(tmpdir(), 'imageflow-document-service-'));
  let workspace: ProjectWorkspace | undefined;
  // Held from before the load until close, for a book edited in place only.
  let releaseLock: ProjectLock | undefined;
  let bridgeStarted = false;
  // Only empty folders are removed here: the workspace cleans itself, and nothing else is written into the work folder.
  const removeWork = async () => {
    await workspace?.cleanup().catch((error) => console.error('ImageFlow document service could not clean its workspace:', errorMessage(error)));
    await rmdir(join(work, 'workspaces')).catch(() => {});
    await rmdir(work).catch(() => {});
  };
  const unlock = async () => {
    const release = releaseLock;
    releaseLock = undefined;
    await release?.().catch((error) => console.error('ImageFlow document service:', errorMessage(error)));
  };
  // The template modules and declarations by template hash, shared by every book this service loads.
  const templateModules = new Map<string, Promise<{ default?: unknown }>>();
  const templateInfos = new Map<string, Promise<{ info: TemplateInfo; pages: number; template: ReturnType<typeof chooseFormat> }>>();
  let loaded: OpenProject;
  let bookFolder: string;
  let cache: string;
  try {
    workspace = await createProjectWorkspace({ workRoot: work,
      ...(edit ? { projectFolder: edit } : source ? { copyFolder: source } : { bookName: 'Along the coast' }) });
    ({ bookFolder, cache } = workspace);
    // The same Electron-free machine-local stores production configures under app.getPath('userData')
    // (desktop/main.ts). A book edited in place shares the writer lock, save journal and history, and the approvals of
    // linked originals, with the desktop app; a disposable copy keeps them in its workspace.
    const persistent = workspace.mode === 'persistent';
    configurePersistence(persistent ? join(userData, 'persistence') : workspace.persistence);
    if (persistent) releaseLock = await acquireProjectLock(bookFolder);
    configureSourceStore(workspace.sourceCache);
    configureSourceAccess(join(persistent ? userData : workspace.root, 'source-access'));
    registerSourceProviders(userData);
    // The plugin connects while the service runs, exactly as it does to the Electron app; a book that holds no
    // Lightroom photos asks it for nothing (the bridge only polls the photos a book tracks).
    bridgeStarted = true;
    await lightroom?.start().catch((error) => console.error('ImageFlow document service could not start the Lightroom bridge:', errorMessage(error)));
    loaded = await loadProject(bookFolder, cache, false, false, { previews: 'none' });
  } catch (error) {
    // A failed start must leak neither the work folder nor the book's writer lock.
    if (bridgeStarted) await lightroom?.stop().catch(() => {});
    if (releaseLock) await AssetFacts.release(bookFolder!).catch(() => {});
    await unlock();
    await removeWork();
    throw error;
  }
  const session = new ProjectSession(loaded);
  const photoScope = randomUUID();
  const photoEpoch = 0;
  const photoRoute = { scope: photoScope, epoch: photoEpoch };
  const photoScopes: PhotoScopes = new Map();
  const previewPictures = new PreviewPictureCache().view(randomUUID());
  const renders = new Map<string, RenderSnapshot>();
  // The network origins each template loaded here declares and may reach (ADR 0006), by its hash: the built-in
  // templates and the template versions earlier releases shipped are trusted, like Electron's library trust; other
  // templates get none until the native app has a trust store. Set by prepareNetwork before a book is shown.
  const network = new Map<string, readonly string[]>();
  let activeId = '';
  let editorOrigin = '';
  let renderOrigin = '';
  // The editor session's secret, handed over with the origins: the service's own Chromium renders carry it as
  // the `if_session` cookie the render origin requires.
  let renderSecret = '';
  let closed = false;
  // Long jobs (a print export, an authoring check) and outside changes of the book report to this one listener; the
  // worker turns each event into a protocol line for the app. The book state of a command rides its reply instead.
  let jobListener: ((event: JobEvent) => void) | undefined;

  photoScopes.set(photoScope, (photoId, key) => {
    const current = session.book.photos.get(photoId);
    if (current?.key === key) return current;
    for (const snapshot of renders.values()) {
      const photo = snapshot.book.photos.get(photoId);
      if (photo?.key === key) return photo;
    }
    return undefined;
  });

  // Notices changes of the book folder from outside, tells them from this service's writes, and loads the book again
  // while it holds the mutation queue.
  const watcher = new ProjectWatcher({
    // A new object for every published revision.
    revision: () => renders.get(activeId),
    closing: () => closed,
    gone: () => closed,
    busy: () => pendingMutations > 0,
    claim,
    inputs: () => session.inputs,
    load: loadBook,
    adopt(book) {
      adoptBook(book);
      return summary();
    },
    notify: publishOutsideChange,
  });

  // The revisions published since project.json or photos.json last changed from outside. A command that names sheets
  // by their index and carries an older revision was chosen against sheets that may no longer be there.
  const sinceOutsideChange = new Set<string>();
  function requireCurrentSheets(revision: unknown) {
    if (revision !== undefined && !sinceOutsideChange.has(revision as string)) throw new Error(bookChanged);
  }

  // The load of a book to show: whatever must be ready before it can be shown belongs here. Safe for a load that
  // is then thrown away.
  async function loadBook(folder: string) {
    // The same load options as the initial load: no read-only pinning, no source pinning, no previews.
    const book = await loadProject(folder, cache, false, false, { previews: 'none' });
    await prepareNetwork(book);
    return book;
  }

  /** Publishes a book loaded from disk, which may have been changed outside this service's history. */
  function adoptBook(book: OpenProject) {
    const { manifests } = session.book;
    if (!book.manifests['project.json'].equals(manifests['project.json']) ||
        !book.manifests['photos.json'].equals(manifests['photos.json'])) sinceOutsideChange.clear();
    session.adoptExternal(book);
    activate(book);
  }

  // The page hears it as Electron's editor does, the app as an unrequested line.
  function publishOutsideChange(change: ProjectChange) {
    statusListener?.('projectChanged', change);
    jobListener?.({ kind: 'bookChanged', change });
  }

  function activate(book: OpenProject) {
    session.book = book;
    const id = randomUUID();
    activeId = id;
    sinceOutsideChange.add(id);
    renders.set(id, { id, book, mode: 'edit', pictureSession: makePictureSession(book) });
    // Keep the active revision and a handful of recent ones (warm frames may still ask for an older id).
    while (renders.size > 24) {
      const oldest = renders.keys().next().value;
      if (oldest === undefined || oldest === id) break;
      renders.delete(oldest);
    }
    watcher.published();
    watchLinkedSources(book);
  }

  // Linked originals outside the book are watched where they are, as Electron's DocumentSession.watchLinkedSources
  // does for files (ADR 0011). Photos of Apple Photos and Lightroom Classic are not watched here.
  let linkedWatch: { signature: string; stop: () => void } | undefined;
  let linkedGeneration = 0;
  let linkedTimer: ReturnType<typeof setTimeout> | undefined;
  // What the watch has reported and no reload has read yet.
  const linkedChanges = new Set<string>();

  function watchLinkedSources(book: OpenProject) {
    const generation = ++linkedGeneration;
    void (async () => {
      const watched = sourceEntries(book).filter((source) => book.sources?.[source.key]?.state !== 'unapproved');
      const photos = watched.filter((source): source is PhotoSourceEntry => source.kind === 'photo' && source.locator.provider === 'linked');
      const linked = watched.filter((source): source is FileSourceEntry => source.kind !== 'photo' && source.linked);
      const store = photos.length || linked.length ? await SourceStore.forBook(book.folder, cache) : undefined;
      // What was last read of each source, so a change between that and the watch starting is seen too.
      const known = (source: SourceEntry) =>
        book.sources?.[source.key]?.state === 'available' ? store?.observed(source.key) : undefined;
      const files = linked.map((source) => ({ id: source.key, source, known: known(source) }));
      const refs = photos.map((source) => {
        const revision = known(source);
        return { id: source.id, locator: source.locator as LinkedLocator, known: revision ? { revision } : undefined };
      });
      const signature = JSON.stringify([files, refs]);
      if (closed || generation !== linkedGeneration || signature === linkedWatch?.signature) return;
      linkedWatch?.stop();
      // Each changed source by its input path (`@markdown/<id>`, `@photo/<id>`).
      const changed = (paths: string[]) => {
        for (const path of paths) {
          session.inputs.invalidate(path);
          linkedChanges.add(path);
        }
        scheduleLinkedReload();
      };
      const stops = [watchLinkedFiles(book.folder, files, (keys) => changed(keys.map((key) => '@' + key.replace(':', '/')))),
        ...(refs.length ? [linkedProvider.watch(book.folder, refs, (ids) => changed(ids.map((id) => '@photo/' + id)))] : [])];
      linkedWatch = { signature, stop: () => stops.forEach((stop) => stop()) };
    })().catch((error) => publishOutsideChange({ error: errorMessage(error) }));
  }

  function scheduleLinkedReload() {
    clearTimeout(linkedTimer);
    linkedTimer = setTimeout(() => void serializedMutation(async () => {
      // Queued before the book closed: nothing is loaded once its sources and lock are being given up.
      if (closed || !linkedChanges.size) return;
      // Changed photos alone leave the editor's controls as they are while it renders them (quiet).
      const quiet = [...linkedChanges].every((path) => path.startsWith('@photo/'));
      linkedChanges.clear();
      publishOutsideChange({ building: true, ...(quiet ? { photos: true, quiet: true } : {}) });
      try {
        adoptBook(await loadBook(bookFolder));
        publishOutsideChange({ value: summary() });
      } catch (error) {
        publishOutsideChange({ error: errorMessage(error) });
      }
    }).catch(() => { /* the service is closing */ }), 220);
  }

  activate(session.book);
  // Watched from the moment the book was read, so edits made while the app is still starting are not missed.
  watcher.watch(session.book.folder);

  function originsFor(book: OpenProject) {
    return network.get(book.templateHash ?? '') ?? [];
  }

  // The picture session every render snapshot shares: the previews the editor captured, scoped to the origins the
  // book may reach now. Its scope is initialized lazily, once prepareNetwork has decided them.
  function makePictureSession(book: OpenProject) {
    return {
      book: { templateHash: book.templateHash },
      pictures: previewPictures,
      network: () => originsFor(book),
    };
  }

  // The headless Chromium the service's own long jobs (print export, authoring check) render in, started on
  // first use and closed with the backend.
  const serviceChromium = new ServiceChromium();

  const nativePhotos = photosLibrary();
  const imageioLoaded = !!nativePhotos && typeof nativePhotos.rendition === 'function' && typeof nativePhotos.decode === 'function';
  console.error('ImageFlow document service photo decoder: ' + (imageioLoaded ? 'ImageIO native photos addon' : 'sharp (serialized decodes)'));

  // The editor's book-status pass normally renders the whole book in a hidden frame. Without Electron,
  // compute the declarations directly in Node from the bundled template module instead, and report a
  // minimal ready status: the editor uses the template info, pages, empty findings, flow and titles.
  // The template module expects the renderer globals; evaluate it once per template hash.
  let statusListener: ((channel: string, payload: unknown) => void) | undefined;

  // Writes the book's compiled template.js under `name` and imports it with the renderer globals installed.
  function importTemplateModule(book: OpenProject, name: string): Promise<{ default?: unknown }> {
    return (async () => {
      const bytes = book.assets.files.get('template.js');
      if (!bytes) throw new Error('The template has no compiled template.js.');
      const directory = join(cache, 'template-status');
      await mkdir(directory, { recursive: true });
      const file = join(directory, name + '.mjs');
      await writeFile(file, bytes);
      Object.assign(globalThis, { ImageFlowRuntime: { ...runtime, capabilities: hostCapabilities }, ImageFlowReact: React, ImageFlowJSX: jsxRuntime });
      return await import(pathToFileURL(file).href) as { default?: unknown };
    })();
  }

  function loadTemplateModule(book: OpenProject) {
    const hash = book.templateHash;
    if (hash !== undefined) {
      let pending = templateModules.get(hash);
      if (!pending) {
        // Node caches ESM modules by URL, so the file name must be as stable as the cache key: a non-hex
        // hash still gets a name of its own, never one a later load with the same key could overwrite.
        pending = importTemplateModule(book, /^[a-f0-9]+$/i.test(hash) ? hash : 'template-' + randomUUID());
        templateModules.set(hash, pending);
        pending.catch(() => { if (templateModules.get(hash) === pending) templateModules.delete(hash); });
      }
      return pending;
    }
    // Without a template hash there is no content-stable key to cache by. Import a uniquely named copy on
    // every load, so Node's ESM module cache cannot hand back a stale module after the book's template
    // changed on disk behind a reload.
    return importTemplateModule(book, 'template-' + randomUUID());
  }

  function computeTemplateInfo(book: OpenProject) {
    return (async () => {
      const loaded = await loadTemplateModule(book);
      const exported = normalizeTemplate(loaded.default);
      const unsupported = unsupportedTemplate(exported, hostCapabilities);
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
      return { info, pages, template };
    })();
  }

  function loadTemplateInfo(book: OpenProject) {
    const hash = book.templateHash;
    if (hash !== undefined) {
      const key = hash + '\0' + (book.project.format ?? '');
      let pending = templateInfos.get(key);
      if (!pending) {
        pending = computeTemplateInfo(book);
        templateInfos.set(key, pending);
        pending.catch(() => { if (templateInfos.get(key) === pending) templateInfos.delete(key); });
      }
      return pending;
    }
    // Without a template hash nothing keys this cache to the content: compute fresh, so a reloaded book's
    // changed template is not reported from a stale entry.
    return computeTemplateInfo(book);
  }

  // A book whose format offers an exterior cover always has one (src/default-cover.ts): the book's first sheet, in the
  // first cover layout, possibly empty. The session holds the book as its file has it; what the sidebar, the canvas list
  // and the commands read is this completion of it, made in memory (as App.tsx's summary is). A save writes the cover only
  // once an edit changed it (saveBook, storedCover), never because the book was opened. A book whose template will not
  // load is shown as it saved.
  const completions = new WeakMap<OpenProject, OpenProject>();
  async function shown(book: OpenProject): Promise<OpenProject> {
    const kept = completions.get(book);
    if (kept) return kept;
    let view = book;
    try {
      const { info } = await loadTemplateInfo(book);
      const project = withDefaultCover(book.project, info);
      if (project !== book.project) view = { ...book, project };
    } catch { /* shown as saved */ }
    completions.set(book, view);
    return view;
  }
  // The book's files to edit: the completed project (an edit can fill the cover a book has only in memory).
  async function editableFiles() {
    const book = await shown(session.book);
    return structuredClone({ project: book.project, photoIndex: book.photoIndex });
  }
  // Saves an edit of editableFiles(): the cover is written only when the edit changed it (storedCover), so an edit of
  // anything else leaves a book saved without one as it was, and an edit of nothing writes nothing.
  async function saveBook(files: { project: OpenProject['project']; photoIndex: OpenProject['photoIndex'] }, label: string) {
    const saved = session.book.project;
    try {
      const { info } = await loadTemplateInfo(session.book);
      files = { ...files, project: storedCover(withDefaultCover(files.project, info), saved, info) };
    } catch { /* a book whose template will not load saves what the edit made */ }
    if (JSON.stringify(files.project) === JSON.stringify(saved) && JSON.stringify(files.photoIndex) === JSON.stringify(session.book.photoIndex)) return session.book;
    return session.save(files, label);
  }

  // The names the layouts give their sheets (`title`: a calendar page's month, a chapter's name), keyed by spread ID:
  // what the render publishes as `titles` (render.tsx pageTitles) and the Electron sidebar prefers over a layout's
  // label (App.tsx label). They come from the same function over the book as it is now, so a change that renames a
  // sheet — another month, another text — renames its row on the next sidebar state.
  const sheetTitleCache = new WeakMap<OpenProject, Promise<Record<string, string>>>();
  function sheetTitles(book: OpenProject): Promise<Record<string, string>> {
    let titles = sheetTitleCache.get(book);
    if (!titles) {
      titles = (async () => {
        try {
          const { template } = await loadTemplateInfo(book);
          const sequence = pageSequence(book.project.spreads.map((spread) => layoutFootprint(spread, template.spreads)), template.format);
          const data = renderDataFor(book, activeId);
          const { positions } = textAssignments(data, template);
          const index = { ...bookIndex(data, template, sequence), lookups: new Map() };
          return pageTitles(data, template, sequence, index, positions);
        } catch (error) {
          // A template that cannot name its sheets leaves them with their layouts' labels, as a failed render does.
          console.error('ImageFlow document service could not read the sheet titles:', errorMessage(error));
          return {};
        }
      })();
      sheetTitleCache.set(book, titles);
    }
    return titles;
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
      network: [...originsFor(session.book)],
    };
  }

  function emitProjectChanged() {
    statusListener?.('projectChanged', { value: summary() });
  }

  type SidebarRequest = { op?: unknown; sheet?: unknown; target?: unknown; spread?: unknown; format?: unknown; revision?: unknown };
  type SidebarHistory = { canUndo: boolean; canRedo: boolean; undo?: string; redo?: string; reset?: HistoryState['reset'] };
  /** One sheet's label as the Electron sidebar shows it: its printed pages and what it shows (layout or title). */
  type SidebarSheetLabel = { pages: string; name: string };
  /** Whether each quick action may run on a sheet: add anchored after it, duplicate, delete, move up or down. */
  type SidebarSheetActions = { add: boolean; duplicate: boolean; delete: boolean; up: boolean; down: boolean; start: boolean; end: boolean };
  /** The book facts the sidebar's header shows: its title, its page and spread counts, and its cover entry. */
  type SidebarBook = {
    title: string;
    pages: number;
    spreads: number;
    /** 'laid-out' the format has an exterior cover, which the book always has, in a layout (the default one while the
     * book chose none); 'none' the format has no exterior cover, so the sidebar lists no cover entry. */
    cover: 'laid-out' | 'none';
    /** The cover layout's label; null without a cover. */
    coverLabel: string | null;
  };
  /** The layouts a sheet's context menu offers (Electron's spread menu, Change Layout), and the one it shows now. */
  type SidebarSheetLayouts = { current: string | null; choices: { id: string; label: string }[] };
  type SidebarMetadata = {
    ids: string[]; movable: boolean[]; swappable: boolean[];
    labels: SidebarSheetLabel[]; actions: SidebarSheetActions[]; layouts: SidebarSheetLayouts[]; book: SidebarBook;
    canUndo: boolean; canRedo: boolean;
  };
  type SidebarResult = {
    sheet: number;
    sidebar: SidebarMetadata;
    changed: boolean;
    revision: string;
    affectedSpreadIDs: string[];
    history: SidebarHistory;
  };

  function historyMetadata(): SidebarHistory {
    const history = session.history;
    return {
      canUndo: !!history.undo,
      canRedo: !!history.redo,
      ...(history.undo ? { undo: history.undo } : {}),
      ...(history.redo ? { redo: history.redo } : {}),
      ...(history.reset ? { reset: history.reset } : {}),
    };
  }

  function sidebarResult(sheet: number, sidebar: SidebarMetadata, changed: boolean, affectedSpreadIDs: string[]): SidebarResult {
    // activeId is the revision of the book now loaded, set by activate() after every mutation.
    return { sheet, sidebar, changed, revision: activeId, affectedSpreadIDs, history: historyMetadata() };
  }

  // The cover layouts this book's format offers (App.tsx coverLayouts): what its cover entry can choose among.
  function coverLayoutsOf(info: TemplateInfo) {
    return coverLayoutsFor(info.coverLayouts, info.formatId);
  }

  // Whether this book's format has an exterior cover at all: its template declares cover layouts for the format and
  // the cover geometry resolves (App.tsx coverGeometry). The book then has the cover, laid out (withDefaultCover).
  function coverAvailable(project: OpenProject['project'], info: TemplateInfo, interiorPages: number) {
    if (!Object.keys(coverLayoutsOffered(project, info)).length) return false;
    try {
      const cover = info.coverFormats && Object.hasOwn(info.coverFormats, info.formatId) ? info.coverFormats[info.formatId] : undefined;
      return resolveCover({ interior: info.format, cover }, interiorPages).status !== 'unavailable';
    } catch { /* a format whose cover cannot be resolved lists no cover entry */ }
    return false;
  }

  // The book's sheets in sidebar order: the exterior cover when this format has one, then the spreads (Electron's
  // tileIds), so every sheet index — the sidebar's rows, the canvas's sheets, the commands that name one — counts it
  // the same way.
  async function sheetIds(saved: OpenProject): Promise<string[]> {
    const book = await shown(saved);
    let available = !!book.project.cover;
    try {
      const { info } = await loadTemplateInfo(book);
      const pages = pageSequence(book.project.spreads.map((spread) => layoutFootprint(spread, info.spreads)), info.format).count;
      available = coverAvailable(book.project, info, pages) && !!book.project.cover;
    } catch { /* a book whose template will not load keeps its saved cover state as the cover entry */ }
    return [...(available ? ['.cover'] : []), ...book.project.spreads.map((spread) => spread.id)];
  }

  // The sidebar's own book facts: title, "32 pages · 17 spreads", and the cover entry's label.
  function sidebarBook(book: OpenProject, info: TemplateInfo, pages: number): SidebarBook {
    const spreads = book.project.spreads.length;
    const layouts = coverLayoutsOf(info);
    const coverLabel = book.project.cover && Object.hasOwn(layouts, book.project.cover.definition)
      ? layouts[book.project.cover.definition].label : null;
    const cover: SidebarBook['cover'] = coverAvailable(book.project, info, pages) && book.project.cover ? 'laid-out' : 'none';
    return { title: book.project.title, pages, spreads, cover, coverLabel };
  }

  // Whether the sheet at spread index `at` is one of the format's single opening or closing pages
  // (spreadCommandState fixedEnd): neither can be duplicated, because the book has one of each.
  function fixedEndAt(info: TemplateInfo, sequence: ReturnType<typeof pageSequence>, at: number) {
    return hasSingleEnds(info.format) && ['left', 'right'].includes(sequence.spreads[at]?.span ?? '');
  }

  async function sidebarMetadata(): Promise<SidebarMetadata> {
    const book = await shown(session.book);
    const { info } = await loadTemplateInfo(book);
    const spreads = book.project.spreads;
    const ids = await sheetIds(book);
    const coverCount = ids[0] === '.cover' ? 1 : 0;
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
    const bookInfo = sidebarBook(book, info, sequence.count);
    const titles = await sheetTitles(book);
    // One label per sheet, the Electron tile's two spans: its printed pages and what names it: the title its layout
    // gave it in the last render (a calendar page's month), else the layout's label (App.tsx pagesLabel + label; both
    // pages' names joined when a sheet shows two).
    const labels: SidebarSheetLabel[] = ids.map((id, sheetIndex) => {
      if (sheetIndex < coverCount) {
        return { pages: 'Cover', name: bookInfo.coverLabel ?? '' };
      }
      const spread = spreads[spreadIndexById(spreads, id)];
      return {
        pages: pageLabel(sequence.spreads[sheetIndex - coverCount]?.page ?? {}),
        name: !spread ? '' : (Object.hasOwn(titles, id) ? titles[id] : undefined) ??
          sheetLayoutLabel(info.spreads, spread) ?? spread.definition ?? 'Spread ' + (sheetIndex - coverCount + 1),
      };
    });
    // The quick actions the Electron "Spreads" row and the right-click menu offer, per sheet
    // (src/spread-commands spreadCommandState for one selected spread).
    const actions: SidebarSheetActions[] = ids.map((id, sheetIndex) => {
      if (sheetIndex < coverCount) return { add: false, duplicate: false, delete: false, up: false, down: false, start: false, end: false };
      const at = spreadIndexById(spreads, id);
      if (at < 0) return { add: false, duplicate: false, delete: false, up: false, down: false, start: false, end: false };
      const anchor = spreads[at];
      const add = editorLayoutsAt(info.spreads, info.format,
        { index: insertionAfter(anchor, spreads, info), count: spreads.length + 1 }).length > 0;
      return {
        add,
        duplicate: !fixedEndAt(info, sequence, at),
        delete: true,
        up: !!spreadSelectionOrder(spreads, [id], 'up', info),
        down: !!spreadSelectionOrder(spreads, [id], 'down', info),
        start: !!spreadSelectionOrder(spreads, [id], 'start', info),
        end: !!spreadSelectionOrder(spreads, [id], 'end', info),
      };
    });
    // The layouts each spread's menu offers under Change Layout, as the Electron spread menu lists them
    // (App.tsx spreadMenu: editorLayoutPreviews, labelled by the layout), for the page a split sheet's menu names.
    const layouts: SidebarSheetLayouts[] = ids.map((id, sheetIndex) => {
      const at = spreadIndexById(spreads, id);
      const spread = spreads[at];
      if (sheetIndex < coverCount || !spread) return { current: null, choices: [] };
      const page = spread.split ? 'left' : undefined;
      const choices = editorLayoutPreviews(info.spreads, spread, info.layoutFamilies ?? {}, info.format, { index: at, count: spreads.length }, page)
        .map((choice) => ({ id: choice, label: info.spreads[choice].label }));
      return { current: (spread.split ? scopeSpread(spread, 'left')?.definition : spread.definition) || null, choices };
    });
    const history = historyMetadata();
    return { ids, movable, swappable, labels, actions, layouts, book: bookInfo,
      canUndo: history.canUndo, canRedo: history.canRedo };
  }

  function spreadIndexById(spreads: OpenProject['project']['spreads'], id: string) {
    return spreads.findIndex((spread) => spread.id === id);
  }

  async function sidebarCommand(request: SidebarRequest) {
    if (!request || typeof request !== 'object') throw new Error('Invalid sidebar request.');
    const op = request.op;
    if (op !== 'move' && op !== 'swap' && op !== 'undo' && op !== 'redo' && op !== 'state' &&
        op !== 'add' && op !== 'duplicate' && op !== 'delete' && op !== 'start' && op !== 'end' && op !== 'format') throw new Error('Unknown sidebar action.');
    const sheet = request.sheet;
    const idsBefore = await sheetIds(session.book);
    if (!Number.isInteger(sheet) || (sheet as number) < 0 || (sheet as number) >= idsBefore.length) throw new Error('Invalid spread.');
    const sheetIndex = sheet as number;
    if (op === 'state') {
      return sidebarResult(sheetIndex, await sidebarMetadata(), false, []);
    }
    if (typeof request.spread !== 'string' || request.spread !== idsBefore[sheetIndex]) {
      throw new Error('The book changed. Refresh the sidebar and try again.');
    }
    const sourceId = request.spread;
    const coverCount = idsBefore[0] === '.cover' ? 1 : 0;
    if (sheetIndex < coverCount && op !== 'undo' && op !== 'redo' && op !== 'format') {
      throw new Error('The cover is not one of the spreads.');
    }
    if (op === 'format') return await changeFormatCommand(request.format, sourceId, sheetIndex, idsBefore);
    if (op === 'start' || op === 'end') {
      // Move to Start / Move to End, as the Electron menu runs them (spreadSelectionOrder), which tries the nearest
      // position a format's fixed opening and closing pages allow.
      const { info } = await loadTemplateInfo(session.book);
      const files = await editableFiles();
      const ordered = spreadSelectionOrder(files.project.spreads, [sourceId], op, info);
      if (!ordered) throw new Error('This spread cannot move to the ' + (op === 'start' ? 'start' : 'end') + ' of the book.');
      files.project.spreads = ordered;
      const next = await saveBook(files, 'Spread moved');
      activate(next);
      emitProjectChanged();
      const sidebar = await sidebarMetadata();
      const selected = sidebar.ids.indexOf(sourceId);
      const affectedSpreadIDs = sidebar.ids.filter((id, index) => idsBefore[index] !== id);
      return sidebarResult(selected >= 0 ? selected : sheetIndex, sidebar, true, affectedSpreadIDs);
    }
    if (op === 'move') {
      const target = request.target;
      if (!Number.isInteger(target) || (target as number) < coverCount || (target as number) >= idsBefore.length) {
        throw new Error('Invalid position.');
      }
      if (target === sheetIndex) {
        return sidebarResult(sheetIndex, await sidebarMetadata(), false, []);
      }
      const { info } = await loadTemplateInfo(session.book);
      const files = await editableFiles();
      const ordered = spreadOrder(files.project.spreads, sourceId, (target as number) - coverCount, info);
      if (!ordered) {
        throw new Error('This move would put a spread where ' + info.format.label + ' does not allow it: the book must open on a single right page and close on a single left page, with full spreads between them. Spreads cannot move into or out of those ends.');
      }
      files.project.spreads = ordered;
      const next = await saveBook(files, 'Spread moved');
      activate(next);
      emitProjectChanged();
      const sidebar = await sidebarMetadata();
      const selected = sidebar.ids.indexOf(sourceId);
      // Every spread whose position changed can change page numbers and template output.
      const affectedSpreadIDs = sidebar.ids.filter((id, index) => idsBefore[index] !== id);
      return sidebarResult(selected >= 0 ? selected : target as number, sidebar, true, affectedSpreadIDs);
    }
    if (op === 'swap') {
      const { info } = await loadTemplateInfo(session.book);
      const sequence = pageSequence(session.book.project.spreads.map((spread) => layoutFootprint(spread, info.spreads)), info.format);
      if (!canSwapPagesOf({ spreads: session.book.project.spreads, template: info, sequence }, sourceId)) {
        throw new Error('This spread has no pages to swap.');
      }
      const files = await editableFiles();
      const spread = files.project.spreads.find((item) => item.id === sourceId);
      if (!spread) throw new Error('Spread ' + sourceId + ' does not exist.');
      swapPages(spread);
      const next = await saveBook(files, 'Pages swapped');
      activate(next);
      emitProjectChanged();
      const sidebar = await sidebarMetadata();
      const selected = sidebar.ids.indexOf(sourceId);
      return sidebarResult(selected >= 0 ? selected : sheetIndex, sidebar, true, sidebar.ids.includes(sourceId) ? [sourceId] : []);
    }
    if (op === 'add' || op === 'duplicate' || op === 'delete') {
      return await spreadMutation(op, sourceId, sheetIndex, coverCount, idsBefore);
    }
    const history = session.history;
    if (op === 'undo' && !history.undo) throw new Error('Nothing to undo.');
    if (op === 'redo' && !history.redo) throw new Error('Nothing to redo.');
    const next = await session.undo(op);
    activate(next);
    emitProjectChanged();
    const sidebar = await sidebarMetadata();
    // Undoing or redoing a structural edit selects what it touched: a spread that came back, else the sheet
    // before one that went away; any other step keeps the selected spread.
    // The cover coming or going with a format change is not one of those: the selected spread stays selected.
    const reappeared = sidebar.ids.findIndex((id) => id !== '.cover' && !idsBefore.includes(id));
    const vanished = idsBefore.findIndex((id) => id !== '.cover' && !sidebar.ids.includes(id));
    const selected = reappeared >= 0 ? reappeared : vanished >= 0 ? Math.max(0, vanished - 1) : sidebar.ids.indexOf(sourceId);
    const fallback = Math.min(sheetIndex, Math.max(0, sidebar.ids.length - 1));
    // An undone or redone snapshot can change any spread, even one far from the current selection.
    return sidebarResult(selected >= 0 ? selected : fallback, sidebar, true, sidebar.ids.slice());
  }

  // The Format selector of Book settings (App.tsx changeFormat): the book's format changes as one undoable step. A
  // format with another set of cover layouts keeps the cover's content in the first layout it offers.
  async function changeFormatCommand(format: unknown, sourceId: string, sheetIndex: number, idsBefore: readonly string[]): Promise<SidebarResult> {
    if (session.book.readOnly) throw new Error('This book is read-only.');
    const { info } = await loadTemplateInfo(session.book);
    if (typeof format !== 'string' || !Object.hasOwn(info.formats, format)) throw new Error('Choose one of the template’s print formats.');
    const files = await editableFiles();
    files.project.format = format;
    files.project = withDefaultCover(files.project, info);
    if (JSON.stringify(files.project) === JSON.stringify((await shown(session.book)).project)) {
      return sidebarResult(sheetIndex, await sidebarMetadata(), false, []);
    }
    const next = await saveBook(files, 'Format changed to ' + info.formats[format]);
    activate(next);
    emitProjectChanged();
    const sidebar = await sidebarMetadata();
    const selected = sidebar.ids.indexOf(sourceId);
    // The format changes every sheet's size, page numbers and output.
    return sidebarResult(selected >= 0 ? selected : Math.min(sheetIndex, Math.max(0, sidebar.ids.length - 1)), sidebar, true, sidebar.ids.slice());
  }

  // The sidebar's structural quick actions (Electron App.tsx add, duplicateSelected, deleteSelected), committed
  // like every other book change: cloned files, one undoable ProjectSession step, the affected spreads reported.
  async function spreadMutation(op: 'add' | 'duplicate' | 'delete', sourceId: string, sheetIndex: number,
    coverCount: number, idsBefore: readonly string[]): Promise<SidebarResult> {
    const spreads = session.book.project.spreads;
    const at = spreadIndexById(spreads, sourceId);
    if (at < 0) throw new Error('Spread ' + sourceId + ' does not exist.');
    const anchor = spreads[at];
    const { info } = await loadTemplateInfo(session.book);
    const files = await editableFiles();
    let chosenId: string | undefined;
    let label: string;
    if (op === 'add') {
      // A new spread after the selected one: the same layout where it still fits, else the first that does
      // (continuedSpread/newEditorSpread). It is inserted where the selected spread's content ends.
      const position = { index: insertionAfter(anchor, files.project.spreads, info), count: files.project.spreads.length + 1 };
      const eligible = editorLayoutsAt(info.spreads, info.format, position);
      if (!eligible.length) throw new Error(info.format.label + ' has no layout that fits there.');
      const definition = eligible.find((id) => info.spreads[id].span === 'spread') ?? eligible[0];
      const added = continuedSpread(anchor, info.spreads, info.format, position)
        ?? newEditorSpread(definition, info.spreads, info.format, position);
      if (!added) throw new Error(info.spreads[definition].label + ' does not fit after this spread.');
      const insert = insertionAfter(anchor, files.project.spreads, info);
      const footprint = layoutFootprint(added, info.spreads);
      const problem = insertionProblem(files.project.spreads, insert, footprint.span, info, footprint.sides);
      if (problem) throw new Error(problem);
      files.project.spreads.splice(insert, 0, added);
      chosenId = added.id;
      label = 'Spread added';
    } else if (op === 'duplicate') {
      // The opening and closing pages exist once each (spreadCommandState fixedEnd).
      const sequence = pageSequence(files.project.spreads.map((spread) => layoutFootprint(spread, info.spreads)), info.format);
      if (fixedEndAt(info, sequence, at)) throw new Error('The opening and closing pages cannot be duplicated.');
      const copy = { ...structuredClone(anchor), id: randomUUID() };
      files.project.spreads = files.project.spreads.flatMap((spread) => spread.id === sourceId ? [spread, copy] : [spread]);
      chosenId = copy.id;
      label = 'Spread duplicated';
    } else {
      files.project.spreads = files.project.spreads.filter((spread) => spread.id !== sourceId);
      label = 'Spread deleted';
    }
    const next = await saveBook(files, label);
    activate(next);
    emitProjectChanged();
    const sidebar = await sidebarMetadata();
    // The sheet after the deleted ones takes the selection, as Electron's adopt does; an added or duplicated
    // spread is selected itself.
    let selected: number;
    if (chosenId !== undefined) {
      selected = sidebar.ids.indexOf(chosenId);
    } else {
      const following = Math.min(at, Math.max(0, files.project.spreads.length - 1));
      selected = sidebar.ids.length ? Math.min(coverCount + following, sidebar.ids.length - 1) : 0;
    }
    // Every spread whose position changed can change page numbers and template output.
    const affectedSpreadIDs = sidebar.ids.filter((id, index) => idsBefore[index] !== id);
    return sidebarResult(selected >= 0 ? selected : 0, sidebar, true, affectedSpreadIDs);
  }

  // The native layout picker and its batch of preview tiles (#535). The state mirrors the editor's Inspector
  // (LayoutPicker/LayoutGrid): the layouts a sheet can switch to, whether each is allowed here, what switching
  // would do, the preview key that says when captured artwork is stale (src/layout-preview.ts), and one render
  // URL that draws every choice's tile in a single page load (render.tsx view=layouts) for the host to capture.
  type LayoutsChoice = {
    /** The layout's ID, or `'__blank__'` for ImageFlow's blank page a full facing sheet can split off. */
    id: string;
    /** A family with its own picker shows as the family; its label names the tile as the editor names it. */
    label: string;
    /** False when the tile is shown for context only (a page layout on the wrong side); a switch refuses it. */
    allowed: boolean;
    span: 'spread' | 'page';
    /** One-line summary of what switching would do (describeLayoutChange); empty when it changes nothing. */
    consequence: string;
    /** The tile's sheet shape, the ratio the editor's artwork grid reserves for it. */
    aspectRatio: number;
  };
  type LayoutsState = {
    spreadId: string;
    /** The page the choices apply to: the selected page of a split sheet, else null. */
    page: 'left' | 'right' | null;
    /** The sheet's current layout ID, or null on a blank page or a layout the template no longer has. */
    current: string | null;
    previewKey: string;
    /** `renderOrigin` URL the host's preview browser loads with the session cookie: one page, every tile. */
    batchRenderURL: string;
    choices: LayoutsChoice[];
  };
  type LayoutsRequest = { op?: unknown; sheet?: unknown; page?: unknown; definition?: unknown; revision?: unknown };
  type LayoutsSwitchResult = {
    sheet: number;
    sidebar: SidebarMetadata;
    changed: boolean;
    revision: string;
    affectedSpreadIDs: string[];
    history: SidebarHistory;
    /** The picker's state after the switch, at the same sheet and page the request named. */
    layouts: LayoutsState;
  };

  // The sheet a sidebar index names: the exterior cover at 0 when the book has one, a spread after it. The cover
  // without a saved state is a sheet the picker and the inspector cannot describe yet (they name a spread), so it
  // answers undefined exactly as a sheet beyond the list does.
  async function sheetAt(saved: OpenProject, sheetIndex: number) {
    const book = await shown(saved);
    const ids = await sheetIds(book);
    if (!Number.isInteger(sheetIndex) || sheetIndex < 0 || sheetIndex >= ids.length) return undefined;
    const id = ids[sheetIndex];
    const spread = id === coverInstance ? coverSheet(book.project.cover)
      : book.project.spreads[sheetIndex - (ids[0] === coverInstance ? 1 : 0)];
    return spread ? { id, spread } : undefined;
  }

  // The cover sheet's aspect ratio as the app resolves it (App.tsx coverGeometry), with a full spread's shape
  // when the format's cover cannot be resolved.
  function coverAspectRatio(info: TemplateInfo) {
    try {
      const cover = info.coverFormats && Object.hasOwn(info.coverFormats, info.formatId) ? info.coverFormats[info.formatId] : undefined;
      const pages = pageSequence(session.book.project.spreads.map((spread) => layoutFootprint(spread, info.spreads)), info.format).count;
      const resolved = resolveCover({ interior: info.format, cover }, pages);
      if (resolved.status !== 'unavailable') return resolved.geometry.sheet.width / resolved.geometry.sheet.height;
    } catch { /* without cover geometry the tiles keep the spread's shape */ }
    return resolveFormat(info.format).spreadWidth / resolveFormat(info.format).height;
  }

  // The choices the way the editor's layout browser shows them (LayoutPicker): every preview it draws, in its
  // order, with the strict allowance a click applies and each switch's consequence. The blank page a full facing
  // sheet can split off is offered last, as the editor offers it.
  function layoutChoicesFor(info: TemplateInfo, spread: SpreadState, sheetId: string, page: PageSide | undefined): LayoutsChoice[] {
    if (sheetId === coverInstance) {
      // The cover has no place among the pages: each of its layouts fits, and switching keeps its content by ID.
      const layouts = coverTemplate(info).spreads;
      const ratio = coverAspectRatio(info);
      return Object.keys(layouts).map((id) => ({ id, label: layouts[id].label, allowed: true, span: 'spread' as const, consequence: '', aspectRatio: ratio }));
    }
    const spreads = session.book.project.spreads;
    const index = spreads.findIndex((item) => item.id === sheetId);
    const position = { index, count: spreads.length };
    const layouts = info.spreads;
    const families = info.layoutFamilies ?? {};
    const previews = editorLayoutPreviews(layouts, spread, families, info.format, position, page, true)
      .sort((a, b) => Number(layouts[b].span === 'spread') - Number(layouts[a].span === 'spread'));
    const allowed = new Set(editorLayoutChoices(layouts, spread, info.format, position, page));
    const format = resolveFormat(info.format);
    // A family with a picker is one tile named after the family, as the editor names it (LayoutGrid).
    const familyOf = (id: string) => pickerFamily(layouts, id, families);
    const described = new Map<string | undefined, string>();
    const consequence = (id?: string) => {
      if (!described.has(id)) {
        let text = '';
        try { text = describeLayoutChange(planLayoutChange(spread, editorLayoutTarget(layouts, id, info.format, position, page), layouts)); }
        catch { /* A choice the planner refuses has nothing to describe. */ }
        described.set(id, text);
      }
      return described.get(id)!;
    };
    const choices: LayoutsChoice[] = previews.map((id) => ({
      id,
      label: familyOf(id) ? families[familyOf(id)!].label : layouts[id].label,
      allowed: allowed.has(id),
      span: layouts[id].span,
      consequence: consequence(id),
      aspectRatio: layouts[id].span === 'page' ? format.pageWidth / format.height : format.spreadWidth / format.height,
    }));
    if (hasFacingPages(info.format) && spanRequiredAt(index, spreads.length, info.format) === 'spread') {
      choices.push({ id: '__blank__', label: 'Blank page', allowed: true, span: 'page', consequence: consequence(undefined),
        aspectRatio: format.pageWidth / format.height });
    }
    return choices;
  }

  // The layout picker's view of one sheet: its current layout, the preview key that names the exact content its
  // tiles read, and the one render URL that draws every choice as a tile at the active revision.
  async function layoutsState(sheetIndex: number, requestedPage?: PageSide): Promise<LayoutsState> {
    const found = await sheetAt(session.book, sheetIndex);
    if (!found) throw new Error('Invalid spread.');
    const { id: spreadId, spread } = found;
    const { info } = await loadTemplateInfo(session.book);
    const isCover = spreadId === coverInstance;
    // A spread shown as pages chooses per page, the selected one; the cover and a full sheet choose as one.
    const page = isCover ? undefined : requestedPage ?? (spread.split ? 'left' : undefined);
    // Null on ImageFlow's blank page (a page state without a definition) or a layout the template no longer has.
    const current = isCover ? (spread.definition || null)
      : spread.split ? scopeSpread(spread, page ?? 'left')?.definition || null : spread.definition || null;
    // The batch render (render.tsx view=layouts) is keyed by the active revision and a fresh capture sentinel,
    // so the host's preview browser can load it directly with the session cookie and wait for its ready status.
    const query = new URLSearchParams({ view: 'layouts', spread: spreadId, sentinel: formatSentinel(makeSentinel()) });
    if (page) query.set('page', page);
    return {
      spreadId,
      page: page ?? null,
      current,
      previewKey: layoutPreviewKey(summary(), info, spread),
      batchRenderURL: renderOrigin + '/render/' + activeId + '?' + query.toString(),
      choices: layoutChoicesFor(info, spread, spreadId, page),
    };
  }

  // Applies a layout switch exactly as the editor's Inspector does (App.tsx applyEditorLayout): the cover's
  // choice only names its layout, a spread's runs the same planner (src/layouts.ts switchLayout) on a cloned
  // book and persists through ProjectSession with the editor's own undo label, so the change is undoable.
  async function switchLayoutCommand(sheetIndex: number, definition: string, requestedPage?: PageSide): Promise<LayoutsSwitchResult> {
    const found = await sheetAt(session.book, sheetIndex);
    if (!found) throw new Error('Invalid spread.');
    const { id: spreadId, spread } = found;
    const isCover = spreadId === coverInstance;
    const blank = definition === '__blank__';
    const target = blank ? undefined : definition;
    const { info } = await loadTemplateInfo(session.book);
    const layouts = isCover ? coverTemplate(info).spreads : info.spreads;
    if (target !== undefined && !Object.hasOwn(layouts, target)) throw new Error('The template has no layout ' + target + '.');
    if (isCover && blank) throw new Error('The cover has no blank page. Choose one of its layouts.');
    const page = isCover ? undefined : requestedPage ?? (spread.split ? 'left' : undefined);
    const files = await editableFiles();
    let label: string;
    if (isCover) {
      // Choosing a cover layout only names it; the first one chosen starts the cover's saved state.
      if (files.project.cover) files.project.cover.definition = target!;
      else files.project.cover = { definition: target!, params: {}, boxes: {}, elements: {} };
      label = 'Cover layout changed';
    } else {
      const sheet = files.project.spreads.find((item) => item.id === spreadId);
      if (!sheet) throw new Error('Spread ' + spreadId + ' does not exist.');
      const position = { index: files.project.spreads.indexOf(sheet), count: files.project.spreads.length };
      const change = editorLayoutTarget(layouts, target, info.format, position, page);
      // The same strict allowance a click in the editor requires: a page target for the blank page, an allowed
      // layout for a named one.
      if (target === undefined ? !change.page : !editorLayoutChoices(layouts, sheet, info.format, position, page).includes(target)) {
        throw new Error(blank ? 'The blank page is a choice only on a full facing sheet.'
          : 'Layout ' + target + ' is not allowed on this sheet' + (page ? '’s ' + page + ' page' : '') + '.');
      }
      const consequence = describeLayoutChange(switchLayout(sheet, change, layouts));
      label = (target ? layouts[target].label : 'Blank page') + (consequence ? ' · ' + consequence : '');
    }
    // The editor saves nothing when an edit leaves the files as they were (App.tsx edit), so a switch to the
    // layout the sheet already has keeps the revision and the history it had.
    if (JSON.stringify(files.project) === JSON.stringify((await shown(session.book)).project) &&
        JSON.stringify(files.photoIndex) === JSON.stringify(session.book.photoIndex)) {
      return { sheet: sheetIndex, sidebar: await sidebarMetadata(), changed: false, revision: activeId, affectedSpreadIDs: [],
        history: historyMetadata(), layouts: await layoutsState(sheetIndex, requestedPage) };
    }
    const next = await saveBook(files, label);
    activate(next);
    emitProjectChanged();
    const sidebar = await sidebarMetadata();
    const selected = sidebar.ids.indexOf(spreadId);
    const chosen = selected >= 0 ? selected : sheetIndex;
    return { sheet: chosen, sidebar, changed: true, revision: activeId, affectedSpreadIDs: [spreadId],
      history: historyMetadata(), layouts: await layoutsState(chosen, requestedPage) };
  }

  async function layoutsCommand(request: LayoutsRequest) {
    if (!request || typeof request !== 'object') throw new Error('Invalid layouts request.');
    const op = request.op;
    if (op !== 'state' && op !== 'switch') throw new Error('Unknown layouts action.');
    const sheet = request.sheet;
    if (!Number.isInteger(sheet) || (sheet as number) < 0) throw new Error('Invalid spread.');
    const page = request.page === 'left' ? 'left' : request.page === 'right' ? 'right' : undefined;
    if (page === undefined && request.page !== undefined) throw new Error('Invalid page.');
    if (op === 'state') return await layoutsState(sheet as number, page);
    const definition = request.definition;
    if (typeof definition !== 'string' || !definition) throw new Error('Choose a layout.');
    return await switchLayoutCommand(sheet as number, definition, page);
  }

  // The native Inspector's view of one sheet (#536): what the editor's Inspector shows for its selection, as data the
  // host draws. The layout family's choices (one control per axis), then the layout's own settings arranged by its
  // `controls` (groups, labels, descriptions), then the book's document settings. Conditions (`when`) are kept, not
  // applied: the host shows or hides controls as values change without asking again. Settings a marked node on the
  // page edits (ctx.edit, ctx.Text) are left out of the editor's Inspector only once the live book view reports them,
  // which this service does not render, so they are listed here too.
  type InspectorScalar = string | number | boolean;
  type InspectorWhen = Record<string, InspectorScalar[]>;
  type InspectorField = {
    key: string;
    scope: 'spread' | 'document' | 'box' | 'attached';
    label: string;
    description: string | null;
    kind: 'boolean' | 'number' | 'string' | 'enum' | 'color' | 'file' | 'unsupported';
    value: InspectorScalar | null;
    defaultValue: InspectorScalar | null;
    min?: number;
    max?: number;
    step?: number;
    unit?: string;
    options?: { value: string; label: string }[];
    multiline?: boolean;
    when: InspectorWhen | null;
    /** The shared edit path of a selected photo's box or attached field (`boxes.hero.caption`, `document.textSize`). */
    path?: string;
  };
  type InspectorSection = { title: string | null; description: string | null; when: InspectorWhen | null; fields: InspectorField[] };
  type InspectorFamilyChoice = {
    family: string;
    /** The axis's label (a family with one `choice` is labelled as the picker or the family). */
    label: string;
    /** The variant tag this control chooses by. */
    tag: string;
    /** The `value` of the option that matches the current layout. */
    current: string;
    /** One option per tag value; `definition` is the layout to switch to, keeping the other axes' current values. */
    options: { value: string; label: string; definition: string }[];
  };
  type InspectorState = {
    spreadId: string;
    page: 'left' | 'right' | null;
    title: string;
    readOnly: boolean;
    familyChoices: InspectorFamilyChoice[];
    sections: InspectorSection[];
    /** The template's document editors, listed under Book settings; the page opens one (`openEditor`). */
    documentEditors: { id: string; label: string }[];
    /** The sheet's resolved layout settings (scope 'spread'), for evaluating `when` of spread fields. */
    values: Record<string, InspectorScalar>;
    /** The book's resolved document settings (scope 'document'), for evaluating `when` of document fields. */
    documentValues: Record<string, InspectorScalar>;
    /** What the sheet shows, for the On-this-spread section; absent from an older service's reply. */
    contents?: InspectorContentItem[];
    /** The Format selector of Book settings: the template's formats, null when it has one fixed format (and the saved
     * format is one of them). `missing` is a saved format the template no longer declares. */
    formats: { current: string; missing: string | null; options: { id: string; label: string }[] } | null;
    /** The section's title: 'On this spread', 'On this page' or 'On the cover'. */
    contentsTitle?: string;
    /** The selected photo's own inspector state, when the read names its box (`PhotoSelectionRequest`). */
    selectedPhoto?: SelectedPhotoState;
  };
  /** The box identity the crop editor publishes on the edit bar, plus the marked edits attached to its box node. */
  type PhotoSelectionRequest = { spread?: string; box?: string; attached?: string[] };
  /** The native Inspector's "Selected photo" section: the photo in the box, its caption, the box's own parameter
   *  sections and the marked fields attached to the box node. */
  type SelectedPhotoState = {
    spreadId: string;
    page: 'left' | 'right' | null;
    box: string;
    label: string;
    readOnly: boolean;
    photo: { id: string; name: string } | null;
    caption: { text: string; printed: boolean } | null;
    values: Record<string, InspectorScalar>;
    documentValues: Record<string, InspectorScalar>;
    boxSections: InspectorSection[];
    attachedSections: InspectorSection[];
  };
  type InspectorRequest = {
    op?: unknown; sheet?: unknown; page?: unknown; key?: unknown; value?: unknown; scope?: unknown;
    path?: unknown; box?: unknown; spread?: unknown; photo?: unknown; attached?: unknown; revision?: unknown;
  };
  type InspectorSetResult = {
    sheet: number;
    sidebar: SidebarMetadata;
    changed: boolean;
    revision: string;
    affectedSpreadIDs: string[];
    history: SidebarHistory;
    layouts: LayoutsState;
    inspector: InspectorState;
  };

  const whenOf = (condition: Condition | undefined): InspectorWhen | null => condition && Object.keys(condition).length
    ? Object.fromEntries(Object.entries(condition).map(([key, expected]) => [key, Array.isArray(expected) ? [...expected] : [expected]])) : null;
  // Two conditions that must both hold: for a key both name, only the values both allow.
  function allOf(a: InspectorWhen | null, b: InspectorWhen | null): InspectorWhen | null {
    if (!a || !b) return a ?? b;
    const merged: InspectorWhen = { ...a };
    for (const [key, values] of Object.entries(b)) merged[key] = Object.hasOwn(merged, key) ? merged[key].filter((value) => values.includes(value)) : [...values];
    return merged;
  }

  function inspectorField(scope: InspectorField['scope'], key: string, param: Parameter, label: string | undefined, description: string | undefined,
    value: unknown, when: InspectorWhen | null, path?: string): InspectorField {
    const kind: InspectorField['kind'] = param.type === 'integer' ? 'number'
      : param.type === 'list' || param.type === 'date' ? 'unsupported' : param.type;
    const scalar = (item: unknown) => kind !== 'unsupported' && (typeof item === 'string' || typeof item === 'number' || typeof item === 'boolean') ? item : null;
    return {
      key, scope, label: label ?? param.label, description: description ?? param.description ?? null, kind,
      value: scalar(value), defaultValue: scalar(param.default),
      ...(param.type === 'number' || param.type === 'integer' ? {
        ...(param.min !== undefined ? { min: param.min } : {}), ...(param.max !== undefined ? { max: param.max } : {}),
        ...((param.step ?? (param.type === 'integer' ? 1 : undefined)) !== undefined ? { step: param.step ?? 1 } : {}),
        ...(param.unit ? { unit: param.unit } : {}),
      } : {}),
      ...(param.type === 'enum' ? { options: param.options.map((option) => ({ value: option, label: param.labels?.[option] ?? option })) } : {}),
      ...(param.type === 'string' && param.multiline ? { multiline: true } : {}),
      ...(path ? { path } : {}),
      when,
    };
  }

  // The generated controls of one scope in the declared `controls` order (src/controls.ts), every parameter in
  // declaration order without them. Ungrouped runs are one untitled section; a group is a section of its own, a nested
  // group another after it (and the enclosing group's fields after it a continuation), each with the conditions of
  // every group around it.
  function inspectorSections(scope: 'spread' | 'document' | 'box', parameters: ParameterSet, controls: ControlItem[] | undefined, resolved: Record<string, unknown>,
    exclude: readonly string[], loose: string | null, pathPrefix?: string): InspectorSection[] {
    const sections: InspectorSection[] = [];
    const walk = (items: ControlItem[], title: string | null, description: string | null, when: InspectorWhen | null) => {
      let current: InspectorSection | undefined;
      let described = false;
      const add = (key: string, detail?: { label?: string; description?: string; when?: Condition }) => {
        if (!Object.hasOwn(parameters, key) || exclude.includes(key)) return;
        if (!current) {
          sections.push(current = { title, description: described ? null : description, when, fields: [] });
          described = true;
        }
        current.fields.push(inspectorField(scope, key, parameters[key], detail?.label, detail?.description, resolved[key], whenOf(detail?.when),
          pathPrefix ? pathPrefix + key : undefined));
      };
      for (const item of items) {
        if (typeof item === 'string') add(item);
        else if ('group' in item) {
          current = undefined;
          walk(item.controls, item.group, item.description ?? null, allOf(when, whenOf(item.when)));
        } else add(item.parameter, item);
      }
    };
    walk(controls ?? Object.keys(parameters), loose, null, null);
    return sections;
  }

  const scalarValues = (values: Record<string, unknown>) => Object.fromEntries(Object.entries(values)
    .filter((entry): entry is [string, InspectorScalar] => ['string', 'number', 'boolean'].includes(typeof entry[1])));

  // The spread's boxes and elements as the editor's Inspector lists them ("On this spread", Inspector.tsx contents):
  // each with the value it shows — a photo's title, a text's file, an element's editor — and enough to select it on
  // the live sheet (its ID, its page on a split sheet, and a photo set's item boxes). A click in the host replays a
  // click on the page (window.__imageflowSelect), which opens the same editor a click on the box itself would.
  type InspectorContentItem = {
    id: string;
    kind: 'photo' | 'markdown' | 'photoSet' | 'element';
    label: string;
    /** What the box shows now, as the editor's list states it ('Empty', 'No text', a title, a file name). */
    value: string;
    /** The page a box of a split sheet is drawn on; null on a spread's own layout. */
    page: 'left' | 'right' | null;
    /** The placed photo or text's source ID, for the row's thumbnail. */
    source?: string;
    /** A photo set's items, each a photo box of its own; absent on other kinds. */
    items?: InspectorContentItem[];
    /** A photo set item beyond the set's `max`, which the page does not draw. */
    overLimit?: boolean;
  };

  // What one box shows, as the editor's `contentState` words it, is folded into `inspectorContents` below.

  // The contents of one sheet: every box the layout declares (a photo set as one entry of its own, with its items)
  // and every element, in the editor's declaration order.
  function inspectorContents(definition: TemplateInfo['spreads'][string] | undefined, state: SpreadState | undefined,
    page: PageSide | null): InspectorContentItem[] {
    if (!definition) return [];
    const current = summary();
    const photoValue = (photo: string | undefined) => {
      if (!photo) return 'Empty';
      const title = sourceTitle(current, 'photo', photo);
      return title || (current.sources?.['photo:' + photo]?.pending ? 'Loading photo…' : 'Missing photo');
    };
    const textValue = (text: string | undefined) => {
      if (!text) return 'No text';
      const reference = current.project.texts[text];
      if (!reference) return 'Missing text';
      return sourceFileName(reference);
    };
    const items: InspectorContentItem[] = [];
    for (const [id, box] of Object.entries(definition.boxes)) {
      if (box.type === 'photoSet') {
        // One row for the set, like the editor's SetRow: its count, then each item as a photo box of its own.
        const keys = setItemKeys(definition, state, id, { beyondMax: true });
        const max = (box as { max?: number }).max;
        items.push({
          id, kind: 'photoSet', label: box.label, page,
          value: keys.length ? String(keys.length) : 'Drop photos on the set to add them',
          items: keys.map((key, index) => ({
            id: key, kind: 'photo' as const, label: boxDeclaration(definition, state, key, { beyondMax: true })?.label ?? key,
            value: photoValue(state?.boxes?.[key]?.photo), page,
            ...(state?.boxes?.[key]?.photo ? { source: state.boxes[key].photo } : {}),
            ...(max !== undefined && index >= max ? { overLimit: true } : {}),
          })),
        });
      } else if (box.type === 'photo') {
        items.push({ id, kind: 'photo', label: box.label, value: photoValue(state?.boxes?.[id]?.photo), page,
          ...(state?.boxes?.[id]?.photo ? { source: state.boxes[id].photo } : {}) });
      } else if (box.type === 'markdown') {
        items.push({ id, kind: 'markdown', label: box.label, value: textValue(state?.boxes?.[id]?.text), page,
          ...(state?.boxes?.[id]?.text ? { source: state.boxes[id].text } : {}) });
      }
    }
    for (const [id, element] of Object.entries(definition.elements)) {
      items.push({ id, kind: 'element', label: element.label, page,
        value: element.editor ? element.editor.label ?? 'Custom editor' : 'Settings' });
    }
    return items;
  }

  // Book settings' Format selector (App.tsx: shown for more than one format, or for a saved one the template lacks).
  function formatChoices(info: TemplateInfo, saved: string | undefined): InspectorState['formats'] {
    const options = Object.entries(info.formats).map(([id, label]) => ({ id, label }));
    const missing = options.length > 0 && !!saved && !Object.hasOwn(info.formats, saved) ? saved : null;
    return options.length > 1 || missing ? { current: missing ?? info.formatId, missing, options } : null;
  }

  // Whether the template declares caption switches on any of its photo boxes (CaptionField.declaresCaptionBoxes).
  function declaresCaptionSwitches(info: TemplateInfo) {
    return [...Object.values(info.spreads), ...Object.values(info.coverLayouts ?? {})]
      .some((layout) => Object.values(layout.boxes).some((box) => box.type !== 'markdown' && captionSwitch(box.parameters) !== undefined));
  }

  // The selected photo's inspector state: the photo in the box, its caption, the box's own parameters (with the
  // shared controls arrangement and `when` clauses) and the marked fields attached to the box node (resolved through
  // the shared edit paths). Nil when the request names no box, another spread, or a box that is not a photo box.
  function selectedPhotoState(found: { id: string; spread: SpreadState }, info: TemplateInfo, page: PageSide | undefined,
    state: SpreadState | undefined, definition: TemplateInfo['spreads'][string] | undefined, layouts: TemplateInfo['spreads'],
    selection: PhotoSelectionRequest, documentValues: Record<string, unknown>): SelectedPhotoState | undefined {
    if (!selection.box) return undefined;
    if (selection.spread && selection.spread !== found.id) return undefined;
    const box = selection.box;
    const declared = boxDeclaration(definition, state, box, { beyondMax: true });
    if (!declared || declared.type !== 'photo') return undefined;
    const boxState = state?.boxes?.[box];
    const boxValues = resolveParams(declared.parameters, boxState?.params ?? {});
    const boxSections = inspectorSections('box', declared.parameters, declared.controls, boxValues, [], null, `boxes.${box}.`);
    const attachedFields: InspectorField[] = [];
    const seen = new Set<string>();
    const templateForEdit = { parameters: info.parameters, editors: info.editors, spreads: layouts };
    for (const path of selection.attached ?? []) {
      if (seen.has(path) || path.startsWith(`boxes.${box}.`)) continue;
      seen.add(path);
      if (!state?.definition) continue;
      const target = resolveEditPath(templateForEdit, state.definition, path, page, state);
      if (!target) continue;
      const value = readEdit(session.book.project, found.spread, target);
      attachedFields.push(inspectorField('attached', target.key, target.param, undefined, undefined, value, null, path));
    }
    const attachedSections = attachedFields.length ? [{ title: null, description: null, when: null, fields: attachedFields }] : [];
    const current = summary();
    const photoId = boxState?.photo;
    const photo = photoId ? { id: photoId, name: current.photoIndex[photoId]?.title || photoId } : null;
    let caption: SelectedPhotoState['caption'] | null = null;
    if (photoId && Object.hasOwn(current.photoIndex, photoId)) {
      const entry = current.photoIndex[photoId];
      const text = Object.hasOwn(entry, 'caption') ? (entry.caption ?? '') : (current.photoProvided?.[photoId]?.caption ?? '');
      const printed = declaresCaptionSwitches(info) ? captionSwitch(declared.parameters) !== undefined : true;
      caption = { text, printed };
    }
    return {
      spreadId: found.id, page: page ?? null, box, label: declared.label ?? box,
      readOnly: session.book.readOnly, photo, caption,
      values: scalarValues(boxValues), documentValues: scalarValues(documentValues),
      boxSections, attachedSections,
    };
  }

  async function inspectorState(sheetIndex: number, requestedPage?: PageSide, selection?: PhotoSelectionRequest): Promise<InspectorState> {
    const found = await sheetAt(session.book, sheetIndex);
    if (!found) throw new Error('Invalid spread.');
    const { id: spreadId, spread } = found;
    const { info } = await loadTemplateInfo(session.book);
    const isCover = spreadId === coverInstance;
    const page = isCover ? undefined : requestedPage ?? (spread.split ? 'left' : undefined);
    const state = isCover ? spread : scopeSpread(spread, page);
    const layouts = isCover ? coverTemplate(info).spreads : info.spreads;
    const definition = state?.definition ? layouts[state.definition] : undefined;
    // A family choice is one control per axis of the family the current layout belongs to, as the editor's
    // Inspector shows them first among the settings (FamilyChoice).
    const familyChoices: InspectorFamilyChoice[] = [];
    const families = info.layoutFamilies ?? {};
    const family = !isCover && state?.definition ? pickerFamily(layouts, state.definition, families) : undefined;
    if (family !== undefined && state?.definition) {
      const current = state.definition;
      const variant = layouts[current].variant ?? {};
      for (const axis of pickerAxes(families[family])) {
        const options = Object.entries(axis.options).flatMap(([value, label]) => {
          const target = resolveVariant(layouts, family, current, axis.tag, value);
          return target ? [{ value, label, definition: target }] : [];
        });
        // `familyLayouts` is what the choices pick among; a family whose variants lack the tag has nothing to show.
        if (options.length && familyLayouts(layouts, family).includes(current)) {
          familyChoices.push({ family, label: axis.label, tag: axis.tag, current: String(variant[axis.tag]), options });
        }
      }
    }
    const layoutValues = definition ? resolveParams(definition.parameters, state?.params ?? {}) : {};
    const documentValues = resolveParams(info.parameters, session.book.project.params);
    const sections = [
      ...(definition ? inspectorSections('spread', definition.parameters, definition.controls, layoutValues, [], null) : []),
      ...inspectorSections('document', info.parameters, info.controls, documentValues, editorOwnedDocument(info), 'Book settings'),
    ];
    const selectedPhoto = selection ? selectedPhotoState(found, info, page, state, definition, layouts, selection, documentValues) : undefined;
    return {
      spreadId, page: page ?? null,
      title: isCover ? 'Cover settings' : page ? 'Page settings' : 'Spread settings',
      readOnly: session.book.readOnly,
      familyChoices, sections,
      documentEditors: inspectorModel(info, session.book.project, { sheet: spreadId, ...(page ? { page } : {}) }).sections
        .flatMap(({ editor, title }) => editor?.kind === 'document' ? [{ id: editor.id, label: title }] : []),
      values: scalarValues(layoutValues), documentValues: scalarValues(documentValues),
      contents: inspectorContents(definition, state, page ?? null),
      formats: formatChoices(info, session.book.project.format),
      contentsTitle: isCover ? 'On the cover' : page ? 'On this page' : 'On this spread',
      ...(selectedPhoto ? { selectedPhoto } : {}),
    };
  }

  // Sets one setting like the editor's Inspector does (App.tsx edit): a layout setting on the selected sheet or page, or
  // a document setting, validated against the template's declaration, saved as one undoable step.
  async function setParameterCommand(sheetIndex: number, key: string, value: unknown, requestedPage?: PageSide, scope: 'spread' | 'document' = 'spread'): Promise<InspectorSetResult> {
    const found = await sheetAt(session.book, sheetIndex);
    if (!found) throw new Error('Invalid spread.');
    if (session.book.readOnly) throw new Error('This book is read-only.');
    const { id: spreadId, spread } = found;
    const { info } = await loadTemplateInfo(session.book);
    const isCover = spreadId === coverInstance;
    const page = isCover ? undefined : requestedPage ?? (spread.split ? 'left' : undefined);
    const files = await editableFiles();
    let parameters: ParameterSet;
    let params: Record<string, unknown>;
    if (scope === 'document') {
      parameters = info.parameters;
      params = files.project.params;
    } else {
      const sheet = isCover ? coverSheet(files.project.cover) : files.project.spreads.find((item) => item.id === spreadId);
      const state = isCover ? files.project.cover : page ? sheet?.pages?.[page] : sheet;
      if (!state || !state.definition) throw new Error('This ' + (isCover ? 'cover' : page ? 'page' : 'spread') + ' has no layout settings.');
      const layout = (isCover ? coverTemplate(info).spreads : info.spreads)[state.definition];
      if (!layout) throw new Error('The template has no layout ' + state.definition + '.');
      parameters = layout.parameters;
      params = state.params;
    }
    if (!Object.hasOwn(parameters, key)) throw new Error('There is no setting ' + key + (scope === 'document' ? ' in the book settings.' : ' on this layout.'));
    const param = parameters[key];
    if (param.type === 'list') throw new Error(param.label + ' is a list, which the Inspector does not edit yet.');
    if (!isParameterValue(param, value)) throw new Error('The value is not allowed for ' + param.label + '.');
    params[key] = value as string | number | boolean;
    if (JSON.stringify(files.project) === JSON.stringify((await shown(session.book)).project)) {
      return { sheet: sheetIndex, sidebar: await sidebarMetadata(), changed: false, revision: activeId, affectedSpreadIDs: [],
        history: historyMetadata(), layouts: await layoutsState(sheetIndex, requestedPage), inspector: await inspectorState(sheetIndex, requestedPage) };
    }
    const next = await saveBook(files, param.label + ' updated');
    activate(next);
    emitProjectChanged();
    const sidebar = await sidebarMetadata();
    // A document setting can change every spread's output; a layout setting only its own sheet's.
    return { sheet: sheetIndex, sidebar, changed: true, revision: activeId, affectedSpreadIDs: scope === 'document' ? sidebar.ids.slice() : [spreadId],
      history: historyMetadata(), layouts: await layoutsState(sheetIndex, requestedPage), inspector: await inspectorState(sheetIndex, requestedPage) };
  }

  // Sets one parameter of the selected photo's box (its own settings or a marked field attached to its box node)
  // through the shared edit path resolution and writeEdit, saved as one undoable step with the parameter's notice.
  async function setSelectedParameterCommand(sheetIndex: number, path: string, value: unknown, requestedPage?: PageSide,
    selection?: PhotoSelectionRequest): Promise<InspectorSetResult> {
    if (!selection?.box) throw new Error('No photo is selected.');
    const found = await sheetAt(session.book, sheetIndex);
    if (!found) throw new Error('Invalid spread.');
    if (session.book.readOnly) throw new Error('This book is read-only.');
    if (selection.spread && selection.spread !== found.id) throw new Error('The selected photo is no longer on this sheet.');
    const { id: spreadId, spread } = found;
    const { info } = await loadTemplateInfo(session.book);
    const isCover = spreadId === coverInstance;
    const page = isCover ? undefined : requestedPage ?? (spread.split ? 'left' : undefined);
    const files = await editableFiles();
    const raw = isCover ? files.project.cover : files.project.spreads.find((item) => item.id === spreadId);
    if (!raw) throw new Error('The selected ' + (isCover ? 'cover' : 'spread') + ' no longer exists.');
    const scoped = isCover ? coverSheet(files.project.cover) : scopeSpread(raw as SpreadState, page);
    if (!scoped?.definition) throw new Error('This ' + (isCover ? 'cover' : page ? 'page' : 'spread') + ' has no layout settings.');
    const layouts = isCover ? coverTemplate(info).spreads : info.spreads;
    const layout = layouts[scoped.definition];
    if (!layout) throw new Error('The template has no layout ' + scoped.definition + '.');
    const allowed = path.startsWith(`boxes.${selection.box}.`) || (selection.attached ?? []).includes(path);
    if (!allowed) throw new Error('That setting is not on the selected photo.');
    const templateForEdit = { parameters: info.parameters, editors: info.editors, spreads: layouts };
    const target = resolveEditPath(templateForEdit, scoped.definition, path, page, scoped);
    if (!target) throw new Error('That setting is no longer on this layout.');
    if (target.param.type === 'list') throw new Error(target.param.label + ' is a list, which the Inspector does not edit yet.');
    if (!isParameterValue(target.param, value)) throw new Error('The value is not allowed for ' + target.param.label + '.');
    writeEdit(files.project, spreadId, target, value as string | number | boolean);
    if (JSON.stringify(files.project) === JSON.stringify((await shown(session.book)).project) &&
        JSON.stringify(files.photoIndex) === JSON.stringify(session.book.photoIndex)) {
      return { sheet: sheetIndex, sidebar: await sidebarMetadata(), changed: false, revision: activeId, affectedSpreadIDs: [],
        history: historyMetadata(), layouts: await layoutsState(sheetIndex, requestedPage),
        inspector: await inspectorState(sheetIndex, requestedPage, selection) };
    }
    const next = await saveBook(files, target.param.label + ' updated');
    activate(next);
    emitProjectChanged();
    const sidebar = await sidebarMetadata();
    return { sheet: sheetIndex, sidebar, changed: true, revision: activeId, affectedSpreadIDs: [spreadId],
      history: historyMetadata(), layouts: await layoutsState(sheetIndex, requestedPage),
      inspector: await inspectorState(sheetIndex, requestedPage, selection) };
  }

  // Replaces the photo in the selected box as Electron's photo picker does (PhotoContent choosePhoto): the box's
  // content is rebuilt from boxBase with the chosen photo, keeping its parameters, and saved as one undoable step
  // named "<photo> placed in <box>".
  async function replacePhotoCommand(sheetIndex: number, photo: unknown, requestedPage?: PageSide,
    selection?: PhotoSelectionRequest): Promise<InspectorSetResult> {
    if (!selection?.box) throw new Error('No photo is selected.');
    if (typeof photo !== 'string' || !photo) throw new Error('Choose a photo.');
    const found = await sheetAt(session.book, sheetIndex);
    if (!found) throw new Error('Invalid spread.');
    if (session.book.readOnly) throw new Error('This book is read-only.');
    if (selection.spread && selection.spread !== found.id) throw new Error('The selected photo is no longer on this sheet.');
    if (!Object.hasOwn(session.book.photoIndex, photo) || !session.book.photos.has(photo)) throw new Error('That photo is not readable.');
    const { id: spreadId, spread } = found;
    const { info } = await loadTemplateInfo(session.book);
    const isCover = spreadId === coverInstance;
    const page = isCover ? undefined : requestedPage ?? (spread.split ? 'left' : undefined);
    const files = await editableFiles();
    const raw = isCover ? files.project.cover : files.project.spreads.find((item) => item.id === spreadId);
    if (!raw) throw new Error('The selected ' + (isCover ? 'cover' : 'spread') + ' no longer exists.');
    const scoped = isCover ? coverSheet(files.project.cover) : scopeSpread(raw as SpreadState, page);
    if (!scoped?.definition) throw new Error('This ' + (isCover ? 'cover' : page ? 'page' : 'spread') + ' has no layout settings.');
    const layouts = isCover ? coverTemplate(info).spreads : info.spreads;
    const layout = layouts[scoped.definition];
    if (!layout) throw new Error('The template has no layout ' + scoped.definition + '.');
    const box = selection.box;
    const declared = boxDeclaration(layout, scoped, box, { beyondMax: true });
    if (!declared || declared.type !== 'photo') throw new Error('This box does not hold a photo.');
    const state = isCover ? files.project.cover : page ? (raw as SpreadState).pages?.[page] : raw as SpreadState;
    if (!state) throw new Error('This ' + (isCover ? 'cover' : 'page') + ' no longer exists.');
    const currentPhoto = state.boxes?.[box]?.photo;
    if (currentPhoto === photo) {
      return { sheet: sheetIndex, sidebar: await sidebarMetadata(), changed: false, revision: activeId, affectedSpreadIDs: [],
        history: historyMetadata(), layouts: await layoutsState(sheetIndex, requestedPage),
        inspector: await inspectorState(sheetIndex, requestedPage, selection) };
    }
    const nextBox = { ...boxBase(state.boxes?.[box]), photo };
    state.boxes = { ...state.boxes, [box]: nextBox };
    const label = declared.label ?? box;
    const notice = (session.book.photoIndex[photo]?.title || photo) + ' placed in ' + label;
    const next = await saveBook(files, notice);
    activate(next);
    emitProjectChanged();
    const sidebar = await sidebarMetadata();
    return { sheet: sheetIndex, sidebar, changed: true, revision: activeId, affectedSpreadIDs: [spreadId],
      history: historyMetadata(), layouts: await layoutsState(sheetIndex, requestedPage),
      inspector: await inspectorState(sheetIndex, requestedPage, selection) };
  }

  function selectionRequest(request: InspectorRequest): PhotoSelectionRequest | undefined {
    if (typeof request.box !== 'string' || !request.box) return undefined;
    return {
      ...(typeof request.spread === 'string' && request.spread ? { spread: request.spread } : {}),
      box: request.box,
      attached: Array.isArray(request.attached) ? request.attached.filter((path): path is string => typeof path === 'string' && path.length > 0) : [],
    };
  }

  async function inspectorCommand(request: InspectorRequest) {
    if (!request || typeof request !== 'object') throw new Error('Invalid inspector request.');
    const op = request.op;
    if (op !== 'state' && op !== 'set' && op !== 'replacePhoto') throw new Error('Unknown inspector action.');
    const sheet = request.sheet;
    if (!Number.isInteger(sheet) || (sheet as number) < 0) throw new Error('Invalid spread.');
    const page = request.page === 'left' ? 'left' : request.page === 'right' ? 'right' : undefined;
    if (page === undefined && request.page !== undefined && request.page !== null) throw new Error('Invalid page.');
    const selection = selectionRequest(request);
    if (op === 'state') return await inspectorState(sheet as number, page, selection);
    if (op === 'replacePhoto') return await replacePhotoCommand(sheet as number, request.photo, page, selection);
    if (typeof request.path === 'string' && request.path) {
      return await setSelectedParameterCommand(sheet as number, request.path, request.value, page, selection);
    }
    if (typeof request.key !== 'string' || !request.key) throw new Error('Choose a setting.');
    const scope = request.scope === undefined || request.scope === null ? 'spread' : request.scope;
    if (scope !== 'spread' && scope !== 'document') throw new Error('Unknown scope.');
    return await setParameterCommand(sheet as number, request.key, request.value, page, scope);
  }

  // The native asset strip's view of the book (#534): every photo and Markdown text with the title and file
  // name the editor's own strip shows, a readable local thumbnail file so AppKit ImageIO can decode it
  // straight from disk (no HTTP round-trip), the original's path for Quick Look, the curation marks a
  // provider declares (ADR 0014) and the places a person reads, named as the React strip names them
  // (Sources.tsx): 'Page 3', 'Pages 2, 5', 'Cover', 'Not placed'.
  type AssetsPlace = { label: string; sheet: number };
  type AssetsPhoto = {
    id: string;
    title: string;
    fileName: string;
    /** Absolute path of a decoded local rendition file (the book's 240 px thumbnail), null without a readable original. */
    thumbnailPath: string | null;
    /** Absolute path of the readable original file on disk, for macOS Quick Look. */
    originalPath: string | null;
    rating: number | null;
    flag: 'pick' | 'reject' | null;
    /** Colour label and Apple Photos favourite, read from the same reserved `extra` keys (ADR 0014). */
    color: string | null;
    favorite: boolean;
    /** Where the photo comes from (`package`, `linked`, `lightroom`, `photos`), as the Electron strip filters by it. */
    provider: string | null;
    /**
     * The source's state as the Electron asset menu sees it (`SourceStatus.state`): 'available', or why it cannot be
     * read (`missing`, `unapproved`, `denied`, `unreadable`, `offline`, `needs-sign-in'). Null for an older payload.
     */
    sourceState: string | null;
    /** Why the source cannot be read, as the Electron menu quotes it; null while it can. */
    sourceProblem: string | null;
    /** The repairs the source's provider offers while it is unavailable (`SourceStatus.repairs`): 'locate', 'locate-folder', 'launch'. */
    repairs: string[];
    /**
     * The keywords/tags the photo's provider reports, for the strip's search. Apple Photos' addon reads them with
     * its other facts (into the fact's provider-owned `extra`, ADR 0014); Lightroom Classic's plugin reports none.
     */
    keywords: string[];
    /** The caption the photo's provider reports (ADR 0011's provided caption), null without one. */
    caption: string | null;
    /** The mark kinds the provider declares (`stars`, `flag`, `color`, `heart`): a property filter asks only these photos. */
    properties: string[];
    /** Capture wall time `YYYY-MM-DDTHH:MM:SS` (photo-view.ts captureWallTime), null when undated. */
    captured: string | null;
    capturedEstimated: boolean;
    /** Position in import order (the book's photo index), for View → Sort by Import Order. */
    importIndex: number;
    usage: string;
    unused: boolean;
    /** The sheets that show (or set aside) the photo, for Go to Page; `sheet` is the sidebar's sheet index. */
    places: AssetsPlace[];
    aspectRatio: number | null;
  };
  type AssetsText = {
    id: string;
    title: string;
    fileName: string;
    excerpt: string;
    words: number;
    originalPath: string | null;
    provider: string | null;
    /** The text's source state and repairs, as `AssetsPhoto.sourceState` carries them. */
    sourceState: string | null;
    sourceProblem: string | null;
    repairs: string[];
    importIndex: number;
    usage: string;
    unused: boolean;
    places: AssetsPlace[];
  };
  /** A file of a file parameter (a GPX track and the like): `usage` names where its parameters assign it, empty when unused. */
  type AssetsFile = {
    id: string;
    fileName: string;
    originalPath: string | null;
    provider: string | null;
    sourceState: string | null;
    sourceProblem: string | null;
    repairs: string[];
    usage: string;
    unused: boolean;
    places: AssetsPlace[];
  };
  /** `book` names the book for per-book view settings: its lineage ID (ADR 0010), else its title. */
  type AssetsState = { book: string; photos: AssetsPhoto[]; texts: AssetsText[];
    /** The book's files of file parameters, and the extensions the template's file parameters accept (the Files tab). */
    files: AssetsFile[]; fileTypes: string[];
    /** The book's own import policy (ADR 0011): what "Import…" and a plain drop do, copy or link. */
    importMode: 'copy' | 'link' };
  type AssetsUsageMap = {
    photo: Record<string, SourcePlace[]>;
    text: Record<string, SourcePlace[]>;
    file: Record<string, SourcePlace[]>;
    aside?: { photo: Record<string, SourcePlace[]>; text: Record<string, SourcePlace[]> };
  };

  // A usage label as the React strip shows it (Sources.tsx pagesText): the placed pages with the cover last,
  // and content a layout change set aside noted instead of counted as placed (UI-016).
  function assetsUsageLabel(places: readonly SourcePlace[] | undefined, aside: readonly SourcePlace[] | undefined) {
    if (!places?.length) return ['Not placed', asideText(aside)].filter(Boolean).join(' · ');
    const interior = places.filter(({ cover }) => !cover);
    const cover = interior.length < places.length;
    if (!interior.length) return 'Cover';
    return (interior.length === 1 && !interior[0].pages.includes('–') ? 'Page ' : 'Pages ') +
      interior.map(({ pages }) => pages).join(', ') + (cover ? ', Cover' : '');
  }

  // A source's status as the strip's menu needs it: its state, the problem to quote, and the repairs its provider
  // offers. The book holds one status per source key (desktop/project.ts readContent); an older payload lacks them.
  function sourceStatus(book: OpenProject, key: string) {
    const status = book.sources?.[key];
    return {
      state: status ? status.state : null,
      problem: status?.problem ? status.problem : null,
      repairs: status?.repairs ? [...status.repairs] : [],
    };
  }

  // The keywords a photo's provider reported with its facts: a provider-owned key of the fact's `extra`
  // (ADR 0014), whatever the provider — only Apple Photos' addon reads them today. Bounded and strings only.
  function photoKeywords(extra: { keywords?: unknown } | undefined) {
    const words = extra?.keywords;
    if (!Array.isArray(words) || !words.length || words.length > 100) return [];
    return words.flatMap((word) => typeof word === 'string' && word.trim() ? [word.trim()] : []);
  }

  // A readable local file's path, or null: the strip never offers a file it cannot open.
  async function localFilePath(path: string | undefined) {
    if (!path) return null;
    try {
      const info = await stat(path);
      return info.isFile() ? path : null;
    } catch {
      return null;
    }
  }

  // Where a text's original is: the book's own file, or a linked file elsewhere on this Mac.
  async function textOriginalPath(book: OpenProject, reference: TextReference) {
    const path = sourcePath(reference);
    if (sourceLinked(reference)) return await localFilePath(path);
    try {
      return await containedPath(book.folder, path);
    } catch {
      return null;
    }
  }

  // The book's placements of photos and texts, as the editor computes the usage its strip shows (App.tsx):
  // placed pages numbered by the format's page sequence, cover placements restricted to the cover's active
  // layout, and content a layout change set aside reported separately (UI-016).
  async function assetsUsage(saved: OpenProject): Promise<AssetsUsageMap> {
    const book = await shown(saved);
    let info: TemplateInfo | undefined;
    try {
      info = (await loadTemplateInfo(book)).info;
    } catch { /* a book whose template will not load still gets its assets, with position labels */ }
    const coverLayouts = info ? coverLayoutsFor(info.coverLayouts, info.formatId) : {};
    const cover = book.project.cover;
    const coverBoxIds = cover && Object.hasOwn(coverLayouts, cover.definition)
      ? Object.keys(coverLayouts[cover.definition].boxes) : undefined;
    let pages: string[] = [];
    if (info) {
      try {
        const sequence = pageSequence(book.project.spreads.map((spread) => layoutFootprint(spread, info!.spreads)), info.format);
        pages = book.project.spreads.map((_, i) => pageLabel(sequence.spreads[i]?.page ?? {}));
      } catch { /* without page numbers, spreads fall back to position labels */ }
    }
    const labels = pages.length === book.project.spreads.length ? pages
      : book.project.spreads.map((_, i) => 'Spread ' + (i + 1));
    let usage: ReturnType<typeof assetUsage>;
    try {
      usage = assetUsage(book, labels, coverBoxIds, info?.spreads);
    } catch {
      usage = assetUsage(book, labels);
    }
    return { photo: usage.photo, text: usage.text, file: 'file' in usage ? usage.file as Record<string, SourcePlace[]> : {}, ...('aside' in usage && usage.aside ? { aside: usage.aside } : {}) };
  }

  // The sheets a person can go to for an asset, as the Electron asset menu lists them (asset-menu.ts): placements,
  // then places that keep it set aside.
  function assetsPlaces(sheets: readonly string[], places: readonly SourcePlace[] | undefined, aside: readonly SourcePlace[] | undefined) {
    const entries = [...(places ?? []).map((place) => ({ place, suffix: '' })), ...(aside ?? []).map((place) => ({ place, suffix: ' (Set Aside)' }))];
    return entries.flatMap(({ place, suffix }) => {
      const sheet = sheets.indexOf(place.spread);
      return sheet < 0 ? [] : [{ label: usageLabel(place.pages) + suffix, sheet }];
    });
  }

  async function assetsState(): Promise<AssetsState> {
    // One consistent snapshot: the book is read from the reference taken here, whatever mutations follow.
    const book = session.book;
    const current = summary();
    const usage = await assetsUsage(book);
    const sheets = await sheetIds(book);
    const importOrder = new Map(Object.keys(current.photoIndex).map((id, index) => [id, index]));
    const photos: AssetsPhoto[] = [];
    for (const { id, title } of sourceList(current, 'photo')) {
      const photo = book.photos.get(id);
      const fact = book.unavailablePhotos?.[id];
      // The curation keys of `extra` are reserved for their meaning (ADR 0014), whatever the provider.
      const extra = photo?.extra ?? fact?.extra;
      const rating = typeof extra?.rating === 'number' && Number.isFinite(extra.rating) ? extra.rating : null;
      const flag = extra?.flag === 'pick' || extra?.flag === 'reject' ? extra.flag : null;
      const color = (sourceColors as readonly unknown[]).includes(extra?.color) ? extra!.color as string : null;
      const provider = stripSource(current, 'photo', id) ?? null;
      const date = photoDate(current, id);
      const size = photo ?? fact;
      // One thumbnail at a time through the photo queue, so a strip refresh never holds up the editor's decodes.
      let thumbnailPath: string | null = null;
      if (photo) {
        try {
          thumbnailPath = await localFilePath(await queuedPhotoFile(photo, 'thumb', undefined, 1, upright));
        } catch { /* an unreadable original leaves the strip without a thumbnail */ }
      }
      const places = usage.photo[id];
      const aside = usage.aside?.photo[id];
      const status = sourceStatus(book, 'photo:' + id);
      photos.push({
        id,
        title,
        fileName: photoSourceName(book, id),
        thumbnailPath,
        originalPath: photo ? await localFilePath(photo.original) : null,
        rating,
        flag,
        color,
        favorite: extra?.favorite === true,
        provider,
        sourceState: status.state,
        sourceProblem: status.problem,
        repairs: status.repairs,
        keywords: photoKeywords(extra),
        caption: current.photoProvided?.[id]?.caption?.trim() || null,
        properties: (propertiesOf(provider ?? undefined)?.properties ?? []).map(({ kind }) => kind),
        captured: captureWallTime(date?.captured, date?.capturedEstimated) ?? null,
        capturedEstimated: date?.capturedEstimated === true,
        importIndex: importOrder.get(id) ?? photos.length,
        usage: assetsUsageLabel(places, aside),
        unused: !places?.length && !aside?.length,
        places: assetsPlaces(sheets, places, aside),
        aspectRatio: size && size.width > 0 && size.height > 0 ? size.width / size.height : null,
      });
    }
    const texts: AssetsText[] = [];
    for (const [id, reference] of Object.entries(book.project.texts)) {
      const dialect = textDialect(book.project.texts, id);
      const source = book.texts[id];
      const parts = source === undefined ? { heading: undefined as string | undefined, body: '' } : excerpt(source, dialect);
      const places = usage.text[id];
      const aside = usage.aside?.text[id];
      const status = sourceStatus(book, 'markdown:' + id);
      texts.push({
        id,
        title: parts.heading ?? sourceFileName(reference),
        fileName: sourceFileName(reference),
        excerpt: parts.body,
        words: source === undefined ? 0 : words(source, dialect),
        originalPath: await textOriginalPath(book, reference),
        provider: sourceLinked(reference) ? 'linked' : 'package',
        sourceState: status.state,
        sourceProblem: status.problem,
        repairs: status.repairs,
        importIndex: texts.length,
        usage: assetsUsageLabel(places, aside),
        unused: !places?.length && !aside?.length,
        places: assetsPlaces(sheets, places, aside),
      });
    }
    const files: AssetsFile[] = [];
    for (const [id, reference] of Object.entries(book.project.files)) {
      const places = usage.file?.[id];
      const status = sourceStatus(book, 'file:' + id);
      files.push({
        id,
        fileName: sourceFileName(reference),
        originalPath: await textOriginalPath(book, reference),
        provider: sourceLinked(reference) ? 'linked' : 'package',
        sourceState: status.state,
        sourceProblem: status.problem,
        repairs: status.repairs,
        usage: places?.length ? places.map(({ pages }) => usageLabel(pages)).join(', ') : '',
        unused: !places?.length,
        places: assetsPlaces(sheets, places, undefined),
      });
    }
    // The extensions the template's file parameters accept: what the Files tab's Import… offers. A template that
    // will not load offers none.
    let fileTypes: string[] = [];
    try { fileTypes = fileExtensions((await loadTemplateInfo(book)).info); } catch { /* photos and Markdown only */ }
    return { book: book.project.bookId ?? book.project.title, photos, texts, files, fileTypes, importMode: book.project.importMode ?? 'copy' };
  }

  // Edit render data as production serves it: 1400 px preview renditions. render.tsx swaps in thumbnails
  // only for its thumbs/layouts panels; view=sheet renders as view=book with full previews. An export snapshot
  // (print PDF, authoring check) reads the book in 'export' mode with full-resolution photo URLs of its own
  // session, exactly as Electron's export sessions serve them (document-session.ts runExport, checkOpenBook).
  function renderDataFor(book: OpenProject, id: string, mode: 'edit' | 'export' = 'edit') {
    return renderData(book, id, mode, originsFor(book), 'imageflow://render', mode === 'edit' ? photoRoute : undefined);
  }

  function currentBook(id: string) {
    if (id !== activeId) throw new Error(bookChanged);
    return session.book;
  }

  // One queue for every operation that mutates the open book (save, undo/redo, reload and sidebar commands):
  // browser saves and host commands arrive on different sockets, and without serialization two of them could
  // interleave across `await` boundaries and corrupt ProjectSession's undo/redo history. Every task re-checks
  // the active revision inside the critical section, so a call queued behind another either sees the newer
  // book or fails with "the book changed" instead of double-committing.
  let mutationWork: Promise<unknown> = Promise.resolve();
  // Tasks queued or running: the book is busy while there is one.
  let pendingMutations = 0;
  function serializedMutation<T>(task: () => Promise<T>): Promise<T> {
    // close() waits for the queue as it was, then gives up the writer lock: nothing may join it afterwards.
    if (closed) return Promise.reject(new Error('The book is closing.'));
    pendingMutations++;
    const next = mutationWork.then(task);
    const settled = () => { pendingMutations--; };
    mutationWork = next.then(settled, settled);
    return next;
  }

  /** Holds the book until the returned function is called: the queue's next task, so the book is busy at once. */
  function claim() {
    let release!: () => void;
    const held = new Promise<void>((resolve) => { release = resolve; });
    void serializedMutation(() => held).catch(() => { /* the service is closing: there is nothing to hold */ });
    return release;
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

  // The import commands, the document service's share of desktop/main.ts's source actions: the book steps run here in
  // plain Node on the same loaders (importIntoProject, importProvidedPhotos, relocateSource, relinkFolder), and the
  // host shows every dialog — the open panel, the copy/link choice, the locate pickers — before it sends a command.
  type ImportCommand = {
    op?: unknown; paths?: unknown; mode?: unknown; kind?: unknown; accept?: unknown; locators?: unknown;
  };
  type ImportOutcome = { changed: boolean; imported: string[]; counts?: ImportCounts; message: string };

  // What one import ends in: the book as Electron's DocumentSession.importFiles leaves it (one undoable step that
  // removes what the import added) plus the notice the Electron status bar shows (src/import-feedback.ts).
  async function commitImport(before: OpenProject, next: OpenProject, imported: string[], counts: ImportCounts | undefined): Promise<ImportOutcome> {
    if (next === before || !imported.length) {
      return { changed: false, imported, counts, message: importFeedback(imported.length, counts) };
    }
    session.adoptExternal(before);
    // One Undo step removes what the import added (F-044): the membership flags make it replay only those changes.
    session.record(next, 'Import assets', true, false);
    activate(next);
    emitProjectChanged();
    return { changed: true, imported, counts, message: importFeedback(imported.length, counts) };
  }

  /** The request the strip's "Import…" panel answers, without the panel: `paths` are what it chose, `mode` its choice. */
  async function importFilesCommand(request: ImportCommand): Promise<ImportOutcome> {
    if (request.op !== 'files') throw new Error('Unknown import action.');
    const paths = request.paths;
    if (!Array.isArray(paths) || !paths.length || paths.length > 1000 || !paths.every((path) => typeof path === 'string')) {
      throw new Error('Choose files to import.');
    }
    if (request.kind !== undefined && request.kind !== 'photo' && request.kind !== 'markdown' && request.kind !== 'file') throw new Error('Unknown import type.');
    if (request.kind === 'file' && (!Array.isArray(request.accept) || !request.accept.length ||
        !request.accept.every((ext) => typeof ext === 'string' && /^\.[a-z0-9]{1,10}$/.test(ext)))) throw new Error('Invalid file import.');
    const mode = request.mode === undefined ? undefined : request.mode === 'copy' || request.mode === 'link' ? request.mode : undefined;
    if (request.mode !== undefined && mode === undefined) throw new Error('Unknown import mode.');
    const book = session.book;
    // Without a kind, `accept` lists the extensions of the template's file parameters, as the editor's own import
    // request carries them (App.tsx importFiles). A template that will not load leaves photos and Markdown.
    let accept = request.kind === 'file' ? [...request.accept as string[]] : undefined;
    if (request.kind === undefined) {
      try { accept = fileExtensions((await loadTemplateInfo(book)).info); } catch { /* photos and Markdown only */ }
    }
    // Photos dragged from Photos.app arrive as small copies inside its library (ADR 0013): the plain Node process
    // cannot read the library (no bundle, so the addon reports 'unsupported-build'), so photosDrop refuses them with
    // the same words the Electron app uses, and the host shows them.
    if (request.kind === 'markdown' || request.kind === 'file') {
      if (paths.some((path) => photosLibraryOf(path))) throw new Error('Photos from the Photos library can only be placed as photos.');
    }
    const fromPhotos = await photosDrop(paths, nativePhotos, async () => 'denied');
    // A folder imports its regular files, a Photos library inside it never: those are small copies Photos keeps for
    // itself, exactly as desktop/main.ts's importFiles walks the chosen paths.
    const files: string[] = [];
    const collect = async (folder: string) => {
      for (const entry of await readdir(folder, { withFileTypes: true })) {
        if (entry.name.startsWith('.') || (entry.isDirectory() && photosLibraryOf(entry.name))) continue;
        const path = join(folder, entry.name);
        if (entry.isDirectory()) await collect(path);
        else if (entry.isFile()) files.push(path);
      }
    };
    for (const path of fromPhotos.rest) {
      if ((await stat(path)).isDirectory()) await collect(path);
      else files.push(path);
    }
    const importRequest: ImportRequest = { ...(request.kind !== undefined ? { kind: request.kind } : {}), ...(mode ? { mode } : {}),
      ...(accept ? { accept } : {}) };
    const result = await importIntoProject(book, importRequest, [...new Set(files)], undefined, { origin: 'app', label: 'Import assets' }, fromPhotos.locators);
    for (const path of [...result.createdDirectories, ...result.copied]) await watcher.recordWrite(book.folder, path);
    return await commitImport(book, result.book, result.imported, result.counts);
  }

  /**
   * Photos of another provider, by their locators: what the app's picker chose (Apple Photos, named in the app process
   * because the plain Node service cannot read the library) or what the Lightroom plugin has selected. The same host
   * step a file import ends in (desktop/project.ts importProvidedPhotos).
   */
  async function importProvidedCommand(request: ImportCommand): Promise<ImportOutcome> {
    if (request.op !== 'provided') throw new Error('Unknown import action.');
    const locators = request.locators;
    if (!Array.isArray(locators) || !locators.length || locators.length > 5000) throw new Error('Choose photos to import.');
    const checked: PhotoLocator[] = [];
    for (const locator of locators) {
      if (!locator || typeof locator !== 'object' || Array.isArray(locator)) throw new Error('Invalid photo locator.');
      const { provider, cloud, local, catalog, uuid, name } = locator as Record<string, unknown>;
      const cleanName = (value: unknown) => typeof value === 'string' && value.length <= 255 && !/[\x00-\x1f/\\]/.test(value) ? value : undefined;
      if (provider === 'photos' && isPhotosIdentifier(cloud) && (local === undefined || isPhotosIdentifier(local))) {
        const entry: PhotosLocator = { provider: 'photos', cloud, ...(local !== undefined ? { local } : {}), ...(cleanName(name) ? { name: name as string } : {}) };
        checked.push(entry);
      } else if (provider === 'lightroom' && isLightroomIdentifier(catalog) && isLightroomIdentifier(uuid)) {
        const entry: LightroomLocator = { provider: 'lightroom', catalog, uuid, ...(cleanName(name) ? { name: name as string } : {}) };
        checked.push(entry);
      } else throw new Error('Invalid photo locator.');
    }
    const book = session.book;
    const result = await importProvidedPhotos(book, checked, { checkpoint: { origin: 'app', label: 'Import assets' } });
    return await commitImport(book, result.book, result.imported, result.counts);
  }

  // The repair actions of the asset menu (src/asset-menu.ts): everything but the dialogs, which the host shows. A
  // location repair is recorded as Electron records it: present in the book, never undoable.
  type SourceCommand = { op?: unknown; key?: unknown; keys?: unknown; path?: unknown; folder?: unknown; name?: unknown };
  type SourceOutcome = { changed: boolean; message?: string; affected?: string[]; created?: string; connection?: { catalog?: string; plugin: string }; selection?: { catalog: string; photos: { uuid: string; name?: string }[] } };

  async function sourceCommand(request: SourceCommand): Promise<SourceOutcome> {
    const op = request.op;
    const book = session.book;
    const keys = request.keys === undefined ? request.key !== undefined ? [request.key] : undefined : request.keys;
    if (keys !== undefined && (!Array.isArray(keys) || !keys.length || keys.length > 1000 || !keys.every((key) => typeof key === 'string'))) {
      throw new Error('Invalid asset selection.');
    }
    if (op === 'lightroom-state') {
      const connection = lightroom?.connection;
      return { changed: false, ...(connection ? { connection: { ...(connection.catalog.name ? { catalog: connection.catalog.name } : {}),
        plugin: connection.plugin.version } } : {}) };
    }
    if (op === 'lightroom-selection') {
      if (!lightroom?.connection) throw new Error('Lightroom Classic is not running, or its ImageFlow plugin is not connected.');
      const selection = parseResult(selectionResultSchema, await lightroom.request('selection', {}, { timeout: 30_000 }), 'selection');
      return { changed: false, selection };
    }
    if (op === 'show-lightroom') {
      if (!lightroom) throw new Error('Lightroom Classic is not available.');
      const locators = sourceEntries({ project: book.project, photoIndex: book.photoIndex })
        .filter((entry): entry is PhotoSourceEntry => entry.kind === 'photo' && !!keys?.includes(entry.key))
        .flatMap((entry): LightroomLocator[] => entry.locator.provider === 'lightroom' ? [entry.locator as LightroomLocator] : []);
      const message = await showInLightroom(lightroom, locators);
      return { changed: false, ...(message ? { message } : {}) };
    }
    if (op === 'launch') {
      // Offered where the photo's provider offers it (`SourceProvider.repairs`); once the plugin connects, the
      // provider's watch reports the photos and the book observes them again (ADR 0011, §4.4).
      await launchLightroom();
      return { changed: false, ...(lightroom?.connection ? {} : { message: 'Opening Lightroom Classic. Its photos come back once the ImageFlow plugin connects.' }) };
    }
    if (op === 'retry') {
      // Retry reads the book's sources again, as the Electron asset menu's Retry does: the book reloads from
      // disk (its provider photos are observed again — a Lightroom that came back, a drive that returned).
      const next = await loadBook(bookFolder);
      const changed = next !== session.book;
      adoptBook(next);
      emitProjectChanged();
      return { changed, message: 'Read the book’s sources again.' };
    }
    if (op === 'locate') {
      if (typeof request.key !== 'string' || !request.key) throw new Error('Choose one asset to locate.');
      if (typeof request.path !== 'string' || !request.path) throw new Error('Choose the file to use for this asset.');
      const next = await relocateSource(book, request.key, request.path, false);
      return await commitLocation(book, next, 'Located ' + sourceEntries({ project: next.project, photoIndex: next.photoIndex }).find(({ key }) => key === request.key)?.name + '.');
    }
    if (op === 'locate-folder') {
      if (typeof request.folder !== 'string' || !request.folder) throw new Error('Choose the folder to look in.');
      // Every missing source the folder holds is located and approved, not only the selected ones (F-045): choosing the
      // folder is the approval.
      const result = await relinkFolder(book, request.folder);
      const names = new Map(sourceEntries({ project: book.project, photoIndex: book.photoIndex }).map((entry) => [entry.key as string, entry.name]));
      const message = result.repaired + (result.repaired === 1 ? ' asset located.' : ' assets located.')
        + (result.ambiguous.length ? ' Multiple matches need Locate… for: ' + result.ambiguous.map((key) => names.get(key) ?? 'an asset').join(', ') : '');
      return await commitLocation(book, result.book, message);
    }
    if (op === 'remove') {
      // Remove from Book (src/source-removal.ts through desktop/source-actions removeSources): the registry entries and
      // every placement go in one undoable step, the copied bytes stay in the book for Undo. The host confirmed what is placed.
      if (!keys) throw new Error('Select assets first.');
      const usage = await assetsUsage(book);
      const spreads = new Set<string>();
      for (const key of keys as string[]) {
        const [kind, ...rest] = key.split(':');
        const id = rest.join(':');
        const list = kind === 'photo' ? usage.photo[id] : kind === 'markdown' ? usage.text[id] : usage.file[id];
        for (const place of list ?? []) spreads.add(place.spread);
      }
      const next = await removeSources(book, keys as string[]);
      if (next === book) return { changed: false };
      session.adoptExternal(book);
      session.record(next, 'Remove assets', true, false);
      activate(next);
      emitProjectChanged();
      return { changed: true, message: (keys as string[]).length === 1 ? 'Removed from the book. Undo brings it back.' : 'Removed ' + (keys as string[]).length + ' assets from the book. Undo brings them back.',
        affected: [...spreads] };
    }
    if (op === 'rename') {
      // Renames the book's own copy of a text or file (renameSource): a stored file's name changes on disk, so, as in the
      // Electron app, the step is present in the book but not undoable.
      if (typeof request.key !== 'string' || !request.key) throw new Error('Choose one asset to rename.');
      const stored = (of: OpenProject) => (sourceEntries({ project: of.project, photoIndex: of.photoIndex })
        .find(({ key }) => key === request.key) as FileSourceEntry | undefined)?.path;
      const next = await renameSource(book, request.key, request.name);
      if (next === book) return { changed: false };
      // The rename is the service's own write: the name that is gone and the one that came are recorded, so the watcher
      // does not load the book again for them. It keeps watching meanwhile, and an outside change is still seen.
      for (const path of new Set([stored(book), stored(next)])) if (path) await watcher.recordWrite(book.folder, join(book.folder, path));
      const name = sourceEntries({ project: next.project, photoIndex: next.photoIndex }).find(({ key }) => key === request.key)?.name;
      return await commitLocation(book, next, 'Renamed to ' + name + '.');
    }
    if (op === 'new-text') {
      // New Text (desktop/markdown-windows.ts create): an empty Markdown file in the book's texts folder, one undoable step.
      if (typeof request.name !== 'string') throw new Error('Name the text.');
      const texts = join(book.folder, 'texts');
      const hadTexts = await stat(texts).then(() => true, () => false);
      const created = await createMarkdownSource(book, request.name);
      if (!hadTexts) await watcher.recordWrite(book.folder, texts);
      const text = sourceEntries(created.book).find((entry) => entry.key === 'markdown:' + created.id) as FileSourceEntry;
      await watcher.recordWrite(book.folder, join(book.folder, text.path));
      session.adoptExternal(book);
      session.record(created.book, 'Create text');
      activate(created.book);
      emitProjectChanged();
      return { changed: true, message: 'Created ' + request.name.trim().replace(/\.md$/i, '') + '.md.', created: 'markdown:' + created.id };
    }
    throw new Error('Unknown source action.');
  }

  /** A location repair as Electron records it: a non-undoable step that keeps the book's sources as they now are. */
  async function commitLocation(before: OpenProject, next: OpenProject, message: string): Promise<SourceOutcome> {
    if (next === before) return { changed: false, message };
    session.adoptExternal(before);
    session.record(next, 'Asset location changed', false);
    activate(next);
    emitProjectChanged();
    return { changed: true, message };
  }

  // Print export and the authoring check, the document service's share of desktop/main.ts's export and Book check
  // pipelines, run as background jobs beside the command stream: the editor keeps working while they render
  // (Electron's exports and checks run beside editing the same way). Each reports through `jobListener` and
  // answers one command at a time.

  type ExportRequest = { op?: unknown; surface?: unknown; path?: unknown; token?: unknown };
  type ExportStart = { started: boolean };
  type ExportOutcome = { cancelled: boolean } | { saved: string } | { discarded: boolean };

  /** A staged export nobody committed or discarded yet, keyed by its token. */
  const stagedExports = new Map<string, string>();
  let exportJob: AbortController | undefined;

  const exportReport = (text: string, count?: { done: number; total: number }) => {
    jobListener?.(count ? { kind: 'progress', text, done: count.done, total: count.total, cancel: true }
      : { kind: 'progress', text });
  };

  /** Renders one print surface to a staged PDF in the workspace and reports it: the host reviews the findings
   *  and then commits the staging to the destination (or discards it), as the Electron app's own dialog decides. */
  async function runExport(surface: 'cover' | undefined, job: AbortController) {
    const token = randomUUID();
    try {
      job.signal.throwIfAborted();
      exportReport(surface === 'cover' ? 'Rendering cover…' : 'Preparing export…');
      const privateCache = await mkdtemp(join(cache, 'export-'));
      try {
        // The same export load as the Electron app's runExport (document-session.ts): a private, pinned copy of
        // the book whose placed photos without a file are materialized first, so the PDF prints their
        // full-resolution originals. A cancelled load still returns, drawing from previews; the abort below
        // then stops the export before anything is staged.
        const revisionBefore = activeId;
        const book = await loadProject(bookFolder, privateCache, true, true, {
          ...(surface ? { surface } : {}),
          progress: ({ done, total }) => {
            if (total) {
              if (done < total) exportReport('Preparing originals', { done, total });
              else exportReport('Preparing export…');
            }
          },
        });
        job.signal.throwIfAborted();
        const fonts = bundledFontNames(book.assets.files);
        const id = randomUUID();
        renders.set(id, { id, book, mode: 'export', pictureSession: makePictureSession(book) });
        try {
          const url = renderOrigin + '/render/' + id + (surface === 'cover' ? '?view=cover' : '');
          exportReport(surface === 'cover' ? 'Rendering cover…' : 'Rendering spreads…');
          let target: ReturnType<typeof printTarget> | undefined;
          const { status, bytes } = await serviceChromium.printPdf(url,
            { secret: renderSecret, renderOrigin, budget: 'export' }, job.signal,
            (ready) => { target = printTarget(ready, surface); return target; });
          job.signal.throwIfAborted();
          const { bytes: finished, warnings, errors } =
            await finishBookPdf(status, target!, bytes, fonts, exportReport);
          // A save that landed while the export worked would print a revision that no longer exists: refuse it,
          // exactly as the Electron app's export does.
          if (activeId !== revisionBefore) throw new Error('Assets changed during export. No PDF was saved; retry after the save finishes.');
          job.signal.throwIfAborted();
          const staged = join(cache, 'export-' + token + '.pdf');
          await writeFile(staged, finished, { signal: job.signal });
          stagedExports.set(token, staged);
          jobListener?.({ kind: 'exportDone', token, path: staged, warnings, errors });
        } finally {
          renders.delete(id);
        }
      } finally {
        await rm(privateCache, { recursive: true, force: true }).catch(() => {});
      }
    } catch (error) {
      jobListener?.(job.signal.aborted ? { kind: 'exportDone', token, cancelled: true }
        : { kind: 'exportDone', token, error: errorMessage(error) });
    } finally {
      if (exportJob === job) exportJob = undefined;
    }
  }

  async function exportCommand(request: ExportRequest): Promise<ExportStart | ExportOutcome> {
    const op = request.op;
    if (op === 'render' || op === 'start') {
      if (exportJob) throw new Error('An export is already running.');
      if (request.surface !== undefined && request.surface !== null && request.surface !== 'content' && request.surface !== 'cover') {
        throw new Error('Unknown export surface.');
      }
      const surface = request.surface === 'cover' ? 'cover' : undefined;
      const job = new AbortController();
      exportJob = job;
      void runExport(surface, job);
      return { started: true };
    }
    if (op === 'cancel') {
      exportJob?.abort();
      return { cancelled: !!exportJob };
    }
    if (op === 'commit') {
      if (typeof request.token !== 'string' || !request.token) throw new Error('The exported PDF is missing.');
      if (typeof request.path !== 'string' || !request.path || request.path.length > 2048) throw new Error('Choose where to save the PDF.');
      const staged = stagedExports.get(request.token);
      if (!staged) throw new Error('Nothing to save: the exported PDF is gone. Export it again.');
      stagedExports.delete(request.token);
      try {
        await savePdf(request.path, new Uint8Array(await readFile(staged)), new AbortController().signal);
      } finally {
        await rm(staged, { force: true }).catch(() => {});
      }
      return { saved: request.path };
    }
    if (op === 'discard') {
      if (typeof request.token !== 'string') throw new Error('The exported PDF is missing.');
      const staged = stagedExports.get(request.token);
      if (staged) {
        stagedExports.delete(request.token);
        await rm(staged, { force: true }).catch(() => {});
      }
      return { discarded: true };
    }
    throw new Error('Unknown export action.');
  }

  // The authoring check (desktop/check.ts checkProject): a read-only render of the book whose findings drive the
  // status bar's book-check badge. One at a time; a request that lands while one runs queues a re-run, so the
  // badge always ends at the book's current state.
  type CheckRequest = { op?: unknown };
  type CheckStart = { started: boolean; queued?: boolean };
  let checkJob: AbortController | undefined;
  let checkAgain = false;
  const checkRenditions = new CheckRenditionCache();

  async function runCheck(job: AbortController) {
    try {
      const book = session.book;
      // The render checkProject asks for: one `?view=check` frame of the book it loaded, reporting the ready
      // status whose errors and warnings are the check's findings (desktop/preview.ts checkBookRender's role).
      const render: Parameters<typeof checkProject>[3] = async (snapshot, _preview, signal, _inspect, _cover) => {
        const id = randomUUID();
        renders.set(id, { id, book: snapshot, mode: 'export', pictureSession: makePictureSession(snapshot) });
        try {
          const status = await serviceChromium.renderStatus(renderOrigin + '/render/' + id + '?view=check',
            { secret: renderSecret, renderOrigin, budget: 'check' }, signal);
          if (status.state !== 'ready') throw new Error(status.message ?? 'The book did not render.');
          return { status: status as Extract<RenderStatus, { state: 'ready' }> };
        } finally {
          renders.delete(id);
        }
      };
      const result = await checkProject(book, cache, {}, render, job.signal, undefined, checkRenditions);
      const { diagnostics, ...report } = result;
      jobListener?.({ kind: 'checkDone', report: { ...report, issues: diagnostics } });
    } catch (error) {
      jobListener?.({ kind: 'checkDone', report: { state: 'error' as const, revision: null, issues: [{
        code: 'authoring-check-failed', stage: 'render' as const, severity: 'error' as const, message: errorMessage(error) }] } });
    } finally {
      if (checkJob === job) checkJob = undefined;
      if (checkAgain) {
        checkAgain = false;
        void startCheck();
      }
    }
  }

  function startCheck(): CheckStart {
    if (checkJob) {
      checkAgain = true;
      return { started: false, queued: true };
    }
    const job = new AbortController();
    checkJob = job;
    void runCheck(job);
    return { started: true };
  }

  function checkCommand(request: CheckRequest): CheckStart {
    if (request.op !== 'run' && request.op !== 'start') throw new Error('Unknown check action.');
    return startCheck();
  }

  // What the app needs to know about the book as a whole: its title (the export panel's default name), whether
  // it has a cover (the export menu's cover item), and the print size its sheets have in mm (zoom to actual
  // size). A template that will not load leaves the sizes out; the app falls back to fit-only zoom.
  async function bookInfo() {
    const book = await shown(session.book);
    const info: { title: string; hasCover: boolean; editsInPlace: boolean; formatLabel?: string; sheetWidthMM?: number; sheetHeightMM?: number } = {
      title: book.project.title || basename(book.folder),
      hasCover: !!book.project.cover,
      editsInPlace: workspace?.mode === 'persistent',
    };
    try {
      const { info: template } = await loadTemplateInfo(book);
      const resolved = resolveFormat(template.format);
      info.formatLabel = template.format.label;
      info.sheetWidthMM = resolved.spreadWidth;
      info.sheetHeightMM = resolved.height;
    } catch { /* the title and cover still serve; the app zooms without print sizes */ }
    return info;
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
    const policy = renderPolicy(productionCsp, originsFor(snapshot.book)) + '; frame-ancestors ' + origin + "; base-uri 'self'";
    return { policy, snapshot };
  }

  const backend = {
    kind: 'node',
    allowsPictureWrites: true,
    bookFolder,
    workDirectory: work,
    get activeId() { return activeId; },
    get renderOrigin() { return renderOrigin; },
    hostWithout,

    setOrigins(origins: { editorOrigin: string; renderOrigin: string; secret?: string }) {
      editorOrigin = origins.editorOrigin;
      renderOrigin = origins.renderOrigin;
      if (typeof origins.secret === 'string') renderSecret = origins.secret;
    },

    async subscribe(listener: (channel: string, payload: unknown) => void) {
      statusListener = listener;
      return () => { if (statusListener === listener) statusListener = undefined; };
    },

    /** Long jobs (a print export, an authoring check) report through this one listener: the worker turns each
     *  event into a protocol line for the app. */
    setJobListener(listener: ((event: JobEvent) => void) | undefined) {
      jobListener = listener;
    },

    async call(method: string, args: unknown[]) {
      switch (method) {
        case 'currentProject':
          // `sheets` is the sidebar's own list of sheet IDs (the cover only where the format has one), which the
          // embedded editor and the document service count a sheet index by.
          return { value: { ...summary(), sheets: await sheetIds(session.book) } };
        case 'renderData': {
          const [id] = args as [string];
          if (id !== activeId) return null;
          // activate() always keeps the active revision in `renders` (it is never the one pruned), so a
          // missing snapshot means the request is stale rather than a reason to fall back to a session
          // book whose picture scope was never prepared.
          const snapshot = renders.get(id);
          if (!snapshot) return null;
          ensurePreviewPictureScope(snapshot.pictureSession);
          return renderDataFor(snapshot.book, id);
        }
        case 'saveProject': {
          const [id, files, label] = args as [string, any, string | undefined];
          try {
            const value = await serializedMutation(async () => {
              currentBook(id);
              const next = await saveBook(files, typeof label === 'string' ? label : 'Book edit');
              activate(next);
              return summary();
            });
            return { value };
          } catch (error) {
            return { error: errorMessage(error) };
          }
        }
        case 'reload': {
          // Reload the opened book from disk on request, bundling its template again, as the watcher does by itself.
          try {
            const value = await serializedMutation(async () => {
              adoptBook(await loadBook(bookFolder));
              return summary();
            });
            return { value };
          } catch (error) {
            return { error: errorMessage(error) };
          }
        }
        case 'history': {
          const [id, direction] = args as [string, 'undo' | 'redo'];
          try {
            const value = await serializedMutation(async () => {
              currentBook(id);
              if (direction !== 'undo' && direction !== 'redo') throw new Error('Unknown history action.');
              const next = await session.undo(direction);
              activate(next);
              return summary();
            });
            return { value };
          } catch (error) {
            return { error: errorMessage(error) };
          }
        }
        case 'editorNetwork': {
          const [id, requested] = args as [string, unknown];
          try {
            currentBook(id);
            const allowed = originsFor(session.book);
            const wanted = Array.isArray(requested) ? requested.filter((origin): origin is string => typeof origin === 'string') : [];
            return { value: { origins: wanted.filter((origin) => allowed.includes(origin)) } };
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
            const value = await serializedMutation(async () => {
              if (request?.op !== 'state') requireCurrentSheets(request?.revision);
              return sidebarCommand(request);
            });
            return { value };
          } catch (error) {
            return { error: errorMessage(error) };
          }
        }
        case 'layouts': {
          // The layout picker's state query and switch (#535): both on the mutation queue, so a state read never
          // sees a book a queued save is about to replace and a switch never interleaves with one.
          const [request] = args as [LayoutsRequest];
          try {
            const value = await serializedMutation(async () => {
              if (request?.op !== 'state') requireCurrentSheets(request?.revision);
              return layoutsCommand(request);
            });
            return { value };
          } catch (error) {
            return { error: errorMessage(error) };
          }
        }
        case 'inspector': {
          // The native Inspector's state query and parameter edit (#536), on the mutation queue like layouts.
          const [request] = args as [InspectorRequest];
          try {
            const value = await serializedMutation(async () => {
              if (request?.op !== 'state') requireCurrentSheets(request?.revision);
              return inspectorCommand(request);
            });
            return { value };
          } catch (error) {
            return { error: errorMessage(error) };
          }
        }
        case 'assets': {
          try {
            return { value: await assetsState() };
          } catch (error) {
            return { error: errorMessage(error) };
          }
        }
        case 'import': {
          // The import command the host sends once its panel or picker answered: `files` for the panel and drops
          // (and a Photos drag, which photosDrop turns away or into locators), `provided` for photos without files
          // the host named (the Photos picker, the Lightroom selection). A book change, on the mutation queue.
          const [request] = args as [ImportCommand];
          try {
            const task = request?.op === 'files' ? () => importFilesCommand(request) : request?.op === 'provided' ? () => importProvidedCommand(request) : undefined;
            if (!task) throw new Error('Unknown import action.');
            const value = await serializedMutation(task);
            return { value };
          } catch (error) {
            return { error: errorMessage(error) };
          }
        }
        case 'source': {
          // The asset menu's provider and repair commands: locate and locate-folder change the book (the mutation
          // queue), the rest only ask Lightroom Classic or open it.
          const [request] = args as [SourceCommand];
          try {
            const value = await serializedMutation(() => sourceCommand(request));
            return { value };
          } catch (error) {
            return { error: errorMessage(error) };
          }
        }
        case 'export': {
          // The host's print export (Export PDF…): `render` starts the background job whose result arrives as a
          // job event, `commit`/`discard` decide the staged PDF, `cancel` stops a running render.
          const [request] = args as [ExportRequest];
          try {
            return { value: await exportCommand(request) };
          } catch (error) {
            return { error: errorMessage(error) };
          }
        }
        case 'check': {
          // The authoring check behind the status bar's book-check badge: one background job at a time, a request
          // that lands while one runs queues a re-run.
          const [request] = args as [CheckRequest];
          try {
            return { value: checkCommand(request) };
          } catch (error) {
            return { error: errorMessage(error) };
          }
        }
        case 'bookInfo': {
          try {
            return { value: await bookInfo() };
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
      if (!('policy' in found)) return found;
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
          body: (method === 'PUT' || method === 'POST') && init.body ? new Uint8Array(init.body) : undefined,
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
        const data = renderDataFor(snapshot.book, id, snapshot.mode);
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
        // An export snapshot's plain photo URLs serve its full-resolution originals (with the width a picture
        // asks for), as Electron's export sessions do; edit snapshots serve the 1400 px previews.
        const rendition = kind === 'thumb' ? 'thumb' : kind === 'proof-photo' ? 'export' : snapshot.mode === 'export' ? 'export' : 'preview';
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
      watcher.discard();
      clearTimeout(linkedTimer);
      linkedWatch?.stop();
      // The Lightroom bridge removes its own file only while the token is still this run's, so a concurrently
      // running Electron app keeps its connection.
      await lightroom?.stop().catch(() => {});
      // Long jobs stop with the service: a running export or check aborts, its Chromium closes, and nobody's
      // staged PDF survives the workspace.
      exportJob?.abort();
      checkJob?.abort();
      await serviceChromium.close().catch(() => {});
      const settledWithin = (work: Promise<unknown>, ms: number) => Promise.race([
        work.then(() => true, () => true),
        new Promise<false>((resolve) => { const timer = setTimeout(() => resolve(false), ms); timer.unref?.(); }),
      ]);
      await settledWithin(checkRenditions.close(), 5000);
      // A save, import or repair still running finishes before anything it writes under is given up.
      const idle = await settledWithin(mutationWork, 10_000);
      // The sources first, as the desktop app does: a photo digest that ends while they are released is still among
      // the derived asset facts, which are written while the lock is still held (ADR 0010).
      await settledWithin(SourceStore.release(bookFolder), 5000);
      if (releaseLock) await AssetFacts.release(bookFolder).catch(() => {});
      // The session's rendition cache waits for any in-flight check job before it closes; bound that wait so
      // a stalled job can never keep the disposable work folder alive (and leak it) past close().
      await settledWithin(Promise.resolve(session.close()), 5000);
      // A write that would not end keeps the lock: this process then exits, and the next open finds its owner dead.
      if (idle) await unlock();
      else console.error('ImageFlow document service closed with a write still running; its writer lock ends with the process.');
      await removeWork();
    },
  };

  // Already-computed network trust for the built-in templates and the versions earlier releases shipped.
  let releasedHashesPromise: Promise<Set<string>> | undefined;
  function releasedHashes() {
    releasedHashesPromise ??= (async () => {
      try {
        const file = JSON.parse(await readFile(join(root, 'sample', 'released-templates.json'), 'utf8')) as { templates?: Record<string, unknown> };
        return new Set(Object.keys(file.templates ?? {}).filter((hash) => /^[a-f0-9]{64}$/.test(hash)));
      } catch { return new Set<string>(); }
    })();
    return releasedHashesPromise;
  }
  let builtInHashesPromise: Promise<Set<string>> | undefined;
  function builtInHashes() {
    builtInHashesPromise ??= (async () => {
      const hashes = new Set<string>();
      try {
        const list = JSON.parse(await readFile(join(root, 'sample', 'starters.json'), 'utf8')) as { folder?: string }[];
        for (const entry of list) {
          if (typeof entry.folder !== 'string') continue;
          try {
            const folder = join(root, 'sample', entry.folder, 'template');
            hashes.add(await hashTemplateFiles(folder, await listTemplateFiles(folder)));
          } catch { /* a missing or damaged built-in trusts nothing */ }
        }
      } catch { /* no built-in list: released hashes alone */ }
      return hashes;
    })();
    return builtInHashesPromise;
  }

  // Decides the origins a book's template may reach, as Electron's DocumentSession.prepareNetwork does for a
  // built-in or released built-in template. Runs before the backend is handed to the worker and for every load of
  // the book, also one that is then thrown away: it only says what that template may reach.
  async function prepareNetwork(book: OpenProject) {
    const hash = book.templateHash;
    let declared: string[] = [];
    try { declared = [...new Set((await loadTemplateInfo(book)).info.network ?? [])]; } catch { /* no template */ }
    let origins: string[] = [];
    if (hash && declared.length) {
      const trusted = (await releasedHashes()).has(hash) || (await builtInHashes()).has(hash);
      if (trusted) origins = declared;
    }
    if (!hash) return;
    const before = network.get(hash);
    network.set(hash, origins);
    // Warm frames' picture-cache scopes follow the origins the book may reach now.
    if (before?.join(' ') !== origins.join(' ')) {
      for (const snapshot of renders.values()) snapshot.pictureSession.pictureScope = undefined;
    }
  }

  try { await prepareNetwork(session.book); }
  catch (error) {
    await backend.close();
    throw error;
  }
  return backend;
}
