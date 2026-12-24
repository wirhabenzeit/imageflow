// What the document service does for each operation of the protocol (src/service-protocol.ts): it owns the open book,
// the live editor's sheet and the sheet list, and answers from the backend (backend.ts). worker.mjs connects it to
// stdin and stdout.
//
// Commands that read or set that state take turns, so they are answered in the order they came; a print export runs
// beside them. A book changed from outside (another editor, a sync, an agent) is loaded again and reported unasked, as
// `bookChanged` events: while it loads, then with the book as it now stands or why it does not load (the book shown
// stays). The embedded editor hears the same changes itself and keeps the mounted spread.
import { protocolVersion } from '../../src/service-protocol';
import type { BookHistory, InspectorState, LayoutsState, ServiceResult, SidebarState } from '../../src/service-protocol';
import type { ProjectChange } from '../../src/desktop';
import { canonicalJson } from '../../src/canonical-json';
import { createAppFrames } from './app-frames';
import type { AppFrames } from './app-frames';
import { createChannel } from './channel';
import { appPhotosLibrary } from './photos-remote';
import type { AppPhotosLibrary } from './photos-remote';
import { photosLibrary } from '../../desktop/photos-library';
import type { RequestContext, ServiceHandlers } from './channel';
import { createNodeBackend } from './backend';
import type { BookMutation, JobEvent } from './backend';
import type { Follow } from './follower';
import { appLightroom, HandedPictures } from './handed-pictures';
import { declarationsLoadMs, declarationsTimeout, within } from './pages';

export { createNodeBackend };
export { readLines } from './channel';

type Backend = Awaited<ReturnType<typeof createNodeBackend>>;
/** What the session needs of one book's backend. */
export type SessionBackend = Pick<Backend, 'handle' | 'bookFolder' | 'call' | 'setJobListener' | 'previewPage' | 'close'>
  & Partial<Pick<Backend, 'activeId' | 'photosAccessChanged' | 'editingChanged'>>;
/** What it needs of the embedded editor's server (editor-server.mjs). */
export type SessionEditor = {
  url: string;
  cookieName: string;
  origins: { render: string };
  ready(sheet: number): Promise<unknown>;
  select(sheet: number): Promise<unknown>;
  /** Also mounts the first sheet. The page first shows `revision`, unless it already shows a later one. Answers with what
   *  the page then shows. */
  openSpread(spread: string, revision?: string): Promise<{ sheet?: number | null; revision?: string | null } | undefined>;
  reload(revision?: string): Promise<unknown>;
  finish(): Promise<{ sheet?: number | null; summary?: { id?: string } } | undefined>;
  close(): unknown;
};
export type SessionHost<Book extends SessionBackend> = {
  /** `app`: the app's hidden pages, where it hosts them, for the backend to read templates and render in. `trust`: asks
   *  the app whether the user trusts the book's template with the sites it declares. `photos`: the Photos library the
   *  app reads for the service, where its `hello` said it does (photos-remote.ts). `follow`: the book the app edits
   *  itself, where `openBook` names one (follower.ts). */
  openBackend(app?: AppFrames, trust?: (origins: string[]) => Promise<boolean>, photos?: AppPhotosLibrary, follow?: Follow): Promise<Book>;
  startEditor(backend: Book): Promise<SessionEditor>;
  /** `openBook` failed: the service has nothing left to do once that reply is written. */
  openFailed?(): void;
};

const errorMessage = (error: unknown) => error instanceof Error ? error.message : String(error);

