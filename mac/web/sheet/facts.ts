// What a book's sheets are, as the sheet editor shows them: the format in use, the pages its spreads print, and the
// exterior cover its format completes the book to. All of it follows from the saved book and the template's
// declarations, which is why the app's Inspector and canvas can be drawn without the page's help except for `marks`.
import { coverLayoutsFor, coverPlaceholderHeight, resolveCover } from '../../../src/cover';
import type { CoverResolution, CoverFormat } from '../../../src/cover';
import { withDefaultCover } from '../../../src/default-cover';
import { pageSequence, resolveFormat } from '../../../src/format';
import type { ResolvedFormat, UnitPages } from '../../../src/format';
import { layoutFootprint } from '../../../src/layouts';
import { coverInstance, coverSheet, emptyCoverSheet } from '../../../src/project';
import type { ProjectSummary } from '../../../src/book-summary';
import type { TemplateInfo } from '../../../src/template-info';
import type { SpreadState } from '../../../src/project';

export type BookFacts = {
  /** The book with the cover its format completes it to; the saved one until the template is known. */
  summary: ProjectSummary | undefined;
  format: ResolvedFormat | undefined;
  /** Which page each spread prints, as the arrows and the page selection follow them. */
  sequence: ReturnType<typeof pageSequence> | undefined;
  /** The cover's geometry, when the format in use offers one. */
  coverGeometry: Exclude<CoverResolution, { status: 'unavailable' }> | undefined;
  /** The layout the book's cover state has, of those the format offers. */
  coverDefinition: NonNullable<TemplateInfo['coverLayouts']>[string] | undefined;
  /** The cover as a sheet, or undefined while the format offers no cover. */
  coverAsSheet: SpreadState | undefined;
  coverLabel: string;
  /** The cover's sheet in millimetres, as small as the placeholder strip while it has no layout. */
  coverSheetSize: { widthMm: number; heightMm: number } | undefined;
};

/** The format in use, or undefined where the template declares one the editor cannot resolve. */
function formatOf(template: TemplateInfo | undefined) {
  try {
    return template && resolveFormat(template.format);
  } catch {
    return undefined;
  }
}

/** The cover's geometry, as the canvas draws it (App.tsx, `coverGeometry`): undefined without a cover. */
export function coverGeometryOf(template: TemplateInfo | undefined, sequence: ReturnType<typeof pageSequence> | undefined,
  projectFormat: string | undefined): Exclude<CoverResolution, { status: 'unavailable' }> | undefined {
  if (!template || !sequence || !Object.keys(coverLayoutsFor(template.coverLayouts, template.formatId)).length) return undefined;
  // A book that chose another of the template's formats takes that format's cover, not this one's.
  if (projectFormat && Object.keys(template.formats).length && projectFormat !== template.formatId) return undefined;
  const cover = template.coverFormats && Object.hasOwn(template.coverFormats, template.formatId)
    ? template.coverFormats[template.formatId] as CoverFormat : undefined;
  const geometry = resolveCover({ interior: template.format, cover }, sequence.count);
  return geometry.status === 'unavailable' ? undefined : geometry;
}

/** What the window's canvas calls the cover, guides and all (App.tsx, `coverLabel`). */
export function coverLabelOf(coverGeometry: BookFacts['coverGeometry'], coverDefinition: BookFacts['coverDefinition']): string {
  if (!coverGeometry) return 'Cover';
  const size = [coverGeometry.geometry.sheet.width, coverGeometry.geometry.sheet.height].map((mm) => Number(mm.toFixed(1))).join(' × ');
  return 'Cover' + (coverDefinition ? ' · ' + coverDefinition.label : ' · Choose a layout') + ' · ' + size + ' mm' +
    (coverGeometry.status === 'provisional' ? ' · draft size for ' + coverGeometry.previewPages + ' pages' : '');
}

/** The pages a spread prints, by its place in the book. */
export function pagesOf(facts: BookFacts, spread: string): UnitPages {
  const at = facts.summary?.project.spreads.findIndex((item) => item.id === spread) ?? -1;
  return at >= 0 ? facts.sequence?.spreads[at]?.page ?? {} : {};
}

/** A sheet of the book by ID: a spread, the cover, or the empty cover while it has no saved state. */
export function sheetOf(facts: BookFacts, id: string | undefined): SpreadState | undefined {
  if (id === coverInstance) return facts.coverAsSheet ?? (facts.coverGeometry ? emptyCoverSheet : undefined);
  return facts.summary?.project.spreads.find((spread) => spread.id === id);
}

/** Whether the book has the sheet `id`, cover included, as `openSheet` asks for it. */
export function hasSheet(facts: BookFacts, id: string): boolean {
  return id === coverInstance ? !!facts.coverGeometry : !!sheetOf(facts, id);
}

/** The book's sheets in the order the app shows them: the cover, where there is one, then the spreads. */
export function sheetIds(facts: BookFacts): string[] {
  return [...(facts.coverGeometry ? [coverInstance] : []), ...(facts.summary?.project.spreads ?? []).map((spread) => spread.id)];
}

/** The sheet now at a place of the book, or the last one before it; none in a book without sheets. */
export function sheetInPlace(facts: BookFacts, place: number): string | undefined {
  const ids = sheetIds(facts);
  return ids[Math.max(0, Math.min(place, ids.length - 1))];
}

/**
 * What follows from the saved book and the template. `saved` is adopted as it comes; the template may arrive after
 * the book. The book as the app shows it has the cover its format completes it to (withDefaultCover), possibly with
 * nothing in it yet, so the cover is a sheet and has a layout before anything is saved of it; the saved book keeps
 * what it has (App.tsx, `summary`).
 */
export function bookFacts(saved: ProjectSummary | undefined, template: TemplateInfo | undefined): BookFacts {
  const format = formatOf(template);
  // The book with the cover its format completes it to; the saved one, as long as it needs no completing.
  const summary = saved && template ? completeCover(saved, template) : saved;
  const sequence = template && saved
    ? pageSequence(saved.project.spreads.map((spread) => layoutFootprint(spread, template.spreads)), template.format)
    : undefined;
  const coverGeometry = coverGeometryOf(template, sequence, saved?.project.format);
  const coverState = summary?.project.cover;
  const layouts = template ? coverLayoutsFor(template.coverLayouts, template.formatId) : {};
  const coverDefinition = coverState && Object.hasOwn(layouts, coverState.definition) ? layouts[coverState.definition] : undefined;
  const sheet = coverGeometry?.geometry.sheet;
  return {
    summary,
    format,
    sequence,
    coverGeometry,
    coverDefinition,
    coverAsSheet: coverGeometry ? coverSheet(coverState) : undefined,
    coverLabel: coverLabelOf(coverGeometry, coverDefinition),
    coverSheetSize: sheet && coverGeometry
      ? { widthMm: sheet.width, heightMm: !coverDefinition ? Math.min(sheet.height, coverPlaceholderHeight) : sheet.height }
      : undefined,
  };
}

/** The book with the cover its format completes it to, or the saved one when it needs no completing. */
function completeCover(saved: ProjectSummary, template: TemplateInfo): ProjectSummary {
  const project = withDefaultCover(saved.project, template);
  return project === saved.project ? saved : { ...saved, project };
}
