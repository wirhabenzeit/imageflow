// The versions a merge is tried on: a base and two edited copies, made with the real commands or, where no command does
// it, by an edit of the data that the schema accepts. What the families of cases share is here; none of it is random, so
// a change here changes only what uses it.
import { createHash } from 'node:crypto';
import { withDefaultCover } from '../../../../../src/default-cover';
import { parseDocument, photoIndexSchema, projectSchema, withBookFormat } from '../../../../../src/project';
import type { ProjectFiles } from '../../../../../src/project';
import { applyProjectCommands, ProjectCommandError } from '../../../../../src/project-commands';
import { clone, loadFiles } from '../shared';
import type { Book, Json, Random } from '../shared';

export const sha = (text: string) => createHash('sha256').update(text).digest('hex');

export type Version = { files: ProjectFiles; texts: Record<string, string>; template: Record<string, string>; blobs: Record<string, string> };
export type Edit = (v: Version) => void;
export class Skip extends Error {}

export type Edits = ReturnType<typeof mergeEdits>;
export function mergeEdits(book: Book) {
  const { project, photoIndex } = loadFiles(book.project, book.photos), info = book.template;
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
  const switches = ({ shuffle }: Random) => shuffle(ids).slice(0, 14).flatMap((spread) => shuffle(Object.keys(info.spreads)).slice(0, 5).map((definition) => ({ op: 'switch_layout', spread, definition }))).filter((op) => { try { return applyProjectCommands(clone(origin.files), info, [op]).changes.length > 0; } catch { return false; } });
  const coverState = (definition = Object.keys(info.coverLayouts ?? {})[0] ?? 'cover'): Json => ({ definition, params: { tone: 'dark' }, boxes: { hero: { photo: photoIds[0], params: {} } }, elements: { spine: { params: { size: 10 } } } });

  // Of the whole book.
  const list = (...items: Json[]): Edit => raw((p) => { p.params.merge_list = items; });
  const move = (spread: string, after: string | null) => raw((p) => { const from = p.spreads.findIndex((s: Json) => s.id === spread), [s] = p.spreads.splice(from, 1); p.spreads.splice(after === null ? 0 : p.spreads.findIndex((o: Json) => o.id === after) + 1, 0, s); });
  const remove = (spread: string) => raw((p) => { p.spreads = p.spreads.filter((s: Json) => s.id !== spread); });
  const insert = (id: string, after: string | null) => raw((p) => { const at = after === null ? 0 : p.spreads.findIndex((s: Json) => s.id === after) + 1; p.spreads.splice(at, 0, { id, definition: Object.keys(info.spreads)[0], params: { merge_a: id }, boxes: {}, elements: {} }); });
  const definition = (id: string, to: string) => raw((p) => { shown(spreadOf(p, id)).definition = to; });
  const page = (side: string, n: number) => raw((p) => { const s = p.spreads[0]; s.pages = { ...s.pages, [side]: { definition: 'merge_page', params: { merge_a: n }, boxes: {}, elements: {} } }; s.split = true; });
  // What the first spread holds.
  const [p0, p1, p2, p3] = [0, 1, 2, 3].map((n) => photoIds[n % photoIds.length]);
  const set = (...keys: string[]): Edit => raw((p) => { const s = shown(p.spreads[0]); for (const k of Object.keys(s.boxes)) if (k.startsWith('pics-')) delete s.boxes[k]; for (const k of keys) s.boxes['pics-' + k] = { photo: { a: p0, b: p1, c: p2 }[k] ?? p3, params: {} }; if (keys.length) s.sets = { ...s.sets, pics: keys.map((k) => 'pics-' + k) }; else delete s.sets; });
  const aside = (...boxes: string[]): Edit => raw((p) => { const d = boxes.map((b) => ({ from: 'spread', box: b, state: { photo: b === 'x' ? p0 : p1, params: {} } })); if (d.length) p.spreads[0].displaced = d; else delete p.spreads[0].displaced; });
  // The cover, the photos, and what the book lists.
  const cover = (change: (c: Json) => void): Edit => raw((p) => { p.cover ??= coverState(); change(p.cover); }), withCover = [cover(() => {})], noCover: Edit = raw((p) => { delete p.cover; });
  const photo = (id: string, entry: Json): Edit => raw((_p, photos) => { photos[id] = { ...photos[id], ...entry }; for (const k of Object.keys(photos[id])) if (photos[id][k] === undefined) delete photos[id][k]; });
  const without = (id: string): Edit => raw((_p, photos) => { delete photos[id]; }), added = (id: string, entry: Json): Edit => raw((_p, photos) => { photos[id] = entry; });
  const own = { path: 'photos/merge.jpg', title: 'Harbour' }, prepared = [added('merge_photo', own)];
  const refs = (section: 'texts' | 'files', id: string, ref: Json): Edit => raw((p) => { if (ref === undefined) delete p[section][id]; else p[section][id] = ref; });
  const blob = (body: string): Edit => (v) => { v.blobs[data] = body; };
  const field = (key: string, value: Json): Edit => raw((p) => { if (value === undefined) delete p[key]; else p[key] = value; }), tpl = (path: string, body?: string): Edit => (v) => { if (body === undefined) delete v.template[path]; else v.template[path] = sha(body); };
  return { ids, photoIds, p0, p1, note, data, paragraphs, lines, info, cmd, raw, text, spreadOf, shown, param, box, assign, photoBoxes, targets, switches, list, move, remove, insert, definition, page, set, aside, cover, withCover, noCover, photo, without, added, own, prepared, refs, blob, field, tpl, run, checked, origin };
}
