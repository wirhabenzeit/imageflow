// What a render page draws, as its address says it (`/render/<book>?view=…`). The app, its editor page and the web viewer are all that open one.
import type { RenderProject } from './project';

/** With the book each is for: the one that is edited, or a copy drawn apart from it for a check, a print or an agent. The presentation draws the edited one, as it prints. */
const views = {
  /** One sheet, live in the editor or to be pictured. */
  sheet: ['edit'],
  /** A sheet in each layout it may have, to be pictured. */
  layouts: ['edit'],
  /** An editor that the template brings, for an element or the book. */
  editor: ['edit'],
  /** The text of a box while it is typed. */
  'inline-text': ['edit'],
  /** Nothing: what the template declares is all that is asked for. */
  declarations: ['edit'],
  /** The spreads of the presentation. */
  present: ['edit'],
  /** The cover by itself: for the presentation, or to be printed. */
  cover: ['edit', 'export'],
  print: ['export'],
  proof: ['export'],
  check: ['export'],
  artwork: ['export'],
  'cover-proof': ['export'],
  'cover-check': ['export'],
  'cover-artwork': ['export'],
} satisfies Record<string, RenderProject['mode'][]>;
export type PageView = keyof typeof views;

/** The view that an address asks for. One that is missing, unknown or not for this book is refused: nothing else would be drawn by mistake. */
export function pageView(query: URLSearchParams, mode: RenderProject['mode']): PageView {
  const view = query.get('view') ?? '';
  if (!Object.hasOwn(views, view)) throw new Error(view ? 'There is no view ' + view + ' of a book.' : 'The address of the page names no view.');
  if (!(views[view as PageView] as string[]).includes(mode)) throw new Error('The view ' + view + ' is not for a book in mode ' + mode + '.');
  return view as PageView;
}
