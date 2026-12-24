// The document service behind the native app, in plain Node: no Electron process. This is one book of it; what the
// process holds once, for every book, is context.ts.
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
//
// A book the app edits itself is followed instead (`follow`, follower.ts): read-only, kept up to date by `follow` calls.
//
// The book's template is code from whoever made the book. This process never evaluates it (#538): its declarations and
// sheet names come as data from a render frame (template-reader.ts).

import { mkdir, mkdtemp, readdir, readFile, realpath, rm, rmdir, stat, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { basename, extname, isAbsolute, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { createHash, randomUUID } from 'node:crypto';
import sharp from 'sharp';
import { assetTypes, containedPath, importIntoProject, importProvidedPhotos, loadProject, projectSummary, readProjectDocument, renderData, withPhotosReadAgain, withProjectFiles } from '../../desktop/project';
import type { CompiledTemplate, OpenProject } from '../../desktop/project';
import { ProjectSession } from '../../desktop/project-session';
import { ProjectWatcher } from '../../desktop/project-watch';
import { watchLinkedFiles } from '../../desktop/providers/files';
import { providerOf } from '../../desktop/providers';
import { backgroundPreviews, providedChanges } from '../../desktop/provided-photos';
import type { ProvidedChanges, WantedPreview } from '../../desktop/provided-photos';
import { PreviewFetches, PreviewRequests } from '../../desktop/preview-requests';
import type { Revisions, SourceProvider, SourceRef } from '../../desktop/source-provider';
import { createMarkdownSource, relocateSource, relinkFolder, removeSources, renameSource } from '../../desktop/source-actions';
import { madeThumbnail, photoFile } from '../../desktop/photos';
import { photosDrop } from '../../desktop/photos-drop';
import { photosLibrary, photosLibraryOf } from '../../desktop/photos-library';
import { launchLightroom } from '../../desktop/lightroom/launch';
import { showInLightroom } from '../../desktop/lightroom/show';
import { parseResult, selectionResultSchema } from '../../desktop/lightroom/protocol';
import { resolveKeyedPhoto } from '../../desktop/photo-route';
import type { PhotoScopes } from '../../desktop/photo-route';
import { PreviewPictureCache, ensurePreviewPictureScope, respondPreviewPicture } from '../../desktop/preview-picture-cache';
import { hostWithout } from '../../desktop/host-surfaces';
import { hashTemplateFiles, listTemplateFiles } from '../../desktop/template-hash.mjs';
import { renderPolicy } from '../../desktop/csp';
import { keepBookIn } from '../../desktop/book-folders';
import { approveNetwork, approvedNetwork, bookTrusted, replaceSourceAccess, transferSourceAccess, trustBook } from '../../desktop/source-access';
import { acquireProjectLock, saveIsPending } from '../../desktop/persistence';
import type { ProjectLock } from '../../desktop/persistence';
import { SourceStore } from '../../desktop/source-store';
import { AssetFacts } from '../../desktop/asset-facts';
import type { AssetFact } from '../../src/asset-facts';
import { readTemplatePreview } from '../../desktop/template-preview-file';
import { checkProject } from '../../desktop/check';
import { captureProjectInputs } from '../../desktop/revisions';
import { CheckRenditionCache } from '../../desktop/check-cache';
import { bundledFontNames } from '../../desktop/fonts';
import { finishBookPdf, printTarget, savePdf } from '../../desktop/export-pdf';
import { errorMessage, inPhotoTurn, serviceContext } from './context';
import type { BookHost, BookShare, ContextOptions } from './context';
import { pageOrigin } from './app-frames';
import { readyToPrint } from './pages';
import type { PageHost, RenderJob, Serve } from './pages';
import { DrawnSources } from './drawn-sources';
import { followerRefusal, givenTypes, missingFileCame, namesUnreadSource, readFollow, readTemplateBundle } from './follower';
import type { Follow, FollowRequest, GivenTypes, Manifests } from './follower';
import { showsOtherwise } from './handed-pictures';
import type { PictureReport } from './handed-pictures';
import { rewriteBundle, rewriteRenderBody } from './render-rewrite.mjs';
import { createTemplateReader, templateFault } from './template-reader';
import type { TemplateReader } from './template-reader';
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
import { insertionProblem, spreadMoves, spreadOrder, spreadSelectionOrder } from '../../src/spread-order';
import { continuedSpread, editorLayoutsAt, newEditorSpread, readEdit, resolveEditPath, writeEdit } from '../../src/editing';
import { assetUsage, asideText, fileExtensions, usageLabel } from '../../src/asset-usage';
import { captureWallTime, photoDate } from '../../src/photo-view';
import { propertiesOf, sourceColors } from '../../src/source-properties';
import { stripSource } from '../../src/photo-filter';
import { importFeedback } from '../../src/import-feedback';
import { isFileLocator, isLightroomIdentifier, isPhotosIdentifier } from '../../src/source-locator';
import type { LightroomLocator, Locator, PhotoLocator, PhotosLocator } from '../../src/source-locator';
import { boxBase, coverInstance, coverSheet, emptyCoverSheet, projectSchema, scopeSpread, withBookFormat } from '../../src/project';
import type { PageSide, SpreadState } from '../../src/project';
import { coverLayoutsFor, resolveCover } from '../../src/cover';
import { coverTemplate } from '../../src/cover-sheet';
import { textDialect } from '../../src/dialects';
import type { SourcePlace } from '../../src/editing';
import { excerpt, sourceList, sourceTitle, words } from '../../src/source-items';
import { boxDeclaration, setItemKeys } from '../../src/photo-sets';
import type { FileSourceEntry, SourceEntry } from '../../src/source-locations';
import { photoSourceName, sourceEntries, sourceFileName, sourceLinked, sourcePath } from '../../src/source-locations';
import type { PhotoSourceEntry } from '../../src/source-locations';
import type { TextReference } from '../../src/source-locations';
import { coverLayoutsOffered, storedCover, withDefaultCover } from '../../src/default-cover';
import type { ImportCounts, ImportRequest, Issue, ProjectChange, RenderStatus, TemplateInfo } from '../../src/desktop';
// The shapes of what this service answers are the protocol's: written there, and checked against what is built here.
import type { AssetPlace, AssetState, BookHistory, BookInfo, FamilyChoiceGroup, FileAsset, InspectorState, LayoutChoice,
  LayoutsState, LightroomConnection, LightroomSelection, ParameterField, ParameterSection, ParameterValue, PhotoAsset, SelectedPhotoState, SidebarBookInfo, SidebarSheetActions,
  SidebarSheetLabel, SidebarSheetLayouts,
  ServiceResult, SidebarState, SpreadContentItem, TextAsset } from '../../src/service-protocol';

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

type BackendResult = { status: number; headers: Record<string, string>; body: Buffer; path?: string };
/** `byPath`: a photo is answered with the file that holds it (`path`), its bytes left unread (`body` is empty): the
 *  app's hidden pages read it themselves. */
type RenderInit = { method?: string; headers?: Record<string, string>; body?: Buffer; byPath?: boolean };

/** What the service tells the app unasked: a long job's stage progress while it runs, then the finished export's
 *  staged PDF and findings, and a change of the book from outside. */
export type JobEvent =
  | { kind: 'progress'; text: string; done?: number; total?: number; cancel?: boolean }
  | { kind: 'exportDone'; token: string; path?: string; warnings?: Issue[]; errors?: Issue[]; error?: string; cancelled?: boolean }
  /** `redraw`: the sheets the loaded book draws differently, all without it. `fromDisk`: files changed outside the app; without it
   *  only what is drawn of photos did, or the sites the template may reach. */
  | { kind: 'bookChanged'; change: ProjectChange; redraw?: string[]; fromDisk?: true }
  /** How far the previews of photos without a file have come; no `done` and `total` once none is being fetched. */
  | { kind: 'previewProgress'; done?: number; total?: number }
  /** Of a followed book: what was learned of its photos, each as its entry of `assets-meta.json`, which the app writes. */
  | { kind: 'photoFacts'; facts: Record<string, AssetFact> };

/** What a sidebar command, a layout switch or a parameter edit leaves: the sheet now selected and the book as it
 *  stands. The session turns it into the protocol's `BookEdit`. */
export type BookMutation = {
  sheet: number;
  sidebar: SidebarState;
  changed: boolean;
  revision: string;
  affectedSpreadIDs: string[];
  history: BookHistory;
  /** Why the template could not be read for this sidebar state. */
  message?: string;
};

const bookChanged = 'The book changed. Try again using the current book.';

function result(status: number, body: Buffer | string, headers: Record<string, string> = {}): BackendResult {
  const bytes = Buffer.isBuffer(body) ? body : Buffer.from(body, 'utf8');
  return { status, headers: { ...headers }, body: bytes };
}

function notFound(message = 'Not found.') {
  return result(404, message, { 'content-type': 'text/plain; charset=utf-8', 'cache-control': 'no-store' });
}

/** What one book is opened with. */
export type BookOptions = {
  dist?: string;
  /** A book to open a disposable copy of instead of the starter (IMAGEFLOW_BOOK, `mac/run.mjs --book PATH`). */
  book?: string;
  /** A book to open in place, under its writer lock (IMAGEFLOW_EDIT, `mac/run.mjs --edit PATH`). */
  edit?: string;
  /** A book the app itself edits, to open read-only and keep up to date from what the app hands over (follower.ts).
   *  Then the environment names no book. */
  follow?: Follow;
  /** How templates are read. Tests that need none pass one that reads none, and start no Chromium. */
  templates?: TemplateReader;
  /** The app's hidden pages, where it hosts them: templates are read, and the Book check and PDF export render,
   *  there. Without them they run in Playwright's Chromium (pages.ts). */
  app?: PageHost;
  /** Asks the user whether to trust this book's template with the sites it declares; true when they did. Without it
   *  nothing is asked, and a template that is neither built-in nor trusted reaches no site. */
  trust?: (origins: string[]) => Promise<boolean>;
};

export type BackendOptions = BookOptions & Pick<ContextOptions, 'userData' | 'photos'>;

/** The per-process context of the document service (context.ts): `openBook` opens each book it serves. */
export function createServiceContext(options: ContextOptions = {}) {
  return serviceContext(openBook, options);
}

// The context createNodeBackend made, while it is open. A process has one, so a call beside an open book joins it.
let oneBook: ReturnType<typeof createServiceContext> | undefined;

/** One book with a context of its own, closed with the book: what the worker, the checks and most tests use. The book
 *  is the one the environment names, unless the options name one. */
/** Carries the approvals of the links of `from` to its copy `to`, whose manifests are read as the copy has them. */
async function carryApprovals(from: string, to: string) {
  const [{ document: project }, { document: photoIndex }] = await Promise.all([readProjectDocument(to, 'project.json'), readProjectDocument(to, 'photos.json')]);
  await transferSourceAccess(from, to, sourceEntries({ project: withBookFormat(project, photoIndex), photoIndex }), { readOnly: true });
}

export async function createNodeBackend({ userData, photos, book = process.env.IMAGEFLOW_BOOK, edit = editFromEnvironment(), follow, ...options }: BackendOptions = {}) {
  if (!oneBook?.shares(userData)) oneBook = createServiceContext({ userData, photos, pictures: follow?.pictures, closeWhenEmpty: true });
  return await oneBook.openBook({ ...(follow ? { follow } : { book, edit }), ...options });
}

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

async function openBook(host: BookHost, { dist = join(root, 'dist'), book: copied, edit, follow, templates: reader, app, trust }: BookOptions) {
  if (copied && edit) throw new Error('Choose a book to copy (IMAGEFLOW_BOOK) or to edit in place (IMAGEFLOW_EDIT), not both.');
  if (follow && (copied || edit)) throw new Error('A book to follow is opened where it is, and only followed.');
  if (follow && !isAbsolute(follow.folder)) throw new Error('A book to follow is named by its absolute path.');
  const source = copied ? resolve(copied) : undefined;
  if (source && !(await stat(source).catch(() => undefined))?.isDirectory()) throw new Error('IMAGEFLOW_BOOK is not a book folder: ' + source);
  // Where this book's template runs, chosen here for all of it (pages.ts).
  const pages = app ?? await host.playwright();
  // The work folder is this service's own, made here; a book it did not create is never inside it (workspace.ts).
  const work = await mkdtemp(join(tmpdir(), 'imageflow-document-service-'));
  let workspace: ProjectWorkspace | undefined;
  // Held from before the load until close, for a book edited in place only.
  let releaseLock: ProjectLock | undefined;
  let shared: BookShare | undefined;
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
  // The pages this book opens are its own; closing the book closes them. The service's long jobs (print export,
  // authoring check) render on the same host as the template is read on.
  const templateFrames = reader ? undefined : pages.frames();
  const renderer = pages.renderer(() => ({ origin: renderOrigin, secret: renderSecret, cookieName: renderCookie }));
  const templates = reader ?? createTemplateReader({ frames: templateFrames!, dist });
  // Long jobs (a print export) and outside changes of the book report to this one listener; the
  // worker turns each event into a protocol line for the app. The book state of a command rides its reply instead.
  let jobListener: ((event: JobEvent) => void) | undefined;
  // Facts learned before anybody listened, which the listener is told first.
  let unheardFacts: Record<string, AssetFact> = {};
  const handOver = (facts: Record<string, AssetFact>) => {
    if (jobListener) jobListener({ kind: 'photoFacts', facts });
    else Object.assign(unheardFacts, facts);
  };
  let loaded: OpenProject;
  const openWanted: WantedPreview[] = [];
  let bookFolder: string;
  let cache: string;
  // Set once the book has folders of its own (book-folders.ts); called when nothing may write there any more.
  let leaveFolders: (() => void) | undefined;
  try {
    shared = host.join();
    workspace = await createProjectWorkspace({ workRoot: work,
      ...(edit || follow ? { projectFolder: edit || follow!.folder } : source ? { copyFolder: source } : { bookName: 'Along the coast' }) });
    ({ bookFolder, cache } = workspace);
    // A book edited in place shares the writer lock, save journal and history, and the approvals of linked originals,
    // with the desktop app. A disposable copy keeps them in its workspace: under userData they would stay behind,
    // keyed by a folder that is gone. The source cache is each book's own either way.
    // A followed book takes no lock, which is its writer's, and keeps all of that in the workspace, as a copy does.
    const persistent = workspace.mode === 'persistent' && !follow;
    if (persistent) releaseLock = await acquireProjectLock(bookFolder);
    // Only now: an open the lock refused must leave the folders of the book that holds it.
    leaveFolders = await keepBookIn(bookFolder, { sourceCache: workspace.sourceCache,
      ...(persistent ? {} : { persistence: workspace.persistence, sourceAccess: join(workspace.root, 'source-access') }) });
    // What the user approved on this Mac for the book the copy was made of comes along, as Save a Copy carries it in the
    // desktop app: the copy is a new folder, which the approvals are not keyed by. The original's are read where they
    // are stored (the desktop app's folder, or the book's own folders), written nowhere; the copy's go to its own
    // store. The folders chosen with Locate Folder… come too, and trust for network access does not (ADR 0006): the
    // copy asks again. A failure leaves the links to be approved by locating them, and does not fail the open.
    if (source && !persistent) {
      await carryApprovals(source, bookFolder).catch((error) => console.error('ImageFlow document service could not carry the book\'s approvals to its copy:', errorMessage(error)));
    }
    if (follow) {
      await replaceSourceAccess(bookFolder, follow.approvals);
      // What providers report of the photos is the app's to write into the book.
      await AssetFacts.keptBy(await realpath(bookFolder), host.pictures ? () => {} : handOver);
      host.pictures?.recordIn(await AssetFacts.forBook(await realpath(bookFolder)));
    }
    await shared.startBridge();
    // Opening a book waits for no previews: those this load wants are fetched once the book is open (as Electron's main.ts).
    const stopCollecting = backgroundPreviews(await realpath(bookFolder), { wanted: (previews) => openWanted.push(...previews), problem: () => undefined });
    loaded = await loadProject(bookFolder, cache, !!follow, false, follow ? {
      previews: 'background', manifests: 'as-stored', ...(follow.templateBundle ? { template: await readTemplateBundle(follow.templateBundle) } : {}),
    } : {}).finally(stopCollecting);
  } catch (error) {
    // A failed start must leak neither the work folder nor the book's writer lock.
    await templateFrames?.close().catch(() => {});
    await shared?.closing();
    if (leaveFolders) await SourceStore.release(bookFolder!).catch(() => {});
    if (releaseLock || follow) await AssetFacts.release(bookFolder!).catch(() => {});
    await unlock();
    leaveFolders?.();
    await removeWork();
    await shared?.left();
    throw error;
  }
  const session = new ProjectSession(loaded);
  const photoScope = randomUUID();
  // Counts up when failed previews are asked for again, which the pictures' URLs carry.
  let photoEpoch = 0;
  const photoScopes: PhotoScopes = new Map();
  const previewPictures = new PreviewPictureCache().view(randomUUID());
  const renders = new Map<string, RenderSnapshot>();
  // The network origins each template loaded here declares and may reach (ADR 0006), by its hash: decided as
  // Electron's DocumentSession does, from the approvals stored for the book (desktop/source-access.ts, shared with
  // the desktop app) and the built-in and released templates' trust. Set by prepareNetwork before a book is shown;
  // the origins the user has yet to be asked about are added when they agree (askAboutNetwork).
  const network = new Map<string, readonly string[]>();
  let activeId = '';
  let editorOrigin = '';
  let renderOrigin = '';
  // The editor session's secret and cookie name, handed over with the origins: a render in Playwright's Chromium
  // carries the cookie the render origin requires.
  let renderSecret = '';
  let renderCookie = '';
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
    notify: (change) => publishOutsideChange(change, { fromDisk: true }),
  });

  // The revisions published since project.json or photos.json last changed from outside. A command that names sheets
  // by their index and carries an older revision was chosen against sheets that may no longer be there.
  const sinceOutsideChange = new Set<string>();
  function requireCurrentSheets(revision: unknown) {
    if (revision !== undefined && !sinceOutsideChange.has(revision as string)) throw new Error(bookChanged);
  }

  /** The template on show, if the app compiled it: every load takes that one until the app hands over another. */
  const givenTemplate = () => session.book.templateGiven ? session.book : null;

  // Loads under way. Each holds the mutation queue until its template is read, which can take that read's whole limit.
  let loads = 0;
  // The load of a book to show: whatever must be ready before it can be shown belongs here. Safe for a load that
  // is then thrown away.
  // A followed book is loaded with project.json and photos.json as they were last followed, never as the folder has them:
  // the app writes them some time after it handed them over, so a load for a changed picture would show an older book.
  // So is its template as the app compiled it, where it did.
  async function loadBook(folder: string, manifests: Manifests = session.book.manifests, template: CompiledTemplate | null = givenTemplate()) {
    loads++;
    try {
      // The same load options as the initial load: no read-only pinning, no source pinning. The previews it lacks are
      // fetched in the background (`previewSource`).
      const book = await loadProject(folder, cache, !!follow, false, follow ? { previews: 'background', manifests, template } : {});
      await prepareNetwork(book);
      return book;
    } finally {
      loads--;
    }
  }

  // What the app was last told the sheets are drawn from, once the book is open.
  let drawn: DrawnSources | undefined;
  // The manifests changed outside: any sheet may be another one.
  let otherManifests = false;

  /** Publishes a book loaded from disk, which may have been changed outside this service's history. */
  function adoptBook(book: OpenProject) {
    const { manifests } = session.book;
    if (!book.manifests['project.json'].equals(manifests['project.json']) ||
        !book.manifests['photos.json'].equals(manifests['photos.json'])) {
      sinceOutsideChange.clear();
      otherManifests = true;
    }
    session.adoptExternal(book);
    activate(book);
  }

  // The page hears it as Electron's editor does, the app as an unrequested line.
  function publishOutsideChange(change: ProjectChange, { fromDisk }: { fromDisk?: boolean } = {}) {
    let redraw: string[] | undefined;
    if ('value' in change) {
      const changed = drawn?.changed(session.book, originsFor(session.book));
      if (!otherManifests) redraw = changed;
      otherManifests = false;
    }
    statusListener?.('projectChanged', redraw ? { ...change, redraw } : change);
    jobListener?.({ kind: 'bookChanged', change, ...(redraw ? { redraw } : {}), ...(fromDisk ? { fromDisk: true } : {}) });
  }

  // The page of a followed book has a change from the app before this service does (BookEditing.swift), and may open a
  // frame of a sheet that came with it at once. Its document waits for that book, which is on its way, instead of being
  // not there: a frame that did not load is not asked for again.
  const awaited = new Set<() => void>();
  async function handedOver(id: string) {
    if (!follow || renders.has(id)) return;
    await new Promise<void>((resolve) => {
      const end = () => { awaited.delete(look); clearTimeout(timer); resolve(); };
      const look = () => { if (renders.has(id)) end(); };
      const timer = setTimeout(end, 10_000);
      awaited.add(look);
    });
  }

  /** Shows `book` under a revision of its own, or under the one the app gave it (`follow`). */
  function activate(book: OpenProject, id: string = randomUUID()) {
    session.book = book;
    activeId = id;
    sinceOutsideChange.add(id);
    renders.set(id, { id, book, mode: 'edit', pictureSession: makePictureSession(book) });
    for (const look of awaited) look();
    // Keep the active revision and a handful of recent ones (warm frames may still ask for an older id).
    while (renders.size > 24) {
      const oldest = renders.keys().next().value;
      if (oldest === undefined || oldest === id) break;
      renders.delete(oldest);
    }
    watcher.published();
    drawn?.edited(book);
    watchLinkedSources(book);
  }

  // Linked originals outside the book are watched where they are, and photos without a file by their providers, as
  // Electron's DocumentSession.watchLinkedSources does (ADR 0011). A change of a file invalidates the inputs and loads
  // the book again. A change of a photo without a file (Apple Photos, Lightroom Classic) is observed first
  // (`providedChanged`): it loads the book again only when the photo's preview or availability changed. So a Lightroom
  // that connects after the book loaded, or Photos access that is given later, brings the pictures in.
  let linkedWatch: { signature: string; stop: () => void } | undefined;
  let linkedGeneration = 0;
  let linkedTimer: ReturnType<typeof setTimeout> | undefined;
  // What the watch has reported and no reload has read yet.
  const linkedChanges = new Set<string>();

  const factsOf = (book: OpenProject) => book.readOnly && !follow ? AssetFacts.readOnly(book.folder) : AssetFacts.forBook(book.folder);

  function watchLinkedSources(book: OpenProject) {
    const generation = ++linkedGeneration;
    void (async () => {
      const watched = sourceEntries(book).filter((source) => book.sources?.[source.key]?.state !== 'unapproved');
      const photos = watched.filter((source): source is PhotoSourceEntry => source.kind === 'photo');
      // The app watches them, and has the book loaded again.
      const linked = host.pictures ? [] : watched.filter((source): source is FileSourceEntry => source.kind !== 'photo' && source.linked);
      const store = linked.length || photos.some(({ locator }) => locator.provider === 'linked') ? await SourceStore.forBook(book.folder, cache) : undefined;
      const provided = photos.some(({ locator }) => !isFileLocator(locator)) ? await factsOf(book) : undefined;
      // What was last read of each source, so a change between that and the watch starting is seen too.
      const known = (source: SourceEntry): Revisions | undefined => source.kind === 'photo' && !isFileLocator(source.locator) ? provided?.get(source.id)?.revisions
        : book.sources?.[source.key]?.state === 'available' && store?.observed(source.key) ? { revision: store.observed(source.key)! } : undefined;
      const files = linked.map((source) => ({ id: source.key, source, known: known(source)?.revision }));
      const refs = photos.map((source) => ({ id: source.id, locator: source.locator as Locator, known: known(source) }));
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
        ...[...new Set(refs.map(({ locator }) => locator.provider))].map((name) => {
          const own = refs.filter(({ locator }) => locator.provider === name).map(({ id, locator, known: revisions }) => ({ id, locator, ...(revisions ? { known: revisions } : {}) }));
          const provider = providerOf(own[0].locator);
          if (isFileLocator(own[0].locator) || !provided) return provider.watch(book.folder, own, (ids) => changed(ids.map((id) => '@photo/' + id)));
          return provider.watch(book.folder, own, (ids) => void providedChanged(provider, own.filter(({ id }) => ids.includes(id)), provided));
        })];
      linkedWatch = { signature, stop: () => stops.forEach((stop) => stop()) };
    })().catch((error) => publishOutsideChange({ error: errorMessage(error) }));
  }

  // --- Previews of photos without a file ---------------------------------------------------------------------------
  // As Electron's DocumentSession (ADR 0011, §2): a load shows the photos that have no preview yet, or an older one,
  // and leaves the previews to the book's session: they are fetched after it, in the background, and the book loads
  // again as they come. Until a photo's preview is stored it is `pending` (shown as loading), and one that could not be
  // had says why. The desktop modules do the fetching (`providedChanges`); this is the part that is the session's.
  const previewJob = new AbortController();
  const previewRequests = new PreviewRequests();
  let fetchingPreviews = false;
  // Fetching starts once the book is open: what the first load wanted is handed in then.
  let previewsReady = false;
  const previewFetches = new PreviewFetches((progress) => jobListener?.({ kind: 'previewProgress', ...(progress ?? {}) }));
  let stopPreviewSource: (() => void) | undefined;
  /** `folder` is the book's real path, as a load names it. */
  function previewSource(folder: string) {
    stopPreviewSource?.();
    stopPreviewSource = backgroundPreviews(folder, { wanted: (previews) => wantPreviews(previews), problem: (preview) => previewRequests.problem(preview) });
  }
  /** Previews a load of this book wants; those of the load that opened it are handed in once the book is open. */
  function wantPreviews(previews: readonly WantedPreview[]) {
    // The app fetches them.
    if (host.pictures) return;
    // After the load that wanted them, so the book it loads is the one they are fetched for.
    if (previewRequests.want(previews) && previewsReady) setImmediate(() => void fetchPreviews());
  }
  async function fetchPreviews() {
    if (fetchingPreviews || closed) return;
    fetchingPreviews = true;
    try {
      for (;;) {
        // An import saves and loads the book before it becomes the open one.
        while (pendingMutations > 0 && !closed) await new Promise((resolve) => setTimeout(resolve, 100));
        const ids = closed ? [] : previewRequests.take();
        if (!ids.length) return;
        try {
          const facts = await factsOf(session.book);
          for (const [provider, refs] of providedRefs(ids)) await providedChanged(provider, refs, facts, { total: refs.length });
        } catch (error) { previewsFailed(ids, error); }
        // Those no longer in the book (an import undone meanwhile) are asked for again if they come back.
        previewRequests.finish(ids);
      }
    } finally { fetchingPreviews = false; }
  }
  // A fetch that failed as a whole: its photos say so instead of loading for ever.
  function previewsFailed(ids: readonly string[], error: unknown) {
    const problem = 'Preview unavailable: ' + errorMessage(error);
    previewRequests.finish(ids, () => ({ state: 'unreadable', problem }));
    publishOutsideChange({ error: errorMessage(error) });
    if (!closed && ids.some((id) => session.book.sources?.['photo:' + id]?.pending)) reloadProvided();
  }
  // The photos without a file among `ids`, by their provider.
  function providedRefs(ids: readonly string[]): Map<SourceProvider<Locator>, SourceRef<Locator>[]> {
    const wanted = new Set(ids);
    const groups = new Map<SourceProvider<Locator>, SourceRef<Locator>[]>();
    for (const entry of sourceEntries(session.book)) {
      if (entry.kind !== 'photo' || !wanted.has(entry.id) || isFileLocator(entry.locator)) continue;
      const provider = providerOf(entry.locator);
      groups.set(provider, [...groups.get(provider) ?? [], { id: entry.id, locator: entry.locator }]);
    }
    return groups;
  }
  // Reloads as previews come: soon for the first ones, then less often, since each reload renders the book again.
  const previewReloadMs = [1500, 5000, 10_000];
  // A provider reported photos without a file as changed, or a load wants their previews: their facts and previews are
  // brought up to date, and the book loads again only for what it shows differently.
  async function providedChanged(provider: SourceProvider<Locator>, refs: SourceRef<Locator>[], facts: AssetFacts, { total: asked }: { total?: number } = {}) {
    if (closed || !refs.length) return;
    const ids = refs.map(({ id }) => id);
    let reloads = 0, last = Date.now();
    const fetch = previewFetches.start(asked);
    try {
      const status = (id: string) => session.book.sources?.['photo:' + id];
      const changes = await providedChanges(session.book.folder, provider, refs, facts, { staging: join(cache, 'provider-staging'), signal: previewJob.signal,
        available: (id) => status(id)?.state === 'available',
        shown: (id) => ({ available: status(id)?.state === 'available', outOfDate: !!status(id)?.outOfDate, pending: !!status(id)?.pending }),
        progress: (id, changed, done, count) => {
          previewRequests.settled(id, changed.problems?.get(id));
          fetch.progress(done, count);
          if (!changed.reload.length || done === count || closed || editingNow) return;
          if (Date.now() - last < previewReloadMs[Math.min(reloads, previewReloadMs.length - 1)]) return;
          reloads++; last = Date.now();
          showProvided(changed);
        } });
      // Photos the provider answered for without a preview being asked for: offline now, say.
      previewRequests.finish(ids, (id) => changes.problems?.get(id));
      if (closed) return;
      showProvided(changes);
    } catch (error) { previewsFailed(ids, error); }
    finally { fetch.end(); }
  }
  // Photos' previews or availability changed: the book loads again, quietly, as for texts changed outside the app.
  const providedChange = '@photo/*';
  function showProvided(changes: ProvidedChanges) {
    if (changes.revised.length) session.inputs.providedChanged();
    if (changes.reload.length) reloadProvided();
  }
  // The user editing in the page (the app reports it, `editing`): a reload of the page throws away a crop, a move or an
  // open inline editor (App.tsx `beginReload`), as Electron's session spares them (`textEditing || activeEditor`). What
  // the photos changed waits, and the book loads once, when the editing ends.
  let editingNow = false;
  let heldProvided = false;
  function reloadProvided() {
    if (editingNow) { heldProvided = true; return; }
    linkedChanges.add(providedChange);
    scheduleLinkedReload();
  }
  function editingChanged(active: boolean) {
    editingNow = active;
    if (!active && heldProvided && !closed) { heldProvided = false; reloadProvided(); }
  }
  /** Access to the Photos library was given or taken (ADR 0013): the book's photos from Photos are read again, as
   *  Electron's `photosAccessGiven` does for every open book that holds some. */
  function photosAccessChanged() {
    if (closed || host.pictures || !sourceEntries(session.book).some((entry) => entry.kind === 'photo' && entry.locator.provider === 'photos')) return;
    retryPreviews();
    reloadProvided();
  }
  /** Retry asks again for previews that failed before. */
  function retryPreviews() { previewRequests.clear(); photoEpoch++; }

  function scheduleLinkedReload() {
    clearTimeout(linkedTimer);
    linkedTimer = setTimeout(() => void serializedMutation(async () => {
      // Queued before the book closed: nothing is loaded once its sources and lock are being given up.
      if (closed || !linkedChanges.size) return;
      // Changed photos alone leave the editor's controls as they are while it renders them (quiet).
      const quiet = [...linkedChanges].every((path) => path.startsWith('@photo/'));
      linkedChanges.clear();
      publishOutsideChange({ building: true, ...(quiet ? { photos: true, quiet: true } : {}) }, { fromDisk: !quiet });
      try {
        adoptBook(await loadBook(bookFolder));
        publishOutsideChange({ value: summary() }, { fromDisk: !quiet });
      } catch (error) {
        publishOutsideChange({ error: errorMessage(error) });
      }
    }).catch(() => { /* the service is closing */ }), 220);
  }

  previewSource(session.book.folder);
  activate(session.book);
  // Watched from the moment the book was read, so edits made while the app is still starting are not missed. The folder of
  // a followed book is its writer's to watch, which hands over what changed.
  if (!follow) watcher.watch(session.book.folder);

  // --- A followed book (follower.ts) -------------------------------------------------------------------------------
  // The app's own revision of the book on show. A load of this service's own (a linked original or a preview changed)
  // shows the same revision of the book under another render ID, `activeId`.
  let followed: string | undefined;
  const followedBefore = new Set<string>();
  let approvals = follow?.approvals;
  // The file the template on show was read from.
  let templateBundle = follow?.templateBundle;
  // The `order` of the last follow that gave one.
  let followedOrder: number | undefined;

  /** What tells one state of a book's template from another. */
  const templateOf = ({ templateHash }: OpenProject) => (templateHash === undefined ? {} : { templateHash });

  /** The answer of a command with the revision it is of, and the app's own one of a followed book. A state is of the book
   *  on show when it was asked for, which a load may replace meanwhile (`saved`); an edit, of the book it left. */
  async function stamped<T>(request: { op?: unknown } | undefined, command: () => Promise<T>) {
    const onShow = () => ({ revision: activeId, ...templateOf(session.book), ...(followed === undefined ? {} : { followed }) });
    const asked = onShow();
    const value = await command();
    return { value, ...(request?.op === 'state' ? asked : onShow()) };
  }

  /** The book under `revision`, as long as its render URLs answer; without one, the book on show. */
  function bookAt(revision: string | undefined) {
    if (revision === undefined || revision === activeId) return { book: session.book, revision: activeId };
    const snapshot = renders.get(revision);
    if (!snapshot) throw new Error('This revision of the book is no longer kept.');
    return { book: snapshot.book, revision };
  }

  /** Shows the book as the app has it now. One that cannot be shown is refused, and the book on show stays. */
  async function followCommand(request: FollowRequest) {
    if (!follow) throw new Error('This book is not one the app edits itself.');
    const before = session.book;
    const { revision, order, manifests, files } = readFollow(request, before);
    const unchanged = manifests['project.json'].equals(before.manifests['project.json']) && manifests['photos.json'].equals(before.manifests['photos.json']);
    const again = revision === followed;
    if (again ? !unchanged : renders.has(revision) || followedBefore.has(revision)) throw new Error('This revision already names another state of the book.');
    // Each follow is newer than the one before it; only a repeat of the last is as old as itself.
    if (order !== undefined && followedOrder !== undefined && (again ? order < followedOrder : order <= followedOrder)) {
      throw new Error('This follow is older than the book on show: its order is ' + order + ', after ' + followedOrder + '.');
    }
    const allowed = request.approvals !== undefined && request.approvals !== approvals;
    // Undo of a removal is a load too: what had been read of the source went with it.
    const reloaded = !!request.reload || allowed || namesUnreadSource(before, files) || await missingFileCame(before, !!host.pictures);
    if (again && !reloaded) {
      followedOrder = order ?? followedOrder;
      return { revision: activeId, ...templateOf(before), reloaded, sheets: await sheetIds(before) };
    }
    const allowedBefore = allowed ? await replaceSourceAccess(bookFolder, request.approvals) : undefined;
    // Asked for by hand, as Retry is.
    if (request.reload) retryPreviews();
    let next: OpenProject;
    try {
      // A load the app did not ask for keeps the template. One it asks for without a bundle reads the folder's.
      const template = !request.reload || request.templateBundle === templateBundle ? givenTemplate()
        : request.templateBundle === undefined ? null : await readTemplateBundle(request.templateBundle);
      next = reloaded ? await loadBook(bookFolder, manifests, template) : { ...withProjectFiles(before, files), manifests };
    } catch (error) {
      // The state before stays, and what it was allowed with it: the app takes `approvals` as not handed over.
      if (allowedBefore !== undefined) await replaceSourceAccess(bookFolder, allowedBefore);
      throw error;
    }
    if (allowed) approvals = request.approvals;
    if (request.reload) templateBundle = request.templateBundle;
    followedOrder = order ?? followedOrder;
    session.adoptExternal(next);
    // What is drawn differs from the last load of this revision, so it needs an ID of its own.
    activate(next, again ? undefined : revision);
    followed = revision;
    followedBefore.add(revision);
    if (statusListener) emitProjectChanged();
    return { revision: activeId, ...templateOf(next), reloaded, sheets: await sheetIds(next) };
  }

  /** Shows photos as the app has them now. The book is not loaded again: what is read is their previews. */
  async function picturesCommand({ reports }: { reports: Record<string, PictureReport> }) {
    if (!host.pictures) throw new Error('The app does not hand over the photos of this book.');
    const before = session.book, taken = host.pictures.take(reports);
    host.pictures.recordIn(await AssetFacts.forBook(before.folder), taken);
    const ids = new Set(taken.filter((id) => Object.hasOwn(before.photoIndex, id)));
    if (closed || !ids.size) return {};
    const next = await withPhotosReadAgain(before, ids);
    if (![...ids].some((id) => showsOtherwise(before, next, id))) return {};
    session.inputs.providedChanged();
    session.adoptExternal(next);
    activate(next);
    publishOutsideChange({ value: summary() });
    return {};
  }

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

  const nativePhotos = photosLibrary();
  const imageioLoaded = !!nativePhotos && typeof nativePhotos.rendition === 'function' && typeof nativePhotos.decode === 'function';
  console.error('ImageFlow document service photo decoder: ' + (imageioLoaded ? 'ImageIO native photos addon' : 'sharp (serialized decodes)'));

  // The editor's book-status pass normally renders the whole book in a hidden frame. This app reads only the
  // template's declarations and sheet names, in a hidden frame of its own (template-reader.ts: the template is never
  // evaluated here), and reports a minimal ready status: the editor uses the template info, pages, empty findings,
  // flow and titles.
  let statusListener: ((channel: string, payload: unknown) => void) | undefined;

  async function loadTemplateInfo(book: OpenProject) {
    const info = await templates.info(book);
    let pages = 0;
    try {
      pages = pageSequence(book.project.spreads.map((spread) => layoutFootprint(spread, info.spreads)), info.format).count;
    } catch { /* pages is advisory for the status shape */ }
    return { info, pages };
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
      const reading = templates.titles(book).catch((error) => {
        // A template that cannot name its sheets leaves them with their layouts' labels, as a failed render does.
        // A renderer that did not start or went away says nothing about the book: the next sidebar state asks again.
        console.error('ImageFlow document service could not read the sheet titles:', errorMessage(error));
        if (!templateFault(error) && sheetTitleCache.get(book) === reading) sheetTitleCache.delete(book);
        return {};
      });
      titles = reading;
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

  function summary(book = session.book, id = activeId) {
    return {
      ...projectSummary(book, id, { scope: photoScope, epoch: photoEpoch }),
      handle: session.handle,
      history: session.history,
      network: [...originsFor(book)],
      ...(followed !== undefined && followedOrder !== undefined ? { followed: { revision: followed, order: followedOrder } } : {}),
    };
  }

  function emitProjectChanged() {
    statusListener?.('projectChanged', { value: summary() });
  }

  // `saved`: the state asked for is the reply to a save.
  type SidebarRequest = { op?: unknown; sheet?: unknown; target?: unknown; spread?: unknown; format?: unknown; revision?: unknown;
    saved?: unknown };
  function historyMetadata(): BookHistory {
    const history = session.history;
    return {
      canUndo: !!history.undo,
      canRedo: !!history.redo,
      ...(history.undo ? { undo: history.undo } : {}),
      ...(history.redo ? { redo: history.redo } : {}),
      ...(history.reset ? { reset: history.reset } : {}),
    };
  }

  function sidebarResult(sheet: number, sidebar: SidebarState, changed: boolean, affectedSpreadIDs: string[],
    // The book now loaded, set by activate() after every mutation.
    revision = activeId): BookMutation {
    const problem = undescribed.get(sidebar);
    return { sheet, sidebar, changed, revision, affectedSpreadIDs, history: historyMetadata(),
      ...(problem === undefined ? {} : { message: problem }) };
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

  // Whether the cover was listed when the template last said: a book saved without one has it only as the template
  // declares it, and a template that then fails must not take a sheet from the list the app shows.
  let coverListed = false;
  // The book's sheets in sidebar order: the exterior cover when this format has one, then the spreads (Electron's
  // tileIds), so every sheet index — the sidebar's rows, the canvas's sheets, the commands that name one — counts it
  // the same way.
  async function sheetIds(saved: OpenProject): Promise<string[]> {
    const book = await shown(saved);
    let available = coverListed;
    try {
      const { info } = await loadTemplateInfo(book);
      const pages = pageSequence(book.project.spreads.map((spread) => layoutFootprint(spread, info.spreads)), info.format).count;
      available = coverListed = coverAvailable(book.project, info, pages) && !!book.project.cover;
    } catch { /* a book whose template will not load keeps the list it had: a saved cover its format does not offer stays out */ }
    return [...(available ? ['.cover'] : []), ...book.project.spreads.map((spread) => spread.id)];
  }

  // The sidebar's own book facts: title, "32 pages · 17 spreads", and the cover entry's label.
  function sidebarBook(book: OpenProject, info: TemplateInfo, pages: number): SidebarBookInfo {
    const spreads = book.project.spreads.length;
    const layouts = coverLayoutsOf(info);
    const coverLabel = book.project.cover && Object.hasOwn(layouts, book.project.cover.definition)
      ? layouts[book.project.cover.definition].label : null;
    const cover: SidebarBookInfo['cover'] = coverAvailable(book.project, info, pages) && book.project.cover ? 'laid-out' : 'none';
    return { title: book.project.title, pages, spreads, cover, coverLabel };
  }

  // Whether the sheet at spread index `at` is one of the format's single opening or closing pages
  // (spreadCommandState fixedEnd): neither can be duplicated, because the book has one of each.
  function fixedEndAt(info: TemplateInfo, sequence: ReturnType<typeof pageSequence>, at: number) {
    return hasSingleEnds(info.format) && ['left', 'right'].includes(sequence.spreads[at]?.span ?? '');
  }

  // The last state the template described, and what a state without it failed with.
  let described: SidebarState | undefined;
  const undescribed = new WeakMap<SidebarState, string>();
  // The sidebar once the template cannot be read: the sheets keep their names while their layouts are the same, else
  // go by their layouts' IDs, and offer nothing that asks the template.
  async function sidebarAsDescribed(book: OpenProject, last: SidebarState): Promise<SidebarState> {
    const ids = await sheetIds(book);
    const { spreads } = book.project;
    const layouts: SidebarSheetLayouts[] = ids.map((id) => {
      const spread = spreads[spreadIndexById(spreads, id)];
      return { current: (spread?.split ? scopeSpread(spread, 'left')?.definition : spread?.definition) || null, choices: [] };
    });
    const labels: SidebarSheetLabel[] = ids.map((id, index) => {
      const at = last.ids.indexOf(id);
      const name = at >= 0 && last.layouts?.[at]?.current === layouts[index].current ? last.labels?.[at]?.name : undefined;
      // Page numbers are the template's: a sheet keeps them only where it was.
      return { pages: at === index ? last.labels?.[at]?.pages ?? '' : '', name: name ?? layouts[index].current ?? '' };
    });
    const none = ids.map(() => false);
    const history = historyMetadata();
    return { ids, movable: none, swappable: none, labels, layouts,
      actions: ids.map(() => ({ add: false, duplicate: false, delete: false, up: false, down: false, start: false, end: false })),
      ...(last.book ? { book: { ...last.book, title: book.project.title, spreads: spreads.length } } : {}),
      canUndo: history.canUndo, canRedo: history.canRedo };
  }

  // `required`: a template that cannot be read is the answer, as for a book that opens or changed outside. A reply to a
  // save never fails for it.
  async function sidebarMetadata(required = false, saved = session.book): Promise<SidebarState> {
    const book = await shown(saved);
    let info: TemplateInfo;
    try {
      ({ info } = await loadTemplateInfo(book));
    } catch (error) {
      if (required || !described) throw error;
      console.error('ImageFlow document service could not read the template:', errorMessage(error));
      const state = await sidebarAsDescribed(book, described);
      undescribed.set(state, errorMessage(error));
      return state;
    }
    const spreads = book.project.spreads;
    const ids = await sheetIds(book);
    const coverCount = ids[0] === '.cover' ? 1 : 0;
    const sequence = pageSequence(spreads.map((spread) => layoutFootprint(spread, info.spreads)), info.format);
    // The spreads follow the cover in the list, in the book's order (`sheetIds`).
    const moves = spreadMoves(spreads, info);
    const movable = ids.map((_, sheetIndex) => moves[sheetIndex - coverCount]?.movable ?? false);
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
    const actions: SidebarSheetActions[] = ids.map((_, sheetIndex) => {
      if (sheetIndex < coverCount) return { add: false, duplicate: false, delete: false, up: false, down: false, start: false, end: false };
      const at = sheetIndex - coverCount;
      if (!spreads[at]) return { add: false, duplicate: false, delete: false, up: false, down: false, start: false, end: false };
      const anchor = spreads[at];
      const add = editorLayoutsAt(info.spreads, info.format,
        { index: insertionAfter(anchor, spreads, info), count: spreads.length + 1 }).length > 0;
      return {
        add,
        duplicate: !fixedEndAt(info, sequence, at),
        delete: true,
        up: moves[at].up, down: moves[at].down, start: moves[at].start, end: moves[at].end,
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
    return described = { ids, movable, swappable, labels, actions, layouts, book: bookInfo,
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
    // A state need not hold the queue (`saved`), so another book may be on show before it is made: it is of this one.
    const asked = session.book, askedOf = activeId;
    const idsBefore = await sheetIds(asked);
    // A followed book can have no sheets; its state is asked for all the same.
    if (!Number.isInteger(sheet) || (sheet as number) < 0 || (sheet as number) >= (op === 'state' ? Math.max(1, idsBefore.length) : idsBefore.length)) throw new Error('Invalid spread.');
    const sheetIndex = sheet as number;
    if (op === 'state') {
      return sidebarResult(sheetIndex, await sidebarMetadata(!request.saved, asked), false, [], askedOf);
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
  async function changeFormatCommand(format: unknown, sourceId: string, sheetIndex: number, idsBefore: readonly string[]): Promise<BookMutation> {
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
    coverCount: number, idsBefore: readonly string[]): Promise<BookMutation> {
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
  type LayoutsRequest = { op?: unknown; sheet?: unknown; page?: unknown; definition?: unknown; revision?: unknown };
  // The sheet a sidebar index names: the exterior cover at 0 when the book has one, a spread after it. The cover
  // without a saved state is a sheet the picker and the inspector cannot describe yet (they name a spread); a sheet
  // beyond the list answers undefined.
  async function sheetAt(saved: OpenProject, sheetIndex: number) {
    const book = await shown(saved);
    const ids = await sheetIds(book);
    if (!Number.isInteger(sheetIndex) || sheetIndex < 0 || sheetIndex >= ids.length) return undefined;
    const id = ids[sheetIndex];
    // A cover still listed once the template failed has no saved state.
    const spread = id === coverInstance ? coverSheet(book.project.cover) ?? emptyCoverSheet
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
  function layoutChoicesFor(info: TemplateInfo, spread: SpreadState, sheetId: string, page: PageSide | undefined): LayoutChoice[] {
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
    const choices: LayoutChoice[] = previews.map((id) => ({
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
  async function switchLayoutCommand(sheetIndex: number, definition: string, requestedPage?: PageSide): Promise<BookMutation & { layouts: LayoutsState }> {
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
  type InspectorScalar = Exclude<ParameterValue, null>;
  type InspectorWhen = Record<string, ParameterValue[]>;
  /** The box identity the crop editor publishes on the edit bar, plus the marked edits attached to its box node. */
  type PhotoSelectionRequest = { spread?: string; box?: string; attached?: string[] };
  type InspectorRequest = {
    op?: unknown; sheet?: unknown; page?: unknown; key?: unknown; value?: unknown; scope?: unknown;
    path?: unknown; box?: unknown; spread?: unknown; photo?: unknown; attached?: unknown; revision?: unknown;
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

  function inspectorField(scope: ParameterField['scope'], key: string, param: Parameter, label: string | undefined, description: string | undefined,
    value: unknown, when: InspectorWhen | null, path?: string): ParameterField {
    const kind: ParameterField['kind'] = param.type === 'integer' ? 'number'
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
    exclude: readonly string[], loose: string | null, pathPrefix?: string): ParameterSection[] {
    const sections: ParameterSection[] = [];
    const walk = (items: ControlItem[], title: string | null, description: string | null, when: InspectorWhen | null) => {
      let current: ParameterSection | undefined;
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
  // What one box shows, as the editor's `contentState` words it, is folded into `inspectorContents` below.

  // The contents of one sheet: every box the layout declares (a photo set as one entry of its own, with its items)
  // and every element, in the editor's declaration order.
  function inspectorContents(definition: TemplateInfo['spreads'][string] | undefined, state: SpreadState | undefined,
    page: PageSide | null): SpreadContentItem[] {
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
    const items: SpreadContentItem[] = [];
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
    const attachedFields: ParameterField[] = [];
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
      spreadId: found.id, page: page ?? null, box, ...(state?.definition ? { layout: state.definition } : {}), label: declared.label ?? box,
      readOnly: editingRefused(), photo, caption,
      values: scalarValues(boxValues), documentValues: scalarValues(documentValues),
      boxSections, attachedSections,
    };
  }

  // A followed book is read-only here alone: the app edits it.
  const editingRefused = () => session.book.readOnly && !follow;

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
    const familyChoices: FamilyChoiceGroup[] = [];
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
      spreadId, page: page ?? null, ...(state?.definition ? { layout: state.definition } : {}),
      title: isCover ? 'Cover settings' : page ? 'Page settings' : 'Spread settings',
      readOnly: editingRefused(),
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
  async function setParameterCommand(sheetIndex: number, key: string, value: unknown, requestedPage?: PageSide, scope: 'spread' | 'document' = 'spread'): Promise<BookMutation & { layouts: LayoutsState; inspector: InspectorState }> {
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
    selection?: PhotoSelectionRequest): Promise<BookMutation & { layouts: LayoutsState; inspector: InspectorState }> {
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
    selection?: PhotoSelectionRequest): Promise<BookMutation & { layouts: LayoutsState; inspector: InspectorState }> {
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
      pending: status?.pending === true,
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

  async function assetsState(revision?: string): Promise<AssetState> {
    // One consistent snapshot: the book is read from the reference taken here, whatever mutations follow.
    const { book, revision: id } = bookAt(revision);
    const current = summary(book, id);
    const usage = await assetsUsage(book);
    const sheets = await sheetIds(book);
    const importOrder = new Map(Object.keys(current.photoIndex).map((id, index) => [id, index]));
    const photos: PhotoAsset[] = [];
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
      // One thumbnail at a time through the photo queue, so a strip refresh never holds up the editor's decodes. One that
      // is made already needs no turn: it would wait behind every picture the previews are having decoded.
      let thumbnailPath: string | null = null;
      if (photo) {
        try {
          thumbnailPath = await localFilePath(await madeThumbnail(photo) ?? await queuedPhotoFile(photo, 'thumb', undefined, 1, upright));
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
        ...(status.pending ? { sourcePending: true } : {}),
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
    const texts: TextAsset[] = [];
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
    const files: FileAsset[] = [];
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
    return renderData(book, id, mode, originsFor(book), 'imageflow://render', mode === 'edit' ? { scope: photoScope, epoch: photoEpoch } : undefined);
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

  function queuedPhotoFile(...args: Parameters<typeof photoFile>) {
    const [, , , priority = 1] = args;
    // Not for a book closed while it waited: its work folder is gone, and other books wait behind it.
    return inPhotoTurn(priority, async () => {
      if (closed) throw new Error('The book is closed.');
      return photoFile(...args);
    });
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
  type SourceOutcome = { changed: boolean; message?: string; affected?: string[]; created?: string; connection?: LightroomConnection; selection?: LightroomSelection };

  async function sourceCommand(request: SourceCommand): Promise<SourceOutcome> {
    const op = request.op;
    const book = session.book;
    const keys = request.keys === undefined ? request.key !== undefined ? [request.key] : undefined : request.keys;
    if (keys !== undefined && (!Array.isArray(keys) || !keys.length || keys.length > 1000 || !keys.every((key) => typeof key === 'string'))) {
      throw new Error('Invalid asset selection.');
    }
    if (op === 'lightroom-state') {
      const connection = host.lightroom.connection;
      return { changed: false, ...(connection ? { connection: { ...(connection.catalog.name ? { catalog: connection.catalog.name } : {}),
        plugin: connection.plugin.version } } : {}) };
    }
    if (op === 'lightroom-selection') {
      if (!host.lightroom.connection) throw new Error('Lightroom Classic is not running, or its ImageFlow plugin is not connected.');
      const selection = parseResult(selectionResultSchema, await host.lightroom.request('selection', {}, { timeout: 30_000 }), 'selection');
      return { changed: false, selection };
    }
    if (op === 'show-lightroom') {
      const locators = sourceEntries({ project: book.project, photoIndex: book.photoIndex })
        .filter((entry): entry is PhotoSourceEntry => entry.kind === 'photo' && !!keys?.includes(entry.key))
        .flatMap((entry): LightroomLocator[] => entry.locator.provider === 'lightroom' ? [entry.locator as LightroomLocator] : []);
      const message = await showInLightroom(host.lightroom, locators);
      return { changed: false, ...(message ? { message } : {}) };
    }
    if (op === 'launch') {
      // Offered where the photo's provider offers it (`SourceProvider.repairs`); once the plugin connects, the
      // provider's watch reports the photos and the book observes them again (ADR 0011, §4.4).
      await launchLightroom();
      return { changed: false, ...(host.lightroom.connection ? {} : { message: 'Opening Lightroom Classic. Its photos come back once the ImageFlow plugin connects.' }) };
    }
    if (op === 'retry') {
      // Retry reads the book's sources again, as the Electron asset menu's Retry does: the book reloads from
      // disk (its provider photos are observed again — a Lightroom that came back, a drive that returned).
      // Previews that failed are asked for again too (Electron's retryPreviews).
      retryPreviews();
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
    // Reported only once the job is cleared and its private copy deleted: the app may start the next export as soon
    // as it hears of this one, and would be refused with "already running" while this one still tidied up.
    let outcome: Parameters<NonNullable<typeof jobListener>>[0];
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
          // A followed book is printed as it was last followed, saved or not.
          ...(follow ? { manifests: session.book.manifests, template: givenTemplate() } : {}),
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
          exportReport(surface === 'cover' ? 'Rendering cover…' : 'Rendering spreads…');
          let target: ReturnType<typeof printTarget> | undefined;
          const { status, bytes } = await renderer.printPdf(
            renderJob(id, surface === 'cover' ? '?view=cover' : '', 'export', originsFor(book)), job.signal,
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
          outcome = { kind: 'exportDone', token, path: staged, warnings, errors };
        } finally {
          renders.delete(id);
        }
      } finally {
        await rm(privateCache, { recursive: true, force: true }).catch(() => {});
      }
    } catch (error) {
      outcome = job.signal.aborted ? { kind: 'exportDone', token, cancelled: true }
        : { kind: 'exportDone', token, error: errorMessage(error) };
    }
    if (exportJob === job) exportJob = undefined;
    jobListener?.(outcome);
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
  // status bar's book-check badge. When to check, and when a check has become useless, is the app's to say: it aborts
  // `signal`, and the check stops loading, or closes the hidden page it renders in. One at a time: the next one waits
  // until the one before has ended, stopped or not.
  // `types` is what the app found in the types of the template (givenTypes in follower.ts).
  type CheckRequest = { op?: unknown; signal?: AbortSignal; types?: GivenTypes };
  const closingChecks = new AbortController();
  let lastCheck: Promise<unknown> = Promise.resolve();
  const checkRenditions = new CheckRenditionCache();

  async function runCheck(signal: AbortSignal, types?: GivenTypes): Promise<ServiceResult<'checkBook'>> {
    try {
      signal.throwIfAborted();
      const book = session.book;
      // A load of a followed book leaves a cut-off save to the app; the check reads the folder as it is, so it cannot.
      if (follow && await saveIsPending(book.folder)) {
        throw new Error('A save of this book was cut off and is not finished yet, so it cannot be checked. Finish the save, then check again.');
      }
      // The render checkProject asks for: one `?view=check` frame of the book it loaded, reporting the ready
      // status whose errors and warnings are the check's findings (desktop/preview.ts checkBookRender's role).
      const render: Parameters<typeof checkProject>[3] = async (snapshot, _preview, signal, _inspect, _cover) => {
        const id = randomUUID();
        renders.set(id, { id, book: snapshot, mode: 'export', pictureSession: makePictureSession(snapshot) });
        try {
          return { status: readyToPrint(await renderer.renderStatus(renderJob(id, '?view=check', 'check', originsFor(snapshot)), signal)) };
        } finally {
          renders.delete(id);
        }
      };
      // The app says what the photos it hands over hold: their files, which can be gigabytes, are not read to compare them.
      const { pictures } = host, inputs = pictures && { capture: (options: { signal?: AbortSignal } = {}) => captureProjectInputs(book.folder, { ...options, photoToken: (id) => pictures.content(id) }) };
      const { diagnostics, ...report } = await checkProject(book, cache, types ? { typescript: true } : {}, render, signal, inputs, checkRenditions,
        undefined, types && givenTypes(types));
      return { ...report, issues: diagnostics.map((issue) => issue.details?.networkPending ? { ...issue, needsPermission: true } : issue) };
    } catch (error) {
      if (signal.aborted) throw new Error('The Book check was stopped.');
      return { state: 'error', revision: null, issues: [{
        code: 'authoring-check-failed', stage: 'render', severity: 'error', message: errorMessage(error) }] };
    }
  }

  async function checkCommand({ op, signal, types }: CheckRequest): Promise<ServiceResult<'checkBook'>> {
    if (op !== 'run') throw new Error('Unknown check action.');
    const either = signal ? AbortSignal.any([signal, closingChecks.signal]) : closingChecks.signal;
    const check = lastCheck.then(() => runCheck(either, types));
    lastCheck = check.catch(() => {});
    return await check;
  }

  // What the app needs to know about the book as a whole: its title (the export panel's default name), whether
  // it has a cover (the export menu's cover item), and the print size its sheets have in mm (zoom to actual
  // size). A template that will not load leaves the sizes out; the app falls back to fit-only zoom.
  async function bookInfo(revision?: string) {
    const book = await shown(bookAt(revision).book);
    const info: BookInfo = {
      title: book.project.title || basename(book.folder),
      hasCover: !!book.project.cover,
      // Of a followed book the app knows, not this service.
      ...(follow ? {} : { editsInPlace: workspace?.mode === 'persistent' }),
      // As `projectSummary` names the book to the editor page, whose text backups are kept under it.
      draftKey: book.viewKey ?? createHash('sha256').update(book.folder).digest('hex'),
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

  async function photoResponse(pathname: string, byPath?: boolean): Promise<BackendResult | undefined> {
    let path: string | undefined;
    const keyed = await resolveKeyedPhoto(pathname, photoScopes, async (photo, rendition, priority, orientation, width) => {
      const file = await queuedPhotoFile(photo, rendition as 'thumb' | 'preview' | 'export', width, priority, orientation);
      const type = contentTypesByExt[extname(file).toLowerCase()] ?? 'image/jpeg';
      if (byPath) path = file;
      const bytes = byPath ? undefined : new Uint8Array(await readFile(file));
      return new Response(bytes, { status: 200, headers: { 'Content-Type': type } });
    });
    if (!keyed) return undefined;
    const answered = await webResponse(keyed);
    return path ? { ...answered, path } : answered;
  }

  async function frameHtmlResponse(pathname: string, editorOriginValue: string) {
    const match = /^\/render\/([a-f0-9-]{36})\/?$/.exec(pathname);
    if (!match) return undefined;
    await handedOver(match[1]);
    const snapshot = renders.get(match[1]);
    if (!snapshot) return notFound();
    ensurePreviewPictureScope(snapshot.pictureSession);
    const origin = editorOriginValue || editorOrigin || 'http://127.0.0.1';
    const policy = renderPolicy(productionCsp, originsFor(snapshot.book)) + '; frame-ancestors ' + origin + "; base-uri 'self'";
    return { policy, snapshot };
  }

  const renderJob = (id: string, view: string, budget: RenderJob['budget'], network: readonly string[]): RenderJob =>
    ({ path: '/render/' + id + view, budget, network, serve: serveRender(id) });

  // The built scripts that say where the origins are, as a preview's page gets them.
  const previewScripts = new Map<string, Promise<Buffer | undefined>>();
  function previewScript(path: string) {
    let script = previewScripts.get(path);
    if (!script) {
      script = readFile(path, 'utf8').then((source) => {
        const rewritten = rewriteBundle(source, { editorOrigin, renderOrigin: pageOrigin });
        return rewritten === source ? undefined : Buffer.from(rewritten);
      });
      previewScripts.set(path, script);
    }
    return script;
  }

  // What a render's hidden page is answered from (app-frames.ts): the built app and this render's own routes, by the
  // code that answers them for the render server (fetchRender) and rewritten as editor-server.mjs does. No server, no
  // session secret and no other render are behind it. A preview's page also gets the photos under their editor URLs
  // and the book's picture cache, which its render reads and stores like the editor's frames, and the scripts as the
  // render server rewrites them: the render talks to the window around it, which a preview's page is itself.
  function serveRender(id: string, preview = false): Serve {
    const own = new RegExp('^/render/' + id + '(?:/(?:data|template-preview|template/.+|'
      + '(?:turned/\\d+m?/)?(?:photo|proof-photo|thumb)/[\\w-]+(?:/\\d+)?))?$');
    const picture = new RegExp('^/render/' + id + '/(?:picture|place)/[a-f0-9]{64}$');
    return async (url, upload) => {
      if (url.origin !== pageOrigin) return undefined;
      const snapshot = renders.get(id);
      if (!snapshot) return undefined;
      const stored = preview && picture.test(url.pathname);
      if (upload && !stored) return undefined;
      const asset = /^\/assets\/([A-Za-z0-9_-][A-Za-z0-9._-]*)$/.exec(url.pathname);
      if (asset) {
        const path = join(dist, 'assets', asset[1]);
        if (!(await stat(path).catch(() => undefined))?.isFile()) return undefined;
        const headers = { 'x-content-type-options': 'nosniff',
          'content-type': contentTypesByExt[extname(path).toLowerCase()] ?? 'application/octet-stream' };
        const script = preview && path.endsWith('.js') ? await previewScript(path) : undefined;
        return script ? { status: 200, headers, body: script } : { status: 200, path, headers };
      }
      // Template files are named by the template's hash, where it has one (renderData).
      const hash = snapshot.book.templateHash;
      if (!stored && !(preview && url.pathname.startsWith('/render/photos/')) && !own.test(url.pathname)
        && !(hash && url.pathname.startsWith('/render/' + hash + '/template/'))) return undefined;
      const response = await backend.fetchRender('imageflow://render' + url.pathname + url.search, { byPath: true,
        ...(upload ? { method: 'PUT', headers: { 'content-type': upload.type }, body: upload.body } : {}) });
      const headers: Record<string, string> = { ...response.headers, 'x-content-type-options': 'nosniff' };
      if (response.path) return { status: response.status, headers, path: response.path };
      // The render app's document is served as it is, as the render server does.
      return { status: response.status, headers, body: url.pathname === '/render/' + id ? response.body
        : rewriteRenderBody(url.pathname, headers['content-type'] ?? '', response.body, { editorOrigin, renderOrigin: pageOrigin }) };
    };
  }

  // What the app's page for a preview loads, for a render URL handed to it (`/render/<revision>?view=sheet&spread=…`,
  // or `view=layouts`): the render at that revision and no other, with the origins its own template may reach.
  function previewPage(target: string) {
    let url: URL | undefined;
    try { url = new URL(target); } catch { /* refused below */ }
    const match = url && url.origin === renderOrigin ? /^\/render\/([a-f0-9-]{36})$/.exec(url.pathname) : null;
    const view = url?.searchParams.get('view');
    if (!url || !match || (view !== 'sheet' && view !== 'layouts')) throw new Error('There is no preview at this address.');
    const snapshot = renders.get(match[1]);
    if (!snapshot) throw new Error(bookChanged);
    ensurePreviewPictureScope(snapshot.pictureSession);
    return { url: pageOrigin + url.pathname + url.search, network: [...originsFor(snapshot.book)],
      serve: serveRender(match[1], true) };
  }

  const backend = {
    kind: 'node',
    allowsPictureWrites: true,
    bookFolder,
    workDirectory: work,
    get activeId() { return activeId; },
    get renderOrigin() { return renderOrigin; },
    hostWithout,
    /** The app edits the book itself: the page asks the app for its edits. */
    follows: !!follow,
    previewPage,

    setOrigins(origins: { editorOrigin: string; renderOrigin: string; secret?: string; cookieName?: string }) {
      editorOrigin = origins.editorOrigin;
      renderOrigin = origins.renderOrigin;
      if (typeof origins.secret === 'string') renderSecret = origins.secret;
      if (typeof origins.cookieName === 'string') renderCookie = origins.cookieName;
    },

    async subscribe(listener: (channel: string, payload: unknown) => void) {
      statusListener = listener;
      return () => { if (statusListener === listener) statusListener = undefined; };
    },

    /** Long jobs (a print export) report through this one listener: the worker turns each
     *  event into a protocol line for the app. */
    setJobListener(listener: ((event: JobEvent) => void) | undefined) {
      jobListener = listener;
      // Whoever listens can be told the answer's effect: the book is open, and the question can go to the app.
      if (listener) askAboutNetwork(session.book);
      if (listener && Object.keys(unheardFacts).length) { handOver(unheardFacts); unheardFacts = {}; }
    },

    /** The app's access to the Photos library changed (the user answered the system prompt): the photos from it are
     *  read again. */
    photosAccessChanged,
    editingChanged,

    async call(method: string, args: unknown[]) {
      const refusal = follow && followerRefusal(method, args);
      if (refusal) return { error: refusal };
      switch (method) {
        case 'follow': {
          // On the mutation queue, so every state read is of one revision, and in the order the app sent them.
          try {
            return { value: await serializedMutation(() => followCommand(args[0] as FollowRequest)) };
          } catch (error) {
            return { error: errorMessage(error) };
          }
        }
        case 'pictures': {
          // On the mutation queue, as a load is: a photo is not shown in a book that is being replaced.
          try {
            return { value: await serializedMutation(() => picturesCommand(args[0] as { reports: Record<string, PictureReport> })) };
          } catch (error) {
            return { error: errorMessage(error) };
          }
        }
        case 'currentProject':
          // `sheets` is the sidebar's own list of sheet IDs (the cover only where the format has one), which the
          // embedded editor and the document service count a sheet index by.
          return { value: { ...summary(), sheets: await sheetIds(session.book) } };
        case 'renderData': {
          const [id] = args as [string];
          // Of a followed book the page keeps the data of the book it loaded, and changes that itself (src/host-edits.ts).
          if (id !== activeId && !follow) return null;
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
            const answer = () => stamped(request, async () => {
              if (request?.op !== 'state') requireCurrentSheets(request?.revision);
              return await sidebarCommand(request);
            });
            // What follows a save only reads, and the book on show stays until a load ends: it does not wait for one,
            // so that closing does not wait for a template.
            return await (request?.saved && loads ? answer() : serializedMutation(answer));
          } catch (error) {
            return { error: errorMessage(error) };
          }
        }
        case 'layouts': {
          // The layout picker's state query and switch (#535): both on the mutation queue, so a state read never
          // sees a book a queued save is about to replace and a switch never interleaves with one.
          const [request] = args as [LayoutsRequest];
          try {
            return await serializedMutation(() => stamped(request, async () => {
              if (request?.op !== 'state') requireCurrentSheets(request?.revision);
              return await layoutsCommand(request);
            }));
          } catch (error) {
            return { error: errorMessage(error) };
          }
        }
        case 'inspector': {
          // The native Inspector's state query and parameter edit (#536), on the mutation queue like layouts.
          const [request] = args as [InspectorRequest];
          try {
            return await serializedMutation(() => stamped(request, async () => {
              if (request?.op !== 'state') requireCurrentSheets(request?.revision);
              return await inspectorCommand(request);
            }));
          } catch (error) {
            return { error: errorMessage(error) };
          }
        }
        case 'assets': {
          try {
            return { value: await assetsState((args[0] as { revision?: string } | undefined)?.revision) };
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
            // Of a followed book only the latter are answered (follower.ts), and Lightroom Classic can take half a minute:
            // the next follow does not wait for it.
            const value = await (follow ? sourceCommand(request) : serializedMutation(() => sourceCommand(request)));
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
          // The authoring check behind the status bar's book-check badge. Not in the queue: it runs beside the edits
          // and answers with its report.
          const [request] = args as [CheckRequest];
          try {
            return { value: await checkCommand(request) };
          } catch (error) {
            return { error: errorMessage(error) };
          }
        }
        case 'defaultDeclarations': {
          // Not in the queue: the template of the book on show, which the answer names.
          const book = session.book;
          try {
            const { info, defaultFormatId } = await templates.defaults(book);
            return { value: { readFor: 'defaultFormat', defaultFormatId, declarations: JSON.stringify(info), ...templateOf(book) } };
          } catch (error) {
            return { error: errorMessage(error) };
          }
        }
        case 'bookInfo': {
          try {
            return { value: await bookInfo((args[0] as { revision?: string } | undefined)?.revision) };
          } catch (error) {
            return { error: errorMessage(error) };
          }
        }
        default:
          throw new Error('Bridge method is not allowlisted.');
      }
    },

    async frameHtml(url: URL, origins: { editorOrigin: string }) {
      const found = await frameHtmlResponse(url.pathname, origins.editorOrigin);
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
        const photo = await photoResponse(pathname, init.byPath);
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

      const html = await frameHtmlResponse(pathname, editorOrigin);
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
        const headers = { 'content-type': contentTypesByExt[extname(file).toLowerCase()] ?? 'image/jpeg' };
        if (init.byPath) return { status: 200, headers, body: Buffer.alloc(0), path: file };
        return result(200, await readFile(file), headers);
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

    /** Releases what is this book's; the process's parts stay for the other books (context.ts). A second caller waits
     *  for the same close. */
    close() {
      return closing ??= closeBook();
    },
  };

  let closing: Promise<void> | undefined;
  async function closeBook() {
    closed = true;
    watcher.discard();
    clearTimeout(linkedTimer);
    linkedWatch?.stop();
    stopPreviewSource?.();
    previewJob.abort();
    // The Lightroom bridge, stopped with the process's last open book, removes its own file only while the token is still
    // this run's, so a concurrently running Electron app keeps its connection.
    await shared!.closing();
    // Long jobs stop with the book: a running export or check aborts, its pages close, and nobody's
    // staged PDF survives the workspace.
    exportJob?.abort();
    closingChecks.abort();
    // The pages first: a template still loading in a frame (up to its 30 s limit) fails at once when its context
    // goes, so the reader's close does not wait for it while the lock and the work folder are still held.
    await Promise.all([templateFrames?.close(), renderer.close()]).catch(() => {});
    await templates.close().catch(() => {});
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
    if (releaseLock || follow) await AssetFacts.release(bookFolder).catch(() => {});
    // The session's rendition cache waits for any in-flight check job before it closes; bound that wait so
    // a stalled job can never keep the disposable work folder alive (and leak it) past close().
    await settledWithin(Promise.resolve(session.close()), 5000);
    // A write that would not end keeps the lock: this process then exits, and the next open finds its owner dead.
    if (idle) await unlock();
    else console.error('ImageFlow document service closed with a write still running; its writer lock ends with the process.');
    // A late write must not create the removed workspace again; one still running keeps its folders until it ends.
    if (idle) leaveFolders!();
    else void mutationWork.then(leaveFolders);
    await removeWork();
    await shared!.left(idle ? undefined : mutationWork);
  }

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

  /** What a book's template declares, and which of that it may reach now: every declared site for a book the user trusts
   *  (those it newly declares are recorded as approved), otherwise the sites approved for the book and, for a built-in or
   *  released template, all it declares. The rest is `pending`: the user is to be asked (Electron's editorNetwork). */
  async function decideNetwork(book: OpenProject) {
    const hash = book.templateHash;
    let declared: string[] = [];
    try { declared = [...new Set((await loadTemplateInfo(book)).info.network ?? [])]; } catch { /* no template */ }
    const none = { hash, declared, allowed: [] as string[], pending: [] as string[] };
    if (!hash || !declared.length) return none;
    const known = await approvedNetwork(book.folder).catch((error) => {
      console.error('ImageFlow document service could not read the approved sites:', errorMessage(error));
      return [] as string[];
    });
    if (await bookTrusted(book.folder).catch(() => false)) {
      const added = declared.filter((origin) => !known.includes(origin));
      if (added.length) await approveNetwork(book.folder, added, hash).catch((error) =>
        console.error('ImageFlow document service could not record the approved sites:', errorMessage(error)));
      return { ...none, allowed: declared };
    }
    const builtIn = (await releasedHashes()).has(hash) || (await builtInHashes()).has(hash);
    const approved = builtIn ? declared : declared.filter((origin) => known.includes(origin));
    return { ...none, allowed: approved, pending: declared.filter((origin) => !approved.includes(origin)) };
  }

  // Decides the origins a book's template may reach, as Electron's DocumentSession.prepareNetwork does. Runs before the
  // backend is handed to the worker and for every load of the book, also one that is then thrown away: it only says what
  // that template may reach. It never waits for the user: sites still to be asked about are left out until they agree.
  async function prepareNetwork(book: OpenProject) {
    const { hash, allowed, pending } = await decideNetwork(book);
    if (!hash) return;
    const before = network.get(hash);
    network.set(hash, allowed);
    // Warm frames' picture-cache scopes follow the origins the book may reach now.
    if (before?.join(' ') !== allowed.join(' ')) resetPictureScopes();
    if (pending.length) askAboutNetwork(book);
  }

  function resetPictureScopes() {
    for (const snapshot of renders.values()) snapshot.pictureSession.pictureScope = undefined;
  }

  // The one question about the sites a template declares, asked of the app once the book is open (a session listens)
  // and again only for other sites or another template: declining keeps the frames offline until the book opens again.
  // Electron asks again as well when an element editor opens; here the editor page's first render calls the same bridge
  // and would ask right after a decline, so it does not. Questions take turns; each decides afresh what is still pending.
  const asked = new Set<string>();
  let questions: Promise<void> = Promise.resolve();
  function askAboutNetwork(book: OpenProject) {
    if (!trust || !jobListener || closed) return;
    questions = questions.then(async () => {
      if (closed) return;
      const { hash, declared, pending } = await decideNetwork(book);
      const key = hash + '\n' + pending.join(' ');
      if (!hash || !pending.length || asked.has(key)) return;
      asked.add(key);
      // The app is gone, or the service is closing: no answer, and nothing changes.
      if (!await trust(pending).catch(() => false) || closed) return;
      // Electron's "Trust This Book": the book's approvals and its trust mark, shared with the desktop app. If they cannot
      // be written the answer still holds for this run.
      try {
        await approveNetwork(book.folder, declared, hash);
        await trustBook(book.folder);
      } catch (error) { console.error('ImageFlow document service could not record the trust:', errorMessage(error)); }
      // The frames and previews load again under the new origins, as for a change from outside.
      await serializedMutation(async () => {
        network.set(hash, declared);
        resetPictureScopes();
        // The template changed while the sheet was up: the trust is the book's, so the template it has now is decided
        // afresh, and the book shows what that allows.
        if (session.book.templateHash !== hash) await prepareNetwork(session.book);
        activate(session.book);
        publishOutsideChange({ value: summary() });
      }).catch(() => { /* the service is closing */ });
    }).catch((error) => console.error('ImageFlow document service:', errorMessage(error)));
  }

  try { await prepareNetwork(session.book); }
  catch (error) {
    await backend.close();
    throw error;
  }
  drawn = new DrawnSources(session.book, originsFor(session.book));
  // The book is open: the previews its first load wanted are fetched now.
  previewsReady = true;
  wantPreviews(openWanted);
  return backend;
}
