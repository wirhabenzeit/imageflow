import { useEffect, useRef, useState } from 'react';
import { ActionMenu } from './ActionMenu';
import { Icon } from './Icon';
import { gridColumns, panelEdges, panelModes } from './desktop';
import type { CanvasLayout, PanelCommand, PanelEdge, PanelMode } from './desktop';
import type { PointerEvent } from 'react';

// Changing the space available for the current editor is not a click away from its selection.
export function adjustsInspector(target: EventTarget | null) {
  return target instanceof Element && !!target.closest('[data-adjust-inspector]');
}

// `settings` is the height of Book settings above the spread list, inside the project panel.
const edges = panelEdges;
type Edge = PanelEdge;
type Side = Edge | 'settings';
type Mode = PanelMode;
const compactSize = { left: 72, right: 36, bottom: 72 };
const names = { left: 'Sidebar', right: 'Inspector', bottom: 'Assets' };
type Preferences = typeof initial & Partial<Record<`${Edge}Compact`, boolean>>;
const hiddenKey = (side: Edge) => `${side}Hidden` as const;
const compactKey = (side: Edge) => `${side}Compact` as const;
// The Inspector has no compact mode: a rail of it would hold nothing to use.
export const modesOf = (side: Edge): readonly Mode[] => side === 'right' ? ['expanded', 'hidden'] : panelModes;
export function panelMode(panels: Preferences, side: Edge): Mode {
  return panels[hiddenKey(side)] ? 'hidden' : panels[compactKey(side)] ? 'compact' : 'expanded';
}
export function panelSpace(panels: Preferences, side: Edge) {
  const mode = panelMode(panels, side);
  return mode === 'hidden' ? 0 : mode === 'compact' ? compactSize[side] : panels[side];
}
// The track between a panel and the canvas: the resize divider when expanded, or, when hidden, a narrow bar with an
// arrow that says there is more, which reveals the panel and drags it out. It never covers the canvas's scrollbars.
const handleTrack = 12;
export function dividerSpace(panels: Preferences, side: Edge) {
  const mode = panelMode(panels, side);
  return mode === 'expanded' ? minimum.divider : mode === 'hidden' ? handleTrack : 0;
}
const defaults = { left: 232, right: 276, bottom: 170, settings: 260 };
const limits = { left: [220, 420], right: [260, 520], bottom: [170, 600], settings: [80, 1200] };
// What the editor window's minimum size keeps room for: the canvas column at least `canvas` wide, or with Assets shown
// the width of the Assets bar, which does not wrap; the toolbar's buttons; and the canvas at least `canvasHeight` tall
// above the Assets panel at its smallest. Below `narrow` (the media query in styles.css) the side panels show at most
// `shrink` of the window's width each.
const minimum = { canvas: 240, assetsBar: 440, toolbar: 300, canvasHeight: 200, divider: 6, narrow: 1100, shrink: { left: 0.24, right: 0.29 } };
/** The smallest content size, in CSS px, at which the editor's shown panels fit. `chrome` is the height of the toolbar
 *  and status bar. Collapsed panels need no room, so collapsing them lets the window get smaller. */
