// What the app asks of the sheet page by name (src/page-protocol.ts, `pageAsks`): which sheet to open and when it can
// be edited, which page of it is selected, which box or field to edit, what a Book check finding outlines, and to
// finish editing: what is open saves and closes, and the answer waits for every edit of the page. The app decides
// which sheet is shown; the page waits for the book and the sheet to be there: the change that brings a new spread may still be on its way.
import type { PageAsks } from '../../../src/page-protocol';
import { coverInstance } from '../../../src/project';
import type { PageSide } from '../../../src/project';
import { finishEdits } from './finishEdits';
import type { EditQueue } from './edits';
import type { BookFacts } from './facts';
import { hasSheet } from './facts';

const sleep = (ms: number) => new Promise((resolve) => setTimeout(resolve, ms));
/** How long the change that brings a new sheet may take to reach the page. */
const arrivingMs = 15_000;

/** An editor of the template's document by its name, or the one of an element of the open sheet. */
export type EditorRequest = { editor?: string; element?: string; page?: PageSide };

/** What the lifecycle needs of the page around it, read fresh at every call. */
export type LifecycleView = {
  facts: BookFacts;
  /** The sheet that is open, with the page of it that is selected; none until the app asks for one. */
  sheet: { spread: string; side?: PageSide } | undefined;
  /** What the live frame last said was ready: the revision it shows and the sheet. */
  ready: { project: string; spread: string } | undefined;
  /** The sheet that its frame could not draw, of which revision, and why. */
  failed?: { project: string; spread: string; message: string };
  /** Why no other sheet can be drawn, while the template of the book cannot be read. */
  held: string | undefined;
  /** Shows a sheet and selects the page of it; a side already selected stays where the caller leaves it. */
  open(spread: string, side?: PageSide): void;
  /** Keeps the box of a Book check finding outlined, on whichever sheet it is, until the next click. */
  showFinding(finding: { spread: string; box: string; page?: PageSide } | undefined): void;
  editors: {
    /** What saves and closes the editor that is open. */
    flush(): (() => Promise<void>)[];
    isAt(owner: PageAsks['selectOwner']['params']): boolean;
    selectOwner(owner: PageAsks['selectOwner']['params']): PageAsks['selectOwner']['result'];
    openEditor(request: EditorRequest): boolean;
  };
};

type Waiter = { check: () => boolean; resolve: () => void; reject: (error: Error) => void; timer: ReturnType<typeof setTimeout> };

