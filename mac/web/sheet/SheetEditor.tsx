// The sheet that is being edited, alone: the app draws everything around it — the other sheets as previews, the
// panels, the edit bar — and lays this page out at the sheet's size. The page answers what the app asks (lifecycle.ts),
// follows the book (useBook.ts), draws the sheet with the shared LiveSheetFrame, and says what a pointer or a key is on
// (geometry.ts). An editor that opens on the sheet — the crop, the inline text, a popover, an element's — comes with
// the edits the page asks for, in later steps (mac/README.md, "Edits from the page"); until then a click that would
// open one only selects the page it is on, and the keys the app owns go to it.
import { useCallback, useEffect, useEffectEvent, useLayoutEffect, useMemo, useRef, useState } from 'react';
import type { CSSProperties, KeyboardEvent as ReactKeyboardEvent } from 'react';
import { CanvasHover } from '../../../src/CanvasHover';
import { LiveSheetFrame } from '../../../src/LiveSheetFrame';
import { commandState } from '../../../src/commands';
import { composingKey } from '../../../src/editor-keys';
import { pageSelectionSide } from '../../../src/page-selection';
import { coverInstance } from '../../../src/project';
import type { PageSide, SpreadState } from '../../../src/project';
import type { ContextMenuResult, SheetMetadata, SpreadCommand } from '../../../src/desktop';
import { bookFacts, pagesOf, sheetOf } from './facts';
import type { BookFacts } from './facts';
import { locate, measureSheet, projectSheet } from './geometry';
import type { SheetMetrics } from './geometry';
import { createSheetLifecycle } from './lifecycle';
import type { LifecycleView } from './lifecycle';
import { sheetMarks, tellNames, useCanvasInfoReport, useEditingReport, useMarksReport, useSelectionReport } from './report';
import { sheetMenuItems, sheetMenuState, takeSheetMenu } from './sheetMenu';
import { useBook } from './useBook';
import type { SheetHost } from './host';

const layoutOf = (sheet: SpreadState) => JSON.stringify([sheet.definition, sheet.pages?.left?.definition, sheet.pages?.right?.definition]);

