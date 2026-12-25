import assert from 'node:assert/strict';
import { createHash, randomUUID } from 'node:crypto';
import { mkdir, mkdtemp, readdir, readFile, realpath, rm, stat, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';
import type { TestContext } from 'node:test';
import sharp from 'sharp';
import { ProjectWatcher } from '../desktop/project-watch';
import { createNodeBackend } from '../mac/service/backend';
import type { BackendOptions } from '../mac/service/backend';
import { followerRefusal, namesUnreadSource, readFollow, readTemplateBundle } from '../mac/service/follower';
import { pageOrigin } from '../mac/service/app-frames';
import type { PageHost, RenderJob } from '../mac/service/pages';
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

type Backend = Awaited<ReturnType<typeof createNodeBackend>>;

/** What `wanted` answers with, or a failure when it does not: nothing here may hang the suite. */
async function within<T>(wanted: Promise<T>, what: string, limit = 20_000): Promise<T> {
  let timer: ReturnType<typeof setTimeout> | undefined;
  try {
    return await Promise.race([wanted, new Promise<never>((_, reject) => { timer = setTimeout(() => reject(new Error('Timed out waiting for ' + what + '.')), limit); })]);
  } finally { clearTimeout(timer); }
}
/** A point one side reaches and the other waits for. */
function gate(what: string) {
  let open!: () => void;
  const opened = new Promise<void>((done) => { open = done; });
  return { open, reached: () => within(opened, what) };
}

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
  // A test may have the template answer late, or differently.
  const templates = { info: async (_of: { project: { title?: string } }) => info, titles: async () => ({}), close: async () => {} };
  const open = (more: Partial<BackendOptions> = {}) => createNodeBackend({ userData: join(work, 'user-data'), follow, templates, ...more });
  const cleanups: (() => Promise<unknown>)[] = [];
  t.after(async () => { for (const clean of cleanups) await clean(); await rm(work, { recursive: true, force: true }); });
  return { work, folder, linked, stored, open, cleanups, templates };
}

type Handed = { project: object; photos: object };
const handed = ({ project, photos }: Handed, more: object = {}) => ({ revision: randomUUID() as string, project: text(project), photos: text(photos), ...more });

/** The backend of a followed book, asked as the session asks it. */
async function followed(t: TestContext, more: Partial<BackendOptions> = {}) {
  const fixture = await book(t);
  const backend = await fixture.open(more);
  fixture.cleanups.push(() => backend.close());
  type Reply = { value?: any; error?: string; revision?: string; followed?: string };
  const call = (method: string, ...args: unknown[]) => backend.call(method, args) as Promise<Reply>;
  return { ...fixture, backend, call, current: async () => (await call('currentProject')).value,
    follow: async (manifests: Handed, more: object = {}) => {
      const request = handed(manifests, more);
      return { sent: request.revision, ...await call('follow', request) };
    } };
}

