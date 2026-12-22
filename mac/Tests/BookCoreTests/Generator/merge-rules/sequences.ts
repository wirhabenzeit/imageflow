// Orders of IDs.
import { mergeIdSequence } from '../../../../../src/sync-merge';
import type { Json } from '../shared';
import type { MakeRules } from './index';

export const sequences: MakeRules = (random) => {
  const { next: rnd, int, pick } = random;
  const sequences: Json[] = [];
  for (let i = 0; i < 600; i++) {
    const base = Array.from({ length: int(9) }, (_, n) => String.fromCharCode(97 + n)); let fresh = 0;
    const side = (tag: string) => { let o = [...base]; for (let n = int(4); n > 0; n--) { const what = rnd(); if (what < .5 && o.length) { const [id] = o.splice(int(o.length), 1); o.splice(int(o.length + 1), 0, id); } else if (what < .7 && o.length) o.splice(int(o.length), 1); else o.splice(int(o.length + 1), 0, rnd() < .15 ? 'n' : tag + fresh++); } return [...new Set(o)]; };
    const l = side('l'), r = side('r'), prefer = pick(['local', 'remote'] as const);
    const kept = [...new Set([...base, ...l, ...r])].filter((id) => (l.includes(id) && r.includes(id)) || !base.includes(id) || rnd() < .3);
    const m = mergeIdSequence(base, l, r, { kept: new Set(kept), prefer });
    sequences.push([base.join(' '), l.join(' '), r.join(' '), kept.join(' '), prefer, m.ids.join(' '), m.movedConflicts.join(' ')]);
  }
  return { cases: sequences };
};
