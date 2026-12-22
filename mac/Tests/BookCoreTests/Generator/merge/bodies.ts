// Texts edited on both sides: a name, this Mac's, the other Mac's, and the base if it is not the notes of `mergeEdits`.
import type { Edits } from './edits';

export const textBodies = ({ paragraphs }: Edits): [string, string, string, string?][] => {
  const body = (change: (l: string[]) => void, end = '\n') => { const l = [...paragraphs]; change(l); return l.join('\n') + end; };
  return [
    ['different-lines', body((l) => { l[2] = 'The first, changed.'; }), body((l) => { l[6] = 'The third, changed é.'; })], ['same-line', body((l) => { l[2] = 'One way.'; }), body((l) => { l[2] = 'Another way.'; })], ['same-line-equal', body((l) => { l[2] = 'One way.'; l[12] = 'Fin.'; }), body((l) => { l[2] = 'One way.'; })],
    ['adjacent-lines', body((l) => { l[8] = '- 1'; }), body((l) => { l[9] = '- 2'; })], ['one-line-between', body((l) => { l[8] = '- 1'; }), body((l) => { l[10] = '- 3'; })], ['delete-and-edit', body((l) => { l.splice(4, 2); }), body((l) => { l[4] = 'The second, edited.'; })], ['delete-and-edit-next', body((l) => { l.splice(4, 2); }), body((l) => { l[6] = 'Edited.'; })],
    ['insert-same-place', body((l) => { l.splice(4, 0, 'New one.', ''); }), body((l) => { l.splice(4, 0, 'New two.', ''); })], ['insert-beside-edit', body((l) => { l.splice(4, 0, 'New one.', ''); }), body((l) => { l[4] = 'Edited.'; })], ['append-on-both', body((l) => { l.push('One.'); }), body((l) => { l.push('Two.'); })], ['prepend-on-both', body((l) => { l.unshift('One.'); }), body((l) => { l.unshift('Two.'); })],
    ['clusters', body((l) => { l[2] = 'a'; l[4] = 'b'; l[8] = 'c'; }), body((l) => { l[2] = 'x'; l.splice(3, 3, 'y'); l[12] = 'z'; })], ['no-final-newline', body(() => {}, ''), body((l) => { l[0] = '# Title'; })], ['no-final-newline-and-append', body(() => {}, ''), body((l) => { l.push('More.'); })],
    ['line-endings', body(() => {}).replace(/\n/g, '\r\n'), body((l) => { l[2] = 'Changed.'; })], ['crlf-both', body((l) => { l[2] = 'One.'; }).replace(/\n/g, '\r\n'), body((l) => { l[6] = 'Two.'; }).replace(/\n/g, '\r\n'), body(() => {}).replace(/\n/g, '\r\n')], ['combining', body((l) => { l[2] = 'Caf\u00e9'; }), body((l) => { l[2] = 'Cafe\u0301'; })], ['non-ascii', body((l) => { l[2] = '日本語 😀'; }), body((l) => { l[6] = 'Ünïcödé 👩‍💻'; })],
    ['emptied', '', body((l) => { l[2] = 'Changed.'; })], ['repeated-lines', body((l) => { l.splice(3, 0, '', 'x', ''); }), body((l) => { l.splice(5, 0, 'x', '', 'x'); }), body((l) => { l.splice(1, 0, '', '', 'x'); })], ['rewritten', 'All new.\n', 'New as well.\n'],
  ];
};
