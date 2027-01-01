// The entries of the menus that a page asks the app to show, and what the app's own commands for a spread are called there. The menu bar and its shortcuts are the app's (mac/Sources/App).
export const spreadCommands = ['add-spread', 'duplicate-spread', 'move-spread-up', 'move-spread-down', 'delete-spread', 'move-spread-start', 'move-spread-end', 'swap-pages'] as const;
export type SpreadCommand = typeof spreadCommands[number];
export function isSpreadCommand(id: string): id is SpreadCommand {
  return (spreadCommands as readonly string[]).includes(id);
}

const labels = {
  'add-spread': 'New Spread',
  'duplicate-spread': 'Duplicate Spread',
  'delete-spread': 'Delete Spread',
  'move-spread-up': 'Move Up',
  'move-spread-down': 'Move Down',
  'move-spread-start': 'Move to Start',
  'move-spread-end': 'Move to End',
  'swap-pages': 'Swap Pages',
  'change-layout': 'Change Layout',
  'asset-preview': 'Quick Look',
  'asset-reveal': 'Show in Finder',
  'asset-open': 'Edit in Default App',
  // Open in the app that owns a linked text (`SourceStatus.openIn`): a menu names the app in the item's label.
  'asset-open-app': 'Open in App',
  'asset-show-lightroom': 'Show in Lightroom Classic',
  'asset-show-photos': 'Show in Photos',
  // From disk, as Choose Markdown File… for a text. Replace Photo… in the photo's bar picks among the book's photos.
  'box-replace-photo': 'Choose Photo File…',
  'box-adjust-crop': 'Adjust Crop',
  'box-reset-crop': 'Reset Crop',
  'box-edit-caption': 'Edit Caption…',
  'box-rotate-left': 'Rotate Left',
  'box-rotate-right': 'Rotate Right',
  'box-flip-horizontal': 'Flip Horizontally',
  'box-flip-vertical': 'Flip Vertically',
  'box-remove-photo': 'Remove Photo',
  'box-edit-text': 'Edit Text…',
  'box-replace-text': 'Choose Markdown File…',
  'box-remove-text': 'Remove Text',
  'box-show-assets': 'Show in Assets',
} as const;
export type MenuCommand = keyof typeof labels;
export const commandLabel = (id: MenuCommand): string => labels[id];

/** Which of the spread commands a sheet can take (src/spread-commands.ts). */
export type SpreadCommandState = Record<SpreadCommand, boolean>;

export type ContextMenuItem = MenuCommand | { type: 'separator' } |
  { command: MenuCommand; value?: string; label?: string; enabled?: boolean; checked?: boolean; items?: ContextMenuItem[] };
export type ContextMenuResult = { command: MenuCommand; value?: string };
