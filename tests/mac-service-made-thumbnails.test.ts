import assert from 'node:assert/strict';
import { mkdtemp, realpath, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { test } from 'node:test';
import { setTimeout as sleep } from 'node:timers/promises';
import { createNodeBackend } from '../mac/service/backend';
import { inPhotoTurn } from '../mac/service/context';
import { copySample } from '../desktop/sample-book.mjs';
import { providePhotosLibrary } from '../desktop/photos-library';
import type { AssetState } from '../src/service-protocol';

providePhotosLibrary(null);

test('the assets are read without waiting for the photo decodes once the thumbnails are made',
  { skip: process.env.IMAGEFLOW_TEST_FULL === '1' ? false : 'runs in the nightly suite' }, async (t) => {
    const work = await realpath(await mkdtemp(join(tmpdir(), 'imageflow-made-thumbnails-')));
    t.after(() => rm(work, { recursive: true, force: true }));
    const folder = join(work, 'Book.imageflow');
    await copySample(resolve('sample/starter'), folder);
    const backend = await createNodeBackend({ userData: join(work, 'user-data'), book: '', edit: folder, templates: {
      info: () => Promise.reject(new Error('This test reads no template.')), defaults: () => Promise.reject(new Error('Nothing here asks for them.')), titles: async () => ({}), close: async () => {},
    } });
    t.after(() => backend.close());
    const assets = async () => (await backend.call('assets', []) as { value: AssetState }).value;
    const first = await assets();
    assert.ok(first.photos.length > 1 && first.photos.every(({ thumbnailPath }) => thumbnailPath), 'every photo has its thumbnail');
    // A decode that takes its time, as those of a preview pass on a cold cache do.
    let done!: () => void;
    const decode = inPhotoTurn(1, () => new Promise<void>((resolve) => { done = resolve; }));
    try {
      const late = new AbortController();
      const waited = sleep(5000, undefined, { signal: late.signal }).catch(() => undefined);
      assert.deepEqual((await Promise.race([assets(), waited]))?.photos, first.photos);
      late.abort();
    } finally {
      done();
      await decode;
    }
  });
