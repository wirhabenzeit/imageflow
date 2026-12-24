// Many states of a book, and what TypeScript makes of each: its revision, its snapshot, what another Mac writes that takes
// it, the snapshot of that, and now and then the snapshot of a merge. The states are those of the merge and edit cases,
// with some of their own for the sources only a snapshot changes.
import { createHash } from 'node:crypto';
import { computeBookStateRevision, computeLegacyMergeRevision } from '../../../../../src/book-revision';
import { parseDocument, photoIndexSchema, projectSchema, withBookFormat } from '../../../../../src/project';
import type { ProjectFiles } from '../../../../../src/project';
import { mergeBookStates } from '../../../../../src/sync-merge';
import { encodeStateBlob, missingOwnedContent, portableManifests, projectManifests, verifiedStateRevision } from '../../../../../src/sync-snapshot';
import type { StateBlob } from '../../../../../src/sync-snapshot';
import { sourceLinked, sourcePath } from '../../../../../src/source-locations';
import { Cases, run as runStep } from '../edits/cases';
import { histories } from '../edits/histories';
import { mergeFamilies } from '../merge';
import { Merges } from '../merge/cases';
import { mergeEdits, sha, Skip } from '../merge/edits';
import type { Edit, Edits, Version } from '../merge/edits';
import { byLine, clone, LineBase, pretty, Random, repeatable, seedOf } from '../shared';
import type { Book, Fixture, Json } from '../shared';

type State = { files: ProjectFiles; content: Record<string, string>; missing: string[] };
export const hash = (bytes: Uint8Array) => createHash('sha256').update(bytes).digest('hex');
const schemas = { project: projectSchema, photos: photoIndexSchema };

/** Sources as no merge case has them: names in other spellings, paths of other systems, what is this Mac's own. */
function own({ raw, refs, added, note, field }: Edits): [string, Edit[]][] {
  const lightroom = (more: Json) => ({ lightroom: { catalog: 'D44F56A2-6890-40E9-A731', uuid: '8C99A2A9-17F1-46AC', ...more } }), apple = (more: Json) => ({ photos: { cloud: '4B66B535-684D:001:Ad2q9', ...more } });
  const names = ['/Volumes/Disk/a b.md', '/Users/x/Größe.md', '/Users/x/Gro\u0308ße.md', 'C:\\Users\\x\\y.md', '/a/b/', '/', '', 'plain.md', '\\\\server\\share\\ü.md', '/a/\ttab\n\u0001.md', '/a/😀.md', '/a\\b/c\\', '/imageflow-unlocated/z.md', '/a/..', '/a/\u007f\u2028.md'];
  const owned = ['texts/é.md', 'texts/e\u0301.md', 'texts/\ue000.md', 'texts/😀.md', 'texts/\uffff.md', 'texts/Z.md', 'texts/a.md', 'texts/a b/c.md', 'texts/10.md', 'texts/9.md', 'texts/"quoted".md', 'texts/\u007f\u2028.md', 'texts/tab\t.md'];
  return [
    ...names.map((path, n): [string, Edit[]] => ['linked-name', [refs('texts', 'sync_text', { path, linked: true, ...(n % 3 ? {} : { dialect: 'gfm', later: [n] }) }), refs('files', 'sync_file', { path, linked: true, later: null }), added('sync_photo', { path, linked: true, title: path })]]),
    ['owned-names', owned.map((path, n) => refs(n % 2 ? 'texts' : 'files', 'sync_' + n, n % 3 ? path.replace('texts', n % 2 ? 'texts' : 'files') : { path: path.replace('texts', n % 2 ? 'texts' : 'files'), ...(n % 2 ? { dialect: 'gfm' } : { linked: true }) }))],
    ['one-file-twice', [refs('texts', 'sync_a', note), refs('texts', 'sync_b', { path: note, dialect: 'one' }), refs('texts', '7', note)]],
    ['missing-files', [refs('texts', 'sync_b', 'texts/missing-😀.md'), refs('texts', 'sync_a', 'texts/missing-\ue000.md'), refs('files', 'sync_c', 'files/missing.gpx'), refs('files', 'sync_d', 'files/missing.gpx')]],
    ['unknown-keys-of-references', [refs('texts', 'sync_a', { path: note, dialect: 'one', later: { b: 1, a: [1.50, -0] } })]],
    ['photo-kinds', [added('sync_owned', { path: 'photos/x.jpg', linked: false, later: 1 }), added('sync_lr', { title: 'L', ...lightroom({ name: 'a.CR3', later: 1 }) }), added('sync_lr2', lightroom({ name: 'a/b' })), added('sync_ph', { ...apple({ local: '4BC793A6-43C4/L0/001', name: 'IMG_1.HEIC', later: 1 }), caption: 'c' }), added('sync_ph2', apple({ local: 'short', name: '' })),
      added('sync_both', { path: 'photos/y.jpg', ...lightroom({}) }), added('sync_linked', { ...apple({}), linked: true, path: '/a/z.jpg' }), added('10', { path: 'photos/10.jpg' }), added('9', { path: '/a/9.jpg', linked: true })]],
    ['photo-elsewhere', [added('sync_owned', { path: '/b/x.jpg', linked: true }), added('sync_lr', { path: '/b/l.jpg', linked: true }), added('sync_ph', apple({ local: 'OTHER-0000/L0/002' })), added('sync_ph2', apple({ local: 'OTHER-0000/L0/003', name: 'n.heic' })), added('sync_linked', { path: '/b/z b.jpg', linked: true }), refs('texts', 'sync_text', { path: '/b/own.md', linked: true }), refs('files', 'sync_file', 'files/own.gpx')]],
    ['titles', [field('title', 'e\u0301 \u00e9 \u{1F469}\u200d\u{1F4BB} "\\/\u2029')]], ['long-values', [raw((p) => { p.params.merge_a = 'é😀x"\n'.repeat(2500); p.future = { ['k'.repeat(3000)]: 1 }; })]],
    ['numbers', [raw((p) => { p.future = [0.1 + 0.2, 1e21, 1e20, 1e-6, 1e-7, 5e-324, 1.7976931348623157e308, 2 ** 53, -1.5e-9, 100, 123456789012345680000, 1 / 3]; })]],
    ['key-order', [raw((p) => { p.future = Object.fromEntries(['b', 'a', 'B', '10', '9', '01', '', ' ', 'é', 'e\u0301', '\uffff', '\ue000', '😀', '\ud7ff', '\u{10ffff}', 'a\u0000', 'a!', 'aa', '__proto', 'toString'].map((key, n) => [key, n])); })]],
  ];
}

