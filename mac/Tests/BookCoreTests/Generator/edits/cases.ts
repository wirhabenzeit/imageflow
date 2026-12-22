// What a file of cases is made with, and how its cases are run on the TypeScript rules and written down.
import { dragContent, stateLayout, swapContent } from '../../../../../src/layouts';
import { editableSpread, keepSets } from '../../../../../src/page-editor';
import { itemSet } from '../../../../../src/photo-sets';
import { scopeState } from '../../../../../src/project';
import type { ProjectFiles } from '../../../../../src/project';
import { applyProjectCommands, ProjectCommandError } from '../../../../../src/project-commands';
import { bookID, Session } from '../session';
import type { Recording, Written } from '../session';
import { byLine, clone, LineBase, loadFiles, pretty, Random, repeatable, seedOf } from '../shared';
import type { Book, Fixture, Json } from '../shared';
import { Operations } from './operations';
import type { Drag, Op } from './operations';

/** `random` is where the bytes for new IDs and item keys count up from. `record`: the app changes the book without a command,
 * by `edit`, which has to do the same each time. */
export type Step = { apply: unknown; random: number } | { drag: Drag; random: number } | { record: Recording; edit: (files: ProjectFiles) => void } | 'undo' | 'redo';
type Case = { name: string; steps: Step[] };
/** How many cases to make of what is picked at random. */
export type Amounts = { parameters: number; refused: number; switches: number; sequences: number; swaps: number; drags: number };
export type MakeCases = (cases: Cases, amounts: Amounts) => void;

export class Cases {
  readonly all: Case[] = [];
  private readonly counts = new Map<string, number>();
  readonly random: Random;
  readonly pick: Operations;
  /** Every file has a random sequence of its own, so what is added to one leaves the others as they are. */
  constructor(readonly book: Book, file: string) {
    this.random = new Random(seedOf(file));
    this.pick = new Operations(book.template, this.random);
  }
  open = () => new Session(this.book.project, this.book.photos, this.book.template);

  /** One case: batches, each a list of operations, with 'undo' and 'redo' among them. */
  add(name: string, ...steps: (unknown[] | 'undo' | 'redo')[]) { this.addSteps(name, steps.map((step, n) => step === 'undo' || step === 'redo' ? step : { apply: step, random: n * 40 })); }
  /** A batch that may be no list. */
  addRaw(name: string, operations: unknown) { this.addSteps(name, [{ apply: operations, random: 0 }]); }
  addSteps(name: string, steps: Step[]) {
    const number = (this.counts.get(name) ?? 0) + 1;
    this.counts.set(name, number);
    this.all.push({ name: name + ' ' + number, steps });
  }
}

/** A history that is made up step by step, each for the state the ones before led to. */
export class History {
  readonly steps: Step[] = [];
  constructor(readonly session: Session) {}
  private go(step: Step) {
    this.steps.push(step);
    try { run(this.session, step); } catch (error) { if (!(error instanceof ProjectCommandError)) throw error; }
  }
  apply(operations: Op[]) { if (operations.length) this.go({ apply: operations, random: this.steps.length * 40 }); }
  drag(drag: Drag | undefined) { if (drag) this.go({ drag, random: this.steps.length * 40 }); }
  record(record: Recording, edit: (files: ProjectFiles) => void) { this.go({ record, edit }); }
  undo() { this.go('undo'); }
  redo() { this.go('redo'); }
}

type Answer = { changes: string[]; unchanged?: string[]; references?: Record<string, string>; affectedSpreads: string[]; affectedCover?: true; reflow: boolean; renumbered?: string };

/** The bytes for new keys count up from `start`. `drew` says whether any were taken since, by a batch that was refused as well. */
let drew = () => false;
function countBytes(start: number) {
  let at = start;
  repeatable(() => (Math.imul(at++, 0x9e3779b1) >>> 16) & 255);
  drew = () => at > start;
}
export function run(session: Session, step: Step): { answer?: Answer; written: Written } {
  if (typeof step === 'string') return { written: session.step(step) };
  if ('record' in step) { const files = clone({ project: session.book.project, photoIndex: session.book.photoIndex }); step.edit(files); return { written: session.record(files, step.record) }; }
  countBytes(step.random);
  if ('drag' in step) return drop(session, step.drag);
  const { planned, written } = session.apply(step.apply);
  return { answer: planned, written };
}

/** The body of `moveDrop` and `moveOntoSet` of src/App.tsx. */
function drop(session: Session, { from, to }: Drag): { answer: Answer; written: Written } {
  const before = session.book, layouts = session.template.spreads;
  const { written } = session.apply(undefined, (files) => {
    const { project, photoIndex } = clone(files) as { project: Json; photoIndex: Json }, sheet = (id: string) => project.spreads.find((spread: Json) => spread.id === id);
    const a = editableSpread(sheet(from.spread), from.page)!, b = from.spread === to.spread && from.page === to.page ? a : editableSpread(sheet(to.spread), to.page)!;
    if (a.boxes[from.box].text) swapContent(a, from.box, b, to.box!);
    else {
      const { full } = dragContent(a, from.box, b, to.set ? { set: to.set } : { box: to.box! }, stateLayout(layouts, b.definition), layouts, sheet(to.spread));
      if (full) throw new ProjectCommandError('SET_FULL', '');
      keepSets(sheet(from.spread), from.page, a);
      if (b !== a) keepSets(sheet(to.spread), to.page, b);
    }
    return { files: { project, photoIndex } } as unknown as ReturnType<typeof applyProjectCommands>;
  });
  return { answer: dropAnswer(before, session.book, session.template, { from, to }), written };
}
/** The keys of a box come in another order until the book is saved. */
const inOrder = (value: unknown) => JSON.stringify(value, (_, inner) => inner && typeof inner === 'object' && !Array.isArray(inner) ? Object.fromEntries(Object.entries(inner).sort(([a], [b]) => a < b ? -1 : 1)) : inner);
/** The editor's drop has no answer of its own. A drop that swaps gets that of `swap_content`, which has to give the same
 * book; for the two others the words are the Swift command's and the facts those of the book. */
