// Merges of a book: a base version and two edited copies, made with the real commands or, where no command does it, by an
// edit of the data that the schema accepts. Each is brought into the form sync gives the merge: `portableManifests` for
// this Mac's, a round trip through `canonicalJson` for the base and the other Mac's. The result is `mergeBookStates`'.
import { createHash } from 'node:crypto';
import { canonicalJson } from '../../../../src/canonical-json';
import { withDefaultCover } from '../../../../src/default-cover';
import { parseDocument, photoIndexSchema, projectSchema, withBookFormat } from '../../../../src/project';
import type { ProjectFiles } from '../../../../src/project';
import { applyProjectCommands, ProjectCommandError } from '../../../../src/project-commands';
import { conflictingTextPaths, formatMergeConflicts, mergeBookStates } from '../../../../src/sync-merge';
import type { MergeBookInput, MergeConflictChoices, MergeSide } from '../../../../src/sync-merge';
import { portableManifests } from '../../../../src/sync-snapshot';
import { byLine, clone, LineBase, loadFiles, pretty, Random, repeatable } from './shared';
import type { Book, Json } from './shared';

const { int, pick, shuffle } = new Random(1);
const sha = (text: string) => createHash('sha256').update(text).digest('hex');

type Version = { files: ProjectFiles; texts: Record<string, string>; template: Record<string, string>; blobs: Record<string, string> };
type Edit = (v: Version) => void;
class Skip extends Error {}

function manifests(v: Version, stored: boolean) {
  const { project, photos } = portableManifests(v.files.project, v.files.photoIndex);
  const content: Record<string, string> = { ...v.template };
  for (const ref of Object.values(v.files.project.texts)) { const path = typeof ref === 'string' ? ref : (ref as Json).linked ? undefined : ref.path; if (path) content[path] = sha(v.texts[path] ?? 'missing:' + path); }
  for (const ref of Object.values(v.files.project.files)) if (typeof ref === 'string') content[ref] = sha(v.blobs[ref] ?? 'blob:' + ref);
  return JSON.parse(stored ? canonicalJson({ project, photos, content }) : JSON.stringify({ project, photos, content })) as { project: Json; photos: Json; content: Record<string, string> };
}

