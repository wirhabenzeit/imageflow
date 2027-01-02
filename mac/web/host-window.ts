// What the sheet editor leaves to its window: menus, keys, files, what is said to the user, and what is shown elsewhere. The page says what was clicked or
// pressed; what follows from it is the app's (mac/Sources/App/EditorBridge+Page.swift).
import type { TextHost } from '../../src/page-hosts';
import type { PageChannel } from '../../src/page-channel';
import type { AppAsks } from '../../src/page-protocol';
import type { BoxAt } from './sheet/view';

type Action = AppAsks['sourceAction']['params']['action'];
type Source = { kind: 'photo' | 'text'; id: string };

/** What the page leaves to its window, which tells the user what it could not do. */
export type HostWindow = {
  /** The menu of a box or of the sheet, at the pointer. */
  contextMenu(menu: AppAsks['contextMenu']['params']): void;
  canvasKey(key: AppAsks['canvasKey']['params']['key'], spread: string): void;
  /** The field of the caption of the photo in a box. */
  editCaption(at: BoxAt): void;
  /** The guides of the spreads and of the cover, and what the cover's sheet is called, for the window's canvas. */
  canvasInfo(info: AppAsks['canvasInfo']['params']): void;
  notice(text: string, isError: boolean): void;
  quickLook(source: Source): void;
  /** Shows it in the asset panel or its library, or opens it in the app it is linked from. */
  show(source: Source, action: Action): void;
  /** Files from the disk for a box. */
  chooseFiles(kind: Source['kind'], target: BoxAt): void;
};

export function createHostWindow(channel: Pick<PageChannel, 'request'>): TextHost & { hostWindow: HostWindow } {
  const unanswered = 'ImageFlow did not answer. Try again.';
  const act = (action: Action, { kind, id }: Source) =>
    channel.request('sourceAction', { action, kind, id }).then(({ error }) => error, () => unanswered);
  const placed = ({ spread, box, page }: BoxAt) => ({ spread, box, ...(page ? { page } : {}) });
  const hostWindow: HostWindow = {
    // An app that is closing the window, or gone, shows no menu and takes no key; it says itself what it could not do.
    contextMenu: (menu) => { channel.request('contextMenu', menu).catch(() => undefined); },
    canvasKey: (key, spread) => { channel.request('canvasKey', { key, spread }).catch(() => undefined); },
    editCaption: (at) => { channel.request('editCaption', placed(at)).catch(() => hostWindow.notice(unanswered, true)); },
    canvasInfo: (info) => { channel.request('canvasInfo', info).catch(() => undefined); },
    // In a message's size: words of a template can be any length.
    notice: (text, isError) => { channel.request('showNotice', { text: text.slice(0, 2000), isError }).catch(() => undefined); },
    quickLook: (source) => hostWindow.show(source, 'quick-look'),
    show: (source, action) => { void act(action, source).then((error) => { if (error) hostWindow.notice(error, true); }); },
    chooseFiles: (kind, at) => { channel.request('chooseFiles', { kind, ...placed(at) }).catch(() => hostWindow.notice(unanswered, true)); },
  };
  return {
    hostWindow,
    async showMarkdown({ id }) {
      const error = await act('edit', { kind: 'text', id });
      return error ? { error } : { value: undefined };
    },
    async sourceAction({ action, key }) {
      const error = await act(action, { kind: 'text', id: key.slice('markdown:'.length) });
      return error ? { error } : { value: undefined };
    },
  };
}
