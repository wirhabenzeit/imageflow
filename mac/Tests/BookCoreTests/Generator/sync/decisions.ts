// The rest of src/sync-snapshot.ts: the keys of a remote, the tips of a history, and what a sync decides from them.
import { blobKeyPattern, bookIdOfDeletedMarker, bookIdOfPrefix, bookPrefix, capturedAhead, changedOriginals, changedProperties, commitKey, contentBlobKey, coverBlobKey, decideSync, deletedMarkerKey, deriveTips, factsAhead, noProperties, originalBlobKey, proxyBlobKey, snapshotsPrefix, tombstoneKey, withCaptureOf } from '../../../../../src/sync-snapshot';
import type { CommitHeader } from '../../../../../src/sync-snapshot';
import { canonicalJson } from '../../../../../src/canonical-json';
import { sha } from '../merge/edits';
import { Random, seedOf } from '../shared';
import type { Json } from '../shared';
import type { Topic } from './records';

const book = '11111111-2222-4333-8444-555555555555', digest = sha('one');
export function keys(): Topic {
  const ids = [book, book.toUpperCase(), '11111111-2222-9333-0444-555555555555', book + '/', '../' + book.slice(3), '', book + '\n'], hashes = [digest, digest.toUpperCase(), digest.slice(1), '']; // any version of a UUID
  const attempt = (make: () => string) => { try { return make(); } catch { return null; } };
  const makers: Record<string, (...args: string[]) => string> = { book: bookPrefix, snapshots: snapshotsPrefix, commit: commitKey, tombstone: tombstoneKey, deletedMarker: deletedMarkerKey, content: contentBlobKey, original: originalBlobKey, preview: proxyBlobKey, cover: coverBlobKey };
  const made = [...['book', 'snapshots', 'tombstone', 'deletedMarker'].flatMap((name) => ids.map((id) => [name, id])), ...ids.flatMap((id) => [['commit', id, book], ['commit', book, id]]), ...['content', 'cover'].flatMap((name) => [...ids.map((id) => [name, id, digest]), ...hashes.map((hash) => [name, book, hash])]),
    ...['.jpg', '.png', '.heic', '.JPG', '', 'jpg'].flatMap((ext) => [['original', book, digest, ext], ['preview', book, digest, ext]]), ...hashes.flatMap((hash) => [['original', book, hash, '.jpg'], ['preview', book, hash, '.jpg']])].map(([name, ...args]) => ({ make: name, args, is: attempt(() => makers[name](...args)) }));
  const found = [...made.flatMap(({ is }) => is === null ? [] : [is, is + 'x', is + '\n', '/' + is, is.replace('books/', 'book/'), is.replace(/\/[^/]*$/, '')]), ...ids.flatMap((id) => ['deleted/' + id + '.json', 'deleted/' + id, 'books/' + id, 'books/' + id + '/']), 'books/', 'books//', 'deleted/.json', 'deleted/', '', 'remote.json',
    ...['.', '.a1', '.' + 'a'.repeat(10), '.' + 'a'.repeat(11), '.tar.gz', '-preview-v1.jpg'].map((end) => 'books/' + book + '/originals/' + digest + end), ...['-preview-v1.jpeg', '-preview-v2.jpg', '.jpg'].map((end) => 'books/' + book + '/proxies/' + digest + end), 'books/' + book + '/other/' + digest];
  return { cases: [...made, ...[...new Set(found)].map((key) => ({ key, isBlob: blobKeyPattern.test(key), marker: bookIdOfDeletedMarker(key) ?? null, prefix: bookIdOfPrefix(key) ?? null }))] };
}

const header = (commitId: string, parents: string[], createdAt: string, revision = digest): CommitHeader => ({ version: 2, commitId, bookId: book, parents, bookStateRevision: revision, createdAt, title: 'T', stateDigest: digest });
/** Histories with their tips: times that tie or are written with fractions, IDs in both cases, and IDs that come twice. */
export function tips(): Topic {
  const { int, pick, next, some } = new Random(seedOf('tips')), hex = '0123456789abcdefABCDEF', digits = (n: number) => Array.from({ length: n }, () => hex[int(hex.length)]).join('');
  const times = ['2026-12-01T10:20:30Z', '2026-12-01T10:20:30.0Z', '2026-12-01T10:20:30.000Z', '2026-12-01T10:20:30.5Z', '2026-12-01T10:20:30.45Z', '2026-12-01T10:20:31Z', '2025-12-01T10:20:30.999Z', '2026-12-01T09:59:59Z'];
  const cases = Array.from({ length: 200 }, () => {
    const commits: CommitHeader[] = [], close = digits(4);
    for (let n = int(10); n > 0; n--) {
      // Close to each other, so that only the case of a letter or the last digit may tell two IDs apart.
      const commitId = next() < .1 && commits.length ? pick(commits).commitId : digits(8).slice(0, next() < .5 ? 0 : 8).padEnd(8, 'aA'[int(2)]) + '-' + close + '-4333-8444-' + 'a'.repeat(10) + digits(2);
      commits.push(header(commitId, next() < .6 ? some(commits, int(3)).map((one) => one.commitId) : [], pick(times)));
    }
    return { commits: commits.map((one) => [one.commitId, one.parents, one.createdAt]), tips: deriveTips(commits).map((one) => one.commitId + ' ' + one.createdAt) };
  });
  return { cases };
}

