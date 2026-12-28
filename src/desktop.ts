import type { ProvidedMetadata } from './asset-facts';
import type { PhotoView, PhotoViewCommand } from './photo-view';
import type { PrintFormat, PrintSide, Span } from './format';
import type { Parameters } from './parameters';
import type { ControlItem } from './controls';
import type { PageSide, ProjectFiles, RenderProject, Values } from './project';
import type { AuthoringCheckRequest, AuthoringCheckResult } from './authoring-check';
import type { ImportMode, SourceStatus } from './source-locations';
import type { AppSettings, ICloudSyncBackend, SettingsPane } from './settings';
import type { LibraryEntry, LibraryImportResult, NewBookChoice } from './library';
import type { CoverFormat, CoverResolution } from './cover';
import type { MergeConflict, MergeSide } from './sync-merge';
import type { HostSurface } from './runtime-exports';

export const desktopScheme = 'imageflow';
// The native app answers its pages at addresses of their own (mac/README.md, "Pages of an open book"). Electron's processes read this file too, and have no location.
const at = (globalThis as { location?: { protocol: string; hostname: string } }).location;
const inApp = at?.protocol === 'https:' && ['editor', 'render'].includes(at.hostname);
export const editorURL = inApp ? 'https://editor/' : desktopScheme + '://editor/';
export const startURL = desktopScheme + '://editor/start';
export const starterURL = desktopScheme + '://editor/new';
export const markdownURL = desktopScheme + '://editor/markdown';
export const presentationURL = desktopScheme + '://editor/presentation';
export const assetsURL = desktopScheme + '://editor/assets';
export const templatesURL = desktopScheme + '://editor/templates';
export const syncURL = desktopScheme + '://editor/sync';
export const settingsURL = desktopScheme + '://editor/settings';
export const renderOrigin = inApp ? 'https://render' : desktopScheme + '://render';
export const isRenderOrigin = (origin: string) => origin === renderOrigin;

// Preview-sized URL for a photo in the editor UI: derived from `summary.photos[id]` so it shares the photo's stable
// rendition-key path across edits (#485).
export function photoPreviewUrl(summary: Pick<ProjectSummary, 'id' | 'photos'>, photoId: string) {
  const thumb = summary.photos[photoId];
  return thumb ? thumb.replace(/\/thumb\/([\w-]+)$/, '/photo/$1') : renderOrigin + '/render/' + summary.id + '/photo/' + photoId;
}

export const channels = {
  updateState: 'app:update-state', updateChanged: 'app:update-changed', checkUpdates: 'app:check-updates', restartUpdate: 'app:restart-update', dismissUpdate: 'app:dismiss-update', downloadUpdate: 'app:download-update',
  prepareQuit: 'app:prepare-quit', prepareQuitAck: 'app:prepare-quit-ack', prepareQuitReply: 'app:prepare-quit-reply', cancelQuit: 'app:cancel-quit',
  contextMenu: 'app:context-menu', popupMenu: 'app:popup-menu', documentProxy: 'document:proxy', toolbarDragRegions: 'document:toolbar-drag-regions', minimumSize: 'document:minimum-size', presentation: 'document:presentation', dragSources: 'document:drag-sources', fileIcons: 'document:file-icons',
  showMarkdown: 'markdown:open', markdownAction: 'markdown:action', markdownChanged: 'markdown:changed', markdownPrepareClose: 'markdown:prepare-close',
  presentationState: 'presentation:state', presentationSpread: 'presentation:spread', presentationClose: 'presentation:close', presentationClosed: 'presentation:closed',
  showAssets: 'document:show-assets', showTemplates: 'library:show', templatePreview: 'library:preview', layoutArtwork: 'document:layout-artwork', thumbnailArtwork: 'document:thumbnail-artwork', canvasArtwork: 'document:canvas-artwork', bookStatus: 'document:book-status', bookStatusEvent: 'document:book-status-event',
  current: 'document:current', appError: 'app:error', appNotice: 'app:notice', previewProgress: 'project:preview-progress', leftoverFiles: 'project:leftover-files',
  recents: 'app:recents', recentsChanged: 'app:recents-changed', recentAction: 'app:recent-action', renameRecent: 'app:rename-recent',
  libraryRemote: 'books:remote', libraryBook: 'books:book', libraryAction: 'books:action', downloads: 'books:downloads', downloadsChanged: 'books:downloads-changed',
  sourceCommand: 'document:source-command', templateAction: 'library:action', sourceAction: 'document:source-action', saveCopy: 'document:save-copy',
  chooseStarter: 'app:choose-starter', documentAction: 'document:action',
  open: 'project:open', save: 'project:save', import: 'project:import', network: 'project:editor-network', renderData: 'project:render-data',
  command: 'project:command', changed: 'project:changed',
  export: 'project:export', progress: 'project:progress', cancel: 'project:cancel',
  check: 'project:check', cancelCheck: 'project:cancel-check',
  bookMenu: 'editor:book-menu', rendered: 'editor:rendered', assetsTextEditing: 'assets:text-editing',
  settings: 'app:settings', updateSettings: 'app:update-settings', settingsChanged: 'app:settings-changed',
  showSettings: 'app:show-settings', settingsPane: 'app:settings-pane', fitSettings: 'app:fit-settings',
  library: 'library:list', libraryChanged: 'library:changed', libraryImport: 'library:import', libraryRemove: 'library:remove',
  libraryExport: 'library:export', libraryTrust: 'library:trust',
  history: 'project:history', mcp: 'mcp:settings', mcpChanged: 'mcp:changed', mcpInstall: 'mcp:install', mcpApps: 'mcp:apps', mcpCommands: 'mcp:commands',
  agentLease: 'project:agent-lease', agentLeaseReply: 'project:agent-lease-reply', agentRelease: 'project:agent-release',
  syncState: 'project:sync-state', syncChanged: 'project:sync-changed', syncAction: 'project:sync-action',
  syncConflicts: 'project:sync-conflicts', syncConflictsReply: 'project:sync-conflicts-reply',
  chooseSyncFolder: 'app:choose-sync-folder',
  lightroom: 'lightroom:state', lightroomChanged: 'lightroom:changed', lightroomInstall: 'lightroom:install', lightroomLaunch: 'lightroom:launch',
  lightroomOutdated: 'lightroom:outdated', lightroomOutdatedChanged: 'lightroom:outdated-changed',
  photosAccess: 'photos:access', sourceIcons: 'sources:icons',
  syncBackend: 'sync:backend', saveSyncBackend: 'sync:save-backend', showSync: 'sync:show', syncBooks: 'sync:books', syncTemplates: 'sync:templates', syncTemplatesHere: 'sync:templates-here', syncBooksChanged: 'sync:books-changed', syncBookStatus: 'sync:book-status', syncBookSize: 'sync:book-size', syncBookUnused: 'sync:book-unused', manageSyncStorage: 'sync:manage-storage', syncCleanUpPlan: 'sync:clean-up-plan', syncCleanUp: 'sync:clean-up',
} as const;

