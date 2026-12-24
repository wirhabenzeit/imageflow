// The TypeScript rules have no operation for an import: here it is what the Electron app does with photos that are no
// files (`addProvided` of desktop/project.ts), with the words it tells the user.
import { addProvided } from '../../../../../desktop/project';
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
};
