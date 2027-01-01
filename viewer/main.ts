import { createElement } from 'react';
import { createRoot } from 'react-dom/client';
import type { Root } from 'react-dom/client';
import '../src/styles.css';
import './viewer.css';
import markURL from '../resources/brand/logo/imageflow-mark.svg';
import { Presentation } from '../src/Presentation';
import { compileBook, packageBook, type CompiledBook, type PreviewRecord } from './books';
import { isNetworkOrigin } from './policy';
import { setOrigins } from '../src/origins';
import { renderAt, viewerAt } from './origins';
import { mergeBookCache, type BookCache } from './sync-cache';
import { isNewer, newerReason, readHeader, readState, type Header } from './sync-format';

setOrigins({ editor: viewerAt, render: renderAt });

/*
 * A read-only viewer of the books a user syncs to iCloud (#440), straight from the browser with CloudKit JS: no server.
 * It reads the layout of mac/Sources/Sync/CloudKit/CloudKitSyncStore.swift: one zone per book (the zone name is the book ID), records of
 * type `Blob` named by the key below `books/<bookId>/`, with `size`, `sha256` and either `data` (inline bytes) or
 * `asset`. Nothing here writes.
 */

const containerIdentifier = 'iCloud.ch.wirhabenzeit.imageflow';
const apiToken = import.meta.env.VITE_CLOUDKIT_API_TOKEN as string | undefined;
const environment = new URLSearchParams(location.search).get('env') === 'development' ? 'development' : 'production';
const uuid = /^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$/;

// The parts of CloudKit JS used here; it ships without types.
type CKRecord = { recordName: string; deleted?: boolean; fields?: Record<string, { value: any }>; serverErrorCode?: string };
type CKResponse = { hasErrors?: boolean; errors?: { ckErrorCode?: string; serverErrorCode?: string; reason?: string; message?: string }[] };
declare global { interface Window { CloudKit?: any } }

const $ = (id: string) => document.getElementById(id)!;
const el = <K extends keyof HTMLElementTagNameMap>(tag: K, props: Partial<HTMLElementTagNameMap[K]> = {}, ...children: (Node | string)[]) => {
  const node = Object.assign(document.createElement(tag), props);
  node.append(...children);
  return node;
};
// ?debug shows what the viewer read and how long it took, below the page; ?debug&grid shows a book's photos.
const debug = new URLSearchParams(location.search).has('debug');
const started = performance.now();
const log = (text: string) => {
  if (!debug) return;
  $('log').hidden = false;
  $('log').textContent += `[${((performance.now() - started) / 1000).toFixed(2)} s] ${text}\n`;
};
const timed = async <T>(what: string, run: () => Promise<T>) => {
  const t = performance.now();
  try { return await run(); } finally { log(`${what}: ${Math.round(performance.now() - t)} ms`); }
};

// ---- The page

type PageState = 'starting' | 'signed-out' | 'library';
const setState = (state: PageState) => { document.body.dataset.state = state; };
const spinner = () => el('div', { className: 'viewer-spinner', role: 'status', ariaLabel: 'Loading' });
/** One message in the middle of the page, in place of the library. */
function panel(...children: (Node | string)[]) {
  const node = el('div', { className: 'viewer-panel' }, ...children);
  $('main').replaceChildren(node);
  return node;
}
/** Something the viewer cannot get past by itself: what happened in plain words, and the way on. */
function failed(title: string, text: string, error?: unknown) {
  if (error !== undefined) log(title + ': ' + describe(error));
  panel(el('h1', {}, title), el('p', {}, text),
    el('button', { className: 'viewer-button', onclick: () => location.reload() }, 'Try Again'));
}

function check<T extends CKResponse>(response: T): T {
  if (response.hasErrors) {
    const e = response.errors?.[0];
    throw new Error(`${e?.ckErrorCode ?? e?.serverErrorCode ?? 'error'}: ${e?.reason ?? e?.message ?? JSON.stringify(e)}`);
  }
  return response;
}
const describe = (error: any) => error?.ckErrorCode ? `${error.ckErrorCode}: ${error.reason ?? error.message ?? ''}` : String(error?.message ?? error);

function cloudKitLoaded(): Promise<any> {
  if (window.CloudKit) return Promise.resolve(window.CloudKit);
  return new Promise((resolve) => window.addEventListener('cloudkitloaded', () => resolve(window.CloudKit), { once: true }));
}

let db: any;

/**
 * CloudKit JS keeps the session in a cookie of this host and reads the last cookie of that name. A page on a sibling
 * host, such as the render origin with a book's template code, cannot read it, but can set one of the same name for
 * the whole domain. This page uses no domain-wide cookies, so it expires whatever is set for its parent domains.
 */
function dropSharedCookies() {
  const names = new Set(document.cookie.split(';').map((part) => part.trim().split('=')[0]).filter(Boolean));
  const labels = location.hostname.split('.');
  for (let i = 1; i < labels.length - 1; i++) {
    const domain = labels.slice(i).join('.');
    // A cookie's path is part of its identity: every path this page's address lies under, where a cookie it sees can be.
    const segments = location.pathname.split('/').filter(Boolean);
    const paths = ['/', ...segments.map((_, at) => '/' + segments.slice(0, at + 1).join('/'))];
    for (const name of names) for (const path of paths) document.cookie = `${name}=; expires=Thu, 01 Jan 1970 00:00:00 GMT; domain=${domain}; path=${path}`;
  }
}

/** Removes this page's cache of the library, for every user and environment. */
function forgetLibrary() {
  try {
    for (const key of Object.keys(localStorage)) if (key.startsWith('imageflow-viewer/')) localStorage.removeItem(key);
    for (const key of Object.keys(sessionStorage)) if (key.startsWith('imageflow-viewer/')) sessionStorage.removeItem(key);
  } catch { /* storage is not available */ }
}

