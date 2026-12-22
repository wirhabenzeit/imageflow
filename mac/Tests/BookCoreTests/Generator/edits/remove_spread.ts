import { History } from './cases';
import type { MakeCases } from './cases';
import { layoutsOf } from './inserts';
import type { Op } from './operations';

export const remove_spread: MakeCases = (cases) => {
  const op = 'remove_spread', { random } = cases, ids = cases.open().book.project.spreads.map(({ id }) => id), definition = layoutsOf(cases.book.template).fitting[0].id;
  const remove = (spread: unknown): Op => ({ op, spread }), insert = (more: Op): Op => ({ op: 'insert_spread', definition, ...more });
  for (const operation of [{ op }, remove(5), remove(null), remove(''), remove('a b'), remove('$'), remove('$a b'), { ...remove(ids[0]), extra: 1 }]) cases.add('malformed', [operation]);
  for (const spread of ['no_such_spread', '$none', '$constructor', 'cover', 'toString']) cases.add('refused', [remove(spread)]);
  cases.add('refused', [remove(ids[1]), remove(ids[1])]);

  // Each, the pages at the ends too, which nothing keeps from being removed.
  for (const id of ids) cases.add('spread', [remove(id)], 'undo', 'redo');
  cases.add('several', [remove(ids[1]), remove(ids[2])], 'undo', 'redo');
  cases.add('several', [remove(ids[2]), remove(ids[1])], 'undo', 'redo');
  cases.add('several', [remove(ids[2]), remove(ids[0]), remove(ids.at(-1))], 'undo');
  cases.add('all', ids.map(remove), 'undo', 'redo');
  cases.add('all but one', ids.slice(1).map(remove), [remove(ids[0])], 'undo', 'undo', 'redo', 'redo');

  // Together with what else changes the order: a removed spread is named where it was, one the batch made comes last.
  const after = ids[0];
  cases.add('made and removed', [insert({ after, ref: 'a' }), remove('$a')], 'undo');
  cases.add('made and removed', [insert({ after, ref: 'a' }), remove('$a'), { op: 'move_spread', spread: '$a', after: null }]);
  cases.add('made and removed', [insert({ after, ref: 'a' }), insert({ after, ref: 'b' }), remove('$b'), remove(ids[2]), remove('$a')], 'undo', 'redo');
  cases.add('moved and removed', [{ op: 'move_spread', spread: ids[1], after: ids[2] }, remove(ids[1])], 'undo');
  cases.add('moved and removed', [{ op: 'move_spread', spread: ids[3], after: ids[0] }, remove(ids[2]), remove(ids[1])], 'undo', 'redo');
  cases.add('changed and removed', [...random.some(cases.pick.parameters(cases.open().book.project, 8), 2), remove(ids[1])], 'undo', 'redo');
  cases.add('replaced', [remove(ids[1]), insert({ after, ref: 'a' }), { op: 'move_spread', spread: ids[2], after: '$a' }], 'undo', 'redo');

  for (let n = 0; n < 2; n++) {
    const history = new History(cases.open());
    for (let i = 0; i < 16; i++) {
      const { project } = history.session.book, r = random.next();
      if (r < .4 && project.spreads.length > 1) history.apply(random.some(project.spreads, 1 + random.int(2)).map(({ id }) => remove(id)));
      else if (r < .6) history.apply([random.pick([...cases.pick.moves(project).slice(0, 10), ...cases.pick.parameters(project, 6), insert({})])]);
      else if (r < .85) history.undo(); else history.redo();
    }
    cases.addSteps('history', history.steps);
  }
};
