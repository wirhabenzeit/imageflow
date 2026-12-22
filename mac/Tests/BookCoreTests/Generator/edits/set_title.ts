import { History } from './cases';
import type { MakeCases } from './cases';
import type { Op } from './operations';

export const set_title: MakeCases = (cases) => {
  const op = 'set_title', project = cases.open().book.project, [first, second] = project.spreads.map(({ id }) => id), title = (title: unknown): Op => ({ op, title });
  for (const operation of [{ op }, title(5), title(null), title(''), title(' \n\t'), title('\u00a0\ufeff\u3000'), title(['x']), { ...title('x'), extra: 1 }, { ...title(''), extra: 1 }]) cases.add('malformed', [operation]);
  // White space around a title goes, as JavaScript sees it: a byte order mark is some, a next line (U+0085) is none.
  for (const text of ['Another title', '  padded  ', '\ufeff\u2028 marks \u00a0', '\u0085next line\u0085', 'é', 'e\u0301', '"quoted" \\ </script> \u0001', '日本語 😀', 'x'.repeat(400), '2027']) cases.add('title', [title(text)], 'undo', 'redo');
  // The title it has, which changes nothing, also with white space around it.
  cases.add('same', [title(project.title)], 'undo');
  cases.add('same', [title(' ' + project.title + '\n')], 'undo');
  cases.add('there and back', [title('Another title'), title(project.title)], 'undo');
  cases.add('there and back', [title('Another title')], [title(project.title)], 'undo', 'undo', 'redo', 'redo', 'redo');
  // It is about every spread there is at that point of the batch.
  cases.add('with a removal', [{ op: 'remove_spread', spread: first }, title('One less')], 'undo');
  cases.add('with a removal', [title('One less'), { op: 'remove_spread', spread: second }], 'undo', 'redo');
  cases.add('refused later', [title('Never seen'), { op: 'remove_spread', spread: 'no_such_spread' }]);

  const { pick, random } = cases, history = new History(cases.open());
  for (let i = 0; i < 16; i++) {
    const r = random.next();
    if (r < .55) history.apply([title('Title ' + i), ...random.some(pick.parameters(history.session.book.project, 6), random.int(3))]); else if (r < .85) history.undo(); else history.redo();
  }
  cases.addSteps('history', history.steps);
};
