// The editors that open on the sheet, one at a time: the crop of a photo (useCrop.ts) and the text that is typed on the
// page (useText.ts). What opens one is a click, the box's menu, or the app, whose Inspector names a box or a field
// (`selectOwner`). A box of text, an element and a node with other parameters than a text have editors of their own,
// which this page does not have: naming or clicking one of those opens nothing.
import { useRef } from 'react';
import { editedPlace } from '../../../src/inline-editors';
import { textEditorOwner, textFits } from '../../../src/inline-text';
import type { PageSide } from '../../../src/project';
import type { PageAsks, PageEvents } from '../../../src/page-protocol';
import { boxMenuEdit, boxMenuItems, takeWindowEntry } from './boxMenu';
import type { BoxPlace } from './actions';
import type { EditQueue } from './edits';
import type { Located } from './geometry';
import type { SheetHost } from './host';
import type { sheetMenuState } from './sheetMenu';
import { cropBlocked, useCrop } from './useCrop';
import { useText } from './useText';
import { declarationOf, sourceOf, stateOf, templateOf } from './view';
import type { BoxAt, SheetView, Target } from './view';

type Owner = PageAsks['selectOwner']['params'];
type Selection = PageAsks['selectOwner']['result'];
const notHere: Selection = { opened: false, reason: 'no editor on this page' };

/** The node a field of the Inspector is typed at, by what it edits and which of its nodes it is. */
export const fieldTarget = (targets: Target[] | undefined, spread: string, { edits, occurrence = 0, page }: Omit<Owner, 'type' | 'id'>) =>
  edits?.length ? targets?.find((target) => target.spread === spread && target.page === page && target.occurrence === occurrence
    && target.edits.join(' ') === edits.join(' ')) : undefined;

/** Whether a click on a box is on the box itself: not on a smaller node over it that edits something else. */
export const isOwnClick = ({ top, target }: Pick<Located, 'top' | 'target'>) => !!top && (!target || (target.page === top.page &&
  (target.edits.length > 0 && target.edits.every((path) => path.startsWith((top.type === 'element' ? 'elements.' : 'boxes.') + top.id + '.')) ||
    (target.owner?.id === top.id && (target.owner.type === 'element') === (top.type === 'element')))));

export function useEditors(host: SheetHost, queue: EditQueue, view: SheetView, select: (spread: string, side?: PageSide) => void) {
  const crop = useCrop(view, queue), text = useText(view, queue);
  const { notice } = host.hostWindow;

  function openPhoto(at: BoxAt, caption = false): Selection {
    const { active } = crop;
    // The photo that is selected stays so, and nothing of its crop is lost.
    if (active && active.spread === at.spread && active.page === at.page && active.box === at.box) {
      if (caption) crop.askCaption();
    } else {
      const blocked = crop.start(at, caption);
      if (blocked) {
        // An empty box has nothing to select; a photo that cannot be selected says why.
        if (sourceOf(view, at)) notice(blocked, false);
        return { opened: false, reason: blocked };
      }
      text.close();
    }
    select(at.spread, at.page);
    return { opened: true, kind: 'crop', label: declarationOf(view, at)?.label ?? at.box };
  }
  function openText(target: Target): Selection {
    if (!target.inlineText) return notHere;
    const template = templateOf(view, target.spread), layout = stateOf(view, target.spread, target.page)?.definition;
    // An editor of the template that owns the field stays the only place it is edited.
    if (!template || layout === undefined || (target.edits.length === 1 && textEditorOwner(template, layout, target.edits[0]))) return notHere;
    // A caption that is too small or turned to be typed where it is printed is typed in the photo's own field.
    if (!textFits(target)) return target.caption === undefined ? notHere : openPhoto({ spread: target.spread, page: target.page, box: target.caption }, true);
    crop.drop();
    select(target.spread, target.page);
    text.start(target);
    return { opened: true, kind: 'text' };
  }

  /** Tab goes from the open text to the next one of the sheet in reading order. */
  function step(direction: 1 | -1) {
    const { geometry, interactive, spread } = view;
    if (!geometry || !interactive) return;
    const key = text.shown?.target;
    const texts = geometry.targets.filter((target) => target.spread === spread && target.inlineText && textFits(target))
      .sort((a, b) => Math.abs(a.y - b.y) > 4 ? a.y - b.y : a.x - b.x);
    const at = texts.findIndex((target) => target.page === key?.page && target.occurrence === key?.occurrence && target.edits.join(' ') === key?.edits.join(' '));
    const next = texts[(at + direction + texts.length) % texts.length];
    if (next) openText(next);
  }

  /** What a click on the sheet opens: a text that is typed there, or the photo under it. */
  function click({ sheet, top, target }: Located) {
    if (!sheet) return;
    if (target?.inlineText) openText(target);
    // The box of a text, an element, and a node with other parameters open their own editors from here.
    else if (top?.type === 'photo' && isOwnClick({ top, target })) openPhoto({ spread: top.spread, page: top.page, box: top.id });
  }

  /** The editor of a box or field that the app names, as a click on it would open it. */
  function selectOwner({ type, id, page, edits, occurrence }: Owner): Selection {
    const { spread, geometry } = view;
    if (!spread || !geometry) return { opened: false, reason: 'no live sheet' };
    if (type === 'field') {
      const target = fieldTarget(geometry.targets, spread, { edits, occurrence, page });
      return target ? openText(target) : { opened: false, reason: 'not drawn' };
    }
    return type === 'photo' ? openPhoto({ spread, page, box: id }) : notHere;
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

  const editing: PageEvents['editing'] = text.shown ? { active: true, label: 'text editor', spread: text.shown.target.spread,
    ...(text.shown.target.page ? { page: text.shown.target.page } : {}), field: text.shown.target.edits.join(', ') || text.shown.target.caption }
    : crop.active ? { active: true, label: 'crop editor', spread: crop.active.spread, ...(crop.active.page ? { page: crop.active.page } : {}), field: crop.active.box }
      : { active: false };
  return {
    crop, text, step, click, menu, selectOwner,
    /** An editor is open, or its overlay still on the sheet: the keys and commands of the sheet are not for it. */
    isOpen: !!text.shown || crop.isOpen,
    /** The editor the app names is the one that is open. */
    isAt: ({ type, id, page }: Owner) => type === 'photo' && crop.active?.box === id && crop.active.page === page,
    editing,
    place: editedPlace(view.geometry, view.spread, text.place ?? (crop.active && crop.shown?.frame)),
    /** What saves and closes the editor that is open. */
    flush: () => [text.finishRef.current, crop.finishRef.current].filter((finish) => finish !== null),
  };
}
export type Editors = ReturnType<typeof useEditors>;
