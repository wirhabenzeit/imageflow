import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { resolve } from 'node:path';
import test from 'node:test';
import { pageSwiftFor, pageSwiftPath } from '../scripts/page-protocol-swift.mjs';
import { createPageChannel, encodePageMessage, maxPageMessage, maxPageRequests, pageProtocolVersion, pageRequestTimeoutMs, splitPageMessage,
  type PageChannel, type PageMessageHeader } from '../src/page-channel';
import { appAsks, pageAsks, pageProtocolDocument, reservedKinds } from '../src/page-protocol';

// The page's end of the message channel to the native app (src/page-channel.ts). The app's end has the same tests in
// mac/Tests/CanvasTests/PageChannelTests.swift; mac/Tests/AppTests/PageChannelAndBoxesAppTests.swift runs both together in the app.

type Message = PageMessageHeader & { payload: any };

/** A page's channel with an app that is only its texts. */
function connect({ welcome = true } = {}) {
  const sent: Message[] = [], logged: string[] = [];
  let seq = 0, connection = 0;
  const channel = createPageChannel({
    page: 'p1', log: (message) => logged.push(message),
    post(text) {
      const { header, body } = splitPageMessage(text)!;
      sent.push({ ...header, payload: JSON.parse(body) });
    },
  });
  const app = (header: Partial<PageMessageHeader> & { type: PageMessageHeader['type'] }, payload?: unknown) =>
    channel.receive(encodePageMessage({ page: 'p1', connection, seq: ++seq, ...header }, payload));
  const greet = () => { seq = 0; channel.receive(encodePageMessage({ type: 'welcome', page: 'p1', connection: ++connection, version: pageProtocolVersion })); };
  if (welcome) greet();
  return { channel, sent, logged, app, greet };
}
const codeOf = (promise: Promise<unknown>) => promise.then(() => 'answered', (error) => error.code as string);
const settled = () => new Promise((done) => setImmediate(done));

test('the Swift types of the page channel are the ones the schema generates', async () => {
  assert.equal(await readFile(resolve(pageSwiftPath), 'utf8'), pageSwiftFor(pageProtocolDocument()),
    'run `npm run generate:protocol` and commit the result');
});

test('the kinds kept for the edit path are not implemented, and a request of one is refused as unknown', async () => {
  for (const kind of reservedKinds.app) assert.ok(!(kind in appAsks));
  for (const kind of reservedKinds.page) assert.ok(!(kind in pageAsks));
  const { app, sent } = connect();
  app({ type: 'request', id: 1, kind: 'readBook' }, {});
  await settled();
  assert.deepEqual([sent[0].type, sent[0].id, sent[0].payload.code], ['error', 1, 'unknown-kind']);
});

test('a message is one line of header and a payload that may hold anything', () => {
  const payload = { text: 'line\nbreak \u2028 “quotes” 📷', nothing: null };
  const { header, body } = splitPageMessage(encodePageMessage({ type: 'request', id: 3, kind: 'ping' }, payload))!;
  assert.deepEqual(header, { type: 'request', id: 3, kind: 'ping' });
  assert.deepEqual(JSON.parse(body), payload);
  for (const text of ['', '{}', 'null\nnull', 'not json\n{}', '{"type":1}\n{}']) assert.equal(splitPageMessage(text), undefined);
});

test('the page says it is there, introduces itself with the secret it is handed, and sends nothing else before the app is', async () => {
  const { channel, sent, greet } = connect({ welcome: false });
  channel.announce();
  channel.event('note', { text: 'a' });
  channel.event('note', { text: 'b' });
  const answer = channel.request('ping', { text: 'early' });
  assert.deepEqual(sent.map(({ type }) => type), ['ready']);
  assert.equal(channel.connect('secret'), 'p1');
  assert.deepEqual(sent[1], { type: 'hello', page: 'p1', nonce: 'secret', version: pageProtocolVersion, payload: null });
  assert.equal(sent.length, 2);
  greet();
  // The state as it is now, then what waited.
  assert.deepEqual(sent.slice(2).map(({ type, seq, payload }) => [type, seq, payload.text]), [['event', 1, 'b'], ['request', 2, 'early']]);
  channel.receive(encodePageMessage({ type: 'reply', page: 'p1', connection: 1, seq: 1, id: sent[3].id }, { text: 'late' }));
  assert.deepEqual(await answer, { text: 'late' });
});

