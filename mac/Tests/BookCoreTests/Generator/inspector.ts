// The Inspector of every sheet, box and element of the sample books, of two books of books.ts, and of one in the template
// `complete`: `inspectorModel` of src/, and what the Inspector shows beside it (inspector-parts.ts).
import { isDeepStrictEqual } from 'node:util';
import { readFile } from 'node:fs/promises';
import { join } from 'node:path';
import { formatChoices, inspectorContents, inspectorTitles, photoInBox } from './inspector-parts';
import { visibleControls } from '../../../../src/controls';
import { sheetTemplate } from '../../../../src/cover-sheet';
import { withDefaultCover } from '../../../../src/default-cover';
import { fieldPath, fieldsOf, inspectorModel, markedSettings, ownerEditPaths } from '../../../../src/inspector-model';
import type { InspectorNode } from '../../../../src/inspector-model';
import { boxDeclaration, itemSet } from '../../../../src/photo-sets';
import { coverInstance, scopeSpread, sheetIn } from '../../../../src/project';
import type { PageSide } from '../../../../src/project';
import { byLine, clone, inFormat, loadFiles, pretty, Random, seedOf } from './shared';
import type { Book, Fixture, Json } from './shared';

/** A value for a parameter: mostly an allowed one. */
function valueOf(param: Json, random: Random): Json {
  const { next, pick, int } = random;
  if (param.type === 'list') return next() < .1 ? 'no list' : Array.from({ length: int(5) }, (_, n) => ({ id: 'i' + n, ...Object.fromEntries(Object.entries(param.item).filter(() => next() < .7).map(([key, field]) => [key, valueOf(field, random)])), ...(next() < .1 ? { undeclared: 1 } : {}) }));
  if (next() < .12) return pick([true, 7.5, 'not allowed', '#00ff00', '']);
  switch (param.type) {
    case 'boolean': return next() < .5;
    case 'enum': return pick(param.options);
    case 'integer': return 1 + int(4);
    case 'number': return pick([0, .25, .5, 1]);
    case 'color': return pick(['#123456', '#ABCDEF']);
    case 'date': return pick(['2026-03-01', '2025-12-24']);
    case 'file': return pick(['', 'track', 'gone']);
    default: return pick(['', 'Bodø', '*A* b', 'one\ntwo']);
  }
}

