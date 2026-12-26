// Runs in the editor page that the app serves itself (mac/Sources/BookPages/EditorPage.swift).
//
// Defines the small allowlisted `window.imageflow` API the React editor needs: the page reads the book from the app at
// addresses of its own, and hears of it, as of what to do, over its message channel (page-host.ts). Everything else is a
// local event subscription, a harmless UI no-op, or a "not available" result.
//
// The lifecycle (openSpread, finishEditing, reload, dispose) is implemented by React in the page and exposed at
// `window.__imageflowEmbedded` (see src/embedded-editor.ts). This bridge only transports the app's commands to that
// explicit typed interface; it never inspects editor state or synthesizes interactions.
(function () {
  const config = window.__imageflowHost;
  if (!config || typeof config.basePath !== 'string') throw new Error('The ImageFlow editor bridge configuration is missing.');
  const basePath = config.basePath;
  // The panel surfaces the app lacks (ADR 0016).
  const without = Array.isArray(config.without) ? [...config.without] : [];
  const apiBase = basePath + '__imageflow/';
  const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

  // What the app answers, at addresses of this page's own.
  async function readApp(path) {
    const response = await fetch(apiBase + path, { cache: 'no-store' });
    const answer = await response.json().catch(() => undefined);
    if (!response.ok || !answer || answer.error) throw new Error(answer?.error ?? 'ImageFlow did not answer (' + response.status + ').');
    return answer;
  }
  // `looks`: of the last whole book that was read, which another one with the same is drawn like.
  let looks;
  async function readBook() {
    const summary = await readApp('project');
    const isSame = summary.looks === looks;
    looks = summary.looks;
    return { summary, isSame };
  }
  async function askApp(method, id, wanted) {
    const said = (error) => ({ error: error instanceof Error ? error.message : String(error) });
    if (method === 'currentProject') return readBook().then(({ summary }) => ({ value: summary }), said);
    // Without it the frame loads the page of the book anew, which waits for it.
    if (method === 'renderData') return readApp('data/' + encodeURIComponent(id)).catch(() => null);
    // The app asks the user, not the page (BookSites.swift).
    if (method === 'editorNetwork') return readApp('project').then(({ network }) => ({ value: { origins: wanted.filter((origin) => network.includes(origin)) } }), said);
    if (method !== 'requestBookStatus') return { error: 'Not available in the native editor yet.' };
    let status;
    try {
      const { info: template, pages } = await readApp('template');
      status = { state: 'ready', template, pages: pages ?? 0, units: [], errors: [], warnings: [], flow: {}, anchors: [] };
      emit('bookStatus', { project: id, type: 'template', template });
    } catch (error) { status = { state: 'error', message: said(error).error }; }
    emit('bookStatus', { project: id, type: 'status', status });
    emit('bookStatus', { project: id, type: 'pictures', pending: 0, errors: [] });
    return null;
  }

  const listeners = new Map();
  function on(channel, listener) {
    if (typeof listener !== 'function') return () => {};
    let set = listeners.get(channel);
    if (!set) {
      set = new Set();
      listeners.set(channel, set);
    }
    set.add(listener);
    return () => { set.delete(listener); };
  }
  function emit(channel, payload) {
    const set = listeners.get(channel);
    if (!set) return;
    for (const listener of [...set]) {
      try { listener(payload); } catch (error) { console.error('ImageFlow bridge listener failed:', error); }
    }
  }

  const unavailable = async () => ({ error: 'Not available in the native editor yet.' });
  const noop = () => {};
  const unsubscribe = () => noop;
  const asyncNoop = async () => undefined;

  const api = {
    currentProject: () => askApp('currentProject'),
    // LiveSheetFrame retains its current iframe until a replacement reports ready
    // when no warm revision data is supplied. In-place updates clear flowed text
    // before awaiting image decoding, which flashes the facing page on crop saves.
    renderData: async () => null,
    // Edits go to the app over the channel (`followHost`).
    saveProject: unavailable,
    history: unavailable,
    editorNetwork: (id, origins) => askApp('editorNetwork', id, Array.isArray(origins) ? origins.filter((origin) => typeof origin === 'string') : []),
    requestBookStatus: (project) => askApp('requestBookStatus', typeof project === 'string' ? project : null),

    // Events and commands (what the app says, and what `askApp` finds out).
    onBookStatus: (listener) => on('bookStatus', listener),
    onProjectChanged: (listener) => on('projectChanged', listener),
    onCommand: (listener) => on('command', listener),
    onProgress: (listener) => on('progress', listener),
    onAppError: (listener) => on('appError', listener),
    onAppNotice: (listener) => on('appNotice', listener),
    onPreviewProgress: (listener) => on('previewProgress', listener),
    onPrepareQuit: (listener) => on('prepareQuit', listener),
    onCancelQuit: (listener) => on('cancelQuit', listener),
    onSourceCommand: (listener) => on('sourceCommand', listener),
    onPresentationClosed: (listener) => on('presentationClosed', listener),
    onAgentLease: (listener) => on('agentLease', listener),
    onAgentRelease: (listener) => on('agentRelease', listener),
    onUpdateChanged: (listener) => on('updateChanged', listener),
    onSettingsChanged: (listener) => on('settingsChanged', listener),
    onSyncChanged: (listener) => on('syncChanged', listener),
    onRecentsChanged: (listener) => on('recentsChanged', listener),
    onLibraryChanged: (listener) => on('libraryChanged', listener),
    onDownloadsChanged: (listener) => on('downloadsChanged', listener),
    onSyncBooksChanged: (listener) => on('syncBooksChanged', listener),
    onMcpChanged: (listener) => on('mcpChanged', listener),
    onLightroomChanged: (listener) => on('lightroomChanged', listener),
    onLightroomOutdated: (listener) => on('lightroomOutdatedChanged', listener),
    onSettingsPane: (listener) => on('settingsPane', listener),

    // Safe UI stubs. Artwork captures return null, which the React hooks already treat as
    // "no captured picture"; the live sheet iframe still renders from renderData.
    updateState: async () => ({ status: 'unavailable' }),
    canvasArtwork: async () => null,
    thumbnailArtwork: async () => null,
    layoutArtwork: async () => null,
    pathsForFiles: () => [],
    setMinimumContentSize: asyncNoop,
    setToolbarDragRegions: asyncNoop,
    setBookMenuState: asyncNoop,
    reportRendered: noop,
    hostWithout: () => without,
    cancelExport: asyncNoop,
    cancelCheck: asyncNoop,
    documentProxy: asyncNoop,

    openProject: unavailable,
    showAssets: unavailable,
    showTemplates: asyncNoop,
    templateAction: unavailable,
    templatePreview: unavailable,
    // ⇧W (App.tsx). The app shows the book in a window of its own (mac/Sources/App/BookPresentation.swift).
    startPresentation: (spread) => window.__imageflowChannel.request('startPresentation', { spread })
      .then(({ ok }) => ok ? { value: undefined } : { error: 'The book cannot be presented now.' }),
    presentationState: unavailable,
    setPresentationSpread: asyncNoop,
    closePresentation: asyncNoop,
    showMarkdown: unavailable,
    markdownAction: unavailable,
    saveCopy: unavailable,
    leftoverFiles: unavailable,
    sourceAction: unavailable,
    sourceIcons: unavailable,
    importFiles: unavailable,
    exportBook: unavailable,
    checkBook: unavailable,
    editorNetworkFallback: undefined,
    syncState: unavailable,
    syncAction: unavailable,
    syncBackendState: unavailable,
    saveSyncBackend: unavailable,
    syncBooks: unavailable,
    syncTemplates: unavailable,
    syncTemplatesHere: unavailable,
    syncBookStatus: unavailable,
    syncBookSize: unavailable,
    syncBookUnused: unavailable,
    manageSyncStorage: unavailable,
    syncCleanUpPlan: unavailable,
    syncCleanUp: unavailable,
    recentDocuments: unavailable,
    recentDocument: unavailable,
    renameRecent: unavailable,
    libraryRemote: unavailable,
    libraryBook: unavailable,
    libraryAction: unavailable,
    downloads: unavailable,
    chooseStarter: unavailable,
    library: unavailable,
    importTemplates: unavailable,
    removeTemplate: unavailable,
    exportTemplate: unavailable,
    trustTemplate: unavailable,
    documentAction: unavailable,
    getSettings: unavailable,
    chooseSyncFolder: unavailable,
    updateSettings: unavailable,
    showSettings: asyncNoop,
    settingsPane: unavailable,
    fitSettings: asyncNoop,
    mcpSettings: unavailable,
    installMcp: unavailable,
    mcpApps: unavailable,
    mcpCommands: unavailable,
    lightroomState: unavailable,
    installLightroomPlugin: unavailable,
    launchLightroom: unavailable,
    lightroomOutdated: async () => false,
    photosAccess: unavailable,
    fileIcons: async () => ({}),
    dragSources: asyncNoop,
    showSync: asyncNoop,
    onSyncConflicts: unsubscribe,
    onMarkdownPrepareClose: unsubscribe,
    onMarkdownChanged: unsubscribe,
    checkUpdates: asyncNoop,
    restartUpdate: asyncNoop,
    dismissUpdate: asyncNoop,
    setAssetsTextEditing: asyncNoop,
    // What the app's window does (page-menus.ts).
    ...window.__imageflowWindow,
  };
  // Keep only the real implementation for editorNetwork (the placeholder key above makes it
  // clear this shim lists its surface explicitly).
  delete api.editorNetworkFallback;
  followHost();
  window.imageflow = api;

  // Edits go to the app, whose changes the page shows at once; a whole book is read only where those do not lead (src/host-edits.ts).
  function followHost() {
    const host = window.__imageflowHostEdits({
      renderData: (id) => askApp('renderData', id),
      requestBookStatus: (id) => askApp('requestBookStatus', id),
      tellStatus: (status) => emit('bookStatus', status),
    });
    api.hostEdits = host.edits;
    api.renderData = host.renderData;
    api.requestBookStatus = host.requestBookStatus;
    on('bookStatus', host.onStatus);
    followApp(host.edits);
    api.onProjectChanged = (listener) => on('projectChanged', (change) => { for (const one of host.changes(change)) listener(one); });
  }
  // The app has a book that the changes it sent do not lead to. One read after the other, each of the newest.
  function followApp(edits) {
    let reading = Promise.resolve();
    window.__imageflowChannel.onEvent('bookChanged', ({ id, order }) => {
      reading = reading.then(async () => {
        if (edits.isBehind({ id, followed: { order } })) return;
        const { summary, isSame } = await readBook();
        emit('projectChanged', { value: summary, ...(isSame ? { redraw: [] } : {}) });
      }).catch((error) => console.error('ImageFlow could not read the changed book:', error));
    });
  }
  // The native asset strip's Place on Current Spread: the same SourceCommand the Electron menu sends, so the editor
  // plans the placement into the live sheet's empty boxes (App.tsx placeSources) and saves it as any edit.
  window.__imageflowSourceCommand = (command) => {
    const listening = listeners.get('sourceCommand')?.size > 0;
    emit('sourceCommand', command);
    return listening;
  };

  // Opens an editor by name (App.tsx, `openEditor`): a document editor listed in the native Book settings, or the
  // editor of an element the sheet does not draw. It waits its turn behind the sheets the app opens.
  window.__imageflowOpenEditor = (request) => new Promise((resolve, reject) => enqueueEvent(() => waitForEmbeddedEditor()
    .then((editor) => editor.openEditor(request)).then((opened) => resolve({ opened }), reject), 'open editor'));

  // The native Inspector's On-this-spread list selects a box, element or inline text (a field target) on the live
  // sheet (mac/Sources/Inspector): the bridge asks the live frame where it is drawn (render.tsx 'locate-owner'), maps
  // the point it names into this page's viewport, and replays a real click there, so the app's own stage handling
  // opens the same editor a click on the page would. Resolves to { opened, kind?, label? } once dispatched.
  let selectRequest = 0;
  window.__imageflowSelect = async (owner) => {
    const frame = document.querySelector('iframe.canvas-live-frame[data-current][data-ready]');
    if (!frame || !frame.contentWindow || !frame.src) return { opened: false, reason: 'no live sheet' };
    let origin;
    try { origin = new URL(frame.src).origin; } catch { return { opened: false, reason: 'no live sheet' }; }
    const request = ++selectRequest;
    const reply = await new Promise((resolve) => {
      const timer = setTimeout(() => { window.removeEventListener('message', listener); resolve(null); }, 3000);
      const listener = (event) => {
        if (event.source !== frame.contentWindow || event.origin !== origin) return;
        const data = event.data;
        if (!data || data.type !== 'owner-rect' || Number(data.request) !== request) return;
        clearTimeout(timer);
        window.removeEventListener('message', listener);
        resolve(data);
      };
      window.addEventListener('message', listener);
      const field = owner && typeof owner === 'object' && owner.type === 'field' &&
        Array.isArray(owner.edits) && owner.edits.length > 0 && owner.edits.every((edit) => typeof edit === 'string' && edit.length > 0);
      frame.contentWindow.postMessage({
        type: 'locate-owner', request,
        ...(field ? {
          edits: owner.edits.join(' '),
          occurrence: Number.isInteger(owner.occurrence) && owner.occurrence >= 0 ? owner.occurrence : 0,
        } : owner && typeof owner === 'object' ? {
          ...(typeof owner.id === 'string' ? (owner.type === 'element' ? { element: owner.id } : { box: owner.id }) : {}),
        } : {}),
        ...(owner && typeof owner === 'object' && (owner.page === 'left' || owner.page === 'right') ? { page: owner.page } : {}),
      }, origin);
    });
    if (!reply || !reply.found) {
      // An element with its own editor needs no drawn box to open it, as from the Electron Inspector's list.
      if (reply && owner?.type === 'element' && (await window.__imageflowOpenEditor({ element: owner.id,
        ...(owner.page === 'left' || owner.page === 'right' ? { page: owner.page } : {}) })).opened) return { opened: true };
      return { opened: false, reason: reply ? 'not drawn' : 'no reply' };
    }
    // The frame's viewport is the live iframe's content box in this page: its point lands at the same offset
    // inside the iframe element, whatever the stage's zoom or scroll is.
    const frameRect = frame.getBoundingClientRect();
    const x = frameRect.left + reply.point[0], y = frameRect.top + reply.point[1];
    const hit = document.elementFromPoint(x, y);
    if (!hit) return { opened: false, reason: 'outside the stage' };
    for (const type of ['mousedown', 'mouseup', 'click']) {
      hit.dispatchEvent(new MouseEvent(type, { bubbles: true, cancelable: true, view: window, clientX: x, clientY: y }));
    }
    const bar = window.__imageflowEditBar;
    const state = bar && typeof bar.getState === 'function' ? bar.getState() : undefined;
    return { opened: true, ...(state && state.kind ? { kind: state.kind, label: state.label } : {}) };
  };

  let liveEditorPromise;

  function loadLiveEditor() {
    if (!liveEditorPromise) {
      liveEditorPromise = import(new URL(basePath + '__imageflow/live-editor.mjs', location.origin).href)
        .catch((error) => { liveEditorPromise = undefined; throw error; });
    }
    return liveEditorPromise;
  }

  function findEmbeddedEditor() {
    const candidate = window.__imageflowEmbedded ?? window.__imageflowEmbeddedEditor;
    return candidate && typeof candidate.openSpread === 'function' && typeof candidate.finishEditing === 'function'
      && typeof candidate.reload === 'function' && typeof candidate.dispose === 'function' ? candidate : undefined;
  }

  async function waitForEmbeddedEditor() {
    const existing = findEmbeddedEditor();
    if (existing) return existing;
    await new Promise((resolve) => {
      if (document.readyState === 'loading') window.addEventListener('DOMContentLoaded', resolve, { once: true });
      else resolve();
    });
    return await new Promise((resolve, reject) => {
      const started = Date.now();
      let timer;
      const cleanup = () => {
        clearInterval(poll);
        window.removeEventListener('imageflow-embedded-ready', onReady);
      };
      const check = () => {
        const runtime = findEmbeddedEditor();
        if (runtime) { cleanup(); resolve(runtime); return true; }
        return false;
      };
      const onReady = () => { check(); };
      const poll = setInterval(() => {
        if (check()) return;
        if (Date.now() - started > 30000) {
          cleanup();
          reject(new Error('The ImageFlow editor did not expose its embedded lifecycle.'));
        }
      }, 25);
      window.addEventListener('imageflow-embedded-ready', onReady);
      check();
    });
  }

  async function liveEditor() {
    return await loadLiveEditor();
  }

  async function afterOpen(spreadId) {
    try {
      const editor = await liveEditor();
      return await editor.afterOpen(spreadId);
    } catch (error) {
      console.error('ImageFlow could not measure the opened spread:', error);
      return null;
    }
  }

  // The app says which sheet to open. The change that brings a new one may still be on its way.
  async function openSheet(spread, page) {
    const editor = await waitForEmbeddedEditor();
    for (const end = Date.now() + 15000; ;) {
      try {
        const opened = await editor.openSpread(spread, page ? { page } : undefined);
        await afterOpen(opened.spreadId ?? spread);
        return { spread: opened.spreadId ?? spread, ...(opened.revision ? { revision: opened.revision } : {}) };
      } catch (error) {
        if (error?.code !== 'invalid' || Date.now() > end) throw error;
        await sleep(100);
      }
    }
  }
  window.__imageflowOpenSheet = (spread, page) => new Promise((resolve, reject) => enqueueEvent(() => openSheet(spread, page).then(resolve, reject), 'open'));

  async function boot() {
    await waitForEmbeddedEditor();
    (await liveEditor()).activate();
  }

  let eventQueue = Promise.resolve();
  function enqueueEvent(task, label) {
    eventQueue = eventQueue.then(task).catch((error) => console.error('ImageFlow ' + label + ' command failed:', error));
  }
  // The app can ask for a sheet while the page is still booting: it waits for that.
  eventQueue = boot().catch((error) => console.error('ImageFlow could not start the editor:', error));
})();