export function editorMinimumSize(panels: Preferences, chrome: number) {
  const bottom = panelMode(panels, 'bottom');
  const center = bottom === 'expanded' ? minimum.assetsBar : minimum.canvas;
  const side = (key: 'left' | 'right', width: number) => panelMode(panels, key) !== 'expanded' ? panelSpace(panels, key) + dividerSpace(panels, key)
    : (width > minimum.narrow ? panels[key] : Math.min(panels[key], minimum.shrink[key] * width)) + minimum.divider;
  // Every width from `narrow` down to the first that does not fit fits too: past it, the panels only grow.
  let width = minimum.narrow;
  while (width > minimum.toolbar && width - 1 - side('left', width - 1) - side('right', width - 1) >= center) width--;
  return { width, height: Math.ceil(chrome) + minimum.canvasHeight + (bottom === 'expanded' ? limits.bottom[0] + minimum.divider : panelSpace(panels, 'bottom') + dividerSpace(panels, 'bottom')) };
}
// Which way a drag or arrow key grows a panel: the side panels and Book settings grow away from their edge, Sources
// grows upwards.
const growth = { left: 1, right: -1, bottom: -1, settings: 1 };
const labels = { left: 'Resize Sidebar', right: 'Resize Inspector', bottom: 'Resize Assets', settings: 'Resize Book settings' };
const key = 'imageflow.workspace.v1';
const initial = { ...defaults, leftHidden: false, rightHidden: false, bottomHidden: false };
function bounded(side: Side, value: number) {
  return Math.max(limits[side][0], Math.min(limits[side][1], value));
}
function restore(): Preferences {
  try {
    const saved = JSON.parse(localStorage.getItem(key) ?? '{}');
    return { left: Number.isFinite(saved.left) ? bounded('left', saved.left) : initial.left,
      right: Number.isFinite(saved.right) ? bounded('right', saved.right) : initial.right,
      bottom: Number.isFinite(saved.bottom) ? bounded('bottom', saved.bottom) : initial.bottom,
      settings: Number.isFinite(saved.settings) ? bounded('settings', saved.settings) : initial.settings,
      // A compact Inspector, from before it had none, showed only its name: it is hidden now.
      leftCompact: saved.leftCompact === true, rightCompact: false, bottomCompact: saved.bottomCompact === true,
      leftHidden: saved.leftHidden === true, rightHidden: saved.rightHidden === true || saved.rightCompact === true, bottomHidden: saved.bottomHidden === true };
  } catch { return initial; }
}
// Dragging a panel's edge passes through its modes: below its smallest size it snaps to compact, and towards the window
// edge it hides. Each mode holds while the drag is nearer to it than to the next.
export function draggedMode(side: Edge, extent: number): { mode: Mode; size?: number } {
  const smallest = limits[side][0], compact = side === 'right' ? 0 : compactSize[side];
  if (extent >= smallest) return { mode: 'expanded', size: extent };
  if (extent >= (compact + smallest) / 2) return { mode: 'expanded', size: smallest };
  return { mode: compact && extent >= compact / 2 ? 'compact' : 'hidden' };
}
const modeNames = { expanded: 'Expanded', compact: 'Compact', hidden: 'Hidden' } as const;
export function panelCommand(command: string): { side: Edge; mode: Mode } | undefined {
  const [, side, mode] = /^panel-(left|right|bottom)-(expanded|compact|hidden)$/.exec(command) ?? [];
  return side && modesOf(side as Edge).includes(mode as Mode) ? { side: side as Edge, mode: mode as Mode } : undefined;
}
export type { PanelCommand };
export function usePanels(resizing = false, beforeChange?: (side: Edge) => void) {
  const [panels, setPanels] = useState(restore);
  const before = useRef(beforeChange);
  before.current = beforeChange;
  const [dragging, setDragging] = useState(false);
  // Set from the press on an edge to the release: no preview opens meanwhile.
  const pressed = useRef(false);
  // Ends the drag in progress, if any: on release, when the window loses focus, or when the panels go away.
  const stopDrag = useRef<() => void>(undefined);
  useEffect(() => () => stopDrag.current?.(), []);
  const [windowHeight, setWindowHeight] = useState(() => innerHeight);
  useEffect(() => {
    const resized = () => setWindowHeight(innerHeight);
    window.addEventListener('resize', resized);
    return () => window.removeEventListener('resize', resized);
  }, []);
  const bottomMaximum = Math.max(limits.bottom[0], Math.min(limits.bottom[1], Math.floor(windowHeight / 2)));
  useEffect(() => {
    if (resizing || dragging) return;
    try { localStorage.setItem(key, JSON.stringify(panels)); } catch { /* Preferences are optional. */ }
  }, [panels, resizing, dragging]);
  // Focus and previews never overwrite the window's saved workspace.
  const [revealed, setRevealed] = useState<Partial<Record<Edge, boolean>>>({});
  const [focusPanels, setFocusPanels] = useState<Partial<Record<Edge, Exclude<Mode, 'hidden'>>>>();
  const focusMode = !!focusPanels;
  const [preview, setPreview] = useState<Edge>();
  // A preview that was just kept stays where it floats, without its heading, while its column opens beneath it, so only
  // the canvas moves.
  const [settling, setSettling] = useState<Edge>();
  const settleTimer = useRef<ReturnType<typeof setTimeout>>(undefined);
  useEffect(() => () => clearTimeout(settleTimer.current), []);
  const settle = (side: Edge) => {
    clearTimeout(settleTimer.current);
    setSettling(side);
    settleTimer.current = setTimeout(() => setSettling(undefined), 260);
  };
  const timer = useRef<ReturnType<typeof setTimeout>>(undefined);
  const keyboard = useRef(false);
  const cancel = () => clearTimeout(timer.current);
  const dismiss = () => { cancel(); setPreview(undefined); };
  useEffect(() => cancel, []);
  useEffect(() => {
    if (!preview) return;
    const selector = '[data-panel="' + preview + '"]';
    if (keyboard.current) document.querySelector<HTMLElement>(selector + ' .panel-peek-head button')?.focus({ preventScroll: true });
    // Let fields, popovers and inline editors consume their own Escape first.
    const escape = (event: KeyboardEvent) => {
      if (event.key !== 'Escape' || event.defaultPrevented || event.isComposing) return;
      event.preventDefault();
      dismiss();
      if (keyboard.current) requestAnimationFrame(() =>
        document.querySelector<HTMLElement>(selector + '[data-mode="compact"] .panel-handle')?.focus({ preventScroll: true }));
    };
    window.addEventListener('keydown', escape);
    return () => window.removeEventListener('keydown', escape);
  }, [preview]);
  const effective = { ...panels, bottom: Math.min(panels.bottom, bottomMaximum) };
  for (const side of edges) {
    if (focusPanels) {
      effective[hiddenKey(side)] = !focusPanels[side];
      if (focusPanels[side]) effective[compactKey(side)] = focusPanels[side] === 'compact';
    } else if (revealed[side]) effective[hiddenKey(side)] = false;
  }
  const focus = () => { dismiss(); setFocusPanels(value => value ? undefined : {}); };
  const choose = (side: Edge, mode: Mode) => {
    if (!modesOf(side).includes(mode)) return;
    dismiss();
    setFocusPanels(undefined);
    setRevealed(value => value[side] ? { ...value, [side]: false } : value);
    setPanels(value => panelMode(value, side) === mode ? value : { ...value, [hiddenKey(side)]: mode === 'hidden',
      [compactKey(side)]: mode === 'hidden' ? value[compactKey(side)] : mode === 'compact' });
  };
  const toggle = (side: Edge) => {
    const mode = panelMode(effective, side);
    choose(side, mode === 'hidden' ? (panels[compactKey(side)] ? 'compact' : 'expanded') : 'hidden');
  };
  // Navigation reveals the saved mode for this window without rewriting the workspace.
  const show = (side: Edge) => {
    if (!effective[hiddenKey(side)]) return;
    dismiss();
    if (focusMode) setFocusPanels(value => ({ ...value, [side]: panels[compactKey(side)] ? 'compact' : 'expanded' }));
    else setRevealed(value => ({ ...value, [side]: true }));
  };
  const pin = (side: Edge) => {
    if (preview === side) settle(side);
    if (!focusMode) return choose(side, 'expanded');
    dismiss();
    setFocusPanels(value => ({ ...value, [side]: 'expanded' }));
  };
  // A user's choice of mode from a panel's edge or the View menu: it leaves Focus Mode, as a pin outside it does.
  const set = (side: Edge, mode: Mode) => { before.current?.(side); choose(side, mode); };
  // Right-clicking a panel's edge, handle or divider offers its modes.
  const menu = async (side: Edge, event: React.MouseEvent) => {
    const popup = window.imageflow?.popupMenu;
    if (!popup) return;
    event.preventDefault();
    const current = panelMode(effective, side);
    const chosen = await popup(modesOf(side).map(mode => ({ id: mode, label: modeNames[mode], checked: current === mode })),
      { x: Math.round(event.clientX), y: Math.round(event.clientY) });
    if (chosen === 'expanded' || chosen === 'compact' || chosen === 'hidden') set(side, chosen);
  };
  // Dragging an edge changes the saved mode and size together. Outside Focus Mode it passes through compact and hidden;
  // in Focus Mode it only resizes a pinned panel. The window follows the pointer, as the divider may be replaced on the way.
  // A preview's own edge drags from the size it floats at, as if the panel were expanded.
  const drag = (side: Edge, event: React.PointerEvent, fromPreview = false) => {
    if (event.button !== 0) return;
    const mode = panelMode(effective, side);
    if (focusMode && mode !== 'expanded') return;
    cancel();
    // The press starts no text selection or focus change: the pointer is moving a panel.
    if (event.pointerType === 'mouse') event.preventDefault();
    getSelection()?.removeAllRanges();
    stopDrag.current?.();
    pressed.current = true;
    const horizontal = side === 'bottom';
    // From the press on, frames such as an element editor's map cannot take the pointer, or its release, from the drag.
    document.documentElement.dataset.panelDrag = horizontal ? 'row' : 'column';
    const at = horizontal ? event.clientY : event.clientX;
    const extent = mode === 'expanded' || fromPreview ? effective[side] : mode === 'compact' ? compactSize[side] : 0;
    const saved = { size: panels[side], compact: panels[compactKey(side)] };
    let moved = false;
    const move = (next: globalThis.PointerEvent) => {
      const offset = ((horizontal ? next.clientY : next.clientX) - at) * growth[side];
      if (!moved && Math.abs(offset) < 3) return;
      if (!moved) {
        moved = true;
        getSelection()?.removeAllRanges();
        setPreview(undefined);
        setDragging(true);
        setRevealed(value => value[side] ? { ...value, [side]: false } : value);
      }
      const target = focusMode ? { mode: 'expanded' as const, size: extent + offset } : draggedMode(side, extent + offset);
      const size = target.size === undefined ? saved.size
        : side === 'bottom' ? Math.min(bottomMaximum, bounded(side, target.size)) : bounded(side, target.size);
      before.current?.(side);
      // Focus Mode shows a pinned panel over the saved workspace: a drag there resizes it and keeps the saved mode.
      setPanels(value => {
        const next = focusMode ? { ...value, [side]: size } : { ...value, [side]: size, [hiddenKey(side)]: target.mode === 'hidden',
          [compactKey(side)]: target.mode === 'hidden' ? saved.compact : target.mode === 'compact' };
        return edges.every(edge => next[edge] === value[edge] && next[hiddenKey(edge)] === value[hiddenKey(edge)]
          && !!next[compactKey(edge)] === !!value[compactKey(edge)]) ? value : next;
      });
    };
    const end = () => {
      pressed.current = false;
      stopDrag.current = undefined;
      window.removeEventListener('pointermove', move);
      window.removeEventListener('pointerup', end);
      window.removeEventListener('pointercancel', end);
      window.removeEventListener('blur', end);
      delete document.documentElement.dataset.panelDrag;
      if (!moved) return;
      setDragging(false);
      // The press ended a drag, not a click on the handle under it.
      const swallow = (click: MouseEvent) => { click.stopPropagation(); click.preventDefault(); };
      window.addEventListener('click', swallow, { capture: true, once: true });
      setTimeout(() => window.removeEventListener('click', swallow, { capture: true }));
    };
    stopDrag.current = end;
    window.addEventListener('pointermove', move);
    window.addEventListener('pointerup', end);
    window.addEventListener('pointercancel', end);
    window.addEventListener('blur', end);
  };
  // Arrow keys step through the same modes as a drag: past the smallest size into compact, then hidden, and back.
  const step = (side: Edge, grow: boolean) => {
    if (focusMode) return false;
    const mode = panelMode(effective, side);
    const compact = modesOf(side).includes('compact');
    const next = grow ? (mode === 'hidden' ? (compact ? 'compact' : 'expanded') : mode === 'compact' ? 'expanded' : undefined)
      : mode === 'compact' ? 'hidden' : mode === 'expanded' && effective[side] <= limits[side][0] ? (compact ? 'compact' : 'hidden') : undefined;
    if (!next) return false;
    set(side, next);
    return true;
  };
  function surface(side: Edge) {
    const mode = panelMode(effective, side);
    const peeking = preview === side;
    const settled = !peeking && settling === side && mode === 'expanded';
    const visible = peeking || mode !== 'hidden';
    const reveal = (fromKeyboard = false) => {
      cancel();
      keyboard.current = fromKeyboard;
      setPreview(side);
    };
    // Resting on an edge previews its panel. A pointer that moves along it, or presses to drag it, does not.
    const hover = (delay = 280) => {
      cancel();
      timer.current = setTimeout(() => {
        // Passing the pointer across an edge must never take a draft away from its field.
        if (pressed.current || document.activeElement?.matches('input, textarea, select, [contenteditable], iframe')) return;
        reveal();
      }, delay);
    };
    const rest = (event: React.MouseEvent) => { if (event.buttons === 0 && !pressed.current) hover(450); };
    const leave = (host: HTMLElement) => {
      cancel();
      if (!peeking) return;
      timer.current = setTimeout(() => {
        const active = document.activeElement;
        if (active && host.contains(active) && active.matches('input, select, textarea, [contenteditable], :focus-visible')) return;
        setPreview(current => current === side ? undefined : current);
      }, 250);
    };
    const props = {
      'data-panel': side, 'data-mode': mode, 'data-preview': peeking || settled || undefined, 'data-settling': settled || undefined,
      onMouseEnter: () => { if (peeking) cancel(); },
      onMouseLeave: (event: React.MouseEvent<HTMLElement>) => leave(event.currentTarget),
      onBlur: (event: React.FocusEvent<HTMLElement>) => {
        if (peeking && !event.currentTarget.matches(':hover') && !event.currentTarget.contains(event.relatedTarget)) leave(event.currentTarget);
      },
      onDragLeave: (event: React.DragEvent<HTMLElement>) => {
        if (peeking && !event.currentTarget.contains(event.relatedTarget as Node | null)) leave(event.currentTarget);
      },
      onDragOver: () => { if (peeking) cancel(); },
    };
    const grows = side === 'left' ? 'ArrowRight' : side === 'right' ? 'ArrowLeft' : 'ArrowUp';
    const shrinks = side === 'left' ? 'ArrowLeft' : side === 'right' ? 'ArrowRight' : 'ArrowDown';
    const draggable = !focusMode;
    // A compact rail and a hidden panel show a bar along their edge towards the canvas. Clicking it previews the panel
    // and dragging it changes the mode. Resting on a hidden bar previews the panel too; a compact rail is already in view,
    // so resting on its edge, as before a drag, leaves it alone. A preview's own edge is the one handle while it shows:
    // clicking it keeps the panel, and dragging it keeps the panel at the size the drag leaves it.
    const edge = mode !== 'expanded' && <button key="edge" type="button" className="panel-handle panel-edge" aria-label={'Reveal ' + names[side]}
      data-adjust-inspector={side === 'right' || undefined} title={'Show ' + names[side] + (draggable ? ', or drag to resize' : '')}
      tabIndex={mode === 'hidden' || peeking ? -1 : 0} aria-hidden={peeking || undefined}
      onMouseEnter={mode === 'hidden' ? rest : undefined}
      onMouseMove={mode === 'hidden' ? event => { if (Math.abs(event.movementX) + Math.abs(event.movementY) > 2) rest(event); } : undefined}
      onMouseLeave={cancel} onClick={event => { if (!peeking) reveal(event.detail === 0); }}
      onPointerDown={draggable ? event => drag(side, event) : undefined}
      onContextMenu={event => void menu(side, event)}
      onKeyDown={event => { if ((event.key === grows || event.key === shrinks) && step(side, event.key === grows)) event.preventDefault(); }}
      onDragEnter={() => hover()} onDragLeave={cancel} onDragOver={event => event.preventDefault()}>
      <Icon name={side === 'left' ? 'next' : side === 'right' ? 'previous' : 'chevronUp'} size={12} />
    </button>;
    const handle = peeking ? <>
      <div className="panel-peek-head" data-adjust-inspector={side === 'right' || undefined}>
        <strong>{names[side]}</strong>
        <button type="button" aria-label={'Pin ' + names[side]} title="Keep open" onClick={() => pin(side)}><Icon name="pin" /> Pin</button>
        <button type="button" aria-label={'Dismiss ' + names[side]} title="Dismiss" onClick={dismiss}><Icon name="close" /></button>
      </div>
      {draggable && <div className="panel-peek-edge" aria-hidden="true" data-adjust-inspector={side === 'right' || undefined}
        title="Click to keep open, or drag to resize" onClick={() => pin(side)}
        onPointerDown={event => drag(side, event, true)} onContextMenu={event => void menu(side, event)} />}
    </> : edge || null;
    return { props, handle, reveal, visible, expanded: mode === 'expanded', mode,
      divider: { drag: (event: React.PointerEvent) => drag(side, event), step: (grow: boolean) => step(side, grow),
        menu: (event: React.MouseEvent) => void menu(side, event) } };
  }
  const resize = (side: Side, size: number) => setPanels((value) => {
    const next = side === 'bottom' ? Math.min(bottomMaximum, bounded(side, size)) : bounded(side, size);
    return value[side] === next ? value : { ...value, [side]: next };
  });
  return { panels: effective, bottomMaximum, toggle, show, resize, choose, set, focus, focusMode, surface, dragging,
    modes: { left: panelMode(effective, 'left'), right: panelMode(effective, 'right'), bottom: panelMode(effective, 'bottom') } };
}

