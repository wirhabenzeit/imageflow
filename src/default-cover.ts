import { coverLayoutsFor } from './cover';
import type { CoverState } from './project';

/**
 * What a template declares about its exterior cover, as `TemplateInfo` carries it: the format in use, the labels of
 * all formats, the cover format of each format that has one and the cover layouts with the formats each one fits.
 */
export type CoverOffer = {
  formatId: string;
  formats: Readonly<Record<string, unknown>>;
  coverFormats?: Readonly<Record<string, unknown>>;
  coverLayouts?: Readonly<Record<string, { formats?: readonly string[] }>>;
};

/** The format a project reads its template in: its own choice, else the template's default. Undefined for a choice the template does not know. */
function formatOf(project: { format?: string }, template: CoverOffer) {
  if (!Object.keys(template.formats).length) return template.formatId;
  if (project.format === undefined) return template.formatId;
  return Object.hasOwn(template.formats, project.format) ? project.format : undefined;
}

/** The cover layouts the project's format offers; none when that format has no exterior cover. */
export function coverLayoutsOffered(project: { format?: string }, template: CoverOffer) {
  const format = formatOf(project, template);
  if (format === undefined || !template.coverFormats || !Object.hasOwn(template.coverFormats, format)) return {};
  return coverLayoutsFor(template.coverLayouts, format);
}

/** The cover layout a book starts with: the first one the project's format offers, if it offers a cover at all. */
export function defaultCoverLayout(project: { format?: string }, template: CoverOffer): string | undefined {
  return Object.keys(coverLayoutsOffered(project, template))[0];
}

/** A cover with no content yet, in the given layout. */
export const blankCover = (definition: string): CoverState => ({ definition, params: {}, boxes: {}, elements: {} });

/**
 * The project as the book model has it once its template is known: when the format offers an exterior cover, the book
 * always has one, in the first cover layout unless it names one of the format's layouts already, possibly with no
 * photos or texts yet. A cover saved in a layout the format does not offer keeps its content and shows the default
 * layout. A format without a cover leaves the project as it is, and a project that has the cover it needs is returned
 * as it came.
 *
 * This only completes the state in memory. Whatever loads a book calls it so every part of the app sees a cover, and
 * `storedCover` keeps it out of the file until an edit actually changes it: a book is never written merely because it
 * was opened, or because something else in it changed.
 */
export function withDefaultCover<P extends { format?: string; cover?: CoverState }>(project: P, template: CoverOffer): P {
  const layouts = coverLayoutsOffered(project, template);
  const [definition] = Object.keys(layouts);
  if (definition === undefined || (project.cover && Object.hasOwn(layouts, project.cover.definition))) return project;
  return { ...project, cover: project.cover ? { ...project.cover, definition } : blankCover(definition) };
}

/** Structural equality of two saved states, whatever the order of their keys. */
function same(a: unknown, b: unknown): boolean {
  if (a === b) return true;
  if (typeof a !== 'object' || typeof b !== 'object' || !a || !b || Array.isArray(a) !== Array.isArray(b)) return false;
  const left = Object.entries(a), right = Object.entries(b);
  return left.length === right.length && left.every(([key, value]) => Object.hasOwn(b, key) && same(value, (b as Record<string, unknown>)[key]));
}

/**
 * What to write of an edited project whose cover was completed in memory: when the edit left the cover as `saved`
 * completes in the edit's format (a format switch included, and a cover saved in a layout the new format lacks), the cover
 * stays exactly as it was saved, absent if it was absent, so the file gains no `cover` key and its `schemaVersion` does
 * not rise to 3. The same holds for the cover `saved` completes to in its own format: an edit starts from that one, and
 * a switch to a format without a cover leaves it in the project untouched. An edit that changed the cover is returned
 * as it is, and the cover is written.
 */
export function storedCover<P extends { format?: string; cover?: CoverState }>(result: P, saved: P, template: CoverOffer): P {
  if (!same(result.cover, withDefaultCover({ ...saved, format: result.format }, template).cover) &&
      !same(result.cover, withDefaultCover(saved, template).cover)) return result;
  // The cover keeps its place among the keys, so a file that is written back unchanged is byte for byte as it was.
  if (saved.cover !== undefined) return { ...result, cover: saved.cover };
  if (!Object.hasOwn(result, 'cover')) return result;
  const { cover: _completed, ...rest } = result;
  return rest as P;
}
