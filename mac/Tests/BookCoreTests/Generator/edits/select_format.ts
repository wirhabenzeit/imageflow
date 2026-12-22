import { inFormat } from '../shared';
import { History } from './cases';
import type { MakeCases } from './cases';
import { initialContent, layoutsOf } from './inserts';
import type { Op } from './operations';

export const select_format: MakeCases = (cases) => {
  const op = 'select_format', { book: { template }, random } = cases, book = cases.open().book, formats = Object.keys(template.formats), ids = book.project.spreads.map(({ id }) => id);
  const select = (format: unknown): Op => ({ op, format });
  for (const operation of [{ op }, select(5), select(null), select(''), select('a b'), select('ö'), { ...select(formats[0]), extra: 1 }]) cases.add('malformed', [operation]);
  for (const format of ['no_such_format', 'toString', 'constructor', '__proto__', formats[0] + 'x']) cases.add('refused', [select(format)]);

  // Each of them, also the one the book has: it is written down then, if it was the default before.
  for (const format of formats) cases.add('format', [select(format)], 'undo', 'redo', [select(format)], 'undo');
  cases.add('one after the other', ...formats.map((format) => [select(format)]), ...formats.map(() => 'undo' as const), ...formats.map(() => 'redo' as const));
  cases.add('all in one batch', formats.map(select), 'undo', 'redo');
  cases.add('refused later', [select(formats.at(-1)), { op: 'move_spread', spread: ids[0], after: 'no_such_spread' }]);

  // What follows in the batch and after it is judged by the new format: the cover it offers, its ends and its spans.
  for (const format of formats) {
    const chosen = inFormat(template, format), { all, fitting } = layoutsOf(chosen), covers = Object.keys(template.coverLayouts ?? {});
    for (const definition of covers) cases.add('cover layout', [select(format), { op: 'switch_layout', cover: true, definition }], 'undo', 'redo');
    for (const [key, { default: value }] of Object.entries<{ default: unknown }>(template.coverLayouts?.[covers[0]]?.parameters ?? {}).slice(0, 2)) {
      cases.add('cover parameter', [{ op: 'set_parameter', scope: 'cover', key, value }, select(format), { op: 'set_parameter', scope: 'cover', key, value }], 'undo');
      cases.add('cover parameter', [select(format)], [{ op: 'set_parameter', scope: 'cover', key, value }], 'undo', 'undo', 'redo', 'redo');
    }
    for (const layout of random.some(all, 2)) for (const after of [undefined, null, ids[0]]) cases.add('insert', [select(format), { op: 'insert_spread', definition: layout.id, ...(after === undefined ? {} : { after }) }], 'undo', 'redo');
    if (fitting.length) cases.add('insert and back', [select(format)], [{ op: 'insert_spread', definition: fitting[0].id, after: ids[0], ...initialContent(random, fitting[0], book, .5) }], 'undo', 'undo', 'redo', 'redo');
    cases.add('move', [select(format), { op: 'move_spread', spread: ids[1], after: null }], 'undo');
    cases.add('move', [select(format), { op: 'move_spread', spread: ids[1], after: ids.at(-2) }], 'undo');
    cases.add('removal', [select(format), { op: 'remove_spread', spread: ids[0] }], 'undo', 'redo');
  }
  for (let n = 0; n < 3; n++) {
    const history = new History(cases.open());
    for (let i = 0; i < 14; i++) {
      const project = history.session.book.project, r = random.next();
      if (r < .3) history.apply([select(random.pick(formats)), ...random.some(cases.pick.parameters(project, 6), random.int(2))]);
      else if (r < .6) history.apply([random.pick([...cases.pick.moves(project).slice(0, 10), ...cases.pick.parameters(project, 6)])]);
      else if (r < .85) history.undo(); else history.redo();
    }
    cases.addSteps('history', history.steps);
  }
};
