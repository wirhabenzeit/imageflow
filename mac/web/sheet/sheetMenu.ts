// The menu of the sheet that is open, as a right click or the menu key asks for it: the window's own commands for the
// spread (New, Duplicate, Move, Swap, Delete), the layouts its place in the book offers, and Check This Spread, which
// the app itself adds where its Book check found something there. The choice leaves the page as it came: the window
// carries the spread commands out, and a layout goes to it as a choice of its Layouts panel would (docs/development/
// native/documents-and-window.md, "Menus of the page").
import { commandState, emptyMenuState } from '../../../src/commands';
import type { BookMenuState, ContextMenuItem, ContextMenuResult, SpreadCommand, TemplateInfo } from '../../../src/desktop';
import type { pageSequence } from '../../../src/format';
import { editorLayoutPreviews, editorLayoutTarget } from '../../../src/layouts';
import { coverInstance } from '../../../src/project';
import type { PageSide, SpreadState } from '../../../src/project';
import { isSpreadCommand, spreadCommandState } from '../../../src/spread-commands';
import type { SheetHost } from './host';

type Book = { spreads: SpreadState[]; template: TemplateInfo; sequence?: ReturnType<typeof pageSequence> };

/** What the menu may do with the sheet, as the Book menu's state says of it (App.tsx, `targetSpreadState`). */
export function sheetMenuState(book: Book, sheet: SpreadState, writable: boolean, cover = false): BookMenuState {
  const { enabled, selectionCount } = spreadCommandState(book, sheet, [sheet.id], cover);
  return { ...emptyMenuState, document: true, writable, enabled, selectionCount, editing: false, selectedSpread: sheet.id };
}

/** The entries of the sheet's menu, with the layouts it offers and the page each is for. The cover has none. */
export function sheetMenuItems(template: TemplateInfo, spread: string, sheet: SpreadState, at: number, count: number,
  state: BookMenuState, side?: PageSide): { items: ContextMenuItem[]; layouts: { value: string; page?: PageSide }[] } | undefined {
  if (spread === coverInstance) return undefined;
  const choices = editorLayoutPreviews(template.spreads, sheet, template.layoutFamilies ?? {}, template.format, { index: at, count }, side);
  const current = sheet.split ? sheet.pages?.[side ?? 'left']?.definition : sheet.definition;
  return {
    items: ['add-spread', 'duplicate-spread',
      { type: 'separator' }, 'move-spread-up', 'move-spread-down', 'move-spread-start', 'move-spread-end',
      ...(commandState('swap-pages', state).enabled ? ['swap-pages' as const] : []),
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
  else if (isSpreadCommand(choice.command)) void host.spreadCommand(choice.command as SpreadCommand, spread);
}
