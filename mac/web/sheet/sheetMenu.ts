// The menu of the sheet that is open, as a right click or the menu key asks for it: the window's own commands for the
// spread (New, Duplicate, Move, Swap, Delete), the layouts its place in the book offers, and Check This Spread, which
// the app itself adds where its Book check found something there. The choice leaves the page as it came: the window
// carries the spread commands out, and a layout goes to it as a choice of its Layouts panel would (docs/development/
// native/documents-and-window.md, "Menus of the page").
import { isSpreadCommand } from '../../../src/commands';
import type { ContextMenuItem, ContextMenuResult, SpreadCommandState } from '../../../src/commands';
import type { TemplateInfo } from '../../../src/template-info';
import type { pageSequence } from '../../../src/format';
import { editorLayoutPreviews, editorLayoutTarget } from '../../../src/layouts';
import { coverInstance } from '../../../src/project';
import type { PageSide, SpreadState } from '../../../src/project';
import { spreadCommandState } from '../../../src/spread-commands';
import type { SheetHost } from './host';

type Book = { spreads: SpreadState[]; template: TemplateInfo; sequence?: ReturnType<typeof pageSequence> };

/** Which of its spread's commands a sheet can take: none while an editor is open on it, as the keys are the editor's. */
export function sheetCommands(book: Book, sheet: SpreadState, { isCover = false, isEditing = false } = {}): SpreadCommandState {
  const state = spreadCommandState(book, sheet, [sheet.id], isCover);
  return isEditing ? Object.fromEntries(Object.keys(state).map((id) => [id, false])) as SpreadCommandState : state;
}

/** The entries of the sheet's menu, with the layouts it offers and the page each is for. The cover has none. */
export function sheetMenuItems(template: TemplateInfo, spread: string, sheet: SpreadState, at: number, count: number,
  can: SpreadCommandState, side?: PageSide): { items: ContextMenuItem[]; layouts: { value: string; page?: PageSide }[] } | undefined {
  if (spread === coverInstance) return undefined;
  const choices = editorLayoutPreviews(template.spreads, sheet, template.layoutFamilies ?? {}, template.format, { index: at, count }, side);
  const current = sheet.split ? sheet.pages?.[side ?? 'left']?.definition : sheet.definition;
  return {
    items: ['add-spread', 'duplicate-spread',
      { type: 'separator' }, 'move-spread-up', 'move-spread-down', 'move-spread-start', 'move-spread-end',
      ...(can['swap-pages'] ? ['swap-pages' as const] : []),
      ...(choices.length > 1 ? [{ type: 'separator' as const }, { command: 'change-layout' as const,
        items: choices.map((value) => ({ command: 'change-layout' as const, value,
          label: template.spreads[value].label, checked: value === current })) }] : []),
      { type: 'separator' }, 'delete-spread'],
    layouts: choices.flatMap((value) => {
      const { page } = editorLayoutTarget(template.spreads, value, template.format, { index: at, count }, side);
      return [{ value, ...(page ? { page } : {}) }];
    }),
  };
}

/** What the menu's answer does: the window carries out both kinds of choice, on the book as it is by then. */
export function takeSheetMenu(host: SheetHost, spread: string, layouts: { value: string; page?: PageSide }[],
  choice: ContextMenuResult | null): void {
  if (!choice) return;
  const layout = layouts.find(({ value }) => choice.command === 'change-layout' && choice.value === value);
  if (layout) host.hostWindow.chooseLayout(spread, layout.value, layout.page);
  else if (isSpreadCommand(choice.command)) void host.spreadCommand(choice.command, spread);
}
