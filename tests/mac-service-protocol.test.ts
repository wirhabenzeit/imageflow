import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { resolve } from 'node:path';
import { PassThrough } from 'node:stream';
import { test } from 'node:test';
import { createChannel, readLines } from '../mac/service/channel';
import type { ServiceHandlers } from '../mac/service/channel';
import { createSession } from '../mac/service/session';
import type { SessionBackend, SessionEditor } from '../mac/service/session';
import { swiftFor, swiftPath } from '../scripts/service-protocol-swift.mjs';
import { appOperations, envelope, protocolDocument, protocolVersion, serviceEvents, serviceOperations } from '../src/service-protocol';

// The channel between the native app and its document service (src/service-protocol.ts): the schema, the service's end
// of it and what the service does with a request, with a book and an editor that only answer. No window, no browser.

type Message = { kind: string; id?: number; op?: string; event?: string; book?: string; params?: unknown; data?: any;
  result?: any; error?: { message: string } };

const tick = () => new Promise<void>((done) => setImmediate(done));
async function until<T>(find: () => T | undefined): Promise<T> {
  for (let i = 0; i < 1000; i++) {
    const found = find();
    if (found !== undefined) return found;
    await tick();
  }
  throw new Error('Nothing arrived.');
}

/** A book backend that answers from memory and records what it was asked. */
function fakeBook() {
  const asked: string[] = [];
  let listener: Parameters<SessionBackend['setJobListener']>[0];
  const sidebar = { ids: ['.cover', 'one'], movable: [false, true], swappable: [false, false], canUndo: false, canRedo: false };
  const backend = {
    handle: 'book-1', bookFolder: '/nowhere', close: async () => { asked.push('close'); },
    setJobListener: (next: typeof listener) => { listener = next; },
    async call(method: string, [request]: { op?: string; sheet?: number }[] = []) {
      asked.push(method + (request?.op ? ' ' + request.op : ''));
      if (method === 'currentProject') return { value: { id: 'r1', sheets: sidebar.ids, project: { spreads: [{ id: 'one' }] } } };
      if (method === 'sidebar') {
        return { value: { sheet: request.sheet, sidebar, changed: request.op !== 'state', revision: 'r1', affectedSpreadIDs: [],
          history: { canUndo: false, canRedo: false } } };
      }
      if (method === 'assets') return { value: { photos: [], texts: [] } };
      if (method === 'bookInfo') return { value: { title: 'A book', hasCover: true } };
      // A cancelled render reports itself, as the backend's does.
      if (method === 'export' && request.op === 'cancel') listener!({ kind: 'exportDone', token: 't', cancelled: true });
      return { value: { started: true } };
    },
  };
  return { asked, backend: backend as unknown as SessionBackend, report: (event: Parameters<NonNullable<typeof listener>>[0]) => listener!(event) };
}

function fakeEditor(asked: string[]): SessionEditor {
  const note = (what: string) => async () => { asked.push('editor ' + what); };
  return { url: 'http://editor/', cookieName: 'session', origins: { render: 'http://render' }, ready: note('ready'),
    select: note('select'), openSpread: async () => undefined, reload: note('reload'), finish: async () => ({ sheet: 0 }), close: note('close') };
}

/** A session and the app's side of its wire. */
function connect(openBackend?: () => Promise<SessionBackend>) {
  const book = fakeBook();
  const sent: Message[] = [];
  let failed = 0;
  let lastID = 0;
  const session = createSession((line) => { assert.ok(line.endsWith('\n')); sent.push(JSON.parse(line)); }, {
    openBackend: openBackend ?? (async () => book.backend), startEditor: async () => fakeEditor(book.asked),
    openFailed: () => { failed++; },
  });
  const reply = (id: number) => until(() => sent.find((message) => message.kind === 'response' && message.id === id));
  const send = (op: string, params: object = {}, handle: string | null = 'book-1') => {
    const id = ++lastID;
    session.receive(JSON.stringify({ kind: 'request', id, op, ...(handle ? { book: handle } : {}), params }));
    return id;
  };
  const request = (op: string, params?: object, handle?: string | null) => reply(send(op, params, handle));
  const open = async () => {
    await request('hello', { protocolVersion }, null);
    const opened = await request('openBook', {}, null);
    assert.equal(opened.error, undefined);
    return opened.result;
  };
  return { ...book, session, sent, send, reply, request, open, failures: () => failed };
}

