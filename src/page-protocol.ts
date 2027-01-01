// Every message between the editor page and the native Mac app that shows it, as one schema (#542). The app's Swift
// types are generated from this file (`npm run generate:protocol`) and TypeScript infers its types from it, so a shape is
// written here and nowhere else. How messages travel is src/page-channel.ts on the page's side and
// mac/Sources/Protocol/PageChannel.swift on the app's; docs/development/native/pages-and-editor.md describes both.
//
// The app checks what the page sends against the generated types. The page takes what the app sends as it is: the app
// is what it trusts. This file is not part of the page (only its types are), so the page carries no schema library.
import { z } from 'zod';
import { maxPageMessage, maxPageRequests, pageProtocolVersion, pageRequestTimeoutMs } from './page-channel';

const types = z.registry<{ id: string }>();
function named<T extends z.ZodType>(id: string, schema: T): T {
  types.add(schema, { id });
  return schema;
}

const string = z.string();
const boolean = z.boolean();
const number = z.number();
const int = z.int();
const page = z.enum(['left', 'right']);

/** One JSON scalar, written by hand in Swift (InspectorModels.swift). */
const parameterValue = named('ParameterValue', z.union([boolean, number, string, z.null()]));

// ── The edit bar ─────────────────────────────────────────────────────────────────────────────────────────────────

const canvasGuide = named('CanvasGuideShape', z.object({ kind: z.enum(['trim', 'safe', 'fold', 'avoid']), x: number, y: number, width: number, height: number }));
const editBarButton = named('EditBarButton', z.object({
  /** What the action `format` takes. */
  id: string, label: string,
  /** The short mark the button shows ("B", "I", "S"); the label when there is none. */
  symbol: string.optional(),
  /** The mark applies at the caret or selection. */
  active: boolean, disabled: boolean.optional(),
}));
/** A rectangle in the page's CSS pixels. */
const editBarRect = named('EditBarRect', z.object({ x: number, y: number, width: number, height: number }));
/** The text typed into an open inline editor, as the page backs it up (src/inline-draft.ts): the field it belongs to (the
 * page's backup key), the editor session that typed it, the text and the text the field had when it opened. */
const editBarDraft = named('EditBarDraft', z.object({ field: string, session: string, text: string, before: string }));
/** Which editor is open on the page and what the native edit bar shows for it. Only `kind` and `version` are always
 * there; the crop editor and the text editor each send the fields they have. `version` grows with every change. */
const editBarReport = named('EditBarReport', z.object({
  /** `none`, `crop`, `text`, `element` or `popover`. */
  kind: string, version: int, label: string.optional(),
  // The crop editor.
  zoom: number.optional(), minZoom: number.optional(), maxZoom: number.optional(),
  /** The middle of the part that shows, in parts of the photo's width and height. */
  centerX: number.optional(), centerY: number.optional(),
  ppi: int.nullable().optional(),
  /** How the resolution compares with the template's limits: `ok`, below the target (`warn`) or the minimum (`low`). */
  resolutionStatus: string.optional(),
  canReset: boolean.optional(), canTurn: boolean.optional(), canRemove: boolean.optional(),
  /** Where the photo box is, so that a zoom over the photo can pass through to it. */
  frame: editBarRect.optional(),
  /** The box: its spread, its page on a split sheet, its key, and the marked edit paths attached to its node. */
  spread: string.optional(), page: string.optional(), box: string.optional(), attached: z.array(string).optional(),
  // The text editor.
  buttons: z.array(editBarButton).optional(), draft: editBarDraft.optional(),
  /** The bar of an element or a popover, as JSON: an `EditBar` of src/edit-bar.ts. */
  bar: string.optional(),
}));

const done = named('PageActionResult', z.object({ ok: boolean }));
const ping = () => z.object({
  text: string,
  /** The answer waits this long. */
  waitMs: int.optional(),
  /** The answer's text is this many characters long instead of the same text. */
  length: int.optional(),
});
const pong = named('PagePong', z.object({ text: string }));

