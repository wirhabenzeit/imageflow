import type { BookMenuState } from './desktop';
import { showsProperty } from './photo-view';
import { propertySpec } from './source-properties';

type Spec = { label: string | ((state: BookMenuState) => string); accelerator?: string; registerAccelerator?: boolean;
  enabled: (state: BookMenuState) => boolean; checked?: (state: BookMenuState) => boolean };
const book = (s: BookMenuState) => s.document && !s.busy;
const writable = (s: BookMenuState) => book(s) && s.writable;
const spread = (id: keyof BookMenuState['enabled']) => (s: BookMenuState) => writable(s) && !s.editing && !!s.enabled[id];
// The canvas shows the cover with the spreads, so its layout and zoom apply whichever sheet is selected.
const interior = (s: BookMenuState) => s.document;
const presentable = (s: BookMenuState) => !!s.document && s.canPresent !== false;
// A mark of a provider's library on the thumbnails (ADR 0014): its spec names it and says whether it shows by default.
const property = (id: string): Spec => {
  const spec = propertySpec(id)!;
  return { label: spec.viewLabel, enabled: book, checked: (s) => showsProperty(s.photoView, spec) };
};
export const commandRegistry = {
  // After a sync pull replaced the book, its earlier steps cannot be undone (LOG-089): the menu says why.
  undo: { label: s => s.history?.undo ? 'Undo ' + s.history.undo : s.history?.reset === 'sync-pull' ? 'Can’t Undo After Sync' : 'Undo', accelerator: 'CmdOrCtrl+Z', enabled: s => writable(s) && !!s.history?.undo },
  redo: { label: s => s.history?.redo ? 'Redo ' + s.history.redo : 'Redo', accelerator: 'CmdOrCtrl+Shift+Z', enabled: s => writable(s) && !!s.history?.redo },
  export: { label: s => s.view === 'cover' ? 'Export Cover PDF…' : s.view === 'content' ? 'Export Content PDF…' : 'Export PDF…',
    accelerator: 'CmdOrCtrl+E', enabled: s => book(s) && s.canExport },
  'export-proof': { label: 'Export Proof…', accelerator: 'CmdOrCtrl+Alt+E', enabled: s => book(s) && !!s.canProof },
  'save-copy': { label: 'Duplicate…', accelerator: 'CmdOrCtrl+Shift+S', enabled: writable },
  'rename-book': { label: 'Rename File…', enabled: writable },
  'move-book': { label: 'Move To…', enabled: writable },
  'reveal-book': { label: 'Show in Finder', enabled: s => s.document },
  'revert-opened': { label: 'Last Opened', enabled: writable },
  // Reads the book again as its files are now, for a change made outside ImageFlow that it did not take by itself.
  reload: { label: 'Version on Disk', enabled: book },
  import: { label: 'Import…', accelerator: 'CmdOrCtrl+Shift+I', enabled: writable },
  'import-lightroom': { label: 'Import Selected from Lightroom Classic…', enabled: writable },
  'import-photos': { label: 'Import from Photos…', enabled: writable },
  // A setting of the book for what it imports from now on, not a command on the assets it holds.
  'copy-assets': { label: 'Copy Imported Files into Book', enabled: writable, checked: s => s.importMode !== 'link' },
  'manage-sources': { label: 'Manage Assets…', enabled: book },
  'add-spread': { label: 'New Spread', accelerator: 'CmdOrCtrl+Shift+N', enabled: spread('add-spread') },
  'duplicate-spread': { label: s => (s.selectionCount ?? 1) > 1 ? 'Duplicate ' + s.selectionCount + ' Spreads' : 'Duplicate Spread', accelerator: 'CmdOrCtrl+D', enabled: spread('duplicate-spread') },
  'delete-spread': { label: s => (s.selectionCount ?? 1) > 1 ? 'Delete ' + s.selectionCount + ' Spreads' : 'Delete Spread', accelerator: 'Backspace', registerAccelerator: false, enabled: spread('delete-spread') },
  'move-spread-up': { label: 'Move Up', accelerator: 'Alt+CmdOrCtrl+Up', enabled: spread('move-spread-up') },
  'move-spread-down': { label: 'Move Down', accelerator: 'Alt+CmdOrCtrl+Down', enabled: spread('move-spread-down') },
  'move-spread-start': { label: 'Move to Start', enabled: spread('move-spread-start') },
  'move-spread-end': { label: 'Move to End', enabled: spread('move-spread-end') },
  'swap-pages': { label: 'Swap Pages', enabled: spread('swap-pages') },
  'book-check': { label: 'Check Book', accelerator: 'CmdOrCtrl+Shift+K', enabled: s => s.document },
  sidebar: { label: s => s.sidebar ? 'Hide Sidebar' : 'Show Sidebar', accelerator: 'Ctrl+Command+S', enabled: s => s.document },
  inspector: { label: s => s.inspector ? 'Hide Inspector' : 'Show Inspector', accelerator: 'Alt+CmdOrCtrl+I', enabled: s => s.document },
  sources: { label: s => s.sources ? 'Hide Assets' : 'Show Assets', accelerator: 'Alt+CmdOrCtrl+3', enabled: s => s.document },
  'toggle-focus-mode': { label: 'Focus Mode', accelerator: 'CmdOrCtrl+Alt+0', enabled: s => s.document, checked: s => !!s.focusMode },
  'layout-vertical': { label: 'Vertical', enabled: interior, checked: s => s.layout?.mode !== 'grid' },
  'layout-grid': { label: 'Grid', enabled: interior, checked: s => s.layout?.mode === 'grid' },
  'grid-columns': { label: 'Columns', enabled: s => interior(s) && s.layout?.mode === 'grid' },
  guides: { label: 'Show Guides', enabled: s => s.document, checked: s => !!s.guides },
  // The cover's place on the canvas and in the spread list. A hidden cover is still checked and exported.
  cover: { label: 'Show Cover', enabled: s => s.document && s.coverShown !== undefined, checked: s => s.coverShown === true },
  'zoom-actual': { label: 'Actual Size', accelerator: 'CmdOrCtrl+0', enabled: interior },
  // Fit is zoom 1: there is nothing to return to while the canvas already fits.
  'zoom-fit': { label: 'Zoom to Fit', accelerator: 'CmdOrCtrl+9', enabled: s => interior(s) && (s.zoom ?? 1) !== 1 },
  'zoom-in': { label: 'Zoom In', accelerator: 'CmdOrCtrl+Plus', enabled: s => interior(s) && (s.zoom ?? 1) < 3 },
  'zoom-out': { label: 'Zoom Out', accelerator: 'CmdOrCtrl+-', enabled: s => interior(s) && (s.zoom ?? 1) > .3 },
  // With the cover selected, presentation starts at the cover. Not while an editor is open on the page, as the toolbar's button.
  presentation: { label: 'Presentation', accelerator: 'Shift+W', registerAccelerator: false, enabled: presentable },
  'presentation-start': { label: 'Present from Beginning', accelerator: 'Alt+Shift+W', registerAccelerator: false, enabled: presentable },
  'photos-sort-capture': { label: 'Capture Time', enabled: book, checked: s => !s.photoView || s.photoView.sort === 'capture' },
  'photos-sort-name': { label: 'Name', enabled: book, checked: s => s.photoView?.sort === 'name' },
  'photos-sort-import': { label: 'Import Order', enabled: book, checked: s => s.photoView?.sort === 'import' },
  'photos-group-none': { label: 'None', enabled: book, checked: s => !s.photoView || s.photoView.group === 'none' },
  'photos-group-day': { label: 'By Day', enabled: book, checked: s => s.photoView?.group === 'day' },
  'photos-gap-30': { label: '30 Minutes', enabled: book, checked: s => s.photoView?.group === 'gap' && s.photoView.gapMinutes === 30 },
  'photos-gap-120': { label: '2 Hours', enabled: book, checked: s => s.photoView?.group === 'gap' && s.photoView.gapMinutes === 120 },
  'photos-gap-360': { label: '6 Hours', enabled: book, checked: s => s.photoView?.group === 'gap' && s.photoView.gapMinutes === 360 },
  'photos-gap-custom': { label: 'Custom…', enabled: book },
  'photos-show-time': { label: 'Show Capture Time', enabled: book, checked: s => !!s.photoView?.showTime },
  'photos-show-source': { label: 'Show Source Indicators', enabled: book, checked: s => s.photoView?.showSource !== false },
  'photos-show-lightroom-rating': property('lightroom:rating'),
  'photos-show-lightroom-flag': property('lightroom:flag'),
  'photos-show-lightroom-color': property('lightroom:color'),
  'photos-show-photos-favorite': property('photos:favorite'),
  'change-layout': { label: 'Change Layout', enabled: writable },
  'asset-preview': { label: 'Quick Look', enabled: book, accelerator: 'Space', registerAccelerator: false },
  'asset-place': { label: s => s.view === 'cover' ? 'Place on Cover' : 'Place on Current Spread', enabled: writable },
  'asset-placements': { label: 'Show Placements', enabled: book },
  'asset-rename': { label: 'Rename…', enabled: writable },
  'asset-place-file': { label: 'Choose Files in a Spread’s Settings', enabled: () => false },
  'asset-jump': { label: 'Go to Spread', enabled: book },
  'asset-reveal': { label: 'Show in Finder', enabled: book },
  'asset-open': { label: 'Edit in Default App', enabled: book },
  // Open in the app that owns a linked text (`SourceStatus.openIn`): a menu names the app in the item's label.
  'asset-open-app': { label: 'Open in App', enabled: book },
  'asset-copy': { label: 'Copy into Book…', enabled: writable },
  'asset-remove': { label: 'Remove from Book', enabled: writable },
  'asset-locate': { label: 'Locate…', enabled: writable },
  'asset-locate-folder': { label: 'Locate Folder…', enabled: writable },
  'asset-retry': { label: 'Retry', enabled: book },
  'asset-refresh': { label: 'Refresh from Lightroom Classic', enabled: book },
  'asset-show-lightroom': { label: 'Show in Lightroom Classic', enabled: book },
  'asset-show-photos': { label: 'Show in Photos', enabled: book },
  'asset-launch': { label: 'Open Lightroom Classic', enabled: book },
  'asset-allow': { label: 'Allow Access to Photos…', enabled: book },
  // From disk, as Choose Markdown File… for a text. Replace Photo… in the photo's bar picks among the book's photos.
  'box-replace-photo': { label: 'Choose Photo File…', enabled: writable },
  'box-adjust-crop': { label: 'Adjust Crop', enabled: writable },
  'box-reset-crop': { label: 'Reset Crop', enabled: writable },
  'box-edit-caption': { label: 'Edit Caption…', enabled: writable },
  'box-rotate-left': { label: 'Rotate Left', enabled: writable },
  'box-rotate-right': { label: 'Rotate Right', enabled: writable },
  'box-flip-horizontal': { label: 'Flip Horizontally', enabled: writable },
  'box-flip-vertical': { label: 'Flip Vertically', enabled: writable },
  'box-remove-photo': { label: 'Remove Photo', enabled: writable },
  'box-edit-text': { label: 'Edit Text…', enabled: book },
  'box-replace-text': { label: 'Choose Markdown File…', enabled: writable },
  'box-remove-text': { label: 'Remove Text', enabled: writable },
  'box-show-assets': { label: 'Show in Assets', enabled: book },
  'template-export': { label: 'Export…', enabled: s => !s.busy },
  'template-remove': { label: 'Move to Trash', enabled: s => !s.busy },
  'template-reveal': { label: 'Show in Finder', enabled: s => !s.busy },
  'template-new': { label: 'New Book from Template', enabled: s => !s.busy },
  'reset-defaults': { label: 'Reset to Template Defaults', enabled: writable },
  'issue-jump': { label: 'Go to Spread', enabled: book },
  'issue-copy': { label: 'Copy Message', enabled: s => !s.busy },
} satisfies Record<string, Spec>;
export type RegisteredCommand = keyof typeof commandRegistry;
/**
 * Group Photos in the menu bar is two radio groups, None and By Day, and the time gaps below them, and a radio group
 * always has one item checked. Each group therefore ends in a hidden item, named here with the group's commands, which
 * is checked while none of them is: a time gap for the first group, another grouping or a custom gap for the second.
 */
