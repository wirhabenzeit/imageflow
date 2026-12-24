// The records that the Electron app's iCloud store (desktop/sync-store-cloudkit.ts) writes, over its fake of CloudKit (tests/cloudkit-fake.ts).
// CloudKitSyncStoreTests does the same with the Swift store and compares zones, names and fields.
//   node make-cloudkit.mjs             writes cloudkit.json, which is committed; the same each time
// It needs the repository's node_modules.
import { createHash } from 'node:crypto';
import { mkdir, mkdtemp, rm, writeFile } from 'node:fs/promises';
import { dirname, join } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { build } from 'esbuild';

const here = dirname(fileURLToPath(import.meta.url));
const root = join(here, '../../../..');
await mkdir(join(root, '.build'), { recursive: true });
const out = await mkdtemp(join(root, '.build', 'sync-'));
try {
  await build({ stdin: { resolveDir: root, contents: `
    export { CloudKitStore } from './desktop/sync-store-cloudkit';
    export { FakeCloudKit } from './tests/cloudkit-fake';` },
    bundle: true, platform: 'node', format: 'esm', packages: 'external', outfile: join(out, 'app.mjs'), logLevel: 'error' });
  const { CloudKitStore, FakeCloudKit } = await import(pathToFileURL(join(out, 'app.mjs')));

  /** The addon writes `data` or `asset` by what it is given, which the fake does not keep. */
  const fields = new Map();
  class Watched extends FakeCloudKit {
    putIfAbsent(zone, name, value, options) { fields.set(zone + ' ' + name, value.data ? 'data' : 'asset'); return super.putIfAbsent(zone, name, value, options); }
    putAllIfAbsent(zone, records, options) { for (const { name } of records) fields.set(zone + ' ' + name, 'data'); return super.putAllIfAbsent(zone, records, options); }
  }
  const book = '0f8fad5b-d9cb-469f-a165-70867728950e', gone = '7c9e6679-7425-40de-944b-e07fc1f90ae7', limit = CloudKitStore.inlineLimit;
  // Each object is `size` times the letter x.
  const puts = [
    { key: 'remote.json', size: 40, from: 'bytes' },
    { key: `books/${book}/snapshots/6a1f2b3c-4d5e-4f60-8a71-9b2c3d4e5f60.json`, size: 300, from: 'bytes' },
    { key: `books/${book}/content/empty`, size: 0, from: 'bytes' },
    { key: `books/${book}/content/at-the-limit`, size: limit, from: 'bytes' },
    { key: `books/${book}/content/over-the-limit`, size: limit + 1, from: 'bytes' },
    { key: `books/${book}/originals/at-the-limit.jpg`, size: limit, from: 'file' },
    { key: `books/${book}/originals/over-the-limit.jpg`, size: limit + 1, from: 'file' },
    { key: `books/${book}/deleted/nested.json`, size: 2, from: 'bytes' },
    { key: `books/${gone}/content/one`, size: 5, from: 'bytes' },
    { key: `books/${gone}/deleted.json`, size: 90, from: 'bytes' },
    { key: `deleted/${gone}.json`, size: 90, from: 'bytes' },
    { key: 'books/index/content/one', size: 1, from: 'bytes' },
    { key: 'books/a b/content/one', size: 1, from: 'bytes' },
    { key: 'books/-dash/content/one', size: 1, from: 'bytes' },
    { key: 'books/' + 'n'.repeat(64) + '/content/one', size: 1, from: 'bytes' },
    { key: 'books/' + 'n'.repeat(65) + '/content/one', size: 1, from: 'bytes' },
    { key: 'books/loose', size: 1, from: 'bytes' },
    { key: 'templates/operations/travel/1-3d4f201c-b1e9-4bd1-97c1-e849811a39bc.json', size: 12, from: 'bytes' },
  ];
  const batch = [{ key: `books/${book}/content/batch-one`, size: 10 }, { key: `books/${book}/snapshots/batch-two.json`, size: 20 }];
  const deletes = [`books/${gone}/content/one`];
  const cases = [];
  for (const namespace of ['', 'check-1-']) {
    fields.clear();
    const native = new Watched(), store = new CloudKitStore(native, { namespace, backoff: () => 0 });
    for (const { key, size, from } of puts) {
      const bytes = Buffer.alloc(size, 'x'), file = join(out, 'source');
      if (from === 'file') await writeFile(file, bytes);
      await store.putIfAbsent(key, from === 'file' ? { file } : new Uint8Array(bytes));
    }
    await store.putAllIfAbsent(batch.map(({ key, size }) => ({ key, bytes: new Uint8Array(Buffer.alloc(size, 'x')) })));
    await store.delete(deletes);
    const records = [...native.zones].flatMap(([zone, { records }]) => [...records.values()].map(({ name, data, sha256 }) => {
      if (createHash('sha256').update(data).digest('hex') !== sha256) throw new Error('Not its digest: ' + name);
      return { zone, name, size: data.length, sha256, field: fields.get(zone + ' ' + name) };
    }));
    const order = ({ zone, name }) => zone + ' ' + name;
    cases.push({ namespace, zones: [...native.zones.keys()].sort(), records: records.sort((a, b) => (order(a) < order(b) ? -1 : 1)) });
  }
  const refused = [`books/${book}/_hidden`, `books/${book}/content/café`, `books/${book}/content/` + 'n'.repeat(248), 'n'.repeat(256)];
  const { store } = { store: new CloudKitStore(new FakeCloudKit()) };
  for (const key of refused) { let ok = false; try { store.locate(key); ok = true; } catch { /* as it should */ } if (ok) throw new Error('Not refused: ' + key); }
  await writeFile(join(here, 'cloudkit.json'), JSON.stringify({ puts, batch, deletes, cases, refused }, null, 1) + '\n');
} finally { await rm(out, { recursive: true, force: true }); }
