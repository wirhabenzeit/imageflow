// The document itself: which files are a book and how they are written (`schemaCases`), what Undo makes of an earlier
// state in a book whose sources moved since (`restoreCases`), and how JSON text is read and written (`jsonCases`).
import { describeLayoutChange, planLayoutChange } from '../../../../src/layouts';
import { byLine, clone, LineBase, loadFiles, pretty, Random, repeatable } from './shared';
import type { Book, Json } from './shared';
import { bookID, restored, save } from './session';

type Path = (string | number)[];
const at = (root: Json, path: Path): Json => path.reduce((value, key) => value[key], root);
const paths = (value: Json, path: Path = []): Path[] => value && typeof value === 'object' ? [path, ...Object.entries(value).flatMap(([key, v]) => paths(v, [...path, Array.isArray(value) ? Number(key) : key]))] : [path];

/** Single changes of a book's files: `{ file, path, value }`, or a removal without `value`. With `ok` they are still a
 * book, and `project` and `photos` say how it is written. */
export function schemaCases(book: Book, count: number): { text: string; report: Json } {
  const { pick, next, int } = new Random(3), start = loadFiles(book.project, book.photos);
  const files: Json = { project: JSON.parse(book.project), photos: JSON.parse(book.photos) }, bases = { project: new LineBase(pretty(start.project)), photos: new LineBase(pretty(start.photoIndex)) };
  const all: Record<string, Path[]> = { project: paths(files.project), photos: paths(files.photos) };
  const values: Json[] = [null, true, false, 0, 1, -1, 1.5, 90, 180, 270, 45, 1e21, '', 'x', 'a b', 'constructor', '__proto__', 'é', 'left', 'photo', 'hero', '2.0.0', 'copy', 'link', '/abs/file.jpg', '../up.jpg', 'photos/a.jpg', 'files/a.gpx', 'texts/a.md', 'a'.repeat(257),
    [], {}, [1], ['hero'], ['hero', 'hero'], { a: 1 }, { path: 'texts/a.md' }, { path: 'texts/a.md', dialect: 'gfm' }, { path: '/a/b.md', linked: true }, { path: 'a.md', linked: false }, { photo: 'x', params: {} }, { photo: 'x', text: 'y', params: {} }, { crops: {} }, { params: { a: [1] } },
    { centerX: 0.5, centerY: 0.5, zoom: 1 }, { centerX: 2, centerY: 0.5, zoom: 0.5 }, { centerX: 0.5, centerY: 0.5 }, { lightroom: { catalog: '0123abcd', uuid: 'ABCDEF01' } }, { lightroom: { catalog: 'short', uuid: 'x' } }, { photos: { cloud: 'AbCdEfGh12345' } }, { definition: 'photo' }, { left: { definition: 'photo' } }, { id: 'x', definition: 'photo' },
    '11111111-2222-4333-8444-555555555555', 'not-a-uuid'];
  // What a book has in some place only, asked for everywhere it could be.
  const keys = ['id', 'definition', 'params', 'boxes', 'elements', 'pages', 'split', 'displaced', 'sets', 'crops', 'focus', 'rotation', 'mirror', 'photo', 'text', 'path', 'linked', 'dialect', 'bookId', 'format', 'importMode', 'schemaVersion', 'cover', 'template', 'texts', 'files', 'spreads', 'title', 'left', 'lightroom', 'photos', 'hash', 'future', '7', '__proto__', 'toString', 'bad key'];
  const cases: Json[] = [];
  let accepted = 0;
  const seen = new Set<string>();
  // What chance does not find: how a dialect is measured, and the spellings of the UUID of only f.
  const asked: Json[] = [...[0, 32, 33, 64, 65].flatMap((n) => [{}, { linked: true }].map((linked) => ({ file: 'project', path: ['texts', Object.keys(files.project.texts)[0]], value: { path: 'texts/a.md', ...linked, dialect: '😀'.repeat(n) } }))),
    ...['F'.repeat(8) + '-FFFF-FFFF-FFFF-' + 'F'.repeat(12), 'ffffffff-ffff-ffff-ffff-ffffffffffff', 'ffffffff-ffff-ffff-FFFF-ffffffffffff', '00000000-0000-0000-0000-000000000000', '11111111-2222-4333-8444-55555555555A', '11111111-2222-9333-8444-555555555555', '11111111-2222-4333-C444-555555555555'].map((value) => ({ file: 'project', path: ['bookId'], value }))];
  while (cases.length < count + asked.length) {
    const wanted = asked[cases.length];
    const file = next() < .8 ? 'project' : 'photos', path = [...pick(all[file])], changed = clone(files), kind = next();
    const target = at(changed[file], path);
    let change: Json;
    if (wanted) change = wanted;
    else if (kind < .45 && target && typeof target === 'object') change = { file, path: [...path, Array.isArray(target) ? int(target.length + 1) : pick(keys)], value: pick(values) };
    else if (!path.length) continue;
    else if (kind < .7) change = { file, path };
    else change = { file, path, value: kind < .8 ? clone(at(files[file], pick(all[file]))) : pick(values) };
    const name = JSON.stringify(change);
    if (seen.has(name) || name.length > 2000) continue;
    seen.add(name);
    const parent = at(changed[change.file], change.path.slice(0, -1)), key = change.path.at(-1);
    // `__proto__` as JSON.parse reads it: a key like any other.
    if ('value' in change) Object.defineProperty(parent, key, { value: change.value, enumerable: true, configurable: true, writable: true }); else if (Array.isArray(parent)) parent.splice(key, 1); else delete parent[key];
    try {
      const { project, photoIndex } = loadFiles(JSON.stringify(changed.project), JSON.stringify(changed.photos));
      cases.push({ ...change, ok: true, project: bases.project.delta(pretty(project)), photos: bases.photos.delta(pretty(photoIndex)) });
      accepted++;
    } catch (error) { cases.push({ ...change, ok: false, message: (error as Error).message }); }
  }
  return { text: byLine({ book: book.name, project: book.project, photos: book.photos, savedProject: bases.project.text, savedPhotos: bases.photos.text, cases }, ['cases']), report: { book: book.name, schemaCases: cases.length, accepted } };
}

