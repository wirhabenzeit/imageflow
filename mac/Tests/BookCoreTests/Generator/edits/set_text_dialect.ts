// What a text is written in besides Markdown: what the Syntax menu of the Electron app's Inspector does (src/SourceInspector.tsx).
import { ProjectCommandError } from '../../../../../src/project-commands';
import { withTextDialect } from '../../../../../src/source-locations';
import type { ProjectFiles } from '../../../../../src/project';
import { History } from './cases';
import type { EditorCommand, MakeCases } from './cases';

const shows = (book: ProjectFiles, id: string) => book.project.spreads.filter((spread) => JSON.stringify(spread).includes('"text":' + JSON.stringify(id))).map((spread) => spread.id);
const write = (text: string, dialect: string | null): EditorCommand => ({
  op: { op: 'set_text_dialect', text, dialect },
  carryOut({ project }) {
    if (!Object.hasOwn(project.texts, text)) throw new ProjectCommandError('SOURCE_NOT_FOUND', 'Unknown text source ' + text + '.', 0);
    project.texts[text] = withTextDialect(project.texts[text], dialect ?? undefined);
  },
  answer(before, after) {
    const isNew = JSON.stringify(before) !== JSON.stringify(after);
    return { changes: isNew ? ['Syntax changed.'] : [], affectedSpreads: isNew ? shows(before, text) : [], reflow: isNew };
  },
});

export const set_text_dialect: MakeCases = (cases) => {
  const make = (name: string, build: (history: History) => void) => { const history = new History(cases.open()); build(history); cases.addSteps(name, history.steps); };
  // New ones, which no sheet shows.
  const later = (h: History) => h.record({ undoable: false }, ({ project }) => {
    project.texts.own = 'texts/own.md';
    project.texts.linked = { path: '/old/linked.md', linked: true };
    project.texts.vault = { path: '/old/vault.md', linked: true, dialect: 'obsidian', since: 3 } as never;
    project.texts.newer = { path: 'texts/newer.md', dialect: 'of a later version' };
  });
  for (const text of ['own', 'linked', 'vault', 'newer']) make('there and back', (h) => {
    later(h); h.command(write(text, 'obsidian')); h.command(write(text, null)); h.command(write(text, 'some other')); h.undo(); h.undo(); h.undo(); h.redo(); h.redo(); h.redo();
  });
  make('as it is', (h) => { later(h); h.command(write('own', null)); h.command(write('vault', 'obsidian')); });
  // Where a text is stays as it is now, what it is written in goes back.
  make('of a text that is elsewhere since', (h) => {
    later(h); h.command(write('linked', 'obsidian'));
    h.record({ undoable: false }, ({ project }) => { project.texts.linked = { path: 'texts/linked-1/linked.md', dialect: 'obsidian' }; });
    h.undo(); h.redo();
  });
  make('refused', (h) => { h.command(write('no_such_text', 'obsidian')); });
  const files = cases.open().book, shown = Object.keys(files.project.texts).find((id) => shows(files, id).length);
  if (shown && !files.project.cover) make('of a text that is shown', (h) => { h.command(write(shown, 'obsidian')); h.undo(); });
};
