import { useEffect, useRef, useState } from 'react';
import type { DragEvent } from 'react';
import { createPortal } from 'react-dom';
import type { ImportMode } from './source-locations';

type Shown = { mode: ImportMode; policy: ImportMode; count: number };
// Effects a drag's source may allow, as `effectAllowed` names them.
const allows = (allowed: string, effect: 'copy' | 'link') => allowed === 'all' || allowed === 'uninitialized' || allowed === effect ||
  allowed === effect + 'Move' || allowed === 'copyLink';
// One label at a time: a drag that moves from one drop zone to another hides the label of the one it left.
let hideShown: (() => void) | undefined;

/** What dropping files does here, as the label says it: the book's policy, or the other mode with Option held. */
export function dropModeText({ mode, policy, count }: Shown) {
  const files = count === 1 ? '1 file' : count > 1 ? count + ' files' : 'files';
  const action = mode === 'copy' ? 'Copy ' + files + ' into the book' : 'Link ' + files;
  const other = policy === 'copy' ? 'link' : 'copy';
  return action + ' · ' + (mode === policy ? 'hold ⌥ to ' + other : 'release ⌥ to ' + policy);
}

/**
 * Feedback for files dragged in from Finder: whether they will be linked or copied (Option held does the other, for
 * that drop only). `over` goes in a drop zone's dragover, and sets the drag cursor where the source allows that effect,
 * the alias arrow for link and the plus for copy; a source that allows only one keeps its own cursor, so its drop is not
 * refused. `hint` is a label that says the same, until dragover stops coming, as it does when the drag leaves or ends.
 */
export function useFileDropMode(policy: ImportMode | undefined) {
  const [shown, setShown] = useState<Shown>();
  const timer = useRef<number>(undefined);
  const done = useRef(() => { window.clearTimeout(timer.current); setShown(undefined); }).current;
  useEffect(() => () => { window.clearTimeout(timer.current); if (hideShown === done) hideShown = undefined; }, [done]);
  const over = (event: DragEvent) => {
    if (!event.dataTransfer.types.includes('Files')) return;
    const base = policy ?? 'copy';
    const mode: ImportMode = event.altKey ? base === 'copy' ? 'link' : 'copy' : base;
    if (allows(event.dataTransfer.effectAllowed, mode)) event.dataTransfer.dropEffect = mode;
    const count = [...event.dataTransfer.items].filter(({ kind }) => kind === 'file').length;
    setShown((current) => current?.mode === mode && current.policy === base && current.count === count ? current : { mode, policy: base, count });
    if (hideShown !== done) { hideShown?.(); hideShown = done; }
    window.clearTimeout(timer.current);
    timer.current = window.setTimeout(done, 200);
  };
  // In the body, so no panel's containment or scrolling moves it.
  const hint = shown ? createPortal(<div className="drop-mode-hint" role="status" data-mode={shown.mode}>{dropModeText(shown)}</div>, document.body) : null;
  return { over, done, hint };
}
