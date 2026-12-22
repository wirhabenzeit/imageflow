import type { MakeCases } from './cases';
import { dropIdleSteps, history, ofEachKind, targets } from './lists';
import type { Op } from './operations';

export const reset_parameter: MakeCases = (cases) => {
  const { book, random } = cases, project = cases.open().book.project, first = project.spreads[0].id, op = 'reset_parameter', one = { op, scope: 'document', key: 'k' }, all = targets(project, book.template);
  if (book.name === 'lists') for (const operation of [{ op }, { ...one, scope: 'wat' }, { ...one, key: 'constructor' }, { ...one, key: 5 }, { ...one, value: 1 }, { ...one, spread: first }, { ...one, scope: 'cover', page: 'left' }, { ...one, scope: 'box', spread: first }]) cases.add('malformed', [operation]);
  // Nothing is saved there: fine for a parameter there is, refused for any other.
  for (const operation of [one, { ...one, scope: 'spread', spread: 'no_such_spread' }, { ...one, scope: 'spread', spread: first }, { ...one, scope: 'box', spread: first, owner: 'no_box' }, { ...one, scope: 'element', spread: first, owner: 'no_element' }, { ...one, scope: 'cover' },
    { ...one, scope: 'spread', spread: '$none' }, { ...one, scope: 'spread', spread: first, page: 'left' }]) cases.add('target', [operation]);
  for (const spread of project.spreads.filter(({ split }) => split).slice(0, 2)) {
    cases.add('shown as pages', [{ ...one, scope: 'spread', spread: spread.id, key: 'plain' }]);
    for (const page of ['left', 'right'] as const) if (!spread.pages?.[page]) cases.add('blank page', [{ ...one, scope: 'spread', spread: spread.id, page }]);
  }
  const pairs = (kind: 'saved' | 'params') => all.flatMap((target) => Object.keys(target[kind]).map((key) => ({ at: { ...target.at, key }, key, param: target.params[key], isSaved: Object.hasOwn(target.saved, key) })));
  for (const { at } of ofEachKind(random, pairs('params').filter(({ isSaved }) => !isSaved))) cases.add('nothing saved', [{ op, ...at }], 'undo');

  // What is saved, declared or not, in every kind of place.
  const saved = pairs('saved');
  for (const { at } of [...ofEachKind(random, saved), ...random.some(saved, book.name === 'lists' ? 4 : 0)]) cases.add('saved', [{ op, ...at }], 'undo', 'redo');
  if (book.name === 'lists') for (const { at } of saved.filter(({ param, at }) => !param || String(at.spread).startsWith('broken'))) cases.add('no longer allowed', [{ op, ...at }], 'undo');
  // Set before, in the same batch or in one of its own. A box then keeps an entry without values, an element none.
  for (const { at, param } of ofEachKind(random, pairs('params').filter(({ isSaved }) => !isSaved)).slice(0, book.name === 'lists' ? 7 : 2)) {
    const set: Op = { op: 'set_parameter', ...at, value: param.default };
    cases.add('set before', [set, { op, ...at }], 'undo');
    if (at.scope !== 'spread') cases.add('set before', [set], [{ op, ...at }], [{ op, ...at }], 'undo', 'undo', 'redo', 'redo');
  }
  if (saved.length) {
    const { at } = random.pick(saved);
    cases.add('twice', [{ op, ...at }, { op, ...at }], 'undo');
    cases.add('refused later', [{ op, ...at }, one], 'undo');
  }
  // It is for every spread there is at that point of the batch.
  const [key, param] = Object.entries(book.template.parameters as Record<string, { default: unknown }>)[0] ?? [];
  if (key) cases.add('with a removal', [{ op: 'set_parameter', scope: 'document', key, value: param!.default }], [{ op: 'remove_spread', spread: project.spreads[1].id }, { op, scope: 'document', key }], 'undo', 'redo');
  history(cases, [op]);
  dropIdleSteps(cases);
};