test('the generated Swift is up to date with the schema', async () => {
  assert.equal(await readFile(resolve(swiftPath), 'utf8'), swiftFor(protocolDocument()),
    'run `npm run generate:protocol` and commit the result');
});

test('messages of every kind survive a round trip through the schema', () => {
  for (const message of [
    { kind: 'request', id: 1, op: 'openSheet', book: 'b', params: { sheet: 0 } },
    { kind: 'response', id: 1, result: { sheet: 0 } },
    { kind: 'response', id: 1, error: { message: 'Invalid spread' } },
    { kind: 'event', event: 'exportProgress', book: 'b', data: { text: 'Rendering…' } },
    { kind: 'cancel', id: 1 },
  ]) assert.deepEqual(envelope.parse(JSON.parse(JSON.stringify(message))), message);
  assert.equal(envelope.safeParse({ kind: 'request', id: 0, op: 'openSheet', params: {} }).success, false);
  assert.equal(envelope.safeParse({ kind: 'cancel', id: 1, sheet: 2 }).success, false);
  const inspector = { spreadId: 'one', page: null, title: 'Spread settings', readOnly: false, familyChoices: [],
    sections: [{ title: null, description: null, when: { paper: ['white', 1, true, null] }, fields: [] }], values: { paper: null },
    contents: [{ id: 'set', kind: 'photoSet', label: 'Set', value: '1', page: 'left',
      items: [{ id: 'a', kind: 'photo', label: 'Photo', value: 'Empty', page: null }] }] };
  const reply = { sheet: 1, inspector, revision: 'r1' };
  assert.deepEqual(serviceOperations.getInspector.result.parse(JSON.parse(JSON.stringify(reply))), reply);
  assert.equal(serviceOperations.setParameter.params.safeParse({ sheet: 0, key: 'paper', value: null }).success, true);
  assert.equal(serviceOperations.openSheet.params.safeParse({ sheet: 0, extra: true }).success, false);
  assert.equal(serviceEvents.exportProgress.safeParse({}).success, false);
  assert.equal(appOperations.ping.params.safeParse({ message: 'hi' }).success, true);
});

test('a peer of another protocol version is refused, and nothing is answered before the two agree', async () => {
  const app = connect();
  assert.match((await app.request('openBook', {}, null)).error!.message, /before a hello/);
  assert.match((await app.request('hello', { protocolVersion: protocolVersion + 1 }, null)).error!.message,
    /do not match: the app speaks protocol version/);
  assert.match((await app.request('openBook', {}, null)).error!.message, /before a hello/);
  assert.deepEqual(app.asked, []);
  assert.deepEqual((await app.request('hello', { protocolVersion }, null)).result, { protocolVersion });
  const opened = (await app.request('openBook', {}, null)).result;
  assert.equal(opened.book, 'book-1');
  assert.equal(opened.info.title, 'A book');
  assert.deepEqual(opened.previews, ['http://render/render/r1?view=sheet&spread=.cover', 'http://render/render/r1?view=sheet&spread=one']);
});

test('a request for another book, or for none, does not act on the open one', async () => {
  const app = connect();
  await app.open();
  const before = app.asked.length;
  for (const operation of ['openSheet', 'finishSheet', 'deleteSpread']) {
    const params = operation === 'deleteSpread' ? { sheet: 1, spread: 'one' } : { sheet: 1 };
    assert.match((await app.request(operation, params, 'book-2')).error!.message, /does not have this book open/);
    assert.match((await app.request(operation, params, null)).error!.message, /names no book/);
  }
  assert.match((await app.request('exportBook', {}, 'book-2')).error!.message, /does not have this book open/);
  assert.equal(app.asked.length, before);
  assert.deepEqual((await app.request('openSheet', { sheet: 1 })).result, { sheet: 1 });
});