async function main() {
  if (!apiToken) { failed('The viewer is not set up', 'This build was made without an iCloud API token (viewer/README.md).'); return; }
  panel(spinner(), el('p', {}, 'Connecting to iCloud…'));
  dropSharedCookies();
  const CloudKit = await cloudKitLoaded();
  log(`CloudKit JS loaded, environment ${environment}`);
  // Apple's buttons, in the page's colors.
  const dark = matchMedia('(prefers-color-scheme: dark)').matches;
  CloudKit.configure({ containers: [{ containerIdentifier, environment, apiTokenAuth: { apiToken, persist: true,
    signInButton: { id: 'apple-sign-in-button', theme: dark ? 'white' : 'black' },
    signOutButton: { id: 'apple-sign-out-button', theme: dark ? 'black' : 'white-with-outline' } } }] });
  const container = CloudKit.getDefaultContainer();
  db = container.privateCloudDatabase;
  // Signing out leaves nothing of the books in this browser, in any tab: the render origin's books, and this page's
  // cache of the library (titles, record names, allowed origins).
  container.whenUserSignsOut().then(async () => { releaseCovers(); await bridgeReady.catch(() => {}); await forgetBooks(true); forgetLibrary(); location.reload(); });
  // The render origin starts while Apple answers; neither waits for the other.
  const bridgeReady = startBridge().catch((error) => { throw new BridgeError(error); });
  bridgeReady.catch(() => {});
  let user: any = await timed<any>('setUpAuth', () => container.setUpAuth());
  if (!user) {
    // A session that ended without this page (it lasts two weeks at most) leaves no book behind either. The library's
    // cache stays, so the same user's next visit need not list every record again.
    await bridgeReady;
    await forgetBooks(true);
    setState('signed-out');
    // Apple's button, which CloudKit JS drew, goes into the message.
    panel(el('img', { className: 'viewer-mark', src: markURL, alt: '' }), el('h1', {}, 'Your books, in the browser'),
      el('p', {}, 'Sign in with the Apple Account your Mac syncs ImageFlow books with. The books are read from your iCloud; nothing is stored anywhere else.'),
      $('apple-sign-in-button'));
    user = await container.whenUserSignsIn();
    panel(spinner(), el('p', {}, 'Reading your books…'));
  }
  userRecordName = user.userRecordName;
  await bridgeReady;
  log(`signed in, user record ${userRecordName}`);
  setState('library');
  window.addEventListener('popstate', route);
  const onReturn = () => {
    if (document.visibilityState !== 'visible') return;
    if (performance.now() - lastChecked < 5000) return;
    if (presented) void checkPresentedUpdate();
    else if (!shown) void refreshLibrary();
  };
  document.addEventListener('visibilitychange', onReturn);
  window.addEventListener('pageshow', (event) => { if (event.persisted) onReturn(); });
  await showLibrary();
  route();
}

// ---- Reading the store

/**
 * A zone's change feed without bytes: every record without a token, as the Mac lists a book, or what changed since the
 * token. Deleted records come back by name.
 */
async function zoneChanges(zoneName: string, syncToken?: string) {
  const changed: CKRecord[] = [];
  const deleted: string[] = [];
  let pages = 0;
  for (;;) {
    pages++;
    const response = check(await db.fetchRecordZoneChanges({ zoneID: { zoneName }, syncToken, desiredKeys: ['size'], resultsLimit: 400 }));
    const zone = response.zones[0];
    if (zone?.serverErrorCode) throw Object.assign(new Error(`${zone.serverErrorCode}: ${zone.reason ?? ''}`), { code: zone.serverErrorCode });
    for (const record of zone.records as CKRecord[]) (record.deleted ? deleted.push(record.recordName) : changed.push(record));
    syncToken = zone.syncToken;
    if (!zone.moreComing) return { changed, deleted, token: syncToken, pages };
  }
}

/** Records by name, in batches CloudKit accepts. Records it does not have are left out. */
async function fetchRecords(zoneName: string, names: string[], desiredKeys = ['data', 'asset', 'sha256']): Promise<Map<string, CKRecord>> {
  const found = new Map<string, CKRecord>();
  for (let i = 0; i < names.length; i += 100) {
    const response = await db.fetchRecords(names.slice(i, i + 100).map((recordName) => ({ recordName })), { zoneID: { zoneName }, desiredKeys });
    for (const record of response.records ?? []) if (!record.serverErrorCode) found.set(record.recordName, record);
    for (const error of response.errors ?? []) if (error.ckErrorCode !== 'NOT_FOUND') log(`fetch: ${describe(error)}`);
  }
  return found;
}

const base64Bytes = (base64: string) => Uint8Array.from(atob(base64), (c) => c.charCodeAt(0));
const hex = (buffer: ArrayBuffer) => [...new Uint8Array(buffer)].map((b) => b.toString(16).padStart(2, '0')).join('');
let assetFetches = { ok: 0, failed: 0 };

/** A record's bytes: inline `data`, or its asset through the download URL. Checked against the record's SHA-256. */
async function recordBytes(record: CKRecord): Promise<Uint8Array> {
  let bytes: Uint8Array;
  const data = record.fields?.data?.value;
  const asset = record.fields?.asset?.value;
  if (data) bytes = base64Bytes(data);
  else if (asset?.downloadURL) {
    const url = String(asset.downloadURL).replace('${f}', 'blob');
    try {
      const response = await fetch(url);
      if (!response.ok) throw new Error(`HTTP ${response.status}`);
      bytes = new Uint8Array(await response.arrayBuffer());
      assetFetches.ok++;
    } catch (error) {
      assetFetches.failed++;
      throw new Error(`asset download failed (${describe(error)}), CORS?`);
    }
  } else throw new Error(`record ${record.recordName} has neither data nor asset`);
  const expected = record.fields?.sha256?.value;
  if (expected && hex(await crypto.subtle.digest('SHA-256', bytes as BufferSource)) !== expected) throw new Error(`SHA-256 mismatch for ${record.recordName}`);
  return bytes;
}
const recordJson = async (record: CKRecord) => JSON.parse(new TextDecoder().decode(await recordBytes(record)));
// The pictures of the page on show (covers, the photo grid), released when another page replaces it.
let imageUrls: string[] = [];
const releaseImages = () => { for (const url of imageUrls) URL.revokeObjectURL(url); imageUrls = []; };
const imageUrl = async (record: CKRecord, type = 'image/jpeg') => {
  const url = URL.createObjectURL(new Blob([await recordBytes(record) as BlobPart], { type }));
  imageUrls.push(url);
  return url;
};

