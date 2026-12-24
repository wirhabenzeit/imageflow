// What a remote may hold: records with one thing changed, texts written by others, and the two things every record rests
// on, canonical JSON and its digest.
import { computeBookStateRevision } from '../../../../../src/book-revision';
import { canonicalJson } from '../../../../../src/canonical-json';
import { photoIndexSchema, projectSchema, unsupportedBookMessage } from '../../../../../src/project';
import { missingOwnedContent, newerStateBlob, NewerSyncFormatError, readBookTombstone, readCommitHeader, readRemoteIdentity, stateBlobSchema } from '../../../../../src/sync-snapshot';
import { jsonCases } from '../documents';
import { sha } from '../merge/edits';
import { clone, Random, seedOf } from '../shared';
import type { Json } from '../shared';
import { hash } from './states';

/** A file of cases, and what they share. */
export type Topic = { cases: Json[]; [shared: string]: Json };
type Path = (string | number)[];
const at = (root: Json, path: Path): Json => path.reduce((value, key) => value[key], root);
const paths = (value: Json, path: Path = []): Path[] => value && typeof value === 'object' ? [path, ...Object.entries(value).flatMap(([key, v]) => paths(v, [...path, Array.isArray(value) ? Number(key) : key]))] : [path];
type Change = { path: Path; value?: Json };
/** `__proto__` becomes a key like any other, as JSON.parse reads it. */
function changed(base: Json, { path, ...change }: Change): Json {
  if (!path.length) return clone(change.value);
  const copy = clone(base), parent = at(copy, path.slice(0, -1)), key = path.at(-1)!;
  if ('value' in change) Object.defineProperty(parent, key, { value: change.value, enumerable: true, configurable: true, writable: true }); else if (Array.isArray(parent)) parent.splice(key as number, 1); else delete parent[key];
  return JSON.parse(JSON.stringify(copy));
}
function changes(base: Json, count: number, name: string, values: Json[], keys: string[], asked: Change[]): Change[] {
  const { pick, next, int } = new Random(seedOf(name)), all = paths(base), made = new Map(asked.map((one) => [JSON.stringify(one), one]));
  while (made.size < count + asked.length) {
    const path = pick(all), target = at(base, path), kind = next();
    let change: Change;
    if (kind < .5 && target && typeof target === 'object') change = { path: [...path, Array.isArray(target) ? int(target.length + 1) : pick(keys)], value: pick(values) };
    else if (!path.length) continue;
    else if (kind < .7) change = { path };
    else change = { path, value: kind < .8 ? clone(at(base, pick(all))) : pick(values) };
    made.set(JSON.stringify(change), change);
  }
  return [...made.values()];
}

const id = '11111111-2222-4333-8444-555555555555', digest = sha('one'), instant = '2026-12-01T10:20:30.123Z';
const instants = ['2026-12-01T10:20:30Z', '2026-12-01T10:20Z', '2026-12-01T10:20:30', '2026-12-01T10:20:30+00:00', '2026-12-01T10:20:30.Z', '2026-12-01T10:20:30.1234567890Z', '2026-12-01t10:20:30z', '2026-02-29T00:00:00Z', '2024-02-29T00:00:00Z', '2000-02-29T00:00:00Z', '1900-02-29T00:00:00Z', '0000-02-29T00:00:00Z', '2026-04-31T00:00:00Z', '2026-13-01T00:00:00Z',
  '2026-00-10T00:00:00Z', '2026-01-00T00:00:00Z', '2026-12-31T23:59:59Z', '2026-12-31T24:00:00Z', '2026-12-31T23:60:00Z', '2026-12-31T23:59:60Z', '2026-12-01T10:20:30.123Z\n', ' 2026-12-01T10:20:30Z', '２026-12-01T10:20:30Z', '2026-12-01T10:20:30.12٣Z', '12026-12-01T10:20:30Z', '2026-12-01 10:20:30Z', ''];
const uuids = [id.toUpperCase(), '11111111-2222-9333-8444-555555555555', '11111111-2222-4333-C444-555555555555', '11111111-2222-1333-b444-55555555555F', '00000000-0000-0000-0000-000000000000', 'ffffffff-ffff-ffff-ffff-ffffffffffff', 'FFFFFFFF-FFFF-FFFF-FFFF-FFFFFFFFFFFF', id + '\n', '{' + id + '}', id.replaceAll('-', '')];
const hashes = [digest.toUpperCase(), digest.slice(1), digest + 'a', digest + '\n', digest.slice(1) + 'g', ''];
const common = [null, true, false, 0, 1, 2, 3, -1, 1.5, 1e300, '', 'x', '1', [], {}, [1], { a: 1 }, digest, id, instant, ...hashes, 'constructor'];
const names = ['version', 'later', '__proto__', 'constructor', 'toString', '7', '', 'é'];
const each = (path: Path, values: Json[]): Change[] => values.map((value) => ({ path, value }));