/** Every combination `decideSync` tells apart. */
export function decisions(): Topic {
  const [a, b, c] = ['a', 'b', 'c'].map((name) => name.repeat(8) + '-2222-4333-8444-555555555555'), [one, two, three] = ['one', 'two', 'three'].map(sha), at = '2026-12-01T10:20:30Z', flags = [false, true], cases: Json[] = [];
  const histories = [[], [header(a, [], at, one)], [header(a, [], at, one), header(b, [a], at, two)], [header(a, [], at, one), header(b, [a], at, two), header(c, [a], at, three)]];
  for (const commits of histories) for (const lastSynced of [undefined, { commitId: a, bookStateRevision: one }, { commitId: b, bookStateRevision: two }]) for (const localRevision of [one, two, three]) for (const localLegacyRevision of [undefined, two, '']) for (const factsChanged of flags) for (const pullInProgress of flags) {
    const { action, ...more } = decideSync({ pullInProgress, tips: deriveTips(commits), commits, lastSynced, localRevision, localLegacyRevision, factsChanged }) as Json;
    cases.push({ commits: commits.length, lastSynced: lastSynced ?? null, localRevision, ...(localLegacyRevision === undefined ? {} : { localLegacyRevision }), factsChanged, pullInProgress, is: [action, ...(more.tips ?? (more.tip ? [more.tip] : [])).map((tip: Json) => tip.commitId), ...(more.thenPush === undefined ? [] : [more.thenPush])] });
  }
  return { history: histories.at(-1), cases };
}

/** What changed on this Mac since the last sync, for photos with and without a file. */
export function observed(): Topic {
  const { pick, next } = new Random(seedOf('observed')), ids = ['a', 'b', '7', 'é', 'e\u0301'], values = ['1', '2', noProperties];
  const some = () => Object.fromEntries(ids.filter(() => next() < .6).map((id) => [id, pick(values)]));
  const cases = Array.from({ length: 300 }, (_, n) => {
    const here = some(), keys = some(), props = some(), synced = n % 5 ? { commitId: book, bookStateRevision: digest, photoDigests: some(), ...(n % 2 ? { localDigests: some() } : {}), ...(n % 3 ? { localKeys: some() } : {}), ...(n % 4 ? { localProps: some() } : {}) } : undefined;
    return { here, keys, props, synced: synced ?? null, originals: [...changedOriginals(here, synced, keys)].sort(), marks: [...changedProperties(props, synced)].sort(), ...(synced ? { ahead: factsAhead(here, synced, keys, props) } : {}) };
  });
  return { cases };
}

/** `[here, there]`, and the fact both make where the one here knows the time zone better. */
export function captures(): Topic {
  const { pick, next } = new Random(seedOf('captures'));
  const times = ['2026-05-01T10:00:00', '2026-05-01T12:00:00', '2026-05-01T08:00:00', '2026-05-01T10:00', '2026-05-01T10:00:00.000', '2026-05-01T10:00:00.5', '2026-05-01T10:00:00.5009', '2026-04-30T23:30:00', '2026-05-01T24:00:00', '2026-05-02T00:00:00', '2026-02-29T10:00:00', '2026-03-01T10:00:00', '2024-02-29T10:00:00', '1969-12-31T23:59:59', '0000-01-01T00:00:00', '2026-13-01T10:00:00', '2026-05-01T10:00:60', '2026-05-01', 'x', ''];
  const offsets = ['+02:00', '+00:00', '-00:00', 'Z', '-02:00', '+05:30', '+14:00', '-12:00', '+24:00', '+02:60', '', null], verified = ['2026-12-01T10:20:30Z', '2026-12-01T10:20:30.123Z', '2026-12-02T10:20:30Z'];
  const fact = (): Json => ({ ...(next() < .93 ? { captured: { dateTime: next() < .7 ? pick(times.slice(0, 5)) : pick(times), offset: next() < .7 ? pick(offsets.slice(0, 6)) : pick(offsets) } } : {}), verified: pick(verified), ...(next() < .5 ? { extra: { ...(next() < .7 ? { offsetGuessed: pick([true, true, false, 'true']) } : {}), ...(next() < .5 ? { rating: 5 } : {}) } } : {}) });
  const cases: Json[] = [], add = (here: Json, there: Json) => { const merged = withCaptureOf(there, here); cases.push([here, there, ...(capturedAhead(here, there) ? [canonicalJson(merged)] : [])]); if (!capturedAhead(here, there) && merged !== there) throw new Error('A fact changes that is not ahead.'); };
  for (let n = 0; n < 800; n++) { const here = fact(), there = fact(); add(here, there); }
  // The same moment in two zones, however each time is written: what chance rarely finds.
  for (const a of times) for (const b of times) { const here = { captured: { dateTime: a, offset: '+02:00' }, verified: verified[1] }, there = { captured: { dateTime: b, offset: 'Z' }, verified: verified[0] }; add(here, there); }
  return { cases };
}