/** An entry of a menu the app shows for the page (mac/web/page-menus.ts). One without `id` and `submenu` is a separator. */
const pageMenuItem = named('PageMenuItem', z.object({
  id: string.optional(), label: string.optional(), enabled: boolean.optional(),
  /** Shows the menu's checkmark. */
  checked: boolean.optional(),
  get submenu() { return z.array(pageMenuItem).optional(); },
}));

/** What is marked on the selected sheet, once the page shows it with the layout it has: by page on a sheet shown as pages. The Inspector leaves out
 * the settings that are edited on the page, and lists the marked texts. */
const pageMarks = named('PageMarks', z.object({ spread: string, places: z.array(named('PageMarkedPlace', z.object({
  page: page.optional(), layout: string,
  /** `owner`: the box or element the mark is on. Without one it is a text of the layout; `order` is then its place in reading order. */
  targets: z.array(named('PageMark', z.object({
    edits: z.array(string), occurrence: int, order: int,
    owner: named('PageMarkOwner', z.object({ type: string, id: string })).optional(),
  }))),
}))) }));

/** Where a drop on a sheet can land, in parts of the sheet's size: its boxes and the drop targets of its photo sets, in the order they are drawn. */
const sheetPlaces = named('SheetPlaces', z.object({ spread: string, places: z.array(named('SheetPlace', z.object({
  kind: z.enum(['photo', 'markdown', 'set']), id: string, page: page.optional(), x: number, y: number, width: number, height: number,
}))) }));

type Asks = Record<string, { params: z.ZodType; result: z.ZodType }>;
const asks = <P extends z.ZodRawShape, R extends z.ZodType>(params: P, result: R) => ({ params: z.object(params), result });

/** What an edit of the page is meant for (`EditRequest.Expectation` of mac/Sources/Editing): the layout of a sheet, or of one of
 * its pages, and what the user saw there. The app carries the edit out if that is still so in the book as it is by then, and
 * refuses it otherwise. */
const pageEditBasis = named('PageEditBasis', z.object({
  /** The spread's ID, or `cover`. */
  sheet: string, page: page.optional(), layout: string,
  /** One of its boxes, with the photo or text in it: no `source` for an empty one. */
  box: named('PageEditBasisBox', z.object({ id: string, kind: z.enum(['photo', 'text']), source: string.optional() })).optional(),
  /** Values the edit replaces. `parameter` is a parameter as the template marks it (`resolveEditPath` of src/editing.ts);
   * `photo` with `field` is one of the texts the book saves for a photo. `value` is JSON; without it there is none. */
  values: z.array(named('PageEditBasisValue', z.object({ parameter: string.optional(), photo: string.optional(), field: string.optional(), value: string.optional() }))).optional(),
}));

/** An edit is asked for again, with the same `operationId`, for its answer alone: other edits have been sent since, so one that the app never got
 * is not carried out any more, now or later, and refused as `NOT_MADE`. */
const answerOnly = boolean.optional();

/** How an edit the page asked for ended. `label` is what Undo calls it; `code` and `message` say why it was refused. */
const pageEditAnswer = named('PageEditAnswer', z.object({ outcome: z.enum(['applied', 'unchanged', 'refused']), label: string.optional(), code: string.optional(), message: string.optional() }));

