import type { MakeCases } from './cases';
import { applying } from './boxes';
import { keptIn, malformedItems, refusedItems } from './kept';

export const discard_kept: MakeCases = (cases) => {
  const op = 'discard_kept';
  if (cases.book.name === 'starter') for (const fields of malformedItems) cases.add('malformed', [{ op, ...fields }]);
  for (const { name, step, address, item } of keptIn(cases)) cases.addSteps(name, [step, applying({ op, ...address, item }), 'undo', 'redo', applying({ op, ...address, item })]);
  refusedItems(cases, op);
};
