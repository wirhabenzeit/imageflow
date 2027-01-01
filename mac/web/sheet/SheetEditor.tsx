// The sheet that is being edited, alone: the app draws everything around it — the other sheets as previews, the
// panels, the edit bar — and lays this page out at the sheet's size. The page answers what the app asks (lifecycle.ts),
// follows the book (useBook.ts), draws the sheet with the shared LiveSheetFrame, and says what a pointer or a key is on
// (geometry.ts). A click opens the editor of what it is on (useEditors.ts), and a drag moves what is in a box to another (useMove.ts).
// Their edits go to the app one after the other (edits.ts, docs/development/native/documents-and-window.md, "Edits from the page").
import { useCallback, useEffect, useEffectEvent, useLayoutEffect, useMemo, useRef, useState } from 'react';
import type { CSSProperties } from 'react';
import { CanvasHover } from '../../../src/CanvasHover';
import { ProjectFilesContext } from '../../../src/Fields';
import { LiveSheetFrame } from '../../../src/LiveSheetFrame';
import { pageSelectionSide } from '../../../src/page-selection';
import { coverInstance } from '../../../src/project';
import type { PageSide, SpreadState } from '../../../src/project';
import type { SheetMetadata } from '../../../src/book-geometry';
import { createCapture, nextPaint } from './capture';
import { CropLayer } from './CropLayer';
import { installEditBar } from './editBar';
import { createEditQueue } from './edits';
import { bookFacts, pagesOf, sheetIds, sheetInPlace, sheetOf } from './facts';
import type { BookFacts } from './facts';
import { locate, measureSheet, projectSheet } from './geometry';
import type { SheetMetrics } from './geometry';
import { createSheetLifecycle } from './lifecycle';
import type { EditorRequest, LifecycleView } from './lifecycle';
import { MoveLayer } from './MoveLayer';
import { PopoverLayer } from './PopoverLayer';
import { sheetMarks, tellNames, useCanvasInfoReport, useEditingReport, useMarksReport, useSelectionReport } from './report';
import { TemplateEditorLayer } from './TemplateEditorLayer';
import { TextLayer } from './TextLayer';
import { installTestHook } from './testHook';
import { useBook } from './useBook';
import { cropBlocked } from './useCrop';
import { useEditors } from './useEditors';
import { useMove } from './useMove';
import { useSheetKeys } from './useSheetKeys';
import { sourceOf, usageOf } from './view';
import type { SheetView } from './view';
import type { SheetHost } from './host';

const layoutOf = (sheet: SpreadState) => JSON.stringify([sheet.definition, sheet.pages?.left?.definition, sheet.pages?.right?.definition]);

