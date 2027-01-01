// The menu of a photo or text box of the sheet, as a right click asks for it (App.tsx, `canvasMenu`): what is done with
// the box's content, which are edits of the page, and what is about its file or the book's panels, which the window
// does (`hostWindow` of mac/web/page-menus.ts).
import { showsInLightroom, showsInPhotos } from '../../../src/asset-menu';
import type { ProjectSummary } from '../../../src/book-summary';
import type { ContextMenuItem, ContextMenuResult } from '../../../src/commands';
import { openInLabel, sourceEntries, sourceProvider } from '../../../src/source-locations';
import type { Turn } from '../../../src/spread';
import { clearEdit, resetCropEdit, turnEdit } from './actions';
import type { BoxPlace, SheetEdit } from './actions';
import type { SheetHost } from './host';

const turns: Partial<Record<string, Turn>> = { 'box-rotate-left': 'left', 'box-rotate-right': 'right',
  'box-flip-horizontal': 'flip-horizontal', 'box-flip-vertical': 'flip-vertical' };

/** The entries for a box and what is in it. `canCrop`: its photo can be selected on the page. */
export function boxMenuItems(summary: ProjectSummary, kind: 'photo' | 'text', source: string | undefined, canCrop: boolean): ContextMenuItem[] {
  const held = source !== undefined;
  const own: ContextMenuItem[] = kind === 'photo' ? ['box-replace-photo',
    { command: 'box-adjust-crop', enabled: held && canCrop }, { command: 'box-reset-crop', enabled: held }, ...(held ? ['box-edit-caption' as const] : []),
    { type: 'separator' },
    ...(['box-rotate-left', 'box-rotate-right', 'box-flip-horizontal', 'box-flip-vertical'] as const).map((command) => ({ command, enabled: held }))]
    : [...(held ? ['box-edit-text' as const] : []), 'box-replace-text'];
  if (!held) return own;
  const entry = kind === 'photo' ? sourceEntries(summary).find(({ key }) => key === 'photo:' + source) : undefined;
  const openIn = kind === 'text' ? summary.sources?.['markdown:' + source]?.openIn : undefined;
  return [...own, { type: 'separator' }, 'asset-preview', 'box-show-assets',
    ...(entry && sourceProvider(entry) === 'lightroom' ? [{ command: 'asset-show-lightroom' as const, enabled: showsInLightroom(summary, entry) }] : []),
    ...(entry && sourceProvider(entry) === 'photos' ? [{ command: 'asset-show-photos' as const, enabled: showsInPhotos(summary, entry) }] : []),
    ...(openIn ? [{ command: 'asset-open-app' as const, label: openInLabel(openIn) }] : []),
    { type: 'separator' }, kind === 'photo' ? 'box-remove-photo' : 'box-remove-text'];
}

/** The edit an entry asks for, of the box as it was when the menu opened. */
export function boxMenuEdit(command: string, at: BoxPlace, name: string): SheetEdit | undefined {
  const by = turns[command];
  if (by) return turnEdit(at, by);
  if (command === 'box-reset-crop') return resetCropEdit(at);
  return command === 'box-remove-photo' || command === 'box-remove-text' ? clearEdit(at, name) : undefined;
}

/** Does what the window has to do for an entry; false for one that is the page's. */
export function takeWindowEntry(host: Pick<SheetHost, 'hostWindow' | 'showMarkdown'>, choice: ContextMenuResult,
  { spread, page, box, kind }: Pick<BoxPlace, 'spread' | 'page' | 'box' | 'kind'>, id: string | undefined): boolean {
  const { hostWindow } = host;
  if (choice.command === 'box-replace-photo' || choice.command === 'box-replace-text') {
    hostWindow.chooseFiles(kind, { spread, box, ...(page ? { page } : {}) });
    return true;
  }
  if (id === undefined) return false;
  const source = { kind, id };
  switch (choice.command) {
    case 'asset-preview': hostWindow.quickLook(source); return true;
    case 'box-show-assets': hostWindow.show(source, 'show-assets'); return true;
    case 'asset-show-lightroom': hostWindow.show(source, 'show-lightroom'); return true;
    case 'asset-show-photos': hostWindow.show(source, 'show-photos'); return true;
    case 'asset-open-app': hostWindow.show(source, 'open-app'); return true;
    case 'box-edit-text':
      void host.showMarkdown({ id }).then((opened) => { if ('error' in opened) hostWindow.notice(opened.error, true); },
        () => hostWindow.notice('Could not open the Markdown editor.', true));
      return true;
    default: return false;
  }
}
