import assert from 'node:assert/strict';
import { test } from 'node:test';
import { execFile } from 'node:child_process';
import { createHash } from 'node:crypto';
import { mkdtemp, readdir, rm, writeFile } from 'node:fs/promises';
import { createRequire } from 'node:module';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { promisify } from 'node:util';
import { ChangeTokenExpiredError } from '../desktop/sync-store';
import { CloudKitAccessError, CloudKitError, CloudKitStore, cloudKitAvailability, cloudKitReason, isCloudKitError } from '../desktop/sync-store-cloudkit';
import { StoreAccessError, StoreFullError } from '../desktop/sync-store';
import type { CloudKitNative, CloudKitStatus } from '../desktop/sync-store-cloudkit';
import type { IpcMain } from 'electron';
import { SettingsStore } from '../desktop/settings';
import { registerSyncSettings, setICloudEntitled, usableBackend } from '../desktop/sync-settings';
import { SyncService } from '../desktop/sync-service';
import { channels } from '../src/desktop';
import type { SyncBackendState } from '../src/desktop';
import { formatStorage } from '../src/sync-storage-text';
import { StoreRemote } from '../desktop/sync-remote';
import { MemoryKeyIndexCache } from '../desktop/sync-key-index';
import { commitHeaderVersion, contentBlobKey } from '../src/sync-snapshot';
import type { CommitHeader } from '../src/sync-snapshot';
import { FakeCloudKit } from './cloudkit-fake';
import { storeConformance } from './sync-store-conformance';

const bytes = (text: string) => new TextEncoder().encode(text);
const book = '0f8fad5b-d9cb-469f-a165-70867728950e';
const other = '7c9e6679-7425-40de-944b-e07fc1f90ae7';
const make = (options: ConstructorParameters<typeof CloudKitStore>[1] = {}) => {
  const native = new FakeCloudKit();
  return { native, store: new CloudKitStore(native, { backoff: () => 0, ...options }) };
};

storeConformance('cloudkit (fake)', async () => make().store);

test('cloudkit store: keys map onto a zone per book and the index zone', () => {
  const { store } = make();
  assert.deepEqual(store.locate('books/' + book + '/snapshots/one.json'), { zone: book, name: 'snapshots/one.json' });
  assert.deepEqual(store.locate('books/' + book + '/originals/abc.jpg'), { zone: book, name: 'originals/abc.jpg' });
  // The tombstone outlives the book's zone.
  assert.deepEqual(store.locate('books/' + book + '/deleted.json'), { zone: 'index', name: 'books/' + book + '/deleted.json' });
  assert.deepEqual(store.locate('remote.json'), { zone: 'index', name: 'remote.json' });
  assert.deepEqual(store.locate('templates/operations/travel/1-3d4f201c-b1e9-4bd1-97c1-e849811a39bc.json'),
    { zone: 'index', name: 'templates/operations/travel/1-3d4f201c-b1e9-4bd1-97c1-e849811a39bc.json' }, 'account-level templates share the index zone');
  assert.deepEqual(store.locate('books/index/content/x'), { zone: 'index', name: 'books/index/content/x' }, 'a book segment cannot be the index zone');
  assert.deepEqual(store.locate('books/a b/content/x'), { zone: 'index', name: 'books/a b/content/x' }, 'nor a name CloudKit refuses');
  assert.deepEqual(make({ namespace: 'test-1-' }).store.locate('books/' + book + '/content/x'), { zone: 'test-1-' + book, name: 'content/x' });
  assert.equal(make({ namespace: 'test-1-' }).store.indexZone, 'test-1-index');
  assert.throws(() => store.locate('books/' + book + '/_hidden'), /cannot be stored in iCloud/);
  assert.throws(() => store.locate('books/' + book + '/content/café'), /cannot be stored in iCloud/);
});

