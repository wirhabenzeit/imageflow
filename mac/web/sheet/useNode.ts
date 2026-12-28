// Where the marked node is that an open editor belongs to. It is found by its key when the editor opens, and afterwards
// by where it was on its sheet, since a drawing can count the nodes of a field anew (src/edit-targets.ts).
import { useEffect, useRef } from 'react';
import { resolveTarget, targetAnchor, targetKey } from '../../../src/edit-targets';
import type { TargetAnchor } from '../../../src/edit-targets';
import type { SheetView, Target } from './view';

/** `session` names one opening of an editor: another one starts from its key again. */
export function useNode({ geometry }: Pick<SheetView, 'geometry'>, open: { session: number; key: string; spread: string } | undefined): { target?: Target; key?: string } {
  const anchor = useRef<{ session: number; at: TargetAnchor }>(undefined);
  const sheet = open && geometry?.sheets.find((rect) => rect.spread === open.spread);
  const target = open && geometry && resolveTarget(geometry.targets, open.key,
    anchor.current?.session === open.session ? anchor.current.at : undefined, sheet);
  const session = open?.session;
  useEffect(() => {
    if (session === undefined) anchor.current = undefined;
    else if (target && sheet) anchor.current = { session, at: targetAnchor(target, sheet) };
  }, [session, target, sheet]);
  return { target, key: target ? targetKey(target) : open?.key };
}
