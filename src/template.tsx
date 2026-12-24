import { layoutFootprint, shownLayoutStates } from './layouts';
import { Component, createContext, createElement, Fragment, memo, useContext, useLayoutEffect, useMemo, useRef, useState, useSyncExternalStore } from 'react';
import { flushSync } from 'react-dom';
import { RenderedImage } from './rendered-image';
import { Choice } from './choice';
import { parseFormatted, plainFormatted } from './formatted-text';
import { splitParagraphs } from './inline-text';
import { renderingSpread } from './purity';
import { calculated, countMemoized, LayoutTimeEnd, layoutTimer } from './layout-time';
import type { Memoized } from './layout-time';
import type { CSSProperties, ReactElement, ReactNode } from 'react';
import { z } from 'zod';
import { cssMM, formatSchema, hasFacingPages, inch, mm, pageSequence, printFormat, pt, resolveFormat, spanAllowedAt, spanFits, spanRequiredAt } from './format';
import type { PrintFormat, ResolvedFormat, Span, UnitPages } from './format';
import { presentationPhotoSource } from './presentation-model';
import { proofPhotoPixels } from './proof-sheet';
import { coverInstance, identifier, pageSides, renderView, scopeSpread, values } from './project';
import type { CoverState, PageSide, Photo, ProjectFile, RenderProject, RenderView, SpreadState, Values } from './project';
import { coverFormatSchema, coverLayoutsFor, coverPlaceholderHeight, printSpecificationSchema } from './cover';
export { coverPlaceholderHeight };
import { coverTemplate } from './cover-sheet';
export { coverTemplate } from './cover-sheet';
import type { CoverFormat, ResolvedCover } from './cover';
import { textAssignments } from './text-assignments';
import { splitFrontmatter } from './frontmatter';
import type { TextMeta } from './frontmatter';
import { markdownBlocks } from './markdown';
import type { MarkdownBlock } from './markdown';
import type { TextDialect } from './text-dialect';
import { getCrop, orientationOf, orientedSize, orientedSource, placementIn } from './spread';
import type { Crop, Placement as CropPlacement } from './spread';
import { declarationConflicts, familyProblems } from './layouts';
import type { VariantTags } from './layouts';
import { captionSwitch, isParameterValue, p, parametersSchema, resolveParams } from './parameters';
import type { Parameters } from './parameters';
import type { BoxDefinition, PhotoSetDefinition, SpreadDefinition, TemplateInfo } from './desktop';
import { boundGeometry, geometry, lenientFormat } from './geometry';
import type { BoundGeometry, Rect } from './geometry';
import { coverFlowMessage, coverSetMessage, rememberDocument } from './declaration-check';
import { capabilities, hostSurfaces, runtimeExports } from './runtime-exports';
import { barProblems, barSchema, controlProblems, controlsSchema } from './controls';
import type { ControlItem } from './controls';
import { previewPath } from './template-preview';
import { fonts } from './fonts';
import { langAttribute, languageHint, languageTag } from './language';
import { boxDeclaration, expandedBoxes, setItemKeys } from './photo-sets';

export { inch, mm, p, printFormat, pt };
export type { PrintFormat, ResolvedFormat, Span } from './format';
export type { Parameter, Parameters } from './parameters';
export type { TextMeta, TextMetaValue } from './frontmatter';

// A drawn box on the facing page of a split sheet, measured in that page's trim-relative millimetres.
export type FacingBox = {
  readonly kind: 'photo' | 'markdown';
  readonly rect: Rect;
  readonly rects?: readonly Rect[];
  readonly captionRect?: Rect;
  readonly photo?: Photo | null;
  readonly params: Values;
};
// A drawn element on the facing page of a split sheet, measured in that page's trim-relative millimetres.
export type FacingElement = {
  readonly rect: Rect;
  readonly params: Values;
};
// The facing page of a split sheet: its layout, resolved parameters and measured boxes and elements.
export type FacingPage = {
  readonly layout: string;
  readonly side: PageSide;
  readonly params: Values;
  readonly boxes: Readonly<Record<string, FacingBox>>;
  readonly elements: Readonly<Record<string, FacingElement>>;
};
// Tracks which pages call `ctx.facing()` during pass 1 and supplies measured facing pages for pass 2.
export type FacingResolution = {
  readonly resolved?: ReadonlyMap<string, FacingPage>;
  readonly requested?: Set<string>;
};
// An item of a photo set as `render` reads it: its box key, its photo and its parameters, resolved like a box's.
export type PhotoSetItem = { id: string; photo: Photo | null; params: Values };
export type RenderContext = {
  params: Values;
  document: Values;
  // A photo set has `items` instead: the first `max` in saved order.
  boxes: Record<string, { params: Values; photo?: Photo | null; text?: FlowPosition | null; items?: readonly PhotoSetItem[] }>;
  elements: Record<string, { params: Values }>;
  // Page numbers: `left` and `right` on a spread, `number` on a page of a format without facing pages.
  pageNumbers: UnitPages;
  side?: 'left' | 'right' | 'page';
  format: ResolvedFormat;
  // The chosen named format, or 'default' for a template with a single format.
  formatId: string;
  // This spread's ID in the book (its entry in `book.spreads`) and its layout. A layout preview renders the selected
  // spread in another layout, so `spread` is the selected spread and `layout` the previewed one.
  spread: string;
  layout: string;
  mode: RenderProject['mode'];
  // Where the render is shown: the interactive canvas, a thumbnail or layout preview, or export. Fixed per render.
  view: RenderView;
  // Marks a rendered node as the place where these parameters are edited; spread the result onto the node.
  edit: (...paths: string[]) => EditMarker;
  // The whole book as seen from this spread: page count and the anchors every spread declares.
  book: BookContext;
  // The facing page's measured boxes, elements and resolved parameters on a split sheet; undefined otherwise.
  facing: () => FacingPage | undefined;
  // The geometry helpers with this spread's format applied.
  geometry: BoundGeometry;
  // The platform components again, so the declarations can type-check box and element IDs per layout.
  PhotoBox: typeof PhotoBox;
  MarkdownBox: typeof MarkdownBox;
  Element: typeof Element;
  Text: typeof Text;
  Caption: typeof Caption;
  PhotoSetTarget: typeof PhotoSetTarget;
};
// A cover layout reads what a spread layout reads, the whole book included (`book`), except what places a spread among
// the pages: its page numbers, side and ID. `format` is the interior's; the cover's own sheet is `cover`, so `geometry`
// keeps only the helpers that need no format. A cover has no photo sets. Its Markdown boxes hold their text on their
// own: a cover text never continues on a page.
export type CoverRenderContext = Omit<RenderContext, 'pageNumbers' | 'side' | 'spread' | 'facing' | 'geometry' | 'PhotoSetTarget'> & {
  cover: ResolvedCover;
  interiorPageCount: number;
  geometry: Pick<BoundGeometry, 'inset' | 'grid' | 'css'>;
};
export type EditMarker = { 'data-edit'?: string };
// Attributes returned by `issue()`. Platform components forward them to their own node, so a finding can sit on a box,
// an element or the spread itself.
export type IssueMarker = { 'data-issue'?: string; 'data-issue-info'?: string };
// A node marked decorative is ornament, such as display type cut by the page edge: the text checks (safe area, minimum
// size, overflow and overlap) skip the text inside it.
export type DecorativeMarker = { decorative?: boolean };
const decorativeOn = (decorative?: boolean) => ({ 'data-decorative': decorative ? '' : undefined });
const issueOn = (marker: IssueMarker) => ({ 'data-issue': marker['data-issue'], 'data-issue-info': marker['data-issue-info'] });

// Anchors are declared from a spread's saved values, never from rendered output, so every spread can read every
// anchor's page in the same single render: pages depend only on spread order and layout spans.
// `boxes` is every box of the layout as `render` sees it: parameters, a photo box's photo metadata and a Markdown
// box's flow position with its text's header fields (`text.meta`), so a layout can name an anchor after its text.
// What anchors() reads: saved values only, read before any spread renders. `spread` and `side` place it as they place
// `render`, and `book.texts` lets a page without a Markdown box name its anchor after the text beside it.
export type AnchorContext = { params: Values; document: Values; boxes: RenderContext['boxes']; spread: string; side?: PageSide;
  book: { texts: readonly BookText[] } };
export type AnchorDeclaration = { id: string; title?: string; side?: 'left' | 'right' };
// `side` is 'page' in a format without facing pages, where a unit has one page and a declared side is ignored.
export type Anchor = { id: string; title?: string; spread: string; page: number; side: 'left' | 'right' | 'page' };
// Credits, such as the data behind a map, are declared like anchors from a spread's saved values, its elements'
// included, and collected for the whole book before any spread renders, so a credits page lists what the book uses.
// `boxes` has every box of the layout with its parameters, and a photo box's photo metadata (null when empty), so a
// layout can credit a photographer or what a box shows; a photo set has its `items`, as `render` reads them.
export type CreditContext = {
  params: Values; document: Values; elements: Record<string, { params: Values }>;
  boxes: Record<string, { params: Values; photo?: Photo | null; items?: readonly PhotoSetItem[] }>;
};
// `side` credits only that page of a two-page spread, such as an inset map on the right page; without it, both pages.
// IDs are whitespace-free tokens, as `data-credits` lists them separated by spaces.
export type CreditDeclaration = { id: string; text: string; url?: string; side?: 'left' | 'right' };
// A credit once, however many spreads declare it, with the pages of the spreads that do, in book order.
export type Credit = { id: string; text: string; url?: string; pages: number[]; spreads: string[] };
// A spread declaring a credit ID with other text or URL than the book's first declaration of it. The book keeps the
// first; the Book check warns.
export type CreditConflict = { id: string; spread: string; page?: PageSide; text: string; url?: string; kept: { text: string; url?: string } };
// One spread of the book as the index lists it: derived from the saved book and the template's declarations before
// any spread renders, so every spread reads the same index whatever the render order.
export type BookPhotoPlacement = {
  // The shown page the box is on, when the spread is shown as pages.
  side?: PageSide;
  // The box ID, or a photo set item's key: a set's items are placements of their own, in the set's place and order.
  box: string;
  // The assigned photo's ID, or null for an empty box.
  photoId: string | null;
  // The photo's metadata (as `ctx.boxes[id].photo`), or null when the box is empty or its photo is missing from the book.
  photo: Photo | null;
};
export type BookSpread = {
  readonly id: string;
  readonly layout?: string;
  readonly pages?: Readonly<Partial<Record<PageSide, { readonly layout?: string; readonly photos: readonly BookPhotoPlacement[] }>>>;
  readonly pageNumbers: UnitPages;
  // The active layout's photo boxes, in declaration order. Content kept from other layouts is not listed.
  readonly photos: readonly BookPhotoPlacement[];
};
// A box a text flows through, in `BookText.boxes`. `pageNumbers` are the book pages of its spread, or of its page
// when the spread is shown as pages. A box on the cover (`cover: true`, spread `.cover`) has no page numbers.
export type BookTextPlacement = { spread: string; cover?: true; side?: PageSide; box: string; part: number; pageNumbers: UnitPages };
// A Markdown source as the book places it: its file name, its YAML header's fields and the boxes it flows through.
export type BookText = { id: string; title?: string; meta: TextMeta; boxes: BookTextPlacement[] };
export type BookContext = {
  pageCount: number;
  // Every spread in book order, with its pages and photo assignments. Read-only and the same for every spread.
  spreads: readonly BookSpread[];
  // Every text the book places, in the order the book first shows them. Read-only and the same for every spread, so
  // a page without a Markdown box can read the header of the text beside it, around it or named by a parameter.
  texts: readonly BookText[];
  // The anchor declared with this ID, if exactly one spread declares it. With several, the first; the check warns.
  anchor(id: string): Anchor | undefined;
  // All anchors with this ID, or all anchors, in page order.
  anchors(id?: string): Anchor[];
  // The credits the book's spreads declare, each once, in the order the book first uses them. A page that prints them
  // marks its node with `data-credits` and their IDs, so the Book check can tell when a used credit is printed nowhere.
  credits: readonly Credit[];
};
const creditDeclarations = z.array(z.strictObject({
  id: z.string().min(1).max(256).regex(/^\S+$/, 'must not contain whitespace'), text: z.string().min(1).max(1000),
  url: z.string().url().max(2000).optional(), side: z.enum(['left', 'right']).optional(),
})).max(50);
const anchorDeclarations = z.array(z.strictObject({
  id: z.string().min(1).max(256), title: z.string().max(1000).optional(), side: z.enum(['left', 'right']).optional(),
})).max(100);
/** A failure that belongs to one spread of the book, such as a layout whose anchors() throws. */
export class SpreadError extends Error {
  readonly page?: PageSide;
  constructor(message: string, readonly spread: string, options?: ErrorOptions & { page?: PageSide }) {
    super(message, options);
    this.name = 'SpreadError';
    this.page = options?.page;
  }
}

// Lookups that found no anchor, or several, keyed so repeated renders report each once.
export type AnchorLookup = { spread: string; page?: PageSide; anchor: string; found: number };
export type BookIndex = { pages: number; anchors: Anchor[]; credits?: readonly Credit[]; creditConflicts?: readonly CreditConflict[]; spreads?: readonly BookSpread[]; texts?: readonly BookText[]; lookups?: Map<string, AnchorLookup> };

export function bookIndex(book: RenderProject, template: Template, sequence: { count: number; spreads: { page: UnitPages }[] }): BookIndex {
  const document = resolveParams(template.parameters, book.project.params);
  const { chains, cover, positions } = textAssignments(book, template);
  // From saved data only, so anchors can read it as render does (beta finding F-022).
  const texts = textIndex(book, sequence, chains, cover, positions);
  const anchors = book.project.spreads.flatMap((sheet, i) => shownLayoutStates(sheet).flatMap(({ page: scope, state: spread }) => {
    const definition = Object.hasOwn(template.spreads, spread.definition) ? template.spreads[spread.definition] : undefined;
    if (!definition?.anchors) return [];
    let returned: unknown;
    renderingSpread(spread.id, scope);
    try {
      const { boxes } = spreadValues(book, template, spread, positions, scope);
      returned = definition.anchors({ params: resolveParams(definition.parameters, spread.params), document, boxes: deepFreeze(structuredClone(boxes)),
        spread: sheet.id, ...(scope ? { side: scope } : {}), book: { texts } });
    }
    catch (error) { throw new SpreadError(definition.label + ' could not declare its anchors: ' + (error instanceof Error ? error.message : String(error)), spread.id, { cause: error, page: scope }); }
    finally { renderingSpread(undefined); }
    const declared = anchorDeclarations.safeParse(returned);
    if (!declared.success) {
      throw new SpreadError(definition.label + ' declares invalid anchors: ' +
        declared.error.issues.map((issue) => (issue.path.join('.') || 'anchors') + ' ' + issue.message).join('; ') + '.', spread.id, { page: scope });
    }
    const { left, right, number } = sequence.spreads[i].page;
    return declared.data.map(({ id, title, side }): Anchor => {
      const named = title !== undefined ? { title } : {};
      if (number !== undefined) return { id, ...named, spread: spread.id, page: number, side: 'page' };
      // A single-page spread has only one page, whichever side the declaration names.
      const resolved = !left ? 'right' : !right ? 'left' : scope ?? side ?? 'left';
      return { id, ...named, spread: spread.id, page: (resolved === 'left' ? left : right)!, side: resolved };
    });
  }));
  // A spread may declare its right-page anchor before its left-page one. The sort is stable within a page.
  const { credits, conflicts } = bookCredits(book, template, sequence, document);
  return { pages: sequence.count, anchors: anchors.sort((a, b) => a.page - b.page), credits, creditConflicts: conflicts,
    spreads: spreadIndex(book, template, sequence), texts };
}

