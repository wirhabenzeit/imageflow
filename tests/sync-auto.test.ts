import assert from 'node:assert/strict';
import { test } from 'node:test';
import { AutomaticRuns, AutoSync, autoSyncTiming, cloudKitPush, SyncInterruptedError, whenUnblocked } from '../desktop/sync-auto';
import type { AutoFailure, AutoLook, AutoSyncHost, AutoSyncTiming } from '../desktop/sync-auto';

// The scheduler of automatic sync (#284) with a host that records what it is asked, and times in milliseconds.
const timing: AutoSyncTiming = { idle: 30, gate: 10, notified: 5, backoff: (failures) => 40 * failures };
const wait = (ms: number) => new Promise((resolve) => setTimeout(resolve, ms));

class Host implements AutoSyncHost {
  calls: string[] = [];
  isAllowed = true;
  blocking: string | undefined;
  looks: (AutoLook | Error)[] = [];
  isEdited = true;
  results: ('deferred' | 'stop' | Error | void)[] = [];
  starts: (Error | void)[] = [];
  uploads: (Error | void)[] = [];
  async allowed() { return this.isAllowed; }
  blocked() { return this.blocking; }
  async start() {
    this.calls.push('start');
    const next = this.starts.shift();
    if (next instanceof Error) throw next;
  }
  async look() {
    this.calls.push('look');
    const next = this.looks.shift() ?? 'none';
    if (next instanceof Error) throw next;
    return next;
  }
  async edited() { return this.isEdited; }
  async sync({ pushOnly, signal }: { pushOnly: boolean; signal: AbortSignal }) {
    this.calls.push(pushOnly ? 'push-only' : 'sync');
    this.signal = signal;
    const next = this.results.shift();
    if (next instanceof Error) throw next;
    return next;
  }
  signal?: AbortSignal;
  failure(error: unknown): AutoFailure {
    const kind = (error as { kind?: AutoFailure }).kind;
    return kind ?? 'retry';
  }
  async refresh() { this.calls.push('refresh'); }
  async upload() {
    this.calls.push('upload');
    const next = this.uploads.shift();
    if (next instanceof Error) throw next;
  }
  active?: (busy: boolean) => void;
}
const failing = (kind?: AutoFailure) => Object.assign(new Error('offline'), kind ? { kind } : {});

test('a focus that finds nothing to do reads the status once and does not sync; one that finds a fast-forward pulls', async (t) => {
  const host = new Host();
  const auto = new AutoSync(host, timing);
  t.after(() => auto.close());
  auto.focused();
  await auto.settled();
  assert.deepEqual(host.calls, ['look']);
  host.looks.push('pull');
  auto.focused();
  await auto.settled();
  assert.deepEqual(host.calls, ['look', 'look', 'sync']);
  // A book that may not sync by itself (stopped, untrusted, excluded, the preference off) is not even looked at.
  host.isAllowed = false;
  auto.focused();
  await auto.settled();
  assert.deepEqual(host.calls, ['look', 'look', 'sync', 'refresh'], 'only the status');
});

test('a pull waits while the book is being edited, without a request, and runs once nothing blocks it; a push goes ahead without changing the book', async (t) => {
  const host = new Host();
  const auto = new AutoSync(host, timing);
  t.after(() => auto.close());
  host.blocking = 'A text of the book is open in its editor.';
  host.looks.push('pull');
  auto.focused();
  await auto.settled();
  assert.deepEqual(host.calls, ['look']);
  assert.equal(auto.state.waitingForGate, true);
  await wait(50);
  assert.deepEqual(host.calls, ['look'], 'still blocked: nothing is asked of the remote');
  // Changes of this Mac go up meanwhile, without a pull.
  host.looks.push('push');
  auto.focused();
  await auto.settled();
  assert.deepEqual(host.calls, ['look', 'look', 'push-only']);
  host.blocking = undefined;
  await wait(30);
  await auto.settled();
  assert.deepEqual(host.calls, ['look', 'look', 'push-only', 'sync'], 'the pull runs once the editor closed, with no second look');
  assert.equal(auto.state.waitingForGate, false);
  // A sync that found it would have to change the book after all waits again.
  host.results.push('deferred');
  host.looks.push('push');
  host.blocking = 'The book is being edited.';
  auto.focused();
  await auto.settled();
  assert.equal(auto.state.waitingForGate, true);
});

