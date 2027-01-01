// Types for the `imageflow` module that ImageFlow provides to templates at runtime (template contract 1).
// ImageFlow keeps this file in sync with the app; edit your template, not this file.

// Lengths and print format

export type Length = { value: number; unit: 'mm' | 'pt' | 'in' };
export function mm(value: number): Length;
export function pt(value: number): Length;
export function inch(value: number): Length;

/** Insets of a format with facing pages: `outside` is the edge away from the fold, `binding` the edge at it. */
type Insets = { top: Length; bottom: Length; outside: Length; binding: Length };
/** Insets of a format without facing pages, named by the page's own edges. */
type PageInsets = { top: Length; bottom: Length; left: Length; right: Length };
/**
 * The pages a layout occupies. `'spread'` is two facing pages. `'page'` is one page in page-local coordinates: either
 * side of facing pages, a single page at a book end, or the unit of a format without facing pages.
 */
export type Span = 'spread' | 'page';
export type Resolution = { min: number; target: number; max: number };

type FormatOutput = {
  container: 'pdf';
  colorSpace: 'sRGB';
  transparency: 'allow' | 'forbid';
  /** Effective photo resolution in ppi. Below `min` blocks print export; export downsamples to `max`. */
  resolution?: Resolution;
  minTextSize?: Length;
  /** Maximum size in bytes of the PDF this format exports: the content PDF, or the cover PDF for a cover format. */
  maxFileSize?: number;
};
/** A format with facing pages: layouts are designed as spreads. */
export type FacingFormat = {
  label: string;
  trim: { width: Length; height: Length };
  bleed: Insets;
  safe: Insets;
  structure: {
    /** Default `true`. */
    facingPages?: true;
    delivery: 'pages' | 'spreads';
    ends: 'single-pages' | 'inside-covers';
    pageCount: { min: number; max: number; step: 2 | 4 };
  };
  output: FormatOutput;
};
/**
 * A format without facing pages, such as a wall calendar, cards or posters: every unit is one page, designed, checked
 * and exported on its own. Layouts use `span: 'page'`. Included in the contract-1 baseline.
 */
export type SinglePageFormat = {
  label: string;
  trim: { width: Length; height: Length };
  bleed: PageInsets;
  safe: PageInsets;
  structure: {
    facingPages: false;
    pageCount: { min: number; max: number; step: 1 | 2 | 4 };
  };
  output: FormatOutput;
};
export type PrintFormat = FacingFormat | SinglePageFormat;

export type CoverOutput = FormatOutput;
export type CoverWidths = { spine: Length; flaps?: { back: Length; front: Length } };
export type CoverFormat = {
  kind: 'wrap';
  height: Length;
  panels: { back: Length; front: Length };
  widths: { kind: 'fixed'; value: CoverWidths } |
    { kind: 'page-bands'; bands: { from: number; to: number; value: CoverWidths }[] };
  outer: { kind: 'bleed' | 'wrap'; insets: PageInsets };
  safe: { back: PageInsets; spine: PageInsets; front: PageInsets };
  flaps?: { safe: { back: PageInsets; front: PageInsets } };
  foldAvoidance?: { back: Length; front: Length };
  output: CoverOutput;
};
export type CoverRegion = 'backFlap' | 'back' | 'spine' | 'front' | 'frontFlap';
export type ResolvedCover = {
  outerKind: 'bleed' | 'wrap';
  /** Millimetres from the top-left of trim, including negative coordinates for the outer allowances. */
  sheet: Rect; trim: Rect;
  regions: Record<'back' | 'spine' | 'front', Rect> & Partial<Record<'backFlap' | 'frontFlap', Rect>>;
  safe: Partial<Record<CoverRegion, Rect | null>>;
  folds: number[];
  avoid: Rect[];
  output: CoverOutput;
};

/** One length for every side, or `{ all, ...sides }` where the named sides override `all`, or all four sides. */
export type InsetsShorthand = Length | (Partial<Insets> & { all: Length }) | Insets;
/** `InsetsShorthand` with the side names of a format without facing pages. */
export type PageInsetsShorthand = Length | (Partial<PageInsets> & { all: Length }) | PageInsets;
type FormatOptions = {
  label: string;
  trim: { width: Length; height: Length };
  /** Defaults to `{ container: 'pdf', colorSpace: 'sRGB', transparency: 'allow' }`; given fields replace these. */
  output?: Partial<FormatOutput>;
};
type FacingFormatOptions = FormatOptions & {
  /** Default `true`. */
  facingPages?: true;
  bleed: InsetsShorthand;
  safe: InsetsShorthand;
  pageCount: { min: number; max: number; step: 2 | 4 };
  /** Default `'pages'`. */
  delivery?: 'pages' | 'spreads';
  /** Default `'single-pages'`, or `'inside-covers'` when `delivery` is `'spreads'`. */
  ends?: 'single-pages' | 'inside-covers';
};
type SinglePageFormatOptions = FormatOptions & {
  facingPages: false;
  bleed: PageInsetsShorthand;
  safe: PageInsetsShorthand;
  pageCount: { min: number; max: number; step: 1 | 2 | 4 };
  /** Formats without facing pages have no delivery choice: every page is its own PDF page. */
  delivery?: never;
  /** Formats without facing pages have no book ends. */
  ends?: never;
};
/**
 * Builds a complete `PrintFormat` with less repetition: insets take one length for every side, and `ends`, `delivery`
 * and the PDF output basics have defaults. The result is an ordinary, fully specified `PrintFormat`. It describes
 * geometry, not a printer product: copy page counts, resolution and file limits from your printer's specification.
 *
 *     printFormat({ label: 'Square · 20 × 20 cm', trim: { width: mm(200), height: mm(200) },
 *       bleed: { all: mm(3), binding: mm(0) }, safe: mm(12), pageCount: { min: 24, max: 120, step: 2 } })
 *
 * With `facingPages: false` every unit is one page and the insets use `left` and `right`:
 *
 *     printFormat({ label: 'Wall calendar · A4', trim: { width: mm(210), height: mm(297) }, facingPages: false,
 *       bleed: mm(3), safe: mm(8), pageCount: { min: 13, max: 13, step: 1 } })
 */
export function printFormat(options: SinglePageFormatOptions): SinglePageFormat;
export function printFormat(options: FacingFormatOptions): FacingFormat;
export function printFormat(options: FacingFormatOptions | SinglePageFormatOptions): PrintFormat;

type Millimeters = {
  trim: { width: number; height: number };
  /** Width of one PDF page with its bleed. */
  pageWidth: number;
  /** Width of the sheet a layout draws on, with bleed: the spread, or the page without facing pages. */
  spreadWidth: number;
  outputWidth: number;
  height: number;
  resolution?: Resolution;
};
/** The print format in millimetres, as passed to `render`. Check `facingPages` before reading side-specific insets. */
export type ResolvedFormat =
  | Millimeters & { facingPages: true; bleed: { top: number; bottom: number; outside: number; binding: number };
    safe: { top: number; bottom: number; outside: number; binding: number } }
  | Millimeters & { facingPages: false; bleed: { top: number; bottom: number; left: number; right: number };
    safe: { top: number; bottom: number; left: number; right: number } };

// Parameters

type Common = {
  label: string;
  /**
   * Plain help text, up to 1000 characters (trimmed, not empty): what the value means, which way it goes and when to
   * change it, such as `'Higher values zoom in; 1 shows the whole route.'`. Agents read it in the authoring context and
   * MCP inspection; the editor shows it only as the field's hover tooltip, unless a `controls` entry gives the field
   * its own description. It changes no default, constraint or saved value. Use `unit` for units.
   */
  description?: string;
};
type Numeric = { min?: number; max?: number; step?: number; unit?: string };
export type BooleanParameter = Common & { type: 'boolean'; default: boolean;
  /** On a photo box: whether the box prints its photo's caption. The app then offers the caption beside it, and switches it on for a photo's first caption. */
  shows?: 'caption' };
/**
 * A string. `markdown: 'inline'` lets its value carry inline formatting: `**bold**`, `*italic*` and `~~strikethrough~~`
 * (escape a literal marker with a backslash, `\*`). `ctx.Text` then shows it as `<strong>`, `<em>` and `<s>`, which
 * the template styles with CSS, and the inline editor converts markers as they are typed and offers Cmd+B, Cmd+I and
 * Cmd+Shift+X. `maxLength` counts the visible characters, not the markers. Nothing else is Markdown: `#`, `_`, links
 * and HTML are shown as typed. `ctx.params` holds the saved string with its markers; show it with `<FormattedText>`.
 */
export type StringParameter = Common & { type: 'string'; default: string; multiline?: boolean; maxLength?: number; placeholder?: string; markdown?: 'inline' };
export type IntegerParameter = Common & Numeric & { type: 'integer'; default: number };
export type NumberParameter = Common & Numeric & { type: 'number'; default: number };
export type EnumParameter = Common & { type: 'enum'; default: string; options: readonly string[]; labels?: Record<string, string> };
/** A `#rrggbb` colour. */
export type ColorParameter = Common & { type: 'color'; default: string };
/** An ISO date such as `2027-03-01`. With `precision: 'month'` the editor picks a month and stores its first day. */
export type DateParameter = Common & { type: 'date'; default: string; min?: string; max?: string; precision?: 'day' | 'month' };
/**
 * A file the user adds to the project, such as a GPX track. The value is the file's ID, or `''` when none is assigned;
 * read the content with `file(id)`. `accept` lists lowercase extensions such as `'.gpx'`.
 */
export type FileParameter = Common & { type: 'file'; default: ''; accept: readonly string[] };
/** A parameter that can be a field of a list item. */
export type ScalarParameter = BooleanParameter | StringParameter | IntegerParameter | NumberParameter | EnumParameter | ColorParameter | DateParameter |
  FileParameter;
/** The value of a list item in a list's `default`. Missing fields take their defaults; a missing `id` is given one. */
export type ListItemInput = { id?: string } & Record<string, string | number | boolean>;
/**
 * A list of flat items, such as a map's GPX tracks, each with the fields declared in `item`. `render` reads an array
 * of items, each with its stable `id` and every field resolved. The user adds, removes, duplicates and reorders items;
 * `min` and `max` bound how many there are. See *List parameters* in docs/template-api.md.
 *
 *     tracks: p.list({ label: 'Tracks', item: { track: p.file({ label: 'GPX track', accept: ['.gpx'] }),
 *       colour: p.color({ label: 'Colour', default: '#c0392b' }) }, max: 12 })
 */
export type ListParameter = Common & { type: 'list'; item: Record<string, ScalarParameter>; min?: number; max?: number;
  default: readonly ({ id: string } & Record<string, string | number | boolean>)[] };
export type Parameter = ScalarParameter | ListParameter;
export type Parameters = Record<string, Parameter>;

type ScalarValue<P> =
  P extends { type: 'boolean' } ? boolean :
  P extends { type: 'integer' | 'number' } ? number :
  P extends { type: 'enum'; options: readonly (infer O)[] } ? O :
  string;
/** One item of a list as `render` and editors read it: its stable `id` and the value of every field. */
export type ListItemValue<I> = { id: string } & { [K in keyof I]: ScalarValue<I[K]> };
export type ParameterValue<P> =
  P extends { type: 'list'; item: infer I } ? ListItemValue<I>[] :
  ScalarValue<P>;
export type ParameterValues<P> = { [K in keyof P]: ParameterValue<P[K]> };

type Options<P extends Parameter> = Omit<P, 'type'>;
/**
 * Checks a list's default items: each field takes the value type its `item` declares, such as one of an enum's
 * options, and fields `item` does not declare are rejected.
 */
type DefaultItemsChecked<D, I> = {
  [N in keyof D]: { [F in keyof D[N]]: F extends 'id' ? string : F extends keyof I ? ScalarValue<I[F]> : never } };
