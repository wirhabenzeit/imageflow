// Every message between the editor page and the native Mac app that shows it, as one schema (#542). The app's Swift
// types are generated from this file (`npm run generate:protocol`) and TypeScript infers its types from it, so a shape is
// written here and nowhere else. How messages travel is src/page-channel.ts on the page's side and
// mac/Sources/Protocol/PageChannel.swift on the app's; docs/development/native/pages-and-editor.md describes both.
//
// The app checks what the page sends against the generated types. The page takes what the app sends as it is: the app
// is what it trusts. This file is not part of the page (only its types are), so the page carries no schema library.
import { z } from 'zod';
import { editBarSchema } from './edit-bar';
import { asks, boolean, done, int, jsonValue, named, number, page, sheetPlaces, string, types } from './protocol-schema';
import type { Asks, AskTypes } from './protocol-schema';
import { renderAsks } from './render-protocol';
import { maxPageMessage, maxPageRequests, pageProtocolVersion, pageRequestTimeoutMs } from './page-channel';

/** Where an operation is: a spread, or one of its pages, or the cover. */
const sheetAddress = { spread: string.optional(), cover: z.literal(true).optional(), page: page.optional() };
/** The box an operation is on. */
const boxAddress = { ...sheetAddress, box: string };
const dropAddress = named('EditDropAddress', z.object({ ...sheetAddress, box: string.optional(), /** A photo set, which takes the photo as its last. */ set: string.optional() }));
const turn = z.enum(['left', 'right', 'flip-horizontal', 'flip-vertical']);
/** The operations a page asks for, with the fields of each: some of those of `apply_book_changes`, and some that only the app's own editors have. `EditOperation` of
 * BookCore in Swift, which reads them as strictly (`EditOperation+Record.swift`): mac/Tests/BookCoreTests/PageOperationTests.swift and tests/page-operations.test.ts read the same samples. */
export const editOperation = named('EditOperation', z.discriminatedUnion('op', [
  z.strictObject({ op: z.literal('set_parameter'), scope: z.enum(['document', 'cover', 'spread', 'box', 'element']), ...sheetAddress, owner: string.optional(), key: string, value: jsonValue }),
  z.strictObject({ op: z.literal('set_crop'), ...boxAddress, centerX: number, centerY: number, zoom: number }),
  z.strictObject({ op: z.literal('turn_photo'), ...boxAddress, by: turn }),
  z.strictObject({ op: z.literal('clear_box'), ...boxAddress }),
  z.strictObject({ op: z.literal('assign_source'), ...boxAddress, kind: z.enum(['photo', 'text']), source: string }),
  z.strictObject({ op: z.literal('drag_content'), from: dropAddress, to: dropAddress }),
  z.strictObject({ op: z.literal('swap_content'), from: dropAddress, to: dropAddress }),
]));
/** What changed from one book to the next, as far as a page can take it in place: `LiveChange` of BookCore, with the new data. Where the sheets are as they were in the book before, nothing
 * is said of them. What is in a spread is the book's format (src/project.ts). */
