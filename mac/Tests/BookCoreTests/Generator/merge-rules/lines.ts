// Lines edited on both sides.
import { mergeTextLines } from '../../../../../src/sync-merge';
import type { Json } from '../shared';
import type { MakeRules } from './index';

export const lines: MakeRules = (random) => {
  const { int, pick } = random;
  const lines: Json[] = [];
  for (let i = 0; i < 300; i++) {
    const alphabet = ['a', 'b', 'c', 'd', '', 'é', 'e\u0301', 'a\r'].slice(0, 2 + int(7)), make = (n: number) => Array.from({ length: n }, () => pick(alphabet));
    const base = make(int(14)); const side = () => { const o = [...base]; for (let n = int(4); n > 0; n--) o.splice(int(o.length + 1), int(3), ...make(int(3))); return o.join('\n') + pick(['', '\n']); };
    const b = base.join('\n') + pick(['', '\n']), l = side(), r = side(), prefer = pick(['local', 'remote'] as const);
    lines.push({ base: b, local: l, remote: r, prefer, result: mergeTextLines(b, l, r, prefer) });
  }
  // Longer than the 2,000,000 cells of the table, which falls back to one hunk.
  { const long = Array.from({ length: 1500 }, (_, i) => 'l' + i).join('\n'), swap = (t: string, n: string) => t.replace(/l(\d+)/g, (m, d) => Number(d) % 7 === 0 ? n + d : m); lines.push({ base: long, local: swap(long, 'x'), remote: long + '\nend', prefer: 'remote', result: mergeTextLines(long, swap(long, 'x'), long + '\nend', 'remote') }); }
  return { cases: lines };
};
