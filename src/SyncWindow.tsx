import { useEffect, useRef, useState } from 'react';
import { useBookLibrary } from './useBookLibrary';
import { libraryUpdateLabel, useUpdateState } from './useUpdateState';
import type { KeyboardEvent, MouseEvent } from 'react';
import { bookTitle } from './book-name';
import { libraryRows, newerAction, remoteAction, remoteActionLabel, remoteTitle } from './book-library';
import { nativeAppRuns } from './newer-format';
import type { LibraryRow } from './book-library';
import { DownloadProgress } from './DownloadProgress';
import { RowTitleField } from './RowTitleField';
import { Icon } from './Icon';
import { WindowFooter, WindowToolbar } from './WindowChrome';
import './SyncWindow.css';
import type { BookDownload, BookStorage, DesktopApi, LibraryAction, LibraryBook, PopupItem, SyncBook, SyncCleanUpPlan, SyncStatus, TemplateSyncStatus, UnusedStorage } from './desktop';
import type { AppSettings } from './settings';
import { syncPlace, syncRows, syncRowState, syncSwitch } from './sync-rows';
import type { SyncRowState } from './sync-rows';
import { cleanUpText, formatStorage, storageText } from './sync-storage-text';
import bookIcon from '../resources/brand/book.svg';

const failed = { error: 'ImageFlow could not complete the request.' };
const keyOf = (row: LibraryRow) => (row.kind === 'remote' ? row.bookId : row.book.id);
const bookIdOf = (row: LibraryRow) => (row.kind === 'remote' ? row.bookId : row.book.bookId);
/** Whether a row offers the remote's copy of its book, which is not on this Mac or cannot be found here. */
const offered = (row: LibraryRow) => row.kind === 'remote' || (row.state === 'missing' && row.onRemote);

/**
 * The Sync window (#307): the books on this Mac and the books on the configured remote in one table, matched as in the
 * Start window (`libraryRows`), with a switch for each book on this Mac, what it takes up, and what sync does with it.
 * Nothing is uploaded until a switch is turned on. Everything but the list itself fills in as it is read. The window
 * names books and actions; the main process decides, and asks what has to be asked.
 */
