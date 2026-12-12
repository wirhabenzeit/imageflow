import assert from 'node:assert/strict';
import { mkdtemp, mkdir, readFile, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { after, test } from 'node:test';
import { mm, printFormat } from '../src/format';
import type { TemplateInfo } from '../src/desktop';
import { MemoryStore } from '../desktop/sync-store';
import type { SyncStore } from '../desktop/sync-store';
import { CloudKitStore } from '../desktop/sync-store-cloudkit';
import { FolderStore } from '../desktop/sync-store-folder';
import { syncTemplateLibrary, TemplateLibraryRemoteChangedError } from '../desktop/template-library-sync';
import { TemplateLibrarySyncController } from '../desktop/template-library-sync-controller';
import type { SyncConnection } from '../desktop/sync-service';
import { TemplateLibrary } from '../desktop/template-library';
import type { ImportPlan } from '../desktop/template-library';
import { currentTemplateLibraryOperations, encodeTemplateLibraryOperation, NewerTemplateLibrarySyncFormatError,
  readTemplateLibraryOperation, templateLibraryArchivePrefix, templateLibraryOperationKey, templateLibraryOperationsPrefix,
  templateLibrarySyncVersion } from '../src/template-library-sync';
import { FakeCloudKit } from './cloudkit-fake';

const format = printFormat({ label: 'Square', trim: { width: mm(200), height: mm(200) }, bleed: mm(3), safe: mm(10),
  pageCount: { min: 2, max: 20, step: 2 } });
async function validate(folder: string): Promise<TemplateInfo> {
  const source = await readFile(join(folder, 'index.tsx'), 'utf8');
  const field = (name: string) => new RegExp(name + ": '([^']*)'").exec(source)?.[1];
  return { id: field('id'), version: field('version')!, label: field('label'),
    parameters: {}, format, formatId: 'default', formats: {},
    spreads: { story: { label: 'Story', span: 'spread', parameters: {}, boxes: {}, elements: {} } },
    openingSpreads: [{ layout: 'story', params: {} }] };
}
async function template(root: string, name: string, id: string, version: string, extra = '') {
  const folder = join(root, name);
  await mkdir(join(folder, 'fonts'), { recursive: true });
  await writeFile(join(folder, 'index.tsx'), `export default { id: '${id}', version: '${version}', label: '${id}' }; // ${extra}`);
  await writeFile(join(folder, 'fonts', 'a.woff2'), 'font ' + extra);
  return folder;
}
const yes = async () => true;
// The controller unrefs its timers (they must not hold the app open). A test awaiting a scheduled run would otherwise
// see an empty event loop and be cancelled, depending on what else the process happened to be doing.
const keepAlive = setInterval(() => {}, 60_000);
after(() => clearInterval(keepAlive));

async function mac(work: string, name: string, store: SyncStore, remoteId: string, validator = validate) {
  const root = join(work, name);
  await mkdir(root, { recursive: true });
  const library = new TemplateLibrary(join(root, 'Templates'), [], validator, async (path) => rm(path, { recursive: true, force: true }), 'caps-1');
  const reviewed: ImportPlan[] = [];
  return { library, root, reviewed,
    import: async (id: string, version: string, extra = '') => library.import(await template(root, 'source-' + randomName(), id, version, extra), yes),
    sync: () => syncTemplateLibrary({ library, store, remoteId, stateFile: join(root, 'sync-state.json'), scratchFolder: root,
      review: async (plan) => { reviewed.push(plan); } }) };
}
let sequence = 0;
const randomName = () => String(++sequence);
const remoteId = '6a328076-f84f-46c6-8c26-06f13ce14baf';
const stores = [
  { name: 'memory', make: (_work: string) => new MemoryStore() as SyncStore },
  { name: 'folder', make: (work: string) => new FolderStore(join(work, 'remote')) as SyncStore },
  { name: 'cloudkit (fake)', make: (_work: string) => new CloudKitStore(new FakeCloudKit(), { backoff: () => 0 }) as SyncStore },
];

for (const { name, make } of stores) {
  test(name + ': an imported template reaches an empty second Mac, and syncing again changes nothing', async () => {
    const work = await mkdtemp(join(tmpdir(), 'imageflow-template-sync-'));
    const store = make(work);
    try {
      const a = await mac(work, 'a', store, remoteId);
      const b = await mac(work, 'b', store, remoteId);
      assert.equal((await a.import('travel', '1.0.0')).status, 'imported');
      assert.deepEqual(await a.sync(), { uploaded: 1, imported: 0, removed: 0, failed: [] });
      const sourceHash = (await a.library.list())[0].hash;
      assert.deepEqual(await b.sync(), { uploaded: 0, imported: 1, removed: 0, failed: [] });
      const received = (await b.library.list())[0];
      assert.equal(received.hash, sourceHash);
      assert.equal(received.version, '1.0.0');
      assert.equal(await readFile(join(b.root, 'Templates', 'travel', 'template', 'fonts', 'a.woff2'), 'utf8'), 'font ');
      assert.equal(b.reviewed.length, 1);
      assert.deepEqual(await a.sync(), { uploaded: 0, imported: 0, removed: 0, failed: [] });
      assert.deepEqual(await b.sync(), { uploaded: 0, imported: 0, removed: 0, failed: [] });
      assert.equal((await store.list(templateLibraryArchivePrefix)).length, 1);
      assert.equal((await store.list(templateLibraryOperationsPrefix)).length, 1);
    } finally { await rm(work, { recursive: true, force: true }); }
  });

  test(name + ': updates and removals reconcile in both directions', async () => {
    const work = await mkdtemp(join(tmpdir(), 'imageflow-template-sync-'));
    const store = make(work);
    try {
      const a = await mac(work, 'a', store, remoteId);
      const b = await mac(work, 'b', store, remoteId);
      await a.import('travel', '1.0.0');
      await a.sync();
      await b.sync();
      await b.import('travel', '2.0.0', 'new layout');
      assert.deepEqual(await b.sync(), { uploaded: 1, imported: 0, removed: 0, failed: [] });
      assert.deepEqual(await a.sync(), { uploaded: 0, imported: 1, removed: 0, failed: [] });
      assert.equal((await a.library.list())[0].version, '2.0.0');
      await a.library.remove('travel');
      assert.deepEqual(await a.sync(), { uploaded: 1, imported: 0, removed: 0, failed: [] });
      assert.deepEqual(await b.sync(), { uploaded: 0, imported: 0, removed: 1, failed: [] });
      assert.deepEqual(await b.library.list(), []);
      assert.deepEqual(await a.sync(), { uploaded: 0, imported: 0, removed: 0, failed: [] });
      // A new Mac takes the tombstone as its baseline but has no local entry to remove.
      const c = await mac(work, 'c', store, remoteId);
      assert.deepEqual(await c.sync(), { uploaded: 0, imported: 0, removed: 0, failed: [] });
      assert.deepEqual(await c.library.list(), []);
    } finally { await rm(work, { recursive: true, force: true }); }
  });

  test(name + ': concurrent updates converge and keep both operations', async () => {
    const work = await mkdtemp(join(tmpdir(), 'imageflow-template-sync-'));
    const store = make(work);
    try {
      const a = await mac(work, 'a', store, remoteId);
      const b = await mac(work, 'b', store, remoteId);
      await a.import('travel', '1.0.0');
      await a.sync();
      await b.sync();
      await a.import('travel', '2.0.0', 'from a');
      await b.import('travel', '2.0.0', 'from b');
      await Promise.all([a.sync(), b.sync()]);
      await a.sync();
      await b.sync();
      const [left] = await a.library.list();
      const [right] = await b.library.list();
      assert.equal(left.hash, right.hash);
      assert.equal(left.version, '2.0.0');
      assert.equal((await store.list(templateLibraryOperationsPrefix)).length, 3, 'the initial version and both updates');
    } finally { await rm(work, { recursive: true, force: true }); }
  });
}

test('template operation records are strict, and a newer record is not mistaken for an empty one', () => {
  const operation = { version: templateLibrarySyncVersion, operationId: '3d4f201c-b1e9-4bd1-97c1-e849811a39bc', templateId: 'travel', revision: 1,
    state: { hash: 'a'.repeat(64), archive: 'b'.repeat(64) } } as const;
  const key = templateLibraryOperationKey(operation.templateId, operation.operationId, operation.revision);
  assert.equal(key, 'templates/operations/travel/1-3d4f201c-b1e9-4bd1-97c1-e849811a39bc.json');
  assert.deepEqual(readTemplateLibraryOperation(JSON.parse(new TextDecoder().decode(encodeTemplateLibraryOperation(operation)))), operation);
  assert.equal(readTemplateLibraryOperation({ version: 1, incomplete: true }), undefined);
  assert.throws(() => readTemplateLibraryOperation({ ...operation, version: 2 }), NewerTemplateLibrarySyncFormatError);
  assert.throws(() => readTemplateLibraryOperation({ ...operation, future: true }), NewerTemplateLibrarySyncFormatError);
  const at = (operationId: string, time: number, revision = 1) => ({ key: templateLibraryOperationKey('travel', operationId, revision), size: 1, lastModified: new Date(time),
    operation: { ...operation, operationId, revision } });
  const earlier = at('3d4f201c-b1e9-4bd1-97c1-e849811a39bc', 100);
  const later = at('aaaaaaaa-b1e9-4bd1-97c1-e849811a39bc', 200);
  assert.equal(currentTemplateLibraryOperations([later, earlier]).get('travel')?.operation.operationId, later.operation.operationId);
  const successor = at('3d4f201c-b1e9-4bd1-97c1-e849811a39bc', 100, 2);
  assert.equal(currentTemplateLibraryOperations([later, successor]).get('travel')?.operation.revision, 2, 'causal order wins over a timestamp tie or a later concurrent write');
});

test('an offline edit stays concurrent with a remote edit made meanwhile', async () => {
  const work = await mkdtemp(join(tmpdir(), 'imageflow-template-sync-'));
  const store = new MemoryStore();
  try {
    const a = await mac(work, 'a', store, remoteId);
    const b = await mac(work, 'b', store, remoteId);
    await a.import('travel', '1.0.0');
    await a.sync();
    await b.sync();
    await b.import('travel', '2.0.0', 'offline');
    await a.import('travel', '1.1.0', 'remote');
    await a.sync();
    assert.deepEqual(await b.sync(), { uploaded: 1, imported: 0, removed: 0, failed: [] });
    const revisions = (await store.list(templateLibraryOperationsPrefix)).map(({ key }) => Number(key.split('/').at(-1)!.split('-')[0])).sort();
    assert.deepEqual(revisions, [1, 2, 2], 'the offline edit is based on revision 1, not a successor of the unseen remote revision 2');
    await a.sync();
    assert.equal((await a.library.list())[0].version, '2.0.0');
  } finally { await rm(work, { recursive: true, force: true }); }
});

test('first sync cannot promote a pre-existing local entry over a remote update or tombstone', async () => {
  const work = await mkdtemp(join(tmpdir(), 'imageflow-template-sync-'));
  const store = new MemoryStore();
  try {
    const a = await mac(work, 'a', store, remoteId);
    const b = await mac(work, 'b', store, remoteId);
    await a.import('travel', '1.0.0');
    await a.sync();
    await a.import('travel', '2.0.0');
    await a.sync();
    await b.import('travel', '9.0.0', 'unrelated local');
    assert.deepEqual(await b.sync(), { uploaded: 1, imported: 1, removed: 0, failed: [] });
    assert.equal((await b.library.list())[0].version, '2.0.0', 'the higher remote revision wins');
    await a.library.remove('travel');
    await a.sync();
    await b.import('travel', '9.0.0', 'local again');
    // Forget B's baseline, so this is again first contact with the remote, now holding a later tombstone.
    await rm(join(b.root, 'sync-state.json'));
    const result = await b.sync();
    assert.deepEqual(result, { uploaded: 1, imported: 0, removed: 1, failed: [] });
    assert.deepEqual(await b.library.list(), [], 'a revision-1 local entry cannot resurrect a later tombstone');
  } finally { await rm(work, { recursive: true, force: true }); }
});

test('a remote update cannot overwrite a local import that finishes during its download', async () => {
  class DownloadGate extends MemoryStore {
    waiting?: Promise<void>;
    entered?: Promise<void>;
    private signal?: () => void;
    constructor() { super(); this.entered = new Promise((resolve) => { this.signal = resolve; }); }
    async download(key: string, file: string, options?: Parameters<MemoryStore['download']>[2]) {
      this.signal?.();
      await this.waiting;
      return super.download(key, file, options);
    }
  }
  const work = await mkdtemp(join(tmpdir(), 'imageflow-template-sync-'));
  const store = new DownloadGate();
  try {
    const a = await mac(work, 'a', store, remoteId);
    const b = await mac(work, 'b', store, remoteId);
    await a.import('travel', '1.0.0');
    await a.sync();
    await b.sync();
    await a.import('travel', '2.0.0', 'remote');
    await a.sync();
    let release!: () => void;
    store.waiting = new Promise((resolve) => { release = resolve; });
    const syncing = b.sync();
    await store.entered;
    await b.import('travel', '3.0.0', 'local');
    release();
    assert.deepEqual(await syncing, { uploaded: 0, imported: 0, removed: 0, failed: [] });
    assert.equal((await b.library.list())[0].version, '3.0.0', 'the newer local intent stays');
    assert.deepEqual(await b.sync(), { uploaded: 1, imported: 0, removed: 0, failed: [] });
    const revisions = (await store.list(templateLibraryOperationsPrefix)).map(({ key }) => Number(key.split('/').at(-1)!.split('-')[0])).sort();
    assert.deepEqual(revisions, [1, 2, 2], 'the raced local edit keeps its original baseline');
    await a.sync();
    assert.equal((await a.library.list())[0].version, '3.0.0');
  } finally { await rm(work, { recursive: true, force: true }); }
});

test('a newer operation reaches the engine as an update-required error', async () => {
  const work = await mkdtemp(join(tmpdir(), 'imageflow-template-sync-'));
  const store = new MemoryStore();
  try {
    const a = await mac(work, 'a', store, remoteId);
    const operationId = '3d4f201c-b1e9-4bd1-97c1-e849811a39bc';
    await store.putIfAbsent(templateLibraryOperationKey('travel', operationId, 1), new TextEncoder().encode(JSON.stringify({
      version: 2, operationId, templateId: 'travel', revision: 1, state: { deleted: true },
    })));
    await assert.rejects(a.sync(), NewerTemplateLibrarySyncFormatError);
    assert.deepEqual(await a.library.list(), []);
  } finally { await rm(work, { recursive: true, force: true }); }
});

test('a damaged local baseline stops without uploading or changing the library', async () => {
  const work = await mkdtemp(join(tmpdir(), 'imageflow-template-sync-'));
  const store = new MemoryStore();
  try {
    const a = await mac(work, 'a', store, remoteId);
    await a.import('travel', '1.0.0');
    await writeFile(join(a.root, 'sync-state.json'), '{"version":2,"remotes":{}}\n');
    await assert.rejects(a.sync(), /sync state/);
    assert.equal((await a.library.list())[0].version, '1.0.0');
    assert.deepEqual(await store.list(''), []);
  } finally { await rm(work, { recursive: true, force: true }); }
});

test('another remote is adopted only by an explicit backend choice', async () => {
  const work = await mkdtemp(join(tmpdir(), 'imageflow-template-sync-'));
  const first = new MemoryStore();
  const second = new MemoryStore();
  const otherRemote = 'bd1e2a2c-43c0-45b6-b26d-03f07d275b88';
  try {
    const a = await mac(work, 'a', first, remoteId);
    await a.import('travel', '1.0.0');
    await a.sync();
    const options = { library: a.library, store: second, remoteId: otherRemote, stateFile: join(a.root, 'sync-state.json'), scratchFolder: a.root };
    await assert.rejects(syncTemplateLibrary(options), TemplateLibraryRemoteChangedError);
    assert.deepEqual(await second.list(''), []);
    assert.deepEqual(await syncTemplateLibrary({ ...options, adoptRemote: true }), { uploaded: 1, imported: 0, removed: 0, failed: [] });
    assert.equal((await second.list(templateLibraryOperationsPrefix)).length, 1);
  } finally { await rm(work, { recursive: true, force: true }); }
});

test('the controller respects automatic sync, coalesces saved changes, supports Sync Now and stops at quit', async () => {
  const work = await mkdtemp(join(tmpdir(), 'imageflow-template-sync-'));
  const store = new MemoryStore();
  let automatic = false;
  try {
    const a = await mac(work, 'a', store, remoteId);
    const controller = new TemplateLibrarySyncController({
      library: a.library,
      connect: async (): Promise<SyncConnection> => ({ remote: {} as SyncConnection['remote'], remoteId, name: 'test', objects: { store } }),
      stateFile: join(a.root, 'sync-state.json'), scratchFolder: a.root,
      backendKey: () => '{"kind":"folder"}', automatic: () => automatic,
      timings: { saved: 5, poll: 60_000, focus: 0 },
    });
    await a.import('travel', '1.0.0');
    controller.start();
    await new Promise((resolve) => setTimeout(resolve, 15));
    assert.deepEqual(await store.list(templateLibraryOperationsPrefix), [], 'automatic sync off uploads nothing');
    assert.deepEqual(await controller.syncNow(), { uploaded: 1, imported: 0, removed: 0, failed: [] });
    automatic = true;
    await a.import('travel', '2.0.0');
    controller.saved();
    await new Promise((resolve) => setTimeout(resolve, 15));
    await controller.syncNow();
    assert.equal((await store.list(templateLibraryOperationsPrefix)).length, 2);
    await controller.shutdown();
    await a.import('travel', '3.0.0');
    controller.saved();
    assert.deepEqual(await controller.syncNow(), undefined, 'nothing starts after shutdown');
    assert.equal((await store.list(templateLibraryOperationsPrefix)).length, 2);
  } finally { await rm(work, { recursive: true, force: true }); }
});

test('a backend change during a run hands the queued reconciliation to the new backend', async () => {
  const work = await mkdtemp(join(tmpdir(), 'imageflow-template-sync-'));
  const first = new MemoryStore();
  const second = new MemoryStore();
  const otherRemote = 'bd1e2a2c-43c0-45b6-b26d-03f07d275b88';
  let key = 'first';
  let release!: () => void;
  let entered!: () => void;
  const gate = new Promise<void>((resolve) => { release = resolve; });
  const started = new Promise<void>((resolve) => { entered = resolve; });
  try {
    const a = await mac(work, 'a', first, remoteId);
    await a.import('travel', '1.0.0');
    let calls = 0;
    const controller = new TemplateLibrarySyncController({
      library: a.library,
      connect: async (): Promise<SyncConnection> => {
        calls++;
        if (calls === 1) { entered(); await gate; }
        const current = calls === 1 ? { store: first, id: remoteId } : { store: second, id: otherRemote };
        return { remote: {} as SyncConnection['remote'], remoteId: current.id, name: 'test', objects: { store: current.store } };
      },
      stateFile: join(a.root, 'sync-state.json'), scratchFolder: a.root,
      backendKey: () => key, automatic: () => true, timings: { poll: 60_000 },
    });
    controller.start();
    await started;
    key = 'second';
    controller.backendChanged();
    release();
    await new Promise((resolve) => setTimeout(resolve, 20));
    await controller.syncNow();
    assert.deepEqual(await first.list(templateLibraryOperationsPrefix), [], 'the aborted backend stored nothing');
    assert.equal((await second.list(templateLibraryOperationsPrefix)).length, 1, 'the queued run used the new backend');
    await controller.shutdown();
  } finally { await rm(work, { recursive: true, force: true }); }
});

test('shutdown does not wait for a stalled connection', async () => {
  const work = await mkdtemp(join(tmpdir(), 'imageflow-template-sync-'));
  let release!: () => void;
  let entered!: () => void;
  const gate = new Promise<void>((resolve) => { release = resolve; });
  const started = new Promise<void>((resolve) => { entered = resolve; });
  try {
    const a = await mac(work, 'a', new MemoryStore(), remoteId);
    const controller = new TemplateLibrarySyncController({
      library: a.library,
      connect: async (): Promise<SyncConnection> => { entered(); await gate; throw new Error('late connection'); },
      stateFile: join(a.root, 'sync-state.json'), backendKey: () => 'folder', automatic: () => true,
    });
    controller.start();
    await started;
    await Promise.race([
      controller.shutdown(),
      new Promise((_, reject) => setTimeout(() => reject(new Error('shutdown waited for the connection')), 100)),
    ]);
    release();
  } finally { await rm(work, { recursive: true, force: true }); }
});

test('Sync Now waits for its own forced pass when another run is active', async () => {
  const work = await mkdtemp(join(tmpdir(), 'imageflow-template-sync-'));
  const store = new MemoryStore();
  let automatic = true;
  let release!: () => void;
  let entered!: () => void;
  const gate = new Promise<void>((resolve) => { release = resolve; });
  const started = new Promise<void>((resolve) => { entered = resolve; });
  let calls = 0;
  try {
    const a = await mac(work, 'a', store, remoteId);
    await a.import('travel', '1.0.0');
    const controller = new TemplateLibrarySyncController({
      library: a.library,
      connect: async (): Promise<SyncConnection> => {
        calls++;
        if (calls === 1) { entered(); await gate; }
        return { remote: {} as SyncConnection['remote'], remoteId, name: 'test', objects: { store } };
      },
      stateFile: join(a.root, 'sync-state.json'), scratchFolder: a.root,
      backendKey: () => 'folder', automatic: () => automatic, timings: { poll: 60_000 },
    });
    controller.start();
    await started;
    automatic = false;
    let resolved = false;
    const forced = controller.syncNow().then((result) => { resolved = true; return result; });
    await new Promise((resolve) => setTimeout(resolve, 10));
    assert.equal(resolved, false, 'Sync Now did not return with the older active run');
    release();
    assert.deepEqual(await forced, { uploaded: 0, imported: 0, removed: 0, failed: [] }, 'the forced quiet pass ran after the upload');
    assert.equal(calls, 2, 'it ran even though automatic sync was disabled meanwhile');
    await controller.shutdown();
  } finally { await rm(work, { recursive: true, force: true }); }
});

test('an abort during final local application preserves adoption for the new backend', async () => {
  const work = await mkdtemp(join(tmpdir(), 'imageflow-template-sync-'));
  const first = new MemoryStore();
  const second = new MemoryStore();
  const otherRemote = 'bd1e2a2c-43c0-45b6-b26d-03f07d275b88';
  let key = 'first';
  let release!: () => void;
  let entered!: () => void;
  const gate = new Promise<void>((resolve) => { release = resolve; });
  const started = new Promise<void>((resolve) => { entered = resolve; });
  try {
    const a = await mac(work, 'a', first, remoteId);
    await a.import('travel', '1.0.0');
    const hashes = a.library.importedHashes.bind(a.library);
    let calls = 0;
    a.library.importedHashes = async () => {
      calls++;
      if (calls === 2) { entered(); await gate; }
      return hashes();
    };
    const controller = new TemplateLibrarySyncController({
      library: a.library,
      connect: async (): Promise<SyncConnection> => key === 'first'
        ? { remote: {} as SyncConnection['remote'], remoteId, name: 'first', objects: { store: first } }
        : { remote: {} as SyncConnection['remote'], remoteId: otherRemote, name: 'second', objects: { store: second } },
      stateFile: join(a.root, 'sync-state.json'), scratchFolder: a.root,
      backendKey: () => key, automatic: () => true, timings: { poll: 60_000 },
    });
    controller.start();
    await started;
    key = 'second';
    controller.backendChanged();
    release();
    await new Promise((resolve) => setTimeout(resolve, 20));
    await controller.syncNow();
    const saved = JSON.parse(await readFile(join(a.root, 'sync-state.json'), 'utf8'));
    assert.equal(saved.lastRemoteId, otherRemote, 'the new remote was adopted');
    assert.equal((await second.list(templateLibraryOperationsPrefix)).length, 1);
    await controller.shutdown();
  } finally { await rm(work, { recursive: true, force: true }); }
});

test('a template this Mac cannot validate is skipped, and the rest of the library still syncs', async () => {
  const work = await mkdtemp(join(tmpdir(), 'imageflow-template-sync-'));
  const store = new MemoryStore();
  // Mac B runs an older version that cannot load a template using a newer API.
  let older = true;
  const olderVersion = async (folder: string) => {
    if (older && (await readFile(join(folder, 'index.tsx'), 'utf8')).includes('newer-api')) throw new Error('newTemplateApi is not defined');
    return validate(folder);
  };
  try {
    const a = await mac(work, 'a', store, remoteId);
    const b = await mac(work, 'b', store, remoteId, olderVersion);
    await a.import('atlas', '1.0.0', 'newer-api');
    await a.import('travel', '1.0.0');
    await a.sync();
    const first = await b.sync();
    assert.deepEqual({ ...first, failed: first.failed.map(({ id }) => id) }, { uploaded: 0, imported: 1, removed: 0, failed: ['atlas'] });
    assert.match(first.failed[0].message, /newTemplateApi/);
    assert.deepEqual((await b.library.list()).map(({ id }) => id), ['travel'], 'the template after it was still applied');
    const saved = JSON.parse(await readFile(join(b.root, 'sync-state.json'), 'utf8'));
    assert.deepEqual(Object.keys(saved.remotes[remoteId]), ['travel'], 'the skipped template keeps its old (absent) baseline');
    assert.equal((await b.sync()).failed.length, 1, 'it is tried again, and nothing is uploaded for it');
    assert.equal((await store.list(templateLibraryOperationsPrefix)).length, 2);
    older = false; // B is updated.
    assert.deepEqual(await b.sync(), { uploaded: 0, imported: 1, removed: 0, failed: [] });
  } finally { await rm(work, { recursive: true, force: true }); }
});

test('a winning record that cannot be read yet holds its template instead of re-uploading an older state', async () => {
  class LaggingStore extends MemoryStore {
    hidden = new Set<string>();
    async get(key: string, options?: Parameters<MemoryStore['get']>[1]) { return this.hidden.has(key) ? undefined : super.get(key, options); }
  }
  const work = await mkdtemp(join(tmpdir(), 'imageflow-template-sync-'));
  const store = new LaggingStore();
  try {
    const a = await mac(work, 'a', store, remoteId);
    const b = await mac(work, 'b', store, remoteId);
    await a.import('travel', '1.0.0');
    await a.sync();
    await b.sync();
    await a.import('travel', '2.0.0', 'remote');
    await a.sync();
    const newest = (await store.list(templateLibraryOperationsPrefix)).find(({ key }) => key.includes('/2-'))!;
    store.hidden.add(newest.key);
    const held = await b.sync();
    assert.deepEqual({ ...held, failed: held.failed.map(({ id }) => id) }, { uploaded: 0, imported: 0, removed: 0, failed: ['travel'] });
    assert.equal((await store.list(templateLibraryOperationsPrefix)).length, 2, 'B did not upload its older copy');
    assert.equal((await b.library.list())[0].version, '1.0.0');
    store.hidden.clear();
    assert.deepEqual(await b.sync(), { uploaded: 0, imported: 1, removed: 0, failed: [] });
    assert.equal((await b.library.list())[0].version, '2.0.0', 'A\'s change reaches B rather than being undone');
    await a.sync();
    assert.equal((await a.library.list())[0].version, '2.0.0');
  } finally { await rm(work, { recursive: true, force: true }); }
});

test('shutdown does not wait for a stalled store call inside a run', async () => {
  class StalledStore extends MemoryStore {
    entered!: () => void;
    started = new Promise<void>((resolve) => { this.entered = resolve; });
    async list(): Promise<never> { this.entered(); return new Promise<never>(() => {}); }
  }
  const work = await mkdtemp(join(tmpdir(), 'imageflow-template-sync-'));
  const store = new StalledStore();
  try {
    const a = await mac(work, 'a', store, remoteId);
    const controller = new TemplateLibrarySyncController({
      library: a.library,
      connect: async (): Promise<SyncConnection> => ({ remote: {} as SyncConnection['remote'], remoteId, name: 'test', objects: { store } }),
      stateFile: join(a.root, 'sync-state.json'), scratchFolder: a.root, backendKey: () => 'folder', automatic: () => true,
    });
    controller.start();
    await store.started;
    await Promise.race([
      controller.shutdown(),
      new Promise((_, reject) => setTimeout(() => reject(new Error('shutdown waited for the store')), 100)),
    ]);
  } finally { await rm(work, { recursive: true, force: true }); }
});

test('a changed account pauses automatic template sync, is reported once, and resumes when the backend is chosen', async () => {
  const work = await mkdtemp(join(tmpdir(), 'imageflow-template-sync-'));
  const first = new MemoryStore();
  const second = new MemoryStore();
  const otherRemote = 'bd1e2a2c-43c0-45b6-b26d-03f07d275b88';
  let connection = { remoteId, store: first };
  const errors: unknown[] = [];
  const statuses: unknown[] = [];
  let connects = 0;
  try {
    const a = await mac(work, 'a', first, remoteId);
    await a.import('travel', '1.0.0');
    const stateFile = join(a.root, 'sync-state.json');
    const controller = new TemplateLibrarySyncController({
      library: a.library,
      connect: async (): Promise<SyncConnection> => {
        connects++;
        return { remote: {} as SyncConnection['remote'], remoteId: connection.remoteId, name: 'test', objects: { store: connection.store } };
      },
      stateFile, scratchFolder: a.root, backendKey: () => 'icloud', automatic: () => true,
      onError: (error) => errors.push(error), onStatus: (status) => statuses.push(status),
      timings: { saved: 0, poll: 60_000, focus: 0 },
    });
    await controller.syncNow();
    // The Apple Account changed underneath, without a choice in Settings.
    connection = { remoteId: otherRemote, store: second };
    await assert.rejects(controller.syncNow(), TemplateLibraryRemoteChangedError);
    assert.equal(controller.status().paused, 'remote');
    assert.match(controller.status().problem ?? '', /Sync Templates Here/);
    const before = connects;
    controller.focused();
    controller.notified();
    controller.saved();
    await new Promise((resolve) => setTimeout(resolve, 20));
    assert.equal(connects, before, 'automatic runs wait while paused');
    await assert.rejects(controller.syncNow(), TemplateLibraryRemoteChangedError);
    assert.equal(errors.length, 1, 'the same problem is reported once');
    controller.backendChanged();
    assert.equal(controller.status().paused, undefined);
    // The scheduled merge records the remote only after uploading. Wait for that write without
    // forcing a manual sync, which would hide a failure to resume automatically.
    const deadline = Date.now() + 5000;
    while (JSON.parse(await readFile(stateFile, 'utf8')).lastRemoteId !== otherRemote) {
      assert.ok(Date.now() < deadline, 'automatic sync did not adopt the chosen backend');
      await new Promise((resolve) => setTimeout(resolve, 10));
    }
    assert.equal((await second.list(templateLibraryOperationsPrefix)).length, 1, 'the chosen backend was adopted');
    assert.deepEqual(controller.status(), { templates: [] });
    assert.ok(statuses.length >= 2);
    await controller.shutdown();
  } finally { await rm(work, { recursive: true, force: true }); }
});

/** A controller over one in-memory store, counting what it asks of the remote. */
function counted(store: MemoryStore) {
  const calls = { connect: 0, list: 0, get: 0 };
  const list = store.list.bind(store);
  const get = store.get.bind(store);
  store.list = async (...args) => { calls.list++; return list(...args); };
  store.get = async (...args) => { calls.get++; return get(...args); };
  return calls;
}

test('Sync Templates Here adopts a changed account without a change in Settings', async () => {
  const work = await mkdtemp(join(tmpdir(), 'imageflow-template-sync-'));
  const first = new MemoryStore();
  const second = new MemoryStore();
  let connection = { remoteId, store: first };
  try {
    const a = await mac(work, 'a', first, remoteId);
    await a.import('travel', '1.0.0');
    const controller = new TemplateLibrarySyncController({
      library: a.library,
      connect: async (): Promise<SyncConnection> => ({ remote: {} as SyncConnection['remote'], remoteId: connection.remoteId, name: 'test', objects: { store: connection.store } }),
      stateFile: join(a.root, 'sync-state.json'), scratchFolder: a.root, backendKey: () => 'icloud', automatic: () => true,
      onError: () => {}, timings: { saved: 0, poll: 60_000, focus: 0 },
    });
    await controller.syncNow();
    connection = { remoteId: 'bd1e2a2c-43c0-45b6-b26d-03f07d275b88', store: second };
    await assert.rejects(controller.syncNow(), TemplateLibraryRemoteChangedError);
    assert.equal(controller.status().paused, 'remote');
    // iCloud is still the setting: the Sync window's button, not Settings, is the answer.
    assert.deepEqual(await controller.adopt(), { uploaded: 1, imported: 0, removed: 0, failed: [] });
    assert.deepEqual(controller.status(), { templates: [] });
    assert.equal((await second.list(templateLibraryOperationsPrefix)).length, 1);
    await controller.shutdown();
  } finally { await rm(work, { recursive: true, force: true }); }
});

test('a steady-state pass lists the remote but reads no operation it has read before', async () => {
  const work = await mkdtemp(join(tmpdir(), 'imageflow-template-sync-'));
  const store = new MemoryStore();
  try {
    const a = await mac(work, 'a', store, remoteId);
    const b = await mac(work, 'b', store, remoteId);
    await a.import('travel', '1.0.0');
    await a.import('school', '1.0.0');
    await a.sync();
    const calls = counted(store);
    const controller = new TemplateLibrarySyncController({
      library: b.library,
      connect: async (): Promise<SyncConnection> => ({ remote: {} as SyncConnection['remote'], remoteId, name: 'test', objects: { store } }),
      stateFile: join(b.root, 'sync-state.json'), scratchFolder: b.root, backendKey: () => 'folder', automatic: () => false,
    });
    assert.equal((await controller.syncNow())?.imported, 2);
    const reads = calls.get;
    assert.ok(reads >= 2);
    await controller.syncNow();
    await controller.syncNow();
    assert.equal(calls.get, reads, 'unchanged winners are not fetched again');
    // A new winner is read once.
    await a.import('travel', '2.0.0');
    await a.sync();
    const beforeChange = calls.get;
    assert.equal((await controller.syncNow())?.imported, 1);
    assert.ok(calls.get > beforeChange);
    const afterChange = calls.get;
    await controller.syncNow();
    assert.equal(calls.get, afterChange);
    // What this Mac uploads itself is not read back either.
    await b.import('travel', '3.0.0');
    assert.equal((await controller.syncNow())?.uploaded, 1);
    const afterUpload = calls.get;
    await controller.syncNow();
    assert.equal(calls.get, afterUpload);
    await controller.shutdown();
  } finally { await rm(work, { recursive: true, force: true }); }
});

test('a failing remote is retried later each time, not at every focus, and at once on resume or Sync Now', async () => {
  const work = await mkdtemp(join(tmpdir(), 'imageflow-template-sync-'));
  const store = new MemoryStore();
  let connects = 0;
  let offline = true;
  try {
    const a = await mac(work, 'a', store, remoteId);
    await a.import('travel', '1.0.0');
    const controller = new TemplateLibrarySyncController({
      library: a.library,
      connect: async (): Promise<SyncConnection> => {
        connects++;
        if (offline) throw new Error('The network is offline.');
        return { remote: {} as SyncConnection['remote'], remoteId, name: 'test', objects: { store } };
      },
      stateFile: join(a.root, 'sync-state.json'), scratchFolder: a.root, backendKey: () => 'icloud', automatic: () => true,
      onError: () => {}, timings: { saved: 0, poll: 60_000, focus: 0, retry: 60_000 },
    });
    await assert.rejects(controller.syncNow(), /offline/);
    assert.equal(connects, 1);
    controller.focused();
    controller.notified();
    controller.saved();
    await new Promise((resolve) => setTimeout(resolve, 20));
    assert.equal(connects, 1, 'automatic runs wait out the backoff');
    controller.resumed();
    await new Promise((resolve) => setTimeout(resolve, 20));
    assert.equal(connects, 2, 'waking or reconnecting tries again at once');
    offline = false;
    assert.equal((await controller.syncNow())?.uploaded, 1, 'Sync Now does not wait');
    assert.deepEqual(controller.status(), { templates: [] });
    await controller.shutdown();
  } finally { await rm(work, { recursive: true, force: true }); }
});

test('a remote from a newer ImageFlow pauses automatic template sync', async () => {
  const work = await mkdtemp(join(tmpdir(), 'imageflow-template-sync-'));
  const store = new MemoryStore();
  let connects = 0;
  try {
    const a = await mac(work, 'a', store, remoteId);
    const operationId = '3d4f201c-b1e9-4bd1-97c1-e849811a39bc';
    await store.putIfAbsent(templateLibraryOperationKey('travel', operationId, 1), new TextEncoder().encode(JSON.stringify({
      version: 2, operationId, templateId: 'travel', revision: 1, state: { deleted: true },
    })));
    const controller = new TemplateLibrarySyncController({
      library: a.library,
      connect: async (): Promise<SyncConnection> => { connects++; return { remote: {} as SyncConnection['remote'], remoteId, name: 'test', objects: { store } }; },
      stateFile: join(a.root, 'sync-state.json'), scratchFolder: a.root, backendKey: () => 'icloud', automatic: () => true,
      onError: () => {}, timings: { saved: 0, poll: 60_000, focus: 0, retry: 0 },
    });
    await assert.rejects(controller.syncNow(), NewerTemplateLibrarySyncFormatError);
    assert.equal(controller.status().paused, 'format');
    controller.focused();
    controller.resumed();
    await new Promise((resolve) => setTimeout(resolve, 20));
    assert.equal(connects, 1, 'trying again does not help until ImageFlow is updated');
    await controller.shutdown();
  } finally { await rm(work, { recursive: true, force: true }); }
});
