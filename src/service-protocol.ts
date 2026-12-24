// Every message between the native app and its document service, as one schema (#542). Nothing here knows how the
// messages travel or which host answers them: the Mac app speaks them as JSON lines to a Node process (mac/service),
// and another host may serve the same operations without either.
//
// The app's Swift types are generated from this file (`npm run generate:protocol`), and TypeScript infers its types
// from it, so a shape is written here and nowhere else.
//
// Either side sends requests, each under an ID of its own choosing, and answers the other's under the ID they came
// with; the two directions count separately. Several may be in flight. A request is answered exactly once, also one
// that was cancelled (as soon as it has stopped), and a cancel for an unknown or answered ID does nothing. Events are
// sent unasked. A line that cannot be read fails its own request, or is logged and dropped when it names none.
//
// The app's first request is `hello` with the protocol version it speaks. A side that does not speak the other's
// version refuses it: the service answers nothing but `hello`, and the app does not open the book.
import { z } from 'zod';

/** Raise it when a message changes in a way the other side of an older build would not understand. */
export const protocolVersion = 11;

/** The types that have a name of their own, which the generated code gives them too. */
const types = z.registry<{ id: string }>();
function named<T extends z.ZodType>(id: string, schema: T): T {
  types.add(schema, { id });
  return schema;
}

// ── What the operations are about ────────────────────────────────────────────────────────────────────────────────

const int = z.int();
const string = z.string();
const boolean = z.boolean();
const number = z.number();
const page = z.enum(['left', 'right']);

/** One JSON value of a template parameter. */
const parameterValue = named('ParameterValue', z.union([boolean, number, string, z.null()]));
const parameterValues = z.record(string, parameterValue);
/** Shows a section or field only while every named key's value is one the clause lists. */
const condition = z.record(string, z.array(parameterValue)).nullable();

const history = named('BookHistory', z.object({
  canUndo: boolean, canRedo: boolean, undo: string.optional(), redo: string.optional(),
  /** Why the history is empty although the book had steps. */
  reset: z.enum(['sync-pull', 'outside-change']).optional(),
}));

// The thumbnail sidebar's view of the book.
const sidebarSheetLabel = named('SidebarSheetLabel', z.object({ pages: string, name: string }));
const sidebarSheetActions = named('SidebarSheetActions', z.object({
  add: boolean, duplicate: boolean, delete: boolean, up: boolean, down: boolean, start: boolean, end: boolean,
}));
const sidebarSheetLayouts = named('SidebarSheetLayouts', z.object({
  current: string.nullable(), choices: z.array(z.object({ id: string, label: string })),
}));
const sidebarBookInfo = named('SidebarBookInfo', z.object({
  title: string, pages: int, spreads: int,
  /** 'laid-out' the format has an exterior cover, which the book always has, in a layout (the default one while the
   * book chose none); 'none' the format has no exterior cover, so the sidebar lists no cover entry. */
  cover: z.enum(['laid-out', 'none']),
  /** The cover layout's label; null without a cover. */
  coverLabel: string.nullable(),
}));
const sidebarState = named('SidebarState', z.object({
  /** The sheets in order; the exterior cover is ".cover". */
  ids: z.array(string), movable: z.array(boolean), swappable: z.array(boolean), canUndo: boolean, canRedo: boolean,
  /** One per sheet, in `ids` order, as are `actions` and `layouts`. */
  labels: z.array(sidebarSheetLabel).optional(),
  actions: z.array(sidebarSheetActions).optional(),
  layouts: z.array(sidebarSheetLayouts).optional(),
  book: sidebarBookInfo.optional(),
}));

// The asset strip's view of the book.
const assetPlace = named('AssetPlace', z.object({
  /** What a person reads, such as "Page 3". */
  label: string,
  /** The sidebar's sheet index, for Go to Page. */
  sheet: int,
}));
const sourceStatus = {
  /** 'available', or why the source cannot be read (`missing`, `unapproved`, `denied`, `unreadable`, `offline`,
   * `needs-sign-in`). */
  sourceState: string.nullable().optional(),
  sourceProblem: string.nullable().optional(),
  /** The repairs the source's provider offers while it is unavailable: 'locate', 'locate-folder', 'launch', 'allow'. */
  repairs: z.array(string).optional(),
  /** The source's preview is being fetched: a photo of another provider that has none yet shows as loading, not unreadable. */
  sourcePending: boolean.optional(),
};
const photoAsset = named('PhotoAsset', z.object({
  id: string, title: string, fileName: string,
  /** A local thumbnail file, decoded straight from disk. */
  thumbnailPath: string.nullable(),
  /** The readable original on disk, for Quick Look. */
  originalPath: string.nullable(),
  rating: int.nullable(),
  /** 'pick' or 'reject'. */
  flag: string.nullable(),
  /** Where the photo is placed, such as "Page 3"; "Not placed" otherwise. */
  usage: string,
  unused: boolean,
  /** Width divided by height, when known. */
  aspectRatio: number.nullable(),
  color: string.nullable().optional(),
  favorite: boolean.optional(),
  /** `package`, `linked`, `lightroom` or `photos`. */
  provider: string.nullable().optional(),
  ...sourceStatus,
  /** The mark kinds the photo's provider declares (`stars`, `flag`, `color`, `heart`). */
  properties: z.array(string).optional(),
  keywords: z.array(string).optional(),
  caption: string.nullable().optional(),
  /** Capture wall time `YYYY-MM-DDTHH:MM:SS`; null when undated. */
  captured: string.nullable().optional(),
  capturedEstimated: boolean.optional(),
  importIndex: int.optional(),
  places: z.array(assetPlace).optional(),
}));
const textAsset = named('TextAsset', z.object({
  id: string, title: string, fileName: string, excerpt: string, words: int,
  originalPath: string.nullable(), usage: string, unused: boolean,
  provider: string.nullable().optional(),
  ...sourceStatus,
  importIndex: int.optional(),
  places: z.array(assetPlace).optional(),
}));
/** A file of a file parameter, such as a GPX track. */
const fileAsset = named('FileAsset', z.object({
  id: string, fileName: string, originalPath: string.nullable(), usage: string, unused: boolean,
  provider: string.nullable().optional(),
  ...sourceStatus,
  places: z.array(assetPlace).optional(),
}));
const assetState = named('AssetState', z.object({
  photos: z.array(photoAsset), texts: z.array(textAsset),
  files: z.array(fileAsset).optional(),
  /** The extensions the template's file parameters accept. */
  fileTypes: z.array(string).optional(),
  /** The book's identity for per-book view settings (not the handle of an open book). */
  book: string.optional(),
  importMode: z.enum(['copy', 'link']).optional(),
}));

