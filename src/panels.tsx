import { useEffect, useRef, useState } from 'react';
import { ActionMenu, Submenu } from './ActionMenu';
import { Icon } from './Icon';
import { gridColumns } from './desktop';
import type { CanvasLayout } from './desktop';
import type { PointerEvent } from 'react';

// Changing the space available for the current editor is not a click away from its selection.
export function adjustsInspector(target: EventTarget | null) {
  return target instanceof Element && !!target.closest('[data-adjust-inspector]');
}

// `settings` is the height of Book settings above the spread list, inside the project panel.
const edges = ['left', 'right', 'bottom'] as const;
type Edge = typeof edges[number];
type Side = Edge | 'settings';
type Mode = 'expanded' | 'compact' | 'hidden';
const compactSize = { left: 72, right: 36, bottom: 72 };
const names = { left: 'Sidebar', right: 'Inspector', bottom: 'Assets' };
type Preferences = typeof initial & Partial<Record<`${Edge}Compact`, boolean>>;
const hiddenKey = (side: Edge) => `${side}Hidden` as const;
const compactKey = (side: Edge) => `${side}Compact` as const;
export function panelMode(panels: Preferences, side: Edge): Mode {
  return panels[hiddenKey(side)] ? 'hidden' : panels[compactKey(side)] ? 'compact' : 'expanded';
}
export function panelSpace(panels: Preferences, side: Edge) {
  const mode = panelMode(panels, side);
  return mode === 'hidden' ? 0 : mode === 'compact' ? compactSize[side] : panels[side];
}
// The track between a panel and the canvas: the resize divider when expanded, or, when hidden, a thin strip for the
// reveal handle, so the handle never covers the canvas edge and its scrollbars.
const handleTrack = 5;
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
      leftCompact: saved.leftCompact === true, rightCompact: saved.rightCompact === true, bottomCompact: saved.bottomCompact === true,
      leftHidden: saved.leftHidden === true, rightHidden: saved.rightHidden === true, bottomHidden: saved.bottomHidden === true };
  } catch { return initial; }
}
export function usePanels(resizing = false) {
  const [panels, setPanels] = useState(restore);
  const [windowHeight, setWindowHeight] = useState(() => innerHeight);
  useEffect(() => {
    const resized = () => setWindowHeight(innerHeight);
    window.addEventListener('resize', resized);
    return () => window.removeEventListener('resize', resized);
  }, []);
  const bottomMaximum = Math.max(limits.bottom[0], Math.min(limits.bottom[1], Math.floor(windowHeight / 2)));
  useEffect(() => {
    if (resizing) return;
    try { localStorage.setItem(key, JSON.stringify(panels)); } catch { /* Preferences are optional. */ }
  }, [panels, resizing]);
  // Focus and previews never overwrite the window's saved workspace.
  const [revealed, setRevealed] = useState<Partial<Record<Edge, boolean>>>({});
  const [focusPanels, setFocusPanels] = useState<Partial<Record<Edge, Exclude<Mode, 'hidden'>>>>();
  const focusMode = !!focusPanels;
  const [preview, setPreview] = useState<Edge>();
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
    dismiss();
    setFocusPanels(undefined);
    setRevealed(value => value[side] ? { ...value, [side]: false } : value);
    setPanels(value => panelMode(value, side) === mode ? value : { ...value, [hiddenKey(side)]: mode === 'hidden',
      [compactKey(side)]: mode === 'hidden' ? value[compactKey(side)] : mode === 'compact' });
  };
  // A compact Inspector shows none of its content, so toggling it shows the content rather than hiding the rail.
  const toggle = (side: Edge) => {
    const mode = panelMode(effective, side);
    choose(side, mode === 'hidden' ? (panels[compactKey(side)] ? 'compact' : 'expanded')
      : mode === 'compact' && side === 'right' ? 'expanded' : 'hidden');
  };
  // Navigation reveals the saved mode for this window without rewriting the workspace.
  const show = (side: Edge) => {
    if (!effective[hiddenKey(side)]) return;
    dismiss();
    if (focusMode) setFocusPanels(value => ({ ...value, [side]: panels[compactKey(side)] ? 'compact' : 'expanded' }));
    else setRevealed(value => ({ ...value, [side]: true }));
  };
  const pin = (side: Edge) => {
    if (!focusMode) return choose(side, 'expanded');
    dismiss();
    setFocusPanels(value => ({ ...value, [side]: 'expanded' }));
  };
  function surface(side: Edge) {
    const mode = panelMode(effective, side);
    const peeking = preview === side;
    const visible = peeking || mode === 'expanded' || (mode === 'compact' && side !== 'right');
    const reveal = (fromKeyboard = false) => {
      cancel();
      keyboard.current = fromKeyboard;
      setPreview(side);
    };
    const hover = () => {
      cancel();
      timer.current = setTimeout(() => {
        // Passing the pointer across an edge must never take a draft away from its field.
        if (document.activeElement?.matches('input, textarea, select, [contenteditable], iframe')) return;
        reveal();
      }, 280);
    };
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
      'data-panel': side, 'data-mode': mode, 'data-preview': peeking || undefined,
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
    const handle = peeking ? <div className="panel-peek-head" data-adjust-inspector={side === 'right' || undefined}>
      <strong>{names[side]}</strong>
      <button type="button" aria-label={'Pin ' + names[side]} title="Keep open" onClick={() => pin(side)}><Icon name="pin" /> Pin</button>
      <button type="button" aria-label={'Dismiss ' + names[side]} title="Dismiss" onClick={dismiss}><Icon name="close" /></button>
    </div> : mode !== 'expanded' ? <button type="button" className="panel-handle" aria-label={'Reveal ' + names[side]}
      data-adjust-inspector={side === 'right' || undefined} title={'Reveal ' + names[side]} tabIndex={mode === 'hidden' ? -1 : 0}
      onMouseEnter={hover} onMouseLeave={cancel} onClick={event => reveal(event.detail === 0)}
      onDragEnter={hover} onDragLeave={cancel} onDragOver={event => event.preventDefault()}>
      <Icon name={side === 'left' ? 'sidebarLeft' : side === 'right' ? 'sidebarRight' : 'chevronUp'} size={16} />
      {mode === 'compact' && side === 'right' && <span>Inspector</span>}
    </button> : null;
    return { props, handle, reveal, visible, expanded: mode === 'expanded' };
  }
  const resize = (side: Side, size: number) => setPanels((value) => {
    const next = side === 'bottom' ? Math.min(bottomMaximum, bounded(side, size)) : bounded(side, size);
    return value[side] === next ? value : { ...value, [side]: next };
  });
  return { panels: effective, bottomMaximum, toggle, show, resize, choose, focus, focusMode, surface };
}