// ---- Library

/** `newer`: a newer ImageFlow saved the book, and what this page could show of it would be out of date. */
type Book = { bookId: string; records: number; tips: Header[]; newer: boolean };
let userRecordName = '';
// The number changes with the versions of the sync format that are read: a cache of before has left out commits it did not know.
const cacheKey = (bookId: string) => `imageflow-viewer/3/${environment}/${userRecordName}/${bookId}`;
const loadCache = (bookId: string): BookCache | undefined => { try { return JSON.parse(localStorage.getItem(cacheKey(bookId)) ?? 'null') ?? undefined; } catch { return undefined; } };
const saveCache = (bookId: string, cache: BookCache) => { try { localStorage.setItem(cacheKey(bookId), JSON.stringify(cache)); } catch (error) { log(`cache not saved: ${describe(error)}`); } };
const isCommit = (name: string) => /^snapshots\/[^/]+\.json$/.test(name);

async function readBook(bookId: string): Promise<Book> {
  const id = bookId.slice(0, 8);
  let cache = loadCache(bookId);
  if (cache && !Array.isArray(cache.names)) cache = undefined; // an earlier build's cache, which only counted
  let feed;
  try { feed = await timed(`${cache ? 'changes of' : 'list'} ${id}`, () => zoneChanges(bookId, cache?.token)); }
  catch (error: any) {
    if (!cache) throw error;
    log(`${id}: change token refused (${describe(error)}), listing again`);
    cache = undefined;
    feed = await timed(`list ${id}`, () => zoneChanges(bookId));
  }
  const commits = feed.changed.map((record) => record.recordName).filter(isCommit);
  const fetched = commits.length ? await timed(`${commits.length} new commit headers of ${id}`, () => fetchRecords(bookId, commits)) : new Map<string, CKRecord>();
  const parsedCommits = new Map<string, Header>();
  let complete = true, newer = false;
  for (const name of commits) {
    const record = fetched.get(name);
    if (!record) { complete = false; log(`${id}: commit ${name} missing from fetch; keeping previous change token`); continue; }
    try {
      const header = readHeader(await recordJson(record));
      // The token stays, so that the page finds the commit again once it can read it.
      if (header === 'newer') { newer = true; complete = false; log(`${id}: commit ${name} is a newer ImageFlow's`); }
      else if (header) parsedCommits.set(name, header);
      // A damaged one never resolves on retry: log and still advance the change token.
      else log(`${id}: commit ${name} is damaged`);
    } catch (error) {
      complete = false;
      log(`${id}: commit ${name} failed (${describe(error)})`);
    }
  }
  const merged = mergeBookCache(
    cache,
    { changed: feed.changed.map((record) => record.recordName), deleted: feed.deleted, token: feed.token },
    parsedCommits,
    complete,
  );
  log(`${id}: ${feed.changed.length} changed and ${feed.deleted.length} deleted records in ${feed.pages} pages, ${merged.records} records${complete ? '' : ' (incomplete)'}`);
  if (merged.cache) saveCache(bookId, merged.cache);
  return { bookId, records: merged.records, tips: merged.tips, newer: newer || merged.tips.some(isNewer) };
}

// The books listed, and the book the address names: `#book/<id>`, so a book can be reloaded, linked and left with Back.
let library: Book[] = [];
// Whether every book was read. A book iCloud did not answer for keeps its address, so Try Again or a reload opens it.
let libraryComplete = false;
let lastChecked = 0;
let refreshing: Promise<void> | undefined;
let refreshButton: HTMLButtonElement | undefined;
// Cover thumbnail blob URLs, keyed by `${bookId}:${coverDigest}`, reused across refreshes so covers don't flash.
const coverUrls = new Map<string, string>();
const releaseCovers = (keep?: Set<string>) => {
  for (const [key, url] of coverUrls) {
    if (keep?.has(key)) continue;
    URL.revokeObjectURL(url);
    coverUrls.delete(key);
  }
};
const addressBook = () => /^#book\/([0-9a-fA-F-]{36})$/.exec(location.hash)?.[1];
// Whether the address of the book on screen was added by opening it here; then closing it goes back to the library's.
let openedHere = false;
let shown: string | undefined;
function route() {
  const id = addressBook();
  const book = id ? library.find((entry) => entry.bookId === id) : undefined;
  if (book) { if (shown !== book.bookId) void (debug && new URLSearchParams(location.search).has('grid') ? showBook(book) : presentBook(book)); }
  else {
    if (id && libraryComplete) history.replaceState(null, '', location.pathname + location.search);
    if (shown) closeBook();
  }
}
function openBook(book: Book) {
  history.pushState(null, '', '#book/' + book.bookId);
  openedHere = true;
  route();
}
function leaveBook() {
  if (openedHere) { openedHere = false; history.back(); return; }
  history.replaceState(null, '', location.pathname + location.search);
  route();
}

const day = new Intl.DateTimeFormat(undefined, { dateStyle: 'medium' });
const sortLibrary = (books: Book[]) => books.sort((a, b) => b.tips.at(-1)!.createdAt.localeCompare(a.tips.at(-1)!.createdAt));

function renderLibraryCards(grid: HTMLElement) {
  const keep = new Set<string>();
  const cards = library.map((book) => {
    const tip = book.tips.at(-1)!;
    const coverKey = tip.coverDigest ? `${book.bookId}:${tip.coverDigest}` : undefined;
    const cachedSrc = coverKey ? coverUrls.get(coverKey) : undefined;
    if (coverKey) keep.add(coverKey);
    const cover = el('div', { className: 'vw-book-cover' },
      cachedSrc ? el('img', { src: cachedSrc, alt: '' }) : el('div', { className: 'vw-book-blank' }));
    if (tip.coverDigest && coverKey && !cachedSrc) {
      const name = `covers/${tip.coverDigest}.jpg`;
      fetchRecords(book.bookId, [name]).then(async (found) => {
        const record = found.get(name);
        if (!record) return undefined;
        const url = URL.createObjectURL(new Blob([await recordBytes(record) as BlobPart], { type: 'image/jpeg' }));
        const prev = coverUrls.get(coverKey);
        if (prev) URL.revokeObjectURL(prev);
        coverUrls.set(coverKey, url);
        return url;
      }).then((src) => { if (src && cover.isConnected) cover.replaceChildren(el('img', { src, alt: '' })); })
        .catch((error) => log(`cover of ${book.bookId.slice(0, 8)}: ${describe(error)}`));
    }
    return el('button', { className: 'vw-book-card', onclick: () => openBook(book) }, cover,
      el('div', {}, el('div', { className: 'vw-book-title' }, tip.title || 'Untitled'),
        el('div', { className: 'vw-book-meta' }, day.format(new Date(tip.createdAt)) + (book.tips.length > 1 ? ` · ${book.tips.length} versions` : ''))));
  });
  releaseCovers(keep);
  grid.replaceChildren(...cards);
}