/** `announce`: once the editor answers what the app asks, the app may ask. */
export function SheetEditor({ host, announce }: { host: SheetHost; announce: () => void }) {
  const { saved, template, held, error } = useBook(host);
  const facts = useMemo(() => bookFacts(saved, template), [saved, template]);
  const factsRef = useRef(facts);
  factsRef.current = facts;
  const [sheet, setSheet] = useState<{ spread: string; side?: PageSide }>();
  const [liveReady, setLiveReady] = useState<{ project: string; spread: string }>();
  /** Why the frame of a sheet could not draw it. */
  const [failed, setFailed] = useState<{ project: string; spread: string; message: string }>();
  const [metadata, setMetadata] = useState<SheetMetadata>();
  /** The layout of the sheet as its frame last drew it for the book the page shows; marks wait for it. */
  const [shownLayout, setShownLayout] = useState<string>();
  const [metrics, setMetrics] = useState<SheetMetrics>();
  const [found, setFound] = useState<{ spread: string; box: string; page?: PageSide }>();
  const canvas = useRef<HTMLElement>(null);
  /** Where the shared editors put their panels, over the sheet (sheet.css). */
  const [bars, setBars] = useState<HTMLElement | null>(null);
  const stage = useRef<HTMLDivElement>(null);

  const sheetId = sheet?.spread;
  const sheetState = sheetOf(facts, sheetId);
  const book = facts.summary;
  const interactive = !!sheetId && liveReady?.spread === sheetId && liveReady.project === book?.id;
  const geometry = useMemo(() => projectSheet(metrics, metadata, sheetId), [metrics, metadata, sheetId]);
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
  // A sheet that leaves the book while it is on show makes way for the one now in its place, as in the app's canvas,
  // which pictures that sheet next. This happens while rendering, so that no frame is asked for the sheet that is gone.
  const place = useRef(0);
  if (sheetId && book && template) {
    const at = sheetIds(facts).indexOf(sheetId);
    if (at >= 0) place.current = at;
    else {
      const spread = sheetInPlace(facts, place.current);
      setSheet(spread ? { spread } : undefined);
    }
  }

  // What was ready of a sheet is not when it is opened again after another: its frame says so anew.
  useLayoutEffect(() => () => { setLiveReady(undefined); setFailed(undefined); }, [sheetId]);

  const [{ queue, bar }] = useState(() => ({ queue: createEditQueue(host), bar: installEditBar(host.channel) }));
  const sheetView: SheetView = { facts, template, spread: sheetId, geometry, interactive };
  const editors = useEditors(host, queue, sheetView, open);
  const { crop, text, popover, templateEditor } = editors;
  const editingRef = useRef(editors.editing);
  editingRef.current = editors.editing;
  const usage = useMemo(() => usageOf(facts, template), [facts, template]);
  const view = useRef<LifecycleView>(undefined!);
  view.current = { facts, sheet, ready: liveReady, failed, held: held.why, open, showFinding: setFound, editors };
  const [lifecycle] = useState(() => createSheetLifecycle(() => view.current, queue));
  const [capture] = useState(() => createCapture({
    shown() {
      const { facts, sheet, ready, editors } = view.current, revision = facts.summary?.id;
      if (!sheet || !revision || ready?.spread !== sheet.spread || ready.project !== revision || editors.flush().length) return undefined;
      const frame = stage.current?.querySelector<HTMLIFrameElement>('iframe.canvas-live-frame[data-current][data-ready]');
      return frame?.dataset.revision === revision ? { frame, spread: sheet.spread, revision } : undefined;
    },
    waitFor: lifecycle.waitFor,
    hideOverlays: (hidden) => { document.documentElement.toggleAttribute('data-capturing', hidden); },
  }));
  // A wait the page is holding is looked at again whenever its state has changed, and so is the sheet whose picture is being taken.
  useEffect(() => { lifecycle.settle(); capture.look(); });

  // The app is told which sheet is on the screen, of which state of its book, once it is painted.
  const appRevision = interactive ? book?.followed?.revision ?? book?.id : undefined;
  useEffect(() => {
    if (!sheetId || appRevision === undefined) return undefined;
    let isOver = false;
    void nextPaint().then(nextPaint).then(() => { if (!isOver) host.channel.event('shown', { spread: sheetId, revision: appRevision }); });
    return () => { isOver = true; };
  }, [sheetId, appRevision]);

  // The app asks for the sheet, its page, its findings and its edits over the channel; the answers are the page's own.
  const savedRef = useRef(saved);
  savedRef.current = saved;
  useEffect(() => {
    const channel = host.channel;
    channel.answer('openSheet', ({ spread, page }) => lifecycle.openSheet(spread, page));
    channel.answer('selectPage', ({ spread, page }) => ({ ok: lifecycle.selectPage(spread, page) }));
    channel.answer('showFinding', ({ spread, box, page }) => ({ ok: lifecycle.showFinding(spread && box ? { spread, box, page } : undefined) }));
    channel.answer('finishEditing', () => lifecycle.finishEditing());
    channel.answer('discardEdits', () => ({ ok: queue.discard() }));
    channel.answer('editBarAction', ({ action }) => bar.action(action));
    channel.answer('prepareCapture', (ask) => capture.prepare(ask));
    channel.answer('endCapture', (ask) => capture.end(ask));
    channel.answer('selectOwner', (owner) => lifecycle.selectOwner(owner));
    const openEditor = async (request: EditorRequest) => ({ opened: await lifecycle.openEditor(request) });
    channel.answer('openEditor', openEditor);
    if (__IMAGEFLOW_TEST_HOOK__) installTestHook({ host, book: host.peekBook, shown: () => savedRef.current, select: lifecycle.selectOwner, openEditor, editing: () => editingRef.current.label ?? '' });
    announce();
  }, []);

  useCanvasInfoReport(host, facts);
  useSelectionReport(host.channel, sheet, shownSide);
  useEditingReport(host.channel, sheetId, editors.editing, editors.place);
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

  const move = useMove({ host, queue, view: sheetView, pointerAt, select: open });
  const files = useMemo(() => ({ files: book?.project.files ?? {} }), [book?.project.files]);

  const canvasKeys = useSheetKeys(host, sheetId, { isEditing: editors.isOpen, menu: () => sheetMenu() });
  // An editor that closes leaves the keys to the sheet, where nothing else took them.
  useEffect(() => { if (!editors.isOpen && document.activeElement === document.body) canvas.current?.focus({ preventScroll: true }); }, [editors.isOpen]);

  // The app shows the menus, and does what is chosen there.
  const sheetMenu = (side?: PageSide) => { if (sheetId) host.hostWindow.contextMenu({ spread: sheetId, ...(side ? { page: side } : {}), isEditing: editors.isOpen }); };
  const contextMenu = (event: { clientX: number; clientY: number; preventDefault(): void }) => {
    event.preventDefault();
    const { sheet: on, top, side } = locatePointer(event);
    if (!on) return;
    if (!top || top.type === 'element') { sheetMenu(side); return; }
    open(top.spread, side);
    const at = { spread: top.spread, ...(top.page ? { page: top.page } : {}) }, kind = top.type === 'photo' ? 'photo' : 'text';
    host.hostWindow.contextMenu({ ...at, isEditing: editors.isOpen, box: { id: top.id, kind, canCrop: kind === 'photo' && !cropBlocked(sheetView, { ...at, box: top.id }) } });
  };

  const foundBox = found && found.spread === sheetId
    ? geometry?.boxes.find(({ spread, id, page }) => spread === found.spread && id === found.box && page === found.page) : undefined;
  const ratio = sheetId === coverInstance
    ? facts.coverSheetSize ? facts.coverSheetSize.widthMm / facts.coverSheetSize.heightMm : 1
    : facts.format ? facts.format.spreadWidth / facts.format.height : 1;

  return <ProjectFilesContext.Provider value={files}><div className="studio sheet-editor">
    <main ref={canvas} className="canvas" aria-label="Book preview" tabIndex={0}
      onContextMenu={contextMenu}
      onKeyDown={canvasKeys}
      onPointerDown={(event) => {
        // The sheet takes the keys from wherever they were; a click on it is what gives them.
        if (!(event.target as HTMLElement).closest('input, textarea, select, button, [contenteditable]')) event.currentTarget.focus({ preventScroll: true });
        event.currentTarget.dataset.pointerFocus = '';
      }}>
      <div ref={stage} className="stage canvas-grid-stage" data-revision={book?.id} data-ready={interactive ? '' : undefined}
        onPointerDown={(event) => move.press(event, locatePointer(event), editors.isOpen && !crop.isOpen)}
        onDoubleClick={(event) => {
          // A double click on a box of text shows the text in Quick Look.
          const { top } = locatePointer(event);
          const source = top?.type === 'markdown' ? sourceOf(sheetView, { spread: top.spread, page: top.page, box: top.id }) : undefined;
          if (source) host.hostWindow.quickLook(source);
        }}
        onClick={(event) => {
          if (move.isEnd()) return;
          // A click clears the outline of a finding.
          setFound(undefined);
          const located = locatePointer(event), { side, top } = located;
          if (!sheet) return;
          if (side && sheet.side !== side) open(sheet.spread, side);
          // The first click on the other page of a sheet selects it; a photo opens at once, on either page.
          if (top?.type === 'photo' || !side || sheetId === coverInstance || side === shownSide || !pages.left || !pages.right) editors.click(located, { ...pointerAt(event), alt: event.altKey });
        }}>
        {sheetId && book && <div data-canvas-spread={sheetId} className={'canvas-sheet' + (sheetId === coverInstance ? ' canvas-sheet-cover' : '')}>
          <div className="canvas-sheet-frame" style={{ '--sheet-aspect': ratio } as CSSProperties}>
            <LiveSheetFrame project={book.id} spread={sheetId} bookKey={book.viewKey} hold={held.why !== undefined} reloadEpoch={held.epoch}
              renderData={host.renderData} cropPreview={crop.preview} emptied={crop.emptied}
              inlineEditing={text.hidden ?? templateEditor.hidden} onInlineEditing={(key) => { if (key === 'null') templateEditor.uncovered(); }}
              accept={(revision) => revision === factsRef.current.summary?.id}
              onNames={(names, revision) => tellNames(host.channel, factsRef.current, names, revision)}
              onFailed={(project, spread, message) => setFailed({ project, spread, message })}
              onReady={(project, spread) => {
                setFailed(undefined);
                const entry = { project, spread };
                if (project === factsRef.current.summary?.id) setLiveReady(previous => previous?.project === project && previous.spread === spread ? previous : entry);
              }}
              onMetadata={(meta, revision) => {
                setMetadata(meta);
                if (revision === factsRef.current.summary?.id) {
                  const state = sheetOf(factsRef.current, meta.spread);
                  setShownLayout(state ? layoutOf(state) : undefined);
                }
              }} />
          </div>
        </div>}
        <CanvasHover stage={stage} geometry={geometry} selected spread={sheetId} editKey={text.key ?? popover.key} cropping={crop.isOpen} locate={locatePointer} />
        {foundBox && !move.moving && <div data-canvas-spread={foundBox.spread} className="box-highlight" aria-hidden="true"
          style={{ left: foundBox.x, top: foundBox.y, width: foundBox.width, height: foundBox.height }} />}
        {crop.shown && <CropLayer view={sheetView} crop={crop} shown={crop.shown} />}
        {text.shown && <TextLayer key={text.shown.session} view={sheetView} text={text} shown={text.shown} usage={usage}
          step={editors.step} notice={(message) => host.hostWindow.notice(message, false)} />}
        {popover.shown && <PopoverLayer key={popover.shown.open.session} host={host} view={sheetView} popover={popover} shown={popover.shown} bars={bars}
          step={editors.step} openPhoto={(at) => editors.openPhoto(at)} openElement={(element) => editors.openElement(popover.shown!.open.spread, element, popover.shown!.target.page)} />}
        {templateEditor.shown && <TemplateEditorLayer key={templateEditor.shown.session} view={sheetView} templateEditor={templateEditor} shown={templateEditor.shown} stage={stage.current} bars={bars} />}
        {move.moving && book && <MoveLayer summary={book} moving={move.moving} />}
      </div>
    </main>
    <div ref={setBars} className="sheet-bars" />
  </div></ProjectFilesContext.Provider>;
}