/** `announce`: once the editor answers what the app asks, the app may ask. */
export function SheetEditor({ host, announce }: { host: SheetHost; announce: () => void }) {
  const { saved, template, error } = useBook(host);
  const facts = useMemo(() => bookFacts(saved, template), [saved, template]);
  const factsRef = useRef(facts);
  factsRef.current = facts;
  const [sheet, setSheet] = useState<{ spread: string; side?: PageSide }>();
  const [liveReady, setLiveReady] = useState<{ project: string; spread: string }>();
  const [metadata, setMetadata] = useState<{ revision: string; meta: SheetMetadata }>();
  /** The layout of the sheet as its frame last drew it for the book the page shows; marks wait for it. */
  const [shownLayout, setShownLayout] = useState<string>();
  const [metrics, setMetrics] = useState<SheetMetrics>();
  const [found, setFound] = useState<{ spread: string; box: string; page?: PageSide }>();
  const canvas = useRef<HTMLElement>(null);
  const stage = useRef<HTMLDivElement>(null);

  const sheetId = sheet?.spread;
  const sheetState = sheetOf(facts, sheetId);
  const book = facts.summary;
  const interactive = !!sheetId && liveReady?.spread === sheetId && liveReady.project === book?.id;
  const geometry = projectSheet(metrics, metadata, { spread: sheetId ?? '', revision: book?.id });
  const pages = pagesOf(facts, sheetId ?? '');
  const shownSide = sheetId === coverInstance ? undefined : pageSelectionSide(pages, sheet?.side);

  // Shows a sheet and selects the page of it; a sheet already open keeps the page it had.
  const open = useCallback((spread: string, side?: PageSide) => {
    setSheet(previous => {
      if (previous?.spread !== spread) return { spread, ...(side ? { side } : {}) };
      const next = side ?? previous.side;
      return previous.side === next ? previous : { ...previous, side: next };
    });
  }, []);
  const view = useRef<LifecycleView>(undefined!);
  view.current = { facts, sheet, ready: liveReady, open, showFinding: setFound };
  const lifecycle = useRef<ReturnType<typeof createSheetLifecycle>>(undefined!);
  if (!lifecycle.current) lifecycle.current = createSheetLifecycle(() => view.current);
  // A wait the page is holding is looked at again whenever its state has changed.
  useEffect(() => { lifecycle.current.settle(); });

  // The app asks for the sheet, its page, its findings and its edits over the channel; the answers are the page's own.
  useEffect(() => {
    const channel = host.channel;
    channel.answer('openSheet', ({ spread, page }) => lifecycle.current.openSheet(spread, page));
    channel.answer('selectPage', ({ spread, page }) => ({ ok: lifecycle.current.selectPage(spread, page) }));
    channel.answer('showFinding', ({ spread, box, page }) => ({ ok: lifecycle.current.showFinding(spread && box ? { spread, box, page } : undefined) }));
    channel.answer('finishEditing', () => lifecycle.current.finishEditing());
    // No editor opens from the page yet: its bar answers that nothing is open, and owners and editors named by the
    // app's Inspector are opened by later steps, as `selectOwner` and `openEditor` do in the old page.
    channel.answer('editBarAction', () => ({ ok: false }));
    channel.answer('selectOwner', () => ({ opened: false }));
    channel.answer('openEditor', () => ({ opened: false }));
    announce();
  }, []);

  useCanvasInfoReport(host, facts);
  useSelectionReport(host.channel, sheet, shownSide);
  useEditingReport(host.channel, sheet);
  // Marks are of the sheet as it is drawn: a layout the book has moved off waits for the frame to draw it.
  const marks = interactive && shownLayout === (sheetState ? layoutOf(sheetState) : undefined)
    ? sheetMarks(geometry, sheetId!, sheetState) : undefined;
  useMarksReport(host.channel, marks);
  useEffect(() => { if (error) host.hostWindow.notice(error, true); }, [error]);

  // The sheet is the whole stage: measured whenever it changes, and whenever the app lays the page out anew.
  const size = sheetId === coverInstance ? facts.coverSheetSize
    : facts.format ? { widthMm: facts.format.spreadWidth, heightMm: facts.format.height } : undefined;
  const measure = useEffectEvent(() => {
    setMetrics(previous => {
      const next = measureSheet(stage.current, size);
      return JSON.stringify(previous) === JSON.stringify(next) ? previous : next;
    });
  });
  useLayoutEffect(() => { measure(); }, [sheetId, size?.widthMm, size?.heightMm]);
  useEffect(() => {
    const node = stage.current;
    if (!node) return undefined;
    const observer = new ResizeObserver(() => measure());
    observer.observe(node);
    return () => observer.disconnect();
  }, [sheetId]);

  const pointerAt = (event: { clientX: number; clientY: number }) => {
    const bounds = stage.current?.getBoundingClientRect();
    return { x: event.clientX - (bounds?.left ?? 0), y: event.clientY - (bounds?.top ?? 0) };
  };
  const locatePointer = (event: { clientX: number; clientY: number }) => locate(geometry, pointerAt(event), pages, interactive);

  // One of the window's own commands for the spread, as the Book menu has it; the window carries it out.
  const runSpread = (command: SpreadCommand) => {
    if (!book || !template || !sheetState || !sheetId) return false;
    const state = sheetMenuState({ spreads: book.project.spreads, template, sequence: facts.sequence }, sheetState, true, sheetId === coverInstance);
    if (!commandState(command, state).enabled) return false;
    void host.spreadCommand(command, sheetId);
    return true;
  };

  // Left and right follow pages, up and down sheets: the app, which decides which sheet is shown, steps.
  const arrowKeys = (event: ReactKeyboardEvent<HTMLElement>) => {
    if (event.defaultPrevented || event.metaKey || event.altKey || event.ctrlKey || event.shiftKey || !sheet) return;
    if ((event.target as HTMLElement).closest('input, textarea, select, button, [contenteditable], dialog')) return;
    // An open editor takes the keys itself; none opens from this page yet.
    const key = ({ ArrowUp: 'up', ArrowDown: 'down', ArrowLeft: 'left', ArrowRight: 'right' } as Record<string, 'up' | 'down' | 'left' | 'right'>)[event.key];
    if (key) { event.preventDefault(); host.hostWindow.arrowKey(key); }
  };
  const canvasKeys = (event: ReactKeyboardEvent<HTMLElement>) => {
    // The window's commands for a spread are not the cover's; its arrows step off it.
    if (sheetId === coverInstance) return arrowKeys(event);
    if (event.key === 'ContextMenu' || (event.shiftKey && event.key === 'F10')) { event.preventDefault(); void sheetMenu(); return; }
    // Delete removes the open spread, as the Book menu's item does.
    if (['Backspace', 'Delete'].includes(event.key) && !event.metaKey && !event.ctrlKey && !event.altKey && !event.shiftKey && !event.defaultPrevented) {
      const target = event.target as HTMLElement;
      if (!target.closest('input, textarea, select, [contenteditable]') && target.closest('.canvas') &&
          !composingKey(event.nativeEvent) && runSpread('delete-spread')) event.preventDefault();
    }
    arrowKeys(event);
  };

  // ⇧W shows the book in its presentation, from the cover when the book has one and it is the sheet shown; with ⌥
  // from the beginning, as the View menu's two items are.
  const present = useEffectEvent((event: globalThis.KeyboardEvent) => {
    if (event.defaultPrevented || !event.shiftKey || event.code !== 'KeyW' || event.metaKey || event.ctrlKey) return;
    if (event.target instanceof Element && event.target.closest('input, textarea, select, button, [contenteditable], iframe, dialog')) return;
    const cover = !!facts.coverGeometry;
    const spread = cover && (event.altKey || sheetId === coverInstance) ? coverInstance
      : event.altKey ? book?.project.spreads[0]?.id ?? '' : sheetId;
    if (!book || !spread) return;
    event.preventDefault();
    void host.channel.request('startPresentation', { spread })
      .then(({ ok }) => { if (!ok) host.hostWindow.notice('The book cannot be presented now.', true); })
      .catch(() => host.hostWindow.notice('The book cannot be presented now.', true));
  });
  useEffect(() => {
    window.addEventListener('keydown', present);
    return () => window.removeEventListener('keydown', present);
  }, []);

  // The menu of the sheet: its spread's commands and its layouts, shown by the app where the click was.
  async function sheetMenu(side?: PageSide): Promise<void> {
    if (!book || !template || !sheetState || !sheetId) return;
    const spreads = book.project.spreads;
    const at = spreads.findIndex(spread => spread.id === sheetId);
    const state = sheetMenuState({ spreads, template, sequence: facts.sequence }, sheetState, true, sheetId === coverInstance);
    const menu = sheetMenuItems(template, sheetId, sheetState, at, spreads.length, state, side);
    if (!menu) return;
    const revision = book.id;
    const choice: ContextMenuResult | null = await host.showContextMenu(menu.items, state);
    // A menu stays open as long as the user likes; the book may have changed under it.
    if (revision !== factsRef.current.summary?.id) return;
    takeSheetMenu(host, sheetId, menu.layouts, choice);
  }
  const contextMenu = useEffectEvent(async (event: { clientX: number; clientY: number; preventDefault(): void }) => {
    event.preventDefault();
    const located = locatePointer(event);
    if (!located.sheet) return;
    // A box's menu — its photo or text, their crop and their files — opens the editors around it, in later steps;
    // until then a right click on one shows nothing, and the menu of the sheet shows everywhere else.
    if (located.top && located.top.type !== 'element') return;
    await sheetMenu(located.side);
  });

  const foundBox = found && found.spread === sheetId
    ? geometry?.boxes.find(({ spread, id, page }) => spread === found.spread && id === found.box && page === found.page) : undefined;
  const ratio = sheetId === coverInstance
    ? facts.coverSheetSize ? facts.coverSheetSize.widthMm / facts.coverSheetSize.heightMm : 1
    : facts.format ? facts.format.spreadWidth / facts.format.height : 1;

  return <div className="studio sheet-editor">
    <main ref={canvas} className="canvas" aria-label="Book preview" tabIndex={0}
      onContextMenu={(event) => void contextMenu(event)}
      onKeyDown={canvasKeys}
      onPointerDown={(event) => {
        // The sheet takes the keys from wherever they were; a click on it is what gives them.
        if (!(event.target as HTMLElement).closest('input, textarea, select, button, [contenteditable]')) event.currentTarget.focus({ preventScroll: true });
        event.currentTarget.dataset.pointerFocus = '';
      }}>
      <div ref={stage} className="stage canvas-grid-stage" data-revision={book?.id} data-ready={interactive ? '' : undefined}
        onClick={(event) => {
          // A click clears the outline of a finding; what it selects of the sheet is its page.
          setFound(undefined);
          const { side } = locatePointer(event);
          if (sheet && side && sheet.side !== side) open(sheet.spread, side);
          // A click on a marked node, a box or an element opens its editor there — the inline text, the crop, a
          // popover, an element's own. Those come with the edits the page asks for, in later steps; the seam for
          // them is here, with the target the click was on in `locatePointer(event)`.
        }}>
        {sheetId && book && <div data-canvas-spread={sheetId} className={'canvas-sheet' + (sheetId === coverInstance ? ' canvas-sheet-cover' : '')}>
          <div className="canvas-sheet-frame" style={{ '--sheet-aspect': ratio } as CSSProperties}>
            <LiveSheetFrame project={book.id} spread={sheetId} bookKey={book.viewKey ?? book.folder}
              renderData={host.renderData} accept={(revision) => revision === factsRef.current.summary?.id}
              onNames={(names, revision) => tellNames(host.channel, factsRef.current, names, revision)}
              onReady={(project, spread) => {
                const entry = { project, spread };
                if (project === factsRef.current.summary?.id) setLiveReady(previous => previous?.project === project && previous.spread === spread ? previous : entry);
              }}
              onMetadata={(meta, revision) => {
                setMetadata(previous => previous?.revision === revision && previous.meta === meta ? previous : { revision, meta });
                if (revision === factsRef.current.summary?.id) {
                  const state = sheetOf(factsRef.current, meta.spread);
                  setShownLayout(state ? layoutOf(state) : undefined);
                }
              }} />
          </div>
        </div>}
        <CanvasHover stage={stage} geometry={geometry} selected spread={sheetId} editKey={undefined} cropping={false} locate={locatePointer} />
        {foundBox && <div data-canvas-spread={foundBox.spread} className="box-highlight" aria-hidden="true"
          style={{ left: foundBox.x, top: foundBox.y, width: foundBox.width, height: foundBox.height }} />}
      </div>
    </main>
  </div>;
}
