// Several batches of several commands with Undo and Redo among them. A new command needs no part in these: a history of
// its own goes into its own file.
import { History } from './cases';
import type { MakeCases } from './cases';
import type { Op } from './operations';

export const histories: MakeCases = (cases, amounts) => {
  const { pick: make, random: { some, next, int, pick } } = cases;
  const batch = ({ session: { book } }: History): Op[] => {
    const kind = next(), project = book.project;
    if (kind < .3) return some(make.parameters(project, 12), 1 + int(3));
    if (kind < .45) return some(make.moves(project), 1 + int(2));
    if (kind < .75) return some(make.switches(book, 12).filter(({ refused }) => !refused), 1).map(({ op }) => op);
    if (kind < .9) return [make.swap(project), ...some(make.parameters(project, 6), 1)];
    return [pick(make.moves(project)), ...some(make.parameters(project, 6, true), 1)];   // likely refused as a whole
  };
  for (let n = 0; n < amounts.sequences; n++) {
    const history = new History(cases.open());
    for (let i = 6 + int(8); i > 0; i--) { const r = next(); if (r < .65) history.apply(batch(history)); else if (r < .88) history.undo(); else history.redo(); }
    cases.addSteps('sequence', history.steps);
  }
  for (const pattern of ['u', 'ur', 'uuru', 'uuurrrru', 'uauruuu', 'uuuuuurrrrrrr']) {
    const history = new History(cases.open());
    for (let i = 0; i < 4; i++) history.apply(batch(history));
    for (const move of pattern) if (move === 'a') history.apply(batch(history)); else if (move === 'u') history.undo(); else history.redo();
    cases.addSteps('undo and redo ' + pattern, history.steps);
  }
};
