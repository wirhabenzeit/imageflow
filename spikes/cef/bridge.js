// Browser-side adapter served by spikes/cef/server.mjs to the CEF/Chromium editor origin.
//
// Defines the small allowlisted `window.imageflow` API the React editor needs. Three document
// methods (currentProject, renderData, saveProject) cross HTTP to the Node server, which runs
// them through the hidden Electron editor page with page.evaluate. Everything else is either a
// local event subscription, a harmless UI no-op, or a safe "not available" result.
//
// The browser also long-polls the server for commands (`finish`, warm `select`) and events
// (book status / project changes), and mounts the spread selected by `?sheet=N` (zero based) or
// a later select command in the same document with the shared ../native-canvas/live-editor.mjs
// module through a small in-page Playwright-like adapter.
(function () {
  const config = window.__imageflowCef;
  if (!config || typeof config.secret !== 'string' || typeof config.basePath !== 'string') {
    throw new Error('The ImageFlow CEF bridge configuration is missing.');
  }
  const secret = config.secret;
  const basePath = config.basePath;
  const apiBase = basePath + '__imageflow/';
  const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

  async function requestJson(path, { method = 'GET', body } = {}) {
    const headers = { 'x-imageflow-secret': secret };
    if (body !== undefined) headers['content-type'] = 'application/json';
    const response = await fetch(apiBase + path, {
      method,
      headers,
      body: body === undefined ? undefined : JSON.stringify(body),
      cache: 'no-store',
    });
    let payload;
    try {
      payload = await response.json();
    } catch {
      throw new Error('ImageFlow bridge returned an unreadable response (' + response.status + ').');
    }
    if (!response.ok) throw new Error(payload && typeof payload.error === 'string' ? payload.error : 'ImageFlow bridge request failed (' + response.status + ').');
    return payload;
  }

  async function bridgeCall(method, args) {
    const payload = await requestJson('bridge/' + encodeURIComponent(method), { method: 'POST', body: { args } });
    return payload.result;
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

  const unavailable = async () => ({ error: 'Not available in the CEF editor spike.' });
  const noop = () => {};
  const unsubscribe = () => noop;
  const asyncNoop = async () => undefined;

  const api = {
    currentProject: () => bridgeCall('currentProject', []),
    // LiveSheetFrame retains its current iframe until a replacement reports ready
    // when no warm revision data is supplied. In-place updates clear flowed text
    // before awaiting image decoding, which flashes the facing page on crop saves.
    renderData: async () => null,
    saveProject: (id, files, label) => bridgeCall('saveProject', [id, files, typeof label === 'string' ? label : undefined]),
    history: (id, direction) => bridgeCall('history', [id, direction]),
    editorNetwork: (id, origins) => bridgeCall('editorNetwork', [id, Array.isArray(origins) ? origins.filter((origin) => typeof origin === 'string') : []]),
    requestBookStatus: (project) => bridgeCall('requestBookStatus', [typeof project === 'string' ? project : null]),

    // Events and commands (populated by the poll loop below).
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
    showContextMenu: async () => null,
    popupMenu: async () => null,
    pathsForFiles: () => [],
    setMinimumContentSize: asyncNoop,
    setToolbarDragRegions: asyncNoop,
    setBookMenuState: asyncNoop,
    reportRendered: noop,
    cancelExport: asyncNoop,
    cancelCheck: asyncNoop,
    documentProxy: asyncNoop,

    openProject: unavailable,
    showAssets: unavailable,
    showTemplates: asyncNoop,
    templateAction: unavailable,
    templatePreview: unavailable,
    startPresentation: unavailable,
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
  };
  // Keep only the real implementation for editorNetwork (the placeholder key above makes it
  // clear this shim lists its surface explicitly).
  delete api.editorNetworkFallback;
  window.imageflow = api;

  let closed = false;
  let cursor = Number.isInteger(config.cursor) && config.cursor >= 0 ? config.cursor : 0;
  let mountedSheet;
  let mountedSpreadId;
  let mountedGeometry = null;
  let lastFinishRequest = 0;
  let lastSelectRequest = 0;
  let defaultTimeout = 30000;
  let bootDone;
  const POLL_WAIT_MS = 20000;
  let liveEditorPromise;

  function loadLiveEditor() {
    if (!liveEditorPromise) {
      liveEditorPromise = import(new URL(basePath + '__imageflow/live-editor.mjs', location.origin).href)
        .catch((error) => { liveEditorPromise = undefined; throw error; });
    }
    return liveEditorPromise;
  }

  const adapter = {
    isClosed: () => closed,
    setDefaultTimeout: (ms) => { defaultTimeout = ms; },
    evaluate: async (fn, arg) => await fn(arg),
    waitForFunction: async (fn, arg, options = {}) => {
      const timeout = typeof options.timeout === 'number' ? options.timeout : defaultTimeout;
      const deadline = Date.now() + timeout;
      for (;;) {
        const value = await fn(arg);
        if (value) return { dispose: async () => {}, jsonValue: async () => value };
        if (Date.now() >= deadline) throw new Error('Timeout ' + timeout + 'ms exceeded.');
        const polling = options.polling;
        const interval = typeof polling === 'number' ? Math.max(1, polling) : polling === 'raf' ? 16 : 50;
        await sleep(interval);
      }
    },
  };

  async function report(payload) {
    await requestJson('report', { method: 'POST', body: payload });
    window.__ifStage = 'reported ' + payload.kind;
  }

  async function waitForDocument() {
    if (document.readyState !== 'loading') return;
    await new Promise((resolve) => window.addEventListener('DOMContentLoaded', resolve, { once: true }));
  }

  async function resolveSpreadId(sheet) {
    const current = await api.currentProject();
    if (current && typeof current === 'object' && 'error' in current) throw new Error(current.error);
    const summary = current && current.value;
    if (!summary || !summary.project) throw new Error('The editor has no open book.');
    const sheetList = [
      ...(summary.project.cover ? ['.cover'] : []),
      ...(summary.project.spreads || []).map((spread) => spread.id),
    ];
    const spreadId = sheetList[sheet];
    if (!spreadId) throw new Error('Sheet ' + sheet + ' does not exist in the open book.');
    return spreadId;
  }

  async function mountSheet(sheet) {
    window.__ifStage = 'resolve ' + sheet;
    const spreadId = await resolveSpreadId(sheet);
    if (mountedSheet === sheet && mountedSpreadId === spreadId) {
      return { sheet, spreadId, geometry: mountedGeometry };
    }
    window.__ifStage = 'load-editor ' + sheet;
    const liveEditor = await loadLiveEditor();
    window.__ifStage = 'mount ' + sheet;
    const geometry = await liveEditor.mountEditor(adapter, spreadId);
    window.__ifStage = 'mounted ' + sheet;
    mountedSheet = sheet;
    mountedSpreadId = spreadId;
    mountedGeometry = geometry ?? null;
    return { sheet, spreadId, geometry: mountedGeometry };
  }

  async function reportMountError(error, requestId) {
    mountedSheet = undefined;
    mountedSpreadId = undefined;
    mountedGeometry = null;
    const message = error instanceof Error ? error.message : String(error);
    try {
      const payload = { kind: 'ready-error', error: message };
      if (Number.isInteger(requestId)) payload.id = requestId;
      await report(payload);
    } catch (reportError) {
      console.error('ImageFlow could not report the mount error:', reportError);
    }
    console.error('ImageFlow could not mount the selected spread:', error);
  }

  async function mountSelectedSheet() {
    try {
      await waitForDocument();
      const params = new URLSearchParams(location.search);
      const rawSheet = params.get('sheet');
      const sheet = rawSheet === null ? 0 : Number(rawSheet);
      if (!Number.isInteger(sheet) || sheet < 0) throw new Error('The sheet query parameter must be a zero-based integer.');
      const result = await mountSheet(sheet);
      window.__ifStage = 'report ' + sheet;
      await report({ kind: 'ready', sheet: result.sheet, spreadId: result.spreadId, geometry: result.geometry ?? null });
    } catch (error) {
      await reportMountError(error);
    }
  }

  async function selectFromHost(id, sheet) {
    if (!Number.isInteger(id) || id <= lastSelectRequest) return;
    lastSelectRequest = id;
    try {
      await bootDone;
      if (!Number.isInteger(sheet) || sheet < 0) throw new Error('The selected sheet must be a zero-based integer.');
      const result = await mountSheet(sheet);
      window.__ifStage = 'report ' + sheet + ' #' + id;
      await report({ kind: 'ready', id, sheet: result.sheet, spreadId: result.spreadId, geometry: result.geometry ?? null });
    } catch (error) {
      await reportMountError(error, id);
    }
  }

  async function finishFromHost(id) {
    if (id <= lastFinishRequest) return;
    lastFinishRequest = id;
    try {
      await bootDone;
      const liveEditor = await loadLiveEditor();
      await liveEditor.finishEditor(adapter, { keepVisible: true });
      const current = await api.currentProject();
      if (current && typeof current === 'object' && 'error' in current) throw new Error(current.error);
      const summary = current && current.value;
      if (!summary) throw new Error('The editor has no open book.');
      await report({
        kind: 'finish',
        id,
        ok: true,
        sheet: mountedSheet ?? null,
        spreadId: mountedSpreadId ?? null,
        summary,
      });
    } catch (error) {
      try {
        await report({ kind: 'finish', id, ok: false, error: error instanceof Error ? error.message : String(error) });
      } catch (reportError) {
        console.error('ImageFlow could not report the finish error:', reportError);
      }
    }
  }

  let eventQueue = Promise.resolve();
  function handleEvent(event) {
    if (!event || typeof event !== 'object') return;
    if (event.type === 'event') {
      emit(event.channel, event.payload);
    } else if (event.type === 'finish') {
      eventQueue = eventQueue.then(() => finishFromHost(event.id)).catch((error) => console.error('ImageFlow finish command failed:', error));
    } else if (event.type === 'select') {
      eventQueue = eventQueue.then(() => selectFromHost(event.id, event.sheet)).catch((error) => console.error('ImageFlow select command failed:', error));
    } else if (event.type === 'command') {
      emit('command', event.command);
    }
  }

  async function pollOnce() {
    const payload = await requestJson('poll?since=' + encodeURIComponent(String(cursor)) + '&wait=' + POLL_WAIT_MS);
    const previousCursor = cursor;
    if (Array.isArray(payload.events)) {
      for (const event of payload.events) {
        if (!event || typeof event !== 'object') continue;
        if (typeof event.seq === 'number' && event.seq <= previousCursor) continue;
        handleEvent(event);
      }
    }
    if (Number.isInteger(payload.cursor) && payload.cursor > cursor) cursor = payload.cursor;
  }

  async function pollLoop() {
    let failures = 0;
    while (!closed) {
      try {
        await pollOnce();
        failures = 0;
      } catch (error) {
        if (closed) break;
        failures++;
        await sleep(Math.min(1000, 150 * failures));
      }
    }
  }

  window.addEventListener('pagehide', () => { closed = true; });
  window.addEventListener('beforeunload', () => { closed = true; });

  bootDone = mountSelectedSheet();
  void pollLoop();
})();