/** What the page asks of the app. */
export const appAsks = {
  /** For tests and measurements: nothing in the product sends it, and only an app under test control answers. */
  ping: { params: ping(), result: pong },
  /** An edit of a book the app edits itself (docs/decisions/0018, decision 2). `operations` is
   * the JSON of a list of operations of mac/Sources/Agents/CommandSchemas.swift. `basedOn` is the revision the edit was made against: a session that has
   * moved past it refuses, unless what changed since is elsewhere. With `expects` the edit is of the book as it is now, if
   * that holds there. The same `operationId` is never carried out twice: sent again, by a page that got no answer, it has the answer of the first.
   *
   * The answer comes when the page has been given what the edit changed (`applyChange`). `label` is what Undo calls it;
   * `code` and `message` say why it was refused. */
  requestEdit: asks({ operationId: string, basedOn: string, operations: string, label: string.optional(), expects: pageEditBasis.optional(), answerOnly },
    pageEditAnswer),
  /** The caption typed for the photo in a box, over `before`: the caption that was shown, the book's or the photo's own. The app saves it for the photo if the box
   * still holds the photo in this layout and the book has no other caption by then, and switches on that the box prints it if it is the photo's first. With
   * `ofPhoto` it was typed for the photo itself, beside the page: it is saved whatever the box holds by then, and only the switch is a matter of the box.
   * Answered as `requestEdit`. */
  saveCaption: asks({ operationId: string, photo: string, caption: string, before: string, spread: string, page: page.optional(), layout: string, box: string, label: string.optional(),
    ofPhoto: boolean.optional(), answerOnly },
    pageEditAnswer),
  /** Shows a menu of the system at the pointer. The answer comes when it closes: the entry that was chosen, if there is one. */
  showMenu: asks({ items: z.array(pageMenuItem),
    /** It is the menu of the selected sheet: the app adds Check This Spread where its Book check found something there. */
    sheet: z.boolean().optional() },
    named('PageMenuChoice', z.object({ id: string.optional() }))),
  /** What the window's canvas draws over its sheets and says of the cover, which the page works out from the template
   * (mac/web/sheet/canvasGuides.ts). Sent when it changes. */
  canvasInfo: asks({ spread: z.array(canvasGuide), cover: z.array(canvasGuide), coverLabel: string }, done),
  /** One of `spreadCommands` (src/desktop.ts), chosen on the page for this spread: the window's own command of that name does it.
   * `ok`: the window has the spread and began. */
  spreadCommand: asks({ command: string, spread: string }, done),
  /** A layout chosen on the page for this spread, or for one of its pages, as a choice of the window's Layouts panel: the app works out what it changes.
   * `ok`: the window has the spread and began. */
  chooseLayout: asks({ spread: string, page: page.optional(), layout: string }, done),
  /** Shows the book in its presentation, from this spread (or `.cover`) on: ⇧W while the page has the keys. `ok`: it is shown. */
  startPresentation: asks({ spread: string }, done),
  /** An arrow key on the canvas while no editor is open: the app, which decides what sheet is shown, steps to the next page or sheet. */
  arrowKey: asks({ key: z.enum(['up', 'down', 'left', 'right']) }, done),
  /** What the page has to tell the user: in the Electron app its status bar says it. `isError`: something did not work. A request, since each one counts. */
  showNotice: asks({ text: string, isError: boolean }, done),
  /** What a text box's menus do with the book's text or photo itself: `edit` and `open` open its file in its app, `open-app` in the one it is linked from.
   * `show-assets` selects it in the asset panel, `show-lightroom` and `show-photos` show the photo in its library. */
  sourceAction: asks({ action: z.enum(['edit', 'open', 'open-app', 'reveal', 'quick-look', 'show-assets', 'show-lightroom', 'show-photos']), kind: z.enum(['photo', 'text']), id: string },
    named('PageSourceAnswer', z.object({ error: string.optional() }))),
  /** Has the user choose files from the disk for this box; they go into the book and the box with one step. `ok`: the panel was shown. */
  chooseFiles: asks({ kind: z.enum(['photo', 'text']), spread: string, box: string, page: page.optional() }, done),
} satisfies Asks;