/** A followed book opened by an app, with an editor page that answers as told. */
async function windowed(t: TestContext, page: (backend: Backend) => Partial<SessionEditor> = () => ({})) {
  const fixture = await book(t);
  const replies = new Map<number, (reply: any) => void>();
  let backend!: Backend;
  const session = createSession((line) => { const reply = JSON.parse(line); replies.get(reply.id)?.(reply); }, {
    openBackend: async () => (backend = await fixture.open()),
    startEditor: async (backend): Promise<SessionEditor> => ({ url: 'http://editor/', cookieName: 'session', origins: { render: 'http://render' },
      ready: async () => {}, select: async () => {}, openSpread: async () => undefined, reload: async () => {}, finish: async () => ({}),
      close: () => backend.close(), ...page(backend) }),
  });
  fixture.cleanups.push(async () => { session.disconnect(); await session.close(); });
  let lastID = 0, handle: string | undefined;
  const ask = async (op: string, params: object = {}, limit?: number) => {
    const id = ++lastID;
    const reply = await within(new Promise<any>((done) => {
      replies.set(id, done);
      session.receive(JSON.stringify({ kind: 'request', id, op, ...(handle ? { book: handle } : {}), params }));
    }), 'the answer to ' + op, limit);
    if (reply.error) throw new Error(reply.error.message);
    return reply.result;
  };
  await ask('hello', { protocolVersion });
  const opened = await ask('openBook', { follow: { folder: fixture.folder } });
  handle = opened.book;
  return { ...fixture, ask, opened, backend, follow: async (manifests: Handed, more: object = {}) => {
    const request = handed(manifests, more);
    return { sent: request.revision, ...await ask('followBook', request) };
  } };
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
  const watching = t.mock.method(ProjectWatcher.prototype, 'watch');
  const { folder, linked, stored, open, cleanups } = await book(t);
  const before = await everything(folder);
  const backend = await open();
  cleanups.push(() => backend.close());
  assert.equal(watching.mock.callCount(), 0, 'its folder is its writer’s to watch');
  type Reply = { value?: any; error?: string; followed?: string };
  const call = (method: string, ...args: unknown[]) => backend.call(method, args) as Promise<Reply>;
  const current = async () => (await call('currentProject')).value;
  const follow = async (manifests: Handed, more: object = {}) => {
    const request = handed(manifests, more);
    return { sent: request.revision, ...await call('follow', request) };
  };
  assert.equal((await current()).texts.notes, 'As first read\n', 'the approval handed over reads the linked text');

  // An edit takes the revision it was sent with, and reads nothing.
  const second = structuredClone(stored);
  second.project.title = 'Second';
  second.project.spreads.reverse();
  const followed = await follow(second);
  assert.deepEqual(followed.value, { revision: followed.sent, templateHash: (await current()).templateHash, reloaded: false, sheets: ['last', 'first'] });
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
  const { id, project: loaded, texts } = await within(reloaded, 'the changed linked text');
  assert.equal(texts.notes, 'As changed since\n');
  assert.equal(loaded.title, 'Third');
  assert.notEqual(id, latest.sent);
  assert.equal((await call('sidebar', { op: 'state', sheet: 0 })).followed, latest.sent);
});

test('the app opens a book to follow, and an edit does not wait for a sheet that is opening', async (t) => {
  const reached = gate('the page asked for the sheet'), drawn = gate('the drawn sheet');
  const { ask, stored, follow, folder } = await windowed(t, () => ({ openSpread: async () => { reached.open(); await drawn.reached(); return undefined; } }));
  await assert.rejects(ask('openBook', { follow: { folder, write: true } }));
  const opening = ask('openSheet', { sheet: 0, spread: 'first' });
  await reached.reached();
  const next = structuredClone(stored);
  next.project.spreads.reverse();
  const { sent, templateHash, ...answer } = await follow(next);
  assert.match(templateHash, /./);
  assert.deepEqual(answer, { revision: sent, reloaded: false, previews: ['last', 'first'].map((id) => 'http://render/render/' + sent + '?view=sheet&spread=' + id) });
  // Nor does what the app asks before it sends the next edit, for which the page may be waiting.
  assert.deepEqual((await ask('getSidebar', { sheet: 0, assets: false }, 5_000)).sidebar.ids, ['last', 'first']);
  assert.equal((await follow(stored)).previews.length, 2);
  const again = await follow(next);
  drawn.open();
  // The edit moved that sheet, which is the one now open, and finishing it says where it is.
  assert.deepEqual(await opening, { sheet: 1, spread: 'first' });
  const finished = await ask('finishSheet', { sheet: 0 });
  assert.deepEqual([finished.sheet, finished.preview, finished.revision], [1, 'http://render/render/' + again.sent + '?view=sheet&spread=first', again.sent]);
  await assert.rejects(ask('followBook', { revision: 'R1', project: '{}', photos: '{}' }), /lower-case UUID/);
});

test('the sidebar leaves the assets out only when asked to', async (t) => {
  const { ask, opened } = await windowed(t);
  assert.ok(opened.assets);
  assert.equal((await ask('getSidebar', { sheet: 1 })).assets.photos.length, 1);
  const bare = await ask('getSidebar', { sheet: 1, assets: false });
  assert.equal('assets' in bare, false);
  assert.deepEqual(bare.sidebar.ids, ['first', 'last']);
});

