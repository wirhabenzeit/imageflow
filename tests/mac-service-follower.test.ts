import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { mkdir, mkdtemp, readdir, readFile, realpath, rm, stat, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';
import type { TestContext } from 'node:test';
import sharp from 'sharp';
import { createNodeBackend } from '../mac/service/backend';
import { followerRefusal, namesUnreadSource, readFollow } from '../mac/service/follower';
import { createSession } from '../mac/service/session';
import type { SessionEditor } from '../mac/service/session';
import type { TemplateInfo } from '../src/desktop';
import { mm, printFormat } from '../src/format';
import type { ProjectFiles } from '../src/project';
import { protocolVersion } from '../src/service-protocol';

// A book the app edits itself, followed by the document service (mac/service/follower.ts). The templates here answer as
// told: no window, no browser. mac/checks/follower.mjs compares a followed book's answers with those of a full load.

const layout = { parameters: {}, boxes: {}, elements: {} };
const info = {
  id: 'followed', version: '1', parameters: { mood: { type: 'text', label: 'Mood', default: '' } }, controls: [],
  spreads: { one: { label: 'First layout', span: 'spread', ...layout }, two: { label: 'Second layout', span: 'spread', ...layout } },
  format: printFormat({ label: 'Square', trim: { width: mm(100), height: mm(100) }, bleed: mm(0), safe: mm(5), pageCount: { min: 2, max: 100, step: 2 } }),
  formatId: 'square', formats: { square: 'Square' },
} as unknown as TemplateInfo;

const text = (value: unknown) => JSON.stringify(value, null, 2) + '\n';
const project = (more: object = {}) => ({ schemaVersion: 1, title: 'As stored', template: { id: 'followed', version: '1' },
  spreads: [{ id: 'first', definition: 'one' }, { id: 'last', definition: 'one' }], ...more });

/** Every file and folder of a book with its bytes and when it was last changed. */
async function everything(folder: string) {
  const found: Record<string, unknown> = {};
  for (const entry of await readdir(folder, { recursive: true, withFileTypes: true })) {
    const path = join(entry.parentPath, entry.name), { mtimeMs } = await stat(path);
    found[path] = [mtimeMs, entry.isFile() ? (await readFile(path)).toString('base64') : ''];
  }
  return { ...found, '': (await stat(folder)).mtimeMs };
}

async function book(t: TestContext) {
  const work = await realpath(await mkdtemp(join(tmpdir(), 'imageflow-follower-')));
  const folder = join(work, 'Theirs.imageflow'), linked = join(work, 'linked.md');
  await mkdir(join(folder, 'template'), { recursive: true });
  await mkdir(join(folder, 'photos'));
  await writeFile(join(folder, 'template/index.tsx'), 'export default {};\n');
  await sharp({ create: { width: 30, height: 20, channels: 3, background: '#456' } }).jpeg().toFile(join(folder, 'photos/a.jpg'));
  await writeFile(linked, 'As first read\n');
  const stored = { project: project({ schemaVersion: 1, texts: { notes: { path: linked, linked: true } } }), photos: { a: { path: 'photos/a.jpg' } } };
  await writeFile(join(folder, 'project.json'), text(stored.project));
  await writeFile(join(folder, 'photos.json'), text(stored.photos));
  // A save cut off, which is the writer's to finish: also in the place releases before 1.0 kept it.
  await mkdir(join(folder, '.imageflow/persistence'), { recursive: true });
  await writeFile(join(folder, '.imageflow/persistence/pending-save.json'), '{"not": "ours"}');
  const follow = { folder, approvals: JSON.stringify({ 'markdown:notes': { path: linked } }) };
  const templates = { info: async () => info, titles: async () => ({}), close: async () => {} };
  const open = () => createNodeBackend({ userData: join(work, 'user-data'), follow, templates });
  const cleanups: (() => Promise<unknown>)[] = [];
  t.after(async () => { for (const clean of cleanups) await clean(); await rm(work, { recursive: true, force: true }); });
  return { folder, linked, stored, open, cleanups };
}

test('a follow names a lower-case UUID and hands over two manifests this version can read', () => {
  const good = { revision: randomUUID(), project: text(project()), photos: '{}' };
  assert.equal(readFollow(good).files.project.title, 'As stored');
  assert.equal(readFollow(good).manifests['project.json'].toString(), good.project);
  for (const revision of ['', 'r1', good.revision.toUpperCase().replace(/^./, 'A'), good.revision.slice(1), '-'.repeat(36), good.revision + '0']) {
    assert.throws(() => readFollow({ ...good, revision }), /lower-case UUID/, revision);
  }
  assert.throws(() => readFollow({ ...good, project: '{' }), /project\.json contains invalid JSON/);
  assert.throws(() => readFollow({ ...good, project: text(project({ schemaVersion: 900 })) }), /newer|update/i);
  assert.throws(() => readFollow({ ...good, photos: '[]' }), /photos\.json/);
  assert.throws(() => readFollow({ ...good, photos: undefined as unknown as string }), /photos\.json/);
});

test('only a source the loaded book has not read asks for a load', () => {
  const files = (change: (files: any) => void = () => {}) => {
    const value = { project: { texts: { t: 'texts/t.md' }, files: { f: 'files/f.gpx' } }, photoIndex: { a: { path: 'photos/a.jpg', title: 'A' } } };
    change(value);
    return value as unknown as ProjectFiles;
  };
  const unread = (change: (files: any) => void) => namesUnreadSource(files(), files(change));
  assert.equal(unread(() => {}), false);
  assert.equal(unread(({ photoIndex }) => { photoIndex.a.title = 'B'; }), false);
  assert.equal(unread(({ photoIndex }) => { delete photoIndex.a; }), false);
  assert.equal(unread(({ project }) => { project.texts.t = { path: 'texts/t.md', dialect: 'obsidian' }; }), false);
  assert.equal(unread(({ photoIndex }) => { photoIndex.b = { path: 'photos/b.jpg' }; }), true);
  assert.equal(unread(({ photoIndex }) => { photoIndex.a = { path: '/elsewhere/a.jpg', linked: true }; }), true);
  assert.equal(unread(({ project }) => { project.texts.t = { path: '/elsewhere/t.md', linked: true }; }), true);
  assert.equal(unread(({ project }) => { project.files.f = 'files/g.gpx'; }), true);
  assert.equal(namesUnreadSource(files(({ photoIndex }) => { delete photoIndex.a; }), files()), true, 'a photo that Undo brought back');
});

test('a followed book answers what is listed and refuses anything else', () => {
  for (const [method, op] of [['currentProject'], ['renderData'], ['editorNetwork'], ['requestBookStatus'], ['assets'], ['bookInfo'], ['export', 'render'],
    ['check', 'run'], ['follow'], ['sidebar', 'state'], ['layouts', 'state'], ['inspector', 'state'], ['source', 'lightroom-state'], ['source', 'launch']]) {
    assert.equal(followerRefusal(method, [op ? { op } : 'id']), undefined, method + ' ' + op);
  }
  for (const [method, op] of [['saveProject'], ['history'], ['reload'], ['import', 'files'], ['import', 'provided'], ['sidebar', 'move'], ['sidebar', 'undo'],
    ['sidebar'], ['layouts', 'switch'], ['inspector', 'set'], ['inspector', 'replacePhoto'], ['source', 'retry'], ['source', 'locate'], ['source', 'locate-folder'],
    ['source', 'remove'], ['source', 'rename'], ['source', 'new-text'], ['source'], ['something new'], ['constructor'], ['toString']]) {
    assert.match(followerRefusal(method, [op ? { op } : 'id']) ?? '', /only follows this book/, method + ' ' + op);
  }
});

test('a followed book shows what was handed over, whatever the disk says, and writes nothing', async (t) => {
  const { folder, linked, stored, open, cleanups } = await book(t);
  const before = await everything(folder);
  const backend = await open();
  cleanups.push(() => backend.close());
  type Reply = { value?: any; error?: string; followed?: string };
  const call = (method: string, ...args: unknown[]) => backend.call(method, args) as Promise<Reply>;
  const current = async () => (await call('currentProject')).value;
  const follow = async (manifests: { project: object; photos: object }, more: object = {}) => {
    const revision = randomUUID();
    return { sent: revision, ...await call('follow', { revision, project: text(manifests.project), photos: text(manifests.photos), ...more }) };
  };
  assert.equal((await current()).texts.notes, 'As first read\n', 'the approval handed over reads the linked text');

  // An edit takes the revision it was sent with, and reads nothing.
  const second = structuredClone(stored);
  second.project.title = 'Second';
  second.project.spreads.reverse();
  const followed = await follow(second);
  assert.deepEqual(followed.value, { revision: followed.sent, reloaded: false, sheets: ['last', 'first'] });
  assert.equal((await current()).id, followed.sent);
  assert.equal((await current()).project.title, 'Second');

  // It repeats without effect, and its name cannot be given to anything else.
  const again = (manifests: { project: object; photos: object }, more: object = {}) =>
    call('follow', { revision: followed.sent, project: text(manifests.project), photos: text(manifests.photos), ...more });
  assert.deepEqual((await again(second)).value, followed.value);
  assert.match((await again(stored)).error ?? '', /already names another state/);
  const redrawn = (await again(second, { reload: true })).value;
  assert.equal(redrawn.reloaded, true);
  assert.notEqual(redrawn.revision, followed.sent, 'what is drawn again has an ID of its own');

  // A photo taken out keeps nothing, and is read again when Undo brings it back.
  const without = structuredClone(second) as { project: object; photos: object };
  without.photos = {};
  assert.equal((await follow(without)).value.reloaded, false);
  assert.deepEqual((await current()).photos, {});
  assert.equal((await follow(second)).value.reloaded, true);
  assert.deepEqual((await current()).photoSizes, { a: { width: 30, height: 20 } });

  // A follow that cannot be shown leaves the book as it was.
  const shown = (await current()).id;
  const missing = structuredClone(second);
  Object.assign(missing.project, { texts: { bad: 7 } });
  assert.match((await follow(missing)).error ?? '', /project\.json/);
  assert.match((await call('follow', { revision: 'mine', project: text(second.project), photos: '{}' })).error ?? '', /lower-case UUID/);
  assert.equal((await current()).id, shown);

  // The rest is refused, and no answer claims a history or that the book is read-only.
  const state = (await call('sidebar', { op: 'state', sheet: 0 })).value;
  assert.deepEqual([state.history, state.sidebar.canUndo, state.sidebar.canRedo], [{ canUndo: false, canRedo: false }, false, false]);
  assert.equal((await call('inspector', { op: 'state', sheet: 0 })).value.readOnly, false);
  assert.equal('editsInPlace' in (await call('bookInfo')).value, false);
  for (const [method, ...args] of [['saveProject', shown, { project: {}, photoIndex: {} }], ['history', shown, 'undo'], ['reload'],
    ['sidebar', { op: 'delete', sheet: 0, spread: 'last' }], ['source', { op: 'remove', keys: ['photo:a'] }]] as [string, ...unknown[]][]) {
    assert.match((await call(method, ...args)).error ?? '', /only follows this book/, method);
  }
  assert.deepEqual(await everything(folder), before);

  // The writer has saved an older state when a linked original changes: the book loads again as last followed.
  const third = structuredClone(second);
  third.project.title = 'Third';
  const latest = await follow(third);
  await writeFile(join(folder, 'project.json'), text(second.project));
  const reloaded = new Promise<any>((done, failed) => backend.setJobListener((event) => {
    if (event.kind !== 'bookChanged') return;
    if ('error' in event.change) failed(new Error(event.change.error));
    else if ('value' in event.change) done(event.change.value);
  }));
  await writeFile(linked, 'As changed since\n');
  const { id, project: loaded, texts } = await reloaded;
  assert.equal(texts.notes, 'As changed since\n');
  assert.equal(loaded.title, 'Third');
  assert.notEqual(id, latest.sent);
  assert.equal((await call('sidebar', { op: 'state', sheet: 0 })).followed, latest.sent);
});

test('the app opens a book to follow, hands over an edit and asks for the sidebar without the assets', async (t) => {
  const { folder, stored, open, cleanups } = await book(t);
  const replies = new Map<number, (reply: any) => void>();
  let asked: unknown;
  let drawn!: () => void, reached!: () => void;
  const drawing = new Promise<void>((done) => { reached = done; });
  const session = createSession((line) => { const reply = JSON.parse(line); replies.get(reply.id)?.(reply); }, {
    openBackend: async (_app, _trust, _photos, follow) => { asked = follow; return await open(); },
    startEditor: async (backend): Promise<SessionEditor> => ({ url: 'http://editor/', cookieName: 'session', origins: { render: 'http://render' },
      ready: () => new Promise<void>((done) => { drawn = done; reached(); }), select: async () => {}, reload: async () => {}, finish: async () => ({}), close: () => backend.close() }),
  });
  cleanups.push(async () => { session.disconnect(); await session.close(); });
  let lastID = 0, handle: string | undefined;
  const ask = async (op: string, params: object = {}) => {
    const id = ++lastID;
    const reply = await new Promise<any>((done) => {
      replies.set(id, done);
      session.receive(JSON.stringify({ kind: 'request', id, op, ...(handle ? { book: handle } : {}), params }));
    });
    if (reply.error) throw new Error(reply.error.message);
    return reply.result;
  };
  await ask('hello', { protocolVersion });
  await assert.rejects(ask('openBook', { follow: { folder, write: true } }));
  const opened = await ask('openBook', { follow: { folder, approvals: '{}' } });
  assert.deepEqual(asked, { folder, approvals: '{}' });
  assert.ok(opened.assets);
  handle = opened.book;

  // A sheet that waits for its page does not hold up an edit.
  const opening = ask('openSheet', { sheet: 0 });
  await drawing;
  const next = structuredClone(stored);
  next.project.spreads.reverse();
  const revision = randomUUID();
  const followed = await ask('followBook', { revision, project: text(next.project), photos: text(next.photos) });
  assert.deepEqual(followed, { revision, reloaded: false, previews: ['last', 'first'].map((id) => 'http://render/render/' + revision + '?view=sheet&spread=' + id) });
  // The edit moved that sheet, which is the one now open.
  drawn();
  assert.deepEqual(await opening, { sheet: 1 });
  await assert.rejects(ask('followBook', { revision: 'R1', project: '{}', photos: '{}' }), /lower-case UUID/);
});

test('the sidebar leaves the assets out only when asked to', async (t) => {
  const { folder, open, cleanups } = await book(t);
  const lines: any[] = [];
  const session = createSession((line) => lines.push(JSON.parse(line)), {
    openBackend: open,
    startEditor: async (backend): Promise<SessionEditor> => ({ url: 'http://editor/', cookieName: 'session', origins: { render: 'http://render' },
      ready: async () => {}, select: async () => {}, reload: async () => {}, finish: async () => ({}), close: () => backend.close() }),
  });
  cleanups.push(() => session.close());
  const send = async (id: number, op: string, params: object, handle?: string) => {
    session.receive(JSON.stringify({ kind: 'request', id, op, ...(handle ? { book: handle } : {}), params }));
    while (!lines.some((line) => line.kind === 'response' && line.id === id)) await new Promise((done) => setTimeout(done, 5));
    return lines.find((line) => line.kind === 'response' && line.id === id).result;
  };
  await send(1, 'hello', { protocolVersion });
  const { book: handle } = await send(2, 'openBook', { follow: { folder } });
  assert.equal((await send(3, 'getSidebar', { sheet: 1 }, handle)).assets.photos.length, 1);
  const bare = await send(4, 'getSidebar', { sheet: 1, assets: false }, handle);
  assert.equal('assets' in bare, false);
  assert.deepEqual(bare.sidebar.ids, ['first', 'last']);
});
