// The editors that open on the sheet, one at a time: the crop of a photo (useCrop.ts), the text that is typed on the page
// (useText.ts), the parameters of a node, box or element (usePopover.ts), and those a template brings (useTemplateEditor.ts).
// What opens one is a click, Tab, the box's menu, or the app, whose Inspector names a box or a field (`selectOwner`) and
// whose book settings name an editor of the document (`openEditor`).
import { useRef } from 'react';
import { clickWithin, editedPlace } from '../../../src/inline-editors';
import { targetKey } from '../../../src/edit-targets';
import { textFits } from '../../../src/inline-text';
import type { PageSide } from '../../../src/project';
import type { PageAsks, PageEvents } from '../../../src/page-protocol';
import { boxMenuEdit, boxMenuItems, takeWindowEntry } from './boxMenu';
import type { BoxPlace } from './actions';
import type { EditQueue } from './edits';
import type { Located } from './geometry';
import type { SheetHost } from './host';
import { nextNode, ownerDeclaration, textOwnerOf } from './owner';
import type { Owner as BoxOwner } from './owner';
import type { sheetMenuState } from './sheetMenu';
import { cropBlocked, useCrop } from './useCrop';
import { usePopover } from './usePopover';
import { useTemplateEditor } from './useTemplateEditor';
import { useText } from './useText';
import { declarationOf, sourceOf, stateOf } from './view';
import type { BoxAt, SheetView, Target } from './view';

type Owner = PageAsks['selectOwner']['params'];
type Selection = PageAsks['selectOwner']['result'];
const updating: Selection = { opened: false, reason: 'The book preview is updating; try again in a moment.' };

/** The node a field of the Inspector is typed at, by what it edits and which of its nodes it is. */
export const fieldTarget = (targets: Target[] | undefined, spread: string, { edits, occurrence = 0, page }: Omit<Owner, 'type' | 'id'>) =>
  edits?.length ? targets?.find((target) => target.spread === spread && target.page === page && target.occurrence === occurrence
    && target.edits.join(' ') === edits.join(' ')) : undefined;

/** Whether a click on a box is on the box itself: not on a smaller node over it that edits something else. */
export const isOwnClick = ({ top, target }: Pick<Located, 'top' | 'target'>) => !!top && (!target || (target.page === top.page &&
  (target.edits.length > 0 && target.edits.every((path) => path.startsWith((top.type === 'element' ? 'elements.' : 'boxes.') + top.id + '.')) ||
    (target.owner?.id === top.id && (target.owner.type === 'element') === (top.type === 'element')))));

