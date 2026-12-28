// The menus of the sheet editor and what it leaves to its window. The menus are described as the Electron app's are (`showContextMenu` of
// src/desktop.ts, desktop/main.ts), but the native app shows them.
import { commandState, emptyMenuState } from '../../src/commands';
import type { BookMenuState, ContextMenuItem, ContextMenuResult, DesktopApi, SpreadCommand } from '../../src/desktop';
import type { PageChannel } from '../../src/page-channel';
import type { AppAsks } from '../../src/page-protocol';

type Item = AppAsks['showMenu']['params']['items'][number];
type Action = AppAsks['sourceAction']['params']['action'];
type Source = { kind: 'photo' | 'text'; id: string };

/** A menu stays open as long as the user likes. */
const patience = 60 * 60_000;

/** What the native app has no way to do for the page yet; an entry that does nothing would be worse than none. */
const missing = new Set(['book-check']);

/** Without separators at the ends or next to each other. */
function tidy(items: Item[]): Item[] {
  const isLine = (item?: Item) => !!item && item.id === undefined && !item.submenu;
  const single = items.filter((item, at) => !isLine(item) || at > 0 && !isLine(items[at - 1]));
  return isLine(single.at(-1)) ? single.slice(0, -1) : single;
}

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

/** What the page leaves to its window, which tells the user what it could not do. */
export type HostWindow = {
  arrowKey(key: AppAsks['arrowKey']['params']['key']): void;
  /** The guides of the spreads and of the cover, and what the cover's sheet is called, for the window's canvas. */
  canvasInfo(info: AppAsks['canvasInfo']['params']): void;
  notice(text: string, isError: boolean): void;
  quickLook(source: Source): void;
  /** Shows it in the asset panel or its library, or opens it in the app it is linked from. */
  show(source: Source, action: Action): void;
  /** A layout for a spread, or for one of its pages: the app changes the book as for a choice in its Layouts panel. */
  chooseLayout(spread: string, layout: string, page?: 'left' | 'right'): void;
  /** Files from the disk for a box. */
  chooseFiles(kind: Source['kind'], target: { spread: string; box: string; page?: 'left' | 'right' }): void;
};

export function createHostWindow(channel: Pick<PageChannel, 'request'>): Pick<DesktopApi, 'showMarkdown' | 'sourceAction'> & { hostWindow: HostWindow } {
  const unanswered = 'ImageFlow did not answer. Try again.';
  const act = (action: Action, { kind, id }: Source) =>
    channel.request('sourceAction', { action, kind, id }).then(({ error }) => error, () => unanswered);
  const hostWindow: HostWindow = {
    arrowKey: (key) => { channel.request('arrowKey', { key }).catch(() => undefined); },
    canvasInfo: (info) => { channel.request('canvasInfo', info).catch(() => undefined); },
    // In a message's size: words of a template can be any length.
    notice: (text, isError) => { channel.request('showNotice', { text: text.slice(0, 2000), isError }).catch(() => undefined); },
    quickLook: (source) => hostWindow.show(source, 'quick-look'),
    show: (source, action) => { void act(action, source).then((error) => { if (error) hostWindow.notice(error, true); }); },
    chooseLayout: (spread, layout, page) => {
      channel.request('chooseLayout', { spread, layout, ...(page ? { page } : {}) }).catch(() => hostWindow.notice(unanswered, true));
    },
    chooseFiles: (kind, { spread, box, page }) => {
      channel.request('chooseFiles', { kind, spread, box, ...(page ? { page } : {}) }).catch(() => hostWindow.notice(unanswered, true));
    },
  };
  return {
    hostWindow,
    async showMarkdown(request) {
      const error = 'id' in request ? await act('edit', { kind: 'text', id: request.id }) : 'Not available in the native editor yet.';
      return error ? { error } : { value: undefined };
    },
    async sourceAction(request) {
      const key = 'key' in request ? request.key : undefined, id = key?.startsWith('markdown:') ? key.slice('markdown:'.length) : undefined;
      const { action } = request;
      if (id === undefined || action !== 'open' && action !== 'open-app' && action !== 'reveal') return { error: 'Not available in the native editor yet.' };
      const error = await act(action, { kind: 'text', id });
      // The book is as it was, and those that ask for this read no more than `error`.
      return error ? { error } : { value: {} as never };
    },
  };
}

export function createPageMenus(channel: Pick<PageChannel, 'request'>) {
  return {
    /** Shows a menu at the pointer, and answers with the entry that was chosen. */
    async showContextMenu(input: ContextMenuItem[], snapshot?: BookMenuState): Promise<ContextMenuResult | null> {
      const { items, results } = commandItems(input, snapshot);
      if (!items.length) return null;
      const isSheet = results.some(({ command }) => command === 'delete-spread');
      // An app that is closing the window, or gone, shows no menu, and nothing was chosen.
      const { id } = await channel.request('showMenu', { items, ...(isSheet ? { sheet: true } : {}) }, { timeoutMs: patience }).catch(() => ({ id: undefined }));
      return id === undefined ? null : results[Number(id)] ?? null;
    },
    /** The window says itself what it could not do; one that is gone has nothing to do it with. */
    async spreadCommand(command: SpreadCommand, spread: string) { await channel.request('spreadCommand', { command, spread }).catch(() => undefined); },
  };
}
