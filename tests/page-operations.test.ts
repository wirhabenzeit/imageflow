import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
import { editOperation } from '../src/page-protocol';

// What mac/Tests/BookCoreTests/PageOperationTests.swift reads, too.
const samples = JSON.parse(readFileSync('mac/Tests/BookCoreTests/Fixtures/page-operations.json', 'utf8')) as { op: string }[];

test('every operation of a page has a sample, which the schema takes as the app does', () => {
  for (const sample of samples) assert.equal(editOperation.safeParse(sample).error, undefined, JSON.stringify(sample));
  assert.deepEqual([...new Set(samples.map(({ op }) => op))].sort(), editOperation.options.map((option) => option.shape.op.value).sort());
});

test('an operation with a field of another one, or without one of its own, is none', () => {
  assert.equal(editOperation.safeParse({ op: 'clear_box', spread: 'one', box: 'hero', zoom: 2 }).success, false);
  assert.equal(editOperation.safeParse({ op: 'set_crop', spread: 'one', box: 'hero', centerX: 0.5, centerY: 0.5 }).success, false);
});
