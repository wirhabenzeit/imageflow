// An edit of the native app's page whose answer does not come (#787): the page does not know whether the book has it, says so for as long as that is so, and
// finds out by asking again under the same operation id. Page channel, edits and queue are the page's own (src/page-channel.ts, mac/web/sheet); the app is a book
// that does an operation id once, as `PageEditLog` of mac/Sources/OpenBook does (mac/Tests/OpenBookTests, mac/Tests/AppTests/PageEditSettlementAppTests.swift).
import assert from 'node:assert/strict';
import { test } from 'node:test';
import type { SheetEdit } from '../mac/web/sheet/actions';
import { createEditQueue } from '../mac/web/sheet/edits';
import { createHostEdits } from '../mac/web/sheet/hostEdits';
import { createSheetLifecycle } from '../mac/web/sheet/lifecycle';
import type { LifecycleView } from '../mac/web/sheet/lifecycle';
import type { ProjectSummary } from '../src/book-summary';
import { createPageChannel, encodePageMessage, isOutcomeUnknown, PageChannelError, pageProtocolVersion, splitPageMessage } from '../src/page-channel';
import { appAsks, pageEvents } from '../src/page-protocol';

type Answer = { outcome: string; label?: string; code?: string; message?: string };
/** What becomes of a request on its way: `lost` never comes to the app; of one that is `unanswered` the reply is lost, and of one that is `late` it is kept back. */
type Way = 'answered' | 'lost' | 'unanswered' | 'late';
const sleep = (ms: number) => new Promise((resolve) => setTimeout(resolve, ms));

function page({ retryMs = 60_000 } = {}) {
  /** The steps of Undo, and the revision after them. */
  const steps: string[] = [], notices: string[] = [], asked: { kind: string; params: any }[] = [], pending: { active: boolean; unconfirmed?: string }[] = [], late: (() => void)[] = [];
  const known = new Map<string, { params: string; answer: Answer }>(), refusals = new Map<string, Answer>();
  let way: (label: string) => Way = () => 'answered', seq = 0, connection = 0, newest = 0;
  /** As `PageEditLog.reply`. */
  function carryOut({ operationId, answerOnly, ...params }: any): Answer {
    const before = known.get(operationId);
    if (before) return answerOnly || before.params === JSON.stringify(params) ? before.answer : { outcome: 'refused', code: 'OPERATION_ID_REUSED', message: 'Another edit.' };
    // The app takes the edits of a page in their order only.
    const number = Number(operationId.split('/')[1]);
    assert.ok(answerOnly || number > newest);
    newest = Math.max(newest, number);
    const answer = answerOnly ? { outcome: 'refused', code: 'NOT_MADE', message: 'It was not made.' } : refusals.get(params.label) ?? { outcome: 'applied', label: params.label };
    if (answer.outcome === 'applied') steps.push(params.label);
    known.set(operationId, { params: JSON.stringify(params), answer });
    return answer;
  }
  const channel = createPageChannel({ page: 'p', log: () => undefined, post(text) {
    const { header, body } = splitPageMessage(text)!, params = JSON.parse(body);
    if (header.type === 'event' && header.kind === 'pending') {
      assert.equal(pageEvents.pending.safeParse(params).success, true);
      pending.push(params);
    }
    if (header.type === 'event') return app({ type: 'taken', kind: header.kind });
    if (header.type !== 'request') return;
    assert.equal(appAsks[header.kind as 'requestEdit' | 'saveCaption'].params.safeParse(params).success, true);
    asked.push({ kind: header.kind!, params });
    const is = way(params.label), of = connection;
    if (is === 'lost') return;
    const answer = carryOut(params), reply = () => { if (of === connection) app({ type: 'reply', id: header.id }, answer); };
    if (is === 'late') late.push(reply);
    else if (is === 'answered') reply();
  } });
  const app = (header: any, payload?: unknown) => queueMicrotask(() => channel.receive(encodePageMessage({ page: 'p', connection, seq: ++seq, ...header }, payload)));
  const connect = () => { seq = 0; channel.receive(encodePageMessage({ type: 'welcome', page: 'p', connection: ++connection, version: pageProtocolVersion })); };
  connect();
  // The page waits 30 s for an edit. Here it is as with an app that never answers, in a hundredth of a second.
  const { edits } = createHostEdits({ ...channel, request: (kind: any, params: any) => channel.request(kind, params, { timeoutMs: 10 }) } as typeof channel, async () => null);
  const summary = (id: string) => ({ id, project: { spreads: [] }, followed: { revision: id, order: 1 } }) as unknown as ProjectSummary;
  edits.adopted(summary('r1'));
  const queue = createEditQueue({ edits, channel, hostWindow: { notice: (text, isError) => { notices.push((isError ? 'error ' : 'notice ') + text); } } }, { retryMs });
  const flush: (() => Promise<void>)[] = [];
  const lifecycle = createSheetLifecycle(() => ({ facts: { summary: summary('r1') }, editors: { flush: () => flush.splice(0) } }) as unknown as LifecycleView, queue);
  return { queue, finish: lifecycle.finishEditing, steps, notices, asked, pending, late, refusals, connect, flush, adopt: (id: string) => edits.adopted(summary(id)), go: (next: typeof way) => { way = next; } };
}
const crop = (label: string): SheetEdit => ({ label, operations: [{ op: 'set_crop', spread: 'one', box: 'hero' }], expects: { sheet: 'one', layout: 'photo' } });
const typed = (label: string): SheetEdit => ({ label, operations: [{ op: 'set_parameter', key: 'heading', value: label }], expects: { sheet: 'one', layout: 'photo', values: [{ parameter: 'heading' }] } });
const caption = (text: string): SheetEdit => ({ label: 'Caption updated', caption: { photo: 'dunes', caption: text, before: '', spread: 'one', layout: 'photo', box: 'hero' } });
const unconfirmed = /could not confirm whether the book has the change “Crop”/;

