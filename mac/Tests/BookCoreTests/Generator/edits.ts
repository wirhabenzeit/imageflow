// Edits of one book: batches of commands with their answers and the files they write, one line per case. Each case starts
// from the book as it is on disk. What the editor does on a drop is no operation of the TypeScript rules; here it is the
// batch `drag_content`, carried out by the editor's own `dragContent`.
import { withDefaultCover } from '../../../../src/default-cover';
import { dragContent, stateLayout } from '../../../../src/layouts';
import { editableSpread, keepSets } from '../../../../src/page-editor';
import type { Project, ProjectFiles } from '../../../../src/project';
import { applyProjectCommands, ProjectCommandError } from '../../../../src/project-commands';
import { byLine, clone, LineBase, loadFiles, pretty, Random, repeatable } from './shared';
import type { Book, Json } from './shared';
import { bookID, Session } from './session';

type Op = Record<string, unknown>;
type Step = { apply: unknown } | { drag: Op; random: number } | 'undo' | 'redo';
type Case = { name: string; steps: Step[] };
type Address = { spread: string; page?: 'left' | 'right'; box: string };
export type Amounts = { parameters: number; refused: number; switches: number; sequences: number; swaps: number; drags: number };

const words = ['Along the coast', 'Torre', 'Næss', 'Ünïcödé ✓', 'a "quoted" word', 'back\\slash', 'line\nbreak', 'tab\there', 'emoji 😀', '', ' padded ', 'é', 'e\u0301', '<b>&amp;</b>', '**bold** and *[a link](x)*', 'x'.repeat(300), '2027', '0.1'];
function validValues({ pick, shuffle, next }: Random, param: Json, current: unknown, project: Project): unknown[] {
  const options: unknown[] = [];
  switch (param.type) {
    case 'boolean': options.push(!current, current !== true); break;
    case 'string': options.push(...shuffle(words).filter((w) => param.maxLength === undefined || w.length <= param.maxLength)); break;
    case 'integer': { const lo = param.min ?? 0, hi = Math.min(param.max ?? lo + 50, lo + 50); options.push(lo, hi, Math.floor(lo + next() * (hi - lo + 1)), 3); break; }
    case 'number': { const lo = param.min ?? 0, hi = param.max ?? lo + 10; options.push(lo, hi, lo + (hi - lo) * next(), Math.round((lo + (hi - lo) * next()) * 1e4) / 1e4, lo + 0.1 + 0.2, (lo + hi) / 3); break; }
    case 'enum': options.push(...shuffle(param.options as string[])); break;
    case 'color': options.push('#a1b2c3', '#A1B2C3', '#000000', '#ffffff'); break;
    case 'date': options.push('2027-02-28', '2025-01-01', '2027-12-31', '2026-01-01'); break;
    case 'file': options.push('', ...Object.keys(project.files)); break;
    case 'list': {
      const fields = Object.entries(param.item as Record<string, Json>);
      const item = (id: string) => ({ id, ...Object.fromEntries(fields.map(([key, field]) => [key, validValues(new Random(id.length), field, undefined, project)[0] ?? field.default])) });
      options.push([item('a1')], [item('b1'), item('b2')], [item('z9'), item('a2'), item('m5')], [{ id: 'only' }]);
      break;
    }
  }
  return shuffle(options.filter((value) => JSON.stringify(value) !== JSON.stringify(current))).slice(0, 1).concat(pick(options));
}
function refusedValues(param: Json): unknown[] {
  const bad: unknown[] = [null, {}, [{}], '__nothing__'];
  switch (param.type) {
    case 'boolean': bad.push('true', 1, 0); break;
    case 'string': bad.push(5, true, [], ...(param.maxLength !== undefined ? ['y'.repeat(param.maxLength + 1), '😀'.repeat(Math.ceil(param.maxLength / 2) + 1), '*' + 'e\u0301'.repeat(param.maxLength) + '*'] : [])); break;
    case 'integer': bad.push(1.5, '3', ...(param.min !== undefined ? [param.min - 1] : []), ...(param.max !== undefined ? [param.max + 1] : []), 1e21); break;
    case 'number': bad.push('0.5', ...(param.min !== undefined ? [param.min - 0.5] : []), ...(param.max !== undefined ? [param.max + 0.5] : [])); break;
    case 'enum': bad.push('nope', '', 7, String(param.options[0]) + ' '); break;
    case 'color': bad.push('#abc', 'a1b2c3', '#a1b2c', '#a1b2cg', 'red'); break;
    case 'date': bad.push('2027-02-30', '2027-13-01', '27-01-01', '2027-1-1', 20270101, '2100-02-29', '2000-02-29', ...(param.min ? ['2024-12-31'] : []), ...(param.max ? ['2028-01-01'] : [])); break;
    case 'file': bad.push('no_such_file', 'bad id', 5); break;
    case 'list': bad.push('x', [1], [{ id: 'dup' }, { id: 'dup' }], [{ id: 'bad id' }], [{ id: 'q', undeclared: 1 }], [{ id: 'q', name: 5 }, { id: 'r', km: -1 }, 3], ...(param.max ? [Array.from({ length: param.max + 1 }, (_, i) => ({ id: 'i' + i }))] : []), ...(param.min ? [[]] : [])); break;
  }
  return bad;
}

