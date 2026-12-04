import { useEffect, useLayoutEffect, useRef, useState } from 'react';
import type { DragEvent } from 'react';
import { createPortal } from 'react-dom';
import type { ImportMode } from './source-locations';

type Shown = { mode: ImportMode; policy: ImportMode; count: number };
// Effects a drag's source may allow, as `effectAllowed` names them.
const allows = (allowed: string, effect: 'copy' | 'link') => allowed === 'all' || allowed === 'uninitialized' || allowed === effect ||
  allowed === effect + 'Move' || allowed === 'copyLink';
// One label at a time: a drag that moves from one drop zone to another hides the label of the one it left.
let hideShown: (() => void) | undefined;

/** What dropping files does here, and what Option changes: the book's policy, or the other mode with Option held. */
export function dropModeParts({ mode, policy, count }: Shown) {
  const files = count === 1 ? '1 file' : count > 1 ? count + ' files' : 'files';
  const other = policy === 'copy' ? 'link' : 'copy';
  return { action: mode === 'copy' ? 'Copy ' + files + ' into the book' : 'Link ' + files,
    option: mode === policy ? 'hold ⌥ to ' + other : 'release ⌥ to ' + policy };
}
/** The same as one line, as assistive technology reads it. */
export function dropModeText(shown: Shown) {
  const { action, option } = dropModeParts(shown);
  return action + ' · ' + option;
}

/**
 * Feedback for files dragged in from Finder: whether they will be linked or copied (Option held does the other, for
 * that drop only). `over` goes in a drop zone's dragover, and sets the drag cursor where the source allows that effect,
 * the alias arrow for link and the plus for copy; a source that allows only one keeps its own cursor, so its drop is not
 * refused. `hint` is a label above the pointer that says the same, until dragover stops coming, as it does when the
 * drag leaves or ends.
 */
export function useFileDropMode(policy: ImportMode | undefined) {
  const [shown, setShown] = useState<Shown>();
  const timer = useRef<number>(undefined);
  const label = useRef<HTMLDivElement>(null);
  const pointer = useRef({ x: 0, y: 0 });
  // Above the pointer and inside the window. macOS draws what is dragged below and to the right of the pointer, a list
  // as long as the files dragged, and over the window: a label there is covered.
  const place = () => {
    const element = label.current;
    if (!element) return;
    const x = Math.max(8, Math.min(pointer.current.x - element.offsetWidth / 2, window.innerWidth - element.offsetWidth - 8));
    const above = pointer.current.y - element.offsetHeight - 18;
    const y = above < 8 ? Math.min(pointer.current.y + 28, window.innerHeight - element.offsetHeight - 8) : above;
    element.style.transform = 'translate(' + Math.round(x) + 'px,' + Math.round(y) + 'px)';
  };
  useLayoutEffect(place);
  const done = useRef(() => { window.clearTimeout(timer.current); setShown(undefined); }).current;
  useEffect(() => () => { window.clearTimeout(timer.current); if (hideShown === done) hideShown = undefined; }, [done]);
  const over = (event: DragEvent) => {
    if (!event.dataTransfer.types.includes('Files')) return;
    const base = policy ?? 'copy';
    const mode: ImportMode = event.altKey ? base === 'copy' ? 'link' : 'copy' : base;
    if (allows(event.dataTransfer.effectAllowed, mode)) event.dataTransfer.dropEffect = mode;
    const count = [...event.dataTransfer.items].filter(({ kind }) => kind === 'file').length;
    setShown((current) => current?.mode === mode && current.policy === base && current.count === count ? current : { mode, policy: base, count });
    pointer.current = { x: event.clientX, y: event.clientY };
    place();
    if (hideShown !== done) { hideShown?.(); hideShown = done; }
    window.clearTimeout(timer.current);
    timer.current = window.setTimeout(done, 200);
  };
  // In the window's root, which defines the theme's colours, so no panel's containment or scrolling moves or clips it.
  const parts = shown && dropModeParts(shown);
  const hint = parts ? createPortal(<div ref={label} className="drop-mode-hint" role="status" aria-label={dropModeText(shown!)} data-mode={shown!.mode}>
    <span className="drop-mode-action">{parts.action}</span><span className="drop-mode-option">{parts.option}</span>
  </div>, document.querySelector('.studio') ?? document.body) : null;
  return { over, done, hint };
}