export function createSession<Book extends SessionBackend>(write: (line: string) => void, host: SessionHost<Book>) {
  let backend: Book | undefined;
  let editor: SessionEditor | undefined;
  let mounted = false;
  let active: number | undefined;
  // The cover is the first sheet whenever the format has one, and the editor server numbers the sheets the same way.
  let sheets: string[] = [];
  let refreshPending = false;
  let lastRevision: string | undefined;
  // The app edits this book itself. Its follows are not taken in turn, so an answer may be of an older book than the one
  // on show by the time it is sent; it then says so by its revision, and changes nothing here.
  let following = false, makesAssets = false;
  const outdated = (revision: string | undefined) => following && revision !== undefined && backend?.activeId !== undefined && revision !== backend.activeId;
  // The follows received so far, done or refused: what is asked after them is about the book as they leave it.
  let follows: Promise<unknown> = Promise.resolve();
  let greeted = false;
  // Whose pages run template code (pages.ts): the app's, where its `hello` says it has them. Chosen by the first hello
  // for as long as the service runs; nothing else is answered before it, so no job needs a page before the choice.
  let hostsPages: boolean | undefined;
  const appFrames = createAppFrames((operation, params) => channel.request(operation, params));
  // The Photos library the app reads for the service, from the first `hello` that names its access on (photos-remote.ts).
  let photos: AppPhotosLibrary | undefined;
  // The photos of the libraries, where the app hands them over (`openBook`).
  let pictures: HandedPictures | undefined;
  let appGone = false;
  // A command that waits for the editor's page to show a sheet gives up once the app is gone: the page went with it,
  // and showing a sheet holds nothing to save. Otherwise the book stays locked until the worker stops waiting.
  let loseApp!: () => void;
  const appLost = new Promise<never>((_, reject) => { loseApp = () => reject(new Error('The app closed the channel.')); });
  appLost.catch(() => {});
  const onPage = <T>(shown: Promise<T>) => Promise.race([appLost, shown]);
  let cleaning: Promise<void> | undefined;
  // Settles once `openBook` has either a backend to close or has failed: closing waits for it, so a signal that arrives
  // while the book is being opened cannot leave its writer lock half taken.
  let opening: Promise<unknown> | undefined;
  // The one export the backend runs at a time, waiting for its staged PDF.
  let exporting: { resolve(result: ServiceResult<'exportBook'>): void; reject(error: Error): void } | undefined;

  let turn: Promise<unknown> = Promise.resolve();
  function inTurn<T>(task: () => Promise<T>) {
    const next = turn.then(task);
    // The reply to a request is written a few promise steps after its task ends. The next task waits past those, so
    // what it sends (an event about a change, say) cannot reach the app ahead of the reply it was queued behind.
    turn = next.catch(() => {}).then(() => new Promise<void>((resolve) => setImmediate(resolve)));
    return next;
  }

  /** The answer with the revision it is of, where the backend says so. */
  async function askStamped<T>(method: string, request?: object) {
    const result = await backend!.call(method, request ? [request] : []) as { value?: T; error?: string; revision?: string; followed?: string; templateHash?: string };
    if (result.error) throw new Error(result.error);
    return { ...result, value: result.value as T };
  }
  const ask = async <T>(method: string, request?: object): Promise<T> => (await askStamped<T>(method, request)).value;

  // A reply that changed the book never fails for what only describes it: the app keeps what it had.
  // Those of the book under `revision`, which the rest of the reply is of: another may be on show by now.
  // An app that hands over the pictures makes the list of assets itself.
  async function assetsForReply(revision: string | undefined) {
    if (makesAssets) return undefined;
    try {
      return await ask<NonNullable<ServiceResult<'getAssets'>['assets']>>('assets', { revision });
    } catch (error) {
      console.error('ImageFlow document service could not read the book’s assets:', error);
      return undefined;
    }
  }

  // What the app needs to know about the book as a whole: its title (the export panel's default name), whether
  // it has a cover (the export menu's cover item), and the print size of its sheets in mm (zoom to actual size).
  async function bookInfoForReply(revision?: string) {
    try {
      return await ask<NonNullable<ServiceResult<'getBookInfo'>['info']>>('bookInfo', { revision });
    } catch (error) {
      console.error('ImageFlow document service could not read the book’s print sizes:', error);
      return undefined;
    }
  }

  async function currentRevision() {
    return lastRevision ?? (await ask<{ id?: string }>('currentProject'))?.id;
  }

  // Render URLs the native side snapshots for its sheet previews, at the given revision.
  async function previewURLs(revision: string | undefined, of = sheets) {
    const at = revision ?? (await ask<{ id: string }>('currentProject')).id;
    return of.map((spread) => editor!.origins.render + '/render/' + at + '?view=sheet&spread=' + encodeURIComponent(spread));
  }

  function requireSheet(sheet: number) {
    if (!sheets[sheet]) throw new Error('Invalid spread');
  }

  function requireNoLiveEditor() {
    if (active !== undefined) throw new Error('Finish the active editor before changing the book.');
  }

  function historyOf(history: { undo?: string; redo?: string; reset?: BookHistory['reset'] }): BookHistory {
    const { undo, redo, reset } = history;
    return { canUndo: !!undo, canRedo: !!redo, ...(undo ? { undo } : {}), ...(redo ? { redo } : {}), ...(reset ? { reset } : {}) };
  }

  const withHistory = (sidebar: SidebarState, history: BookHistory | undefined) =>
    history ?? { canUndo: sidebar.canUndo, canRedo: sidebar.canRedo };

  /** The reply to a sidebar command, a layout switch or a parameter edit that the backend committed. */
  async function committed({ sheet, sidebar, changed, revision, affectedSpreadIDs, history, message, layouts, inspector }:
    BookMutation & { layouts?: LayoutsState; inspector?: InspectorState }, { info = false, assets = true } = {}): Promise<ServiceResult<'getSidebar'>> {
    if (!outdated(revision)) {
      sheets = sidebar.ids;
      lastRevision = revision;
    }
    // The mounted live frame still shows the previous revision: the next open reloads it first.
    if (changed) refreshPending = true;
    return {
      sheet, previews: await previewURLs(revision, sidebar.ids), sidebar, revision, affectedSpreadIDs: affectedSpreadIDs ?? [],
      history: withHistory(sidebar, history), ...(assets ? { assets: await assetsForReply(revision) } : {}), ...(message ? { message } : {}),
      ...(layouts ? { layouts } : {}), ...(inspector ? { inspector } : {}),
      ...(info ? { info: await bookInfoForReply(revision) } : {}),
    };
  }

  /** The reply to an import or a source repair: the sidebar as it now stands, under the command's notice. Neither moves
   *  a spread's output; `affected` names the spreads a removal took content from. */
  async function sourcesChanged(sheet: number, { changed, message, affected }: { changed?: boolean; message?: string; affected?: string[] }) {
    const state = await ask<BookMutation>('sidebar', { op: 'state', sheet, saved: true });
    const { sidebar, revision, history } = state;
    sheets = sidebar.ids;
    if (revision) lastRevision = revision;
    if (changed) refreshPending = true;
    return {
      sheet, previews: await previewURLs(revision), sidebar, revision, affectedSpreadIDs: affected ?? [],
      history: withHistory(sidebar, history), assets: await assetsForReply(revision), ...(message ? { message } : {}),
    };
  }

  // Refuses a request about a book that is not the open one, and runs the others in turn.
  function requireBook({ book }: RequestContext) {
    if (!backend || !editor) throw new Error('No book is open.');
    if (book !== backend.handle) throw new Error('The document service does not have this book open.');
  }
  // `now`: also while a follow before it still loads, which can take a template's whole limit.
  const onBook = <P, R>(run: (params: P, context: RequestContext) => Promise<R>, { now = false } = {}) => async (params: P, context: RequestContext) => {
    requireBook(context);
    const before = now ? undefined : follows;
    return await inTurn(async () => {
      await before;
      return await run(params, context);
    });
  };

  type SpreadEdit = { sheet: number; spread: string; revision?: string; target?: number; format?: string };
  const sidebarEdit = (op: string) => onBook(async ({ sheet, spread, revision, target, format }: SpreadEdit) => {
    requireSheet(sheet);
    requireNoLiveEditor();
    const value = await ask<BookMutation>('sidebar', { op, sheet, target, spread, format, revision });
    // The format sets the sheets' print size, which zoom and the export menu read.
    return await committed(value, { info: op === 'format' || op === 'undo' || op === 'redo' });
  });

  // Setting a parameter or replacing a photo changes the book like a layout switch: it must wait for the live
  // editor to finish.
  const inspectorEdit = (op: 'set' | 'replacePhoto') => onBook(async (request: { sheet: number }) => {
    requireSheet(request.sheet);
    requireNoLiveEditor();
    return await committed(await ask<BookMutation & { layouts: LayoutsState; inspector: InspectorState }>('inspector', { ...request, op }));
  });

  const importing = (op: 'files' | 'provided') => onBook(async ({ sheet, ...request }: { sheet: number }) => {
    requireSheet(sheet);
    requireNoLiveEditor();
    return await sourcesChanged(sheet, await ask('import', { ...request, op }));
  });

  const repair = (op: string) => onBook(async ({ sheet, ...request }: { sheet: number }) => {
    requireSheet(sheet);
    requireNoLiveEditor();
    return await sourcesChanged(sheet, await ask('source', { ...request, op }));
  });

  // Asking Lightroom Classic or opening it changes nothing.
  const lightroom = <R>(op: string, reply: (value: { message?: string; connection?: NonNullable<ServiceResult<'getLightroomConnection'>['lightroom']>;
    selection?: ServiceResult<'getLightroomSelection'>['selection'] }) => R) => onBook(async (request: { keys?: string[] }) =>
    reply(await ask('source', { ...request, op })));
  const notice = ({ message }: { message?: string }) => (message ? { message } : {});

  /** The book on show has other sheets now; the live editor keeps its spread, wherever that is. */
  function showSheets(ids: string[]) {
    const spread = active === undefined ? undefined : sheets[active];
    sheets = ids;
    if (spread === undefined) return;
    const moved = sheets.indexOf(spread);
    active = moved < 0 ? undefined : moved;
  }

  /** Has the mounted page show the book on show, if that changed since it last did. */
  async function refreshPage() {
    if (!refreshPending) return;
    refreshPending = false;
    try {
      await onPage(editor!.reload(lastRevision));
    } catch (error) {
      refreshPending = true;
      throw error;
    }
  }

  /** Opens a sheet of a followed book by its spread, whose place an edit can change at any moment. The page follows by
   *  itself, by the app's changes and by the whole books it is told of. */
  async function openFollowed(spread: string | undefined): Promise<ServiceResult<'openSheet'>> {
    if (spread === undefined) throw new Error('A sheet of a book the app edits itself is opened by its spread.');
    let shown: Awaited<ReturnType<SessionEditor['openSpread']>>;
    for (;;) {
      if (!sheets.includes(spread)) throw new Error('This sheet is no longer in the book.');
      // Follows do not wait: one that comes while the page asks for the book makes it refuse this revision.
      const revision = backend!.activeId;
      try {
        shown = await onPage(editor!.openSpread(spread, revision));
        break;
      } catch (error) {
        if (revision === undefined || revision === backend!.activeId) throw error;
      }
    }
    mounted = true;
    const at = sheets.indexOf(spread);
    active = at < 0 ? undefined : at;
    return { sheet: shown?.sheet ?? at, spread, ...(shown?.revision ? { revision: shown.revision } : {}) };
  }

  async function start(follow?: Follow): Promise<ServiceResult<'openBook'>> {
    backend = await host.openBackend(hostsPages ? appFrames : undefined,
      async (origins) => (await channel.request('confirmBookTrust', { origins })).trusted, photos, follow);
    following = !!follow;
    makesAssets = !!follow?.pictures;
    forwardBackendEvents(backend);
    const current = await ask<{ id: string; sheets?: string[]; project: { cover?: unknown; spreads: { id: string }[] } }>('currentProject');
    if (!current) throw new Error('Could not read the opened book.');
    sheets = current.sheets ?? [...(current.project.cover ? ['.cover'] : []), ...current.project.spreads.map((spread) => spread.id)];
    if (!sheets.length && !follow) throw new Error('The starter book has no sheets.');
    editor = await host.startEditor(backend);
    // stderr for diagnostics (stdout is the protocol); tests read the book's path here.
    console.error('ImageFlow document service book: ' + backend.bookFolder);
    const { sidebar, revision = current.id, history } = await ask<BookMutation>('sidebar', { op: 'state', sheet: 0 });
    sheets = sidebar.ids;
    lastRevision = revision;
    return {
      book: backend.handle, url: editor.url, cookieName: editor.cookieName, previews: await previewURLs(revision), sidebar,
      revision, history: withHistory(sidebar, history), assets: await assetsForReply(revision), info: await bookInfoForReply(revision),
    };
  }

  // An outside change of the book, as the app refreshes from it: what a reload and a sidebar command answer.
  async function reportBookChange({ change, redraw, fromDisk }: Extract<JobEvent, { kind: 'bookChanged' }>) {
    const disk = fromDisk ? { fromDisk } : {};
    // Nobody is left to tell once the service is closing.
    if (appGone || cleaning || !backend) return;
    const book = backend.handle;
    if (!('value' in change)) {
      channel.event('bookChanged', book, 'error' in change ? { error: change.error }
        : { building: true, ...disk, ...(change.quiet ? { quiet: true } : {}) });
      return;
    }
    try {
      const { value: { sidebar, revision, history }, followed, templateHash } = await askStamped<BookMutation>('sidebar', { op: 'state', sheet: 0 });
      if (!outdated(revision)) {
        showSheets(sidebar.ids);
        lastRevision = revision;
      }
      channel.event('bookChanged', book, {
        revision, ...disk, ...(redraw ? { redraw } : {}), ...(followed ? { followed } : {}), ...(templateHash ? { templateHash } : {}), previews: await previewURLs(revision, sidebar.ids), sidebar, history,
        assets: await assetsForReply(revision), info: await bookInfoForReply(revision),
      });
    } catch (error) {
      channel.event('bookChanged', book, { error: errorMessage(error) });
    }
  }

  // Long jobs (a print export) and outside changes report beside the requests.
  function forwardBackendEvents(source: Book) {
    source.setJobListener((event: JobEvent) => {
      if (event.kind === 'progress') {
        const { text, done, total, cancel } = event;
        channel.event('exportProgress', source.handle, {
          text, ...(Number.isInteger(done) && Number.isInteger(total) ? { done, total } : {}), ...(cancel ? { cancel: true } : {}),
        });
      } else if (event.kind === 'exportDone') {
        const { kind: _kind, token, error, cancelled, path, warnings, errors } = event;
        const waiter = exporting;
        exporting = undefined;
        // A result nobody waits for: drop its staging.
        if (!waiter) void source.call('export', [{ op: 'discard', token }]);
        else if (error !== undefined) waiter.reject(new Error(error));
        else waiter.resolve(cancelled ? { cancelled: true } : { token, path, warnings, errors });
      } else if (event.kind === 'previewProgress') {
        const { done, total } = event;
        if (!appGone && !cleaning) channel.event('previewProgress', source.handle, { ...(done !== undefined ? { done } : {}), ...(total !== undefined ? { total } : {}) });
      } else if (event.kind === 'photoFacts') {
        // Also while the service closes: the app may still take them.
        if (!appGone) channel.event('photoFacts', source.handle, { facts: Object.fromEntries(Object.entries(event.facts).map(([id, fact]) => [id, canonicalJson(fact)])) });
      } else if (event.kind === 'bookChanged') {
        // At once, not in turn: a command queued after the change must reload the mounted page at this revision.
        if ('value' in event.change) lastRevision = event.change.value.id;
        void inTurn(() => reportBookChange(event))
          .catch((error) => console.error('ImageFlow document service:', error));
      }
    });
  }

  const handlers: ServiceHandlers = {
    async hello({ protocolVersion: theirs, hiddenPages, photos: access }) {
      greeted = theirs === protocolVersion;
      if (greeted) hostsPages ??= hiddenPages === true;
      if (greeted && access !== undefined) {
        photos ??= appPhotosLibrary({ ask: (operation, params, options) => channel.request(operation, params, options), status: access, base: photosLibrary() });
      }
      if (!greeted) {
        throw new Error('ImageFlow and its document service do not match: the app speaks protocol version ' + theirs
          + ' and the service version ' + protocolVersion + '. Install ImageFlow again, or rebuild it.');
      }
      // Where the app prints to, and the only place it does (app-frames.ts).
      return { protocolVersion, ...(hostsPages ? { printFolder: await appFrames.folder() } : {}) };
    },
    async openBook({ follow: asked }) {
      if (opening) throw new Error('The book is already open.');
      if (cleaning) throw new Error('The document service is closing.');
      if (asked?.pictures) {
        const { reports, lightroom } = asked.pictures;
        pictures = new HandedPictures(reports, appLightroom((operation, params, options) => channel.request(operation, params, options), lightroom));
      }
      const follow = asked && { folder: asked.folder, ...(asked.approvals !== undefined ? { approvals: asked.approvals } : {}), ...(pictures ? { pictures } : {}),
        ...(asked.templateBundle !== undefined ? { templateBundle: asked.templateBundle } : {}) };
      const opened = inTurn(() => start(follow));
      // A change of the book seen while it opened is told after this reply, which gives the app the book's handle.
      turn = turn.then(() => new Promise<void>((resolve) => setImmediate(resolve)));
      opening = opened.catch(() => {});
      try {
        return await opened;
      } catch (error) {
        console.error(errorMessage(error));
        host.openFailed?.();
        throw error;
      }
    },
    // Not in turn: a sheet being opened holds the turn until its page has drawn it, and an edit made meanwhile must not
    // wait for that. The backend's own queue keeps it apart from the answers being made (backend.ts, `follow`).
    async followBook(params, context) {
      requireBook(context);
      const handed = ask<{ revision: string; reloaded: boolean; sheets: string[]; templateHash?: string }>('follow', params).then((followed) => {
        if (!outdated(followed.revision)) {
          showSheets(followed.sheets);
          lastRevision = followed.revision;
        }
        return followed;
      });
      follows = handed.catch(() => {});
      const { revision, reloaded, templateHash, sheets: ids } = await handed;
      return { revision, reloaded, ...(templateHash ? { templateHash } : {}), previews: await previewURLs(revision, ids) };
    },
    // Not in turn either: a sheet that is being opened may wait for the very photos.
    async showPictures({ reports }, context) {
      requireBook(context);
      await ask('pictures', { reports });
      return {};
    },
    async lightroomChanged({ lightroom: plugin }) {
      pictures?.lightroom.connected(plugin);
      return {};
    },
    openSheet: onBook(async ({ sheet, spread }: { sheet: number; spread?: string }) => {
      if (following) return await openFollowed(spread);
      requireSheet(sheet);
      if (!mounted) {
        await onPage(editor!.ready(sheet));
        mounted = true;
        refreshPending = false;
      } else {
        // A sidebar mutation or a disk reload has already changed the mounted page's data. Refresh the
        // mounted spread on the next open without replaying the mutation or selecting an unrelated spread.
        await refreshPage();
        await onPage(editor!.select(sheet));
      }
      active = sheet;
      return { sheet };
    }),
    // A rejected finish leaves the editor live, and keeps blocking changes until one succeeds. It cancels a close too,
    // so only a failed save rejects it: the state after a save answers without a template it cannot read.
    finishSheet: onBook(async ({ sheet }: { sheet: number }) => {
      // The sheets of a followed book may move, or go, while one is open.
      if (!following) requireSheet(sheet);
      const spread = following && active !== undefined ? sheets[active] : undefined;
      const saved = await editor!.finish();
      active = undefined;
      let finished = Number.isInteger(saved?.sheet) ? saved!.sheet as number : sheet;
      const { sidebar, revision: stateRevision, history } = await ask<BookMutation>('sidebar', { op: 'state', sheet: following ? 0 : finished, saved: true });
      if (following) {
        const at = spread === undefined ? -1 : sidebar.ids.indexOf(spread);
        finished = at < 0 ? Math.max(0, Math.min(finished, sidebar.ids.length - 1)) : at;
      }
      const revision = stateRevision ?? saved?.summary?.id;
      const affectedSpreadIDs = revision && lastRevision && revision !== lastRevision ? sidebar.ids.slice() : [];
      if (!outdated(revision)) {
        sheets = sidebar.ids;
        if (revision) lastRevision = revision;
      }
      return {
        sheet: finished, preview: (await previewURLs(revision, sidebar.ids))[finished] ?? '', sidebar, revision, affectedSpreadIDs, history,
        assets: await assetsForReply(revision),
      };
    }, { now: true }),
    reloadBook: onBook(async () => {
      const value = await ask<{ id?: string; templateHash?: string; history?: Parameters<typeof historyOf>[0];
        project?: { spreads?: { id?: unknown }[] } } | undefined>('reload') ?? {};
      // The book on disk may hold different sheets after a reload; keep the sheet list current so later
      // commands and preview URLs point at real spreads. The cover stays wherever the sidebar's own state
      // keeps it: a format with an exterior cover lists it even before the book has chosen a layout.
      const ids = value.project && Array.isArray(value.project.spreads)
        ? [...(sheets[0] === '.cover' ? ['.cover'] : []), ...value.project.spreads.map((spread) => spread?.id)]
        : undefined;
      if (ids && ids.length && ids.every((entry): entry is string => typeof entry === 'string')) sheets = ids;
      const revision = typeof value.id === 'string' ? value.id : undefined;
      if (revision) lastRevision = revision;
      if (mounted && active !== undefined) await onPage(editor!.select(active));
      // The mounted live frame still shows the previous revision, but no sheet is active to re-select:
      // the next open must reload it first.
      else if (mounted) refreshPending = true;
      return {
        ...(value.templateHash ? { templateHash: value.templateHash } : {}),
        ...(revision ? { revision } : {}),
        ...(value.history ? { history: historyOf(value.history) } : {}),
        assets: await assetsForReply(revision),
        info: await bookInfoForReply(revision),
      };
    }),
    getSidebar: onBook(async ({ sheet, assets }: { sheet: number; assets?: boolean }) => {
      // A followed book can have no sheets, and still a state.
      if (!following || sheet || sheets.length) requireSheet(sheet);
      return await committed(await ask<BookMutation>('sidebar', { op: 'state', sheet }), { assets });
    }),
    moveSpread: sidebarEdit('move'),
    swapSpreadPages: sidebarEdit('swap'),
    undo: sidebarEdit('undo'),
    redo: sidebarEdit('redo'),
    addSpread: sidebarEdit('add'),
    duplicateSpread: sidebarEdit('duplicate'),
    deleteSpread: sidebarEdit('delete'),
    moveSpreadToStart: sidebarEdit('start'),
    moveSpreadToEnd: sidebarEdit('end'),
    changeFormat: sidebarEdit('format'),
    // The state queries are reads, so the picker and the Inspector can fill in while a sheet is open.
    getLayouts: onBook(async ({ sheet, page }: { sheet: number; page?: string }) => {
      requireSheet(sheet);
      const { value: layouts, revision, followed } = await askStamped<LayoutsState>('layouts', { op: 'state', sheet, page });
      return { sheet, layouts, revision: revision ?? await currentRevision(), ...(followed ? { followed } : {}) };
    }),
    switchLayout: onBook(async (request: { sheet: number }) => {
      requireSheet(request.sheet);
      requireNoLiveEditor();
      return await committed(await ask<BookMutation & { layouts: LayoutsState }>('layouts', { ...request, op: 'switch' }));
    }),
    getInspector: onBook(async (request: { sheet: number }) => {
      requireSheet(request.sheet);
      const { value: inspector, revision, followed } = await askStamped<InspectorState>('inspector', { ...request, op: 'state' });
      return { sheet: request.sheet, inspector, revision: revision ?? await currentRevision(), ...(followed ? { followed } : {}) };
    }),
    setParameter: inspectorEdit('set'),
    setSelectedParameter: inspectorEdit('set'),
    replacePhoto: inspectorEdit('replacePhoto'),
    getAssets: onBook(async () => {
      // Asked in one step, so both are of the same book.
      const revision = backend!.activeId ?? await currentRevision();
      const assets = await assetsForReply(revision);
      return { ...(assets ? { assets } : {}), ...(revision ? { revision } : {}) };
    }),
    // Not in turn, as `followBook`; the page or the follow it waits for may take longer than the app was told to wait.
    async getDefaultDeclarations(_params, context) {
      requireBook(context);
      const before = follows;
      return await within((async () => {
        await before;
        return await ask<ServiceResult<'getDefaultDeclarations'>>('defaultDeclarations');
      })(), declarationsLoadMs, declarationsTimeout());
    },
    getBookInfo: onBook(async () => ({ info: await bookInfoForReply() })),
    importFiles: importing('files'),
    importPhotos: importing('provided'),
    retrySources: repair('retry'),
    locateSource: repair('locate'),
    locateSourcesInFolder: repair('locate-folder'),
    removeSources: repair('remove'),
    renameSource: repair('rename'),
    createText: repair('new-text'),
    getLightroomConnection: lightroom('lightroom-state', ({ connection }) => (connection ? { lightroom: connection } : {})),
    getLightroomSelection: lightroom('lightroom-selection', ({ selection }) => ({ selection: selection! })),
    showInLightroom: lightroom('show-lightroom', notice),
    launchLightroom: lightroom('launch', notice),
    async exportBook({ surface }, context) {
      requireBook(context);
      const { signal } = context;
      // In turn only until the render has started: the job then runs beside the other commands.
      const { finished } = await inTurn(async () => {
        if (signal.aborted) return { finished: Promise.resolve<ServiceResult<'exportBook'>>({ cancelled: true }) };
        if (exporting) throw new Error('An export is already running.');
        const finished = new Promise<ServiceResult<'exportBook'>>((resolve, reject) => { exporting = { resolve, reject }; });
        try {
          await ask('export', { op: 'render', surface });
        } catch (error) {
          exporting = undefined;
          throw error;
        }
        const cancel = () => { void backend?.call('export', [{ op: 'cancel' }]); };
        if (signal.aborted) cancel();
        else signal.addEventListener('abort', cancel, { once: true });
        return { finished };
      });
      return await finished;
    },
    commitExport: onBook(async (request: { token: string; path: string }) =>
      await ask<{ saved: string }>('export', { ...request, op: 'commit' })),
    discardExport: onBook(async (request: { token: string }) =>
      await ask<{ discarded: boolean }>('export', { ...request, op: 'discard' })),
    async checkBook({ types, ...params }, context) {
      // In turn only until the check starts: it then runs beside the other commands, until it has a report or is cancelled.
      await onBook(async () => {})(params, context);
      return await ask<ServiceResult<'checkBook'>>('check', { op: 'run', signal: context.signal, ...(types ? { types } : {}) });
    },
    // Not in turn: the revision a preview shows is in its URL, so a command under way does not hold it up.
    async preparePreview({ page, url }, context) {
      requireBook(context);
      if (!hostsPages) throw new Error('The app hosts no hidden pages.');
      const { serve, ...preview } = backend!.previewPage(url);
      appFrames.preview(page, serve);
      return preview;
    },
    async releasePreview({ page }) {
      await appFrames.release(page);
      return {};
    },
    // The app's reports of the Photos library: about no book, and not in turn, as the book may be waiting for the answers
    // these start (an image request's progress, a changed status that lets it read photos).
    async photosStatus({ status }) {
      if (photos?.statusChanged(status)) backend?.photosAccessChanged?.();
      return {};
    },
    async editing({ active }) {
      backend?.editingChanged?.(active);
      return {};
    },
    async photosChanged({ locals }) {
      photos?.changed(locals);
      return {};
    },
    async photosProgress({ id, fraction }) {
      photos?.progressed(id, fraction);
      return {};
    },
    // Not in turn and about no book: a command in turn, `openBook` among them, may be waiting for this very page.
    pageResource: async ({ page, url, upload, type }) =>
      await appFrames.resource(page, url, upload === undefined ? undefined : { path: upload, type: type ?? '' }),
  };

  // Before the two sides have agreed on a version, the service answers nothing but `hello`.
  const guarded = Object.fromEntries(Object.entries(handlers).map(([operation, handle]) => [operation,
    operation === 'hello' ? handle : async (params: never, context: RequestContext) => {
      if (!greeted) throw new Error('The document service answers nothing before a hello with its protocol version.');
      return await (handle as (params: never, context: RequestContext) => Promise<unknown>)(params, context);
    }])) as ServiceHandlers;

  const channel = createChannel(write, guarded);

  async function closeAll() {
    await opening;
    // The app finishes its editor before it quits. Otherwise ask the page once: it saves if it is still there.
    if (editor && active !== undefined) {
      await Promise.race([
        editor.finish().catch((error) => console.error('ImageFlow document service could not finish the live editor:', errorMessage(error))),
        new Promise<void>((resolve) => { setTimeout(resolve, 3000).unref(); }),
      ]);
    }
    if (editor) await Promise.resolve(editor.close()).catch(console.error);
    else if (backend) await Promise.resolve(backend.close()).catch(console.error);
    editor = undefined;
    backend = undefined;
    await appFrames.dispose();
  }

  return {
    channel,
    receive: (line: string) => channel.receive(line),
    /** stdin has ended: nobody is left to answer or to tell. A running export is cancelled. */
    disconnect() {
      appGone = true;
      loseApp();
      channel.close();
    },
    /** Settles when the commands received so far have been worked through. */
    idle: () => turn.then(() => {}),
    /** Saves a live editor and closes the book; a second caller waits for the same close. */
    close: () => cleaning ??= closeAll(),
  };
}
