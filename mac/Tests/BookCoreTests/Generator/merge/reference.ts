// References to texts and files.
import type { MakeMerges } from './cases';

export const reference: MakeMerges = (cases) => {
  const { add, edits: { ids, note, data, param, assign, refs, blob } } = cases;
  for (const [section, id, path] of [['texts', 'merge_notes', note], ['files', 'merge_data', data]] as const) {
    add(section + '-removed-and-used', [refs(section, id, undefined)], [section === 'texts' ? assign({ spread: ids[0], box: 'merge_box' }, { text: id }) : param(ids[0], 'merge_a', id)]);
    add(section + '-removed-and-changed', [refs(section, id, undefined)], [refs(section, id, { path: '/a/b.md', linked: true }), param(ids[0], 'merge_a', id)]);
    add(section + '-replaced-on-both', [refs(section, id, path.replace('merge', 'one'))], [refs(section, id, path.replace('merge', 'two'))]);
    add(section + '-linked-on-both', [refs(section, id, { path: '/a/b.md', linked: true })], [refs(section, id, { path: '/c/d.md', linked: true })]); add(section + '-linked-and-replaced', [refs(section, id, { path: '/a/b.md', linked: true })], [refs(section, id, path.replace('merge', 'two'))]);
    add(section + '-added-on-both', [refs(section, 'merge_new', path.replace('merge', 'one'))], [refs(section, 'merge_new2', path.replace('merge', 'two'))]);
  }
  // A text neither side lists any more while the book still names it: it comes back from the base.
  for (const [section, id] of [['texts', 'merge_notes'], ['files', 'merge_data']] as const) add(section + '-removed-on-both-and-named', [refs(section, id, undefined)], [refs(section, id, undefined), param(ids[1], 'merge_b', 1)], [param(ids[0], 'merge_a', id)]);
  add('dialects', [refs('texts', 'merge_notes', { path: note, dialect: 'one' })], [refs('texts', 'merge_notes', { path: note, dialect: 'two' })]);
  add('linked-dialects', [refs('texts', 'merge_notes', { path: '/a/b.md', linked: true, dialect: 'one' })], [refs('texts', 'merge_notes', { path: '/a/c.md', linked: true, dialect: 'two' })], [refs('texts', 'merge_notes', { path: '/a/b.md', linked: true })]);
  add('file-contents', [blob('one')], [blob('two')]); add('file-content-one-side', [blob('one')], [param(ids[0], 'merge_a', 1)]);
};
