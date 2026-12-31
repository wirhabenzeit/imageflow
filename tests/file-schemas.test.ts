import assert from 'node:assert/strict';
import { test } from 'node:test';
import { assetsMetaSchema } from '../src/asset-facts';
import { mirrorKey } from '../src/mirror';

test('assets-meta.json needs version 1 and complete facts', () => {
  const fact = { digest: 'a'.repeat(64), width: 40, height: 30, verified: '2026-12-01T10:00:00.000Z' };
  assert.ok(assetsMetaSchema.safeParse({ version: 1, assets: { a: fact } }).success);
  assert.equal(assetsMetaSchema.safeParse({ version: 2, assets: {} }).success, false);
  assert.equal(assetsMetaSchema.safeParse({ version: 1, assets: { a: { ...fact, width: 0 } } }).success, false);
  assert.equal(assetsMetaSchema.safeParse({ version: 1, assets: { a: { ...fact, digest: 'short' } } }).success, false);
});

test('a snapshot names only sources that have a mirror file: the key of an ID that is no file name is refused', () => {
  assert.ok(mirrorKey.test('markdown:tx-1.a') && mirrorKey.test('file:a'));
  assert.ok(!mirrorKey.test('markdown:a.') && !mirrorKey.test('photo:a') && !mirrorKey.test('file:' + 'a'.repeat(129)));
});
