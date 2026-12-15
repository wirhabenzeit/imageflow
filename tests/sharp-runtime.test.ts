import assert from 'node:assert/strict';
import { test } from 'node:test';
import sharp from 'sharp';

test('the main process caps libvips at two threads per image (#486)', async () => {
  // Even on a Mac whose default differs (libvips uses more threads on some builds), importing the shared sharp module
  // sets the cap the app's photo work runs under.
  sharp.concurrency(8);
  assert.equal(sharp.concurrency(), 8);
  const { default: configured, sharpThreads } = await import('../desktop/sharp-runtime');
  assert.equal(sharpThreads, 2);
  assert.equal(configured, sharp);
  assert.equal(sharp.concurrency(), 2);
});
