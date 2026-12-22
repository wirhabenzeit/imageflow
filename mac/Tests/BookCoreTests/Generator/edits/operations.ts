// Operations picked at random for the state a book is in. The cases of a command and the histories share these, so a
// change here changes the fixtures of all of them: what only one command needs goes into its own file.
import { withDefaultCover } from '../../../../../src/default-cover';
import type { Project, ProjectFiles } from '../../../../../src/project';
import { applyProjectCommands, ProjectCommandError } from '../../../../../src/project-commands';
import { clone } from '../shared';
import type { Json, Random } from '../shared';
import { refusedValues, validValues } from './values';

export type Op = Record<string, unknown>;
export type Address = { spread: string; page?: 'left' | 'right'; box: string };
export type Drag = { from: Address; to: Omit<Address, 'box'> & { box?: string; set?: string } };

/** The states a spread shows, with the page of each. */
export const shown = (spread: Json): [('left' | 'right') | undefined, Json][] => spread.split ? (['left', 'right'] as const).filter((page) => spread.pages[page]).map((page) => [page, spread.pages[page]]) : [[undefined, spread]];

export class Operations {
  constructor(readonly template: Json, readonly random: Random) {}

  parameters(project: Project, count: number, refused = false): Op[] {
    const { pick, shuffle, some } = this.random, template = this.template, completed: Json = withDefaultCover(project, template), ops: Op[] = [];
    const targets: { target: Op; params: Record<string, Json>; current: Json }[] = [{ target: { scope: 'document' }, params: template.parameters, current: project.params }];
    const layout = (layout: Json, state: Json, scope: string, address: Op) => {
      if (!layout) return;
      targets.push({ target: { scope, ...(scope === 'cover' ? {} : address) }, params: layout.parameters, current: state.params });
      for (const [owner, box] of Object.entries<Json>(layout.boxes)) {
        // A photo set's parameters are those of its items.
        for (const key of box.type === 'photoSet' ? state.sets?.[owner] ?? [] : [owner]) targets.push({ target: { scope: 'box', owner: key, ...address }, params: box.parameters, current: state.boxes[key]?.params ?? {} });
      }
      for (const [owner, element] of Object.entries<Json>(layout.elements)) targets.push({ target: { scope: 'element', owner, ...address }, params: element.parameters, current: state.elements[owner]?.params ?? {} });
    };
    for (const spread of some(project.spreads, Math.max(6, count))) for (const [page, state] of shown(spread)) layout(template.spreads[state.definition], state, 'spread', { spread: spread.id, ...(page ? { page } : {}) });
    if (completed.cover) layout(template.coverLayouts?.[completed.cover.definition], completed.cover, 'cover', { cover: true });
    for (const { target, params, current } of shuffle(targets)) {
      const entries = Object.entries(params);
      if (!entries.length) continue;
      const [key, param] = pick(entries), set = (value: unknown) => ops.push({ op: 'set_parameter', ...target, key, value: clone(value) });
      if (refused) { set(pick(refusedValues(param))); continue; }
      set(pick(validValues(this.random, param, current[key], project)));
      // The value it has already, which changes nothing, or its default.
      set(key in current ? current[key] : param.default);
    }
    return ops.filter((op) => op.value !== undefined);
  }

  moves(project: Project): Op[] {
    const ids = project.spreads.map(({ id }) => id), { pick } = this.random, ops: Op[] = [];
    if (ids.length < 2) return ops;
    const move = (spread?: string, after?: string | null) => ops.push({ op: 'move_spread', spread, after });
    for (let i = 0; i < 10; i++) { const a = pick(ids), b = pick(ids); move(a, b === a ? null : b); }
    move(ids[0], ids.at(-1)); move(ids.at(-1), null); move(ids[1], ids[0]); move(ids[0], ids[0]); move(ids[0], null); move(ids[1], null); move(ids[0], ids[1]); move(ids.at(-1), ids.at(-2));
    return ops;
  }

