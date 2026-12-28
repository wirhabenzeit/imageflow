// A photo or text that is dragged from its box to another place on the sheet, as the app is asked for it. The rules are
// the app's (`drag_content`, `swap_content`); only the words for Undo follow from what the page shows.
import type { FullSet } from '../../../src/source-placement';
import { placementNotice } from '../../../src/source-placement';
import type { PageSide } from '../../../src/project';
import { addressOf, basisOf } from './actions';
import type { BoxPlace, SheetEdit } from './actions';

/** Where it was let go: a box, with the photo set it is an item of and what is in it, or a photo set as a whole. */
export type MoveTarget = { spread: string; page?: PageSide; label: string; full?: FullSet } & ({ box: string; held?: string } | { set: string });

/** `names`: what the user knows the content that moves, and that of the box it moves to, by. `ofSet`: it comes out of a photo set. */
export function moveEdit(from: BoxPlace, to: MoveTarget, names: { moved: string; held?: string }, ofSet: boolean): SheetEdit {
  // On an item of a photo set, a photo from elsewhere joins the set; all else takes the place of what is there.
  const swaps = 'box' in to && to.held !== undefined && (from.kind === 'text' || !to.full || ofSet);
  return {
    label: swaps ? names.moved + ' and ' + (names.held ?? to.held) + ' swapped' : names.moved + ' moved to ' + to.label,
    operations: [{ op: from.kind === 'photo' ? 'drag_content' : 'swap_content', from: { ...addressOf(from), box: from.box },
      to: { ...addressOf(to), ...('box' in to ? { box: to.box } : { set: to.set }) } }],
    expects: { ...basisOf(from), box: { id: from.box, kind: from.kind, source: from.source } },
    ...(to.full ? { refusals: { SET_FULL: placementNotice({ boxes: [], full: to.full }, 1, false) } } : {}),
  };
}