/** What the app asks of the page. */
export const pageAsks = {
  /** For tests and measurements: nothing in the product sends it. */
  ping: { params: ping(), result: pong },
  /** One action of the open crop or text editor's bar: `zoom` {value, final?}, `zoomStep` {factor, x, y}, `reset`, `turn`
   * {by: 90, -90, 'flip-horizontal' or 'flip-vertical'}, `place` {centerX, centerY, zoom}, `remove`, `caption`, `format` {id}, `done` or `discard` (mac/web/sheet/editBar.ts). */
  editBarAction: asks({ name: string, payload: z.record(string, parameterValue).optional() }, done),
  /** Opens the editor a click on a box, element or inline text of the open sheet would open. */
  selectOwner: asks({ type: string, id: string, edits: z.array(string).optional(), occurrence: int.optional(), page: page.optional() },
    named('PageSelection', z.object({ opened: boolean, reason: string.optional(), kind: string.optional(), label: string.optional() }))),
  /** Opens one of the template's document editors by name. */
  openEditor: asks({ editor: string }, named('PageOpenedEditor', z.object({ opened: boolean }))),
  /** The page's backups of typed text, as the JSON it keeps (src/inline-draft.ts); null when it has none. */
  readDrafts: asks({}, named('PageDrafts', z.object({ json: string.nullable() }))),
  /** Adds the app's own backups to the page's. */
  addDrafts: asks({ json: string }, done),
  /** What an accepted edit changed in a book the app edits itself, from one revision to the next, whoever made it: the JSON
   * of a `LiveChange` (mac/Sources/BookCore). `order` counts the states of the book. It is a request, not an event: an
   * event may be replaced by a newer one, and no change may be left out. `taken`: the page shows it, or something newer.
   * If not, the page gets the whole book (`bookChanged`). `undo` and `redo` are what the menu offers now. */
  applyChange: asks({ from: string, to: string, order: int, change: string, undo: string.optional(), redo: string.optional() },
    named('PageTookChange', z.object({ taken: boolean }))),
  /** Closes the open editor and saves what is in it. The answer comes when every edit of the page has been answered; it
   * fails if one was refused meanwhile, and the editor is then still open. */
  finishEditing: asks({}, named('PageFinished', z.object({ revision: string.optional(), spread: string.optional() }))),
  /** The user goes on without knowing what became of the edits whose answer did not come (`pending`): the page asks for them no more. */
  discardEdits: asks({}, done),
  /** Shows a sheet, by its spread, once the page has the book with it, and answers when the sheet can be edited. */
  openSheet: asks({ spread: string, /** The page of it to select. */ page: page.optional() }, named('PageOpenedSheet', z.object({ spread: string.optional(), revision: string.optional() }))),
  /** Selects a page of the sheet that is open. */
  selectPage: asks({ spread: string, page }, done),
  /** Outlines the box of the Book check finding that is looked at, on its sheet (the cover is `.cover`); without one, nothing any more. */
  showFinding: asks({ spread: string.optional(), box: string.optional(), page: page.optional() }, done),
  /** Of the page of a presentation: one of the zoom commands of the View menu (src/desktop.ts), whose shortcuts reach the menu before the page. */
  presentationZoom: asks({ command: z.enum(['zoom-in', 'zoom-out', 'zoom-fit']) }, done),
} satisfies Asks;

/** What the page tells the app unasked. Each is the present state of its kind; a newer one replaces one on its way. */
export const pageEvents = {
  editBar: editBarReport,
  /** Whether the user is in the middle of something a reload of the page would throw away: an open editor or a drag. An
   * editor has a label and says where it is (`ActiveBookEditor`): an agent may change the other sheets meanwhile. */
  editing: named('PageEditing', z.object({ active: boolean, label: string.optional(), spread: string.optional(), page: string.optional(), field: string.optional() })),
  /** Whether the page has edits that it has not asked the app for yet, or that were not answered. `unconfirmed`: what the first of those is called
   * whose answer did not come, so that the page does not know whether the book has it. It asks again until it does. */
  pending: named('PagePending', z.object({ active: boolean, unconfirmed: string.optional() })),
  /** Whether keys go into a text of the page: Undo is then the text's. */
  typing: named('PageTyping', z.object({ active: boolean })),
  /** The page of the open sheet that is selected, on a sheet of two pages: the panels are about that one. */
  selection: named('PageSelected', z.object({ spread: string, page: page.optional() })),
  marks: pageMarks,
  /** Where on its sheet the box, element or text is that the open editor edits, in parts of the sheet's size; no place while none is open
   * or it is not on the page. The native app draws its outline. */
  edited: named('PageEdited', z.object({ spread: string, place: named('PageEditedPlace', z.object({ x: number, y: number, width: number, height: number })).optional() })),
  /** Those of the sheet the page shows, or is about to. */
  places: sheetPlaces,
  /** The photo or text that the user is dragging out of its box, for a drag that leaves the page. */
  carrying: named('PageCarrying', z.object({ active: boolean, kind: z.enum(['photo', 'text']).optional(), source: string.optional(), spread: string.optional(), page: page.optional(), box: string.optional() })),
  /** What the sheets of a book that the app edits itself are called, by spread: the name its layout gives each, or the layout's label. All sheets of the
   * revision, but for those that the template failed to name. The app keeps for these what it had. */
  names: named('PageNames', z.object({ revision: string, names: z.record(string, string) })),
  /** Of the page of a presentation: the spread it shows, and whether the user has ended it there. */
  presentation: named('PagePresentation', z.object({ spread: string.optional(), ended: boolean })),
  /** For tests: nothing in the product sends it. */
  note: named('PageNote', z.object({ text: string })),
};

