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
 * the app keeps it out of the file until an edit actually changes it: a book is never written merely because it
 * was opened, or because something else in it changed.
 */
export function withDefaultCover<P extends { format?: string; cover?: CoverState }>(project: P, template: CoverOffer): P {
  const layouts = coverLayoutsOffered(project, template);
  const [definition] = Object.keys(layouts);
  if (definition === undefined || (project.cover && Object.hasOwn(layouts, project.cover.definition))) return project;
  return { ...project, cover: project.cover ? { ...project.cover, definition } : blankCover(definition) };
}
