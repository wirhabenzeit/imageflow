import assert from 'node:assert/strict';
import { readFile, readdir } from 'node:fs/promises';
import { resolve } from 'node:path';
import { test } from 'node:test';

// The compatibility books (tests/compat/README.md). That the app opens them, compiles their templates and leaves them as they are is tested in mac/Tests.
const books = resolve('tests/compat/books');
const names = await readdir(books);

test('there is a compatibility book for every built-in starter', async () => {
  const starters = JSON.parse(await readFile(resolve('sample/starters.json'), 'utf8')) as { folder: string }[];
  assert.deepEqual([...names].sort(), starters.map(({ folder }) => folder).sort());
  // What the last Electron release made of each.
  const expected = JSON.parse(await readFile(resolve('tests/compat/expected.json'), 'utf8')) as Record<string, unknown>;
  assert.deepEqual(Object.keys(expected).sort(), [...names].sort());
});