test('cloudkit store: deleting a book empties and removes its zone, and its tombstone stays a listed book', async () => {
  const { native, store } = make();
  const remote = new StoreRemote(store);
  await store.putIfAbsent('books/' + book + '/content/one', bytes('1'));
  await store.putIfAbsent('books/' + other + '/content/one', bytes('1'));
  assert.deepEqual([...native.zones.keys()].sort(), [book, other].sort());
  await remote.deleteBook(book, new Date('2026-11-23T00:00:00Z'));
  assert.deepEqual([...native.zones.keys()].sort(), ['index', other].sort(), 'the emptied zone is gone');
  assert.deepEqual(await store.listPrefixes('books/'), ['books/' + book + '/', 'books/' + other + '/']);
  assert.deepEqual((await remote.listBooks()).find((entry) => entry.bookId === book)?.deleted?.deletedAt, '2026-11-23T00:00:00.000Z');
  // Listing books is one listing of zones and one of the index, never a listing of each book.
  native.calls.length = 0;
  await store.listPrefixes('books/');
  assert.deepEqual(native.calls.filter((call) => call !== 'status'), ['listZones', 'changes']);
});

test('cloudkit store: the change feed gives what changed since a token', async () => {
  const { native, store } = make();
  assert.equal(await store.changes(book), undefined, 'nothing for a book without a zone');
  await store.putIfAbsent('books/' + book + '/snapshots/one.json', bytes('{}'));
  await store.putIfAbsent('books/' + book + '/content/a', bytes('a'));
  await store.putIfAbsent('books/' + book + '/deleted.json', bytes('{}'));
  const first = await store.changes(book);
  assert.deepEqual(first?.changed.map(({ key, size }) => [key, size]), [['books/' + book + '/content/a', 1], ['books/' + book + '/snapshots/one.json', 2]], 'the tombstone is not in the feed');
  assert.deepEqual(first?.deleted, []);
  const quiet = await store.changes(book, first!.token);
  assert.deepEqual([quiet?.changed, quiet?.deleted], [[], []]);
  await store.putIfAbsent('books/' + book + '/content/b', bytes('bb'));
  await store.delete(['books/' + book + '/content/a']);
  const next = await store.changes(book, quiet!.token);
  assert.deepEqual(next?.changed.map(({ key }) => key), ['books/' + book + '/content/b']);
  assert.deepEqual(next?.deleted, ['books/' + book + '/content/a']);
  // A token CloudKit no longer accepts: the caller lists in full.
  native.expiredBefore = Infinity;
  await assert.rejects(store.changes(book, next!.token), ChangeTokenExpiredError);
  native.expiredBefore = 0;
  // The book's zone deleted on the server (another Mac deleted the book, or the user in System Settings).
  await store.delete(['books/' + book + '/content/b', 'books/' + book + '/snapshots/one.json']);
  assert.equal(await store.changes(book, next!.token), undefined);
  await store.putIfAbsent('books/' + other + '/content/x', bytes('x'));
  native.userDeletes(other);
  assert.equal(await store.changes(other), undefined);
});

test('cloudkit store: what CloudKit asks to retry is retried after the time it names, and nothing else is', async () => {
  const waits: number[] = [];
  const { native, store } = make({ onRetry: (_, seconds) => waits.push(seconds) });
  native.fail('putIfAbsent', 'requestRateLimited', { retryAfter: 0, times: 2 });
  assert.deepEqual(await store.putIfAbsent('remote.json', bytes('{}')), { existed: false });
  assert.deepEqual(waits, [0, 0]);
  native.fail('fetch', 'zoneBusy', { retryAfter: 0 });
  assert.deepEqual(await store.get('remote.json'), bytes('{}'));
  // Offline: at once, without waiting.
  native.fail('fetch', 'networkUnavailable', { retryAfter: 3 });
  await assert.rejects(store.get('remote.json'), (error: unknown) => error instanceof StoreAccessError && error.reason === 'unavailable' && error instanceof CloudKitAccessError && error.cloudKitReason === 'offline' && error.message === 'This Mac is offline.');
  // A call that keeps failing gives up after the attempts allowed.
  native.fail('fetch', 'serviceUnavailable', { retryAfter: 0, times: 10 });
  await assert.rejects(store.head('remote.json'), (error: unknown) => error instanceof StoreAccessError && isCloudKitError(error) && error.code === 'serviceUnavailable');
});

