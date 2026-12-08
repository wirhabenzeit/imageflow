import assert from 'node:assert/strict';
import test from 'node:test';
import type { CommitHeader } from '../src/sync-snapshot';
import { mergeBookCache } from '../viewer/sync-cache';

const book = '64a5733a-b6f9-4a2b-906d-b6431114a8ee';
const commit = (id: string, parents: string[], createdAt: string, stateDigest: string): CommitHeader => ({
  version: 2, commitId: id, bookId: book, parents, bookStateRevision: 'a'.repeat(64),
  createdAt, title: 'Book', stateDigest,
});

test('sync cache holds the change token on transient fetch misses and advances once complete', () => {
  const c1 = commit('11111111-1111-4111-8111-111111111111', [], '2026-12-07T10:00:00.000Z', '1'.repeat(64));
  const c2 = commit('22222222-2222-4222-8222-222222222222', [c1.commitId], '2026-12-08T10:00:00.000Z', '2'.repeat(64));
  const initial = mergeBookCache(
    undefined,
    { changed: ['snapshots/c1.json', 'content/a'], deleted: [], token: 'tok-1' },
    new Map([['snapshots/c1.json', c1]]),
    true,
  );
  assert.equal(initial.cache?.token, 'tok-1');
  assert.deepEqual(initial.tips.map((t) => t.commitId), [c1.commitId]);

  // If c2 was missing from the fetch or threw a transient error, keep tok-1 so the next refresh retries it.
  const missed = mergeBookCache(
    initial.cache,
    { changed: ['snapshots/c2.json'], deleted: [], token: 'tok-2' },
    new Map(),
    false,
  );
  assert.equal(missed.cache?.token, 'tok-1');
  assert.deepEqual(missed.tips.map((t) => t.commitId), [c1.commitId]);

  // Once c2 arrives cleanly, the token advances to tok-2 and tips moves to c2.
  const updated = mergeBookCache(
    missed.cache,
    { changed: ['snapshots/c2.json'], deleted: [], token: 'tok-2' },
    new Map([['snapshots/c2.json', c2]]),
    true,
  );
  assert.equal(updated.cache?.token, 'tok-2');
  assert.deepEqual(updated.tips.map((t) => t.commitId), [c2.commitId]);
});

test('unreadable schema commits still allow the token to advance and deleted commits are removed', () => {
  const c1 = commit('11111111-1111-4111-8111-111111111111', [], '2026-12-07T10:00:00.000Z', '1'.repeat(64));
  const initial = mergeBookCache(
    undefined,
    { changed: ['snapshots/c1.json'], deleted: [], token: 'tok-1' },
    new Map([['snapshots/c1.json', c1]]),
    true,
  );
  // A commit written by a newer schema is skipped by the caller without marking the feed incomplete.
  const skippedSchema = mergeBookCache(
    initial.cache,
    { changed: ['snapshots/future.json'], deleted: [], token: 'tok-2' },
    new Map(),
    true,
  );
  assert.equal(skippedSchema.cache?.token, 'tok-2');
  assert.deepEqual(skippedSchema.tips.map((t) => t.commitId), [c1.commitId]);

  // Deleting a commit removes it from headers and tips.
  const deleted = mergeBookCache(
    skippedSchema.cache,
    { changed: [], deleted: ['snapshots/c1.json'], token: 'tok-3' },
    new Map(),
    true,
  );
  assert.equal(deleted.cache?.token, 'tok-3');
  assert.deepEqual(deleted.tips, []);
});