test('an error says whether the work may have been done all the same', () => {
  for (const code of ['timeout', 'unavailable', 'page-gone', 'closed', 'failed', 'bad-payload'] as const) assert.equal(isOutcomeUnknown(new PageChannelError(code, '')), true, code);
  assert.equal(isOutcomeUnknown(new PageChannelError('busy', '', true)), false);
  assert.equal(isOutcomeUnknown(Object.assign(new Error(), { code: 'timeout' })), true);
  for (const code of ['STALE_REVISION', 'PLACE_CHANGED', 'BOOK_CLOSED', 'stale', 'refused', 'invalid', 'read-only', 'closed', undefined]) assert.equal(isOutcomeUnknown(Object.assign(new Error(), { code })), false, code);
  assert.equal(isOutcomeUnknown(undefined), false);
});

test('a finish fails for as long as the app does not say what became of an edit', async () => {
  const { queue, finish, go, notices, pending, steps } = page();
  go(() => 'lost');
  assert.equal(await queue.run(crop('Crop')), false);
  assert.match(notices.at(-1)!, /^error /);
  for (let n = 0; n < 3; n++) await assert.rejects(finish(), unconfirmed);
  assert.deepEqual(pending, [{ active: true }, { active: true, unconfirmed: 'Crop' }, ], 'it is still under way');
  assert.deepEqual(steps, []);
});

test('a refusal is told once, and is in no later finish’s way', async () => {
  const { queue, finish, refusals, notices, pending, asked } = page();
  refusals.set('Crop', { outcome: 'refused', code: 'PLACE_CHANGED', message: 'Another photo is there now.' });
  assert.equal(await queue.run(crop('Crop')), false);
  assert.deepEqual(notices, ['error Another photo is there now.']);
  assert.deepEqual(await finish(), { revision: 'r1' });
  assert.deepEqual([asked.length, pending.at(-1)], [1, { active: false }]);
});

test('an edit whose reply is lost is asked again as it was, and made once', async () => {
  const { queue, finish, go, asked, steps, notices, adopt, pending } = page();
  go(() => 'unanswered');
  assert.equal(await queue.run(crop('Crop')), false);
  // The page has the change by now, and another revision.
  adopt('r2');
  go(() => 'answered');
  assert.deepEqual(await finish(), { revision: 'r1' });
  assert.deepEqual(steps, ['Crop']);
  assert.equal(new Set(asked.map(({ params }) => JSON.stringify(params))).size, 1, 'the same request, with the same id and book');
  assert.match(asked[0].params.operationId, /^[0-9a-f-]{36}\/1$/);
  assert.deepEqual([notices.at(-1), pending.at(-1)], ['notice Crop', { active: false }]);
});

test('where only the first reply is lost, the user hears of nothing', async () => {
  const { queue, go, steps, notices } = page();
  let times = 0;
  go(() => times++ ? 'answered' : 'unanswered');
  assert.equal(await queue.run(crop('Crop')), true);
  assert.deepEqual([steps, notices], [['Crop'], ['notice Crop']]);
});

test('a caption is asked again under its id, and is the one its field shows meanwhile', async () => {
  const { queue, finish, go, steps, asked } = page();
  go(() => 'unanswered');
  await queue.run(caption('A peak'));
  assert.equal(queue.captionUnderWay('dunes'), 'A peak');
  go(() => 'answered');
  await finish();
  assert.equal(queue.captionUnderWay('dunes'), undefined);
  assert.deepEqual([steps, new Set(asked.map(({ kind, params }) => kind + params.operationId)).size], [['Caption updated'], 1]);
});

test('an edit that never came to the app is made when it is asked again', async () => {
  const { queue, finish, go, steps } = page();
  go(() => 'lost');
  await queue.run(crop('Crop'));
  go(() => 'answered');
  await finish();
  await finish();
  assert.deepEqual(steps, ['Crop']);
});