test('cloudkit store: iCloud storage full is an error of its own, and nothing is stored', async () => {
  const { native, store } = make();
  await store.putIfAbsent('books/' + book + '/content/one', bytes('1'));
  native.fail('putIfAbsent', 'quotaExceeded');
  await assert.rejects(store.putIfAbsent('books/' + book + '/originals/big.jpg', bytes('x'.repeat(300_000))),
    (error: unknown) => error instanceof StoreFullError && isCloudKitError(error) && error.cloudKitReason === 'quota' && error.message === 'iCloud storage full.');
  assert.deepEqual((await store.list('books/')).map(({ key }) => key), ['books/' + book + '/content/one']);
  assert.deepEqual(await readdir(tmpdir()).then((names) => names.filter((name) => name.startsWith('imageflow-icloud-'))), [], 'no staging file stays');
});

test('cloudkit store: a zone deleted on the server reads as empty and is made again for a write, also one the user deleted', async () => {
  const { native, store } = make();
  await store.putIfAbsent('books/' + book + '/content/one', bytes('1'));
  native.zones.delete(book);
  assert.deepEqual(await store.putIfAbsent('books/' + book + '/content/two', bytes('2')), { existed: false });
  // System Settings → iCloud → Manage Storage: every zone, the index too, answers userDeletedZone.
  await store.putIfAbsent('remote.json', bytes('{}'));
  native.userDeletesAll();
  assert.equal(await store.get('remote.json'), undefined, 'remote.json is missing, so a new identity can be written');
  assert.equal(await store.head('books/' + book + '/content/two'), undefined);
  assert.deepEqual(await store.list(''), []);
  assert.deepEqual(await store.listPrefixes('books/'), []);
  await store.delete(['books/' + book + '/content/two']);
  assert.equal(await store.changes(book), undefined);
  assert.deepEqual(await store.putIfAbsent('remote.json', bytes('{"new":true}')), { existed: false });
  assert.deepEqual(await store.putIfAbsent('books/' + book + '/content/three', bytes('3')), { existed: false });
  assert.deepEqual((await store.list('')).map(({ key }) => key), ['books/' + book + '/content/three', 'remote.json']);
});

test('cloudkit store: without the entitlements CloudKit is never called', async () => {
  const { native, store } = make();
  native.statusValue = { entitled: false };
  for (const run of [() => store.putIfAbsent('remote.json', bytes('{}')), () => store.get('remote.json'), () => store.list(''), () => store.listPrefixes('books/'), () => store.changes(book), () => store.userRecordId()]) {
    await assert.rejects(run(), (error: unknown) => error instanceof StoreAccessError && error.reason === 'unavailable' && isCloudKitError(error) && error.cloudKitReason === 'not-entitled');
  }
  assert.deepEqual(new Set(native.calls), new Set(['status']));
  assert.deepEqual(cloudKitAvailability(await store.status()), { available: false, reason: 'not-entitled', message: 'iCloud sync is not available in this build of ImageFlow.' });
});

test('cloudkit store: account statuses read as sync statuses', () => {
  const status = (accountStatus: 'available' | 'noAccount' | 'restricted' | 'temporarilyUnavailable' | 'couldNotDetermine') =>
    cloudKitAvailability({ entitled: true, container: 'iCloud.test', environment: 'Production', accountStatus });
  assert.deepEqual(status('available'), { available: true });
  assert.deepEqual(status('noAccount'), { available: false, reason: 'sign-in', message: 'Sign in to iCloud, or turn on iCloud for ImageFlow.' });
  assert.equal((status('restricted') as { reason: string }).reason, 'restricted');
  assert.equal((status('temporarilyUnavailable') as { reason: string }).reason, 'unavailable');
  assert.equal((status('couldNotDetermine') as { reason: string }).reason, 'unavailable');
  assert.equal(cloudKitReason('notAuthenticated'), 'sign-in');
  assert.equal(cloudKitReason('networkFailure'), 'offline');
  assert.equal(cloudKitReason('quotaExceeded'), 'quota');
  assert.equal(cloudKitReason('somethingNew'), 'other');
  assert.match(new CloudKitError('somethingNew', 'Details.').message, /Details\. \(somethingNew\)$/);
});