test('a page of another version than the app is refused and its requests fail', async () => {
  const { channel } = connect({ welcome: false });
  const early = codeOf(channel.request('ping', { text: '' }));
  channel.receive(encodePageMessage({ type: 'refused', page: 'p1', version: 99 }));
  assert.equal(await early, 'unavailable');
  assert.equal(await codeOf(channel.request('ping', { text: '' })), 'unavailable');
});

test('replies find their requests by ID in any order, once, and an error keeps its code', async () => {
  const { channel, sent, app, logged } = connect();
  const answers = [1, 2, 3].map((n) => channel.request('ping', { text: String(n) }));
  const failed = codeOf(answers[2]);
  const [first, second, third] = sent.map(({ id }) => id!);
  app({ type: 'reply', id: second }, { text: 'two' });
  app({ type: 'error', id: third }, { code: 'busy', message: 'no' });
  app({ type: 'reply', id: first }, { text: 'one' });
  app({ type: 'reply', id: first }, { text: 'again' });
  assert.deepEqual(await Promise.all(answers.slice(0, 2)), [{ text: 'one' }, { text: 'two' }]);
  assert.equal(await failed, 'busy');
  assert.equal(logged.length, 1);
});

test('the page answers each request once: with a reply, or with why there is none', async () => {
  const { channel, sent, app } = connect();
  channel.answer('ping', async ({ text }) => { if (text === 'bad') throw new Error('cannot'); return { text: text + '!' }; });
  app({ type: 'request', id: 1, kind: 'ping' }, { text: 'a' });
  app({ type: 'request', id: 2, kind: 'ping' }, { text: 'bad' });
  channel.receive('{"type":"request","page":"p1","connection":1,"seq":3,"id":3,"kind":"ping"}\nnot json');
  await settled();
  assert.deepEqual(sent.map(({ type, id, payload }) => [type, id, payload.text ?? payload.code]).sort((a, b) => a[1] - b[1]),
    [['reply', 1, 'a!'], ['error', 2, 'failed'], ['error', 3, 'bad-payload']]);
});

test('events: one of a kind is on its way, a newer one replaces the one that waits, and a request does not overtake them', (t) => {
  t.mock.timers.enable({ apis: ['setTimeout'] });
  const { channel, sent, app } = connect();
  for (const text of ['1', '2', '3']) channel.event('note', { text });
  assert.deepEqual(sent.map(({ payload }) => payload.text), ['1']);
  app({ type: 'taken', kind: 'note' });
  assert.deepEqual(sent.map(({ payload }) => payload.text), ['1', '3']);
  channel.event('note', { text: '4' });
  void codeOf(channel.request('ping', { text: 'after' }));
  assert.deepEqual(sent.map(({ type, payload }) => [type, payload.text]).slice(2), [['event', '4'], ['request', 'after']]);
  assert.deepEqual(sent.map(({ seq }) => seq), [1, 2, 3, 4]);
});

test('an event of the app is taken, and acknowledged also when its listener throws', () => {
  const { channel, sent, app } = connect();
  const heard: string[] = [];
  channel.onEvent('note', ({ text }) => { heard.push(text); if (text === 'b') throw new Error('no'); });
  app({ type: 'event', kind: 'note' }, { text: 'a' });
  app({ type: 'event', kind: 'note' }, { text: 'b' });
  assert.deepEqual(heard, ['a', 'b']);
  assert.deepEqual(sent.map(({ type }) => type), ['taken', 'taken']);
});

test('messages for another page, out of order or repeated are dropped', async () => {
  const { channel, sent, app } = connect();
  let asked = 0;
  channel.answer('ping', () => { asked++; return { text: '' }; });
  app({ type: 'request', id: 1, kind: 'ping', page: 'p0' }, { text: '' });
  app({ type: 'request', id: 2, kind: 'ping', seq: 5 }, { text: '' });
  app({ type: 'request', id: 3, kind: 'ping', seq: 5 }, { text: '' });
  app({ type: 'request', id: 4, kind: 'ping', seq: 4 }, { text: '' });
  await settled();
  assert.equal(asked, 1);
  // What came out of its order is not looked at, but its sender hears so.
  assert.deepEqual(sent.map(({ type, id, payload }) => [type, id, payload.code]).sort((a, b) => Number(a[1]) - Number(b[1])),
    [['reply', 2, undefined], ['error', 3, 'refused'], ['error', 4, 'refused']]);
});

