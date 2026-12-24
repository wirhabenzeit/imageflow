// What the document service answers for the layout picker, asked of the service itself: `openBook` of mac/service/backend.ts
// on copies of the books, with the templates' declarations handed to it, so that no browser starts.
import { cp, mkdir, mkdtemp, realpath, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { copySample } from '../../../../desktop/sample-book.mjs';
import type { ProjectSummary } from '../../../../src/desktop';
import type { LayoutsState } from '../../../../src/service-protocol';
import { createNodeBackend } from '../../../service/backend';
import { readDeclarations } from '../../../service/template-reader';
import { coverless, everything, quirks, singleSheets } from './books';
import { byLine, clone, inFormat, LineBase, pretty, Random, readBook, seedOf } from './shared';
import type { Book, Fixture, Json } from './shared';

type Source = { book: Book; folder: string; steps: number; files?: Record<string, string> };

/** The front matter that texts can have, and what only looks like it. */
const headers = ['---\ntitle: Bodø\ndate: 2026-05-01\n---\nText', '---\r\na: 1\r\nb: [1, 2.50, 1e21, .inf, -.nan, 0x1f, -0]\r\n---\r\nText', '\uFEFF---\n10: ten\n2: two\nb: {c: null, d: ~}\n---  \nText', '---\n---\nText',
  '---\na: &x [1, true]\nb: *x\n...\nText', '---\na: 1\na: 2\n---\nText', '---\nJust words between rules\n---\nText', '---\n- one\n- two\n---\nText', '---\na: "unclosed\n---\nText', '---\ntitle: no end', 'title: none\n---\n', '',
  '---\nquote: "“\\"tab\\t\\u2028 😀"\nlong: >\n  folded\n  lines\n---\n'];

/** A family with a picker, one without, and layouts whose IDs JavaScript orders as numbers. */
function families(starter: Book): Book {
  const template = clone(starter.template), project = JSON.parse(starter.project), { photo, panorama } = template.spreads;
  template.layoutFamilies = { ...template.layoutFamilies, picked: { label: 'Picked family', picker: { label: 'Kind', choice: { tag: 'kind', options: { a: 'A', b: 'B', c: 'C' } } } }, loose: { label: 'Loose family' } };
  template.spreads = { ...template.spreads,
    pickedA: { ...photo, label: 'Picked A', family: 'picked', variant: { kind: 'a' } }, looseA: { ...panorama, label: 'Loose A', family: 'loose', variant: { n: 1 } }, 20: { ...photo, label: 'Twenty', sides: ['right'] },
    pickedB: { ...photo, label: 'Picked B', family: 'picked', variant: { kind: 'b' } }, 3: { ...panorama, label: 'Three' }, pickedC: { ...photo, label: 'Picked C', family: 'picked', variant: { kind: 'c' } },
    looseB: { ...panorama, label: 'Loose B', family: 'loose', variant: { n: 2 } }, undeclared: { ...photo, label: 'Undeclared family', family: 'nowhere' }, leftPicked: { ...photo, label: 'Left only', sides: ['left'] } };
  const page = (definition?: string) => ({ ...(definition ? { definition } : {}), params: {}, boxes: {}, elements: {} });
  project.spreads.splice(2, 0, { id: 'picked', ...page('looseB'), split: true, pages: { left: page('pickedB'), right: page('pickedC') } }, { id: 'gone', ...page('no_longer_there') }, { id: 'blank', ...page('3'), split: true, pages: { left: page() } });
  return { name: 'families', project: pretty(project), photos: starter.photos, template };
}
/** `everything` with a list whose default is one it allows, or the declarations would be refused. */
function declared(starter: Book): Book {
  const book = everything(starter);
  delete book.template.parameters.stops.min;
  return book;
}
/** `singleSheets` with the insets of such a format. */
function sheets(starter: Book): Book {
  const book = singleSheets(starter), format = book.template.format, { pageCount } = format.structure;
  for (const edges of ['bleed', 'safe']) { const { outside: left, binding: right, ...rest } = format[edges]; format[edges] = { ...rest, left, right }; }
  book.template.structures[book.template.formatId] = format.structure = { facingPages: false, pageCount };
  return book;
}
/** `everything` with a photo whose file is missing, and one text for each of `headers`. */
function sources(starter: Book): { book: Book; files: Record<string, string> } {
  const all = declared(starter), project = JSON.parse(all.project), photos = JSON.parse(all.photos), names = headers.map((_, n) => 'header' + n);
  photos.missing = { path: 'photos/missing.jpg', title: 'Missing', altText: 'No picture', credit: '' };
  for (const name of names) project.texts[name] = 'texts/' + name + '.md';
  project.files.missing = 'files/missing.gpx';
  const boxes = (ids: string[]) => Object.fromEntries(ids.map((id) => ['box-' + id, { text: id, params: {} }]));
  project.spreads.splice(1, 0, { id: 'headers', definition: 'panorama', params: {}, elements: {}, boxes: { ...boxes(names), hero: { photo: 'missing', params: {} } } });
  return { book: { ...all, name: 'sources', project: pretty(project), photos: pretty(photos) }, files: Object.fromEntries(names.map((name, n) => ['texts/' + name + '.md', headers[n]])) };
}
/** Without the photos of other libraries, which this service would ask for. */
function filesOnly(book: Book): Book {
  const photos = JSON.parse(book.photos);
  for (const id of ['lr1', 'ph1']) delete photos[id];
  return { ...book, photos: pretty(photos) };
}

async function ask(source: Source, work: string): Promise<Fixture> {
  const { book, steps } = source, random = new Random(seedOf('layout picker ' + book.name));
  const folder = join(work, book.name + '.imageflow');
  await copySample(source.folder, folder, { shared: join(work, 'shared') });
  // With an ID, which the first save would make up otherwise.
  await writeFile(join(folder, 'project.json'), pretty({ bookId: '11111111-2222-4333-8444-555555555555', ...JSON.parse(book.project) }));
  await writeFile(join(folder, 'photos.json'), book.photos);
  for (const [path, text] of Object.entries(source.files ?? {})) { await mkdir(join(folder, path, '..'), { recursive: true }); await writeFile(join(folder, path), text); }
  // What a frame would report, through the same check.
  const infoFor = (format?: string) => readDeclarations(JSON.stringify({ info: inFormat(book.template, format), defaultFormatId: book.template.formatId }));
  const backend = await createNodeBackend({ userData: join(work, 'user-data'), book: '', edit: folder, templates: {
    info: async ({ project }) => infoFor(project.format).info, defaults: async () => infoFor(), titles: async () => ({}), close: async () => {} } });
  const call = async (method: string, ...args: unknown[]): Promise<Json> => {
    const answer = await backend.call(method, args) as Json;
    if (answer.error) throw new Error(book.name + ', ' + method + ': ' + answer.error);
    return answer.value;
  };
  const summary = async (): Promise<ProjectSummary & { sheets: string[] }> => call('currentProject');
  /** What the key reads of the files. An edit here changes none of them. */
  const filesOf = ({ folder, templateHash, network, photoIndex, project, photos, photoSizes, photoRevisions, sources, texts }: ProjectSummary) => ({ folder, templateHash, network,
    // In the order of the book: they are listed as they were read.
    texts: Object.fromEntries(Object.keys(project.texts).flatMap((id) => texts[id] === undefined ? [] : [[id, texts[id]]])),
    photos: Object.fromEntries(Object.keys(photoIndex).map((id) => [id, { isReadable: !!photos[id], size: photoSizes[id], revision: photoRevisions?.[id], digest: sources?.['photo:' + id]?.digest, state: sources?.['photo:' + id]?.state }])),
    files: Object.fromEntries(Object.keys(project.files).map((id) => [id, sources?.['file:' + id]?.digest])) });

  try {
    const first = await summary(), known = filesOf(first), base = new LineBase(pretty(first.project));
    const pieces: string[] = [], pieceAt = new Map<string, number>(), states: Json[] = [], cases: Json[] = [], keys: Json[] = [];
    // A revision comes from where and when this run copied the photo, so it is stored under a name.
    const revisions = Object.entries(known.photos).flatMap(([id, { revision }]) => revision ? [[revision, 'revision of ' + id]] : []);
    const named = (key: string) => revisions.reduce((text, [revision, name]) => text.replaceAll(revision, name), key);
    const place = (piece: string) => { let at = pieceAt.get(piece); if (at === undefined) { pieceAt.set(piece, at = pieces.length); pieces.push(piece); } return at; };
    const picker = (sheet: number, page?: string): Promise<LayoutsState> => call('layouts', { op: 'state', sheet, ...(page ? { page } : {}) });

    /** The book as it is now, and the picker of these sheets. */
    const record = async (name: string, asked: [number, string | undefined][]) => {
      const now = await summary(), state = states.length;
      if (JSON.stringify(filesOf(now)) !== JSON.stringify(known)) throw new Error(book.name + ': the files changed.');
      if (pretty(now.photoIndex) !== pretty(first.photoIndex)) throw new Error(book.name + ': the photos changed.');
      states.push({ name, project: base.delta(pretty(now.project)), sheets: now.sheets });
      const keyOf = new Map<string, string>();
      for (const [sheet, page] of asked) {
        const { spreadId, page: shown, current, previewKey, choices } = await picker(sheet, page);
        // The ID of the state is another one each time.
        const key = named(previewKey.replaceAll(now.id, 'drawing')), parts = (JSON.parse(key) as Json[]).map((part) => JSON.stringify(part));
        if ('[' + parts.join(',') + ']' !== key) throw new Error('The key does not come apart.');
        cases.push({ state, sheet: spreadId, ...(page ? { asked: page } : {}), page: shown, current, choices: place(JSON.stringify(choices)) });
        // The key is that of the sheet, whichever page is asked for.
        if (keyOf.has(spreadId)) { if (keyOf.get(spreadId) !== key) throw new Error('A page has a key of its own.'); continue; }
        keyOf.set(spreadId, key);
        keys.push({ state, sheet: spreadId, key: parts.map(place) });
      }
    };
    const sides = [undefined, 'left', 'right'];
    await record('as it is', first.sheets.flatMap((_, sheet) => sides.map((page): [number, string | undefined] => [sheet, page])));

    for (let step = 0; step < steps; step++) {
      const now = await summary(), sheet = random.int(now.sheets.length), page = random.pick(sides), other = random.int(now.sheets.length);
      let name: string;
      const formats = Object.keys(book.template.formats).filter((id) => id !== (now.project.format ?? book.template.formatId));
      if (step % 8 === 5 && formats.length) {
        const format = random.pick(formats);
        await call('saveProject', now.id, { project: { ...now.project, format }, photoIndex: now.photoIndex }, 'Format');
        name = 'format ' + format;
      } else if (step % 4 === 3) {
        // Values and boxes that no command would leave so, on a spread and its pages.
        const project = clone(now.project) as Json, spread = random.pick(project.spreads as Json[]);
        for (const state of [spread, ...Object.values<Json>(spread.pages ?? {})]) {
          const boxes = Object.values<Json>(state.boxes).filter(({ photo }) => photo);
          if (boxes.length) Object.assign(random.pick(boxes), random.next() < .5 ? { rotation: 90 } : { mirror: true });
          const layout = book.template.spreads[state.definition];
          for (const [id, param] of Object.entries<Json>(layout?.parameters ?? {})) if (param.type === 'string' && random.next() < .5) state.params[id] = 'Step ' + step;
        }
        if (random.next() < .3) project.spreads.reverse();
        await call('saveProject', now.id, { project, photoIndex: now.photoIndex }, 'Edit');
        name = 'edit of ' + spread.id;
      } else {
        const { choices, spreadId } = await picker(sheet, page), choice = random.pick(choices.filter(({ allowed }) => allowed));
        if (!choice) continue;
        await call('layouts', { op: 'switch', sheet, ...(page ? { page } : {}), definition: choice.id, revision: now.id });
        name = spreadId + (page ? ' ' + page : '') + ' to ' + choice.id;
      }
      const count = (await summary()).sheets.length, at = Math.min(sheet, count - 1);
      await record(name, [...sides.map((page): [number, string | undefined] => [at, page]), [Math.min(other, count - 1), undefined]]);
    }
    return { name: book.name, text: byLine({ project: base.text, photos: pretty(first.photoIndex), template: book.template, files: JSON.parse(named(JSON.stringify(known))), pieces, states, cases, keys }, ['pieces', 'states', 'cases', 'keys']),
      report: { states: states.length, cases: cases.length, keys: keys.length, differentKeys: new Set(keys.map(({ key }) => key.join())).size, consequences: cases.reduce((sum, { choices }) => sum + JSON.parse(pieces[choices]).filter((one: Json) => one.consequence).length, 0) } };
  } finally { await backend.close(); }
}

/** The books of the repository, and made-up ones. `root` is the repository. */
export async function layoutPickerFixtures(root: string): Promise<Fixture[]> {
  const work = await realpath(await mkdtemp(join(tmpdir(), 'layout-picker-goldens-')));
  // The keys of the photos that a switch renames.
  Object.defineProperty(globalThis.crypto, 'getRandomValues', { configurable: true, value: ((random: Random) => (bytes: Uint8Array) => { for (let i = 0; i < bytes.length; i++) bytes[i] = random.int(256); return bytes; })(new Random(seedOf('layout picker'))) });
  try {
    await cp(join(root, 'sample/shared'), join(work, 'shared'), { recursive: true });
    const folders: [string, string][] = [...['starter', 'calendar', 'typography'].flatMap((name): [string, string][] => [[name, 'sample/' + name], ['released-' + name, 'tests/compat/books/' + name]]),
      ...['field-notes', 'spread-starter'].map((name): [string, string] => [name, 'tests/fixtures/' + name])];
    const all: Source[] = [];
    for (const [name, folder] of folders) all.push({ book: await readBook(name, join(root, folder)), folder: join(root, folder), steps: 12 });
    const { book: starter, folder } = all[0], made = sources(starter);
    for (const book of [declared(starter), families(starter), filesOnly(quirks(starter)), sheets(starter), coverless(starter, 'inside-covers'), coverless(starter, 'single-pages')]) all.push({ book, folder, steps: 16 });
    all.push({ ...made, folder, steps: 4 });
    const fixtures: Fixture[] = [];
    for (const source of all) fixtures.push(await ask(source, work));
    return fixtures;
  } finally { await rm(work, { recursive: true, force: true }); }
}