test('a sheet of a followed book is opened by its spread, wherever edits have moved it', async (t) => {
  // The page: it refuses a revision the service has left, and holds an answer where a test says so.
  const seen: string[] = [];
  let hold: { asked: () => void; answer: () => Promise<void> } | undefined;
  const held = async () => { const now = hold; hold = undefined; now?.asked(); await now?.answer(); };
  const { ask, stored, follow, templates } = await windowed(t, (backend) => {
    const now = async () => (await backend.call('currentProject', []) as any).value;
    return {
      openSpread: async (spread, revision) => {
        await held();
        const { id, sheets } = await now();
        if (id !== revision) throw new Error('The open book is at revision ' + id + ', not ' + revision + '.');
        seen.push('open ' + spread);
        return { sheet: sheets.indexOf(spread), revision: id };
      },
      reload: async () => { throw new Error('A page that follows is not reloaded.'); },
      select: async () => { throw new Error('An index is not looked at.'); }, ready: async () => { throw new Error('An index is not looked at.'); },
    };
  });
  const holding = () => { const asked = gate('the page to be asked'), answer = gate('the page to answer'); hold = { asked: asked.open, answer: answer.reached }; return { asked, answer }; };
  const turned = structuredClone(stored);
  turned.project.spreads.reverse();
  await assert.rejects(ask('openSheet', { sheet: 0 }), /opened by its spread/);
  await assert.rejects(ask('openSheet', { sheet: 0, spread: 'gone' }), /no longer in the book/);

  // The second one waits its turn while an edit turns the sheets around.
  const first = holding();
  const one = ask('openSheet', { sheet: 0, spread: 'first' });
  await first.asked.reached();
  const two = ask('openSheet', { sheet: 1, spread: 'last' });
  const now = await follow(turned);
  first.answer.open();
  assert.equal((await one).spread, 'first');
  assert.deepEqual(await two, { sheet: 0, spread: 'last', revision: now.sent });
  assert.deepEqual(seen, ['open first', 'open last']);

  // An edit while the page opens the sheet: the page is asked again for the newer book, and shows the sheet that was meant.
  await follow({ ...turned, project: { ...turned.project, title: 'Newer' } });
  seen.length = 0;
  const second = holding();
  const three = ask('openSheet', { sheet: 0, spread: 'last' });
  await second.asked.reached();
  const { sent } = await follow(stored);
  second.answer.open();
  assert.deepEqual(await three, { sheet: 1, spread: 'last', revision: sent });
  assert.deepEqual(seen, ['open last']);

  // One that an edit removes meanwhile is not opened.
  await follow(turned);
  seen.length = 0;
  const third = holding();
  const four = ask('openSheet', { sheet: 0, spread: 'last' });
  await third.asked.reached();
  await follow({ ...stored, project: { ...stored.project, spreads: stored.project.spreads.slice(0, 1) } });
  third.answer.open();
  await assert.rejects(four, /no longer in the book/);
  assert.deepEqual(seen, []);

  // A sheet asked for right behind the edit that brings it is in the book by then, however long that edit loads.
  const more = structuredClone(stored);
  more.project.spreads.push({ id: 'new', definition: 'one' });
  const loading = gate('the load'), loaded = gate('the end of the load');
  templates.info = async () => { loading.open(); await loaded.reached(); return info; };
  const adding = follow(more, { reload: true });
  await loading.reached();
  const added = ask('openSheet', { sheet: 2, spread: 'new' });
  await new Promise((done) => setTimeout(done, 20));
  loaded.open();
  await adding;
  assert.equal((await added).sheet, 2);
});

test('a follow that fails leaves the approvals before it, and one whose approvals cannot be read is refused', async (t) => {
  const { work, folder, linked, stored, call, current, follow } = await followed(t);
  const other = join(work, 'other.md');
  await writeFile(other, 'Not allowed any more\n');
  const notes = { 'markdown:notes': { path: linked } }, both = JSON.stringify({ ...notes, 'markdown:other': { path: other } });
  const template = join(folder, 'template/index.tsx');
  await writeFile(template, 'export default {{{;\n');
  assert.ok((await follow(stored, { approvals: both })).error);
  await writeFile(template, 'export default {};\n');
  const linking = structuredClone(stored) as any;
  linking.project.texts.other = { path: other, linked: true };
  assert.equal((await follow(linking, { approvals: JSON.stringify(notes) })).error, undefined);
  assert.deepEqual((await current()).texts, { notes: 'As first read\n' }, 'an approval the app has withdrawn is in force');
  assert.equal((await follow(linking, { approvals: both })).value.reloaded, true);
  assert.equal((await current()).texts.other, 'Not allowed any more\n');

  const shown = (await current()).id;
  for (const approvals of ['', 'not JSON', '[]', '{"markdown:notes": true}']) {
    assert.match((await follow(linking, { approvals })).error ?? '', /approvals handed over/, approvals);
  }
  assert.equal((await current()).id, shown);
  assert.equal((await follow(linking, { reload: true })).error, undefined);
  assert.deepEqual(Object.keys((await current()).texts).sort(), ['notes', 'other']);
  assert.equal((await follow(linking, { approvals: '{}' })).error, undefined);
  assert.deepEqual((await current()).texts, {});
  assert.equal((await call('currentProject')).value.sources['markdown:notes'].state, 'unapproved');
});

