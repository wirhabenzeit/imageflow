import assert from 'node:assert/strict';
import { test } from 'node:test';
import { setImmediate as settled } from 'node:timers/promises';
import { followLibrary } from '../src/useBookLibrary';
import type { BookDownload, LibraryBook, LibraryRemote, Result } from '../src/desktop';

function pending<T>() {
  let resolve!: (value: T) => void;
  const promise = new Promise<T>((done) => { resolve = done; });
  return { promise, resolve };
}
const listing = (remoteId: string) => ({ value: { remoteId, name: 'Sync', books: [{ bookId: 'id' }] } });
const book = (title: string) => ({ value: { bookId: 'id', title, versions: 1 } });

function fixture(sync = false) {
  const snapshots = pending<BookDownload[]>();
  const lists: ReturnType<typeof pending<Result<LibraryRemote>>>[] = [];
  const reads: ReturnType<typeof pending<Result<LibraryBook>>>[] = [];
  let progress!: (downloads: BookDownload[]) => void;
  const shown = { remote: '', local: 0, downloads: [] as BookDownload[], title: '', load: (_id: string) => {} };
  const reader = followLibrary({
    recentDocuments: async () => ({ value: [] }),
    libraryRemote: () => { const list = pending<Result<LibraryRemote>>(); lists.push(list); return list.promise; },
    libraryBook: () => { const read = pending<Result<LibraryBook>>(); reads.push(read); return read.promise; },
    downloads: () => snapshots.promise,
    onDownloadsChanged: (listener) => { progress = listener; return () => {}; },
    onRecentsChanged: () => () => {},
  }, sync, {
    error: (message) => assert.fail(message),
    local: () => { shown.local++; },
    listing: (remote, load) => { shown.remote = remote && 'remoteId' in remote ? remote.remoteId : ''; shown.load = load; },
    details: ({ id }) => { shown.title = !id ? '' : 'title' in id ? id.title : id.error; },
    downloads: (downloads) => { shown.downloads = downloads; },
  });
  return { reader, shown, progress, snapshots, lists, reads };
}

test('local books appear first and later library reads and progress events win over stale snapshots', async () => {
  const { reader, shown, progress, snapshots, lists } = fixture();
  await settled();
  assert.equal(shown.local, 1);
  const next = reader.read();
  await settled();
  lists[1].resolve(listing('current'));
  await next;
  lists[0].resolve(listing('old'));
  progress([{ bookId: 'id', done: 3 }]);
  snapshots.resolve([]);
  await settled();
  assert.equal(shown.remote, 'current');
  assert.equal(shown.downloads[0].done, 3);
  reader.stop();
});

test('detail reads are deduplicated and isolated across remotes and unmount', async () => {
  const { reader, shown, lists, reads } = fixture();
  await settled();
  lists[0].resolve(listing('A'));
  await settled();
  const oldLoad = shown.load;
  oldLoad('id');
  oldLoad('id');
  assert.equal(reads.length, 1);
  void reader.read();
  await settled();
  lists[1].resolve(listing('B'));
  await settled();
  oldLoad('id');
  shown.load('id');
  assert.equal(reads.length, 2);
  reads[1].resolve(book('B'));
  await settled();
  reads[0].resolve(book('A'));
  await settled();
  assert.equal(shown.title, 'B');
  void reader.read();
  await settled();
  lists[2].resolve(listing('C'));
  await settled();
  assert.equal(shown.title, '');
  shown.load('id');
  reader.stop();
  reads[2].resolve(book('C'));
  await settled();
  assert.equal(shown.title, '');
});

test('failed book reads can retry and a failed refresh keeps known details on the same remote', async () => {
  const { reader, shown, lists, reads } = fixture(true);
  await settled();
  lists[0].resolve(listing('A'));
  await settled();
  shown.load('id');
  reads[0].resolve({ error: 'offline' });
  await settled();
  assert.equal(shown.title, 'offline');
  shown.load('id');
  assert.equal(shown.title, '', 'retry clears the error while the request is pending');
  shown.load('id');
  assert.equal(reads.length, 2, 'only one retry is in flight');
  reads[1].resolve(book('Title'));
  await settled();
  void reader.read(true);
  await settled();
  lists[1].resolve(listing('A'));
  await settled();
  shown.load('id');
  assert.equal(shown.title, 'Title', 'refresh keeps known details while the request is pending');
  reads[2].resolve({ error: 'offline' });
  await settled();
  assert.equal(shown.title, 'Title');
  reader.stop();
});