function updateBookInLibrary(updated: Book) {
  const without = library.filter((entry) => entry.bookId !== updated.bookId);
  library = updated.tips.length ? sortLibrary([...without, updated]) : without;
  const grid = $('main').querySelector<HTMLElement>('.vw-book-grid');
  if (grid) renderLibraryCards(grid);
}

async function listBookZones(): Promise<string[]> {
  const zones = check(await timed<any>('fetchAllRecordZones', () => db.fetchAllRecordZones()));
  const bookIds: string[] = zones.zones.map((zone: any) => zone.zoneID.zoneName as string).filter((name: string) => uuid.test(name));
  log(`${zones.zones.length} zones, ${bookIds.length} books`);
  return bookIds;
}

async function loadBooks(bookIds: string[], fallback?: ReadonlyMap<string, Book>): Promise<{ books: Book[]; complete: boolean }> {
  lastChecked = performance.now();
  const t = performance.now();
  let complete = true;
  const results: (Book | undefined)[] = await Promise.all(bookIds.map(async (bookId: string) => {
    try { return await readBook(bookId); }
    catch (error) {
      complete = false;
      log(`${bookId}: ${describe(error)}`);
      return fallback?.get(bookId);
    }
  }));
  log(`library read in ${Math.round(performance.now() - t)} ms`);
  return {
    complete,
    books: sortLibrary(results.filter((book): book is Book => !!book?.tips.length)),
  };
}

function libraryHeader() {
  refreshButton = el('button', {
    type: 'button', className: 'viewer-button secondary viewer-refresh',
    onclick: () => void refreshLibrary(),
  }, 'Refresh');
  return el('div', { className: 'vw-library-head' }, el('h1', {}, 'Books'), refreshButton);
}

async function refreshLibrary() {
  if (refreshing) return refreshing;
  const setBusy = (busy: boolean) => {
    if (!refreshButton) return;
    refreshButton.disabled = busy;
    refreshButton.textContent = busy ? 'Checking…' : 'Refresh';
  };
  setBusy(true);
  refreshing = (async () => {
    try {
      const previous = new Map(library.map((entry) => [entry.bookId, entry]));
      const bookIds = await listBookZones();
      const { books, complete } = await loadBooks(bookIds, previous);
      libraryComplete = complete;
      if (books.length || complete) library = books;
      const grid = $('main').querySelector<HTMLElement>('.vw-book-grid');
      if (library.length) {
        if (grid) renderLibraryCards(grid);
        else if (!shown) {
          const freshGrid = el('div', { className: 'vw-book-grid' });
          $('main').replaceChildren(libraryHeader(), freshGrid);
          renderLibraryCards(freshGrid);
        }
      } else if (complete && !shown) {
        releaseCovers();
        panel(el('img', { className: 'viewer-mark', src: markURL, alt: '' }), el('h1', {}, 'No books yet'),
          el('p', {}, 'Books appear here once they sync to iCloud. In ImageFlow on your Mac, open a book and choose Start Syncing.'));
      }
    } catch (error) {
      log('refresh library: ' + describe(error));
    } finally {
      setBusy(false);
      refreshing = undefined;
    }
  })();
  return refreshing;
}

async function showLibrary() {
  releaseImages();
  document.title = 'ImageFlow';
  const bookIds = await listBookZones();
  const grid = el('div', { className: 'vw-book-grid' });
  // Without this browser's cache of a book, all its records are listed: a quarter of a minute for a large one.
  const first = bookIds.some((bookId) => !loadCache(bookId));
  for (let i = 0; i < Math.min(bookIds.length, 12); i++) {
    grid.append(el('div', { className: 'vw-book-card loading' }, el('div', { className: 'vw-book-cover' }, el('div', { className: 'vw-book-blank' })), el('div', { className: 'vw-book-title' })));
  }
  $('main').replaceChildren(libraryHeader(),
    el('p', { className: 'viewer-note', hidden: !first || !bookIds.length }, 'Reading your books for the first time in this browser. This can take up to half a minute; later visits are quick.'), grid);
  const { books, complete } = await loadBooks(bookIds);
  libraryComplete = complete;
  library = books;
  if (!library.length) {
    releaseCovers();
    if (!libraryComplete) failed('Your books could not be read', 'iCloud did not answer for them. Check the connection and try again.');
    else panel(el('img', { className: 'viewer-mark', src: markURL, alt: '' }), el('h1', {}, 'No books yet'),
      el('p', {}, 'Books appear here once they sync to iCloud. In ImageFlow on your Mac, open a book and choose Start Syncing.'));
    return;
  }
  renderLibraryCards(grid);
  $('main').querySelector('.viewer-note')?.remove();
}

// ---- One book

