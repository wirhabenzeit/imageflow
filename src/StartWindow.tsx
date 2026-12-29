import { useEffect, useRef, useState } from 'react';
import { useBookLibrary } from './useBookLibrary';
import { libraryUpdateLabel, useUpdateState } from './useUpdateState';
import type { KeyboardEvent, MouseEvent, ReactNode } from 'react';
import { bookTitle } from './book-name';
import { libraryRows, libraryStateLabel, newerAction, remoteAction, remoteActionLabel, remoteStep, remoteTitle } from './book-library';
import type { RemoteStep } from './book-library';
import { nativeAppRuns, newerOpenHint, newerRemoveHint } from './newer-format';
import type { LibraryRow, RemoteAction } from './book-library';
import { DownloadProgress } from './DownloadProgress';
import { Icon } from './Icon';
import { RowTitleField } from './RowTitleField';
import type { BookDownload, DesktopApi, LibraryAction, LibraryBook, PopupItem } from './desktop';
import brandMark from '../resources/brand/logo/imageflow-mark.svg';
import bookIcon from '../resources/brand/book.svg';

const progressLabels = {
  new: 'Creating…', open: 'Opening…', locate: 'Locating…', reveal: 'Showing in Finder…', remove: 'Removing from Recents…',
  'keep-here': 'Stopping sync…', 'sync-again': 'Starting sync…', update: 'Checking for updates…',
};
const day = (iso: string) => new Date(iso).toLocaleDateString(undefined, { month: 'short', day: 'numeric', year: 'numeric' });

/**
 * The Start window, which is the library (ADR 0012, section 5; #283): the books on this Mac, listed at once, and once
 * the configured remote has answered, the books on it, matched by lineage (`libraryRows`). A book only on the remote
 * loads its title and cover as its row comes into view. The window names books and actions; the main process decides,
 * and asks before anything that changes other Macs. Syncing is managed in the Sync window, which rows link to. A download shows on its book's row and leaves
 * the other rows usable (#305).
 */