/** A book in the template `complete`: each of its layouts filled and empty, and what a sheet can have that is wrong. */
function completeBook(template: Json, name = 'complete'): Book {
  const random = new Random(seedOf('inspector ' + name)), { next, pick } = random;
  const photos: Json = { titled: { path: 'photos/ph-0123456789ab-coast.jpg', title: 'The coast', caption: 'By *the* sea' }, blank: { path: 'photos/b.jpg', title: '', caption: '' }, plain: { path: 'photos/ph-0123456789ab-Bodø 1.jpg' },
    linked: { path: '/Users/me/ph-x.jpg', linked: true, caption: 'Linked' }, 7: { lightroom: { catalog: '0123abcd-4567-89ef', uuid: 'ABCDEF01-2345-6789', name: 'IMG_0001.CR3' } }, unnamed: { photos: { cloud: 'AbCdEfGh12345:abc:xyz', local: 'ABCD1234-0000/L0/001' } } };
  const texts = { story: 'texts/tx-0123456789ab-story.md', far: { path: '/Users/me/far away.md', linked: true }, plain: { path: 'texts/plain.md', dialect: 'obsidian' } };
  const params = (declared: Json, more = .7) => Object.fromEntries(Object.entries(declared ?? {}).filter(() => next() < more).map(([key, param]) => [key, valueOf(param, random)]));
  let made = 0;
  const state = (definition: string, layout: Json, filled: boolean): Json => {
    const boxes: Json = {}, sets: Json = {};
    const photo = (declared: Json) => ({ photo: pick([...Object.keys(photos), 'gone']), params: params(declared.parameters) });
    if (filled) for (const [id, box] of Object.entries<Json>(layout.boxes)) {
      if (box.type === 'photoSet') { sets[id] = Array.from({ length: 4 }, (_, n) => id + '-' + made++ + 'k' + n); for (const key of sets[id]) boxes[key] = photo(box); }
      else boxes[id] = box.type === 'photo' ? photo(box) : { text: pick([...Object.keys(texts), 'gone']), params: params(box.parameters) };
    }
    return { definition, params: filled ? { ...params(layout.parameters), undeclared: 1 } : {}, boxes, elements: filled ? Object.fromEntries(Object.entries<Json>(layout.elements).map(([id, element]) => [id, { params: params(element.parameters) }])) : {}, ...(Object.keys(sets).length ? { sets } : {}) };
  };
  const layouts = Object.entries<Json>(template.spreads), everything = template.spreads.everything;
  const spreads: Json[] = layouts.flatMap(([id, layout]) => [{ id: 'full-' + id, ...state(id, layout, true) }, ...(Object.keys(layout.boxes).length ? [{ id: 'empty-' + id, ...state(id, layout, false) }] : [])]);
  const third = { id: 'again', ...state('everything', everything, true) };
  // An item with the key of a fixed box, and a set the layout does not have.
  Object.assign(third.sets, { more: [...third.sets.more, 'hero'], other: ['stray'] });
  third.boxes.stray = { photo: 'titled', params: {} };
  spreads.push(third, { id: 'gone', ...state('no_such_layout', { parameters: {}, boxes: {}, elements: {} }, false) },
    { id: 'pages', ...state('page', template.spreads.page, false), split: true, pages: { left: state('everything', everything, true), right: state('tiles3', template.spreads.tiles3, true) } },
    { id: 'half', ...state('page', template.spreads.page, false), split: true, pages: { left: { params: {}, boxes: {}, elements: {} } } });
  const cover = state('only2024', template.coverLayouts.only2024, true);
  return { name, project: pretty({ schemaVersion: 7, title: 'Complete', template: { id: 'complete', version: '3.1' }, params: params(template.parameters), texts, files: { track: 'files/a.gpx' }, cover, spreads }), photos: pretty(photos), template };
}

/** `complete` with nothing said of how controls are arranged, so that each parameter has one, but for `zoom`, which the editor of an
 * element owns: the `controls` of `complete` do not list that one anyway. */
function uncontrolled(template: Json): Json {
  const plain = clone(template), layouts = ['everything', 'page', ...Object.keys(plain.spreads).filter((id) => id.startsWith('tiles'))];
  plain.spreads = Object.fromEntries(layouts.map((id) => [id, plain.spreads[id]]));
  for (const layout of [plain, ...Object.values<Json>(plain.spreads), ...Object.values<Json>(plain.coverLayouts)]) {
    for (const scope of [layout, ...Object.values<Json>(layout.boxes ?? {}), ...Object.values<Json>(layout.elements ?? {})]) { delete scope.controls; delete scope.bar; }
  }
  return plain;
}

/** The way to a parameter in the declarations, in place of the whole parameter in each case. */
function declaredAt(info: Json, cover: boolean, state: Json, target: Json, param: Json): string[] {
  const layout = [cover ? 'coverLayouts' : 'spreads', state?.definition], { scope, owner, key } = target;
  const declared = scope === 'box' && !Object.hasOwn(info[layout[0]][layout[1]].boxes, owner) ? itemSet(state, owner)! : owner;
  const path = [...(scope === 'document' ? [] : scope === 'box' ? [...layout, 'boxes', declared] : scope === 'element' ? [...layout, 'elements', declared] : layout), 'parameters', key];
  if (!isDeepStrictEqual(path.reduce((value, step) => value[step], info), param)) throw new Error('The field is not of ' + path.join('.'));
  return path;
}

