// Front matter with collections as keys, such as an unquoted `{{date}}`, and line merges that would make it unreadable.
import type { Json } from '../shared';
import type { MakeRules } from './index';
import { textCase } from './texts';

export const placeholders: MakeRules = (random) => {
  const { next: rnd, int, pick } = random, cases: Json[] = [];
  const add = (what: string, base: string, local: string, remote: string, choose?: Json) => {
    for (const prefer of ['local', 'remote'] as const) {
      const made = textCase(base, local, remote, prefer, choose);
      if (made) cases.push({ what, ...made });
    }
  };
  const text = (fields: readonly string[], body = 'One.\nTwo.\nThree.\n') => `---\n${fields.join('\n')}\n---\n${body}`;
  const [created, title, place, mood, end] = ['created: {{date}}', 'title: A', 'place: P', 'mood: M', 'end: E'], all = [created, title, place, mood, end];

  add('issue 624', text([created, title, place]), text([created, 'title: B', 'place: Q']), text([created, 'title: C', place]));
  add('each side changes a field', text(all), text([created, 'title: B', place, mood, end]), text([created, title, place, 'mood: N', end], 'One.\nTwo.\nThird.\n'));
  add('fields appended on both sides', text(all), text([...all, 'caption: L']), text([...all, 'weather: R']));
  add('fields appended right after the placeholder', text([title, created]), text([title, created, 'caption: L']), text([title, created, 'weather: R'], 'First.\nTwo.\nThree.\n'));
  add('a field deleted and moved', text(all), text([created, title, place, end]), text([created, 'title: B', place, end, mood]));
  add('a field deleted and moved, beside a change', text(all), text([created, title, place, end]), text([created, title, 'place: Q', end, mood]));
  add('the placeholder filled in', text(all), text(['created: 2026-01-01', title, 'place: Q', mood, end]), text([created, 'title: C', place, mood, end, 'lang: de']));
  add('the placeholder on one side only', text(['created: 2026-01-01', title, place, mood, end]), text(all), text(['created: 2026-01-01', title, place, 'mood: N', end]));
  add('only a comment differs', text(all), text([created, 'title: A # one', place, mood, end]), text([created, 'title: A # two', place, mood, end], 'One.\nTwo.\n'));
  add('a placeholder that was rewritten', text(all), text(['created:', '  "{ date }": null', title, place, mood, 'end: F']), text([created, title, 'place: Q', mood, end]));
  add('a choice for the text', text(all), text([created, 'title: B', 'place: Q', mood, end]), text([created, 'title: C', place, mood, end]), { '': 'local', title: 'remote' });

  // The guard: the lines merge, and nobody could read the header they make.
  const guarded: [string, string[], string[], string[]][] = [
    ['a field added in two places', all, [created, 'caption: L', title, place, mood, end], [...all, 'caption: R']],
    ['a rename and an added field', all, [created, title, 'location: P', mood, end], [...all, 'location: X']],
    ['child lines below a changed line', ['title:', place, end], ['title: {{date}}', place, end], ['title:', '  k: 1', end]],
    ['a header that would become body', ['[a]: 1', title, place, end], ['[a]: 1', 'caption: L', title, place, end], ['[a]: 1', title, place, end, 'caption: R']],
    // What Swift keeps as text is readable all the same, unless it has errors.
    ...['!!timestamp 2026-01-01', '!!binary aGk=', '!!set {x, y}', '!!omap [x: 1]', '&x {in: *x}', '{{# no\n  date}}', '{{!!str date}}', '"\\ud83d"'].map((value): [string, string[], string[], string[]] =>
      ['added twice beside ' + value, ['d: ' + value, title, end], ['d: ' + value, 'caption: L', title, end], ['d: ' + value, title, end, 'caption: R']]),
    ['a date on one side that is none', ['d: !!timestamp 2026-01-01', title, place, end], ['d: !!timestamp tomorrow', 'caption: L', title, place, end], ['d: !!timestamp 2026-01-01', title, place, end, 'caption: R']],
    ['a list with a tag for sets', ['s: !!set {x, y}', title, place, end], ['s: !!set {x, y: 1}', 'caption: L', title, place, end], ['s: !!set {x, y}', title, place, end, 'caption: R']],
    ['fine but for one side', all, [created, 'caption: L', title, place, mood, end, end], [...all.slice(0, 4), 'end: F', 'caption: R']],
    ['a field twice in the base', [created, title, place, title, end], [created, 'caption: L', title, place, end], [created, title, place, end, 'caption: R']],
  ];
  for (const [what, base, local, remote] of guarded) {
    add(what, text(base), text(local, 'First.\nTwo.\nThree.\n'), text(remote, 'One.\nTwo.\nThird.\n'));
    add(what + ', and the body', text(base), text(local, 'L.\nTwo.\nThree.\n'), text(remote, 'R.\nTwo.\nThree.\n'));
  }
  // The closing line stays a line of its own, with the line ends of its side.
  const [, base, local, remote] = guarded[0], open = (fields: string[]) => text(fields, '').trimEnd();
  for (const ends of [(s: string) => s, (s: string) => s.replace(/\n/g, '\r\n')]) {
    add('the end of the header', ends(open(base)), ends(text(local, 'Body.\n')), ends(open(remote)));
    add('the end of the header', ends(open(base)), ends(open(local)), ends(text(remote, 'Body.\n')));
    add('the end of the header, without a body', ends(open(base)), ends(open(local)), ends(open(remote)));
  }
  add('a fence deleted', '---\na: 1\nb: 2\na: 3\n---\nOne.\n', '--- \na: 1\nb: 2\nc: 3\n---\nOne.\n', 'a: 1\nc: 4\nb: 2\na: 3\n---\nOne.\n');
  add('other line ends on one side', text(all), text([created, 'title: B', place, mood, end]).replace(/\n/g, '\r\n'), text([created, title, place, 'mood: N', end]));

  for (let i = 0; i < 45; i++) {
    const made = randomTexts(rnd, int, pick);
    const result = textCase(...made, pick(['local', 'remote'] as const));
    if (result) cases.push(result);
  }
  return { cases, report: { conflicts: cases.filter((c) => c.result.conflicts?.length).length } };
};

