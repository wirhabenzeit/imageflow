import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
// @ts-expect-error a script without types
import { appArguments } from '../mac/run-arguments.mjs';

const run = { work: '/work', root: '/root', webkit: false, swiftDocument: true, node: '/node' };
const value = (list: string[], flag: string) => list.includes(flag) ? list[list.indexOf(flag) + 1] : undefined;

test('a run of the native app uses the settings of the user only to edit a book in place', () => {
  const copy = appArguments(run) as string[];
  assert.equal(value(copy, '--settings'), '/work/settings');
  // Otherwise the app would not see which books ImageFlow 1.0 has open.
  assert.ok(!copy.includes('--user-data'));
  const edited = appArguments({ ...run, editPath: '/books/Trip.imageflow', statePath: '/state' }) as string[];
  assert.ok(!edited.includes('--settings') && !edited.includes('--copies'));
  assert.equal(value(edited, '--state'), '/state');
  const service = appArguments({ ...run, swiftDocument: false }) as string[];
  assert.ok(service.includes('--document-service') && !service.includes('--settings'));
  assert.match(readFileSync('mac/run.mjs', 'utf8'), /= argumentsOfApp\(/);
});