// The layout picker's view of one sheet.
const layoutChoice = named('LayoutChoice', z.object({
  /** The layout's ID, or '__blank__' for the blank page a full facing sheet can split off. */
  id: string,
  label: string,
  /** False when the tile is shown for context only; a switch refuses it. */
  allowed: boolean,
  span: z.enum(['spread', 'page']),
  /** What switching would do; empty when it changes nothing. */
  consequence: string,
  aspectRatio: number,
}));
const layoutsState = named('LayoutsState', z.object({
  spreadId: string,
  page: page.nullable(),
  current: string.nullable(),
  previewKey: string,
  /** One page on the render origin that draws every choice's tile. */
  batchRenderURL: string,
  choices: z.array(layoutChoice),
}));

// The Inspector's view of one sheet.
const parameterField = named('ParameterField', z.object({
  key: string,
  scope: z.enum(['spread', 'document', 'box', 'attached']),
  label: string,
  description: string.nullable(),
  kind: z.enum(['boolean', 'number', 'string', 'enum', 'color', 'file', 'unsupported']),
  value: parameterValue,
  defaultValue: parameterValue.nullable(),
  min: number.optional(), max: number.optional(), step: number.optional(), unit: string.optional(),
  options: z.array(named('ParameterOption', z.object({ value: string, label: string }))).optional(),
  multiline: boolean.optional(),
  when: condition,
  /** The shared edit path of a selected photo's box or attached field (`boxes.hero.caption`). */
  path: string.optional(),
}));
const parameterSection = named('ParameterSection', z.object({
  title: string.nullable(), description: string.nullable(), when: condition, fields: z.array(parameterField),
}));
const familyChoiceGroup = named('FamilyChoiceGroup', z.object({
  family: string,
  label: string,
  /** The variant tag this control chooses by. */
  tag: string,
  current: string,
  options: z.array(named('FamilyChoiceOption', z.object({
    value: string, label: string,
    /** The layout to switch to, keeping the other axes' current values. */
    definition: string,
  }))),
}));
const formatChoices = named('FormatChoices', z.object({
  current: string,
  /** A saved format the template no longer declares. */
  missing: string.nullable().optional(),
  options: z.array(z.object({ id: string, label: string })),
}));
const documentEditorEntry = named('DocumentEditorEntry', z.object({ id: string, label: string }));
/** One thing a sheet shows: a photo box, a text box, a photo set with its items, or an element. */
const spreadContentItem = named('SpreadContentItem', z.object({
  id: string,
  /** 'photo', 'markdown', 'photoSet' or 'element'; the app adds 'text' for the inline texts it finds on the page. */
  kind: string,
  label: string,
  value: string,
  page: page.nullable(),
  source: string.optional(),
  get items() { return z.array(spreadContentItem).optional(); },
  overLimit: boolean.optional(),
  edits: z.array(string).optional(),
  occurrence: int.optional(),
}));
const selectedPhotoState = named('SelectedPhotoState', z.object({
  spreadId: string,
  page: page.nullable(),
  box: string,
  /** The layout the box is of: with the photo, what a change of the box was meant for. */
  layout: string.optional(),
  label: string,
  readOnly: boolean,
  photo: z.object({ id: string, name: string }).nullable(),
  caption: z.object({ text: string, printed: boolean }).nullable(),
  values: parameterValues,
  documentValues: parameterValues.optional(),
  boxSections: z.array(parameterSection),
  attachedSections: z.array(parameterSection),
}));
const inspectorState = named('InspectorState', z.object({
  spreadId: string,
  page: page.nullable(),
  /** The layout whose settings these are. */
  layout: string.optional(),
  title: string,
  readOnly: boolean,
  familyChoices: z.array(familyChoiceGroup),
  sections: z.array(parameterSection),
  /** The sheet's resolved layout settings, and the book's, for the `when` clauses of their fields. */
  values: parameterValues,
  documentValues: parameterValues.optional(),
  contents: z.array(spreadContentItem).optional(),
  /** 'On this spread', 'On this page' or 'On the cover'. */
  contentsTitle: string.optional(),
  /** Null when the template has one fixed format. */
  formats: formatChoices.nullable().optional(),
  documentEditors: z.array(documentEditorEntry).optional(),
  /** When the request named the box whose photo is being edited. */
  selectedPhoto: selectedPhotoState.optional(),
}));

