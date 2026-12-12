import { useEffect, useRef, useState } from 'react';
import type { BookDownload, DesktopApi, LibraryBook, LibraryRemote, RecentDocument } from './desktop';

type Remote = LibraryRemote | { error: string } | null;
type Details = Record<string, LibraryBook | { error: string }>;
type LibraryApi = Pick<DesktopApi, 'recentDocuments' | 'libraryRemote' | 'libraryBook' | 'downloads' | 'onDownloadsChanged' | 'onRecentsChanged'>;
const failed = { error: 'ImageFlow could not complete the request.' };

/** Local books appear first. Each accepted listing owns its detail requests, including those made later on scroll. */
export function followLibrary(api: LibraryApi, sync: boolean, show: {
  local: (books: RecentDocument[]) => void; error: (message: string) => void;
  listing: (remote: Remote, load: (id: string) => void) => void;
  details: (details: Details) => void; downloads: (downloads: BookDownload[]) => void;
}) {
  let reading = 0, generation = 0, stopped = false, heard = false;
  let previous: LibraryRemote | undefined;
  let details: Details = {};
  async function read(refresh = false) {
    const turn = ++reading;
    const local = await api.recentDocuments().catch(() => failed);
    if (stopped || turn !== reading) return;
    if ('error' in local) show.error(local.error);
    else show.local(local.value);
    const result = await api.libraryRemote(refresh).catch(() => failed);
    if (stopped || turn !== reading) return;
    const remote = 'error' in result ? result : result.value;
    const listing = remote && 'books' in remote ? remote : undefined;
    // Start can keep its visible rows on an ordinary recents change. Sync also refreshes closed-book statuses.
    if (!sync && !refresh && listing && JSON.stringify(listing) === JSON.stringify(previous)) return;
    const current = ++generation;
    if (listing?.remoteId !== previous?.remoteId) {
      details = {};
      show.details(details);
    }
    previous = listing;
    const asked = new Set<string>();
    show.listing(remote, async (id) => {
      if (stopped || current !== generation || !listing || asked.has(id)) return;
      asked.add(id);
      if (details[id] && 'error' in details[id]) {
        details = { ...details };
        delete details[id];
        show.details(details);
      }
      const book = await api.libraryBook(id).catch(() => failed);
      if (stopped || current !== generation) return;
      // Keep a known title and cover through a transient failure on this same remote.
      if ('error' in book) {
        asked.delete(id);
        if (details[id] && 'title' in details[id]) return;
      }
      details = { ...details, [id]: 'value' in book ? book.value : book };
      show.details(details);
    });
  }
  const changed = api.onRecentsChanged(() => void read());
  const downloads = api.onDownloadsChanged((value) => { heard = true; show.downloads(value); });
  void api.downloads().then((value) => { if (!heard && !stopped) show.downloads(value); },
    () => { if (!heard && !stopped) show.error('Could not read download progress.'); });
  void read(sync);
  return { read, stop() { stopped = true; changed(); downloads(); } };
}

export function useBookLibrary(api: DesktopApi | undefined, windowKind: 'start' | 'sync') {
  const [recents, setRecents] = useState<RecentDocument[]>();
  const [snapshot, setSnapshot] = useState<{ remote: Remote; load: (id: string) => void }>();
  const [details, setDetails] = useState<Details>({});
  const [downloads, setDownloads] = useState<BookDownload[]>([]);
  const [error, setError] = useState('');
  const [savingTitle, setSavingTitle] = useState(false);
  const [renaming, setRenaming] = useState<string>();
  const reader = useRef<ReturnType<typeof followLibrary> | undefined>(undefined);
  useEffect(() => {
    if (!api) return;
    const library = followLibrary(api, windowKind === 'sync', {
      local: setRecents, error: setError, details: setDetails, downloads: setDownloads,
      listing: (remote, load) => setSnapshot({ remote, load }),
    });
    reader.current = library;
    const stop = api.onAppError(setError);
    let refreshed = Date.now();
    const focus = () => { if (Date.now() - refreshed > 30_000) { refreshed = Date.now(); void library.read(true); } };
    window.addEventListener('focus', focus);
    return () => { library.stop(); stop(); reader.current = undefined; window.removeEventListener('focus', focus); };
  }, [api, windowKind]);

  async function rename(book: RecentDocument, title?: string) {
    setRenaming(undefined);
    const next = title?.trim();
    if (!api || !next || next === book.title) return;
    setError('');
    setRecents((all) => all?.map((entry) => entry.id === book.id ? { ...entry, title: next } : entry));
    setSavingTitle(true);
    const result = await api.renameRecent(book.id, next).catch(() => failed);
    if ('error' in result) setError(result.error);
    setSavingTitle(false);
    void reader.current?.read();
  }

  const remote = snapshot?.remote;
  return { recents, remote, listing: remote && 'books' in remote ? remote : undefined, load: snapshot?.load,
    details, downloads, error, setError, savingTitle, renaming, setRenaming, rename };
}