export const photoGroupRadios = {
  'photos-group-rest': ['photos-group-none', 'photos-group-day'],
  'photos-gap-rest': ['photos-gap-30', 'photos-gap-120', 'photos-gap-360'],
} as const satisfies Record<string, readonly RegisteredCommand[]>;
/** Whether the hidden item of a Group Photos radio group is the one checked. */
export const photoGroupRests = (id: keyof typeof photoGroupRadios, state: BookMenuState) => !photoGroupRadios[id].some((command) => commandRegistry[command].checked(state));
/**
 * A book's other windows share its menu bar. Most commands change what the book window shows, or ask in it, so they
 * are the book window's alone. The Assets window has its own history and its own view of the photos; from any of them
 * the book can be shown in Finder and its assets managed.
 */
function reaches(id: RegisteredCommand, from: BookMenuState['window']) {
  if (!from || id === 'reveal-book' || id === 'manage-sources') return true;
  return from === 'assets' && (id === 'undo' || id === 'redo' || id.startsWith('photos-'));
}
export function commandState(id: RegisteredCommand, state: BookMenuState) {
  const spec: Spec = commandRegistry[id];
  return { id, label: typeof spec.label === 'function' ? spec.label(state) : spec.label,
    accelerator: spec.accelerator, registerAccelerator: spec.registerAccelerator, enabled: spec.enabled(state) && reaches(id, state.window), checked: spec.checked?.(state) };
}
export const emptyMenuState: BookMenuState = { document: false, writable: false, busy: false, editing: false, textEditing: false,
  canExport: false, enabled: { 'add-spread': false, 'duplicate-spread': false, 'delete-spread': false, 'move-spread-up': false, 'move-spread-down': false,
    'move-spread-start': false, 'move-spread-end': false, 'swap-pages': false } };
// The label of a command, for a popup that offers the same action. Only for a label that does not depend on the book:
// one that does has no state to follow here.
type FixedLabelCommand = { [K in RegisteredCommand]: (typeof commandRegistry)[K]['label'] extends string ? K : never }[RegisteredCommand];
export const commandLabel = (id: FixedLabelCommand): string => commandRegistry[id].label;
