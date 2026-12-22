// Common ancestors of commits.
import { findCommonAncestor, isAncestor } from '../../../../../src/sync-merge';
import type { Json } from '../shared';
import type { MakeRules } from './index';

export const ancestors: MakeRules = (random) => {
  const { next: rnd, int, pick, shuffle } = random;
  const ancestors: Json[] = [];
  const hex = (upper: boolean) => { const s = globalThis.crypto.randomUUID(); return upper ? s.toUpperCase() : s; };
  for (let i = 0; i < 120; i++) {
    const mixed = i % 3 === 0; const commits: Json[] = [];
    for (let n = 1 + int(9); n > 0; n--) commits.push({ commitId: hex(mixed && rnd() < .5), parents: shuffle(commits).slice(0, int(3)).map((c) => c.commitId).concat(rnd() < .05 ? ['unknown'] : []), createdAt: '2026-0' + (1 + int(2)) + '-01T00:00:0' + int(2) + '.000Z' });
    const a = pick(commits).commitId, b = pick(commits).commitId, list = shuffle(commits);
    ancestors.push({ mixed, commits: list.map((c) => [c.commitId, c.parents, c.createdAt]), a, b, common: findCommonAncestor(list, a, b)?.commitId ?? null, isAncestor: isAncestor(list, a, b) });
  }

  // Two merges of the same two commits: both are nearest, and the date, then the id decide.
  for (let i = 0; i < 60; i++) {
    const stamp = () => '2026-01-01T00:00:0' + int(2) + '.000Z', id = () => hex(rnd() < .5), x = id(), cut = rnd() < .5 ? int(8) : 0, second = (rnd() < .5 ? x.toUpperCase() : x).slice(0, cut) + id().slice(cut), a = id(), b = id();
    const list = shuffle([[x, [], stamp()], [second, [], stamp()], [a, shuffle([x, second]), stamp()], [b, shuffle([x, second]), stamp()]] as Json[]);
    ancestors.push({ mixed: true, commits: list, a, b, common: findCommonAncestor(list.map(([commitId, parents, createdAt]) => ({ commitId, parents, createdAt })), a, b)?.commitId ?? null, isAncestor: false });
  }
  return { cases: ancestors };
};
