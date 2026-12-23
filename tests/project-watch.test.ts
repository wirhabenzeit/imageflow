import assert from 'node:assert/strict';
import { EventEmitter } from 'node:events';
import { watch } from 'node:fs';
import { mkdir, mkdtemp, readFile, realpath, rename, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join, sep } from 'node:path';
import { describe, test } from 'node:test';
import type { TestContext } from 'node:test';
import type { ProjectChange, ProjectSummary } from '../src/desktop';
import type { OpenProject } from '../desktop/project';
import { ProjectWatcher } from '../desktop/project-watch';
import type { ProjectWatchHost, WatchFolder } from '../desktop/project-watch';

const sleep = (ms: number) => new Promise((resolve) => setTimeout(resolve, ms));
async function until(done: () => boolean) {
  for (const deadline = Date.now() + 10_000; !done();) {
    assert.ok(Date.now() < deadline, 'Timed out waiting for the watcher.');
    await sleep(10);
  }
}

/** A folder watcher the test drives, so no test depends on when the system delivers an event. */
function fakeWatch() {
  let current: { changed: (file: string | null) => void; events: EventEmitter; closed: boolean } | undefined;
  const watchFolder: WatchFolder = (_folder, changed) => {
    const events = new EventEmitter();
    const installed = { changed, events, closed: false };
    current = installed;
    return Object.assign(events, { close: () => { installed.closed = true; } }) as unknown as ReturnType<WatchFolder>;
  };
  return {
    watchFolder,
    emit(file: string | null) { if (current && !current.closed) current.changed(file && file.replaceAll('/', sep)); },
    fail(error: Error) { current!.events.emit('error', error); },
  };
}

async function setup(t: TestContext, watchFolder?: WatchFolder) {
  // A real path, as a loaded book's folder is: manifests are read only from inside it.
  const folder = await realpath(await mkdtemp(join(tmpdir(), 'imageflow-watch-')));
  await mkdir(join(folder, 'texts'));
  await mkdir(join(folder, 'template'));
  const write = (file: string, text: string) => writeFile(join(folder, file), text);
  await write('project.json', '{"title":"One"}');
  await write('photos.json', '{}');
  const read = async () => {
    const manifests = { 'project.json': await readFile(join(folder, 'project.json')), 'photos.json': await readFile(join(folder, 'photos.json')) };
    JSON.parse(manifests['project.json'].toString());
    return { folder, manifests } as OpenProject;
  };
  const fake = fakeWatch();
  const state = {
    revision: { book: await read() },
    busy: false,
    /** How often the watcher asked whether the book is busy: before it compares, and again after. */
    asked: 0,
    loads: 0,
    templateChanges: 0,
    invalidated: [] as (string | undefined)[],
    changes: [] as ProjectChange[],
    load: read,
  };
  const inputs = { invalidate: (path?: string) => { state.invalidated.push(path); } };
  const publish = (book: OpenProject) => { state.revision = { book }; watcher.published(); };
  const host: ProjectWatchHost = {
    revision: () => state.revision,
    closing: () => false,
    gone: () => false,
    busy: () => { state.asked++; return state.busy; },
    claim: () => { assert.equal(state.busy, false); state.busy = true; return () => { state.busy = false; }; },
    inputs: () => inputs,
    load: () => { state.loads++; return state.load(); },
    adopt: (book) => { publish(book); return { project: JSON.parse(book.manifests['project.json'].toString()) } as unknown as ProjectSummary; },
    notify: (change) => { state.changes.push(change); },
    templateChanged: () => { state.templateChanges++; },
  };
  const watcher = new ProjectWatcher(host, watchFolder ?? fake.watchFolder);
  t.after(async () => { watcher.discard(); await rm(folder, { recursive: true, force: true }); });
  watcher.watch(folder);
  const kinds = () => state.changes.map((change) => 'building' in change ? change.quiet ? 'quiet' : 'building'
    : 'value' in change ? 'value:' + change.value.project.title : 'error');
  /** Waits until the watcher has compared what it saw, then asserts that it told the editor nothing more. */
  const ignored = async (event: () => void | Promise<void>, expected: string[] = []) => {
    const asked = state.asked;
    await event();
    await until(() => state.asked >= asked + 2);
    await sleep(10);
    assert.deepEqual(kinds(), expected);
  };
  const told = async (expected: string[]) => {
    await until(() => state.changes.length >= expected.length && !state.busy);
    assert.deepEqual(kinds(), expected);
  };
  return { folder, write, read, state, watcher, fake, publish, kinds, ignored, told };
}