function dropAnswer(before: ProjectFiles, after: ProjectFiles, template: Json, { from, to }: Drag): Answer {
  const state = ({ spread, page }: { spread: string; page?: 'left' | 'right' }) => scopeState(before.project.spreads.find(({ id }) => id === spread)!, page)!;
  const [a, b] = [state(from), state(to)], fromSet = itemSet(a, from.box), toSet = to.set ?? itemSet(b, to.box!), item = from.box;
  const spreads = JSON.stringify(before.project.spreads), differ = after.project.spreads.filter((spread, n) => JSON.stringify(spread) !== JSON.stringify(before.project.spreads[n])).map(({ id }) => id);
  if (to.box !== undefined && (toSet === undefined || fromSet !== undefined)) {
    const swap = applyProjectCommands(before, template, [{ op: 'swap_content', from, to }]);
    if (inOrder(swap.files.project.spreads) !== inOrder(after.project.spreads)) throw new Error('A drop and swap_content differ: ' + JSON.stringify({ from, to }));
    return swap;
  }
  if (JSON.stringify(after.project.spreads) === spreads) return { changes: [], affectedSpreads: [], reflow: false };
  const isOwnSet = a === b && fromSet === toSet;
  return { changes: [isOwnSet ? 'Moved item ' + item + ' to the end of photo set ' + toSet : 'Moved photo ' + a.boxes[item].photo + ' to photo set ' + toSet], affectedSpreads: differ, reflow: false };
}

/** The book all files of cases start from, and the files. */
export function editFixtures(book: Book, amounts: Amounts, files: Record<string, MakeCases>): Fixture[] {
  // What a save of the untouched book writes; everything written is stored as a change of it.
  const start = loadFiles(book.project, book.photos), bases = { project: new LineBase(pretty(start.project)), photos: new LineBase(pretty(start.photoIndex)) };
  const common = byLine({ book: book.name, bookID, template: book.template, project: book.project, photos: book.photos, savedProject: bases.project.text === book.project ? null : bases.project.text, savedPhotos: bases.photos.text === book.photos ? null : bases.photos.text }, []);
  const made = Object.entries(files).map(([file, make]) => {
    const cases = new Cases(book, file), outcomes: Record<string, number> = {}, count = (outcome: string) => { outcomes[outcome] = (outcomes[outcome] ?? 0) + 1; };
    make(cases, amounts);
    const changes = (written: Written) => ({ ...(written.project !== undefined ? { project: bases.project.delta(written.project) } : {}), ...(written.photos !== undefined ? { photos: bases.photos.delta(written.photos) } : {}) });
    const items = cases.all.map(({ name, steps }) => {
      const session = cases.open();
      return { name, steps: steps.map((step) => {
        if (typeof step === 'string') { count(step); return { do: step, ...changes(run(session, step).written) }; }
        if ('record' in step) {
          count('recorded');
          const { changesSources, undoable } = step.record;
          return { do: 'record', ...(changesSources ? { changesSources } : {}), ...(undoable === false ? { undoable } : {}), ...changes(run(session, step).written) };
        }
        const asked = { do: 'drag' in step ? [{ op: 'drag_content', ...step.drag }] : step.apply };
        try {
          const { answer, written } = run(session, step), { changes: messages, unchanged, references, affectedSpreads, affectedCover, reflow, renumbered } = answer!;
          count('applied');
          return { ...asked, ...(drew() ? { random: step.random } : {}), changes: messages, ...(unchanged ? { unchanged } : {}), ...(Object.keys(references ?? {}).length ? { references } : {}), spreads: affectedSpreads, ...(affectedCover ? { cover: true } : {}), ...(reflow ? { reflow: true } : {}), ...(renumbered ? { renumbered } : {}), ...changes(written) };
        } catch (error) {
          if (!(error instanceof ProjectCommandError)) throw error;
          count(error.code);
          return { ...asked, ...(drew() ? { random: step.random } : {}), refused: error.code, ...(error.message ? { message: error.message } : {}), ...(error.operationIndex !== undefined ? { at: error.operationIndex } : {}) };
        }
      }) };
    });
    return { name: file, text: byLine({ cases: items }, ['cases']), report: { cases: items.length, steps: items.reduce((n, one) => n + one.steps.length, 0), ...outcomes } };
  });
  return [{ name: 'book', text: common, report: { spreads: start.project.spreads.length, photos: Object.keys(start.photoIndex).length } }, ...made];
}