test('the app decides whether the template of a followed book reaches the sites it declares, and the service asks nothing', async (t) => {
  const fixture = await book(t), declared = ['https://tiles.example', 'https://*.maps.example'], asked: string[][] = [];
  const templates = { ...fixture.templates, info: async () => ({ ...info, network: declared }) as TemplateInfo };
  // An approval in what the app hands over is not the service's to act on.
  const approvals = JSON.stringify({ 'trust:book': { path: 'trusted' }, 'network:https://tiles.example': { path: 'https://tiles.example' } });
  const backend = await fixture.open({ templates, follow: { folder: fixture.folder, approvals }, trust: async (sites) => { asked.push(sites); return true; } });
  fixture.cleanups.push(() => backend.close());
  backend.setJobListener(() => {});
  const summary = async () => ((await backend.call('currentProject', [])) as { value: { id: string; network: string[] } }).value;
  const follow = async (request: ReturnType<typeof handed>) => await backend.call('follow', [request]) as { value?: { revision: string; reloaded: boolean }; error?: string };
  assert.deepEqual((await summary()).network, []);
  // Of a frame and of the template's script, which a worker made of it is held to: the same, but for who may show the frame.
  const policies = async () => {
    const { id } = await summary(), get = async (path: string) => ((await backend.fetchRender('http://render/render/' + id + path)) as { headers: Record<string, string> }).headers;
    const [frame, script] = [(await get(''))['content-security-policy'], (await get('/template/template.js'))['content-security-policy']];
    assert.ok(script && frame.startsWith(script), script);
    return script;
  };
  const closed = await policies();
  assert.match(closed, /connect-src 'self';.*worker-src 'self'$/);

  const state = handed(fixture.stored);
  assert.equal((await follow({ ...state, reachesSites: false } as typeof state)).value?.reloaded, false);
  // The same book again, now with the sites: its pages load anew, under an address of their own.
  const allowed = await follow({ ...state, reachesSites: true } as typeof state);
  assert.equal(allowed.value?.reloaded, true);
  assert.notEqual(allowed.value?.revision, state.revision);
  assert.deepEqual((await summary()).network, declared);
  assert.deepEqual((await follow(handed(fixture.stored))).error, undefined);
  assert.deepEqual((await summary()).network, declared, 'they stay until the app says otherwise');
  assert.match(await policies(), /connect-src 'self' https:\/\/tiles\.example https:\/\/\*\.maps\.example;.*worker-src 'self' blob:/);
  // A follow that fails takes nothing along.
  await writeFile(join(fixture.folder, 'template/index.tsx'), 'export default {{{;\n');
  assert.ok((await follow(handed(fixture.stored, { reachesSites: false, reload: true }))).error);
  assert.deepEqual((await summary()).network, declared);
  await writeFile(join(fixture.folder, 'template/index.tsx'), 'export default {};\n');
  assert.equal((await follow(handed(fixture.stored, { reachesSites: false }))).error, undefined);
  assert.deepEqual((await summary()).network, []);
  assert.deepEqual(asked, []);
});