export type OpenAction = 'open' | 'new' | 'reload';
/**
 * A book's sync status (#251): `ahead` has changes to send, `behind` changes to take, `diverged` changes on both sides
 * (or several versions on the remote), `remote-syncing` a remote that has not caught up, `abandoned` a pull that was
 * given up (`detail` says why), `newer` records a newer ImageFlow wrote, `unavailable` a remote that cannot be read,
 * `removed` a book deleted from sync on another Mac (its tombstone), which pushes nothing until it is synced again.
 */
export type SyncStatus = {
  state: 'in-sync' | 'ahead' | 'behind' | 'diverged' | 'remote-syncing' | 'abandoned' | 'newer' | 'unavailable' | 'removed';
  detail?: string; tips?: number;
  /** The remote's tip commit ID when it has one tip: auto-sync does not retry the same conflict, and a failure shown is dropped once the remote moves. */
  tipId?: string;
  /**
   * What the remote held when it was last read, against this Mac's last sync: its tip is that commit (`same`), a later
   * one (`moved`), or several (`forked`). With it, an edit updates the status from the local revision alone.
   */
  remote?: 'same' | 'moved' | 'forked';
  /** Owned originals that are only proxies on this Mac. */
  pendingOriginals: number;
  /** Of those, the ones another Mac has not uploaded yet: they are still uploading there, which is no sync error. */
  notUploaded?: number;
  /**
   * Originals a commit named a week or more ago that never arrived, in words: which Mac never uploaded them (#283).
   */
  neverUploaded?: string;
  /** With `unavailable`: the remote requires sign-in (such as signing in to iCloud), which Settings → Sync explains. */
  signIn?: true;
  /** With `unavailable`: the configured sync settings cannot be used as-is; Settings → Sync fixes it. */
  checkSettings?: true;
};
/**
 * What the editor shows for sync: nothing for a book that does not sync, otherwise the name of the backend this Mac
 * syncs through (`folder`, ADR 0012) and the book's status. `downloading` counts the originals a download in the
 * background has fetched; Cancel stops it (`cancel-download`).
 */
export type SyncView = { folder: string; status?: SyncStatus; syncing?: boolean; message?: string; downloading?: { done: number; total: number };
  /** With `syncing`: how many of the files and previews this sync sends are on the remote. The book stays usable meanwhile. */
  sending?: { done: number; total: number };
  /**
   * Owned originals of this book still uploading from this Mac, in the background after the commit that named them:
   * how many went up of those pending. The book itself has synced.
   */
  uploading?: { done: number; total: number };
  /**
   * The remote is full (iCloud storage full), in the store's words: `notUploaded` owned originals wait for room while
   * the book itself synced (the background upload is paused until the next sync finds room), or none when the sync
   * itself failed because its commit or a preview did not fit. `manage` when the remote is iCloud, whose storage
   * System Settings manages (`manage-storage`).
   */
  storageFull?: { message: string; notUploaded?: number; manage?: true };
  /**
   * The last background upload of this book's originals failed (offline, a refused request): how many of this Mac's
   * originals are not uploaded (`left`; unknown when it failed before it could read the remote), and why. Shown until an
   * upload ends without; the next sync tries again.
   */
  uploadFailed?: { message: string; left?: number } };
/** `start` makes the book sync on this Mac (asking first when it last synced somewhere else), `stop` stops that. */
export type SyncAction = 'sync' | 'download' | 'cancel-download' | 'start' | 'stop' | 'manage-storage';
/** Sent to the editor window when Sync Now finds real field/file collisions for the user to resolve. */
export type SyncConflictPrompt = {
  bookTitle: string;
  remoteDate: string;
  conflicts: MergeConflict[];
  /** True when at least one conflict is a file-level edit (template/text/file), defaulting backup copy to checked. */
  suggestBackup: boolean;
  /** Optional labels for the two competing versions (defaults to "This Mac" and "Other Mac"). */
  localLabel?: string;
  remoteLabel?: string;
};
/** The user's resolution from the conflict dialog: per-conflict side choices and whether to also keep a backup copy. */
export type SyncConflictResolution = {
  byId: Record<string, MergeSide>;
  /** Fallback side for any conflict not listed in `byId` (such as one exposed during re-merge). */
  defaultSide?: MergeSide;
  keepBackup: boolean;
};
// The main canvas shows spreads in one vertical column, or a row-by-row grid with this many columns.
export type CanvasLayout = { mode: 'vertical' | 'grid'; columns: number };
export const gridColumns = [1, 2, 3, 4] as const;
// The panels at the window's edges, the Sidebar, Inspector and Assets, and how each shows (src/panels.tsx).
export const panelEdges = ['left', 'right', 'bottom'] as const;
export type PanelEdge = typeof panelEdges[number];
export const panelModes = ['expanded', 'compact', 'hidden'] as const;
export type PanelMode = typeof panelModes[number];
export type PanelCommand = `panel-${PanelEdge}-${PanelMode}`;
export type LayoutCommand = 'layout-vertical' | 'layout-grid' | `grid-columns-${typeof gridColumns[number]}`;
export const spreadCommands = ['add-spread', 'duplicate-spread', 'move-spread-up', 'move-spread-down', 'delete-spread', 'move-spread-start', 'move-spread-end', 'swap-pages'] as const;
export type SpreadCommand = typeof spreadCommands[number];
export type ActiveBookEditor = { label: string; spread?: string; page?: PageSide; field?: string };
// What the editor answers an agent's request to save: yes, the editor the user has open, or what the app is busy with
// (an import, a reload after files changed, a drag), which ends by itself.
export type AgentLeaseReply = boolean | ActiveBookEditor | { busy: string };
export type LayoutBoxIds = Record<string, { boxes: Record<string, { type: 'photo' | 'markdown' } | { type: 'photoSet'; max?: number }> }>;
export type BookMenuState = { document: boolean; enabled: Record<SpreadCommand, boolean>; editing: boolean; textEditing: boolean;
  writable: boolean; busy: boolean; history?: HistoryState; canExport: boolean;
  // The design proof leaves the cover out: it needs only a rendered book with spreads, in either view.
  canProof?: boolean; activeEditor?: ActiveBookEditor;
  focusMode?: boolean; panelModes?: Record<PanelEdge, PanelMode>; sidebar?: boolean; inspector?: boolean; sources?: boolean; guides?: boolean; layout?: CanvasLayout; zoom?: number; photoView?: PhotoView;
  selectionCount?: number; selectedSpread?: string; saving?: boolean; importMode?: ImportMode; pageLabels?: Record<string, string>;
  view?: 'content' | 'cover'; coverBoxIds?: string[]; layoutBoxes?: LayoutBoxIds;
  // Whether the canvas shows the cover (View > Show Cover); undefined when the book's format has none.
  coverShown?: boolean;
  // The providers of the book's photos (src/source-properties.ts, bookPhotoProviders): View shows a submenu of marks
  // for each of them that declares any (ADR 0014).
  photoProviders?: string[];
  // False while an inline editor, the crop, an element editor or Quick Look is open, which a presentation would cover.
  canPresent?: boolean;
  // Set by the app, not the editor: the book's window the menu bar serves when it is not the book window itself: its
  // Assets window, or another (a Markdown editor, a presentation).
  window?: 'assets' | 'other' };