test('what is longer than a message may be is not sent: its sender hears of it', async () => {
  const { channel, sent, app } = connect();
  const long = 'x'.repeat(maxPageMessage);
  assert.equal(await codeOf(channel.request('ping', { text: long })), 'too-large');
  assert.throws(() => channel.event('note', { text: long }), { code: 'too-large' });
  assert.equal(sent.length, 0);
  channel.answer('ping', ({ length }) => ({ text: 'x'.repeat(length!) }));
  app({ type: 'request', id: 1, kind: 'ping' }, { text: '', length: maxPageMessage });
  app({ type: 'request', id: 2, kind: 'ping' }, { text: '', length: maxPageMessage - 1024 });
  await settled();
  assert.deepEqual(sent.map(({ type, id, payload }) => [type, id, payload.code]), [['error', 1, 'too-large'], ['reply', 2, undefined]]);
});

test('at most so many requests are in flight on either side', async (t) => {
  t.mock.timers.enable({ apis: ['setTimeout'] });
  const { channel, sent, app } = connect();
  const waiting = Array.from({ length: maxPageRequests }, () => codeOf(channel.request('ping', { text: '' })));
  assert.equal(await codeOf(channel.request('ping', { text: '' })), 'busy');
  app({ type: 'reply', id: sent[0].id }, { text: '' });
  await waiting[0];
  void codeOf(channel.request('ping', { text: 'fits' }));
  assert.equal(sent.at(-1)!.payload.text, 'fits');
  sent.length = 0;
  channel.answer('ping', () => new Promise(() => {}));
  // The app may be beyond its own limit with what a person did, so the page's is twice that.
  for (let id = 1; id <= 2 * maxPageRequests + 1; id++) app({ type: 'request', id, kind: 'ping' }, { text: '' });
  assert.deepEqual(sent.map(({ id, payload }) => [id, payload.code]), [[2 * maxPageRequests + 1, 'busy']]);
});

test('a request with a timeout gives up, and its late answer is dropped', async () => {
  const { channel, sent, app, logged } = connect();
  assert.equal(await codeOf(channel.request('ping', { text: '' }, { timeoutMs: 5 })), 'timeout');
  app({ type: 'reply', id: sent[0].id }, { text: '' });
  assert.equal(logged.length, 1);
});

test('an app that connects anew is told the present states again; what it had been asked fails', async () => {
  const { channel, sent, greet } = connect();
  channel.event('note', { text: 'state' });
  const asked = codeOf(channel.request('ping', { text: '' }));
  sent.length = 0;
  greet();
  assert.equal(await asked, 'unavailable');
  assert.deepEqual(sent.map(({ type, seq, payload }) => [type, seq, payload.text]), [['event', 1, 'state']]);
});

test('a request nobody answers fails after a while without being told to', async (t) => {
  t.mock.timers.enable({ apis: ['setTimeout'] });
  const { channel } = connect();
  const asked = codeOf(channel.request('ping', { text: '' })), early = codeOf(connect({ welcome: false }).channel.request('ping', { text: '' }));
  t.mock.timers.tick(pageRequestTimeoutMs);
  assert.deepEqual([await asked, await early], ['timeout', 'timeout']);
});

test('messages of an earlier connection to the same page are dropped, and what it asked is not answered to the next', async () => {
  const { channel, sent, app, greet } = connect();
  let finish = () => {};
  channel.answer('ping', ({ text }) => text === 'slow' ? new Promise((done) => { finish = () => done({ text: 'slow' }); }) : { text });
  app({ type: 'request', id: 1, kind: 'ping' }, { text: 'slow' });
  greet();
  app({ type: 'request', id: 2, kind: 'ping', connection: 1, seq: 40 }, { text: 'old' });
  app({ type: 'request', id: 1, kind: 'ping', seq: 1 }, { text: 'new' });
  finish();
  await settled();
  assert.deepEqual(sent.map(({ id, connection, payload }) => [id, connection, payload.text]), [[1, 2, 'new']]);
});

test('where there is no app the channel does nothing and throws nothing', () => {
  const channel: PageChannel = createPageChannel({ page: 'p', post() { throw new Error('no app'); }, log() {} });
  channel.announce();
  channel.event('note', { text: '' });
  assert.equal(channel.connected, false);
});