/** The book as a whole: its title, whether it has a cover, and the print size of its sheets. */
const bookInfo = named('BookInfo', z.object({
  title: string,
  hasCover: boolean,
  /** The service edits the user's book where it is, not a disposable copy. */
  editsInPlace: boolean.optional(),
  /** What the editor page keys its text backups by (`summary.viewKey`): it stays with the book when the folder moves. */
  draftKey: string.optional(),
  formatLabel: string.optional(),
  sheetWidthMM: number.optional(),
  sheetHeightMM: number.optional(),
}));

// The long jobs.
const exportProgress = named('ServiceProgress', z.object({
  text: string, done: int.optional(), total: int.optional(), cancel: boolean.optional(),
}));
const jobIssue = named('JobIssue', z.object({ message: string, code: string.optional() }));
const findingPlace = named('FindingPlace', z.object({
  spread: string.optional(), cover: boolean.optional(), page: string.optional(), box: string.optional(),
  where: string.optional().meta({ swift: 'place' }),
  /** A place in a file of the book, such as `template/index.tsx`. */
  path: string.optional(), line: int.optional(), column: int.optional(),
}));
const checkReport = named('CheckReport', z.object({
  state: string.optional(),
  revision: string.nullable().optional(),
  issues: z.array(named('CheckFinding', z.object({
    code: string.optional(), stage: string.optional(), severity: string, message: string, suggestion: string.optional(),
    location: findingPlace.optional(), occurrences: z.array(findingPlace).optional(),
    /** A picture from sites the user has not allowed. */
    needsPermission: boolean.optional(),
  }))).optional(),
}));

const lightroomConnection = named('LightroomConnection', z.object({ catalog: string.optional(), plugin: string }));
const lightroomSelection = named('LightroomSelection', z.object({
  catalog: string, photos: z.array(z.object({ uuid: string, name: string.optional() })),
}));
/** A photo of another provider, without a file the host could name. */
const photoLocator = named('PhotoLocatorEntry', z.strictObject({
  provider: z.enum(['photos', 'lightroom']),
  cloud: string.optional(), local: string.optional(), catalog: string.optional(), uuid: string.optional(), name: string.optional(),
}));

// Apple Photos, through the app (ADR 0013): the plain Node service has no app bundle, so PhotoKit answers there.
/** The app's access to the Photos library, as `desktop/photos-library.ts` names it. */
const photosAccess = z.enum(['authorized', 'notDetermined', 'denied', 'restricted', 'limited', 'unsupported-system', 'unsupported-build']);
/** A photo's facts as PhotoKit reports them (`PhotosFacts` of desktop/photos-library.ts); times in ms since 1970. */
const photosFact = named('PhotosFact', z.object({
  width: int, height: int, created: number.optional(), latitude: number.optional(), longitude: number.optional(),
  /** The UTC offset the photo was taken at, in minutes, and whether it is only this Mac's guess. */
  offsetMinutes: number.optional(), offsetGuessed: boolean.optional(),
  /** The last edit or revert; null (or absent, where the system does not say) for a photo never edited. */
  adjusted: number.nullable().optional(),
  base: z.enum(['raw', 'compressed']).optional(), caption: string.optional(), keywords: z.array(string).optional(),
  filename: string.optional(), type: string.optional(), favorite: boolean.optional(),
}));

// ── Results ──────────────────────────────────────────────────────────────────────────────────────────────────────