async function showBook(book: Book) {
  exitBookView();
  const tip = book.tips.at(-1)!;
  const photos = el('div', { className: 'photos' });
  const status = log;
  shown = book.bookId;
  releaseImages();
  $('main').replaceChildren(el('p', {}, el('button', { className: 'viewer-button secondary', onclick: () => leaveBook() }, 'All Books')), el('h1', {}, tip.title || 'Untitled'), photos);
  status('Reading the book…');
  const name = `content/${tip.stateDigest}`;
  const record = (await timed('state blob', () => fetchRecords(book.bookId, [name]))).get(name);
  if (!record) { status('The state of this book has not arrived yet.'); return; }
  const raw = await recordJson(record);
  const state = book.newer ? undefined : readState(raw, log);
  if (!state) { status(newerReason); return; }
  const facts = Object.entries(state.assetsMeta?.assets ?? {});
  log(`state: ${Object.keys(state.photos ?? {}).length} photos, ${facts.length} facts, ${Object.keys(state.proxies ?? {}).length} previews, ${Object.keys(state.content ?? {}).length} content files`);

  const wanted = facts.flatMap(([, fact]) => {
    const proxy = state.proxies?.[fact.digest];
    return proxy ? [{ name: `proxies/${fact.digest}-preview-v1${proxy.ext}`, type: proxy.ext === '.png' ? 'image/png' : 'image/jpeg' }] : [];
  });
  const slots = new Map(wanted.map((photo) => { const img = el('img', { alt: '' }); photos.append(img); return [photo.name, img]; }));
  status(`${wanted.length} previews.`);
  assetFetches = { ok: 0, failed: 0 };
  let inline = 0;
  const t = performance.now();
  // Batches of 20, `parallel` of them in flight: the batch size and parallelism are the knobs the spike measured (spikes/cloudkit-web).
  const parallel = Number(new URLSearchParams(location.search).get('parallel') ?? 6);
  const batches = Array.from({ length: Math.ceil(wanted.length / 20) }, (_, i) => wanted.slice(i * 20, i * 20 + 20));
  let next = 0;
  await Promise.all(Array.from({ length: parallel }, async () => {
    while (next < batches.length) {
      const batch = batches[next++];
      const found = await fetchRecords(book.bookId, batch.map((photo) => photo.name));
      await Promise.all(batch.map(async (photo) => {
        const preview = found.get(photo.name);
        if (!preview) return;
        if (preview.fields?.data) inline++;
        try { slots.get(photo.name)!.src = await imageUrl(preview, photo.type); }
        catch (error) { log(`${photo.name.slice(0, 20)}…: ${describe(error)}`); }
      }));
    }
  }));
  log(`(${parallel} batches of 20 in flight)`);
  log(`${wanted.length} previews in ${Math.round(performance.now() - t)} ms: ${inline} inline, ${assetFetches.ok} assets downloaded, ${assetFetches.failed} assets failed`);
  status(`${wanted.length} previews.`);
}

// ---- Presenting a book with the app's renderer, on the render origin (ADR 0006)

let bridge: HTMLIFrameElement | undefined;
const photoStats = { count: 0, bytes: 0 };
// The bridge's replies that a book is stored, by book; and the book on screen, whose previews alone the bridge may ask for.
const stored = new Map<string, { resolve: () => void; reject: (error: Error) => void }>();
let presented: { id: string; bookId: string; digest: string; revealed: boolean; records: Record<string, PreviewRecord> } | undefined;
let networkNotice: HTMLElement | undefined;
let updateNotice: HTMLElement | undefined;
let dismissedDigest: string | undefined;
let checkingPresented = false;

/**
 * The render origin's bridge (bridge.ts): a hidden frame that registers the render origin's service worker and stores
 * what this page sends it. It asks this page for previews, the one thing only the CloudKit session can fetch.
 */
/** The render origin did not start: not a failure of iCloud, so the message must not send the user there. */
class BridgeError extends Error { constructor(cause: unknown) { super(describe(cause), { cause }); } }
async function startBridge() {
  window.addEventListener('message', async (event) => {
    if (event.origin !== renderAt || event.source !== bridge?.contentWindow) return;
    const message = event.data;
    if (message?.type === 'book-stored') { stored.get(message.id)?.resolve(); stored.delete(message.id); }
    // The render origin could not keep the book, for example with its storage full.
    if (message?.type === 'book-failed') { stored.get(message.id)?.reject(new Error('The browser could not store the book: ' + String(message.message).slice(0, 200))); stored.delete(message.id); }
    if (message?.type !== 'photo') return;
    // The render origin runs template code, so it names a photo of the book on screen, never a record: anything else
    // it could ask for (another book, a content blob) gets nothing.
    const book = presented;
    const preview = book && book.id === message.book && typeof message.photo === 'string' && Object.hasOwn(book.records, message.photo)
      ? book.records[message.photo] : undefined;
    let bytes: Uint8Array | undefined;
    if (preview) try {
      const record = (await fetchRecords(preview.zone, [preview.name])).get(preview.name);
      if (record) bytes = await recordBytes(record);
    } catch (error) { log(`preview ${preview.name.slice(8, 20)}…: ${describe(error)}`); }
    else log(`refused a preview request for ${String(message.book).slice(0, 13)}/${String(message.photo).slice(0, 12)}: not a photo of the book on screen`);
    if (bytes) { photoStats.count++; photoStats.bytes += bytes.length; }
    const buffer = bytes?.slice().buffer;
    bridge?.contentWindow?.postMessage({ type: 'photo-bytes', request: message.request, bytes: buffer }, renderAt, buffer ? [buffer] : []);
  });
  const t = performance.now();
  // The bridge says when its service worker is ready, or why it is not (a browser or a private window without service
  // workers). A bridge that never loads says nothing, so the wait ends by itself.
  await new Promise<void>((resolve, reject) => {
    const settle = (error?: Error) => { window.removeEventListener('message', ready); clearTimeout(timeout); if (error) reject(error); else resolve(); };
    const ready = (event: MessageEvent) => {
      if (event.origin !== renderAt || event.source !== bridge?.contentWindow) return;
      if (event.data?.type === 'bridge-ready') settle();
      if (event.data?.type === 'bridge-failed') settle(new Error('This browser cannot show books here: ' + String(event.data.message).slice(0, 200)));
    };
    const timeout = setTimeout(() => settle(new Error('The page that draws books did not load.')), 30_000);
    window.addEventListener('message', ready);
    bridge = el('iframe', { src: renderAt + '/bridge.html', title: 'Render bridge', hidden: true });
    document.body.append(bridge);
  });
  log(`render origin ${renderAt} ready in ${Math.round(performance.now() - t)} ms`);
}

/**
 * Has the render origin delete the book this tab presented (bridge.ts), or with `all` every tab's books. The bridge
 * confirms; a bridge that does not answer is not waited for long.
 */
