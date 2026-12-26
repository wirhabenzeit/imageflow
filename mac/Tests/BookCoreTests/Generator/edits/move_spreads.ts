// Moving a selection of spreads is no operation of the TypeScript rules: the editor orders the book with its own
// `spreadSelectionOrder`, which `move_spreads` follows.
import { ProjectCommandError, renumberedSpreads } from '../../../../../src/project-commands';
import { spreadSelectionOrder } from '../../../../../src/spread-order';
import type { Json } from '../shared';
import { History } from './cases';
import type { EditorCommand, MakeCases } from './cases';

/** The body of `moveSelected` of src/App.tsx. */
const move = (spreads: string[], to: 'up' | 'down' | 'start' | 'end'): EditorCommand => ({
  op: { op: 'move_spreads', spreads, to },
  carryOut({ project }: { project: Json }, template: Json) {
    const unknown = spreads.find((id) => !project.spreads.some((spread: Json) => spread.id === id));
    if (unknown) throw Object.assign(new ProjectCommandError('SPREAD_NOT_FOUND', 'Spread ' + unknown + ' does not exist.'), { operationIndex: 0 });
    const next = spreadSelectionOrder(project.spreads, spreads, to, template);
    if (next) project.spreads = next;
  },
  answer(before, after, template) {
    const was = before.project.spreads.map(({ id }) => id), now = after.project.spreads.map(({ id }) => id);
    const moved = now.filter((id, at) => spreads.includes(id) && was[at] !== id);
    if (was.join() === now.join()) return { changes: [], affectedSpreads: [], reflow: false };
    const chosen = was.filter((id) => spreads.includes(id));
    const renumbered = renumberedSpreads(before.project.spreads, template.format, after.project.spreads, template.format, template.spreads, new Set(moved));
    return { changes: ['Moved ' + (chosen.length === 1 ? 'spread ' + chosen[0] : chosen.length + ' spreads')], affectedSpreads: moved, reflow: moved.length > 0, ...(renumbered ? { renumbered } : {}) };
  },
});

export const move_spreads: MakeCases = (cases) => {
  const ids = cases.open().book.project.spreads.map(({ id }) => id), count = ids.length;
  if (!count) return;
  const chosen = [[0], [count - 1], [0, 1], [count - 2, count - 1], [0, count - 1], [1, 3], [2, 3, 5], [count - 3, count - 1], ids.map((_, at) => at)]
    .map((places) => [...new Set(places.filter((at) => at >= 0 && at < count))].sort((a, b) => a - b)).filter((places) => places.length);
  let step = 0;
  for (const places of chosen) {
    for (const to of ['up', 'down', 'start', 'end'] as const) {
      const history = new History(cases.open());
      // As the list has them selected, or in the order they were clicked.
      const selected = places.map((at) => ids[at]);
      history.command(move(step++ % 2 ? selected.reverse() : selected, to));
      history.undo();
      history.redo();
      cases.addSteps(to, history.steps);
    }
  }
  const history = new History(cases.open());
  history.command(move([ids[0], 'no_such_spread'], 'up'));
  cases.addSteps('refused', history.steps);
};