// The book's texts with the boxes they flow through, from saved data only, like `spreadIndex`.
// A text on the cover is listed with its cover box after the boxes it flows through inside the book, and a text only
// the cover places after the book's.
function textIndex(book: RenderProject, sequence: { spreads: { page: UnitPages }[] }, chains: ReturnType<typeof textAssignments>['chains'],
  cover: ReturnType<typeof textAssignments>['cover'], positions: Record<string, FlowPosition>): readonly BookText[] {
  const order = new Map(book.project.spreads.map(({ id }, i) => [id, i]));
  const sources = [...new Set([...chains.keys(), ...cover.map(({ source }) => source)])];
  return deepFreeze(sources.map((source): BookText => {
    const chain = chains.get(source) ?? [];
    const covered = cover.filter((target) => target.source === source);
    const first = positions[chain.length ? chain[0].spread + ':' + (chain[0].page ? chain[0].page + ':' : '') + chain[0].box : coverInstance + ':' + covered[0].box];
    return { id: source, ...(first?.title !== undefined ? { title: first.title } : {}), meta: structuredClone(first?.meta ?? {}),
      boxes: [...chain.map(({ spread, page, box }, i): BookTextPlacement => {
        const unit = sequence.spreads[order.get(spread)!].page;
        const numbers = page ? { [page]: unit[page] } : unit;
        return { spread, ...(page ? { side: page } : {}), box, part: i + 1,
          pageNumbers: Object.fromEntries(Object.entries(numbers).filter(([, value]) => value !== undefined)) };
      }), ...covered.map(({ box }): BookTextPlacement => ({ spread: coverInstance, cover: true, box, part: 1, pageNumbers: {} }))] };
  }));
}

function bookCredits(book: RenderProject, template: Template, sequence: { spreads: { page: UnitPages }[] }, document: Values) {
  const credits = new Map<string, Credit>();
  const conflicts: CreditConflict[] = [];
  book.project.spreads.forEach((sheet, i) => shownLayoutStates(sheet).forEach(({ page: scope, state: spread }) => {
    const definition = Object.hasOwn(template.spreads, spread.definition) ? template.spreads[spread.definition] : undefined;
    if (!definition?.credits) return;
    const elements = Object.fromEntries(Object.entries(definition.elements ?? {}).map(([id, element]) =>
      [id, { params: resolveParams(element.parameters ?? {}, spread.elements?.[id]?.params ?? {}) }]));
    const photoBox = (parameters: Parameters | undefined, key: string) => {
      const params = resolveParams(parameters ?? {}, spread.boxes?.[key]?.params ?? {});
      const photoId = spread.boxes?.[key]?.photo;
      const found = photoId && Object.hasOwn(book.photos, photoId) ? book.photos[photoId] : undefined;
      if (!found) return { params, photo: null };
      const { src: _src, ...photo } = structuredClone(orientedSize(found, spread.boxes?.[key]));
      return { params, photo };
    };
    const boxes = Object.fromEntries(Object.entries(definition.boxes ?? {}).map(([id, box]) => {
      // A photo set's items as `render` reads them: the first `max`.
      if (box.type === 'photoSet') return [id, { items: setItemKeys(definition, spread, id).map((key) => ({ id: key, ...photoBox(box.parameters, key) })) }];
      if (box.type !== 'photo') return [id, { params: resolveParams(box.parameters ?? {}, spread.boxes?.[id]?.params ?? {}) }];
      return [id, photoBox(box.parameters, id)];
    }));
    let returned: unknown;
    renderingSpread(spread.id, scope);
    try { returned = definition.credits({ params: resolveParams(definition.parameters, spread.params), document, elements, boxes: deepFreeze(boxes) }); }
    catch (error) { throw new SpreadError(definition.label + ' could not declare its credits: ' + (error instanceof Error ? error.message : String(error)), spread.id, { cause: error, page: scope }); }
    finally { renderingSpread(undefined); }
    const declared = creditDeclarations.safeParse(returned);
    if (!declared.success) {
      throw new SpreadError(definition.label + ' declares invalid credits: ' +
        declared.error.issues.map((issue) => (issue.path.join('.') || 'credits') + ' ' + issue.message).join('; ') + '.', spread.id, { page: scope });
    }
    const { left, right, number } = sequence.spreads[i].page;
    for (const { id, text, url, side } of declared.data) {
      // A single page, or a spread with only one of its pages, has that page whichever side the declaration names.
      const pages = number !== undefined ? [number] : scope ? [sequence.spreads[i].page[scope]!] : side && left !== undefined && right !== undefined ? [side === 'left' ? left : right]
        : [left, right].filter((page): page is number => page !== undefined);
      const known = credits.get(id);
      if (known && (known.text !== text || known.url !== url) && !conflicts.some((conflict) => conflict.id === id && conflict.spread === spread.id && conflict.page === scope)) {
        conflicts.push({ id, spread: spread.id, ...(scope ? { page: scope } : {}), text, ...(url ? { url } : {}), kept: { text: known.text, ...(known.url ? { url: known.url } : {}) } });
      }
      const credit = known ?? credits.set(id, { id, text, ...(url ? { url } : {}), pages: [], spreads: [] }).get(id)!;
      credit.pages.push(...pages.filter((page) => !credit.pages.includes(page)));
      credit.pages.sort((a, b) => a - b);
      if (!credit.spreads.includes(spread.id)) credit.spreads.push(spread.id);
    }
  }));
  return { credits: deepFreeze([...credits.values()]), conflicts: deepFreeze(conflicts) };
}

const deepFreeze = <T,>(value: T): T => {
  if (value && typeof value === 'object' && !Object.isFrozen(value)) {
    Object.freeze(value);
    for (const child of Object.values(value)) deepFreeze(child);
  }
  return value;
};
// The book's spreads with their pages and active photo assignments, from saved data only. Frozen, so one spread's
// render cannot change what another reads. A spread whose layout the template no longer declares has no photos.
export function spreadIndex(book: RenderProject, template: Template, sequence: { spreads: { page: UnitPages }[] }): readonly BookSpread[] {
  return deepFreeze(book.project.spreads.map((spread, i): BookSpread => {
    const placements = (spread: SpreadState): BookPhotoPlacement[] => {
      const definition = Object.hasOwn(template.spreads, spread.definition) ? template.spreads[spread.definition] : undefined;
      // A photo set's items count as photo boxes, up to its `max` (src/photo-sets.ts).
      return Object.entries(definition ? expandedBoxes(definition, spread) : {}).filter(([, box]) => box.type === 'photo').map(([id]): BookPhotoPlacement => {
        const photoId = spread.boxes[id]?.photo ?? null;
        const found = photoId && Object.hasOwn(book.photos, photoId) ? book.photos[photoId] : undefined;
        if (!found) return { box: id, photoId, photo: null };
        // A deep copy, so freezing the index leaves nested metadata (such as `captured`) in the render input alone.
        const { src: _src, ...photo } = structuredClone(orientedSize(found, spread.boxes[id]));
        return { box: id, photoId, photo };
      });
    };
    const pages = spread.split ? Object.fromEntries(pageSides.map((side) => {
      const state = scopeSpread(spread, side);
      return [side, { ...(state?.definition ? { layout: state.definition } : {}), photos: state ? placements(state) : [] }];
    })) : undefined;
    const photos = pages ? pageSides.flatMap((side) => pages[side].photos.map((photo: BookPhotoPlacement) => ({ ...photo, side }))) : placements(spread);
    return { id: spread.id, ...(pages ? { pages } : { layout: spread.definition }),
      pageNumbers: Object.fromEntries(Object.entries(sequence.spreads[i].page).filter(([, value]) => value !== undefined)), photos };
  }));
}

export function bookContext(index: BookIndex, spread: string, page?: PageSide): BookContext {
  const copy = (anchor: Anchor) => ({ ...anchor });
  const matching = (id: string) => index.anchors.filter((anchor) => anchor.id === id);
  return {
    pageCount: index.pages,
    spreads: index.spreads ?? [],
    texts: index.texts ?? [],
    anchor(id) {
      const found = matching(id);
      if (found.length !== 1) index.lookups?.set(spread + '\u0000' + (page ?? '') + '\u0000' + id, { spread, ...(page ? { page } : {}), anchor: id, found: found.length });
      return found[0] && copy(found[0]);
    },
    anchors: (id) => (id === undefined ? index.anchors : matching(id)).map(copy),
    credits: index.credits ?? [],
  };
}

// In the editor, boxes and elements are edit targets for their own parameters, followed by any they are marked with.
function editTarget(book: RenderProject, prefix: string, parameters: Parameters | undefined, marked?: string) {
  if (book.mode !== 'edit') return undefined;
  const edits = [...Object.keys(parameters ?? {}).map((key) => prefix + key), ...(marked?.split(' ').filter(Boolean) ?? [])];
  return edits.length ? [...new Set(edits)].join(' ') : undefined;
}

// `meta` is the source's YAML header ({} without one), the same object for every box the text flows through.
export type FlowPosition = { part: number; partCount: number; title?: string; meta: TextMeta };
// An element may supply its own editor for some of its parameters. The component runs in a sandboxed frame
// and reports changes; ImageFlow owns the non-modal panel, validation, live saving and Undo.
// An editor asks for 'inline': it then edits on the page, in the frame of the element or
// marked node it was opened from. It falls back to the panel ('dialog') where it cannot, such as a rotated element.
export type EditorPresentation = 'dialog' | 'inline';
const presentation = z.enum(['dialog', 'inline']).default('dialog');
export type ElementEditorProps = {
  values: Values; set: (changes: Values) => void;
  // The layout's (spread) parameters: all of them to read, and `setSpread` for the ones the editor declares.
  spread: Values; setSpread: (changes: Values) => void;
  document: Values; format: ResolvedFormat;
  // What `render` reads about the spread the editor was opened from, read-only and kept current (see EditorContext).
  context: EditorContext;
  readOnly: boolean; commit: () => void; cancel: () => void;
  // Where the editor is shown: on the page in the element's frame ('inline'), or in the panel ('dialog').
  presentation: EditorPresentation;
  // Inline: the page keeps its artwork until these settle (a few seconds at most), so the editor appears drawn.
  waitUntil: (until: Promise<unknown>) => void;
  // The app's own control for one of the editor's parameters, bound to the draft, and the file import it uses.
  // `scope: 'spread'` names one of the layout parameters the editor declares instead of an element parameter.
  // For a list, `itemId` and `field` name one field of one item.
  Control: (props: { parameter: string; label?: string; scope?: 'element' | 'spread'; itemId?: string; field?: string }) => ReactNode;
  importFile: (accept: readonly string[]) => Promise<string | undefined>;
};
// The read-only view of the book an editor is opened from: the values `render` reads for that spread, without the
// components. It follows the book while the editor is open (a reorder, another photo, a document setting), so a
// helper such as the calendar's month can serve `render` and the editor alike. Markdown flow positions are not known
// outside the book render, so `boxes[id].text` is null.
export type EditorContext = Pick<RenderContext, 'params' | 'document' | 'boxes' | 'pageNumbers' | 'format' | 'formatId' | 'book' | 'spread' | 'layout' | 'side'> & {
  // Measured bounds in trim coordinates (mm), null before the current page is ready or when not rendered.
  elements: Record<string, { params: Values; rect: Rect | null }>;
};
// What a layout's `title` reads: the values `render` reads that place the page in the book, without anything drawn.
export type TitleContext = Pick<RenderContext, 'params' | 'document' | 'boxes' | 'pageNumbers' | 'format' | 'formatId' | 'book' | 'spread' | 'layout' | 'side'>;
// A document editor edits some of the template's document parameters, opened from any node marked with them, such
// as a calendar's days. `values` holds every document parameter with the draft applied; `set` changes the editor's own.
export type DocumentEditorProps = {
  values: Values; set: (changes: Values) => void;
  context: EditorContext; format: ResolvedFormat;
  readOnly: boolean; commit: () => void; cancel: () => void;
  presentation: EditorPresentation;
  waitUntil: (until: Promise<unknown>) => void;
  Control: (props: { parameter: string; label?: string; itemId?: string; field?: string }) => ReactNode;
  importFile: (accept: readonly string[]) => Promise<string | undefined>;
};
// A layout family's picker chooses one of the family's variants. It runs in a sandboxed frame like an element
// editor; its choice is a layout ID, applied immediately as an ordinary undoable layout switch.
export type LayoutVariant = { id: string; label: string; variant: VariantTags };
export type LayoutPickerProps = {
  variants: LayoutVariant[]; current: string; saved: string; choose: (id: string) => void;
  find: (tags: VariantTags) => string | undefined;
  document: Values; format: ResolvedFormat; readOnly: boolean; commit: () => void; cancel: () => void;
};
// A family's picker is the app's own segmented choice by one variant tag (`choice`) or several (`choices`), or the template's
// `component`. A component is an enhancement over the axes: with `choices` beside it, Electron draws the component and a
// host that cannot run template components is to draw the axes instead (ADR 0016). Never beside `choice`: ImageFlow 1.0
// requires exactly one of `choice` and `component`, so a 1.0 build would refuse that pair; the axes beside a component go
// in `choices` (one axis for a single tag), which a 1.0 build ignores.
const componentWithChoiceMessage = 'A picker cannot have a component beside a choice. Declare the axis as picker.choices with one axis beside the component, because ImageFlow 1.0 rejects a component beside a choice.';
const variantChoice = z.object({
  tag: z.string().min(1),
  options: z.record(z.string(), z.string().min(1)).refine((options) => Object.keys(options).length >= 2, 'A choice offers at least two options.'),
}).strict();
// `choices`: one segmented choice per axis, for variants told apart by several tags (such as a size and a style).
const variantAxis = variantChoice.extend({ label: z.string().min(1) });
const layoutFamily = z.object({
  label: z.string().min(1),
  picker: z.object({
    label: z.string().min(1).optional(),
    component: z.custom<(props: LayoutPickerProps) => ReactNode>((value) => typeof value === 'function', 'Expected a picker component.').optional(),
    choice: variantChoice.optional(),
    choices: z.array(variantAxis).min(1, 'Choices name at least one axis.').optional(),
  }).superRefine((picker, context) => {
    if (picker.choice && picker.choices) context.addIssue({ code: 'custom', message: 'A picker has either a choice (one tag) or choices (several tags), not both.' });
    else if (picker.component && picker.choice) context.addIssue({ code: 'custom', message: componentWithChoiceMessage });
    else if (!picker.component && !picker.choice && !picker.choices) context.addIssue({ code: 'custom', message: 'A picker has a choice, choices or a component.' });
  }).optional(),
});
// A document editor owns some document parameters. Nodes marked only with those parameters open it, with the context
// of the spread they are on. Its parameters get no control in the template controls.
const documentEditor = z.object({
  label: z.string().min(1).optional(),
  parameters: z.array(identifier).min(1, 'A document editor needs at least one document parameter to edit.'),
  component: z.custom<(props: DocumentEditorProps) => ReactNode>((value) => typeof value === 'function', 'Expected an editor component.'),
  presentation,
});
const elementEditor = z.object({
  label: z.string().min(1).optional(),
  // The element's own parameters the editor edits, and the layout's (spread) parameters it edits with them. The
  // editor is still the element's: its scope stays this spread, and document settings are read-only to it.
  parameters: z.array(identifier),
  spread: z.array(identifier).optional(),
  component: z.custom<(props: ElementEditorProps) => ReactNode>((value) => typeof value === 'function', 'Expected an editor component.'),
  presentation,
}).refine(({ parameters, spread }) => parameters.length + (spread?.length ?? 0) > 0,
  'An element editor needs at least one parameter to edit, of the element or of the layout (spread).');
