// The parts of the merge on their own, with many more inputs than a book gives. Each topic is written to
// Fixtures/merge-rules/ and has a random sequence of its own, so what is added to one leaves the others as they are.
import { byLine, Random, repeatable, seedOf } from '../shared';
import type { Fixture, Json } from '../shared';
import { ancestors } from './ancestors';
import { lines } from './lines';
import { placeholders } from './placeholders';
import { sequences } from './sequences';
import { texts } from './texts';
import { written } from './written';
import { yaml } from './yaml';

export type MakeRules = (random: Random) => { cases: Json[]; report?: Json };
const topics: Record<string, MakeRules> = { yaml, written, texts, lines, sequences, ancestors, placeholders };

export const mergeRuleFixtures = (): Fixture[] => Object.entries(topics).map(([name, make]) => {
  const random = new Random(seedOf(name));
  repeatable(() => random.int(256));
  const { cases, report } = make(random);
  return { name, text: byLine({ cases }, ['cases']), report: { cases: cases.length, ...report } };
});