test('a save pushes once the book was idle, only when it changed since its last sync, and each save starts the wait again', async (t) => {
  const host = new Host();
  const auto = new AutoSync(host, timing);
  t.after(() => auto.close());
  auto.saved();
  await wait(15);
  auto.saved();
  await wait(20);
  assert.deepEqual(host.calls, [], 'not yet idle');
  await wait(30);
  await auto.settled();
  assert.deepEqual(host.calls, ['sync'], 'one push for both saves, without a look');
  host.isEdited = false;
  auto.saved();
  await wait(50);
  await auto.settled();
  assert.deepEqual(host.calls, ['sync'], 'a revision a pull brought is no edit: no request');
});

test('failures back off from 30 s up to 15 min; every trigger waits, and a network change or Sync Now ends the wait', async (t) => {
  assert.deepEqual([1, 2, 3, 4, 5, 6, 7].map(autoSyncTiming.backoff), [30_000, 60_000, 120_000, 240_000, 480_000, 900_000, 900_000]);
  const host = new Host();
  const auto = new AutoSync(host, timing);
  t.after(() => auto.close());
  host.looks.push(failing(), failing());
  auto.focused();
  await auto.settled();
  assert.equal(auto.state.failures, 1);
  // A focus during the backoff reads only the status, and the look waits for the backoff.
  auto.focused();
  await auto.settled();
  assert.deepEqual(host.calls, ['look', 'refresh']);
  await wait(60);
  await auto.settled();
  assert.deepEqual(host.calls, ['look', 'refresh', 'look'], 'tried again once the backoff ended');
  assert.equal(auto.state.failures, 2);
  // The network changed: what waits runs now.
  host.looks.push('pull');
  auto.networkChanged();
  await auto.settled();
  assert.deepEqual(host.calls, ['look', 'refresh', 'look', 'look', 'sync']);
  assert.equal(auto.state.failures, 0);
  // Sync Now ends a backoff too.
  host.looks.push(failing());
  auto.focused();
  await auto.settled();
  assert.ok(auto.state.backoffUntil > Date.now());
  auto.reset();
  assert.equal(auto.state.backoffUntil, 0);
});

test('a full remote is no failure to back off from and is not tried again by itself; a busy book is tried again soon', async (t) => {
  const host = new Host();
  const auto = new AutoSync(host, timing);
  t.after(() => auto.close());
  host.results.push(failing('full'));
  auto.saved();
  await wait(50);
  await auto.settled();
  await wait(100);
  assert.deepEqual(host.calls, ['sync']);
  assert.equal(auto.state.failures, 0);
  assert.equal(auto.state.wanted, undefined);
  host.results.push(failing('later'));
  auto.saved();
  await wait(70);
  await auto.settled();
  assert.deepEqual(host.calls, ['sync', 'sync', 'sync'], 'the busy book was tried again after a moment, without backoff');
  assert.equal(auto.state.failures, 0);
});

test('a book deleted from sync stops the scheduler until Sync Now, and is no repeating failure', async (t) => {
  const host = new Host();
  const auto = new AutoSync(host, timing);
  t.after(() => auto.close());
  // The status looked normal (a bucket does not see a tombstone over commits pushed after the deletion); the sync refuses.
  host.looks.push('push');
  host.results.push(failing('stop'));
  auto.focused();
  await auto.settled();
  assert.equal(auto.state.stopped, 'removed');
  assert.equal(auto.state.failures, 0);
  auto.focused(); auto.saved(); auto.notified();
  await wait(60);
  await auto.settled();
  assert.deepEqual(host.calls, ['look', 'sync', 'refresh'], 'nothing more is pushed; the focus reads the status');
  // A status that says so stops it as well.
  auto.reset();
  host.looks.push('stop');
  auto.focused();
  await auto.settled();
  assert.equal(auto.state.stopped, 'removed');
});