/** A small book with everything a snapshot can hold. */
const fact = { digest, width: 4000, height: 3000, captured: { dateTime: '2026-05-01T10:00:00', offset: '+02:00' }, location: { latitude: 68.1, longitude: -13.5 }, camera: { make: 'M', model: 'N' }, verified: instant, revisions: { revision: 'r', contentRevision: 'c' }, provided: { title: 'T', caption: 'C', credit: 'D', altText: 'A' }, extra: { rating: 5, nested: { b: 1 } } };
const blob: Json = {
  version: 1,
  project: { schemaVersion: 4, title: 'Two', bookId: id, template: { id: 't', version: '1' }, params: {}, texts: { a: 'texts/a.md', b: { path: 'b.md', linked: true, dialect: 'gfm' } }, files: { c: 'files/c.gpx' }, spreads: [{ id: 's', definition: 'photo', params: {}, boxes: { hero: { photo: 'p', params: {} } }, elements: {} }] },
  photos: { p: { path: 'photos/p.jpg' }, l: { path: 'l.jpg', linked: true }, q: { photos: { cloud: 'AbCdEfGh12345', name: 'q.heic' } } },
  assetsMeta: { version: 1, assets: { p: fact } }, content: { 'texts/a.md': digest, 'files/c.gpx': sha('c'), 'template/index.tsx': sha('t') },
  originals: { p: { digest, ext: '.jpg' } }, named: { p: { digest, at: instant, by: 'Mac' } }, proxies: { [digest]: { sha256: sha('proxy'), ext: '.jpg' } }, mirror: { 'markdown:b': { digest, ext: '.md', observed: instant } },
};
const contentPaths = ['texts/', 'texts/a', 'texts//a', 'texts/a/', 'texts/./a', 'texts/../a', 'texts/..a', 'texts/...', 'texts/a\\b', '/texts/a', 'Texts/a', 'photos/a.jpg', 'template/é.ts', 'template/e\u0301.ts', 'files/\na', 'files/a\nb', 'files/\u2028', 'files/\u0085', 'files/\r', 'files/ ', 'files/😀', 'texts', 'project.json',
  'texts/' + 'a'.repeat(1018), 'texts/' + 'a'.repeat(1019), 'texts/' + '😀'.repeat(1018), 'texts/' + '😀'.repeat(1019), 'texts/' + 'e\u0301'.repeat(509), 'texts/' + 'e\u0301'.repeat(510)];
const mirrorKeys = ['markdown:a', 'file:a', 'photo:a', 'markdown:', 'file:a.', 'file:.a', 'file:a-', 'file:-a', 'file:a.b', 'file:_a', 'file:a_', 'file:é', 'markdown:' + 'a'.repeat(128), 'markdown:' + 'a'.repeat(129), 'markdown:a\n', 'Markdown:a', 'file:a b', 'file:aé'];
const extensions = ['.jpg', '.JPG', 'jpg', '.', '', '.a1', '.' + 'a'.repeat(10), '.' + 'a'.repeat(11), '.jpg\n', '.é', '.tar.gz', '.png', '.jpeg'];