export function StartWindow({ api }: { api?: DesktopApi }) {
  // Names the Update action by what it does now (libraryUpdateLabel).
  const update = useUpdateState(api);
  const updateLabel = libraryUpdateLabel(update);
  const { recents, remote, listing, load, details: books, downloads, error, setError, savingTitle, renaming, setRenaming, rename } = useBookLibrary(api, 'start');
  const [operation, setOperation] = useState<keyof typeof progressLabels | false>(false);
  const busy = !!operation || savingTitle;
  const rows = libraryRows(recents ?? [], remote);
  const missing = rows.flatMap((row) => row.kind === 'local' && row.onRemote && !row.book.available && row.book.bookId ? [row.book.bookId] : []);
  useEffect(() => { missing.forEach((id) => load?.(id)); }, [load, missing.join()]);

  async function run(key: keyof typeof progressLabels, task: () => Promise<{ error: string } | { value: unknown }>) {
    if (!api || busy) return;
    setOperation(key);
    setError('');
    try {
      const result = await task();
      if ('error' in result) setError(result.error);
    } catch (error) { setError(error instanceof Error ? error.message : 'ImageFlow could not complete the request.'); }
    finally { setOperation(false); }
  }
  const act = (action: 'new' | 'open' | 'locate' | 'remove' | 'reveal', id?: string) =>
    run(action, () => (id ? api!.recentDocument(id, action as 'open' | 'locate' | 'remove' | 'reveal') : api!.openProject(action as 'new' | 'open')));
  const library = (request: LibraryAction & { action: 'keep-here' | 'sync-again' | 'update' }) =>
    run(request.action, () => api!.libraryAction(request));
  const downloading = (bookId?: string) => downloads.find((download) => download.bookId === bookId);
  // Transfers leave other books usable and show their progress on the affected row.
  async function transfer(action: 'download' | 'cancel-download', bookId: string) {
    if (!api || (busy && action === 'download')) return;
    setError('');
    const result = await api.libraryAction({ action, bookId }).catch(() => ({ error: 'Could not ' + (action === 'download' ? 'download this book.' : 'cancel the download.') }));
    if ('error' in result) setError(result.error);
  }
  const cancelDownload = (id: string) => void transfer('cancel-download', id);
  const openRemote = (action: RemoteStep, bookId: string) => {
    if (action === 'retry') return load?.(bookId);
    return action === 'download' ? transfer(action, bookId) : library({ action, bookId });
  };
  const configured = remote !== null;
  // The local read finishes before the remote listing, even when recents fails.
  const loading = !!api && remote === undefined && !error;
  const unavailable = !recents || !!(remote && 'error' in remote);
  const status = operation === 'update' && update?.status === 'ready' ? 'Restarting…'
    : operation ? progressLabels[operation] : savingTitle ? 'Renaming…' : '';
  // Which books sync, and what sync does with them, is managed in the Sync window (#307); this one opens and downloads.
  const manage: PopupItem = { id: 'manage', label: 'Manage Synced Books…' };
  /** The actions a row offers in its context menu, by state. */
  function menuItems(row: LibraryRow): { items: PopupItem[]; run: (id: string) => void } {
    const bookId = row.kind === 'remote' ? row.bookId : row.book.bookId;
    if (bookId && downloading(bookId)) return { items: [{ id: 'cancel', label: 'Cancel Download' }], run: () => cancelDownload(bookId) };
    const action = remoteAction(row, bookId ? books[bookId] : undefined);
    const step = remoteStep(action);
    // A book ImageFlow 1.2 synced, on a Mac that cannot run it, has its state in place of an action, and nothing to choose.
    const item: PopupItem = { id: action ?? 'download', label: remoteActionLabel(action, updateLabel), enabled: !!step };
    if (row.kind === 'remote') {
      return { items: newerAction(action) ? [item] : [item, { type: 'separator' }, manage],
        run: (id) => { if (id === 'manage') void api?.showSync(); else if (step && id === step) void openRemote(step, row.bookId); } };
    }
    const { book, state } = row;
    const items: PopupItem[] = [{ id: 'open', label: 'Open', enabled: book.available }, { id: 'reveal', label: 'Show in Finder', enabled: book.available },
      // The sample and template previews are not the user's to rename; a book a newer ImageFlow synced is that version's,
      // so it waits until sync has said which books those are. The main process refuses both too.
      { id: 'rename', label: 'Rename…', enabled: book.available && !book.syncExcluded && state !== 'newer' && state !== 'checking' }];
    if (configured && book.available) {
      items.push({ type: 'separator' });
      if (state === 'removed') items.push({ id: 'keep-here', label: 'Keep Here Only' }, { id: 'sync-again', label: 'Sync Again' });
      items.push(manage);
    }
    if ((!book.available && row.onRemote) || state === 'newer') items.push({ type: 'separator' }, item);
    items.push({ type: 'separator' }, ...(!book.available ? [{ id: 'locate', label: 'Locate…' }] : []), removeItem(row));
    return { items, run: (id) => {
      if (id === 'open' || id === 'reveal' || id === 'remove' || id === 'locate') void act(id, book.id);
      else if (id === 'rename') setRenaming(book.id);
      else if (id === 'manage') void api?.showSync();
      else if (step && id === step && book.bookId) void openRemote(step, book.bookId);
      else if (id === 'keep-here' || id === 'sync-again') void library({ action: id, id: book.id });
    } };
  }
  /**
   * Remove from Recents, for any book on this Mac. One in sync is deleted from sync too, after the main process asks
   * (`removeSyncingBook`); a book a newer ImageFlow synced stays, as only that version deletes it.
   */
  function removeItem({ book, state }: Extract<LibraryRow, { kind: 'local' }>): PopupItem {
    if (configured && state === 'newer') return { id: 'remove', label: 'Remove from Recents', enabled: false, toolTip: newerRemoveHint() };
    return { id: 'remove', label: configured && book.available && state === 'synced' ? 'Remove from Recents…' : 'Remove from Recents' };
  }
  async function menu(row: LibraryRow, point?: { x: number; y: number }) {
    if (!api || busy) return;
    const { items, run: choose } = menuItems(row);
    const chosen = await api.popupMenu(items, point);
    if (chosen) choose(chosen);
  }
  const menuHandlers = (row: LibraryRow) => ({
    onContextMenu: (event: MouseEvent) => { event.preventDefault(); void menu(row, { x: Math.round(event.clientX), y: Math.round(event.clientY) }); },
    onKeyDown: (event: KeyboardEvent) => { if (event.key === 'ContextMenu' || (event.shiftKey && event.key === 'F10')) { event.preventDefault(); void menu(row); } },
  });

  function localRow(row: Extract<LibraryRow, { kind: 'local' }>) {
    const { book, state } = row;
    const name = bookTitle(book.title, book.path);
    const syncState = configured && book.available && state !== 'not-syncing' ? libraryStateLabel(state) : configured && book.available && listing ? libraryStateLabel('not-syncing') : undefined;
    const progress = downloading(book.bookId);
    const info = book.bookId ? books[book.bookId] : undefined;
    const action = remoteAction(row, info);
    const remove = removeItem(row);
    const removable = remove.enabled !== false;
    return <li key={book.id} className={book.available ? 'library-local library-' + state : 'missing'} data-state={state} data-book={book.bookId} {...menuHandlers(row)}>
      {renaming === book.id
        ? <div className="recent-open recent-renaming">
          <span className="recent-cover">{book.cover ? <img src={book.cover} alt="" /> : <img className="recent-cover-icon" src={bookIcon} alt="" />}</span>
          <span className="recent-description"><RowTitleField title={name} done={(title) => void rename(book, title)} />
            <span className="recent-location" title={book.path}>{book.path.split('/').slice(-2).join('/')}</span>
            {!progress && <span>{[syncState, 'Opened ' + day(book.openedAt)].filter(Boolean).join(' · ')}</span>}</span>
        </div>
        : <button className="recent-open" disabled={busy} onClick={() => void act(book.available ? 'open' : 'locate', book.id)}>
        <span className="recent-cover">{book.cover ? <img src={book.cover} alt="" /> : <img className="recent-cover-icon" src={bookIcon} alt="" />}</span>
        <span className="recent-description"><strong>{name}</strong><span className="recent-location" title={book.path}>{book.path.split('/').slice(-2).join('/')}</span>
          {!progress && <span>{book.available ? [syncState, 'Opened ' + day(book.openedAt)].filter(Boolean).join(' · ') : info && 'error' in info ? 'Not found · ' + info.error : 'Not found'}</span>}
        </span>
      </button>}
      <div className="recent-actions">
        {progress && <DownloadProgress download={progress} title={name} cancel={() => cancelDownload(progress.bookId)} />}
        {!book.available && !progress && <button disabled={busy} onClick={() => void act('locate', book.id)}>Locate…</button>}
        {!book.available && !progress && row.onRemote && book.bookId && action !== 'newer' && <button disabled={busy || !action} onClick={() => { const step = remoteStep(action); if (step) void openRemote(step, book.bookId!); }}>{remoteActionLabel(action, updateLabel)}</button>}
        {state === 'removed' && configured && <>
          <button disabled={busy} title="Stop syncing this book on this Mac. It stays here." onClick={() => void library({ action: 'keep-here', id: book.id })}>Keep Here Only</button>
          <button disabled={busy} title="Sync this book again, as a new book." onClick={() => void library({ action: 'sync-again', id: book.id })}>Sync Again</button>
        </>}
        {state === 'newer' && configured && book.bookId && nativeAppRuns() && <button disabled={busy} onClick={() => void library({ action: 'update', bookId: book.bookId! })}>{updateLabel}</button>}
        {removable && !progress && <button className="recent-remove" aria-label={'Remove ' + name + ' from Recents'} title={remove.label} disabled={busy} onClick={() => void act('remove', book.id)}>×</button>}
      </div>
    </li>;
  }

  return <main className="studio start-window">
    <div className="start-drag" aria-hidden="true" />
    <aside className="start-actions">
      <img className="start-brand" src={brandMark} alt="" />
      <h1>Image<span className="start-brand-flow">Flow</span></h1>
      <p>Designed in code.<br />Composed by eye.</p>
      <button className="primary" disabled={!api || busy} onClick={() => void act('new')}>New Book…</button>
      <button disabled={!api || busy} onClick={() => void act('open')}>Open…</button>
      <nav className="start-library" aria-label="Library">
        <button disabled={!api || busy} onClick={() => void api?.showTemplates()}><Icon name="templates" />Templates</button>
        {remote === null
          ? <button disabled={busy} onClick={() => void api?.showSettings('sync')}><Icon name="sync" />Set Up Sync…</button>
          : <button disabled={!api || busy || remote === undefined} onClick={() => void api?.showSync()}><Icon name="sync" />Synced Books</button>}
      </nav>
    </aside>
    <section className="recent-books" aria-labelledby="recent-heading" aria-busy={loading}>
      <h2 id="recent-heading">{configured ? 'Books' : 'Recent books'}{configured && remote && 'error' in remote && <span className="library-note" role="status" title={remote.error}> · Sync unavailable</span>}
        {loading && <span className="library-note" role="status"> · Looking at sync…</span>}</h2>
      {rows.length ? <ul>{rows.map((row) => row.kind === 'local' ? localRow(row)
        : <RemoteRow key={row.bookId} row={row} book={books[row.bookId]} name={listing?.name} load={load!} action={remoteAction(row, books[row.bookId])} busy={busy} handlers={menuHandlers(row)}
          progress={downloading(row.bookId)} cancel={() => cancelDownload(row.bookId)} open={(action) => void openRemote(action, row.bookId)} updateLabel={updateLabel} />)}</ul>
        : <div className="recent-empty"><img src={bookIcon} alt="" /><h3>{loading ? 'Looking for books…' : unavailable ? 'Couldn’t load the book list.' : 'No books yet'}</h3>
          {!loading && !unavailable && <p>Create a new book from a template or open an existing book to see it here.</p>}</div>}
    </section>
    <div className="start-status" role={error ? 'alert' : 'status'}>{error || status}</div>
  </main>;
}

