// What the document service holds once per process, however many books it serves (backend.ts opens each book): where
// machine-local state is (under the desktop app's userData folder, as desktop/main.ts configures it), the source
// providers and the Lightroom bridge, the panel surfaces this app lacks, the turn to decode a photo and the headless
// browsers.
//
// The desktop modules behind most of these keep them in module variables, so a process has one context at a time, and
// its userData folder is the process's. After the context closes, another may name another folder; only a write that
// outlived its book's close keeps the process on the old one until it ends.
import { randomUUID } from 'node:crypto';
import { realpathSync } from 'node:fs';
import { homedir } from 'node:os';
import { basename, dirname, join, resolve } from 'node:path';
import { registerProvider } from '../../desktop/providers';
import { lightroomProvider } from '../../desktop/providers/lightroom';
import { photosProvider } from '../../desktop/providers/photos';
import { LightroomBridge } from '../../desktop/lightroom/bridge';
import { photosLibrary } from '../../desktop/photos-library';
import type { PhotoPriority } from '../../desktop/photos';
import { setHostWithout } from '../../desktop/host-surfaces';
import { configurePersistence } from '../../desktop/persistence';
import { configureSourceAccess } from '../../desktop/source-access';
import { ServiceChromium, SharedChromium } from './chromium';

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
// PhotoKit where the addon runs; the plain Node process has no bundle, so its status is 'unsupported-build' and its
// photos show as unreadable — the app process picks and names photos for the import (BookWindowController), and this
// service writes the locators.
let unregisterProviders: (() => void)[] = [];
function registerSourceProviders(userData: string) {
  for (const unregister of unregisterProviders) unregister();
  // The bridge file the plugin reads (resources/ImageFlow.lrplugin/Bridge.lua): the fixed place the Electron app writes.
  const lightroom = new LightroomBridge({ file: join(userData, 'lightroom-bridge.json'), version: 'native' });
  unregisterProviders = [registerProvider(lightroomProvider(lightroom)), registerProvider(photosProvider(photosLibrary()))];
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
  /** The bridge the Lightroom provider reads through. */
  lightroom: LightroomBridge;
  join(): BookShare;
  /** The book's own use of one of the context's two browsers: closing it ends this book's pages and no other's. */
  templateChromium(): ServiceChromium;
  serviceChromium(): ServiceChromium;
};

type Closable = { close(): Promise<void> };

export type ContextOptions = {
  /** The desktop app's userData folder. Tests pass a temporary one. */
  userData?: string;
  /** Closes the context with its last book, for one made to serve a single book (createNodeBackend). */
  closeWhenEmpty?: boolean;
};

let openContext: { folder: string; busy: () => boolean } | undefined;

/** The process's context, with `open` to open each book from it. */
export function serviceContext<Options, Book extends Closable>(open: (host: BookHost, options: Options) => Promise<Book>,
  { userData = electronUserData(), closeWhenEmpty = false }: ContextOptions = {}) {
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
  const lightroom = registerSourceProviders(resolve(userData));
  // One pair for all books, each started when a book first needs it. A book's template is read in the headless shell
  // and its export and check run in the full build (chromium.ts).
  const browsers = { template: new SharedChromium('shell'), service: new SharedChromium() };

  type Opened = Book & { readonly handle: string };
  const books = new Map<string, Opened>();
  const opening = new Set<Promise<unknown>>();
  // Books between the start of their open and the end of their close, and those of them that are not closing.
  let joined = 0;
  let serving = 0;
  let closing: Promise<void> | undefined;
  openContext = { folder, busy: () => joined > 0 };

  function bridge(action: 'start' | 'stop') {
    bridgeWork = bridgeWork.then(() => lightroom[action]())
      .catch((error) => console.error('ImageFlow document service could not ' + action + ' the Lightroom bridge:', errorMessage(error)));
    return bridgeWork;
  }

  function host(handle: string): BookHost {
    return {
      lightroom,
      templateChromium: () => new ServiceChromium(browsers.template),
      serviceChromium: () => new ServiceChromium(browsers.service),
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
      releaseStateFolder();
      await Promise.all([browsers.template.close(), browsers.service.close()]).catch(() => {});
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