const hello = named('HelloResult', z.object({
  protocolVersion: int,
  /** A folder the service made for this run, where the app hosts hidden pages: the only one the app prints into, and
   * where it puts what a preview's page sends. */
  printFolder: string.optional(),
}));
const openedBook = named('OpenedBook', z.object({
  /** The handle every later request and event names the book by. */
  book: string,
  /** The editor page the app's browser loads, and the name of the session cookie its render origin requires. */
  url: string,
  cookieName: string,
  /** Render URLs of every sheet at `revision`, for the app to capture. */
  previews: z.array(string),
  sidebar: sidebarState,
  revision: string,
  history,
  assets: assetState.optional(),
  info: bookInfo.optional(),
}));
const openedSheet = named('OpenedSheet', z.object({
  /** Where the sheet is. Of a followed book, in `revision`, the one the editor drew it from. */
  sheet: int,
  /** Of a followed book: the spread that is open. */
  spread: string.optional(),
  revision: string.optional(),
}));
const finishedSheet = named('FinishedSheet', z.object({
  /** Where the finished sheet is now. */
  sheet: int,
  preview: string.optional(),
  sidebar: sidebarState,
  revision: string.optional(),
  affectedSpreadIDs: z.array(string),
  history: history.optional(),
  assets: assetState.optional(),
}));
const reloadedBook = named('ReloadedBook', z.object({
  templateHash: string.optional(), revision: string.optional(), history: history.optional(),
  assets: assetState.optional(), info: bookInfo.optional(),
}));
/** The followed book as the service shows it now. */
const followedBook = named('FollowedBook', z.object({
  /** What the render URLs name it by: the revision that was sent, or an ID of the service's own where that revision was
   * shown already and is drawn differently now (a `reload` of it). */
  revision: string,
  /** Render URLs of every sheet, as `OpenedBook.previews`. */
  previews: z.array(string),
  /** The book's files were read again, rather than only its two manifests taken over. */
  reloaded: boolean,
  /** Another one than before: the template changed, and with it what `getDefaultDeclarations` answers. */
  templateHash: string.optional(),
}));
/** How the book stands after a command that can change it. */
const bookEdit = named('BookEdit', z.object({
  /** The sheet the selection goes to. */
  sheet: int,
  previews: z.array(string),
  sidebar: sidebarState,
  revision: string,
  /** The sheets whose rendered output the change can have touched. */
  affectedSpreadIDs: z.array(string),
  history,
  assets: assetState.optional(),
  info: bookInfo.optional(),
  layouts: layoutsState.optional(),
  inspector: inspectorState.optional(),
  /** For the status bar: what an import or a repair finished with, or why the template could not be read. */
  message: string.optional(),
}));
/** `followed`: of a book the app edits itself, the app's own revision that the state is of; `revision` names the drawing. */
const sheetLayouts = named('SheetLayouts', z.object({ sheet: int, layouts: layoutsState, revision: string.optional(), followed: string.optional() }));
const sheetInspector = named('SheetInspector', z.object({ sheet: int, inspector: inspectorState, revision: string.optional(), followed: string.optional() }));
const bookAssets = named('BookAssets', z.object({ assets: assetState.optional(), revision: string.optional() }));
const lightroomStatus = named('LightroomStatus', z.object({
  /** Absent while the plugin is not connected. */
  lightroom: lightroomConnection.optional(),
}));
const selectedInLightroom = named('SelectedInLightroom', z.object({ selection: lightroomSelection }));
const notice = named('ServiceNotice', z.object({ message: string.optional() }));
/** A finished render, staged until the app commits or discards it, or a cancelled one. */
const exportResult = named('ExportResult', z.object({
  token: string.optional(), path: string.optional(), warnings: z.array(jobIssue).optional(),
  errors: z.array(jobIssue).optional(), cancelled: boolean.optional(),
}));
const savedExport = named('SavedExport', z.object({ saved: string }));
const discardedExport = named('DiscardedExport', z.object({ discarded: boolean }));
const defaultDeclarations = named('DefaultDeclarations', z.object({
  readFor: z.literal('defaultFormat'),
  /** Which format that is, by the template itself: "default" where it declares only one. */
  defaultFormatId: string,
  /** The JSON of the declarations (`TemplateInfo`, src/desktop.ts), as a text: the order of the layouts counts. */
  declarations: string,
  /** The template they are of, as `FollowedBook` and `bookChanged` name it. */
  templateHash: string.optional(),
}));
const bookInfoResult = named('BookInfoResult', z.object({ info: bookInfo.optional() }));
const pong = named('PingResult', z.object({ message: string }));

/** How a photo of a followed book is now, in a library (Apple Photos, Lightroom Classic) or in a file, as the app has it. */
const pictureReport = named('HandedPicture', z.strictObject({
  /** `pending`: its preview is on its way. The others but `available` say why the photo cannot be read now; its last preview shows it. */
  state: z.enum(['available', 'pending', 'missing', 'unreadable', 'denied', 'offline', 'unapproved']),
  /** The JSON text of its entry in `assets-meta.json`, whose `digest` names its preview in the shared store; the app stores the preview before
   * it says so here. Of a `pending` photo it only lays the photo out. */
  fact: string.optional(),
  problem: string.optional(),
  /** The preview is from before the photo's latest edit. */
  outOfDate: boolean.optional(),
  /** When its file was last changed, as an ISO instant: the date of a photo that does not say when it was taken. */
  modified: string.optional(),
}));
/** By photo ID. */
const pictureReports = z.record(string, pictureReport);
/** The plugin that is connected to the app; none without `catalog`. */
const lightroomPlugin = named('LightroomPluginState', z.strictObject({
  catalog: z.strictObject({ id: string, name: string.optional() }).optional(), version: string.optional(),
}));
const picturesTaken = named('PicturesTaken', z.object({}));
const lightroomAnswer = named('LightroomAnswer', z.object({ result: string }));

// What the app answers of Apple Photos, and the acknowledgement of what it reports.
const photosAccessResult = named('PhotosAccessResult', z.object({ status: photosAccess }));
const photosIdentifiers = named('PhotosIdentifiers', z.object({ identifiers: z.array(string.nullable()) }));
const photosFactsResult = named('PhotosFactsResult', z.object({ facts: z.array(photosFact.nullable()) }));
const photosImageResult = named('PhotosImageResult', z.object({ width: int, height: int }));
const photosDone = named('PhotosDone', z.object({}));
const editingDone = named('EditingDone', z.object({}));

// Hidden pages: the app's browser engine runs template code for the service, in pages that are never shown.
const hiddenPageReply = named('HiddenPageReply', z.object({
  /** What the script evaluated to. Absent with `failure`. */
  value: string.optional(),
  /** 'timeout' the job passed its deadline; 'crashed' the page's renderer ended; 'closed' the page is gone;
   * 'too-large' the value was over the limit and was not read; 'failed' the page did not load or the script threw.
   * After 'timeout', 'crashed' and 'closed' the app has closed the page. */
  failure: z.enum(['timeout', 'crashed', 'closed', 'too-large', 'failed']).optional(),
  message: string.optional(),
}));
const hiddenPageClosed = named('HiddenPageClosed', z.object({}));
const bookTrustAnswer = named('BookTrustAnswer', z.object({
  /** The user chose to trust the book's template with the sites it declares. Anything else, a dismissed question
   * included, is false. */
  trusted: boolean,
}));
const pageResource = named('PageResource', z.object({
  status: int,
  headers: z.record(string, string),
  /** The body: a file the app reads in pieces, or, for a small one that exists only in the service's memory, base64. */
  path: string.optional(),
  body: string.optional(),
}));

