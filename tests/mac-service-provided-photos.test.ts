import assert from 'node:assert/strict';
import { mkdtemp, readFile, realpath, rm, stat, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { after, test } from 'node:test';
import type { TestContext } from 'node:test';
import sharp from 'sharp';
import { createNodeBackend } from '../mac/service/backend';
import type { JobEvent } from '../mac/service/backend';
import { appPhotosLibrary } from '../mac/service/photos-remote';
import type { AskApp } from '../mac/service/photos-remote';
import { copySample } from '../desktop/sample-book.mjs';
import { providePhotosLibrary } from '../desktop/photos-library';
import type { AssetState, PhotoAsset } from '../src/service-protocol';
import { lightroomLocator, photosLocator } from '../src/source-locator';
import { catalogId, FakeLightroom, uuid } from './lightroom-fake';

// Photos that are no files (Apple Photos, Lightroom Classic) in the native app's document service, through the whole
// backend: the previews are fetched in the background and the book loads again as they come, the provider is watched,
// and the previews the desktop app stored are found while the provider is away. No window, no Lightroom, no Photos
// library: a fake plugin over the bridge's real HTTP, and a stand-in for the app that answers the Photos requests.
providePhotosLibrary(null);

// Each test opens a book through the whole service, which takes seconds on a CI runner.
const nightly = { skip: process.env.IMAGEFLOW_TEST_FULL === '1' ? false : 'runs in the nightly suite' };
const templates: NonNullable<Parameters<typeof createNodeBackend>[0]>['templates'] = {
  info: () => Promise.reject(new Error('This test reads no template.')), defaults: () => Promise.reject(new Error('Nothing here asks for them.')), titles: async () => ({}), close: async () => {},
};

type Backend = Awaited<ReturnType<typeof createNodeBackend>>;
const until = async <T>(find: () => Promise<T | undefined | false>, what: string, timeout = 30_000) => {
  const end = Date.now() + timeout;
  for (;;) {
    const found = await find();
    if (found) return found;
    if (Date.now() > end) throw new Error('Timed out waiting for ' + what + '.');
    await new Promise((resolve) => setTimeout(resolve, 50));
  }
};
async function assetsOf(backend: Backend) {
  const result = await backend.call('assets', []) as { value?: AssetState; error?: string };
  assert.equal(result.error, undefined);
  return result.value!;
}
const photo = (assets: AssetState, id: string) => assets.photos.find((entry) => entry.id === id) as PhotoAsset | undefined;
const exists = (path: string) => stat(path).then(() => true, () => false);

/** A copy of the starter book that also holds the photos `entries` name, which are no files. */
async function bookWith(t: TestContext, entries: Record<string, unknown>) {
  const work = await realpath(await mkdtemp(join(tmpdir(), 'imageflow-provided-')));
  t.after(() => rm(work, { recursive: true, force: true }));
  const folder = join(work, 'Book.imageflow');
  await copySample(resolve('sample/starter'), folder);
  const index = JSON.parse(await readFile(join(folder, 'photos.json'), 'utf8'));
  await writeFile(join(folder, 'photos.json'), JSON.stringify({ ...index, ...entries }, null, 2));
  // Never the real ~/Library/Application Support/ImageFlow.
  const userData = join(work, 'user-data');
  return { work, folder, userData };
}

async function listen(backend: Backend) {
  const events: JobEvent[] = [];
  backend.setJobListener((event) => events.push(event));
  return events;
}

test('a Lightroom plugin that connects after the book loaded brings its pictures in, drawn from previews it stores', nightly, async (t) => {
  const { work, folder, userData } = await bookWith(t, {
    lr1: lightroomLocator.write({ provider: 'lightroom', catalog: catalogId, uuid: uuid(1), name: 'DSC_0001.ARW' }),
    lr2: lightroomLocator.write({ provider: 'lightroom', catalog: catalogId, uuid: uuid(2) }),
  });
  const backend = await createNodeBackend({ userData, book: '', edit: folder, templates });
  t.after(() => backend.close());
  const events = await listen(backend);
  // No plugin yet: the pictures are offline, with Launch as their repair, and nothing to draw.
  const before = await assetsOf(backend);
  assert.equal(photo(before, 'lr1')!.sourceState, 'offline');
  assert.deepEqual(photo(before, 'lr1')!.repairs, ['launch']);
  assert.equal(photo(before, 'lr1')!.thumbnailPath, null);
  assert.equal(photo(before, 'lr1')!.sourcePending, undefined);

  const plugin = new FakeLightroom(join(userData, 'lightroom-bridge.json'), '1.1.0');
  plugin.add(1, { title: 'Harbour', color: '#ff0000' });
  plugin.add(2, { title: 'Ridge', color: '#0000ff', width: 4000, height: 6000 });
  t.after(() => plugin.quit(true));
  await plugin.connect();

  // The provider reported its photos: the book loaded again, with their previews, and the strip has thumbnails.
  const after = await until(async () => {
    const assets = await assetsOf(backend);
    return photo(assets, 'lr1')?.sourceState === 'available' && photo(assets, 'lr2')?.sourceState === 'available' && assets;
  }, 'the pictures of Lightroom');
  assert.equal(photo(after, 'lr1')!.title, 'Harbour');
  assert.ok(photo(after, 'lr1')!.thumbnailPath && await exists(photo(after, 'lr1')!.thumbnailPath!), 'a thumbnail is on disk');
  assert.ok(photo(after, 'lr2')!.aspectRatio! < 1, 'laid out at its own shape');
  assert.ok(events.some((event) => event.kind === 'bookChanged' && 'value' in event.change), 'the app was told the book loaded again');
  // No file changed, and no sheet holds these photos: nothing is drawn again.
  for (const event of events) if (event.kind === 'bookChanged') {
    assert.equal(event.fromDisk, undefined);
    if ('value' in event.change) assert.deepEqual(event.redraw, []);
  }
  assert.ok(events.some((event) => event.kind === 'previewProgress' && event.total), 'the app was told of the previews being fetched');
  assert.ok(events.some((event) => event.kind === 'previewProgress' && event.done === undefined && event.total === undefined), 'and that no more are');
  // The previews are in the store of the service's userData (the desktop app's `Cache/proxies`), under their digests.
  assert.equal(await exists(join(userData, 'Cache', 'proxies')), true);
  void work;
});

test('previews that arrive while the user is editing do not reload the book; it loads once when the editing ends', nightly, async (t) => {
  const { folder, userData } = await bookWith(t, {
    lr1: lightroomLocator.write({ provider: 'lightroom', catalog: catalogId, uuid: uuid(1), name: 'DSC_0001.ARW' }),
    lr2: lightroomLocator.write({ provider: 'lightroom', catalog: catalogId, uuid: uuid(2) }),
  });
  const backend = await createNodeBackend({ userData, book: '', edit: folder, templates });
  t.after(() => backend.close());
  const events = await listen(backend);
  // The page holds a crop, an inline editor or a drag: the app has told the service so.
  backend.editingChanged!(true);
  const plugin = new FakeLightroom(join(userData, 'lightroom-bridge.json'), '1.1.0');
  plugin.add(1, { title: 'Harbour', color: '#ff0000' });
  plugin.add(2, { title: 'Ridge', color: '#0000ff' });
  t.after(() => plugin.quit(true));
  await plugin.connect();
  // The previews are fetched (the fetch says it has no more), and still no reload came: the page was left alone, long
  // after the quiet reload's delay.
  await until(async () => events.some((event) => event.kind === 'previewProgress' && event.total) &&
    events.some((event) => event.kind === 'previewProgress' && event.total === undefined) && true, 'the previews to be fetched');
  await new Promise((resolve) => setTimeout(resolve, 1000));
  assert.equal(events.some((event) => event.kind === 'bookChanged'), false, 'no reload while the user edits');
  assert.equal(photo(await assetsOf(backend), 'lr1')!.sourceState, 'offline', 'the book on show is the one the editing began in');
  // Editing over: one reload brings the pictures in.
  backend.editingChanged!(false);
  const after = await until(async () => {
    const assets = await assetsOf(backend);
    return photo(assets, 'lr1')?.sourceState === 'available' && photo(assets, 'lr2')?.sourceState === 'available' && assets;
  }, 'the pictures after the editing');
  assert.ok(photo(after, 'lr1')!.thumbnailPath);
  assert.ok(events.some((event) => event.kind === 'bookChanged' && 'value' in event.change), 'the app was told the book loaded again');
  // Nothing was held that did not need to be: ending an edit with nothing held reloads nothing.
  const reloads = events.filter((event) => event.kind === 'bookChanged' && 'value' in event.change).length;
  backend.editingChanged!(true);
  backend.editingChanged!(false);
  await new Promise((resolve) => setTimeout(resolve, 800));
  assert.equal(events.filter((event) => event.kind === 'bookChanged' && 'value' in event.change).length, reloads);
});

test('previews stored before are found while the provider is away, and the pictures are drawn offline', nightly, async (t) => {
  const { folder, userData } = await bookWith(t, {
    lr1: lightroomLocator.write({ provider: 'lightroom', catalog: catalogId, uuid: uuid(1), name: 'DSC_0001.ARW' }),
  });
  const plugin = new FakeLightroom(join(userData, 'lightroom-bridge.json'), '1.1.0');
  plugin.add(1, { title: 'Harbour', color: '#ff0000' });
  t.after(() => plugin.quit(true));

  // A first run, with Lightroom there: the preview is stored under its digest.
  const first = await createNodeBackend({ userData, book: '', edit: folder, templates });
  await plugin.connect();
  const connected = await until(async () => {
    const assets = await assetsOf(first);
    return photo(assets, 'lr1')?.sourceState === 'available' && assets;
  }, 'the first picture');
  assert.ok(photo(connected, 'lr1')!.thumbnailPath);
  await first.close();
  await plugin.quit();

  // A second run, Lightroom gone: the store is populated, so the picture is drawn from it, offline.
  const second = await createNodeBackend({ userData, book: '', edit: folder, templates });
  t.after(() => second.close());
  const offline = await assetsOf(second);
  const entry = photo(offline, 'lr1')!;
  assert.equal(entry.sourceState, 'offline');
  assert.deepEqual(entry.repairs, ['launch']);
  assert.ok(entry.thumbnailPath, 'a stored preview stands in for the picture');
  assert.equal((await sharp(await readFile(entry.thumbnailPath!)).metadata()).format, 'jpeg');
  assert.equal(entry.sourcePending, undefined, 'nothing is loading: the preview is there');
  assert.ok(entry.aspectRatio! > 1);
});

const cloud = (n: number) => 'AAAA' + String(n).padStart(4, '0') + '-0000-4000-8000-000000000000:001:AbCd' + n;
const local = (n: number) => 'B0B0' + String(n).padStart(4, '0') + '-0000-4000-8000-000000000000/L0/001';

test('Apple Photos pictures are read through the app: denied until access is given, loading while their previews come, then drawn', nightly, async (t) => {
  const { folder, userData } = await bookWith(t, {
    ph1: photosLocator.write({ provider: 'photos', cloud: cloud(1), local: local(1), name: 'IMG_1.HEIC' }),
  });
  // The app's side: the library answers from memory; the image waits until it is let go.
  let release!: () => void;
  const gate = new Promise<void>((resolve) => { release = resolve; });
  const asked: string[] = [];
  let caption: string | undefined;
  const ask = (async (operation: string, params: Record<string, unknown>) => {
    asked.push(operation);
    switch (operation) {
      case 'photosFacts': return { facts: (params.locals as string[]).map((id) => id === local(1)
        ? { width: 4032, height: 3024, created: Date.UTC(2026, 5, 1, 7, 30), offsetMinutes: 120, adjusted: null, base: 'compressed', filename: 'IMG_1.HEIC', ...(caption ? { caption } : {}) } : null) };
      case 'photosLocalIdentifiers': return { identifiers: (params.clouds as string[]).map((id) => id === cloud(1) ? local(1) : null) };
      case 'photosImage': {
        await gate;
        await writeFile(params.file as string, await sharp({ create: { width: 140, height: 105, channels: 3, background: '#b3543a' } }).jpeg().toBuffer());
        return { width: 140, height: 105 };
      }
      case 'photosTrack': return {};
      default: throw new Error('The test app does not answer ' + operation + '.');
    }
  }) as unknown as AskApp;
  const library = appPhotosLibrary({ ask, status: 'notDetermined' });
  const backend = await createNodeBackend({ userData, book: '', edit: folder, templates, photos: library });
  t.after(() => backend.close());

  // Before the question is answered: the state Electron shows, with its repair, and no read of the library.
  const denied = photo(await assetsOf(backend), 'ph1')!;
  assert.equal(denied.sourceState, 'denied');
  assert.match(denied.sourceProblem!, /may not read the Photos library/);
  assert.deepEqual(denied.repairs, ['allow']);
  assert.equal(asked.includes('photosFacts'), false);

  // Access is given: the book reads its Photos pictures again. Their previews are on the way: loading, not unreadable.
  assert.equal(library.statusChanged('authorized'), true);
  backend.photosAccessChanged();
  const loading = await until(async () => {
    const entry = photo(await assetsOf(backend), 'ph1')!;
    return entry.sourcePending === true && entry;
  }, 'the picture loading');
  assert.equal(loading.sourceState, 'unreadable');
  assert.equal(loading.thumbnailPath, null);
  release();
  const drawn = await until(async () => {
    const entry = photo(await assetsOf(backend), 'ph1')!;
    return entry.sourceState === 'available' && entry;
  }, 'the picture');
  assert.ok(drawn.thumbnailPath && await exists(drawn.thumbnailPath), 'drawn from the picture the app wrote');
  assert.equal(drawn.sourcePending, undefined);
  assert.equal(drawn.fileName, 'IMG_1.HEIC');
  assert.ok(asked.includes('photosImage'));
  assert.ok(asked.includes('photosTrack'), 'the app is asked to report changes of the photos the book watches');

  // The app reports a change of the photo in the library (a caption typed in Photos): the book shows it.
  const events = await listen(backend);
  caption = 'Typed in Photos';
  library.changed([local(1)]);
  const changed = await until(async () => {
    const entry = photo(await assetsOf(backend), 'ph1')!;
    return entry.caption === caption && entry;
  }, 'the caption');
  assert.equal(changed.sourceState, 'available');
  assert.ok(events.some((event) => event.kind === 'bookChanged' && 'value' in event.change));
});