let forgets = 0;
function forgetBooks(all = false) {
  const frame = bridge?.contentWindow;
  if (!frame) return Promise.resolve();
  const request = ++forgets;
  return new Promise<void>((resolve) => {
    const done = (event?: MessageEvent) => {
      if (event && (event.origin !== renderAt || event.source !== frame || event.data?.type !== 'forgotten' || event.data.request !== request)) return;
      window.removeEventListener('message', done); clearTimeout(timeout); resolve();
    };
    const timeout = setTimeout(() => done(), 3000);
    window.addEventListener('message', done);
    frame.postMessage({ type: 'forget', request, all }, renderAt);
  });
}

/** Every record's bytes, a few batches at once. */
async function recordsBytes(zone: string, names: string[]) {
  const found = new Map<string, Uint8Array>();
  const batches = Array.from({ length: Math.ceil(names.length / 50) }, (_, i) => names.slice(i * 50, i * 50 + 50));
  await Promise.all(batches.map(async (batch) => {
    for (const record of (await fetchRecords(zone, batch)).values()) found.set(record.recordName, await recordBytes(record));
  }));
  return found;
}

// The network origins the viewer allowed a book's template to reach, by book: asked as the app asks (ADR 0006).
const networkKey = (bookId: string) => `imageflow-viewer/network/${userRecordName}/${bookId}`;
const allowedNetwork = (bookId: string): string[] => { try { return JSON.parse(localStorage.getItem(networkKey(bookId)) ?? '[]'); } catch { return []; } };

let presentation: Root | undefined;
let stopListening: (() => void) | undefined;
// What the viewer puts over the page for a book: the message while it opens, the presentation, its controls.
let overlay: HTMLElement[] = [];
const clearOverlay = () => { for (const node of overlay) node.remove(); overlay = []; };
// Each call to presentBook; one that a later call replaced stops at its next step.
let presenting = 0;
// Library scroll position while the book view is active and the library view is hidden.
let libraryScrollY = 0;
let presentingView = false;
function enterBookView() {
  if (presentingView) return;
  libraryScrollY = window.scrollY;
  presentingView = true;
  document.documentElement.dataset.presenting = '';
  window.scrollTo(0, 0);
}
function exitBookView() {
  if (!presentingView) return;
  presentingView = false;
  delete document.documentElement.dataset.presenting;
  window.scrollTo(0, libraryScrollY);
}

const icons = {
  close: '<svg viewBox="0 0 18 18" aria-hidden="true"><path d="M4 4l10 10M14 4L4 14"/></svg>',
  overview: '<svg viewBox="0 0 18 18" aria-hidden="true"><rect x="2.5" y="2.5" width="5" height="5" rx="1"/><rect x="10.5" y="2.5" width="5" height="5" rx="1"/><rect x="2.5" y="10.5" width="5" height="5" rx="1"/><rect x="10.5" y="10.5" width="5" height="5" rx="1"/></svg>',
  help: '<svg viewBox="0 0 18 18" aria-hidden="true"><path d="M6.6 6.6a2.5 2.5 0 1 1 3.6 2.3c-.8.5-1.2 1-1.2 1.9"/><path d="M9 13.6v.1"/></svg>',
};
/**
 * The title bar above a presented book. The presentation is the app's, made for a keyboard: Escape ends it, G shows all
 * spreads, ? the shortcuts. A phone has none of these keys, so the bar presses them, and tapping the bar in overview
 * scrolls the grid back to the top.
 */
const iconButton = (label: string, icon: string, onclick: () => void) => {
  const node = el('button', { type: 'button', title: label, ariaLabel: label, onclick });
  node.innerHTML = icon;
  return node;
};
const presentBarHeight = 44;
function presentationBar(title: string, onScrollTop: () => void) {
  const press = (key: string) => () => window.dispatchEvent(new KeyboardEvent('keydown', { key }));
  const closeButton = iconButton('Close', icons.close, () => leaveBook());
  const overviewButton = iconButton('All Spreads', icons.overview, press('g'));
  const helpButton = iconButton('Keyboard Shortcuts', icons.help, press('?'));
  overviewButton.setAttribute('aria-pressed', 'false');
  helpButton.setAttribute('aria-pressed', 'false');
  let inOverview = false;
  const titleHeading = el('span', { className: 'present-bar-title' }, title);
  const titleButton = el('button', {
    type: 'button',
    className: 'present-bar-title',
    title: 'Scroll to top',
    ariaLabel: `${title} — scroll to top`,
    onclick: () => onScrollTop(),
  }, title);
  const titleSlot = el('div', { className: 'present-bar-center' }, titleHeading);
  const bar = el('header', {
    className: 'present-bar',
    onclick: (event) => {
      if (!inOverview || (event.target as HTMLElement).closest('.present-bar-side, .present-bar-title')) return;
      onScrollTop();
    },
  },
    el('div', { className: 'present-bar-side' }, closeButton),
    titleSlot,
    el('div', { className: 'present-bar-side present-bar-actions' }, overviewButton, helpButton));
  const setView = ({ overview, help }: { overview: boolean; help: boolean }) => {
    inOverview = overview;
    bar.classList.toggle('present-bar-overview', overview);
    overviewButton.setAttribute('aria-pressed', String(overview));
    helpButton.setAttribute('aria-pressed', String(help));
    const wanted = overview ? titleButton : titleHeading;
    if (titleSlot.firstChild !== wanted) titleSlot.replaceChildren(wanted);
  };
  // Shown while the pointer moves or a key is pressed, as the presentation's own page indicator.
  let timer: ReturnType<typeof setTimeout> | undefined;
  const wake = () => { bar.classList.remove('idle'); clearTimeout(timer); timer = setTimeout(() => bar.classList.add('idle'), 2500); };
  window.addEventListener('pointermove', wake); window.addEventListener('keydown', wake, true);
  wake();
  return {
    node: bar,
    setView,
    stop: () => { clearTimeout(timer); window.removeEventListener('pointermove', wake); window.removeEventListener('keydown', wake, true); },
  };
}