/** Rejects option names the parameter type does not have, such as `mutliline`, which ImageFlow would ignore. */
type Known<O, Allowed> = O & { [K in Exclude<keyof O, keyof Allowed>]: never };
type EnumKeys<C> = `${Extract<keyof C, string | number>}`;
export const p: {
  boolean<const O extends Options<BooleanParameter>>(options: Known<O, Options<BooleanParameter>>): O & { type: 'boolean' };
  string<const O extends Options<StringParameter>>(options: Known<O, Options<StringParameter>>): O & { type: 'string' };
  integer<const O extends Options<IntegerParameter>>(options: Known<O, Options<IntegerParameter>>): O & { type: 'integer' };
  number<const O extends Options<NumberParameter>>(options: Known<O, Options<NumberParameter>>): O & { type: 'number' };
  enum<const T extends string>(options: Common & { options: readonly T[]; default: NoInfer<T>; labels?: Partial<Record<T, string>> }):
    Common & { options: readonly T[]; default: T; labels?: Partial<Record<T, string>>; type: 'enum' };
  /** Keys become string values in JavaScript enumeration order (array index keys first). Use arrays for an explicit order. */
  enum<const C extends Record<string, string>>(options: Common & { options: C; default: NoInfer<EnumKeys<C>> }):
    Common & { options: EnumKeys<C>[]; default: EnumKeys<C>; labels: C; type: 'enum' };
  color<const O extends Options<ColorParameter>>(options: Known<O, Options<ColorParameter>>): O & { type: 'color' };
  date<const O extends Options<DateParameter>>(options: Known<O, Options<DateParameter>>): O & { type: 'date' };
  file<const O extends Omit<FileParameter, 'type' | 'default'>>(options: Known<O, Omit<FileParameter, 'type' | 'default'>>): O & { type: 'file'; default: '' };
  /** A list of flat items. Starts empty unless `default` lists items; item fields are the other parameter types. */
  list<const O extends Common & { item: Record<string, ScalarParameter>; min?: number; max?: number; default?: readonly ListItemInput[] }>(
    options: Known<O, Common & { item: unknown; min?: number; max?: number; default?: unknown }> & { item: ParametersChecked<O['item']>;
      default?: DefaultItemsChecked<O['default'], O['item']> }):
    Omit<O, 'default'> & { type: 'list'; default: ({ id: string } & Partial<ListItemValue<O['item']>>)[] };
};

// Editing UI

/** A value `when` compares a parameter with. An array matches any of its values. */
export type ConditionValue = string | number | boolean | readonly (string | number | boolean)[];
/**
 * Shows a control or group only while the named parameters of the same scope have these values (all must match).
 * A hidden control keeps its saved value; validation and project commands are unaffected.
 */
export type Condition<K extends string = string> = { [P in K]?: ConditionValue };
/**
 * One entry of `controls`: a parameter ID, a parameter with presentation options, or a titled group.
 *
 *     controls: ['show', { group: 'Stamp', when: { show: true }, controls: ['text', { parameter: 'tilt', label: 'Rotation' }] }]
 */
export type ControlItem<K extends string = string> =
  | K
  | { parameter: K; label?: string; description?: string; when?: Condition<K> }
  | { group: string; description?: string; controls: readonly ControlItem<K>[]; when?: Condition<K> };
/**
 * Arranges the generated controls of a scope's parameters: their order, groups, labels, descriptions and
 * conditions. Without `controls`, every parameter gets a control in declaration order. A parameter left out gets no
 * control but keeps its value, validation and project commands; use that for values only a custom editor or an
 * agent sets.
 */
export type Controls<K extends string = string> = readonly ControlItem<K>[];

// Declarations

/**
 * A photo or Markdown box. `bar` chooses which of its parameters show in the row of its edit bar (the toolbar under the
 * page of a selected photo or a Markdown box), and in which order: `bar: ['fit', 'caption']`. Every other parameter goes
 * under More settings, in its usual order; `bar: []` shows none in the row. A named parameter is skipped while `when`
 * hides it. Without `bar`, the first four switches, numbers and choices of up to four show. The row takes four at a
 * time, and only those kinds; anything else named stays under More settings, with a Book check warning. Elements take
 * `bar` too: the bar of an inline editor takes any number of any type, an element without an editor has a row like a
 * box's, and one whose editor opens as a dialog has no bar. A `bar` on a cover layout's box
 * needs `requires: ['cover-box-bar']`.
 */
export type BoxDeclaration = { type: 'photo' | 'markdown'; label: string; parameters?: Parameters; flowOrder?: number; composition?: string; controls?: Controls; bar?: readonly string[] };
/**
 * A photo set: an ordered list of photos, for spread and page layouts. Each item has the set's `parameters`. The layout
 * shows the first `max` items; the Book check warns when the set has fewer than `min` or more than `max`. Declare it
 * with `box.photoSet`.
 */
export type PhotoSetDeclaration = { type: 'photoSet'; label: string; parameters?: Parameters; min?: number; max?: number; controls?: Controls; bar?: readonly string[] };
/**
 * Props of a template-supplied element editor. `values` holds all of the element's parameters with the draft
 * applied, including changes in the dialog's generated controls as the user makes them, so the editor can preview
 * the whole element; `set` applies the editor's own parameters. Each change is validated and undoable.
 * `commit` finishes typing and closes;
 * `cancel` closes without applying unfinished typing. Neither reverts earlier applied changes.
 *
 * Type the props from the element's declaration, so a misspelt parameter or a wrong value fails type checking:
 *
 *     const route = { track: p.file({ ... }), zoom: p.number({ ... }) };
 *     function RouteEditor({ values, set, Control }: ElementEditorProps<typeof route, 'track' | 'zoom'>) { ... }
 *
 * `P` is the element's parameters, `K` the ones this editor lists in `editor.parameters` (default: all of `P`), and
 * `D` the template's document parameters (default: untyped), `S` the layout's parameters, and `SK` the IDs the
 * editor lists in `spread`. Annotate inline editors in the same way. Without type arguments the props stay untyped.
 */
export type ElementEditorProps<P extends Parameters = Parameters, K extends keyof P & string = keyof P & string, D extends Parameters = Parameters,
  S extends Parameters = Parameters, SK extends keyof S & string = keyof S & string> = {
  values: ParameterValues<P>;
  /** Changes some of this editor's own parameters in the draft. Other keys and invalid values are ignored and reported. */
  set: EditorFunction<K, EditorChanges<P, K>, void>;
  /** All layout parameters, including drafts of those this editor owns. */
  spread: ParameterValues<S>;
  /** Changes only the layout parameters this editor lists in `spread`, in the same draft as `set`. */
  setSpread: EditorFunction<SK, EditorChanges<S, SK>, void>;
  /** The document settings, as `context.document`: current while the editor is open. */
  document: ParameterValues<D>;
  /** The format, as `context.format`: it follows a format change while the editor is open. */
  format: ResolvedFormat;
  /** The spread the editor was opened from, as `render` sees it, kept current while the editor is open. */
  context: EditorContext<SpreadDeclaration, D>;
  readOnly: boolean;
  commit(): void;
  cancel(): void;
  /** Where the editor is shown: `'inline'` on the page, in the element's frame, or `'dialog'` in the editor panel. */
  presentation: EditorPresentation;
  /**
   * Inline, the page keeps showing its artwork until the editor has drawn: call this while mounting with what it
   * still loads (a map's first tiles, an image), and the editor replaces the artwork once that settles, after a few
   * seconds at most. Does nothing in the panel or after the editor appeared.
   */
  waitUntil(until: Promise<unknown>): void;
  /**
   * ImageFlow's own control for one of this editor's parameters, bound to the draft: the same text field, slider,
   * choice or file chooser the generated controls use, including importing a file. Compose it with your own UI:
   * `<Control parameter="track" />`. `scope="spread"` names one of the layout parameters the editor declares in
   * `spread`: `<Control parameter="heading" scope="spread" />`.
   */
  Control: EditorFunction<K, ControlProps<P, K, { scope?: 'element' }>, ImageFlowElement>
    & EditorFunction<SK, ControlProps<S, SK, { scope: 'spread' }>, ImageFlowElement>;
  /**
   * Lets the user import a file into the project, offering these extensions, and resolves to its file ID (or
   * undefined when they cancel). Assign it with `set` to save the assignment immediately; the
   * imported file stays in the project. `file(id)` reads it at once.
   */
  importFile(accept: readonly string[]): Promise<string | undefined>;
};
/** The item field names of a list parameter, or never for other parameters. */
type ListFields<T> = T extends { type: 'list'; item: infer I } ? keyof I & string : never;
/**
 * The props of `Control` for each parameter. For a list parameter, `itemId` and `field` together name one field of
 * one item, by the item's `id`, instead of the whole list: `<Control parameter="tracks" itemId={track.id} field="track" />`
 * offers that track's file chooser and import. Other parameters take neither.
 */
type ControlProps<P, K extends string, Extra> = K extends K ? { parameter: K; label?: string } & Extra & (
  | { itemId?: undefined; field?: undefined }
  | ([ListFields<P[K & keyof P]>] extends [never] ? never : { itemId: string; field: ListFields<P[K & keyof P]> })) : never;
/**
 * Typed props are checked strictly against the declaration, so an editor typed for `'zoon'` cannot be the editor of
 * an element that owns `'zoom'`. Untyped props (`K` is `string`) stay compatible with every declaration.
 */
type EditorChanges<P extends Parameters, K extends keyof P & string> = [K] extends [never] ? Record<string, never> : Partial<Pick<ParameterValues<P>, K>>;
type EditorFunction<K extends string, A, R> = string extends K ? { bivariant(argument: A): R }['bivariant'] : (argument: A) => R;
type ParametersOf<T> = T extends { parameters?: infer P } ? P extends Parameters ? P : {} : {};
type EditorSpreadKeys<T> = T extends { editor: { spread: readonly (infer K extends string)[] } } ? K : never;
type EditorKeys<T> = T extends { editor?: { parameters: readonly (infer K)[] } } ? K & string : never;
/**
 * An element's own editor for some of its parameters, shown in ImageFlow's non-modal editor panel. It runs in a sandboxed
 * frame with the template's CSS. The panel shows the element's other parameters below it as generated controls,
 * so the whole element is edited in one place, with changes applied as they happen.
 */
export type ElementEditor<K extends string = string, P extends Parameters = Parameters, Owned extends keyof P & string = K & keyof P & string,
  D extends Parameters = Parameters, S extends Parameters = Parameters, OwnedSpread extends keyof S & string = keyof S & string> = {
  label?: string;
  /** The element's own parameters this editor edits. */
  parameters: readonly K[];
  /** Layout parameters saved with the element in one edit; each belongs to one editor and has no sidebar control. */
  spread?: readonly (keyof S & string)[];
  component: EditorFunction<Owned, ElementEditorProps<P, Owned, D, S, OwnedSpread>, ImageFlowNode>;
  /**
   * `'inline'` edits on the page: the component runs in the element's own frame, at its printed size and position, in
   * place of its artwork, and the element's other parameters appear in a toolbar under the canvas. A rotated or
   * skewed element, or one too small to use, opens in the panel instead. Default `'dialog'`: the editor panel.
   */
  presentation?: EditorPresentation;
};
/** Where an editor is shown: `'dialog'`, the editor panel, or `'inline'`, on the page. */
export type EditorPresentation = 'dialog' | 'inline';
/**
 * The read-only view of the book an editor is opened from: the values `render` reads for that spread (its
 * parameters, the document's, boxes with their photos' metadata, elements, page numbers, the book's anchors and
 * spreads (`book`) and the format), plus the spread's ID and layout. It follows the book while the editor stays open: reordering spreads,
 * another photo, a changed document setting or format refresh it. The editor's own draft is applied to it: an
 * element editor's element values and owned layout parameters, or a document editor's own document parameters. Markdown boxes'
 * `text` is null, since flow positions are known only to the book render. Pure helpers that take
 * `Pick<RenderContext, 'pageNumbers' | 'book' | 'document'>` serve `render` and editors alike. Opened from the exterior cover,
 * it is what the cover layout's `render` reads: `pageNumbers` is empty, `spread` is `'.cover'`, and element bounds are in the
 * cover's trim coordinates.
 */
export type EditorContext<S extends SpreadDeclaration = SpreadDeclaration, D extends Parameters = Parameters> =
  Pick<RenderContext<S, D>, 'params' | 'document' | 'boxes' | 'pageNumbers' | 'format' | 'formatId' | 'book' | 'spread' | 'layout' | 'side'> & {
    /** Actual rendered bounds in trim coordinates (mm). Null while the current page is pending or the element is hidden. */
    elements: SpreadDeclaration extends S ? Record<string, { params: Values; rect: Rect | null }>
      : { [K in keyof RenderContext<S, D>['elements']]: RenderContext<S, D>['elements'][K] & { rect: Rect | null } };
  };
/**
 * What a layout's `title` reads: the values `render` reads that place the page in the book (its parameters, the
 * document's, boxes with their photos' metadata, page numbers, the book's anchors and spreads (`book`) and the format),
 * plus the spread's ID and layout, without anything drawn. Pure helpers that take
 * `Pick<RenderContext, 'pageNumbers' | 'book' | 'document'>` serve `render`, editors and `title` alike.
 */
