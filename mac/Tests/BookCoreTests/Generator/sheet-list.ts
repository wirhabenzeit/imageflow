// The list of sheets and the facts of a book, for the panels: what the document service itself answers for a book in many
// states. The service follows each state (mac/service/follower.ts) and is told what the template declares, so it runs no
// template and starts no browser.
import { mkdir, mkdtemp, realpath, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { createNodeBackend } from '../../../service/backend';
import { pagesText, pageSequence, resolveFormat, sheetPages } from '../../../../src/format';
import type { PrintFormat } from '../../../../src/format';
import { layoutFootprint } from '../../../../src/layouts';
import type { BookInfo, SidebarState } from '../../../../src/service-protocol';
import { coverless, everything, singleSheets } from './books';
import { isRefusal, Session } from './session';
import { byLine, clone, inFormat, LineBase, pretty, Random, readBook, repeatable, seedOf } from './shared';
import type { Book, Fixture, Json } from './shared';
import { complete, declarationsOf } from './template';

type State = { name: string; project: string };
const empty = (definition: string) => ({ definition, params: {}, boxes: {}, elements: {} });

/** The book after commands picked at random, one after the other. */
function edited(book: Book, count: number, { pick, int, next }: Random): State[] {
  const session = new Session(book.project, book.photos, book.template), states: State[] = [], done = new Map<string, number>();
  let byte = 0;
  repeatable(() => (Math.imul(byte++, 0x9e3779b1) >>> 16) & 255);
  const layouts = Object.keys(book.template.spreads);
  for (let tries = 0; states.length < count && tries < count * 40; tries++) {
    const ids = session.book.project.spreads.map(({ id }) => id), spread = pick(ids), after = next() < .2 ? null : pick(ids), page = () => next() < .3 ? {} : { definition: pick(layouts) };
    const op: Json = pick<() => Json>([
      () => ({ op: 'move_spread', spread, after: after === spread ? null : after }), () => ({ op: 'swap_pages', spread }), () => ({ op: 'insert_spread', definition: pick(layouts), after }),
      () => ({ op: 'insert_page_pair', pages: { left: page(), right: page() }, after }), () => ({ op: 'duplicate_spread', spread }), () => ({ op: 'remove_spread', spread }),
      () => ({ op: 'switch_layout', spread, definition: pick(layouts), ...(int(2) ? { page: pick(['left', 'right']) } : {}) }), () => ({ op: 'clear_page', spread, page: pick(['left', 'right']) }),
    ])();
    // Each command as often as the others, though some are refused more often.
    if ((done.get(op.op) ?? 0) > Math.min(...done.values(), tries / 40) + 1) continue;
    try { if (!session.apply([op]).written.project) continue; } catch (error) { if (isRefusal(error)) continue; throw error; }
    done.set(op.op, (done.get(op.op) ?? 0) + 1);
    states.push({ name: op.op, project: pretty(session.book.project) });
  }
  return states;
}

/** Books no command leads to: layouts where the format does not allow them, layouts the template does not have, few spreads or none. */
function assembled(book: Book, count: number, { pick, int, next }: Random): State[] {
  const project = JSON.parse(book.project), layouts = Object.keys(book.template.spreads), pages = layouts.filter((id) => book.template.spreads[id].span === 'page');
  const layout = () => next() < .08 ? 'no_such_layout' : pick(pages.length && next() < .5 ? pages : layouts), formats = [project.format, project.format, ...Object.keys(book.template.formats)];
  const page = () => next() < .2 ? { params: {}, boxes: {}, elements: {} } : empty(layout());
  // At least one of the two pages has a state.
  const sides = () => pick<() => Json>([() => ({ left: page() }), () => ({ right: page() }), ...Array(6).fill(() => ({ left: page(), right: page() }))])();
  return Array.from({ length: count }, (_, n) => {
    const spreads = Array.from({ length: n < 4 ? n : 2 + int(6) }, (_, at): Json => ({ id: 's' + at, ...empty(layout()), ...(next() < .4 ? { split: true, pages: sides() } : {}) }));
    return { name: 'assembled', project: pretty({ ...project, format: pick(formats), spreads }) };
  });
}

/** The book in each format, and with other covers and another title. */
function settings(book: Book): State[] {
  const project = JSON.parse(book.project), { cover: _, ...coverless } = project, make = (name: string, value: Json) => ({ name, project: pretty(value) });
  const formats = [...Object.keys(book.template.formats), 'no_such_format'], covers = [...Object.keys(book.template.coverLayouts ?? {}), 'no_such_layout'];
  return [make('title', { ...project, title: '  “Títle” ' }), make('no cover', coverless),
    ...formats.flatMap((format) => [make('format', { ...coverless, format }), ...covers.map((definition) => make('format and cover', { ...project, format, cover: empty(definition) }))])];
}

/** What the service answers for each state. */
async function answers(book: Book, states: State[]): Promise<{ sidebar: SidebarState; info: BookInfo }[]> {
  const work = await realpath(await mkdtemp(join(tmpdir(), 'book-core-sheets-'))), folder = join(work, 'Book.imageflow');
  // The service reports how it reads photos, which nothing here asks it to do.
  const { error, warn } = console;
  try {
    await mkdir(join(folder, 'template'), { recursive: true });
    for (const [name, text] of [['template/index.tsx', 'export default {};\n'], ['project.json', book.project], ['photos.json', book.photos]]) await writeFile(join(folder, name), text);
    console.error = console.warn = () => {};
    const backend = await createNodeBackend({ userData: join(work, 'user-data'), follow: { folder, approvals: '{}' }, templates: {
      info: async ({ project }) => inFormat(book.template, project.format), titles: async () => ({}), close: async () => {}, defaults: () => Promise.reject(new Error('Nothing here asks for them.')) } });
    const ask = async (method: string, request: object): Promise<Json> => {
      const { value, error: refusal, ...rest } = await backend.call(method, [request]) as Json;
      if (refusal) throw new Error(book.name + ': ' + method + ': ' + refusal);
      return value ?? rest;
    };
    try {
      const made = [];
      for (const [n, { project }] of states.entries()) {
        await ask('follow', { revision: '00000000-0000-4000-8000-' + String(n).padStart(12, '0'), project, photos: book.photos });
        const { sidebar, message } = await ask('sidebar', { op: 'state', sheet: 0 });
        if (message) throw new Error(book.name + ': ' + message);
        made.push({ sidebar, info: await ask('bookInfo', {}) });
      }
      return made;
    } finally { await backend.close(); }
  } finally { Object.assign(console, { error, warn }); await rm(work, { recursive: true, force: true }); }
}

const flags = ['add', 'duplicate', 'delete', 'up', 'down', 'start', 'end'] as const;
async function fixture(book: Book, template: Json, [edits, others]: [number, number]): Promise<Fixture> {
  const random = new Random(seedOf('sheet list ' + book.name)), base = new LineBase(book.project), menus: string[] = [];
  const states = [{ name: 'as it is', project: book.project }, ...settings(book), ...edited(book, edits, random), ...assembled(book, others, random)], made = await answers(book, states);
  const cases = states.map(({ name, project }, n) => {
    const { sidebar: { ids, movable, swappable, labels, actions, layouts, book: facts }, info } = made[n], { spreads, format } = JSON.parse(project), declared = inFormat(book.template, format);
    const rows = ids.map((id, at) => {
      const { current, choices } = layouts![at], menu = JSON.stringify(choices.map(({ id, label }) => [id, label]));
      if (!menus.includes(menu)) menus.push(menu);
      return [id, labels![at].pages, labels![at].name, [...(movable[at] ? ['movable'] : []), ...(swappable[at] ? ['swap'] : []), ...flags.filter((flag) => actions![at][flag])].join(' '), current, menus.indexOf(menu)];
    });
    const { title, hasCover, formatLabel, sheetWidthMM, sheetHeightMM } = info;
    // The service does not say these; they come from the same page sequence.
    const pages = pageSequence(spreads.map((spread: Json) => layoutFootprint(spread, declared.spreads)), declared.format).spreads.map(({ page }) => pagesText(page));
    return { name, project: base.delta(project), book: facts, info: { title, hasCover, formatLabel, sheetWidthMM, sheetHeightMM }, pages, rows };
  });
  const formats = Object.entries<PrintFormat>(book.template.printFormats).map(([format, declared]) => ({ format, pages: sheetPages(resolveFormat(declared)) }));
  const lists = { menus: menus.map((menu) => JSON.parse(menu)), formats, cases };
  return { name: book.name, text: byLine({ template, project: book.project, photos: book.photos, ...lists }, Object.keys(lists)), report: { states: cases.length, rows: cases.reduce((sum, { rows }) => sum + rows.length, 0), menus: menus.length } };
}

/** All books of the repository, those made up of the starter that differ in their ends or facing pages, and one of a
 * template that declares everything. A template is named by the fixture that holds it, or written out. */
export async function sheetListFixtures(root: string): Promise<Fixture[]> {
  const folders: [string, string][] = [...['starter', 'calendar', 'typography'].flatMap((name): [string, string][] => [[name, 'sample/' + name], ['released-' + name, 'tests/compat/books/' + name]]),
    ['field-notes', 'tests/fixtures/field-notes'], ['spread-starter', 'tests/fixtures/spread-starter']];
  const made: Fixture[] = [], books: Record<string, Book> = {};
  for (const [name, folder] of folders) {
    const book = books[name] = await readBook(name, join(root, folder));
    // As the app reads them: in the default format, whatever the book chose.
    const chosen = JSON.parse(book.project).format;
    if (chosen !== undefined && chosen !== book.template.defaultFormat) book.template = inFormat(book.template, Object.keys(book.template.formats)[0]);
    made.push(await fixture(book, 'template/' + name, [16, 10]));
  }
  for (const book of [everything(books.starter), coverless(books.starter, 'inside-covers'), coverless(books.starter, 'single-pages'), singleSheets(books.starter)]) made.push(await fixture(book, 'edits/' + book.name + '/book', [24, 16]));

  const template = declarationsOf(complete()), state = (id: string, definition: string, more = {}) => ({ id, ...empty(definition), ...more });
  const project = { schemaVersion: 2, title: 'Everything declared', template: { id: 'complete', version: '3.1' }, params: {}, texts: {}, files: {}, spreads: [
    state('first', 'page'), state('grid', 'grid3'), state('tiles', 'tiles2'), state('loose', 'loose2'), state('two', 'everything', { split: true, pages: { left: empty('page'), right: empty('12') } }),
    state('one-side', 'everything', { split: true, pages: { left: empty('left'), right: empty('page') } }), state('last', 'page')] };
  made.push(await fixture({ name: 'complete', project: pretty(project), photos: '{}\n', template }, 'template/complete', [40, 60]));
  // Without the cover for the fewest pages, by which the cover of a book with another number is shown.
  const banded = clone(template), { everything: whole, page, left } = banded.spreads, plain = (layout: Json) => ({ label: layout.label, span: layout.span, ...(layout.sides ? { sides: layout.sides } : {}), parameters: {}, boxes: {}, elements: {} });
  Object.assign(banded, { parameters: {}, controls: undefined, editors: undefined, layoutFamilies: undefined, openingSpreads: undefined, spreads: { everything: plain(whole), page: plain(page), left: plain(left) }, coverLayouts: { plain: { label: 'Plain', parameters: {}, boxes: {}, elements: {} } } });
  banded.coverFormats.square.widths.bands.shift();
  const spreads = Array.from({ length: 26 }, (_, at) => state('s' + at, 'everything'));
  made.push(await fixture({ name: 'banded', project: pretty({ ...project, spreads }), photos: '{}\n', template: JSON.parse(JSON.stringify(banded)) }, JSON.parse(JSON.stringify(banded)), [12, 6]));
  return made;
}
