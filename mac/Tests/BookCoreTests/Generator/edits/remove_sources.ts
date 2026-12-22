import type { ProjectFiles } from '../../../../../src/project';
import type { Json } from '../shared';
import { History } from './cases';
import type { MakeCases } from './cases';
import type { Op } from './operations';
import { coverUses, hidden, isSecond, isThorough, valueUses } from './uses';

export const remove_sources: MakeCases = (cases) => {
  const op = 'remove_sources', { random, book: { name } } = cases, start = cases.open().book, all = isThorough(cases), second = all || isSecond(cases), photos = Object.keys(start.photoIndex), texts = Object.keys(start.project.texts), files = Object.keys(start.project.files), spreads = start.project.spreads.map(({ id }) => id);
  const remove = (kind: unknown, ...sources: unknown[]): Op => ({ op, kind, sources }), title = { op: 'set_title', title: 'Another title' };
  if (second) for (const operation of [{ op }, { op, kind: 'photo' }, { op, sources: photos }, remove('markdown', photos[0]), remove('photo'), remove('photo', 5), remove('text', 'a b', 5), remove('file', '__proto__'), { op, kind: 'photo', sources: photos[0] }, { ...remove('photo', photos[0]), extra: 1 }]) cases.add('malformed', [operation]);
  if (name === 'calendar') for (const more of [[], ['a b']]) cases.add('too many', [remove('text', ...Array.from({ length: 1001 - more.length }, () => 'a'), ...more)]);
  for (const kind of ['photo', 'text', 'file']) for (const source of all ? ['none', 'toString'] : ['none']) cases.add('refused', [remove(kind, source)]);
  cases.add('refused', [remove('photo', photos[0], 'none', 'nor_this')]);
  cases.add('refused', [remove('text', photos[0])]);
  cases.add('refused', [remove('photo', photos[0]), remove('photo', photos[0])]);
  cases.add('refused', [remove('photo', photos[0]), { op: 'set_photo_metadata', photo: photos[0], values: { title: 'x' } }]);
  cases.add('refused', [remove('photo', photos[0]), { op: 'move_spread', spread: 'none', after: null }]);

  // One by one, with what is left of the spreads that showed them.
  for (const id of all ? photos : [photos[0], ...photos.slice(-2)]) cases.add('photo', [remove('photo', id)], 'undo', 'redo');
  for (const id of texts.slice(0, all ? 3 : 1)) cases.add('text', [remove('text', id)], 'undo', 'redo');
  cases.add('named twice', [remove('photo', photos[1], photos[1])], 'undo');
  cases.add('all photos', [remove('photo', ...photos.slice(0, 1000))], 'undo', 'redo');
  if (texts.length) cases.add('all together', [remove('photo', ...photos.slice(0, 2)), remove('text', ...texts), ...(files.length ? [remove('file', ...files)] : [])], 'undo', 'redo', 'undo');
  for (const id of files.slice(0, 1)) cases.add('unused file', [remove('file', id)], 'undo', 'redo');

  // A file in every kind of parameter that takes one. A text that happens to be its ID counts as well.
  const values = files.flatMap((id) => [...valueUses(cases, id, ['file']), ...(id === files[0] ? valueUses(cases, id, ['string']) : [])]), cover = coverUses(cases), covered = cover[0]?.ops ?? [], isOnCover = (value: Op) => value.scope === 'cover' || value.cover === true;
  for (const value of all ? values : values.slice(-2)) cases.add('file in a value', [...(isOnCover(value) ? covered : []), value], [remove('file', files.includes(value.value as string) ? value.value : files[0])], 'undo', 'redo');
  if (values.length) {
    cases.add('files in values', [...covered, ...values], [remove('file', ...files)], 'undo', 'redo');
    if (all) cases.add('files in values', [...values.filter((value) => !isOnCover(value)), remove('file', ...[...files].reverse())], 'undo');
  }

  // On the cover, in its layout or in one that has no box for it, and in a format without any cover.
  const formats = Object.keys(cases.book.template.formats), coverless = formats.filter((format) => !Object.hasOwn(cases.book.template.coverFormats ?? {}, format));
  for (const { id, ops, photo } of all ? cover : cover.slice(-1)) {
    cases.add('on the cover', ops, [remove('photo', photo)], 'undo', 'redo');
    if (texts.length && all) cases.add('on the cover', [...ops, remove('text', ...texts)], 'undo');
    if (all) for (const other of cover) if (other.id !== id) cases.add('set aside on the cover', [...ops, ...other.ops.filter(({ op }) => op === 'select_format'), { op: 'switch_layout', cover: true, definition: other.id }], [remove('photo', photo), remove('text', ...texts)], 'undo');
    for (const format of coverless) cases.add('cover of another format', ops, [{ op: 'select_format', format }, remove('photo', photo), ...(texts.length ? [remove('text', ...texts)] : [])], 'undo', 'redo');
  }
  // In boxes that nothing shows.
  for (const hide of hidden(cases, all ? 2 : 1)) cases.add('set aside', [hide], [remove('photo', ...photos)], ...(texts.length ? [[remove('text', ...texts)], 'undo' as const] : []), 'undo');

  const make = (name: string, build: (history: History) => void) => { const history = new History(cases.open()); build(history); cases.addSteps(name, history.steps); };
  // An empty list of what is set aside goes from any spread, also one that is not named.
  const emptied = (files: ProjectFiles) => { (files.project.spreads.at(-1) as Json).displaced = []; };
  if (second) for (const operation of [remove('photo', photos[0]), ...(texts.length ? [remove('text', texts[0])] : []), ...(files.length ? [remove('file', files[0])] : [])]) make('nothing set aside', (h) => { h.record({}, emptied); h.apply([operation]); h.undo(); h.redo(); });
  // With an import before and between.
  if (second) make('and an import', (h) => { const add = (id: string) => (files: ProjectFiles) => { files.photoIndex[id] = { path: 'photos/' + id + '.jpg' }; };
    h.record({ changesSources: true }, add('new_photo')); h.apply([title, remove('photo', 'new_photo', photos[0])]); h.undo(); h.record({ undoable: false }, add('later')); h.redo(); h.undo(); h.undo(); h.redo(); h.redo(); });
  // The calendar lists no texts and files, and has nothing set aside.
  if (name === 'calendar') make('of an import', (h) => {
    h.record({ changesSources: true }, ({ project }) => {
      Object.assign(project.texts, { words: 'texts/words.md', more: 'texts/more.md' }); Object.assign(project.files, { track: 'files/track.gpx' });
      project.spreads[1].displaced = [{ from: 'spread', box: 'old', state: { params: {}, photo: photos[0] } }, { from: 'spread', box: 'text', state: { params: {}, text: 'words' } }]; project.spreads[0].params.title = 'track';
    });
    for (const operation of [remove('text', 'words'), remove('photo', photos[0]), remove('file', 'track')]) { h.apply([operation]); h.undo(); h.redo(); }
    h.undo(); h.undo(); h.undo(); h.undo(); h.redo();
  });
  cases.add('with other operations', [title, remove('photo', photos[0]), { op: 'move_spread', spread: spreads[1], after: spreads[2] }, { op: 'remove_spread', spread: spreads[1] }], 'undo', 'redo');

  make('history', (h) => {
    for (let i = 0; i < (all ? 14 : 7); i++) {
      const { project, photoIndex } = h.session.book, r = random.next(), lists = [['photo', Object.keys(photoIndex)], ['text', Object.keys(project.texts)], ['file', Object.keys(project.files)]] as const, [kind, listed] = random.pick(lists.filter(([, ids]) => ids.length));
      if (r < .3) h.apply([remove(kind, ...random.some(listed, 1 + random.int(2)))]);
      else if (r < .5) h.apply([{ op: 'replace_source', source: random.pick(Object.keys(photoIndex)), with: random.pick(Object.keys(photoIndex)) }]);
      else if (r < .6) h.apply(random.some(cases.pick.parameters(project, 6), 1));
      else if (r < .85) h.undo(); else h.redo();
    }
  });
};