/** What the app's hidden page for a preview loads, and what it may reach. */
const previewPage = named('PreviewPage', z.object({
  /** The render URL on the host name the page is answered under. */
  url: string,
  /** The origins the page may also reach over the network, as the book's template declares them (ADR 0006). */
  network: z.array(string),
}));
const previewReleased = named('PreviewReleased', z.object({}));

// ── Operations ───────────────────────────────────────────────────────────────────────────────────────────────────

/** An operation on one open book: its requests carry the handle `openBook` answered. */
const onBook = <P extends z.ZodRawShape, R extends z.ZodType>(params: P, result: R) =>
  ({ params: z.strictObject(params), result, book: true as const });
const withoutBook = <P extends z.ZodRawShape, R extends z.ZodType>(params: P, result: R) =>
  ({ params: z.strictObject(params), result, book: false as const });

// Sheet indices count the cover, where the book has one, at 0.
const sheet = int;
/** A command that names the spread it means by ID: it is refused when `sheet` no longer holds that spread, and when the
 * book's files changed from outside after `revision`, the latest the sender has seen. */
const spreadEdit = { sheet, spread: string, revision: string.optional() };
const pageEdit = { sheet, page: page.optional(), revision: string.optional() };
/** The photo box being edited on the canvas, and the marked edit paths attached to it. */
const selectedBox = { spread: string, box: string, attached: z.array(string) };
const sheetOnly = { sheet };