function fixture(book: Book, templateName: string | undefined): Fixture {
  const random = new Random(seedOf('inspector ' + book.name)), { next, pick, some } = random;
  const files = loadFiles(book.project, book.photos), saved = files.project as Json;
  const facts: Json = Object.fromEntries(Object.keys(files.photoIndex).filter(() => next() < .8).map((id) => [id, { ...(next() < .6 ? { title: pick(['From the library', '', 'Ñandú']) } : {}), ...(next() < .6 ? { caption: pick(['Its own caption', '']) } : {}), pending: next() < .3 }]));
  const summary: Json = { project: saved, photoIndex: files.photoIndex, photoProvided: Object.fromEntries(Object.entries<Json>(facts).map(([id, { title, caption }]) => [id, { title, caption }])),
    sources: Object.fromEntries(Object.entries<Json>(facts).map(([id, { pending }]) => ['photo:' + id, { pending }])) };

  // Most cases share most of what they show, so everything is kept once and named by its number.
  const parts: Json[] = [], numbers = new Map<string, number>();
  const part = (value: Json) => { const text = JSON.stringify(value); if (!numbers.has(text)) { numbers.set(text, parts.length); parts.push(value); } return numbers.get(text)!; };
  const cases: Json[] = [], kinds: Json = {};

  const formats: (string | undefined)[] = [saved.format, ...Object.keys(book.template.formats).filter((id) => id !== saved.format), 'no_such_format'];
  for (const [nth, format] of formats.entries()) {
    const project = { ...saved, format }, info = inFormat(book.template, format);
    if (format === undefined) delete project.format;
    const shown = withDefaultCover(project, info), formatPart = part(formatChoices(info, format) ?? null);
    // In another format only the cover and the choice of a format can differ.
    const sheets = nth ? [coverInstance] : [coverInstance, ...saved.spreads.map(({ id }: Json) => id), 'no-such-sheet'];
    for (const sheet of sheets) {
      const found = sheetIn(shown, sheet), cover = sheet === coverInstance;
      for (const page of (found?.split ? [undefined, 'left', 'right'] : sheet === sheets[1] ? [undefined, 'left'] : [undefined]) as (PageSide | undefined)[]) {
        const state = (!found || (!cover && !!found.split !== !!page) ? undefined : scopeSpread(found, cover ? undefined : page)) as Json, template = sheetTemplate(info, sheet);
        const definition = state?.definition && Object.hasOwn(template.spreads, state.definition) ? template.spreads[state.definition] : undefined;
        const boxes = definition ? [...new Set([...Object.keys(definition.boxes), ...Object.keys(state.boxes), ...Object.values<string[]>(state.sets ?? {}).flat()])] : [], elements = Object.keys(definition?.elements ?? {});
        const paths = [...Object.keys(definition?.parameters ?? {}), ...Object.keys(info.parameters).map((key) => 'document.' + key), ...boxes.flatMap((id) => ownerEditPaths('box', id, boxDeclaration(definition, state, id, { beyondMax: true })?.parameters ?? {})),
          ...elements.flatMap((id) => ownerEditPaths('element', id, definition!.elements[id].parameters)), 'nothing', 'document.nothing', 'boxes.nothing.flag', 'elements.map', '', 'boxes.hero.flag.x'];

        const add = (kind: string, owner: Json, edits: Json, marks: Json[] = []) => {
          const declared = owner && definition ? owner.type === 'element' ? definition.elements[owner.id] : boxDeclaration(definition, state, owner.id, { beyondMax: true }) as Json : undefined;
          const all = edits?.and ? [...(declared ? ownerEditPaths(owner.type, owner.id, declared.parameters) : []), ...edits.and] : edits?.only, onPage = markedSettings(marks, definition);
          const model = inspectorModel(info, project, { sheet, ...(page ? { page } : {}), ...(owner ? { owner } : {}), ...(all ? { edits: all } : {}) }, { onPage });
          const nodes = (list: InspectorNode[]): Json => list.map((node) => {
            const when = node.when && { when: Object.fromEntries(Object.entries(node.when).map(([key, value]) => [key, [value].flat()])) };
            if (node.kind === 'group') return { ...node, ...when, children: nodes(node.children) };
            return { ...node, ...when, param: declaredAt(info, cover, state, node.target, node.param), path: fieldPath(node.target) };
          });
          const sections = model.sections.map((section) => {
            // What shows with the saved values, and with others, by the numbers of the fields.
            const fields = fieldsOf(section.nodes), own = new Random(seedOf(section.id)), hasConditions = JSON.stringify(section.nodes).includes('"when"');
            const trials = [section.values, ...(hasConditions ? [0, 1, 2].map(() => ({ ...section.values, ...Object.fromEntries(fields.filter(() => own.next() < .8).map(({ target, param }) => [target.key, valueOf(param, own)])) })) : [])];
            return part({ ...section, nodes: nodes(section.nodes), visible: trials.map((values, n) => ({ ...(n ? { values } : {}), fields: fieldsOf(visibleControls(section.nodes, values)).map((field) => fields.indexOf(field)) })) });
          });
          const selected = owner?.type === 'box' && declared?.type === 'photo' ? state.boxes[owner.id]?.photo : undefined;
          const photo = owner?.type === 'box' && declared?.type === 'photo' ? { box: owner.id, label: declared.label, ...photoInBox(summary, info, declared, selected), pending: !!summary.sources['photo:' + selected]?.pending } : null;
          cases.push({ kind, ...(format === saved.format ? {} : { format }), sheet, ...(page ? { page } : {}), ...(owner ? { owner } : {}), ...(edits ? { edits } : {}), ...(marks.length ? { marks, onPage } : {}),
            shown: { place: model.sheet, ...inspectorTitles(cover, model.sheet.page), family: model.family ? part(model.family) : null, sections, contents: part(inspectorContents(summary, definition, state, model.sheet.page ?? null)), formats: formatPart, photo: photo ? part(photo) : null } });
          kinds[kind] = (kinds[kind] ?? 0) + 1;
        };
        add('sheet', undefined, undefined);
        for (const id of [...boxes, ...(definition ? ['nothing'] : [])]) add('box', { type: 'box', id }, undefined);
        for (const id of [...elements, ...(definition ? ['nothing'] : [])]) add('element', { type: 'element', id }, undefined);
        if (!definition) { add('box', { type: 'box', id: 'hero' }, { and: ['document.' + (Object.keys(info.parameters)[0] ?? 'x')] }); continue; }
        const owners = [...boxes.map((id) => ({ type: 'box', id })), ...elements.map((id) => ({ type: 'element', id }))];
        for (const owner of some(owners, 4)) add('with more', owner, { and: some(paths, 3) });
        for (let n = 0; n < (book.name === 'complete' ? 4 : 2); n++) add('marked', next() < .5 && owners.length ? pick(owners) : undefined, { only: [...some(paths, 1 + random.int(8)), pick(paths)] });
        if (Object.keys(definition.parameters).length) add('on the page', undefined, undefined, Array.from({ length: 2 }, () => ({ ...(next() < .6 && owners.length ? { owner: pick(owners) } : {}), edits: some(paths, 3) })));
      }
    }
  }
  const { project, photos } = book;
  return { name: book.name, text: byLine({ project, photos, template: templateName ?? clone(book.template), facts, parts, cases }, ['parts', 'cases']), report: { book: book.name, ...kinds, parts: parts.length } };
}

/** `fixtures` has the declarations of the templates already (template.ts); `made` are books with a template of their own. */
export async function inspectorFixtures(root: string, fixtures: string, made: Book[]): Promise<Fixture[]> {
  const declared = async (name: string) => JSON.parse(await readFile(join(fixtures, 'template', name + '.json'), 'utf8')).info;
  const folders: [string, string][] = [...['starter', 'calendar', 'typography'].flatMap((name): [string, string][] => [[name, 'sample/' + name], ['released-' + name, 'tests/compat/books/' + name]]),
    ['field-notes', 'tests/fixtures/field-notes'], ['spread-starter', 'tests/fixtures/spread-starter']];
  const complete = await declared('complete'), files = [fixture(completeBook(complete), 'complete'), fixture(completeBook(uncontrolled(complete), 'uncontrolled'), undefined)];
  for (const [name, folder] of folders) {
    const read = (file: string) => readFile(join(root, folder, file), 'utf8');
    files.push(fixture({ name, project: await read('project.json'), photos: await read('photos.json'), template: await declared(name) }, name));
  }
  return [...files, ...made.map((book) => fixture(book, undefined))];
}