/** What the app tells the page unasked. */
export const appEvents = {
  /** For tests: nothing in the product sends it. */
  note: pageEvents.note,
  /** The whole book is another one than the changes before it say: a new picture, text or template came, or the page could not take a change. The page
   * reads it at `/__imageflow/project`. `order` counts the states of the book as in `applyChange`. */
  bookChanged: named('AppBookChanged', z.object({ id: string, order: int })),
};

/**
 * A name kept for the edit path of docs/decisions/0018 (decision 2). Neither side implements it: a request of this kind is
 * answered with `unknown-kind`. When it is built it moves into the tables above, with its shape:
 *
 * - `readBook` (page to app): the whole book at a revision, for a page that could not take a change. Until then
 *   `bookChanged` tells it to read one. It can be larger than one message may be, so the reply is to say where to read it (an address the
 *   app serves), not carry it.
 */
export const reservedKinds = { app: ['readBook'], page: [] } as const;

/** Why a request got no reply. */
export const pageErrorCodes = [
  /** The page it was sent to is gone: reloaded, navigated away or its renderer ended. */
  'page-gone',
  /** The editor was closed with its window. */
  'closed',
  /** It, or its answer, is longer than one message may be. */
  'too-large',
  /** Its sender has too many requests in flight. */
  'busy',
  'timeout',
  /** It came out of its order, so it was not looked at. */
  'refused',
  /** The other side does not know what is asked. */
  'unknown-kind',
  /** The payload is not what the kind takes, or the answer cannot be read. */
  'bad-payload',
  /** The other side tried and failed; the message says why. */
  'failed',
  /** There is no way to the other side. */
  'unavailable',
] as const;
export type PageErrorCode = (typeof pageErrorCodes)[number];

type AskTypes<T extends Asks> = { [K in keyof T]: { params: z.infer<T[K]['params']>; result: z.infer<T[K]['result']> } };
type EventTypes<T extends Record<string, z.ZodType>> = { [K in keyof T]: z.infer<T[K]> };
export type AppAsks = AskTypes<typeof appAsks>;
export type PageAsks = AskTypes<typeof pageAsks>;
export type PageEvents = EventTypes<typeof pageEvents>;
export type AppEvents = EventTypes<typeof appEvents>;
export type EditBarReport = z.infer<typeof editBarReport>;

/** What the Swift types are written from (scripts/page-protocol-swift.mjs). */
export function pageProtocolDocument() {
  const requests = (side: 'App' | 'Page', table: Asks) => Object.entries(table).map(([kind, { params, result }]) => {
    const name = side + 'Asks' + kind[0].toUpperCase() + kind.slice(1);
    if (!types.has(params)) types.add(params, { id: name });
    return { kind, name, result: types.get(result)!.id };
  });
  const asked = { appAsks: requests('App', appAsks), pageAsks: requests('Page', pageAsks) };
  const events = (table: Record<string, z.ZodType>) => Object.entries(table).map(([kind, state]) => ({ kind, state: types.get(state)!.id }));
  const { schemas } = z.toJSONSchema(types, { uri: (id) => id });
  return { version: pageProtocolVersion, maxMessage: maxPageMessage, maxRequests: maxPageRequests, timeoutMs: pageRequestTimeoutMs,
    types: schemas as Record<string, object>, errors: [...pageErrorCodes],
    ...asked,
    pageEvents: events(pageEvents), appEvents: events(appEvents), reserved: reservedKinds };
}
