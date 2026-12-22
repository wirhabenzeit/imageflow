// Values as the `yaml` package writes them.
import { stringify as stringifyYaml } from 'yaml';
import type { Json } from '../shared';
import type { MakeRules } from './index';
import { plainJson, values, words } from './values';

export const written: MakeRules = (random) => {
  const { record } = values(random);
  const written: Json[] = [];
  for (const word of words) for (const holder of [word, { k: word }, { [word]: 1 }, { k: { deeper: [word] } }, [word, [word]]]) written.push({ value: holder, text: stringifyYaml(holder) });
  for (let i = 0; i < 150; i++) { const v = record(); written.push({ value: v, text: stringifyYaml(v) }); }
  // `-0` cannot be told from `0` in the JSON of a case, so those are left to the documents above.
  const writable = written.filter(({ value: v }) => !plainJson(v).includes('§-0'));
  return { cases: writable };
};
