// The book the sheet editor shows: read from the app once, then followed through its changes. Those arrive two ways
// (hostEdits.ts): as `applyChange`, which the host patches into the book the page has, and as whole books, when
// a change brings what a patch cannot (a new picture, text or template). The template is read apart, at an address of
// the page's own; it can arrive after the book, and after a book that brings another one.
import { useEffect, useEffectEvent, useRef, useState } from 'react';
import type { ProjectSummary } from '../../../src/book-summary';
import type { TemplateInfo } from '../../../src/template-info';
import type { SheetHost } from './host';

const sleep = (ms: number) => new Promise((resolve) => setTimeout(resolve, ms));
// How long the page keeps asking for the template of a book that will not give it. A book that arrives later asks again.
const templatePatienceMs = 120_000;

export type BookReading = {
  /** The book as saved; the cover its format completes it to is a fact of the template (facts.ts). */
  saved: ProjectSummary | undefined;
  template: TemplateInfo | undefined;
  /** Whether the app cannot read the template any more that the book has now, as while its declarations are not valid. The
   * sheet stays as it was drawn before; `epoch` counts these times, as the frame is to be loaded anew after each. `why`: the app's words. */
  held: { why?: string; epoch: number };
  /** What went wrong following the book, once; the app shows it (`showNotice`). */
  error: string;
};

export function useBook(host: SheetHost): BookReading {
  const [saved, setSaved] = useState<ProjectSummary>();
  const [template, setTemplate] = useState<TemplateInfo>();
  const [held, setHeld] = useState<BookReading['held']>({ epoch: 0 });
  const [error, setError] = useState('');
  const savedRef = useRef(saved);
  savedRef.current = saved;

  // The app answers once it has read the book's declarations; until then this keeps asking, within its patience.
  // Only the newest book's asking goes on.
  const asking = useRef(0);
  const readTemplate = useEffectEvent(async () => {
    const turn = ++asking.current;
    const hasTemplate = !!template;
    for (const end = Date.now() + templatePatienceMs; ;) {
      try {
        const { info } = await host.readTemplate();
        if (turn !== asking.current) return;
        setHeld((previous) => previous.why === undefined ? previous : { epoch: previous.epoch });
        setTemplate((previous) => JSON.stringify(previous) === JSON.stringify(info) ? previous : info);
        return;
      } catch (failure) {
        if (turn !== asking.current) return;
        // Without a template from before there is no sheet to hold either.
        const why = failure instanceof Error ? failure.message : String(failure);
        if (hasTemplate) setHeld((previous) => previous.why === why ? previous : { why, epoch: previous.epoch + (previous.why === undefined ? 1 : 0) });
        if (Date.now() > end) return;
        await sleep(400);
      }
    }
  });

  // What a whole book brings: a template another than the one the page has.
  const bookArrived = useEffectEvent((next: ProjectSummary) => {
    if (next.templateHash !== savedRef.current?.templateHash) void readTemplate();
  });

  useEffect(() => {
    let alive = true;
    // The changes the app sends as patches: the page shows them by adopting them where it is.
    const offChanges = host.edits.onChange((next) => {
      host.edits.adopted(next);
      setSaved((previous) => previous === next ? previous : next);
      return true;
    });
    // Whole books: a change that brought what a patch cannot, or the app's own revision of the book.
    const offBooks = host.onBook((change) => {
      if ('value' in change) {
        host.edits.adopted(change.value);
        setSaved((previous) => previous === change.value ? previous : change.value);
        bookArrived(change.value);
      } else if ('error' in change) setError(change.error);
    });
    void (async () => {
      // The app's answer waits for its book to be made and fails while that is still going on, which is no state to
      // tell the user of: the page keeps asking until there is a book, as `openSheet` waits for a sheet on its way.
      while (alive) {
        try {
          const book = await host.readBook();
          if (!alive) return;
          host.edits.adopted(book);
          setSaved(book);
          return;
        } catch { await sleep(1000); }
      }
    })();
    void readTemplate();
    return () => { alive = false; offChanges(); offBooks(); };
  }, [host]);
  return { saved, template, held, error };
}
