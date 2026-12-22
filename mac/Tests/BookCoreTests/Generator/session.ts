// The open book of the desktop app without the disk: `ProjectSession` (desktop/project-session.ts) around the real rules,
// with what a save writes (`updateProject` of desktop/project.ts) as text. Those two only work on a book folder.
import { textsAt } from '../../../../desktop/project-session';
import { parseDocument, photoIndexSchema, projectSchema, withBookFormat } from '../../../../src/project';
import type { ProjectFiles } from '../../../../src/project';
import { applyProjectCommands } from '../../../../src/project-commands';
import { locatorOf, relocatedEntry } from '../../../../src/source-locator';
import { clone, loadFiles, pretty } from './shared';
import type { Json } from './shared';

export const bookID = '00000000-0000-4000-8000-000000000001';
export type Written = { project?: string; photos?: string };
type Entry = { files: ProjectFiles; label: string };

const filesOf = (book: ProjectFiles): ProjectFiles => clone({ project: book.project, photoIndex: book.photoIndex });
const same = (a: ProjectFiles, b: ProjectFiles) => JSON.stringify(a.project) === JSON.stringify(b.project) && JSON.stringify(a.photoIndex) === JSON.stringify(b.photoIndex);

/** `updateProject`: the book after a save, and the files it wrote. */
export function save(base: ProjectFiles, files: ProjectFiles): { next: ProjectFiles; written: Written } {
  const photoIndex = parseDocument(photoIndexSchema, files.photoIndex, 'photos.json');
  let project = withBookFormat(parseDocument(projectSchema, { ...files.project, ...(base.project.bookId ? { bookId: base.project.bookId } : {}) }, 'project.json'), photoIndex);
  const unchanged = pretty(base.project) === pretty(project);
  if (!project.bookId && !unchanged) project = withBookFormat(parseDocument(projectSchema, { ...project, bookId: bookID }, 'project.json'), photoIndex);
  const projectChanged = !unchanged || project.bookId !== base.project.bookId, photosChanged = pretty(base.photoIndex) !== pretty(photoIndex);
  if (!projectChanged && !photosChanged) return { next: base, written: {} };
  return { next: { project, photoIndex }, written: { ...(projectChanged ? { project: pretty(project) } : {}), ...(photosChanged ? { photos: pretty(photoIndex) } : {}) } };
}

/** The files Undo and Redo save: an earlier state in the book as it is now. */
export function restored(then: ProjectFiles, now: ProjectFiles): ProjectFiles {
  const files = filesOf(then);
  files.project.texts = textsAt(files.project.texts, now.project.texts);
  files.project.files = { ...files.project.files, ...now.project.files };
  files.photoIndex = { ...now.photoIndex, ...files.photoIndex };
  for (const [id, current] of Object.entries(now.photoIndex)) {
    if (!files.photoIndex[id]) continue;
    files.photoIndex[id] = relocatedEntry(files.photoIndex[id], locatorOf(current));
  }
  return files;
}

export class Session {
  book: ProjectFiles;
  private past: Entry[] = [];
  private future: Entry[] = [];
  constructor(project: string, photos: string, readonly template: Json) { this.book = loadFiles(project, photos); }

  /** `plan` stands in for `applyProjectCommands` where the editor changes the book itself. */
  apply(operations: unknown, plan = (files: ProjectFiles): ReturnType<typeof applyProjectCommands> => applyProjectCommands(files, this.template, operations)) {
    const planned = plan(this.book), { next, written } = save(this.book, planned.files);
    if (!same(this.book, next)) {
      this.past.push({ files: filesOf(this.book), label: 'Book edit' });
      if (this.past.length > 100) this.past.shift();
      this.future = [];
    }
    this.book = next;
    return { planned, written };
  }
  step(direction: 'undo' | 'redo'): Written {
    const [source, destination] = direction === 'undo' ? [this.past, this.future] : [this.future, this.past];
    const entry = source.at(-1);
    if (!entry) return {};
    const { next, written } = save(this.book, restored(entry.files, this.book));
    source.pop();
    destination.push({ files: filesOf(this.book), label: entry.label });
    this.book = next;
    return written;
  }
}
