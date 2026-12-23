import assert from 'node:assert/strict';
import { mkdir, mkdtemp, readdir, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';
import type { TestContext } from 'node:test';
import { createNodeBackend } from '../mac/service/backend';
import type { JobEvent } from '../mac/service/backend';
import type { TemplateReader } from '../mac/service/template-reader';
import { approveNetwork, approvedNetwork, bookTrusted, configureSourceAccess, trustBook } from '../desktop/source-access';
import type { TemplateInfo } from '../src/desktop';
import { mm, printFormat } from '../src/format';

// Which of the sites a book's template declares it may reach in the native app, as in Electron (ADR 0006): all of them
// for a book the user trusts, what is approved plus built-in trust for others, and the rest only after the app asked the
// user and they agreed, without the book's opening waiting for the answer. Temporary user data, no window, no browser.

const layout = { parameters: {}, boxes: {}, elements: {} };
const all = (length: ReturnType<typeof mm>) => ({ top: length, right: length, bottom: length, left: length });
const wrap = { kind: 'wrap', height: mm(106), panels: { back: mm(106), front: mm(106) },
  widths: { kind: 'fixed', value: { spine: mm(6) } }, outer: { kind: 'wrap', insets: all(mm(3)) },
  safe: { back: all(mm(5)), spine: all(mm(1)), front: all(mm(5)) }, foldAvoidance: { back: mm(5), front: mm(5) },
  output: { container: 'pdf', colorSpace: 'sRGB', transparency: 'allow', maxFileSize: 250_000_000 } };
const declared = ['https://tiles.example', 'https://*.maps.example'];
const info = {
  id: 'maps', version: '1', parameters: {}, controls: [], network: declared,
  spreads: { one: { label: 'First layout', span: 'spread', ...layout } },
  coverLayouts: { plain: { label: 'Plain cover', ...layout } },
  format: printFormat({ label: 'Square', trim: { width: mm(100), height: mm(100) }, bleed: mm(0), safe: mm(5), pageCount: { min: 2, max: 100, step: 2 } }),
  coverFormats: { square: wrap }, formatId: 'square', formats: { square: 'Square' },
} as unknown as TemplateInfo;
const templates: TemplateReader = { info: async () => info, defaults: () => Promise.reject(new Error('Nothing here asks for them.')), titles: async () => ({}), close: async () => {} };

const tick = () => new Promise<void>((done) => setImmediate(done));
// Long enough for a question that was going to be asked to have been: it needs a few file reads and a template read.
const settle = () => new Promise<void>((done) => setTimeout(done, 300));
async function until(what: string, done: () => boolean) {
  for (const deadline = Date.now() + 10_000; !done(); await tick()) if (Date.now() > deadline) throw new Error('Timed out waiting for ' + what + '.');
}

async function setup(t: TestContext) {
  const work = await mkdtemp(join(tmpdir(), 'imageflow-template-trust-'));
  const userData = join(work, 'user-data');
  // Not the starter's template, nor a released one: its hash is nobody's.
  const folder = join(work, 'Theirs.imageflow');
  await mkdir(join(folder, 'template'), { recursive: true });
  await writeFile(join(folder, 'template/index.tsx'), 'export default {};\n');
  await writeFile(join(folder, 'project.json'), JSON.stringify({ schemaVersion: 1, title: 'Theirs',
    template: { id: 'maps', version: '1' }, spreads: [{ id: 'first', definition: 'one' }] }));
  await writeFile(join(folder, 'photos.json'), '{}');
  const backends: Awaited<ReturnType<typeof createNodeBackend>>[] = [];
  t.after(async () => {
    for (const backend of backends) await backend.close().catch(() => {});
    configureSourceAccess(join(work, 'elsewhere'));
    await rm(work, { recursive: true, force: true });
  });
  /** Opens the book in place (its approvals are the desktop app's, in `user-data`) or, with `copy`, a disposable copy. */
  async function open(options: { copy?: boolean; starter?: boolean; trust?: (origins: string[]) => Promise<boolean> }) {
    const backend = await createNodeBackend({ userData, templates, book: options.copy ? folder : '', edit: options.copy || options.starter ? '' : folder,
      ...(options.trust ? { trust: options.trust } : {}) });
    backends.push(backend);
    const events: JobEvent[] = [];
    // The app listens once the book is open, and only then can a question be asked.
    backend.setJobListener((event) => events.push(event));
    const network = async () => ((await backend.call('currentProject', [])) as { value: { network: string[]; id: string } }).value;
    // What a sheet preview's hidden page may reach (the Book check and the export read the same list).
    backend.setOrigins({ editorOrigin: 'http://editor', renderOrigin: 'http://render' });
    const previewNetwork = (id: string) => backend.previewPage('http://render/render/' + id + '?view=sheet&spread=first').network;
    return { backend, events, network, previewNetwork };
  }
  return { work, userData, folder, open, store: () => configureSourceAccess(join(userData, 'source-access')) };
}

test('a book the user trusts reaches every site its template declares, and the ones it newly declares are recorded', async (t) => {
  const { folder, store, open } = await setup(t);
  store();
  await approveNetwork(folder, ['https://tiles.example']);
  const asked: string[][] = [];
  const { network } = await open({ trust: async (origins) => { asked.push(origins); return false; } });
  await settle();
  assert.deepEqual((await network()).network, declared);
  assert.deepEqual(asked, [], 'nothing is asked of a trusted book');
  assert.deepEqual((await approvedNetwork(folder)).sort(), [...declared].sort(), 'the newly declared site is approved too');
});

test('a book with no approvals asks once, opens without the sites, and reaches them when the user trusts it', async (t) => {
  const { folder, store, open } = await setup(t);
  store();
  let answer!: (trusted: boolean) => void;
  const asked: string[][] = [];
  const { backend, events, network, previewNetwork } = await open({ trust: (origins) => { asked.push(origins); return new Promise((resolve) => { answer = resolve; }); } });
  await until('the question', () => asked.length > 0);
  const before = await network();
  assert.deepEqual(asked, [declared]);
  assert.deepEqual(before.network, [], 'the book is open and shows without the sites while the question waits');
  assert.deepEqual(previewNetwork(before.id), []);
  assert.equal(await bookTrusted(folder), false);
  answer(true);
  await until('the change', () => events.some((event) => event.kind === 'bookChanged' && 'value' in event.change));
  const after = await network();
  assert.deepEqual(after.network, declared);
  assert.deepEqual(previewNetwork(after.id), declared, 'previews, the check and the export load under the sites');
  assert.notEqual(after.id, before.id, 'a new revision, so frames and previews load again under the new sites');
  const change = events.find((event) => event.kind === 'bookChanged' && 'value' in event.change);
  assert.deepEqual((change as { change: { value: { network: string[]; id: string } } }).change.value.network, declared);
  assert.equal(await bookTrusted(folder), true);
  assert.deepEqual((await approvedNetwork(folder)).sort(), [...declared].sort());
  // Loaded again, the book is trusted: no second question, the sites stay.
  await backend.call('reload', []);
  await settle();
  assert.equal(asked.length, 1);
  assert.deepEqual((await network()).network, declared);
});

test('the user trusts the book after its template changed: the template it has now reaches the sites', async (t) => {
  const { folder, store, open } = await setup(t);
  store();
  let answer!: (trusted: boolean) => void;
  const asked: string[][] = [];
  const { backend, events, network, previewNetwork } = await open({ trust: (origins) => { asked.push(origins); return new Promise((resolve) => { answer = resolve; }); } });
  await until('the question', () => asked.length > 0);
  const first = await network();
  // The template is edited while the sheet is up (an agent, say), and the book loads it.
  await writeFile(join(folder, 'template/index.tsx'), 'export default { edited: true };\n');
  await backend.call('reload', []);
  const edited = await network();
  assert.notEqual(edited.id, first.id);
  assert.deepEqual(edited.network, []);
  // The folder watcher reports the edit too; what it loads has been decided before the answer comes.
  await settle();
  assert.deepEqual((await network()).network, []);
  events.length = 0;
  answer(true);
  await until('the change', () => events.some((event) => event.kind === 'bookChanged' && 'value' in event.change));
  const after = await network();
  assert.deepEqual(after.network, declared, 'the book stays trusted and shows the sites of the template it has now');
  assert.deepEqual(previewNetwork(after.id), declared);
  assert.equal(await bookTrusted(folder), true);
  await settle();
  assert.equal(asked.length, 1, 'the template that came meanwhile is trusted too: no second question');
});

test('a book whose user says Not Now stays without the sites, and is not asked again until it opens again', async (t) => {
  const { folder, store, open } = await setup(t);
  store();
  const asked: string[][] = [];
  const { backend, events, network } = await open({ trust: async (origins) => { asked.push(origins); return false; } });
  await until('the question', () => asked.length > 0);
  await settle();
  await backend.call('reload', []);
  await settle();
  assert.equal(asked.length, 1, 'declining is remembered while the book stays open');
  assert.deepEqual((await network()).network, []);
  assert.equal(events.some((event) => event.kind === 'bookChanged' && 'value' in event.change && (event.change.value.network?.length ?? 0) > 0), false);
  assert.equal(await bookTrusted(folder), false);
  assert.deepEqual(await approvedNetwork(folder), []);
});

test('a question the app cannot answer changes nothing, and a service without one asks nothing', async (t) => {
  const { store, open } = await setup(t);
  store();
  const failed = await open({ trust: async () => { throw new Error('The app closed the channel.'); } });
  await settle();
  assert.deepEqual((await failed.network()).network, []);
  await failed.backend.close();
  const silent = await open({});
  await settle();
  assert.deepEqual((await silent.network()).network, []);
});

test('a built-in template reaches its sites without a question', async (t) => {
  const { store, open } = await setup(t);
  store();
  const asked: string[][] = [];
  // The starter book opens when none is named; its template is one of the app's own.
  const { network } = await open({ starter: true, trust: async (origins) => { asked.push(origins); return false; } });
  await settle();
  assert.deepEqual((await network()).network, declared);
  assert.deepEqual(asked, []);
});

test('a disposable copy asks the same question and keeps its answer in its own workspace, not in the desktop app’s store', async (t) => {
  const { userData, folder, store, open } = await setup(t);
  store();
  const asked: string[][] = [];
  const { events, network } = await open({ copy: true, trust: async (origins) => { asked.push(origins); return true; } });
  await until('the change', () => events.some((event) => event.kind === 'bookChanged' && 'value' in event.change));
  assert.deepEqual(asked, [declared]);
  assert.deepEqual((await network()).network, declared);
  // The book the copy was made from is untouched, and nothing was written under the desktop app's folder.
  assert.equal(await bookTrusted(folder), false);
  assert.deepEqual(await readdir(join(userData, 'source-access')).catch(() => []), []);
});
