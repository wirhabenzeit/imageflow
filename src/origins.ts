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

/**
 * The `sandbox` of a frame that runs template code (ADR 0006): it opens no window, starts no download, shows no dialog and moves no page but its own. It keeps the origin of the render pages,
 * which is never that of the page around it, so it gets nothing of the app's by that: where the host gives it none (`isOpaque`), its answer's own policy takes this one away too.
 */
export const frameSandbox = 'allow-scripts allow-same-origin';
/** That of an editor a template brings. Its form may be submitted, or it would not even hear of Return in a field; where a frame goes is the app's to decide (mac/Sources/AppSupport/NavigationRule.swift). */
export const editorFrameSandbox = frameSandbox + ' allow-forms';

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