// `controls` arranges a scope's generated controls; see src/controls.ts. Problems are reported at the scope.
const checkControls = (context: z.RefinementCtx, parameters: Parameters, controls: ControlItem[] | undefined, owned?: readonly string[]) => {
  for (const message of controlProblems(parameters, controls, owned)) context.addIssue({ code: 'custom', message, path: ['controls'] });
};
const checkBar = (context: z.RefinementCtx, parameters: Parameters, bar: string[] | undefined, owned?: readonly string[]) => {
  for (const message of barProblems(parameters, bar, owned)) context.addIssue({ code: 'custom', message, path: ['bar'] });
};
const elements = z.record(identifier, z.object({
  label: z.string().min(1), parameters: parametersSchema, controls: controlsSchema, bar: barSchema, editor: elementEditor.optional(),
}).refine(({ parameters, editor }) => !editor || editor.parameters.every((key) => Object.hasOwn(parameters, key)),
  'An element editor can only edit parameters its element declares.')
  .superRefine(({ parameters, controls, bar, editor }, context) => {
    checkControls(context, parameters, controls, editor?.parameters);
    checkBar(context, parameters, bar, editor?.parameters);
  })).default({});
const boxSchema = z.object({
  type: z.enum(['photo', 'markdown']), label: z.string().min(1), parameters: parametersSchema, flowOrder: z.int().positive().optional(),
  // The template composition that shapes the text starting in this Markdown box.
  composition: identifier.optional(),
  controls: controlsSchema,
  bar: barSchema,
}).superRefine(({ type, composition, parameters, controls, bar }, context) => {
  if (composition && type !== 'markdown') context.addIssue({ code: 'custom', path: ['composition'], message: 'Only Markdown boxes name a composition.' });
  checkControls(context, parameters, controls);
  checkBar(context, parameters, bar);
});
// A photo set (issue 423): an ordered list of photos, each an item with the set's parameters. `max` caps what the layout
// shows; `min` and `max` are what the Book check holds the set's items to.
const photoSetSchema = z.object({
  type: z.literal('photoSet'), label: z.string().min(1), parameters: parametersSchema,
  min: z.int().nonnegative().optional(), max: z.int().nonnegative().optional(), controls: controlsSchema, bar: barSchema,
}).superRefine(({ min, max, parameters, controls, bar }, context) => {
  if (min !== undefined && max !== undefined && min > max) context.addIssue({ code: 'custom', path: ['min'], message: 'A photo set\'s min must not exceed its max.' });
  checkControls(context, parameters, controls);
  checkBar(context, parameters, bar);
});

const coverLayout = z.strictObject({
  label: z.string().min(1),
  formats: z.array(identifier).min(1).optional(),
  parameters: parametersSchema,
  controls: controlsSchema,
  // Photo boxes, and Markdown boxes whose text starts and ends in them: nothing flows onto the cover or off it, so a
  // cover box has no `flowOrder`.
  boxes: z.record(identifier, z.strictObject({ type: z.enum(['photo', 'markdown'], { error: ({ input }) => input === 'photoSet' ? coverSetMessage : undefined }),
    label: z.string().min(1), parameters: parametersSchema, controls: controlsSchema, bar: barSchema, composition: identifier.optional(),
    flowOrder: z.never({ error: () => coverFlowMessage }).optional() })
    .superRefine(({ type, composition, parameters, controls, bar }, context) => {
      if (composition && type !== 'markdown') context.addIssue({ code: 'custom', path: ['composition'], message: 'Only Markdown boxes name a composition.' });
      checkControls(context, parameters, controls);
      checkBar(context, parameters, bar);
    })).default({}),
  // Elements as a spread layout declares them, an element editor included.
  elements,
  render: z.custom<(context: CoverRenderContext) => ReactNode>((value) => typeof value === 'function', 'Expected a cover render function.'),
}).superRefine(({ parameters, controls }, context) => checkControls(context, parameters, controls));
type CoverLayout = z.infer<typeof coverLayout>;

const definition = z.object({
  label: z.string().min(1),
  // Defaults to 'page' when no format of the template has facing pages, else to 'spread' (see withSpans).
  span: z.enum(['spread', 'page']).default('spread'),
  sides: z.array(z.enum(['left', 'right'])).min(1).max(2).refine((sides) => new Set(sides).size === sides.length, 'Page sides must be unique.').optional(),
  parameters: parametersSchema,
  boxes: z.record(identifier, z.discriminatedUnion('type', [boxSchema, photoSetSchema])).default({}),
  elements,
  controls: controlsSchema,
  render: z.custom<(context: RenderContext) => ReactNode>((value) => typeof value === 'function', 'Expected a render function.'),
  anchors: z.custom<(context: AnchorContext) => unknown>((value) => typeof value === 'function', 'Expected an anchors function.').optional(),
  credits: z.custom<(context: CreditContext) => unknown>((value) => typeof value === 'function', 'Expected a credits function.').optional(),
  title: z.custom<(context: TitleContext) => unknown>((value) => typeof value === 'function', 'Expected a title function.').optional(),
  // The layout family this layout is a variant of, and free-form tags a family's picker reads to tell variants apart.
  family: identifier.optional(),
  variant: z.record(identifier, z.union([z.string().max(200), z.number(), z.boolean()])).optional(),
}).superRefine(({ span, sides, parameters, controls, elements }, context) => {
  if (sides && span !== 'page') context.addIssue({ code: 'custom', path: ['sides'], message: 'Only page layouts can restrict their sides.' });
  // Layout parameters an element editor edits: declared here, edited by one editor only, and without a generated
  // control of their own, like the element parameters an editor owns.
  const owners = new Map<string, string>();
  for (const [id, { editor }] of Object.entries(elements)) {
    for (const key of editor?.spread ?? []) {
      const path = ['elements', id, 'editor', 'spread'];
      if (!Object.hasOwn(parameters, key)) {
        context.addIssue({ code: 'custom', path, message: 'Element ' + id + "'s editor edits layout parameter " + key + ', which this layout does not declare.' });
      } else if (owners.has(key)) {
        context.addIssue({ code: 'custom', path, message: 'Layout parameter ' + key + ' is edited by the editors of both ' + owners.get(key) + ' and ' + id + '. Give it to one editor.' });
      } else owners.set(key, id);
    }
  }
  checkControls(context, parameters, controls, [...owners.keys()]);
}).refine(({ boxes }) => {
  const order = Object.values(boxes).flatMap((box) => box.type === 'markdown' ? [box.flowOrder] : []);
  return order.length < 2 || (!order.includes(undefined) && new Set(order).size === order.length);
}, 'Markdown boxes need unique flowOrder values.');

// The spreads a new book starts with, in order. Each names a layout and may set some of its own parameters.
const openingLayout = z.strictObject({ layout: identifier, params: values });
const openingPage = z.strictObject({ layout: identifier.optional(), params: values });
const openingSpread = z.union([openingLayout, z.strictObject({ pages: z.strictObject({ left: openingPage.optional(), right: openingPage.optional() })
  .refine(pages => !!pages.left || !!pages.right, 'Declare at least one page; use an empty object for a blank page.') })]);

// A layout's span defaults to 'page' when every declared format lacks facing pages, so a calendar template does not
// repeat it on every layout, and to 'spread' otherwise. Applied before validation, so every rule sees the span.
const plainRecord = (value: unknown): value is Record<string, unknown> => !!value && typeof value === 'object' && !Array.isArray(value);
function withSpans(template: unknown) {
  if (!plainRecord(template) || !plainRecord(template.spreads)) return template;
  const formats = plainRecord(template.formats) ? Object.values(template.formats) : [template.format];
  const single = formats.length > 0 && formats.every((format) => plainRecord(format) && plainRecord(format.structure) && format.structure.facingPages === false);
  const span = single ? 'page' : 'spread';
  return { ...template, spreads: Object.fromEntries(Object.entries(template.spreads).map(([id, definition]) =>
    [id, plainRecord(definition) && definition.span === undefined ? { ...definition, span } : definition])) };
}

// A template declares one print format, or several named formats the user chooses between in template controls.
/** A template made for a later template contract: this app cannot run it, and says so as a newer book does. */
export const newerContractMessage = (contract: number) => 'This template was made for a newer version of ImageFlow (template contract ' +
  contract + '; this version runs contract 1). Update ImageFlow to use it.';
// A surface a host does not draw (`hostSurfaces`) is told apart from a feature a later app has: no update adds it.
const missingCapabilitiesMessage = (missing: string[], host: readonly string[] = capabilities) => {
  const surfaces = missing.filter((name) => (hostSurfaces as readonly string[]).includes(name));
  const later = missing.filter((name) => !surfaces.includes(name));
  return [
    ...(later.length ? ['This template requires ImageFlow features this app does not provide: ' + later.join(', ') + '. Update ImageFlow.'] : []),
    ...(surfaces.length ? ['This template requires controls this app does not draw: ' + surfaces.join(', ') + '.'] : []),
    'This app provides: ' + host.join(', ') + '.',
  ].join(' ');
};
const missingCapabilities = (required: unknown, host: readonly string[] = capabilities) => Array.isArray(required)
  ? required.filter((name): name is string => typeof name === 'string' && !host.includes(name)) : [];
/**
 * Why this app cannot run a template at all, when it was made for a later one: a later contract, or a capability this
 * app does not have (`host`: the capability list of the app shell, such as one without `picker-components`). Asked before the declaration is checked (as `unsupportedBookMessage` is for a book), because such a
 * template may declare what contract 1 does not know, and those findings would bury the one thing to do: update.
 */
export function unsupportedTemplate(declared: unknown, host: readonly string[] = capabilities): { path: string; message: string } | undefined {
  if (!plainRecord(declared)) return undefined;
  const { contract, requires } = declared;
  if (typeof contract === 'number' && Number.isInteger(contract) && contract > 1) return { path: 'contract', message: newerContractMessage(contract) };
  const missing = missingCapabilities(requires, host);
  return missing.length ? { path: 'requires', message: missingCapabilitiesMessage(missing, host) } : undefined;
}
export const templateSchema = z.preprocess(withSpans, z.object({
  id: identifier,
  version: z.string().min(1),
  // Shown in the template library and the New Book picker; the ID is shown without a label.
  label: z.string().trim().min(1).max(80).optional(),
  description: z.string().trim().min(1).max(300).optional(),
  // The template this one was forked from, such as the starter, at the version it was copied (API-003).
  basedOn: z.strictObject({ id: identifier, version: z.string().min(1) }).optional(),
  // An image inside the template folder that the New Book picker shows instead of a render of the opening spread.
  preview: z.string().refine((path) => previewPath(path) !== undefined,
    'Use a PNG, JPEG or WebP file inside the template folder, such as ./preview.jpg, without .. or a leading dot.').optional(),
  // The book's language, a BCP 47 tag set as `lang` on every rendered page, so hyphenation and :lang() follow it (API-024).
  language: z.string().refine((tag) => languageTag(tag) !== undefined, 'This is not a language tag. ' + languageHint)
    .transform((tag) => languageTag(tag)!).optional(),
  contract: z.literal(1, { error: ({ input }) => typeof input === 'number' && Number.isInteger(input) && input > 1 ? newerContractMessage(input) : undefined }),
  // Optional extensions beyond the contract-1 baseline. Baseline names in older templates remain valid.
  requires: z.array(z.string()).optional().superRefine((required, context) => {
    const missing = missingCapabilities(required);
    if (missing.length) context.addIssue({ code: 'custom', message: missingCapabilitiesMessage(missing) });
  }),
  // HTTPS origins editors and RenderedImage.draw may reach after user approval (ADR 0006).
  network: z.array(z.string().regex(/^https:\/\/(\*\.)?[a-z0-9-]+(\.[a-z0-9-]+)+(:\d{1,5})?$/,
    'Use an HTTPS origin such as https://tiles.example.com, or https://*.example.com for its subdomains, without a path.'))
    .max(20).optional(),
  format: formatSchema.optional(),
  formats: z.record(identifier, formatSchema).optional(),
  defaultFormat: identifier.optional(),
  parameters: parametersSchema,
  // Arranges the document parameters' generated controls in Book settings, as `controls` does at the other scopes.
  controls: controlsSchema,
  // Layouts that are variants of one design, by family ID. Each variant names its family with `family`.
  layoutFamilies: z.record(identifier, layoutFamily).optional(),
  spreads: z.record(identifier, definition).refine((spreads) => Object.keys(spreads).length > 0, 'Declare a spread.')
    // An ID means the same box or parameter in every layout, so switching layouts can carry its content.
    .superRefine((spreads, context) => {
      for (const message of declarationConflicts(spreads)) context.addIssue({ code: 'custom', message });
    }),
  openingSpreads: z.array(openingSpread).optional(),
  coverFormats: z.record(identifier, coverFormatSchema).optional(),
  coverLayouts: z.record(identifier, coverLayout).optional(),
  // Editors of document parameters, by ID.
  editors: z.record(identifier, documentEditor).optional(),
  // How texts are composed from their blocks, by name; a Markdown box names one with `composition`.
  compositions: z.record(identifier, z.custom<TextCompose>((value) => typeof value === 'function', 'Expected a composition function.')).optional(),
}).superRefine(({ spreads, coverLayouts, compositions }, context) => {
  const layouts: [string, Record<string, { boxes: Record<string, { type: string; composition?: string }> }>][] = [['spreads', spreads], ['coverLayouts', coverLayouts ?? {}]];
  for (const [scope, declared] of layouts) for (const [layout, { boxes }] of Object.entries(declared)) for (const [id, box] of Object.entries(boxes)) {
    const composition = box.composition;
    if (composition && !Object.hasOwn(compositions ?? {}, composition)) {
      context.addIssue({ code: 'custom', path: [scope, layout, 'boxes', id, 'composition'],
        message: 'Box ' + id + ' names composition ' + composition + ', which the template\'s compositions do not declare.' });
    }
  }
}).superRefine(({ parameters, editors, controls }, context) => {
  const owners = new Map<string, string>();
  for (const [id, editor] of Object.entries(editors ?? {})) {
    for (const key of editor.parameters) {
      const path = ['editors', id, 'parameters'];
      if (!Object.hasOwn(parameters, key)) {
        context.addIssue({ code: 'custom', path, message: 'Document editor ' + id + ' edits ' + key + ', which the template\'s parameters do not declare.' });
      } else if (owners.has(key)) {
        context.addIssue({ code: 'custom', path, message: 'Document parameter ' + key + ' is edited by both ' + owners.get(key) + ' and ' + id + '. Give it to one editor.' });
      } else owners.set(key, id);
    }
  }
  // A document parameter a document editor owns has no generated control, as for element editors.
  checkControls(context, parameters, controls, [...owners.keys()]);
}).superRefine(({ spreads, layoutFamilies, requires }, context) => {
  for (const { path, message } of familyProblems(spreads, layoutFamilies)) context.addIssue({ code: 'custom', message, path });
  // A 1.0 build ignores `choices` and would say only that a picker needs a choice or a component. Listing the capability
  // makes such a build refuse the template as one for a newer app (`unsupportedTemplate`), so require it. With a component
  // beside them, `choices` need no entry: a 1.0 build draws the component and ignores the extra key (with the warning
  // that it does not know `choices`, which suggests renaming it to `choice`; the rename would make the template fail there).
  for (const [id, { picker }] of Object.entries(layoutFamilies ?? {})) {
    if (picker?.choices && !picker.choice && !picker.component && !requires?.includes('layout-family-choices')) {
      context.addIssue({ code: 'custom', path: ['layoutFamilies', id, 'picker', 'choices'],
        message: 'Family ' + id + '\'s picker uses choices, which older ImageFlow versions do not know. Add \'layout-family-choices\' to the template\'s requires.' });
    }
  }
}).superRefine(({ coverLayouts, requires }, context) => {
  // A cover layout's box is a strict object in ImageFlow 1.0, which refuses `bar` there as an unknown key. The capability
  // makes such a build say that the template is for a newer app (`unsupportedTemplate`). Every other place a `bar` may
  // be is one 1.0 ignores it in, and needs no entry.
  if (requires?.includes('cover-box-bar')) return;
  for (const [layout, { boxes }] of Object.entries(coverLayouts ?? {})) for (const [id, { bar }] of Object.entries(boxes)) {
    if (bar) context.addIssue({ code: 'custom', path: ['coverLayouts', layout, 'boxes', id, 'bar'],
      message: 'Box ' + id + ' of a cover layout has a bar, which older ImageFlow versions reject. Add \'cover-box-bar\' to the template\'s requires.' });
  }
}).superRefine((template, context) => {
  for (const issue of openingSpreadProblems(template)) context.addIssue({ code: 'custom', ...issue });
  const { format, formats, coverFormats, coverLayouts } = template;
  if (!coverFormats && !coverLayouts) return;
  const problem = (path: (string | number)[], message: string) => context.addIssue({ code: 'custom', path, message });
  if (!coverFormats || !Object.keys(coverFormats).length) problem(['coverFormats'], 'Declare at least one cover format.');
  if (!coverLayouts || !Object.keys(coverLayouts).length) problem(['coverLayouts'], 'Declare at least one cover layout.');
  const interiors = formats ?? (format ? { default: format } : {});
  for (const [id, cover] of Object.entries(coverFormats ?? {})) {
    if (!Object.hasOwn(interiors, id)) {
      problem(['coverFormats', id], 'This cover format must match an interior format.');
      continue;
    }
    if (!Object.keys(coverLayoutsFor(coverLayouts, id)).length) problem(['coverFormats', id], 'This format needs a compatible cover layout.');
    const parsed = printSpecificationSchema.safeParse({ interior: interiors[id], cover });
    if (!parsed.success) for (const issue of parsed.error.issues) {
      problem(['coverFormats', id, ...issue.path.slice(1).map(String)], issue.message);
    }
  }
  for (const [id, layout] of Object.entries(coverLayouts ?? {})) {
    for (const format of layout.formats ?? []) {
      if (!coverFormats || !Object.hasOwn(coverFormats, format)) problem(['coverLayouts', id, 'formats'], 'Unknown cover format ' + format + '.');
    }
  }
  for (const message of declarationConflicts(coverLayouts ?? {})) problem(['coverLayouts'], message);
}).refine(({ format, formats }) => !format !== !formats, 'Declare either format or formats.')
  .refine(({ formats }) => !formats || Object.keys(formats).length > 0, 'Declare at least one format.')
  .refine(({ formats, defaultFormat }) => !defaultFormat || (!!formats && Object.hasOwn(formats, defaultFormat)),
    'defaultFormat must name one of the formats.'));