function* states(book: Book, edits: Edits, all: boolean): Generator<[string, State]> {
  const { origin, run } = edits;
  const state = (v: Version): State => {
    const content = { ...v.template }, missing: string[] = [];
    for (const ref of [...Object.values(v.files.project.texts), ...Object.values(v.files.project.files)]) {
      const path = sourcePath(ref);
      if (sourceLinked(ref)) continue;
      if (path.includes('missing')) missing.push(path); else content[path] = sha(v.texts[path] ?? v.blobs[path] ?? 'missing:' + path);
    }
    return { files: v.files, content, missing: [...new Set(missing)].sort() };
  };
  const made = function* (name: string, make: () => Version): Generator<[string, State]> {
    const bytes = new Random(1);
    repeatable(() => bytes.int(256));
    let version: Version;
    try { version = make(); } catch (error) {
      // An edit made for the starter finds nothing to change in another book.
      if (error instanceof Skip || error instanceof TypeError || /^(project|photos)\.json/.test((error as Error).message)) return;
      throw error;
    }
    yield [name, state(version)];
  };
  yield ['origin', state(origin)];
  for (const [name, list] of own(edits)) yield* made(name, () => run(origin, list));
  for (const [family, make] of Object.entries(mergeFamilies)) {
    if (!all && !['mixed', 'photo', 'cover', 'photo-set'].includes(family)) continue;
    const merges = new Merges(book, edits, family, all ? 24 : 8);
    make(merges);
    for (const { name, prepare, a, b } of merges.all) for (const side of [a, b]) yield* made(family + '/' + name, () => run(run(origin, prepare), side));
  }
  // The histories of the edit cases, after each step.
  const cases = new Cases(book, 'histories');
  histories(cases, { parameters: 0, refused: 0, switches: 0, sequences: all ? 10 : 3, swaps: 0, drags: 0 });
  for (const { name, steps } of cases.all) {
    const session = cases.open();
    for (const step of steps) {
      try { runStep(session, step); } catch { continue; }
      yield ['histories/' + name, state({ ...origin, files: clone({ project: session.book.project, photoIndex: session.book.photoIndex }) })];
    }
  }
}

