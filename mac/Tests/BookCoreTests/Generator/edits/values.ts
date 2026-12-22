// Values for parameters: what a declaration takes, and what it refuses.
import type { Project } from '../../../../../src/project';
import { Random } from '../shared';
import type { Json } from '../shared';

const words = ['Along the coast', 'Torre', 'Næss', 'Ünïcödé ✓', 'a "quoted" word', 'back\\slash', 'line\nbreak', 'tab\there', 'emoji 😀', '', ' padded ', 'é', 'e\u0301', '<b>&amp;</b>', '**bold** and *[a link](x)*', 'x'.repeat(300), '2027', '0.1'];
export function validValues({ pick, shuffle, next }: Random, param: Json, current: unknown, project: Project): unknown[] {
  const options: unknown[] = [];
  switch (param.type) {
    case 'boolean': options.push(!current, current !== true); break;
    case 'string': options.push(...shuffle(words).filter((w) => param.maxLength === undefined || w.length <= param.maxLength)); break;
    case 'integer': { const lo = param.min ?? 0, hi = Math.min(param.max ?? lo + 50, lo + 50); options.push(lo, hi, Math.floor(lo + next() * (hi - lo + 1)), 3); break; }
    case 'number': { const lo = param.min ?? 0, hi = param.max ?? lo + 10; options.push(lo, hi, lo + (hi - lo) * next(), Math.round((lo + (hi - lo) * next()) * 1e4) / 1e4, lo + 0.1 + 0.2, (lo + hi) / 3); break; }
    case 'enum': options.push(...shuffle(param.options as string[])); break;
    case 'color': options.push('#a1b2c3', '#A1B2C3', '#000000', '#ffffff'); break;
    case 'date': options.push('2027-02-28', '2025-01-01', '2027-12-31', '2026-01-01'); break;
    case 'file': options.push('', ...Object.keys(project.files)); break;
    case 'list': {
      const fields = Object.entries(param.item as Record<string, Json>);
      const item = (id: string) => ({ id, ...Object.fromEntries(fields.map(([key, field]) => [key, validValues(new Random(id.length), field, undefined, project)[0] ?? field.default])) });
      options.push([item('a1')], [item('b1'), item('b2')], [item('z9'), item('a2'), item('m5')], [{ id: 'only' }]);
      break;
    }
  }
  return shuffle(options.filter((value) => JSON.stringify(value) !== JSON.stringify(current))).slice(0, 1).concat(pick(options));
}
export function refusedValues(param: Json): unknown[] {
  const bad: unknown[] = [null, {}, [{}], '__nothing__'];
  switch (param.type) {
    case 'boolean': bad.push('true', 1, 0); break;
    case 'string': bad.push(5, true, [], ...(param.maxLength !== undefined ? ['y'.repeat(param.maxLength + 1), '😀'.repeat(Math.ceil(param.maxLength / 2) + 1), '*' + 'e\u0301'.repeat(param.maxLength) + '*'] : [])); break;
    case 'integer': bad.push(1.5, '3', ...(param.min !== undefined ? [param.min - 1] : []), ...(param.max !== undefined ? [param.max + 1] : []), 1e21); break;
    case 'number': bad.push('0.5', ...(param.min !== undefined ? [param.min - 0.5] : []), ...(param.max !== undefined ? [param.max + 0.5] : [])); break;
    case 'enum': bad.push('nope', '', 7, String(param.options[0]) + ' '); break;
    case 'color': bad.push('#abc', 'a1b2c3', '#a1b2c', '#a1b2cg', 'red'); break;
    case 'date': bad.push('2027-02-30', '2027-13-01', '27-01-01', '2027-1-1', 20270101, '2100-02-29', '2000-02-29', ...(param.min ? ['2024-12-31'] : []), ...(param.max ? ['2028-01-01'] : [])); break;
    case 'file': bad.push('no_such_file', 'bad id', 5); break;
    case 'list': bad.push('x', [1], [{ id: 'dup' }, { id: 'dup' }], [{ id: 'bad id' }], [{ id: 'q', undeclared: 1 }], [{ id: 'q', name: 5 }, { id: 'r', km: -1 }, 3], ...(param.max ? [Array.from({ length: param.max + 1 }, (_, i) => ({ id: 'i' + i }))] : []), ...(param.min ? [[]] : [])); break;
  }
  return bad;
}