/** Ends the presentation and restores the library view. */
function closeBook() {
  presenting++;
  presentation?.unmount(); presentation = undefined; stopListening?.(); stopListening = undefined;
  // The closed book's previews are no longer the bridge's to ask for.
  if (presented) log(`presentation closed: ${photoStats.count} previews fetched (${(photoStats.bytes / 1e6).toFixed(1)} MB)`);
  presented = undefined; shown = undefined; networkNotice = undefined; updateNotice = undefined; dismissedDigest = undefined;
  clearOverlay();
  exitBookView();
  void forgetBooks();
  document.title = 'ImageFlow';
  // The photo grid of ?debug&grid replaced the library; otherwise quietly refresh the visible library in place.
  if (!$('main').querySelector('.vw-book-grid')) void showLibrary();
  else void refreshLibrary();
}

async function checkPresentedUpdate() {
  const active = presented;
  if (!active?.revealed || checkingPresented) return;
  checkingPresented = true;
  lastChecked = performance.now();
  try {
    const fresh = await readBook(active.bookId);
    updateBookInLibrary(fresh);
    const tip = fresh.tips.at(-1);
    if (!tip || presented?.id !== active.id || tip.stateDigest === active.digest || tip.stateDigest === dismissedDigest) return;
    // A book that is opening again (for example after Allow) finishes that transition before offering another reload.
    if (!updateNotice || !presented?.revealed) return;
    if (networkNotice) networkNotice.hidden = true;
    updateNotice.replaceChildren(
      el('p', {}, 'This book was updated in iCloud.'),
      el('button', { className: 'viewer-button', onclick: () => void presentBook(fresh, { skipCheck: true }) }, 'Reload'),
      el('button', { className: 'viewer-button secondary', onclick: () => { dismissedDigest = tip.stateDigest; if (updateNotice) updateNotice.hidden = true; } }, 'Later'));
    updateNotice.hidden = false;
  } catch (error) {
    log('check update: ' + describe(error));
  } finally {
    checkingPresented = false;
  }
}

