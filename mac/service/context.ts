// What the document service holds once per process, however many books it serves (backend.ts opens each book): where
// machine-local state is (under the desktop app's userData folder, as desktop/main.ts configures it), the source
// providers and the Lightroom bridge, the panel surfaces this app lacks, the turn to decode a photo and, where the app
// has no pages for template code, the browsers that stand in (pages.ts).
//
// The desktop modules behind most of these keep them in module variables, so a process has one context at a time, and
// its userData folder is the process's. After the context closes, another may name another folder; only a write that
// outlived its book's close keeps the process on the old one until it ends.
import { randomUUID } from 'node:crypto';
import { realpathSync } from 'node:fs';
import { homedir } from 'node:os';
import { basename, dirname, join, resolve } from 'node:path';
import { registerProvider, replaceFileProvider } from '../../desktop/providers';
import type { LinkedLocator, PackageLocator } from '../../src/source-locator';
import { lightroomProvider } from '../../desktop/providers/lightroom';
import { photosProvider } from '../../desktop/providers/photos';
import type { PhotosPort } from '../../desktop/providers/photos';
import type { HandedPictures } from './handed-pictures';
import { LightroomBridge } from '../../desktop/lightroom/bridge';
import { photosLibrary } from '../../desktop/photos-library';
import type { PhotoPriority } from '../../desktop/photos';
import { setHostWithout } from '../../desktop/host-surfaces';
import { configurePersistence } from '../../desktop/persistence';
import { configureSourceAccess } from '../../desktop/source-access';
import { configureProxyStore } from '../../desktop/proxy-store';
import type { PageHost } from './pages';

export const errorMessage = (error: unknown) => error instanceof Error ? error.message : String(error);

/** The desktop app's userData folder: app.getPath('userData') for the product name ImageFlow, which the released app
 *  and a development run of Electron share (scripts/stage-desktop.mjs writes the name into both). */
function electronUserData() {
  return join(homedir(), 'Library', 'Application Support', 'ImageFlow');
}

// One name for a folder, through whatever links lead to it, also while it does not exist yet.
function canonicalFolder(path: string): string {
  const absolute = resolve(path);
  try { return realpathSync.native(absolute); }
  catch {
    const parent = dirname(absolute);
    return parent === absolute ? absolute : join(canonicalFolder(parent), basename(absolute));
  }
}

// A real book (IMAGEFLOW_BOOK, IMAGEFLOW_EDIT) may hold Lightroom or Apple Photos pictures, which a book cannot load without their
// providers, and the import commands (backend.ts) can add either to any book — so the providers register for the starter
// too. Lightroom Classic connects through the same loopback bridge the Electron app starts (desktop/lightroom/bridge.ts):
// the plugin reads the port and token from ~/Library/Application Support/ImageFlow/lightroom-bridge.json, so this
// service writes exactly that file, as the app does. Only one ImageFlow holds the plugin at a time: an Electron app
// running beside this service reconnects the plugin to whoever wrote the file last. Photos pictures are read through
// PhotoKit, which a plain Node process cannot use (no app bundle, so its addon's status is 'unsupported-build'): the
// app reads the library for the service (photos-remote.ts) and picks and names photos for the import
// (BookWindowController). Without an app that does (the headless checks), the photos show as unreadable. When the app says (`hello`) that it reads the library for the service (photos-remote.ts),
// `photos` is that library, and the pictures are read there.
//
// With `pictures` the app owns both libraries and reads the photos that are files: nothing here connects to a library or reads such a file, and the providers answer with what the app hands over
// (handed-pictures.ts).
let unregisterProviders: (() => void)[] = [];
function registerSourceProviders(userData: string, photos: PhotosPort | undefined, pictures: HandedPictures | undefined) {
  for (const unregister of unregisterProviders) unregister();
  if (pictures) {
    unregisterProviders = [registerProvider(pictures.provider(lightroomProvider(pictures.lightroom))), registerProvider(pictures.provider(photosProvider(photos ?? photosLibrary()))),
      replaceFileProvider<PackageLocator>((files) => pictures.fileProvider(files), 'package'), replaceFileProvider<LinkedLocator>((files) => pictures.fileProvider(files), 'linked')];
    return undefined;
  }
  // The bridge file the plugin reads (resources/ImageFlow.lrplugin/Bridge.lua): the fixed place the Electron app writes.
  const lightroom = new LightroomBridge({ file: join(userData, 'lightroom-bridge.json'), version: 'native' });
  unregisterProviders = [registerProvider(lightroomProvider(lightroom)), registerProvider(photosProvider(photos ?? photosLibrary()))];
  return lightroom;
}