export type Command = PhotoViewCommand | SpreadCommand | 'book-check' | OpenAction | 'toggle-project' | 'toggle-inspector' | 'toggle-sources' | 'toggle-focus-mode' | PanelCommand | 'toggle-guides' | 'toggle-cover' | LayoutCommand | 'export' | 'export-proof' | 'import' | 'copy-assets' | 'presentation' | 'presentation-start' | 'manage-sources' | 'save-copy' | 'undo' | 'redo' | 'zoom-in' | 'zoom-out' | 'zoom-actual' | 'zoom-fit' | 'revert-opened';
export type ProjectSummary = ProjectFiles & {
  id: string; folder: string;
  handle?: string; history?: HistoryState; viewKey?: string;
  /** Of a book the native app edits itself: which state of it this is a drawing of (src/host-edits.ts). */
  followed?: { revision: string; order: number };
  pageLabels?: Record<string, string>;
  coverBoxIds?: string[];
  // The boxes of each layout, from the editor's last render: what is stored for another box is set aside, not placed.
  layoutBoxes?: LayoutBoxIds;
  photoDates?: Record<string, { captured: string; capturedEstimated?: boolean }>;
  // The template's hash as loaded; network approvals hold for one hash (ADR 0006).
  templateHash?: string;
  // The network origins this book's frames may reach now (ADR 0006).
  network?: string[];
  // Thumbnail URL and pixel size per readable photo; Markdown source per readable text.
  photos: Record<string, string>;
  photoRevisions?: Record<string, string>;
  photoSizes: Record<string, { width: number; height: number }>;
  // The title, caption, credit and alt text a photo's provider reports (ADR 0011), which photos.json overrides field
  // by field: the Inspector shows them as placeholders and offers to revert an override.
  photoProvided?: Record<string, ProvidedMetadata>;
  // The curation marks a photo's provider declares (ADR 0014, src/source-properties.ts), as the keys of its `extra` that
  // hold them; photos without any are left out. Read through the provider's specs only, and never by a template.
  photoExtra?: Record<string, Record<string, unknown>>;
  texts: Record<string, string>;
  sources?: Record<string, SourceStatus>;
};
// `existing`: files the book already holds, linked or copied, found by path or by content; they are not added again.
// `heic`: how many of the skipped files are HEIC photos, which the notice names (where this Mac cannot decode them).
export type ImportCounts = { photos: number; texts: number; files: number; skipped: number; failed: number; existing?: number; heic?: number };
export type Result<T> = { value: T } | { error: string; code?: 'BOOK_BUSY' };
/**
 * Settings → Sync (#292, #306): `icloud` is present only in a build entitled to iCloud, saying whether this Mac can use
 * it now and why not (signed out, iCloud off for ImageFlow, restricted) when it cannot.
 */
export type SyncBackendState = { available: boolean; icloud?: { available: boolean; message?: string };
  /** Why the configured backend is not used by this build (iCloud in a build without its entitlements), which leaves sync off. */
  unusable?: string;
  /** Whether the folder backend is offered (development and tests, `IMAGEFLOW_SYNC_FOLDER=1`). */
  folder?: true };
export type SyncBackendRequest = { backend: ICloudSyncBackend };
/** What Clean Up would free (#285): unused originals, previews and covers past the grace period, and what is left of deleted books. */
/** What a book takes up on the remote, in all and by kind; the rest is its versions. */
export type BookStorage = { bytes: number; originals: number; previews: number; covers: number };
/** Bytes Clean Up can free `now` and `later`, the latter between two times (ms). */
export type UnusedStorage = { now: number; later: number; from?: number; until?: number };
export type SyncCleanUpPlan = { bytes: number; objects: number; books: number; deletedBooks: number; skipped: number };
/**
 * The shared Undo history. `reset` says why it is empty although the book had steps (LOG-089): a sync pull from another
 * Mac (`sync-pull`) or a change made outside ImageFlow (`outside-change`) replaced the book, and the earlier steps,
 * whole snapshots of the book, would have reverted that change too. Shown until the next step.
 */
export type HistoryState = { undo?: string; redo?: string; reset?: 'sync-pull' | 'outside-change' };
// How an MCP client starts ImageFlow's stdio bridge. It does not change when the connection is enabled again.
export type McpLaunch = { command: string; args: string[]; env: Record<string, string> };
export type McpSettings = { enabled: boolean; clients: { name: string }[]; launch: McpLaunch };
// `claude` opens Claude Desktop's extension installer; `codex` registers the bridge for the ChatGPT desktop app and
// Codex, which share ~/.codex/config.toml; `claude-code`, `opencode`, `pi` and `antigravity` register it for the user in those.
// `config` copies the configuration for other MCP clients.
export type McpClientTarget = 'claude' | 'codex' | 'claude-code' | 'opencode' | 'pi' | 'antigravity' | 'config';
// What each agent app already has. `outdated` starts another copy of ImageFlow, `off` is disabled in the app, and
// `plugin` is Claude Code's ImageFlow plugin, which brings the connection itself.
export type McpInstalled = Partial<Record<Exclude<McpClientTarget, 'config'>, 'added' | 'outdated' | 'off' | 'plugin'>>;
// The rows of Settings → Agents: what each app has, and the installed apps' own icons as data URLs.
export type McpApps = { installed: McpInstalled; icons: Partial<Record<'claude' | 'codex', string>> };
// The command-line agents whose rows show only when they are on this Mac. Finding them starts a shell and each of them,
// so they are asked for apart from the rows' state.
export type McpCommandAgent = Extract<McpClientTarget, 'opencode' | 'pi' | 'antigravity'>;
/**
 * What a long task of a window reports: what it is doing, how far it is when it counts something (`done` of `total`),
 * and whether the window's Cancel stops it. The status shows a bar for a count and Cancel beside it.
 */
export type TaskProgress = { text: string; done?: number; total?: number; cancel?: boolean };
// `stage` says what a reload the app started is doing, such as rendering previews of imported photos, with its count.
export type ProjectChange = Result<ProjectSummary> & {
  /** The spreads that are drawn differently, where the native app knows them; all without it. */
  redraw?: string[] } | { building: true; stage?: string; done?: number; total?: number;
  /** Photos changed in their source or their previews came: no file of the book changed. */
  photos?: true;
  /** Only texts, photos or files of the book changed, not its project, photo index or template: the editor's controls
   * stay as they are while it reloads, and what the user does meanwhile waits for the reload. */
  quiet?: true };
/** How many of the previews a book asked its sources for have come, over all that are being fetched now. */
export type PreviewProgress = { done: number; total: number };
/**
 * The ImageFlow plugin in Lightroom's Modules folder against the one this app bundles (ADR 0011): not there, the same,
 * older, newer, a link to a development copy, or a version that cannot be read.
 */
export type LightroomPluginStatus = { state: 'missing' | 'current' | 'outdated' | 'newer' | 'linked' | 'unknown'; installed?: string; available?: string };
/**
 * What Settings shows for Lightroom Classic: the plugin, whether the app is on this Mac and running (with its icon as a
 * data URL), and the catalog and plugin version of a connected Lightroom.
 */
/** Whether ImageFlow may read the Photos library (ADR 0013), as desktop/photos-library.ts reports it. */
export type PhotosAccessState = 'authorized' | 'notDetermined' | 'denied' | 'restricted' | 'limited' | 'unsupported-system' | 'unsupported-build';
export type LightroomState = { plugin: LightroomPluginStatus; app: { installed: boolean; running: boolean; icon?: string };
  connection?: { catalog?: string; plugin: string } };