export type TitleContext<S extends SpreadDeclaration = SpreadDeclaration, D extends Parameters = Parameters> =
  Pick<RenderContext<S, D>, 'params' | 'document' | 'boxes' | 'pageNumbers' | 'format' | 'formatId' | 'book' | 'spread' | 'layout' | 'side'>;
/**
 * Props of a document editor. `values` holds only the editor's own document parameters (`K`), with the draft
 * applied, and `set` changes them. Every other setting is read from `context`, the spread the editor was opened
 * from, which follows the book while the editor is open. `format` is `context.format`. Included in the contract-1 baseline.
 *
 *     function MarkedDays({ values, set, context }: DocumentEditorProps<typeof documentParameters, 'markedDates'>) { ... }
 */
export type DocumentEditorProps<D extends Parameters = Parameters, K extends keyof D & string = keyof D & string> = {
  values: ParameterValues<Pick<D, K>>;
  /** Changes some of this editor's own document parameters in the draft. Other keys and invalid values are ignored and reported. */
  set: EditorFunction<K, EditorChanges<D, K>, void>;
  context: EditorContext<SpreadDeclaration, D>;
  format: ResolvedFormat;
  readOnly: boolean;
  commit(): void;
  cancel(): void;
  /** Where the editor is shown: `'inline'` over the marked node it was opened from, or `'dialog'` in the editor panel. */
  presentation: EditorPresentation;
  /**
   * Inline, the page keeps showing its artwork until the editor has drawn: call this while mounting with what it
   * still loads (a map's first tiles, an image), and the editor replaces the artwork once that settles, after a few
   * seconds at most. Does nothing in the panel or after the editor appeared.
   */
  waitUntil(until: Promise<unknown>): void;
  /** ImageFlow's own control for one of this editor's parameters, bound to the draft. */
  Control: EditorFunction<K, ControlProps<D, K, {}>, ImageFlowElement>;
  importFile(accept: readonly string[]): Promise<string | undefined>;
};
/**
 * An editor for document parameters, declared in the template's `editors`. A node marked only with parameters it
 * owns, such as `ctx.edit('document.markedDates')`, opens it in ImageFlow's editor panel with that spread's
 * `context`; its parameters get no control in the template controls. Each document parameter belongs to one editor.
 */
export type DocumentEditor<D extends Parameters = Parameters, K extends keyof D & string = keyof D & string> = {
  label?: string;
  /** The document parameters this editor edits. */
  parameters: readonly K[];
  component: EditorFunction<K, DocumentEditorProps<D, K>, ImageFlowNode>;
  /**
   * `'inline'` edits on the page, in the frame of the marked node the editor was opened from, in place of that node.
   * Default `'dialog'`: the editor panel.
   */
  presentation?: EditorPresentation;
};
export type ElementDeclaration = { label: string; parameters?: Parameters; controls?: Controls; bar?: readonly string[]; editor?: ElementEditor };
export type SpreadDeclaration = {
  label: string;
  /** Default `'spread'`, or `'page'` when no format of the template has facing pages. `page()` sets `'page'`. */
  span?: Span;
  /** The sides of facing pages a page layout may be on. Default both. Only with `span: 'page'`. */
  sides?: readonly ('left' | 'right')[];
  parameters?: Parameters;
  controls?: Controls;
  boxes?: Record<string, BoxDeclaration | PhotoSetDeclaration>;
  elements?: Record<string, ElementDeclaration>;
  /** The layout family this layout is a variant of: a key of the template's `layoutFamilies`. */
  family?: string;
  /** Tags that tell this variant apart from the others in its family, such as `{ size: '3x3' }`. Pickers read them. */
  variant?: VariantTags;
};

// Layout families

/** Template-defined tags of a layout variant. ImageFlow gives them no meaning; a family's picker reads them. */
export type VariantTags = Record<string, string | number | boolean>;
export type LayoutVariant = { id: string; label: string; variant: VariantTags };
/**
 * Props of a layout family's controls. `current` is the chosen layout; `saved` is the spread's saved layout.
 * `choose` immediately applies another variant as one undoable layout switch; `find` returns the variant whose
 * tags include all the given ones. The controls appear beside the selected spread's other settings.
 * `commit` applies the current choice; `cancel` leaves the controls without reverting applied choices.
 */
export type LayoutPickerProps = {
  variants: readonly LayoutVariant[];
  current: string;
  saved: string;
  choose(id: string): void;
  find(tags: VariantTags): string | undefined;
  document: Values;
  format: ResolvedFormat;
  readOnly: boolean;
  commit(): void;
  cancel(): void;
};
/**
 * A family's picker as ImageFlow's own segmented choice, drawn by the app at once: one option per variant, told apart by
 * the variant tag `tag`, with `options` naming each tag value, in order. Every variant needs the tag, with a value of its
 * own that `options` names, such as `{ tag: 'size', options: { '2x2': '2 × 2', '3x3': '3 × 3' } }`.
 */
export type VariantChoice = { tag: string; options: Record<string, string> };
/**
 * One axis of a multi-axis picker: a segmented choice by the variant tag `tag`, drawn under `label`. Choosing an option
 * picks the variant with that value of `tag` that keeps the other axes' current values (the closest one when none has
 * them all), so give every combination of axis values its own variant.
 */
export type VariantAxis = VariantChoice & { label: string };
/**
 * Layouts that are variants of one design, such as a 2×2 and a 3×3 photo grid. Each variant is an ordinary layout
 * that names the family with `family`; variants must have the same `span`. With a `picker`, the sidebar shows the
 * family as one preview and its controls first among the selected spread's settings; without one, it shows each
 * variant. A picker is a `choice` (preferred: the app draws it), `choices` (one segmented choice per tag, for variants told
 * apart by several tags, such as a size and a style) or, for choices tags cannot express, a `component`.
 *
 * A `component` is an enhancement: ImageFlow's desktop app draws it, and a host that cannot run template components in
 * its panel (one without the `picker-components` capability) is to draw the axes instead. Declare them beside the
 * component as `choices`, with one axis for a single tag. `component` with `choice` is rejected: ImageFlow 1.0 requires
 * exactly one of the two. A 1.0 build ignores `choices` and draws the component, so the template needs no `requires`
 * entry; such a build shows the harmless warning "ImageFlow does not know property choices and ignores it", which suggests
 * renaming `choices` to `choice`. Do not follow that suggestion: a 1.0 build would then fail to load the template. A
 * component alone leaves a host without picker components with one variant of the family.
 */
export type LayoutFamily = {
  label: string;
  picker?: { label?: string } & (
    | { choice: VariantChoice; choices?: never; component?: never }
    | { choices: ReadonlyArray<VariantAxis>; choice?: never; component?(props: LayoutPickerProps): ImageFlowNode }
    | { component(props: LayoutPickerProps): ImageFlowNode; choice?: never; choices?: never });
};
/** Rejects properties a declaration does not have, such as a misspelt `flowOrdr`, in object literals and helpers alike. */
type Exact<T, Allowed> = { [X in Exclude<keyof T, keyof Allowed>]: never };
/** Rejects keys a parameter of its type does not have, such as `mutliline`, also in objects written without `p`. */
type ParametersChecked<P> = { [K in keyof P]: Exact<P[K], Extract<Parameter, { type: P[K] extends { type: infer T } ? T : never }>> };
type OwnParametersChecked<T> = T extends { parameters: infer P } ? { parameters: ParametersChecked<P> } : unknown;
/**
 * Types each element's `controls` and `editor.parameters` with that element's own parameter IDs, and its editor's
 * props with its parameters, the IDs the editor lists, and the document parameters `D`.
 */
type ElementsChecked<E, D extends Parameters = Parameters, S extends Parameters = Parameters> = { [K in keyof E]: { controls?: Controls<ParameterKeys<E[K]>>; bar?: readonly ParameterKeys<E[K]>[];
  editor?: ElementEditor<ParameterKeys<E[K]>, ParametersOf<E[K]>, EditorKeys<E[K]> & keyof ParametersOf<E[K]> & string, D, S, EditorSpreadKeys<E[K]> & keyof S & string> }
  & Exact<E[K], ElementDeclaration> & OwnParametersChecked<E[K]> };
type BoxesChecked<B> = { [K in keyof B]: { controls?: Controls<ParameterKeys<B[K]>>; bar?: readonly ParameterKeys<B[K]>[] } & (B[K] extends { type: 'photo' } ? { composition?: never } : unknown)
  & Exact<B[K], B[K] extends { type: 'photoSet' } ? PhotoSetDeclaration : BoxDeclaration> & OwnParametersChecked<B[K]> };

// Anchors

/**
 * A place other spreads can refer to, such as a chapter opening listed in a table of contents. `side` names the page
 * of a two-page spread (default: its first page); without facing pages it is ignored and the anchor's `side` is
 * `'page'`. Several spreads may declare the same ID; `book.anchors(id)` lists them all.
 */
export type AnchorDeclaration = { id: string; title?: string; side?: 'left' | 'right' };
/** A declared anchor with the book page it is on. */
export type Anchor = { id: string; title?: string; spread: string; page: number; side: 'left' | 'right' | 'page' };
/** A photo box of a spread's current layout, in `BookContext.spreads`. */
export type BookPhotoPlacement = {
  /** The shown page this placement belongs to, when the spread is shown as pages. */
  readonly side?: 'left' | 'right';
  /** The box ID in the spread's current layout, or a photo set item's key: each shown item is a placement of its own. */
  readonly box: string;
  /** The assigned photo's ID, or `null` for an empty box. The same photo placed twice appears in both placements. */
  readonly photoId: string | null;
  /** The photo's metadata, as `ctx.boxes[id].photo`; `null` when the box is empty or its photo is missing from the book. */
  readonly photo: Readonly<Photo> | null;
};
/** One spread of the book, in `BookContext.spreads`. */
export type BookSpread = {
  /** The spread's stable instance ID; it stays the same when spreads move or switch layouts. */
  readonly id: string;
  /** The spread's current layout ID; absent while its pages are shown. */
  readonly layout?: string;
  readonly pages?: Readonly<Partial<Record<'left' | 'right', { readonly layout?: string; readonly photos: readonly BookPhotoPlacement[] }>>>;
  /** Book page numbers: `left` and `right`, only one of them for a single page at a book end, or `number` without facing pages. */
  readonly pageNumbers: Readonly<{ left?: number; right?: number; number?: number }>;
  /** The current layout's photo boxes in declaration order, a photo set's shown items in its place. Content kept from other layouts is not listed. */
  readonly photos: readonly BookPhotoPlacement[];
};
/** A box a text flows through, in `BookText.boxes`. */
export type BookTextPlacement = {
  /** The spread's stable instance ID, as in `BookContext.spreads`; `'.cover'` for a box on the cover. */
  readonly spread: string;
  /** Set on a box on the exterior cover, which holds the whole text on its own and has no page numbers. */
  readonly cover?: true;
  /** The shown page the box is on, when the spread is shown as pages. */
  readonly side?: 'left' | 'right';
  /** The box ID in the layout. */
  readonly box: string;
  /** This box's place in the text's chain, as `text.part` in its render context: 1 where the text starts, and on the cover. */
  readonly part: number;
  /** The book pages of the box's spread, or of its page when the spread is shown as pages; `{}` on the cover. */
  readonly pageNumbers: Readonly<{ left?: number; right?: number; number?: number }>;
};
/** A Markdown source as the book places it, in `BookContext.texts`. */
export type BookText = {
  /** The text's ID in the project, as a source parameter or a spread's box assignment names it. */
  readonly id: string;
  /** The text's name, as `text.title`: for a text that is a file, the file's name. */
  readonly title?: string;
  /** The text's metadata, as `text.meta`: for a Markdown text the fields of its YAML header, `{}` without one. */
  readonly meta: Readonly<TextMeta>;
  /**
   * The boxes the text flows through, in flow order; at least one. A box on the cover (`cover: true`) comes after the
   * pages', so the first box is where the text starts inside the book whenever the book places it there too.
   */
  readonly boxes: readonly BookTextPlacement[];
};
/** The whole book as seen from one spread. */
export type BookContext = {
  /** Number of pages in the book. */
  pageCount: number;
  /**
   * Every spread in book order, with its pages and photo assignments, for photo credits, indexes and contents.
   * Derived from the saved book before any spread renders, so it is the same on every spread, and frozen.
   */
  spreads: readonly BookSpread[];
  /**
   * Every text the book places, in the order the book first shows them, with its header fields and the boxes it
   * flows through. Derived from the saved book before any spread renders, and frozen. A page without a Markdown box
   * reads the header of a nearby text here, such as the places of the story on its facing page.
   */
  texts: readonly BookText[];
  /**
   * The anchor with this ID. Undefined when no spread declares it; the first when several do. The Book check warns
   * about both, on the spread that asked.
   */
  anchor(id: string): Anchor | undefined;
  /** All anchors with this ID, or all anchors, in page order. */
  anchors(id?: string): Anchor[];
  /**
   * The credits the book's spreads declare (`credits` on a layout), each once, with the pages of the spreads that
   * declare it, in the order the book first uses them; for a credits page. Mark the node that prints them with
   * `data-credits` and their IDs, space-separated: the Book check warns (`credit-unprinted`) about a credit the book
   * uses that no page marks.
   */
  credits: readonly Credit[];
};
/**
 * A credit a layout declares, such as the data behind a map. The same `id` from several spreads is one credit; IDs
 * contain no whitespace, as `data-credits` lists them space-separated. `side` credits only that page of a two-page
 * spread, such as an inset map on the right page; without it, both pages. A later declaration of an ID with other
 * `text` or `url` is reported (`credit-conflict`); the book keeps the first.
 */
