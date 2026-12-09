import assert from 'node:assert/strict';
import { test } from 'node:test';
import { mkdtemp, readFile, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { configureSyncLog, syncLogBook, syncLogEvent, syncLogWritten, syncPhase, syncRetry, timedStore, traced } from '../desktop/sync-log';

const store = timedStore({
  async get(key: string) { return key === 'there' ? new Uint8Array(1) : undefined; },
  async put(key: string) { if (key === 'full') throw Object.assign(new Error('The quota is used up.'), { code: 'quotaExceeded' }); },
});
async function logged(detailed: boolean, run: () => Promise<void>) {
  const folder = await mkdtemp(join(tmpdir(), 'if-sync-log-'));
  configureSyncLog({ folder, detailed });
  try {
    await run();
    // Entries are written in the background; wait for the file rather than for a time a slow machine may overrun.
    await syncLogWritten();
    return (await readFile(join(folder, 'sync.log'), 'utf8')).split('\n').filter(Boolean);
  } finally { configureSyncLog(undefined); await rm(folder, { recursive: true, force: true }); }
}

test('a sync is one line of the sync log: book, outcome, time, operations, waits and phases; betas add a line per operation', async () => {
  const lines = await logged(true, () => traced('sync', undefined, async () => {
    syncLogBook('61fe6cc4-d001-49af-81f8-b99df280acfd');
    await store.get('there');
    syncPhase('local');
    await store.get('gone');
    syncRetry(1.5);
    // A status read inside counts as a phase of the sync, not as an entry of its own.
    await traced('status', undefined, async () => { await store.get('there'); });
    return 'push';
  }, (outcome) => outcome).then(() => {}));
  assert.equal(lines.length, 4);
  assert.match(lines[0], /^\d{4}-\d\d-\d\dT\S+ sync 61fe6cc4 push in \d+\.\d\ds · 3 operations, 1 retry \(1\.50s waiting\) · local \d\.\d\ds, status \d\.\d\ds, end \d\.\d\ds$/);
  assert.match(lines[1], /^ {4}\+ *\d\.\d\ds +\d\.\d\ds  get there$/);
  assert.match(lines[2], /get gone → missing$/);
});

test('a failed run says why; without the detailed log only the line is written, and requests outside a run count nowhere', async () => {
  await store.get('outside');
  const lines = await logged(false, () => traced('originals', 'abc', async () => { await store.put('full'); }).catch(() => {}));
  assert.deepEqual(lines.length, 1);
  assert.match(lines[0], / originals abc failed \(quotaExceeded: The quota is used up\.\) in \d\.\d\ds · 1 operation$/);
});

test('an entry gives back what its run gave, and one with nothing to say and no request is not written', async () => {
  let given: unknown;
  const lines = await logged(true, async () => {
    given = await traced('originals', 'abc', async () => ({ uploaded: 0 }), () => undefined);
    await traced('originals', 'def', async () => { await store.get('there'); }, () => undefined);
  });
  assert.deepEqual(given, { uploaded: 0 });
  assert.equal(lines.length, 2);
  assert.match(lines[0], / originals def done in /);
});

test('a store that declines to store objects together asked nothing, and that is no operation', async () => {
  const declining = timedStore({ async putAllIfAbsent() { return undefined; }, async put() {} });
  const lines = await logged(false, () => traced('sync', 'abc', async () => { await declining.putAllIfAbsent(); await declining.put(); }));
  assert.match(lines[0], / · 1 operation$/);
});

test('syncLogEvent writes a single timestamped event line for pushes and conflict summaries', async () => {
  const lines = await logged(false, async () => {
    syncLogEvent('push-register', 'ok');
    syncLogEvent('diverged', '1 conflict(s): param:s1:zoom', '61fe6cc4-d001-49af-81f8-b99df280acfd');
  });
  assert.equal(lines.length, 2);
  assert.match(lines[0], /^\d{4}-\d\d-\d\dT\S+ push-register - ok$/);
  assert.match(lines[1], /^\d{4}-\d\d-\d\dT\S+ diverged 61fe6cc4 1 conflict\(s\): param:s1:zoom$/);
});