/** What the app asks of the document service. */
export const serviceOperations = {
  /** `hiddenPages`: the app has an engine that runs them, so the service asks for its pages there. */
  hello: withoutBook({ protocolVersion: int, hiddenPages: boolean.optional(),
    /** The app reads the Photos library for the service, and this is its access now (`photosStatus` reports changes); the
     * service then asks the app for the library's answers (`photosFacts` and the like) instead of using PhotoKit itself. */
    photos: photosAccess.optional() }, hello),
  /** `follow`: a book the app edits itself, which the service then only reads (mac/README.md, "Following a book the app
   * edits"). It is opened where it is, without the writer lock; every operation that would change it is refused, and
   * `history` in any answer says nothing. `folder` is its absolute path and `approvals` the text of what the user allowed
   * it on this Mac (`approvals.json`); without it no linked original is read. `templateBundle` is the file the app keeps the compiled
   * template in; without it the service bundles `template/` itself. Without `follow` the service opens the book
   * its environment names, or a copy of the starter.
   *
   * `pictures`: the app reads the photos of this book, in libraries and in files, and this is how they are now, by ID. The service then connects to no
   * library, opens and watches no photo that is a file, asks for no preview and evicts none: it shows what it is handed here and by `showPictures`. It
   * watches no linked text or parameter file either: the app has it read them again (`reload`). Only for an export it reads the files, and asks the app
   * for the originals in libraries (`lightroomJob`, `photosImage`); the first also for what the user does with Lightroom by a command. */
  openBook: withoutBook({ follow: z.strictObject({ folder: string, approvals: string.optional(),
    pictures: z.strictObject({ reports: pictureReports, lightroom: lightroomPlugin }).optional(), templateBundle: string.optional() }).optional() }, openedBook),
  /** Hands over a followed book after a change: the whole text of project.json and photos.json, whether or not they are
   * written yet. `revision` names this state in every render URL from now on: a lower-case UUID (the routes take 36
   * hexadecimal digits and hyphens), and a new one for every state; any other is refused. A follow that is refused
   * leaves the state before it.
   *
   * The service reads the book's other files again by itself where the manifests name a source it has not read: one
   * that is new, points elsewhere, or came back by Undo. `reload` asks for it where they cannot tell: a file under
   * template/ or the content of a text, picture or file changed. It may repeat the last revision with the same texts. It
   * reads the disk, so a file the app itself changes must be saved before, and a source whose file a later save brings
   * is missing until a follow after that save. It also asks again for previews that failed.
   * `approvals`, when they changed, also reads again; a text that cannot be read is refused, and a refused follow leaves
   * the approvals before it, so the app hands them over again.
   *
   * `templateBundle` goes with `reload`: the compiled template, as in `openBook`, for this load and those after it. A
   * `reload` without it has the service bundle `template/`.
   *
   * `order` counts the app's states up. A follow whose `order` is not above that of the last one accepted is refused,
   * unless it repeats that revision. */
  followBook: onBook({ revision: string, order: int.optional(), project: string, photos: string, approvals: string.optional(), reload: boolean.optional(),
    templateBundle: string.optional() }, followedBook),
  /** Hands over how photos are now, of a book opened with `pictures`: those named, the others stay. The book is not read again: only
   * the sheets that show these photos are drawn anew (`bookChanged`, which comes before the answer). */
  showPictures: onBook({ reports: pictureReports }, picturesTaken),
  /** Mounts the sheet in the embedded editor. Of a followed book `spread` names it, and is required: `sheet` is then not
   * looked at, since an edit handed over meanwhile can move the sheets. It opens in the book of the follows sent before
   * this, and is refused if a later one has removed it. */
  openSheet: onBook({ sheet, spread: string.optional() }, openedSheet),
  /** Saves and unmounts the live sheet. */
  finishSheet: onBook(sheetOnly, finishedSheet),
  reloadBook: onBook({}, reloadedBook),
  /** `assets: false` leaves the book's assets out of the answer, whose size grows with its photos. */
  getSidebar: onBook({ sheet, assets: boolean.optional() }, bookEdit),
  moveSpread: onBook({ ...spreadEdit, target: int }, bookEdit),
  swapSpreadPages: onBook(spreadEdit, bookEdit),
  undo: onBook(spreadEdit, bookEdit),
  redo: onBook(spreadEdit, bookEdit),
  addSpread: onBook(spreadEdit, bookEdit),
  duplicateSpread: onBook(spreadEdit, bookEdit),
  deleteSpread: onBook(spreadEdit, bookEdit),
  moveSpreadToStart: onBook(spreadEdit, bookEdit),
  moveSpreadToEnd: onBook(spreadEdit, bookEdit),
  changeFormat: onBook({ ...spreadEdit, format: string }, bookEdit),
  getLayouts: onBook({ sheet, page: page.optional() }, sheetLayouts),
  switchLayout: onBook({ ...pageEdit, definition: string }, bookEdit),
  getInspector: onBook({ sheet, page: page.optional(), spread: string.optional(), box: string.optional(),
    attached: z.array(string).optional() }, sheetInspector),
  setParameter: onBook({ ...pageEdit, key: string, value: parameterValue, scope: z.enum(['spread', 'document']).optional() }, bookEdit),
  /** Sets a box parameter or attached field of the selected photo. */
  setSelectedParameter: onBook({ ...pageEdit, ...selectedBox, path: string, value: parameterValue }, bookEdit),
  replacePhoto: onBook({ ...pageEdit, ...selectedBox, photo: string }, bookEdit),
  getAssets: onBook({}, bookAssets),
  /** What the book's template declares in its default format, whatever format the book chose. It answers for the follows
   * sent before it and does not wait for a sheet that is opening. It fails with what is wrong with the template, or after
   * the time a template has to load (30 s, `declarationsLoadMs` in mac/service/pages.ts). */
  getDefaultDeclarations: onBook({}, defaultDeclarations),
  getBookInfo: onBook({}, bookInfoResult),
  importFiles: onBook({ sheet, paths: z.array(string), mode: z.enum(['copy', 'link']).optional(),
    kind: z.enum(['photo', 'markdown', 'file']).optional(), accept: z.array(string).optional() }, bookEdit),
  importPhotos: onBook({ sheet, locators: z.array(photoLocator) }, bookEdit),
  retrySources: onBook(sheetOnly, bookEdit),
  locateSource: onBook({ sheet, key: string, path: string }, bookEdit),
  locateSourcesInFolder: onBook({ sheet, folder: string }, bookEdit),
  removeSources: onBook({ sheet, keys: z.array(string) }, bookEdit),
  renameSource: onBook({ sheet, key: string, name: string }, bookEdit),
  createText: onBook({ sheet, name: string }, bookEdit),
  getLightroomConnection: onBook({}, lightroomStatus),
  getLightroomSelection: onBook({}, selectedInLightroom),
  showInLightroom: onBook({ keys: z.array(string) }, notice),
  launchLightroom: onBook({}, notice),
  /** Renders a print PDF. It stays in flight while the book renders, sends `exportProgress` meanwhile and can be
   * cancelled. */
  exportBook: onBook({ surface: z.enum(['content', 'cover']).optional() }, exportResult),
  commitExport: onBook({ token: string, path: string }, savedExport),
  discardExport: onBook({ token: string }, discardedExport),
  /** Runs the authoring check of the book as its folder has it and answers with the report. It stays in flight while the
   * book renders and can be cancelled, which fails it. One at a time: another waits for the one before it to end.
   *
   * `types`: the app has checked the types of the template, and this is what it found, for the report. `total` counts what
   * `findings` leaves out too. Without it the report says nothing of types. */
  checkBook: onBook({ types: z.strictObject({
    findings: z.array(z.strictObject({ code: string, message: string, typescriptCode: int.optional(), path: string.optional(), line: int.optional(), column: int.optional() })),
    total: int,
  }).optional() }, checkReport),
  /** The app is about to load a sheet preview or a batch of layout previews in the hidden page `page` (a name of its
   * own): `url` is a render URL the service handed out. From now on `pageResource` answers that page for that render
   * and no other, until the next one for the page or `releasePreview`. Not in turn: a command that is under way does
   * not hold previews up. */
  preparePreview: onBook({ page: string, url: string }, previewPage),
  /** The app has closed a preview's page. */
  releasePreview: withoutBook({ page: string }, previewReleased),
  /** A hidden page asks for something. The service answers from the set it keeps for that page and refuses every
   * other URL with an error. It names the page, not the book: a page is read while `openBook` is still in flight.
   * With `upload` the page sends a picture for the picture cache: a file the app wrote in the service's folder (the
   * `printFolder` of `hello`), which the app removes once answered; `type` is its content type. */
  pageResource: withoutBook({ page: string, url: string, upload: string.optional(), type: string.optional() }, pageResource),
  /** Whether the user is editing in the page (inline text, crop or element editor, a parameter popover, a drag): a reload
   * of the page throws that away, so the service holds back the reloads that previews arriving cause, and makes one
   * when the editing ends. The app tells it when this changes, and with `false` when the page goes. */
  editing: withoutBook({ active: z.boolean() }, editingDone),
  /** Another plugin of Lightroom Classic is connected to the app now, or none, for a book opened with `pictures`. */
  lightroomChanged: withoutBook({ lightroom: lightroomPlugin }, picturesTaken),
  /** The app's access to the Photos library changed (the user answered the system prompt). */
  photosStatus: withoutBook({ status: photosAccess }, photosDone),
  /** Photos among those the service asked the app to track (`photosTrack`) changed in the library; `*` stands for all. */
  photosChanged: withoutBook({ locals: z.array(string) }, photosDone),
  /** How far the image request `id` of `photosImage` has come, 0 to 1. */
  photosProgress: withoutBook({ id: int, fraction: number }, photosDone),
};