/** Pairs of states: `then` put back into the book as it is `now`. */
export function restoreCases(book: Book, count: number): { text: string; report: Json } {
  const { pick, some, int, next } = new Random(5), start = loadFiles(book.project, book.photos), project = new LineBase(pretty(start.project)), photos = new LineBase(pretty(start.photoIndex));
  const moves: ((files: Json, n: number) => void)[] = [
    ({ photoIndex }, n) => { const id = pick(Object.keys(photoIndex)); photoIndex[id] = { ...photoIndex[id], path: '/Volumes/pictures/' + n + '.jpg', linked: true }; },
    ({ photoIndex }, n) => { const id = pick(Object.keys(photoIndex)), { path: _path, linked: _linked, ...rest } = photoIndex[id]; photoIndex[id] = { ...rest, lightroom: { catalog: 'CATALOG-0001', uuid: 'UUID-0000-' + n, name: n + '.dng' } }; },
    ({ photoIndex }, n) => { const id = pick(Object.keys(photoIndex)), { path: _path, linked: _linked, lightroom: _lightroom, ...rest } = photoIndex[id]; photoIndex[id] = { photos: { local: 'LOCAL-0001/L0/' + n, cloud: 'cloud:001:' + n }, ...rest }; },
    ({ photoIndex }) => { const id = pick(Object.keys(photoIndex)); photoIndex[id].linked = false; },
    ({ photoIndex }, n) => { photoIndex[pick(['new' + n, String(n)])] = { path: 'photos/new' + n + '.jpg', title: 'New' }; },
    ({ photoIndex }, n) => { photoIndex[pick(Object.keys(photoIndex))].title = 'Title ' + n; },
    ({ project }, n) => { project.texts[pick(Object.keys(project.texts))] = pick<Json>(['texts/moved' + n + '.md', { path: '/a/' + n + '.md', linked: true }, { path: 'texts/moved' + n + '.md', dialect: 'gfm' }, { path: '/a/' + n + '.md', linked: true, dialect: 'gfm' }]); },
    ({ project }, n) => { project.texts['text' + n] = 'texts/new' + n + '.md'; },
    ({ project }, n) => { project.files['file' + n] = 'files/new' + n + '.gpx'; },
    ({ project }, n) => { project.files[pick([...Object.keys(project.files), 'other'])] = { path: '/tracks/' + n + '.gpx', linked: true }; },
    ({ project }, n) => { project.title = 'Title ' + n; },
    ({ project }) => { project.spreads.splice(int(project.spreads.length), 1); },
    ({ project }) => { project.spreads.push(project.spreads.shift()); },
    ({ project }, n) => { delete project.bookId; if (n % 2) project.bookId = bookID; },
    // Keys no command changes, and a cover that alone makes the book a format 5.
    ({ project }) => { project.importMode = project.importMode === 'link' ? 'copy' : 'link'; },
    ({ project }, n) => { project.future = { n }; },
    ({ project }, n) => { project['7'] = n; },
    ({ project, photoIndex }) => { if (project.cover) project.cover.boxes.turned = { photo: Object.keys(photoIndex)[0], params: {}, rotation: 90 }; },
  ];
  const checked = (files: Json) => loadFiles(JSON.stringify(files.project), JSON.stringify(files.photoIndex)), cases: Json[] = [];
  const stored = (files: Json) => ({ project: project.delta(pretty(files.project)), photos: photos.delta(pretty(files.photoIndex)) });
  const change = (files: Json, n: number) => { const copy = clone(files); for (const move of some(moves, 1 + int(4))) move(copy, n); return checked(copy); };
  const add = (then: Json, now: Json) => {
    const { next: result, written } = save(now, restored(then, now));
    cases.push({ then: stored(then), now: stored(now), result: stored(result), writes: Object.keys(written) });
  };
  for (let n = 0; n < count; n++) {
    const then = next() < .5 ? start : change(start, n);
    add(then, change(then, n + count));
  }
  // Each change alone, there and back: among others it could go unnoticed that one of them is not seen as a change.
  moves.forEach((move, n) => {
    const other = clone(start);
    move(other, n);
    add(start, checked(other));
    add(checked(other), start);
  });
  return { text: byLine({ book: book.name, template: book.template, savedProject: project.text, savedPhotos: photos.text, cases }, ['cases']), report: { book: book.name, restoreCases: cases.length } };
}

