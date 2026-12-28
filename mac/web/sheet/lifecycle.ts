// What the app asks of the sheet page by name (src/page-protocol.ts, `pageAsks`): which sheet to open and when it can
// be edited, which page of it is selected, what a Book check finding outlines, and to finish editing. The app decides
// which sheet is shown; the page waits for the book and the sheet to be there, as the old editor page did
// (editor-bridge.js `openSheet`, src/embedded-editor.ts): the change that brings a new spread may still be on its way.
import { COVER_SPREAD_ID } from '../../../src/embedded-editor';
import type { PageSide } from '../../../src/project';
import type { BookFacts } from './facts';
import { hasSheet } from './facts';
import type { SheetHost } from './host';

const sleep = (ms: number) => new Promise((resolve) => setTimeout(resolve, ms));
/** How long the change that brings a new sheet may take to reach the page. */
const arrivingMs = 15_000;

/** What the lifecycle needs of the page around it, read fresh at every call. */
export type LifecycleView = {
  facts: BookFacts;
  /** The sheet that is open, with the page of it that is selected; none until the app asks for one. */
  sheet: { spread: string; side?: PageSide } | undefined;
  /** What the live frame last said was ready: the revision it shows and the sheet. */
  ready: { project: string; spread: string } | undefined;
  /** Shows a sheet and selects the page of it; a side already selected stays where the caller leaves it. */
  open(spread: string, side?: PageSide): void;
  /** Keeps the box of a Book check finding outlined, on whichever sheet it is, until the next click. */
  showFinding(finding: { spread: string; box: string; page?: PageSide } | undefined): void;
};

type Waiter = { check: () => boolean; resolve: () => void; reject: (error: Error) => void; timer: ReturnType<typeof setTimeout> };

export function createSheetLifecycle(view: () => LifecycleView) {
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

  return {
    settle,
    /** Shows a sheet, by its spread, once the page has the book with it; resolves when the sheet can be edited. */
    async openSheet(spread: string, page?: PageSide): Promise<{ spread: string; revision: string }> {
      // An editor still open on another sheet saves and closes first, before the sheet it is on goes (later steps:
      // the crop, the inline text and the popovers flush here, as `finishEmbeddedEditingNow` does in the old page).
      await waitFor(() => !!view().facts.summary, 45_000, 'the book to load');
      // The sheet may be one the change that selects it has not brought the page yet, a copy just made say.
      for (const end = Date.now() + arrivingMs; ;) {
        if (hasSheet(view().facts, spread)) break;
        if (Date.now() > end) {
          throw Object.assign(new Error('Spread ' + JSON.stringify(spread) + ' does not exist in the open book.'), { code: 'invalid' });
        }
        await sleep(100);
      }
      if (spread === COVER_SPREAD_ID) await waitFor(() => !!view().facts.coverGeometry, 30_000, 'the cover to be ready');
      view().open(spread, page);
      await waitFor(() => {
        const now = view();
        // Undo may take the sheet away again before it is drawn.
        if (now.facts.summary && !hasSheet(now.facts, spread)) {
          throw Object.assign(new Error('Spread ' + JSON.stringify(spread) + ' is no longer in the open book.'), { code: 'gone' });
        }
        return now.sheet?.spread === spread && !!now.ready && now.ready.spread === spread &&
          now.ready.project === now.facts.summary?.id;
      }, 60_000, 'the spread ' + JSON.stringify(spread) + ' to become ready');
      const now = view();
      // The sheet takes the keys: a click or an arrow is its once the canvas has the focus.
      document.querySelector<HTMLElement>('.sheet-editor .canvas')?.focus({ preventScroll: true });
      return { spread, revision: now.facts.summary!.id };
    },
    /** Saves what is open in the page. Nothing is, yet: the answers of the edits the page makes come with later steps. */
    async finishEditing(): Promise<{ revision?: string; spread?: string }> {
      const { facts, sheet } = view();
      return facts.summary ? { revision: facts.summary.id, ...(sheet ? { spread: sheet.spread } : {}) } : {};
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
