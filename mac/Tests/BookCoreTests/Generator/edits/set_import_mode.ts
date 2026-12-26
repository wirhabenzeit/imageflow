// Whether imports copy or link: what the Electron app's menu command Copy Imported Files into Book does (`copy-assets` of src/App.tsx).
import type { ProjectFiles } from '../../../../../src/project';
import { History } from './cases';
import type { EditorCommand, MakeCases } from './cases';

type Mode = NonNullable<ProjectFiles['project']['importMode']>;
const choose = (mode: Mode): EditorCommand => ({
  op: { op: 'set_import_mode', mode },
  carryOut({ project }) { if ((project.importMode ?? 'copy') !== mode) project.importMode = mode; },
  answer(before) {
    const isNew = (before.project.importMode ?? 'copy') !== mode;
    return { changes: isNew ? [mode === 'copy' ? 'Imported files are copied into the book.' : 'Imported files stay where they are.'] : [], affectedSpreads: [], reflow: false };
  },
});

export const set_import_mode: MakeCases = (cases) => {
  const make = (name: string, build: (history: History) => void) => { const history = new History(cases.open()); build(history); cases.addSteps(name, history.steps); };
  make('link', (h) => { h.command(choose('link')); h.undo(); h.redo(); });
  make('there and back', (h) => { h.command(choose('link')); h.command(choose('copy')); h.undo(); h.undo(); h.redo(); h.redo(); });
  make('as it is', (h) => { h.command(choose('copy')); h.command(choose('link')); h.command(choose('link')); h.undo(); });
  make('among other edits', (h) => { h.apply([{ op: 'set_title', title: 'Another title' }]); h.command(choose('link')); h.apply([{ op: 'set_title', title: 'A third title' }]); h.undo(); h.undo(); h.undo(); h.redo(); });
};