test('the first sync at open is tried again with the backoff when the remote cannot be reached', async (t) => {
  const host = new Host();
  const auto = new AutoSync(host, timing);
  t.after(() => auto.close());
  host.starts.push(failing());
  auto.opened();
  await auto.settled();
  assert.deepEqual(host.calls, ['start']);
  await wait(60);
  await auto.settled();
  assert.deepEqual(host.calls, ['start', 'start', 'look'], 'the first sync again, then a look at the remote');
});

test('a failed upload of originals is tried again with a backoff of its own, and closing aborts a sync that runs', async (t) => {
  const host = new Host();
  const auto = new AutoSync(host, timing);
  host.uploads.push(failing());
  auto.uploadFailed();
  await wait(50);
  assert.deepEqual(host.calls, ['upload']);
  assert.equal(auto.state.uploadFailures, 2, 'it failed again and waits longer');
  auto.networkChanged();
  await wait(10);
  assert.deepEqual(host.calls, ['upload', 'upload']);
  assert.equal(auto.state.uploadFailures, 0);
  // A sync that waits for the remote is aborted when the book closes.
  let release = () => {};
  host.sync = async ({ signal }) => { host.calls.push('sync'); host.signal = signal; await new Promise<void>((resolve) => { release = resolve; }); };
  host.looks.push('pull');
  auto.focused();
  await wait(5);
  const closed = auto.close();
  assert.equal(host.signal?.aborted, true);
  release();
  await closed;
  assert.equal(auto.state.stopped, 'closed');
  auto.reset();
  assert.equal(auto.state.stopped, 'closed', 'a closed scheduler stays closed');
  t.after(() => auto.close());
});

test('several pushes from iCloud at once make one look, and only CloudKit’s pushes count', async (t) => {
  const host = new Host();
  const auto = new AutoSync(host, timing);
  t.after(() => auto.close());
  auto.notified(); auto.notified(); auto.notified();
  await wait(20);
  await auto.settled();
  assert.deepEqual(host.calls, ['look']);
  assert.equal(cloudKitPush({ ck: { ce: 2, cid: 'iCloud.ch.wirhabenzeit.imageflow', met: { dbs: 1, sid: 'books' } }, aps: { 'content-available': 1 } }), true);
  assert.equal(cloudKitPush({ aps: { alert: 'Hello' } }), false);
  assert.equal(cloudKitPush(undefined), false);
});

test('Sync automatically is an ordinary preference a window may change, beside the guard that keeps the backend to Settings → Sync', async (t) => {
  const { mkdtemp, rm } = await import('node:fs/promises');
  const { tmpdir } = await import('node:os');
  const { join } = await import('node:path');
  const { SettingsStore } = await import('../desktop/settings');
  const { syncPatchError } = await import('../desktop/sync-settings');
  const folder = await mkdtemp(join(tmpdir(), 'if-auto-settings-'));
  t.after(() => rm(folder, { recursive: true, force: true }));
  const store = new SettingsStore(join(folder, 'settings.json'));
  assert.equal(store.value.syncAutomatically, undefined, 'on unless turned off');
  assert.equal(syncPatchError({ syncAutomatically: false }), undefined);
  assert.equal((await store.update({ syncAutomatically: false })).syncAutomatically, false);
  assert.equal((await store.update({ syncAutomatically: true })).syncAutomatically, undefined);
  await assert.rejects(store.update({ syncAutomatically: 'yes' } as never), /automatic sync/);
  // The guard is unchanged: a window still cannot set a backend or the books to choose with it.
  assert.match(syncPatchError({ syncAutomatically: true, sync: { kind: 'icloud' } })!, /Settings → Sync/);
  assert.match(syncPatchError({ syncAutomatically: true, syncBooksUnchosen: true })!, /Settings → Sync/);
});

test('a focus always ends with a current status: also for a book that does not sync by itself, a stopped scheduler and during a backoff', async (t) => {
  const host = new Host();
  const auto = new AutoSync(host, timing);
  t.after(() => auto.close());
  host.isAllowed = false;
  auto.focused();
  await auto.settled();
  assert.deepEqual(host.calls, ['refresh'], 'the status alone, no look and no sync');
  host.isAllowed = true;
  host.looks.push(failing());
  auto.focused();
  await auto.settled();
  host.calls.length = 0;
  auto.focused();
  await auto.settled();
  assert.deepEqual(host.calls, ['refresh'], 'during the backoff');
  auto.reset();
  await auto.settled();
  host.calls.length = 0;
  host.looks.push('stop');
  auto.focused();
  await auto.settled();
  auto.focused();
  await auto.settled();
  assert.deepEqual(host.calls, ['look', 'refresh'], 'and once it stopped');
});

