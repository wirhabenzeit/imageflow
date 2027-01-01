// Where the pages are: the page that shows a book, and the frames that draw it. Template code runs in those, so they have an origin of their own (ADR 0006). Each entry point says what
// its host serves them at (`setOrigins`) before it draws anything: the pages of mac/web for the app (mac/web/app-origins.ts), viewer/main.ts and viewer/render-frame.ts for the web viewer.
export type Origins = {
  /** The page with the book's window, presentation or library, which every message of a render frame goes to. */
  editor: string;
  /** The render frames, with their books' data, templates and pictures. */
  render: string;
  /** The frames have an origin that no page shares: their messages come from 'null', and one to them can name no origin. Who listens looks at `event.source` as well, and `frame-src` lets a
   * frame show nothing but render pages. */
  isOpaque?: boolean;
};

let origins: Origins | undefined;
export function setOrigins(of: Origins) { origins = of; }
/** An origin that was guessed would only be seen as a book that stays at "Opening…". */
function set(): Origins {
  if (!origins) throw new Error('The page did not say where its render frames are (setOrigins of src/origins.ts).');
  return origins;
}

export const editorOrigin = () => set().editor;
export const renderOrigin = () => set().render;
/** What a message to a render frame is addressed to. */
export const renderTarget = () => set().isOpaque ? '*' : set().render;
export const isRenderOrigin = (origin: string) => origin === (set().isOpaque ? 'null' : set().render);
