import { randomUUID } from 'node:crypto';
import type { Project, ProjectFiles } from '../src/project';
import { textDialectId, withTextDialect } from '../src/source-locations';
import { locatorOf, relocatedEntry } from '../src/source-locator';
import type { HistoryState } from '../src/desktop';
import { updateProject } from './project';
import type { SaveCheckpoint } from './persistence';
import type { OpenProject } from './project';
import { ProjectInputIndex } from './revisions';
import { CheckRenditionCache } from './check-cache';

/**
 * The texts of an earlier state with the references the book has now: where a text is, is never undone (a location
 * repair survives), but the dialect it is written in is book state like any setting (ADR 0015) and goes back.
 */
export const textsAt = (then: Project['texts'], now: Project['texts']): Project['texts'] => ({ ...then,
  ...Object.fromEntries(Object.entries(now).map(([id, reference]) => [id, Object.hasOwn(then, id) ? withTextDialect(reference, textDialectId(then[id])) : reference])) });

type Membership = { photos: string[]; texts: string[]; files: string[] };
type Entry = { files: ProjectFiles; label: string; membership?: Membership };
const changedKeys = (before: object, after: object) => [...new Set([...Object.keys(before), ...Object.keys(after)])]
  .filter((id) => Object.hasOwn(before, id) !== Object.hasOwn(after, id));
const filesOf = (book: ProjectFiles): ProjectFiles => structuredClone({ project: book.project, photoIndex: book.photoIndex });
const same = (a: ProjectFiles, b: ProjectFiles) => JSON.stringify(a.project) === JSON.stringify(b.project) &&
  JSON.stringify(a.photoIndex) === JSON.stringify(b.photoIndex);

/** One app-owned history shared by UI saves, agent batches and imports onto a spread. */
export class ProjectSession {
  readonly handle = randomUUID();
  inputs: ProjectInputIndex;
  readonly renditions = new CheckRenditionCache();
  private past: Entry[] = [];
  private opened: ProjectFiles;
  private future: Entry[] = [];
  /** Why the history was cleared, while nothing was recorded since (`HistoryState.reset`). */
  private resetBy?: HistoryState['reset'];
  readonly receipts = new Map<string, { request: string; result: Record<string, unknown> }>();
  constructor(public book: OpenProject) {
    this.inputs = new ProjectInputIndex(book.folder);
    this.opened = filesOf(book);
  }

  relocate(folder: string) {
    this.inputs.close();
    this.inputs = new ProjectInputIndex(folder);
  }

  close() {
    this.inputs.close();
    return this.renditions.close();
  }

  private invalidateManifests(book: ProjectFiles) {
    if (JSON.stringify(this.book.project) !== JSON.stringify(book.project)) this.inputs.invalidate('project.json');
    if (JSON.stringify(this.book.photoIndex) !== JSON.stringify(book.photoIndex)) this.inputs.invalidate('photos.json');
  }

  /** Every state this session can bring back: the book's own, and those of Undo, Redo and Revert to Last Opened. */
  get states(): ProjectFiles[] {
    return [filesOf(this.book), this.opened, ...this.past.map(({ files }) => files), ...this.future.map(({ files }) => files)];
  }

  get history(): HistoryState {
    return { undo: this.past.at(-1)?.label, redo: this.future.at(-1)?.label,
      ...(this.resetBy && !this.past.length && !this.future.length ? { reset: this.resetBy } : {}) };
  }

  /**
   * Takes a book changed outside this history: a sync pull, or files changed on disk. Undo and Redo start over, since
   * each step restores a whole snapshot of the book, which would revert that change too (LOG-089); `history.reset` says
   * so when there were steps.
   */
  adoptExternal(book: OpenProject, reason: NonNullable<HistoryState['reset']> = 'outside-change') {
    if (!same(this.book, book)) {
      this.invalidateManifests(book);
      if (this.past.length || this.future.length) this.resetBy = reason;
      this.past = [];
      this.future = [];
    }
    this.book = book;
  }

  record(book: OpenProject, label: string, undoable = true, preserveSources = true) {
    if (undoable && !same(this.book, book)) {
      const membership = preserveSources ? undefined : {
        photos: changedKeys(this.book.photoIndex, book.photoIndex),
        texts: changedKeys(this.book.project.texts, book.project.texts),
        files: changedKeys(this.book.project.files, book.project.files),
      };
      this.past.push({ files: filesOf(this.book), membership, label: label.slice(0, 160) || 'Book edit' });
      if (this.past.length > 100) this.past.shift();
      this.future = [];
      this.resetBy = undefined;
    }
    this.invalidateManifests(book);
    this.book = book;
  }

  /** `removes`: the save takes sources out of the book, which Undo brings back and Redo takes out again. */
  async save(files: ProjectFiles, label: string, base = this.book, checkpoint: SaveCheckpoint = { origin: 'app', label }, removes = false) {
    const next = await updateProject(base, files, removes, checkpoint);
    this.adoptExternal(base);
    this.record(next, label, true, !removes);
    return next;
  }

  async revertOpened() {
    const files = filesOf(this.opened);
    files.project.texts = textsAt(files.project.texts, this.book.project.texts);
    files.project.files = { ...files.project.files, ...this.book.project.files };
    files.photoIndex = { ...this.book.photoIndex, ...files.photoIndex };
    for (const [id, current] of Object.entries(this.book.photoIndex)) {
      if (!files.photoIndex[id]) continue;
      files.photoIndex[id] = relocatedEntry(files.photoIndex[id], locatorOf(current));
    }
    const next = await updateProject(this.book, files, true, { origin: 'app', label: 'Revert to Last Opened' });
    this.record(next, 'Revert to Last Opened');
    return next;
  }

  async undo(direction: 'undo' | 'redo') {
    const [source, destination] = direction === 'undo' ? [this.past, this.future] : [this.future, this.past];
    const entry = source.at(-1);
    if (!entry) return this.book;
    const files = filesOf(entry.files);
    // Keep registered sources, including file parameters, available to retained state and future Redo.
    files.project.texts = textsAt(files.project.texts, this.book.project.texts);
    files.project.files = { ...files.project.files, ...this.book.project.files };
    files.photoIndex = { ...this.book.photoIndex, ...files.photoIndex };
    for (const [id, current] of Object.entries(this.book.photoIndex)) {
      if (!files.photoIndex[id]) continue;
      files.photoIndex[id] = relocatedEntry(files.photoIndex[id], locatorOf(current));
    }
    // Replay only this action's membership changes; later imports and non-undoable location repairs survive.
    for (const id of entry.membership?.photos ?? []) if (!Object.hasOwn(entry.files.photoIndex, id)) delete files.photoIndex[id];
    for (const kind of ['texts', 'files'] as const) for (const id of entry.membership?.[kind] ?? []) {
      if (!Object.hasOwn(entry.files.project[kind], id)) delete files.project[kind][id];
    }
    const next = await updateProject(this.book, files, true, { origin: 'app', label: (direction === 'undo' ? 'Undo ' : 'Redo ') + entry.label });
    source.pop();
    destination.push({ files: filesOf(this.book), label: entry.label, membership: entry.membership });
    this.invalidateManifests(next);
    this.book = next;
    return next;
  }
}