/** Every page of a book made blank, as `clear_page` will do it. No command here does yet, but the layout planner has to know. */
export function blankPageCases(book: Book): { text: string; report: Json } {
  const cases = loadFiles(book.project, book.photos).project.spreads.flatMap((spread) => (['left', 'right'] as const).map((page) => {
    let at = 0;
    repeatable(() => (Math.imul(at++, 0x9e3779b1) >>> 16) & 255);
    const change = planLayoutChange(clone(spread), { page }, book.template.spreads);
    return { spread, page, result: change.spread, summary: describeLayoutChange(change), reflow: change.reflow };
  }));
  return { text: byLine({ template: { spreads: book.template.spreads, format: book.template.format }, cases }, ['cases']), report: { blankPages: cases.length } };
}

/** `JSON.stringify(JSON.parse(text), null, 2)`, and texts JSON.parse refuses. */
export function jsonCases(): { text: string; report: Json } {
  const { next } = new Random(0x9e3779b9), view = new DataView(new ArrayBuffer(8));
  const numbers: number[] = [0, -0, 1, -1, 0.1, 0.2, 0.1 + 0.2, 1 / 3, 2 / 3, 100, 1e21, 1e20, 999999999999999900000, 1e-6, 1e-7, 1.5e-7, 123456789012345680000, 5e-324, 1.7976931348623157e308,
    2 ** 53, 2 ** 53 + 2, -(2 ** 53), 4.35, 0.07, 1.005, 8.41, 1e15, 1e16, 123456.789e3, 0.5, 0.25, 255 / 256, 12345.6789, 33.333333333333336];
  for (let i = 0; i < 700; i++) { view.setUint32(0, Math.floor(next() * 4294967296)); view.setUint32(4, Math.floor(next() * 4294967296)); const v = view.getFloat64(0); if (Number.isFinite(v)) numbers.push(v); }
  for (let i = 0; i < 100; i++) numbers.push(Math.round(next() * 1e6) / 1e3, next(), next() * 1e-5, Math.floor(next() * 1e9), (next() - .5) * 1e22);
  const keysets = [['b', '2', '1', 'a', '10', '-1', '01', '4294967295', '4294967294', '0'], ['z', '1e3', '1000', '999', '12', 'x']];
  const strings = ['', 'plain', 'quote " and \\ backslash', 'tab\t newline\n cr\r bs\b ff\f', '\u0000\u0001\u001f\u007f', 'é e\u0301', 'emoji 😀 \u{1F9D1}\u200D\u{1F4BB}', '\u2028\u2029', 'a/b', '</script>', '\u00a0\u3000\ufeff', 'ÿ\uffff'];
  const texts = [
    ...numbers.map((n) => JSON.stringify(n)),
    '1.0', '1E5', '1e+5', '-0', '-0.0', '0.1e1', '10e-1', '1.5E-7', '123456789012345678901234567890', '0.30000000000000004', '1e400', '-1e400', '4.9e-324', '2e-324',
    ...keysets.map((keys) => '{' + keys.map((k, i) => JSON.stringify(k) + ':' + i).join(',') + '}'),
    '{"b":1,"a":2,"b":3}', '{"a":{"2":1,"1":{"y":1,"x":[]}},"0":[{}, [], [[]]]}',
    ...strings.map((s) => JSON.stringify(s)), JSON.stringify(strings), '"\\ud83d\\ude00"', '"\\u00e9\\u0065\\u0301"', '"\\/\\b\\f"', '"\\u0000"', '"\\u007f\\u2028"',
    '  \n[1,\t2 ,\r\n{ "a" : null , "b":true,"c":false } ]\n ', '[]', '{}', '[[],{}]', 'null', 'true', '"x"', '12', '{"a":[1,2,{"b":[]}]}',
  ];
  const refused = ['', ' ', '{', '[1,]', '{"a":1,}', '01', '1.', '.5', '+1', '-', 'NaN', 'Infinity', "{'a':1}", '{"a"}', '"\\x"', '"\\u12"', '"a\nb"', '[1 2]', 'nul', 'truee', '{"a":1}}', '\ufeff{}', '1e', '1e+', '--1', '"open', '[1', '{"a":1', '{"a":}'];
  for (const text of refused) { let ok = true; try { JSON.parse(text); } catch { ok = false; } if (ok) throw new Error('JSON.parse accepts ' + JSON.stringify(text)); }
  const cases = texts.map((text) => [text, JSON.stringify(JSON.parse(text), null, 2)]);
  return { text: byLine({ refused, cases }, ['cases']), report: { jsonTexts: cases.length, refused: refused.length } };
}
