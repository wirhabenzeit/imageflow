// Steps that no command makes: an import, sources taken out of the book, and an original that is somewhere else now. The
// app hands the book over changed (`ProjectSession.record`); what Undo and Redo then list is what these are about.
import type { ProjectFiles } from '../../../../../src/project';
import { removeFromBook } from '../../../../../src/source-removal';
import type { RemovedSource } from '../../../../../src/source-removal';
import type { Json } from '../shared';
import { History } from './cases';
import type { MakeCases } from './cases';

type Edit = (files: ProjectFiles) => void;
const taken = { changesSources: true }, moved = { undoable: false };
const remove = (...sources: RemovedSource[]): Edit => (files) => removeFromBook(files, sources);
const addPhoto = (id: string, spread?: string): Edit => ({ project, photoIndex }) => {
  photoIndex[id] = { path: 'photos/' + id + '.jpg' };
  const box = spread && Object.values<Json>(project.spreads.find((one) => one.id === spread)?.boxes ?? {}).find(({ photo }) => photo);
  if (box) box.photo = id;
};
const addText = (id: string): Edit => ({ project }) => { project.texts[id] = 'texts/' + id + '.md'; }, addFile = (id: string): Edit => ({ project }) => { project.files[id] = 'files/' + id + '.gpx'; };
/** The original of a photo, text or file is at another place, in the book's folder or outside of it. */
const relocate = (kind: 'photo' | 'text' | 'file', id: string, path: string, linked: boolean): Edit => ({ project, photoIndex }) => {
  if (kind === 'photo') { if (photoIndex[id]) { const { linked: _, ...entry } = photoIndex[id] as Json; photoIndex[id] = { ...entry, path, ...(linked ? { linked } : {}) }; } return; }
  const list: Json = kind === 'text' ? project.texts : project.files;
  if (id in list) list[id] = linked ? { path, linked } : path;
};

export const sources: MakeCases = (cases, amounts) => {
  const { random } = cases, start = cases.open().book, photos = Object.keys(start.photoIndex).filter((id) => 'path' in start.photoIndex[id]), texts = Object.keys(start.project.texts), files = Object.keys(start.project.files), spreads = start.project.spreads.map(({ id }) => id);
  const make = (name: string, build: (history: History) => void) => { const history = new History(cases.open()); build(history); cases.addSteps(name, history.steps); };
  const all: RemovedSource[] = [...photos.slice(0, 2).map((id) => ({ kind: 'photo' as const, id })), ...texts.slice(0, 1).map((id) => ({ kind: 'markdown' as const, id })), ...files.slice(0, 1).map((id) => ({ kind: 'file' as const, id }))];
  const title = { op: 'set_title', title: 'Another title' };

  for (const source of all) make('removed ' + source.kind, (h) => { h.record(taken, remove(source)); h.undo(); h.redo(); h.undo(); });
  make('removed together', (h) => { h.record(taken, remove(...all)); h.undo(); h.redo(); h.undo(); });
  for (const [kind, add] of [['photo', addPhoto('new_photo', spreads[0])], ['text', addText('new_text')], ['file', addFile('new_file')]] as const) make('imported ' + kind, (h) => { h.record(taken, add); h.undo(); h.redo(); h.undo(); });
  // One that is no such step leaves what came with it listed: a text made in a box, for example.
  for (const add of [addPhoto('new_photo', spreads[0]), addText('new_text'), addFile('new_file')]) make('made', (h) => { h.record({}, add); h.undo(); h.redo(); h.undo(); });

  // A step lists and takes out only its own: what came later stays, and so does where a source is now.
  make('undone after an import', (h) => { h.apply([title]); h.record(taken, addPhoto('new_photo')); h.undo(); h.undo(); h.redo(); h.redo(); });
  make('removed after an import', (h) => { h.record(taken, addPhoto('new_photo')); h.record(taken, remove({ kind: 'photo', id: 'new_photo' }, all[0])); h.undo(); h.undo(); h.redo(); h.redo(); h.undo(); });
  make('made between', (h) => { h.record(taken, remove(...all)); h.undo(); h.record(moved, addPhoto('new_photo')); h.redo(); h.undo(); });
  for (const linked of [false, true]) make('moved since', (h) => {
    h.apply([title]);
    if (photos[1]) h.record(moved, relocate('photo', photos[1], linked ? '/Volumes/a/moved.jpg' : 'photos/moved.jpg', linked));
    if (texts[0]) h.record(moved, relocate('text', texts[0], linked ? '/Volumes/a/moved.md' : 'texts/moved.md', linked));
    if (files[0]) h.record(moved, relocate('file', files[0], linked ? '/Volumes/a/moved.gpx' : 'files/moved.gpx', linked));
    h.undo(); h.redo(); h.record(taken, remove(...all)); h.undo(); h.undo(); h.redo(); h.redo();
  });

  for (let n = 0; n < Math.min(4, amounts.sequences); n++) make('history', (h) => {
    for (let i = 0; i < 16; i++) {
      const { project, photoIndex } = h.session.book, r = random.next(), listed: RemovedSource[] = [...Object.keys(photoIndex).map((id) => ({ kind: 'photo' as const, id })), ...Object.keys(project.texts).map((id) => ({ kind: 'markdown' as const, id })), ...Object.keys(project.files).map((id) => ({ kind: 'file' as const, id }))];
      if (r < .2 && listed.length) h.record(taken, remove(...random.some(listed, 1 + random.int(2))));
      else if (r < .35) h.record(taken, random.pick([addPhoto('photo_' + i, random.pick(spreads)), addText('text_' + i), addFile('file_' + i)]));
      else if (r < .42) h.record({}, addText('made_' + i));
      else if (r < .5 && photos.length) h.record(moved, relocate('photo', random.pick(photos), 'photos/moved-' + i + '.jpg', random.next() < .5));
      else if (r < .65) h.apply([{ op: 'set_title', title: 'Title ' + i }]);
      else if (r < .85) h.undo(); else h.redo();
    }
  });
};