export type DeclaredTemplate = z.infer<typeof templateSchema>;
type OpeningSpread = z.infer<typeof openingSpread>;

// Opening spreads must name declared layouts, set only those layouts' own parameters to allowed values, and form a
// sequence every declared format of the default format's kind accepts: single pages only at the book ends the format
// allows, and only page layouts without facing pages. A template offering both kinds starts books in the default one.
function openingSpreadProblems({ spreads, openingSpreads, format, formats, defaultFormat }: {
  spreads: Record<string, { span: Span; sides?: PageSide[]; parameters: Parameters }>; openingSpreads?: OpeningSpread[];
  format?: PrintFormat; formats?: Record<string, PrintFormat>; defaultFormat?: string;
}) {
  const problems: { path: (string | number)[]; message: string }[] = [];
  if (!openingSpreads) return problems;
  const validate = (layout: string | undefined, params: Values, path: (string | number)[], page = false) => {
    const definition = layout !== undefined && Object.hasOwn(spreads, layout) ? spreads[layout] : undefined;
    if (!definition && layout !== undefined) {
      problems.push({ path: [...path, 'layout'], message: 'Layout ' + layout + ' is not declared in spreads. Declared layouts: ' + Object.keys(spreads).join(', ') + '.' });
      return;
    }
    if (page && definition && definition.span !== 'page') problems.push({ path: [...path, 'layout'], message: 'A page requires a page layout.' });
    for (const [key, value] of Object.entries(params)) {
      const parameter = definition && Object.hasOwn(definition.parameters, key) ? definition.parameters[key] : undefined;
      if (!parameter) problems.push({ path: [...path, 'params', key], message: 'Layout ' + (layout ?? 'blank page') + ' has no parameter ' + key + '.' });
      else if (!isParameterValue(parameter, value)) problems.push({ path: [...path, 'params', key], message: JSON.stringify(value) + ' is not an allowed value for ' + parameter.label + ' in layout ' + layout + '.' });
    }
  };
  openingSpreads.forEach((entry, index) => {
    if ('layout' in entry) validate(entry.layout, entry.params, ['openingSpreads', index]);
    else for (const side of pageSides) {
      const page = entry.pages[side];
      if (page) validate(page.layout, page.params, ['openingSpreads', index, 'pages', side], true);
    }
  });
  const declared = openingSpreads.map(entry => 'pages' in entry ? { span: 'spread' as const, parameters: {} } : Object.hasOwn(spreads, entry.layout) ? spreads[entry.layout] : undefined);
  if (declared.some(definition => !definition)) return problems;
  const all = formats ? Object.entries(formats) : format ? [['default', format] as const] : [];
  const first = formats && defaultFormat && Object.hasOwn(formats, defaultFormat) ? formats[defaultFormat] : all[0]?.[1];
  const choices = all.filter(([, choice]) => !first || hasFacingPages(choice) === hasFacingPages(first));
  for (const [id, choice] of choices) {
    declared.forEach((definition, index) => {
      const entry = openingSpreads[index];
      if ('pages' in entry) {
        if (!hasFacingPages(choice) || spanRequiredAt(index, declared.length, choice) !== 'spread') {
          problems.push({ path: ['openingSpreads', index, 'pages'], message: 'A pair of page layouts requires a full spread position in a format with facing pages.' });
        }
        for (const side of pageSides) {
          const layout = entry.pages[side]?.layout;
          const page = layout && Object.hasOwn(spreads, layout) ? spreads[layout] : undefined;
          if (page?.sides && !page.sides.includes(side)) problems.push({ path: ['openingSpreads', index, 'pages', side, 'layout'], message: 'Layout ' + layout + ' is not allowed on the ' + side + ' page.' });
        }
        return;
      }
      // Opening spreads may be only part of a book, so full spreads may sit anywhere; the Book check reports a
      // missing opening or closing page. A page layout on facing pages must be at a book end, on a side it allows.
      const { span } = definition!;
      if (span === 'page' && hasFacingPages(choice)) {
        if (!spanAllowedAt(span, index, declared.length, choice, definition!.sides)) problems.push({ path: ['openingSpreads', index, 'layout'], message: 'Page layout ' + entry.layout + ' is not allowed at this book position.' });
        return;
      }
      if (spanFits(span, choice)) return;
      problems.push({ path: ['openingSpreads', index, 'layout'], message: 'Layout ' + entry.layout + ' is for facing pages, but ' +
        (formats ? 'format ' + id : 'the format') + " has none. Use a layout with span: 'page'." });
    });
  }
  return problems;
}
/** The format of a book that chose none, as `Template.formatId` names it. */
export const defaultFormatId = ({ formats, defaultFormat }: Pick<DeclaredTemplate, 'formats' | 'defaultFormat'>): string =>
  formats ? defaultFormat ?? Object.keys(formats)[0] : 'default';
// A template with its format resolved for one project: the project's choice, else the default, else the first.
export type Template = Omit<DeclaredTemplate, 'format'> & { format: PrintFormat; formatId: string; formatChoices: Record<string, string> };
export function chooseFormat(template: DeclaredTemplate, chosen?: string): Template & { unknownChoice: boolean } {
  // A template with a single format ignores the project's choice and offers none.
  if (!template.formats) return { ...template, format: template.format!, formatId: 'default', unknownChoice: false, formatChoices: {} };
  const known = !!chosen && Object.hasOwn(template.formats, chosen);
  const formatId = known ? chosen : defaultFormatId(template);
  return {
    ...template, format: template.formats[formatId], formatId, unknownChoice: !!chosen && !known,
    formatChoices: Object.fromEntries(Object.entries(template.formats).map(([id, format]) => [id, format.label])),
  };
}
type DeclaredSpread = Omit<SpreadDefinition, 'span' | 'parameters' | 'boxes' | 'elements'> & {
  span?: Span; parameters?: Parameters;
  boxes?: Record<string, (Omit<BoxDefinition, 'parameters'> | Omit<PhotoSetDefinition, 'parameters'>) & { parameters?: Parameters }>;
  elements?: Record<string, { label: string; parameters?: Parameters }>;
  render(context: RenderContext): ReactNode;
  anchors?(context: AnchorContext): AnchorDeclaration[];
  credits?(context: CreditContext): CreditDeclaration[];
  title?(context: TitleContext): string | undefined;
};
type DeclaredCover = Omit<CoverLayout, 'parameters' | 'boxes' | 'elements'> & {
  parameters?: Parameters;
  boxes?: Record<string, Omit<CoverLayout['boxes'][string], 'parameters'> & { parameters?: Parameters }>;
  elements?: Record<string, Omit<CoverLayout['elements'][string], 'parameters'> & { parameters?: Parameters }>;
};
// The builder `spreads: ({ spread }) => ...` receives. It only exists for TypeScript, so at runtime it returns the
// definition unchanged.
const spreadBuilder = <T,>(definition: T) => definition;
const pageBuilder = <T extends object>(definition: T) => ({ ...definition, span: 'page' as const });
export type TemplateDeclaration = {
  id: string; version: string; label?: string; description?: string; basedOn?: { id: string; version: string }; preview?: string; language?: string; contract: 1; requires?: string[]; network?: string[]; format?: PrintFormat; formats?: Record<string, PrintFormat>; defaultFormat?: string;
  parameters?: Parameters;
  controls?: ControlItem[];
  layoutFamilies?: Record<string, { label: string; picker?: { label?: string } & (
    { choice: { tag: string; options: Record<string, string> }; choices?: never; component?: never } |
    { choices: ReadonlyArray<{ tag: string; label: string; options: Record<string, string> }>; choice?: never; component?: (props: LayoutPickerProps) => ReactNode } |
    { component: (props: LayoutPickerProps) => ReactNode; choice?: never; choices?: never }) }>;
  spreads: Record<string, DeclaredSpread> | ((tools: { spread: typeof spreadBuilder; page: typeof pageBuilder }) => Record<string, DeclaredSpread>);
  openingSpreads?: import('./editing').OpeningSpreadInput[];
  coverFormats?: Record<string, CoverFormat>;
  coverLayouts?: Record<string, DeclaredCover>;
  editors?: Record<string, { label?: string; parameters: string[]; component: (props: DocumentEditorProps) => ReactNode; presentation?: EditorPresentation }>;
  compositions?: Record<string, TextCompose>;
};
// `spreads` may be a function of the builder; the declaration ImageFlow validates always has the built record.
// Applied by defineTemplate and again when the template loads, for templates exported without defineTemplate.
export function normalizeTemplate(template: unknown) {
  if (!template || typeof template !== 'object' || typeof (template as { spreads?: unknown }).spreads !== 'function') return template;
  const declared = template as { spreads: (tools: { spread: typeof spreadBuilder; page: typeof pageBuilder }) => unknown };
  return { ...declared, spreads: declared.spreads({ spread: spreadBuilder, page: pageBuilder }) };
}
export const defineTemplate = (template: TemplateDeclaration) => normalizeTemplate(template);

export function templateInfo(template: Template): TemplateInfo {
  return {
    format: template.format, formatId: template.formatId, formats: template.formatChoices,
    structures: Object.fromEntries(Object.entries(template.formats ?? { default: template.format }).map(([id, format]) => [id, format.structure])),
    printFormats: { ...template.formats ?? { default: template.format } },
    ...(template.coverFormats ? { coverFormats: template.coverFormats } : {}),
    ...(template.coverLayouts ? { coverLayouts: Object.fromEntries(Object.entries(template.coverLayouts)
      .map(([id, { render: _render, elements, ...info }]) => [id, { ...info, elements: elementInfo(elements) }])) } : {}),
    id: template.id, version: template.version, ...(template.label ? { label: template.label } : {}),
    ...(template.description ? { description: template.description } : {}),
    ...(template.basedOn ? { basedOn: { ...template.basedOn } } : {}),
    ...(template.preview ? { preview: previewPath(template.preview)! } : {}),
    parameters: template.parameters, ...(template.controls ? { controls: template.controls } : {}), openingSpreads: template.openingSpreads ?? [],
    ...(template.editors ? { editors: Object.fromEntries(Object.entries(template.editors).map(([id, { label, parameters, presentation }]) =>
      [id, { ...(label ? { label } : {}), parameters, presentation }])) } : {}),
    ...(template.network?.length ? { network: [...new Set(template.network)] } : {}),
    layoutFamilies: Object.fromEntries(Object.entries(template.layoutFamilies ?? {}).map(([id, { label, picker }]) => [id, {
      // `component: true` says a component exists (it stays in the render frame): the editor draws it over the axes.
      label, ...(picker ? { picker: { ...(picker.label ? { label: picker.label } : {}), ...(picker.choice ? { choice: picker.choice } : {}), ...(picker.choices ? { choices: picker.choices } : {}),
        ...(picker.component ? { component: true as const } : {}) } } : {}),
    }])),
    // Functions (render, editor components) stay in the render frame; the editor gets plain declarations.
    spreads: Object.fromEntries(Object.entries(template.spreads).map(([id, { render: _render, anchors: _anchors, credits: _credits, title: _title, elements, ...info }]) => [id, {
      ...info, declaresAnchors: !!_anchors, declaresCredits: !!_credits, elements: elementInfo(elements),
    }])),
  };
}

// A layout's elements as the editor gets them: an element editor's declaration, without its component.
function elementInfo(elements: Template['spreads'][string]['elements']) {
  return Object.fromEntries(Object.entries(elements).map(([key, { editor, ...element }]) => [key, {
    ...element, ...(editor ? { editor: { label: editor.label, parameters: editor.parameters,
      ...(editor.spread?.length ? { spread: editor.spread } : {}), presentation: editor.presentation } } : {}),
  }]));
}

type SpreadValues = Pick<RenderContext, 'params' | 'document' | 'boxes' | 'elements'>;
const SpreadData = createContext<{
  book: RenderProject; spread: SpreadState; format: ResolvedFormat; renderPhotos: boolean;
  // The page this layout draws, for a spread shown as page layouts (ADR 0009); undefined for the spread's own layout.
  page?: PageSide;
  side?: 'left' | 'right' | 'page';
  definition: Pick<CoverLayout | Template['spreads'][string], 'parameters' | 'boxes' | 'elements'>;
  documentParameters: Parameters; values: SpreadValues; lazyPhotos: boolean;
} | null>(null);

function useSpread() {
  const value = useContext(SpreadData);
  if (!value) throw new Error('Spread components must be rendered by ImageFlow.');
  return value;
}

type Styling = { className?: string; style?: CSSProperties };
// The language of a part of the book, overriding the template's `language` there (API-024).
type Language = { lang?: string };
// `rect` positions a platform component absolutely, in millimetres; properties in `style` win over it.
type Placement = { rect?: Rect };
const place = (rect: Rect | undefined, style: CSSProperties | undefined) => rect ? { ...geometry.css(rect), ...style } : style;