export type CreditDeclaration = { id: string; text: string; url?: string; side?: 'left' | 'right' };
/** A credit as the book collects it: once, with the pages and spreads that use it. */
export type Credit = { readonly id: string; readonly text: string; readonly url?: string; readonly pages: readonly number[]; readonly spreads: readonly string[] };
/**
 * What a layout's `credits` sees: the spread's saved values, its boxes' and elements' included, and the document's.
 * A photo box has its photo's metadata, such as `credit`, or null when empty.
 */
export type CreditContext<P = Values, D = Values, E = Record<string, { params: Values }>, B = Record<string, { params: Values; photo?: Photo | null; items?: readonly PhotoSetItem[] }>> =
  { params: P; document: D; elements: E; boxes: B };

// Render context

/**
 * A photo's metadata. `width` and `height` are its pixel size, upright. `caption`, `title`, `credit` and `altText`
 * are written by the user. `captured`, `location` and `camera` are read from the photo file's EXIF data when it has
 * them, and are absent otherwise; they are read-only.
 */
export type Photo = {
  width: number; height: number; caption?: string; title?: string; credit?: string; altText?: string;
  /**
   * When the photo was taken. `dateTime` is the camera's local wall-clock time, `YYYY-MM-DDTHH:mm:ss`. `offset` is
   * its UTC offset, such as `'+02:00'`, or `null` when the photo does not record one: the time zone is then unknown,
   * not UTC. Show the local time as it is; `new Date(dateTime + offset)` is the instant only when `offset` is set.
   */
  captured?: { dateTime: string; offset: string | null };
  /** Where the photo was taken, in WGS 84 degrees: latitude −90 to 90 (north positive), longitude −180 to 180 (east positive). */
  location?: { latitude: number; longitude: number };
  /** The camera's make and model as it records them, such as `{ make: 'FUJIFILM', model: 'X-T5' }`. */
  camera?: { make?: string; model?: string };
};
/** A value from a Markdown source's YAML header: what JSON can hold. */
export type TextMetaValue = string | number | boolean | null | TextMetaValue[] | { [key: string]: TextMetaValue };
/** A text's metadata: for a Markdown text the fields of its YAML header, `{}` when it has none. The template checks their shape. */
export type TextMeta = { [key: string]: TextMetaValue };
/**
 * Where a Markdown box sits in the chain of boxes that share its text, and the text's header fields (`meta`), the
 * same for every box of the chain.
 */
export type FlowPosition = { part: number; partCount: number; title?: string; meta: TextMeta };
/** A list item as saved and read without declaration types: its `id` and its field values. */
export type ListItemValues = { id: string; [field: string]: string | number | boolean };
export type Values = Record<string, string | number | boolean | ListItemValues[]>;

type ValuesOf<T> = T extends { parameters: infer P } ? ParameterValues<P> : {};
/**
 * An item of a photo set, as `ctx.boxes[set].items` lists it in saved order. `id` is the item's key: `item` on
 * `ctx.PhotoBox` and `ctx.Caption` takes it, and it names the item's parameters in `ctx.edit` and `ctx.Text`, such as
 * `` `boxes.${item.id}.caption` ``. `params` are the set's parameters with this item's values.
 */
export type PhotoSetItem<P = Values> = { readonly id: string; readonly photo: Photo | null; readonly params: P };
type BoxContext<B> = B extends { type: 'photo' }
  ? { params: ValuesOf<B>; photo: Photo | null }
  : B extends { type: 'photoSet' }
    ? { items: readonly PhotoSetItem<ValuesOf<B>>[] }
    : { params: ValuesOf<B>; text: FlowPosition | null };

type BoxIds<S extends SpreadDeclaration, T extends 'photo' | 'markdown' | 'photoSet'> =
  { [K in keyof S['boxes'] & string]: NonNullable<S['boxes']>[K] extends { type: T } ? K : never }[keyof S['boxes'] & string];
/** Column count of a Markdown box, also as a numeric string such as an enum option `'2'`. */
export type Columns = number | `${number}`;

type ParameterKeys<T> = T extends { parameters?: infer P } ? keyof NonNullable<P> & string : never;
type NestedPaths<Group extends string, R> = { [K in keyof R & string]: `${Group}.${K}.${ParameterKeys<R[K]>}` }[keyof R & string];
/** A box's parameter paths; a photo set's items are named by their keys, which only the saved book knows. */
type BoxPaths<R> = { [K in keyof R & string]: `boxes.${R[K] extends { type: 'photoSet' } ? string : K}.${ParameterKeys<R[K]>}` }[keyof R & string];
/**
 * A parameter that `edit` can point at: `heading`, `document.paper`, `elements.grid.firstWeekday`, or `boxes.hero.showCaption`;
 * for an item of a photo set, `` `boxes.${item.id}.caption` ``.
 */
export type EditPath<S extends SpreadDeclaration = SpreadDeclaration, D extends Parameters = Parameters> =
  | ParameterKeys<S> | `document.${keyof D & string}`
  | NestedPaths<'elements', NonNullable<S['elements']>> | BoxPaths<NonNullable<S['boxes']>>;
type StringKeys<P> = { [K in keyof P & string]: P[K] extends { type: 'string' } ? K : never }[keyof P & string];
type StringParameterKeys<T> = T extends { parameters?: infer P } ? StringKeys<NonNullable<P>> : never;
type NestedStringPaths<Group extends string, R> = { [K in keyof R & string]: `${Group}.${K}.${StringParameterKeys<R[K]>}` }[keyof R & string];
type BoxStringPaths<R> = { [K in keyof R & string]: `boxes.${R[K] extends { type: 'photoSet' } ? string : K}.${StringParameterKeys<R[K]>}` }[keyof R & string];
/** A string parameter that `Text` can show: `heading`, `document.title`, `elements.map.label`, or `boxes.hero.credit`. */
export type TextPath<S extends SpreadDeclaration = SpreadDeclaration, D extends Parameters = Parameters> =
  | StringParameterKeys<S> | `document.${StringKeys<D>}`
  | NestedStringPaths<'elements', NonNullable<S['elements']>> | BoxStringPaths<NonNullable<S['boxes']>>;
/** Attributes returned by `edit`. Spread them onto the node that shows the parameters. */
export type EditMarker = { 'data-edit'?: string };
/** Attributes returned by `issue`. Spread them onto a native node or any platform component, including `Spread`. */
export type IssueMarker = { 'data-issue'?: string; 'data-issue-info'?: string };
/**
 * `decorative` marks a node as ornament, such as display type that deliberately runs off the page or sits behind other
 * type. The Book check skips the text inside it for safe-area, minimum-size, overflow and overlap findings. Print export
 * is unchanged: the page edge still cuts the text. A Markdown box's own text-flow overflow is still reported.
 */
export type Decorative = { decorative?: boolean };
/**
 * Places a platform component at a rectangle in millimetres with absolute positioning: page-local coordinates in page layouts, sheet coordinates in spread layouts. Properties
 * in `style` win over the ones `rect` sets, so `style={{ height: 'auto' }}` lets a heading grow.
 */
type Placement = { rect?: Rect };
/**
 * The language of this part of the book, a BCP 47 tag such as `'de'` or `'en-GB'`, set as its `lang` attribute. It
 * overrides the template's `language` inside the component, for hyphenation (`hyphens: auto`), quotes and `:lang()`.
 * A malformed tag fails the render of the spread with a template error.
 */
export type Language = { lang?: string };
/** HTML tags `Text` can render. */
export type TextTag = 'h1' | 'h2' | 'h3' | 'h4' | 'h5' | 'h6' | 'p' | 'span' | 'div' | 'blockquote' | 'figcaption';
/** HTML container tags `Text` can render when `paragraphs` is set. */
export type ParagraphContainerTag = 'div' | 'blockquote' | 'figcaption';
/**
 * Props of `ctx.Text`. It shows the string parameter's value in an `as` tag (default `p`, or `div` with `paragraphs`)
 * and marks it for editing. With `paragraphs`, a multiline string parameter renders one `<p>` per paragraph (split on
 * blank lines) inside the container, and inline editing edits those `<p>` elements and saves paragraphs joined by `\n\n`.
 * Empty or whitespace-only values inherit `fallback`, without saving it. `fallbackLabel` identifies its source
 * in the editor; `hidden` suppresses the node explicitly. With neither value nor fallback, edit mode shows
 * `placeholder` (default: the parameter's placeholder or label), and export shows an empty node.
 * `presentation="inline"` opts a string parameter into on-page typing (included in the contract-1 baseline), the same word
 * as an editor's `presentation`. Without it, or with `'dialog'`, the node opens the parameter panel. Multiline inline strings default to preserving line breaks; template CSS and `style` take precedence.
 */
export type TextProps<Path extends string = string> = Styling & Placement & IssueMarker & Decorative & Language & {
  parameter: Path; presentation?: EditorPresentation; placeholder?: string; fallback?: string; fallbackLabel?: string; hidden?: boolean;
} & ({ paragraphs?: false; as?: TextTag } | { paragraphs: true; as?: ParagraphContainerTag });
/**
 * Props of `ctx.Caption`. It shows the caption of the photo in photo box `box` in an `as` tag (default `p`) and marks
 * it, so clicking it in the editor types the caption on the page. The caption is the photo's, saved with it and shown
 * wherever it is placed, exactly as Edit Caption… saves it. It renders nothing while the box is empty or while the box's
 * own `shows: 'caption'` switch is off. Empty, the interactive canvas shows `placeholder` (default "Add caption");
 * thumbnails, previews, checks, presentation and export show an empty node. Line breaks show as typed
 * (`white-space: pre-wrap`); template CSS and `style` take precedence.
 */
export type CaptionProps<Box extends string = string> = Styling & Placement & IssueMarker & Decorative & Language & {
  box: Box;
  /** On a photo set, the item whose photo's caption it shows: one of `ctx.boxes[box].items`, by its `id`. Only for a set. */
  item?: string;
  as?: TextTag; placeholder?: string;
};
/**
 * Props of `ctx.PhotoSetTarget`: where photo set `id` takes more photos. In the editor it is a place to drop photos, drawn
 * like an empty photo box; a layout preview shows a photo glyph there. It prints nothing, and thumbnails, the Book check,
 * presentation and export draw nothing.
 */
export type PhotoSetTargetProps<Set extends string = string> = Styling & Placement & { id: Set };

/** A drawn box on the facing page of a split sheet, measured in that page's trim-relative millimetres. */
export type FacingBox = {
  readonly kind: 'photo' | 'markdown';
  /** Measured bounds in the facing page's page-local millimetres (origin at trim top-left). */
  readonly rect: Rect;
  /** Further rectangles of a multi-rect Markdown box, in flow order (including `rect` first). Present only when the box uses `rects`. */
  readonly rects?: readonly Rect[];
  /** Measured bounds of the box's rendered `<ctx.Caption>`, when a caption is drawn. */
  readonly captionRect?: Rect;
  /** Photo metadata (as `ctx.boxes[id].photo`), or `null` when empty or missing. Only on photo boxes. */
  readonly photo?: Readonly<Photo> | null;
  /** Resolved box parameters (defaults applied). */
  readonly params: Values;
};
/** A drawn element on the facing page of a split sheet, measured in that page's trim-relative millimetres. */
export type FacingElement = {
  readonly rect: Rect;
  readonly params: Values;
};
/** The facing page of a split sheet: its layout, resolved parameters, and measured boxes and elements. */
export type FacingPage = {
  readonly layout: string;
  readonly side: 'left' | 'right';
  /** Resolved page layout parameters (defaults applied). */
  readonly params: Values;
  /** Drawn boxes keyed by box ID (or photo set item key). */
  readonly boxes: Readonly<Record<string, FacingBox>>;
  /** Drawn elements keyed by element ID. */
  readonly elements: Readonly<Record<string, FacingElement>>;
};

