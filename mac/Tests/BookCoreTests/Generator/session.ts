// The open book of the desktop app without the disk: `ProjectSession` (desktop/project-session.ts) around the real rules,
// with what a save writes (`updateProject` of desktop/project.ts) as text. Those two only work on a book folder.
import { textsAt } from '../../../../desktop/project-session';
import { parseDocument, photoIndexSchema, projectSchema, withBookFormat } from '../../../../src/project';
import type { ProjectFiles } from '../../../../src/project';
import { applyProjectCommands, ProjectCommandError } from '../../../../src/project-commands';
import { locatorOf, relocatedEntry } from '../../../../src/source-locator';
import { clone, inFormat, loadFiles, pretty } from './shared';
import type { Json } from './shared';

export const bookID = '00000000-0000-4000-8000-000000000001';
export type Written = { project?: string; photos?: string };
type Membership = { photos: string[]; texts: string[]; files: string[] };
type Entry = { files: ProjectFiles; label: string; membership?: Membership };
/** `changesSources`: the step is an import or takes sources out (`preserveSources` of `record` is its opposite). Not
 * `undoable`: a source is somewhere else now, which is no step. */
export type Recording = { changesSources?: boolean; undoable?: boolean };

const changedKeys = (before: object, after: object) => [...new Set([...Object.keys(before), ...Object.keys(after)])].filter((id) => Object.hasOwn(before, id) !== Object.hasOwn(after, id));
const filesOf = (book: ProjectFiles): ProjectFiles => clone({ project: book.project, photoIndex: book.photoIndex });
const same = (a: ProjectFiles, b: ProjectFiles) => JSON.stringify(a.project) === JSON.stringify(b.project) && JSON.stringify(a.photoIndex) === JSON.stringify(b.photoIndex);

/** A book that `updateProject` does not save, after the commands accepted the batch: it says so in a plain error, without
 * a code or the number of an operation. */
export class SaveRefused extends Error { readonly code = 'SAVE_REFUSED'; readonly operationIndex = undefined; }
export const isRefusal = (error: unknown): error is ProjectCommandError | SaveRefused => error instanceof ProjectCommandError || error instanceof SaveRefused;
const parsed: typeof parseDocument = (schema, input, label) => {
  try { return parseDocument(schema, input, label); } catch (error) { throw new SaveRefused((error as Error).message); }
};

/** `updateProject`: the book after a save, and the files it wrote. */
export function save(base: ProjectFiles, files: ProjectFiles): { next: ProjectFiles; written: Written } {
  const photoIndex = parsed(photoIndexSchema, files.photoIndex, 'photos.json');
  let project = withBookFormat(parsed(projectSchema, { ...files.project, ...(base.project.bookId ? { bookId: base.project.bookId } : {}) }, 'project.json'), photoIndex);
  const unchanged = pretty(base.project) === pretty(project);
  if (!project.bookId && !unchanged) project = withBookFormat(parsed(projectSchema, { ...project, bookId: bookID }, 'project.json'), photoIndex);
  const projectChanged = !unchanged || project.bookId !== base.project.bookId, photosChanged = pretty(base.photoIndex) !== pretty(photoIndex);
  if (!projectChanged && !photosChanged) return { next: base, written: {} };
  return { next: { project, photoIndex }, written: { ...(projectChanged ? { project: pretty(project) } : {}), ...(photosChanged ? { photos: pretty(photoIndex) } : {}) } };
}

/** The files Undo and Redo save: an earlier state in the book as it is now. */
export function restored(then: ProjectFiles, now: ProjectFiles, membership?: Membership): ProjectFiles {
  const files = filesOf(then);
  files.project.texts = textsAt(files.project.texts, now.project.texts);
  files.project.files = { ...files.project.files, ...now.project.files };
  files.photoIndex = { ...now.photoIndex, ...files.photoIndex };
  for (const [id, current] of Object.entries(now.photoIndex)) {
    if (!files.photoIndex[id]) continue;
    files.photoIndex[id] = relocatedEntry(files.photoIndex[id], locatorOf(current));
  }
  for (const id of membership?.photos ?? []) if (!Object.hasOwn(then.photoIndex, id)) delete files.photoIndex[id];
  for (const kind of ['texts', 'files'] as const) for (const id of membership?.[kind] ?? []) if (!Object.hasOwn(then.project[kind], id)) delete files.project[kind][id];
  return files;
}

export class Session {
  book: ProjectFiles;
  private past: Entry[] = [];
  private future: Entry[] = [];
  /** `declared`: what the template declares, in the format the book has when it is opened. */
  constructor(project: string, photos: string, private readonly declared: Json) { this.book = loadFiles(project, photos); }
  /** What it declares in the format the book has now. */
  get template(): Json { return inFormat(this.declared, this.book.project.format); }

  /** `plan` stands in for `applyProjectCommands` where the editor changes the book itself. */
  apply(operations: unknown, plan = (files: ProjectFiles): ReturnType<typeof applyProjectCommands> => applyProjectCommands(files, this.template, operations)) {
    const planned = plan(this.book);
    return { planned, written: this.record(planned.files, { changesSources: planned.removedSources }) };
  }
  /** `updateProject` and `ProjectSession.record` */
  record(files: ProjectFiles, { changesSources = false, undoable = true }: Recording = {}): Written {
    const { next, written } = save(this.book, files), before = this.book;
    if (undoable && !same(before, next)) {
      const membership = changesSources ? {
        photos: changedKeys(before.photoIndex, next.photoIndex), texts: changedKeys(before.project.texts, next.project.texts), files: changedKeys(before.project.files, next.project.files) } : undefined;
      this.past.push({ files: filesOf(before), label: 'Book edit', membership });
      if (this.past.length > 100) this.past.shift();
      this.future = [];
    }
    this.book = next;
    return written;
  }
  step(direction: 'undo' | 'redo'): Written {
    const [source, destination] = direction === 'undo' ? [this.past, this.future] : [this.future, this.past];
    const entry = source.at(-1);
    if (!entry) return {};
    const { next, written } = save(this.book, restored(entry.files, this.book, entry.membership));
    source.pop();
    destination.push({ files: filesOf(this.book), label: entry.label, membership: entry.membership });
    this.book = next;
    return written;
  }
}
