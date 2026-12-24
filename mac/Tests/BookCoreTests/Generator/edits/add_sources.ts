// The TypeScript rules have no operation for an import: here it is what the Electron app does with photos that are no
// files (`addProvided` of desktop/project.ts) and with files (`addFile`), with the words it tells the user.
import { addFile, addProvided } from '../../../../../desktop/project';
import type { ImportCounts } from '../../../../../src/desktop';
import { importFeedback } from '../../../../../src/import-feedback';
import type { PhotoLocator } from '../../../../../src/source-locator';
import { History } from './cases';
import type { EditorCommand, MakeCases } from './cases';

const operation = (locators: readonly PhotoLocator[]) => ({ op: 'add_sources', kind: 'photo', sources: locators.map(({ provider, ...place }) => ({ [provider]: place })) });
const add = (...locators: PhotoLocator[]): EditorCommand => {
  let counts: ImportCounts, imported: string[];
  return {
    op: operation(locators), changesSources: true,
    carryOut(files) { addProvided(files, locators, counts = { photos: 0, texts: 0, files: 0, skipped: 0, failed: 0 }, imported = []); },
    answer() {
      const words = importFeedback(imported.length, counts);
      return { changes: counts.photos ? [words] : [], ...(counts.photos ? {} : { unchanged: [words] }), affectedSpreads: [], reflow: false };
    },
  };
};

type Imported = Parameters<typeof addFile>[1];
type PassedOver = Partial<Pick<ImportCounts, 'existing' | 'skipped' | 'failed'>>;
/** An import of files, which the app has looked at and copied before it comes to the lists; with photos of a library it is one step. */
const addFiles = (files: Imported[], passedOver?: PassedOver, locators: PhotoLocator[] = []): EditorCommand => {
  let counts: ImportCounts, imported: string[];
  return {
    op: { op: 'add_sources', ...(locators.length ? { sources: operation(locators).sources } : {}),
      files: files.map(({ kind, id, path, linked, title, dialect }) => ({ kind: kind === 'markdown' ? 'text' : kind, id, path, ...(linked ? { linked } : {}), title, ...(dialect ? { dialect } : {}) })), ...(passedOver ? { passedOver } : {}) },
    changesSources: true,
    carryOut(book) {
      addProvided(book, locators, counts = { photos: 0, texts: 0, files: 0, skipped: 0, failed: 0, ...passedOver }, imported = []);
      for (const file of files) {
        addFile(book, file);
        counts[file.kind === 'photo' ? 'photos' : file.kind === 'markdown' ? 'texts' : 'files']++;
      }
    },
    answer() {
      const count = counts.photos + counts.texts + counts.files, words = importFeedback(count + (counts.existing ?? 0), counts);
      return { changes: count ? [words] : [], ...(count ? {} : { unchanged: [words] }), affectedSpreads: [], reflow: false };
    },
  };
};
const file = (kind: Imported['kind'], n: number, more: Partial<Imported> = {}): Imported => {
  const id = { photo: 'ph-', markdown: 'tx-', file: 'fl-' }[kind] + '6a0d2d52-' + String(n).padStart(3, '0'), name = { photo: 'Söng Kul.jpg', markdown: 'Notes.md', file: 'track.gpx' }[kind];
  return { kind, id, linked: false, title: name.replace(/\..*/, ''), path: more.linked ? '/Volumes/Ä “x”/' + name : { photo: 'photos/', markdown: 'texts/', file: 'files/' }[kind] + id + '-' + name, ...more };
};

const catalog = 'C0FFEE00-0000-4000-8000-00000000000A', uuid = (n: number) => '6A0D2D52-0D4E-4B1E-9B9B-' + String(n).padStart(12, '0');
const lightroom = (n: number, name?: string): PhotoLocator => ({ provider: 'lightroom', catalog, uuid: uuid(n), ...(name ? { name } : {}) });
const photos = (n: number, more: { local?: string; name?: string } = {}): PhotoLocator => ({ provider: 'photos', cloud: 'CLOUD-' + n + ':001:Ab', ...more });

export const add_sources: MakeCases = (cases) => {
  const make = (name: string, build: (history: History) => void) => { const history = new History(cases.open()); build(history); cases.addSteps(name, history.steps); };
  const title = { op: 'set_title', title: 'Another title' };
  make('of Lightroom', (h) => { h.command(add(lightroom(1, 'one.ARW'), lightroom(2))); h.undo(); h.redo(); });
  make('of Photos', (h) => { h.command(add(photos(1, { local: 'LOCAL-1/L0/001', name: 'one.HEIC' }), photos(2, { local: 'LOCAL-2/L0/001' }), photos(3))); h.undo(); h.redo(); });
  // The same photo again, also as another program may write its catalog and UUID. The name in Photos is taken as it is.
  make('again', (h) => {
    h.command(add(lightroom(1), lightroom(1, 'again.ARW'), photos(1)));
    h.command(add({ provider: 'lightroom', catalog: catalog.toLowerCase(), uuid: uuid(1).toLowerCase() }, photos(1, { local: 'LOCAL-9/L0/001' })));
    h.command(add(lightroom(1)));
    h.command(add(lightroom(1), photos(1), photos(2)));
    h.undo(); h.undo(); h.redo();
  });
  make('among other edits', (h) => {
    h.apply([title]); h.command(add(lightroom(1, 'one.ARW'))); h.apply([{ ...title, title: 'A third title' }]); h.command(add(photos(1)));
    h.undo(); h.undo(); h.undo(); h.undo(); h.redo(); h.redo(); h.redo();
  });
  // What came since stays listed.
  make('and one that came since', (h) => {
    h.command(add(lightroom(1), lightroom(2)));
    h.record({ undoable: false }, (files) => { files.photoIndex.later = { path: 'photos/later.jpg' }; });
    h.undo(); h.redo(); h.undo();
  });
  // Files, copied or linked, and what the import had to leave out.
  const all = [file('photo', 1), file('photo', 2, { linked: true }), file('markdown', 3), file('markdown', 4, { linked: true }), file('markdown', 5, { dialect: 'obsidian' }), file('markdown', 6, { linked: true, dialect: 'obsidian' }), file('file', 7), file('file', 8, { linked: true })];
  make('of files', (h) => { h.command(addFiles(all)); h.undo(); h.redo(); });
  for (const one of all) make('of one file', (h) => { h.command(addFiles([one])); h.undo(); });
  make('of files and photos', (h) => {
    h.command(addFiles([file('photo', 1), file('file', 2)], { existing: 1, skipped: 3, failed: 1 }, [photos(1, { name: 'one.HEIC' }), photos(1), lightroom(1)]));
    h.apply([title]); h.undo(); h.undo(); h.redo(); h.redo();
  });
  const left: PassedOver[] = [{}, { existing: 1 }, { existing: 2, skipped: 1 }, { skipped: 1 }, { skipped: 2 }, { failed: 1 }, { failed: 2, skipped: 1, existing: 1 }];
  make('of nothing', (h) => { for (const counts of left) h.command(addFiles([], counts)); });
  make('of files that came since', (h) => {
    h.command(addFiles([file('markdown', 1), file('file', 2)]));
    h.record({ undoable: false }, (files) => { files.project.texts.later = 'texts/later.md'; });
    h.undo(); h.redo();
  });
};