test('requests in flight are answered each under its own ID, as they finish', async () => {
  const app = connect();
  await app.open();
  const exporting = app.send('exportBook', { surface: 'content' });
  const sheet = app.send('openSheet', { sheet: 1 });
  const assets = app.send('getAssets');
  assert.equal((await app.reply(assets)).result.revision, 'r1');
  assert.equal((await app.reply(sheet)).result.sheet, 1);
  assert.equal(app.sent.some((message) => message.id === exporting), false);
  assert.match((await app.request('exportBook')).error!.message, /already running/);
  app.report({ kind: 'progress', text: 'Rendering spreads…', done: 1, total: 2, cancel: true });
  app.report({ kind: 'exportDone', token: 't', path: '/staged.pdf', warnings: [], errors: [] });
  assert.deepEqual((await app.reply(exporting)).result, { token: 't', path: '/staged.pdf', warnings: [], errors: [] });
  assert.deepEqual(app.sent.find((message) => message.kind === 'event'),
    { kind: 'event', event: 'exportProgress', book: 'book-1', data: { text: 'Rendering spreads…', done: 1, total: 2, cancel: true } });
});

test('cancel stops the export it names, and does nothing for an unknown or finished request', async () => {
  const app = connect();
  await app.open();
  const exporting = app.send('exportBook');
  await until(() => app.asked.includes('export render') || undefined);
  app.session.receive(JSON.stringify({ kind: 'cancel', id: 999 }));
  await tick();
  assert.equal(app.asked.includes('export cancel'), false);
  app.session.receive(JSON.stringify({ kind: 'cancel', id: exporting }));
  assert.deepEqual((await app.reply(exporting)).result, { cancelled: true });
  const count = app.sent.length;
  app.session.receive(JSON.stringify({ kind: 'cancel', id: exporting }));
  await tick();
  assert.equal(app.sent.length, count);
  // Cancelled before its turn came: nothing is rendered.
  const renders = () => app.asked.filter((call) => call === 'export render').length;
  app.send('openSheet', { sheet: 1 });
  const early = app.send('exportBook');
  app.session.receive(JSON.stringify({ kind: 'cancel', id: early }));
  assert.deepEqual((await app.reply(early)).result, { cancelled: true });
  assert.equal(renders(), 1);
});

test('the end of the app’s input cancels a running export', async () => {
  const app = connect();
  await app.open();
  app.send('exportBook');
  await until(() => app.asked.includes('export render') || undefined);
  app.session.disconnect();
  await until(() => app.asked.includes('export cancel') || undefined);
  await app.session.close();
  assert.ok(app.asked.includes('editor close'));
});

test('a line that cannot be read fails its own request and no other', async () => {
  const app = connect();
  await app.open();
  const waiting = app.send('exportBook');
  await until(() => app.asked.includes('export render') || undefined);
  const count = app.sent.length;
  const log = console.error;
  console.error = () => {};
  try {
    for (const line of ['not JSON', '[1,2]', 'null', '{"kind":"request","op":"openSheet","params":{}}',
      JSON.stringify({ kind: 'request', id: waiting, op: 5 })]) app.session.receive(line);
  } finally {
    console.error = log;
  }
  await tick();
  assert.equal(app.sent.length, count, 'a line without a usable ID, or with one in flight, is dropped');
  app.session.receive(JSON.stringify({ kind: 'request', id: 50, op: 5 }));
  assert.match((await app.reply(50)).error!.message, /does not match the protocol/);
  assert.match((await app.request('openSheet', { sheet: 'one' })).error!.message, /Invalid openSheet request: sheet/);
  assert.match((await app.request('dance')).error!.message, /Unknown operation/);
  assert.match((await app.request('openSheet', { sheet: 9 })).error!.message, /Invalid spread/);
  app.report({ kind: 'exportDone', token: 't', error: 'No space.' });
  assert.equal((await app.reply(waiting)).error!.message, 'No space.');
});

test('a reply or an event that does not match its schema is not sent', async () => {
  const sent: Message[] = [];
  const logged: string[] = [];
  const channel = createChannel((line) => sent.push(JSON.parse(line)), {
    openSheet: async ({ sheet }: { sheet: number }) => (sheet ? { sheet } : { sheet: 'none' }),
  } as unknown as ServiceHandlers, (message) => logged.push(message));
  for (const [id, sheet] of [[1, 0], [2, 1]]) {
    channel.receive(JSON.stringify({ kind: 'request', id, op: 'openSheet', book: 'b', params: { sheet } }));
  }
  const bad = await until(() => sent.find((message) => message.id === 1));
  assert.match(bad.error!.message, /does not match the protocol \(openSheet\)/);
  assert.deepEqual((await until(() => sent.find((message) => message.id === 2))).result, { sheet: 1 });
  channel.event('exportProgress', 'b', {} as never);
  assert.equal(sent.length, 2);
  assert.equal(logged.length, 2);
});