/** Batches that are no list of operations, and operations without the form of their schema. */
const malformed = (spread: string): unknown[] => [
  'x', [], {}, null, [{}], [5], [null], [[]], [{ op: 'nope' }], [{ op: 5 }], [{ op: 'move_spread' }], [{ op: 'move_spread', spread: 'a' }], [{ op: 'move_spread', spread: 5, after: null }],
  [{ op: 'move_spread', spread: 'a b', after: null }], [{ op: 'move_spread', spread: '$', after: null }], [{ op: 'move_spread', spread: 'a', after: null, extra: 1 }],
  [{ op: 'move_spread', spread: 'a', after: null, extra: 1, more: 2 }], [{ op: 'move_spread', spread: 5, after: null, extra: 1 }], [{ op: 'move_spread', spread: 'a'.repeat(300), after: null }],
  [{ op: 'set_parameter' }], [{ op: 'set_parameter', scope: 'document', key: 'k' }], [{ op: 'set_parameter', scope: 'document', key: 'k', value: null }],
  [{ op: 'set_parameter', scope: 'wat', key: 'k', value: 1 }], [{ op: 'set_parameter', scope: 'document', key: 5, value: 1 }], [{ op: 'set_parameter', scope: 'document', key: '', value: 1 }],
  [{ op: 'set_parameter', scope: 'document', key: 'constructor', value: 1 }], [{ op: 'set_parameter', scope: 'document', key: 'a'.repeat(257), value: 1 }],
  [{ op: 'set_parameter', scope: 'document', key: 'ö', value: 1 }], [{ op: 'set_parameter', scope: 'document', key: 'k', value: 1, spread: 'a' }],
  [{ op: 'set_parameter', scope: 'spread', key: 'k', value: 1 }], [{ op: 'set_parameter', scope: 'document', key: 'k', value: [1] }], [{ op: 'set_parameter', scope: 'document', key: 'k', value: { a: 1 } }],
  [{ op: 'set_parameter', scope: 'cover', key: 'k', value: 1, page: 'left' }], [{ op: 'set_parameter', scope: 'box', cover: true, owner: 'hero', key: 'k', value: 1, spread: 'a' }],
  [{ op: 'switch_layout' }], [{ op: 'switch_layout', definition: 'photo' }], [{ op: 'switch_layout', spread: 'a', cover: true, definition: 'photo' }],
  [{ op: 'switch_layout', cover: true, definition: 'photo', page: 'left' }], [{ op: 'switch_layout', spread: 'a', definition: 'photo', page: 'middle' }],
  [{ op: 'switch_layout', spread: 'a', definition: 5 }], [{ op: 'switch_layout', spread: 'a', definition: 'photo', cover: false }], [{ op: 'switch_layout', spread: 'a', definition: '' }],
  [{ op: 'swap_content' }], [{ op: 'swap_content', from: { spread: 'a', box: 'b' } }], [{ op: 'swap_content', from: 5, to: { spread: 'a', box: 'b' } }], [{ op: 'swap_content', from: { spread: 'a', box: 'b', more: 1 }, to: { spread: 'a', box: 'b' } }],
  [{ op: 'swap_content', from: { spread: 'a', box: 'b b' }, to: { spread: 'a', box: 'b' } }], [{ op: 'swap_content', from: { cover: true, box: 'b' }, to: { box: 'b' } }],
  Array.from({ length: 101 }, () => ({ op: 'move_spread', spread, after: null })),
  [{ op: 'move_spread', spread, after: null }, { op: 'move_spread', spread: 5, after: null }], [{ op: 'move_spread', spread, after: null }, { op: 'switch_layout' }],
];

/** The states a spread shows, with the page of each. */
const shown = (spread: Json): [('left' | 'right') | undefined, Json][] => spread.split ? (['left', 'right'] as const).filter((page) => spread.pages[page]).map((page) => [page, spread.pages[page]]) : [[undefined, spread]];