test('cloudkit store: iCloud out of reach is a store access error the sync status shows, one that answered is not', async () => {
  const { native, store } = make();
  native.fail('fetch', 'notAuthenticated');
  await assert.rejects(store.get('remote.json'), (error: unknown) => error instanceof StoreAccessError && error.reason === 'sign-in'
    && error.message === 'Sign in to iCloud, or turn on iCloud for ImageFlow.');
  native.fail('fetch', 'permissionFailure');
  await assert.rejects(store.get('remote.json'), (error: unknown) => error instanceof CloudKitError && !(error instanceof StoreAccessError));
});

test('cloudkit store: the account and its changes come from the addon', async () => {
  const { native, store } = make();
  assert.equal(await store.userRecordId(), '_user-one');
  let changes = 0;
  await store.onAccountChange(() => { changes++; });
  native.changeAccount();
  assert.equal(changes, 1);
});

// The real addon, in a process without the iCloud entitlements: it must report that, not trap inside CloudKit.
test('cloudkit addon: an unentitled process reports CloudKit as unavailable instead of crashing', { skip: process.platform !== 'darwin' }, async (t) => {
  const work = await mkdtemp(join(tmpdir(), 'if-cloudkit-'));
  t.after(() => rm(work, { recursive: true, force: true }));
  const { buildCloudKit } = await import(join(process.cwd(), 'scripts', 'build-mac-header.mjs'));
  try { await buildCloudKit(work); }
  catch (error) { if (/Node-API headers/.test(String(error))) { t.skip('no Node-API headers'); return; } throw error; }
  const addon = join(work, 'native', 'cloudkit.node');
  // In a child process first, so a trap shows as a failed check rather than ending this test run.
  const script = 'require(process.argv[1]).status().then((status) => process.stdout.write(JSON.stringify(status)))';
  const { stdout } = await promisify(execFile)(process.execPath, ['-e', script, addon]);
  assert.deepEqual(JSON.parse(stdout), { entitled: false });
  const native = createRequire(import.meta.url)(addon) as CloudKitNative;
  assert.deepEqual(await native.status(), { entitled: false });
  assert.throws(() => native.saveZone('anything'), /not available in this build/);
  assert.equal(native.cancel(1), false);
});

// StoreRemote over a store with a change feed (#292): listings come from the key index, brought up to date by the feed.
const header = (commitId: string, parents: string[] = []): CommitHeader => ({ version: commitHeaderVersion, commitId, bookId: book, parents,
  bookStateRevision: 'a'.repeat(64), createdAt: '2026-11-23T00:00:00.000Z', title: 'Book', stateDigest: 'b'.repeat(64) });
const ids = (headers: unknown[]) => headers.map((value) => (value as { commitId: string }).commitId).sort();
const feedCalls = (native: FakeCloudKit) => native.calls.filter((call) => call === 'changes').length;