test('a source handed over before the save that brings its file is read once that is there', async (t) => {
  const { folder, stored, current, follow } = await followed(t);
  const next = structuredClone(stored) as any;
  next.project.texts.fresh = 'texts/fresh.md';
  next.photos.b = { path: 'photos/b.jpg' };
  assert.equal((await follow(next)).value.reloaded, true);
  assert.equal((await follow({ ...next, project: { ...next.project, title: 'Still missing' } })).value.reloaded, false);
  await mkdir(join(folder, 'texts'));
  await writeFile(join(folder, 'texts/fresh.md'), 'Here now\n');
  await writeFile(join(folder, 'photos/b.jpg'), await readFile(join(folder, 'photos/a.jpg')));
  assert.equal((await follow(next)).value.reloaded, true);
  const { texts, photoSizes } = await current();
  assert.equal(texts.fresh, 'Here now\n');
  assert.deepEqual(photoSizes.b, { width: 30, height: 20 });
  assert.equal((await follow({ ...next, project: { ...next.project, title: 'All read' } })).value.reloaded, false);
});

test('a state asked for during a load is of the book it names', async (t) => {
  const { stored, call, follow, templates } = await followed(t);
  const { sent } = await follow(stored);
  const loading = gate('the load'), loaded = gate('the end of the load'), reading = gate('the state being made'), read = gate('the read template');
  let asked = false;
  templates.info = async ({ project }) => {
    if (project.title === 'Next') { loading.open(); await loaded.reached(); }
    else if (asked) { reading.open(); await read.reached(); }
    return info;
  };
  const next = structuredClone(stored);
  next.project.title = 'Next';
  next.project.spreads.reverse();
  const following = follow(next, { reload: true });
  await loading.reached();
  asked = true;
  // What follows a save does not wait for the load (`finishSheet`).
  const state = call('sidebar', { op: 'state', sheet: 0, saved: true });
  await reading.reached();
  loaded.open();
  const later = await within(following, 'the follow');
  assert.notEqual(later.sent, sent);
  read.open();
  const { value, revision, followed: of } = await within(state, 'the state');
  assert.deepEqual([value.sidebar.ids, value.sidebar.book.title], [['first', 'last'], 'As stored']);
  assert.deepEqual([value.revision, revision, of], [sent, sent, sent]);
});

test('every part of a reply is of the revision the reply names', async (t) => {
  const { ask, stored, follow, backend } = await windowed(t, () => ({ finish: async () => ({ sheet: 0 }) }));
  const call = backend.call.bind(backend);
  const empty = { project: { ...stored.project, title: 'Emptied' }, photos: {} };
  // An edit arrives between the parts.
  let arrives = false;
  backend.call = (async (method: string, args: unknown[]) => {
    if (arrives && (method === 'assets' || method === 'bookInfo')) { arrives = false; assert.equal((await call('follow', [handed(empty)]) as any).error, undefined); }
    return await call(method, args);
  }) as typeof backend.call;
  for (const [operation, params] of [['getSidebar', { sheet: 0 }], ['finishSheet', { sheet: 0 }], ['getAssets', {}]] as const) {
    const { sent } = await follow(stored);
    arrives = true;
    const reply = await ask(operation, params);
    assert.equal(arrives, false, operation);
    assert.deepEqual([reply.revision, reply.assets.photos.length], [sent, 1], operation);
    assert.equal((await ask('getSidebar', { sheet: 0 })).assets.photos.length, 0);
  }
});

test('what the panels show says of which book and layout it is', async (t) => {
  const { ask, stored, follow } = await windowed(t);
  const { sent } = await follow(stored);
  const { followed, inspector } = await ask('getInspector', { sheet: 0 });
  assert.deepEqual([followed, inspector.layout], [sent, stored.project.spreads[0].definition]);
  assert.equal((await ask('getLayouts', { sheet: 0 })).followed, sent);
});

test('a revision that is no longer kept still cannot name another state', async (t) => {
  const { stored, backend, follow } = await followed(t);
  const titled = (title: string) => ({ ...stored, project: { ...stored.project, title } });
  const { sent: first } = await follow(titled('First'));
  const rendered = async () => (await backend.fetchRender('http://render/render/' + first + '/data') as { status: number }).status;
  assert.equal(await rendered(), 200);
  for (let i = 0; i < 24; i++) assert.equal((await follow(titled('Later ' + i))).error, undefined);
  assert.notEqual(await rendered(), 200, 'still kept');
  assert.match((await follow(titled('Another'), { revision: first })).error ?? '', /already names another state/);
});