export function WorkspaceMenu({ panels, focusMode, focus, choose }: {
  panels: Preferences; focusMode: boolean; focus: () => void; choose: (side: Edge, mode: Mode) => void;
}) {
  return <div className="workspace-picker" data-adjust-inspector data-focus-mode={focusMode || undefined} title="Workspace">
    <ActionMenu className="workspace-menu" label={<><Icon name="workspace" size={17} /><span className="visually-hidden">Workspace</span>
      <span className="workspace-label" aria-hidden="true">{focusMode ? 'Focus Mode' : 'Workspace'} <Icon name="chevron" size={12} /></span></>}>
      {edges.map(side => <Submenu key={side} label={names[side]}>
        {(['expanded', 'compact', 'hidden'] as const).map(mode => <button key={mode} aria-checked={panelMode(panels, side) === mode}
          onClick={() => choose(side, mode)}>{mode === 'expanded' ? 'Expanded' : mode === 'compact' ? 'Compact' : 'Hidden'}</button>)}
      </Submenu>)}
      <hr />
      <button aria-checked={focusMode} onClick={focus}>Focus Mode</button>
    </ActionMenu>
  </div>;
}
export function PanelDivider({ side, size, maximum = limits[side][1], resize, onResizing }: {
  side: Side; size: number; maximum?: number; resize: (side: Side, size: number) => void; onResizing: (active: boolean) => void;
}) {
  const [drag, setDrag] = useState<{ at: number; size: number }>();
  const horizontal = side === 'bottom' || side === 'settings';
  const move = (event: PointerEvent<HTMLDivElement>) => {
    if (drag) resize(side, drag.size + ((horizontal ? event.clientY : event.clientX) - drag.at) * growth[side]);
  };
  return <div className={'panel-divider' + (horizontal ? ' panel-divider-bottom' : '') + (side === 'settings' ? ' panel-divider-settings' : '')} role="separator" tabIndex={0}
    data-adjust-inspector={side === 'right' || undefined} aria-label={labels[side]}
    aria-orientation={horizontal ? 'horizontal' : 'vertical'} aria-valuemin={limits[side][0]} aria-valuemax={maximum} aria-valuenow={Math.min(size, maximum)}
    onPointerDown={(event) => { if (event.button !== 0) return; event.currentTarget.setPointerCapture(event.pointerId); onResizing(true);
      setDrag({ at: horizontal ? event.clientY : event.clientX, size }); }}
    onPointerMove={move} onPointerUp={() => setDrag(undefined)} onLostPointerCapture={() => { setDrag(undefined); onResizing(false); }}
    onDoubleClick={() => resize(side, defaults[side])} onKeyDown={(event) => {
      if (event.key === 'Home') { event.preventDefault(); resize(side, defaults[side]); }
      // An arrow key moves the divider its way, as a drag does.
      const forward = horizontal ? 'ArrowDown' : 'ArrowRight', back = horizontal ? 'ArrowUp' : 'ArrowLeft';
      if (event.key === forward || event.key === back) {
        event.preventDefault(); resize(side, Math.min(size, maximum) + (event.key === forward ? 10 : -10) * growth[side]);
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
