import assert from 'node:assert/strict';
import { mkdir, mkdtemp, readFile, realpath, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';
import sharp from 'sharp';
import { createSession } from '../mac/service/session';
import type { SessionBackend } from '../mac/service/session';
import type { AppPhotosLibrary } from '../mac/service/photos-remote';
import { photosFailure, photosProvider } from '../desktop/providers/photos';
import { providePhotosLibrary } from '../desktop/photos-library';
import type { PhotosLibrary } from '../desktop/photos-library';
import type { AppOperation, AppParams, AppResult } from '../src/service-protocol';
import { appOperations, protocolVersion } from '../src/service-protocol';
import type { PhotosLocator } from '../src/source-locator';

// The Photos library the app reads for the document service (mac/service/photos-remote.ts): the service's end of the
// `photos*` messages, against a stand-in for the app that answers from memory. No PhotoKit, no window, nothing of the
// user's library: the real answers come from the Swift app, which mac/checks/photos.mjs drives with a fake library.

// No addon here: the ImageIO methods are tested with one made up below.
providePhotosLibrary(null);

type Line = { kind: string; id?: number; op?: string; params?: any; event?: string; result?: any; error?: { message: string; code?: string; underlying?: string } };
const tick = () => new Promise<void>((done) => setImmediate(done));
async function until<T>(find: () => T | undefined): Promise<T> {
  for (let i = 0; i < 1000; i++) { const found = find(); if (found !== undefined) return found; await tick(); }
  throw new Error('Nothing arrived.');
}

const cloud = (n: number) => 'AAAA' + String(n).padStart(4, '0') + '-0000-4000-8000-000000000000:001:AbCd' + n;
const local = (n: number) => 'B0B0' + String(n).padStart(4, '0') + '-0000-4000-8000-000000000000/L0/001';

type Handler<K extends AppOperation> = (params: AppParams<K>, signal: AbortSignal, id: number) => AppResult<K> | Promise<AppResult<K>>;
type Handlers = { [K in AppOperation]?: Handler<K> };

/** A document service session, the app's side of its wire, and the library it passes to the backend. */
async function connect(handlers: Handlers, { access = 'authorized' }: { access?: string | null } = {}) {
  const lines: Line[] = [];
  const running = new Map<number, AbortController>();
  let library: AppPhotosLibrary | undefined;
  let accessChanged = 0;
  const sidebar = { ids: ['one'], movable: [false], swappable: [false], canUndo: false, canRedo: false };
  const backend = { handle: 'book-1', bookFolder: '/nowhere', close: async () => {}, setJobListener: () => {},
    async call(method: string) {
      if (method === 'currentProject') return { value: { id: 'r1', sheets: ['one'], project: { spreads: [{ id: 'one' }] } } };
      if (method === 'sidebar') return { value: { sheet: 0, sidebar, changed: false, revision: 'r1', affectedSpreadIDs: [], history: { canUndo: false, canRedo: false } } };
      if (method === 'assets') return { value: { photos: [], texts: [] } };
      if (method === 'bookInfo') return { value: { title: 'A book', hasCover: true } };
      return { value: {} };
    },
    photosAccessChanged: () => { accessChanged++; } } as unknown as SessionBackend;
  const session = createSession((line) => {
    const message = JSON.parse(line) as Line;
    lines.push(message);
    if (message.kind === 'cancel') running.get(message.id!)?.abort();
    if (message.kind !== 'request') return;
    const controller = new AbortController();
    running.set(message.id!, controller);
    void (async () => {
      try {
        const handler = (handlers as Record<string, Handler<AppOperation>>)[message.op!];
        if (!handler) throw new Error('The test app does not answer ' + message.op + '.');
        const result = await handler(message.params, controller.signal, message.id!);
        // What the real app would send is checked against the schema it follows.
        appOperations[message.op as AppOperation].result.parse(result);
        session.receive(JSON.stringify({ kind: 'response', id: message.id, result }));
      } catch (error) {
        const { code, underlying } = error as { code?: string; underlying?: string };
        session.receive(JSON.stringify({ kind: 'response', id: message.id, error: { message: (error as Error).message, ...(code ? { code } : {}), ...(underlying ? { underlying } : {}) } }));
      } finally { running.delete(message.id!); }
    })();
  }, {
    openBackend: async (_app, _trust, photos) => { library = photos; return backend; },
    startEditor: async () => ({ url: 'http://editor/', cookieName: 'session', origins: { render: 'http://render' }, ready: async () => {},
      select: async () => {}, openSpread: async () => undefined, reload: async () => {}, finish: async () => ({ sheet: 0 }), close: () => {} }),
  });
  let last = 0;
  const reply = (id: number) => until(() => lines.find((message) => message.kind === 'response' && message.id === id));
  const request = (op: string, params: object = {}, book?: string) => {
    const id = ++last;
    session.receive(JSON.stringify({ kind: 'request', id, op, ...(book ? { book } : {}), params }));
    return reply(id);
  };
  // The photos library is passed when the book is opened.
  await request('hello', { protocolVersion, ...(access === null ? {} : { photos: access }) });
  await request('openBook');
  return { lines, request, library: () => library, session, accessChanged: () => accessChanged, requests: (op: string) => lines.filter((line) => line.kind === 'request' && line.op === op) };
}

const jpeg = (width: number, height: number) => sharp({ create: { width, height, channels: 3, background: '#b3543a' } }).jpeg().toBuffer();
const sampleFacts = { width: 4032, height: 3024, created: Date.UTC(2026, 5, 1, 7, 30), offsetMinutes: 120, adjusted: null, base: 'compressed' as const, filename: 'IMG_1.HEIC', type: 'public.heic' };

test('the library answers its status from the app\'s hello, and only a hello that names one makes the app the library', async () => {
  const app = await connect({}, { access: 'notDetermined' });
  assert.equal(app.library()!.status(), 'notDetermined');
  const none = await connect({}, { access: null });
  assert.equal(none.library(), undefined, 'without the app\'s access the addon stays what the provider reads');
});

test('a changed status reaches the library and tells the book once, also from another request', async () => {
  const app = await connect({}, { access: 'denied' });
  assert.equal(app.library()!.status(), 'denied');
  assert.deepEqual((await app.request('photosStatus', { status: 'authorized' })).result, {});
  assert.equal(app.library()!.status(), 'authorized');
  assert.equal(app.accessChanged(), 1);
  await app.request('photosStatus', { status: 'authorized' });
  assert.equal(app.accessChanged(), 1, 'the same status is no change');
  assert.match((await app.request('photosStatus', { status: 'someday' })).error!.message, /Invalid photosStatus request/);
});

test('without access nothing is asked of the library: the calls fail with the addon\'s code, which the provider shows as denied', async () => {
  const app = await connect({}, { access: 'denied' });
  const library = app.library()!;
  for (const call of [() => library.facts([local(1)]), () => library.cloudIdentifiers([local(1)]), () => library.localIdentifiers([cloud(1)]),
    () => library.image(local(1), { file: '/nowhere.jpg', full: false, id: 1 })]) {
    const error = await call().then(() => undefined, (failure) => failure);
    assert.equal(error.code, 'ImageFlowPhotos:3311');
    assert.equal(photosFailure(error).state, 'denied');
  }
  library.track([local(1)]);
  await tick();
  assert.deepEqual(app.lines.filter((line) => line.kind === 'request' && line.op!.startsWith('photos')), [], 'the app was asked nothing');
});

test('requestAccess asks the app only while the question is open, once at a time, and keeps its answer', async () => {
  let gate!: () => void;
  const held = new Promise<void>((resolve) => { gate = resolve; });
  const app = await connect({ photosRequestAccess: async () => { await held; return { status: 'authorized' }; } }, { access: 'notDetermined' });
  const library = app.library()!;
  const first = library.requestAccess(), second = library.requestAccess();
  await until(() => app.requests('photosRequestAccess').length || undefined);
  assert.equal(app.requests('photosRequestAccess').length, 1, 'one prompt for both');
  gate();
  assert.deepEqual(await Promise.all([first, second]), ['authorized', 'authorized']);
  assert.equal(library.status(), 'authorized');
  assert.equal(await library.requestAccess(), 'authorized');
  assert.equal(app.requests('photosRequestAccess').length, 1, 'no prompt once it is answered');
  const denied = await connect({}, { access: 'denied' });
  assert.equal(await denied.library()!.requestAccess(), 'denied');
  assert.equal(denied.requests('photosRequestAccess').length, 0, 'macOS asks once; after that only System Settings gives access');
});

test('identifiers and facts are the app\'s answers, in order, with null for what it does not know', async () => {
  const app = await connect({
    photosCloudIdentifiers: ({ locals }) => ({ identifiers: locals.map((id) => id === local(1) ? cloud(1) : null) }),
    photosLocalIdentifiers: ({ clouds }) => ({ identifiers: clouds.map((id) => id === cloud(1) ? local(1) : null) }),
    photosFacts: ({ locals }) => ({ facts: locals.map((id) => id === local(1) ? sampleFacts : null) }),
  });
  const library = app.library()!;
  assert.deepEqual(await library.cloudIdentifiers([local(2), local(1)]), [null, cloud(1)]);
  assert.deepEqual(await library.localIdentifiers([cloud(1), cloud(2)]), [local(1), null]);
  assert.deepEqual(await library.facts([local(1), local(3)]), [sampleFacts, null]);
  // Nothing to ask: nothing is asked.
  assert.deepEqual(await library.facts([]), []);
  assert.equal(app.requests('photosFacts').length, 1);
});

test('an error of the app keeps its code and the network error behind it, so the provider says what the addon\'s errors say', async () => {
  const app = await connect({
    photosFacts: () => { throw Object.assign(new Error('The photo could not be downloaded.'), { code: 'PHPhotosErrorDomain:3169', underlying: 'NSURLErrorDomain:-1009' }); },
    photosCloudIdentifiers: () => { throw Object.assign(new Error('ImageFlow may not read the Photos library.'), { code: 'ImageFlowPhotos:3311' }); },
  });
  const library = app.library()!;
  const offline = await library.facts([local(1)]).then(() => undefined, (error) => error);
  assert.equal(offline.code, 'PHPhotosErrorDomain:3169');
  assert.equal(offline.underlying, 'NSURLErrorDomain:-1009');
  assert.equal(photosFailure(offline).state, 'offline');
  const refused = await library.cloudIdentifiers([local(1)]).then(() => undefined, (error) => error);
  assert.equal(refused.code, 'ImageFlowPhotos:3311');
  assert.equal(photosFailure(refused).state, 'denied');
});

test('an image is written by the app to the file the service names, with its progress, and cancel stops it with the addon\'s code', async () => {
  const work = await realpath(await mkdtemp(join(tmpdir(), 'if-photos-remote-')));
  const gates = new Map<number, () => void>();
  const app = await connect({
    photosImage: async ({ file, full, id, local: photo }, signal) => {
      if (photo === local(9)) {
        // A download that takes a while: it stops when the service cancels it.
        await new Promise<void>((resolve) => { gates.set(id, resolve); signal.addEventListener('abort', () => resolve(), { once: true }); });
        if (signal.aborted) throw Object.assign(new Error('Cancelled.'), { code: 'ImageFlowPhotos:3072' });
      }
      const bytes = await jpeg(full ? 400 : 140, full ? 300 : 105);
      await (await import('node:fs/promises')).writeFile(file, bytes);
      return { width: full ? 400 : 140, height: full ? 300 : 105 };
    },
  });
  try {
    const library = app.library()!;
    const file = join(work, 'one.jpg');
    const progress: number[] = [];
    const done = library.image(local(1), { file, full: false, id: 1 }, (fraction) => progress.push(fraction));
    assert.deepEqual(await done, { width: 140, height: 105 });
    assert.equal((await sharp(await readFile(file)).metadata()).width, 140, 'the picture is the file, not bytes in a message');
    assert.ok(app.lines.every((line) => JSON.stringify(line).length < 2000), 'no message carries a picture');
    // The app's progress goes to the caller of that request.
    const slow = library.image(local(9), { file: join(work, 'slow.jpg'), full: true, id: 2 }, (fraction) => progress.push(fraction));
    await until(() => gates.get(2));
    assert.equal((await app.request('photosProgress', { id: 2, fraction: 0.5 })).error, undefined);
    assert.deepEqual(progress, [0.5]);
    library.cancel(2);
    const cancelled = await slow.then(() => undefined, (error) => error);
    assert.equal(cancelled.code, 'ImageFlowPhotos:3072');
    assert.ok(app.lines.some((line) => line.kind === 'cancel'), 'the app was told to stop');
    // Cancelling what is not running does nothing, and a request that was cancelled before it began is cancelled too.
    library.cancel(77);
    // The request ended, so progress for it is ignored.
    await app.request('photosProgress', { id: 2, fraction: 0.9 });
    assert.deepEqual(progress, [0.5]);
  } finally { await rm(work, { recursive: true, force: true }); }
});

test('the photos to track are numbered, and the app\'s reports of changes reach the listener', async () => {
  const app = await connect({ photosTrack: () => ({}) });
  const library = app.library()!;
  const heard: string[][] = [];
  library.onChanges((locals) => heard.push(locals));
  library.track([local(1)]);
  library.track([local(1), local(2)]);
  await until(() => app.requests('photosTrack').length === 2 || undefined);
  assert.deepEqual(app.requests('photosTrack').map(({ params }) => [params.locals.length, params.generation]), [[1, 1], [2, 2]]);
  await app.request('photosChanged', { locals: [local(2)] });
  await app.request('photosChanged', { locals: ['*'] });
  assert.deepEqual(heard, [[local(2)], ['*']]);
});

test('the ImageIO methods stay on the addon where it loads, and are absent where it does not', async () => {
  const addon = { imageInfo: () => ({ width: 1, height: 2, alpha: false, count: 1 }), decode: async () => ({ width: 1, height: 2 }), status: () => 'unsupported-build' } as unknown as Partial<PhotosLibrary>;
  // `connect` reads the addon from the desktop module, so the library is made directly here.
  const { appPhotosLibrary } = await import('../mac/service/photos-remote');
  const ask = (async () => ({})) as never;
  const withAddon = appPhotosLibrary({ ask, status: 'authorized', base: addon });
  assert.deepEqual(withAddon.imageInfo('/x.heic'), { width: 1, height: 2, alpha: false, count: 1 });
  assert.equal(typeof withAddon.decode, 'function');
  assert.equal(withAddon.rendition, undefined);
  assert.equal(withAddon.status(), 'authorized', 'its status is the app\'s, not the addon\'s');
  const without = appPhotosLibrary({ ask, status: 'authorized' });
  assert.equal(without.imageInfo, undefined);
  assert.equal(without.decode, undefined);
  assert.deepEqual(without.dragged(), { changeCount: 0, items: [] });
  await assert.rejects(without.pick(Buffer.alloc(0)), /picks photos itself/);
});

test('the Apple Photos provider reads a picture through the app, shows no access as denied and goes on once it is given', async () => {
  const work = await realpath(await mkdtemp(join(tmpdir(), 'if-photos-provider-')));
  try {
    const staging = join(work, 'staging');
    await mkdir(staging);
    const app = await connect({
      photosFacts: ({ locals }) => ({ facts: locals.map((id) => id === local(1) ? sampleFacts : null) }),
      photosLocalIdentifiers: ({ clouds }) => ({ identifiers: clouds.map((id) => id === cloud(1) ? local(1) : null) }),
      photosImage: async ({ file }) => { await (await import('node:fs/promises')).writeFile(file, await jpeg(140, 105)); return { width: 140, height: 105 }; },
      photosTrack: () => ({}),
    }, { access: 'notDetermined' });
    const library = app.library()!;
    const provider = photosProvider(library, { repeat: () => () => {} });
    const refs = [{ id: 'a', locator: { provider: 'photos', cloud: cloud(1), local: local(1) } as PhotosLocator }];
    // Before the question is answered the photo says what Electron says of a photo it may not read.
    const [before] = await provider.observe('/book', refs);
    assert.equal(before.state, 'denied');
    assert.deepEqual(provider.repairs('denied'), ['allow']);
    await app.request('photosStatus', { status: 'authorized' });
    const [after] = await provider.observe('/book', refs);
    assert.equal(after.state, 'available');
    const results: unknown[] = [];
    for await (const result of provider.preview!('/book', refs, { staging, signal: new AbortController().signal, rendering: 'fallback' })) results.push(result);
    const [picture] = results as { id: string; file: string }[];
    assert.equal(picture.id, 'a');
    assert.equal((await sharp(await readFile(picture.file)).metadata()).format, 'jpeg');
    // What a book that is restarted into a new service finds: the library is made anew from that hello.
    const again = await connect({}, { access: 'authorized' });
    assert.equal(again.library()!.status(), 'authorized');
  } finally { await rm(work, { recursive: true, force: true }); }
});