function Sheet({ format, className, style, lang, children, ...marker }: Styling & IssueMarker & Language & { format: ResolvedFormat; children?: ReactNode }) {
  const { trim } = format;
  // Inset variables follow the format's own side names: outside and binding with facing pages, left and right without.
  const sides = format.facingPages
    ? { '--bleed-outside': cssMM(format.bleed.outside), '--safe-outside': cssMM(format.safe.outside), '--safe-binding': cssMM(format.safe.binding) }
    : { '--bleed-left': cssMM(format.bleed.left), '--bleed-right': cssMM(format.bleed.right),
      '--safe-left': cssMM(format.safe.left), '--safe-right': cssMM(format.safe.right) };
  const geometry = {
    '--trim-width': cssMM(trim.width), '--trim-height': cssMM(trim.height),
    '--bleed-top': cssMM(format.bleed.top), '--bleed-bottom': cssMM(format.bleed.bottom),
    '--safe-top': cssMM(format.safe.top), '--safe-bottom': cssMM(format.safe.bottom), ...sides,
  } as unknown as CSSProperties;
  return (
    <div className="if-sheet" data-pages={format.facingPages ? undefined : 'single'} style={{ width: cssMM(format.spreadWidth), height: cssMM(format.height) }}>
      <div className={['if-spread', className].filter(Boolean).join(' ')} style={{ ...style, ...geometry }} lang={langAttribute(lang, 'Spread')} {...issueOn(marker)}>
        {children}
      </div>
    </div>
  );
}

// Pixel width the export needs for a photo drawn `cssWidth` CSS pixels wide (uncropped), capped at the format's
// maximum resolution. Rounded up to 16 px so nearby placements share a cached rendition.
const exportCap = 300;
function exportSource(photo: Photo & { src: string }, cssWidth: number, format: ResolvedFormat, proofScale?: number) {
  // The design proof asks for the size the photo shows on its sheet, in the presentation's rendition steps.
  if (proofScale) return presentationPhotoSource(photo.src, proofPhotoPixels(cssWidth * 25.4 / 96, proofScale), false);
  const ppi = format.resolution?.max ?? exportCap;
  const width = Math.ceil(cssWidth / 96 * ppi / 16) * 16;
  return width < photo.width ? photo.src + '/' + width : photo.src;
}

/**
 * What a PhotoBox render callback receives about its photo. Lengths are CSS pixels (96 per inch) of the printed
 * page, with the origin at the box's top-left corner, so they match the box's own layout size whatever the editor's
 * zoom. `image` is where the whole photo goes so that the box shows the host's crop; it usually extends past the box,
 * which clips it. `style` places an absolutely positioned HTML image there, in percentages of the box.
 *
 * A photo the user turned or mirrored in its box arrives that way: `src` is the turned picture, and `image`, `crop`
 * and `ppi` describe it, so a callback draws it like any other photo.
 */
export type PhotoRender = {
  src: string;
  alt: string;
  box: { width: number; height: number };
  image: { x: number; y: number; width: number; height: number };
  style: CSSProperties;
  crop: Crop;
  placement: CropPlacement;
  ppi: number;
};
// `uid` is unique in the book (spread and box), for SVG ids such as a clipPath's. Ids may contain hyphens, so the
// spread id's length keeps pairs such as one-x/hero and one/x-hero apart. Identifiers never contain '.', so a
// callback derives further ids as uid + '.mask', and export suffixes its copies with '.p1' (see svg-ids.ts).
// Boxes on a page get their own prefix (`ifl-`, `ifr-`): the two pages of a spread can both have a `hero`, and no
// identifier can turn one prefix into the other.
export const photoBoxUid = (spread: string, box: string, page?: PageSide) =>
  (page ? 'if' + page[0] : 'if') + '-' + spread.length + '-' + spread + '-' + box;
const liveKey = (spread: string, box: string, page?: PageSide) => spread + '\u0000' + (page ?? '') + '\u0000' + box;
export type PhotoBoxState = { id: string; uid: string; params: Values; photo: Photo | null };
export type PhotoBoxRender = (photo: PhotoRender, box: PhotoBoxState) => ReactNode;

// The placement a crop gesture shows before it is saved, by spread, page and box. The app sends it to the book frame while
// a photo of a box with a render callback is selected, so the template's artwork follows the gesture.
const livePlacements = new Map<string, CropPlacement>();
const liveListeners = new Set<() => void>();
export function setLivePlacement(spread: string, box: string, placement: CropPlacement | undefined, page?: PageSide) {
  // One gesture at a time: a new placement replaces any other, and none clears them all.
  const key = liveKey(spread, box, page);
  const current = livePlacements.get(key);
  if (!placement) {
    if (!livePlacements.size) return;
    livePlacements.clear();
  } else {
    if (livePlacements.size === 1 && current && current.centerX === placement.centerX && current.centerY === placement.centerY && current.zoom === placement.zoom) return;
    livePlacements.clear();
    livePlacements.set(key, { centerX: placement.centerX, centerY: placement.centerY, zoom: placement.zoom });
  }
  for (const listener of liveListeners) listener();
}
const subscribeLive = (listener: () => void) => { liveListeners.add(listener); return () => { liveListeners.delete(listener); }; };
// Lazy book views tell callback boxes when their spread comes near the screen (see photoLoader in render.tsx).
export const photoNearEvent = 'imageflow-photo-near';

const pixelsPerMm = 96 / 25.4;
// The photo and its crop as a callback sees them, from the box's size in CSS pixels.
export function photoRender(photo: Photo & { src: string }, placement: CropPlacement, size: { width: number; height: number }, src: string): PhotoRender {
  const crop = getCrop(photo, placement, size.width / size.height);
  const width = size.width / crop.width;
  const height = size.height / crop.height;
  return {
    src, alt: photo.altText ?? photo.title ?? '',
    box: { width: size.width, height: size.height },
    image: { x: -crop.x * width, y: -crop.y * height, width, height },
    style: { position: 'absolute', maxWidth: 'none', width: 100 / crop.width + '%', height: 100 / crop.height + '%',
      left: -100 * crop.x / crop.width + '%', top: -100 * crop.y / crop.height + '%' },
    crop, placement: { ...placement },
    ppi: Math.min(photo.width * crop.width / size.width, photo.height * crop.height / size.height) * 96,
  };
}

// The editor's book view draws callback boxes after its first render (when their spread comes near) and again during
// crop gestures, outside the render pass that reports errors. A callback that throws there is caught per box: the box
// shows that it failed and the failure reaches the live Book check, instead of the whole book view unmounting.
export type PhotoRenderFailure = { spread: string; page?: PageSide; box: string; message: string };
const photoRenderFailures = new Map<string, PhotoRenderFailure>();
const failureListeners = new Set<() => void>();
export const currentPhotoRenderFailures = () => [...photoRenderFailures.values()];
export function watchPhotoRenderFailures(listener: () => void) { failureListeners.add(listener); return () => { failureListeners.delete(listener); }; }
function setPhotoRenderFailure(key: string, failure: PhotoRenderFailure | undefined) {
  if (failure) photoRenderFailures.set(key, failure);
  else if (!photoRenderFailures.delete(key)) return;
  for (const listener of failureListeners) listener();
}
type BoundaryProps = { spread: string; page?: PageSide; box: string; reset: string; children: ReactNode };
export class PhotoRenderBoundary extends Component<BoundaryProps, { failed: boolean }> {
  state = { failed: false };
  private get key() { return this.props.spread + '\u0000' + (this.props.page ?? '') + '\u0000' + this.props.box; }
  static getDerivedStateFromError() { return { failed: true }; }
  componentDidCatch(error: unknown) {
    setPhotoRenderFailure(this.key, { spread: this.props.spread, ...(this.props.page ? { page: this.props.page } : {}), box: this.props.box, message: error instanceof Error ? error.message : String(error) });
  }
  // A new crop, size or parameter value draws again.
  componentDidUpdate(previous: BoundaryProps) {
    if (previous.reset === this.props.reset) return;
    if (previous.spread !== this.props.spread || previous.box !== this.props.box || previous.page !== this.props.page) setPhotoRenderFailure(previous.spread + '\u0000' + (previous.page ?? '') + '\u0000' + previous.box, undefined);
    if (this.state.failed) { setPhotoRenderFailure(this.key, undefined); this.setState({ failed: false }); }
  }
  componentWillUnmount() { setPhotoRenderFailure(this.key, undefined); }
  render() { return this.state.failed ? <span className="if-placeholder" data-photo-render-failed="">Photo could not be drawn</span> : this.props.children; }
}

// Calls a box's render callback as its own component, so a boundary around it catches what it throws.
function PhotoRenderCall({ render, photo, state, spread }: { render: PhotoBoxRender; photo: PhotoRender; state: PhotoBoxState; spread: string }) {
  renderingSpread(spread);
  try {
    return <>{render(photo, state)}</>;
  } finally {
    renderingSpread(undefined);
  }
}

// On a photo set, `item` names the item to draw (one of `ctx.boxes[id].items`), which is then drawn as a photo box under
// its own key: everything that addresses a box by key (crops, selection, findings) addresses the item.
export function PhotoBox({ id: declaredId, item, className, style, rect, children, decorative, 'data-edit': marked, ...marker }: Styling & Placement & EditMarker & IssueMarker & DecorativeMarker &
  { id: string; item?: string; children?: PhotoBoxRender }) {
  const data = useSpread();
  const { spread, book, format, renderPhotos, lazyPhotos, page } = data;
  if (children !== undefined && typeof children !== 'function') {
    throw new Error('PhotoBox ' + declaredId + ': children must be a render function, such as {(photo, box) => <img src={photo.src} style={photo.style} />}.');
  }
  const { key: id, parameters, resolved } = drawnBox(data, 'PhotoBox', declaredId, item);
  const render = children;
  const box = spread.boxes[id];
  const stored = box?.photo ? book.photos[box.photo] : undefined;
  // A box that turns or mirrors its photo draws the turned rendition, which is a photo like any other from here on:
  // the crop, the resolution and a render callback all read the turned picture.
  const { rotation, mirror } = orientationOf(box);
  const photo = useMemo(() => stored && (rotation || mirror ? { ...orientedSize(stored, { rotation }), src: orientedSource(stored.src, { rotation, mirror }) } : stored),
    [stored, rotation, mirror]);
  const saved = placementIn(box, spread.definition);
  const frame = useRef<HTMLDivElement>(null);
  const image = useRef<HTMLImageElement>(null);
  // A callback needs the box's size. A `rect` gives it at once; otherwise the box is measured before it is painted.
  const [size, setSize] = useState<{ width: number; height: number } | null>(() =>
    rect && rect.width > 0 && rect.height > 0 ? { width: rect.width * pixelsPerMm, height: rect.height * pixelsPerMm } : null);
  // The editor draws callback boxes as they come near. Presentation (export mode) copies its spreads from a
  // hidden render, so their callback boxes draw at once there.
  const deferred = lazyPhotos && book.mode === 'edit';
  const [near, setNear] = useState(!deferred);
  const liveOf = () => render && book.mode === 'edit' ? livePlacements.get(liveKey(spread.id, id, page)) : undefined;
  const live = useSyncExternalStore(subscribeLive, liveOf, liveOf);
  const placement = live ?? saved;

  useLayoutEffect(() => {
    const element = frame.current;
    const img = image.current;
    if (!element || !photo) return;
    function cropPhoto() {
      if (!element || !photo) return;
      const { width, height } = getComputedStyle(element);
      const w = parseFloat(width);
      const h = parseFloat(height);
      if (!(w > 0 && h > 0)) return;
      const crop = getCrop(photo, saved, w / h);
      element.dataset.ppi = String(Math.min(photo.width * crop.width / w, photo.height * crop.height / h) * 96);
      if (render) {
        setSize((current) => current && Math.abs(current.width - w) < 0.01 && Math.abs(current.height - h) < 0.01 ? current : { width: w, height: h });
        return;
      }
      if (!img) return;
      if (book.mode !== 'edit' && !lazyPhotos && !img.getAttribute('src')) img.src = exportSource(photo, w / crop.width, format, book.proofScale);
      img.style.width = 100 / crop.width + '%';
      img.style.height = 100 / crop.height + '%';
      img.style.left = -100 * crop.x / crop.width + '%';
      img.style.top = -100 * crop.y / crop.height + '%';
    }
    const observer = new ResizeObserver(cropPhoto);
    cropPhoto();
    observer.observe(element);
    return () => observer.disconnect();
  }, [photo, saved.centerX, saved.centerY, saved.zoom, renderPhotos, !!render]);

  useLayoutEffect(() => {
    const element = frame.current;
    if (!element || !render || !deferred) return;
    const listener = (event: Event) => flushSync(() => setNear(!!(event as CustomEvent<boolean>).detail));
    element.addEventListener(photoNearEvent, listener);
    return () => element.removeEventListener(photoNearEvent, listener);
  }, [!!render, deferred]);

  let content: ReactNode = null;
  if (photo && renderPhotos && render && size && near) {
    const shown = photoRender(photo, placement, size, '');
    // Export loads a rendition sized for the saved crop at print resolution; the editor its preview or thumbnail.
    shown.src = book.mode === 'edit' ? photo.src : exportSource(photo, size.width / getCrop(photo, saved, size.width / size.height).width, format, book.proofScale);
    const state = { id, uid: photoBoxUid(spread.id, id, page), params: resolved?.params ?? {}, photo: resolved?.photo ?? null };
    content = <PhotoRenderCall render={render} photo={shown} state={state} spread={spread.id} />;
    // In a deferred editor view, a throw can affect only this box since the frame may already be visible.
    if (deferred) {
      content = <PhotoRenderBoundary spread={spread.id} page={page} box={id}
        reset={JSON.stringify([shown.src, shown.placement, shown.box, state.params, state.photo])}>{content}</PhotoRenderBoundary>;
    }
  }

  return (
    <div ref={frame} data-box={id} data-box-type="photo" data-set={item !== undefined ? declaredId : undefined} data-empty={photo ? undefined : ''}
      data-photo-render={render ? 'custom' : undefined} data-pending={render && photo && renderPhotos && !(size && near) ? '' : undefined}
      data-edit={editTarget(book, 'boxes.' + id + '.', parameters, marked)}
      className={['if-photo', className].filter(Boolean).join(' ')} style={place(rect, style)} {...decorativeOn(decorative)} {...issueOn(marker)}>
      {photo && renderPhotos && !render &&
        <img ref={image} src={book.mode === 'edit' && !lazyPhotos ? photo.src : undefined}
          data-src={lazyPhotos ? photo.src : undefined} alt={photo.altText ?? photo.title ?? ''} />}
      {content}
      {/* A photo whose preview its source is still handing over (Lightroom, Apple Photos) is loading, not missing. */}
      {!photo && renderView(book) === 'canvas' && <span className="if-placeholder">{!box?.photo ? 'Drop a photo' : book.sources?.['photo:' + box.photo]?.pending ? 'Loading photo…' : 'Missing photo'}</span>}
      {!photo && renderView(book) === 'layout-preview' && <LayoutGlyph kind="photo" />}
    </div>
  );
}

// A layout preview of a spread without content would otherwise show only dashed outlines. These glyphs say what each
// empty box takes, in a size that survives the preview's scale.
function LayoutGlyph({ kind }: { kind: 'photo' | 'text' }) {
  return <span className="if-placeholder if-layout-glyph" data-glyph={kind} aria-hidden="true">
    <svg viewBox={kind === 'photo' ? '6 10 36 28' : '8 10 32 26'} preserveAspectRatio="xMidYMid meet" fill="currentColor">
      {kind === 'photo'
        ? <path d="M6 10h36v28H6zM10 34h28l-9-12-7 9-4-5zM17 20a3 3 0 1 0 0-.01z" fillRule="evenodd" />
        : <path d="M8 10h32v4H8zM8 19h32v3H8zM8 26h32v3H8zM8 33h20v3H8z" />}
    </svg>
  </span>;
}