export function SyncWindow({ api }: { api?: DesktopApi }) {
  // Names the Update action by what it does now (libraryUpdateLabel).
  const updateLabel = libraryUpdateLabel(useUpdateState(api));
  const [settings, setSettings] = useState<AppSettings>();
  const { recents, remote, listing, load, details, downloads, error, setError, savingTitle, renaming, setRenaming, rename } = useBookLibrary(api, 'sync');
  const [active, setActive] = useState<Record<string, SyncBook>>({});
  const [statuses, setStatuses] = useState<Record<string, SyncStatus | null>>({});
  const [sizes, setSizes] = useState<Record<string, BookStorage | 'unknown'>>({});
  // What each book no longer uses, for its size's tooltip: read once the pointer or the focus is on its row.
  const [unused, setUnused] = useState<Record<string, UnusedStorage | null | { error: string }>>({});
  const [switching, setSwitching] = useState<Record<string, boolean>>({});
  const [templates, setTemplates] = useState<TemplateSyncStatus>();

  useEffect(() => {
    if (!api) return;
    let mounted = true;
    const readBooks = () => {
      void api.syncBooks().then((result) => {
        if (mounted && 'value' in result) setActive(Object.fromEntries(result.value.map((book) => [book.id, book])));
      });
      void api.syncTemplates().then((result) => { if (mounted && 'value' in result) setTemplates(result.value); }, () => {});
    };
    void api.getSettings().then((result) => { if (mounted && 'value' in result) setSettings(result.value); });
    const stops = [api.onSyncBooksChanged(readBooks), api.onSettingsChanged(setSettings)];
    readBooks();
    return () => { mounted = false; for (const stop of stops) stop(); };
  }, [api]);

  const icloud = settings?.sync?.kind === 'icloud';
  const name = icloud ? 'iCloud' : listing?.name ? '“' + listing.name + '”' : 'sync';
  const rows = syncRows(libraryRows(recents ?? [], remote));
  const downloading = (row: LibraryRow) => downloads.find(({ bookId }) => bookId === bookIdOf(row));
  const busyWith = (row: LibraryRow) => (row.kind === 'local' ? active[row.book.id] : undefined);

  // What a closed book's row shows of the remote, read for each listing; the main process reads two at a time. A book
  // that cannot be found here offers its copy on the remote, as one only there does.
  useEffect(() => {
    if (!api || !listing) return;
    let current = true;
    for (const row of rows) {
      const bookId = bookIdOf(row);
      if (bookId && offered(row)) {
        load?.(bookId);
      } else if (row.kind === 'local' && syncSwitch(row) && !active[row.book.id]?.open) {
        void api.syncBookStatus(row.book.id).catch(() => failed).then((result) => { if (current && 'value' in result) setStatuses((all) => ({ ...all, [row.book.id]: result.value })); });
      }
    }
    return () => { current = false; };
  }, [api, load, rows.map((row) => keyOf(row) + (busyWith(row) ? '+' : '')).join()]);

  // What each book takes up: counted once the list is there, again when an upload of it ended, never waited for.
  const counted = useRef(new Set<string>());
  const uploading = useRef(new Set<string>());
  // Two copies of a book on this Mac are one book on the remote.
  const onRemote = listing ? [...new Set(rows.filter((row) => row.kind === 'remote' || row.onRemote).map(bookIdOf).filter((id): id is string => !!id))] : [];
  // Where the books sync now: what was asked of another backend is not shown when it arrives late.
  const backend = JSON.stringify(settings?.sync ?? null);
  const shown = useRef(backend);
  const size = (bookId: string, refresh = false) => void api?.syncBookSize(bookId, refresh).catch(() => failed).then((result) => {
    if (shown.current === backend) setSizes((all) => ({ ...all, [bookId]: 'value' in result ? result.value : all[bookId] ?? 'unknown' }));
  });
  const look = (bookId: string) => void api?.syncBookUnused(bookId).catch(() => failed).then((result) => {
    if (shown.current === backend) setUnused((all) => ({ ...all, [bookId]: 'value' in result ? result.value : { error: result.error } }));
  });
  const looked = useRef(new Set<string>());
  // `again`: the pointer or the focus came to the row, which tries once more what could not be read.
  function lookOnce(bookId: string, again: boolean) {
    const known = unused[bookId];
    if (looked.current.has(bookId) && !(again && known && 'error' in known)) return;
    looked.current.add(bookId);
    look(bookId);
  }
  // Counted again: what it no longer uses is another too, and is read when it is next asked for.
  const recount = (bookId: string) => { size(bookId, true); looked.current.delete(bookId); setUnused(({ [bookId]: _old, ...rest }) => rest); };
  useEffect(() => { shown.current = backend; counted.current.clear(); looked.current.clear(); setSizes({}); setUnused({}); setStatuses({}); }, [backend]);
  useEffect(() => { for (const bookId of onRemote) if (!counted.current.has(bookId)) { counted.current.add(bookId); size(bookId); } }, [onRemote.join(), backend]);
  useEffect(() => {
    for (const row of rows) {
      const bookId = bookIdOf(row), view = busyWith(row)?.view;
      if (!bookId) continue;
      if (view?.syncing || view?.uploading) uploading.current.add(bookId);
      else if (uploading.current.delete(bookId)) recount(bookId);
    }
  }, [active]);

  async function library(request: LibraryAction, key?: string) {
    if (!api || (key && switching[key])) return;
    setError('');
    if (key) setSwitching((all) => ({ ...all, [key]: true }));
    const result = await api.libraryAction(request).catch(() => failed);
    if ('error' in result) setError(result.error);
    if (key) setSwitching((all) => ({ ...all, [key]: false }));
  }
  /** The switch: Start Syncing or Stop Syncing on This Mac, and Sync Again for a book removed on another Mac. */
  const turn = (row: Extract<LibraryRow, { kind: 'local' }>) =>
    library({ action: syncSwitch(row) ? 'stop' : row.state === 'removed' ? 'sync-again' : 'start', id: row.book.id }, row.book.id);
  const openSettings = () => void api?.showSettings('sync').catch(() => setError(failed.error));
  function act(row: LibraryRow, action: NonNullable<SyncRowState['action']>) {
    const bookId = bookIdOf(row);
    if (action === 'settings') openSettings();
    else if (action === 'manage-storage') void api?.manageSyncStorage().then((result) => { if ('error' in result) setError(result.error); });
    else if (action === 'retry') { if (bookId) load?.(bookId); }
    else if (bookId) void library({ action, bookId });
  }

  /** The other actions of a row, in its context menu. */
  async function menu(row: LibraryRow, point?: { x: number; y: number }) {
    if (!api) return;
    const items: PopupItem[] = [];
    const bookId = bookIdOf(row);
    if (downloading(row)) items.push({ id: 'cancel-download', label: 'Cancel Download' });
    else if (row.kind === 'remote' || row.state === 'missing') {
      const action = remoteAction(row, bookId ? details[bookId] : undefined);
      // Nothing to choose either for a book ImageFlow 1.2 synced, on a Mac that cannot run it.
      if (!action || action === 'newer') return;
      items.push({ id: action, label: remoteActionLabel(action, updateLabel) });
      if (action === 'download') items.push({ type: 'separator' }, { id: 'delete', label: 'Delete from Sync…' });
    } else {
      const on = syncSwitch(row);
      if (row.state === 'removed') items.push({ id: 'keep-here', label: 'Keep Here Only' }, { id: 'sync-again', label: 'Sync Again' });
      else items.push(on ? { id: 'stop', label: 'Stop Syncing on This Mac…' } : { id: 'start', label: 'Start Syncing' });
      if (row.state === 'newer') { if (nativeAppRuns()) items.push({ id: 'update', label: updateLabel }); }
      else if (row.onRemote) items.push({ id: 'delete', label: 'Delete from Sync…' });
      items.push({ type: 'separator' }, { id: 'open', label: 'Open' }, { id: 'reveal', label: 'Show in Finder' },
        // A book a newer ImageFlow synced is that version's to rename, so it waits until sync has said which those are.
        { id: 'rename', label: 'Rename…', enabled: row.state !== 'newer' && row.state !== 'checking' });
    }
    const chosen = await api.popupMenu(items, point);
    if (!chosen) return;
    if (chosen === 'retry' || chosen === 'update' || chosen === 'download') act(row, chosen);
    else if (chosen === 'rename' && row.kind === 'local') setRenaming(row.book.id);
    else if (chosen === 'open' || chosen === 'reveal') {
      const result = await api.recentDocument(keyOf(row), chosen).catch(() => failed);
      if ('error' in result) setError(result.error);
    } else if (chosen === 'cancel-download' && bookId) void library({ action: chosen, bookId });
    else if (chosen === 'delete' && bookId) void library({ action: chosen, bookId });
    else if (row.kind === 'local' && (chosen === 'start' || chosen === 'stop' || chosen === 'sync-again' || chosen === 'keep-here')) {
      void library({ action: chosen, id: row.book.id }, row.book.id);
    }
  }

  const total = onRemote.reduce((sum, bookId) => sum + (typeof sizes[bookId] === 'object' ? sizes[bookId].bytes : 0), 0);
  const counting = onRemote.some((bookId) => sizes[bookId] === undefined);
  const unknown = onRemote.some((bookId) => sizes[bookId] === 'unknown');
  const summary = !listing ? '' : counting ? (total ? formatStorage(total) + ' so far…' : 'Counting…') : !onRemote.length ? 'Nothing in ' + name + ' yet' : formatStorage(total) + ' in ' + name + (unknown ? ', without what cannot be read now' : '');

  if (remote === null) return <main className="studio sync-window sync-window-off" aria-label="Synced Books">
    <div className="sync-empty">
      <img src={bookIcon} alt="" />
      <h1>Sync is off on this Mac.</h1>
      <p>Choose where to sync your books in Settings.</p>
      {error && <p className="sync-notice" role="alert">{error}</p>}
      <button className="primary" onClick={openSettings}>Set Up Sync…</button>
    </div>
  </main>;

  const problem = error || (!savingTitle && remote && 'error' in remote ? remote.error : '');
  const loading = !!api && (remote === undefined || (recents === undefined && !error));
  const emptyMessage = loading ? 'Looking for books…' : !listing || !recents ? 'Couldn’t load the book list.' : `No books on this Mac or in ${name}.`;
  const entries = rows.map((row) => {
    const bookId = bookIdOf(row);
    const download = downloading(row);
    const view = busyWith(row)?.view;
    const bookDetails = bookId ? details[bookId] : undefined;
    const state = syncRowState(row, { download, view, status: row.kind === 'local' ? statuses[row.book.id] : undefined,
      details: offered(row) ? bookDetails : undefined, switching: row.kind === 'local' && switching[row.book.id] });
    return { row, bookId, download, bookDetails, state, transferring: !!(download || state.bar || view?.syncing) };
  });
  const transfers = entries.filter(({ transferring }) => transferring).length;
  const issues = entries.filter(({ state }) => state.tone === 'problem' || state.action === 'update').length;
  const remoteCount = `${onRemote.length} ${onRemote.length === 1 ? 'book' : 'books'} in sync storage`;

  return <main className="studio sync-window" aria-label="Synced Books" aria-busy={loading}>
    <WindowToolbar className="sync-toolbar">
      <div className="sync-overview">
        <h1>{listing ? (icloud ? 'iCloud' : listing.name || 'Sync storage') : 'Sync overview'}</h1>
        <p>{loading ? 'Checking sync…' : listing ? remoteCount : 'Sync storage unavailable'}
          {transfers > 0 && <span> · {transfers} transferring</span>}
          {issues > 0 && <span className="sync-state-problem"> · {issues} {issues === 1 ? 'needs' : 'need'} attention</span>}
        </p>
      </div>
      {api && <button type="button" onClick={openSettings}>Sync Settings…</button>}
    </WindowToolbar>
    <div className="sync-content">
      {problem && <p className="sync-notice" role="alert">{problem}</p>}
      <TemplateProblem status={templates} here={api ? async () => {
        const result = await api.syncTemplatesHere().catch(() => failed);
        if ('value' in result) setTemplates(result.value);
        else setError(result.error);
      } : undefined} />
      {entries.length > 0 ? <div className="sync-table" role="table" aria-label="Synced books">
        <div className="sync-row sync-head" role="row">
          <span role="columnheader" aria-label="Cover" /><span role="columnheader">Book</span>
          <span role="columnheader" className="sync-size">Storage</span>
          <span role="columnheader">Status</span><span role="columnheader" className="sync-head-toggle">Sync</span>
          <span role="columnheader" aria-label="Actions" />
        </div>
        <div className="sync-rows" role="rowgroup">
          {entries.map(({ row, bookId, download, bookDetails, state }) => <Row key={keyOf(row)} row={row} updateLabel={updateLabel}
            place={syncPlace(row, name, !!download)} details={row.kind === 'remote' ? bookDetails : undefined}
            size={bookId && onRemote.includes(bookId) ? sizes[bookId] ?? 'counting' : undefined}
            unused={bookId ? unused[bookId] : undefined} look={(again) => { if (bookId) lookOnce(bookId, again); }} download={download}
            state={state} disabled={!settings || (row.kind === 'local' && (switching[row.book.id] || row.state === 'checking'))}
            turn={() => { if (row.kind === 'local') void turn(row); }} act={(action) => act(row, action)}
            renaming={row.kind === 'local' && renaming === row.book.id ? (title) => void rename(row.book, title) : undefined}
            cancel={() => { if (bookId) void library({ action: 'cancel-download', bookId }); }}
            menu={api && (download || !offered(row) || remoteAction(row, bookDetails)) ? (point) => void menu(row, point) : undefined} />)}
        </div>
      </div> : <div className="sync-empty" role="status">
        {!loading && !problem && <img src={bookIcon} alt="" />}
        <h2>{emptyMessage}</h2>
        {!loading && listing && recents && <p>Books appear here when you open them on this Mac or sync them from another Mac.</p>}
      </div>}
    </div>
    <WindowFooter className="sync-foot">
      <CleanUp key={backend} api={api} disabled={!listing} summary={savingTitle ? 'Renaming…' : summary}
        cleaned={() => { counted.current.clear(); for (const bookId of onRemote) { counted.current.add(bookId); recount(bookId); } }} />
    </WindowFooter>
  </main>;
}