const bookChange = named('PageBookChange', z.object({
  spreads: z.array(named('PageChangedSpread', z.object({ index: int, id: string, state: jsonValue }))).optional(),
  moved: named('PageMovedSpread', z.object({ id: string, from: int, to: int })).optional(),
  /** Of the spreads before, `count` from `start` on make way for these. */
  replaced: named('PageReplacedSpreads', z.object({ start: int, count: int, ids: z.array(string) })).optional(),
  /** The parameters of the whole document; no `value` for one that has the template's default again. */
  parameters: z.array(named('PageChangedParameter', z.object({ key: string, value: jsonValue.optional() }))).optional(),
  /** The cover is another one; no `state`: the book has none any more. */
  cover: named('PageChangedCover', z.object({ state: jsonValue.optional() })).optional(),
  /** Other members of the book, such as its title; no `value` for one that it has no longer. */
  fields: z.array(named('PageChangedField', z.object({ key: string, value: jsonValue.optional() }))).optional(),
  /** What is said of the photos, texts and files is another, which a page does not take in place. */
  sources: boolean.optional(),
}));
/** What the user does in the bar of the open editor, which the app draws. */
const editBarAction = named('EditBarAction', z.discriminatedUnion('name', [
  /** The crop's zoom, about the middle of the frame. `final`: the slider was let go. */
  z.object({ name: z.literal('zoom'), value: number, final: boolean }),
  /** By a factor, about a point of the page. */
  z.object({ name: z.literal('zoomStep'), factor: number, x: number, y: number }),
  z.object({ name: z.literal('reset') }),
  z.object({ name: z.literal('turn'), by: turn }),
  /** Values of the crop; those left out stay. */
  z.object({ name: z.literal('place'), centerX: number.optional(), centerY: number.optional(), zoom: number.optional() }),
  z.object({ name: z.literal('remove') }),
  /** One of the marks of `EditBarButton`. */
  z.object({ name: z.literal('format'), mark: string }),
  /** A control of the bar of an element or a popover (`EditBarAction` of src/edit-bar.ts). */
  z.object({ name: z.literal('item'), item: string, revision: int, value: jsonValue.optional() }),
  /** Puts this text in place of the one that is typed, as one step of its Undo: a backup that the user takes. */
  z.object({ name: z.literal('replace'), text: string }),
  /** The user goes on typing, after the app has asked or said something. */
  z.object({ name: z.literal('keep') }),
  z.object({ name: z.literal('done') }),
  /** Escape in a field of the bar. */
  z.object({ name: z.literal('cancel') }),
  /** Closes the editor without what it has not saved. */
  z.object({ name: z.literal('discard') }),
]));
/** A `Record` of BookCore in Swift, which `EditBarDescription` reads. */
const editBar = named('EditBar', editBarSchema);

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
/** The text typed into an open inline editor, which the app keeps a backup of (mac/Sources/OpenBook/BookDrafts.swift): the field it belongs to
 * (`textField` of src/inline-text.ts), the editor session that typed it, the text and the text the field had when it opened. */
const editBarDraft = named('EditBarDraft', z.object({ field: string, session: string, text: string, before: string }));
/** Why what is typed is not saved, which the app tells the user in its own words (`EditBarNote` of mac/Sources/UI). `detail`: what the page knows of it in words, such as a limit of the template. */
const editBarProblem = named('EditBarProblem', z.object({
  kind: z.enum(['invalid', 'changed', 'paused', 'not-saved', 'no-answer', 'failed']), detail: string.optional() }));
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
  /** Escape was pressed over what is typed and not saved: the app asks whether it is to go. */
  asksToDiscard: boolean.optional(), problem: editBarProblem.optional(),
  /** The text takes another one (`replace`). */
  takesText: boolean.optional(),
  /** Of a caption: on how many other pages its photo is, which then have it too. */
  elsewhere: string.optional(),
  /** The bar of an element or a popover. */
  bar: editBar.optional(),
}));

const ping = () => z.object({
  text: string,
  /** The answer waits this long. */
  waitMs: int.optional(),
  /** The answer's text is this many characters long instead of the same text. */
  length: int.optional(),
});
const pong = named('PagePong', z.object({ text: string }));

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

/** What an edit of the page is meant for (`EditRequest.Expectation` of mac/Sources/Editing): the layout of a sheet, or of one of
 * its pages, and what the user saw there. The app carries the edit out if that is still so in the book as it is by then, and
 * refuses it otherwise. */
const pageEditBasis = named('PageEditBasis', z.object({
  /** The spread's ID, or `cover`. */
  sheet: string, page: page.optional(), layout: string,
  /** One of its boxes, with the photo or text in it: no `source` for an empty one. */
  box: named('PageEditBasisBox', z.object({ id: string, kind: z.enum(['photo', 'text']), source: string.optional() })).optional(),
  /** Values the edit replaces. `parameter` is a parameter as the template marks it (`resolveEditPath` of src/editing.ts);
   * `photo` with `field` is one of the texts the book saves for a photo. Without a `value` there is none. */
  values: z.array(named('PageEditBasisValue', z.object({ parameter: string.optional(), photo: string.optional(), field: string.optional(), value: jsonValue.optional() }))).optional(),
}));