// Where photo set `id` takes more photos. On the editing canvas it is a place to drop them, drawn as an empty photo box
// and marked with the set's ID (`data-set-target`) for the editor; a layout preview shows the photo glyph there. It is
// editing scaffolding only, so thumbnails, checks, presentation and export draw nothing.
export function PhotoSetTarget({ id, className, style, rect }: Styling & Placement & { id: string }) {
  const { book, definition } = useSpread();
  if (own(definition.boxes, id)?.type !== 'photoSet') throw new Error('PhotoSetTarget ' + id + ': this layout declares no photo set ' + id + '.');
  const view = renderView(book);
  if (view !== 'canvas' && view !== 'layout-preview') return null;
  return <div data-set-target={id} data-empty="" className={['if-photo', 'if-set-target', className].filter(Boolean).join(' ')} style={place(rect, style)}>
    {view === 'canvas' ? <span className="if-placeholder">Drop photos</span> : <LayoutGlyph kind="photo" />}
  </div>;
}

// `columns` splits the box into that many columns; text flows down each column before moving to the next box.
// `rects` draws one box over several rectangles, such as the two pages of a spread: the text flows through them in
// order, each with `columns` columns. With `alignHeads`, a head that opens the box leaves the same room at the top of every
// rectangle, so the columns on both pages start on one line below it.
export function MarkdownBox({ id, className, style, rect, rects, alignHeads, columns = 1, decorative, lang, 'data-edit': marked, ...marker }: Styling & Placement & EditMarker &
  IssueMarker & DecorativeMarker & Language & { id: string; columns?: number | `${number}`; rects?: readonly Rect[]; alignHeads?: boolean }) {
  const { spread, book, definition } = useSpread();
  const text = spread.boxes[id]?.text;
  const count = Math.max(1, Math.min(6, Math.round(Number(columns)) || 1));
  if (rects && rect) throw new Error('MarkdownBox ' + id + ' takes rect or rects, not both.');
  if (rects && !rects.length) throw new Error('MarkdownBox ' + id + ' needs at least one rectangle in rects.');
  const shapes = rects ?? [rect];
  const empty = !(text !== undefined && book.texts[text] !== undefined);
  const classes = ['if-markdown', className].filter(Boolean).join(' ');
  // A text's own `lang` header replaces this one where it flows (render.tsx); `data-box-lang` keeps the box's own.
  const language = langAttribute(lang, 'MarkdownBox ' + id);
  return (<>
    <div data-box={id} data-box-type="markdown" data-columns={count > 1 ? count : undefined}
      data-edit={editTarget(book, 'boxes.' + id + '.', definition.boxes[id]?.parameters, marked)}
      data-empty={empty ? '' : undefined} data-align-heads={rects && rects.length > 1 && alignHeads ? '' : undefined}
      className={classes} style={place(shapes[0], style)} lang={language} data-box-lang={language} {...decorativeOn(decorative)} {...issueOn(marker)}>
      {renderView(book) === 'canvas' && empty &&
        <span className="if-placeholder">{text ? 'Missing Markdown' : 'Drop a Markdown file'}</span>}
      {renderView(book) === 'layout-preview' && empty && <LayoutGlyph kind="text" />}
    </div>
    {shapes.slice(1).map((shape, i) => (
      <div key={i} data-box-rect={id} data-rect={i + 1} data-box-type="markdown" data-columns={count > 1 ? count : undefined}
        data-empty={empty ? '' : undefined} className={classes} style={place(shape, style)} lang={language} data-box-lang={language} {...decorativeOn(decorative)}>
        {renderView(book) === 'layout-preview' && empty && <LayoutGlyph kind="text" />}
      </div>))}
  </>);
}

// A top-level block of a Markdown text, as a composition receives it. `node` is the block as ImageFlow renders it and
// `content` what is inside it (a heading's words without the heading), for the template's own element.
export type TextBlock = Pick<MarkdownBlock, 'type' | 'depth' | 'ordered' | 'text'> & { key: string; node: ReactElement; content: ReactElement };
export type TextComposition = { blocks: readonly TextBlock[]; meta: TextMeta; document: Values };
export type TextCompose = (text: TextComposition) => ReactNode;

// Calls a composition as its own component, under the purity guard of the spread its text starts on.
function ComposeCall({ compose, text, spread, page }: { compose: TextCompose; text: TextComposition; spread: string; page?: PageSide }) {
  renderingSpread(spread, page);
  try {
    return <>{compose(text)}</>;
  } finally {
    renderingSpread(undefined);
  }
}

/**
 * A text as its composition renders it: the element to render and the blocks its placeholders stand for
 * (`composeHtml` puts them back). It reads the text and the document only, never a spread, so the result is the same
 * wherever the text is placed.
 */
export function textComposition(template: Template, book: RenderProject, name: string, source: string, spread: string, page?: PageSide, dialect?: TextDialect) {
  const compose = template.compositions?.[name];
  if (!compose) throw new Error('The template declares no composition ' + name + '.');
  const blocks = markdownBlocks(source, dialect);
  // Frozen by hand: the blocks hold React elements, which are not ours to freeze through.
  const text: TextComposition = Object.freeze({
    meta: deepFreeze(structuredClone(splitFrontmatter(source).meta ?? {})),
    document: deepFreeze(resolveParams(template.parameters, book.project.params)),
    blocks: Object.freeze(blocks.map(({ type, depth, ordered, text, start }, i): TextBlock => Object.freeze({
      type, text, key: String(start), ...(depth ? { depth } : {}), ...(ordered !== undefined ? { ordered } : {}),
      node: createElement('if-block', { key: start, 'data-i': i }),
      content: createElement('if-block', { key: start + ':content', 'data-i': i, 'data-part': 'content' }),
    }))),
  });
  return { element: <ComposeCall compose={compose} text={text} spread={spread} page={page} />, blocks };
}

// In the editor an element is also an edit target for its own parameters and any it is marked with.
export function Element({ id, className, style, rect, children, decorative, lang, 'data-edit': marked, ...marker }: Styling & Placement & EditMarker & IssueMarker & DecorativeMarker &
  Language & { id: string; children?: ReactNode }) {
  const { book, definition } = useSpread();
  return <div data-element={id} data-edit={editTarget(book, 'elements.' + id + '.', definition.elements[id]?.parameters, marked)}
    className={className} style={place(rect, style)} lang={langAttribute(lang, 'Element ' + id)} {...decorativeOn(decorative)} {...issueOn(marker)}>{children}</div>;
}

export type TextTag = 'h1' | 'h2' | 'h3' | 'h4' | 'h5' | 'h6' | 'p' | 'span' | 'div' | 'blockquote' | 'figcaption';
export type ParagraphContainerTag = 'div' | 'blockquote' | 'figcaption';
const textTags = new Set<string>(['h1', 'h2', 'h3', 'h4', 'h5', 'h6', 'p', 'span', 'div', 'blockquote', 'figcaption']);
const paragraphContainerTags = new Set<string>(['div', 'blockquote', 'figcaption']);
const own = <T,>(record: Record<string, T> | undefined, key: string) => record && Object.hasOwn(record, key) ? record[key] : undefined;
type SpreadScope = Pick<NonNullable<ReturnType<typeof useSpread>>, 'definition' | 'values' | 'spread'>;
// A box key's declaration and the values `render` reads for it: a fixed box's, or a shown photo set item's, which
// `ctx.boxes[set].items` holds under the set. A set's own ID is no box key, so it has neither.
function boxAt({ definition, values, spread }: SpreadScope, key: string) {
  const declared = boxDeclaration(definition, spread, key);
  if (!declared) return undefined;
  const resolved = 'set' in declared ? own(values.boxes, declared.set)?.items?.find((item) => item.id === key) : own(values.boxes, key);
  return { declared, resolved };
}
// The box a platform component draws for `id` and, on a photo set, `item`: the item, which must be one the set shows
// (`ctx.boxes[id].items`). A set takes `item` and a fixed box does not, so neither is drawn for the other by mistake.
// A fixed box is returned as it was before sets, declared or not: the Book check reports one the layout does not declare.
function drawnBox(data: SpreadScope, component: string, id: string, item: string | undefined) {
  const declared = own(data.definition.boxes, id);
  if (declared?.type !== 'photoSet') {
    if (item !== undefined) throw new Error(component + ' ' + id + ': item is for photo sets, and this layout declares no photo set ' + id + '.');
    return { key: id, parameters: declared?.parameters, resolved: own(data.values.boxes, id) };
  }
  if (item === undefined) throw new Error(component + ' ' + id + ' is a photo set: pass item, the id of one of ctx.boxes.' + id + '.items.');
  const found = boxAt(data, item);
  if (!found || !('set' in found.declared) || found.declared.set !== id) {
    throw new Error(component + ' ' + id + ': ' + item + ' is not one of the items the set shows (ctx.boxes.' + id + '.items).');
  }
  return { key: item, parameters: declared.parameters, resolved: found.resolved };
}

// The declaration and resolved value a parameter path names: `heading`, `document.title`, `boxes.hero.credit`, or a
// photo set item's `boxes.<item id>.caption`.
function parameterAt(data: SpreadScope & Pick<NonNullable<ReturnType<typeof useSpread>>, 'documentParameters'>, path: string) {
  const { definition, documentParameters, values } = data;
  const parts = path.split('.');
  if (parts.length === 1) return { param: own(definition.parameters, path), value: own(values.params, path) };
  if (parts.length === 2 && parts[0] === 'document') return { param: own(documentParameters, parts[1]), value: own(values.document, parts[1]) };
  if (parts.length === 3 && parts[0] === 'boxes') {
    const found = boxAt(data, parts[1]);
    return { param: own(found?.declared.parameters, parts[2]), value: own(found?.resolved?.params, parts[2]) };
  }
  if (parts.length === 3 && parts[0] === 'elements') {
    return { param: own(own(definition.elements, parts[1])?.parameters, parts[2]), value: own(own(values.elements, parts[1])?.params, parts[2]) };
  }
  return { param: undefined, value: undefined };
}

// Shows a string parameter and marks the node for editing. Empty, it shows an editor-only placeholder.
export function Text({ parameter, as, presentation, paragraphs = false, placeholder, fallback, fallbackLabel = 'inherited text', hidden = false, decorative, lang, className, style, rect, ...marker }: Styling & Placement & IssueMarker & DecorativeMarker &
  Language & { parameter: string; as?: TextTag; presentation?: EditorPresentation; paragraphs?: boolean; placeholder?: string; fallback?: string; fallbackLabel?: string; hidden?: boolean }) {
  const data = useSpread();
  const { param, value } = parameterAt(data, parameter);
  if (!param) throw new Error('Text shows parameter ' + parameter + ', which this layout does not declare.');
  if (param.type === 'list') throw new Error('Text shows parameter ' + parameter + ', which is a list. Show its items with their own markup.');
  const tag = as ?? (paragraphs ? 'div' : 'p');
  if (!textTags.has(tag)) throw new Error('Text cannot render as ' + tag + '. Use one of ' + [...textTags].join(', ') + '.');
  if (paragraphs && (param.type !== 'string' || !param.multiline)) throw new Error('Text with paragraphs needs a multiline string parameter: ' + parameter + '.');
  if (paragraphs && !paragraphContainerTags.has(tag)) throw new Error('Text with paragraphs cannot render as ' + tag + '. Use one of ' + [...paragraphContainerTags].join(', ') + '.');
  if (presentation !== undefined && presentation !== 'inline' && presentation !== 'dialog') throw new Error("Text presentation must be 'inline' or 'dialog'.");
  const inline = presentation === 'inline';
  if (inline && param.type !== 'string') throw new Error('Inline Text needs a string parameter: ' + parameter + '.');
  const language = langAttribute(lang, 'Text ' + parameter);
  if (hidden) return null;
  const saved = value === undefined ? '' : String(value);
  const inherited = !saved.trim() && !!fallback?.trim();
  const text = saved.trim() ? saved : inherited ? fallback! : '';
  const empty = !text && renderView(data.book) === 'canvas';
  const hint = placeholder ?? (param.type === 'string' && param.placeholder ? param.placeholder : param.label);
  const formatted = !inherited && param.type === 'string' && param.markdown === 'inline';
  const Tag = tag;
  const content = paragraphs
    ? empty
      ? <p><span className="if-text-placeholder">{hint}</span></p>
      : splitParagraphs(text).map((paragraph, index) => (
        <p key={index}>
          {inherited && renderView(data.book) === 'canvas'
            ? <span className="if-text-inherited" title={'Using ' + fallbackLabel}>{paragraph}</span>
            : formatted ? <FormattedText value={paragraph} /> : paragraph}
        </p>
      ))
    : empty ? <span className="if-text-placeholder">{hint}</span> : inherited && renderView(data.book) === 'canvas'
      ? <span className="if-text-inherited" title={'Using ' + fallbackLabel}>{text}</span>
      : formatted ? <FormattedText value={text} /> : text;
  // The edit marker stays in export, like ctx.edit(), so checks can name the parameter this text shows.
  return <Tag data-edit={parameter} data-empty={empty ? '' : undefined} data-inline-text={inline ? '' : undefined}
    data-multiline={inline && param.type === 'string' && param.multiline ? '' : undefined}
    data-paragraphs={paragraphs ? '' : undefined}
    data-text-fallback={fallback?.trim() ? fallback : undefined} data-text-fallback-label={fallback?.trim() ? fallbackLabel : undefined}
    className={className} style={place(rect, style)} lang={language} {...decorativeOn(decorative)} {...issueOn(marker)}>
    {content}
  </Tag>;
}

// The caption of a photo box's photo, marked so the editor edits it on the page (UI-019). The caption is the photo's,
// saved with it wherever it is placed, so the mark names the box and never a parameter. It renders nothing for an empty
// box, which has no photo to own a caption, nor while the box's Show caption switch (`shows: 'caption'`) is off, so the
// switch and the printed caption always agree. Empty, it shows `placeholder` on the interactive canvas only, as ctx.Text
// does: thumbnails, layout previews, checks, presentation and export get an empty node. On a photo set, `item` names the
// item whose caption it shows, and the mark names the item's key, as a box's names the box.
export function Caption({ box, item, as = 'p', placeholder = 'Add caption', decorative, lang, className, style, rect, ...marker }: Styling & Placement & IssueMarker & DecorativeMarker &
  Language & { box: string; item?: string; as?: TextTag; placeholder?: string }) {
  const data = useSpread();
  const declared = Object.hasOwn(data.definition.boxes, box) ? data.definition.boxes[box] : undefined;
  if (!declared || declared.type === 'markdown') throw new Error('Caption shows the caption of photo box ' + box + ', which this layout does not declare.');
  const { key, resolved } = drawnBox(data, 'Caption', box, item);
  if (!textTags.has(as)) throw new Error('Caption cannot render as ' + as + '. Use one of ' + [...textTags].join(', ') + '.');
  const language = langAttribute(lang, 'Caption ' + box);
  const toggle = captionSwitch(declared.parameters);
  if (!resolved?.photo || (toggle !== undefined && resolved.params[toggle] !== true)) return null;
  const text = resolved.photo.caption ?? '';
  const empty = !text.trim() && renderView(data.book) === 'canvas';
  const Tag = as;
  return <Tag data-caption={key} data-empty={empty ? '' : undefined} className={className} style={place(rect, style)} lang={language} {...decorativeOn(decorative)} {...issueOn(marker)}>
    {empty ? <span className="if-text-placeholder">{placeholder}</span> : text.trim() ? text : null}
  </Tag>;
}