// `file` imports into the files/ registry for file parameters, offering the parameter's `accept` extensions. Without a
// kind, `accept` lists the extensions of the template's file parameters: files of those types import as files.
export type ImportRequest = {
  kind?: 'photo' | 'markdown' | 'file'; mode?: ImportMode; paths?: string[]; folder?: boolean; accept?: string[]; target?: { spread: string; box: string; page?: PageSide };
};

/**
 * A book on this Mac as the Start window lists it (#283): `bookId` is its lineage, which books on the remote are matched
 * by; `syncs` says that it syncs on this Mac, so it stays listed beyond the 20 most recent.
 */
export type RecentDocument = { id: string; path: string; title: string; openedAt: string; available: boolean; cover?: string; bookId?: string; syncs?: true;
  /**
   * This Mac's sync record of the book, read without the remote: which remote it syncs with, whether it was stopped here,
   * and whether it starts by itself at its next open (a book made under this set-up of sync).
   */
  sync?: { remoteId?: string; enabled?: boolean; starts?: true };
  /** Never syncs: the sample book and template previews, which the Sync window leaves out. */
  syncExcluded?: true };
/**
 * The books on the configured remote (#283), from one listing: each by its lineage, deleted from sync (`deleted`, its
 * tombstone) or marked by a newer ImageFlow (`newer`). `name` is what the app calls the backend ("iCloud", or the folder name).
 */
export type LibraryRemote = { remoteId: string; name: string; books: { bookId: string; deleted?: true; newer?: true }[] };
/**
 * What the library shows of a book on the remote, loaded when its row comes into view and kept for the session: the
 * title and time of its latest version, how many versions (tips) it has, and its cover as a JPEG data URL the main
 * process made. `newer` for a book a newer ImageFlow synced.
 */
export type LibraryBook = { bookId: string; title: string; updatedAt?: string; versions: number; cover?: string; newer?: true };
/**
 * A book that is being downloaded (#305): how many of its files and previews are here, of how many. Without a `total`
 * it is still reading what there is to download; `waiting` for another book's download to end.
 */
export type BookDownload = { bookId: string; done?: number; total?: number; waiting?: true };
/**
 * What sync does with a book on this Mac now, for the Sync window (#307), by its recent entry (`id`): `view` is the open
 * book's status as its status bar shows it, or the same of a closed book whose originals upload or whose first sync runs;
 * `open` whether the book is open.
 */
/**
 * `paused`: automatic template sync waits, for Sync Templates Here (`remote`: this Mac's library last synced with another
 * account or folder) or for an ImageFlow that reads the remote's format (`format`).
 */
export type TemplateSyncStatus = { problem?: string; paused?: 'remote' | 'format'; templates: { id: string; message: string }[] };
export type SyncBook = { id: string; open?: true; view: SyncView | null };
/**
 * What the Start window and the Sync window ask of a book (#283): Download a book only on the remote (and cancel that), Delete from Sync (asked in the main
 * process first), Update for one a newer ImageFlow synced, and for a book on this Mac (`id`, its recent entry) Start
 * Syncing, Stop Syncing on This Mac, and for one deleted from sync elsewhere Keep Here Only or Sync Again.
 */
export type LibraryAction = { action: 'download' | 'cancel-download' | 'delete' | 'update'; bookId: string } | { action: 'start' | 'stop' | 'keep-here' | 'sync-again' | 'delete'; id: string };

export type SourceAction = { action: 'retry' | 'refresh' | 'show-lightroom' | 'show-photos' | 'launch' | 'allow' | 'locate' | 'replace' | 'reveal' | 'copy' | 'collect' | 'locate-folder' | 'remove' | 'preview' | 'open' | 'open-app' | 'place' | 'jump' | 'import' | 'rename' | 'reveal-leftovers' | 'trash-leftovers'; spread?: string; key?: string; keys?: string[]; accept?: string[]; paths?: string[]; name?: string; mode?: ImportMode };

/** A file in the package that the book no longer uses: its path in the package. */
export type LeftoverFile = { path: string; size: number; modified: number };
export type ContextMenuItem = import('./commands').RegisteredCommand | { command: import('./commands').RegisteredCommand; value?: string; label?: string; enabled?: boolean; checked?: boolean; items?: ContextMenuItem[] } | { type: 'separator' };
export type ContextMenuResult = { command: import('./commands').RegisteredCommand; value?: string };
export type SourceCommand = { action: 'place'; keys: string[] } | { action: 'jump'; spread: string };
// `shortcut`: a key shown beside the item, such as `Backspace` or `[`, which the page handles itself (see `popupShortcuts`).
export type PopupItem = { id?: string; label?: string; type?: 'separator'; enabled?: boolean; checked?: boolean; toolTip?: string; shortcut?: string; submenu?: PopupItem[] };
/** The keys a popup menu item may show; the menu only shows them and registers none. */
export const popupShortcuts = new Set(['Backspace', 'Delete', '[', ']']);
export type MarkdownState = {
  id: string; name: string; path: string; external: boolean; text: string; version: number; basis: number;
  /** The dialect the text was written in when its editor opened (src/text-dialect.ts), for the preview. */
  dialect?: string;
  dirty: boolean; saving: boolean; closing?: boolean; error?: string; conflict?: string;
};
export type MarkdownAction = { action: 'state' | 'save' } | { action: 'change' | 'closing'; text: string; version: number; basis: number }
  | { action: 'reload' | 'keep'; conflict: string };
export type LayoutArtworkItem = { id: string; bytes: Uint8Array; mimeType: string };
export type LayoutArtwork = LayoutArtworkItem[];
export type LayoutBatch = { artwork: LayoutArtwork; targets: BookGeometry['targets'] };
export type LayoutArtworkResult = LayoutBatch | { stale: true } | null;
export type ThumbnailArtworkResult = LayoutArtwork | { stale: true } | null;
/** Sheet-relative normalized (0..1) interactive geometry for one spread or cover. */
export type SheetMetadata = {
  spread: string;
  widthMm: number;
  heightMm: number;
  boxes: BookGeometry['boxes'];
  targets: BookGeometry['targets'];
  setTargets?: BookGeometry['setTargets'];
};
export type CanvasBatch = { artwork: LayoutArtwork; sheets: SheetMetadata[] };
export type CanvasArtworkResult = CanvasBatch | { stale: true } | null;
export type BookStatusEvent =
  | { project: string; type: 'template'; template: TemplateInfo }
  | { project: string; type: 'status'; status: RenderStatus; sheets?: SheetMetadata[] }
  | { project: string; type: 'pictures'; pending: number; errors: Issue[] };
// The most sheets one thumbnail capture renders: a batch large enough for a sidebar's visible thumbnails, and small
// enough that its crops stay bounded.
export const maxThumbnailIds = 6;
export const thumbnailCaptureSize = { width: 520, height: 4000 };
// The most sheets one main-canvas capture renders in a single batch.
export const maxCanvasIds = 4;
export const canvasCaptureSize = { width: 1200, height: 2800 };

