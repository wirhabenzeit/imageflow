import { useEffect, useRef, useState } from 'react';
import type { DesktopApi, SyncStatus as Status, SyncView } from './desktop';
import { TaskStatus } from './TaskStatus';
import { nativeAppRuns, newerStatusLabel } from './newer-format';

const labels: Record<Exclude<Status['state'], 'newer'>, string> = {
  'in-sync': 'In sync', 'ahead': 'Changes to sync', 'behind': 'Changes to fetch', 'diverged': 'Changed on two Macs',
  'remote-syncing': 'Remote catching up', 'abandoned': 'Sync stopped', 'unavailable': 'Sync unavailable',
  'removed': 'Removed from sync',
};
const explanations: Record<Status['state'], string> = {
  'in-sync': 'This book matches its synced version.',
  'ahead': 'This Mac has changes the remote does not have yet.',
  'behind': 'Another Mac synced changes this book does not have yet.',
  'diverged': 'The book has conflicting edits on two Macs, so it does not sync by itself. Sync merges non-conflicting changes and lets you choose which version to keep for each conflict.',
  'remote-syncing': 'The remote does not have everything another Mac synced yet. Sync again once it has caught up.',
  'abandoned': 'The last sync could not be finished, so the book may be partly updated. Sync again to continue with the version on the remote.',
  // The status's own detail says the rest: to update, or why this Mac cannot (src/newer-format.ts).
  'newer': 'ImageFlow 1.2 or later synced this book, so this version no longer syncs it.',
  'unavailable': 'The remote cannot be read.',
  'removed': 'This book was deleted from sync on another Mac. Keep it on this Mac only, or sync it again as a new book.',
};