test('a follow that gives its order is refused after a newer one', async (t) => {
  const { stored, current, follow } = await followed(t);
  const titled = (title: string) => ({ ...stored, project: { ...stored.project, title } });
  assert.equal((await follow(titled('Five'), { order: 5 })).error, undefined);
  for (const order of [4, 5]) assert.match((await follow(titled('Older'), { order })).error ?? '', /older than the book on show/);
  assert.match((await follow(titled('Half'), { order: 5.5 })).error ?? '', /whole number/);
  // One that failed does not count.
  assert.match((await follow(titled('Broken'), { order: 9, approvals: 'x' })).error ?? '', /approvals/);
  const seven = await follow(titled('Seven'), { order: 7 });
  assert.equal((await follow(titled('Seven'), { order: 7, revision: seven.sent, reload: true })).value.reloaded, true, 'the last one, read again');
  assert.equal((await follow(titled('Unnumbered'))).error, undefined);
  assert.match((await follow(titled('Older'), { order: 7 })).error ?? '', /older/);
  assert.equal((await current()).project.title, 'Unnumbered');
});

test('a reload the app asks for also asks for failed previews again', async (t) => {
  const { stored, current, follow } = await followed(t);
  const picture = async () => (await current()).photos.a as string;
  const before = await picture();
  await follow({ ...stored, project: { ...stored.project, title: 'An edit' } });
  assert.equal(await picture(), before);
  // Counted in the pictures' addresses, so that the page loads those that failed again (`retryPreviews`).
  await follow(stored, { reload: true });
  assert.notEqual(await picture(), before);
});

test('asking Lightroom Classic and following do not wait for each other', async (t) => {
  const { stored, call, follow, templates } = await followed(t);
  const loading = gate('the load'), loaded = gate('the end of the load');
  templates.info = async () => { loading.open(); await loaded.reached(); return info; };
  const following = follow(stored, { reload: true });
  await loading.reached();
  assert.deepEqual((await within(call('source', { op: 'lightroom-state' }), 'Lightroom’s state')).value, { changed: false });
  loaded.open();
  assert.equal((await following).error, undefined);
});

test('a Book check says that a save was cut off, and a PDF is of the book as it was last followed', async (t) => {
  // An app whose pages note which book they were to render, and fail.
  const rendered: string[] = [];
  const note = async ({ path, serve }: RenderJob): Promise<never> => {
    const [id] = /[0-9a-f-]{36}/.exec(path)!;
    const data = await serve(new URL(pageOrigin + '/render/' + id + '/data'));
    assert.ok(data && 'body' in data);
    rendered.push(JSON.parse(data.body.toString()).project.title);
    throw new Error('Nothing is rendered here.');
  };
  const app = { frames: () => { throw new Error('The template is not read here.'); },
    renderer: () => ({ renderStatus: note, printPdf: note, close: async () => {} }) } as unknown as PageHost;
  const { folder, stored, backend, call, follow } = await followed(t, { app });
  await follow({ ...stored, project: { ...stored.project, title: 'Not saved' } });

  const done = within(new Promise<any>((resolve) => backend.setJobListener((event) => { if (event.kind === 'exportDone') resolve(event); })), 'exportDone');
  assert.deepEqual((await call('export', { op: 'render' })).value, { started: true });
  assert.match((await done).error, /Nothing is rendered here/);
  assert.deepEqual(rendered, ['Not saved']);

  const checked = async () => (await within(call('check', { op: 'run' }), 'the check')).value.issues[0].message;
  assert.match(await checked(), /save of this book was cut off/);
  await rm(join(folder, '.imageflow/persistence/pending-save.json'));
  assert.match(await checked(), /Nothing is rendered here/);
  assert.deepEqual(rendered, ['Not saved', 'As stored'], 'the check is of the last save');
});

/** A compiled template as the app's cache keeps it (mac/Sources/TemplateCompiler/TemplateBundleFile.swift). */
async function bundleFile(path: string, script: string, templateHash: string) {
  const files = { 'asset-é.png': Buffer.from([0, 10, 255]), 'template.js': Buffer.from(script) };
  const body = Buffer.concat([Buffer.from(JSON.stringify({ files: Object.entries(files).map(([name, { length }]) => ({ name, size: length })), pictureScopes: { 'index.tsx': 'ab' },
    templateHash, urls: { 'assets/é.png': 'asset-é.png' }, warnings: [] }) + '\n'), ...Object.values(files)]);
  await writeFile(path, Buffer.concat([Buffer.from(createHash('sha256').update(body).digest('hex') + '\n'), body]));
  return path;
}