test('an edit that interrupts an automatic sync is no failure: no backoff and no retry, the save starts the idle wait again', async (t) => {
  const host = new Host();
  const auto = new AutoSync(host, timing);
  t.after(() => auto.close());
  host.results.push(failing('interrupted'));
  auto.saved();
  await wait(50);
  await auto.settled();
  await wait(60);
  assert.deepEqual(host.calls, ['sync']);
  assert.deepEqual([auto.state.failures, auto.state.wanted], [0, undefined]);
});

test('an edit stops an automatic sync that has not begun to apply a pull, and waits for one that has', async () => {
  const runs = new AutomaticRuns();
  // Nothing runs: the edit goes ahead at once.
  assert.equal(await runs.yieldTo(() => true), false);
  // A push holds the book: the edit stops it and waits until it let go.
  let held = true;
  const push = runs.begin();
  const edit = runs.yieldTo(() => held);
  assert.ok(push.run.job.signal.reason instanceof SyncInterruptedError);
  assert.equal(push.mayApply(() => false), false, 'a stopped sync applies nothing');
  let edited = false;
  void edit.then(() => { edited = true; });
  await wait(5);
  assert.equal(edited, false, 'the edit waits while the sync still holds the book');
  held = false;
  push.end();
  assert.equal(await edit, true);
  // A pull that began to be applied is not stopped: it finishes, and the edit waits for it.
  held = true;
  const pull = runs.begin();
  assert.equal(pull.mayApply(() => false), true);
  const waiting = runs.yieldTo(() => held);
  assert.equal(pull.run.job.signal.aborted, false);
  held = false;
  pull.end();
  assert.equal(await waiting, true);
  // An editor opened while the sync read the remote: it does not apply the pull.
  const late = runs.begin();
  assert.equal(late.mayApply(() => true), false);
  late.end();
  // Stopped with the scheduler's signal (the book closes).
  const closing = new AbortController();
  const closed = runs.begin(closing.signal);
  closing.abort(new Error('The book closed.'));
  assert.equal(closed.run.job.signal.aborted, true);
  closed.end();
  assert.equal(runs.current, undefined);
});

test('originals an automatic sync downloaded are placed only once nothing blocks a pull, and not at all when the book closes', async () => {
  let blocked: string | undefined = 'A text of the book is open in its editor.';
  let checks = 0;
  const placing = whenUnblocked(() => { checks++; return blocked; }, () => false, 5);
  let placed: boolean | undefined;
  void placing.then((value) => { placed = value; });
  await wait(30);
  assert.equal(placed, undefined, 'they stay staged while the editor is open');
  assert.ok(checks > 2, 'checked again and again, locally');
  blocked = undefined;
  assert.equal(await placing, true);
  let closing = false;
  const closed = whenUnblocked(() => 'An inline editor is open.', () => closing, 5);
  closing = true;
  assert.equal(await closed, false, 'a closing book places nothing');
});

