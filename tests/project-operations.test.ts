import assert from 'node:assert/strict';
import { test } from 'node:test';
import { projectOperationsSchema } from '../src/project-operations';

// The form of the operations. What they do is the app's (mac/Sources/BookCore/Commands).

test('strict schemas reject unknown fields, malformed scopes, unsafe IDs, invalid crop values, and oversized batches', () => {
  for (const operation of [
    { op: 'set_title', title: 'Book', unexpected: true },
    { op: 'set_parameter', scope: 'document', spread: 'one', key: 'paper', value: 'white' },
    { op: 'set_parameter', scope: 'box', spread: 'one', key: 'caption', value: true },
    { op: 'move_spread', spread: 'two' },
    { op: 'move_spread', spread: 'constructor', after: null },
    { op: 'move_spread', spread: '$__proto__', after: null },
    { op: 'insert_spread', definition: 'main', boxes: { hero: { photo: 'p1', unexpected: true } } },
    { op: 'insert_page_pair', pages: {} },
    { op: 'set_crop', spread: 'one', box: 'hero', centerX: -.1, centerY: .5, zoom: 1 },
    { op: 'set_crop', spread: 'one', box: 'hero', centerX: .5, centerY: .5, zoom: Infinity },
    { op: 'set_crop', spread: 'one', box: 'hero', centerX: .5, centerY: .5, zoom: 1, rotation: 45 },
    { op: 'set_photo_metadata', photo: 'p1', values: { path: '/outside.jpg' } },
  ]) assert.equal(projectOperationsSchema.safeParse([operation]).success, false, JSON.stringify(operation));
  const title = { op: 'set_title', title: 'Book' };
  assert.equal(projectOperationsSchema.safeParse([]).success, false);
  assert.equal(projectOperationsSchema.safeParse(Array.from({ length: 101 }, () => title)).success, false);
  assert.equal(projectOperationsSchema.safeParse(Array.from({ length: 100 }, () => title)).success, true);
});
