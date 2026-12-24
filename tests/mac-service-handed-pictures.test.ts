import assert from 'node:assert/strict';
import { createHash, randomUUID } from 'node:crypto';
import { access, chmod, mkdir, mkdtemp, readFile, realpath, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { test } from 'node:test';
import type { TestContext } from 'node:test';
import sharp from 'sharp';
import { AssetFacts } from '../desktop/asset-facts';
import { providePhotosLibrary } from '../desktop/photos-library';
import { copySample } from '../desktop/sample-book.mjs';
import { LightroomOffline } from '../desktop/lightroom/bridge';
import { loadProject } from '../desktop/project';
import { captureProjectInputs } from '../desktop/revisions';
import type { OpenProject } from '../desktop/project';
import { createNodeBackend } from '../mac/service/backend';
import type { JobEvent } from '../mac/service/backend';
import { appLightroom, HandedPictures } from '../mac/service/handed-pictures';
import type { PictureReport } from '../mac/service/handed-pictures';
import { lightroomLocator } from '../src/source-locator';
import { catalogId, uuid } from './lightroom-fake';

// A followed book whose photos of the libraries the app hands over (mac/service/handed-pictures.ts): the service connects to no library, fetches
// nothing and draws anew only the sheets that show a photo that is another one now.
providePhotosLibrary(null);

const exists = (path: string) => access(path).then(() => true, () => false);
const nobody = appLightroom(() => Promise.reject(new Error('The app was asked.')), {});

/** A book with three pictures of Lightroom, each on a sheet of its own, and the shared store. */
async function book(t: TestContext) {
  const work = await realpath(await mkdtemp(join(tmpdir(), 'imageflow-handed-')));
  const folder = join(work, 'Book.imageflow'), userData = join(work, 'user-data');
  await copySample(resolve('sample/starter'), folder);
  const read = async (name: string) => JSON.parse(await readFile(join(folder, name), 'utf8'));
  const photos = await read('photos.json'), project = await read('project.json');
  const ids = ['lr0', 'lr1', 'lr2'], sheets: string[] = [];
  ids.forEach((id, index) => { photos[id] = lightroomLocator.write({ provider: 'lightroom', catalog: catalogId, uuid: uuid(index), name: id + '.ARW' }); });
  for (const spread of project.spreads) {
    const box = Object.values(spread.boxes ?? {}).find((box: any) => box?.photo) as any;
    if (!box || sheets.length === ids.length) continue;
    box.photo = ids[sheets.length];
    sheets.push(spread.id);
  }
  await writeFile(join(folder, 'photos.json'), JSON.stringify(photos));
  await writeFile(join(folder, 'project.json'), JSON.stringify(project));
  const proxies = join(userData, 'Cache/proxies');
  await mkdir(proxies, { recursive: true });
  /** A preview in the shared store, and the picture's report. */
  async function stored(color: string, revision: string, more: Partial<PictureReport> = {}): Promise<PictureReport> {
    const bytes = await sharp({ create: { width: 300, height: 200, channels: 3, background: color } }).jpeg().toBuffer();
    const digest = createHash('sha256').update(bytes).digest('hex');
    await writeFile(join(proxies, digest + '-preview-v1.jpg'), bytes);
    return { state: 'available', fact: JSON.stringify({ digest, width: 6000, height: 4000, verified: '2026-01-01T00:00:00.000Z', revisions: { revision, contentRevision: revision } }), ...more };
  }
  const templates = { info: () => Promise.reject(new Error('No template here.')), defaults: () => Promise.reject(new Error('No template here.')), titles: async () => ({}), close: async () => {} };
  const events: JobEvent[] = [];
  async function open(reports: Record<string, PictureReport>) {
    const pictures = new HandedPictures(reports, nobody);
    const backend = await createNodeBackend({ userData, follow: { folder, pictures }, templates });
    t.after(() => backend.close());
    backend.setJobListener((event) => events.push(event));
    const call = async (method: string, request?: object) => {
      const { value, error } = await backend.call(method, request ? [request] : []) as { value?: any; error?: string };
      if (error) throw new Error(error);
      return value;
    };
    const follow = async (more: object = {}) => call('follow', { revision: randomUUID(), project: await readFile(join(folder, 'project.json'), 'utf8'), photos: await readFile(join(folder, 'photos.json'), 'utf8'), ...more });
    const sources = async () => Object.fromEntries(Object.values((await call('currentProject')).sources as OpenProject['sources'] ?? {}).map((source) => [source.id, source]));
    return { call, follow, sources };
  }
  t.after(() => rm(work, { recursive: true, force: true }));
  return { folder, userData, ids, sheets, events, stored, open };
}
const changes = (events: JobEvent[]) => events.filter((event) => event.kind === 'bookChanged');

test('a book with handed pictures starts no bridge, fetches nothing and writes no facts', async (t) => {
  const { folder, userData, open, stored, events } = await book(t);
  const backend = await open({ lr0: await stored('#123456', 'one'), lr1: { state: 'pending', fact: (await stored('#000', 'x')).fact }, lr2: { state: 'offline', problem: 'Lightroom Classic is not running.' } });
  await backend.follow();
  const sources = await backend.sources();
  assert.equal(sources.lr0.state, 'available');
  assert.equal(sources.lr1.pending, true);
  assert.deepEqual([sources.lr2.state, sources.lr2.cached], ['offline', false]);
  await new Promise((done) => setTimeout(done, 400));
  assert.equal(await exists(join(userData, 'lightroom-bridge.json')), false);
  assert.equal(await exists(join(folder, 'assets-meta.json')), false);
  assert.deepEqual(events.filter(({ kind }) => kind === 'photoFacts' || kind === 'previewProgress'), []);
});

test('a picture that is another one now draws its sheet, without the book being loaded', async (t) => {
  const { ids, sheets, events, open, stored } = await book(t);
  const first = Object.fromEntries(await Promise.all(ids.map(async (id, index) => [id, await stored('#10203' + index, 'one')])));
  const backend = await open(first);
  await backend.follow();
  await backend.call('pictures', { reports: first });
  assert.deepEqual(changes(events), [], 'the same again is no change');
  await backend.call('pictures', { reports: { lr1: await stored('#a05030', 'two') } });
  const [change, ...more] = changes(events) as any[];
  assert.deepEqual(more, []);
  assert.deepEqual(change.redraw, [sheets[1]]);
  assert.ok('value' in change.change, 'nothing said that the book is being built');
  // Out of date, then away: marks on the picture, which stays as it is.
  await backend.call('pictures', { reports: { lr1: await stored('#a05030', 'two', { outOfDate: true }) } });
  assert.equal((await backend.sources()).lr1.outOfDate, true);
  await backend.call('pictures', { reports: { lr1: { ...await stored('#a05030', 'two'), state: 'offline', problem: 'Away.' } } });
  const { lr1 } = await backend.sources();
  assert.deepEqual([lr1.state, lr1.cached], ['offline', true]);
  // A load of the service's own shows them the same.
  await backend.follow({ reload: true });
  assert.deepEqual((await backend.sources()).lr1.state, 'offline');
  await assert.rejects(backend.call('pictures', { reports: { lr1: { state: 'available', fact: '{' } } }));
});

test('pictures of a photo the book does not have yet are kept for the edit that brings it', async (t) => {
  const { folder, open, stored } = await book(t);
  const backend = await open({ lr0: await stored('#111111', 'one'), lr1: await stored('#222222', 'one'), lr2: await stored('#333333', 'one') });
  await backend.follow();
  await backend.call('pictures', { reports: { later: await stored('#444444', 'one') } });
  const photos = JSON.parse(await readFile(join(folder, 'photos.json'), 'utf8'));
  photos.later = lightroomLocator.write({ provider: 'lightroom', catalog: catalogId, uuid: uuid(9), name: 'later.ARW' });
  await backend.follow({ photos: JSON.stringify(photos) });
  assert.equal((await backend.sources()).later.state, 'available');
});

test('jobs for the plugin go by way of the app', async () => {
  const asked: unknown[] = [];
  const lightroom = appLightroom((async (operation: string, params: any) => {
    asked.push([operation, params]);
    if (params.job === 'away') throw Object.assign(new Error('Gone.'), { code: 'LIGHTROOM_OFFLINE' });
    return { result: '{"photos":[1]}' };
  }) as any, {});
  await assert.rejects(lightroom.request('selection', {}), LightroomOffline);
  assert.deepEqual(asked, [], 'nothing is asked without a plugin');
  lightroom.connected({ catalog: { id: catalogId, name: 'A.lrcat' }, version: '1.3.1' });
  assert.equal(lightroom.connection?.catalog.id, catalogId);
  assert.deepEqual(await lightroom.request('selection', { a: 1 }, { timeout: 500 }), { photos: [1] });
  assert.deepEqual(asked, [['lightroomJob', { job: 'selection', payload: '{"a":1}', timeoutMs: 500 }]]);
  await assert.rejects(lightroom.request('away', {}), LightroomOffline);
  lightroom.connected({});
  assert.equal(lightroom.connection, undefined);
});

test('an original an export got at another revision is asked of the library again', async () => {
  const asked: string[][] = [];
  const library = {
    provider: 'lightroom', watch: () => () => {}, repairs: () => [],
    async observe(_: string, refs: { id: string }[]) { asked.push(refs.map(({ id }) => id)); return refs.map(() => ({ state: 'available', revisions: { revision: 'two' } })); },
    async *materialize(_: string, refs: { id: string }[]) { for (const { id } of refs) yield { id, file: '/x', before: { revision: 'two' }, after: { revision: 'two' } }; },
  } as any;
  const fact = JSON.stringify({ digest: '0'.repeat(64), width: 3, height: 2, verified: '2026-01-01T00:00:00.000Z', revisions: { revision: 'one' } });
  const pictures = new HandedPictures({ a: { state: 'available', fact }, b: { state: 'available', fact } }, nobody), provider = pictures.provider(library);
  const refs = ['a', 'b'].map((id) => ({ id, locator: {} })) as any;
  const revisions = async () => (await provider.observe('', refs, {} as any)).map((answer: any) => answer.revisions.revision);
  assert.deepEqual(await revisions(), ['one', 'one']);
  for await (const _ of provider.materialize('', [refs[0]], {} as any));
  assert.deepEqual(await revisions(), ['two', 'one']);
  assert.deepEqual(asked, [['a']]);
  pictures.take({ a: { state: 'available', fact } });
  assert.deepEqual(await revisions(), ['one', 'one']);
});

test('only a followed book is read again in part', async (t) => {
  const { folder, userData } = await book(t);
  const { withPhotosReadAgain } = await import('../desktop/project');
  await AssetFacts.forBook(folder);
  const loaded = { ...await loadProject(folder, join(userData, 'cache'), true), readOnly: false };
  await assert.rejects(withPhotosReadAgain(loaded, new Set(['lr0'])), /loaded as a whole/);
});

test('photos that are files are drawn from what the app hands over, and opened by an export alone', async (t) => {
  const { folder, userData, open, sheets, stored, events } = await book(t);
  const outside = join(folder, '..', 'linked.jpg'), own = join(folder, 'photos/own.jpg');
  const photos = JSON.parse(await readFile(join(folder, 'photos.json'), 'utf8'));
  photos.lr0 = { path: 'photos/own.jpg' };
  photos.lr1 = { path: outside, linked: true };
  photos.lr2 = { path: 'photos/away.jpg' };
  await writeFile(join(folder, 'photos.json'), JSON.stringify(photos));
  await mkdir(join(folder, 'photos'), { recursive: true });
  // Nobody can open them.
  for (const file of [own, outside]) { await writeFile(file, 'no picture'); await chmod(file, 0); }
  const report = async (color: string, more: Partial<PictureReport> = {}) => {
    const { fact, ...rest } = await stored(color, 'x', more);
    const { revisions: _, ...plain } = JSON.parse(fact!);
    return { ...rest, fact: JSON.stringify(plain) } as PictureReport;
  };
  const backend = await open({ lr0: await report('#111111', { modified: '2026-02-03T04:05:06.000Z' }), lr1: await report('#222222'),
    lr2: { ...await report('#333333'), state: 'missing', problem: 'Missing book file: photos/away.jpg' } });
  await backend.follow();
  let sources = await backend.sources();
  assert.deepEqual(['lr0', 'lr1', 'lr2'].map((id) => [sources[id].state, !!sources[id].cached, sources[id].repairs]),
    [['available', false, undefined], ['available', false, undefined], ['missing', true, ['locate', 'locate-folder']]]);
  assert.deepEqual((await backend.call('currentProject')).photoDates.lr0, { captured: '2026-02-03T04:05:06.000Z', capturedEstimated: true });
  // One that comes while an edit is on its way is told by the app, and loads nothing.
  await writeFile(join(folder, 'photos/away.jpg'), 'no picture');
  assert.equal((await backend.follow()).reloaded, false);
  await backend.call('pictures', { reports: { lr2: await report('#333333') } });
  // The same picture is there again: the page draws nothing.
  const last = () => (changes(events) as any[]).at(-1).redraw;
  assert.deepEqual(last(), []);
  assert.equal((await backend.sources()).lr2.state, 'available');
  await backend.call('pictures', { reports: { lr2: await report('#777777') } });
  assert.deepEqual(last(), [sheets[2]]);
  // Neither approved nor readable: whatever is wrong, the last preview shows it.
  for (const state of ['unapproved', 'denied', 'unreadable'] as const) {
    await backend.call('pictures', { reports: { lr1: { ...await report('#222222'), state, problem: 'Because.' } } });
    ({ lr1: sources.lr1 } = await backend.sources());
    assert.deepEqual([sources.lr1.state, sources.lr1.cached, sources.lr1.problem], [state, true, 'Because.']);
  }
  // An export reads the files.
  await chmod(own, 0o600);
  await writeFile(own, await sharp({ create: { width: 640, height: 480, channels: 3, background: '#445566' } }).jpeg().toBuffer());
  const printed = await loadProject(folder, join(userData, 'cache'), true, true);
  assert.equal(printed.photos.get('lr0')!.width, 640);
  assert.match(printed.photos.get('lr0')!.original, /pinned-sources/);
});

test('the service watches no linked text of a book whose files the app follows', async (t) => {
  const { folder, open, events } = await book(t);
  const linked = join(folder, '..', 'linked.md');
  await writeFile(linked, 'First');
  const project = JSON.parse(await readFile(join(folder, 'project.json'), 'utf8'));
  project.texts.linked = { path: linked, linked: true };
  await writeFile(join(folder, 'project.json'), JSON.stringify(project));
  const backend = await open({});
  await backend.follow({ approvals: JSON.stringify({ 'markdown:linked': { path: linked } }) });
  const text = async () => (await backend.call('currentProject')).texts.linked;
  assert.equal(await text(), 'First');
  await writeFile(linked, 'Second one');
  // Longer than the desktop's look at each file.
  await new Promise((done) => setTimeout(done, 2200));
  assert.deepEqual(changes(events), []);
  await backend.follow({ reload: true });
  assert.equal(await text(), 'Second one');
});

test('a comparison of the inputs of a Book check opens no picture whose content the app told', async (t) => {
  const { folder, stored } = await book(t);
  const { fact } = await stored('#111111', 'one'), files = Object.entries(JSON.parse(await readFile(join(folder, 'photos.json'), 'utf8'))).flatMap(([id, photo]: any) => photo.path ? [[id, join(folder, photo.path)]] : []);
  assert.ok(files.length);
  for (const [, file] of files) await chmod(file, 0);
  const pictures = new HandedPictures(Object.fromEntries(files.map(([id]) => [id, { state: 'available', fact } as PictureReport])), nobody);
  const capture = () => captureProjectInputs(folder, { photoToken: (id) => pictures.content(id) });
  const before = await capture();
  assert.deepEqual(await capture(), before);
  pictures.take({ [files[0][0]]: { state: 'missing', problem: 'Gone.', fact } });
  const after = await capture();
  assert.notEqual(after.revision, before.revision);
  // As of a photo in a library: the book was drawn as it was loaded, so the check stands and says that there is a newer revision.
  assert.equal(after.files, before.files);
});