test('key index: a sync asks only for what changed, and checks no blob the index has', async () => {
  const { native, store } = make();
  const keyIndex = new MemoryKeyIndexCache();
  const remote = new StoreRemote(store, { keyIndex });
  const remoteId = await remote.remoteId();
  const [first, second] = [crypto.randomUUID(), crypto.randomUUID()];
  await remote.putCommit(header(first));
  const blob = contentBlobKey(book, 'c'.repeat(64));
  await remote.putBlob(blob, bytes('content'));
  assert.deepEqual(ids(await remote.listCommits(book)), [first]);
  assert.ok(keyIndex.books.get(remoteId + '/' + book)?.token, 'the index is kept with its token');
  // Another Mac pushes.
  await new StoreRemote(store).putCommit(header(second, [first]));
  native.calls.length = 0;
  assert.deepEqual(ids(await remote.listCommits(book)), [first, second].sort());
  assert.deepEqual(native.calls.filter((call) => !['status', 'fetch'].includes(call)), ['changes'], 'one request for the changes, no listing of the zone');
  native.calls.length = 0;
  assert.equal(await remote.hasBlob(blob), true);
  assert.deepEqual(native.calls.filter((call) => call !== 'status'), [], 'a blob the index has needs no request');
  assert.equal(await remote.hasBlob(contentBlobKey(book, 'd'.repeat(64))), false, 'one it lacks is looked up');
  // A remote made again later (the app started again) begins from the kept index.
  const again = new StoreRemote(store, { keyIndex });
  await again.remoteId();
  native.calls.length = 0;
  assert.deepEqual(ids(await again.listCommits(book)), [first, second].sort());
  assert.equal(feedCalls(native), 1);
  // Clean Up lists the zone itself.
  assert.deepEqual((await remote.listBook(book, 'content', { full: true })).map(({ key }) => key), [blob]);
});

test('key index: an expired token lists the book in full once, and a book deleted on the server has no keys', async () => {
  const { native, store } = make();
  const keyIndex = new MemoryKeyIndexCache();
  const remote = new StoreRemote(store, { keyIndex });
  const remoteId = await remote.remoteId();
  const first = crypto.randomUUID();
  await remote.putCommit(header(first));
  await remote.listCommits(book);
  native.expiredBefore = Infinity;
  const second = crypto.randomUUID();
  await remote.putCommit(header(second, [first]));
  assert.deepEqual(ids(await remote.listCommits(book)), [first, second].sort());
  native.expiredBefore = 0;
  // Deleted in System Settings → iCloud → Manage Storage: every zone goes, the index zone too.
  native.zones.clear();
  assert.deepEqual(await remote.listCommits(book), []);
  assert.equal(keyIndex.books.has(remoteId + '/' + book), false, 'the index is dropped');
  assert.deepEqual(await remote.listBook(book), []);
});

test('settings: iCloud is a backend of its own kind, with nothing else in it', async (t) => {
  const folder = await mkdtemp(join(tmpdir(), 'if-icloud-settings-'));
  t.after(() => rm(folder, { recursive: true, force: true }));
  const settings = new SettingsStore(join(folder, 'settings.json'));
  await settings.update({ sync: { kind: 'icloud' } });
  assert.deepEqual(settings.value.sync, { kind: 'icloud' });
  await assert.rejects(settings.update({ sync: { kind: 'icloud', container: 'iCloud.other' } }), /Invalid sync setting/);
  const reloaded = new SettingsStore(join(folder, 'settings.json'));
  await reloaded.load();
  assert.deepEqual(reloaded.value.sync, { kind: 'icloud' });
});