/** In page layouts, page() is local to ctx.side and spread() throws. Otherwise the format is applied: `ctx.geometry.page('left', 'bleed')`. */
export type BoundGeometry = {
  /** In spread layouts, one page in sheet coordinates. In page layouts, only ctx.side is allowed and coordinates are local to that page. */
  page(side: 'left' | 'right', area?: Area): Rect;
  /** The current page in a page layout (including facing formats), or the page of a format without facing pages: `ctx.geometry.page('safe')`. */
  page(area?: Area): Rect;
  /** Both pages in a spread layout. Its `safe` area keeps only the outer, top and bottom insets. Throws in page layouts and without facing pages. */
  spread(area?: Area): Rect;
  /** Design coordinates on a fixed canvas scaled to this format's trim; see `geometry.design`. */
  design(canvas: { width: number; height: number }): DesignCanvas;
  /** Mirrors a page-local rectangle horizontally across the page's trim width (`trim.width - rect.x - rect.width`). */
  mirror(rect: Rect): Rect;
  inset: typeof geometry.inset;
  grid: typeof geometry.grid;
  css: typeof geometry.css;
};

/**
 * `ctx.geometry` of a page layout: everything but `spread()`, which throws there. Call `page()` without a side: a page
 * layout can be on either one, and naming the facing page throws when the page is drawn, which no type check can see.
 * It can be passed to helpers that take a `BoundGeometry`.
 */
export type PageGeometry = Omit<BoundGeometry, 'spread'> & {
  /** Not in a page layout: it has no spread. Use `page('trim' | 'safe' | 'bleed')`. */
  spread(onlyInSpreadLayouts: never): Rect;
};

/** Where a render is shown: see `RenderContext.view`. More views may be added; compare with a view by name. */
export type RenderView = 'canvas' | 'thumbnail' | 'layout-preview' | 'export';

/** The context passed to `render`, typed from a spread declared with the `spread` builder or `spreadFor`. */
export type RenderContext<S extends SpreadDeclaration = SpreadDeclaration, D extends Parameters = Parameters, G extends BoundGeometry = BoundGeometry> = {
  params: ValuesOf<S>;
  document: ParameterValues<D>;
  /** Each box's values; a photo set's are its `items`, the first `max` in saved order. */
  boxes: { [K in keyof S['boxes']]: BoxContext<S['boxes'][K]> };
  elements: { [K in keyof S['elements']]: { params: ValuesOf<S['elements'][K]> } };
  /** Book page numbers of this spread's pages: `left` and `right`, or `number` for a page without facing pages. */
  pageNumbers: { left?: number; right?: number; number?: number };
  side?: 'left' | 'right' | 'page';
  format: ResolvedFormat;
  /** The chosen key of `formats`, or `'default'` for a template with a single `format`. */
  formatId: string;
  /**
   * This spread's ID, its entry in `book.spreads`, so a layout can find or leave out itself. In a layout preview it is
   * still the selected spread's ID.
   */
  spread: string;
  /** The layout being drawn: the spread's own, or the previewed one in a layout preview. */
  layout: string;
  /**
   * `'edit'` for every render in the editor, `'export'` for print and proof export, presentation, the Book check and
   * MCP artwork. (The Book check is `'export'` here, while `RenderedImage`'s own `mode` tells it apart as `'check'`.)
   */
  mode: 'edit' | 'export';
  /**
   * Where this render is shown, fixed for the whole render. `'canvas'` is the interactive book in the editor, the only
   * place anyone clicks; `'thumbnail'` (the sidebar) and `'layout-preview'` (the Inspector's layouts) are edit-mode
   * renders that show what the page will look like. `'export'` matches `mode === 'export'`. Show editing scaffolding,
   * such as a placeholder that invites a click, only when `view === 'canvas'`. In `'layout-preview'`, a page that leaves
   * out a picture until it has its data may place one with a fixed view: the preview shows the picture last drawn in
   * that layout. Later versions may add views, so compare with a view by name; never switch over the list as complete.
   */
  view: RenderView;
  /**
   * Marks the node that shows these parameters, so clicking it in the editor opens them for editing:
   * `<h2 {...ctx.edit('heading')}>{ctx.params.heading}</h2>`. For a single string parameter, `ctx.Text` is shorter.
   * The marker is invisible and stays in the exported artwork, so the Book check can name the parameter a text shows.
   */
  edit(...paths: EditPath<S, D>[]): EditMarker;
  /**
   * The whole book as seen from this spread: page count, the anchors all spreads declare
   * (`ctx.book.anchor('map')?.page`), and `spreads`, every spread with its pages and placed photos.
   */
  book: BookContext;
  /**
   * The facing page's measured boxes, elements and resolved parameters on a split sheet. Undefined on spread layouts,
   * single pages at a book end, formats without facing pages, beside a blank page, or when both pages read each other
   * (reported as `facing-cycle`). Call only when needed so pages that do not align to the facing page skip the second pass.
   */
  facing(): FacingPage | undefined;
  /** The geometry helpers for this spread's format: `<ctx.PhotoBox id="hero" rect={ctx.geometry.page('left', 'bleed')} />`. */
  geometry: G;
  /**
   * `PhotoBox` limited to this layout's photo box IDs: `<ctx.PhotoBox id="hero" />` fails type checking for unknown IDs.
   * For a photo set, `item` names the item to draw: `<ctx.PhotoBox id="phones" item={item.id} />` for each of
   * `ctx.boxes.phones.items`. A set needs `item`, and a photo box takes none.
   */
  PhotoBox<I extends BoxIds<S, 'photo'> | BoxIds<S, 'photoSet'>>(props: Styling & Placement & EditMarker & IssueMarker & Decorative & {
    id: I;
    /** Renders the photo yourself; `box.params` is typed from this box's declared parameters. See `PhotoRender`. */
    children?: (photo: PhotoRender, box: PhotoBoxState<I extends BoxIds<S, 'photoSet'> ? string : I, ValuesOf<S['boxes'][I]>>) => ImageFlowNode;
  } & (I extends BoxIds<S, 'photoSet'> ? { item: string } : { item?: never })): ImageFlowElement;
  /** `MarkdownBox` limited to this layout's Markdown box IDs. */
  MarkdownBox(props: Styling & Placement & EditMarker & IssueMarker & Decorative & Language & { id: BoxIds<S, 'markdown'>; columns?: Columns; rects?: readonly Rect[]; alignHeads?: boolean }): ImageFlowElement;
  /** `Element` limited to this layout's element IDs. */
  Element(props: Styling & Placement & EditMarker & IssueMarker & Decorative & Language & { id: keyof S['elements'] & string; children?: ImageFlowNode }): ImageFlowElement;
  /**
   * Shows a string parameter and makes it editable by clicking it: `<ctx.Text parameter="heading" as="h2" rect={...} />`.
   * Use `ctx.edit` for nodes that combine several parameters or show more than the value.
   */
  Text(props: TextProps<TextPath<S, D>>): ImageFlowElement;
  /**
   * Shows the caption of a photo box's photo and makes it editable by clicking it, limited to this layout's photo box
   * IDs: `<ctx.Caption box="hero" as="figcaption" rect={...} />`.
   */
  Caption(props: (CaptionProps<BoxIds<S, 'photo'>> & { item?: never }) | (CaptionProps<BoxIds<S, 'photoSet'>> & { item: string })): ImageFlowElement;
  /** Where one of this layout's photo sets takes more photos: `<ctx.PhotoSetTarget id="phones" rect={slot} />`. See `PhotoSetTargetProps`. */
  PhotoSetTarget(props: PhotoSetTargetProps<BoxIds<S, 'photoSet'>>): ImageFlowElement;
};

/** The render context of a spread declared as a plain object, without the `spread` builder. */
export type UntypedRenderContext = {
  params: Values;
  document: Values;
  /** A photo set has `items` (see `PhotoSetItem`) and no `params` of its own. */
  boxes: Record<string, { params: Values; photo?: Photo | null; text?: FlowPosition | null; items?: readonly PhotoSetItem[] }>;
  elements: Record<string, { params: Values }>;
  pageNumbers: { left?: number; right?: number; number?: number };
  side?: 'left' | 'right' | 'page';
  format: ResolvedFormat;
  formatId: string;
  spread: string;
  layout: string;
  mode: 'edit' | 'export';
  view: RenderView;
  edit(...paths: string[]): EditMarker;
  book: BookContext;
  facing(): FacingPage | undefined;
  geometry: BoundGeometry;
  PhotoBox: typeof PhotoBox;
  MarkdownBox: typeof MarkdownBox;
  Element: typeof Element;
  Text(props: TextProps): ImageFlowElement;
  Caption(props: CaptionProps): ImageFlowElement;
  PhotoSetTarget(props: PhotoSetTargetProps): ImageFlowElement;
};

/**
 * What `anchors` reads. A layout's `anchors` function declares the spread's anchors from its saved values; ImageFlow
 * calls it for every spread before rendering, so it must be a pure function of this context: the spread's parameters,
 * the document's and its boxes as `render` sees them, including a Markdown box's `text` with its source's header
 * fields, so an anchor can be named after its text. `spread` is the sheet's ID and `side` the page a page layout is
 * on, as in `render`; `book.texts` lists every text the book places with its header and boxes, so a page without a
 * Markdown box can name its anchor after the text beside it.
 */
export type AnchorContext<P = Values, D = Values, B = Record<string, { params: Values; photo?: Photo | null; text?: FlowPosition | null; items?: readonly PhotoSetItem[] }>> =
  { params: P; document: D; boxes: B; spread: string; side?: 'left' | 'right'; book: { readonly texts: readonly BookText[] } };

/** Type-only marker: the document parameters a spread's render context was typed with. Never set it yourself. */
declare const typedDocument: unique symbol;
/** Type-only marker: the layout family the builder saw, checked against the template's `layoutFamilies`. */
declare const typedFamily: unique symbol;
/** Type-only marker: the compositions the builder's Markdown boxes named, checked against the template's `compositions`. */
declare const typedCompositions: unique symbol;
type BoxCompositions<B> = { [K in keyof B]: B[K] extends { composition: infer C extends string } ? C : never }[keyof B];
export type SpreadDefinition<D extends Parameters = Parameters, F extends string = string, C extends string = never> = SpreadDeclaration & {
  render(context: UntypedRenderContext): ImageFlowNode;
  anchors?(context: AnchorContext): readonly AnchorDeclaration[];
  credits?(context: CreditContext): readonly CreditDeclaration[];
  title?(context: TitleContext): string | undefined;
  readonly [typedDocument]?: D;
  readonly [typedFamily]?: F;
  readonly [typedCompositions]?: C;
};
/**
 * Known feature names. The contract-1 baseline needs no `requires` entry; the extensions after it are listed in
 * `requires` by a template that uses them: `memoize` and `layout-family-choices` (`picker: { choices }` alone).
 *
 * The host surfaces `picker-components` and `panel-editors` are different: a 1.0 build does not list them, yet draws
 * template components and editors. A template that lists one in `requires` is refused by every 1.0 build, and on one
 * `capabilities.includes('picker-components')` is false although it draws the component. List a surface only when the
 * template cannot work without it and 1.0 builds may refuse it. To adapt at run time, treat a build that predates the
 * names as having the surface: `!capabilities.includes('layout-family-choices') || capabilities.includes('picker-components')`
 * (a build that lists `layout-family-choices` knows the surface names).
 */
export type Capability = 'anchors' | 'geometry' | 'box-helpers' | 'template-issues' | 'typed-components' |
  'spread-builder' | 'bound-geometry' | 'text-component' | 'format-helper' | 'box-records' | 'editor-controls' | 'editor-native-controls' |
  'layout-families' | 'editor-spread-parameters' | 'opening-spreads' | 'single-pages' | 'page-layouts' | 'editor-context' | 'document-editors' |
  'editor-network' | 'rendered-images' | 'rendered-vectors' | 'font-coverage' | 'book-credits' | 'inline-editors' | 'inline-text' | 'inline-caption' | 'list-parameters' | 'template-preview' | 'photo-render' |
  'formatted-text' | 'app-controls' | 'text-metadata' | 'text-composition' | 'template-lineage' | 'book-language' | 'text-paragraphs' | 'physical-covers' | 'photo-sets' | 'page-titles' | 'facing-page' | 'cover-text' | 'memoize' | 'layout-family-choices' | 'picker-components' | 'panel-editors' | 'cover-box-bar';