/** A job on a hidden page: the script's value (a string, or a promise of one) within the deadline and the limit. */
const hiddenPageJob = { page: string, script: string, timeoutMs: int,
  /** The most UTF-16 code units the value may have. */
  maxLength: int };

/** What the document service asks of the app. */
export const appOperations = {
  /** For tests of the direction only: nothing in the product sends it. The app answers with the same message. */
  ping: withoutBook({ message: string }, pong),
  /** Loads `url` in a new hidden page, which keeps it for later jobs under the ID `page`, and runs a first one.
   * The page reaches nothing but what `pageResource` answers for it. */
  openHiddenPage: withoutBook({ ...hiddenPageJob, url: string,
    /** The origins the page may also reach over the network, as the book's template declares them (ADR 0006), such as
     * `https://tiles.example` or `https://*.maps.example`. Without any, it reaches none. */
    network: z.array(string).optional(),
    /** The page will be printed. Only then does the engine print anything of it. */
    print: boolean.optional(),
    /** The most `pageResource` requests the page may make; a book's render needs one per picture. */
    maxRequests: int.optional() }, hiddenPageReply),
  /** Prints a page opened with `print` to a new PDF file at `path`, directly inside the `printFolder` of the `hello`
   * reply; any other path is refused. Margins, header and footer, outline and tags are all off. */
  printHiddenPage: withoutBook({ page: string, path: string, timeoutMs: int,
    paperWidthInches: number, paperHeightInches: number, scale: number,
    preferCSSPageSize: boolean, printBackground: boolean }, hiddenPageReply),
  evaluateHiddenPage: withoutBook(hiddenPageJob, hiddenPageReply),
  /** Also for a page whose `openHiddenPage` has not been answered, or has not arrived: it is not kept. */
  closeHiddenPage: withoutBook({ page: string }, hiddenPageClosed),
  /** Asks the user whether to trust the book's template with the sites it declares (ADR 0006), as a sheet on the book's
   * window: "Trust this book's template?", with Trust This Book and Not Now. The service has opened the book without
   * these sites and goes on without waiting; it answers for them only once the user has chosen. A service serves one book,
   * so the question names none. */
  confirmBookTrust: withoutBook({ origins: z.array(string) }, bookTrustAnswer),
  /** Has the plugin in Lightroom Classic do a job (desktop/lightroom/protocol.ts), of a book opened with `pictures`. `payload` and `result` are the
   * texts of JSON objects. A plugin that is not there, or goes away, fails with code `LIGHTROOM_OFFLINE`. */
  lightroomJob: withoutBook({ job: string, payload: string, timeoutMs: int }, lightroomAnswer),
  /** Asks the system for access to the Photos library (the prompt, once) and answers the status after it. Failures of
   * these requests carry the NSError's `code` (`<domain>:<code>`) and `underlying`, as the PhotoKit addon's do. */
  photosRequestAccess: withoutBook({}, photosAccessResult),
  /** The archival cloud identifier of each local identifier, or null. */
  photosCloudIdentifiers: withoutBook({ locals: z.array(string) }, photosIdentifiers),
  /** This library's local identifier of each archival cloud identifier, or null. */
  photosLocalIdentifiers: withoutBook({ clouds: z.array(string) }, photosIdentifiers),
  /** The facts of each local identifier, or null for one that names no still photo. */
  photosFacts: withoutBook({ locals: z.array(string) }, photosFactsResult),
  /** Writes the photo as it is now (with its edits) to the JPEG `file` the service names, 1400 px on its long edge or at
   * full size. It stays in flight while the photo downloads, is numbered by `id` for `photosProgress`, and is stopped by
   * cancelling the request, which then fails with code `ImageFlowPhotos:3072`. The picture travels as the file. */
  photosImage: withoutBook({ local: string, file: string, full: boolean, id: int }, photosImageResult),
  /** The photos whose changes the app reports from now on (`photosChanged`), replacing the ones before. `generation`
   * counts up: a request older than one applied is ignored. */
  photosTrack: withoutBook({ locals: z.array(string), generation: int }, photosDone),
};

/** While the service loads a book that changed outside the app (`building`), if it failed to (`error`), or once it has,
 * with the book as it now stands. */
const bookChanged = named('BookChanged', z.object({
  building: boolean.optional(),
  /** Only texts, photos or files of the book changed. */
  quiet: boolean.optional(),
  /** Files changed outside the app. Without it the book is the same one, and only what is drawn of its photos, or the sites its
   * template may reach, changed. */
  fromDisk: boolean.optional(),
  /** The sheets drawn differently since the last of these events, by ID; all of them where it is absent. */
  redraw: z.array(string).optional(),
  error: string.optional(),
  revision: string.optional(),
  /** Of a followed book: the last `followBook` revision, which this is a new drawing of (a linked picture changed, or a
   * preview came). Absent before the first. Follows overtake this event: one that names an older revision than the app's
   * is out of date, and what changed is in the answers for the newer one. */
  followed: string.optional(),
  /** As in `FollowedBook`: any load of the book can bring a changed template. */
  templateHash: string.optional(),
  previews: z.array(string).optional(),
  sidebar: sidebarState.optional(),
  history: history.optional(),
  assets: assetState.optional(),
  info: bookInfo.optional(),
}));