export function useEditors(host: SheetHost, queue: EditQueue, view: SheetView, select: (spread: string, side?: PageSide) => void) {
  const crop = useCrop(view, queue), text = useText(view, queue), popover = usePopover(view, queue), templateEditor = useTemplateEditor(view, queue);
  const { notice } = host.hostWindow;
  const all = { crop: crop.drop, text: text.close, popover: popover.close, templateEditor: templateEditor.drop };
  /** Another editor opens on a sheet, or on a page of it. */
  function makeWay(kind: keyof typeof all, { spread, page }: { spread: string; page?: PageSide }) {
    for (const [other, end] of Object.entries(all)) if (other !== kind) end();
    select(spread, page);
  }

  /** The settings of a box or element. For a photo box that is where its photo is chosen, and `caption` typed. */
  function openSettings(spread: string, owner: BoxOwner, caption = false): Selection {
    if (!ownerDeclaration(view, spread, owner)) return { opened: false, reason: 'not drawn' };
    makeWay('popover', { spread, page: owner.page });
    popover.startOwner(spread, owner, caption);
    return { opened: true, kind: 'popover', label: ownerDeclaration(view, spread, owner)?.label ?? owner.id };
  }
  function openPhoto(at: BoxAt, caption = false): Selection {
    if (!view.interactive) { notice(updating.reason!, false); return updating; }
    const { active } = crop, label = declarationOf(view, at, true)?.label ?? at.box;
    // The photo that is selected stays so, and nothing of its crop is lost.
    if (active && active.spread === at.spread && active.page === at.page && active.box === at.box) {
      if (caption) crop.askCaption();
      select(at.spread, at.page);
      return { opened: true, kind: 'crop', label };
    }
    // An item beyond what its set shows is not on the page, so there is no photo to select there.
    if (declarationOf(view, at)) {
      const blocked = crop.start(at, caption);
      if (!blocked) {
        makeWay('crop', at);
        return { opened: true, kind: 'crop', label };
      }
      // An empty box has nothing to select; a photo that cannot be selected says why, and has its crop in numbers.
      if (sourceOf(view, at)) notice(blocked, false);
    }
    return openSettings(at.spread, { type: 'photo', id: at.box, page: at.page }, caption);
  }
  function openElement(spread: string, element: string, page?: PageSide): Selection {
    if (!templateEditor.startElement(spread, element, page)) return { opened: false, reason: view.interactive ? 'no editor' : updating.reason };
    makeWay('templateEditor', { spread, page });
    return { opened: true, kind: 'element', label: ownerDeclaration(view, spread, { type: 'element', id: element, page })?.label };
  }
  function openDocument(target: Target, click?: { x: number; y: number; alt: boolean }): boolean {
    if (!templateEditor.startAt(target, click)) return false;
    makeWay('templateEditor', target);
    return true;
  }
  /** The editor of a box or element: a photo is selected, an element's own editor opens, and else its settings. */
  function openOwner(spread: string, owner: BoxOwner): Selection {
    if (owner.type === 'photo') return openPhoto({ spread, page: owner.page, box: owner.id });
    if (!view.interactive) { notice(updating.reason!, false); return updating; }
    const own = owner.type === 'element' ? openElement(spread, owner.id, owner.page) : undefined;
    return own?.opened ? own : openSettings(spread, owner);
  }
  /** A marked node: a text is typed where it is printed, if there is room to, and other parameters have their settings. */
  function openNode(target: Target): Selection {
    if (target.inlineText) {
      // An editor of the template that owns the field stays the only place it is edited.
      const owner = textOwnerOf(view, target);
      if (owner) {
        const opened = owner.kind === 'element' ? openElement(target.spread, owner.element, target.page).opened : openDocument(target);
        if (!opened) notice(updating.reason!, false);
        return opened ? { opened, kind: 'element' } : updating;
      }
      if (view.interactive && textFits(target)) {
        makeWay('text', target);
        text.start(target);
        return { opened: true, kind: 'text' };
      }
      // A caption that is too small or turned to be typed where it is printed is typed in the photo's own field.
      if (target.caption !== undefined) return openPhoto({ spread: target.spread, page: target.page, box: target.caption }, true);
    }
    makeWay('popover', target);
    popover.start(target);
    return { opened: true, kind: 'popover' };
  }

  /** Tab goes from the node that is open to the next one of the sheet in reading order. */
  function step(direction: 1 | -1) {
    const { geometry, interactive, spread } = view, key = popover.shown ? popover.key : text.key;
    if (!geometry || !interactive) return;
    const next = nextNode(geometry.targets.filter((target) => target.spread === spread), (target) => targetKey(target) === key, direction);
    if (next) openNode(next);
  }

  /** What a click on the sheet opens, by what is drawn on top: a text that is typed there, the box or element, or a
   * smaller node over it. `at`: where the click was, in the stage's coordinates, for an editor that goes on from it. */
  function click({ sheet, top, target }: Located, at: { x: number; y: number; alt: boolean }) {
    if (!sheet || !view.interactive) return;
    if (target?.inlineText) openNode(target);
    else if (top && isOwnClick({ top, target })) openOwner(top.spread, { type: top.type, id: top.id, page: top.page });
    else if (target && !openDocument(target, { ...clickWithin(target, at.x, at.y), alt: at.alt })) openNode(target);
  }

  /** The editor of a box or field that the app names, as a click on it would open it. */
  function selectOwner({ type, id, page, edits, occurrence }: Owner): Selection {
    const { spread, geometry } = view;
    if (!spread || !geometry) return { opened: false, reason: 'no live sheet' };
    if (type === 'field') {
      const target = fieldTarget(geometry.targets, spread, { edits, occurrence, page });
      if (!target) return { opened: false, reason: 'not drawn' };
      return !target.inlineText && openDocument(target) ? { opened: true, kind: 'element' } : openNode(target);
    }
    // The Inspector's list calls a box of text by what is in it.
    return openOwner(spread, { type: type === 'photo' || type === 'element' ? type : 'markdown', id, page });
  }
  /** An editor the app names by itself: one of the document's, as a dialog, or an element's, drawn or not. */
  function openEditor({ editor, element, page }: { editor?: string; element?: string; page?: PageSide }): boolean {
    const { spread } = view;
    if (!spread || (editor === undefined) === (element === undefined)) return false;
    const side = page ?? (stateOf(view, spread)?.split ? 'left' : undefined);
    if (element !== undefined) return openElement(spread, element, side).opened;
    if (!templateEditor.startDocument(editor!, spread, side)) return false;
    makeWay('templateEditor', { spread, page: side });
    return true;
  }

  // A menu stays open as long as the user likes: what it opens is of the page as it is by then.
  const latest = useRef({ openPhoto, view });
  latest.current = { openPhoto, view };
  /** The menu of a photo or text box, shown by the app where the click was. */
  async function menu(at: BoxAt, kind: 'photo' | 'text', state: ReturnType<typeof sheetMenuState>) {
    const { summary } = view.facts, layout = stateOf(view, at.spread, at.page)?.definition;
    if (!summary || layout === undefined) return;
    const source = sourceOf(view, at)?.id;
    const choice = await host.showContextMenu(boxMenuItems(summary, kind, source, !cropBlocked(view, at)), state);
    if (!choice || summary.id !== latest.current.view.facts.summary?.id) return;
    if (takeWindowEntry(host, choice, { ...at, kind }, source) || source === undefined) return;
    if (choice.command === 'box-adjust-crop' || choice.command === 'box-edit-caption') {
      latest.current.openPhoto(at, choice.command === 'box-edit-caption');
      return;
    }
    const place: BoxPlace = { ...at, layout, kind, source }, name = declarationOf(view, at, true)?.label ?? at.box;
    if (choice.command === 'box-remove-photo') {
      crop.drop();
      crop.empty(place, name);
      return;
    }
    const edit = boxMenuEdit(choice.command, place, name);
    if (edit) void queue.run(edit);
  }

  const { active } = templateEditor, { shown: settings } = popover;
  const placed = (at: { spread: string; page?: PageSide }) => ({ active: true, spread: at.spread, ...(at.page ? { page: at.page } : {}) });
  const editing: PageEvents['editing'] = text.shown ? { ...placed(text.shown.target), label: 'text editor', field: text.shown.target.edits.join(', ') || text.shown.target.caption }
    : settings ? { ...placed(settings.target), label: 'parameter editor', field: settings.target.edits.join(', ') || settings.open.owner?.id }
      : active ? { ...placed(active), label: active.kind === 'element' ? 'element editor' : 'document editor', field: active.kind === 'element' ? active.element : active.editor }
        : crop.active ? { ...placed(crop.active), label: 'crop editor', field: crop.active.box }
          : { active: false };
  return {
    crop, text, popover, templateEditor, step, click, menu, selectOwner, openEditor, openPhoto, openElement,
    /** An editor is open, or its overlay still on the sheet: the keys and commands of the sheet are not for it. */
    isOpen: !!text.shown || crop.isOpen || !!settings || templateEditor.isOpen,
    /** The photo the app names is the one that is selected. */
    isAt: ({ type, id, page }: Owner) => type === 'photo' && crop.active?.box === id && crop.active.page === page,
    editing,
    place: editedPlace(view.geometry, view.spread, text.place ?? settings?.target ?? templateEditor.place ?? (crop.active && crop.shown?.frame)),
    /** What saves and closes the editor that is open. */
    flush: () => [text.finishRef.current, popover.finishRef.current, active ? templateEditor.finishRef.current : null, crop.finishRef.current].filter((finish) => finish !== null),
  };
}
export type Editors = ReturnType<typeof useEditors>;