/** An edit is asked for again, with the same `operationId`, for its answer alone: other edits have been sent since, so one that the app never got
 * is not carried out any more, now or later, and refused as `NOT_MADE`. So is one with a lower number than an edit that came before it. */
const answerOnly = boolean.optional();

/** The backup of what was typed for this edit, which goes once the book has it. */
const editedDraft = named('EditedDraft', z.object({ field: string, session: string })).optional();

/** How an edit the page asked for ended. `label` is what Undo calls it; `code` and `message` say why it was refused. */
const pageEditAnswer = named('PageEditAnswer', z.object({ outcome: z.enum(['applied', 'unchanged', 'refused']), label: string.optional(), code: string.optional(), message: string.optional() }));

/** What the page asks of the app. */
export const appAsks = {
  /** For tests and measurements: nothing in the product sends it, and only an app under test control answers. */
  ping: { params: ping(), result: pong },
  /** An edit of the book (docs/decisions/0018, decision 2). `basedOn` is the revision the edit was made against: a session that has moved past it refuses, unless what changed since is elsewhere. With `expects` the edit is of the book as it is now, if
   * that holds there. The same `operationId` is never carried out twice: sent again, by a page that got no answer, it has the answer of the first.
   * It is a name of the page's own, as long as the page is loaded, and the number of the edit, `name/1`, `name/2` and so on in the order in which they are sent. The app keeps the last answers only,
   * and refuses an edit of before that as `ALREADY_ANSWERED`.
   *
   * The answer comes when the page has been given what the edit changed (`applyChange`). `label` is what Undo calls it;
   * `code` and `message` say why it was refused. */
  requestEdit: asks({ operationId: string, basedOn: string, operations: z.array(editOperation), label: string.optional(), expects: pageEditBasis.optional(), draft: editedDraft, answerOnly },
    pageEditAnswer),
  /** The caption typed for the photo in a box, over `before`: the caption that was shown, the book's or the photo's own. The app saves it for the photo if the box
   * still holds the photo in this layout and the book has no other caption by then, and switches on that the box prints it if it is the photo's first.
   * Answered as `requestEdit`. */
  saveCaption: asks({ operationId: string, photo: string, caption: string, before: string, spread: string, page: page.optional(), layout: string, box: string, label: string.optional(),
    draft: editedDraft, answerOnly },
    pageEditAnswer),
  /** The menu of the system at the pointer, for what was clicked on: a box, or the sheet. The app makes it and does what is chosen. `ok`: it has one for this.
   * `isEditing`: an editor is open on the sheet. */
  contextMenu: asks({ spread: string, page: page.optional(), isEditing: boolean,
    /** `canCrop`: the photo in it can be selected on the page. */
    box: named('PageMenuBox', z.object({ id: string, kind: z.enum(['photo', 'text']), canCrop: boolean })).optional() }, done),
  /** The user clicked the printed caption of the photo in this box, where it is too small or turned to be typed: the app has a field for it. `ok`: it shows. */
  editCaption: asks({ spread: string, page: page.optional(), box: string }, done),
  /** What the window's canvas draws over its sheets and says of the cover, which the page works out from the template
   * (mac/web/sheet/canvasGuides.ts). Sent when it changes. */
  canvasInfo: asks({ spread: z.array(canvasGuide), cover: z.array(canvasGuide), coverLabel: string }, done),
  /** A key on the canvas while no editor is open. What it does is the app's: the arrows step to the next page or sheet, Delete takes the spread out of the book, and ⇧W (with ⌥ from
   * the beginning) shows the presentation. */
  canvasKey: asks({ key: z.enum(['up', 'down', 'left', 'right', 'delete', 'present', 'present-from-start']), spread: string }, done),
  /** What the page has to tell the user, which the window says below its canvas. `isError`: something did not work. A request, since each one counts. */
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
  /** One action in the bar of the open editor. `ok`: an editor is open and took it. */
  editBarAction: asks({ action: editBarAction }, done),
  /** Opens the editor a click on a box, element or inline text of the open sheet would open. */
  selectOwner: asks({ type: string, id: string, edits: z.array(string).optional(), occurrence: int.optional(), page: page.optional() },
    named('PageSelection', z.object({ opened: boolean, reason: string.optional(), kind: string.optional(), label: string.optional() }))),
  /** Opens one of the template's document editors by name. */
  openEditor: asks({ editor: string }, named('PageOpenedEditor', z.object({ opened: boolean }))),
  /** What an accepted edit changed in a book the app edits itself, from one revision to the next, whoever made it. `order` counts the states of the book. It is a request, not an event: an
   * event may be replaced by a newer one, and no change may be left out. `taken`: the page shows it, or something newer.
   * If not, the page gets the whole book (`bookChanged`). */
  applyChange: asks({ from: string, to: string, order: int, change: bookChange },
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
  /** The app is about to take the picture of the sheet: the page waits until it shows this revision of it, hides what its editors draw over it, and answers once that is on the screen, with where the
   * sheet is (in CSS pixels). It stays so until `endCapture`, the next `prepareCapture`, or for some seconds (`capture.ts` of mac/web/sheet). `capture` names this one.
   * `pictures`: whether the template has all it draws there. */
  prepareCapture: asks({ capture: string, spread: string, revision: string.optional() },
    named('PagePreparedCapture', z.object({ x: number, y: number, width: number, height: number, pictures: z.enum(['drawn', 'drawing', 'failed']) }))),
  /** The picture is taken, or is not any more. `valid`: the sheet was as `prepareCapture` left it all the time, so the picture is of that revision. */
  endCapture: asks({ capture: string }, named('PageEndedCapture', z.object({ valid: boolean }))),
  /** Of the page of a presentation: one of the zoom commands of the View menu, whose shortcuts reach the menu before the page. */
  presentationZoom: asks({ command: z.enum(['zoom-in', 'zoom-out', 'zoom-fit']) }, done),
} satisfies Asks;

/** What the page tells the app unasked. Each is the present state of its kind; a newer one replaces one on its way. */
export const pageEvents = {
  editBar: editBarReport,
  /** Whether the user is in the middle of something a reload of the page would throw away: an open editor or a drag. An
   * editor has a label and says where it is: an agent may change the other sheets meanwhile. */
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
  /** The sheet that is on the screen, drawn of this revision of the book and ready to be edited. */
  shown: named('PageShown', z.object({ spread: string, revision: string })),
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
  /** What the template declares may be read now, or is another, or cannot be read any more: the page reads it at `/__imageflow/template`. `count` tells one time from the next. */
  templateChanged: named('AppTemplateChanged', z.object({ count: int })),
};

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

type EventTypes<T extends Record<string, z.ZodType>> = { [K in keyof T]: z.infer<T[K]> };
export type AppAsks = AskTypes<typeof appAsks>;
export type PageAsks = AskTypes<typeof pageAsks>;
export type PageEvents = EventTypes<typeof pageEvents>;
export type AppEvents = EventTypes<typeof appEvents>;
export type EditBarReport = z.infer<typeof editBarReport>;

/** What the Swift types are written from (scripts/page-protocol-swift.mjs). */
export function pageProtocolDocument() {
  const requests = (side: 'App' | 'Page' | 'Render', table: Asks) => Object.entries(table).map(([kind, { params, result }]) => {
    const name = side + 'Asks' + kind[0].toUpperCase() + kind.slice(1);
    if (!types.has(params)) types.add(params, { id: name });
    return { kind, name, result: types.get(result)!.id };
  });
  const asked = { appAsks: requests('App', appAsks), pageAsks: requests('Page', pageAsks), renderAsks: requests('Render', renderAsks) };
  const events = (table: Record<string, z.ZodType>) => Object.entries(table).map(([kind, state]) => ({ kind, state: types.get(state)!.id }));
  const { schemas } = z.toJSONSchema(types, { uri: (id) => id });
  return { version: pageProtocolVersion, maxMessage: maxPageMessage, maxRequests: maxPageRequests, timeoutMs: pageRequestTimeoutMs,
    types: schemas as Record<string, object>, errors: [...pageErrorCodes],
    ...asked,
    pageEvents: events(pageEvents), appEvents: events(appEvents) };
}
