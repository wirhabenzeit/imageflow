// Where the sheets of a book and what is on them are.
import type { PageSide } from './project';

export type BoxLocation = { id: string; type: 'photo' | 'markdown'; x: number; y: number; width: number; height: number };
export type Rect = { x: number; y: number; width: number; height: number };
// Where the sheets of the canvas and what is on them are, in CSS pixels from the corner of the stage.
export type BookGeometry = {
  type: 'geometry'; width: number; height: number;
  // `zoom` is the preview's scale of the sheet: its rectangle here divided by its printed size in CSS pixels.
  sheets: (Rect & { spread: string; zoom?: number })[];
  // `upright` is false when template CSS rotates or skews the box, so its rectangle is only a bounding box.
  // `custom` marks a photo box the template draws with a render callback; the crop editor then lets its artwork show.
  // `page` is the page a box or element is on when the spread is shown as page layouts (ADR 0009); IDs repeat across pages.
  boxes: (Rect & { spread: string; id: string; page?: PageSide; type: BoxLocation['type'] | 'element'; upright: boolean; rect?: Rect; custom?: boolean })[];
  // Nodes a template marked with `ctx.edit(...)`, and boxes and elements with parameters. `owner` is the box or
  // element the node is, so targets that share a rectangle stay apart; standalone marked nodes have none.
  // `occurrence` counts the earlier nodes on the sheet that edit the same fields, so repeated uses of a field, such
  // as a heading shown twice, are separate targets that edit the same saved value.
  // `page` is the page the node is on, for every target: occurrences are counted per page.
  targets: (Rect & { spread: string; page?: PageSide; edits: string[]; occurrence: number; owner?: { type: 'box' | 'element'; id: string }; upright?: boolean;
    inlineText?: boolean;
    // The photo box whose photo's caption a ctx.Caption node shows (UI-019). Such a target edits no parameter, so
    // `edits` is empty and it is numbered among the other caption nodes of its page; `inlineText` is set too.
    caption?: string;
    // True for text in a vertical writing mode, whose lines run down the rectangle.
    vertical?: boolean;
    textFallback?: { parameter: string; text: string; label: string } })[];
  // Where photo set `set` takes dropped photos (ctx.PhotoSetTarget), on the canvas only; absent without one.
  setTargets?: (Rect & { spread: string; page?: PageSide; set: string })[];
};
/** Sheet-relative normalized (0..1) interactive geometry for one spread or cover. */
export type SheetMetadata = {
  spread: string;
  widthMm: number;
  heightMm: number;
  boxes: BookGeometry['boxes'];
  targets: BookGeometry['targets'];
  setTargets?: BookGeometry['setTargets'];
};
/** Where the layouts of a batch are, in CSS pixels of their page. */
export type LayoutPlaces = { width: number; height: number; sheets: (Rect & { spread: string })[] };