test('Settings → Sync offers iCloud only in an entitled build, and saves it only for an account that can use it', async (t) => {
  const folder = await mkdtemp(join(tmpdir(), 'if-icloud-settings-'));
  t.after(() => rm(folder, { recursive: true, force: true }));
  setICloudEntitled(true);
  t.after(() => setICloudEntitled(false));
  const handlers = new Map<string, (event: unknown, request?: unknown) => Promise<{ value?: SyncBackendState; error?: string }>>();
  const ipcMain = { handle: (channel: string, handler: never) => { handlers.set(channel, handler); } } as unknown as IpcMain;
  const settings = new SettingsStore(join(folder, 'settings.json'));
  let status: CloudKitStatus | undefined = { entitled: false };
  const changed: unknown[] = [];
  let setUps = 0;
  registerSyncSettings({ ipcMain, owner: () => true, windowOwner: () => false, setUp: () => { setUps++; }, settings, cloudKit: async () => status, changed: (value) => changed.push(value.sync) });
  const state = () => handlers.get(channels.syncBackend)!({});
  const save = (request: unknown) => handlers.get(channels.saveSyncBackend)!({}, request);
  assert.deepEqual((await state()).value, { available: true }, 'not offered by a build without the entitlements');
  assert.equal((await save({ backend: { kind: 'icloud' } })).error, 'iCloud sync is not available in this build of ImageFlow.');
  status = { entitled: true, container: 'iCloud.test', environment: 'Production', accountStatus: 'noAccount' };
  assert.deepEqual((await state()).value?.icloud, { available: false, message: 'Sign in to iCloud, or turn on iCloud for ImageFlow.' });
  assert.equal((await save({ backend: { kind: 'icloud' } })).error, 'Sign in to iCloud, or turn on iCloud for ImageFlow.');
  assert.equal(settings.value.sync, undefined, 'nothing is preselected or saved');
  status = { ...status, accountStatus: 'available' };
  assert.deepEqual((await save({ backend: { kind: 'icloud' } })).value?.icloud, { available: true });
  assert.deepEqual(settings.value.sync, { kind: 'icloud' });
  assert.deepEqual(changed, [{ kind: 'icloud' }]);
  // The one click begins a set-up, and the app opens the Sync window; saving it again does neither.
  const setup = settings.value.syncSetup;
  assert.ok(setup && setUps === 1);
  await save({ backend: { kind: 'icloud' } });
  assert.deepEqual([settings.value.syncSetup, setUps], [setup, 1]);
  assert.match((await handlers.get(channels.syncCleanUpPlan)!({})).error ?? '', /only available to the Sync window/);
  assert.match((await save({ backend: { kind: 'icloud', extra: true } })).error ?? '', /Invalid sync setting/);
  assert.match((await save({ backend: { kind: 's3', endpoint: 'https://s3.example.com', region: 'auto', bucket: 'books' } })).error ?? '', /Invalid sync setting/);
  // Turning sync off clears the setting cleanly.
  await save(null);
  assert.equal(settings.value.sync, undefined);
  await save({ backend: { kind: 'icloud' } });
  // A build without the entitlements (development, ad-hoc) does not offer iCloud, and a setting that names it leaves
  // sync off, saying so, instead of failing or syncing.
  setICloudEntitled(false);
  status = { entitled: false };
  assert.equal((await state()).value?.icloud, undefined);
  assert.match((await state()).value?.unusable ?? '', /sync is off/);
  assert.equal(usableBackend(settings.value.sync), undefined);
  assert.deepEqual(usableBackend(settings.value.sync, true), { kind: 'icloud' });
  assert.equal((await save({ backend: { kind: 'icloud' } })).error, 'iCloud sync is not available in this build of ImageFlow.');
  assert.equal(new SyncService(() => usableBackend(settings.value.sync), { cloudKit: () => new FakeCloudKit() }).configured, false);
  // A beta settings.json that still names the removed S3 backend loads cleanly with sync off and preserves other settings.
  const legacyFile = join(folder, 'legacy-s3.json');
  await writeFile(legacyFile, JSON.stringify({ appearance: 'dark', sync: { kind: 's3', endpoint: 'https://s3.example.com', region: 'auto', bucket: 'books' }, syncSetup: '11111111-1111-4111-8111-111111111111' }));
  const legacy = new SettingsStore(legacyFile);
  await legacy.load();
  assert.equal(legacy.value.appearance, 'dark');
  assert.equal(legacy.value.sync, undefined);
  assert.equal(legacy.value.syncSetup, undefined);
});

test('usage: what each book stores, from the key indexes', async () => {
  const { native, store } = make();
  const remote = new StoreRemote(store, { keyIndex: new MemoryKeyIndexCache() });
  await remote.remoteId();
  assert.deepEqual(await remote.usage(book), { bytes: 0, originals: 0, previews: 0, covers: 0 });
  await remote.putBlob(contentBlobKey(book, 'c'.repeat(64)), bytes('x'.repeat(1000)));
  await remote.putBlob(contentBlobKey(other, 'c'.repeat(64)), bytes('y'.repeat(300_000)));
  assert.deepEqual(await remote.usage(book), { bytes: 1000, originals: 0, previews: 0, covers: 0 });
  assert.deepEqual(await remote.usage(other), { bytes: 300_000, originals: 0, previews: 0, covers: 0 });
  // Counted again from the index: one change-feed request, no listing.
  native.calls.length = 0;
  assert.equal((await remote.usage(other)).bytes, 300_000);
  assert.equal(native.calls.filter((call) => call === 'changes').length, 1, native.calls.join(', '));
  // A deleted book counts only its tombstone.
  await remote.deleteBook(other);
  assert.ok((await remote.usage(other)).bytes < 200);
});

