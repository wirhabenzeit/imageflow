// Sources whose originals are somewhere else now: what the Electron app does when one is located (`relocateSource` of desktop/source-actions.ts), which is no step
// of Undo. A path in the book's folder is that of a copy with another name (`renameSource`).
import { reference } from '../../../../../desktop/source-actions';
import { providedFieldNames } from '../../../../../src/asset-facts';
import { relocatedEntry } from '../../../../../src/source-locator';
import type { SourceKind } from '../../../../../src/source-locations';
import type { ProjectFiles } from '../../../../../src/project';
import { History } from './cases';
import type { EditorCommand, MakeCases } from './cases';

type Move = { kind: SourceKind; id: string; path: string };
/** `spreads`: those that show one of the photos. */
const relocate = (moves: Move[], spreads: (files: ProjectFiles) => string[]): EditorCommand => ({
  op: { op: 'relocate_sources', sources: moves.map(({ kind, id, path }) => ({ kind: kind === 'markdown' ? 'text' : kind, id, path })) }, undoable: false,
  carryOut(files) { for (const { kind, id, path } of moves) reference(files, { kind, id }, path, path.startsWith('/')); },
  answer(before, after) {
    const isMoved = JSON.stringify(before) !== JSON.stringify(after);
    return { changes: isMoved ? [moves.length === 1 ? '1 asset located.' : moves.length + ' assets located.'] : [], affectedSpreads: isMoved ? spreads(before) : [], reflow: isMoved && moves.some(({ kind }) => kind === 'markdown') };
  },
});
/** Copy into Book: `collectSources` of desktop/source-actions.ts, with what a photo's library says of it. */
const copy = (copies: (Move & { provided?: Record<string, string> })[], spreads: (files: ProjectFiles) => string[]): EditorCommand => ({
  op: { op: 'relocate_sources', copies: true, sources: copies.map(({ kind, ...copied }) => ({ kind: kind === 'markdown' ? 'text' : kind, ...copied })) }, undoable: false,
  carryOut(files) {
    for (const { kind, id, path, provided } of copies) {
      if (kind === 'photo') {
        const entry = relocatedEntry(files.photoIndex[id], { provider: 'package', path });
        for (const field of providedFieldNames) if (!Object.hasOwn(entry, field) && provided?.[field] !== undefined) entry[field] = provided[field];
        files.photoIndex[id] = entry;
      } else reference(files, { kind, id }, path, false);
    }
    files.project.importMode = 'copy';
  },
  answer: (before) => ({ changes: [copies.length === 1 ? '1 asset copied into the book.' : copies.length + ' assets copied into the book.'], affectedSpreads: spreads(before), reflow: copies.some(({ kind }) => kind === 'markdown') }),
});
const move = (kind: SourceKind, id: string, n = 1): Move => ({ kind, id, path: '/Volumes/Ä “x”/' + n + '/found.' + { photo: 'jpg', markdown: 'md', file: 'gpx' }[kind] });

export const relocate_sources: MakeCases = (cases) => {
  const make = (name: string, build: (history: History) => void) => { const history = new History(cases.open()); build(history); cases.addSteps(name, history.steps); };
  const files = cases.open().book, title = { op: 'set_title', title: 'Another title' }, none = () => [];
  // New ones, which no sheet shows.
  const later = (h: History) => h.record({ undoable: false }, (book) => {
    book.photoIndex.moved = { path: 'photos/moved.jpg', title: 'Kept', caption: '' };
    book.photoIndex.elsewhere = { lightroom: { catalog: 'C0FFEE00-0000-4000-8000-00000000000A', uuid: '6A0D2D52-0D4E-4B1E-9B9B-000000000001' }, credit: 'Kept' } as never;
    book.project.texts.moved = 'texts/moved.md';
    book.project.texts.spoken = { path: '/old/spoken.md', linked: true, dialect: 'obsidian' };
    book.project.files.moved = 'files/moved.gpx';
  });
  const all: Move[] = [move('photo', 'moved'), move('photo', 'elsewhere', 2), move('markdown', 'moved'), move('markdown', 'spoken', 2), move('file', 'moved')];
  for (const one of all) make('one', (h) => { later(h); h.command(relocate([one], none)); h.undo(); });
  make('all, twice', (h) => { later(h); h.command(relocate(all, none)); h.command(relocate(all, none)); });
  // No step of Undo, and what is undone leaves the sources where they are.
  make('among other edits', (h) => {
    later(h); h.apply([title]); h.command(relocate(all, none)); h.apply([{ ...title, title: 'A third title' }]);
    h.undo(); h.undo(); h.redo(); h.redo();
  });
  make('of a photo that is taken out', (h) => {
    later(h); h.command(relocate([move('photo', 'moved')], none)); h.apply([{ op: 'remove_sources', kind: 'photo', sources: ['moved'] }]);
    h.undo(); h.command(relocate([move('photo', 'moved', 2)], none)); h.redo(); h.undo();
  });
  const named = (kind: SourceKind, id: string, path: string): Move => ({ kind, id, path });
  const renamed = [named('markdown', 'moved', 'texts/Ä new name.md'), named('markdown', 'copied', 'texts/deep/new.md'), named('file', 'moved', 'files/new.gpx')];
  make('new names in the book', (h) => {
    later(h); h.record({ undoable: false }, (book) => { book.project.texts.copied = { path: 'texts/deep/copied.md', dialect: 'obsidian' }; });
    h.apply([title]); for (const one of renamed) h.command(relocate([one], none)); h.undo(); h.redo();
  });
  // Copied into the book: the linked ones, and the photo of a catalog with what the catalog says of it.
  const copied = [{ ...named('photo', 'elsewhere', 'photos/elsewhere-0a1b2c3d/Ä “x”.jpg'), provided: { title: 'From the catalog', caption: '', credit: 'Not taken', altText: 'é' } }, named('markdown', 'spoken', 'texts/spoken-0a1b2c3e/spoken.md')];
  const linked = (h: History) => h.record({ undoable: false }, ({ project, photoIndex }) => {
    project.importMode = 'link';
    project.files.moved = { path: '/old/moved.gpx', linked: true };
    photoIndex.linked = { path: '/old/linked.jpg', linked: true, altText: 'Kept' };
  });
  for (const one of copied) make('one copied', (h) => { later(h); h.command(copy([one], none)); h.undo(); });
  make('copied among other edits', (h) => {
    later(h); linked(h); h.apply([title]);
    h.command(copy([...copied, named('photo', 'linked', 'photos/linked-0a1b2c3f/linked.jpg'), named('file', 'moved', 'files/moved-0a1b2c40/moved.gpx')], none));
    h.apply([{ op: 'set_photo_metadata', photo: 'elsewhere', values: { title: 'Mine' } }]); h.undo(); h.undo(); h.redo(); h.redo();
  });
  const photo = Object.keys(files.photoIndex)[0], shows = (book: ProjectFiles) => book.project.spreads.filter((spread) => JSON.stringify(spread).includes(JSON.stringify(photo))).map(({ id }) => id);
  if (files.photoIndex[photo].path && !files.project.cover) make('of a photo that is shown', (h) => h.command(relocate([move('photo', photo)], shows)));
};
