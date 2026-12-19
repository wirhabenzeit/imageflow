// The watcher of an open book's folder: it notices changes made from outside (another editor saving a text, a sync, an
// agent editing the template), tells them from the app's own writes and loads the book again. It has no Electron
// imports, so that a host without a window can use it as `DocumentSession` does.
//
// A host provides (`ProjectWatchHost`):
// - `revision`: the revision on show, the same object until another is published and a new object for every one
//   published (a reload tells by identity whether the book moved on while it loaded), `undefined` before the first. Its
//   book's `manifests` are the bytes of project.json and photos.json as the app last read or wrote them, and its
//   `folder` is the real path `loadProject` returns, the one given to `watch`: manifests are read only from inside it.
// - `busy` and `claim`: the book's one-at-a-time hold. A reload waits while the book is busy, and claims it while it
//   loads and adopts. `claim` holds at once: `busy` is true when it returns, with nothing awaited in between.
// - `load` and `adopt`: read the folder, then take that book as an outside change and publish it as a new revision.
// - `notify`: tell the editor. A reload says `building`, and then ends in a `value` or an `error`.
// - `inputs`: the book's input index, told of every change.
// A host guarantees:
// - it writes project.json and photos.json only while it holds the book, and `revision` shows the written bytes before
//   the hold ends;
// - any other file it writes into the book reloads it as an outside change would, unless given to `recordWrite` before
//   the hold ends, as each file of an import is;
// - it calls `published` for every revision it publishes, the ones `adopt` publishes among them;
// - around work that rewrites the folder it pauses (`stop`, then `watch`) and loads with `loadedInPause`;
// - it calls `discard` when it closes the book.
import { watch } from 'node:fs';
import type { FSWatcher } from 'node:fs';
import { stat } from 'node:fs/promises';
import { join, relative } from 'node:path';
import type { ProjectChange, ProjectSummary } from '../src/desktop';
import { ImportReceipts } from './import-receipts';
import { readProjectManifest } from './project';
import type { OpenProject } from './project';
import { isProjectInputPath, quietReloadPath } from './revisions';
import type { ProjectInputIndex } from './revisions';

export type ProjectWatchHost = {
  revision(): { readonly book: OpenProject } | undefined;
  closing(): boolean;
  /** Nobody is left to tell, such as a destroyed window: a reload under way publishes nothing. */
  gone(): boolean;
  busy(): boolean;
  /** Holds the book, which is not busy, until the returned function is called. `busy()` is true as soon as it returns. */
  claim(): () => void;
  inputs(): Pick<ProjectInputIndex, 'invalidate'> | undefined;
  /** The book as it is on disk. Whatever must be ready before it can be shown belongs here: `adopt` cannot wait. */
  load(folder: string): Promise<OpenProject>;
  /** Takes a reloaded book as an outside change and publishes it as a new revision. */
  adopt(book: OpenProject): ProjectSummary;
  notify(change: ProjectChange): void;
  /** A reload took in a change of the template. */
  templateChanged?(): void;
};

/** Watches a folder and everything in it; `file` is relative to the folder, `null` when the change has no name. */
export type WatchFolder = (folder: string, changed: (file: string | null) => void) => Pick<FSWatcher, 'on' | 'close'>;
const watchRecursively: WatchFolder = (folder, changed) => watch(folder, { recursive: true }, (_event, file) => changed(file));

function errorMessage(error: unknown) { return error instanceof Error ? error.message : 'ImageFlow could not complete the request.'; }
async function fingerprint(path: string) {
  try {
    const info = await stat(path, { bigint: true });
    return [info.ino, info.size, info.mtimeNs, info.ctimeNs].join(':');
  } catch {
    return '';
  }
}

export class ProjectWatcher {
  private watcher?: ReturnType<WatchFolder>;
  private reloadTimer?: ReturnType<typeof setTimeout>;
  // Changes the folder watcher saw that no reload has read yet. They outlast a pause of the watcher, such as a sync's.
  private observedChanges = new Set<string>();
  // The editor was told that the book is building after its files changed, and waits for that reload's book or error.
  private reloadAnnounced = false;
  private importedWrites = new ImportReceipts();

  constructor(private readonly host: ProjectWatchHost, private readonly watchFolder = watchRecursively) {}

  get watching() { return !!this.watcher; }

  /** A revision was published: any book published ends the reload the editor was told of, which adopts this one. */
  published() { this.reloadAnnounced = false; }

  /** The app wrote `file` into the book at `folder`, as an import does, or removed it, as a rename removes the old
   *  name: its events are not an outside change. */
  async recordWrite(folder: string, file: string) {
    const path = relative(folder, file);
    this.importedWrites.set(path, await fingerprint(file), this.observedChanges.has(path));
  }

  /**
   * The book changed from outside while nothing watched it, in a way only the caller could tell: the next `watch`
   * loads it again, as a change the watcher could not name.
   */
  changedUnseen() {
    this.host.inputs()?.invalidate();
    this.observedChanges.add('template');
  }

  /** What was seen belongs to a folder that is no longer the book, such as the original of a moved one. */
  forgetChanges() { this.observedChanges.clear(); }

  /**
   * Stops the folder watcher. What it saw and no reload has read yet is kept, with the receipts of the app's own
   * imports among it, as is a reload the editor waits for: the next `watch`, after a pause such as a sync's,
   * reads them (#414). A book loaded during the pause takes them in (`loadedInPause`). Changes made during the pause
   * itself are not seen.
   */
  stop() {
    clearTimeout(this.reloadTimer);
    this.watcher?.close();
    this.watcher = undefined;
  }