test('storage reads in the units Finder uses', () => {
  assert.equal(formatStorage(0), '0 bytes');
  assert.equal(formatStorage(999), '999 bytes');
  assert.equal(formatStorage(1500), '2 KB');
  assert.equal(formatStorage(2_345_678), '2.3 MB');
  assert.equal(formatStorage(4_870_000_000), '4.9 GB');
  assert.equal(formatStorage(12_000_000_000_000), '12 TB');
});

test('cloudkit store: a commit goes up with its snapshot in one request, all or nothing', async () => {
  const { native, store } = make();
  const remote = new StoreRemote(store);
  const state = bytes('{"snapshot":1}');
  const sha256 = createHash('sha256').update(state).digest('hex');
  const stateKey = contentBlobKey(book, sha256);
  const first = '6a1f2b3c-4d5e-4f60-8a71-9b2c3d4e5f60';
  await remote.putCommit({ ...header(first), stateDigest: sha256 }, { state: { key: stateKey, bytes: state, sha256 } });
  assert.deepEqual(native.calls.filter((call) => call.startsWith('put')), ['putAllIfAbsent'], 'one request for both');
  assert.deepEqual(await store.get(stateKey), state);
  assert.equal(ids(await remote.listCommits(book)).length, 1);

  // The snapshot is there already (pushed before): the request stores nothing, and the commit goes up on its own.
  native.calls.length = 0;
  const second = '7b2a3c4d-5e6f-4a70-8b81-ac3d4e5f6071';
  await remote.putCommit({ ...header(second, [first]), stateDigest: sha256 }, { state: { key: stateKey, bytes: state, sha256 } });
  assert.deepEqual(native.calls.filter((call) => call.startsWith('put')), ['putAllIfAbsent', 'putIfAbsent', 'putIfAbsent']);
  assert.deepEqual(ids(await remote.listCommits(book)), [first, second].sort());

  // The same commit sent again is the same commit; one that differs is refused.
  await remote.putCommit({ ...header(second, [first]), stateDigest: sha256 }, { state: { key: stateKey, bytes: state, sha256 } });
  await assert.rejects(remote.putCommit({ ...header(second, []), stateDigest: sha256 }, { state: { key: stateKey, bytes: state, sha256 } }), /different commit/);
  // A snapshot whose bytes are not the ones named is never stored.
  await assert.rejects(remote.putCommit(header('8c3b4d5e-6f70-4b81-9c92-bd4e5f607182'), { state: { key: contentBlobKey(book, 'c'.repeat(64)), bytes: state, sha256: 'c'.repeat(64) } }), /SHA-256/);
});

test('cloudkit remote: a batch with an object already there falls back without losing the others', async () => {
  const { native, store } = make();
  const remote = new StoreRemote(store);
  const first = bytes('first');
  const second = bytes('second');
  const firstKey = contentBlobKey(book, createHash('sha256').update(first).digest('hex'));
  const secondKey = contentBlobKey(book, createHash('sha256').update(second).digest('hex'));
  await remote.putBlob(firstKey, first);
  await remote.listBook(book); // Start the key index, which successful batch writes must keep up to date.
  native.calls.length = 0;
  await remote.putBlobs([{ key: firstKey, bytes: first }, { key: secondKey, bytes: second }]);
  assert.deepEqual(native.calls.filter((call) => call.startsWith('put')), ['putAllIfAbsent', 'putIfAbsent', 'putIfAbsent']);
  assert.deepEqual(await store.get(firstKey), first);
  assert.deepEqual(await store.get(secondKey), second);
  assert.equal(await remote.listsBlob(secondKey), true, 'the batch is noted in the key index');
});