/** What `fetchStateBytes` of desktop/sync-engine.ts makes of a value that was stored whole. */
async function reading(value: Json): Promise<Json> {
  const parsed = stateBlobSchema.safeParse(value);
  if (!parsed.success) return newerStateBlob(value) ? 'newer' : 'unreadable';
  if (unsupportedBookMessage(parsed.data.project)) return 'newer';
  const project = projectSchema.safeParse(parsed.data.project), photos = photoIndexSchema.safeParse(parsed.data.photos), missing = project.success ? missingOwnedContent(parsed.data.project, parsed.data.content) : [];
  const attempt = async <T,>(make: () => T | Promise<T>) => { try { return await make(); } catch { return 'throws'; } };
  const inputs = project.success && photos.success ? { project: project.data, photos: photos.data, contentDigests: parsed.data.content } : undefined;
  return { digest: await attempt(() => sha(canonicalJson(parsed.data))), ...(inputs ? { revision: await attempt(() => computeBookStateRevision(inputs)) } : {}), ...(missing.length ? { missing } : {}) };
}
export async function blobs(): Promise<Topic> {
  const inAsset = ['assetsMeta', 'assets', 'p'], asked = [
    ...contentPaths.map((path) => ({ path: ['content', path], value: digest })), ...mirrorKeys.map((key) => ({ path: ['mirror', key], value: blob.mirror['markdown:b'] })), ...[digest, ...hashes].map((key) => ({ path: ['proxies', key], value: { sha256: digest, ext: '.png' } })),
    ...each(['originals', 'p', 'ext'], extensions), ...each(['proxies', digest, 'ext'], extensions), ...each(['mirror', 'markdown:b', 'ext'], extensions), ...each(['named', 'p', 'at'], instants), ...each([...inAsset, 'verified'], instants), ...each(['mirror', 'markdown:b', 'observed'], instants),
    ...each(['named', 'p', 'by'], ['', 'a'.repeat(100), 'a'.repeat(101), '😀'.repeat(100), '😀'.repeat(101), 'e\u0301'.repeat(51), null]), ...each([...inAsset, 'width'], [0, 1, 1.5, -1, 2 ** 53 - 1, 2 ** 53, 1e300, '1']), ...each([...inAsset, 'captured', 'offset'], [null, '', 1]),
    ...each(['version'], [0, 1, 1.5, 2, 99, '2', null]), ...each(['project', 'schemaVersion'], [0, 1, 7, 8, 7.5, 1e300, '8', null]), ...each([], [null, [], 'x', 1, {}, { version: 2 }, { version: 1 }, [blob]]),
    // Unknown keys at every place, and in more than one way at once.
    ...['', 'later', '__proto__'].flatMap((key) => paths(blob).filter((path) => { const v = at(blob, path); return v && typeof v === 'object' && !Array.isArray(v); }).flatMap((path) => [{ path: [...path, key], value: 1 }, { path: [...path, key], value: { b: { __proto: 1 }, a: [1] } }])),
  ] as Change[];
  const cases = changes(blob, 900, 'blobs', [...common, ...instants.slice(0, 4), { digest, ext: '.jpg' }, { sha256: digest, ext: '.jpg' }, fact, { path: 'x.md', linked: true }, 'texts/z.md'], [...names, ...Object.keys(fact), 'digest', 'ext', 'at', 'by', 'p', 'texts/new.md', 'template/new.ts', 'title', 'linked', 'path', 'mirror', 'named'], asked);
  return { base: blob, cases: await Promise.all(cases.map(async (change) => ({ ...change, is: await reading(changed(blob, change)) }))) };
}

/** Snapshots as bytes: other spellings of the same value, and what is no JSON.  */
export async function texts(): Promise<Topic> {
  const text = canonicalJson(blob), later = (value: string) => text.replace('"title":"Two"', '"later":' + value + ',"title":"Two"'), reversed = (value: Json): Json => Array.isArray(value) ? value.map(reversed) : value && typeof value === 'object' ? Object.fromEntries(Object.entries(value).reverse().map(([k, v]) => [k, reversed(v)])) : value;
  const all: string[] = [text, JSON.stringify(blob), JSON.stringify(reversed(blob)), JSON.stringify(blob, null, 2) + '\n', '\r\n\t ' + text + ' \n', text.replaceAll('Two', '\\u0054wo'), text.replaceAll('/', '\\/'), text.replace('"version":1}', '"version":1,"version":1}'), text.replace('"title":"Two"', '"title":"One","title":"Two"'), text.replace('"title":"Two"', '"title":"Two","title":"One"'),
    text.replace('"width":4000', '"width":4000.0'), text.replace('"width":4000', '"width":4e3'), text.replace('"width":4000', '"width":4000.5'), text.replace('"width":4000', '"width":1e400'),
    later('-0'), later('[1.0,1e2,1E+21,1e-7,12345678901234567890,0.1e1,-0.0]'), later('1e400'), later('{"b":{"2":1,"10":2},"a":"\\u00e9e\\u0301"}'), later('"\\ud83d\\ude00"'), later('"\u007f\u2028"'), later('{"__proto__":{"b":1,"a":2}}'), later('{"\\u0061":1,"a":2}'),
    '\ufeff' + text, text + '\0', text + '}', text.slice(0, -1), text.slice(0, 100), '', ' ', 'null', '[]', '"x"', '{}', '{"version":1}', '{"version":2}', '{"version":1e400}', '{"version":-0}', text.replaceAll('"', "'"), text.replace(',', ',,'), later('01'), later('"\t"'), later('NaN'), later('undefined')];
  return { cases: await Promise.all(all.map(async (one) => {
    let value: Json;
    try { value = JSON.parse(one); } catch { return { text: one, digest: sha(one), is: 'incomplete' }; }
    return { text: one, digest: sha(one), is: await reading(value) };
  })) };
}