/** How far the previews of photos that are not files (Apple Photos, Lightroom Classic) have come, which the service
 * fetches in the background after a book opens or its photos change; absent `done` and `total` once none is being
 * fetched. The book loads again as they come (`bookChanged`). */
const previewProgress = named('PreviewProgress', z.object({ done: int.optional(), total: int.optional() }));

/** Of a followed book: what the service learned of its photos, by ID, each as the JSON text of its entry in
 * `assets-meta.json`. The app keeps them there; the service writes nothing into such a book. */
const photoFacts = named('PhotoFacts', z.object({ facts: z.record(string, string) }));

/** What the service tells the app unasked. Each concerns one book and carries its handle. */
export const serviceEvents = {
  bookChanged,
  previewProgress,
  photoFacts,
  exportProgress,
};

// ── Envelope ─────────────────────────────────────────────────────────────────────────────────────────────────────

const requestID = z.int().min(1);
const errorInfo = named('ServiceError', z.object({
  message: string,
  /** `<domain>:<code>` of the error behind it, where it has one (Apple Photos' requests). */
  code: string.optional(),
  /** The network error an iCloud download failed with, such as `NSURLErrorDomain:-1009`. */
  underlying: string.optional(),
}));
export const requestLine = named('RequestLine', z.strictObject({
  kind: z.literal('request'), id: requestID, op: string, book: string.optional(), params: z.unknown(),
}));
export const responseLine = named('ResponseLine', z.strictObject({
  kind: z.literal('response'), id: requestID, result: z.unknown().optional(), error: errorInfo.optional(),
}));
export const eventLine = named('EventLine', z.strictObject({
  kind: z.literal('event'), event: string, book: string.optional(), data: z.unknown(),
}));
export const cancelLine = named('CancelLine', z.strictObject({ kind: z.literal('cancel'), id: requestID }));
export const envelope = z.discriminatedUnion('kind', [requestLine, responseLine, eventLine, cancelLine]);
export type Envelope = z.infer<typeof envelope>;

// ── Types ────────────────────────────────────────────────────────────────────────────────────────────────────────

export type ServiceOperation = keyof typeof serviceOperations;
export type ServiceParams<K extends ServiceOperation> = z.infer<(typeof serviceOperations)[K]['params']>;
export type ServiceResult<K extends ServiceOperation> = z.infer<(typeof serviceOperations)[K]['result']>;
export type AppOperation = keyof typeof appOperations;
export type AppParams<K extends AppOperation> = z.infer<(typeof appOperations)[K]['params']>;
export type AppResult<K extends AppOperation> = z.infer<(typeof appOperations)[K]['result']>;
export type ServiceEvent = keyof typeof serviceEvents;
export type ServiceEventData<K extends ServiceEvent> = z.infer<(typeof serviceEvents)[K]>;

export type ParameterValue = z.infer<typeof parameterValue>;
export type BookHistory = z.infer<typeof history>;
export type SidebarSheetLabel = z.infer<typeof sidebarSheetLabel>;
export type SidebarSheetActions = z.infer<typeof sidebarSheetActions>;
export type SidebarSheetLayouts = z.infer<typeof sidebarSheetLayouts>;
export type SidebarBookInfo = z.infer<typeof sidebarBookInfo>;
export type SidebarState = z.infer<typeof sidebarState>;
export type AssetPlace = z.infer<typeof assetPlace>;
export type PhotoAsset = z.infer<typeof photoAsset>;
export type TextAsset = z.infer<typeof textAsset>;
export type FileAsset = z.infer<typeof fileAsset>;
export type AssetState = z.infer<typeof assetState>;
export type LayoutChoice = z.infer<typeof layoutChoice>;
export type LayoutsState = z.infer<typeof layoutsState>;
export type ParameterField = z.infer<typeof parameterField>;
export type ParameterSection = z.infer<typeof parameterSection>;
export type FamilyChoiceGroup = z.infer<typeof familyChoiceGroup>;
export type FormatChoices = z.infer<typeof formatChoices>;
export type SpreadContentItem = z.infer<typeof spreadContentItem>;
export type SelectedPhotoState = z.infer<typeof selectedPhotoState>;
export type InspectorState = z.infer<typeof inspectorState>;
export type BookInfo = z.infer<typeof bookInfo>;
export type CheckReport = z.infer<typeof checkReport>;
export type LightroomConnection = z.infer<typeof lightroomConnection>;
export type LightroomSelection = z.infer<typeof lightroomSelection>;

/** The whole protocol as JSON Schema, for generating another language's types. */
export function protocolDocument() {
  const operations = (table: Record<string, { params: z.ZodType; result: z.ZodType; book: boolean }>) =>
    Object.entries(table).map(([name, { params, result, book }]) => {
      const paramsType = name[0].toUpperCase() + name.slice(1) + 'Params';
      if (!types.has(params)) types.add(params, { id: paramsType });
      return { name, book, params: paramsType, result: types.get(result)!.id };
    });
  const toService = operations(serviceOperations);
  const toApp = operations(appOperations);
  const events = Object.entries(serviceEvents).map(([name, data]) => ({ name, data: types.get(data)!.id }));
  const { schemas } = z.toJSONSchema(types, { uri: (id) => id });
  return { version: protocolVersion, types: schemas as Record<string, object>, toService, toApp, events };
}