test('cloudkit store: objects are stored together only in one book and small enough; a zone deleted meanwhile is made again', async () => {
  const { native, store } = make();
  assert.equal(await store.putAllIfAbsent([{ key: 'books/' + book + '/content/a', bytes: bytes('a') }, { key: 'books/' + other + '/content/b', bytes: bytes('b') }]), undefined);
  assert.equal(await store.putAllIfAbsent([{ key: 'books/' + book + '/content/big', bytes: new Uint8Array(CloudKitStore.inlineLimit + 1) }]), undefined);
  assert.equal(await store.putAllIfAbsent([{ key: 'books/' + book + '/content/c', bytes: new Uint8Array(CloudKitStore.inlineLimit) },
    { key: 'books/' + book + '/content/d', bytes: new Uint8Array(CloudKitStore.inlineLimit) }]), undefined, 'together too large for one request');
  assert.deepEqual(native.calls.filter((call) => call === 'putAllIfAbsent'), []);
  assert.deepEqual(await store.putAllIfAbsent([{ key: 'books/' + book + '/content/e', bytes: bytes('e') }]), { created: true });
  native.userDeletes(book);
  assert.deepEqual(await store.putAllIfAbsent([{ key: 'books/' + book + '/content/f', bytes: bytes('f') }]), { created: true });
  assert.deepEqual(await store.get('books/' + book + '/content/f'), bytes('f'));
  // An addon built before it has none: the caller stores one by one.
  const { store: older } = make();
  (older as unknown as { native: { putAllIfAbsent?: unknown } }).native.putAllIfAbsent = undefined;
  assert.equal(await older.putAllIfAbsent([{ key: 'books/' + book + '/content/g', bytes: bytes('g') }]), undefined);
});

test('a commit stored with its snapshot one by one: the snapshot upload stops with the signal, before the commit and its account check', async () => {
  const { MemoryStore } = await import('../desktop/sync-store');
  const memory = new MemoryStore();
  const controller = new AbortController();
  const order: string[] = [];
  const store = new Proxy(memory, { get(target, name, receiver) {
    if (name !== 'putIfAbsent') return Reflect.get(target, name, receiver);
    return async (key: string, ...rest: unknown[]) => {
      order.push(key.includes('/content/') ? 'snapshot' : 'commit');
      const result = await (target.putIfAbsent as (...args: unknown[]) => Promise<unknown>).call(target, key, ...rest);
      if (key.includes('/content/')) controller.abort(new Error('edited'));
      return result;
    };
  } });
  const remote = new StoreRemote(store, { beforeCommit: async () => { order.push('account'); } });
  const state = bytes('{"snapshot":2}');
  const sha256 = createHash('sha256').update(state).digest('hex');
  await assert.rejects(remote.putCommit({ ...header('9d4c5e6f-7081-4c92-ada3-ce5f60718293'), stateDigest: sha256 },
    { state: { key: contentBlobKey(book, sha256), bytes: state, sha256 }, signal: controller.signal }), /edited/);
  assert.deepEqual(order, ['snapshot'], 'no account check and no commit after the stop');
  assert.deepEqual(await remote.listCommits(book), []);
  // Without a stop: the snapshot, then the account check right before the commit.
  order.length = 0;
  await remote.putCommit({ ...header('9d4c5e6f-7081-4c92-ada3-ce5f60718293'), stateDigest: sha256 }, { state: { key: contentBlobKey(book, sha256), bytes: state, sha256 } });
  assert.deepEqual(order, ['snapshot', 'account', 'commit']);
});

test('cloudkit store: the same record twice is not sent in one request', async () => {
  const { native, store } = make();
  assert.equal(await store.putAllIfAbsent([{ key: 'books/' + book + '/content/a', bytes: bytes('a') }, { key: 'books/' + book + '/content/a', bytes: bytes('a') }]), undefined);
  assert.deepEqual(native.calls.filter((call) => call === 'putAllIfAbsent'), []);
});
