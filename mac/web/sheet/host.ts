// What the sheet editor has of the app: the book and its template, read at addresses of the page's own (mac/Sources/BookPages/EditorPage.swift), and everything else
// over the page's message channel (src/page-protocol.ts). Nothing here knows what the editor shows.
import type { PageChannel } from '../../../src/page-channel';
import type { ProjectChange, ProjectSummary } from '../../../src/book-summary';
import type { TemplateInfo } from '../../../src/template-info';
import type { RenderProject } from '../../../src/project';
import { createHostEdits } from './hostEdits';
import { createHostWindow } from '../host-window';

/** The book as the app has it, with the sites it allows the template to reach (`network`): the app asks the user for those, not the page (BookSites.swift). */
type Book = ProjectSummary & { looks?: string };

async function read<T>(path: string): Promise<T> {
  const response = await fetch('/__imageflow/' + path, { cache: 'no-store' });
  const answer = await response.json().catch(() => undefined) as (T & { error?: string }) | undefined;
  if (!response.ok || !answer || answer.error) throw new Error(answer?.error ?? 'ImageFlow did not answer (' + response.status + ').');
  return answer;
}

export function createSheetHost(channel: PageChannel) {
  /** Of the last whole book that was read: another one with the same is drawn alike. */
  let looks: string | undefined;
  async function readBook() {
    const book = await read<Book>('project');
    const isSame = book.looks === looks;
    ({ looks } = book);
    return { book: book as ProjectSummary, isSame };
  }
  // Without the data the frame loads the page of the book anew, which waits for it.
  const { edits, ...follower } = createHostEdits(channel, (id) => read<RenderProject>('data/' + encodeURIComponent(id)).catch(() => null));
  const listeners = new Set<(change: ProjectChange) => void>();
  // The app has a book that the changes it sent do not lead to. One read after the other, each of the newest.
  let reading = Promise.resolve();
  channel.onEvent('bookChanged', ({ id, order }) => {
    reading = reading.then(async () => {
      if (edits.isBehind({ id, followed: { revision: id, order } })) return;
      const { book, isSame } = await readBook();
      for (const change of follower.changes({ value: book, ...(isSame ? { redraw: [] } : {}) })) for (const listener of [...listeners]) listener(change);
    }).catch((error) => console.error('ImageFlow could not read the changed book:', error));
  });

  const templates = new Set<() => void>();
  channel.onEvent('templateChanged', () => { for (const listener of [...templates]) listener(); });

  return {
    channel,
    /** The book as it is now. */
    readBook: async () => (await readBook()).book,
    /** The same without the page taking note of it, for the checks (testHook.ts). */
    peekBook: () => read<Book>('project').catch(() => undefined),
    /** What the template declares, in the format of the book, and how many pages the book has. */
    readTemplate: () => read<{ info: TemplateInfo; pages?: number }>('template'),
    /** What a frame draws a state of the book with: a change of the book the page has is drawn where it is. */
    renderData: follower.renderData,
    /** Edits, which the app carries out, and its changes of the book the page shows. */
    edits,
    /** A whole book of the app that the page is to show, as far as it does not have it. */
    onBook(listener: (change: ProjectChange) => void) { listeners.add(listener); return () => { listeners.delete(listener); }; },
    /** What the template declares can be read now, or is another, or cannot be read any more. */
    onTemplate(listener: () => void) { templates.add(listener); return () => { templates.delete(listener); }; },
    ...createHostWindow(channel),
  };
}
export type SheetHost = ReturnType<typeof createSheetHost>;