// In turn, also from one context to the next: a stop still running would remove the bridge file a later start wrote.
let bridgeWork: Promise<unknown> = Promise.resolve();

// The folder the process's modules are configured for, held by the open context and by writes left running.
let stateFolder: { path: string; holds: number } | undefined;
function holdStateFolder(path: string) {
  if (stateFolder && stateFolder.path !== path) {
    throw new Error('The document service keeps its state in ' + stateFolder.path + ' while a write there is still running, and cannot use ' + path + ' too.');
  }
  const held = stateFolder ??= { path, holds: 0 };
  held.holds++;
  return () => { if (!--held.holds && stateFolder === held) stateFolder = undefined; };
}

// One photo decode at a time in the whole process, however many books it serves: when a format falls back to sharp,
// four concurrent full-size decodes from desktop/photos.ts's 4 slots retain several hundred MB in libvips/allocator
// arenas (measured ~430 MB for the nine thumbnails of the starter, against ~150-220 MB serialized). The most urgent
// goes first (desktop/photos.ts PhotoPriority), so what one book has on screen does not wait behind another's export.
type Turn = { priority: PhotoPriority; start: () => void };
const photoTurns: Turn[] = [];
let decoding = false;
function nextPhotoTurn() {
  if (decoding || !photoTurns.length) return;
  // The first of the most urgent, so equally urgent ones keep their order.
  const index = photoTurns.reduce((best, turn, i) => turn.priority < photoTurns[best].priority ? i : best, 0);
  decoding = true;
  photoTurns.splice(index, 1)[0].start();
}
export async function inPhotoTurn<T>(priority: PhotoPriority, work: () => Promise<T>) {
  await new Promise<void>((start) => { photoTurns.push({ priority, start }); nextPhotoTurn(); });
  try { return await work(); } finally { decoding = false; nextPhotoTurn(); }
}

/** A book's share of what the process holds, from the start of its open to the end of its close. */
export type BookShare = {
  /** The plugin connects while the service runs, exactly as it does to the Electron app; a book that holds no
   *  Lightroom photos asks it for nothing (the bridge only polls the photos a book tracks). */
  startBridge(): Promise<unknown>;
  /** The book's close began, or its open failed. With the last book the bridge stops here, so that a job waiting for
   *  Lightroom fails at once. */
  closing(): Promise<unknown>;
  /** The book holds nothing of the process any more, unless `unfinished` names a write still running: until that
   *  settles, the process keeps its state folder. */
  left(unfinished?: Promise<unknown>): Promise<void>;
};

/** What a context gives the book it is opening. */
export type BookHost = {
  /** The way to the plugin in Lightroom Classic: the bridge, or the app that has one. */
  lightroom: Pick<LightroomBridge, 'connection' | 'request'>;
  /** The photos of the libraries, where the app owns the libraries. */
  pictures?: HandedPictures;
  join(): BookShare;
  /** Pages for a book whose app has none (chromium.ts): the same browsers for all books, loaded when first asked for, so
   *  that a service with the app's pages never loads Playwright. */
  playwright(): Promise<PageHost>;
};

type Closable = { close(): Promise<void> };

export type ContextOptions = {
  /** The desktop app's userData folder. Tests pass a temporary one. */
  userData?: string;
  /** The Photos library the app reads for the service (photos-remote.ts). Without it the addon is used, which in a plain
   *  Node process cannot read the library. */
  photos?: PhotosPort;
  /** The app owns the libraries and hands over their photos, of the one book the process serves. */
  pictures?: HandedPictures;
  /** Closes the context with its last book, for one made to serve a single book (createNodeBackend). */
  closeWhenEmpty?: boolean;
};

let openContext: { folder: string; busy: () => boolean } | undefined;