/** What the page of the native app leaves to its window (mac/web/page-menus.ts). */
export type HostWindow = {
  arrowKey(key: 'up' | 'down' | 'left' | 'right'): void;
  /** The layouts of the selected sheet. */
  showLayouts(): void;
  /** The guides of the spreads and of the cover, and what the cover's sheet is called, for the window's canvas. */
  canvasInfo(info: { spread: import('./canvas-guides').CanvasGuide[]; cover: import('./canvas-guides').CanvasGuide[]; coverLabel: string }): void;
  notice(text: string, isError: boolean): void;
  quickLook(source: { kind: 'photo' | 'text'; id: string }): void;
  /** Shows it in the asset panel or its library, or opens it in the app it is linked from. */
  show(source: { kind: 'photo' | 'text'; id: string }, action: 'show-assets' | 'show-lightroom' | 'show-photos' | 'open-app'): void;
  /** A layout for a spread, or for one of its pages: the app changes the book as for a choice in its Layouts panel. */
  chooseLayout(spread: string, layout: string, page?: 'left' | 'right'): void;
  /** Files from the disk for a box. */
  chooseFiles(kind: 'photo' | 'text', target: { spread: string; box: string; page?: 'left' | 'right' }): void;
};

export type DesktopApi = {
  /** The surfaces this host lacks (`hostSurfaces`): none, but with the test switch `IMAGEFLOW_NO_TEMPLATE_FRAMES=1` the template frames of the panel (ADR 0016). */
  hostWithout(): readonly HostSurface[];
  layoutArtwork(project: string, spread: string, page?: string): Promise<LayoutArtworkResult>;
  /** The artwork of up to `maxThumbnailIds` sheets (spread IDs or `.cover`), in the order asked. */
  thumbnailArtwork(project: string, ids: string[]): Promise<ThumbnailArtworkResult>;
  /** High-resolution artwork and normalized sheet geometry for up to `maxCanvasIds` main-canvas sheets. */
  canvasArtwork(project: string, ids: string[], maxWidth?: number): Promise<CanvasArtworkResult>;
  /** Starts or replaces the headless book-wide status & check pass for `project`. */
  requestBookStatus(project: string): Promise<void>;
  /** Only in the native app, for a book it edits itself: edits go here and not to `saveProject`. */
  hostEdits?: HostEdits;
  /** Only in the native app, whose window adds, moves and deletes spreads itself: a command chosen on the page goes to it. */
  spreadCommand?(command: SpreadCommand, spread: string): Promise<void>;
  /** Only in the native app, which shows what the page has no place for. */
  hostWindow?: HostWindow;
  onBookStatus(listener: (event: BookStatusEvent) => void): () => void;
  updateState(): Promise<import('./updates').UpdateState>;
  onUpdateChanged(listener: (state: import('./updates').UpdateState) => void): () => void;
  checkUpdates(): Promise<void>;
  restartUpdate(): Promise<void>;
  dismissUpdate(): Promise<void>;
  /** Opens the page to download ImageFlow from, for an update that has to be installed by hand (UpdateState.byHand). */
  downloadUpdate(): Promise<void>;
  onPrepareQuit(listener: () => boolean | Promise<boolean>): () => void;
  onCancelQuit(listener: () => void): () => void;
  showMarkdown(request: { id: string } | { name: string }): Promise<Result<void>>;
  markdownAction(request: MarkdownAction): Promise<Result<MarkdownState>>;
  onMarkdownPrepareClose(listener: () => void): () => void;
  onMarkdownChanged(listener: (state: MarkdownState) => void): () => void;
  showContextMenu(items: ContextMenuItem[], state?: BookMenuState, point?: { x: number; y: number }): Promise<ContextMenuResult | null>;
  onSourceCommand(listener: (command: SourceCommand) => void): () => void;
  templateAction(id: string, action: 'reveal' | 'new'): Promise<Result<void>>;
  popupMenu(items: PopupItem[], point?: { x: number; y: number }): Promise<string | null>;
  startPresentation(spread: string): Promise<Result<void>>;
  presentationState(): Promise<Result<{ summary: ProjectSummary; start: string }>>;
  setPresentationSpread(spread: string): Promise<void>;
  closePresentation(spread?: string): Promise<void>;
  onPresentationClosed(listener: (spread: string) => void): () => void;
  documentProxy(action: 'path' | 'drag'): Promise<void>;
  setToolbarDragRegions(regions: Rect[]): Promise<void>;
  // The smallest content size the editor window may be resized to; the window grows to it if it is smaller.
  setMinimumContentSize(size: { width: number; height: number }): Promise<void>;
  dragSources(keys: string[]): Promise<void>;
  // The system document icon of each file extension, as image data URLs keyed by extension.
  fileIcons(extensions: string[]): Promise<Record<string, string>>;
  showAssets(accept: string[]): Promise<Result<void>>;
  showTemplates(): Promise<void>;
  templatePreview(id: string, hash: string): Promise<Result<string | null>>;
  sourceAction(request: SourceAction): Promise<Result<{ summary: ProjectSummary; message?: string }>>;
  /** The files of the package the book no longer uses (UI-010); none of a book that is only read. */
  leftoverFiles(): Promise<Result<LeftoverFile[]>>;
  saveCopy(): Promise<Result<null>>;
  currentProject(): Promise<Result<ProjectSummary>>;
  onAppError(listener: (message: string) => void): () => void;
  onAppNotice(listener: (message: string) => void): () => void;
  /** Previews of photos from Lightroom being fetched in the background; null once none are. */
  onPreviewProgress(listener: (progress: PreviewProgress | null) => void): () => void;
  /** The book's sync status (#251), null when it does not sync on this Mac. */
  syncState(): Promise<Result<SyncView | null>>;
  onSyncChanged(listener: (view: SyncView | null) => void): () => void;
  syncAction(action: SyncAction): Promise<Result<void>>;
  /** Opens the sync conflict resolution dialog when Sync Now encounters real collisions; reply null to cancel. */
  onSyncConflicts(listener: (prompt: SyncConflictPrompt, reply: (resolution: SyncConflictResolution | null) => void) => void): () => void;
  recentDocuments(): Promise<Result<RecentDocument[]>>;
  onRecentsChanged(listener: () => void): () => void;
  recentDocument(id: string, action: 'open' | 'locate' | 'remove' | 'reveal'): Promise<Result<null>>;
  /** Renames a book on this Mac from the Start or Sync window, open or closed: its title, not its file (#441). */
  renameRecent(id: string, title: string): Promise<Result<null>>;
  /** The books on the configured remote, for the Start window: kept for the session; `refresh` reads the remote again. */
  libraryRemote(refresh?: boolean): Promise<Result<LibraryRemote | null>>;
  /** A book on the remote as its library row shows it, loaded as the row comes into view. */
  libraryBook(bookId: string): Promise<Result<LibraryBook>>;
  libraryAction(request: LibraryAction): Promise<Result<null>>;
  /** The books being downloaded now, and changes to them. */
  downloads(): Promise<BookDownload[]>;
  onDownloadsChanged(listener: (downloads: BookDownload[]) => void): () => void;
  // The New Book picker's choice; nothing cancels.
  chooseStarter(choice?: NewBookChoice): Promise<Result<boolean>>;
  // The template library, and changes to it from any window.
  library(): Promise<Result<LibraryEntry[]>>;
  onLibraryChanged(listener: () => void): () => void;
  // Asks for template folders or .imageflow-template files to import; from Settings or the New Book picker.
  importTemplates(paths?: string[]): Promise<Result<LibraryImportResult[]>>;
  // Asks to move an imported template to the Trash; false when the user cancels.
  removeTemplate(id: string): Promise<Result<boolean>>;
  // Asks where to save a library entry as an .imageflow-template file; the file, or null when the user cancels.
  exportTemplate(id: string): Promise<Result<string | null>>;
  // Allows or stops allowing the network sites a library entry's exact version declares, in every book made from it.
  trustTemplate(id: string, allow: boolean): Promise<Result<boolean>>;
  documentAction(action: 'reveal' | 'template' | 'text', id?: string): Promise<Result<void>>;
  getSettings(): Promise<Result<AppSettings>>;
  // Asks for the folder this Mac syncs through and sets it as the sync backend; null when the user cancels. For development
  // and tests only (`IMAGEFLOW_SYNC_FOLDER=1`).
  chooseSyncFolder(): Promise<Result<AppSettings | null>>;
  updateSettings(patch: Partial<AppSettings>): Promise<Result<AppSettings>>;
  onSettingsChanged(listener: (settings: AppSettings) => void): () => void;
  showSettings(pane: SettingsPane): Promise<void>;
  // The pane Settings should show: read once when it loads, then pushed while it stays open.
  settingsPane(): Promise<SettingsPane>;
  onSettingsPane(listener: (pane: SettingsPane) => void): () => void;
  // Settings sizes its native window to the current pane's content height.
  fitSettings(height: number): Promise<void>;
  // Settings → Sync.
  syncBackendState(): Promise<Result<SyncBackendState>>;
  /** Saves the backend; null turns sync off. */
  saveSyncBackend(request: SyncBackendRequest | null): Promise<Result<SyncBackendState>>;
  // The Sync window (#307): the books on this Mac and on the remote, with what sync does with each.
  showSync(): Promise<void>;
  /** What sync does now with the books it is busy with, or that are open; no request to the remote. */
  syncBooks(): Promise<Result<SyncBook[]>>;
  onSyncBooksChanged(listener: () => void): () => void;
  /** How the imported template library syncs: a problem that stops it, and templates it skipped. Read again with the books. */
  syncTemplates(): Promise<Result<TemplateSyncStatus>>;
  /** Syncs this Mac's template library with the current account or folder, after it last synced with another one. */
  syncTemplatesHere(): Promise<Result<TemplateSyncStatus>>;
  /** How a closed book that syncs stands with the remote, read for its row; null for one that does not sync here. */
  syncBookStatus(id: string): Promise<Result<SyncStatus | null>>;
  /** What a book takes up on the remote: kept until it changes, or read again with `refresh`. */
  syncBookSize(bookId: string, refresh?: boolean): Promise<Result<BookStorage>>;
  /** What a book stores that it no longer uses; null when it cannot be told. Reads its history, so it is asked for when shown. */
  syncBookUnused(bookId: string): Promise<Result<UnusedStorage | null>>;
  /** Opens System Settings where iCloud storage is managed. */
  manageSyncStorage(): Promise<Result<void>>;
  /** Finds what Clean Up would delete, and deletes nothing. */
  syncCleanUpPlan(): Promise<Result<SyncCleanUpPlan>>;
  /** Asks in the main process, then deletes what the last plan found after reading every book's commits again. */
  syncCleanUp(): Promise<Result<{ bytes: number; objects: number } | { cancelled: true }>>;
  // The window's panel and canvas layout state, so the View menu can show it.
  setBookMenuState(state: BookMenuState): Promise<void>;
  /** From the Assets window: whether a text field has the keyboard, so Undo and Redo are the field's own. */
  setAssetsTextEditing(editing: boolean): Promise<void>;
  openProject(action: OpenAction): Promise<Result<ProjectSummary | null>>;
  saveProject(id: string, files: ProjectFiles, label?: string): Promise<Result<ProjectSummary>>;
  history(id: string, direction: 'undo' | 'redo'): Promise<Result<ProjectSummary>>;
  mcpSettings(enabled?: boolean): Promise<Result<McpSettings>>;
  onMcpChanged(listener: (settings: McpSettings) => void): () => void;
  installMcp(target: McpClientTarget): Promise<Result<string>>;
  mcpApps(): Promise<Result<McpApps>>;
  mcpCommands(): Promise<Result<McpCommandAgent[]>>;
  // The Lightroom Classic plugin (ADR 0011): its state, changes to it, and installing or updating it from Settings.
  lightroomState(): Promise<Result<LightroomState>>;
  onLightroomChanged(listener: (state: LightroomState) => void): () => void;
  installLightroomPlugin(): Promise<Result<{ state: LightroomState; message: string }>>;
  launchLightroom(): Promise<Result<void>>;
  /**
   * Whether the connected Lightroom Classic plugin is older than the first that reports marks (ADR 0014), for the line
   * in View → Lightroom Classic that leads to its update; false while none is connected or its version cannot be read.
   */
  lightroomOutdated(): Promise<boolean>;
  onLightroomOutdated(listener: (outdated: boolean) => void): () => void;
  // Apple Photos (ADR 0013): whether ImageFlow may read the Photos library; `ask` shows the system question where it was
  // never asked, `settings` opens the Photos pane of System Settings.
  photosAccess(request?: 'ask' | 'settings'): Promise<Result<PhotosAccessState>>;
  /** The icons, as data URLs, of the apps on this Mac that photos come from: Lightroom Classic and Photos. */
  sourceIcons(): Promise<Result<{ lightroom?: string; photos?: string }>>;
  // `footprint`: the layouts the agent's save changes, or the whole book (agent-footprint.ts).
  onAgentLease(listener: (id: string, footprint?: import('./agent-footprint').AgentFootprint) => AgentLeaseReply): () => void;
  onAgentRelease(listener: () => void): () => void;
  importFiles(id: string, request: ImportRequest): Promise<Result<{ summary: ProjectSummary; imported: string[]; counts?: ImportCounts } | null>>;
  /** The render data of the revision on show `id`, or null when it is no longer current. */
  renderData(id: string): Promise<RenderProject | null>;
  // Asks once per book to let its frames reach the template's declared origins; resolves to those allowed, with a new
  // summary to render when that changed what the frames may reach.
  editorNetwork(id: string, origins: string[]): Promise<Result<{ origins: string[]; summary?: ProjectSummary }>>;
  pathsForFiles(files: File[]): string[];
  exportBook(id: string, surface?: 'cover' | 'proof'): Promise<Result<{ warnings: Issue[]; errors: Issue[] } | null>>;
  cancelExport(): Promise<void>;
  checkBook(id: string, request: AuthoringCheckRequest): Promise<Result<AuthoringCheckResult>>;
  cancelCheck(): Promise<void>;
  onCommand(listener: (command: Command) => void): () => void;
  onProjectChanged(listener: (result: ProjectChange) => void): () => void;
  onProgress(listener: (progress: string | TaskProgress) => void): () => void;
  /** Tells the main process that the editor finished rendering (or failed to render) revision `id` (#235). */
  reportRendered(id: string): void;
};

