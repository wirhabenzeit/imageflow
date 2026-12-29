import assert from 'node:assert/strict';
import { test } from 'node:test';
import { finishEdits } from '../mac/web/sheet/finishEdits';

const delay = (ms: number) => new Promise((resolve) => setTimeout(resolve, ms));

test('finishEdits waits for every active editor and the actual queue before returning the revision', async () => {
  const events: string[] = [];
  const revision = await finishEdits({
    flush: [
      async () => { events.push('flush-inline'); await delay(30); events.push('flush-inline-done'); },
      async () => { events.push('flush-crop'); await delay(10); events.push('flush-crop-done'); },
    ],
    drain: async () => { events.push('drain'); await delay(25); events.push('drain-done'); },
    takeFailures: () => [],
    committed: () => ({ revision: 'rev-committed', spread: 'spread-b' }),
  });
  assert.deepEqual(revision, { revision: 'rev-committed', spread: 'spread-b' });
  assert.deepEqual(events, ['flush-inline', 'flush-inline-done', 'flush-crop', 'flush-crop-done', 'drain', 'drain-done']);
});

test('finishEdits reports delayed flush and queue failures after still draining the queue', async () => {
  const events: string[] = [];
  await assert.rejects(
    finishEdits({
      flush: [
        async () => { events.push('flush-fails'); await delay(15); throw new Error('Delayed save was rejected.'); },
        async () => { events.push('flush-second'); await delay(5); events.push('flush-second-done'); },
      ],
      drain: async () => { events.push('drain-start'); await delay(20); events.push('drain-done'); },
      takeFailures: () => ['The disk is full.'],
      committed: () => ({ revision: 'rev-before-failure', spread: 'spread-a' }),
    }),
    (error: unknown) => {
      assert.ok(error instanceof Error);
      assert.equal(error.message, 'The disk is full.');
      return true;
    },
  );
  assert.deepEqual(events, ['flush-fails', 'flush-second', 'flush-second-done', 'drain-start', 'drain-done']);
});

test('finishEdits reports a rejected queue save when no editor reported an error itself', async () => {
  await assert.rejects(
    finishEdits({
      flush: [async () => { await delay(5); }],
      drain: async () => { await delay(15); },
      takeFailures: () => ['Could not save the book: permission denied.'],
      committed: () => ({ revision: 'rev-7', spread: 'spread-c' }),
    }),
    (error: unknown) => {
      assert.ok(error instanceof Error);
      assert.equal(error.message, 'Could not save the book: permission denied.');
      return true;
    },
  );
});

test('finishEdits settles the saves a flush waited out (a blur save) before it drains the queue', async () => {
  const events: string[] = [];
  const revision = await finishEdits({
    flush: [async () => {
      events.push('flush-start');
      // The popover's finish: a blur started a save, the flush awaits it before committing the drafts.
      await delay(10).then(() => { events.push('blur-save-settled'); });
      events.push('flush-committed');
    }],
    drain: async () => { events.push('drain'); },
    takeFailures: () => [],
    committed: () => ({ revision: 'rev-3', spread: 'spread-a' }),
  });
  assert.deepEqual(revision, { revision: 'rev-3', spread: 'spread-a' });
  assert.deepEqual(events, ['flush-start', 'blur-save-settled', 'flush-committed', 'drain']);
});

test('finishEdits succeeds without a stale failure once a failed save was retried and committed', async () => {
  // An interactive save that failed and was recovered by a retry is no longer reported: the queue's failure list is
  // emptied by the save that superseded it, so a later finish describes only what still stands.
  const events: string[] = [];
  const revision = await finishEdits({
    flush: [async () => {
      events.push('first-save-failed');
      await delay(10);
      events.push('retry-committed');
    }],
    drain: async () => { events.push('drain'); },
    takeFailures: () => [],
    committed: () => ({ revision: 'rev-4', spread: 'spread-b' }),
  });
  assert.deepEqual(revision, { revision: 'rev-4', spread: 'spread-b' });
  assert.deepEqual(events, ['first-save-failed', 'retry-committed', 'drain']);
});

test('finishEdits reports a retried save whose retry failed as well, with the queue’s own reason', async () => {
  const events: string[] = [];
  await assert.rejects(
    finishEdits({
      flush: [async () => {
        events.push('blur-save-failed');
        await delay(10);
        events.push('retry-failed');
        throw new Error('The edit could not be saved.');
      }],
      drain: async () => { events.push('drain'); },
      takeFailures: () => ['The book is reloading; the change was not saved.'],
      committed: () => ({ revision: 'rev-5', spread: 'spread-a' }),
    }),
    (error: unknown) => {
      assert.ok(error instanceof Error);
      // The queue's reason is the accurate one; the editor component's own message is the fallback.
      assert.equal(error.message, 'The book is reloading; the change was not saved.');
      return true;
    },
  );
  assert.deepEqual(events, ['blur-save-failed', 'retry-failed', 'drain']);
});