describe('project watch', { concurrency: true }, () => {
  test('an outside change of project.json reloads the book once, through the system watcher', async (t) => {
    let events = 0;
    const book = await setup(t, (folder, changed) => watch(folder, { recursive: true }, (_event, file) => { events++; changed(file); }));
    // The system may miss a write made while its watcher starts. The bytes the book has are written until one is seen and
    // compared, which is not a change; the change itself is then written once.
    const one = await readFile(join(book.folder, 'project.json'), 'utf8');
    for (const deadline = Date.now() + 10_000; !events && Date.now() < deadline;) {
      await book.write('project.json', one);
      await sleep(10);
    }
    await until(() => book.state.asked >= 2);
    assert.deepEqual(book.kinds(), []);
    await book.write('project.json', '{"title":"Two"}');
    await until(() => book.kinds().some((kind) => kind !== 'building') && !book.state.busy);
    // The system may report one write in several events. One that arrives while the book loads is read again before the
    // book is shown, and says `building` again; the editor still gets one book, with the new title.
    const told = book.kinds();
    assert.deepEqual(told.filter((kind) => kind !== 'building'), ['value:Two']);
    assert.equal(told[0], 'building');
    assert.equal(told.at(-1), 'value:Two');
    // The next comparison takes any event still on its way with it, and finds nothing to reload.
    await book.ignored(() => book.write('project.json', '{"title":"Two"}'), told);
  });

  test('the app’s own save, with the bytes the loaded book has, does not reload', async (t) => {
    const book = await setup(t);
    await book.write('project.json', '{"title":"Saved"}');
    book.publish(await book.read());
    await book.ignored(() => book.fake.emit('project.json'));
    assert.equal(book.state.loads, 0);
    assert.deepEqual(book.state.invalidated, ['project.json']);
  });

  test('an own import does not reload, and an outside rewrite of that file does, quietly', async (t) => {
    const book = await setup(t);
    await book.write('texts/note.md', 'imported');
    await book.watcher.recordWrite(book.folder, join(book.folder, 'texts/note.md'));
    await book.ignored(() => book.fake.emit('texts/note.md'));
    await book.write('texts/note.md', 'rewritten outside');
    book.fake.emit('texts/note.md');
    await book.told(['quiet', 'value:One']);
    assert.equal(book.state.templateChanges, 0);
  });

  test('an own rename, recorded under the name that went and the one that came, does not reload', async (t) => {
    const book = await setup(t);
    await book.write('texts/old.md', 'text');
    await book.watcher.recordWrite(book.folder, join(book.folder, 'texts/old.md'));
    await book.ignored(() => book.fake.emit('texts/old.md'));
    await rename(join(book.folder, 'texts/old.md'), join(book.folder, 'texts/new.md'));
    await book.watcher.recordWrite(book.folder, join(book.folder, 'texts/old.md'));
    await book.watcher.recordWrite(book.folder, join(book.folder, 'texts/new.md'));
    await book.ignored(() => { book.fake.emit('texts/old.md'); book.fake.emit('texts/new.md'); });
    assert.equal(book.state.loads, 0);
    // The old name coming back from outside is a change.
    await book.write('texts/old.md', 'back');
    book.fake.emit('texts/old.md');
    await book.told(['quiet', 'value:One']);
  });

  test('a change of the template is not quiet and is reported', async (t) => {
    const book = await setup(t);
    await book.write('template/index.tsx', 'changed');
    book.fake.emit('template/index.tsx');
    await book.told(['building', 'value:One']);
    assert.equal(book.state.templateChanges, 1);
  });

  test('other files of the folder are not looked at', async (t) => {
    const book = await setup(t);
    for (const file of ['.imageflow/sync.json', 'texts/.DS_Store', 'texts/note.md.tmp', 'export.pdf']) book.fake.emit(file);
    await sleep(300);
    assert.equal(book.state.asked, 0);
    assert.deepEqual(book.state.invalidated, []);
  });

  test('a change seen before a pause, or reported during it, is read by the next watch', async (t) => {
    const book = await setup(t);
    await book.write('project.json', '{"title":"Seen"}');
    book.fake.emit('project.json');
    book.watcher.stop();
    await sleep(300);
    assert.deepEqual(book.kinds(), []);
    book.watcher.watch(book.folder);
    await book.told(['building', 'value:Seen']);
    book.watcher.stop();
    book.watcher.changedUnseen();
    book.watcher.watch(book.folder);
    await book.told(['building', 'value:Seen', 'building', 'value:Seen']);
  });

  test('a book loaded in a pause takes the changes in', async (t) => {
    const book = await setup(t);
    await book.write('project.json', '{"title":"Pulled"}');
    book.fake.emit('project.json');
    book.watcher.stop();
    book.publish(await book.watcher.loadedInPause(book.folder));
    book.watcher.watch(book.folder);
    await sleep(300);
    assert.equal(book.state.asked, 0);
  });

  test('a change while the book is busy is retried, not lost', async (t) => {
    const book = await setup(t);
    book.state.busy = true;
    await book.write('project.json', '{"title":"Later"}');
    book.fake.emit('project.json');
    await until(() => book.state.asked >= 2);
    assert.deepEqual(book.kinds(), []);
    book.state.busy = false;
    await book.told(['building', 'value:Later']);
  });

  test('a failed reload reports the error, and a revert to the loaded bytes still reloads', async (t) => {
    const book = await setup(t);
    await book.write('project.json', 'not JSON');
    book.fake.emit('project.json');
    await book.told(['building', 'error']);
    await book.write('project.json', '{"title":"One"}');
    book.fake.emit(null);
    await book.told(['building', 'error', 'building', 'value:One']);
  });

  test('a reload the editor was told of ends in a book after a pause or another revision', async (t) => {
    const book = await setup(t);
    let loaded!: () => void;
    const held = new Promise<void>((resolve) => { loaded = resolve; });
    book.state.load = () => held.then(book.read);
    await book.write('project.json', '{"title":"Held"}');
    book.fake.emit('project.json');
    await until(() => book.state.loads === 1);
    book.watcher.stop();
    book.state.load = book.read;
    loaded();
    await until(() => !book.state.busy);
    assert.deepEqual(book.kinds(), ['building']);
    // The outside change is gone again, and the book loads all the same: the editor still waits.
    await book.write('project.json', '{"title":"One"}');
    book.watcher.watch(book.folder);
    await book.told(['building', 'quiet', 'value:One']);
  });

  test('a watcher that fails or cannot start says so', async (t) => {
    const book = await setup(t);
    book.fake.fail(new Error('gone'));
    assert.deepEqual(book.state.changes, [{ error: 'Book watcher stopped. gone' }]);
    assert.equal(book.watcher.watching, false);
    const broken = await setup(t, () => { throw new Error('no watches left'); });
    assert.deepEqual(broken.state.changes, [{ error: 'Book watcher could not start. no watches left' }]);
    assert.equal(broken.watcher.watching, false);
  });
});