// A value of a `markdown: 'inline'` string parameter as <strong>, <em> and <s>; everything else stays text, never HTML.
// ctx.Text uses it for such parameters; templates use it where they show the value with their own markup.
export function FormattedText({ value }: { value: string }) {
  return <>{parseFormatted(value).map((segment, i) => {
    let node: ReactNode = segment.text;
    if (segment.strike) node = <s>{node}</s>;
    if (segment.italic) node = <em>{node}</em>;
    if (segment.bold) node = <strong>{node}</strong>;
    return <Fragment key={i}>{node}</Fragment>;
  })}</>;
}

/** The visible text of a formatted value, without markers: for anchor titles, alt text and other plain uses. */
export const plainText = (value: string) => plainFormatted(value);

let assets: Record<string, string> = {};
export function setTemplateAssets(next: Record<string, string>) {
  assets = next;
  // Loading a template resets the memo caches of the template it replaces.
  clearMemoizeCaches();
}
export function asset(path: string) {
  const url = assets['assets/' + path];
  if (!url) throw new Error('Missing template asset: ' + path);
  return url;
}

// Returns an identity helper for spread declarations. It exists for TypeScript: `spread({...})` infers each
// spread's parameters, boxes, and elements, and types its render context with the given document parameters.
// The definitions remember the document they were typed with, so loading can report a mismatch with the template's
// own parameters (the authoring types reject it too).
export const spreadFor = (document: Parameters) => <T,>(definition: T) => {
  rememberDocument(definition, document);
  return definition;
};

// The project's files for file parameters, read by `file(id)` during render.
let files: Record<string, ProjectFile> = {};
export function setTemplateFiles(next: Record<string, ProjectFile>) {
  files = next;
}
// The content of a file parameter's value, or undefined when none is assigned or the file cannot be read (the Book
// check reports the latter). Templates parse it themselves and report problems with `issue()` on a rendered node.
export function file(id: string): { name: string; extension: string; text: string } | undefined {
  const found = id && Object.hasOwn(files, id) ? files[id] : undefined;
  return found?.text === undefined ? undefined : { name: found.name, extension: found.extension, text: found.text };
}

export type MemoizeArgument = string | number | boolean | bigint | symbol | null | undefined;
export type MemoizeOptions = { readonly maxEntries?: number };
const defaultMemoizeEntries = 128;
type MemoizeCache = { clear(): void };
const memoizeCaches = new Set<WeakRef<MemoizeCache>>();
function pruneMemoizeCaches() {
  for (const ref of memoizeCaches) if (!ref.deref()) memoizeCaches.delete(ref);
}
function clearMemoizeCaches() {
  for (const ref of memoizeCaches) {
    const cache = ref.deref();
    if (cache) cache.clear();
    else memoizeCaches.delete(ref);
  }
}

// Freezes a memoized result so no caller can change the value another caller receives. Handles cycles and values
// that cannot be frozen, such as views with elements.
function freezeMemoized<T>(value: T, seen = new WeakSet<object>()): T {
  if (value === null || (typeof value !== 'object' && typeof value !== 'function')) return value;
  const object = value as object;
  if (seen.has(object)) return value;
  seen.add(object);
  try { Object.freeze(object); } catch { /* A host object that cannot be frozen stays as it is. */ }
  for (const key of Reflect.ownKeys(object)) {
    const descriptor = Object.getOwnPropertyDescriptor(object, key);
    if (descriptor && 'value' in descriptor) freezeMemoized(descriptor.value, seen);
  }
  return value;
}

/**
 * Wraps a pure calculation so identical calls reuse its result: primitive arguments only, compared by value. Results
 * are frozen, a thrown error is not cached, and the bounded cache (least recently used) is cleared when the template
 * changes. A result is always identical to computing the calculation afresh, so check and export render the same.
 */
export function memoize<Args extends readonly MemoizeArgument[], Result>(fn: (...args: Args) => Result, options: MemoizeOptions = {}): (...args: Args) => Result {
  if (typeof fn !== 'function') throw new TypeError('memoize() expects a function.');
  const maxEntries = options.maxEntries ?? defaultMemoizeEntries;
  if (!Number.isInteger(maxEntries) || maxEntries < 1) throw new RangeError('memoize() maxEntries must be a positive integer.');
  // The returned wrapper keeps this state alive; the registry holds only a weak reference so a discarded template
  // module and its memoized functions can be garbage-collected.
  const state = {
    cache: new Map<string, Memoized<Result>>(),
    symbols: new Map<symbol, number>(),
    nextSymbol: 0,
    clear: () => {},
  };
  state.clear = () => {
    state.cache.clear();
    state.symbols.clear();
    state.nextSymbol = 0;
  };
  memoizeCaches.add(new WeakRef(state));
  pruneMemoizeCaches();
  const keyOf = (args: readonly MemoizeArgument[]) => {
    let key = '';
    for (let i = 0; i < args.length; i++) {
      const arg = args[i];
      key += '|';
      switch (typeof arg) {
        case 'string': key += 's' + arg.length + ':' + arg; break;
        case 'number': key += 'n:' + (Number.isNaN(arg) ? 'NaN' : String(arg)); break;
        case 'bigint': key += 'i:' + arg.toString() + ';'; break;
        case 'boolean': key += arg ? 'b:1' : 'b:0'; break;
        case 'undefined': key += 'u'; break;
        case 'symbol': {
          let id = state.symbols.get(arg);
          if (id === undefined) { id = state.nextSymbol++; state.symbols.set(arg, id); }
          key += 'y:' + id + ';';
          break;
        }
        case 'object':
          if (arg === null) { key += 'l'; break; }
          throw new TypeError('memoize() takes primitive arguments only; argument ' + i + ' is an object.');
        default:
          throw new TypeError('memoize() takes primitive arguments only; argument ' + i + ' is a ' + typeof arg + '.');
      }
    }
    return key;
  };
  return (...args: Args): Result => {
    const key = keyOf(args);
    if (state.cache.has(key)) {
      const known = state.cache.get(key)!;
      state.cache.delete(key);
      state.cache.set(key, known);
      countMemoized(known);
      return known.value;
    }
    const result = calculated(() => freezeMemoized(fn(...args)));
    if (state.cache.size >= maxEntries) {
      const oldest = state.cache.keys().next().value;
      if (oldest !== undefined) state.cache.delete(oldest);
    }
    state.cache.set(key, result);
    return result.value;
  };
}

// Reusable box declarations. The ID stays explicit where the declaration is used: `boxes: { hero: box.photo('Hero') }`.
export const box = {
  photo: (label: string, parameters: Parameters = {}, options: { controls?: ControlItem[]; bar?: string[] } = {}) => ({
    type: 'photo' as const, label, parameters, ...(options.controls ? { controls: options.controls } : {}), ...(options.bar ? { bar: options.bar } : {}),
  }),
  markdown: (label: string, options: { flowOrder?: number; composition?: string; parameters?: Parameters; controls?: ControlItem[]; bar?: string[] } = {}) => ({
    type: 'markdown' as const, label, parameters: options.parameters ?? {}, ...(options.flowOrder !== undefined ? { flowOrder: options.flowOrder } : {}),
    ...(options.composition !== undefined ? { composition: options.composition } : {}),
    ...(options.controls ? { controls: options.controls } : {}), ...(options.bar ? { bar: options.bar } : {}),
  }),
  // Several photo boxes with explicit IDs: `box.photos(['one', 'two'], (id, i) => 'Photo ' + (i + 1))`.
  photos: <K extends string>(ids: readonly K[], label: (id: K, index: number) => string, parameters: Parameters = {}) =>
    Object.fromEntries(ids.map((id, i) => [id, box.photo(label(id, i), parameters)])) as Record<K, { type: 'photo'; label: string; parameters: Parameters }>,
  // An ordered list of photos, for spread and page layouts: `phones: box.photoSet('Phone photos', { max: 60, parameters: { caption } })`.
  photoSet: (label: string, options: { min?: number; max?: number; parameters?: Parameters; controls?: ControlItem[]; bar?: string[] } = {}) => ({
    type: 'photoSet' as const, label, parameters: options.parameters ?? {}, ...(options.min !== undefined ? { min: options.min } : {}),
    ...(options.max !== undefined ? { max: options.max } : {}), ...(options.controls ? { controls: options.controls } : {}),
    ...(options.bar ? { bar: options.bar } : {}),
  }),
};

// A structured finding a template reports about its input, such as a file it cannot parse. Spread the result onto
// a rendered node (a hidden one works in export). The Book check reports it once per spread with code
// `template:<code>`, on the given box or element, or else on the box or element that contains the node.
export type TemplateIssue = {
  code: string; message: string; severity?: 'error' | 'warning';
  box?: string; element?: string; parameter?: string; file?: string;
  details?: Record<string, string | number>; suggestion?: string;
};
export const templateIssueSchema = z.strictObject({
  code: z.string().regex(/^[a-z][a-z0-9-]{0,63}$/, 'Use a lowercase code such as gpx-invalid.'),
  message: z.string().min(1).max(1000), severity: z.enum(['error', 'warning']).default('warning'),
  box: identifier.optional(), element: identifier.optional(), parameter: identifier.optional(), file: z.string().max(256).optional(),
  details: z.record(z.string(), z.union([z.string().max(1000), z.number()])).optional(), suggestion: z.string().max(1000).optional(),
});
export function issue(found: TemplateIssue): Required<IssueMarker> {
  return { 'data-issue': found.message, 'data-issue-info': JSON.stringify(found) };
}

export function Spread(props: Styling & IssueMarker & Language & { children?: ReactNode }) {
  const { format, page } = useSpread();
  if (page) throw new Error('A page layout must render <Page>, not <Spread>.');
  return <Sheet {...props} format={format} />;
}

/** Page-local artwork. The platform supplies its sheet and clips the two halves at the fold. */
export function Page({ className, style, lang, children, ...marker }: Styling & IssueMarker & Language & { children?: ReactNode }) {
  const { format, page, side } = useSpread();
  if (!side) throw new Error('<Page> requires a page layout. Declare it with page().');
  const facing = format.facingPages;
  const vars = {
    '--trim-width': cssMM(format.trim.width), '--trim-height': cssMM(format.trim.height),
    '--bleed-top': cssMM(format.bleed.top), '--bleed-bottom': cssMM(format.bleed.bottom),
    '--safe-top': cssMM(format.safe.top), '--safe-bottom': cssMM(format.safe.bottom),
    ...(facing ? { '--bleed-outside': cssMM(format.bleed.outside), '--safe-outside': cssMM(format.safe.outside),
      '--safe-binding': cssMM(format.safe.binding), '--safe-left': cssMM(side === 'left' ? format.safe.outside : format.safe.binding),
      '--safe-right': cssMM(side === 'left' ? format.safe.binding : format.safe.outside) } : {}),
  } as CSSProperties;
  const content = <div className={['if-page', className].filter(Boolean).join(' ')} data-side={side}
    style={{ position: 'relative', width: cssMM(format.trim.width), height: cssMM(format.trim.height), ...style, ...vars }} lang={langAttribute(lang, 'Page')} {...issueOn(marker)}>{children}</div>;
  if (page) return content;
  return <Sheet format={format}><div style={{ position: 'absolute', left: cssMM(facing && side === 'right' ? format.trim.width : 0) }}>{content}</div></Sheet>;
}

export const runtime = {
  defineTemplate, spreadFor, p, mm, pt, inch, printFormat, Spread, Page, PhotoBox, MarkdownBox, Element, asset, file, geometry, box, issue, capabilities,
  RenderedImage, FormattedText, plainText, Choice, fonts, memoize,
} satisfies Record<typeof runtimeExports[number], unknown>;

// The values `render` reads for one spread: its parameters, the document's, and its boxes and elements.
export function spreadValues(book: RenderProject, template: Template, spread: SpreadState, positions: Record<string, FlowPosition>, page?: PageSide): SpreadValues {
  return artworkValues(book, template.parameters, spread, template.spreads[spread.definition], positions, page);
}

function artworkValues(book: RenderProject, document: Parameters, spread: SpreadState,
  definition: NonNullable<ReturnType<typeof useSpread>>['definition'], positions: Record<string, FlowPosition>, page?: PageSide): SpreadValues {
  const photoBox = (parameters: Parameters, key: string) => {
    const assigned = spread.boxes[key];
    const params = resolveParams(parameters, assigned?.params ?? {});
    const photo = assigned?.photo ? book.photos[assigned.photo] : null;
    if (!photo) return { params, photo: null };
    // The size a template reads is the photo's as the box shows it: a quarter turn swaps width and height.
    const { src: _src, ...metadata } = orientedSize(photo, assigned);
    return { params, photo: metadata };
  };
  const boxes = Object.fromEntries(Object.entries(definition.boxes).map(([id, box]) => {
    // A photo set's items, each read as a photo box under its own key: the first `max`, in saved order.
    if (box.type === 'photoSet') return [id, { items: setItemKeys(definition, spread, id).map((key) => ({ id: key, ...photoBox(box.parameters, key) })) }];
    if (box.type === 'photo') return [id, photoBox(box.parameters, id)];
    return [id, { params: resolveParams(box.parameters, spread.boxes[id]?.params ?? {}), text: positions[spread.id + ':' + (page ? page + ':' : '') + id] ?? null }];
  }));
  const elements = Object.fromEntries(Object.entries(definition.elements).map(([id, element]) => [
    id, { params: resolveParams(element.parameters, spread.elements[id]?.params ?? {}) },
  ]));
  return { params: resolveParams(definition.parameters, spread.params), document: resolveParams(document, book.project.params), boxes, elements };
}

/**
 * The read-only context of an editor opened from this spread: what `render` reads, computed from the saved book the
 * same way. Undefined when the spread no longer exists or its layout is unknown. `key` is a serializable summary,
 * so a caller can tell whether a newer book changed anything the editor sees.
 */
export function editorContext(book: RenderProject, template: Template, spreadId: string, side?: PageSide): { context: EditorContext; key: string } | undefined {
  const { spreads } = book.project;
  // The cover's editors read what its layout reads (CoverRenderContext): the cover has no pages of its own.
  if (spreadId === coverInstance) {
    const covers = coverTemplate(template);
    const cover = book.project.cover && Object.hasOwn(covers.spreads, book.project.cover.definition) ? { ...book.project.cover, id: coverInstance } as SpreadState : undefined;
    if (!cover) return undefined;
    const sequence = pageSequence(spreads.map((state) => layoutFootprint(state, template.spreads)), template.format);
    const index = bookIndex(book, template, sequence);
    const values = spreadValues(book, covers, cover, textAssignments(book, template).positions);
    const context: EditorContext = {
      ...values, pageNumbers: {}, side: undefined, format: resolveFormat(template.format), formatId: template.formatId,
      elements: Object.fromEntries(Object.entries(values.elements).map(([id, element]) => [id, { ...element, rect: null }])),
      book: bookContext(index, coverInstance), spread: coverInstance, layout: cover.definition,
    };
    return { context, key: JSON.stringify([coverInstance, cover.definition, index.pages, index.anchors, index.credits, index.spreads, values, template.formatId]) };
  }
  const index = spreads.findIndex(({ id }) => id === spreadId);
  const spread = scopeSpread(spreads[index], side);
  const definition = spread && template.spreads[spread.definition];
  if (!definition) return undefined;
  const sequence = pageSequence(spreads.map((state) => layoutFootprint(state, template.spreads)), template.format);
  const index_ = bookIndex(book, template, sequence);
  const format = resolveFormat(template.format);
  const values = spreadValues(book, template, spread, textAssignments(book, template).positions, side);
  const allPages = sequence.spreads[index].page;
  const page = side ? { [side]: allPages[side] } : allPages;
  const context: EditorContext = {
    ...values, pageNumbers: page, side: definition.span === 'page' ? side ?? (format.facingPages ? (page.left !== undefined ? 'left' : 'right') : 'page') : undefined, format: spanFits(definition.span, template.format) ? format : lenientFormat(format), formatId: template.formatId,
    elements: Object.fromEntries(Object.entries(values.elements).map(([id, element]) => [id, { ...element, rect: null }])),
    book: bookContext(index_, spread.id, side), spread: spread.id, layout: spread.definition,
  };
  return { context, key: JSON.stringify([spread.id, side, spread.definition, page, index_.pages, index_.anchors, index_.credits, index_.spreads, values, template.formatId]) };
}

