// Books in which sources are used in the ways the commands about them tell apart: on the cover, in boxes no layout shows,
// in values. Each is made by operations that come first in a case.
import type { ProjectFiles } from '../../../../../src/project';
import { applyProjectCommands, ProjectCommandError } from '../../../../../src/project-commands';
import { inFormat } from '../shared';
import type { Json } from '../shared';
import type { Cases } from './cases';
import { shown } from './operations';
import type { Op } from './operations';

/** The book in which every case is made. The others differ from it in what the format and the cover allow, so they get
 * the cases that depend on it, which keeps the fixtures small. */
export const isThorough = (cases: Cases) => cases.book.name === 'everything';
/** A second book for what does not depend on the book: this one has numbers as IDs and photos of catalogs. */
export const isSecond = (cases: Cases) => cases.book.name === 'quirks';

/** The files after the operations, or nothing if they are refused. */
export function after(cases: Cases, operations: Op[], files: ProjectFiles = cases.open().book): ProjectFiles | undefined {
  try { return applyProjectCommands(files, inFormat(cases.book.template, files.project.format), operations).files; } catch (error) { if (error instanceof ProjectCommandError) return undefined; throw error; }
}

/** A photo and, if there is a box for it, a text on the cover, in every layout the cover can have. Nothing for a book without a cover. */
export function coverUses(cases: Cases): { id: string; ops: Op[]; photo?: string }[] {
  const { template } = cases.book, { project, photoIndex } = cases.open().book, made: { id: string; ops: Op[]; photo?: string }[] = [];
  const holding = (kind: 'photo' | 'text') => project.spreads.flatMap((spread) => shown(spread).flatMap(([page, state]) => Object.entries<Json>(state.boxes)
    .filter(([box, held]) => held[kind] && Object.hasOwn(kind === 'photo' ? photoIndex : project.texts, held[kind]) && template.spreads[state.definition]?.boxes[box]?.type === (kind === 'photo' ? 'photo' : 'markdown'))
    .map(([box, held]) => ({ from: { spread: spread.id, ...(page ? { page } : {}), box }, source: held[kind] as string }))));
  for (const [id, layout] of Object.entries<Json>(template.coverLayouts ?? {})) for (const format of Object.keys(template.coverFormats ?? {})) {
    if (layout.formats && !layout.formats.includes(format)) continue;
    const ops: Op[] = [...(project.format === undefined && format === template.formatId ? [] : [{ op: 'select_format', format }]), { op: 'switch_layout', cover: true, definition: id }];
    let photo: string | undefined;
    for (const [box, { type }] of Object.entries<Json>(layout.boxes)) for (const { from, source } of holding(type === 'photo' ? 'photo' : 'text')) {
      const next = { op: 'swap_content', from, to: { cover: true, box } };
      if (ops.some((op) => JSON.stringify(op.from) === JSON.stringify(from)) || !after(cases, [...ops, next])) continue;
      ops.push(next);
      if (type === 'photo') photo = source;
      break;
    }
    if (photo && after(cases, ops)) made.push({ id, ops, photo });
    break;
  }
  return made;
}

/** Operations that save `value` in a parameter of every scope that takes it, one of each. */
export function valueUses(cases: Cases, value: string, types: string[]): Op[] {
  const { template } = cases.book, project = cases.open().book.project, found = new Map<string, Op>(), start = coverUses(cases)[0]?.ops ?? [];
  const add = (scope: string, address: Op, parameters: Json) => {
    for (const [key, param] of Object.entries<Json>(parameters ?? {})) {
      const fields = param.type === 'list' ? Object.entries<Json>(param.item).filter(([, { type }]) => types.includes(type)) : [];
      // The ID of an item is no value, also if it is that of a file.
      const saved = types.includes(param.type) ? value : fields.length ? [{ id: value, [fields[0][0]]: value }, { id: 'other', [fields[0][0]]: value.slice(1) }] : undefined;
      const name = scope + (param.type === 'list' ? ' list' : '') + (address.cover ? ' cover' : ''), op = { op: 'set_parameter', scope, ...address, key, value: saved };
      if (saved !== undefined && !found.has(name) && after(cases, [...(address.cover || scope === 'cover' ? start : []), op])) found.set(name, op);
    }
  };
  const layout = (declared: Json, state: Json, scope: string, address: Op) => {
    if (!declared) return;
    add(scope, scope === 'cover' ? {} : address, declared.parameters);
    for (const [owner, element] of Object.entries<Json>(declared.elements)) add('element', { ...address, owner }, element.parameters);
    for (const [owner, box] of Object.entries<Json>(declared.boxes)) if (state.boxes[owner]) add('box', { ...address, owner }, box.parameters);
  };
  add('document', {}, template.parameters);
  for (const spread of project.spreads) for (const [page, state] of shown(spread)) layout(template.spreads[state.definition], state, 'spread', { spread: spread.id, ...(page ? { page } : {}) });
  const cover = after(cases, start)?.project.cover;
  if (cover && start.length) layout(template.coverLayouts[cover.definition], cover, 'cover', { cover: true });
  return [...found.values()];
}

/** Switches to a layout that shows less than the spread holds, a page and a spread layout where there are both. */
export function hidden(cases: Cases, count: number): Op[] {
  const { template } = cases.book, { project } = cases.open().book, all = cases.random.shuffle(project.spreads.flatMap((spread) => spread.split || !Object.keys(spread.boxes).length ? [] : Object.keys(template.spreads).flatMap((definition) =>
    [{ op: 'switch_layout', spread: spread.id, definition }, { op: 'switch_layout', spread: spread.id, page: 'left', definition }, { op: 'switch_layout', spread: spread.id, page: 'right', definition }])));
  const chosen: Op[] = [];
  for (const op of all) {
    if (chosen.length === count) break;
    if (chosen.some(({ spread }) => spread === op.spread)) continue;
    try { if (applyProjectCommands({ project, photoIndex: cases.open().book.photoIndex }, template, [op]).changes.some((change) => /aside|kept|replaced/.test(change))) chosen.push(op); } catch (error) { if (!(error instanceof ProjectCommandError)) throw error; }
  }
  return chosen;
}