/** The book's sync status in the status bar (#251): hidden for a book that does not sync; a click syncs. */
export function SyncStatus({ api, notice }: { api?: DesktopApi; notice: (message: string) => void }) {
  const [view, setView] = useState<SyncView | null>(null);
  const shown = useRef<string | undefined>(undefined);
  const warnedDiverged = useRef(false);
  useEffect(() => {
    if (!api) return;
    let current = true;
    void api.syncState().then((result) => { if (current && 'value' in result) setView(result.value); });
    const stop = api.onSyncChanged(setView);
    return () => { current = false; stop(); };
  }, [api]);
  useEffect(() => {
    if (view?.message && view.message !== shown.current) notice(view.message);
    shown.current = view?.message;
  }, [view?.message, notice]);
  useEffect(() => {
    const diverged = !view?.syncing && view?.status?.state === 'diverged';
    if (diverged && !warnedDiverged.current) {
      warnedDiverged.current = true;
      if (!view?.message) {
        notice('Sync paused: this book changed on two Macs. Edits are saved locally until you click “Changed on two Macs” to merge.');
      }
    } else if (!diverged && view?.status && view.status.state !== 'diverged') {
      warnedDiverged.current = false;
    }
  }, [view?.syncing, view?.status, view?.message, notice]);
  if (!api || !view) return null;
  const status = view.status;
  // A remote that refuses this Mac's access key: the click opens Settings → Sync instead of syncing.
  const signIn = !view.syncing && status?.state === 'unavailable' && status.signIn;
  const settings = signIn || (!view.syncing && status?.state === 'unavailable' && status.checkSettings);
  const label = view.syncing ? (view.sending ? 'Syncing ' + view.sending.done.toLocaleString('en') + ' of ' + view.sending.total.toLocaleString('en') : 'Syncing…') : signIn ? 'Sign-in needed' : settings ? 'Check sync settings' : status ? (status.state === 'newer' ? newerStatusLabel() : labels[status.state]) : 'Sync';
  const pending = status?.pendingOriginals ? ' ' + status.pendingOriginals + (status.pendingOriginals === 1 ? ' original is' : ' originals are') + ' only a preview on this Mac.' : '';
  // Named by a commit but not on the remote yet: still uploading from another Mac, which is no sync error.
  const elsewhere = status?.neverUploaded ?? (status?.notUploaded ? status.notUploaded + (status.notUploaded === 1 ? ' original is' : ' originals are') + ' still uploading from another Mac.' : '');
  // This Mac's originals going up after the commit: the book has synced, its originals have not all arrived yet.
  const left = view.uploading ? view.uploading.total - view.uploading.done : 0;
  const uploadingHere = left > 0 ? left + (left === 1 ? ' original is' : ' originals are') + ' still uploading from this Mac.' : '';
  // The last background upload failed: the book synced, these originals of this Mac did not go up yet.
  const failed = !view.syncing && view.uploadFailed;
  // Without a count when the upload failed before it could read the remote.
  const failedCount = failed ? (failed.left === undefined ? 'Originals' : failed.left + (failed.left === 1 ? ' original' : ' originals')) + ' not uploaded' : '';
  const failedText = failed ? failedCount + ': ' + failed.message.replace(/\.?$/, '.') : '';
  // A book ImageFlow 1.2 synced, on a Mac that cannot run it: no click makes it sync, so none is suggested.
  const stuck = status?.state === 'newer' && !nativeAppRuns();
  const title = view.syncing ? 'Syncing with ' + view.folder : settings ? [status!.detail ?? '', 'Click to open Settings → Sync.'].filter(Boolean).join('\n')
    : [status ? explanations[status.state] : '', status?.detail ?? '', uploadingHere, failedText, pending.trim(), elsewhere, stuck ? '' : 'Click to sync with ' + view.folder + '.'].filter(Boolean).join('\n');
  // Originals downloading in the background: how far, with Cancel, beside the status.
  const download = view.downloading && <span className="sync-download" role="status"><TaskStatus progress={{ text: 'Downloading originals', ...view.downloading }}
    cancel={() => void api.syncAction('cancel-download')} /></span>;
  const upload = left > 0 && <span className="sync-download sync-uploading" role="status"><TaskStatus progress={{ text: 'Uploading originals', ...view.uploading! }} /></span>;
  // iCloud storage full: originals wait for room, or the sync itself did not fit; System Settings is where to make some.
  const waiting = !view.syncing && view.storageFull;
  const full = waiting && <span className="sync-download sync-full" role="status">
    <span>{waiting.notUploaded ? waiting.message.replace(/\.$/, '') + ': ' + waiting.notUploaded + (waiting.notUploaded === 1 ? ' original' : ' originals') + ' not uploaded' : waiting.message}</span>
    {waiting.manage && <button type="button" className="sync-manage" onClick={() => void api.syncAction('manage-storage').then((result) => { if ('error' in result) notice(result.error); })}>Manage Storage…</button>}
  </span>;
  // As in File → Sync: the Sync window (#307), and Stop Syncing on This Mac, which the app asks about before it stops.
  const menu = (event: { preventDefault: () => void; clientX: number; clientY: number }) => {
    event.preventDefault();
    void api.popupMenu([
      { id: 'manage', label: 'Manage Synced Books…' },
      { type: 'separator' },
      { id: 'stop', label: 'Stop Syncing on This Mac…', enabled: !view.syncing || !!view.sending },
    ], { x: Math.round(event.clientX), y: Math.round(event.clientY) })
      .then(async (chosen) => {
        if (chosen === 'manage') return void await api.showSync();
        if (chosen !== 'stop') return;
        const result = await api.syncAction('stop');
        if ('error' in result) notice(result.error);
      });
  };
  const notUploaded = failed && <span className="sync-download sync-full sync-upload-failed" role="status" title={failedText}>
    <span>{failedCount}</span></span>;
  return <>{download}{upload}{full}{notUploaded}<button type="button" className={'sync-status' + (status && !view.syncing ? ' sync-' + status.state : '')} title={title} aria-label={label + '. ' + title}
    // aria-disabled, not disabled: a disabled button gets no right-click, and its menu is wanted during a sync too.
    aria-disabled={view.syncing || undefined} data-state={view.syncing ? 'syncing' : status?.state} data-uploading={left > 0 ? left : undefined} onContextMenu={menu}
    onClick={() => void (view.syncing ? undefined : settings ? api.showSettings('sync') : api.syncAction('sync').then((result) => { if ('error' in result) notice(result.error); }))}>
    {view.syncing && <span className="status-spinner" aria-hidden="true" />}{label}{!view.syncing && status?.pendingOriginals ? <span className="sync-pending" aria-hidden="true">·</span> : null}
  </button></>;
}