async function presentBook(book: Book, options: { skipCheck?: boolean } = {}) {
  let activeBook = book;
  let tip = activeBook.tips.at(-1)!;
  let title = tip.title || 'Untitled';
  const current = ++presenting;
  const replaced = () => current !== presenting;
  presentation?.unmount(); presentation = undefined; stopListening?.(); stopListening = undefined;
  presented = undefined; networkNotice = undefined; updateNotice = undefined; dismissedDigest = undefined;
  clearOverlay();
  enterBookView();
  shown = book.bookId;
  document.title = title + ' – ImageFlow';
  // A slow book can be left before the presentation, which has its own Close and Escape, is there.
  const waitTitle = el('p');
  const waitBarTitle = el('span', { className: 'present-bar-title' });
  const waitBar = () => el('header', { className: 'present-bar' },
    el('div', { className: 'present-bar-side' }, iconButton('Close', icons.close, () => leaveBook())),
    el('div', { className: 'present-bar-center' }, waitBarTitle),
    el('div', { className: 'present-bar-side present-bar-actions' }));
  const wait = el('div', { className: 'present-wait' });
  const onEscape = (event: KeyboardEvent) => {
    if (replaced()) { window.removeEventListener('keydown', onEscape); return; }
    if (wait.isConnected && event.key === 'Escape') leaveBook();
  };
  const showOpening = () => {
    waitTitle.textContent = `Opening “${title}”…`;
    waitBarTitle.textContent = title;
    wait.replaceChildren(spinner(), waitTitle, waitBar());
    document.body.append(wait);
    overlay.push(wait);
    // Adding the same listener twice is a no-op; after a reveal this arms Escape again for the next opening screen.
    window.addEventListener('keydown', onEscape);
  };
  showOpening();
  const t = performance.now();
  try {
    if (!options.skipCheck) {
      try {
        lastChecked = performance.now();
        const fresh = await readBook(book.bookId);
        if (replaced()) return;
        updateBookInLibrary(fresh);
        if (!fresh.tips.length) {
          throw Object.assign(new Error('deleted'), { reason: 'This book is no longer synced in iCloud.' });
        }
        activeBook = fresh;
        tip = fresh.tips.at(-1)!;
        title = tip.title || 'Untitled';
        document.title = title + ' – ImageFlow';
        waitTitle.textContent = `Opening “${title}”…`;
        waitBarTitle.textContent = title;
      } catch (error) {
        if ((error as { reason?: string })?.reason) throw error;
        log('check before open: ' + describe(error));
      }
    }
    if (activeBook.newer) throw Object.assign(new Error('newer'), { reason: newerReason });
    const name = `content/${tip.stateDigest}`;
    const record = (await timed('state blob', () => fetchRecords(activeBook.bookId, [name]))).get(name);
    if (!record) throw Object.assign(new Error('not uploaded'), { reason: 'This book has not finished uploading from your Mac yet. Open it in ImageFlow and let it sync.' });
    const raw = await recordJson(record);
    if (replaced()) return;
    const state = readState(raw, log);
    if (!state) throw Object.assign(new Error('newer'), { reason: newerReason });
    let compiled: CompiledBook | undefined = await compileBook(
      activeBook.bookId, state, { bytes: recordsBytes, log }, tip.stateDigest.slice(0, 12),
    );
    if (replaced()) { compiled = undefined; return; }

    const showOpenError = (error: unknown) => {
      if (replaced()) return;
      log('present: ' + describe(error));
      const reason = (error as { reason?: string })?.reason ?? 'Something went wrong while reading it from iCloud. Check the connection and try again.';
      presentation?.unmount(); presentation = undefined; stopListening?.(); stopListening = undefined;
      presented = undefined; networkNotice = undefined; updateNotice = undefined;
      clearOverlay();
      waitBarTitle.textContent = title;
      wait.replaceChildren(waitBar(), el('p', {}, `“${title}” could not be opened`), el('p', { className: 'detail' }, reason),
        el('button', { className: 'viewer-button secondary', onclick: () => leaveBook() }, 'Back to Books'));
      document.body.append(wait);
      overlay.push(wait);
    };

    async function mount(allowed: string[], canKeepCompiled: boolean) {
      if (!compiled || replaced()) return;
      const { summary, entries, transfer, records } = packageBook(compiled, allowed);
      if (!canKeepCompiled) compiled = undefined;
      // Tear down any previous presentation before the bridge clears its /render/ entries in Cache Storage.
      if (presentation) {
        presentation.unmount(); presentation = undefined; stopListening?.(); stopListening = undefined;
        presented = undefined; networkNotice = undefined; updateNotice = undefined;
        clearOverlay();
        showOpening();
      }
      const sent = new Promise<void>((resolve, reject) => stored.set(summary.id, { resolve, reject }));
      bridge!.contentWindow!.postMessage({ type: 'book', id: summary.id, entries }, renderAt, transfer);
      await sent;
      if (replaced()) return;
      presented = { id: summary.id, bookId: activeBook.bookId, digest: tip.stateDigest, revealed: false, records };
      log(`book ready to present in ${Math.round(performance.now() - t)} ms` + (allowed.length ? `, may reach ${allowed.join(' ')}` : ''));
      const host = el('div');
      const notice = el('div', { className: 'network-notice', hidden: true });
      const freshNotice = el('div', { className: 'network-notice update-notice', hidden: true });
      networkNotice = notice;
      updateNotice = freshNotice;
      const controls = presentationBar(title, () => {
        const scroller = host.querySelector<HTMLElement>('.presentation-overview .presentation-stage');
        scroller?.scrollTo({ top: 0, behavior: matchMedia('(prefers-reduced-motion: reduce)').matches ? 'auto' : 'smooth' });
      });
      controls.node.hidden = true;
      document.body.append(host, controls.node, notice, freshNotice);
      overlay.push(host, controls.node, notice, freshNotice);
      // Keep "Opening…" over the mounted presentation until its first frame is ready (or its error can be shown).
      // The overlay covers the presentation without hiding or unmounting its frames.
      const reveal = () => {
        if (replaced()) return;
        if (presented?.id === summary.id) presented.revealed = true;
        wait.remove();
        overlay = overlay.filter((node) => node !== wait);
        window.removeEventListener('keydown', onEscape);
        controls.node.hidden = false;
      };
      // A frame reports the origins its template declares (TemplateInfo.network): those not allowed yet are asked about.
      const onStatus = (event: MessageEvent) => {
        const reported: unknown = event.origin === renderAt && event.data?.state === 'ready' ? event.data.template?.network : undefined;
        if (event.origin === renderAt && event.data?.state === 'ready' && !Array.isArray(reported)) {
          compiled = undefined;
          return;
        }
        if (!Array.isArray(reported)) return;
        // The frame runs template code: what it reports goes into a Content Security Policy only as plain https origins.
        const declared = [...new Set(reported.filter(isNetworkOrigin))];
        if (declared.length < reported.length) log(`ignored network origins that are not https origins: ${reported.filter((origin) => !isNetworkOrigin(origin)).map(String).join(' ').slice(0, 200)}`);
        const pending = declared.filter((origin) => !allowed.includes(origin));
        if (!pending.length) { compiled = undefined; return; }
        if (!notice.hidden || sessionStorage.getItem(networkKey(activeBook.bookId) + '/not-now')) {
          if (sessionStorage.getItem(networkKey(activeBook.bookId) + '/not-now')) compiled = undefined;
          return;
        }
        const sites = pending.map((origin) => new URL(origin).host);
        const allowButton = el('button', {
          className: 'viewer-button',
          onclick: () => {
            if (allowButton.disabled) return;
            allowButton.disabled = true;
            notice.hidden = true;
            const nextAllowed = [...allowed, ...pending];
            localStorage.setItem(networkKey(activeBook.bookId), JSON.stringify(nextAllowed));
            if (compiled) void mount(nextAllowed, false).catch(showOpenError);
            else void presentBook(activeBook, { skipCheck: true });
          },
        }, 'Allow');
        notice.replaceChildren(
          el('p', {}, `This book loads pictures, such as maps, from ${new Intl.ListFormat(undefined, { type: 'conjunction' }).format(sites)}. They stay empty until you allow it.`),
          allowButton,
          el('button', {
            className: 'viewer-button secondary',
            onclick: () => { sessionStorage.setItem(networkKey(activeBook.bookId) + '/not-now', '1'); notice.hidden = true; compiled = undefined; },
          }, 'Not Now'));
        notice.hidden = false;
        log(`template declares ${declared.join(' ')}; asking to allow ${pending.join(' ')}`);
      };
      window.addEventListener('message', onStatus);
      const hoverQuery = matchMedia('(hover: hover)');
      photoStats.count = 0; photoStats.bytes = 0;
      presentation = createRoot(host);
      const renderPresentation = () => presentation?.render(createElement(Presentation, {
        summary, start: '', close: () => leaveBook(), onLoadingDone: reveal, onViewChange: controls.setView,
        overviewTop: hoverQuery.matches ? presentBarHeight : 0,
      }));
      hoverQuery.addEventListener('change', renderPresentation);
      stopListening = () => {
        window.removeEventListener('message', onStatus);
        hoverQuery.removeEventListener('change', renderPresentation);
        controls.stop();
        compiled = undefined;
      };
      renderPresentation();
    }

    await mount(allowedNetwork(activeBook.bookId), true);
  } catch (error) {
    if (replaced()) return;
    log('present: ' + describe(error));
    const reason = (error as { reason?: string })?.reason ?? 'Something went wrong while reading it from iCloud. Check the connection and try again.';
    waitBarTitle.textContent = title;
    wait.replaceChildren(waitBar(), el('p', {}, `“${title}” could not be opened`), el('p', { className: 'detail' }, reason),
      el('button', { className: 'viewer-button secondary', onclick: () => leaveBook() }, 'Back to Books'));
  }
}

main().catch((error) => error instanceof BridgeError
  ? failed('Books cannot be shown in this browser', 'The viewer draws a book on a second page that needs service workers and storage. Private windows and some content blockers turn these off. Try a normal window.', error)
  : failed('ImageFlow could not connect to iCloud', 'Check the connection and try again. If you use Advanced Data Protection, web access to iCloud data has to be turned on in your Apple Account settings.', error));
