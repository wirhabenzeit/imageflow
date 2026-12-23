// Front matter as the `yaml` package reads it, and writes what it read.
import { parseDocument as parseYaml, stringify as stringifyYaml } from 'yaml';
import type { Json } from '../shared';
import type { MakeRules } from './index';
import { collectionKeys, documents, objects, plainJson, values, wellFormed } from './values';

export const yaml: MakeRules = (random) => {
  const { next: rnd, pick } = random, { mutate, record } = values(random);
  const yaml: Json[] = [];
  const addYaml = (text: string) => {
    if (!wellFormed(text)) return;
    const document = parseYaml(text, { schema: 'core', version: '1.2', uniqueKeys: true });
    if (document.errors.length) { yaml.push({ text, result: 'errors' }); return; }
    let js: unknown;
    try { js = document.toJS({ maxAliasCount: 50 }); } catch { yaml.push({ text, result: 'unreadable' }); return; }
    try { JSON.stringify(js); } catch { yaml.push({ text, result: 'circular' }); return; }
    const written = js === undefined ? undefined : stringifyYaml(js);
    yaml.push({ text, result: 'value', value: plainJson(js), ...(written === undefined || !wellFormed(written) ? {} : { written }) });
  };
  for (const text of documents) addYaml(text);
  for (let i = 0; i < 400; i++) addYaml(mutate(rnd() < .8 ? pick(documents) : stringifyYaml(record())));
  // What JavaScript calls keys that are collections, and values JSON cannot hold.
  for (const text of [...collectionKeys, ...objects]) addYaml(text);
  return { cases: yaml, report: { errors: yaml.filter((y) => y.result === 'errors').length } };
};
