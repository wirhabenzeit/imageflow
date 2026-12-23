// Front matter of texts.
import type { MakeMerges } from './cases';

export const frontMatter: MakeMerges = (cases) => {
  const { add, edits: { paragraphs, lines, text } } = cases;
  const fm = (yaml: string, rest = lines(...paragraphs), nl = '\n') => ('---\n' + yaml + '---\n' + rest).replace(/\n/g, nl), meta = 'title: Harbour\ndate: 2026-05-01\ntags: [sea, walk]\nplace:\n  name: Torre\n  zoom: 1.10\n';
  const other = lines(...paragraphs.slice(0, 5), 'Changed.', ...paragraphs.slice(6));
  const fronts: [string, string, string, string?][] = [
    ['one-side', fm(meta.replace('Harbour', 'Quay')), fm(meta, other)], ['different-keys', fm(meta.replace('Harbour', 'Quay')), fm(meta.replace('2026-05-01', '2026-05-02'))], ['same-key', fm(meta.replace('Harbour', 'Quay')), fm(meta.replace('Harbour', '"Pier: north"'))], ['same-key-equal', fm(meta.replace('Harbour', 'Quay')), fm(meta.replace('Harbour', '"Quay"'), other)],
    ['nested', fm(meta.replace('Torre', 'Torre é')), fm(meta.replace('1.10', '12'))], ['nested-same', fm(meta.replace('Torre', 'A')), fm(meta.replace('Torre', 'B'))], ['list', fm(meta.replace('[sea, walk]', '[sea]')), fm(meta.replace('[sea, walk]', '\n  - sea\n  - sun'))], ['removed-key', fm(meta.replace('title: Harbour\n', '')), fm(meta.replace('Harbour', 'Quay'))], ['added-keys', fm(meta + 'one: 1\n'), fm(meta + 'two: |\n  a\n  b\n')],
    ['comments', fm('# mine\n' + meta.replace('Harbour', 'Quay # why')), fm(meta + 'extra: 0x1F\n')], ['removed-and-edited', lines(...paragraphs), fm(meta.replace('Harbour', 'Quay'))], ['removed', lines(...paragraphs), fm(meta, other)], ['added-on-both', fm('title: One\n'), fm('title: Two\nmore: yes\n'), lines(...paragraphs)], ['emptied', fm(''), fm(meta + 'a: 1\n')],
    ['invalid', fm(meta + 'title: Again\n'), fm(meta.replace('Harbour', 'Quay'))], ['not-yaml', '---\nA line of text.\n---\n' + other, '---\nA line of text.\n---\n' + lines(...paragraphs) + 'More.\n', '---\nA line of text.\n---\n' + lines(...paragraphs)], ['anchors', fm(meta + 'a: &x [1, 2]\nb: *x\n'), fm(meta + 'c: 3\n')], ['crlf', fm(meta.replace('Harbour', 'Quay'), lines(...paragraphs), '\r\n'), fm(meta.replace('2026-05-01', '2026-05-02'), lines(...paragraphs), '\r\n'), fm(meta, lines(...paragraphs), '\r\n')],
    ['crlf-one-side', fm(meta.replace('Harbour', 'Quay'), lines(...paragraphs), '\r\n'), fm(meta.replace('2026-05-01', '2026-05-02'))], ['no-newline-after-fence', '---\n' + meta.replace('Harbour', 'Quay') + '---', fm(meta, other)], ['long-values', fm(meta + 'text: >\n  ' + 'many words here '.repeat(12) + '\n'), fm(meta + 'quote: "' + 'say \\"this\\" again '.repeat(9) + '"\n')], ['dots', fm(meta.replace('Harbour', 'Quay')).replace('---\n# Notes', '...\n# Notes'), fm(meta + 'a: b\n')], ['bom', '\ufeff' + fm(meta.replace('Harbour', 'Quay')), '\ufeff' + fm(meta + 'a: b\n'), '\ufeff' + fm(meta)],
  ];
  for (const [label, x, y, base] of fronts) add(label, [text(x)], [text(y)], [text(base ?? fm(meta))]);
  add('not-finite', [text(fm(meta + 'a: .inf\n'))], [text(fm(meta + 'b: 1\n'))], [text(fm(meta))]);
  // An unquoted placeholder is a mapping as a key, which cannot be written back.
  const placed = 'created: {{date}}\n' + meta;
  add('placeholder', [text(fm(placed.replace('Harbour', 'Quay')))], [text(fm(placed.replace('1.10', '12')))], [text(fm(placed))]);
  add('placeholder-same-key', [text(fm(placed.replace('Harbour', 'Quay')))], [text(fm(placed.replace('Harbour', 'Pier')))], [text(fm(placed))]);
  add('placeholder-field-twice', [text(fm(placed.replace('title', 'more: 1\ntitle')))], [text(fm(placed + 'more: 2\n'))], [text(fm(placed))]);
};