export function mergeCases(book: Book, mixed: number): { text: string; report: Json } {
    const { project, photoIndex } = loadFiles(book.project, book.photos), info = book.template;
    repeatable(() => int(256));

    // The book, with a lineage, one text and one file of its own, whatever it had.
    const note = 'texts/merge-notes.md', data = 'files/merge-data.json';
    const paragraphs = ['# Notes', '', 'The first paragraph.', '', 'The second paragraph, a bit longer.', '', 'The third paragraph.', '', '- one', '- two', '- three', '', 'The end.'];
    const lines = (...items: string[]) => items.join('\n') + '\n';
    const origin: Version = {
      files: { project: { ...project, bookId: project.bookId ?? '00000000-0000-4000-8000-000000000001', texts: { ...project.texts, merge_notes: note }, files: { ...project.files, merge_data: data } }, photoIndex },
      texts: { [note]: lines(...paragraphs) }, blobs: {}, template: Object.fromEntries(['template/index.tsx', 'template/style.css', 'template/lib/map.ts'].map((path) => [path, sha(path)])),
    };
    const checked = (v: Version) => { v.files.photoIndex = parseDocument(photoIndexSchema, clone(v.files.photoIndex), 'photos.json'); v.files.project = withBookFormat(parseDocument(projectSchema, clone(v.files.project), 'project.json'), v.files.photoIndex); return v; };
    checked(origin);
    const run = (from: Version, edits: Edit[]) => { const v = clone(from); for (const edit of edits) edit(v); return checked(v); };

    // --- Edits. `cmd` goes through the app's commands, `raw` through the data.
    const cmd = (...ops: Json[]): Edit => (v) => { try { v.files = applyProjectCommands(clone(v.files), info, ops).files; } catch (error) { if (error instanceof ProjectCommandError) throw new Skip(error.message); throw error; } };
    const raw = (change: (project: Json, photos: Json, v: Version) => void): Edit => (v) => change(v.files.project, v.files.photoIndex, v);
    const text = (body: string, path = note): Edit => (v) => { v.texts[path] = body; };
    const need = <T,>(value: T | undefined | null): T => { if (value === undefined || value === null) throw new Skip('the book has none'); return value; };
    const spreadOf = (p: Json, id: string): Json => need(p.spreads.find((s: Json) => s.id === id));
    const ids = origin.files.project.spreads.map((s) => s.id), photoIds = Object.keys(origin.files.photoIndex);
    const somePhoto = () => pick(photoIds);
    // The layout state a spread shows: a split one's first page.
    const shown = (s: Json): Json => s.split ? s.pages.left ?? s.pages.right : s;
    const param = (id: string, key: string, value: Json): Edit => raw((p) => { const s = shown(spreadOf(p, id)); if (value === undefined) delete s.params[key]; else s.params[key] = value; });
    const boxesWith = (kind: 'photo' | 'text') => origin.files.project.spreads.flatMap((s) => Object.entries((shown(s) as Json).boxes).filter(([, b]: Json) => b[kind]).map(([box]) => ({ spread: s.id, box })));
    const box = (at: { spread: string; box: string }, change: (b: Json) => void): Edit => raw((p) => change(need(shown(spreadOf(p, at.spread)).boxes[at.box])));
    const assign = (at: { spread: string; box: string }, content: Json) => raw((p) => { const boxes = shown(spreadOf(p, at.spread)).boxes; boxes[at.box] = { ...content, params: boxes[at.box]?.params ?? {} }; });
    const photoBoxes = boxesWith('photo');
    const values = (declared: Json): Json[] => { switch (declared.type) { case 'boolean': return [true, false]; case 'integer': return [declared.min ?? 0, (declared.min ?? 0) + 1, declared.max ?? 9]; case 'number': return [declared.min ?? 0, declared.max ?? 1, ((declared.min ?? 0) + (declared.max ?? 1)) / 3]; case 'enum': return declared.options; case 'color': return ['#a1b2c3', '#000000', '#ffffff']; case 'date': return ['2027-02-28', '2027-12-31']; case 'string': return ['Along the coast', 'Næss é', 'e\u0301 ' + 'long '.repeat(12), ''].filter((s) => declared.maxLength === undefined || s.length <= declared.maxLength); default: return []; } };
    const declaredTargets = (v: Version) => {
      const p: Json = withDefaultCover(v.files.project, info); const found: { op: Json; values: Json[]; spread?: string }[] = [];
      const add = (address: Json, scope: string, params: Json, owner?: string) => { for (const [key, d] of Object.entries<Json>(params ?? {})) { const options = values(d); if (options.length > 1) found.push({ op: { op: 'set_parameter', scope, ...address, ...(owner ? { owner } : {}), key }, values: options, spread: address.spread }); } };
      const layout = (address: Json, scope: string, l: Json) => { if (!l) return; add(address, scope, l.parameters); for (const [id, b] of Object.entries<Json>(l.boxes)) if (b.type !== 'photoSet') add(address, 'box', b.parameters, id); for (const [id, e] of Object.entries<Json>(l.elements)) add(address, 'element', e.parameters, id); };
      add({}, 'document', info.parameters);
      for (const s of p.spreads) if (s.split) for (const page of ['left', 'right']) layout({ spread: s.id, page }, 'spread', info.spreads[s.pages?.[page]?.definition]); else layout({ spread: s.id }, 'spread', info.spreads[s.definition]);
      if (p.cover) { const l = info.coverLayouts?.[p.cover.definition]; if (l) { add({}, 'cover', l.parameters); for (const [id, b] of Object.entries<Json>(l.boxes)) add({ cover: true }, 'box', b.parameters, id); } }
      return found;
    };
    const targets = declaredTargets(origin);
    const switches = shuffle(ids).slice(0, 14).flatMap((spread) => shuffle(Object.keys(info.spreads)).slice(0, 5).map((definition) => ({ op: 'switch_layout', spread, definition }))).filter((op) => { try { return applyProjectCommands(clone(origin.files), info, [op]).changes.length > 0; } catch { return false; } });
    const coverState = (definition = Object.keys(info.coverLayouts ?? {})[0] ?? 'cover'): Json => ({ definition, params: { tone: 'dark' }, boxes: { hero: { photo: photoIds[0], params: {} } }, elements: { spine: { params: { size: 10 } } } });

    const cases: { family: string; label: string; prepare: Edit[]; a: Edit[]; b: Edit[]; manifest?: (project: Json) => void }[] = [];
    const add = (family: string, label: string, a: Edit[], b: Edit[], prepare: Edit[] = []) => cases.push({ family, label, a, b, prepare });
    const two = () => shuffle(ids).slice(0, 2) as [string, string];

    // Both sides edit, nothing collides.
    for (let i = 0; i < 4; i++) { const [x, y] = two(); add('disjoint', 'spreads', [param(x, 'merge_a', i)], [param(y, 'merge_a', 'é' + i)]); add('disjoint', 'parameters-of-one-spread', [param(x, 'merge_a', 1.5)], [param(x, 'merge_b', true)]); }
    for (let i = 0; i < 4 && targets.length > 1; i++) { const [x, y] = shuffle(targets); add('disjoint', 'declared-parameters', [cmd({ ...x.op, value: pick(x.values) })], [cmd({ ...y.op, value: pick(y.values) })]); }
    { const [x, y] = [photoBoxes[0], photoBoxes.at(-1)!]; if (x) { add('disjoint', 'boxes', [assign(x, { photo: somePhoto() })], [box(y, (b) => { b.focus = { centerX: .25, centerY: .75 }; })]); add('disjoint', 'crop-and-parameter', [box(x, (b) => { b.crops = { ...b.crops, wide: { centerX: .5, centerY: .5, zoom: 2 } }; })], [box(x, (b) => { b.params.merge_a = 2; })]); add('disjoint', 'crop-and-mirror', [box(x, (b) => { b.mirror = true; })], [box(x, (b) => { b.rotation = 90; })]); } }
    add('disjoint', 'title-and-spread', [cmd({ op: 'set_title', title: 'Another title' })], [param(ids[0], 'merge_a', 1)]);
    add('disjoint', 'elements', [raw((p) => { shown(p.spreads[0]).elements.merge_x = { params: { a: 1 } }; })], [raw((p) => { shown(p.spreads[0]).elements.merge_y = { params: { a: 1 } }; })]);

    // The same value on both sides.
    for (const [label, x, y] of [['equal', 5, 5], ['numbers', 5, 7], ['strings', 'Old harbour', 'New  harbour\nand a longer line to cut, é'], ['cut-in-emoji', 'a'.repeat(34) + '😀😀', 'e\u0301'.repeat(20)], ['removed', undefined, 7], ['types', true, 'true'], ['composed', 'é', 'e\u0301'], ['float', .1 + .2, .3], ['lists', [{ n: 1 }], [{ n: 2 }]]] as const) {
      const id = pick(ids); add('same-parameter', label, [param(id, 'merge_a', x)], [param(id, 'merge_a', y)], [param(id, 'merge_a', 1)]);
    }
    for (let i = 0; i < 5 && targets.length; i++) { const x = pick(targets); add('same-parameter', 'declared', [cmd({ ...x.op, value: x.values[0] })], [cmd({ ...x.op, value: x.values[1] })]); }
    add('same-parameter', 'book', [raw((p) => { p.params.merge_a = 'x'; })], [raw((p) => { p.params.merge_a = 'y'; })]);
    add('same-parameter', 'added-on-both', [raw((p) => { p.params['7'] = 1; p.params.merge_z = 1; })], [raw((p) => { p.params['7'] = 1; p.params['3'] = 2; })]);
    add('same-parameter', 'element', [raw((p) => { shown(p.spreads[0]).elements.merge_x = { params: { a: 2 } }; })], [raw((p) => { delete shown(p.spreads[0]).elements.merge_x; })], [raw((p) => { shown(p.spreads[0]).elements.merge_x = { params: { a: 1 } }; })]);
    add('same-parameter', 'element-both', [raw((p) => { shown(p.spreads[0]).elements.merge_x = { params: { a: 2 }, more: 1 }; })], [raw((p) => { shown(p.spreads[0]).elements.merge_x = { params: { a: 3 }, more: 2 }; })], [raw((p) => { shown(p.spreads[0]).elements.merge_x = { params: { a: 1 } }; })]);

    // List parameters merge by item.
    const list = (...items: Json[]): Edit => raw((p) => { p.params.merge_list = items; });
    const items = [{ id: 'a', n: 1, s: 'x' }, { id: 'b', n: 1 }, { id: 'c', n: 1 }, { id: 'd', n: 1 }], [la, lb, lc, ld] = items;
    for (const [label, x, y] of [['fields', [{ ...la, n: 2 }, lb, lc, ld], [{ ...la, s: 'y' }, lb, lc, ld]], ['field', [{ ...la, n: 2 }, lb, lc, ld], [{ ...la, n: 3 }, lb, lc, ld]], ['delete-edit', [lb, lc, ld], [{ ...la, n: 3 }, lb, lc, ld]], ['orders', [lb, la, lc, ld], [la, lb, ld, lc]], ['order-conflict', [lb, lc, la, ld], [lb, lc, ld, la]], ['adds', [la, { id: 'x', n: 1 }, lb, lc, ld], [la, { id: 'y', n: 1 }, lb, lc, ld]], ['delete-and-move', [la, lc, ld], [ld, la, lb, lc]], ['no-longer-a-list', [la], []], ['without-ids', [{ n: 1 }], [{ n: 2 }]]] as [string, Json[], Json[]][]) add('list-parameter', label, [list(...x)], [list(...y)], [list(...items)]);
    add('list-parameter', 'added-on-both', [list(la, lb)], [list(lb, { ...lc, n: 4 })]);

    // Order of the spreads.
    const move = (spread: string, after: string | null) => raw((p) => { const from = p.spreads.findIndex((s: Json) => s.id === spread), [s] = p.spreads.splice(from, 1); p.spreads.splice(after === null ? 0 : p.spreads.findIndex((o: Json) => o.id === after) + 1, 0, s); });
    const remove = (spread: string) => raw((p) => { p.spreads = p.spreads.filter((s: Json) => s.id !== spread); });
    const insert = (id: string, after: string | null) => raw((p) => { const at = after === null ? 0 : p.spreads.findIndex((s: Json) => s.id === after) + 1; p.spreads.splice(at, 0, { id, definition: Object.keys(info.spreads)[0], params: { merge_a: id }, boxes: {}, elements: {} }); });
    for (let i = 0; i < 3; i++) {
      const [a, b, c, d, e] = i === 0 ? ids : shuffle(ids);
      add('spread-order', 'different-moves', [move(a, c)], [move(d, b)]);
      add('spread-order', 'same-spread', [move(a, c)], [move(a, d)]);
      add('spread-order', 'move-and-remove', [move(a, c)], [remove(a)]);
      add('spread-order', 'move-and-remove-anchor', [move(a, c)], [remove(c)]);
      add('spread-order', 'insert-and-move-neighbour', [insert('merge_new', b)], [move(b, d)]);
      add('spread-order', 'insert-and-remove-neighbour', [insert('merge_new', b)], [remove(b)]);
      add('spread-order', 'insert-on-both', [insert('merge_new', b), insert('merge_new2', 'merge_new')], [insert('merge_other', b)]);
      add('spread-order', 'remove-and-edit', [remove(a)], [param(a, 'merge_a', 1)]);
      add('spread-order', 'many-moves', [move(a, null), move(b, e), move(c, d)], [move(e, a), move(b, null), remove(d)]);
    }
    add('spread-order', 'same-move', [move(ids[0], ids[2])], [move(ids[0], ids[2])]);
    add('spread-order', 'reversed', [raw((p) => { p.spreads.reverse(); })], [move(ids[0], ids[2]), insert('merge_new', ids[1])]);
    add('spread-order', 'same-id-added', [insert('merge_new', ids[0])], [insert('merge_new', ids[2]), param('merge_new', 'merge_a', 'other')]);
    add('spread-order', 'commands', [cmd({ op: 'move_spread', spread: ids[1], after: ids[3] })], [cmd({ op: 'remove_spread', spread: ids[2] })]);

    // Layouts.
    for (const op of switches.slice(0, 7)) {
      add('layout', 'switch-and-parameter', [cmd(op)], [param(op.spread, 'merge_a', 1)]);
      const at = photoBoxes.find((b) => b.spread === op.spread);
      if (at) { add('layout', 'switch-and-replace', [cmd(op)], [assign(at, { photo: somePhoto() })]); add('layout', 'switch-and-crop', [cmd(op)], [box(at, (b) => { b.focus = { centerX: .1, centerY: .2 }; })]); }
      const other = switches.find((o) => o.spread === op.spread && o.definition !== op.definition);
      if (other) add('layout', 'switch-on-both', [cmd(op)], [cmd(other)]);
    }
    const definition = (id: string, to: string) => raw((p) => { shown(spreadOf(p, id)).definition = to; });
    add('layout', 'definitions', [definition(ids[0], 'merge_one')], [definition(ids[0], 'merge_two')]);
    add('layout', 'definition-and-remove', [definition(ids[1], 'merge_one')], [remove(ids[1])]);
    const page = (side: string, n: number) => raw((p) => { const s = p.spreads[0]; s.pages = { ...s.pages, [side]: { definition: 'merge_page', params: { merge_a: n }, boxes: {}, elements: {} } }; s.split = true; });
    add('layout', 'split-on-both', [page('left', 1)], [page('right', 2)]);
    add('layout', 'split-same-page', [page('left', 1)], [page('left', 2)]);
    add('layout', 'split-and-merge', [raw((p) => { delete p.spreads[0].split; })], [page('left', 2)], [page('left', 1), page('right', 1)]);
    add('layout', 'page-removed', [raw((p) => { delete p.spreads[0].pages.left; })], [page('left', 2)], [page('left', 1), page('right', 1)]);

    // Boxes.
    for (const at of shuffle(photoBoxes).slice(0, 2)) {
      const crop = (zoom: number, x: number) => box(at, (b) => { b.crops = { wide: { centerX: x, centerY: 1 / 3, zoom } }; });
      add('box', 'replace-on-both', [assign(at, { photo: photoIds[0] })], [assign(at, { photo: photoIds[1] ?? photoIds[0] })]);
      add('box', 'replace-and-crop', [assign(at, { photo: photoIds.at(-1) })], [crop(2, .5)]);
      add('box', 'crop-on-both', [crop(1.125, .125)], [crop(2.675, .005)]); add('box', 'crop-ties', [crop(1.375, .145)], [crop(19.995, .285)]);
      add('box', 'focus-on-both', [box(at, (b) => { b.focus = { centerX: .145, centerY: .5 }; })], [box(at, (b) => { b.focus = { centerX: .555, centerY: 1 }; })]);
      add('box', 'clear-and-replace', [assign(at, {})], [assign(at, { photo: photoIds[0] })]);
      add('box', 'photo-and-text', [assign(at, { text: 'merge_notes' })], [assign(at, { photo: photoIds[0] })]);
      add('box', 'removed-and-edited', [raw((p) => { delete shown(spreadOf(p, at.spread)).boxes[at.box]; })], [crop(3, .5)]);
      add('box', 'unknown-key', [box(at, (b) => { b.future = { a: 1 }; })], [box(at, (b) => { b.future = { a: 2 }; b.later = [1]; })]);
      add('box', 'parameter', [box(at, (b) => { b.params.merge_a = 1; })], [box(at, (b) => { b.params.merge_a = 2; })]);
    }

    // Photo sets, and content set aside.
    const [p0, p1, p2, p3] = [0, 1, 2, 3].map((n) => photoIds[n % photoIds.length]);
    const set = (...keys: string[]): Edit => raw((p) => { const s = shown(p.spreads[0]); for (const k of Object.keys(s.boxes)) if (k.startsWith('pics-')) delete s.boxes[k]; for (const k of keys) s.boxes['pics-' + k] = { photo: { a: p0, b: p1, c: p2 }[k] ?? p3, params: {} }; if (keys.length) s.sets = { ...s.sets, pics: keys.map((k) => 'pics-' + k) }; else delete s.sets; });
    const pics = [set('a', 'b', 'c')], item = (k: string, change: (b: Json) => void): Edit => raw((p) => change(shown(p.spreads[0]).boxes['pics-' + k]));
    add('photo-set', 'add-on-both', [set('a', 'x', 'b', 'c')], [set('a', 'b', 'c', 'y')], pics); add('photo-set', 'order-on-both', [set('b', 'c', 'a')], [set('b', 'a', 'c')], pics);
    add('photo-set', 'remove-and-edit', [set('a', 'c')], [item('b', (b) => { b.params.merge_a = 1; })], pics); add('photo-set', 'remove-and-move', [set('a', 'c')], [set('b', 'a', 'c')], pics);
    add('photo-set', 'cleared-item', [raw((p) => { const s = shown(p.spreads[0]); s.sets.pics = ['pics-a', 'pics-c']; s.boxes['pics-b'] = { params: { kept: 1 } }; })], [item('b', (b) => { b.params.merge_a = 1; })], pics);
    add('photo-set', 'emptied', [set()], [set('a', 'b', 'c', 'x')], pics); add('photo-set', 'made-on-both', [set('a', 'b')], [set('b', 'c')]);
    add('photo-set', 'photo-removed', [raw((p, photos) => { set('a', 'b')({ files: { project: p } } as Version); delete photos.merge_photo; })], [raw((_p, photos) => { photos.merge_photo.title = 'Edited'; }), item('c', (b) => { b.params.merge_a = 1; })], [raw((_p, photos) => { photos.merge_photo = { path: 'photos/merge.jpg' }; }), set('a', 'b', 'c'), item('c', (b) => { b.photo = 'merge_photo'; })]);
    const aside = (...boxes: string[]): Edit => raw((p) => { const d = boxes.map((b) => ({ from: 'spread', box: b, state: { photo: b === 'x' ? p0 : p1, params: {} } })); if (d.length) p.spreads[0].displaced = d; else delete p.spreads[0].displaced; });
    add('displaced', 'add-on-both', [aside('x', 'y')], [aside('x', 'z')], [aside('x')]); add('displaced', 'remove-and-add', [aside()], [aside('x', 'z', 'z')], [aside('x')]); add('displaced', 'twice', [aside('x', 'x')], [aside('x', 'x', 'x')], [aside('x')]);

    add('displaced', 'one-side-more', [aside('x', 'y')], [], [aside('x')]); add('displaced', 'one-side-none', [aside()], [], [aside('x')]); add('displaced', 'one-side-first', [aside('x')], [param(ids[0], 'merge_a', 1)]); add('displaced', 'both-alike', [aside('x', 'y')], [aside('x', 'y'), param(ids[0], 'merge_a', 1)], [aside('x')]);

    // The cover.
    const cover = (change: (c: Json) => void): Edit => raw((p) => { p.cover ??= coverState(); change(p.cover); }), withCover = [cover(() => {})], noCover: Edit = raw((p) => { delete p.cover; });
    add('cover', 'one-side', [cover((c) => { c.params.tone = 'light'; })], [param(ids[0], 'merge_a', 1)], withCover);
    add('cover', 'both-parameters', [cover((c) => { c.params.tone = 'light'; })], [cover((c) => { c.params.size = 2; })], withCover);
    add('cover', 'both-same-parameter', [cover((c) => { c.params.tone = 'light'; })], [cover((c) => { c.params.tone = 'red'; })], withCover);
    add('cover', 'both-boxes', [cover((c) => { c.boxes.hero.photo = p1; })], [cover((c) => { c.boxes.hero.crops = { wide: { centerX: .5, centerY: .5, zoom: 1.5 } }; })], withCover);
    add('cover', 'added-on-one', [cover(() => {})], [param(ids[0], 'merge_a', 1)], [noCover]);
    add('cover', 'added-on-both', [cover(() => {})], [cover((c) => { c.params.tone = 'red'; c.params.extra = 1; })], [noCover]);
    add('cover', 'removed-and-edited', [noCover], [cover((c) => { c.params.tone = 'red'; })], withCover);
    add('cover', 'layouts', [cover((c) => { c.definition = 'merge_one'; })], [cover((c) => { c.definition = 'merge_two'; c.elements.spine.params.size = 11; })], withCover);
    const coverTargets = targets.filter(({ op }) => op.scope === 'cover' || op.cover); if (coverTargets.length > 1) add('cover', 'declared', [cmd({ ...coverTargets[0].op, value: coverTargets[0].values[1] })], [cmd({ ...coverTargets[1].op, value: coverTargets[1].values[1] })], [noCover]);

    // Photos.
    const photo = (id: string, entry: Json): Edit => raw((_p, photos) => { photos[id] = { ...photos[id], ...entry }; for (const k of Object.keys(photos[id])) if (photos[id][k] === undefined) delete photos[id][k]; });
    const without = (id: string): Edit => raw((_p, photos) => { delete photos[id]; }), added = (id: string, entry: Json): Edit => raw((_p, photos) => { photos[id] = entry; });
    const own = { path: 'photos/merge.jpg', title: 'Harbour' }, prepared = [added('merge_photo', own)];
    const lightroom = (n: string, more = {}) => ({ lightroom: { catalog: 'CATALOG-0001', uuid: 'UUID-0000-' + n, ...more } }), apple = (n: string, more = {}) => ({ photos: { cloud: 'cloud:00' + n + ':xyz', ...more } });
    add('photo', 'added-on-both', [added('merge_one', own)], [added('merge_two', own)]); add('photo', 'same-id-added', [added('merge_one', own)], [added('merge_one', { path: 'photos/other.jpg', title: 'Quay' })]);
    add('photo', 'removed-and-placed', [without('merge_photo')], [assign(photoBoxes[0] ?? { spread: ids[0], box: 'merge_box' }, { photo: 'merge_photo' })], prepared);
    add('photo', 'removed-and-named-by-parameter', [without('merge_photo')], [param(ids[0], 'merge_a', 'merge_photo')], prepared); add('photo', 'removed-and-in-list', [without('merge_photo')], [list({ id: 'a', pic: 'merge_photo', n: 1 })], prepared);
    add('photo', 'removed-and-edited', [without('merge_photo')], [photo('merge_photo', { title: 'Edited' })], prepared); add('photo', 'removed-on-both', [without('merge_photo')], [without('merge_photo')], prepared);
    add('photo', 'removed-edited-and-placed', [without('merge_photo')], [photo('merge_photo', { title: 'Edited' }), assign({ spread: ids[0], box: 'merge_box' }, { photo: 'merge_photo', mirror: true }), aside('x')], [...prepared, raw((p) => { p.params.merge_a = 'merge_photo'; })]);
    add('photo', 'metadata', [photo('merge_photo', { title: 'One' })], [photo('merge_photo', { title: 'Two', caption: 'new' })], prepared); add('photo', 'metadata-fields', [photo('merge_photo', { title: 'One' })], [photo('merge_photo', { credit: 'Me', altText: 'é' })], prepared);
    add('photo', 'metadata-removed', [photo('merge_photo', { title: undefined })], [photo('merge_photo', { title: 'Two' })], prepared); add('photo', 'commands', [cmd({ op: 'set_photo_metadata', photo: p0, values: { title: 'One' } })], [cmd({ op: 'set_photo_metadata', photo: p0, values: { title: 'Two', caption: 'new' } })]);
    add('photo', 'relinked-and-titled', [photo('merge_photo', { path: '/Volumes/a/merge.jpg', linked: true })], [photo('merge_photo', { title: 'Two' })], prepared); add('photo', 'sources', [photo('merge_photo', { path: 'photos/a.jpg' })], [photo('merge_photo', { path: 'photos/b.jpg' })], prepared);
    add('photo', 'linked-paths', [photo('merge_photo', { path: '/a/x.jpg' })], [photo('merge_photo', { path: '/b/y.jpg', title: 'Two' })], [added('merge_photo', { path: '/c/z.jpg', linked: true })]);
    add('photo', 'lightroom', [photo('merge_photo', { ...lightroom('0002'), title: 'L' })], [photo('merge_photo', { ...lightroom('0003', { name: 'x.dng' }) })], [added('merge_photo', lightroom('0001'))]); add('photo', 'lightroom-name', [photo('merge_photo', lightroom('0001', { name: 'a.dng' }))], [photo('merge_photo', { title: 'Two' })], [added('merge_photo', lightroom('0001'))]);
    add('photo', 'apple', [photo('merge_photo', { ...apple('2', { local: 'LOCAL-0001/L0' }) })], [photo('merge_photo', { ...apple('3', { name: 'x.heic' }), caption: 'c' })], [added('merge_photo', apple('1'))]); add('photo', 'provider-changed', [added('merge_photo', { ...lightroom('0009'), title: 'Harbour' })], [photo('merge_photo', { title: 'Two', future: 1 })], prepared);

    // A photo that is taken out by a choice, wherever the book shows it: on the cover, set aside, in a parameter.
    add('photo', 'removed-from-the-cover', [without('merge_photo')], [photo('merge_photo', { title: 'Edited' })], [...prepared, cover((c) => { c.boxes.hero = { photo: 'merge_photo', crops: { wide: { centerX: .5, centerY: .5, zoom: 2 } }, focus: { centerX: .5, centerY: .5 }, rotation: 90, mirror: true, params: { pic: 'merge_photo', kept: 1 } }; c.params.pic = 'merge_photo'; c.elements.spine.params.pic = 'merge_photo'; })]);
    add('photo', 'removed-and-placed-on-the-cover', [without('merge_photo')], [cover((c) => { c.boxes.hero.photo = 'merge_photo'; })], [...prepared, ...withCover]);
    // An entry that is a file and names, for a newer version, something in Lightroom: with the sides' halves it is neither.
    add('photo', 'merged-into-none', [added('merge_photo', { title: 'Harbour', ...lightroom('0002') })], [photo('merge_photo', { lightroom: 6 })], [added('merge_photo', { ...own, lightroom: 5 })]);

    // References to texts and files.
    const refs = (section: 'texts' | 'files', id: string, ref: Json): Edit => raw((p) => { if (ref === undefined) delete p[section][id]; else p[section][id] = ref; });
    for (const [section, id, path] of [['texts', 'merge_notes', note], ['files', 'merge_data', data]] as const) {
      add('reference', section + '-removed-and-used', [refs(section, id, undefined)], [section === 'texts' ? assign({ spread: ids[0], box: 'merge_box' }, { text: id }) : param(ids[0], 'merge_a', id)]);
      add('reference', section + '-removed-and-changed', [refs(section, id, undefined)], [refs(section, id, { path: '/a/b.md', linked: true }), param(ids[0], 'merge_a', id)]);
      add('reference', section + '-replaced-on-both', [refs(section, id, path.replace('merge', 'one'))], [refs(section, id, path.replace('merge', 'two'))]);
      add('reference', section + '-linked-on-both', [refs(section, id, { path: '/a/b.md', linked: true })], [refs(section, id, { path: '/c/d.md', linked: true })]); add('reference', section + '-linked-and-replaced', [refs(section, id, { path: '/a/b.md', linked: true })], [refs(section, id, path.replace('merge', 'two'))]);
      add('reference', section + '-added-on-both', [refs(section, 'merge_new', path.replace('merge', 'one'))], [refs(section, 'merge_new2', path.replace('merge', 'two'))]);
    }
    // A text neither side lists any more while the book still names it: it comes back from the base.
    for (const [section, id] of [['texts', 'merge_notes'], ['files', 'merge_data']] as const) add('reference', section + '-removed-on-both-and-named', [refs(section, id, undefined)], [refs(section, id, undefined), param(ids[1], 'merge_b', 1)], [param(ids[0], 'merge_a', id)]);
    { const at = { spread: ids[0], box: 'merge_box' }, second = refs('texts', 'merge_second', 'texts/merge-second.md'), third = refs('texts', 'merge_third', 'texts/merge-third.md');
      add('box', 'another-text-on-both', [assign(at, { text: 'merge_second' })], [assign(at, { text: 'merge_third' })], [second, third, assign(at, { text: 'merge_notes' })]);
      add('box', 'text-on-both', [assign(at, { text: 'merge_second' })], [assign(at, { text: 'merge_notes' })], [second]);
      add('box', 'text-replaced-and-cleared', [assign(at, { text: 'merge_second' })], [assign(at, {})], [second, assign(at, { text: 'merge_notes' })]); }
    add('reference', 'dialects', [refs('texts', 'merge_notes', { path: note, dialect: 'one' })], [refs('texts', 'merge_notes', { path: note, dialect: 'two' })]);
    add('reference', 'linked-dialects', [refs('texts', 'merge_notes', { path: '/a/b.md', linked: true, dialect: 'one' })], [refs('texts', 'merge_notes', { path: '/a/c.md', linked: true, dialect: 'two' })], [refs('texts', 'merge_notes', { path: '/a/b.md', linked: true })]);
    const blob = (body: string): Edit => (v) => { v.blobs[data] = body; };
    add('reference', 'file-contents', [blob('one')], [blob('two')]); add('reference', 'file-content-one-side', [blob('one')], [param(ids[0], 'merge_a', 1)]);

    // Text bodies.
    const body = (change: (l: string[]) => void, end = '\n') => { const l = [...paragraphs]; change(l); return l.join('\n') + end; };
    const bodies: [string, string, string, string?][] = [
      ['different-lines', body((l) => { l[2] = 'The first, changed.'; }), body((l) => { l[6] = 'The third, changed é.'; })], ['same-line', body((l) => { l[2] = 'One way.'; }), body((l) => { l[2] = 'Another way.'; })], ['same-line-equal', body((l) => { l[2] = 'One way.'; l[12] = 'Fin.'; }), body((l) => { l[2] = 'One way.'; })],
      ['adjacent-lines', body((l) => { l[8] = '- 1'; }), body((l) => { l[9] = '- 2'; })], ['one-line-between', body((l) => { l[8] = '- 1'; }), body((l) => { l[10] = '- 3'; })], ['delete-and-edit', body((l) => { l.splice(4, 2); }), body((l) => { l[4] = 'The second, edited.'; })], ['delete-and-edit-next', body((l) => { l.splice(4, 2); }), body((l) => { l[6] = 'Edited.'; })],
      ['insert-same-place', body((l) => { l.splice(4, 0, 'New one.', ''); }), body((l) => { l.splice(4, 0, 'New two.', ''); })], ['insert-beside-edit', body((l) => { l.splice(4, 0, 'New one.', ''); }), body((l) => { l[4] = 'Edited.'; })], ['append-on-both', body((l) => { l.push('One.'); }), body((l) => { l.push('Two.'); })], ['prepend-on-both', body((l) => { l.unshift('One.'); }), body((l) => { l.unshift('Two.'); })],
      ['clusters', body((l) => { l[2] = 'a'; l[4] = 'b'; l[8] = 'c'; }), body((l) => { l[2] = 'x'; l.splice(3, 3, 'y'); l[12] = 'z'; })], ['no-final-newline', body(() => {}, ''), body((l) => { l[0] = '# Title'; })], ['no-final-newline-and-append', body(() => {}, ''), body((l) => { l.push('More.'); })],
      ['line-endings', body(() => {}).replace(/\n/g, '\r\n'), body((l) => { l[2] = 'Changed.'; })], ['crlf-both', body((l) => { l[2] = 'One.'; }).replace(/\n/g, '\r\n'), body((l) => { l[6] = 'Two.'; }).replace(/\n/g, '\r\n'), body(() => {}).replace(/\n/g, '\r\n')], ['combining', body((l) => { l[2] = 'Caf\u00e9'; }), body((l) => { l[2] = 'Cafe\u0301'; })], ['non-ascii', body((l) => { l[2] = '日本語 😀'; }), body((l) => { l[6] = 'Ünïcödé 👩‍💻'; })],
      ['emptied', '', body((l) => { l[2] = 'Changed.'; })], ['repeated-lines', body((l) => { l.splice(3, 0, '', 'x', ''); }), body((l) => { l.splice(5, 0, 'x', '', 'x'); }), body((l) => { l.splice(1, 0, '', '', 'x'); })], ['rewritten', 'All new.\n', 'New as well.\n'],
    ];
    for (const [label, x, y, base] of bodies) add('text', label, [text(x)], [text(y)], base !== undefined ? [text(base)] : []);
    add('text', 'without-the-bodies', [text('one'), (v) => { (v as Json).noTexts = true; }], [text('two')]);
    add('text', 'edited-and-removed', [text('Edited.\n')], [refs('texts', 'merge_notes', undefined)]);

    // Front matter.
    const fm = (yaml: string, rest = lines(...paragraphs), nl = '\n') => ('---\n' + yaml + '---\n' + rest).replace(/\n/g, nl), meta = 'title: Harbour\ndate: 2026-05-01\ntags: [sea, walk]\nplace:\n  name: Torre\n  zoom: 1.10\n';
    const other = lines(...paragraphs.slice(0, 5), 'Changed.', ...paragraphs.slice(6));
    const fronts: [string, string, string, string?][] = [
      ['one-side', fm(meta.replace('Harbour', 'Quay')), fm(meta, other)], ['different-keys', fm(meta.replace('Harbour', 'Quay')), fm(meta.replace('2026-05-01', '2026-05-02'))], ['same-key', fm(meta.replace('Harbour', 'Quay')), fm(meta.replace('Harbour', '"Pier: north"'))], ['same-key-equal', fm(meta.replace('Harbour', 'Quay')), fm(meta.replace('Harbour', '"Quay"'), other)],
      ['nested', fm(meta.replace('Torre', 'Torre é')), fm(meta.replace('1.10', '12'))], ['nested-same', fm(meta.replace('Torre', 'A')), fm(meta.replace('Torre', 'B'))], ['list', fm(meta.replace('[sea, walk]', '[sea]')), fm(meta.replace('[sea, walk]', '\n  - sea\n  - sun'))], ['removed-key', fm(meta.replace('title: Harbour\n', '')), fm(meta.replace('Harbour', 'Quay'))], ['added-keys', fm(meta + 'one: 1\n'), fm(meta + 'two: |\n  a\n  b\n')],
      ['comments', fm('# mine\n' + meta.replace('Harbour', 'Quay # why')), fm(meta + 'extra: 0x1F\n')], ['removed-and-edited', lines(...paragraphs), fm(meta.replace('Harbour', 'Quay'))], ['removed', lines(...paragraphs), fm(meta, other)], ['added-on-both', fm('title: One\n'), fm('title: Two\nmore: yes\n'), lines(...paragraphs)], ['emptied', fm(''), fm(meta + 'a: 1\n')],
      ['invalid', fm(meta + 'title: Again\n'), fm(meta.replace('Harbour', 'Quay'))], ['not-yaml', '---\nA line of text.\n---\n' + other, '---\nA line of text.\n---\n' + lines(...paragraphs) + 'More.\n', '---\nA line of text.\n---\n' + lines(...paragraphs)], ['anchors', fm(meta + 'a: &x [1, 2]\nb: *x\n'), fm(meta + 'c: 3\n')], ['crlf', fm(meta.replace('Harbour', 'Quay'), lines(...paragraphs), '\r\n'), fm(meta.replace('2026-05-01', '2026-05-02'), lines(...paragraphs), '\r\n'), fm(meta, lines(...paragraphs), '\r\n')],
      ['crlf-one-side', fm(meta.replace('Harbour', 'Quay'), lines(...paragraphs), '\r\n'), fm(meta.replace('2026-05-01', '2026-05-02'))], ['no-newline-after-fence', '---\n' + meta.replace('Harbour', 'Quay') + '---', fm(meta, other)], ['long-values', fm(meta + 'text: >\n  ' + 'many words here '.repeat(12) + '\n'), fm(meta + 'quote: "' + 'say \\"this\\" again '.repeat(9) + '"\n')], ['dots', fm(meta.replace('Harbour', 'Quay')).replace('---\n# Notes', '...\n# Notes'), fm(meta + 'a: b\n')], ['bom', '\ufeff' + fm(meta.replace('Harbour', 'Quay')), '\ufeff' + fm(meta + 'a: b\n'), '\ufeff' + fm(meta)],
    ];
    for (const [label, x, y, base] of fronts) add('front-matter', label, [text(x)], [text(y)], [text(base ?? fm(meta))]);
    add('front-matter', 'not-finite', [text(fm(meta + 'a: .inf\n'))], [text(fm(meta + 'b: 1\n'))], [text(fm(meta))]);

    // Book fields, the template's files, keys this version does not know.
    const field = (key: string, value: Json): Edit => raw((p) => { if (value === undefined) delete p[key]; else p[key] = value; }), tpl = (path: string, body?: string): Edit => (v) => { if (body === undefined) delete v.template[path]; else v.template[path] = sha(body); };
    add('book', 'title', [field('title', 'One')], [field('title', 'Two')]); add('book', 'import-mode', [field('importMode', 'link')], [field('importMode', 'copy')]); add('book', 'format', [field('format', 'merge_one')], [field('format', 'merge_two')]);
    add('book', 'unknown-keys', [field('future', { a: 1 }), field('later', 1)], [field('future', { a: 2 }), field('2030', [])]); add('book', 'template-version', [raw((p) => { p.template.version = '98'; })], [raw((p) => { p.template.version = '99'; p.template.origin = 'x'; })]); add('book', 'template-replaced', [raw((p) => { p.template.id = 'merge_other'; })], [field('title', 'Two')]); add('book', 'template-replaced-on-both', [raw((p) => { p.template.id = 'merge_other'; })], [raw((p) => { p.template.id = 'merge_other'; })]);
    add('book', 'spread-unknown-key', [raw((p) => { p.spreads[0].future = 1; })], [raw((p) => { p.spreads[0].future = 2; p.spreads[0].later = {}; })]);
    add('template-file', 'edited-on-both', [tpl('template/index.tsx', 'a')], [tpl('template/index.tsx', 'b')]); add('template-file', 'different-files', [tpl('template/index.tsx', 'a')], [tpl('template/style.css', 'b')]); add('template-file', 'removed-and-edited', [tpl('template/lib/map.ts')], [tpl('template/lib/map.ts', 'b')]); add('template-file', 'added', [tpl('template/é.ts', 'a'), tpl('template/a.ts', 'a')], [tpl('template/e\u0301.ts', 'b'), tpl('template/lib/map.ts')]);

    // One side unchanged, and both alike.
    const several = [field('title', 'New'), param(ids[1], 'merge_a', 1), move(ids[0], ids[1]), photo(p0, { title: 'T' }), text('Changed.\n')];
    add('unchanged', 'one-side', several, []); add('unchanged', 'neither', [], []); add('unchanged', 'both-alike', several, several);

    // Versions no build writes, whose merge the schema refuses.
    cases.push({ family: 'invalid', label: 'project', prepare: [], a: [param(ids[0], 'merge_a', 1)], b: [param(ids[1], 'merge_a', 1)], manifest: (p) => { p.title = '  '; } });
    cases.push({ family: 'invalid', label: 'spread', prepare: [], a: [param(ids[0], 'merge_a', 1)], b: [], manifest: (p) => { p.spreads[2].split = true; delete p.spreads[2].pages; p.spreads[2].sets = { pics: ['none'] }; } });

    // Several edits a side, drawn from all of the above. One that does not apply after the others is left out.
    const attempt = (edits: Edit[]): Edit => (v) => { const next = clone(v); try { for (const edit of edits) edit(next); checked(next); } catch { return; } Object.assign(v, next); };
    const pool = cases.filter((c) => !c.prepare.length && !['unchanged', 'text', 'front-matter', 'invalid'].includes(c.family) && !c.label.startsWith('template-replaced')).flatMap((c) => [c.a, c.b]);
    for (let i = 0; i < mixed; i++) { const side = () => Array.from({ length: i % 2 ? 2 + int(5) : 8 + int(18) }, () => attempt(pick(pool))); add('mixed', String(i), [...side(), text(pick(bodies)[1])], [...side(), text(pick(bodies)[2])]); }

    // --- Run them.
    const baseSchema = manifests(origin, false), baseStored = manifests(origin, true);
    const bases = { projectLocal: new LineBase(pretty(baseSchema.project)), photosLocal: new LineBase(pretty(baseSchema.photos)), projectStored: new LineBase(pretty(baseStored.project)), photosStored: new LineBase(pretty(baseStored.photos)) };
    // What a merge of three equal versions writes: the results are stored as changes of it.
    const unchanged = mergeBookStates({ base: clone(baseStored), local: clone(baseSchema), remote: clone(baseStored) }) as Json;
    const mergedBases = { projectMerged: new LineBase(pretty(unchanged.project)), photosMerged: new LineBase(pretty(unchanged.photos)) };
    const recorded: string[] = [], tally: Record<string, number> = {}, kinds: Record<string, number> = {}; let skipped = 0, mergeRuns = 0, refused = 0;
    for (const { family, label, prepare, a, b, manifest } of cases) {
      let versions: [Version, Version, Version];
      try { const base = run(origin, prepare); versions = [base, run(base, a), run(base, b)]; } catch (error) { if (error instanceof Skip || /^(project|photos)\.json/.test((error as Error).message)) { skipped++; console.error('skipped', family, label, (error as Error).message); continue; } throw error; }
      for (const swapped of [false, true]) {
        const [base, ours, theirs] = [versions[0], versions[swapped ? 2 : 1], versions[swapped ? 1 : 2]];
        const input = { base: manifests(base, true), local: manifests(ours, false), remote: manifests(theirs, true) };
        if (manifest) for (const version of [input.base, input.local, input.remote]) manifest(version.project);
        const paths = conflictingTextPaths(input.base.content, input.local.content, input.remote.content), texts: Json = {};
        if (!versions.some((v) => (v as Json).noTexts)) for (const path of paths) texts[path] = { ...(base.texts[path] !== undefined ? { base: base.texts[path] } : {}), local: ours.texts[path] ?? '', remote: theirs.texts[path] ?? '' };
        const runs: Json[] = [];
        const merge = (choices?: MergeConflictChoices) => {
          mergeRuns++;
          let result: Json;
          try { result = mergeBookStates({ ...clone(input), texts, prefer: 'remote', ...(choices ? { choices } : {}) } as MergeBookInput); } catch (error) { result = { throws: (error as Error).name }; }
          if (result.ok) for (const { kind } of result.conflicts) kinds[kind] = (kinds[kind] ?? 0) + 1; else refused++;
          runs.push({ ...(choices ? { choices } : {}), ...(result.ok ? { ok: true, project: mergedBases.projectMerged.delta(pretty(result.project)), photos: mergedBases.photosMerged.delta(pretty(result.photos)),
            content: Object.entries<Json>(result.content).filter(([path, c]) => !(c.source === 'local' && c.digest === input.local.content[path] && c.digest === input.base.content[path])).map(([path, c]) => [path, c.source, c.text ?? c.digest]), contentOrder: sha(Object.keys(result.content).join('\n')).slice(0, 12),
            conflicts: result.conflicts.map((c: Json) => [c.kind, c.path, c.winner, ...[c.id, c.location, c.label, c.localSummary, c.remoteSummary].map((s: Json) => s.toWellFormed())]), summary: (formatMergeConflicts(result.conflicts) as Json).toWellFormed() } : { ok: false, ...(result.throws ? { throws: result.throws } : { reason: result.reason }) }) });
          return result;
        };
        const first = merge();
        if (first.ok && first.conflicts.length) {
          const list = first.conflicts as { id: string; winner: MergeSide }[], flip = (side: MergeSide): MergeSide => side === 'local' ? 'remote' : 'local';
          merge({ defaultSide: 'local' });
          merge({ defaultSide: 'remote', byId: Object.fromEntries(list.map((c) => [c.id, flip(c.winner)])) });
          if (list.length > 1) merge({ defaultSide: 'remote', byId: Object.fromEntries(list.map((c, i) => [c.id, i % 2 ? 'local' : 'remote'])) });
        }
        const stored = (m: typeof input.base, local: boolean) => ({ project: (local ? bases.projectLocal : bases.projectStored).delta(pretty(m.project)), photos: (local ? bases.photosLocal : bases.photosStored).delta(pretty(m.photos)), content: m.content });
        const same = (m: typeof input.base) => { const s: Json = stored(m, m === input.local); s.content = Object.fromEntries([...new Set([...Object.keys(baseStored.content), ...Object.keys(m.content)])].filter((path) => m.content[path] !== baseStored.content[path]).map((path) => [path, m.content[path] ?? null])); if (!Object.keys(s.content).length) delete s.content; for (const k of ['project', 'photos']) if (s[k] === null) delete s[k]; return s; };
        recorded.push(JSON.stringify({ name: family + '/' + label + '#' + recorded.length, family, order: swapped ? 'swapped' : 'given', base: same(input.base), local: same(input.local), remote: same(input.remote), ...(paths.length ? { conflictingTexts: paths, texts } : {}), runs }));
        tally[family] = (tally[family] ?? 0) + 1;
      }
    }
    const texts = Object.fromEntries(Object.entries({ ...bases, ...mergedBases }).map(([key, base]) => [key, base.text]));
    return { text: byLine({ book: book.name, ...texts, content: baseStored.content, cases: recorded.map((one) => JSON.parse(one)) }, ['cases']), report: { book: book.name, mergeCases: recorded.length, skippedPairs: skipped, mergeRuns, refused, families: tally, conflictKinds: kinds } };
}