test('one that is refused when it is asked again fails that finish alone', async () => {
  const { queue, finish, go, refusals, steps } = page();
  refusals.set('Crop', { outcome: 'refused', code: 'STALE_REVISION', message: 'The book has changed.' });
  go(() => 'lost');
  await queue.run(crop('Crop'));
  go(() => 'answered');
  await assert.rejects(finish(), /The book has changed/);
  await finish();
  assert.deepEqual(steps, []);
});

test('another edit that is made does not settle it, and is not taken back by it', async () => {
  const { queue, finish, go, steps, asked, pending } = page();
  go((label) => label === 'Crop' ? 'lost' : 'answered');
  await queue.run(crop('Crop'));
  assert.equal(await queue.run(crop('Later crop')), true);
  assert.deepEqual(pending.at(-1), { active: true, unconfirmed: 'Crop' });
  await assert.rejects(finish(), unconfirmed);
  await assert.rejects(finish(), unconfirmed);
  go(() => 'answered');
  // It did not come before the later one, so it is not made over it. The user is told.
  await assert.rejects(finish(), /It was not made/);
  assert.equal(asked.at(-1)!.params.answerOnly, true);
  assert.deepEqual(await finish(), { revision: 'r1' });
  assert.deepEqual(steps, ['Later crop']);
});

test('one that was made before a later edit has its answer, and stays as it is', async () => {
  const { queue, finish, go, steps } = page();
  go((label) => label === 'Crop' ? 'unanswered' : 'answered');
  await queue.run(crop('Crop'));
  await queue.run(crop('Later crop'));
  await assert.rejects(finish(), unconfirmed);
  go(() => 'answered');
  assert.deepEqual(await finish(), { revision: 'r1' });
  assert.deepEqual(steps, ['Crop', 'Later crop']);
});

test('the first answer may come after its time, before or after the one to the second question', async () => {
  const { queue, finish, go, steps, late, pending } = page();
  go(() => 'late');
  assert.equal(await queue.run(crop('Crop')), false);
  assert.equal(late.length, 2);
  late.shift()!();
  await sleep(1);
  await assert.rejects(finish(), unconfirmed);
  const answer = finish();
  await sleep(5);
  late.pop()!();
  late.shift()!();
  await answer;
  assert.deepEqual([steps, pending.at(-1)], [['Crop'], { active: false }]);
});

test('an app that connects anew is asked again', async () => {
  const { queue, go, steps, connect } = page();
  let times = 0;
  go(() => times++ ? 'answered' : 'unanswered');
  const made = queue.run(crop('Crop'));
  await sleep(1);
  connect();
  assert.equal(await made, true);
  assert.deepEqual(steps, ['Crop']);
});

test('the page asks again by itself', async () => {
  const { queue, go, steps, pending, notices } = page({ retryMs: 5 });
  go(() => 'unanswered');
  await queue.run(crop('Crop'));
  const said = notices.length;
  await sleep(60);
  assert.equal(notices.length, said, 'without a word');
  go(() => 'answered');
  for (let n = 0; n < 200 && pending.at(-1)!.active; n++) await sleep(5);
  assert.deepEqual([pending.at(-1), steps, notices.at(-1)], [{ active: false }, ['Crop'], 'notice Crop']);
});

test('an editor that stayed open and saves the same once more has the answer of the first', async () => {
  const { queue, finish, go, steps, flush } = page();
  go(() => 'unanswered');
  await queue.run(typed('Coast'));
  go(() => 'answered');
  const saved: boolean[] = [];
  flush.push(async () => { saved.push(await queue.run(typed('Coast'))); });
  await finish();
  assert.deepEqual([saved, steps], [[true], ['Coast']]);
  // Two turns are two: such an edit does not name what it replaces.
  go(() => 'unanswered');
  await queue.run(crop('Turn'));
  go(() => 'answered');
  await queue.run(crop('Turn'));
  assert.deepEqual(steps, ['Coast', 'Turn', 'Turn']);
});

test('the user can go on without an answer', async () => {
  const { queue, finish, go, asked, pending } = page({ retryMs: 5 });
  go(() => 'lost');
  await queue.run(crop('Crop'));
  await queue.run(caption('A peak'));
  await assert.rejects(finish(), unconfirmed);
  assert.equal(queue.discard(), true);
  assert.deepEqual([pending.at(-1), queue.captionUnderWay('dunes')], [{ active: false }, undefined]);
  await sleep(20);
  const before = asked.length;
  assert.deepEqual(await finish(), { revision: 'r1' });
  await sleep(40);
  assert.equal(asked.length, before, 'nothing is asked any more');
});

test('nor waits for the one that is being asked, or for those behind it', async () => {
  const { queue, finish, go, asked } = page();
  go(() => 'lost');
  const edits = [queue.run(crop('Crop')), queue.run(crop('Next'))], finished = finish();
  await sleep(1);
  queue.discard();
  assert.deepEqual(await Promise.all(edits), [false, false]);
  await finished;
  assert.deepEqual(asked.map(({ params }) => params.label), ['Crop']);
});
