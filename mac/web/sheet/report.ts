// What the page tells the app without being asked (src/page-protocol.ts, `pageEvents`): which page of the open sheet is
// selected, what is marked on the sheet for the Inspector to leave out, the guides the app's canvas draws, which editor
// is open and where on the sheet, and what the sheet's layout calls the book's sheets. Each is the present state of its kind.
import { useEffect } from 'react';
import { coverGuides, spreadGuides } from './canvasGuides';
import { inspectorTargets } from '../../../src/inspector-targets';
import type { BookGeometry } from '../../../src/book-geometry';
import type { ProjectSummary } from '../../../src/book-summary';
import type { PageChannel } from '../../../src/page-channel';
import type { PageEvents } from '../../../src/page-protocol';
import type { SpreadState } from '../../../src/project';
import type { BookFacts } from './facts';
import type { SheetHost } from './host';

/** The page of the open sheet that is selected, on one shown as pages; the app's panels are about that one. */
export function useSelectionReport(channel: PageChannel, sheet: { spread: string } | undefined, side: 'left' | 'right' | undefined) {
  const key = JSON.stringify([sheet?.spread, side]);
  useEffect(() => {
    if (sheet) channel.event('selection', { spread: sheet.spread, ...(side ? { page: side } : {}) });
  }, [key]);
}

/** What is marked on the open sheet, once it is drawn as the book has it; the app keeps what it was told until then. */
export function useMarksReport(channel: PageChannel, marks: PageEvents['marks'] | undefined) {
  const key = JSON.stringify(marks);
  useEffect(() => { if (marks) channel.event('marks', marks); }, [key]);
}

/** The editor that is open, which the app does not throw away by loading the page anew, and where on the sheet what it
 * edits is: the app draws the outline around it, as thick at every zoom. */
export function useEditingReport(channel: PageChannel, spread: string | undefined, editing: PageEvents['editing'], place: PageEvents['edited']['place']) {
  const key = JSON.stringify(editing), edited = JSON.stringify({ spread, place });
  useEffect(() => { if (spread !== undefined) channel.event('editing', editing); }, [spread === undefined, key]);
  useEffect(() => { if (spread !== undefined) channel.event('edited', { spread, ...(place ? { place } : {}) }); }, [edited]);
}

/** The guides of the spreads and of the cover, and what the cover's sheet is called: for the app's own canvas. */
export function useCanvasInfoReport(host: SheetHost, facts: BookFacts) {
  const { format, coverGeometry, coverDefinition, coverLabel } = facts;
  useEffect(() => {
    if (format) host.hostWindow.canvasInfo({
      spread: spreadGuides(format),
      cover: coverGeometry && coverDefinition ? coverGuides(coverGeometry.geometry) : [],
      coverLabel,
    });
  }, [format, coverGeometry, coverDefinition, coverLabel]);
}

/** What the frame of the sheet worked out the book's sheets are called, told to the app with the book they are of. */
export function tellNames(channel: PageChannel, facts: BookFacts, names: Record<string, string>, revision: string) {
  const book: ProjectSummary | undefined = facts.summary;
  // Only the very book the page shows names, and the app knows it by its own revision (`followed`), not the drawing's.
  if (!book || book.id !== revision || !book.followed) return;
  channel.event('names', { revision: book.followed.revision,
    names: Object.fromEntries(book.project.spreads
      .filter(({ id }) => Object.hasOwn(names, id) && typeof names[id] === 'string')
      .map(({ id }) => [id, names[id].slice(0, 1000)])) });
}

/** What is marked on a sheet, for `useMarksReport`: its layouts with their targets, as the Inspector lists them. */
export function sheetMarks(geometry: BookGeometry | undefined, spread: string, state: SpreadState | undefined): PageEvents['marks'] | undefined {
  if (!geometry || !state) return undefined;
  return { spread,
    places: (state.split ? ['left', 'right'] as const : [undefined]).flatMap((side) => {
      const layout = side ? state.pages?.[side]?.definition : state.definition;
      if (!layout) return [];
      return [{ ...(side ? { page: side } : {}), layout,
        targets: inspectorTargets(geometry.targets, spread, side)
          .map(({ edits, occurrence, order, owner }) => ({ edits, occurrence, order,
            ...(owner ? { owner: { type: owner.type, id: owner.id } } : {}) })) }];
    }) };
}
