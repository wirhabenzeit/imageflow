// What the editor does on a drop is no operation of the TypeScript rules; here it is the batch `drag_content`, carried
// out by the editor's own `dragContent`.
import { dragContent, stateLayout, swapContent } from '../../../../../src/layouts';
import { editableSpread, keepSets } from '../../../../../src/page-editor';
import { itemSet } from '../../../../../src/photo-sets';
import { scopeState } from '../../../../../src/project';
import type { ProjectFiles } from '../../../../../src/project';
import { applyProjectCommands, ProjectCommandError } from '../../../../../src/project-commands';
import type { Json } from '../shared';
import { History } from './cases';
import type { Answer, EditorCommand, MakeCases } from './cases';
import type { Drag } from './operations';

/** The body of `moveDrop` and `moveOntoSet` of src/App.tsx. */
const drop = ({ from, to }: Drag): EditorCommand => ({
  op: { op: 'drag_content', from, to },
  carryOut({ project }: { project: Json }, { spreads: layouts }) {
    const sheet = (id: string) => project.spreads.find((spread: Json) => spread.id === id);
    const a = editableSpread(sheet(from.spread), from.page)!, b = from.spread === to.spread && from.page === to.page ? a : editableSpread(sheet(to.spread), to.page)!;
    if (a.boxes[from.box].text) swapContent(a, from.box, b, to.box!);
    else {
      const { full } = dragContent(a, from.box, b, to.set ? { set: to.set } : { box: to.box! }, stateLayout(layouts, b.definition), layouts, sheet(to.spread));
      if (full) throw new ProjectCommandError('SET_FULL', '');
      keepSets(sheet(from.spread), from.page, a);
      if (b !== a) keepSets(sheet(to.spread), to.page, b);
    }
  },
  answer: (before, after, template) => dropAnswer(before, after, template, { from, to }),
});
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

export const drag_content: MakeCases = (cases, amounts) => {
  for (let n = 0; n < amounts.drags; n++) {
    const history = new History(cases.open());
    for (let i = 0; i < 20; i++) {
      if (i % 7 === 6) { history.undo(); continue; }
      const drag = cases.pick.drag(history.session.book);
      history.command(drag && drop(drag));
    }
    cases.addSteps('drags', history.steps);
  }
};