  /** Layout switches with different outcomes: what carries over, is set aside or comes back, and what is refused. */
  switches(files: ProjectFiles, limit: number): { op: Op; refused: boolean }[] {
    const project = files.project, layouts = this.template.spreads, candidates: Op[] = [], spreads = this.random.some(project.spreads, 24), first = spreads[0].id, ids = Object.keys(layouts);
    for (const spread of spreads) for (const definition of ids) {
      candidates.push({ op: 'switch_layout', spread: spread.id, definition });
      if (spread.split || layouts[definition].span === 'page') for (const page of ['left', 'right']) candidates.push({ op: 'switch_layout', spread: spread.id, page, definition });
    }
    for (const definition of Object.keys(this.template.coverLayouts ?? {})) candidates.push({ op: 'switch_layout', cover: true, definition });
    candidates.push({ op: 'switch_layout', spread: first, definition: 'no_such_layout' }, { op: 'switch_layout', spread: first, definition: ids[0].slice(0, -1) + 'z' }, { op: 'switch_layout', cover: true, definition: 'no_such_cover' }, { op: 'switch_layout', spread: 'no_such_spread', definition: ids[0] });
    const seen = new Map<string, number>(), chosen: { op: Op; refused: boolean }[] = [];
    for (const op of this.random.shuffle(candidates)) {
      let outcome: string, refused = false;
      try {
        const { changes } = applyProjectCommands(files, this.template, [op]);
        outcome = changes.length ? changes[0].replace(/^Changed layout of \S+( \w+)?\. ?/, '').replace(/[A-Z][\w ]*?(?= (and|moves?|kept|on|will)|,|$)/g, 'L') + (op.page ? ' page' : '') + (op.cover ? ' cover' : '') : 'no change';
      } catch (error) {
        if (!(error instanceof ProjectCommandError)) throw error;
        outcome = error.code + error.message.replace(/\S*(layout|Layout) \S+/g, 'L').slice(0, 60);
        refused = true;
      }
      seen.set(outcome, (seen.get(outcome) ?? 0) + 1);
      if (seen.get(outcome)! > 2) continue;
      chosen.push({ op, refused });
      if (chosen.length >= limit) break;
    }
    return chosen;
  }

  swap(project: Project): Op {
    const all: Address[] = [];
    for (const spread of project.spreads) for (const [page, state] of shown(spread)) {
      for (const box of new Set([...Object.keys(this.template.spreads[state.definition]?.boxes ?? {}), ...Object.keys(state.boxes)])) all.push({ spread: spread.id, ...(page ? { page } : {}), box });
    }
    const from = this.random.pick(all), near = all.filter(({ spread }) => spread === from.spread);
    return { op: 'swap_content', from, to: this.random.pick(this.random.next() < .6 ? near : all) };
  }

  /** A drop the editor offers: a photo on a photo box, an item or a set, or a text on a text box. Left out are the two
   * cases the Swift core refuses on purpose, a source the book does not list and a box holding the other kind. */
  drag({ project, photoIndex }: ProjectFiles): Drag | undefined {
    const kind = this.random.next() < .15 ? 'text' : 'photo', listed: Json = kind === 'photo' ? photoIndex : project.texts;
    const from: Drag['from'][] = [], to: Drag['to'][] = [];
    for (const spread of project.spreads) for (const [page, state] of shown(spread)) {
      const at = { spread: spread.id, ...(page ? { page } : {}) };
      for (const [id, declared] of Object.entries<Json>(this.template.spreads[state.definition]?.boxes ?? {})) {
        if (kind === 'photo' && declared.type === 'photoSet') to.push({ ...at, set: id });
        const boxes = declared.type === (kind === 'photo' ? 'photo' : 'markdown') ? [id] : kind === 'photo' && declared.type === 'photoSet' ? state.sets?.[id] ?? [] : [];
        for (const box of boxes) {
          const { photo, text } = state.boxes[box] ?? {}, held = photo ?? text;
          if (held !== undefined && (state.boxes[box][kind] === undefined || !Object.hasOwn(listed, held))) continue;
          to.push({ ...at, box });
          if (held !== undefined) from.push({ ...at, box });
        }
      }
    }
    if (!from.length) return undefined;
    const { pick, next } = this.random, a = pick(from), near = to.filter(({ spread }) => spread === a.spread), sets = to.filter(({ set }) => set), r = next();
    const b = pick(r < .4 && sets.length ? sets : r < .7 ? near : to);
    return b.spread === a.spread && b.page === a.page && b.box === a.box ? undefined : { from: a, to: b };
  }
}
