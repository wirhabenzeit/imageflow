import assert from 'node:assert/strict';
import { mkdir, mkdtemp, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';
import type { TestContext } from 'node:test';
import { createNodeBackend } from '../mac/service/backend';
import { TemplateTimeout } from '../mac/service/pages';
import { createSession } from '../mac/service/session';
import type { SessionEditor } from '../mac/service/session';
import { readDeclarations } from '../mac/service/template-reader';
import type { TemplateReader } from '../mac/service/template-reader';
import type { OpenProject } from '../desktop/project';
import type { TemplateInfo } from '../src/desktop';
import { mm, printFormat } from '../src/format';
import { protocolVersion } from '../src/service-protocol';

// A book whose template stops loading must still close (#593): only a failed save may reject `finishSheet`, which is
// what cancels a close. The template reader here answers or fails as told; no window, no browser.

const layout = { parameters: {}, boxes: {}, elements: {} };
const all = (length: ReturnType<typeof mm>) => ({ top: length, right: length, bottom: length, left: length });
const wrap = { kind: 'wrap', height: mm(106), panels: { back: mm(106), front: mm(106) },
  widths: { kind: 'fixed', value: { spine: mm(6) } }, outer: { kind: 'wrap', insets: all(mm(3)) },
  safe: { back: all(mm(5)), spine: all(mm(1)), front: all(mm(5)) }, foldAvoidance: { back: mm(5), front: mm(5) },
  output: { container: 'pdf', colorSpace: 'sRGB', transparency: 'allow', maxFileSize: 250_000_000 } };
const info = {
  id: 'failing', version: '1', parameters: {}, controls: [],
  spreads: { one: { label: 'First layout', span: 'spread', ...layout } },
  coverLayouts: { plain: { label: 'Plain cover', ...layout } },
  format: printFormat({ label: 'Square', trim: { width: mm(100), height: mm(100) }, bleed: mm(0), safe: mm(5), pageCount: { min: 2, max: 100, step: 2 } }),
  coverFormats: { square: wrap }, formatId: 'square', formats: { square: 'Square' },
} as unknown as TemplateInfo;

// What the reader throws for each way a template can fail, and for a renderer that is not the template's fault.
const faults = {
  'a template that loops': () => new TemplateTimeout('Timed out loading the template: it did not finish within 30 s.'),
  'declarations that do not validate': () => {
    try { readDeclarations(JSON.stringify({ error: 'Template → version: Too small' })); } catch (error) { return error as Error; }
    throw new Error('The declarations passed.');
  },
  'a renderer that does not start': () => new Error('The service renderer is closed.'),
};

const tick = () => new Promise<void>((done) => setImmediate(done));
type Reply = { id?: number; kind: string; result?: any; error?: { message: string } };

async function app(t: TestContext, other: { project?: object; info?: TemplateInfo; ids?: string[] } = {}) {
  const work = await mkdtemp(join(tmpdir(), 'imageflow-template-failure-'));
  const folder = join(work, 'Theirs.imageflow');
  await mkdir(join(folder, 'template'), { recursive: true });
  await writeFile(join(folder, 'template/index.tsx'), 'export default {};\n');
  await writeFile(join(folder, 'project.json'), JSON.stringify({ schemaVersion: 1, title: 'Theirs',
    template: { id: 'failing', version: '1' }, spreads: [{ id: 'first', definition: 'one' }, { id: 'last', definition: 'one' }], ...other.project }));
  await writeFile(join(folder, 'photos.json'), '{}');

  // `fail` makes every later question fail; `hang` leaves those about a book loaded from then on unanswered.
  let fault: (() => Error) | undefined;
  let hung: Promise<never> | undefined;
  let release = () => {};
  let waiting = () => {};
  // By its files, which a book completed with its cover shares.
  const read = new WeakSet<OpenProject['assets']>();
  const templates: TemplateReader = {
    async info(book) {
      if (hung && !read.has(book.assets)) { waiting(); return await hung; }
      if (fault) throw fault();
      read.add(book.assets);
      return other.info ?? info;
    },
    defaults: () => Promise.reject(new Error('Nothing here asks for them.')),
    titles: async () => ({ first: 'May', last: 'June' }),
    close: async () => {},
  };
  const editor = { failSave: false };
  let backend: Awaited<ReturnType<typeof createNodeBackend>>;
  const sent: Reply[] = [];
  const session = createSession((line) => sent.push(JSON.parse(line)), {
    openBackend: async () => backend = await createNodeBackend({ userData: join(work, 'user-data'), book: '', edit: folder, templates }),
    startEditor: async (): Promise<SessionEditor> => ({ url: 'http://editor/', cookieName: 'session',
      origins: { render: 'http://render' }, ready: async () => {}, select: async () => {}, openSpread: async () => undefined, reload: async () => {},
      finish: async () => { if (editor.failSave) throw new Error('Could not save the edit.'); return {}; },
      close: async () => { await backend.close(); } }),
  });
  t.after(async () => { release(); await session.close(); await rm(work, { recursive: true, force: true }); });

  let lastID = 0;
  let book: string | undefined;
  const send = async (op: string, params: object = {}) => {
    const id = ++lastID;
    session.receive(JSON.stringify({ kind: 'request', id, op, ...(book ? { book } : {}), params }));
    for (const deadline = Date.now() + 20_000; Date.now() < deadline; await tick()) {
      const reply = sent.find((message) => message.kind === 'response' && message.id === id);
      if (reply) return reply;
    }
    throw new Error('No reply to ' + op + '.');
  };
  const request = async (op: string, params?: object) => {
    const reply = await send(op, params);
    assert.equal(reply.error, undefined, op);
    return reply.result;
  };
  await request('hello', { protocolVersion });
  const opened = await request('openBook');
  book = opened.book;
  assert.deepEqual(opened.sidebar.ids, other.ids ?? ['.cover', 'first', 'last'], 'the cover comes from the template’s declarations');
  return {
    opened, send, request, editor,
    fail: (next: () => Error) => { fault = next; },
    /** Settles once something waits for the template. */
    hang: () => {
      hung = new Promise<never>((_, reject) => { release = () => { release = () => {}; reject(faults['a template that loops']()); }; });
      return new Promise<void>((done) => { waiting = done; });
    },
    release: () => release(),
    backend: () => backend,
  };
}

const names = (sidebar: any) => sidebar.labels.map((label: any) => label.name);
const nothing = { add: false, duplicate: false, delete: false, up: false, down: false, start: false, end: false };

test('a saved cover that the format does not offer stays out of the list when the template fails', async (t) => {
  // Kept from another format: the template says the book has no cover here, and its failure must not add one, or
  // every sheet after it would be counted one off.
  const { coverFormats: _, ...coverless } = info as unknown as Record<string, unknown>;
  const book = await app(t, { project: { cover: { definition: 'plain', params: {}, boxes: {}, elements: {} } },
    info: coverless as unknown as TemplateInfo, ids: ['first', 'last'] });
  await book.request('openSheet', { sheet: 1 });
  book.fail(faults['a template that loops']);
  await book.request('reloadBook');
  const finished = await book.request('finishSheet', { sheet: 1 });
  assert.deepEqual(finished.sidebar.ids, ['first', 'last']);
  assert.equal(finished.sheet, 1);
  assert.match(finished.preview, /spread=last$/);
});

for (const [what, fault] of Object.entries(faults)) {
  test('a finish after a save answers, and keeps the sheet list, with ' + what, async (t) => {
    const book = await app(t);
    // On the last sheet: the cover must stay in the list, or the sheet's index would point past it.
    await book.request('openSheet', { sheet: 2 });
    book.fail(fault);
    // Loaded again, as after a change outside the app: nothing about this book has been read from the template.
    await book.request('reloadBook');
    const finished = await book.request('finishSheet', { sheet: 2 });
    assert.deepEqual(finished.sidebar.ids, ['.cover', 'first', 'last']);
    assert.deepEqual(names(finished.sidebar), names(book.opened.sidebar));
    assert.deepEqual(finished.sidebar.actions, [nothing, nothing, nothing]);
    assert.equal(finished.sheet, 2);
    assert.match(finished.preview, /spread=last$/);
    // The state the app asks for by itself still says why the template cannot be read.
    const asked = await book.send('getSidebar', { sheet: 2 });
    assert.equal(asked.error?.message, fault().message);
  });

  test('saved edits answer with ' + what, async (t) => {
    const book = await app(t);
    const added = await book.request('duplicateSpread', { sheet: 1, spread: 'first', revision: book.opened.revision });
    assert.equal(added.sidebar.ids.length, 4);
    assert.equal(added.message, undefined);
    book.fail(fault);
    await book.request('reloadBook');
    const current = await book.backend().call('currentProject', []) as { value: { id: string } };
    const undone = await book.request('undo', { sheet: 2, spread: added.sidebar.ids[2], revision: current.value.id });
    assert.deepEqual(undone.sidebar.ids, ['.cover', 'first', 'last']);
    assert.deepEqual(names(undone.sidebar), names(book.opened.sidebar));
    assert.equal(undone.message, fault().message, 'the window says why');
    const text = await book.request('createText', { sheet: 1, name: 'Note' });
    assert.deepEqual(text.sidebar.ids, ['.cover', 'first', 'last']);
    // An edit that asks the template saves nothing, and still says so.
    const moved = await book.send('moveSpread', { sheet: 1, spread: 'first', target: 2, revision: text.revision });
    assert.equal(moved.error?.message, fault().message);
  });
}

test('a finish whose save fails still fails', async (t) => {
  const book = await app(t);
  await book.request('openSheet', { sheet: 1 });
  book.fail(faults['a template that loops']);
  book.editor.failSave = true;
  assert.equal((await book.send('finishSheet', { sheet: 1 })).error?.message, 'Could not save the edit.');
});

test('a finish does not wait for a template that is still loading', async (t) => {
  const book = await app(t);
  await book.request('openSheet', { sheet: 1 });
  const reached = book.hang();
  let loaded = false;
  const loading = book.backend().call('reload', []).then(() => { loaded = true; });
  await reached;
  const finished = await book.request('finishSheet', { sheet: 1 });
  assert.deepEqual(finished.sidebar.ids, ['.cover', 'first', 'last']);
  assert.equal(loaded, false, 'the reply came while the book was still loading');
  book.release();
  await loading;
});