// A panel's mode at a glance: its outline, filled wide when expanded, narrow when compact and empty when hidden.
function PanelGlyph({ side, mode }: { side: Edge; mode: Mode }) {
  // Inside the outline, with a gap: a wide block for expanded, a thin bar for compact, nothing for hidden.
  const depth = mode === 'expanded' ? 4.5 : mode === 'compact' ? 1.6 : 0;
  const fill = side === 'left' ? { x: 3.2, y: 4, width: depth, height: 8 } : side === 'right' ? { x: 12.8 - depth, y: 4, width: depth, height: 8 }
    : { x: 3.2, y: 12 - depth * 0.85, width: 9.6, height: depth * 0.85 };
  return <svg viewBox="0 0 16 16" width={18} height={18} aria-hidden="true" className="panel-glyph">
    <rect x="1.5" y="2.5" width="13" height="11" rx="1.8" fill="none" stroke="currentColor" strokeWidth="1.3" />
    {depth > 0 && <rect {...fill} rx=".6" fill="currentColor" />}
  </svg>;
}
/** A panel's toolbar button: a click shows or hides it, as its View menu item does, and the arrow beside it chooses its mode. */
export function PanelButton({ side, mode, toggle, choose, shortcut, disabled }: {
  side: Edge; mode: Mode; toggle: () => void; choose: (mode: Mode) => void; shortcut: string; disabled?: boolean;
}) {
  return <div className="panel-toggle" data-panel-toggle={side} data-adjust-inspector={side === 'right' || undefined}>
    <button className="toolbar-icon" aria-label={'Toggle ' + names[side]} aria-pressed={mode !== 'hidden'} disabled={disabled}
      title={names[side] + ': ' + modeNames[mode] + ' (' + shortcut + ')'} onClick={toggle}><PanelGlyph side={side} mode={mode} /></button>
    <ActionMenu className="panel-toggle-menu" disabled={disabled} label={<><Icon name="chevron" /><span className="visually-hidden">{names[side] + ' mode'}</span></>}>
      {modesOf(side).map(each => <button key={each} aria-checked={mode === each} onClick={() => choose(each)}>{modeNames[each]}</button>)}
    </ActionMenu>
  </div>;
}
type DividerModes = { drag: (event: PointerEvent<HTMLDivElement>) => void; step: (grow: boolean) => boolean; menu: (event: React.MouseEvent) => void };
export function PanelDivider({ side, size, maximum = limits[side][1], resize, onResizing, modes }: {
  side: Side; size: number; maximum?: number; resize: (side: Side, size: number) => void; onResizing: (active: boolean) => void;
  // For a panel at the window's edge: dragging and arrow keys pass through its modes (usePanels).
  modes?: DividerModes;
}) {
  const [drag, setDrag] = useState<{ at: number; size: number }>();
  const horizontal = side === 'bottom' || side === 'settings';
  const move = (event: PointerEvent<HTMLDivElement>) => {
    if (drag) resize(side, drag.size + ((horizontal ? event.clientY : event.clientX) - drag.at) * growth[side]);
  };
  return <div className={'panel-divider' + (horizontal ? ' panel-divider-bottom' : '') + (side === 'settings' ? ' panel-divider-settings' : '')} role="separator" tabIndex={0}
    data-adjust-inspector={side === 'right' || undefined} aria-label={labels[side]}
    aria-orientation={horizontal ? 'horizontal' : 'vertical'} aria-valuemin={limits[side][0]} aria-valuemax={maximum} aria-valuenow={Math.min(size, maximum)}
    onPointerDown={(event) => {
      if (event.button !== 0) return;
      if (modes) { modes.drag(event); return; }
      event.currentTarget.setPointerCapture(event.pointerId); onResizing(true);
      setDrag({ at: horizontal ? event.clientY : event.clientX, size }); }}
    onPointerMove={move} onPointerUp={() => setDrag(undefined)} onLostPointerCapture={() => { if (modes) return; setDrag(undefined); onResizing(false); }}
    onContextMenu={modes?.menu}
    onDoubleClick={() => resize(side, defaults[side])} onKeyDown={(event) => {
      if (event.key === 'Home') { event.preventDefault(); resize(side, defaults[side]); }
      // An arrow key moves the divider its way, as a drag does, and past the smallest size collapses the panel.
      const forward = horizontal ? 'ArrowDown' : 'ArrowRight', back = horizontal ? 'ArrowUp' : 'ArrowLeft';
      if (event.key === forward || event.key === back) {
        event.preventDefault();
        const change = (event.key === forward ? 10 : -10) * growth[side];
        if (change < 0 && modes && Math.min(size, maximum) <= limits[side][0] && modes.step(false)) return;
        resize(side, Math.min(size, maximum) + change);
      }
    }} />;
}

