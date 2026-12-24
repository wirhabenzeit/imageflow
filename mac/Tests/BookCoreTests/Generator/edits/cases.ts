// What a file of cases is made with, and how its cases are run on the TypeScript rules and written down.
import type { ProjectFiles } from '../../../../../src/project';
import { applyProjectCommands } from '../../../../../src/project-commands';
import { bookID, isRefusal, Session } from '../session';
import type { Recording, Written } from '../session';
import { byLine, clone, LineBase, loadFiles, pretty, Random, repeatable, seedOf } from '../shared';
import type { Book, Fixture, Json } from '../shared';
import { Operations } from './operations';
import type { Op } from './operations';

/** What the app knows of the photos' originals, by photo ID (`photo` in the options of `applyProjectCommands`). */
export type Originals = Record<string, { width: number; height: number; caption?: string }>;
/** A Swift command that is no operation of the TypeScript rules: the operation as Swift gets it, what the editor does
 * instead, and the answer Swift gives. `carryOut` changes the files it is handed, which are a copy, and does the same each
 * time; it refuses with a `ProjectCommandError`, whose message is compared unless it is empty. It is one step and one batch. */
/** `changesSources`: Undo and Redo of it change which sources are listed, as `removedSources` of a batch says. Not `undoable`: it is no step of Undo. */
export type EditorCommand = { op: Op; changesSources?: true; undoable?: false; carryOut: (files: ProjectFiles, template: Json) => void; answer: (before: ProjectFiles, after: ProjectFiles, template: Json) => Answer };
/** `random` is where the bytes for new IDs and item keys count up from. `record`: the app changes the book without a command,
 * by `edit`, which has to do the same each time. */
export type Step = { apply: unknown; random: number; originals?: Originals } | { command: EditorCommand; random: number } | { record: Recording; edit: (files: ProjectFiles) => void } | 'undo' | 'redo';
type Case = { name: string; steps: Step[] };
/** How many cases to make of what is picked at random. */
export type Amounts = { parameters: number; refused: number; switches: number; sequences: number; swaps: number; drags: number };
export type MakeCases = (cases: Cases, amounts: Amounts) => void;

export class Cases {
  readonly all: Case[] = [];
  /** Why the command is refused in all cases, for a book whose template leaves it nothing to do. The Swift tests otherwise
   * demand that each command is carried out on every book. */
  refusedHere?: string;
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
    try { run(this.session, step); } catch (error) { if (!isRefusal(error)) throw error; }
  }
  apply(operations: Op[], originals?: Originals) { if (operations.length) this.go({ apply: operations, random: this.steps.length * 40, ...(originals ? { originals } : {}) }); }
  command(command: EditorCommand | undefined) { if (command) this.go({ command, random: this.steps.length * 40 }); }
  record(record: Recording, edit: (files: ProjectFiles) => void) { this.go({ record, edit }); }
  undo() { this.go('undo'); }
  redo() { this.go('redo'); }
}

export type Answer = { changes: string[]; unchanged?: string[]; references?: Record<string, string>; affectedSpreads: string[]; affectedCover?: true; reflow: boolean; renumbered?: string };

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
  if ('command' in step) {
    const { carryOut, answer, changesSources, undoable } = step.command, before = session.book, { template } = session;
    if (undoable === false) {
      const files = clone({ project: before.project, photoIndex: before.photoIndex });
      carryOut(files, template);
      const written = session.record(files, { undoable });
      return { answer: answer(before, session.book, template), written };
    }
    const { written } = session.apply(undefined, (book) => {
      const files = clone({ project: book.project, photoIndex: book.photoIndex });
      carryOut(files, template);
      return { files, removedSources: changesSources } as ReturnType<typeof applyProjectCommands>;
    });
    return { answer: answer(before, session.book, template), written };
  }
  const { originals } = step;
  const { planned, written } = session.apply(step.apply, originals && ((files) => applyProjectCommands(files, session.template, step.apply, { photo: (id) => Object.hasOwn(originals, id) ? originals[id] : undefined })));
  return { answer: planned, written };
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
        const asked = 'command' in step ? { do: [step.command.op] } : { do: step.apply, ...(step.originals ? { originals: step.originals } : {}) };
        try {
          const { answer, written } = run(session, step), { changes: messages, unchanged, references, affectedSpreads, affectedCover, reflow, renumbered } = answer!;
          count('applied');
          return { ...asked, ...(drew() ? { random: step.random } : {}), changes: messages, ...(unchanged ? { unchanged } : {}), ...(Object.keys(references ?? {}).length ? { references } : {}), spreads: affectedSpreads, ...(affectedCover ? { cover: true } : {}), ...(reflow ? { reflow: true } : {}), ...(renumbered ? { renumbered } : {}), ...changes(written) };
        } catch (error) {
          if (!isRefusal(error)) throw error;
          count(error.code);
          return { ...asked, ...(drew() ? { random: step.random } : {}), refused: error.code, ...(error.message ? { message: error.message } : {}), ...(error.operationIndex !== undefined ? { at: error.operationIndex } : {}) };
        }
      }) };
    });
    return { name: file, text: byLine({ ...(cases.refusedHere ? { refusedHere: cases.refusedHere } : {}), cases: items }, ['cases']), report: { cases: items.length, steps: items.reduce((n, one) => n + one.steps.length, 0), ...outcomes } };
  });
  return [{ name: 'book', text: common, report: { spreads: start.project.spreads.length, photos: Object.keys(start.photoIndex).length } }, ...made];
}
