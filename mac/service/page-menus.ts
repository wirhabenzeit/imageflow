// The menus the editor page asks for: `popupMenu` and `showContextMenu` of src/desktop.ts, as the Electron app shows them
// (desktop/main.ts), but shown by the native app. editor-bridge.js puts them on `window.imageflow`.
import { commandState, emptyMenuState } from '../../src/commands';
import type { BookMenuState, ContextMenuItem, ContextMenuResult, DesktopApi, PopupItem } from '../../src/desktop';
import type { PageChannel } from '../../src/page-channel';
import type { AppAsks } from '../../src/page-protocol';

type Item = AppAsks['showMenu']['params']['items'][number];
type Point = { x: number; y: number };

/** A menu stays open as long as the user likes. */
const patience = 60 * 60_000;

/** What the native app has no way to do for the page yet; an entry that does nothing would be worse than none. */
const missing = new Set(['box-replace-photo', 'box-replace-text', 'box-edit-text', 'asset-preview', 'box-show-assets',
  'asset-show-lightroom', 'asset-show-photos', 'asset-open-app', 'book-check']);

/** Without separators at the ends or next to each other. */
function tidy(items: Item[]): Item[] {
  const isLine = (item?: Item) => !!item && item.id === undefined && !item.submenu;
  const single = items.filter((item, at) => !isLine(item) || at > 0 && !isLine(items[at - 1]));
  return isLine(single.at(-1)) ? single.slice(0, -1) : single;
}

const popupItem = (item: PopupItem): Item => item.type === 'separator' ? {}
  : { label: item.label ?? '', enabled: item.enabled !== false, ...(item.submenu ? { submenu: item.submenu.map(popupItem) } : { id: item.id ?? '' }),
    ...(item.checked !== undefined ? { checked: item.checked } : {}), ...(item.toolTip ? { toolTip: item.toolTip } : {}), ...(item.shortcut ? { shortcut: item.shortcut } : {}) };

/** The entries of a context menu, and what each stands for by its id. */
export function commandItems(items: ContextMenuItem[], snapshot?: BookMenuState) {
  const state: BookMenuState = { ...emptyMenuState, ...snapshot, document: true, writable: snapshot?.writable ?? true };
  const results: ContextMenuResult[] = [];
  const build = (items: ContextMenuItem[]): Item[] => tidy(items.flatMap((entry): Item[] => {
    if (typeof entry === 'object' && 'type' in entry) return [{}];
    const request = typeof entry === 'string' ? { command: entry } : entry;
    if (missing.has(request.command)) return [];
    const { label, enabled, checked } = commandState(request.command, state);
    const isChecked = request.checked ?? checked;
    return [{ label: request.label ?? label, enabled: enabled && request.enabled !== false, ...(isChecked !== undefined ? { checked: isChecked } : {}),
      ...(request.items ? { submenu: build(request.items) }
        : { id: String(results.push({ command: request.command, ...(request.value !== undefined ? { value: request.value } : {}) }) - 1) }) }];
  }));
  return { items: build(items), results };
}

export function createPageMenus(channel: Pick<PageChannel, 'request'>): Required<Pick<DesktopApi, 'popupMenu' | 'showContextMenu' | 'spreadCommand'>> {
  async function show(items: Item[], point?: Point) {
    if (!items.length) return null;
    // An app that is closing the window, or gone, shows no menu, and nothing was chosen.
    try { return (await channel.request('showMenu', { items, ...point }, { timeoutMs: patience })).id ?? null; } catch { return null; }
  }
  return {
    popupMenu: (items, point) => show(tidy(items.map(popupItem)), point),
    async showContextMenu(input, snapshot, point) {
      const { items, results } = commandItems(input, snapshot);
      const id = await show(items, point);
      return id === null ? null : results[Number(id)] ?? null;
    },
    // The window says itself what it could not do; one that is gone has nothing to do it with.
    async spreadCommand(command, spread) { await channel.request('spreadCommand', { command, spread }).catch(() => undefined); },
  };
}