// `editor` describes a template-supplied editor for some of the element's parameters, and for the layout (spread)
// parameters it lists in `spread` (the component itself stays in the render frame).
// `controls` arranges the generated controls of a scope's parameters; `bar` names those in the edit bar's row (src/controls.ts).
export type ElementDefinition = {
  label: string; parameters: Parameters; controls?: ControlItem[]; bar?: string[]; editor?: { label?: string; parameters: string[]; spread?: string[]; presentation: 'dialog' | 'inline' };
};
export type BoxDefinition = { type: 'photo' | 'markdown'; label: string; parameters: Parameters; flowOrder?: number; composition?: string; controls?: ControlItem[]; bar?: string[] };
// A photo set (issue 423): an ordered list of photos, each an item with the set's parameters (src/photo-sets.ts reads a
// layout's sets against a state). Templates cannot declare one yet; covers never do.
export type PhotoSetDefinition = { type: 'photoSet'; label: string; parameters: Parameters; min?: number; max?: number; controls?: ControlItem[]; bar?: string[] };
// `family` names the layout family this layout is a variant of; `variant` holds the template's tags for it.
export type SpreadDefinition = {
  sides?: PageSide[];
  label: string; span: Span; parameters: Parameters; controls?: ControlItem[];
  boxes: Record<string, BoxDefinition | PhotoSetDefinition>; elements: Record<string, ElementDefinition>;
  declaresAnchors?: boolean;
  declaresCredits?: boolean;
  family?: string; variant?: Record<string, string | number | boolean>;
};
export type CoverLayoutInfo = Pick<SpreadDefinition, 'label' | 'parameters' | 'controls' | 'elements'> & { boxes: Record<string, BoxDefinition>; formats?: string[] };
export type TemplateInfo = {
  // The template's identity and its library metadata; `id` is absent in summaries from apps that predate it.
  id?: string; label?: string; description?: string;
  // The template it was forked from (`basedOn` in defineTemplate).
  basedOn?: { id: string; version: string };
  // The template's own preview image, relative to the template folder (`preview` in defineTemplate).
  preview?: string;
  version: string; parameters: Parameters; spreads: Record<string, SpreadDefinition>;
  // Arranges the document parameters' controls in Book settings; all of them in declaration order when absent.
  controls?: ControlItem[];
  // Families of layouts, by ID. `picker` is set when the family supplies its own picker. `component: true` says it has a
  // component (which stays in the render frame): the editor draws that, with `choices` the fallback a host
  // without picker components is to draw (never `choice`: a component beside it fails 1.0's rule); a picker without a component is drawn from its axes.
  layoutFamilies?: Record<string, { label: string; picker?: { label?: string; component?: true; choice?: { tag: string; options: Record<string, string> }; choices?: { tag: string; label: string; options: Record<string, string> }[] } }>;
  // The spreads a new book from this template starts with; empty when it starts without spreads.
  openingSpreads?: import('./editing').OpeningSpreadInput[];
  // Editors of document parameters, by ID, with the parameters each owns (the components stay in the render frame).
  editors?: Record<string, { label?: string; parameters: string[]; presentation?: 'dialog' | 'inline' }>;
  // HTTPS origins the template's element editors may reach once the user allows them (ADR 0006).
  network?: string[];
  // The format in use, its ID, and the labels of all formats the template offers.
  format: PrintFormat; formatId: string; formats: Record<string, string>;
  // Each format's structure (facing pages, delivery, ends, page count), by format ID ('default' for a template with
  // one format), so commands and fixtures can check layouts against a format other than the current one. Absent in
  // summaries from apps that predate it.
  structures?: Record<string, PrintFormat['structure']>;
  // Every format the template offers, in full (trim, bleed, safe area, structure, page count and output), by format ID
  // ('default' for a template with one format), so an agent can compare presets without reading the template source.
  // Absent in summaries from apps that predate it.
  printFormats?: Record<string, PrintFormat>;
  coverFormats?: Record<string, CoverFormat>;
  coverLayouts?: Record<string, CoverLayoutInfo>;
};
export type BoxLocation = { id: string; type: 'photo' | 'markdown'; x: number; y: number; width: number; height: number };
// The canvas renders live. The panel views lay out sheets for capture at a fixed resolution.
// The layout picker renders one spread in every layout of the template.
export type BookView = 'book' | 'thumbs' | 'layouts' | 'present' | 'canvas' | 'sheet';
export const bookLayout: Record<Exclude<BookView, 'sheet'>, { pad: number; gap: number; columns?: number; columnGap?: number }> = {
  present: { pad: 0, gap: 0 },
  book: { pad: 32, gap: 40 },
  thumbs: { pad: 12, gap: 34 },
  canvas: { pad: 12, gap: 24 },
  layouts: { pad: 6, gap: 26, columns: 4, columnGap: 10 },
};
export type Rect = { x: number; y: number; width: number; height: number };
// Posted by a book frame after layout. Coordinates are relative to the frame document. `columns` is set when the
// book view is laid out as a grid; the frame fits the canvas width and reports the height of all rows.
export type BookGeometry = {
  type: 'geometry'; width: number; height: number; columns?: number; overview?: boolean;
  // The frame width this layout fits. While the window is resized the app keeps the frame at this width and scales it
  // (BookFrame); when it does give the frame a new width, it fits the last geometry to it itself (refitBookGeometry)
  // until the frame reports the layout it made for it.
  fitWidth?: number;
  // `zoom` is the preview's scale of the sheet: its rectangle here divided by its printed size in CSS pixels.
  // `units` is how many of the layout previews' columns a preview spans.
  sheets: (Rect & { spread: string; zoom?: number; units?: number })[];
  // `upright` is false when template CSS rotates or skews the box, so its rectangle is only a bounding box.
  // `custom` marks a photo box the template draws with a render callback; the crop editor then lets its artwork show.
  // `page` is the page a box or element is on when the spread is shown as page layouts (ADR 0009); IDs repeat across pages.
  boxes: (Rect & { spread: string; id: string; page?: PageSide; type: BoxLocation['type'] | 'element'; upright: boolean; rect?: Rect; custom?: boolean })[];
  // Nodes a template marked with `ctx.edit(...)`, and boxes and elements with parameters. `owner` is the box or
  // element the node is, so targets that share a rectangle stay apart; standalone marked nodes have none.
  // `occurrence` counts the earlier nodes on the sheet that edit the same fields, so repeated uses of a field, such
  // as a heading shown twice, are separate targets that edit the same saved value.
  // `page` is the page the node is on, for every target: occurrences are counted per page.
  targets: (Rect & { spread: string; page?: PageSide; edits: string[]; occurrence: number; owner?: { type: 'box' | 'element'; id: string }; upright?: boolean;
    inlineText?: boolean;
    // The photo box whose photo's caption a ctx.Caption node shows (UI-019). Such a target edits no parameter, so
    // `edits` is empty and it is numbered among the other caption nodes of its page; `inlineText` is set too.
    caption?: string;
    // True for text in a vertical writing mode, whose lines run down the rectangle.
    vertical?: boolean;
    textFallback?: { parameter: string; text: string; label: string } })[];
  // Where photo set `set` takes dropped photos (ctx.PhotoSetTarget), on the canvas only; absent without one.
  setTargets?: (Rect & { spread: string; page?: PageSide; set: string })[];
};
// A preflight finding. `spread` is the spread id and `where` its readable location, such as "Pages 6–7 · Photo grid".
// The optional fields give agents a stable `code`, the box/element/source involved, measured values and a repair hint.
export type Issue = {
  message: string; spread?: string; where?: string;
  cover?: true;
  code?: string; box?: string; element?: string; source?: string; parameter?: string;
  // The page of a spread shown as page layouts that the box or element is on.
  page?: PageSide;
  details?: Record<string, string | number>; suggestion?: string;
  // Of a finding about a source (`source` is its ID): its kind, its state and why it cannot be used, without the location
  // or the note a message adds, and, for an original that is elsewhere, where (#308).
  sourceKind?: import('./source-locations').SourceKind; state?: import('./source-locations').SourceState; problem?: string; away?: import('./source-locations').SourceAway;
};
export const issueText = ({ message, where, page }: Issue) => [where, page ? page + ' page' : undefined, message].filter(Boolean).join(' · ');
export type RenderStatus = {
  state: 'ready'; template: TemplateInfo; pages: number;
  units: { side: PrintSide; spread: string; where: string }[];
  errors: Issue[]; warnings: Issue[];
  flow: Record<string, { part: number; parts: number; title?: string }>;
  // Anchors the layouts declare, with the page each resolves to, in page order.
  anchors: { id: string; title?: string; spread: string; page: number; side: 'left' | 'right' | 'page' }[];
  // The names layouts give their sheets (`title`), such as a calendar page's month, by spread ID. A sheet without one
  // goes by its layout's label.
  titles?: Record<string, string>;
  inspection?: import('./inspection').ElementInspection;
  cover?: Exclude<CoverResolution, { status: 'unavailable' }>;
  photoResolution?: import('./photo-resolution').PhotoResolution;
} | {
  state: 'error'; message: string; template?: TemplateInfo;
  // Spreads whose layout threw or rendered no single <Spread> root, with the stack where template code threw.
  layoutFailures?: LayoutFailure[];
  // Declarations that violate the template contract, by path such as `spreads.chapter.parameters.heading.default`.
  declarationIssues?: { path: string; message: string }[];
  // Stack of any other failure, such as template module code that throws when imported.
  stack?: string;
};
export type LayoutFailure = { spread: string; page?: PageSide; message: string; stack?: string };

