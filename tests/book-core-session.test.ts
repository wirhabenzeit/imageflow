import assert from 'node:assert/strict';
import { mkdir, mkdtemp, readFile, realpath, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';
import { updateProject } from '../desktop/project';
import type { OpenProject } from '../desktop/project';
import { ProjectSession } from '../desktop/project-session';
import { bookID, SaveRefused, Session } from '../mac/Tests/BookCoreTests/Generator/session';
import type { Written } from '../mac/Tests/BookCoreTests/Generator/session';
import { clone, loadFiles, pretty } from '../mac/Tests/BookCoreTests/Generator/shared';
import type { ProjectFiles } from '../src/project';
import { applyProjectCommands } from '../src/project-commands';
import './persistence-root';

// The cases the Swift document core is tested with come from a copy of ProjectSession that needs no book folder
// (mac/Tests/BookCoreTests/Generator/session.ts). If this fails after a change to desktop/project-session.ts or to
// `updateProject`, make the same change there and regenerate the cases (mac/README.md, "The rules are written twice").

const structure = { facingPages: true, delivery: 'spreads', ends: 'spreads', pageCount: { min: 1, max: 100, step: 1 } };
const layout = { span: 'spread', parameters: {}, boxes: { hero: { type: 'photo', label: 'Photo', parameters: {} } }, elements: {} };
const template = {
  parameters: { track: { type: 'file', label: 'Track', accept: ['gpx'], default: '' }, prototype: { type: 'string', label: 'A reserved name', default: '' } }, spreads: { main: layout }, coverLayouts: {}, coverFormats: {},
  formatId: 'default', formats: { default: 'Default' }, format: { label: 'Default', structure }, structures: { default: structure },
} as unknown as Parameters<typeof applyProjectCommands>[1];
const start = {
  project: { schemaVersion: 1, title: 'Original', template: { id: 'test', version: '1' }, params: { track: 'walk' },
    texts: { intro: { path: 'texts/intro.md', dialect: 'commonmark' }, outro: 'texts/outro.md' }, files: { walk: 'files/walk.gpx', other: 'files/other.gpx' },
    spreads: [{ id: 'one', definition: 'main', params: {}, elements: {}, boxes: { hero: { photo: 'first' } } }, { id: 'two', definition: 'main', params: {}, elements: {}, boxes: {} }] },
  photos: { first: { path: 'photos/first.jpg', linked: false, caption: 'First' }, second: { path: 'photos/second.jpg' } },
};

/** The session of the app and the generator's, side by side. */
class Both {
  private readonly written: Required<Written>;
  private constructor(readonly app: ProjectSession, readonly copy: Session, files: Required<Written>) { this.written = files; }
  static async open(folder: string) {
    const project = JSON.stringify(start.project), photos = JSON.stringify(start.photos);
    for (const name of ['photos', 'texts', 'files']) await mkdir(join(folder, name));
    for (const name of [...Object.values(start.project.files), 'files/new.gpx', 'texts/intro.md', 'texts/moved.md', 'texts/outro.md', 'texts/new.md']) await writeFile(join(folder, name), '');
    await writeFile(join(folder, 'project.json'), project);
    await writeFile(join(folder, 'photos.json'), photos);
    const book: OpenProject = { folder, cache: join(folder, 'cache'), readOnly: false, ...loadFiles(project, photos), assets: { files: new Map(), urls: {}, pictureScopes: {} },
      photos: new Map(), texts: {}, files: {}, manifests: { 'project.json': Buffer.from(project), 'photos.json': Buffer.from(photos) } };
    return new Both(new ProjectSession(book), new Session(project, photos, template), { project, photos });
  }
  /** The app names a book without an ID by chance. */
  private known = (text: string) => this.app.book.project.bookId ? text.replaceAll(this.app.book.project.bookId, bookID) : text;
  private async compare(step: string, written: Written) {
    Object.assign(this.written, written);
    const { project, photoIndex } = this.app.book, read = (name: string) => readFile(join(this.app.book.folder, name), 'utf8');
    assert.equal(this.known(pretty({ project, photoIndex })), pretty({ project: this.copy.book.project, photoIndex: this.copy.book.photoIndex }), step + ': the book');
    assert.equal(this.known(await read('project.json')), this.written.project, step + ': project.json');
    assert.equal(await read('photos.json'), this.written.photos, step + ': photos.json');
  }
  async apply(...operations: object[]) {
    const planned = applyProjectCommands(this.app.book, template, operations);
    await this.app.save(planned.files, 'Book edit', undefined, undefined, planned.removedSources);
    await this.compare(JSON.stringify(operations), this.copy.apply(operations).written);
  }
  /** A batch the commands accept and the save refuses: both sessions say the same and stay as they were. */
  async refuse(message: string, ...operations: object[]) {
    const planned = applyProjectCommands(this.app.book, template, operations);
    await assert.rejects(this.app.save(planned.files, 'Book edit', undefined, undefined, planned.removedSources), new Error(message));
    assert.throws(() => this.copy.apply(operations), (error) => error instanceof SaveRefused && error.message === message);
    await this.compare('refused ' + JSON.stringify(operations), {});
  }
  async record(step: string, edit: (files: ProjectFiles) => void, { changesSources = false, undoable = true } = {}) {
    const edited = ({ project, photoIndex }: ProjectFiles) => { const files = clone({ project, photoIndex }); edit(files); return files; };
    this.app.record(await updateProject(this.app.book, edited(this.app.book)), step, undoable, !changesSources);
    await this.compare(step, this.copy.record(edited(this.copy.book), { changesSources, undoable }));
  }
  async go(...directions: ('undo' | 'redo')[]) {
    for (const direction of directions) {
      await this.app.undo(direction);
      await this.compare(direction, this.copy.step(direction));
    }
  }
}

test('the session the Swift cases are made with does what ProjectSession does', async (t) => {
  const folder = await realpath(await mkdtemp(join(tmpdir(), 'imageflow-core-session-')));
  t.after(() => rm(folder, { recursive: true, force: true }));
  const both = await Both.open(folder);
  t.after(() => both.app.close());

  await both.go('undo', 'redo');
  await both.apply({ op: 'set_title', title: 'Original' });   // Changes nothing, so the book gets no ID and no step.
  await both.apply({ op: 'set_title', title: 'New' });
  await both.go('undo', 'undo', 'redo', 'redo');
  // A reserved key counts in the book the batch ends with, wherever an operation put it.
  const reserved = { scope: 'document', key: 'prototype' }, set = { op: 'set_parameter', ...reserved, value: 'x' };
  await both.refuse('project.json → params → prototype: The key prototype is reserved. Remove it.', { op: 'set_title', title: 'Never seen' }, set);
  await both.go('undo', 'redo');
  await both.apply(set, { op: 'reset_parameter', ...reserved }, { op: 'set_title', title: 'New again' });
  await both.go('undo', 'redo', 'undo');
  // An import, taken back and repeated, with a source that moved in between: where it is does not go back.
  await both.record('import', ({ project, photoIndex }) => {
    photoIndex.third = { path: 'photos/third.jpg' };
    project.texts.new = 'texts/new.md';
    project.files.new = 'files/new.gpx';
  }, { changesSources: true });
  await both.go('undo', 'redo');
  await both.record('moved', ({ project, photoIndex }) => {
    photoIndex.first = { ...photoIndex.first, path: 'photos/moved.jpg' };
    project.texts.intro = { path: 'texts/moved.md', dialect: 'commonmark' };
  }, { undoable: false });
  await both.go('undo', 'undo', 'redo', 'redo');
  // The dialect of a text goes back, and a source that came with an ordinary step stays.
  await both.record('dialect', ({ project, photoIndex }) => { project.texts.intro = 'texts/moved.md'; photoIndex.fourth = { path: 'photos/fourth.jpg' }; });
  await both.go('undo', 'redo', 'undo');
  // Sources taken out come back and go again, and a new step ends the way forward.
  await both.apply({ op: 'remove_sources', kind: 'photo', sources: ['first'] }, { op: 'remove_sources', kind: 'file', sources: ['walk'] }, { op: 'remove_sources', kind: 'text', sources: ['intro'] });
  assert.equal(Object.hasOwn(both.app.book.photoIndex, 'first'), false);
  await both.go('undo', 'redo', 'undo');
  assert.equal(Object.hasOwn(both.app.book.photoIndex, 'first'), true);
  await both.apply({ op: 'set_title', title: 'Newer' });
  await both.go('redo', 'undo', 'undo', 'undo', 'undo', 'undo', 'redo');
});

test('both histories keep as many steps', () => {
  const project = JSON.stringify({ ...start.project, bookId: bookID }), photos = JSON.stringify(start.photos), files = loadFiles(project, photos);
  const app = new ProjectSession({ folder: tmpdir(), ...files } as OpenProject), copy = new Session(project, photos, template);
  for (let n = 0; n < 130; n++) {
    const next = clone(files);
    next.project.title = 'Title ' + n;
    app.record({ ...app.book, ...next }, 'Title');
    copy.record(next);
  }
  let steps = 0;
  while (copy.step('undo').project !== undefined) steps++;
  // Besides the past, `states` holds the book as it is and as it was opened.
  assert.equal(app.states.length - 2, steps);
});