/** All features this app provides, including the contract-1 baseline and any later extensions. */
export const capabilities: readonly Capability[];

/**
 * The context passed to a cover layout's `render`: what a spread layout reads, without what places a spread among the
 * pages (`pageNumbers`, `side`, `spread`). `book` is the whole book, as every spread sees it: its page count, spreads with
 * their photos, texts, anchors and credits, so a cover can show the book's first photo or its page count on the spine.
 * `format` is the interior format the cover wraps; the cover's own sheet is `cover`, in millimetres from the trim's
 * upper-left corner, so `geometry` has only the helpers that need no format. `edit`, `Text` and `Caption` mark nodes
 * for editing on the cover as on a page. `MarkdownBox` draws a cover Markdown box, whose text starts and ends there.
 */
export type CoverRenderContext = Omit<UntypedRenderContext, 'pageNumbers' | 'side' | 'spread' | 'facing' | 'geometry' | 'PhotoSetTarget'> & {
  cover: ResolvedCover;
  /** The interior's page count, blank pages included, that the cover's spine is sized for. */
  interiorPageCount: number;
  geometry: Pick<BoundGeometry, 'inset' | 'grid' | 'css'>;
};
/** `C` is the compositions a cover Markdown box may name; `defineTemplate` checks them against `compositions`. */
export type CoverLayout<C extends string = string> = {
  label: string;
  /** Format IDs this layout supports. Omit to offer it for every cover format in the template. */
  formats?: string[];
  parameters?: Parameters;
  controls?: Controls;
  /**
   * Photo boxes, and Markdown boxes for texts such as a flap text or a blurb. A cover text starts and ends in its box:
   * it never continues on a page, so a cover box has no `flowOrder`, and text that does not fit is a `text-overflow`
   * finding. `composition` names one of the template's `compositions`, as on a page.
   */
  boxes?: Record<string, { type: 'photo'; label: string; parameters?: Parameters; controls?: Controls; bar?: readonly string[] } |
    { type: 'markdown'; label: string; composition?: C; flowOrder?: undefined; parameters?: Parameters; controls?: Controls; bar?: readonly string[] }>;
  /** Elements as a spread layout declares them: an element editor opens over the cover as it does on a page. */
  elements?: Record<string, ElementDeclaration>;
  render: (context: CoverRenderContext) => ImageFlowNode;
};

/** The template as ImageFlow reads it, after `defineTemplate` has built its spreads. */
export type TemplateDeclaration = {
  id: string;
  version: string;
  label?: string;
  description?: string;
  basedOn?: { id: string; version: string };
  preview?: string;
  language?: string;
  contract: 1;
  /** Optional extensions beyond the contract-1 baseline. Older lists of baseline features remain accepted. */
  requires?: readonly Capability[];
  network?: readonly string[];
  format?: PrintFormat;
  formats?: Record<string, PrintFormat>;
  defaultFormat?: string;
  parameters?: Parameters;
  controls?: Controls;
  layoutFamilies?: Record<string, LayoutFamily>;
  spreads: Record<string, SpreadDefinition>;
  openingSpreads?: readonly OpeningSpread[];
  coverFormats?: Record<string, CoverFormat>;
  coverLayouts?: Record<string, CoverLayout>;
  editors?: Record<string, DocumentEditor>;
  compositions?: Record<string, (text: TextComposition) => ImageFlowNode>;
};

/** One page of a split opening spread: a page layout ID and optional layout parameters. */
export type OpeningPage<L extends string = string> = { layout?: L; params?: Values };
/**
 * A spread a new book starts with: one of the template's layouts, or a pair of page layouts, optionally with some of
 * their parameters set. Included in the contract-1 baseline.
 */
export type OpeningSpread<L extends string = string> = { layout: L; params?: Values } | { pages: { left?: OpeningPage<L>; right?: OpeningPage<L> } };

/** Declares one spread with a render context typed from its own declarations and the template's document parameters. */
export type SpreadBuilder<D extends Parameters, IsPage extends boolean = false> = <
  const P extends Parameters = {},
  const B extends Record<string, BoxDeclaration | PhotoSetDeclaration> = {},
  const E extends Record<string, ElementDeclaration> = {},
  const F extends string = never,
>(definition: {
  label: string;
  /** Default `'spread'`, or `'page'` when no format of the template has facing pages. `page()` sets `'page'`. */
  span?: IsPage extends true ? never : Span;
  /** The sides of facing pages a page layout may be on. Default both. Only with `span: 'page'`. */
  sides?: readonly ('left' | 'right')[];
  parameters?: P & ParametersChecked<P>;
  /** Arranges the controls of this layout's own parameters in the sidebar. */
  controls?: Controls<keyof P & string>;
  boxes?: B & BoxesChecked<B>;
  elements?: E & ElementsChecked<E, D, P>;
  render(context: RenderContext<{ label: string; parameters: P; boxes: B; elements: E }, D, IsPage extends true ? PageGeometry : BoundGeometry> & (IsPage extends true ? { side: 'left' | 'right' | 'page' } : {})): ImageFlowNode;
  /** Places other spreads can refer to through `ctx.book`, declared from this spread's values. */
  anchors?(context: AnchorContext<ParameterValues<P>, ParameterValues<D>, { [K in keyof B]: BoxContext<B[K]> }>): readonly AnchorDeclaration[];
  /**
   * What this spread uses that needs a credit, such as a map's data, declared from its values like `anchors`; the
   * book collects them in `ctx.book.credits`.
   */
  credits?(context: CreditContext<ParameterValues<P>, ParameterValues<D>, { [K in keyof E]: { params: ValuesOf<E[K]> } },
    { [K in keyof B]: B[K] extends { type: 'photo' } ? { params: ValuesOf<B[K]>; photo: Photo | null }
      : B[K] extends { type: 'photoSet' } ? { items: readonly PhotoSetItem<ValuesOf<B[K]>>[] } : { params: ValuesOf<B[K]> } }>): readonly CreditDeclaration[];
  /**
   * The name of the page this layout is on, such as a calendar page's month: the spread list, the canvas and the Book
   * check show it after the page numbers in place of `label`. Return `undefined` or `''` to keep `label`. It reads
   * what `render` reads, the book's anchors included, so it can depend on where the page is in the book, and must be
   * a pure function of that context. At most 200 characters. The layout pickers keep showing `label`.
   */
  title?(context: TitleContext<{ label: string; parameters: P; boxes: B; elements: E }, D>): string | undefined;
  /** The layout family this layout is a variant of: a key of the template's `layoutFamilies`. */
  family?: F;
  /** Tags that tell this variant apart from the others in its family, such as `{ size: '3x3' }`. Pickers read them. */
  variant?: VariantTags;
}) => SpreadDefinition<D, F, BoxCompositions<B>>;
/** What `spreads` receives when it is a function. */
export type TemplateTools<D extends Parameters> = { spread: SpreadBuilder<D>; page: SpreadBuilder<D, true> };

type TemplateBase<D extends Parameters, L extends string = string, C extends string = string> = {
  /** Stable template ID; `project.json` refers to it, and the template library keeps one entry per ID. */
  id: string;
  /** Compared as dot-separated numbers, such as `1.2.0`, when a template is imported into the library. */
  version: string;
  /** The template's name in the template library and the New Book picker, up to 80 characters. Defaults to the ID. */
  label?: string;
  /** One or two sentences for the template library, up to 300 characters. */
  description?: string;
  /**
   * The template this one was copied from, at the version copied, such as `{ id: 'imageflow-starter', version:
   * '0.11.1' }`. A fork names it so it can take an `id` of its own: a book made from that template opens with it,
   * and agents and the library can tell the fork from an unchanged copy. Included in the contract-1 baseline.
   */
  basedOn?: { id: string; version: string };
  /**
   * A PNG, JPEG or WebP image inside the template folder, such as `'./preview.jpg'`, that New Book shows instead of a
   * render of the opening spread. It is cropped to fill a tile with the default format's aspect ratio, so match that
   * ratio (the Book check warns when it differs). Without it, or when the file is missing, larger than 2 MB or cannot
   * be read, the library shows its render of the opening spread. Included in the contract-1 baseline.
   */
  preview?: string;
  /**
   * The book's language, a BCP 47 tag such as `'de'`, `'de-CH'` or `'en-GB'`. Every page is rendered with it as `lang`,
   * in the editor, previews, the Book check, the presentation and the exported PDF alike, so `hyphens: auto`, quotes and
   * `:lang()` follow it. Default `'en'`. `lang` on `Spread`, `Page`, `MarkdownBox`, `Element`, `ctx.Text` and
   * `ctx.Caption` overrides it for a part, and a Markdown text's `lang` header for that text. Included in the contract-1
   * baseline.
   */
  language?: string;
  contract: 1;
  /**
   * Optional extensions beyond the contract-1 baseline.
   * Older baseline lists remain valid; an unsupported extension is rejected with an update hint.
   */
  requires?: readonly Capability[];
  /**
   * HTTPS origins rendering and editors may reach after user approval, such as `['https://tiles.openfreemap.org']`
   * or `'https://*.example.com'`, without paths. Rendering requests run inside `RenderedImage.draw`.
   * Included in the contract-1 baseline; declaring an origin does not grant permission to use it.
   */
  network?: readonly string[];
  /** Book-wide template parameters, shown in the template controls and read through `ctx.document`. */
  parameters?: D & ParametersChecked<D>;
  /**
   * Arranges the document parameters' controls in Book settings, as `controls` does on layouts, boxes and elements:
   * order, groups, label and description overrides, and `when` conditions. Parameters a document editor owns cannot
   * be listed; they have no generated control.
   */
  controls?: Controls<keyof D & string>;
  /** Families of layouts that are variants of one design, by ID. Layouts join one with `family`. */
  layoutFamilies?: { [K in L]: LayoutFamily };
  /** Editors of document parameters, by ID, opened from nodes marked with their parameters. Included in the contract-1 baseline. */
  editors?: Record<string, DocumentEditor<D, any>>;
  /**
   * How texts are composed from their blocks, by name: each function receives a text's blocks, header fields and the
   * document settings and returns what flows. A Markdown box names one with `composition`. See `TextComposition`.
   */
  compositions?: { [K in C]: (text: TextComposition<D>) => ImageFlowNode };
  /** Physical cover specifications keyed by interior format ID. Use 'default' for a single format. */
  coverFormats?: Record<string, CoverFormat>;
  /** One layout per exterior sheet, separate from the document's page and spread layouts. */
  coverLayouts?: Record<string, CoverLayout<NoInfer<C>>>;
};
/**
 * The spreads a new book starts with, in order. Without it, a new book starts with no spreads and the editor asks for
 * the first one. Single-page layouts must sit at a book end every format allows.
 */
type Opening<L extends string> = { openingSpreads?: readonly OpeningSpread<L>[] };
/** Every layout `openingSpreads` names must be declared in `spreads`; a missing one is reported there. */
type OpeningLayouts<S, L extends string> = { [K in Exclude<L, keyof S>]: SpreadDefinition<any> };
/**
 * Declare one `format`, or several named `formats` the user chooses between in template controls (`defaultFormat`,
 * else the first, is used until they do). Layouts adapt through `ctx.format`, `ctx.formatId`, `ctx.geometry`, and the
 * `--trim-*`, `--bleed-*` and `--safe-*` CSS variables of `<Spread>`.
 */
type FormatChoice<F extends string> =
  | { format: PrintFormat; formats?: never; defaultFormat?: never }
  | { formats: { [K in F]: PrintFormat }; defaultFormat?: NoInfer<F>; format?: never };
type Missing<D, Typed> = Exclude<keyof Typed, keyof D> & string;
/** Parameters both declare whose template values a spread typed with `Typed` could not accept, such as a wider enum. */
type Mismatched<D, Typed> = { [K in keyof Typed & keyof D]: [ParameterValue<D[K]>] extends [ParameterValue<Typed[K]>] ? never : K }[keyof Typed & keyof D] & string;
/**
 * A spread typed with `spreadFor(document)` must not read document parameters the template does not declare: at
 * runtime they would be undefined.
 */
type TypedWith<T> = typeof typedDocument extends keyof T ? NonNullable<T[typeof typedDocument & keyof T]> : {};
/** The family a spread joins: from the builder's marker, or from a `family` written in a plain object. */
type FamilyOf<T> = typeof typedFamily extends keyof T ? NonNullable<T[typeof typedFamily & keyof T]>
  : T extends { family: infer F extends string } ? F : never;