/** What a snapshot says of the photos: nothing, what this version writes, and what a newer one may add. The same for all states of a book. */
function derived(ids: string[]): Json[] {
  const digest = (what: string) => sha('sync ' + what), at = '2026-12-01T10:20:30.123Z';
  const fact = (id: string, n: number): Json => ({ digest: digest(id), width: 4000 + n, height: 3000, verified: at,
    ...(n % 2 ? { captured: { dateTime: '2026-05-01T10:00:00', offset: n % 3 ? '+02:00' : null } } : {}), ...(n % 3 ? { location: { latitude: 68.1 + n / 7, longitude: -13.5e-7 * n } } : {}), ...(n % 4 ? { camera: { make: 'Zoë', ...(n % 5 ? { model: 'X-😀' } : {}) } } : {}),
    ...(n % 5 ? {} : { revisions: { revision: 'r' + n, contentRevision: 'c' + n }, provided: { title: 'T', caption: '' }, extra: { rating: 5, offsetGuessed: true, colorLabel: 'röd' } }) });
  const later = (id: string, n: number): Json => { const { captured, location, camera, revisions, provided, ...rest } = fact(id, n); return { ...rest, later: { b: [1, { z: 1, a: 2 }], a: null }, 7: 'seven',
    ...(captured ? { captured: { ...captured, later: 1 } } : {}), ...(location ? { location: { ...location, altitude: 3 } } : {}), ...(camera ? { camera: { ...camera, lens: 'L' } } : {}), ...(revisions ? { revisions: { ...revisions, later: 1 }, provided: { ...provided, later: 'x' } } : {}) }; };
  const make = (one: (id: string, n: number) => Json, more: Json): Json => ({
    assetsMeta: { version: 1, assets: Object.fromEntries(ids.map((id, n) => [id, one(id, n)])), ...more },
    originals: Object.fromEntries(ids.filter((_, n) => n % 3).map((id, n) => [id, { digest: digest(id), ext: ['.jpg', '.png', '.heic', '.a1'][n % 4] }])),
    named: Object.fromEntries(ids.filter((_, n) => n % 3).map((id, n) => [id, { digest: digest(id), at, ...(n % 2 ? { by: 'Zoë’s Mac 😀' } : {}) }])),
    proxies: Object.fromEntries(ids.map((id, n) => [digest(id), { sha256: digest('proxy ' + id), ext: n % 4 ? '.jpg' : '.png' }])),
  });
  return [{ assetsMeta: { version: 1, assets: {} }, originals: {}, proxies: {} }, make(fact, {}),
    { ...make(later, { later: [{ b: 1, a: 2 }] }), named: {}, mirror: { 'markdown:sync_text': { digest: digest('mirror'), ext: '.md', observed: at }, 'file:7': { digest: digest('file'), ext: '', observed: '2026-02-28T00:00:00Z', later: { b: 1, a: 1.0 } } } }];
}