const pageTitle = z.string().max(200).optional();
// A returned value as an error message shows it, for any value: JSON.stringify throws on BigInt and circular objects,
// and gives undefined for functions and symbols.
const shownValue = (value: unknown) => {
  let shown: string | undefined;
  try { shown = JSON.stringify(value); } catch { /* shown as a string below */ }
  if (shown === undefined) { try { shown = String(value); } catch { shown = typeof value; } }
  return shown.slice(0, 80);
};
/**
 * The names the layouts give their sheets (`title`), such as a calendar page's month, keyed by spread ID, for the
 * spread list, the canvas and the locations of findings. A sheet shown as two pages joins its pages' names as
 * `sheetLayoutLabel` does, a page without a title standing in with its layout's label. A sheet none of whose layouts
 * names it is left out, so its layout's label stays.
 *
 * A layout that throws ends the reading, unless `failed` takes its error: its sheet is then left out too.
 */
export function pageTitles(book: RenderProject, template: Template, sequence: { spreads: { page: UnitPages }[] }, index: BookIndex,
  positions: Record<string, FlowPosition>, failed?: (spread: string, error: unknown) => void): Record<string, string> {
  const format = resolveFormat(template.format);
  const titles: Record<string, string> = {};
  const read = (sheet: SpreadState, i: number) => {
    let named = false;
    const parts = (sheet.split ? pageSides : [undefined]).map((side) => {
      const spread = scopeSpread(sheet, side);
      const definition = spread?.definition && Object.hasOwn(template.spreads, spread.definition) ? template.spreads[spread.definition] : undefined;
      if (!spread || !definition) return sheet.split ? 'Blank page' : spread?.definition ?? '';
      if (!definition.title) return definition.label;
      const allPages = sequence.spreads[i].page;
      const pageNumbers = side ? { [side]: allPages[side] } : allPages;
      let returned: unknown;
      renderingSpread(spread.id, side);
      try {
        returned = definition.title({ ...spreadValues(book, template, spread, positions, side), pageNumbers,
          side: definition.span === 'page' ? side ?? (format.facingPages ? (pageNumbers.left !== undefined ? 'left' : 'right') : 'page') : undefined,
          format: spanFits(definition.span, template.format) ? format : lenientFormat(format), formatId: template.formatId,
          book: bookContext(index, spread.id, side), spread: spread.id, layout: spread.definition } as TitleContext);
      }
      catch (error) { throw new SpreadError(definition.label + ' could not name its page: ' + (error instanceof Error ? error.message : String(error)), spread.id, { cause: error, page: side }); }
      finally { renderingSpread(undefined); }
      const title = pageTitle.safeParse(returned);
      if (!title.success) throw new SpreadError(definition.label + ' names its page with ' + shownValue(returned) + ': title must return a string of at most 200 characters, or undefined.', spread.id, { page: side });
      const text = title.data?.trim();
      if (!text) return definition.label;
      named = true;
      return text;
    });
    if (named) titles[sheet.id] = parts.join(' / ');
  };
  book.project.spreads.forEach((sheet, i) => {
    if (!failed) return read(sheet, i);
    try { read(sheet, i); } catch (error) { failed(sheet.id, error); }
  });
  return titles;
}

/** The editor context from a newer book, with the format that book chose, as the book render chooses it. */
export const refreshedEditorContext = (book: RenderProject, template: Template, spreadId: string, page?: PageSide) =>
  editorContext(book, chooseFormat(template, book.project.format), spreadId, page);

/** Page measurements are separate from saved values, so a pending or hidden element has no guessed geometry. */
export function withEditorGeometry(context: EditorContext, measurements: unknown): EditorContext {
  const rects = plainRecord(measurements) ? measurements : {};
  return { ...context, elements: Object.fromEntries(Object.entries(context.elements).map(([id, element]) => {
    const rect = rects[id];
    const valid = plainRecord(rect) && ['x', 'y', 'width', 'height'].every((key) => typeof rect[key] === 'number' && Number.isFinite(rect[key])) &&
      (rect.width as number) > 0 && (rect.height as number) > 0;
    return [id, { ...element, rect: valid ? { x: rect.x as number, y: rect.y as number, width: rect.width as number, height: rect.height as number } : null }];
  })) };
}

/**
 * The context an editor sees: the saved book with its draft applied, so helpers reading `context` agree with what
 * the editor shows. A document editor's draft is its own document parameters; an element editor's is the element's
 * values (including the generated controls' draft) and the layout parameters it owns.
 */
export function withEditorDraft(context: EditorContext, draft: { document: Values } | { element: string; values: Values; spread: Values }): EditorContext {
  if ('document' in draft) return { ...context, document: { ...context.document, ...draft.document } };
  return { ...context, params: { ...context.params, ...draft.spread },
    elements: { ...context.elements, [draft.element]: { ...context.elements[draft.element], params: { ...context.elements[draft.element]?.params, ...draft.values } } } };
}

/**
 * The exterior cover's sheet: the whole wrap, bleed included, with the cover's layout drawn at its trim. The platform
 * draws the sheet, as `<Spread>` draws a spread's, so the cover layout returns only its artwork. `template` is the cover
 * template (`coverTemplate`).
 */
// `placeholder`: in the editor's book view, a cover without a layout holds its place as a strip of the cover's width,
// not as a blank sheet of its size, which would look like a cover that prints empty.
// `positions` are the cover's Markdown boxes' (textAssignments), by `.cover:box`.
export function CoverSheet({ book, template, cover, geometry: resolved, interiorPages, index, positions = {}, placeholder = false }: {
  book: RenderProject; template: Template; cover?: CoverState; geometry: ResolvedCover; interiorPages: number; index: BookIndex;
  positions?: Record<string, FlowPosition>; placeholder?: boolean;
}) {
  const { sheet, trim } = resolved;
  const known = !!cover && Object.hasOwn(template.spreads, cover.definition);
  const unset = placeholder && !known;
  return <div className={'if-sheet if-cover-sheet' + (unset ? ' if-cover-unset' : '')}
    style={{ width: cssMM(sheet.width), height: cssMM(unset ? Math.min(sheet.height, coverPlaceholderHeight) : sheet.height) }}>
    <div className="if-spread if-cover-trim" style={{ left: cssMM(-sheet.x), top: cssMM(-sheet.y), width: cssMM(trim.width), height: cssMM(trim.height) }}>
      {known && <LayoutView key={cover.definition} book={book} template={template} format={resolveFormat(template.format)}
        spread={{ ...cover, id: coverInstance } as SpreadState} page={{}} index={index} positions={positions} renderPhotos cover={{ geometry: resolved, interiorPages }} />}
    </div>
  </div>;
}

// `lazyPhotos` leaves photo sources in data-src until spreads come near the viewport.
export function SpreadView(props: {
  book: RenderProject; template: Template; format: ResolvedFormat; spread: SpreadState; bookSpread?: string;
  page: RenderContext['pageNumbers']; index: BookIndex; positions: Record<string, FlowPosition>; renderPhotos: boolean; lazyPhotos?: boolean;
  facing?: FacingResolution;
}) {
  const { spread, format, template, facing } = props;
  // Keyed by layout: a render into the same root must not keep one layout's components, such as a
  // RenderedImage in the same place with the same inputs, for another layout that draws something else.
  if (!spread.split) {
    const singleSide = format.facingPages
      ? (props.page.left !== undefined && props.page.right === undefined ? 'left'
        : props.page.right !== undefined && props.page.left === undefined ? 'right' : undefined)
      : undefined;
    return <MemoLayoutView key={spread.definition} {...props} spreadState={spread} spreadId={spread.id}
      facingPage={singleSide ? facing?.resolved?.get(spread.id + ':' + singleSide) : undefined}
      facingRequested={facing?.requested} />;
  }
  // Even a mismatched split spread remains a two-page sheet in the editor; export checks report the mismatch.
  return <Sheet format={format}>{pageSides.map((side) => {
    const state = spread.pages?.[side];
    const outside = format.facingPages ? format.bleed.outside : format.bleed.left;
    return <div key={side} data-if-page={side} className="if-page-clip" style={{ position: 'absolute', overflow: 'hidden',
      left: cssMM(side === 'left' ? -outside : format.trim.width), top: cssMM(-format.bleed.top),
      width: cssMM(format.trim.width + outside), height: cssMM(format.height) }}>
      {/* The page's own layout, which a split sheet's `definition` does not name: drawn pictures are cached by it. */}
      <div data-layout={state?.definition} style={{ position: 'absolute', left: cssMM(side === 'left' ? outside : 0), top: cssMM(format.bleed.top) }}>
        {state?.definition && <MemoLayoutView key={state.definition} {...props}
          spread={{ ...state, id: spread.id, definition: state.definition }}
          spreadState={state} spreadId={spread.id}
          side={side} scopePage={side} page={{ [side]: props.page[side] }} pageNumber={props.page[side]}
          facingPage={facing?.resolved?.get(spread.id + ':' + side)}
          facingRequested={facing?.requested} />}
      </div>
    </div>;
  })}</Sheet>;
}

type LayoutViewProps = {
  book: RenderProject; template: Template; format: ResolvedFormat; spread: SpreadState; bookSpread?: string;
  spreadState?: unknown; spreadId?: string; pageNumber?: number;
  page: RenderContext['pageNumbers']; index: BookIndex; positions: Record<string, FlowPosition>; renderPhotos: boolean; lazyPhotos?: boolean;
  side?: PageSide; scopePage?: PageSide; cover?: { geometry: ResolvedCover; interiorPages: number };
  facingPage?: FacingPage; facingRequested?: Set<string>;
};

// One layout instance: a spread's layout, a page's, or the exterior cover's (`cover`, with the cover template).
function LayoutView({ book, template, format, spread, page, index, positions, renderPhotos, lazyPhotos = false, bookSpread = spread.id,
  side: selected, scopePage, cover, facingPage, facingRequested }: LayoutViewProps) {
  const definition = template.spreads[spread.definition];
  if (!definition) throw new Error('Spread ' + spread.id + ' uses an unknown definition: ' + spread.definition + '.');
  if (cover) return <CoverLayoutView {...{ book, template, format, spread, index, definition, cover, positions }} />;
  if (scopePage && definition.span !== 'page') throw new Error('The ' + scopePage + ' page requires a page layout.');
  const side = definition.span === 'page' ? selected ?? (format.facingPages ? (page.left !== undefined ? 'left' : 'right') : 'page') : undefined;
  if (side && side !== 'page' && definition.sides && !definition.sides.includes(side)) throw new Error('Layout ' + spread.definition + ' is not allowed on the ' + side + ' page.');
  const values = spreadValues(book, template, spread, positions, scopePage);
  const fits = spanFits(definition.span, template.format) && (!scopePage || format.facingPages);
  const facingSide = format.facingPages && (side === 'left' || side === 'right') ? side : undefined;
  const facing = (): FacingPage | undefined => {
    if (!facingSide) return undefined;
    facingRequested?.add(spread.id + ':' + facingSide);
    return facingPage;
  };
  const timed = layoutTimer(spread.id, scopePage, spread.definition);
  renderingSpread(spread.id, scopePage);
  let content: ReturnType<typeof definition.render>;
  try {
    content = definition.render({
      ...values, pageNumbers: side && side !== 'page' ? { [side]: page[side] } : page, side, format: fits ? format : lenientFormat(format), formatId: template.formatId, mode: book.mode, view: renderView(book),
      spread: bookSpread, layout: spread.definition,
      edit: (...paths) => paths.length ? { 'data-edit': paths.join(' ') } : {},
      book: bookContext(index, spread.id, scopePage), facing, geometry: boundGeometry(format, { lenient: !fits, side }),
      PhotoBox, MarkdownBox, Element, Text, Caption, PhotoSetTarget,
    });
  } catch (error) {
    throw new SpreadError(definition.label + ' could not render: ' + (error instanceof Error ? error.message : String(error)), spread.id, { cause: error, page: scopePage });
  } finally {
    renderingSpread(undefined);
  }
  return <SpreadData.Provider value={{ book, spread, format, renderPhotos, definition, documentParameters: template.parameters,
    values, lazyPhotos, page: scopePage, side }}>{content}{timed && <LayoutTimeEnd end={timed} />}</SpreadData.Provider>;
}

// Skips untouched layouts during a two-pass facing-page render: only a page whose `facingPage` changed re-renders.
const MemoLayoutView = memo(LayoutView, (prev, next) =>
  prev.book === next.book &&
  prev.template === next.template &&
  prev.format === next.format &&
  prev.spreadState === next.spreadState &&
  prev.spreadId === next.spreadId &&
  prev.bookSpread === next.bookSpread &&
  (prev.scopePage ? prev.pageNumber === next.pageNumber : prev.page === next.page) &&
  prev.index === next.index &&
  prev.positions === next.positions &&
  prev.renderPhotos === next.renderPhotos &&
  prev.lazyPhotos === next.lazyPhotos &&
  prev.side === next.side &&
  prev.scopePage === next.scopePage &&
  prev.cover === next.cover &&
  prev.facingPage === next.facingPage
);

// The cover's layout: the context of a spread layout without its place among the pages, and the cover's own sheet.
function CoverLayoutView({ book, template, format, spread, index, definition, cover, positions }: {
  book: RenderProject; template: Template; format: ResolvedFormat; spread: SpreadState; index: BookIndex;
  definition: Template['spreads'][string]; cover: { geometry: ResolvedCover; interiorPages: number }; positions: Record<string, FlowPosition>;
}) {
  const values = spreadValues(book, template, spread, positions);
  const timed = layoutTimer(spread.id, undefined, spread.definition);
  renderingSpread(spread.id);
  let content: ReactNode;
  try {
    const context: CoverRenderContext = {
      ...values, format, formatId: template.formatId, mode: book.mode, view: renderView(book), layout: spread.definition,
      edit: (...paths) => paths.length ? { 'data-edit': paths.join(' ') } : {},
      book: bookContext(index, spread.id), geometry: { inset: geometry.inset, grid: geometry.grid, css: geometry.css },
      cover: cover.geometry, interiorPageCount: cover.interiorPages, PhotoBox, MarkdownBox, Element, Text, Caption,
    };
    content = (definition.render as unknown as (context: CoverRenderContext) => ReactNode)(context);
  } catch (error) {
    throw new SpreadError(definition.label + ' could not render: ' + (error instanceof Error ? error.message : String(error)), spread.id, { cause: error });
  } finally {
    renderingSpread(undefined);
  }
  // Photos are sized for the cover's own output resolution.
  return <SpreadData.Provider value={{ book, spread, format: { ...format, resolution: cover.geometry.output.resolution }, renderPhotos: true, definition,
    documentParameters: template.parameters, values, lazyPhotos: false }}>{content}{timed && <LayoutTimeEnd end={timed} />}</SpreadData.Provider>;
}
