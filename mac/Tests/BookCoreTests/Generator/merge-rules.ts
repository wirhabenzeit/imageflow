// The parts of the merge on their own, with many more inputs than a book gives: front matter as `yaml` reads and writes it,
// Markdown texts, lines, orders of IDs, and common ancestors.
import { parseDocument as parseYaml, stringify as stringifyYaml } from 'yaml';
import { findCommonAncestor, isAncestor, mergeIdSequence, mergeMarkdown, mergeTextLines } from '../../../../src/sync-merge';
import type { MergeSide } from '../../../../src/sync-merge';
import { byLine, clone, Random, repeatable } from './shared';
import type { Json } from './shared';

const { next: rnd, int, pick, shuffle } = new Random(1);
/** A value as JSON, with what JSON cannot hold spelled out. */
const plainJson = (value: unknown) => JSON.stringify(value, (_key, v) => typeof v === 'number' && (!Number.isFinite(v) || Object.is(v, -0)) ? '§' + (Object.is(v, -0) ? '-0' : String(v)) : v === undefined ? '§undefined' : v);

export function mergeRuleCases(count = 1): { text: string; report: Json } {
  repeatable(() => int(256));
  const documents = [
    '', '\n', 'title: Along the coast', 'title: "Along the coast"\ndate: 2026-05-01\ntags: [sea, walk]\n', "a: 'it''s'\nb: \"tab\\t\\u00e9\\x41\\n\"", 'a: 1\nb: 1.10\nc: 0x1F\nd: 0o17\ne: 1e3\nf: -0\ng: .5\nh: 12345678901234567890\ni: 017\nj: +1\nk: 1_000',
    'a: true\nb: True\nc: yes\nd: no\ne: null\nf: ~\ng:\nh: Null\ni: on', 'a: .inf\nb: -.Inf\nc: .nan', 'list:\n  - one\n  - two\n  -\n  - a: 1\n    b: 2\n  - - x\n    - y', 'list:\n- one\n- two\nnext: 3',
    'text: |\n  first\n  second\n\n  third\nafter: 1', 'text: >\n  folded text\n  goes on\n\n  new\n    more\n  end\n', 'text: |-\n  a\n  b\n', 'text: |+\n  a\n\n\nb: 1', 'text: >2-\n    x\n  y\n', 'text: |\n\ttab',
    'a: one\n  two\n  three\nb: x', 'a: "one\n  two\n\n  three"\nb: x', "a: 'one\n  two'", 'a: # comment\n  b: 1 # more\n# whole line\nc: x#y', 'a: {b: 1, c: [1, 2, {d: e}], "f": g}', 'a: {b, c: , d}', 'a: [\n 1,\n 2,\n]', 'a: {\n b: 1\n}',
    'a: &x {n: 1}\nb: *x\nc: [*x, *x]', 'a: &x 5\nb: *x', 'base: &b\n  k: 1\nother:\n  <<: *b\n  m: 2', 'a: *missing', 'a: 1\na: 2', 'a: 1\n b: 2', 'a:\n\tb: 1', 'a: [1, 2', 'a: {b: 1', 'a: "open', "a: 'open", 'a: b: c', '- a\n- b', 'just text', '42', '? a\n: b\n? c', '? [a, b]\n: c', '[a, b]: c',
    '"quoted key": 1\n\'single\': 2\n3: three\n1.5: x\ntrue: y\nnull: z', 'a: !!str 5\nb: !!int "7"\nc: !!float 1', 'a: !custom x', '%YAML 1.2\n---\na: 1', 'a: 1\n--- \nb: 2', 'a: 1\n...\n', 'a: @x', 'a: `x', 'a: %x', 'a: -', 'a: - b', 'a: ?x', 'a: :x', 'a: x: y', 'a:b', 'a :b', 'a : b', 'url: http://x.y/z?a=1#b', 'time: 12:30', 'a: "x" y',
    'a: "\\q"', 'a: "\\u12"', 'a: "\\ud83d\\ude00"', 'a: "\\U0001F600"', 'a: "line\\\n  joined"', 'é: ü\n"e\u0301": 日本語', 'emoji: 😀\nzwj: 👩‍💻', 'a: x\u00a0y\u2028z', '\ufeffa: 1', 'a: |2\n   x\n  y', 'a: |\n\n\n', 'a: >\n\n  x\n\n\n  y\n   z\n\n  w\n\n', 'a: |  # comment\n  x', 'a: |x\n  y',
    'nested:\n  one:\n    two:\n      three: 3\n  four: [a, [b, [c]]]\nlast: ""', 'k: ""\nl: \'\'\nm: " "\nn: "#x"\no: "- x"\np: "1"\nq: "true"\nr: "null"\ns: "~"', 'toString: 1\nconstructor: 2', '- a: 1\n  b: 2\n-\n  c: 3', 'a:\n- b\n-\tc', 'a:   \n  b', 'a: x   \nb:\ty', 'a: [a b, "c d" , \'e\']', 'a: [a, , b]', 'a: [,]', 'a: {x: 1,, y: 2}', 'a: ]', 'a: }', '{a: 1, b: 2}', '[]', '{}', '"a": 1 # c', '&k a: 1', 'a: &e\nb: *e',
    'a: 2026-05-01T10:00:00Z', 'a: !<tag:yaml.org,2002:str> 5', 'a: !<x', 'a: !<!> 5', 'a: !<> 5', 'a: !<> [1]', 'a: !e!x 1', 'a: ! 5', '- a\n # c\n-\n # d\n - b', 'a:\n  - b\n  # c\n- d', '? a\n? b\n: c\n: d', 'a: 1\n? # c\n  b', '{a: 1}: b', '{a}\n: b', '"a" \n: b', '? - a\n  - b\n: c', '[a]: 1', 'a:\n  b: 1\n # c\n  d: 2', '- - a\n  # c\n  - b', 'a: 1\n# c\n  b: 2', 'a: "' + 'long words that go on '.repeat(8) + '"', 'a: ' + 'long words that go on '.repeat(8), 'a: >\n  ' + 'long words that go on '.repeat(8) + '\n', 'a: "' + 'x'.repeat(200) + '"', 'a: |\n  ' + 'long words that go on '.repeat(6) + '\n  second line\n', 'a: 1\n\n\nb: 2\n\n', '\n\na: 1', '  a: 1\n  b: 2', '  a: 1\n b: 2', 'a:\n    - x\n    -   y: 1\n        z: 2', 'a: - 1\n   - 2', 'a: 0.1\nb: 1E+20\nc: 1e400\nd: -1.50\ne: 0xZZ\nf: 1.\ng: 00',
  ];
  const chars = [...'abc:- \n\n  #"\'[]{},&*!|>?%@`~\\0123.\t', 'é', '\r', '😀', '- ', ': ', '\n  ', '\n- ', '---', '|-\n  ', '>\n  ', '"', "'", '\u00a0', '\u2028', '\ufeff', '\x01'];
  const mutate = (text: string) => { const units = Array.from(text); for (let n = 1 + int(3); n > 0; n--) { const at = int(units.length + 1); const what = rnd(); if (what < .35) units.splice(at, 1 + int(3)); else if (what < .8) units.splice(at, 0, pick(chars)); else { const from = int(units.length + 1); units.splice(at, 0, ...units.slice(from, from + int(12))); } } return units.join(''); };
  const words = ['sea', 'Along the coast', 'é', 'e\u0301', '日本語', '😀', 'a: b', '- x', '# no', 'x # y', "it's", 'say "hi"', 'both \' and "', ' lead', 'trail ', 'tab\tin', 'two\nlines', 'two\n\nparagraphs\n', '\nstart', 'end\n\n', 'more\n  indented\nend', 'cr\r\nlf', 'bell\x07', '\x7f', '\u0085', '\u2028', '', '1', '1.0', '0x10', 'true', 'null', '~', '.inf', 'no', '-', '?', '- ', '? x', '---', '---x', '...', '%x', '&a', '*a', '!t', '|', '>', '@', '`', '[', '{', '}', ',', 'x,', 'x: ', 'x:', ':x', 'a\\b', 'long words that go on and on '.repeat(5).trim(), 'x'.repeat(130), ('word '.repeat(30) + '\n').repeat(3), 'long '.repeat(20) + '\n  ' + 'indented '.repeat(20) + '\nend', '"' + 'quoted words '.repeat(12) + '\n next\\', 'tab \t ' + 'é'.repeat(90), ' \n x', 'x\n ', 'x\n\t', '\n', '\n\n', ' ', '\t',
    // Escapes, folds and line breaks together: strings that only double quotes can hold, and long ones of several lines.
    'bell\x07 and\n\n\nlines that are long enough to be broken\n indented\n', '\x01' + 'a word and\x02 '.repeat(14), 'x'.repeat(70) + '\x03\x04\x05' + 'y'.repeat(90), '\x7f' + 'é😀 '.repeat(40) + '\n' + 'z'.repeat(100), ('a line of its own, not long\n').repeat(5), ('a line of its own, not long\n').repeat(4) + 'word '.repeat(30) + 'end\n\n', '\x1b[0m ' + ' '.repeat(90) + 'x', 'tab\there '.repeat(15) + '\x00',
    'a\\b '.repeat(30) + '\x06', "it's \"so\" ".repeat(12) + '#', '# ' + 'say "so" '.repeat(12), '\n  \n' + 'word '.repeat(25) + 'end', '- ' + 'x'.repeat(85) + ' y', '  first\n' + 'word '.repeat(25) + 'end\n\n\n'];
  const key = () => rnd() < .7 ? pick(['title', 'date', 'tags', 'place', 'a', 'b', 'c', 'n']) : pick(words);
  const value = (depth: number): Json => { const k = rnd(); if (depth > 2 || k < .5) return pick(words); if (k < .62) return pick([0, 1, -1, 1.5, 1e21, 1e-7, 123456.789, -0, 2 ** 53, 1 / 3]); if (k < .7) return pick([true, false, null]); if (k < .84) return Array.from({ length: int(4) }, () => value(depth + 1)); return record(depth + 1); };
  const record = (depth = 0): Json => Object.fromEntries(Array.from({ length: int(5) + (depth ? 0 : 1) }, () => [key(), value(depth)]));

  const yaml: Json[] = [];
  const wellFormed = (text: string) => (text as Json).isWellFormed();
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
  for (let i = 0; i < 400 * count; i++) addYaml(mutate(rnd() < .8 ? pick(documents) : stringifyYaml(record())));
  const written: Json[] = [];
  for (const word of words) for (const holder of [word, { k: word }, { [word]: 1 }, { k: { deeper: [word] } }, [word, [word]]]) written.push({ value: holder, text: stringifyYaml(holder) });
  for (let i = 0; i < 150 * count; i++) { const v = record(); written.push({ value: v, text: stringifyYaml(v) }); }
  // `-0` cannot be told from `0` in the JSON of a case, so those are left to the documents above.
  const writable = written.filter(({ value: v }) => !plainJson(v).includes('§-0'));

  // Whole Markdown texts, edited on both sides.
  const body = ['First paragraph.', '', 'Second paragraph, with é.', '', '- one', '- two', '', 'Last line.'];
  const editLines = (lines: string[]) => { const out = [...lines]; for (let n = int(4); n > 0; n--) { const at = int(out.length + 1); const what = rnd(); if (what < .3) out.splice(at, 1 + int(2)); else if (what < .65) out.splice(at, 0, pick(['New line.', '', 'e\u0301', 'Second paragraph, with é.', '---', 'x\r'])); else if (at < out.length) out[at] += pick(['!', ' more', '\r', '']); } return out; };
  const editRecord = (r: Json): Json => { const copy = clone(r); for (let n = int(3); n > 0; n--) { const k = rnd() < .7 && Object.keys(copy).length ? pick(Object.keys(copy)) : key(); const what = rnd(); if (what < .25) delete copy[k]; else if (what < .4 && copy[k] && typeof copy[k] === 'object' && !Array.isArray(copy[k])) copy[k] = editRecord(copy[k]); else copy[k] = value(1); } return copy; };
  const texts: Json[] = [];
  const markdown = (meta: string | undefined, lines: string[], nl: string, end: boolean) => ((meta === undefined ? '' : '---\n' + meta + (meta && !meta.endsWith('\n') ? '\n' : '') + pick(['---', '---', '---', '...', '--- ']) + '\n') + lines.join('\n') + (end ? '\n' : '')).replace(/\r?\n/g, nl);
  const addText = (base: string, local: string, remote: string, prefer: MergeSide, choose?: Json) => {
    if (![base, local, remote].every(wellFormed)) return;
    let result: Json;
    try { const m = mergeMarkdown(base, local, remote, prefer, choose && ((field?: string, fallback?: MergeSide) => Object.hasOwn(choose, field ?? '') ? choose[field ?? ''] : fallback!)); result = { text: m.text, conflicts: JSON.parse(plainJson(m.conflicts)) };
      // `JSON.stringify` escapes half a character, which the Swift parser of the cases refuses as the port does.
      if (/(^|[^\\])(\\\\)*\\ud[89a-f]/.test(JSON.stringify(result))) result = { halfCharacter: true }; }
    catch (error) { result = { throws: String((error as Error).name) }; }
    texts.push({ base, local, remote, prefer, ...(choose ? { choose } : {}), result });
  };
  for (let i = 0; i < 400 * count; i++) {
    const nl = rnd() < .8 ? '\n' : '\r\n', other = rnd() < .9 ? nl : nl === '\n' ? '\r\n' : '\n', end = rnd() < .8;
    const baseMeta = rnd() < .75 ? record() : undefined, lines = editLines(body);
    const source = rnd() < .3 ? pick(documents) : baseMeta && stringifyYaml(baseMeta);
    const side = (newline: string) => { const k = rnd(); const meta = k < .25 ? source : k < .3 ? undefined : k < .4 ? mutate(source ?? 'a: 1') : baseMeta ? stringifyYaml(editRecord(baseMeta)) : rnd() < .5 ? undefined : stringifyYaml(record()); return markdown(meta, editLines(lines), newline, rnd() < .9 ? end : !end); };
    const [l, r] = [side(nl), side(other)];
    addText(markdown(source, lines, nl, end), l, r, pick(['local', 'remote'] as const), rnd() < .4 ? { '': pick(['local', 'remote']), title: pick(['local', 'remote']), a: 'local', b: 'remote', frontmatter: pick(['local', 'remote']) } : undefined);
  }
  const lines: Json[] = [];
  for (let i = 0; i < 300 * count; i++) {
    const alphabet = ['a', 'b', 'c', 'd', '', 'é', 'e\u0301', 'a\r'].slice(0, 2 + int(7)), make = (n: number) => Array.from({ length: n }, () => pick(alphabet));
    const base = make(int(14)); const side = () => { const o = [...base]; for (let n = int(4); n > 0; n--) o.splice(int(o.length + 1), int(3), ...make(int(3))); return o.join('\n') + pick(['', '\n']); };
    const b = base.join('\n') + pick(['', '\n']), l = side(), r = side(), prefer = pick(['local', 'remote'] as const);
    lines.push({ base: b, local: l, remote: r, prefer, result: mergeTextLines(b, l, r, prefer) });
  }
  // Longer than the 2,000,000 cells of the table, which falls back to one hunk.
  { const long = Array.from({ length: 1500 }, (_, i) => 'l' + i).join('\n'), swap = (t: string, n: string) => t.replace(/l(\d+)/g, (m, d) => Number(d) % 7 === 0 ? n + d : m); lines.push({ base: long, local: swap(long, 'x'), remote: long + '\nend', prefer: 'remote', result: mergeTextLines(long, swap(long, 'x'), long + '\nend', 'remote') }); }

  const sequences: Json[] = [];
  for (let i = 0; i < 600 * count; i++) {
    const base = Array.from({ length: int(9) }, (_, n) => String.fromCharCode(97 + n)); let fresh = 0;
    const side = (tag: string) => { let o = [...base]; for (let n = int(4); n > 0; n--) { const what = rnd(); if (what < .5 && o.length) { const [id] = o.splice(int(o.length), 1); o.splice(int(o.length + 1), 0, id); } else if (what < .7 && o.length) o.splice(int(o.length), 1); else o.splice(int(o.length + 1), 0, rnd() < .15 ? 'n' : tag + fresh++); } return [...new Set(o)]; };
    const l = side('l'), r = side('r'), prefer = pick(['local', 'remote'] as const);
    const kept = [...new Set([...base, ...l, ...r])].filter((id) => (l.includes(id) && r.includes(id)) || !base.includes(id) || rnd() < .3);
    const m = mergeIdSequence(base, l, r, { kept: new Set(kept), prefer });
    sequences.push([base.join(' '), l.join(' '), r.join(' '), kept.join(' '), prefer, m.ids.join(' '), m.movedConflicts.join(' ')]);
  }

  const ancestors: Json[] = [];
  const hex = (upper: boolean) => { const s = globalThis.crypto.randomUUID(); return upper ? s.toUpperCase() : s; };
  for (let i = 0; i < 120 * count; i++) {
    const mixed = i % 3 === 0; const commits: Json[] = [];
    for (let n = 1 + int(9); n > 0; n--) commits.push({ commitId: hex(mixed && rnd() < .5), parents: shuffle(commits).slice(0, int(3)).map((c) => c.commitId).concat(rnd() < .05 ? ['unknown'] : []), createdAt: '2026-0' + (1 + int(2)) + '-01T00:00:0' + int(2) + '.000Z' });
    const a = pick(commits).commitId, b = pick(commits).commitId, list = shuffle(commits);
    ancestors.push({ mixed, commits: list.map((c) => [c.commitId, c.parents, c.createdAt]), a, b, common: findCommonAncestor(list, a, b)?.commitId ?? null, isAncestor: isAncestor(list, a, b) });
  }

  // Two merges of the same two commits: both are nearest, and the date, then the id decide.
  for (let i = 0; i < 60 * count; i++) {
    const stamp = () => '2026-01-01T00:00:0' + int(2) + '.000Z', id = () => hex(rnd() < .5), x = id(), cut = rnd() < .5 ? int(8) : 0, second = (rnd() < .5 ? x.toUpperCase() : x).slice(0, cut) + id().slice(cut), a = id(), b = id();
    const list = shuffle([[x, [], stamp()], [second, [], stamp()], [a, shuffle([x, second]), stamp()], [b, shuffle([x, second]), stamp()]] as Json[]);
    ancestors.push({ mixed: true, commits: list, a, b, common: findCommonAncestor(list.map(([commitId, parents, createdAt]) => ({ commitId, parents, createdAt })), a, b)?.commitId ?? null, isAncestor: false });
  }

  return { text: byLine({ yaml, written: writable, texts, lines, sequences, ancestors }, ['yaml', 'written', 'texts', 'lines', 'sequences', 'ancestors']),
    report: { yaml: yaml.length, yamlErrors: yaml.filter((y) => y.result === 'errors').length, written: writable.length, texts: texts.length, textConflicts: texts.filter((t) => t.result.conflicts?.length).length, textThrows: texts.filter((t) => t.result.throws).length, lines: lines.length, sequences: sequences.length, ancestors: ancestors.length } };
}