/** The imported template library syncs with the account, not with a book: its problems get one line of their own. */
function TemplateProblem({ status, here }: { status?: TemplateSyncStatus; here?: () => Promise<void> }) {
  const [busy, setBusy] = useState(false);
  if (!status || (!status.problem && !status.templates.length)) return null;
  const skipped = status.templates;
  const text = status.paused === 'remote' ? 'Template sync is paused: this Mac’s library last synced with another account or sync folder.'
    : status.problem ? 'Templates: ' + status.problem
    : skipped.length === 1 ? 'The template “' + skipped[0].id + '” was not synced. ' + skipped[0].message
    : skipped.length + ' templates were not synced: ' + skipped.map(({ id }) => '“' + id + '”').join(', ') + '.';
  return <p className="sync-templates sync-state-problem" role="alert" title={skipped.map(({ id, message }) => id + ': ' + message).join('\n') || status.problem || text}>
    <span>{text}</span>
    {status.paused === 'remote' && here && <button disabled={busy}
      title="Merges this Mac’s imported templates with the ones synced through this account or folder."
      onClick={() => { setBusy(true); void here().finally(() => setBusy(false)); }}>Sync Templates Here</button>}
  </p>;
}

function Row({ row, place, details, size, unused, look, download, state, disabled, turn, act, renaming, cancel, menu, updateLabel }: { row: LibraryRow; place: string; details?: LibraryBook | { error: string };
  size?: BookStorage | 'unknown' | 'counting'; unused?: UnusedStorage | null | { error: string }; look: (again: boolean) => void; download?: BookDownload; state: SyncRowState; disabled: boolean; turn: () => void; act: (action: NonNullable<SyncRowState['action']>) => void;
  /** Set while the book's title is edited in the row; told the new title, or `undefined` for none. */
  renaming?: (title: string | undefined) => void; cancel: () => void;
  menu?: (point?: { x: number; y: number }) => void; updateLabel: string }) {
  const loaded = details && 'title' in details ? details : undefined;
  const title = row.kind === 'local' ? bookTitle(row.book.title, row.book.path) : remoteTitle(newerAction(remoteAction(row, details)), details);
  const cover = row.kind === 'local' ? row.book.cover : loaded?.cover;
  // A book that is being downloaded will sync here.
  const on = syncSwitch(row) ?? (download ? true : undefined);
  const onContextMenu = (event: MouseEvent) => { if (!menu) return; event.preventDefault(); menu({ x: Math.round(event.clientX), y: Math.round(event.clientY) }); };
  const onKeyDown = (event: KeyboardEvent) => { if (menu && (event.key === 'ContextMenu' || (event.shiftKey && event.key === 'F10'))) { event.preventDefault(); menu(); } };
  const label = state.action === 'manage-storage' ? 'Manage Storage…' : state.action === 'settings' ? 'Settings…'
    : remoteActionLabel(state.action, updateLabel);
  const storage = typeof size === 'object' ? size : undefined;
  const about = storage && storageText(storage, unused);
  // Moves too: the size may come, or be counted again, while the pointer rests on the row.
  const ask = (again: boolean) => storage ? () => look(again) : undefined;
  return <div className="sync-row" role="row" onPointerEnter={ask(true)} onPointerMove={ask(false)} onFocus={ask(true)} tabIndex={0} aria-label={title} data-book={bookIdOf(row)} data-state={row.state} onContextMenu={onContextMenu} onKeyDown={onKeyDown}>
    <span className="sync-cover" role="cell">{cover ? <img src={cover} alt="" /> : <img className="sync-cover-icon" src={bookIcon} alt="" />}</span>
    <span className="sync-book" role="cell">{renaming ? <RowTitleField title={title} done={renaming} />
      : <strong title={row.kind === 'local' ? row.book.path : undefined}>{title}</strong>}<span>{place}</span></span>
    <span className="sync-size" role="cell" title={about ?? (size === 'unknown' ? 'Storage could not be read' : undefined)} aria-label={about}>
      {storage ? formatStorage(storage.bytes) : size ? <span className="sync-size-pending">{size === 'counting' ? 'Counting…' : 'Unknown'}</span> : '–'}</span>
    <span className={'sync-state' + (state.tone ? ' sync-state-' + state.tone : '')} role="cell" title={state.detail}>
      {download ? <DownloadProgress download={download} title={title} cancel={cancel} /> : <>
        {state.bar && <progress className="task-status-bar" max={state.bar.total || 1} value={Math.min(state.bar.done, state.bar.total)} aria-label={state.text} />}
        {state.text && <span>{state.text}</span>}
        {state.action && <button onClick={() => act(state.action!)}>{label}</button>}</>}
    </span>
    <span className="sync-switch-cell" role="cell">{on !== undefined && <button className="sync-switch" role="switch" aria-checked={on} aria-label={'Sync ' + title} disabled={disabled || !!download} onClick={turn} />}</span>
    <span className="sync-actions" role="cell">{menu && <button type="button" aria-label={'More actions for ' + title}
      aria-haspopup="menu" title="More actions" onClick={(event) => {
        const { right, bottom } = event.currentTarget.getBoundingClientRect();
        menu({ x: Math.round(right), y: Math.round(bottom) });
      }}><Icon name="more" size={16} /></button>}</span>
  </div>;
}

