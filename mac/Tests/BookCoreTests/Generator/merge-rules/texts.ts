// Whole Markdown texts, edited on both sides.
import { stringify as stringifyYaml } from 'yaml';
import { mergeMarkdown } from '../../../../../src/sync-merge';
import type { MergeSide } from '../../../../../src/sync-merge';
import { clone } from '../shared';
import type { Json } from '../shared';
import type { MakeRules } from './index';
import { documents, plainJson, values, wellFormed } from './values';

/** A merge of three texts with what TypeScript makes of it. */
export function textCase(base: string, local: string, remote: string, prefer: MergeSide, choose?: Json): Json | undefined {
  if (![base, local, remote].every(wellFormed)) return undefined;
  let result: Json;
  try { const m = mergeMarkdown(base, local, remote, prefer, choose && ((field?: string, fallback?: MergeSide) => Object.hasOwn(choose, field ?? '') ? choose[field ?? ''] : fallback!)); result = { text: m.text, conflicts: JSON.parse(plainJson(m.conflicts)) };
    // `JSON.stringify` escapes half a character, which the Swift parser of the cases refuses as the port does.
    if (/(^|[^\\])(\\\\)*\\ud[89a-f]/.test(JSON.stringify(result))) result = { halfCharacter: true }; }
  catch (error) { result = { throws: String((error as Error).name) }; }
  return { base, local, remote, prefer, ...(choose ? { choose } : {}), result };
}

export const texts: MakeRules = (random) => {
  const { next: rnd, int, pick } = random, { mutate, key, value, record } = values(random);
  const body = ['First paragraph.', '', 'Second paragraph, with é.', '', '- one', '- two', '', 'Last line.'];
  const editLines = (lines: string[]) => { const out = [...lines]; for (let n = int(4); n > 0; n--) { const at = int(out.length + 1); const what = rnd(); if (what < .3) out.splice(at, 1 + int(2)); else if (what < .65) out.splice(at, 0, pick(['New line.', '', 'e\u0301', 'Second paragraph, with é.', '---', 'x\r'])); else if (at < out.length) out[at] += pick(['!', ' more', '\r', '']); } return out; };
  const editRecord = (r: Json): Json => { const copy = clone(r); for (let n = int(3); n > 0; n--) { const k = rnd() < .7 && Object.keys(copy).length ? pick(Object.keys(copy)) : key(); const what = rnd(); if (what < .25) delete copy[k]; else if (what < .4 && copy[k] && typeof copy[k] === 'object' && !Array.isArray(copy[k])) copy[k] = editRecord(copy[k]); else copy[k] = value(1); } return copy; };
  const texts: Json[] = [];
  const markdown = (meta: string | undefined, lines: string[], nl: string, end: boolean) => ((meta === undefined ? '' : '---\n' + meta + (meta && !meta.endsWith('\n') ? '\n' : '') + pick(['---', '---', '---', '...', '--- ']) + '\n') + lines.join('\n') + (end ? '\n' : '')).replace(/\r?\n/g, nl);
  const addText = (base: string, local: string, remote: string, prefer: MergeSide, choose?: Json) => { const made = textCase(base, local, remote, prefer, choose); if (made) texts.push(made); };
  for (let i = 0; i < 400; i++) {
    const nl = rnd() < .8 ? '\n' : '\r\n', other = rnd() < .9 ? nl : nl === '\n' ? '\r\n' : '\n', end = rnd() < .8;
    const baseMeta = rnd() < .75 ? record() : undefined, lines = editLines(body);
    const source = rnd() < .3 ? pick(documents) : baseMeta && stringifyYaml(baseMeta);
    const side = (newline: string) => { const k = rnd(); const meta = k < .25 ? source : k < .3 ? undefined : k < .4 ? mutate(source ?? 'a: 1') : baseMeta ? stringifyYaml(editRecord(baseMeta)) : rnd() < .5 ? undefined : stringifyYaml(record()); return markdown(meta, editLines(lines), newline, rnd() < .9 ? end : !end); };
    const [l, r] = [side(nl), side(other)];
    addText(markdown(source, lines, nl, end), l, r, pick(['local', 'remote'] as const), rnd() < .4 ? { '': pick(['local', 'remote']), title: pick(['local', 'remote']), a: 'local', b: 'remote', frontmatter: pick(['local', 'remote']) } : undefined);
  }
  return { cases: texts, report: { conflicts: texts.filter((t) => t.result.conflicts?.length).length, throws: texts.filter((t) => t.result.throws).length } };
};