/** Commits, and the two other records: `[record, change, what is read]`, which is the bytes as stored, 'newer' or null. */
export function headers(): Topic {
  const header: Json = { version: 2, commitId: id, bookId: '22222222-2222-4333-8444-555555555555', parents: ['33333333-2222-4333-8444-555555555555'], bookStateRevision: digest, createdAt: instant, title: 'Along the coast', stateDigest: sha('state'), coverDigest: sha('cover') };
  const identity = { version: 1, remoteId: id }, tombstone = { version: 1, bookId: id, deletedAt: instant }, bases: Json = { header, identity, tombstone };
  const read = (reader: (value: unknown) => unknown, value: Json) => { try { const made = reader(value); return made === undefined ? null : canonicalJson(made) + '\n'; } catch (error) { if (error instanceof NewerSyncFormatError) return 'newer'; throw error; } };
  const versions = [0, 1, 1.5, 2, 2.5, 3, 1e300, '2', '3', null, [2]], titles = ['', 'a'.repeat(400), 'a'.repeat(401), '😀'.repeat(400), '😀'.repeat(401), 'e\u0301'.repeat(200), 'e\u0301'.repeat(201), 'e\u0301 \u00e9', '"\\/\u2028\u0001'];
  const parents = (count: number) => Array.from({ length: count }, (_, n) => id.slice(0, -2) + String(n + 10));
  const asked: Record<string, Change[]> = {
    header: [...each(['version'], versions), ...each(['commitId'], uuids), ...each(['parents', 0], uuids), ...each(['bookId'], uuids), ...each(['createdAt'], instants), ...each(['title'], titles), ...each(['stateDigest'], hashes), ...each(['coverDigest'], [...hashes, null]), ...each(['parents'], [[], parents(2), parents(16), parents(17), null, {}]), { path: ['coverDigest'] }],
    identity: [...each(['version'], versions), ...each(['remoteId'], uuids)], tombstone: [...each(['version'], versions), ...each(['bookId'], uuids), ...each(['deletedAt'], instants)],
  };
  const readers: Record<string, (value: unknown) => unknown> = { header: readCommitHeader, identity: readRemoteIdentity, tombstone: readBookTombstone };
  return { bases, cases: Object.entries(bases).flatMap(([name, base]) => changes(base, 150, name, common, [...names, 'commitId', 'bookId', 'title', 'coverDigest'], [...asked[name], ...each([], [null, [], 'x', 1, {}, { version: 1 }, { version: 2 }, { version: 3 }])]).map((change) => ({ record: name, ...change, is: read(readers[name], changed(base, change)) }))) };
}

/** `canonicalJson(JSON.parse(text))`: the texts of the `json` cases, and keys in every order UTF-16 and UTF-8 may put them. */
export function canonical(): Topic {
  const { pick, int, shuffle } = new Random(seedOf('canonical')), known = JSON.parse(jsonCases().text).cases.map(([text]: string[]) => text) as string[];
  const pieces = ['a', 'b', 'A', 'Z', '0', '1', '10', '', ' ', '"', '\\', '\u0000', '\u001f', '\u007f', '\u0080', 'é', 'e\u0301', '\u07ff', '\u0800', '\u2028', '\ud7ff', '\ue000', '\ufeff', '\ufffd', '\uffff', '😀', '\u{10000}', '\u{10ffff}', '__proto__', 'constructor'];
  const record = (depth: number): Json => Object.fromEntries(Array.from({ length: 2 + int(12) }, () => [Array.from({ length: 1 + int(3) }, () => pick(pieces)).join(''), depth && int(4) === 0 ? record(depth - 1) : int(5)]).map(([key, value]) => [key === '__proto__' ? 'proto' : key, value]));
  const made = [...known, JSON.stringify(Object.fromEntries(shuffle(pieces.filter((key) => key !== '__proto__')).map((key, n) => [key, n]))), '{"b":1,"__proto__":{"z":1,"a":2},"a":3}', ...Array.from({ length: 150 }, () => JSON.stringify(record(2)))];
  return { cases: made.map((text) => { try { return [text, canonicalJson(JSON.parse(text))]; } catch { return [text, null]; } }) };
}

/** `[text, how often, SHA-256]`, of every length around a block, and long ones. */
export function digests(): Topic {
  const counts: [string, number][] = [...Array.from({ length: 200 }, (_, n): [string, number] => ['a', n]), ['é', 1], ['e\u0301', 1], ['😀', 40], ['\u0000', 64], ['0123456789', 10_000], ['a line, 😀\n', 100_000]];
  return { cases: counts.map(([text, count]) => [text, count, hash(new TextEncoder().encode(text.repeat(count)))]) };
}