class EditCases {
  readonly cases: Case[] = [];
  private readonly layouts: Record<string, Json>;
  private readonly random = new Random(1);
  constructor(readonly book: Book) { this.layouts = book.template.spreads; }

  open = () => new Session(this.book.project, this.book.photos, this.book.template);
  add(name: string, ...steps: Step[]) { this.cases.push({ name: name + ' ' + (this.cases.length + 1), steps }); }

  parameters(project: Project, count: number, refused = false): Op[] {
    const { pick, shuffle, some } = this.random, completed: Json = withDefaultCover(project, this.book.template), template = this.book.template, ops: Op[] = [];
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
    for (const spread of some(project.spreads, Math.max(6, count))) for (const [page, state] of shown(spread)) layout(this.layouts[state.definition], state, 'spread', { spread: spread.id, ...(page ? { page } : {}) });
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
    const project = files.project, candidates: Op[] = [], spreads = this.random.some(project.spreads, 24), first = spreads[0].id, ids = Object.keys(this.layouts);
    for (const spread of spreads) for (const definition of ids) {
      candidates.push({ op: 'switch_layout', spread: spread.id, definition });
      if (spread.split || this.layouts[definition].span === 'page') for (const page of ['left', 'right']) candidates.push({ op: 'switch_layout', spread: spread.id, page, definition });
    }
    for (const definition of Object.keys(this.book.template.coverLayouts ?? {})) candidates.push({ op: 'switch_layout', cover: true, definition });
    candidates.push({ op: 'switch_layout', spread: first, definition: 'no_such_layout' }, { op: 'switch_layout', spread: first, definition: ids[0].slice(0, -1) + 'z' }, { op: 'switch_layout', cover: true, definition: 'no_such_cover' }, { op: 'switch_layout', spread: 'no_such_spread', definition: ids[0] });
    const seen = new Map<string, number>(), chosen: { op: Op; refused: boolean }[] = [];
    for (const op of this.random.shuffle(candidates)) {
      let outcome: string, refused = false;
      try {
        const { changes } = applyProjectCommands(files, this.book.template, [op]);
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
  swaps(project: Project): Op {
    const all: Address[] = [];
    for (const spread of project.spreads) for (const [page, state] of shown(spread)) {
      for (const box of new Set([...Object.keys(this.layouts[state.definition]?.boxes ?? {}), ...Object.keys(state.boxes)])) all.push({ spread: spread.id, ...(page ? { page } : {}), box });
    }
    const from = this.random.pick(all), near = all.filter(({ spread }) => spread === from.spread);
    return { op: 'swap_content', from, to: this.random.pick(this.random.next() < .6 ? near : all) };
  }
  drag(project: Project): Op | undefined {
    const from: Address[] = [], to: Json[] = [];
    for (const spread of project.spreads) for (const [page, state] of shown(spread)) {
      const at = { spread: spread.id, ...(page ? { page } : {}) };
      for (const [id, declared] of Object.entries<Json>(this.layouts[state.definition]?.boxes ?? {})) {
        const boxes = declared.type === 'photo' ? [id] : declared.type === 'photoSet' ? state.sets?.[id] ?? [] : [];
        if (declared.type === 'photoSet') to.push({ ...at, set: id });
        for (const box of boxes) { to.push({ ...at, box }); if (state.boxes[box]?.photo) from.push({ ...at, box }); }
      }
    }
    const { pick, next } = this.random, a = pick(from), near = to.filter(({ spread }) => spread === a.spread), sets = to.filter(({ set }) => set), r = next();
    const b = pick(r < .4 && sets.length ? sets : r < .7 ? near : to);
    return b.spread === a.spread && b.page === a.page && b.box === a.box ? undefined : { op: 'drag_content', from: a, to: b };
  }

  collect(amounts: Amounts) {
    const { pick, some, next, int } = this.random, start = this.open().book, template = this.book.template, first = start.project.spreads[0].id;
    for (const op of this.parameters(start.project, 40).slice(0, amounts.parameters)) this.add('set_parameter', { apply: [op] });
    for (const op of this.parameters(start.project, 40, true).slice(0, amounts.refused)) this.add('refused value', { apply: [op] });
    // Every kind of parameter with everything it takes and refuses.
    if (this.book.name === 'everything') for (const [key, param] of Object.entries<Json>(template.parameters)) {
      const taken = Array.from({ length: 8 }, () => validValues(this.random, param, undefined, start.project)).flat(), values = [...taken, ...refusedValues(param)].map((value) => JSON.stringify(value));
      this.add('values of ' + key, ...[...new Set(values)].map((value) => ({ apply: [{ op: 'set_parameter', scope: 'document', key, value: JSON.parse(value) }] })));
    }
    const set = { op: 'set_parameter', key: 'k', value: 1 };
    for (const op of [
      { ...set, scope: 'document' }, { ...set, scope: 'spread', spread: 'no_such_spread' }, { ...set, scope: 'spread', spread: first }, { ...set, scope: 'box', spread: first, owner: 'no_box' }, { ...set, scope: 'element', spread: first, owner: 'no_element' },
      { ...set, scope: 'spread', spread: '$none' }, { ...set, scope: 'cover' }, { ...set, scope: 'spread', spread: first, page: 'left' }, { ...set, scope: 'document', key: Object.keys(template.parameters)[0], spread: first }, { ...set, scope: 'box', spread: first },
      { op: 'move_spread', spread: 'no_such_spread', after: null }, { op: 'move_spread', spread: first, after: 'no_such_spread' }, { op: 'move_spread', spread: '$ref', after: null }, { op: 'move_spread', spread: first, after: '$ref' },
      { op: 'swap_content', from: { spread: first, box: 'hero' }, to: { spread: 'none', box: 'hero' } }, { op: 'swap_content', from: { spread: first, box: 'hero' }, to: { cover: true, box: 'hero' } }, { op: 'swap_content', from: { spread: first, box: 'herp' }, to: { spread: first, box: 'hero' } },
    ]) this.add('target', { apply: [op] });
    for (const operations of malformed(first)) this.add('malformed', { apply: operations });

    // How the characters of a text and the digits of a number are written.
    const free = (type: string) => Object.entries<Json>(template.parameters).find(([, p]) => p.type === type && p.maxLength === undefined && p.min === undefined && p.max === undefined)?.[0];
    const text = free('string'), number = free('number');
    if (text) for (const value of ['e\u0301', 'é', '\u0000\u001f\u007f', '😀 \u2028 \u00a0', 'tab\t"quote"\\', '</script>']) this.add('text', { apply: [{ op: 'set_parameter', scope: 'document', key: text, value }] });
    if (number) for (const value of [0.1, 0.30000000000000004, 1e21, 1e-7, 123456789.123456789, -0, 5e-324, 2 ** 53, 1.5e300]) this.add('number', { apply: [{ op: 'set_parameter', scope: 'document', key: number, value }] });

    for (const op of this.moves(start.project)) this.add('move_spread', { apply: [op] });
    for (const { op, refused } of this.switches(start, amounts.switches)) this.add(refused ? 'refused switch' : 'switch_layout', { apply: [op] }, 'undo');

    // Several batches of several commands, each made for the state the ones before led to, with Undo and Redo among them.
    const attempt = (session: Session, steps: Step[], operations: Op[]) => {
      if (!operations.length) return;
      steps.push({ apply: operations });
      try { session.apply(operations); } catch (error) { if (!(error instanceof ProjectCommandError)) throw error; }
    };
    const go = (session: Session, steps: Step[], direction: 'undo' | 'redo') => { steps.push(direction); session.step(direction); };
    const batch = (session: Session): Op[] => {
      const kind = next(), project = session.book.project;
      if (kind < .3) return some(this.parameters(project, 12), 1 + int(3));
      if (kind < .45) return some(this.moves(project), 1 + int(2));
      if (kind < .75) return some(this.switches(session.book, 12).filter(({ refused }) => !refused), 1).map(({ op }) => op);
      if (kind < .9) return [this.swaps(project), ...some(this.parameters(project, 6), 1)];
      return [pick(this.moves(project)), ...some(this.parameters(project, 6, true), 1)];   // likely refused as a whole
    };
    for (let n = 0; n < amounts.sequences; n++) {
      const session = this.open(), steps: Step[] = [];
      for (let i = 6 + int(8); i > 0; i--) { const r = next(); if (r < .65) attempt(session, steps, batch(session)); else go(session, steps, r < .88 ? 'undo' : 'redo'); }
      this.add('sequence', ...steps);
    }
    for (const pattern of ['u', 'ur', 'uuru', 'uuurrrru', 'uauruuu', 'uuuuuurrrrrrr']) {
      const session = this.open(), steps: Step[] = [];
      for (let i = 0; i < 4; i++) attempt(session, steps, batch(session));
      for (const move of pattern) if (move === 'a') attempt(session, steps, batch(session)); else go(session, steps, move === 'u' ? 'undo' : 'redo');
      this.add('undo and redo ' + pattern, ...steps);
    }
    for (let n = 0; n < amounts.swaps; n++) {
      const session = this.open(), steps: Step[] = [];
      for (let i = 0; i < 20; i++) if (i % 7 === 6) go(session, steps, 'undo'); else attempt(session, steps, [this.swaps(session.book.project)]);
      this.add('swap_content', ...steps);
    }
    for (let n = 0; n < amounts.drags; n++) {
      const session = this.open(), steps: Step[] = [];
      for (let i = 0; i < 20; i++) {
        if (i % 7 === 6) { go(session, steps, 'undo'); continue; }
        const drag = this.drag(session.book.project), step = { drag: drag!, random: n * 1000 + i * 40 };
        if (!drag) continue;
        steps.push(step);
        try { drop(session, step); } catch (error) { if (!(error instanceof ProjectCommandError)) throw error; }
      }
      this.add('drag_content', ...steps);
    }
  }
}

/** The body of `moveDrop` and `moveOntoSet` of src/App.tsx. The key of a new item is random there; here it counts up from
 * a number the case records. */
function drop(session: Session, { drag, random }: { drag: Op; random: number }) {
  const { from, to } = drag as { from: Address; to: Address & { set?: string } };
  let at = random;
  repeatable(() => (Math.imul(at++, 0x9e3779b1) >>> 16) & 255);
  return session.apply(undefined, (files) => {
    const { project, photoIndex } = clone(files) as { project: Json; photoIndex: Json }, sheet = (id: string) => project.spreads.find((spread: Json) => spread.id === id);
    const a = editableSpread(sheet(from.spread), from.page)!, b = from.spread === to.spread && from.page === to.page ? a : editableSpread(sheet(to.spread), to.page)!;
    const layouts = session.template.spreads, { full } = dragContent(a, from.box, b, to.set ? { set: to.set } : { box: to.box }, stateLayout(layouts, b.definition), layouts, sheet(to.spread));
    if (full) throw new ProjectCommandError('SET_FULL', '');
    keepSets(sheet(from.spread), from.page, a);
    if (b !== a) keepSets(sheet(to.spread), to.page, b);
    return { files: { project, photoIndex } } as unknown as ReturnType<typeof applyProjectCommands>;
  });
}

export function editCases(book: Book, amounts: Amounts): { text: string; report: Json } {
  const made = new EditCases(book);
  made.collect(amounts);
  // What a save of the untouched book writes; everything written is stored as a change of it.
  const start = loadFiles(book.project, book.photos), bases = { project: new LineBase(pretty(start.project)), photos: new LineBase(pretty(start.photoIndex)) };
  const outcomes: Record<string, number> = {}, count = (outcome: string) => { outcomes[outcome] = (outcomes[outcome] ?? 0) + 1; };
  const cases = made.cases.map(({ name, steps }) => {
    const session = made.open();
    return { name, steps: steps.map((step) => {
      const written = (files: { project?: string; photos?: string }) => ({ ...(files.project !== undefined ? { project: bases.project.delta(files.project) } : {}), ...(files.photos !== undefined ? { photos: bases.photos.delta(files.photos) } : {}) });
      if (typeof step === 'string') { count(step); return { do: step, ...written(session.step(step)) }; }
      const asked = 'drag' in step ? { do: [step.drag], random: step.random } : { do: step.apply };
      try {
        const { planned, written: files } = 'drag' in step ? drop(session, step) : session.apply(step.apply);
        count('applied');
        return { ...asked, ...('drag' in step ? {} : { changes: planned.changes, spreads: planned.affectedSpreads, ...(planned.affectedCover ? { cover: true } : {}), ...(planned.reflow ? { reflow: true } : {}), ...(planned.renumbered ? { renumbered: planned.renumbered } : {}) }), ...written(files) };
      } catch (error) {
        if (!(error instanceof ProjectCommandError)) throw error;
        count(error.code);
        return { ...asked, refused: error.code, ...(error.message ? { message: error.message } : {}), ...(error.operationIndex !== undefined ? { at: error.operationIndex } : {}) };
      }
    }) };
  });
  const text = byLine({ book: book.name, bookID, template: book.template, project: book.project, photos: book.photos, savedProject: bases.project.text === book.project ? null : bases.project.text, savedPhotos: bases.photos.text === book.photos ? null : bases.photos.text, cases }, ['cases']);
  return { text, report: { book: book.name, spreads: start.project.spreads.length, photos: Object.keys(start.photoIndex).length, cases: cases.length, steps: cases.reduce((n, c) => n + c.steps.length, 0), ...outcomes } };
}