const keys = ['title', 'place', 'mood', 'caption', 'end'];
const placed = ['created: {{date}}', 'x: {{date}} # later', '{{title}}', '{{title}}: 1', 'x: {{ date }}', '? [a, b]\n: 1', '[a]: 1', 'x:\n  - on: {{date:YYYY-MM-DD}}', 'x: {{a}: {{b}}}', 'x: &x [a]\ny:\n  *x : 1', 'd: !!timestamp 2026-01-01', 'x: "{{date}}"', 'x:\n  "{ date }": null', '? {a: 1.10, b: "c", d: ~}\n: 1', 'x: {{date}: 1, {date}: 2}', '# note'];

/** Three versions of a text with a short header, near enough to each other to collide. */
export function randomTexts(rnd: () => number, int: (n: number) => number, pick: <T>(of: readonly T[]) => T, special: readonly string[] = placed): [string, string, string] {
  const field = () => rnd() < .3 ? pick(special) : `${pick(keys)}: ${pick(['A', 'B', '1', '{{date}}', '[a, {b}]', ''])}`;
  const change = (lines: readonly string[], add: () => string) => {
    const out = [...lines];
    for (let n = int(4); n > 0; n--) {
      const at = int(out.length + 1), what = rnd();
      if (what < .25) out.splice(at, 1); else if (what < .55) out.splice(at, 0, add()); else if (what < .7 && at < out.length) out.push(...out.splice(at, 1)); else if (at < out.length) out[at] = rnd() < .5 ? out[at].replace(/: .*/, ': C') : add();
    }
    return out;
  };
  const start = [...new Set([pick(special), ...keys.filter(() => rnd() < .7).map((key) => `${key}: ${pick(['A', 'B'])}`)])].sort(() => rnd() - .5);
  const body = ['One.', 'Two.', 'Three.'], line = () => pick(['Four.', '', '---']);
  const write = (fields: readonly string[], lines: readonly string[]) => {
    const head = rnd() < .04 ? '' : `---\n${fields.map((f) => f + '\n').join('')}${rnd() < .03 ? '...' : '---'}`;
    const made = head + (lines.length ? (head && '\n') + lines.join('\n') + (rnd() < .9 ? '\n' : '') : rnd() < .5 ? '\n' : '');
    return rnd() < .04 ? made.replace(/\n/g, '\r\n') : made;
  };
  const lines = rnd() < .2 ? [] : body, side = () => write(change(start, field), rnd() < .5 ? lines : change(lines, line));
  return [write(rnd() < .05 ? change(start, field) : start, lines), side(), side()];
}