/** The footer: what the books take up, and Clean Up (#285), which says what it would free and asks before it deletes. */
function CleanUp({ api, disabled, summary, cleaned }: { api?: DesktopApi; disabled: boolean; summary: string; cleaned: () => void }) {
  const [state, setState] = useState<{ at: 'looking' } | { at: 'found' | 'cleaning'; plan: SyncCleanUpPlan } | { at: 'done'; text: string; error?: boolean }>();
  async function look() {
    if (!api) return;
    setState({ at: 'looking' });
    const answer = await api.syncCleanUpPlan().catch(() => failed);
    setState('value' in answer ? (answer.value.objects ? { at: 'found', plan: answer.value } : { at: 'done', text: cleanUpText(answer.value) }) : { at: 'done', text: answer.error, error: true });
  }
  async function run(plan: SyncCleanUpPlan) {
    if (!api) return;
    setState({ at: 'cleaning', plan });
    const answer = await api.syncCleanUp().catch(() => failed);
    if ('error' in answer) { setState({ at: 'done', text: answer.error, error: true }); return; }
    const done = answer.value;
    // Not confirmed in the question the app asked: what it would free stays shown.
    if ('cancelled' in done) { setState({ at: 'found', plan }); return; }
    setState({ at: 'done', text: done.objects ? 'Freed ' + formatStorage(done.bytes) + '.' : 'Nothing was deleted: the books use everything they store by now.' });
    cleaned();
  }
  const planned = state && (state.at === 'found' || state.at === 'cleaning') ? state : undefined;
  const text = planned ? cleanUpText(planned.plan) : state?.at === 'looking' ? 'Looking for what no book uses…' : state?.at === 'done' ? state.text : summary;
  const wrong = state?.at === 'done' && !!state.error;
  return <>
    <span className={'sync-summary' + (wrong ? ' sync-state-problem' : '')} role={wrong ? 'alert' : 'status'} title={text}>{text}</span>
    {planned ? <><button disabled={planned.at === 'cleaning'} onClick={() => setState(undefined)}>Cancel</button>
      <button className="primary" disabled={planned.at === 'cleaning'} onClick={() => void run(planned.plan)}>{planned.at === 'cleaning' ? 'Cleaning Up…' : 'Clean Up'}</button></>
      : <button disabled={!api || disabled || state?.at === 'looking'} title="Deletes originals, previews and covers no book has used for a week, and what is left of deleted books. It asks first."
        onClick={() => void look()}>Clean Up…</button>}
  </>;
}
