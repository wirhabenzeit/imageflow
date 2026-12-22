// What the cases of the commands for whole sheets share: `insert_page_pair`, `duplicate_spread`, `clear_page` and `swap_pages`.
import type { Project } from '../../../../../src/project';
import { ProjectCommandError } from '../../../../../src/project-commands';
import { History } from './cases';
import type { Cases } from './cases';
import type { Op } from './operations';
import type { Json } from '../shared';

/** What a batch has to begin with so that the book has facing pages: nothing, or another format. `undefined` if no format of
 * the template has them, so that nothing about a pair of pages can be done. */
export function toFacingPages({ book: { template } }: Cases): Op[] | undefined {
  const isFacing = (structure: Json) => structure.facingPages !== false;
  if (isFacing(template.format.structure)) return [];
  const format = Object.keys(template.formats).find((id) => isFacing(template.structures[id]));
  return format ? [{ op: 'select_format', format }] : undefined;
}

/** Why a command for pairs of pages is only refused on a book (`refusedHere`). */
export const noFacingPages = 'No format of the template has facing pages.';

/** Changes one spread without a command, for what the books here do not hold and a file may. */
export const editing = (id: string, change: (spread: Json) => void) => ({ record: {}, edit: ({ project }: { project: Project }) => change(project.spreads.find((spread) => spread.id === id)) });

/** A case of one batch that some books refuse, or have as it is. What follows it is left out there, as there would be nothing to undo. */
export function addTried(cases: Cases, name: string, operations: Op[], ...then: ('undo' | 'redo')[]) {
  const session = cases.open(), before = session.book;
  try { session.apply(operations); } catch (error) { if (!(error instanceof ProjectCommandError)) throw error; }
  if (session.book === before) then = [];
  cases.add(name, operations, ...then);
}

/** The spreads that no format asks to be single pages. */
export const inner = (project: Project): Json[] => project.spreads.slice(1, -1);

/** A history of one command, `make`, with others and Undo and Redo among it: a long one for the book that has all kinds of
 * spreads, a short one elsewhere. It starts with facing pages where there are any. */
export function mixedHistory(cases: Cases, make: (project: Project) => Op[]) {
  const { random, pick } = cases, length = cases.book.name === 'everything' ? 16 : 7, history = new History(cases.open());
  // Undo and Redo only where there is something to undo or redo.
  const go = (step: 'undo' | 'redo') => { const before = history.session.book; history[step](); if (history.session.book === before) history.steps.pop(); };
  history.apply(toFacingPages(cases) ?? []);
  for (let i = 0; i < length; i++) {
    const { project } = history.session.book, r = random.next();
    if (r < .45) history.apply(make(project));
    else if (r < .6) history.apply([random.pick([...pick.moves(project).slice(0, 10), ...pick.parameters(project, 6)])]);
    else go(r < .82 ? 'undo' : 'redo');
  }
  cases.addSteps('history', history.steps);
}