  /** Stops and forgets everything, for a book that closes. */
  discard() {
    this.stop();
    this.observedChanges.clear();
    this.importedWrites.clear();
  }

  /**
   * The book as it is on disk now, loaded while the watcher is paused: every change it saw before the pause is in
   * it, so none is read again once it watches again.
   */
  async loadedInPause(folder: string) {
    const book = await this.host.load(folder);
    this.observedChanges.clear();
    return book;
  }

  watch(folder: string) {
    this.stop();
    const host = this.host;
    const inputs = host.inputs();
    let checkingChanges = false;
    // After a failed reload the editor shows an error, so a revert to the bytes it last loaded must still reload.
    let reloadFailed = false;
    const scheduleReload = (delay = 220) => {
      clearTimeout(this.reloadTimer);
      this.reloadTimer = setTimeout(reload, delay);
    }
    const reload = () => {
      // Changes seen while the editor is still opening are reloaded once it shows the book.
      if (!host.revision() && !host.closing()) {
        scheduleReload(250);
        return;
      }
      const current = host.revision();
      if (current?.book.folder !== folder || (!this.observedChanges.size && !this.reloadAnnounced)) return;
      if (host.busy() || checkingChanges) {
        scheduleReload(250);
        return;
      }
      const runningWatcher = this.watcher;
      const watching = () => !host.gone() && this.watcher === runningWatcher;
      const notify = (change: ProjectChange) => {
        if (watching()) host.notify(change);
      };
      const files = [...this.observedChanges];
      this.observedChanges.clear();
      checkingChanges = true;
      void (async () => {
        const external = await Promise.all(files.map(async (file) => {
          if (file === 'project.json' || file === 'photos.json') {
            // The event may arrive after an in-app save or manual reload already adopted these exact bytes.
            const source = await readProjectManifest(folder, file).catch(() => undefined);
            return !source || !current.book.manifests[file].equals(source);
          }
          // A receipt may be of a file the app removed (an empty fingerprint): gone is then what it left.
          const imported = this.importedWrites.get(file);
          return imported === undefined || await fingerprint(join(folder, file)) !== imported;
        }));
        // The watcher was paused meanwhile, as by a sync: the one after it reads these files.
        if (!watching()) { for (const file of files) this.observedChanges.add(file); return; }
        // Comparing receipts must not block edits. Recheck the events if an edit started or changed the active book.
        if (host.busy() || host.revision() !== current) {
          for (const file of files) this.observedChanges.add(file);
          scheduleReload(250);
          return;
        }
        for (const [i, file] of files.entries()) {
          if (!external[i]) {
            const receipt = this.importedWrites.get(file);
            if (receipt !== undefined) {
              this.importedWrites.consume(file, receipt);
              if (this.observedChanges.has(file)) this.importedWrites.observe(file);
            }
          }
        }
        // A reload the editor was told of ends with a book, even when what is on disk now is what it shows.
        if (!external.some(Boolean) && !reloadFailed && !this.reloadAnnounced) return;
        const release = host.claim();
        try {
          // Texts, photos and files changed on their own (a text saved in another editor, say) leave the book's
          // structure as it was: the editor keeps its controls as they are while it renders them (quiet).
          const quiet = !reloadFailed && files.every((file, i) => !external[i] || quietReloadPath(file));
          notify({ building: true, ...(quiet ? { quiet } : {}) });
          this.reloadAnnounced = true;
          const next = await host.load(folder).then((book) => ({ book }), (error: unknown) => ({ error: errorMessage(error) }));
          if (!watching()) { for (const [i, file] of files.entries()) if (external[i]) this.observedChanges.add(file); return; }
          // The editor was told the book is building, so the build must end with a revision or an error. A revision
          // published meanwhile (for example once network access was updated) did not see these files: read them again.
          if (host.revision() !== current || this.observedChanges.size) {
            // A newer edit arrived during the build. The debounced reload reads it and resolves the building state.
            for (const [i, file] of files.entries()) if (external[i]) this.observedChanges.add(file);
            scheduleReload(250);
            return;
          }
          for (const [i, file] of files.entries()) if (external[i]) this.importedWrites.delete(file);
          reloadFailed = 'error' in next;
          if ('error' in next) this.reloadAnnounced = false;
          notify('error' in next ? { error: next.error } : { value: host.adopt(next.book) });
          if (!('error' in next) && files.some((file, i) => external[i] && (file === 'template' || file.startsWith('template/')))) {
            host.templateChanged?.();
          }
        } finally {
          release();
        }
      })().catch((error: unknown) => {
        this.reloadAnnounced = false;
        notify({ error: errorMessage(error) });
      }).finally(() => { checkingChanges = false; });
    }
    try {
      const installed = this.watchFolder(folder, (file) => {
        if (this.watcher !== installed || host.inputs() !== inputs) return;
        if (!file) {
          inputs?.invalidate();
          this.observedChanges.add('template');
          scheduleReload();
          return;
        }
        if (!isProjectInputPath(file)) return;
        inputs?.invalidate(file);
        this.importedWrites.observe(file);
        this.observedChanges.add(file);
        scheduleReload();
      });
      this.watcher = installed;
      // What the watcher before this one saw and no reload read, or a reload the editor still waits for (#414).
      if (this.observedChanges.size || this.reloadAnnounced) scheduleReload();
      installed.on('error', (error: Error) => {
        if (this.watcher !== installed) return;
        inputs?.invalidate();
        host.notify({ error: 'Book watcher stopped. ' + error.message });
        this.stop();
      });
    } catch (error) {
      inputs?.invalidate();
      host.notify({ error: 'Book watcher could not start. ' + errorMessage(error) });
    }
  }
}