test('a compiled template is read from its file as the app wrote it, and one that was cut off is refused', async (t) => {
  const work = await mkdtemp(join(tmpdir(), 'imageflow-bundle-'));
  t.after(() => rm(work, { recursive: true, force: true }));
  const path = await bundleFile(join(work, 'one'), 'export default 1;', 'hash');
  const { assets, templateHash } = await readTemplateBundle(path);
  assert.deepEqual([templateHash, assets.urls, assets.pictureScopes, 'warnings' in assets], ['hash', { 'assets/é.png': 'asset-é.png' }, { 'index.tsx': 'ab' }, false]);
  assert.deepEqual([...assets.files].map(([name, bytes]) => [name, Buffer.from(bytes).toString('latin1')]), [['asset-é.png', '\0\n\xff'], ['template.js', 'export default 1;']]);
  await writeFile(path, (await readFile(path)).subarray(0, -1));
  await assert.rejects(readTemplateBundle(path), /cannot be read/);
});

test('the template the app compiled is the one of every page, until it hands over another or none', async (t) => {
  const seen: string[] = [];
  const note = async ({ path, serve }: RenderJob): Promise<never> => {
    const [id] = /[0-9a-f-]{36}/.exec(path)!;
    const script = await serve(new URL(pageOrigin + '/render/' + id + '/template/template.js'));
    assert.ok(script && 'body' in script);
    seen.push(script.body.toString());
    throw new Error('Nothing is rendered here.');
  };
  const app = { frames: () => { throw new Error('The template is not read here.'); },
    renderer: () => ({ renderStatus: note, printPdf: note, close: async () => {} }) } as unknown as PageHost;
  const { work, folder, stored, open, cleanups } = await book(t);
  await rm(join(folder, '.imageflow'), { recursive: true });
  const [one, two] = [await bundleFile(join(work, 'one'), 'one', '1'.repeat(64)), await bundleFile(join(work, 'two'), 'two', '2'.repeat(64))];
  // Nothing bundles this one.
  await writeFile(join(folder, 'template/index.tsx'), 'export default {');
  const backend = await open({ app, follow: { folder, templateBundle: one } });
  cleanups.push(() => backend.close());
  const call = (method: string, ...args: unknown[]) => backend.call(method, args) as Promise<{ value?: any; error?: string }>;
  const follow = (more: object) => call('follow', handed(stored, more));
  const pages = async () => {
    seen.length = 0;
    const done = within(new Promise<any>((resolve) => backend.setJobListener((event) => { if (event.kind === 'exportDone') resolve(event); })), 'exportDone');
    await call('export', { op: 'render' });
    await done;
    await within(call('check', { op: 'run' }), 'the check');
    return [(await call('currentProject')).value.templateHash[0], ...seen];
  };
  assert.deepEqual(await pages(), ['1', 'one', 'one']);
  // A load for something else, asked for by the app or not, keeps it.
  assert.equal((await follow({ approvals: '{}' })).value.reloaded, true);
  assert.equal((await follow({ reload: true, templateBundle: one })).value.reloaded, true);
  assert.deepEqual(await pages(), ['1', 'one', 'one']);
  // One that cannot be read, and none at all, which leaves the bundling to the service: refused, and the one before stays.
  assert.match((await follow({ reload: true, templateBundle: join(work, 'none') })).error ?? '', /ENOENT/);
  assert.match((await follow({ reload: true })).error ?? '', /could not be bundled/);
  assert.deepEqual(await pages(), ['1', 'one', 'one']);
  assert.equal((await follow({ reload: true, templateBundle: two })).value.templateHash, '2'.repeat(64));
  assert.deepEqual(await pages(), ['2', 'two', 'two']);
  await writeFile(join(folder, 'template/index.tsx'), 'export default {};\n');
  assert.equal((await follow({ reload: true })).error, undefined);
  const [, printed, checked] = await pages();
  assert.ok(!['one', 'two'].includes(printed) && printed === checked);
});