declare global {
  interface Window {
    imageflow?: DesktopApi;
    imageflowLayoutGeometry?: BookGeometry;
    imageflowSheetMetadata?: SheetMetadata[];
    imageflowTemplate?: TemplateInfo;
    imageflowTemplateReady?: Promise<TemplateInfo>;
    imageflowRenderStatus?: RenderStatus;
    imageflowRenderReady?: Promise<{ status: RenderStatus; preview: Window['imageflowPreview'] }>;
    // Ends the batch that runs, also while it waits for pictures.
    imageflowStopPanelBatch?: () => void;
    imageflowRunPanelBatch?: (search: string, revisionData?: RenderProject, revisionId?: string) => Promise<{ status: RenderStatus; preview: Window['imageflowPreview'] }>;
    imageflowRunBookStatus?: (revisionData: RenderProject, revisionId: string) => Promise<{ status: RenderStatus; sheets?: SheetMetadata[]; superseded?: true }>;
    // Set by the native app's `view=declarations` page once the template has loaded: the template's
    // default format, whichever format the book is in.
    imageflowDefaultFormat?: string;
    /** The Book check's findings of this render, once it has a status (view=check). */
    imageflowCheckReport?: (found?: readonly import('./check-panel').PanelIssue[], cover?: import('./check-report').CoverStatus) => Promise<(import('./check-report').CheckReport & { panel: import('./check-panel').CheckPanelRow[] }) | undefined>;
    imageflowPreparePrint?: () => Promise<import('./print-plan').PrintPlan>;
    // Set by the `view=sheet` frame, which is ready before its `<RenderedImage>` pictures are drawn: whether one still
    // is, and how many failed once all are done. The native app's sheet previews ask it, and by a
    // `sheet-pictures` message its live editor.
    imageflowSheetPictures?: { drawing: () => boolean; settle: () => Promise<number> };
    imageflowNextPictures?: () => Promise<{ pending: number; errors: Issue[] } | null>;
  }
}