export function createSheetLifecycle(view: () => LifecycleView, queue: Pick<EditQueue, 'drain' | 'forgetTold' | 'takeFailures'>) {
  const waiters: Waiter[] = [];
  /** Re-runs every wait the page is holding, after each of its renders. */
  function settle() {
    for (const waiter of [...waiters]) {
      let ready = false;
      try { ready = waiter.check(); } catch (error) {
        clearTimeout(waiter.timer);
        waiters.splice(waiters.indexOf(waiter), 1);
        waiter.reject(error instanceof Error ? error : new Error(String(error)));
        continue;
      }
      if (ready) {
        clearTimeout(waiter.timer);
        waiters.splice(waiters.indexOf(waiter), 1);
        waiter.resolve();
      }
    }
  }
  function waitFor(check: () => boolean, timeout: number, label: string) {
    try {
      if (check()) return Promise.resolve();
    } catch (error) {
      return Promise.reject(error instanceof Error ? error : new Error(String(error)));
    }
    return new Promise<void>((resolve, reject) => {
      const waiter: Waiter = { check, resolve, reject,
        timer: setTimeout(() => {
          waiters.splice(waiters.indexOf(waiter), 1);
          reject(new Error('Timed out after ' + timeout + ' ms waiting for ' + label + '.'));
        }, timeout) };
      waiters.push(waiter);
    });
  }

  const isReady = () => {
    const { sheet, ready, facts } = view();
    return !!sheet && ready?.spread === sheet.spread && ready.project === facts.summary?.id;
  };
  /** Saves and closes the editor that is open and waits for every edit. It fails, with the app's words, if one was refused meanwhile, and each time as long as the
   * book has not confirmed what became of one (edits.ts). */
  async function finish(): Promise<{ revision?: string; spread?: string }> {
    // Before there is a book there is nothing to save, and a close does not wait for one.
    if (!view().facts.summary) return {};
    queue.forgetTold();
    return finishEdits({ flush: view().editors.flush(), drain: queue.drain, takeFailures: queue.takeFailures, committed: () => {
      const { facts, sheet } = view();
      return { revision: facts.summary!.id, ...(sheet ? { spread: sheet.spread } : {}) };
    } });
  }
  /** The sheets that are being opened: what the app asks next waits its turn behind them. */
  let opening: Promise<unknown> = Promise.resolve();

  async function openSheet(spread: string, page?: PageSide): Promise<{ spread: string; revision: string }> {
    await waitFor(() => !!view().facts.summary, 45_000, 'the book to load');
    // An editor still open saves and closes before the sheet it is on goes. One that cannot save keeps its sheet.
    await finish();
    // The sheet may be one the change that selects it has not brought the page yet, a copy just made say.
    for (const end = Date.now() + arrivingMs; ;) {
      if (hasSheet(view().facts, spread)) break;
      if (Date.now() > end) {
        throw Object.assign(new Error('Spread ' + JSON.stringify(spread) + ' does not exist in the open book.'), { code: 'invalid' });
      }
      await sleep(100);
    }
    if (spread === coverInstance) await waitFor(() => !!view().facts.coverGeometry, 30_000, 'the cover to be ready');
    // It says so at once instead of waiting for a sheet that does not come.
    const { held, ready } = view();
    if (held !== undefined && ready?.spread !== spread) throw new Error(held);
    view().open(spread, page);
    await waitFor(() => {
      const { facts, sheet, failed } = view();
      // Undo may take the sheet away again before it is drawn.
      if (facts.summary && !hasSheet(facts, spread)) {
        throw Object.assign(new Error('Spread ' + JSON.stringify(spread) + ' is no longer in the open book.'), { code: 'gone' });
      }
      if (sheet?.spread === spread && failed?.spread === spread && failed.project === facts.summary?.id) throw new Error(failed.message);
      return sheet?.spread === spread && isReady();
    }, 60_000, 'the spread ' + JSON.stringify(spread) + ' to become ready');
    // The sheet takes the keys, unless the user has opened an editor on it meanwhile, which has them.
    if (!view().editors.flush().length) document.querySelector<HTMLElement>('.sheet-editor .canvas')?.focus({ preventScroll: true });
    return { spread, revision: view().facts.summary!.id };
  }

  return {
    settle,
    finishEditing: finish,
    /** Shows a sheet, by its spread, once the page has the book with it; resolves when the sheet can be edited. */
    openSheet(spread: string, page?: PageSide) {
      const opened = openSheet(spread, page);
      opening = Promise.allSettled([opening, opened]);
      return opened;
    },
    /** Opens the editor of a box or field of the open sheet, once the sheet is there and the editor before it has saved. */
    async selectOwner(owner: PageAsks['selectOwner']['params']): Promise<PageAsks['selectOwner']['result']> {
      await opening;
      try {
        if (!view().editors.isAt(owner)) await finish();
        await waitFor(isReady, 30_000, 'the sheet to be ready');
      } catch (error) {
        return { opened: false, reason: error instanceof Error ? error.message : String(error) };
      }
      return view().editors.selectOwner(owner);
    },
    /** Opens an editor that no node of the sheet has to be drawn for, in its turn as `selectOwner` does; false where there is none. */
    async openEditor(request: EditorRequest): Promise<boolean> {
      await opening;
      await finish();
      await waitFor(isReady, 30_000, 'the sheet to be ready');
      return view().editors.openEditor(request);
    },
    /** Selects a page of the sheet that is open; false where another sheet is. */
    selectPage(spread: string, page: PageSide): boolean {
      const now = view();
      if (now.sheet?.spread !== spread) return false;
      now.open(spread, page);
      return true;
    },
    /** Outlines the box of the finding on its sheet, or nothing any more. */
    showFinding(finding: { spread: string; box: string; page?: PageSide } | undefined): boolean {
      view().showFinding(finding);
      return true;
    },
  };
}
export type SheetLifecycle = ReturnType<typeof createSheetLifecycle>;