test('an open book looks at the remote every poll, not while a pull waits or a backoff lasts, and never reads the status of a book that does not sync by itself (API-025)', async (t) => {
  const host = new Host();
  const auto = new AutoSync(host, { ...timing, poll: 25 });
  t.after(() => auto.close());
  assert.equal(auto.state.polling, false, 'polls only once the book opened');
  auto.opened();
  await auto.settled();
  assert.deepEqual(host.calls, ['start', 'look']);
  assert.equal(auto.state.polling, true);
  host.looks.push('pull');
  await wait(35);
  await auto.settled();
  // A poll every 25 ms may look once more before the test reads the calls: only their start is fixed.
  assert.deepEqual(host.calls.slice(0, 4), ['start', 'look', 'look', 'sync'], 'a poll that finds a fast-forward pulls');
  // A pull that waits for the gate is not looked at again meanwhile.
  host.blocking = 'The book is being edited.';
  host.looks.push('pull');
  await wait(30);
  await auto.settled();
  const waiting = host.calls.length;
  assert.equal(auto.state.waitingForGate, true);
  await wait(60);
  assert.equal(host.calls.length, waiting, 'no look while the pull waits');
  host.blocking = undefined;
  await wait(20);
  await auto.settled();
  assert.ok(host.calls.slice(waiting).includes('sync'), 'the waiting pull runs once the gate opens: ' + host.calls.slice(waiting).join(', '));
  // A book that may not sync by itself is neither looked at nor refreshed by a poll.
  host.isAllowed = false;
  const before = host.calls.length;
  await wait(60);
  await auto.settled();
  assert.equal(host.calls.length, before);
  // A failure backs off; polls do not shorten the wait.
  host.isAllowed = true;
  host.looks.push(failing(), failing());
  await wait(30);
  await auto.settled();
  assert.equal(auto.state.failures, 1);
  const failed = host.calls.length;
  auto.close();
  await wait(60);
  assert.equal(host.calls.length, failed, 'a closed book stops polling');
  assert.equal(auto.state.polling, false);
});

test('the shipped timing pushes edits after a short idle wait and polls faster in the foreground', () => {
  assert.equal(autoSyncTiming.idle, 8_000);
  assert.equal(autoSyncTiming.poll, 60_000);
  assert.equal(autoSyncTiming.foregroundPoll, 15_000);
  assert.equal(autoSyncTiming.soon, 1_500);
});

test('setFocused switches between foregroundPoll and background poll intervals', async (t) => {
  const host = new Host();
  const auto = new AutoSync(host, { ...timing, poll: 200, foregroundPoll: 20 });
  t.after(() => auto.close());
  auto.opened();
  await auto.settled();
  host.calls.length = 0;
  // Unfocused: should not poll within 60ms (poll is 200ms).
  await wait(60);
  assert.deepEqual(host.calls, [], 'unfocused book uses background poll interval');
  // Focused: switches to foregroundPoll (20ms) and polls within 60ms.
  auto.setFocused(true);
  await wait(60);
  await auto.settled();
  assert.ok(host.calls.some((call) => call === 'look'), 'focused book uses faster foregroundPoll interval');
  // Blurred again: returns to background poll (200ms).
  auto.setFocused(false);
  host.calls.length = 0;
  await wait(60);
  assert.deepEqual(host.calls, [], 'blurred book returns to background poll interval');
});

test('savedSoon pushes after the short coalesce delay and active tracks pending/running sync work', async (t) => {
  const host = new Host();
  const activeStates: boolean[] = [];
  host.active = (busy) => activeStates.push(busy);
  const auto = new AutoSync(host, { ...timing, idle: 150, soon: 15 });
  t.after(() => auto.close());
  auto.saved();
  assert.deepEqual(activeStates, [true], 'pending idle timer marks scheduler active');
  auto.savedSoon();
  await wait(35);
  await auto.settled();
  assert.deepEqual(host.calls, ['sync'], 'pushed after the short programmatic delay, not the 150 ms idle wait');
  assert.deepEqual(activeStates, [true, false], 'idle again once the push settles');
});

test('resumed clears backoff, retries uploads and looks at the remote immediately', async (t) => {
  const host = new Host();
  const auto = new AutoSync(host, timing);
  t.after(() => auto.close());
  host.looks.push('pull');
  auto.resumed();
  await auto.settled();
  assert.deepEqual(host.calls, ['look', 'sync']);
  // Also clears backoff and retries failed uploads on wake.
  host.calls.length = 0;
  host.looks.push(failing());
  auto.focused();
  await auto.settled();
  assert.equal(auto.state.failures, 1);
  host.uploads.push(undefined);
  auto.uploadFailed();
  host.calls.length = 0;
  host.looks.push('none');
  auto.resumed();
  await wait(15);
  await auto.settled();
  assert.equal(auto.state.failures, 0);
  assert.equal(auto.state.uploadFailures, 0);
  assert.ok(host.calls.includes('look'));
  assert.ok(host.calls.includes('upload'));
});