/** The process's context, with `open` to open each book from it. */
export function serviceContext<Options, Book extends Closable>(open: (host: BookHost, options: Options) => Promise<Book>,
  { userData = electronUserData(), closeWhenEmpty = false, photos, pictures }: ContextOptions = {}) {
  const folder = canonicalFolder(userData);
  if (openContext) {
    throw new Error(openContext.folder === folder ? 'This process already has a document service context: open the book from it.'
      : 'The document service keeps its state in ' + openContext.folder + ' while ' + (openContext.busy() ? 'a book is open' : 'its context is open') +
        ', and cannot use ' + folder + ' too.');
  }
  const releaseStateFolder = holdStateFolder(folder);
  // The panel surfaces this app lacks (ADR 0016). Its Inspector is drawn in Swift from the template's declaration and
  // mounts no family's picker component: the axes are drawn instead. `panel-editors` it has, since a custom element or
  // document editor opens in the embedded page, over the sheet. Set before any book loads, so that render frames
  // (`book.without`), the status pass (backend.ts), and the embedded page (editor-server.mjs hands it to the bridge) agree.
  setHostWithout(['picker-components']);
  const bridgeToPlugin = registerSourceProviders(resolve(userData), photos, pictures);
  // Sync proxies of photos whose originals are not on this Mac (ADR 0010), kept with the other caches, never in books:
  // the previews of photos without a file (Apple Photos, Lightroom Classic) are stored there too, so a book finds those
  // the desktop app stored, and the next open needs no fetch. Pruned as the desktop app does at its start,
  // unless the app does that: it knows which previews its open books show.
  void configureProxyStore(join(resolve(userData), 'Cache', 'proxies')).then((store) => pictures ? undefined : store.prune(1024 * 1024 * 1024))
    .catch((error) => console.error('ImageFlow document service could not open the preview cache:', errorMessage(error)));
  let playwright: Promise<PageHost & Closable> | undefined;

  type Opened = Book & { readonly handle: string };
  const books = new Map<string, Opened>();
  const opening = new Set<Promise<unknown>>();
  // Books between the start of their open and the end of their close, and those of them that are not closing.
  let joined = 0;
  let serving = 0;
  let closing: Promise<void> | undefined;
  openContext = { folder, busy: () => joined > 0 };

  function bridge(action: 'start' | 'stop') {
    if (!bridgeToPlugin) return Promise.resolve();
    bridgeWork = bridgeWork.then(() => bridgeToPlugin[action]())
      .catch((error) => console.error('ImageFlow document service could not ' + action + ' the Lightroom bridge:', errorMessage(error)));
    return bridgeWork;
  }

  function host(handle: string): BookHost {
    return {
      lightroom: bridgeToPlugin ?? pictures!.lightroom,
      ...(pictures ? { pictures } : {}),
      playwright: () => playwright ??= import('./chromium').then(({ playwrightPages }) => playwrightPages()),
      join() {
        // Not again beside an open book: configuring source access drops the approvals it has read.
        if (!joined) {
          configurePersistence(join(resolve(userData), 'persistence'));
          configureSourceAccess(join(resolve(userData), 'source-access'));
        }
        joined++;
        serving++;
        let stopped: Promise<unknown> | undefined;
        let gone = false;
        const bookClosing = () => stopped ??= --serving ? Promise.resolve() : bridge('stop');
        return {
          startBridge: () => bridge('start'),
          closing: bookClosing,
          async left(unfinished) {
            await bookClosing();
            if (gone) return;
            gone = true;
            joined--;
            if (unfinished) void unfinished.finally(holdStateFolder(folder));
            if (books.delete(handle)) await closeIfEmpty();
          },
        };
      },
    };
  }

  async function closeIfEmpty() {
    if (closeWhenEmpty && !closing && !books.size && !opening.size) await close();
  }

  /** Closes the books still open, then what they shared. */
  function close() {
    return closing ??= (async () => {
      if (books.size || opening.size) {
        await Promise.allSettled([...opening]);
        for (const closed of await Promise.allSettled([...books.values()].map((book) => book.close()))) {
          if (closed.status === 'rejected') console.error('ImageFlow document service could not close a book:', errorMessage(closed.reason));
        }
      }
      // Another context may be made from here on: the browsers are this one's own, and the bridge takes turns.
      openContext = undefined;
      configureProxyStore(undefined);
      releaseStateFolder();
      await playwright?.then((pages) => pages.close()).catch(() => {});
    })();
  }

  return {
    /** Opens one book. It leaves the context's list as its own `close` ends. */
    async openBook(options: Options): Promise<Opened> {
      if (closing) throw new Error('The document service is closing.');
      const handle = randomUUID();
      const opened = (async () => {
        const book = Object.assign(await open(host(handle), options), { handle });
        books.set(handle, book);
        return book;
      })();
      opening.add(opened);
      let book: Opened;
      try {
        book = await opened;
      } catch (error) {
        opening.delete(opened);
        await closeIfEmpty();
        throw error;
      }
      opening.delete(opened);
      // The context began to close meanwhile and closes this book with the others.
      if (closing) {
        await closing;
        throw new Error('The document service is closing.');
      }
      return book;
    },
    /** The open books, also one that is still closing, each with the handle it keeps until it has closed. */
    books: () => [...books.values()],
    /** Whether a call that would make a context closing with its last book can use this one. */
    shares: (other = electronUserData()) => closeWhenEmpty && !closing && canonicalFolder(other) === folder,
    close,
  };
}