// Whether each sidebar section is open, remembered across books and launches like the panel sizes.
const sectionsKey = 'imageflow.sections.v1';
function savedSections(): Record<string, boolean> {
  try {
    const saved = JSON.parse(localStorage.getItem(sectionsKey) ?? '{}');
    return saved && typeof saved === 'object' ? saved : {};
  } catch { return {}; }
}
export function useSectionOpen(id: string, initiallyOpen: boolean) {
  const [open, setOpen] = useState(() => savedSections()[id] ?? initiallyOpen);
  const change = (next: boolean) => {
    setOpen(next);
    try { localStorage.setItem(sectionsKey, JSON.stringify({ ...savedSections(), [id]: next })); } catch { /* Preferences are optional. */ }
  };
  return [open, change] as const;
}

// The canvas layout of each book window, remembered per book like the panel sizes. A book opened for the first
// time starts with the layout used last.
const layoutKey = 'imageflow.canvas-layout.v1';
const defaultLayout: CanvasLayout = { mode: 'vertical', columns: 2 };
type SavedLayouts = { last?: CanvasLayout; books?: Record<string, CanvasLayout> };
function validLayout(value: unknown): CanvasLayout | undefined {
  const layout = value as (Partial<CanvasLayout> & { rows?: number }) | undefined;
  if (!layout || (layout.mode !== 'vertical' && layout.mode !== 'grid')) return undefined;
  // Preserve the chosen density from the former sideways grid preference.
  const columns = layout.columns ?? layout.rows;
  return { mode: layout.mode, columns: gridColumns.includes(columns as typeof gridColumns[number]) ? columns! : defaultLayout.columns };
}
function savedLayouts(): SavedLayouts {
  try {
    const saved = JSON.parse(localStorage.getItem(layoutKey) ?? '{}');
    return saved && typeof saved === 'object' ? saved : {};
  } catch { return {}; }
}
const hiddenCoverKey = 'imageflow.canvas-cover-hidden.v1';
function hiddenCovers(): string[] {
  try {
    const saved: unknown = JSON.parse(localStorage.getItem(hiddenCoverKey) ?? '[]');
    return Array.isArray(saved) ? saved.filter((item): item is string => typeof item === 'string') : [];
  } catch { return []; }
}
/** Whether the canvas shows a book's cover (View > Show Cover): it does, unless the cover was hidden for this book on this Mac. */
export function useCoverShown(book?: string) {
  const [state, setState] = useState<{ book?: string; shown: boolean }>({ shown: true });
  // Adopt the book's own choice while rendering, so its first frame is asked for with it.
  if (book && state.book !== book) setState({ book, shown: !hiddenCovers().includes(book) });
  const setShown = (shown: boolean) => {
    if (!book) return;
    setState({ book, shown });
    try {
      // Keep the most recent books only.
      localStorage.setItem(hiddenCoverKey, JSON.stringify([...hiddenCovers().filter((key) => key !== book), ...(shown ? [] : [book])].slice(-200)));
    } catch { /* Preferences are optional. */ }
  };
  return [state.book === book ? state.shown : true, setShown] as const;
}
export function useCanvasLayout(book?: string) {
  const [layout, setLayout] = useState<CanvasLayout>(() => validLayout(savedLayouts().last) ?? defaultLayout);
  const [loaded, setLoaded] = useState<string>();
  if (book && loaded !== book) {
    // Adopt the book's own layout while rendering, so its first frame is already laid out that way.
    const saved = savedLayouts();
    setLoaded(book);
    setLayout(validLayout(saved.books?.[book]) ?? validLayout(saved.last) ?? layout);
  }
  useEffect(() => {
    if (!book || loaded !== book) return;
    try {
      const saved = savedLayouts();
      const books = { ...saved.books, [book]: layout };
      // Keep the most recent books only.
      const recent = Object.fromEntries(Object.entries(books).filter(([key]) => key !== book).slice(-49).concat([[book, layout]]));
      localStorage.setItem(layoutKey, JSON.stringify({ last: layout, books: recent }));
    } catch { /* Preferences are optional. */ }
  }, [book, loaded, layout]);
  return [layout, setLayout] as const;
}