export async function stateFixture(book: Book, all: boolean): Promise<Fixture> {
  const edits = mergeEdits(book), seen = new Set<string>(), found: [string, State][] = [];
  for (const [name, state] of states(book, edits, all)) {
    const id = pretty(state);
    if (!seen.has(id)) { seen.add(id); found.push([name, state]); }
  }
  const origin = found[0][1], bases = { project: new LineBase(pretty(origin.files.project)), photos: new LineBase(pretty(origin.files.photoIndex)) };
  const extras = derived([...new Set(found.flatMap(([, { files }]) => Object.keys(files.photoIndex)))].sort());
  const { int } = new Random(seedOf('sync ' + book.name));
  // As on disk and read again: the schema of the project alone sets the format.
  const read = (files: ProjectFiles) => ({ project: projectSchema.parse(JSON.parse(pretty(files.project))), photos: photoIndexSchema.parse(JSON.parse(pretty(files.photoIndex))) });
  const snapshot = async (files: ProjectFiles, content: Record<string, string>, extra: Json) => {
    const { project, photos } = read(files), revision = await computeBookStateRevision({ project, photos, contentDigests: content });
    const blob = { version: 1, ...portableManifests(withBookFormat(project, photos), photos), ...extra, content } as StateBlob, bytes = encodeStateBlob(blob), stored = JSON.parse(new TextDecoder().decode(bytes)) as StateBlob;
    if (await verifiedStateRevision(stored, { bookStateRevision: revision }, schemas) !== revision) throw new Error('A snapshot of ' + book.name + ' does not match its revision.');
    return { revision, legacy: await computeLegacyMergeRevision({ project, photos, contentDigests: content }), blob, stored, bytes, digest: hash(bytes) };
  };
  const cases: Json[] = [];
  let merged = 0;
  for (const [n, [name, { files, content, missing }]] of found.entries()) {
    const made = await snapshot(files, content, extras[n % 3]), here = n % 4 ? int(found.length) : undefined;
    if (JSON.stringify(missingOwnedContent(made.stored.project as Json, content)) !== JSON.stringify(missing)) throw new Error('Other files are missing in ' + name);
    // What a Mac writes that takes the snapshot, and the snapshot it would send of that.
    const local = here === undefined ? {} : read(found[here][1].files), adopted = projectManifests(made.stored, local);
    const photoIndex = parseDocument(photoIndexSchema, adopted.photos, 'photos.json'), pulled = { photoIndex, project: withBookFormat(parseDocument(projectSchema, adopted.project, 'project.json'), photoIndex) };
    const again = await snapshot(pulled, content, extras[n % 3]);
    if (again.revision !== made.revision) throw new Error('The revision of ' + name + ' changes when it is taken.');
    // A merge with another state since the first one, whose snapshot each is.
    let merge: Json;
    if (n && n % 5 === 0) {
      const other = int(found.length), base = await snapshot(origin.files, origin.content, extras[0]), theirs = await snapshot(found[other][1].files, found[other][1].content, extras[0]);
      const side = ({ project, photos }: { project: unknown; photos: unknown }, digests: Json) => clone({ project, photos, content: digests }) as Json;
      const result: Json = mergeBookStates({ base: side(base.stored, origin.content), local: side(made.blob, content), remote: side(theirs.stored, found[other][1].content), texts: {}, prefer: 'remote' });
      merge = { with: other };
      if (result.ok) {
        const digests = Object.fromEntries(Object.entries<Json>(result.content).map(([path, c]) => [path, c.digest]));
        const after = await snapshot({ project: result.project, photoIndex: result.photos }, digests, extras[0]);
        Object.assign(merge, { revision: after.revision, legacy: after.legacy, digest: after.digest });
        merged++;
      }
    }
    cases.push({ name, ...(n ? { project: bases.project.delta(pretty(files.project)), photos: bases.photos.delta(pretty(files.photoIndex)) } : {}),
      content: Object.fromEntries([...new Set([...Object.keys(origin.content), ...Object.keys(content)])].filter((path) => content[path] !== origin.content[path]).map((path) => [path, content[path] ?? null])),
      ...(missing.length ? { missing } : {}), extra: n % 3, revision: made.revision, ...(made.legacy !== made.revision ? { legacy: made.legacy } : {}), bytes: made.bytes.length, digest: made.digest, ...(n < 3 ? { stored: new TextDecoder().decode(made.bytes) } : {}),
      ...(here !== undefined ? { here } : {}), ...(pretty(pulled.project) === pretty(files.project) ? {} : { pulledProject: bases.project.delta(pretty(pulled.project)) }), ...(pretty(pulled.photoIndex) === pretty(files.photoIndex) ? {} : { pulledPhotos: bases.photos.delta(pretty(pulled.photoIndex)) }),
      ...(again.digest === made.digest ? {} : { again: again.digest }), ...(merge ? { merge } : {}) });
  }
  return { name: 'states-' + book.name, text: byLine({ project: bases.project.text, photos: bases.photos.text, content: origin.content, extras, cases }, ['extras', 'cases']), report: { states: cases.length, merged } };
}
