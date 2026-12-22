import type { MakeCases } from './cases';
import type { Json } from '../shared';
import { refusedValues, validValues } from './values';

export const set_parameter: MakeCases = (cases, amounts) => {
  const { book, random } = cases, template = book.template, project = cases.open().book.project, first = project.spreads[0].id, parameters = Object.entries<Json>(template.parameters);
  const op = 'set_parameter', set = { op, key: 'k', value: 1 }, one = { ...set, scope: 'document' };
  for (const operation of [{ op }, { op, scope: 'document', key: 'k' }, { ...one, value: null }, { ...one, scope: 'wat' }, { ...one, key: 5 }, { ...one, key: '' }, { ...one, key: 'constructor' }, { ...one, key: 'a'.repeat(257) }, { ...one, key: 'ö' },
    { ...one, spread: 'a' }, { ...set, scope: 'spread' }, { ...one, value: [1] }, { ...one, value: { a: 1 } }, { ...set, scope: 'cover', page: 'left' }, { ...set, scope: 'box', cover: true, owner: 'hero', spread: 'a' }]) cases.add('malformed', [operation]);
  for (const operation of [
    one, { ...set, scope: 'spread', spread: 'no_such_spread' }, { ...set, scope: 'spread', spread: first }, { ...set, scope: 'box', spread: first, owner: 'no_box' }, { ...set, scope: 'element', spread: first, owner: 'no_element' },
    { ...set, scope: 'spread', spread: '$none' }, { ...set, scope: 'cover' }, { ...set, scope: 'box', cover: true, owner: 'hero' }, { ...set, scope: 'spread', spread: first, page: 'left' }, { ...one, key: parameters[0]?.[0] ?? 'k', spread: first }, { ...set, scope: 'box', spread: first },
  ]) cases.add('target', [operation]);
  // A spread shown as pages without its page, and a page that is blank.
  for (const spread of project.spreads.filter(({ split }) => split).slice(0, 1)) for (const scope of ['spread', 'box']) cases.add('shown as pages', [{ ...set, scope, spread: spread.id, ...(scope === 'box' ? { owner: 'hero' } : {}) }]);
  for (const spread of project.spreads) for (const page of ['left', 'right'] as const) if (spread.split && !spread.pages?.[page]) cases.add('blank page', [{ ...set, scope: 'spread', spread: spread.id, page }]);

  for (const operation of cases.pick.parameters(project, 40).slice(0, amounts.parameters)) cases.add('value', [operation]);
  for (const operation of cases.pick.parameters(project, 40, true).slice(0, amounts.refused)) cases.add('refused value', [operation]);
  // Every kind of parameter with everything it takes and refuses.
  if (book.name === 'everything') for (const [key, param] of parameters) {
    const taken = Array.from({ length: 8 }, () => validValues(random, param, undefined, project)).flat(), values = [...taken, ...refusedValues(param)].map((value) => JSON.stringify(value));
    cases.add('values of ' + key, ...[...new Set(values)].map((value) => [{ op, scope: 'document', key, value: JSON.parse(value) }]));
  }
  // Keys of an item that are names in JavaScript: zod leaves out the first, whatever it holds.
  const list = parameters.find(([, param]) => param.type === 'list')?.[0];
  if (list) for (const item of ['{"id":"a","__proto__":1}', '{"__proto__":{"b":[2]},"id":"a"}', '{"id":"a","constructor":1}', '{"__proto__":"a"}']) cases.add('item', [{ op, scope: 'document', key: list, value: [JSON.parse(item)] }], 'undo');

  // How the characters of a text and the digits of a number are written.
  const free = (type: string) => parameters.find(([, p]) => p.type === type && p.maxLength === undefined && p.min === undefined && p.max === undefined)?.[0];
  const text = free('string'), number = free('number');
  if (text) for (const value of ['e\u0301', 'é', '\u0000\u001f\u007f', '😀 \u2028 \u00a0', 'tab\t"quote"\\', '</script>']) cases.add('text', [{ op, scope: 'document', key: text, value }]);
  if (number) for (const value of [0.1, 0.30000000000000004, 1e21, 1e-7, 123456789.123456789, -0, 5e-324, 2 ** 53, 1.5e300]) cases.add('number', [{ op, scope: 'document', key: number, value }]);
};