/** An operation of src/project-commands.ts. */
export type EditOperation = { op: string } & Record<string, unknown>;
/** The operations of an edit, or how to say them from the book as the edit left it: whatever they take from the book is then not that of
 * a moment ago, which an edit before this one may have changed. */
/** A caption typed for the photo of a box, over the caption `before`: the host says what it changes (`saveCaption` of src/page-protocol.ts). */
export type CaptionRequest = { photo: string; caption: string; before: string; spread: string; page?: PageSide; layout: string; box: string;
  /** Typed for the photo itself, as in the caption field: saved whatever the box holds by then. */
  ofPhoto?: boolean };
export type EditOperations = EditOperation[] | { caption: CaptionRequest } | ((files: { project: import('./project').Project }) => EditOperation[] | { caption: CaptionRequest } | undefined);

/** What an edit is meant for: the layout of a sheet (a spread's ID or `cover`) or of one of its pages, a box there with what
 * is in it, and values the edit replaces. `requestEdit` of src/page-protocol.ts. */
export type EditBasis = {
  sheet: string; page?: PageSide; layout: string;
  box?: { id: string; kind: 'photo' | 'text'; source?: string };
  /** A parameter by its edit path, or a text of a photo (`title`, `caption`, `credit`, `altText`); no `value` where there is none. */
  values?: ({ parameter: string; value?: unknown } | { photo: string; field: string; value?: unknown })[];
};

/** What the editor needs of a host that edits the book itself. */
export type HostEdits = {
  /** The page shows what the edit changed when this resolves; `applied` is false for one that left the book as it was. A
   * refused edit rejects with the app's words and `code`. Without `expects` the edit is refused if its sheet has changed since
   * the page's book; with it, if what it names is no longer so. */
  request(edit: { operations?: EditOperation[]; label?: string; expects?: EditBasis }): Promise<{ applied: boolean; label?: string }>;
  /** As `request`, for a caption. */
  caption(request: CaptionRequest & { label?: string }): Promise<{ applied: boolean; label?: string }>;
  history(direction: 'undo' | 'redo'): Promise<void>;
  /** The listener shows the book, or says that it cannot now: the whole book then comes from the app. */
  onChange(listener: (next: ProjectSummary) => boolean): () => void;
  /** The editor shows this book from now on. */
  adopted(summary: ProjectSummary): void;
  /** Whether the page shows this state of the app's book, or a later one. */
  isBehind(summary: Pick<ProjectSummary, 'id' | 'followed'>): boolean;
  hasShown(id: string): boolean;
  /** The user is dragging this photo or text out of its box, or not any more: the app takes the drag over where it leaves the page. */
  carrying(item?: { kind: 'photo' | 'text'; source: string; spread: string; page?: PageSide; box: string }): void;
};