type FamilyCheck<T, L extends string> = 0 extends 1 & T ? unknown : [FamilyOf<T>] extends [never] ? unknown : string extends FamilyOf<T> ? unknown
  : [Exclude<FamilyOf<T>, L>] extends [never] ? unknown
  : { family: `Declare layout family ${Exclude<FamilyOf<T>, L> & string} in the template's layoutFamilies` };
/** The compositions a spread's boxes name: from the builder's marker, or from boxes written in a plain object. */
type CompositionsOf<T> = typeof typedCompositions extends keyof T ? NonNullable<T[typeof typedCompositions & keyof T]>
  : T extends { boxes: infer B } ? BoxCompositions<B> : never;
type CompositionCheck<T, C extends string> = 0 extends 1 & T ? unknown : [CompositionsOf<T>] extends [never] ? unknown : string extends CompositionsOf<T> ? unknown
  : [Exclude<CompositionsOf<T>, C>] extends [never] ? unknown
  : { boxes: `Declare composition ${Exclude<CompositionsOf<T>, C> & string} in the template's compositions` };
type DocumentCheck<S, D, L extends string = string, C extends string = string> = {
  // Untyped spreads (`any`) are not checked.
  [K in keyof S]: FamilyCheck<S[K], L> & CompositionCheck<S[K], C> & (0 extends 1 & TypedWith<S[K]> ? unknown : [Missing<D, TypedWith<S[K]>>] extends [never]
    ? [Mismatched<D, TypedWith<S[K]>>] extends [never] ? unknown
      : { [typedDocument]: `Document parameter ${Mismatched<D, TypedWith<S[K]>>} is declared differently in the template's parameters and in spreadFor()` }
    : { [typedDocument]: `Declare document parameter ${Missing<D, TypedWith<S[K]>>} in the template's parameters, or remove it from spreadFor()` })
    & SpreadChecked<S[K], D extends Parameters ? D : Parameters>;
};
/**
 * A spread written as a plain object gets the same unknown-property checks as one from the builder, and its editors
 * the template's document parameters `D`.
 */
type SpreadChecked<T, D extends Parameters = Parameters> = 0 extends 1 & T ? unknown : Exact<T, SpreadDefinition<any>> & OwnParametersChecked<T>
  & (T extends { boxes: infer B } ? { boxes: BoxesChecked<B> } : unknown)
  & (T extends { elements: infer E } ? { elements: ElementsChecked<E, D, ParametersOf<T>> } : unknown);

/**
 * Declares the template. Prefer `spreads` as a function: its `spread` builder types every layout's `ctx.document`
 * from `parameters`, so the document settings are declared once.
 *
 *     export default defineTemplate({
 *       id: 'travel', version: '1.0.0', contract: 1, format,
 *       parameters: { accent: p.color({ label: 'Accent', default: '#243b30' }) },
 *       spreads: ({ spread }) => ({
 *         story: spread({ label: 'Story', boxes: { hero: box.photo('Photo') }, render: (ctx) => ... ctx.document.accent ... }),
 *       }),
 *     });
 */
// Two signatures rather than a union: TypeScript cannot infer the spreads through a union of a record and a
// function, and would then check neither against the document parameters.
export function defineTemplate<
  const D extends Parameters = {},
  const F extends string = never,
  const S extends Record<string, SpreadDefinition<any, any, any>> = {},
  const L extends string = never,
  const O extends string = never,
  const C extends string = never,
>(template: TemplateBase<D, L, C> & FormatChoice<F> & Opening<O> & { spreads: (tools: TemplateTools<D>) => S & DocumentCheck<S, D, L, C> & OpeningLayouts<S, O> }): TemplateDeclaration;
export function defineTemplate<
  const D extends Parameters = {},
  const F extends string = never,
  const S extends Record<string, SpreadDefinition<any, any, any>> = {},
  const L extends string = never,
  const O extends string = never,
  const C extends string = never,
>(template: TemplateBase<D, L, C> & FormatChoice<F> & Opening<O> & { spreads: S & DocumentCheck<S, D, L, C> & OpeningLayouts<S, O> }): TemplateDeclaration;

/**
 * Returns a `spread` builder typed with these document parameters, for spreads declared outside `defineTemplate`,
 * such as in their own files. Pass the same object as the template's `parameters`:
 *
 *     export const document = { paper: p.enum({ label: 'Paper', default: 'warm', options: ['warm', 'white'] }) };
 *     export const spread = spreadFor(document);
 */
export function spreadFor<const D extends Parameters>(document: D & ParametersChecked<D>): SpreadBuilder<D>;

// Components

export type CSSProperties =
  { [K in keyof CSSStyleDeclaration as CSSStyleDeclaration[K] extends string ? K : never]?: string | number } &
  { [property: `--${string}`]: string | number | undefined };
export type ImageFlowElement = { readonly type: unknown; readonly props: unknown; readonly key: string | null };
export type ImageFlowNode = ImageFlowElement | string | number | bigint | boolean | null | undefined | Iterable<ImageFlowNode>;
type Styling = { className?: string; style?: CSSProperties };

/**
 * The root of every page layout: page-local artwork, rendered into a sheet and clipped at the fold by ImageFlow. Sets
 * `--trim-width`, `--trim-height`, `--bleed-*` and `--safe-*` CSS variables for its own page.
 */
export function Page(props: Styling & IssueMarker & Language & { children?: ImageFlowNode }): ImageFlowElement;
/** The root of every spread layout. Sets `--trim-width`, `--trim-height`, `--bleed-*`, and `--safe-*` CSS variables. */
export function Spread(props: Styling & IssueMarker & Language & { children?: ImageFlowNode }): ImageFlowElement;
/**
 * What a PhotoBox render callback receives about its photo. Lengths are CSS pixels (96 per inch) of the printed page,
 * with the origin at the box's top-left corner; they match the box's layout size whatever the editor's zoom.
 * A photo the user rotated or flipped in its box arrives that way: `src` is the turned picture, and the values here
 * and the size in `box.photo` describe it, so a callback draws it like any other photo.
 */
export type PhotoRender = {
  /** The rendition ImageFlow chose: the editor's preview or thumbnail, or a print-resolution file in export. Load it with `<img src>` or SVG `<image href>`. */
  src: string;
  /** The photo's alt text, else its title, else `''`. */
  alt: string;
  /** The box's size. */
  box: { width: number; height: number };
  /** Where the whole photo goes so the box shows ImageFlow's crop. It usually extends past the box, which clips it. */
  image: { x: number; y: number; width: number; height: number };
  /** CSS that puts an absolutely positioned HTML image at `image`, in percentages of the box: `<img src={photo.src} style={photo.style} />`. */
  style: CSSProperties;
  /** The visible part of the photo, as fractions of its width and height. */
  crop: { x: number; y: number; width: number; height: number };
  /** The crop as saved for this layout (or followed live during a crop gesture): centre in 0–1 and zoom from 1. */
  placement: { centerX: number; centerY: number; zoom: number };
  /** Effective resolution of the visible part at print size. The photo's metadata and pixel size are `box.photo`. */
  ppi: number;
};
/**
 * The box a render callback draws: the same values as `ctx.boxes[id]`, with its resolved parameters. `uid` is unique
 * in the book (it combines the spread and the box), for ids inside the callback's SVG such as a `clipPath` id. Derive
 * further ids with a dot, such as `box.uid + '.mask'`: box IDs never contain one, so they cannot collide with another box.
 */
export type PhotoBoxState<I extends string = string, P = Values> = { id: I; uid: string; params: P; photo: Photo | null };
/**
 * A box that shows the photo assigned to box `id`, cropped to fill it. In the editor, clicking it edits the box's
 * parameters and any others it is marked with.
 *
 * With a render callback as its child, the template draws the photo itself, for masks, frames and SVG compositions:
 * `<PhotoBox id="hero">{(photo, box) => <svg>…<image href={photo.src} {...photo.image} preserveAspectRatio="none" /></svg>}</PhotoBox>`.
 * ImageFlow still owns assignment, cropping, rendition choice, resolution checks and image loading; the callback must
 * draw the photo at `photo.image` for the printed crop to match. It is not called for an empty box.
 *
 * For a photo set `id`, `item` names the item to draw, one of `ctx.boxes[id].items` by its `id`; the item is drawn, cropped
 * and edited as a photo box of its own, and a render callback receives its key as `box.id`.
 */
export function PhotoBox(props: Styling & Placement & EditMarker & IssueMarker & Decorative & { id: string; item?: string; children?: (photo: PhotoRender, box: PhotoBoxState) => ImageFlowNode }): ImageFlowElement;
/** A top-level block of a Markdown text, as a composition receives it. */
export type TextBlock = {
  /** A thematic break is a `rule`; code blocks and raw HTML are not part of the text. */
  readonly type: 'paragraph' | 'heading' | 'blockquote' | 'list' | 'rule';
  /** A heading's level, 1–6. */
  readonly depth?: 1 | 2 | 3 | 4 | 5 | 6;
  /** Whether a list is numbered. */
  readonly ordered?: boolean;
  /** The block's words without Markdown syntax, for reading a date or a title from a heading. */
  readonly text: string;
  /** Stable for this block of this text: the `key` of an element rendered in its place. */
  readonly key: string;
  /** The block as ImageFlow renders it. Place it once. */
  readonly node: ImageFlowElement;
  /** What the block contains without its own element, such as a heading's formatted words, for your own element. */
  readonly content: ImageFlowElement;
};
/**
 * A Markdown text as a composition receives it: its blocks in order, its header fields and the document settings.
 * A composition is a function in the template's `compositions` that returns what flows, such as
 * `({ blocks, meta }) => <><h3>{String(meta.title)}</h3>{blocks.map((block) => block.node)}</>`. A Markdown box
 * names one with `composition`; the box a text starts in decides for the whole text. Mark an element that must stay
 * with the next one with `data-keep-next`.
 */
export type TextComposition<D extends Parameters = Parameters> = {
  readonly blocks: readonly TextBlock[];
  /** The text's metadata: for a Markdown text the fields of its YAML header, `{}` without one. */
  readonly meta: Readonly<TextMeta>;
  /** The document settings, as `ctx.document`. */
  readonly document: Readonly<ParameterValues<D>>;
};
/**
 * A box that shows its part of the Markdown text assigned to box `id`. `columns` (1–6, default 1) splits it into
 * columns; set the gap with the `columnGap` style. Text fills each column before continuing in the next box.
 * In the editor, clicking it edits the box's parameters and any others it is marked with: `{...ctx.edit('textSize')}`.
 */
export function MarkdownBox(props: Styling & Placement & EditMarker & IssueMarker & Decorative & Language & { id: string; columns?: Columns; rects?: readonly Rect[]; alignHeads?: boolean }): ImageFlowElement;
/**
 * Generated content with parameters, such as a calendar grid. In the editor, clicking it edits the element's
 * parameters and any others it is marked with: `<Element id="grid" {...ctx.edit('month')}>`.
 */
export function Element(props: Styling & Placement & EditMarker & IssueMarker & Decorative & Language & { id: string; children?: ImageFlowNode }): ImageFlowElement;
// Reusable declarations

/**
 * Box declarations to reuse across layouts. The ID stays where the box is declared, so it keeps its saved identity:
 * `boxes: { hero: box.photo('Main photo', { caption }), body: box.markdown('Story', { flowOrder: 1 }) }`.
 */
export const box: {
  photo<const P extends Parameters = {}>(label: string, parameters?: P & ParametersChecked<P>, options?: { controls?: Controls<keyof P & string>; bar?: readonly (keyof P & string)[] }):
    { type: 'photo'; label: string; parameters: P; controls?: Controls<keyof P & string>; bar?: readonly (keyof P & string)[] };
  /** `composition` names one of the template's `compositions` for the text that starts in this box. */
  markdown<const P extends Parameters = {}, const C extends string = never, const O extends number = never>(label: string, options?: { flowOrder?: O; composition?: C; parameters?: P & ParametersChecked<P>; controls?: Controls<keyof P & string>; bar?: readonly (keyof P & string)[] }):
    { type: 'markdown'; label: string; parameters: P; controls?: Controls<keyof P & string>; bar?: readonly (keyof P & string)[] }
      // Inferred from `options` only, never from where the box is used, so an omitted option stays absent.
      & ([NoInfer<C>] extends [never] ? { composition?: undefined } : { composition: NoInfer<C> })
      & ([NoInfer<O>] extends [never] ? { flowOrder?: undefined } : { flowOrder: NoInfer<O> });
  /**
   * Several photo boxes with explicit IDs, typed without casts: `boxes: box.photos(['one', 'two'], (id, i) => 'Photo ' + (i + 1))`.
   * The IDs are saved identities, so list them literally and never derive them from content.
   */
  photos<const K extends string, const P extends Parameters = {}>(ids: readonly K[], label: (id: K, index: number) => string, parameters?: P & ParametersChecked<P>):
    { [Id in K]: { type: 'photo'; label: string; parameters: P } };
  /**
   * A photo set, for spread and page layouts: an ordered list of photos, each an item with `parameters`, such as
   * `phones: box.photoSet('Phone photos', { max: 60, parameters: { caption } })`. `min` and `max` are non-negative
   * integers; the layout shows the first `max` items. Included in the contract-1 baseline (`photo-sets`).
   */
  photoSet<const P extends Parameters = {}>(label: string, options?: { min?: number; max?: number; parameters?: P & ParametersChecked<P>; controls?: Controls<keyof P & string>; bar?: readonly (keyof P & string)[] }):
    { type: 'photoSet'; label: string; parameters: P; min?: number; max?: number; controls?: Controls<keyof P & string>; bar?: readonly (keyof P & string)[] };
};