/** A book only on the remote: its title and cover load as it comes into view. */
function RemoteRow({ row, book, name, load, action, busy, handlers, progress, cancel, open, updateLabel }: { row: Extract<LibraryRow, { kind: 'remote' }>; book?: LibraryBook | { error: string }; name?: string;
  load: (bookId: string) => void; action?: RemoteAction; busy: boolean; handlers: Record<string, unknown>; progress?: BookDownload; cancel: () => void;
  open: (action: RemoteStep) => void; updateLabel: string }) {
  const item = useRef<HTMLLIElement>(null);
  useEffect(() => {
    const node = item.current;
    if (!node) return;
    if (typeof IntersectionObserver === 'undefined') { load(row.bookId); return; }
    const observer = new IntersectionObserver((entries) => { if (entries.some((entry) => entry.isIntersecting)) load(row.bookId); });
    observer.observe(node);
    return () => observer.disconnect();
  }, [row.bookId, load]);
  const details = book && 'title' in book ? book : undefined;
  const newer = newerAction(action), step = remoteStep(action);
  const title = remoteTitle(newer, book);
  const line: ReactNode = newer ? libraryStateLabel('newer') : details?.updatedAt ? 'In ' + (name ?? 'sync') + ' · changed ' + day(details.updatedAt) + (details.versions > 1 ? ' · ' + details.versions + ' versions' : '')
    : book && 'error' in book ? book.error : 'In ' + (name ?? 'sync');
  return <li ref={item} className="library-remote" data-state={newer ? 'newer' : 'remote'} data-book={row.bookId} {...handlers}>
    <button className={'recent-open' + (progress ? ' recent-downloading' : '')} disabled={busy || !!progress || !step} onClick={() => step && open(step)} title={progress ? 'Downloading to this Mac.' : newer ? newerOpenHint() : action === 'retry' ? 'Read this book again.' : action ? 'Download this book to this Mac.' : 'Loading…'}>
      <span className="recent-cover">{details?.cover ? <img src={details.cover} alt="" /> : <img className="recent-cover-icon" src={bookIcon} alt="" />}</span>
      <span className="recent-description"><strong>{title}</strong><span>{line}</span></span>
    </button>
    <div className="recent-actions">
      {progress ? <DownloadProgress download={progress} title={details?.title || 'this book'} cancel={cancel} /> : action !== 'newer' && <button disabled={busy || !step} onClick={() => step && open(step)}>{remoteActionLabel(action, updateLabel)}</button>}
    </div>
  </li>;
}