test('the service asks the app and awaits its answer', async () => {
  const sent: Message[] = [];
  const channel = createChannel((line) => sent.push(JSON.parse(line)), {} as ServiceHandlers, () => {});
  const answer = (id: number, rest: object) => channel.receive(JSON.stringify({ kind: 'response', id, ...rest }));
  const first = channel.request('ping', { message: 'one' });
  const second = channel.request('ping', { message: 'two' });
  assert.deepEqual(sent, [
    { kind: 'request', id: 1, op: 'ping', params: { message: 'one' } },
    { kind: 'request', id: 2, op: 'ping', params: { message: 'two' } },
  ]);
  answer(2, { result: { message: 'two' } });
  answer(1, { result: { message: 'one' } });
  assert.deepEqual(await Promise.all([first, second]), [{ message: 'one' }, { message: 'two' }]);
  const refused = channel.request('ping', { message: 'no' });
  answer(3, { error: { message: 'The app cannot.' } });
  await assert.rejects(refused, /The app cannot/);
  const wrong = channel.request('ping', { message: 'wrong' });
  answer(4, { result: { message: 4 } });
  await assert.rejects(wrong, /does not match the protocol/);
  const controller = new AbortController();
  const stopped = channel.request('ping', { message: 'stop' }, { signal: controller.signal });
  controller.abort();
  assert.deepEqual(sent.at(-1), { kind: 'cancel', id: 5 });
  answer(5, { error: { message: 'Cancelled.' } });
  await assert.rejects(stopped, /Cancelled/);
  const left = channel.request('ping', { message: 'gone' });
  channel.close();
  await assert.rejects(left, /closed the channel/);
});

test('a change of the book from outside is told after the reply that names the book', async () => {
  let report: ((change: object) => void) | undefined;
  const book = fakeBook();
  const listen = book.backend.setJobListener;
  book.backend.setJobListener = (listener) => {
    listen(listener);
    report = (change) => listener!({ kind: 'bookChanged', change: change as never });
    // Seen while the book is still opening.
    report({ building: true });
  };
  const app = connect(async () => book.backend);
  await app.open();
  await until(() => app.sent.find((message) => message.kind === 'event'));
  assert.deepEqual(app.sent.map((message) => message.kind), ['response', 'response', 'event']);
  report!({ error: 'project.json does not load.' });
  const event = await until(() => app.sent.find((message) => message.data?.error));
  assert.deepEqual([event.event, event.book], ['bookChanged', 'book-1']);
});

test('what is queued behind a request reaches the app after that request’s reply', async () => {
  const app = connect();
  await app.open();
  const before = app.sent.length;
  const sheet = app.send('openSheet', { sheet: 1 });
  // A change seen while the request is worked on waits its turn behind it.
  app.report({ kind: 'bookChanged', change: { building: true } as never });
  await until(() => app.sent.slice(before).find((message) => message.kind === 'event'));
  assert.deepEqual(app.sent.slice(before).map((message) => message.kind === 'response' ? message.id : message.event), [sheet, 'bookChanged']);
});

test('a book that cannot be opened answers why and ends the service', async () => {
  const app = connect(async () => { throw new Error('The book is already open elsewhere.'); });
  const log = console.error;
  console.error = () => {};
  try {
    await app.request('hello', { protocolVersion }, null);
    assert.equal((await app.request('openBook', {}, null)).error!.message, 'The book is already open elsewhere.');
  } finally {
    console.error = log;
  }
  assert.equal(app.failures(), 1);
  assert.match((await app.request('openSheet', { sheet: 0 })).error!.message, /No book is open/);
});

test('only a newline ends a line', async () => {
  const stream = new PassThrough();
  const lines: string[] = [];
  const ended = readLines(stream, (line) => lines.push(line));
  const message = JSON.stringify({ title: 'one\u2028two\u2029three — ü' });
  const bytes = Buffer.from(message + '\n{"b":2}\n{"c"');
  // Chunks that cut a character and a line in two.
  for (let start = 0; start < bytes.length; start += 3) stream.write(bytes.subarray(start, start + 3));
  stream.end(':3}');
  await ended;
  assert.deepEqual(lines, [message, '{"b":2}', '{"c":3}']);
});