// Geometry

/**
 * A rectangle in millimetres in spread coordinates: x from the left page's trim edge (the right page starts at the
 * trim width), y from the top trim edge. Without facing pages, x is from the page's left trim edge. Place a platform component with `rect={rect}`, or any node with `style={geometry.css(rect)}`, inside `<Spread>`.
 */
export type Rect = { x: number; y: number; width: number; height: number };
/**
 * `trim`: the page as cut. `safe`: the trim minus the format's safe insets (outside or binding by side). `bleed`: the
 * outer edges extended into the bleed; the edge at the fold stays at the fold, because a page's binding bleed shows
 * the facing page.
 */
export type Area = 'trim' | 'safe' | 'bleed';
/** Rectangles on a design canvas, scaled to the trim; `width`/`height` convert a design length to millimetres. */
export type DesignCanvas = {
  left(x: number, y: number, width: number, height: number): Rect;
  right(x: number, y: number, width: number, height: number): Rect;
  /** With ctx.geometry in a page layout, local coordinates on ctx.side. With standalone geometry.design, the page of a format without facing pages; it requires left/right for facing formats. */
  page(x: number, y: number, width: number, height: number): Rect;
  width(value: number): number;
  height(value: number): number;
  /** Horizontal and vertical ratios of the current trim to the design canvas. */
  scaleX: number; scaleY: number;
  /** CSS length, rounded to two decimals. Choose the scaling axis explicitly, including for type sizes. */
  length(value: number, unit: 'mm' | 'pt' | 'px', axis: 'x' | 'y' | 'min' | 'max'): string;
};
export const geometry: {
  /** In spread layouts, one page in sheet coordinates. In page layouts, only ctx.side is allowed and coordinates are local to that page. */
  page(format: ResolvedFormat, side: 'left' | 'right', area?: Area): Rect;
  /** The page, in a format without facing pages. */
  page(format: ResolvedFormat, area?: Area): Rect;
  /** Both pages in a spread layout. Its `safe` area keeps only the outer, top and bottom insets. Throws in page layouts and without facing pages. */
  spread(format: ResolvedFormat, area?: Area): Rect;
  /** Shrinks a rectangle by millimetres on every side, or on the named sides. */
  inset(rect: Rect, by: number | { top?: number; right?: number; bottom?: number; left?: number }): Rect;
  /** Equal cells in reading order. Gaps in millimetres are between cells only. */
  grid(rect: Rect, options: { columns: number; rows?: number; gap?: number; columnGap?: number; rowGap?: number }): Rect[];
  /**
   * Design coordinates: positions on a fixed design canvas, such as 290 × 290 units, scaled to the chosen trim,
   * horizontally with its width and vertically with its height. Type sizes do not scale. `width`/`height` convert
   * a design length to millimetres.
   */
  design(format: ResolvedFormat, canvas: { width: number; height: number }): DesignCanvas;
  /** Absolute positioning for a rectangle, in millimetres. */
  css(rect: Rect): CSSProperties;
  /** Mirrors a page-local rectangle horizontally across the page's trim width (`trim.width - rect.x - rect.width`). */
  mirror(format: ResolvedFormat, rect: Rect): Rect;
};

// Template findings

/**
 * A finding about the template's input, such as an assigned file it cannot parse. `file` is the file ID of a file
 * parameter. Reported in the Book check and by `check_book` as `template:<code>` on the given box or element, or
 * else on the one that contains the node. `error` blocks print export; the default is `warning`.
 */
export type TemplateIssue = {
  code: string; message: string; severity?: 'error' | 'warning';
  box?: string; element?: string; parameter?: string; file?: string;
  details?: Record<string, string | number>; suggestion?: string;
};
/**
 * Attributes that report a finding. Spread them onto a rendered node or a platform component such as `Element`;
 * a hidden node works in export:
 * `<span hidden {...issue({ code: 'gpx-invalid', message, element: 'route', parameter: 'track', file: track })} />`.
 * A `data-issue` attribute written by hand is not a finding: the Book check reports it as `template-issue-invalid`.
 */
export function issue(found: TemplateIssue): Required<IssueMarker>;

/** URL of a file in `template/assets/`. */
export function asset(path: string): string;
/**
 * The content of a file parameter's value, read as UTF-8 text before rendering, so preview and export see the same
 * input. Undefined when no file is assigned, or when the assigned file is missing or unreadable; ImageFlow reports the
 * latter in the Book check. Parse the text yourself and report problems on a rendered node with `issue()`.
 */
export function file(id: string): { name: string; extension: string; text: string } | undefined;

/** A primitive value that `memoize` can compare by value. */
export type MemoizeArgument = string | number | boolean | bigint | symbol | null | undefined;
export type MemoizeOptions = {
  /** Maximum number of results kept; the least recently used is dropped first. Default 128. */
  readonly maxEntries?: number;
};
/**
 * Wraps a pure function of primitive arguments so identical calls reuse its result (capability `memoize`). Arguments
 * are compared by value; results are deeply frozen and must not be mutated. Thrown errors are not cached. The cache
 * is bounded (128 results by default, least recently used first) and is cleared when the template is replaced; it
 * may stay warm across edits in one view, but a warm result is always identical to computing it afresh.
 *
 *     const parseGpx = memoize((text: string) => parseGpxText(text));
 *     // Later: parseGpx(file(params.track)!.text)
 */
export function memoize<Args extends readonly MemoizeArgument[], Result>(fn: (...args: Args) => Result, options?: MemoizeOptions): (...args: Args) => Result;

/** A bundled font face, as the template's `@font-face` rules declare it. */
export type BundledFont = { family: string; weight: number | [number, number]; style: 'normal' | 'italic' };
/**
 * A font as text asks for it; weight defaults to 400 and style to `'normal'`, matched as the browser matches them
 * (CSS font matching). `family` may be a stack, as a CSS string (`'Field Sans, Field Cyrillic'`) or a list: each
 * character is set by the first bundled family that has it, and families the template does not bundle are passed over.
 */
export type FontQuery = { family: string | readonly string[]; weight?: number; style?: 'normal' | 'italic' };
/**
 * The template's bundled fonts (capability `font-coverage`): the faces of its `@font-face` rules and the characters
 * their font files contain. For text the template draws itself, such as map labels in a vector picture: text the
 * bundled fonts cannot set falls back to a system font, which PDF preflight rejects.
 */
export const fonts: {
  /** The bundled faces. */
  list(): BundledFont[];
  /** The characters of `text` the fonts cannot set, each once; empty when they can set all of it. */
  missing(text: string, font: FontQuery): string[];
  /** `text` without the characters the fonts cannot set; a letter with marks falls back to its base letter (ş → s). */
  settable(text: string, font: FontQuery): string;
};

/** Where and how big a `<RenderedImage>` draws. */
export type RenderTarget = {
  /** The element's size in CSS pixels (96 per inch), as laid out on the page. */
  width: number; height: number;
  /** Device pixels per CSS pixel: the screen's in previews, the format's target resolution ÷ 96 in export. */
  pixelRatio: number;
  mode: 'preview' | 'check' | 'export';
  /** Aborted when the element goes away, its inputs change, or ImageFlow stops waiting for it. */
  signal: AbortSignal;
};
export type RenderedImageProps = {
  /**
   * Draws the picture for the target. Vectors: SVG markup, an `<svg>` element or an `image/svg+xml` `Blob`, with a
   * `viewBox`; it is placed in the page, prints as paths and text, and its text uses the template's fonts (capability
   * `rendered-vectors`). Pixels: a canvas, or a PNG or JPEG `Blob`. Reject to report a failure.
   */
  draw: (target: RenderTarget) => Promise<Blob | HTMLCanvasElement | OffscreenCanvas | SVGSVGElement | string>;
  /**
   * What `draw` makes. `'vector'`: SVG, drawn once for every view at a `pixelRatio` of 1; pixels are an error. `'raster'`:
   * pixels by intent, such as satellite imagery. Undeclared, either works, and pixels are a Book check warning
   * (`rendered-image-raster`): a drawn picture prints better as vectors.
   */
  output?: 'vector' | 'raster';
  /** Everything `draw` depends on, as JSON-like data; the picture is drawn again when it changes. */
  inputs: unknown;
  /** Names the picture in messages, such as `'Map'`. */
  label?: string;
  alt?: string;
  className?: string;
  style?: CSSProperties;
  /**
   * The Inspector's layout previews draw pictures only for the selected spread's own layout. Another layout shows the
   * same picture if it was drawn already, else the picture last drawn in that layout for another spread, else
   * `standIn` if given; a layout the book has not drawn yet is drawn once. `'draw'` always draws the picture there.
   */
  layoutPreview?: 'stand-in' | 'draw';
  /** What a layout preview shows for a layout it would otherwise draw for the first time, such as a schematic map. */
  standIn?: ImageFlowNode;
};
/**
 * A picture that template code draws asynchronously, such as a map from a WebGL library and remote tiles
 * (part of the contract-1 baseline). ImageFlow gives `draw` the element's size, the output resolution and a cancellation
 * signal, runs a few at a time, and waits for all of them, with a timeout, before a Book check or export is final.
 * Inside `draw`, timers, WebGL, workers and requests to the template's `network` origins are allowed. The picture
 * is never saved in the book. The book view and its thumbnails may reuse a picture with identical inputs and output size within
 * the book window; checks and exports always draw afresh. A failure
 * or timeout is a `rendered-image-failed` error, so export never prints a page without it.
 */
export function RenderedImage(props: RenderedImageProps): ImageFlowElement;

/**
 * Shows the value of a `markdown: 'inline'` string parameter with its formatting, as `<strong>`, `<em>` and `<s>`
 * inside the element you place it in: `<h2 className="map-title"><FormattedText value={ctx.params.mapTitle} /></h2>`.
 * Unmatched markers show as typed; the value is never read as HTML. `ctx.Text` does this for you.
 */
export function FormattedText(props: { value: string }): ImageFlowElement;

export type ChoiceValue = string | number | boolean;
export type ChoiceOption<V extends ChoiceValue = ChoiceValue> = { value: V; label: string; disabled?: boolean };
export type ChoiceProps<V extends ChoiceValue = ChoiceValue> = {
  /** Names the choice; shown above it unless `hideLabel`, and always its accessible name. */
  label: string;
  /** The selected option's value; none is selected when no option has it. */
  value: V | undefined;
  options: readonly ChoiceOption<V>[];
  /** Called with the option the user chose by click, arrow keys, Home or End. */
  onChange(value: V): void;
  disabled?: boolean;
  hideLabel?: boolean;
};
/**
 * ImageFlow's own segmented choice, for custom element editors and layout-family pickers: it looks and behaves like
 * the generated settings around it (colours, sizes, selected, disabled and focus states, light and dark) without
 * template CSS. A radio group: Tab reaches the selected option, and the arrow keys, Home and End choose another.
 * `<Control>` already draws a parameter's own control; use `Choice` for choices that are not one parameter, such as a
 * layout family's variants:
 *
 *     <Choice label="Photos" value={selected.photos} onChange={(photos) => choose(find({ photos })!)}
 *       options={[{ value: 1, label: 'One photo' }, { value: 2, label: 'Two photos', disabled: !find({ photos: 2 }) }]} />
 *
 * On the page it renders unstyled; it is meant for editor and picker frames.
 */
export function Choice<V extends ChoiceValue>(props: ChoiceProps<V>): ImageFlowElement;
/**
 * The visible text of a `markdown: 'inline'` value, without its markers: `plainText('**Day** one')` is `'Day one'`.
 * Use it where formatting cannot show, such as anchor titles for a contents page.
 */
export function plainText(value: string): string;

// Only the declarations marked `export` above are part of the module.
export {};
